// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:yet_another_luci_app/config/feature_flags.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/services/network_config_service.dart';
import 'package:yet_another_luci_app/utils/gateway_utils.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';

/// Represents an OpenWrt / LuCI router discovered on the local network.
class DiscoveredRouter {
  final String ipAddress;
  final bool useHttps;
  final int port;
  final String? label;

  const DiscoveredRouter({
    required this.ipAddress,
    required this.useHttps,
    this.port = 80,
    this.label,
  });

  /// Formats the address for login / add-router input fields compatible with [UrlParser].
  String get formattedAddress {
    if (useHttps) {
      return port == 443 ? 'https://$ipAddress' : 'https://$ipAddress:$port';
    }
    return port == 80 ? ipAddress : 'http://$ipAddress:$port';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiscoveredRouter &&
          runtimeType == other.runtimeType &&
          ipAddress == other.ipAddress &&
          useHttps == other.useHttps &&
          port == other.port;

  @override
  int get hashCode => Object.hash(ipAddress, useHttps, port);
}

/// Live progress snapshot emitted while scanning the local /24 subnet.
class DiscoveryProgress {
  final int completedHosts;
  final int totalHosts;
  final List<DiscoveredRouter> discoveredRouters;

  const DiscoveryProgress({
    required this.completedHosts,
    required this.totalHosts,
    required this.discoveredRouters,
  });
}

/// Terminal outcome classification for [RouterDiscoveryService.discoverRouters].
enum DiscoveryScanStatus {
  completed,
  cancelled,
  permissionBlocked,
  permissionBridgeError,
  permissionRevoked,
  noActiveInterface,
  notPrivateLan,
  networkChanged,
}

/// Final outcome of a user-initiated LAN discovery scan.
class DiscoveryScanResult {
  final String? localIp;
  final List<DiscoveredRouter> routers;
  final bool cancelled;
  final bool hasActiveLanInterface;
  final bool isPrivateLan;
  final DiscoveryScanStatus status;
  final bool hasStalePartialResults;
  final LocalNetworkPermissionStatus? permissionStatus;
  final String? errorDetail;

  const DiscoveryScanResult({
    required this.localIp,
    required this.routers,
    required this.cancelled,
    required this.hasActiveLanInterface,
    required this.isPrivateLan,
    DiscoveryScanStatus? status,
    this.hasStalePartialResults = false,
    this.permissionStatus,
    this.errorDetail,
  }) : status =
           status ??
           (cancelled
               ? DiscoveryScanStatus.cancelled
               : !hasActiveLanInterface
               ? DiscoveryScanStatus.noActiveInterface
               : !isPrivateLan
               ? DiscoveryScanStatus.notPrivateLan
               : DiscoveryScanStatus.completed);
}

/// Cancellation handle for in-flight LAN discovery scans.
class DiscoveryCancelToken {
  bool _isCancelled = false;
  final Completer<void> _cancelCompleter = Completer<void>();
  final CancelToken dioCancelToken = CancelToken();
  final Set<Socket> _activeSockets = <Socket>{};

  bool get isCancelled => _isCancelled;

  Future<void> get onCancel => _cancelCompleter.future;

  void _registerSocket(Socket socket) {
    if (_isCancelled) {
      try {
        socket.destroy();
      } catch (_) {}
      return;
    }
    _activeSockets.add(socket);
  }

  void _unregisterSocket(Socket socket) {
    _activeSockets.remove(socket);
  }

  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    if (!dioCancelToken.isCancelled) {
      dioCancelToken.cancel('Discovery scan cancelled');
    }
    if (!_cancelCompleter.isCompleted) {
      _cancelCompleter.complete();
    }
    final sockets = List<Socket>.of(_activeSockets);
    _activeSockets.clear();
    for (final socket in sockets) {
      try {
        socket.destroy();
      } catch (_) {}
    }
  }
}

/// Host port check result emitted from Phase 1 TCP scan.
class OpenPortHost {
  final String ipAddress;
  final bool port80Open;
  final bool port443Open;

  const OpenPortHost({
    required this.ipAddress,
    required this.port80Open,
    required this.port443Open,
  });

  bool get hasAnyOpenPort => port80Open || port443Open;
}

typedef TcpSocketConnector =
    Future<Socket> Function(String host, int port, Duration timeout);
