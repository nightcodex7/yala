// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/models/client.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/controllers/bandwidth_monitor_controller.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/models/bandwidth_data.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/state/controllers/client_controller.dart';

class _ScriptedHttpAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _ScriptedHttpAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(dynamic payload, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(payload),
    statusCode,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

ResponseBody _textResponse(String body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    body,
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['text/plain; charset=utf-8'],
    },
  );
}

class _ConntrackTestMockApiService extends MockApiService {
  bool nlbwmonInstalled = false;
  NlbwmonReport? customNlbwmonReport;
  Duration conntrackFetchDelay = Duration.zero;
  List<ConntrackFlow>? Function()? conntrackFlowsProvider;

  @override
  Future<bool> checkNlbwmonInstalled(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    BuildContext? context,
  }) async => nlbwmonInstalled;

  @override
  Future<List<String>> fetchNlbwmonPeriods(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    BuildContext? context,
  }) async => nlbwmonInstalled ? const ['2026-11-01'] : const [];

  @override
  Future<NlbwmonReport?> fetchNlbwmonData(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    String groupBy = 'mac',
    String? period,
    BuildContext? context,
  }) async => customNlbwmonReport;

  @override
  Future<List<ConntrackFlow>?> fetchConntrackFlows(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    BuildContext? context,
  }) async {
    if (conntrackFetchDelay > Duration.zero) {
      await Future<void>.delayed(conntrackFetchDelay);
    }
    if (conntrackFlowsProvider != null) {
      return conntrackFlowsProvider!();
    }
    return const <ConntrackFlow>[];
  }
}

