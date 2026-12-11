// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/json_export/json_export_screen.dart';
import 'package:yet_another_luci_app/modules/services_system/models/ddns_info.dart';
import 'package:yet_another_luci_app/modules/services_system/screens/services_system_screen.dart';
import 'package:yet_another_luci_app/modules/wireless_management/models/wireless_info.dart';
import 'package:yet_another_luci_app/modules/wireless_management/widgets/edit_ssid_dialog.dart';
import 'package:yet_another_luci_app/modules/wireless_management/widgets/wifi_qr_dialog.dart';
import 'package:yet_another_luci_app/screens/dashboard_screen.dart';
import 'package:yet_another_luci_app/screens/dashboard_settings_list_screen.dart';
import 'package:yet_another_luci_app/screens/login_screen.dart';
import 'package:yet_another_luci_app/screens/main_screen.dart';
import 'package:yet_another_luci_app/screens/manage_routers_screen.dart';
import 'package:yet_another_luci_app/screens/router_dashboard_settings_screen.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/mock_biometric_auth_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';

class _TestAuthService implements IAuthService {
  bool authenticated = false;
  String? currentToken;
  int loginCount = 0;

  @override
  String? get sysauth => currentToken;

  @override
  bool get isAuthenticated => authenticated;

  @override
  bool get useHttps => false;

  @override
  Future<void> login(
    String ip,
    String username,
    String password,
    bool useHttps, {
    dynamic context,
  }) async {
    loginCount++;
    authenticated = true;
    currentToken = 'test_token_$ip';
  }

  @override
  Future<void> logout() async {
    authenticated = false;
    currentToken = null;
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
    authenticated = true;
    currentToken = 'auto_token';
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState appState;
  late MockBiometricAuthService mockBio;
  late _TestAuthService mockAuth;

  final routerA = model.Router(
    id: RouterService.generateId('192.168.1.1', 'root', false),
    ipAddress: '192.168.1.1',
    username: 'root',
    password: 'SecretPasswordA!',
    useHttps: false,
    name: 'Router A',
  );

  final routerB = model.Router(
    id: RouterService.generateId('192.168.2.1', 'root', false),
    ipAddress: '192.168.2.1',
    username: 'root',
    password: 'SecretPasswordB!',
    useHttps: false,
    name: 'Router B',
  );

  Future<void> simulateBackground(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
  }

  Future<void> simulateForeground(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
  }

  Widget wrapWithApp(Widget child) {
    return ProviderScope(
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: child,
      ),
    );
  }

