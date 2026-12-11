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
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/modules/diagnostics/controllers/speed_test_controller.dart';
import 'package:yet_another_luci_app/modules/diagnostics/models/speed_test_models.dart';
import 'package:yet_another_luci_app/modules/diagnostics/services/speed_test_service.dart';
import 'package:yet_another_luci_app/modules/diagnostics/widgets/speed_test_view.dart';
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import 'package:yet_another_luci_app/screens/dashboard_screen.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/auth_service.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_auth_service.dart';
import 'package:yet_another_luci_app/services/mock_ssh_service.dart';
import 'package:yet_another_luci_app/services/ssh_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/utils/ssh_target_helper.dart';
import 'package:yet_another_luci_app/widgets/rpc_permissions_dialog.dart';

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

class _MutableTestAuthService extends MockAuthService {
  String? currentToken;
  bool authenticated;
  int autoLoginCalls = 0;
  final List<bool> autoLoginForceFlags = [];
  int loginCalls = 0;
  bool failLogin = false;
  final List<String?> tokenUpdates = [];
  Future<bool> Function({
    String? ipAddress,
    String? username,
    String? password,
    bool? useHttps,
    required bool force,
    required int attempt,
  })?
  onTryAutoLogin;

  _MutableTestAuthService({this.currentToken = 'initial_sid'})
    : authenticated = true;

  @override
  String? get sysauth => currentToken;

  @override
  bool get isAuthenticated => authenticated;

  @override
  void updateSessionToken(String? token) {
    tokenUpdates.add(token);
    currentToken = token;
  }

  @override
  Future<void> login(
    String ipAddress,
    String username,
    String password,
    bool useHttps, {
    BuildContext? context,
  }) async {
    loginCalls++;
    if (failLogin) {
      authenticated = false;
      currentToken = null;
      return;
    }
    authenticated = true;
    currentToken = 'logged_in_sid_$loginCalls';
  }

  @override
  Future<bool> tryAutoLogin(
    String? ipAddress,
    String? username,
    String? password,
    bool? useHttps, {
    bool force = false,
    BuildContext? context,
  }) async {
    autoLoginCalls++;
    autoLoginForceFlags.add(force);
    if (onTryAutoLogin != null) {
      return onTryAutoLogin!(
        ipAddress: ipAddress,
        username: username,
        password: password,
        useHttps: useHttps,
        force: force,
        attempt: autoLoginCalls,
      );
    }
    currentToken = 'renewed_sid_$autoLoginCalls';
    authenticated = true;
    return true;
  }

  @override
  Future<void> logout() async {
    currentToken = null;
    authenticated = false;
  }
}

class _RecordedRpcCall {
  final String object;
  final String method;
  final Map<String, dynamic>? params;
  final String sysauth;

  const _RecordedRpcCall({
    required this.object,
    required this.method,
    required this.params,
    required this.sysauth,
  });
}

class _ScriptedSpyRealApiService extends RealApiService {
  final List<_RecordedRpcCall> recordedCalls = [];
  final List<({String ipAddress, String username, String password})> authCalls =
      [];
  int autoFixCalls = 0;
  int authAttempts = 0;
  bool autoFixShouldSucceed = false;
  Future<dynamic> Function(_RecordedRpcCall call)? onCall;
  Future<AuthResult> Function(int attempt)? onAuthenticate;

  @override
  Future<AuthResult> authenticate(
    String ipAddress,
    String username,
    String password,
    bool useHttps,
  ) async {
    authAttempts++;
    authCalls.add((
      ipAddress: ipAddress,
      username: username,
      password: password,
    ));
    if (onAuthenticate != null) {
      return onAuthenticate!(authAttempts);
    }
    return const AuthResult(status: AuthStatus.success, token: 'sid_reauth_ok');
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
    final rec = _RecordedRpcCall(
      object: object,
      method: method,
      params: params,
      sysauth: sysauth,
    );
    recordedCalls.add(rec);
    if (onCall != null) {
      return onCall!(rec);
    }
    return null;
  }

  @override
  Future<dynamic> callWithContext(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
    bool isRetry = false,
  }) => call(
    ipAddress,
    sysauth,
    useHttps,
    object: object,
    method: method,
    params: params,
  );

  @override
  Future<bool> autoFixPermissions(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    autoFixCalls++;
    return autoFixShouldSucceed;
  }

  Future<List<String>> fetchPackageNames(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async => <String>[];
}

class _SpySshService implements ISshAuthCapableService {
  int executeCalls = 0;
  final List<({String host, String username, int port, String command})>
  invocations = [];
  Future<SshCommandResult> Function({
    required String host,
    required String username,
    required String password,
    required String command,
    required int port,
    required Duration timeout,
    required int attempt,
  })?
  handler;

  @override
  Future<SshCommandResult> executeCommandWithAuth({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
    SshAuthOptions authOptions = const SshAuthOptions.password(),
  }) => executeCommand(
    host: host,
    username: username,
    password: password,
    command: command,
    port: port,
    timeout: timeout,
  );

  @override
  Future<SshCommandResult> executeCommand({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    executeCalls++;
    invocations.add((
      host: host,
      username: username,
      port: port,
      command: command,
    ));
    if (handler != null) {
      return handler!(
        host: host,
        username: username,
        password: password,
        command: command,
        port: port,
        timeout: timeout,
        attempt: executeCalls,
      );
    }
    return const SshCommandResult(
      exitCode: 0,
      stdout: 'YALA_PERMISSIONS_OK\n',
      stderr: '',
      success: true,
    );
  }
}

class _PermissionDeniedSpeedTestService implements ISpeedTestService {
  final StreamController<SpeedTestProgress> _controller =
      StreamController<SpeedTestProgress>.broadcast();

  @override
  Stream<SpeedTestProgress> get progressStream => _controller.stream;

  @override
  void cancel() {}

  @override
  Future<String> detectTransportType() async => 'Router WAN';

