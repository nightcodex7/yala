// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/models/dashboard_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/modules/charting/screens/charting_screen.dart';
import 'package:yet_another_luci_app/modules/charting/services/metrics_chart_engine.dart';
import 'package:yet_another_luci_app/modules/system_monitoring/models/system_metrics.dart';
import 'package:yet_another_luci_app/modules/system_monitoring/screens/system_monitoring_screen.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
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

class _ProcStatStubApiService implements IApiService {
  final List<String> procStatPayloads;
  bool denyProcStat = false;
  int procStatCallCount = 0;

  _ProcStatStubApiService({required this.procStatPayloads});

  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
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
            '/proc/*': ['read'],
          },
        },
      ];
    }
    if (object == 'system' && method == 'board') {
      return [
        0,
        {
          'kernel': '6.12.112',
          'hostname': 'ncxRouter',
          'system': 'ARMv8 Processor rev 4',
          'model': 'JioRouter AX6000 JIDU6J01',
          'board_name': 'jiorouter,ax6000-jidu6j01',
          'release': {'version': '25.12.6', 'target': 'mediatek/filogic'},
        },
      ];
    }
    if (object == 'system' && method == 'info') {
      return [
        0,
        {
          'uptime': 15572 + procStatCallCount * 2,
          'load': [4096, 2176, 160],
          'memory': {
            'total': 507625472,
            'free': 237064192,
            'shared': 499712,
            'buffered': 17412096,
            'available': 335400960,
            'cached': 121778176,
          },
        },
      ];
    }
    if (object == 'file' &&
        method == 'read' &&
        params?['path'] == '/proc/stat') {
      procStatCallCount++;
      if (denyProcStat) {
        return [6];
      }
      final idx = (procStatCallCount - 1).clamp(0, procStatPayloads.length - 1);
      return [
        0,
        {'data': procStatPayloads[idx]},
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
    if (object == 'uci' && method == 'get') {
      return [4];
    }
    return [0, <String, dynamic>{}];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});

  group('SystemMetrics Memory Accuracy & Consistency', () {
    test(
      'Uses total - available when available is reported (matches OpenWrt / LuCI) and locks MB with %',
      () {
        // Real JioRouter AX6000 (10.0.0.1) system.info memory snapshot
        final metrics = SystemMetrics.fromSysInfo({
          'uptime': 15572,
          'load': [4096, 2176, 160],
          'memory': {
            'total': 507625472,
            'free': 237064192,
            'shared': 499712,
            'buffered': 17412096,
            'available': 335400960,
            'cached': 121778176,
          },
        });

        expect(metrics.usedMemoryBytes, equals(507625472 - 335400960));
        expect(metrics.memoryUsagePercent, closeTo(33.927, 0.01));
        expect(
          metrics.memoryUsagePercent,
          closeTo(
            (metrics.usedMemoryBytes / metrics.totalMemoryBytes) * 100.0,
            1e-9,
          ),
        );
      },
    );

    test(
      'Legacy OpenWrt fallback without available subtracts reclaimable cache cleanly and matches MB with %',
      () {
        final metrics = SystemMetrics.fromSysInfo({
          'uptime': 3600,
          'load': [0.25, 0.20, 0.15],
          'memory': {
            'total': 268435456, // 256 MB
            'free': 100663296, // 96 MB
            'shared': 4194304, // 4 MB pinned tmpfs
            'buffered': 10485760, // 10 MB
            'cached': 54525952, // 52 MB (48 MB reclaimable + 4 MB shared)
          },
        });

        // Reclaimable cache = 52 - 4 = 48 MB; Used = 256 - 96 - 10 - 48 = 102 MB
        expect(metrics.usedMemoryBytes, equals(102 * 1024 * 1024));
        expect(metrics.memoryUsagePercent, closeTo(102 / 256 * 100.0, 0.001));
      },
    );
  });

  group('SystemMetrics Load Average & CPU Accuracy', () {
    test(
      'Parses tiny non-zero Linux kernel fixed-point loads (< 256) without exploding to 192.00 / 100% CPU',
      () {
        final metrics = SystemMetrics.fromSysInfo({
          'uptime': 5000,
          'load': [192, 128, 64],
          'memory': {'total': 256000000, 'free': 128000000},
        });

        expect(metrics.load1m, closeTo(192 / 65536.0, 0.0001));
        expect(metrics.load5m, closeTo(128 / 65536.0, 0.0001));
        expect(metrics.load15m, closeTo(64 / 65536.0, 0.0001));
        expect(metrics.cpuUsagePercent, lessThan(1.0));
      },
    );

    test(
      'Parses /proc/loadavg space-delimited strings and ordered Map keys accurately',
      () {
        final strMetrics = SystemMetrics.fromSysInfo({
          'uptime': 5000,
          'loadavg': '0.06 0.03 0.00 1/145 25360\n',
        });
        expect(strMetrics.load1m, closeTo(0.06, 0.001));
        expect(strMetrics.load5m, closeTo(0.03, 0.001));
        expect(strMetrics.load15m, equals(0.0));

        final mapMetrics = SystemMetrics.fromSysInfo({
          'uptime': 5000,
          'load': {'15m': 0.15, '1m': 0.45, '5m': 0.30},
        });
        expect(mapMetrics.load1m, closeTo(0.45, 0.001));
        expect(mapMetrics.load5m, closeTo(0.30, 0.001));
        expect(mapMetrics.load15m, closeTo(0.15, 0.001));
      },
    );

    test(
      'Load-based CPU estimate is strictly monotonic across 0.15 -> 0.16 on multi-core routers',
      () {
        final boardInfo = {
          'model': 'JioRouter AX6000 JIDU6J01',
          'system': 'ARMv8 Processor rev 4',
          'release': {'target': 'mediatek/filogic'},
        };

        final samples = [0.0, 0.05, 0.15, 0.16, 0.50, 1.05, 2.50, 4.00];
        double prev = -1.0;
        for (final load in samples) {
          final metrics = SystemMetrics.fromSysInfo({
            'uptime': 1000,
            'load': [load, load, load],
          }, boardInfo: boardInfo);
          expect(metrics.cpuCores, equals(4));
          expect(
            metrics.cpuUsagePercent,
            greaterThanOrEqualTo(prev),
            reason:
                'CPU% dropped at load=$load ($prev -> ${metrics.cpuUsagePercent})',
          );
          prev = metrics.cpuUsagePercent;
        }
        // Regression guard at 0.15 -> 0.16 boundary on 4 cores
        final at015 = SystemMetrics.fromSysInfo({
          'uptime': 1000,
          'load': [0.15, 0.15, 0.15],
        }, boardInfo: boardInfo).cpuUsagePercent;
        final at016 = SystemMetrics.fromSysInfo({
          'uptime': 1000,
          'load': [0.16, 0.16, 0.16],
        }, boardInfo: boardInfo).cpuUsagePercent;
        expect(at016, greaterThan(at015));
      },
    );

    test(
      'Detects cores from target/board_name cleanly across quad, dual, and single-core routers',
      () {
        expect(
          SystemMetrics.fromSysInfo(
            {'uptime': 100},
            boardInfo: {
              'model': 'Linksys EA8300 (Dallas)',
              'system': 'ARMv7 Processor rev 5 (v7l)',
              'release': {'target': 'ipq40xx/generic'},
            },
          ).cpuCores,
          equals(4),
        );

        expect(
          SystemMetrics.fromSysInfo(
            {'uptime': 100},
            boardInfo: {
              'model': 'OpenWrt Wi-Fi 6 Gateway',
              'board_name': 'mediatek,mt7981-rf-v1',
              'release': {'target': 'mediatek/filogic'},
            },
          ).cpuCores,
          equals(2),
        );

        expect(
          SystemMetrics.fromSysInfo(
            {'uptime': 100},
            boardInfo: {
              'model': 'TP-Link Archer C7 (QCA9558)',
              'system': 'QCA9558',
            },
          ).cpuCores,
          equals(1),
        );
      },
    );

    test(
      'Computes exact real CPU utilization and core count from /proc/stat snapshots',
      () {
        const snap1Raw = '''
cpu  12522 326 24964 6162304 458 5320 11707 0 0 0
cpu0 2845 28 6576 1542212 75 1661 570 0 0 0
cpu1 3768 134 4054 1543631 51 1212 1744 0 0 0
cpu2 3000 100 7000 1538000 160 1200 4500 0 0 0
cpu3 2909 64 7334 1538461 172 1247 4893 0 0 0
''';
        const snap2Raw = '''
cpu  12599 326 25143 6231025 458 5358 11803 0 0 0
cpu0 2858 28 6641 1559407 75 1672 574 0 0 0
cpu1 3790 134 4086 1560843 51 1221 1750 0 0 0
cpu2 3020 100 7050 1555000 160 1215 4530 0 0 0
cpu3 2931 64 7366 1555775 172 1250 4949 0 0 0
''';
        final s1 = SystemMetrics.parseProcStat(snap1Raw)!;
        final s2 = SystemMetrics.parseProcStat(snap2Raw)!;

        expect(s1.coreCount, equals(4));
        expect(s2.coreCount, equals(4));

        final realCpu = SystemMetrics.computeCpuUsageFromSnapshots(
          previous: s1,
          current: s2,
        )!;
        // 390 active ticks out of 69111 total ticks ~= 0.564%
        expect(realCpu, closeTo(0.564, 0.02));

        final metrics = SystemMetrics.fromSysInfo({
          'uptime': 15744,
          'load': [4096, 2176, 160],
          'cpu_usage': realCpu,
          'cpu_cores': s2.coreCount,
        });
        expect(metrics.cpuUsagePercent, closeTo(0.564, 0.02));
        expect(metrics.isCpuEstimated, isFalse);
        expect(metrics.cpuCores, equals(4));

        // Direct 1.0% CPU reading must stay 1.0%, not become 100.0%
        final onePct = SystemMetrics.fromSysInfo({
          'uptime': 100,
          'cpu_usage': 1.0,
        });
        expect(onePct.cpuUsagePercent, equals(1.0));
        expect(onePct.isCpuEstimated, isFalse);
      },
    );
  });

  group('RouterCapabilities & End-to-End Integration', () {
    test('canReadFile evaluates wildcard, exact, and restricted file ACLs', () {
      final fullCaps = RouterCapabilities(
        routerId: 'r_full',
        ubusObjects: const {'file', 'system'},
        ubusMethods: const {
          'file': ['read', 'exec'],
        },
        filePermissions: const {
          '/proc/*': ['read'],
        },
        probedAt: DateTime.now(),
      );
      expect(fullCaps.canReadFile('/proc/stat'), isTrue);
      expect(fullCaps.canReadFile('/etc/shadow'), isFalse);

      final restrictedCaps = RouterCapabilities(
        routerId: 'r_restricted',
        ubusObjects: const {'file', 'system'},
        ubusMethods: const {
          'file': ['read'],
        },
        filePermissions: const {
          '/proc/mounts': ['read'],
        },
        probedAt: DateTime.now(),
      );
      expect(restrictedCaps.canReadFile('/proc/mounts'), isTrue);
      expect(restrictedCaps.canReadFile('/proc/stat'), isFalse);
    });

    test(
      'DashboardController seeds /proc/stat on initial fetch and computes live CPU delta on subsequent ticks, caching [6] denial',
      () async {
        SharedPreferences.setMockInitialValues({});
        final routerService = RouterService();
        final router = model.Router(
          id: 'r_proc_stat',
          ipAddress: '10.0.0.1',
          username: 'root',
          password: 'pw',
          useHttps: false,
        );
        await routerService.addRouter(router);
        await routerService.selectRouter(router.id);

        final api = _ProcStatStubApiService(
          procStatPayloads: const [
            'cpu  1000 0 500 8500 0 0 0 0 0 0\ncpu0 250 0 125 2125 0 0 0 0 0 0\ncpu1 250 0 125 2125 0 0 0 0 0 0\ncpu2 250 0 125 2125 0 0 0 0 0 0\ncpu3 250 0 125 2125 0 0 0 0 0 0\n',
            // +100 user, +50 sys, +850 idle => 150 / 1000 = 15.0% real CPU
            'cpu  1100 0 550 9350 0 0 0 0 0 0\ncpu0 275 0 137 2337 0 0 0 0 0 0\ncpu1 275 0 137 2337 0 0 0 0 0 0\ncpu2 275 0 138 2338 0 0 0 0 0 0\ncpu3 275 0 138 2338 0 0 0 0 0 0\n',
          ],
        );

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

        // First fetch captures snapshot 1 & core count = 4
        await controller.fetchDashboardData();
        final firstMetrics = SystemMetrics.fromSysInfo(
          controller.dashboardData?['sysInfo'] as Map<String, dynamic>?,
          boardInfo:
              controller.dashboardData?['boardInfo'] as Map<String, dynamic>?,
        );
        expect(firstMetrics.cpuCores, equals(4));
        expect(firstMetrics.isCpuEstimated, isTrue);

        // Second fetch captures snapshot 2 => exact 15.0% real CPU delta
        await controller.fetchDashboardData();
        final secondMetrics = SystemMetrics.fromSysInfo(
          controller.dashboardData?['sysInfo'] as Map<String, dynamic>?,
          boardInfo:
              controller.dashboardData?['boardInfo'] as Map<String, dynamic>?,
        );
        expect(secondMetrics.isCpuEstimated, isFalse);
        expect(secondMetrics.cpuUsagePercent, closeTo(15.0, 0.01));

        // If router returns [6] permission denied, controller stops probing /proc/stat
        api.denyProcStat = true;
        final callsBeforeDenied = api.procStatCallCount;
        await controller.fetchDashboardData();
        expect(api.procStatCallCount, equals(callsBeforeDenied + 1));
        await controller.fetchDashboardData();
        expect(api.procStatCallCount, equals(callsBeforeDenied + 1));
      },
    );

    test(
      'RealApiService.generateFullDiagnosticReport uses unified SystemMetrics math for load and memory',
      () async {
        final scriptedApi = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              final data = options.data is String
                  ? jsonDecode(options.data as String)
                  : options.data;
              final params = data['params'] as List;
              final obj = params[1];
              final method = params[2];
              dynamic rpcResult = [4];
              if (obj == 'system' && method == 'board') {
                rpcResult = [
                  0,
                  {'hostname': 'ncxRouter', 'model': 'JioRouter AX6000'},
                ];
              } else if (obj == 'system' && method == 'info') {
                rpcResult = [
                  0,
                  {
                    'uptime': 15572,
                    'load': [4096, 2176, 160],
                    'memory': {
                      'total': 507625472,
                      'free': 237064192,
                      'buffered': 17412096,
                      'available': 335400960,
                      'cached': 121778176,
                    },
                  },
                ];
              }
              return ResponseBody.fromString(
                jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': rpcResult}),
                200,
                headers: {
                  Headers.contentTypeHeader: ['application/json'],
                },
              );
            });
            return dio;
          },
        );

        final report = await scriptedApi.generateFullDiagnosticReport(
          '10.0.0.1',
          'sid',
          false,
        );
        expect(report.loadAverage, equals('0.06, 0.03, 0.00'));
        expect(report.memorySummary, equals('164.2 MB / 484.1 MB used (34%)'));
      },
    );

    testWidgets(
      'SystemMonitoringScreen reflects measured vs estimated CPU label and GB memory formatting',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final appState = AppState.instance;
        appState.setApiServiceForTesting(MockApiService());
        appState.setDashboardTabActive(false);
        appState.cancelThroughputTimer();
        addTearDown(() {
          appState.cancelThroughputTimer();
          appState.setDashboardDataForTesting(null);
        });

        appState.setDashboardDataForTesting({
          'boardInfo': {'hostname': 'ncxRouter', 'model': 'JioRouter AX6000'},
          'sysInfo': {
            'uptime': 15572,
            'load': [4096, 2176, 160],
            'cpu_usage': 12.4,
            'cpu_cores': 4,
            'memory': {
              'total': 2075996288,
              'free': 698175488,
              'buffered': 353601536,
              'cached': 550621184,
              'available': 953559040,
            },
          },
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [appStateProvider.overrideWith((ref) => appState)],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SystemMonitoringScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('CPU Usage'), findsOneWidget);
        expect(find.text('12.4%'), findsOneWidget);
        expect(find.text('54.1%'), findsOneWidget);
        expect(find.text('1.05 GB'), findsOneWidget);
        expect(find.text('1.93 GB'), findsOneWidget);
      },
    );

    testWidgets(
      'ChartingScreen does not push duplicate CPU/RAM samples on unrelated AppState notifications',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final appState = AppState.instance;
        appState.setApiServiceForTesting(MockApiService());
        appState.setDashboardTabActive(false);
        appState.cancelThroughputTimer();
        addTearDown(() {
          appState.pauseThroughputTimer();
          appState.cancelThroughputTimer();
          appState.setDashboardDataForTesting(null);
        });

        appState.setDashboardDataForTesting({
          'boardInfo': {'hostname': 'ncxRouter'},
          'sysInfo': {
            'uptime': 1000,
            'load': [4096, 2176, 160],
            'cpu_usage': 7.5,
            'memory': {'total': 500000000, 'available': 300000000},
          },
          'networkDevices': <String, dynamic>{},
        });

        late ProviderContainer container;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appStateProvider.overrideWith((ref) => appState)],
            child: Consumer(
              builder: (context, ref, _) {
                container = ProviderScope.containerOf(context);
                return const MaterialApp(
                  localizationsDelegates:
                      AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  home: ChartingScreen(),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final initialCount = container
            .read(metricsChartEngineProvider)
            .cpuBuffer
            .length;

        // Fire an unrelated AppState notification (e.g. changing polling slider)
        appState.setThroughputInterval(5);
        await tester.pumpAndSettle();

        expect(
          container.read(metricsChartEngineProvider).cpuBuffer.length,
          equals(initialCount),
        );
      },
    );
  });
}
