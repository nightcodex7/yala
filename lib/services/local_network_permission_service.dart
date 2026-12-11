// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:yet_another_luci_app/services/network_config_service.dart';
import 'package:yet_another_luci_app/utils/app_lifecycle_coordinator.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';
import 'package:yet_another_luci_app/utils/ssh_target_helper.dart';
import 'package:yet_another_luci_app/widgets/local_network_permission_dialog.dart';

/// Explicit permission contract between the Android native bridge and Dart.
enum LocalNetworkPermissionStatus {
  /// Non-Android host, web, or Android device/target < API 37 where LAN access is implicit.
  notRequired,

  /// Runtime permission `ACCESS_LOCAL_NETWORK` is currently granted.
  granted,

  /// Permission is denied, and the OS can still present or retry the prompt.
  deniedRetryable,

  /// Permission is denied and requires user intervention in App Settings.
  deniedSettingsRequired,

  /// Active prompt was interrupted or torn down before completion.
  cancelled,

  /// Native bridge returned null, malformed data, MissingPluginException, or PlatformException.
  bridgeError,
}

/// Structured native/service outcome for an Android Local Network permission query or request.
@immutable
class LocalNetworkPermissionOutcome {
  final LocalNetworkPermissionStatus status;
  final bool shouldShowRationale;
  final bool hasRequestedBefore;
  final int? apiLevel;
  final int? targetSdk;
  final String? detail;

  const LocalNetworkPermissionOutcome({
    required this.status,
    this.shouldShowRationale = false,
    this.hasRequestedBefore = false,
    this.apiLevel,
    this.targetSdk,
    this.detail,
  });

  bool get isAllowed =>
      status == LocalNetworkPermissionStatus.notRequired ||
      status == LocalNetworkPermissionStatus.granted;

  bool get requiresSettings =>
      status == LocalNetworkPermissionStatus.deniedSettingsRequired;

  bool get isBridgeError => status == LocalNetworkPermissionStatus.bridgeError;

  bool get isDenied =>
      status == LocalNetworkPermissionStatus.deniedRetryable ||
      status == LocalNetworkPermissionStatus.deniedSettingsRequired ||
      status == LocalNetworkPermissionStatus.cancelled;

  factory LocalNetworkPermissionOutcome.fromPlatformMap(
    Map<Object?, Object?> raw,
  ) {
    final statusName = raw['status']?.toString();
    if (statusName == null || statusName.isEmpty) {
      return const LocalNetworkPermissionOutcome(
        status: LocalNetworkPermissionStatus.bridgeError,
        detail: 'Missing status in native permission response.',
      );
    }
    final status = switch (statusName) {
      'notRequired' => LocalNetworkPermissionStatus.notRequired,
      'granted' => LocalNetworkPermissionStatus.granted,
      'deniedRetryable' => LocalNetworkPermissionStatus.deniedRetryable,
      'deniedSettingsRequired' =>
        LocalNetworkPermissionStatus.deniedSettingsRequired,
      'cancelled' => LocalNetworkPermissionStatus.cancelled,
      'bridgeError' => LocalNetworkPermissionStatus.bridgeError,
      _ => LocalNetworkPermissionStatus.bridgeError,
    };
    final apiRaw = raw['apiLevel'];
    final targetRaw = raw['targetSdk'];
    return LocalNetworkPermissionOutcome(
      status: status,
      shouldShowRationale: raw['shouldShowRationale'] == true,
      hasRequestedBefore: raw['hasRequestedBefore'] == true,
      apiLevel: apiRaw is int ? apiRaw : int.tryParse(apiRaw?.toString() ?? ''),
      targetSdk: targetRaw is int
          ? targetRaw
          : int.tryParse(targetRaw?.toString() ?? ''),
      detail: raw['message']?.toString() ?? raw['detail']?.toString(),
    );
  }
}

/// Destination classification indicating whether connecting to a target host requires LAN permission.
enum LocalNetworkRouteRequirement {
  /// Public host, public IP, loopback, or confirmed VPN/Tailscale tunnel traffic.
  notRequiredPublic,

  /// Confirmed physical LAN subnet, link-local, ULA, or mDNS destination.
  requiredLocal,

  /// VPN active or split-DNS hostname whose underlying path cannot be proven purely LAN upfront.
  indeterminateRouteOrVpn,
}

@immutable
class LocalNetworkRouteDecision {
  final LocalNetworkRouteRequirement requirement;
  final String normalizedHost;
  final bool isLocalOrPrivateHost;
  final bool isVpnActive;
  final String reason;

  const LocalNetworkRouteDecision({
    required this.requirement,
    required this.normalizedHost,
    required this.isLocalOrPrivateHost,
    required this.isVpnActive,
    required this.reason,
  });

  bool get shouldPreflightPermission =>
      requirement == LocalNetworkRouteRequirement.requiredLocal;

  bool get allowsUncertainAttempt =>
      requirement != LocalNetworkRouteRequirement.requiredLocal;
}

