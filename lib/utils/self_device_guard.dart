// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:yet_another_luci_app/modules/firewall_security/utils/firewall_validator.dart';
import 'package:yet_another_luci_app/utils/client_naming_helper.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import 'package:yet_another_luci_app/widgets/luci_guardrail.dart';

/// Per-router network topology context used by [SelfDeviceGuard] to evaluate
/// cross-zone, custom-zone, VPN, and IPv4/IPv6 firewall rules accurately.
class RouterSelfGuardTopology {
  final Set<String> routerIps;
  final Set<String> managementSrcZones;
  final Set<String> managementDestZones;
  final bool? activeSessionIsIpv6;

  const RouterSelfGuardTopology({
    this.routerIps = const {},
    this.managementSrcZones = const {},
    this.managementDestZones = const {},
    this.activeSessionIsIpv6,
  });
}

class SelfDeviceGuard {
  static final RegExp _strictMacRegex = RegExp(
    r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$',
  );

  // Local device IPs discovered via NetworkInterface.list() (never MACs).
  static Set<String>? _cachedLocalIps;
  static DateTime? _lastCacheTime;

  // Test mock overrides (split cleanly between IPs and MACs).
  static bool _hasMockAddresses = false;
  static Set<String> _mockLocalIps = <String>{};
  static Set<String> _mockLocalMacs = <String>{};
  static Set<String> _explicitMockSelfMacs = <String>{};

  // Router-scoped discovery caches (strictly isolated per canonical router key).
  static String? _activeRouterId;
  static final Map<String, Set<int>> _routerManagementPortsCache = {};
  static final Map<String, Map<String, String>> _routerIpMacBindings = {};
  static final Map<String, RouterSelfGuardTopology> _routerTopologyCache = {};

  static String? _canonicalRouterKey(String? routerId) {
    final trimmed = routerId?.trim().toLowerCase();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }

  static String _normalizeIp(String raw) {
    var trimmed = raw.trim().toLowerCase();
    final zoneIdx = trimmed.indexOf('%');
    if (zoneIdx > 0) {
      trimmed = trimmed.substring(0, zoneIdx);
    }
    if (trimmed.startsWith('[') &&
        trimmed.endsWith(']') &&
        trimmed.length > 2) {
      trimmed = trimmed.substring(1, trimmed.length - 1);
    }
    return trimmed;
  }

  static String? _normalizeValidMac(String? mac) {
    if (mac == null) return null;
    final trimmed = mac.trim();
    if (trimmed.isEmpty || trimmed.toUpperCase() == 'N/A') return null;
    final normalized = ClientNamingHelper.normalizeMac(trimmed);
    if (!_strictMacRegex.hasMatch(normalized)) return null;
    if (normalized == '00:00:00:00:00:00' ||
        normalized == 'FF:FF:FF:FF:FF:FF') {
      return null;
    }
    return normalized;
  }

  static bool _isWildcard(String? value) {
    if (value == null) return true;
    final clean = value.trim().toLowerCase();
    return clean.isEmpty || clean == '*' || clean == 'any';
  }

  static void setActiveRouterId(String? routerId) {
    _activeRouterId = _canonicalRouterKey(routerId);
  }

  @visibleForTesting
  static void setMockLocalAddresses(Set<String>? addresses) {
    if (addresses == null) {
      _cachedLocalIps = null;
      _lastCacheTime = null;
      _hasMockAddresses = false;
      _mockLocalIps = <String>{};
      _mockLocalMacs = <String>{};
    } else {
      final ips = <String>{};
      final macs = <String>{};
      for (final entry in addresses) {
        final mac = _normalizeValidMac(entry);
        if (mac != null) {
          macs.add(mac);
        } else {
          final normIp = _normalizeIp(entry);
          if (normIp.isNotEmpty) {
            ips.add(normIp);
          }
        }
      }
      _mockLocalIps = ips;
      _mockLocalMacs = macs;
      _cachedLocalIps = ips;
      _lastCacheTime = DateTime.now();
      _hasMockAddresses = true;
    }
  }

  @visibleForTesting
  static void setMockSelfMacs(Set<String>? macs) {
    if (macs == null) {
      _explicitMockSelfMacs = <String>{};
    } else {
      _explicitMockSelfMacs = macs
          .map(_normalizeValidMac)
          .whereType<String>()
          .toSet();
    }
  }

  @visibleForTesting
  static void setMockRouterManagementPorts(String routerId, Set<int>? ports) {
    final key = _canonicalRouterKey(routerId);
    if (key == null) return;
    if (ports == null) {
      _routerManagementPortsCache.remove(key);
    } else {
      _routerManagementPortsCache[key] = Set<int>.from(ports);
    }
  }