typedef DiscoveryHttpClientFactory = Dio Function(String ip, bool useHttps);
typedef LocalIpv4Provider = Future<List<String>> Function();
typedef NetworkInfoProvider = Future<DetectedNetworkInfo> Function();
typedef DiscoveryPermissionChecker =
    Future<LocalNetworkPermissionOutcome> Function();

/// Safe, user-initiated two-phase OpenWrt / LuCI router discovery service.
///
/// Phase 1: Bounded-concurrency TCP scan on ports 80 and 443 across the active RFC-1918 subnet.
/// Phase 2: Sequential lightweight unauthenticated LuCI / rpcd fingerprinting per open host.
class RouterDiscoveryService {
  static const int defaultMaxConcurrentSockets = 24;
  static const int defaultMaxDiscoveryTargets = 1024;
  static const Duration defaultTcpTimeout = Duration(milliseconds: 400);
  static const Duration defaultProbeTimeout = Duration(milliseconds: 1500);

  final TcpSocketConnector _socketConnector;
  final DiscoveryHttpClientFactory? _httpClientFactory;
  final LocalIpv4Provider _localIpv4Provider;
  final NetworkInfoProvider? _networkInfoProvider;
  final DiscoveryPermissionChecker _permissionChecker;
  final bool _hasCustomLocalIpv4Provider;
  final bool _enableNativeDiscovery;

  RouterDiscoveryService({
    TcpSocketConnector? socketConnector,
    DiscoveryHttpClientFactory? httpClientFactory,
    LocalIpv4Provider? localIpv4Provider,
    NetworkInfoProvider? networkInfoProvider,
    DiscoveryPermissionChecker? permissionChecker,
    bool enableNativeDiscovery = FeatureFlags.enableNativeNetworkDiscovery,
  }) : _socketConnector = socketConnector ?? _defaultSocketConnect,
       _httpClientFactory = httpClientFactory,
       _hasCustomLocalIpv4Provider = localIpv4Provider != null,
       _localIpv4Provider =
           localIpv4Provider ??
           (() => GatewayUtils.detectLocalLanIpv4s(onlyPrivateRfc1918: false)),
       _networkInfoProvider = networkInfoProvider,
       _permissionChecker =
           permissionChecker ??
           LocalNetworkPermissionService.checkPermissionDetailed,
       _enableNativeDiscovery = enableNativeDiscovery;

  static Future<Socket> _defaultSocketConnect(
    String host,
    int port,
    Duration timeout,
  ) => Socket.connect(host, port, timeout: timeout);

  /// Generates up to 254 `/24` subnet candidate IPv4 hosts for [localIp],
  /// rejecting non-RFC-1918 addresses and ordering likely router IPs (`.1`, `.254`, `.2`..`.10`) first.
  static List<String> buildSubnetScanTargets(String localIp) {
    if (!GatewayUtils.isRfc1918Ipv4(localIp)) {
      return const [];
    }

    final parts = localIp.trim().split('.');
    final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
    final selfOctet = int.parse(parts[3]);

    const priorityOctets = [1, 254, 2, 3, 4, 5, 6, 7, 8, 9, 10];
    final seen = <int>{selfOctet};
    final targets = <String>[];

    for (final octet in priorityOctets) {
      if (seen.add(octet)) {
        targets.add('$prefix.$octet');
      }
    }

    for (int octet = 11; octet <= 253; octet++) {
      if (seen.add(octet)) {
        targets.add('$prefix.$octet');
      }
    }

    return targets;
  }

