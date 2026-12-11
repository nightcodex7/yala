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
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/adguard_home/controllers/adguard_controller.dart';
import 'package:yet_another_luci_app/modules/adguard_home/models/adguard_api_models.dart';
import 'package:yet_another_luci_app/modules/adguard_home/models/adguard_models.dart';
import 'package:yet_another_luci_app/modules/adguard_home/services/adguard_api_service.dart';
import 'package:yet_another_luci_app/screens/login_screen.dart';
import 'package:yet_another_luci_app/services/auth_service.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/services/network_config_service.dart';
import 'package:yet_another_luci_app/services/operation_queue.dart';
import 'package:yet_another_luci_app/services/router_discovery_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/services/service_factory.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/state/controllers/session_controller.dart';
import 'package:yet_another_luci_app/utils/gateway_utils.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';
import 'package:yet_another_luci_app/utils/ssh_foreground_diagnostics.dart';
import 'package:yet_another_luci_app/widgets/local_network_permission_dialog.dart';
import 'package:yet_another_luci_app/widgets/router_discovery_sheet.dart';

const MethodChannel _lanChannel = MethodChannel(
  'com.nightcode.luci/local_network_permission',
);

class _FakeSocket extends Fake implements Socket {
  @override
  void destroy() {}

  @override
  Future<void> close() async {}
}

class _HttpAdapterStub implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _HttpAdapterStub(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _htmlResponse(
  String body, {
  int statusCode = 200,
  Map<String, List<String>>? headers,
}) {
  return ResponseBody.fromString(
    body,
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['text/html; charset=utf-8'],
      ...?headers,
    },
  );
}

class _FakeSecureStorageService implements SecureStorageService {
  final Map<String, String> values = {};

  @override
  Future<String?> readValue(String key) async => values[key];

