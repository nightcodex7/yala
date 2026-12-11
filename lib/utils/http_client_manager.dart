// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'logger.dart';
import 'sha256.dart';

class _UntrustedCertRecord {
  final X509Certificate certificate;
  final String fingerprint;
  final String host;
  final int port;

  const _UntrustedCertRecord({
    required this.certificate,
    required this.fingerprint,
    required this.host,
    required this.port,
  });
}

/// HTTP client manager that provides secure client instances with proper
/// certificate validation and connection pooling
class HttpClientManager {
  static final HttpClientManager _instance = HttpClientManager._internal();
  factory HttpClientManager() => _instance;
  Future<void>? _initFuture;
  bool _isInitialized = false;
  // Nullable when idle so an already-completed Future never pins an old test Zone.
  Future<void>? _saveQueue;

  /// Ensures accepted certificates are fully loaded from secure storage before network calls.
  Future<void> ensureInitialized() {
    if (_isInitialized) return Future<void>.value();
    _initFuture ??= _loadAcceptedCertificates().whenComplete(() {
      _initFuture = null;
    });
    return _initFuture!;
  }

  // Initialization is awaited explicitly at app startup (main.dart) and lazily
  // by every client/storage entry point so singleton creation never leaks an
  // unawaited platform-channel call across test zones.
  HttpClientManager._internal();

  final Map<String, Dio> _clients = {};

  /// Maps canonical 'host:port' (or '[ipv6]:port') key -> accepted SHA-256 fingerprint (hex).
  ///
  /// On every TLS connection the presented certificate's fingerprint is compared
  /// to the stored fingerprint. A mismatch requires a new explicit user decision.
  final Map<String, String> _acceptedCertFingerprints = {};

  /// Records untrusted certificates rejected during TLS handshakes so the UI
  /// login/switch flow can prompt the user with [CertificateWarningDialog].
  final Map<String, _UntrustedCertRecord> _pendingUntrustedCerts = {};

  static const String _acceptedCertsKey = 'accepted_certificates';

  /// Bounds simultaneous TCP/TLS sockets opened per router host so burst RPCs
  /// reuse keep-alive connections instead of exhausting nginx/uhttpd worker pools.
  static const int defaultMaxConnectionsPerHost = 4;

  /// Canonical client cache key: `hostWithPort-useHttps`
  String _cacheKey(String hostWithPort, bool useHttps) =>
      '$hostWithPort-$useHttps';

  /// Normalizes a hostname or IP literal (strips brackets, lowercases, strips IPv6 zone ID).
  static String normalizeHost(String host) {
    var clean = host.trim().toLowerCase();
    if (clean.startsWith('[') && clean.endsWith(']')) {
      clean = clean.substring(1, clean.length - 1).trim();
    }
    final pctIdx = clean.indexOf('%');
    if (pctIdx != -1) {
      clean = clean.substring(0, pctIdx).trim();
    }
    return clean;
  }

  /// Canonical storage key for accepted certificate fingerprints.
  static String certStorageKey(String host, int port) {
    final norm = normalizeHost(host);
    return norm.contains(':') ? '[$norm]:$port' : '$norm:$port';
  }

  /// Creates or returns a cached HTTP client for the given host.
  Dio getClient(String hostWithPort, bool useHttps) {
    final key = _cacheKey(hostWithPort, useHttps);
    if (_clients.containsKey(key)) {
      return _clients[key]!;
    }

    // Extract just the hostname without port for certificate validation
    final host = _extractHostname(hostWithPort);
    final client = _createSecureClient(host, hostWithPort, useHttps);
    _clients[key] = client;
    return client;
  }

  /// Creates a standalone pinned [HttpClient] honoring the same private-host
  /// and SHA-256 certificate pinning policy as [getClient].
  Future<HttpClient> createPinnedHttpClient(
    String hostWithPort, {
    Duration connectionTimeout = const Duration(seconds: 15),
  }) async {
    await ensureInitialized();
    final host = _extractHostname(hostWithPort);
    return _buildPinnedDartHttpClient(
      host,
      connectionTimeout: connectionTimeout,
    );
  }

