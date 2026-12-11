// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/config/feature_flags.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/screens/login_screen.dart';
import 'package:yet_another_luci_app/services/network_config_service.dart';
import 'package:yet_another_luci_app/utils/gateway_utils.dart';

class _FakeInterfaceAddress extends Fake implements InterfaceAddress {
  _FakeInterfaceAddress(this._inner);
  final InternetAddress _inner;

  @override
  String get address => _inner.address;

  @override
  bool get isLoopback => _inner.isLoopback;

  @override
  InternetAddressType get type => _inner.type;
}

class _FakeNetworkInterface implements NetworkInterface {
  @override
  final String name;
  @override
  final List<InterfaceAddress> addresses;
  @override
  final int index = 1;

  _FakeNetworkInterface({
    required this.name,
    required List<InternetAddress> addresses,
  }) : addresses = addresses.map(_FakeInterfaceAddress.new).toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    NetworkConfigService.getActiveLanInfoOverrideForTesting = null;
  });

  group('IPv4 Unsigned Bitmath & CIDR Subnet Logic', () {
    test('IPv4 math validates octets and masks across /1 to /30', () {
      expect(GatewayUtils.parseIpv4ToInt('172.16.5.42'), equals(0xAC10052A));
      expect(GatewayUtils.intToIpv4(0xAC100001), equals('172.16.0.1'));

      // Invalid octets & non-IPv4 formats must return null cleanly
      expect(GatewayUtils.parseIpv4ToInt('256.1.1.1'), isNull);
      expect(GatewayUtils.parseIpv4ToInt('192.168.-1.1'), isNull);
      expect(GatewayUtils.parseIpv4ToInt('192.168.1'), isNull);
      expect(GatewayUtils.parseIpv4ToInt('fe80::1'), isNull);

      // Subnet boundaries across /1../30 without signed overflow
      expect(
        GatewayUtils.computeNetworkGatewayIp('172.16.5.42', 16),
        '172.16.0.1',
      );
      expect(
        GatewayUtils.computeNetworkGatewayIp('10.20.30.40', 8),
        '10.0.0.1',
      );
      expect(
        GatewayUtils.computeNetworkGatewayIp('192.168.12.70', 20),
        '192.168.0.1',
      );
      expect(
        GatewayUtils.computeNetworkGatewayIp('192.168.5.70', 22),
        '192.168.4.1',
      );
      expect(
        GatewayUtils.computeNetworkGatewayIp('192.168.1.90', 26),
        '192.168.1.65',
      );
      expect(
        GatewayUtils.computeNetworkGatewayIp('192.168.1.6', 30),
        '192.168.1.5',
      );
      // On /1, (ip & 0x80000000) + 1 is 0.0.0.1 (non-RFC1918), so computeNetworkGatewayIp
      // refuses to suggest a non-private address while unsigned subnet membership still holds.
      expect(GatewayUtils.computeNetworkGatewayIp('10.1.2.3', 1), isNull);
      expect(GatewayUtils.isIpInSubnet('10.0.0.1', '10.1.2.3', 1), isTrue);

      expect(
        GatewayUtils.isIpInSubnet('172.16.0.1', '172.16.5.42', 16),
        isTrue,
      );
      expect(
        GatewayUtils.isIpInSubnet('172.16.0.0', '172.16.5.42', 16),
        isFalse,
      );
      expect(
        GatewayUtils.isIpInSubnet('172.16.255.255', '172.16.5.42', 16),
        isFalse,
      );
      expect(
        GatewayUtils.isIpInSubnet('172.17.0.1', '172.16.5.42', 16),
        isFalse,
      );
    });

    test(
      'GatewayUtils treats /0 /31 /32 and null prefix as no guess',
      () async {
        expect(GatewayUtils.computeNetworkGatewayIp('192.168.1.42', 0), isNull);
        expect(
          GatewayUtils.computeNetworkGatewayIp('192.168.1.42', 31),
          isNull,
        );
        expect(
          GatewayUtils.computeNetworkGatewayIp('192.168.1.42', 32),
          isNull,
        );
        expect(
          GatewayUtils.computeNetworkGatewayIp('192.168.1.42', null),
          isNull,
        );

        final p32 = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => const LanInfoSnapshot(
            localIp: '192.168.1.42',
            gatewayIp: null,
            prefixLength: 32,
          ),
        );
        expect(p32.gatewayIp, isNull);

        final pNull = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => const LanInfoSnapshot(
            localIp: '192.168.1.42',
            gatewayIp: null,
            prefixLength: null,
          ),
        );
        expect(pNull.gatewayIp, equals('192.168.1.1'));
      },
    );
  });

  group('Extended Gateway Decision Table & Probe Safety', () {
    test(
      'Disabling enableNativeNetworkDiscovery restores legacy /24 discovery',
      () async {
        expect(FeatureFlags.enableNativeNetworkDiscovery, isTrue);

        int nativeCalls = 0;
        int probeCalls = 0;
        final detected = await GatewayUtils.detectNetworkInfo(
          enableNativeDiscovery: false,
          nativeInfoProvider: () async {
            nativeCalls++;
            return const LanInfoSnapshot(
              localIp: '172.16.5.42',
              gatewayIp: '172.16.0.1',
              prefixLength: 16,
            );
          },
          interfacesProvider: () async => [
            _FakeNetworkInterface(
              name: 'wlan0',
              addresses: [InternetAddress('172.16.5.42')],
            ),
          ],
          openWrtProber: (_) async {
            probeCalls++;
            return OpenWrtProbeOutcome.openWrt;
          },
        );

        expect(nativeCalls, 0);
        expect(probeCalls, 0);
        expect(detected.gatewayIp, equals('172.16.5.1'));
        expect(detected.usedProbe, isFalse);
      },
    );

    test(
      'GatewayUtils uses native gateway matching legacy /24 directly',
      () async {
        int probeCalls = 0;
        final detected = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => const LanInfoSnapshot(
            localIp: '192.168.1.42',
            gatewayIp: '192.168.1.1',
            prefixLength: 24,
          ),
          openWrtProber: (_) async {
            probeCalls++;
            return OpenWrtProbeOutcome.openWrt;
          },
        );

        expect(probeCalls, 0);
        expect(detected.gatewayIp, equals('192.168.1.1'));
        expect(detected.usedProbe, isFalse);
      },
    );

    test(
      'GatewayUtils probes /24 candidates and picks OpenWrt responder .254',
      () async {
        final probed = <String>[];
        final detected = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => const LanInfoSnapshot(
            localIp: '192.168.1.42',
            gatewayIp: '192.168.1.254',
            prefixLength: 24,
          ),
          openWrtProber: (ip) async {
            probed.add(ip);
            return ip == '192.168.1.254'
                ? OpenWrtProbeOutcome.openWrt
                : OpenWrtProbeOutcome.unreachableOrTimeout;
          },
        );

        expect(probed, containsAll(['192.168.1.254', '192.168.1.1']));
        expect(detected.usedProbe, isTrue);
        expect(detected.probeInconclusive, isFalse);
        expect(detected.gatewayIp, equals('192.168.1.254'));
      },
    );

    test(
      'GatewayUtils chooses x.x.x.1 when both candidates respond as OpenWrt',
      () async {
        final detected = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => const LanInfoSnapshot(
            localIp: '192.168.1.42',
            gatewayIp: '192.168.1.254',
            prefixLength: 24,
          ),
          openWrtProber: (_) async => OpenWrtProbeOutcome.openWrt,
        );

        expect(detected.usedProbe, isTrue);
        expect(detected.probeInconclusive, isFalse);
        expect(detected.gatewayIp, equals('192.168.1.1'));
      },
    );

    test(
      'GatewayUtils treats non-OpenWrt probe answer as inconclusive and falls back to x.x.x.1',
      () async {
        final detected = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => const LanInfoSnapshot(
            localIp: '192.168.1.42',
            gatewayIp: '192.168.1.254',
            prefixLength: 24,
          ),
          openWrtProber: (_) async => OpenWrtProbeOutcome.nonOpenWrt,
        );

        expect(detected.usedProbe, isTrue);
        expect(detected.probeInconclusive, isTrue);
        expect(detected.gatewayIp, equals('192.168.1.1'));
      },
    );

    test(
      'GatewayUtils prefers native gateway 172.16.0.1 on /16 subnet',
      () async {
        int probeCalls = 0;
        final detected = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => const LanInfoSnapshot(
            localIp: '172.16.5.42',
            gatewayIp: '172.16.0.1',
            prefixLength: 16,
          ),
          openWrtProber: (_) async {
            probeCalls++;
            return OpenWrtProbeOutcome.openWrt;
          },
        );
        expect(probeCalls, 0);
        expect(detected.gatewayIp, equals('172.16.0.1'));

        // Also verify iOS path where OS omits native gatewayIp on /16
        final iosDetected = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => const LanInfoSnapshot(
            localIp: '172.16.5.42',
            gatewayIp: null,
            prefixLength: 16,
          ),
        );
        expect(iosDetected.gatewayIp, equals('172.16.0.1'));
      },
    );

    test(
      'GatewayUtils uses CIDR gateway only on /25-/30 when x.x.x.1 is outside subnet',
      () async {
        int probeCalls = 0;
        final detected = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => const LanInfoSnapshot(
            localIp: '192.168.1.130',
            gatewayIp: null,
            prefixLength: 25,
          ),
          openWrtProber: (_) async {
            probeCalls++;
            return OpenWrtProbeOutcome.openWrt;
          },
        );

        expect(probeCalls, 0);
        expect(detected.gatewayIp, equals('192.168.1.129'));
        expect(detected.gatewayIp, isNot('192.168.1.1'));
      },
    );

    test(
      'GatewayUtils ignores native gateway outside device subnet or IPv6-only',
      () async {
        final outOfSubnet = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => const LanInfoSnapshot(
            localIp: '192.168.10.42',
            gatewayIp: '10.0.0.1',
            prefixLength: 24,
          ),
        );
        expect(outOfSubnet.gatewayIp, equals('192.168.10.1'));

        final ipv6Only = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => const LanInfoSnapshot(
            localIp: '172.16.5.42',
            gatewayIp: 'fe80::1',
            prefixLength: 16,
          ),
        );
        expect(ipv6Only.gatewayIp, equals('172.16.0.1'));
      },
    );

    test(
      'GatewayUtils skips probe and uses legacy fallback on non-RFC1918 local IP',
      () async {
        int probeCalls = 0;
        final detected = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => const LanInfoSnapshot(
            localIp: '100.64.5.10',
            gatewayIp: '100.64.5.254',
            prefixLength: 24,
          ),
          openWrtProber: (_) async {
            probeCalls++;
            return OpenWrtProbeOutcome.openWrt;
          },
        );

        expect(probeCalls, 0);
        expect(detected.usedProbe, isFalse);
        expect(detected.gatewayIp, equals('100.64.5.1'));
      },
    );

    test('GatewayUtils never returns device own IP as gateway', () async {
      final hotspotSelf = await GatewayUtils.detectNetworkInfo(
        nativeInfoProvider: () async => const LanInfoSnapshot(
          localIp: '192.168.43.1',
          gatewayIp: '192.168.43.1',
          prefixLength: 24,
        ),
      );
      expect(hotspotSelf.gatewayIp, isNull);

      final hotspotAlt = await GatewayUtils.detectNetworkInfo(
        nativeInfoProvider: () async => const LanInfoSnapshot(
          localIp: '192.168.43.10',
          gatewayIp: '192.168.43.10',
          prefixLength: 24,
        ),
      );
      expect(hotspotAlt.gatewayIp, isNull);
    });

    test(
      'GatewayUtils and LanNetworkResolver pick deterministically between Wi-Fi and Ethernet',
      () async {
        final orderA = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => null,
          interfacesProvider: () async => [
            _FakeNetworkInterface(
              name: 'wlan0',
              addresses: [InternetAddress('192.168.1.42')],
            ),
            _FakeNetworkInterface(
              name: 'eth0',
              addresses: [InternetAddress('172.16.5.42')],
            ),
          ],
        );

        final orderB = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => null,
          interfacesProvider: () async => [
            _FakeNetworkInterface(
              name: 'eth0',
              addresses: [InternetAddress('172.16.5.42')],
            ),
            _FakeNetworkInterface(
              name: 'wlan0',
              addresses: [InternetAddress('192.168.1.42')],
            ),
          ],
        );

        expect(orderA.interfaceName, equals('eth0'));
        expect(orderA.localIp, equals('172.16.5.42'));
        expect(orderA.interfaceName, equals(orderB.interfaceName));
        expect(orderA.gatewayIp, equals(orderB.gatewayIp));
      },
    );

    test('GatewayUtils never probes when VPN or cellular is active', () async {
      int probeCalls = 0;
      final vpnActive = await GatewayUtils.detectNetworkInfo(
        nativeInfoProvider: () async => const LanInfoSnapshot(
          localIp: '192.168.1.42',
          gatewayIp: '192.168.1.254',
          prefixLength: 24,
          isVpnActive: true,
        ),
        openWrtProber: (_) async {
          probeCalls++;
          return OpenWrtProbeOutcome.openWrt;
        },
      );
      expect(probeCalls, 0);
      expect(vpnActive.usedProbe, isFalse);
      expect(vpnActive.gatewayIp, equals('192.168.1.254'));

      final cellActive = await GatewayUtils.detectNetworkInfo(
        nativeInfoProvider: () async => const LanInfoSnapshot(
          localIp: '192.168.1.42',
          gatewayIp: '192.168.1.254',
          prefixLength: 24,
          isCellularActive: true,
        ),
        openWrtProber: (_) async {
          probeCalls++;
          return OpenWrtProbeOutcome.openWrt;
        },
      );
      expect(probeCalls, 0);
      expect(cellActive.usedProbe, isFalse);
    });

    test(
      'Probe respects <=450ms bound and never hangs on stalled responders',
      () async {
        final sw = Stopwatch()..start();
        final detected = await GatewayUtils.detectNetworkInfo(
          nativeInfoProvider: () async => const LanInfoSnapshot(
            localIp: '192.168.1.42',
            gatewayIp: '192.168.1.254',
            prefixLength: 24,
          ),
          probeTimeout: const Duration(milliseconds: 60),
          openWrtProber: (_) async {
            await Future<void>.delayed(const Duration(seconds: 3));
            return OpenWrtProbeOutcome.openWrt;
          },
        );
        sw.stop();

        expect(sw.elapsedMilliseconds, lessThan(450));
        expect(detected.usedProbe, isTrue);
        expect(detected.probeInconclusive, isTrue);
        expect(detected.gatewayIp, equals('192.168.1.1'));
      },
    );

    testWidgets(
      'LoginScreen prefills native /16 gateway (172.16.0.1) from NetworkConfigService',
      (tester) async {
        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({});
        NetworkConfigService.getActiveLanInfoOverrideForTesting = () async =>
            const LanInfoSnapshot(
              localIp: '172.16.5.42',
              gatewayIp: '172.16.0.1',
              prefixLength: 16,
              interfaceName: 'wlan0',
            );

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

        expect(find.text('172.16.0.1'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );
  });
}
