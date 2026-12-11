// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:yet_another_luci_app/config/feature_flags.dart';
import 'package:yet_another_luci_app/services/network_config_service.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';

enum OpenWrtProbeOutcome { openWrt, nonOpenWrt, unreachableOrTimeout }

/// Resolved local LAN configuration including native gateway/prefix metadata
/// and safe probe diagnostics.
class DetectedNetworkInfo {
  final String? localIp;
  final String? gatewayIp;
  final int? prefixLength;
  final String? interfaceName;
  final bool isVpnActive;
  final bool isCellularActive;
  final bool usedProbe;
  final bool probeInconclusive;

  const DetectedNetworkInfo({
    this.localIp,
    this.gatewayIp,
    this.prefixLength,
    this.interfaceName,
    this.isVpnActive = false,
    this.isCellularActive = false,
    this.usedProbe = false,
    this.probeInconclusive = false,
  });
}

typedef OpenWrtGatewayProber =
    Future<OpenWrtProbeOutcome> Function(String candidateIp);

/// Utility for detecting active local network interfaces, CIDR subnets,
/// and validated OpenWrt router gateway IP addresses.
class GatewayUtils {
  static const Duration defaultGatewayProbeTimeout = Duration(
    milliseconds: 450,
  );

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

  /// Returns `true` if [interfaceName] looks like a wired Ethernet interface.
  static bool isEthernetInterfaceName(String interfaceName) {
    final name = interfaceName.toLowerCase();
    return name.contains('eth') ||
        (name.contains('en') && !name.contains('entry') && name != 'en0');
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

  /// Parses an IPv4 dotted-quad string into an unsigned 32-bit integer, or `null` if invalid.
  static int? parseIpv4ToInt(String? ipAddress) {
    if (ipAddress == null) return null;
    final trimmed = ipAddress.trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split('.');
    if (parts.length != 4) return null;

    int value = 0;
    for (final part in parts) {
      if (part.isEmpty || part.length > 3) return null;
      for (int i = 0; i < part.length; i++) {
        final code = part.codeUnitAt(i);
        if (code < 48 || code > 57) return null;
      }
      final octet = int.tryParse(part);
      if (octet == null || octet < 0 || octet > 255) return null;
      value = ((value << 8) | octet) & 0xFFFFFFFF;
    }
    return value;
  }

  /// Converts a 32-bit unsigned IPv4 integer into dotted-quad notation.
  static String intToIpv4(int value) {
    final masked = value & 0xFFFFFFFF;
    final o0 = (masked >> 24) & 0xFF;
    final o1 = (masked >> 16) & 0xFF;
    final o2 = (masked >> 8) & 0xFF;
    final o3 = masked & 0xFF;
    return '$o0.$o1.$o2.$o3';
  }

  static bool isLoopbackOrUnspecifiedIpv4(int ipInt) {
    final masked = ipInt & 0xFFFFFFFF;
    if (masked == 0) return true;
    return ((masked >> 24) & 0xFF) == 127;
  }

  /// Returns `true` when [ipAddress] is a valid RFC-1918 private IPv4 address
  /// (`10.0.0.0/8`, `172.16.0.0/12`, or `192.168.0.0/16`).
  static bool isRfc1918Ipv4(String ipAddress) {
    final value = parseIpv4ToInt(ipAddress);
    if (value == null) return false;
    final o0 = (value >> 24) & 0xFF;
    final o1 = (value >> 16) & 0xFF;
    if (o0 == 10) return true;
    if (o0 == 172 && o1 >= 16 && o1 <= 31) return true;
    if (o0 == 192 && o1 == 168) return true;
    return false;
  }

  /// Checks whether [candidateIp] lies strictly inside `(networkBase + 1 .. broadcast - 1)`
  /// for `[localIp]/[prefixLength]`. Returns `false` when prefix is outside `1..30`.
  static bool isIpInSubnet(
    String candidateIp,
    String localIp,
    int? prefixLength,
  ) {
    if (prefixLength == null || prefixLength < 1 || prefixLength > 30) {
      return false;
    }
    final candInt = parseIpv4ToInt(candidateIp);
    final selfInt = parseIpv4ToInt(localIp);
    if (candInt == null || selfInt == null) return false;

    final mask = ((-1 << (32 - prefixLength)) & 0xFFFFFFFF);
    final networkBase = selfInt & mask;
    final broadcast = (networkBase | (~mask & 0xFFFFFFFF)) & 0xFFFFFFFF;
    return candInt > networkBase && candInt < broadcast;
  }

  /// Computes `(ip & mask) + 1` for prefix lengths `1..30`.
  ///
  /// Prefixes `0`, `31`, `32`, and `null` intentionally produce `null` ("no CIDR guess").
  static String? computeNetworkGatewayIp(String? localIp, int? prefixLength) {
    if (prefixLength == null || prefixLength < 1 || prefixLength > 30) {
      return null;
    }
    final selfInt = parseIpv4ToInt(localIp);
    if (selfInt == null || !isRfc1918Ipv4(localIp!)) return null;

    final mask = ((-1 << (32 - prefixLength)) & 0xFFFFFFFF);
    final networkBase = selfInt & mask;
    final broadcast = (networkBase | (~mask & 0xFFFFFFFF)) & 0xFFFFFFFF;
    final gatewayInt = (networkBase + 1) & 0xFFFFFFFF;
    if (gatewayInt >= broadcast || gatewayInt == selfInt) return null;

    final gw = intToIpv4(gatewayInt);
    return isRfc1918Ipv4(gw) ? gw : null;
  }

  static String? _legacyDotOneFor(String? ipAddress) {
    final ipInt = parseIpv4ToInt(ipAddress);
    if (ipInt == null) return null;
    final dotOneInt = (ipInt & 0xFFFFFF00) | 1;
    if (dotOneInt == ipInt) return null;
    return intToIpv4(dotOneInt);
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

  static List<({String interfaceName, String ip})> _extractSortedLanInterfaces(
    List<NetworkInterface> interfaces,
  ) {
    final entries = <({String interfaceName, String ip})>[];
    final seen = <String>{};
    for (final iface in interfaces) {
      if (!isWifiOrEthernetInterface(iface.name)) continue;
      for (final addr in iface.addresses) {
        if (addr.isLoopback || addr.type != InternetAddressType.IPv4) {
          continue;
        }
        final ipInt = parseIpv4ToInt(addr.address);
        if (ipInt == null || isLoopbackOrUnspecifiedIpv4(ipInt)) continue;
        final normalized = intToIpv4(ipInt);
        if (seen.add('${iface.name}|$normalized')) {
          entries.add((interfaceName: iface.name, ip: normalized));
        }
      }
    }

    entries.sort((a, b) {
      final rfcA = isRfc1918Ipv4(a.ip) ? 0 : 1;
      final rfcB = isRfc1918Ipv4(b.ip) ? 0 : 1;
      if (rfcA != rfcB) return rfcA.compareTo(rfcB);

      final ethA = isEthernetInterfaceName(a.interfaceName) ? 0 : 1;
      final ethB = isEthernetInterfaceName(b.interfaceName) ? 0 : 1;
      if (ethA != ethB) return ethA.compareTo(ethB);

      final nameCmp = a.interfaceName.compareTo(b.interfaceName);
      if (nameCmp != 0) return nameCmp;

      return a.ip.compareTo(b.ip);
    });
    return entries;
  }

  static bool _hasOpenWrtResponseMarkers({
    int? statusCode,
    String serverHeader = '',
    String xLuciHeader = '',
    String locationHeader = '',
    List<String> setCookies = const [],
    String body = '',
  }) {
    final server = serverHeader.toLowerCase();
    final location = locationHeader.toLowerCase();
    final hasSysauthCookie = setCookies.any(
      (c) => c.toLowerCase().contains('sysauth='),
    );
    final isRedirect =
        statusCode == 301 ||
        statusCode == 302 ||
        statusCode == 303 ||
        statusCode == 307 ||
        statusCode == 308 ||
        location.isNotEmpty;
    final hasLuciLocation = location.contains('/cgi-bin/luci');
    final hasUhttpdServer = server.contains('uhttpd');
    final loginRequired = xLuciHeader.toLowerCase() == 'yes';

    if (hasSysauthCookie || loginRequired || hasLuciLocation) {
      return true;
    }
    if (hasUhttpdServer &&
        (statusCode == 200 ||
            isRedirect ||
            statusCode == 401 ||
            statusCode == 403 ||
            statusCode == 405)) {
      return true;
    }
    if (statusCode == 200 || statusCode == 401 || statusCode == 403) {
      final lowerBody = body.toLowerCase();
      if (lowerBody.contains('/luci-static/') ||
          lowerBody.contains('name="luci_username"') ||
          lowerBody.contains("name='luci_username'") ||
          RegExp(
            r'<title[^>]*>[^<]*luci[^<]*</title>',
            caseSensitive: false,
          ).hasMatch(body)) {
        return true;
      }
    }
    return false;
  }

  /// Safe, credential-free, redirect-free, RFC-1918-only `HEAD`/`GET` probe bounded to `<= 450 ms`.
  static Future<OpenWrtProbeOutcome> _defaultOpenWrtProber(
    String candidateIp,
    Duration timeout,
  ) async {
    if (!isRfc1918Ipv4(candidateIp)) {
      return OpenWrtProbeOutcome.nonOpenWrt;
    }

    final dio = Dio(
      BaseOptions(
        connectTimeout: timeout,
        receiveTimeout: timeout,
        sendTimeout: timeout,
        followRedirects: false,
        validateStatus: (s) => s != null && s < 500,
      ),
    );

    bool sawNonOpenWrtHttp = false;
    try {
      try {
        final headResp = await dio.head<String>(
          'http://$candidateIp/cgi-bin/luci/',
          options: Options(
            headers: const <String, dynamic>{},
            followRedirects: false,
            responseType: ResponseType.plain,
            sendTimeout: timeout,
            receiveTimeout: timeout,
          ),
        );
        if (_hasOpenWrtResponseMarkers(
          statusCode: headResp.statusCode,
          serverHeader: headResp.headers.value('server') ?? '',
          xLuciHeader: headResp.headers.value('x-luci-login-required') ?? '',
          locationHeader: headResp.headers.value('location') ?? '',
          setCookies: headResp.headers.map['set-cookie'] ?? const [],
        )) {
          return OpenWrtProbeOutcome.openWrt;
        }
        sawNonOpenWrtHttp = true;

        final status = headResp.statusCode;
        if (status == 405 || status == 200 || status == 401 || status == 403) {
          final getResp = await dio.get<String>(
            'http://$candidateIp/cgi-bin/luci/',
            options: Options(
              headers: const <String, dynamic>{},
              followRedirects: false,
              responseType: ResponseType.plain,
              sendTimeout: timeout,
              receiveTimeout: timeout,
            ),
          );
          if (_hasOpenWrtResponseMarkers(
            statusCode: getResp.statusCode,
            serverHeader: getResp.headers.value('server') ?? '',
            xLuciHeader: getResp.headers.value('x-luci-login-required') ?? '',
            locationHeader: getResp.headers.value('location') ?? '',
            setCookies: getResp.headers.map['set-cookie'] ?? const [],
            body: getResp.data ?? '',
          )) {
            return OpenWrtProbeOutcome.openWrt;
          }
        }
      } catch (_) {}

      // Also check unauthenticated HTTPS on RFC1918 router without mutating shared client pool.
      HttpClient? tlsClient;
      try {
        tlsClient = await HttpClientManager().createPinnedHttpClient(
          candidateIp,
          connectionTimeout: timeout,
        );
        final uri = Uri.parse('https://$candidateIp/cgi-bin/luci/');
        final req = await tlsClient.getUrl(uri).timeout(timeout);
        req.followRedirects = false;
        final resp = await req.close().timeout(timeout);
        final cookies = resp.headers[HttpHeaders.setCookieHeader] ?? const [];
        final server = resp.headers.value('server') ?? '';
        final xLuci = resp.headers.value('x-luci-login-required') ?? '';
        final location = resp.headers.value('location') ?? '';
        final bodyText = await resp
            .transform(const SystemEncoding().decoder)
            .take(4)
            .join()
            .timeout(timeout);
        if (_hasOpenWrtResponseMarkers(
          statusCode: resp.statusCode,
          serverHeader: server,
          xLuciHeader: xLuci,
          locationHeader: location,
          setCookies: cookies,
          body: bodyText,
        )) {
          return OpenWrtProbeOutcome.openWrt;
        }
        sawNonOpenWrtHttp = true;
      } catch (_) {
      } finally {
        tlsClient?.close(force: true);
      }
    } finally {
      dio.close(force: true);
    }

    return sawNonOpenWrtHttp
        ? OpenWrtProbeOutcome.nonOpenWrt
        : OpenWrtProbeOutcome.unreachableOrTimeout;
  }

  /// Resolves local LAN IP, CIDR prefix length, and router gateway using native OS hooks,
  /// subnet math, hotspot/out-of-subnet filtering, and a strictly bounded `/24` LuCI probe.
  static Future<DetectedNetworkInfo> detectNetworkInfo({
    bool enableNativeDiscovery = FeatureFlags.enableNativeNetworkDiscovery,
    Future<LanInfoSnapshot?> Function()? nativeInfoProvider,
    Future<List<NetworkInterface>> Function()? interfacesProvider,
    OpenWrtGatewayProber? openWrtProber,
    Duration probeTimeout = defaultGatewayProbeTimeout,
  }) async {
    Future<List<NetworkInterface>> listInterfaces() async {
      if (interfacesProvider != null) {
        return await interfacesProvider();
      }
      return await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );
    }

    if (!enableNativeDiscovery) {
      try {
        final interfaces = await listInterfaces();
        final lanEntries = _extractSortedLanInterfaces(interfaces);
        if (lanEntries.isEmpty) {
          final hasMobile = interfaces.any(
            (i) => isMobileDataInterface(i.name),
          );
          return DetectedNetworkInfo(
            isCellularActive: hasMobile,
            usedProbe: false,
          );
        }
        final primaryIp = lanEntries.first.ip;
        return DetectedNetworkInfo(
          localIp: primaryIp,
          gatewayIp: _legacyDotOneFor(primaryIp),
          interfaceName: lanEntries.first.interfaceName,
          usedProbe: false,
        );
      } catch (_) {
        return const DetectedNetworkInfo();
      }
    }

    LanInfoSnapshot? nativeInfo;
    try {
      nativeInfo =
          await (nativeInfoProvider ?? NetworkConfigService.getActiveLanInfo)();
    } catch (_) {
      nativeInfo = null;
    }

    final bool isVpnActive = nativeInfo?.isVpnActive ?? false;
    bool isCellularActive = nativeInfo?.isCellularActive ?? false;
    String? localIp = nativeInfo?.localIp?.trim();
    final int? prefixLength = nativeInfo?.prefixLength;
    String? interfaceName = nativeInfo?.interfaceName;
    final String? rawNativeGateway = nativeInfo?.gatewayIp?.trim();

    final ownedLocalIps = <String>{};
    if (localIp != null && parseIpv4ToInt(localIp) != null) {
      ownedLocalIps.add(intToIpv4(parseIpv4ToInt(localIp)!));
    }

    if (localIp == null || parseIpv4ToInt(localIp) == null) {
      localIp = null;
      try {
        final interfaces = await listInterfaces();
        final lanEntries = _extractSortedLanInterfaces(interfaces);
        for (final entry in lanEntries) {
          ownedLocalIps.add(entry.ip);
        }
        if (lanEntries.isNotEmpty) {
          localIp = lanEntries.first.ip;
          interfaceName ??= lanEntries.first.interfaceName;
        } else if (!isCellularActive) {
          isCellularActive = interfaces.any(
            (i) => isMobileDataInterface(i.name),
          );
        }
      } catch (_) {}
    } else {
      localIp = intToIpv4(parseIpv4ToInt(localIp)!);
    }

    if (localIp == null) {
      return DetectedNetworkInfo(
        localIp: null,
        gatewayIp: null,
        prefixLength: prefixLength,
        interfaceName: interfaceName,
        isVpnActive: isVpnActive,
        isCellularActive: isCellularActive,
      );
    }

    // Amendment 4: Non-RFC-1918 local IP -> never probe, use pure legacy fallback.
    if (!isRfc1918Ipv4(localIp)) {
      return DetectedNetworkInfo(
        localIp: localIp,
        gatewayIp: _legacyDotOneFor(localIp),
        prefixLength: prefixLength,
        interfaceName: interfaceName,
        isVpnActive: isVpnActive,
        isCellularActive: isCellularActive,
        usedProbe: false,
      );
    }

    final selfInt = parseIpv4ToInt(localIp)!;

    // Validate OS-reported gateway candidate:
    // Reject IPv6-only/non-IPv4, unspecified/loopback, self-IP (hotspot), non-RFC1918,
    // and gateways outside device subnet (when prefixLength is known).
    bool sawSelfGateway = false;
    String? validNativeGateway;
    if (rawNativeGateway != null && rawNativeGateway.isNotEmpty) {
      final gwInt = parseIpv4ToInt(rawNativeGateway);
      if (gwInt != null && !isLoopbackOrUnspecifiedIpv4(gwInt)) {
        final normalizedGw = intToIpv4(gwInt);
        if (gwInt == selfInt || ownedLocalIps.contains(normalizedGw)) {
          sawSelfGateway = true;
        } else if (isRfc1918Ipv4(normalizedGw)) {
          final subnetAllows =
              prefixLength == null ||
              (prefixLength >= 1 &&
                  prefixLength <= 30 &&
                  isIpInSubnet(normalizedGw, localIp, prefixLength));
          if (subnetAllows) {
            validNativeGateway = normalizedGw;
          }
        }
      }
    }

    // If OS explicitly reports the device itself as default gateway (phone hotspot / tethering),
    // never prefill any gateway IP.
    if (sawSelfGateway) {
      return DetectedNetworkInfo(
        localIp: localIp,
        gatewayIp: null,
        prefixLength: prefixLength,
        interfaceName: interfaceName,
        isVpnActive: isVpnActive,
        isCellularActive: isCellularActive,
        usedProbe: false,
      );
    }

    final String? cidrGateway = computeNetworkGatewayIp(localIp, prefixLength);
    final String? rawLegacyDotOne = _legacyDotOneFor(localIp);

    String? inSubnetLegacyDotOne;
    if (rawLegacyDotOne != null && isRfc1918Ipv4(rawLegacyDotOne)) {
      if (prefixLength == null || prefixLength == 0) {
        inSubnetLegacyDotOne = rawLegacyDotOne;
      } else if (prefixLength >= 1 &&
          prefixLength <= 30 &&
          isIpInSubnet(rawLegacyDotOne, localIp, prefixLength)) {
        inSubnetLegacyDotOne = rawLegacyDotOne;
      }
      // Note: For /31, /32, or /25../30 where x.x.x.1 is outside subnet,
      // `inSubnetLegacyDotOne` intentionally remains `null`.
    }

    // Amendment 4: /25-/30 with x.x.x.1 outside subnet -> CIDR / in-subnet gateway only (no .1).
    if (prefixLength != null &&
        prefixLength >= 25 &&
        prefixLength <= 30 &&
        inSubnetLegacyDotOne == null) {
      final picked = validNativeGateway ?? cidrGateway;
      return DetectedNetworkInfo(
        localIp: localIp,
        gatewayIp: picked == localIp ? null : picked,
        prefixLength: prefixLength,
        interfaceName: interfaceName,
        isVpnActive: isVpnActive,
        isCellularActive: isCellularActive,
        usedProbe: false,
      );
    }

    // Non-/24 networks (< 24, e.g. /16): prefer valid native gateway or CIDR gateway directly.
    if (prefixLength != null && prefixLength >= 1 && prefixLength < 24) {
      final picked = validNativeGateway ?? cidrGateway ?? inSubnetLegacyDotOne;
      return DetectedNetworkInfo(
        localIp: localIp,
        gatewayIp: picked == localIp ? null : picked,
        prefixLength: prefixLength,
        interfaceName: interfaceName,
        isVpnActive: isVpnActive,
        isCellularActive: isCellularActive,
        usedProbe: false,
      );
    }

    // /24-compatible or unknown-prefix LANs:
    // Probe ONLY when two distinct valid RFC1918 candidates exist AND neither VPN nor cellular is active.
    if (validNativeGateway != null &&
        inSubnetLegacyDotOne != null &&
        validNativeGateway != inSubnetLegacyDotOne) {
      if (isVpnActive || isCellularActive) {
        return DetectedNetworkInfo(
          localIp: localIp,
          gatewayIp: validNativeGateway,
          prefixLength: prefixLength,
          interfaceName: interfaceName,
          isVpnActive: isVpnActive,
          isCellularActive: isCellularActive,
          usedProbe: false,
        );
      }

      final prober =
          openWrtProber ??
          ((String ip) => _defaultOpenWrtProber(ip, probeTimeout));

      Future<OpenWrtProbeOutcome> boundedProbe(String candidate) async {
        if (!isRfc1918Ipv4(candidate)) {
          return OpenWrtProbeOutcome.nonOpenWrt;
        }
        try {
          return await prober(candidate).timeout(
            probeTimeout,
            onTimeout: () => OpenWrtProbeOutcome.unreachableOrTimeout,
          );
        } catch (_) {
          return OpenWrtProbeOutcome.unreachableOrTimeout;
        }
      }

      final results = await Future.wait<OpenWrtProbeOutcome>([
        boundedProbe(validNativeGateway),
        boundedProbe(inSubnetLegacyDotOne),
      ]);
      final nativeOutcome = results[0];
      final legacyOutcome = results[1];

      if (nativeOutcome == OpenWrtProbeOutcome.openWrt &&
          legacyOutcome == OpenWrtProbeOutcome.openWrt) {
        // Amendment 4: both candidates respond as OpenWrt -> x.x.x.1
        return DetectedNetworkInfo(
          localIp: localIp,
          gatewayIp: inSubnetLegacyDotOne,
          prefixLength: prefixLength,
          interfaceName: interfaceName,
          isVpnActive: isVpnActive,
          isCellularActive: isCellularActive,
          usedProbe: true,
          probeInconclusive: false,
        );
      }
      if (nativeOutcome == OpenWrtProbeOutcome.openWrt) {
        return DetectedNetworkInfo(
          localIp: localIp,
          gatewayIp: validNativeGateway,
          prefixLength: prefixLength,
          interfaceName: interfaceName,
          isVpnActive: isVpnActive,
          isCellularActive: isCellularActive,
          usedProbe: true,
          probeInconclusive: false,
        );
      }
      if (legacyOutcome == OpenWrtProbeOutcome.openWrt) {
        return DetectedNetworkInfo(
          localIp: localIp,
          gatewayIp: inSubnetLegacyDotOne,
          prefixLength: prefixLength,
          interfaceName: interfaceName,
          isVpnActive: isVpnActive,
          isCellularActive: isCellularActive,
          usedProbe: true,
          probeInconclusive: false,
        );
      }

      // Neither confirmed OpenWrt (non-OpenWrt response or timeout) -> inconclusive -> x.x.x.1 fallback
      return DetectedNetworkInfo(
        localIp: localIp,
        gatewayIp: inSubnetLegacyDotOne,
        prefixLength: prefixLength,
        interfaceName: interfaceName,
        isVpnActive: isVpnActive,
        isCellularActive: isCellularActive,
        usedProbe: true,
        probeInconclusive: true,
      );
    }

    final fallbackPicked =
        validNativeGateway ?? cidrGateway ?? inSubnetLegacyDotOne;
    return DetectedNetworkInfo(
      localIp: localIp,
      gatewayIp: fallbackPicked == localIp ? null : fallbackPicked,
      prefixLength: prefixLength,
      interfaceName: interfaceName,
      isVpnActive: isVpnActive,
      isCellularActive: isCellularActive,
      usedProbe: false,
    );
  }

  /// Detects the IPv4 default gateway IP on active Wi-Fi or Ethernet network interfaces.
  static Future<String?> detectGatewayIp() async {
    final info = await detectNetworkInfo();
    return info.gatewayIp;
  }
}
