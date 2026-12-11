// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Represents a matched device fingerprint rule (OUI or Hostname based).
class FingerprintMatch {
  final String vendor;
  final String deviceType;
  final String iconHint;

  const FingerprintMatch({
    required this.vendor,
    required this.deviceType,
    required this.iconHint,
  });

  factory FingerprintMatch.fromJson(Map<String, dynamic> json) {
    return FingerprintMatch(
      vendor: json['vendor']?.toString() ?? '',
      deviceType: json['device_type']?.toString() ?? '',
      iconHint: json['icon_hint']?.toString() ?? '',
    );
  }
}

class OuiRule {
  final String prefix;
  final FingerprintMatch match;

  OuiRule({required this.prefix, required this.match});
}

class HostnameRule {
  final RegExp pattern;
  final FingerprintMatch match;

  HostnameRule({required String rawPattern, required this.match})
    : pattern = RegExp(rawPattern, caseSensitive: false);
}

/// Service that loads local client fingerprints (base or advanced private layer).
class ClientFingerprintService {
  ClientFingerprintService._();
  static final ClientFingerprintService instance = ClientFingerprintService._();

  bool _isInitialized = false;
  Future<void>? _initFuture;
  String _activeEdition = 'uninitialized';
  final Map<String, FingerprintMatch> _ouiMap = {};
  final List<OuiRule> _ouiRules = [];
  final List<HostnameRule> _hostnameRules = [];

  bool get isInitialized => _isInitialized;
  String get activeEdition => _activeEdition;

  /// Loads fingerprint definitions, preferring advanced private asset if present.
  Future<void> initialize() {
    if (_isInitialized) return Future<void>.value();
    _initFuture ??= _initializeInternal().whenComplete(() {
      _initFuture = null;
    });
    return _initFuture!;
  }

  Future<void> _initializeInternal() async {
    String? jsonContent;

    // 1. Try loading private advanced asset
    try {
      jsonContent = await rootBundle.loadString(
        'assets/fingerprints/advanced.json',
      );
    } catch (_) {
      // Advanced asset not bundled (e.g. FOSS Community Build)
      jsonContent = null;
    }

    // 2. Fall back to standard default base asset
    if (jsonContent == null || jsonContent.isEmpty) {
      try {
        jsonContent = await rootBundle.loadString(
          'assets/fingerprints/default.json',
        );
      } catch (e) {
        if (kDebugMode) {
          print(
            'ClientFingerprintService: Failed to load default fingerprints: $e',
          );
        }
      }
    }

    if (jsonContent != null && jsonContent.isNotEmpty) {
      await _parseFingerprintsAsync(jsonContent);
    }

    _isInitialized = true;
  }

  Future<void> _parseFingerprintsAsync(String rawJson) async {
    try {
      final parsed = await compute(_parseFingerprintsIsolate, rawJson);
      _activeEdition = parsed.edition;
      _ouiMap.clear();
      _ouiRules.clear();
      _hostnameRules.clear();

      for (final entry in parsed.ouiEntries) {
        final match = FingerprintMatch(
          vendor: entry.$2,
          deviceType: entry.$3,
          iconHint: entry.$4,
        );
        _ouiMap[entry.$1] = match;
        _ouiRules.add(OuiRule(prefix: entry.$1, match: match));
      }

      for (final entry in parsed.hostEntries) {
        try {
          _hostnameRules.add(
            HostnameRule(
              rawPattern: entry.$1,
              match: FingerprintMatch(
                vendor: entry.$2,
                deviceType: entry.$3,
                iconHint: entry.$4,
              ),
            ),
          );
        } catch (_) {}
      }
    } catch (e) {
      if (kDebugMode) {
        print('ClientFingerprintService: Error parsing fingerprints: $e');
      }
    }
  }

  /// Lookup device match by MAC address (first 6 hex characters) in O(1).
  FingerprintMatch? lookupByMac(String mac) {
    final cleanMac = mac.replaceAll(':', '').replaceAll('-', '').toUpperCase();
    if (cleanMac.length < 6) return null;
    return _ouiMap[cleanMac.substring(0, 6)];
  }

  /// Lookup device match by hostname regex rules.
  FingerprintMatch? lookupByHostname(String? hostname) {
    if (hostname == null || hostname.trim().isEmpty) return null;
    final cleanHost = hostname.trim();

    for (final rule in _hostnameRules) {
      if (rule.pattern.hasMatch(cleanHost)) {
        return rule.match;
      }
    }
    return null;
  }
}

typedef _RawFingerprintParseResult = ({
  String edition,
  List<(String, String, String, String)> ouiEntries,
  List<(String, String, String, String)> hostEntries,
});

_RawFingerprintParseResult _parseFingerprintsIsolate(String rawJson) {
  final Map<String, dynamic> decoded = jsonDecode(rawJson);
  final edition = decoded['edition']?.toString() ?? 'unknown';

  final ouiEntries = <(String, String, String, String)>[];
  final ouiList = decoded['oui_rules'] as List<dynamic>? ?? [];
  for (final item in ouiList) {
    if (item is Map<String, dynamic>) {
      final prefix = (item['prefix']?.toString() ?? '')
          .replaceAll(':', '')
          .replaceAll('-', '')
          .toUpperCase();
      if (prefix.isNotEmpty) {
        ouiEntries.add((
          prefix,
          item['vendor']?.toString() ?? '',
          item['device_type']?.toString() ?? '',
          item['icon_hint']?.toString() ?? '',
        ));
      }
    }
  }

  final hostEntries = <(String, String, String, String)>[];
  final hostList = decoded['hostname_rules'] as List<dynamic>? ?? [];
  for (final item in hostList) {
    if (item is Map<String, dynamic>) {
      final rawPat = item['pattern']?.toString() ?? '';
      if (rawPat.isNotEmpty) {
        hostEntries.add((
          rawPat,
          item['vendor']?.toString() ?? '',
          item['device_type']?.toString() ?? '',
          item['icon_hint']?.toString() ?? '',
        ));
      }
    }
  }

  return (edition: edition, ouiEntries: ouiEntries, hostEntries: hostEntries);
}