  /// Returns `true` if a recent TLS handshake for [hostWithPort] failed due to
  /// an untrusted or changed certificate awaiting user review.
  bool hasPendingUntrustedCertificate(String hostWithPort) {
    final key = certStorageKey(
      _extractHostname(hostWithPort),
      _extractPort(hostWithPort),
    );
    return _pendingUntrustedCerts.containsKey(key);
  }

  /// Clears any pending untrusted certificate prompt record for [hostWithPort].
  void clearPendingUntrustedCertificate(String hostWithPort) {
    final key = certStorageKey(
      _extractHostname(hostWithPort),
      _extractPort(hostWithPort),
    );
    _pendingUntrustedCerts.remove(key);
  }

  String _extractHostname(String hostWithPort) {
    // Remove port if present (handles both IPv4 and IPv6)
    if (hostWithPort.startsWith('[')) {
      // IPv6 address
      final endBracket = hostWithPort.indexOf(']');
      if (endBracket != -1) {
        return hostWithPort.substring(0, endBracket + 1);
      }
    } else {
      // IPv4 or hostname
      final colonIndex = hostWithPort.lastIndexOf(':');
      if (colonIndex != -1) {
        // Check if what follows the colon is a port number
        final portPart = hostWithPort.substring(colonIndex + 1);
        if (int.tryParse(portPart) != null) {
          return hostWithPort.substring(0, colonIndex);
        }
      }
    }
    return hostWithPort;
  }

  /// Extract port from a hostWithPort string. Defaults to 443.
  int _extractPort(String hostWithPort) {
    if (hostWithPort.startsWith('[')) {
      // IPv6: [addr]:port
      final closeBracket = hostWithPort.indexOf(']');
      if (closeBracket != -1 && closeBracket + 1 < hostWithPort.length) {
        final rest = hostWithPort.substring(closeBracket + 1);
        if (rest.startsWith(':')) {
          return int.tryParse(rest.substring(1)) ?? 443;
        }
      }
    } else {
      final colonIndex = hostWithPort.lastIndexOf(':');
      if (colonIndex != -1) {
        final portPart = hostWithPort.substring(colonIndex + 1);
        final port = int.tryParse(portPart);
        if (port != null) return port;
      }
    }
    return 443;
  }

  /// Optional storage hooks for deterministic unit testing.
  @visibleForTesting
  Future<String?> Function()? secureReadOverrideForTesting;
  @visibleForTesting
  Future<void> Function(String value)? secureWriteOverrideForTesting;
  @visibleForTesting
  Future<void> Function()? secureDeleteOverrideForTesting;

  @visibleForTesting
  Map<String, String> get acceptedCertFingerprintsForTesting =>
      Map<String, String>.unmodifiable(_acceptedCertFingerprints);

  @visibleForTesting
  Future<void> resetForTesting({
    bool clearStorageHooks = false,
    bool reloadFromStorage = false,
  }) async {
    _acceptedCertFingerprints.clear();
    _pendingUntrustedCerts.clear();
    disposeAll(forceCloseAdapter: true);
    _isInitialized = false;
    _initFuture = null;
    _saveQueue = null;
    if (clearStorageHooks) {
      secureReadOverrideForTesting = null;
      secureWriteOverrideForTesting = null;
      secureDeleteOverrideForTesting = null;
    }
    if (reloadFromStorage) {
      await ensureInitialized();
    }
  }

  /// Compute the SHA-256 fingerprint of a certificate's DER bytes as a hex string.
  static String _certFingerprint(X509Certificate cert) {
    return Sha256.hex(cert.der);
  }

