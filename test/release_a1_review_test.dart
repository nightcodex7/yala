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
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/modules/adguard_home/models/adguard_models.dart';
import 'package:yet_another_luci_app/modules/ssh_console/models/saved_ssh_command.dart';
import 'package:yet_another_luci_app/modules/ssh_console/services/saved_commands_service.dart';
import 'package:yet_another_luci_app/screens/login_screen.dart';
import 'package:yet_another_luci_app/screens/manage_routers_screen.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/auth_service.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/services/mock_biometric_auth_service.dart';
import 'package:yet_another_luci_app/services/network_config_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/state/controllers/session_controller.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';
import 'package:yet_another_luci_app/utils/logger.dart';
import 'package:yet_another_luci_app/utils/router_address_formatter.dart';
import 'package:yet_another_luci_app/utils/self_device_guard.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';

class _ScriptedHttpAdapter implements HttpClientAdapter {
  _ScriptedHttpAdapter(this.handler);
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

ResponseBody _ubusJson(Map<String, dynamic> body, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

RealApiService _createSchemeAwareUbusApi(
  List<Uri> seenUris, {
  bool allowHttp = true,
  bool allowHttps = true,
}) {
  return RealApiService(
    httpClientFactory: (_, _) {
      final dio = Dio();
      dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
        seenUris.add(options.uri);
        if (options.uri.scheme == 'http' && !allowHttp) {
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'HTTP refused',
            error: const SocketException(
              'Connection refused',
              osError: OSError('Connection refused', 111),
            ),
          );
        }
        if (options.uri.scheme == 'https' && !allowHttps) {
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'HTTPS refused',
            error: const SocketException(
              'Connection refused',
              osError: OSError('Connection refused', 111),
            ),
          );
        }
        if (options.uri.path == '/ubus') {
          final payload = jsonDecode(options.data as String);
          final params = payload is Map ? payload['params'] as List? : null;
          final method = (params != null && params.length > 2)
              ? params[2]
              : null;
          if (method == 'login') {
            return _ubusJson({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                0,
                {
                  'ubus_rpc_session':
                      'sid_${options.uri.scheme}_${options.uri.port}',
                },
              ],
            });
          }
          return _ubusJson({
            'jsonrpc': '2.0',
            'id': 1,
            'result': [0, {}],
          });
        }
        return ResponseBody.fromString('Not Found', 404);
      });
      return dio;
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureStorageChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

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
    SecureStorageService.migrationStageHookForTesting = null;
    SecureStorageService.verifyReadOverrideForTesting = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
    await HttpClientManager().resetForTesting(clearStorageHooks: true);
    LocalNetworkPermissionService.isGrantedOverrideForTesting = () async =>
        true;
    SessionController.isIosOverrideForTesting = false;
    NetworkConfigService.getActiveLanInfoOverrideForTesting = () async => null;
    SelfDeviceGuard.clearRouterContext();

    final appState = AppState.instance;
    await appState.logout();
    await appState.setReviewerMode(false);
    appState.setBiometricPreferencesForTesting(const BiometricPreferences());
    appState.setBiometricAuthServiceForTesting(MockBiometricAuthService());
    appState.resetBiometricLoginAttemptsForTesting();
    for (final r in List.of(appState.routers)) {
      await appState.removeRouter(r.id);
    }
    appState.setError(null);
    appState.setLastAuthResultForTesting(null);
  });

  tearDown(() async {
    SecureStorageService.migrationStageHookForTesting = null;
    SecureStorageService.verifyReadOverrideForTesting = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
    LocalNetworkPermissionService.isGrantedOverrideForTesting = null;
    SessionController.isIosOverrideForTesting = null;
    NetworkConfigService.getActiveLanInfoOverrideForTesting = null;
    SelfDeviceGuard.clearRouterContext();
    LuciToastManager.dismissAllLoading();
    LuciToastManager.dismissAll();

    final appState = AppState.instance;
    await appState.logout();
    await appState.setReviewerMode(false);
    appState.setBiometricPreferencesForTesting(const BiometricPreferences());
    appState.resetBiometricLoginAttemptsForTesting();
    for (final r in List.of(appState.routers)) {
      await appState.removeRouter(r.id);
    }
    appState.setError(null);
    appState.setLastAuthResultForTesting(null);
  });

  group('Task 1 — Unambiguous Profile Matching & Isolation', () {
    test(
      'Two profiles sharing (ip, username) with different schemes or ports are never merged or overwritten',
      () async {
        final appState = AppState.instance;
        final httpProfile = model.Router(
          id: 'http://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'http_password',
          useHttps: false,
          name: 'HTTP Profile',
        );
        final httpsProfile = model.Router(
          id: 'https://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'https_password',
          useHttps: true,
          name: 'HTTPS Profile',
        );
        final customPortProfile = model.Router(
          id: 'https://10.0.0.100:8443-root',
          ipAddress: '10.0.0.100:8443',
          username: 'root',
          password: 'port_password',
          useHttps: true,
          name: 'Custom Port Profile',
        );
        await appState.addRouter(httpProfile);
        await appState.addRouter(httpsProfile);
        await appState.addRouter(customPortProfile);

        final api = _createSchemeAwareUbusApi([]);
        appState.setApiServiceForTesting(api);
        appState.setAuthServiceForTesting(RealAuthService(api));

        // 1. Selecting HTTP profile and flipping HTTPS on when HTTPS already exists
        //    must NOT merge, delete HTTP, or overwrite HTTPS nickname.
        final okCollision = await appState.login(
          '10.0.0.100',
          'root',
          'new_pw',
          true,
          existingRouterId: httpProfile.id,
        );
        expect(okCollision, isTrue);
        expect(appState.routers.length, 3);
        expect(
          appState.routers.firstWhere((r) => r.id == httpProfile.id).password,
          'http_password',
        );
        expect(
          appState.routers.firstWhere((r) => r.id == httpsProfile.id).name,
          'HTTPS Profile',
        );

        // 2. Logging into custom port creates/updates only its own port profile.
        final okPort = await appState.login(
          '10.0.0.100:8443',
          'root',
          'updated_port_pw',
          true,
        );
        expect(okPort, isTrue);
        expect(appState.routers.length, 3);
        expect(
          appState.routers
              .firstWhere((r) => r.id == customPortProfile.id)
              .password,
          'updated_port_pw',
        );
        expect(
          appState.routers.firstWhere((r) => r.id == httpProfile.id).name,
          'HTTP Profile',
        );
      },
    );

    test(
      'Ambiguous (ip, username) fallback (>1 candidates) creates new profile instead of guessing',
      () async {
        final appState = AppState.instance;
        await appState.addRouter(
          model.Router(
            id: 'legacy-slot-1',
            ipAddress: '10.0.0.100',
            username: 'root',
            password: 'pw1',
            useHttps: false,
            name: 'Slot 1',
          ),
        );
        await appState.addRouter(
          model.Router(
            id: 'legacy-slot-2',
            ipAddress: '10.0.0.100',
            username: 'root',
            password: 'pw2',
            useHttps: false,
            name: 'Slot 2',
          ),
        );

        final api = _createSchemeAwareUbusApi([]);
        appState.setApiServiceForTesting(api);
        appState.setAuthServiceForTesting(RealAuthService(api));

        // Neither targetId ('https://10.0.0.100-root') nor existingRouterId matches,
        // and there are 2 ambiguous candidates for (10.0.0.100, root).
        final ok = await appState.login('10.0.0.100', 'root', 'pw3', true);
        expect(ok, isTrue);
        expect(appState.routers.length, 3);
        expect(
          appState.routers.map((r) => r.id),
          containsAll([
            'legacy-slot-1',
            'legacy-slot-2',
            'https://10.0.0.100-root',
          ]),
        );
      },
    );

    testWidgets(
      'Login from "+ New Router" and Add Router dialog never overwrite existing profile with same IP & username on different scheme',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final appState = AppState.instance;
        await appState.addRouter(
          model.Router(
            id: 'http://10.0.0.100-root',
            ipAddress: '10.0.0.100',
            username: 'root',
            password: 'http_pw',
            useHttps: false,
            name: 'Existing HTTP',
          ),
        );
        final api = _createSchemeAwareUbusApi([]);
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

        // Tap "+ New Router" chip and log in with https://10.0.0.100 (same IP/user, HTTPS on)
        await tester.tap(find.byKey(const ValueKey('login_new_router_chip')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        await tester.enterText(
          find.byKey(const ValueKey('login_ip_field')),
          'https://10.0.0.100',
        );
        await tester.enterText(
          find.byKey(const ValueKey('login_pass_field')),
          'https_pw',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('login_connect_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(appState.routers.length, 2);
        expect(
          appState.routers
              .firstWhere((r) => r.id == 'http://10.0.0.100-root')
              .password,
          'http_pw',
        );
        expect(
          appState.routers
              .firstWhere((r) => r.id == 'https://10.0.0.100-root')
              .password,
          'https_pw',
        );
        await appState.logout();
        await tester.pump();
      },
    );

    testWidgets(
      'ManageRoutersScreen Add Router dialog allows adding separate custom port profile when (ip, user) exists',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final l10nEn = await AppLocalizations.delegate.load(const Locale('en'));
        final appState = AppState.instance;
        await appState.addRouter(
          model.Router(
            id: 'http://10.0.0.100-root',
            ipAddress: '10.0.0.100',
            username: 'root',
            password: 'http_pw',
            useHttps: false,
            name: 'Existing HTTP',
          ),
        );
        final api = _createSchemeAwareUbusApi([]);
        appState.setApiServiceForTesting(api);
        appState.setAuthServiceForTesting(RealAuthService(api));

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

        final addBtn = find.text(l10nEn.addRouterButton);
        await tester.ensureVisible(addBtn);
        await tester.tap(addBtn);
        await tester.pumpAndSettle();

        final dialogFields = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextFormField),
        );
        await tester.enterText(dialogFields.at(1), '10.0.0.100:8080');
        await tester.enterText(dialogFields.at(2), 'root');
        await tester.enterText(dialogFields.at(3), 'port_8080_pw');
        await tester.tap(find.widgetWithText(ElevatedButton, l10nEn.actionAdd));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(appState.routers.length, 2);
        expect(
          appState.routers.any((r) => r.id == 'http://10.0.0.100:8080-root'),
          isTrue,
        );
        expect(
          appState.routers.any((r) => r.id == 'http://10.0.0.100-root'),
          isTrue,
        );
        await appState.logout();
        await tester.pump();
      },
    );
  });

  group('Task 2 — Atomic Router ID Migration, Collision Guard & Full Store Coverage', () {
    test(
      'Migration follows strict write-new -> read-back verify -> delete-old order across ALL ID-keyed stores',
      () async {
        const oldId = 'http://10.0.0.100-root';
        const newId = 'https://10.0.0.100-root';

        SharedPreferences.setMockInitialValues({
          'router_${oldId}_speed_limits': '{"00:11:22:33:44:55":25}',
        });

        final storage = SecureStorageService();
        final routerService = RouterService();
        final oldRouter = model.Router(
          id: oldId,
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'pw_secret',
          useHttps: false,
          name: 'Main',
        );
        await storage.saveRouters([oldRouter]);
        await storage.saveSelectedRouterId(oldId);
        await storage.saveAdGuardProfiles([
          AdGuardInstanceProfile.local(routerId: oldId, host: '10.0.0.100'),
        ]);
        await storage.saveAdGuardCredentialsForInstance(
          'local_$oldId',
          'agh_u',
          'agh_p',
        );
        await storage.saveActiveAdGuardProfileId(oldId, 'local_$oldId');
        await SavedCommandsService(storage: storage).save(
          oldId,
          SavedSshCommand(
            id: 'cmd1',
            routerId: oldId,
            name: 'Restart',
            command: '/etc/init.d/uhttpd restart',
            createdAt: DateTime.utc(2026),
          ),
        );
        await storage.writeValue(
          'dashboard_preferences:$oldId',
          '{"showCpu":true}',
        );
        await storage.writeValue(
          'parental_controls_store_v1:$oldId',
          '{"profiles":[{"id":"kid"}]}',
        );
        await storage.writeValue(
          'router_capabilities_$oldId',
          '{"hasLuci":true}',
        );
        await routerService.loadRouters();

        // Also seed in-memory SelfDeviceGuard & AppState/DashboardController caches
        final appState = AppState.instance;
        await appState.loadRouters(notify: false);
        SelfDeviceGuard.setDiscoveredManagementPorts(oldId, {80, 443, 8443});
        SelfDeviceGuard.updateRouterTopologyContext(
          oldId,
          const RouterSelfGuardTopology(
            routerIps: {'10.0.0.100'},
            managementSrcZones: {'lan'},
            managementDestZones: {'wan'},
          ),
          setAsActive: true,
        );
        appState.dashboardControllerForTesting.setCachedCapabilitiesForTesting(
          oldId,
          RouterCapabilities(routerId: oldId, probedAt: DateTime.now()),
        );

        final stageTrace = <String>[];
        final verifiedKeys = <String>[];
        SecureStorageService.verifyReadOverrideForTesting = (key, actual) {
          verifiedKeys.add(key);
          return actual;
        };
        SecureStorageService.migrationStageHookForTesting = (stage) async {
          stageTrace.add(stage);
          final snapshot = await const FlutterSecureStorage().readAll();
          final routersSnapshot = await storage.getRouters();
          if (stage == 'after_copy_secondary') {
            // New secondary keys are already copied & verified before touching 'routers' or deleting old keys
            expect(snapshot['agh_creds_local_$newId'], contains('agh_p'));
            expect(
              snapshot['ssh_saved_commands_$newId'],
              contains('uhttpd restart'),
            );
            expect(snapshot['agh_creds_local_$oldId'], contains('agh_p'));
            expect(routersSnapshot.single.id, oldId);
          } else if (stage == 'after_save_routers') {
            // 'routers' now contains newId, while old secondary keys still remain untouched
            expect(routersSnapshot.single.id, newId);
            expect(snapshot['agh_creds_local_$oldId'], contains('agh_p'));
          } else if (stage == 'after_save_selected') {
            // selectedRouterId verified under newId BEFORE any deletion occurs
            expect(snapshot['selectedRouterId'], newId);
            expect(snapshot['agh_creds_local_$oldId'], contains('agh_p'));
          }
        };

        final newRouter = oldRouter.copyWith(id: newId, useHttps: true);
        await appState.updateRouter(newRouter, oldId: oldId);

        expect(stageTrace, [
          'before_copy_secondary',
          'after_copy_secondary',
          'after_save_routers',
          'after_save_selected',
          'after_delete_old',
        ]);
        expect(
          verifiedKeys,
          containsAll([
            'agh_creds_local_$newId',
            'agh_active_profile_$newId',
            'ssh_saved_commands_$newId',
            'dashboard_preferences:$newId',
            'parental_controls_store_v1:$newId',
            'router_capabilities_$newId',
            'router_${newId}_speed_limits',
            'selectedRouterId',
          ]),
        );

        final store = await const FlutterSecureStorage().readAll();

        // Every persistent + in-memory ID-keyed store migrated cleanly & old keys removed
        expect(store['selectedRouterId'], newId);
        expect(store['agh_creds_local_$newId'], contains('agh_p'));
        expect(store['agh_active_profile_$newId'], 'local_$newId');
        expect(store['ssh_saved_commands_$newId'], contains('uhttpd restart'));
        expect(store['dashboard_preferences:$newId'], '{"showCpu":true}');
        expect(store['parental_controls_store_v1:$newId'], contains('kid'));
        expect(store['router_capabilities_$newId'], '{"hasLuci":true}');
        expect(store.containsKey('agh_creds_local_$oldId'), isFalse);
        expect(store.containsKey('ssh_saved_commands_$oldId'), isFalse);
        expect(store.containsKey('dashboard_preferences:$oldId'), isFalse);
        expect(store.containsKey('parental_controls_store_v1:$oldId'), isFalse);
        expect(store.containsKey('router_capabilities_$oldId'), isFalse);

        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getString('router_${newId}_speed_limits'),
          '{"00:11:22:33:44:55":25}',
        );
        expect(prefs.containsKey('router_${oldId}_speed_limits'), isFalse);

        expect(
          SelfDeviceGuard.getDiscoveredManagementPorts(newId),
          containsAll(<int>{22, 80, 443, 8443}),
        );
        expect(
          SelfDeviceGuard.getDiscoveredManagementPorts(oldId),
          isNot(contains(8443)),
        );
        expect(
          appState.dashboardControllerForTesting
              .hasCachedCapabilitiesForTesting(newId),
          isTrue,
        );
        expect(
          appState.dashboardControllerForTesting
              .hasCachedCapabilitiesForTesting(oldId),
          isFalse,
        );

        // Verify scheme-scoped HTTP vs HTTPS HttpClientManager client caches remain independent
        final httpClient = HttpClientManager().getClient('10.0.0.100', false);
        final httpsClient = HttpClientManager().getClient('10.0.0.100', true);
        expect(identical(httpClient, httpsClient), isFalse);
      },
    );

    test(
      'Failed read-back verification preserves old keys and ID collision refuses overwrite',
      () async {
        const oldId = 'http://10.0.0.100-root';
        const newId = 'https://10.0.0.100-root';

        final storage = SecureStorageService();
        final rOld = model.Router(
          id: oldId,
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'old_password',
          useHttps: false,
        );
        final rColliding = model.Router(
          id: newId,
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'existing_https_password',
          useHttps: true,
        );

        // Case A: ID collision throws without overwriting either router or destination keys
        await storage.saveRouters([rOld, rColliding]);
        await storage.writeValue('agh_creds_local_$oldId', 'old_creds');
        await storage.writeValue('agh_creds_local_$newId', 'keep_new_creds');
        SharedPreferences.setMockInitialValues({
          'router_${oldId}_speed_limits': 'old_limits',
          'router_${newId}_speed_limits': 'keep_new_limits',
        });

        await expectLater(
          storage.updateRouter(
            rOld.copyWith(id: newId, useHttps: true),
            oldId: oldId,
          ),
          throwsStateError,
        );
        final afterCollision = await storage.getRouters();
        expect(afterCollision.length, 2);
        expect(
          afterCollision.firstWhere((r) => r.id == newId).password,
          'existing_https_password',
        );
        expect(
          await storage.readValue('agh_creds_local_$newId'),
          'keep_new_creds',
        );
        expect(
          (await SharedPreferences.getInstance()).getString(
            'router_${newId}_speed_limits',
          ),
          'keep_new_limits',
        );

        // Case B: Non-colliding router migration where read-back verify fails -> preserves old key!
        await storage.saveRouters([rOld]);
        await storage.writeValue('ssh_saved_commands_$oldId', 'saved_cmd');
        SecureStorageService.verifyReadOverrideForTesting = (key, actual) {
          if (key == 'ssh_saved_commands_$newId') return 'corrupted';
          return actual;
        };

        await storage.updateRouter(
          rOld.copyWith(id: newId, useHttps: true),
          oldId: oldId,
        );
        expect(
          await storage.readValue('ssh_saved_commands_$oldId'),
          'saved_cmd',
        );
      },
    );

    test(
      'Crash midway at any migration stage leaves credentials reachable under old or new ID',
      () async {
        const oldId = 'http://10.0.0.100-root';
        const newId = 'https://10.0.0.100-root';
        final oldRouter = model.Router(
          id: oldId,
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'survivor_password',
          useHttps: false,
        );

        // Stage 1: Crash after copying secondary stores, BEFORE saving 'routers'
        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({});
        final storage = SecureStorageService();
        await storage.saveRouters([oldRouter]);
        await storage.saveSelectedRouterId(oldId);
        await storage.saveAdGuardCredentialsForInstance(
          'local_$oldId',
          'u',
          'p',
        );

        SecureStorageService.migrationStageHookForTesting = (stage) async {
          if (stage == 'after_copy_secondary') {
            throw StateError('Simulated power loss after_copy_secondary');
          }
        };
        await expectLater(
          storage.updateRouter(
            oldRouter.copyWith(id: newId, useHttps: true),
            oldId: oldId,
          ),
          throwsStateError,
        );
        final rsAfterStage1 = RouterService();
        await rsAfterStage1.loadRouters();
        expect(rsAfterStage1.routers.single.id, oldId);
        expect(rsAfterStage1.routers.single.password, 'survivor_password');
        expect(await storage.readValue('agh_creds_local_$oldId'), isNotNull);

        // Stage 2: Crash after saving 'routers', BEFORE updating selectedRouterId / deleting old
        SecureStorageService.migrationStageHookForTesting = (stage) async {
          if (stage == 'after_save_routers') {
            throw StateError('Simulated power loss after_save_routers');
          }
        };
        await expectLater(
          storage.updateRouter(
            oldRouter.copyWith(id: newId, useHttps: true),
            oldId: oldId,
          ),
          throwsStateError,
        );
        final rsAfterStage2 = RouterService();
        await rsAfterStage2.loadRouters();
        expect(rsAfterStage2.routers.single.id, newId);
        expect(rsAfterStage2.routers.single.password, 'survivor_password');
        expect(await storage.readValue('agh_creds_local_$newId'), isNotNull);
        expect(rsAfterStage2.selectedRouter?.id, newId);

        // Stage 3: Crash after saving selectedRouterId, BEFORE deleting obsolete old keys
        await storage.saveRouters([oldRouter]);
        await storage.saveSelectedRouterId(oldId);
        SecureStorageService.migrationStageHookForTesting = (stage) async {
          if (stage == 'after_save_selected') {
            throw StateError('Simulated power loss after_save_selected');
          }
        };
        await expectLater(
          storage.updateRouter(
            oldRouter.copyWith(id: newId, useHttps: true),
            oldId: oldId,
          ),
          throwsStateError,
        );
        final rsAfterStage3 = RouterService();
        await rsAfterStage3.loadRouters();
        expect(rsAfterStage3.selectedRouter?.id, newId);
        expect(rsAfterStage3.selectedRouter?.password, 'survivor_password');
        expect(await storage.readValue('agh_creds_local_$newId'), isNotNull);
      },
    );

    testWidgets(
      'Biometric lock prevents unauthorized ID migration on cancel and preserves password when verified',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final appState = AppState.instance;
        final mockBio = MockBiometricAuthService();
        appState.setBiometricAuthServiceForTesting(mockBio);
        appState.setBiometricPreferencesForTesting(
          const BiometricPreferences(
            requireForProfileLogin: true,
            requireForRouterPasswords: true,
          ),
        );
        final oldRouter = model.Router(
          id: 'http://10.0.0.100-root',
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'biometric_guarded_pw',
          useHttps: false,
          name: 'Guarded',
        );
        await appState.addRouter(oldRouter);

        final api = _createSchemeAwareUbusApi([]);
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

        // Expand HTTPS toggle and turn ON
        await tester.tap(
          find.byKey(const ValueKey('login_https_expand_toggle')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('login_https_toggle')));
        await tester.pump();

        // 1. User cancels biometric prompt -> login aborts & profile stays HTTP untouched
        mockBio.setNextOutcome(
          const BiometricAuthOutcome.failure(
            BiometricFailureReason.userCanceled,
          ),
        );
        await tester.tap(find.byKey(const ValueKey('login_connect_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(appState.routers.single.id, 'http://10.0.0.100-root');
        expect(appState.routers.single.useHttps, isFalse);
        expect(appState.routers.single.password, 'biometric_guarded_pw');

        // 2. EditRouterProfileDialog keeps password locked/masked while migrating ID cleanly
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

        await tester.tap(find.byIcon(Icons.edit_outlined).first);
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<TextFormField>(
                find.byKey(const ValueKey('edit_router_pass_field')),
              )
              .controller!
              .text,
          isEmpty,
        );

        await tester.tap(
          find.byKey(const ValueKey('edit_router_https_expand_toggle')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(
          find.byKey(const ValueKey('edit_router_https_toggle')),
        );
        await tester.pump();

        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();

        expect(appState.routers.length, 1);
        expect(appState.routers.single.id, 'https://10.0.0.100-root');
        expect(appState.routers.single.useHttps, isTrue);
        expect(appState.routers.single.password, 'biometric_guarded_pw');
      },
    );
  });

  group('Task 3 — RouterAddressFormatter Edge Cases & Credential Safety', () {
    test(
      'Strips user:pass@ credentials cleanly across formatting, resolving, and never logs them',
      () {
        final logs = <String>[];
        runZoned(
          () {
            const raw =
                'http://alice_admin:S3cr3tPass!@192.168.1.1:8080/cgi-bin/luci?x=1';
            final inputRes = RouterAddressFormatter.extractSchemeOnInput(raw);
            expect(inputRes.didStripPrefix, isTrue);
            expect(inputRes.explicitUseHttps, isFalse);
            expect(inputRes.formattedAddress, '192.168.1.1:8080');
            expect(inputRes.formattedAddress, isNot(contains('alice_admin')));
            expect(inputRes.formattedAddress, isNot(contains('S3cr3tPass!')));

            final initRes = RouterAddressFormatter.parseInitialAddress(
              'http://user:pass@host',
            );
            expect(initRes.explicitUseHttps, isFalse);
            expect(initRes.cleanAddress, 'host');
            expect(initRes.cleanAddress, isNot(contains('user')));
            expect(initRes.cleanAddress, isNot(contains('pass')));

            final endpoint = RouterAddressFormatter.resolveEndpoint(
              'http://user:pass@host',
              useHttps: false,
            );
            expect(endpoint.isValid, isTrue);
            expect(endpoint.host, 'host');
            expect(endpoint.hostWithPort, 'host');
            expect(endpoint.displayUrl, 'http://host');
            expect(endpoint.displayUrl, isNot(contains('user')));
            expect(endpoint.displayUrl, isNot(contains('pass')));

            final emptyHostWithCreds = RouterAddressFormatter.resolveEndpoint(
              'https://user:pass@',
              useHttps: true,
            );
            expect(emptyHostWithCreds.isValid, isFalse);
            expect(emptyHostWithCreds.error ?? '', isNot(contains('user')));
            expect(emptyHostWithCreds.error ?? '', isNot(contains('pass')));
            Logger.info('Formatted endpoint cleanly');
          },
          zoneSpecification: ZoneSpecification(
            print: (self, parent, zone, line) => logs.add(line),
          ),
        );
        for (final line in logs) {
          expect(line, isNot(contains('alice_admin')));
          expect(line, isNot(contains('S3cr3tPass!')));
        }
      },
    );

    test(
      'Handles query URLs, uppercase scheme/host, whitespace, "://", [fd00::1]:8443, host:443, and host:8443 without scheme',
      () {
        // 1. https://host/cgi-bin/luci?x=1 & query-only https://host?x=1
        final cgiQuery = RouterAddressFormatter.extractSchemeOnInput(
          'https://host/cgi-bin/luci?x=1',
        );
        expect(cgiQuery.didStripPrefix, isTrue);
        expect(cgiQuery.explicitUseHttps, isTrue);
        expect(cgiQuery.formattedAddress, 'host');

        final directQuery = RouterAddressFormatter.extractSchemeOnInput(
          'https://host?x=1',
        );
        expect(directQuery.didStripPrefix, isTrue);
        expect(directQuery.formattedAddress, 'host');

        // 2. HTTPS://HOST
        final upper = RouterAddressFormatter.extractSchemeOnInput(
          'HTTPS://HOST',
        );
        expect(upper.didStripPrefix, isTrue);
        expect(upper.explicitUseHttps, isTrue);
        expect(upper.formattedAddress, 'HOST');
        final upperEndpoint = RouterAddressFormatter.resolveEndpoint(
          upper.formattedAddress,
          useHttps: upper.explicitUseHttps!,
        );
        expect(upperEndpoint.isValid, isTrue);
        expect(upperEndpoint.useHttps, isTrue);

        // 3. Leading/trailing whitespace
        final padded = RouterAddressFormatter.extractSchemeOnInput(
          '   http://192.168.1.50:8080/   ',
        );
        expect(padded.didStripPrefix, isTrue);
        expect(padded.explicitUseHttps, isFalse);
        expect(padded.formattedAddress, '192.168.1.50:8080');

        // 4. "://" alone
        final bareColonSlashes = RouterAddressFormatter.extractSchemeOnInput(
          '://',
        );
        expect(bareColonSlashes.didStripPrefix, isFalse);
        expect(bareColonSlashes.explicitUseHttps, isNull);
        expect(
          RouterAddressFormatter.resolveEndpoint(
            '://',
            useHttps: false,
          ).isValid,
          isFalse,
        );

        // 5. [fd00::1]:8443 (bare and prefixed)
        final initIpv6 = RouterAddressFormatter.parseInitialAddress(
          '[fd00::1]:8443',
        );
        expect(initIpv6.explicitUseHttps, isNull);
        expect(initIpv6.cleanAddress, '[fd00::1]:8443');

        final v6Http = RouterAddressFormatter.resolveEndpoint(
          '[fd00::1]:8443',
          useHttps: false,
        );
        expect(v6Http.isValid, isTrue);
        expect(v6Http.useHttps, isFalse);
        expect(v6Http.hostWithPort, '[fd00::1]:8443');
        expect(v6Http.displayUrl, 'http://[fd00::1]:8443');

        final v6Https = RouterAddressFormatter.resolveEndpoint(
          'https://[fd00::1]:8443',
          useHttps: true,
        );
        expect(v6Https.isValid, isTrue);
        expect(v6Https.useHttps, isTrue);
        expect(v6Https.hostWithPort, '[fd00::1]:8443');

        // 6. host:443 without scheme (never forces HTTPS automatically)
        expect(
          RouterAddressFormatter.parseInitialAddress(
            'host:443',
          ).explicitUseHttps,
          isNull,
        );
        final host443Off = RouterAddressFormatter.resolveEndpoint(
          'host:443',
          useHttps: false,
        );
        expect(host443Off.isValid, isTrue);
        expect(host443Off.useHttps, isFalse);
        expect(host443Off.hostWithPort, 'host:443');
        expect(host443Off.displayUrl, 'http://host:443');

        final host443On = RouterAddressFormatter.resolveEndpoint(
          'host:443',
          useHttps: true,
        );
        expect(host443On.isValid, isTrue);
        expect(host443On.useHttps, isTrue);
        expect(host443On.hostWithPort, 'host');
        expect(host443On.displayUrl, 'https://host');

        // 7. host:8443 without scheme (never forces HTTPS automatically)
        expect(
          RouterAddressFormatter.parseInitialAddress(
            'host:8443',
          ).explicitUseHttps,
          isNull,
        );
        final host8443Off = RouterAddressFormatter.resolveEndpoint(
          'host:8443',
          useHttps: false,
        );
        expect(host8443Off.isValid, isTrue);
        expect(host8443Off.useHttps, isFalse);
        expect(host8443Off.hostWithPort, 'host:8443');
        expect(host8443Off.displayUrl, 'http://host:8443');
      },
    );
  });
}
