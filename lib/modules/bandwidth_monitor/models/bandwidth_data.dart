// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:math';
import 'package:yet_another_luci_app/models/client.dart';
import 'package:yet_another_luci_app/utils/gateway_utils.dart';

/// A single time-series point returned by OpenWrt LuCI `luci.getRealtimeStats`
/// (backed by the native `luci-bwc` daemon).
class RealtimeTrafficPoint {
  final int timestamp;
  final int rxBytes;
  final int rxPackets;
  final int txBytes;
  final int txPackets;
  final double rxRate; // Calculated rate in bytes per second
  final double txRate; // Calculated rate in bytes per second

  const RealtimeTrafficPoint({
    required this.timestamp,
    required this.rxBytes,
    required this.rxPackets,
    required this.txBytes,
    required this.txPackets,
    this.rxRate = 0.0,
    this.txRate = 0.0,
  });

  /// Parses a raw array from `luci-bwc`:
  /// `[timestamp, rx_bytes, rx_packets, tx_bytes, tx_packets]`
  factory RealtimeTrafficPoint.fromList(
    List<dynamic> list, {
    RealtimeTrafficPoint? previousPoint,
  }) {
    int parseVal(dynamic v) {
      if (v is num) return v.toInt();
      if (v != null) return num.tryParse('$v')?.toInt() ?? 0;
      return 0;
    }

    final ts = list.isNotEmpty ? parseVal(list[0]) : 0;
    final rxB = list.length > 1 ? parseVal(list[1]) : 0;
    final rxP = list.length > 2 ? parseVal(list[2]) : 0;
    final txB = list.length > 3 ? parseVal(list[3]) : 0;
    final txP = list.length > 4 ? parseVal(list[4]) : 0;

    double calculatedRxRate = 0.0;
    double calculatedTxRate = 0.0;

    if (previousPoint != null) {
      final deltaSec = ts - previousPoint.timestamp;
      if (deltaSec > 0 && deltaSec <= 30) {
        if (rxB >= previousPoint.rxBytes) {
          calculatedRxRate = (rxB - previousPoint.rxBytes) / deltaSec;
        } else if (previousPoint.rxBytes > 0x7FFFFFFF && rxB < 0x20000000) {
          final candidate =
              ((4294967296 - previousPoint.rxBytes) + rxB) / deltaSec;
          // Sanity check: reject candidate if it exceeds 10 Gbps (likely a counter reset / reconnect)
          if (candidate <= 1250000000.0) {
            calculatedRxRate = candidate;
          }
        }

        if (txB >= previousPoint.txBytes) {
          calculatedTxRate = (txB - previousPoint.txBytes) / deltaSec;
        } else if (previousPoint.txBytes > 0x7FFFFFFF && txB < 0x20000000) {
          final candidate =
              ((4294967296 - previousPoint.txBytes) + txB) / deltaSec;
          if (candidate <= 1250000000.0) {
            calculatedTxRate = candidate;
          }
        }
      }
    }

    return RealtimeTrafficPoint(
      timestamp: ts,
      rxBytes: rxB,
      rxPackets: rxP,
      txBytes: txB,
      txPackets: txP,
      rxRate: max(0.0, calculatedRxRate),
      txRate: max(0.0, calculatedTxRate),
    );
  }

  RealtimeTrafficPoint copyWith({
    int? timestamp,
    int? rxBytes,
    int? rxPackets,
    int? txBytes,
    int? txPackets,
    double? rxRate,
    double? txRate,
  }) {
    return RealtimeTrafficPoint(
      timestamp: timestamp ?? this.timestamp,
      rxBytes: rxBytes ?? this.rxBytes,
      rxPackets: rxPackets ?? this.rxPackets,
      txBytes: txBytes ?? this.txBytes,
      txPackets: txPackets ?? this.txPackets,
      rxRate: rxRate ?? this.rxRate,
      txRate: txRate ?? this.txRate,
    );
  }
}

/// A parsed record from OpenWrt `nlbw` (`nlbwmon` Netlink Bandwidth Monitor).
class NlbwmonHostRecord {
  final String mac;
  final String? ip;
  final int conns;
  final int rxBytes;
  final int rxPackets;
  final int txBytes;
  final int txPackets;
  final String? layer7;
  final int? family;
  final String? proto;
  final int? port;

  const NlbwmonHostRecord({
    required this.mac,
    this.ip,
    this.conns = 0,
    this.rxBytes = 0,
    this.rxPackets = 0,
    this.txBytes = 0,
    this.txPackets = 0,
    this.layer7,
    this.family,
    this.proto,
    this.port,
  });

  int get totalBytes => rxBytes + txBytes;
  int get totalPackets => rxPackets + txPackets;

  factory NlbwmonHostRecord.fromColumns(
    List<String> columns,
    List<dynamic> row,
  ) {
    String macVal = '';
    String? ipVal;
    int connsVal = 0;
    int rxB = 0;
    int rxP = 0;
    int txB = 0;
    int txP = 0;
    String? l7;
    int? fam;
    String? protoVal;
    int? portVal;

    for (int i = 0; i < columns.length && i < row.length; i++) {
      final col = columns[i];
      final val = row[i];
      switch (col) {
        case 'mac':
          macVal = val?.toString().toUpperCase() ?? '';
          break;
        case 'ip':
          ipVal = val?.toString();
          break;
        case 'conns':
          connsVal = val is num ? val.toInt() : (int.tryParse('$val') ?? 0);
          break;
        case 'rx_bytes':
          rxB = val is num ? val.toInt() : (int.tryParse('$val') ?? 0);
          break;
        case 'rx_pkts':
          rxP = val is num ? val.toInt() : (int.tryParse('$val') ?? 0);
          break;
        case 'tx_bytes':
          txB = val is num ? val.toInt() : (int.tryParse('$val') ?? 0);
          break;
        case 'tx_pkts':
          txP = val is num ? val.toInt() : (int.tryParse('$val') ?? 0);
          break;
        case 'layer7':
          l7 = val?.toString();
          break;
        case 'family':
          fam = val is num ? val.toInt() : int.tryParse('$val');
          break;
        case 'proto':
          protoVal = val?.toString();
          break;
        case 'port':
          portVal = val is num ? val.toInt() : int.tryParse('$val');
          break;
      }
    }

    return NlbwmonHostRecord(
      mac: macVal,
      ip: ipVal,
      conns: connsVal,
      rxBytes: rxB,
      rxPackets: rxP,
      txBytes: txB,
      txPackets: txP,
      layer7: l7,
      family: fam,
      proto: protoVal,
      port: portVal,
    );
  }
}

