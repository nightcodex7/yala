// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/screens/login_screen.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/auth_service.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/ssh_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import 'package:yet_another_luci_app/widgets/uhttpd_ubus_setup_dialog.dart';

class _LocalMockHttpAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _LocalMockHttpAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

class _CapturedSshInvocation {
  final String host;
  final String username;
  final String password;
  final String command;
  final int port;
  final Duration timeout;

  const _CapturedSshInvocation({
    required this.host,
    required this.username,
    required this.password,
    required this.command,
    required this.port,
    required this.timeout,
  });
}

class _SpySshService implements ISshService {
  final List<_CapturedSshInvocation> calls = [];
  FutureOr<SshCommandResult> Function(_CapturedSshInvocation call, int attempt)?
  onExecute;

  @override
  Future<SshCommandResult> executeCommand({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final call = _CapturedSshInvocation(
      host: host,
      username: username,
      password: password,
      command: command,
      port: port,
      timeout: timeout,
    );
    calls.add(call);
    if (onExecute != null) {
      return await onExecute!(call, calls.length);
    }
    return const SshCommandResult(
      exitCode: 0,
      stdout: 'YALA_UHTTPD_UBUS_OK\n',
      stderr: '',
      success: true,
    );
  }
}

ResponseBody _jsonBody(Map<String, dynamic> payload, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(payload),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

ResponseBody _textBody(
  String body, {
  required int statusCode,
  Map<String, List<String>>? headers,
}) {
  return ResponseBody.fromString(
    body,
    statusCode,
    headers:
        headers ??
        {
          Headers.contentTypeHeader: ['text/html'],
        },
  );
}

RealApiService _createHttpApiService(
  FutureOr<ResponseBody> Function(RequestOptions options) responder,
) {
  return RealApiService(
    httpClientFactory: (useHttps, hostWithPort) {
      final dio = Dio(BaseOptions(followRedirects: true));
      dio.httpClientAdapter = _LocalMockHttpAdapter(
        (options) async => await responder(options),
      );
      return dio;
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final appState = AppState.instance;

  Future<void> resetAppState() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await appState.initializationFuture;
    await appState.setReviewerMode(false);
    appState.setError(null);
    appState.setLastAuthResultForTesting(null);
    appState.setSelectedRouterForTesting(null);
    appState.routerService?.setSelectedRouterInMemory(null);
    appState.setCapabilitiesForTesting(null);
    appState.setDashboardDataForTesting(null);
    final api = RealApiService();
    appState.setApiServiceForTesting(api);
    appState.setAuthServiceForTesting(RealAuthService(api));
    appState.setSshServiceForTesting(RealSshService());
  }

  setUp(resetAppState);
  tearDown(resetAppState);

  group('RealApiService missing /ubus (uhttpd-mod-ubus) detection', () {
    test(
      'Step 2 CGI login + 404 on /ubus and /cgi-bin/luci/admin/ubus returns missingUbusEndpoint',
      () async {
        final api = _createHttpApiService((options) {
          if (options.uri.path == '/ubus' ||
              options.uri.path == '/cgi-bin/luci/admin/ubus') {
            return _textBody('Not Found', statusCode: 404);
          }
          if (options.uri.path == '/cgi-bin/luci/') {
            return _textBody(
              '',
              statusCode: 302,
              headers: {
                'set-cookie': [
                  'sysauth=1907sidtoken; path=/cgi-bin/luci/; HttpOnly',
                ],
                'location': ['/cgi-bin/luci/'],
              },
            );
          }
          return _textBody('Not Found', statusCode: 404);
        });

        final res = await api.authenticate(
          '192.168.1.1',
          'root',
          'pass',
          false,
        );
        expect(res.isSuccess, isFalse);
        expect(res.status, AuthStatus.missingUbusEndpoint);
        expect(res.actualUseHttps, isFalse);
        expect(res.errorMessage, contains('uhttpd-mod-ubus'));
      },
    );

    test(
      'Step 2 CGI login + HTTP 405 or non-JSON 200 HTML on /ubus endpoints returns missingUbusEndpoint',
      () async {
        for (final mode in ['405', 'html200']) {
          final api = _createHttpApiService((options) {
            if (options.uri.path == '/ubus' ||
                options.uri.path == '/cgi-bin/luci/admin/ubus') {
              if (mode == '405') {
                return _textBody('Method Not Allowed', statusCode: 405);
              }
              return _textBody(
                '<html><body>LuCI Login</body></html>',
                statusCode: 200,
              );
            }
            if (options.uri.path == '/cgi-bin/luci/') {
              return _textBody(
                '',
                statusCode: 302,
                headers: {
                  'set-cookie': ['sysauth=sid405html'],
                  'location': ['/cgi-bin/luci/'],
                },
              );
            }
            return _textBody('Not Found', statusCode: 404);
          });

          final res = await api.authenticate(
            '192.168.1.1',
            'root',
            'pass',
            false,
          );
          expect(
            res.status,
            AuthStatus.missingUbusEndpoint,
            reason: 'mode=$mode',
          );
        }
      },
    );

    test(
      'Step 3 /cgi-bin/luci/rpc/auth login + 404 on /ubus returns missingUbusEndpoint',
      () async {
        final api = _createHttpApiService((options) {
          if (options.uri.path == '/ubus' ||
              options.uri.path == '/cgi-bin/luci/admin/ubus') {
            return _textBody('Not Found', statusCode: 404);
          }
          if (options.uri.path == '/cgi-bin/luci/rpc/auth') {
            return _jsonBody({
              'id': 1,
              'result': 'rpc_valid_token_123456',
              'error': null,
            });
          }
          return _textBody('Not Found', statusCode: 404);
        });

        final res = await api.authenticate(
          '192.168.1.1',
          'root',
          'pass',
          false,
        );
        expect(res.status, AuthStatus.missingUbusEndpoint);
      },
    );

    test(
      'Explicit HTTPS Step 2 login + 404 /ubus preserves actualUseHttps=true while HTTP->HTTPS redirect stops safely',
      () async {
        final api = _createHttpApiService((options) {
          if (options.uri.scheme == 'http') {
            return _textBody(
              '',
              statusCode: 307,
              headers: {
                'location': ['https://192.168.1.1${options.uri.path}'],
              },
            );
          }
          if (options.uri.path == '/cgi-bin/luci/') {
            return _textBody(
              '',
              statusCode: 302,
              headers: {
                'set-cookie': ['sysauth_https=https_1907_sid'],
                'location': ['/cgi-bin/luci/'],
              },
            );
          }
          return _textBody('Not Found', statusCode: 404);
        });

        final httpRes = await api.authenticate(
          '192.168.1.1',
          'root',
          'pass',
          false,
        );
        expect(httpRes.status, AuthStatus.unreachable);
        expect(httpRes.failureCause, AuthFailureCause.httpsRequired);

        final httpsRes = await api.authenticate(
          '192.168.1.1',
          'root',
          'pass',
          true,
        );
        expect(httpsRes.status, AuthStatus.missingUbusEndpoint);
        expect(httpsRes.actualUseHttps, isTrue);
      },
    );

    test(
      'Wrong password returns invalidCredentials even when /ubus endpoints return 404',
      () async {
        final api = _createHttpApiService((options) {
          if (options.uri.path == '/ubus' ||
              options.uri.path == '/cgi-bin/luci/admin/ubus') {
            return _textBody('Not Found', statusCode: 404);
          }
          if (options.uri.path.startsWith('/cgi-bin/luci')) {
            if (options.uri.path == '/cgi-bin/luci/rpc/auth') {
              return _jsonBody({'id': 1, 'result': null, 'error': null});
            }
            return _textBody(
              'Invalid username and/or password',
              statusCode: 403,
              headers: {
                'x-luci-login-required': ['yes'],
                'set-cookie': ['sysauth=deleted'],
              },
            );
          }
          return _textBody('Not Found', statusCode: 404);
        });

        final res = await api.authenticate(
          '192.168.1.1',
          'root',
          'wrongpass',
          false,
        );
        expect(res.status, AuthStatus.invalidCredentials);
      },
    );

    test(
      'ACL Access denied ([6]) on /ubus after Step 2 token does NOT trigger missingUbusEndpoint',
      () async {
        final api = _createHttpApiService((options) {
          if (options.uri.path == '/cgi-bin/luci/') {
            return _textBody(
              '',
              statusCode: 302,
              headers: {
                'set-cookie': ['sysauth=acl_denied_sid'],
                'location': ['/cgi-bin/luci/'],
              },
            );
          }
          if (options.uri.path == '/ubus') {
            return _jsonBody({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [6],
            });
          }
          return _textBody('Not Found', statusCode: 404);
        });

        final res = await api.authenticate(
          '192.168.1.1',
          'root',
          'pass',
          false,
        );
        expect(res.status, isNot(AuthStatus.missingUbusEndpoint));
      },
    );
  });

  group('POSIX setup & permissions scripts', () {
    test(
      'getUhttpdModUbusSetupScript generates clean POSIX sh for both full & minimal modes',
      () {
        final fullScript = ApiService.getUhttpdModUbusSetupScript(
          includeFullPermissionsAndPackages: true,
        );
        final minScript = ApiService.getUhttpdModUbusSetupScript(
          includeFullPermissionsAndPackages: false,
        );

        for (final script in [fullScript, minScript]) {
          expect(script, isNot(contains('\r\n')));
          expect(script, isNot(contains('[[')));
          expect(script, contains('uhttpd-mod-ubus'));
          expect(script, contains('uhttpd.main.ubus_prefix'));
          expect(script, contains('/etc/init.d/uhttpd restart'));
          expect(script, contains('YALA_NOT_ROOT'));
          expect(script, contains('YALA_WEB_SERVER_NOT_UHTTPD'));
          expect(script, contains('YALA_NO_PKG_MANAGER'));
          expect(script, contains('YALA_PKG_LOCKED'));
          expect(script, contains('YALA_READONLY_FS'));
          expect(script, contains('YALA_NO_FREE_SPACE'));
          expect(script, contains('YALA_PKG_FEED_UNREACHABLE'));
          expect(script, contains('YALA_PKG_NOT_FOUND'));
          expect(script, contains('YALA_PKG_INSTALL_FAILED'));
          expect(script, contains('YALA_UHTTPD_UBUS_SO_MISSING'));
          expect(script, contains('YALA_UHTTPD_CONFIG_FAILED'));
          expect(script, contains('YALA_UHTTPD_RESTART_FAILED'));
          expect(script, contains('YALA_UHTTPD_UBUS_OK'));
        }

        expect(
          fullScript,
          contains('/usr/share/rpcd/acl.d/yet-another-luci-app.json'),
        );
        expect(fullScript, isNot(contains('luci-mod-rpc')));
        expect(fullScript, contains('rpcd-mod-luci'));
        expect(fullScript, contains('rpcd-mod-iwinfo'));
        expect(fullScript, contains('luci-mod-status'));
        expect(fullScript, contains('YALA_WARN_EXTRA_PKGS'));

        expect(
          minScript,
          isNot(contains('/usr/share/rpcd/acl.d/yet-another-luci-app.json')),
        );
        expect(minScript, isNot(contains('luci-mod-rpc')));
      },
    );

    test(
      'getPermissionsFixScript guards uhttpd-mod-ubus behind uhttpd check and keeps HUP trap deferred only',
      () {
        final normal = ApiService.getPermissionsFixScript();
        expect(normal, contains('uhttpd-mod-ubus'));
        expect(normal, contains('uhttpd'));
        expect(normal, isNot(contains("trap '' HUP")));

        final deferred = ApiService.getPermissionsFixScript(
          deferRpcdRestart: true,
        );
        expect(deferred, contains("trap '' HUP"));
      },
    );

    test(
      'all generated setup and permissions scripts pass POSIX sh -n syntax validation',
      () {
        if (!Platform.isLinux && !Platform.isMacOS) return;

        final scripts = <String, String>{
          'uhttpd_full': ApiService.getUhttpdModUbusSetupScript(
            includeFullPermissionsAndPackages: true,
          ),
          'uhttpd_minimal': ApiService.getUhttpdModUbusSetupScript(
            includeFullPermissionsAndPackages: false,
          ),
          'perms_normal': ApiService.getPermissionsFixScript(),
          'perms_deferred': ApiService.getPermissionsFixScript(
            deferRpcdRestart: true,
          ),
        };

        final tmpDir = Directory.systemTemp.createTempSync('yala_sh_check_');
        try {
          for (final entry in scripts.entries) {
            final scriptFile = File('${tmpDir.path}/${entry.key}.sh');
            scriptFile.writeAsStringSync(entry.value);
            final result = Process.runSync('sh', ['-n', scriptFile.path]);
            expect(
              result.exitCode,
              0,
              reason: 'sh -n failed for ${entry.key}: ${result.stderr}',
            );
          }
        } finally {
          tmpDir.deleteSync(recursive: true);
        }
      },
    );
  });

  group('AppState & SessionController uhttpd-mod-ubus SSH orchestration', () {
    test(
      'login() and selectRouter() preserve missingUbusEndpoint status and diagnostic message',
      () async {
        final api = _createHttpApiService((options) {
          if (options.uri.path == '/cgi-bin/luci/') {
            return _textBody(
              '',
              statusCode: 302,
              headers: {
                'set-cookie': ['sysauth=only_luci_sid'],
                'location': ['/cgi-bin/luci/'],
              },
            );
          }
          return _textBody('Not Found', statusCode: 404);
        });
        appState.setApiServiceForTesting(api);
        appState.setAuthServiceForTesting(RealAuthService(api));

        final ok = await appState.login('192.168.1.1', 'root', 'pass', false);
        expect(ok, isFalse);
        expect(appState.lastAuthStatus, AuthStatus.missingUbusEndpoint);
        expect(appState.errorMessage, contains('uhttpd-mod-ubus'));

        // Also verify selectRouter does not clobber missingUbusEndpoint error
        final savedRouter = model.Router(
          id: '192_168_1_1_root_http',
          name: 'Legacy 19.07',
          ipAddress: '192.168.1.1',
          username: 'root',
          password: 'pass',
          useHttps: false,
        );
        await appState.routerService?.addRouter(savedRouter);
        await appState.selectRouter(savedRouter.id);
        expect(appState.lastAuthStatus, AuthStatus.missingUbusEndpoint);
        expect(appState.errorMessage, contains('uhttpd-mod-ubus'));
      },
    );

    test(
      'installUhttpdModUbusViaSsh validates pre-checks and maps all YALA_* failure markers accurately',
      () async {
        final ssh = _SpySshService();
        appState.setSshServiceForTesting(ssh);

        // Input validation pre-checks
        final emptyHostRes = await appState.installUhttpdModUbusViaSsh(
          ipAddress: '   ',
          username: 'root',
          password: 'secret',
          useHttps: false,
          includeFullPermissionsAndPackages: true,
        );
        expect(emptyHostRes.success, isFalse);
        expect(
          emptyHostRes.failureReason,
          RpcRepairFailureReason.sshUnreachable,
        );

        final badPortRes = await appState.installUhttpdModUbusViaSsh(
          ipAddress: '192.168.1.1',
          username: 'root',
          password: 'secret',
          useHttps: false,
          includeFullPermissionsAndPackages: true,
          sshPort: 70000,
        );
        expect(badPortRes.success, isFalse);
        expect(badPortRes.failureReason, RpcRepairFailureReason.unknown);

        final missingPassRes = await appState.installUhttpdModUbusViaSsh(
          ipAddress: '192.168.1.1',
          username: 'root',
          password: '',
          useHttps: false,
          includeFullPermissionsAndPackages: true,
        );
        expect(missingPassRes.success, isFalse);
        expect(
          missingPassRes.failureReason,
          RpcRepairFailureReason.missingPassword,
        );
        expect(ssh.calls, isEmpty);

        // Structured YALA_* stderr/stdout marker cases
        final markerCases =
            <
              ({
                String stderr,
                String stdout,
                bool successExit,
                RpcRepairFailureReason expectedReason,
                String expectedText,
              })
            >[
              (
                stderr: 'YALA_NOT_ROOT\n',
                stdout: '',
                successExit: false,
                expectedReason: RpcRepairFailureReason.notRoot,
                expectedText: 'non-root',
              ),
              (
                stderr: 'YALA_WEB_SERVER_NOT_UHTTPD\n',
                stdout: '',
                successExit: false,
                expectedReason: RpcRepairFailureReason.notUhttpdServer,
                expectedText: 'nginx',
              ),
              (
                stderr: 'YALA_NO_PKG_MANAGER\n',
                stdout: '',
                successExit: false,
                expectedReason: RpcRepairFailureReason.noPackageManager,
                expectedText: 'Neither apk nor opkg',
              ),
              (
                stderr: 'YALA_PKG_LOCKED: Could not lock /var/lock/opkg.lock\n',
                stdout: '',
                successExit: false,
                expectedReason: RpcRepairFailureReason.packageManagerLocked,
                expectedText: 'opkg.lock',
              ),
              (
                stderr: 'YALA_READONLY_FS: touch: Read-only file system\n',
                stdout: '',
                successExit: false,
                expectedReason: RpcRepairFailureReason.readOnlyFilesystem,
                expectedText: 'read-only',
              ),
              (
                stderr: 'YALA_NO_FREE_SPACE: Only have 0 available blocks\n',
                stdout: '',
                successExit: false,
                expectedReason: RpcRepairFailureReason.insufficientSpace,
                expectedText: 'Only have 0 available blocks',
              ),
              (
                stderr:
                    'YALA_PKG_FEED_UNREACHABLE: Failed to download Packages.gz (wget returned 4)\n',
                stdout: '',
                successExit: false,
                expectedReason: RpcRepairFailureReason.packageFeedUnreachable,
                expectedText: 'wget returned 4',
              ),
              (
                stderr: 'YALA_PKG_NOT_FOUND: Unknown package uhttpd-mod-ubus\n',
                stdout: '',
                successExit: false,
                expectedReason: RpcRepairFailureReason.packageNotFound,
                expectedText: 'archive.openwrt.org',
              ),
              (
                stderr: 'YALA_PKG_INSTALL_FAILED: md5sum mismatch\n',
                stdout: '',
                successExit: false,
                expectedReason: RpcRepairFailureReason.packageInstallFailed,
                expectedText: 'md5sum mismatch',
              ),
              (
                stderr: 'YALA_UHTTPD_UBUS_SO_MISSING\n',
                stdout: '',
                successExit: false,
                expectedReason: RpcRepairFailureReason.packageInstallFailed,
                expectedText: 'uhttpd_ubus.so',
              ),
              (
                stderr: 'YALA_UHTTPD_CONFIG_FAILED\n',
                stdout: '',
                successExit: false,
                expectedReason: RpcRepairFailureReason.uhttpdConfigFailed,
                expectedText: 'ubus_prefix',
              ),
              (
                stderr: 'YALA_ACL_WRITE_FAILED\n',
                stdout: '',
                successExit: false,
                expectedReason: RpcRepairFailureReason.aclWriteFailed,
                expectedText: 'yet-another-luci-app.json',
              ),
              (
                stderr: 'YALA_RPCD_MISSING\n',
                stdout: '',
                successExit: false,
                expectedReason: RpcRepairFailureReason.serviceRestartFailed,
                expectedText: '/etc/init.d/rpcd',
              ),
              (
                stderr: 'YALA_UHTTPD_RESTART_FAILED: bind port 80 failed\n',
                stdout: '',
                successExit: true,
                expectedReason: RpcRepairFailureReason.serviceRestartFailed,
                expectedText: 'bind port 80 failed',
              ),
            ];

        for (final tc in markerCases) {
          ssh.onExecute = (call, attempt) => SshCommandResult(
            exitCode: tc.successExit ? 0 : 1,
            stdout: tc.stdout,
            stderr: tc.stderr,
            success: tc.successExit,
          );
          final res = await appState.installUhttpdModUbusViaSsh(
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'secret',
            useHttps: false,
            includeFullPermissionsAndPackages: true,
            sshPort: 2222,
          );
          expect(res.success, isFalse, reason: tc.stderr);
          expect(res.failureReason, tc.expectedReason, reason: tc.stderr);
          expect(res.sshPort, 2222);
          expect(res.diagnosticMessage, contains(tc.expectedText));
        }

        // SSH transport errors
        final transportCases =
            <
              ({
                SshTransportErrorType errorType,
                RpcRepairFailureReason expectedReason,
              })
            >[
              (
                errorType: SshTransportErrorType.authenticationFailed,
                expectedReason: RpcRepairFailureReason.sshAuthFailed,
              ),
              (
                errorType: SshTransportErrorType.permissionDenied,
                expectedReason:
                    RpcRepairFailureReason.localNetworkPermissionBlocked,
              ),
              (
                errorType: SshTransportErrorType.connectionRefused,
                expectedReason: RpcRepairFailureReason.sshConnectionRefused,
              ),
              (
                errorType: SshTransportErrorType.commandTimeout,
                expectedReason: RpcRepairFailureReason.sshTimedOut,
              ),
              (
                errorType: SshTransportErrorType.hostUnreachable,
                expectedReason: RpcRepairFailureReason.sshUnreachable,
              ),
            ];

        for (final tc in transportCases) {
          ssh.onExecute = (call, attempt) => SshCommandResult(
            exitCode: -1,
            stdout: '',
            stderr: '',
            success: false,
            errorType: tc.errorType,
          );
          final res = await appState.installUhttpdModUbusViaSsh(
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'secret',
            useHttps: false,
            includeFullPermissionsAndPackages: false,
          );
          expect(res.success, isFalse);
          expect(res.failureReason, tc.expectedReason);
        }
      },
    );

    test(
      'installUhttpdModUbusViaSsh retries transient unreachable after uhttpd restart and surfaces warning/post-verify failures',
      () async {
        final ssh = _SpySshService();
        appState.setSshServiceForTesting(ssh);

        var authAttempts = 0;
        final transientApi = _createHttpApiService((options) {
          authAttempts++;
          if (authAttempts == 1 && options.uri.path == '/ubus') {
            throw DioException(
              requestOptions: options,
              type: DioExceptionType.connectionError,
              message: 'Connection refused during uhttpd restart',
            );
          }
          if (options.uri.path == '/ubus') {
            return _jsonBody({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {'ubus_rpc_session': 'live_1907_session'},
              ],
            });
          }
          return _textBody('Not Found', statusCode: 404);
        });
        appState.setApiServiceForTesting(transientApi);

        ssh.onExecute = (call, attempt) => const SshCommandResult(
          exitCode: 0,
          stdout:
              'YALA_WARN_EXTRA_PKGS: rpcd-mod-iwinfo\nYALA_UHTTPD_UBUS_OK\n',
          stderr: '',
          success: true,
        );

        final recoveredRes = await appState.installUhttpdModUbusViaSsh(
          ipAddress: '192.168.1.1:8080',
          username: 'root',
          password: 'secret',
          useHttps: false,
          includeFullPermissionsAndPackages: true,
          sshPort: 2200,
        );
        expect(ssh.calls.single.host, '192.168.1.1');
        expect(ssh.calls.single.port, 2200);
        expect(recoveredRes.success, isTrue);
        expect(recoveredRes.method, RpcRepairMethod.sshFallback);
        expect(recoveredRes.warningMessage, contains('rpcd-mod-iwinfo'));

        // Post-install /ubus still returns 404 -> exact diagnostic
        final still404Api = _createHttpApiService((options) {
          if (options.uri.path == '/cgi-bin/luci/') {
            return _textBody(
              '',
              statusCode: 302,
              headers: {
                'set-cookie': ['sysauth=still404'],
                'location': ['/cgi-bin/luci/'],
              },
            );
          }
          return _textBody('Not Found', statusCode: 404);
        });
        appState.setApiServiceForTesting(still404Api);
        ssh.onExecute = (call, attempt) => const SshCommandResult(
          exitCode: 0,
          stdout: 'YALA_UHTTPD_UBUS_OK\n',
          stderr: '',
          success: true,
        );

        final failVerify = await appState.installUhttpdModUbusViaSsh(
          ipAddress: '192.168.1.1',
          username: 'root',
          password: 'secret',
          useHttps: false,
          includeFullPermissionsAndPackages: false,
        );
        expect(failVerify.success, isFalse);
        expect(
          failVerify.failureReason,
          RpcRepairFailureReason.postRepairVerificationFailed,
        );
        expect(failVerify.diagnosticMessage, contains('HTTP 404/405'));
      },
    );
  });

  group('UhttpdModUbusSetupDialog & LoginScreen integration', () {
    testWidgets(
      'Dialog toggles between full setup and package-only, edits SSH port, shows exact failures, and connects on retry',
      (tester) async {
        final ssh = _SpySshService();
        appState.setSshServiceForTesting(ssh);

        var allowUbusLogin = false;
        final api = _createHttpApiService((options) {
          if (allowUbusLogin) {
            if (options.uri.path == '/ubus') {
              return _jsonBody({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [
                  0,
                  {'ubus_rpc_session': 'ubus_fixed_sid'},
                ],
              });
            }
          }
          if (options.uri.path == '/cgi-bin/luci/') {
            return _textBody(
              '',
              statusCode: 302,
              headers: {
                'set-cookie': ['sysauth=1907_sid'],
                'location': ['/cgi-bin/luci/'],
              },
            );
          }
          return _textBody('Not Found', statusCode: 404);
        });
        appState.setApiServiceForTesting(api);
        appState.setAuthServiceForTesting(RealAuthService(api));

        // Attempt 1 via SSH fails with offline/archive feed error
        ssh.onExecute = (call, attempt) {
          if (attempt == 1) {
            return const SshCommandResult(
              exitCode: 1,
              stdout: '',
              stderr:
                  'YALA_PKG_FEED_UNREACHABLE: wget returned 4 for downloads.openwrt.org\n',
              success: false,
            );
          }
          allowUbusLogin = true;
          return const SshCommandResult(
            exitCode: 0,
            stdout: 'YALA_UHTTPD_UBUS_OK\n',
            stderr: '',
            success: true,
          );
        };

        var connectedCalled = false;
        tester.view.physicalSize = const Size(900, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: ElevatedButton(
                      onPressed: () {
                        UhttpdModUbusSetupDialog.show(
                          ctx,
                          appState: appState,
                          ipAddress: '192.168.1.1',
                          username: 'root',
                          password: 'secret',
                          useHttps: false,
                          onConnected: () => connectedCalled = true,
                        );
                      },
                      child: const Text('Open Setup'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Setup'));
        await tester.pumpAndSettle();

        expect(
          find.text('Install uhttpd-mod-ubus + ACL & RPC Packages'),
          findsOneWidget,
        );
        expect(find.text('Recommended'), findsOneWidget);
        expect(
          find.text('Install uhttpd-mod-ubus Package Only'),
          findsOneWidget,
        );
        expect(
          find.text('Manual SSH Command (uhttpd-mod-ubus + Full Setup)'),
          findsOneWidget,
        );

        // Toggle to package-only and verify manual command box updates
        await tester.tap(find.text('Install uhttpd-mod-ubus Package Only'));
        await tester.pumpAndSettle();
        expect(
          find.text('Manual SSH Command (uhttpd-mod-ubus Only)'),
          findsOneWidget,
        );

        // Toggle back to full setup and edit SSH port to 2222
        await tester.tap(
          find.text('Install uhttpd-mod-ubus + ACL & RPC Packages'),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'SSH Port'),
          '2222',
        );
        await tester.pump();

        // Tap Install & Connect -> fails with exact diagnostic
        await tester.tap(find.text('Install & Connect'));
        await tester.pumpAndSettle();

        final setupCallsAfterFirstTry = ssh.calls
            .where((c) => c.command.contains('uhttpd-mod-ubus'))
            .toList();
        expect(setupCallsAfterFirstTry.length, 1);
        expect(setupCallsAfterFirstTry.single.port, 2222);
        expect(
          setupCallsAfterFirstTry.single.command,
          contains('/usr/share/rpcd/acl.d/yet-another-luci-app.json'),
        );
        expect(find.textContaining('wget returned 4'), findsOneWidget);
        expect(find.text('Retry Install'), findsOneWidget);

        // Retry with package-only mode -> succeeds and logs in
        await tester.tap(find.text('Install uhttpd-mod-ubus Package Only'));
        await tester.pump();
        await tester.tap(find.text('Retry Install'));
        await tester.pumpAndSettle();

        final setupCalls = ssh.calls
            .where((c) => c.command.contains('uhttpd-mod-ubus'))
            .toList();
        expect(setupCalls.length, 2);
        expect(
          setupCalls[1].command,
          isNot(contains('/usr/share/rpcd/acl.d/yet-another-luci-app.json')),
        );
        expect(connectedCalled, isTrue);
        expect(appState.hasActiveSession, isTrue);

        // Clean up active throughput timer and toast timers started by login
        await appState.logout();
        LuciToastManager.dismissAllLoading();
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
      },
    );

    testWidgets(
      'LoginScreen displays Install uhttpd-mod-ubus banner action on missingUbusEndpoint and documents 19.07 in Help sheet',
      (tester) async {
        appState.setError(
          'LuCI login succeeded, but no HTTP /ubus RPC endpoint was found. Install "uhttpd-mod-ubus".',
        );
        appState.setLastAuthResultForTesting(AuthResult.missingUbusEndpoint());

        tester.view.physicalSize = const Size(900, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: LoginScreen(
                initialIp: '192.168.1.1',
                initialUsername: 'root',
                initialPassword: 'secret',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Install uhttpd-mod-ubus'), findsOneWidget);

        // Tapping inline action button on banner opens UhttpdModUbusSetupDialog
        await tester.ensureVisible(find.text('Install uhttpd-mod-ubus'));
        await tester.tap(find.text('Install uhttpd-mod-ubus'));
        await tester.pumpAndSettle();
        expect(
          find.text('Missing /ubus Endpoint (uhttpd-mod-ubus)'),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        // Open Help & Troubleshooting bottom sheet
        await tester.ensureVisible(find.text('Need help?'));
        await tester.tap(find.text('Need help?'));
        await tester.pumpAndSettle();
        expect(
          find.text('OpenWrt 19.07 & Missing /ubus Package'),
          findsOneWidget,
        );
        expect(find.textContaining('uhttpd-mod-ubus'), findsWidgets);

        await tester.pumpWidget(const SizedBox());
      },
    );

    test(
      'LuciToastManager HTTP 404 fallback hints uhttpd-mod-ubus and keeps RPC endpoint not found wording',
      () {
        final msg = LuciToastManager.parseErrorReason(
          Exception('Failed to call RPC: HTTP 404 Not Found'),
        );
        expect(msg, contains('RPC endpoint not found'));
        expect(msg, contains('uhttpd-mod-ubus'));
      },
    );
  });
}
