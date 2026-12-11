// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/json_export/json_export_service.dart';
import 'package:yet_another_luci_app/screens/login_screen.dart';
import 'package:yet_another_luci_app/screens/manage_routers_screen.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/auth_service.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/services/network_config_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/state/controllers/session_controller.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';
import 'package:yet_another_luci_app/utils/logger.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';

class _CapturedAuthRequest {
  final Uri uri;
  final String method;
  final bool? followRedirects;
  final dynamic data;

  const _CapturedAuthRequest({
    required this.uri,
    required this.method,
    required this.followRedirects,
    required this.data,
  });
}

class _ScriptedAuthAdapter implements HttpClientAdapter {
  _ScriptedAuthAdapter(this.handler);
  final FutureOr<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => await handler(options);

  @override
  void close({bool force = false}) {}
}

class _DummyCert implements X509Certificate {
  _DummyCert(this._der);
  final Uint8List _der;

  @override
  Uint8List get der => _der;
  @override
  String get pem => '';
  @override
  Uint8List get sha1 => Uint8List(20);
  @override
  String get subject => 'CN=router.example.com';
  @override
  String get issuer => 'CN=Test';
  @override
  DateTime get startValidity => DateTime.utc(2025, 1, 1);
  @override
  DateTime get endValidity => DateTime.utc(2030, 1, 1);
}