  /// Generates CIDR-bounded, deduplicated RFC-1918 IPv4 scan targets strictly inside
  /// `(networkBase + 1 .. broadcast - 1)`, excluding network, broadcast, and [localIp],
  /// capped at [maxTargets].
  static List<String> buildDiscoveryTargets({
    required String localIp,
    int? prefixLength,
    String? gatewayIp,
    int maxTargets = defaultMaxDiscoveryTargets,
  }) {
    if (maxTargets <= 0 || !GatewayUtils.isRfc1918Ipv4(localIp)) {
      return const [];
    }
    final selfInt = GatewayUtils.parseIpv4ToInt(localIp);
    if (selfInt == null) return const [];

    if (prefixLength == null) {
      final legacy = buildSubnetScanTargets(localIp);
      if (gatewayIp != null &&
          GatewayUtils.isRfc1918Ipv4(gatewayIp) &&
          gatewayIp != localIp) {
        final combined = <String>[gatewayIp];
        for (final ip in legacy) {
          if (ip != gatewayIp) combined.add(ip);
        }
        return combined.take(maxTargets).toList();
      }
      return legacy.take(maxTargets).toList();
    }

    if (prefixLength == 0 || prefixLength >= 31 || prefixLength < 1) {
      if (gatewayIp != null &&
          GatewayUtils.isRfc1918Ipv4(gatewayIp) &&
          gatewayIp != localIp) {
        return [gatewayIp];
      }
      return const [];
    }

    final mask = ((-1 << (32 - prefixLength)) & 0xFFFFFFFF);
    final networkBase = selfInt & mask;
    final broadcast = (networkBase | (~mask & 0xFFFFFFFF)) & 0xFFFFFFFF;
    final firstHost = networkBase + 1;
    final lastHost = broadcast - 1;
    if (firstHost > lastHost) return const [];

    final seen = <int>{selfInt};
    final targets = <String>[];

    void addHostInt(int ipInt) {
      final masked = ipInt & 0xFFFFFFFF;
      if (masked < firstHost || masked > lastHost) return;
      if (targets.length >= maxTargets) return;
      if (!seen.add(masked)) return;
      final formatted = GatewayUtils.intToIpv4(masked);
      if (GatewayUtils.isRfc1918Ipv4(formatted)) {
        targets.add(formatted);
      }
    }

    int? validGatewayInt;
    if (gatewayIp != null) {
      final gwInt = GatewayUtils.parseIpv4ToInt(gatewayIp);
      if (gwInt != null &&
          gwInt >= firstHost &&
          gwInt <= lastHost &&
          gwInt != selfInt &&
          GatewayUtils.isRfc1918Ipv4(GatewayUtils.intToIpv4(gwInt))) {
        validGatewayInt = gwInt;
        addHostInt(gwInt);
      }
    }

    const priorityOctets = [1, 254, 2, 3, 4, 5, 6, 7, 8, 9, 10];
    void addSlash24Block(int blockBase24, {bool priorityOnly = false}) {
      if (targets.length >= maxTargets) return;
      final normalizedBase = blockBase24 & 0xFFFFFF00;
      for (final octet in priorityOctets) {
        addHostInt(normalizedBase | octet);
        if (targets.length >= maxTargets) return;
      }
      if (priorityOnly) return;
      for (int octet = 0; octet <= 255; octet++) {
        addHostInt(normalizedBase | octet);
        if (targets.length >= maxTargets) return;
      }
    }

    final List<int> seedBlocks = [
      if (validGatewayInt != null) validGatewayInt & 0xFFFFFF00,
      networkBase & 0xFFFFFF00,
      selfInt & 0xFFFFFF00,
    ];
    for (final seed in seedBlocks) {
      addSlash24Block(seed);
      if (targets.length >= maxTargets) return targets;
    }

    if (prefixLength >= 22) {
      // /22../30 spans at most 4 `/24` blocks (<= 1022 host addresses)
      final startBlock = networkBase & 0xFFFFFF00;
      final endBlock = broadcast & 0xFFFFFF00;
      for (int blk = startBlock; blk <= endBlock; blk += 256) {
        addSlash24Block(blk);
        if (targets.length >= maxTargets) break;
      }
    } else {
      // Wide subnets (/8../21): sweep common router octets systematically across key `/24` blocks
      const commonRouterOctets = [1, 254, 2, 3, 253, 10];
      final startBlock = networkBase & 0xFFFFFF00;
      final endBlock = broadcast & 0xFFFFFF00;
      final int totalBlocks = ((endBlock - startBlock) ~/ 256) + 1;
      final int stepBlocks = totalBlocks <= 256
          ? 1
          : (totalBlocks / 256).ceil();
      for (int idx = 0; idx < totalBlocks; idx += stepBlocks) {
        final blk = startBlock + (idx * 256);
        for (final octet in commonRouterOctets) {
          addHostInt(blk | octet);
          if (targets.length >= maxTargets) return targets;
        }
      }
    }

    return targets;
  }

  static bool isPriorityRouterIp(String ipAddress) {
    final parts = ipAddress.split('.');
    if (parts.length != 4) return false;
    final last = int.tryParse(parts[3]);
    if (last == null) return false;
    return last == 1 || last == 254 || (last >= 2 && last <= 10);
  }