class _StubAuthService implements IAuthService {
  @override
  String? get sysauth => 'mock_auth_token';
  @override
  bool get useHttps => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FixedClientController extends ClientController {
  final List<Client> fixedClients;
  final Duration clientFetchDelay;

  _FixedClientController(
    this.fixedClients,
    MockApiService api, {
    this.clientFetchDelay = Duration.zero,
  }) : super(
         apiServiceRef: () => api,
         authServiceRef: () => _StubAuthService(),
         routerServiceRef: () => RouterService(),
         reviewerModeRef: () => false,
         executeRouterCommandOutput: (cmd, args) async => null,
         processDhcpLeases: (raw) => raw,
       );

  @override
  Future<List<Client>> fetchClientsForSelectedRouter() async {
    if (clientFetchDelay > Duration.zero) {
      await Future<void>.delayed(clientFetchDelay);
    }
    return fixedClients;
  }
}

String _buildConntrackLines(
  int count, {
  String clientIp = '192.168.1.250',
  int startPort = 20000,
  int replyBytesPerFlow = 1000,
  bool hwOffload = false,
}) {
  final buf = StringBuffer();
  final flag = hwOffload ? '[HW_OFFLOAD]' : '[ASSURED]';
  for (int i = 0; i < count; i++) {
    buf.writeln(
      'ipv4     2 tcp      6 43200 ESTABLISHED '
      'src=$clientIp dst=198.51.100.${10 + (i % 200)} '
      'sport=${startPort + i} dport=443 packets=15 bytes=600 '
      'src=198.51.100.${10 + (i % 200)} dst=203.0.113.10 sport=443 '
      'dport=${startPort + i} packets=30 bytes=$replyBytesPerFlow '
      '$flag mark=0 zone=0 use=2',
    );
  }
  return buf.toString();
}

ProviderContainer _createTestContainer({
  required _ConntrackTestMockApiService api,
  required List<Client> clients,
  Duration clientFetchDelay = Duration.zero,
}) {
  final appState = AppState.instance;
  final prevController = appState.clientControllerForTesting;
  appState.clientControllerForTesting = _FixedClientController(
    clients,
    api,
    clientFetchDelay: clientFetchDelay,
  );
  appState.clients = clients;
  final container = ProviderContainer(
    overrides: [
      appStateProvider.overrideWith((ref) => appState),
      bandwidthMonitorProvider.overrideWith((ref) {
        return BandwidthMonitorController(
          ref,
          apiService: api,
          autoStart: false,
        );
      }),
    ],
  );
  // Keep autoDispose provider alive across async delays in controller tests.
  final sub = container.listen(bandwidthMonitorProvider, (_, _) {});
  addTearDown(() {
    sub.close();
    container.dispose();
    appState.clientControllerForTesting = prevController;
  });
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});

  group('ConntrackFlow Parser & Aggregation Unit Tests', () {
    test('Parses single TCP outbound MASQUERADE flow accurately', () {
      const sample =
          'ipv4     2 tcp      6 247 ESTABLISHED '
          'src=192.168.1.111 dst=93.184.216.34 sport=49200 dport=443 packets=10 bytes=1234 '
          'src=93.184.216.34 dst=172.16.0.2 sport=443 dport=49200 packets=28 bytes=56780 '
          '[ASSURED] mark=0 zone=0 use=2\n';

      final flows = ConntrackFlow.parseList(sample);
      expect(flows, hasLength(1));
      expect(flows.first.protocol, 'tcp');
      expect(flows.first.origSrc, '192.168.1.111');
      expect(flows.first.origDst, '93.184.216.34');
      expect(flows.first.origBytes, 1234);
      expect(flows.first.replyBytes, 56780);

      final agg = ConntrackFlow.aggregateByIp(flows);
      expect(agg['192.168.1.111']?.downBytes, 56780);
      expect(agg['192.168.1.111']?.upBytes, 1234);
      expect(agg['192.168.1.111']?.activeConnections, 1);
    });

    test(
      'Parses HW_OFFLOAD, UNREPLIED, UDP, ICMP, and legacy ip_conntrack lines',
      () {
        const sample = '''
ipv4     2 udp      17 src=192.168.1.50 dst=106.201.214.99 sport=40458 dport=4500 packets=2515 bytes=312697 src=106.201.214.99 dst=172.16.0.2 sport=4500 dport=40458 packets=2298 bytes=410404 [HW_OFFLOAD] mark=0 zone=0 use=3
ipv4     2 udp      17 15 src=192.168.1.50 dst=8.8.8.8 sport=12345 dport=53 packets=1 bytes=70 [UNREPLIED] src=8.8.8.8 dst=172.16.0.2 sport=53 dport=12345 packets=0 bytes=0 mark=0 zone=0 use=2
ipv4     2 icmp     1 29 src=192.168.1.50 dst=1.1.1.1 type=8 code=0 id=1234 packets=4 bytes=336 src=1.1.1.1 dst=172.16.0.2 type=0 code=0 id=1234 packets=4 bytes=336 mark=0 use=2
tcp      6 299 ESTABLISHED src=10.0.0.25 dst=8.8.4.4 sport=51111 dport=443 packets=5 bytes=500 src=8.8.4.4 dst=203.0.113.5 sport=443 dport=51111 packets=8 bytes=4000 [ASSURED] use=1
''';

        final flows = ConntrackFlow.parseList(sample);
        expect(flows, hasLength(4));

        final agg = ConntrackFlow.aggregateByIp(flows);
        expect(agg['192.168.1.50']?.downBytes, 410404 + 0 + 336);
        expect(agg['192.168.1.50']?.upBytes, 312697 + 70 + 336);
        expect(agg['192.168.1.50']?.activeConnections, 3);
        expect(agg['10.0.0.25']?.downBytes, 4000);
        expect(agg['10.0.0.25']?.upBytes, 500);
      },
    );

    test('Supports inbound DNAT port-forwarded flows via knownClientIps', () {
      const sample =
          'ipv4     2 tcp      6 432000 ESTABLISHED '
          'src=203.0.113.99 dst=172.16.0.2 sport=55555 dport=25565 packets=200 bytes=90000 '
          'src=192.168.1.111 dst=203.0.113.99 sport=25565 dport=55555 packets=500 bytes=250000 '
          '[ASSURED] mark=0 zone=0 use=2\n';

      final flows = ConntrackFlow.parseList(sample);
      expect(flows, hasLength(1));

      final agg = ConntrackFlow.aggregateByIp(
        flows,
        knownClientIps: {'192.168.1.111'},
      );
      // Inbound peer -> LAN client is download (origBytes), client -> peer is upload (replyBytes)
      expect(agg['192.168.1.111']?.downBytes, 90000);
      expect(agg['192.168.1.111']?.upBytes, 250000);
      expect(agg.containsKey('203.0.113.99'), isFalse);
      expect(agg.containsKey('172.16.0.2'), isFalse);
    });

    test('Canonicalizes IPv6 formats identically and avoids double counting', () {
      const sample =
          'ipv6     10 tcp      6 299 ESTABLISHED '
          'src=2401:4900:0000:0000:0000:0000:0000:0010 dst=2606:4700:4700::1111 sport=44112 dport=443 packets=12 bytes=2400 '
          'src=2606:4700:4700::1111 dst=2401:4900::10 sport=443 dport=44112 packets=10 bytes=8500 '
          '[ASSURED] mark=0 zone=0 use=2\n';

      expect(
        ConntrackFlow.canonicalizeIp(
          '2401:4900:0000:0000:0000:0000:0000:0010/64',
        ),
        '2401:4900::10',
      );

      final flows = ConntrackFlow.parseList(sample);
      expect(flows, hasLength(1));
      expect(flows.first.origSrc, '2401:4900::10');

      final agg = ConntrackFlow.aggregateByIp(
        flows,
        knownClientIps: {ConntrackFlow.canonicalizeIp('2401:4900::10/64')},
      );
      expect(agg['2401:4900::10']?.downBytes, 8500);
      expect(agg['2401:4900::10']?.upBytes, 2400);
      expect(agg['2401:4900::10']?.activeConnections, 1);
    });

    test(
      'Skips LAN-to-LAN fallback, loopback, link-local, multicast, and self traffic',
      () {
        const sample = '''
ipv4     2 tcp      6 299 ESTABLISHED src=192.168.1.10 dst=192.168.1.20 sport=5000 dport=80 bytes=1000 src=192.168.1.20 dst=192.168.1.10 sport=80 dport=5000 bytes=2000
ipv4     2 udp      17 10 src=127.0.0.1 dst=8.8.8.8 sport=5000 dport=53 bytes=100 src=8.8.8.8 dst=127.0.0.1 sport=53 dport=5000 bytes=200
ipv4     2 udp      17 10 src=169.254.1.5 dst=8.8.8.8 sport=5000 dport=53 bytes=100 src=8.8.8.8 dst=169.254.1.5 sport=53 dport=5000 bytes=200
ipv4     2 udp      17 10 src=192.168.1.10 dst=224.0.0.251 sport=5353 dport=5353 bytes=300 src=224.0.0.251 dst=192.168.1.10 sport=5353 dport=5353 bytes=0
ipv6     10 udp     17 10 src=fe80::1 dst=ff02::fb sport=5353 dport=5353 bytes=300 src=ff02::fb dst=fe80::1 sport=5353 dport=5353 bytes=0
ipv4     2 tcp      6 299 ESTABLISHED src=172.16.0.5 dst=8.8.8.8 sport=1000 dport=443 bytes=111 src=8.8.8.8 dst=203.0.113.1 sport=443 dport=1000 bytes=222
ipv4     2 tcp      6 299 ESTABLISHED src=172.32.0.5 dst=8.8.8.8 sport=1000 dport=443 bytes=333 src=8.8.8.8 dst=203.0.113.1 sport=443 dport=1000 bytes=444
''';

        final agg = RealApiService.parseConntrackTable(sample);
        expect(agg.containsKey('192.168.1.10'), isFalse);
        expect(agg.containsKey('127.0.0.1'), isFalse);
        expect(agg.containsKey('169.254.1.5'), isFalse);
        expect(agg.containsKey('fe80::1'), isFalse);
        expect(agg['172.16.0.5']?.downBytes, 222);
        expect(agg['172.16.0.5']?.upBytes, 111);
        // 172.32.0.5 is NOT RFC1918
        expect(agg.containsKey('172.32.0.5'), isFalse);
      },
    );

    test(
      'Handles empty, malformed, missing bytes=, and excludePeerIp safely',
      () {
        expect(RealApiService.parseConntrackTable(''), isEmpty);

        const badAndNoBytes = '''
garbage line without tuples
ipv4 2 tcp 6 src=only_one_src dst=8.8.8.8
ipv4     2 udp      17 20 src=192.168.1.10 dst=192.168.1.1 sport=50000 dport=443 bytes=5000 src=192.168.1.1 dst=192.168.1.10 sport=443 dport=50000 bytes=90000
ipv4     2 tcp      6 299 ESTABLISHED src=192.168.1.10 dst=1.1.1.1 sport=44000 dport=443 src=1.1.1.1 dst=203.0.113.1 sport=443 dport=44000 [ASSURED]
''';

        final flows = ConntrackFlow.parseList(badAndNoBytes);
        expect(flows, hasLength(2));

        final agg = ConntrackFlow.aggregateByIp(
          flows,
          knownClientIps: {'192.168.1.10'},
          excludePeerIp: '192.168.1.1',
        );
        // Router self-polling flow skipped; flow without bytes= gives 0 bytes but 1 conn
        expect(agg['192.168.1.10']?.downBytes, 0);
        expect(agg['192.168.1.10']?.upBytes, 0);
        expect(agg['192.168.1.10']?.activeConnections, 1);
      },
    );

    test('Parses large 2000-line conntrack table cleanly', () {
      final buf = StringBuffer();
      for (int i = 0; i < 2000; i++) {
        buf.writeln(
          'ipv4     2 tcp      6 200 ESTABLISHED '
          'src=192.168.1.${10 + (i % 200)} dst=198.51.100.${i % 250} '
          'sport=${10000 + i} dport=443 packets=10 bytes=100 '
          'src=198.51.100.${i % 250} dst=203.0.113.1 sport=443 '
          'dport=${10000 + i} packets=20 bytes=2000 [ASSURED] zone=0',
        );
      }

      final flows = ConntrackFlow.parseList(buf.toString());
      expect(flows, hasLength(2000));
      final agg = ConntrackFlow.aggregateByIp(flows);
      expect(agg['192.168.1.10']?.activeConnections, 10);
      expect(agg['192.168.1.10']?.downBytes, 20000);
    });
  });

  group('RealApiService.fetchConntrackFlows RPC & Fallback Tests', () {
    test('Primary file.read success returns parsed flows', () async {
      final api = RealApiService(
        httpClientFactory: (useHttps, host) {
          final dio = Dio();
          dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
            return _jsonResponse({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {
                  'data':
                      'ipv4 2 tcp 6 200 ESTABLISHED '
                      'src=192.168.1.111 dst=1.1.1.1 sport=1111 dport=443 bytes=500 '
                      'src=1.1.1.1 dst=203.0.113.2 sport=443 dport=1111 bytes=9000\n',
                },
              ],
            });
          });
          return dio;
        },
      );

      final flows = await api.fetchConntrackFlows('192.168.1.1', 'sid', false);
      expect(flows, isNotNull);
      expect(flows, hasLength(1));
      expect(flows!.first.replyBytes, 9000);
    });

    test('Empty valid file returns empty list rather than null', () async {
      final api = RealApiService(
        httpClientFactory: (useHttps, host) {
          final dio = Dio();
          dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
            return _jsonResponse({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {'data': ''},
              ],
            });
          });
          return dio;
        },
      );

      final flows = await api.fetchConntrackFlows('192.168.1.1', 'sid', false);
      expect(flows, isNotNull);
      expect(flows, isEmpty);
    });

    test('Falls back to /proc/net/ip_conntrack on status 4 (not found)', () async {
      final pathsRead = <String>[];
      final api = RealApiService(
        httpClientFactory: (useHttps, host) {
          final dio = Dio();
          dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
            final decoded = jsonDecode(options.data as String) as Map;
            final params = (decoded['params'] as List)[3] as Map;
            final path = params['path'] as String;
            pathsRead.add(path);
            if (path == '/proc/net/nf_conntrack') {
              return _jsonResponse({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [4],
              });
            }
            return _jsonResponse({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {
                  'data':
                      'tcp 6 299 ESTABLISHED '
                      'src=192.168.1.111 dst=8.8.8.8 sport=2222 dport=80 bytes=100 '
                      'src=8.8.8.8 dst=203.0.113.2 sport=80 dport=2222 bytes=2000\n',
                },
              ],
            });
          });
          return dio;
        },
      );

      final flows = await api.fetchConntrackFlows('192.168.1.1', 'sid', false);
      expect(pathsRead, ['/proc/net/nf_conntrack', '/proc/net/ip_conntrack']);
      expect(flows, isNotNull);
      expect(flows, hasLength(1));
      expect(flows!.first.replyBytes, 2000);
    });

    test(
      'Falls back to execDirectCgi when rpcd exceeds 256KB file limit (status 8)',
      () async {
        var hitCgi = false;
        final api = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              if (options.path.contains('/cgi-bin/cgi-exec')) {
                hitCgi = true;
                return _textResponse(
                  'ipv4 2 tcp 6 200 ESTABLISHED '
                  'src=192.168.1.111 dst=8.8.8.8 sport=3333 dport=443 bytes=300 '
                  'src=8.8.8.8 dst=203.0.113.2 sport=443 dport=3333 bytes=75000\n',
                );
              }
              return _jsonResponse({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [8],
              });
            });
            return dio;
          },
        );

        final flows = await api.fetchConntrackFlows(
          '192.168.1.1',
          'sid',
          false,
        );
        expect(hitCgi, isTrue);
        expect(flows, isNotNull);
        expect(flows, hasLength(1));
        expect(flows!.first.replyBytes, 75000);
      },
    );

    test(
      'Returns null without hitting CGI on permission denied (status 6)',
      () async {
        var hitCgi = false;
        final api = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              if (options.path.contains('/cgi-bin/cgi-exec')) {
                hitCgi = true;
              }
              return _jsonResponse({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [6, <String, dynamic>{}],
              });
            });
            return dio;
          },
        );

        final flows = await api.fetchConntrackFlows(
          '192.168.1.1',
          'sid',
          false,
        );
        expect(hitCgi, isFalse);
        expect(flows, isNull);
      },
    );

    test(
      'Silent 4KB file.read truncation escalates to CGI and caches fast path',
      () async {
        final rpcMethods = <String>[];
        var cgiHits = 0;
        final truncatedSlice = _buildConntrackLines(20);
        expect(truncatedSlice.length, greaterThanOrEqualTo(3500));

        final fullTable =
            '$truncatedSlice${_buildConntrackLines(5, clientIp: '10.0.0.2', startPort: 50000, replyBytesPerFlow: 250000, hwOffload: true)}';

        final api = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              if (options.path.contains('/cgi-bin/cgi-exec')) {
                cgiHits++;
                return _textResponse(fullTable);
              }
              final decoded = jsonDecode(options.data as String) as Map;
              final p = decoded['params'] as List;
              rpcMethods.add('${p[1]}.${p[2]}');
              return _jsonResponse({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [
                  0,
                  {'data': truncatedSlice},
                ],
              });
            });
            return dio;
          },
        );

        // Poll 1: detects ~4KB truncation -> escalates to CGI -> finds wired flows beyond line 19
        final flows1 = await api.fetchConntrackFlows(
          '10.0.0.1',
          'sid_v1',
          false,
        );
        expect(rpcMethods, ['file.read']);
        expect(cgiHits, 1);
        expect(flows1, hasLength(25));
        expect(flows1!.where((f) => f.origSrc == '10.0.0.2'), hasLength(5));

        // Poll 2 (even with rotated sysauth token): skips file.read, hits CGI directly
        rpcMethods.clear();
        final flows2 = await api.fetchConntrackFlows(
          '10.0.0.1',
          'sid_v2_rotated',
          false,
        );
        expect(rpcMethods, isEmpty);
        expect(cgiHits, 2);
        expect(flows2, hasLength(25));
      },
    );

    test(
      'Small legitimate file.read (< 3500B) stays on file.read until table grows',
      () async {
        final smallTable = _buildConntrackLines(10, replyBytesPerFlow: 4000);
        expect(smallTable.length, lessThan(3500));
        final largeTable = _buildConntrackLines(24, replyBytesPerFlow: 9000);
        var currentFileRead = smallTable;
        var cgiHits = 0;

        final api = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              if (options.path.contains('/cgi-bin/cgi-exec')) {
                cgiHits++;
                return _textResponse(largeTable);
              }
              return _jsonResponse({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [
                  0,
                  {'data': currentFileRead},
                ],
              });
            });
            return dio;
          },
        );

        // Poll 1 & 2 on small table never touch CGI
        final flows1 = await api.fetchConntrackFlows('10.0.0.1', 'sid', false);
        final flows2 = await api.fetchConntrackFlows('10.0.0.1', 'sid', false);
        expect(flows1, hasLength(10));
        expect(flows2, hasLength(10));
        expect(cgiHits, 0);

        // Poll 3 grows past 3500 bytes -> escalates cleanly to CGI
        currentFileRead = _buildConntrackLines(20);
        final flows3 = await api.fetchConntrackFlows('10.0.0.1', 'sid', false);
        expect(cgiHits, 1);
        expect(flows3, hasLength(24));
      },
    );

    test(
      'CGI unavailable falls back to file.exec (params -> args) and upgrades on status 8',
      () async {
        final truncatedSlice = _buildConntrackLines(20);
        final fullTable =
            '$truncatedSlice${_buildConntrackLines(3, clientIp: '10.0.0.5', replyBytesPerFlow: 8888)}';
        var cgiEnabled = false;
        var fileExecStatus8 = false;
        final execKeysUsed = <String>[];

        final api = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              if (options.path.contains('/cgi-bin/cgi-exec')) {
                if (!cgiEnabled) {
                  return _textResponse('Forbidden', statusCode: 403);
                }
                return _textResponse(fullTable);
              }
              final decoded = jsonDecode(options.data as String) as Map;
              final p = decoded['params'] as List;
              final method = '${p[1]}.${p[2]}';
              final argMap = p[3] as Map;
              if (method == 'file.read') {
                return _jsonResponse({
                  'jsonrpc': '2.0',
                  'id': 1,
                  'result': [
                    0,
                    {'data': truncatedSlice},
                  ],
                });
              }
              if (method == 'file.exec') {
                if (fileExecStatus8) {
                  return _jsonResponse({
                    'jsonrpc': '2.0',
                    'id': 1,
                    'result': [8],
                  });
                }
                if (argMap.containsKey('params')) {
                  execKeysUsed.add('params');
                  // Simulate legacy rpcd ignoring 'params' key (empty stdout)
                  return _jsonResponse({
                    'jsonrpc': '2.0',
                    'id': 1,
                    'result': [
                      0,
                      {'code': 0, 'stdout': ''},
                    ],
                  });
                }
                if (argMap.containsKey('args')) {
                  execKeysUsed.add('args');
                  return _jsonResponse({
                    'jsonrpc': '2.0',
                    'id': 1,
                    'result': [
                      0,
                      {'code': 0, 'stdout': fullTable},
                    ],
                  });
                }
              }
              return _jsonResponse({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [1],
              });
            });
            return dio;
          },
        );

        // Poll 1: CGI 403 -> tries file.exec params (empty) -> falls back to args -> caches fileExecArgs
        final flows1 = await api.fetchConntrackFlows(
          '192.168.1.1',
          'sid',
          false,
        );
        expect(execKeysUsed, ['params', 'args']);
        expect(flows1, hasLength(23));

        // Poll 2: cached fileExecArgs uses 'args' directly in 1 RPC
        execKeysUsed.clear();
        final flows2 = await api.fetchConntrackFlows(
          '192.168.1.1',
          'sid',
          false,
        );
        expect(execKeysUsed, ['args']);
        expect(flows2, hasLength(23));

        // Poll 3: file.exec hits status 8 (>256 KB) -> upgrades to CGI and caches cgiExec
        fileExecStatus8 = true;
        cgiEnabled = true;
        final flows3 = await api.fetchConntrackFlows(
          '192.168.1.1',
          'sid',
          false,
        );
        expect(flows3, hasLength(23));
      },
    );

    test(
      'Empty CGI on warm path settles idle 0-flow router back on file.read without broken cache',
      () async {
        final truncatedSlice = _buildConntrackLines(20);
        var cgiBody =
            '$truncatedSlice${_buildConntrackLines(2, clientIp: '10.0.0.2')}';
        var fileReadBody = truncatedSlice;
        var cgiHits = 0;
        var fileReadHits = 0;

        final api = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              if (options.path.contains('/cgi-bin/cgi-exec')) {
                cgiHits++;
                return _textResponse(cgiBody);
              }
              fileReadHits++;
              return _jsonResponse({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [
                  0,
                  {'data': fileReadBody},
                ],
              });
            });
            return dio;
          },
        );

        // Poll 1: warms cgiExec
        final flows1 = await api.fetchConntrackFlows('10.0.0.1', 'sid', false);
        expect(flows1, hasLength(22));
        expect(cgiHits, 1);

        // Poll 2: all connections closed -> CGI returns "" -> re-probes via file.read ("") -> returns []
        cgiBody = '';
        fileReadBody = '';
        final flows2 = await api.fetchConntrackFlows('10.0.0.1', 'sid', false);
        expect(flows2, isNotNull);
        expect(flows2, isEmpty);
        expect(cgiHits, 2);

        // Poll 3: stays on fast file.read while idle (0 additional CGI calls)
        fileReadHits = 0;
        final flows3 = await api.fetchConntrackFlows('10.0.0.1', 'sid', false);
        expect(flows3, isEmpty);
        expect(fileReadHits, 1);
        expect(cgiHits, 2);
      },
    );

    test(
      'Partial truncated file.read data returned gracefully when both CGI and file.exec fail',
      () async {
        final truncatedSlice = _buildConntrackLines(20, clientIp: '10.0.0.8');

        final api = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              if (options.path.contains('/cgi-bin/cgi-exec')) {
                return _textResponse('Forbidden', statusCode: 403);
              }
              final decoded = jsonDecode(options.data as String) as Map;
              final p = decoded['params'] as List;
              final method = '${p[1]}.${p[2]}';
              if (method == 'file.read') {
                return _jsonResponse({
                  'jsonrpc': '2.0',
                  'id': 1,
                  'result': [
                    0,
                    {'data': truncatedSlice},
                  ],
                });
              }
              // file.exec denied
              return _jsonResponse({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [6],
              });
            });
            return dio;
          },
        );

        final flows = await api.fetchConntrackFlows('10.0.0.1', 'sid', false);
        expect(flows, isNotNull);
        expect(flows, hasLength(20));
      },
    );
  });

  group('BandwidthMonitorController Wired Conntrack Integration Tests', () {
    test(
      'Wired client shows real live download/upload speeds without nlbwmon',
      () async {
        final api = _ConntrackTestMockApiService();
        var phase = 0;
        api.conntrackFlowsProvider = () {
          if (phase == 0) {
            return const [
              ConntrackFlow(
                flowKey: 'f1',
                protocol: 'tcp',
                origSrc: '192.168.1.111',
                origDst: '93.184.216.34',
                replySrc: '93.184.216.34',
                replyDst: '203.0.113.10',
                origBytes: 100000,
                replyBytes: 5000000,
              ),
            ];
          }
          return const [
            ConntrackFlow(
              flowKey: 'f1',
              protocol: 'tcp',
              origSrc: '192.168.1.111',
              origDst: '93.184.216.34',
              replySrc: '93.184.216.34',
              replyDst: '203.0.113.10',
              origBytes: 350000, // +250 KB upload
              replyBytes: 9000000, // +4 MB download
            ),
          ];
        };

        final wiredClient = Client(
          ipAddress: '192.168.1.111',
          macAddress: 'AA:BB:CC:DD:EE:11',
          hostname: 'Wired-Workstation',
          connectionType: ConnectionType.wired,
          isConnected: true,
        );

        final container = _createTestContainer(
          api: api,
          clients: [wiredClient],
        );
        final controller = container.read(bandwidthMonitorProvider.notifier);

        await controller.refreshData();
        var state = container.read(bandwidthMonitorProvider);
        expect(state.devices, hasLength(1));
        expect(state.devices.first.downloadSpeed, 0.0);
        expect(state.devices.first.uploadSpeed, 0.0);
        expect(state.devices.first.totalDownloaded, 5000000);
        expect(state.devices.first.totalUploaded, 100000);

        await Future<void>.delayed(const Duration(milliseconds: 450));
        phase = 1;
        await controller.pollTick();

        state = container.read(bandwidthMonitorProvider);
        final dev = state.devices.first;
        expect(dev.downloadSpeed, greaterThan(1000000.0));
        expect(dev.uploadSpeed, greaterThan(50000.0));
        expect(dev.totalDownloaded, 9000000);
        expect(dev.totalUploaded, 350000);
        expect(dev.activeConnections, 1);
        expect(state.summary.totalDownloadSpeed, dev.downloadSpeed);
        expect(state.summary.totalUploadSpeed, dev.uploadSpeed);
        expect(state.summary.activeTrafficDevicesCount, 1);
        expect(
          state.usageStats.any(
            (u) =>
                u.mac == 'AA:BB:CC:DD:EE:11' &&
                u.downloadBytes == 9000000 &&
                u.uploadBytes == 350000,
          ),
          isTrue,
        );
      },
    );

    test(
      'Handles flow expiration churn without losing deltas or shrinking cumulative bytes',
      () async {
        final api = _ConntrackTestMockApiService();
        var phase = 0;
        api.conntrackFlowsProvider = () {
          if (phase == 0) {
            return const [
              ConntrackFlow(
                flowKey: 'old_big',
                protocol: 'tcp',
                origSrc: '192.168.1.111',
                origDst: '1.1.1.1',
                replySrc: '1.1.1.1',
                replyDst: '203.0.113.10',
                origBytes: 1000000,
                replyBytes: 100000000, // 100 MB finishing flow
              ),
              ConntrackFlow(
                flowKey: 'stay',
                protocol: 'tcp',
                origSrc: '192.168.1.111',
                origDst: '8.8.8.8',
                replySrc: '8.8.8.8',
                replyDst: '203.0.113.10',
                origBytes: 10000,
                replyBytes: 1000000,
              ),
            ];
          }
          // old_big expired and vanished; stay grew +1 MB; new_flow transferred 3 MB
          return const [
            ConntrackFlow(
              flowKey: 'stay',
              protocol: 'tcp',
              origSrc: '192.168.1.111',
              origDst: '8.8.8.8',
              replySrc: '8.8.8.8',
              replyDst: '203.0.113.10',
              origBytes: 60000,
              replyBytes: 2000000,
            ),
            ConntrackFlow(
              flowKey: 'new_flow',
              protocol: 'tcp',
              origSrc: '192.168.1.111',
              origDst: '9.9.9.9',
              replySrc: '9.9.9.9',
              replyDst: '203.0.113.10',
              origBytes: 200000,
              replyBytes: 3000000,
            ),
          ];
        };

        final wiredClient = Client(
          ipAddress: '192.168.1.111',
          macAddress: 'AA:BB:CC:DD:EE:11',
          hostname: 'Wired-PC',
          connectionType: ConnectionType.wired,
          isConnected: true,
        );

        final container = _createTestContainer(
          api: api,
          clients: [wiredClient],
        );
        final controller = container.read(bandwidthMonitorProvider.notifier);

        await controller.refreshData();
        await Future<void>.delayed(const Duration(milliseconds: 450));
        phase = 1;
        await controller.pollTick();

        final dev = container.read(bandwidthMonitorProvider).devices.first;
        // Delta = 1M (stay) + 3M (new_flow) = 4M downloaded -> must NOT be 0
        expect(dev.downloadSpeed, greaterThan(1000000.0));
        expect(dev.uploadSpeed, greaterThan(100000.0));
        // Cumulative total must NOT regress below initial 101 MB (101M + 4M = 105M)
        expect(dev.totalDownloaded, 105000000);
        expect(dev.totalUploaded, 1260000);
      },
    );

    test(
      'Transient conntrack failure preserves baseline and avoids fake spike on recovery',
      () async {
        final api = _ConntrackTestMockApiService();
        var phase = 0;
        api.conntrackFlowsProvider = () {
          if (phase == 0) {
            return const [
              ConntrackFlow(
                flowKey: 'f1',
                protocol: 'tcp',
                origSrc: '192.168.1.111',
                origDst: '1.1.1.1',
                replySrc: '1.1.1.1',
                replyDst: '203.0.113.10',
                origBytes: 500000,
                replyBytes: 50000000,
              ),
            ];
          }
          if (phase == 1) {
            // Simulate temporary RPC failure
            return null;
          }
          return const [
            ConntrackFlow(
              flowKey: 'f1',
              protocol: 'tcp',
              origSrc: '192.168.1.111',
              origDst: '1.1.1.1',
              replySrc: '1.1.1.1',
              replyDst: '203.0.113.10',
              origBytes: 550000, // +50 KB over total elapsed (~0.9s)
              replyBytes: 51000000, // +1 MB over total elapsed (~0.9s)
            ),
          ];
        };

        final wiredClient = Client(
          ipAddress: '192.168.1.111',
          macAddress: 'AA:BB:CC:DD:EE:11',
          hostname: 'Wired-PC',
          connectionType: ConnectionType.wired,
          isConnected: true,
        );

        final container = _createTestContainer(
          api: api,
          clients: [wiredClient],
        );
        final controller = container.read(bandwidthMonitorProvider.notifier);

        await controller.refreshData();
        await Future<void>.delayed(const Duration(milliseconds: 450));

        phase = 1;
        await controller.pollTick();
        var dev = container.read(bandwidthMonitorProvider).devices.first;
        expect(dev.downloadSpeed, 0.0);
        // Cumulative counter preserved during failure (not wiped to 0)
        expect(dev.totalDownloaded, 50000000);

        await Future<void>.delayed(const Duration(milliseconds: 450));
        phase = 2;
        await controller.pollTick();
        dev = container.read(bandwidthMonitorProvider).devices.first;
        // True ~1 MB/0.9s (~1.1 MB/s), nowhere near a 51 MB/s spike
        expect(dev.downloadSpeed, greaterThan(200000.0));
        expect(dev.downloadSpeed, lessThan(5000000.0));
        expect(dev.totalDownloaded, 51000000);
      },
    );

    test(
      'nlbwmon installed fixes inverted rx/tx direction while live speed still streams from conntrack',
      () async {
        final api = _ConntrackTestMockApiService()
          ..nlbwmonInstalled = true
          ..customNlbwmonReport = const NlbwmonReport(
            columns: ['mac', 'ip', 'conns', 'rx_bytes', 'tx_bytes'],
            records: [
              NlbwmonHostRecord(
                mac: 'AA:BB:CC:DD:EE:11',
                ip: '192.168.1.111',
                conns: 14,
                rxBytes: 800000000, // 800 MB downloaded by host
                txBytes: 120000000, // 120 MB uploaded by host
              ),
            ],
          );

        var phase = 0;
        api.conntrackFlowsProvider = () => [
          ConntrackFlow(
            flowKey: 'f1',
            protocol: 'tcp',
            origSrc: '192.168.1.111',
            origDst: '8.8.8.8',
            replySrc: '8.8.8.8',
            replyDst: '203.0.113.10',
            origBytes: phase == 0 ? 1000 : 101000,
            replyBytes: phase == 0 ? 10000 : 2010000,
          ),
        ];

        final wiredClient = Client(
          ipAddress: '192.168.1.111',
          macAddress: 'AA:BB:CC:DD:EE:11',
          hostname: 'Wired-PC',
          connectionType: ConnectionType.wired,
          isConnected: true,
        );

        final container = _createTestContainer(
          api: api,
          clients: [wiredClient],
        );
        final controller = container.read(bandwidthMonitorProvider.notifier);

        await controller.refreshData();
        var dev = container.read(bandwidthMonitorProvider).devices.first;
        // Direction fix verified: rxBytes=download (800M), txBytes=upload (120M)
        expect(dev.totalDownloaded, 800000000);
        expect(dev.totalUploaded, 120000000);

        await Future<void>.delayed(const Duration(milliseconds: 450));
        phase = 1;
        await controller.pollTick();
        dev = container.read(bandwidthMonitorProvider).devices.first;
        // Even with static nlbwmon snapshot, conntrack keeps live speeds active
        expect(dev.downloadSpeed, greaterThan(1000000.0));
        expect(dev.uploadSpeed, greaterThan(50000.0));
        expect(dev.totalDownloaded, 802000000);
        expect(dev.totalUploaded, 120100000);
        expect(dev.activeConnections, 14);
      },
    );

    test(
      'Wireless client with station stats is unaffected by conntrack data',
      () async {
        final api = _ConntrackTestMockApiService();
        var phase = 0;
        api.conntrackFlowsProvider = () => [
          ConntrackFlow(
            flowKey: 'wf1',
            protocol: 'tcp',
            origSrc: '192.168.1.100',
            origDst: '8.8.8.8',
            replySrc: '8.8.8.8',
            replyDst: '203.0.113.10',
            origBytes: phase == 0 ? 0 : 9999999,
            replyBytes: phase == 0 ? 0 : 99999999,
          ),
        ];

        final wirelessPhone = Client(
          ipAddress: '192.168.1.100',
          macAddress: '11:22:33:44:55:00',
          hostname: 'Phone-WiFi',
          connectionType: ConnectionType.wireless,
          isConnected: true,
          rxBytes: 1000, // station upload
          txBytes: 5000, // station download
        );

        final container = _createTestContainer(
          api: api,
          clients: [wirelessPhone],
        );
        final controller = container.read(bandwidthMonitorProvider.notifier);

        await controller.refreshData();
        await Future<void>.delayed(const Duration(milliseconds: 450));

        // Station counters stayed constant (1000 / 5000) while conntrack changed wildly
        phase = 1;
        await controller.pollTick();

        final dev = container.read(bandwidthMonitorProvider).devices.first;
        expect(dev.totalDownloaded, 5000);
        expect(dev.totalUploaded, 1000);
        expect(dev.downloadSpeed, 0.0);
        expect(dev.uploadSpeed, 0.0);
      },
    );

    test(
      'Offline wired client does not leak into live devices or inherit conntrack traffic',
      () async {
        final api = _ConntrackTestMockApiService();
        api.conntrackFlowsProvider = () => const [
          ConntrackFlow(
            flowKey: 'f1',
            protocol: 'tcp',
            origSrc: '192.168.1.111',
            origDst: '8.8.8.8',
            replySrc: '8.8.8.8',
            replyDst: '203.0.113.10',
            origBytes: 10000,
            replyBytes: 500000,
          ),
        ];

        final offlineWired = Client(
          ipAddress: '192.168.1.111',
          macAddress: 'AA:BB:CC:DD:EE:99',
          hostname: 'Offline-Desktop',
          connectionType: ConnectionType.wired,
          isConnected: false,
          isStaticLease: true,
        );

        final container = _createTestContainer(
          api: api,
          clients: [offlineWired],
        );
        final controller = container.read(bandwidthMonitorProvider.notifier);

        await controller.refreshData();
        final state = container.read(bandwidthMonitorProvider);
        expect(state.devices, isEmpty);
        final offlineStats = state.usageStats.firstWhere(
          (u) => u.mac == 'AA:BB:CC:DD:EE:99',
        );
        expect(offlineStats.totalBytes, 0);
        expect(offlineStats.isConnected, isFalse);
      },
    );

    test(
      'Tracks inbound DNAT, IPv6 traffic, and ignores router management self-traffic',
      () async {
        final api = _ConntrackTestMockApiService();
        var phase = 0;
        api.conntrackFlowsProvider = () {
          final delta = phase == 0 ? 0 : 2000000;
          return [
            // Router polling self-traffic (should be excluded)
            ConntrackFlow(
              flowKey: 'self',
              protocol: 'tcp',
              origSrc: '192.168.1.111',
              origDst: '192.168.1.1',
              replySrc: '192.168.1.1',
              replyDst: '192.168.1.111',
              origBytes: 500 + delta * 10,
              replyBytes: 500 + delta * 10,
            ),
            // Inbound DNAT flow
            ConntrackFlow(
              flowKey: 'dnat',
              protocol: 'tcp',
              origSrc: '203.0.113.99',
              origDst: '172.16.0.2',
              replySrc: '192.168.1.111',
              replyDst: '203.0.113.99',
              origBytes: 1000 + delta, // client download
              replyBytes: 200 + (delta ~/ 4), // client upload
            ),
            // IPv6 flow
            ConntrackFlow(
              flowKey: 'v6',
              protocol: 'tcp',
              origSrc: '2401:4900::10',
              origDst: '2606:4700:4700::1111',
              replySrc: '2606:4700:4700::1111',
              replyDst: '2401:4900::10',
              origBytes: 300 + (delta ~/ 4), // client upload
              replyBytes: 2000 + delta, // client download
            ),
          ];
        };

        final dualStackWired = Client(
          ipAddress: '192.168.1.111',
          macAddress: 'AA:BB:CC:DD:EE:11',
          hostname: 'Homeserver',
          connectionType: ConnectionType.wired,
          isConnected: true,
          ipv6Addresses: const ['fe80::1', '2401:4900::10/64'],
        );

        final container = _createTestContainer(
          api: api,
          clients: [dualStackWired],
        );
        final controller = container.read(bandwidthMonitorProvider.notifier);

        await controller.refreshData();
        var dev = container.read(bandwidthMonitorProvider).devices.first;
        // Self-traffic excluded: total = 1000 + 2000 down, 200 + 300 up
        expect(dev.totalDownloaded, 3000);
        expect(dev.totalUploaded, 500);

        await Future<void>.delayed(const Duration(milliseconds: 450));
        phase = 1;
        await controller.pollTick();
        dev = container.read(bandwidthMonitorProvider).devices.first;
        expect(dev.totalDownloaded, 4003000);
        expect(dev.totalUploaded, 1000500);
        expect(dev.downloadSpeed, greaterThan(2000000.0));
        expect(dev.uploadSpeed, greaterThan(500000.0));
      },
    );

    test(
      'Concurrent pollTick handles slow conntrack/client overlap and nlbwmon CTRZERO reset',
      () async {
        final api = _ConntrackTestMockApiService()
          ..nlbwmonInstalled = true
          ..conntrackFetchDelay = const Duration(milliseconds: 120)
          ..customNlbwmonReport = const NlbwmonReport(
            columns: ['mac', 'ip', 'conns', 'rx_bytes', 'tx_bytes'],
            records: [
              NlbwmonHostRecord(
                mac: 'E4:A8:DF:CA:41:8C',
                ip: '10.0.0.2',
                conns: 12,
                rxBytes: 100000000,
                txBytes: 10000000,
              ),
            ],
          );

        var phase = 0;
        api.conntrackFlowsProvider = () {
          if (phase == 0) {
            return const [
              ConntrackFlow(
                flowKey: 'speedtest1',
                protocol: 'tcp',
                origSrc: '10.0.0.2',
                origDst: '198.51.100.50',
                replySrc: '198.51.100.50',
                replyDst: '203.0.113.10',
                origBytes: 2000000,
                replyBytes: 50000000,
              ),
            ];
          }
          // nlbwmon CTRZERO zeroed the flow counter, and 8 MB downloaded since reset
          return const [
            ConntrackFlow(
              flowKey: 'speedtest1',
              protocol: 'tcp',
              origSrc: '10.0.0.2',
              origDst: '198.51.100.50',
              replySrc: '198.51.100.50',
              replyDst: '203.0.113.10',
              origBytes: 500000,
              replyBytes: 8000000,
            ),
          ];
        };

        final laptopEth = Client(
          ipAddress: '10.0.0.2',
          macAddress: 'E4:A8:DF:CA:41:8C',
          hostname: 'ncxLaptop-Eth',
          connectionType: ConnectionType.wired,
          isConnected: true,
        );

        // Client fetch finishes faster than conntrack (30ms < 120ms) — verifies
        // concurrent wait still supplies conntrack flows to _fetchConnectedDevices.
        final container = _createTestContainer(
          api: api,
          clients: [laptopEth],
          clientFetchDelay: const Duration(milliseconds: 30),
        );
        final controller = container.read(bandwidthMonitorProvider.notifier);

        await controller.refreshData();
        await Future<void>.delayed(const Duration(milliseconds: 450));

        phase = 1;
        await controller.pollTick();
        final dev = container.read(bandwidthMonitorProvider).devices.first;
        // Delta after CTRZERO = 8M download, 500K upload over ~0.57s -> >10 MB/s
        expect(dev.downloadSpeed, greaterThan(5000000.0));
        expect(dev.uploadSpeed, greaterThan(300000.0));
        // Cumulative total must grow (100M + 8M = 108M)
        expect(dev.totalDownloaded, 108000000);
        expect(dev.totalUploaded, 10500000);
      },
    );
  });
}
