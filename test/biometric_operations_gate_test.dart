// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async' show unawaited;
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/client_speed_limit.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/modules/package_manager/screens/package_manager_screen.dart';
import 'package:yet_another_luci_app/modules/services_system/screens/services_system_screen.dart';
import 'package:yet_another_luci_app/modules/ssh_console/screens/ssh_console_screen.dart';
import 'package:yet_another_luci_app/modules/ssh_console/ssh_console_module.dart';
import 'package:yet_another_luci_app/modules/system_backup_upgrade/models/upgrade_models.dart';
import 'package:yet_another_luci_app/modules/system_backup_upgrade/screens/system_backup_upgrade_screen.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_persistent_session_interface.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/mock_auth_service.dart';
import 'package:yet_another_luci_app/services/mock_biometric_auth_service.dart';
import 'package:yet_another_luci_app/services/mock_ssh_persistent_session.dart';
import 'package:yet_another_luci_app/services/mock_ssh_service.dart';
import 'package:yet_another_luci_app/services/service_factory.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/biometric_gate_helper.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import 'package:yet_another_luci_app/widgets/throttling_preflight_helper.dart';

class _TrackingSshPersistentSession extends MockSshPersistentSession {
  _TrackingSshPersistentSession(this.onConnect);

  final VoidCallback onConnect;

  @override
  Future<SshConnectResult> connect({
    required String host,
    required String username,
    required String password,
    int port = 22,
    Duration connectTimeout = const Duration(seconds: 15),
  }) {
    onConnect();
    return super.connect(
      host: host,
      username: username,
      password: password,
      port: port,
      connectTimeout: connectTimeout,
    );
  }
}

class _TrackingSshServiceFactory extends ReviewerModeServiceFactory {
  int connectCalls = 0;

  @override
  ISshPersistentSession createSshPersistentSession() =>
      _TrackingSshPersistentSession(() => connectCalls++);
}

class _OperationsStubAuthService implements IAuthService {
  @override
  String? get sysauth => 'mock_auth_token';

  @override
  bool get useHttps => false;

  @override
  bool get isAuthenticated => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

RouterCapabilities _opkgCaps() {
  return RouterCapabilities(
    routerId: 'r_ops',
    ubusObjects: const {'uci', 'system', 'file', 'luci', 'iwinfo'},
    ubusMethods: const {
      'uci': ['get', 'set'],
      'system': ['info', 'board'],
      'file': ['exec', 'read', 'stat', 'write', 'remove'],
      'luci': ['getMountPoints'],
      'iwinfo': ['info', 'scan'],
    },
    packageEngine: PackageManagerEngine.opkg,
    firewallBackend: FirewallBackend.fw4,
    networkModel: NetworkModel.dsa,
    releaseVersion: '25.12.6',
    boardName: 'test-board',
    probedAt: DateTime.now(),
  );
}

class _RecordingOpsApiService extends MockApiService {
  final List<String> installedCalls = [];
  final List<String> removedCalls = [];
  final List<String> upgradedCalls = [];
  final List<String> updateListCalls = [];
  final List<Map<String, dynamic>> rawCalls = [];
  bool failNextInstallWithMissingIndex = false;
  bool emulateDynamicDdnsState = false;
  int ddnsUciGetCalls = 0;

  @override
  Future<Map<String, Set<String>>> fetchAssociatedStations() async {
    return <String, Set<String>>{
      'wlan0': <String>{'AA:BB:CC:11:22:33'},
    };
  }

  @override
  Future<Map<String, Map<String, dynamic>>> fetchHostHintsWithContext({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
  }) async {
    return <String, Map<String, dynamic>>{};
  }

  @override
  Future<Map<String, dynamic>?> fetchWireGuardPeers({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String interface,
  }) async {
    return null;
  }

  @override
  Future<BandwidthThrottlingPrerequisites>
  checkBandwidthThrottlingPrerequisites(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    final installed = installedCalls.contains('tc-tiny');
    return BandwidthThrottlingPrerequisites(
      tcAvailable: installed,
      schedModulesAvailable: installed,
      nftAvailable: true,
      actPoliceAvailable: false,
      softwareFlowOffloading: false,
      hardwareFlowOffloading: false,
    );
  }

