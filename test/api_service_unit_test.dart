// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yet_another_luci_app/modules/sqm/models/sqm_queue.dart';
import 'package:yet_another_luci_app/modules/system_monitoring/models/router_temperature.dart';
import 'package:yet_another_luci_app/services/api_service.dart';

class _ScriptedAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _ScriptedAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  late RealApiService apiService;

  setUp(() {
    apiService = RealApiService();
  });

  group('RealApiService fileExec Helpers', () {
    test('fileExecParams generates correct payload structure', () {
      final res = RealApiService.fileExecParams('/bin/sh', ['-c', 'uptime']);
      expect(res['command'], equals('/bin/sh'));
      expect(res['params'], equals(['-c', 'uptime']));
      expect(res.containsKey('args'), isFalse);
    });

    test('fileExecArgs generates legacy payload structure', () {
      final res = RealApiService.fileExecArgs('/bin/sh', ['-c', 'uptime']);
      expect(res['command'], equals('/bin/sh'));
      expect(res['args'], equals(['-c', 'uptime']));
      expect(res.containsKey('params'), isFalse);
    });
  });

  group('RealApiService execSucceeded Tests', () {
    test('Identifies successful process results with code 0', () {
      expect(
        apiService.execSucceeded([
          0,
          {'code': 0, 'stdout': 'ok'},
        ]),
        isTrue,
      );
      expect(apiService.execSucceeded({'code': 0}), isTrue);
      expect(apiService.execSucceeded({'rc': 0}), isTrue);
      expect(apiService.execSucceeded([0]), isTrue);
      expect(apiService.execSucceeded(0), isTrue);
    });

    test('Identifies failed process results correctly', () {
      expect(
        apiService.execSucceeded([
          0,
          {'code': 1, 'stderr': 'error'},
        ]),
        isFalse,
      );
      expect(
        apiService.execSucceeded([
          0,
          {'code': 127},
        ]),
        isFalse,
      );
      expect(apiService.execSucceeded({'code': 1}), isFalse);
      expect(apiService.execSucceeded({'rc': -1}), isFalse);
      expect(apiService.execSucceeded([1]), isFalse);
      expect(apiService.execSucceeded(1), isFalse);
      expect(apiService.execSucceeded(null), isFalse);
      expect(apiService.execSucceeded([]), isFalse);
    });
  });

  group('RealApiService isUciSuccessful Tests', () {
    test('Correctly identifies successful UCI return formats', () {
      expect(apiService.isUciSuccessful([0]), isTrue);
      expect(
        apiService.isUciSuccessful({
          'result': [0],
        }),
        isTrue,
      );
      expect(apiService.isUciSuccessful({'code': 0}), isTrue);
      expect(apiService.isUciSuccessful({'rc': 0}), isTrue);
      expect(apiService.isUciSuccessful({'success': true}), isTrue);
      expect(apiService.isUciSuccessful({}), isTrue);
      expect(apiService.isUciSuccessful(0), isTrue);
    });

    test('Correctly identifies failed UCI return formats', () {
      expect(apiService.isUciSuccessful([1]), isFalse);
      expect(
        apiService.isUciSuccessful({'error': 'Section not found'}),
        isFalse,
      );
      expect(
        apiService.isUciSuccessful({
          'result': [1],
        }),
        isFalse,
      );
      expect(apiService.isUciSuccessful({'code': 1}), isFalse);
      expect(apiService.isUciSuccessful({'rc': 1}), isFalse);
      expect(apiService.isUciSuccessful(null), isFalse);
      expect(apiService.isUciSuccessful([]), isFalse);
    });
  });

  group('RealApiService sanitizeOpenWrtLeaseTime Tests', () {
    test('Handles null and empty strings', () {
      expect(RealApiService.sanitizeOpenWrtLeaseTime(null), isNull);
      expect(RealApiService.sanitizeOpenWrtLeaseTime(''), isNull);
      expect(RealApiService.sanitizeOpenWrtLeaseTime('   '), isNull);
    });

    test('Preserves infinite lease keyword', () {
      expect(
        RealApiService.sanitizeOpenWrtLeaseTime('infinite'),
        equals('infinite'),
      );
      expect(
        RealApiService.sanitizeOpenWrtLeaseTime(' INFINITE '),
        equals('infinite'),
      );
    });

    test('Converts weeks (w) to days (d) for dnsmasq compatibility', () {
      expect(RealApiService.sanitizeOpenWrtLeaseTime('1w'), equals('7d'));
      expect(RealApiService.sanitizeOpenWrtLeaseTime('2w'), equals('14d'));
      expect(RealApiService.sanitizeOpenWrtLeaseTime('4w'), equals('28d'));
    });

    test('Converts seconds (s) to minutes (m) with safety floor', () {
      expect(RealApiService.sanitizeOpenWrtLeaseTime('3600s'), equals('60m'));
      expect(RealApiService.sanitizeOpenWrtLeaseTime('120s'), equals('2m'));
      expect(RealApiService.sanitizeOpenWrtLeaseTime('30s'), equals('2m'));
    });

    test('Preserves valid standard unit formats (m, h, d)', () {
      expect(RealApiService.sanitizeOpenWrtLeaseTime('12h'), equals('12h'));
      expect(RealApiService.sanitizeOpenWrtLeaseTime('30m'), equals('30m'));
      expect(RealApiService.sanitizeOpenWrtLeaseTime('3d'), equals('3d'));
    });

    test('Converts plain numeric seconds to minutes', () {
      expect(RealApiService.sanitizeOpenWrtLeaseTime('7200'), equals('120m'));
      expect(RealApiService.sanitizeOpenWrtLeaseTime('60'), equals('2m'));
    });

    test('Falls back to 12h default on malformed strings', () {
      expect(RealApiService.sanitizeOpenWrtLeaseTime('invalid'), equals('12h'));
      expect(
        RealApiService.sanitizeOpenWrtLeaseTime('abc123xyz'),
        equals('12h'),
      );
    });
  });

  group('RealApiService isValidIpv4Candidate Tests', () {
    test('Validates well-formed IPv4 addresses', () {
      expect(RealApiService.isValidIpv4Candidate('192.168.1.1'), isTrue);
      expect(RealApiService.isValidIpv4Candidate('10.0.0.1'), isTrue);
      expect(RealApiService.isValidIpv4Candidate('172.16.0.1'), isTrue);
      expect(RealApiService.isValidIpv4Candidate('255.255.255.255'), isTrue);
      expect(RealApiService.isValidIpv4Candidate('1.1.1.1'), isTrue);
    });

    test('Rejects malformed or out-of-range IP strings', () {
      expect(RealApiService.isValidIpv4Candidate('256.0.0.1'), isFalse);
      expect(RealApiService.isValidIpv4Candidate('192.168.1'), isFalse);
      expect(RealApiService.isValidIpv4Candidate('192.168.1.1.1'), isFalse);
      expect(RealApiService.isValidIpv4Candidate('hostname.local'), isFalse);
      expect(RealApiService.isValidIpv4Candidate(''), isFalse);
      expect(RealApiService.isValidIpv4Candidate('192.168.-1.1'), isFalse);
    });
  });

  group('RealApiService extractProcessList Tests', () {
    test('Extracts process list from nested OpenWrt RPC responses', () {
      final procA = {'PID': 1, 'COMMAND': '/sbin/init'};
      final procB = {'PID': 100, 'COMMAND': '/usr/sbin/dropbear'};

      expect(
        apiService.extractProcessList([
          0,
          [procA, procB],
        ]),
        equals([procA, procB]),
      );
      expect(
        apiService.extractProcessList([
          [procA, procB],
        ]),
        equals([procA, procB]),
      );
      expect(
        apiService.extractProcessList({
          'result': [procA, procB],
        }),
        equals([procA, procB]),
      );
    });

    test('Handles empty or invalid process responses gracefully', () {
      expect(apiService.extractProcessList(null), isNull);
      expect(apiService.extractProcessList([]), isNull);
      expect(apiService.extractProcessList({}), isNull);
    });
  });

  group('RealApiService Permissions Fix Script & ACL Contract Tests', () {
    test(
      'Generates complete shell script with fallback mount and pkg managers',
      () {
        final script = RealApiService.getPermissionsFixScript();

        expect(script, contains('/usr/share/rpcd/acl.d/'));
        expect(script, contains('mount -t tmpfs tmpfs /usr/share/rpcd/acl.d'));
        expect(script, contains('apk update'));
        expect(script, contains('opkg update'));
        expect(script, contains('rpcd-mod-luci'));
        expect(script, isNot(contains('luci-mod-rpc')));
        expect(script, contains('rpcd-mod-iwinfo'));
        expect(script, contains('/etc/init.d/rpcd restart'));
      },
    );

    test('Full ACL JSON contains complete access permissions for YALA', () {
      expect(RealApiService.fullAclJson, contains('"read"'));
      expect(RealApiService.fullAclJson, contains('"write"'));
      expect(RealApiService.fullAclJson, contains('"uci": [ "*" ]'));
      expect(RealApiService.fullAclJson, contains('file": [ "*" ]'));
    });

    test(
      'getNativeTemperatureHandlerScript ends with newline and uses POSIX reload fallback',
      () {
        final script = RealApiService.getNativeTemperatureHandlerScript();

        expect(script, endsWith('\n'));
        expect(script, contains('/usr/libexec/rpcd/luci.temp-status'));
        expect(
          script,
          contains('/usr/share/rpcd/acl.d/luci-app-temp-status.json'),
        );
        expect(script, contains('/etc/init.d/rpcd reload'));
        expect(script, contains('/etc/init.d/rpcd restart'));
      },
    );

    test(
      'getNativeTemperatureHandlerScript installs and outputs valid escaped JSON in POSIX /bin/sh',
      () async {
        if (!Platform.isLinux) return;

        final tempDir = await Directory.systemTemp.createTemp('yala_temp_rpc_');
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final sysRoot = Directory('${tempDir.path}/sys_class');
        final hw0 = Directory('${sysRoot.path}/hwmon/hwmon0')
          ..createSync(recursive: true);
        final hw1 = Directory('${sysRoot.path}/hwmon/hwmon1')
          ..createSync(recursive: true);
        final tz0 = Directory('${sysRoot.path}/thermal/thermal_zone0')
          ..createSync(recursive: true);
        final tz1 = Directory('${sysRoot.path}/thermal/thermal_zone1')
          ..createSync(recursive: true);
        final tzBad = Directory('${sysRoot.path}/thermal/thermal_zone2')
          ..createSync(recursive: true);

        File('${hw0.path}/name').writeAsStringSync('cpu-thermal\n');
        File('${hw0.path}/temp1_label').writeAsStringSync('Core 0\n');
        File('${hw0.path}/temp1_input').writeAsStringSync('45000\n');

        File('${hw1.path}/name').writeAsStringSync('wifi "phy0"\\test\n');
        File('${hw1.path}/temp1_label').writeAsStringSync('l1\nl2\t"q"\\b\n');
        File('${hw1.path}/temp1_input').writeAsStringSync(' 52300 \r\n');
        File('${hw1.path}/temp2_input').writeAsStringSync('N/A\n');
        File('${hw1.path}/temp3_input').writeAsStringSync('+48000\n');
        File('${hw1.path}/temp4_input').writeAsStringSync('00450\n');
        File('${hw1.path}/temp5_input').writeAsStringSync('.5\n');
        File('${hw1.path}/temp6_input').writeAsStringSync('-5000\n');
        File('${hw1.path}/temp7_input').writeAsStringSync('000\n');
        File('${hw1.path}/temp8_input').writeAsStringSync('00.5\n');
        File('${hw1.path}/temp9_input').writeAsStringSync('-00.5\n');
        File('${hw1.path}/temp10_input').writeAsStringSync('45.\n');
        File('${hw1.path}/temp11_input').writeAsStringSync('12 34\n');
        File('${hw1.path}/temp12_input').writeAsStringSync('*\n');

        File('${tz0.path}/type').writeAsStringSync('ipq"95\\0\nzone\n');
        File('${tz0.path}/temp').writeAsStringSync(' 61000 \n');
        File('${tz1.path}/type').writeAsStringSync('');
        File('${tz1.path}/temp').writeAsStringSync('55000\n');
        File('${tzBad.path}/type').writeAsStringSync('broken\n');
        File('${tzBad.path}/temp').writeAsStringSync('err\n');

        final rpcdDir = '${tempDir.path}/usr/libexec/rpcd';
        final aclDir = '${tempDir.path}/usr/share/rpcd/acl.d';
        final handlerPath = '$rpcdDir/luci.temp-status';
        final aclPath = '$aclDir/luci-app-temp-status.json';

        final installCmd = RealApiService.getNativeTemperatureHandlerScript()
            .replaceAll('/usr/libexec/rpcd/luci.temp-status', handlerPath)
            .replaceAll(
              '/usr/share/rpcd/acl.d/luci-app-temp-status.json',
              aclPath,
            )
            .replaceAll(
              '/usr/libexec/rpcd /usr/share/rpcd/acl.d',
              '$rpcdDir $aclDir',
            )
            .replaceAll('/sys/class', sysRoot.path);

        final installRes = await Process.run('/bin/sh', ['-c', installCmd]);
        expect(installRes.exitCode, 0, reason: installRes.stderr.toString());
        expect(File(handlerPath).existsSync(), isTrue);
        expect(File(aclPath).existsSync(), isTrue);

        final listRes = await Process.run(handlerPath, ['list']);
        expect(listRes.exitCode, 0);
        expect(
          jsonDecode(listRes.stdout as String),
          equals({'getSensors': {}}),
        );

        final callRes = await Process.run(handlerPath, ['call', 'getSensors']);
        expect(callRes.exitCode, 0, reason: callRes.stderr.toString());

        final parsedJson =
            jsonDecode(callRes.stdout as String) as Map<String, dynamic>;
        final sensors = parsedJson['sensors'] as Map<String, dynamic>;
        final hwList = sensors['0'] as List<dynamic>;
        expect(hwList.length, 2);

        final hw1Map = hwList[1] as Map<String, dynamic>;
        expect(hw1Map['title'], equals('wifi "phy0"\\test'));
        final hw1Sources = (hw1Map['sources'] as List<dynamic>)
            .cast<Map<String, dynamic>>();
        expect(
          hw1Sources.map((s) => s['item']).toList(),
          equals([
            'temp1_input',
            'temp3_input',
            'temp4_input',
            'temp6_input',
            'temp7_input',
            'temp8_input',
            'temp9_input',
          ]),
        );

        final parsedTemp = RouterTemperature.parse(parsedJson);
        expect(parsedTemp.isSupported, isTrue);
        expect(parsedTemp.sensors.isNotEmpty, isTrue);
      },
    );
  });

  group('RealApiService Diagnostic Report Temperature Parsing', () {
    test(
      'Parses luci.temp-status Map payload into temperatureSummary',
      () async {
        final scriptedApi = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedAdapter((options) async {
              final body = jsonDecode(options.data as String) as Map;
              final params = body['params'] as List;
              final obj = params[1] as String;
              final method = params[2] as String;
              dynamic rpcResult = [0, <String, dynamic>{}];
              if (obj == 'luci.temp-status' && method == 'getSensors') {
                rpcResult = [
                  0,
                  {
                    'sensors': {
                      '0': [
                        {
                          'title': 'ath10k_hwmon',
                          'item': 'hwmon0',
                          'sources': [
                            {'item': 'temp1_input', 'label': '', 'temp': 56000},
                          ],
                        },
                      ],
                      '1': [
                        {
                          'title': 'cpu-thermal',
                          'item': 'thermal_zone0',
                          'sources': [
                            {
                              'item': 'temp',
                              'label': 'cpu-thermal',
                              'temp': 49500,
                            },
                          ],
                        },
                      ],
                    },
                  },
                ];
              } else if (obj == 'system' && method == 'board') {
                rpcResult = [
                  0,
                  {'model': 'Linksys EA8300', 'hostname': 'ncxLinksysDallas'},
                ];
              }
              return ResponseBody.fromString(
                jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': rpcResult}),
                200,
                headers: {
                  Headers.contentTypeHeader: [Headers.jsonContentType],
                },
              );
            });
            return dio;
          },
        );

        final report = await scriptedApi.generateFullDiagnosticReport(
          '10.0.0.100',
          'sid',
          false,
        );
        expect(report.temperatureSummary, isNotNull);
        expect(report.temperatureSummary, contains('56.0°C'));
        expect(report.temperatureSummary, contains('49.5°C'));
      },
    );
  });

  group('RealApiService SQM Mutation Failure Propagation', () {
    test(
      'toggleSqmService returns false when rc.init and init.d fallback fail with ACL denied',
      () async {
        final scriptedApi = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedAdapter((options) async {
              return ResponseBody.fromString(
                jsonEncode({
                  'jsonrpc': '2.0',
                  'id': 1,
                  'result': [6],
                }),
                200,
                headers: {
                  Headers.contentTypeHeader: [Headers.jsonContentType],
                },
              );
            });
            return dio;
          },
        );

        final ok = await scriptedApi.toggleSqmService(
          '10.0.0.100',
          'sid',
          false,
          enable: true,
        );
        expect(ok, isFalse);
      },
    );

    test(
      'saveSqmQueue returns false if sqm restart fails after UCI commit',
      () async {
        final scriptedApi = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedAdapter((options) async {
              final body = jsonDecode(options.data as String) as Map;
              final params = body['params'] as List;
              final obj = params[1] as String;
              final method = params[2] as String;
              final args = params[3] as Map;

              dynamic rpcResult = [0];
              if (obj == 'rc' && method == 'init') {
                final action = args['action'];
                if (action == 'restart') {
                  rpcResult = [6];
                }
              } else if (obj == 'file' && method == 'exec') {
                rpcResult = [6];
              }

              return ResponseBody.fromString(
                jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': rpcResult}),
                200,
                headers: {
                  Headers.contentTypeHeader: [Headers.jsonContentType],
                },
              );
            });
            return dio;
          },
        );

        const queue = SqmQueue(
          name: 'sqm1',
          enabled: true,
          interface: 'wan',
          download: 100000,
          upload: 20000,
        );
        final ok = await scriptedApi.saveSqmQueue(
          '10.0.0.100',
          'sid',
          false,
          queue: queue,
        );
        expect(ok, isFalse);
      },
    );
  });

  group('RealApiService Security, Leases, Hostname & Ports Unit Tests', () {
    test(
      'addStaticLease supports IPv6-only and DUID-only shell fallback without empty grep regex',
      () async {
        String? capturedShCommand;
        final scriptedApi = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedAdapter((options) async {
              final body = jsonDecode(options.data as String) as Map;
              final params = body['params'] as List;
              final obj = params[1] as String;
              final method = params[2] as String;
              final args = params[3] as Map;

              dynamic rpcResult = [0];
              if (obj == 'uci' && method == 'get') {
                rpcResult = [
                  0,
                  {'values': {}},
                ];
              } else if (obj == 'uci' && (method == 'add' || method == 'set')) {
                // Force shell fallback path
                rpcResult = [6];
              } else if (obj == 'file' && method == 'exec') {
                if (args['command'] == '/bin/sh') {
                  final shArgs = args['params'] as List?;
                  if (shArgs != null && shArgs.length >= 2) {
                    capturedShCommand = shArgs[1].toString();
                  }
                }
                rpcResult = [
                  0,
                  {'code': 0},
                ];
              }
              return ResponseBody.fromString(
                jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': rpcResult}),
                200,
                headers: {
                  Headers.contentTypeHeader: [Headers.jsonContentType],
                },
              );
            });
            return dio;
          },
        );

        final ok = await scriptedApi.addStaticLease(
          '192.168.1.1',
          'sid',
          false,
          macAddress: '',
          targetIp: '',
          hostname: "kid's-ipad",
          targetIp6: 'fd00::50',
          duid: '000100012a3b4c5d',
        );
        expect(ok, isTrue);
        expect(capturedShCommand, isNotNull);
        expect(capturedShCommand, isNot(contains('|"')));
        expect(capturedShCommand, isNot(contains("|')")));
        expect(capturedShCommand, contains('fd00::50'));
        expect(capturedShCommand, contains('000100012A3B4C5D'));
        expect(capturedShCommand, contains(r"name='kid'\''s-ipad'"));
        expect(capturedShCommand, isNot(contains(".ip=''")));

        // Rejects completely empty identifiers
        final emptyRejected = await scriptedApi.addStaticLease(
          '192.168.1.1',
          'sid',
          false,
          macAddress: 'N/A',
          targetIp: '',
          hostname: 'invalid',
        );
        expect(emptyRejected, isFalse);
      },
    );

    test(
      'setRouterHostname returns false when uci.set or uci.commit fails, true when both succeed',
      () async {
        List<int> setResult = [6];
        List<int> commitResult = [0];

        final scriptedApi = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedAdapter((options) async {
              final body = jsonDecode(options.data as String) as Map;
              final params = body['params'] as List;
              final obj = params[1] as String;
              final method = params[2] as String;

              dynamic rpcResult = [0];
              if (obj == 'uci' && method == 'get') {
                rpcResult = [
                  0,
                  {
                    'values': {
                      'sys': {'.type': 'system', '.name': 'sys'},
                    },
                  },
                ];
              } else if (obj == 'uci' && method == 'set') {
                rpcResult = setResult;
              } else if (obj == 'uci' && method == 'commit') {
                rpcResult = commitResult;
              }
              return ResponseBody.fromString(
                jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': rpcResult}),
                200,
                headers: {
                  Headers.contentTypeHeader: [Headers.jsonContentType],
                },
              );
            });
            return dio;
          },
        );

        expect(
          await scriptedApi.setRouterHostname(
            '192.168.1.1',
            'sid',
            false,
            'OpenWrt-Test',
          ),
          isFalse,
        );

        setResult = [0];
        commitResult = [6];
        expect(
          await scriptedApi.setRouterHostname(
            '192.168.1.1',
            'sid',
            false,
            'OpenWrt-Test',
          ),
          isFalse,
        );

        commitResult = [0];
        expect(
          await scriptedApi.setRouterHostname(
            '192.168.1.1',
            'sid',
            false,
            'OpenWrt-Test',
          ),
          isTrue,
        );
      },
    );

    test(
      'discoverManagementPorts detects nginx GL.iNet ports alongside uhttpd and dropbear',
      () async {
        final scriptedApi = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedAdapter((options) async {
              final body = jsonDecode(options.data as String) as Map;
              final params = body['params'] as List;
              final args = params[3] as Map;
              final cfg = args['config']?.toString();

              dynamic rpcResult = [4];
              if (cfg == 'uhttpd') {
                rpcResult = [
                  0,
                  {
                    'values': {
                      'main': {
                        'listen_http': ['0.0.0.0:8080'],
                      },
                    },
                  },
                ];
              } else if (cfg == 'nginx') {
                rpcResult = [
                  0,
                  {
                    'values': {
                      '_lan': {
                        'listen': ['443 ssl', '[::]:8443 ssl default_server'],
                        'ssl_port': '9443',
                      },
                    },
                  },
                ];
              } else if (cfg == 'dropbear') {
                rpcResult = [
                  0,
                  {
                    'values': {
                      'cfg1': {'Port': '2222'},
                    },
                  },
                ];
              }
              return ResponseBody.fromString(
                jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': rpcResult}),
                200,
                headers: {
                  Headers.contentTypeHeader: [Headers.jsonContentType],
                },
              );
            });
            return dio;
          },
        );

        final ports = await scriptedApi.discoverManagementPorts(
          '192.168.8.1:8443',
          'sid',
          true,
        );
        expect(ports, containsAll([22, 80, 443, 8080, 8443, 9443, 2222]));
      },
    );
  });

  group('RealApiService.execDirectCgi Cookie & Session Renewal Tests', () {
    test(
      'execDirectCgi sends sysauth/sysauth_http/sysauth_https cookies and renews session on HTML login response',
      () async {
        final observedCookies = <String>[];
        final observedBodies = <String>[];
        var renewCalls = 0;

        final scriptedApi = RealApiService(
          httpClientFactory: (_, _) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedAdapter((options) async {
              observedCookies.add(options.headers['Cookie']?.toString() ?? '');
              observedBodies.add(options.data?.toString() ?? '');
              if (observedCookies.length == 1) {
                return ResponseBody.fromString(
                  '<!DOCTYPE html><html><body>LuCI Login</body></html>',
                  200,
                );
              }
              return ResponseBody.fromString('{"code":0,"stdout":"OK"}', 200);
            });
            return dio;
          },
        );
        scriptedApi.onSessionRenew = (ip, useHttps) async {
          renewCalls++;
          return 'renewed_token_xyz';
        };

        final res = await scriptedApi.execDirectCgi(
          '10.0.0.100',
          'old_token_abc',
          true,
          command: '/usr/libexec/package-manager-call',
          params: ['install', 'ddns-scripts'],
          stderr: 1,
        );

        expect(res, equals('{"code":0,"stdout":"OK"}'));
        expect(renewCalls, equals(1));
        expect(observedCookies.length, equals(2));
        expect(
          observedCookies[0],
          equals(
            'sysauth=old_token_abc; sysauth_http=old_token_abc; sysauth_https=old_token_abc',
          ),
        );
        expect(
          observedCookies[1],
          equals(
            'sysauth=renewed_token_xyz; sysauth_http=renewed_token_xyz; sysauth_https=renewed_token_xyz',
          ),
        );
        expect(observedBodies[1], contains('sessionid=renewed_token_xyz'));
      },
    );
  });
}