/// A complete report loaded from `nlbwmon-action download -f json`.
class NlbwmonReport {
  final List<String> columns;
  final List<NlbwmonHostRecord> records;
  final String? period;

  const NlbwmonReport({
    required this.columns,
    required this.records,
    this.period,
  });

  factory NlbwmonReport.fromJson(Map<String, dynamic> json, [String? period]) {
    final cols = (json['columns'] is List)
        ? (json['columns'] as List).map((e) => e.toString()).toList()
        : <String>[];
    final rows = (json['data'] is List) ? (json['data'] as List) : <dynamic>[];

    final parsedRecords = <NlbwmonHostRecord>[];
    for (final row in rows) {
      if (row is List) {
        parsedRecords.add(NlbwmonHostRecord.fromColumns(cols, row));
      }
    }

    return NlbwmonReport(columns: cols, records: parsedRecords, period: period);
  }

  /// Normalizes a MAC address into uppercase colon-separated form.
  static String normalizeMac(String raw) =>
      raw.trim().toUpperCase().replaceAll('-', ':');

  /// Aggregates multi-dimensional `nlbw` rows (e.g. `family,mac,ip,layer7`)
  /// into one consolidated record per host key (normalized MAC, or IP fallback
  /// for unmapped `00:00:00:00:00:00` traffic).
  List<NlbwmonHostRecord> get aggregatedByMac {
    if (records.length <= 1) return records;

    final grouped = <String, _HostAggregateAccumulator>{};
    for (final rec in records) {
      final normMac = normalizeMac(rec.mac);
      final isZeroMac = normMac.isEmpty || normMac == '00:00:00:00:00:00';
      final key = isZeroMac
          ? 'UNMAPPED|${rec.ip?.trim().isNotEmpty == true ? rec.ip!.trim() : normMac}'
          : normMac;

      final acc = grouped.putIfAbsent(
        key,
        () => _HostAggregateAccumulator(
          mac: normMac.isNotEmpty ? normMac : rec.mac,
        ),
      );
      acc.add(rec);
    }

    return grouped.values.map((acc) => acc.toRecord()).toList()
      ..sort((a, b) => b.totalBytes.compareTo(a.totalBytes));
  }

  /// Resolves a human-readable protocol label from an [NlbwmonHostRecord].
  static String resolveProtocolLabel(NlbwmonHostRecord rec) {
    final l7 = rec.layer7?.trim();
    if (l7 != null && l7.isNotEmpty) return l7;
    final proto = rec.proto?.trim();
    if (proto != null && proto.isNotEmpty) {
      if (rec.port != null && rec.port! > 0) {
        return '$proto/${rec.port}';
      }
      return proto == 'IP' ? 'Other (IP)' : proto;
    }
    return 'Other';
  }
}

class _HostAggregateAccumulator {
  final String mac;
  String? bestIp;
  int _bestIpBytes = -1;
  String? topLayer7;
  int _topLayer7Bytes = -1;
  int conns = 0;
  int rxBytes = 0;
  int rxPackets = 0;
  int txBytes = 0;
  int txPackets = 0;
  int? family;
  String? proto;
  int? port;

  _HostAggregateAccumulator({required this.mac});

  void add(NlbwmonHostRecord rec) {
    conns += rec.conns;
    rxBytes += rec.rxBytes;
    rxPackets += rec.rxPackets;
    txBytes += rec.txBytes;
    txPackets += rec.txPackets;

    final recTotal = rec.totalBytes;
    final recIp = rec.ip?.trim();
    if (recIp != null && recIp.isNotEmpty && recTotal >= _bestIpBytes) {
      // Prefer IPv4 address as primary display IP if available at comparable weight.
      if (bestIp == null ||
          (rec.family == 4 && family != 4) ||
          recTotal > _bestIpBytes) {
        bestIp = recIp;
        _bestIpBytes = recTotal;
        family = rec.family ?? family;
      }
    } else if (family == null && rec.family != null) {
      family = rec.family;
    }

    final recL7 = rec.layer7?.trim();
    if (recL7 != null && recL7.isNotEmpty && recTotal > _topLayer7Bytes) {
      topLayer7 = recL7;
      _topLayer7Bytes = recTotal;
      proto = rec.proto;
      port = rec.port;
    }
  }

  NlbwmonHostRecord toRecord() {
    return NlbwmonHostRecord(
      mac: mac,
      ip: bestIp,
      conns: conns,
      rxBytes: rxBytes,
      rxPackets: rxPackets,
      txBytes: txBytes,
      txPackets: txPackets,
      layer7: topLayer7,
      family: family,
      proto: proto,
      port: port,
    );
  }
}