ResponseBody _jsonBody(Map<String, dynamic> data, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(data),
    statusCode,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

ResponseBody _redirectBody(String location, {int statusCode = 302}) {
  return ResponseBody.fromString(
    '',
    statusCode,
    headers: {
      'location': [location],
    },
  );
}

RealApiService _createScriptedApi(
  List<_CapturedAuthRequest> requests,
  FutureOr<ResponseBody> Function(RequestOptions options) handler, {
  HttpClientManager? httpClientManager,
}) {
  return RealApiService(
    httpClientManager: httpClientManager,
    httpClientFactory: (_, _) {
      final dio = Dio();
      dio.httpClientAdapter = _ScriptedAuthAdapter((options) async {
        requests.add(
          _CapturedAuthRequest(
            uri: options.uri,
            method: options.method,
            followRedirects: options.followRedirects,
            data: options.data,
          ),
        );
        return await handler(options);
      });
      return dio;
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    await HttpClientManager().resetForTesting(clearStorageHooks: true);
    LocalNetworkPermissionService.isGrantedOverrideForTesting = null;
    SessionController.isIosOverrideForTesting = null;
    NetworkConfigService.getActiveLanInfoOverrideForTesting = () async => null;
    AppState.instance.setError(null);
    AppState.instance.setLastAuthResultForTesting(null);
  });

  tearDown(() async {
    LocalNetworkPermissionService.isGrantedOverrideForTesting = null;
    SessionController.isIosOverrideForTesting = null;
    NetworkConfigService.getActiveLanInfoOverrideForTesting = null;
    LuciToastManager.dismissAllLoading();
    AppState.instance.setError(null);
    AppState.instance.setLastAuthResultForTesting(null);
    await AppState.instance.setReviewerMode(false);
    await HttpClientManager().resetForTesting(clearStorageHooks: true);
  });

  group('Amendment 1 — Strict Redirect Security & Hop Caps', () {
    test(
      'HTTP to HTTPS redirect stops without silent auto-upgrade and reports httpsRequired',
      () async {
        final l10nEn = await AppLocalizations.delegate.load(const Locale('en'));
        final requests = <_CapturedAuthRequest>[];
        final api = _createScriptedApi(requests, (options) {
          if (options.uri.scheme == 'http') {
            return _redirectBody('https://192.168.1.1:8443/ubus');
          }
          if (options.uri.port == 8443 && options.uri.path == '/ubus') {
            return _jsonBody({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {'ubus_rpc_session': 'sid_custom_port_8443'},
              ],
            });
          }
          return ResponseBody.fromString('Not Found', 404);
        });

        final res = await api.authenticate(
          '192.168.1.1',
          'root',
          'secret',
          false,
        );
        expect(res.status, AuthStatus.unreachable);
        expect(res.failureCause, AuthFailureCause.httpsRequired);
        expect(res.errorHint, AuthErrorHint.httpsRedirectRequired);
        expect(res.sanitizedTechnicalDetail, 'HTTPS_REQUIRED_REDIRECT');
        expect(
          await SessionController.resolveAuthFailureMessage(res, l10nEn),
          startsWith(l10nEn.loginErrorHttpsRequired),
        );
        // HTTP pass must stop immediately without CGI form login or silent HTTPS upgrade
        expect(
          requests.where((r) => r.uri.scheme == 'http').map((r) => r.uri.path),
          equals(['/ubus']),
        );
        expect(requests.where((r) => r.uri.scheme == 'https'), isEmpty);

        // Explicit HTTPS on custom port succeeds
        final httpsRes = await api.authenticate(
          '192.168.1.1:8443',
          'root',
          'secret',
          true,
        );
        expect(httpsRes.isSuccess, isTrue);
        expect(httpsRes.actualUseHttps, isTrue);
        expect(httpsRes.token, 'sid_custom_port_8443');
      },
    );

    test('Cross-host redirect is rejected without sending credentials', () async {
      final requests = <_CapturedAuthRequest>[];
      final api = _createScriptedApi(requests, (options) {
        if (options.uri.host == '192.168.1.1' && options.uri.path == '/ubus') {
          return _redirectBody('https://evil.example.com/ubus');
        }
        fail(
          'Credentials must never be resent after cross-host redirect: ${options.uri}',
        );
      });

      final res = await api.authenticate(
        '192.168.1.1',
        'root',
        'secret',
        false,
      );
      expect(res.status, AuthStatus.unreachable);
      expect(res.failureCause, AuthFailureCause.unsafeRedirect);
      expect(res.errorHint, AuthErrorHint.unsafeRedirectCrossHost);
      expect(res.sanitizedTechnicalDetail, 'UNSAFE_REDIRECT_CROSS_HOST');
      expect(requests.length, 1);
      expect(requests.every((r) => r.uri.host == '192.168.1.1'), isTrue);

      // Also verify protocol-relative cross-host redirect `//other.local/ubus`
      final relRequests = <_CapturedAuthRequest>[];
      final relApi = _createScriptedApi(relRequests, (options) {
        return _redirectBody('//192.168.99.99/cgi-bin/luci');
      });
      final relRes = await relApi.authenticate(
        '192.168.1.1',
        'root',
        'pw',
        false,
      );
      expect(relRes.failureCause, AuthFailureCause.unsafeRedirect);
      expect(relRequests.length, 1);
    });

    test('HTTPS to HTTP downgrade redirect is rejected', () async {
      final requests = <_CapturedAuthRequest>[];
      final api = _createScriptedApi(requests, (options) {
        if (options.uri.scheme == 'http') {
          fail('HTTPS->HTTP downgrade request must never be transmitted');
        }
        return _redirectBody('http://192.168.1.1/cgi-bin/luci/');
      });

      final res = await api.authenticate('192.168.1.1', 'root', 'secret', true);
      expect(res.status, AuthStatus.unreachable);
      expect(res.failureCause, AuthFailureCause.unsafeRedirect);
      expect(res.errorHint, AuthErrorHint.unsafeRedirectDowngrade);
      expect(res.sanitizedTechnicalDetail, 'HTTPS_DOWNGRADE_REJECTED');
      expect(requests.length, 1);
      expect(requests.every((r) => r.uri.scheme == 'https'), isTrue);
    });

    test('Redirect chain stops after max 3 hops', () async {
      // 3 same-host hops -> succeeds on hop 3 destination
      final okRequests = <_CapturedAuthRequest>[];
      final okApi = _createScriptedApi(okRequests, (options) {
        switch (options.uri.path) {
          case '/ubus':
            return _redirectBody('/hop1');
          case '/hop1':
            return _redirectBody('/hop2');
          case '/hop2':
            return _redirectBody('/hop3');
          case '/hop3':
            return _jsonBody({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {'ubus_rpc_session': 'sid_after_3_hops'},
              ],
            });
          default:
            return ResponseBody.fromString('Not Found', 404);
        }
      });
      final okRes = await okApi.authenticate('192.168.1.1', 'root', 'pw', true);
      expect(okRes.isSuccess, isTrue);
      expect(okRes.token, 'sid_after_3_hops');

      // 4 hops -> MUST reject cleanly without ever issuing hop 4
      final failRequests = <_CapturedAuthRequest>[];
      final failApi = _createScriptedApi(failRequests, (options) {
        switch (options.uri.path) {
          case '/ubus':
            return _redirectBody('/hop1');
          case '/hop1':
            return _redirectBody('/hop2');
          case '/hop2':
            return _redirectBody('/hop3');
          case '/hop3':
            return _redirectBody('/hop4');
          case '/hop4':
            fail('4th redirect hop must never execute');
          default:
            return ResponseBody.fromString('Not Found', 404);
        }
      });
      final failRes = await failApi.authenticate(
        '192.168.1.1',
        'root',
        'pw',
        true,
      );
      expect(failRes.status, AuthStatus.unreachable);
      expect(failRes.failureCause, AuthFailureCause.unsafeRedirect);
      expect(failRes.errorHint, AuthErrorHint.unsafeRedirectTooManyHops);
      expect(failRes.sanitizedTechnicalDetail, 'UNSAFE_REDIRECT_MAX_HOPS');
      expect(failRequests.any((r) => r.uri.path == '/hop4'), isFalse);
    });

    test(
      'Credentials are never resent across schemes or hosts when Step 2 CGI or Step 3 RPC sees redirects',
      () async {
        final requests = <_CapturedAuthRequest>[];
        const secretPw = 'super_secret_pw_99';
        final api = _createScriptedApi(requests, (options) {
          if (options.uri.scheme == 'https') {
            fail(
              'Automatic cross-scheme replay must never run after Step 4 removal',
            );
          }
          if (options.uri.host != '192.168.1.1') {
            fail(
              'Cross-host redirect target must never receive credentials: ${options.uri}',
            );
          }
          if (options.uri.path == '/ubus' ||
              options.uri.path == '/cgi-bin/luci/admin/ubus') {
            return ResponseBody.fromString('Not Found', 404);
          }
          if (options.uri.path == '/cgi-bin/luci/') {
            // Step 2 receives HTTP->HTTPS redirect; Step 3 and HTTPS must NEVER run after this
            return _redirectBody('https://192.168.1.1/cgi-bin/luci/');
          }
          fail(
            'Unexpected follow-up request with credentials after redirect: ${options.uri}',
          );
        });

        final res = await api.authenticate(
          '192.168.1.1',
          'root',
          secretPw,
          false,
        );
        expect(res.status, AuthStatus.unreachable);
        expect(res.failureCause, AuthFailureCause.httpsRequired);
        expect(res.errorHint, AuthErrorHint.httpsRedirectRequired);
        expect(requests.where((r) => r.uri.scheme == 'https'), isEmpty);
        expect(
          requests.any((r) => r.uri.path == '/cgi-bin/luci/rpc/auth'),
          isFalse,
        );
        expect(requests.any((r) => r.uri.path == '/cgi-bin/luci'), isFalse);
      },
    );
  });

  group('Amendment 2 & Exception-First Auth Diagnostics', () {
    test(
      'RealApiService maps HandshakeException to tlsError without HTTP downgrade',
      () async {
        final manager = HttpClientManager();
        await manager.resetForTesting(clearStorageHooks: true);

        // Case A: Curve / handshake error
        final curveRequests = <_CapturedAuthRequest>[];
        final curveApi = _createScriptedApi(curveRequests, (options) {
          if (options.uri.scheme == 'http') {
            fail('TLS error on HTTPS must never downgrade to HTTP');
          }
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'TLS failure',
            error: const HandshakeException(
              'HANDSHAKE_FAILURE_ON_CLIENT_HELLO: unsupported curve P-521',
            ),
          );
        }, httpClientManager: manager);

        final curveRes = await curveApi.authenticate(
          'router.example.com',
          'root',
          'pw',
          true,
        );
        expect(curveRes.status, AuthStatus.tlsError);
        expect(curveRes.failureCause, AuthFailureCause.tlsHandshakeFailed);
        expect(curveRes.errorHint, AuthErrorHint.tlsUnsupportedCurve);
        expect(curveRequests.every((r) => r.uri.scheme == 'https'), isTrue);

        // Case B: KEY_USAGE_BIT_INCORRECT hint refinement
        final keyUsageApi = _createScriptedApi([], (options) {
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'TLS failure',
            error: const TlsException('KEY_USAGE_BIT_INCORRECT'),
          );
        }, httpClientManager: manager);
        final kuRes = await keyUsageApi.authenticate(
          'router.example.com',
          'root',
          'pw',
          true,
        );
        expect(kuRes.status, AuthStatus.tlsError);
        expect(kuRes.errorHint, AuthErrorHint.tlsKeyUsage);
        expect(kuRes.sanitizedTechnicalDetail, 'KEY_USAGE_BIT_INCORRECT');

        // Case C: Pending untrusted cert rejected during handshake
        manager.evaluateCertificate(
          targetHost: 'public.router.test:443',
          cert: _DummyCert(Uint8List.fromList([1, 2, 3, 4])),
          certHost: 'public.router.test',
          port: 443,
        );
        final pendingApi = _createScriptedApi([], (options) {
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'Untrusted cert',
            error: const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
          );
        }, httpClientManager: manager);
        final pendingRes = await pendingApi.authenticate(
          'public.router.test',
          'root',
          'pw',
          true,
        );
        expect(pendingRes.status, AuthStatus.tlsError);
        expect(
          pendingRes.failureCause,
          AuthFailureCause.tlsCertificateRejected,
        );
        expect(pendingRes.errorHint, AuthErrorHint.tlsCertificateUntrusted);
      },
    );

    test(
      'Exception-type classification distinguishes timeout proxy server and socket errors with hostUnreachable default',
      () async {
        // Timeout -> AuthStatus.unreachable + timeout cause
        final timeoutApi = _createScriptedApi([], (options) {
          throw DioException.connectionTimeout(
            requestOptions: options,
            timeout: const Duration(seconds: 5),
          );
        });
        final tRes = await timeoutApi.authenticate(
          '192.168.1.1',
          'root',
          'pw',
          true,
        );
        expect(tRes.status, AuthStatus.unreachable);
        expect(tRes.failureCause, AuthFailureCause.timeout);

        // HttpException proxy -> proxyError
        final proxyApi = _createScriptedApi([], (options) {
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'Proxy error',
            error: const HttpException('HTTP proxy tunnel failed: 502'),
          );
        });
        final pRes = await proxyApi.authenticate(
          '192.168.1.1',
          'root',
          'pw',
          true,
        );
        expect(pRes.status, AuthStatus.unreachable);
        expect(pRes.failureCause, AuthFailureCause.proxyError);

        // Server HTTP 500 -> serverError
        final serverApi = _createScriptedApi([], (options) {
          throw DioException.badResponse(
            statusCode: 500,
            requestOptions: options,
            response: Response(requestOptions: options, statusCode: 500),
          );
        });
        final sRes = await serverApi.authenticate(
          '192.168.1.1',
          'root',
          'pw',
          true,
        );
        expect(sRes.status, AuthStatus.unreachable);
        expect(sRes.failureCause, AuthFailureCause.serverError);

        // SocketException ECONNREFUSED (errno 111) -> default failureCause IS hostUnreachable; errno picks hint only
        final refusedApi = _createScriptedApi([], (options) {
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'refused',
            error: const SocketException(
              'Connection refused',
              osError: OSError('Connection refused', 111),
            ),
          );
        });
        final rRes = await refusedApi.authenticate(
          '192.168.1.1',
          'root',
          'pw',
          true,
        );
        expect(rRes.status, AuthStatus.unreachable);
        expect(rRes.failureCause, AuthFailureCause.hostUnreachable);
        expect(rRes.errorHint, AuthErrorHint.connectionRefused);
        expect(rRes.sanitizedTechnicalDetail, 'ECONNREFUSED');

        // SocketException EPERM (errno 1) -> default failureCause IS hostUnreachable; errno picks permissionBlocked hint only
        final epermApi = _createScriptedApi([], (options) {
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'perm',
            error: const SocketException(
              'Operation not permitted',
              osError: OSError('Operation not permitted', 1),
            ),
          );
        });
        final eRes = await epermApi.authenticate(
          '192.168.1.1',
          'root',
          'pw',
          true,
        );
        expect(eRes.status, AuthStatus.unreachable);
        expect(eRes.failureCause, AuthFailureCause.hostUnreachable);
        expect(eRes.errorHint, AuthErrorHint.permissionBlocked);
        expect(eRes.sanitizedTechnicalDetail, 'EPERM');
      },
    );

    testWidgets(
      'LocalNetworkPermission message appears ONLY when isGranted returns false on Android and iOS in Login and ManageRouters',
      (tester) async {
        final l10nEn = await AppLocalizations.delegate.load(const Locale('en'));

        const epermResult = AuthResult(
          status: AuthStatus.unreachable,
          failureCause: AuthFailureCause.hostUnreachable,
          errorHint: AuthErrorHint.permissionBlocked,
          technicalDetail: 'EPERM',
        );

        // 1. Unit verification across Android & iOS when isGranted == true vs false
        for (final isIos in [false, true]) {
          SessionController.isIosOverrideForTesting = isIos;

          LocalNetworkPermissionService.isGrantedOverrideForTesting =
              () async => true;
          final msgGranted = await SessionController.resolveAuthFailureMessage(
            epermResult,
            l10nEn,
          );
          expect(
            msgGranted.toLowerCase(),
            isNot(contains('permission required')),
          );
          expect(
            msgGranted.toLowerCase(),
            isNot(contains('grant local network permission')),
          );
          expect(msgGranted, contains(l10nEn.loginErrorBlockedHint));

          LocalNetworkPermissionService.isGrantedOverrideForTesting =
              () async => false;
          final msgDenied = await SessionController.resolveAuthFailureMessage(
            epermResult,
            l10nEn,
          );
          expect(
            msgDenied,
            equals(
              isIos
                  ? l10nEn.localNetworkPermissionRequiredIos
                  : l10nEn.localNetworkPermissionRequiredAndroid,
            ),
          );
        }

        // 2. LoginScreen widget verification (Android & iOS EPERM)
        final appState = AppState.instance;
        final epermApi = _createScriptedApi([], (options) {
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'eperm',
            error: const SocketException(
              'Operation not permitted',
              osError: OSError('Operation not permitted', 1),
            ),
          );
        });
        appState.setApiServiceForTesting(epermApi);
        appState.setAuthServiceForTesting(RealAuthService(epermApi));

        SessionController.isIosOverrideForTesting = false;
        LocalNetworkPermissionService.isGrantedOverrideForTesting = () async =>
            false;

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
                initialPassword: 'pw',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final connectBtn = find.byKey(const ValueKey('login_connect_btn'));
        await tester.ensureVisible(connectBtn);
        await tester.tap(connectBtn);
        await tester.pumpAndSettle();

        expect(
          find.textContaining(l10nEn.localNetworkPermissionRequiredAndroid),
          findsWidgets,
        );

        // Switch to iOS with isGranted() == true: MUST NOT show permission prompt!
        SessionController.isIosOverrideForTesting = true;
        LocalNetworkPermissionService.isGrantedOverrideForTesting = () async =>
            true;
        await tester.ensureVisible(connectBtn);
        await tester.tap(connectBtn);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Local network permission required'),
          findsNothing,
        );
        expect(appState.errorMessage, contains(l10nEn.loginErrorBlockedHint));
        expect(find.textContaining(l10nEn.loginErrorBlockedHint), findsWidgets);

        LuciToastManager.dismissAllLoading();
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2100)),
        );

        // 3. ManageRoutersScreen Add Router + Switch Router verification
        await appState.setReviewerMode(false);
        for (final r in List.of(appState.routers)) {
          await appState.removeRouter(r.id);
        }
        await appState.addRouter(
          model.Router(
            id: 'https://192.168.1.99-root',
            ipAddress: '192.168.1.99',
            username: 'root',
            password: 'pw',
            useHttps: true,
            name: 'PrimaryGW',
          ),
        );
        await appState.addRouter(
          model.Router(
            id: 'https://192.168.1.1-root',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'pw',
            useHttps: true,
            name: 'SavedGW',
          ),
        );

        appState.setApiServiceForTesting(epermApi);
        appState.setAuthServiceForTesting(RealAuthService(epermApi));

        LocalNetworkPermissionService.isGrantedOverrideForTesting = () async =>
            false;
        SessionController.isIosOverrideForTesting = false;

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ManageRoutersScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap unselected router card to switch -> surfaces Android permission error (not loginFailedSession)
        await tester.tap(find.text('PrimaryGW'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          appState.errorMessage,
          equals(l10nEn.localNetworkPermissionRequiredAndroid),
        );
        expect(
          find.textContaining(l10nEn.localNetworkPermissionRequiredAndroid),
          findsWidgets,
        );
        await tester.pumpAndSettle();
        LuciToastManager.dismissAll();
        await tester.pump(const Duration(seconds: 6));

        // Open Add Router dialog and submit on iOS with isGranted == false -> iOS permission message
        SessionController.isIosOverrideForTesting = true;
        final addRouterBtn = find.text(l10nEn.addRouterButton);
        await tester.ensureVisible(addRouterBtn);
        await tester.tap(addRouterBtn);
        await tester.pumpAndSettle();

        final textFields = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextFormField),
        );
        await tester.enterText(textFields.at(1), '192.168.1.2');
        await tester.enterText(textFields.at(2), 'root');
        await tester.enterText(textFields.at(3), 'pw');
        final dialogSubmitBtn = find.widgetWithText(
          ElevatedButton,
          l10nEn.actionAdd,
        );
        await tester.ensureVisible(dialogSubmitBtn);
        await tester.tap(dialogSubmitBtn);
        await tester.pumpAndSettle();

        expect(
          find.textContaining(l10nEn.localNetworkPermissionRequiredIos),
          findsWidgets,
        );

        // Toggle isGranted == true inside Add Router dialog -> permission message disappears cleanly
        LocalNetworkPermissionService.isGrantedOverrideForTesting = () async =>
            true;
        await tester.ensureVisible(dialogSubmitBtn);
        await tester.tap(dialogSubmitBtn);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Local network permission required'),
          findsNothing,
        );
        expect(appState.errorMessage, contains(l10nEn.loginErrorBlockedHint));
        expect(find.textContaining(l10nEn.loginErrorBlockedHint), findsWidgets);

        LuciToastManager.dismissAllLoading();
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 6));
      },
    );

    test(
      'All AuthStatus variants handled cleanly without wrong default branches',
      () async {
        final l10nEn = await AppLocalizations.delegate.load(const Locale('en'));
        LocalNetworkPermissionService.isGrantedOverrideForTesting = () async =>
            true;

        for (final status in AuthStatus.values) {
          final result = switch (status) {
            AuthStatus.success => AuthResult.success('sid'),
            AuthStatus.invalidCredentials => AuthResult.invalidCredentials(),
            AuthStatus.unreachable => AuthResult.unreachable(),
            AuthStatus.missingUbusEndpoint => AuthResult.missingUbusEndpoint(),
            AuthStatus.tlsError => AuthResult.tlsError(
              technicalDetail: 'TLS_HANDSHAKE_FAILED',
            ),
            AuthStatus.unknownError => AuthResult.unknownError(
              'Opaque failure',
            ),
          };

          // 1. SessionController mapping for every AuthStatus value
          final sessionMsg = await SessionController.resolveAuthFailureMessage(
            result,
            l10nEn,
          );
          if (status == AuthStatus.tlsError) {
            expect(sessionMsg, contains('TLS'));
            expect(sessionMsg, isNot(equals(l10nEn.loginInvalidCredentials)));
          }

          // 2. AppState post-SSH verification failure mapping for every AuthStatus value
          final repairRes = AppState.describePostRepairVerifyFailure(
            lastVerifyResult: result,
            lastVerifyError: null,
            ipAddress: '192.168.1.1',
            cleanHost: '192.168.1.1',
            sshPort: 22,
          );
          if (status == AuthStatus.tlsError) {
            expect(
              repairRes.diagnosticMessage,
              contains('TLS verification failed'),
            );
          }
          if (status == AuthStatus.unreachable) {
            expect(repairRes.diagnosticMessage, contains('unreachable'));
          }
          if (status == AuthStatus.invalidCredentials) {
            expect(
              repairRes.diagnosticMessage,
              contains('rejected your username or password'),
            );
          }
          if (status == AuthStatus.missingUbusEndpoint) {
            expect(repairRes.diagnosticMessage, contains('HTTP 404/405'));
          }
        }
      },
    );
  });

  group(
    'Amendment 5 — technicalDetail Sanitization Across Logs, Exports & Clipboard',
    () {
      test(
        'technicalDetail is strictly sanitized and never leaks secrets to logs exports or clipboard',
        () async {
          const secretPassword = 'SuperSecretPassword!987';
          const sensitiveUrl =
              'https://root:$secretPassword@172.16.0.1:8443/ubus?stok=deadbeef';

          // 1. Direct sanitizer checks
          expect(
            AuthDiagnosticsSanitizer.sanitizeTechnicalDetail(sensitiveUrl),
            isNull,
          );
          expect(
            AuthDiagnosticsSanitizer.sanitizeTechnicalDetail(
              '172.16.0.1 failed',
            ),
            isNull,
          );
          expect(
            AuthDiagnosticsSanitizer.sanitizeTechnicalDetail(
              'password=$secretPassword',
            ),
            isNull,
          );
          expect(
            AuthDiagnosticsSanitizer.sanitizeTechnicalDetail('fd00::1 timeout'),
            isNull,
          );
          expect(
            AuthDiagnosticsSanitizer.sanitizeTechnicalDetail(
              'tls_handshake_failed',
            ),
            equals('TLS_HANDSHAKE_FAILED'),
          );

          final leakedMsg = AuthResult.tlsError(technicalDetail: sensitiveUrl);
          expect(leakedMsg.technicalDetail, isNull);
          expect(leakedMsg.sanitizedTechnicalDetail, isNull);

          // 2. RealApiService error capture + Zone log check + Export + Clipboard redaction
          final capturedLogs = <String>[];
          final api = _createScriptedApi([], (options) {
            throw DioException.connectionError(
              requestOptions: options,
              reason: 'Failed contacting $sensitiveUrl with sysauth=abc123def',
              error: const HandshakeException(
                'HANDSHAKE_FAILURE_ON_CLIENT_HELLO for https://172.16.0.1:8443/ubus password=$secretPassword',
              ),
            );
          });

          late AuthResult authRes;
          await runZoned(
            () async {
              authRes = await api.authenticate(
                '172.16.0.1:8443',
                'root',
                secretPassword,
                true,
              );
            },
            zoneSpecification: ZoneSpecification(
              print: (self, parent, zone, line) {
                capturedLogs.add(line);
              },
            ),
          );

          expect(authRes.status, AuthStatus.tlsError);
          expect(authRes.technicalDetail, equals('TLS_HANDSHAKE_FAILED'));
          expect(authRes.errorMessage, isNot(contains(secretPassword)));
          expect(authRes.errorMessage, isNot(contains('172.16.0.1')));

          final resolvedText =
              await SessionController.resolveAuthFailureMessage(authRes, null);
          expect(resolvedText, isNot(contains(secretPassword)));
          expect(resolvedText, isNot(contains('172.16.0.1')));
          expect(resolvedText, isNot(contains('https://')));

          // Sanitized message if copied to clipboard or redacted logs
          final redactedLog = AuthDiagnosticsSanitizer.redactSensitiveText(
            'Error on $sensitiveUrl with password=$secretPassword and fd00::1',
          );
          expect(redactedLog, isNot(contains(secretPassword)));
          expect(redactedLog, isNot(contains('172.16.0.1')));
          expect(redactedLog, isNot(contains('https://')));
          expect(redactedLog, isNot(contains('fd00::1')));
          for (final entry in capturedLogs) {
            expect(entry, isNot(contains(secretPassword)));
          }

          // Clipboard & JSON Export must never receive raw secrets or unsanitized technicalDetail
          final clipboardPayloads = <String>[];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, (call) async {
                if (call.method == 'Clipboard.setData') {
                  final args = call.arguments as Map<Object?, Object?>?;
                  clipboardPayloads.add(args?['text']?.toString() ?? '');
                }
                return null;
              });
          addTearDown(() {
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(SystemChannels.platform, null);
          });
          await Clipboard.setData(ClipboardData(text: redactedLog));
          expect(clipboardPayloads.single, isNot(contains(secretPassword)));
          expect(clipboardPayloads.single, isNot(contains('172.16.0.1')));

          PackageInfo.setMockInitialValues(
            appName: 'Yet Another LuCI App',
            packageName: 'com.nightcode.luci',
            version: '2.8.14',
            buildNumber: '238',
            buildSignature: '',
          );
          final exportDoc = await ConfigExportService.buildAllCategoriesExport(
            AppState.instance,
          );
          final exportJson = jsonEncode(exportDoc);
          expect(exportJson, isNot(contains('TLS_HANDSHAKE_FAILED')));
          expect(exportJson, isNot(contains(secretPassword)));
          Logger.info('Diagnostic sanitization verified without leaks');
        },
      );
    },
  );
}
