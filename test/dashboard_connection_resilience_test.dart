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
import 'package:yet_another_luci_app/models/dashboard_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/screens/dashboard_screen.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/services/throughput_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/state/controllers/dashboard_controller.dart';
import 'package:yet_another_luci_app/state/controllers/throughput_controller.dart';
import 'package:yet_another_luci_app/widgets/luci_app_bar.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';

class _CapturedAuthReq {
  final String path;
  final String method;
  final dynamic data;

  _CapturedAuthReq({
    required this.path,
    required this.method,
    required this.data,
  });
}

class _ScriptedHttpAdapter implements HttpClientAdapter {
  final FutureOr<ResponseBody> Function(RequestOptions options) handler;

  _ScriptedHttpAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => await handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonBody(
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

ResponseBody _htmlBody(
  String body, {
  int statusCode = 200,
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

RealApiService _createApiService(
  List<_CapturedAuthReq> captured,
  FutureOr<ResponseBody> Function(RequestOptions options) responder,
) {
  return RealApiService(
    httpClientFactory: (useHttps, hostWithPort) {
      final dio = Dio(BaseOptions(followRedirects: true));
      dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
        captured.add(
          _CapturedAuthReq(
            path: options.uri.path,
            method: options.method,
            data: options.data,
          ),
        );
        return await responder(options);
      });
      return dio;
    },
  );
}

class _FakeAuthService implements IAuthService {
  String? _sysauth = 'valid_session_token';
  bool _isAuthenticated = true;

  @override
  String? get sysauth => _sysauth;

  @override
  bool get isAuthenticated => _isAuthenticated;

  @override
  bool get useHttps => false;

  @override
  Future<void> login(
    String ip,
    String username,
    String password,
    bool useHttps, {
    BuildContext? context,
  }) async {}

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
    BuildContext? context,
  }) async => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoopSshService implements ISshService {
  @override
  Future<SshCommandResult> executeCommand({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
  }) async => const SshCommandResult(
    exitCode: 1,
    stdout: '',
    stderr: 'disabled',
    success: false,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ScriptedApiService extends RealApiService {
  FutureOr<dynamic> Function(
    String object,
    String method,
    Map<String, dynamic>? params,
  )?
  onRpc;

  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
    if (onRpc != null) {
      return await onRpc!(object, method, params);
    }
    return [4];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RealApiService Step 1 ubus token validation', () {
    test(
      'Step 1 succeeds in 1 request for valid JSON-RPC session even if user lacks system.board ACL',
      () async {
        final captured = <_CapturedAuthReq>[];
        final api = _createApiService(captured, (options) {
          if (options.uri.path == '/ubus') {
            final body = jsonDecode(options.data as String) as Map;
            final params = body['params'] as List;
            if (params[1] == 'session' && params[2] == 'login') {
              return _jsonBody({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [
                  0,
                  {'ubus_rpc_session': 'restricted_user_sid_123456'},
                ],
              });
            }
            return _jsonBody({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [6],
            });
          }
          return _htmlBody('Not Found', statusCode: 404);
        });

        final auth = await api.authenticate(
          '192.168.1.1',
          'readonly',
          'pw',
          false,
        );
        expect(auth.isSuccess, isTrue);
        expect(auth.token, equals('restricted_user_sid_123456'));
        expect(captured.map((e) => e.path), equals(['/ubus']));
      },
    );

    test(
      'Rejects invalid ubus session tokens (non-zero status, empty, or all-zero sid)',
      () async {
        for (final payload in <Map<String, dynamic>>[
          {
            'jsonrpc': '2.0',
            'id': 1,
            'result': [
              6,
              {'ubus_rpc_session': '00000000000000000000000000000000'},
            ],
          },
          {
            'jsonrpc': '2.0',
            'id': 1,
            'result': [
              0,
              {'ubus_rpc_session': '00000000000000000000000000000000'},
            ],
          },
          {
            'jsonrpc': '2.0',
            'id': 1,
            'result': [
              0,
              {'ubus_rpc_session': ''},
            ],
          },
        ]) {
          final captured = <_CapturedAuthReq>[];
          final api = _createApiService(captured, (options) {
            if (options.uri.path == '/ubus') {
              return _jsonBody(payload);
            }
            return _htmlBody('Not Found', statusCode: 404);
          });

          final auth = await api.authenticate(
            '192.168.1.1',
            'root',
            'wrong',
            false,
          );
          expect(auth.isSuccess, isFalse);
          expect(auth.token, isNull);
        }
      },
    );

    test(
      'Captive portal HTML 200 with Set-Cookie on /ubus is verified and rejected when RPC denies it',
      () async {
        final captured = <_CapturedAuthReq>[];
        final api = _createApiService(captured, (options) {
          if (options.uri.path == '/ubus') {
            if (options.data.toString().contains('"session","login"')) {
              return _htmlBody(
                '<html><body>Portal</body></html>',
                statusCode: 200,
                headers: {
                  'set-cookie': ['sysauth=bogus_portal_cookie; path=/'],
                },
              );
            }
            return _jsonBody({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [6],
            });
          }
          return _htmlBody('Not Found', statusCode: 404);
        });

        final auth = await api.authenticate('192.168.1.1', 'root', 'pw', false);
        expect(auth.isSuccess, isFalse);
      },
    );
  });

  group('DashboardController Stage 1 shape guards & error classification', () {
    late RouterService routerService;
    late _ScriptedApiService apiService;
    late DashboardController controller;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});

      routerService = RouterService();
      final router = model.Router(
        id: 'router_stage1_test',
        ipAddress: '192.168.1.1',
        username: 'root',
        password: 'pw',
        useHttps: false,
      );
      await routerService.addRouter(router);
      await routerService.selectRouter(router.id);

      apiService = _ScriptedApiService();
      controller = DashboardController(
        apiServiceRef: () => apiService,
        authServiceRef: () => _FakeAuthService(),
        sshServiceRef: () => _NoopSshService(),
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
    });