/// Normalized bandwidth view for a connected client or host.
class DeviceBandwidthItem {
  final Client client;
  final double downloadSpeed; // Bytes per second (router TX to client)
  final double uploadSpeed; // Bytes per second (router RX from client)
  final int totalDownloaded; // Cumulative bytes downloaded
  final int totalUploaded; // Cumulative bytes uploaded
  final double peakDownloadSpeed;
  final double peakUploadSpeed;
  final int? activeConnections;
  final String? topProtocol;

  const DeviceBandwidthItem({
    required this.client,
    this.downloadSpeed = 0.0,
    this.uploadSpeed = 0.0,
    this.totalDownloaded = 0,
    this.totalUploaded = 0,
    this.peakDownloadSpeed = 0.0,
    this.peakUploadSpeed = 0.0,
    this.activeConnections,
    this.topProtocol,
  });

  String get displayName => client.displayName;
  String get ipAddress => client.ipAddress;
  String get macAddress => client.macAddress;
  String get normalizedMac => client.normalizedMac;
  bool get isConnected => client.isConnected;
  bool get isWireless => client.connectionType == ConnectionType.wireless;
  bool get isWired => client.connectionType == ConnectionType.wired;
  bool get isDumbAp => client.isDumbApClient;
  String? get ssid => client.ssid;
  int? get signalDbm => client.signalDbm;
  String? get signalQuality => client.signalQualityLabel;
  String? get formattedPhyRate => client.formattedPhyRate;
  String? get formattedConnectedTime => client.formattedConnectedTime;

  bool get hasActiveSpeed => downloadSpeed > 512 || uploadSpeed > 512;

  String formattedDownloadSpeed([String unit = 'bits']) =>
      Client.formatSpeed(downloadSpeed, speedUnit: unit);

  String formattedUploadSpeed([String unit = 'bits']) =>
      Client.formatSpeed(uploadSpeed, speedUnit: unit);

  String formattedPeakDownload([String unit = 'bits']) =>
      Client.formatSpeed(peakDownloadSpeed, speedUnit: unit);

  String formattedPeakUpload([String unit = 'bits']) =>
      Client.formatSpeed(peakUploadSpeed, speedUnit: unit);

  String get formattedTotalDownloaded => Client.formatBytes(totalDownloaded);
  String get formattedTotalUploaded => Client.formatBytes(totalUploaded);

  DeviceBandwidthItem copyWith({
    Client? client,
    double? downloadSpeed,
    double? uploadSpeed,
    int? totalDownloaded,
    int? totalUploaded,
    double? peakDownloadSpeed,
    double? peakUploadSpeed,
    int? activeConnections,
    String? topProtocol,
  }) {
    return DeviceBandwidthItem(
      client: client ?? this.client,
      downloadSpeed: downloadSpeed ?? this.downloadSpeed,
      uploadSpeed: uploadSpeed ?? this.uploadSpeed,
      totalDownloaded: totalDownloaded ?? this.totalDownloaded,
      totalUploaded: totalUploaded ?? this.totalUploaded,
      peakDownloadSpeed: peakDownloadSpeed ?? this.peakDownloadSpeed,
      peakUploadSpeed: peakUploadSpeed ?? this.peakUploadSpeed,
      activeConnections: activeConnections ?? this.activeConnections,
      topProtocol: topProtocol ?? this.topProtocol,
    );
  }
}

/// Aggregate summary metrics across all clients and interfaces.
class BandwidthSummary {
  final double totalDownloadSpeed;
  final double totalUploadSpeed;
  final double peakDownloadSpeed;
  final double peakUploadSpeed;
  final int totalSessionDownload;
  final int totalSessionUpload;
  final int connectedDevicesCount;
  final int activeTrafficDevicesCount;

  const BandwidthSummary({
    this.totalDownloadSpeed = 0.0,
    this.totalUploadSpeed = 0.0,
    this.peakDownloadSpeed = 0.0,
    this.peakUploadSpeed = 0.0,
    this.totalSessionDownload = 0,
    this.totalSessionUpload = 0,
    this.connectedDevicesCount = 0,
    this.activeTrafficDevicesCount = 0,
  });

  String formattedDownloadSpeed([String unit = 'bits']) =>
      Client.formatSpeed(totalDownloadSpeed, speedUnit: unit);

  String formattedUploadSpeed([String unit = 'bits']) =>
      Client.formatSpeed(totalUploadSpeed, speedUnit: unit);

  String formattedPeakDownload([String unit = 'bits']) =>
      Client.formatSpeed(peakDownloadSpeed, speedUnit: unit);

  String formattedPeakUpload([String unit = 'bits']) =>
      Client.formatSpeed(peakUploadSpeed, speedUnit: unit);

  String get formattedTotalDownloaded =>
      Client.formatBytes(totalSessionDownload);

  String get formattedTotalUploaded => Client.formatBytes(totalSessionUpload);
}

/// A per-protocol traffic slice attributed to a single client or flow group.
class ProtocolUsageEntry {
  final String name;
  final int downloadBytes;
  final int uploadBytes;
  final int totalBytes;
  final int conns;
  final int packets;

  const ProtocolUsageEntry({
    required this.name,
    this.downloadBytes = 0,
    this.uploadBytes = 0,
    required this.totalBytes,
    this.conns = 0,
    this.packets = 0,
  });

  String get formattedTotalBytes => Client.formatBytes(totalBytes);
  String get formattedDownloadBytes => Client.formatBytes(downloadBytes);
  String get formattedUploadBytes => Client.formatBytes(uploadBytes);
}

/// Network-wide protocol usage aggregate for the selected accounting period.
class ProtocolUsageSummary {
  final String name;
  final int downloadBytes;
  final int uploadBytes;
  final int totalBytes;
  final int conns;
  final int packets;
  final int deviceCount;
  final List<({String label, String mac, int totalBytes})> topDevices;