@immutable
class LocalNetworkTargetAccessResult {
  final bool isAllowed;
  final LocalNetworkRouteDecision routeDecision;
  final LocalNetworkPermissionOutcome permissionOutcome;

  const LocalNetworkTargetAccessResult({
    required this.isAllowed,
    required this.routeDecision,
    required this.permissionOutcome,
  });
}

/// Structured target-path diagnosis returned after an unsuccessful connection.
enum LocalNetworkDiagnosticStatus {
  allowed,
  denied,
  permissionDenied,
  connectionRefused,
  timeout,
  vpnRoutingFailure,
  hostUnreachable,
  cancelled,
  unknown,
}

/// Combined OS connection path and interface state diagnosis.
class LocalNetworkDiagnosticResult {
  final LocalNetworkDiagnosticStatus status;
  final bool isVpnActive;
  final bool isCellularActive;
  final int? posixErrno;
  final String? unsatisfiedReason;
  final String? detail;

  const LocalNetworkDiagnosticResult({
    required this.status,
    this.isVpnActive = false,
    this.isCellularActive = false,
    this.posixErrno,
    this.unsatisfiedReason,
    this.detail,
  });

  bool get isConfirmedDenial => status == LocalNetworkDiagnosticStatus.denied;
}

/// Service for checking and requesting Android 17+ (`API 37+` when `targetSdk >= 37`)
/// Local Network Permission (`ACCESS_LOCAL_NETWORK`) and diagnosing iOS Local Network
/// privacy / path failures in full compliance with Apple TN3179 and Google Play
/// Restricted Permissions policy.
class LocalNetworkPermissionService {
  static const MethodChannel _channel = MethodChannel(
    'com.nightcode.luci/local_network_permission',
  );

  @visibleForTesting
  static Future<bool> Function()? isGrantedOverrideForTesting;

  @visibleForTesting
  static Future<LocalNetworkPermissionOutcome> Function()?
  checkPermissionOverrideForTesting;

  @visibleForTesting
  static Future<LocalNetworkPermissionOutcome> Function()?
  requestPermissionOverrideForTesting;

  @visibleForTesting
  static Future<bool?> Function({
    required bool isPermanentlyDenied,
    required bool isRetryableDenial,
  })?
  promptRationaleOverrideForTesting;

  @visibleForTesting
  static bool? forceAndroidPlatformForTesting;

  @visibleForTesting
  static Future<bool> Function()? openAppSettingsOverrideForTesting;

  static int _probeSeq = 0;

  @visibleForTesting
  static bool simulateIosChannelForTesting = false;

  @visibleForTesting
  static Future<LocalNetworkDiagnosticResult> Function(
    String host,
    int port, {
    bool isFirstForegroundAttempt,
  })?
  diagnoseTargetOverrideForTesting;

  static Future<T> _raceWithDiagnosticCancel<T>(
    Future<T> future, {
    required T Function() onCancelValue,
    bool Function()? isCancelled,
    Listenable? cancelSignal,
    VoidCallback? onAbort,
  }) async {
    if (isCancelled == null && cancelSignal == null) {
      return await future;
    }
    if (isCancelled?.call() ?? false) {
      onAbort?.call();
      return onCancelValue();
    }

    final abortCompleter = Completer<T>();
    Timer? pollTimer;
    VoidCallback? signalListener;

    void triggerCancel() {
      if (abortCompleter.isCompleted) return;
      onAbort?.call();
      abortCompleter.complete(onCancelValue());
    }

    if (cancelSignal != null) {
      signalListener = triggerCancel;
      cancelSignal.addListener(signalListener);
    }
    if (isCancelled != null) {
      pollTimer = Timer.periodic(const Duration(milliseconds: 25), (_) {
        if (isCancelled()) {
          triggerCancel();
        }
      });
    }

    unawaited(future.then<void>((_) {}, onError: (_) {}));
    try {
      return await Future.any<T>([future, abortCompleter.future]);
    } finally {
      pollTimer?.cancel();
      if (signalListener != null) {
        cancelSignal?.removeListener(signalListener);
      }
    }
  }

  static bool _confirmedLocalNetworkDeniedThisSession = false;
  static bool _consumedFirstForegroundRecovery = false;

  static bool get isLocalNetworkDeniedThisSession =>
      _confirmedLocalNetworkDeniedThisSession;

  static bool get canAttemptFirstForegroundRecovery =>
      !_consumedFirstForegroundRecovery &&
      !_confirmedLocalNetworkDeniedThisSession;

  /// Records that first-run recovery was attempted for this denial episode.
  static void markFirstForegroundRecoveryConsumed() {
    _consumedFirstForegroundRecovery = true;
  }

  /// Clears transient session denial cache on app resume (e.g., returning from OS Settings)
  /// or after a successful connection.
  static void notifyAppResumed() {
    _confirmedLocalNetworkDeniedThisSession = false;
  }