    test(
      'Tolerates [0, []] empty-table JSON for getNetworkDevices & interface.dump without TypeError',
      () async {
        apiService.onRpc = (object, method, params) {
          if (object == 'session' && method == 'access') {
            return [
              0,
              {
                'ubus': {
                  'system': ['board', 'info'],
                  'luci-rpc': ['getNetworkDevices'],
                  'network.interface': ['dump'],
                  'network.device': ['status'],
                },
                'uci': <String, dynamic>{},
                'file': <String, dynamic>{},
              },
            ];
          }
          if (object == 'system' && method == 'board') {
            return [
              0,
              <dynamic, dynamic>{
                'hostname': 'EdgeRouter',
                'model': 'Test Board',
                'release': <dynamic, dynamic>{'version': '24.10.0'},
              },
            ];
          }
          if (object == 'system' && method == 'info') {
            return [
              0,
              {
                'uptime': 42,
                'memory': {'total': 1000, 'free': 500},
              },
            ];
          }
          if (object == 'luci-rpc' && method == 'getNetworkDevices') {
            return [0, <dynamic>[]];
          }
          if (object == 'network.interface' && method == 'dump') {
            return [0, <dynamic>[]];
          }
          if (object == 'network.device' && method == 'status') {
            return [
              0,
              {
                'br-lan': {
                  'up': true,
                  'statistics': {'rx_bytes': 10},
                },
              },
            ];
          }
          return [4];
        };

        await controller.fetchDashboardData();

        expect(controller.dashboardError, isNull);
        expect(controller.dashboardData, isNotNull);
        expect(
          controller.dashboardData?['boardInfo']?['hostname'],
          equals('EdgeRouter'),
        );
        expect(controller.dashboardData?['interfaceDump'], isNull);
        expect(
          controller.dashboardData?['networkDevices']?['br-lan']?['up'],
          isTrue,
        );
      },
    );

    test(
      'Normalizes bare interface list for interface.dump and handles malformed extractWanData safely',
      () async {
        expect(
          DashboardController.extractWanData({
            'interface': 'unexpected-string',
          }),
          isNull,
        );
        expect(
          DashboardController.extractWanData({
            'interface': [
              'not-a-map',
              {
                'interface': 'wan',
                'route': [
                  {'target': '0.0.0.0', 'mask': 0},
                ],
              },
            ],
          })?['interface'],
          equals('wan'),
        );

        apiService.onRpc = (object, method, params) {
          if (object == 'system' && method == 'board') {
            return [
              0,
              {'hostname': 'BareListRouter'},
            ];
          }
          if (object == 'system' && method == 'info') {
            return [
              0,
              {'uptime': 100},
            ];
          }
          if (object == 'luci-rpc' && method == 'getNetworkDevices') {
            return [
              0,
              <dynamic, dynamic>{
                'eth0': <dynamic, dynamic>{'up': true},
              },
            ];
          }
          if (object == 'network.interface' && method == 'dump') {
            return [
              0,
              [
                {
                  'interface': 'wan',
                  'device': 'eth0',
                  'route': [
                    {'target': '0.0.0.0', 'mask': 0},
                  ],
                },
              ],
            ];
          }
          return [4];
        };

        await controller.fetchDashboardData();

        expect(controller.dashboardError, isNull);
        expect(controller.dashboardData?['wan']?['interface'], equals('wan'));
      },
    );