  const ProtocolUsageSummary({
    required this.name,
    this.downloadBytes = 0,
    this.uploadBytes = 0,
    required this.totalBytes,
    this.conns = 0,
    this.packets = 0,
    this.deviceCount = 0,
    this.topDevices = const [],
  });

  String get formattedTotalBytes => Client.formatBytes(totalBytes);
  String get formattedDownloadBytes => Client.formatBytes(downloadBytes);
  String get formattedUploadBytes => Client.formatBytes(uploadBytes);
}

/// Aggregate counters for an accounting period across all hosts/flows.
class UsagePeriodSummary {
  final int totalDownloadBytes;
  final int totalUploadBytes;
  final int totalBytes;
  final int totalConnections;
  final int totalPackets;
  final int ipv4Bytes;
  final int ipv6Bytes;
  final int deviceCount;

  const UsagePeriodSummary({
    this.totalDownloadBytes = 0,
    this.totalUploadBytes = 0,
    this.totalBytes = 0,
    this.totalConnections = 0,
    this.totalPackets = 0,
    this.ipv4Bytes = 0,
    this.ipv6Bytes = 0,
    this.deviceCount = 0,
  });

  bool get hasFamilyBreakdown => ipv4Bytes > 0 || ipv6Bytes > 0;
  int get familyTotalBytes => ipv4Bytes + ipv6Bytes;

  String get formattedTotalBytes => Client.formatBytes(totalBytes);
  String get formattedDownloadBytes => Client.formatBytes(totalDownloadBytes);
  String get formattedUploadBytes => Client.formatBytes(totalUploadBytes);
  String get formattedIpv4Bytes => Client.formatBytes(ipv4Bytes);
  String get formattedIpv6Bytes => Client.formatBytes(ipv6Bytes);
}

/// A comprehensive usage statistic item representing past or persistent traffic
/// for a client device (both connected and disconnected/offline).
class UsageStatsItem {
  final String mac;
  final String? ip;
  final String displayName;
  final bool isConnected;
  final int downloadBytes; // Client download (host/AP TX)
  final int uploadBytes; // Client upload (host/AP RX)
  final int totalBytes;
  final int conns;
  final String? layer7;
  final ConnectionType connectionType;
  final bool fromNlbwmon;
  final int rxPackets;
  final int txPackets;
  final int ipv4Bytes;
  final int ipv6Bytes;
  final List<String> ipAddresses;
  final List<ProtocolUsageEntry> protocolBreakdown;

  const UsageStatsItem({
    required this.mac,
    this.ip,
    required this.displayName,
    required this.isConnected,
    this.downloadBytes = 0,
    this.uploadBytes = 0,
    required this.totalBytes,
    this.conns = 0,
    this.layer7,
    this.connectionType = ConnectionType.unknown,
    this.fromNlbwmon = false,
    this.rxPackets = 0,
    this.txPackets = 0,
    this.ipv4Bytes = 0,
    this.ipv6Bytes = 0,
    this.ipAddresses = const [],
    this.protocolBreakdown = const [],
  });

  bool get hasDualStackOrMultipleIps =>
      ipAddresses.length > 1 || (ipv4Bytes > 0 && ipv6Bytes > 0);
  int get totalPackets => rxPackets + txPackets;

  String get formattedTotalBytes => Client.formatBytes(totalBytes);
  String get formattedDownloadBytes => Client.formatBytes(downloadBytes);
  String get formattedUploadBytes => Client.formatBytes(uploadBytes);
}

/// Aggregated per-client byte totals and active flow count derived from
/// `/proc/net/nf_conntrack` (or `/proc/net/ip_conntrack`).
class ConntrackClientBytes {
  final int downBytes;
  final int upBytes;
  final int activeConnections;

  const ConntrackClientBytes({
    required this.downBytes,
    required this.upBytes,
    this.activeConnections = 0,
  });
}

/// A parsed 5-tuple connection tracking entry from `/proc/net/nf_conntrack`.
///
/// Captures both the original initiator tuple (`origSrc` -> `origDst`,
/// `origBytes`) and the reply tuple (`replySrc` -> `replyDst`, `replyBytes`)
/// so per-flow deltas remain accurate even when existing flows expire between
/// polls or arrive via inbound DNAT / IPv6.
class ConntrackFlow {
  final String flowKey;
  final String protocol;
  final String origSrc;
  final String origDst;
  final String replySrc;
  final String replyDst;
  final int origBytes;
  final int replyBytes;

  const ConntrackFlow({
    required this.flowKey,
    required this.protocol,
    required this.origSrc,
    required this.origDst,
    required this.replySrc,
    required this.replyDst,
    required this.origBytes,
    required this.replyBytes,
  });

  static final RegExp _wsRegex = RegExp(r'\s+');
  static final RegExp _alphaProtoRegex = RegExp(r'^[a-z][a-z0-9_-]*$');

  /// Canonicalizes an IPv4 or IPv6 address (stripping CIDR prefix or zone ID),
  /// returning an empty string for placeholders like `'N/A'` or unparseable input.
  static String canonicalizeIp(String rawIp) {
    var trimmed = rawIp.trim();
    if (trimmed.isEmpty) return '';
    final lower = trimmed.toLowerCase();
    if (lower == 'n/a' || lower == '*') return '';

    final slashIdx = trimmed.indexOf('/');
    if (slashIdx >= 0) trimmed = trimmed.substring(0, slashIdx);
    final pctIdx = trimmed.indexOf('%');
    if (pctIdx >= 0) trimmed = trimmed.substring(0, pctIdx);
    trimmed = trimmed.trim();
    if (trimmed.isEmpty) return '';

    if (trimmed.contains(':')) {
      try {
        final bytes = Uri.parseIPv6Address(trimmed);
        return _formatIpv6Rfc5952(bytes);
      } catch (_) {
        return '';
      }
    }

    final parts = trimmed.split('.');
    if (parts.length != 4) return '';
    final octets = <int>[];
    for (final p in parts) {
      final v = int.tryParse(p);
      if (v == null || v < 0 || v > 255) return '';
      octets.add(v);
    }
    return '${octets[0]}.${octets[1]}.${octets[2]}.${octets[3]}';
  }