  /// Marks confirmed recovery when a connection succeeds.
  static void notifyConnectionSucceeded() {
    _confirmedLocalNetworkDeniedThisSession = false;
    _consumedFirstForegroundRecovery = false;
  }

  @visibleForTesting
  static void resetDiagnosticsForTesting() {
    isGrantedOverrideForTesting = null;
    checkPermissionOverrideForTesting = null;
    requestPermissionOverrideForTesting = null;
    promptRationaleOverrideForTesting = null;
    forceAndroidPlatformForTesting = null;
    openAppSettingsOverrideForTesting = null;
    diagnoseTargetOverrideForTesting = null;
    simulateIosChannelForTesting = false;
    _confirmedLocalNetworkDeniedThisSession = false;
    _consumedFirstForegroundRecovery = false;
  }

  /// Whether the active runtime should be treated as Android (respects [forceAndroidPlatformForTesting]).
  static bool get isAndroidRuntime => _isAndroidRuntime;

  static bool get _isAndroidRuntime {
    final forced = forceAndroidPlatformForTesting;
    if (forced != null) return forced;
    return !kIsWeb && Platform.isAndroid;
  }

  static bool _isLoopbackHost(String cleanHost) {
    if (cleanHost == 'localhost' || cleanHost == '::1') return true;
    final parsed = InternetAddress.tryParse(cleanHost);
    if (parsed != null && parsed.isLoopback) return true;
    final parts = cleanHost.split('.');
    if (parts.length == 4 && int.tryParse(parts[0]) == 127) {
      return true;
    }
    return false;
  }

  static bool _isRfc6598CgnatIpv4(String cleanHost) {
    final parts = cleanHost.split('.');
    if (parts.length != 4) return false;
    final o0 = int.tryParse(parts[0]);
    final o1 = int.tryParse(parts[1]);
    return o0 == 100 && o1 != null && o1 >= 64 && o1 <= 127;
  }

  static bool _sameIpv4Subnet(
    String hostIp,
    String localIp,
    int? prefixLength,
  ) {
    final pLen =
        (prefixLength == null || prefixLength <= 0 || prefixLength >= 32)
        ? 24
        : prefixLength;
    final a = _ipv4ToInt(hostIp);
    final b = _ipv4ToInt(localIp);
    if (a == null || b == null) return false;
    final mask = pLen == 0 ? 0 : (0xFFFFFFFF << (32 - pLen)) & 0xFFFFFFFF;
    return (a & mask) == (b & mask);
  }

  static int? _ipv4ToInt(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return null;
    var val = 0;
    for (final p in parts) {
      final o = int.tryParse(p);
      if (o == null || o < 0 || o > 255) return null;
      val = (val << 8) | o;
    }
    return val;
  }

  /// Classifies whether [host] requires local network permission given current [lanInfo].
  static LocalNetworkRouteDecision evaluateDestinationRoute({
    required String host,
    LanInfoSnapshot? lanInfo,
  }) {
    final cleanHost = HttpClientManager.normalizeHost(
      SshTargetHelper.extractHost(host),
    ).toLowerCase();
    final isVpnActive = lanInfo?.isVpnActive == true;

    if (cleanHost.isEmpty) {
      return LocalNetworkRouteDecision(
        requirement: LocalNetworkRouteRequirement.indeterminateRouteOrVpn,
        normalizedHost: cleanHost,
        isLocalOrPrivateHost: false,
        isVpnActive: isVpnActive,
        reason: 'empty_host',
      );
    }

    if (_isLoopbackHost(cleanHost)) {
      return LocalNetworkRouteDecision(
        requirement: LocalNetworkRouteRequirement.notRequiredPublic,
        normalizedHost: cleanHost,
        isLocalOrPrivateHost: true,
        isVpnActive: isVpnActive,
        reason: 'loopback',
      );
    }

    // RFC 6598 (100.64.0.0/10, commonly Tailscale CGNAT): keep TLS private semantics intact,
    // but treat as tunnel/VPN rather than requiring physical LAN permission upfront.
    if (_isRfc6598CgnatIpv4(cleanHost)) {
      return LocalNetworkRouteDecision(
        requirement: isVpnActive
            ? LocalNetworkRouteRequirement.notRequiredPublic
            : LocalNetworkRouteRequirement.indeterminateRouteOrVpn,
        normalizedHost: cleanHost,
        isLocalOrPrivateHost: true,
        isVpnActive: isVpnActive,
        reason: 'cgnat_tailscale_range',
      );
    }

    // Link-local .local mDNS is always LAN-scoped.
    if (cleanHost.endsWith('.local')) {
      return LocalNetworkRouteDecision(
        requirement: LocalNetworkRouteRequirement.requiredLocal,
        normalizedHost: cleanHost,
        isLocalOrPrivateHost: true,
        isVpnActive: isVpnActive,
        reason: 'mdns_local_domain',
      );
    }

    final isPrivateOrLocal = HttpClientManager.isLocalOrPrivateHost(cleanHost);
    final isSingleLabelHost =
        !cleanHost.contains('.') && InternetAddress.tryParse(cleanHost) == null;

    if (isPrivateOrLocal || isSingleLabelHost) {
      if (!isVpnActive) {
        return LocalNetworkRouteDecision(
          requirement: LocalNetworkRouteRequirement.requiredLocal,
          normalizedHost: cleanHost,
          isLocalOrPrivateHost: isPrivateOrLocal,
          isVpnActive: false,
          reason: 'direct_private_lan',
        );
      }
      // VPN active: prove physical LAN adjacency before pre-gating; otherwise let VPN route attempt.
      final matchesActiveGateway =
          lanInfo?.gatewayIp != null && lanInfo!.gatewayIp == cleanHost;
      final matchesActiveSubnet =
          lanInfo?.localIp != null &&
          _sameIpv4Subnet(cleanHost, lanInfo!.localIp!, lanInfo.prefixLength);
      if (matchesActiveGateway || matchesActiveSubnet) {
        return LocalNetworkRouteDecision(
          requirement: LocalNetworkRouteRequirement.requiredLocal,
          normalizedHost: cleanHost,
          isLocalOrPrivateHost: isPrivateOrLocal,
          isVpnActive: true,
          reason: 'vpn_active_matches_physical_lan_subnet',
        );
      }
      return LocalNetworkRouteDecision(
        requirement: LocalNetworkRouteRequirement.indeterminateRouteOrVpn,
        normalizedHost: cleanHost,
        isLocalOrPrivateHost: isPrivateOrLocal,
        isVpnActive: true,
        reason: 'vpn_active_ambiguous_private_or_split_dns',
      );
    }

    return LocalNetworkRouteDecision(
      requirement: LocalNetworkRouteRequirement.notRequiredPublic,
      normalizedHost: cleanHost,
      isLocalOrPrivateHost: false,
      isVpnActive: isVpnActive,
      reason: 'public_endpoint',
    );
  }