  @override
  Future<String?> execDirectCgi(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String command,
    List<String>? params,
    int stderr = 0,
  }) async {
    if (command == '/usr/libexec/package-manager-call') {
      final args = params ?? const <String>[];
      if (args.contains('list-installed')) {
        return '''
Package: curl
Version: 8.4
Status: install ok installed
Description: Command line transfer tool
''';
      }
      if (args.contains('list-available')) {
        return '''
Package: curl
Version: 8.5
Description: Command line transfer tool

Package: htop
Version: 3.3
Description: Interactive process viewer
''';
      }
      if (args.contains('update')) {
        updateListCalls.add('update');
        failNextInstallWithMissingIndex = false;
        return jsonEncode({
          'code': 0,
          'pkmcmd': 'apk update',
          'stdout': 'OK: package lists updated',
          'stderr': '',
        });
      }
      if (args.length >= 2 && args.first == 'install') {
        if (failNextInstallWithMissingIndex) {
          return jsonEncode({
            'code': 1,
            'pkmcmd': 'apk add ${args[1]}',
            'stdout': '',
            'stderr':
                'ERROR: unable to select packages:\n  ${args[1]} (no such package)',
          });
        }
        installedCalls.add(args[1]);
        return jsonEncode({
          'code': 0,
          'pkmcmd': 'opkg install ${args[1]}',
          'stdout': 'Installing ${args[1]}...',
          'stderr': '',
        });
      }
      if (args.length >= 2 && args.first == 'remove') {
        removedCalls.add(args[1]);
        return jsonEncode({
          'code': 0,
          'pkmcmd': 'opkg remove ${args[1]}',
          'stdout': 'Removing ${args[1]}...',
          'stderr': '',
        });
      }
      if (args.length >= 2 && args.first == 'upgrade') {
        upgradedCalls.add(args[1]);
        return jsonEncode({
          'code': 0,
          'pkmcmd': 'opkg upgrade ${args[1]}',
          'stdout': 'Upgrading ${args[1]}...',
          'stderr': '',
        });
      }
    }
    return super.execDirectCgi(
      ipAddress,
      sysauth,
      useHttps,
      command: command,
      params: params,
      stderr: stderr,
    );
  }

  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
    rawCalls.add({'object': object, 'method': method, 'params': params});

