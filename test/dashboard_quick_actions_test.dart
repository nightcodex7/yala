// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/models/dashboard_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/modules/system_monitoring/models/router_temperature.dart';
import 'package:yet_another_luci_app/modules/wireless_management/screens/wireless_management_screen.dart';
import 'package:yet_another_luci_app/screens/clients_screen.dart';
import 'package:yet_another_luci_app/screens/dashboard_screen.dart';
import 'package:yet_another_luci_app/screens/interfaces_screen.dart';
import 'package:yet_another_luci_app/screens/login_screen.dart';
import 'package:yet_another_luci_app/screens/main_screen.dart';
import 'package:yet_another_luci_app/screens/more_screen.dart';
import 'package:yet_another_luci_app/screens/router_dashboard_settings_screen.dart';
import 'package:yet_another_luci_app/screens/settings_screen.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/mock_auth_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';

RouterCapabilities _completeCaps() {
  return RouterCapabilities(
    routerId: 'qa_test_router',
    ubusObjects: const {'uci', 'system', 'luci-rpc', 'file', 'iwinfo'},
    ubusMethods: const {
      'uci': ['get', 'set', 'commit'],
      'system': ['info', 'reboot'],
      'luci-rpc': ['getWirelessDevices'],
      'file': ['read', 'stat', 'exec'],
    },
    packageEngine: PackageManagerEngine.opkg,
    firewallBackend: FirewallBackend.fw4,
    networkModel: NetworkModel.dsa,
    releaseVersion: 'OpenWrt 23.05.3',
    boardName: 'test-board',
    probedAt: DateTime.now(),
  );
}

RouterCapabilities _incompleteRpcCaps() {
  return RouterCapabilities(
    routerId: 'qa_test_router',
    ubusObjects: const {'uci', 'system'},
    ubusMethods: const {
      'uci': ['get'],
      'system': ['info'],
    },
    packageEngine: PackageManagerEngine.opkg,
    firewallBackend: FirewallBackend.fw4,
    networkModel: NetworkModel.dsa,
    releaseVersion: 'OpenWrt 23.05.3',
    boardName: 'test-board',
    probedAt: DateTime.now(),
  );
}

Map<String, dynamic> _minimalDashboardData() {
  return <String, dynamic>{
    'sysInfo': {
      'uptime': 3600,
      'memory': {'total': 256000000, 'free': 128000000, 'buffered': 10000000},
      'load': [0.15, 0.20, 0.25],
    },
    'boardInfo': {
      'hostname': 'OpenWrt-Test',
      'model': 'Test Router',
      'release': {'version': '23.05.3'},
    },
    'temperature': RouterTemperature.unavailable(
      hasPhysicalSensors: false,
      isHandlerInstalled: false,
      reason: 'Thermal sensors unavailable.',
    ),
    'wireless': <String, dynamic>{},
    'clients': <Map<String, dynamic>>[],
  };
}

