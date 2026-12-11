// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Immutable snapshot of active OS LAN interface metadata returned natively
/// by Android (`ConnectivityManager` + `LinkProperties`) and iOS (`getifaddrs`).
class LanInfoSnapshot {
  final String? localIp;
  final String? gatewayIp;
  final int? prefixLength;
  final String? interfaceName;
  final String? transport;
  final bool isVpnActive;
  final bool isCellularActive;

  const LanInfoSnapshot({
    this.localIp,
    this.gatewayIp,
    this.prefixLength,
    this.interfaceName,
    this.transport,
    this.isVpnActive = false,
    this.isCellularActive = false,
  });

  factory LanInfoSnapshot.fromPlatformMap(Map<Object?, Object?> raw) {
    final prefixRaw = raw['prefixLength'];
    final int? prefix = prefixRaw is int
        ? prefixRaw
        : int.tryParse(prefixRaw?.toString() ?? '');
    return LanInfoSnapshot(
      localIp: raw['localIp']?.toString(),
      gatewayIp: raw['gatewayIp']?.toString(),
      prefixLength: prefix,
      interfaceName: raw['interfaceName']?.toString(),
      transport: raw['transport']?.toString(),
      isVpnActive: raw['isVpnActive'] == true,
      isCellularActive: raw['isCellularActive'] == true,
    );
  }
}

/// Platform channel wrapper querying OS network configuration safely.
///
/// Degrades to `null` on unsupported platforms, missing plugins, or errors so
/// pure-Dart fallback logic continues without blocking startup.
class NetworkConfigService {
  NetworkConfigService._();

  static const MethodChannel _channel = MethodChannel(
    'com.nightcode.luci/network_info',
  );

  @visibleForTesting
  static Future<LanInfoSnapshot?> Function()?
  getActiveLanInfoOverrideForTesting;

  static Future<LanInfoSnapshot?> getActiveLanInfo() async {
    final override = getActiveLanInfoOverrideForTesting;
    if (override != null) {
      try {
        return await override();
      } catch (_) {
        return null;
      }
    }

    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) {
      return null;
    }

    try {
      final raw = await _channel.invokeMethod<dynamic>('getActiveLanInfo');
      if (raw is Map<Object?, Object?>) {
        return LanInfoSnapshot.fromPlatformMap(raw);
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}
