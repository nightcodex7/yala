// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/models/client.dart';
import 'package:yet_another_luci_app/models/client_speed_limit.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/models/rpc_result.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/screens/bandwidth_throttling_summary_screen.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/utils/self_device_guard.dart';
import 'package:yet_another_luci_app/widgets/client_speed_limit_dialog.dart';

class _ThrottlingFakeApiService extends MockApiService {
  BandwidthThrottlingPrerequisites prereqsToReturn =
      const BandwidthThrottlingPrerequisites.allCapable();
  RpcResult<String> applyResultToReturn = RpcResult.success('');
  int applyCallCount = 0;
  int prereqProbeCount = 0;
  bool firewallOffloadDisabled = false;

  @override
  Future<BandwidthThrottlingPrerequisites>
  checkBandwidthThrottlingPrerequisites(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    BuildContext? context,
  }) async {
    prereqProbeCount++;
    return prereqsToReturn;
  }

  @override
  Future<RpcResult<String>> applyClientSpeedLimitsDetailed(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required List<ClientSpeedLimit> limits,
    required RouterCapabilities capabilities,
    BuildContext? context,
  }) async {
    applyCallCount++;
    if (!applyResultToReturn.isSuccess) {
      return applyResultToReturn;
    }
    return super.applyClientSpeedLimitsDetailed(
      ipAddress,
      sysauth,
      useHttps,
      limits: limits,
      capabilities: capabilities,
      context: context,
    );
  }

  @override
  Future<bool> applyClientSpeedLimits(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required List<ClientSpeedLimit> limits,
    required RouterCapabilities capabilities,
    BuildContext? context,
  }) async {
    final res = await applyClientSpeedLimitsDetailed(
      ipAddress,
      sysauth,
      useHttps,
      limits: limits,
      capabilities: capabilities,
      context: context,
    );
    return res.isSuccess;
  }

  @override
  Future<dynamic> uciSet(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String config,
    required String section,
    required Map<String, dynamic> values,
    BuildContext? context,
  }) async {
    if (config == 'firewall' &&
        values['flow_offloading'] == '0' &&
        values['flow_offloading_hw'] == '0') {
      firewallOffloadDisabled = true;
      prereqsToReturn = prereqsToReturn.copyWith(
        softwareFlowOffloading: false,
        hardwareFlowOffloading: false,
      );
    }
    return [0];
  }
}

