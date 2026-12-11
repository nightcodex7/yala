// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:io';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/modules/account_access/services/account_access_inspector.dart';
import 'package:yet_another_luci_app/modules/advanced_reboot/models/reboot_capability.dart';
import 'package:yet_another_luci_app/modules/advanced_reboot/models/reboot_state.dart';
import 'package:yet_another_luci_app/modules/advanced_reboot/services/advanced_reboot_coordinator.dart';
import 'package:yet_another_luci_app/modules/advanced_reboot/services/advanced_reboot_detector.dart';
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_persistent_session_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/services/ssh_persistent_session.dart';
import 'package:yet_another_luci_app/services/ssh_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/utils/ssh_key_validator.dart';
import 'helpers/loopback_ssh_server.dart';

const String _testEd25519PlainPem = '''-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNAAAAJCCEeJHghHi
RwAAAAtzc2gtZWQyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNA
AAAEAHTBETGbJscDqf6pHaYZsq66/ltg1g5XwwCjG6IozQiNyxU7PoNmd4rO47XPFnd0XO
SdrKy3O1//P2i/swA0U0AAAACXRlc3RAeWFsYQECAwQ=
-----END OPENSSH PRIVATE KEY-----''';

const String _testEd25519EncryptedPem = '''-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0AAAAGAAAABAMWrEwxx
0X7P1tCzRz4uGSAAAAGAAAAAEAAAAzAAAAC3NzaC1lZDI1NTE5AAAAIKYcBMsBdyWkVWFJ
O40hLknOxPYoqPCutRSma2HFjSpaAAAAkNGT6o9CporFIR/1TBLvYKl/GKSQkwtDvrDTOM
nYchzrSUL6GKNa3aLryoq9WTiB84rBLb/z+eO98jrcnf+fIjKTIcgux+xp39hpcX/uZmiA
Vl4ea2hFn58wdvWPXXCsofkk6oL8mlTz0swvbDayJNtMKBAoXYn81hISntYksXgLHt/vyj
+vis3yxuMPgBqguA==
-----END OPENSSH PRIVATE KEY-----''';

const String _testEcSec1PlainPem = '''-----BEGIN EC PRIVATE KEY-----
MHcCAQEEIJZCi39lO3y4HE3oVpcOGWPV6k7N2WSPBJaubMTmBhcMoAoGCCqGSM49
AwEHoUQDQgAEoiCUaGSxy8yib8pWHOalEAk6RtavFaD0vJGy+AuzrcLdj9QDKSyl
sK8p9vKRq4n1owERGbQrmgqfpvoIM5U3oA==
-----END EC PRIVATE KEY-----''';

const String _testEcSec1EncryptedPem = '''-----BEGIN EC PRIVATE KEY-----
Proc-Type: 4,ENCRYPTED
DEK-Info: AES-128-CBC,7D3814CB2EA118C6BC5D435F25CF6C84

MCh0Vw5csKxHYFB+COHF6dCb6Wt6tNkFuS/0T3Usiicelvw4l2LGdRvkiZ23hVlJ
Qj6bSjb3K7F2wMz+rOv2MI4ptkoc+yN/Rlf9m0D2HxjJdllSW8AP6HxlN1FICnt1
MUhWZTnXFpBqAL00g/5w0l+VsuyDhbFAQhzf9n/h91M=
-----END EC PRIVATE KEY-----''';

const String _testPkcs8Pem = '''-----BEGIN PRIVATE KEY-----
MIIEvwIBADANBgkqhkiG9w0BAQEFAASCBKkwggSlAgEAAoIBAQCuMt984bhIIkL+
Qm6f/7ZP/Q5UaAzwScPvlVyp5AOwfE/4AK1KoBQf6jtPbQQ2vdUIJvm7OE+Iz5q6
-----END PRIVATE KEY-----''';

const String _testPubKey =
    'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINyxU7PoNmd4rO47XPFnd0XOSdrKy3O1//P2i/swA0U0 test@yala';

class _RecordedSshCall {
  final String host;
  final String username;
  final String password;
  final String command;
  final int port;
  final SshAuthOptions authOptions;

  const _RecordedSshCall({
    required this.host,
    required this.username,
    required this.password,
    required this.command,
    required this.port,
    required this.authOptions,
  });
}

class _FakeAuthCapableSsh implements ISshAuthCapableService {
  final List<_RecordedSshCall> calls = [];
  FutureOr<SshCommandResult> Function(_RecordedSshCall call)? onCommand;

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
    final rec = _RecordedSshCall(
      host: host,
      username: username,
      password: password,
      command: command,
      port: port,
      authOptions: authOptions,
    );
    calls.add(rec);
    if (onCommand != null) {
      return await onCommand!(rec);
    }
    return const SshCommandResult(
      exitCode: 0,
      stdout: 'ok',
      stderr: '',
      success: true,
      executionOutcome: SshExecutionOutcome.executedZero,
      commandDispatched: true,
      exitStatusConfirmed: true,
    );
  }
}

class _ScriptedLuciApi implements IApiService {
  int dropbearCalls = 0;
  int dropbearPort = 2222;
  bool httpRebootInfoEnabled = false;
  bool permissionDeniedForRpc = false;
  String bootPartAfterReboot = '2';
  final List<({String username, String password})> authAttempts = [];

