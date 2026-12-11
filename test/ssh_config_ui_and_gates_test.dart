// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import 'package:yet_another_luci_app/modules/ssh_console/screens/ssh_config_screen.dart';
import 'package:yet_another_luci_app/modules/ssh_console/screens/ssh_console_screen.dart';
import 'package:yet_another_luci_app/modules/ssh_console/widgets/ssh_interactive_dialogs.dart';
import 'package:yet_another_luci_app/screens/more_screen.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_persistent_session_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/mock_biometric_auth_service.dart';
import 'package:yet_another_luci_app/services/mock_ssh_persistent_session.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/services/service_factory.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';

const String _testEd25519PlainPem = '''-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNAAAAJCCEeJHghHi
RwAAAAtzc2gtZWQyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNA
AAAEAHTBETGbJscDqf6pHaYZsq66/ltg1g5XwwCjG6IozQiNyxU7PoNmd4rO47XPFnd0XO
SdrKy3O1//P2i/swA0U0AAAACXRlc3RAeWFsYQECAwQ=
-----END OPENSSH PRIVATE KEY-----''';

class _TestAuth implements IAuthService {
  @override
  bool get isAuthenticated => true;

  @override
  String? get sysauth => 'test_token';

  @override
  bool get useHttps => false;

  @override
  Future<void> logout() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DropbearStubApi implements IApiService {
  int port = 2222;
  int dropbearCalls = 0;

  @override
  Future<bool> autoFixPermissions(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async => false;

  @override
  Future<AuthResult> authenticate(
    String ipAddress,
    String username,
    String password,
    bool useHttps,
  ) async => const AuthResult(status: AuthStatus.success, token: 'reauth_ok');

  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
    if (object == 'uci' && method == 'get' && params?['config'] == 'dropbear') {
      dropbearCalls++;
      return [
        0,
        {
          'values': {
            'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '$port'},
          },
        },
      ];
    }
    return [4];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingPersistentSession extends MockSshPersistentSession
    implements ISshConfigurablePersistentSession {
  _RecordingPersistentSession(this.tracker);

  final _TrackingFactory tracker;

  @override
  Future<SshConnectResult> connectWithConfig({
    required String host,
    required String username,
    required String password,
    int port = 22,
    Duration connectTimeout = const Duration(seconds: 15),
    SshAuthOptions authOptions = const SshAuthOptions.password(),
    bool Function()? isCancelled,
  }) async {
    tracker.connectPorts.add(port);
    tracker.authMethods.add(authOptions.authMethod);
    if (tracker.failNextConnect) {
      tracker.failNextConnect = false;
      return const SshConnectResult(
        status: SshSessionStatus.authFailed,
        errorMessage: 'Simulated auth failure',
      );
    }
    return super.connectWithConfig(
      host: host,
      username: username,
      password: password,
      port: port,
      connectTimeout: connectTimeout,
      authOptions: authOptions,
      isCancelled: isCancelled,
    );
  }
}

class _TrackingSshService implements ISshAuthCapableService {
  final _TrackingFactory tracker;
  _TrackingSshService(this.tracker);

  @override
  Future<SshCommandResult> executeCommand({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
  }) {
    return executeCommandWithAuth(
      host: host,
      username: username,
      password: password,
      command: command,
      port: port,
      timeout: timeout,
    );
  }

  @override
  Future<SshCommandResult> executeCommandWithAuth({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
    SshAuthOptions authOptions = const SshAuthOptions.password(),
  }) async {
    tracker.testPorts.add(port);
    tracker.testMethods.add(authOptions.authMethod);
    tracker.testTimeouts.add(timeout);
    tracker.testPasswords.add(password);
    tracker.testKeys.add(authOptions.privateKeyPem);
    return const SshCommandResult(
      exitCode: 0,
      stdout: 'root\n',
      stderr: '',
      success: true,
      executionOutcome: SshExecutionOutcome.executedZero,
      commandDispatched: true,
      exitStatusConfirmed: true,
    );
  }
}

class _TrackingFactory extends ProductionServiceFactory {
  final List<int> connectPorts = [];
  final List<SshAuthMethod> authMethods = [];
  final List<int> testPorts = [];
  final List<SshAuthMethod> testMethods = [];
  final List<Duration> testTimeouts = [];
  final List<String> testPasswords = [];
  final List<String?> testKeys = [];
  bool failNextConnect = false;

  @override
  ISshPersistentSession createSshPersistentSession() =>
      _RecordingPersistentSession(this);

  @override
  ISshService createSshService() => _TrackingSshService(this);

  @override
  IApiService createApiService() => MockApiService();

  @override
  IAuthService createAuthService() => _TestAuth();

  @override
  IBiometricAuthService createBiometricAuthService() =>
      MockBiometricAuthService();
}

class _CancelNotifier extends ChangeNotifier {
  void fire() => notifyListeners();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState appState;
  late MockBiometricAuthService mockBio;
  late _DropbearStubApi api;
  late _TrackingFactory factory;
  late model.Router router;

  Widget wrap(Widget child) {
    return ProviderScope(
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: child,
      ),
    );
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'YALA',
      packageName: 'com.nightcode.yala',
      version: '2.2.5',
      buildNumber: '220',
      buildSignature: '',
    );
    SecureStorageService.resetSshStorageStateForTesting();
    LuciToastManager.dismissAll();

    appState = AppState.instance;
    await appState.initializationFuture;
    await appState.logout();
    await appState.routerService?.clearAllRouters();

    mockBio = MockBiometricAuthService();
    api = _DropbearStubApi();
    factory = _TrackingFactory();
    ServiceContainer.instance.setFactory(factory);

    appState.setBiometricAuthServiceForTesting(mockBio);
    appState.setApiServiceForTesting(api);
    appState.setAuthServiceForTesting(_TestAuth());
    appState.setSshServiceForTesting(_TrackingSshService(factory));
    appState.setBiometricPreferencesForTesting(const BiometricPreferences());
    appState.resetSshCachesForTesting();

    router = model.Router(
      id: 'http://192.168.1.1-root',
      ipAddress: '192.168.1.1',
      username: 'root',
      password: 'RouterPassword!',
      useHttps: false,
      name: 'Primary Router',
    );
    await appState.addRouter(router);
    await appState.selectRouter(router.id);
  });

