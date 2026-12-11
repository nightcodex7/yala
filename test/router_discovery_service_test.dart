// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/screens/login_screen.dart';
import 'package:yet_another_luci_app/screens/manage_routers_screen.dart';
import 'package:yet_another_luci_app/services/router_discovery_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/utils/gateway_utils.dart';
import 'package:yet_another_luci_app/widgets/router_discovery_sheet.dart';

class _FakeSocket extends Fake implements Socket {
  final VoidCallback onDestroy;

  _FakeSocket({required this.onDestroy});

  @override
  void destroy() {
    onDestroy();
  }

  @override
  Future<void> close() async {}
}

class _TestDiscoveryHttpAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _TestDiscoveryHttpAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _htmlResponse(
  String body, {
  int statusCode = 200,
  Map<String, List<String>>? headers,
}) {
  return ResponseBody.fromString(
    body,
    statusCode,
    headers:
        headers ??
        {
          Headers.contentTypeHeader: ['text/html'],
        },
  );
}

ResponseBody _jsonResponse(
  Map<String, dynamic> payload, {
  int statusCode = 200,
}) {
  return ResponseBody.fromString(
    jsonEncode(payload),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

void main() {
  group('RFC-1918 & Subnet Target Generation', () {
    test('GatewayUtils.isRfc1918Ipv4 accepts only RFC-1918 ranges', () {
      expect(GatewayUtils.isRfc1918Ipv4('192.168.1.1'), isTrue);
      expect(GatewayUtils.isRfc1918Ipv4('10.0.0.42'), isTrue);
      expect(GatewayUtils.isRfc1918Ipv4('172.16.0.1'), isTrue);
      expect(GatewayUtils.isRfc1918Ipv4('172.31.255.254'), isTrue);

      // Non-RFC-1918 must be rejected
      expect(GatewayUtils.isRfc1918Ipv4('8.8.8.8'), isFalse);
      expect(GatewayUtils.isRfc1918Ipv4('1.1.1.1'), isFalse);
      expect(GatewayUtils.isRfc1918Ipv4('172.15.0.1'), isFalse);
      expect(GatewayUtils.isRfc1918Ipv4('172.32.0.1'), isFalse);
      expect(GatewayUtils.isRfc1918Ipv4('100.64.0.1'), isFalse);
      expect(GatewayUtils.isRfc1918Ipv4('169.254.1.1'), isFalse);
      expect(GatewayUtils.isRfc1918Ipv4('127.0.0.1'), isFalse);
      expect(GatewayUtils.isRfc1918Ipv4('not-an-ip'), isFalse);
    });

    test(
      'buildSubnetScanTargets orders .1, .254, .2..10 first, excludes self, and caps at /24',
      () {
        final targets = RouterDiscoveryService.buildSubnetScanTargets(
          '192.168.10.50',
        );
        expect(targets.length, equals(253));
        expect(
          targets.take(11).toList(),
          equals([
            '192.168.10.1',
            '192.168.10.254',
            '192.168.10.2',
            '192.168.10.3',
            '192.168.10.4',
            '192.168.10.5',
            '192.168.10.6',
            '192.168.10.7',
            '192.168.10.8',
            '192.168.10.9',
            '192.168.10.10',
          ]),
        );
        expect(targets.contains('192.168.10.50'), isFalse);
        expect(targets.contains('192.168.10.0'), isFalse);
        expect(targets.contains('192.168.10.255'), isFalse);

        // Self is .2 -> excluded cleanly
        final selfAtTwo = RouterDiscoveryService.buildSubnetScanTargets(
          '10.0.0.2',
        );
        expect(selfAtTwo.length, equals(253));
        expect(selfAtTwo.contains('10.0.0.2'), isFalse);
        expect(selfAtTwo.first, equals('10.0.0.1'));

        // Public IP -> rejected
        expect(
          RouterDiscoveryService.buildSubnetScanTargets('8.8.8.8'),
          isEmpty,
        );
      },
    );
  });

  group('Phase 1 TCP Port Scan Tests', () {
    test(
      'Discovers open port 80/443 hosts, skips closed hosts, respects concurrency cap, and destroys sockets',
      () async {
        int activeSockets = 0;
        int peakSockets = 0;
        int destroyedCount = 0;

        final service = RouterDiscoveryService(
          socketConnector: (host, port, timeout) async {
            activeSockets++;
            if (activeSockets > peakSockets) {
              peakSockets = activeSockets;
            }
            await Future<void>.delayed(const Duration(milliseconds: 5));
            try {
              if ((host == '192.168.1.1' && port == 80) ||
                  (host == '192.168.1.2' && port == 443) ||
                  (host == '192.168.1.3' && (port == 80 || port == 443))) {
                return _FakeSocket(onDestroy: () => destroyedCount++);
              }
              throw const SocketException('Connection refused');
            } finally {
              activeSockets--;
            }
          },
        );

        final openHosts = await service.probeOpenPorts([
          '192.168.1.1',
          '192.168.1.2',
          '192.168.1.3',
          '192.168.1.4',
          '192.168.1.5',
        ], maxConcurrentSockets: 4);

        expect(peakSockets, lessThanOrEqualTo(4));
        expect(openHosts.length, equals(3));
        expect(destroyedCount, equals(4)); // 1.1:80, 1.2:443, 1.3:80, 1.3:443
        expect(
          openHosts.firstWhere((h) => h.ipAddress == '192.168.1.1').port80Open,
          isTrue,
        );
        expect(
          openHosts.firstWhere((h) => h.ipAddress == '192.168.1.2').port443Open,
          isTrue,
        );
      },
    );

    test(
      'Scan cancellation mid-flight unblocks immediately and cleans up late/active sockets',
      () async {
        int destroyedCount = 0;
        final pendingSocketCompleter = Completer<Socket>();
        final cancelToken = DiscoveryCancelToken();

        final service = RouterDiscoveryService(
          socketConnector: (host, port, timeout) {
            // Hold connections open until test completes
            return pendingSocketCompleter.future;
          },
        );

        final scanFuture = service.probeOpenPorts([
          '192.168.1.1',
          '192.168.1.2',
        ], cancelToken: cancelToken);

        await Future<void>.delayed(const Duration(milliseconds: 10));
        cancelToken.cancel();

        final result = await scanFuture;
        expect(result, isEmpty);

        // Even if the underlying socket resolves late after cancel, it must be destroyed cleanly
        pendingSocketCompleter.complete(
          _FakeSocket(onDestroy: () => destroyedCount++),
        );
        await Future<void>.delayed(Duration.zero);
        expect(destroyedCount, greaterThan(0));
      },
    );
  });

  group('Phase 2 OpenWrt/LuCI Fingerprinting Tests', () {
    test(
      'Matches GET /cgi-bin/luci/ with x-luci-login-required on 403 and extracts clean router hostname label',
      () async {
        final service = RouterDiscoveryService(
          httpClientFactory: (ip, useHttps) {
            final dio = Dio();
            dio.httpClientAdapter = _TestDiscoveryHttpAdapter((options) async {
              return _htmlResponse(
                '<html><head><title>ncxRouter | Overview</title></head></html>',
                statusCode: 403,
                headers: {
                  'x-luci-login-required': ['yes'],
                  Headers.contentTypeHeader: ['text/html'],
                },
              );
            });
            return dio;
          },
        );

        final router = await service.fingerprintHost(
          '10.0.0.1',
          port80Open: true,
          port443Open: true,
        );
        expect(router, isNotNull);
        expect(router!.useHttps, isFalse);
        expect(router.formattedAddress, equals('10.0.0.1'));
        expect(router.label, equals('ncxRouter'));
      },
    );

    test('Matches GET /cgi-bin/luci/ with Server: uhttpd header', () async {
      final service = RouterDiscoveryService(
        httpClientFactory: (ip, useHttps) {
          final dio = Dio();
          dio.httpClientAdapter = _TestDiscoveryHttpAdapter((options) async {
            return _htmlResponse(
              '<html><head><title>OpenWrt - LuCI</title></head></html>',
              statusCode: 200,
              headers: {
                'server': ['uhttpd'],
                Headers.contentTypeHeader: ['text/html'],
              },
            );
          });
          return dio;
        },
      );

      final router = await service.fingerprintHost(
        '192.168.1.1',
        port80Open: true,
        port443Open: true,
      );
      expect(router, isNotNull);
      expect(router!.useHttps, isFalse);
      expect(router.formattedAddress, equals('192.168.1.1'));
      expect(router.label, equals('OpenWrt'));
    });

    test(
      'Follows HTTP->HTTPS redirect on GET /cgi-bin/luci/ and returns https:// address',
      () async {
        final service = RouterDiscoveryService(
          httpClientFactory: (ip, useHttps) {
            final dio = Dio();
            dio.httpClientAdapter = _TestDiscoveryHttpAdapter((options) async {
              if (!useHttps) {
                return _htmlResponse(
                  '',
                  statusCode: 302,
                  headers: {
                    'location': ['https://$ip/cgi-bin/luci/'],
                  },
                );
              }
              return _htmlResponse(
                '<html><title>Router2 - LuCI</title><link href="/luci-static/bootstrap/cascade.css"></html>',
                statusCode: 200,
              );
            });
            return dio;
          },
        );

        final router = await service.fingerprintHost(
          '192.168.1.2',
          port80Open: true,
          port443Open: true,
        );
        expect(router, isNotNull);
        expect(router!.useHttps, isTrue);
        expect(router.formattedAddress, equals('https://192.168.1.2'));
        expect(router.label, equals('Router2'));
      },
    );

    test(
      'Falls back to known-bad session.login probe on ambiguous 200 HTML response (OpenWrt 19.07 rpcd)',
      () async {
        final probedPaths = <String>[];
        dynamic capturedLoginParams;

        final service = RouterDiscoveryService(
          httpClientFactory: (ip, useHttps) {
            final dio = Dio();
            dio.httpClientAdapter = _TestDiscoveryHttpAdapter((options) async {
              probedPaths.add(options.uri.path);
              if (options.uri.path == '/cgi-bin/luci/') {
                // Ambiguous 200 without uhttpd/LuCI headers or HTML markers
                return _htmlResponse(
                  '<html><body>Loading...</body></html>',
                  statusCode: 200,
                );
              }
              if (options.uri.path == '/cgi-bin/luci/admin/ubus') {
                final decoded = jsonDecode(options.data as String) as Map;
                capturedLoginParams = decoded['params'];
                return _jsonResponse({
                  'jsonrpc': '2.0',
                  'id': 1,
                  'result': null,
                  'error': {'code': -32002, 'message': 'Access Denied'},
                });
              }
              return _htmlResponse('Not Found', statusCode: 404);
            });
            return dio;
          },
        );

        final router = await service.fingerprintHost(
          '192.168.1.3',
          port80Open: true,
          port443Open: false,
        );
        expect(router, isNotNull);
        expect(
          probedPaths,
          equals(['/cgi-bin/luci/', '/cgi-bin/luci/admin/ubus']),
        );
        // Must NEVER call unauthenticated luci.getFeatures (disallowed in 19.07)
        expect(capturedLoginParams[1], equals('session'));
        expect(capturedLoginParams[2], equals('login'));
        expect(capturedLoginParams[3]['username'], equals('__yala_probe__'));
      },
    );

    test(
      'Discards non-LuCI devices cleanly (printer / generic web server)',
      () async {
        final service = RouterDiscoveryService(
          httpClientFactory: (ip, useHttps) {
            final dio = Dio();
            dio.httpClientAdapter = _TestDiscoveryHttpAdapter((options) async {
              if (options.uri.path == '/cgi-bin/luci/') {
                return _htmlResponse(
                  '<html><title>HP LaserJet</title></html>',
                  statusCode: 200,
                );
              }
              return _htmlResponse('Not Found', statusCode: 404);
            });
            return dio;
          },
        );

        final router = await service.fingerprintHost(
          '192.168.1.50',
          port80Open: true,
          port443Open: false,
        );
        expect(router, isNull);
      },
    );
  });

  group('End-to-End Multi-Router Discovery & UI Sheet Tests', () {
    test(
      'discoverRouters finds main router + Dumb APs on subnet and skips cellular/public IPs',
      () async {
        final service = RouterDiscoveryService(
          localIpv4Provider: () async => ['192.168.1.100'],
          socketConnector: (host, port, timeout) async {
            if ((host == '192.168.1.1' && port == 80) ||
                (host == '192.168.1.2' && port == 443) ||
                (host == '192.168.1.20' && port == 80)) {
              return _FakeSocket(onDestroy: () {});
            }
            throw const SocketException('Refused');
          },
          httpClientFactory: (ip, useHttps) {
            final dio = Dio();
            dio.httpClientAdapter = _TestDiscoveryHttpAdapter((options) async {
              if (ip == '192.168.1.1' && options.uri.path == '/cgi-bin/luci/') {
                return _htmlResponse(
                  '<html><title>MainRouter - LuCI</title></html>',
                  headers: {
                    'server': ['uhttpd'],
                  },
                );
              }
              if (ip == '192.168.1.2' &&
                  useHttps &&
                  options.uri.path == '/cgi-bin/luci/') {
                return _htmlResponse(
                  '<html><title>UpstairsAP - LuCI</title></html>',
                  headers: {
                    'x-luci-login-required': ['yes'],
                  },
                );
              }
              // Non-LuCI web server at .20
              return _htmlResponse('Not Found', statusCode: 404);
            });
            return dio;
          },
        );

        final progressUpdates = <DiscoveryProgress>[];
        final result = await service.discoverRouters(
          onProgress: progressUpdates.add,
          maxConcurrentSockets: 16,
          tcpTimeout: const Duration(milliseconds: 50),
        );

        expect(result.hasActiveLanInterface, isTrue);
        expect(result.isPrivateLan, isTrue);
        expect(result.routers.length, equals(2));
        expect(
          result.routers.map((r) => r.formattedAddress).toList(),
          equals(['192.168.1.1', 'https://192.168.1.2']),
        );
        expect(progressUpdates, isNotEmpty);
      },
    );

    test(
      'discoverRouters reports non-RFC-1918 interface without scanning',
      () async {
        bool socketCalled = false;
        final service = RouterDiscoveryService(
          localIpv4Provider: () async => ['203.0.113.10'],
          socketConnector: (host, port, timeout) async {
            socketCalled = true;
            throw const SocketException('Should not run');
          },
        );

        final res = await service.discoverRouters();
        expect(res.hasActiveLanInterface, isTrue);
        expect(res.isPrivateLan, isFalse);
        expect(res.routers, isEmpty);
        expect(socketCalled, isFalse);
      },
    );

    testWidgets(
      'RouterDiscoverySheet displays discovered routers and returns tapped router',
      (WidgetTester tester) async {
        final fakeService = RouterDiscoveryService(
          localIpv4Provider: () async => ['192.168.1.99'],
          socketConnector: (host, port, timeout) async {
            if (host == '192.168.1.1' && port == 80) {
              return _FakeSocket(onDestroy: () {});
            }
            if (host == '192.168.1.2' && port == 443) {
              return _FakeSocket(onDestroy: () {});
            }
            throw const SocketException('Refused');
          },
          httpClientFactory: (ip, useHttps) {
            final dio = Dio();
            dio.httpClientAdapter = _TestDiscoveryHttpAdapter((options) async {
              if (ip == '192.168.1.1') {
                return _htmlResponse(
                  '<html><title>OpenWrt 19.07 - LuCI</title></html>',
                  headers: {
                    'server': ['uhttpd'],
                  },
                );
              }
              return _htmlResponse(
                '<html><title>Bedroom AP - LuCI</title></html>',
                headers: {
                  'x-luci-login-required': ['yes'],
                },
              );
            });
            return dio;
          },
        );

        DiscoveredRouter? selectedRouter;

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () async {
                      selectedRouter = await RouterDiscoverySheet.show(
                        context,
                        discoveryService: fakeService,
                      );
                    },
                    child: const Text('Open Discovery'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Discovery'));
        await tester.pumpAndSettle();

        expect(find.text('192.168.1.1'), findsOneWidget);
        expect(find.text('192.168.1.2'), findsOneWidget);
        expect(find.text('HTTP'), findsOneWidget);
        expect(find.text('HTTPS'), findsOneWidget);

        await tester.tap(find.text('192.168.1.2'));
        await tester.pumpAndSettle();

        expect(selectedRouter, isNotNull);
        expect(selectedRouter!.formattedAddress, equals('https://192.168.1.2'));
      },
    );

    testWidgets(
      'LoginScreen and ManageRoutersScreen expose on-demand Find Routers actions cleanly',
      (WidgetTester tester) async {
        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(360, 740);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // 1. LoginScreen under French locale + 1.45x text scaling -> zero overflow
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              locale: Locale('fr'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(1.45)),
                child: LoginScreen(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('login_find_routers_btn')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // 2. ManageRoutersScreen empty & populated states expose Find Routers actions
        final appState = AppState.instance;
        await appState.setReviewerMode(false);
        for (final r in List.of(appState.routers)) {
          await appState.removeRouter(r.id);
        }

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ManageRoutersScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('manage_routers_find_btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('manage_routers_empty_find_btn')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await appState.addRouter(
          model.Router(
            id: 'r1',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'pw',
            useHttps: false,
            name: 'Main',
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('manage_routers_list_find_btn')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Release A CIDR-Bounded Discovery & Feature Flag', () {
    test(
      'RouterDiscoveryService buildDiscoveryTargets satisfies CIDR invariants across /8 to /30',
      () {
        for (final entry
            in <({String ip, int? prefix, String? gw, int expectedMax})>[
              (ip: '10.10.20.42', prefix: 8, gw: '10.0.0.1', expectedMax: 1024),
              (
                ip: '172.16.5.42',
                prefix: 16,
                gw: '172.16.0.1',
                expectedMax: 1024,
              ),
              (
                ip: '192.168.12.50',
                prefix: 20,
                gw: '192.168.0.1',
                expectedMax: 1024,
              ),
              (
                ip: '192.168.5.50',
                prefix: 22,
                gw: '192.168.4.1',
                expectedMax: 1021,
              ),
              (
                ip: '192.168.1.90',
                prefix: 26,
                gw: '192.168.1.65',
                expectedMax: 61,
              ),
              (
                ip: '192.168.1.6',
                prefix: 30,
                gw: '192.168.1.5',
                expectedMax: 1,
              ),
            ]) {
          final targets = RouterDiscoveryService.buildDiscoveryTargets(
            localIp: entry.ip,
            prefixLength: entry.prefix,
            gatewayIp: entry.gw,
            maxTargets: 1024,
          );
          expect(targets, isNotEmpty);
          expect(targets.length, lessThanOrEqualTo(entry.expectedMax));
          expect(targets.length, equals(targets.toSet().length));
          expect(targets, contains(entry.gw));
          expect(targets, isNot(contains(entry.ip)));

          for (final target in targets) {
            expect(GatewayUtils.isRfc1918Ipv4(target), isTrue);
            expect(
              GatewayUtils.isIpInSubnet(target, entry.ip, entry.prefix),
              isTrue,
              reason:
                  '$target should lie strictly inside ${entry.ip}/${entry.prefix}',
            );
          }
        }

        // /30 specific checks: 192.168.1.4/30 valid hosts are .5 and .6 (self is .6 -> only .5)
        expect(
          RouterDiscoveryService.buildDiscoveryTargets(
            localIp: '192.168.1.6',
            prefixLength: 30,
            gatewayIp: '192.168.1.5',
          ),
          equals(['192.168.1.5']),
        );

        // /0, /31, /32 mean no CIDR scan (only valid non-self gatewayIp if supplied)
        expect(
          RouterDiscoveryService.buildDiscoveryTargets(
            localIp: '192.168.1.42',
            prefixLength: 32,
          ),
          isEmpty,
        );
        expect(
          RouterDiscoveryService.buildDiscoveryTargets(
            localIp: '192.168.1.42',
            prefixLength: 31,
            gatewayIp: '192.168.1.43',
          ),
          equals(['192.168.1.43']),
        );
      },
    );

    test(
      'discoverRouters honors enableNativeDiscovery=false fallback and /16 CIDR gateway priority',
      () async {
        final scannedTargets = <String>[];
        final disabledService = RouterDiscoveryService(
          enableNativeDiscovery: false,
          localIpv4Provider: () async => ['172.16.5.42'],
          networkInfoProvider: () async => const DetectedNetworkInfo(
            localIp: '172.16.5.42',
            gatewayIp: '172.16.0.1',
            prefixLength: 16,
          ),
          socketConnector: (host, port, _) async {
            scannedTargets.add(host);
            throw const SocketException('closed');
          },
        );
        await disabledService.discoverRouters(maxConcurrentSockets: 8);
        expect(scannedTargets.toSet(), hasLength(253));
        expect(scannedTargets, contains('172.16.5.1'));
        expect(scannedTargets, isNot(contains('172.16.0.1')));

        final probedNativeTargets = <String>[];
        final cidrService = RouterDiscoveryService(
          enableNativeDiscovery: true,
          networkInfoProvider: () async => const DetectedNetworkInfo(
            localIp: '172.16.5.42',
            gatewayIp: '172.16.0.1',
            prefixLength: 16,
          ),
          socketConnector: (host, port, _) async {
            probedNativeTargets.add(host);
            throw const SocketException('closed');
          },
        );
        await cidrService.discoverRouters(maxConcurrentSockets: 8);
        expect(probedNativeTargets, contains('172.16.0.1'));
        expect(probedNativeTargets.toSet().length, lessThanOrEqualTo(1024));
      },
    );
  });
}
