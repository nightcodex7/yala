// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';
import 'package:yet_another_luci_app/utils/self_device_guard.dart';

void main() {
  group('SelfDeviceGuard Tests', () {
    test('normalizeMac formats MAC address consistently', () {
      expect(
        SelfDeviceGuard.normalizeMac('aa-bb-cc-dd-ee-ff'),
        equals('AA:BB:CC:DD:EE:FF'),
      );
      expect(
        SelfDeviceGuard.normalizeMac('AA:BB:CC:DD:EE:FF'),
        equals('AA:BB:CC:DD:EE:FF'),
      );
    });

    test(
      'getLocalDeviceAddresses returns a non-null set of strings without throwing',
      () async {
        final addrs = await SelfDeviceGuard.getLocalDeviceAddresses();
        expect(addrs, isA<Set<String>>());
      },
    );

    test('isSelfDevice handles null or invalid inputs gracefully', () async {
      expect(await SelfDeviceGuard.isSelfDevice(null, null), isFalse);
      expect(await SelfDeviceGuard.isSelfDevice('', ''), isFalse);
      expect(await SelfDeviceGuard.isSelfDevice('N/A', 'N/A'), isFalse);
    });

    test('isSelfDevice matches loopback or local address if present', () async {
      final addrs = await SelfDeviceGuard.getLocalDeviceAddresses();
      if (addrs.isNotEmpty) {
        final firstAddr = addrs.first;
        expect(await SelfDeviceGuard.isSelfDevice(null, firstAddr), isTrue);
      }
    });

    test(
      'isSelfDevice resolves MAC via router IP-MAC bindings and rejects IP strings compared directly to MACs',
      () async {
        SelfDeviceGuard.setMockLocalAddresses({'192.168.1.50', 'fd00::50'});
        // Even if an attacker or bogus entry shares digits, IP-only list doesn't match MAC
        expect(
          await SelfDeviceGuard.isSelfDevice('AA:BB:CC:DD:EE:11', null),
          isFalse,
        );

        SelfDeviceGuard.updateRouterIpMacBindings('router_1', {
          '192.168.1.50': 'AA:BB:CC:DD:EE:11',
          '192.168.1.99': 'AA:BB:CC:DD:EE:99',
        }, setAsActive: true);

        expect(
          await SelfDeviceGuard.isSelfDevice(
            'aa-bb-cc-dd-ee-11',
            null,
            'router_1',
          ),
          isTrue,
        );
        expect(
          await SelfDeviceGuard.isSelfDevice(
            'AA:BB:CC:DD:EE:99',
            null,
            'router_1',
          ),
          isFalse,
        );
        // Isolated per router: router_2 has no binding for EE:11
        expect(
          await SelfDeviceGuard.isSelfDevice(
            'AA:BB:CC:DD:EE:11',
            null,
            'router_2',
          ),
          isFalse,
        );

        SelfDeviceGuard.clearRouterContext();
        SelfDeviceGuard.setMockLocalAddresses(null);
      },
    );

    test(
      'getDiscoveredManagementPorts strictly isolates routers and null never merges',
      () {
        SelfDeviceGuard.clearRouterContext();
        SelfDeviceGuard.setDiscoveredManagementPorts('router_a', {8443});
        SelfDeviceGuard.setDiscoveredManagementPorts('router_b', {9443});

        expect(
          SelfDeviceGuard.getDiscoveredManagementPorts(null),
          equals({22, 80, 443}),
        );
        expect(
          SelfDeviceGuard.getDiscoveredManagementPorts('router_a'),
          equals({22, 80, 443, 8443}),
        );
        expect(
          SelfDeviceGuard.getDiscoveredManagementPorts('router_b'),
          equals({22, 80, 443, 9443}),
        );
        expect(
          SelfDeviceGuard.getDiscoveredManagementPorts('router_unknown'),
          equals({22, 80, 443}),
        );

        SelfDeviceGuard.clearRouterContext();
      },
    );

    test(
      'isManagementLockoutRisk honors OpenWrt disabled, intra-zone, custom/VPN zone, destIp, and family semantics',
      () async {
        SelfDeviceGuard.clearRouterContext();
        SelfDeviceGuard.setMockLocalAddresses({'10.8.0.2'});
        SelfDeviceGuard.updateRouterTopologyContext(
          'http://192.168.1.1-root',
          const RouterSelfGuardTopology(
            routerIps: {'192.168.1.1', 'fd00::1'},
            managementSrcZones: {'lan', 'vpn'},
            managementDestZones: {'lan'},
            activeSessionIsIpv6: false,
          ),
        );

        // Disabled rules never cause lockout
        expect(
          await SelfDeviceGuard.isManagementLockoutRisk(
            target: 'DROP',
            srcZone: 'lan',
            destZone: '',
            destPort: '80',
            proto: 'tcp',
            enabled: false,
          ),
          isFalse,
        );

        // Ordinary lan->lan intra-zone drop without router destIp is safe
        expect(
          await SelfDeviceGuard.isManagementLockoutRisk(
            target: 'DROP',
            srcZone: 'lan',
            destZone: 'lan',
            destPort: '443',
            proto: 'tcp',
          ),
          isFalse,
        );

        // Intra-zone drop explicitly targeting router IP is blocked
        expect(
          await SelfDeviceGuard.isManagementLockoutRisk(
            target: 'DROP',
            srcZone: 'lan',
            destZone: 'lan',
            destIp: '192.168.1.1',
            destPort: '443',
            proto: 'tcp',
            routerId: 'http://192.168.1.1-root',
          ),
          isTrue,
        );

        // Custom/VPN zone input & forwarded management path rules are guarded
        expect(
          await SelfDeviceGuard.isManagementLockoutRisk(
            target: 'DROP',
            srcZone: 'vpn',
            destZone: '',
            destPort: '443',
            proto: 'tcp',
            routerId: 'http://192.168.1.1-root',
          ),
          isTrue,
        );
        expect(
          await SelfDeviceGuard.isManagementLockoutRisk(
            target: 'REJECT',
            srcZone: 'vpn',
            destZone: 'lan',
            destPort: '80',
            proto: 'tcp',
            routerId: 'http://192.168.1.1-root',
          ),
          isTrue,
        );
        // Guest zone blocking forwarded access to lan does not lock out VPN manager
        expect(
          await SelfDeviceGuard.isManagementLockoutRisk(
            target: 'DROP',
            srcZone: 'guest',
            destZone: 'lan',
            destPort: '80',
            proto: 'tcp',
            routerId: 'http://192.168.1.1-root',
          ),
          isFalse,
        );

        // IPv6-only rule does not lock out active IPv4 session
        expect(
          await SelfDeviceGuard.isManagementLockoutRisk(
            target: 'DROP',
            srcZone: 'vpn',
            destZone: '',
            destPort: '443',
            proto: 'tcp',
            family: 'ipv6',
            routerId: 'http://192.168.1.1-root',
          ),
          isFalse,
        );

        // Wildcard dest with explicit non-router destIp is permitted
        expect(
          await SelfDeviceGuard.isManagementLockoutRisk(
            target: 'DROP',
            srcZone: 'lan',
            destZone: '*',
            destIp: '8.8.8.8',
            destPort: '443',
            proto: 'tcp',
            routerId: 'http://192.168.1.1-root',
          ),
          isFalse,
        );

        SelfDeviceGuard.clearRouterContext();
        SelfDeviceGuard.setMockLocalAddresses(null);
      },
    );
  });
}
