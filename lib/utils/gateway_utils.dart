// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';

/// Utility for detecting active local network interfaces and gateway IP addresses.
class GatewayUtils {
  /// Returns `true` if [interfaceName] looks like a Wi-Fi or wired Ethernet/LAN interface.
  static bool isWifiOrEthernetInterface(String interfaceName) {
    final name = interfaceName.toLowerCase();
    return name.contains('wlan') ||
        name.contains('wifi') ||
        name.contains('wl') ||
        name.contains('eth') ||
        (name.contains('en') && !name.contains('entry')) ||
        name.contains('lan');
  }

  /// Returns `true` if [interfaceName] looks like a cellular / mobile-data interface.
  static bool isMobileDataInterface(String interfaceName) {
    final name = interfaceName.toLowerCase();
    return name.startsWith('rmnet') ||
        name.startsWith('ccmni') ||
        name.startsWith('pdp') ||
        name.startsWith('wwan') ||
        name.startsWith('cellular') ||
        name.startsWith('mobile') ||
        name.startsWith('gprs') ||
        name.startsWith('3g') ||
        name.startsWith('4g') ||
        name.startsWith('5g') ||
        name.startsWith('lte') ||
        name.startsWith('ppp');
  }

  /// Returns `true` when [ipAddress] is a valid RFC-1918 private IPv4 address
  /// (`10.0.0.0/8`, `172.16.0.0/12`, or `192.168.0.0/16`).
  static bool isRfc1918Ipv4(String ipAddress) {
    final parts = ipAddress.trim().split('.');
    if (parts.length != 4) return false;
    final octets = <int>[];
    for (final part in parts) {
      final value = int.tryParse(part);
      if (value == null || value < 0 || value > 255) return false;
      octets.add(value);
    }
    final o0 = octets[0];
    final o1 = octets[1];
    if (o0 == 10) return true;
    if (o0 == 172 && o1 >= 16 && o1 <= 31) return true;
    if (o0 == 192 && o1 == 168) return true;
    return false;
  }

  /// Lists active non-loopback IPv4 addresses on Wi-Fi/Ethernet interfaces.
  static Future<List<String>> detectLocalLanIpv4s({
    bool onlyPrivateRfc1918 = false,
  }) async {
    final result = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );

      for (final interface in interfaces) {
        if (!isWifiOrEthernetInterface(interface.name)) continue;
        for (final addr in interface.addresses) {
          if (addr.isLoopback || addr.type != InternetAddressType.IPv4) {
            continue;
          }
          if (onlyPrivateRfc1918 && !isRfc1918Ipv4(addr.address)) {
            continue;
          }
          if (!result.contains(addr.address)) {
            result.add(addr.address);
          }
        }
      }
    } catch (_) {}
    return result;
  }

  /// Detects the IPv4 default gateway IP on active Wi-Fi or Ethernet network interfaces.
  static Future<String?> detectGatewayIp() async {
    final ips = await detectLocalLanIpv4s();
    for (final ip in ips) {
      final parts = ip.split('.');
      if (parts.length == 4) {
        return '${parts[0]}.${parts[1]}.${parts[2]}.1';
      }
    }
    return null;
  }
}