  static String _formatIpv6Rfc5952(List<int> bytes) {
    final groups = List<int>.generate(
      8,
      (i) => (bytes[i * 2] << 8) | bytes[i * 2 + 1],
    );
    int bestStart = -1;
    int bestLen = 0;
    int curStart = -1;
    int curLen = 0;
    for (int i = 0; i < 8; i++) {
      if (groups[i] == 0) {
        if (curStart == -1) {
          curStart = i;
          curLen = 1;
        } else {
          curLen++;
        }
        if (curLen > bestLen) {
          bestStart = curStart;
          bestLen = curLen;
        }
      } else {
        curStart = -1;
        curLen = 0;
      }
    }
    if (bestLen < 2) {
      bestStart = -1;
      bestLen = 0;
    }

    final buf = StringBuffer();
    int i = 0;
    while (i < 8) {
      if (i == bestStart) {
        buf.write('::');
        i += bestLen;
        continue;
      }
      if (i > 0 && i != bestStart + bestLen) {
        buf.write(':');
      }
      buf.write(groups[i].toRadixString(16));
      i++;
    }
    return buf.toString();
  }

  /// Returns `true` for loopback, link-local, unspecified, broadcast, or
  /// multicast addresses that do not represent routed client bandwidth.
  static bool isNonRoutableControlIp(String canonicalIp) {
    if (canonicalIp.isEmpty ||
        canonicalIp == '0.0.0.0' ||
        canonicalIp == '255.255.255.255' ||
        canonicalIp == '::' ||
        canonicalIp == '::1') {
      return true;
    }
    if (canonicalIp.contains(':')) {
      try {
        final bytes = Uri.parseIPv6Address(canonicalIp);
        if (bytes[0] == 0xff) return true; // Multicast ff00::/8
        if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) {
          return true; // Link-local fe80::/10
        }
        // Unspecified :: or loopback ::1 (already checked above, guard zeroed form)
        bool allZeroPrefix = true;
        for (int i = 0; i < 15; i++) {
          if (bytes[i] != 0) {
            allZeroPrefix = false;
            break;
          }
        }
        if (allZeroPrefix && (bytes[15] == 0 || bytes[15] == 1)) return true;
        return false;
      } catch (_) {
        return true;
      }
    }