  /// Resolves destination route using native interface metadata when [lanInfo] is omitted.
  static Future<LocalNetworkRouteDecision> resolveDestinationRoute({
    required String host,
    LanInfoSnapshot? lanInfo,
  }) async {
    final snapshot = lanInfo ?? await NetworkConfigService.getActiveLanInfo();
    return evaluateDestinationRoute(host: host, lanInfo: snapshot);
  }

  /// Inspects Android Local Network permission state without prompting.
  ///
  /// On non-Android hosts (including Linux host unit tests) and web, returns
  /// [LocalNetworkPermissionStatus.notRequired] without invoking the platform channel.
  static Future<LocalNetworkPermissionOutcome> checkPermissionDetailed() async {
    final detailedOverride = checkPermissionOverrideForTesting;
    if (detailedOverride != null) {
      try {
        return await detailedOverride();
      } catch (e) {
        return LocalNetworkPermissionOutcome(
          status: LocalNetworkPermissionStatus.bridgeError,
          detail: '$e',
        );
      }
    }

    final legacyOverride = isGrantedOverrideForTesting;
    if (legacyOverride != null) {
      try {
        final allowed = await legacyOverride();
        return LocalNetworkPermissionOutcome(
          status: allowed
              ? LocalNetworkPermissionStatus.granted
              : LocalNetworkPermissionStatus.deniedRetryable,
        );
      } catch (e) {
        return LocalNetworkPermissionOutcome(
          status: LocalNetworkPermissionStatus.bridgeError,
          detail: '$e',
        );
      }
    }

    if (!_isAndroidRuntime) {
      return const LocalNetworkPermissionOutcome(
        status: LocalNetworkPermissionStatus.notRequired,
      );
    }

    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'getLocalNetworkPermissionState',
      );
      if (raw is Map<Object?, Object?>) {
        return LocalNetworkPermissionOutcome.fromPlatformMap(raw);
      }
      if (raw is bool) {
        return LocalNetworkPermissionOutcome(
          status: raw
              ? LocalNetworkPermissionStatus.granted
              : LocalNetworkPermissionStatus.deniedRetryable,
        );
      }
      return const LocalNetworkPermissionOutcome(
        status: LocalNetworkPermissionStatus.bridgeError,
        detail: 'Null or unrecognized permission payload from Android bridge.',
      );
    } on PlatformException catch (e) {
      debugPrint('Error querying local network permission state: $e');
      return LocalNetworkPermissionOutcome(
        status: LocalNetworkPermissionStatus.bridgeError,
        detail: e.message ?? e.code,
      );
    } on MissingPluginException catch (e) {
      debugPrint('Missing Android local network permission plugin: $e');
      return const LocalNetworkPermissionOutcome(
        status: LocalNetworkPermissionStatus.bridgeError,
        detail: 'Missing Android local network permission plugin.',
      );
    }
  }

  /// Checks whether local network permission (`ACCESS_LOCAL_NETWORK`) is currently allowed.
  /// Returns `true` on non-Android platforms or when enforcement does not apply.
  static Future<bool> isGranted() async {
    final outcome = await checkPermissionDetailed();
    return outcome.isAllowed;
  }

  /// Requests Android Local Network permission (`ACCESS_LOCAL_NETWORK`) with typed status.
  static Future<LocalNetworkPermissionOutcome>
  requestPermissionDetailed() async {
    final detailedOverride = requestPermissionOverrideForTesting;
    if (detailedOverride != null) {
      try {
        return await detailedOverride();
      } catch (e) {
        return LocalNetworkPermissionOutcome(
          status: LocalNetworkPermissionStatus.bridgeError,
          detail: '$e',
        );
      }
    }

    if (!_isAndroidRuntime) {
      return const LocalNetworkPermissionOutcome(
        status: LocalNetworkPermissionStatus.notRequired,
      );
    }

    try {
      final raw = await AppLifecycleCoordinator.runWithTransientUi(
        TransientSystemUiKind.localNetworkPrompt,
        () => _channel.invokeMethod<dynamic>(
          'requestLocalNetworkPermissionDetailed',
        ),
      );
      if (raw is Map<Object?, Object?>) {
        final parsed = LocalNetworkPermissionOutcome.fromPlatformMap(raw);
        if (parsed.isAllowed) {
          notifyConnectionSucceeded();
        } else if (parsed.isDenied) {
          _confirmedLocalNetworkDeniedThisSession = true;
        }
        return parsed;
      }
      if (raw is bool) {
        return LocalNetworkPermissionOutcome(
          status: raw
              ? LocalNetworkPermissionStatus.granted
              : LocalNetworkPermissionStatus.deniedRetryable,
        );
      }
      return const LocalNetworkPermissionOutcome(
        status: LocalNetworkPermissionStatus.bridgeError,
        detail: 'Null or unrecognized request payload from Android bridge.',
      );
    } on PlatformException catch (e) {
      debugPrint('Error requesting local network permission: $e');
      return LocalNetworkPermissionOutcome(
        status: LocalNetworkPermissionStatus.bridgeError,
        detail: e.message ?? e.code,
      );
    } on MissingPluginException {
      return const LocalNetworkPermissionOutcome(
        status: LocalNetworkPermissionStatus.bridgeError,
        detail: 'Missing Android local network permission plugin.',
      );
    }
  }

  /// Legacy boolean wrapper returning `true` when granted or not required.
  /// On Android bridge failure returns `false` rather than silently succeeding.
  static Future<bool> requestPermission() async {
    final outcome = await requestPermissionDetailed();
    return outcome.isAllowed;
  }

  /// Opens the host OS application settings screen so the user can re-enable permissions.
  static Future<bool> openAppSettings() async {
    final override = openAppSettingsOverrideForTesting;
    if (override != null) {
      return await override();
    }
    if (kIsWeb) return false;
    if (_isAndroidRuntime) {
      try {
        final bool? result = await _channel.invokeMethod<bool>(
          'openAppSettings',
        );
        return result ?? false;
      } on PlatformException catch (e) {
        debugPrint('Error opening app settings: $e');
        return false;
      } on MissingPluginException {
        return false;
      }
    } else if (Platform.isIOS) {
      try {
        final bool? opened = await _channel.invokeMethod<bool>(
          'openAppSettings',
        );
        if (opened == true) return true;
      } catch (_) {}
      try {
        final uri = Uri.parse('app-settings:');
        if (await canLaunchUrl(uri)) {
          return await launchUrl(uri);
        }
      } catch (_) {}
    }
    return false;
  }

  /// Diagnoses why a connection to [host]:[port] failed without issuing extra
  /// probes on successful SSH attempts. Uses iOS `NWConnection` `.ready` /
  /// `.failed` and `unsatisfiedReason == .localNetworkDenied` when available,
  /// honoring cancellation and caller deadline budgets cleanly.
  static Future<LocalNetworkDiagnosticResult> diagnoseTargetFailure({
    required String host,
    required int port,
    bool isFirstForegroundAttempt = false,
    Duration? timeoutOverride,
    bool Function()? isCancelled,
    Listenable? cancelSignal,
  }) async {
    if (isCancelled?.call() ?? false) {
      return const LocalNetworkDiagnosticResult(
        status: LocalNetworkDiagnosticStatus.cancelled,
      );
    }

    final cleanHost = SshTargetHelper.extractHost(host);
    final override = diagnoseTargetOverrideForTesting;
    if (override != null) {
      final result =
          await _raceWithDiagnosticCancel<LocalNetworkDiagnosticResult>(
            override(
              cleanHost,
              port,
              isFirstForegroundAttempt: isFirstForegroundAttempt,
            ),
            onCancelValue: () => const LocalNetworkDiagnosticResult(
              status: LocalNetworkDiagnosticStatus.cancelled,
            ),
            isCancelled: isCancelled,
            cancelSignal: cancelSignal,
          );
      if (result.status == LocalNetworkDiagnosticStatus.denied) {
        _confirmedLocalNetworkDeniedThisSession = true;
      } else if (result.status == LocalNetworkDiagnosticStatus.allowed) {
        notifyConnectionSucceeded();
      }
      return result;
    }

    if (kIsWeb || cleanHost.isEmpty) {
      return const LocalNetworkDiagnosticResult(
        status: LocalNetworkDiagnosticStatus.unknown,
      );
    }

    if (_isAndroidRuntime) {
      final lanInfo = await NetworkConfigService.getActiveLanInfo();
      final route = evaluateDestinationRoute(host: cleanHost, lanInfo: lanInfo);
      if (route.shouldPreflightPermission) {
        final outcome = await checkPermissionDetailed();
        if (outcome.isDenied) {
          _confirmedLocalNetworkDeniedThisSession = true;
          return LocalNetworkDiagnosticResult(
            status: LocalNetworkDiagnosticStatus.denied,
            isVpnActive: lanInfo?.isVpnActive ?? false,
            isCellularActive: lanInfo?.isCellularActive ?? false,
            unsatisfiedReason: 'androidLocalNetworkDenied',
            detail: outcome.detail,
          );
        }
        if (outcome.isBridgeError) {
          return LocalNetworkDiagnosticResult(
            status: LocalNetworkDiagnosticStatus.unknown,
            isVpnActive: lanInfo?.isVpnActive ?? false,
            isCellularActive: lanInfo?.isCellularActive ?? false,
            detail: outcome.detail,
          );
        }
      }
      if (lanInfo != null &&
          lanInfo.isVpnActive &&
          route.requirement != LocalNetworkRouteRequirement.requiredLocal) {
        return LocalNetworkDiagnosticResult(
          status: LocalNetworkDiagnosticStatus.vpnRoutingFailure,
          isVpnActive: true,
          isCellularActive: lanInfo.isCellularActive,
        );
      }
      return LocalNetworkDiagnosticResult(
        status: LocalNetworkDiagnosticStatus.unknown,
        isVpnActive: lanInfo?.isVpnActive ?? false,
        isCellularActive: lanInfo?.isCellularActive ?? false,
      );
    }

    if (!Platform.isIOS && !simulateIosChannelForTesting) {
      return const LocalNetworkDiagnosticResult(
        status: LocalNetworkDiagnosticStatus.unknown,
      );
    }

    final defaultMs =
        isFirstForegroundAttempt && !_confirmedLocalNetworkDeniedThisSession
        ? 1400
        : 300;
    final requestedMs = timeoutOverride?.inMilliseconds ?? defaultMs;
    if (requestedMs <= 0) {
      return const LocalNetworkDiagnosticResult(
        status: LocalNetworkDiagnosticStatus.unknown,
      );
    }
    final timeoutMs = requestedMs.clamp(150, 3000);
    final probeId = 'ln_${++_probeSeq}';

    try {
      final raw = await AppLifecycleCoordinator.runWithTransientUi(
        TransientSystemUiKind.localNetworkPrompt,
        () => _raceWithDiagnosticCancel<dynamic>(
          _channel
              .invokeMethod<dynamic>(
                'diagnoseLocalNetworkAccess',
                <String, Object>{
                  'probeId': probeId,
                  'host': cleanHost,
                  'port': port,
                  'timeoutMs': timeoutMs,
                },
              )
              .timeout(Duration(milliseconds: timeoutMs + 500)),
          onCancelValue: () => const <String, Object>{
            'status': 'cancelled',
            'cancelled': true,
          },
          isCancelled: isCancelled,
          cancelSignal: cancelSignal,
          onAbort: () {
            unawaited(
              _channel
                  .invokeMethod<void>(
                    'cancelLocalNetworkDiagnostic',
                    <String, Object>{'probeId': probeId},
                  )
                  .catchError((_) {}),
            );
          },
        ),
      );
      if (raw is Map<Object?, Object?>) {
        final parsed = _parseNativeDiagnosticMap(raw);
        if (parsed.status == LocalNetworkDiagnosticStatus.denied) {
          _confirmedLocalNetworkDeniedThisSession = true;
        } else if (parsed.status == LocalNetworkDiagnosticStatus.allowed) {
          notifyConnectionSucceeded();
        }
        return parsed;
      }
    } catch (e) {
      debugPrint('Error diagnosing iOS local network path: $e');
    }

    final lanInfo = await NetworkConfigService.getActiveLanInfo();
    return LocalNetworkDiagnosticResult(
      status: LocalNetworkDiagnosticStatus.unknown,
      isVpnActive: lanInfo?.isVpnActive ?? false,
      isCellularActive: lanInfo?.isCellularActive ?? false,
    );
  }

  @visibleForTesting
  static LocalNetworkDiagnosticResult parseNativeDiagnosticMapForTesting(
    Map<Object?, Object?> raw,
  ) => _parseNativeDiagnosticMap(raw);

  static LocalNetworkDiagnosticResult _parseNativeDiagnosticMap(
    Map<Object?, Object?> raw,
  ) {
    final rawErrno = raw['posixErrno'];
    final posixErrno = rawErrno is int
        ? rawErrno
        : int.tryParse(rawErrno?.toString() ?? '');
    final unsatisfiedReason = raw['unsatisfiedReason']?.toString();
    final isCancelledFlag = raw['cancelled'] == true;
    final statusName = isCancelledFlag
        ? 'cancelled'
        : (raw['status']?.toString() ?? 'unknown');

    // Treat `'denied'` as confirmed Local Network denial ONLY when `.localNetworkDenied`
    // (or Android runtime denial) evidence is present; keep generic EPERM/EACCES separate.
    final LocalNetworkDiagnosticStatus status;
    if (statusName == 'denied') {
      final hasLocalNetworkEvidence =
          unsatisfiedReason == 'localNetworkDenied' ||
          unsatisfiedReason == 'androidLocalNetworkDenied' ||
          posixErrno == null;
      status = hasLocalNetworkEvidence
          ? LocalNetworkDiagnosticStatus.denied
          : LocalNetworkDiagnosticStatus.permissionDenied;
    } else {
      status = switch (statusName) {
        'allowed' => LocalNetworkDiagnosticStatus.allowed,
        'permissionDenied' => LocalNetworkDiagnosticStatus.permissionDenied,
        'connectionRefused' => LocalNetworkDiagnosticStatus.connectionRefused,
        'timeout' => LocalNetworkDiagnosticStatus.timeout,
        'vpnRoutingFailure' => LocalNetworkDiagnosticStatus.vpnRoutingFailure,
        'hostUnreachable' => LocalNetworkDiagnosticStatus.hostUnreachable,
        'cancelled' => LocalNetworkDiagnosticStatus.cancelled,
        _ => LocalNetworkDiagnosticStatus.unknown,
      };
    }
    return LocalNetworkDiagnosticResult(
      status: status,
      isVpnActive: raw['isVpnActive'] == true,
      isCellularActive: raw['isCellularActive'] == true,
      posixErrno: posixErrno,
      unsatisfiedReason: unsatisfiedReason,
      detail: raw['detail']?.toString(),
    );
  }

  static Future<bool?> _showPermissionDialog(
    BuildContext context, {
    bool isPermanentlyDenied = false,
    bool isRetryableDenial = false,
  }) async {
    final override = promptRationaleOverrideForTesting;
    if (override != null) {
      return await override(
        isPermanentlyDenied: isPermanentlyDenied,
        isRetryableDenial: isRetryableDenial,
      );
    }
    if (!context.mounted) return false;
    return LocalNetworkPermissionDialog.show(
      context,
      isPermanentlyDenied: isPermanentlyDenied,
      isRetryableDenial: isRetryableDenial,
    );
  }

  /// Non-prompting destination gate suitable for background tasks, cold startup
  /// auto-login, AdGuard polling/requests, and preflight checks.
  static Future<LocalNetworkTargetAccessResult>
  evaluateDestinationAccessNoPrompt({
    required String host,
    LanInfoSnapshot? lanInfo,
  }) async {
    final route = await resolveDestinationRoute(host: host, lanInfo: lanInfo);
    if (!route.shouldPreflightPermission) {
      return LocalNetworkTargetAccessResult(
        isAllowed: true,
        routeDecision: route,
        permissionOutcome: const LocalNetworkPermissionOutcome(
          status: LocalNetworkPermissionStatus.notRequired,
        ),
      );
    }

    final outcome = await checkPermissionDetailed();
    if (!outcome.isAllowed && outcome.isDenied) {
      _confirmedLocalNetworkDeniedThisSession = true;
    }
    return LocalNetworkTargetAccessResult(
      isAllowed: outcome.isAllowed,
      routeDecision: route,
      permissionOutcome: outcome,
    );
  }

  /// Route-aware foreground access gate returning typed decision & outcome.
  ///
  /// Only prompts when Android enforcement applies, [host] routes over local LAN,
  /// [allowPrompt] is true, and a mounted [context] is available.
  static Future<LocalNetworkTargetAccessResult>
  ensureForegroundAccessForTarget({
    required String host,
    BuildContext? context,
    bool allowPrompt = true,
    LanInfoSnapshot? lanInfo,
  }) async {
    final route = await resolveDestinationRoute(host: host, lanInfo: lanInfo);
    if (!route.shouldPreflightPermission) {
      return LocalNetworkTargetAccessResult(
        isAllowed: true,
        routeDecision: route,
        permissionOutcome: const LocalNetworkPermissionOutcome(
          status: LocalNetworkPermissionStatus.notRequired,
        ),
      );
    }

    if (!_isAndroidRuntime &&
        checkPermissionOverrideForTesting == null &&
        requestPermissionOverrideForTesting == null) {
      return LocalNetworkTargetAccessResult(
        isAllowed: true,
        routeDecision: route,
        permissionOutcome: const LocalNetworkPermissionOutcome(
          status: LocalNetworkPermissionStatus.notRequired,
        ),
      );
    }

    final initial = await checkPermissionDetailed();
    if (initial.isAllowed) {
      return LocalNetworkTargetAccessResult(
        isAllowed: true,
        routeDecision: route,
        permissionOutcome: initial,
      );
    }

    if (!allowPrompt || context == null || !context.mounted) {
      return LocalNetworkTargetAccessResult(
        isAllowed: false,
        routeDecision: route,
        permissionOutcome: initial,
      );
    }

    final outcome = await requestWithRationaleDetailed(context);
    return LocalNetworkTargetAccessResult(
      isAllowed: outcome.isAllowed,
      routeDecision: route,
      permissionOutcome: outcome,
    );
  }

  /// Non-prompting destination check tailored for legacy test-override / pre-mutation gates.
  static Future<bool> checkTargetAllowedNoPrompt({required String host}) async {
    final route = await resolveDestinationRoute(host: host);
    if (!route.shouldPreflightPermission) return true;
    return await isGranted();
  }

  /// Checks and requests permission with an educational in-app prominent disclosure
  /// before triggering the native OS prompt, returning a typed [LocalNetworkPermissionOutcome].
  static Future<LocalNetworkPermissionOutcome> requestWithRationaleDetailed(
    BuildContext context,
  ) async {
    if (!_isAndroidRuntime &&
        checkPermissionOverrideForTesting == null &&
        requestPermissionOverrideForTesting == null) {
      return const LocalNetworkPermissionOutcome(
        status: LocalNetworkPermissionStatus.notRequired,
      );
    }

    final current = await checkPermissionDetailed();
    if (current.isAllowed) {
      notifyConnectionSucceeded();
      return current;
    }
    if (current.isBridgeError) {
      return current;
    }

    if (current.requiresSettings) {
      if (!context.mounted && promptRationaleOverrideForTesting == null) {
        return const LocalNetworkPermissionOutcome(
          status: LocalNetworkPermissionStatus.cancelled,
        );
      }
      await _showPermissionDialog(context, isPermanentlyDenied: true);
      final afterSettings = await checkPermissionDetailed();
      if (afterSettings.isAllowed) {
        notifyConnectionSucceeded();
      }
      return afterSettings;
    }

    if (!context.mounted && promptRationaleOverrideForTesting == null) {
      return const LocalNetworkPermissionOutcome(
        status: LocalNetworkPermissionStatus.cancelled,
      );
    }

    // 1. Prominent in-app disclosure prior to OS prompt
    final proceed = await _showPermissionDialog(context);
    if (proceed != true) {
      return const LocalNetworkPermissionOutcome(
        status: LocalNetworkPermissionStatus.cancelled,
      );
    }

    // 2. Request system permission
    var outcome = await requestPermissionDetailed();
    if (outcome.isAllowed) {
      notifyConnectionSucceeded();
      return outcome;
    }
    if (outcome.isBridgeError ||
        outcome.status == LocalNetworkPermissionStatus.cancelled) {
      return outcome;
    }

    // 3. Present distinct recovery for retryable first denial vs permanent denial
    if (outcome.requiresSettings) {
      if (context.mounted || promptRationaleOverrideForTesting != null) {
        if (!context.mounted && promptRationaleOverrideForTesting == null) {
          return outcome;
        }
        await _showPermissionDialog(context, isPermanentlyDenied: true);
        final afterSettings = await checkPermissionDetailed();
        if (afterSettings.isAllowed) {
          notifyConnectionSucceeded();
        }
        return afterSettings;
      }
      return outcome;
    }

    if (outcome.status == LocalNetworkPermissionStatus.deniedRetryable) {
      if (!context.mounted && promptRationaleOverrideForTesting == null) {
        return outcome;
      }
      final retryRequested = await _showPermissionDialog(
        context,
        isRetryableDenial: true,
      );
      if (retryRequested == true) {
        outcome = await requestPermissionDetailed();
        if (outcome.isAllowed) {
          notifyConnectionSucceeded();
          return outcome;
        }
        if (outcome.requiresSettings) {
          if (!context.mounted && promptRationaleOverrideForTesting == null) {
            return outcome;
          }
          await _showPermissionDialog(context, isPermanentlyDenied: true);
          return await checkPermissionDetailed();
        }
      }
    }
    return outcome;
  }

  /// Checks and requests permission with an educational in-app prominent disclosure
  /// before triggering the native OS prompt, ensuring full compliance with Google Play
  /// policy.
  static Future<bool> requestWithRationale(BuildContext context) async {
    if (!_isAndroidRuntime &&
        checkPermissionOverrideForTesting == null &&
        requestPermissionOverrideForTesting == null) {
      return true;
    }
    final outcome = await requestWithRationaleDetailed(context);
    return outcome.isAllowed;
  }

  /// Non-prompting helper kept for backwards compatibility without issuing unsolicited OS prompts.
  @Deprecated('Use evaluateDestinationAccessNoPrompt or requestWithRationale')
  static Future<bool> ensurePermissionGranted() async {
    return await isGranted();
  }
}
