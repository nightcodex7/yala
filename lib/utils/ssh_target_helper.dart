// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';
import 'package:yet_another_luci_app/utils/url_parser.dart';

/// Parsed Dropbear SSH configuration extracted from OpenWrt UCI `dropbear`.
class DropbearSshConfig {
  final int port;
  final String portSource;
  final bool configFound;
  final bool isExplicitlyDisabled;
  final bool isConfirmedAbsent;
  final bool isPermissionDenied;
  final bool isAvailable;
  final bool isMalformed;
  final String? selectedInterface;
  final bool? passwordAuthAllowed;
  final bool? rootPasswordAuthAllowed;

  const DropbearSshConfig({
    this.port = 22,
    this.portSource = 'Standard default port (22)',
    this.configFound = false,
    this.isExplicitlyDisabled = false,
    this.isConfirmedAbsent = false,
    this.isPermissionDenied = false,
    this.isAvailable = true,
    this.isMalformed = false,
    this.selectedInterface,
    this.passwordAuthAllowed,
    this.rootPasswordAuthAllowed,
  });

  /// Returns `false` if UCI `dropbear` explicitly disables SSH or password login for [username].
  bool allowsPasswordLoginFor(String username) {
    if (isExplicitlyDisabled) return false;
    if (passwordAuthAllowed == false) return false;
    if (username.trim() == 'root' && rootPasswordAuthAllowed == false) {
      return false;
    }
    return true;
  }
}

/// Shared utilities for resolving normalized SSH target hosts and Dropbear UCI config.
class SshTargetHelper {
  static bool? _parseUciBool(dynamic raw) {
    if (raw == null) return null;
    if (raw is bool) return raw;
    if (raw is int) return raw != 0;
    final val = raw.toString().trim().toLowerCase();
    if (val == '1' || val == 'on' || val == 'true' || val == 'yes') {
      return true;
    }
    if (val == '0' || val == 'off' || val == 'false' || val == 'no') {
      return false;
    }
    return null;
  }

  /// Normalizes a router address (e.g. `192.168.1.1:8080`, `https://router.lan:8443/path`,
  /// `[fd00::1]:8443`) to a bare host/IP suitable for [Socket.connect] / [SSHSocket.connect].
  static String extractHost(String rawAddress) {
    final trimmed = rawAddress.trim();
    if (trimmed.isEmpty) return '';

    final strippedScheme = trimmed
        .replaceFirst(RegExp(r'^https?://', caseSensitive: false), '')
        .split('/')[0]
        .trim();
    if (strippedScheme.isEmpty) return '';

    final parsedIp = InternetAddress.tryParse(strippedScheme);
    if (parsedIp != null) {
      return strippedScheme;
    }

    final parsed = UrlParser.parse(trimmed);
    var candidate = parsed.isValid ? parsed.host.trim() : strippedScheme;
    if (candidate.startsWith('[') && candidate.endsWith(']')) {
      candidate = candidate.substring(1, candidate.length - 1).trim();
    }
    return candidate;
  }

  static String? _extractRawPortString(dynamic rawPort) {
    if (rawPort == null) return null;
    if (rawPort is List) {
      if (rawPort.isEmpty) return null;
      return rawPort.first?.toString().trim();
    }
    final text = rawPort.toString().trim();
    return text.isEmpty ? null : text;
  }