Future<AppState> _prepareAppState({
  DashboardPreferences? prefs,
  RouterCapabilities? caps,
}) async {
  final appState = AppState.instance;
  appState.setApiServiceForTesting(MockApiService());
  appState.setAuthServiceForTesting(MockAuthService());
  appState.setDashboardTabActive(false);
  appState.cancelThroughputTimer();

  final router = model.Router(
    id: 'qa_test_router',
    ipAddress: '192.168.1.1',
    username: 'root',
    password: 'password',
    useHttps: false,
    name: 'QA Router',
  );
  await appState.routerService?.addRouter(router);
  await appState.routerService?.selectRouter(router.id);
  appState.setDashboardPreferencesForTesting(
    prefs ?? DashboardPreferences(showQuickActions: true),
  );
  appState.setCapabilitiesForTesting(caps ?? _completeCaps());
  appState.setDashboardDataForTesting(_minimalDashboardData());
  return appState;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    rootBundle.clear();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    await AppState.instance.initializationFuture;
  });

  tearDown(() async {
    LuciToastManager.dismissAll();
    final appState = AppState.instance;
    appState.setDashboardTabActive(false);
    appState.cancelThroughputTimer();
    await appState.logout();
  });

  group('RouterDashboardSettingsScreen Quick Actions Reordering', () {
    testWidgets(
      'excludes Logout Shortcut, supports dragging to reorder, toggling switch, and Reset Order',
      (tester) async {
        tester.view.physicalSize = const Size(540, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final appState = await _prepareAppState();

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: RouterDashboardSettingsScreen(routerId: 'qa_test_router'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final sectionTitle = find.text('Quick Action Shortcuts');
        await tester.ensureVisible(sectionTitle);
        await tester.tap(sectionTitle);
        await tester.pumpAndSettle();

        expect(find.text('Reboot Router'), findsOneWidget);
        expect(find.text('Refresh Data Button'), findsOneWidget);
        expect(find.text('Logout Shortcut'), findsNothing);
        expect(
          find.byKey(const ValueKey('quick_action_setting_logout')),
          findsNothing,
        );

        final refreshDrag = find.byKey(
          const ValueKey('quick_action_drag_refresh'),
        );
        final rebootRow = find.byKey(
          const ValueKey('quick_action_setting_reboot'),
        );
        await tester.ensureVisible(refreshDrag);
        await tester.ensureVisible(rebootRow);
        await tester.pumpAndSettle();

        final startPoint = tester.getCenter(refreshDrag);
        final targetY = tester.getTopLeft(rebootRow).dy + 8;
        final totalDy = targetY - startPoint.dy;
        final gesture = await tester.startGesture(startPoint);
        await tester.pump();
        // Cross touch slop first so ReorderableDragStartListener begins dragging.
        await gesture.moveBy(const Offset(0, -24));
        await tester.pump(const Duration(milliseconds: 50));
        const steps = 10;
        final stepDy = (totalDy + 24) / steps;
        for (var i = 0; i < steps; i++) {
          await gesture.moveBy(Offset(0, stepDy));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await gesture.up();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(
          appState.dashboardPreferences.quickActionsOrder.first,
          'refresh',
        );

        final vpnSwitch = find.byKey(const ValueKey('quick_action_toggle_vpn'));
        await tester.ensureVisible(vpnSwitch);
        await tester.tap(vpnSwitch);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(
          appState.dashboardPreferences.enabledQuickActions.contains('vpn'),
          isFalse,
        );

        final resetBtn = find.byKey(
          const ValueKey('reset_quick_actions_order_btn'),
        );
        await tester.ensureVisible(resetBtn);
        await tester.tap(resetBtn);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(
          appState.dashboardPreferences.quickActionsOrder,
          equals(DashboardPreferences.defaultQuickActionsOrder),
        );
        expect(
          appState.dashboardPreferences.enabledQuickActions,
          contains('vpn'),
        );
      },
    );
  });

  group('DashboardScreen Borderless Quick Actions Pill Strip', () {
    testWidgets(
      'renders Quick Action pills without Card or header, blended with background, in quickActionsOrder',
      (tester) async {
        tester.view.physicalSize = const Size(540, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await _prepareAppState(
          prefs: DashboardPreferences(
            showQuickActions: true,
            quickActionsOrder: const [
              'refresh',
              'vpn',
              'guest_wifi',
              'flush_dns',
              'reboot',
            ],
          ),
        );

        await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: DashboardScreen())),
        );
        await tester.pumpAndSettle();

        final qaBarFinder = find.byKey(
          const ValueKey('dashboard_quick_actions_bar'),
        );
        expect(qaBarFinder, findsOneWidget);

        // No Card wrapper around Quick Actions and no Quick Actions header text.
        expect(
          find.ancestor(of: qaBarFinder, matching: find.byType(Card)),
          findsNothing,
        );
        expect(find.text('Quick Actions'), findsNothing);
        expect(find.byKey(const ValueKey('quick_action_logout')), findsNothing);

        // Verify background-blended pill styling.
        final refreshChipFinder = find.byKey(
          const ValueKey('quick_action_refresh'),
        );
        final refreshChip = tester.widget<ActionChip>(refreshChipFinder);
        expect(refreshChip.shape, isA<StadiumBorder>());
        expect(refreshChip.elevation, 0);
        final ctx = tester.element(refreshChipFinder);
        expect(
          refreshChip.backgroundColor,
          equals(
            Theme.of(
              ctx,
            ).colorScheme.surfaceContainerHigh.withValues(alpha: 0.45),
          ),
        );

        // Verify pills follow custom quickActionsOrder.
        final refreshPos = tester.getTopLeft(refreshChipFinder);
        final vpnPos = tester.getTopLeft(
          find.byKey(const ValueKey('quick_action_vpn')),
        );
        final rebootPos = tester.getTopLeft(
          find.byKey(const ValueKey('quick_action_reboot')),
        );

        int compareReadingOrder(Offset a, Offset b) {
          final dyDiff = a.dy - b.dy;
          if (dyDiff.abs() > 8) return dyDiff < 0 ? -1 : 1;
          return a.dx.compareTo(b.dx);
        }

        expect(compareReadingOrder(refreshPos, vpnPos), lessThan(0));
        expect(compareReadingOrder(vpnPos, rebootPos), lessThan(0));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'centers Quick Action strip horizontally when buttons fit and scrolls safely when wider than viewport',
      (tester) async {
        tester.view.physicalSize = const Size(540, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await _prepareAppState(
          prefs: DashboardPreferences(
            showQuickActions: true,
            enabledQuickActions: const {'refresh', 'vpn'},
          ),
        );

        await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: DashboardScreen())),
        );
        await tester.pumpAndSettle();

        final qaBarFinder = find.byKey(
          const ValueKey('dashboard_quick_actions_bar'),
        );
        final rowFinder = find
            .descendant(of: qaBarFinder, matching: find.byType(Row))
            .first;
        final barRect = tester.getRect(qaBarFinder);
        final rowRect = tester.getRect(rowFinder);

        expect((rowRect.center.dx - barRect.center.dx).abs(), lessThan(2.0));
        expect(rowRect.left, greaterThan(barRect.left + 20.0));

        // Narrow 320dp viewport with all 5 quick actions + 1.35x text scale
        // must remain overflow-free and horizontally scrollable.
        tester.view.physicalSize = const Size(320, 900);
        await _prepareAppState(
          prefs: DashboardPreferences(
            showQuickActions: true,
            enabledQuickActions: const {
              'reboot',
              'flush_dns',
              'guest_wifi',
              'vpn',
              'refresh',
            },
          ),
        );
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              home: MediaQuery(
                data: MediaQueryData(
                  size: Size(320, 900),
                  textScaler: TextScaler.linear(1.35),
                ),
                child: DashboardScreen(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(qaBarFinder, findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group('Header Logout Action across Tabs', () {
    testWidgets(
      'shows logout icon in AppBar on Dashboard, Interfaces, Clients, and Wireless tabs only',
      (tester) async {
        tester.view.physicalSize = const Size(540, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await _prepareAppState();

        // MainScreen hosts all 5 tabs: Interfaces, Clients, Dashboard, Wireless, More.
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: MainScreen(initialTab: 0)),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byType(DashboardScreen),
            matching: find.byKey(const ValueKey('appbar_logout_btn')),
          ),
          findsOneWidget,
        );

        // Switch through Interfaces, Clients, Wireless, and More tabs.
        await tester.tap(find.text('Interfaces'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(InterfacesScreen),
            matching: find.byKey(const ValueKey('appbar_logout_btn')),
          ),
          findsOneWidget,
        );

        await tester.tap(find.text('Clients'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(ClientsScreen),
            matching: find.byKey(const ValueKey('appbar_logout_btn')),
          ),
          findsOneWidget,
        );

        await tester.tap(find.text('Wireless'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(WirelessManagementScreen),
            matching: find.byKey(const ValueKey('appbar_logout_btn')),
          ),
          findsOneWidget,
        );

        await tester.tap(find.text('More'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(MoreScreen),
            matching: find.byKey(const ValueKey('appbar_logout_btn')),
          ),
          findsNothing,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'hides AppBar logout icon on SettingsScreen and pushed WirelessManagementScreen',
      (tester) async {
        tester.view.physicalSize = const Size(540, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await _prepareAppState();

        await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: SettingsScreen())),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('appbar_logout_btn')), findsNothing);

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(home: WirelessManagementScreen(showBack: true)),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('appbar_logout_btn')), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'tapping AppBar logout icon on DashboardScreen stays enabled with missing RPC and navigates to LoginScreen on confirm',
      (tester) async {
        tester.view.physicalSize = const Size(540, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final appState = await _prepareAppState(
          prefs: DashboardPreferences(showQuickActions: true),
          caps: _incompleteRpcCaps(),
        );

        await tester.pumpWidget(
          const ProviderScope(child: MaterialApp(home: DashboardScreen())),
        );
        await tester.pumpAndSettle();

        final logoutBtnFinder = find.byKey(const ValueKey('appbar_logout_btn'));
        expect(logoutBtnFinder, findsOneWidget);

        // Verify right-corner placement inside AppBar.
        final appBarBox = tester.getRect(find.byType(AppBar));
        final logoutCenter = tester.getCenter(logoutBtnFinder);
        expect(logoutCenter.dx, greaterThan(appBarBox.center.dx));

        await tester.tap(logoutBtnFinder);
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text('Logout?'), findsOneWidget);

        final confirmBtn = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Logout'),
        );
        await tester.tap(confirmBtn);
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
          if (find.byType(LoginScreen).evaluate().isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();

        expect(find.byType(LoginScreen), findsOneWidget);
        final loginWidget = tester.widget<LoginScreen>(
          find.byType(LoginScreen),
        );
        expect(loginWidget.autoPromptBiometrics, isFalse);
        expect(appState.hasActiveSession, isFalse);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