  @override
  Future<bool> reboot(String ipAddress, String sysauth, bool useHttps) async {
    return true;
  }

  @override
  Future<bool> autoFixPermissions(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    return !permissionDeniedForRpc;
  }

  @override
  Future<bool> installNativeTemperatureHandler(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    return false;
  }

  @override
  Future<AuthResult> authenticate(
    String ipAddress,
    String username,
    String password,
    bool useHttps, {
    bool useModernAuth = true,
  }) async {
    authAttempts.add((username: username, password: password));
    return AuthResult.success(
      'post_repair_token_${authAttempts.length}',
      actualUseHttps: useHttps,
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
    if (object == 'uci' && method == 'get' && params?['config'] == 'dropbear') {
      dropbearCalls++;
      return [
        0,
        {
          'values': {
            'cfg01': {
              '.type': 'dropbear',
              'enable': '1',
              'Interface': 'lan',
              'Port': '$dropbearPort',
            },
          },
        },
      ];
    }
    if (object == 'session' && method == 'access') {
      if (permissionDeniedForRpc) {
        return [6];
      }
      return [
        0,
        {
          'ubus': {
            '*': ['*'],
            'luci-rpc': ['getBoardJSON'],
            'system': ['board', 'reboot', 'info'],
            'uci': ['get'],
            'file': ['read', 'exec'],
            'service': ['list'],
            'network.interface': ['dump'],
          },
          'uci': {
            'dropbear': ['read'],
            'yala': ['read'],
          },
          'file': {
            '/bin/sh': ['exec'],
          },
          'acl': ['yala-access'],
        },
      ];
    }
    if (object == 'file' &&
        method == 'read' &&
        params?['path'] == '/etc/openwrt_release') {
      return [
        0,
        {'data': "DISTRIB_RELEASE='24.10.0'\n"},
      ];
    }
    if (object == 'file' &&
        method == 'read' &&
        params?['path'] == '/usr/share/rpcd/acl.d/yala.json') {
      return [
        0,
        {'data': '{"yala-access":{"read":{"ubus":{"*":["*"]}}}}'},
      ];
    }
    if (object == 'file' && method == 'exec') {
      final cmd = params?['command']?.toString() ?? '';
      final args =
          (params?['args'] as List?)?.map((e) => e.toString()).toList() ?? [];
      final fullArgs = args.join(' ');
      if (cmd == '/sbin/reboot' || fullArgs.contains('/sbin/reboot')) {
        return [6];
      }
      if (cmd == 'which') {
        return {'stdout': '/usr/sbin/fw_setenv\n', 'code': 0};
      }
      if (cmd.contains('fw_printenv') && args.contains('boot_part')) {
        return {'stdout': bootPartAfterReboot, 'code': 0};
      }
      if (cmd.contains('fw_printenv') && args.contains('boot_part_ready')) {
        return {'stdout': '3', 'code': 0};
      }
      return {'stdout': 'OK', 'code': 0, 'exit_code': 0};
    }
    if (httpRebootInfoEnabled &&
        object == 'file' &&
        method == 'read' &&
        params?['path'] == '/proc/mtd') {
      return [
        0,
        {
          'data':
              'mtd5: 00600000 00020000 "kernel"\n'
              'mtd6: 02800000 00020000 "rootfs"\n'
              'mtd7: 00600000 00020000 "alt_kernel"\n'
              'mtd8: 02800000 00020000 "alt_rootfs"\n',
        },
      ];
    }
    if (httpRebootInfoEnabled &&
        object == 'file' &&
        method == 'read' &&
        params?['path'] == '/proc/cmdline') {
      return [
        0,
        {'data': 'root=/dev/mtdblock5'},
      ];
    }
    if (object == 'system' && method == 'board') {
      return [
        0,
        {
          'model': 'Linksys EA8300',
          'board_name': 'linksys,ea8300',
          'release': {
            'target': 'ipq40xx/generic',
            'description': 'OpenWrt 24.10.0',
            'version': '24.10.0',
          },
        },
      ];
    }
    if (permissionDeniedForRpc) {
      return [6];
    }
    return [4];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MutableAuthService implements IAuthService {
  bool _authenticated = true;
  String? _sysauth = 'token_1';
  final bool _useHttps = false;

  @override
  bool get isAuthenticated => _authenticated;

  @override
  String? get sysauth => _sysauth;

  @override
  bool get useHttps => _useHttps;

  @override
  void updateSessionToken(String? token) {
    _sysauth = token;
    _authenticated = token != null && token.isNotEmpty;
  }

  @override
  Future<void> logout() async {
    _authenticated = false;
    _sysauth = null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SshKeyValidator & SshTransportErrorTypeX', () {
    test(
      'validates OpenSSH plain/encrypted, unencrypted SEC1 EC, and rejects unsupported formats',
      () async {
        final plainRes = await SshKeyValidator.inspectPemAsync(
          _testEd25519PlainPem,
        );
        expect(plainRes.isValid, isTrue);
        expect(plainRes.isEncrypted, isFalse);

        final ecPlainRes = await SshKeyValidator.inspectPemAsync(
          _testEcSec1PlainPem,
        );
        expect(ecPlainRes.isValid, isTrue);
        expect(ecPlainRes.isEncrypted, isFalse);

        final missingPass = await SshKeyValidator.inspectPemAsync(
          _testEd25519EncryptedPem,
        );
        expect(missingPass.isValid, isFalse);
        expect(missingPass.errorKind, SshKeyErrorKind.passphraseRequired);

        final wrongPass = await SshKeyValidator.inspectPemAsync(
          _testEd25519EncryptedPem,
          passphrase: 'WrongPassword',
        );
        expect(wrongPass.isValid, isFalse);
        expect(wrongPass.errorKind, SshKeyErrorKind.wrongPassphrase);

        final rightPass = await SshKeyValidator.inspectPemAsync(
          _testEd25519EncryptedPem,
          passphrase: 'TestPass123!',
        );
        expect(rightPass.isValid, isTrue);
        expect(rightPass.isEncrypted, isTrue);
        final identities = await SshKeyValidator.decodeKeyPairsAsync(
          _testEd25519EncryptedPem,
          passphrase: 'TestPass123!',
        );
        expect(identities, isNotEmpty);

        final ecEncrypted = await SshKeyValidator.inspectPemAsync(
          _testEcSec1EncryptedPem,
          passphrase: 'TestPass123!',
        );
        expect(ecEncrypted.isValid, isFalse);
        expect(
          ecEncrypted.errorKind,
          SshKeyErrorKind.encryptedSec1EcUnsupported,
        );

        final pkcs8 = await SshKeyValidator.inspectPemAsync(_testPkcs8Pem);
        expect(pkcs8.isValid, isFalse);
        expect(pkcs8.errorKind, SshKeyErrorKind.pkcs8Unsupported);

        final pub = await SshKeyValidator.inspectPemAsync(_testPubKey);
        expect(pub.isValid, isFalse);
        expect(pub.errorKind, SshKeyErrorKind.publicKeyProvided);

        final ppk = await SshKeyValidator.inspectPemAsync(
          'PuTTY-User-Key-File-2: ssh-rsa\nEncryption: none',
        );
        expect(ppk.isValid, isFalse);
        expect(ppk.errorKind, SshKeyErrorKind.puttyPpkUnsupported);

        final oversize = 'A' * (SshKeyValidator.maxPemBytes + 10);
        final tooLarge = await SshKeyValidator.inspectPemAsync(oversize);
        expect(tooLarge.isValid, isFalse);
        expect(tooLarge.errorKind, SshKeyErrorKind.tooLarge);
      },
    );

    test(
      'SshTransportErrorTypeX.fromException classifies errors accurately without wildcards',
      () {
        expect(
          SshTransportErrorTypeX.fromException(
            const SocketException('Unknown socket glitch'),
          ),
          SshTransportErrorType.unknown,
        );
        expect(
          SshTransportErrorTypeX.fromException(
            const SocketException(
              'Connection refused',
              osError: OSError('Connection refused', 111),
            ),
          ),
          SshTransportErrorType.connectionRefused,
        );
        expect(
          SshTransportErrorTypeX.fromException(
            const SocketException(
              'No route to host',
              osError: OSError('No route to host', 113),
            ),
          ),
          SshTransportErrorType.hostUnreachable,
        );
        expect(
          SshTransportErrorTypeX.fromException(
            const SocketException(
              'Operation not permitted',
              osError: OSError('Operation not permitted', 1),
            ),
          ),
          SshTransportErrorType.permissionDenied,
        );
        expect(
          SshTransportErrorTypeX.fromException(SSHAuthFailError('bad')),
          SshTransportErrorType.authenticationFailed,
        );
        expect(
          SshTransportErrorTypeX.fromException(
            TimeoutException('late'),
            isCommandPhase: true,
          ),
          SshTransportErrorType.commandTimeout,
        );
        expect(
          SshTransportErrorTypeX.fromException(
            TimeoutException('late'),
            isCommandPhase: false,
          ),
          SshTransportErrorType.connectionTimeout,
        );
      },
    );
  });

  group('RealSshService Loopback Socket & Strict Pre-Dispatch Guards', () {
    test(
      'returns connectionRefused preDispatchFailure on closed loopback port',
      () async {
        final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final closedPort = probe.port;
        await probe.close();

        final ssh = RealSshService();
        final res = await ssh.executeCommandWithAuth(
          host: InternetAddress.loopbackIPv4.address,
          username: 'root',
          password: 'pw',
          command: 'id',
          port: closedPort,
          timeout: const Duration(seconds: 3),
        );
        expect(res.success, isFalse);
        expect(res.errorType, SshTransportErrorType.connectionRefused);
        expect(res.executionOutcome, SshExecutionOutcome.preDispatchFailure);
        expect(res.commandDispatched, isFalse);
      },
    );

    test(
      'socket closing immediately on connect stays failure and never reports executedZero',
      () async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        server.listen((client) {
          client.destroy();
        });

        final ssh = RealSshService();
        final res = await ssh.executeCommandWithAuth(
          host: InternetAddress.loopbackIPv4.address,
          username: 'root',
          password: 'pw',
          command: 'id',
          port: server.port,
          timeout: const Duration(seconds: 3),
        );
        expect(res.success, isFalse);
        expect(res.executionOutcome, isNot(SshExecutionOutcome.executedZero));
        expect(res.commandDispatched, isFalse);
      },
    );

    test(
      'unattended keyboardInteractive and encrypted key without passphrase return interactiveInputRequired',
      () async {
        final ssh = RealSshService();
        final interactive = await ssh.executeCommandWithAuth(
          host: '127.0.0.1',
          username: 'root',
          password: 'pw',
          command: 'id',
          port: 2222,
          authOptions: const SshAuthOptions(
            authMethod: SshAuthMethod.keyboardInteractive,
            isForegroundInteractive: false,
          ),
        );
        expect(interactive.success, isFalse);
        expect(
          interactive.errorType,
          SshTransportErrorType.interactiveInputRequired,
        );
        expect(
          interactive.executionOutcome,
          SshExecutionOutcome.preDispatchFailure,
        );

        final missingPass = await ssh.executeCommandWithAuth(
          host: '127.0.0.1',
          username: 'root',
          password: 'pw',
          command: 'id',
          port: 2222,
          authOptions: const SshAuthOptions(
            authMethod: SshAuthMethod.publicKey,
            privateKeyPem: _testEd25519EncryptedPem,
            isForegroundInteractive: false,
          ),
        );
        expect(missingPass.success, isFalse);
        expect(
          missingPass.errorType,
          SshTransportErrorType.interactiveInputRequired,
        );
      },
    );
  });

  group(
    'Background Callers: AppState, DashboardController, Repair, AdvancedReboot, AccountAccess',
    () {
      late AppState appState;
      late _FakeAuthCapableSsh fakeSsh;
      late _ScriptedLuciApi api;
      late _MutableAuthService auth;
      late model.Router router;

      setUp(() async {
        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({});
        SecureStorageService.resetSshStorageStateForTesting();
        appState = AppState.instance;
        await appState.initializationFuture;
        await appState.logout();
        await appState.routerService?.clearAllRouters();

        fakeSsh = _FakeAuthCapableSsh();
        api = _ScriptedLuciApi();
        auth = _MutableAuthService();

        appState.setApiServiceForTesting(api);
        appState.setAuthServiceForTesting(auth);
        appState.setSshServiceForTesting(fakeSsh);
        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(),
        );
        appState.resetSshCachesForTesting();

        router = model.Router(
          id: 'http://192.168.1.1-root',
          ipAddress: '192.168.1.1',
          username: 'root',
          password: 'LuciPassword!',
          useHttps: false,
        );
        await appState.addRouter(router);
        await appState.selectRouter(router.id);
        auth.updateSessionToken('token_1');
      });

      tearDown(() {
        appState.cancelThroughputTimer();
      });

      test(
        'executeRouterCommand & installNativeTemperatureHandler use Dropbear port and saved key even with requireForSsh',
        () async {
          appState.setBiometricPreferencesForTesting(
            const BiometricPreferences(requireForSsh: true),
          );
          await appState.saveSshProfileConfig(
            SshProfileConfig(
              routerId: router.id,
              portMode: SshPortMode.auto,
              authMethod: SshAuthMethod.publicKey,
              sshUsernameOverride: 'sshuser',
              privateKeyPem: _testEd25519PlainPem,
              keyTypeSummary: 'OpenSSH Ed25519',
            ),
          );
          api.dropbearPort = 2244;

          final cmdOk = await appState.executeRouterCommand(
            '/sbin/reboot',
            const [],
          );
          expect(cmdOk, isTrue);
          expect(fakeSsh.calls.last.port, 2244);
          expect(fakeSsh.calls.last.username, 'sshuser');
          expect(
            fakeSsh.calls.last.authOptions.authMethod,
            SshAuthMethod.publicKey,
          );
          expect(api.dropbearCalls, 1);

          // Reuses cached Dropbear port cleanly (still 1 RPC probe)
          final tempOk = await appState.installNativeTemperatureHandler();
          expect(tempOk, isTrue);
          expect(fakeSsh.calls.last.port, 2244);
          expect(api.dropbearCalls, 1);

          // preDispatchFailure never reports command success
          fakeSsh.onCommand = (_) => const SshCommandResult(
            exitCode: -1,
            stdout: '',
            stderr: 'Connection refused before command dispatch',
            success: false,
            errorType: SshTransportErrorType.connectionRefused,
            executionOutcome: SshExecutionOutcome.preDispatchFailure,
            commandDispatched: false,
            exitStatusConfirmed: false,
          );
          expect(
            await appState.executeRouterCommand('/sbin/reboot', const []),
            isFalse,
          );

          // disconnectedUncertain after reboot command dispatch IS treated as reboot initiated
          fakeSsh.onCommand = (_) => const SshCommandResult(
            exitCode: -1,
            stdout: '',
            stderr: 'Connection dropped mid-reboot',
            success: false,
            executionOutcome: SshExecutionOutcome.disconnectedUncertain,
            commandDispatched: true,
            exitStatusConfirmed: false,
          );
          expect(
            await appState.executeRouterCommand('/sbin/reboot', const []),
            isTrue,
          );
        },
      );

      test(
        'DashboardController UCI SSH fallback shares cached Dropbear port and uses saved key/override',
        () async {
          api.dropbearPort = 2233;
          await appState.saveSshProfileConfig(
            SshProfileConfig(
              routerId: router.id,
              portMode: SshPortMode.auto,
              authMethod: SshAuthMethod.publicKey,
              privateKeyPem: _testEd25519PlainPem,
            ),
          );

          fakeSsh.onCommand = (_) => const SshCommandResult(
            exitCode: 0,
            stdout:
                '{"values":{"main":{"enabled":"1"}}}\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n===UCI_CONFIG_DELIMITER===\n',
            stderr: '',
            success: true,
            executionOutcome: SshExecutionOutcome.executedZero,
            commandDispatched: true,
            exitStatusConfirmed: true,
          );

          final dash = appState.dashboardControllerForTesting;
          final res1 = await dash.fetchUciConfigsViaSshForTesting(
            router.ipAddress,
          );
          expect(res1.containsKey('nextdns'), isTrue);
          expect(fakeSsh.calls.single.port, 2233);
          expect(api.dropbearCalls, 1);

          // Force re-fetch reuses session cached Dropbear port without extra Dropbear probe
          await dash.fetchUciConfigsViaSshForTesting(
            router.ipAddress,
            force: true,
          );
          expect(fakeSsh.calls.length, 2);
          expect(api.dropbearCalls, 1);
        },
      );

      test(
        'autoFixPermissionsDetailed: single port-22 fallback on auto connectionRefused, zero fallback on custom port, LuCI password preserved for re-auth',
        () async {
          api.dropbearPort = 2255;
          api.permissionDeniedForRpc = true;
          await appState.saveSshProfileConfig(
            SshProfileConfig(
              routerId: router.id,
              portMode: SshPortMode.auto,
              authMethod: SshAuthMethod.password,
              sshUsernameOverride: 'opkguser',
              sshPasswordOverride: 'DifferentSshPassword!',
            ),
          );

          fakeSsh.onCommand = (c) {
            if (c.port == 2255) {
              return const SshCommandResult(
                exitCode: -1,
                stdout: '',
                stderr: 'Connection refused',
                success: false,
                errorType: SshTransportErrorType.connectionRefused,
                executionOutcome: SshExecutionOutcome.preDispatchFailure,
              );
            }
            api.permissionDeniedForRpc = false;
            return const SshCommandResult(
              exitCode: 0,
              stdout: 'YALA_SETUP_OK',
              stderr: '',
              success: true,
              executionOutcome: SshExecutionOutcome.executedZero,
              commandDispatched: true,
              exitStatusConfirmed: true,
            );
          };

          final repairAuto = await appState.autoFixPermissionsDetailed(
            forceRepair: true,
          );
          expect(repairAuto.success, isTrue);
          expect(fakeSsh.calls.map((c) => c.port).toList(), [2255, 22]);
          expect(fakeSsh.calls.first.password, 'DifferentSshPassword!');
          // Re-authentication against LuCI uses LuCI password, NOT SSH override!
          expect(api.authAttempts.single.password, 'LuciPassword!');

          // Custom port refusal NEVER falls back to port 22
          fakeSsh.calls.clear();
          api.authAttempts.clear();
          api.permissionDeniedForRpc = true;
          await appState.saveSshProfileConfig(
            SshProfileConfig(
              routerId: router.id,
              portMode: SshPortMode.custom,
              customPort: 2266,
              authMethod: SshAuthMethod.password,
            ),
            allowOverwriteCorrupt: true,
          );
          fakeSsh.onCommand = (_) => const SshCommandResult(
            exitCode: -1,
            stdout: '',
            stderr: 'Connection refused',
            success: false,
            errorType: SshTransportErrorType.connectionRefused,
            executionOutcome: SshExecutionOutcome.preDispatchFailure,
          );
          final repairCustom = await appState.autoFixPermissionsDetailed(
            forceRepair: true,
          );
          expect(repairCustom.success, isFalse);
          expect(fakeSsh.calls.map((c) => c.port).toList(), [2266]);
        },
      );

      test(
        'AdvancedRebootDetector skips Dropbear probe on HTTP-only success, shares 1 probe across SSH fallback subqueries, and Coordinator invalidates post-boot',
        () async {
          api.dropbearPort = 2288;
          api.httpRebootInfoEnabled = false;
          final invalidated = <String>[];

          var probeCalls = 0;
          Future<SshResolvedConnection?> lazyProvider({
            String? routerId,
            bool forceRefresh = false,
          }) {
            probeCalls++;
            return appState.resolveSshConnection(
              expectedRouterId: routerId,
              forceRefreshDiscovery: forceRefresh,
            );
          }

          // First: HTTP-only sufficient detection -> 0 Dropbear probes
          api.httpRebootInfoEnabled = true;
          final httpRunner = AdvancedRebootDetector.createLazySshRunner(
            sshService: fakeSsh,
            routerId: router.id,
            ipAddress: router.ipAddress,
            connectionProvider: lazyProvider,
          );
          expect(probeCalls, 0);
          expect(api.dropbearCalls, 0);

          // Next: invoke shared runner multiple times in one operation -> only 1 resolve call
          await httpRunner('cat /proc/mtd');
          await httpRunner('fw_printenv');
          expect(probeCalls, 1);
          expect(fakeSsh.calls.every((c) => c.port == 2288), isTrue);

          // Coordinator executes alternate partition reboot and calls invalidation hook on post-boot
          final coord = AdvancedRebootCoordinator(
            apiService: api,
            sshService: fakeSsh,
            disconnectDelay: Duration.zero,
            initialRebootDelay: Duration.zero,
            pollDelayProvider: (_) => Duration.zero,
            onlineProber: (_, _) async => true,
            sshConnectionProvider: lazyProvider,
            postBootSessionProvider: (id) async =>
                (sysauth: 'new_boot_token', isCurrentScope: true),
            onPostBootInvalidate: (id) {
              invalidated.add(id);
              appState.invalidateSshDiscovery(routerId: id);
            },
          );
          final progress = await coord.execute(
            router: router,
            sysauth: 'token_1',
            operation: RebootOperationType.alternatePartitionBoot,
            targetSlot: '2',
            capabilities: AdvancedRebootCapabilities(
              routerId: router.id,
              detectedAt: DateTime(2026),
              environment: const DeviceBootEnvironment(
                boardName: 'linksys,ea8300',
                model: 'Linksys EA8300',
                releaseVersion: 'OpenWrt 24.10.0',
                storageType: StorageType.mtd,
                mtdPartitions: [
                  MtdPartitionInfo(
                    dev: 'mtd5',
                    size: 0x600000,
                    erasesize: 0x20000,
                    name: 'kernel',
                  ),
                  MtdPartitionInfo(
                    dev: 'mtd6',
                    size: 0x2800000,
                    erasesize: 0x20000,
                    name: 'rootfs',
                  ),
                  MtdPartitionInfo(
                    dev: 'mtd7',
                    size: 0x600000,
                    erasesize: 0x20000,
                    name: 'alt_kernel',
                  ),
                  MtdPartitionInfo(
                    dev: 'mtd8',
                    size: 0x2800000,
                    erasesize: 0x20000,
                    name: 'alt_rootfs',
                  ),
                ],
                activeSlot: '1',
                alternateSlot: '2',
                hasFwPrintenv: true,
                hasFwSetenv: true,
                bootloaderEnv: {'boot_part': '1', 'boot_part_ready': '3'},
                discoveredMechanismName: 'UbootBootPartAdapter',
              ),
              capabilities: const {
                RebootOperationType.alternatePartitionBoot: OperationCapability(
                  operation: RebootOperationType.alternatePartitionBoot,
                  status: CapabilityStatus.supported,
                  reason: 'Dual partition supported',
                  targetIdentifier: '2',
                  mechanismId: 'uboot_boot_part',
                ),
              },
              matchedAdapterId: 'uboot_boot_part',
            ),
          );
          expect(progress.state, RebootExecutionState.succeeded);
          expect(invalidated, contains(router.id));
        },
      );

      test(
        'AccountAccessInspector shares custom port and interactive auth metadata',
        () async {
          await appState.saveSshProfileConfig(
            SshProfileConfig(
              routerId: router.id,
              portMode: SshPortMode.custom,
              customPort: 2277,
              authMethod: SshAuthMethod.keyboardInteractive,
            ),
          );

          final inspector = AccountAccessInspector(
            apiService: api,
            sshService: fakeSsh,
            resolveSshConnection:
                ({String? routerId, bool forceRefresh = false}) =>
                    appState.resolveSshConnection(
                      expectedRouterId: routerId,
                      forceRefreshDiscovery: forceRefresh,
                    ),
          );

          final snap = await inspector.inspect(
            router: router,
            sysauth: 'token_1',
            capabilities: RouterCapabilities(
              routerId: router.id,
              probedAt: DateTime(2026),
            ),
            isReviewerMode: false,
          );
          expect(snap.sshAccess.port, 2277);
          expect(snap.sshAccess.portSource.toLowerCase(), contains('custom'));
        },
      );
    },
  );

