// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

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
import 'package:yet_another_luci_app/modules/log_viewer/models/log_fetch_result.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/models/bandwidth_data.dart';
import 'package:yet_another_luci_app/models/network_access_policy.dart';
import 'package:yet_another_luci_app/models/client_speed_limit.dart';
import 'package:yet_another_luci_app/models/rpc_result.dart';
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/modules/firewall_security/models/firewall_info.dart';

enum AuthStatus {
  success,
  invalidCredentials,
  unreachable,
  missingUbusEndpoint,
  tlsError,
  unknownError,
}

enum AuthFailureCause {
  invalidCredentials,
  missingUbusEndpoint,
  tlsCertificateRejected,
  tlsHandshakeFailed,
  proxyError,
  timeout,
  serverError,
  httpsRequired,
  unsafeRedirect,
  hostUnreachable,
}

enum AuthErrorHint {
  none,
  connectionRefused,
  permissionBlocked,
  hostTimeout,
  proxyGateway,
  tlsUnsupportedCurve,
  tlsKeyUsage,
  tlsCertificateUntrusted,
  httpsRedirectRequired,
  unsafeRedirectDowngrade,
  unsafeRedirectCrossHost,
  unsafeRedirectTooManyHops,
}

/// Sanitizes technical failure tokens so passwords, full URLs, IP addresses,
/// hostnames, and session secrets can never reach UI, logs, exports, or clipboard.
class AuthDiagnosticsSanitizer {
  const AuthDiagnosticsSanitizer._();

  static final RegExp _safeTokenRegex = RegExp(r'^[A-Z0-9_.-]{1,48}$');
  static final RegExp _ipv4Regex = RegExp(r'\b\d{1,3}(?:\.\d{1,3}){3}\b');
  static final RegExp _ipv6Regex = RegExp(r'[0-9a-fA-F:]{3,}:[0-9a-fA-F:]*');
  static final RegExp _sensitiveWordRegex = RegExp(
    r'(password|passwd|secret|sysauth|stok|cookie|authorization|bearer|username|user=|pass=|http://|https://|://|@)',
    caseSensitive: false,
  );

  /// Validates and canonicalizes [raw] into a short diagnostic token (e.g.
  /// `TLS_HANDSHAKE_FAILED`, `ECONNREFUSED`, `EPERM`), returning `null` if it
  /// looks unsafe, too long, or contains sensitive data.
  static String? sanitizeTechnicalDetail(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (_sensitiveWordRegex.hasMatch(trimmed) ||
        _ipv4Regex.hasMatch(trimmed) ||
        _ipv6Regex.hasMatch(trimmed)) {
      return null;
    }
    final upper = trimmed.toUpperCase();
    if (!_safeTokenRegex.hasMatch(upper)) {
      return null;
    }
    return upper;
  }

  /// Redacts URLs, IPv4/IPv6 literals, credentials, and query/token values from
  /// freeform strings before logging, exporting, or copying diagnostics.
  static String redactSensitiveText(String raw) {
    if (raw.isEmpty) return raw;
    var out = raw.replaceAll(
      RegExp(r'https?://[^\s,;)\]]+', caseSensitive: false),
      '[REDACTED_URL]',
    );
    out = out.replaceAll(
      RegExp(
        r'\b(password|passwd|secret|sysauth|stok|cookie|authorization|username)\b\s*[:=]\s*[^\s,;&)]+',
        caseSensitive: false,
      ),
      r'$1=[REDACTED]',
    );
    out = out.replaceAll(_ipv4Regex, '[REDACTED_IP]');
    out = out.replaceAll(_ipv6Regex, '[REDACTED_IP]');
    return out;
  }
}

class AuthResult {
  final AuthStatus status;
  final String? token;
  final bool actualUseHttps;
  final String? errorMessage;
  final AuthFailureCause? failureCause;
  final AuthErrorHint errorHint;
  final String? technicalDetail;

  const AuthResult({
    required this.status,
    this.token,
    this.actualUseHttps = false,
    this.errorMessage,
    this.failureCause,
    this.errorHint = AuthErrorHint.none,
    this.technicalDetail,
  });