  /// Evaluates TLS certificate acceptance for [certHost]:[port] against private-host
  /// rules and stored SHA-256 fingerprints, persisting any mismatch eviction.
  bool evaluateCertificate({
    required String targetHost,
    required X509Certificate cert,
    required String certHost,
    required int port,
  }) {
    if (isLocalOrPrivateHost(certHost) || isLocalOrPrivateHost(targetHost)) {
      return true;
    }

    final canonicalKey = certStorageKey(certHost, port);
    final legacyKey = '$certHost:$port';
    final storedFingerprint =
        _acceptedCertFingerprints[canonicalKey] ??
        _acceptedCertFingerprints[legacyKey];
    final presentedFingerprint = _certFingerprint(cert);

    if (storedFingerprint != null) {
      if (presentedFingerprint == storedFingerprint) {
        if (!_acceptedCertFingerprints.containsKey(canonicalKey)) {
          _acceptedCertFingerprints[canonicalKey] = storedFingerprint;
          _acceptedCertFingerprints.remove(legacyKey);
          unawaited(_saveAcceptedCertificates());
        }
        _pendingUntrustedCerts.remove(canonicalKey);
        return true;
      }
      // Certificate changed — require a new user decision. Evict stale acceptance
      // in memory AND persist eviction so cold restarts never keep stale state.
      Logger.warning(
        'Certificate fingerprint mismatch for $canonicalKey. '
        'Stored: $storedFingerprint, Presented: $presentedFingerprint',
      );
      _acceptedCertFingerprints.remove(canonicalKey);
      _acceptedCertFingerprints.remove(legacyKey);
      unawaited(_saveAcceptedCertificates());
    }

    _pendingUntrustedCerts[canonicalKey] = _UntrustedCertRecord(
      certificate: cert,
      fingerprint: presentedFingerprint,
      host: normalizeHost(certHost),
      port: port,
    );
    return false;
  }

  HttpClient _buildPinnedDartHttpClient(
    String targetHost, {
    Duration connectionTimeout = const Duration(seconds: 15),
    int? maxConnectionsPerHost,
  }) {
    final httpClient = HttpClient();
    httpClient.connectionTimeout = connectionTimeout;
    if (maxConnectionsPerHost != null) {
      httpClient.maxConnectionsPerHost = maxConnectionsPerHost;
    }
    httpClient.badCertificateCallback = (cert, certHost, port) =>
        evaluateCertificate(
          targetHost: targetHost,
          cert: cert,
          certHost: certHost,
          port: port,
        );
    return httpClient;
  }