  /// Extracts SSH port and password-auth state from a `uci.get` (`config: 'dropbear'`) RPC response.
  ///
  /// Selects one enabled Dropbear listener deterministically (preferring `lan`,
  /// then unscoped, then other interfaces) and reads port, interface, and
  /// password policy strictly from that same listener.
  static DropbearSshConfig inspectDropbearConfig(dynamic uciDropbearRes) {
    final Map? rawData;
    if (uciDropbearRes is List) {
      if (uciDropbearRes.isEmpty || uciDropbearRes[0] is! int) {
        return const DropbearSshConfig(configFound: false, isAvailable: false);
      }
      final ubusCode = uciDropbearRes[0] as int;
      if (ubusCode == 4) {
        // UBUS_STATUS_NOT_FOUND: confirmed absent dropbear configuration.
        return const DropbearSshConfig(
          configFound: true,
          isConfirmedAbsent: true,
          isAvailable: true,
        );
      }
      if (ubusCode == 6) {
        // UBUS_STATUS_PERMISSION_DENIED: detection unavailable due to ACLs.
        return const DropbearSshConfig(
          configFound: false,
          isPermissionDenied: true,
          isAvailable: false,
        );
      }
      if (ubusCode != 0 ||
          uciDropbearRes.length <= 1 ||
          uciDropbearRes[1] is! Map) {
        return const DropbearSshConfig(configFound: false, isAvailable: false);
      }
      rawData = uciDropbearRes[1] as Map;
    } else if (uciDropbearRes is Map) {
      if (uciDropbearRes.containsKey('error') &&
          !uciDropbearRes.containsKey('values')) {
        return const DropbearSshConfig(configFound: false, isAvailable: false);
      }
      rawData = uciDropbearRes;
    } else {
      return const DropbearSshConfig(configFound: false, isAvailable: false);
    }

    final Map values;
    if (rawData.containsKey('values')) {
      final rawValues = rawData['values'];
      if (rawValues is! Map) {
        return const DropbearSshConfig(
          configFound: false,
          isAvailable: false,
          isMalformed: true,
        );
      }
      values = rawValues;
    } else {
      values = rawData;
    }

    if (values.isEmpty) {
      return const DropbearSshConfig(
        configFound: true,
        isConfirmedAbsent: true,
        isAvailable: true,
      );
    }

    final rawSections = <({String key, Map sec})>[];
    for (final entry in values.entries) {
      if (entry.value is Map) {
        rawSections.add((key: entry.key.toString(), sec: entry.value as Map));
      }
    }
    if (rawSections.isEmpty) {
      return const DropbearSshConfig(
        configFound: false,
        isAvailable: false,
        isMalformed: true,
      );
    }

    rawSections.sort((a, b) => a.key.compareTo(b.key));
    final hasTypedDropbear = rawSections.any(
      (entry) => entry.sec['.type']?.toString().trim() == 'dropbear',
    );
    final sections = hasTypedDropbear
        ? rawSections
              .where(
                (entry) => entry.sec['.type']?.toString().trim() == 'dropbear',
              )
              .toList()
        : rawSections;

    final enabledSections = <({String key, Map sec})>[];
    for (final entry in sections) {
      final enabled = _parseUciBool(
        entry.sec['enable'] ?? entry.sec['enabled'],
      );
      if (enabled != false) {
        enabledSections.add(entry);
      }
    }

    if (enabledSections.isEmpty) {
      return const DropbearSshConfig(
        configFound: true,
        isExplicitlyDisabled: true,
        isAvailable: true,
      );
    }

    int interfacePriority(String? iface) {
      if (iface == 'lan') return 0;
      if (iface == null || iface.isEmpty) return 1;
      return 2;
    }

    // Select one enabled listener deterministically, then read all fields from it.
    final sortedEnabled = List<({String key, Map sec})>.from(enabledSections)
      ..sort((a, b) {
        final ifaceA = (a.sec['Interface'] ?? a.sec['interface'])
            ?.toString()
            .trim()
            .toLowerCase();
        final ifaceB = (b.sec['Interface'] ?? b.sec['interface'])
            ?.toString()
            .trim()
            .toLowerCase();
        final prioCmp = interfacePriority(
          ifaceA,
        ).compareTo(interfacePriority(ifaceB));
        if (prioCmp != 0) return prioCmp;

        final hasPortA =
            _extractRawPortString(a.sec['Port'] ?? a.sec['port']) != null;
        final hasPortB =
            _extractRawPortString(b.sec['Port'] ?? b.sec['port']) != null;
        if (hasPortA != hasPortB) return hasPortA ? -1 : 1;

        return a.key.compareTo(b.key);
      });

    final selected = sortedEnabled.first.sec;
    final selectedIface = (selected['Interface'] ?? selected['interface'])
        ?.toString()
        .trim()
        .toLowerCase();
    final rawPortStr = _extractRawPortString(
      selected['Port'] ?? selected['port'],
    );

    int resolvedPort = 22;
    var hasExplicitPort = false;
    if (rawPortStr != null) {
      final parsedPort = int.tryParse(rawPortStr);
      if (parsedPort == null || parsedPort < 1 || parsedPort > 65535) {
        return DropbearSshConfig(
          port: 22,
          portSource: 'Standard default port (22)',
          configFound: false,
          isExplicitlyDisabled: false,
          isAvailable: false,
          isMalformed: true,
          selectedInterface: selectedIface?.isNotEmpty == true
              ? selectedIface
              : null,
        );
      }
      resolvedPort = parsedPort;
      hasExplicitPort = true;
    }

    final passAuth = _parseUciBool(
      selected['PasswordAuth'] ?? selected['passwordauth'],
    );
    final rootPassAuth = _parseUciBool(
      selected['RootPasswordAuth'] ?? selected['rootpasswordauth'],
    );

    return DropbearSshConfig(
      port: resolvedPort,
      portSource: hasExplicitPort
          ? 'UCI dropbear configuration'
          : 'Standard default port (22)',
      configFound: true,
      isExplicitlyDisabled: false,
      isAvailable: true,
      selectedInterface: selectedIface?.isNotEmpty == true
          ? selectedIface
          : null,
      passwordAuthAllowed: passAuth,
      rootPasswordAuthAllowed: rootPassAuth,
    );
  }
}