    if (object == 'session' && method == 'access') {
      return [
        0,
        {
          'ubus': {
            'uci': ['get', 'set'],
            'system': ['info', 'board'],
            'file': ['exec', 'read', 'stat', 'write', 'remove'],
            'luci': ['getMountPoints'],
            'iwinfo': ['info', 'scan'],
          },
          'uci': {
            'network': ['read'],
            'firewall': ['read'],
            'system': ['read'],
          },
          'file': {
            '/bin/sh': ['exec'],
            '/usr/libexec/package-manager-call': ['exec'],
            '/sbin/firstboot': ['exec'],
            '/sbin/sysupgrade': ['exec'],
          },
        },
      ];
    }
    if (object == 'file' && method == 'stat') {
      final path = params?['path']?.toString() ?? '';
      if (path == '/lib/apk/db/installed') {
        return [
          1,
          {'error': 'No such file or directory'},
        ];
      }
      return [
        0,
        {'type': 'file', 'path': path},
      ];
    }
    if (object == 'uci' && method == 'get') {
      if (emulateDynamicDdnsState && params?['config'] == 'ddns') {
        ddnsUciGetCalls++;
        final hasDdns =
            installedCalls.contains('ddns-scripts') &&
            !removedCalls.contains('ddns-scripts');
        if (!hasDdns) {
          return [4];
        }
        return [
          0,
          {
            'values': {
              'global': {'is_enabled': '0'},
            },
          },
        ];
      }
      return [0, <String, dynamic>{}];
    }
    if (object == 'luci' && method == 'getMountPoints') {
      return [
        0,
        {
          'result': [
            {'mount': '/overlay', 'free': 42 * 1024 * 1024},
          ],
        },
      ];
    }
    if (object == 'system' && method == 'info') {
      return [
        0,
        {
          'root': {'avail': 42 * 1024},
          'memory': {'total': 512 * 1024 * 1024, 'free': 256 * 1024 * 1024},
        },
      ];
    }
    if (object == 'system' && method == 'board') {
      return [
        0,
        {
          'hostname': 'OpenWrt-Test',
          'board_name': 'test-board',
          'release': {'version': '25.12.6', 'description': 'OpenWrt 25.12.6'},
        },
      ];
    }
    if (object == 'file' && method == 'exec') {
      if (params?['command'] == '/usr/libexec/package-manager-call') {
        final rawParams = (params?['params'] as List?)
            ?.map((e) => e.toString())
            .toList();
        final out = await execDirectCgi(
          ipAddress,
          sysauth,
          useHttps,
          command: '/usr/libexec/package-manager-call',
          params: rawParams,
          stderr: 1,
        );
        return [
          0,
          {'code': 0, 'stdout': out ?? '', 'stderr': ''},
        ];
      }
      return [
        0,
        {'code': 0, 'stdout': '', 'stderr': ''},
      ];
    }
    if (object == 'network.interface' && method == 'dump') {
      return [
        0,
        {'interface': <dynamic>[]},
      ];
    }
    if (object == 'luci-rpc' && method == 'getBoardJSON') {
      return [
        0,
        {
          'release': {'version': '25.12.6', 'description': 'OpenWrt 25.12.6'},
        },
      ];
    }
    return [0, <String, dynamic>{}];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState appState;
  late MockBiometricAuthService mockBio;
  late _RecordingOpsApiService mockApi;