  /// Caches discovered management ports for [routerId].
  static void setDiscoveredManagementPorts(String routerId, Set<int> ports) {
    final key = _canonicalRouterKey(routerId);
    if (key == null) return;
    _routerManagementPortsCache[key] = Set<int>.from(ports);
  }

  /// Returns known management ports strictly scoped to [routerId], always
  /// including `{22, 80, 443}`. Never merges ports across different routers.
  static Set<int> getDiscoveredManagementPorts([String? routerId]) {
    const standard = <int>{22, 80, 443};
    final key = _canonicalRouterKey(routerId);
    if (key == null) return Set<int>.from(standard);
    final routerPorts = _routerManagementPortsCache[key];
    if (routerPorts != null && routerPorts.isNotEmpty) {
      return {...standard, ...routerPorts};
    }
    return Set<int>.from(standard);
  }

  /// Clears discovered management ports cache. If [routerId] is provided, clears only that router.
  static void clearDiscoveredManagementPorts([String? routerId]) {
    final key = _canonicalRouterKey(routerId);
    if (key != null) {
      _routerManagementPortsCache.remove(key);
    } else {
      _routerManagementPortsCache.clear();
    }
  }

  /// Records router-observed IP -> MAC bindings (from ARP/NDP, DHCP leases, or
  /// aggregated clients) for [routerId] so the device's managing MAC can be
  /// resolved without platform MAC queries (blocked on modern Android/iOS).
  static void updateRouterIpMacBindings(
    String routerId,
    Map<String, String> ipToMacBindings, {
    bool setAsActive = false,
  }) {
    final key = _canonicalRouterKey(routerId);
    if (key == null) return;
    if (setAsActive) {
      _activeRouterId = key;
    }
    final cleanMap = <String, String>{};
    ipToMacBindings.forEach((ip, mac) {
      final normIp = _normalizeIp(ip);
      final normMac = _normalizeValidMac(mac);
      if (normIp.isNotEmpty && normMac != null) {
        cleanMap[normIp] = normMac;
      }
    });
    _routerIpMacBindings[key] = cleanMap;
  }

  /// Records firewall zones and router management IPs for [routerId].
  static void updateRouterTopologyContext(
    String routerId,
    RouterSelfGuardTopology topology, {
    bool setAsActive = false,
  }) {
    final key = _canonicalRouterKey(routerId);
    if (key == null) return;
    if (setAsActive) {
      _activeRouterId = key;
    }
    _routerTopologyCache[key] = RouterSelfGuardTopology(
      routerIps: topology.routerIps
          .map(_normalizeIp)
          .where((s) => s.isNotEmpty)
          .toSet(),
      managementSrcZones: topology.managementSrcZones
          .map((s) => s.trim().toLowerCase())
          .where((s) => s.isNotEmpty)
          .toSet(),
      managementDestZones: topology.managementDestZones
          .map((s) => s.trim().toLowerCase())
          .where((s) => s.isNotEmpty)
          .toSet(),
      activeSessionIsIpv6: topology.activeSessionIsIpv6,
    );
  }

  /// Clears all cached ports, IP-MAC bindings, and topology for [routerId],
  /// or for every router if [routerId] is null.
  static void clearRouterContext([String? routerId]) {
    final key = _canonicalRouterKey(routerId);
    if (key != null) {
      _routerManagementPortsCache.remove(key);
      _routerIpMacBindings.remove(key);
      _routerTopologyCache.remove(key);
      if (_activeRouterId == key) {
        _activeRouterId = null;
      }
    } else {
      _routerManagementPortsCache.clear();
      _routerIpMacBindings.clear();
      _routerTopologyCache.clear();
      _activeRouterId = null;
    }
  }

  /// Migrates in-memory self-device guard caches when a router ID changes,
  /// avoiding overwriting pre-existing destination keys.
  static void migrateRouterContext(String oldId, String newId) {
    final oldKey = _canonicalRouterKey(oldId);
    final newKey = _canonicalRouterKey(newId);
    if (oldKey == null || newKey == null || oldKey == newKey) return;

    final ports = _routerManagementPortsCache.remove(oldKey);
    if (ports != null) {
      _routerManagementPortsCache.putIfAbsent(newKey, () => ports);
    }
    final bindings = _routerIpMacBindings.remove(oldKey);
    if (bindings != null) {
      _routerIpMacBindings.putIfAbsent(newKey, () => bindings);
    }
    final topology = _routerTopologyCache.remove(oldKey);
    if (topology != null) {
      _routerTopologyCache.putIfAbsent(newKey, () => topology);
    }
    if (_activeRouterId == oldKey) {
      _activeRouterId = newKey;
    }
  }

