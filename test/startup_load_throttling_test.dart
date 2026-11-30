// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/models/dashboard_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/services/throughput_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/state/controllers/dashboard_controller.dart';
import 'package:yet_another_luci_app/state/controllers/session_controller.dart';
import 'package:yet_another_luci_app/state/controllers/throughput_controller.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';

class _AsyncScriptedAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _AsyncScriptedAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(
  Map<String, dynamic> payload, {
  int statusCode = 200,
  Map<String, List<String>>? headers,
}) {
  return ResponseBody.fromString(
    jsonEncode(payload),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
      ...?headers,
    },
  );
}

ResponseBody _textResponse(
  String body, {
  required int statusCode,
  Map<String, List<String>>? headers,
}) {
  return ResponseBody.fromString(
    body,
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['text/html'],
      ...?headers,
    },
  );
}

class _FakeAuthService implements IAuthService {
  String? _sysauth = 'initial_token';
  bool _isAuthenticated = true;
  bool _useHttps = false;

  @override
  String? get sysauth => _sysauth;

  @override
  bool get isAuthenticated => _isAuthenticated;

  @override
  bool get useHttps => _useHttps;

  @override
  Future<void> login(
    String ip,
    String username,
    String password,
    bool useHttps, {
    dynamic context,
  }) async {
    _sysauth = 'token_$ip';
    _isAuthenticated = true;
    _useHttps = useHttps;
  }

  @override
  Future<void> logout() async {
    _sysauth = null;
    _isAuthenticated = false;
  }

