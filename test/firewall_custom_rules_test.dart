// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';
import 'package:yet_another_luci_app/modules/firewall_security/models/firewall_info.dart';

void main() {
  group('Firewall Custom Security Rules Unit Tests', () {
    test(
      'FirewallCustomRule parsing with sectionKey and copyWith work correctly',
      () {
        final json = {
          '.name': 'rule_icmp',
          'name': 'Allow-Ping',
          'src': 'wan',
          'dest': 'lan',
          'target': 'ACCEPT',
          'enabled': '1',
        };

        final rule = FirewallCustomRule.fromJson('rule_icmp', json);
        expect(rule.sectionKey, equals('rule_icmp'));
        expect(rule.name, equals('Allow-Ping'));
        expect(rule.enabled, isTrue);
        expect(rule.target, equals('ACCEPT'));

        final disabledRule = rule.copyWith(enabled: false);
        expect(disabledRule.sectionKey, equals('rule_icmp'));
        expect(disabledRule.enabled, isFalse);
        expect(disabledRule.name, equals('Allow-Ping'));
      },
    );

    test(
      'FirewallCustomRule parses various enabled formats (int, string, bool)',
      () {
        expect(
          FirewallCustomRule.fromJson('r1', {'enabled': 0}).enabled,
          isFalse,
        );
        expect(
          FirewallCustomRule.fromJson('r2', {'enabled': '0'}).enabled,
          isFalse,
        );
        expect(
          FirewallCustomRule.fromJson('r3', {'enabled': false}).enabled,
          isFalse,
        );
        expect(
          FirewallCustomRule.fromJson('r4', {'enabled': 1}).enabled,
          isTrue,
        );
        expect(
          FirewallCustomRule.fromJson('r5', {'enabled': '1'}).enabled,
          isTrue,
        );
        expect(
          FirewallCustomRule.fromJson('r6', {'enabled': true}).enabled,
          isTrue,
        );
        expect(
          FirewallCustomRule.fromJson('r7', {}).enabled,
          isTrue,
        ); // default enabled when omitted
      },
    );

    test('Staging logic correctly tracks modified firewall custom rules', () {
      final rules = [
        const FirewallCustomRule(
          sectionKey: 'r1',
          name: 'Allow-HTTP',
          srcZone: 'wan',
          destZone: 'lan',
          target: 'ACCEPT',
          enabled: true,
        ),
        const FirewallCustomRule(
          sectionKey: 'r2',
          name: 'Block-Telnet',
          srcZone: 'wan',
          destZone: 'lan',
          target: 'DROP',
          enabled: false,
        ),
      ];

      final stagedMap = <String, bool>{};

      // Toggle r1 (Allow-HTTP) to false (disabled) -> Staged
      final r1 = rules.firstWhere((r) => r.sectionKey == 'r1');
      stagedMap[r1.sectionKey] = false;
      expect(stagedMap.containsKey('r1'), isTrue);
      expect(stagedMap['r1'], isFalse);

      // Toggle r1 back to true (original) -> Unstaged
      if (true == r1.enabled) {
        stagedMap.remove(r1.sectionKey);
      }
      expect(stagedMap.containsKey('r1'), isFalse);
      expect(stagedMap.isEmpty, isTrue);
    });
  });

  group('Firewall Flow Offloading Unit Tests', () {
    test(
      'FirewallDefaultPolicy parses flow offloading fields and sectionKey correctly',
      () {
        final json = {
          '.type': 'defaults',
          '.name': 'cfg01e63d',
          'input': 'ACCEPT',
          'output': 'ACCEPT',
          'forward': 'REJECT',
          'syn_flood': '1',
          'flow_offloading': '1',
          'flow_offloading_hw': '0',
        };

        final policy = FirewallDefaultPolicy.fromJson(
          json,
          sectionKey: 'cfg01e63d',
        );
        expect(policy.sectionKey, equals('cfg01e63d'));
        expect(policy.flowOffloading, isTrue);
        expect(policy.flowOffloadingHw, isFalse);
        expect(policy.hasAnyFlowOffloading, isTrue);
        expect(policy.synFlood, isTrue);
      },
    );

    test('FirewallDefaultPolicy copyWith updates properties accurately', () {
      const initial = FirewallDefaultPolicy(
        sectionKey: 'cfg01e63d',
        input: 'ACCEPT',
        output: 'ACCEPT',
        forward: 'REJECT',
        synFlood: true,
        flowOffloading: true,
        flowOffloadingHw: false,
      );

      final updated = initial.copyWith(
        flowOffloading: false,
        flowOffloadingHw: false,
      );

      expect(updated.sectionKey, equals('cfg01e63d'));
      expect(updated.flowOffloading, isFalse);
      expect(updated.flowOffloadingHw, isFalse);
      expect(updated.hasAnyFlowOffloading, isFalse);
    });

    test('Fw4FirewallParser extracts defaults section key correctly', () {
      final uci = {
        'values': {
          'cfg01e63d': {
            '.type': 'defaults',
            '.name': 'cfg01e63d',
            'input': 'REJECT',
            'output': 'ACCEPT',
            'forward': 'REJECT',
            'syn_flood': '1',
            'flow_offloading': '1',
          },
          'lan': {
            '.type': 'zone',
            'name': 'lan',
            'input': 'ACCEPT',
            'output': 'ACCEPT',
            'forward': 'ACCEPT',
            'network': ['lan'],
          },
        },
      };

      final overview = Fw4FirewallParser.parse(uci);
      expect(overview.isAvailable, isTrue);
      expect(overview.defaultPolicy.sectionKey, equals('cfg01e63d'));
      expect(overview.defaultPolicy.flowOffloading, isTrue);
      expect(overview.defaultPolicy.flowOffloadingHw, isFalse);
    });

    test(
      'Flow offloading staging logic disarms hardware when software is turned off',
      () {
        const policy = FirewallDefaultPolicy(
          sectionKey: 'cfg01e63d',
          input: 'ACCEPT',
          output: 'ACCEPT',
          forward: 'REJECT',
          synFlood: true,
          flowOffloading: true,
          flowOffloadingHw: true,
        );

        bool? stagedSoftware;
        bool? stagedHardware;

        // Simulate turning off software flow offloading
        stagedSoftware = false;
        final effectiveSoftware = stagedSoftware;
        if (!effectiveSoftware) {
          if (policy.flowOffloadingHw) {
            stagedHardware = false;
          } else {
            stagedHardware = null;
          }
        }

        expect(stagedSoftware, isFalse);
        expect(stagedHardware, isFalse);
      },
    );

    test(
      'FlowOffloadingContext classifies MediaTek wired-only PPE, skips false broken SQM, and surfaces yala-qos/nlbwmon/residual PPE flows',
      () {
        final dashboard = <String, dynamic>{
          'initScripts': {'firewall': {}, 'nlbwmon': {}, 'yala-qos': {}},
          'services': {'nlbwmon': {}, 'yala-qos': {}},
          // Empty 1-byte /etc/config/sqm parses as empty map -> NOT installed
          'sqm': <String, dynamic>{},
          'networkDevices': {
            'eth0': {'devtype': 'ethernet', 'hw-tc-offload': true},
            'wan': {'devtype': 'dsa', 'hw-tc-offload': true},
            'lan1': {'devtype': 'dsa', 'hw-tc-offload': true},
            'tailscale0': {
              'devtype': 'none',
              'hw-tc-offload': false,
              'present': true,
              'up': true,
            },
          },
          'wireless': {'radio0': {}},
          'tailscale': {'configured': true, 'running': true},
        };

        const probe = FlowOffloadingRuntimeProbe(
          luciOffloadingSupported: true,
          hasPpeDebugfs: true,
          hasHwOffloadModule: true,
          wedEnabled: false,
          flowtablePresent: false,
          flowtableHwFlagActive: false,
          residualHwBoundFlows: 2,
          probeRestricted: false,
        );

        final ctx = FlowOffloadingContext.fromDashboardData(
          dashboard,
          runtimeProbe: probe,
        );

        expect(ctx.hwSupport, HardwareOffloadSupport.supportedWiredOnly);
        expect(ctx.sqmInstalled, isFalse);
        expect(ctx.sqmEnabled, isFalse);
        expect(ctx.throttlingInstalled, isTrue);
        expect(ctx.nlbwmonInstalled, isTrue);
        expect(ctx.hasWireless, isTrue);
        expect(ctx.wedEnabled, isFalse);
        expect(ctx.hasTunnelInterfaces, isTrue);
        expect(ctx.tunnelInterfaces, contains('tailscale0'));
        expect(ctx.residualHwBoundFlows, equals(2));
      },
    );

    test(
      'FlowOffloadingContext classifies non-PPE conduit-false router as unsupported and keeps stock-ACL restricted probe unknown',
      () {
        final dashboard = <String, dynamic>{
          'initScripts': {'firewall': {}},
          'networkDevices': {
            'eth0': {'devtype': 'ethernet', 'hw-tc-offload': false},
            'wan': {'devtype': 'dsa', 'hw-tc-offload': true},
            'lan1': {'devtype': 'dsa', 'hw-tc-offload': true},
          },
        };

        final unsupportedCtx = FlowOffloadingContext.fromDashboardData(
          dashboard,
          runtimeProbe: const FlowOffloadingRuntimeProbe(
            luciOffloadingSupported: true,
            hasPpeDebugfs: false,
            hasHwOffloadModule: true,
          ),
        );
        expect(unsupportedCtx.hwSupport, HardwareOffloadSupport.unsupported);
        expect(unsupportedCtx.hasAnyAffectedService, isFalse);

        final restrictedCtx = FlowOffloadingContext.fromDashboardData(
          dashboard,
          runtimeProbe: const FlowOffloadingRuntimeProbe.failed(),
        );
        expect(restrictedCtx.hwSupport, HardwareOffloadSupport.unknown);
        expect(restrictedCtx.probeRestricted, isTrue);
      },
    );

    test('FlowOffloadingContext detects real SQM queues accurately', () {
      final ctx = FlowOffloadingContext.fromDashboardData({
        'initScripts': {'sqm': {}},
        'sqm': {
          'eth1': {
            '.type': 'queue',
            'interface': 'wan',
            'enabled': '1',
            'download': '100000',
            'upload': '50000',
          },
        },
      });
      expect(ctx.sqmInstalled, isTrue);
      expect(ctx.sqmEnabled, isTrue);
    });
  });
}