    final dot1 = canonicalIp.indexOf('.');
    if (dot1 <= 0) return true;
    final o0 = int.tryParse(canonicalIp.substring(0, dot1));
    if (o0 == null) return true;
    if (o0 == 0 || o0 == 127 || (o0 >= 224 && o0 <= 239)) return true;
    if (o0 == 169 && canonicalIp.startsWith('169.254.')) return true;
    return false;
  }

  /// Parses all valid conntrack flow lines from `/proc/net/nf_conntrack` or
  /// `/proc/net/ip_conntrack`.
  static List<ConntrackFlow> parseList(String raw) {
    if (raw.isEmpty) return const [];
    final flows = <ConntrackFlow>[];
    for (final line in raw.split('\n')) {
      final flow = tryParseLine(line);
      if (flow != null) {
        flows.add(flow);
      }
    }
    return flows;
  }

  /// Parses a single line from `/proc/net/nf_conntrack` or returns `null` if
  /// malformed, incomplete, or non-routable loopback/multicast traffic.
  static ConntrackFlow? tryParseLine(String rawLine) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) return null;

    final tokens = trimmed.split(_wsRegex);
    final firstSrcIdx = _indexOfPrefix(tokens, 'src=', 0);
    if (firstSrcIdx < 1) return null;
    final secondSrcIdx = _indexOfPrefix(tokens, 'src=', firstSrcIdx + 1);
    if (secondSrcIdx < 0) return null;

    final (:family, :protocol) = _extractHeader(tokens, firstSrcIdx);
    final orig = _parseTupleKv(tokens, firstSrcIdx, secondSrcIdx);
    final reply = _parseTupleKv(tokens, secondSrcIdx, tokens.length);

    final rawOrigSrc = orig['src'];
    final rawOrigDst = orig['dst'];
    final rawReplySrc = reply['src'];
    final rawReplyDst = reply['dst'];
    if (rawOrigSrc == null ||
        rawOrigDst == null ||
        rawReplySrc == null ||
        rawReplyDst == null) {
      return null;
    }

    final normOrigSrc = canonicalizeIp(rawOrigSrc);
    final normOrigDst = canonicalizeIp(rawOrigDst);
    final normReplySrc = canonicalizeIp(rawReplySrc);
    final normReplyDst = canonicalizeIp(rawReplyDst);
    if (normOrigSrc.isEmpty ||
        normOrigDst.isEmpty ||
        normReplySrc.isEmpty ||
        normReplyDst.isEmpty) {
      return null;
    }
    if (normOrigSrc == normOrigDst) return null;
    if (isNonRoutableControlIp(normOrigSrc) ||
        isNonRoutableControlIp(normOrigDst)) {
      return null;
    }

    final origBytes = int.tryParse(orig['bytes'] ?? '') ?? 0;
    final replyBytes = int.tryParse(reply['bytes'] ?? '') ?? 0;

    final origSport = orig['sport'] ?? orig['id'] ?? '';
    final origDport = orig['dport'] ?? orig['type'] ?? '';
    final replySport = reply['sport'] ?? reply['id'] ?? '';
    final replyDport = reply['dport'] ?? reply['type'] ?? '';
    final zone = reply['zone'];
    final zoneSuffix = (zone != null && zone.isNotEmpty && zone != '0')
        ? '|z$zone'
        : '';

    final flowKey =
        '$family|$protocol|$normOrigSrc|$origSport|$normOrigDst|$origDport|'
        '$normReplySrc|$replySport|$normReplyDst|$replyDport$zoneSuffix';

    return ConntrackFlow(
      flowKey: flowKey,
      protocol: protocol,
      origSrc: normOrigSrc,
      origDst: normOrigDst,
      replySrc: normReplySrc,
      replyDst: normReplyDst,
      origBytes: origBytes < 0 ? 0 : origBytes,
      replyBytes: replyBytes < 0 ? 0 : replyBytes,
    );
  }

  static int _indexOfPrefix(List<String> tokens, String prefix, int start) {
    for (int i = start; i < tokens.length; i++) {
      if (tokens[i].startsWith(prefix)) return i;
    }
    return -1;
  }

  static ({String family, String protocol}) _extractHeader(
    List<String> tokens,
    int firstSrcIdx,
  ) {
    String family = 'ipv4';
    String protocol = 'unknown';
    int startIdx = 0;

    if (firstSrcIdx > 0 && (tokens[0] == 'ipv4' || tokens[0] == 'ipv6')) {
      family = tokens[0];
      startIdx = 1;
    }

    for (int i = startIdx; i < firstSrcIdx; i++) {
      final tok = tokens[i];
      if (_alphaProtoRegex.hasMatch(tok)) {
        protocol = tok;
        break;
      }
    }
    return (family: family, protocol: protocol);
  }

  static Map<String, String> _parseTupleKv(
    List<String> tokens,
    int start,
    int end,
  ) {
    final map = <String, String>{};
    for (int i = start; i < end; i++) {
      final tok = tokens[i];
      final eq = tok.indexOf('=');
      if (eq <= 0 || eq >= tok.length - 1) continue;
      final key = tok.substring(0, eq);
      final val = tok.substring(eq + 1);
      map.putIfAbsent(key, () => val);
    }
    return map;
  }

  /// Aggregates [flows] into per-client-IP byte totals and connection counts.
  ///
  /// When [knownClientIps] is provided (canonicalized via [canonicalizeIp]),
  /// attributes both initiator flows (`origSrc`) and inbound/DNAT flows
  /// (`replySrc`), including IPv6, while optionally skipping direct client-to-
  /// router management flows matching [excludePeerIp].
  ///
  /// Without [knownClientIps], falls back to RFC-1918 LAN initiator matching
  /// (`origSrc` is private IPv4 and `origDst` is non-RFC-1918).
  static Map<String, ConntrackClientBytes> aggregateByIp(
    List<ConntrackFlow> flows, {
    Set<String>? knownClientIps,
    String? excludePeerIp,
  }) {
    final excludedPeer = excludePeerIp != null
        ? canonicalizeIp(excludePeerIp)
        : '';
    final acc = <String, ({int down, int up, int conns})>{};

    void add(String ip, int downDelta, int upDelta) {
      final prev = acc[ip];
      acc[ip] = prev == null
          ? (down: downDelta, up: upDelta, conns: 1)
          : (
              down: prev.down + downDelta,
              up: prev.up + upDelta,
              conns: prev.conns + 1,
            );
    }

    for (final flow in flows) {
      if (excludedPeer.isNotEmpty &&
          (flow.origDst == excludedPeer || flow.origSrc == excludedPeer)) {
        continue;
      }

      if (knownClientIps != null) {
        final origKnown = knownClientIps.contains(flow.origSrc);
        final replyKnown = knownClientIps.contains(flow.replySrc);
        if (origKnown) {
          add(flow.origSrc, flow.replyBytes, flow.origBytes);
        }
        if (replyKnown && flow.replySrc != flow.origSrc) {
          add(flow.replySrc, flow.origBytes, flow.replyBytes);
        }
      } else {
        if (GatewayUtils.isRfc1918Ipv4(flow.origSrc) &&
            !GatewayUtils.isRfc1918Ipv4(flow.origDst)) {
          add(flow.origSrc, flow.replyBytes, flow.origBytes);
        }
      }
    }

    return acc.map(
      (ip, t) => MapEntry(
        ip,
        ConntrackClientBytes(
          downBytes: t.down,
          upBytes: t.up,
          activeConnections: t.conns,
        ),
      ),
    );
  }
}

/// Router UCI `nlbwmon` runtime/storage configuration parsed from `uci get nlbwmon`.
class NlbwmonConfig {
  final String? databaseInterval;
  final String? commitInterval;
  final String? refreshInterval;
  final int? databaseGenerations;

  const NlbwmonConfig({
    this.databaseInterval,
    this.commitInterval,
    this.refreshInterval,
    this.databaseGenerations,
  });

