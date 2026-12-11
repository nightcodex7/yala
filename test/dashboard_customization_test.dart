// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';
import 'package:yet_another_luci_app/models/dashboard_preferences.dart';
import 'package:yet_another_luci_app/state/controllers/throughput_controller.dart';

void main() {
  group('DashboardPreferences Customization Tests', () {
    test(
      'Default DashboardPreferences initializes with expected layout defaults',
      () {
        final prefs = DashboardPreferences();

        expect(prefs.cardOrder.length, equals(8));
        expect(prefs.cardOrder.first, equals('quick_actions'));
        expect(prefs.showQuickActions, isFalse);
        expect(prefs.showDeviceInfo, isTrue);
        expect(prefs.showRealtimeTraffic, isTrue);
        expect(prefs.showSystemVitals, isTrue);
        expect(prefs.showConnectedClients, isTrue);
        expect(prefs.showWirelessNetworks, isTrue);
        expect(prefs.showNetworkInterfaces, isTrue);
        expect(prefs.showSystemModules, isTrue);

        expect(prefs.showCpuLoad, isTrue);
        expect(prefs.showRamUsage, isTrue);
        expect(prefs.showTemperature, isTrue);
        expect(prefs.dismissTemperaturePrompt, isFalse);
        expect(prefs.showLoadAverage, isTrue);
        expect(prefs.showUptime, isTrue);

        expect(prefs.speedUnit, equals('bits'));
        expect(prefs.temperatureUnit, equals('celsius'));
        expect(prefs.showInactiveInterfaces, isTrue);
        expect(prefs.maskPublicIp, isFalse);
      },
    );

    test('isSectionVisible returns accurate status for each card ID', () {
      final prefs = DashboardPreferences(
        showQuickActions: false,
        showSystemVitals: false,
      );

      expect(prefs.isSectionVisible('quick_actions'), isFalse);
      expect(prefs.isSectionVisible('system_vitals'), isFalse);
      expect(prefs.isSectionVisible('device_info'), isTrue);
      expect(prefs.isSectionVisible('realtime_traffic'), isTrue);
    });

    test(
      'Serialization to/from JSON round-trip preserves custom preferences',
      () {
        final customPrefs = DashboardPreferences(
          showQuickActions: false,
          showCpuLoad: false,
          showTemperature: false,
          dismissTemperaturePrompt: true,
          speedUnit: 'bytes',
          temperatureUnit: 'fahrenheit',
          maskPublicIp: true,
          showInactiveInterfaces: false,
          enabledQuickActions: {'reboot', 'flush_dns'},
          cardOrder: [
            'system_vitals',
            'quick_actions',
            'device_info',
            'realtime_traffic',
            'connected_clients',
            'wireless_networks',
            'network_interfaces',
            'system_modules',
          ],
        );

        final json = customPrefs.toJson();
        final restored = DashboardPreferences.fromJson(json);

        expect(restored.showQuickActions, isFalse);
        expect(restored.showCpuLoad, isFalse);
        expect(restored.showTemperature, isFalse);
        expect(restored.dismissTemperaturePrompt, isTrue);
        expect(restored.speedUnit, equals('bytes'));
        expect(restored.temperatureUnit, equals('fahrenheit'));
        expect(restored.maskPublicIp, isTrue);
        expect(restored.showInactiveInterfaces, isFalse);
        expect(
          restored.enabledQuickActions,
          containsAll(['reboot', 'flush_dns']),
        );
        expect(restored.cardOrder.first, equals('system_vitals'));
      },
    );

    test('copyWith properly updates individual preference fields', () {
      final prefs = DashboardPreferences();
      final updated = prefs.copyWith(
        speedUnit: 'bytes',
        temperatureUnit: 'fahrenheit',
        showRamUsage: false,
        showTemperature: false,
        dismissTemperaturePrompt: true,
        cardOrder: ['device_info', 'quick_actions'],
      );

      expect(updated.speedUnit, equals('bytes'));
      expect(updated.temperatureUnit, equals('fahrenheit'));
      expect(updated.showRamUsage, isFalse);
      expect(updated.showTemperature, isFalse);
      expect(updated.dismissTemperaturePrompt, isTrue);
      expect(updated.showCpuLoad, isTrue);
      expect(updated.cardOrder.first, equals('device_info'));
    });

    test(
      'resolveSpecificInterface correctly resolves logical lan interface to Linux device br-lan',
      () {
        final prefs = DashboardPreferences(
          showAllThroughput: false,
          primaryThroughputInterface: 'lan',
        );

        final resolved = ThroughputController.resolveSpecificInterface(
          prefs,
          deviceNameResolver: (iface) {
            if (iface == 'lan') return 'br-lan';
            return iface;
          },
        );

        expect(resolved, equals('br-lan'));
      },
    );
  });

  group('Quick Actions Order Preferences', () {
    test('defaultQuickActions and defaultQuickActionsOrder exclude logout', () {
      expect(
        DashboardPreferences.defaultQuickActions,
        equals(const {'reboot', 'flush_dns', 'guest_wifi', 'vpn', 'refresh'}),
      );
      expect(
        DashboardPreferences.defaultQuickActionsOrder,
        equals(<String>['reboot', 'flush_dns', 'guest_wifi', 'vpn', 'refresh']),
      );

      final prefs = DashboardPreferences();
      expect(prefs.enabledQuickActions, isNot(contains('logout')));
      expect(
        prefs.quickActionsOrder,
        equals(DashboardPreferences.defaultQuickActionsOrder),
      );
    });

    test('quickActionsOrder serializes and deserializes round-trip', () {
      const customOrder = <String>[
        'refresh',
        'vpn',
        'guest_wifi',
        'flush_dns',
        'reboot',
      ];
      final original = DashboardPreferences(
        enabledQuickActions: const {'refresh', 'reboot'},
        quickActionsOrder: customOrder,
      );

      final json = original.toJson();
      expect(json['quickActionsOrder'], equals(customOrder));

      final restored = DashboardPreferences.fromJson(json);
      expect(restored.quickActionsOrder, equals(customOrder));
      expect(restored.enabledQuickActions, equals(const {'refresh', 'reboot'}));
    });

    test(
      'copyWith updates quickActionsOrder and sanitizes invalid/duplicate IDs',
      () {
        final prefs = DashboardPreferences();
        final updated = prefs.copyWith(
          quickActionsOrder: const [
            'refresh',
            'logout',
            'unknown_action',
            'refresh',
            'vpn',
          ],
        );

        expect(
          updated.quickActionsOrder,
          equals(<String>[
            'refresh',
            'vpn',
            'reboot',
            'flush_dns',
            'guest_wifi',
          ]),
        );

        // Omitting quickActionsOrder preserves previous custom order
        final toggled = updated.copyWith(showQuickActions: true);
        expect(toggled.quickActionsOrder, equals(updated.quickActionsOrder));
        expect(toggled.showQuickActions, isTrue);
      },
    );

    test(
      'fromJson falls back cleanly for legacy JSON without quickActionsOrder and strips removed logout ID',
      () {
        final legacyJson = <String, dynamic>{
          'showQuickActions': true,
          'enabledQuickActions': ['reboot', 'vpn', 'logout'],
          'quickActionsOrder': ['logout', 'vpn', 'refresh'],
        };

        final restored = DashboardPreferences.fromJson(legacyJson);
        expect(restored.enabledQuickActions, equals(const {'reboot', 'vpn'}));
        expect(
          restored.quickActionsOrder,
          equals(<String>[
            'vpn',
            'refresh',
            'reboot',
            'flush_dns',
            'guest_wifi',
          ]),
        );
      },
    );

    test(
      'fromJson appends missing actions and deduplicates partial quickActionsOrder and cardOrder',
      () {
        final partialJson = <String, dynamic>{
          'cardOrder': [
            'system_modules',
            'bogus_card',
            'system_modules',
            'quick_actions',
          ],
          'quickActionsOrder': [
            'refresh',
            'bogus_action',
            'refresh',
            'guest_wifi',
          ],
        };

        final restored = DashboardPreferences.fromJson(partialJson);
        expect(restored.cardOrder.first, equals('system_modules'));
        expect(restored.cardOrder[1], equals('quick_actions'));
        expect(
          restored.cardOrder.length,
          equals(DashboardPreferences.defaultCardOrder.length),
        );
        expect(
          restored.cardOrder,
          containsAll(DashboardPreferences.defaultCardOrder),
        );

        expect(
          restored.quickActionsOrder,
          equals(<String>[
            'refresh',
            'guest_wifi',
            'reboot',
            'flush_dns',
            'vpn',
          ]),
        );
      },
    );
  });
}
