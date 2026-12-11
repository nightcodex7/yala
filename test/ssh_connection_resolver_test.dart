// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/utils/ssh_connection_resolver.dart';
import 'package:yet_another_luci_app/utils/ssh_target_helper.dart';

class _StubDropbearApiService implements IApiService {
  int dropbearCalls = 0;
  FutureOr<dynamic> Function()? onDropbearCall;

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
      if (onDropbearCall != null) {
        return await onDropbearCall!();
      }
      return [
        0,
        {
          'values': {
            'cfg01': {
              '.type': 'dropbear',
              'enable': '1',
              'Port': '2222',
              'PasswordAuth': 'on',
              'RootPasswordAuth': 'on',
            },
          },
        },
      ];
    }
    return [0, {}];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SshTargetHelper & Dropbear Parsing', () {
    test(
      'extractHost strips scheme, port, path, and IPv6 brackets cleanly',
      () {
        expect(SshTargetHelper.extractHost('192.168.1.1'), '192.168.1.1');
        expect(SshTargetHelper.extractHost('192.168.1.1:8080'), '192.168.1.1');
        expect(
          SshTargetHelper.extractHost('https://router.lan:8443/cgi-bin/luci'),
          'router.lan',
        );
        expect(SshTargetHelper.extractHost('[fd00::1]:8443'), 'fd00::1');
        expect(SshTargetHelper.extractHost('   fd00::1   '), 'fd00::1');
        expect(SshTargetHelper.extractHost('   '), '');
      },
    );

    test(
      'inspectDropbearConfig handles UBUS 4/6, empty map, disabled, malformed, and section selection',
      () {
        final absent = SshTargetHelper.inspectDropbearConfig([4]);
        expect(absent.isConfirmedAbsent, isTrue);
        expect(absent.isAvailable, isTrue);
        expect(absent.port, 22);

        final denied = SshTargetHelper.inspectDropbearConfig([6]);
        expect(denied.isPermissionDenied, isTrue);
        expect(denied.isAvailable, isFalse);

        final emptyValues = SshTargetHelper.inspectDropbearConfig([
          0,
          {'values': {}},
        ]);
        expect(emptyValues.isConfirmedAbsent, isTrue);

        final allDisabled = SshTargetHelper.inspectDropbearConfig([
          0,
          {
            'values': {
              'cfg01': {'.type': 'dropbear', 'enable': '0', 'Port': '2222'},
            },
          },
        ]);
        expect(allDisabled.isExplicitlyDisabled, isTrue);
        expect(allDisabled.allowsPasswordLoginFor('root'), isFalse);

        final malformedPort = SshTargetHelper.inspectDropbearConfig([
          0,
          {
            'values': {
              'cfg01': {
                '.type': 'dropbear',
                'enable': '1',
                'Port': 'not-a-port',
              },
            },
          },
        ]);
        expect(malformedPort.isAvailable, isFalse);
        expect(malformedPort.isMalformed, isTrue);

        final outOfRangePort = SshTargetHelper.inspectDropbearConfig([
          0,
          {
            'values': {
              'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '70000'},
            },
          },
        ]);
        expect(outOfRangePort.isAvailable, isFalse);
        expect(outOfRangePort.isMalformed, isTrue);

        // Multi-section deterministic selection: prefers enabled 'lan' section and reads policy only from it
        final multiSection = SshTargetHelper.inspectDropbearConfig([
          0,
          {
            'values': {
              'a_wan': {
                '.type': 'dropbear',
                'enable': '1',
                'Interface': 'wan',
                'Port': '4444',
                'PasswordAuth': '0',
                'RootPasswordAuth': '0',
              },
              'b_disabled_lan': {
                '.type': 'dropbear',
                'enable': '0',
                'Interface': 'lan',
                'Port': '9999',
              },
              'c_lan': {
                '.type': 'dropbear',
                'enable': '1',
                'Interface': 'lan',
                'Port': ['2202'],
                'PasswordAuth': '1',
                'RootPasswordAuth': '0',
              },
            },
          },
        ]);
        expect(multiSection.configFound, isTrue);
        expect(multiSection.isAvailable, isTrue);
        expect(multiSection.selectedInterface, 'lan');
        expect(multiSection.port, 2202);
        expect(multiSection.passwordAuthAllowed, isTrue);
        expect(multiSection.rootPasswordAuthAllowed, isFalse);
        expect(multiSection.allowsPasswordLoginFor('root'), isFalse);
        expect(multiSection.allowsPasswordLoginFor('admin'), isTrue);
      },
    );
  });

  group('SshConnectionResolver Caching, Coalescing & Race Guards', () {
    late SecureStorageService storage;
    late _StubDropbearApiService api;
    late model.Router routerA;
    late model.Router routerB;
    model.Router? activeRouter;
    String? activeSysauth;
    bool reviewerMode = false;
    DateTime now = DateTime(2026, 1, 1, 12, 0, 0);

    SshConnectionResolver createResolver() {
      return SshConnectionResolver(
        storageRef: () => storage,
        activeRouterRef: () => activeRouter,
        sysauthRef: () => activeSysauth,
        apiServiceRef: () => api,
        reviewerModeRef: () => reviewerMode,
        clock: () => now,
      );
    }

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      SecureStorageService.resetSshStorageStateForTesting();
      storage = SecureStorageService();
      api = _StubDropbearApiService();
      routerA = model.Router(
        id: 'http://192.168.1.1-root',
        ipAddress: '192.168.1.1:8080',
        username: 'root',
        password: 'pwA',
        useHttps: false,
      );
      routerB = model.Router(
        id: 'http://192.168.2.1-root',
        ipAddress: '192.168.2.1',
        username: 'root',
        password: 'pwB',
        useHttps: false,
      );
      activeRouter = routerA;
      activeSysauth = 'token_1';
      reviewerMode = false;
      now = DateTime(2026, 1, 1, 12, 0, 0);
    });

    test(
      'coalesces concurrent callers and caches session port without extra probes',
      () async {
        final completer = Completer<dynamic>();
        api.onDropbearCall = () => completer.future;

        final resolver = createResolver();
        final futures = List.generate(
          5,
          (_) => resolver.resolveConnection(expectedRouterId: routerA.id),
        );

        // Give microtasks a chance to kick off the shared in-flight probe
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(api.dropbearCalls, 1);

        completer.complete([
          0,
          {
            'values': {
              'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '2244'},
            },
          },
        ]);

        final results = await Future.wait(futures);
        for (final r in results) {
          expect(r.port, 2244);
          expect(r.portSource, SshPortResolutionSource.detected);
          expect(r.normalizedHost, '192.168.1.1');
        }

        // Subsequent calls reuse cached resolution with 0 additional probes
        final cached = await resolver.resolveConnection();
        expect(cached.port, 2244);
        expect(api.dropbearCalls, 1);

        // Explicit discovery invalidation triggers fresh probe
        resolver.invalidateDiscoveryForRouter(routerA.id);
        await resolver.resolveConnection();
        expect(api.dropbearCalls, 2);
      },
    );

    test(
      'custom port skips Dropbear discovery completely (0 RPC calls)',
      () async {
        final saveRes = await storage.saveSshProfileConfig(
          SshProfileConfig(
            routerId: routerA.id,
            portMode: SshPortMode.custom,
            customPort: 2299,
          ),
        );
        expect(saveRes.isOk, isTrue);

        final resolver = createResolver();
        final resolved = await resolver.resolveConnection();
        expect(resolved.port, 2299);
        expect(resolved.portSource, SshPortResolutionSource.custom);
        expect(api.dropbearCalls, 0);
      },
    );

    test(
      'applies 15s unavailable cooldown, bypassed on forceRefresh or sysauth token change',
      () async {
        api.onDropbearCall = () => [6]; // permission denied / unavailable
        final resolver = createResolver();

        final first = await resolver.resolveConnection();
        expect(first.port, 22);
        expect(first.portSource, SshPortResolutionSource.unavailable);
        expect(api.dropbearCalls, 1);

        // Inside 15s cooldown with same sysauth -> skips repeat probe
        now = now.add(const Duration(seconds: 10));
        await resolver.resolveConnection();
        expect(api.dropbearCalls, 1);

        // Same target with refreshed sysauth token (e.g. post-login/repair) bypasses cooldown
        activeSysauth = 'token_2_post_repair';
        api.onDropbearCall = () => [
          0,
          {
            'values': {
              'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '2300'},
            },
          },
        ];
        final afterTokenRefresh = await resolver.resolveConnection();
        expect(api.dropbearCalls, 2);
        expect(afterTokenRefresh.port, 2300);

        // Reset to unavailable and verify explicit forceRefreshDiscovery bypasses cooldown
        resolver.invalidateAll();
        api.onDropbearCall = () => [6];
        await resolver.resolveConnection();
        expect(api.dropbearCalls, 3);
        api.onDropbearCall = () => [
          0,
          {
            'values': {
              'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '2301'},
            },
          },
        ];
        final manual = await resolver.resolveConnection(
          forceRefreshDiscovery: true,
        );
        expect(api.dropbearCalls, 4);
        expect(manual.port, 2301);
      },
    );

    test(
      'A -> B -> A switch mid-flight discards stale probe result without poisoning cache',
      () async {
        final staleAProbe = Completer<dynamic>();
        var callCount = 0;
        api.onDropbearCall = () {
          callCount++;
          if (callCount == 1) {
            return staleAProbe.future;
          }
          return [
            0,
            {
              'values': {
                'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '2525'},
              },
            },
          ];
        };

        final resolver = createResolver();
        final scopeA = resolver.captureScope(expectedRouterId: routerA.id)!;
        final inFlightA = resolver.resolveConnection(explicitScope: scopeA);

        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(callCount, 1);

        // User switches A -> B -> A and session invalidates
        activeRouter = routerB;
        resolver.invalidateAll();
        activeRouter = routerA;
        resolver.invalidateAll();

        // Stale probe completes with old port 9999
        staleAProbe.complete([
          0,
          {
            'values': {
              'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '9999'},
            },
          },
        ]);

        final staleResult = await inFlightA;
        expect(staleResult.isCancelled, isTrue);

        // Fresh resolve for A must NOT receive stale 9999 from cache
        final freshA = await resolver.resolveConnection();
        expect(freshA.isCancelled, isFalse);
        expect(freshA.port, 2525);
        expect(callCount, 2);
      },
    );

    test(
      'mismatching expectedRouterId returns cancelled scope synchronously',
      () async {
        final resolver = createResolver();
        expect(resolver.captureScope(expectedRouterId: routerB.id), isNull);
        final res = await resolver.resolveConnection(
          expectedRouterId: routerB.id,
        );
        expect(res.isCancelled, isTrue);
        expect(api.dropbearCalls, 0);
      },
    );

    test(
      'invalidated Dropbear probe completing BEFORE replacement never caches, returns no usable port, and leaves replacement in-flight entry intact',
      () async {
        final probe1 = Completer<dynamic>();
        final probe2 = Completer<dynamic>();
        var call = 0;
        api.onDropbearCall = () {
          call++;
          return call == 1 ? probe1.future : probe2.future;
        };

        final resolver = createResolver();
        final req1a = resolver.resolveConnection();
        final req1b = resolver.resolveConnection();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(call, 1);
        expect(resolver.inFlightProbeCountForTesting, 1);

        // Discovery invalidation bumps per-profile revision while preserving session scope
        final repairedScope = resolver.captureScope(
          expectedRouterId: routerA.id,
        )!;
        resolver.invalidateDiscoveryForRouter(routerA.id);
        expect(resolver.isScopeCurrent(repairedScope), isTrue);

        // Concurrent requests at the new discovery revision share Replacement Probe 2
        final req2a = resolver.resolveConnection();
        final req2b = resolver.resolveConnection();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(call, 2);
        expect(resolver.inFlightProbeCountForTesting, 1);

        // Invalidated Probe 1 finishes FIRST with stale port 2222
        probe1.complete([
          0,
          {
            'values': {
              'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '2222'},
            },
          },
        ]);

        final res1a = await req1a;
        final res1b = await req1b;
        expect(res1a.isCancelled, isTrue);
        expect(res1b.isCancelled, isTrue);
        expect(
          res1a.portResolution.source,
          SshPortResolutionSource.unavailable,
        );
        expect(resolver.cacheCountForTesting, 0);
        expect(resolver.getLastAutoPortResolution(routerA.id), isNull);
        // Older probe's finally cleanup MUST NOT remove replacement Probe 2
        expect(resolver.inFlightProbeCountForTesting, 1);

        // Late caller while Probe 2 is still running STILL joins Probe 2
        final req2c = resolver.resolveConnection();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(call, 2);

        probe2.complete([
          0,
          {
            'values': {
              'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '3333'},
            },
          },
        ]);

        final results2 = await Future.wait([req2a, req2b, req2c]);
        for (final r in results2) {
          expect(r.isCancelled, isFalse);
          expect(r.port, 3333);
          expect(r.portResolution.source, SshPortResolutionSource.detected);
        }
        expect(resolver.cacheCountForTesting, 1);
        expect(resolver.inFlightProbeCountForTesting, 0);
        expect(resolver.getLastAutoPortResolution(routerA.id)?.port, 3333);
      },
    );

    test(
      'invalidated Dropbear probe completing AFTER replacement never overwrites cache or returns usable port',
      () async {
        final probe1 = Completer<dynamic>();
        final probe2 = Completer<dynamic>();
        var call = 0;
        api.onDropbearCall = () {
          call++;
          return call == 1 ? probe1.future : probe2.future;
        };

        final resolver = createResolver();
        final req1 = resolver.resolveConnection();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(call, 1);

        resolver.invalidateDiscoveryForRouter(routerA.id);
        final req2a = resolver.resolveConnection();
        final req2b = resolver.resolveConnection();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(call, 2);

        // Replacement Probe 2 finishes FIRST with port 4444
        probe2.complete([
          0,
          {
            'values': {
              'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '4444'},
            },
          },
        ]);
        final res2a = await req2a;
        final res2b = await req2b;
        expect(res2a.port, 4444);
        expect(res2b.port, 4444);

        // Older invalidated Probe 1 completes AFTER replacement with stale port 2999
        probe1.complete([
          0,
          {
            'values': {
              'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '2999'},
            },
          },
        ]);
        final res1 = await req1;
        expect(res1.isCancelled, isTrue);
        expect(res1.portResolution.source, SshPortResolutionSource.unavailable);

        // Replacement cache 4444 MUST remain intact
        expect(resolver.getLastAutoPortResolution(routerA.id)?.port, 4444);
        final subsequent = await resolver.resolveConnection();
        expect(subsequent.port, 4444);
        expect(call, 2);
      },
    );

    test(
      'discovery invalidation stays separate from session invalidation during repair verification',
      () {
        final resolver = createResolver();
        final scopeA = resolver.captureScope(expectedRouterId: routerA.id)!;
        final genBefore = resolver.currentGeneration;
        final revBefore = resolver.discoveryRevisionFor(routerA.id);

        resolver.invalidateDiscoveryForRouter(routerA.id);
        expect(resolver.currentGeneration, genBefore);
        expect(resolver.discoveryRevisionFor(routerA.id), revBefore + 1);
        expect(resolver.isScopeCurrent(scopeA), isTrue);

        resolver.invalidateAll();
        expect(resolver.currentGeneration, genBefore + 1);
        expect(resolver.isScopeCurrent(scopeA), isFalse);
      },
    );
  });
}
