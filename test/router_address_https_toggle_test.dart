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
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/adguard_home/models/adguard_models.dart';
import 'package:yet_another_luci_app/screens/login_screen.dart';
import 'package:yet_another_luci_app/screens/manage_routers_screen.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/auth_service.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/services/mock_ssh_service.dart';
import 'package:yet_another_luci_app/services/network_config_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/state/controllers/session_controller.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';
import 'package:yet_another_luci_app/utils/router_address_formatter.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';

class _CapturedRequest {
  final Uri uri;
  final String method;

  const _CapturedRequest({required this.uri, required this.method});
}

class _ScriptedAdapter implements HttpClientAdapter {
  _ScriptedAdapter(this.handler);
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

ResponseBody _jsonResponse(Map<String, dynamic> body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

RealApiService _createScriptedApi(
  List<_CapturedRequest> requests,
  FutureOr<ResponseBody> Function(RequestOptions options) handler,
) {
  return RealApiService(
    httpClientFactory: (_, _) {
      final dio = Dio();
      dio.httpClientAdapter = _ScriptedAdapter((options) async {
        requests.add(
          _CapturedRequest(uri: options.uri, method: options.method),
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
    PackageInfo.setMockInitialValues(
      appName: 'Yet Another LuCI App',
      packageName: 'io.github.nightcodex7.yala',
      version: '2.8.15',
      buildNumber: '1',
      buildSignature: '',
    );
    await HttpClientManager().resetForTesting(clearStorageHooks: true);
    LocalNetworkPermissionService.isGrantedOverrideForTesting = () async =>
        true;
    SessionController.isIosOverrideForTesting = false;
    NetworkConfigService.getActiveLanInfoOverrideForTesting = () async => null;

    final appState = AppState.instance;
    await appState.logout();
    await appState.setReviewerMode(false);
    for (final r in List.of(appState.routers)) {
      await appState.removeRouter(r.id);
    }
    appState.setError(null);
    appState.setLastAuthResultForTesting(null);
  });

  tearDown(() async {
    LocalNetworkPermissionService.isGrantedOverrideForTesting = null;
    SessionController.isIosOverrideForTesting = null;
    NetworkConfigService.getActiveLanInfoOverrideForTesting = null;
    LuciToastManager.dismissAllLoading();
    LuciToastManager.dismissAll();
    final appState = AppState.instance;
    await appState.logout();
    await appState.setReviewerMode(false);
    for (final r in List.of(appState.routers)) {
      await appState.removeRouter(r.id);
    }
    appState.setError(null);
    appState.setLastAuthResultForTesting(null);
  });

  group('RouterAddressFormatter scheme stripping & port preservation', () {
    test(
      'Strips https:// and http:// prefixes while preserving custom ports and IPv6 brackets',
      () {
        final httpsWithPort = RouterAddressFormatter.extractSchemeOnInput(
          'https://192.168.1.1:22',
        );
        expect(httpsWithPort.didStripPrefix, isTrue);
        expect(httpsWithPort.explicitUseHttps, isTrue);
        expect(httpsWithPort.formattedAddress, equals('192.168.1.1:22'));

        final httpWithPort = RouterAddressFormatter.extractSchemeOnInput(
          'http://192.168.1.1:22',
        );
        expect(httpWithPort.didStripPrefix, isTrue);
        expect(httpWithPort.explicitUseHttps, isFalse);
        expect(httpWithPort.formattedAddress, equals('192.168.1.1:22'));

        final upperHttpsPath = RouterAddressFormatter.extractSchemeOnInput(
          '  HTTPS://10.0.0.100:8080/cgi-bin/luci  ',
        );
        expect(upperHttpsPath.didStripPrefix, isTrue);
        expect(upperHttpsPath.explicitUseHttps, isTrue);
        expect(upperHttpsPath.formattedAddress, equals('10.0.0.100:8080'));

        final ipv6Port = RouterAddressFormatter.extractSchemeOnInput(
          'https://[fd00::1]:8443',
        );
        expect(ipv6Port.didStripPrefix, isTrue);
        expect(ipv6Port.explicitUseHttps, isTrue);
        expect(ipv6Port.formattedAddress, equals('[fd00::1]:8443'));

        // Incomplete prefix while typing manually must not wipe text prematurely
        final incomplete = RouterAddressFormatter.extractSchemeOnInput(
          'https://',
        );
        expect(incomplete.didStripPrefix, isFalse);
        expect(incomplete.explicitUseHttps, isNull);
        expect(incomplete.formattedAddress, equals('https://'));
      },
    );

    test(
      'resolveEndpoint obeys explicit toggle instead of guessing HTTPS from ports',
      () {
        final httpOnCustomPort = RouterAddressFormatter.resolveEndpoint(
          '192.168.1.1:22',
          useHttps: false,
        );
        expect(httpOnCustomPort.isValid, isTrue);
        expect(httpOnCustomPort.useHttps, isFalse);
        expect(httpOnCustomPort.hostWithPort, equals('192.168.1.1:22'));
        expect(httpOnCustomPort.displayUrl, equals('http://192.168.1.1:22'));

        final httpsOnCustomPort = RouterAddressFormatter.resolveEndpoint(
          '192.168.1.1:22',
          useHttps: true,
        );
        expect(httpsOnCustomPort.isValid, isTrue);
        expect(httpsOnCustomPort.useHttps, isTrue);
        expect(httpsOnCustomPort.hostWithPort, equals('192.168.1.1:22'));
        expect(httpsOnCustomPort.displayUrl, equals('https://192.168.1.1:22'));

        final httpOn8443 = RouterAddressFormatter.resolveEndpoint(
          '192.168.1.1:8443',
          useHttps: false,
        );
        expect(httpOn8443.isValid, isTrue);
        expect(httpOn8443.useHttps, isFalse);
        expect(httpOn8443.hostWithPort, equals('192.168.1.1:8443'));
        expect(httpOn8443.displayUrl, equals('http://192.168.1.1:8443'));
      },
    );
  });

  group('Attached HTTPS toggle UI & typed/pasted prefix handling', () {
    testWidgets(
      'LoginScreen renders attached HTTPS toggle flush below IP field without overflow on small & large-text screens',
      (tester) async {
        tester.view.physicalSize = const Size(360, 520);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(1.45)),
                child: LoginScreen(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final ipFieldFinder = find.byKey(const ValueKey('login_ip_field'));
        final toggleRowFinder = find.byKey(
          const ValueKey('login_https_toggle_row'),
        );
        final expandToggleFinder = find.byKey(
          const ValueKey('login_https_expand_toggle'),
        );
        final collapseToggleFinder = find.byKey(
          const ValueKey('login_https_collapse_btn'),
        );
        final toggleFinder = find.byKey(const ValueKey('login_https_toggle'));

        expect(ipFieldFinder, findsOneWidget);
        expect(toggleRowFinder, findsOneWidget);
        // Starts collapsed and defaulted OFF, centered showing only 'HTTP'
        expect(expandToggleFinder, findsOneWidget);
        expect(toggleFinder, findsNothing);
        final collapsedHttpFinder = find.descendant(
          of: toggleRowFinder,
          matching: find.text('HTTP'),
        );
        expect(collapsedHttpFinder, findsOneWidget);
        expect(
          find.descendant(
            of: toggleRowFinder,
            matching: find.textContaining('Use HTTPS'),
          ),
          findsNothing,
        );
        expect(
          tester.getCenter(collapsedHttpFinder).dx,
          closeTo(tester.getCenter(toggleRowFinder).dx, 2.0),
        );

        // Toggle strip sits directly attached underneath the IP field (zero gap) and is compact
        final ipRect = tester.getRect(ipFieldFinder);
        final rowRect = tester.getRect(toggleRowFinder);
        expect(rowRect.top, closeTo(ipRect.bottom, 1.5));
        expect(rowRect.height, lessThanOrEqualTo(28.0));

        // Expand collapsible HTTPS bar -> switch is OFF by default
        await tester.ensureVisible(expandToggleFinder);
        await tester.tap(expandToggleFinder);
        await tester.pumpAndSettle();
        expect(toggleFinder, findsOneWidget);
        expect(collapseToggleFinder, findsOneWidget);
        expect(tester.widget<Switch>(toggleFinder).value, isFalse);

        // Collapse again works cleanly
        await tester.ensureVisible(collapseToggleFinder);
        await tester.tap(collapseToggleFinder);
        await tester.pumpAndSettle();
        expect(expandToggleFinder, findsOneWidget);
        expect(toggleFinder, findsNothing);

        // Typing https:// with custom port flips toggle ON, auto-expands, and strips only scheme
        await tester.enterText(ipFieldFinder, 'https://192.168.1.1:22');
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextFormField>(ipFieldFinder).controller!.text,
          equals('192.168.1.1:22'),
        );
        expect(toggleFinder, findsOneWidget);
        expect(tester.widget<Switch>(toggleFinder).value, isTrue);

        // Typing http:// flips toggle OFF while preserving :22 port
        await tester.enterText(ipFieldFinder, 'http://192.168.1.1:22');
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextFormField>(ipFieldFinder).controller!.text,
          equals('192.168.1.1:22'),
        );
        expect(tester.widget<Switch>(toggleFinder).value, isFalse);

        // Pasting IPv6 with port keeps [fd00::1]:8443 and enables HTTPS
        await tester.enterText(ipFieldFinder, 'https://[fd00::1]:8443');
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextFormField>(ipFieldFinder).controller!.text,
          equals('[fd00::1]:8443'),
        );
        expect(tester.widget<Switch>(toggleFinder).value, isTrue);

        // Collapsing while HTTPS is ON shows only centered 'HTTPS'
        await tester.ensureVisible(collapseToggleFinder);
        await tester.tap(collapseToggleFinder);
        await tester.pumpAndSettle();
        final collapsedHttpsFinder = find.descendant(
          of: toggleRowFinder,
          matching: find.text('HTTPS'),
        );
        expect(collapsedHttpsFinder, findsOneWidget);
        expect(
          find.descendant(
            of: toggleRowFinder,
            matching: find.textContaining('Use HTTPS'),
          ),
          findsNothing,
        );
        expect(
          tester.getCenter(collapsedHttpsFinder).dx,
          closeTo(tester.getCenter(toggleRowFinder).dx, 2.0),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Toggling HTTPS on a saved router in LoginScreen updates existing profile in-place with zero duplicate and migrates AdGuard keys',
      (tester) async {
        tester.view.physicalSize = const Size(480, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final appState = AppState.instance;
        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(),
        );
        final oldRouter = model.Router(
          id: 'http://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'saved-password',
          useHttps: false,
          name: 'TestLab',
          lastKnownHostname: 'OpenWrt-Lab',
        );
        await appState.addRouter(oldRouter);

        final storage = SecureStorageService();
        final aghProfile = AdGuardInstanceProfile.local(
          routerId: oldRouter.id,
          host: '10.0.0.100',
        );
        await storage.saveAdGuardProfiles([aghProfile]);
        await storage.saveAdGuardCredentialsForInstance(
          aghProfile.id,
          'agh_user',
          'agh_pass',
        );
        await storage.saveActiveAdGuardProfileId(oldRouter.id, aghProfile.id);

        final requests = <_CapturedRequest>[];
        final api = _createScriptedApi(requests, (options) {
          if (options.uri.scheme == 'http') {
            return ResponseBody.fromString(
              '',
              307,
              headers: {
                'location': ['https://10.0.0.100${options.uri.path}'],
              },
            );
          }
          if (options.uri.path == '/ubus') {
            final payload = jsonDecode(options.data as String);
            final params = payload is Map ? payload['params'] as List? : null;
            final method = (params != null && params.length > 2)
                ? params[2]
                : null;
            if (method == 'login') {
              return _jsonResponse({
                'jsonrpc': '2.0',
                'id': 1,
                'result': [
                  0,
                  {'ubus_rpc_session': 'sid_https_updated_01'},
                ],
              });
            }
            return _jsonResponse({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [0, {}],
            });
          }
          return ResponseBody.fromString('Not Found', 404);
        });
        appState.setApiServiceForTesting(api);
        appState.setAuthServiceForTesting(RealAuthService(api));

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: LoginScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Saved HTTPS state initially matches HTTP profile (false) and starts collapsed
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('login_ip_field')),
              )
              .controller!
              .text,
          equals('10.0.0.100'),
        );
        final expandFinder = find.byKey(
          const ValueKey('login_https_expand_toggle'),
        );
        expect(expandFinder, findsOneWidget);
        await tester.ensureVisible(expandFinder);
        await tester.tap(expandFinder);
        await tester.pumpAndSettle();

        final toggleFinder = find.byKey(const ValueKey('login_https_toggle'));
        expect(tester.widget<Switch>(toggleFinder).value, isFalse);

        // User enables HTTPS via the attached toggle
        await tester.ensureVisible(toggleFinder);
        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(toggleFinder).value, isTrue);

        // Connect using explicit HTTPS without auto-upgrade or creating duplicates
        final connectBtn = find.byKey(const ValueKey('login_connect_btn'));
        await tester.ensureVisible(connectBtn);
        await tester.tap(connectBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        // Exactly ONE router profile exists, updated in-place from HTTP to HTTPS
        expect(appState.errorMessage, isNull);
        expect(appState.routers.length, equals(1));
        final updated = appState.routers.single;
        expect(updated.id, equals('https://10.0.0.100-root'));
        expect(updated.ipAddress, equals('10.0.0.100'));
        expect(updated.username, equals('root'));
        expect(updated.useHttps, isTrue);
        expect(updated.name, equals('TestLab'));
        expect(updated.lastKnownHostname, equals('OpenWrt-Lab'));
        expect(requests.where((r) => r.uri.scheme == 'https'), isNotEmpty);
        expect(requests.where((r) => r.uri.scheme == 'http'), isEmpty);

        // AdGuard profile & scoped credentials migrated to new router ID
        final migratedProfiles = await storage.getAdGuardProfiles();
        expect(migratedProfiles.length, equals(1));
        expect(migratedProfiles.single.routerId, equals(updated.id));
        expect(migratedProfiles.single.id, equals('local_${updated.id}'));
        expect(
          await storage.getActiveAdGuardProfileId(updated.id),
          equals('local_${updated.id}'),
        );
        final migratedCredsRaw = await storage.readValue(
          'agh_creds_local_${updated.id}',
        );
        expect(migratedCredsRaw, isNotNull);
        final migratedCreds = jsonDecode(migratedCredsRaw!) as Map;
        expect(migratedCreds['username'], equals('agh_user'));
        expect(migratedCreds['password'], equals('agh_pass'));
        expect(
          await storage.readValue('agh_creds_local_${oldRouter.id}'),
          isNull,
        );
      },
    );

    testWidgets(
      'ManageRoutersScreen Edit & Add dialogs expose attached HTTPS toggle and update profiles without duplicates',
      (tester) async {
        tester.view.physicalSize = const Size(480, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final appState = AppState.instance;
        final saved = model.Router(
          id: 'https://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'pw',
          useHttps: true,
          name: 'LabGW',
        );
        await appState.addRouter(saved);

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

        // Open Edit dialog for saved HTTPS profile -> IP field has no 'https://' prefix and toggle is ON
        final editBtn = find.byIcon(Icons.edit_outlined).first;
        await tester.ensureVisible(editBtn);
        await tester.tap(editBtn);
        await tester.pumpAndSettle();

        final editIpFinder = find.byKey(const ValueKey('edit_router_ip_field'));
        final editExpandFinder = find.byKey(
          const ValueKey('edit_router_https_expand_toggle'),
        );
        final editToggleFinder = find.byKey(
          const ValueKey('edit_router_https_toggle'),
        );
        expect(
          tester.widget<TextFormField>(editIpFinder).controller!.text,
          equals('10.0.0.100'),
        );
        expect(editExpandFinder, findsOneWidget);
        expect(editToggleFinder, findsNothing);

        await tester.ensureVisible(editExpandFinder);
        await tester.tap(editExpandFinder);
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(editToggleFinder).value, isTrue);
        final editToggleRowFinder = find.byKey(
          const ValueKey('edit_router_https_toggle_row'),
        );
        expect(
          find.descendant(
            of: editToggleRowFinder,
            matching: find.text('Use HTTPS'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: editToggleRowFinder,
            matching: find.text('HTTPS'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(of: editToggleRowFinder, matching: find.text('HTTP')),
          findsNothing,
        );

        // Enter http://10.0.0.100:8080 -> toggle flips OFF and :8080 stays intact
        await tester.enterText(editIpFinder, 'http://10.0.0.100:8080');
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextFormField>(editIpFinder).controller!.text,
          equals('10.0.0.100:8080'),
        );
        expect(tester.widget<Switch>(editToggleFinder).value, isFalse);
        expect(
          find.descendant(of: editToggleRowFinder, matching: find.text('HTTP')),
          findsNothing,
        );

        final saveBtn = find.widgetWithText(FilledButton, 'Save');
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(appState.routers.length, equals(1));
        expect(
          appState.routers.single.id,
          equals('http://10.0.0.100:8080-root'),
        );
        expect(appState.routers.single.useHttps, isFalse);
        expect(appState.routers.single.ipAddress, equals('10.0.0.100:8080'));

        // Also check Add Router dialog starts collapsed/OFF and strips prefix with port
        final addBtn = find.byIcon(Icons.add).first;
        await tester.ensureVisible(addBtn);
        await tester.tap(addBtn);
        await tester.pumpAndSettle();

        final addIpFinder = find.byKey(const ValueKey('add_router_ip_field'));
        final addExpandFinder = find.byKey(
          const ValueKey('add_router_https_expand_toggle'),
        );
        final addToggleFinder = find.byKey(
          const ValueKey('add_router_https_toggle'),
        );
        expect(addExpandFinder, findsOneWidget);
        expect(addToggleFinder, findsNothing);

        await tester.enterText(addIpFinder, 'https://192.168.1.1:22');
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextFormField>(addIpFinder).controller!.text,
          equals('192.168.1.1:22'),
        );
        expect(addToggleFinder, findsOneWidget);
        expect(tester.widget<Switch>(addToggleFinder).value, isTrue);
      },
    );

    testWidgets(
      'Clicking another router profile or New Router clears error banner, auth status, and toasts',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final appState = AppState.instance;
        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(),
        );
        final routerA = model.Router(
          id: 'http://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'pw',
          useHttps: false,
          name: 'RouterA',
        );
        final routerB = model.Router(
          id: 'http://192.168.1.1-root',
          ipAddress: '192.168.1.1',
          username: 'root',
          password: 'pw',
          useHttps: false,
          name: 'RouterB',
        );
        await appState.addRouter(routerA);
        await appState.addRouter(routerB);
        await appState.routerService?.selectRouter(routerA.id);

        final api = _createScriptedApi([], (options) {
          if (options.uri.scheme == 'http') {
            return ResponseBody.fromString(
              '',
              307,
              headers: {
                'location': ['https://${options.uri.host}${options.uri.path}'],
              },
            );
          }
          return ResponseBody.fromString('Not Found', 404);
        });
        appState.setApiServiceForTesting(api);
        appState.setAuthServiceForTesting(RealAuthService(api));

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: LoginScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Trigger failed login on RouterA
        final connectBtn = find.byKey(const ValueKey('login_connect_btn'));
        await tester.ensureVisible(connectBtn);
        await tester.tap(connectBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(appState.errorMessage, isNotNull);
        expect(find.byKey(const ValueKey('error')), findsOneWidget);

        // Click RouterB chip -> stale error banner & toast must clear immediately
        final routerBChip = find.widgetWithText(ChoiceChip, 'RouterB');
        await tester.ensureVisible(routerBChip);
        await tester.tap(routerBChip);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(appState.errorMessage, isNull);
        expect(appState.lastAuthStatus, isNull);
        expect(find.byKey(const ValueKey('error')), findsNothing);
        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('login_ip_field')),
              )
              .controller!
              .text,
          equals('192.168.1.1'),
        );

        // Trigger error again on RouterB -> clicking New Router chip clears it too
        await tester.ensureVisible(connectBtn);
        await tester.tap(connectBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(appState.errorMessage, isNotNull);
        expect(find.byKey(const ValueKey('error')), findsOneWidget);

        final newRouterChip = find.byKey(
          const ValueKey('login_new_router_chip'),
        );
        await tester.ensureVisible(newRouterChip);
        await tester.tap(newRouterChip);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(appState.errorMessage, isNull);
        expect(appState.lastAuthStatus, isNull);
        expect(find.byKey(const ValueKey('error')), findsNothing);
        expect(
          find.byKey(const ValueKey('login_https_expand_toggle')),
          findsOneWidget,
        );
      },
    );
  });

  group('Hardcoded Error Localization & Private-Host Switch to HTTP', () {
    test(
      'New ARB keys exist in all 12 locales and all 11 non-English locales have real translations',
      () async {
        final en = await AppLocalizations.delegate.load(const Locale('en'));
        for (final locale in AppLocalizations.supportedLocales) {
          final l10n = await AppLocalizations.delegate.load(locale);
          expect(l10n.loginTlsFailed.trim(), isNotEmpty);
          expect(l10n.loginConnectionFailed.trim(), isNotEmpty);
          expect(l10n.loginInvalidAddressTitle.trim(), isNotEmpty);
          expect(l10n.loginInvalidAddressSubtitle.trim(), isNotEmpty);
          expect(l10n.loginSwitchToHttpBtn.trim(), isNotEmpty);
          expect(l10n.loginSwitchToHttpDialogTitle.trim(), isNotEmpty);
          expect(l10n.loginSwitchToHttpDialogMessage.trim(), isNotEmpty);

          if (locale.languageCode != 'en') {
            expect(l10n.loginTlsFailed, isNot(equals(en.loginTlsFailed)));
            expect(
              l10n.loginConnectionFailed,
              isNot(equals(en.loginConnectionFailed)),
            );
            expect(
              l10n.loginInvalidAddressTitle,
              isNot(equals(en.loginInvalidAddressTitle)),
            );
            expect(
              l10n.loginInvalidAddressSubtitle,
              isNot(equals(en.loginInvalidAddressSubtitle)),
            );
            expect(
              l10n.loginSwitchToHttpBtn,
              isNot(equals(en.loginSwitchToHttpBtn)),
            );
            expect(
              l10n.loginSwitchToHttpDialogTitle,
              isNot(equals(en.loginSwitchToHttpDialogTitle)),
            );
            expect(
              l10n.loginSwitchToHttpDialogMessage,
              isNot(equals(en.loginSwitchToHttpDialogMessage)),
            );
          }
        }
      },
    );

    testWidgets(
      'Private-host TLS failure offers Switch to HTTP with confirmation warning and requires manual Connect',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final requests = <_CapturedRequest>[];
        final api = _createScriptedApi(requests, (options) {
          if (options.uri.scheme == 'https') {
            throw DioException.connectionError(
              requestOptions: options,
              reason: 'TLS handshake failed',
              error: const HandshakeException('HANDSHAKE_FAILURE'),
            );
          }
          if (options.uri.scheme == 'http' && options.uri.path == '/ubus') {
            return _jsonResponse({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {'ubus_rpc_session': 'sid_after_manual_http'},
              ],
            });
          }
          return ResponseBody.fromString('Not Found', 404);
        });

        final appState = AppState.instance;
        appState.setApiServiceForTesting(api);
        appState.setAuthServiceForTesting(RealAuthService(api));
        appState.setSshServiceForTesting(MockSshService());

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: LoginScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const ValueKey('login_ip_field')),
          'https://10.0.0.100',
        );
        await tester.enterText(
          find.byKey(const ValueKey('login_pass_field')),
          'secret_pw',
        );
        await tester.pump();

        final connectBtn = find.byKey(const ValueKey('login_connect_btn'));
        await tester.ensureVisible(connectBtn);
        await tester.tap(connectBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        // Private host TLS failure shows Switch to HTTP button
        final switchBtn = find.byKey(
          const ValueKey('login_switch_to_http_btn'),
        );
        expect(switchBtn, findsOneWidget);

        // Open dialog -> Cancel preserves HTTPS toggle & error banner
        await tester.ensureVisible(switchBtn);
        await tester.tap(switchBtn);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('switch_to_http_confirm_dialog')),
          findsOneWidget,
        );
        expect(find.textContaining('unencrypted'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('switch_to_http_cancel_btn')),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<Switch>(find.byKey(const ValueKey('login_https_toggle')))
              .value,
          isTrue,
        );
        expect(find.byKey(const ValueKey('error')), findsOneWidget);

        // Open dialog -> Confirm turns HTTPS OFF, clears error, NEVER auto-connects
        final reqCountBeforeConfirm = requests.length;
        await tester.tap(switchBtn);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('switch_to_http_confirm_btn')),
        );
        await tester.pumpAndSettle();

        expect(requests.length, reqCountBeforeConfirm);
        expect(appState.hasActiveSession, isFalse);
        expect(find.byKey(const ValueKey('error')), findsNothing);
        expect(
          tester
              .widget<Switch>(find.byKey(const ValueKey('login_https_toggle')))
              .value,
          isFalse,
        );

        // User manually taps Connect -> now connects cleanly over HTTP
        await tester.ensureVisible(connectBtn);
        await tester.tap(connectBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(requests.any((r) => r.uri.scheme == 'http'), isTrue);
        expect(appState.hasActiveSession, isTrue);

        await appState.logout();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      },
    );

    testWidgets(
      'Switch to HTTP is never offered for public hosts or invalidCredentials, and works on IPv6 ULA',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final api = _createScriptedApi([], (options) {
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'TLS handshake failed',
            error: const HandshakeException('HANDSHAKE_FAILURE'),
          );
        });
        final appState = AppState.instance;
        appState.setApiServiceForTesting(api);
        appState.setAuthServiceForTesting(RealAuthService(api));
        appState.setSshServiceForTesting(MockSshService());

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: LoginScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Public host TLS error -> Switch to HTTP MUST NOT appear
        await tester.enterText(
          find.byKey(const ValueKey('login_ip_field')),
          'https://router.example.com',
        );
        await tester.enterText(
          find.byKey(const ValueKey('login_pass_field')),
          'pw',
        );
        await tester.pump();

        final connectBtn = find.byKey(const ValueKey('login_connect_btn'));
        await tester.ensureVisible(connectBtn);
        await tester.tap(connectBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.byKey(const ValueKey('error')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('login_switch_to_http_btn')),
          findsNothing,
        );

        // 2. Private IPv6 ULA ([fd00::1]:8443) TLS error -> offered
        await tester.enterText(
          find.byKey(const ValueKey('login_ip_field')),
          'https://[fd00::1]:8443',
        );
        await tester.pump();
        await tester.ensureVisible(connectBtn);
        await tester.tap(connectBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(
          find.byKey(const ValueKey('login_switch_to_http_btn')),
          findsOneWidget,
        );

        // 3. Invalid credentials on private host -> Switch to HTTP NOT offered
        appState.setLastAuthResultForTesting(AuthResult.invalidCredentials());
        appState.setError('Invalid credentials');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const ValueKey('login_switch_to_http_btn')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'ManageRoutersScreen uses localized loginTlsFailed and loginConnectionFailed toast titles',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final l10nDe = await AppLocalizations.delegate.load(const Locale('de'));
        final appState = AppState.instance;
        await appState.addRouter(
          model.Router(
            id: 'https://10.0.0.100-root',
            ipAddress: '10.0.0.100',
            username: 'root',
            password: 'pw',
            useHttps: true,
            name: 'DeRouter',
          ),
        );
        await appState.addRouter(
          model.Router(
            id: 'http://192.168.1.1-root',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'pw',
            useHttps: false,
            name: 'DeHttpRouter',
          ),
        );
        await appState.routerService?.selectRouter('http://192.168.1.1-root');

        final api = _createScriptedApi([], (options) {
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'TLS handshake failed',
            error: const HandshakeException('HANDSHAKE_FAILURE'),
          );
        });
        appState.setApiServiceForTesting(api);
        appState.setAuthServiceForTesting(RealAuthService(api));

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              locale: Locale('de'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: ManageRoutersScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('DeRouter'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text(l10nDe.loginTlsFailed), findsOneWidget);
        expect(find.text('HTTPS TLS Failed'), findsNothing);
      },
    );

    testWidgets(
      'ManageRoutersScreen Edit & Add dialogs use localized copy/validators and match AMOLED controlOutline border symmetry',
      (tester) async {
        tester.view.physicalSize = const Size(480, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final l10nDe = await AppLocalizations.delegate.load(const Locale('de'));
        final amoledTheme = LuciTheme.buildDarkTheme(
          palette: AppThemePalette.openWrtMainline,
          amoledPitchBlack: true,
        );
        final tokens = amoledTheme.extension<LuciAppearanceTokens>()!;

        final appState = AppState.instance;
        await appState.addRouter(
          model.Router(
            id: 'http://10.0.0.100-root',
            ipAddress: '10.0.0.100',
            username: 'root',
            password: 'pw',
            useHttps: false,
            name: 'LabGW',
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: amoledTheme,
              locale: const Locale('de'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const ManageRoutersScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open Edit dialog in German + AMOLED theme
        await tester.tap(find.byIcon(Icons.edit_outlined).first);
        await tester.pumpAndSettle();

        expect(find.text(l10nDe.editRouterProfileSubtitle), findsOneWidget);
        expect(find.text(l10nDe.loginUsernameHelper), findsOneWidget);
        expect(find.text(l10nDe.loginPasswordHelper), findsOneWidget);
        expect(find.text('Default is usually root'), findsNothing);
        expect(find.text('Your router password'), findsNothing);

        // Verify RouterAddressField IP enabled border & attached HTTP strip share opaque controlOutline
        final editIpInput = tester.widget<InputDecorator>(
          find.descendant(
            of: find.byKey(const ValueKey('edit_router_ip_field')),
            matching: find.byType(InputDecorator),
          ),
        );
        expect(
          editIpInput.decoration.enabledBorder?.borderSide.color,
          equals(tokens.controlOutline),
        );
        final editRowBox = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('edit_router_https_toggle_row')),
        );
        final editRowBorder =
            (editRowBox.decoration as BoxDecoration).border as Border;
        expect(editRowBorder.left.color, equals(tokens.controlOutline));
        expect(editRowBorder.bottom.color, equals(tokens.controlOutline));

        // Clear IP & save -> triggers localized required error
        await tester.enterText(
          find.byKey(const ValueKey('edit_router_ip_field')),
          '',
        );
        await tester.tap(find.text(l10nDe.actionSave));
        await tester.pumpAndSettle();
        expect(find.text(l10nDe.loginRequiredField), findsOneWidget);

        // Close Edit, open Add dialog -> also localized in German
        await tester.tap(find.text(l10nDe.actionCancel));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.add).first);
        await tester.pumpAndSettle();

        expect(find.text(l10nDe.manageRouterProfileName), findsOneWidget);
        expect(find.text(l10nDe.manageRouterProfileNameHint), findsOneWidget);
        expect(find.text(l10nDe.loginUsernameHelper), findsOneWidget);
        expect(find.text(l10nDe.loginPasswordHelper), findsOneWidget);
        expect(find.text('Default is usually root'), findsNothing);
      },
    );
  });
}