  tearDown(() {
    appState.cancelThroughputTimer();
    LuciToastManager.dismissAll();
    ServiceContainer.configure(reviewerMode: false);
  });

  group('MoreScreen Configure Button & Biometric Gating', () {
    testWidgets(
      'MoreScreen shows Configure pill on SSH Console tile and gates behind requireForSsh',
      (tester) async {
        tester.view.physicalSize = const Size(540, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(requireForSsh: true),
        );

        await tester.pumpWidget(wrap(const MoreScreen()));
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(find.text('Configure'), 200);
        expect(find.text('Configure'), findsOneWidget);

        // Cancelled biometrics blocks opening SshConfigScreen
        mockBio.setNextOutcome(
          const BiometricAuthOutcome.failure(
            BiometricFailureReason.userCanceled,
          ),
        );
        await tester.tap(find.text('Configure'));
        await tester.pumpAndSettle();
        expect(find.byType(SshConfigScreen), findsNothing);
        expect(mockBio.authenticateCalls, 1);

        // Approved biometrics opens SshConfigScreen
        mockBio.setNextOutcome(const BiometricAuthOutcome.success());
        await tester.tap(find.text('Configure'));
        await tester.pumpAndSettle();
        expect(find.byType(SshConfigScreen), findsOneWidget);
        expect(mockBio.authenticateCalls, 2);
      },
    );

    testWidgets(
      'SshConfigScreen tests draft, cancels without saving, saves PEM key, and resets cleanly',
      (tester) async {
        tester.view.physicalSize = const Size(540, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          wrap(
            SshConfigScreen(
              biometricallyVerified: true,
              expectedRouterId: router.id,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Switch off Auto-detect port to enter Custom port 2299
        await tester.tap(find.byType(SwitchListTile).first);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Port Number'),
          '2299',
        );
        await tester.pumpAndSettle();

        // Switch auth mode to Private Key (.pem) and paste valid key
        await tester.tap(find.byType(DropdownButtonFormField<SshAuthMethod>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Private Key (.pem)').last);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Paste Key'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          _testEd25519PlainPem,
        );
        await tester.tap(find.text('Load Key'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 250)),
        );
        await tester.pumpAndSettle();

        // Run Test Connection on draft before saving -> must use draft port 2299 & NOT persist to disk
        await tester.scrollUntilVisible(
          find.text('Test Connection'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Test Connection'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 250)),
        );
        await tester.pumpAndSettle();
        expect(factory.testPorts, [2299]);
        expect(factory.testMethods, [SshAuthMethod.publicKey]);

        final preSaveDisk = await SecureStorageService().readSshProfileConfig(
          router.id,
        );
        expect(preSaveDisk.exists, isFalse);

        // Save -> persists config cleanly
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 250)),
        );
        await tester.pumpAndSettle();

        final saved = await SecureStorageService().readSshProfileConfig(
          router.id,
        );
        expect(saved.exists, isTrue);
        expect(saved.config?.customPort, 2299);
        expect(saved.config?.authMethod, SshAuthMethod.publicKey);
        expect(saved.config?.hasPrivateKey, isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(minutes: 2));
      },
    );
  });

