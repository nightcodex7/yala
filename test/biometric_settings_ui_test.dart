// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/screens/biometric_security_screen.dart';
import 'package:yet_another_luci_app/screens/settings_screen.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_biometric_auth_service.dart';
import 'package:yet_another_luci_app/services/screen_security_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState appState;
  late MockBiometricAuthService mockBio;

  Future<void> seedSavedRouter() async {
    final router = model.Router(
      id: '192.168.1.1:root:http',
      ipAddress: '192.168.1.1',
      username: 'root',
      password: 'SavedRouterPassword!',
      useHttps: false,
      name: 'Main Router',
    );
    await appState.routerService?.addRouter(router);
    await appState.loadRouters(notify: true);
  }

  Widget wrapWithApp(Widget home) {
    return ProviderScope(
      child: MaterialApp(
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

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    LuciToastManager.dismissAll();
    mockBio = MockBiometricAuthService();
    appState.setBiometricAuthServiceForTesting(mockBio);
    appState.setBiometricPreferencesForTesting(const BiometricPreferences());
    await appState.routerService?.clearAllRouters();
    await appState.loadRouters(notify: false);
  });

  tearDown(() async {
    ScreenSecurityService.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.nightcode.luci/app_security'),
          null,
        );
    LuciToastManager.dismissAll();
  });

  testWidgets(
    'SettingsScreen opens BiometricSecurityScreen with accurate security boundary even without active router',
    (WidgetTester tester) async {
      await tester.pumpWidget(wrapWithApp(const SettingsScreen()));
      await tester.pumpAndSettle();

      final tileFinder = find.text('Biometric & App Security');
      await tester.scrollUntilVisible(
        tileFinder,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(tileFinder);
      await tester.pumpAndSettle();
      expect(tileFinder, findsOneWidget);

      await tester.tap(tileFinder);
      await tester.pumpAndSettle();

      expect(find.byType(BiometricSecurityScreen), findsOneWidget);
      expect(find.text('Biometrics Ready'), findsOneWidget);
      expect(find.text('Device Settings'), findsNothing);
      expect(find.textContaining('App-level UI access gate'), findsNothing);
      expect(find.text('Auto-Prompt on App Launch'), findsNothing);
    },
  );

  testWidgets(
    'supports OS PIN/Passcode fallback when no biometrics are enrolled and updates next-layer auth',
    (WidgetTester tester) async {
      // Hardware/device credential present without enrolled biometrics (PIN/Pattern/Password):
      // UI shows "Device Passcode Only" and allows enabling protections using biometricOnly: false.
      mockBio.setAvailability(
        const BiometricAvailability(
          canCheckBiometrics: true,
          isDeviceSupported: true,
          availableBiometrics: [],
        ),
      );

      await tester.pumpWidget(wrapWithApp(const BiometricSecurityScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Device Passcode Only'), findsOneWidget);
      expect(find.text('Device Settings'), findsNothing);
      expect(find.text('Auto-Prompt on App Launch'), findsNothing);

      final routerLoginSwitch = find.widgetWithText(
        SwitchListTile,
        'Profile Login',
      );
      await tester.scrollUntilVisible(
        routerLoginSwitch,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(routerLoginSwitch);
      await tester.pumpAndSettle();
      await tester.tap(routerLoginSwitch);
      await tester.pumpAndSettle();

      expect(mockBio.lastBiometricOnly, isFalse);
      expect(mockBio.lastMaxFailedTouches, equals(4));
      expect(appState.biometricPreferences.requireForProfileLogin, isTrue);
      expect(appState.biometricPreferences.isStrictBiometricOnly, isFalse);
    },
  );

  testWidgets(
    'failed OS fallback authentication when biometrics are removed never bypasses lock',
    (WidgetTester tester) async {
      await seedSavedRouter();
      appState.setBiometricPreferencesForTesting(
        const BiometricPreferences(requireForRouterPasswords: true),
      );

      // User removes fingerprint/face, leaving OS PIN/Passcode as the fallback layer,
      // then cancels or fails the OS credential challenge.
      mockBio.setAvailability(
        const BiometricAvailability(
          canCheckBiometrics: true,
          isDeviceSupported: true,
          availableBiometrics: [],
        ),
      );
      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );

      await tester.pumpWidget(wrapWithApp(const BiometricSecurityScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Device Passcode Only'), findsOneWidget);

      final routerPassSwitch = find.widgetWithText(
        SwitchListTile,
        'Saved Router Passwords & JSON Export',
      );
      await tester.scrollUntilVisible(
        routerPassSwitch,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(routerPassSwitch);
      await tester.pumpAndSettle();
      await tester.tap(routerPassSwitch);
      await tester.pumpAndSettle();

      expect(mockBio.lastBiometricOnly, isFalse);
      expect(find.text('Biometric Recovery Required'), findsNothing);
      await tester.pump(const Duration(seconds: 5));

      // Protection must NOT be bypassed and credentials remain untouched
      expect(appState.biometricPreferences.requireForRouterPasswords, isTrue);
      expect(appState.routers, hasLength(1));
    },
  );

  testWidgets(
    'biometricLockout fails closed with warning and pre-lockout touch cap without wiping or recovery dialog',
    (WidgetTester tester) async {
      await seedSavedRouter();
      appState.setBiometricPreferencesForTesting(
        const BiometricPreferences(requireForRouterPasswords: true),
      );
      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(
          BiometricFailureReason.biometricLockout,
        ),
      );

      await tester.pumpWidget(wrapWithApp(const BiometricSecurityScreen()));
      await tester.pumpAndSettle();

      final disableAllBtn = find.text('Disable All Protections');
      await tester.scrollUntilVisible(
        disableAllBtn,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(disableAllBtn);
      await tester.pumpAndSettle();
      await tester.tap(disableAllBtn);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));

      expect(mockBio.lastBiometricOnly, isFalse);
      expect(mockBio.lastMaxFailedTouches, equals(4));
      expect(find.text('Biometric Recovery Required'), findsNothing);
      expect(appState.routers, hasLength(1));
      expect(appState.biometricPreferences.anyEnabled, isTrue);
    },
  );

  testWidgets(
    'disabling protection when all OS security is unavailable resets guardrails safely while keeping router data intact',
    (WidgetTester tester) async {
      await seedSavedRouter();
      appState.setBiometricPreferencesForTesting(
        const BiometricPreferences(requireForWifiPasswords: true),
      );
      mockBio.setAvailability(BiometricAvailability.unavailable);

      await tester.pumpWidget(wrapWithApp(const BiometricSecurityScreen()));
      await tester.pumpAndSettle();

      final wifiSwitch = find.widgetWithText(
        SwitchListTile,
        'Wi-Fi Passwords & QR Codes',
      );
      await tester.scrollUntilVisible(
        wifiSwitch,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(wifiSwitch);
      await tester.pumpAndSettle();
      await tester.tap(wifiSwitch);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));

      expect(find.text('Biometric Recovery Required'), findsNothing);
      // All biometric guardrails reset automatically while router credentials remain intact
      expect(appState.biometricPreferences.requireForWifiPasswords, isFalse);
      expect(appState.biometricPreferences.anyEnabled, isFalse);
      expect(appState.pendingBiometricResetPopup, isTrue);
      expect(appState.routers, hasLength(1));
    },
  );

  testWidgets(
    'FLAG_SECURE toggle lives only under BiometricSecurityScreen, defaults off, and requires authentication when biometrics are enabled',
    (WidgetTester tester) async {
      const channel = MethodChannel('com.nightcode.luci/app_security');
      final recordedStates = <bool>[];
      ScreenSecurityService.configureForTesting(
        channel: channel,
        forceAndroid: true,
      );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'setFlagSecureEnabled') {
              final args = call.arguments as Map<dynamic, dynamic>;
              recordedStates.add(args['enabled'] == true);
              return true;
            }
            return null;
          });

      // Not present directly on SettingsScreen
      await tester.pumpWidget(wrapWithApp(const SettingsScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Block Screenshots & Screen Recording'), findsNothing);

      // Navigate into Biometric & App Security with biometrics unavailable
      mockBio.setAvailability(BiometricAvailability.unavailable);
      final tileFinder = find.text('Biometric & App Security');
      await tester.scrollUntilVisible(
        tileFinder,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(tileFinder);
      await tester.pumpAndSettle();
      await tester.tap(tileFinder);
      await tester.pumpAndSettle();

      // Defaults to off and toggles freely when no biometric protections are active
      expect(find.text('Biometrics Unavailable'), findsOneWidget);
      expect(appState.biometricPreferences.preventScreenshots, isFalse);

      final flagSecureSwitch = find.widgetWithText(
        SwitchListTile,
        'Block Screenshots & Screen Recording',
      );
      await tester.scrollUntilVisible(
        flagSecureSwitch,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(flagSecureSwitch);
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(flagSecureSwitch).value, isFalse);

      await tester.tap(flagSecureSwitch);
      await tester.pumpAndSettle();

      expect(appState.biometricPreferences.preventScreenshots, isTrue);
      expect(appState.biometricPreferences.anyEnabled, isFalse);
      expect(recordedStates, equals([true]));

      // Enable All Protections preserves preventScreenshots without changing it
      mockBio.setAvailability(
        const BiometricAvailability(
          canCheckBiometrics: true,
          isDeviceSupported: true,
          availableBiometrics: [BiometricType.fingerprint],
        ),
      );
      final enableAllBtn = find.text('Enable All Protections');
      await tester.scrollUntilVisible(
        enableAllBtn,
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(enableAllBtn);
      await tester.pumpAndSettle();
      await tester.tap(enableAllBtn);
      await tester.pumpAndSettle();

      expect(appState.biometricPreferences.anyEnabled, isTrue);
      expect(appState.biometricPreferences.preventScreenshots, isTrue);
      expect(recordedStates.last, isTrue);

      // Turning FLAG_SECURE off while any biometric protection is ON must require auth
      recordedStates.clear();
      await tester.scrollUntilVisible(
        flagSecureSwitch,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(flagSecureSwitch);
      await tester.pumpAndSettle();

      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );
      await tester.tap(flagSecureSwitch);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));

      expect(appState.biometricPreferences.preventScreenshots, isTrue);
      expect(recordedStates, isEmpty);

      // Succeeding auth allows disabling FLAG_SECURE
      mockBio.setNextOutcome(const BiometricAuthOutcome.success());
      await tester.tap(flagSecureSwitch);
      await tester.pumpAndSettle();

      expect(mockBio.lastBiometricOnly, isFalse);
      expect(appState.biometricPreferences.preventScreenshots, isFalse);
      expect(appState.biometricPreferences.anyEnabled, isTrue);
      expect(recordedStates, equals([false]));

      // Re-enabling FLAG_SECURE while biometric protections are ON also requires auth
      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );
      await tester.tap(flagSecureSwitch);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));

      expect(appState.biometricPreferences.preventScreenshots, isFalse);
      expect(recordedStates, equals([false]));

      mockBio.setNextOutcome(const BiometricAuthOutcome.success());
      await tester.tap(flagSecureSwitch);
      await tester.pumpAndSettle();

      expect(appState.biometricPreferences.preventScreenshots, isTrue);
      expect(recordedStates, equals([false, true]));
    },
  );

  testWidgets(
    'Package Install & Uninstall, Firmware Upgrade, and Factory Reset toggles require authentication cleanly',
    (WidgetTester tester) async {
      await tester.pumpWidget(wrapWithApp(const BiometricSecurityScreen()));
      await tester.pumpAndSettle();

      Future<void> scrollAndTap(String label) async {
        final sw = find.widgetWithText(SwitchListTile, label);
        await tester.scrollUntilVisible(
          sw,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(sw);
        await tester.pumpAndSettle();
        await tester.tap(sw);
        await tester.pumpAndSettle();
      }

      // 1. Package Install & Uninstall
      await scrollAndTap('Package Install & Uninstall');
      expect(appState.biometricPreferences.requireForPackageChanges, isTrue);

      // 2. Firmware Upgrade
      await scrollAndTap('Firmware Upgrade');
      expect(appState.biometricPreferences.requireForFirmwareUpgrade, isTrue);

      // 3. Factory Reset
      await scrollAndTap('Factory Reset');
      expect(appState.biometricPreferences.requireForFactoryReset, isTrue);

      // 4. SSH Terminal
      await scrollAndTap('SSH Terminal');
      expect(appState.biometricPreferences.requireForSsh, isTrue);

      // Weakening protection when user cancels auth must fail closed
      mockBio.setNextOutcome(
        const BiometricAuthOutcome.failure(BiometricFailureReason.userCanceled),
      );
      await scrollAndTap('Factory Reset');
      await tester.pump(const Duration(seconds: 5));
      expect(appState.biometricPreferences.requireForFactoryReset, isTrue);

      await scrollAndTap('SSH Terminal');
      await tester.pump(const Duration(seconds: 5));
      expect(appState.biometricPreferences.requireForSsh, isTrue);

      // Approved auth disables them
      mockBio.setNextOutcome(const BiometricAuthOutcome.success());
      await scrollAndTap('Factory Reset');
      expect(appState.biometricPreferences.requireForFactoryReset, isFalse);

      await scrollAndTap('SSH Terminal');
      expect(appState.biometricPreferences.requireForSsh, isFalse);
    },
  );

  testWidgets(
    'iOS BiometricSecurityScreen omits Device Settings button, displays App Security, Face ID icon, and handles denied/missing passcode states accurately',
    (WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        // 1. Face ID ready on iOS -> shows Face ID icon + App Security iOS subtitle, no Device Settings button
        mockBio.setAvailability(
          const BiometricAvailability(
            canCheckBiometrics: true,
            isDeviceSupported: true,
            availableBiometrics: [BiometricType.face],
          ),
        );
        await tester.pumpWidget(wrapWithApp(const BiometricSecurityScreen()));
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.face_rounded), findsOneWidget);
        expect(find.text('Biometrics Ready'), findsOneWidget);
        expect(find.text('Device Settings'), findsNothing);

        final flagSwitch = find.widgetWithText(
          SwitchListTile,
          'Block Screenshots & Screen Recording',
        );
        await tester.scrollUntilVisible(
          flagSwitch,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(flagSwitch, findsOneWidget);
        expect(find.textContaining('App Switcher'), findsOneWidget);

        // 2. Face ID permission denied ("Don't Allow") with Passcode active -> Device Passcode Only + clear explanation
        mockBio.setAvailability(
          const BiometricAvailability(
            canCheckBiometrics: true,
            isDeviceSupported: true,
            availableBiometrics: [],
            unavailableReason:
                BiometricFailureReason.biometricHardwareTemporarilyUnavailable,
          ),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.pumpWidget(wrapWithApp(const BiometricSecurityScreen()));
        await tester.pumpAndSettle();

        expect(find.text('Device Passcode Only'), findsOneWidget);
        expect(find.textContaining('disabled for this app'), findsOneWidget);
        expect(find.text('Device Settings'), findsNothing);

        // 3. Passcode turned off on iOS (noCredentialsSet) -> Biometrics Unavailable + passcode missing description
        mockBio.setAvailability(
          const BiometricAvailability(
            canCheckBiometrics: true,
            isDeviceSupported: false,
            availableBiometrics: [],
            unavailableReason: BiometricFailureReason.noCredentialsSet,
          ),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.pumpWidget(wrapWithApp(const BiometricSecurityScreen()));
        await tester.pumpAndSettle();

        expect(find.text('Biometrics Unavailable'), findsOneWidget);
        expect(find.text('No Biometrics Enrolled'), findsNothing);
        expect(find.textContaining('device passcode'), findsOneWidget);
        expect(find.text('Device Settings'), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