    test(
      'Classifies ubus code [6] on core system info as Access Denied instead of generic unreachable',
      () async {
        apiService.onRpc = (object, method, params) {
          if (object == 'system' && (method == 'board' || method == 'info')) {
            return [6];
          }
          return [6];
        };

        await controller.fetchDashboardData();

        expect(controller.dashboardData, isNull);
        expect(
          controller.dashboardError,
          equals('Access Denied: Check RPC permissions for this user.'),
        );
      },
    );

    test(
      'Preserves underlying HTTP 401 and timeout errors from core Stage 1 RPCs',
      () async {
        apiService.onRpc = (object, method, params) {
          if (object == 'system' && method == 'board') {
            throw Exception('Failed to call RPC: HTTP 401');
          }
          if (object == 'system' && method == 'info') {
            return [6];
          }
          return [4];
        };

        await controller.fetchDashboardData();
        expect(controller.dashboardError, contains('HTTP 401'));

        apiService.onRpc = (object, method, params) {
          if (object == 'system') {
            throw DioException.receiveTimeout(
              timeout: const Duration(seconds: 5),
              requestOptions: RequestOptions(path: '/ubus'),
            );
          }
          return [4];
        };

        await controller.fetchDashboardData();
        expect(controller.dashboardError?.toLowerCase(), contains('timeout'));
      },
    );
  });

  group('DashboardScreen clean & safe error surfacing', () {
    late AppState appState;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({
        'hint_dismissed_rpc_missing_warning': true,
      });

      appState = AppState.instance;
      await appState.setReviewerMode(false);
      final router = model.Router(
        id: 'ui_err_router',
        ipAddress: '10.20.30.40',
        username: 'limited_user',
        password: 'pw',
        useHttps: false,
      );
      await appState.routerService?.addRouter(router);
      await appState.routerService?.selectRouter(router.id);
      appState.setAuthServiceForTesting(_FakeAuthService());
      appState.setSshServiceForTesting(_NoopSshService());
      appState.setDashboardDataForTesting(null);
      appState.setIsDashboardLoadingForTesting(false);
    });

    tearDown(() async {
      await appState.logout();
    });

    test(
      'LuciToastManager.parseErrorReason translates TLS, connection errors, and respects fallback',
      () {
        expect(
          LuciToastManager.parseErrorReason(
            const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
          ),
          equals('Router unreachable. Check your network connection.'),
        );
        expect(
          LuciToastManager.parseErrorReason(
            Exception(
              'Failed to fetch dashboard data: DioException [connection error]',
            ),
          ),
          equals('Router unreachable. Check your network connection.'),
        );
        expect(
          LuciToastManager.parseErrorReason(
            Exception(
              'Failed to fetch dashboard data: Exception: unknown internal bug',
            ),
            null,
            'Custom safe fallback message',
          ),
          equals('Custom safe fallback message'),
        );
      },
    );

    testWidgets(
      'DashboardScreen displays sanitized Permission Denied reason when ubus core RPCs return [6]',
      (tester) async {
        final scriptedApi = _ScriptedApiService()
          ..onRpc = (object, method, params) => [6];
        appState.setApiServiceForTesting(scriptedApi);

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: DashboardScreen(),
            ),
          ),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        });
        await tester.pumpAndSettle();

        final errDisplay = find.byType(LuciErrorDisplay);
        expect(errDisplay, findsOneWidget);
        expect(
          find.descendant(
            of: errDisplay,
            matching: find.text('Connection Failed'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: errDisplay,
            matching: find.text(
              'Permission denied. Check router ACL/rpcd configuration.',
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: errDisplay,
            matching: find.textContaining('Exception:'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: errDisplay,
            matching: find.textContaining('10.20.30.40'),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'DashboardScreen displays sanitized Timeout reason cleanly without leaking exception details',
      (tester) async {
        final scriptedApi = _ScriptedApiService()
          ..onRpc = (object, method, params) {
            if (object == 'system') {
              throw DioException.connectionTimeout(
                timeout: const Duration(seconds: 5),
                requestOptions: RequestOptions(path: 'http://10.20.30.40/ubus'),
              );
            }
            return [4];
          };
        appState.setApiServiceForTesting(scriptedApi);

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              locale: Locale('de'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: DashboardScreen(),
            ),
          ),
        );
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        });
        await tester.pumpAndSettle();

        final errDisplay = find.byType(LuciErrorDisplay);
        expect(errDisplay, findsOneWidget);
        expect(
          find.descendant(
            of: errDisplay,
            matching: find.textContaining('Zeitüberschreitung'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: errDisplay,
            matching: find.textContaining('DioException'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: errDisplay,
            matching: find.textContaining('10.20.30.40'),
          ),
          findsNothing,
        );
      },
    );
  });
}
