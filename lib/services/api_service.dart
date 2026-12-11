// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:dio/dio.dart';
import 'package:yet_another_luci_app/modules/parental_controls/models/parental_profile.dart';
import 'package:yet_another_luci_app/modules/services_system/models/ddns_info.dart';
import 'package:yet_another_luci_app/modules/sqm/models/sqm_queue.dart';
import 'package:yet_another_luci_app/modules/diagnostics/models/internet_reachability.dart';
import 'package:yet_another_luci_app/modules/diagnostics/models/ping_result.dart';
import 'package:yet_another_luci_app/modules/diagnostics/models/traceroute_result.dart';
import 'package:yet_another_luci_app/modules/diagnostics/models/dns_lookup_result.dart';
import 'package:yet_another_luci_app/modules/diagnostics/models/routing_neighbor_info.dart';
import 'package:yet_another_luci_app/modules/diagnostics/models/diagnostic_report.dart';
import 'package:yet_another_luci_app/modules/diagnostics/models/flush_dns_result.dart';
import 'package:yet_another_luci_app/modules/dhcp_dns/models/dnsmasq_service_result.dart';
import 'package:yet_another_luci_app/modules/log_viewer/models/log_entry.dart';
import 'package:yet_another_luci_app/modules/log_viewer/models/log_fetch_result.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/models/bandwidth_data.dart';
import 'package:yet_another_luci_app/models/network_access_policy.dart';
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/modules/firewall_security/models/firewall_info.dart';
import 'package:yet_another_luci_app/modules/firewall_security/services/firewall_policy_translator.dart';
import 'package:yet_another_luci_app/models/client_speed_limit.dart';
import 'package:yet_another_luci_app/models/rpc_result.dart';
import 'package:yet_another_luci_app/services/client_speed_limit_translator.dart';
import 'package:yet_another_luci_app/services/operation_queue.dart';
import 'package:yet_another_luci_app/utils/self_device_guard.dart';
import 'package:yet_another_luci_app/modules/domain_blocking/models/domain_block_rule.dart';
import 'package:yet_another_luci_app/modules/system_monitoring/models/router_temperature.dart';
import 'package:yet_another_luci_app/modules/system_monitoring/models/system_metrics.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import '../utils/http_client_manager.dart';
import '../utils/logger.dart';

class LoginResult {
  final String? token;
  final bool actualUseHttps;

  LoginResult({required this.token, required this.actualUseHttps});
}

Uri _buildUrl(String ipAddress, bool useHttps, String path) {
  final scheme = useHttps ? 'https' : 'http';
  // Handle cases where ipAddress might already include a port
  final String host = ipAddress;
  // Don't add scheme if the address already has one (shouldn't happen with our parser)
  if (host.startsWith('http://') || host.startsWith('https://')) {
    return Uri.parse('$host$path');
  }
  return Uri.parse('$scheme://$host$path');
}

class _SchemeAuthAttemptResult {
  final AuthResult? authResult;
  final bool invalidCredentialsDetected;
  final bool missingUbusEndpointDetected;
  final bool missingUbusEndpointHttps;
  final bool tlsErrorDetected;
  final AuthFailureCause? tlsFailureCause;
  final AuthErrorHint tlsErrorHint;
  final String? tlsTechnicalDetail;
  final bool unsafeRedirectDetected;
  final AuthFailureCause? unreachableCause;
  final AuthErrorHint unreachableHint;
  final String? unreachableTechnicalDetail;

  const _SchemeAuthAttemptResult({
    this.authResult,
    this.invalidCredentialsDetected = false,
    this.missingUbusEndpointDetected = false,
    this.missingUbusEndpointHttps = false,
    this.tlsErrorDetected = false,
    this.tlsFailureCause,
    this.tlsErrorHint = AuthErrorHint.none,
    this.tlsTechnicalDetail,
    this.unsafeRedirectDetected = false,
    this.unreachableCause,
    this.unreachableHint = AuthErrorHint.none,
    this.unreachableTechnicalDetail,
  });
}

enum _RedirectSafety {
  none,
  safeSameScheme,
  safeUpgradeToHttps,
  unsafeCrossHost,
  unsafeDowngradeToHttp,
  unsafeInvalidScheme,
}

class _PostRedirectOutcome {
  final Response? response;
  final bool upgradeToHttps;
  final int hopsConsumed;
  final bool unsafeRedirect;
  final AuthFailureCause? cause;
  final AuthErrorHint hint;
  final String? detail;

  const _PostRedirectOutcome({
    this.response,
    this.upgradeToHttps = false,
    this.hopsConsumed = 0,
    this.unsafeRedirect = false,
    this.cause,
    this.hint = AuthErrorHint.none,
    this.detail,
  });
}

class _ClassifiedAuthException {
  final bool isTlsError;
  final bool isConnectionRefused;
  final AuthFailureCause cause;
  final AuthErrorHint hint;
  final String? technicalDetail;

  const _ClassifiedAuthException({
    required this.isTlsError,
    required this.isConnectionRefused,
    required this.cause,
    required this.hint,
    required this.technicalDetail,
  });
}

enum _TokenVerificationOutcome { valid, missingUbusEndpoint, failed }

enum _ConntrackTransport { fileRead, fileExecParams, fileExecArgs, cgiExec }

typedef _ConntrackCacheEntry = ({String path, _ConntrackTransport mode});

class _HostConcurrencyState {
  int inFlight = 0;
  final Queue<Completer<void>> waiters = Queue<Completer<void>>();
}

class _RpcTransportOutcome {
  final bool needsSessionRenewal;
  final int? renewalHttpStatus;
  final dynamic result;
  final dynamic rawError;

  const _RpcTransportOutcome({
    this.needsSessionRenewal = false,
    this.renewalHttpStatus,
    this.result,
    this.rawError,
  });
}

class _BatchChunkTransportOutcome {
  final bool needsSessionRenewal;
  final bool fallbackSequential;
  final List<RpcBatchItemOutcome>? items;

  const _BatchChunkTransportOutcome({
    this.needsSessionRenewal = false,
    this.fallbackSequential = false,
    this.items,
  });
}

typedef RpcBatchItem = ({
  String object,
  String method,
  Map<String, dynamic>? params,
});
typedef RpcBatchItemOutcome = ({dynamic data, Object? error});

typedef ApiService = RealApiService;

class RealApiService implements IApiService {
  static const String _defaultUbusEndpoint = '/ubus';
  static const String _luciUbusEndpoint = '/cgi-bin/luci/admin/ubus';
  static const int _endpointCacheEvictionThreshold = 2;

  /// Caps simultaneous RPC requests per router host below OpenWrt 19.07's
  /// `uhttpd max_requests 3` and avoids exhausting GL.iNet `nginx`/`fcgiwrap` workers.
  static const int defaultMaxConcurrentRequestsPerHost = 2;

  /// Hard ceiling on light JSON-RPC micro-batch chunk size to keep router `uhttpd`/`rpcd`
  /// peak memory tiny and prevent worker stalls on embedded hardware.
  static const int maxSafeBatchSize = 3;

  /// Routers reporting less than 128 MB RAM skip JSON-RPC batching completely.
  static const int minSafeBatchRamBytes = 128 * 1024 * 1024;
  static const Duration _interBatchYield = Duration(milliseconds: 25);
  static const int _isolateJsonDecodeThresholdBytes = 32 * 1024;

  static const String _nfConntrackPath = '/proc/net/nf_conntrack';
  static const String _ipConntrackPath = '/proc/net/ip_conntrack';
  static const int _conntrackTruncationThresholdBytes = 3500;
  static const int _conntrackCacheMaxEntries = 32;
  static const Duration _conntrackCgiTimeout = Duration(seconds: 12);
  static final RegExp _posixEreEscapeRegex = RegExp(r'[.\\+*?^$()\[\]{}|]');

  final HttpClientManager _httpClientManager;
  final Dio Function(bool useHttps, String hostWithPort)? _httpClientFactory;
  final int _maxConcurrentRequestsPerHost;
  final Map<String, _HostConcurrencyState> _hostConcurrency = {};
  final Map<String, String> _preferredUbusEndpoint = {};
  final Map<String, int> _preferredEndpointFailures = {};
  final Set<String> _hostsDisallowingBatch = {};
  final Map<String, _ConntrackCacheEntry> _conntrackStrategyCache = {};

  RealApiService({
    HttpClientManager? httpClientManager,
    Dio Function(bool useHttps, String hostWithPort)? httpClientFactory,
    int maxConcurrentRequestsPerHost = defaultMaxConcurrentRequestsPerHost,
  }) : _httpClientManager = httpClientManager ?? HttpClientManager(),
       _httpClientFactory = httpClientFactory,
       _maxConcurrentRequestsPerHost = maxConcurrentRequestsPerHost;

  Future<T> _runWithHostSlot<T>(
    String hostKey,
    Future<T> Function() action, {
    bool bypassLimit = false,
  }) async {
    if (bypassLimit || _maxConcurrentRequestsPerHost <= 0) {
      return await action();
    }
    final state = _hostConcurrency.putIfAbsent(
      hostKey,
      () => _HostConcurrencyState(),
    );
    if (state.inFlight >= _maxConcurrentRequestsPerHost ||
        state.waiters.isNotEmpty) {
      final gate = Completer<void>();
      state.waiters.addLast(gate);
      await gate.future;
    } else {
      state.inFlight++;
    }
    try {
      return await action();
    } finally {
      if (state.waiters.isNotEmpty) {
        final next = state.waiters.removeFirst();
        if (!next.isCompleted) {
          next.complete();
        }
      } else {
        state.inFlight--;
        if (state.inFlight <= 0) {
          state.inFlight = 0;
          _hostConcurrency.remove(hostKey);
        }
      }
    }
  }

  String _endpointCacheKey(String ipAddress, bool useHttps) =>
      '${ipAddress.trim().toLowerCase()}-$useHttps';

  @visibleForTesting
  String? getPreferredUbusEndpointForTesting(String ipAddress, bool useHttps) =>
      _preferredUbusEndpoint[_endpointCacheKey(ipAddress, useHttps)];

  List<String> _orderedUbusEndpoints(String ipAddress, bool useHttps) {
    final key = _endpointCacheKey(ipAddress, useHttps);
    if (_preferredUbusEndpoint[key] == _luciUbusEndpoint) {
      return const [_luciUbusEndpoint, _defaultUbusEndpoint];
    }
    return const [_defaultUbusEndpoint, _luciUbusEndpoint];
  }

  void _recordEndpointSuccess(
    String ipAddress,
    bool useHttps,
    String endpointPath, {
    required bool fallbackFromDefault,
  }) {
    final key = _endpointCacheKey(ipAddress, useHttps);
    final cached = _preferredUbusEndpoint[key];
    if (cached == endpointPath) {
      _preferredEndpointFailures.remove(key);
    } else if (cached == null &&
        fallbackFromDefault &&
        endpointPath == _luciUbusEndpoint) {
      _preferredUbusEndpoint[key] = _luciUbusEndpoint;
      _preferredEndpointFailures.remove(key);
    } else if (cached == null && endpointPath == _defaultUbusEndpoint) {
      _preferredEndpointFailures.remove(key);
    }
  }

  void _recordEndpointFailure(
    String ipAddress,
    bool useHttps,
    String endpointPath,
  ) {
    final key = _endpointCacheKey(ipAddress, useHttps);
    final cached = _preferredUbusEndpoint[key];
    if (cached != null && cached == endpointPath) {
      final failures = (_preferredEndpointFailures[key] ?? 0) + 1;
      if (failures >= _endpointCacheEvictionThreshold) {
        _preferredUbusEndpoint.remove(key);
        _preferredEndpointFailures.remove(key);
      } else {
        _preferredEndpointFailures[key] = failures;
      }
    }
  }

  void _clearPreferredUbusEndpoint(String ipAddress, bool useHttps) {
    final key = _endpointCacheKey(ipAddress, useHttps);
    _preferredUbusEndpoint.remove(key);
    _preferredEndpointFailures.remove(key);
  }

  static const int maxAuthRedirectHops = 3;

  static String _normalizeCompareHost(String raw) {
    var clean = raw.trim().toLowerCase();
    if (clean.isEmpty) return '';
    if (clean.startsWith('[')) {
      final endBracket = clean.indexOf(']');
      if (endBracket != -1) {
        return clean.substring(1, endBracket).trim();
      }
    }
    final colonIdx = clean.lastIndexOf(':');
    if (colonIdx != -1) {
      final colonCount = ':'.allMatches(clean).length;
      if (colonCount == 1 &&
          int.tryParse(clean.substring(colonIdx + 1)) != null) {
        clean = clean.substring(0, colonIdx);
      }
    }
    return clean;
  }

  static bool _isConnectionRefused(DioException e) {
    final err = e.error;
    if (err is SocketException) {
      final code = err.osError?.errorCode;
      final osMsg = err.osError?.message.toLowerCase() ?? '';
      final msg = err.message.toLowerCase();
      // 111: Linux/Android ECONNREFUSED, 61: Darwin/iOS ECONNREFUSED, 10061: Windows WSAECONNREFUSED
      if (code == 111 ||
          code == 61 ||
          code == 10061 ||
          osMsg.contains('connection refused') ||
          msg.contains('connection refused')) {
        return true;
      }
    }
    final combined = '${e.message ?? ''} ${err ?? ''}'.toLowerCase();
    return combined.contains('connection refused');
  }

  _ClassifiedAuthException _classifyAuthError(
    Object error,
    String hostWithPort,
  ) {
    final dio = error is DioException ? error : null;
    final raw = dio?.error ?? error;

    // 1. Exception-type-first classification for TLS failures.
    if (raw is HandshakeException ||
        raw is TlsException ||
        raw is CertificateException ||
        (dio != null && dio.type == DioExceptionType.badCertificate)) {
      final pendingUntrusted = _httpClientManager
          .hasPendingUntrustedCertificate(hostWithPort);
      if (pendingUntrusted) {
        return const _ClassifiedAuthException(
          isTlsError: true,
          isConnectionRefused: false,
          cause: AuthFailureCause.tlsCertificateRejected,
          hint: AuthErrorHint.tlsCertificateUntrusted,
          technicalDetail: 'TLS_CERT_REJECTED',
        );
      }
      final rawLower = '$raw ${dio?.message ?? ''}'.toLowerCase();
      AuthErrorHint hint = AuthErrorHint.none;
      String detail = 'TLS_HANDSHAKE_FAILED';
      if (rawLower.contains('key_usage') || rawLower.contains('key usage')) {
        hint = AuthErrorHint.tlsKeyUsage;
        detail = 'KEY_USAGE_BIT_INCORRECT';
      } else if (rawLower.contains('handshake') ||
          rawLower.contains('client_hello') ||
          rawLower.contains('curve') ||
          rawLower.contains('cipher') ||
          rawLower.contains('wrong_version')) {
        hint = AuthErrorHint.tlsUnsupportedCurve;
        detail = 'TLS_HANDSHAKE_FAILED';
      }
      return _ClassifiedAuthException(
        isTlsError: true,
        isConnectionRefused: false,
        cause: AuthFailureCause.tlsHandshakeFailed,
        hint: hint,
        technicalDetail: detail,
      );
    }

    // 2. Timeouts always map to AuthStatus.unreachable + timeout (never TLS, never Step 4 replay).
    if (raw is TimeoutException ||
        (dio != null &&
            (dio.type == DioExceptionType.connectionTimeout ||
                dio.type == DioExceptionType.sendTimeout ||
                dio.type == DioExceptionType.receiveTimeout))) {
      return const _ClassifiedAuthException(
        isTlsError: false,
        isConnectionRefused: false,
        cause: AuthFailureCause.timeout,
        hint: AuthErrorHint.hostTimeout,
        technicalDetail: 'REQUEST_TIMEOUT',
      );
    }

    // 3. HTTP protocol / proxy exceptions.
    if (raw is HttpException) {
      final msgLower = raw.message.toLowerCase();
      if (msgLower.contains('proxy')) {
        return const _ClassifiedAuthException(
          isTlsError: false,
          isConnectionRefused: false,
          cause: AuthFailureCause.proxyError,
          hint: AuthErrorHint.proxyGateway,
          technicalDetail: 'HTTP_PROXY_ERROR',
        );
      }
      return const _ClassifiedAuthException(
        isTlsError: false,
        isConnectionRefused: false,
        cause: AuthFailureCause.hostUnreachable,
        hint: AuthErrorHint.none,
        technicalDetail: 'HTTP_PROTOCOL_ERROR',
      );
    }

    if (dio != null && dio.type == DioExceptionType.badResponse) {
      final status = dio.response?.statusCode;
      if (status != null && status >= 500) {
        final isProxy = status == 502 || status == 504;
        return _ClassifiedAuthException(
          isTlsError: false,
          isConnectionRefused: false,
          cause: isProxy
              ? AuthFailureCause.proxyError
              : AuthFailureCause.serverError,
          hint: isProxy ? AuthErrorHint.proxyGateway : AuthErrorHint.none,
          technicalDetail: 'HTTP_$status',
        );
      }
    }

    // 4. SocketException: default failureCause MUST be hostUnreachable;
    // errno is used strictly for hint selection.
    if (raw is SocketException) {
      final code = raw.osError?.errorCode;
      final isRefused = _isConnectionRefused(
        dio ??
            DioException.connectionError(
              requestOptions: RequestOptions(path: '/'),
              reason: 'socket',
              error: raw,
            ),
      );
      if (isRefused) {
        return const _ClassifiedAuthException(
          isTlsError: false,
          isConnectionRefused: true,
          cause: AuthFailureCause.hostUnreachable,
          hint: AuthErrorHint.connectionRefused,
          technicalDetail: 'ECONNREFUSED',
        );
      }
      if (code == 1 || code == 13) {
        return _ClassifiedAuthException(
          isTlsError: false,
          isConnectionRefused: false,
          cause: AuthFailureCause.hostUnreachable,
          hint: AuthErrorHint.permissionBlocked,
          technicalDetail: code == 1 ? 'EPERM' : 'EACCES',
        );
      }
      return const _ClassifiedAuthException(
        isTlsError: false,
        isConnectionRefused: false,
        cause: AuthFailureCause.hostUnreachable,
        hint: AuthErrorHint.none,
        technicalDetail: 'HOST_UNREACHABLE',
      );
    }

    final fallbackRefused = dio != null && _isConnectionRefused(dio);
    return _ClassifiedAuthException(
      isTlsError: false,
      isConnectionRefused: fallbackRefused,
      cause: AuthFailureCause.hostUnreachable,
      hint: fallbackRefused
          ? AuthErrorHint.connectionRefused
          : AuthErrorHint.none,
      technicalDetail: fallbackRefused ? 'ECONNREFUSED' : 'HOST_UNREACHABLE',
    );
  }

  static ({_RedirectSafety safety, Uri? resolvedUri, String? nextHostWithPort})
  _inspectRedirect(
    Response response,
    String expectedIpOrHostWithPort,
    bool currentUseHttps,
    Uri currentUri,
  ) {
    final expectedHostNorm = _normalizeCompareHost(expectedIpOrHostWithPort);
    final realHost = response.realUri.host;
    final realScheme = response.realUri.scheme.toLowerCase();
    if (realHost.isNotEmpty &&
        expectedHostNorm.isNotEmpty &&
        _normalizeCompareHost(realHost) != expectedHostNorm) {
      return (
        safety: _RedirectSafety.unsafeCrossHost,
        resolvedUri: null,
        nextHostWithPort: null,
      );
    }
    if (currentUseHttps && realScheme == 'http') {
      return (
        safety: _RedirectSafety.unsafeDowngradeToHttp,
        resolvedUri: null,
        nextHostWithPort: null,
      );
    }

    final location = (response.headers.value('location') ?? '').trim();
    final status = response.statusCode;
    final isStatusRedirect =
        status == 301 ||
        status == 302 ||
        status == 303 ||
        status == 307 ||
        status == 308;
    if (!isStatusRedirect && location.isEmpty) {
      return (
        safety: _RedirectSafety.none,
        resolvedUri: null,
        nextHostWithPort: null,
      );
    }

    if (location.isEmpty) {
      return (
        safety: _RedirectSafety.safeSameScheme,
        resolvedUri: null,
        nextHostWithPort: null,
      );
    }

    Uri? resolved;
    try {
      final base = (currentUri.host.isNotEmpty)
          ? currentUri
          : _buildUrl(expectedIpOrHostWithPort, currentUseHttps, '/');
      resolved = base.resolveUri(Uri.parse(location));
    } catch (_) {
      return (
        safety: _RedirectSafety.unsafeInvalidScheme,
        resolvedUri: null,
        nextHostWithPort: null,
      );
    }

    final targetScheme = resolved.scheme.toLowerCase();
    if (targetScheme != 'http' && targetScheme != 'https') {
      return (
        safety: _RedirectSafety.unsafeInvalidScheme,
        resolvedUri: null,
        nextHostWithPort: null,
      );
    }

    final resolvedHostNorm = _normalizeCompareHost(resolved.host);
    if (expectedHostNorm.isNotEmpty &&
        (resolvedHostNorm.isEmpty || resolvedHostNorm != expectedHostNorm)) {
      return (
        safety: _RedirectSafety.unsafeCrossHost,
        resolvedUri: null,
        nextHostWithPort: null,
      );
    }

    if (currentUseHttps && targetScheme == 'http') {
      return (
        safety: _RedirectSafety.unsafeDowngradeToHttp,
        resolvedUri: null,
        nextHostWithPort: null,
      );
    }

    final hostFormatted = resolvedHostNorm.contains(':')
        ? '[$resolvedHostNorm]'
        : resolvedHostNorm;
    final bool includePort =
        resolved.hasPort &&
        ((targetScheme == 'https' && resolved.port != 443) ||
            (targetScheme == 'http' && resolved.port != 80));
    final nextHostWithPort = includePort
        ? '$hostFormatted:${resolved.port}'
        : hostFormatted;

    if (!currentUseHttps && targetScheme == 'https') {
      return (
        safety: _RedirectSafety.safeUpgradeToHttps,
        resolvedUri: resolved,
        nextHostWithPort: nextHostWithPort,
      );
    }

    return (
      safety: _RedirectSafety.safeSameScheme,
      resolvedUri: resolved,
      nextHostWithPort: nextHostWithPort,
    );
  }

  static dynamic _decodeJsonIsolate(String raw) => jsonDecode(raw);

  static Future<dynamic> _decodeJsonIfStringAsync(dynamic raw) async {
    if (raw is! String) return raw;
    final trimmed = raw.trimLeft();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) {
      return raw;
    }
    try {
      if (trimmed.length >= _isolateJsonDecodeThresholdBytes) {
        return await compute(_decodeJsonIsolate, trimmed);
      }
      return jsonDecode(trimmed);
    } on FormatException {
      return raw;
    }
  }

  static dynamic _decodeJsonIfString(dynamic raw) {
    if (raw is! String) return raw;
    final trimmed = raw.trimLeft();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) {
      return raw;
    }
    try {
      return jsonDecode(trimmed);
    } on FormatException {
      return raw;
    }
  }

  static bool _isInvalidUbusLoginResponse(dynamic raw) {
    final data = _decodeJsonIfString(raw);
    if (data is! Map) return false;
    final err = data['error'];
    if (err is Map) {
      final code = err['code'];
      final msg = err['message']?.toString().toLowerCase() ?? '';
      if (code == 6 ||
          code == -32002 ||
          msg.contains('access denied') ||
          msg.contains('permission denied')) {
        return true;
      }
    }
    final resList = data['result'];
    if (resList is List && resList.isNotEmpty && resList[0] == 6) {
      return true;
    }
    return false;
  }

  static String? _extractUbusRpcSessionFromDecoded(dynamic data) {
    if (data is! Map) return null;
    final resList = data['result'];
    if (resList is List && resList.length > 1 && resList[0] == 0) {
      final resData = resList[1];
      if (resData is Map && resData['ubus_rpc_session'] != null) {
        final sid = resData['ubus_rpc_session'].toString().trim();
        if (sid.isNotEmpty &&
            sid.toLowerCase() != 'null' &&
            sid != '00000000000000000000000000000000') {
          return sid;
        }
      }
    }
    return null;
  }

  /// Callback to transparently renew expired sessions without UI disruption.
  Future<String?> Function(String ipAddress, bool useHttps)? onSessionRenew;
  final Map<String, Future<String?>> _activeRenewals = {};

  Future<String?> _performSessionRenewal(String ipAddress, bool useHttps) {
    final key = _endpointCacheKey(ipAddress, useHttps);
    final existing = _activeRenewals[key];
    if (existing != null) {
      return existing;
    }
    final handler = onSessionRenew;
    if (handler == null) {
      return Future.value(null);
    }
    late final Future<String?> future;
    future = handler(ipAddress, useHttps).whenComplete(() {
      if (identical(_activeRenewals[key], future)) {
        _activeRenewals.remove(key);
      }
    });
    _activeRenewals[key] = future;
    return future;
  }

  /// OpenWrt rpcd `file.exec` accepts `params` on newer builds and `args` on older ones.
  ///
  /// Some router images only support one form, so callers should try both when
  /// running package manager helper commands to remain compatible.
  static Map<String, dynamic> fileExecParams(
    String command,
    List<String> arguments,
  ) => {'command': command, 'params': arguments};

  static Map<String, dynamic> fileExecArgs(
    String command,
    List<String> arguments,
  ) => {'command': command, 'args': arguments};

  /// Safely quotes an argument for POSIX /bin/sh command strings.
  /// Encloses in single quotes and replaces any single quote with '\''.
  @visibleForTesting
  static String shellSingleQuote(String s) => "'${s.replaceAll("'", "'\\''")}'";

  static final RegExp _strictMacRegex = RegExp(
    r'^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$',
  );
  static final RegExp _strictDuidRegex = RegExp(r'^[0-9A-Fa-f:-]{4,130}$');
  static final RegExp _strictIfaceRegex = RegExp(r'^[a-zA-Z0-9_.-]{1,32}$');
  static final RegExp _strictSafePathRegex = RegExp(
    r'^/[a-zA-Z0-9_./-]{1,255}$',
  );

  static String? _normalizeValidMac(String raw) {
    final normalized = raw.trim().toUpperCase().replaceAll('-', ':');
    return _strictMacRegex.hasMatch(normalized) ? normalized : null;
  }

  static bool _isValidIpLiteral(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
      trimmed = trimmed.substring(1, trimmed.length - 1);
    }
    try {
      Uri.parseIPv4Address(trimmed);
      return true;
    } catch (_) {}
    try {
      Uri.parseIPv6Address(trimmed);
      return true;
    } catch (_) {}
    return false;
  }

  static bool _isValidIpv6Literal(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
      trimmed = trimmed.substring(1, trimmed.length - 1);
    }
    try {
      Uri.parseIPv6Address(trimmed);
      return true;
    } catch (_) {
      return false;
    }
  }

  static String _escapePosixEreLiteral(String literal) =>
      literal.replaceAllMapped(_posixEreEscapeRegex, (m) => '\\${m[0]}');

  Dio _createHttpClient(bool useHttps, String hostWithPort) {
    if (_httpClientFactory != null) {
      return _httpClientFactory(useHttps, hostWithPort);
    }
    return _httpClientManager.getClient(hostWithPort, useHttps);
  }

  Future<_PostRedirectOutcome> _postWithSafeRedirects({
    required Dio client,
    required Uri initialUri,
    required String expectedIpOrHostWithPort,
    required bool currentUseHttps,
    required int remainingRedirectHops,
    required Object? data,
    required Options options,
  }) async {
    Uri currentUri = initialUri;
    int hopsUsed = 0;

    while (true) {
      final response = await client.post(
        currentUri.toString(),
        data: data,
        options: options,
      );
      final eval = _inspectRedirect(
        response,
        expectedIpOrHostWithPort,
        currentUseHttps,
        currentUri,
      );

      switch (eval.safety) {
        case _RedirectSafety.none:
          return _PostRedirectOutcome(
            response: response,
            hopsConsumed: hopsUsed,
          );
        case _RedirectSafety.unsafeCrossHost:
          return _PostRedirectOutcome(
            unsafeRedirect: true,
            cause: AuthFailureCause.unsafeRedirect,
            hint: AuthErrorHint.unsafeRedirectCrossHost,
            detail: 'UNSAFE_REDIRECT_CROSS_HOST',
            hopsConsumed: hopsUsed,
          );
        case _RedirectSafety.unsafeDowngradeToHttp:
        case _RedirectSafety.unsafeInvalidScheme:
          return _PostRedirectOutcome(
            unsafeRedirect: true,
            cause: AuthFailureCause.unsafeRedirect,
            hint: AuthErrorHint.unsafeRedirectDowngrade,
            detail: 'HTTPS_DOWNGRADE_REJECTED',
            hopsConsumed: hopsUsed,
          );
        case _RedirectSafety.safeUpgradeToHttps:
          if (hopsUsed + 1 > remainingRedirectHops) {
            return _PostRedirectOutcome(
              unsafeRedirect: true,
              cause: AuthFailureCause.unsafeRedirect,
              hint: AuthErrorHint.unsafeRedirectTooManyHops,
              detail: 'UNSAFE_REDIRECT_MAX_HOPS',
              hopsConsumed: hopsUsed,
            );
          }
          return _PostRedirectOutcome(
            upgradeToHttps: true,
            hopsConsumed: hopsUsed + 1,
          );
        case _RedirectSafety.safeSameScheme:
          // Preserve OpenWrt 19.07 / 18.06 302 login token extraction immediately
          final hasAuthToken = _extractAuthToken(response) != null;
          final hasLoginDenied =
              response.headers.value('x-luci-login-required')?.toLowerCase() ==
                  'yes' ||
              _isInvalidUbusLoginResponse(response.data);
          final nextUri = eval.resolvedUri;
          if (hasAuthToken ||
              hasLoginDenied ||
              nextUri == null ||
              nextUri.toString() == currentUri.toString()) {
            return _PostRedirectOutcome(
              response: response,
              hopsConsumed: hopsUsed,
            );
          }
          if (hopsUsed + 1 > remainingRedirectHops) {
            return _PostRedirectOutcome(
              unsafeRedirect: true,
              cause: AuthFailureCause.unsafeRedirect,
              hint: AuthErrorHint.unsafeRedirectTooManyHops,
              detail: 'UNSAFE_REDIRECT_MAX_HOPS',
              hopsConsumed: hopsUsed,
            );
          }
          hopsUsed++;
          currentUri = nextUri;
      }
    }
  }

  static int _causeSeverity(AuthFailureCause cause) => switch (cause) {
    AuthFailureCause.unsafeRedirect || AuthFailureCause.httpsRequired => 5,
    AuthFailureCause.proxyError => 4,
    AuthFailureCause.serverError => 3,
    AuthFailureCause.timeout => 2,
    AuthFailureCause.hostUnreachable => 1,
    _ => 0,
  };

  Future<_SchemeAuthAttemptResult> _authenticateForScheme(
    String ipAddress,
    String username,
    String password,
    bool schemeHttps, {
    int remainingRedirectHops = maxAuthRedirectHops,
  }) async {
    final client = _createHttpClient(schemeHttps, ipAddress);
    bool invalidCredentialsDetected = false;
    bool missingUbusEndpointDetected = false;
    bool tlsErrorDetected = false;
    AuthFailureCause? tlsFailureCause;
    AuthErrorHint tlsErrorHint = AuthErrorHint.none;
    String? tlsTechnicalDetail;
    AuthFailureCause? unreachableCause;
    AuthErrorHint unreachableHint = AuthErrorHint.none;
    String? unreachableTechnicalDetail;
    int localHops = remainingRedirectHops;

    void recordError(Object error) {
      final classified = _classifyAuthError(error, ipAddress);
      if (classified.isTlsError) {
        tlsErrorDetected = true;
        if (tlsFailureCause != AuthFailureCause.tlsCertificateRejected) {
          tlsFailureCause = classified.cause;
          tlsErrorHint = classified.hint;
          tlsTechnicalDetail = classified.technicalDetail;
        }
      } else {
        if (unreachableCause == null ||
            _causeSeverity(classified.cause) >
                _causeSeverity(unreachableCause!)) {
          unreachableCause = classified.cause;
          unreachableHint = classified.hint;
          unreachableTechnicalDetail = classified.technicalDetail;
        }
      }
    }

    _SchemeAuthAttemptResult buildAttemptResult({
      AuthResult? authResult,
      bool unsafeRedirectDetected = false,
      AuthFailureCause? explicitUnsafeCause,
      AuthErrorHint explicitUnsafeHint = AuthErrorHint.none,
      String? explicitUnsafeDetail,
    }) => _SchemeAuthAttemptResult(
      authResult: authResult,
      invalidCredentialsDetected: invalidCredentialsDetected,
      missingUbusEndpointDetected: missingUbusEndpointDetected,
      missingUbusEndpointHttps: missingUbusEndpointDetected && schemeHttps,
      tlsErrorDetected: tlsErrorDetected,
      tlsFailureCause: tlsFailureCause,
      tlsErrorHint: tlsErrorHint,
      tlsTechnicalDetail: tlsTechnicalDetail,
      unsafeRedirectDetected: unsafeRedirectDetected,
      unreachableCause: explicitUnsafeCause ?? unreachableCause,
      unreachableHint: explicitUnsafeCause != null
          ? explicitUnsafeHint
          : unreachableHint,
      unreachableTechnicalDetail:
          explicitUnsafeDetail ?? unreachableTechnicalDetail,
    );

    bool isMissingUbusEndpointError(Object error) {
      if (error is FormatException &&
          error.message == 'Unexpected non-JSON RPC response') {
        return true;
      }
      final msg = error.toString();
      return msg.contains('Failed to call RPC: HTTP 404') ||
          msg.contains('Failed to call RPC: HTTP 405');
    }

    // Helper to verify candidate token against router system.board
    Future<_TokenVerificationOutcome> verifyTokenDetailed(
      String candidateToken,
      bool protocolHttps,
    ) async {
      try {
        final res = await _callWithContextInternal(
          ipAddress,
          candidateToken,
          protocolHttps,
          object: 'system',
          method: 'board',
          bypassConcurrencyLimit: true,
        );
        if (res is List && res.length > 1 && res[0] == 0 && res[1] != null) {
          return _TokenVerificationOutcome.valid;
        }
        return _TokenVerificationOutcome.failed;
      } catch (e) {
        if (isMissingUbusEndpointError(e)) {
          return _TokenVerificationOutcome.missingUbusEndpoint;
        }
        return _TokenVerificationOutcome.failed;
      }
    }

    // Step 1: ubus JSON-RPC session.login (/ubus & /cgi-bin/luci/admin/ubus)
    final ubusEndpoints = [_defaultUbusEndpoint, _luciUbusEndpoint];
    bool sawDefaultFailure = false;
    for (final endpoint in ubusEndpoints) {
      try {
        final ubusUrl = _buildUrl(ipAddress, schemeHttps, endpoint);
        final ubusPayload = {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'call',
          'params': [
            '00000000000000000000000000000000',
            'session',
            'login',
            {'username': username, 'password': password},
          ],
        };
        final postOutcome = await _postWithSafeRedirects(
          client: client,
          initialUri: ubusUrl,
          expectedIpOrHostWithPort: ipAddress,
          currentUseHttps: schemeHttps,
          remainingRedirectHops: localHops,
          data: jsonEncode(ubusPayload),
          options: Options(
            headers: {'Content-Type': 'application/json'},
            sendTimeout: const Duration(seconds: 5),
            receiveTimeout: const Duration(seconds: 7),
            followRedirects: false,
            validateStatus: (code) => code != null && code < 500,
          ),
        );
        localHops = (localHops - postOutcome.hopsConsumed).clamp(
          0,
          maxAuthRedirectHops,
        );
        if (postOutcome.unsafeRedirect) {
          return buildAttemptResult(
            unsafeRedirectDetected: true,
            explicitUnsafeCause: postOutcome.cause,
            explicitUnsafeHint: postOutcome.hint,
            explicitUnsafeDetail: postOutcome.detail,
          );
        }
        if (postOutcome.upgradeToHttps) {
          return buildAttemptResult(
            unsafeRedirectDetected: true,
            explicitUnsafeCause: AuthFailureCause.httpsRequired,
            explicitUnsafeHint: AuthErrorHint.httpsRedirectRequired,
            explicitUnsafeDetail: 'HTTPS_REQUIRED_REDIRECT',
          );
        }
        final response = postOutcome.response!;

        final decodedUbus = _decodeJsonIfString(response.data);
        final ubusToken = _extractUbusRpcSessionFromDecoded(decodedUbus);
        final cookieOrStokToken = ubusToken == null
            ? _extractAuthToken(response)
            : null;
        String? token = ubusToken;
        if (token == null && cookieOrStokToken != null) {
          final verification = await verifyTokenDetailed(
            cookieOrStokToken,
            schemeHttps,
          );
          if (verification == _TokenVerificationOutcome.valid) {
            token = cookieOrStokToken;
          } else if (verification ==
              _TokenVerificationOutcome.missingUbusEndpoint) {
            missingUbusEndpointDetected = true;
          }
        }
        if (token != null) {
          if (endpoint == _defaultUbusEndpoint) {
            _clearPreferredUbusEndpoint(ipAddress, schemeHttps);
          } else {
            _recordEndpointSuccess(
              ipAddress,
              schemeHttps,
              endpoint,
              fallbackFromDefault: sawDefaultFailure,
            );
          }
          Logger.info('Step 1 (ubus JSON-RPC $endpoint) succeeded');
          return buildAttemptResult(
            authResult: AuthResult.success(token, actualUseHttps: schemeHttps),
          );
        }

        if ((response.statusCode == 404 || response.statusCode == 405) &&
            endpoint == _defaultUbusEndpoint) {
          sawDefaultFailure = true;
        }

        if (response.statusCode == 401 ||
            response.statusCode == 403 ||
            _isInvalidUbusLoginResponse(response.data)) {
          invalidCredentialsDetected = true;
        }
      } on DioException catch (e) {
        if (endpoint == _defaultUbusEndpoint) {
          sawDefaultFailure = true;
        }
        recordError(e);
        Logger.info('Step 1 (ubus JSON-RPC $endpoint) failed [${e.type}]');
      } catch (e) {
        if (endpoint == _defaultUbusEndpoint) {
          sawDefaultFailure = true;
        }
        recordError(e);
        Logger.info(
          'Step 1 (ubus JSON-RPC $endpoint) unexpected error [${e.runtimeType}]',
        );
      }
    }

    // Step 2: CGI Form Login (/cgi-bin/luci/ & candidate paths)
    // Scoped followRedirects: false preserves Set-Cookie: sysauth on 302 redirects (OpenWrt 19.07)
    // and Location: ...;stok=<sid> (OpenWrt 18.06) while preventing POST->GET conversion.
    final cgiPaths = [
      '/cgi-bin/luci/',
      '/cgi-bin/luci',
      '/cgi-bin/luci/admin/',
    ];
    for (final path in cgiPaths) {
      try {
        final cgiUrl = _buildUrl(ipAddress, schemeHttps, path);
        final formParams =
            'luci_username=${Uri.encodeComponent(username)}&luci_password=${Uri.encodeComponent(password)}&username=${Uri.encodeComponent(username)}&password=${Uri.encodeComponent(password)}';
        final postOutcome = await _postWithSafeRedirects(
          client: client,
          initialUri: cgiUrl,
          expectedIpOrHostWithPort: ipAddress,
          currentUseHttps: schemeHttps,
          remainingRedirectHops: localHops,
          data: formParams,
          options: Options(
            contentType: Headers.formUrlEncodedContentType,
            sendTimeout: const Duration(seconds: 5),
            receiveTimeout: const Duration(seconds: 7),
            followRedirects: false,
            validateStatus: (code) => code != null && code < 500,
          ),
        );
        localHops = (localHops - postOutcome.hopsConsumed).clamp(
          0,
          maxAuthRedirectHops,
        );
        if (postOutcome.unsafeRedirect) {
          return buildAttemptResult(
            unsafeRedirectDetected: true,
            explicitUnsafeCause: postOutcome.cause,
            explicitUnsafeHint: postOutcome.hint,
            explicitUnsafeDetail: postOutcome.detail,
          );
        }
        if (postOutcome.upgradeToHttps) {
          return buildAttemptResult(
            unsafeRedirectDetected: true,
            explicitUnsafeCause: AuthFailureCause.httpsRequired,
            explicitUnsafeHint: AuthErrorHint.httpsRedirectRequired,
            explicitUnsafeDetail: 'HTTPS_REQUIRED_REDIRECT',
          );
        }
        final response = postOutcome.response!;

        final loginRequiredHeader =
            response.headers.value('x-luci-login-required')?.toLowerCase() ==
            'yes';
        final token = loginRequiredHeader ? null : _extractAuthToken(response);
        if (token != null) {
          final verification = await verifyTokenDetailed(token, schemeHttps);
          if (verification == _TokenVerificationOutcome.valid) {
            Logger.info('Step 2 (CGI form login $path) succeeded and verified');
            return buildAttemptResult(
              authResult: AuthResult.success(
                token,
                actualUseHttps: schemeHttps,
              ),
            );
          }
          if (verification == _TokenVerificationOutcome.missingUbusEndpoint) {
            missingUbusEndpointDetected = true;
            Logger.info(
              'Step 2 (CGI form login $path) authenticated, but HTTP /ubus RPC endpoint is missing (install uhttpd-mod-ubus)',
            );
            break;
          }
        }

        if (response.statusCode == 401 ||
            response.statusCode == 403 ||
            loginRequiredHeader) {
          invalidCredentialsDetected = true;
        }
      } on DioException catch (e) {
        recordError(e);
        Logger.info('Step 2 (CGI form login $path) failed [${e.type}]');
      } catch (e) {
        recordError(e);
        Logger.info(
          'Step 2 (CGI form login $path) unexpected error [${e.runtimeType}]',
        );
      }
    }

    // Step 3: LuCI RPC auth (/cgi-bin/luci/rpc/auth)
    if (!missingUbusEndpointDetected) {
      try {
        final rpcUrl = _buildUrl(
          ipAddress,
          schemeHttps,
          '/cgi-bin/luci/rpc/auth',
        );
        final rpcPayload = {
          'method': 'login',
          'params': [username, password],
          'id': 1,
        };
        final postOutcome = await _postWithSafeRedirects(
          client: client,
          initialUri: rpcUrl,
          expectedIpOrHostWithPort: ipAddress,
          currentUseHttps: schemeHttps,
          remainingRedirectHops: localHops,
          data: jsonEncode(rpcPayload),
          options: Options(
            headers: {'Content-Type': 'application/json'},
            sendTimeout: const Duration(seconds: 5),
            receiveTimeout: const Duration(seconds: 7),
            followRedirects: false,
            validateStatus: (code) => code != null && code < 500,
          ),
        );
        localHops = (localHops - postOutcome.hopsConsumed).clamp(
          0,
          maxAuthRedirectHops,
        );
        if (postOutcome.unsafeRedirect) {
          return buildAttemptResult(
            unsafeRedirectDetected: true,
            explicitUnsafeCause: postOutcome.cause,
            explicitUnsafeHint: postOutcome.hint,
            explicitUnsafeDetail: postOutcome.detail,
          );
        }
        if (postOutcome.upgradeToHttps) {
          return buildAttemptResult(
            unsafeRedirectDetected: true,
            explicitUnsafeCause: AuthFailureCause.httpsRequired,
            explicitUnsafeHint: AuthErrorHint.httpsRedirectRequired,
            explicitUnsafeDetail: 'HTTPS_REQUIRED_REDIRECT',
          );
        }
        final response = postOutcome.response!;

        final token = _extractAuthToken(response);
        if (token != null) {
          final verification = await verifyTokenDetailed(token, schemeHttps);
          if (verification == _TokenVerificationOutcome.valid) {
            Logger.info('Step 3 (LuCI RPC auth) succeeded and verified');
            return buildAttemptResult(
              authResult: AuthResult.success(
                token,
                actualUseHttps: schemeHttps,
              ),
            );
          }
          if (verification == _TokenVerificationOutcome.missingUbusEndpoint) {
            missingUbusEndpointDetected = true;
            Logger.info(
              'Step 3 (LuCI RPC auth) authenticated, but HTTP /ubus RPC endpoint is missing (install uhttpd-mod-ubus)',
            );
          }
        }

        if (response.statusCode == 401 || response.statusCode == 403) {
          invalidCredentialsDetected = true;
        }
      } on DioException catch (e) {
        recordError(e);
        Logger.info('Step 3 (LuCI RPC auth) failed [${e.type}]');
      } catch (e) {
        recordError(e);
        Logger.info(
          'Step 3 (LuCI RPC auth) unexpected error [${e.runtimeType}]',
        );
      }
    }

    return buildAttemptResult();
  }

  @override
  Future<AuthResult> authenticate(
    String ipAddress,
    String username,
    String password,
    bool useHttps,
  ) async {
    final primaryAttempt = await _authenticateForScheme(
      ipAddress,
      username,
      password,
      useHttps,
      remainingRedirectHops: maxAuthRedirectHops,
    );
    if (primaryAttempt.authResult != null) {
      return primaryAttempt.authResult!;
    }

    if (primaryAttempt.unsafeRedirectDetected) {
      return AuthResult.unreachable(
        null,
        primaryAttempt.unreachableCause ?? AuthFailureCause.unsafeRedirect,
        primaryAttempt.unreachableHint,
        primaryAttempt.unreachableTechnicalDetail,
      );
    }

    if (primaryAttempt.missingUbusEndpointDetected) {
      return AuthResult.missingUbusEndpoint(
        actualUseHttps: primaryAttempt.missingUbusEndpointHttps,
      );
    }

    if (primaryAttempt.invalidCredentialsDetected) {
      return AuthResult.invalidCredentials();
    }

    if (primaryAttempt.tlsErrorDetected) {
      return AuthResult.tlsError(
        failureCause:
            primaryAttempt.tlsFailureCause ??
            AuthFailureCause.tlsHandshakeFailed,
        errorHint: primaryAttempt.tlsErrorHint,
        technicalDetail: primaryAttempt.tlsTechnicalDetail,
      );
    }

    return AuthResult.unreachable(
      null,
      primaryAttempt.unreachableCause ?? AuthFailureCause.hostUnreachable,
      primaryAttempt.unreachableHint,
      primaryAttempt.unreachableTechnicalDetail,
    );
  }

  @override
  Future<String> login(
    String ipAddress,
    String username,
    String password,
    bool useHttps,
  ) async {
    final result = await authenticate(ipAddress, username, password, useHttps);
    if (!result.isSuccess || result.token == null) {
      throw Exception(result.errorMessage ?? 'Login failed');
    }
    return result.token!;
  }

  static String? _extractAuthToken(Response response) {
    // 1. Set-Cookie header with exact match 'sysauth', 'sysauth_http', or 'sysauth_https'
    final setCookies = response.headers.map['set-cookie'];
    if (setCookies != null && setCookies.isNotEmpty) {
      for (final rawHeader in setCookies) {
        final parts = rawHeader.split(';');
        for (final part in parts) {
          final trimmed = part.trim();
          final eqIdx = trimmed.indexOf('=');
          if (eqIdx != -1) {
            final key = trimmed.substring(0, eqIdx).trim().toLowerCase();
            var val = trimmed.substring(eqIdx + 1).trim();

            if (val.startsWith('"') && val.endsWith('"') && val.length >= 2) {
              val = val.substring(1, val.length - 1).trim();
            }

            if ((key == 'sysauth' ||
                    key == 'sysauth_http' ||
                    key == 'sysauth_https') &&
                val.isNotEmpty &&
                val != 'deleted' &&
                val != 'expired' &&
                val != 'null') {
              return val;
            }
          }
        }
      }
    }

    // 2. Location header (or realUri) containing stok=<value> via strict regex
    final location = response.headers.value('location');
    if (location != null) {
      final match = RegExp(r'stok=([a-zA-Z0-9_-]+)').firstMatch(location);
      if (match != null && match.group(1) != null) {
        final stokVal = match.group(1)!;
        if (stokVal.isNotEmpty && stokVal.length >= 16) {
          return stokVal;
        }
      }
    }

    final realUriStr = response.realUri.toString();
    final uriMatch = RegExp(r'stok=([a-zA-Z0-9_-]+)').firstMatch(realUriStr);
    if (uriMatch != null && uriMatch.group(1) != null) {
      final stokVal = uriMatch.group(1)!;
      if (stokVal.isNotEmpty && stokVal.length >= 16) {
        return stokVal;
      }
    }

    // 3. Response body field stok / result / ubus_rpc_session
    if (response.data != null) {
      final dynamic data = _decodeJsonIfString(response.data);
      if (data is Map) {
        if (data['stok'] != null && data['stok'].toString().trim().isNotEmpty) {
          return data['stok'].toString().trim();
        }
        if (data['result'] is String &&
            (data['result'] as String).trim().isNotEmpty) {
          return (data['result'] as String).trim();
        }
        final ubusSid = _extractUbusRpcSessionFromDecoded(data);
        if (ubusSid != null) {
          return ubusSid;
        }
      }
    }

    return null;
  }

  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
    return await callWithContext(
      ipAddress,
      sysauth,
      useHttps,
      object: object,
      method: method,
      params: params,
    );
  }

  // Simplified call method for reviewer mode
  @override
  Future<dynamic> callSimple(
    String object,
    String method,
    Map<String, dynamic> params,
  ) async {
    // Use default values for ipAddress, sysauth, and useHttps
    // This is primarily for mock/testing scenarios
    return await call(
      'localhost', // Default IP address
      '', // Default sysauth (empty for mock scenarios)
      false, // Default to HTTP
      object: object,
      method: method,
      params: params,
    );
  }

  Future<dynamic> callWithContext(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
    bool isRetry = false,
  }) => _callWithContextInternal(
    ipAddress,
    sysauth,
    useHttps,
    object: object,
    method: method,
    params: params,
    isRetry: isRetry,
  );

  Future<dynamic> callWithTimeout(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
    required Duration receiveTimeout,
    bool isRetry = false,
  }) => _callWithContextInternal(
    ipAddress,
    sysauth,
    useHttps,
    object: object,
    method: method,
    params: params,
    receiveTimeout: receiveTimeout,
    isRetry: isRetry,
  );

  Future<dynamic> _callWithContextInternal(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
    Duration? receiveTimeout,
    bool isRetry = false,
    bool bypassConcurrencyLimit = false,
  }) async {
    final client = _createHttpClient(useHttps, ipAddress);
    final rpcPayload = {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'call',
      'params': [sysauth, object, method, params ?? {}],
    };

    final hostKey = _endpointCacheKey(ipAddress, useHttps);
    final outcome = await _runWithHostSlot<_RpcTransportOutcome>(hostKey, () async {
      // Read preferred endpoint inside the slot so queued requests benefit
      // immediately from any earlier /ubus -> /cgi-bin/luci/admin/ubus fallback.
      final endpoints = _orderedUbusEndpoints(ipAddress, useHttps);
      bool sawDefaultFailure = false;

      for (int i = 0; i < endpoints.length; i++) {
        final endpointPath = endpoints[i];
        final url = _buildUrl(ipAddress, useHttps, endpointPath);

        try {
          final response = await client.post(
            url.toString(),
            data: jsonEncode(rpcPayload),
            options: Options(
              headers: {
                'Content-Type': 'application/json',
                if (sysauth.isNotEmpty)
                  'Cookie':
                      'sysauth=$sysauth; sysauth_http=$sysauth; sysauth_https=$sysauth',
              },
              receiveTimeout: receiveTimeout,
              responseDecoder: (responseBytes, options, responseBody) {
                return utf8.decode(responseBytes, allowMalformed: true);
              },
              validateStatus: (status) => status != null && status < 500,
            ),
          );

          if (response.statusCode == 200) {
            final decoded = await _decodeJsonIfStringAsync(response.data);
            if (response.data is String && identical(decoded, response.data)) {
              _recordEndpointFailure(ipAddress, useHttps, endpointPath);
              if (endpointPath == _defaultUbusEndpoint) {
                sawDefaultFailure = true;
              }
              if (i < endpoints.length - 1) {
                continue;
              }
              throw const FormatException('Unexpected non-JSON RPC response');
            }

            _recordEndpointSuccess(
              ipAddress,
              useHttps,
              endpointPath,
              fallbackFromDefault: sawDefaultFailure,
            );

            bool isAuthError = false;
            if (decoded is Map && decoded['error'] != null) {
              final err = decoded['error'];
              final errCode = err is Map ? err['code'] : null;
              final errMsg =
                  (err is Map ? err['message'] : err)
                      ?.toString()
                      .toLowerCase() ??
                  '';
              if (errCode == -32002 ||
                  errCode == 6 ||
                  errMsg.contains('access denied')) {
                isAuthError = true;
              }
            } else if (decoded is Map && decoded['result'] is List) {
              final resList = decoded['result'] as List;
              if (resList.isNotEmpty &&
                  resList.length == 1 &&
                  resList[0] == 6) {
                isAuthError = true;
              }
            }

            if (isAuthError &&
                !isRetry &&
                onSessionRenew != null &&
                sysauth.isNotEmpty) {
              return _RpcTransportOutcome(
                needsSessionRenewal: true,
                result: decoded is Map ? decoded['result'] : null,
                rawError: decoded is Map ? decoded['error'] : null,
              );
            }

            if (decoded is Map && decoded['error'] != null) {
              throw Exception('RPC error: ${decoded['error']['message']}');
            }
            // Return in LuCI RPC format: [status, data]
            final result = decoded is Map ? decoded['result'] : null;
            if (result is List && result.isNotEmpty) {
              return _RpcTransportOutcome(result: result);
            } else {
              return _RpcTransportOutcome(result: [0, result]);
            }
          } else if ((response.statusCode == 401 ||
                  response.statusCode == 403) &&
              !isRetry &&
              onSessionRenew != null &&
              sysauth.isNotEmpty) {
            _recordEndpointSuccess(
              ipAddress,
              useHttps,
              endpointPath,
              fallbackFromDefault: sawDefaultFailure,
            );
            return _RpcTransportOutcome(
              needsSessionRenewal: true,
              renewalHttpStatus: response.statusCode,
            );
          } else if (response.statusCode == 404 || response.statusCode == 405) {
            _recordEndpointFailure(ipAddress, useHttps, endpointPath);
            if (endpointPath == _defaultUbusEndpoint) {
              sawDefaultFailure = true;
            }
            if (i < endpoints.length - 1) {
              // Fallback to next endpoint
              continue;
            }
            throw Exception('Failed to call RPC: HTTP ${response.statusCode}');
          } else {
            throw Exception('Failed to call RPC: HTTP ${response.statusCode}');
          }
        } on DioException catch (e, stack) {
          if (e.type == DioExceptionType.connectionError) {
            _recordEndpointFailure(ipAddress, useHttps, endpointPath);
            if (endpointPath == _defaultUbusEndpoint) {
              sawDefaultFailure = true;
            }
          }
          if (i < endpoints.length - 1) {
            continue;
          }
          Logger.exception('API call failed', e, stack);
          rethrow;
        }
      }

      throw Exception('Failed to reach RPC endpoint');
    }, bypassLimit: bypassConcurrencyLimit);

    if (outcome.needsSessionRenewal) {
      final statusDesc = outcome.renewalHttpStatus != null
          ? 'HTTP ${outcome.renewalHttpStatus}'
          : 'expired session';
      Logger.info(
        'Detected $statusDesc on RPC $object.$method. Attempting transparent renewal...',
      );
      try {
        final newToken = await _performSessionRenewal(ipAddress, useHttps);
        if (newToken != null && newToken.isNotEmpty) {
          Logger.info(
            'Transparent session renewal succeeded. Retrying RPC $object.$method...',
          );
          return await _callWithContextInternal(
            ipAddress,
            newToken,
            useHttps,
            object: object,
            method: method,
            params: params,
            receiveTimeout: receiveTimeout,
            isRetry: true,
            bypassConcurrencyLimit: bypassConcurrencyLimit,
          );
        }
      } catch (reauthErr) {
        Logger.warning('Transparent session renewal failed: $reauthErr');
      }

      if (outcome.renewalHttpStatus != null) {
        throw Exception(
          'Failed to call RPC: HTTP ${outcome.renewalHttpStatus}',
        );
      }
      if (outcome.rawError != null) {
        throw Exception('RPC error: ${outcome.rawError['message']}');
      }
      final result = outcome.result;
      if (result is List && result.isNotEmpty) {
        return result;
      } else {
        return [0, result];
      }
    }

    return outcome.result;
  }

  /// Returns whether lightweight JSON-RPC micro-batching is safe for [ipAddress].
  ///
  /// Automatically disables batching for:
  /// - Hosts where a previous batch failed/timed out/rejected array payloads
  /// - OpenWrt 18.06/19.07 CGI bridge endpoints (`/cgi-bin/luci/admin/ubus`)
  /// - Embedded routers reporting `< 128 MB` total RAM
  bool supportsSafeBatching(
    String ipAddress,
    bool useHttps, {
    int? totalMemoryBytes,
  }) {
    if (runtimeType != RealApiService) {
      return false;
    }
    final hostKey = _endpointCacheKey(ipAddress, useHttps);
    if (_hostsDisallowingBatch.contains(hostKey)) {
      return false;
    }
    if (_preferredUbusEndpoint[hostKey] == _luciUbusEndpoint) {
      return false;
    }
    if (totalMemoryBytes != null &&
        totalMemoryBytes > 0 &&
        totalMemoryBytes < minSafeBatchRamBytes) {
      return false;
    }
    return true;
  }

  @visibleForTesting
  bool isBatchingDisabledForHostForTesting(String ipAddress, bool useHttps) =>
      _hostsDisallowingBatch.contains(_endpointCacheKey(ipAddress, useHttps));

  @visibleForTesting
  void clearBatchFallbackForTesting() => _hostsDisallowingBatch.clear();

  /// Executes read-only lightweight RPCs in serialized micro-batches (<= [maxSafeBatchSize])
  /// with sticky per-host fallback to single sequential calls on any transport or schema error.
  Future<List<RpcBatchItemOutcome>> callBatchWithContext(
    String ipAddress,
    String sysauth,
    bool useHttps,
    List<RpcBatchItem> calls, {
    int maxBatchSize = maxSafeBatchSize,
    int? totalMemoryBytes,
    Duration? receiveTimeout,
    bool isRetry = false,
  }) async {
    if (calls.isEmpty) return const [];

    final chunkLimit = maxBatchSize.clamp(1, maxSafeBatchSize);
    final hostKey = _endpointCacheKey(ipAddress, useHttps);
    final results = <RpcBatchItemOutcome>[];

    Future<List<RpcBatchItemOutcome>> replayChunkSequentially(
      List<RpcBatchItem> chunk, {
      required String token,
      required bool retryFlag,
    }) async {
      final seqResults = <RpcBatchItemOutcome>[];
      for (final item in chunk) {
        try {
          final data = (runtimeType == RealApiService && receiveTimeout != null)
              ? await _callWithContextInternal(
                  ipAddress,
                  token,
                  useHttps,
                  object: item.object,
                  method: item.method,
                  params: item.params,
                  receiveTimeout: receiveTimeout,
                  isRetry: retryFlag,
                )
              : await callWithContext(
                  ipAddress,
                  token,
                  useHttps,
                  object: item.object,
                  method: item.method,
                  params: item.params,
                  isRetry: retryFlag,
                );
          seqResults.add((data: data, error: null));
        } catch (e) {
          seqResults.add((data: null, error: e));
        }
      }
      return seqResults;
    }

    for (int offset = 0; offset < calls.length; offset += chunkLimit) {
      if (offset > 0) {
        await Future<void>.delayed(_interBatchYield);
      }
      final end = (offset + chunkLimit) > calls.length
          ? calls.length
          : (offset + chunkLimit);
      final chunk = calls.sublist(offset, end);

      if (!supportsSafeBatching(
            ipAddress,
            useHttps,
            totalMemoryBytes: totalMemoryBytes,
          ) ||
          chunk.length == 1) {
        results.addAll(
          await replayChunkSequentially(
            chunk,
            token: sysauth,
            retryFlag: isRetry,
          ),
        );
        continue;
      }

      final client = _createHttpClient(useHttps, ipAddress);
      final batchPayload = [
        for (int idx = 0; idx < chunk.length; idx++)
          {
            'jsonrpc': '2.0',
            'id': idx,
            'method': 'call',
            'params': [
              sysauth,
              chunk[idx].object,
              chunk[idx].method,
              chunk[idx].params ?? {},
            ],
          },
      ];

      final outcome = await _runWithHostSlot<_BatchChunkTransportOutcome>(
        hostKey,
        () async {
          final endpoints = _orderedUbusEndpoints(ipAddress, useHttps);
          bool sawDefaultFailure = false;

          for (int i = 0; i < endpoints.length; i++) {
            final endpointPath = endpoints[i];
            if (endpointPath == _luciUbusEndpoint) {
              // Avoid sending JSON-RPC array batches through legacy CGI wrapper
              return const _BatchChunkTransportOutcome(
                fallbackSequential: true,
              );
            }
            final url = _buildUrl(ipAddress, useHttps, endpointPath);
            try {
              final response = await client.post(
                url.toString(),
                data: jsonEncode(batchPayload),
                options: Options(
                  headers: {
                    'Content-Type': 'application/json',
                    if (sysauth.isNotEmpty)
                      'Cookie':
                          'sysauth=$sysauth; sysauth_http=$sysauth; sysauth_https=$sysauth',
                  },
                  receiveTimeout: receiveTimeout,
                  responseDecoder: (responseBytes, options, responseBody) =>
                      utf8.decode(responseBytes, allowMalformed: true),
                  validateStatus: (status) => status != null && status < 500,
                ),
              );

              if (response.statusCode == 200) {
                final decoded = await _decodeJsonIfStringAsync(response.data);
                if (response.data is String &&
                    identical(decoded, response.data)) {
                  _recordEndpointFailure(ipAddress, useHttps, endpointPath);
                  if (endpointPath == _defaultUbusEndpoint) {
                    sawDefaultFailure = true;
                  }
                  if (i < endpoints.length - 1) {
                    continue;
                  }
                  return const _BatchChunkTransportOutcome(
                    fallbackSequential: true,
                  );
                }

                if (decoded is Map) {
                  if (_isInvalidUbusLoginResponse(decoded) &&
                      !isRetry &&
                      onSessionRenew != null &&
                      sysauth.isNotEmpty) {
                    _recordEndpointSuccess(
                      ipAddress,
                      useHttps,
                      endpointPath,
                      fallbackFromDefault: sawDefaultFailure,
                    );
                    return const _BatchChunkTransportOutcome(
                      needsSessionRenewal: true,
                    );
                  }
                  return const _BatchChunkTransportOutcome(
                    fallbackSequential: true,
                  );
                }

                if (decoded is! List || decoded.length != chunk.length) {
                  return const _BatchChunkTransportOutcome(
                    fallbackSequential: true,
                  );
                }

                final byId = <int, Map>{};
                bool validStructure = true;
                for (final entry in decoded) {
                  if (entry is! Map) {
                    validStructure = false;
                    break;
                  }
                  final rawId = entry['id'];
                  final id = rawId is int
                      ? rawId
                      : int.tryParse(rawId?.toString() ?? '');
                  if (id == null || id < 0 || id >= chunk.length) {
                    validStructure = false;
                    break;
                  }
                  byId[id] = entry;
                }
                if (!validStructure || byId.length != chunk.length) {
                  return const _BatchChunkTransportOutcome(
                    fallbackSequential: true,
                  );
                }

                _recordEndpointSuccess(
                  ipAddress,
                  useHttps,
                  endpointPath,
                  fallbackFromDefault: sawDefaultFailure,
                );

                int authErrorCount = 0;
                final parsedItems = List<RpcBatchItemOutcome>.filled(
                  chunk.length,
                  const (data: null, error: null),
                );
                for (int idx = 0; idx < chunk.length; idx++) {
                  final entry = byId[idx]!;
                  final err = entry['error'];
                  if (err != null) {
                    final errCode = err is Map ? err['code'] : null;
                    final errMsg =
                        (err is Map ? err['message'] : err)?.toString() ??
                        err.toString();
                    final lowerMsg = errMsg.toLowerCase();
                    if (errCode == -32002 ||
                        errCode == 6 ||
                        lowerMsg.contains('access denied')) {
                      authErrorCount++;
                    }
                    parsedItems[idx] = (
                      data: null,
                      error: Exception('RPC error: $errMsg'),
                    );
                    continue;
                  }
                  final res = entry['result'];
                  if (res is List && res.isNotEmpty) {
                    if (res.length == 1 && res[0] == 6) {
                      authErrorCount++;
                    }
                    parsedItems[idx] = (data: res, error: null);
                  } else {
                    parsedItems[idx] = (data: [0, res], error: null);
                  }
                }

                // Trigger session renewal only when the whole batch failed authentication;
                // mixed batches preserve per-item ACL isolation cleanly.
                if (authErrorCount == chunk.length &&
                    !isRetry &&
                    onSessionRenew != null &&
                    sysauth.isNotEmpty) {
                  return const _BatchChunkTransportOutcome(
                    needsSessionRenewal: true,
                  );
                }

                return _BatchChunkTransportOutcome(items: parsedItems);
              } else if ((response.statusCode == 401 ||
                      response.statusCode == 403) &&
                  !isRetry &&
                  onSessionRenew != null &&
                  sysauth.isNotEmpty) {
                _recordEndpointSuccess(
                  ipAddress,
                  useHttps,
                  endpointPath,
                  fallbackFromDefault: sawDefaultFailure,
                );
                return const _BatchChunkTransportOutcome(
                  needsSessionRenewal: true,
                );
              } else if ((response.statusCode == 404 ||
                      response.statusCode == 405) &&
                  i < endpoints.length - 1) {
                _recordEndpointFailure(ipAddress, useHttps, endpointPath);
                if (endpointPath == _defaultUbusEndpoint) {
                  sawDefaultFailure = true;
                }
                continue;
              } else {
                return const _BatchChunkTransportOutcome(
                  fallbackSequential: true,
                );
              }
            } on DioException catch (e) {
              if (e.type == DioExceptionType.connectionError &&
                  endpointPath == _defaultUbusEndpoint &&
                  i < endpoints.length - 1) {
                _recordEndpointFailure(ipAddress, useHttps, endpointPath);
                sawDefaultFailure = true;
                continue;
              }
              return const _BatchChunkTransportOutcome(
                fallbackSequential: true,
              );
            } catch (_) {
              return const _BatchChunkTransportOutcome(
                fallbackSequential: true,
              );
            }
          }
          return const _BatchChunkTransportOutcome(fallbackSequential: true);
        },
      );

      if (outcome.needsSessionRenewal) {
        try {
          final newToken = await _performSessionRenewal(ipAddress, useHttps);
          if (newToken != null && newToken.isNotEmpty) {
            final retriedChunk = await callBatchWithContext(
              ipAddress,
              newToken,
              useHttps,
              chunk,
              maxBatchSize: chunkLimit,
              totalMemoryBytes: totalMemoryBytes,
              receiveTimeout: receiveTimeout,
              isRetry: true,
            );
            results.addAll(retriedChunk);
            continue;
          }
        } catch (reauthErr) {
          Logger.warning(
            'Batch transparent session renewal failed: $reauthErr',
          );
        }
      }

      if (outcome.fallbackSequential || outcome.items == null) {
        _hostsDisallowingBatch.add(hostKey);
        results.addAll(
          await replayChunkSequentially(
            chunk,
            token: sysauth,
            retryFlag: isRetry,
          ),
        );
      } else {
        results.addAll(outcome.items!);
      }
    }

    return results;
  }

  /// Discovers available ubus object namespaces matching an optional pattern via JSON-RPC list method.
  Future<List<String>> listUbusObjects(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    String? pattern,
  }) async {
    final client = _createHttpClient(useHttps, ipAddress);
    final rpcPayload = {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'list',
      'params': (pattern != null && pattern.isNotEmpty)
          ? [sysauth, pattern]
          : [sysauth, '*'],
    };

    final hostKey = _endpointCacheKey(ipAddress, useHttps);
    return await _runWithHostSlot<List<String>>(hostKey, () async {
      final endpoints = _orderedUbusEndpoints(ipAddress, useHttps);
      bool sawDefaultFailure = false;

      for (int i = 0; i < endpoints.length; i++) {
        final endpointPath = endpoints[i];
        final url = _buildUrl(ipAddress, useHttps, endpointPath);

        try {
          final response = await client.post(
            url.toString(),
            data: jsonEncode(rpcPayload),
            options: Options(
              headers: {
                'Content-Type': 'application/json',
                if (sysauth.isNotEmpty)
                  'Cookie':
                      'sysauth=$sysauth; sysauth_http=$sysauth; sysauth_https=$sysauth',
              },
              responseDecoder: (responseBytes, options, responseBody) =>
                  utf8.decode(responseBytes, allowMalformed: true),
              validateStatus: (status) => status != null && status < 500,
            ),
          );

          if (response.statusCode == 200) {
            final decoded = await _decodeJsonIfStringAsync(response.data);
            if (decoded is Map && decoded['result'] != null) {
              _recordEndpointSuccess(
                ipAddress,
                useHttps,
                endpointPath,
                fallbackFromDefault: sawDefaultFailure,
              );
              final res = decoded['result'];
              if (res is Map) {
                return res.keys.map((k) => k.toString()).toList();
              } else if (res is List) {
                return res.map((k) => k.toString()).toList();
              }
            }
          } else if (response.statusCode == 404 || response.statusCode == 405) {
            _recordEndpointFailure(ipAddress, useHttps, endpointPath);
            if (endpointPath == _defaultUbusEndpoint) {
              sawDefaultFailure = true;
            }
          }
        } on DioException catch (e) {
          if (e.type == DioExceptionType.connectionError) {
            _recordEndpointFailure(ipAddress, useHttps, endpointPath);
            if (endpointPath == _defaultUbusEndpoint) {
              sawDefaultFailure = true;
            }
          }
          Logger.warning('listUbusObjects error on $endpointPath: $e');
        } catch (e) {
          Logger.warning('listUbusObjects error on $endpointPath: $e');
        }
      }
      return [];
    });
  }

  @override
  Future<bool> reboot(String ipAddress, String sysauth, bool useHttps) async {
    return await rebootWithContext(ipAddress, sysauth, useHttps);
  }

  Future<bool> rebootWithContext(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      final result = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'system',
        method: 'reboot',
      );
      // Handle LuCI RPC format: [status, data] - successful reboot returns [0, ...]
      if (result is List && result.isNotEmpty && result[0] == 0) {
        Logger.info('Router reboot initiated successfully');
        return true;
      }
      Logger.warning('Router reboot call returned unexpected result: $result');
      return false;
    } catch (e, stack) {
      Logger.exception('Router reboot failed', e, stack);
      return false;
    }
  }

  @override
  Future<Map<String, Set<String>>> fetchAssociatedStations() async {
    // This method is mainly used by the mock service
    // For real implementation, individual interface queries via fetchAssociatedStationsWithContext should be used
    // The app_state.dart should call fetchAllAssociatedWirelessMacsWithContext instead
    throw UnimplementedError(
      'Use fetchAllAssociatedWirelessMacsWithContext for real implementation',
    );
  }

  /// Fetches all associated wireless MAC addresses from all wireless interfaces for real API
  /// Fetches all associated wireless stations with full traffic and PHY details from all wireless interfaces
  @override
  Future<Map<String, List<Map<String, dynamic>>>>
  fetchAllAssociatedWirelessStationsWithDetailsContext({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
  }) async {
    final result = <String, List<Map<String, dynamic>>>{};
    final discoveredIfaces = <String, String>{}; // ifname -> ssid/label

    try {
      // 1. Try getWirelessDevices via luci-rpc
      final wirelessResult = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'luci-rpc',
        method: 'getWirelessDevices',
      );

      if (wirelessResult is List &&
          wirelessResult.length > 1 &&
          wirelessResult[0] == 0) {
        final wirelessData = wirelessResult[1] as Map<String, dynamic>?;
        if (wirelessData != null) {
          for (final entry in wirelessData.entries) {
            final radioData = entry.value as Map<String, dynamic>?;
            if (radioData == null || radioData['interfaces'] == null) continue;

            final rawIfaces = radioData['interfaces'];
            final interfaces = rawIfaces is List
                ? rawIfaces
                : (rawIfaces is Map ? rawIfaces.values.toList() : null);
            if (interfaces == null) continue;

            for (final iface in interfaces) {
              if (iface is Map<String, dynamic>) {
                final ifname = iface['ifname']?.toString();
                final ssid =
                    iface['config']?['ssid']?.toString() ??
                    iface['iwinfo']?['ssid']?.toString() ??
                    iface['ssid']?.toString() ??
                    ifname;
                if (ifname != null && ifname.isNotEmpty) {
                  discoveredIfaces[ifname] = ssid ?? ifname;
                }
              }
            }
          }
        }
      }
    } catch (_) {}

    // 2. Query UCI wireless configuration directly for VAP interface names & maclists
    try {
      final uciRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'wireless'},
      );
      if (uciRes is List && uciRes.length > 1 && uciRes[0] == 0) {
        final values =
            (uciRes[1] as Map<String, dynamic>?)?['values']
                as Map<String, dynamic>?;
        if (values != null) {
          for (final section in values.values) {
            if (section is Map<String, dynamic> &&
                section['.type'] == 'wifi-iface') {
              final ifname = section['ifname']?.toString();
              final ssid = section['ssid']?.toString() ?? ifname;
              if (ifname != null && ifname.isNotEmpty && ssid != null) {
                discoveredIfaces[ifname] = ssid;
              }
            }
          }
        }
      }
    } catch (_) {}

    // 3. Command/ubus fallback to find interface names if none found
    if (discoveredIfaces.isEmpty) {
      try {
        final resIwDev = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: fileExecParams('iw', ['dev']),
        );
        if (resIwDev is List && resIwDev.length > 1 && resIwDev[0] == 0) {
          final data = resIwDev[1] as Map<String, dynamic>?;
          final stdout = data?['stdout']?.toString() ?? '';
          String? currentIface;
          for (final line in stdout.split('\n')) {
            final trimmed = line.trim();
            if (trimmed.startsWith('Interface ')) {
              currentIface = trimmed.substring(10).trim();
              discoveredIfaces[currentIface] = currentIface;
            } else if (trimmed.startsWith('ssid ') && currentIface != null) {
              final ssid = trimmed.substring(5).trim();
              discoveredIfaces[currentIface] = ssid;
            }
          }
        }
      } catch (_) {}
    }

    if (discoveredIfaces.isEmpty) {
      discoveredIfaces['wlan0'] = 'wlan0';
      discoveredIfaces['wlan1'] = 'wlan1';
      discoveredIfaces['phy0-ap0'] = 'phy0-ap0';
      discoveredIfaces['phy1-ap0'] = 'phy1-ap0';
    }

    // 4. For every discovered interface, fetch associated station details
    for (final entry in discoveredIfaces.entries) {
      final ifname = entry.key;
      final label = entry.value;

      final stations = await fetchAssociatedStationsDetailsWithContext(
        ipAddress: ipAddress,
        sysauth: sysauth,
        useHttps: useHttps,
        interface: ifname,
      );

      if (stations.isNotEmpty) {
        final mapKey = '$ifname|$label';
        result[mapKey] = (result[mapKey] ?? [])..addAll(stations);
      }
    }

    return result;
  }

  /// Fetches all associated wireless MAC addresses from all wireless interfaces for real API
  @override
  Future<Map<String, Set<String>>> fetchAllAssociatedWirelessMacsWithContext({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
  }) async {
    final detailsMap =
        await fetchAllAssociatedWirelessStationsWithDetailsContext(
          ipAddress: ipAddress,
          sysauth: sysauth,
          useHttps: useHttps,
        );
    final result = <String, Set<String>>{};
    detailsMap.forEach((key, list) {
      final macs = <String>{};
      for (final s in list) {
        final m = s['mac']?.toString();
        if (m != null && m.isNotEmpty) {
          macs.add(m.toUpperCase().replaceAll('-', ':'));
        }
      }
      if (macs.isNotEmpty) {
        result[key] = macs;
      }
    });
    return result;
  }

  /// Fetches associated stations with full traffic & PHY details for a given wireless interface
  Future<List<Map<String, dynamic>>> fetchAssociatedStationsDetailsWithContext({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String interface,
  }) async {
    final stationsMap = <String, Map<String, dynamic>>{};

    try {
      // 1. Try iwinfo assoclist
      final resultIw = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'iwinfo',
        method: 'assoclist',
        params: {'device': interface},
      );
      if (resultIw is List && resultIw.length > 1 && resultIw[0] == 0) {
        final data = resultIw[1];
        if (data is Map && data['results'] is List) {
          for (final entry in (data['results'] as List)) {
            if (entry is Map) {
              final map = Map<String, dynamic>.from(entry);
              final mac = map['mac']?.toString();
              if (mac != null && mac.isNotEmpty) {
                final normMac = mac.toUpperCase().replaceAll('-', ':');
                map['mac'] = normMac;
                stationsMap[normMac] = map;
              }
            }
          }
        }
      }
    } catch (_) {}

    try {
      // 2. Try hostapd.<interface> get_clients
      final resultHostapd = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'hostapd.$interface',
        method: 'get_clients',
        params: {},
      );
      if (resultHostapd is List &&
          resultHostapd.length > 1 &&
          resultHostapd[0] == 0) {
        final data = resultHostapd[1];
        if (data is Map && data['clients'] is Map) {
          final clientsMap = data['clients'] as Map<String, dynamic>;
          for (final entry in clientsMap.entries) {
            final normMac = entry.key.toUpperCase().replaceAll('-', ':');
            final clientMap = entry.value is Map
                ? Map<String, dynamic>.from(entry.value as Map)
                : <String, dynamic>{};
            clientMap['mac'] = normMac;

            final existing = stationsMap[normMac];
            if (existing != null) {
              // Deep-merge: preserve iwinfo's rx/tx/thr/connected_time, but add hostapd's fields
              clientMap.forEach((k, v) {
                if (v != null) {
                  if (existing[k] == null) {
                    existing[k] = v;
                  } else if (existing[k] is Map && v is Map) {
                    existing[k] = {...(existing[k] as Map), ...v};
                  }
                }
              });
            } else {
              stationsMap[normMac] = clientMap;
            }
          }
        }
      }
    } catch (_) {}

    if (stationsMap.isEmpty) {
      try {
        // 3. Command execution fallback (iwinfo <iface> assoclist or iw dev <iface> station dump)
        final resExec1 = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: fileExecParams('iwinfo', [interface, 'assoclist']),
        );
        if (resExec1 is List && resExec1.length > 1 && resExec1[0] == 0) {
          final data = resExec1[1] as Map<String, dynamic>?;
          final stdout = data?['stdout']?.toString() ?? '';
          final macRegex = RegExp(r'([0-9a-fA-F]{2}(?::[0-9a-fA-F]{2}){5})');
          for (final m in macRegex.allMatches(stdout)) {
            final macStr = m.group(0);
            if (macStr != null) {
              final normMac = macStr.toUpperCase().replaceAll('-', ':');
              stationsMap[normMac] = {'mac': normMac};
            }
          }
        }

        if (stationsMap.isEmpty) {
          final resExec2 = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'file',
            method: 'exec',
            params: fileExecParams('iw', ['dev', interface, 'station', 'dump']),
          );
          if (resExec2 is List && resExec2.length > 1 && resExec2[0] == 0) {
            final data = resExec2[1] as Map<String, dynamic>?;
            final stdout = data?['stdout']?.toString() ?? '';
            final macRegex = RegExp(r'([0-9a-fA-F]{2}(?::[0-9a-fA-F]{2}){5})');
            for (final m in macRegex.allMatches(stdout)) {
              final macStr = m.group(0);
              if (macStr != null) {
                final normMac = macStr.toUpperCase().replaceAll('-', ':');
                stationsMap[normMac] = {'mac': normMac};
              }
            }
          }
        }
      } catch (_) {}
    }

    return stationsMap.values.toList();
  }

  /// Fetches associated stations (wireless client MACs) for a given wireless interface (e.g., phy0-ap0, wlan0)
  @override
  Future<List<String>> fetchAssociatedStationsWithContext({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String interface,
  }) async {
    final details = await fetchAssociatedStationsDetailsWithContext(
      ipAddress: ipAddress,
      sysauth: sysauth,
      useHttps: useHttps,
      interface: interface,
    );
    final set = <String>{};
    for (final d in details) {
      final m = d['mac']?.toString();
      if (m != null && m.isNotEmpty) {
        set.add(m);
      }
    }
    return set.toList();
  }

  /// Fetches Host Hints dictionary from luci-rpc and UCI dhcp static host leases
  @override
  Future<Map<String, Map<String, dynamic>>> fetchHostHintsWithContext({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
  }) async {
    final hints = <String, Map<String, dynamic>>{};

    // 1. Fetch static DHCP host leases directly from UCI (dhcp)
    try {
      final uciRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'dhcp', 'type': 'host'},
      );
      if (uciRes is List && uciRes.length > 1 && uciRes[0] == 0) {
        final rawData = uciRes[1];
        Map<String, dynamic>? values;
        if (rawData is Map<String, dynamic>) {
          if (rawData['values'] is Map<String, dynamic>) {
            values = rawData['values'] as Map<String, dynamic>;
          } else {
            values = rawData;
          }
        }
        if (values != null) {
          values.forEach((_, sec) {
            if (sec is Map<String, dynamic>) {
              final rawName =
                  sec['name']?.toString() ??
                  sec['hostname']?.toString() ??
                  sec['comment']?.toString() ??
                  sec['description']?.toString();
              final rawMac = sec['mac'];
              if (rawName != null && rawName.isNotEmpty && rawMac != null) {
                final macList = <String>[];
                if (rawMac is List) {
                  macList.addAll(rawMac.map((e) => e.toString()));
                } else if (rawMac is String) {
                  macList.addAll(rawMac.split(RegExp(r'\s+')));
                }
                for (final mac in macList) {
                  final normMac = mac
                      .toUpperCase()
                      .replaceAll('-', ':')
                      .split(':')
                      .map((b) => b.length == 1 ? '0$b' : b)
                      .join(':');
                  if (normMac.isNotEmpty) {
                    hints[normMac] = {
                      'name': rawName,
                      'staticLeaseName': rawName,
                      'ipaddrs': sec['ip'] != null
                          ? [sec['ip'].toString()]
                          : [],
                      'staticLeaseIp': sec['ip']?.toString(),
                      'isStaticLease': true,
                    };
                  }
                }
              }
            }
          });
        }
      }
    } catch (_) {}

    // 2. Fetch getHostHints from luci-rpc (merges /etc/hosts, ethers, and active leases)
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'luci-rpc',
        method: 'getHostHints',
        params: {},
      );
      if (res is List && res.length > 1 && res[0] == 0) {
        final data = res[1];
        if (data is Map<String, dynamic>) {
          data.forEach((mac, info) {
            if (info is Map<String, dynamic>) {
              final normMac = mac
                  .trim()
                  .toUpperCase()
                  .replaceAll('-', ':')
                  .split(':')
                  .map((b) => b.length == 1 ? '0$b' : b)
                  .join(':');
              var name = info['name']?.toString();
              if (name != null && name.isNotEmpty && name != '*') {
                if (name.endsWith('.lan')) {
                  name = name.substring(0, name.length - 4);
                } else if (name.endsWith('.local')) {
                  name = name.substring(0, name.length - 6);
                }
              }
              final existing = hints[normMac];
              final newIps = info['ipaddrs'] as List?;
              final newV6Ips = info['ip6addrs'] as List?;
              if (existing == null) {
                hints[normMac] = {
                  'name': name ?? '',
                  'ipaddrs': newIps ?? [],
                  'ip6addrs': newV6Ips ?? [],
                  'isStaticLease': false,
                };
              } else {
                // Keep static lease info if set from UCI in step 1, otherwise update missing dynamic fields
                if (existing['name'] == null ||
                    existing['name'].toString().isEmpty) {
                  existing['name'] = name ?? '';
                }
                if (newIps != null && newIps.isNotEmpty) {
                  existing['ipaddrs'] = newIps;
                }
                if (newV6Ips != null && newV6Ips.isNotEmpty) {
                  existing['ip6addrs'] = newV6Ips;
                }
              }
            }
          });
        }
      }
    } catch (_) {}
    return hints;
  }

  @override
  Future<Map<String, dynamic>?> fetchWireGuardPeers({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String interface,
  }) async {
    return await fetchWireGuardPeersWithContext(
      ipAddress: ipAddress,
      sysauth: sysauth,
      useHttps: useHttps,
      interface: interface,
    );
  }

  /// Fetches WireGuard peer information for a given interface
  /// If interface is empty, returns data for all WireGuard interfaces
  Future<Map<String, dynamic>?> fetchWireGuardPeersWithContext({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String interface,
  }) async {
    try {
      // Use the correct luci.wireguard.getWgInstances method
      final result = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'luci.wireguard',
        method: 'getWgInstances',
        params: {},
      );

      // Handle LuCI RPC format: [status, data]
      if (result is List && result.length > 1 && result[0] == 0) {
        final data = result[1] as Map<String, dynamic>?;
        if (data != null) {
          return _parseWireGuardFromInstances(data, interface);
        }
      }

      return null;
    } catch (e, stack) {
      Logger.exception('Failed to fetch WireGuard peers', e, stack);
      return null;
    }
  }

  Map<String, dynamic>? _parseWireGuardFromInstances(
    Map<String, dynamic> data,
    String targetInterface,
  ) {
    final wireguardData = <String, dynamic>{};

    data.forEach((key, value) {
      if (value is Map<String, dynamic>) {
        // Look for peers in the interface data
        final peers = <String, dynamic>{};

        // The structure might have peers in different formats
        final rawPeers = value['peers'];
        if (rawPeers is List) {
          for (final peer in rawPeers) {
            if (peer is Map<String, dynamic>) {
              final publicKey = peer['public_key'] as String?;
              if (publicKey != null) {
                peers[publicKey] = {
                  'public_key': publicKey,
                  'endpoint': peer['endpoint'] ?? 'N/A',
                  'last_handshake':
                      int.tryParse(
                        peer['latest_handshake']?.toString() ?? '0',
                      ) ??
                      0,
                  'rx_bytes': peer['rx_bytes'] ?? 0,
                  'tx_bytes': peer['tx_bytes'] ?? 0,
                  'allowed_ips': peer['allowed_ips'] ?? [],
                };
              }
            }
          }
        } else if (rawPeers is Map) {
          rawPeers.forEach((k, peer) {
            if (peer is Map<String, dynamic>) {
              final publicKey = peer['public_key'] as String? ?? k.toString();
              final allowed = peer['allowed_ips'];
              final ips = <String>[];
              if (allowed is List) {
                ips.addAll(allowed.map((e) => e.toString()));
              } else if (allowed != null) {
                ips.add(allowed.toString());
              }
              peers[publicKey] = {
                'public_key': publicKey,
                'endpoint': peer['endpoint'] ?? 'N/A',
                'last_handshake':
                    int.tryParse(peer['latest_handshake']?.toString() ?? '0') ??
                    0,
                'rx_bytes': peer['rx_bytes'] ?? 0,
                'tx_bytes': peer['tx_bytes'] ?? 0,
                'allowed_ips': ips,
              };
            }
          });
        }

        wireguardData[key] = {
          'interface': key,
          'device': value['device'] ?? key,
          'public_key': value['public_key']?.toString(),
          'listen_port': value['listen_port'],
          'up': value['up'] ?? value['is_up'],
          'peers': peers,
        };
      }
    });

    if (targetInterface.isEmpty) {
      return wireguardData;
    } else {
      if (wireguardData.containsKey(targetInterface)) {
        return wireguardData[targetInterface];
      }
      for (final entry in wireguardData.values) {
        if (entry is Map &&
            (entry['device'] == targetInterface ||
                entry['interface'] == targetInterface)) {
          return entry as Map<String, dynamic>;
        }
      }
      return null;
    }
  }

  @override
  Future<dynamic> uciSet(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String config,
    required String section,
    required Map<String, String> values,
  }) async {
    return await callWithContext(
      ipAddress,
      sysauth,
      useHttps,
      object: 'uci',
      method: 'set',
      params: {'config': config, 'section': section, 'values': values},
    );
  }

  @override
  Future<dynamic> uciCommit(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String config,
  }) async {
    return await callWithContext(
      ipAddress,
      sysauth,
      useHttps,
      object: 'uci',
      method: 'commit',
      params: {'config': config},
    );
  }

  @override
  Future<dynamic> uciRevert(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String config,
  }) async {
    return await callWithContext(
      ipAddress,
      sysauth,
      useHttps,
      object: 'uci',
      method: 'revert',
      params: {'config': config},
    );
  }

  @override
  Future<bool> uciApply(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    bool rollback = true,
    int timeout = 30,
  }) async {
    try {
      final res = await call(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'apply',
        params: {'rollback': rollback, 'timeout': timeout},
      );
      if (res is List && res.isNotEmpty) {
        // 0 = UBUS_STATUS_OK
        // 5 = UBUS_STATUS_NO_DATA (no staged changes pending to apply)
        return res[0] == 0 || res[0] == 5;
      }
      return false;
    } catch (e, stack) {
      Logger.exception('uciApply failed', e, stack);
      return false;
    }
  }

  @override
  Future<bool> uciConfirm(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      final res = await call(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'confirm',
        params: {},
      );
      if (res is List && res.isNotEmpty) {
        // 0 = UBUS_STATUS_OK
        // 5 = UBUS_STATUS_NO_DATA (no rollback timer actively waiting)
        return res[0] == 0 || res[0] == 5;
      }
      return false;
    } catch (e, stack) {
      Logger.exception('uciConfirm failed', e, stack);
      return false;
    }
  }

  @override
  Future<SetPasswordRpcResponse> setRouterPassword(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    String username = 'root',
    required String newPassword,
  }) async {
    try {
      final res = await call(
        ipAddress,
        sysauth,
        useHttps,
        object: 'luci',
        method: 'setPassword',
        params: {'username': username, 'password': newPassword},
      );
      if (res is List && res.isNotEmpty) {
        if (res[0] == 0) {
          if (res.length > 1 && res[1] is Map) {
            final map = res[1] as Map;
            if (map['result'] == true) {
              return const SetPasswordRpcResponse.success();
            } else {
              return const SetPasswordRpcResponse.rejected(
                'Router rejected password update',
              );
            }
          }
          return const SetPasswordRpcResponse.success();
        } else if (res[0] == 6) {
          return const SetPasswordRpcResponse.rejected(
            'Access denied (permission error)',
          );
        } else {
          return SetPasswordRpcResponse.rejected('ubus error code: ${res[0]}');
        }
      } else if (res is Map) {
        if (res['result'] == true) {
          return const SetPasswordRpcResponse.success();
        } else if (res['error'] != null) {
          return SetPasswordRpcResponse.rejected(res['error'].toString());
        }
      }
      return const SetPasswordRpcResponse.rejected(
        'Unexpected response format from setPassword',
      );
    } on DioException catch (e) {
      Logger.info('setRouterPassword DioException: ${e.type} ${e.message}');
      return SetPasswordRpcResponse.networkError(e.message);
    } catch (e, stack) {
      final errStr = e.toString().toLowerCase();
      if (errStr.contains('access denied') || errStr.contains('permission')) {
        return const SetPasswordRpcResponse.rejected('Access denied');
      }
      Logger.exception('setRouterPassword network/transport failure', e, stack);
      return SetPasswordRpcResponse.networkError(e.toString());
    }
  }

  @override
  Future<List<String>> fetchNetworkInterfaces({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
  }) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'network'},
      );
      if (res is List && res.length > 1 && res[0] == 0) {
        final uciData = res[1];
        final valuesMap = (uciData is Map && uciData['values'] is Map)
            ? uciData['values'] as Map
            : (uciData is Map ? uciData : {});
        final interfaces = <String>[];
        valuesMap.forEach((key, val) {
          if (val is Map && val['.type'] == 'interface') {
            interfaces.add(key);
          }
        });
        return interfaces;
      }
    } catch (_) {}
    return ['lan', 'wan', 'guest'];
  }

  @override
  Future<dynamic> systemExec(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String command,
  }) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: fileExecParams('/bin/sh', ['-c', command]),
      );
      if (_execSucceeded(res)) {
        return res;
      }
      // Fallback for older rpcd that expects 'args' instead of 'params'
      return await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: fileExecArgs('/bin/sh', ['-c', command]),
      );
    } catch (_) {
      return await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: fileExecArgs('/bin/sh', ['-c', command]),
      );
    }
  }

  @override
  Future<String?> execDirectCgi(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String command,
    List<String>? params,
    int stderr = 0,
  }) => _postDirectCgi(
    ipAddress,
    sysauth,
    useHttps,
    command: command,
    params: params,
    stderr: stderr,
  );

  Future<String?> _postDirectCgi(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String command,
    List<String>? params,
    int stderr = 0,
    Duration receiveTimeout = const Duration(seconds: 120),
    bool isRetry = false,
  }) async {
    try {
      final cmdParts = [command, ...?params];
      final cmdStr = cmdParts
          .map((p) => p.replaceAll(r'\', r'\\').replaceAll(' ', r'\ '))
          .join(' ');
      final uri = _buildUrl(ipAddress, useHttps, '/cgi-bin/cgi-exec');
      final body =
          'sessionid=${Uri.encodeQueryComponent(sysauth)}&command=${Uri.encodeQueryComponent(cmdStr)}&stderr=$stderr';

      final client = _createHttpClient(useHttps, ipAddress);
      final response = await client.post(
        uri.toString(),
        data: body,
        options: Options(
          headers: {
            'Content-Type': 'application/x-www-form-urlencoded',
            if (sysauth.isNotEmpty)
              'Cookie':
                  'sysauth=$sysauth; sysauth_http=$sysauth; sysauth_https=$sysauth',
          },
          responseType: ResponseType.plain,
          responseDecoder: (responseBytes, options, responseBody) =>
              utf8.decode(responseBytes, allowMalformed: true),
          receiveTimeout: receiveTimeout,
          validateStatus: (status) => status != null && status < 500,
        ),
      );

      if (response.statusCode == 200 && response.data != null) {
        final bodyStr = response.data.toString();
        final trimmedLower = bodyStr.trimLeft().toLowerCase();
        final isHtmlLoginResponse =
            trimmedLower.startsWith('<!doctype') ||
            trimmedLower.startsWith('<html');
        if (!isHtmlLoginResponse) {
          return bodyStr;
        }
        // LuCI CGI sometimes responds HTTP 200 with a login HTML page when the
        // session cookie/token expired; renew once and retry before giving up.
        if (!isRetry && onSessionRenew != null && sysauth.isNotEmpty) {
          final newToken = await _performSessionRenewal(ipAddress, useHttps);
          if (newToken != null && newToken.isNotEmpty) {
            return await _postDirectCgi(
              ipAddress,
              newToken,
              useHttps,
              command: command,
              params: params,
              stderr: stderr,
              receiveTimeout: receiveTimeout,
              isRetry: true,
            );
          }
        }
        return bodyStr;
      }
      if ((response.statusCode == 401 || response.statusCode == 403) &&
          !isRetry &&
          onSessionRenew != null &&
          sysauth.isNotEmpty) {
        final newToken = await _performSessionRenewal(ipAddress, useHttps);
        if (newToken != null && newToken.isNotEmpty) {
          return await _postDirectCgi(
            ipAddress,
            newToken,
            useHttps,
            command: command,
            params: params,
            stderr: stderr,
            receiveTimeout: receiveTimeout,
            isRetry: true,
          );
        }
      }
      if (response.statusCode != null && response.statusCode! >= 400) {
        Logger.warning(
          'execDirectCgi returned HTTP ${response.statusCode} for $command',
        );
      }
    } catch (e) {
      Logger.warning('execDirectCgi failed for $command: $e');
    }
    return null;
  }

  @override
  bool execSucceeded(dynamic res) {
    if (res == null) return false;
    if (res is List && res.isNotEmpty) {
      if (res.length > 1 && res[1] is Map) {
        final map = res[1] as Map;
        if (map['code'] is int) return map['code'] == 0;
        return res[0] == 0;
      }
      return res[0] == 0;
    }
    if (res is Map) {
      if (res['code'] is int) return res['code'] == 0;
      if (res['rc'] is int) return res['rc'] == 0;
      return false;
    }
    return res == 0;
  }

  bool _execSucceeded(dynamic res) => execSucceeded(res);

  @visibleForTesting
  bool isUciSuccessful(dynamic res) => _isUciSuccessful(res);

  @visibleForTesting
  bool isExpectedServiceDisconnect(
    String serviceName,
    dynamic e, [
    String action = 'restart',
  ]) => _isExpectedServiceDisconnect(e, serviceName, action);

  @visibleForTesting
  List<dynamic>? extractProcessList(dynamic procRes) =>
      _extractProcessList(procRes);

  bool _isUciSuccessful(dynamic res) {
    if (res == null) return false;
    if (res is List && res.isNotEmpty) return res[0] == 0;
    if (res is Map) {
      if (res.containsKey('error') && res['error'] != null) return false;
      if (res['result'] is List && (res['result'] as List).isNotEmpty) {
        return (res['result'] as List)[0] == 0;
      }
      if (res['code'] is int) return res['code'] == 0;
      if (res['rc'] is int) return res['rc'] == 0;
      if (res.containsKey('success')) return res['success'] == true;
      return true;
    }
    return res == 0;
  }

  List<dynamic>? _extractProcessList(dynamic procRes) {
    if (procRes == null) return null;
    if (procRes is List) {
      if (procRes.isEmpty) return null;
      final payload = procRes.length > 1 ? procRes[1] : procRes[0];
      if (payload is List) return payload;
      if (payload is Map && payload['result'] is List) {
        return payload['result'] as List;
      }
      return procRes;
    } else if (procRes is Map) {
      if (procRes['result'] is List) return procRes['result'] as List;
    }
    return null;
  }

  @override
  Future<bool> setSsidEnabled(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String ifaceSection,
    required bool enabled,
  }) async {
    try {
      final setRes = await uciSet(
        ipAddress,
        sysauth,
        useHttps,
        config: 'wireless',
        section: ifaceSection,
        values: {'disabled': enabled ? '0' : '1'},
      );
      if (setRes is List && setRes.isNotEmpty && setRes[0] != 0) {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
        return false;
      }

      final commitRes = await uciCommit(
        ipAddress,
        sysauth,
        useHttps,
        config: 'wireless',
      );
      if (commitRes is List && commitRes.isNotEmpty && commitRes[0] != 0) {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
        return false;
      }

      // Reload wifi configuration
      final reloadRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/sbin/wifi',
          'params': ['reload'],
        },
      );
      return _execSucceeded(reloadRes);
    } catch (e, stack) {
      Logger.exception('setSsidEnabled failed for $ifaceSection', e, stack);
      await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
      return false;
    }
  }

  @override
  Future<bool> toggleWirelessRadio(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String radioName,
    required bool enabled,
  }) async {
    try {
      final setRes = await uciSet(
        ipAddress,
        sysauth,
        useHttps,
        config: 'wireless',
        section: radioName,
        values: {'disabled': enabled ? '0' : '1'},
      );
      if (setRes is List && setRes.isNotEmpty && setRes[0] != 0) {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
        return false;
      }

      final commitRes = await uciCommit(
        ipAddress,
        sysauth,
        useHttps,
        config: 'wireless',
      );
      if (commitRes is List && commitRes.isNotEmpty && commitRes[0] != 0) {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
        return false;
      }

      // Reload wifi subsystem
      final reloadRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/sbin/wifi',
          'params': ['reload'],
        },
      );
      final reloadOk = _execSucceeded(reloadRes);
      if (!reloadOk) {
        Logger.debug(
          'toggleWirelessRadio: wifi reload returned non-zero code for $radioName',
        );
      }

      // Authoritative verification query against router UCI
      try {
        final verifyRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'get',
          params: {'config': 'wireless', 'section': radioName},
        );
        if (verifyRes is Map) {
          final values = verifyRes['values'] ?? verifyRes;
          if (values is Map) {
            final verifiedDisabled = values['disabled']?.toString();
            final expectedDisabled = enabled ? '0' : '1';
            if (verifiedDisabled != null &&
                verifiedDisabled != expectedDisabled) {
              Logger.warning(
                'toggleWirelessRadio: validation mismatch for $radioName. Expected disabled=$expectedDisabled, got $verifiedDisabled',
              );
              return false;
            }
          }
        }
      } catch (e) {
        Logger.debug('toggleWirelessRadio: verification query warning: $e');
      }

      return true;
    } catch (e, stack) {
      Logger.exception('toggleWirelessRadio failed for $radioName', e, stack);
      await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
      return false;
    }
  }

  @override
  Future<bool> updateWirelessInterfaceConfig(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionName,
    required Map<String, String> values,
    List<String>? deleteOptions,
  }) async {
    try {
      final setRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'set',
        params: {
          'config': 'wireless',
          'section': sectionName,
          'values': values,
        },
      );
      if (setRes is List && setRes.isNotEmpty && setRes[0] != 0) {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
        return false;
      }

      final applyRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'apply',
        params: {'rollback': false},
      );
      if (applyRes is List && applyRes.isNotEmpty && applyRes[0] == 0) {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'confirm',
        );
        return true;
      }

      // Atomic Rollback on Apply Failure
      await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
      return false;
    } catch (e, stack) {
      Logger.exception(
        'updateWirelessInterfaceConfig failed for $sectionName',
        e,
        stack,
      );
      await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
      return false;
    }
  }

  @override
  Future<bool> revertWirelessInterfaceConfig(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionName,
    required Map<String, String> priorValues,
  }) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'revert',
        params: {'config': 'wireless'},
      );

      if (priorValues.isNotEmpty) {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'set',
          params: {
            'config': 'wireless',
            'section': sectionName,
            'values': priorValues,
          },
        );
        await uciCommit(ipAddress, sysauth, useHttps, config: 'wireless');
      }

      final reloadRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/sbin/wifi',
          'params': ['reload'],
        },
      );

      return res is List &&
          res.isNotEmpty &&
          res[0] == 0 &&
          _execSucceeded(reloadRes);
    } catch (e, stack) {
      Logger.exception(
        'revertWirelessInterfaceConfig failed for $sectionName',
        e,
        stack,
      );
      return false;
    }
  }

  @override
  Future<bool> updateWirelessRadioConfig(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionName,
    required Map<String, String> values,
    List<String>? deleteOptions,
  }) async {
    try {
      final setRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'set',
        params: {
          'config': 'wireless',
          'section': sectionName,
          'values': values,
        },
      );
      if (setRes is List && setRes.isNotEmpty && setRes[0] != 0) {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
        return false;
      }

      final applyRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'apply',
        params: {'rollback': false},
      );
      if (applyRes is List && applyRes.isNotEmpty && applyRes[0] == 0) {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'confirm',
        );
        return true;
      }

      // Atomic Rollback on Apply Failure
      await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
      return false;
    } catch (e, stack) {
      Logger.exception(
        'updateWirelessRadioConfig failed for $sectionName',
        e,
        stack,
      );
      await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
      return false;
    }
  }

  @override
  Future<bool> revertWirelessRadioConfig(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionName,
    required Map<String, String> priorValues,
  }) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'revert',
        params: {'config': 'wireless'},
      );

      if (priorValues.isNotEmpty) {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'set',
          params: {
            'config': 'wireless',
            'section': sectionName,
            'values': priorValues,
          },
        );
        await uciCommit(ipAddress, sysauth, useHttps, config: 'wireless');
      }

      final reloadRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/sbin/wifi',
          'params': ['reload'],
        },
      );

      return res is List &&
          res.isNotEmpty &&
          res[0] == 0 &&
          _execSucceeded(reloadRes);
    } catch (e, stack) {
      Logger.exception(
        'revertWirelessRadioConfig failed for $sectionName',
        e,
        stack,
      );
      return false;
    }
  }

  // ─── Anonymous Section Migration Helpers ─────────────────────────────────

  /// Returns the next available wifinet# name that is not already used in the
  /// current wireless config, by reading all named wifi-iface section names.
  Future<String> _nextWifinetName(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'wireless'},
      );
      final usedIndices = <int>{};
      if (res is List && res.length > 1 && res[0] == 0) {
        final values =
            (res[1] as Map<String, dynamic>?)?['values']
                as Map<String, dynamic>?;
        if (values != null) {
          for (final key in values.keys) {
            final match = RegExp(r'^wifinet(\d+)$').firstMatch(key.toString());
            if (match != null) {
              final idx = int.tryParse(match.group(1)!);
              if (idx != null) usedIndices.add(idx);
            }
          }
        }
      }
      // Also consider staging/uci changes that might have already been renamed
      int next = 0;
      while (usedIndices.contains(next)) {
        next++;
      }
      return 'wifinet$next';
    } catch (_) {
      return 'wifinet0';
    }
  }

  /// Renames an anonymous section (e.g. cfg033579) to the provided named
  /// identifier via `uci rename`. Returns true if the rename succeeded.
  Future<bool> _renameUciSection(
    String ipAddress,
    String sysauth,
    bool useHttps,
    String config,
    String anonymousSection,
    String namedSection,
  ) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'rename',
        params: {
          'config': config,
          'section': anonymousSection,
          'name': namedSection,
        },
      );
      return res is List && res.isNotEmpty && res[0] == 0;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<int> migrateAnonymousWirelessSections(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'wireless'},
      );

      if (res is! List || res.length < 2 || res[0] != 0) return 0;
      final values =
          (res[1] as Map<String, dynamic>?)?['values'] as Map<String, dynamic>?;
      if (values == null) return 0;

      // Collect existing wifinet indices to avoid collisions when renaming
      final usedIndices = <int>{};
      final anonymousSections = <String>[];
      for (final entry in values.entries) {
        final key = entry.key.toString();
        final sectionMap = entry.value;
        if (sectionMap is Map) {
          final type = sectionMap['.type']?.toString();
          final isAnon =
              sectionMap['.anonymous'] == true ||
              sectionMap['.anonymous'].toString() == 'true';
          if (type == 'wifi-iface' && isAnon) {
            anonymousSections.add(key);
          } else if (type == 'wifi-iface') {
            final match = RegExp(r'^wifinet(\d+)$').firstMatch(key);
            if (match != null) {
              final idx = int.tryParse(match.group(1)!);
              if (idx != null) usedIndices.add(idx);
            }
          }
        }
      }

      if (anonymousSections.isEmpty) return 0;

      int migratedCount = 0;
      for (final anonSection in anonymousSections) {
        // Find next unused wifinet# index
        int idx = 0;
        while (usedIndices.contains(idx)) {
          idx++;
        }
        final namedSection = 'wifinet$idx';
        usedIndices.add(idx);

        final renamed = await _renameUciSection(
          ipAddress,
          sysauth,
          useHttps,
          'wireless',
          anonSection,
          namedSection,
        );
        if (renamed) migratedCount++;
      }

      // Commit all renames atomically if any succeeded
      if (migratedCount > 0) {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'commit',
          params: {'config': 'wireless'},
        );
      }

      return migratedCount;
    } catch (e, stack) {
      Logger.exception('migrateAnonymousWirelessSections failed', e, stack);
      return 0;
    }
  }

  @override
  Future<bool> applyParentalProfileDns(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String profileId,
    required List<String> macAddresses,
    required List<String>? dnsServers,
  }) async {
    try {
      final safeId = profileId.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
      final tag = 'p_tag_$safeId';
      final validDns = (dnsServers ?? [])
          .map((ip) => ip.trim())
          .where(_isValidIpLiteral)
          .toList();
      final dnsStr = validDns.join(',');
      final primaryIpv4 = validDns.firstWhere(
        (ip) => ip.contains('.') && !ip.contains(':'),
        orElse: () => '',
      );
      final primaryIpv6 = validDns.firstWhere(
        _isValidIpv6Literal,
        orElse: () => '',
      );
      final validMacs = macAddresses
          .map(_normalizeValidMac)
          .whereType<String>()
          .map((m) => m.toLowerCase())
          .toSet()
          .toList();
      final safeMacList = shellSingleQuote(validMacs.join(' '));
      final safeTag = shellSingleQuote(tag);
      final safeSec = shellSingleQuote(safeId);
      final safeDns = shellSingleQuote(dnsStr);
      final safePrimaryIpv6 = shellSingleQuote(primaryIpv6);
      final safePrimaryIpv4 = shellSingleQuote(primaryIpv4);

      final ipv6Script = primaryIpv6.isNotEmpty
          ? '''
  # IPv6 DNAT redirect — one rule per client zone so guest clients are also intercepted
  CLIENT_ZONES=\$(uci -X show firewall 2>/dev/null | grep '=forwarding\$' | sed 's/=forwarding//' | while read fsec; do uci get \$fsec.src 2>/dev/null; done | sort -u)
  uci delete firewall.parental_dns_redir6_\$SEC 2>/dev/null || true
  for ZONE in \$CLIENT_ZONES; do
    RULE6="parental_dns_redir6_\${SEC}_\${ZONE}"
    uci set firewall.\$RULE6=redirect
    uci set firewall.\$RULE6.name="\$RULE6"
    uci set firewall.\$RULE6.src="\$ZONE"
    uci set firewall.\$RULE6.dest='wan'
    uci set firewall.\$RULE6.proto='tcp udp'
    uci set firewall.\$RULE6.family='ipv6'
    uci set firewall.\$RULE6.src_dport='53'
    uci set firewall.\$RULE6.reflection='0'
    uci delete firewall.\$RULE6.src_mac 2>/dev/null || true
    for m in \$MAC_LIST; do uci add_list firewall.\$RULE6.src_mac="\$m"; done
    uci set firewall.\$RULE6.dest_ip=$safePrimaryIpv6
    uci set firewall.\$RULE6.dest_port='53'
    uci set firewall.\$RULE6.target='DNAT'
    uci reorder firewall.\$RULE6=0 2>/dev/null || true
  done
  uci delete firewall.parental_dns_block6_\$SEC 2>/dev/null || true
  uci delete firewall.parental_dns_in6_\$SEC 2>/dev/null || true
'''
          : '''
  # No IPv6 DNS server — delete any DNAT redirect, block raw IPv6 DNS instead
  for fsec in \$(uci show firewall 2>/dev/null | grep -E '^firewall\\.parental_dns_redir6_\$SEC(_|=)' | cut -d. -f2 | cut -d= -f1 | sort -u); do
    uci delete firewall.\$fsec 2>/dev/null || true
  done
  uci delete firewall.parental_dns_redir6_\$SEC 2>/dev/null || true
  uci set firewall.parental_dns_block6_\$SEC=rule
  uci set firewall.parental_dns_block6_\$SEC.name="parental_dns_block6_\$SEC"
  uci set firewall.parental_dns_block6_\$SEC.src='*'
  uci set firewall.parental_dns_block6_\$SEC.dest='*'
  uci set firewall.parental_dns_block6_\$SEC.proto='tcp udp'
  uci set firewall.parental_dns_block6_\$SEC.family='ipv6'
  uci set firewall.parental_dns_block6_\$SEC.dest_port='53'
  uci delete firewall.parental_dns_block6_\$SEC.src_mac 2>/dev/null || true
  for m in \$MAC_LIST; do uci add_list firewall.parental_dns_block6_\$SEC.src_mac="\$m"; done
  uci set firewall.parental_dns_block6_\$SEC.target='REJECT'
  uci set firewall.parental_dns_block6_\$SEC.enabled='1'
  uci reorder firewall.parental_dns_block6_\$SEC=0 2>/dev/null || true

  uci set firewall.parental_dns_in6_\$SEC=rule
  uci set firewall.parental_dns_in6_\$SEC.name="parental_dns_in6_\$SEC"
  uci set firewall.parental_dns_in6_\$SEC.src='*'
  uci set firewall.parental_dns_in6_\$SEC.proto='tcp udp'
  uci set firewall.parental_dns_in6_\$SEC.family='ipv6'
  uci set firewall.parental_dns_in6_\$SEC.dest_port='53'
  uci delete firewall.parental_dns_in6_\$SEC.src_mac 2>/dev/null || true
  for m in \$MAC_LIST; do uci add_list firewall.parental_dns_in6_\$SEC.src_mac="\$m"; done
  uci set firewall.parental_dns_in6_\$SEC.target='REJECT'
  uci set firewall.parental_dns_in6_\$SEC.enabled='1'
  uci reorder firewall.parental_dns_in6_\$SEC=0 2>/dev/null || true
''';

      final script =
          '''
T=$safeTag
SEC=$safeSec
DNS=$safeDns
MAC_LIST=$safeMacList
if [ "\$DNS" = "" ]; then
  uci delete dhcp.\$T 2>/dev/null
  for sec in \$(uci show dhcp 2>/dev/null | grep -E '=host' | grep "\\.mac=" | cut -d. -f2 | sort -u); do
    cur_tag=\$(uci get dhcp.\$sec.tag 2>/dev/null)
    if [ "\$cur_tag" = "\$T" ]; then
      uci delete dhcp.\$sec.tag
    fi
  done
  # Remove all per-zone redirect rules (old single-zone + new per-zone naming)
  for fsec in \$(uci show firewall 2>/dev/null | grep -E '^firewall\\.parental_dns_redir' | cut -d. -f2 | cut -d= -f1 | sort -u); do
    case "\$fsec" in
      parental_dns_redir_\$SEC|parental_dns_redir_\${SEC}_*|parental_dns_redir6_\$SEC|parental_dns_redir6_\${SEC}_*)
        uci delete firewall.\$fsec 2>/dev/null || true ;;
    esac
  done
  uci delete firewall.parental_dot_block_\$SEC 2>/dev/null || true
  uci delete firewall.parental_dns_block6_\$SEC 2>/dev/null || true
  uci delete firewall.parental_dns_in6_\$SEC 2>/dev/null || true
else
  uci set dhcp.\$T=tag
  uci delete dhcp.\$T.dhcp_option 2>/dev/null || true
  uci add_list dhcp.\$T.dhcp_option="6,\$DNS"
  for m in \$MAC_LIST; do
    sec=\$(uci show dhcp 2>/dev/null | grep -E '=host' | grep -i "\\.mac=.*\$m" | cut -d. -f2 | head -n1)
    if [ -z "\$sec" ]; then
      sec="p_host_\$(echo "\$m" | tr ':' '_')"
      uci set dhcp.\$sec=host
      uci set dhcp.\$sec.mac="\$m"
      uci set dhcp.\$sec.name="p_\$(echo "\$m" | tr ':' '-')"
    fi
    uci set dhcp.\$sec.tag="\$T"
  done

  # IPv4 DNAT — one redirect rule per client zone (src='*' rejected by fw4 for DNAT target)
  # Remove old single-zone rule first (migration cleanup)
  uci delete firewall.parental_dns_redir_\$SEC 2>/dev/null || true
  CLIENT_ZONES=\$(uci -X show firewall 2>/dev/null | grep '=forwarding\$' | sed 's/=forwarding//' | while read fsec; do uci get \$fsec.src 2>/dev/null; done | sort -u)
  for ZONE in \$CLIENT_ZONES; do
    RULE="parental_dns_redir_\${SEC}_\${ZONE}"
    uci set firewall.\$RULE=redirect
    uci set firewall.\$RULE.name="\$RULE"
    uci set firewall.\$RULE.src="\$ZONE"
    uci set firewall.\$RULE.dest='wan'
    uci set firewall.\$RULE.proto='tcp udp'
    uci set firewall.\$RULE.src_dport='53'
    uci set firewall.\$RULE.reflection='0'
    uci delete firewall.\$RULE.src_mac 2>/dev/null || true
    for m in \$MAC_LIST; do uci add_list firewall.\$RULE.src_mac="\$m"; done
    ${primaryIpv4.isNotEmpty ? "uci set firewall.\$RULE.dest_ip=$safePrimaryIpv4" : ""}
    uci set firewall.\$RULE.dest_port='53'
    uci set firewall.\$RULE.target='DNAT'
    uci reorder firewall.\$RULE=0 2>/dev/null || true
  done

  # DoT (port 853) block — src='*' works for filter rules, covers ALL zones including guest
  uci set firewall.parental_dot_block_\$SEC=rule
  uci set firewall.parental_dot_block_\$SEC.name="parental_dot_block_\$SEC"
  uci set firewall.parental_dot_block_\$SEC.src='*'
  uci set firewall.parental_dot_block_\$SEC.dest='wan'
  uci set firewall.parental_dot_block_\$SEC.proto='tcp'
  uci set firewall.parental_dot_block_\$SEC.dest_port='853'
  uci delete firewall.parental_dot_block_\$SEC.src_mac 2>/dev/null || true
  for m in \$MAC_LIST; do uci add_list firewall.parental_dot_block_\$SEC.src_mac="\$m"; done
  uci set firewall.parental_dot_block_\$SEC.target='REJECT'
  uci set firewall.parental_dot_block_\$SEC.enabled='1'
  uci reorder firewall.parental_dot_block_\$SEC=0 2>/dev/null || true

$ipv6Script
fi
uci commit dhcp
/etc/init.d/dnsmasq restart 2>/dev/null || true
uci commit firewall
/etc/init.d/firewall reload 2>/dev/null || true
for m in \$MAC_LIST; do
  for ip in \$(ip neigh show 2>/dev/null | grep -i "\$m" | awk '{print \$1}'); do
    conntrack -D -s "\$ip" -p udp --dport 53 >/dev/null 2>&1 || true
    conntrack -D -s "\$ip" -p tcp --dport 53 >/dev/null 2>&1 || true
    conntrack -D -d "\$ip" -p udp --sport 53 >/dev/null 2>&1 || true
    conntrack -D -d "\$ip" -p tcp --sport 53 >/dev/null 2>&1 || true
    conntrack -D -s "\$ip" -p tcp --dport 853 >/dev/null 2>&1 || true
    conntrack -D -d "\$ip" -p tcp --sport 853 >/dev/null 2>&1 || true
  done
done
''';

      final res = await systemExec(
        ipAddress,
        sysauth,
        useHttps,
        command: script,
      );
      return _execSucceeded(res);
    } catch (e, stack) {
      Logger.exception('applyParentalProfileDns failed', e, stack);
      return false;
    }
  }

  @override
  Future<List<ParentalProfile>?> fetchParentalProfiles(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'parental'},
      );
      if (res is List && res.length > 1) {
        if (res[0] != 0) {
          // If ubus returned error (e.g. config file does not exist yet), return empty list
          return [];
        }
        final uciData = res[1];
        final valuesMap = (uciData is Map && uciData['values'] is Map)
            ? uciData['values'] as Map
            : (uciData is Map ? uciData : {});
        final profiles = <ParentalProfile>[];
        valuesMap.forEach((key, val) {
          if (val is Map && val['.type'] == 'profile') {
            profiles.add(
              ParentalProfile.fromJson(
                Map<String, dynamic>.from(val),
                key.toString(),
              ),
            );
          }
        });
        return profiles;
      }
    } catch (e, stack) {
      Logger.exception('fetchParentalProfiles failed', e, stack);
    }
    return null;
  }

  @override
  Future<bool> saveParentalProfile(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required ParentalProfile profile,
  }) async {
    try {
      final sec = profile.id.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
      final safeSecArg = shellSingleQuote(sec);
      final safeNameArg = shellSingleQuote(profile.name);
      final safeIconArg = shellSingleQuote(profile.icon);
      final safeColorArg = shellSingleQuote(profile.color);
      final validMacs = profile.macAddresses
          .map(_normalizeValidMac)
          .whereType<String>()
          .map((m) => m.toLowerCase())
          .toSet()
          .toList();
      final safeMacList = shellSingleQuote(validMacs.join(' '));
      final validCustomDns = profile.customDnsServers
          .map((d) => d.trim())
          .where(_isValidIpLiteral)
          .toList();
      final safeCustomDnsList = shellSingleQuote(validCustomDns.join(' '));
      final daysStr = (profile.schedule?.activeDays ?? {})
          .map((d) => d.uciWeekday.replaceAll(RegExp(r'[^a-zA-Z0-9]'), ''))
          .where((s) => s.isNotEmpty)
          .join(' ');
      final safeDaysList = shellSingleQuote(daysStr);

      final rawDnsServers = profile.contentFilter == ContentFilterDns.custom
          ? validCustomDns
          : profile.contentFilter.primaryServers;
      final dnsServers = rawDnsServers
          .map((d) => d.trim())
          .where(_isValidIpLiteral)
          .toList();
      final dnsJoined = dnsServers.join(',');
      final safeDnsJoined = shellSingleQuote(dnsJoined);
      final primaryIpv4 = dnsServers.firstWhere(
        (ip) => ip.contains('.') && !ip.contains(':'),
        orElse: () => '',
      );
      final safePrimaryIpv4 = shellSingleQuote(primaryIpv4);
      final primaryIpv6 = dnsServers.firstWhere(
        _isValidIpv6Literal,
        orElse: () => '',
      );
      final safePrimaryIpv6 = shellSingleQuote(primaryIpv6);

      String scheduleRulesScript = '';
      if (profile.isEnabled && profile.hasSchedule && validMacs.isNotEmpty) {
        final sched = profile.schedule!;
        final bMin = sched.blockHour * 60 + sched.blockMinute;
        final rMin = sched.resumeHour * 60 + sched.resumeMinute;
        final bFormatted =
            '${sched.blockHour.toString().padLeft(2, '0')}:${sched.blockMinute.toString().padLeft(2, '0')}:00';
        final rFormatted =
            '${sched.resumeHour.toString().padLeft(2, '0')}:${sched.resumeMinute.toString().padLeft(2, '0')}:00';
        final weekdaysStr = sched.activeDays
            .map((d) => d.uciWeekday.replaceAll(RegExp(r'[^a-zA-Z0-9]'), ''))
            .where((s) => s.isNotEmpty)
            .join(' ');
        final nextMorningWeekdaysStr = sched.activeDays
            .map(
              (d) =>
                  d.nextDay.uciWeekday.replaceAll(RegExp(r'[^a-zA-Z0-9]'), ''),
            )
            .where((s) => s.isNotEmpty)
            .join(' ');

        if (bMin < rMin) {
          // Daytime schedule (e.g. 14:00 to 18:00)
          scheduleRulesScript =
              '''
uci set firewall.parental_sched_\${SEC}_1=rule
uci set firewall.parental_sched_\${SEC}_1.name="parental_sched_\${SEC}_1"
uci set firewall.parental_sched_\${SEC}_1.src='*'
uci set firewall.parental_sched_\${SEC}_1.dest='wan'
uci delete firewall.parental_sched_\${SEC}_1.src_mac 2>/dev/null || true
for m in \$MAC_LIST; do uci add_list firewall.parental_sched_\${SEC}_1.src_mac="\$m"; done
uci set firewall.parental_sched_\${SEC}_1.start_time='$bFormatted'
uci set firewall.parental_sched_\${SEC}_1.stop_time='$rFormatted'
uci set firewall.parental_sched_\${SEC}_1.weekdays=${shellSingleQuote(weekdaysStr)}
uci set firewall.parental_sched_\${SEC}_1.target='REJECT'
uci set firewall.parental_sched_\${SEC}_1.enabled='1'
uci reorder firewall.parental_sched_\${SEC}_1=0 2>/dev/null || true
uci delete firewall.parental_sched_\${SEC}_2 2>/dev/null || true
''';
        } else {
          // Overnight schedule (spans midnight, e.g. 22:00 to 07:00)
          scheduleRulesScript =
              '''
uci set firewall.parental_sched_\${SEC}_1=rule
uci set firewall.parental_sched_\${SEC}_1.name="parental_sched_\${SEC}_1"
uci set firewall.parental_sched_\${SEC}_1.src='*'
uci set firewall.parental_sched_\${SEC}_1.dest='wan'
uci delete firewall.parental_sched_\${SEC}_1.src_mac 2>/dev/null || true
for m in \$MAC_LIST; do uci add_list firewall.parental_sched_\${SEC}_1.src_mac="\$m"; done
uci set firewall.parental_sched_\${SEC}_1.start_time='$bFormatted'
uci set firewall.parental_sched_\${SEC}_1.stop_time='23:59:59'
uci set firewall.parental_sched_\${SEC}_1.weekdays=${shellSingleQuote(weekdaysStr)}
uci set firewall.parental_sched_\${SEC}_1.target='REJECT'
uci set firewall.parental_sched_\${SEC}_1.enabled='1'
uci reorder firewall.parental_sched_\${SEC}_1=0 2>/dev/null || true

uci set firewall.parental_sched_\${SEC}_2=rule
uci set firewall.parental_sched_\${SEC}_2.name="parental_sched_\${SEC}_2"
uci set firewall.parental_sched_\${SEC}_2.src='*'
uci set firewall.parental_sched_\${SEC}_2.dest='wan'
uci delete firewall.parental_sched_\${SEC}_2.src_mac 2>/dev/null || true
for m in \$MAC_LIST; do uci add_list firewall.parental_sched_\${SEC}_2.src_mac="\$m"; done
uci set firewall.parental_sched_\${SEC}_2.start_time='00:00:00'
uci set firewall.parental_sched_\${SEC}_2.stop_time='$rFormatted'
uci set firewall.parental_sched_\${SEC}_2.weekdays=${shellSingleQuote(nextMorningWeekdaysStr)}
uci set firewall.parental_sched_\${SEC}_2.target='REJECT'
uci set firewall.parental_sched_\${SEC}_2.enabled='1'
uci reorder firewall.parental_sched_\${SEC}_2=0 2>/dev/null || true
''';
        }
      } else {
        scheduleRulesScript = '''
uci delete firewall.parental_sched_\${SEC}_1 2>/dev/null || true
uci delete firewall.parental_sched_\${SEC}_2 2>/dev/null || true
''';
      }

      // 1. Pause rule in firewall
      String pauseRuleScript = '';
      if (profile.isEnabled && profile.isPaused && validMacs.isNotEmpty) {
        pauseRuleScript = '''
uci set firewall.parental_pause_\$SEC=rule
uci set firewall.parental_pause_\$SEC.name="parental_pause_\$SEC"
uci set firewall.parental_pause_\$SEC.src='*'
uci set firewall.parental_pause_\$SEC.dest='wan'
uci delete firewall.parental_pause_\$SEC.src_mac 2>/dev/null || true
for m in \$MAC_LIST; do uci add_list firewall.parental_pause_\$SEC.src_mac="\$m"; done
uci set firewall.parental_pause_\$SEC.target='REJECT'
uci set firewall.parental_pause_\$SEC.enabled='1'
uci reorder firewall.parental_pause_\$SEC=0 2>/dev/null || true
''';
      } else {
        pauseRuleScript = '''
uci delete firewall.parental_pause_\$SEC 2>/dev/null || true
''';
      }

      // 2. DNS content filter rules
      String dnsFirewallScript = '';
      String dhcpTagScript = '';
      if (profile.isEnabled &&
          profile.hasContentFilter &&
          validMacs.isNotEmpty &&
          dnsJoined.isNotEmpty) {
        final ipv6Script = primaryIpv6.isNotEmpty
            ? '''
# IPv6 DNAT redirect — one rule per client zone so guest clients are also intercepted
CLIENT_ZONES=\$(uci -X show firewall 2>/dev/null | grep '=forwarding\$' | sed 's/=forwarding//' | while read fsec; do uci get \$fsec.src 2>/dev/null; done | sort -u)
uci delete firewall.parental_dns_redir6_\$SEC 2>/dev/null || true
for ZONE in \$CLIENT_ZONES; do
  RULE6="parental_dns_redir6_\${SEC}_\${ZONE}"
  uci set firewall.\$RULE6=redirect
  uci set firewall.\$RULE6.name="\$RULE6"
  uci set firewall.\$RULE6.src="\$ZONE"
  uci set firewall.\$RULE6.dest='wan'
  uci set firewall.\$RULE6.proto='tcp udp'
  uci set firewall.\$RULE6.family='ipv6'
  uci set firewall.\$RULE6.src_dport='53'
  uci set firewall.\$RULE6.reflection='0'
  uci delete firewall.\$RULE6.src_mac 2>/dev/null || true
  for m in \$MAC_LIST; do uci add_list firewall.\$RULE6.src_mac="\$m"; done
  uci set firewall.\$RULE6.dest_ip=$safePrimaryIpv6
  uci set firewall.\$RULE6.dest_port='53'
  uci set firewall.\$RULE6.target='DNAT'
  uci reorder firewall.\$RULE6=0 2>/dev/null || true
done
uci delete firewall.parental_dns_block6_\$SEC 2>/dev/null || true
uci delete firewall.parental_dns_in6_\$SEC 2>/dev/null || true
'''
            : '''
uci delete firewall.parental_dns_redir6_\$SEC 2>/dev/null || true
uci set firewall.parental_dns_block6_\$SEC=rule
uci set firewall.parental_dns_block6_\$SEC.name="parental_dns_block6_\$SEC"
uci set firewall.parental_dns_block6_\$SEC.src='*'
uci set firewall.parental_dns_block6_\$SEC.dest='*'
uci set firewall.parental_dns_block6_\$SEC.proto='tcp udp'
uci set firewall.parental_dns_block6_\$SEC.family='ipv6'
uci set firewall.parental_dns_block6_\$SEC.dest_port='53'
uci delete firewall.parental_dns_block6_\$SEC.src_mac 2>/dev/null || true
for m in \$MAC_LIST; do uci add_list firewall.parental_dns_block6_\$SEC.src_mac="\$m"; done
uci set firewall.parental_dns_block6_\$SEC.target='REJECT'
uci set firewall.parental_dns_block6_\$SEC.enabled='1'
uci reorder firewall.parental_dns_block6_\$SEC=0 2>/dev/null || true

uci set firewall.parental_dns_in6_\$SEC=rule
uci set firewall.parental_dns_in6_\$SEC.name="parental_dns_in6_\$SEC"
uci set firewall.parental_dns_in6_\$SEC.src='*'
uci set firewall.parental_dns_in6_\$SEC.proto='tcp udp'
uci set firewall.parental_dns_in6_\$SEC.family='ipv6'
uci set firewall.parental_dns_in6_\$SEC.dest_port='53'
uci delete firewall.parental_dns_in6_\$SEC.src_mac 2>/dev/null || true
for m in \$MAC_LIST; do uci add_list firewall.parental_dns_in6_\$SEC.src_mac="\$m"; done
uci set firewall.parental_dns_in6_\$SEC.target='REJECT'
uci set firewall.parental_dns_in6_\$SEC.enabled='1'
uci reorder firewall.parental_dns_in6_\$SEC=0 2>/dev/null || true
''';

        dnsFirewallScript =
            '''
# IPv4 DNAT redirect — one rule per client zone (src='*' rejected by fw4 for DNAT)
# Remove old single-zone rule first (migration cleanup)
uci delete firewall.parental_dns_redir_\$SEC 2>/dev/null || true
CLIENT_ZONES=\$(uci -X show firewall 2>/dev/null | grep '=forwarding\$' | sed 's/=forwarding//' | while read fsec; do uci get \$fsec.src 2>/dev/null; done | sort -u)
for ZONE in \$CLIENT_ZONES; do
  RULE="parental_dns_redir_\${SEC}_\${ZONE}"
  uci set firewall.\$RULE=redirect
  uci set firewall.\$RULE.name="\$RULE"
  uci set firewall.\$RULE.src="\$ZONE"
  uci set firewall.\$RULE.dest='wan'
  uci set firewall.\$RULE.proto='tcp udp'
  uci set firewall.\$RULE.src_dport='53'
  uci set firewall.\$RULE.reflection='0'
  uci delete firewall.\$RULE.src_mac 2>/dev/null || true
  for m in \$MAC_LIST; do uci add_list firewall.\$RULE.src_mac="\$m"; done
  ${primaryIpv4.isNotEmpty && !primaryIpv4.contains(':') ? "uci set firewall.\$RULE.dest_ip=$safePrimaryIpv4" : ""}
  uci set firewall.\$RULE.dest_port='53'
  uci set firewall.\$RULE.target='DNAT'
  uci reorder firewall.\$RULE=0 2>/dev/null || true
done

# DoT (port 853) block — src='*' works for filter rules, covers ALL zones including guest
uci set firewall.parental_dot_block_\$SEC=rule
uci set firewall.parental_dot_block_\$SEC.name="parental_dot_block_\$SEC"
uci set firewall.parental_dot_block_\$SEC.src='*'
uci set firewall.parental_dot_block_\$SEC.dest='wan'
uci set firewall.parental_dot_block_\$SEC.proto='tcp'
uci set firewall.parental_dot_block_\$SEC.dest_port='853'
uci delete firewall.parental_dot_block_\$SEC.src_mac 2>/dev/null || true
for m in \$MAC_LIST; do uci add_list firewall.parental_dot_block_\$SEC.src_mac="\$m"; done
uci set firewall.parental_dot_block_\$SEC.target='REJECT'
uci set firewall.parental_dot_block_\$SEC.enabled='1'
uci reorder firewall.parental_dot_block_\$SEC=0 2>/dev/null || true

$ipv6Script
''';

        dhcpTagScript =
            '''
T="p_tag_\$SEC"
uci set dhcp.\$T=tag
uci delete dhcp.\$T.dhcp_option 2>/dev/null || true
DNS_JOINED=$safeDnsJoined
uci add_list dhcp.\$T.dhcp_option="6,\$DNS_JOINED"
for m in \$MAC_LIST; do
  hostSec=\$(uci show dhcp 2>/dev/null | grep -i "@host.*\\.mac=.*\$m" | cut -d. -f2 | head -n1)
  if [ -z "\$hostSec" ]; then
    hostSec="p_host_\$(echo "\$m" | tr ':' '_')"
    uci set dhcp.\$hostSec=host
    uci set dhcp.\$hostSec.mac="\$m"
    uci set dhcp.\$hostSec.name="p_\$(echo "\$m" | tr ':' '-')"
  fi
  uci set dhcp.\$hostSec.tag="\$T"
done
uci commit dhcp
/etc/init.d/dnsmasq restart 2>/dev/null || true
''';
      } else {
        dnsFirewallScript = '''
uci delete firewall.parental_dns_redir_\$SEC 2>/dev/null || true
uci delete firewall.parental_dns_redir6_\$SEC 2>/dev/null || true
uci delete firewall.parental_dot_block_\$SEC 2>/dev/null || true
uci delete firewall.parental_dns_block6_\$SEC 2>/dev/null || true
uci delete firewall.parental_dns_in6_\$SEC 2>/dev/null || true
''';

        dhcpTagScript = '''
T="p_tag_\$SEC"
uci delete dhcp.\$T 2>/dev/null || true
for sec_h in \$(uci show dhcp 2>/dev/null | grep -E '=host' | grep "\\.mac=" | cut -d. -f2 | sort -u); do
  cur_tag=\$(uci get dhcp.\$sec_h.tag 2>/dev/null)
  if [ "\$cur_tag" = "\$T" ]; then
    uci delete dhcp.\$sec_h.tag 2>/dev/null || true
  fi
done
uci commit dhcp
/etc/init.d/dnsmasq restart 2>/dev/null || true
''';
      }

      // 3. Conntrack and runtime firewall rule sync (insert at pos 1 for zero leakage)
      String conntrackScript = '';
      if (profile.isEnabled &&
          (profile.isPaused || profile.isScheduleBlocked) &&
          validMacs.isNotEmpty) {
        conntrackScript = '''
for m in \$MAC_LIST; do
  nft insert rule inet fw4 forward ether saddr "\$m" drop >/dev/null 2>&1 || true
  nft insert rule inet fw4 forward ether daddr "\$m" drop >/dev/null 2>&1 || true
  iptables -I FORWARD 1 -m mac --mac-source "\$m" -j DROP >/dev/null 2>&1 || true
  for ip in \$(ip neigh show 2>/dev/null | grep -i "\$m" | awk '{print \$1}'); do
    conntrack -D -s "\$ip" >/dev/null 2>&1 || true
    conntrack -D -d "\$ip" >/dev/null 2>&1 || true
  done
done
''';
      } else if (!profile.isEnabled ||
          (!profile.isPaused && !profile.isScheduleBlocked)) {
        conntrackScript = '''
for m in \$MAC_LIST; do
  nft -a list chain inet fw4 forward 2>/dev/null | grep -i "\$m" | awk '{print \$NF}' | while read -r h; do
    [ -n "\$h" ] && nft delete rule inet fw4 forward handle "\$h" >/dev/null 2>&1 || true
  done
  while iptables -D FORWARD -m mac --mac-source "\$m" -j DROP >/dev/null 2>&1; do :; done
done
''';
      }

      // 4. Cron unpause script (100% null-safe)
      String cronScript = '';
      if (profile.isEnabled &&
          profile.isPaused &&
          profile.pauseExpiresAt != null) {
        final expSec = profile.pauseExpiresAt!.millisecondsSinceEpoch ~/ 1000;
        cronScript =
            '''
EXP="$expSec"
CRON_TIME=\$(date -d @"\$EXP" +'%M %H %d %m' 2>/dev/null)
if [ -n "\$CRON_TIME" ]; then
  mkdir -p /etc/crontabs
  touch /etc/crontabs/root
  sed -i "/parental_pause_\$SEC/d" /etc/crontabs/root 2>/dev/null || true
  echo "\$CRON_TIME * uci delete firewall.parental_pause_\$SEC 2>/dev/null; uci set parental.\$SEC.is_paused='0'; uci commit firewall; uci commit parental; /etc/init.d/firewall reload; sed -i '/parental_pause_\$SEC/d' /etc/crontabs/root" >> /etc/crontabs/root
  /etc/init.d/cron enable 2>/dev/null || true
  /etc/init.d/cron restart 2>/dev/null || /etc/init.d/cron start 2>/dev/null || /etc/init.d/crond restart 2>/dev/null || true
fi
''';
      } else {
        cronScript = '''
sed -i "/parental_pause_\$SEC/d" /etc/crontabs/root 2>/dev/null || true
''';
      }

      final safeFilterArg = shellSingleQuote(
        profile.contentFilter.toStorageString(),
      );
      final script =
          '''
touch /etc/config/parental 2>/dev/null || true
SEC=$safeSecArg
MAC_LIST=$safeMacList
DNS_LIST=$safeCustomDnsList
DAYS_LIST=$safeDaysList
uci set parental.\$SEC=profile
uci set parental.\$SEC.name=$safeNameArg
uci set parental.\$SEC.icon=$safeIconArg
uci set parental.\$SEC.color=$safeColorArg
uci set parental.\$SEC.is_paused="${profile.isPaused ? '1' : '0'}"
uci set parental.\$SEC.is_enabled="${profile.isEnabled ? '1' : '0'}"
uci set parental.\$SEC.content_filter=$safeFilterArg
uci delete parental.\$SEC.mac 2>/dev/null || true
for m in \$MAC_LIST; do uci add_list parental.\$SEC.mac="\$m"; done
uci delete parental.\$SEC.custom_dns 2>/dev/null || true
for d in \$DNS_LIST; do uci add_list parental.\$SEC.custom_dns="\$d"; done
uci set parental.\$SEC.schedule_enabled="${profile.hasSchedule ? '1' : '0'}"
uci set parental.\$SEC.schedule_block_hour="${profile.schedule?.blockHour ?? 22}"
uci set parental.\$SEC.schedule_block_min="${profile.schedule?.blockMinute ?? 0}"
uci set parental.\$SEC.schedule_resume_hour="${profile.schedule?.resumeHour ?? 7}"
uci set parental.\$SEC.schedule_resume_min="${profile.schedule?.resumeMinute ?? 0}"
uci delete parental.\$SEC.schedule_days 2>/dev/null || true
for day in \$DAYS_LIST; do uci add_list parental.\$SEC.schedule_days="\$day"; done
uci set parental.\$SEC.daily_time_limit_minutes="${profile.hasTimeLimit ? profile.dailyTimeLimitMinutes! : 0}"
uci set parental.\$SEC.pause_expires_at="${profile.pauseExpiresAt?.millisecondsSinceEpoch ?? 0}"
uci commit parental

# 1. Sync pause rule in firewall
$pauseRuleScript

# 2. Sync schedule rules in firewall
$scheduleRulesScript

# 3. Sync DNS content filter (Port 53 redirect and Port 853 drop)
$dnsFirewallScript

uci commit firewall
/etc/init.d/firewall reload 2>/dev/null || true

# Flush tracked DNS connections for target MACs
for m in \$MAC_LIST; do
  for ip in \$(ip neigh show 2>/dev/null | grep -i "\$m" | awk '{print \$1}'); do
    conntrack -D -s "\$ip" -p udp --dport 53 >/dev/null 2>&1 || true
    conntrack -D -s "\$ip" -p tcp --dport 53 >/dev/null 2>&1 || true
    conntrack -D -d "\$ip" -p udp --sport 53 >/dev/null 2>&1 || true
    conntrack -D -d "\$ip" -p tcp --sport 53 >/dev/null 2>&1 || true
    conntrack -D -s "\$ip" -p tcp --dport 853 >/dev/null 2>&1 || true
    conntrack -D -d "\$ip" -p tcp --sport 853 >/dev/null 2>&1 || true
  done
done
$conntrackScript

# 5. Cron auto-unpause registration
$cronScript

# 6. DHCP DNS Tagging
$dhcpTagScript

# 7. Autonomous minute-by-minute Parental Guard installation
cat << 'GUARD_EOF' > /usr/bin/parental_guard
#!/bin/sh
[ -f /etc/config/parental ] || exit 0

TODAY=\$(date +%Y%m%d)
CUR_DAY=\$(date +%a)
HOUR=\$(date +%H | sed 's/^0//')
MIN=\$(date +%M | sed 's/^0//')
HOUR=\${HOUR:-0}
MIN=\${MIN:-0}
CUR_MIN=\$(( HOUR * 60 + MIN ))
NOW_EPOCH=\$(date +%s)

profiles=\$(uci show parental 2>/dev/null | grep "=profile" | cut -d. -f2 | cut -d= -f1)
[ -n "\$profiles" ] || exit 0

for sec in \$profiles; do
  enabled=\$(uci get parental.\$sec.is_enabled 2>/dev/null || echo "1")
  if [ "\$enabled" = "0" ]; then
    continue
  fi

  macs=\$(uci get parental.\$sec.mac 2>/dev/null)
  [ -n "\$macs" ] || continue

  is_paused=\$(uci get parental.\$sec.is_paused 2>/dev/null || echo "0")
  pause_exp=\$(uci get parental.\$sec.pause_expires_at 2>/dev/null || echo "0")
  if [ "\$is_paused" = "1" ] && [ "\$pause_exp" -gt 0 ] && [ "\$NOW_EPOCH" -ge "\$pause_exp" ]; then
    uci set parental.\$sec.is_paused='0'
    uci set parental.\$sec.pause_expires_at='0'
    uci commit parental
    is_paused="0"
  fi

  sched_enabled=\$(uci get parental.\$sec.schedule_enabled 2>/dev/null || echo "0")
  sched_blocked=0
  if [ "\$sched_enabled" = "1" ]; then
    b_h=\$(uci get parental.\$sec.schedule_block_hour 2>/dev/null || echo "22")
    b_m=\$(uci get parental.\$sec.schedule_block_min 2>/dev/null || echo "0")
    r_h=\$(uci get parental.\$sec.schedule_resume_hour 2>/dev/null || echo "7")
    r_m=\$(uci get parental.\$sec.schedule_resume_min 2>/dev/null || echo "0")
    b_h=\$(echo "\$b_h" | sed 's/^0//'); b_h=\${b_h:-0}
    b_m=\$(echo "\$b_m" | sed 's/^0//'); b_m=\${b_m:-0}
    r_h=\$(echo "\$r_h" | sed 's/^0//'); r_h=\${r_h:-0}
    r_m=\$(echo "\$r_m" | sed 's/^0//'); r_m=\${r_m:-0}
    b_min=\$(( b_h * 60 + b_m ))
    r_min=\$(( r_h * 60 + r_m ))

    days=\$(uci get parental.\$sec.schedule_days 2>/dev/null)
    day_match=0
    if [ -z "\$days" ]; then
      day_match=1
    else
      for d in \$days; do
        if [ "\$d" = "\$CUR_DAY" ]; then
          day_match=1
          break
        fi
      done
    fi

    if [ "\$day_match" = "1" ]; then
      if [ \$b_min -lt \$r_min ]; then
        if [ \$CUR_MIN -ge \$b_min ] && [ \$CUR_MIN -lt \$r_min ]; then
          sched_blocked=1
        fi
      elif [ \$b_min -gt \$r_min ]; then
        if [ \$CUR_MIN -ge \$b_min ] || [ \$CUR_MIN -lt \$r_min ]; then
          sched_blocked=1
        fi
      else
        sched_blocked=1
      fi
    fi
  fi

  daily_limit=\$(uci get parental.\$sec.daily_time_limit_minutes 2>/dev/null || echo "0")
  quota_blocked=0
  if [ "\$daily_limit" -gt 0 ]; then
    used_file="/tmp/parental_used_\${sec}"
    last_date=""
    used_mins=0
    if [ -f "\$used_file" ]; then
      content=\$(cat "\$used_file" 2>/dev/null)
      last_date=\$(echo "\$content" | cut -d: -f1)
      used_mins=\$(echo "\$content" | cut -d: -f2)
      used_mins=\${used_mins:-0}
    fi
    if [ "\$last_date" != "\$TODAY" ]; then
      used_mins=0
    fi

    is_active=0
    for m in \$macs; do
      if ip neigh show 2>/dev/null | grep -i "\$m" | grep -v -i "FAILED" >/dev/null 2>&1; then
        is_active=1
        break
      fi
    done

    if [ "\$is_active" = "1" ] && [ "\$sched_blocked" = "0" ] && [ "\$is_paused" = "0" ]; then
      used_mins=\$(( used_mins + 1 ))
      echo "\${TODAY}:\${used_mins}" > "\$used_file"
    fi

    if [ "\$used_mins" -ge "\$daily_limit" ]; then
      quota_blocked=1
    fi
  fi

  should_block=0
  if [ "\$is_paused" = "1" ] || [ "\$sched_blocked" = "1" ] || [ "\$quota_blocked" = "1" ]; then
    should_block=1
  fi

  for m in \$macs; do
    m_clean=\$(echo "\$m" | tr 'A-Z' 'a-z')
    if [ "\$should_block" = "1" ]; then
      if command -v nft >/dev/null 2>&1; then
        nft list chain inet fw4 forward 2>/dev/null | grep -i "\$m_clean" >/dev/null 2>&1 || {
          nft insert rule inet fw4 forward ether saddr "\$m_clean" drop >/dev/null 2>&1 || true
          nft insert rule inet fw4 forward ether daddr "\$m_clean" drop >/dev/null 2>&1 || true
        }
      fi
      if command -v iptables >/dev/null 2>&1; then
        iptables -C FORWARD -m mac --mac-source "\$m_clean" -j DROP >/dev/null 2>&1 || {
          iptables -I FORWARD 1 -m mac --mac-source "\$m_clean" -j DROP >/dev/null 2>&1 || true
        }
      fi
      for ip in \$(ip neigh show 2>/dev/null | grep -i "\$m_clean" | awk '{print \$1}'); do
        conntrack -D -s "\$ip" >/dev/null 2>&1 || true
        conntrack -D -d "\$ip" >/dev/null 2>&1 || true
      done
    else
      if command -v nft >/dev/null 2>&1; then
        nft -a list chain inet fw4 forward 2>/dev/null | grep -i "\$m_clean" | awk '{print \$NF}' | while read -r h; do
          [ -n "\$h" ] && nft delete rule inet fw4 forward handle "\$h" >/dev/null 2>&1 || true
        done
      fi
      if command -v iptables >/dev/null 2>&1; then
        while iptables -D FORWARD -m mac --mac-source "\$m_clean" -j DROP >/dev/null 2>&1; do :; done
      fi
    fi
  done
done
GUARD_EOF
chmod +x /usr/bin/parental_guard
mkdir -p /etc/crontabs
touch /etc/crontabs/root
grep -q "/usr/bin/parental_guard" /etc/crontabs/root 2>/dev/null || echo "* * * * * /bin/sh /usr/bin/parental_guard >/dev/null 2>&1" >> /etc/crontabs/root
/etc/init.d/cron enable 2>/dev/null || true
/etc/init.d/cron start 2>/dev/null || /etc/init.d/cron restart 2>/dev/null || /etc/init.d/crond restart 2>/dev/null || true
/bin/sh /usr/bin/parental_guard >/dev/null 2>&1 || true
''';

      final res = await systemExec(
        ipAddress,
        sysauth,
        useHttps,
        command: script,
      );
      final ok = _execSucceeded(res);
      if (!ok) {
        Logger.warning('saveParentalProfile script execution failed: $res');
        String detail = '';
        if (res is List && res.length > 1 && res[1] is Map) {
          final m = res[1] as Map;
          final errText = m['stderr']?.toString().trim() ?? '';
          if (errText.isNotEmpty) {
            detail = errText;
          }
        }
        if (detail.isNotEmpty) {
          throw Exception('Router command failed: $detail');
        }
      }
      return ok;
    } catch (e, stack) {
      Logger.exception('saveParentalProfile failed', e, stack);
      rethrow;
    }
  }

  @override
  Future<bool> deleteParentalProfile(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String profileId,
  }) async {
    try {
      final sec = profileId.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
      final script =
          '''
SEC="$sec"
T="p_tag_\$SEC"
uci delete parental.\$SEC 2>/dev/null || true
uci commit parental

# Remove all firewall rules for this profile (pause, schedule, dns redirect per-zone, dot block, etc.)
for fsec in \$(uci show firewall 2>/dev/null | grep -E '^firewall\\.parental_' | cut -d. -f2 | cut -d= -f1 | sort -u); do
  case "\$fsec" in
    *_\$SEC|*_\${SEC}_*)
      uci delete firewall.\$fsec 2>/dev/null || true ;;
  esac
done
uci commit firewall
/etc/init.d/firewall reload 2>/dev/null || true

sed -i "/parental_pause_\$SEC/d" /etc/crontabs/root 2>/dev/null || true

uci delete dhcp.\$T 2>/dev/null || true
for sec_h in \$(uci show dhcp 2>/dev/null | grep -E '=host' | grep "\\.mac=" | cut -d. -f2 | sort -u); do
  cur_tag=\$(uci get dhcp.\$sec_h.tag 2>/dev/null)
  if [ "\$cur_tag" = "\$T" ]; then
    uci delete dhcp.\$sec_h.tag 2>/dev/null || true
  fi
done
uci commit dhcp
/etc/init.d/dnsmasq restart 2>/dev/null || true
''';

      final res = await systemExec(
        ipAddress,
        sysauth,
        useHttps,
        command: script,
      );
      final ok = _execSucceeded(res);
      if (!ok) {
        Logger.warning('deleteParentalProfile script execution failed: $res');
      }
      return ok;
    } catch (e, stack) {
      Logger.exception('deleteParentalProfile failed', e, stack);
      rethrow;
    }
  }

  @override
  Future<Map<String, List<Map<String, String>>>>
  fetchWirelessHardwareCapabilities({
    required String sectionName,
    String? radioName,
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
  }) async {
    try {
      final targetDevice = sectionName.isNotEmpty
          ? sectionName
          : (radioName ?? 'wlan0');
      final encResult = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'iwinfo',
        method: 'encryption',
        params: {'device': targetDevice},
      );

      final cipherResult = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'iwinfo',
        method: 'ciphers',
        params: {'device': targetDevice},
      );

      final encList = <Map<String, String>>[];
      final cipherList = <Map<String, String>>[];

      if (encResult is List && encResult.length > 1 && encResult[0] == 0) {
        final data = encResult[1];
        if (data is Map<String, dynamic>) {
          final encs = data['encryption'] ?? data['encryptions'];
          if (encs is List) {
            for (final item in encs) {
              final val = item.toString().toLowerCase();
              encList.add({'value': val, 'label': _formatEncLabel(val)});
            }
          }
        }
      }

      if (cipherResult is List &&
          cipherResult.length > 1 &&
          cipherResult[0] == 0) {
        final data = cipherResult[1];
        if (data is Map<String, dynamic>) {
          final ciphers = data['ciphers'];
          if (ciphers is List) {
            for (final item in ciphers) {
              final val = item.toString().toLowerCase();
              cipherList.add({'value': val, 'label': _formatCipherLabel(val)});
            }
          }
        }
      }

      if (encList.isNotEmpty || cipherList.isNotEmpty) {
        return {
          'encryptions': encList.isNotEmpty ? encList : _fallbackEncryptions(),
          'ciphers': cipherList.isNotEmpty ? cipherList : _fallbackCiphers(),
        };
      }
    } catch (e) {
      Logger.debug(
        'fetchWirelessHardwareCapabilities failed for $sectionName: $e',
      );
    }
    return {
      'encryptions': _fallbackEncryptions(),
      'ciphers': _fallbackCiphers(),
    };
  }

  @override
  Future<Map<String, dynamic>> fetchWirelessRadioCapabilities({
    required String radioName,
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
  }) async {
    final result = <String, dynamic>{
      'countryCodes': <Map<String, String>>[],
      'channels': <String>[],
      'htModes': <String>[],
      'txPowers': <String>[],
    };
    try {
      final targetDevice = radioName.isNotEmpty ? radioName : 'wlan0';
      final responses = await Future.wait([
        callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'iwinfo',
          method: 'countrylist',
          params: {'device': targetDevice},
        ),
        callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'iwinfo',
          method: 'freqlist',
          params: {'device': targetDevice},
        ),
        callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'iwinfo',
          method: 'htmodelist',
          params: {'device': targetDevice},
        ),
        callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'iwinfo',
          method: 'txpowerlist',
          params: {'device': targetDevice},
        ),
      ]);

      final countryRes = responses[0];
      final freqRes = responses[1];
      final htRes = responses[2];
      final txRes = responses[3];

      // Parse countrylist
      final countries = <Map<String, String>>[];
      dynamic countryData;
      if (countryRes is List && countryRes.length > 1 && countryRes[0] == 0) {
        countryData = countryRes[1];
      }
      if (countryData is Map) {
        countryData = countryData['results'] ?? countryData['countrylist'];
      }
      if (countryData is List) {
        for (final item in countryData) {
          if (item is Map) {
            final code = (item['code'] ?? item['iso'] ?? item['country'])
                ?.toString()
                .toUpperCase();
            final name = (item['name'] ?? item['country'] ?? code)?.toString();
            if (code != null && code.isNotEmpty) {
              countries.add({
                'code': code,
                'label': name != null && name != code
                    ? '$code — $name'
                    : '$code — Country Code',
              });
            }
          } else if (item is String && item.isNotEmpty) {
            final code = item.toUpperCase();
            countries.add({'code': code, 'label': '$code — Country Code'});
          }
        }
      }
      if (countries.isNotEmpty) {
        result['countryCodes'] = countries;
      }

      // Parse freqlist / channellist
      final channels = <String>['auto'];
      dynamic freqData;
      if (freqRes is List && freqRes.length > 1 && freqRes[0] == 0) {
        freqData = freqRes[1];
      }
      if (freqData is Map) {
        freqData =
            freqData['results'] ??
            freqData['freqlist'] ??
            freqData['channellist'];
      }
      if (freqData is List) {
        for (final item in freqData) {
          if (item is Map && item['channel'] != null) {
            final ch = item['channel'].toString();
            if (!channels.contains(ch)) channels.add(ch);
          } else if (item != null) {
            final ch = item.toString();
            if (!channels.contains(ch)) channels.add(ch);
          }
        }
      }
      if (channels.length > 1) {
        result['channels'] = channels;
      }

      // Parse htmodelist
      final htModes = <String>[];
      dynamic htData;
      if (htRes is List && htRes.length > 1 && htRes[0] == 0) {
        htData = htRes[1];
      }
      if (htData is Map) {
        final resObj = htData['results'] ?? htData['htmodelist'];
        if (resObj is Map) {
          resObj.forEach((k, v) {
            if (v == true || v == 1 || v == '1') htModes.add(k.toString());
          });
        } else if (resObj is List) {
          htData = resObj;
        }
      }
      if (htData is List) {
        for (final item in htData) {
          if (item != null && item.toString().isNotEmpty) {
            htModes.add(item.toString());
          }
        }
      }
      if (htModes.isEmpty) {
        try {
          final infoRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'iwinfo',
            method: 'info',
            params: {'device': targetDevice},
          );
          if (infoRes is List &&
              infoRes.length > 1 &&
              infoRes[0] == 0 &&
              infoRes[1] is Map) {
            final infoMap = infoRes[1] as Map;
            final modesList = infoMap['htmodes'];
            if (modesList is List) {
              for (final item in modesList) {
                if (item != null && item.toString().isNotEmpty) {
                  htModes.add(item.toString());
                }
              }
            }
          }
        } catch (_) {}
      }

      if (htModes.isNotEmpty) {
        result['htModes'] = htModes;
      }

      // Parse txpowerlist
      final txPowers = <String>['auto'];
      dynamic txData;
      if (txRes is List && txRes.length > 1 && txRes[0] == 0) {
        txData = txRes[1];
      }
      if (txData is Map) {
        txData = txData['results'] ?? txData['txpowerlist'];
      }
      if (txData is List) {
        for (final item in txData) {
          if (item is Map && item['dbm'] != null) {
            final dbm = item['dbm'].toString();
            if (!txPowers.contains(dbm)) txPowers.add(dbm);
          } else if (item != null) {
            final pwr = item.toString();
            if (!txPowers.contains(pwr)) txPowers.add(pwr);
          }
        }
      }
      if (txPowers.length > 1) {
        result['txPowers'] = txPowers;
      }
    } catch (e) {
      Logger.debug('fetchWirelessRadioCapabilities failed for $radioName: $e');
    }
    return result;
  }

  List<Map<String, String>> _fallbackEncryptions() => [
    {'value': 'sae', 'label': 'WPA3-SAE (Personal / Strict)'},
    {'value': 'sae-mixed', 'label': 'WPA2/WPA3 Mixed (Transitional)'},
    {'value': 'psk2', 'label': 'WPA2-PSK (CCMP / AES)'},
    {'value': 'psk', 'label': 'WPA-PSK (Legacy / WPA1)'},
    {'value': 'owe', 'label': 'Enhanced Open (OWE)'},
    {'value': 'none', 'label': 'Open / No Encryption'},
  ];

  List<Map<String, String>> _fallbackCiphers() => [
    {'value': 'auto', 'label': 'Auto (Hardware Default)'},
    {'value': 'ccmp', 'label': 'CCMP (AES)'},
    {'value': 'gcmp256', 'label': 'GCMP-256 (High Security)'},
    {'value': 'gcmp128', 'label': 'GCMP-128'},
    {'value': 'tkip', 'label': 'TKIP (Legacy)'},
  ];

  String _formatEncLabel(String raw) {
    switch (raw) {
      case 'sae':
        return 'WPA3-SAE (Personal / Strict)';
      case 'psk2+ccmp':
      case 'psk2':
        return 'WPA2-PSK (CCMP / AES)';
      case 'psk+ccmp':
      case 'psk':
        return 'WPA-PSK (Legacy / WPA1)';
      case 'owe':
        return 'Enhanced Open (OWE)';
      case 'none':
        return 'Open / No Encryption';
      case 'sae-mixed':
      case 'psk2+sae':
        return 'WPA2/WPA3 Mixed (Transitional)';
      default:
        return raw.toUpperCase();
    }
  }

  String _formatCipherLabel(String raw) {
    switch (raw) {
      case 'auto':
        return 'Auto (Hardware Default)';
      case 'ccmp':
        return 'CCMP (AES)';
      case 'gcmp-256':
      case 'gcmp256':
        return 'GCMP-256 (High Security)';
      case 'gcmp-128':
      case 'gcmp128':
        return 'GCMP-128';
      case 'tkip':
        return 'TKIP (Legacy)';
      default:
        return raw.toUpperCase();
    }
  }

  @override
  Future<bool> addWirelessInterface(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String radioName,
    required String ssid,
    required String encryption,
    required String key,
    required String network,
    Map<String, String>? extraOptions,
  }) async {
    try {
      final addRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'add',
        params: {'config': 'wireless', 'type': 'wifi-iface'},
      );

      String? sectionName;
      if (addRes is List &&
          addRes.isNotEmpty &&
          addRes[0] == 0 &&
          addRes.length > 1) {
        final data = addRes[1];
        if (data is Map && data['section'] != null) {
          sectionName = data['section'].toString();
        } else if (data is String) {
          sectionName = data;
        }
      }

      if (sectionName == null || sectionName.isEmpty) {
        return false;
      }

      // Immediately rename anonymous cfg###### section to wifinet# to prevent
      // LuCI "Wireless configuration migration" dialog on next UI visit.
      final namedSection = await _nextWifinetName(ipAddress, sysauth, useHttps);
      final renamed = await _renameUciSection(
        ipAddress,
        sysauth,
        useHttps,
        'wireless',
        sectionName,
        namedSection,
      );
      if (renamed) sectionName = namedSection;

      final values = <String, String>{
        'device': radioName,
        'mode': 'ap',
        'network': network,
        'ssid': ssid,
        'encryption': encryption,
        'disabled': '0',
      };
      if (encryption != 'none' && key.isNotEmpty) {
        values['key'] = key;
      }
      if (encryption == 'sae' || encryption == 'sae-mixed') {
        values['ieee80211w'] = encryption == 'sae' ? '2' : '1';
      }
      if (extraOptions != null) {
        values.addAll(extraOptions);
      }

      final setRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'set',
        params: {
          'config': 'wireless',
          'section': sectionName,
          'values': values,
        },
      );

      if (setRes is List && setRes.isNotEmpty && setRes[0] != 0) {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
        return false;
      }

      final applyRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'apply',
        params: {'rollback': true, 'timeout': 30},
      );
      if (applyRes is List &&
          applyRes.isNotEmpty &&
          (applyRes[0] == 0 || applyRes[0] == 5)) {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'confirm',
        );
        return true;
      }
      await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
      return false;
    } catch (e, stack) {
      Logger.exception(
        'addWirelessInterface failed for radio $radioName',
        e,
        stack,
      );
      await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
      return false;
    }
  }

  @override
  Future<bool> deleteWirelessInterface(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionName,
  }) async {
    try {
      final delRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'delete',
        params: {'config': 'wireless', 'section': sectionName},
      );

      if (delRes is List && delRes.isNotEmpty && delRes[0] != 0) {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
        return false;
      }

      final applyRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'apply',
        params: {'rollback': false},
      );
      if (applyRes is List && applyRes.isNotEmpty && applyRes[0] == 0) {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'confirm',
        );
        return true;
      }
      await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
      return false;
    } catch (e, stack) {
      Logger.exception(
        'deleteWirelessInterface failed for $sectionName',
        e,
        stack,
      );
      await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
      return false;
    }
  }

  @override
  Future<bool> updateInterfaceDhcpConfig(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String interface,
    required Map<String, dynamic> values,
  }) async {
    try {
      final getRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'dhcp'},
      );
      String? matchedSection;
      if (getRes is List && getRes.length > 1 && getRes[0] == 0) {
        final uciData = getRes[1];
        final valuesMap = (uciData is Map && uciData['values'] is Map)
            ? uciData['values'] as Map
            : (uciData is Map ? uciData : {});
        for (final entry in valuesMap.entries) {
          final val = entry.value;
          if (val is Map &&
              val['.type'] == 'dhcp' &&
              (val['interface'] == interface || entry.key == interface)) {
            matchedSection = entry.key.toString();
            break;
          }
        }
      }
      final String sectionName =
          (matchedSection != null && matchedSection.isNotEmpty)
          ? matchedSection
          : interface;
      if (matchedSection == null || matchedSection.isEmpty) {
        await _ensureUciSection(
          ipAddress,
          sysauth,
          useHttps,
          'dhcp',
          sectionName,
          'dhcp',
          {'interface': interface},
        );
      }
      final strValues = <String, dynamic>{};
      values.forEach((k, v) {
        if (v != null) {
          strValues[k] = v is String ? v : v.toString();
        }
      });
      final setRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'set',
        params: {'config': 'dhcp', 'section': sectionName, 'values': strValues},
      );
      if (setRes is List && setRes.isNotEmpty && setRes[0] != 0) {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
        return false;
      }
      final applyRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'apply',
        params: {'rollback': true, 'timeout': 30},
      );
      if (applyRes is List &&
          applyRes.isNotEmpty &&
          (applyRes[0] == 0 || applyRes[0] == 5)) {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'confirm',
        );
        return true;
      }
      await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
      return false;
    } catch (e, stack) {
      Logger.exception(
        'updateInterfaceDhcpConfig failed for $interface',
        e,
        stack,
      );
      await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
      return false;
    }
  }

  Future<bool> _ensureUciSection(
    String ipAddress,
    String sysauth,
    bool useHttps,
    String config,
    String section,
    String type,
    Map<String, dynamic> values,
  ) async {
    try {
      final setRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'set',
        params: {'config': config, 'section': section, 'values': values},
      );
      if (setRes is List && setRes.isNotEmpty && setRes[0] == 0) {
        return true;
      }
      final addRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'add',
        params: {
          'config': config,
          'type': type,
          'name': section,
          'values': values,
        },
      );
      return addRes is List && addRes.isNotEmpty && addRes[0] == 0;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> provisionGuestNetwork(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String radioName,
    required String ssid,
    required String encryption,
    required String key,
    String guestIp = '192.168.2.1',
    bool isolateClients = true,
    String network = 'guest',
    // Advanced radio settings
    String? country,
    String? channel,
    String? htMode,
    String? txPower,
    // Fast roaming (802.11r/k/v)
    bool ieee80211r = false,
    bool ftOverDs = false,
    bool ftPskGenerateLocal = false,
    String? mobilityDomain,
    // Wireless advanced settings
    bool wmm = true,
    bool hidden = false,
    int? dtimPeriod,
    int? gtkRekey,
    int? inactivityLimit,
    int? maxListenInterval,
    bool disassocLowAck = true,
    bool multicastToUnicast = false,
    bool wds = false,
    // MAC filtering
    String? macfilter,
    List<String>? maclist,
  }) async {
    try {
      // Step 1 & 2: Configure network and DHCP only if creating the default 'guest' network
      // If using a different network, assume it already exists with proper DHCP/firewall config
      if (network == 'guest') {
        // Configure /etc/config/network interface 'guest'
        await _ensureUciSection(
          ipAddress,
          sysauth,
          useHttps,
          'network',
          'guest',
          'interface',
          {'proto': 'static', 'ipaddr': guestIp, 'netmask': '255.255.255.0'},
        );

        // Configure /etc/config/dhcp section 'guest'
        await _ensureUciSection(
          ipAddress,
          sysauth,
          useHttps,
          'dhcp',
          'guest',
          'dhcp',
          {
            'interface': 'guest',
            'start': '100',
            'limit': '150',
            'leasetime': '12h',
          },
        );

        // Step 3: Configure /etc/config/firewall zone and forwarding for guest
        // Use REJECT for input to prevent guests from accessing router gateway / LuCI / SSH
        await _ensureUciSection(
          ipAddress,
          sysauth,
          useHttps,
          'firewall',
          'zone_guest',
          'zone',
          {
            'name': 'guest',
            'network': ['guest'],
            'input': 'REJECT',
            'output': 'ACCEPT',
            'forward': 'REJECT',
          },
        );

        // Allow essential DHCP (UDP 67) for guest devices
        await _ensureUciSection(
          ipAddress,
          sysauth,
          useHttps,
          'firewall',
          'rule_guest_dhcp',
          'rule',
          {
            'name': 'Allow-Guest-DHCP',
            'src': 'guest',
            'proto': 'udp',
            'dest_port': '67',
            'target': 'ACCEPT',
          },
        );

        // Allow essential DNS (UDP/TCP 53) for guest devices
        await _ensureUciSection(
          ipAddress,
          sysauth,
          useHttps,
          'firewall',
          'rule_guest_dns',
          'rule',
          {
            'name': 'Allow-Guest-DNS',
            'src': 'guest',
            'proto': 'tcpudp',
            'dest_port': '53',
            'target': 'ACCEPT',
          },
        );

        // Forward guest traffic to WAN for internet access
        await _ensureUciSection(
          ipAddress,
          sysauth,
          useHttps,
          'firewall',
          'fwd_guest_wan',
          'forwarding',
          {'src': 'guest', 'dest': 'wan'},
        );
      }

      // Step 4: Add wireless interface for guest SSID
      final addWifiRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'add',
        params: {'config': 'wireless', 'type': 'wifi-iface'},
      );

      String? sectionName;
      if (addWifiRes is List &&
          addWifiRes.isNotEmpty &&
          addWifiRes[0] == 0 &&
          addWifiRes.length > 1) {
        final data = addWifiRes[1];
        if (data is Map && data['section'] != null) {
          sectionName = data['section'].toString();
        } else if (data is String) {
          sectionName = data;
        }
      }

      if (sectionName == null || sectionName.isEmpty) {
        return false;
      }

      // Immediately rename anonymous cfg###### section to wifinet# to prevent
      // LuCI "Wireless configuration migration" dialog on next UI visit.
      final namedGuestSection = await _nextWifinetName(
        ipAddress,
        sysauth,
        useHttps,
      );
      final guestRenamed = await _renameUciSection(
        ipAddress,
        sysauth,
        useHttps,
        'wireless',
        sectionName,
        namedGuestSection,
      );
      if (guestRenamed) sectionName = namedGuestSection;

      final wifiValues = <String, String>{
        'device': radioName,
        'mode': 'ap',
        'network': network,
        'ssid': ssid,
        'encryption': encryption,
        'isolate': isolateClients ? '1' : '0',
        'disabled': '0',
      };

      // Add advanced radio settings
      if (country != null && country.isNotEmpty) {
        wifiValues['country'] = country;
      }
      if (channel != null && channel.isNotEmpty) {
        wifiValues['channel'] = channel;
      }
      if (htMode != null && htMode.isNotEmpty) {
        wifiValues['htmode'] = htMode;
      }
      if (txPower != null && txPower.isNotEmpty && txPower != 'auto') {
        wifiValues['txpower'] = txPower;
      }

      // Add encryption and key
      if (encryption != 'none' && key.isNotEmpty) {
        wifiValues['key'] = key;
      }

      // Handle PMF (ieee80211w) for SAE/SAE-mixed and 802.11r
      if (encryption == 'sae' || encryption == 'sae-mixed' || ieee80211r) {
        if (encryption == 'sae') {
          wifiValues['ieee80211w'] = '2'; // Required for WPA3-SAE
        } else if (encryption == 'sae-mixed' || ieee80211r) {
          wifiValues['ieee80211w'] =
              '1'; // Optional for transitional or 802.11r
        }
      }

      // Fast roaming (802.11r/k/v)
      if (ieee80211r) {
        wifiValues['ieee80211r'] = '1';
        if (ftOverDs) wifiValues['ft_over_ds'] = '1';
        if (ftPskGenerateLocal) wifiValues['ft_psk_generate_local'] = '1';
        if (mobilityDomain != null && mobilityDomain.isNotEmpty) {
          wifiValues['mobility_domain'] = mobilityDomain;
        }
      }

      // Wireless advanced settings
      wifiValues['wmm'] = wmm ? '1' : '0';
      wifiValues['hidden'] = hidden ? '1' : '0';

      if (dtimPeriod != null) {
        wifiValues['dtim_period'] = dtimPeriod.toString();
      }
      if (gtkRekey != null) {
        wifiValues['gtk_rekey'] = gtkRekey.toString();
      }
      if (inactivityLimit != null) {
        wifiValues['inactivity_limit'] = inactivityLimit.toString();
      }
      if (maxListenInterval != null) {
        wifiValues['max_listen_interval'] = maxListenInterval.toString();
      }
      wifiValues['disassoc_low_ack'] = disassocLowAck ? '1' : '0';
      wifiValues['multicast_to_unicast'] = multicastToUnicast ? '1' : '0';
      wifiValues['wds'] = wds ? '1' : '0';

      // MAC filtering
      if (macfilter != null && macfilter.isNotEmpty && macfilter != 'disable') {
        wifiValues['macfilter'] = macfilter;
        if (maclist != null && maclist.isNotEmpty) {
          wifiValues['maclist'] = maclist.join(' ');
        }
      }

      await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'set',
        params: {
          'config': 'wireless',
          'section': sectionName,
          'values': wifiValues,
        },
      );

      // Step 5: Execute cross-config atomic apply and immediately confirm to persist changes
      final applyRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'apply',
        params: {'rollback': false},
      );
      if (applyRes is List && applyRes.isNotEmpty && applyRes[0] == 0) {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'confirm',
        );
        return true;
      }

      // Revert staged changes across modified configs on failure
      for (final cfg in ['wireless', 'firewall', 'dhcp', 'network']) {
        await uciRevert(ipAddress, sysauth, useHttps, config: cfg);
      }
      return false;
    } catch (e, stack) {
      Logger.exception(
        'provisionGuestNetwork failed for radio $radioName',
        e,
        stack,
      );
      for (final cfg in ['wireless', 'firewall', 'dhcp', 'network']) {
        await uciRevert(ipAddress, sysauth, useHttps, config: cfg);
      }
      return false;
    }
  }

  @override
  Future<bool> setWifiAccessControl(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required Map<String, List<String>> maclistByIface,
    required Map<String, String> macfilterByIface,
  }) async {
    try {
      final allSections = {...maclistByIface.keys, ...macfilterByIface.keys};
      for (final section in allSections) {
        final values = <String, dynamic>{};
        if (macfilterByIface.containsKey(section)) {
          values['macfilter'] = macfilterByIface[section]!;
        }
        if (maclistByIface.containsKey(section)) {
          values['maclist'] = maclistByIface[section]!;
        }

        final res = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'set',
          params: {'config': 'wireless', 'section': section, 'values': values},
        );
        if (res is List && res.isNotEmpty && res[0] != 0) {
          await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
          return false;
        }
      }

      final applyRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'apply',
        params: {'rollback': false},
      );
      if (applyRes is List && applyRes.isNotEmpty && applyRes[0] == 0) {
        return true;
      }
      await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
      return false;
    } catch (e, stack) {
      Logger.exception('setWifiAccessControl failed', e, stack);
      await uciRevert(ipAddress, sysauth, useHttps, config: 'wireless');
      return false;
    }
  }

  @override
  Future<bool> confirmWifiAccessControl(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'confirm',
        params: {},
      );
      return res is List && res.isNotEmpty && res[0] == 0;
    } catch (e, stack) {
      Logger.exception('confirmWifiAccessControl failed', e, stack);
      return false;
    }
  }

  @override
  Future<bool> revertWifiAccessControl(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required Map<String, List<String>> maclistByIface,
    required Map<String, String> macfilterByIface,
  }) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'revert',
        params: {'config': 'wireless'},
      );

      // Fallback: If uci revert didn't clean everything, explicitly re-apply prior state
      final allSections = {...maclistByIface.keys, ...macfilterByIface.keys};
      for (final section in allSections) {
        final values = <String, dynamic>{};
        if (macfilterByIface.containsKey(section)) {
          values['macfilter'] = macfilterByIface[section]!;
        }
        if (maclistByIface.containsKey(section)) {
          values['maclist'] = maclistByIface[section]!;
        }
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'set',
          params: {'config': 'wireless', 'section': section, 'values': values},
        );
      }
      await uciCommit(ipAddress, sysauth, useHttps, config: 'wireless');
      final reloadRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/sbin/wifi',
          'params': ['reload'],
        },
      );

      return res is List &&
          res.isNotEmpty &&
          res[0] == 0 &&
          _execSucceeded(reloadRes);
    } catch (e, stack) {
      Logger.exception('revertWifiAccessControl failed', e, stack);
      return false;
    }
  }

  static const String fullAclJson = '''{
  "yet-another-luci-app": {
    "description": "Yet Another LuCI App Permissions",
    "read": {
      "cgi-io": [ "backup", "download", "exec" ],
      "file": {
        "/": [ "list" ],
        "/*": [ "list" ],
        "/etc/config/*": [ "read" ],
        "/etc/openwrt_release": [ "read" ],
        "/etc/os-release": [ "read" ],
        "/etc/board.json": [ "read" ],
        "/etc/crontabs/root": [ "read" ],
        "/etc/dropbear/authorized_keys": [ "read" ],
        "/proc/*": [ "read" ],
        "/proc/sys/net/*": [ "read" ],
        "/sys/*": [ "read" ],
        "/tmp/*": [ "read" ],
        "/dev/mtdblock*": [ "read" ],
        "/bin/*": [ "exec" ],
        "/sbin/*": [ "exec" ],
        "/usr/bin/*": [ "exec" ],
        "/usr/sbin/*": [ "exec" ],
        "/usr/libexec/*": [ "exec" ],
        "/bin/sh": [ "exec" ],
        "/bin/ping": [ "exec" ],
        "/bin/traceroute": [ "exec" ],
        "/bin/dmesg": [ "exec" ],
        "/bin/cat": [ "exec" ],
        "/bin/df": [ "exec" ],
        "/bin/free": [ "exec" ],
        "/bin/grep": [ "exec" ],
        "/bin/tar": [ "exec" ],
        "/bin/dd": [ "exec" ],
        "/bin/rm": [ "exec" ],
        "/sbin/ip": [ "exec" ],
        "/sbin/wifi": [ "exec" ],
        "/sbin/reboot": [ "exec" ],
        "/sbin/sysupgrade": [ "exec" ],
        "/sbin/firstboot": [ "exec" ],
        "/sbin/logread": [ "exec" ],
        "/usr/bin/nslookup": [ "exec" ],
        "/usr/bin/speedtest": [ "exec" ],
        "/usr/bin/speedtest-netperf": [ "exec" ],
        "/usr/bin/curl": [ "exec" ],
        "/usr/bin/wget": [ "exec" ],
        "/usr/bin/iperf3": [ "exec" ],
        "/usr/bin/top": [ "exec" ],
        "/usr/bin/etherwake": [ "exec" ],
        "/usr/bin/wol": [ "exec" ],
        "/usr/bin/nextdns": [ "exec" ],
        "/usr/bin/cloudflared": [ "exec" ],
        "/usr/bin/tailscale": [ "exec" ],
        "/usr/sbin/tailscale": [ "exec" ],
        "/usr/sbin/mwan3": [ "exec" ],
        "/usr/sbin/adblock": [ "exec" ],
        "/usr/sbin/logread": [ "exec" ],
        "/usr/libexec/package-manager-call": [ "exec" ]
      },
      "uci": [
        "*",
        "adblock",
        "attendedsysupgrade",
        "cloudflared",
        "ddns",
        "dhcp",
        "dropbear",
        "etherwake",
        "firewall",
        "fstab",
        "luci",
        "mwan3",
        "network",
        "nextdns",
        "openclash",
        "openvpn",
        "overview",
        "parental",
        "passwall",
        "shadowsocks",
        "simple-adblock",
        "snmpd",
        "sqm",
        "system",
        "tailscale",
        "tinyproxy",
        "ttyd",
        "uhttpd",
        "upnpd",
        "v2ray",
        "watchcat",
        "wireguard",
        "wireless",
        "wol",
        "xray"
      ],
      "ubus": {
        "*": [ "*" ],
        "file": [ "*" ],
        "hostapd.*": [ "*" ],
        "iwinfo": [ "*" ],
        "log": [ "*" ],
        "luci": [ "*" ],
        "luci-rpc": [ "*" ],
        "luci.temp-status": [ "*" ],
        "network": [ "*" ],
        "network.*": [ "*" ],
        "rc": [ "*" ],
        "service": [ "*" ],
        "session": [ "*" ],
        "sqm": [ "*" ],
        "system": [ "*" ],
        "uci": [ "*" ]
      }
    },
    "write": {
      "cgi-io": [ "backup", "download", "exec", "upload" ],
      "file": {
        "/bin/*": [ "exec" ],
        "/sbin/*": [ "exec" ],
        "/usr/bin/*": [ "exec" ],
        "/usr/sbin/*": [ "exec" ],
        "/usr/libexec/*": [ "exec" ],
        "/bin/sh": [ "exec" ],
        "/bin/ping": [ "exec" ],
        "/bin/traceroute": [ "exec" ],
        "/bin/dmesg": [ "exec" ],
        "/bin/cat": [ "exec" ],
        "/bin/df": [ "exec" ],
        "/bin/free": [ "exec" ],
        "/bin/grep": [ "exec" ],
        "/bin/tar": [ "exec" ],
        "/bin/dd": [ "exec" ],
        "/bin/rm": [ "exec" ],
        "/sbin/ip": [ "exec" ],
        "/sbin/wifi": [ "exec" ],
        "/sbin/reboot": [ "exec" ],
        "/sbin/sysupgrade": [ "exec" ],
        "/sbin/firstboot": [ "exec" ],
        "/sbin/logread": [ "exec" ],
        "/usr/bin/nslookup": [ "exec" ],
        "/usr/bin/speedtest": [ "exec" ],
        "/usr/bin/speedtest-netperf": [ "exec" ],
        "/usr/bin/curl": [ "exec" ],
        "/usr/bin/wget": [ "exec" ],
        "/usr/bin/iperf3": [ "exec" ],
        "/usr/bin/top": [ "exec" ],
        "/usr/bin/etherwake": [ "exec" ],
        "/usr/bin/wol": [ "exec" ],
        "/usr/bin/nextdns": [ "exec" ],
        "/usr/bin/cloudflared": [ "exec" ],
        "/usr/bin/tailscale": [ "exec" ],
        "/usr/sbin/tailscale": [ "exec" ],
        "/usr/sbin/mwan3": [ "exec" ],
        "/usr/sbin/adblock": [ "exec" ],
        "/usr/sbin/logread": [ "exec" ],
        "/usr/libexec/package-manager-call": [ "exec" ],
        "/etc/crontabs/root": [ "write" ],
        "/etc/dropbear/authorized_keys": [ "write" ],
        "/etc/config/*": [ "write" ],
        "/tmp/*": [ "write" ]
      },
      "uci": [
        "*",
        "adblock",
        "attendedsysupgrade",
        "cloudflared",
        "ddns",
        "dhcp",
        "dropbear",
        "etherwake",
        "firewall",
        "fstab",
        "luci",
        "mwan3",
        "network",
        "nextdns",
        "openclash",
        "openvpn",
        "overview",
        "parental",
        "passwall",
        "shadowsocks",
        "simple-adblock",
        "snmpd",
        "sqm",
        "system",
        "tailscale",
        "tinyproxy",
        "ttyd",
        "uhttpd",
        "upnpd",
        "v2ray",
        "watchcat",
        "wireguard",
        "wireless",
        "wol",
        "xray"
      ],
      "ubus": {
        "*": [ "*" ],
        "file": [ "*" ],
        "hostapd.*": [ "*" ],
        "iwinfo": [ "*" ],
        "log": [ "*" ],
        "luci": [ "*" ],
        "luci-rpc": [ "*" ],
        "luci.temp-status": [ "*" ],
        "network": [ "*" ],
        "network.*": [ "*" ],
        "rc": [ "*" ],
        "service": [ "*" ],
        "session": [ "*" ],
        "sqm": [ "*" ],
        "system": [ "*" ],
        "uci": [ "*" ]
      }
    }
  }
}''';

  static String getPermissionsFixScript({bool deferRpcdRestart = false}) {
    final restartStep = deferRpcdRestart
        ? '(trap \'\' HUP; sleep 1; /etc/init.d/rpcd restart >/dev/null 2>&1 || /etc/init.d/rpcd reload >/dev/null 2>&1) </dev/null >/dev/null 2>&1 &'
        : '/etc/init.d/rpcd restart 2>/dev/null || /etc/init.d/rpcd reload 2>/dev/null || { echo "YALA_RPCD_RESTART_FAILED" >&2; exit 1; }';
    final uhttpdRestartStep = deferRpcdRestart
        ? '(trap \'\' HUP; sleep 1; /etc/init.d/uhttpd restart >/dev/null 2>&1 || /etc/init.d/uhttpd reload >/dev/null 2>&1) </dev/null >/dev/null 2>&1 &'
        : '/etc/init.d/uhttpd restart >/dev/null 2>&1 || /etc/init.d/uhttpd reload >/dev/null 2>&1 || true';

    return '''
if ! touch /usr/share/rpcd/acl.d/.write_test 2>/dev/null; then
  mkdir -p /tmp/rpcd_acl_backup
  cp -p /usr/share/rpcd/acl.d/*.json /tmp/rpcd_acl_backup/ 2>/dev/null || true
  mount -t tmpfs tmpfs /usr/share/rpcd/acl.d 2>/dev/null || true
  cp -p /tmp/rpcd_acl_backup/*.json /usr/share/rpcd/acl.d/ 2>/dev/null || true
  rm -rf /tmp/rpcd_acl_backup 2>/dev/null || true
fi
rm -f /usr/share/rpcd/acl.d/.write_test 2>/dev/null || true
if ! mkdir -p /usr/share/rpcd/acl.d/; then
  echo "YALA_ACL_WRITE_FAILED" >&2
  exit 1
fi
cat << 'EOF' > /usr/share/rpcd/acl.d/yet-another-luci-app.json
$fullAclJson
EOF
if [ \$? -ne 0 ] || [ ! -s /usr/share/rpcd/acl.d/yet-another-luci-app.json ]; then
  echo "YALA_ACL_WRITE_FAILED" >&2
  exit 1
fi
chmod 0644 /usr/share/rpcd/acl.d/yet-another-luci-app.json 2>/dev/null || true
_yala_pkgs="rpcd-mod-luci rpcd-mod-iwinfo luci-mod-status"
_yala_has_uhttpd=0
_yala_ubus_was_present=0
if command -v uhttpd >/dev/null 2>&1 || [ -x /usr/sbin/uhttpd ] || [ -f /etc/config/uhttpd ]; then
  _yala_ps="\$(ps w 2>/dev/null || ps 2>/dev/null || true)"
  if ! [ -x /etc/init.d/nginx ] || ! printf '%s\\n' "\$_yala_ps" | grep -q '[n]ginx' || printf '%s\\n' "\$_yala_ps" | grep -q '[u]httpd'; then
    _yala_has_uhttpd=1
    _yala_pkgs="\$_yala_pkgs uhttpd-mod-ubus"
    if [ -f /usr/lib/uhttpd_ubus.so ]; then
      _yala_ubus_was_present=1
    fi
  fi
fi
_yala_missing=""
if command -v apk >/dev/null 2>&1; then
  for _p in \$_yala_pkgs; do
    apk info -e "\$_p" >/dev/null 2>&1 || _yala_missing="\$_yala_missing \$_p"
  done
  if [ -n "\$_yala_missing" ]; then
    apk update || true
    apk add \$_yala_missing >/dev/null 2>&1 || for _p in \$_yala_missing; do apk add "\$_p" || true; done
  fi
else
  for _p in \$_yala_pkgs; do
    [ -n "\$(opkg list-installed "\$_p" 2>/dev/null)" ] || _yala_missing="\$_yala_missing \$_p"
  done
  if [ -n "\$_yala_missing" ]; then
    opkg update || true
    opkg install \$_yala_missing >/dev/null 2>&1 || for _p in \$_yala_missing; do opkg install "\$_p" || true; done
  fi
fi
if [ "\$_yala_has_uhttpd" -eq 1 ] && [ "\$_yala_ubus_was_present" -eq 0 ] && [ -f /usr/lib/uhttpd_ubus.so ]; then
  if command -v uci >/dev/null 2>&1; then
    if uci -q get uhttpd.main >/dev/null 2>&1 && [ "\$(uci -q get uhttpd.main.ubus_prefix 2>/dev/null || true)" != "/ubus" ]; then
      uci set uhttpd.main.ubus_prefix='/ubus' 2>/dev/null && uci commit uhttpd 2>/dev/null || true
    fi
  fi
  if [ -x /etc/init.d/uhttpd ]; then
    $uhttpdRestartStep
  fi
fi
$restartStep
'''
        .replaceAll('\r\n', '\n');
  }

  /// POSIX sh setup script executed over SSH when HTTP `/ubus` endpoints return 404/405.
  /// Installs `uhttpd-mod-ubus` (and optionally full YALA ACL + recommended packages),
  /// verifies `uhttpd` `ubus_prefix`, restarts services, and emits structured `YALA_*`
  /// diagnostics on failure.
  static String getUhttpdModUbusSetupScript({
    required bool includeFullPermissionsAndPackages,
  }) {
    final fullSetupBlock = includeFullPermissionsAndPackages
        ? '''
if ! touch /usr/share/rpcd/acl.d/.write_test 2>/dev/null; then
  mkdir -p /tmp/rpcd_acl_backup
  cp -p /usr/share/rpcd/acl.d/*.json /tmp/rpcd_acl_backup/ 2>/dev/null || true
  mount -t tmpfs tmpfs /usr/share/rpcd/acl.d 2>/dev/null || true
  cp -p /tmp/rpcd_acl_backup/*.json /usr/share/rpcd/acl.d/ 2>/dev/null || true
  rm -rf /tmp/rpcd_acl_backup 2>/dev/null || true
fi
rm -f /usr/share/rpcd/acl.d/.write_test 2>/dev/null || true
if ! mkdir -p /usr/share/rpcd/acl.d/; then
  _yala_cleanup
  echo "YALA_ACL_WRITE_FAILED" >&2
  exit 1
fi
cat << 'EOF' > /usr/share/rpcd/acl.d/yet-another-luci-app.json
$fullAclJson
EOF
if [ \$? -ne 0 ] || [ ! -s /usr/share/rpcd/acl.d/yet-another-luci-app.json ]; then
  _yala_cleanup
  echo "YALA_ACL_WRITE_FAILED" >&2
  exit 1
fi
chmod 0644 /usr/share/rpcd/acl.d/yet-another-luci-app.json 2>/dev/null || true
_yala_extra_missing=""
for _p in rpcd-mod-luci rpcd-mod-iwinfo luci-mod-status; do
  if [ "\$_yala_pkg_mgr" = "apk" ]; then
    apk info -e "\$_p" >/dev/null 2>&1 || _yala_extra_missing="\$_yala_extra_missing \$_p"
  else
    [ -n "\$(opkg list-installed "\$_p" 2>/dev/null)" ] || _yala_extra_missing="\$_yala_extra_missing \$_p"
  fi
done
_yala_failed_extras=""
if [ -n "\$_yala_extra_missing" ]; then
  if [ "\$_yala_upd_done" -eq 0 ]; then
    if [ "\$_yala_pkg_mgr" = "apk" ]; then
      apk update >/dev/null 2>&1 || true
    else
      opkg update >/dev/null 2>&1 || true
    fi
    _yala_upd_done=1
  fi
  if [ "\$_yala_pkg_mgr" = "apk" ]; then
    if ! apk add \$_yala_extra_missing >/dev/null 2>&1; then
      for _p in \$_yala_extra_missing; do
        apk add "\$_p" >/dev/null 2>&1 || _yala_failed_extras="\$_yala_failed_extras \$_p"
      done
    fi
  else
    if ! opkg install \$_yala_extra_missing >/dev/null 2>&1; then
      for _p in \$_yala_extra_missing; do
        opkg install "\$_p" >/dev/null 2>&1 || _yala_failed_extras="\$_yala_failed_extras \$_p"
      done
    fi
  fi
fi
if [ -n "\$_yala_failed_extras" ]; then
  echo "YALA_WARN_EXTRA_PKGS:\$_yala_failed_extras"
fi
if [ -x /etc/init.d/rpcd ]; then
  if ! _yala_rpcd_out="\$(/etc/init.d/rpcd restart 2>&1 || /etc/init.d/rpcd reload 2>&1)"; then
    _yala_cleanup
    echo "YALA_RPCD_RESTART_FAILED: \$_yala_rpcd_out" >&2
    exit 1
  fi
else
  _yala_cleanup
  echo "YALA_RPCD_MISSING" >&2
  exit 1
fi
'''
        : '''
if [ -x /etc/init.d/rpcd ]; then
  /etc/init.d/rpcd reload >/dev/null 2>&1 || true
fi
''';

    return '''
_yala_log="/tmp/yala_ubus_setup_\$\$.log"
rm -f "\$_yala_log" 2>/dev/null || true
_yala_cleanup() {
  rm -f "\$_yala_log" "/etc/.yala_rw_test_\$\$" 2>/dev/null || true
}
if [ "\$(id -u)" -ne 0 ]; then
  _yala_cleanup
  echo "YALA_NOT_ROOT" >&2
  exit 1
fi
_yala_ps="\$(ps w 2>/dev/null || ps 2>/dev/null || true)"
if ! command -v uhttpd >/dev/null 2>&1 && [ ! -x /usr/sbin/uhttpd ] && [ ! -f /etc/config/uhttpd ]; then
  _yala_cleanup
  echo "YALA_WEB_SERVER_NOT_UHTTPD" >&2
  exit 1
fi
if [ -x /etc/init.d/nginx ] && printf '%s\\n' "\$_yala_ps" | grep -q '[n]ginx' && ! printf '%s\\n' "\$_yala_ps" | grep -q '[u]httpd'; then
  _yala_cleanup
  echo "YALA_WEB_SERVER_NOT_UHTTPD" >&2
  exit 1
fi
_yala_pkg_mgr=""
if command -v apk >/dev/null 2>&1; then
  _yala_pkg_mgr="apk"
elif command -v opkg >/dev/null 2>&1; then
  _yala_pkg_mgr="opkg"
else
  _yala_cleanup
  echo "YALA_NO_PKG_MANAGER" >&2
  exit 1
fi
_yala_has_ubus_mod=0
if [ "\$_yala_pkg_mgr" = "apk" ]; then
  apk info -e uhttpd-mod-ubus >/dev/null 2>&1 && _yala_has_ubus_mod=1
else
  [ -n "\$(opkg list-installed uhttpd-mod-ubus 2>/dev/null)" ] && _yala_has_ubus_mod=1
fi
[ -f /usr/lib/uhttpd_ubus.so ] && _yala_has_ubus_mod=1
_yala_classify_pkg_err() {
  _yala_upd_rc="\$1"
  _yala_msg="\$(grep -i -E 'error|fail|cannot|unknown|unable|space|read-only|rofs|erofs|lock|wget|ssl|tls|cert|404|403|address|resolve|timed out|refused|signature|sig_check' "\$_yala_log" 2>/dev/null | tail -n 4 | tr '\\n\\r\\t' '   ' | tr -s ' ' | cut -c1-280)"
  if [ -z "\$_yala_msg" ]; then
    _yala_msg="\$(tail -n 4 "\$_yala_log" 2>/dev/null | tr '\\n\\r\\t' '   ' | tr -s ' ' | cut -c1-280)"
  fi
  if printf '%s' "\$_yala_msg" | grep -q -i -E 'could not lock|already locked|resource temporarily unavailable|opkg\\.lock'; then
    _yala_cleanup
    echo "YALA_PKG_LOCKED: \$_yala_msg" >&2
    exit 1
  fi
  if printf '%s' "\$_yala_msg" | grep -q -i -E 'read-only file system|read-only filesystem|erofs'; then
    _yala_cleanup
    echo "YALA_READONLY_FS: \$_yala_msg" >&2
    exit 1
  fi
  if printf '%s' "\$_yala_msg" | grep -q -i -E 'no space left|not enough space|only have [0-9]+|insufficient space|enospc'; then
    _yala_cleanup
    echo "YALA_NO_FREE_SPACE: \$_yala_msg" >&2
    exit 1
  fi
  if [ "\$_yala_upd_rc" -ne 0 ] || printf '%s' "\$_yala_msg" | grep -q -i -E 'failed to download|wget returned|bad address|name does not resolve|temporary failure in name|network is unreachable|connection timed out|timed out|ssl|tls|certificate|handshake|404|403|sig_check|signature'; then
    _yala_cleanup
    echo "YALA_PKG_FEED_UNREACHABLE: \$_yala_msg" >&2
    exit 1
  fi
  if printf '%s' "\$_yala_msg" | grep -q -i -E 'unknown package|cannot install package|no such package|unable to select packages|unsatisfiable constraints|cannot find dependency|no packages removed or installed'; then
    _yala_cleanup
    echo "YALA_PKG_NOT_FOUND: \$_yala_msg" >&2
    exit 1
  fi
  _yala_cleanup
  echo "YALA_PKG_INSTALL_FAILED: \$_yala_msg" >&2
  exit 1
}
_yala_upd_rc=0
_yala_upd_done=0
if [ "\$_yala_has_ubus_mod" -eq 0 ]; then
  _yala_rw_out="\$(touch "/etc/.yala_rw_test_\$\$" 2>&1 || true)"
  if [ ! -e "/etc/.yala_rw_test_\$\$" ]; then
    _yala_rw_clean="\$(printf '%s' "\$_yala_rw_out" | tr '\\n\\r\\t' '   ' | tr -s ' ' | cut -c1-200)"
    if printf '%s' "\$_yala_rw_clean" | grep -q -i -E 'no space|enospc'; then
      _yala_cleanup
      echo "YALA_NO_FREE_SPACE: \$_yala_rw_clean" >&2
      exit 1
    fi
    _yala_cleanup
    echo "YALA_READONLY_FS: \$_yala_rw_clean" >&2
    exit 1
  fi
  rm -f "/etc/.yala_rw_test_\$\$" 2>/dev/null || true
  if [ "\$_yala_pkg_mgr" = "apk" ]; then
    apk update > "\$_yala_log" 2>&1 || _yala_upd_rc=\$?
    _yala_upd_done=1
    apk add uhttpd-mod-ubus >> "\$_yala_log" 2>&1 || _yala_classify_pkg_err "\$_yala_upd_rc"
  else
    opkg update > "\$_yala_log" 2>&1 || _yala_upd_rc=\$?
    _yala_upd_done=1
    opkg install uhttpd-mod-ubus >> "\$_yala_log" 2>&1 || _yala_classify_pkg_err "\$_yala_upd_rc"
  fi
fi
if [ ! -f /usr/lib/uhttpd_ubus.so ]; then
  _yala_so_ok=0
  if [ "\$_yala_pkg_mgr" = "apk" ]; then
    apk info -e uhttpd-mod-ubus >/dev/null 2>&1 && _yala_so_ok=1
  else
    [ -n "\$(opkg list-installed uhttpd-mod-ubus 2>/dev/null)" ] && _yala_so_ok=1
  fi
  if [ "\$_yala_so_ok" -ne 1 ]; then
    _yala_cleanup
    echo "YALA_UHTTPD_UBUS_SO_MISSING" >&2
    exit 1
  fi
fi
if command -v uci >/dev/null 2>&1; then
  _yala_uhttpd_changed=0
  if uci -q get uhttpd.main >/dev/null 2>&1; then
    _yala_cur_prefix="\$(uci -q get uhttpd.main.ubus_prefix 2>/dev/null || true)"
    if [ "\$_yala_cur_prefix" != "/ubus" ]; then
      uci set uhttpd.main.ubus_prefix='/ubus' || { _yala_cleanup; echo "YALA_UHTTPD_CONFIG_FAILED" >&2; exit 1; }
      _yala_uhttpd_changed=1
    fi
  elif uci -q get uhttpd.@uhttpd[0] >/dev/null 2>&1; then
    _yala_cur_prefix="\$(uci -q get uhttpd.@uhttpd[0].ubus_prefix 2>/dev/null || true)"
    if [ "\$_yala_cur_prefix" != "/ubus" ]; then
      uci set uhttpd.@uhttpd[0].ubus_prefix='/ubus' || { _yala_cleanup; echo "YALA_UHTTPD_CONFIG_FAILED" >&2; exit 1; }
      _yala_uhttpd_changed=1
    fi
  fi
  if [ "\$_yala_uhttpd_changed" -eq 1 ]; then
    uci commit uhttpd || { _yala_cleanup; echo "YALA_UHTTPD_CONFIG_FAILED" >&2; exit 1; }
  fi
fi
$fullSetupBlock
if [ -x /etc/init.d/uhttpd ]; then
  if ! _yala_uhttpd_out="\$(/etc/init.d/uhttpd restart 2>&1 || /etc/init.d/uhttpd reload 2>&1)"; then
    _yala_cleanup
    echo "YALA_UHTTPD_RESTART_FAILED: \$_yala_uhttpd_out" >&2
    exit 1
  fi
else
  _yala_cleanup
  echo "YALA_WEB_SERVER_NOT_UHTTPD" >&2
  exit 1
fi
_yala_cleanup
echo "YALA_UHTTPD_UBUS_OK"
'''
        .replaceAll('\r\n', '\n');
  }

  @override
  Future<bool> autoFixPermissions(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      final fixScript = getPermissionsFixScript(deferRpcdRestart: true);

      final res = await _callWithContextInternal(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/bin/sh',
          'params': ['-c', fixScript],
        },
        receiveTimeout: const Duration(seconds: 90),
      );
      if (_execSucceeded(res)) {
        return true;
      }

      // Skip legacy 'args' retry when ACL explicitly denied [6] or script ran & exited non-zero.
      final isAclDenied = res is List && res.isNotEmpty && res[0] == 6;
      final hasExitCode =
          res is List &&
          res.length > 1 &&
          res[1] is Map &&
          (res[1] as Map)['code'] is int;
      if (isAclDenied || hasExitCode) {
        return false;
      }

      final fallbackRes = await _callWithContextInternal(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/bin/sh',
          'args': ['-c', fixScript],
        },
        receiveTimeout: const Duration(seconds: 90),
      );
      return _execSucceeded(fallbackRes);
    } catch (e, stack) {
      if (_isExpectedServiceDisconnect(e, 'rpcd', 'restart')) {
        Logger.info(
          'HTTP autoFixPermissions disconnected during rpcd restart (treating as pending verification)',
        );
        return true;
      }
      Logger.exception('autoFixPermissions failed', e, stack);
      return false;
    }
  }

  /// POSIX sh setup script that installs `/usr/libexec/rpcd/luci.temp-status`,
  /// writes `/usr/share/rpcd/acl.d/luci-app-temp-status.json`, and reloads `rpcd`.
  ///
  /// Uses POSIX-safe JSON escaping and numeric validation for sysfs values, and
  /// ends with a trailing newline so manual SSH paste executes the final reload.
  static String getNativeTemperatureHandlerScript() {
    return r'''
mkdir -p /usr/libexec/rpcd /usr/share/rpcd/acl.d &&
cat << 'EOF' > /usr/libexec/rpcd/luci.temp-status
#!/bin/sh
je(){ case "$1" in *[!A-Za-z0-9_.,:/+\ -]*) printf '%s' "$1"|tr '\r\n\t' '   '|tr -d '\001-\037'|sed 's#\\#\\\\#g;s#"#\\"#g';; *) printf '%s' "$1";; esac; }
jn(){ set -f;v="$1";case "$v" in *[!0-9.+-]*) v=$(printf '%s' "$v"|tr -d '\r');set -- $v;[ "$#" -eq 1 ]||return 1;v="$1";; esac;v="${v#+}";case "$v" in ''|-|.|-.|.*|-.*|*[!0-9.-]*|*.*.*|?*-*|*.) return 1;; esac;while :;do case "$v" in 0[0-9]*) v="${v#0}";; -0[0-9]*) v="-${v#-0}";; *) break;; esac;done;printf '%s' "$v"; }
case "$1" in
list) echo '{"getSensors":{}}' ;;
call) case "$2" in getSensors)
hw="";for h in /sys/class/hwmon/hwmon*;do [ -d "$h" ]||continue;n=$(je "$(cat "$h/name" 2>/dev/null)");[ -n "$n" ]||n=hwmon;s="";for t in "$h"/temp*_input;do [ -f "$t" ]||continue;v=$(jn "$(cat "$t" 2>/dev/null)")||continue;l=$(je "$(cat "${t%_input}_label" 2>/dev/null)");s="${s:+$s,}{\"item\":\"$(je "${t##*/}")\",\"label\":\"$l\",\"temp\":$v}";done;[ -n "$s" ]&&hw="${hw:+$hw,}{\"title\":\"$n\",\"item\":\"$(je "${h##*/}")\",\"sources\":[$s]}";done
tz="";for z in /sys/class/thermal/thermal_zone*;do [ -d "$z" ]||continue;v=$(jn "$(cat "$z/temp" 2>/dev/null)")||continue;y=$(je "$(cat "$z/type" 2>/dev/null)");[ -n "$y" ]||y=tz;tz="${tz:+$tz,}{\"title\":\"$y\",\"item\":\"$(je "${z##*/}")\",\"sources\":[{\"item\":\"temp\",\"label\":\"$y\",\"temp\":$v}]}";done
printf '{"sensors":{"0":[%s],"1":[%s]}}\n' "$hw" "$tz" ;; esac ;; esac
EOF
chmod +x /usr/libexec/rpcd/luci.temp-status &&
cat << 'EOF' > /usr/share/rpcd/acl.d/luci-app-temp-status.json
{"luci-app-temp-status":{"description":"Native Temperature RPC Handler","read":{"ubus":{"luci.temp-status":["getSensors"]}}}}
EOF
(/etc/init.d/rpcd reload 2>/dev/null || /etc/init.d/rpcd restart 2>/dev/null || true)
'''
        .replaceAll('\r\n', '\n');
  }

  @override
  Future<bool> installNativeTemperatureHandler(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    final installScript = getNativeTemperatureHandlerScript();

    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/bin/sh',
          'params': ['-c', installScript],
        },
      );
      if (_execSucceeded(res)) {
        return true;
      }

      final fallbackRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/bin/sh',
          'args': ['-c', installScript],
        },
      );
      return _execSucceeded(fallbackRes);
    } catch (e) {
      Logger.warning('installNativeTemperatureHandler failed: $e');
      return false;
    }
  }

  bool _isExpectedServiceDisconnect(
    dynamic e,
    String serviceName,
    String action,
  ) {
    if (action != 'restart' && action != 'reload' && action != 'stop') {
      return false;
    }
    final svc = serviceName.toLowerCase();
    if (svc != 'network' &&
        svc != 'uhttpd' &&
        svc != 'firewall' &&
        svc != 'dropbear' &&
        svc != 'rpcd') {
      return false;
    }
    if (e is DioException && e.type == DioExceptionType.connectionError) {
      return true;
    }
    final errStr = e.toString().toLowerCase();
    return errStr.contains('socket') ||
        errStr.contains('connection reset') ||
        errStr.contains('broken pipe') ||
        errStr.contains('connection closed') ||
        errStr.contains('clientexception') ||
        errStr.contains('handshake');
  }

  @override
  Future<bool> manageServiceAction(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String serviceName,
    required String action,
  }) async {
    try {
      try {
        final rcRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'rc',
          method: 'init',
          params: {'name': serviceName, 'action': action},
        );
        if (_execSucceeded(rcRes)) return true;
      } catch (rcErr) {
        if (_isExpectedServiceDisconnect(rcErr, serviceName, action)) {
          return true;
        }
        // Older LuCI/rpcd builds may not expose rc.init; fall back below.
      }

      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/etc/init.d/$serviceName',
          'params': [action],
        },
      );
      return _execSucceeded(res);
    } catch (e, stack) {
      if (_isExpectedServiceDisconnect(e, serviceName, action)) {
        return true;
      }
      Logger.exception('manageServiceAction failed for $serviceName', e, stack);
      return false;
    }
  }

  /// Enforces a client ban at the firewall level (UCI firewall rule + nftables/iptables/ebtables).
  /// Aggregates multiple banned clients into a single 'Ban_Client_List' rule in UCI firewall.
  Future<bool> _enforceFirewallBan({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String macAddress,
  }) async {
    final routerId = '${useHttps ? "https" : "http"}://$ipAddress';
    return await RouterScopedOperationQueue.instance.runLocked(
      routerId: routerId,
      domain: 'firewall',
      action: () async {
        final macUpper = _normalizeValidMac(macAddress);
        if (macUpper == null) return false;
        final macLower = macUpper.toLowerCase();
        const ruleName = "Ban_Client_List";
        final safeMacU = shellSingleQuote(macUpper);
        final safeMacL = shellSingleQuote(macLower);
        final safeRuleName = shellSingleQuote(ruleName);

        bool ruleExisted = false;
        bool ubusSucceeded = false;

        // 1. Check existing uci firewall rules via native ubus call
        try {
          final getRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'firewall'},
          );

          if (getRes is List && getRes.length > 1 && getRes[0] == 0) {
            final values =
                (getRes[1] as Map<String, dynamic>?)?['values']
                    as Map<String, dynamic>? ??
                {};
            String? targetSecKey;
            List<String> currentMacs = [];

            for (final entry in values.entries) {
              final sec = entry.value;
              if (sec is Map<String, dynamic>) {
                final name = sec['name']?.toString() ?? '';
                if (name == ruleName ||
                    (targetSecKey == null && name.startsWith('Ban_Client_'))) {
                  ruleExisted = true;
                  targetSecKey = entry.key;
                  final srcMac = sec['src_mac'];
                  if (srcMac is List) {
                    currentMacs = srcMac
                        .map(
                          (e) =>
                              e.toString().toUpperCase().replaceAll('-', ':'),
                        )
                        .toList();
                  } else if (srcMac != null) {
                    currentMacs = [
                      srcMac.toString().toUpperCase().replaceAll('-', ':'),
                    ];
                  }
                  if (name == ruleName) break;
                }
              }
            }

            if (!ruleExisted) {
              await callWithContext(
                ipAddress,
                sysauth,
                useHttps,
                object: 'uci',
                method: 'add',
                params: {
                  'config': 'firewall',
                  'type': 'rule',
                  'values': {
                    'name': ruleName,
                    'src': '*',
                    'dest': '*',
                    'src_mac': [macUpper],
                    'target': 'DROP',
                    'enabled': '1',
                  },
                },
              );
            } else if (targetSecKey != null &&
                !currentMacs.contains(macUpper)) {
              currentMacs.add(macUpper);
              await callWithContext(
                ipAddress,
                sysauth,
                useHttps,
                object: 'uci',
                method: 'set',
                params: {
                  'config': 'firewall',
                  'section': targetSecKey,
                  'values': {
                    'name': ruleName,
                    'src': '*',
                    'dest': '*',
                    'src_mac': currentMacs,
                    'target': 'DROP',
                    'enabled': '1',
                  },
                },
              );
            }

            await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: 'uci',
              method: 'commit',
              params: {'config': 'firewall'},
            );
            await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: 'rc',
              method: 'init',
              params: {'name': 'firewall', 'action': 'reload'},
            );
            ubusSucceeded = true;
          }
        } catch (e) {
          Logger.warning(
            'Native ubus firewall ban check/add encountered issue: $e',
          );
        }

        // 2. Shell fallback and runtime packet dropping (non-blocking)
        final shellScript = ubusSucceeded
            ? '''
MAC_U=$safeMacU
MAC_L=$safeMacL
(
  nft add rule inet fw4 input ether saddr "\$MAC_U" drop 2>/dev/null || true
  nft add rule inet fw4 forward ether saddr "\$MAC_U" drop 2>/dev/null || true
  nft add rule inet fw4 input ether saddr "\$MAC_L" drop 2>/dev/null || true
  nft add rule inet fw4 forward ether saddr "\$MAC_L" drop 2>/dev/null || true
  iptables -I INPUT -m mac --mac-source "\$MAC_U" -j DROP 2>/dev/null || true
  iptables -I FORWARD -m mac --mac-source "\$MAC_U" -j DROP 2>/dev/null || true
  iptables -I INPUT -m mac --mac-source "\$MAC_L" -j DROP 2>/dev/null || true
  iptables -I FORWARD -m mac --mac-source "\$MAC_L" -j DROP 2>/dev/null || true
  ebtables -I INPUT -s "\$MAC_U" -j DROP 2>/dev/null || true
  ebtables -I FORWARD -s "\$MAC_U" -j DROP 2>/dev/null || true
) >/dev/null 2>&1 &
exit 0
'''
            : '''
MAC_U=$safeMacU
MAC_L=$safeMacL
RULE_NAME=$safeRuleName

SEC=\$(uci show firewall 2>/dev/null | grep -i "name=['"]*\${RULE_NAME}['"]*" | head -n 1 | cut -d. -f2)
if [ -z "\$SEC" ]; then
  uci add firewall rule >/dev/null
  uci set firewall.@rule[-1].name="\$RULE_NAME"
  uci set firewall.@rule[-1].src='*'
  uci set firewall.@rule[-1].dest='*'
  uci add_list firewall.@rule[-1].src_mac="\$MAC_U"
  uci set firewall.@rule[-1].target='DROP'
  uci set firewall.@rule[-1].enabled='1'
else
  MAC_EXISTS=\$(uci get firewall.\${SEC}.src_mac 2>/dev/null | grep -i "\$MAC_U")
  if [ -z "\$MAC_EXISTS" ]; then
    uci add_list firewall.\${SEC}.src_mac="\$MAC_U"
  fi
  uci set firewall.\${SEC}.src='*' 2>/dev/null || true
  uci set firewall.\${SEC}.dest='*' 2>/dev/null || true
  uci set firewall.\${SEC}.target='DROP' 2>/dev/null || true
  uci set firewall.\${SEC}.enabled='1' 2>/dev/null || true
fi
uci commit firewall
/etc/init.d/firewall reload >/dev/null 2>&1 &

(
  nft add rule inet fw4 input ether saddr "\$MAC_U" drop 2>/dev/null || true
  nft add rule inet fw4 forward ether saddr "\$MAC_U" drop 2>/dev/null || true
  nft add rule inet fw4 input ether saddr "\$MAC_L" drop 2>/dev/null || true
  nft add rule inet fw4 forward ether saddr "\$MAC_L" drop 2>/dev/null || true
  iptables -I INPUT -m mac --mac-source "\$MAC_U" -j DROP 2>/dev/null || true
  iptables -I FORWARD -m mac --mac-source "\$MAC_U" -j DROP 2>/dev/null || true
  iptables -I INPUT -m mac --mac-source "\$MAC_L" -j DROP 2>/dev/null || true
  iptables -I FORWARD -m mac --mac-source "\$MAC_L" -j DROP 2>/dev/null || true
  ebtables -I INPUT -s "\$MAC_U" -j DROP 2>/dev/null || true
  ebtables -I FORWARD -s "\$MAC_U" -j DROP 2>/dev/null || true
) >/dev/null 2>&1 &
exit 0
''';

        bool shellSucceeded = false;
        try {
          final shellRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'file',
            method: 'exec',
            params: fileExecParams('/bin/sh', ['-c', shellScript]),
          );
          shellSucceeded = _execSucceeded(shellRes);
        } catch (e) {
          Logger.warning('_enforceFirewallBan shell script error: $e');
        }

        return ubusSucceeded || shellSucceeded;
      },
    );
  }

  /// Enforces client restriction via firewall rules (UCI firewall + nftables/iptables)
  /// and notifies user if the firewall rule was created for the first time.
  Future<bool> _enforceFirewallBlock({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String macAddress,
    String rulePrefix = 'nointernet_wireless_clients',
  }) async {
    final macUpper = _normalizeValidMac(macAddress);
    if (macUpper == null) return false;
    final macLower = macUpper.toLowerCase();
    const ruleName = "nointernet_wireless_clients";
    final safeMacU = shellSingleQuote(macUpper);
    final safeMacL = shellSingleQuote(macLower);
    final safeRuleName = shellSingleQuote(ruleName);

    bool ruleExisted = false;
    bool ubusSucceeded = false;

    // 1. Check existing uci firewall rules via native ubus call
    try {
      final getRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'firewall'},
      );

      if (getRes is List && getRes.length > 1 && getRes[0] == 0) {
        final values =
            (getRes[1] as Map<String, dynamic>?)?['values']
                as Map<String, dynamic>? ??
            {};
        String? targetSecKey;
        List<String> currentMacs = [];

        for (final entry in values.entries) {
          final sec = entry.value;
          if (sec is Map<String, dynamic>) {
            final name = sec['name']?.toString() ?? '';
            if (name == ruleName) {
              ruleExisted = true;
              targetSecKey = entry.key;
              final srcMac = sec['src_mac'];
              if (srcMac is List) {
                currentMacs = srcMac
                    .map((e) => e.toString().toUpperCase())
                    .toList();
              } else if (srcMac != null) {
                currentMacs = [srcMac.toString().toUpperCase()];
              }
              break;
            }
          }
        }

        if (!ruleExisted) {
          await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'add',
            params: {
              'config': 'firewall',
              'type': 'rule',
              'values': {
                'name': ruleName,
                'src': '*',
                'dest': 'wan',
                'src_mac': [macUpper],
                'target': 'DROP',
                'enabled': '1',
              },
            },
          );
        } else if (targetSecKey != null && !currentMacs.contains(macUpper)) {
          currentMacs.add(macUpper);
          await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'set',
            params: {
              'config': 'firewall',
              'section': targetSecKey,
              'values': {'src': '*', 'src_mac': currentMacs},
            },
          );
        }

        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'commit',
          params: {'config': 'firewall'},
        );
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'rc',
          method: 'init',
          params: {'name': 'firewall', 'action': 'reload'},
        );
        ubusSucceeded = true;
      }
    } catch (e) {
      Logger.warning(
        'Native ubus firewall rule check/add encountered issue: $e',
      );
    }

    // 2. Runtime firewall rule insertion and shell fallback check
    final shellScript = ubusSucceeded
        ? '''
MAC_U=$safeMacU
MAC_L=$safeMacL
nft insert rule inet fw4 forward ether saddr "\$MAC_U" drop >/dev/null 2>&1 || true
nft insert rule inet fw4 forward ether daddr "\$MAC_U" drop >/dev/null 2>&1 || true
nft insert rule inet fw4 forward ether saddr "\$MAC_L" drop >/dev/null 2>&1 || true
nft insert rule inet fw4 forward ether daddr "\$MAC_L" drop >/dev/null 2>&1 || true
iptables -I FORWARD 1 -m mac --mac-source "\$MAC_U" -j DROP >/dev/null 2>&1 || true
iptables -I FORWARD 1 -m mac --mac-source "\$MAC_L" -j DROP >/dev/null 2>&1 || true
for ip in \$(ip neigh show 2>/dev/null | grep -i "\$MAC_U" | awk '{print \$1}'); do
  conntrack -D -s "\$ip" >/dev/null 2>&1 || true
  conntrack -D -d "\$ip" >/dev/null 2>&1 || true
done
exit 0
'''
        : '''
MAC_U=$safeMacU
MAC_L=$safeMacL
RULE_NAME=$safeRuleName

EXISTS=\$(uci show firewall 2>/dev/null | grep -i "name=['"]*\${RULE_NAME}['"]*" | head -n 1)
if [ -z "\$EXISTS" ]; then
  uci add firewall rule >/dev/null
  uci set firewall.@rule[-1].name="\$RULE_NAME"
  uci set firewall.@rule[-1].src='lan'
  uci set firewall.@rule[-1].dest='wan'
  uci add_list firewall.@rule[-1].src_mac="\$MAC_U"
  uci set firewall.@rule[-1].target='REJECT'
  uci set firewall.@rule[-1].enabled='1'
else
  SEC=\$(uci show firewall 2>/dev/null | grep -i "name=['"]*\${RULE_NAME}['"]*" | cut -d. -f2)
  if [ -n "\$SEC" ]; then
    uci set firewall.\${SEC}.src='lan' 2>/dev/null || true
    uci set firewall.\${SEC}.target='REJECT' 2>/dev/null || true
    MAC_EXISTS=\$(uci get firewall.\${SEC}.src_mac 2>/dev/null | grep -i "\$MAC_U")
    if [ -z "\$MAC_EXISTS" ]; then
      uci add_list firewall.\${SEC}.src_mac="\$MAC_U"
    fi
  fi
fi
uci commit firewall
/etc/init.d/firewall reload >/dev/null 2>&1

nft insert rule inet fw4 forward ether saddr "\$MAC_U" drop >/dev/null 2>&1 || true
nft insert rule inet fw4 forward ether daddr "\$MAC_U" drop >/dev/null 2>&1 || true
nft insert rule inet fw4 forward ether saddr "\$MAC_L" drop >/dev/null 2>&1 || true
nft insert rule inet fw4 forward ether daddr "\$MAC_L" drop >/dev/null 2>&1 || true
iptables -I FORWARD 1 -m mac --mac-source "\$MAC_U" -j DROP >/dev/null 2>&1 || true
iptables -I FORWARD 1 -m mac --mac-source "\$MAC_L" -j DROP >/dev/null 2>&1 || true
for ip in \$(ip neigh show 2>/dev/null | grep -i "\$MAC_U" | awk '{print \$1}'); do
  conntrack -D -s "\$ip" >/dev/null 2>&1 || true
  conntrack -D -d "\$ip" >/dev/null 2>&1 || true
done
exit 0
''';

    bool shellSucceeded = false;
    try {
      final shellRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: fileExecParams('/bin/sh', ['-c', shellScript]),
      );
      shellSucceeded = _execSucceeded(shellRes);
    } catch (e) {
      Logger.warning('_enforceFirewallBlock shell script error: $e');
    }

    if (!ruleExisted && ubusSucceeded) {
      Logger.info(
        'Created firewall rule "$ruleName" to restrict client $macUpper',
      );
    }

    return ubusSucceeded || shellSucceeded;
  }

  /// Removes firewall block rules for the specified client MAC.
  Future<bool> _removeFirewallBlock({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String macAddress,
  }) async {
    final macUpper = _normalizeValidMac(macAddress);
    if (macUpper == null) return false;
    final macLower = macUpper.toLowerCase();
    final macClean = macUpper.replaceAll(':', '');
    const ruleName = "nointernet_wireless_clients";
    final safeMacU = shellSingleQuote(macUpper);
    final safeMacL = shellSingleQuote(macLower);
    final safeClean = shellSingleQuote(macClean);
    final safeRuleName = shellSingleQuote(ruleName);
    bool modified = false;
    bool ubusSucceeded = false;
    bool ubusQuerySucceeded = false;

    try {
      final getRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'firewall'},
      );

      if (getRes is List && getRes.length > 1 && getRes[0] == 0) {
        ubusQuerySucceeded = true;
        final values =
            (getRes[1] as Map<String, dynamic>?)?['values']
                as Map<String, dynamic>? ??
            {};
        for (final entry in values.entries) {
          final secKey = entry.key;
          final sec = entry.value;
          if (sec is Map<String, dynamic>) {
            final name = sec['name']?.toString() ?? '';
            final target = sec['target']?.toString().toUpperCase() ?? '';
            final srcMac = sec['src_mac'];
            final destMac = sec['dest_mac'];

            final List<String> macs = [];
            if (srcMac is List) {
              macs.addAll(
                srcMac.map(
                  (e) => e.toString().toUpperCase().replaceAll('-', ':'),
                ),
              );
            } else if (srcMac != null) {
              macs.add(srcMac.toString().toUpperCase().replaceAll('-', ':'));
            }
            if (destMac is List) {
              macs.addAll(
                destMac.map(
                  (e) => e.toString().toUpperCase().replaceAll('-', ':'),
                ),
              );
            } else if (destMac != null) {
              macs.add(destMac.toString().toUpperCase().replaceAll('-', ':'));
            }

            final matchesTargetMac = macs.any(
              (m) => m == macUpper || m.toLowerCase() == macLower,
            );
            final isBlockTarget =
                target == 'DROP' ||
                target == 'REJECT' ||
                target == 'STOP' ||
                name.startsWith('Pause_Internet_') ||
                name.startsWith('Ban_Client_') ||
                name.startsWith('Kick_Client_') ||
                name == ruleName;

            if (matchesTargetMac && isBlockTarget) {
              if (name == ruleName || macs.length > 1) {
                macs.removeWhere(
                  (m) => m == macUpper || m.toLowerCase() == macLower,
                );
                if (macs.isEmpty) {
                  await callWithContext(
                    ipAddress,
                    sysauth,
                    useHttps,
                    object: 'uci',
                    method: 'delete',
                    params: {'config': 'firewall', 'section': secKey},
                  );
                } else {
                  await callWithContext(
                    ipAddress,
                    sysauth,
                    useHttps,
                    object: 'uci',
                    method: 'set',
                    params: {
                      'config': 'firewall',
                      'section': secKey,
                      'values': {'src_mac': macs},
                    },
                  );
                }
              } else {
                await callWithContext(
                  ipAddress,
                  sysauth,
                  useHttps,
                  object: 'uci',
                  method: 'delete',
                  params: {'config': 'firewall', 'section': secKey},
                );
              }
              modified = true;
            }
          }
        }
        if (modified) {
          await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'commit',
            params: {'config': 'firewall'},
          );
          await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'rc',
            method: 'init',
            params: {'name': 'firewall', 'action': 'reload'},
          );
          ubusSucceeded = true;
        }
      }
    } catch (e) {
      Logger.warning('Native ubus firewall remove encountered issue: $e');
    }

    // Fast path: if ubus query succeeded and no block rule was found, nothing to remove
    if (ubusQuerySucceeded && !modified) {
      return true;
    }

    if (ubusSucceeded) {
      final liveCleanup =
          '''
MAC_U=$safeMacU
MAC_L=$safeMacL
(
  nft -a list chain inet fw4 forward 2>/dev/null | grep -i "\$MAC_U" | awk '{print \$NF}' | while read -r h; do
    [ -n "\$h" ] && nft delete rule inet fw4 forward handle "\$h" >/dev/null 2>&1 || true
  done
  nft -a list chain inet fw4 forward 2>/dev/null | grep -i "\$MAC_L" | awk '{print \$NF}' | while read -r h; do
    [ -n "\$h" ] && nft delete rule inet fw4 forward handle "\$h" >/dev/null 2>&1 || true
  done
  while iptables -D FORWARD -m mac --mac-source "\$MAC_U" -j DROP >/dev/null 2>&1; do :; done
  while iptables -D FORWARD -m mac --mac-source "\$MAC_L" -j DROP >/dev/null 2>&1; do :; done
) >/dev/null 2>&1 &
exit 0
''';
      try {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: fileExecParams('/bin/sh', ['-c', liveCleanup]),
        );
      } catch (_) {}
      return true;
    }

    final script =
        '''
MAC_U=$safeMacU
MAC_L=$safeMacL
CLEAN=$safeClean
RULE_NAME=$safeRuleName
MODIFIED=0

for sec in \$(uci show firewall 2>/dev/null | grep -iE "src_mac|dest_mac" | grep -i "\$MAC_U" | cut -d. -f2); do
  uci del_list firewall.\${sec}.src_mac="\$MAC_U" 2>/dev/null || true
  uci del_list firewall.\${sec}.src_mac="\$MAC_L" 2>/dev/null || true
  uci del_list firewall.\${sec}.dest_mac="\$MAC_U" 2>/dev/null || true
  uci del_list firewall.\${sec}.dest_mac="\$MAC_L" 2>/dev/null || true
  REMAINING=\$(uci get firewall.\${sec}.src_mac 2>/dev/null | tr ' ' '\\n' | grep -v "^\$" | wc -l)
  if [ "\$REMAINING" -eq 0 ]; then
    uci delete firewall.\${sec} 2>/dev/null || true
  fi
  MODIFIED=1
done

for legacy in \$(uci show firewall 2>/dev/null | grep -iE "Pause_Internet_\${CLEAN}|Ban_Client_\${CLEAN}|Kick_Client_\${CLEAN}" | cut -d. -f2); do
  uci delete firewall.\${legacy} 2>/dev/null || true
  MODIFIED=1
done

if [ "\$MODIFIED" -eq 1 ]; then
  uci commit firewall
  ( /etc/init.d/firewall reload ) >/dev/null 2>&1 &
fi

(
  nft -a list chain inet fw4 forward 2>/dev/null | grep -i "\$MAC_U" | awk '{print \$NF}' | while read -r h; do
    [ -n "\$h" ] && nft delete rule inet fw4 forward handle "\$h" >/dev/null 2>&1 || true
  done
  nft -a list chain inet fw4 forward 2>/dev/null | grep -i "\$MAC_L" | awk '{print \$NF}' | while read -r h; do
    [ -n "\$h" ] && nft delete rule inet fw4 forward handle "\$h" >/dev/null 2>&1 || true
  done
  while iptables -D FORWARD -m mac --mac-source "\$MAC_U" -j DROP >/dev/null 2>&1; do :; done
  while iptables -D FORWARD -m mac --mac-source "\$MAC_L" -j DROP >/dev/null 2>&1; do :; done
) >/dev/null 2>&1 &
exit 0
''';

    bool shellSucceeded = false;
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: fileExecParams('/bin/sh', ['-c', script]),
      );
      shellSucceeded = _execSucceeded(res);
    } catch (e) {
      Logger.warning('_removeFirewallBlock shell script error: $e');
    }

    return ubusSucceeded || shellSucceeded;
  }

  /// Removes wireless MAC-filter ban rules for the specified client MAC.
  Future<bool> _removeWirelessMacFilter({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String macAddress,
  }) async {
    final macUpper = _normalizeValidMac(macAddress);
    if (macUpper == null) return false;
    final macLower = macUpper.toLowerCase();
    final safeMacU = shellSingleQuote(macUpper);
    final safeMacL = shellSingleQuote(macLower);
    bool modified = false;
    bool ubusQuerySucceeded = false;

    try {
      final getRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'wireless'},
      );

      if (getRes is List && getRes.length > 1 && getRes[0] == 0) {
        ubusQuerySucceeded = true;
        final values =
            (getRes[1] as Map<String, dynamic>?)?['values']
                as Map<String, dynamic>? ??
            {};
        for (final entry in values.entries) {
          final secKey = entry.key;
          final sec = entry.value;
          if (sec is Map<String, dynamic>) {
            final macfilter = sec['macfilter']?.toString().toLowerCase();
            if (macfilter == 'deny' || macfilter == '2') {
              final rawMaclist = sec['maclist'];
              final List<String> macs = rawMaclist is List
                  ? rawMaclist
                        .map(
                          (e) =>
                              e.toString().toUpperCase().replaceAll('-', ':'),
                        )
                        .toList()
                  : (rawMaclist != null
                        ? [
                            rawMaclist.toString().toUpperCase().replaceAll(
                              '-',
                              ':',
                            ),
                          ]
                        : []);

              if (macs.any(
                (m) => m == macUpper || m.toLowerCase() == macLower,
              )) {
                macs.removeWhere(
                  (m) => m == macUpper || m.toLowerCase() == macLower,
                );
                await callWithContext(
                  ipAddress,
                  sysauth,
                  useHttps,
                  object: 'uci',
                  method: 'set',
                  params: {
                    'config': 'wireless',
                    'section': secKey,
                    'values': {'maclist': macs},
                  },
                );
                modified = true;
              }
            }
          }
        }
        if (modified) {
          await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'commit',
            params: {'config': 'wireless'},
          );
          await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'network.wireless',
            method: 'up',
            params: {},
          );
        }
      }
    } catch (e) {
      Logger.warning('_removeWirelessMacFilter ubus error: $e');
    }

    // Fast path: if ubus query succeeded, return immediately.
    // If no deny rule existed (!modified), nothing to remove (0ms delay, no reload).
    // If modified, ubus commit + network.wireless up already applied it cleanly.
    if (ubusQuerySucceeded) {
      return true;
    }

    final script =
        '''
MAC_U=$safeMacU
MAC_L=$safeMacL
MODIFIED=0

for sec in \$(uci show wireless 2>/dev/null | grep -iE "\\.macfilter='?deny'?|\\.macfilter='?2'?" | cut -d. -f2 | cut -d= -f1); do
  if uci get wireless.\${sec}.maclist 2>/dev/null | grep -qi "\$MAC_U" || uci get wireless.\${sec}.maclist 2>/dev/null | grep -qi "\$MAC_L"; then
    uci del_list wireless.\${sec}.maclist="\$MAC_U" 2>/dev/null || true
    uci del_list wireless.\${sec}.maclist="\$MAC_L" 2>/dev/null || true
    MODIFIED=1
  fi
done

if [ "\$MODIFIED" -eq 1 ]; then
  uci commit wireless
  ( wifi reload || ubus call network.wireless reload ) >/dev/null 2>&1 &
fi
exit 0
''';

    bool shellSucceeded = false;
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: fileExecParams('/bin/sh', ['-c', script]),
      );
      shellSucceeded = _execSucceeded(res);
    } catch (e) {
      Logger.warning('_removeWirelessMacFilter shell error: $e');
    }

    return modified || shellSucceeded;
  }

  @override
  Future<bool> disconnectWirelessClient(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String macAddress,
    String? iface,
    int banTimeSeconds = 0,
  }) async {
    try {
      final macUpper = _normalizeValidMac(macAddress);
      if (macUpper == null) return false;
      final macLower = macUpper.toLowerCase();
      final int banTimeMs = (banTimeSeconds <= 0 ? 0 : banTimeSeconds) * 1000;
      bool ubusSuccess = false;

      // 1. Native ubus call to hostapd.* del_client (whitelisted in OpenWrt rpcd ACLs)
      try {
        final hostapdObjects = <String>[];
        if (iface != null && iface.isNotEmpty) {
          hostapdObjects.add(
            iface.startsWith('hostapd.') ? iface : 'hostapd.$iface',
          );
        }
        final discovered = await listUbusObjects(
          ipAddress,
          sysauth,
          useHttps,
          pattern: 'hostapd.*',
        );
        for (final obj in discovered) {
          if (obj.startsWith('hostapd.') && !hostapdObjects.contains(obj)) {
            hostapdObjects.add(obj);
          }
        }

        for (final obj in hostapdObjects) {
          try {
            final delRes = await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: obj,
              method: 'del_client',
              params: {
                'addr': macUpper,
                'reason': 1,
                'deauth': true,
                'ban_time': banTimeMs,
              },
            );
            if (delRes is List && delRes.isNotEmpty && delRes[0] == 0) {
              ubusSuccess = true;
            }
          } catch (_) {}
        }
      } catch (e) {
        Logger.warning('Native hostapd del_client failed: $e');
      }

      // 2. Shell fallback for custom non-standard firmware setups
      bool shellSuccess = false;
      try {
        final rawIface = iface?.trim() ?? '';
        final targetIface = _strictIfaceRegex.hasMatch(rawIface)
            ? rawIface
            : '';
        final cmdScript =
            '''
MAC_U=${shellSingleQuote(macUpper)}
MAC_L=${shellSingleQuote(macLower)}
IFACE=${shellSingleQuote(targetIface)}
BAN_MS="$banTimeMs"

(
  if [ -n "\$IFACE" ]; then
    /usr/sbin/hostapd_cli -i "\$IFACE" deny_acl ADD "\$MAC_U" 2>/dev/null || true
    /usr/sbin/hostapd_cli -i "\$IFACE" deauth "\$MAC_U" 2>/dev/null || true
  fi

  for s in /var/run/hostapd/* /var/run/hostapd-*/*; do
    if [ -S "\$s" ]; then
      s_dir="\${s%/*}"
      s_if="\${s##*/}"
      /usr/sbin/hostapd_cli -p "\$s_dir" -i "\$s_if" deny_acl ADD "\$MAC_U" 2>/dev/null || true
      /usr/sbin/hostapd_cli -p "\$s_dir" -i "\$s_if" deauth "\$MAC_U" 2>/dev/null || true
    fi
  done

  for dev in \$(iw dev 2>/dev/null | awk '\$1=="Interface"{print \$2}'); do
    iw dev "\$dev" station del "\$MAC_L" 2>/dev/null || true
    iw dev "\$dev" station del "\$MAC_U" 2>/dev/null || true
  done
) >/dev/null 2>&1 &
exit 0
''';

        final shellRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: fileExecParams('/bin/sh', ['-c', cmdScript]),
        );
        shellSuccess = _execSucceeded(shellRes);
      } catch (_) {}

      return ubusSuccess || shellSuccess;
    } catch (e, stack) {
      Logger.exception('disconnectWirelessClient failed', e, stack);
      return false;
    }
  }

  @override
  Future<bool> pauseClientInternet(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String macAddress,
    required bool pause,
  }) async {
    if (pause) {
      return _enforceFirewallBlock(
        ipAddress: ipAddress,
        sysauth: sysauth,
        useHttps: useHttps,
        macAddress: macAddress,
        rulePrefix: 'Pause_Internet_',
      );
    } else {
      return _removeFirewallBlock(
        ipAddress: ipAddress,
        sysauth: sysauth,
        useHttps: useHttps,
        macAddress: macAddress,
      );
    }
  }

  @override
  Future<bool> addFirewallPortForward(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required FirewallPortForwarding portForward,
  }) async {
    final routerId = '${useHttps ? "https" : "http"}://$ipAddress';
    return await RouterScopedOperationQueue.instance.runLocked(
      routerId: routerId,
      domain: 'firewall',
      action: () async {
        try {
          final addRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'add',
            params: {
              'config': 'firewall',
              'type': 'redirect',
              'values': portForward.toUciValues(),
            },
          );
          if (addRes is List && addRes.isNotEmpty && addRes[0] != 0) {
            return false;
          }
          final addedSectionKey =
              (addRes is List && addRes.length > 1 && addRes[1] is Map)
              ? (addRes[1] as Map)['section']?.toString()
              : null;

          // Pass staged delta changes directly to uciApply with rollback protection
          final applied = await uciApply(
            ipAddress,
            sysauth,
            useHttps,
            rollback: true,
            timeout: 30,
          );
          if (!applied) {
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authenticated post-apply verification proving management RPC liveness
          final verifyRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'firewall'},
          );
          if (verifyRes is! List || verifyRes.length < 2 || verifyRes[0] != 0) {
            Logger.warning(
              'addFirewallPortForward verification failed: management RPC unreachable after apply',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authoritative state verification: verify added section exists
          final verifyUciValues = extractUciValuesMap(verifyRes[1]);
          if (addedSectionKey != null && addedSectionKey.isNotEmpty) {
            if (!hasUciSection(verifyUciValues, addedSectionKey)) {
              Logger.warning(
                'addFirewallPortForward verification failed: section $addedSectionKey missing after apply',
              );
              await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
              return false;
            }
          }

          final confirmed = await uciConfirm(ipAddress, sysauth, useHttps);
          if (!confirmed) {
            Logger.warning('addFirewallPortForward uciConfirm failed');
            return false;
          }

          try {
            await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: 'rc',
              method: 'init',
              params: {'name': 'firewall', 'action': 'reload'},
            );
          } catch (_) {}

          return true;
        } catch (e, stack) {
          Logger.exception('addFirewallPortForward failed', e, stack);
          await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
          return false;
        }
      },
    );
  }

  @override
  Future<bool> updateFirewallPortForward(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required FirewallPortForwarding portForward,
  }) async {
    if (portForward.sectionKey.trim().isEmpty) return false;
    final routerId = '${useHttps ? "https" : "http"}://$ipAddress';
    return await RouterScopedOperationQueue.instance.runLocked(
      routerId: routerId,
      domain: 'firewall',
      action: () async {
        try {
          final setRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'set',
            params: {
              'config': 'firewall',
              'section': portForward.sectionKey,
              'values': portForward.toUciValues(),
            },
          );
          if (setRes is List && setRes.isNotEmpty && setRes[0] != 0) {
            return false;
          }

          // Pass staged delta changes directly to uciApply with rollback protection
          final applied = await uciApply(
            ipAddress,
            sysauth,
            useHttps,
            rollback: true,
            timeout: 30,
          );
          if (!applied) {
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authenticated post-apply verification proving management RPC liveness
          final verifyRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'firewall'},
          );
          if (verifyRes is! List || verifyRes.length < 2 || verifyRes[0] != 0) {
            Logger.warning(
              'updateFirewallPortForward verification failed: management RPC unreachable after apply',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authoritative state verification: section exists with updated properties
          final verifyUciValues = extractUciValuesMap(verifyRes[1]);
          final targetSection = findUciSection(
            verifyUciValues,
            portForward.sectionKey,
          );
          if (targetSection == null) {
            Logger.warning(
              'updateFirewallPortForward verification failed: section ${portForward.sectionKey} missing after update',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }
          if (portForward.name.isNotEmpty &&
              targetSection['name']?.toString() != portForward.name) {
            Logger.warning(
              'updateFirewallPortForward verification failed: section ${portForward.sectionKey} name mismatch',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }
          if (portForward.target.isNotEmpty &&
              targetSection['target']?.toString().toUpperCase() !=
                  portForward.target.toUpperCase()) {
            Logger.warning(
              'updateFirewallPortForward verification failed: section ${portForward.sectionKey} target mismatch',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          final confirmed = await uciConfirm(ipAddress, sysauth, useHttps);
          if (!confirmed) {
            Logger.warning('updateFirewallPortForward uciConfirm failed');
            return false;
          }

          try {
            await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: 'rc',
              method: 'init',
              params: {'name': 'firewall', 'action': 'reload'},
            );
          } catch (_) {}

          return true;
        } catch (e, stack) {
          Logger.exception('updateFirewallPortForward failed', e, stack);
          await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
          return false;
        }
      },
    );
  }

  @override
  Future<bool> deleteFirewallPortForward(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionKey,
  }) async {
    if (sectionKey.trim().isEmpty) return false;
    final routerId = '${useHttps ? "https" : "http"}://$ipAddress';
    return await RouterScopedOperationQueue.instance.runLocked(
      routerId: routerId,
      domain: 'firewall',
      action: () async {
        try {
          final delRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'delete',
            params: {'config': 'firewall', 'section': sectionKey},
          );
          if (delRes is List && delRes.isNotEmpty && delRes[0] != 0) {
            return false;
          }

          // Pass staged delta changes directly to uciApply with rollback protection
          final applied = await uciApply(
            ipAddress,
            sysauth,
            useHttps,
            rollback: true,
            timeout: 30,
          );
          if (!applied) {
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authenticated post-apply verification proving management RPC liveness
          final verifyRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'firewall'},
          );
          if (verifyRes is! List || verifyRes.length < 2 || verifyRes[0] != 0) {
            Logger.warning(
              'deleteFirewallPortForward verification failed: management RPC unreachable after apply',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authoritative state verification: section is absent
          final verifyUciValues = extractUciValuesMap(verifyRes[1]);
          if (hasUciSection(verifyUciValues, sectionKey)) {
            Logger.warning(
              'deleteFirewallPortForward verification failed: section $sectionKey still present after deletion',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          final confirmed = await uciConfirm(ipAddress, sysauth, useHttps);
          if (!confirmed) {
            Logger.warning('deleteFirewallPortForward uciConfirm failed');
            return false;
          }

          try {
            await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: 'rc',
              method: 'init',
              params: {'name': 'firewall', 'action': 'reload'},
            );
          } catch (_) {}

          return true;
        } catch (e, stack) {
          Logger.exception('deleteFirewallPortForward failed', e, stack);
          await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
          return false;
        }
      },
    );
  }

  @override
  Future<bool> addFirewallCustomRule(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required FirewallCustomRule rule,
  }) async {
    final routerId = '${useHttps ? "https" : "http"}://$ipAddress';
    return await RouterScopedOperationQueue.instance.runLocked(
      routerId: routerId,
      domain: 'firewall',
      action: () async {
        try {
          final mgmtPorts = await discoverManagementPorts(
            ipAddress,
            sysauth,
            useHttps,
          );
          final isLockout = await SelfDeviceGuard.isManagementLockoutRisk(
            target: rule.target,
            srcZone: rule.srcZone,
            destZone: rule.destZone,
            srcMac: rule.srcMac,
            srcIp: rule.srcIp,
            destIp: rule.destIp,
            destPort: rule.destPort,
            proto: rule.proto,
            family: rule.family,
            enabled: rule.enabled,
            managementPorts: mgmtPorts,
            routerId: routerId,
            targetRouterIp: ipAddress,
          );
          if (isLockout) {
            Logger.warning(
              'SelfDeviceGuard blocked adding drop/reject rule affecting managing device/path',
            );
            return false;
          }

          final addRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'add',
            params: {
              'config': 'firewall',
              'type': 'rule',
              'values': rule.toUciValues(),
            },
          );
          if (addRes is List && addRes.isNotEmpty && addRes[0] != 0) {
            return false;
          }
          final addedSectionKey =
              (addRes is List && addRes.length > 1 && addRes[1] is Map)
              ? (addRes[1] as Map)['section']?.toString()
              : null;

          // Pass staged delta changes directly to uciApply with rollback protection
          final applied = await uciApply(
            ipAddress,
            sysauth,
            useHttps,
            rollback: true,
            timeout: 30,
          );
          if (!applied) {
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authenticated post-apply verification proving management RPC liveness
          final verifyRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'firewall'},
          );
          if (verifyRes is! List || verifyRes.length < 2 || verifyRes[0] != 0) {
            Logger.warning(
              'addFirewallCustomRule verification failed: management RPC unreachable after apply',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authoritative state verification: verify added section exists
          final verifyUciValues = extractUciValuesMap(verifyRes[1]);
          if (addedSectionKey != null && addedSectionKey.isNotEmpty) {
            if (!hasUciSection(verifyUciValues, addedSectionKey)) {
              Logger.warning(
                'addFirewallCustomRule verification failed: section $addedSectionKey missing after apply',
              );
              await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
              return false;
            }
          }

          final confirmed = await uciConfirm(ipAddress, sysauth, useHttps);
          if (!confirmed) {
            Logger.warning('addFirewallCustomRule uciConfirm failed');
            return false;
          }

          try {
            await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: 'rc',
              method: 'init',
              params: {'name': 'firewall', 'action': 'reload'},
            );
          } catch (_) {}

          return true;
        } catch (e, stack) {
          Logger.exception('addFirewallCustomRule failed', e, stack);
          await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
          return false;
        }
      },
    );
  }

  @override
  Future<bool> updateFirewallCustomRule(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required FirewallCustomRule rule,
  }) async {
    if (rule.sectionKey.trim().isEmpty) return false;
    final routerId = '${useHttps ? "https" : "http"}://$ipAddress';
    return await RouterScopedOperationQueue.instance.runLocked(
      routerId: routerId,
      domain: 'firewall',
      action: () async {
        try {
          final mgmtPorts = await discoverManagementPorts(
            ipAddress,
            sysauth,
            useHttps,
          );
          final isLockout = await SelfDeviceGuard.isManagementLockoutRisk(
            target: rule.target,
            srcZone: rule.srcZone,
            destZone: rule.destZone,
            srcMac: rule.srcMac,
            srcIp: rule.srcIp,
            destIp: rule.destIp,
            destPort: rule.destPort,
            proto: rule.proto,
            family: rule.family,
            enabled: rule.enabled,
            managementPorts: mgmtPorts,
            routerId: routerId,
            targetRouterIp: ipAddress,
          );
          if (isLockout) {
            Logger.warning(
              'SelfDeviceGuard blocked updating drop/reject rule affecting managing device/path',
            );
            return false;
          }

          final setRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'set',
            params: {
              'config': 'firewall',
              'section': rule.sectionKey,
              'values': rule.toUciValues(),
            },
          );
          if (setRes is List && setRes.isNotEmpty && setRes[0] != 0) {
            return false;
          }

          if (rule.destZone.trim().isEmpty) {
            try {
              await callWithContext(
                ipAddress,
                sysauth,
                useHttps,
                object: 'uci',
                method: 'delete',
                params: {
                  'config': 'firewall',
                  'section': rule.sectionKey,
                  'option': 'dest',
                },
              );
            } catch (e) {
              Logger.debug(
                'uci.delete dest option during updateFirewallCustomRule: $e',
              );
            }
          }

          // Pass staged delta changes directly to uciApply with rollback protection
          final applied = await uciApply(
            ipAddress,
            sysauth,
            useHttps,
            rollback: true,
            timeout: 30,
          );
          if (!applied) {
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authenticated post-apply verification proving management RPC liveness
          final verifyRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'firewall'},
          );
          if (verifyRes is! List || verifyRes.length < 2 || verifyRes[0] != 0) {
            Logger.warning(
              'updateFirewallCustomRule verification failed: management RPC unreachable after apply',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authoritative state verification: section exists with updated properties
          final verifyUciValues = extractUciValuesMap(verifyRes[1]);
          final targetSection = findUciSection(
            verifyUciValues,
            rule.sectionKey,
          );
          if (targetSection == null) {
            Logger.warning(
              'updateFirewallCustomRule verification failed: section ${rule.sectionKey} missing after update',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }
          if (rule.name.isNotEmpty &&
              targetSection['name']?.toString() != rule.name) {
            Logger.warning(
              'updateFirewallCustomRule verification failed: section ${rule.sectionKey} name mismatch',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }
          if (rule.target.isNotEmpty &&
              targetSection['target']?.toString().toUpperCase() !=
                  rule.target.toUpperCase()) {
            Logger.warning(
              'updateFirewallCustomRule verification failed: section ${rule.sectionKey} target mismatch',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          final confirmed = await uciConfirm(ipAddress, sysauth, useHttps);
          if (!confirmed) {
            Logger.warning('updateFirewallCustomRule uciConfirm failed');
            return false;
          }

          try {
            await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: 'rc',
              method: 'init',
              params: {'name': 'firewall', 'action': 'reload'},
            );
          } catch (_) {}

          return true;
        } catch (e, stack) {
          Logger.exception('updateFirewallCustomRule failed', e, stack);
          await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
          return false;
        }
      },
    );
  }

  @override
  Future<bool> deleteFirewallCustomRule(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionKey,
  }) async {
    if (sectionKey.trim().isEmpty) return false;
    final routerId = '${useHttps ? "https" : "http"}://$ipAddress';
    return await RouterScopedOperationQueue.instance.runLocked(
      routerId: routerId,
      domain: 'firewall',
      action: () async {
        try {
          final delRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'delete',
            params: {'config': 'firewall', 'section': sectionKey},
          );
          if (delRes is List && delRes.isNotEmpty && delRes[0] != 0) {
            return false;
          }

          // Pass staged delta changes directly to uciApply with rollback protection
          final applied = await uciApply(
            ipAddress,
            sysauth,
            useHttps,
            rollback: true,
            timeout: 30,
          );
          if (!applied) {
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authenticated post-apply verification proving management RPC liveness
          final verifyRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'firewall'},
          );
          if (verifyRes is! List || verifyRes.length < 2 || verifyRes[0] != 0) {
            Logger.warning(
              'deleteFirewallCustomRule verification failed: management RPC unreachable after apply',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authoritative state verification: section is absent
          final verifyUciValues = extractUciValuesMap(verifyRes[1]);
          if (hasUciSection(verifyUciValues, sectionKey)) {
            Logger.warning(
              'deleteFirewallCustomRule verification failed: section $sectionKey still present after deletion',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          final confirmed = await uciConfirm(ipAddress, sysauth, useHttps);
          if (!confirmed) {
            Logger.warning('deleteFirewallCustomRule uciConfirm failed');
            return false;
          }

          try {
            await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: 'rc',
              method: 'init',
              params: {'name': 'firewall', 'action': 'reload'},
            );
          } catch (_) {}

          return true;
        } catch (e, stack) {
          Logger.exception('deleteFirewallCustomRule failed', e, stack);
          await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
          return false;
        }
      },
    );
  }

  @override
  Future<bool> reorderFirewallCustomRules(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String targetSectionKey,
    required String siblingSectionKey,
    required List<String> expectedRuleOrder,
  }) async {
    final routerId = '${useHttps ? "https" : "http"}://$ipAddress';
    return await RouterScopedOperationQueue.instance.runLocked(
      routerId: routerId,
      domain: 'firewall',
      action: () async {
        try {
          // Step 3: Retrieve Fresh Authoritative UCI State & Slot Indices
          final getRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'firewall'},
          );
          if (getRes is! List || getRes.length < 2 || getRes[0] != 0) {
            return false;
          }

          final rawUci = getRes[1] as Map<String, dynamic>? ?? {};
          final rawValues = rawUci['values'];
          final Map<String, dynamic> uciValues = (rawValues is Map)
              ? Map<String, dynamic>.from(rawValues)
              : Map<String, dynamic>.from(rawUci);

          final sectionsList = <Map<String, dynamic>>[];
          int fallbackIdx = 0;
          uciValues.forEach((k, v) {
            if (v is Map) {
              final secKey = v['.name']?.toString() ?? k;
              final secType = v['.type']?.toString() ?? '';
              final idx = (v['.index'] is int)
                  ? v['.index'] as int
                  : int.tryParse(v['.index']?.toString() ?? '') ?? fallbackIdx;
              sectionsList.add({'key': secKey, 'type': secType, 'index': idx});
              fallbackIdx++;
            }
          });
          sectionsList.sort(
            (a, b) => (a['index'] as int).compareTo(b['index'] as int),
          );

          // Identify custom-rule slot indices in full section list S
          final ruleSlotIndices = <int>[];
          for (int i = 0; i < sectionsList.length; i++) {
            if (sectionsList[i]['type'] == 'rule') {
              ruleSlotIndices.add(i);
            }
          }

          final freshRuleOrder = ruleSlotIndices
              .map((idx) => sectionsList[idx]['key'] as String)
              .toList();

          // Step 4: Snapshot Stale-Order Preflight Verification
          if (expectedRuleOrder.isNotEmpty &&
              !listEquals(freshRuleOrder, expectedRuleOrder)) {
            Logger.warning(
              'reorderFirewallCustomRules aborted: freshRuleOrder ($freshRuleOrder) != expectedRuleOrder ($expectedRuleOrder)',
            );
            return false;
          }

          final jTarget = freshRuleOrder.indexOf(targetSectionKey);
          final jSibling = freshRuleOrder.indexOf(siblingSectionKey);
          if (jTarget == -1 || jSibling == -1) {
            return false;
          }
          if ((jSibling - jTarget).abs() != 1) {
            Logger.warning(
              'reorderFirewallCustomRules aborted: target ($jTarget) and sibling ($jSibling) are not strictly adjacent',
            );
            return false;
          }

          // Step 5: Exchange Identities Occupying the Two Custom-Rule Slots
          final fullSlotTarget = ruleSlotIndices[jTarget];
          final fullSlotSibling = ruleSlotIndices[jSibling];

          final sNew = List<String>.filled(sectionsList.length, '');
          for (int k = 0; k < sectionsList.length; k++) {
            if (!ruleSlotIndices.contains(k)) {
              sNew[k] = sectionsList[k]['key'] as String;
            } else {
              if (k == fullSlotTarget) {
                sNew[k] = siblingSectionKey;
              } else if (k == fullSlotSibling) {
                sNew[k] = targetSectionKey;
              } else {
                sNew[k] = sectionsList[k]['key'] as String;
              }
            }
          }

          // Step 6: Submit Complete Order
          final orderRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'order',
            params: {'config': 'firewall', 'sections': sNew},
          );
          if (orderRes is List && orderRes.isNotEmpty && orderRes[0] != 0) {
            return false;
          }

          // Step 7: ARM Kernel Rollback Watchdog (pass staged order delta directly to uciApply)
          final applied = await uciApply(
            ipAddress,
            sysauth,
            useHttps,
            rollback: true,
            timeout: 30,
          );
          if (!applied) {
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Step 9: Post-Mutation Authoritative Verification Rules
          final postGetRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'firewall'},
          );
          if (postGetRes is! List ||
              postGetRes.length < 2 ||
              postGetRes[0] != 0) {
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          final postRawUci = postGetRes[1] as Map<String, dynamic>? ?? {};
          final postRawValues = postRawUci['values'];
          final Map<String, dynamic> postUciValues = (postRawValues is Map)
              ? Map<String, dynamic>.from(postRawValues)
              : Map<String, dynamic>.from(postRawUci);

          final postSectionsList = <Map<String, dynamic>>[];
          int postFallbackIdx = 0;
          postUciValues.forEach((k, v) {
            if (v is Map) {
              final secKey = v['.name']?.toString() ?? k;
              final secType = v['.type']?.toString() ?? '';
              final idx = (v['.index'] is int)
                  ? v['.index'] as int
                  : int.tryParse(v['.index']?.toString() ?? '') ??
                        postFallbackIdx;
              postSectionsList.add({
                'key': secKey,
                'type': secType,
                'index': idx,
              });
              postFallbackIdx++;
            }
          });
          postSectionsList.sort(
            (a, b) => (a['index'] as int).compareTo(b['index'] as int),
          );

          // 5-Point Verification:
          // 1) Total count unchanged
          if (postSectionsList.length != sectionsList.length) {
            Logger.warning('reorder verification failed: length mismatch');
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // 2) Non-Rule Exact Index Preservation
          for (int k = 0; k < sectionsList.length; k++) {
            if (!ruleSlotIndices.contains(k)) {
              if (postSectionsList[k]['key'] != sectionsList[k]['key'] ||
                  postSectionsList[k]['type'] != sectionsList[k]['type']) {
                Logger.warning(
                  'reorder verification failed: non-rule index $k modified',
                );
                await uciRevert(
                  ipAddress,
                  sysauth,
                  useHttps,
                  config: 'firewall',
                );
                return false;
              }
            }
          }

          // 3) Custom-Rule Slot Preservation
          final postRuleSlotIndices = <int>[];
          for (int i = 0; i < postSectionsList.length; i++) {
            if (postSectionsList[i]['type'] == 'rule') {
              postRuleSlotIndices.add(i);
            }
          }
          if (!listEquals(postRuleSlotIndices, ruleSlotIndices)) {
            Logger.warning(
              'reorder verification failed: rule slot indices shifted',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // 4) Untouched Custom-Rule Slot Invariance
          for (int j = 0; j < ruleSlotIndices.length; j++) {
            if (j != jTarget && j != jSibling) {
              final slot = ruleSlotIndices[j];
              if (postSectionsList[slot]['key'] != sectionsList[slot]['key']) {
                Logger.warning(
                  'reorder verification failed: untouched rule slot $slot modified',
                );
                await uciRevert(
                  ipAddress,
                  sysauth,
                  useHttps,
                  config: 'firewall',
                );
                return false;
              }
            }
          }

          // 5) Slot Identity Exchange
          if (postSectionsList[fullSlotTarget]['key'] != siblingSectionKey ||
              postSectionsList[fullSlotSibling]['key'] != targetSectionKey) {
            Logger.warning(
              'reorder verification failed: target/sibling not properly exchanged',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Step 11: Disarm Rollback & Finalize
          final confirmed = await uciConfirm(ipAddress, sysauth, useHttps);
          if (!confirmed) {
            Logger.warning('reorderFirewallCustomRules uciConfirm failed');
            return false;
          }

          try {
            await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: 'rc',
              method: 'init',
              params: {'name': 'firewall', 'action': 'reload'},
            );
          } catch (_) {}

          return true;
        } catch (e, stack) {
          Logger.exception('reorderFirewallCustomRules failed', e, stack);
          await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
          return false;
        }
      },
    );
  }

  @visibleForTesting
  static Map<String, dynamic> extractUciValuesMap(dynamic rawData) {
    if (rawData is Map) {
      if (rawData['values'] is Map) {
        return Map<String, dynamic>.from(rawData['values'] as Map);
      }
      return Map<String, dynamic>.from(rawData);
    }
    return {};
  }

  @visibleForTesting
  static Map<String, dynamic>? findUciSection(
    Map<String, dynamic> uciValues,
    String sectionKey,
  ) {
    if (uciValues.containsKey(sectionKey) && uciValues[sectionKey] is Map) {
      return Map<String, dynamic>.from(uciValues[sectionKey] as Map);
    }
    for (final v in uciValues.values) {
      if (v is Map && v['.name']?.toString() == sectionKey) {
        return Map<String, dynamic>.from(v);
      }
    }
    return null;
  }

  @visibleForTesting
  static bool hasUciSection(Map<String, dynamic> uciValues, String sectionKey) {
    return findUciSection(uciValues, sectionKey) != null;
  }

  @visibleForTesting
  static void extractPortsFromUciSpec(dynamic spec, Set<int> out) {
    if (spec == null) return;
    final list = spec is List ? spec : [spec];
    for (final item in list) {
      final raw = item.toString().trim();
      if (raw.isEmpty) continue;
      // Split whitespace so both multi-port strings ("80 8080") and nginx
      // flags ("443 ssl", "[::]:8443 ssl default_server") parse cleanly.
      for (final str in raw.split(RegExp(r'\s+'))) {
        if (str.isEmpty) continue;
        if (str.contains(']:')) {
          // Bracketed IPv6 address with port, e.g. '[::]:80' or '[2001:db8::1]:8443'
          final colonIdx = str.lastIndexOf(']:');
          final portStr = str.substring(colonIdx + 2);
          final p = int.tryParse(portStr);
          if (p != null && p >= 1 && p <= 65535) out.add(p);
        } else if (str.contains(':')) {
          // Single colon indicates IPv4:port or host:port, e.g. '0.0.0.0:80' or '192.168.1.1:2222'.
          // Multiple colons without brackets indicates an IPv6 address without port (e.g. '2001:db8::1').
          final colonCount = ':'.allMatches(str).length;
          if (colonCount == 1) {
            final lastColon = str.lastIndexOf(':');
            final portStr = str.substring(lastColon + 1);
            final p = int.tryParse(portStr);
            if (p != null && p >= 1 && p <= 65535) out.add(p);
          }
        } else {
          // Raw integer port string, e.g. '80', '22', '8443'
          final p = int.tryParse(str);
          if (p != null && p >= 1 && p <= 65535) out.add(p);
        }
      }
    }
  }

  static void _extractPortsFromUciSpec(dynamic spec, Set<int> out) =>
      extractPortsFromUciSpec(spec, out);

  @override
  Future<Set<int>> discoverManagementPorts(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    final routerId = '${useHttps ? "https" : "http"}://$ipAddress';
    final ports = <int>{22, 80, 443};

    // 1. Current active connection port
    try {
      final uri = _buildUrl(ipAddress, useHttps, '');
      if (uri.hasPort && uri.port > 0) {
        ports.add(uri.port);
      }
    } catch (_) {}

    // 2. Discover uhttpd HTTP/HTTPS listening ports
    try {
      final uhttpdRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'uhttpd'},
      );
      if (uhttpdRes is List && uhttpdRes.length > 1 && uhttpdRes[0] == 0) {
        final rawData = uhttpdRes[1];
        final Map? values = (rawData is Map && rawData['values'] is Map)
            ? rawData['values'] as Map
            : (rawData is Map ? rawData : null);
        if (values != null) {
          for (final sec in values.values) {
            if (sec is Map) {
              _extractPortsFromUciSpec(sec['listen_http'], ports);
              _extractPortsFromUciSpec(sec['listen_https'], ports);
            }
          }
        }
      }
    } catch (_) {}

    // 3. Discover nginx HTTP/HTTPS listening ports (used by GL.iNet and custom images)
    try {
      final nginxRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'nginx'},
      );
      if (nginxRes is List && nginxRes.length > 1 && nginxRes[0] == 0) {
        final rawData = nginxRes[1];
        final Map? values = (rawData is Map && rawData['values'] is Map)
            ? rawData['values'] as Map
            : (rawData is Map ? rawData : null);
        if (values != null) {
          for (final sec in values.values) {
            if (sec is Map) {
              _extractPortsFromUciSpec(sec['listen'], ports);
              _extractPortsFromUciSpec(sec['listen_http'], ports);
              _extractPortsFromUciSpec(sec['listen_https'], ports);
              _extractPortsFromUciSpec(sec['listen_port'], ports);
              _extractPortsFromUciSpec(sec['ssl_port'], ports);
              _extractPortsFromUciSpec(sec['port'], ports);
            }
          }
        }
      }
    } catch (_) {}

    // 4. Discover dropbear SSH listening ports
    try {
      final dropbearRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'dropbear'},
      );
      if (dropbearRes is List &&
          dropbearRes.length > 1 &&
          dropbearRes[0] == 0) {
        final rawData = dropbearRes[1];
        final Map? values = (rawData is Map && rawData['values'] is Map)
            ? rawData['values'] as Map
            : (rawData is Map ? rawData : null);
        if (values != null) {
          for (final sec in values.values) {
            if (sec is Map) {
              _extractPortsFromUciSpec(sec['Port'] ?? sec['port'], ports);
            }
          }
        }
      }
    } catch (_) {}

    SelfDeviceGuard.setDiscoveredManagementPorts(routerId, ports);
    SelfDeviceGuard.setDiscoveredManagementPorts(ipAddress, ports);
    return ports;
  }

  @override
  Future<bool> applyPerDeviceNetworkAccessPolicy(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required NetworkAccessPolicy policy,
    required RouterCapabilities capabilities,
  }) async {
    if (!capabilities.hasUciWriteAccess) {
      Logger.warning(
        'applyPerDeviceNetworkAccessPolicy aborted: router has no UCI write access',
      );
      return false;
    }

    final routerId = '${useHttps ? "https" : "http"}://$ipAddress';
    if (policy.isEffectivelyBlocked) {
      final isSelf = await SelfDeviceGuard.isSelfDevice(
        policy.targetMac,
        null,
        routerId,
      );
      if (isSelf) {
        Logger.warning(
          'SelfDeviceGuard aborted: cannot block managing device (${policy.targetMac})',
        );
        return false;
      }
    }

    return await RouterScopedOperationQueue.instance.runLocked(
      routerId: routerId,
      domain: 'firewall',
      action: () async {
        try {
          final getRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'firewall'},
          );

          if (getRes is! List || getRes.length < 2 || getRes[0] != 0) {
            return false;
          }

          final overview = FirewallOverview.fromUciData(
            getRes[1] as Map<String, dynamic>?,
            backend: capabilities.firewallBackend,
          );

          final mutations = FirewallPolicyTranslator.translatePolicyToUci(
            policy: policy,
            capabilities: capabilities,
            existingRules: overview.customRules,
          );

          if (mutations.isEmpty) {
            return true;
          }

          for (final mutation in mutations) {
            switch (mutation.type) {
              case UciMutationType.add:
                await callWithContext(
                  ipAddress,
                  sysauth,
                  useHttps,
                  object: 'uci',
                  method: 'add',
                  params: {
                    'config': 'firewall',
                    'type': 'rule',
                    'values': mutation.values,
                  },
                );
                break;
              case UciMutationType.set:
                if (mutation.sectionKey != null) {
                  await callWithContext(
                    ipAddress,
                    sysauth,
                    useHttps,
                    object: 'uci',
                    method: 'set',
                    params: {
                      'config': 'firewall',
                      'section': mutation.sectionKey!,
                      'values': mutation.values,
                    },
                  );
                }
                break;
              case UciMutationType.delete:
                if (mutation.sectionKey != null) {
                  await callWithContext(
                    ipAddress,
                    sysauth,
                    useHttps,
                    object: 'uci',
                    method: 'delete',
                    params: {
                      'config': 'firewall',
                      'section': mutation.sectionKey!,
                    },
                  );
                }
                break;
              case UciMutationType.none:
                break;
            }
          }

          // Pass staged delta changes directly to uciApply with rollback protection
          final applied = await uciApply(
            ipAddress,
            sysauth,
            useHttps,
            rollback: true,
            timeout: 30,
          );
          if (!applied) {
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authenticated post-apply verification proving management RPC liveness
          final verifyRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'firewall'},
          );
          if (verifyRes is! List || verifyRes.length < 2 || verifyRes[0] != 0) {
            Logger.warning(
              'applyPerDeviceNetworkAccessPolicy verification failed: management RPC unreachable after apply',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          // Authoritative state verification: deleted sections absent & policy state matched
          final verifyUciValues = extractUciValuesMap(verifyRes[1]);
          for (final mutation in mutations) {
            if (mutation.type == UciMutationType.delete &&
                mutation.sectionKey != null) {
              if (hasUciSection(verifyUciValues, mutation.sectionKey!)) {
                Logger.warning(
                  'applyPerDeviceNetworkAccessPolicy verification failed: deleted section ${mutation.sectionKey} still present',
                );
                await uciRevert(
                  ipAddress,
                  sysauth,
                  useHttps,
                  config: 'firewall',
                );
                return false;
              }
            }
          }

          final verifyOverview = FirewallOverview.fromUciData(
            verifyRes[1] as Map<String, dynamic>?,
            backend: capabilities.firewallBackend,
          );
          final recognized = FirewallPolicyTranslator.recognizePolicy(
            targetMac: policy.targetMac,
            rules: verifyOverview.customRules,
          );
          if (policy.isEffectivelyBlocked && !recognized.hasActiveBlock) {
            Logger.warning(
              'applyPerDeviceNetworkAccessPolicy verification failed: block not active after apply',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          } else if (!policy.isEffectivelyBlocked &&
              recognized.hasActiveBlock) {
            Logger.warning(
              'applyPerDeviceNetworkAccessPolicy verification failed: block still active after unblock apply',
            );
            await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
            return false;
          }

          final confirmed = await uciConfirm(ipAddress, sysauth, useHttps);
          if (!confirmed) {
            Logger.warning(
              'applyPerDeviceNetworkAccessPolicy uciConfirm failed',
            );
            return false;
          }

          try {
            await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: 'rc',
              method: 'init',
              params: {'name': 'firewall', 'action': 'reload'},
            );
          } catch (_) {}

          return true;
        } catch (e, stack) {
          Logger.exception(
            'applyPerDeviceNetworkAccessPolicy failed',
            e,
            stack,
          );
          await uciRevert(ipAddress, sysauth, useHttps, config: 'firewall');
          return false;
        }
      },
    );
  }

  @override
  Future<bool> applyClientSpeedLimits(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required List<ClientSpeedLimit> limits,
    required RouterCapabilities capabilities,
  }) async {
    final result = await applyClientSpeedLimitsDetailed(
      ipAddress,
      sysauth,
      useHttps,
      limits: limits,
      capabilities: capabilities,
    );
    return result.isSuccess;
  }

  @override
  Future<RpcResult<String>> applyClientSpeedLimitsDetailed(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required List<ClientSpeedLimit> limits,
    required RouterCapabilities capabilities,
  }) async {
    final routerId = '${useHttps ? "https" : "http"}://$ipAddress';
    return await RouterScopedOperationQueue.instance.runLocked<
      RpcResult<String>
    >(
      routerId: routerId,
      domain: 'qos',
      action: () async {
        try {
          final activeLimits = limits
              .where((l) => l.isEffectivelyRestricted)
              .toList();

          final qosScript = ClientSpeedLimitTranslator.generateQosScript(
            limits,
          );
          final initScript =
              ClientSpeedLimitTranslator.generateInitServiceScript();

          // 1. Write /usr/sbin/yala-qos via file.write (preferred)
          final writeRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'file',
            method: 'write',
            params: {
              'path': ClientSpeedLimitTranslator.scriptPath,
              'data': qosScript,
            },
          );

          bool isPermDenied(dynamic res) =>
              res is List && res.isNotEmpty && res[0] == 6;

          bool writeOk = execSucceeded(writeRes);
          bool sawShPermDenied = false;

          // Fallback 1: fileExecParams heredoc (always try even when
          // file.write returns [6], since Yala's rpcd ACL grants /bin/sh
          // exec without granting file.write outside /etc/config and /tmp).
          if (!writeOk) {
            try {
              final shRes = await callWithContext(
                ipAddress,
                sysauth,
                useHttps,
                object: 'file',
                method: 'exec',
                params: fileExecParams('/bin/sh', [
                  '-c',
                  "cat << 'EOF' > ${ClientSpeedLimitTranslator.scriptPath}\n$qosScript\nEOF",
                ]),
              );
              writeOk = execSucceeded(shRes);
              sawShPermDenied = isPermDenied(shRes);
            } catch (e) {
              if (e.toString().toLowerCase().contains('access denied')) {
                sawShPermDenied = true;
              }
            }
          }

          // Fallback 2: fileExecArgs heredoc (older rpcd / 19.07)
          if (!writeOk && !sawShPermDenied) {
            try {
              final shRes2 = await callWithContext(
                ipAddress,
                sysauth,
                useHttps,
                object: 'file',
                method: 'exec',
                params: fileExecArgs('/bin/sh', [
                  '-c',
                  "cat << 'EOF' > ${ClientSpeedLimitTranslator.scriptPath}\n$qosScript\nEOF",
                ]),
              );
              writeOk = execSucceeded(shRes2);
              sawShPermDenied = isPermDenied(shRes2);
            } catch (e) {
              if (e.toString().toLowerCase().contains('access denied')) {
                sawShPermDenied = true;
              }
            }
          }

          final sawPermDenied = sawShPermDenied && isPermDenied(writeRes);

          if (!writeOk) {
            Logger.warning(
              'applyClientSpeedLimitsDetailed: failed to write ${ClientSpeedLimitTranslator.scriptPath} (permDenied=$sawPermDenied)',
            );
            if (sawPermDenied) {
              return RpcResult.permissionDenied(
                'Router RPC write/exec permission denied. Grant RPC permissions in Settings -> RPC & Permissions.',
              );
            }
            return RpcResult.failed(
              'Failed to write QoS script to router. Check RPC write permissions.',
            );
          }

          // 2. Write /etc/init.d/yala-qos service script for boot persistence
          final initWriteRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'file',
            method: 'write',
            params: {
              'path': ClientSpeedLimitTranslator.initServicePath,
              'data': initScript,
            },
          );
          if (!execSucceeded(initWriteRes)) {
            final fallback = await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: 'file',
              method: 'exec',
              params: fileExecParams('/bin/sh', [
                '-c',
                "cat << 'EOF' > ${ClientSpeedLimitTranslator.initServicePath}\n$initScript\nEOF",
              ]),
            );
            if (!execSucceeded(fallback)) {
              final fallback2 = await callWithContext(
                ipAddress,
                sysauth,
                useHttps,
                object: 'file',
                method: 'exec',
                params: fileExecArgs('/bin/sh', [
                  '-c',
                  "cat << 'EOF' > ${ClientSpeedLimitTranslator.initServicePath}\n$initScript\nEOF",
                ]),
              );
              // Init service write failure is non-fatal (boot persistence only)
              if (!execSucceeded(fallback2)) {
                Logger.warning(
                  'applyClientSpeedLimitsDetailed: init service write failed (non-fatal)',
                );
              }
            }
          }

          // 3. Make scripts executable and apply / stop.
          // Capture exit code ($RC) before enable/cleanup so script errors
          // (e.g. YALA_QOS_ERR:TC_MISSING / TC_APPLY_FAILED) aren't masked.
          final actionCmd = activeLimits.isEmpty
              ? 'chmod +x ${ClientSpeedLimitTranslator.scriptPath} ${ClientSpeedLimitTranslator.initServicePath} 2>/dev/null; '
                    '${ClientSpeedLimitTranslator.scriptPath} stop; RC=\$?; '
                    'if [ "\$RC" -eq 0 ]; then '
                    '${ClientSpeedLimitTranslator.initServicePath} disable 2>/dev/null || true; '
                    'rm -f ${ClientSpeedLimitTranslator.legacyNftablesPath} 2>/dev/null || true; '
                    'fi; exit \$RC'
              : 'chmod +x ${ClientSpeedLimitTranslator.scriptPath} ${ClientSpeedLimitTranslator.initServicePath} 2>/dev/null; '
                    '${ClientSpeedLimitTranslator.scriptPath} apply; RC=\$?; '
                    'if [ "\$RC" -eq 0 ]; then '
                    '${ClientSpeedLimitTranslator.initServicePath} enable 2>/dev/null || true; '
                    'rm -f ${ClientSpeedLimitTranslator.legacyNftablesPath} 2>/dev/null || true; '
                    'fi; exit \$RC';

          Future<dynamic> runActionWithArgsFallback() async {
            dynamic res;
            bool tryFallback = false;
            try {
              res = await callWithContext(
                ipAddress,
                sysauth,
                useHttps,
                object: 'file',
                method: 'exec',
                params: fileExecParams('/bin/sh', ['-c', actionCmd]),
              );
              if (res == null ||
                  (res is List &&
                      res.isNotEmpty &&
                      res[0] != 0 &&
                      res[0] != 6)) {
                tryFallback = true;
              }
            } catch (e) {
              if (e.toString().toLowerCase().contains('access denied')) {
                rethrow;
              }
              tryFallback = true;
            }
            if (tryFallback) {
              res = await callWithContext(
                ipAddress,
                sysauth,
                useHttps,
                object: 'file',
                method: 'exec',
                params: fileExecArgs('/bin/sh', ['-c', actionCmd]),
              );
            }
            return res;
          }

          final execRes = await runActionWithArgsFallback();

          final rawResult = RpcResult.classifyExecResult<String>(execRes, (
            data,
          ) {
            if (data is Map && (data['code'] == null || data['code'] == 0)) {
              final out = data['stdout']?.toString().trim() ?? '';
              return out.isNotEmpty ? out : 'ok';
            }
            return '';
          });

          if (!rawResult.isSuccess) {
            final errMsg = rawResult.errorMessage ?? '';
            Logger.warning(
              'applyClientSpeedLimitsDetailed: script returned error: $errMsg',
            );
            if (errMsg.contains('YALA_QOS_ERR:TC_MISSING')) {
              return RpcResult.failed(
                'tc utility missing on router. Install tc-tiny (or tc) to enforce download limits.',
                code: rawResult.errorCode,
              );
            }
            if (errMsg.contains('YALA_QOS_ERR:TC_APPLY_FAILED')) {
              return RpcResult.failed(
                'Failed to apply traffic control rules on router. Ensure kmod-sched-core is installed.',
                code: rawResult.errorCode,
              );
            }
          }

          return rawResult;
        } catch (e, stack) {
          Logger.exception('applyClientSpeedLimitsDetailed failed', e, stack);
          return RpcResult.failed(e.toString());
        }
      },
    );
  }

  Future<dynamic> _runShellProbeWithFallback(
    String ipAddress,
    String sysauth,
    bool useHttps,
    String script,
  ) async {
    dynamic res;
    bool tryFallback = false;
    try {
      res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: fileExecParams('/bin/sh', ['-c', script]),
      );
      if (res == null ||
          (res is List && res.isNotEmpty && res[0] != 0 && res[0] != 6)) {
        tryFallback = true;
      }
    } catch (e) {
      if (!e.toString().toLowerCase().contains('access denied')) {
        tryFallback = true;
      } else {
        return null;
      }
    }
    if (tryFallback) {
      try {
        res = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: fileExecArgs('/bin/sh', ['-c', script]),
        );
      } catch (_) {
        return null;
      }
    }
    return res;
  }

  static String? _extractProbeStdout(dynamic probeRes) {
    if (probeRes is List && probeRes.length > 1 && probeRes[0] == 0) {
      final body = probeRes[1];
      if (body is Map) {
        return body['stdout']?.toString();
      }
    } else if (probeRes is Map) {
      return probeRes['stdout']?.toString();
    }
    return null;
  }

  @override
  Future<BandwidthThrottlingPrerequisites>
  checkBandwidthThrottlingPrerequisites(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    // Shell probe script: outputs key=value lines for each binary/module
    const probeScript = r'''
KVER=$(uname -r 2>/dev/null)
has_mod() {
  [ -d "/sys/module/$1" ] && return 0
  for f in /lib/modules/"$KVER"/"$1".ko* /lib/modules/"$KVER"/kernel/net/sched/"$1".ko*; do
    [ -e "$f" ] && return 0
  done
  grep -q "$1" /lib/modules/"$KVER"/modules.builtin 2>/dev/null && return 0
  return 1
}
TC_CAND=$(command -v tc 2>/dev/null || ([ -x /usr/sbin/tc ] && echo /usr/sbin/tc) || ([ -x /sbin/tc ] && echo /sbin/tc) || true)
if [ -n "$TC_CAND" ] && "$TC_CAND" -V >/dev/null 2>&1; then
  echo "TC=1"
else
  echo "TC=0"
fi
if command -v nft >/dev/null 2>&1 || [ -x /usr/sbin/nft ] || [ -x /sbin/nft ]; then
  echo "NFT=1"
else
  echo "NFT=0"
fi
if has_mod sch_htb; then echo "HTB=1"; else echo "HTB=0"; fi
if has_mod cls_u32; then echo "U32=1"; else echo "U32=0"; fi
if has_mod act_police; then echo "POLICE=1"; else echo "POLICE=0"; fi
''';

    Future<dynamic> runProbeExec() =>
        _runShellProbeWithFallback(ipAddress, sysauth, useHttps, probeScript);

    (bool, bool) parseFlowOffload(dynamic fwRes) {
      bool softwareOffload = false;
      bool hardwareOffload = false;
      Map<String, dynamic>? fwValues;
      if (fwRes is List && fwRes.length > 1 && fwRes[0] == 0) {
        final body = fwRes[1];
        if (body is Map && body['values'] is Map) {
          fwValues = Map<String, dynamic>.from(body['values'] as Map);
        } else if (body is Map) {
          fwValues = Map<String, dynamic>.from(body);
        }
      } else if (fwRes is Map && fwRes['values'] is Map) {
        fwValues = Map<String, dynamic>.from(fwRes['values'] as Map);
      }
      if (fwValues != null) {
        for (final sec in fwValues.values) {
          if (sec is Map && sec['.type'] == 'defaults') {
            softwareOffload =
                sec['flow_offloading'] == '1' ||
                sec['flow_offloading'] == 1 ||
                sec['flow_offloading'] == true;
            hardwareOffload =
                sec['flow_offloading_hw'] == '1' ||
                sec['flow_offloading_hw'] == 1 ||
                sec['flow_offloading_hw'] == true;
            break;
          }
        }
      }
      return (softwareOffload, hardwareOffload);
    }

    Future<(bool, bool)> extractBinaryFlags(
      String ip,
      String sid,
      bool https,
    ) async {
      // Fallback using standard stock LuCI file.list / file.stat ACLs
      final listRes = await Future.wait([
        callWithContext(
          ip,
          sid,
          https,
          object: 'file',
          method: 'list',
          params: {'path': '/sbin'},
        ).catchError((_) => null),
        callWithContext(
          ip,
          sid,
          https,
          object: 'file',
          method: 'list',
          params: {'path': '/usr/sbin'},
        ).catchError((_) => null),
      ]);

      int listSuccessCount = 0;
      bool tcCandidateFound = false;
      bool nftFound = false;
      for (final res in listRes) {
        if (res is List && res.length > 1 && res[0] == 0 && res[1] is Map) {
          final entries = res[1]['entries'];
          if (entries is List) {
            listSuccessCount++;
            for (final item in entries) {
              if (item is Map) {
                final name = item['name']?.toString();
                if (name == 'tc') tcCandidateFound = true;
                if (name == 'nft') nftFound = true;
              }
            }
          }
        }
      }
      bool isRealTcStat(dynamic statRes) {
        if (statRes is List &&
            statRes.length > 1 &&
            statRes[0] == 0 &&
            statRes[1] is Map) {
          final targetPath = statRes[1]['path']?.toString() ?? '';
          // OpenWrt apk alternatives leaves a /sbin/tc -> /bin/busybox stub after tc-tiny removal
          return !targetPath.endsWith('/busybox');
        }
        return false;
      }

      if (listSuccessCount < 2) {
        // Secondary file.stat check if either directory listing was restricted
        final statRes = await Future.wait([
          callWithContext(
            ip,
            sid,
            https,
            object: 'file',
            method: 'stat',
            params: {'path': '/usr/sbin/tc'},
          ).catchError((_) => null),
          callWithContext(
            ip,
            sid,
            https,
            object: 'file',
            method: 'stat',
            params: {'path': '/sbin/tc'},
          ).catchError((_) => null),
          callWithContext(
            ip,
            sid,
            https,
            object: 'file',
            method: 'stat',
            params: {'path': '/usr/sbin/nft'},
          ).catchError((_) => null),
        ]);
        final tcUsr = isRealTcStat(statRes[0]);
        final tcSbin = isRealTcStat(statRes[1]);
        final nftUsr =
            statRes[2] is List && statRes[2].isNotEmpty && statRes[2][0] == 0;
        final anyStatResponded = statRes.any(
          (r) => r is List && r.isNotEmpty && (r[0] == 0 || r[0] == 4),
        );
        if (!anyStatResponded) {
          throw StateError('file.list and file.stat unavailable');
        }
        return (tcUsr || tcSbin, nftFound || nftUsr);
      }

      bool tcVerified = false;
      if (tcCandidateFound) {
        final tcStats = await Future.wait([
          callWithContext(
            ip,
            sid,
            https,
            object: 'file',
            method: 'stat',
            params: {'path': '/usr/sbin/tc'},
          ).catchError((_) => null),
          callWithContext(
            ip,
            sid,
            https,
            object: 'file',
            method: 'stat',
            params: {'path': '/sbin/tc'},
          ).catchError((_) => null),
        ]);
        tcVerified = isRealTcStat(tcStats[0]) || isRealTcStat(tcStats[1]);
      }
      return (tcVerified, nftFound);
    }

    Future<BandwidthThrottlingPrerequisites?> probeViaStockLuciAcls(
      dynamic fwRes,
    ) async {
      try {
        final binFuture = extractBinaryFlags(ipAddress, sysauth, useHttps);
        final boardFuture = callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'system',
          method: 'board',
          params: {},
        ).catchError((_) => null);
        final sysModFuture = callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'list',
          params: {'path': '/sys/module'},
        ).catchError((_) => null);

        final results = await Future.wait([
          binFuture,
          boardFuture,
          sysModFuture,
        ]);
        final (tcAvail, nftAvail) = results[0] as (bool, bool);
        final boardRes = results[1];
        final sysModRes = results[2];

        String? kernelVer;
        if (boardRes is List &&
            boardRes.length > 1 &&
            boardRes[0] == 0 &&
            boardRes[1] is Map) {
          kernelVer = boardRes[1]['kernel']?.toString();
        }

        final modNames = <String>{};
        if (sysModRes is List &&
            sysModRes.length > 1 &&
            sysModRes[0] == 0 &&
            sysModRes[1] is Map) {
          final entries = sysModRes[1]['entries'];
          if (entries is List) {
            for (final item in entries) {
              if (item is Map && item['name'] != null) {
                modNames.add(item['name'].toString());
              }
            }
          }
        }

        if (kernelVer != null && kernelVer.isNotEmpty) {
          final modListRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'file',
            method: 'list',
            params: {'path': '/lib/modules/$kernelVer'},
          ).catchError((_) => null);
          if (modListRes is List &&
              modListRes.length > 1 &&
              modListRes[0] == 0 &&
              modListRes[1] is Map) {
            final entries = modListRes[1]['entries'];
            if (entries is List) {
              for (final item in entries) {
                final name =
                    (item is Map ? item['name']?.toString() : null) ?? '';
                if (name.startsWith('sch_htb.ko')) modNames.add('sch_htb');
                if (name.startsWith('cls_u32.ko')) modNames.add('cls_u32');
                if (name.startsWith('act_police.ko')) {
                  modNames.add('act_police');
                }
              }
            }
          }
        }

        bool htbAvail = modNames.contains('sch_htb');
        bool u32Avail = modNames.contains('cls_u32');
        bool policeAvail = modNames.contains('act_police');

        // Also check stock LuCI package-manager-call list-installed if kmods appear absent
        // (covers built-in kernel scheduler configs where /lib/modules lacks .ko files)
        if (!htbAvail || !u32Avail) {
          final pmcRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'file',
            method: 'exec',
            params: fileExecParams('/usr/libexec/package-manager-call', [
              'list-installed',
            ]),
          ).catchError((_) => null);
          if (pmcRes is List &&
              pmcRes.length > 1 &&
              pmcRes[0] == 0 &&
              pmcRes[1] is Map) {
            final out = pmcRes[1]['stdout']?.toString() ?? '';
            if (out.contains('kmod-sched-core')) {
              htbAvail = true;
              u32Avail = true;
            }
            if (out.contains('kmod-sched-act-police')) {
              policeAvail = true;
            }
          }
        }

        final (softwareOffload, hardwareOffload) = parseFlowOffload(fwRes);

        return BandwidthThrottlingPrerequisites(
          tcAvailable: tcAvail,
          schedModulesAvailable: htbAvail && u32Avail,
          nftAvailable: nftAvail,
          actPoliceAvailable: policeAvail,
          softwareFlowOffloading: softwareOffload,
          hardwareFlowOffloading: hardwareOffload,
        );
      } catch (_) {
        return null;
      }
    }

    try {
      // Run probe and firewall UCI read concurrently
      final results = await Future.wait([
        runProbeExec(),
        callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'get',
          params: {'config': 'firewall'},
        ).catchError((_) => null),
      ]);

      final probeRes = results[0];
      final fwRes = results[1];

      // Parse probe output — if /bin/sh exec is ACL-restricted, fall back to
      // stock LuCI file.list / file.stat / system.board / package-manager-call.
      final probeOutput = _extractProbeStdout(probeRes);

      if (probeOutput == null || probeOutput.isEmpty) {
        final stockFallback = await probeViaStockLuciAcls(fwRes);
        if (stockFallback != null) {
          return stockFallback;
        }
        Logger.warning(
          'checkBandwidthThrottlingPrerequisites: probe returned no output — treating as failed probe',
        );
        return const BandwidthThrottlingPrerequisites.failed();
      }

      bool tcAvail = false;
      bool nftAvail = false;
      bool htbAvail = false;
      bool u32Avail = false;
      bool policeAvail = false;

      for (final line in probeOutput.split('\n')) {
        final parts = line.trim().split('=');
        if (parts.length != 2) continue;
        final key = parts[0].trim();
        final val = parts[1].trim() == '1';
        switch (key) {
          case 'TC':
            tcAvail = val;
          case 'NFT':
            nftAvail = val;
          case 'HTB':
            htbAvail = val;
          case 'U32':
            u32Avail = val;
          case 'POLICE':
            policeAvail = val;
        }
      }

      // Parse firewall flow offloading state
      final (softwareOffload, hardwareOffload) = parseFlowOffload(fwRes);

      return BandwidthThrottlingPrerequisites(
        tcAvailable: tcAvail,
        schedModulesAvailable: htbAvail && u32Avail,
        nftAvailable: nftAvail,
        actPoliceAvailable: policeAvail,
        softwareFlowOffloading: softwareOffload,
        hardwareFlowOffloading: hardwareOffload,
      );
    } catch (e, stack) {
      Logger.exception(
        'checkBandwidthThrottlingPrerequisites failed',
        e,
        stack,
      );
      return const BandwidthThrottlingPrerequisites.failed();
    }
  }

  @override
  Future<FlowOffloadingRuntimeProbe> probeFlowOffloadingRuntime(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    const probeScript = r'''
KVER=$(uname -r 2>/dev/null)
if [ -d /sys/kernel/debug/ppe0 ] || [ -d /sys/kernel/debug/ppe1 ]; then echo "PPE=1"; else echo "PPE=0"; fi
if [ -d /sys/module/nf_flow_table_hw ] || [ -e /etc/modules.d/nf-flow ] || grep -q "nf_flow_table_hw" /lib/modules/"$KVER"/modules.builtin /lib/modules/"$KVER"/modules.dep 2>/dev/null; then
  echo "HW_MOD=1"
else
  echo "HW_MOD=0"
fi
WED=""
for f in /sys/module/mt7915e/parameters/wed_enable /sys/module/mt7996e/parameters/wed_enable; do
  if [ -r "$f" ]; then
    WED=$(cat "$f" 2>/dev/null | tr -d ' \r\n')
    break
  fi
done
echo "WED=$WED"
FT_OUT=$(nft list flowtables inet 2>/dev/null || true)
if echo "$FT_OUT" | grep -q "flowtable "; then echo "FT_PRESENT=1"; else echo "FT_PRESENT=0"; fi
if echo "$FT_OUT" | grep -q "flags offload"; then echo "FT_HW=1"; else echo "FT_HW=0"; fi
BND=$(cat /sys/kernel/debug/ppe0/bind /sys/kernel/debug/ppe1/bind 2>/dev/null | grep -c "BND" 2>/dev/null)
[ -n "$BND" ] || BND=0
echo "PPE_BND=$BND"
''';

    bool? parseLuciOffloading(dynamic featuresRes) {
      if (featuresRes is List &&
          featuresRes.length > 1 &&
          featuresRes[0] == 0) {
        final body = featuresRes[1];
        if (body is Map && body['offloading'] is bool) {
          return body['offloading'] as bool;
        }
      } else if (featuresRes is Map && featuresRes['offloading'] is bool) {
        return featuresRes['offloading'] as bool;
      }
      return null;
    }

    int? statCode(dynamic res) {
      if (res is List && res.isNotEmpty && res[0] is int) {
        return res[0] as int;
      }
      return null;
    }

    try {
      final results = await Future.wait([
        callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'luci',
          method: 'getFeatures',
          params: {},
        ).catchError((_) => null),
        _runShellProbeWithFallback(ipAddress, sysauth, useHttps, probeScript),
      ]);

      final luciOffloading = parseLuciOffloading(results[0]);
      final stdoutStr = _extractProbeStdout(results[1]);

      if (stdoutStr != null && stdoutStr.isNotEmpty) {
        bool? hasPpe;
        bool? hwMod;
        bool? wedEnabled;
        bool? ftPresent;
        bool? ftHw;
        int? ppeBindCount;

        for (final rawLine in stdoutStr.split('\n')) {
          final idx = rawLine.indexOf('=');
          if (idx <= 0) continue;
          final key = rawLine.substring(0, idx).trim();
          final val = rawLine.substring(idx + 1).trim();
          switch (key) {
            case 'PPE':
              hasPpe = val == '1';
            case 'HW_MOD':
              hwMod = val == '1';
            case 'WED':
              if (val.toUpperCase() == 'Y' || val == '1') {
                wedEnabled = true;
              } else if (val.toUpperCase() == 'N' || val == '0') {
                wedEnabled = false;
              }
            case 'FT_PRESENT':
              ftPresent = val == '1';
            case 'FT_HW':
              ftHw = val == '1';
            case 'PPE_BND':
              ppeBindCount = int.tryParse(val);
          }
        }

        return FlowOffloadingRuntimeProbe(
          luciOffloadingSupported: luciOffloading,
          hasPpeDebugfs: hasPpe,
          hasHwOffloadModule: hwMod,
          wedEnabled: wedEnabled,
          flowtablePresent: ftPresent,
          flowtableHwFlagActive: ftHw,
          residualHwBoundFlows: ppeBindCount,
          probeRestricted: false,
        );
      }

      // Stock LuCI ACL fallback (no /bin/sh exec): read-only stat/read checks
      final fallbackResults = await Future.wait([
        callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'stat',
          params: {'path': '/sys/kernel/debug/ppe0'},
        ).catchError((_) => null),
        callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'read',
          params: {'path': '/sys/module/mt7915e/parameters/wed_enable'},
        ).catchError((_) => null),
        callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'stat',
          params: {'path': '/etc/modules.d/nf-flow'},
        ).catchError((_) => null),
      ]);

      final ppeCode = statCode(fallbackResults[0]);
      final hwModCode = statCode(fallbackResults[2]);

      bool? hasPpe;
      if (ppeCode == 0) {
        hasPpe = true;
      } else if (ppeCode == 4) {
        hasPpe = false;
      }

      bool? hwMod;
      if (hwModCode == 0) {
        hwMod = true;
      } else if (hwModCode == 4) {
        hwMod = false;
      }

      bool? wedEnabled;
      final wedRes = fallbackResults[1];
      if (wedRes is List && wedRes.length > 1 && wedRes[0] == 0) {
        final data = (wedRes[1] is Map) ? wedRes[1]['data']?.toString() : null;
        final trimmed = data?.trim().toUpperCase();
        if (trimmed == 'Y' || trimmed == '1') {
          wedEnabled = true;
        } else if (trimmed == 'N' || trimmed == '0') {
          wedEnabled = false;
        }
      }

      return FlowOffloadingRuntimeProbe(
        luciOffloadingSupported: luciOffloading,
        hasPpeDebugfs: hasPpe,
        hasHwOffloadModule: hwMod,
        wedEnabled: wedEnabled,
        probeRestricted: hasPpe == null,
      );
    } catch (e, stack) {
      Logger.exception('probeFlowOffloadingRuntime failed', e, stack);
      return const FlowOffloadingRuntimeProbe.failed();
    }
  }

  @override
  Future<bool> banWirelessClient(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String macAddress,
    String? iface,
    int banTimeSeconds = 300,
  }) async {
    final routerId = '${useHttps ? "https" : "http"}://$ipAddress';
    // 1. Guard against banning managing device
    final isSelf = await SelfDeviceGuard.isSelfDevice(
      macAddress,
      null,
      routerId,
    );
    if (isSelf) {
      Logger.warning(
        'SelfDeviceGuard aborted: cannot ban managing device ($macAddress)',
      );
      return false;
    }

    // 2. Disconnect/ban wireless (if wireless client or hostapd exists)
    final wifiFuture = disconnectWirelessClient(
      ipAddress,
      sysauth,
      useHttps,
      macAddress: macAddress,
      iface: iface,
      banTimeSeconds: banTimeSeconds,
    );

    // 3. Enforce firewall block on the aggregated rule (for wired & network-level packet drop)
    final fwFuture = _enforceFirewallBan(
      ipAddress: ipAddress,
      sysauth: sysauth,
      useHttps: useHttps,
      macAddress: macAddress,
    );

    final results = await Future.wait([wifiFuture, fwFuture]);
    return results[0] || results[1];
  }

  @override
  Future<bool> unbanWirelessClient(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String macAddress,
  }) async {
    final macUpper = _normalizeValidMac(macAddress);
    if (macUpper == null) return false;
    final macLower = macUpper.toLowerCase();
    final safeMacU = shellSingleQuote(macUpper);
    final safeMacL = shellSingleQuote(macLower);
    bool ubusSuccess = false;

    // 1. Native ubus call to hostapd.* del_client with ban_time: 0 to immediately lift temporary ban
    try {
      final hostapdObjects = await listUbusObjects(
        ipAddress,
        sysauth,
        useHttps,
        pattern: 'hostapd.*',
      );
      for (final obj in hostapdObjects) {
        if (obj.startsWith('hostapd.')) {
          try {
            final res = await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: obj,
              method: 'del_client',
              params: {
                'addr': macUpper,
                'reason': 1,
                'deauth': false,
                'ban_time': 0,
              },
            );
            if (res is List && res.isNotEmpty && res[0] == 0) {
              ubusSuccess = true;
            }
          } catch (_) {}
        }
      }
    } catch (e) {
      Logger.warning('Native hostapd unban del_client error: $e');
    }

    // 2. Non-blocking background script to remove hostapd_cli deny_acl and live firewall drop rules
    final unbanScript =
        '''
MAC_U=$safeMacU
MAC_L=$safeMacL

(
  for s in /var/run/hostapd/* /var/run/hostapd-*/*; do
    if [ -S "\$s" ]; then
      s_dir="\${s%/*}"
      s_if="\${s##*/}"
      /usr/sbin/hostapd_cli -p "\$s_dir" -i "\$s_if" deny_acl REMOVE "\$MAC_U" 2>/dev/null || true
      /usr/sbin/hostapd_cli -p "\$s_dir" -i "\$s_if" deny_acl REMOVE "\$MAC_L" 2>/dev/null || true
    fi
  done

  nft delete rule inet fw4 input mac saddr "\$MAC_U" drop 2>/dev/null || true
  nft delete rule inet fw4 forward mac saddr "\$MAC_U" drop 2>/dev/null || true
  nft delete rule inet fw4 input mac saddr "\$MAC_L" drop 2>/dev/null || true
  nft delete rule inet fw4 forward mac saddr "\$MAC_L" drop 2>/dev/null || true

  iptables -D INPUT -m mac --mac-source "\$MAC_U" -j DROP 2>/dev/null || true
  iptables -D FORWARD -m mac --mac-source "\$MAC_U" -j DROP 2>/dev/null || true
  iptables -D INPUT -m mac --mac-source "\$MAC_L" -j DROP 2>/dev/null || true
  iptables -D FORWARD -m mac --mac-source "\$MAC_L" -j DROP 2>/dev/null || true
  ebtables -D INPUT -s "\$MAC_U" -j DROP 2>/dev/null || true
  ebtables -D FORWARD -s "\$MAC_U" -j DROP 2>/dev/null || true
) >/dev/null 2>&1 &
exit 0
''';

    try {
      await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: fileExecParams('/bin/sh', ['-c', unbanScript]),
      );
    } catch (e) {
      Logger.warning('unbanWirelessClient script error: $e');
    }

    // 3. Remove persistent UCI blocks concurrently
    final results = await Future.wait([
      _removeFirewallBlock(
        ipAddress: ipAddress,
        sysauth: sysauth,
        useHttps: useHttps,
        macAddress: macAddress,
      ),
      _removeWirelessMacFilter(
        ipAddress: ipAddress,
        sysauth: sysauth,
        useHttps: useHttps,
        macAddress: macAddress,
      ),
    ]);

    final fwOk = results[0];
    final wifiOk = results[1];
    return (ubusSuccess || fwOk) && wifiOk;
  }

  @override
  Future<Map<String, List<Map<String, dynamic>>>>
  fetchRestrictedAndBannedClientsLive(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      const script = '''
DENY_MACS=""
for s in /var/run/hostapd/* /var/run/hostapd-*/*; do
  if [ -S "\$s" ]; then
    s_dir="\${s%/*}"
    s_if="\${s##*/}"
    DENY_MACS="\$DENY_MACS \$(/usr/sbin/hostapd_cli -p "\$s_dir" -i "\$s_if" deny_acl SHOW 2>/dev/null | grep -oE "([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}" || true)"
  fi
done

WIFI_UCI=""
for sec in \$(uci show wireless 2>/dev/null | grep -iE "\\.macfilter='?deny'?|\\.macfilter='?2'?" | cut -d. -f2 | cut -d= -f1); do
  WIFI_UCI="\$WIFI_UCI \$(uci get wireless.\${sec}.maclist 2>/dev/null || true)"
done

BAN_FW_UCI=\$(uci show firewall 2>/dev/null | grep -iE "name='*Ban_Client_" | cut -d. -f2 | while read -r sec; do uci -q get firewall."\$sec".src_mac 2>/dev/null; done | tr '\n' ' ')

PAUSE_FW_UCI=\$(uci show firewall 2>/dev/null | grep -iE "name='*(Pause_Internet_|nointernet_wireless_clients|Yala_Block_)" | cut -d. -f2 | while read -r sec; do uci -q get firewall."\$sec".src_mac 2>/dev/null; done | tr '\n' ' ')
NFT_MACS=\$(nft list chain inet fw4 input 2>/dev/null; nft list chain inet fw4 forward 2>/dev/null | grep -iE "drop|reject" | grep -oE "([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}" || true)
IPT_MACS=\$(iptables -L INPUT -v -n 2>/dev/null; iptables -L FORWARD -v -n 2>/dev/null | grep -iE "DROP|REJECT" | grep -oE "([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}" || true)

echo "BANNED:"
echo "\$DENY_MACS \$WIFI_UCI \$BAN_FW_UCI" | tr ' ' '\\n' | grep -vE "^00:00:00:00:00:00\$|^FF:FF:FF:FF:FF:FF\$" | sort -u | grep -v "^\$"

echo "RESTRICTED:"
echo "\$PAUSE_FW_UCI \$NFT_MACS \$IPT_MACS" | tr ' ' '\\n' | grep -vE "^00:00:00:00:00:00\$|^FF:FF:FF:FF:FF:FF\$" | sort -u | grep -v "^\$"
''';

      dynamic res;
      try {
        res = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: {
            'command': '/bin/sh',
            'params': ['-c', script],
          },
        );
      } catch (_) {}

      final result = <String, List<Map<String, dynamic>>>{
        'restricted': [],
        'banned': [],
      };

      if (res is List && res.length > 1 && res[0] == 0) {
        final resMap = res[1] as Map<String, dynamic>?;
        final stdout = resMap?['stdout']?.toString() ?? '';

        String currentSection = '';
        for (final line in stdout.split('\n')) {
          final trimmed = line.trim();
          if (trimmed == 'RESTRICTED:') {
            currentSection = 'restricted';
            continue;
          } else if (trimmed == 'BANNED:') {
            currentSection = 'banned';
            continue;
          }

          if (trimmed.isNotEmpty && trimmed.contains(':')) {
            final macUpper = trimmed.toUpperCase().replaceAll('-', ':');
            if (macUpper == '00:00:00:00:00:00' ||
                macUpper == 'FF:FF:FF:FF:FF:FF') {
              continue;
            }

            final entry = {
              'mac': macUpper,
              'name': macUpper,
              'ip': 'N/A',
              'type': currentSection,
              'source': currentSection == 'restricted'
                  ? 'Internet Access Paused'
                  : 'Client Access Control (Banned)',
            };

            if (currentSection == 'banned' &&
                !result['banned']!.any((e) => e['mac'] == macUpper)) {
              result['banned']!.add(entry);
              result['restricted']!.removeWhere((e) => e['mac'] == macUpper);
            } else if (currentSection == 'restricted' &&
                !result['banned']!.any((e) => e['mac'] == macUpper) &&
                !result['restricted']!.any((e) => e['mac'] == macUpper)) {
              result['restricted']!.add(entry);
            }
          }
        }
      } else {
        // Native ubus fallback for routers where rpcd file.exec is restricted by ACLs
        try {
          final uciWire = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'wireless'},
          );
          if (uciWire is List && uciWire.length > 1 && uciWire[0] == 0) {
            final values =
                (uciWire[1] as Map<String, dynamic>?)?['values']
                    as Map<String, dynamic>? ??
                {};
            for (final sec in values.values) {
              if (sec is Map<String, dynamic>) {
                final mf = sec['macfilter']?.toString().toLowerCase();
                if (mf == 'deny' || mf == '2') {
                  final raw = sec['maclist'];
                  final List<String> macs = raw is List
                      ? raw
                            .map(
                              (e) => e.toString().toUpperCase().replaceAll(
                                '-',
                                ':',
                              ),
                            )
                            .toList()
                      : (raw != null
                            ? [
                                raw.toString().toUpperCase().replaceAll(
                                  '-',
                                  ':',
                                ),
                              ]
                            : []);
                  for (final m in macs) {
                    if (m.isNotEmpty &&
                        !result['banned']!.any((e) => e['mac'] == m)) {
                      result['banned']!.add({
                        'mac': m,
                        'name': m,
                        'ip': 'N/A',
                        'type': 'banned',
                        'source': 'Wi-Fi Access Control (Banned)',
                      });
                    }
                  }
                }
              }
            }
          }

          final uciFw = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'firewall'},
          );
          if (uciFw is List && uciFw.length > 1 && uciFw[0] == 0) {
            final values =
                (uciFw[1] as Map<String, dynamic>?)?['values']
                    as Map<String, dynamic>? ??
                {};
            for (final sec in values.values) {
              if (sec is Map<String, dynamic>) {
                final target = sec['target']?.toString().toUpperCase() ?? '';
                final name = sec['name']?.toString() ?? '';
                final isBanRule = name.startsWith('Ban_Client_');
                final isBlock =
                    target == 'DROP' ||
                    target == 'REJECT' ||
                    target == 'STOP' ||
                    name.startsWith('Pause_Internet_') ||
                    name.startsWith('Yala_Block_') ||
                    name == 'nointernet_wireless_clients';
                final srcMac = sec['src_mac'];
                final List<String> macs = srcMac is List
                    ? srcMac
                          .map(
                            (e) =>
                                e.toString().toUpperCase().replaceAll('-', ':'),
                          )
                          .toList()
                    : (srcMac != null
                          ? [
                              srcMac.toString().toUpperCase().replaceAll(
                                '-',
                                ':',
                              ),
                            ]
                          : []);
                if (isBanRule) {
                  for (final m in macs) {
                    if (m.isNotEmpty &&
                        !result['banned']!.any((e) => e['mac'] == m)) {
                      result['banned']!.add({
                        'mac': m,
                        'name': m,
                        'ip': 'N/A',
                        'type': 'banned',
                        'source': 'Client Access Control (Banned)',
                      });
                      result['restricted']!.removeWhere((e) => e['mac'] == m);
                    }
                  }
                } else if (isBlock) {
                  for (final m in macs) {
                    if (m.isNotEmpty &&
                        !result['banned']!.any((e) => e['mac'] == m) &&
                        !result['restricted']!.any((e) => e['mac'] == m)) {
                      result['restricted']!.add({
                        'mac': m,
                        'name': m,
                        'ip': 'N/A',
                        'type': 'restricted',
                        'source': 'Internet Access Paused',
                      });
                    }
                  }
                }
              }
            }
          }
        } catch (_) {}
      }

      return result;
    } catch (e, stack) {
      Logger.exception('fetchRestrictedAndBannedClientsLive failed', e, stack);
      return {'restricted': [], 'banned': []};
    }
  }

  @visibleForTesting
  static String? sanitizeOpenWrtLeaseTime(String? lt) =>
      _sanitizeOpenWrtLeaseTime(lt);

  static String? _sanitizeOpenWrtLeaseTime(String? lt) {
    if (lt == null) return null;
    final trimmed = lt.trim().toLowerCase();
    if (trimmed.isEmpty) return null;
    if (trimmed == 'infinite') return 'infinite';

    if (trimmed.endsWith('w')) {
      final weeks = int.tryParse(trimmed.substring(0, trimmed.length - 1));
      if (weeks != null && weeks > 0) return '${weeks * 7}d';
    }
    if (trimmed.endsWith('s')) {
      final secs = int.tryParse(trimmed.substring(0, trimmed.length - 1));
      if (secs != null && secs > 0) {
        final mins = (secs / 60).ceil();
        return '${mins < 2 ? 2 : mins}m';
      }
    }
    if (RegExp(r'^\d+[mhd]$').hasMatch(trimmed)) {
      return trimmed;
    }
    final plainNumber = int.tryParse(trimmed);
    if (plainNumber != null && plainNumber > 0) {
      final mins = (plainNumber / 60).ceil();
      return '${mins < 2 ? 2 : mins}m';
    }
    return '12h';
  }

  @override
  Future<bool> addStaticLease(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String macAddress,
    required String targetIp,
    required String hostname,
    String? targetIp6,
    String? duid,
    String? leaseTime,
  }) async {
    try {
      final macUpper = _normalizeValidMac(macAddress);
      final cleanTargetIp = targetIp.trim();
      final validTargetIp4 =
          cleanTargetIp.isNotEmpty &&
              cleanTargetIp != 'N/A' &&
              _isValidIpLiteral(cleanTargetIp)
          ? cleanTargetIp
          : null;
      final cleanTargetIp6 = targetIp6?.trim() ?? '';
      final validTargetIp6 =
          cleanTargetIp6.isNotEmpty &&
              cleanTargetIp6 != 'N/A' &&
              _isValidIpv6Literal(cleanTargetIp6)
          ? cleanTargetIp6
          : null;
      final cleanDuid = duid?.trim().toUpperCase() ?? '';
      final validDuid =
          cleanDuid.isNotEmpty &&
              cleanDuid != 'N/A' &&
              _strictDuidRegex.hasMatch(cleanDuid)
          ? cleanDuid
          : null;
      final sanitizedLt = _sanitizeOpenWrtLeaseTime(leaseTime);

      final values = <String, String>{'name': hostname.trim()};

      if (macUpper != null &&
          !macAddress.trim().toUpperCase().startsWith('DUID:')) {
        values['mac'] = macUpper;
      }
      if (validTargetIp4 != null) {
        values['ip'] = validTargetIp4;
      }
      if (validTargetIp6 != null) {
        values['ip6addr'] = validTargetIp6;
      }
      if (validDuid != null) {
        values['duid'] = validDuid;
      }
      if (values.length <= 1) {
        Logger.warning(
          'addStaticLease aborted: no valid MAC, IP, IPv6, or DUID supplied',
        );
        return false;
      }
      if (sanitizedLt != null && sanitizedLt.isNotEmpty) {
        values['leasetime'] = sanitizedLt;
      }

      // 1. Find all existing host sections matching MAC, IP, IPv6, or DUID
      // to prevent duplicate dhcp-host entries
      final matchingSections = <String>[];
      try {
        final getRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'get',
          params: {'config': 'dhcp'},
        );
        if (getRes is List && getRes.length > 1 && getRes[0] == 0) {
          final uciData = getRes[1];
          final valuesMap = (uciData is Map && uciData['values'] is Map)
              ? uciData['values'] as Map
              : (uciData is Map ? uciData : {});
          valuesMap.forEach((key, val) {
            if (val is Map && val['.type'] == 'host') {
              final macVal = val['mac'];
              final ipVal = val['ip']?.toString().trim();
              final ip6Val = val['ip6addr']?.toString().trim();
              final duidVal = val['duid']?.toString().trim().toUpperCase();
              bool isMatch = false;

              if (validTargetIp4 != null && ipVal == validTargetIp4) {
                isMatch = true;
              } else if (validTargetIp6 != null &&
                  ip6Val != null &&
                  ip6Val.toLowerCase() == validTargetIp6.toLowerCase()) {
                isMatch = true;
              } else if (validDuid != null &&
                  duidVal != null &&
                  duidVal == validDuid) {
                isMatch = true;
              } else if (macUpper != null && macVal is String) {
                for (final part in macVal.split(RegExp(r'\s+'))) {
                  if (_normalizeValidMac(part) == macUpper) {
                    isMatch = true;
                    break;
                  }
                }
              } else if (macUpper != null && macVal is List) {
                for (final item in macVal) {
                  if (_normalizeValidMac(item.toString()) == macUpper) {
                    isMatch = true;
                    break;
                  }
                }
              }

              if (isMatch) {
                matchingSections.add(key.toString());
              }
            }
          });
        }
      } catch (e) {
        Logger.warning(
          'uci dhcp lookup encountered issue during addStaticLease: $e',
        );
      }

      bool addSuccess = false;

      // Delete any duplicate matching sections beyond the first one
      if (matchingSections.length > 1) {
        for (int i = 1; i < matchingSections.length; i++) {
          try {
            await callWithContext(
              ipAddress,
              sysauth,
              useHttps,
              object: 'uci',
              method: 'delete',
              params: {'config': 'dhcp', 'section': matchingSections[i]},
            );
          } catch (_) {}
        }
      }

      if (matchingSections.isNotEmpty) {
        // Update existing primary section in place
        final setRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'set',
          params: {
            'config': 'dhcp',
            'section': matchingSections.first,
            'values': values,
          },
        );
        addSuccess = setRes is List && setRes.isNotEmpty && setRes[0] == 0;
        if (addSuccess) {
          await uciCommit(ipAddress, sysauth, useHttps, config: 'dhcp');
        }
      } else {
        // Create new host section via uci.add
        final addRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'add',
          params: {'config': 'dhcp', 'type': 'host', 'values': values},
        );
        addSuccess = addRes is List && addRes.isNotEmpty && addRes[0] == 0;
        if (addSuccess) {
          await uciCommit(ipAddress, sysauth, useHttps, config: 'dhcp');
        }
      }

      if (!addSuccess) {
        // Fallback: Shell execution via /bin/sh - ensures duplicates are deleted safely
        final safeName = shellSingleQuote(hostname.trim());
        final matchTerms = <String>[
          if (values.containsKey('mac')) _escapePosixEreLiteral(values['mac']!),
          if (validTargetIp4 != null) _escapePosixEreLiteral(validTargetIp4),
          if (validTargetIp6 != null) _escapePosixEreLiteral(validTargetIp6),
          if (validDuid != null) _escapePosixEreLiteral(validDuid),
        ];
        final cmdList = <String>[];
        if (matchTerms.isNotEmpty) {
          final erePattern = shellSingleQuote(
            "(='?|[[:space:]])(${matchTerms.join('|')})('|[[:space:]]|\$)",
          );
          cmdList.add(
            'for sec in \$(uci show dhcp 2>/dev/null | grep -E \'^dhcp\\.[^.]+\\.(mac|ip|ip6addr|duid)=\' | grep -iE -- $erePattern | cut -d. -f2 | sort -u); do [ "\$(uci get dhcp.\$sec 2>/dev/null)" = "host" ] && uci delete dhcp.\$sec 2>/dev/null || true; done',
          );
        }
        cmdList.addAll([
          'SECNAME=\$(uci add dhcp host)',
          'uci set dhcp.\$SECNAME.name=$safeName',
          if (values.containsKey('mac'))
            'uci set dhcp.\$SECNAME.mac=${shellSingleQuote(values['mac']!)}',
          if (validTargetIp4 != null)
            'uci set dhcp.\$SECNAME.ip=${shellSingleQuote(validTargetIp4)}',
          if (validTargetIp6 != null)
            'uci set dhcp.\$SECNAME.ip6addr=${shellSingleQuote(validTargetIp6)}',
          if (validDuid != null)
            'uci set dhcp.\$SECNAME.duid=${shellSingleQuote(validDuid)}',
          if (sanitizedLt != null && sanitizedLt.isNotEmpty)
            'uci set dhcp.\$SECNAME.leasetime=${shellSingleQuote(sanitizedLt)}',
          'uci commit dhcp',
        ]);

        final shellRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: {
            'command': '/bin/sh',
            'params': ['-c', cmdList.join(' && ')],
          },
        );
        addSuccess = _execSucceeded(shellRes);
      }

      // Reload dnsmasq service to apply static lease without terminating daemon
      await manageServiceAction(
        ipAddress,
        sysauth,
        useHttps,
        serviceName: 'dnsmasq',
        action: 'reload',
      );

      return addSuccess;
    } catch (e, stack) {
      Logger.exception('addStaticLease failed for $macAddress', e, stack);
      return false;
    }
  }

  @override
  Future<bool> deleteStaticLease(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String macAddress,
    String? targetIp,
    String? hostname,
    String? duid,
  }) async {
    try {
      String normalizeMac(String mac) {
        final clean = mac.trim().toUpperCase().replaceAll('-', ':');
        final parts = clean.split(':');
        if (parts.length == 6) {
          return parts.map((b) => b.length == 1 ? '0$b' : b).join(':');
        }
        return clean;
      }

      final targetMacs = <String>{};
      if (macAddress.trim().isNotEmpty &&
          macAddress.trim() != 'N/A' &&
          !macAddress.startsWith('DUID:')) {
        final rawParts = macAddress.split(RegExp(r'[,;\s]+'));
        for (final p in rawParts) {
          final norm = normalizeMac(p);
          if (norm.isNotEmpty) targetMacs.add(norm);
        }
      }

      final cleanTargetIp =
          (targetIp != null &&
              targetIp.trim().isNotEmpty &&
              targetIp.trim() != 'N/A')
          ? targetIp.trim()
          : null;
      final cleanHostname =
          (hostname != null &&
              hostname.trim().isNotEmpty &&
              hostname.trim() != 'Unknown' &&
              hostname.trim() != '*' &&
              hostname.trim() != 'Unnamed Host')
          ? hostname.trim().toLowerCase()
          : null;
      final cleanDuid =
          (duid != null && duid.trim().isNotEmpty && duid.trim() != 'N/A')
          ? duid.trim().toUpperCase()
          : null;

      final sectionsToDelete = <String>[];

      // 1. Attempt to find all matching host sections via UCI ubus call
      try {
        final getRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'get',
          params: {'config': 'dhcp'},
        );

        if (getRes is List && getRes.length > 1 && getRes[0] == 0) {
          final uciData = getRes[1];
          final valuesMap = (uciData is Map && uciData['values'] is Map)
              ? uciData['values'] as Map
              : (uciData is Map ? uciData : {});
          valuesMap.forEach((key, val) {
            if (val is Map && val['.type'] == 'host') {
              bool isMatch = false;

              // Match by MAC
              final macVal = val['mac'];
              final sectionMacs = <String>{};
              if (macVal is String) {
                final parts = macVal.split(RegExp(r'[,;\s]+'));
                for (final p in parts) {
                  final n = normalizeMac(p);
                  if (n.isNotEmpty) sectionMacs.add(n);
                }
              } else if (macVal is List) {
                for (final item in macVal) {
                  final n = normalizeMac(item.toString());
                  if (n.isNotEmpty) sectionMacs.add(n);
                }
              }
              if (targetMacs.isNotEmpty &&
                  sectionMacs.any((sm) => targetMacs.contains(sm))) {
                isMatch = true;
              }

              // Match by IP
              if (!isMatch && cleanTargetIp != null) {
                final secIp = val['ip']?.toString().trim();
                if (secIp == cleanTargetIp) {
                  isMatch = true;
                }
              }

              // Match by DUID
              if (!isMatch && cleanDuid != null) {
                final secDuid = val['duid']?.toString().trim().toUpperCase();
                if (secDuid == cleanDuid) {
                  isMatch = true;
                }
              }

              // Match by Hostname/Name
              if (!isMatch && cleanHostname != null) {
                final secName = (val['name'] ?? val['hostname'])
                    ?.toString()
                    .trim()
                    .toLowerCase();
                if (secName == cleanHostname) {
                  isMatch = true;
                }
              }

              if (isMatch) {
                sectionsToDelete.add(key.toString());
              }
            }
          });
        }
      } catch (e) {
        Logger.warning(
          'ubus dhcp config lookup failed during deleteStaticLease: $e',
        );
      }

      bool deleteSuccess = false;

      if (sectionsToDelete.isNotEmpty) {
        for (final sec in sectionsToDelete) {
          final delRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'delete',
            params: {'config': 'dhcp', 'section': sec},
          );
          if (delRes is List && delRes.isNotEmpty && delRes[0] == 0) {
            deleteSuccess = true;
          }
        }
        if (deleteSuccess) {
          await uciCommit(ipAddress, sysauth, useHttps, config: 'dhcp');
        }
      }

      // 2. Reload dnsmasq & odhcpd via native OpenWrt rc.init service manager (always works without /bin/sh ACL dependency)
      if (deleteSuccess) {
        await manageServiceAction(
          ipAddress,
          sysauth,
          useHttps,
          serviceName: 'dnsmasq',
          action: 'reload',
        );

        try {
          await manageServiceAction(
            ipAddress,
            sysauth,
            useHttps,
            serviceName: 'odhcpd',
            action: 'reload',
          );
        } catch (_) {}

        // SIGHUP to dnsmasq via /bin/kill (whitelisted in standard ACLs) to instantly clear lease tables
        try {
          final procRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'luci',
            method: 'getProcessList',
            params: {},
          );
          final pList = _extractProcessList(procRes);
          if (pList != null) {
            for (final proc in pList) {
              if (proc is Map) {
                final cmd = (proc['COMMAND'] ?? '').toString();
                final pid = (proc['PID'] ?? '').toString();
                if (pid.isNotEmpty && cmd.contains('dnsmasq')) {
                  try {
                    await callWithContext(
                      ipAddress,
                      sysauth,
                      useHttps,
                      object: 'file',
                      method: 'exec',
                      params: fileExecParams('/bin/kill', ['-1', pid]),
                    );
                  } catch (_) {}
                }
              }
            }
          }
        } catch (_) {}
      }

      return deleteSuccess;
    } catch (e, stack) {
      Logger.exception('deleteStaticLease failed for $macAddress', e, stack);
      return false;
    }
  }

  @override
  Future<bool> refreshClientConnection(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String macAddress,
  }) async {
    try {
      final macUpper = _normalizeValidMac(macAddress);
      if (macUpper == null) return false;
      final macLower = macUpper.toLowerCase();

      final script =
          '''
MAC_U=${shellSingleQuote(macUpper)}
MAC_L=${shellSingleQuote(macLower)}

# 1. Delete active DHCP lease records from all lease files
for f in /tmp/dhcp.leases /var/dhcp.leases /tmp/dnsmasq.leases; do
  if [ -f "\$f" ]; then
    sed -i "/\${MAC_U}/d; /\${MAC_L}/d" "\$f" 2>/dev/null || true
  fi
done

# 2. Reload dnsmasq so UCI static lease is immediately effective
/etc/init.d/dnsmasq reload 2>/dev/null || true

# 3. Send deauth with 3.5s ban window to force client OS to reset Wi-Fi link state
#    and perform a fresh DHCP DISCOVER upon auto-reconnecting.
DEAUTHED=0
for obj in \$(ubus list 'hostapd.*' 2>/dev/null); do
  if ubus call "\$obj" get_clients 2>/dev/null | grep -qi "\${MAC_L}"; then
    ubus call "\$obj" del_client "{\\"addr\\":\\"\${MAC_L}\\",\\"reason\\":5,\\"deauth\\":true,\\"ban_time\\":3500}" 2>/dev/null && DEAUTHED=1 || true
  fi
done

# 4. Fallback if client wasn't listed in hostapd get_clients
if [ "\$DEAUTHED" = "0" ]; then
  for obj in \$(ubus list 'hostapd.*' 2>/dev/null); do
    ubus call "\$obj" del_client "{\\"addr\\":\\"\${MAC_L}\\",\\"reason\\":5,\\"deauth\\":true,\\"ban_time\\":3500}" 2>/dev/null || true
  done
  for dev in \$(iw dev 2>/dev/null | awk '\$1=="Interface"{print \$2}'); do
    iw dev "\$dev" station del "\${MAC_L}" 2>/dev/null || true
  done
fi

exit 0
''';

      await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: fileExecParams('/bin/sh', ['-c', script]),
      );

      return true;
    } catch (e, stack) {
      Logger.exception(
        'refreshClientConnection failed for $macAddress',
        e,
        stack,
      );
      return false;
    }
  }

  @override
  Future<int> deleteUnusedDhcpLeases(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required List<String> macsToFlush,
  }) async {
    if (macsToFlush.isEmpty) return 0;
    try {
      // 1. Fetch running processes to find PIDs of dnsmasq and odhcpd
      try {
        final procRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'luci',
          method: 'getProcessList',
          params: {},
        );
        final pList = _extractProcessList(procRes);
        if (pList != null) {
          for (final proc in pList) {
            if (proc is Map) {
              final cmd = (proc['COMMAND'] ?? '').toString();
              final pid = (proc['PID'] ?? '').toString();
              if (pid.isNotEmpty &&
                  (cmd.contains('dnsmasq') || cmd.contains('odhcpd'))) {
                try {
                  // Send SIGHUP (-1) via /bin/kill which is allowed by ubus ACLs
                  await callWithContext(
                    ipAddress,
                    sysauth,
                    useHttps,
                    object: 'file',
                    method: 'exec',
                    params: fileExecParams('/bin/kill', ['-1', pid]),
                  );
                } catch (_) {}
              }
            }
          }
        }
      } catch (_) {}

      // 2. Commit uci dhcp configuration to sync OpenWrt DHCP subsystem
      try {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'commit',
          params: {'config': 'dhcp'},
        );
      } catch (_) {}

      // 3. Fallback: attempt /bin/sh shell script if router allows full shell exec
      final validMacsToFlush = macsToFlush
          .map(_normalizeValidMac)
          .whereType<String>()
          .toSet()
          .toList();
      if (validMacsToFlush.isNotEmpty) {
        try {
          final macUpper = validMacsToFlush.join('|');
          final macLower = validMacsToFlush
              .map((m) => m.toLowerCase())
              .join('|');
          final safeMacPattern = shellSingleQuote('$macUpper|$macLower');
          final script =
              '''
for f in /tmp/dhcp.leases /var/dhcp.leases /tmp/dnsmasq.leases /var/run/odhcpd.leases /tmp/odhcpd.leases /tmp/hosts/odhcpd; do
  if [ -f "\$f" ]; then
    grep -vE -- $safeMacPattern "\$f" > "\$f.tmp" 2>/dev/null && mv "\$f.tmp" "\$f" 2>/dev/null || true
  fi
done
exit 0
''';
          await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'file',
            method: 'exec',
            params: fileExecParams('/bin/sh', ['-c', script]),
          );
        } catch (_) {}
      }

      return macsToFlush.length;
    } catch (e, stack) {
      Logger.exception('deleteUnusedDhcpLeases failed', e, stack);
      return 0;
    }
  }

  @override
  Future<Map<String, String?>> fetchPublicIps(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    String? publicV4;
    String? publicV6;

    // 1. Attempt router-side URL fetch via /bin/sh exec (handles CGNAT from router WAN context)
    try {
      const cmd =
          'V4=\$(wget -q -O - http://api.ipify.org 2>/dev/null || wget -q -O - http://checkip.amazonaws.com 2>/dev/null || curl -s -m 3 http://api.ipify.org 2>/dev/null || uclient-fetch -q -O - http://api.ipify.org 2>/dev/null); '
          'V6=\$(wget -q -O - http://api6.ipify.org 2>/dev/null || wget -q -O - http://v6.ipv6-test.com/api/myip.php 2>/dev/null || curl -s -6 -m 3 http://api6.ipify.org 2>/dev/null || uclient-fetch -q -O - http://api6.ipify.org 2>/dev/null); '
          'echo "V4:\$V4"; echo "V6:\$V6"';

      final shellRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/bin/sh',
          'params': ['-c', cmd],
        },
      );

      if (shellRes is List &&
          shellRes.length > 1 &&
          shellRes[0] == 0 &&
          shellRes[1] is Map) {
        final stdout = shellRes[1]['stdout']?.toString() ?? '';
        for (final line in stdout.split('\n')) {
          final trimmed = line.trim();
          if (trimmed.startsWith('V4:')) {
            final candidate = trimmed.substring(3).trim();
            if (candidate.isNotEmpty && _isValidIpv4Candidate(candidate)) {
              publicV4 = candidate;
            }
          } else if (trimmed.startsWith('V6:')) {
            final candidate = trimmed.substring(3).trim();
            if (candidate.isNotEmpty && candidate.contains(':')) {
              publicV6 = candidate;
            }
          }
        }
      }
    } catch (e) {
      Logger.warning('Router-side public IP resolution failed: $e');
    }

    // 2. Client-side HTTP fallback if router execution returned null
    if (publicV4 == null || publicV6 == null) {
      final probeDio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 3),
          receiveTimeout: const Duration(seconds: 3),
          sendTimeout: const Duration(seconds: 3),
          responseType: ResponseType.plain,
          validateStatus: (status) => status == 200,
        ),
      );
      try {
        if (publicV4 == null) {
          try {
            final res = await probeDio.get<String>('http://api.ipify.org');
            final body = (res.data ?? '').trim();
            if (_isValidIpv4Candidate(body)) {
              publicV4 = body;
            }
          } catch (e) {
            Logger.debug('Client-side IPv4 lookup failed: $e');
          }
        }

        if (publicV6 == null) {
          try {
            final res = await probeDio.get<String>('http://api6.ipify.org');
            final body = (res.data ?? '').trim();
            if (body.contains(':')) {
              publicV6 = body;
            }
          } catch (e) {
            Logger.debug('Client-side IPv6 lookup failed: $e');
          }
        }
      } finally {
        probeDio.close(force: true);
      }
    }

    return {'ipv4': publicV4, 'ipv6': publicV6};
  }

  static final RegExp _ipv4CandidateRegex = RegExp(
    r'^((25[0-5]|(2[0-4]|1\d|[1-9]|)\d)\.){3}(25[0-5]|(2[0-4]|1\d|[1-9]|)\d)$',
  );

  @visibleForTesting
  static bool isValidIpv4Candidate(String ip) => _isValidIpv4Candidate(ip);

  static bool _isValidIpv4Candidate(String ip) =>
      _ipv4CandidateRegex.hasMatch(ip);

  @override
  Future<bool> forceRefreshDhcpLeases(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      // 1. Resolve lease file location from UCI dhcp config
      String leasePath = '/tmp/dhcp.leases';
      try {
        final uciRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'get',
          params: {'config': 'dhcp'},
        );
        if (execSucceeded(uciRes) &&
            uciRes is List &&
            uciRes.length > 1 &&
            uciRes[1] is Map) {
          final values = uciRes[1]['values'] ?? uciRes[1];
          if (values is Map) {
            values.forEach((k, v) {
              if (v is Map &&
                  (v['.type'] == 'dnsmasq' ||
                      k.toString().contains('dnsmasq'))) {
                if (v['leasefile'] != null &&
                    v['leasefile'].toString().isNotEmpty) {
                  final candidatePath = v['leasefile'].toString().trim();
                  if (_strictSafePathRegex.hasMatch(candidatePath)) {
                    leasePath = candidatePath;
                  }
                }
              }
            });
          }
        }
      } catch (_) {}

      bool executedAny = false;

      // 2. Stop dnsmasq and odhcpd via rc.init
      try {
        final stopDns = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'rc',
          method: 'init',
          params: {'name': 'dnsmasq', 'action': 'stop'},
        );
        if (execSucceeded(stopDns)) executedAny = true;
      } catch (_) {}

      try {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'rc',
          method: 'init',
          params: {'name': 'odhcpd', 'action': 'stop'},
        );
      } catch (_) {}

      // 3. Send SIGHUP (-1) and SIGTERM (-15) via /bin/kill (allowed by rpcd ACLs) to dnsmasq and odhcpd
      try {
        final procRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'luci',
          method: 'getProcessList',
          params: {},
        );
        final pList = _extractProcessList(procRes);
        if (pList != null) {
          for (final proc in pList) {
            if (proc is Map) {
              final cmd = (proc['COMMAND'] ?? '').toString();
              final pid = (proc['PID'] ?? '').toString();
              if (pid.isNotEmpty &&
                  (cmd.contains('dnsmasq') || cmd.contains('odhcpd'))) {
                try {
                  await callWithContext(
                    ipAddress,
                    sysauth,
                    useHttps,
                    object: 'file',
                    method: 'exec',
                    params: fileExecParams('/bin/kill', ['-1', pid]),
                  );
                  executedAny = true;
                } catch (_) {}
              }
            }
          }
        }
      } catch (_) {}

      // 4. Shell purge fallback script if shell exec is permitted
      final safeLeasePathArg = shellSingleQuote(leasePath);
      final purgeScript =
          '''
rm -f $safeLeasePathArg /tmp/dhcp.leases /var/dhcp.leases /tmp/dnsmasq.leases /var/lib/misc/dnsmasq.leases /var/run/odhcpd.leases 2>/dev/null || : > $safeLeasePathArg 2>/dev/null || true
''';
      try {
        final shRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: fileExecParams('/bin/sh', ['-c', purgeScript]),
        );
        if (execSucceeded(shRes)) executedAny = true;
      } catch (_) {}

      // 5. Commit UCI dhcp configuration
      try {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'commit',
          params: {'config': 'dhcp'},
        );
        executedAny = true;
      } catch (_) {}

      // 6. Restart/Start dnsmasq and odhcpd via rc.init & luci-rpc
      try {
        final startDns = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'rc',
          method: 'init',
          params: {'name': 'dnsmasq', 'action': 'restart'},
        );
        if (execSucceeded(startDns)) executedAny = true;
      } catch (_) {}

      try {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'rc',
          method: 'init',
          params: {'name': 'odhcpd', 'action': 'restart'},
        );
      } catch (_) {}

      try {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'luci-rpc',
          method: 'setInitAction',
          params: {'name': 'dnsmasq', 'action': 'restart'},
        );
      } catch (_) {}

      return executedAny;
    } catch (e, stack) {
      Logger.exception('forceRefreshDhcpLeases failed', e, stack);
      return false;
    }
  }

  @override
  Future<bool> saveCronJobs(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required List<String> cronLines,
  }) async {
    try {
      final sanitizedLines = cronLines
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      final content = sanitizedLines.isEmpty
          ? ''
          : '${sanitizedLines.join('\n')}\n';

      // 1. Write the crontab file to /etc/crontabs/root
      final writeRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'write',
        params: {'path': '/etc/crontabs/root', 'data': content},
      );

      final success = execSucceeded(writeRes);

      if (success) {
        // 2. Restart the cron daemon service so changes take effect immediately
        try {
          await manageServiceAction(
            ipAddress,
            sysauth,
            useHttps,
            serviceName: 'cron',
            action: 'restart',
          );
        } catch (_) {}
      }

      return success;
    } catch (e, stack) {
      Logger.exception('saveCronJobs failed', e, stack);
      return false;
    }
  }

  @override
  Future<bool> saveDdnsInstance(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required DdnsInstance instance,
  }) async {
    try {
      final setRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'set',
        params: {
          'config': 'ddns',
          'section': instance.name,
          'type': 'service',
          'values': instance.toUciParams(),
        },
      );

      if (!execSucceeded(setRes)) return false;

      await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'commit',
        params: {'config': 'ddns'},
      );

      try {
        await manageServiceAction(
          ipAddress,
          sysauth,
          useHttps,
          serviceName: 'ddns',
          action: 'reload',
        );
      } catch (_) {}

      return true;
    } catch (e, stack) {
      Logger.exception('saveDdnsInstance failed', e, stack);
      return false;
    }
  }

  @override
  Future<bool> deleteDdnsInstance(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String instanceName,
  }) async {
    try {
      final delRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'delete',
        params: {'config': 'ddns', 'section': instanceName},
      );

      if (!execSucceeded(delRes)) return false;

      await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'commit',
        params: {'config': 'ddns'},
      );

      try {
        await manageServiceAction(
          ipAddress,
          sysauth,
          useHttps,
          serviceName: 'ddns',
          action: 'reload',
        );
      } catch (_) {}

      return true;
    } catch (e, stack) {
      Logger.exception('deleteDdnsInstance failed', e, stack);
      return false;
    }
  }

  @override
  Future<DdnsValidationResult> testDdnsConfiguration(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required DdnsInstance instance,
  }) async {
    try {
      if (instance.lookupHost.isEmpty && instance.domain.isEmpty) {
        return DdnsValidationResult.failure(
          'Lookup Hostname / Domain cannot be empty.',
        );
      }

      final hostToTest = instance.lookupHost.isNotEmpty
          ? instance.lookupHost
          : instance.domain;

      final rpcRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': 'nslookup',
          'params': [hostToTest],
        },
      );

      final execMap = (rpcRes is List && rpcRes.length > 1 && rpcRes[1] is Map)
          ? rpcRes[1] as Map
          : (rpcRes is Map ? rpcRes : null);
      final stdout = execMap?['stdout']?.toString() ?? '';
      final stderr = execMap?['stderr']?.toString() ?? '';
      final combined = '$stdout\n$stderr'.trim();

      if (combined.contains('Address:') || combined.contains('Name:')) {
        return DdnsValidationResult.success(
          testOutput: 'DNS Lookup Successful:\n$combined',
        );
      } else if (combined.contains("can't find") ||
          combined.contains('NXDOMAIN') ||
          combined.contains('ServFail') ||
          combined.contains('connection timed out') ||
          combined.contains('no servers could be reached')) {
        return DdnsValidationResult.failure(
          'Hostname DNS lookup failed ($hostToTest). Ensure domain exists or is registered.',
          testOutput: combined,
        );
      }

      if (combined.isEmpty) {
        return DdnsValidationResult.failure(
          'No DNS test output received from router for $hostToTest.',
        );
      }

      return DdnsValidationResult.success(
        testOutput: 'Configuration passed basic validation checks.\n$combined',
      );
    } catch (e) {
      return DdnsValidationResult.failure(
        'Validation test execution error: $e',
      );
    }
  }

  @override
  Future<bool> toggleGlobalDdns(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required bool enable,
  }) async {
    try {
      await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'set',
        params: {
          'config': 'ddns',
          'section': 'global',
          'type': 'global',
          'values': {'is_enabled': enable ? '1' : '0'},
        },
      );

      await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'commit',
        params: {'config': 'ddns'},
      );

      await manageServiceAction(
        ipAddress,
        sysauth,
        useHttps,
        serviceName: 'ddns',
        action: enable ? 'start' : 'stop',
      );

      // Validate committed state from router
      try {
        final verifyRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'get',
          params: {'config': 'ddns', 'section': 'global'},
        );
        if (verifyRes is Map) {
          final values = verifyRes['values'] ?? verifyRes;
          if (values is Map) {
            final verifiedVal = values['is_enabled']?.toString();
            final expectedVal = enable ? '1' : '0';
            if (verifiedVal != null && verifiedVal != expectedVal) {
              Logger.warning(
                'toggleGlobalDdns: validation mismatch. Expected $expectedVal, got $verifiedVal',
              );
              return false;
            }
          }
        }
      } catch (e) {
        Logger.debug('toggleGlobalDdns: validation query warning: $e');
      }

      return true;
    } catch (e, stack) {
      Logger.exception('toggleGlobalDdns failed', e, stack);
      return false;
    }
  }

  @override
  Future<bool> saveSqmQueue(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required SqmQueue queue,
  }) async {
    try {
      var setRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'set',
        params: {
          'config': 'sqm',
          'section': queue.name,
          'type': 'queue',
          'values': queue.toUciParams(),
        },
      );

      if (!_isUciSuccessful(setRes)) {
        // Section might not exist yet — try adding it first via uci.add
        final addRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'add',
          params: {
            'config': 'sqm',
            'type': 'queue',
            'name': queue.name,
            'values': queue.toUciParams(),
          },
        );

        if (_isUciSuccessful(addRes)) {
          setRes = addRes;
        } else {
          // If named add failed, try anonymous add and update section
          final anonAddRes = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'uci',
            method: 'add',
            params: {'config': 'sqm', 'type': 'queue'},
          );

          if (anonAddRes is List &&
              anonAddRes.isNotEmpty &&
              anonAddRes[0] == 0 &&
              anonAddRes.length > 1) {
            final data = anonAddRes[1];
            final createdSection =
                (data is Map
                    ? data['section']?.toString()
                    : data?.toString()) ??
                '';
            if (createdSection.isNotEmpty) {
              setRes = await callWithContext(
                ipAddress,
                sysauth,
                useHttps,
                object: 'uci',
                method: 'set',
                params: {
                  'config': 'sqm',
                  'section': createdSection,
                  'type': 'queue',
                  'values': queue.toUciParams(),
                },
              );
            }
          }
        }
      }

      if (!_isUciSuccessful(setRes)) return false;

      final commitRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'commit',
        params: {'config': 'sqm'},
      );

      if (!_isUciSuccessful(commitRes)) return false;

      bool enableOk = true;
      if (queue.enabled) {
        enableOk = await manageServiceAction(
          ipAddress,
          sysauth,
          useHttps,
          serviceName: 'sqm',
          action: 'enable',
        );
        if (!enableOk) {
          Logger.warning(
            'sqm enable returned false while saving ${queue.name}',
          );
        }
      }

      final restartOk = await manageServiceAction(
        ipAddress,
        sysauth,
        useHttps,
        serviceName: 'sqm',
        action: 'restart',
      );

      if (!restartOk) {
        Logger.warning('sqm restart failed after committing ${queue.name}');
        return false;
      }

      return true;
    } catch (e, stack) {
      Logger.exception('saveSqmQueue failed', e, stack);
      return false;
    }
  }

  @override
  Future<bool> deleteSqmQueue(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionName,
  }) async {
    try {
      final delRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'delete',
        params: {'config': 'sqm', 'section': sectionName},
      );

      if (!_isUciSuccessful(delRes)) return false;

      final commitRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'commit',
        params: {'config': 'sqm'},
      );

      if (!_isUciSuccessful(commitRes)) return false;

      final restartOk = await manageServiceAction(
        ipAddress,
        sysauth,
        useHttps,
        serviceName: 'sqm',
        action: 'restart',
      );

      if (!restartOk) {
        Logger.warning('sqm restart failed after deleting $sectionName');
      }

      return restartOk;
    } catch (e, stack) {
      Logger.exception('deleteSqmQueue failed', e, stack);
      return false;
    }
  }

  @override
  Future<bool> toggleSqmService(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required bool enable,
  }) async {
    try {
      final bootOk = await manageServiceAction(
        ipAddress,
        sysauth,
        useHttps,
        serviceName: 'sqm',
        action: enable ? 'enable' : 'disable',
      );

      final runtimeOk = await manageServiceAction(
        ipAddress,
        sysauth,
        useHttps,
        serviceName: 'sqm',
        action: enable ? 'start' : 'stop',
      );

      if (!bootOk || !runtimeOk) {
        Logger.warning(
          'toggleSqmService(enable=$enable) partial/failed: bootOk=$bootOk, runtimeOk=$runtimeOk',
        );
      }

      return enable ? (bootOk && runtimeOk) : bootOk;
    } catch (e, stack) {
      Logger.exception('toggleSqmService failed', e, stack);
      return false;
    }
  }

  Future<Map<String, dynamic>?> _runDiagnosticFileExec(
    String ipAddress,
    String sysauth,
    bool useHttps,
    String command,
    List<String> args,
  ) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: RealApiService.fileExecParams(command, args),
      );
      if (res is List && res.length > 1 && res[0] == 0) {
        return res[1] as Map<String, dynamic>?;
      }
    } catch (_) {}

    try {
      final fallbackRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: RealApiService.fileExecArgs(command, args),
      );
      if (fallbackRes is List &&
          fallbackRes.length > 1 &&
          fallbackRes[0] == 0) {
        return fallbackRes[1] as Map<String, dynamic>?;
      }
    } catch (_) {}

    return null;
  }

  /// Sanitizes host/domain/IP inputs to prevent URL-scheme or path parsing false negatives.
  static String sanitizeHost(String input) {
    var clean = input.trim();
    if (clean.contains('://')) {
      clean = clean.split('://')[1];
    }
    // Strip trailing slash, path, or URL query parameters
    clean = clean.split('/')[0].split('?')[0];
    // Strip port if IPv4 or standard hostname (e.g. google.com:443 or 192.168.1.1:80)
    if (!clean.startsWith('[') &&
        clean.contains(':') &&
        clean.split(':').length == 2) {
      clean = clean.split(':')[0];
    }
    // Remove IPv6 enclosing brackets if any: [2001:db8::1] -> 2001:db8::1
    if (clean.startsWith('[') && clean.endsWith(']')) {
      clean = clean.substring(1, clean.length - 1);
    }
    return clean;
  }

  @override
  Future<PingResult> executePing(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String target,
    int count = 3,
    int timeoutSec = 2,
    bool isIpv6 = false,
  }) async {
    final cleanTarget = sanitizeHost(target);
    final effectiveIpv6 =
        isIpv6 || (cleanTarget.contains(':') && !cleanTarget.contains('.'));
    final bin = effectiveIpv6 ? '/bin/ping6' : '/bin/ping';
    final fallbackBin = effectiveIpv6 ? '/usr/bin/ping6' : '/usr/bin/ping';
    final args = ['-c', '$count', '-W', '$timeoutSec', cleanTarget];

    Map<String, dynamic>? execResult = await _runDiagnosticFileExec(
      ipAddress,
      sysauth,
      useHttps,
      bin,
      args,
    );

    execResult ??= await _runDiagnosticFileExec(
      ipAddress,
      sysauth,
      useHttps,
      fallbackBin,
      args,
    );

    // Some stripped BusyBox ping versions do not support -W; retry without -W if failed
    if (execResult != null &&
        execResult['code'] != 0 &&
        ((execResult['stderr'] as String? ?? '').contains('invalid') ||
            (execResult['stdout'] as String? ?? '').contains('invalid'))) {
      execResult = await _runDiagnosticFileExec(
        ipAddress,
        sysauth,
        useHttps,
        bin,
        ['-c', '$count', cleanTarget],
      );
    }

    if (execResult == null) {
      return PingResult.failure(
        target: cleanTarget,
        errorMessage: 'Failed to invoke ping via router RPC',
      );
    }

    final code = execResult['code'] as int? ?? 1;
    final stdout = execResult['stdout'] as String? ?? '';
    final stderr = execResult['stderr'] as String?;

    return PingResult.parse(
      cleanTarget,
      stdout,
      stderr: stderr,
      exitCode: code,
    );
  }

  @override
  Future<TracerouteResult> executeTraceroute(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String target,
    int maxHops = 15,
    int timeoutSec = 1,
    bool isIpv6 = false,
  }) async {
    final cleanTarget = sanitizeHost(target);
    final effectiveIpv6 =
        isIpv6 || (cleanTarget.contains(':') && !cleanTarget.contains('.'));
    final bin = effectiveIpv6 ? '/bin/traceroute6' : '/bin/traceroute';
    final fallbackBin = effectiveIpv6
        ? '/usr/bin/traceroute6'
        : '/usr/bin/traceroute';
    final args = [
      '-q',
      '1',
      '-w',
      '$timeoutSec',
      '-m',
      '$maxHops',
      cleanTarget,
    ];

    Map<String, dynamic>? execResult = await _runDiagnosticFileExec(
      ipAddress,
      sysauth,
      useHttps,
      bin,
      args,
    );

    execResult ??= await _runDiagnosticFileExec(
      ipAddress,
      sysauth,
      useHttps,
      fallbackBin,
      args,
    );

    if (execResult == null) {
      return TracerouteResult.failure(
        target: cleanTarget,
        errorMessage: 'Failed to invoke traceroute via router RPC',
      );
    }

    final code = execResult['code'] as int? ?? 0;
    final stdout = execResult['stdout'] as String? ?? '';
    final stderr = execResult['stderr'] as String?;

    return TracerouteResult.parse(
      cleanTarget,
      stdout,
      stderr: stderr,
      exitCode: code,
      maxHops: maxHops,
    );
  }

  @override
  Future<DnsLookupResult> executeDnsLookup(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String host,
    String? server,
  }) async {
    final cleanHost = sanitizeHost(host);
    const bin = '/usr/bin/nslookup';
    final args = <String>[cleanHost];
    if (server != null && server.trim().isNotEmpty) {
      args.add(sanitizeHost(server.trim()));
    }

    Map<String, dynamic>? execResult = await _runDiagnosticFileExec(
      ipAddress,
      sysauth,
      useHttps,
      bin,
      args,
    );

    execResult ??= await _runDiagnosticFileExec(
      ipAddress,
      sysauth,
      useHttps,
      '/bin/nslookup',
      args,
    );

    if (execResult == null) {
      return DnsLookupResult.failure(
        query: cleanHost,
        errorMessage: 'Failed to invoke nslookup via router RPC',
      );
    }

    final code = execResult['code'] as int? ?? 0;
    final stdout = execResult['stdout'] as String? ?? '';
    final stderr = execResult['stderr'] as String?;

    return DnsLookupResult.parse(
      cleanHost,
      stdout,
      stderr: stderr,
      exitCode: code,
    );
  }

  @override
  Future<InternetReachability> testInternetReachability(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    String? wanInterface;
    String? wanIp;
    String? gatewayIp;

    // 1. Detect active WAN interface and default gateway
    try {
      final ifaceRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'network.interface',
        method: 'dump',
      );
      if (ifaceRes is List && ifaceRes.length > 1 && ifaceRes[0] == 0) {
        final list =
            (ifaceRes[1] as Map<String, dynamic>?)?['interface'] as List?;
        if (list != null) {
          for (final item in list) {
            if (item is Map<String, dynamic>) {
              final name = item['interface'] as String? ?? '';
              final isWan =
                  name == 'wan' ||
                  name == 'wan6' ||
                  name.startsWith('wan') ||
                  name.startsWith('wwan') ||
                  item['defaultroute'] == true;
              if (isWan && item['up'] == true) {
                wanInterface = name;
                final v4 = item['ipv4-address'] as List?;
                if (v4 != null && v4.isNotEmpty) {
                  wanIp =
                      (v4[0] as Map<String, dynamic>?)?['address'] as String?;
                }
                final routes = item['route'] as List?;
                if (routes != null) {
                  for (final r in routes) {
                    if (r is Map<String, dynamic> &&
                        (r['target'] == '0.0.0.0' ||
                            r['target'] == 'default')) {
                      gatewayIp = r['nexthop'] as String?;
                      break;
                    }
                  }
                }
                if (gatewayIp != null) break;
              }
            }
          }
        }
      }
    } catch (_) {}

    // Fallback: inspect kernel routing table if gateway not yet discovered
    if (gatewayIp == null) {
      try {
        final routes = await fetchRoutingTable(ipAddress, sysauth, useHttps);
        for (final r in routes) {
          if (r.isDefault) {
            if (r.gateway != null && r.gateway!.isNotEmpty) {
              gatewayIp = r.gateway;
              wanInterface ??= (r.interface == 'br-lan' || r.interface == 'lan')
                  ? '${r.interface} (AP mode)'
                  : r.interface;
            } else if (r.interface != null) {
              // Point-to-point interface without next-hop (e.g. pppoe-wan, wg0, tun0)
              wanInterface ??= r.interface;
              gatewayIp = 'Point-to-Point (${r.interface})';
            }
            break;
          }
        }
      } catch (_) {}
    }

    // 2. Gateway probe (only ping if gateway is an actual IP address)
    bool gwOk = false;
    double? gwLatency;
    final isPingableGateway =
        gatewayIp != null &&
        !gatewayIp.startsWith('Point-to-Point') &&
        gatewayIp.isNotEmpty;

    if (isPingableGateway) {
      final gwPing = await executePing(
        ipAddress,
        sysauth,
        useHttps,
        target: gatewayIp,
        count: 2,
        timeoutSec: 2,
      );
      gwOk = gwPing.isSuccess;
      gwLatency = gwPing.avgRttMs ?? gwPing.minRttMs;
    }

    // 3. Multi-Anycast Public ICMP Ping Probes (Cloudflare -> Google -> Quad9 -> IPv6)
    bool publicDnsOk = false;
    double? publicDnsLatency;
    const anycastTargets = ['1.1.1.1', '8.8.8.8', '9.9.9.9'];

    for (final target in anycastTargets) {
      final pubPing = await executePing(
        ipAddress,
        sysauth,
        useHttps,
        target: target,
        count: 2,
        timeoutSec: 2,
      );
      if (pubPing.isSuccess) {
        publicDnsOk = true;
        publicDnsLatency = pubPing.avgRttMs ?? pubPing.minRttMs;
        break;
      }
    }

    // IPv6 fallback probe if IPv4 ICMP failed
    if (!publicDnsOk) {
      final v6Ping = await executePing(
        ipAddress,
        sysauth,
        useHttps,
        target: '2606:4700:4700::1111',
        count: 2,
        timeoutSec: 2,
        isIpv6: true,
      );
      if (v6Ping.isSuccess) {
        publicDnsOk = true;
        publicDnsLatency = v6Ping.avgRttMs ?? v6Ping.minRttMs;
      }
    }

    // 4. Multi-Domain DNS Resolution Probes (openwrt.org -> google.com -> cloudflare.com)
    bool dnsOk = false;
    const dnsTestDomains = ['openwrt.org', 'google.com', 'cloudflare.com'];

    for (final domain in dnsTestDomains) {
      final dnsResult = await executeDnsLookup(
        ipAddress,
        sysauth,
        useHttps,
        host: domain,
      );
      if (dnsResult.isSuccess &&
          (dnsResult.ipv4Addresses.isNotEmpty ||
              dnsResult.ipv6Addresses.isNotEmpty)) {
        dnsOk = true;
        break;
      }
    }

    // 5. Strict Zero-False-Positive / Zero-False-Negative Classification
    ReachabilityStatus status;
    String statusMsg;

    if (publicDnsOk && dnsOk) {
      status = ReachabilityStatus.online;
      if (gwOk) {
        statusMsg = 'Connected to Internet (All probes passed)';
      } else if (gatewayIp != null && gatewayIp.startsWith('Point-to-Point')) {
        statusMsg = 'Connected to Internet via $gatewayIp';
      } else {
        // Gateway drops ICMP but WAN and DNS are working
        statusMsg = 'Connected to Internet (Gateway ICMP unprompted, WAN OK)';
      }
    } else if (dnsOk && !publicDnsOk) {
      // ISP or firewall blocks ICMP echo, but DNS resolution succeeds
      status = ReachabilityStatus.online;
      statusMsg =
          'Connected to Internet (DNS operational, ICMP ping blocked by network)';
    } else if (publicDnsOk && !dnsOk) {
      // Direct IP connectivity works, but DNS resolution is broken
      status = ReachabilityStatus.partial;
      statusMsg =
          'ICMP ping reachable, but DNS resolution failed (Check router DNS settings)';
    } else if (gwOk) {
      // Gateway is reachable on LAN/WAN, but cannot reach public internet
      status = ReachabilityStatus.partial;
      statusMsg =
          'Local Gateway reachable ($gatewayIp), but external Internet is unreachable';
    } else {
      status = ReachabilityStatus.offline;
      statusMsg = gatewayIp == null
          ? 'No active WAN gateway or default route found'
          : 'Gateway and Internet are unreachable';
    }

    return InternetReachability(
      status: status,
      isReachable: status == ReachabilityStatus.online,
      wanInterface: wanInterface,
      wanIp: wanIp,
      gatewayIp: gatewayIp,
      gatewayReachable: gwOk,
      gatewayLatencyMs: gwLatency,
      publicDnsReachable: publicDnsOk,
      publicDnsLatencyMs: publicDnsLatency,
      dnsResolving: dnsOk,
      statusMessage: statusMsg,
      testedAt: DateTime.now(),
    );
  }

  @override
  Future<List<RouteEntry>> fetchRoutingTable(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    final execResult = await _runDiagnosticFileExec(
      ipAddress,
      sysauth,
      useHttps,
      '/sbin/ip',
      ['-4', 'route', 'show', 'table', 'all'],
    );
    final stdout = execResult?['stdout'] as String? ?? '';
    return RouteEntry.parseList(stdout);
  }

  @override
  Future<List<NeighborEntry>> fetchNeighborTable(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    final execResult = await _runDiagnosticFileExec(
      ipAddress,
      sysauth,
      useHttps,
      '/sbin/ip',
      ['-4', 'neigh', 'show'],
    );
    final stdout = execResult?['stdout'] as String? ?? '';
    return NeighborEntry.parseList(stdout);
  }

  @override
  Future<ConntrackInfo?> fetchConntrackInfo(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      int count = 0;
      int max = 16384;

      final countRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'read',
        params: {'path': '/proc/sys/net/netfilter/nf_conntrack_count'},
      );
      if (countRes is List && countRes.length > 1 && countRes[0] == 0) {
        final raw =
            (countRes[1] as Map<String, dynamic>?)?['data'] as String? ?? '';
        count = int.tryParse(raw.trim()) ?? 0;
      }

      final maxRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'read',
        params: {'path': '/proc/sys/net/netfilter/nf_conntrack_max'},
      );
      if (maxRes is List && maxRes.length > 1 && maxRes[0] == 0) {
        final raw =
            (maxRes[1] as Map<String, dynamic>?)?['data'] as String? ?? '';
        max = int.tryParse(raw.trim()) ?? 16384;
      }

      return ConntrackInfo(count: count, max: max);
    } catch (_) {
      return null;
    }
  }

  static ({int? statusCode, String? data}) _extractConntrackFileRead(
    dynamic res,
  ) {
    if (res is List && res.isNotEmpty) {
      final code = res[0] is int ? res[0] as int : null;
      if (code != null && code != 0) {
        return (statusCode: code, data: null);
      }
      if (res.length > 1) {
        final payload = res[1];
        if (payload is Map && payload['data'] is String) {
          return (statusCode: code ?? 0, data: payload['data'] as String);
        }
        if (payload is String) {
          return (statusCode: code ?? 0, data: payload);
        }
      }
      return (statusCode: code, data: null);
    }
    if (res is Map && res['data'] is String) {
      return (statusCode: 0, data: res['data'] as String);
    }
    return (statusCode: null, data: null);
  }

  /// Convenience wrapper around [ConntrackFlow.parseList] and
  /// [ConntrackFlow.aggregateByIp] for testing or static callers.
  @visibleForTesting
  static Map<String, ConntrackClientBytes> parseConntrackTable(
    String raw, {
    Set<String>? knownClientIps,
    String? excludePeerIp,
  }) {
    final flows = ConntrackFlow.parseList(raw);
    return ConntrackFlow.aggregateByIp(
      flows,
      knownClientIps: knownClientIps,
      excludePeerIp: excludePeerIp,
    );
  }

  String _conntrackCacheKey(String ipAddress, bool useHttps) =>
      '$ipAddress-$useHttps';

  /// `/proc/net/*_conntrack` uses Linux `seq_file`, which caps a single read()
  /// to one 4 KB kernel page while `rpcd` still reports status 0.
  static bool _isLikelyTruncatedProcRead(String data) =>
      data.length >= _conntrackTruncationThresholdBytes;

  void _cacheConntrackStrategy(
    String key,
    String path,
    _ConntrackTransport mode,
  ) {
    if (_conntrackStrategyCache.length >= _conntrackCacheMaxEntries &&
        !_conntrackStrategyCache.containsKey(key)) {
      _conntrackStrategyCache.remove(_conntrackStrategyCache.keys.first);
    }
    _conntrackStrategyCache[key] = (path: path, mode: mode);
  }

  static ({int? ubusStatus, int? exitCode, String? stdout})
  _extractFileExecOutput(dynamic res) {
    if (res is List && res.isNotEmpty) {
      final ubusStatus = res[0] is int ? res[0] as int : null;
      if (res.length > 1 && res[1] is Map) {
        final payload = res[1] as Map;
        return (
          ubusStatus: ubusStatus,
          exitCode: payload['code'] is int
              ? payload['code'] as int
              : (payload['rc'] is int ? payload['rc'] as int : null),
          stdout: payload['stdout'] as String?,
        );
      }
      return (ubusStatus: ubusStatus, exitCode: null, stdout: null);
    }
    if (res is Map) {
      return (
        ubusStatus: 0,
        exitCode: res['code'] is int
            ? res['code'] as int
            : (res['rc'] is int ? res['rc'] as int : null),
        stdout: res['stdout'] as String?,
      );
    }
    return (ubusStatus: null, exitCode: null, stdout: null);
  }

  Future<({int? statusCode, String? data})> _readConntrackViaFileRead(
    String ipAddress,
    String sysauth,
    bool useHttps,
    String path,
  ) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'read',
        params: {'path': path},
      );
      return _extractConntrackFileRead(res);
    } catch (_) {
      return (statusCode: null, data: null);
    }
  }

  Future<String?> _readConntrackViaCgi(
    String ipAddress,
    String sysauth,
    bool useHttps,
    String path,
  ) => _postDirectCgi(
    ipAddress,
    sysauth,
    useHttps,
    command: '/bin/cat',
    params: [path],
    receiveTimeout: _conntrackCgiTimeout,
  );

  Future<
    ({
      bool hitSizeLimit,
      bool permissionDenied,
      _ConntrackTransport? usedMode,
      String? data,
    })
  >
  _readConntrackViaFileExec(
    String ipAddress,
    String sysauth,
    bool useHttps,
    String path, {
    _ConntrackTransport? preferredMode,
  }) async {
    final modes = preferredMode != null
        ? [preferredMode]
        : const [
            _ConntrackTransport.fileExecParams,
            _ConntrackTransport.fileExecArgs,
          ];

    for (final mode in modes) {
      try {
        final params = mode == _ConntrackTransport.fileExecArgs
            ? fileExecArgs('/bin/cat', [path])
            : fileExecParams('/bin/cat', [path]);
        final res = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: params,
        );
        final parsed = _extractFileExecOutput(res);
        if (parsed.ubusStatus == 8) {
          return (
            hitSizeLimit: true,
            permissionDenied: false,
            usedMode: null,
            data: null,
          );
        }
        if (parsed.ubusStatus == 6) {
          return (
            hitSizeLimit: false,
            permissionDenied: true,
            usedMode: null,
            data: null,
          );
        }
        if (parsed.ubusStatus == 0 &&
            parsed.exitCode == 0 &&
            parsed.stdout != null) {
          // On cold probe, retry with `'args'` if `'params'` returned empty
          // stdout, as older rpcd builds ignore `'params'` and run `/bin/cat`
          // with empty argv (reading `/dev/null`).
          if (preferredMode == null &&
              mode == _ConntrackTransport.fileExecParams &&
              parsed.stdout!.trim().isEmpty) {
            continue;
          }
          return (
            hitSizeLimit: false,
            permissionDenied: false,
            usedMode: mode,
            data: parsed.stdout,
          );
        }
      } catch (_) {}
    }

    return (
      hitSizeLimit: false,
      permissionDenied: false,
      usedMode: null,
      data: null,
    );
  }

  Future<List<ConntrackFlow>?> _escalateFullConntrackRead(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String cacheKey,
    required String path,
    String? partialFileReadData,
    bool skipCgi = false,
    bool allowFileExec = true,
  }) async {
    // 1. Streaming CGI (/cgi-bin/cgi-exec /bin/cat <path>): bypasses rpcd page/size caps.
    if (!skipCgi) {
      final cgiOut = await _readConntrackViaCgi(
        ipAddress,
        sysauth,
        useHttps,
        path,
      );
      if (cgiOut != null && cgiOut.contains('src=')) {
        _cacheConntrackStrategy(cacheKey, path, _ConntrackTransport.cgiExec);
        return ConntrackFlow.parseList(cgiOut);
      }
    }

    // 2. rpcd file.exec /bin/cat fallback (for routers without cgi-io).
    if (allowFileExec) {
      final execRes = await _readConntrackViaFileExec(
        ipAddress,
        sysauth,
        useHttps,
        path,
      );
      if (!execRes.permissionDenied &&
          !execRes.hitSizeLimit &&
          execRes.data != null &&
          execRes.data!.contains('src=')) {
        if (execRes.usedMode != null) {
          _cacheConntrackStrategy(cacheKey, path, execRes.usedMode!);
        }
        return ConntrackFlow.parseList(execRes.data!);
      }
    }

    // 3. Last resort: return partial 4 KB file.read output uncached so the next
    //    poll re-attempts full-table escalation.
    if (partialFileReadData != null) {
      return ConntrackFlow.parseList(partialFileReadData);
    }

    return null;
  }

  Future<List<ConntrackFlow>?> _probeAndFetchConntrack(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String cacheKey,
    String? initialPath,
    bool skipCgi = false,
  }) async {
    var targetPath = initialPath ?? _nfConntrackPath;
    var readResult = await _readConntrackViaFileRead(
      ipAddress,
      sysauth,
      useHttps,
      targetPath,
    );

    // Legacy kernel fallback when /proc/net/nf_conntrack does not exist (status 4).
    if (readResult.statusCode == 4 && targetPath == _nfConntrackPath) {
      targetPath = _ipConntrackPath;
      readResult = await _readConntrackViaFileRead(
        ipAddress,
        sysauth,
        useHttps,
        targetPath,
      );
      if (readResult.statusCode == 4) {
        return null;
      }
    }

    // Do not bypass explicit rpcd ACL denial via CGI or file.exec.
    if (readResult.statusCode == 6) {
      return null;
    }

    final fileData = readResult.data;
    if (fileData != null &&
        readResult.statusCode != 8 &&
        !_isLikelyTruncatedProcRead(fileData)) {
      _cacheConntrackStrategy(
        cacheKey,
        targetPath,
        _ConntrackTransport.fileRead,
      );
      return ConntrackFlow.parseList(fileData);
    }

    return _escalateFullConntrackRead(
      ipAddress,
      sysauth,
      useHttps,
      cacheKey: cacheKey,
      path: targetPath,
      partialFileReadData: fileData,
      skipCgi: skipCgi,
      allowFileExec: readResult.statusCode != null,
    );
  }

  Future<List<ConntrackFlow>?> _fetchConntrackWithCachedStrategy(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String cacheKey,
    required _ConntrackCacheEntry cached,
  }) async {
    switch (cached.mode) {
      case _ConntrackTransport.cgiExec:
        final cgiOut = await _readConntrackViaCgi(
          ipAddress,
          sysauth,
          useHttps,
          cached.path,
        );
        if (cgiOut != null && cgiOut.contains('src=')) {
          return ConntrackFlow.parseList(cgiOut);
        }
        // Empty string (idle 0-flow router or silent error) or HTTP failure:
        // evict cache and re-probe once while skipping CGI so idle tables
        // settle back on fast file.read and failed CGI falls back to file.exec.
        _conntrackStrategyCache.remove(cacheKey);
        return _probeAndFetchConntrack(
          ipAddress,
          sysauth,
          useHttps,
          cacheKey: cacheKey,
          initialPath: cached.path,
          skipCgi: true,
        );

      case _ConntrackTransport.fileExecParams:
      case _ConntrackTransport.fileExecArgs:
        final execRes = await _readConntrackViaFileExec(
          ipAddress,
          sysauth,
          useHttps,
          cached.path,
          preferredMode: cached.mode,
        );
        if (!execRes.permissionDenied &&
            !execRes.hitSizeLimit &&
            execRes.data != null) {
          if (execRes.data!.contains('src=')) {
            return ConntrackFlow.parseList(execRes.data!);
          }
          if (execRes.data!.trim().isEmpty) {
            return const <ConntrackFlow>[];
          }
        }
        _conntrackStrategyCache.remove(cacheKey);
        if (execRes.hitSizeLimit) {
          // Table outgrew rpcd 256 KB limit: upgrade straight to streaming CGI.
          return _escalateFullConntrackRead(
            ipAddress,
            sysauth,
            useHttps,
            cacheKey: cacheKey,
            path: cached.path,
            allowFileExec: false,
          );
        }
        return _probeAndFetchConntrack(
          ipAddress,
          sysauth,
          useHttps,
          cacheKey: cacheKey,
          initialPath: cached.path,
        );

      case _ConntrackTransport.fileRead:
        final readResult = await _readConntrackViaFileRead(
          ipAddress,
          sysauth,
          useHttps,
          cached.path,
        );
        if (readResult.statusCode == 6 || readResult.statusCode == 4) {
          _conntrackStrategyCache.remove(cacheKey);
          return null;
        }
        final data = readResult.data;
        if (readResult.statusCode == null && data == null) {
          return null;
        }
        if (data != null &&
            readResult.statusCode != 8 &&
            !_isLikelyTruncatedProcRead(data)) {
          return ConntrackFlow.parseList(data);
        }
        // Conntrack table grew past the 4 KB page threshold or 256 KB limit.
        _conntrackStrategyCache.remove(cacheKey);
        return _escalateFullConntrackRead(
          ipAddress,
          sysauth,
          useHttps,
          cacheKey: cacheKey,
          path: cached.path,
          partialFileReadData: data,
        );
    }
  }

  @override
  Future<List<ConntrackFlow>?> fetchConntrackFlows(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    final cacheKey = _conntrackCacheKey(ipAddress, useHttps);

    final cached = _conntrackStrategyCache[cacheKey];
    if (cached != null) {
      return _fetchConntrackWithCachedStrategy(
        ipAddress,
        sysauth,
        useHttps,
        cacheKey: cacheKey,
        cached: cached,
      );
    }

    return _probeAndFetchConntrack(
      ipAddress,
      sysauth,
      useHttps,
      cacheKey: cacheKey,
    );
  }

  @override
  Future<DiagnosticReport> generateFullDiagnosticReport(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    // 1. Board Info
    String hostname = ipAddress;
    String model = 'OpenWrt Device';
    String architecture = 'Unknown';
    String target = 'Unknown';
    String kernelVersion = 'Unknown';
    String firmwareVersion = 'Unknown';

    try {
      final boardRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'system',
        method: 'board',
      );
      if (boardRes is List && boardRes.length > 1 && boardRes[0] == 0) {
        final b = boardRes[1] as Map<String, dynamic>?;
        if (b != null) {
          hostname = b['hostname'] as String? ?? hostname;
          model = b['model'] as String? ?? model;
          architecture = b['system'] as String? ?? architecture;
          kernelVersion = b['kernel'] as String? ?? kernelVersion;
          final rel = b['release'] as Map<String, dynamic>?;
          if (rel != null) {
            target = rel['target'] as String? ?? target;
            firmwareVersion =
                rel['description'] as String? ??
                rel['version'] as String? ??
                firmwareVersion;
          }
        }
      }
    } catch (_) {}

    // 2. System Info
    String uptime = 'Unknown';
    String loadAverage = 'Unknown';
    String memorySummary = 'Unknown';

    try {
      final sysInfoRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'system',
        method: 'info',
      );
      if (sysInfoRes is List && sysInfoRes.length > 1 && sysInfoRes[0] == 0) {
        final s = sysInfoRes[1] as Map<String, dynamic>?;
        if (s != null) {
          final metrics = SystemMetrics.fromSysInfo(s);
          if (metrics.uptimeSeconds > 0 || s.containsKey('uptime')) {
            uptime = metrics.formattedUptime;
          }
          if (s.containsKey('load') ||
              s.containsKey('sysload') ||
              s.containsKey('cpu_load') ||
              s.containsKey('loadavg')) {
            loadAverage = metrics.formattedLoadAverage;
          }
          if (metrics.totalMemoryBytes > 0) {
            final totalMb = metrics.totalMemoryBytes / (1024 * 1024);
            final usedMb = metrics.usedMemoryBytes / (1024 * 1024);
            memorySummary =
                '${usedMb.toStringAsFixed(1)} MB / ${totalMb.toStringAsFixed(1)} MB used (${metrics.memoryUsagePercent.toStringAsFixed(0)}%)';
          }
        }
      }
    } catch (_) {}

    // 3. Temperature Summary
    String? tempSummary;
    try {
      final tempRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'luci.temp-status',
        method: 'getSensors',
      );
      if (tempRes is List && tempRes.length > 1 && tempRes[0] == 0) {
        final parsedTemp = RouterTemperature.parse(tempRes[1]);
        if (parsedTemp.isSupported && parsedTemp.sensors.isNotEmpty) {
          tempSummary = parsedTemp.sensors
              .map((s) => '${s.name}: ${s.formattedValue}')
              .join(', ');
        }
      }
    } catch (_) {}

    // 4. Parallel data gathering for networking & diagnostics
    final futureReachability = testInternetReachability(
      ipAddress,
      sysauth,
      useHttps,
    );
    final futureRoutes = fetchRoutingTable(ipAddress, sysauth, useHttps);
    final futureNeighbors = fetchNeighborTable(ipAddress, sysauth, useHttps);
    final futureConntrack = fetchConntrackInfo(ipAddress, sysauth, useHttps);

    // 5. Syslog & dmesg logs
    final futureSyslog = _runDiagnosticFileExec(
      ipAddress,
      sysauth,
      useHttps,
      '/usr/libexec/syslog-wrapper',
      [],
    );
    final futureDmesg = _runDiagnosticFileExec(
      ipAddress,
      sysauth,
      useHttps,
      '/bin/dmesg',
      ['-r'],
    );

    final results = await Future.wait([
      futureReachability,
      futureRoutes,
      futureNeighbors,
      futureConntrack,
      futureSyslog,
      futureDmesg,
    ]);

    final reachability = results[0] as InternetReachability;
    final routes = results[1] as List<RouteEntry>;
    final neighbors = results[2] as List<NeighborEntry>;
    final conntrack = results[3] as ConntrackInfo?;
    final syslogExec = results[4] as Map<String, dynamic>?;
    final dmesgExec = results[5] as Map<String, dynamic>?;

    final syslogLines = (syslogExec?['stdout'] as String? ?? '').trim().split(
      '\n',
    );
    final recentSyslog = syslogLines.length > 50
        ? syslogLines.sublist(syslogLines.length - 50).join('\n')
        : syslogLines.join('\n');

    final dmesgLines = (dmesgExec?['stdout'] as String? ?? '').trim().split(
      '\n',
    );
    final recentDmesg = dmesgLines.length > 50
        ? dmesgLines.sublist(dmesgLines.length - 50).join('\n')
        : dmesgLines.join('\n');

    return DiagnosticReport(
      hostname: hostname,
      model: model,
      architecture: architecture,
      target: target,
      kernelVersion: kernelVersion,
      firmwareVersion: firmwareVersion,
      uptime: uptime,
      loadAverage: loadAverage,
      memorySummary: memorySummary,
      temperatureSummary: tempSummary,
      storageSummary: 'Standard OpenWrt rootfs & overlay mounted',
      internetStatus: reachability,
      routes: routes,
      neighbors: neighbors,
      conntrack: conntrack,
      wanInfo: reachability.wanIp != null
          ? '${reachability.wanInterface ?? "wan"} (IP: ${reachability.wanIp})'
          : 'Not configured or disconnected',
      lanInfo: 'br-lan ($ipAddress)',
      recentSyslog: recentSyslog,
      recentDmesg: recentDmesg,
      generatedAt: DateTime.now(),
    );
  }

  @override
  Future<FlushDnsResult> flushDns(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    final flushed = <String>[];
    final logBuf = StringBuffer();

    // 1. Identify running DNS caching services via rc.list
    try {
      final rcRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'rc',
        method: 'list',
      );

      if (rcRes is List && rcRes.length > 1 && rcRes[0] == 0) {
        final services = rcRes[1] as Map<String, dynamic>? ?? {};

        // dnsmasq (reloads cache and re-reads hosts without dropping DHCP leases)
        if (services['dnsmasq']?['running'] == true ||
            services['dnsmasq']?['enabled'] == true) {
          final res = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'rc',
            method: 'init',
            params: {'name': 'dnsmasq', 'action': 'reload'},
          );
          if (res is List && res.isNotEmpty && res[0] == 0) {
            flushed.add('dnsmasq');
            logBuf.writeln('dnsmasq: Cache purged & local hosts reloaded.');
          }
        }

        // unbound
        if (services['unbound']?['running'] == true) {
          final res = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'rc',
            method: 'init',
            params: {'name': 'unbound', 'action': 'reload'},
          );
          if (res is List && res.isNotEmpty && res[0] == 0) {
            flushed.add('unbound');
            logBuf.writeln('unbound: Cache purged.');
          }
        }

        // smartdns
        if (services['smartdns']?['running'] == true) {
          final res = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'rc',
            method: 'init',
            params: {'name': 'smartdns', 'action': 'reload'},
          );
          if (res is List && res.isNotEmpty && res[0] == 0) {
            flushed.add('smartdns');
            logBuf.writeln('smartdns: Cache purged.');
          }
        }

        // adguardhome
        if (services['adguardhome']?['running'] == true) {
          final res = await callWithContext(
            ipAddress,
            sysauth,
            useHttps,
            object: 'rc',
            method: 'init',
            params: {'name': 'adguardhome', 'action': 'restart'},
          );
          if (res is List && res.isNotEmpty && res[0] == 0) {
            flushed.add('adguardhome');
            logBuf.writeln('adguardhome: Restarted & cache flushed.');
          }
        }
      }
    } catch (_) {}

    // 2. Direct Fallback: Attempt dnsmasq reload directly if rc.list was inconclusive
    if (flushed.isEmpty) {
      try {
        final res = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'rc',
          method: 'init',
          params: {'name': 'dnsmasq', 'action': 'reload'},
        );
        if (res is List && res.isNotEmpty && res[0] == 0) {
          flushed.add('dnsmasq');
          logBuf.writeln('dnsmasq: Direct reload successful.');
        }
      } catch (_) {}
    }

    // 3. Command execution Fallback: /bin/killall -HUP dnsmasq
    if (flushed.isEmpty) {
      try {
        final execRes = await _runDiagnosticFileExec(
          ipAddress,
          sysauth,
          useHttps,
          '/bin/killall',
          ['-HUP', 'dnsmasq'],
        );
        if (execRes != null &&
            (execRes['code'] == 0 || execRes['code'] == null)) {
          flushed.add('dnsmasq');
          logBuf.writeln('dnsmasq: SIGHUP signaled via killall.');
        }
      } catch (_) {}
    }

    if (flushed.isNotEmpty) {
      return FlushDnsResult.success(
        flushedResolvers: flushed,
        message: 'Flushed ${flushed.join(" & ")} DNS cache & reloaded hosts.',
        rawOutput: logBuf.toString().trim(),
      );
    }

    return FlushDnsResult.success(
      flushedResolvers: const ['None'],
      message:
          'No local caching DNS resolver is active on this router. Upstream DNS servers are queried directly.',
      rawOutput: logBuf.toString().trim(),
    );
  }

  @override
  Future<List<RealtimeTrafficPoint>> fetchRealtimeStats(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String mode,
    String? device,
  }) async {
    try {
      final params = <String, dynamic>{'mode': mode};
      if (device != null && device.isNotEmpty) {
        params['device'] = device;
      }

      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'luci',
        method: 'getRealtimeStats',
        params: params,
      );

      final List<dynamic>? rawList;
      if (res is List && res.length > 1 && res[1] is Map) {
        final r = res[1]['result'];
        rawList = r is List ? r : null;
      } else if (res is Map && res['result'] is List) {
        rawList = res['result'] as List<dynamic>?;
      } else {
        rawList = null;
      }

      if (rawList == null || rawList.isEmpty) {
        return const [];
      }

      final points = <RealtimeTrafficPoint>[];
      RealtimeTrafficPoint? prev;
      for (final item in rawList) {
        if (item is List) {
          final pt = RealtimeTrafficPoint.fromList(item, previousPoint: prev);
          points.add(pt);
          prev = pt;
        }
      }
      return points;
    } catch (e) {
      Logger.warning('fetchRealtimeStats failed: $e');
      return const [];
    }
  }

  @override
  Future<bool> checkNlbwmonInstalled(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'stat',
        params: {'path': '/usr/libexec/nlbwmon-action'},
      );
      if (res is List && res.isNotEmpty && res[0] == 0) {
        return true;
      }
      // Fallback check for binary if action script isn't found
      final binRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'stat',
        params: {'path': '/usr/sbin/nlbwmon'},
      );
      return binRes is List && binRes.isNotEmpty && binRes[0] == 0;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<NlbwmonReport?> fetchNlbwmonData(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    String groupBy = 'mac',
    String? period,
  }) async {
    final report = await _execNlbwmonDownload(
      ipAddress,
      sysauth,
      useHttps,
      groupBy: groupBy,
      period: period,
    );
    if (report != null || groupBy == 'mac') {
      return report;
    }
    // Fallback to coarse MAC grouping on older nlbw versions that reject multi-column keys.
    return _execNlbwmonDownload(
      ipAddress,
      sysauth,
      useHttps,
      groupBy: 'mac',
      period: period,
    );
  }

  Future<NlbwmonReport?> _execNlbwmonDownload(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String groupBy,
    String? period,
  }) async {
    try {
      final params = ['download', '-f', 'json', '-g', groupBy];
      if (period != null && period.isNotEmpty) {
        params.addAll(['-t', period]);
      }

      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: fileExecParams('/usr/libexec/nlbwmon-action', params),
      );

      String? stdout;
      if (res is List && res.length > 1 && res[1] is Map) {
        final data = res[1] as Map;
        if (data['code'] == 0 && data['stdout'] is String) {
          stdout = data['stdout'] as String;
        } else if (data['code'] != 0) {
          Logger.warning(
            'nlbwmon-action download failed with code ${data['code']}: ${data['stderr']}',
          );
        }
      } else if (res is Map && res['code'] == 0 && res['stdout'] is String) {
        stdout = res['stdout'] as String;
      }

      if (stdout != null && stdout.trim().startsWith('{')) {
        final decoded = await _decodeJsonIfStringAsync(stdout.trim());
        if (decoded is Map) {
          final parsed = Map<String, dynamic>.from(decoded);
          return NlbwmonReport.fromJson(parsed, period);
        }
      }
    } catch (e) {
      Logger.warning('fetchNlbwmonData failed: $e');
    }
    return null;
  }

  @override
  Future<List<String>> fetchNlbwmonPeriods(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      final res = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: fileExecParams('/usr/libexec/nlbwmon-action', ['periods']),
      );

      String? stdout;
      if (res is List && res.length > 1 && res[1] is Map) {
        final data = res[1] as Map;
        if (data['code'] == 0 && data['stdout'] is String) {
          stdout = data['stdout'] as String;
        } else if (data['code'] != 0) {
          Logger.warning(
            'nlbwmon-action periods failed with code ${data['code']}: ${data['stderr']}',
          );
        }
      } else if (res is Map && res['code'] == 0 && res['stdout'] is String) {
        stdout = res['stdout'] as String;
      }

      if (stdout != null && stdout.trim().startsWith('{')) {
        final decoded = await _decodeJsonIfStringAsync(stdout.trim());
        if (decoded is Map) {
          final periods = decoded['periods'];
          if (periods is List) {
            return periods.map((p) => p.toString()).toList();
          }
        }
      }
    } catch (e) {
      Logger.warning('fetchNlbwmonPeriods failed: $e');
    }
    return const [];
  }

  @override
  Future<bool> setRouterHostname(
    String ipAddress,
    String sysauth,
    bool useHttps,
    String newHostname,
  ) async {
    try {
      // 1. Get system config to find the section of type 'system'
      final systemConfig = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'system'},
      );

      String? targetSection;
      if (systemConfig is Map && systemConfig['values'] is Map) {
        final values = systemConfig['values'] as Map;
        for (final entry in values.entries) {
          if (entry.value is Map && entry.value['.type'] == 'system') {
            targetSection =
                entry.value['.name']?.toString() ?? entry.key.toString();
            break;
          }
        }
      } else if (systemConfig is List &&
          systemConfig.length > 1 &&
          systemConfig[1] is Map &&
          (systemConfig[1] as Map)['values'] is Map) {
        final values = (systemConfig[1] as Map)['values'] as Map;
        for (final entry in values.entries) {
          if (entry.value is Map && entry.value['.type'] == 'system') {
            targetSection =
                entry.value['.name']?.toString() ?? entry.key.toString();
            break;
          }
        }
      }

      // Fallback if section was not specifically named
      targetSection ??= '@system[0]';

      // 2. Set the hostname in UCI system config
      final setRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'set',
        params: {
          'config': 'system',
          'section': targetSection,
          'values': {'hostname': newHostname},
        },
      );
      if (setRes == null ||
          (setRes is List && (setRes.isEmpty || setRes[0] != 0))) {
        return false;
      }

      // 3. Commit system config
      final commitRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'commit',
        params: {'config': 'system'},
      );
      if (commitRes == null ||
          (commitRes is List && (commitRes.isEmpty || commitRes[0] != 0))) {
        return false;
      }

      // 4. Reload system service and dnsmasq service to immediately apply
      try {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'rc',
          method: 'init',
          params: {'name': 'system', 'action': 'reload'},
        );
      } catch (e) {
        Logger.warning('rc.init system reload failed (non-critical): $e');
      }

      try {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'rc',
          method: 'init',
          params: {'name': 'dnsmasq', 'action': 'reload'},
        );
      } catch (e) {
        Logger.warning('rc.init dnsmasq reload failed (non-critical): $e');
      }

      // Fallback reload_config invocation
      try {
        await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: fileExecParams('/sbin/reload_config', const []),
        );
      } catch (e) {
        Logger.debug(
          'reload_config fallback invocation failed (non-critical): $e',
        );
      }

      return true;
    } catch (e, stack) {
      Logger.exception('Failed to set router hostname', e, stack);
      return false;
    }
  }

  String? _findDnsmasqSection(dynamic uciDhcpResponse) {
    if (uciDhcpResponse == null) return null;
    final Map? valuesMap;
    if (uciDhcpResponse is Map && uciDhcpResponse['values'] is Map) {
      valuesMap = uciDhcpResponse['values'] as Map;
    } else if (uciDhcpResponse is List &&
        uciDhcpResponse.length > 1 &&
        uciDhcpResponse[1] is Map) {
      final second = uciDhcpResponse[1] as Map;
      valuesMap = second['values'] is Map ? second['values'] as Map : second;
    } else if (uciDhcpResponse is Map) {
      valuesMap = uciDhcpResponse;
    } else {
      valuesMap = null;
    }
    if (valuesMap != null) {
      for (final entry in valuesMap.entries) {
        final val = entry.value;
        if (val is Map &&
            (val['.type'] == 'dnsmasq' ||
                entry.key.toString().contains('dnsmasq'))) {
          return val['.name']?.toString() ?? entry.key.toString();
        }
      }
    }
    return null;
  }

  List<String> _extractDnsmasqAddressEntries(
    dynamic uciDhcpResponse,
    String sectionName,
  ) {
    final Map? valuesMap;
    if (uciDhcpResponse is Map && uciDhcpResponse['values'] is Map) {
      valuesMap = uciDhcpResponse['values'] as Map;
    } else if (uciDhcpResponse is List &&
        uciDhcpResponse.length > 1 &&
        uciDhcpResponse[1] is Map) {
      final second = uciDhcpResponse[1] as Map;
      valuesMap = second['values'] is Map ? second['values'] as Map : second;
    } else if (uciDhcpResponse is Map) {
      valuesMap = uciDhcpResponse;
    } else {
      valuesMap = null;
    }
    if (valuesMap != null && valuesMap[sectionName] is Map) {
      final sec = valuesMap[sectionName] as Map;
      final rawAddress = sec['address'];
      if (rawAddress is List) {
        return rawAddress.map((e) => e.toString()).toList();
      } else if (rawAddress is String && rawAddress.isNotEmpty) {
        return [rawAddress];
      }
    }
    return [];
  }

  @override
  Future<List<String>> getDnsmasqBlockedDomains(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      final getRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'dhcp'},
      );
      final sectionName = _findDnsmasqSection(getRes);
      if (sectionName == null) return [];

      final rawEntries = _extractDnsmasqAddressEntries(getRes, sectionName);
      final Set<String> domains = {};
      for (final entry in rawEntries) {
        final d = DomainValidator.parseBlockedDomainFromAddress(entry);
        if (d != null && d.isNotEmpty) {
          domains.add(d);
        }
      }
      return domains.toList()..sort();
    } catch (e, stack) {
      Logger.exception('getDnsmasqBlockedDomains failed', e, stack);
      return [];
    }
  }

  @override
  Future<bool> addDnsmasqBlockedDomain(
    String ipAddress,
    String sysauth,
    bool useHttps,
    String domain,
  ) async {
    final normalized = DomainValidator.normalize(domain);
    if (normalized == null || !DomainValidator.isValid(normalized)) {
      Logger.warning('addDnsmasqBlockedDomain: invalid domain "$domain"');
      return false;
    }

    try {
      final getRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'dhcp'},
      );
      final sectionName = _findDnsmasqSection(getRes);
      if (sectionName == null) {
        Logger.warning('addDnsmasqBlockedDomain: dnsmasq section not found');
        return false;
      }

      final rawEntries = _extractDnsmasqAddressEntries(getRes, sectionName);
      final bool alreadyBlocked = rawEntries.any((entry) {
        final existing = DomainValidator.parseBlockedDomainFromAddress(entry);
        return existing != null &&
            existing.toLowerCase() == normalized.toLowerCase();
      });
      if (alreadyBlocked) {
        return true;
      }

      final updatedEntries = List<String>.from(rawEntries)
        ..add('/$normalized/#');

      final setRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'set',
        params: {
          'config': 'dhcp',
          'section': sectionName,
          'values': {'address': updatedEntries},
        },
      );
      if (setRes is List && setRes.isNotEmpty && setRes[0] != 0) {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
        return false;
      }

      final applied = await uciApply(
        ipAddress,
        sysauth,
        useHttps,
        rollback: true,
        timeout: 30,
      );
      if (!applied) {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
        return false;
      }

      final verifyRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'dhcp'},
      );
      if (verifyRes is! List || verifyRes.length < 2 || verifyRes[0] != 0) {
        Logger.warning(
          'addDnsmasqBlockedDomain verification failed: RPC unreachable after apply',
        );
        await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
        return false;
      }

      final verifiedEntries = _extractDnsmasqAddressEntries(
        verifyRes,
        sectionName,
      );
      final verifiedBlocked = verifiedEntries.any((entry) {
        final existing = DomainValidator.parseBlockedDomainFromAddress(entry);
        return existing != null &&
            existing.toLowerCase() == normalized.toLowerCase();
      });

      if (!verifiedBlocked) {
        Logger.warning(
          'addDnsmasqBlockedDomain verification failed: domain not present in dnsmasq config',
        );
        await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
        return false;
      }

      final confirmed = await uciConfirm(ipAddress, sysauth, useHttps);
      if (!confirmed) {
        Logger.warning('addDnsmasqBlockedDomain: uciConfirm failed');
        return false;
      }

      return true;
    } catch (e, stack) {
      Logger.exception('addDnsmasqBlockedDomain failed', e, stack);
      try {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
      } catch (_) {}
      return false;
    }
  }

  @override
  Future<bool> removeDnsmasqBlockedDomain(
    String ipAddress,
    String sysauth,
    bool useHttps,
    String domain,
  ) async {
    final normalized = DomainValidator.normalize(domain);
    if (normalized == null || normalized.isEmpty) {
      Logger.warning('removeDnsmasqBlockedDomain: invalid domain "$domain"');
      return false;
    }

    try {
      final getRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'dhcp'},
      );
      final sectionName = _findDnsmasqSection(getRes);
      if (sectionName == null) {
        Logger.warning('removeDnsmasqBlockedDomain: dnsmasq section not found');
        return false;
      }

      final rawEntries = _extractDnsmasqAddressEntries(getRes, sectionName);
      final bool isPresent = rawEntries.any((entry) {
        final existing = DomainValidator.parseBlockedDomainFromAddress(entry);
        return existing != null &&
            existing.toLowerCase() == normalized.toLowerCase();
      });
      if (!isPresent) {
        return true;
      }

      final updatedEntries = rawEntries.where((entry) {
        final existing = DomainValidator.parseBlockedDomainFromAddress(entry);
        return existing == null ||
            existing.toLowerCase() != normalized.toLowerCase();
      }).toList();

      if (updatedEntries.isEmpty) {
        final delRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'delete',
          params: {
            'config': 'dhcp',
            'section': sectionName,
            'option': 'address',
          },
        );
        if (delRes is List && delRes.isNotEmpty && delRes[0] != 0) {
          await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
          return false;
        }
      } else {
        final setRes = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'uci',
          method: 'set',
          params: {
            'config': 'dhcp',
            'section': sectionName,
            'values': {'address': updatedEntries},
          },
        );
        if (setRes is List && setRes.isNotEmpty && setRes[0] != 0) {
          await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
          return false;
        }
      }

      final applied = await uciApply(
        ipAddress,
        sysauth,
        useHttps,
        rollback: true,
        timeout: 30,
      );
      if (!applied) {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
        return false;
      }

      final verifyRes = await callWithContext(
        ipAddress,
        sysauth,
        useHttps,
        object: 'uci',
        method: 'get',
        params: {'config': 'dhcp'},
      );
      if (verifyRes is! List || verifyRes.length < 2 || verifyRes[0] != 0) {
        Logger.warning(
          'removeDnsmasqBlockedDomain verification failed: RPC unreachable after apply',
        );
        await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
        return false;
      }

      final verifiedEntries = _extractDnsmasqAddressEntries(
        verifyRes,
        sectionName,
      );
      final stillBlocked = verifiedEntries.any((entry) {
        final existing = DomainValidator.parseBlockedDomainFromAddress(entry);
        return existing != null &&
            existing.toLowerCase() == normalized.toLowerCase();
      });

      if (stillBlocked) {
        Logger.warning(
          'removeDnsmasqBlockedDomain verification failed: domain still present',
        );
        await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
        return false;
      }

      final confirmed = await uciConfirm(ipAddress, sysauth, useHttps);
      if (!confirmed) {
        Logger.warning('removeDnsmasqBlockedDomain: uciConfirm failed');
        return false;
      }

      return true;
    } catch (e, stack) {
      Logger.exception('removeDnsmasqBlockedDomain failed', e, stack);
      try {
        await uciRevert(ipAddress, sysauth, useHttps, config: 'dhcp');
      } catch (_) {}
      return false;
    }
  }

  @override
  Future<DnsmasqServiceResult> reloadDnsmasq(
    String ipAddress,
    String sysauth,
    bool useHttps,
  ) async {
    try {
      final res = await manageServiceAction(
        ipAddress,
        sysauth,
        useHttps,
        serviceName: 'dnsmasq',
        action: 'reload',
      );
      if (res) {
        return DnsmasqServiceResult.success();
      }
      return DnsmasqServiceResult.failure('Failed to reload dnsmasq service');
    } catch (e) {
      return DnsmasqServiceResult.failure(e.toString());
    }
  }

  Map<String, dynamic>? _unpackFileExecResponse(dynamic res) {
    if (res is List && res.isNotEmpty) {
      if (res[0] == 6) {
        throw const LogFetchPermissionError();
      }
      if (res.length > 1 && res[1] is Map) {
        return Map<String, dynamic>.from(res[1] as Map);
      }
    } else if (res is Map) {
      return Map<String, dynamic>.from(res);
    }
    return null;
  }

  bool _isPermissionOrAuthError(dynamic e) {
    if (e is LogFetchPermissionError) return true;
    final str = e.toString().toLowerCase();
    return str.contains('access denied') ||
        str.contains('permission denied') ||
        str.contains('code: 6') ||
        str.contains('code: -32002');
  }

  bool _isTimeoutOrNetworkError(dynamic e) {
    final str = e.toString().toLowerCase();
    return str.contains('timeout') ||
        str.contains('timed out') ||
        str.contains('connection refused') ||
        str.contains('network is unreachable') ||
        str.contains('failed host lookup') ||
        str.contains('connection reset') ||
        str.contains('socketexception');
  }

  Future<Map<String, dynamic>?> _execLogCommand(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required List<String> binaryCandidates,
    required List<String> args,
  }) async {
    dynamic lastException;

    for (final bin in binaryCandidates) {
      // 1. Try fileExecParams
      try {
        final res = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: fileExecParams(bin, args),
        );
        final map = _unpackFileExecResponse(res);
        if (map != null) {
          if (map['code'] == 127) continue;
          return map;
        }
      } catch (e) {
        lastException = e;
        if (_isPermissionOrAuthError(e) || _isTimeoutOrNetworkError(e)) {
          rethrow;
        }
      }

      // 2. Try fileExecArgs (older rpcd compatibility)
      try {
        final res = await callWithContext(
          ipAddress,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: fileExecArgs(bin, args),
        );
        final map = _unpackFileExecResponse(res);
        if (map != null) {
          if (map['code'] == 127) continue;
          return map;
        }
      } catch (e) {
        lastException = e;
        if (_isPermissionOrAuthError(e) || _isTimeoutOrNetworkError(e)) {
          rethrow;
        }
      }
    }

    if (lastException != null) {
      throw lastException;
    }
    return null;
  }

  @override
  Future<LogFetchResult> fetchSyslog(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    int lines = 200,
  }) async {
    try {
      // 1. Try logread with -l <lines>
      Map<String, dynamic>? map = await _execLogCommand(
        ipAddress,
        sysauth,
        useHttps,
        binaryCandidates: const [
          '/sbin/logread',
          '/usr/sbin/logread',
          'logread',
        ],
        args: ['-l', lines.toString()],
      );

      // If -l is unsupported or fails with non-zero code and empty stdout, fallback to bare logread
      if (map == null ||
          (map['code'] != null &&
              map['code'] != 0 &&
              (map['stdout']?.toString().trim().isEmpty ?? true))) {
        map = await _execLogCommand(
          ipAddress,
          sysauth,
          useHttps,
          binaryCandidates: const [
            '/sbin/logread',
            '/usr/sbin/logread',
            'logread',
          ],
          args: const [],
        );
      }

      if (map == null) {
        return const LogFetchBinaryMissing();
      }

      final stdout = map['stdout']?.toString() ?? '';
      if (stdout.isEmpty && map['code'] != null && map['code'] != 0) {
        if (map['code'] == 127) {
          return const LogFetchBinaryMissing();
        }
        final stderr = map['stderr']?.toString().trim();
        return LogFetchRpcError(
          message: stderr != null && stderr.isNotEmpty
              ? stderr
              : 'logread exited with code ${map['code']}',
        );
      }

      final rawLines = const LineSplitter().convert(stdout);
      final entries = <LogEntry>[];
      for (var i = 0; i < rawLines.length; i++) {
        final l = rawLines[i].trim();
        if (l.isNotEmpty) {
          entries.add(LogEntry.fromSyslogLine(i, l));
        }
      }

      final finalEntries = entries.length > lines
          ? entries.sublist(entries.length - lines)
          : entries;

      return LogFetchSuccess(finalEntries);
    } on LogFetchPermissionError {
      return const LogFetchPermissionError();
    } catch (e) {
      if (_isPermissionOrAuthError(e)) {
        return const LogFetchPermissionError();
      }
      final str = e.toString().toLowerCase();
      if (str.contains('timeout')) {
        return const LogFetchTimeout();
      }
      return LogFetchRpcError(message: e.toString());
    }
  }

  @override
  Future<LogFetchResult> fetchKernelLog(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    int lines = 200,
  }) async {
    try {
      // 1. Try dmesg with -r (raw records including priority prefix)
      Map<String, dynamic>? map = await _execLogCommand(
        ipAddress,
        sysauth,
        useHttps,
        binaryCandidates: const ['/bin/dmesg', '/usr/bin/dmesg', 'dmesg'],
        args: const ['-r'],
      );

      // If -r is unsupported or fails with non-zero code and empty stdout, fallback to bare dmesg
      if (map == null ||
          (map['code'] != null &&
              map['code'] != 0 &&
              (map['stdout']?.toString().trim().isEmpty ?? true))) {
        map = await _execLogCommand(
          ipAddress,
          sysauth,
          useHttps,
          binaryCandidates: const ['/bin/dmesg', '/usr/bin/dmesg', 'dmesg'],
          args: const [],
        );
      }

      if (map == null) {
        return const LogFetchBinaryMissing();
      }

      final stdout = map['stdout']?.toString() ?? '';
      if (stdout.isEmpty && map['code'] != null && map['code'] != 0) {
        if (map['code'] == 127) {
          return const LogFetchBinaryMissing();
        }
        final stderr = map['stderr']?.toString().trim();
        return LogFetchRpcError(
          message: stderr != null && stderr.isNotEmpty
              ? stderr
              : 'dmesg exited with code ${map['code']}',
        );
      }

      final rawLines = const LineSplitter().convert(stdout);
      final entries = <LogEntry>[];
      for (var i = 0; i < rawLines.length; i++) {
        final l = rawLines[i].trim();
        if (l.isNotEmpty) {
          entries.add(LogEntry.fromDmesgLine(i, l));
        }
      }

      final finalEntries = entries.length > lines
          ? entries.sublist(entries.length - lines)
          : entries;

      return LogFetchSuccess(finalEntries);
    } on LogFetchPermissionError {
      return const LogFetchPermissionError();
    } catch (e) {
      if (_isPermissionOrAuthError(e)) {
        return const LogFetchPermissionError();
      }
      final str = e.toString().toLowerCase();
      if (str.contains('timeout')) {
        return const LogFetchTimeout();
      }
      return LogFetchRpcError(message: e.toString());
    }
  }
}
