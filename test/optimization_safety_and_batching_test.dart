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
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/models/dashboard_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/controllers/bandwidth_monitor_controller.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/screens/bandwidth_monitor_screen.dart';
import 'package:yet_another_luci_app/modules/system_monitoring/models/router_temperature.dart';
import 'package:yet_another_luci_app/screens/dashboard_screen.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/mock_auth_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/services/throughput_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/state/controllers/dashboard_controller.dart';
import 'package:yet_another_luci_app/state/controllers/throughput_controller.dart';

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

ResponseBody _jsonResponseBody(dynamic payload, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(payload),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

ResponseBody _textResponseBody(String body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    body,
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['text/plain'],
    },
  );
}

class _FakeAuthService implements IAuthService {
  @override
  String? get sysauth => 'test_sid';

  @override
  bool get isAuthenticated => true;

  @override
  bool get useHttps => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingSingleApiService implements IApiService {
  final List<String> callLog = [];

  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
    final suffix = params?['config'] ?? params?['path'] ?? params?['command'];
    callLog.add(
      suffix != null ? '$object.$method($suffix)' : '$object.$method',
    );

    if (object == 'session' && method == 'access') {
      return [
        0,
        {
          'ubus': {
            'system': ['board', 'info'],
            'uci': ['get'],
            'luci-rpc': [
              'getNetworkDevices',
              'getDHCPLeases',
              'getWirelessDevices',
            ],
            'network.interface': ['dump'],
            'rc': ['list'],
            'service': ['list'],
            'file': ['read', 'list'],
          },
          'uci': {
            '*': ['read'],
          },
          'file': {
            '/proc/mounts': ['read'],
          },
        },
      ];
    }
    if (object == 'system' && method == 'board') {
      return [
        0,
        {'model': 'Test Router', 'hostname': 'OpenWrt'},
      ];
    }
    if (object == 'system' && method == 'info') {
      return [
        0,
        {
          'memory': {'total': 256 * 1024 * 1024, 'free': 128 * 1024 * 1024},
          'uptime': 500,
        },
      ];
    }
    if (object == 'uci' && method == 'get') {
      final cfg = params?['config'];
      if (cfg == 'tailscale' ||
          cfg == 'nextdns' ||
          cfg == 'cloudflared' ||
          cfg == 'stubby' ||
          cfg == 'smartdns' ||
          cfg == 'https-dns-proxy') {
        return [4];
      }
      return [
        0,
        {'values': <String, dynamic>{}},
      ];
    }
    if (object == 'file' &&
        method == 'read' &&
        params?['path'] == '/proc/mounts') {
      return [
        0,
        {'data': 'tmpfs /tmp tmpfs rw 0 0'},
      ];
    }
    if (object == 'luci-rpc' &&
        (method == 'getMountPoints' || method == 'getDHCPLeases')) {
      return [0, <String, dynamic>{}];
    }
    if ((object == 'system' && method == 'mounts') ||
        (object == 'luci' && method == 'getMountPoints')) {
      return [4];
    }
    return [0, <String, dynamic>{}];
  }