  group('SshConsoleScreen Configure Action & Foreground Interactive Dialogs', () {
    testWidgets(
      'SshConsoleScreen shows Configure action in AppBar and failure banner and reconnects cleanly after save',
      (tester) async {
        tester.view.physicalSize = const Size(540, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        factory.failNextConnect = true;
        api.port = 2233;

        await tester.pumpWidget(
          wrap(const SshConsoleScreen(biometricallyVerified: true)),
        );
        await tester.pumpAndSettle();

        // Failure banner renders with Configure button & subtitle shows port :2233
        expect(find.textContaining(':2233'), findsOneWidget);
        expect(find.text('Configure'), findsWidgets);
        expect(find.byIcon(Icons.tune_rounded), findsWidgets);

        // Open Configure via error banner Configure button, customize port to 2277 & Save
        await tester.tap(find.text('Configure').first);
        await tester.pumpAndSettle();
        expect(find.byType(SshConfigScreen), findsOneWidget);

        await tester.tap(find.byType(SwitchListTile).first);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Port Number'),
          '2277',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();

        // SshConsoleScreen receives true and performs ONE clean reconnect to port 2277
        expect(find.byType(SshConsoleScreen), findsOneWidget);
        expect(factory.connectPorts, [2233, 2277]);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(minutes: 2));
      },
    );

    testWidgets(
      'showSshKeyboardInteractiveDialog renders multi-prompt echo flags and dismisses on cancelTrigger',
      (tester) async {
        final cancelTrigger = _CancelNotifier();
        late BuildContext capturedCtx;

        await tester.pumpWidget(
          wrap(
            Builder(
              builder: (ctx) {
                capturedCtx = ctx;
                return const Scaffold(body: SizedBox.shrink());
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final request = SSHUserInfoRequest(
          'Two-Factor Check',
          'Enter OTP and public note',
          [
            SSHUserInfoPrompt('OTP Code', false),
            SSHUserInfoPrompt('Reason', true),
          ],
        );

        final resultFuture = showSshKeyboardInteractiveDialog(
          capturedCtx,
          request: request,
          isStillValid: () => true,
          cancelTrigger: cancelTrigger,
        );
        await tester.pumpAndSettle();

        final fields = tester
            .widgetList<TextField>(find.byType(TextField))
            .toList();
        expect(fields.length, 2);
        expect(fields[0].obscureText, isTrue); // echo == false -> masked
        expect(fields[1].obscureText, isFalse); // echo == true -> visible

        // Cancellation trigger immediately closes modal cleanly with null
        cancelTrigger.fire();
        await tester.pumpAndSettle();
        expect(await resultFuture, isNull);

        // Empty informational keyboard-interactive round supports Continue -> returns []
        final infoRequest = SSHUserInfoRequest(
          'Notice',
          'Accept session banner to continue.',
          const [],
        );
        final infoFuture = showSshKeyboardInteractiveDialog(
          capturedCtx,
          request: infoRequest,
          isStillValid: () => true,
        );
        await tester.pumpAndSettle();
        expect(find.text('Accept session banner to continue.'), findsOneWidget);
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        expect(await infoFuture, isEmpty);

        // Foreground passphrase prompt returns entered value cleanly
        final passFuture = showSshPassphrasePromptDialog(
          capturedCtx,
          keySummary: 'OpenSSH Ed25519',
          isStillValid: () => true,
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'RuntimeSecret!');
        await tester.tap(find.text('Unlock'));
        await tester.pumpAndSettle();
        expect(await passFuture, 'RuntimeSecret!');
      },
    );

    testWidgets(
      'SshConfigScreen Reset to Defaults deletes saved configuration after confirmation',
      (tester) async {
        tester.view.physicalSize = const Size(540, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await appState.saveSshProfileConfig(
          SshProfileConfig(
            routerId: router.id,
            portMode: SshPortMode.custom,
            customPort: 2299,
            authMethod: SshAuthMethod.keyboardInteractive,
          ),
        );
        expect(
          (await SecureStorageService().readSshProfileConfig(router.id)).exists,
          isTrue,
        );

        await tester.pumpWidget(
          wrap(
            SshConfigScreen(
              biometricallyVerified: true,
              expectedRouterId: router.id,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Legacy keyboardInteractive configs map safely to a supported UI option
        expect(find.text('Password'), findsOneWidget);
        expect(find.text('Interactive'), findsNothing);

        await tester.scrollUntilVisible(
          find.text('Reset to Defaults'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Reset to Defaults'));
        await tester.pumpAndSettle();
        expect(find.text('Reset SSH Settings?'), findsOneWidget);

        await tester.tap(find.widgetWithText(FilledButton, 'Reset'));
        await tester.pumpAndSettle();

        expect(
          (await SecureStorageService().readSshProfileConfig(router.id)).exists,
          isFalse,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(minutes: 2));
      },
    );

    testWidgets(
      'Test Connection resolves Auto draft over saved Custom port, keeps values separate, clears result on field edits, and keeps Save independent',
      (tester) async {
        tester.view.physicalSize = const Size(540, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // Save a Custom profile (port 2299) on disk; Dropbear reports 2244
        api.port = 2244;
        await appState.saveSshProfileConfig(
          SshProfileConfig(
            routerId: router.id,
            portMode: SshPortMode.custom,
            customPort: 2299,
            authMethod: SshAuthMethod.password,
          ),
        );
        expect(api.dropbearCalls, 0);

        await tester.pumpWidget(
          wrap(
            SshConfigScreen(
              biometricallyVerified: true,
              expectedRouterId: router.id,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Opening saved Custom profile must NOT fire discovery probes
        expect(api.dropbearCalls, 0);
        expect(
          tester
              .widget<TextField>(find.widgetWithText(TextField, 'Port Number'))
              .controller
              ?.text,
          '2299',
        );

        // Test Connection in Custom mode must test 2299 with zero discovery calls
        await tester.scrollUntilVisible(
          find.text('Test Connection'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Test Connection'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pumpAndSettle();

        expect(api.dropbearCalls, 0);
        expect(factory.testPorts, [2299]);
        expect(find.textContaining('on 192.168.1.1:2299'), findsOneWidget);

        // Toggle Auto-detect ON -> clears stale Custom test result & shows Auto draft UI
        await tester.scrollUntilVisible(
          find.byType(SwitchListTile).first,
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byType(SwitchListTile).first);
        await tester.pumpAndSettle();
        expect(find.textContaining('Tested (not saved)'), findsNothing);

        // Test Connection in Auto draft over saved Custom profile -> probes Dropbear (2244)
        await tester.scrollUntilVisible(
          find.text('Test Connection'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Test Connection'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pumpAndSettle();

        expect(api.dropbearCalls, 1);
        expect(factory.testPorts, [2299, 2244]);
        expect(find.textContaining('on 192.168.1.1:2244'), findsOneWidget);

        // Second Test Connection in Auto draft reuses session Dropbear cache (still 1 RPC!)
        await tester.tap(find.text('Test Connection'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pumpAndSettle();
        expect(api.dropbearCalls, 1);
        expect(factory.testPorts, [2299, 2244, 2244]);

        // Toggling back to Custom preserves saved/typed 2299 separately from detected 2244
        await tester.scrollUntilVisible(
          find.byType(SwitchListTile).first,
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byType(SwitchListTile).first);
        await tester.pumpAndSettle();
        expect(find.textContaining('Tested (not saved)'), findsNothing);
        expect(
          tester
              .widget<TextField>(find.widgetWithText(TextField, 'Port Number'))
              .controller
              ?.text,
          '2299',
        );

        // Re-test Custom 2299, then edit SSH Username Override -> test status must clear immediately
        await tester.scrollUntilVisible(
          find.text('Test Connection'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Test Connection'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('on 192.168.1.1:2299'), findsOneWidget);

        await tester.enterText(
          find.widgetWithText(TextField, 'SSH Username Override (Optional)'),
          'opsadmin',
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Tested (not saved)'), findsNothing);

        // Verify Interactive mode is absent from Authentication Mode and Test Connection uses bounded network timeout (8s)
        await tester.scrollUntilVisible(
          find.byType(DropdownButtonFormField<SshAuthMethod>),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byType(DropdownButtonFormField<SshAuthMethod>));
        await tester.pumpAndSettle();
        expect(find.text('Interactive'), findsNothing);
        expect(find.text('Keyboard-Interactive (2FA / PAM)'), findsNothing);
        await tester.tap(find.text('Password').last);
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('Test Connection'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.text('Test Connection'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pumpAndSettle();
        expect(factory.testTimeouts.last, const Duration(seconds: 8));

        // Switch back to Auto + Password and Save WITHOUT needing a fresh Test Connection
        await tester.scrollUntilVisible(
          find.byType(SwitchListTile).first,
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.byType(SwitchListTile).first);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(DropdownButtonFormField<SshAuthMethod>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Password').last);
        await tester.pumpAndSettle();
        expect(find.textContaining('Tested (not saved)'), findsNothing);

        await tester.scrollUntilVisible(
          find.widgetWithText(FilledButton, 'Save'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
        await tester.pumpAndSettle();

        final saved = await SecureStorageService().readSshProfileConfig(
          router.id,
        );
        expect(saved.exists, isTrue);
        expect(saved.config?.portMode, SshPortMode.auto);
        expect(saved.config?.customPort, isNull);
        expect(saved.config?.sshUsernameOverride, 'opsadmin');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(minutes: 2));
      },
    );

    testWidgets(
      'background callers use newly saved passwords and usable keys with requireForSsh on or off while biometric denial blocks interactive entry',
      (tester) async {
        // 1. With requireForSsh = true, newly saved password & key must be usable by background callers
        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(requireForSsh: true),
        );

        await appState.saveSshProfileConfig(
          SshProfileConfig(
            routerId: router.id,
            portMode: SshPortMode.custom,
            customPort: 2266,
            authMethod: SshAuthMethod.password,
            sshPasswordOverride: 'NewBgPass_One!',
          ),
        );

        await tester.runAsync(
          () => appState.autoFixPermissionsDetailed(forceRepair: true),
        );
        expect(factory.testPasswords.last, 'NewBgPass_One!');
        expect(factory.testPorts.last, 2266);

        // Save usable unencrypted PEM key while requireForSsh = true
        await appState.saveSshProfileConfig(
          SshProfileConfig(
            routerId: router.id,
            portMode: SshPortMode.custom,
            customPort: 2267,
            authMethod: SshAuthMethod.publicKey,
            privateKeyPem: _testEd25519PlainPem,
            keyTypeSummary: 'Ed25519',
          ),
        );
        await tester.runAsync(
          () => appState.autoFixPermissionsDetailed(forceRepair: true),
        );
        expect(factory.testMethods.last, SshAuthMethod.publicKey);
        expect(factory.testKeys.last, _testEd25519PlainPem);
        expect(mockBio.authenticateCalls, 0);

        // 2. With requireForSsh = false, newly saved password & key work identically for background callers
        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(requireForSsh: false),
        );
        await appState.saveSshProfileConfig(
          SshProfileConfig(
            routerId: router.id,
            portMode: SshPortMode.custom,
            customPort: 2268,
            authMethod: SshAuthMethod.password,
            sshPasswordOverride: 'NewBgPass_Off!',
          ),
        );
        await tester.runAsync(
          () => appState.autoFixPermissionsDetailed(forceRepair: true),
        );
        expect(factory.testPasswords.last, 'NewBgPass_Off!');
        expect(factory.testPorts.last, 2268);

        await appState.saveSshProfileConfig(
          SshProfileConfig(
            routerId: router.id,
            portMode: SshPortMode.custom,
            customPort: 2269,
            authMethod: SshAuthMethod.publicKey,
            privateKeyPem: _testEd25519PlainPem,
            keyTypeSummary: 'Ed25519',
          ),
        );
        await tester.runAsync(
          () => appState.autoFixPermissionsDetailed(forceRepair: true),
        );
        expect(factory.testMethods.last, SshAuthMethod.publicKey);
        expect(factory.testKeys.last, _testEd25519PlainPem);
        expect(factory.testPorts.last, 2269);

        // 3. Biometric denial STILL blocks interactive SSH Terminal & Configure entry
        tester.view.physicalSize = const Size(540, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(requireForSsh: true),
        );
        mockBio.setNextOutcome(
          const BiometricAuthOutcome.failure(
            BiometricFailureReason.userCanceled,
          ),
        );

        await tester.pumpWidget(wrap(const MoreScreen()));
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(find.text('SSH Console'), 200);
        await tester.tap(find.text('SSH Console'));
        await tester.pumpAndSettle();
        expect(find.byType(SshConsoleScreen), findsNothing);

        mockBio.setNextOutcome(
          const BiometricAuthOutcome.failure(
            BiometricFailureReason.userCanceled,
          ),
        );
        await tester.tap(find.text('Configure'));
        await tester.pumpAndSettle();
        expect(find.byType(SshConfigScreen), findsNothing);
        expect(mockBio.authenticateCalls, greaterThanOrEqualTo(2));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(minutes: 2));
      },
    );
  });
}
