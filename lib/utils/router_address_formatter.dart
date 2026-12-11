// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'url_parser.dart';

class SchemeExtractionResult {
  final bool? explicitUseHttps;
  final String formattedAddress;
  final bool didStripPrefix;

  const SchemeExtractionResult({
    required this.explicitUseHttps,
    required this.formattedAddress,
    required this.didStripPrefix,
  });
}

class ResolvedRouterEndpoint {
  final String host;
  final int port;
  final bool useHttps;
  final String hostWithPort;
  final String displayUrl;
  final bool isValid;
  final String? error;

  const ResolvedRouterEndpoint({
    required this.host,
    required this.port,
    required this.useHttps,
    required this.hostWithPort,
    required this.displayUrl,
    required this.isValid,
    this.error,
  });
}

/// Parses and formats router IP/host inputs for attached HTTP/HTTPS toggles,
/// stripping typed/pasted `http://` and `https://` prefixes and embedded
/// `user:pass@` URL credentials while preserving explicit ports (e.g.,
/// `192.168.1.1:22`, `[fd00::1]:8443`).
class RouterAddressFormatter {
  const RouterAddressFormatter._();

  static final RegExp _schemeRegex = RegExp(
    r'^(https?)://',
    caseSensitive: false,
  );
  static final RegExp _authorityEndRegex = RegExp(r'[/?#]');

  static String _extractHostPortFromAuthority(String rawAuthority) {
    final authority = rawAuthority.trim();
    final delimIndex = authority.indexOf(_authorityEndRegex);
    final beforePath = delimIndex != -1
        ? authority.substring(0, delimIndex).trim()
        : authority;
    final atIndex = beforePath.lastIndexOf('@');
    if (atIndex == -1) return beforePath;
    return beforePath.substring(atIndex + 1).trim();
  }

  /// Detects a leading `http://` or `https://` prefix during typing or paste.
  ///
  /// Only strips once a non-whitespace host character follows `://` (and any
  /// embedded `userinfo@`) so manual character-by-character typing of `https://`
  /// is not erased mid-entry. Embedded credentials (`user:pass@`) are stripped
  /// so they are never kept, stored, or logged.
  static SchemeExtractionResult extractSchemeOnInput(String raw) {
    final trimmedLeft = raw.trimLeft();
    final match = _schemeRegex.firstMatch(trimmedLeft);
    if (match == null) {
      return SchemeExtractionResult(
        explicitUseHttps: null,
        formattedAddress: raw,
        didStripPrefix: false,
      );
    }

    final scheme = match.group(1)!.toLowerCase();
    final rest = trimmedLeft.substring(match.end).trim();
    if (rest.isEmpty) {
      return SchemeExtractionResult(
        explicitUseHttps: null,
        formattedAddress: raw,
        didStripPrefix: false,
      );
    }

    final hostPort = _extractHostPortFromAuthority(rest);
    if (hostPort.isEmpty) {
      return SchemeExtractionResult(
        explicitUseHttps: null,
        formattedAddress: raw,
        didStripPrefix: false,
      );
    }

    return SchemeExtractionResult(
      explicitUseHttps: scheme == 'https',
      formattedAddress: hostPort,
      didStripPrefix: true,
    );
  }

  /// Extracts initial `(explicitUseHttps, cleanAddress)` from saved/initial
  /// input, stripping scheme, path/query/fragment, and embedded credentials
  /// while preserving explicit ports.
  static ({bool? explicitUseHttps, String cleanAddress}) parseInitialAddress(
    String raw,
  ) {
    final trimmed = raw.trim();
    final match = _schemeRegex.firstMatch(trimmed);
    if (match == null) {
      if (trimmed.contains('://')) {
        return (explicitUseHttps: null, cleanAddress: trimmed);
      }
      final cleaned = _extractHostPortFromAuthority(trimmed);
      return (explicitUseHttps: null, cleanAddress: cleaned);
    }
    final scheme = match.group(1)!.toLowerCase();
    final rest = trimmed.substring(match.end);
    final hostPort = _extractHostPortFromAuthority(rest);
    return (explicitUseHttps: scheme == 'https', cleanAddress: hostPort);
  }

  /// Strips any `http://` or `https://` scheme, path/query, and credentials
  /// while preserving `:port`.
  static String stripSchemeKeepPort(String raw) =>
      parseInitialAddress(raw).cleanAddress;

  static int? _extractExplicitPort(String addressWithoutScheme) {
    final clean = addressWithoutScheme.trim();
    if (clean.startsWith('[')) {
      final closeBracket = clean.indexOf(']');
      if (closeBracket != -1 && closeBracket + 1 < clean.length) {
        final tail = clean.substring(closeBracket + 1);
        if (tail.startsWith(':')) {
          return int.tryParse(tail.substring(1));
        }
      }
      return null;
    }

    final firstColon = clean.indexOf(':');
    final lastColon = clean.lastIndexOf(':');
    if (firstColon != -1 && firstColon == lastColon) {
      return int.tryParse(clean.substring(lastColon + 1));
    }
    return null;
  }

  /// Resolves final endpoint parameters using explicit [useHttps] toggle state
  /// rather than port-number heuristics, preserving non-default ports cleanly
  /// and stripping any embedded credentials.
  static ResolvedRouterEndpoint resolveEndpoint(
    String rawInput, {
    required bool useHttps,
  }) {
    final clean = stripSchemeKeepPort(rawInput);
    if (clean.isEmpty) {
      return ResolvedRouterEndpoint(
        host: '',
        port: useHttps ? UrlParser.defaultHttpsPort : UrlParser.defaultHttpPort,
        useHttps: useHttps,
        hostWithPort: '',
        displayUrl: '',
        isValid: false,
        error: 'Invalid address format',
      );
    }

    final parsed = UrlParser.parse(clean);
    if (!parsed.isValid) {
      return ResolvedRouterEndpoint(
        host: '',
        port: useHttps ? UrlParser.defaultHttpsPort : UrlParser.defaultHttpPort,
        useHttps: useHttps,
        hostWithPort: '',
        displayUrl: '',
        isValid: false,
        error: parsed.error,
      );
    }

    final explicitPort = _extractExplicitPort(clean);
    final effectivePort =
        explicitPort ??
        (useHttps ? UrlParser.defaultHttpsPort : UrlParser.defaultHttpPort);

    final bool isDefaultPort =
        (useHttps && effectivePort == UrlParser.defaultHttpsPort) ||
        (!useHttps && effectivePort == UrlParser.defaultHttpPort);

    final hostWithPort = isDefaultPort
        ? parsed.host
        : '${parsed.host}:$effectivePort';
    final displayUrl = UrlParser.buildUrl(parsed.host, effectivePort, useHttps);

    return ResolvedRouterEndpoint(
      host: parsed.host,
      port: effectivePort,
      useHttps: useHttps,
      hostWithPort: hostWithPort,
      displayUrl: displayUrl,
      isValid: true,
    );
  }
}