  Dio _createProbeClient(String ipAddress, bool useHttps) {
    if (_httpClientFactory != null) {
      return _httpClientFactory(ipAddress, useHttps);
    }

    final dio = Dio(
      BaseOptions(
        connectTimeout: defaultProbeTimeout,
        receiveTimeout: defaultProbeTimeout,
        sendTimeout: defaultProbeTimeout,
        followRedirects: false,
        validateStatus: (status) => status != null && status < 500,
      ),
    );

    if (useHttps) {
      final adapter = IOHttpClientAdapter();
      adapter.createHttpClient = () {
        final client = HttpClient();
        client.connectionTimeout = defaultProbeTimeout;
        client.badCertificateCallback = (cert, certHost, port) =>
            HttpClientManager.isLocalOrPrivateHost(certHost) ||
            HttpClientManager.isLocalOrPrivateHost(ipAddress);
        return client;
      };
      dio.httpClientAdapter = adapter;
    }

    return dio;
  }

  Future<bool> _probeTcpPort(
    String ipAddress,
    int port,
    Duration timeout,
    DiscoveryCancelToken? cancelToken,
  ) async {
    if (cancelToken?.isCancelled ?? false) return false;
    Socket? socket;
    try {
      final connectFuture = _socketConnector(ipAddress, port, timeout);
      if (cancelToken != null) {
        socket = await Future.any<Socket?>([
          connectFuture,
          cancelToken.onCancel.then<Socket?>((_) => null),
        ]);
        if (socket == null || cancelToken.isCancelled) {
          // Ensure a late-resolving socket from connectFuture is still cleaned up.
          unawaited(
            connectFuture
                .then((lateSocket) {
                  try {
                    lateSocket.destroy();
                  } catch (_) {}
                })
                .catchError((_) {}),
          );
          return false;
        }
        cancelToken._registerSocket(socket);
      } else {
        socket = await connectFuture;
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      if (socket != null) {
        cancelToken?._unregisterSocket(socket);
        try {
          socket.destroy();
        } catch (_) {}
      }
    }
  }

  /// Phase 1: Bounded-concurrency TCP scan on ports 80 and 443 across [targets].
  ///
  /// Each host opens at most 2 sockets simultaneously (`maxConcurrentSockets ~/ 2` hosts in parallel),
  /// keeping peak open sockets capped at [maxConcurrentSockets].
  Future<List<OpenPortHost>> probeOpenPorts(
    List<String> targets, {
    int maxConcurrentSockets = defaultMaxConcurrentSockets,
    Duration timeout = defaultTcpTimeout,
    DiscoveryCancelToken? cancelToken,
    void Function(int completed, int total)? onHostChecked,
    void Function(OpenPortHost openHost)? onOpenHostFound,
  }) async {
    if (targets.isEmpty || (cancelToken?.isCancelled ?? false)) {
      return const [];
    }

    final int maxHostsInFlight = (maxConcurrentSockets ~/ 2).clamp(1, 24);
    final openHosts = <OpenPortHost>[];
    int nextIndex = 0;
    int completedCount = 0;

    Future<void> worker() async {
      while (true) {
        if (cancelToken?.isCancelled ?? false) return;
        if (nextIndex >= targets.length) return;
        final ip = targets[nextIndex++];

        final portResults = await Future.wait<bool>([
          _probeTcpPort(ip, 80, timeout, cancelToken),
          _probeTcpPort(ip, 443, timeout, cancelToken),
        ]);

        if (cancelToken?.isCancelled ?? false) return;

        completedCount++;
        final hostResult = OpenPortHost(
          ipAddress: ip,
          port80Open: portResults[0],
          port443Open: portResults[1],
        );
        if (hostResult.hasAnyOpenPort) {
          openHosts.add(hostResult);
          onOpenHostFound?.call(hostResult);
        }
        onHostChecked?.call(completedCount, targets.length);
      }
    }

    final workerCount = targets.length < maxHostsInFlight
        ? targets.length
        : maxHostsInFlight;
    await Future.wait(List.generate(workerCount, (_) => worker()));
    return openHosts;
  }

  static bool _isRedirectStatus(int? statusCode) =>
      statusCode == 301 ||
      statusCode == 302 ||
      statusCode == 303 ||
      statusCode == 307 ||
      statusCode == 308;

  static final RegExp _titleTagRegex = RegExp(
    r'<title[^>]*>([^<]{1,80})</title>',
    caseSensitive: false,
  );
  static final RegExp _titleSuffixRegex = RegExp(
    r'\s*[-|]\s*(LuCI|Overview|Login).*$',
    caseSensitive: false,
  );

  static String? _extractCleanTitleLabel(String body) {
    final match = _titleTagRegex.firstMatch(body);
    if (match == null) return null;
    var title = match.group(1)?.trim() ?? '';
    if (title.isEmpty) return null;

    // Strip trailing LuCI / page suffixes so router hostname displays cleanly.
    title = title.replaceAll(_titleSuffixRegex, '').trim();
    final lower = title.toLowerCase();
    if (title.isEmpty ||
        lower == 'luci' ||
        lower == 'login' ||
        lower == 'overview') {
      return null;
    }
    return title;
  }

  static bool _hasSysauthCookie(Response response) {
    final cookies = response.headers.map['set-cookie'];
    if (cookies == null || cookies.isEmpty) return false;
    for (final raw in cookies) {
      if (raw.toLowerCase().contains('sysauth=')) {
        return true;
      }
    }
    return false;
  }

  static bool _isKnownBadUbusLoginResponse(dynamic raw) {
    dynamic decoded = raw;
    if (raw is String) {
      final trimmed = raw.trimLeft();
      if (!trimmed.startsWith('{')) return false;
      try {
        decoded = jsonDecode(trimmed);
      } on FormatException {
        return false;
      }
    }
    if (decoded is! Map) return false;

    final err = decoded['error'];
    if (err is Map) {
      final code = err['code'];
      final msg = err['message']?.toString().toLowerCase() ?? '';
      if (code == -32002 || code == 6 || msg.contains('access denied')) {
        return true;
      }
    }

    final result = decoded['result'];
    if (result is List && result.isNotEmpty && result[0] == 6) {
      return true;
    }

    return false;
  }

  static final RegExp _luciTitleRegex = RegExp(
    r'<title[^>]*>[^<]*luci[^<]*</title>',
    caseSensitive: false,
  );

  Future<({bool isLuci, bool redirectToHttps, String? label})> _probeProtocol(
    String ipAddress,
    bool useHttps,
    DiscoveryCancelToken? cancelToken,
  ) async {
    if (cancelToken?.isCancelled ?? false) {
      return (isLuci: false, redirectToHttps: false, label: null);
    }

    final dio = _createProbeClient(ipAddress, useHttps);
    try {
      return await _probeProtocolWithClient(
        ipAddress,
        useHttps,
        dio,
        cancelToken,
      );
    } finally {
      dio.close(force: true);
    }
  }

  Future<({bool isLuci, bool redirectToHttps, String? label})>
  _probeProtocolWithClient(
    String ipAddress,
    bool useHttps,
    Dio dio,
    DiscoveryCancelToken? cancelToken,
  ) async {
    final scheme = useHttps ? 'https' : 'http';

    // Probe 1: Lightweight GET /cgi-bin/luci/ (no redirects followed)
    bool shouldRunProbe2 = false;
    try {
      final response = await dio.get(
        '$scheme://$ipAddress/cgi-bin/luci/',
        cancelToken: cancelToken?.dioCancelToken,
        options: Options(
          sendTimeout: defaultProbeTimeout,
          receiveTimeout: defaultProbeTimeout,
          followRedirects: false,
          responseType: ResponseType.plain,
          responseDecoder: (bytes, options, body) =>
              utf8.decode(bytes, allowMalformed: true),
          validateStatus: (status) => status != null && status < 500,
        ),
      );

      final status = response.statusCode;
      final serverHeader = (response.headers.value('server') ?? '')
          .toLowerCase();
      final location = (response.headers.value('location') ?? '').trim();
      final locationLower = location.toLowerCase();
      final loginRequired =
          response.headers.value('x-luci-login-required')?.toLowerCase() ==
          'yes';
      final isRedirect = _isRedirectStatus(status) || location.isNotEmpty;

      // Cross-scheme HTTP -> HTTPS redirect: verify directly over HTTPS
      if (!useHttps && isRedirect && locationLower.startsWith('https://')) {
        return (isLuci: false, redirectToHttps: true, label: null);
      }

      final body = response.data is String ? response.data as String : '';
      final hasSysauthCookie = _hasSysauthCookie(response);
      final hasLuciLocation = locationLower.contains('/cgi-bin/luci');
      final hasUhttpdServer = serverHeader.contains('uhttpd');
      final hasLuciTitle = _luciTitleRegex.hasMatch(body);
      final hasLuciBodyMarkers =
          body.contains('/luci-static/') ||
          body.contains('name="luci_username"') ||
          body.contains("name='luci_username'") ||
          hasLuciTitle;

      final isPositive =
          hasSysauthCookie ||
          loginRequired ||
          hasLuciLocation ||
          (hasUhttpdServer &&
              (status == 200 ||
                  isRedirect ||
                  status == 401 ||
                  status == 403)) ||
          ((status == 200 || status == 401 || status == 403) &&
              hasLuciBodyMarkers);

      if (isPositive) {
        return (
          isLuci: true,
          redirectToHttps: false,
          label: _extractCleanTitleLabel(body) ?? 'OpenWrt / LuCI',
        );
      }

      // Generic 200 HTML / 401 / 403 / uhttpd 404 / non-LuCI redirect is ambiguous: verify via Probe 2
      shouldRunProbe2 =
          status == 200 ||
          status == 401 ||
          status == 403 ||
          isRedirect ||
          (status == 404 && hasUhttpdServer);
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        return (isLuci: false, redirectToHttps: false, label: null);
      }
      return (isLuci: false, redirectToHttps: false, label: null);
    } catch (_) {
      return (isLuci: false, redirectToHttps: false, label: null);
    }

    if (!shouldRunProbe2 || (cancelToken?.isCancelled ?? false)) {
      return (isLuci: false, redirectToHttps: false, label: null);
    }

    // Probe 2: Fallback known-bad session.login against rpcd/ubus endpoints.
    // Unauthenticated callers on OpenWrt 19.07+ only have access to `session.login`/`session.access`,
    // returning `-32002` or `[6]` on invalid credentials rather than HTML or 404.
    const ubusEndpoints = ['/cgi-bin/luci/admin/ubus', '/ubus'];
    const probePayload = {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'call',
      'params': [
        '00000000000000000000000000000000',
        'session',
        'login',
        {'username': '__yala_probe__', 'password': '__yala_probe_invalid__'},
      ],
    };

    for (final endpoint in ubusEndpoints) {
      if (cancelToken?.isCancelled ?? false) break;
      try {
        final response = await dio.post(
          '$scheme://$ipAddress$endpoint',
          data: jsonEncode(probePayload),
          cancelToken: cancelToken?.dioCancelToken,
          options: Options(
            headers: {'Content-Type': 'application/json'},
            sendTimeout: defaultProbeTimeout,
            receiveTimeout: defaultProbeTimeout,
            followRedirects: false,
            responseType: ResponseType.plain,
            responseDecoder: (bytes, options, body) =>
                utf8.decode(bytes, allowMalformed: true),
            validateStatus: (status) => status != null && status < 500,
          ),
        );

        final location = (response.headers.value('location') ?? '').trim();
        if (!useHttps &&
            (_isRedirectStatus(response.statusCode) || location.isNotEmpty) &&
            location.toLowerCase().startsWith('https://')) {
          return (isLuci: false, redirectToHttps: true, label: null);
        }

        if (response.statusCode == 200 &&
            _isKnownBadUbusLoginResponse(response.data)) {
          return (
            isLuci: true,
            redirectToHttps: false,
            label: 'OpenWrt / LuCI',
          );
        }
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) break;
      } catch (_) {}
    }

