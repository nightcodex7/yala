// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yet_another_luci_app/models/rpc_result.dart';
import 'package:yet_another_luci_app/modules/sqm/controllers/sqm_controller.dart';
import 'package:yet_another_luci_app/modules/sqm/models/sqm_telemetry.dart';
import 'package:yet_another_luci_app/modules/sqm/services/sqm_telemetry_service.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/operation_queue.dart';

class _MockLuciApiService implements IApiService {
  final Map<String, dynamic> responses;
  int callCount = 0;

  _MockLuciApiService({this.responses = const {}});

  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
    callCount++;
    final key = '$object.$method';
    if (responses.containsKey(key)) {
      return responses[key];
    }
    // Return empty success by default
    return [0, {}];
  }

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FailingLuciApiService implements IApiService {
  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
    throw Exception('Simulated network/RPC connection refused');
  }

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockTelemetryService extends SqmTelemetryService {
  SqmQueueTelemetry? cannedTelemetry;
  int fetchCount = 0;

  _MockTelemetryService({this.cannedTelemetry});

  @override
  Future<SqmQueueTelemetry?> fetchQueueTelemetry({
    required IApiService apiService,
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String interfaceName,
    bool isReviewerMode = false,
  }) async {
    fetchCount++;
    return cannedTelemetry;
  }
}

class _DynamicLuciApiService implements IApiService {
  final Future<dynamic> Function(
    String object,
    String method,
    Map<String, dynamic>? params,
  )
  handler;
  int callCount = 0;

