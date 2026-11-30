// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/foundation.dart';
import 'package:yet_another_luci_app/models/client.dart';
import 'package:yet_another_luci_app/utils/client_naming_helper.dart';

/// Immutable snapshot of the bandwidth throttling prerequisites detected on a live router.
///
/// Two requirements must be met for effective per-client bandwidth throttling:
/// 1. The `tc` utility and `sch_htb`/`cls_u32` kernel modules must be installed
///    (required for download shaping via HTB queuing disciplines).
/// 2. Hardware and software flow offloading must be disabled in the firewall
///    (active offloading causes established flows to bypass `tc` and `nftables`).
///
/// When [probeFailed] is `true`, the probe itself failed (e.g. RPC error or
/// transient network issue) and [hasMissingRequiredPackages] will be `false`
/// to avoid showing spurious install prompts.
@immutable
class BandwidthThrottlingPrerequisites {
  /// Whether the `tc` binary is available on the router (`/sbin/tc` or `/usr/sbin/tc`).
  final bool tcAvailable;

  /// Whether the `sch_htb` and `cls_u32` kernel modules are present (built-in or loadable).
  final bool schedModulesAvailable;

  /// Whether the `nft` binary is available (preferred upload shaping method).
  final bool nftAvailable;

  /// Whether the `act_police` kernel module is present (legacy upload policing fallback
  /// when [nftAvailable] is `false`).
  final bool actPoliceAvailable;

  /// Whether software flow offloading is active in the firewall (`flow_offloading = '1'`).
  final bool softwareFlowOffloading;

  /// Whether hardware flow offloading is active in the firewall (`flow_offloading_hw = '1'`).
  final bool hardwareFlowOffloading;

  /// Whether the prerequisite probe itself failed (RPC error, permission denied, etc.).
  /// When `true`, missing-package prompts are suppressed to avoid false positives.
  final bool probeFailed;

  const BandwidthThrottlingPrerequisites({
    required this.tcAvailable,
    required this.schedModulesAvailable,
    required this.nftAvailable,
    required this.actPoliceAvailable,
    required this.softwareFlowOffloading,
    required this.hardwareFlowOffloading,
    this.probeFailed = false,
  });

  /// Returns a fully-capable default for Reviewer Mode / MockApiService.
  const BandwidthThrottlingPrerequisites.allCapable()
    : tcAvailable = true,
      schedModulesAvailable = true,
      nftAvailable = true,
      actPoliceAvailable = true,
      softwareFlowOffloading = false,
      hardwareFlowOffloading = false,
      probeFailed = false;

  /// Returns a failed-probe sentinel (no package prompts shown).
  const BandwidthThrottlingPrerequisites.failed()
    : tcAvailable = false,
      schedModulesAvailable = false,
      nftAvailable = false,
      actPoliceAvailable = false,
      softwareFlowOffloading = false,
      hardwareFlowOffloading = false,
      probeFailed = true;

  /// Whether download shaping (`tc` HTB) is fully available.
  bool get isDownloadCapable => tcAvailable && schedModulesAvailable;

  /// Whether upload shaping is available (via `nft` or legacy `tc` police).
  bool get isUploadCapable =>
      nftAvailable ||
      (tcAvailable && schedModulesAvailable && actPoliceAvailable);

  /// Whether any form of flow offloading is active on the router.
  bool get hasAnyFlowOffloading =>
      softwareFlowOffloading || hardwareFlowOffloading;

  /// Whether required packages are missing for the given limit direction(s).
  ///
  /// Returns `false` when [probeFailed] is `true` to avoid spurious prompts.
  /// Upload-only throttling with `nft` available does NOT require `tc`.
  bool missingPackagesForLimit({
    required bool needsDownload,
    required bool needsUpload,
  }) {
    if (probeFailed) return false;
    if (needsDownload && !isDownloadCapable) return true;
    if (needsUpload && !isUploadCapable) return true;
    return false;
  }

  /// Whether ANY required package is missing (independent of limit direction).
  ///
  /// Returns `false` when [probeFailed] is `true`.
  bool get hasMissingRequiredPackages =>
      !probeFailed &&
      (!tcAvailable ||
          !schedModulesAvailable ||
          (!nftAvailable && !actPoliceAvailable));

  /// The primary package to install to restore throttling capability.
  ///
  /// Returns `'tc-tiny'` when the `tc` binary is missing (most common case).
  /// Returns `'kmod-sched-core'` when `tc` is present but HTB modules are missing
  /// (unusual: custom images where `tc` was installed without `kmod-sched-core`).
  /// Returns `'kmod-sched-act-police'` when only upload policing is missing.
  String get primaryPackageToInstall {
    if (!tcAvailable) return 'tc-tiny';
    if (!schedModulesAvailable) return 'kmod-sched-core';
    if (!nftAvailable && !actPoliceAvailable) return 'kmod-sched-act-police';
    return 'tc-tiny';
  }