    return (isLuci: false, redirectToHttps: false, label: null);
  }

  /// Phase 2: Sequential OpenWrt/LuCI fingerprinting for a single host with open port 80 or 443.
  ///
  /// Runs at most one in-flight HTTP/HTTPS request against a router at a time
  /// to stay well below OpenWrt 19.07 `uhttpd max_requests 3`.
  Future<DiscoveredRouter?> fingerprintHost(
    String ipAddress, {
    required bool port80Open,
    required bool port443Open,
    DiscoveryCancelToken? cancelToken,
  }) async {
    if ((!port80Open && !port443Open) || (cancelToken?.isCancelled ?? false)) {
      return null;
    }

    bool probedHttps = false;

    if (port80Open) {
      final httpRes = await _probeProtocol(ipAddress, false, cancelToken);
      if (httpRes.isLuci) {
        return DiscoveredRouter(
          ipAddress: ipAddress,
          useHttps: false,
          port: 80,
          label: httpRes.label,
        );
      }

      if (httpRes.redirectToHttps &&
          (port443Open) &&
          !(cancelToken?.isCancelled ?? false)) {
        probedHttps = true;
        final httpsRes = await _probeProtocol(ipAddress, true, cancelToken);
        if (httpsRes.isLuci) {
          return DiscoveredRouter(
            ipAddress: ipAddress,
            useHttps: true,
            port: 443,
            label: httpsRes.label,
          );
        }
      }
    }

    if (!probedHttps && port443Open && !(cancelToken?.isCancelled ?? false)) {
      final httpsRes = await _probeProtocol(ipAddress, true, cancelToken);
      if (httpsRes.isLuci) {
        return DiscoveredRouter(
          ipAddress: ipAddress,
          useHttps: true,
          port: 443,
          label: httpsRes.label,
        );
      }
    }

    return null;
  }

  /// Executes an on-demand, cancellable two-phase LAN discovery scan on the active private subnet.
  Future<DiscoveryScanResult> discoverRouters({
    DiscoveryCancelToken? cancelToken,
    void Function(DiscoveryProgress progress)? onProgress,
    int maxConcurrentSockets = defaultMaxConcurrentSockets,
    Duration tcpTimeout = defaultTcpTimeout,
  }) async {
    final token = cancelToken ?? DiscoveryCancelToken();

    // Non-prompting preflight: abort before issuing any socket or interface work if blocked/broken.
    final preflight = await _permissionChecker();
    if (preflight.isBridgeError) {
      return DiscoveryScanResult(
        localIp: null,
        routers: const [],
        cancelled: false,
        hasActiveLanInterface: false,
        isPrivateLan: false,
        status: DiscoveryScanStatus.permissionBridgeError,
        permissionStatus: preflight.status,
        errorDetail: preflight.detail,
      );
    }
    if (!preflight.isAllowed) {
      return DiscoveryScanResult(
        localIp: null,
        routers: const [],
        cancelled: false,
        hasActiveLanInterface: false,
        isPrivateLan: false,
        status: DiscoveryScanStatus.permissionBlocked,
        permissionStatus: preflight.status,
        errorDetail: preflight.detail,
      );
    }

    if (token.isCancelled) {
      return const DiscoveryScanResult(
        localIp: null,
        routers: [],
        cancelled: true,
        hasActiveLanInterface: false,
        isPrivateLan: false,
        status: DiscoveryScanStatus.cancelled,
      );
    }

    String? detectedLocalIp;
    int? detectedPrefixLength;
    String? detectedGatewayIp;
    String? detectedInterfaceName;

    if (_enableNativeDiscovery &&
        (_networkInfoProvider != null || !_hasCustomLocalIpv4Provider)) {
      final detected = _networkInfoProvider != null
          ? await _networkInfoProvider()
          : await GatewayUtils.detectNetworkInfo(
              enableNativeDiscovery: _enableNativeDiscovery,
            );
      detectedLocalIp = detected.localIp;
      detectedPrefixLength = detected.prefixLength;
      detectedGatewayIp = detected.gatewayIp;
      detectedInterfaceName = detected.interfaceName;
    } else {
      final localIps = await _localIpv4Provider();
      if (localIps.isEmpty) {
        return DiscoveryScanResult(
          localIp: null,
          routers: const [],
          cancelled: token.isCancelled,
          hasActiveLanInterface: false,
          isPrivateLan: false,
          status: token.isCancelled
              ? DiscoveryScanStatus.cancelled
              : DiscoveryScanStatus.noActiveInterface,
        );
      }
      final priv = localIps.firstWhere(
        GatewayUtils.isRfc1918Ipv4,
        orElse: () => '',
      );
      detectedLocalIp = priv.isNotEmpty ? priv : localIps.first;
    }

    if (detectedLocalIp == null || detectedLocalIp.isEmpty) {
      return DiscoveryScanResult(
        localIp: null,
        routers: const [],
        cancelled: token.isCancelled,
        hasActiveLanInterface: false,
        isPrivateLan: false,
        status: token.isCancelled
            ? DiscoveryScanStatus.cancelled
            : DiscoveryScanStatus.noActiveInterface,
      );
    }

    if (!GatewayUtils.isRfc1918Ipv4(detectedLocalIp)) {
      return DiscoveryScanResult(
        localIp: detectedLocalIp,
        routers: const [],
        cancelled: token.isCancelled,
        hasActiveLanInterface: true,
        isPrivateLan: false,
        status: token.isCancelled
            ? DiscoveryScanStatus.cancelled
            : DiscoveryScanStatus.notPrivateLan,
      );
    }

    final targets =
        (_enableNativeDiscovery &&
            (detectedPrefixLength != null || detectedGatewayIp != null))
        ? buildDiscoveryTargets(
            localIp: detectedLocalIp,
            prefixLength: detectedPrefixLength,
            gatewayIp: detectedGatewayIp,
          )
        : buildSubnetScanTargets(detectedLocalIp);
    final priorityTargets = targets
        .where((ip) => ip == detectedGatewayIp || isPriorityRouterIp(ip))
        .toList();
    final remainingTargets = targets
        .where((ip) => ip != detectedGatewayIp && !isPriorityRouterIp(ip))
        .toList();

    final discovered = <DiscoveredRouter>[];
    final seenIps = <String>{};
    int completedHosts = 0;
    DiscoveryScanStatus? checkpointTermination;
    LocalNetworkPermissionStatus? checkpointPermStatus;
    String? checkpointDetail;

    Future<bool> validateBoundaryCheckpoint() async {
      if (checkpointTermination != null) return false;
      if (token.isCancelled) return false;

      final perm = await _permissionChecker();
      if (perm.isBridgeError) {
        checkpointTermination = DiscoveryScanStatus.permissionBridgeError;
        checkpointPermStatus = perm.status;
        checkpointDetail = perm.detail;
        token.cancel();
        return false;
      }
      if (!perm.isAllowed) {
        checkpointTermination = DiscoveryScanStatus.permissionRevoked;
        checkpointPermStatus = perm.status;
        checkpointDetail = perm.detail;
        token.cancel();
        return false;
      }

      if (_enableNativeDiscovery &&
          (_networkInfoProvider != null || !_hasCustomLocalIpv4Provider)) {
        String? currentIp;
        String? currentIface;
        if (_networkInfoProvider != null) {
          final current = await _networkInfoProvider();
          currentIp = current.localIp;
          currentIface = current.interfaceName;
        } else {
          final snap = await NetworkConfigService.getActiveLanInfo();
          if (snap != null) {
            currentIp = snap.localIp;
            currentIface = snap.interfaceName;
          }
        }
        final ipChanged = currentIp != null && currentIp != detectedLocalIp;
        final ifaceChanged =
            detectedInterfaceName != null &&
            currentIface != null &&
            currentIface != detectedInterfaceName;
        if (ipChanged || ifaceChanged) {
          checkpointTermination = DiscoveryScanStatus.networkChanged;
          token.cancel();
          return false;
        }
      }
      return true;
    }

    void notifyProgress() {
      onProgress?.call(
        DiscoveryProgress(
          completedHosts: completedHosts,
          totalHosts: targets.length,
          discoveredRouters: List.unmodifiable(discovered),
        ),
      );
    }

    notifyProgress();

    Future<void> runWave(List<String> waveTargets) async {
      if (waveTargets.isEmpty || token.isCancelled) return;
      final waveStartCompleted = completedHosts;
      final openHosts = await probeOpenPorts(
        waveTargets,
        maxConcurrentSockets: maxConcurrentSockets,
        timeout: tcpTimeout,
        cancelToken: token,
        onHostChecked: (waveCompleted, _) {
          completedHosts = waveStartCompleted + waveCompleted;
          notifyProgress();
        },
      );

      for (final openHost in openHosts) {
        if (token.isCancelled) break;
        final router = await fingerprintHost(
          openHost.ipAddress,
          port80Open: openHost.port80Open,
          port443Open: openHost.port443Open,
          cancelToken: token,
        );
        if (router != null && seenIps.add(router.ipAddress)) {
          discovered.add(router);
          notifyProgress();
        }
      }
    }

    // Scan high-probability gateway/AP addresses (.1, .254, .2..10) first for fast UI feedback.
    await runWave(priorityTargets);
    if (await validateBoundaryCheckpoint() && remainingTargets.isNotEmpty) {
      await runWave(remainingTargets);
    }
    await validateBoundaryCheckpoint();

    final finalStatus =
        checkpointTermination ??
        (token.isCancelled
            ? DiscoveryScanStatus.cancelled
            : DiscoveryScanStatus.completed);
    final stale =
        discovered.isNotEmpty &&
        (finalStatus == DiscoveryScanStatus.permissionRevoked ||
            finalStatus == DiscoveryScanStatus.permissionBridgeError ||
            finalStatus == DiscoveryScanStatus.networkChanged ||
            finalStatus == DiscoveryScanStatus.cancelled);

    return DiscoveryScanResult(
      localIp: detectedLocalIp,
      routers: List.unmodifiable(discovered),
      cancelled: token.isCancelled,
      hasActiveLanInterface: true,
      isPrivateLan: true,
      status: finalStatus,
      hasStalePartialResults: stale,
      permissionStatus: checkpointPermStatus ?? preflight.status,
      errorDetail: checkpointDetail,
    );
  }
}