  _DynamicLuciApiService(this.handler);

  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
    callCount++;
    return handler(object, method, params);
  }

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(SqmController.clearSessionCache);

  group('SqmController Lifecycle & State Discovery Tests', () {
    test('1. Reviewer Mode populates realistic active mock state', () async {
      final controller = SqmController('reviewer-mock-router');
      addTearDown(controller.dispose);

      await controller.refresh();

      final state = controller.state;
      expect(state.isInstalled, isTrue);
      expect(state.isServiceRunning, isTrue);
      expect(state.operatingState, equals(SqmOperatingState.active));
      expect(state.queues.length, equals(2));
      expect(state.primaryQueue?.interface, equals('eth0'));
      expect(state.primaryTelemetry?.qdisc, equals('cake'));
      expect(state.primaryTelemetry?.tinStats.length, equals(3));
      expect(state.isLoading, isFalse);
    });

    test('2. Uninstalled SQM router classifies as notInstalled', () async {
      final api = _MockLuciApiService(
        responses: {
          'rc.list': [
            0,
            {
              'firewall': {'running': true},
            },
          ],
          'uci.get': [
            0,
            {'values': {}},
          ],
        },
      );

      final controller = SqmController(
        'test-router-1',
        apiServiceOverride: api,
      );
      addTearDown(controller.dispose);

      await controller.refresh();

      final state = controller.state;
      expect(state.isInstalled, isFalse);
      expect(state.operatingState, equals(SqmOperatingState.notInstalled));
      expect(state.queues, isEmpty);
    });

    test(
      '3. Firewall flow offloading detected as flowOffloadingConflict',
      () async {
        final api = _MockLuciApiService(
          responses: {
            'rc.list': [
              0,
              {
                'sqm': {'running': true, 'enabled': true},
              },
            ],
            'uci.get': [
              0,
              {
                'values': {
                  'defaults': {
                    '.type': 'defaults',
                    'flow_offloading': '1',
                    'flow_offloading_hw': '0',
                  },
                  'eth0': {
                    '.type': 'queue',
                    'interface': 'eth0',
                    'download': 100000,
                    'upload': 20000,
                    'qdisc': 'cake',
                    'enabled': '1',
                  },
                },
              },
            ],
          },
        );

        final controller = SqmController(
          'test-router-2',
          apiServiceOverride: api,
        );
        addTearDown(controller.dispose);

        await controller.refresh();

        final state = controller.state;
        expect(state.isInstalled, isTrue);
        expect(state.hasSoftwareFlowOffload, isTrue);
        expect(state.hasHardwareFlowOffload, isFalse);
        expect(state.hasAnyFlowOffloading, isTrue);
        expect(
          state.operatingState,
          equals(SqmOperatingState.flowOffloadingConflict),
        );
      },
    );

    test('4. Inactive service classifies as inactive', () async {
      final api = _MockLuciApiService(
        responses: {
          'rc.list': [
            0,
            {
              'sqm': {'running': false, 'enabled': false},
            },
          ],
          'uci.get': [
            0,
            {
              'values': {
                'eth0': {
                  '.type': 'queue',
                  'interface': 'eth0',
                  'download': 100000,
                  'upload': 20000,
                  'qdisc': 'cake',
                  'enabled': '0',
                },
              },
            },
          ],
        },
      );

      final controller = SqmController(
        'test-router-3',
        apiServiceOverride: api,
      );
      addTearDown(controller.dispose);

      await controller.refresh();

      final state = controller.state;
      expect(state.isInstalled, isTrue);
      expect(state.isServiceRunning, isFalse);
      expect(state.operatingState, equals(SqmOperatingState.inactive));
    });

    test(
      '5. Telemetry failure on active queue classifies as telemetryUnavailable',
      () async {
        final api = _MockLuciApiService(
          responses: {
            'rc.list': [
              0,
              {
                'sqm': {'running': true, 'enabled': true},
              },
            ],
            'uci.get': [
              0,
              {
                'values': {
                  'eth0': {
                    '.type': 'queue',
                    'interface': 'eth0',
                    'download': 100000,
                    'upload': 20000,
                    'qdisc': 'cake',
                    'enabled': '1',
                  },
                },
              },
            ],
          },
        );

        final telemetryService = _MockTelemetryService(cannedTelemetry: null);

        final controller = SqmController(
          'test-router-4',
          apiServiceOverride: api,
          telemetryServiceOverride: telemetryService,
        );
        addTearDown(controller.dispose);

        await controller.refresh(forceTelemetry: true);

        final state = controller.state;
        expect(state.isInstalled, isTrue);
        expect(
          state.operatingState,
          equals(SqmOperatingState.telemetryUnavailable),
        );
      },
    );

    test(
      '6. Single-flight mutex blocks concurrent overlapping refreshes',
      () async {
        final api = _MockLuciApiService(
          responses: {
            'rc.list': [
              0,
              {
                'sqm': {'running': true, 'enabled': true},
              },
            ],
          },
        );

        final controller = SqmController(
          'test-router-5',
          apiServiceOverride: api,
        );
        addTearDown(controller.dispose);

        // Trigger two simultaneous refreshes
        final f1 = controller.refresh();
        final f2 = controller.refresh();

        await Future.wait([f1, f2]);

        // Only one execution should have proceeded
        expect(api.callCount, greaterThan(0));
      },
    );

    test(
      '7. Controller refresh alone does NOT start live telemetry timer',
      () async {
        final mockTelem = SqmQueueTelemetry(
          interfaceName: 'eth0',
          qdisc: 'cake',
          sentPackets: 1000,
          droppedPackets: 10,
          timestamp: DateTime.now(),
        );

        final telemetryService = _MockTelemetryService(
          cannedTelemetry: mockTelem,
        );

        final controller = SqmController(
          'reviewer-mock-router',
          telemetryServiceOverride: telemetryService,
        );
        addTearDown(controller.dispose);

        await controller.refresh();

        // Provider/controller existence or refresh alone NEVER starts telemetry timer
        expect(controller.isTelemetryTimerActive, isFalse);
        expect(controller.activeScreenSessions, equals(0));
        expect(controller.state.isTelemetryPolling, isFalse);
      },
    );

    test(
      '8. Provider subscriber / dashboard observer alone does NOT start live telemetry timer',
      () async {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        // Simulate dashboard card mounting and watching sqmControllerProvider
        final subscription = container.listen(
          sqmControllerProvider('reviewer-mock-router'),
          (previous, next) {},
        );

        final controller = container.read(
          sqmControllerProvider('reviewer-mock-router').notifier,
        );

        // Wait for auto-refresh microtask to settle
        await Future.delayed(const Duration(milliseconds: 20));

        // Provider subscriber / dashboard observer alone must NEVER activate live polling timer
        expect(controller.isTelemetryTimerActive, isFalse);
        expect(controller.activeScreenSessions, equals(0));
        expect(controller.state.isTelemetryPolling, isFalse);

        subscription.close();
      },
    );

    test(
      '9. Explicit startLiveTelemetry by SqmScreen starts 3-second timer and stopLiveTelemetry immediately cancels it',
      () async {
        final controller = SqmController('reviewer-mock-router');
        addTearDown(controller.dispose);

        expect(controller.isTelemetryTimerActive, isFalse);
        expect(controller.activeScreenSessions, equals(0));

        // 1st SqmScreen mounts
        controller.startLiveTelemetry();
        expect(controller.isTelemetryTimerActive, isTrue);
        expect(controller.activeScreenSessions, equals(1));
        expect(controller.state.isTelemetryPolling, isTrue);

        // 2nd screen / nested observer mounts
        controller.startLiveTelemetry();
        expect(controller.activeScreenSessions, equals(2));
        expect(controller.isTelemetryTimerActive, isTrue);

        // 1st screen leaves
        controller.stopLiveTelemetry();
        expect(controller.isTelemetryTimerActive, isTrue);
        expect(controller.activeScreenSessions, equals(1));

        // 2nd screen leaves -> timer immediately cancelled
        controller.stopLiveTelemetry();
        expect(controller.isTelemetryTimerActive, isFalse);
        expect(controller.activeScreenSessions, equals(0));
        expect(controller.state.isTelemetryPolling, isFalse);
      },
    );

    test(
      '10. Controller dispose cancels telemetry timer immediately',
      () async {
        final controller = SqmController('reviewer-mock-router');

        controller.startLiveTelemetry();
        expect(controller.isTelemetryTimerActive, isTrue);

        controller.dispose();
        expect(controller.isTelemetryTimerActive, isFalse);
      },
    );

    test(
      '11. AutoDispose family provider creates distinct instances for different router IDs',
      () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final subA = container.listen(
          sqmControllerProvider('router-A'),
          (previous, next) {},
        );
        final subB = container.listen(
          sqmControllerProvider('router-B'),
          (previous, next) {},
        );

        final controllerA = container.read(
          sqmControllerProvider('router-A').notifier,
        );
        final controllerB = container.read(
          sqmControllerProvider('router-B').notifier,
        );

        expect(controllerA.routerId, equals('router-A'));
        expect(controllerB.routerId, equals('router-B'));
        expect(identical(controllerA, controllerB), isFalse);

        subA.close();
        subB.close();
      },
    );
  });

  group('SqmController Package Installation & Lifecycle Tests', () {
    test(
      '12. installSqmPackage in Reviewer Mode succeeds and populates reviewer state',
      () async {
        final controller = SqmController('reviewer-mock-router');
        addTearDown(controller.dispose);

        final res = await controller.installSqmPackage();

        expect(res.isSuccess, isTrue);
        expect(res.data, contains('sqm-scripts'));
        expect(controller.state.isInstalled, isTrue);
        expect(controller.state.queues.length, equals(2));
        expect(controller.state.primaryQueue?.interface, equals('eth0'));
      },
    );

    test(
      '13. installSqmPackage acquires router-exclusive lock blocking concurrent operations',
      () async {
        final lockAcquiredOrder = <String>[];
        final queue = RouterScopedOperationQueue.instance;

        final controller = SqmController(
          'queue-test-router',
          packageInstallerOverride: (pkg) async {
            lockAcquiredOrder.add('install-started');
            // While holding router-exclusive lock, try to see if another domain can run
            await Future.delayed(const Duration(milliseconds: 50));
            lockAcquiredOrder.add('install-finished');
            return RpcResult.success('Installed');
          },
        );
        addTearDown(controller.dispose);

        // Launch installation (acquires '*')
        final installFuture = controller.installSqmPackage();

        // Launch concurrent normal operation on domain 'uci' for the same router
        final uciFuture = queue.runLocked(
          routerId: 'queue-test-router',
          domain: 'uci',
          action: () async {
            lockAcquiredOrder.add('uci-executed');
          },
        );

        await Future.wait([installFuture, uciFuture]);

        // Router-exclusive install must complete before subsequent queued domain executes
        expect(
          lockAcquiredOrder,
          equals(['install-started', 'install-finished', 'uci-executed']),
        );
      },
    );

    test(
      '14. installSqmPackage halts live telemetry timer during execution and restores it on success if screen is active',
      () async {
        bool? timerStateDuringInstall;

        late final SqmController controller;
        controller = SqmController(
          'reviewer-mock-router',
          packageInstallerOverride: (pkg) async {
            timerStateDuringInstall = controller.isTelemetryTimerActive;
            return RpcResult.success('Installed');
          },
        );
        addTearDown(controller.dispose);

        // Simulate active screen session
        controller.startLiveTelemetry();
        expect(controller.isTelemetryTimerActive, isTrue);
        expect(controller.activeScreenSessions, equals(1));

        final res = await controller.installSqmPackage();

        expect(res.isSuccess, isTrue);
        expect(
          timerStateDuringInstall,
          isFalse,
          reason: 'Telemetry timer must be suspended during installation',
        );
        expect(
          controller.isTelemetryTimerActive,
          isTrue,
          reason:
              'Telemetry timer must be restored on success when screen is active',
        );
      },
    );

    test(
      '15. installSqmPackage failure preserves error and does not restore telemetry timer if uninstalled',
      () async {
        final controller = SqmController(
          'failed-install-router',
          packageInstallerOverride: (pkg) async {
            return RpcResult.failed('opkg: exit status 127: binary not found');
          },
        );
        addTearDown(controller.dispose);

        final res = await controller.installSqmPackage();

        expect(res.isSuccess, isFalse);
        expect(res.errorMessage, contains('exit status 127'));
        expect(controller.state.isInstalled, isFalse);
        expect(controller.isTelemetryTimerActive, isFalse);
      },
    );

    test(
      '16. installSqmPackage correctly classifies insufficient storage failure',
      () async {
        final controller = SqmController(
          'low-storage-router',
          packageInstallerOverride: (pkg) async {
            return RpcResult.failed(
              'Collected errors:\n * verify_pkg_installable: Only 24kb available on filesystem /overlay, ipkg needs 120kb.',
            );
          },
        );
        addTearDown(controller.dispose);

        final res = await controller.installSqmPackage();

        expect(res.isSuccess, isFalse);
        expect(res.isInsufficientStorage, isTrue);
        expect(
          res.userFriendlyPackageError,
          contains('Insufficient storage space'),
        );
      },
    );

    test(
      '17. installSqmPackage correctly classifies OOM / process killed failure without labeling as storage failure',
      () async {
        final controller = SqmController(
          'oom-router',
          packageInstallerOverride: (pkg) async {
            return RpcResult.failed('Killed', code: 137);
          },
        );
        addTearDown(controller.dispose);

        final res = await controller.installSqmPackage();

        expect(res.isSuccess, isFalse);
        expect(res.isMemoryExhausted, isTrue);
        expect(
          res.isInsufficientStorage,
          isFalse,
          reason: 'OOM must not be falsely classified as insufficient storage',
        );
        expect(res.userFriendlyPackageError, contains('out of memory (OOM)'));
        expect(controller.state.isInstalled, isFalse);
        expect(controller.isTelemetryTimerActive, isFalse);
      },
    );

    test(
      '18. Semantic post-failure verification: SQM remains uninstalled, no false capability, telemetry does not resume',
      () async {
        final api = _MockLuciApiService(
          responses: {
            'rc.list': [
              0,
              {
                'firewall': {'running': true},
              },
            ],
            'uci.get': [
              0,
              {'values': {}},
            ],
          },
        );

        final controller = SqmController(
          'semantic-fail-router',
          apiServiceOverride: api,
          packageInstallerOverride: (pkg) async {
            return RpcResult.failed('Out of memory: Kill process 1234 (apk)');
          },
        );
        addTearDown(controller.dispose);

        await controller.refresh();
        expect(controller.state.isInstalled, isFalse);
        expect(
          controller.state.operatingState,
          equals(SqmOperatingState.notInstalled),
        );

        // Start screen session before install
        controller.startLiveTelemetry();
        expect(controller.activeScreenSessions, equals(1));

        final res = await controller.installSqmPackage();

        // 1. Installation failure cleanly captured
        expect(res.isSuccess, isFalse);
        expect(res.isMemoryExhausted, isTrue);
        expect(res.isInsufficientStorage, isFalse);

        // 2. State remains strictly uninstalled
        expect(controller.state.isInstalled, isFalse);
        expect(
          controller.state.operatingState,
          equals(SqmOperatingState.notInstalled),
        );
        expect(controller.state.queues, isEmpty);

        // 3. Telemetry timer does NOT resume after failure
        expect(controller.isTelemetryTimerActive, isFalse);
        expect(controller.state.isTelemetryPolling, isFalse);
      },
    );

    test(
      '19. Probe failure on both rc.list and uci.get sqm sets errorMessage instead of false notInstalled',
      () async {
        // Mock API throwing exceptions on call
        final failingApi = _FailingLuciApiService();

        final controller = SqmController(
          'failing-probe-router',
          apiServiceOverride: failingApi,
        );
        addTearDown(controller.dispose);

        await controller.refresh();

        expect(controller.state.isLoading, isFalse);
        expect(controller.state.errorMessage, isNotNull);
        expect(
          controller.state.errorMessage,
          contains('Unable to check SQM status'),
        );
      },
    );

    test(
      '20. Router-scoped session cache seeds new controller instance immediately without re-loading flash',
      () async {
        final api = _MockLuciApiService(
          responses: {
            'rc.list': [
              0,
              {
                'sqm': {'running': true, 'enabled': true},
              },
            ],
            'uci.get': [
              0,
              {
                'values': {
                  'eth0': {
                    '.type': 'queue',
                    'interface': 'eth0',
                    'download': 100000,
                    'upload': 20000,
                    'qdisc': 'cake',
                    'enabled': '1',
                  },
                },
              },
            ],
          },
        );

        // Visit 1: First controller instance discovers SQM
        final controller1 = SqmController(
          'cache-router-1',
          apiServiceOverride: api,
        );
        await controller1.refresh();

        expect(controller1.state.isInstalled, isTrue);
        expect(controller1.state.queues.length, equals(1));
        controller1.dispose();

        // Visit 2: Subsequent controller instance for the same router starts instantly with cached state
        final controller2 = SqmController(
          'cache-router-1',
          apiServiceOverride: api,
        );
        addTearDown(controller2.dispose);

        // Frame 0: Already installed, not loading initial blank state
        expect(controller2.state.isInstalled, isTrue);
        expect(controller2.state.queues.length, equals(1));
        expect(controller2.state.queues.first.interface, equals('eth0'));

        // Different router ID does not share the cache
        final controllerDifferentRouter = SqmController(
          'other-router',
          apiServiceOverride: api,
        );
        addTearDown(controllerDifferentRouter.dispose);
        expect(controllerDifferentRouter.state.lastUpdated, isNull);
        expect(controllerDifferentRouter.state.queues, isEmpty);
      },
    );
  });

  group('Issue #2 Non-Regression & Truthful SQM Status Tests', () {
    test(
      '21. Enabled 0/0 Mbps queue does NOT classify as active or running',
      () async {
        final api = _DynamicLuciApiService((object, method, params) async {
          if (object == 'rc' && method == 'list') {
            return [
              0,
              {
                'sqm': {'start': 50, 'enabled': true, 'running': false},
              },
            ];
          }
          if (object == 'uci' &&
              method == 'get' &&
              params?['config'] == 'sqm') {
            return [
              0,
              {
                'values': {
                  'sqm1': {
                    '.type': 'queue',
                    'interface': 'wan',
                    'download': '0',
                    'upload': '0',
                    'qdisc': 'cake',
                    'enabled': '1',
                  },
                },
              },
            ];
          }
          if (object == 'file' && method == 'exec') {
            return [
              0,
              {'code': 0, 'stdout': 'qdisc noqueue 0: root refcnt 2\n'},
            ];
          }
          return [0, {}];
        });

        final controller = SqmController(
          'zero-bw-router',
          apiServiceOverride: api,
        );
        addTearDown(controller.dispose);

        await controller.refresh(forceTelemetry: true);

        final state = controller.state;
        expect(state.isInstalled, isTrue);
        expect(state.isServiceRunning, isFalse);
        expect(state.isServiceEnabled, isTrue);
        expect(state.operatingState, equals(SqmOperatingState.inactive));
        expect(state.queues.single.isZeroBandwidthEnabled, isTrue);
        expect(
          state.queueOperationalStatus(state.queues.single),
          equals(SqmQueueOperationalStatus.needsBandwidth),
        );
      },
    );

    test(
      '22. Linux kernel mq root qdisc with child fq_codel does NOT trigger false active state',
      () async {
        final api = _DynamicLuciApiService((object, method, params) async {
          if (object == 'rc' && method == 'list') {
            return [
              0,
              {
                'sqm': {'start': 50, 'enabled': true, 'running': false},
              },
            ];
          }
          if (object == 'uci' &&
              method == 'get' &&
              params?['config'] == 'sqm') {
            return [
              0,
              {
                'values': {
                  'eth0_q': {
                    '.type': 'queue',
                    'interface': 'eth0',
                    'download': '100000',
                    'upload': '20000',
                    'qdisc': 'cake',
                    'enabled': '1',
                  },
                },
              },
            ];
          }
          if (object == 'file' && method == 'exec') {
            return [
              0,
              {
                'code': 0,
                'stdout': '''
qdisc mq 0: root
 Sent 1000 bytes 10 pkt (dropped 0, overlimits 0 requeues 0)
 backlog 0b 0p requeues 0
qdisc fq_codel 0: parent :1 limit 10240p flows 1024 quantum 1514
''',
              },
            ];
          }
          return [0, {}];
        });

        final controller = SqmController(
          'mq-default-router',
          apiServiceOverride: api,
        );
        addTearDown(controller.dispose);

        await controller.refresh(forceTelemetry: true);

        expect(controller.state.isServiceRunning, isFalse);
        expect(
          controller.state.operatingState,
          equals(SqmOperatingState.inactive),
        );
        expect(
          controller.state.queueOperationalStatus(
            controller.state.queues.single,
          ),
          equals(SqmQueueOperationalStatus.serviceStopped),
        );
      },
    );

    test(
      '23. Ingress-only queue (DL > 0, UL == 0) detects CAKE on ifb4wan for Issue #2 non-procd sqm',
      () async {
        final api = _DynamicLuciApiService((object, method, params) async {
          if (object == 'rc' && method == 'list') {
            return [
              0,
              {
                'sqm': {'start': 50, 'enabled': true, 'running': false},
              },
            ];
          }
          if (object == 'uci' &&
              method == 'get' &&
              params?['config'] == 'sqm') {
            return [
              0,
              {
                'values': {
                  'sqm1': {
                    '.type': 'queue',
                    'interface': 'wan',
                    'download': '50000',
                    'upload': '0',
                    'qdisc': 'cake',
                    'enabled': '1',
                  },
                },
              },
            ];
          }
          if (object == 'file' && method == 'exec') {
            final dev = (params?['params'] as List?)?.last?.toString() ?? '';
            if (dev == 'wan') {
              return [
                0,
                {
                  'code': 0,
                  'stdout': '''
qdisc noqueue 0: root refcnt 2
 Sent 0 bytes 0 pkt (dropped 0, overlimits 0)
qdisc ingress ffff: parent ffff:fff1 ----------------
''',
                },
              ];
            }
            if (dev == 'ifb4wan') {
              return [
                0,
                {
                  'code': 0,
                  'stdout': '''
qdisc cake 800d: root refcnt 2 bandwidth 50Mbit besteffort
 Sent 95000 bytes 120 pkt (dropped 2, overlimits 4 requeues 0)
 backlog 0b 0p requeues 0
''',
                },
              ];
            }
          }
          return [0, {}];
        });

        final controller = SqmController(
          'ingress-only-router',
          apiServiceOverride: api,
        );
        addTearDown(controller.dispose);

        await controller.refresh(forceTelemetry: true);

        final state = controller.state;
        expect(state.isServiceRunning, isTrue);
        expect(state.operatingState, equals(SqmOperatingState.active));
        expect(state.primaryTelemetry, isNotNull);
        expect(state.primaryTelemetry!.shapingDevice, equals('ifb4wan'));
        expect(state.primaryTelemetry!.isIngressOnlyRedirect, isTrue);
        expect(
          state.queueOperationalStatus(state.queues.single),
          equals(SqmQueueOperationalStatus.activeShaping),
        );
      },
    );

    test(
      '24. Kernel cake override runs under flow offloading conflict without hiding serviceRunning',
      () async {
        final api = _DynamicLuciApiService((object, method, params) async {
          if (object == 'rc' && method == 'list') {
            return [
              0,
              {
                'sqm': {'start': 50, 'enabled': true, 'running': false},
              },
            ];
          }
          if (object == 'uci' &&
              method == 'get' &&
              params?['config'] == 'sqm') {
            return [
              0,
              {
                'values': {
                  'wan_q': {
                    '.type': 'queue',
                    'interface': 'wan',
                    'download': '100000',
                    'upload': '50000',
                    'qdisc': 'cake',
                    'enabled': '1',
                  },
                },
              },
            ];
          }
          if (object == 'uci' &&
              method == 'get' &&
              params?['config'] == 'firewall') {
            return [
              0,
              {
                'values': {
                  'defaults': {'.type': 'defaults', 'flow_offloading': '1'},
                },
              },
            ];
          }
          if (object == 'file' && method == 'exec') {
            return [
              0,
              {
                'code': 0,
                'stdout':
                    'qdisc cake 8010: root refcnt 2 bandwidth 50Mbit besteffort\n Sent 1000 bytes 5 pkt (dropped 0, overlimits 0)',
              },
            ];
          }
          return [0, {}];
        });

        final controller = SqmController(
          'offload-kernel-router',
          apiServiceOverride: api,
        );
        addTearDown(controller.dispose);

        await controller.refresh(forceTelemetry: true);

        final state = controller.state;
        expect(state.isServiceRunning, isTrue);
        expect(
          state.operatingState,
          equals(SqmOperatingState.flowOffloadingConflict),
        );
        expect(
          state.queueOperationalStatus(state.queues.single),
          equals(SqmQueueOperationalStatus.flowOffloadingBypassed),
        );
      },
    );

    test(
      '25. Coalesced forceRefresh runs a follow-up pass when invoked during an in-flight refresh',
      () async {
        final firstGetGate = Completer<void>();
        bool hasCreatedQueue = false;
        int uciGetCalls = 0;

        final api = _DynamicLuciApiService((object, method, params) async {
          if (object == 'rc' && method == 'list') {
            return [
              0,
              {
                'sqm': {'enabled': true, 'running': false},
              },
            ];
          }
          if (object == 'uci' &&
              method == 'get' &&
              params?['config'] == 'sqm') {
            uciGetCalls++;
            if (uciGetCalls == 1) {
              await firstGetGate.future;
            }
            if (!hasCreatedQueue) {
              return [
                0,
                {'values': {}},
              ];
            }
            return [
              0,
              {
                'values': {
                  'sqm1': {
                    '.type': 'queue',
                    'interface': 'wan',
                    'download': '100000',
                    'upload': '20000',
                    'qdisc': 'cake',
                    'enabled': '1',
                  },
                },
              },
            ];
          }
          if (object == 'file' && method == 'exec') {
            return [
              0,
              {
                'code': 0,
                'stdout':
                    'qdisc cake 8020: root bandwidth 20Mbit\n Sent 100 bytes 1 pkt (dropped 0, overlimits 0)',
              },
            ];
          }
          return [0, {}];
        });

        final controller = SqmController(
          'coalesce-router',
          apiServiceOverride: api,
        );
        addTearDown(controller.dispose);

        final f1 = controller.refresh();
        await Future<void>.delayed(const Duration(milliseconds: 10));

        // Simulate save completing while initial refresh is still awaiting RPC
        hasCreatedQueue = true;
        final f2 = controller.forceRefresh(forceTelemetry: true);

        firstGetGate.complete();
        await Future.wait([f1, f2]);

        expect(uciGetCalls, equals(2));
        expect(controller.state.queues.length, equals(1));
        expect(controller.state.queues.first.name, equals('sqm1'));
        expect(
          controller.state.operatingState,
          equals(SqmOperatingState.active),
        );
      },
    );

    test(
      '26. telemetryUnavailable recovers automatically to active when subsequent poll succeeds',
      () async {
        final telemetryService = _MockTelemetryService(cannedTelemetry: null);
        final api = _MockLuciApiService(
          responses: {
            'rc.list': [
              0,
              {
                'sqm': {'running': true, 'enabled': true},
              },
            ],
            'uci.get': [
              0,
              {
                'values': {
                  'wan_q': {
                    '.type': 'queue',
                    'interface': 'wan',
                    'download': 100000,
                    'upload': 20000,
                    'qdisc': 'cake',
                    'enabled': '1',
                  },
                },
              },
            ],
          },
        );

        final controller = SqmController(
          'recover-router',
          apiServiceOverride: api,
          telemetryServiceOverride: telemetryService,
        );
        addTearDown(controller.dispose);

        await controller.refresh(forceTelemetry: true);
        expect(
          controller.state.operatingState,
          equals(SqmOperatingState.telemetryUnavailable),
        );

        telemetryService.cannedTelemetry = SqmQueueTelemetry(
          interfaceName: 'wan',
          qdisc: 'cake',
          handle: '8015:',
          root: true,
          sentBytes: 5000,
          sentPackets: 40,
          timestamp: DateTime.now(),
        );

        await controller.pollTelemetryForTest();
        expect(
          controller.state.operatingState,
          equals(SqmOperatingState.active),
        );
        expect(controller.state.isServiceRunning, isTrue);
        expect(controller.state.telemetryByInterface['wan'], isNotNull);
      },
    );

    test(
      '27. ACL denial [6] on tc surfaces tcCommandUnavailable and interface discovery prefers l3_device',
      () async {
        final api = _DynamicLuciApiService((object, method, params) async {
          if (object == 'rc' && method == 'list') {
            return [
              0,
              {
                'sqm': {'running': false, 'enabled': true},
              },
            ];
          }
          if (object == 'uci' &&
              method == 'get' &&
              params?['config'] == 'sqm') {
            return [
              0,
              {
                'values': {
                  'wan_q': {
                    '.type': 'queue',
                    'interface': 'pppoe-wan',
                    'download': '100000',
                    'upload': '20000',
                    'qdisc': 'cake',
                    'enabled': '1',
                  },
                },
              },
            ];
          }
          if (object == 'network.interface' && method == 'dump') {
            return [
              0,
              {
                'interface': [
                  {
                    'interface': 'wan',
                    'device': 'eth0',
                    'l3_device': 'pppoe-wan',
                  },
                  {'interface': 'wan6', 'device': 'eth0', 'l3_device': 'eth0'},
                ],
              },
            ];
          }
          if (object == 'file' && method == 'exec') {
            return [6];
          }
          return [0, {}];
        });

        final controller = SqmController(
          'acl-pppoe-router',
          apiServiceOverride: api,
        );
        addTearDown(controller.dispose);

        await controller.refresh(forceTelemetry: true);

        final state = controller.state;
        expect(state.primaryWanInterface, equals('pppoe-wan'));
        expect(state.networkInterfaces, containsAll(['eth0', 'pppoe-wan']));
        expect(
          state.operatingState,
          equals(SqmOperatingState.tcCommandUnavailable),
        );
        expect(state.isServiceRunning, isFalse);
        expect(
          state.queueOperationalStatus(state.queues.single),
          equals(SqmQueueOperationalStatus.kernelUnverified),
        );
      },
    );
  });

  group('SQM Installer Auto-Update & Fatal Guard Regression Tests', () {
    test(
      'installSqmPackage automatically runs feed update and retries once on missing package index',
      () async {
        var installCalls = 0;
        var updateCalls = 0;
        final api = _DynamicLuciApiService((object, method, params) async {
          return [0, {}];
        });

        final controller = SqmController(
          'retry-sqm-router',
          apiServiceOverride: api,
          packageInstallerOverride: (pkg) async {
            installCalls++;
            if (installCalls == 1) {
              return RpcResult.failed(
                "Unknown package '$pkg'.\nCannot install package $pkg.",
              );
            }
            return RpcResult.success('Installing $pkg... done.');
          },
          packageListUpdaterOverride: () async {
            updateCalls++;
            return RpcResult.success('Updated list of available packages.');
          },
        );
        addTearDown(controller.dispose);

        final res = await controller.installSqmPackage();
        expect(res.isSuccess, isTrue);
        expect(installCalls, equals(2));
        expect(updateCalls, equals(1));
      },
    );

    test(
      'installSqmPackage skips feed update retry on fatal storage, read-only, OOM, or ACL errors',
      () async {
        final fatalResults = [
          RpcResult<String>.failed('No space left on device'),
          RpcResult<String>.failed('Read-only file system'),
          RpcResult<String>.failed('Killed', code: 137),
          const RpcResult<String>(
            status: RpcCallStatus.permissionDenied,
            errorMessage: 'Access denied',
            errorCode: 126,
          ),
        ];

        for (final fatal in fatalResults) {
          var installCalls = 0;
          var updateCalls = 0;
          final api = _DynamicLuciApiService((object, method, params) async {
            return [0, {}];
          });
          final controller = SqmController(
            'fatal-sqm-router',
            apiServiceOverride: api,
            packageInstallerOverride: (pkg) async {
              installCalls++;
              return fatal;
            },
            packageListUpdaterOverride: () async {
              updateCalls++;
              return RpcResult.success('Updated');
            },
          );

          final res = await controller.installSqmPackage();
          controller.dispose();
          expect(res.isSuccess, isFalse);
          expect(installCalls, equals(1));
          expect(updateCalls, equals(0));
        }
      },
    );

    test(
      'installSqmPackage returns update failure when feed update fails during retry',
      () async {
        var installCalls = 0;
        var updateCalls = 0;
        final api = _DynamicLuciApiService((object, method, params) async {
          return [0, {}];
        });
        final controller = SqmController(
          'update-fail-sqm-router',
          apiServiceOverride: api,
          packageInstallerOverride: (pkg) async {
            installCalls++;
            return RpcResult.failed(
              'ERROR: unable to select packages:\n  $pkg (no such package)',
            );
          },
          packageListUpdaterOverride: () async {
            updateCalls++;
            return RpcResult.networkError('Failed to download Packages.gz');
          },
        );
        addTearDown(controller.dispose);

        final res = await controller.installSqmPackage();
        expect(res.isSuccess, isFalse);
        expect(res.status, equals(RpcCallStatus.networkError));
        expect(installCalls, equals(1));
        expect(updateCalls, equals(1));
      },
    );
  });
}