  @override
  Future<SpeedTestResult> runTest({
    int downloadByteTarget = 15000000,
    int uploadByteTarget = 4000000,
    int latencyProbes = 5,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    return SpeedTestResult(
      stage: SpeedTestStage.failed,
      isPermissionDenied: true,
      errorMessage: 'RPC execution permission denied on runtime /bin/sh probe',
      timestamp: DateTime.now(),
    );
  }

  @override
  Future<SpeedTestResult> runRouterSpeedTest({
    required IApiService api,
    required String routerIp,
    required String sysauth,
    bool useHttps = false,
    String? wanInterface,
    Duration timeout = const Duration(seconds: 30),
    RouterCapabilities? capabilities,
  }) => runTest(timeout: timeout);

  void dispose() {
    _controller.close();
  }
}

Map<String, dynamic> _fullSessionAccessResult({
  bool includeFileMap = true,
  List<String>? fileExecMethods,
  bool includeYalaGroup = true,
  bool includeCurlOnly = false,
}) {
  final ubusMap = <String, dynamic>{
    'session': ['access', 'login'],
    'system': ['info', 'board'],
    'uci': ['get', 'set', 'commit', 'changes'],
    'file': fileExecMethods ?? ['exec', 'read', 'stat', 'write', 'list'],
    'luci-rpc': ['getNetworkDevices', 'getHostHints', 'getWirelessDevices'],
    'iwinfo': ['devices', 'info', 'assoclist'],
    'network.interface': ['dump'],
    'service': ['list'],
    'rc': ['list'],
    if (includeYalaGroup)
      'uci-group': ['read'], // namespace marker, ACL group checked in acl map
  };

  final fileMap = <String, dynamic>{};
  if (includeFileMap) {
    if (includeCurlOnly) {
      fileMap['/usr/bin/curl'] = ['exec'];
    } else {
      fileMap['/bin/sh'] = ['exec'];
      fileMap['/usr/bin/curl'] = ['exec'];
    }
  }

  return <String, dynamic>{
    'ubus': ubusMap,
    'uci': {
      '*': ['read', 'write'],
    },
    'file': fileMap,
    if (includeYalaGroup)
      'access-group': {
        'yet-another-luci-app': ['read', 'write'],
      },
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final appState = AppState.instance;

  void setTestRouter(model.Router? router) {
    appState.setSelectedRouterForTesting(router);
    appState.routerService?.setSelectedRouterInMemory(router);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await appState.initializationFuture;
    await appState.setReviewerMode(false);
    setTestRouter(null);
    appState.setCapabilitiesForTesting(null);
    appState.setDashboardDataForTesting(null);
    final api = RealApiService();
    appState.setApiServiceForTesting(api);
    appState.setAuthServiceForTesting(RealAuthService(api));
    appState.setSshServiceForTesting(RealSshService());
  });

  tearDown(() async {
    await appState.setReviewerMode(false);
    setTestRouter(null);
    appState.setCapabilitiesForTesting(null);
    appState.setDashboardDataForTesting(null);
    final api = RealApiService();
    appState.setApiServiceForTesting(api);
    appState.setAuthServiceForTesting(RealAuthService(api));
    appState.setSshServiceForTesting(RealSshService());
  });

  group('SshTargetHelper', () {
    test('extractHost normalizes IPv4, host:port, URLs, and IPv6 literals', () {
      expect(SshTargetHelper.extractHost('10.0.0.100'), '10.0.0.100');
      expect(SshTargetHelper.extractHost('10.0.0.100:80'), '10.0.0.100');
      expect(SshTargetHelper.extractHost('192.168.1.1:8080'), '192.168.1.1');
      expect(
        SshTargetHelper.extractHost('https://10.0.0.100:8443/cgi-bin/luci'),
        '10.0.0.100',
      );
      expect(
        SshTargetHelper.extractHost('http://myrouter.lan:8080/ubus'),
        'myrouter.lan',
      );
      expect(SshTargetHelper.extractHost('[fd00::1]:8443'), 'fd00::1');
      expect(SshTargetHelper.extractHost('fd00::1'), 'fd00::1');
      expect(SshTargetHelper.extractHost('   '), '');
    });

    test(
      'inspectDropbearConfig prefers enabled LAN instance and extracts auth',
      () {
        final cfg = SshTargetHelper.inspectDropbearConfig([
          0,
          {
            'values': {
              'cfgwan': {
                '.type': 'dropbear',
                'enable': '0',
                'Port': '2200',
                'Interface': 'wan',
                'PasswordAuth': 'off',
              },
              'cfglan': {
                '.type': 'dropbear',
                'enable': '1',
                'Port': '2222',
                'Interface': 'lan',
                'PasswordAuth': 'on',
                'RootPasswordAuth': 'on',
              },
            },
          },
        ]);

        expect(cfg.configFound, isTrue);
        expect(cfg.isExplicitlyDisabled, isFalse);
        expect(cfg.port, 2222);
        expect(cfg.allowsPasswordLoginFor('root'), isTrue);
        expect(cfg.allowsPasswordLoginFor('admin'), isTrue);
      },
    );

    test(
      'inspectDropbearConfig detects disabled Dropbear and disabled PasswordAuth/RootPasswordAuth',
      () {
        final disabledCfg = SshTargetHelper.inspectDropbearConfig({
          'values': {
            'cfg0': {'.type': 'dropbear', 'enable': '0', 'Port': '22'},
          },
        });
        expect(disabledCfg.isExplicitlyDisabled, isTrue);

        final rootDisabled = SshTargetHelper.inspectDropbearConfig({
          'values': {
            'cfg0': {
              '.type': 'dropbear',
              'enable': '1',
              'Port': '2222',
              'PasswordAuth': '1',
              'RootPasswordAuth': '0',
            },
          },
        });
        expect(rootDisabled.port, 2222);
        expect(rootDisabled.allowsPasswordLoginFor('root'), isFalse);
        expect(rootDisabled.allowsPasswordLoginFor('nightcode'), isTrue);

        final passDisabled = SshTargetHelper.inspectDropbearConfig({
          'values': {
            'cfg0': {'.type': 'dropbear', 'PasswordAuth': 'off'},
          },
        });
        expect(passDisabled.allowsPasswordLoginFor('nightcode'), isFalse);

        final fallbackCfg = SshTargetHelper.inspectDropbearConfig(null);
        expect(fallbackCfg.configFound, isFalse);
        expect(fallbackCfg.port, 22);
        expect(fallbackCfg.allowsPasswordLoginFor('root'), isTrue);
      },
    );
  });

  group('RouterCapabilities v2 verification & backwards compatibility', () {
    test(
      'schemaVersion defaults to 1 on legacy JSON and 2 on current objects',
      () {
        final legacy = RouterCapabilities.fromJson({
          'routerId': 'r1',
          'ubusObjects': ['system', 'uci', 'file', 'luci-rpc'],
          'ubusMethods': {
            'file': ['exec'],
          },
          'probedAt': DateTime.now().toIso8601String(),
        });
        expect(legacy.schemaVersion, 1);

        final current = RouterCapabilities.mock();
        expect(current.schemaVersion, RouterCapabilities.currentSchemaVersion);
        expect(current.isRpcVerified, isTrue);

        final roundTripped = RouterCapabilities.fromJson(current.toJson());
        expect(
          roundTripped.schemaVersion,
          RouterCapabilities.currentSchemaVersion,
        );
        expect(roundTripped.shellExecProbed, isTrue);
        expect(roundTripped.shellExecAllowed, isTrue);
        expect(roundTripped.hasYalaAclGroup, isTrue);
        expect(roundTripped.isRpcVerified, isTrue);
      },
    );

    test(
      'isRpcVerified rejects probeFailed, empty ubusObjects, denied shell probe, and curl-only ACL',
      () {
        final now = DateTime.now();
        const baseMethods = {
          'file': ['exec'],
          'luci-rpc': ['getNetworkDevices'],
        };

        final probeFailedCaps = RouterCapabilities(
          routerId: 'r1',
          ubusObjects: {'system', 'uci', 'file', 'luci-rpc'},
          ubusMethods: baseMethods,
          filePermissions: {
            '/bin/sh': ['exec'],
          },
          probedAt: now,
          probeFailed: true,
          shellExecProbed: true,
          shellExecAllowed: true,
        );
        expect(probeFailedCaps.isRpcVerified, isFalse);

        final emptyUbusCaps = RouterCapabilities(
          routerId: 'r1',
          ubusObjects: const {},
          ubusMethods: const {},
          filePermissions: {
            '/bin/sh': ['exec'],
          },
          probedAt: now,
          shellExecProbed: true,
          shellExecAllowed: true,
        );
        expect(emptyUbusCaps.isRpcVerified, isFalse);

        final shellDeniedCaps = RouterCapabilities(
          routerId: 'r1',
          ubusObjects: {'system', 'uci', 'file', 'luci-rpc'},
          ubusMethods: baseMethods,
          filePermissions: {
            '/bin/sh': ['exec'],
          },
          probedAt: now,
          shellExecProbed: true,
          shellExecAllowed: false,
        );
        expect(shellDeniedCaps.isRpcVerified, isFalse);

        final curlOnlyCaps = RouterCapabilities(
          routerId: 'r1',
          ubusObjects: {'system', 'uci', 'file', 'luci-rpc'},
          ubusMethods: baseMethods,
          filePermissions: {
            '/usr/bin/curl': ['exec'],
          },
          probedAt: now,
        );
        expect(curlOnlyCaps.hasShellExec, isFalse);
        expect(curlOnlyCaps.isRpcVerified, isFalse);

        final validCaps = curlOnlyCaps.copyWith(
          filePermissions: {
            '/bin/sh': ['exec'],
            '/usr/bin/curl': ['exec'],
          },
          shellExecProbed: true,
          shellExecAllowed: true,
        );
        expect(validCaps.hasShellExec, isTrue);
        expect(validCaps.isRpcVerified, isTrue);
      },
    );
  });

  group('RealApiService permissions script & HTTP retry hardening', () {
    test(
      'getPermissionsFixScript supports apk/opkg, write validation, and deferred restart',
      () {
        final sshScript = ApiService.getPermissionsFixScript();
        expect(sshScript, contains('apk info -e'));
        expect(sshScript, contains('opkg list-installed'));
        expect(sshScript, contains('YALA_ACL_WRITE_FAILED'));
        expect(
          sshScript,
          contains('/usr/share/rpcd/acl.d/yet-another-luci-app.json'),
        );
        expect(sshScript, contains('/etc/init.d/rpcd restart'));
        expect(sshScript, isNot(contains("trap '' HUP")));

        final deferredScript = ApiService.getPermissionsFixScript(
          deferRpcdRestart: true,
        );
        expect(deferredScript, contains("trap '' HUP"));
        expect(deferredScript, contains('sleep 1'));
        expect(deferredScript, contains('/etc/init.d/rpcd restart'));
      },
    );

    test(
      'isExpectedServiceDisconnect includes rpcd on socket disconnects but not receive timeouts',
      () {
        final api = RealApiService();
        final req = RequestOptions(path: '/ubus');
        expect(
          api.isExpectedServiceDisconnect(
            'rpcd',
            DioException(
              requestOptions: req,
              type: DioExceptionType.connectionError,
            ),
          ),
          isTrue,
        );
        expect(
          api.isExpectedServiceDisconnect(
            'rpcd',
            DioException(
              requestOptions: req,
              type: DioExceptionType.receiveTimeout,
            ),
          ),
          isFalse,
        );
        expect(
          api.isExpectedServiceDisconnect(
            'rpcd',
            Exception('SocketException: Connection reset by peer'),
          ),
          isTrue,
        );
      },
    );

    test(
      'autoFixPermissions uses 90s timeout and skips legacy args retry on [6]',
      () async {
        final seenPayloads = <Map<String, dynamic>>[];
        final seenTimeouts = <Duration?>[];

        final api = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              seenTimeouts.add(options.receiveTimeout);
              final body =
                  jsonDecode(options.data as String) as Map<String, dynamic>;
              seenPayloads.add(body);
              return ResponseBody.fromString(
                jsonEncode({
                  'jsonrpc': '2.0',
                  'id': body['id'],
                  'result': [6], // Permission denied by rpcd
                }),
                200,
                headers: {
                  Headers.contentTypeHeader: [Headers.jsonContentType],
                },
              );
            });
            return dio;
          },
        );

        final result = await api.autoFixPermissions(
          '10.0.0.100',
          'sid_1',
          false,
        );
        expect(result, isFalse);
        expect(seenPayloads.length, 1);
        expect(seenTimeouts.single, const Duration(seconds: 90));
        final rpcArgs =
            (seenPayloads.single['params'] as List)[3] as Map<String, dynamic>;
        expect(rpcArgs.containsKey('params'), isTrue);
        expect(rpcArgs.containsKey('args'), isFalse);
      },
    );