  Dio _createSecureClient(String host, String hostWithPort, bool useHttps) {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 30),
        sendTimeout: const Duration(seconds: 30),
        followRedirects: true,
        // Status is validated per request when needed (e.g., handle 302 on login)
      ),
    );

    // Ensure accepted fingerprints are loaded before the first HTTPS socket opens,
    // and automatically evict dead cached clients on socket/connection errors.
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          await ensureInitialized();
          handler.next(options);
        },
        onError: (e, handler) {
          Logger.error(
            'HTTP ${e.requestOptions.method} ${e.requestOptions.uri} failed',
            e,
            e.stackTrace,
          );

          if (e.type == DioExceptionType.connectionTimeout ||
              e.type == DioExceptionType.sendTimeout ||
              e.type == DioExceptionType.receiveTimeout ||
              e.type == DioExceptionType.connectionError ||
              e.error is SocketException) {
            Logger.info(
              'Network transition or socket failure detected for $host. Evicting stale client.',
            );
            disposeClient(hostWithPort, useHttps, forceCloseAdapter: false);
          }

          handler.next(e);
        },
      ),
    );

    final adapter = IOHttpClientAdapter();
    adapter.createHttpClient = () => _buildPinnedDartHttpClient(
      host,
      connectionTimeout: const Duration(seconds: 15),
      maxConnectionsPerHost: defaultMaxConnectionsPerHost,
    );
    dio.httpClientAdapter = adapter;

    return dio;
  }

  static bool _isPrivateOrLocalIpv4Octets(List<int> octets) {
    if (octets.length != 4) return false;
    final o0 = octets[0];
    final o1 = octets[1];

    // 127.0.0.0/8 (Loopback)
    if (o0 == 127) return true;
    // 10.0.0.0/8 (Private Class A)
    if (o0 == 10) return true;
    // 100.64.0.0/10 (RFC 6598 CGNAT / Tailscale)
    if (o0 == 100 && o1 >= 64 && o1 <= 127) return true;
    // 172.16.0.0/12 (Private Class B)
    if (o0 == 172 && o1 >= 16 && o1 <= 31) return true;
    // 192.168.0.0/16 (Private Class C)
    if (o0 == 192 && o1 == 168) return true;
    // 169.254.0.0/16 (Link-Local)
    if (o0 == 169 && o1 == 254) return true;
    return false;
  }

  /// Helper to check if a hostname/IP belongs to private/local/CGNAT router networks.
  static bool isLocalOrPrivateHost(String host) {
    if (host.isEmpty) return false;
    final lowerHost = normalizeHost(host);
    if (lowerHost.isEmpty) return false;

    // Check for localhost / local domains
    if (lowerHost == 'localhost' ||
        lowerHost == 'openwrt' ||
        lowerHost.endsWith('.local') ||
        lowerHost.endsWith('.lan') ||
        lowerHost.endsWith('.internal') ||
        lowerHost.endsWith('.home.arpa')) {
      return true;
    }

    // Try parsing as IPv4
    try {
      final parts = lowerHost.split('.');
      if (parts.length == 4) {
        final octets = parts.map(int.tryParse).toList();
        if (octets.every((o) => o != null && o >= 0 && o <= 255)) {
          return _isPrivateOrLocalIpv4Octets(octets.cast<int>());
        }
      }
    } catch (_) {}

    // Try parsing as IPv6 (::1 loopback, fe80::/10 link-local, fc00::/7 ULA, ::ffff:v4)
    if (lowerHost.contains(':')) {
      try {
        final bytes = Uri.parseIPv6Address(lowerHost);
        if (bytes.length == 16) {
          // ::1 loopback
          var isLoopback = bytes[15] == 1;
          for (var i = 0; i < 15; i++) {
            if (bytes[i] != 0) {
              isLoopback = false;
              break;
            }
          }
          if (isLoopback) return true;

          // fe80::/10 link-local
          if (bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80) {
            return true;
          }

          // fc00::/7 Unique Local Address (covers fc00::/8 and fd00::/8)
          if ((bytes[0] & 0xFE) == 0xFC) {
            return true;
          }

          // ::ffff:0:0/96 IPv4-mapped IPv6
          var isV4Mapped = bytes[10] == 0xFF && bytes[11] == 0xFF;
          for (var i = 0; i < 10; i++) {
            if (bytes[i] != 0) {
              isV4Mapped = false;
              break;
            }
          }
          if (isV4Mapped) {
            return _isPrivateOrLocalIpv4Octets(bytes.sublist(12, 16));
          }
        }
      } catch (_) {}
    }

    return false;
  }

  /// Load accepted certificate fingerprints from secure storage.
  ///
  /// Backward-compat: entries with a boolean `true` value (old format, pre-fingerprint)
  /// are silently dropped so the user is re-prompted on next connection.
  Future<void> _loadAcceptedCertificates() async {
    try {
      final String? certsJson;
      if (secureReadOverrideForTesting != null) {
        certsJson = await secureReadOverrideForTesting!();
      } else {
        const storage = FlutterSecureStorage();
        certsJson = await storage.read(key: _acceptedCertsKey);
      }
      if (certsJson != null && certsJson.isNotEmpty) {
        final certs = Map<String, dynamic>.from(jsonDecode(certsJson));
        _acceptedCertFingerprints.clear();
        certs.forEach((key, value) {
          // Only load string fingerprints (new format).
          // Old boolean 'true' entries are discarded — user will be re-prompted.
          if (value is String && value.isNotEmpty) {
            final parsedHost = _extractHostname(key);
            final parsedPort = _extractPort(key);
            final canonical = certStorageKey(parsedHost, parsedPort);
            _acceptedCertFingerprints[canonical] = value;
          }
        });
      }
    } catch (e) {
      Logger.warning('Error loading accepted certificate fingerprints: $e');
    } finally {
      _isInitialized = true;
    }
  }

  Future<void> _enqueueStorageOperation(
    String failureContext,
    Future<void> Function() operation,
  ) {
    final previous = _saveQueue;
    late final Future<void> current;
    final Future<void> chain = previous == null
        ? Future<void>.sync(operation)
        : previous.then((_) => operation());
    current = chain
        .catchError((Object e) {
          Logger.warning('Error $failureContext: $e');
        })
        .whenComplete(() {
          if (identical(_saveQueue, current)) {
            _saveQueue = null;
          }
        });
    _saveQueue = current;
    return current;
  }

  /// Save accepted certificate fingerprints to secure storage via a serialized
  /// write chain so concurrent mismatch evictions never overwrite one another.
  Future<void> _saveAcceptedCertificates() {
    final snapshot = jsonEncode(
      Map<String, String>.from(_acceptedCertFingerprints),
    );
    return _enqueueStorageOperation(
      'saving accepted certificate fingerprints',
      () async {
        if (secureWriteOverrideForTesting != null) {
          await secureWriteOverrideForTesting!(snapshot);
        } else {
          const storage = FlutterSecureStorage();
          await storage.write(key: _acceptedCertsKey, value: snapshot);
        }
      },
    );
  }

  /// Disposes of a specific cached HTTP client.
  ///
  /// Uses exact key matching — disposing `192.168.1.1` does NOT affect
  /// `192.168.1.10`, `192.168.1.100`, etc.
  void disposeClient(
    String hostWithPort,
    bool useHttps, {
    bool forceCloseAdapter = false,
  }) {
    final hostname = _extractHostname(hostWithPort);

    // Exact key match only. Keys are in the form '<hostWithPort>-<bool>' or
    // '<hostname>-<bool>' depending on how they were inserted.
    final exactKeys = [
      _cacheKey(hostWithPort, useHttps),
      _cacheKey(hostname, useHttps),
    ];

    final keysToRemove = _clients.keys
        .where((k) => exactKeys.contains(k))
        .toList();

    for (final key in keysToRemove) {
      final dio = _clients.remove(key);
      if (forceCloseAdapter) {
        final adapter = dio?.httpClientAdapter;
        if (adapter is IOHttpClientAdapter) {
          adapter.close(force: true);
        }
      }
    }
  }

  /// Disposes of all cached clients
  void disposeAll({bool forceCloseAdapter = false}) {
    for (final dio in _clients.values) {
      if (forceCloseAdapter) {
        final adapter = dio.httpClientAdapter;
        if (adapter is IOHttpClientAdapter) {
          adapter.close(force: true);
        }
      }
    }
    _clients.clear();
    // Don't clear accepted certificates on dispose
  }

  /// Clear accepted certificates (useful for logout or security reset)
  Future<void> clearAcceptedCertificates() async {
    // Clear in-memory certificates
    _acceptedCertFingerprints.clear();
    _pendingUntrustedCerts.clear();

    // Clear all cached HTTP clients
    disposeAll(forceCloseAdapter: true);

    // Delete from secure storage
    await _enqueueStorageOperation('clearing accepted certificates', () async {
      if (secureDeleteOverrideForTesting != null) {
        await secureDeleteOverrideForTesting!();
      } else {
        const storage = FlutterSecureStorage();
        await storage.delete(key: _acceptedCertsKey);
      }
    });
  }

  /// Clear certificates for a specific host.
  ///
  /// Uses normalized host extraction — clearing `192.168.1.1` does NOT affect
  /// `192.168.1.10`, and clearing `fd8c::1` does NOT affect `fd8c::1:100`.
  Future<void> clearCertificatesForHost(String host) async {
    await ensureInitialized();
    final targetHostname = normalizeHost(_extractHostname(host));

    // Remove fingerprints for this exact host across all ports.
    _acceptedCertFingerprints.removeWhere(
      (key, _) => normalizeHost(_extractHostname(key)) == targetHostname,
    );
    _pendingUntrustedCerts.removeWhere(
      (key, _) => normalizeHost(_extractHostname(key)) == targetHostname,
    );

    // Close and remove cached HTTP clients for this exact host.
    // Keys have the form '<hostWithPort>-<bool>'.
    final keysToRemove = _clients.keys.where((key) {
      final lastDash = key.lastIndexOf('-');
      if (lastDash == -1) return false;
      final keyHost = key.substring(0, lastDash);
      final keyHostname = normalizeHost(_extractHostname(keyHost));
      return keyHostname == targetHostname;
    }).toList();

    for (final key in keysToRemove) {
      final dio = _clients.remove(key);
      final adapter = dio?.httpClientAdapter;
      if (adapter is IOHttpClientAdapter) {
        adapter.close(force: true);
      } else {
        dio?.close(force: true);
      }
    }

    // Save the updated fingerprints
    await _saveAcceptedCertificates();
  }

  /// Prompts user to accept certificate for a given host.
  ///
  /// On acceptance, stores the SHA-256 fingerprint of the presented certificate
  /// so that subsequent connections verify the certificate hasn't changed.
  ///
  /// Returns true if user accepts, false otherwise.
  Future<bool> promptForCertificateAcceptance({
    required BuildContext context,
    required String hostWithPort,
    required bool useHttps,
  }) async {
    if (!useHttps) return true; // Non-HTTPS doesn't need certificate acceptance
    await ensureInitialized();
    if (!context.mounted) return false;

    final rawHost = _extractHostname(hostWithPort);
    final normHost = normalizeHost(rawHost);
    final port = _extractPort(hostWithPort);
    final certKey = certStorageKey(normHost, port);

    // Local/private/CGNAT router hosts bypass the dialog.
    if (isLocalOrPrivateHost(normHost)) return true;

    // If already accepted and fingerprint is stored, allow.
    if (_acceptedCertFingerprints.containsKey(certKey)) return true;

    final pending = _pendingUntrustedCerts.remove(certKey);
    X509Certificate? presentedCert = pending?.certificate;
    String? presentedFingerprint = pending?.fingerprint;

    if (presentedCert == null) {
      // Try to make a test connection to capture the presented certificate.
      final testClient = HttpClient();
      testClient.connectionTimeout = const Duration(seconds: 15);

      testClient.badCertificateCallback = (cert, certHost, certPort) {
        presentedCert = cert;
        presentedFingerprint = _certFingerprint(cert);
        return false; // Reject — we only want to capture, not allow automatically.
      };

      try {
        final uri = Uri.parse('https://$hostWithPort');
        final request = await testClient.getUrl(uri);
        await request.close();
        // If we reach here the cert was already valid (system-trusted) — allow.
        return true;
      } catch (e) {
        if (e is! HandshakeException || presentedCert == null) {
          return false;
        }
      } finally {
        testClient.close();
      }
    }

    if (presentedCert == null || !context.mounted) return false;

    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) => CertificateWarningDialog(
        certificate: presentedCert!,
        fingerprint: presentedFingerprint ?? '',
        host: normHost,
        port: port,
      ),
    );

    if (result == true && presentedFingerprint != null) {
      // Bind acceptance to the specific certificate fingerprint.
      _acceptedCertFingerprints[certKey] = presentedFingerprint!;
      await _saveAcceptedCertificates();
      // Evict any stale cached client so the next getClient() call
      // creates a fresh one that will check the stored fingerprint.
      disposeClient(hostWithPort, useHttps, forceCloseAdapter: true);
      return true;
    }

    return false;
  }
}