  factory NlbwmonConfig.fromUciResponse(dynamic response) {
    Map? valuesMap;
    if (response is List && response.length > 1 && response[1] is Map) {
      valuesMap = (response[1] as Map)['values'] as Map?;
    } else if (response is Map) {
      valuesMap = response['values'] as Map?;
    }
    if (valuesMap == null) return const NlbwmonConfig();

    for (final entry in valuesMap.values) {
      if (entry is Map && entry['.type'] == 'nlbwmon') {
        final dbInterval = entry['database_interval']?.toString().trim();
        final commitInt = entry['commit_interval']?.toString().trim();
        final refreshInt = entry['refresh_interval']?.toString().trim();
        final gensRaw = entry['database_generations']?.toString().trim();
        return NlbwmonConfig(
          databaseInterval: (dbInterval != null && dbInterval.isNotEmpty)
              ? dbInterval
              : null,
          commitInterval: (commitInt != null && commitInt.isNotEmpty)
              ? commitInt
              : null,
          refreshInterval: (refreshInt != null && refreshInt.isNotEmpty)
              ? refreshInt
              : null,
          databaseGenerations: gensRaw != null ? int.tryParse(gensRaw) : null,
        );
      }
    }
    return const NlbwmonConfig();
  }

  static final RegExp _anchorIntervalRegex = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})/(\d+)$',
  );

  /// Computes the active accounting cycle start date (UTC calendar date) for [referenceDate]
  /// based on OpenWrt `database_interval` (`1`..`31` or `YYYY-MM-DD/N`), or null if unknown.
  DateTime? resolveCurrentCycleStart(DateTime referenceDate) {
    final raw = databaseInterval?.trim();
    if (raw == null || raw.isEmpty) return null;

    final today = DateTime.utc(
      referenceDate.year,
      referenceDate.month,
      referenceDate.day,
    );

    final dayNum = int.tryParse(raw);
    if (dayNum != null && dayNum >= 1 && dayNum <= 31) {
      final candidateThisMonth = _clampMonthDay(
        today.year,
        today.month,
        dayNum,
      );
      if (!today.isBefore(candidateThisMonth)) {
        return candidateThisMonth;
      }
      final prevMonthYear = today.month == 1 ? today.year - 1 : today.year;
      final prevMonth = today.month == 1 ? 12 : today.month - 1;
      return _clampMonthDay(prevMonthYear, prevMonth, dayNum);
    }

    final anchorMatch = _anchorIntervalRegex.firstMatch(raw);
    if (anchorMatch != null) {
      final y = int.parse(anchorMatch.group(1)!);
      final m = int.parse(anchorMatch.group(2)!);
      final d = int.parse(anchorMatch.group(3)!);
      final stepDays = int.parse(anchorMatch.group(4)!);
      if (stepDays <= 0) return null;
      final anchor = DateTime.utc(y, m, d);
      final diffDays = today.difference(anchor).inDays;
      if (diffDays < 0) return anchor;
      final cycleIndex = diffDays ~/ stepDays;
      return anchor.add(Duration(days: cycleIndex * stepDays));
    }

    return null;
  }

  /// Computes the next accounting cycle reset date (UTC calendar date) after [referenceDate].
  DateTime? resolveNextCycleStart(DateTime referenceDate) {
    final raw = databaseInterval?.trim();
    if (raw == null || raw.isEmpty) return null;
    final start = resolveCurrentCycleStart(referenceDate);
    if (start == null) return null;

    final dayNum = int.tryParse(raw);
    if (dayNum != null && dayNum >= 1 && dayNum <= 31) {
      final nextYear = start.month == 12 ? start.year + 1 : start.year;
      final nextMonth = start.month == 12 ? 1 : start.month + 1;
      return _clampMonthDay(nextYear, nextMonth, dayNum);
    }

    final anchorMatch = _anchorIntervalRegex.firstMatch(raw);
    if (anchorMatch != null) {
      final stepDays = int.parse(anchorMatch.group(4)!);
      if (stepDays > 0) {
        return start.add(Duration(days: stepDays));
      }
    }
    return null;
  }

  /// Human-readable description of the router's configured billing/accounting interval.
  String? describeCycleSchedule() {
    final raw = databaseInterval?.trim();
    if (raw == null || raw.isEmpty) return null;

    final dayNum = int.tryParse(raw);
    if (dayNum != null && dayNum >= 1 && dayNum <= 31) {
      return 'Monthly (Day $dayNum)';
    }

    final anchorMatch = _anchorIntervalRegex.firstMatch(raw);
    if (anchorMatch != null) {
      final stepDays = int.tryParse(anchorMatch.group(4)!);
      if (stepDays == 1) return 'Daily';
      if (stepDays == 7) return 'Weekly';
      if (stepDays != null && stepDays > 0) return 'Every $stepDays days';
    }
    return null;
  }

  static DateTime _clampMonthDay(int year, int month, int desiredDay) {
    final daysInMonth = DateTime.utc(year, month + 1, 0).day;
    return DateTime.utc(year, month, desiredDay.clamp(1, daysInMonth));
  }
}

/// Descriptive representation of an nlbwmon accounting cycle selectable in Usage Stats.
class NlbwmonPeriodOption {
  /// Value passed to `nlbwmon-action download -t` (`null` queries live daemon RAM).
  final String? queryPeriod;

  /// Canonical `YYYY-MM-DD` start identifier (if backed by a committed DB date).
  final String? periodKey;

  final DateTime startDate;
  final DateTime endDate;

  /// True when this represents the active, live-updating cycle (`queryPeriod == null`).
  final bool isCurrent;

  /// True when a committed `.db`/`.db.gz` file already exists on the router.
  final bool hasSavedSnapshot;