    test(
      'autoFixPermissions sends deferred restart script on HTTP success',
      () async {
        final seenCommands = <String>[];

        final api = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              final body =
                  jsonDecode(options.data as String) as Map<String, dynamic>;
              final rpcArgs =
                  (body['params'] as List)[3] as Map<String, dynamic>;
              final paramsList = rpcArgs['params'] as List;
              seenCommands.add(paramsList[1].toString());
              return ResponseBody.fromString(
                jsonEncode({
                  'jsonrpc': '2.0',
                  'id': body['id'],
                  'result': [
                    0,
                    {'code': 0, 'stdout': 'YALA_PERMISSIONS_OK\n'},
                  ],
                }),
                200,
                headers: {
                  Headers.contentTypeHeader: [Headers.jsonContentType],
                },
              );
            });
            return dio;
          },
        );

        final result = await api.autoFixPermissions(
          '10.0.0.100',
          'sid_1',
          false,
        );
        expect(result, isTrue);
        expect(seenCommands.single, contains("trap '' HUP"));
      },
    );
  });

  group('DashboardController probing, schema cache & session freshness', () {
    model.Router makeRouter({String ip = '10.0.0.100'}) => model.Router(
      id: 'router_100',
      ipAddress: ip,
      username: 'root',
      password: 'secret',
      useHttps: false,
      lastKnownHostname: 'OpenWrt',
    );

    test(
      'empty data[file] triggers live /bin/sh probe; [6] fails verification and skips 24h cache',
      () async {
        final router = makeRouter();
        final auth = _MutableTestAuthService(currentToken: 'sid_abc');
        final api = _ScriptedSpyRealApiService();
        var shellProbeCode = 6;

        api.onCall = (call) async {
          if (call.object == 'session' && call.method == 'access') {
            return [
              0,
              _fullSessionAccessResult(
                includeFileMap: false,
                fileExecMethods: ['exec'],
              ),
            ];
          }
          if (call.object == 'file' && call.method == 'exec') {
            final cmd = call.params?['command']?.toString();
            if (cmd == '/bin/sh') {
              return shellProbeCode == 0
                  ? [
                      0,
                      {'code': 0, 'stdout': 'ok\n'},
                    ]
                  : [shellProbeCode];
            }
            return [
              0,
              {'code': 0, 'stdout': ''},
            ];
          }
          if (call.object == 'uci' && call.method == 'get') {
            return [
              0,
              {'values': {}},
            ];
          }
          if (call.object == 'system') {
            return [
              0,
              {
                'release': {'version': '25.12.6'},
                'board_name': 'ea8300',
              },
            ];
          }
          return [0, {}];
        };

        setTestRouter(router);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);

        final deniedCaps = await appState.probeRouterCapabilities(
          forceRefresh: true,
        );
        expect(deniedCaps.shellExecProbed, isTrue);
        expect(deniedCaps.shellExecAllowed, isFalse);
        expect(deniedCaps.hasShellExec, isFalse);
        expect(deniedCaps.isRpcVerified, isFalse);

        // Should NOT be persisted into SecureStorage when unverified
        final rawCached = await const FlutterSecureStorage().read(
          key: 'router_capabilities_${router.id}',
        );
        expect(rawCached, isNull);

        // Now allow /bin/sh execution and verify probe flips to verified & caches
        shellProbeCode = 0;
        final okCaps = await appState.probeRouterCapabilities(
          forceRefresh: true,
        );
        expect(okCaps.shellExecProbed, isTrue);
        expect(okCaps.shellExecAllowed, isTrue);
        expect(okCaps.hasShellExec, isTrue);
        expect(okCaps.isRpcVerified, isTrue);
        expect(okCaps.schemaVersion, RouterCapabilities.currentSchemaVersion);

        final persisted = await const FlutterSecureStorage().read(
          key: 'router_capabilities_${router.id}',
        );
        expect(persisted, isNotNull);

        // invalidateCapabilitiesCache clears both memory & storage
        await appState.invalidateCapabilitiesCache(routerId: router.id);
        final afterInvalidate = await const FlutterSecureStorage().read(
          key: 'router_capabilities_${router.id}',
        );
        expect(afterInvalidate, isNull);
      },
    );

    test(
      'legacy schemaVersion 1 cache is ignored and fresh probe uses renewed auth token',
      () async {
        final router = makeRouter();
        final legacyCaps = RouterCapabilities(
          schemaVersion: 1,
          routerId: router.id,
          ubusObjects: {'system', 'uci', 'file', 'luci-rpc'},
          ubusMethods: {
            'file': ['exec'],
            'luci-rpc': ['getNetworkDevices'],
          },
          filePermissions: {
            '/bin/sh': ['exec'],
          },
          probedAt: DateTime.now(),
        );
        await const FlutterSecureStorage().write(
          key: 'router_capabilities_${router.id}',
          value: jsonEncode(legacyCaps.toJson()),
        );

        final auth = _MutableTestAuthService(currentToken: 'sid_first');
        final api = _ScriptedSpyRealApiService();
        api.onCall = (call) async {
          if (call.object == 'session' && call.method == 'access') {
            return [0, _fullSessionAccessResult()];
          }
          if (call.object == 'file' && call.method == 'exec') {
            return [
              0,
              {'code': 0, 'stdout': 'ok\n'},
            ];
          }
          if (call.object == 'uci' && call.method == 'get') {
            return [
              0,
              {'values': {}},
            ];
          }
          if (call.object == 'system') {
            return [
              0,
              {
                'release': {'version': '25.12.6'},
              },
            ];
          }
          return [0, {}];
        };

        setTestRouter(router);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);

        final fresh1 = await appState.probeRouterCapabilities();
        expect(fresh1.schemaVersion, RouterCapabilities.currentSchemaVersion);
        expect(api.recordedCalls.any((c) => c.sysauth == 'sid_first'), isTrue);

        // Update auth token and verify forced probe uses the live renewed token
        auth.updateSessionToken('sid_renewed_live');
        api.recordedCalls.clear();
        await appState.probeRouterCapabilities(forceRefresh: true);
        expect(api.recordedCalls, isNotEmpty);
        expect(
          api.recordedCalls.every((c) => c.sysauth == 'sid_renewed_live'),
          isTrue,
        );
      },
    );

    test(
      'total RPC outage sets probeFailed=true and isRpcVerified=false',
      () async {
        final router = makeRouter();
        final auth = _MutableTestAuthService(currentToken: 'sid_outage');
        final api = _ScriptedSpyRealApiService();
        api.onCall = (call) async => throw Exception('Connection timed out');

        setTestRouter(router);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);

        final caps = await appState.probeRouterCapabilities(forceRefresh: true);
        expect(caps.probeFailed, isTrue);
        expect(caps.ubusObjects, isEmpty);
        expect(caps.isRpcVerified, isFalse);
      },
    );
  });

  group('AppState.autoFixPermissionsDetailed orchestration & edge cases', () {
    model.Router makeRouter({
      String ip = '10.0.0.100:80',
      String password = 'secret',
    }) => model.Router(
      id: 'router_100',
      ipAddress: ip,
      username: 'root',
      password: password,
      useHttps: false,
      lastKnownHostname: 'OpenWrt',
    );

    test(
      'forceRepair bypasses partial ACL without YALA group and runs SSH fallback with custom Dropbear port & respawn poll',
      () async {
        final router = makeRouter(ip: '10.0.0.100:80');
        final auth = _MutableTestAuthService(currentToken: 'sid_old');
        final ssh = _SpySshService();
        final api = _ScriptedSpyRealApiService();
        var aclFixed = false;
        var accessPollsAfterRestart = 0;

        // First auth poll after rpcd restart hits transient failure before rpcd finishes respawning
        api.onAuthenticate = (attempt) async {
          if (attempt == 1) {
            return const AuthResult(status: AuthStatus.unreachable);
          }
          return const AuthResult(
            status: AuthStatus.success,
            token: 'sid_fresh_after_rpcd',
          );
        };

        api.onCall = (call) async {
          if (call.object == 'uci' &&
              call.method == 'get' &&
              call.params?['config'] == 'dropbear') {
            return [
              0,
              {
                'values': {
                  'cfg0': {'.type': 'dropbear', 'enable': '1', 'Port': '2222'},
                },
              },
            ];
          }
          if (call.object == 'uci' && call.method == 'get') {
            return [
              0,
              {'values': {}},
            ];
          }
          if (call.object == 'session' && call.method == 'access') {
            if (aclFixed) {
              accessPollsAfterRestart++;
              if (accessPollsAfterRestart == 1) {
                return [
                  -32000,
                ]; // rpcd / ubusd still registering ACLs right after restart
              }
            }
            return [0, _fullSessionAccessResult(includeYalaGroup: aclFixed)];
          }
          if (call.object == 'file' && call.method == 'exec') {
            return [
              0,
              {'code': 0, 'stdout': 'ok\n'},
            ];
          }
          if (call.object == 'system') {
            return [
              0,
              {
                'release': {'version': '25.12.6'},
              },
            ];
          }
          return [0, {}];
        };

        ssh.handler =
            ({
              required String host,
              required String username,
              required String password,
              required String command,
              required int port,
              required Duration timeout,
              required int attempt,
            }) async {
              expect(host, '10.0.0.100'); // normalized from 10.0.0.100:80
              expect(port, 2222); // from UCI dropbear config
              expect(timeout, const Duration(seconds: 90));
              aclFixed = true;
              return const SshCommandResult(
                exitCode: 0,
                stdout: 'YALA_PERMISSIONS_OK\n',
                stderr: '',
                success: true,
              );
            };

        setTestRouter(router);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);
        appState.setSshServiceForTesting(ssh);
        api.autoFixShouldSucceed = false; // HTTP RPC restricted

        final result = await appState.autoFixPermissionsDetailed(
          forceRepair: false,
        );

        expect(result.success, isTrue);
        expect(result.method, RpcRepairMethod.sshFallback);
        expect(result.sshPort, 2222);
        expect(ssh.executeCalls, 1);
        expect(api.authAttempts, greaterThanOrEqualTo(2));
        expect(appState.sysauth, 'sid_fresh_after_rpcd');
        expect(appState.capabilities?.isRpcVerified, isTrue);
        expect(appState.capabilities?.hasYalaAclGroup, isTrue);
      },
    );

    test(
      'forceRepair=true runs even when existing capabilities report isRpcVerified & hasYalaAclGroup',
      () async {
        final router = makeRouter(ip: '10.0.0.100');
        final auth = _MutableTestAuthService(currentToken: 'sid_1');
        final api = _ScriptedSpyRealApiService()..autoFixShouldSucceed = true;
        api.onCall = (call) async {
          if (call.object == 'session' && call.method == 'access') {
            return [0, _fullSessionAccessResult(includeYalaGroup: true)];
          }
          if (call.object == 'file' && call.method == 'exec') {
            return [
              0,
              {'code': 0, 'stdout': 'ok\n'},
            ];
          }
          return [
            0,
            {'values': {}},
          ];
        };

        setTestRouter(router);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);
        appState.setCapabilitiesForTesting(
          RouterCapabilities.mock().copyWith(routerId: router.id),
        );

        final result = await appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        expect(result.success, isTrue);
        expect(result.method, RpcRepairMethod.httpRpc);
        expect(api.autoFixCalls, 1);
      },
    );

    test(
      'returns postRepairVerificationFailed when SSH script runs but /bin/sh still denied afterward',
      () async {
        final router = makeRouter(ip: '10.0.0.100');
        final auth = _MutableTestAuthService(currentToken: 'sid_1');
        final ssh = _SpySshService();
        final api = _ScriptedSpyRealApiService()..autoFixShouldSucceed = false;
        api.onCall = (call) async {
          if (call.object == 'uci' && call.method == 'get') {
            return [
              0,
              {'values': {}},
            ];
          }
          if (call.object == 'session' && call.method == 'access') {
            return [
              0,
              _fullSessionAccessResult(
                includeFileMap: false,
                fileExecMethods: ['exec'],
              ),
            ];
          }
          if (call.object == 'file' && call.method == 'exec') {
            return [6]; // Still denied after repair
          }
          return [0, {}];
        };

        setTestRouter(router);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);
        appState.setSshServiceForTesting(ssh);

        final result = await appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        expect(result.success, isFalse);
        expect(
          result.failureReason,
          RpcRepairFailureReason.postRepairVerificationFailed,
        );
        expect(ssh.executeCalls, 1);
      },
    );

    test(
      'classifies failure modes: noRouter, missingPassword, sshDisabled, sshPasswordAuthDisabled, aclWriteFailed, and SSH transport errors',
      () async {
        // 1. noRouter
        final noRouterRes = await appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        expect(noRouterRes.success, isFalse);
        expect(noRouterRes.failureReason, RpcRepairFailureReason.noRouter);

        // Setup base router & restricted HTTP API
        final routerNoPass = makeRouter(ip: '10.0.0.100', password: '');
        final auth = _MutableTestAuthService(currentToken: 'sid_1');
        final api = _ScriptedSpyRealApiService()..autoFixShouldSucceed = false;
        setTestRouter(routerNoPass);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);
        appState.setSshServiceForTesting(MockSshService());

        // 2. Dropbear explicitly disabled
        api.onCall = (call) async {
          if (call.object == 'uci' &&
              call.method == 'get' &&
              call.params?['config'] == 'dropbear') {
            return [
              0,
              {
                'values': {
                  'cfg0': {'.type': 'dropbear', 'enable': '0', 'Port': '22'},
                },
              },
            ];
          }
          return [0, {}];
        };
        final disabledRes = await appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        expect(disabledRes.failureReason, RpcRepairFailureReason.sshDisabled);

        // 3. Password auth disabled for root
        api.onCall = (call) async {
          if (call.object == 'uci' &&
              call.method == 'get' &&
              call.params?['config'] == 'dropbear') {
            return [
              0,
              {
                'values': {
                  'cfg0': {
                    '.type': 'dropbear',
                    'enable': '1',
                    'Port': '22',
                    'RootPasswordAuth': '0',
                  },
                },
              },
            ];
          }
          return [0, {}];
        };
        final rootAuthOffRes = await appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        expect(
          rootAuthOffRes.failureReason,
          RpcRepairFailureReason.sshPasswordAuthDisabled,
        );

        // 4. missingPassword when Dropbear allows password login
        api.onCall = (call) async => [
          0,
          {'values': {}},
        ];
        final missingPassRes = await appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        expect(
          missingPassRes.failureReason,
          RpcRepairFailureReason.missingPassword,
        );

        // 5. Router with password + SSH transport/script error variants
        setTestRouter(makeRouter(ip: '10.0.0.100'));

        appState.setSshServiceForTesting(
          _SpySshService()
            ..handler =
                ({
                  required host,
                  required username,
                  required password,
                  required command,
                  required port,
                  required timeout,
                  required attempt,
                }) async => const SshCommandResult(
                  exitCode: 1,
                  stdout: '',
                  stderr: 'YALA_ACL_WRITE_FAILED: read-only fs',
                  success: false,
                ),
        );
        expect(
          (await appState.autoFixPermissionsDetailed(
            forceRepair: true,
          )).failureReason,
          RpcRepairFailureReason.aclWriteFailed,
        );

        appState.setSshServiceForTesting(
          _SpySshService()
            ..handler =
                ({
                  required host,
                  required username,
                  required password,
                  required command,
                  required port,
                  required timeout,
                  required attempt,
                }) async => const SshCommandResult(
                  exitCode: -1,
                  stdout: '',
                  stderr: '',
                  success: false,
                  errorType: SshTransportErrorType.authenticationFailed,
                  errorMessage: 'Auth failed',
                ),
        );
        expect(
          (await appState.autoFixPermissionsDetailed(
            forceRepair: true,
          )).failureReason,
          RpcRepairFailureReason.sshAuthFailed,
        );

        appState.setSshServiceForTesting(
          _SpySshService()
            ..handler =
                ({
                  required host,
                  required username,
                  required password,
                  required command,
                  required port,
                  required timeout,
                  required attempt,
                }) async => const SshCommandResult(
                  exitCode: -1,
                  stdout: '',
                  stderr: '',
                  success: false,
                  errorType: SshTransportErrorType.permissionDenied,
                  errorMessage: 'EPERM',
                ),
        );
        expect(
          (await appState.autoFixPermissionsDetailed(
            forceRepair: true,
          )).failureReason,
          RpcRepairFailureReason.localNetworkPermissionBlocked,
        );

        appState.setSshServiceForTesting(
          _SpySshService()
            ..handler =
                ({
                  required host,
                  required username,
                  required password,
                  required command,
                  required port,
                  required timeout,
                  required attempt,
                }) async => const SshCommandResult(
                  exitCode: -1,
                  stdout: '',
                  stderr: '',
                  success: false,
                  errorType: SshTransportErrorType.connectionRefused,
                  errorMessage: 'Connection refused',
                ),
        );
        expect(
          (await appState.autoFixPermissionsDetailed(
            forceRepair: true,
          )).failureReason,
          RpcRepairFailureReason.sshConnectionRefused,
        );

        appState.setSshServiceForTesting(
          _SpySshService()
            ..handler =
                ({
                  required host,
                  required username,
                  required password,
                  required command,
                  required port,
                  required timeout,
                  required attempt,
                }) async => const SshCommandResult(
                  exitCode: -1,
                  stdout: '',
                  stderr: '',
                  success: false,
                  errorType: SshTransportErrorType.commandTimeout,
                  errorMessage: 'Timed out',
                ),
        );
        expect(
          (await appState.autoFixPermissionsDetailed(
            forceRepair: true,
          )).failureReason,
          RpcRepairFailureReason.sshTimedOut,
        );
      },
    );
  });

  group('UI Dialogs & Widgets', () {
    testWidgets(
      'DashboardScreen Manual Info opens RpcManualCommandBox with yet-another-luci-app ACL',
      (tester) async {
        final router = model.Router(
          id: 'r_dash',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'secret',
          useHttps: false,
        );
        setTestRouter(router);
        appState.setAuthServiceForTesting(_MutableTestAuthService());
        appState.setApiServiceForTesting(_ScriptedSpyRealApiService());
        appState.setCapabilitiesForTesting(
          RouterCapabilities(
            routerId: router.id,
            ubusObjects: {'system', 'uci'},
            probedAt: DateTime.now(),
          ),
        );
        appState.setDashboardDataForTesting({
          'system': {
            'uptime': 100,
            'memory': {'total': 100, 'free': 50},
          },
          'boardInfo': {'model': 'Linksys EA8300', 'hostname': 'OpenWrt'},
          'interfaces': <String, dynamic>{},
          'wireless': <String, dynamic>{},
          'clients': <Map<String, dynamic>>[],
        });

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: DashboardScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final manualBtn = find.text('Manual Info');
        expect(manualBtn, findsOneWidget);
        await tester.ensureVisible(manualBtn);
        await tester.tap(manualBtn);
        await tester.pumpAndSettle();

        expect(find.byType(RpcManualCommandBox), findsOneWidget);
        expect(find.textContaining('yet-another-luci-app.json'), findsWidgets);
      },
    );

    testWidgets(
      'SpeedTestView Open RPC Setup opens RpcPermissionsDialog in warning mode and clears error on repair',
      (tester) async {
        final router = model.Router(
          id: 'r_speed',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'secret',
          useHttps: false,
        );
        final auth = _MutableTestAuthService(currentToken: 'sid_1');
        final api = _ScriptedSpyRealApiService()..autoFixShouldSucceed = true;
        api.onCall = (call) async {
          if (call.object == 'session' && call.method == 'access') {
            return [0, _fullSessionAccessResult(includeYalaGroup: true)];
          }
          if (call.object == 'file' && call.method == 'exec') {
            return [
              0,
              {'code': 0, 'stdout': 'ok\n'},
            ];
          }
          return [
            0,
            {'values': {}},
          ];
        };

        setTestRouter(router);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);
        appState.setCapabilitiesForTesting(
          RouterCapabilities.mock().copyWith(routerId: router.id),
        );

        final deniedSpeedService = _PermissionDeniedSpeedTestService();

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              speedTestServiceProvider.overrideWithValue(deniedSpeedService),
            ],
            child: const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: SingleChildScrollView(child: SpeedTestView()),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Start Router Speed Test'));
        await tester.pumpAndSettle();

        expect(find.text('Open RPC Setup'), findsOneWidget);
        await tester.tap(find.text('Open RPC Setup'));
        await tester.pumpAndSettle();

        // Even though cached capabilities were complete, runtimePermissionDenied forces warning mode
        expect(find.byType(RpcPermissionsDialog), findsOneWidget);
        expect(find.text('Fix Automatically'), findsOneWidget);

        await tester.tap(find.text('Fix Automatically'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();

        expect(api.autoFixCalls, 1);
        expect(find.text('Open RPC Setup'), findsNothing);
      },
    );

    testWidgets(
      'RpcPermissionsDialog Re-verify / Repair invokes forceRepair=true instead of short-circuiting',
      (tester) async {
        final router = model.Router(
          id: 'r_dialog',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'secret',
          useHttps: false,
        );
        final auth = _MutableTestAuthService(currentToken: 'sid_1');
        final api = _ScriptedSpyRealApiService()..autoFixShouldSucceed = true;
        api.onCall = (call) async {
          if (call.object == 'session' && call.method == 'access') {
            return [0, _fullSessionAccessResult(includeYalaGroup: true)];
          }
          if (call.object == 'file' && call.method == 'exec') {
            return [
              0,
              {'code': 0, 'stdout': 'ok\n'},
            ];
          }
          return [
            0,
            {'values': {}},
          ];
        };

        setTestRouter(router);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);
        appState.setCapabilitiesForTesting(
          RouterCapabilities.mock().copyWith(routerId: router.id),
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Builder(
                builder: (ctx) => Scaffold(
                  body: TextButton(
                    onPressed: () => RpcPermissionsDialog.show(
                      ctx,
                      actionName: 'Router Diagnostics',
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(find.text('Re-verify / Repair'), findsOneWidget);
        await tester.tap(find.text('Re-verify / Repair'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();

        expect(api.autoFixCalls, 1);
      },
    );

    test(
      'switching A -> B -> A during RPC repair cannot join stale repair, discards late tokens/results, and never replays SSH',
      () async {
        const plainEdPem = '''-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNAAAAJCCEeJHghHi
RwAAAAtzc2gtZWQyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNA
AAAEAHTBETGbJscDqf6pHaYZsq66/ltg1g5XwwCjG6IozQiNyxU7PoNmd4rO47XPFnd0XO
SdrKy3O1//P2i/swA0U0AAAACXRlc3RAeWFsYQECAwQ=
-----END OPENSSH PRIVATE KEY-----''';

        final routerA = model.Router(
          id: 'router_a',
          ipAddress: '10.0.0.101',
          username: 'luci_user_a',
          password: 'luci_pass_a',
          useHttps: false,
          lastKnownHostname: 'RouterA',
        );
        final routerB = model.Router(
          id: 'router_b',
          ipAddress: '10.0.0.102',
          username: 'luci_user_b',
          password: 'luci_pass_b',
          useHttps: false,
          lastKnownHostname: 'RouterB',
        );

        final auth = _MutableTestAuthService(currentToken: 'sid_initial_a');
        final api = _ScriptedSpyRealApiService()..autoFixShouldSucceed = false;
        final ssh = _SpySshService();

        final sshA1Started = Completer<void>();
        final sshA1Completer = Completer<SshCommandResult>();
        final sshA2Started = Completer<void>();
        final sshA2Completer = Completer<SshCommandResult>();

        api.onCall = (call) async {
          if (call.object == 'uci' &&
              call.method == 'get' &&
              call.params?['config'] == 'dropbear') {
            return [
              0,
              {
                'values': {
                  'cfg0': {'.type': 'dropbear', 'enable': '1', 'Port': '2222'},
                },
              },
            ];
          }
          if (call.object == 'uci' && call.method == 'get') {
            return [
              0,
              {'values': {}},
            ];
          }
          if (call.object == 'session' && call.method == 'access') {
            return [0, _fullSessionAccessResult(includeYalaGroup: true)];
          }
          if (call.object == 'file' && call.method == 'exec') {
            return [
              0,
              {'code': 0, 'stdout': 'ok\n'},
            ];
          }
          return [0, {}];
        };

        ssh.handler =
            ({
              required String host,
              required String username,
              required String password,
              required String command,
              required int port,
              required Duration timeout,
              required int attempt,
            }) {
              if (attempt == 1) {
                if (!sshA1Started.isCompleted) sshA1Started.complete();
                return sshA1Completer.future;
              }
              if (!sshA2Started.isCompleted) sshA2Started.complete();
              return sshA2Completer.future;
            };

        setTestRouter(routerA);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);
        appState.setSshServiceForTesting(ssh);

        // First repair on A with key override (background verification must still use LuCI creds)
        await appState.saveSshProfileConfig(
          SshProfileConfig(
            routerId: 'router_a',
            authMethod: SshAuthMethod.publicKey,
            privateKeyPem: plainEdPem,
            sshUsernameOverride: 'ssh_only_user',
          ),
        );

        var listenerNotifications = 0;
        void onState() => listenerNotifications++;
        appState.addListener(onState);
        addTearDown(() => appState.removeListener(onState));

        final staleRepairA = appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        await sshA1Started.future;
        expect(ssh.executeCalls, 1);

        // User switches A -> B -> A while staleRepairA is in-flight
        setTestRouter(routerB);
        setTestRouter(routerA);

        // Returning to A and starting repair MUST NOT join staleRepairA
        final freshRepairA = appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        await sshA2Started.future;
        expect(ssh.executeCalls, 2);
        expect(identical(staleRepairA, freshRepairA), isFalse);

        // Fresh repair A2 finishes cleanly using LuCI credentials
        api.onAuthenticate = (_) async =>
            const AuthResult(status: AuthStatus.success, token: 'sid_fresh_a2');
        sshA2Completer.complete(
          const SshCommandResult(
            exitCode: 0,
            stdout: 'YALA_PERMISSIONS_OK\n',
            stderr: '',
            success: true,
          ),
        );

        final freshResult = await freshRepairA;
        expect(freshResult.success, isTrue);
        expect(auth.currentToken, 'sid_fresh_a2');
        expect(appState.lastRepairResult?.success, isTrue);
        // Verification used LuCI credentials rather than SSH override username
        expect(api.authCalls.last.username, 'luci_user_a');
        expect(api.authCalls.last.password, 'luci_pass_a');

        final notificationsBeforeStaleCompletes = listenerNotifications;
        final authCallsBeforeStaleCompletes = api.authAttempts;

        // Stale repair A1 now fails port 2222 with connectionRefused ->
        // must discard without replaying fallback port 22 or polluting _lastRepairResult
        sshA1Completer.complete(
          const SshCommandResult(
            exitCode: -1,
            stdout: '',
            stderr: '',
            success: false,
            errorType: SshTransportErrorType.connectionRefused,
            commandDispatched: false,
          ),
        );

        final staleResult = await staleRepairA;
        expect(staleResult.success, isFalse);
        expect(ssh.executeCalls, 2); // No port 22 replay!
        expect(api.authAttempts, authCallsBeforeStaleCompletes);
        expect(auth.currentToken, 'sid_fresh_a2');
        expect(appState.lastRepairResult?.success, isTrue);
        expect(listenerNotifications, notificationsBeforeStaleCompletes);
      },
    );

    test(
      'verifies candidate token with session.access before installing and discards late token if router changes mid-auth',
      () async {
        final routerA = model.Router(
          id: 'router_a',
          ipAddress: '10.0.0.103',
          username: 'luci_admin',
          password: 'luci_password',
          useHttps: false,
          lastKnownHostname: 'RouterA',
        );
        final routerB = model.Router(
          id: 'router_b',
          ipAddress: '10.0.0.104',
          username: 'luci_b',
          password: 'luci_password_b',
          useHttps: false,
          lastKnownHostname: 'RouterB',
        );

        final auth = _MutableTestAuthService(currentToken: 'sid_initial');
        final api = _ScriptedSpyRealApiService()..autoFixShouldSucceed = false;
        final ssh = _SpySshService();

        var accessCheckForUnverifiedCalled = false;
        api.onAuthenticate = (attempt) async {
          if (attempt == 1) {
            return const AuthResult(
              status: AuthStatus.success,
              token: 'sid_unverified_1',
            );
          }
          return const AuthResult(
            status: AuthStatus.success,
            token: 'sid_verified_2',
          );
        };

        api.onCall = (call) async {
          if (call.object == 'uci' &&
              call.method == 'get' &&
              call.params?['config'] == 'dropbear') {
            return [
              0,
              {
                'values': {
                  'cfg0': {'.type': 'dropbear', 'enable': '1', 'Port': '22'},
                },
              },
            ];
          }
          if (call.object == 'uci' && call.method == 'get') {
            return [
              0,
              {'values': {}},
            ];
          }
          if (call.object == 'session' && call.method == 'access') {
            if (call.sysauth == 'sid_unverified_1') {
              accessCheckForUnverifiedCalled = true;
              expect(auth.tokenUpdates, isNot(contains('sid_unverified_1')));
              return [-32000];
            }
            if (call.sysauth == 'sid_verified_2') {
              expect(auth.tokenUpdates, isEmpty);
              return [0, _fullSessionAccessResult(includeYalaGroup: true)];
            }
            return [0, _fullSessionAccessResult(includeYalaGroup: true)];
          }
          if (call.object == 'file' && call.method == 'exec') {
            return [
              0,
              {'code': 0, 'stdout': 'ok\n'},
            ];
          }
          return [0, {}];
        };

        ssh.handler =
            ({
              required String host,
              required String username,
              required String password,
              required String command,
              required int port,
              required Duration timeout,
              required int attempt,
            }) async {
              expect(password, 'ssh_override_secret');
              return const SshCommandResult(
                exitCode: 0,
                stdout: 'YALA_PERMISSIONS_OK\n',
                stderr: '',
                success: true,
              );
            };

        setTestRouter(routerA);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);
        appState.setSshServiceForTesting(ssh);
        await appState.saveSshProfileConfig(
          SshProfileConfig(
            routerId: 'router_a',
            authMethod: SshAuthMethod.password,
            sshUsernameOverride: 'ssh_custom_user',
            sshPasswordOverride: 'ssh_override_secret',
          ),
        );

        final res = await appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        expect(res.success, isTrue);
        expect(accessCheckForUnverifiedCalled, isTrue);
        // Unverified token must NEVER have been installed
        expect(auth.tokenUpdates, ['sid_verified_2']);
        expect(auth.currentToken, 'sid_verified_2');
        // LuCI verification must have used routerA LuCI creds, not SSH override
        expect(api.authCalls.first.username, 'luci_admin');
        expect(api.authCalls.first.password, 'luci_password');

        // Part 2: Scope change while authenticate() is in-flight discards late token
        auth.tokenUpdates.clear();
        auth.currentToken = 'sid_for_b';
        final lateAuthStarted = Completer<void>();
        final lateAuthCompleter = Completer<AuthResult>();
        api.onAuthenticate = (_) {
          if (!lateAuthStarted.isCompleted) {
            lateAuthStarted.complete();
          }
          return lateAuthCompleter.future;
        };

        final doomedRepair = appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        await lateAuthStarted.future;

        // Switch to router B before authenticate returns
        setTestRouter(routerB);
        lateAuthCompleter.complete(
          const AuthResult(
            status: AuthStatus.success,
            token: 'sid_late_from_a',
          ),
        );

        final doomedResult = await doomedRepair;
        expect(doomedResult.success, isFalse);
        expect(auth.tokenUpdates, isEmpty);
        expect(auth.currentToken, 'sid_for_b');
        expect(appState.lastRepairResult?.success, isTrue);
      },
    );

    test(
      'restoring empty LuCI session before SSH fallback uses fresh token for Dropbear discovery (port 2444) and attempts 2444 first',
      () async {
        final router = model.Router(
          id: 'router_100',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'secret',
          useHttps: false,
          lastKnownHostname: 'OpenWrt',
        );
        final auth = _MutableTestAuthService(currentToken: null);
        final api = _ScriptedSpyRealApiService()..autoFixShouldSucceed = false;
        final ssh = _SpySshService();

        api.onCall = (call) async {
          if (call.object == 'uci' &&
              call.method == 'get' &&
              call.params?['config'] == 'dropbear') {
            return [
              0,
              {
                'values': {
                  'cfg0': {'.type': 'dropbear', 'enable': '1', 'Port': '2444'},
                },
              },
            ];
          }
          if (call.object == 'uci' && call.method == 'get') {
            return [
              0,
              {'values': {}},
            ];
          }
          if (call.object == 'session' && call.method == 'access') {
            return [0, _fullSessionAccessResult(includeYalaGroup: true)];
          }
          if (call.object == 'file' && call.method == 'exec') {
            return [
              0,
              {'code': 0, 'stdout': 'ok\n'},
            ];
          }
          return [0, {}];
        };

        setTestRouter(router);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);
        appState.setSshServiceForTesting(ssh);

        final res = await appState.autoFixPermissionsDetailed(
          forceRepair: false,
        );
        expect(res.success, isTrue);
        expect(res.method, RpcRepairMethod.sshFallback);
        expect(res.sshPort, 2444);
        expect(auth.loginCalls, 1);

        final dropbearCalls = api.recordedCalls.where(
          (c) =>
              c.object == 'uci' &&
              c.method == 'get' &&
              c.params?['config'] == 'dropbear',
        );
        expect(dropbearCalls, hasLength(1));
        expect(dropbearCalls.single.sysauth, 'logged_in_sid_1');
        expect(ssh.executeCalls, 1);
        expect(ssh.invocations.single.port, 2444);
      },
    );

    test(
      'login failure keeps Auto mode on fallback port 22 without Dropbear probe and uses custom port with zero RPCs',
      () async {
        final router = model.Router(
          id: 'router_100',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'secret',
          useHttps: false,
          lastKnownHostname: 'OpenWrt',
        );
        final auth = _MutableTestAuthService(currentToken: null)
          ..failLogin = true;
        final api = _ScriptedSpyRealApiService()..autoFixShouldSucceed = false;
        final ssh = _SpySshService();
        api.onCall = (call) async {
          if (call.object == 'uci' && call.method == 'get') {
            return [
              0,
              {'values': {}},
            ];
          }
          if (call.object == 'session' && call.method == 'access') {
            return [0, _fullSessionAccessResult(includeYalaGroup: true)];
          }
          if (call.object == 'file' && call.method == 'exec') {
            return [
              0,
              {'code': 0, 'stdout': 'ok\n'},
            ];
          }
          return [0, {}];
        };

        setTestRouter(router);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);
        appState.setSshServiceForTesting(ssh);

        final autoRes = await appState.autoFixPermissionsDetailed(
          forceRepair: false,
        );
        expect(autoRes.success, isTrue);
        expect(autoRes.sshPort, 22);
        expect(auth.loginCalls, 1);
        expect(api.autoFixCalls, 0);
        expect(
          api.recordedCalls.where(
            (c) =>
                c.object == 'uci' &&
                c.method == 'get' &&
                c.params?['config'] == 'dropbear',
          ),
          isEmpty,
        );
        expect(ssh.invocations.single.port, 22);

        // Custom port mode during login failure makes zero Dropbear RPCs and zero port-22 fallback
        await appState.saveSshProfileConfig(
          SshProfileConfig(
            routerId: router.id,
            portMode: SshPortMode.custom,
            customPort: 2345,
          ),
        );
        api.recordedCalls.clear();
        ssh.invocations.clear();
        ssh.executeCalls = 0;
        ssh.handler =
            ({
              required host,
              required username,
              required password,
              required command,
              required port,
              required Duration timeout,
              required int attempt,
            }) async => const SshCommandResult(
              exitCode: -1,
              stdout: '',
              stderr: '',
              success: false,
              errorType: SshTransportErrorType.connectionRefused,
              commandDispatched: false,
            );

        final customFailRes = await appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        expect(customFailRes.success, isFalse);
        expect(
          customFailRes.failureReason,
          RpcRepairFailureReason.sshConnectionRefused,
        );
        expect(customFailRes.sshPort, 2345);
        expect(
          api.recordedCalls.where(
            (c) =>
                c.object == 'uci' &&
                c.method == 'get' &&
                c.params?['config'] == 'dropbear',
          ),
          isEmpty,
        );
        expect(ssh.executeCalls, 1);
        expect(ssh.invocations.single.port, 2345);
      },
    );

    test(
      'successful RPC repair after initial LuCI login performs zero SSH or Dropbear work',
      () async {
        final router = model.Router(
          id: 'router_100',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'secret',
          useHttps: false,
          lastKnownHostname: 'OpenWrt',
        );
        final auth = _MutableTestAuthService(currentToken: null);
        final api = _ScriptedSpyRealApiService()..autoFixShouldSucceed = true;
        final ssh = _SpySshService();
        api.onCall = (call) async {
          if (call.object == 'uci' && call.method == 'get') {
            return [
              0,
              {'values': {}},
            ];
          }
          if (call.object == 'session' && call.method == 'access') {
            return [0, _fullSessionAccessResult(includeYalaGroup: true)];
          }
          if (call.object == 'file' && call.method == 'exec') {
            return [
              0,
              {'code': 0, 'stdout': 'ok\n'},
            ];
          }
          return [0, {}];
        };

        setTestRouter(router);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);
        appState.setSshServiceForTesting(ssh);

        final res = await appState.autoFixPermissionsDetailed(
          forceRepair: false,
        );
        expect(res.success, isTrue);
        expect(res.method, RpcRepairMethod.httpRpc);
        expect(auth.loginCalls, 1);
        expect(api.autoFixCalls, 1);
        expect(ssh.executeCalls, 0);
        expect(
          api.recordedCalls.where(
            (c) =>
                c.object == 'uci' &&
                c.method == 'get' &&
                c.params?['config'] == 'dropbear',
          ),
          isEmpty,
        );
      },
    );

    test(
      'switching routers during Dropbear discovery discards late probe and dispatches zero SSH commands',
      () async {
        final routerA = model.Router(
          id: 'router_a',
          ipAddress: '10.0.0.101',
          username: 'root',
          password: 'pw_a',
          useHttps: false,
          lastKnownHostname: 'RouterA',
        );
        final routerB = model.Router(
          id: 'router_b',
          ipAddress: '10.0.0.102',
          username: 'root',
          password: 'pw_b',
          useHttps: false,
          lastKnownHostname: 'RouterB',
        );
        final auth = _MutableTestAuthService(currentToken: null);
        final api = _ScriptedSpyRealApiService()..autoFixShouldSucceed = false;
        final ssh = _SpySshService();
        final probeStarted = Completer<void>();
        final probeCompleter = Completer<dynamic>();

        api.onCall = (call) async {
          if (call.object == 'uci' &&
              call.method == 'get' &&
              call.params?['config'] == 'dropbear') {
            if (!probeStarted.isCompleted) probeStarted.complete();
            return probeCompleter.future;
          }
          return [0, {}];
        };

        setTestRouter(routerA);
        appState.setAuthServiceForTesting(auth);
        appState.setApiServiceForTesting(api);
        appState.setSshServiceForTesting(ssh);
        final previousLastResult = appState.lastRepairResult;

        final repairFuture = appState.autoFixPermissionsDetailed(
          forceRepair: true,
        );
        await probeStarted.future;

        // Switch away to router B and back to A while discovery is in-flight
        setTestRouter(routerB);
        setTestRouter(routerA);

        var notificationsAfterSwitch = 0;
        void onState() => notificationsAfterSwitch++;
        appState.addListener(onState);
        addTearDown(() => appState.removeListener(onState));

        probeCompleter.complete([
          0,
          {
            'values': {
              'cfg0': {'.type': 'dropbear', 'enable': '1', 'Port': '2444'},
            },
          },
        ]);

        final result = await repairFuture;
        expect(result.success, isFalse);
        expect(ssh.executeCalls, 0);
        expect(
          identical(appState.lastRepairResult, previousLastResult),
          isTrue,
        );
        expect(notificationsAfterSwitch, 0);
      },
    );
  });
}