  @override
  Future<void> writeValue(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> deleteValue(String key) async {
    values.remove(key);
  }

  @override
  Future<void> deleteAdGuardCredentials(String routerId) async {
    values.remove('agh_creds_$routerId');
  }

  @override
  Future<void> saveCredentials({
    required String ipAddress,
    required String username,
    required String password,
    required bool useHttps,
  }) async {
    values['ipAddress'] = ipAddress;
    values['username'] = username;
    values['password'] = password;
    values['useHttps'] = useHttps.toString();
  }

  @override
  Future<Map<String, String?>> getCredentials() async => {
    'ipAddress': values['ipAddress'],
    'username': values['username'],
    'password': values['password'],
    'useHttps': values['useHttps'],
  };

  @override
  Future<void> clearCredentials() async {
    values.remove('ipAddress');
    values.remove('username');
    values.remove('password');
    values.remove('useHttps');
  }

  @override
  Future<List<AdGuardInstanceProfile>> getAdGuardProfiles() async => const [];

  @override
  Future<String?> getActiveAdGuardProfileId(String routerId) async => null;

  @override
  Future<void> saveAdGuardProfile(AdGuardInstanceProfile profile) async {}

  @override
  Future<void> saveBiometricPreferences(BiometricPreferences prefs) async {}

  Future<BiometricPreferences> loadBiometricPreferences() async =>
      const BiometricPreferences();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SpyRouterService implements RouterService {
  final List<model.Router> _routers;
  model.Router? _selected;
  int selectCalls = 0;

  _SpyRouterService(List<model.Router> initialRouters)
    : _routers = List.of(initialRouters),
      _selected = initialRouters.isNotEmpty ? initialRouters.first : null;

  @override
  List<model.Router> get routers => List.unmodifiable(_routers);

  @override
  model.Router? get selectedRouter => _selected;

  @override
  Future<void> loadRouters() async {}

  @override
  Future<model.Router?> selectRouter(String id) async {
    selectCalls++;
    final match = _routers.where((r) => r.id == id).firstOrNull;
    if (match != null) {
      _selected = match;
    }
    return match;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SpyAuthService implements IAuthService {
  bool authed;
  String? currentToken;
  int tryAutoLoginCalls = 0;
  int logoutCalls = 0;
  final List<String> loginHosts = [];
  bool succeedLogin;

  _SpyAuthService({
    this.authed = true,
    this.currentToken = 'active_token',
    this.succeedLogin = true,
  });

  @override
  bool get isAuthenticated => authed;

  @override
  String? get sysauth => currentToken;

  @override
  Future<void> logout() async {
    logoutCalls++;
    authed = false;
    currentToken = null;
  }

  @override
  Future<bool> tryAutoLogin(
    String? ipAddress,
    String? username,
    String? password,
    bool? useHttps, {
    bool force = false,
    dynamic context,
  }) async {
    tryAutoLoginCalls++;
    return authed;
  }

  @override
  Future<void> login(
    String ipAddress,
    String username,
    String password,
    bool useHttps, {
    dynamic context,
  }) async {
    loginHosts.add(ipAddress);
    authed = succeedLogin;
    currentToken = succeedLogin ? 'token_for_$ipAddress' : null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeApiService implements IApiService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_lanChannel, null);
    LocalNetworkPermissionService.resetDiagnosticsForTesting();
    NetworkConfigService.getActiveLanInfoOverrideForTesting = null;
  });

  group('Phase 2B Typed MethodChannel Bridge Contracts', () {
    test(
      'non-Android host returns notRequired cleanly without invoking platform channel',
      () async {
        var channelCalls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_lanChannel, (call) async {
              channelCalls++;
              return <String, Object>{'status': 'deniedRetryable'};
            });

        LocalNetworkPermissionService.forceAndroidPlatformForTesting = false;

        final checkOutcome =
            await LocalNetworkPermissionService.checkPermissionDetailed();
        final reqOutcome =
            await LocalNetworkPermissionService.requestPermissionDetailed();

        expect(checkOutcome.status, LocalNetworkPermissionStatus.notRequired);
        expect(checkOutcome.isAllowed, isTrue);
        expect(reqOutcome.status, LocalNetworkPermissionStatus.notRequired);
        expect(channelCalls, 0);
      },
    );

    test('maps every wire status accurately on Android runtime', () async {
      LocalNetworkPermissionService.forceAndroidPlatformForTesting = true;
      final wireStatuses = <String, LocalNetworkPermissionStatus>{
        'notRequired': LocalNetworkPermissionStatus.notRequired,
        'granted': LocalNetworkPermissionStatus.granted,
        'deniedRetryable': LocalNetworkPermissionStatus.deniedRetryable,
        'deniedSettingsRequired':
            LocalNetworkPermissionStatus.deniedSettingsRequired,
        'cancelled': LocalNetworkPermissionStatus.cancelled,
        'bridgeError': LocalNetworkPermissionStatus.bridgeError,
      };

      for (final entry in wireStatuses.entries) {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_lanChannel, (call) async {
              return <String, Object>{
                'status': entry.key,
                'shouldShowRationale': entry.key == 'deniedRetryable',
                'hasRequestedBefore': entry.key == 'deniedSettingsRequired',
                'apiLevel': 37,
                'targetSdk': 37,
              };
            });

        final checked =
            await LocalNetworkPermissionService.checkPermissionDetailed();
        expect(checked.status, entry.value, reason: 'check ${entry.key}');
        expect(checked.apiLevel, 37);
        expect(checked.targetSdk, 37);

        final requested =
            await LocalNetworkPermissionService.requestPermissionDetailed();
        expect(requested.status, entry.value, reason: 'request ${entry.key}');
      }
    });

    test(
      'null, malformed Map, PlatformException, and MissingPluginException on Android map to bridgeError (never granted)',
      () async {
        LocalNetworkPermissionService.forceAndroidPlatformForTesting = true;

        // 1. Null response
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_lanChannel, (call) async => null);
        var res = await LocalNetworkPermissionService.checkPermissionDetailed();
        expect(res.status, LocalNetworkPermissionStatus.bridgeError);
        expect(res.isBridgeError, isTrue);
        expect(res.isAllowed, isFalse);

        // 2. Malformed map (missing/unknown status)
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              _lanChannel,
              (call) async => <String, Object>{'status': 'weird_unknown'},
            );
        res = await LocalNetworkPermissionService.requestPermissionDetailed();
        expect(res.status, LocalNetworkPermissionStatus.bridgeError);
        expect(res.isAllowed, isFalse);

        // 3. PlatformException
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_lanChannel, (call) async {
              throw PlatformException(
                code: 'ACTIVITY_DETACHED',
                message: 'Activity gone',
              );
            });
        res = await LocalNetworkPermissionService.checkPermissionDetailed();
        expect(res.status, LocalNetworkPermissionStatus.bridgeError);
        expect(res.isAllowed, isFalse);
        expect(res.detail, contains('Activity gone'));

        // 4. MissingPluginException (handler removed)
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_lanChannel, null);
        res = await LocalNetworkPermissionService.checkPermissionDetailed();
        expect(res.status, LocalNetworkPermissionStatus.bridgeError);
        expect(res.isAllowed, isFalse);
      },
    );
  });

  group('Phase 2B Destination & Route-Aware Guard & Diagnostics', () {
    test(
      'distinguishes direct LAN, mDNS .local, public hosts, loopback, Tailscale RFC6598, and VPN+LAN',
      () {
        final directLan =
            LocalNetworkPermissionService.evaluateDestinationRoute(
              host: '192.168.1.1',
              lanInfo: const LanInfoSnapshot(
                localIp: '192.168.1.25',
                gatewayIp: '192.168.1.1',
                prefixLength: 24,
                transport: 'wifi',
              ),
            );
        expect(
          directLan.requirement,
          LocalNetworkRouteRequirement.requiredLocal,
        );
        expect(directLan.isLocalOrPrivateHost, isTrue);

        final mdnsHost = LocalNetworkPermissionService.evaluateDestinationRoute(
          host: 'OpenWrt.local',
        );
        expect(
          mdnsHost.requirement,
          LocalNetworkRouteRequirement.requiredLocal,
        );

        final publicHost =
            LocalNetworkPermissionService.evaluateDestinationRoute(
              host: 'router.example.com',
            );
        expect(
          publicHost.requirement,
          LocalNetworkRouteRequirement.notRequiredPublic,
        );
        expect(publicHost.isLocalOrPrivateHost, isFalse);

        final loopback = LocalNetworkPermissionService.evaluateDestinationRoute(
          host: '127.0.0.1:8080',
        );
        expect(
          loopback.requirement,
          LocalNetworkRouteRequirement.notRequiredPublic,
        );

        final tailscaleVpn =
            LocalNetworkPermissionService.evaluateDestinationRoute(
              host: '100.64.12.5',
              lanInfo: const LanInfoSnapshot(
                localIp: '192.168.1.25',
                isVpnActive: true,
                transport: 'wifi+vpn',
              ),
            );
        expect(
          tailscaleVpn.requirement,
          LocalNetworkRouteRequirement.notRequiredPublic,
        );

        final vpnWithRemoteSubnet =
            LocalNetworkPermissionService.evaluateDestinationRoute(
              host: '10.88.0.1',
              lanInfo: const LanInfoSnapshot(
                localIp: '192.168.1.25',
                gatewayIp: '192.168.1.1',
                prefixLength: 24,
                isVpnActive: true,
                transport: 'wifi+vpn',
              ),
            );
        expect(
          vpnWithRemoteSubnet.requirement,
          LocalNetworkRouteRequirement.indeterminateRouteOrVpn,
        );

        final vpnWithConfirmedLocalWifi =
            LocalNetworkPermissionService.evaluateDestinationRoute(
              host: '192.168.1.1',
              lanInfo: const LanInfoSnapshot(
                localIp: '192.168.1.25',
                gatewayIp: '192.168.1.1',
                prefixLength: 24,
                isVpnActive: true,
                transport: 'wifi+vpn',
              ),
            );
        expect(
          vpnWithConfirmedLocalWifi.requirement,
          LocalNetworkRouteRequirement.requiredLocal,
        );
      },
    );

    test(
      'diagnoseTargetFailure distinguishes OS permission denial vs VPN routing failure vs unknown',
      () async {
        LocalNetworkPermissionService.forceAndroidPlatformForTesting = true;
        LocalNetworkPermissionService.checkPermissionOverrideForTesting =
            () async => const LocalNetworkPermissionOutcome(
              status: LocalNetworkPermissionStatus.deniedSettingsRequired,
            );

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_lanChannel, (call) async {
              if (call.method == 'diagnoseLocalNetworkAccess') {
                return <String, Object>{
                  'status': 'denied',
                  'pathStatus': 'unsatisfied',
                  'unsatisfiedReason': 'localNetworkDenied',
                };
              }
              return null;
            });

        final denied =
            await LocalNetworkPermissionService.diagnoseTargetFailure(
              host: '192.168.1.1',
              port: 443,
            );
        expect(denied.status, LocalNetworkDiagnosticStatus.denied);

        LocalNetworkPermissionService.checkPermissionOverrideForTesting =
            () async => const LocalNetworkPermissionOutcome(
              status: LocalNetworkPermissionStatus.granted,
            );
        NetworkConfigService.getActiveLanInfoOverrideForTesting = () async =>
            const LanInfoSnapshot(
              localIp: '192.168.1.25',
              gatewayIp: '192.168.1.1',
              prefixLength: 24,
              isVpnActive: true,
              transport: 'wifi+vpn',
            );

        final vpnBlocked =
            await LocalNetworkPermissionService.diagnoseTargetFailure(
              host: '10.88.0.1',
              port: 443,
            );
        expect(
          vpnBlocked.status,
          LocalNetworkDiagnosticStatus.vpnRoutingFailure,
        );

        NetworkConfigService.getActiveLanInfoOverrideForTesting = () async =>
            const LanInfoSnapshot(
              localIp: '192.168.1.25',
              gatewayIp: '192.168.1.1',
              prefixLength: 24,
              isVpnActive: false,
              transport: 'wifi',
            );
        final unknownRes =
            await LocalNetworkPermissionService.diagnoseTargetFailure(
              host: '192.168.1.1',
              port: 443,
            );
        expect(unknownRes.status, LocalNetworkDiagnosticStatus.unknown);

        // Also confirm iOS channel map parser preserves distinct denied vs vpnRoutingFailure vs unknown.
        expect(
          LocalNetworkPermissionService.parseNativeDiagnosticMapForTesting(
            const <String, Object>{
              'status': 'denied',
              'unsatisfiedReason': 'localNetworkDenied',
            },
          ).status,
          LocalNetworkDiagnosticStatus.denied,
        );
        expect(
          LocalNetworkPermissionService.parseNativeDiagnosticMapForTesting(
            const <String, Object>{
              'status': 'vpnRoutingFailure',
              'isVpnActive': true,
            },
          ).status,
          LocalNetworkDiagnosticStatus.vpnRoutingFailure,
        );
      },
    );
  });

  group('Phase 2B Retryable vs Permanent Denial & Settings Flow', () {
    testWidgets(
      'first denial shows retryable dialog -> retry grants; repeated denial shows Settings sheet -> returns granted on recheck',
      (tester) async {
        LocalNetworkPermissionService.forceAndroidPlatformForTesting = true;

        var requestCalls = 0;
        var currentState = const LocalNetworkPermissionOutcome(
          status: LocalNetworkPermissionStatus.deniedRetryable,
          hasRequestedBefore: false,
          apiLevel: 37,
          targetSdk: 37,
        );

        LocalNetworkPermissionService.checkPermissionOverrideForTesting =
            () async => currentState;
        LocalNetworkPermissionService.requestPermissionOverrideForTesting =
            () async {
              requestCalls++;
              if (requestCalls == 1) {
                currentState = const LocalNetworkPermissionOutcome(
                  status: LocalNetworkPermissionStatus.deniedRetryable,
                  shouldShowRationale: true,
                  hasRequestedBefore: true,
                  apiLevel: 37,
                  targetSdk: 37,
                );
                return currentState;
              }
              currentState = const LocalNetworkPermissionOutcome(
                status: LocalNetworkPermissionStatus.granted,
                apiLevel: 37,
                targetSdk: 37,
              );
              return currentState;
            };

        late BuildContext capturedContext;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (ctx) {
                capturedContext = ctx;
                return const Scaffold(body: SizedBox.shrink());
              },
            ),
          ),
        );

        // Flow 1: First prompt is denied -> shows retryable sheet -> user taps Continue -> grants
        final firstFuture =
            LocalNetworkPermissionService.requestWithRationaleDetailed(
              capturedContext,
            );
        await tester.pumpAndSettle();

        // Disclosure prompt appears first -> tap Allow / Continue
        expect(find.byType(LocalNetworkPermissionDialog), findsOneWidget);
        await tester.tap(find.byType(FilledButton));
        await tester.pumpAndSettle();

        // Retryable denial sheet now appears with Retry option -> tap Retry
        expect(find.byType(LocalNetworkPermissionDialog), findsOneWidget);
        final dialogWidget = tester.widget<LocalNetworkPermissionDialog>(
          find.byType(LocalNetworkPermissionDialog),
        );
        expect(dialogWidget.isRetryableDenial, isTrue);
        await tester.tap(find.byType(FilledButton));
        await tester.pumpAndSettle();

        final firstOutcome = await firstFuture;
        expect(firstOutcome.isAllowed, isTrue);
        expect(requestCalls, 2);

        // Flow 2: Permanently denied -> Settings sheet -> user enables permission -> recheck grants
        currentState = const LocalNetworkPermissionOutcome(
          status: LocalNetworkPermissionStatus.deniedSettingsRequired,
          shouldShowRationale: false,
          hasRequestedBefore: true,
          apiLevel: 37,
          targetSdk: 37,
        );
        LocalNetworkPermissionService.openAppSettingsOverrideForTesting =
            () async {
              currentState = const LocalNetworkPermissionOutcome(
                status: LocalNetworkPermissionStatus.granted,
                apiLevel: 37,
                targetSdk: 37,
              );
              return true;
            };

        final secondFuture =
            LocalNetworkPermissionService.requestWithRationaleDetailed(
              capturedContext,
            );
        await tester.pumpAndSettle();
        expect(find.byType(LocalNetworkPermissionDialog), findsOneWidget);
        final settingsSheet = tester.widget<LocalNetworkPermissionDialog>(
          find.byType(LocalNetworkPermissionDialog),
        );
        expect(settingsSheet.isPermanentlyDenied, isTrue);

        await tester.tap(find.byType(FilledButton));
        await tester.pumpAndSettle();

        final secondOutcome = await secondFuture;
        expect(secondOutcome.status, LocalNetworkPermissionStatus.granted);
      },
    );

    testWidgets(
      'bridgeError never masquerades as granted and does not open Settings sheet',
      (tester) async {
        LocalNetworkPermissionService.forceAndroidPlatformForTesting = true;
        LocalNetworkPermissionService.checkPermissionOverrideForTesting =
            () async => const LocalNetworkPermissionOutcome(
              status: LocalNetworkPermissionStatus.bridgeError,
              detail: 'Channel failed',
            );

        late BuildContext capturedContext;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (ctx) {
                capturedContext = ctx;
                return const Scaffold(body: SizedBox.shrink());
              },
            ),
          ),
        );

        final outcome =
            await LocalNetworkPermissionService.requestWithRationaleDetailed(
              capturedContext,
            );
        await tester.pumpAndSettle();

        expect(outcome.status, LocalNetworkPermissionStatus.bridgeError);
        expect(find.byType(LocalNetworkPermissionDialog), findsNothing);
      },
    );
  });

  group('Phase 2B RouterDiscoveryService & RouterDiscoverySheet Hardening', () {
    test(
      'blocked preflight and bridgeError abort with zero socket or interface calls',
      () async {
        var socketCalls = 0;
        var netInfoCalls = 0;

        final blockedService = RouterDiscoveryService(
          permissionChecker: () async => const LocalNetworkPermissionOutcome(
            status: LocalNetworkPermissionStatus.deniedSettingsRequired,
          ),
          networkInfoProvider: () async {
            netInfoCalls++;
            return const DetectedNetworkInfo(
              localIp: '192.168.1.42',
              gatewayIp: '192.168.1.1',
              prefixLength: 24,
            );
          },
          socketConnector: (host, port, _) async {
            socketCalls++;
            throw const SocketException('should not run');
          },
        );

        final blocked = await blockedService.discoverRouters();
        expect(blocked.status, DiscoveryScanStatus.permissionBlocked);
        expect(blocked.routers, isEmpty);
        expect(socketCalls, 0);
        expect(netInfoCalls, 0);

        final bridgeErrService = RouterDiscoveryService(
          permissionChecker: () async => const LocalNetworkPermissionOutcome(
            status: LocalNetworkPermissionStatus.bridgeError,
            detail: 'Binder died',
          ),
          networkInfoProvider: () async {
            netInfoCalls++;
            return const DetectedNetworkInfo(
              localIp: '192.168.1.42',
              gatewayIp: '192.168.1.1',
              prefixLength: 24,
            );
          },
          socketConnector: (host, port, _) async {
            socketCalls++;
            throw const SocketException('should not run');
          },
        );

        final bridgeErr = await bridgeErrService.discoverRouters();
        expect(bridgeErr.status, DiscoveryScanStatus.permissionBridgeError);
        expect(bridgeErr.errorDetail, 'Binder died');
        expect(socketCalls, 0);
        expect(netInfoCalls, 0);
      },
    );

    test(
      'mid-scan permission revocation cancels Wave 2 and marks permissionRevoked + hasStalePartialResults',
      () async {
        var permChecks = 0;
        final probedWaveTargets = <String>[];

        final service = RouterDiscoveryService(
          enableNativeDiscovery: true,
          permissionChecker: () async {
            permChecks++;
            // Check 1 = preflight (granted), Check 2 = checkpoint between Wave 1 & Wave 2 (revoked)
            if (permChecks >= 2) {
              return const LocalNetworkPermissionOutcome(
                status: LocalNetworkPermissionStatus.deniedSettingsRequired,
              );
            }
            return const LocalNetworkPermissionOutcome(
              status: LocalNetworkPermissionStatus.granted,
            );
          },
          networkInfoProvider: () async => const DetectedNetworkInfo(
            localIp: '192.168.1.42',
            gatewayIp: '192.168.1.1',
            prefixLength: 24,
            interfaceName: 'wlan0',
          ),
          socketConnector: (host, port, _) async {
            probedWaveTargets.add('$host:$port');
            if (host == '192.168.1.1' && port == 80) {
              return _FakeSocket();
            }
            throw const SocketException('closed');
          },
          httpClientFactory: (ip, useHttps) {
            final dio = Dio();
            dio.httpClientAdapter = _HttpAdapterStub((_) async {
              return _htmlResponse(
                '<html><head><title>OpenWrt - LuCI</title></head></html>',
                statusCode: 200,
                headers: {
                  'server': ['uhttpd'],
                },
              );
            });
            return dio;
          },
        );

        final result = await service.discoverRouters(maxConcurrentSockets: 8);
        expect(result.status, DiscoveryScanStatus.permissionRevoked);
        expect(result.cancelled, isTrue);
        expect(result.hasStalePartialResults, isTrue);
        expect(result.routers.map((r) => r.ipAddress), contains('192.168.1.1'));
        // Wave 2 hosts such as .200 were never dialed after Wave 1 boundary revocation
        expect(probedWaveTargets, isNot(contains('192.168.1.200:80')));
      },
    );

    test(
      'mid-scan Wi-Fi/interface switch marks networkChanged and stops remaining sweep',
      () async {
        var netInfoCalls = 0;
        final probedTargets = <String>[];

        final service = RouterDiscoveryService(
          enableNativeDiscovery: true,
          permissionChecker: () async => const LocalNetworkPermissionOutcome(
            status: LocalNetworkPermissionStatus.granted,
          ),
          networkInfoProvider: () async {
            netInfoCalls++;
            if (netInfoCalls == 1) {
              return const DetectedNetworkInfo(
                localIp: '192.168.1.42',
                gatewayIp: '192.168.1.1',
                prefixLength: 24,
                interfaceName: 'wlan0',
              );
            }
            return const DetectedNetworkInfo(
              localIp: '10.0.5.12',
              gatewayIp: '10.0.5.1',
              prefixLength: 24,
              interfaceName: 'wlan0',
            );
          },
          socketConnector: (host, port, _) async {
            probedTargets.add('$host:$port');
            throw const SocketException('closed');
          },
        );

        final result = await service.discoverRouters(maxConcurrentSockets: 8);
        expect(result.status, DiscoveryScanStatus.networkChanged);
        expect(result.cancelled, isTrue);
        expect(probedTargets, isNot(contains('192.168.1.200:80')));
      },
    );

    testWidgets(
      'RouterDiscoverySheet renders permission recovery UI instead of false empty state when blocked or revoked',
      (tester) async {
        final blockedService = RouterDiscoveryService(
          permissionChecker: () async => const LocalNetworkPermissionOutcome(
            status: LocalNetworkPermissionStatus.deniedSettingsRequired,
          ),
          socketConnector: (host, port, _) async =>
              throw const SocketException('unused'),
        );

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: RouterDiscoverySheet(discoveryService: blockedService),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('discovery_grant_perm_btn')),
          findsOneWidget,
        );
        expect(find.textContaining('No Routers Found'), findsNothing);
      },
    );
  });

  group(
    'Phase 2B AdGuard Request-Boundary Gate, Polling Halt & Public Host Exemption',
    () {
      test(
        'local AdGuard blocked at boundary preserves credentials, distinguishes tlsError/HTTP 403/localNetworkDenied, and allows public HTTPS host when LAN denied',
        () async {
          final storage = _FakeSecureStorageService();
          LocalNetworkPermissionService.forceAndroidPlatformForTesting = true;
          LocalNetworkPermissionService.checkPermissionOverrideForTesting =
              () async => const LocalNetworkPermissionOutcome(
                status: LocalNetworkPermissionStatus.deniedSettingsRequired,
              );

          // Local instance denied -> zero HTTP traffic, returns localNetworkDenied
          var httpCalls = 0;
          final localDio = Dio()
            ..httpClientAdapter = _HttpAdapterStub((_) async {
              httpCalls++;
              return _htmlResponse('{}');
            });
          final localService = AdGuardApiService(
            routerId: 'r1',
            host: '192.168.1.1',
            port: 3000,
            useHttps: false,
            dioOverride: localDio,
            secureStorageService: storage,
          );

          final localConn = await localService.testConnection();
          expect(localConn, AdGuardConnectionStatus.localNetworkDenied);
          final localStatus = await localService.getStatus();
          expect(localStatus.isSuccess, isFalse);
          expect(
            localStatus.error?.type,
            AdGuardApiErrorType.localNetworkDenied,
          );
          expect(httpCalls, 0);

          // Public HTTPS AdGuard instance works even when LAN permission is denied!
          var publicCalls = 0;
          final publicDio = Dio()
            ..httpClientAdapter = _HttpAdapterStub((options) async {
              publicCalls++;
              if (options.path.endsWith('/control/status')) {
                return ResponseBody.fromString(
                  jsonEncode(<String, Object?>{
                    'version': 'v0.107.52',
                    'running': true,
                    'protection_enabled': true,
                    'dns_addresses': ['1.1.1.1'],
                    'dns_port': 53,
                    'http_port': 443,
                  }),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['application/json'],
                  },
                );
              }
              return ResponseBody.fromString('{}', 200);
            });
          final publicService = AdGuardApiService(
            routerId: 'ext_1',
            instanceId: 'ext_pub',
            host: 'adguard.example.com',
            port: 443,
            useHttps: true,
            dioOverride: publicDio,
            secureStorageService: storage,
          );
          final pubStatus = await publicService.getStatus();
          expect(pubStatus.isSuccess, isTrue);
          expect(publicCalls, greaterThan(0));

          // TLS HandshakeException maps to tlsError (not localNetworkDenied)
          LocalNetworkPermissionService.checkPermissionOverrideForTesting =
              () async => const LocalNetworkPermissionOutcome(
                status: LocalNetworkPermissionStatus.granted,
              );
          final tlsDio = Dio()
            ..httpClientAdapter = _HttpAdapterStub((options) async {
              throw DioException(
                requestOptions: options,
                type: DioExceptionType.unknown,
                error: const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
              );
            });
          final tlsService = AdGuardApiService(
            routerId: 'r1',
            host: '192.168.1.1',
            port: 443,
            useHttps: true,
            dioOverride: tlsDio,
          );
          final tlsRes = await tlsService.getStatus();
          expect(tlsRes.error?.type, AdGuardApiErrorType.tlsError);

          // HTTP 403 maps cleanly to httpError (statusCode 403) rather than localNetworkDenied
          final forbiddenDio = Dio()
            ..httpClientAdapter = _HttpAdapterStub((options) async {
              return ResponseBody.fromString('Forbidden', 403);
            });
          final forbiddenService = AdGuardApiService(
            routerId: 'r1',
            host: '192.168.1.1',
            port: 3000,
            useHttps: false,
            dioOverride: forbiddenDio,
          );
          final forbiddenRes = await forbiddenService.getStatus();
          expect(forbiddenRes.isSuccess, isFalse);
          expect(forbiddenRes.error?.type, AdGuardApiErrorType.httpError);
          expect(forbiddenRes.error?.statusCode, 403);
        },
      );

      test(
        'AdGuardController halts polling on localNetworkDenied and preserves saved profiles & credentials',
        () async {
          SharedPreferences.setMockInitialValues({});
          final storage = _FakeSecureStorageService();
          const credsKey = 'agh_creds_local_r1_lan_flow';
          await storage.writeValue(
            credsKey,
            jsonEncode(<String, Object>{'username': 'admin', 'password': 'pw'}),
          );
          final apiService = AdGuardApiService(
            routerId: 'r1_lan_flow',
            host: '192.168.1.1',
            port: 3000,
            useHttps: false,
            secureStorageService: storage,
            dioOverride: Dio()
              ..httpClientAdapter = _HttpAdapterStub((_) async {
                throw StateError(
                  'HTTP call must not run when permission denied',
                );
              }),
            localNetworkAccessGate: (_) async =>
                const LocalNetworkTargetAccessResult(
                  isAllowed: false,
                  routeDecision: LocalNetworkRouteDecision(
                    requirement: LocalNetworkRouteRequirement.requiredLocal,
                    normalizedHost: '192.168.1.1',
                    isLocalOrPrivateHost: true,
                    isVpnActive: false,
                    reason: 'private_rfc1918',
                  ),
                  permissionOutcome: LocalNetworkPermissionOutcome(
                    status: LocalNetworkPermissionStatus.deniedSettingsRequired,
                  ),
                ),
          );

          final container = ProviderContainer();
          addTearDown(container.dispose);

          final controller = AdGuardController(
            container.read(_dummyRefProvider),
            'r1_lan_flow',
            initialProfile: AdGuardInstanceProfile.local(
              routerId: 'r1_lan_flow',
              host: '192.168.1.1',
            ),
            apiServiceOverride: apiService,
            secureStorageOverride: storage,
            luciApiServiceOverride: _FakeApiService(),
            authServiceOverride: _SpyAuthService(),
            operationQueueOverride: RouterScopedOperationQueue.instance,
            localNetworkAccessGateOverride: (_) async =>
                const LocalNetworkTargetAccessResult(
                  isAllowed: false,
                  routeDecision: LocalNetworkRouteDecision(
                    requirement: LocalNetworkRouteRequirement.requiredLocal,
                    normalizedHost: '192.168.1.1',
                    isLocalOrPrivateHost: true,
                    isVpnActive: false,
                    reason: 'private_rfc1918',
                  ),
                  permissionOutcome: LocalNetworkPermissionOutcome(
                    status: LocalNetworkPermissionStatus.deniedSettingsRequired,
                  ),
                ),
          );
          addTearDown(controller.dispose);

          await controller.loadProfiles();
          await controller.refresh();
          expect(
            controller.state.connectionStatus,
            AdGuardConnectionStatus.localNetworkDenied,
          );
          expect(controller.state.isPollingActive, isFalse);
          expect(controller.state.profiles, isNotEmpty);
          expect(await storage.readValue(credsKey), isNotNull);
        },
      );
    },
  );

  group(
    'Phase 2B SessionController Pre-Mutation Gate, Background No-Prompt & LoginScreen',
    () {
      test(
        'blocked selectRouter preserves active router, token, and session without logout/switch; cold tryAutoLogin & background SSH check never trigger OS prompt',
        () async {
          LocalNetworkPermissionService.forceAndroidPlatformForTesting = true;
          var requestPromptCalls = 0;
          LocalNetworkPermissionService.checkPermissionOverrideForTesting =
              () async => const LocalNetworkPermissionOutcome(
                status: LocalNetworkPermissionStatus.deniedRetryable,
              );
          LocalNetworkPermissionService.requestPermissionOverrideForTesting =
              () async {
                requestPromptCalls++;
                return const LocalNetworkPermissionOutcome(
                  status: LocalNetworkPermissionStatus.deniedRetryable,
                );
              };

          final router1 = model.Router(
            id: 'r1',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'pw1',
            useHttps: false,
          );
          final router2 = model.Router(
            id: 'r2',
            ipAddress: '10.0.0.1',
            username: 'root',
            password: 'pw2',
            useHttps: false,
          );

          final routerService = _SpyRouterService([router1, router2]);
          final authService = _SpyAuthService(
            authed: true,
            currentToken: 'session_token_r1',
          );
          final secureStorage = _FakeSecureStorageService();

          final sessionController = SessionController(
            initialReviewerMode: false,
            apiServiceRef: () => _FakeApiService(),
            authServiceRef: () => authService,
            routerServiceRef: () => routerService,
            secureStorageServiceRef: () => secureStorage,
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

          // 1. Pre-mutation gate on selectRouter leaves r1 & session untouched
          await sessionController.selectRouter('r2');
          expect(routerService.selectCalls, 0);
          expect(routerService.selectedRouter?.id, 'r1');
          expect(authService.logoutCalls, 0);
          expect(authService.sysauth, 'session_token_r1');
          expect(requestPromptCalls, 0);

          // 2. Cold tryAutoLogin never launches OS prompt
          final autoOk = await sessionController.tryAutoLogin();
          expect(autoOk, isFalse);
          expect(authService.tryAutoLoginCalls, 0);
          expect(requestPromptCalls, 0);

          // 3. Background SSH guard with context: null never launches OS prompt
          final sshAllowed =
              await SshForegroundDiagnostics.ensureAndroidForegroundPermission(
                null,
                host: '192.168.1.1',
              );
          expect(sshAllowed, isFalse);
          expect(requestPromptCalls, 0);

          // 4. RealAuthService.tryAutoLogin also fails closed on blocked LAN target without network/prompt
          final realAuth = RealAuthService(_FakeApiService());
          final directAuto = await realAuth.tryAutoLogin(
            '192.168.1.1',
            'root',
            'pw1',
            false,
          );
          expect(directAuto, isFalse);
          expect(
            realAuth.lastAuthResult?.errorHint,
            AuthErrorHint.permissionBlocked,
          );
          expect(requestPromptCalls, 0);

          // 5. Resuming app after granting permission in Settings recovers unauthenticated cold auto-login
          // ONLY when biometric protection is disabled.
          final unauthRouterService = _SpyRouterService([router1]);
          final unauthAuthService = _SpyAuthService(
            authed: false,
            currentToken: null,
          );
          String? lastSessionError;
          final recoveryController = SessionController(
            initialReviewerMode: false,
            apiServiceRef: () => _FakeApiService(),
            authServiceRef: () => unauthAuthService,
            routerServiceRef: () => unauthRouterService,
            secureStorageServiceRef: () => secureStorage,
            httpClientManagerRef: () => HttpClientManager(),
            dashboardControllerRef: () => null,
            cancelThroughputTimer: () {},
            startThroughputTimer: () {},
            fetchDashboardData: ({bool force = false}) async {},
            initializeServices: () {},
            setLoadingState: (_) {},
            setErrorState: (err) => lastSessionError = err,
            notifyListeners: () {},
          );

          await recoveryController.tryAutoLogin();
          expect(
            recoveryController.lastAuthResult?.errorHint,
            AuthErrorHint.permissionBlocked,
          );
          expect(lastSessionError, isNotNull);

          // Flip OS permission to granted while biometric is enabled -> resume must NOT auto-retry
          await recoveryController.setBiometricPreferences(
            const BiometricPreferences(requireForProfileLogin: true),
          );
          LocalNetworkPermissionService.checkPermissionOverrideForTesting =
              () async => const LocalNetworkPermissionOutcome(
                status: LocalNetworkPermissionStatus.granted,
              );
          await recoveryController.handleAppResume();
          expect(unauthAuthService.tryAutoLoginCalls, 0);

          // With biometric disabled -> handleAppResume clears blocked state and retries auto-login quietly
          await recoveryController.setBiometricPreferences(
            const BiometricPreferences(),
          );
          await recoveryController.handleAppResume();
          await Future<void>.delayed(Duration.zero);
          expect(unauthAuthService.tryAutoLoginCalls, 1);
          expect(lastSessionError, isNull);
          expect(requestPromptCalls, 0);
        },
      );

      testWidgets(
        'LoginScreen submits public host without prompting LAN permission while blocking LAN host when denied',
        (tester) async {
          FlutterSecureStorage.setMockInitialValues({});
          SharedPreferences.setMockInitialValues({});
          final appState = AppState.instance;
          await tester.runAsync(() => appState.initializationFuture);
          appState.setError(null);
          appState.routerService?.clearAllRoutersInMemory();
          final spyAuth = _SpyAuthService(
            authed: false,
            currentToken: null,
            succeedLogin: false,
          );
          appState.setApiServiceForTesting(_FakeApiService());
          appState.setAuthServiceForTesting(spyAuth);
          addTearDown(() {
            ServiceContainer.configure(reviewerMode: false);
            final factory = ServiceContainer.instance.factory;
            appState.setAuthServiceForTesting(factory.createAuthService());
            appState.setApiServiceForTesting(factory.createApiService());
          });

          LocalNetworkPermissionService.forceAndroidPlatformForTesting = true;
          var promptCalls = 0;
          LocalNetworkPermissionService.checkPermissionOverrideForTesting =
              () async => const LocalNetworkPermissionOutcome(
                status: LocalNetworkPermissionStatus.deniedSettingsRequired,
              );
          LocalNetworkPermissionService.promptRationaleOverrideForTesting =
              ({
                required bool isPermanentlyDenied,
                required bool isRetryableDenial,
              }) async {
                promptCalls++;
                return false;
              };

          final container = ProviderContainer();
          addTearDown(container.dispose);
          tester.view.physicalSize = const Size(500, 1000);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: LoginScreen(),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Public FQDN skips LAN permission gate cleanly -> promptCalls stays 0, login proceeds
          await tester.enterText(
            find.byKey(const ValueKey('login_ip_field')),
            'router.example.com',
          );
          await tester.enterText(
            find.byKey(const ValueKey('login_user_field')),
            'root',
          );
          await tester.enterText(
            find.byKey(const ValueKey('login_pass_field')),
            'secret123',
          );
          await tester.ensureVisible(
            find.byKey(const ValueKey('login_connect_btn')),
          );
          await tester.tap(find.byKey(const ValueKey('login_connect_btn')));
          await tester.pump();
          await tester.pump(const Duration(seconds: 4));
          expect(promptCalls, 0);
          expect(spyAuth.loginHosts, ['router.example.com']);

          // Private LAN host triggers foreground LAN permission gate -> prompts once and blocks connect
          await tester.enterText(
            find.byKey(const ValueKey('login_ip_field')),
            '192.168.1.1',
          );
          await tester.ensureVisible(
            find.byKey(const ValueKey('login_connect_btn')),
          );
          await tester.tap(find.byKey(const ValueKey('login_connect_btn')));
          await tester.pump();
          await tester.pump(const Duration(seconds: 4));
          expect(promptCalls, 1);
          expect(spyAuth.loginHosts, ['router.example.com']);
        },
      );
    },
  );
}

final _dummyRefProvider = Provider<Ref>((ref) => ref);