  /// Fetches all active local network IP addresses of this device.
  ///
  /// When mock addresses were explicitly injected via [setMockLocalAddresses],
  /// returns that mock set directly for test compatibility.
  static Future<Set<String>> getLocalDeviceAddresses() async {
    if (_hasMockAddresses) {
      return {..._mockLocalIps, ..._mockLocalMacs};
    }
    final now = DateTime.now();
    if (_cachedLocalIps != null &&
        _lastCacheTime != null &&
        now.difference(_lastCacheTime!) < const Duration(seconds: 10)) {
      return _cachedLocalIps!;
    }

    final addresses = <String>{};
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        includeLinkLocal: true,
      ).timeout(const Duration(seconds: 2), onTimeout: () => []);
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final raw = addr.address.toLowerCase().trim();
          final norm = _normalizeIp(raw);
          if (raw.isNotEmpty) {
            addresses.add(raw);
          }
          if (norm.isNotEmpty) {
            addresses.add(norm);
          }
        }
      }
    } catch (_) {}

    _cachedLocalIps = addresses;
    _lastCacheTime = now;
    return addresses;
  }

  static Future<Set<String>> _getLocalIpsOnly() async {
    if (_hasMockAddresses) {
      return _mockLocalIps;
    }
    return getLocalDeviceAddresses();
  }

  /// Resolves the managing device's MAC address(es) for [routerId] (or the
  /// active router) by matching local device IPs against router-observed
  /// IP->MAC bindings, plus any test mock MACs.
  static Future<Set<String>> getResolvedSelfMacs([String? routerId]) async {
    final resolved = <String>{};
    if (_hasMockAddresses) {
      resolved.addAll(_mockLocalMacs);
    }
    resolved.addAll(_explicitMockSelfMacs);

    final targetKey = _canonicalRouterKey(routerId) ?? _activeRouterId;
    final Map<String, String>? bindings;
    if (targetKey != null) {
      bindings = _routerIpMacBindings[targetKey];
    } else if (_routerIpMacBindings.length == 1) {
      bindings = _routerIpMacBindings.values.first;
    } else {
      bindings = null;
    }
    if (bindings == null || bindings.isEmpty) {
      return resolved;
    }

    final localIps = await _getLocalIpsOnly();
    for (final rawLocal in localIps) {
      final normLocal = _normalizeIp(rawLocal);
      final direct = bindings[normLocal];
      if (direct != null) {
        resolved.add(direct);
        continue;
      }
      final localBytes = Ipv6AddressUtil.tryParse(normLocal);
      if (localBytes != null) {
        bindings.forEach((boundIp, boundMac) {
          final boundBytes = Ipv6AddressUtil.tryParse(boundIp);
          if (boundBytes != null && listEquals(localBytes, boundBytes)) {
            resolved.add(boundMac);
          }
        });
      }
    }
    return resolved;
  }

  /// Normalizes MAC address string for comparison (e.g., 'AA:BB:CC:DD:EE:FF')
  static String normalizeMac(String mac) {
    return ClientNamingHelper.normalizeMac(mac);
  }

  static bool _ipOrCidrMatchesAny(String candidateSpec, Set<String> targetIps) {
    final cleanSpec = _normalizeIp(candidateSpec);
    if (cleanSpec.isEmpty) return false;
    if (targetIps.contains(cleanSpec)) return true;

    if (cleanSpec.contains('/')) {
      for (final addr in targetIps) {
        if (Ipv4CidrUtil.containsCidr(cleanSpec, addr)) return true;
      }
      final parsedCidr = cleanSpec.split('/');
      if (parsedCidr.length == 2) {
        final prefix = int.tryParse(parsedCidr[1]);
        final netBytes = Ipv6AddressUtil.tryParse(parsedCidr[0]);
        if (prefix != null && netBytes != null) {
          for (final addr in targetIps) {
            final candBytes = Ipv6AddressUtil.tryParse(_normalizeIp(addr));
            if (candBytes != null &&
                Ipv6AddressUtil.containsIp(netBytes, candBytes, prefix)) {
              return true;
            }
          }
        }
      }
      return false;
    }

    final targetBytes = Ipv6AddressUtil.tryParse(cleanSpec);
    if (targetBytes != null) {
      for (final addr in targetIps) {
        final candBytes = Ipv6AddressUtil.tryParse(_normalizeIp(addr));
        if (candBytes != null && listEquals(candBytes, targetBytes)) {
          return true;
        }
      }
    }
    return false;
  }

  /// Checks if target MAC or target IP belongs to the current device running this app.
  static Future<bool> isSelfDevice(
    String? targetMac, [
    String? targetIp,
    String? routerId,
  ]) async {
    final localIps = await _getLocalIpsOnly();

    if (targetIp != null && targetIp.isNotEmpty && targetIp != 'N/A') {
      if (_ipOrCidrMatchesAny(targetIp, localIps)) return true;
    }

    final normTargetMac = _normalizeValidMac(targetMac);
    if (normTargetMac != null) {
      final selfMacs = await getResolvedSelfMacs(routerId);
      if (selfMacs.contains(normTargetMac)) return true;
    }

    return false;
  }

  static Set<String> _inferRouterIps(
    String? routerId,
    RouterSelfGuardTopology? topology,
    String? targetRouterIp,
  ) {
    final ips = <String>{};
    if (topology != null) {
      ips.addAll(topology.routerIps);
    }
    if (targetRouterIp != null && targetRouterIp.trim().isNotEmpty) {
      ips.add(HttpClientManager.normalizeHost(targetRouterIp));
    }
    if (routerId != null && routerId.trim().isNotEmpty) {
      var raw = routerId.trim().toLowerCase();
      if (raw.startsWith('http://')) {
        raw = raw.substring(7);
      } else if (raw.startsWith('https://')) {
        raw = raw.substring(8);
      }
      final slashIdx = raw.indexOf('/');
      if (slashIdx >= 0) raw = raw.substring(0, slashIdx);
      final dashMatch = RegExp(
        r'^(\[[^\]]+\](?::\d+)?|\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?)(?:-.+)?$',
      ).firstMatch(raw);
      final hostPart = dashMatch != null ? dashMatch.group(1)! : raw;
      final normalized = HttpClientManager.normalizeHost(hostPart);
      if (normalized.isNotEmpty) {
        try {
          Uri.parseIPv4Address(normalized);
          ips.add(normalized);
        } catch (_) {
          try {
            Uri.parseIPv6Address(normalized);
            ips.add(normalized);
          } catch (_) {}
        }
      }
    }
    return ips;
  }

  /// Evaluates whether a proposed firewall custom rule presents an indirect or direct
  /// lockout risk to the managing device's management path.
  static Future<bool> isManagementLockoutRisk({
    required String target,
    required String srcZone,
    String? destZone,
    List<String> srcMac = const [],
    String? srcIp,
    String? destIp,
    String? destPort,
    String? proto,
    String? family,
    bool enabled = true,
    Set<int>? managementPorts,
    String? routerId,
    String? targetRouterIp,
  }) async {
    if (!enabled) return false;

    final cleanTarget = target.trim().toUpperCase();
    if (cleanTarget != 'DROP' && cleanTarget != 'REJECT') {
      return false;
    }

    final effectiveRouterId = routerId ?? _activeRouterId;
    final key = _canonicalRouterKey(effectiveRouterId);
    final topology = key != null ? _routerTopologyCache[key] : null;

    // 1. Direct MAC check
    for (final mac in srcMac) {
      if (await isSelfDevice(mac, null, effectiveRouterId)) return true;
    }

    // 2. Direct IP or CIDR check
    if (!_isWildcard(srcIp)) {
      if (await isSelfDevice(null, srcIp, effectiveRouterId)) return true;
    }

    // 3. Indirect broad rule check: rule matches all sources in srcZone
    final isUnrestrictedSource = srcMac.isEmpty && _isWildcard(srcIp);
    if (!isUnrestrictedSource) {
      return false;
    }

    // Check address family mismatch if session protocol family is known
    final cleanFamily = family?.trim().toLowerCase() ?? 'any';
    if (topology?.activeSessionIsIpv6 != null) {
      if (cleanFamily == 'ipv4' && topology!.activeSessionIsIpv6 == true) {
        return false;
      }
      if (cleanFamily == 'ipv6' && topology!.activeSessionIsIpv6 == false) {
        return false;
      }
    }

    // Check source zone coverage (known mgmt/LAN/VPN/custom zones or '*')
    final cleanSrcZone = srcZone.trim().toLowerCase();
    final isWildcardSrcZone = cleanSrcZone == '*' || cleanSrcZone == 'any';
    final bool srcCoversManagement;
    if (isWildcardSrcZone) {
      srcCoversManagement = true;
    } else if (topology != null && topology.managementSrcZones.isNotEmpty) {
      srcCoversManagement = topology.managementSrcZones.contains(cleanSrcZone);
    } else {
      const defaultMgmtSrcZones = <String>{
        'lan',
        'mgmt',
        'management',
        'admin',
        'trusted',
        'vpn',
        'wireguard',
        'wg',
        'tailscale',
        'zerotier',
        'openvpn',
      };
      if (defaultMgmtSrcZones.contains(cleanSrcZone)) {
        srcCoversManagement = true;
      } else if (cleanSrcZone == 'wan') {
        final inferredIps = _inferRouterIps(
          effectiveRouterId,
          topology,
          targetRouterIp,
        );
        srcCoversManagement = inferredIps.any(
          (ip) => !HttpClientManager.isLocalOrPrivateHost(ip),
        );
      } else {
        srcCoversManagement = false;
      }
    }
    if (!srcCoversManagement) return false;

    // Check OpenWrt destination zone + destIp semantics:
    // - destZone == '' (omitted 'dest' in UCI) => router INPUT chain
    // - destZone == '*' => wildcard zone (guarded when destIp wildcard/router)
    // - destZone == srcZone (e.g. lan -> lan) => intra-zone FORWARD only, safe
    //   unless destIp explicitly targets a router management IP
    // - inter-zone forward to management dest zone => guarded if destIp
    //   wildcard or matches router IP
    final cleanDestZone = destZone?.trim().toLowerCase() ?? '';
    final routerIps = _inferRouterIps(
      effectiveRouterId,
      topology,
      targetRouterIp,
    );
    final hasExplicitDestIp = !_isWildcard(destIp);
    final destIpMatchesRouter =
        hasExplicitDestIp &&
        (routerIps.isNotEmpty
            ? _ipOrCidrMatchesAny(destIp!, routerIps)
            : HttpClientManager.isLocalOrPrivateHost(
                destIp!.split('/').first.trim(),
              ));

    final bool destTargetsRouter;
    if (cleanDestZone.isEmpty || cleanDestZone == '*') {
      destTargetsRouter = !hasExplicitDestIp || destIpMatchesRouter;
    } else if (cleanDestZone == cleanSrcZone) {
      destTargetsRouter = destIpMatchesRouter;
    } else if (topology != null &&
        topology.managementDestZones.contains(cleanDestZone)) {
      destTargetsRouter = !hasExplicitDestIp || destIpMatchesRouter;
    } else {
      destTargetsRouter = destIpMatchesRouter;
    }
    if (!destTargetsRouter) return false;

    if (!FirewallValidator.protocolsOverlap(proto, 'tcp')) {
      return false;
    }

    final effectiveMgmtPorts =
        managementPorts ?? getDiscoveredManagementPorts(effectiveRouterId);
    final isDestPortManagement =
        _isWildcard(destPort) ||
        effectiveMgmtPorts.any(
          (p) => FirewallValidator.portsOverlap(destPort, p.toString()),
        );
    return isDestPortManagement;
  }

  /// Prompts a guardrail confirmation dialog if the target MAC or IP belongs to this device.
  /// Returns `true` if it's safe to proceed (either not self-device, or user explicitly confirmed).
  static Future<bool> checkSelfActionGuardrail(
    BuildContext context, {
    required String actionName,
    String? targetMac,
    String? targetIp,
    String? targetHostname,
    String? routerId,
  }) async {
    final isSelf = await isSelfDevice(targetMac, targetIp, routerId);
    if (!isSelf || !context.mounted) return true;

    final displayName =
        targetHostname ?? targetIp ?? targetMac ?? 'Current Device';

    final confirmed = await LuciGuardrail.showConfirmation(
      context,
      title: 'Managing Device Warning',
      subtitle:
          'Target ($displayName) is the phone/device currently running this app.\n\nPerforming "$actionName" on your own managing device will sever your router connection and disconnect this app session.',
      confirmLabel: 'Proceed Anyway',
      cancelLabel: 'Cancel (Recommended)',
      icon: Icons.phonelink_setup_rounded,
      iconColor: Colors.amber.shade900,
      isDestructive: true,
      barrierDismissible: false,
    );

    if (context.mounted) {
      if (confirmed != true) {
        LuciToastManager.showGuardrail(
          context,
          'Action Aborted by Guardrail',
          subtitle:
              'Modification on active managing device cancelled for safety.',
        );
      } else {
        LuciToastManager.showWarning(
          context,
          'Self-Device Guardrail Bypassed',
          subtitle: 'Proceeding with "$actionName" on managing device.',
        );
      }
    }

    return confirmed == true;
  }
}