  /// Returns [technicalDetail] only if it strictly passes sanitization.
  String? get sanitizedTechnicalDetail =>
      AuthDiagnosticsSanitizer.sanitizeTechnicalDetail(technicalDetail);

  factory AuthResult.success(String token, {bool actualUseHttps = false}) =>
      AuthResult(
        status: AuthStatus.success,
        token: token,
        actualUseHttps: actualUseHttps,
      );

  factory AuthResult.invalidCredentials([String? message]) => AuthResult(
    status: AuthStatus.invalidCredentials,
    errorMessage: message ?? 'Invalid username or password',
    failureCause: AuthFailureCause.invalidCredentials,
  );

  factory AuthResult.unreachable([
    String? message,
    AuthFailureCause failureCause = AuthFailureCause.hostUnreachable,
    AuthErrorHint errorHint = AuthErrorHint.none,
    String? technicalDetail,
  ]) => AuthResult(
    status: AuthStatus.unreachable,
    errorMessage:
        message ??
        'Router unreachable. Check network connection and IP address.',
    failureCause: failureCause,
    errorHint: errorHint,
    technicalDetail: AuthDiagnosticsSanitizer.sanitizeTechnicalDetail(
      technicalDetail,
    ),
  );

  factory AuthResult.tlsError({
    AuthFailureCause failureCause = AuthFailureCause.tlsHandshakeFailed,
    AuthErrorHint errorHint = AuthErrorHint.none,
    String? message,
    String? technicalDetail,
  }) => AuthResult(
    status: AuthStatus.tlsError,
    errorMessage:
        message ??
        'Secure HTTPS connection failed. The router TLS handshake or certificate could not be verified.',
    failureCause: failureCause,
    errorHint: errorHint,
    technicalDetail: AuthDiagnosticsSanitizer.sanitizeTechnicalDetail(
      technicalDetail,
    ),
  );

  factory AuthResult.missingUbusEndpoint({
    bool actualUseHttps = false,
    String? message,
  }) => AuthResult(
    status: AuthStatus.missingUbusEndpoint,
    actualUseHttps: actualUseHttps,
    errorMessage:
        message ??
        'LuCI login succeeded, but no HTTP /ubus RPC endpoint was found. Install the "uhttpd-mod-ubus" package on the router.',
    failureCause: AuthFailureCause.missingUbusEndpoint,
  );

  factory AuthResult.unknownError(String message) =>
      AuthResult(status: AuthStatus.unknownError, errorMessage: message);

  bool get isSuccess => status == AuthStatus.success;
}

class SetPasswordRpcResponse {
  final bool isSuccess;
  final bool isRejected;
  final bool isNetworkError;
  final String? message;

  const SetPasswordRpcResponse.success()
    : isSuccess = true,
      isRejected = false,
      isNetworkError = false,
      message = null;

  const SetPasswordRpcResponse.rejected([this.message])
    : isSuccess = false,
      isRejected = true,
      isNetworkError = false;

  const SetPasswordRpcResponse.networkError([this.message])
    : isSuccess = false,
      isRejected = false,
      isNetworkError = true;
}