/// Dialog for warning users about untrusted certificates.
///
/// Displays certificate details (subject, issuer, validity) and the SHA-256
/// fingerprint, allowing users to make an informed trust decision.
class CertificateWarningDialog extends StatelessWidget {
  final X509Certificate certificate;
  final String fingerprint;
  final String host;
  final int port;

  const CertificateWarningDialog({
    super.key,
    required this.certificate,
    required this.fingerprint,
    required this.host,
    required this.port,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final colorScheme = theme.colorScheme;

    return AlertDialog(
      actionsOverflowButtonSpacing: 8,
      actionsOverflowDirection: VerticalDirection.down,
      icon: Icon(
        Icons.warning_amber_rounded,
        color: colorScheme.error,
        size: 32,
      ),
      title: Text(l10n?.httpCertWarningTitle ?? 'Certificate Warning'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'The certificate for $host:$port is not trusted by your device. This could indicate a security risk.',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: colorScheme.outline.withValues(alpha: 0.2),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Certificate Details:',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _buildCertDetail('Subject', certificate.subject),
                  _buildCertDetail('Issuer', certificate.issuer),
                  _buildCertDetail(
                    'Valid From',
                    certificate.startValidity.toLocal().toString().split(
                      '.',
                    )[0],
                  ),
                  _buildCertDetail(
                    'Valid Until',
                    certificate.endValidity.toLocal().toString().split('.')[0],
                  ),
                  if (fingerprint.isNotEmpty)
                    _buildCertDetail('SHA-256', fingerprint),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colorScheme.errorContainer.withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: colorScheme.error.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline, color: colorScheme.error, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Only proceed if you trust this router and understand the security implications.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.error,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n?.actionCancel ?? 'Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          style: FilledButton.styleFrom(
            backgroundColor: colorScheme.error,
            foregroundColor: colorScheme.onError,
          ),
          child: Text(l10n?.httpCertAcceptRisk ?? 'Accept Risk'),
        ),
      ],
    );
  }

  Widget _buildCertDetail(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 80,
            child: Text(
              '$label:',
              style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 12),
            ),
          ),
          Expanded(
            child: Text(value, style: LuciTypography.monoStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }
}