  group(
    'Real Loopback SSH2 Transport, Silent Peer, Multi-Round KB-Interactive & Key Rotation',
    () {
      late OpenSSHEd25519KeyPair hostKey1;
      late OpenSSHEd25519KeyPair hostKey2;

      setUpAll(() {
        hostKey1 =
            SSHKeyPair.fromPem(_testEd25519PlainPem).first
                as OpenSSHEd25519KeyPair;
        hostKey2 =
            SSHKeyPair.fromPem(_testEd25519EncryptedPem, 'TestPass123!').first
                as OpenSSHEd25519KeyPair;
      });

      test(
        'silent SSH peer fails cleanly on bounded timeout and closes socket for both console and Test Connection',
        () async {
          final server = await LoopbackSshServer.start(hostKey: hostKey1);
          server.silentAfterTcpAccept = true;
          addTearDown(() => server.close());

          // 1. Console (RealSshPersistentSession) in keyboard-interactive mode
          final session = RealSshPersistentSession();
          var promptInvoked = false;
          final sessionSw = Stopwatch()..start();
          final sessionRes = await session.connectWithConfig(
            host: '127.0.0.1',
            username: 'root',
            password: '',
            port: server.port,
            connectTimeout: const Duration(milliseconds: 250),
            authOptions: SshAuthOptions(
              authMethod: SshAuthMethod.keyboardInteractive,
              isForegroundInteractive: true,
              onKeyboardInteractive: (_) async {
                promptInvoked = true;
                return const ['never'];
              },
            ),
          );
          sessionSw.stop();
          expect(sessionRes.status, SshSessionStatus.connectionFailed);
          expect(sessionRes.errorType, SshTransportErrorType.connectionTimeout);
          expect(promptInvoked, isFalse);
          expect(sessionSw.elapsed, lessThan(const Duration(seconds: 3)));
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(server.closedSocketCount, greaterThanOrEqualTo(1));

          // 2. Test Connection / one-shot RPC (RealSshService) in keyboard-interactive mode
          final ssh = RealSshService();
          final cmdSw = Stopwatch()..start();
          final cmdRes = await ssh.executeCommandWithAuth(
            host: '127.0.0.1',
            username: 'root',
            password: '',
            command: 'id -u -n',
            port: server.port,
            timeout: const Duration(milliseconds: 250),
            authOptions: SshAuthOptions(
              authMethod: SshAuthMethod.keyboardInteractive,
              isForegroundInteractive: true,
              onKeyboardInteractive: (_) async => const ['never'],
            ),
          );
          cmdSw.stop();
          expect(cmdRes.success, isFalse);
          expect(cmdRes.errorType, SshTransportErrorType.connectionTimeout);
          expect(cmdSw.elapsed, lessThan(const Duration(seconds: 3)));
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(server.closedSocketCount, greaterThanOrEqualTo(2));
        },
      );

      test(
        'loopback multi-round keyboard-interactive pauses server timer during user input and succeeds across console and exec',
        () async {
          final server = await LoopbackSshServer.start(hostKey: hostKey1);
          server.allowPassword = false;
          server.keyboardInteractiveRounds = [
            LoopbackKbRound(
              name: 'Factor 1',
              instruction: 'Enter OTP',
              prompts: [SSHUserInfoPrompt('OTP:', false)],
              validate: (r) => r.length == 1 && r.first == '111222',
            ),
            LoopbackKbRound(
              name: 'Factor 2',
              instruction: 'Enter PIN',
              prompts: [SSHUserInfoPrompt('PIN:', false)],
              validate: (r) => r.length == 1 && r.first == '9988',
            ),
          ];
          addTearDown(() => server.close());

          // Network deadline per server leg = 350ms, while EACH prompt thinks for 500ms (> 350ms!).
          const networkLegBudget = Duration(milliseconds: 350);

          // 1. RealSshPersistentSession (Console shell open)
          final session = RealSshPersistentSession();
          final consolePrompts = <String>[];
          final outputChunks = <String>[];
          final outSub = session.outputStream.listen(outputChunks.add);
          addTearDown(() async {
            await outSub.cancel();
            await session.disconnect();
          });

          final connectRes = await session.connectWithConfig(
            host: '127.0.0.1',
            username: 'root',
            password: '',
            port: server.port,
            connectTimeout: networkLegBudget,
            authOptions: SshAuthOptions(
              authMethod: SshAuthMethod.keyboardInteractive,
              isForegroundInteractive: true,
              onKeyboardInteractive: (req) async {
                consolePrompts.add(req.name);
                // Wait LONGER than networkLegBudget to verify server timer paused!
                await Future<void>.delayed(const Duration(milliseconds: 500));
                return req.name == 'Factor 1'
                    ? const ['111222']
                    : const ['9988'];
              },
            ),
          );

          expect(connectRes.status, SshSessionStatus.connected);
          expect(consolePrompts, ['Factor 1', 'Factor 2']);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(outputChunks.join(), contains('OpenWrt Loopback'));
          await session.disconnect();

          // 2. RealSshService (Test Connection exec) with identical timing rules
          final servicePrompts = <String>[];
          final ssh = RealSshService();
          final execRes = await ssh.executeCommandWithAuth(
            host: '127.0.0.1',
            username: 'root',
            password: '',
            command: 'id -u -n',
            port: server.port,
            timeout: networkLegBudget,
            authOptions: SshAuthOptions(
              authMethod: SshAuthMethod.keyboardInteractive,
              isForegroundInteractive: true,
              onKeyboardInteractive: (req) async {
                servicePrompts.add(req.name);
                await Future<void>.delayed(const Duration(milliseconds: 500));
                return req.name == 'Factor 1'
                    ? const ['111222']
                    : const ['9988'];
              },
            ),
          );

          expect(execRes.success, isTrue);
          expect(execRes.stdout.trim(), 'root');
          expect(servicePrompts, ['Factor 1', 'Factor 2']);

          // 3. After user submits round 1 answer, restarted server-response timer catches slow server
          server.serverReplyDelay = const Duration(milliseconds: 600);
          final slowServerRes = await ssh.executeCommandWithAuth(
            host: '127.0.0.1',
            username: 'root',
            password: '',
            command: 'id -u -n',
            port: server.port,
            timeout: networkLegBudget,
            authOptions: SshAuthOptions(
              authMethod: SshAuthMethod.keyboardInteractive,
              isForegroundInteractive: true,
              onKeyboardInteractive: (req) async => const ['111222'],
            ),
          );
          expect(slowServerRes.success, isFalse);
          expect(
            slowServerRes.errorType,
            SshTransportErrorType.connectionTimeout,
          );
        },
      );

      test(
        'loopback multi-round keyboard-interactive cancellation closes socket and ignores late callbacks',
        () async {
          final server = await LoopbackSshServer.start(hostKey: hostKey1);
          server.allowPassword = false;
          server.keyboardInteractiveRounds = [
            LoopbackKbRound(
              name: 'Factor 1',
              instruction: 'Enter OTP',
              prompts: [SSHUserInfoPrompt('OTP:', false)],
              validate: (r) => r.length == 1 && r.first == '111222',
            ),
            LoopbackKbRound(
              name: 'Factor 2',
              instruction: 'Enter PIN',
              prompts: [SSHUserInfoPrompt('PIN:', false)],
              validate: (r) => r.length == 1 && r.first == '9988',
            ),
          ];
          addTearDown(() => server.close());

          // 1. User cancels on Round 2 -> closes socket cleanly & returns authFailed
          final session1 = RealSshPersistentSession();
          var cancelCalledCount = 0;
          final resUserCancel = await session1.connectWithConfig(
            host: '127.0.0.1',
            username: 'root',
            password: '',
            port: server.port,
            connectTimeout: const Duration(seconds: 2),
            authOptions: SshAuthOptions(
              authMethod: SshAuthMethod.keyboardInteractive,
              isForegroundInteractive: true,
              onCancelPendingPrompts: () => cancelCalledCount++,
              onKeyboardInteractive: (req) async {
                if (req.name == 'Factor 1') return const ['111222'];
                return null; // user cancelled challenge 2
              },
            ),
          );
          expect(resUserCancel.status, SshSessionStatus.authFailed);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(server.closedSocketCount, 1);

          // 2. External cancel / route disposal / router change while Round 2 dialog is pending:
          //    dismisses prompt, closes socket, and ignores any late resolution from retired dialog
          final cancelTrigger = SshPromptCancelTrigger();
          final round2LateCompleter = Completer<List<String>?>();
          var dismissedPrompt = false;
          var cancelledFlag = false;

          final session2 = RealSshPersistentSession();
          final closedBefore = server.closedSocketCount;
          final recordedBefore = server.recordedChallengeResponses.length;

          final connectFuture2 = session2.connectWithConfig(
            host: '127.0.0.1',
            username: 'root',
            password: '',
            port: server.port,
            connectTimeout: const Duration(seconds: 3),
            isCancelled: () => cancelledFlag,
            authOptions: SshAuthOptions(
              authMethod: SshAuthMethod.keyboardInteractive,
              isForegroundInteractive: true,
              cancelSignal: cancelTrigger,
              onCancelPendingPrompts: () => dismissedPrompt = true,
              onKeyboardInteractive: (req) async {
                if (req.name == 'Factor 1') return const ['111222'];
                return round2LateCompleter.future;
              },
            ),
          );

          // Wait until Round 2 challenge has reached client handler
          while (server.recordedChallengeResponses.length == recordedBefore) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));

          // Fire external cancellation (simulating route dispose / router change)
          cancelledFlag = true;
          cancelTrigger.cancel();

          final resExtCancel = await connectFuture2;
          expect(resExtCancel.status, SshSessionStatus.disconnected);
          expect(dismissedPrompt, isTrue);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(server.closedSocketCount, greaterThan(closedBefore));

          // Now resolve late retired callback AFTER abort -> must be ignored cleanly
          final countAfterAbort = server.recordedChallengeResponses.length;
          round2LateCompleter.complete(const ['9988']);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(server.recordedChallengeResponses.length, countAfterAbort);
          expect(cancelCalledCount, greaterThanOrEqualTo(1));
          cancelTrigger.dispose();
        },
      );

