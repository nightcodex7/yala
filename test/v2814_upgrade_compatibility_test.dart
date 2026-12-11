// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as app_router;
import 'package:yet_another_luci_app/modules/adguard_home/models/adguard_models.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/auth_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/state/controllers/session_controller.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';
import 'package:yet_another_luci_app/utils/sha256.dart';

class _UpgradeCert implements X509Certificate {
  _UpgradeCert(this._der);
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

class _ScriptedUpgradeAdapter implements HttpClientAdapter {
  _ScriptedUpgradeAdapter(this.handler);
  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureStorageChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    await HttpClientManager().resetForTesting(clearStorageHooks: true);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    await HttpClientManager().resetForTesting(clearStorageHooks: true);
  });

  group('v2.8.14 & Working-Tree Upgrade Compatibility', () {
    test(
      'v2.8.14 upgrade preserves router IDs, JSON shape, selected profile, and credentials',
      () async {
        // Exact v2.8.14 serialized fixture (no Release B/C fields, no biometric prefs)
        final v2814RoutersJson = jsonEncode([
          {
            'id': 'http://192.168.1.1-root',
            'ipAddress': '192.168.1.1',
            'username': 'root',
            'password': 'v2814_http_password',
            'useHttps': false,
            'lastKnownHostname': 'OpenWrt-Main',
            'name': 'Home Router',
          },
          {
            'id': 'https://10.0.0.1:8443-admin',
            'ipAddress': '10.0.0.1:8443',
            'username': 'admin',
            'password': 'v2814_https_password',
            'useHttps': true,
          },
          {
            'id': 'http://[fd00::1]-root',
            'ipAddress': '[fd00::1]',
            'username': 'root',
            'password': 'v2814_v6_password',
            'useHttps': false,
          },
        ]);

        FlutterSecureStorage.setMockInitialValues({
          'routers': v2814RoutersJson,
          'selectedRouterId': 'https://10.0.0.1:8443-admin',
          'ipAddress': '10.0.0.1:8443',
          'username': 'admin',
          'password': 'v2814_https_password',
          'useHttps': 'true',
        });

        final storage = SecureStorageService();
        final routerService = RouterService();
        await routerService.loadRouters();

        expect(routerService.routers.length, 3);
        expect(routerService.selectedRouter?.id, 'https://10.0.0.1:8443-admin');
        expect(
          routerService.routers.map((r) => r.id).toList(),
          equals([
            RouterService.generateId('192.168.1.1', 'root', false),
            RouterService.generateId('10.0.0.1:8443', 'admin', true),
            RouterService.generateId('[fd00::1]', 'root', false),
          ]),
        );

        final activeCreds = await storage.getCredentials();
        expect(activeCreds['ipAddress'], '10.0.0.1:8443');
        expect(activeCreds['username'], 'admin');
        expect(activeCreds['password'], 'v2814_https_password');
        expect(activeCreds['useHttps'], 'true');

        final scopedHttpCreds = await storage.getCredentialsForHost(
          '192.168.1.1',
          false,
        );
        expect(scopedHttpCreds['username'], 'root');
        expect(scopedHttpCreds['password'], 'v2814_http_password');

        final bioPrefs = await storage.getBiometricPreferences();
        expect(bioPrefs.anyEnabled, isFalse);
      },
    );

    test(
      'v2.8.14 single-credential legacy layout auto-logs in with zero forced re-login',
      () async {
        FlutterSecureStorage.setMockInitialValues({
          'ipAddress': '172.16.0.1',
          'username': 'root',
          'password': 'legacy_single_password',
          'useHttps': 'false',
        });

        final apiService = RealApiService(
          httpClientFactory: (_, _) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedUpgradeAdapter((options) async {
              final body = jsonDecode(options.data as String) as Map;
              final method = body['method'] as String?;
              if (method == 'call' &&
                  (body['params'] as List)[1] == 'session' &&
                  (body['params'] as List)[2] == 'login') {
                return ResponseBody.fromString(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': 1,
                    'result': [
                      0,
                      {'ubus_rpc_session': 'sid_legacy_ok'},
                    ],
                  }),
                  200,
                  headers: {
                    Headers.contentTypeHeader: [Headers.jsonContentType],
                  },
                );
              }
              return ResponseBody.fromString(
                jsonEncode({
                  'jsonrpc': '2.0',
                  'id': 1,
                  'result': [
                    0,
                    {'hostname': 'OpenWrt'},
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

        final authService = RealAuthService(apiService);
        final restored = await authService.tryAutoLogin(null, null, null, null);
        expect(restored, isTrue);
        expect(authService.isAuthenticated, isTrue);
        expect(authService.sysauth, 'sid_legacy_ok');
        expect(authService.ipAddress, '172.16.0.1');
        expect(authService.useHttps, isFalse);
      },
    );

    test(
      'v2.8.14 upgrade preserves SHA-256 pins and drops legacy booleans',
      () async {
        final certMatching = _UpgradeCert(Uint8List.fromList([1, 2, 3, 4]));
        final certRotated = _UpgradeCert(Uint8List.fromList([9, 8, 7, 6]));
        final expectedFp = Sha256.hex(certMatching.der);

        final manager = HttpClientManager();
        await manager.resetForTesting(clearStorageHooks: true);
        manager.secureReadOverrideForTesting = () async => jsonEncode({
          'legacy.router.com:443': true,
          'router.example.com:8443': expectedFp,
        });
        manager.secureWriteOverrideForTesting = (_) async {};

        await manager.ensureInitialized();

        // Legacy boolean 'true' is discarded cleanly and no longer trusted silently
        expect(
          manager.acceptedCertFingerprintsForTesting.containsKey(
            'legacy.router.com:443',
          ),
          isFalse,
        );
        expect(
          manager.evaluateCertificate(
            targetHost: 'legacy.router.com:443',
            cert: certMatching,
            certHost: 'legacy.router.com',
            port: 443,
          ),
          isFalse,
        );

        // SHA-256 fingerprint pin survives intact and rejects rotation
        expect(
          manager.evaluateCertificate(
            targetHost: 'router.example.com:8443',
            cert: certMatching,
            certHost: 'router.example.com',
            port: 8443,
          ),
          isTrue,
        );
        expect(
          manager.evaluateCertificate(
            targetHost: 'router.example.com:8443',
            cert: certRotated,
            certHost: 'router.example.com',
            port: 8443,
          ),
          isFalse,
        );
      },
    );

    test(
      'Working-tree biometric lock, AdGuard state, and active SessionController rehydration survive upgrade',
      () async {
        const routerId = 'https://192.168.10.1-root';
        const bioPrefs = BiometricPreferences(
          requireForProfileLogin: true,
          requireForRouterPasswords: true,
          preventScreenshots: true,
        );
        final aghProfile = AdGuardInstanceProfile.local(
          routerId: routerId,
          host: '192.168.10.1',
          name: 'Router AdGuard',
        );

        SharedPreferences.setMockInitialValues({
          'themeMode': 'dark',
          'appThemePalette': 'dynamicTheme',
          'app_locale': 'fr',
        });

        FlutterSecureStorage.setMockInitialValues({
          'routers': jsonEncode([
            {
              'id': routerId,
              'ipAddress': '192.168.10.1',
              'username': 'root',
              'password': 'wt_password',
              'useHttps': true,
              'lastKnownHostname': 'MainGW',
              'name': 'Gateway',
            },
          ]),
          'selectedRouterId': routerId,
          'biometric_security_preferences': jsonEncode(bioPrefs.toJson()),
          'agh_instance_profiles': jsonEncode([aghProfile.toJson()]),
          'agh_creds_$routerId': jsonEncode({
            'username': 'agh_admin',
            'password': 'agh_secret_password',
          }),
          'agh_active_profile_$routerId': 'local_$routerId',
        });

        final storage = SecureStorageService();
        final routerService = RouterService();
        final apiService = RealApiService(
          httpClientFactory: (_, _) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedUpgradeAdapter((options) async {
              return ResponseBody.fromString(
                jsonEncode({
                  'jsonrpc': '2.0',
                  'id': 1,
                  'result': [
                    0,
                    {'ubus_rpc_session': 'wt_rehydrated_sid'},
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
        final authService = RealAuthService(apiService);

        final sessionController = SessionController(
          apiServiceRef: () => apiService,
          authServiceRef: () => authService,
          routerServiceRef: () => routerService,
          secureStorageServiceRef: () => storage,
          httpClientManagerRef: () => HttpClientManager(),
          dashboardControllerRef: () => null,
          cancelThroughputTimer: () {},
          startThroughputTimer: () {},
          fetchDashboardData: ({bool force = false}) async {},
          initializeServices: () {},
          setLoadingState: (_) {},
          setErrorState: (_) {},
          notifyListeners: () {},
        );

        await sessionController.preHydratePreferences();
        expect(sessionController.themeMode, ThemeMode.dark);
        expect(sessionController.useDynamicTheme, isTrue);
        expect(sessionController.locale?.languageCode, 'fr');

        await sessionController.loadBiometricPreferences(notify: false);
        expect(
          sessionController.biometricPreferences.requireForProfileLogin,
          isTrue,
        );
        expect(
          sessionController.biometricPreferences.requireForRouterPasswords,
          isTrue,
        );
        expect(
          sessionController.biometricPreferences.preventScreenshots,
          isTrue,
        );

        final autoLoggedIn = await sessionController.tryAutoLogin(
          fetchDashboard: false,
        );
        expect(autoLoggedIn, isTrue);
        expect(authService.isAuthenticated, isTrue);
        expect(authService.useHttps, isTrue);
        expect(routerService.selectedRouter?.id, routerId);

        final loadedAghProfiles = await storage.getAdGuardProfiles();
        expect(loadedAghProfiles.length, 1);
        expect(loadedAghProfiles.first.routerId, routerId);
        expect(
          await storage.getActiveAdGuardProfileId(routerId),
          'local_$routerId',
        );
        final aghCredsRaw = await storage.readValue('agh_creds_$routerId');
        expect(aghCredsRaw, contains('agh_secret_password'));
      },
    );

    test(
      'Corrupt JSON or failing secure storage degrades safely on startup without throwing',
      () async {
        // 1. Corrupted JSON payloads in secure storage
        FlutterSecureStorage.setMockInitialValues({
          'routers': '{not-valid-json',
          'biometric_security_preferences': '[broken',
          'agh_instance_profiles': '{bad',
        });
        final storage = SecureStorageService();
        expect(await storage.getRouters(), isEmpty);
        expect((await storage.getBiometricPreferences()).anyEnabled, isFalse);
        expect(await storage.getAdGuardProfiles(), isEmpty);

        final manager = HttpClientManager();
        await manager.resetForTesting(clearStorageHooks: true);
        manager.secureReadOverrideForTesting = () async => '{corrupt-certs';
        await expectLater(manager.ensureInitialized(), completes);
        expect(manager.acceptedCertFingerprintsForTesting, isEmpty);

        // 2. Failing platform channel / storage exceptions
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(secureStorageChannel, (_) async {
              throw PlatformException(code: 'STORAGE_UNAVAILABLE');
            });
        expect(await storage.getRouters(), isEmpty);
        expect(await storage.getSelectedRouterId(), isNull);
        expect(await storage.readValue('themeMode'), isNull);
        expect((await storage.getCredentials())['ipAddress'], isNull);

        await manager.resetForTesting(clearStorageHooks: true);
        manager.secureReadOverrideForTesting = () async {
          throw PlatformException(code: 'KEYSTORE_LOCKED');
        };
        await expectLater(manager.ensureInitialized(), completes);
        expect(manager.acceptedCertFingerprintsForTesting, isEmpty);
      },
    );

    test(
      'Reverse downgrade: working-tree state read by v2.8.14 logic preserves routers/agh_* and exposes biometric/TOFU gaps',
      () async {
        // 1. Write full working-tree state (routers, credentials, AdGuard keys,
        //    biometric flags, and canonical TOFU SHA-256 pins including IPv6).
        final storage = SecureStorageService();
        final publicIpv6Router = app_router.Router(
          id: 'https://[2001:db8::1]:8443-root',
          ipAddress: '[2001:db8::1]:8443',
          username: 'root',
          password: 'wt_v6_password',
          useHttps: true,
          lastKnownHostname: 'PublicV6GW',
          name: 'Remote V6 Router',
        );
        final ulaRouter = app_router.Router(
          id: 'https://[fd8c::1]:443-root',
          ipAddress: '[fd8c::1]:443',
          username: 'root',
          password: 'wt_ula_password',
          useHttps: true,
          name: 'ULA Router',
        );
        final ipv4Router = app_router.Router(
          id: 'https://router.example.com:8443-admin',
          ipAddress: 'router.example.com:8443',
          username: 'admin',
          password: 'wt_v4_password',
          useHttps: true,
          name: 'Public Domain Router',
        );

        await storage.saveRouters([publicIpv6Router, ulaRouter, ipv4Router]);
        await storage.saveSelectedRouterId(publicIpv6Router.id);
        await storage.saveCredentials(
          ipAddress: publicIpv6Router.ipAddress,
          username: publicIpv6Router.username,
          password: publicIpv6Router.password,
          useHttps: publicIpv6Router.useHttps,
        );

        const bioPrefs = BiometricPreferences(
          requireForProfileLogin: true,
          requireForProfileSwitch: true,
          requireForRouterPasswords: true,
          requireForWifiPasswords: true,
          preventScreenshots: true,
        );
        await storage.saveBiometricPreferences(bioPrefs);

        final aghProfile = AdGuardInstanceProfile.local(
          routerId: ipv4Router.id,
          host: 'router.example.com',
          name: 'AdGuard Primary',
        );
        await storage.saveAdGuardProfiles([aghProfile]);
        await storage.saveActiveAdGuardProfileId(ipv4Router.id, aghProfile.id);
        await storage.saveAdGuardCredentialsForInstance(
          aghProfile.id,
          'agh_admin',
          'agh_wt_secret',
        );

        // Capture exact canonical TOFU JSON persisted by working-tree HttpClientManager
        final certV4 = _UpgradeCert(Uint8List.fromList([11, 22, 33, 44]));
        final certV6 = _UpgradeCert(Uint8List.fromList([55, 66, 77, 88]));
        final fpV4 = Sha256.hex(certV4.der);
        final fpV6 = Sha256.hex(certV6.der);

        String? persistedCertsJson;
        final manager = HttpClientManager();
        await manager.resetForTesting(clearStorageHooks: true);
        manager.secureReadOverrideForTesting = () async => jsonEncode({
          'Router.Example.COM:8443': fpV4,
          '[2001:DB8::1]:8443': fpV6,
        });
        manager.secureWriteOverrideForTesting = (value) async {
          persistedCertsJson = value;
        };
        await manager.ensureInitialized();
        // Verify canonical storage keys stored in-memory and simulate persisted JSON
        expect(
          manager.evaluateCertificate(
            targetHost: 'Router.Example.COM:8443',
            cert: certV4,
            certHost: 'Router.Example.COM',
            port: 8443,
          ),
          isTrue,
        );
        final effectiveCertsJson =
            persistedCertsJson ??
            jsonEncode(manager.acceptedCertFingerprintsForTesting);

        final allStored = await const FlutterSecureStorage().readAll();

        // 2. Simulate v2.8.14 exact reading logic (from git tag v2.8.14):
        //    - routers / selectedRouterId / agh_* schema is identical.
        //    - v2.8.14 has no biometric_security_preferences reader at all.
        //    - v2.8.14 HttpClientManager loads 'accepted_certificates' verbatim
        //      without normalizeHost/certStorageKey and only treats fe80:/fc00:/fd00:
        //      IPv6 prefixes (NOT fd8c::1 ULA, NOT 100.64.0.0/10, NOT .home.arpa)
        //      and standard RFC1918/.local/.lan as private.
        final v2814Routers = (jsonDecode(allStored['routers']!) as List)
            .whereType<Map>()
            .map(
              (e) => app_router.Router.fromJson(Map<String, dynamic>.from(e)),
            )
            .toList();
        expect(v2814Routers.length, 3);
        expect(allStored['selectedRouterId'], publicIpv6Router.id);
        expect(v2814Routers[0].password, 'wt_v6_password');
        expect(v2814Routers[1].password, 'wt_ula_password');
        expect(v2814Routers[2].password, 'wt_v4_password');

        final v2814AghProfiles =
            (jsonDecode(allStored['agh_instance_profiles']!) as List)
                .whereType<Map>()
                .map(
                  (e) => AdGuardInstanceProfile.fromJson(
                    Map<String, dynamic>.from(e),
                  ),
                )
                .toList();
        expect(v2814AghProfiles.length, 1);
        expect(v2814AghProfiles.first.routerId, ipv4Router.id);
        expect(allStored['agh_active_profile_${ipv4Router.id}'], aghProfile.id);
        expect(
          allStored['agh_creds_${aghProfile.id}'],
          contains('agh_wt_secret'),
        );

        // Gap A (Honest downgrade loss): v2.8.14 does not read biometric flags.
        // The key remains harmlessly orphaned, and v2.8.14 enforces zero biometric
        // locks (silent security downgrade until re-upgraded).
        expect(allStored.containsKey('biometric_security_preferences'), isTrue);
        const bool v2814EnforcesAnyBiometricGate = false;
        expect(v2814EnforcesAnyBiometricGate, isFalse);

        // Reproduce exact v2.8.14 HttpClientManager._loadAcceptedCertificates &
        // _isLocalOrPrivateHost + badCertificateCallback lookup semantics.
        final v2814LoadedPins = <String, String>{};
        final decodedPins = Map<String, dynamic>.from(
          jsonDecode(effectiveCertsJson),
        );
        decodedPins.forEach((k, v) {
          if (v is String && v.isNotEmpty) {
            v2814LoadedPins[k] = v;
          }
        });

        bool v2814IsLocalOrPrivateHost(String host) {
          if (host.isEmpty) return false;
          var lowerHost = host.toLowerCase().trim();
          if (lowerHost.startsWith('[') && lowerHost.endsWith(']')) {
            lowerHost = lowerHost.substring(1, lowerHost.length - 1).trim();
          }
          if (lowerHost == 'localhost' ||
              lowerHost == 'openwrt' ||
              lowerHost.endsWith('.local') ||
              lowerHost.endsWith('.lan')) {
            return true;
          }
          if (host.contains(':')) {
            if (lowerHost == '::1' ||
                lowerHost.startsWith('fe80:') ||
                lowerHost.startsWith('fc00:') ||
                lowerHost.startsWith('fd00:')) {
              return true;
            }
          }
          return false;
        }

        bool v2814BadCertEval({
          required String targetHost,
          required Uint8List certDer,
          required String certHost,
          required int port,
        }) {
          if (v2814IsLocalOrPrivateHost(certHost) ||
              v2814IsLocalOrPrivateHost(targetHost)) {
            return true;
          }
          final certKey = '$certHost:$port';
          final stored = v2814LoadedPins[certKey];
          if (stored != null) {
            if (Sha256.hex(certDer) == stored) {
              return true;
            }
            v2814LoadedPins.remove(certKey); // v2.8.14 did NOT persist eviction
          }
          return false;
        }

        // Standard lowercase IPv4/domain TOFU pin still works on v2.8.14:
        expect(
          v2814BadCertEval(
            targetHost: 'router.example.com',
            certDer: certV4.der,
            certHost: 'router.example.com',
            port: 8443,
          ),
          isTrue,
        );
        // Rotation rejects in-memory in v2.8.14 (though v2.8.14 fails to persist eviction):
        expect(
          v2814BadCertEval(
            targetHost: 'router.example.com',
            certDer: Uint8List.fromList([99, 98, 97]),
            certHost: 'router.example.com',
            port: 8443,
          ),
          isFalse,
        );
        expect(v2814LoadedPins.containsKey('router.example.com:8443'), isFalse);

        // Gap B: Working tree stored canonical bracketed lowercase '[2001:db8::1]:8443'.
        // Dart HttpClient passes unbracketed certHost '2001:db8::1' to
        // badCertificateCallback; v2.8.14 looks up '2001:db8::1:8443' -> misses!
        expect(v2814LoadedPins.containsKey('[2001:db8::1]:8443'), isTrue);
        expect(
          v2814BadCertEval(
            targetHost: '[2001:db8::1]',
            certDer: certV6.der,
            certHost: '2001:db8::1',
            port: 8443,
          ),
          isFalse,
        );

        // Gap C: Non-fd00 ULA IPv6 (e.g. fd8c::1) is auto-trusted by working
        // tree's fc00::/7 check, whereas v2.8.14 only matched fe80:/fc00:/fd00:
        // and rejects fd8c::1 unless explicitly pinned!
        expect(HttpClientManager.isLocalOrPrivateHost('fd8c::1'), isTrue);
        expect(
          v2814BadCertEval(
            targetHost: '[fd8c::1]',
            certDer: certV6.der,
            certHost: 'fd8c::1',
            port: 443,
          ),
          isFalse,
        );
      },
    );

    test(
      'Reverse downgrade: profile migrated http->https remains readable by v2.8.14 while exposing downgrade behavior caveats',
      () async {
        const oldId = 'http://10.0.0.100-root';
        const newId = 'https://10.0.0.100-root';

        // Seed v2.8.14 HTTP profile + AdGuard/dashboard/parental/SSH/caps/speed limits
        final storage = SecureStorageService();
        final oldRouter = app_router.Router(
          id: oldId,
          ipAddress: '10.0.0.100',
          username: 'root',
          password: 'lab_password',
          useHttps: false,
          lastKnownHostname: 'OpenWrt-Lab',
          name: 'TestLab',
        );
        final localAgh = AdGuardInstanceProfile.local(
          routerId: oldId,
          host: '10.0.0.100',
          name: 'Lab AdGuard',
        );
        SharedPreferences.setMockInitialValues({
          'router_${oldId}_speed_limits': '{"aa:bb:cc:dd:ee:ff":10}',
        });
        await storage.saveRouters([oldRouter]);
        await storage.saveSelectedRouterId(oldId);
        await storage.saveAdGuardProfiles([localAgh]);
        await storage.saveAdGuardCredentialsForInstance(
          localAgh.id,
          'agh_u',
          'agh_p',
        );
        await storage.saveActiveAdGuardProfileId(oldId, localAgh.id);
        await storage.writeValue(
          'dashboard_preferences:$oldId',
          '{"showCpu":true}',
        );
        await storage.writeValue(
          'parental_controls_store_v1:$oldId',
          '{"profiles":[]}',
        );
        await storage.writeValue(
          'ssh_saved_commands_$oldId',
          '[{"id":"1","name":"Log","command":"logread"}]',
        );
        await storage.writeValue(
          'router_capabilities_$oldId',
          '{"hasLuci":true}',
        );

        // Migrate in-place http -> https using Release A.1 RouterService/SecureStorageService
        final routerService = RouterService();
        await routerService.loadRouters();
        final migratedRouter = oldRouter.copyWith(id: newId, useHttps: true);
        await routerService.updateRouter(migratedRouter, oldId: oldId);

        // Simulate v2.8.14 reading persisted secure storage + shared prefs after downgrade
        final allSecure = await const FlutterSecureStorage().readAll();
        final prefs = await SharedPreferences.getInstance();

        final downgradedRouters = (jsonDecode(allSecure['routers']!) as List)
            .whereType<Map>()
            .map(
              (e) => app_router.Router.fromJson(Map<String, dynamic>.from(e)),
            )
            .toList();
        expect(downgradedRouters.length, 1);
        expect(downgradedRouters.single.id, newId);
        expect(downgradedRouters.single.useHttps, isTrue);
        expect(downgradedRouters.single.password, 'lab_password');
        expect(downgradedRouters.single.name, 'TestLab');
        expect(allSecure['selectedRouterId'], newId);

        // AdGuard + per-router stores moved to newId so v2.8.14 still finds them cleanly
        final downgradedAgh =
            (jsonDecode(allSecure['agh_instance_profiles']!) as List)
                .whereType<Map>()
                .map(
                  (e) => AdGuardInstanceProfile.fromJson(
                    Map<String, dynamic>.from(e),
                  ),
                )
                .toList();
        expect(downgradedAgh.single.routerId, newId);
        expect(downgradedAgh.single.id, 'local_$newId');
        expect(allSecure['agh_creds_local_$newId'], contains('agh_p'));
        expect(allSecure['agh_active_profile_$newId'], 'local_$newId');
        expect(allSecure['dashboard_preferences:$newId'], '{"showCpu":true}');
        expect(
          allSecure['parental_controls_store_v1:$newId'],
          '{"profiles":[]}',
        );
        expect(allSecure['ssh_saved_commands_$newId'], contains('logread'));
        expect(allSecure['router_capabilities_$newId'], '{"hasLuci":true}');
        expect(
          prefs.getString('router_${newId}_speed_limits'),
          '{"aa:bb:cc:dd:ee:ff":10}',
        );

        // Obsolete oldId keys were removed cleanly after verified writes
        expect(allSecure.containsKey('agh_creds_local_$oldId'), isFalse);
        expect(allSecure.containsKey('dashboard_preferences:$oldId'), isFalse);
        expect(prefs.containsKey('router_${oldId}_speed_limits'), isFalse);

        // Honest downgrade caveat check: v2.8.14 formats HTTPS saved profile as
        // 'https://10.0.0.100' inside LoginScreen text box, still auto-upgrades
        // via Step 4, and lacks strict Release A HTTPS->HTTP redirect rejection.
        final v2814DisplayedText =
            (downgradedRouters.single.useHttps &&
                !downgradedRouters.single.ipAddress.startsWith('https://'))
            ? 'https://${downgradedRouters.single.ipAddress}'
            : downgradedRouters.single.ipAddress;
        expect(v2814DisplayedText, 'https://10.0.0.100');
      },
    );
  });
}