  @override
  Future<Map<String, dynamic>?> fetchWireGuardPeers({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String interface,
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

  group('Crash-Proof JSON-RPC Micro-Batching & Fallbacks', () {
    test(
      'Caps chunks at maxSafeBatchSize (3), serializes batch requests, and isolates per-item ACL errors',
      () async {
        final chunkSizes = <int>[];
        int inFlight = 0;
        int maxObservedInFlight = 0;

        final api = RealApiService(
          httpClientFactory: (useHttps, hostWithPort) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              inFlight++;
              if (inFlight > maxObservedInFlight) {
                maxObservedInFlight = inFlight;
              }
              await Future<void>.delayed(const Duration(milliseconds: 5));
              final decoded = jsonDecode(options.data as String);
              inFlight--;

              expect(decoded, isA<List>());
              final batch = decoded as List;
              chunkSizes.add(batch.length);

              final responseItems = <Map<String, dynamic>>[];
              for (final item in batch) {
                final id = item['id'];
                final params = item['params'] as List;
                final rpcParams = params[3] as Map;
                final cfg = rpcParams['config']?.toString();
                if (cfg == 'nextdns') {
                  responseItems.add({
                    'jsonrpc': '2.0',
                    'id': id,
                    'error': {'code': -32002, 'message': 'Access denied'},
                  });
                } else if (cfg == 'tailscale') {
                  responseItems.add({
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': [4],
                  });
                } else {
                  responseItems.add({
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': [
                      0,
                      {
                        'values': {'cfg': cfg},
                      },
                    ],
                  });
                }
              }
              return _jsonResponseBody(responseItems);
            });
            return dio;
          },
        );

        final configs = [
          'openvpn',
          'tailscale',
          'nextdns',
          'cloudflared',
          'ddns',
          'sqm',
          'https-dns-proxy',
          'stubby',
          'smartdns',
        ];
        final items = [
          for (final cfg in configs)
            (object: 'uci', method: 'get', params: {'config': cfg}),
        ];

        final results = await api.callBatchWithContext(
          '192.168.1.1',
          'valid_sid',
          false,
          items,
          totalMemoryBytes: 512 * 1024 * 1024,
        );

        expect(chunkSizes, equals([3, 3, 3]));
        expect(maxObservedInFlight, equals(1));
        expect(results, hasLength(9));
        expect(results[0].error, isNull);
        expect(results[0].data[0], equals(0));
        expect(results[1].error, isNull);
        expect(results[1].data[0], equals(4));
        // Item 2 (-32002 Access denied) stays isolated without failing sibling items.
        expect(results[2].error, isNotNull);
        expect(results[3].error, isNull);
        expect(results[3].data[1]['values']['cfg'], equals('cloudflared'));
      },
    );