  const NlbwmonPeriodOption({
    required this.queryPeriod,
    required this.periodKey,
    required this.startDate,
    required this.endDate,
    required this.isCurrent,
    required this.hasSavedSnapshot,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is NlbwmonPeriodOption &&
        other.queryPeriod == queryPeriod &&
        other.periodKey == periodKey &&
        other.startDate == startDate &&
        other.endDate == endDate &&
        other.isCurrent == isCurrent &&
        other.hasSavedSnapshot == hasSavedSnapshot;
  }

  @override
  int get hashCode => Object.hash(
    queryPeriod,
    periodKey,
    startDate,
    endDate,
    isCurrent,
    hasSavedSnapshot,
  );

  int get dayCount {
    final s = DateTime.utc(startDate.year, startDate.month, startDate.day);
    final e = DateTime.utc(endDate.year, endDate.month, endDate.day);
    final diff = e.difference(s).inDays + 1;
    return diff < 1 ? 1 : diff;
  }

  String get formattedDateRange => formatDateRange(startDate, endDate);

  String get startIso => formatIsoDate(startDate);
  String get endIso => formatIsoDate(endDate);

  static const List<String> _monthNames = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  static String formatIsoDate(DateTime dt) {
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '${dt.year}-$m-$d';
  }

  static String formatDateRange(DateTime start, DateTime end) {
    final s = DateTime.utc(start.year, start.month, start.day);
    final e = DateTime.utc(end.year, end.month, end.day);
    final sMonth = _monthNames[s.month - 1];
    final eMonth = _monthNames[e.month - 1];

    if (s.year == e.year && s.month == e.month && s.day == e.day) {
      return '$sMonth ${s.day}, ${s.year}';
    }
    if (s.year == e.year && s.month == e.month) {
      return '$sMonth ${s.day} – ${e.day}, ${s.year}';
    }
    if (s.year == e.year) {
      return '$sMonth ${s.day} – $eMonth ${e.day}, ${s.year}';
    }
    return '$sMonth ${s.day}, ${s.year} – $eMonth ${e.day}, ${e.year}';
  }

  static DateTime? tryParseIsoDate(String raw) {
    final trimmed = raw.trim();
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(trimmed);
    if (match == null) return null;
    final y = int.parse(match.group(1)!);
    final m = int.parse(match.group(2)!);
    final d = int.parse(match.group(3)!);
    if (m < 1 || m > 12 || d < 1 || d > 31) return null;
    return DateTime.utc(y, m, d);
  }

  /// Resolves clean, deduplicated period options from OpenWrt `nlbw -c list`
  /// and optional UCI `nlbwmon` config.
  static List<NlbwmonPeriodOption> buildPeriodOptions({
    required List<String> rawPeriods,
    NlbwmonConfig? config,
    DateTime? referenceDate,
  }) {
    final nowLocal = referenceDate ?? DateTime.now();
    final today = DateTime.utc(nowLocal.year, nowLocal.month, nowLocal.day);

    final uniqueDates = <DateTime>{};
    for (final raw in rawPeriods) {
      final parsed = tryParseIsoDate(raw);
      if (parsed != null) uniqueDates.add(parsed);
    }
    final sortedDesc = uniqueDates.toList()
      ..sort((a, b) => b.compareTo(a)); // Newest first

    final expectedCurrentStart = config?.resolveCurrentCycleStart(today);

    if (sortedDesc.isEmpty) {
      final start =
          expectedCurrentStart ?? DateTime.utc(today.year, today.month, 1);
      final effectiveEnd = today.isBefore(start) ? start : today;
      return [
        NlbwmonPeriodOption(
          queryPeriod: null,
          periodKey: null,
          startDate: start,
          endDate: effectiveEnd,
          isCurrent: true,
          hasSavedSnapshot: false,
        ),
      ];
    }

    final List<NlbwmonPeriodOption> result = [];
    final bool hasUncommittedNewCycle =
        expectedCurrentStart != null &&
        sortedDesc.first.isBefore(expectedCurrentStart);

    if (hasUncommittedNewCycle) {
      final currentEnd = today.isBefore(expectedCurrentStart)
          ? expectedCurrentStart
          : today;
      result.add(
        NlbwmonPeriodOption(
          queryPeriod: null,
          periodKey: null,
          startDate: expectedCurrentStart,
          endDate: currentEnd,
          isCurrent: true,
          hasSavedSnapshot: false,
        ),
      );
      for (int i = 0; i < sortedDesc.length; i++) {
        final start = sortedDesc[i];
        final nextBoundary = i == 0 ? expectedCurrentStart : sortedDesc[i - 1];
        final candidateEnd = nextBoundary.subtract(const Duration(days: 1));
        final end = candidateEnd.isBefore(start) ? start : candidateEnd;
        final iso = formatIsoDate(start);
        result.add(
          NlbwmonPeriodOption(
            queryPeriod: iso,
            periodKey: iso,
            startDate: start,
            endDate: end,
            isCurrent: false,
            hasSavedSnapshot: true,
          ),
        );
      }
      return result;
    }

    // Standard OpenWrt layout: newest period in DB list is the active current cycle
    // and maps to `queryPeriod: null` (live daemon RAM) to avoid stale disk data.
    final activeStart = sortedDesc.first;
    final activeEnd = today.isBefore(activeStart) ? activeStart : today;
    result.add(
      NlbwmonPeriodOption(
        queryPeriod: null,
        periodKey: formatIsoDate(activeStart),
        startDate: activeStart,
        endDate: activeEnd,
        isCurrent: true,
        hasSavedSnapshot: true,
      ),
    );

    for (int i = 1; i < sortedDesc.length; i++) {
      final start = sortedDesc[i];
      final candidateEnd = sortedDesc[i - 1].subtract(const Duration(days: 1));
      final end = candidateEnd.isBefore(start) ? start : candidateEnd;
      final iso = formatIsoDate(start);
      result.add(
        NlbwmonPeriodOption(
          queryPeriod: iso,
          periodKey: iso,
          startDate: start,
          endDate: end,
          isCurrent: false,
          hasSavedSnapshot: true,
        ),
      );
    }

    return result;
  }
}