  Future<void> pumpUntilFound(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
      if (finder.evaluate().isNotEmpty) {
        return;
      }
    }
  }

  Widget wrap(Widget home) {
    return ProviderScope(
      child: MaterialApp(
        theme: LuciTheme.buildLightTheme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: home,
      ),
    );
  }

  setUpAll(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    appState = AppState.instance;
    await appState.initializationFuture;
  });

  var routerSeq = 0;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    LuciToastManager.dismissAll();
    mockBio = MockBiometricAuthService();
    mockApi = _RecordingOpsApiService();
    final router = model.Router(
      id: 'r_ops_${++routerSeq}',
      ipAddress: '192.168.1.1',
      username: 'root',
      password: 'pw',
      useHttps: false,
      name: 'Ops Router',
    );
    appState.setBiometricAuthServiceForTesting(mockBio);
    appState.setAuthServiceForTesting(_OperationsStubAuthService());
    appState.setApiServiceForTesting(mockApi);
    appState.setSshServiceForTesting(MockSshService());
    appState.setSelectedRouterForTesting(router);
    appState.routerService?.updateRouterInMemory(router);
    appState.setCapabilitiesForTesting(_opkgCaps());
    appState.setBiometricPreferencesForTesting(const BiometricPreferences());
  });

  tearDown(() async {
    appState.cancelThroughputTimer();
    appState.invalidateInFlightDashboardFetches();
    appState.setDashboardDataForTesting(null);
    appState.setIsDashboardLoadingForTesting(false);
    appState.setSelectedRouterForTesting(null);
    appState.routerService?.clearAllRoutersInMemory();
    appState.setCapabilitiesForTesting(null);
    appState.clientControllerForTesting?.resetState();
    LuciToastManager.dismissAll();
  });

  testWidgets(
    'PackageManagerScreen gates install, custom install, and uninstall behind requireForPackageChanges while leaving upgrades ungated',
    (tester) async {
      tester.view.physicalSize = const Size(540, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      appState.setBiometricPreferencesForTesting(
        const BiometricPreferences(requireForPackageChanges: true),
      );

      await tester.pumpWidget(wrap(const PackageManagerScreen()));
      await pumpUntilFound(tester, find.byType(TabBarView));
      await tester.pumpAndSettle();

      // 1. Custom Install -> denied blocks RPC, approved executes installCustomPackage
      final customBtn = find.byIcon(Icons.add_box_outlined);
      await tester.tap(customBtn);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'nano',
      );
      await tester.pump();
      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(ElevatedButton, 'Install'),
        ),
      );
      await tester.pumpAndSettle();
      expect(mockBio.authenticateCalls, equals(1));
      expect(mockApi.installedCalls, isEmpty);

      // Re-open custom install and approve
      await tester.tap(customBtn);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'nano',
      );
      await tester.pump();
      mockBio.setNextOutcome(const BiometricAuthOutcome.success());
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(ElevatedButton, 'Install'),
        ),
      );
      await pumpUntilFound(tester, find.textContaining('installed'));
      expect(mockBio.authenticateCalls, equals(2));
      expect(mockApi.installedCalls, contains('nano'));

      // 2. Installed tab -> Uninstall curl -> denied blocks remove, approved executes remove
      await tester.tap(find.text('Installed'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('curl').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Uninstall').last);
      await tester.pumpAndSettle();

      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(ElevatedButton, 'Uninstall'),
        ),
      );
      await tester.pumpAndSettle();
      expect(mockBio.authenticateCalls, equals(3));
      expect(mockApi.removedCalls, isEmpty);

      // Approve uninstall
      await tester.tap(find.text('curl').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Uninstall').last);
      await tester.pumpAndSettle();
      mockBio.setNextOutcome(const BiometricAuthOutcome.success());
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(ElevatedButton, 'Uninstall'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(mockBio.authenticateCalls, equals(4));
      expect(mockApi.removedCalls, equals(['curl']));

      // 3. Available tab -> Install htop -> denied blocks install, approved runs install
      await tester.tap(find.text('Available'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('htop').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Install').last);
      await tester.pumpAndSettle();

      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(ElevatedButton, 'Install'),
        ),
      );
      await tester.pumpAndSettle();
      expect(mockBio.authenticateCalls, equals(5));
      expect(mockApi.installedCalls, isNot(contains('htop')));

      await tester.tap(find.text('htop').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Install').last);
      await tester.pumpAndSettle();
      mockBio.setNextOutcome(const BiometricAuthOutcome.success());
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(ElevatedButton, 'Install'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(mockBio.authenticateCalls, equals(6));
      expect(mockApi.installedCalls, contains('htop'));

      // 4. Updates tab -> Upgrade curl does NOT require biometrics
      await tester.tap(find.text('Updates'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('curl').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Upgrade').last);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, 'Upgrade'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));

      expect(mockBio.authenticateCalls, equals(6));
      expect(mockApi.upgradedCalls, equals(['curl']));

      appState.cancelThroughputTimer();
      LuciToastManager.dismissAll();
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 2));
    },
  );

  testWidgets(
    'showThrottlingPackageInstallFlow gates installation behind requireForPackageChanges',
    (tester) async {
      appState.setBiometricPreferencesForTesting(
        const BiometricPreferences(requireForPackageChanges: true),
      );
      const prereqs = BandwidthThrottlingPrerequisites(
        tcAvailable: false,
        schedModulesAvailable: false,
        nftAvailable: true,
        actPoliceAvailable: false,
        softwareFlowOffloading: false,
        hardwareFlowOffloading: false,
      );

      late BuildContext capturedCtx;
      await tester.pumpWidget(
        wrap(
          Builder(
            builder: (context) {
              capturedCtx = context;
              return const Scaffold(body: SizedBox.shrink());
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<bool> awaitWithPumps(Future<bool> future) async {
        bool? done;
        unawaited(future.then((v) => done = v));
        for (var i = 0; i < 300 && done == null; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          if (done == null && i % 4 == 0) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
          }
        }
        expect(
          done,
          isNotNull,
          reason:
              'Flow future did not complete in time '
              '(authCalls=${mockBio.authenticateCalls}, '
              'installed=${mockApi.installedCalls}, '
              'dialogs=${find.byType(AlertDialog).evaluate().length})',
        );
        return done!;
      }

      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );
      final deniedFuture = showThrottlingPackageInstallFlow(
        capturedCtx,
        appState,
        prereqs,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Install Now'));
      expect(await awaitWithPumps(deniedFuture), isFalse);
      expect(mockBio.authenticateCalls, equals(1));
      expect(mockApi.installedCalls, isEmpty);

      mockBio.setNextOutcome(const BiometricAuthOutcome.success());
      final okFuture = showThrottlingPackageInstallFlow(
        capturedCtx,
        appState,
        prereqs,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Install Now'));
      expect(await awaitWithPumps(okFuture), isTrue);
      expect(mockBio.authenticateCalls, equals(2));
      expect(mockApi.installedCalls, contains('tc-tiny'));

      appState.cancelThroughputTimer();
      LuciToastManager.dismissAll();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 2));
    },
  );

  testWidgets(
    'SystemBackupUpgradeScreen gates Factory Reset behind requireForFactoryReset and Firmware Upgrade behind requireForFirmwareUpgrade',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Factory Reset uses MockAuthService or stub with token
      appState.setAuthServiceForTesting(MockAuthService());
      appState.setBiometricPreferencesForTesting(
        const BiometricPreferences(
          requireForFactoryReset: true,
          requireForFirmwareUpgrade: true,
        ),
      );

      const avail = FirmwareUpgradeAvailability(
        status: UpgradeAvailabilityStatus.upgradeAvailable,
        currentVersion: '25.12.6',
        latestVersion: '25.12.7',
        downloadUrl: 'https://downloads.openwrt.org/releases/25.12.7/test.bin',
        imageName: 'openwrt-25.12.7-sysupgrade.bin',
        imageSizeBytes: 8 * 1024 * 1024,
      );

      await tester.pumpWidget(
        wrap(
          const Scaffold(
            body: SystemBackupUpgradeScreen(
              initialUpgradeAvailabilityForTesting: avail,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // 1. Firmware Upgrade gate (Tab 0) -> denied auth blocks download/sysupgrade calls
      final installUpgradeBtn = find.text('Install Upgrade (OpenWrt 25.12.7)');
      await tester.ensureVisible(installUpgradeBtn);
      await tester.tap(installUpgradeBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );
      await tester.tap(find.text('Install Upgrade Now'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(mockBio.authenticateCalls, equals(1));
      final upgradeExecOnDeny = mockApi.rawCalls.any(
        (c) =>
            c['object'] == 'file' &&
            c['method'] == 'exec' &&
            c['params']?['command'] == '/bin/uclient-fetch',
      );
      expect(upgradeExecOnDeny, isFalse);

      // 2. Factory Reset gate (Tab 2) -> denied auth blocks firstboot, approved runs firstboot
      LuciToastManager.dismissAll();
      await tester.tap(find.byType(Tab).at(2));
      await tester.pumpAndSettle();

      final resetBtn = find.widgetWithText(OutlinedButton, 'Perform Reset');
      await Scrollable.ensureVisible(tester.element(resetBtn), alignment: 0.6);
      await tester.pumpAndSettle();
      await tester.tap(resetBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(ElevatedButton, 'Perform Reset'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(mockBio.authenticateCalls, equals(2));
      expect(
        mockApi.rawCalls.any(
          (c) =>
              c['object'] == 'file' &&
              c['method'] == 'exec' &&
              c['params']?['command'] == '/sbin/firstboot',
        ),
        isFalse,
      );

      // Approved Factory Reset proceeds to execute /sbin/firstboot
      LuciToastManager.dismissAll();
      await tester.pump();
      await Scrollable.ensureVisible(tester.element(resetBtn), alignment: 0.6);
      await tester.pumpAndSettle();
      await tester.tap(resetBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      mockBio.setNextOutcome(const BiometricAuthOutcome.success());
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(ElevatedButton, 'Perform Reset'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(mockBio.authenticateCalls, equals(3));
      expect(
        mockApi.rawCalls.any(
          (c) =>
              c['object'] == 'file' &&
              c['method'] == 'exec' &&
              c['params']?['command'] == '/sbin/firstboot',
        ),
        isTrue,
      );

      final dismissBtn = find.widgetWithText(
        ElevatedButton,
        'Dismiss & Return to Dashboard',
      );
      if (dismissBtn.evaluate().isNotEmpty) {
        await tester.tap(dismissBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      }

      appState.cancelThroughputTimer();
      LuciToastManager.dismissAll();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 2));
    },
  );

  testWidgets(
    'BiometricGateHelper.openModule gates SSH Terminal behind requireForSsh with single prompt and no premature SSH connection',
    (tester) async {
      final sshFactory = _TrackingSshServiceFactory();
      ServiceContainer.instance.setFactory(sshFactory);
      addTearDown(() => ServiceContainer.configure(reviewerMode: false));

      appState.setBiometricPreferencesForTesting(
        const BiometricPreferences(requireForSsh: true),
      );

      late BuildContext capturedCtx;
      await tester.pumpWidget(
        wrap(
          Builder(
            builder: (context) {
              capturedCtx = context;
              return const Scaffold(body: SizedBox.shrink());
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Canceled biometric verification blocks SSH navigation and connection
      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );
      final deniedFuture = BiometricGateHelper.openModule(
        capturedCtx,
        appState: appState,
        module: SshConsoleModule(),
      );
      await tester.pumpAndSettle();
      await deniedFuture;

      expect(mockBio.authenticateCalls, equals(1));
      expect(find.byType(SshConsoleScreen), findsNothing);
      expect(sshFactory.connectCalls, equals(0));

      // 2. Approved verification opens SSH Terminal with a single prompt and connects once
      mockBio.setNextOutcome(const BiometricAuthOutcome.success());
      unawaited(
        BiometricGateHelper.openModule(
          capturedCtx,
          appState: appState,
          module: SshConsoleModule(),
        ),
      );
      await tester.pumpAndSettle();

      expect(mockBio.authenticateCalls, equals(2));
      expect(find.byType(SshConsoleScreen), findsOneWidget);
      expect(find.text('Unlock SSH Terminal'), findsNothing);
      expect(sshFactory.connectCalls, equals(1));

      appState.cancelThroughputTimer();
      LuciToastManager.dismissAll();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 2));
    },
  );

  testWidgets(
    'Direct SshConsoleScreen mount stays locked on failed auth and connects once unlocked',
    (tester) async {
      final sshFactory = _TrackingSshServiceFactory();
      ServiceContainer.instance.setFactory(sshFactory);
      addTearDown(() => ServiceContainer.configure(reviewerMode: false));

      appState.setBiometricPreferencesForTesting(
        const BiometricPreferences(requireForSsh: true),
      );
      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );

      await tester.pumpWidget(wrap(const SshConsoleScreen()));
      await tester.pumpAndSettle();

      expect(mockBio.authenticateCalls, equals(1));
      expect(sshFactory.connectCalls, equals(0));
      expect(find.text('Unlock SSH Terminal'), findsOneWidget);

      mockBio.setNextOutcome(const BiometricAuthOutcome.success());
      await tester.tap(find.text('Unlock SSH Terminal'));
      await tester.pumpAndSettle();

      expect(mockBio.authenticateCalls, equals(2));
      expect(sshFactory.connectCalls, equals(1));
      expect(find.text('Unlock SSH Terminal'), findsNothing);

      appState.cancelThroughputTimer();
      LuciToastManager.dismissAll();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 2));
    },
  );

  testWidgets(
    'ServicesSystemScreen gates DDNS one-tap install & uninstall behind requireForPackageChanges after profile switch, updates missing index, and refreshes DDNS state',
    (tester) async {
      tester.view.physicalSize = const Size(540, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      mockApi.emulateDynamicDdnsState = true;
      mockApi.failNextInstallWithMissingIndex = true;
      appState.setAuthServiceForTesting(MockAuthService());

      final routerA = model.Router(
        id: 'r_ddns_a_${++routerSeq}',
        ipAddress: '10.0.0.1',
        username: 'root',
        password: 'pw1',
        useHttps: true,
        name: 'Primary Router',
      );
      final routerB = model.Router(
        id: 'r_ddns_b_${++routerSeq}',
        ipAddress: '10.0.0.100',
        username: 'root',
        password: 'pw2',
        useHttps: true,
        name: 'Secondary Router',
      );
      appState.routerService?.updateRouterInMemory(routerA);
      appState.routerService?.updateRouterInMemory(routerB);
      await tester.runAsync(() => appState.selectRouter(routerB.id));
      appState.cancelThroughputTimer();

      // Verify switching to router B queried uci.get ddns -> [4], caching 'ddns' as absent.
      expect(mockApi.ddnsUciGetCalls, greaterThanOrEqualTo(1));

      appState.setBiometricPreferencesForTesting(
        const BiometricPreferences(requireForPackageChanges: true),
      );

      await tester.pumpWidget(wrap(const ServicesSystemScreen()));
      await pumpUntilFound(tester, find.text('One-Tap Install DDNS Package'));
      await tester.pump(const Duration(milliseconds: 300));

      final enabledInstallNow = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byWidgetPredicate((w) => w is FilledButton && w.enabled),
      );

      // 1. Tap One-Tap Install -> PackageInstallDialog -> Install Now -> Biometric denied blocks install.
      await tester.ensureVisible(find.text('One-Tap Install DDNS Package'));
      await tester.pump();
      await tester.tap(find.text('One-Tap Install DDNS Package'));
      await pumpUntilFound(tester, enabledInstallNow);
      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );
      await tester.tap(enabledInstallNow);
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(mockBio.authenticateCalls, equals(1));
      expect(mockApi.installedCalls, isEmpty);
      expect(find.text('One-Tap Install DDNS Package'), findsOneWidget);

      // 2. Retry install & approve biometrics -> missing index triggers updatePackageLists() -> retries install -> refreshes DDNS state cleanly.
      final ddnsQueriesBeforeInstall = mockApi.ddnsUciGetCalls;
      await tester.ensureVisible(find.text('One-Tap Install DDNS Package'));
      await tester.pump();
      await tester.tap(find.text('One-Tap Install DDNS Package'));
      await pumpUntilFound(tester, enabledInstallNow);
      mockBio.setNextOutcome(const BiometricAuthOutcome.success());
      await tester.tap(enabledInstallNow);
      await pumpUntilFound(tester, find.text('Add DDNS'));
      await tester.pump(const Duration(milliseconds: 300));

      expect(mockBio.authenticateCalls, equals(2));
      expect(mockApi.updateListCalls, equals(['update']));
      expect(mockApi.installedCalls, equals(['ddns-scripts']));
      expect(
        mockApi.ddnsUciGetCalls,
        greaterThan(ddnsQueriesBeforeInstall),
        reason:
            'Installing ddns-scripts must clear cached absent uci.ddns entry so UI refreshes',
      );
      expect(find.text('One-Tap Install DDNS Package'), findsNothing);

      // 3. Uninstall DDNS from menu -> denied blocks remove, approved removes package.
      await tester.ensureVisible(find.byTooltip('DDNS Menu'));
      await tester.pump();
      await tester.tap(find.byTooltip('DDNS Menu'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Uninstall DDNS Package'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Uninstall'),
        ),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(mockBio.authenticateCalls, equals(3));
      expect(mockApi.removedCalls, isEmpty);

      await tester.ensureVisible(find.byTooltip('DDNS Menu'));
      await tester.pump();
      await tester.tap(find.byTooltip('DDNS Menu'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Uninstall DDNS Package'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      mockBio.setNextOutcome(const BiometricAuthOutcome.success());
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Uninstall'),
        ),
      );
      await pumpUntilFound(tester, find.text('One-Tap Install DDNS Package'));
      await tester.pump(const Duration(milliseconds: 300));

      expect(mockBio.authenticateCalls, equals(4));
      expect(mockApi.removedCalls, equals(['ddns-scripts']));

      appState.cancelThroughputTimer();
      LuciToastManager.dismissAll();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 2));
    },
  );
}
