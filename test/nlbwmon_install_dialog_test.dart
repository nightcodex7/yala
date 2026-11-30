// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/models/client.dart';
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/models/rpc_result.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/controllers/bandwidth_monitor_controller.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/models/bandwidth_data.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/screens/bandwidth_monitor_screen.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/state/controllers/client_controller.dart';
import 'package:yet_another_luci_app/widgets/package_install_dialog.dart';

class _NoNlbwmonMockApiService extends MockApiService {
  bool installed = false;

  @override
  Future<bool> checkNlbwmonInstalled(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    BuildContext? context,
  }) async => installed;

  @override
  Future<List<String>> fetchNlbwmonPeriods(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    BuildContext? context,
  }) async => installed ? const ['2026-11-01'] : const [];

  @override
  Future<NlbwmonReport?> fetchNlbwmonData(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    String groupBy = 'mac',
    String? period,
    BuildContext? context,
  }) async => null;

  @override
  Future<List<ConntrackFlow>?> fetchConntrackFlows(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    BuildContext? context,
  }) async => const <ConntrackFlow>[];
}

class _StubAuthService implements IAuthService {
  @override
  String? get sysauth => 'mock_auth_token';
  @override
  bool get useHttps => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _EmptyClientController extends ClientController {
  _EmptyClientController(MockApiService api)
    : super(
        apiServiceRef: () => api,
        authServiceRef: () => _StubAuthService(),
        routerServiceRef: () => RouterService(),
        reviewerModeRef: () => false,
        executeRouterCommandOutput: (cmd, args) async => null,
        processDhcpLeases: (raw) => raw,
      );

  @override
  Future<List<Client>> fetchClientsForSelectedRouter() async => const [];
}

Widget _wrapWithApp(Widget child, {List<Override> overrides = const []}) {
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});

  group('PackageInstallDialog Preflight Checks (luci-app-nlbwmon)', () {
    late AppState appState;

    setUp(() {
      appState = AppState.instance;
      appState.setApiServiceForTesting(MockApiService());
    });

    tearDown(() {
      appState.clearFreeDiskSpaceForTesting();
    });

    Widget buildNlbwmonDialog() {
      return _wrapWithApp(
        const PackageInstallDialog(
          title: 'Install Bandwidth Accounting',
          packageName: 'luci-app-nlbwmon',
          estimatedSizeLabel: '~500 KB',
          minRecommendedBytes: 500 * 1024,
          permissionActionName: 'nlbwmon Installation',
          packageDescription: 'Persistent monthly usage accounting.',
        ),
        overrides: [appStateProvider.overrideWith((ref) => appState)],
      );
    }

    testWidgets(
      'Shows live free storage and enables Install Now when storage & engine are healthy',
      (tester) async {
        appState.setFreeDiskSpaceForTesting(15 * 1024 * 1024);
        appState.setDashboardDataForTesting({
          'mountPoints': [
            {
              'mount': '/overlay',
              'device': '/dev/ubi0_3',
              'fs': 'ubifs',
              'size': 20971520,
              'used': 5242880,
              'avail': 15728640,
              'options': 'rw,noatime',
            },
          ],
        });
        appState.setCapabilitiesForTesting(
          RouterCapabilities(
            routerId: 'apk-router',
            probedAt: DateTime.now(),
            packageEngine: PackageManagerEngine.apk,
          ),
        );

        await tester.pumpWidget(buildNlbwmonDialog());
        await tester.pumpAndSettle();

        expect(find.text('Install Bandwidth Accounting'), findsOneWidget);
        expect(find.text('Package Engine: APK'), findsOneWidget);
        expect(find.text('Free space in /overlay: 15.0 MB'), findsOneWidget);
        expect(find.text('luci-app-nlbwmon'), findsOneWidget);

        final installBtn = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Install Now'),
        );
        expect(installBtn.onPressed, isNotNull);
      },
    );

    testWidgets(
      'Blocks Install Now and displays error when overlay is read-only or 0 KB free',
      (tester) async {
        appState.setFreeDiskSpaceForTesting(0);
        appState.setDashboardDataForTesting({
          'mountPoints': [
            {
              'mount': '/overlay',
              'device': '/dev/mtdblock6',
              'fs': 'jffs2',
              'size': 10485760,
              'used': 10485760,
              'avail': 0,
              'options': 'ro,relatime',
            },
          ],
        });
        appState.setCapabilitiesForTesting(
          RouterCapabilities.conservative('ro-router'),
        );

        await tester.pumpWidget(buildNlbwmonDialog());
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Storage filesystem is read-only or full'),
          findsOneWidget,
        );
        final installBtn = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Install Now'),
        );
        expect(installBtn.onPressed, isNull);
      },
    );

    testWidgets(
      'Shows low-storage advisory warning below 500 KB while keeping Install Now enabled',
      (tester) async {
        appState.setFreeDiskSpaceForTesting(250 * 1024);
        appState.setDashboardDataForTesting({
          'mountPoints': [
            {
              'mount': '/overlay',
              'device': '/dev/mtdblock6',
              'fs': 'jffs2',
              'size': 10485760,
              'used': 10229760,
              'avail': 256000,
              'options': 'rw,noatime',
            },
          ],
        });
        appState.setCapabilitiesForTesting(
          RouterCapabilities.conservative('low-space-router'),
        );

        await tester.pumpWidget(buildNlbwmonDialog());
        await tester.pumpAndSettle();

        expect(find.textContaining('Storage is limited'), findsOneWidget);
        expect(
          find.textContaining('requires ~500 KB of flash space'),
          findsOneWidget,
        );
        final installBtn = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Install Now'),
        );
        expect(installBtn.onPressed, isNotNull);
      },
    );

    testWidgets(
      'Displays Unavailable rather than stale cached disk space when live check returns null',
      (tester) async {
        appState.setFreeDiskSpaceForTesting(null);
        appState.setDashboardDataForTesting({
          'mountPoints': [
            {
              'mount': '/overlay',
              'device': '/dev/mtdblock6',
              'fs': 'jffs2',
              'size': 20971520,
              'used': 5242880,
              'avail': 15728640,
              'options': 'rw,noatime',
            },
          ],
        });
        appState.setCapabilitiesForTesting(
          RouterCapabilities.conservative('null-space-router'),
        );

        await tester.pumpWidget(buildNlbwmonDialog());
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Free space in /overlay: Unavailable'),
          findsOneWidget,
        );
        expect(find.textContaining('15.0 MB'), findsNothing);
      },
    );

    testWidgets('Shows Fix Permissions button when RPC packages are missing', (
      tester,
    ) async {
      appState.setFreeDiskSpaceForTesting(15 * 1024 * 1024);
      appState.setDashboardDataForTesting({
        'mountPoints': [
          {
            'mount': '/overlay',
            'device': '/dev/mtdblock6',
            'fs': 'jffs2',
            'size': 20971520,
            'used': 5242880,
            'avail': 15728640,
            'options': 'rw,noatime',
          },
        ],
      });
      appState.setCapabilitiesForTesting(
        RouterCapabilities(
          routerId: 'restricted-router',
          probedAt: DateTime.now(),
          ubusObjects: const {'system'},
        ),
      );

      await tester.pumpWidget(buildNlbwmonDialog());
      await tester.pumpAndSettle();

      expect(
        find.textContaining('router RPC permissions are missing'),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(FilledButton, 'Fix Permissions'),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, 'Install Now'), findsNothing);
    });

    testWidgets(
      'Blocks Install Now when no package manager engine is available on router',
      (tester) async {
        appState.setFreeDiskSpaceForTesting(15 * 1024 * 1024);
        appState.setCapabilitiesForTesting(
          RouterCapabilities(
            routerId: 'no-pkg-router',
            probedAt: DateTime.now(),
            packageEngine: PackageManagerEngine.none,
          ),
        );

        await tester.pumpWidget(buildNlbwmonDialog());
        await tester.pumpAndSettle();

        expect(
          find.textContaining('OPKG or APK package manager'),
          findsOneWidget,
        );
        final installBtn = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Install Now'),
        );
        expect(installBtn.onPressed, isNull);
      },
    );

    testWidgets(
      'Error diagnosis dialog highlights OOM and Read-Only storage failures',
      (tester) async {
        await tester.pumpWidget(
          _wrapWithApp(
            Builder(
              builder: (context) => Column(
                children: [
                  ElevatedButton(
                    onPressed: () => PackageInstallDialog.showErrorOutputDialog(
                      context,
                      packageName: 'luci-app-nlbwmon',
                      result: RpcResult.failed('Killed', code: 137),
                    ),
                    child: const Text('OOM'),
                  ),
                  ElevatedButton(
                    onPressed: () => PackageInstallDialog.showErrorOutputDialog(
                      context,
                      packageName: 'luci-app-nlbwmon',
                      result: RpcResult.failed(
                        'Read-only file system',
                        code: 1,
                      ),
                    ),
                    child: const Text('RO'),
                  ),
                ],
              ),
            ),
          ),
        );

        await tester.tap(find.text('OOM'));
        await tester.pumpAndSettle();
        expect(find.text('Memory Exhaustion (OOM)'), findsOneWidget);
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('RO'));
        await tester.pumpAndSettle();
        expect(find.text('Filesystem is Read-Only'), findsOneWidget);
      },
    );
  });

  group('BandwidthMonitor Direct nlbwmon Install Flow Tests', () {
    testWidgets(
      'Usage Stats banner renders direct Install button (not Open Package Manager) and opens preflight dialog',
      (tester) async {
        final api = _NoNlbwmonMockApiService();
        final appState = AppState.instance;
        final prevClientController = appState.clientControllerForTesting;
        appState.clientControllerForTesting = _EmptyClientController(api);
        appState.setFreeDiskSpaceForTesting(12 * 1024 * 1024);
        appState.setCapabilitiesForTesting(
          RouterCapabilities.conservative('bw-router'),
        );
        addTearDown(() {
          appState.clearFreeDiskSpaceForTesting();
          appState.clientControllerForTesting = prevClientController;
        });

        await tester.pumpWidget(
          ProviderScope(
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
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: BandwidthMonitorScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Usage Stats'));
        await tester.pumpAndSettle();

        expect(find.text('Open Package Manager'), findsNothing);
        expect(find.text('Install'), findsOneWidget);

        await tester.ensureVisible(find.text('Install'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(TextButton, 'Install'));
        await tester.pumpAndSettle();

        expect(find.byType(PackageInstallDialog), findsOneWidget);
        expect(find.text('luci-app-nlbwmon'), findsOneWidget);
        expect(find.text('Free space in /overlay: 12.0 MB'), findsOneWidget);
      },
    );

    test(
      'installNlbwmonPackage refreshes feed index once on missing package index and restores polling',
      () async {
        final api = _NoNlbwmonMockApiService();
        final appState = AppState.instance;
        final prevClientController = appState.clientControllerForTesting;
        appState.clientControllerForTesting = _EmptyClientController(api);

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
        final sub = container.listen(bandwidthMonitorProvider, (_, _) {});
        addTearDown(() {
          sub.close();
          container.dispose();
          appState.clientControllerForTesting = prevClientController;
        });

        final controller = container.read(bandwidthMonitorProvider.notifier);
        controller.startStreaming();
        expect(container.read(bandwidthMonitorProvider).isStreaming, isTrue);

        var installAttempts = 0;
        var updateAttempts = 0;
        var updateCbCalled = false;
        var retryCbCalled = false;

        final result = await controller.installNlbwmonPackage(
          onUpdatingPackageLists: () => updateCbCalled = true,
          onInstallingPackage: () => retryCbCalled = true,
          packageInstallerOverride: (pkg) async {
            expect(pkg, 'luci-app-nlbwmon');
            installAttempts++;
            if (installAttempts == 1) {
              return RpcResult.failed(
                "Unknown package 'luci-app-nlbwmon'.",
                code: 255,
              );
            }
            api.installed = true;
            return RpcResult.success('Installed luci-app-nlbwmon');
          },
          packageListUpdaterOverride: () async {
            updateAttempts++;
            return RpcResult.success('Updated lists');
          },
        );

        expect(result.isSuccess, isTrue);
        expect(installAttempts, 2);
        expect(updateAttempts, 1);
        expect(updateCbCalled, isTrue);
        expect(retryCbCalled, isTrue);
        expect(
          container.read(bandwidthMonitorProvider).isNlbwmonInstalled,
          isTrue,
        );
        expect(container.read(bandwidthMonitorProvider).isStreaming, isTrue);
      },
    );

    test(
      'installNlbwmonPackage does not retry feed update on storage or OOM failures',
      () async {
        final api = _NoNlbwmonMockApiService();
        final appState = AppState.instance;
        final prevClientController = appState.clientControllerForTesting;
        appState.clientControllerForTesting = _EmptyClientController(api);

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
        final sub = container.listen(bandwidthMonitorProvider, (_, _) {});
        addTearDown(() {
          sub.close();
          container.dispose();
          appState.clientControllerForTesting = prevClientController;
        });

        final controller = container.read(bandwidthMonitorProvider.notifier);
        var updateCalls = 0;

        final res = await controller.installNlbwmonPackage(
          packageInstallerOverride: (pkg) async =>
              RpcResult.failed('No space left on device', code: 28),
          packageListUpdaterOverride: () async {
            updateCalls++;
            return RpcResult.success('Updated');
          },
        );

        expect(res.isSuccess, isFalse);
        expect(res.isInsufficientStorage, isTrue);
        expect(updateCalls, 0);
      },
    );
  });
}