    test(
      'Skips batching completely on low-RAM routers (< 128 MB) and legacy OpenWrt 19.07 CGI endpoints',
      () async {
        final sawBatchArrayPayload = <bool>[];
        final api = RealApiService(
          httpClientFactory: (useHttps, hostWithPort) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              final path = options.uri.path;
              final decoded = jsonDecode(options.data as String);
              sawBatchArrayPayload.add(decoded is List);

              if (path == '/ubus' && hostWithPort == '192.168.19.7') {
                return _textResponseBody('Not Found', statusCode: 404);
              }
              if (decoded is Map) {
                final cfg = (decoded['params'] as List)[3]['config'];
                return _jsonResponseBody({
                  'jsonrpc': '2.0',
                  'id': decoded['id'],
                  'result': [
                    0,
                    {'cfg': cfg},
                  ],
                });
              }
              return _textResponseBody('Bad Request', statusCode: 400);
            });
            return dio;
          },
        );

        // 1. Low-RAM 64 MB router check
        expect(
          api.supportsSafeBatching(
            '192.168.1.10',
            false,
            totalMemoryBytes: 64 * 1024 * 1024,
          ),
          isFalse,
        );
        final lowRamResults = await api.callBatchWithContext(
          '192.168.1.10',
          'sid',
          false,
          const [
            (object: 'uci', method: 'get', params: {'config': 'ddns'}),
            (object: 'uci', method: 'get', params: {'config': 'sqm'}),
          ],
          totalMemoryBytes: 64 * 1024 * 1024,
        );
        expect(lowRamResults, hasLength(2));
        expect(sawBatchArrayPayload.every((isBatch) => !isBatch), isTrue);

        // 2. Legacy 19.07 endpoint caching triggers automatic batching opt-out
        await api.callWithContext(
          '192.168.19.7',
          'sid',
          false,
          object: 'system',
          method: 'info',
        );
        expect(
          api.getPreferredUbusEndpointForTesting('192.168.19.7', false),
          equals('/cgi-bin/luci/admin/ubus'),
        );
        expect(
          api.supportsSafeBatching(
            '192.168.19.7',
            false,
            totalMemoryBytes: 512 * 1024 * 1024,
          ),
          isFalse,
        );
      },
    );

    test(
      'Sticky host fallback disables future batches and replays single RPCs when router rejects batch POST',
      () async {
        int arrayAttempts = 0;
        int singleRequests = 0;

        final api = RealApiService(
          httpClientFactory: (useHttps, hostWithPort) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              final decoded = jsonDecode(options.data as String);
              if (decoded is List) {
                arrayAttempts++;
                return _textResponseBody(
                  'HTTP 500 Internal Error',
                  statusCode: 500,
                );
              }
              singleRequests++;
              final cfg = (decoded['params'] as List)[3]['config'];
              return _jsonResponseBody({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [
                  0,
                  {'cfg': cfg},
                ],
              });
            });
            return dio;
          },
        );

        final first = await api.callBatchWithContext(
          '10.10.10.1',
          'sid',
          false,
          const [
            (object: 'uci', method: 'get', params: {'config': 'openvpn'}),
            (object: 'uci', method: 'get', params: {'config': 'sqm'}),
          ],
        );
        expect(arrayAttempts, equals(1));
        expect(singleRequests, equals(2));
        expect(
          api.isBatchingDisabledForHostForTesting('10.10.10.1', false),
          isTrue,
        );
        expect(first[0].data[1]['cfg'], equals('openvpn'));
        expect(first[1].data[1]['cfg'], equals('sqm'));

        // Next call skips batching outright (arrayAttempts stays 1)
        final second = await api.callBatchWithContext(
          '10.10.10.1',
          'sid',
          false,
          const [
            (object: 'uci', method: 'get', params: {'config': 'ddns'}),
            (object: 'uci', method: 'get', params: {'config': 'stubby'}),
          ],
        );
        expect(arrayAttempts, equals(1));
        expect(singleRequests, equals(4));
        expect(second[1].data[1]['cfg'], equals('stubby'));
      },
    );

    test(
      'Whole-batch auth failure triggers transparent session renewal without host-slot deadlock',
      () async {
        var currentSid = 'expired_sid';
        const renewedSid = 'fresh_sid_1234';

        final api = RealApiService(
          httpClientFactory: (useHttps, hostWithPort) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              final decoded = jsonDecode(options.data as String) as List;
              final firstSid = ((decoded.first as Map)['params'] as List).first;
              if (firstSid != renewedSid) {
                return _jsonResponseBody([
                  for (final item in decoded)
                    {
                      'jsonrpc': '2.0',
                      'id': item['id'],
                      'result': [6],
                    },
                ]);
              }
              return _jsonResponseBody([
                for (final item in decoded)
                  {
                    'jsonrpc': '2.0',
                    'id': item['id'],
                    'result': [
                      0,
                      {'ok': true},
                    ],
                  },
              ]);
            });
            return dio;
          },
        );
        api.onSessionRenew = (ip, useHttps) async {
          currentSid = renewedSid;
          return currentSid;
        };

        final results = await api
            .callBatchWithContext('192.168.50.1', currentSid, false, const [
              (object: 'uci', method: 'get', params: {'config': 'ddns'}),
              (object: 'uci', method: 'get', params: {'config': 'sqm'}),
            ])
            .timeout(const Duration(seconds: 3));

        expect(results, hasLength(2));
        expect(results[0].data[0], equals(0));
        expect(results[1].data[1]['ok'], isTrue);
      },
    );
  });

  group('DashboardController Strategy & Absent Config Caching', () {
    test(
      'Caches absent optional UCI configs & winning storage probe across non-forced fetches and clears on force',
      () async {
        final routerService = RouterService();
        final router = model.Router(
          id: 'strategy_cache_router',
          ipAddress: '192.168.1.254',
          username: 'root',
          password: 'pw',
          useHttps: false,
        );
        await routerService.addRouter(router);
        await routerService.selectRouter(router.id);

        final api = _RecordingSingleApiService();
        final controller = DashboardController(
          apiServiceRef: () => api,
          authServiceRef: () => _FakeAuthService(),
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

        // Fetch 1: discovers absent optional configs [4] and winning /proc/mounts storage probe
        await controller.fetchDashboardData();
        expect(api.callLog, contains('uci.get(tailscale)'));
        expect(api.callLog, contains('luci-rpc.getMountPoints'));
        expect(api.callLog, contains('file.read(/proc/mounts)'));

        // Fetch 2 (non-forced): skips absent configs & repeats ONLY winning /proc/mounts probe
        api.callLog.clear();
        await controller.fetchDashboardData(force: false);
        expect(api.callLog, isNot(contains('uci.get(tailscale)')));
        expect(api.callLog, isNot(contains('uci.get(nextdns)')));
        expect(api.callLog, isNot(contains('luci-rpc.getMountPoints')));
        expect(api.callLog, isNot(contains('system.mounts')));
        expect(
          api.callLog.where((e) => e == 'file.read(/proc/mounts)').length,
          equals(1),
        );

        // Fetch 3 (force: true pull-to-refresh): clears caches and re-probes everything cleanly
        api.callLog.clear();
        await controller.fetchDashboardData(force: true);
        expect(api.callLog, contains('uci.get(tailscale)'));
        expect(api.callLog, contains('luci-rpc.getMountPoints'));
      },
    );
  });

  group('Typography, Theme Memoization & Dashboard Sliver Isolation', () {
    test(
      'LuciTheme memoizes identical builds and LuciTypography uses native Geist families',
      () {
        final light1 = LuciTheme.buildLightTheme(
          palette: AppThemePalette.amber,
        );
        final light2 = LuciTheme.buildLightTheme(
          palette: AppThemePalette.amber,
        );
        final dark1 = LuciTheme.buildDarkTheme(palette: AppThemePalette.amber);
        final dark2 = LuciTheme.buildDarkTheme(palette: AppThemePalette.amber);

        expect(identical(light1, light2), isTrue);
        expect(identical(dark1, dark2), isTrue);
        expect(light1.textTheme.bodyMedium?.fontFamily, equals('Geist'));
        expect(LuciTypography.monoStyle().fontFamily, equals('GeistMono'));
        expect(LuciTypography.uiStyle().fontFamily, equals('Geist'));
      },
    );

    testWidgets(
      'DashboardScreen renders inside CustomScrollView with RepaintBoundary around LineChart',
      (tester) async {
        await AppState.instance.initializationFuture;
        final appState = AppState.instance;
        appState.setApiServiceForTesting(MockApiService());
        appState.setAuthServiceForTesting(MockAuthService());
        appState.setDashboardTabActive(false);
        appState.cancelThroughputTimer();

        final router = model.Router(
          id: 'dash_sliver_test_router',
          ipAddress: '192.168.1.1',
          username: 'root',
          password: 'password',
          useHttps: false,
          name: 'SliverTest',
        );
        await appState.routerService?.addRouter(router);
        await appState.routerService?.selectRouter(router.id);
        appState.setDashboardPreferencesForTesting(DashboardPreferences());
        appState.setCapabilitiesForTesting(
          RouterCapabilities.conservative('dash_sliver_test_router'),
        );
        appState.setDashboardDataForTesting({
          'boardInfo': {
            'hostname': 'SliverTest',
            'model': 'Test Router',
            'release': {'version': '24.10.0'},
          },
          'sysInfo': {
            'uptime': 1000,
            'memory': {'total': 256000000, 'free': 128000000},
            'load': [0.1, 0.2, 0.3],
          },
          'temperature': RouterTemperature.unavailable(
            hasPhysicalSensors: false,
            isHandlerInstalled: false,
            reason: 'None',
          ),
          'wireless': <String, dynamic>{},
          'clients': <Map<String, dynamic>>[],
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [appStateProvider.overrideWith((ref) => appState)],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: DashboardScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(CustomScrollView), findsOneWidget);
        expect(find.byType(SliverList), findsOneWidget);

        appState.cancelThroughputTimer();
        await appState.logout();
      },
    );

    testWidgets(
      'BandwidthMonitorScreen pauses streaming in background and resumes active stream on resume',
      (tester) async {
        await AppState.instance.initializationFuture;
        final appState = AppState.instance;
        final mockApi = MockApiService();
        late BandwidthMonitorController controller;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appStateProvider.overrideWith((ref) => appState),
              bandwidthMonitorProvider.overrideWith((ref) {
                controller = BandwidthMonitorController(
                  ref,
                  apiService: mockApi,
                  autoStart: false,
                );
                return controller;
              }),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: BandwidthMonitorScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Start live stream then simulate OS backgrounding sequence
        controller.startStreaming();
        await tester.pump();
        expect(controller.state.isStreaming, isTrue);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(controller.state.isStreaming, isFalse);

        // Returning to foreground restores previously active stream
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(controller.state.isStreaming, isTrue);

        // User-paused stream must stay paused across background/foreground cycle
        controller.pauseStreaming();
        await tester.pump();
        expect(controller.state.isStreaming, isFalse);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(controller.state.isStreaming, isFalse);
      },
    );
  });
}