/// API service interface for LuCI RPC communication.
///
/// All RPC methods that return dynamic data follow the LuCI RPC response format:
/// [status, data] where:
/// - status: Integer (0 = success, non-zero = error)
/// - data: The actual response data (varies by method)
///
/// Example: [0, {"hostname": "router", "model": "TP-Link"}]
abstract class IApiService {
  Future<AuthResult> authenticate(
    String ipAddress,
    String username,
    String password,
    bool useHttps,
  );
  Future<String> login(
    String ipAddress,
    String username,
    String password,
    bool useHttps,
  );
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  });
  // Simplified call method for reviewer mode
  Future<dynamic> callSimple(
    String object,
    String method,
    Map<String, dynamic> params,
  );
  Future<bool> reboot(String ipAddress, String sysauth, bool useHttps);
  Future<Map<String, dynamic>?> fetchWireGuardPeers({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String interface,
  });
  Future<Map<String, Set<String>>> fetchAssociatedStations();
  Future<List<String>> fetchAssociatedStationsWithContext({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
    required String interface,
  });
  Future<Map<String, Set<String>>> fetchAllAssociatedWirelessMacsWithContext({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
  });
  Future<Map<String, List<Map<String, dynamic>>>>
  fetchAllAssociatedWirelessStationsWithDetailsContext({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
  });
  Future<Map<String, Map<String, dynamic>>> fetchHostHintsWithContext({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
  });
  Future<dynamic> uciSet(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String config,
    required String section,
    required Map<String, String> values,
  });
  Future<List<String>> fetchNetworkInterfaces({
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
  });
  Future<dynamic> uciCommit(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String config,
  });
  Future<dynamic> uciRevert(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String config,
  });
  Future<bool> uciApply(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    bool rollback = true,
    int timeout = 30,
  });
  Future<bool> uciConfirm(String ipAddress, String sysauth, bool useHttps);
  Future<SetPasswordRpcResponse> setRouterPassword(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    String username = 'root',
    required String newPassword,
  });
  Future<dynamic> systemExec(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String command,
  });
  bool execSucceeded(dynamic res);
  Future<bool> disconnectWirelessClient(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String macAddress,
    String? iface,
    int banTimeSeconds = 300,
  });
  Future<bool> setSsidEnabled(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String ifaceSection,
    required bool enabled,
  });
  Future<bool> toggleWirelessRadio(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String radioName,
    required bool enabled,
  });
  Future<bool> updateWirelessInterfaceConfig(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionName,
    required Map<String, String> values,
    List<String>? deleteOptions,
  });
  Future<bool> revertWirelessInterfaceConfig(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionName,
    required Map<String, String> priorValues,
  });
  Future<bool> updateWirelessRadioConfig(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionName,
    required Map<String, String> values,
    List<String>? deleteOptions,
  });
  Future<bool> revertWirelessRadioConfig(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionName,
    required Map<String, String> priorValues,
  });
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
  });
  Future<bool> deleteWirelessInterface(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionName,
  });
  Future<bool> updateInterfaceDhcpConfig(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String interface,
    required Map<String, dynamic> values,
  });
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
  });
  Future<bool> setWifiAccessControl(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required Map<String, List<String>> maclistByIface,
    required Map<String, String> macfilterByIface,
  });
  Future<bool> confirmWifiAccessControl(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );
  Future<bool> revertWifiAccessControl(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required Map<String, List<String>> maclistByIface,
    required Map<String, String> macfilterByIface,
  });
  Future<bool> autoFixPermissions(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );
  Future<bool> manageServiceAction(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String serviceName,
    required String action,
  });
  Future<bool> pauseClientInternet(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String macAddress,
    required bool pause,
  });
  Future<bool> addFirewallPortForward(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required FirewallPortForwarding portForward,
  });
  Future<bool> updateFirewallPortForward(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required FirewallPortForwarding portForward,
  });
  Future<bool> deleteFirewallPortForward(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionKey,
  });
  Future<bool> addFirewallCustomRule(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required FirewallCustomRule rule,
  });
  Future<bool> updateFirewallCustomRule(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required FirewallCustomRule rule,
  });
  Future<bool> deleteFirewallCustomRule(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionKey,
  });
  Future<bool> reorderFirewallCustomRules(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String targetSectionKey,
    required String siblingSectionKey,
    required List<String> expectedRuleOrder,
  });
  Future<bool> applyPerDeviceNetworkAccessPolicy(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required NetworkAccessPolicy policy,
    required RouterCapabilities capabilities,
  });
  Future<bool> applyClientSpeedLimits(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required List<ClientSpeedLimit> limits,
    required RouterCapabilities capabilities,
  });

  /// Detailed version of [applyClientSpeedLimits] that returns a structured
  /// [RpcResult] with the script output and exit code.
  ///
  /// The [applyClientSpeedLimits] override delegates to this for backward
  /// compatibility. The result's [RpcResult.isSuccess] indicates whether the
  /// full write-chmod-apply pipeline succeeded; [RpcResult.errorMessage]
  /// carries structured `YALA_QOS_ERR:` markers when the script itself fails.
  Future<RpcResult<String>> applyClientSpeedLimitsDetailed(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required List<ClientSpeedLimit> limits,
    required RouterCapabilities capabilities,
  });

  /// Probes the router for bandwidth throttling prerequisites concurrently:
  /// 1. Shell probe (`tc`, `nft`, `sch_htb`, `cls_u32`, `act_police` via `file.exec`).
  /// 2. UCI firewall read to detect `flow_offloading` / `flow_offloading_hw`.
  ///
  /// Returns [BandwidthThrottlingPrerequisites.failed] when the RPC probe itself
  /// fails so that UI does not show spurious package-install prompts on transient
  /// network blips.
  Future<BandwidthThrottlingPrerequisites>
  checkBandwidthThrottlingPrerequisites(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  /// Read-only runtime probe for hardware/software flow offloading support
  /// (`luci.getFeatures`, MediaTek PPE debugfs, `wed_enable`, active `fw4`
  /// flowtable flags, and residual PPE-bound entries).
  Future<FlowOffloadingRuntimeProbe> probeFlowOffloadingRuntime(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );
  Future<Set<int>> discoverManagementPorts(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );
  Future<bool> banWirelessClient(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String macAddress,
    String? iface,
    int banTimeSeconds = 300,
  });
  Future<bool> unbanWirelessClient(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String macAddress,
  });
  Future<Map<String, List<Map<String, dynamic>>>>
  fetchRestrictedAndBannedClientsLive(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );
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
  });
  Future<bool> deleteStaticLease(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String macAddress,
    String? targetIp,
    String? hostname,
    String? duid,
  });
  Future<bool> refreshClientConnection(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String macAddress,
  });
  Future<int> deleteUnusedDhcpLeases(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required List<String> macsToFlush,
  });
  Future<Map<String, String?>> fetchPublicIps(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );
  Future<bool> forceRefreshDhcpLeases(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );
  Future<bool> saveCronJobs(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required List<String> cronLines,
  });
  Future<bool> saveDdnsInstance(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required DdnsInstance instance,
  });
  Future<bool> deleteDdnsInstance(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String instanceName,
  });
  Future<DdnsValidationResult> testDdnsConfiguration(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required DdnsInstance instance,
  });
  Future<bool> toggleGlobalDdns(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required bool enable,
  });
  Future<bool> saveSqmQueue(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required SqmQueue queue,
  });
  Future<bool> deleteSqmQueue(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String sectionName,
  });
  Future<bool> toggleSqmService(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required bool enable,
  });

  /// Fetches hardware-supported encryptions and ciphers from iwinfo for a wireless device
  Future<Map<String, List<Map<String, String>>>>
  fetchWirelessHardwareCapabilities({
    required String sectionName,
    String? radioName,
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
  });

  /// Fetches physical radio hardware capabilities (countrylist, freqlist, htmodelist, txpowerlist) from iwinfo for a wireless radio
  Future<Map<String, dynamic>> fetchWirelessRadioCapabilities({
    required String radioName,
    required String ipAddress,
    required String sysauth,
    required bool useHttps,
  });

  Future<int> migrateAnonymousWirelessSections(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  Future<bool> applyParentalProfileDns(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String profileId,
    required List<String> macAddresses,
    required List<String>? dnsServers,
  });

  Future<List<ParentalProfile>?> fetchParentalProfiles(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  Future<bool> saveParentalProfile(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required ParentalProfile profile,
  });

  Future<bool> deleteParentalProfile(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String profileId,
  });

  /// Installs the native lightweight OpenWrt temperature RPC handler and ACL rule
  Future<bool> installNativeTemperatureHandler(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  /// Executes ping command on router via rpcd file.exec
  Future<PingResult> executePing(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String target,
    int count = 3,
    int timeoutSec = 2,
    bool isIpv6 = false,
  });

  /// Executes traceroute on router via rpcd file.exec
  Future<TracerouteResult> executeTraceroute(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String target,
    int maxHops = 15,
    int timeoutSec = 1,
    bool isIpv6 = false,
  });

  /// Executes DNS resolution check via rpcd file.exec (nslookup)
  Future<DnsLookupResult> executeDnsLookup(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String host,
    String? server,
  });

  /// Tests router WAN internet reachability (gateway, public DNS, and DNS lookup)
  Future<InternetReachability> testInternetReachability(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  /// Fetches the kernel routing table via ip -4 route
  Future<List<RouteEntry>> fetchRoutingTable(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  /// Fetches the ARP neighbor table via ip -4 neigh
  Future<List<NeighborEntry>> fetchNeighborTable(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  /// Fetches conntrack table count and max
  Future<ConntrackInfo?> fetchConntrackInfo(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  /// Fetches parsed connection-tracking 5-tuple flow entries from
  /// `/proc/net/nf_conntrack` (or `/proc/net/ip_conntrack` / CGI fallback).
  ///
  /// Returns `null` if conntrack is unreadable or unsupported on the router.
  Future<List<ConntrackFlow>?> fetchConntrackFlows(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  /// Generates a full diagnostic report bundle
  Future<DiagnosticReport> generateFullDiagnosticReport(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  /// Flushes DNS resolver cache (dnsmasq / unbound / smartdns) and reloads local hosts
  Future<FlushDnsResult> flushDns(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  /// Reloads the dnsmasq service (DHCP & DNS) to apply configuration changes and refresh service state.
  Future<DnsmasqServiceResult> reloadDnsmasq(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  /// Fetches system log entries (logread / syslog) from the router.
  Future<LogFetchResult> fetchSyslog(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    int lines = 200,
  });

  /// Fetches kernel log entries (dmesg ring buffer) from the router.
  Future<LogFetchResult> fetchKernelLog(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    int lines = 200,
  });

  /// Executes a system command directly via LuCI's streaming CGI endpoint (/cgi-bin/cgi-exec)
  /// without rpcd's 256KB buffer ceiling (RPC_FILE_MAX_SIZE).
  Future<String?> execDirectCgi(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String command,
    List<String>? params,
    int stderr = 0,
  });

  /// Fetches native time-series traffic stats from LuCI's luci-bwc daemon
  /// mode: 'interface' (with device e.g. 'eth0', 'br-lan') or 'wireless' (with device e.g. 'phy0-ap0')
  Future<List<RealtimeTrafficPoint>> fetchRealtimeStats(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String mode,
    String? device,
  });

  /// Checks if nlbwmon (Netlink Bandwidth Monitor) is installed and available
  Future<bool> checkNlbwmonInstalled(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  /// Fetches persistent per-client traffic accounting from nlbwmon
  Future<NlbwmonReport?> fetchNlbwmonData(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    String groupBy = 'mac',
    String? period,
  });

  /// Fetches list of available historical database periods from nlbwmon
  Future<List<String>> fetchNlbwmonPeriods(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  /// Sets the router system hostname in UCI (/etc/config/system) and applies changes.
  Future<bool> setRouterHostname(
    String ipAddress,
    String sysauth,
    bool useHttps,
    String newHostname,
  );

  /// Retrieves the list of globally blocked domains in dnsmasq via UCI (`dhcp.@dnsmasq[*].address`).
  Future<List<String>> getDnsmasqBlockedDomains(
    String ipAddress,
    String sysauth,
    bool useHttps,
  );

  /// Adds a domain to the global blocked list in dnsmasq via UCI (`dhcp.@dnsmasq.address`).
  ///
  /// Uses server-side rollback (`uciApply(rollback: true, timeout: 30)`), authenticated reachability
  /// verification (`uci.get`), and `uciConfirm()`.
  Future<bool> addDnsmasqBlockedDomain(
    String ipAddress,
    String sysauth,
    bool useHttps,
    String domain,
  );

  /// Removes a domain from the global blocked list in dnsmasq via UCI (`dhcp.@dnsmasq.address`).
  ///
  /// Uses server-side rollback (`uciApply(rollback: true, timeout: 30)`), authenticated reachability
  /// verification (`uci.get`), and `uciConfirm()`.
  Future<bool> removeDnsmasqBlockedDomain(
    String ipAddress,
    String sysauth,
    bool useHttps,
    String domain,
  );
}