class _StubAuth implements IAuthService {
  @override
  String? get sysauth => 'test_token';
  @override
  bool get useHttps => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Client testClient;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    testClient = Client(
      ipAddress: '192.168.1.150',
      macAddress: 'AA:BB:CC:DD:EE:FF',
      hostname: 'Test-Laptop',
      connectionType: ConnectionType.wireless,
      isConnected: true,
    );
  });

  group('ClientSpeedLimitDialog UI tests', () {
    testWidgets('renders inputs and suggestion chips correctly', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(body: ClientSpeedLimitDialog(client: testClient)),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      // Verify client details
      expect(find.text('Test-Laptop'), findsOneWidget);
      expect(find.textContaining('192.168.1.150'), findsOneWidget);
      // Verify enable toggle is removed
      expect(find.text('Enable Speed Restriction'), findsNothing);
      expect(find.byType(Switch), findsNothing);

      // Verify labels
      expect(find.text('Download Limit'), findsOneWidget);
      expect(find.text('Upload Limit'), findsOneWidget);

      // Verify suggestion chips: 1 Mbps, 2 Mbps, 5 Mbps, 10 Mbps, 15 Mbps
      expect(find.text('1 Mbps'), findsAtLeastNWidgets(1));
      expect(find.text('2 Mbps'), findsAtLeastNWidgets(1));
      expect(find.text('5 Mbps'), findsAtLeastNWidgets(1));
      expect(find.text('10 Mbps'), findsAtLeastNWidgets(1));
      expect(find.text('15 Mbps'), findsAtLeastNWidgets(1));

      // Tap 15 Mbps suggestion chip under Download
      final chip15 = find.widgetWithText(ActionChip, '15 Mbps').first;
      await tester.tap(chip15);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      // Verify download field updated to 15
      expect(find.text('15'), findsOneWidget);
    });

    testWidgets('suggestion chip under upload sets Kbps correctly', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(body: ClientSpeedLimitDialog(client: testClient)),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      // Tap 512 Kbps suggestion chip under Upload
      final chip512 = find.widgetWithText(ActionChip, '512 Kbps');
      expect(chip512, findsOneWidget);
      await tester.tap(chip512);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      // Verify upload field updated to 512
      expect(find.text('512'), findsOneWidget);
    });
  });

  group('BandwidthThrottlingSummaryScreen UI tests', () {
    testWidgets('renders empty state when no clients throttled', (
      tester,
    ) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: BandwidthThrottlingSummaryScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Bandwidth Throttling'), findsOneWidget);
      expect(find.text('No Speed Restrictions Active'), findsOneWidget);
      expect(find.text('Add Speed Limit'), findsOneWidget);
    });

    testWidgets('renders throttled clients when present in state', (
      tester,
    ) async {
      final appState = AppState.instance;
      final speedLimit = ClientSpeedLimit(
        targetMac: testClient.macAddress,
        ipAddress: testClient.ipAddress,
        downloadValue: 10,
        downloadUnit: 'Mbps',
        uploadValue: 2,
        uploadUnit: 'Mbps',
        enabled: true,
        hostname: 'Test-Laptop',
        updatedAt: DateTime.now(),
      );

      await appState.setClientSpeedLimit(speedLimit: speedLimit);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: BandwidthThrottlingSummaryScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Bandwidth Throttling'), findsOneWidget);
      expect(find.textContaining('1 Active Speed Restriction'), findsOneWidget);
      expect(find.text('Test-Laptop'), findsOneWidget);
      expect(find.textContaining('10.0 Mbps'), findsAtLeastNWidgets(1));
      expect(find.textContaining('2.0 Mbps'), findsAtLeastNWidgets(1));
      // Verify toggle switch is removed from throttled client card
      expect(find.byType(Switch), findsNothing);
    });

    testWidgets('only shows throttled clients for active router profile', (
      tester,
    ) async {
      final appState = AppState.instance;

      final routerA = model.Router(
        id: 'router_profile_A',
        ipAddress: '192.168.1.1',
        username: 'root',
        password: 'password',
        useHttps: false,
        name: 'Office Router',
      );

      final routerB = model.Router(
        id: 'router_profile_B',
        ipAddress: '10.0.0.1',
        username: 'root',
        password: 'password',
        useHttps: false,
        name: 'Home Router',
      );

      // Set speed limit specifically on Router A
      final speedLimitA = ClientSpeedLimit(
        targetMac: 'AA:BB:CC:11:22:33',
        ipAddress: '192.168.1.55',
        downloadValue: 15,
        downloadUnit: 'Mbps',
        uploadValue: 5,
        uploadUnit: 'Mbps',
        enabled: true,
        hostname: 'Office-Workstation',
        updatedAt: DateTime.now(),
      );
      await appState.setClientSpeedLimit(
        speedLimit: speedLimitA,
        routerId: routerA.id,
      );

      // Make Router B active: it should NOT show Router A's throttled clients
      appState.setSelectedRouterForTesting(routerB);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: BandwidthThrottlingSummaryScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Bandwidth Throttling'), findsOneWidget);
      expect(find.text('Home Router (10.0.0.1)'), findsOneWidget);
      expect(find.text('No Speed Restrictions Active'), findsOneWidget);
      expect(find.text('Office-Workstation'), findsNothing);

      // Now switch active router profile to Router A
      appState.setSelectedRouterForTesting(routerA);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      // Router A should now show its throttled client
      expect(find.text('Office Router (192.168.1.1)'), findsOneWidget);
      expect(find.text('Office-Workstation'), findsOneWidget);
      expect(find.textContaining('15.0 Mbps'), findsAtLeastNWidgets(1));
      expect(find.textContaining('5.0 Mbps'), findsAtLeastNWidgets(1));
    });

    testWidgets(
      'disabling or removing speed limit transitions to empty state without black screen or crash',
      (tester) async {
        final appState = AppState.instance;

        final router = model.Router(
          id: 'router_test_toggle',
          ipAddress: '192.168.1.1',
          username: 'root',
          password: 'password',
          useHttps: false,
          name: 'Test Router',
        );
        appState.setSelectedRouterForTesting(router);

        final limit = ClientSpeedLimit(
          targetMac: 'AA:BB:CC:DD:EE:FF',
          ipAddress: '192.168.1.50',
          downloadValue: 10,
          downloadUnit: 'Mbps',
          uploadValue: 2,
          uploadUnit: 'Mbps',
          enabled: true,
          hostname: 'Removable-Client',
          updatedAt: DateTime.now(),
        );
        await appState.setClientSpeedLimit(
          speedLimit: limit,
          routerId: router.id,
        );

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: BandwidthThrottlingSummaryScreen()),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('Removable-Client'), findsOneWidget);

        // Now remove the client limit
        await appState.removeClientSpeedLimit(
          'AA:BB:CC:DD:EE:FF',
          routerId: router.id,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 100));

        // Verifies that empty state renders without crashing with ref.watch error
        expect(find.text('No Speed Restrictions Active'), findsOneWidget);
        expect(find.text('Removable-Client'), findsNothing);
      },
    );
  });

  group('BandwidthThrottling Preflight Checks & Install Flow', () {
    late AppState appState;
    late _ThrottlingFakeApiService fakeApi;
    const tcMissingPrereqs = BandwidthThrottlingPrerequisites(
      tcAvailable: false,
      schedModulesAvailable: false,
      nftAvailable: true,
      actPoliceAvailable: false,
      softwareFlowOffloading: false,
      hardwareFlowOffloading: false,
    );
    const tcMissingAndOffloadPrereqs = BandwidthThrottlingPrerequisites(
      tcAvailable: false,
      schedModulesAvailable: false,
      nftAvailable: true,
      actPoliceAvailable: false,
      softwareFlowOffloading: true,
      hardwareFlowOffloading: true,
    );
    const offloadOnlyPrereqs = BandwidthThrottlingPrerequisites(
      tcAvailable: true,
      schedModulesAvailable: true,
      nftAvailable: true,
      actPoliceAvailable: true,
      softwareFlowOffloading: true,
      hardwareFlowOffloading: true,
    );

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      SelfDeviceGuard.setMockLocalAddresses(const {});
      appState = AppState.instance;
      fakeApi = _ThrottlingFakeApiService();
      appState.setApiServiceForTesting(fakeApi);
      appState.setAuthServiceForTesting(_StubAuth());
      appState.setSelectedRouterForTesting(
        model.Router(
          id: 'preflight_test_router',
          ipAddress: '192.168.1.1',
          username: 'root',
          password: 'password',
          useHttps: false,
          name: 'Test Router',
        ),
      );
      appState.setFreeDiskSpaceForTesting(12 * 1024 * 1024);
      appState.setDashboardDataForTesting({
        'mountPoints': [
          {
            'mount': '/overlay',
            'device': '/dev/ubi0_3',
            'fs': 'ubifs',
            'size': 20971520,
            'used': 8388608,
            'avail': 12582912,
            'options': 'rw,noatime',
          },
        ],
      });
      appState.setCapabilitiesForTesting(
        RouterCapabilities(
          routerId: 'preflight_test_router',
          probedAt: DateTime.now(),
          packageEngine: PackageManagerEngine.apk,
          uciPermissions: const {
            '*': ['read', 'write'],
          },
        ),
      );
    });

    tearDown(() async {
      SelfDeviceGuard.setMockLocalAddresses(null);
      SharedPreferences.setMockInitialValues({});
      await appState.loadSpeedLimitsForRouter('preflight_test_router');
      appState.setThrottlingPrerequisitesForTesting(
        null,
        routerId: 'preflight_test_router',
      );
      appState.clearFreeDiskSpaceForTesting();
      appState.setDashboardDataForTesting(null);
      appState.setCapabilitiesForTesting(null);
      appState.setSelectedRouterForTesting(null);
      appState.routerService?.clearAllRoutersInMemory();
      appState.cancelThroughputTimer();
      appState.setApiServiceForTesting(MockApiService());
    });

    testWidgets(
      'ClientSpeedLimitDialog surfaces tc-tiny missing & flow offloading banners',
      (tester) async {
        fakeApi.prereqsToReturn = tcMissingAndOffloadPrereqs;

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: ClientSpeedLimitDialog(
                  client: testClient,
                  routerId: 'preflight_test_router',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Traffic Control (tc) Package Missing'),
          findsOneWidget,
        );
        expect(find.text('Install Packages'), findsOneWidget);
        expect(find.text('Flow Offloading Active'), findsOneWidget);
        expect(find.text('Disable in Firewall'), findsOneWidget);
      },
    );

    testWidgets(
      'tapping Apply with missing tc opens PackageInstallDialog and aborting blocks apply',
      (tester) async {
        fakeApi.prereqsToReturn = tcMissingPrereqs;

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: ClientSpeedLimitDialog(
                  client: testClient,
                  routerId: 'preflight_test_router',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final applyBtn = find.widgetWithText(FilledButton, 'Apply');
        await tester.ensureVisible(applyBtn);
        await tester.pumpAndSettle();
        await tester.tap(applyBtn);
        await tester.pumpAndSettle();

        // PackageInstallDialog opened with tc-tiny & storage verification
        expect(find.text('Install Traffic Control Packages'), findsOneWidget);
        expect(find.text('tc-tiny'), findsOneWidget);
        expect(find.text('Free space in /overlay: 12.0 MB'), findsOneWidget);

        // Cancel installation -> abort save, zero QoS applies attempted
        final cancelBtn = find.widgetWithText(TextButton, 'Cancel');
        await tester.ensureVisible(cancelBtn);
        await tester.tap(cancelBtn);
        await tester.pumpAndSettle();

        expect(fakeApi.applyCallCount, 0);
      },
    );

    testWidgets(
      'PackageInstallDialog launched from throttling blocks Install Now when storage is full or read-only',
      (tester) async {
        fakeApi.prereqsToReturn = tcMissingPrereqs;
        appState.setFreeDiskSpaceForTesting(0);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: ClientSpeedLimitDialog(
                  client: testClient,
                  routerId: 'preflight_test_router',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final applyBtn = find.widgetWithText(FilledButton, 'Apply');
        await tester.ensureVisible(applyBtn);
        await tester.pumpAndSettle();
        await tester.tap(applyBtn);
        await tester.pumpAndSettle();

        final installBtn = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Install Now'),
        );
        expect(installBtn.onPressed, isNull);
      },
    );

    testWidgets(
      'upload-only limit on nft router succeeds without requiring tc',
      (tester) async {
        fakeApi.prereqsToReturn = tcMissingPrereqs;

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: ClientSpeedLimitDialog(
                  client: testClient,
                  routerId: 'preflight_test_router',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Clear download field -> upload-only limit (2 Mbps)
        final dlField = find.byType(TextFormField).first;
        await tester.enterText(dlField, '0');
        await tester.pump();

        final applyBtn = find.widgetWithText(FilledButton, 'Apply');
        await tester.ensureVisible(applyBtn);
        await tester.pumpAndSettle();
        await tester.tap(applyBtn);
        await tester.pumpAndSettle();

        expect(find.text('Install Traffic Control Packages'), findsNothing);
        expect(fakeApi.applyCallCount, 1);
      },
    );

    testWidgets(
      'flow offloading warning dialog aborts on Cancel and proceeds on Apply Anyway',
      (tester) async {
        fakeApi.prereqsToReturn = offloadOnlyPrereqs;

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: ClientSpeedLimitDialog(
                  client: testClient,
                  routerId: 'preflight_test_router',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final applyBtn = find.widgetWithText(FilledButton, 'Apply');
        await tester.ensureVisible(applyBtn);
        await tester.pumpAndSettle();
        await tester.tap(applyBtn);
        await tester.pumpAndSettle();

        expect(find.text('Apply Anyway'), findsOneWidget);
        expect(find.text('Disable in Firewall'), findsAtLeastNWidgets(1));

        // Cancel aborts apply
        await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel').last);
        await tester.pumpAndSettle();
        expect(fakeApi.applyCallCount, 0);

        // Retry and choose Apply Anyway -> applies
        await tester.ensureVisible(applyBtn);
        await tester.pumpAndSettle();
        await tester.tap(applyBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Apply Anyway'));
        await tester.pumpAndSettle();
        expect(fakeApi.applyCallCount, 1);
      },
    );

    testWidgets(
      'BandwidthThrottlingSummaryScreen shows prerequisite banners in empty state',
      (tester) async {
        fakeApi.prereqsToReturn = tcMissingAndOffloadPrereqs;

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: BandwidthThrottlingSummaryScreen(
                routerId: 'preflight_test_router',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('Traffic Control (tc) Package Missing'),
          findsOneWidget,
        );
        expect(find.text('Flow Offloading Active'), findsOneWidget);
        expect(find.text('No Speed Restrictions Active'), findsOneWidget);
      },
    );

    testWidgets(
      'BandwidthThrottlingSummaryScreen Disable in Firewall re-applies active limits',
      (tester) async {
        appState.routerService?.updateRouterInMemory(
          model.Router(
            id: 'preflight_test_router',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'password',
            useHttps: false,
            name: 'Test Router',
          ),
        );
        fakeApi.prereqsToReturn = offloadOnlyPrereqs;
        await appState.setClientSpeedLimit(
          speedLimit: ClientSpeedLimit(
            targetMac: '02:99:88:77:66:55',
            ipAddress: '192.168.1.150',
            downloadValue: 10,
            downloadUnit: 'Mbps',
            uploadValue: 2,
            uploadUnit: 'Mbps',
            enabled: true,
            hostname: 'Test-Laptop',
            updatedAt: DateTime(2026, 11, 28),
          ),
          routerId: 'preflight_test_router',
        );
        fakeApi.applyCallCount = 0;

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: BandwidthThrottlingSummaryScreen(
                routerId: 'preflight_test_router',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Flow Offloading Active'), findsOneWidget);

        await tester.tap(find.text('Disable in Firewall'));
        await tester.pumpAndSettle();

        expect(fakeApi.firewallOffloadDisabled, isTrue);
        expect(fakeApi.applyCallCount, 1);
        expect(find.text('Flow Offloading Active'), findsNothing);
        expect(find.text('Test-Laptop'), findsOneWidget);

        // Stop background throughput timer started by dashboard refresh
        // before _verifyInvariants checks for pending timers.
        appState.cancelThroughputTimer();
      },
    );
  });

  group('AppState Throttling Install Fallback & Rollback', () {
    late AppState appState;
    late _ThrottlingFakeApiService fakeApi;

    setUp(() {
      appState = AppState.instance;
      fakeApi = _ThrottlingFakeApiService();
      appState.setApiServiceForTesting(fakeApi);
      appState.setAuthServiceForTesting(_StubAuth());
      appState.setSelectedRouterForTesting(
        model.Router(
          id: 'rollback_test_router',
          ipAddress: '192.168.1.1',
          username: 'root',
          password: 'password',
          useHttps: false,
          name: 'Rollback Router',
        ),
      );
      appState.setCapabilitiesForTesting(
        RouterCapabilities(
          routerId: 'rollback_test_router',
          probedAt: DateTime.now(),
          packageEngine: PackageManagerEngine.apk,
          uciPermissions: const {
            '*': ['read', 'write'],
          },
        ),
      );
    });

    tearDown(() {
      appState.setThrottlingPrerequisitesForTesting(
        null,
        routerId: 'rollback_test_router',
      );
      appState.setCapabilitiesForTesting(null);
      appState.setSelectedRouterForTesting(null);
      appState.routerService?.clearAllRoutersInMemory();
      appState.cancelThroughputTimer();
      appState.setApiServiceForTesting(MockApiService());
    });

    test(
      'installBandwidthThrottlingPackages updates feeds and falls back to tc on 19.07',
      () async {
        appState.setThrottlingPrerequisitesForTesting(
          const BandwidthThrottlingPrerequisites(
            tcAvailable: false,
            schedModulesAvailable: false,
            nftAvailable: false,
            actPoliceAvailable: false,
            softwareFlowOffloading: false,
            hardwareFlowOffloading: false,
          ),
          routerId: 'rollback_test_router',
        );

        final calls = <String>[];
        int updateCalls = 0;

        final res = await appState.installBandwidthThrottlingPackages(
          routerId: 'rollback_test_router',
          packageInstallerOverride: (pkg) async {
            calls.add(pkg);
            if (pkg == 'tc-tiny') {
              return RpcResult.failed("Unknown package 'tc-tiny'");
            }
            return RpcResult.success('Installing $pkg...');
          },
          packageListUpdaterOverride: () async {
            updateCalls++;
            return RpcResult.success('Updated');
          },
        );

        expect(res.isSuccess, isTrue);
        expect(updateCalls, 1);
        // Tried tc-tiny, updated feeds, retried tc-tiny, fell back to tc
        expect(calls, ['tc-tiny', 'tc-tiny', 'tc']);
      },
    );

    test(
      'installBandwidthThrottlingPackages does not update feeds on fatal OOM error',
      () async {
        appState.setThrottlingPrerequisitesForTesting(
          const BandwidthThrottlingPrerequisites(
            tcAvailable: false,
            schedModulesAvailable: false,
            nftAvailable: true,
            actPoliceAvailable: false,
            softwareFlowOffloading: false,
            hardwareFlowOffloading: false,
          ),
          routerId: 'rollback_test_router',
        );

        int updateCalls = 0;
        final res = await appState.installBandwidthThrottlingPackages(
          routerId: 'rollback_test_router',
          packageInstallerOverride: (pkg) async =>
              RpcResult.failed('Out of memory', code: 137),
          packageListUpdaterOverride: () async {
            updateCalls++;
            return RpcResult.success('Updated');
          },
        );

        expect(res.isSuccess, isFalse);
        expect(res.isMemoryExhausted, isTrue);
        expect(updateCalls, 0);
      },
    );

    test(
      'setClientSpeedLimit and removeClientSpeedLimit roll back state on failure',
      () async {
        const mac = 'AA:BB:CC:DD:EE:11';
        final initialLimit = ClientSpeedLimit(
          targetMac: mac,
          ipAddress: '192.168.1.99',
          downloadValue: 10,
          downloadUnit: 'Mbps',
          uploadValue: 2,
          uploadUnit: 'Mbps',
          enabled: true,
          updatedAt: DateTime(2026, 11, 28),
        );

        // First succeed so initialLimit is persisted in memory
        expect(
          await appState.setClientSpeedLimit(
            speedLimit: initialLimit,
            routerId: 'rollback_test_router',
          ),
          isTrue,
        );
        expect(
          appState
              .getClientSpeedLimit(mac, routerId: 'rollback_test_router')
              ?.downloadValue,
          10,
        );

        // Fail updating to 5 Mbps -> should restore 10 Mbps and record error
        fakeApi.applyResultToReturn = RpcResult.failed(
          'tc utility missing on router. Install tc-tiny (or tc) to enforce download limits.',
        );
        final updatedLimit = initialLimit.copyWith(downloadValue: 5);
        final updateOk = await appState.setClientSpeedLimit(
          speedLimit: updatedLimit,
          routerId: 'rollback_test_router',
        );
        expect(updateOk, isFalse);
        expect(appState.lastSpeedLimitError, contains('tc utility missing'));
        expect(
          appState
              .getClientSpeedLimit(mac, routerId: 'rollback_test_router')
              ?.downloadValue,
          10,
        );

        // Fail adding a brand-new limit -> should NOT leave phantom entry
        const newMac = 'AA:BB:CC:DD:EE:22';
        final newOk = await appState.setClientSpeedLimit(
          speedLimit: initialLimit.copyWith(targetMac: newMac),
          routerId: 'rollback_test_router',
        );
        expect(newOk, isFalse);
        expect(
          appState.getClientSpeedLimit(
            newMac,
            routerId: 'rollback_test_router',
          ),
          isNull,
        );

        // Fail removing initialLimit -> should restore it in memory
        final removeOk = await appState.removeClientSpeedLimit(
          mac,
          routerId: 'rollback_test_router',
        );
        expect(removeOk, isFalse);
        expect(
          appState
              .getClientSpeedLimit(mac, routerId: 'rollback_test_router')
              ?.downloadValue,
          10,
        );
      },
    );
  });
}