  /// Estimated install size label for the primary package + dependencies.
  String get estimatedSizeLabel {
    if (!tcAvailable) return '~600 KB';
    if (!schedModulesAvailable) return '~250 KB';
    return '~30 KB';
  }

  /// Minimum recommended free overlay bytes for the installation.
  int get minRecommendedBytes {
    if (!tcAvailable) return 750 * 1024;
    if (!schedModulesAvailable) return 300 * 1024;
    return 100 * 1024;
  }

  BandwidthThrottlingPrerequisites copyWith({
    bool? tcAvailable,
    bool? schedModulesAvailable,
    bool? nftAvailable,
    bool? actPoliceAvailable,
    bool? softwareFlowOffloading,
    bool? hardwareFlowOffloading,
    bool? probeFailed,
  }) {
    return BandwidthThrottlingPrerequisites(
      tcAvailable: tcAvailable ?? this.tcAvailable,
      schedModulesAvailable:
          schedModulesAvailable ?? this.schedModulesAvailable,
      nftAvailable: nftAvailable ?? this.nftAvailable,
      actPoliceAvailable: actPoliceAvailable ?? this.actPoliceAvailable,
      softwareFlowOffloading:
          softwareFlowOffloading ?? this.softwareFlowOffloading,
      hardwareFlowOffloading:
          hardwareFlowOffloading ?? this.hardwareFlowOffloading,
      probeFailed: probeFailed ?? this.probeFailed,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BandwidthThrottlingPrerequisites &&
          runtimeType == other.runtimeType &&
          tcAvailable == other.tcAvailable &&
          schedModulesAvailable == other.schedModulesAvailable &&
          nftAvailable == other.nftAvailable &&
          actPoliceAvailable == other.actPoliceAvailable &&
          softwareFlowOffloading == other.softwareFlowOffloading &&
          hardwareFlowOffloading == other.hardwareFlowOffloading &&
          probeFailed == other.probeFailed;

  @override
  int get hashCode =>
      tcAvailable.hashCode ^
      schedModulesAvailable.hashCode ^
      nftAvailable.hashCode ^
      actPoliceAvailable.hashCode ^
      softwareFlowOffloading.hashCode ^
      hardwareFlowOffloading.hashCode ^
      probeFailed.hashCode;

  @override
  String toString() =>
      'BandwidthThrottlingPrerequisites(tc=$tcAvailable, schedModules=$schedModulesAvailable, '
      'nft=$nftAvailable, actPolice=$actPoliceAvailable, '
      'softOffload=$softwareFlowOffloading, hwOffload=$hardwareFlowOffloading, '
      'failed=$probeFailed)';
}

/// Immutable model representing bandwidth and speed restrictions for a specific client device.
@immutable
class ClientSpeedLimit {
  final String targetMac;
  final String ipAddress;
  final List<String> ipv6Addresses;
  final double downloadValue;
  final String downloadUnit; // 'Mbps' or 'Kbps'
  final double uploadValue;
  final String uploadUnit; // 'Mbps' or 'Kbps'
  final bool enabled;
  final String? hostname;
  final DateTime updatedAt;

  const ClientSpeedLimit({
    required this.targetMac,
    required this.ipAddress,
    this.ipv6Addresses = const [],
    required this.downloadValue,
    this.downloadUnit = 'Mbps',
    required this.uploadValue,
    this.uploadUnit = 'Mbps',
    this.enabled = true,
    this.hostname,
    required this.updatedAt,
  });

  /// Factory creating an unrestricted/disabled default speed limit object for [targetMac].
  factory ClientSpeedLimit.unrestricted({
    required String targetMac,
    required String ipAddress,
    List<String> ipv6Addresses = const [],
    String? hostname,
  }) {
    return ClientSpeedLimit(
      targetMac: ClientNamingHelper.normalizeMac(targetMac),
      ipAddress: ipAddress,
      ipv6Addresses: ipv6Addresses,
      downloadValue: 0,
      downloadUnit: 'Mbps',
      uploadValue: 0,
      uploadUnit: 'Mbps',
      enabled: false,
      hostname: hostname,
      updatedAt: DateTime.now(),
    );
  }

  /// Whether speed limiting is active and configured with non-zero rates.
  bool get isEffectivelyRestricted =>
      enabled && (downloadBitsPerSecond > 0 || uploadBitsPerSecond > 0);

  /// Download bandwidth rate in bits per second (bps).
  double get downloadBitsPerSecond {
    if (downloadValue <= 0) return 0.0;
    if (downloadUnit.toLowerCase() == 'kbps') {
      return downloadValue * 1000.0;
    }
    // Default to Mbps (decimal: 1,000,000 bits)
    return downloadValue * 1000000.0;
  }

  /// Upload bandwidth rate in bits per second (bps).
  double get uploadBitsPerSecond {
    if (uploadValue <= 0) return 0.0;
    if (uploadUnit.toLowerCase() == 'kbps') {
      return uploadValue * 1000.0;
    }
    // Default to Mbps (decimal: 1,000,000 bits)
    return uploadValue * 1000000.0;
  }

  /// Download bandwidth in bytes per second (B/s).
  double get downloadBytesPerSecond => downloadBitsPerSecond / 8.0;

  /// Upload bandwidth in bytes per second (B/s).
  double get uploadBytesPerSecond => uploadBitsPerSecond / 8.0;

  /// Download rate in integer bytes per second for netfilter token buckets.
  int get downloadBytesPerSecondInt => downloadBytesPerSecond.round();

  /// Upload rate in integer bytes per second for netfilter token buckets.
  int get uploadBytesPerSecondInt => uploadBytesPerSecond.round();

  /// Burst buffer in bytes (minimum 64 KB or 10% of rate) to avoid dropping TCP handshakes.
  int get downloadBurstBytes {
    final tenPercent = (downloadBytesPerSecond * 0.1).round();
    return tenPercent < 65536 ? 65536 : tenPercent;
  }

  /// Burst buffer in bytes for upload (minimum 32 KB or 10% of rate).
  int get uploadBurstBytes {
    final tenPercent = (uploadBytesPerSecond * 0.1).round();
    return tenPercent < 32768 ? 32768 : tenPercent;
  }

  /// Formatted human-readable download speed string reusing [Client.formatSpeed].
  String get formattedDownloadSpeed {
    if (downloadValue <= 0) return 'Unlimited';
    return Client.formatSpeed(downloadBytesPerSecond, speedUnit: 'bits');
  }

  /// Formatted human-readable upload speed string reusing [Client.formatSpeed].
  String get formattedUploadSpeed {
    if (uploadValue <= 0) return 'Unlimited';
    return Client.formatSpeed(uploadBytesPerSecond, speedUnit: 'bits');
  }

  /// Short summary badge string (e.g. "↓ 10 Mbps  ↑ 2 Mbps").
  String get compactSummary {
    if (!isEffectivelyRestricted) return 'Unrestricted';
    final dl = downloadBitsPerSecond > 0 ? '↓ $formattedDownloadSpeed' : '↓ ∞';
    final ul = uploadBitsPerSecond > 0 ? '↑ $formattedUploadSpeed' : '↑ ∞';
    return '$dl  $ul';
  }

  ClientSpeedLimit copyWith({
    String? targetMac,
    String? ipAddress,
    List<String>? ipv6Addresses,
    double? downloadValue,
    String? downloadUnit,
    double? uploadValue,
    String? uploadUnit,
    bool? enabled,
    String? hostname,
    DateTime? updatedAt,
  }) {
    return ClientSpeedLimit(
      targetMac: targetMac ?? this.targetMac,
      ipAddress: ipAddress ?? this.ipAddress,
      ipv6Addresses: ipv6Addresses ?? this.ipv6Addresses,
      downloadValue: downloadValue ?? this.downloadValue,
      downloadUnit: downloadUnit ?? this.downloadUnit,
      uploadValue: uploadValue ?? this.uploadValue,
      uploadUnit: uploadUnit ?? this.uploadUnit,
      enabled: enabled ?? this.enabled,
      hostname: hostname ?? this.hostname,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'targetMac': targetMac,
      'ipAddress': ipAddress,
      'ipv6Addresses': ipv6Addresses,
      'downloadValue': downloadValue,
      'downloadUnit': downloadUnit,
      'uploadValue': uploadValue,
      'uploadUnit': uploadUnit,
      'enabled': enabled,
      'hostname': hostname,
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  factory ClientSpeedLimit.fromJson(Map<String, dynamic> json) {
    return ClientSpeedLimit(
      targetMac: ClientNamingHelper.normalizeMac(
        (json['targetMac'] as String?) ?? '',
      ),
      ipAddress: (json['ipAddress'] as String?) ?? '',
      ipv6Addresses:
          (json['ipv6Addresses'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      downloadValue: (json['downloadValue'] as num?)?.toDouble() ?? 0.0,
      downloadUnit: (json['downloadUnit'] as String?) ?? 'Mbps',
      uploadValue: (json['uploadValue'] as num?)?.toDouble() ?? 0.0,
      uploadUnit: (json['uploadUnit'] as String?) ?? 'Mbps',
      enabled: json['enabled'] == true,
      hostname: json['hostname'] as String?,
      updatedAt: json['updatedAt'] != null
          ? DateTime.tryParse(json['updatedAt'].toString()) ?? DateTime.now()
          : DateTime.now(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ClientSpeedLimit &&
          runtimeType == other.runtimeType &&
          targetMac == other.targetMac &&
          ipAddress == other.ipAddress &&
          downloadValue == other.downloadValue &&
          downloadUnit == other.downloadUnit &&
          uploadValue == other.uploadValue &&
          uploadUnit == other.uploadUnit &&
          enabled == other.enabled;

  @override
  int get hashCode =>
      targetMac.hashCode ^
      ipAddress.hashCode ^
      downloadValue.hashCode ^
      downloadUnit.hashCode ^
      uploadValue.hashCode ^
      uploadUnit.hashCode ^
      enabled.hashCode;
}