  setUpAll(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    appState = AppState.instance;
    await appState.initializationFuture;
  });

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    rootBundle.clear();
    PackageInfo.setMockInitialValues(
      appName: 'Yet Another LuCI App',
      packageName: 'com.nightcode.yala',
      version: '2.2.5',
      buildNumber: '220',
      buildSignature: '',
    );
    LuciToastManager.dismissAll();
    await appState.logout();
    mockBio = MockBiometricAuthService();
    mockAuth = _TestAuthService();
    appState.setBiometricAuthServiceForTesting(mockBio);
    appState.setAuthServiceForTesting(mockAuth);
    appState.setApiServiceForTesting(MockApiService());
    appState.setBiometricPreferencesForTesting(const BiometricPreferences());
    appState.resetBiometricLoginAttemptsForTesting();
    await appState.routerService?.clearAllRouters();
    await appState.loadRouters(notify: false);
  });

  tearDown(() async {
    LuciToastManager.dismissAll();
    appState.resetBiometricLoginAttemptsForTesting();
    appState.setBiometricPreferencesHydratedForTesting(true);
  });

  group('LoginScreen Hydration & Lifecycle Gates', () {
    testWidgets(
      'cannot construct an unlocked LoginScreen before BiometricPreferences hydrate',
      (WidgetTester tester) async {
        await appState.routerService?.addRouter(routerA);
        await appState.routerService?.selectRouter(routerA.id);
        await appState.loadRouters(notify: false);

        appState.setBiometricPreferencesHydratedForTesting(false);

        await tester.pumpWidget(
          wrapWithApp(
            const LoginScreen(
              initialIp: '192.168.1.1',
              initialUsername: 'root',
              initialPassword: 'SecretPasswordA!',
            ),
          ),
        );

        // On Frame 1 before hydration completes, password field must remain empty.
        final passField = tester.widget<TextFormField>(
          find.byKey(const ValueKey('login_pass_field')),
        );
        expect(passField.controller?.text, isEmpty);
      },
    );

    testWidgets(
      'autoPromptOnLaunch triggers once on cold launch, skips on logout, and clears controller on background/dispose',
      (WidgetTester tester) async {
        await appState.routerService?.addRouter(routerA);
        await appState.routerService?.selectRouter(routerA.id);
        await appState.loadRouters(notify: false);

        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(
            requireForProfileLogin: true,
            autoPromptOnLaunch: true,
            requireForRouterPasswords: true,
          ),
        );

        // User cancels first auto-prompt -> should not loop infinitely
        mockBio.setNextOutcome(
          const BiometricAuthOutcome.failure(
            BiometricFailureReason.userCanceled,
          ),
        );

        await tester.pumpWidget(
          wrapWithApp(
            const LoginScreen(
              initialIp: '192.168.1.1',
              initialUsername: 'root',
              autoPromptBiometrics: true,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(mockBio.authenticateCalls, equals(1));

        final passField = tester.widget<TextFormField>(
          find.byKey(const ValueKey('login_pass_field')),
        );
        expect(passField.controller?.text, isEmpty);

        // Logout path (autoPromptBiometrics: false) should not auto-prompt
        mockBio.authenticateCalls = 0;
        await tester.pumpWidget(
          wrapWithApp(
            const LoginScreen(
              initialIp: '192.168.1.1',
              initialUsername: 'root',
              autoPromptBiometrics: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(mockBio.authenticateCalls, equals(0));

        // Reveal saved router password via eye icon -> verify -> background clears it
        expect(
          tester
              .widget<IconButton>(
                find.byKey(const ValueKey('login_pass_visibility_btn')),
              )
              .icon,
          isA<Icon>().having(
            (i) => i.icon,
            'icon',
            Icons.visibility_off_outlined,
          ),
        );
        mockBio.setNextOutcome(const BiometricAuthOutcome.success());
        await tester.tap(
          find.byKey(const ValueKey('login_pass_visibility_btn')),
        );
        await tester.pumpAndSettle();

        final revealedCtrl = tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('login_pass_field')),
            )
            .controller!;
        expect(revealedCtrl.text, equals(routerA.password));
        expect(
          tester
              .widget<IconButton>(
                find.byKey(const ValueKey('login_pass_visibility_btn')),
              )
              .icon,
          isA<Icon>().having((i) => i.icon, 'icon', Icons.visibility_outlined),
        );

        // Backgrounding wipes revealed controller
        await simulateBackground(tester);
        expect(revealedCtrl.text, isEmpty);

        // Foreground, re-reveal and then dispose screen -> controller wiped before disposal
        await simulateForeground(tester);
        await tester.tap(
          find.byKey(const ValueKey('login_pass_visibility_btn')),
        );
        await tester.pumpAndSettle();
        expect(revealedCtrl.text, equals(routerA.password));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(revealedCtrl.text, isEmpty);
      },
    );

    testWidgets(
      'LoginScreen overlays fingerprint icon on login button and centers manual password button below it',
      (WidgetTester tester) async {
        await appState.routerService?.addRouter(routerA);
        await appState.routerService?.selectRouter(routerA.id);
        await appState.loadRouters(notify: false);

        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(
            requireForProfileLogin: true,
            autoPromptOnLaunch: false,
          ),
        );

        await tester.pumpWidget(
          wrapWithApp(
            const LoginScreen(
              initialIp: '192.168.1.1',
              initialUsername: 'root',
              autoPromptBiometrics: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final connectBtnFinder = find.byKey(
          const ValueKey('login_connect_btn'),
        );
        final overlayFinder = find.byKey(
          const ValueKey('login_biometric_overlay'),
        );
        final manualBtnFinder = find.byKey(
          const ValueKey('login_manual_password_btn'),
        );

        expect(connectBtnFinder, findsOneWidget);
        expect(overlayFinder, findsOneWidget);
        expect(
          find.descendant(
            of: overlayFinder,
            matching: find.byIcon(Icons.fingerprint_rounded),
          ),
          findsOneWidget,
        );
        expect(manualBtnFinder, findsOneWidget);

        final connectRect = tester.getRect(connectBtnFinder);
        final overlayRect = tester.getRect(overlayFinder);
        final manualRect = tester.getRect(manualBtnFinder);

        // Fingerprint overlay sits cleanly within the login button bounds.
        expect(overlayRect.left, greaterThanOrEqualTo(connectRect.left - 0.1));
        expect(overlayRect.right, lessThanOrEqualTo(connectRect.right + 0.1));
        expect(overlayRect.top, greaterThanOrEqualTo(connectRect.top - 0.1));
        expect(overlayRect.bottom, lessThanOrEqualTo(connectRect.bottom + 0.1));

        // "Enter Password Manually" is below the login button and horizontally centered.
        expect(manualRect.top, greaterThanOrEqualTo(connectRect.bottom));
        expect(
          (manualRect.center.dx - connectRect.center.dx).abs(),
          lessThan(2.0),
        );

        // Tapping manual password entry hides overlay & manual-switch button.
        await tester.ensureVisible(manualBtnFinder);
        await tester.pumpAndSettle();
        await tester.tap(manualBtnFinder);
        await tester.pumpAndSettle();

        expect(overlayFinder, findsNothing);
        expect(manualBtnFinder, findsNothing);
      },
    );
  });

  group('ManageRoutersScreen Switch & Export Gating', () {
    testWidgets(
      'simultaneous requireForProfileSwitch and requireForProfileLogin triggers only one prompt and preserves scope isolation',
      (WidgetTester tester) async {
        await appState.routerService?.addRouter(routerA);
        await appState.routerService?.addRouter(routerB);
        await appState.routerService?.selectRouter(routerA.id);
        await appState.loadRouters(notify: false);

        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(
            requireForProfileLogin: true,
            requireForProfileSwitch: true,
          ),
        );

        await tester.pumpWidget(
          wrapWithApp(const ManageRoutersScreen(isFromLogin: true)),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.textContaining('Router B'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 5));

        expect(mockBio.authenticateCalls, equals(1));
        expect(mockAuth.loginCount, greaterThanOrEqualTo(1));
        // Issued scoped grant for routerB only: cannot match routerA
        expect(
          mockBio.consumeScopedGrant(
            routerId: routerA.id,
            operation: BiometricScopedOperation.profileLogin,
          ),
          isFalse,
        );
        // Cleanup any lingering grant
        mockBio.clearScopedGrants();
      },
    );

    testWidgets(
      'JSON export is gated ONLY by requireForRouterPasswords and NOT by requireForProfileLogin',
      (WidgetTester tester) async {
        await appState.routerService?.addRouter(routerA);
        await appState.routerService?.selectRouter(routerA.id);
        await appState.loadRouters(notify: false);

        // Only requireForProfileLogin enabled: JSON export must NOT prompt
        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(
            requireForProfileLogin: true,
            requireForRouterPasswords: false,
          ),
        );

        await tester.pumpWidget(wrapWithApp(const ManageRoutersScreen()));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Export Profiles as JSON'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 5));
        expect(mockBio.authenticateCalls, equals(0));

        // Now enable requireForRouterPasswords & cancel prompt -> export must prompt and stop
        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(
            requireForProfileLogin: false,
            requireForRouterPasswords: true,
          ),
        );
        mockBio.setNextOutcome(
          const BiometricAuthOutcome.failure(
            BiometricFailureReason.userCanceled,
          ),
        );

        await tester.tap(find.byTooltip('Export Profiles as JSON'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 5));
        expect(mockBio.authenticateCalls, equals(1));
      },
    );

    testWidgets(
      'Edit Router dialog keeps saved password locked until verified and clears controller on background/close',
      (WidgetTester tester) async {
        await appState.routerService?.addRouter(routerA);
        await appState.routerService?.selectRouter(routerA.id);
        await appState.loadRouters(notify: false);

        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(requireForRouterPasswords: true),
        );

        await tester.pumpWidget(wrapWithApp(const ManageRoutersScreen()));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Edit').first);
        await tester.pumpAndSettle();

        final editPassCtrl = tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('edit_router_pass_field')),
            )
            .controller!;
        expect(editPassCtrl.text, isEmpty);

        // Saving without revealing retains existing password
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 4));
        expect(
          appState.routers.firstWhere((r) => r.id == routerA.id).password,
          equals(routerA.password),
        );

        // Re-open, reveal password, and confirm backgrounding wipes controller
        await tester.tap(find.byTooltip('Edit').first);
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<IconButton>(
                find.byKey(const ValueKey('edit_router_pass_visibility_btn')),
              )
              .icon,
          isA<Icon>().having(
            (i) => i.icon,
            'icon',
            Icons.visibility_off_outlined,
          ),
        );
        await tester.tap(
          find.byKey(const ValueKey('edit_router_pass_visibility_btn')),
        );
        await tester.pumpAndSettle();

        final revealedCtrl = tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('edit_router_pass_field')),
            )
            .controller!;
        expect(revealedCtrl.text, equals(routerA.password));
        expect(
          tester
              .widget<IconButton>(
                find.byKey(const ValueKey('edit_router_pass_visibility_btn')),
              )
              .icon,
          isA<Icon>().having((i) => i.icon, 'icon', Icons.visibility_outlined),
        );

        await simulateBackground(tester);
        expect(revealedCtrl.text, isEmpty);
        expect(
          tester
              .widget<IconButton>(
                find.byKey(const ValueKey('edit_router_pass_visibility_btn')),
              )
              .icon,
          isA<Icon>().having(
            (i) => i.icon,
            'icon',
            Icons.visibility_off_outlined,
          ),
        );

        await simulateForeground(tester);
      },
    );
  });

  group('WifiQrDialog, EditSsidDialog & DdnsEditDialog Security Gates', () {
    testWidgets(
      'WifiQrDialog removes QrImageView on background relock and shows honest clipboard exposure notice without auto-clearing clipboard',
      (WidgetTester tester) async {
        final clipboardWrites = <String?>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>?;
                clipboardWrites.add(args?['text']?.toString());
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(requireForWifiPasswords: true),
        );

        const wifiIface = WirelessInterface(
          ifName: 'wlan0',
          sectionName: 'default_radio0',
          ssid: 'Secure_LAN',
          mode: 'ap',
          encryption: 'psk2',
          securityMode: WifiSecurityMode.wpa2Psk,
          pmfState: PmfState.disabled,
          channel: '6',
          isEnabled: true,
          stations: [],
          key: 'WifiPass1234',
        );

        await tester.pumpWidget(
          wrapWithApp(const Scaffold(body: WifiQrDialog(interface: wifiIface))),
        );
        await tester.pumpAndSettle();

        expect(mockBio.authenticateCalls, equals(1));
        expect(find.byType(QrImageView), findsOneWidget);

        // Copy password -> shows clipboard exposure notice and does NOT auto-clear
        await tester.ensureVisible(find.text('Copy Password'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Copy Password'));
        await tester.pump();
        expect(clipboardWrites, equals(['WifiPass1234']));
        expect(
          find.textContaining('OS clipboard contents are not protected'),
          findsOneWidget,
        );

        // Advance time well past any possible clipboard clear timer
        await tester.pump(const Duration(minutes: 2));
        expect(clipboardWrites, equals(['WifiPass1234']));

        // Backgrounding removes QrImageView from widget tree
        await simulateBackground(tester);
        expect(find.byType(QrImageView), findsNothing);
        expect(
          find.byKey(const ValueKey('wifi_qr_locked_placeholder')),
          findsOneWidget,
        );

        await simulateForeground(tester);
      },
    );

    testWidgets(
      'EditSsidDialog and DdnsEditDialog preserve dirty/validation state while locked and clear controllers on backgrounding',
      (WidgetTester tester) async {
        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(
            requireForWifiPasswords: true,
            requireForServicePasswords: true,
          ),
        );

        // 1) EditSsidDialog
        const wifiIface = WirelessInterface(
          ifName: 'wlan0',
          sectionName: 'default_radio0',
          ssid: 'HomeWifi',
          mode: 'ap',
          encryption: 'psk2',
          securityMode: WifiSecurityMode.wpa2Psk,
          pmfState: PmfState.disabled,
          channel: '6',
          isEnabled: true,
          stations: [],
          key: 'WifiPass1234',
        );
        const radio = WirelessRadio(
          name: 'radio0',
          isUp: true,
          channel: '6',
          country: 'US',
          interfaces: [wifiIface],
        );

        await tester.pumpWidget(
          wrapWithApp(
            const Scaffold(
              body: EditSsidDialog(radio: radio, interface: wifiIface),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ssidPassCtrl = tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('edit_ssid_pass_field')),
            )
            .controller!;
        expect(ssidPassCtrl.text, isEmpty);

        // No spurious dirty state while passphrase is locked; Save remains disabled
        final initialSaveBtn = tester.widget<ElevatedButton>(
          find.ancestor(
            of: find.textContaining('Save'),
            matching: find.byType(ElevatedButton),
          ),
        );
        expect(initialSaveBtn.onPressed, isNull);

        // Reveal via biometrics, then background -> cleared cleanly
        expect(
          tester
              .widget<IconButton>(
                find.byKey(const ValueKey('edit_ssid_pass_visibility_btn')),
              )
              .icon,
          isA<Icon>().having((i) => i.icon, 'icon', Icons.visibility_off),
        );
        await tester.tap(
          find.byKey(const ValueKey('edit_ssid_pass_visibility_btn')),
        );
        await tester.pumpAndSettle();
        expect(ssidPassCtrl.text, equals('WifiPass1234'));
        expect(
          tester
              .widget<IconButton>(
                find.byKey(const ValueKey('edit_ssid_pass_visibility_btn')),
              )
              .icon,
          isA<Icon>().having((i) => i.icon, 'icon', Icons.visibility),
        );

        await simulateBackground(tester);
        expect(ssidPassCtrl.text, isEmpty);
        expect(
          tester
              .widget<IconButton>(
                find.byKey(const ValueKey('edit_ssid_pass_visibility_btn')),
              )
              .icon,
          isA<Icon>().having((i) => i.icon, 'icon', Icons.visibility_off),
        );

        await simulateForeground(tester);

        // 2) DdnsEditDialog
        DdnsInstance? savedDdns;
        const ddnsInstance = DdnsInstance(
          name: 'myddns',
          serviceName: 'cloudflare.com-v4',
          lookupHost: 'home.example.com',
          domain: 'example.com',
          username: 'Bearer',
          password: 'DdnsSecretToken!',
          interface: 'wan',
          ipSource: 'web',
          ipNetwork: 'wan',
          ipUrl: 'https://ipv4.icanhazip.com',
          updateUrl: '',
          updateScript: '',
          useHttps: true,
          checkInterval: 10,
          checkUnit: 'minutes',
          forceInterval: 24,
          forceUnit: 'hours',
        );

        await tester.pumpWidget(
          wrapWithApp(
            Scaffold(
              body: DdnsEditDialog(
                existingInstance: ddnsInstance,
                onSave: (inst) async {
                  savedDdns = inst;
                  return true;
                },
                onTest: (_) async =>
                    DdnsValidationResult.success(testOutput: 'OK'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ddnsPassCtrl = tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('ddns_pass_field')),
            )
            .controller!;
        expect(ddnsPassCtrl.text, isEmpty);

        // Reveal via biometrics, then background -> cleared cleanly
        final ddnsVisibilityBtn = find.byKey(
          const ValueKey('ddns_pass_visibility_btn'),
        );
        await tester.ensureVisible(ddnsVisibilityBtn);
        await tester.pumpAndSettle();
        expect(
          tester.widget<IconButton>(ddnsVisibilityBtn).icon,
          isA<Icon>().having(
            (i) => i.icon,
            'icon',
            Icons.visibility_off_outlined,
          ),
        );
        await tester.tap(ddnsVisibilityBtn);
        await tester.pumpAndSettle();
        expect(ddnsPassCtrl.text, equals('DdnsSecretToken!'));
        expect(
          tester.widget<IconButton>(ddnsVisibilityBtn).icon,
          isA<Icon>().having((i) => i.icon, 'icon', Icons.visibility_outlined),
        );

        await simulateBackground(tester);
        expect(ddnsPassCtrl.text, isEmpty);
        expect(
          tester.widget<IconButton>(ddnsVisibilityBtn).icon,
          isA<Icon>().having(
            (i) => i.icon,
            'icon',
            Icons.visibility_off_outlined,
          ),
        );

        await simulateForeground(tester);

        // While locked and unmodified, Save Instance button must be disabled (no false dirty state)
        final initialDdnsSave = tester.widget<FilledButton>(
          find.ancestor(
            of: find.text('Save Instance'),
            matching: find.byType(FilledButton),
          ),
        );
        expect(initialDdnsSave.onPressed, isNull);

        // Edit a non-password field while password stays locked -> Save enabled & retains secret
        final domainField = find.widgetWithText(TextFormField, 'example.com');
        await tester.ensureVisible(domainField);
        await tester.enterText(domainField, 'sub.example.com');
        await tester.pumpAndSettle();

        final ddnsSaveBtn = find.text('Save Instance');
        await tester.ensureVisible(ddnsSaveBtn);
        await tester.pumpAndSettle();
        await tester.tap(ddnsSaveBtn);
        await tester.pumpAndSettle();
        expect(savedDdns?.domain, equals('sub.example.com'));
        expect(savedDdns?.password, equals('DdnsSecretToken!'));
      },
    );
  });

  group(
    '14-Asterisk Masking, Toggle Back, 5-Try Lockout, Profile Switching & JSON Exports',
    () {
      testWidgets(
        'locked saved profile shows 14 asterisks with floating label and toggles symmetrically with Login using Biometrics',
        (tester) async {
          final routerA = model.Router(
            id: 'r1',
            name: 'Home',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'SecretPass!',
            useHttps: false,
          );
          await appState.routerService?.addRouter(routerA);
          await appState.routerService?.selectRouter(routerA.id);
          await appState.loadRouters(notify: false);

          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(
              requireForProfileLogin: true,
              autoPromptOnLaunch: false,
            ),
          );

          await tester.pumpWidget(
            wrapWithApp(const LoginScreen(autoPromptBiometrics: false)),
          );
          await tester.pumpAndSettle();

          final passFieldFinder = find.byKey(
            const ValueKey('login_pass_field'),
          );
          final passField = tester.widget<TextFormField>(passFieldFinder);
          expect(passField.controller!.text, isEmpty);

          final inputDecorator = tester.widget<InputDecorator>(
            find.descendant(
              of: passFieldFinder,
              matching: find.byType(InputDecorator),
            ),
          );
          expect(
            inputDecorator.decoration.floatingLabelBehavior,
            FloatingLabelBehavior.always,
          );
          expect(inputDecorator.decoration.hintText, equals('**************'));
          expect(inputDecorator.decoration.hintText!.length, equals(14));
          expect(find.text('**************'), findsOneWidget);

          expect(
            find.byKey(const ValueKey('login_biometric_overlay')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('login_manual_password_btn')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('login_use_biometrics_btn')),
            findsNothing,
          );

          // Enter manual password mode -> "Login using Biometrics" appears centered below LOG IN
          final manualBtn = find.byKey(
            const ValueKey('login_manual_password_btn'),
          );
          await tester.ensureVisible(manualBtn);
          await tester.tap(manualBtn);
          await tester.pumpAndSettle();

          expect(passField.controller!.text, isEmpty);
          expect(
            find.byKey(const ValueKey('login_biometric_overlay')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('login_manual_password_btn')),
            findsNothing,
          );
          final useBioBtn = find.byKey(
            const ValueKey('login_use_biometrics_btn'),
          );
          expect(useBioBtn, findsOneWidget);
          expect(find.text('Login using Biometrics'), findsOneWidget);
          expect(
            find.ancestor(of: useBioBtn, matching: find.byType(Center)),
            findsWidgets,
          );

          // Tap "Login using Biometrics" -> restores 14-asterisk placeholder & fingerprint overlay
          await tester.ensureVisible(useBioBtn);
          await tester.tap(useBioBtn);
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey('login_biometric_overlay')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('login_manual_password_btn')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('login_use_biometrics_btn')),
            findsNothing,
          );
          expect(find.text('**************'), findsOneWidget);
          expect(mockBio.authenticateCalls, equals(0));

          // Also check ManageRoutersScreen Edit dialog uses 14 asterisks when locked
          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(
              requireForProfileLogin: true,
              requireForRouterPasswords: true,
              autoPromptOnLaunch: false,
            ),
          );
          await tester.pumpWidget(wrapWithApp(const ManageRoutersScreen()));
          await tester.pumpAndSettle();
          await tester.tap(find.byIcon(Icons.edit_outlined).first);
          await tester.pumpAndSettle();

          final editPassDecorator = tester.widget<InputDecorator>(
            find.descendant(
              of: find.byKey(const ValueKey('edit_router_pass_field')),
              matching: find.byType(InputDecorator),
            ),
          );
          expect(
            editPassDecorator.decoration.floatingLabelBehavior,
            FloatingLabelBehavior.always,
          );
          expect(
            editPassDecorator.decoration.hintText,
            equals('**************'),
          );
          expect(editPassDecorator.decoration.hintText!.length, equals(14));
        },
      );

      testWidgets(
        'enforces 5 biometric login attempts then falls back to password login until app restart',
        (tester) async {
          final routerA = model.Router(
            id: 'r1',
            name: 'Home',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'SecretPass!',
            useHttps: false,
          );
          await appState.routerService?.addRouter(routerA);
          await appState.routerService?.selectRouter(routerA.id);
          await appState.loadRouters(notify: false);

          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(
              requireForProfileLogin: true,
              autoPromptOnLaunch: false,
            ),
          );

          // Quiet cancel + 2 failures + success resets counter cleanly before reaching 5
          mockBio.enqueueOutcomes([
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.userCanceled,
            ),
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.authenticationFailed,
            ),
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.authenticationFailed,
            ),
            const BiometricAuthOutcome.success(),
          ]);

          await tester.pumpWidget(
            wrapWithApp(const LoginScreen(autoPromptBiometrics: false)),
          );
          await tester.pumpAndSettle();

          final loginBtn = find.byKey(const ValueKey('login_connect_btn'));
          await tester.ensureVisible(loginBtn);

          // Cancel does not count against 5 attempts
          await tester.tap(loginBtn);
          await tester.pumpAndSettle();
          expect(appState.biometricLoginFailureCount, equals(0));
          expect(appState.remainingBiometricLoginAttempts, equals(5));

          // 2 failures -> 3 remaining
          await tester.tap(loginBtn);
          await tester.pumpAndSettle();
          await tester.tap(loginBtn);
          await tester.pumpAndSettle();
          expect(appState.biometricLoginFailureCount, equals(2));
          expect(appState.remainingBiometricLoginAttempts, equals(3));
          expect(appState.isBiometricLoginLockedForSession, isFalse);

          // Success before exhaustion clears counter
          await tester.tap(loginBtn);
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump(const Duration(seconds: 5));
          expect(appState.biometricLoginFailureCount, equals(0));
          expect(appState.isBiometricLoginLockedForSession, isFalse);

          // Log out inside same app session, then fail 5 times in a row
          await appState.logout();
          appState.setBiometricAuthServiceForTesting(mockBio);
          appState.setAuthServiceForTesting(mockAuth);
          appState.setApiServiceForTesting(MockApiService());
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          mockBio.enqueueOutcomes([
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.authenticationFailed,
            ),
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.authenticationFailed,
            ),
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.authenticationFailed,
            ),
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.authenticationFailed,
            ),
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.authenticationFailed,
            ),
          ]);

          await tester.pumpWidget(
            wrapWithApp(const LoginScreen(autoPromptBiometrics: false)),
          );
          await tester.pumpAndSettle();

          for (var i = 1; i <= 4; i++) {
            await tester.ensureVisible(loginBtn);
            await tester.tap(loginBtn);
            await tester.pumpAndSettle();
            expect(appState.biometricLoginFailureCount, equals(i));
            expect(appState.isBiometricLoginLockedForSession, isFalse);
            expect(
              find.byKey(const ValueKey('login_biometric_overlay')),
              findsOneWidget,
            );
          }

          // 5th failure locks biometrics for the rest of this app session
          await tester.ensureVisible(loginBtn);
          await tester.tap(loginBtn);
          await tester.pumpAndSettle();

          expect(appState.biometricLoginFailureCount, equals(5));
          expect(appState.isBiometricLoginLockedForSession, isTrue);
          expect(
            tester
                .widget<TextFormField>(
                  find.byKey(const ValueKey('login_pass_field')),
                )
                .controller!
                .text,
            isEmpty,
          );
          expect(
            find.byKey(const ValueKey('login_biometric_overlay')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('login_manual_password_btn')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('login_use_biometrics_btn')),
            findsNothing,
          );

          // Remounting LoginScreen for the same unauthenticated attempt stays locked
          final authCallsBeforeRemount = mockBio.authenticateCalls;
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await tester.pumpWidget(
            wrapWithApp(const LoginScreen(autoPromptBiometrics: true)),
          );
          await tester.pumpAndSettle();

          expect(mockBio.authenticateCalls, equals(authCallsBeforeRemount));
          expect(
            find.byKey(const ValueKey('login_biometric_overlay')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('login_use_biometrics_btn')),
            findsNothing,
          );

          // Switching router profile chips keeps biometric session lockout active
          // (no unverified reset of session lock) and enters password mode.
          final routerB = model.Router(
            id: 'r2',
            name: 'Office',
            ipAddress: '10.0.0.2',
            username: 'root',
            password: 'OfficePassword!',
            useHttps: false,
          );
          await appState.routerService?.addRouter(routerB);
          await appState.loadRouters(notify: true);
          await tester.pumpAndSettle();

          final authCallsBeforeChipTap = mockBio.authenticateCalls;
          final officeChip = find.widgetWithText(ChoiceChip, 'Office');
          await tester.ensureVisible(officeChip);
          await tester.tap(officeChip);
          await tester.pumpAndSettle();
          expect(mockBio.authenticateCalls, equals(authCallsBeforeChipTap));
          expect(appState.isBiometricLoginLockedForSession, isTrue);
          expect(
            find.byKey(const ValueKey('login_biometric_overlay')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('login_use_biometrics_btn')),
            findsNothing,
          );

          await tester.enterText(
            find.byKey(const ValueKey('login_pass_field')),
            'OfficePassword!',
          );
          await tester.ensureVisible(loginBtn);
          await tester.tap(loginBtn);
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump(const Duration(seconds: 5));
          expect(appState.isBiometricLoginLockedForSession, isFalse);
          expect(appState.biometricLoginFailureCount, equals(0));

          // Logout also resets cleanly, and app restart resets when still on LoginScreen
          for (var i = 0; i < 5; i++) {
            appState.recordBiometricLoginFailure();
          }
          expect(appState.isBiometricLoginLockedForSession, isTrue);
          await tester.pumpWidget(const SizedBox.shrink());
          await appState.logout();
          await tester.pump();
          expect(appState.isBiometricLoginLockedForSession, isFalse);

          for (var i = 0; i < 5; i++) {
            appState.recordBiometricLoginFailure();
          }
          expect(appState.isBiometricLoginLockedForSession, isTrue);

          // Simulating closing & reopening app resets the process-memory lockout
          appState.resetBiometricLoginAttemptsForTesting();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          appState.setBiometricAuthServiceForTesting(mockBio);
          appState.setAuthServiceForTesting(mockAuth);
          appState.setApiServiceForTesting(MockApiService());
          await tester.pumpWidget(
            wrapWithApp(const LoginScreen(autoPromptBiometrics: false)),
          );
          await tester.pumpAndSettle();
          expect(appState.isBiometricLoginLockedForSession, isFalse);
          expect(
            find.byKey(const ValueKey('login_biometric_overlay')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('login_manual_password_btn')),
            findsOneWidget,
          );
        },
      );

      testWidgets(
        'LoginScreen uses biometricOnly and falls back to password login without OS lock screen on temporaryLockout or biometricLockout',
        (tester) async {
          tester.view.physicalSize = const Size(540, 1200);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final router = model.Router(
            id: 'r1',
            name: 'Home',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'HomePassword!',
            useHttps: false,
          );
          await appState.routerService?.addRouter(router);
          await appState.routerService?.selectRouter(router.id);
          await appState.loadRouters(notify: false);

          // Profile login must always enforce biometricOnly: true to avoid OS
          // Lock Screen handoff and fallback cleanly to manual password entry.
          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(
              requireForProfileLogin: true,
              autoPromptOnLaunch: false,
            ),
          );

          await tester.pumpWidget(
            wrapWithApp(const LoginScreen(autoPromptBiometrics: false)),
          );
          await tester.pumpAndSettle();

          // Tapping Enter Password Manually keeps Login using Biometrics visible.
          final manualBtn = find.byKey(
            const ValueKey('login_manual_password_btn'),
          );
          await tester.ensureVisible(manualBtn);
          await tester.tap(manualBtn);
          await tester.pumpAndSettle();
          final useBioBtn = find.byKey(
            const ValueKey('login_use_biometrics_btn'),
          );
          expect(useBioBtn, findsOneWidget);

          // Returning to Biometrics mode, simulate Android 5-touch temporaryLockout.
          await tester.ensureVisible(useBioBtn);
          await tester.tap(useBioBtn);
          await tester.pumpAndSettle();

          mockBio.setNextOutcome(
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.temporaryLockout,
            ),
          );
          final loginBtn = find.byKey(const ValueKey('login_connect_btn'));
          await tester.ensureVisible(loginBtn);
          await tester.tap(loginBtn);
          await tester.pumpAndSettle();

          // Allows OS security fallback (biometricOnly: false), must NOT open
          // any OS recovery dialog, must enter password mode on lockout, and
          // MUST hide "Login using Biometrics".
          expect(mockBio.lastBiometricOnly, isFalse);
          expect(find.byType(AlertDialog), findsNothing);
          expect(appState.isBiometricLoginLockedForSession, isTrue);
          expect(
            appState.biometricLoginFailureCount,
            equals(AppState.maxBiometricLoginAttempts),
          );
          expect(
            find.byKey(const ValueKey('login_biometric_overlay')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('login_use_biometrics_btn')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('login_manual_password_btn')),
            findsNothing,
          );
          expect(
            tester
                .widget<TextFormField>(
                  find.byKey(const ValueKey('login_pass_field')),
                )
                .controller!
                .text,
            isEmpty,
          );

          // Same behavior when OS reports permanent biometricLockout during login.
          appState.resetBiometricLoginAttemptsForTesting();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          mockBio.setNextOutcome(
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.biometricLockout,
            ),
          );
          await tester.pumpWidget(
            wrapWithApp(const LoginScreen(autoPromptBiometrics: false)),
          );
          await tester.pumpAndSettle();
          await tester.ensureVisible(loginBtn);
          await tester.tap(loginBtn);
          await tester.pumpAndSettle();

          expect(mockBio.lastBiometricOnly, isFalse);
          expect(find.byType(AlertDialog), findsNothing);
          expect(appState.isBiometricLoginLockedForSession, isTrue);
          expect(
            find.byKey(const ValueKey('login_use_biometrics_btn')),
            findsNothing,
          );
        },
      );

      testWidgets(
        'Android pre-lockout touch budget and OS lockout availability never trigger DEVICE_CREDENTIAL or recovery dialogs',
        (tester) async {
          tester.view.physicalSize = const Size(540, 1200);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final router = model.Router(
            id: 'r1',
            name: 'Home',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'HomePassword!',
            useHttps: false,
          );
          await appState.routerService?.addRouter(router);
          await appState.routerService?.selectRouter(router.id);
          await appState.loadRouters(notify: false);

          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(
              requireForProfileLogin: true,
              autoPromptOnLaunch: false,
            ),
          );

          await tester.pumpWidget(
            wrapWithApp(const LoginScreen(autoPromptBiometrics: false)),
          );
          await tester.pumpAndSettle();

          // 1. User fails 2 wrong touches then cancels -> count becomes 2 and
          // next prompt reduces maxFailedTouches from 4 -> 2 so total hardware
          // touches never hit Android's 5-touch OS lockout.
          mockBio.setNextOutcome(
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.userCanceled,
              failedAttemptsCount: 2,
            ),
          );
          final loginBtn = find.byKey(const ValueKey('login_connect_btn'));
          await tester.ensureVisible(loginBtn);
          await tester.tap(loginBtn);
          await tester.pumpAndSettle();

          expect(mockBio.lastMaxFailedTouches, equals(4));
          expect(appState.biometricLoginFailureCount, equals(2));
          expect(appState.isBiometricLoginLockedForSession, isFalse);

          // 2. Next tap fails 2 more touches and cancels -> reaches pre-lockout
          // cap (4) -> immediately locks session & falls back to password login.
          mockBio.setNextOutcome(
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.userCanceled,
              failedAttemptsCount: 2,
            ),
          );
          await tester.ensureVisible(loginBtn);
          await tester.tap(loginBtn);
          await tester.pumpAndSettle();

          expect(mockBio.lastMaxFailedTouches, equals(2));
          expect(mockBio.lastBiometricOnly, isFalse);
          expect(appState.isBiometricLoginLockedForSession, isTrue);
          expect(find.byType(AlertDialog), findsNothing);
          expect(
            find.byKey(const ValueKey('login_use_biometrics_btn')),
            findsNothing,
          );

          // 3. When biometrics are temporarily unavailable/disabled while OS
          // device credential remains enabled, authentication falls back cleanly
          // to OS credential (biometricOnly: false).
          appState.resetBiometricLoginAttemptsForTesting();
          mockBio.setAvailability(
            const BiometricAvailability(
              canCheckBiometrics: true,
              isDeviceSupported: true,
              availableBiometrics: [],
              unavailableReason: BiometricFailureReason
                  .biometricHardwareTemporarilyUnavailable,
            ),
          );
          mockBio.setNextOutcome(const BiometricAuthOutcome.success());
          final authCallsBeforeFallback = mockBio.authenticateCalls;

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await tester.pumpWidget(
            wrapWithApp(const LoginScreen(autoPromptBiometrics: false)),
          );
          await tester.pumpAndSettle();
          await tester.ensureVisible(loginBtn);
          await tester.tap(loginBtn);
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump(const Duration(seconds: 2));

          expect(
            mockBio.authenticateCalls,
            greaterThan(authCallsBeforeFallback),
          );
          expect(mockBio.lastBiometricOnly, isFalse);
          expect(find.byType(AlertDialog), findsNothing);
          expect(appState.hasActiveSession, isTrue);

          // Logout & verify that when ALL OS security is removed (no biometrics
          // and no PIN/Pattern/Password), login skips auth and strictly enters
          // manual password mode without wiping prefs before login.
          await appState.logout();
          appState.setBiometricAuthServiceForTesting(mockBio);
          appState.setAuthServiceForTesting(mockAuth);
          appState.setApiServiceForTesting(MockApiService());
          appState.resetBiometricLoginAttemptsForTesting();
          mockBio.setAvailability(BiometricAvailability.unavailable);
          final authCallsBeforeUnavailable = mockBio.authenticateCalls;

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await tester.pumpWidget(
            wrapWithApp(const LoginScreen(autoPromptBiometrics: false)),
          );
          await tester.pumpAndSettle();

          expect(mockBio.authenticateCalls, equals(authCallsBeforeUnavailable));
          expect(find.byType(AlertDialog), findsNothing);
          expect(appState.osSecurityUnavailableForSession, isTrue);
          expect(appState.isBiometricOrDeviceLockBlockedForSession, isTrue);
          expect(appState.biometricPreferences.requireForProfileLogin, isTrue);
          expect(
            find.byKey(const ValueKey('login_use_biometrics_btn')),
            findsNothing,
          );
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(minutes: 2));
        },
      );

      testWidgets(
        'LoginScreen profile chip selection does not prompt biometrics and prompts only when connecting',
        (tester) async {
          final routerA = model.Router(
            id: 'r1',
            name: 'Home',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'HomePassword!',
            useHttps: false,
          );
          final routerB = model.Router(
            id: 'r2',
            name: 'Office',
            ipAddress: '10.0.0.2',
            username: 'admin',
            password: 'OfficePassword!',
            useHttps: false,
          );
          await appState.routerService?.addRouter(routerA);
          await appState.routerService?.addRouter(routerB);
          await appState.routerService?.selectRouter(routerA.id);
          await appState.loadRouters(notify: false);

          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(
              requireForProfileSwitch: true,
              requireForProfileLogin: true,
              autoPromptOnLaunch: false,
            ),
          );

          await tester.pumpWidget(
            wrapWithApp(const LoginScreen(autoPromptBiometrics: false)),
          );
          await tester.pumpAndSettle();

          // Tapping Office chip simply selects it (zero biometric prompt, saved
          // password stays safely masked until Connect is tapped).
          final officeChip = find.widgetWithText(ChoiceChip, 'Office');
          await tester.ensureVisible(officeChip);
          await tester.tap(officeChip);
          await tester.pumpAndSettle();

          expect(mockBio.authenticateCalls, equals(0));
          expect(appState.selectedRouter?.id, equals('r2'));
          expect(
            tester
                .widget<TextFormField>(
                  find.byKey(const ValueKey('login_ip_field')),
                )
                .controller!
                .text,
            equals('10.0.0.2'),
          );
          expect(
            tester
                .widget<TextFormField>(
                  find.byKey(const ValueKey('login_pass_field')),
                )
                .controller!
                .text,
            isNot(equals('OfficePassword!')),
          );

          // Denied biometric prompt when tapping Connect blocks login
          mockBio.setNextOutcome(
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.authenticationFailed,
            ),
          );
          final loginBtn = find.byKey(const ValueKey('login_connect_btn'));
          await tester.ensureVisible(loginBtn);
          await tester.tap(loginBtn);
          await tester.pumpAndSettle();
          expect(mockBio.authenticateCalls, equals(1));
          expect(mockBio.lastBiometricOnly, isFalse);
          expect(mockAuth.loginCount, equals(0));

          // Approved Connect verifies biometrics once and connects cleanly
          mockBio.setNextOutcome(const BiometricAuthOutcome.success());
          await tester.ensureVisible(loginBtn);
          await tester.tap(loginBtn);
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump(const Duration(seconds: 5));
          expect(mockBio.authenticateCalls, equals(2));
          expect(mockAuth.loginCount, greaterThanOrEqualTo(1));

          // Verify manual IP typing cannot auto-select another router when requireForProfileSwitch is true
          await appState.logout();
          appState.setBiometricAuthServiceForTesting(mockBio);
          appState.setAuthServiceForTesting(mockAuth);
          appState.setApiServiceForTesting(MockApiService());
          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(
              requireForProfileSwitch: true,
              requireForProfileLogin: false,
              autoPromptOnLaunch: false,
            ),
          );
          await appState.routerService?.selectRouter(routerA.id);
          await appState.loadRouters(notify: false);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await tester.pumpWidget(
            wrapWithApp(const LoginScreen(autoPromptBiometrics: false)),
          );
          await tester.pumpAndSettle();

          final ipField = find.byKey(const ValueKey('login_ip_field'));
          await tester.enterText(ipField, '10.0.0.2');
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<TextFormField>(
                  find.byKey(const ValueKey('login_pass_field')),
                )
                .controller!
                .text,
            isEmpty,
          );
        },
      );

      testWidgets(
        'DashboardScreen router switcher and DashboardSettingsListScreen gate profile switches',
        (tester) async {
          tester.view.physicalSize = const Size(540, 1200);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final routerA = model.Router(
            id: 'r1',
            name: 'Home',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'HomePassword!',
            useHttps: false,
          );
          final routerB = model.Router(
            id: 'r2',
            name: 'Office',
            ipAddress: '10.0.0.2',
            username: 'root',
            password: 'OfficePassword!',
            useHttps: false,
          );
          await appState.routerService?.addRouter(routerA);
          await appState.routerService?.addRouter(routerB);
          await appState.routerService?.selectRouter(routerA.id);
          await appState.loadRouters(notify: false);

          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(requireForProfileSwitch: true),
          );
          appState.setDashboardDataForTesting({
            'sysInfo': {
              'uptime': 3600,
              'memory': {
                'total': 256000000,
                'free': 128000000,
                'buffered': 10000000,
              },
              'load': [0.15, 0.20, 0.25],
            },
            'boardInfo': {
              'hostname': 'Home',
              'model': 'Test Router',
              'release': {'version': '23.05.2'},
            },
            'wireless': <String, dynamic>{},
            'clients': <Map<String, dynamic>>[],
          });

          // 1. DashboardSettingsListScreen gate
          await tester.pumpWidget(
            wrapWithApp(const DashboardSettingsListScreen()),
          );
          await tester.pumpAndSettle();

          mockBio.setNextOutcome(
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.userCanceled,
            ),
          );
          await tester.tap(find.text('10.0.0.2').first);
          await tester.pumpAndSettle();
          expect(mockBio.authenticateCalls, equals(1));
          expect(find.byType(RouterDashboardSettingsScreen), findsNothing);
          expect(appState.selectedRouter?.id, equals('r1'));

          mockBio.setNextOutcome(const BiometricAuthOutcome.success());
          await tester.tap(find.text('10.0.0.2').first);
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump(const Duration(milliseconds: 500));
          expect(mockBio.authenticateCalls, equals(2));
          expect(find.byType(RouterDashboardSettingsScreen), findsOneWidget);

          // 2. DashboardScreen top-bar router switcher modal gate
          await appState.routerService?.selectRouter(routerA.id);
          await appState.loadRouters(notify: false);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await tester.pumpWidget(wrapWithApp(const DashboardScreen()));
          await tester.pump(const Duration(milliseconds: 500));

          final dropdownIcon = find.byIcon(Icons.keyboard_arrow_down_rounded);
          expect(dropdownIcon, findsOneWidget);
          await tester.tap(dropdownIcon);
          await tester.pumpAndSettle();

          mockBio.setNextOutcome(
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.userCanceled,
            ),
          );
          await tester.tap(find.text('Office').last);
          await tester.pumpAndSettle();
          expect(mockBio.authenticateCalls, equals(3));
          expect(appState.selectedRouter?.id, equals('r1'));

          await tester.tap(dropdownIcon);
          await tester.pumpAndSettle();
          mockBio.setNextOutcome(const BiometricAuthOutcome.success());
          await tester.tap(find.text('Office').last);
          for (var i = 0; i < 40; i++) {
            await tester.pump(const Duration(milliseconds: 250));
            if (appState.selectedRouter?.id == 'r2' && !appState.isLoading) {
              break;
            }
          }
          expect(mockBio.authenticateCalls, equals(4));
          expect(appState.selectedRouter?.id, equals('r2'));
          await tester.pumpWidget(const SizedBox.shrink());
          LuciToastManager.dismissAll();
          await appState.logout();
          await tester.pump(const Duration(seconds: 1));
        },
      );

      testWidgets(
        'DashboardScreen header router switch completes even when OS biometrics resolve after modal bottom sheet finishes dismissing',
        (tester) async {
          final r1 = model.Router(
            id: 'r1',
            name: 'Home',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'HomePassword!',
            useHttps: false,
          );
          final r2 = model.Router(
            id: 'r2',
            name: 'Office',
            ipAddress: '10.0.0.2',
            username: 'root',
            password: 'OfficePassword!',
            useHttps: false,
          );
          await appState.routerService?.addRouter(r1);
          await appState.routerService?.addRouter(r2);
          await appState.routerService?.selectRouter(r1.id);
          await appState.loadRouters(notify: false);

          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(requireForProfileSwitch: true),
          );
          appState.setDashboardDataForTesting({
            'sysInfo': {
              'uptime': 3600,
              'memory': {'total': 256000000, 'free': 128000000},
              'load': [0.15, 0.20, 0.25],
            },
            'boardInfo': {
              'hostname': 'Home',
              'model': 'Test Router',
              'release': {'version': '23.05.2'},
            },
            'wireless': <String, dynamic>{},
            'clients': <Map<String, dynamic>>[],
          });

          await tester.pumpWidget(wrapWithApp(const DashboardScreen()));
          await tester.pump(const Duration(milliseconds: 500));

          final dropdownIcon = find.byIcon(Icons.keyboard_arrow_down_rounded);
          expect(dropdownIcon, findsOneWidget);
          await tester.tap(dropdownIcon);
          await tester.pumpAndSettle();

          // Hold biometric prompt open long enough for the popped bottom sheet
          // and its itemBuilder context to finish unmounting completely.
          final bioCompleter = mockBio.holdNextAuthentication();
          await tester.tap(find.text('Office').last);
          await tester.pumpAndSettle();

          expect(mockBio.authenticateCalls, equals(1));
          expect(appState.selectedRouter?.id, equals('r1'));

          bioCompleter.complete(const BiometricAuthOutcome.success());
          for (var i = 0; i < 40; i++) {
            await tester.pump(const Duration(milliseconds: 250));
            if (appState.selectedRouter?.id == 'r2' && !appState.isLoading) {
              break;
            }
          }

          expect(appState.selectedRouter?.id, equals('r2'));
          expect(find.text('Office'), findsWidgets);

          await tester.pumpWidget(const SizedBox.shrink());
          LuciToastManager.dismissAll();
          await appState.logout();
          await tester.pump(const Duration(seconds: 1));
        },
      );

      testWidgets(
        'ManageRouters sequential A->B->A switches always prompt and JsonExportScreen gates ONLY on requireForRouterPasswords',
        (tester) async {
          tester.view.physicalSize = const Size(540, 2400);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final routerA = model.Router(
            id: 'r1',
            name: 'Home',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'HomePassword!',
            useHttps: false,
          );
          final routerB = model.Router(
            id: 'r2',
            name: 'Office',
            ipAddress: '10.0.0.2',
            username: 'root',
            password: 'OfficePassword!',
            useHttps: false,
          );
          await appState.routerService?.addRouter(routerA);
          await appState.routerService?.addRouter(routerB);
          await appState.routerService?.selectRouter(routerA.id);
          await appState.loadRouters(notify: false);

          // Simultaneous switch + login flags in non-login ManageRoutersScreen:
          // sequential A -> B -> A switches must ALWAYS prompt every time.
          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(
              requireForProfileSwitch: true,
              requireForProfileLogin: true,
            ),
          );

          await tester.pumpWidget(wrapWithApp(const ManageRoutersScreen()));
          await tester.pumpAndSettle();

          mockBio.enqueueOutcomes([
            const BiometricAuthOutcome.success(),
            const BiometricAuthOutcome.success(),
            const BiometricAuthOutcome.success(),
          ]);

          Future<void> waitForSwitchSettle(String expectedRouterId) async {
            await tester.pump();
            for (var i = 0; i < 60; i++) {
              await tester.pump(const Duration(milliseconds: 250));
              if (find.byType(CircularProgressIndicator).evaluate().isEmpty &&
                  appState.selectedRouter?.id == expectedRouterId &&
                  !appState.isLoading &&
                  appState.dashboardData != null) {
                break;
              }
            }
            for (var i = 0; i < 5; i++) {
              await tester.pump(const Duration(milliseconds: 100));
            }
          }

          await tester.tap(find.text('Office'));
          await waitForSwitchSettle('r2');
          expect(mockBio.authenticateCalls, equals(1));
          expect(appState.selectedRouter?.id, equals('r2'));
          expect(find.byType(CircularProgressIndicator), findsNothing);

          await tester.ensureVisible(find.text('Home'));
          await tester.tap(find.text('Home'));
          await waitForSwitchSettle('r1');
          expect(mockBio.authenticateCalls, equals(2));
          expect(appState.selectedRouter?.id, equals('r1'));

          await tester.ensureVisible(find.text('Office'));
          await tester.tap(find.text('Office'));
          await waitForSwitchSettle('r2');
          expect(mockBio.authenticateCalls, equals(3));
          expect(appState.selectedRouter?.id, equals('r2'));

          await tester.pumpWidget(const SizedBox.shrink());
          await appState.logout();
          await tester.pump();
          appState.setBiometricAuthServiceForTesting(mockBio);
          appState.setAuthServiceForTesting(mockAuth);
          appState.setApiServiceForTesting(MockApiService());

          // JsonExportScreen must NOT prompt when only requireForProfileLogin is true
          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(
              requireForProfileLogin: true,
              requireForRouterPasswords: false,
            ),
          );
          await tester.pumpWidget(wrapWithApp(const JsonExportScreen()));
          await tester.pumpAndSettle();

          await tester.ensureVisible(find.text('DDNS Entries'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('DDNS Entries'));
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump(const Duration(seconds: 5));
          expect(mockBio.authenticateCalls, equals(3));

          // JsonExportScreen MUST prompt for category & Export All when requireForRouterPasswords is true
          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(
              requireForProfileLogin: false,
              requireForRouterPasswords: true,
            ),
          );

          LuciToastManager.dismissAll();
          mockBio.setNextOutcome(
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.userCanceled,
            ),
          );
          await tester.ensureVisible(find.text('DDNS Entries'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('DDNS Entries'));
          await tester.pumpAndSettle();
          expect(mockBio.authenticateCalls, equals(4));
          expect(find.text('Exporting DDNS Entries…'), findsNothing);

          mockBio.setNextOutcome(
            const BiometricAuthOutcome.failure(
              BiometricFailureReason.userCanceled,
            ),
          );
          final exportAllBtn = find.text('Export All (JSON)').last;
          await tester.ensureVisible(exportAllBtn);
          await tester.pumpAndSettle();
          await tester.tap(exportAllBtn);
          await tester.pumpAndSettle();
          expect(mockBio.authenticateCalls, equals(5));
          expect(
            find.text('Building full configuration export…'),
            findsNothing,
          );

          // Approved biometric verification proceeds past the gate to export
          mockBio.setNextOutcome(const BiometricAuthOutcome.success());
          await tester.ensureVisible(exportAllBtn);
          await tester.pumpAndSettle();
          await tester.tap(exportAllBtn);
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump(const Duration(seconds: 5));
          expect(mockBio.authenticateCalls, equals(6));

          LuciToastManager.dismissAll();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(minutes: 2));
        },
      );

      testWidgets(
        'disabling OS lock after PIN-only setup enforces manual password login then resets guardrails and shows warning popup once after login',
        (tester) async {
          tester.view.physicalSize = const Size(540, 1200);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final router = model.Router(
            id: 'r1',
            name: 'Home',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'HomePassword!',
            useHttps: false,
          );
          await appState.routerService?.addRouter(router);
          await appState.routerService?.selectRouter(router.id);
          await appState.loadRouters(notify: false);

          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(
              requireForProfileLogin: true,
              requireForRouterPasswords: true,
              requireForProfileSwitch: true,
              requireForWifiPasswords: true,
              requireForServicePasswords: true,
            ),
          );

          // User had PIN-only OS lock configured, then disables OS lock completely.
          mockBio.setAvailability(BiometricAvailability.unavailable);

          await tester.pumpWidget(
            wrapWithApp(
              const LoginScreen(
                initialIp: '192.168.1.1',
                initialUsername: 'root',
                autoPromptBiometrics: true,
              ),
            ),
          );
          await tester.pumpAndSettle();

          // LoginScreen strictly enforces manual password entry without wiping prefs yet.
          expect(mockBio.authenticateCalls, equals(0));
          expect(appState.osSecurityUnavailableForSession, isTrue);
          expect(appState.isBiometricOrDeviceLockBlockedForSession, isTrue);
          expect(appState.biometricPreferences.anyEnabled, isTrue);
          expect(
            find.byKey(const ValueKey('login_biometric_overlay')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('login_use_biometrics_btn')),
            findsNothing,
          );
          expect(find.textContaining('Device lock disabled'), findsOneWidget);

          final passField = find.byKey(const ValueKey('login_pass_field'));
          expect(
            tester.widget<TextFormField>(passField).controller!.text,
            isEmpty,
          );

          // Enter password manually and log in -> transitions to MainScreen.
          await tester.enterText(passField, 'HomePassword!');
          await tester.pump();
          final loginBtn = find.byKey(const ValueKey('login_connect_btn'));
          await tester.ensureVisible(loginBtn);
          await tester.tap(loginBtn);
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump(const Duration(seconds: 2));
          await tester.pump(const Duration(milliseconds: 300));

          expect(mockAuth.loginCount, greaterThanOrEqualTo(1));
          expect(find.byType(MainScreen), findsOneWidget);
          expect(appState.hasActiveSession, isTrue);

          // Post-login check in MainScreen resets all biometric guardrails and
          // shows the one-time warning popup.
          expect(appState.biometricPreferences.anyEnabled, isFalse);
          expect(appState.biometricPreferences.requireForProfileLogin, isFalse);
          expect(
            appState.biometricPreferences.requireForRouterPasswords,
            isFalse,
          );
          expect(
            appState.biometricPreferences.requireForProfileSwitch,
            isFalse,
          );
          expect(
            appState.biometricPreferences.requireForWifiPasswords,
            isFalse,
          );
          expect(
            appState.biometricPreferences.requireForServicePasswords,
            isFalse,
          );
          expect(find.text('Biometric Security Reset'), findsOneWidget);
          expect(find.text('Set Up Biometrics'), findsOneWidget);
          expect(find.text('Continue as Usual'), findsOneWidget);

          // Dismiss popup -> stays dismissed even across lifecycle resume.
          await tester.tap(find.text('Continue as Usual'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.text('Biometric Security Reset'), findsNothing);
          expect(appState.pendingBiometricResetPopup, isFalse);

          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.text('Biometric Security Reset'), findsNothing);

          LuciToastManager.dismissAll();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(minutes: 2));
        },
      );
    },
  );
}