      test(
        'new connection accepts a rotated server host key automatically without approval',
        () async {
          final server = await LoopbackSshServer.start(hostKey: hostKey1);
          server.allowPassword = true;
          server.expectedPassword = 'secret_password';
          addTearDown(() => server.close());

          final ssh = RealSshService();
          final session = RealSshPersistentSession();

          // Connection 1 with original host key (hostKey1)
          final res1 = await ssh.executeCommandWithAuth(
            host: '127.0.0.1',
            username: 'root',
            password: 'secret_password',
            command: 'uname -a',
            port: server.port,
            timeout: const Duration(seconds: 3),
          );
          expect(res1.success, isTrue);

          final conn1 = await session.connectWithConfig(
            host: '127.0.0.1',
            username: 'root',
            password: 'secret_password',
            port: server.port,
            connectTimeout: const Duration(seconds: 3),
          );
          expect(conn1.status, SshSessionStatus.connected);
          await session.disconnect();

          // Rotate server host key to completely distinct hostKey2
          expect(
            hostKey2.toPublicKey().encode(),
            isNot(equals(hostKey1.toPublicKey().encode())),
          );
          server.hostKey = hostKey2;

          // New connections succeed seamlessly against rotated host key without prompt/pinning
          final res2 = await ssh.executeCommandWithAuth(
            host: '127.0.0.1',
            username: 'root',
            password: 'secret_password',
            command: 'id -u -n',
            port: server.port,
            timeout: const Duration(seconds: 3),
          );
          expect(res2.success, isTrue);
          expect(res2.stdout.trim(), 'root');

          final conn2 = await session.connectWithConfig(
            host: '127.0.0.1',
            username: 'root',
            password: 'secret_password',
            port: server.port,
            connectTimeout: const Duration(seconds: 3),
          );
          expect(conn2.status, SshSessionStatus.connected);
          await session.disconnect();
        },
      );
    },
  );
}