  @override
  Future<bool> tryAutoLogin(
    String? ip,
    String? username,
    String? password,
    bool? useHttps, {
    bool force = false,
    dynamic context,
  }) async {
    _sysauth = 'renewed_token';
    _isAuthenticated = true;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSshService implements ISshService {
  int callCount = 0;

  @override
  Future<SshCommandResult> executeCommand({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    callCount++;
    return const SshCommandResult(
      exitCode: 0,
      stdout: '',
      stderr: '',
      success: true,
    );
  }
}

class _RecordingApiService implements IApiService {
  final List<String> callLog = [];
  final Map<String, int> callCounts = {};
  dynamic Function(String object, String method, Map<String, dynamic>? params)?
  onCall;

  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
    dynamic context,
  }) async {
    final key = '$object.$method';
    final pathSuffix = params != null && params.containsKey('config')
        ? '(${params['config']})'
        : params != null && params.containsKey('path')
        ? '(${params['path']})'
        : params != null && params.containsKey('command')
        ? '(${params['command']})'
        : '';
    callLog.add('$key$pathSuffix');
    callCounts[key] = (callCounts[key] ?? 0) + 1;

    if (onCall != null) {
      return onCall!(object, method, params);
    }
    return [0, <String, dynamic>{}];
  }

  @override
  Future<Map<String, dynamic>?> fetchWireGuardPeers({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String interface,
    dynamic context,
  }) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  group('RealApiService Per-Host Concurrency & Auth Deadlock Safety', () {
    test(
      'Limits in-flight RPC concurrency per host while allowing parallel hosts independently',
      () async {
        final inFlightByHost = <String, int>{};
        final maxObservedByHost = <String, int>{};

        final api = RealApiService(
          httpClientFactory: (useHttps, hostWithPort) {
            final dio = Dio();
            dio.httpClientAdapter = _AsyncScriptedAdapter((options) async {
              final host = options.uri.host;
              final next = (inFlightByHost[host] ?? 0) + 1;
              inFlightByHost[host] = next;
              final prevMax = maxObservedByHost[host] ?? 0;
              if (next > prevMax) {
                maxObservedByHost[host] = next;
              }
              await Future<void>.delayed(const Duration(milliseconds: 25));
              inFlightByHost[host] = (inFlightByHost[host] ?? 1) - 1;
              return _jsonResponse({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [
                  0,
                  {'ok': true},
                ],
              });
            });
            return dio;
          },
        );

        final futures = <Future<dynamic>>[];
        for (int i = 0; i < 12; i++) {
          futures.add(
            api.callWithContext(
              '192.168.1.1',
              'sid_a',
              false,
              object: 'system',
              method: 'info',
            ),
          );
          futures.add(
            api.callWithContext(
              '192.168.1.2',
              'sid_b',
              false,
              object: 'system',
              method: 'info',
            ),
          );
        }

        await Future.wait(futures);

        expect(
          maxObservedByHost['192.168.1.1'],
          equals(RealApiService.defaultMaxConcurrentRequestsPerHost),
        );
        expect(
          maxObservedByHost['192.168.1.2'],
          equals(RealApiService.defaultMaxConcurrentRequestsPerHost),
        );
      },
    );

    test(
      'Session renewal + verifyToken never deadlock when all host slots trigger 401/Access Denied simultaneously',
      () async {
        var currentValidToken = 'expired_token';
        const sidNew = '0123456789abcdef0123456789abcdef';

        late RealApiService api;
        api = RealApiService(
          httpClientFactory: (useHttps, hostWithPort) {
            final dio = Dio();
            dio.httpClientAdapter = _AsyncScriptedAdapter((options) async {
              final path = options.uri.path;
              await Future<void>.delayed(const Duration(milliseconds: 10));

              if (path == '/cgi-bin/luci/admin/ubus') {
                return _textResponse('Not Found', statusCode: 404);
              }
              if (path == '/cgi-bin/luci/') {
                currentValidToken = sidNew;
                return _textResponse(
                  '',
                  statusCode: 302,
                  headers: {
                    'location': ['/cgi-bin/luci/'],
                    'set-cookie': ['sysauth=$sidNew; path=/cgi-bin/luci/'],
                  },
                );
              }

              final body = jsonDecode(options.data as String) as Map;
              final params = body['params'] as List;
              final sid = params[0] as String;
              final obj = params[1] as String;
              final method = params[2] as String;

              if (obj == 'session' && method == 'login') {
                return _textResponse('Forbidden', statusCode: 403);
              }
              if (sid != sidNew) {
                return _jsonResponse({
                  'jsonrpc': '2.0',
                  'id': 1,
                  'error': {'code': -32002, 'message': 'Access denied'},
                });
              }
              return _jsonResponse({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [
                  0,
                  {'hostname': 'RecoveredRouter'},
                ],
              });
            });
            return dio;
          },
        );

        api.onSessionRenew = (ip, useHttps) async {
          final auth = await api.authenticate(ip, 'root', 'pw', useHttps);
          return auth.token;
        };

        final calls = List.generate(
          6,
          (_) => api.callWithContext(
            '192.168.1.1',
            currentValidToken,
            false,
            object: 'system',
            method: 'board',
          ),
        );

        final results = await Future.wait(
          calls,
        ).timeout(const Duration(seconds: 5));
        expect(results, hasLength(6));
        for (final res in results) {
          expect(res[0], equals(0));
          expect(res[1]['hostname'], equals('RecoveredRouter'));
        }
      },
    );

    test(
      'Queued concurrent calls skip /ubus fallback stampede once preferred endpoint caches /cgi-bin/luci/admin/ubus',
      () async {
        int ubus404Count = 0;
        int luciUbusCount = 0;

        final api = RealApiService(
          httpClientFactory: (useHttps, hostWithPort) {
            final dio = Dio();
            dio.httpClientAdapter = _AsyncScriptedAdapter((options) async {
              await Future<void>.delayed(const Duration(milliseconds: 10));
              if (options.uri.path == '/ubus') {
                ubus404Count++;
                return _textResponse('Not Found', statusCode: 404);
              }
              if (options.uri.path == '/cgi-bin/luci/admin/ubus') {
                luciUbusCount++;
                return _jsonResponse({
                  'jsonrpc': '2.0',
                  'id': 1,
                  'result': [
                    0,
                    {'ok': true},
                  ],
                });
              }
              return _textResponse('Not Found', statusCode: 404);
            });
            return dio;
          },
        );

        await Future.wait(
          List.generate(
            10,
            (_) => api.callWithContext(
              '192.168.8.1',
              'sid',
              false,
              object: 'system',
              method: 'info',
            ),
          ),
        );

        // At most the first bounded batch (<= 2) hits /ubus before the rest read
        // the cached /cgi-bin/luci/admin/ubus endpoint.
        expect(
          ubus404Count,
          lessThanOrEqualTo(RealApiService.defaultMaxConcurrentRequestsPerHost),
        );
        expect(luciUbusCount, equals(10));
      },
    );

    test('HttpClientManager bounds OS connections per host', () {
      expect(HttpClientManager.defaultMaxConnectionsPerHost, equals(4));
    });
  });

  group('Startup Deduplication, Capabilities Caching & Safe Fallbacks', () {
    test(
      'AppState.fetchDashboardData coalesces concurrent non-forced calls for the same router',
      () async {
        final appState = AppState.instance;
        await appState.setReviewerMode(true);

        final f1 = appState.fetchDashboardData();
        final f2 = appState.fetchDashboardData();
        expect(identical(f1, f2), isTrue);

        await f1;
        await appState.logout();
      },
    );

    test(
      'SessionController.login defers throughput polling until initial fetchDashboardData settles',
      () async {
        final routerService = RouterService();
        final authService = _FakeAuthService();
        final events = <String>[];
        final fetchGate = Completer<void>();

        final sessionController = SessionController(
          initialReviewerMode: false,
          apiServiceRef: () => _RecordingApiService(),
          authServiceRef: () => authService,
          routerServiceRef: () => routerService,
          secureStorageServiceRef: () => SecureStorageService(),
          httpClientManagerRef: () => HttpClientManager(),
          dashboardControllerRef: () => null,
          cancelThroughputTimer: () => events.add('cancelThroughput'),
          startThroughputTimer: () => events.add('startThroughput'),
          fetchDashboardData: ({bool force = false}) async {
            events.add('fetchDashboardStart');
            await fetchGate.future;
            events.add('fetchDashboardEnd');
          },
          initializeServices: () {},
          setLoadingState: (_) {},
          setErrorState: (_) {},
          notifyListeners: () {},
        );

        final ok = await sessionController.login(
          '192.168.8.1',
          'root',
          'pass',
          false,
        );
        expect(ok, isTrue);

        // Yield microtasks so unawaited fetch enters, verify startThroughput hasn't fired yet
        await Future<void>.delayed(Duration.zero);
        expect(events, equals(['cancelThroughput', 'fetchDashboardStart']));

        fetchGate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(
          events,
          equals([
            'cancelThroughput',
            'fetchDashboardStart',
            'fetchDashboardEnd',
            'startThroughput',
          ]),
        );
      },
    );

    test(
      'Restricted-ACL router caches session capabilities, reuses fresh probe RPCs, and skips denied exec & unneeded SSH fallbacks',
      () async {
        final routerService = RouterService();
        final router = model.Router(
          id: 'gl_puli_ax',
          ipAddress: '192.168.8.1',
          username: 'root',
          password: 'password',
          useHttps: false,
        );
        await routerService.addRouter(router);
        await routerService.selectRouter(router.id);

        final authService = _FakeAuthService();
        final sshService = _FakeSshService();
        final apiService = _RecordingApiService();
        final storage = SecureStorageService();
        final throughput = ThroughputController(
          throughputService: ThroughputService(),
        );

        apiService.onCall = (object, method, params) {
          if (object == 'session' && method == 'access') {
            // Authoritative ACL without /bin/sh or df or tailscale (stock OpenWrt / GL.iNet style)
            return [
              0,
              {
                'ubus': {
                  'system': ['board', 'info'],
                  'uci': ['get'],
                  'luci-rpc': [
                    'getBoardJSON',
                    'getNetworkDevices',
                    'getDHCPLeases',
                    'getWirelessDevices',
                  ],
                  'network.interface': ['dump'],
                  'network.device': ['status'],
                  'rc': ['list'],
                  'service': ['list'],
                  'file': ['read', 'stat', 'list', 'exec'],
                  'luci': ['getFeatures'],
                },
                'uci': {
                  '*': ['read'],
                },
                'file': {
                  '/bin/ping': ['exec'],
                  '/etc/board.json': ['read'],
                  '/proc/mounts': ['read'],
                },
              },
            ];
          }
          if (object == 'system' && method == 'board') {
            return [
              0,
              {
                'model': 'GL.iNet GL-XE3000',
                'hostname': 'GL-XE3000',
                'release': {
                  'version': '21.02-SNAPSHOT',
                  'description': 'GL.iNet',
                },
              },
            ];
          }
          if (object == 'system' && method == 'info') {
            return [
              0,
              {
                'memory': {'total': 512000000, 'free': 256000000},
                'uptime': 1234,
              },
            ];
          }
          if (object == 'rc' && method == 'list') {
            return [
              0,
              {
                'dnsmasq': {'running': true},
                'network': {'running': true},
                'firewall': {'running': true},
              },
            ];
          }
          if (object == 'uci' && method == 'get') {
            final cfg = params?['config']?.toString();
            if (cfg == 'nextdns' ||
                cfg == 'cloudflared' ||
                cfg == 'openvpn' ||
                cfg == 'tailscale') {
              // Explicitly missing config (UBUS_STATUS_NOT_FOUND = 4), not ACL blocked
              return [4];
            }
            if (cfg == 'network') {
              return [
                0,
                {
                  'values': {
                    'lan': {'.type': 'interface', 'proto': 'static'},
                  },
                },
              ];
            }
            if (cfg == 'firewall') {
              return [
                0,
                {
                  'values': {
                    'defaults': {'.type': 'defaults'},
                  },
                },
              ];
            }
            if (cfg == 'dhcp') {
              return [
                0,
                {
                  'values': {
                    'dnsmasq': {'.type': 'dnsmasq'},
                  },
                },
              ];
            }
            return [4];
          }
          if (object == 'file' && method == 'read') {
            final path = params?['path']?.toString();
            if (path == '/proc/mounts') {
              return [
                0,
                {'data': 'tmpfs /tmp tmpfs rw 0 0'},
              ];
            }
            return [4];
          }
          if (object == 'file' && method == 'exec') {
            return [6]; // Access denied
          }
          return [0, <String, dynamic>{}];
        };

        final dashboardController = DashboardController(
          apiServiceRef: () => apiService,
          authServiceRef: () => authService,
          sshServiceRef: () => sshService,
          routerServiceRef: () => routerService,
          secureStorageServiceRef: () => storage,
          throughputControllerRef: () => throughput,
          dashboardPreferencesRef: () => DashboardPreferences(),
          reviewerModeRef: () => false,
          tryAutoLogin:
              ({bool force = false, bool fetchDashboard = true}) async => true,
          fetchPublicIps: () async {},
          setPublicIps: (v4, v6) {},
          setConnectionStatus: (_) {},
          startThroughputTimer: () {},
          processDhcpLeases: (raw) => raw,
          notifyListeners: () {},
        );

        await dashboardController.fetchDashboardData();

        // Dashboard succeeded even on restricted ACLs (isRpcComplete == false)
        expect(dashboardController.dashboardData, isNotNull);
        expect(
          dashboardController.dashboardData?['boardInfo']?['model'],
          equals('GL.iNet GL-XE3000'),
        );
        expect(dashboardController.capabilities?.isRpcComplete, isFalse);

        // Fresh probe results were reused cleanly instead of firing duplicate calls
        expect(apiService.callCounts['system.board'], equals(1));
        expect(apiService.callCounts['rc.list'], equals(1));

        // Denied file.exec fallbacks (tailscale, df, /bin/sh thermal, crontab) & unneeded SSH did NOT fire
        expect(apiService.callCounts['file.exec'] ?? 0, equals(0));
        expect(sshService.callCount, equals(0));

        // Second fetch within TTL reuses in-memory capability cache cleanly (0 extra session.access probes)
        apiService.callCounts.clear();
        await dashboardController.fetchDashboardData();
        expect(apiService.callCounts['session.access'] ?? 0, equals(0));
        expect(apiService.callCounts['uci.get'], greaterThan(0));
      },
    );

    test(
      'Optional RPC JSON-RPC Access Denied (-32002) never aborts dashboard fetch, while ACL/loopback triggers SSH fallback',
      () async {
        final routerService = RouterService();
        final router = model.Router(
          id: 'restricted_router',
          ipAddress: '192.168.8.2',
          username: 'root',
          password: 'password',
          useHttps: false,
        );
        await routerService.addRouter(router);
        await routerService.selectRouter(router.id);

        final authService = _FakeAuthService();
        final sshService = _FakeSshService();
        final apiService = _RecordingApiService();

        apiService.onCall = (object, method, params) {
          if (object == 'session' && method == 'access') {
            return [6]; // Unavailable -> fallback probing + allow fallbacks
          }
          if (object == 'system' && method == 'board') {
            return [
              0,
              {'model': 'Legacy OpenWrt 18.06'},
            ];
          }
          if (object == 'system' && method == 'info') {
            return [
              0,
              {'uptime': 500},
            ];
          }
          if (object == 'uci' &&
              method == 'get' &&
              params?['config'] == 'nextdns') {
            // Simulate direct rpcd JSON-RPC -32002 Access denied on optional UCI config
            throw Exception('RPC error: Access denied');
          }
          if (object == 'uci' &&
              method == 'get' &&
              params?['config'] == 'dhcp') {
            return [
              0,
              {
                'values': {
                  'dnsmasq': {
                    '.type': 'dnsmasq',
                    'server': ['127.0.0.1#5053'],
                  },
                },
              },
            ];
          }
          if (object == 'file' && method == 'read') {
            return [4];
          }
          return [0, <String, dynamic>{}];
        };

        final dashboardController = DashboardController(
          apiServiceRef: () => apiService,
          authServiceRef: () => authService,
          sshServiceRef: () => sshService,
          routerServiceRef: () => routerService,
          secureStorageServiceRef: () => SecureStorageService(),
          throughputControllerRef: () =>
              ThroughputController(throughputService: ThroughputService()),
          dashboardPreferencesRef: () => DashboardPreferences(),
          reviewerModeRef: () => false,
          tryAutoLogin:
              ({bool force = false, bool fetchDashboard = true}) async => true,
          fetchPublicIps: () async {},
          setPublicIps: (v4, v6) {},
          setConnectionStatus: (_) {},
          startThroughputTimer: () {},
          processDhcpLeases: (raw) => raw,
          notifyListeners: () {},
        );

        await dashboardController.fetchDashboardData();

        expect(dashboardController.dashboardError, isNull);
        expect(
          dashboardController.dashboardData?['boardInfo']?['model'],
          equals('Legacy OpenWrt 18.06'),
        );
        // Should still trigger SSH fallback when ACL denied uci.get or loopback DoH/DoT detected
        expect(sshService.callCount, equals(1));
        // fetchStorageData only checks /proc/mounts once per loop (no duplicate post-df read block!)
        expect(
          apiService.callLog
              .where((e) => e == 'file.read(/proc/mounts)')
              .length,
          equals(1),
        );
      },
    );
  });
}
