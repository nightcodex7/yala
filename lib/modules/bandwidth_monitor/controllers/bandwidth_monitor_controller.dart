// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/models/rpc_result.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/operation_queue.dart';
import 'package:yet_another_luci_app/models/client.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import '../models/bandwidth_data.dart';

enum BandwidthSortMode { downloadSpeed, uploadSpeed, totalUsage, name, ip }

enum UsageStatsViewMode { devices, protocols }

enum UsageStatsSortMode { totalBytes, downloadBytes, uploadBytes, conns, name }

class BandwidthMonitorState {
  final bool isLoading;
  final bool isStreaming;
  final int pollingIntervalSeconds;
  final List<DeviceBandwidthItem> devices;
  final List<UsageStatsItem> usageStats;
  final BandwidthSummary summary;
  final List<RealtimeTrafficPoint> trafficHistory;
  final String trafficInterface;
  final List<String> availableInterfaces;
  final bool isNlbwmonInstalled;
  final NlbwmonReport? nlbwmonReport;
  final NlbwmonReport? usageNlbwmonReport;
  final NlbwmonConfig? nlbwmonConfig;
  final bool isUsagePeriodLoading;
  final DateTime? nlbwmonLastSyncedAt;
  final List<String> nlbwmonPeriods;
  final String? selectedPeriod;
  final String searchQuery;
  final BandwidthSortMode sortMode;
  final UsageStatsViewMode usageViewMode;
  final UsageStatsSortMode usageSortMode;
  final String usageSearchQuery;
  final String usageIpFamilyFilter;
  final String? errorMessage;

  const BandwidthMonitorState({
    this.isLoading = true,
    this.isStreaming = true,
    this.pollingIntervalSeconds = 2,
    this.devices = const [],
    this.usageStats = const [],
    this.summary = const BandwidthSummary(),
    this.trafficHistory = const [],
    this.trafficInterface = 'wan',
    this.availableInterfaces = const ['wan', 'lan'],
    this.isNlbwmonInstalled = false,
    this.nlbwmonReport,
    this.usageNlbwmonReport,
    this.nlbwmonConfig,
    this.isUsagePeriodLoading = false,
    this.nlbwmonLastSyncedAt,
    this.nlbwmonPeriods = const [],
    this.selectedPeriod,
    this.searchQuery = '',
    this.sortMode = BandwidthSortMode.name,
    this.usageViewMode = UsageStatsViewMode.devices,
    this.usageSortMode = UsageStatsSortMode.totalBytes,
    this.usageSearchQuery = '',
    this.usageIpFamilyFilter = 'all',
    this.errorMessage,
  });

  bool get isViewingLivePeriod => selectedPeriod == null;

  /// Effective report used for the Usage Stats tab (falls back to live [nlbwmonReport]).
  NlbwmonReport? get effectiveUsageReport =>
      usageNlbwmonReport ?? nlbwmonReport;

  /// Resolved accounting period choices ordered newest-first.
  List<NlbwmonPeriodOption> get periodOptions =>
      NlbwmonPeriodOption.buildPeriodOptions(
        rawPeriods: nlbwmonPeriods,
        config: nlbwmonConfig,
      );

  /// Currently active period descriptor in the Usage Stats tab.
  NlbwmonPeriodOption? get activePeriodOption {
    final options = periodOptions;
    if (options.isEmpty) return null;
    if (selectedPeriod == null) return options.first;
    for (final opt in options) {
      if (opt.queryPeriod == selectedPeriod ||
          (opt.isCurrent && opt.periodKey == selectedPeriod)) {
        return opt;
      }
    }
    return options.first;
  }

  /// Period-wide summary KPIs computed from [effectiveUsageReport] (or [usageStats]).
  UsagePeriodSummary get usagePeriodSummary {
    final report = effectiveUsageReport;
    if (report != null && report.records.isNotEmpty) {
      int down = 0;
      int up = 0;
      int conns = 0;
      int pkts = 0;
      int v4 = 0;
      int v6 = 0;
      for (final rec in report.records) {
        down += rec.rxBytes;
        up += rec.txBytes;
        conns += rec.conns;
        pkts += rec.totalPackets;
        if (rec.family == 4) v4 += rec.totalBytes;
        if (rec.family == 6) v6 += rec.totalBytes;
      }
      return UsagePeriodSummary(
        totalDownloadBytes: down,
        totalUploadBytes: up,
        totalBytes: down + up,
        totalConnections: conns,
        totalPackets: pkts,
        ipv4Bytes: v4,
        ipv6Bytes: v6,
        deviceCount: usageStats.length,
      );
    }

    int down = 0;
    int up = 0;
    int conns = 0;
    int pkts = 0;
    int v4 = 0;
    int v6 = 0;
    for (final item in usageStats) {
      down += item.downloadBytes;
      up += item.uploadBytes;
      conns += item.conns;
      pkts += item.totalPackets;
      v4 += item.ipv4Bytes;
      v6 += item.ipv6Bytes;
    }
    return UsagePeriodSummary(
      totalDownloadBytes: down,
      totalUploadBytes: up,
      totalBytes: down + up,
      totalConnections: conns,
      totalPackets: pkts,
      ipv4Bytes: v4,
      ipv6Bytes: v6,
      deviceCount: usageStats.length,
    );
  }

  /// Protocol/application breakdown sorted and filtered by [usageSearchQuery] and [usageSortMode].
  List<ProtocolUsageSummary> get filteredAndSortedProtocols {
    final report = effectiveUsageReport;
    if (report == null || report.records.isEmpty) return const [];

    // Resolve client names once for top-device attribution per protocol.
    final nameByMac = <String, String>{};
    for (final item in usageStats) {
      nameByMac[NlbwmonReport.normalizeMac(item.mac)] = item.displayName;
    }

    final accByProto = <String, _ProtoSummaryAcc>{};
    for (final rec in report.records) {
      if (usageIpFamilyFilter == 'ipv4' && rec.family != 4) continue;
      if (usageIpFamilyFilter == 'ipv6' && rec.family != 6) continue;
      final label = NlbwmonReport.resolveProtocolLabel(rec);
      final normMac = NlbwmonReport.normalizeMac(rec.mac);
      final hostName =
          nameByMac[normMac] ??
          (rec.ip?.trim().isNotEmpty == true ? rec.ip!.trim() : rec.mac);
      accByProto
          .putIfAbsent(label, () => _ProtoSummaryAcc(name: label))
          .add(rec, hostName, normMac);
    }

    final query = usageSearchQuery.trim().toLowerCase();
    final list = accByProto.values.map((a) => a.toSummary()).where((proto) {
      if (query.isEmpty) return true;
      if (proto.name.toLowerCase().contains(query)) return true;
      return proto.topDevices.any(
        (d) =>
            d.label.toLowerCase().contains(query) ||
            d.mac.toLowerCase().contains(query),
      );
    }).toList();

    switch (usageSortMode) {
      case UsageStatsSortMode.totalBytes:
        list.sort((a, b) => b.totalBytes.compareTo(a.totalBytes));
        break;
      case UsageStatsSortMode.downloadBytes:
        list.sort((a, b) => b.downloadBytes.compareTo(a.downloadBytes));
        break;
      case UsageStatsSortMode.uploadBytes:
        list.sort((a, b) => b.uploadBytes.compareTo(a.uploadBytes));
        break;
      case UsageStatsSortMode.conns:
        list.sort((a, b) => b.conns.compareTo(a.conns));
        break;
      case UsageStatsSortMode.name:
        list.sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        );
        break;
    }
    return list;
  }

  /// Usage items filtered by [usageSearchQuery], [usageIpFamilyFilter], and sorted by [usageSortMode].
  List<UsageStatsItem> filteredAndSortedUsageStats({
    required String statusFilter,
  }) {
    final query = usageSearchQuery.trim().toLowerCase();
    final filtered = usageStats.where((item) {
      if (statusFilter == 'connected' && !item.isConnected) return false;
      if (statusFilter == 'offline' && item.isConnected) return false;
      if (usageIpFamilyFilter == 'ipv4' && item.ipv4Bytes <= 0) return false;
      if (usageIpFamilyFilter == 'ipv6' && item.ipv6Bytes <= 0) return false;
      if (query.isNotEmpty) {
        final matchName = item.displayName.toLowerCase().contains(query);
        final matchMac = item.mac.toLowerCase().contains(query);
        final matchIp =
            (item.ip?.toLowerCase().contains(query) ?? false) ||
            item.ipAddresses.any((ip) => ip.toLowerCase().contains(query));
        final matchProto =
            (item.layer7?.toLowerCase().contains(query) ?? false) ||
            item.protocolBreakdown.any(
              (p) => p.name.toLowerCase().contains(query),
            );
        if (!matchName && !matchMac && !matchIp && !matchProto) return false;
      }
      return true;
    }).toList();

    switch (usageSortMode) {
      case UsageStatsSortMode.totalBytes:
        filtered.sort((a, b) {
          final cmp = b.totalBytes.compareTo(a.totalBytes);
          return cmp != 0
              ? cmp
              : a.displayName.toLowerCase().compareTo(
                  b.displayName.toLowerCase(),
                );
        });
        break;
      case UsageStatsSortMode.downloadBytes:
        filtered.sort((a, b) {
          final cmp = b.downloadBytes.compareTo(a.downloadBytes);
          return cmp != 0 ? cmp : b.totalBytes.compareTo(a.totalBytes);
        });
        break;
      case UsageStatsSortMode.uploadBytes:
        filtered.sort((a, b) {
          final cmp = b.uploadBytes.compareTo(a.uploadBytes);
          return cmp != 0 ? cmp : b.totalBytes.compareTo(a.totalBytes);
        });
        break;
      case UsageStatsSortMode.conns:
        filtered.sort((a, b) {
          final cmp = b.conns.compareTo(a.conns);
          return cmp != 0 ? cmp : b.totalBytes.compareTo(a.totalBytes);
        });
        break;
      case UsageStatsSortMode.name:
        filtered.sort(
          (a, b) => a.displayName.toLowerCase().compareTo(
            b.displayName.toLowerCase(),
          ),
        );
        break;
    }
    return filtered;
  }

  List<DeviceBandwidthItem> get filteredAndSortedDevices {
    var list = devices;
    final query = searchQuery.trim().toLowerCase();
    if (query.isNotEmpty) {
      list = list.where((item) {
        return item.displayName.toLowerCase().contains(query) ||
            item.ipAddress.contains(query) ||
            item.macAddress.toLowerCase().contains(query) ||
            (item.ssid != null && item.ssid!.toLowerCase().contains(query)) ||
            (item.topProtocol != null &&
                item.topProtocol!.toLowerCase().contains(query));
      }).toList();
    }

    final sorted = List<DeviceBandwidthItem>.from(list);
    switch (sortMode) {
      case BandwidthSortMode.downloadSpeed:
        sorted.sort((a, b) {
          final cmp = b.downloadSpeed.compareTo(a.downloadSpeed);
          if (cmp != 0) return cmp;
          return a.displayName.toLowerCase().compareTo(
            b.displayName.toLowerCase(),
          );
        });
        break;
      case BandwidthSortMode.uploadSpeed:
        sorted.sort((a, b) {
          final cmp = b.uploadSpeed.compareTo(a.uploadSpeed);
          if (cmp != 0) return cmp;
          return a.displayName.toLowerCase().compareTo(
            b.displayName.toLowerCase(),
          );
        });
        break;
      case BandwidthSortMode.totalUsage:
        sorted.sort((a, b) {
          final cmp = (b.totalDownloaded + b.totalUploaded).compareTo(
            a.totalDownloaded + a.totalUploaded,
          );
          if (cmp != 0) return cmp;
          return a.displayName.toLowerCase().compareTo(
            b.displayName.toLowerCase(),
          );
        });
        break;
      case BandwidthSortMode.name:
        sorted.sort(
          (a, b) => a.displayName.toLowerCase().compareTo(
            b.displayName.toLowerCase(),
          ),
        );
        break;
      case BandwidthSortMode.ip:
        sorted.sort((a, b) {
          final aParts = a.ipAddress
              .split('.')
              .map((p) => int.tryParse(p) ?? 0)
              .toList();
          final bParts = b.ipAddress
              .split('.')
              .map((p) => int.tryParse(p) ?? 0)
              .toList();
          for (int i = 0; i < aParts.length && i < bParts.length; i++) {
            final cmp = aParts[i].compareTo(bParts[i]);
            if (cmp != 0) return cmp;
          }
          return a.ipAddress.compareTo(b.ipAddress);
        });
        break;
    }
    return sorted;
  }

  BandwidthMonitorState copyWith({
    bool? isLoading,
    bool? isStreaming,
    int? pollingIntervalSeconds,
    List<DeviceBandwidthItem>? devices,
    List<UsageStatsItem>? usageStats,
    BandwidthSummary? summary,
    List<RealtimeTrafficPoint>? trafficHistory,
    String? trafficInterface,
    List<String>? availableInterfaces,
    bool? isNlbwmonInstalled,
    NlbwmonReport? nlbwmonReport,
    NlbwmonReport? usageNlbwmonReport,
    NlbwmonConfig? nlbwmonConfig,
    bool? isUsagePeriodLoading,
    DateTime? nlbwmonLastSyncedAt,
    List<String>? nlbwmonPeriods,
    String? selectedPeriod,
    bool clearSelectedPeriod = false,
    String? searchQuery,
    BandwidthSortMode? sortMode,
    UsageStatsViewMode? usageViewMode,
    UsageStatsSortMode? usageSortMode,
    String? usageSearchQuery,
    String? usageIpFamilyFilter,
    String? errorMessage,
    bool clearErrorMessage = false,
  }) {
    return BandwidthMonitorState(
      isLoading: isLoading ?? this.isLoading,
      isStreaming: isStreaming ?? this.isStreaming,
      pollingIntervalSeconds:
          pollingIntervalSeconds ?? this.pollingIntervalSeconds,
      devices: devices ?? this.devices,
      usageStats: usageStats ?? this.usageStats,
      summary: summary ?? this.summary,
      trafficHistory: trafficHistory ?? this.trafficHistory,
      trafficInterface: trafficInterface ?? this.trafficInterface,
      availableInterfaces: availableInterfaces ?? this.availableInterfaces,
      isNlbwmonInstalled: isNlbwmonInstalled ?? this.isNlbwmonInstalled,
      nlbwmonReport: nlbwmonReport ?? this.nlbwmonReport,
      usageNlbwmonReport: usageNlbwmonReport ?? this.usageNlbwmonReport,
      nlbwmonConfig: nlbwmonConfig ?? this.nlbwmonConfig,
      isUsagePeriodLoading: isUsagePeriodLoading ?? this.isUsagePeriodLoading,
      nlbwmonLastSyncedAt: nlbwmonLastSyncedAt ?? this.nlbwmonLastSyncedAt,
      nlbwmonPeriods: nlbwmonPeriods ?? this.nlbwmonPeriods,
      selectedPeriod: clearSelectedPeriod
          ? null
          : (selectedPeriod ?? this.selectedPeriod),
      searchQuery: searchQuery ?? this.searchQuery,
      sortMode: sortMode ?? this.sortMode,
      usageViewMode: usageViewMode ?? this.usageViewMode,
      usageSortMode: usageSortMode ?? this.usageSortMode,
      usageSearchQuery: usageSearchQuery ?? this.usageSearchQuery,
      usageIpFamilyFilter: usageIpFamilyFilter ?? this.usageIpFamilyFilter,
      errorMessage: clearErrorMessage
          ? null
          : (errorMessage ?? this.errorMessage),
    );
  }
}

class _ProtoSummaryAcc {
  final String name;
  int downloadBytes = 0;
  int uploadBytes = 0;
  int conns = 0;
  int packets = 0;
  final Map<String, ({String label, int totalBytes})> _byMac = {};

  _ProtoSummaryAcc({required this.name});

  void add(NlbwmonHostRecord rec, String hostLabel, String normMac) {
    downloadBytes += rec.rxBytes;
    uploadBytes += rec.txBytes;
    conns += rec.conns;
    packets += rec.totalPackets;
    final key = normMac.isNotEmpty ? normMac : hostLabel;
    final prev = _byMac[key];
    _byMac[key] = (
      label: prev?.label ?? hostLabel,
      totalBytes: (prev?.totalBytes ?? 0) + rec.totalBytes,
    );
  }

  ProtocolUsageSummary toSummary() {
    final top =
        _byMac.entries
            .map(
              (e) => (
                label: e.value.label,
                mac: e.key,
                totalBytes: e.value.totalBytes,
              ),
            )
            .toList()
          ..sort((a, b) => b.totalBytes.compareTo(a.totalBytes));
    return ProtocolUsageSummary(
      name: name,
      downloadBytes: downloadBytes,
      uploadBytes: uploadBytes,
      totalBytes: downloadBytes + uploadBytes,
      conns: conns,
      packets: packets,
      deviceCount: _byMac.length,
      topDevices: top.take(5).toList(),
    );
  }
}

class BandwidthMonitorController extends StateNotifier<BandwidthMonitorState> {
  final Ref _ref;
  final IApiService? _injectedApiService;
  Timer? _pollTimer;
  bool _isPolling = false;

  // Previous sample state for calculating per-device live speeds
  final Map<String, ({int downBytes, int upBytes, DateTime timestamp})>
  _previousDeviceTraffic = {};

  // Conntrack flow-level tracking state for wired / non-station-counter devices.
  // Stored as instance state (not in BandwidthMonitorState) to keep state clean.
  String? _conntrackRouterIp;
  DateTime? _prevConntrackSampleTime;
  bool _hasConntrackBaseline = false;
  bool _hasConntrackSupport = false;
  Map<String, ({int origBytes, int replyBytes})> _prevConntrackFlows = {};
  final Map<String, ({int downBytes, int upBytes})> _conntrackCumulativeByMac =
      {};
  final Map<String, ({int downBytes, int upBytes})>
  _conntrackBaseAtNlbwmonByMac = {};
  final Map<String, ({double downSpeed, double upSpeed})>
  _conntrackLiveSpeedsByMac = {};
  final Map<String, int> _conntrackActiveConnsByMac = {};
  List<ConntrackFlow>? _latestConntrackFlows;
  DateTime? _latestConntrackFetchTime;
  DateTime? _lastNlbwmonFetchTime;
  List<Client> _lastKnownClients = const [];
  ({NlbwmonReport? prevReport, NlbwmonReport newReport, bool forceReset})?
  _pendingNlbwBaseSync;

  static const double _maxPlausibleSpeedBytesPerSec = 1250000000.0; // 10 Gbps
  static const Duration _periodicNlbwmonRefreshInterval = Duration(seconds: 30);

  // Track historical peaks
  double _peakDownloadSpeed = 0.0;
  double _peakUploadSpeed = 0.0;
  final Map<String, double> _devicePeakDownload = {};
  final Map<String, double> _devicePeakUpload = {};

  BandwidthMonitorController(
    this._ref, {
    IApiService? apiService,
    bool autoStart = true,
  }) : _injectedApiService = apiService,
       super(
         BandwidthMonitorState(isLoading: autoStart, isStreaming: autoStart),
       ) {
    if (autoStart) {
      _initAndStart();
    }
  }

  AppState get _appState => _ref.read(appStateProvider);
  IApiService? get _apiService =>
      _injectedApiService ??
      _appState.apiService ??
      (_appState.reviewerModeEnabled ? MockApiService() : null);

  String? get _ip =>
      _appState.selectedRouter?.ipAddress ??
      (_appState.reviewerModeEnabled
          ? '192.168.1.1'
          : (_injectedApiService != null ? '192.168.1.1' : null));
  String? get _sysauth =>
      _appState.sysauth ??
      (_appState.reviewerModeEnabled
          ? 'mock_auth_token'
          : (_injectedApiService != null ? 'mock_auth_token' : null));
  bool get _useHttps => _appState.selectedRouter?.useHttps ?? false;

  void _initAndStart() {
    refreshData();
    startStreaming();
  }

  void startStreaming() {
    _pollTimer?.cancel();
    state = state.copyWith(isStreaming: true);
    _pollTimer = Timer.periodic(
      Duration(seconds: state.pollingIntervalSeconds),
      (_) => pollTick(),
    );
  }

  void pauseStreaming() {
    _pollTimer?.cancel();
    _pollTimer = null;
    state = state.copyWith(isStreaming: false);
  }

  void toggleStreaming() {
    if (state.isStreaming) {
      pauseStreaming();
    } else {
      startStreaming();
    }
  }

  void setPollingInterval(int seconds) {
    final clamped = seconds.clamp(1, 10);
    if (state.pollingIntervalSeconds == clamped) return;
    state = state.copyWith(pollingIntervalSeconds: clamped);
    if (state.isStreaming) {
      startStreaming();
    }
  }

  void setSearchQuery(String query) {
    state = state.copyWith(searchQuery: query);
  }

  void setSortMode(BandwidthSortMode mode) {
    state = state.copyWith(sortMode: mode);
  }

  void setUsageViewMode(UsageStatsViewMode mode) {
    if (state.usageViewMode == mode) return;
    state = state.copyWith(usageViewMode: mode);
  }

  void setUsageSortMode(UsageStatsSortMode mode) {
    if (state.usageSortMode == mode) return;
    state = state.copyWith(usageSortMode: mode);
  }

  void setUsageSearchQuery(String query) {
    if (state.usageSearchQuery == query) return;
    state = state.copyWith(usageSearchQuery: query);
  }

  void setUsageIpFamilyFilter(String familyFilter) {
    if (state.usageIpFamilyFilter == familyFilter) return;
    state = state.copyWith(usageIpFamilyFilter: familyFilter);
  }

  void setTrafficInterface(String iface) {
    if (state.trafficInterface == iface) return;
    state = state.copyWith(trafficInterface: iface, trafficHistory: const []);
    _fetchTrafficHistory();
  }

  Future<void> setSelectedPeriod(String? period) async {
    final normalizedPeriod = _normalizeSelectablePeriod(period);
    state = state.copyWith(
      selectedPeriod: normalizedPeriod,
      clearSelectedPeriod: normalizedPeriod == null,
      isUsagePeriodLoading: true,
    );

    if (normalizedPeriod == null) {
      await _fetchNlbwmonData(forceBaseReset: true);
      if (!mounted) return;
      final usageList = buildUsageStats(
        report: state.effectiveUsageReport,
        rawClients: _lastKnownClients,
        includeLiveSessionClients: true,
      );
      state = state.copyWith(
        usageStats: usageList,
        isUsagePeriodLoading: false,
      );
      return;
    }

    final report = await _fetchUsageReportForPeriod(normalizedPeriod);
    if (!mounted || state.selectedPeriod != normalizedPeriod) return;

    final usageList = buildUsageStats(
      report: report,
      rawClients: _lastKnownClients,
      includeLiveSessionClients: false,
    );
    state = state.copyWith(
      usageNlbwmonReport:
          report ?? const NlbwmonReport(columns: [], records: []),
      usageStats: usageList,
      isUsagePeriodLoading: false,
    );
  }

  String? _normalizeSelectablePeriod(String? period) {
    if (period == null || period.trim().isEmpty) return null;
    final trimmed = period.trim();
    final options = state.periodOptions;
    if (options.isNotEmpty &&
        options.first.isCurrent &&
        options.first.periodKey == trimmed) {
      return null;
    }
    return trimmed;
  }

  String _resolveDeviceForInterface(String logicalIface) {
    // Check dashboard data for network interface mapping
    final dashboardData = _appState.dashboardData;
    if (dashboardData != null) {
      final rawNet = dashboardData['network'];
      if (rawNet is Map) {
        // Pass 1: exact match
        for (final entry in rawNet.entries) {
          if (entry.key.toString() == logicalIface) {
            final val = entry.value;
            if (val is Map) {
              final dev = val['device'] ?? val['l3_device'];
              if (dev != null && dev.toString().isNotEmpty) {
                return dev.toString();
              }
            }
          }
        }
        // Pass 2: prefix/substring match
        for (final entry in rawNet.entries) {
          final k = entry.key.toString().toLowerCase();
          if ((logicalIface == 'wan' && k.startsWith('wan')) ||
              (logicalIface == 'lan' && k.startsWith('lan'))) {
            final val = entry.value;
            if (val is Map) {
              final dev = val['device'] ?? val['l3_device'];
              if (dev != null && dev.toString().isNotEmpty) {
                return dev.toString();
              }
            }
          }
        }
      }
    }
    // Standard defaults on OpenWrt
    if (logicalIface == 'lan') return 'br-lan';
    if (logicalIface == 'wan') return 'eth1';
    return logicalIface;
  }

  void _resetConntrackTracking({String? routerIp}) {
    _conntrackRouterIp = routerIp;
    _prevConntrackSampleTime = null;
    _hasConntrackBaseline = false;
    _hasConntrackSupport = false;
    _prevConntrackFlows = {};
    _conntrackCumulativeByMac.clear();
    _conntrackBaseAtNlbwmonByMac.clear();
    _conntrackLiveSpeedsByMac.clear();
    _conntrackActiveConnsByMac.clear();
    _latestConntrackFlows = null;
    _latestConntrackFetchTime = null;
    _lastNlbwmonFetchTime = null;
    _pendingNlbwBaseSync = null;
  }

  static int _counterDelta(int current, int previous) {
    if (current >= previous) {
      return current - previous;
    }
    if (previous > 0x7FFFFFFF && current < 0x20000000) {
      return (4294967296 - previous) + current;
    }
    return 0;
  }

  static int _flowCounterDelta(int current, int previous) {
    if (current >= previous) {
      return current - previous;
    }
    if (previous > 0x7FFFFFFF && current < 0x20000000) {
      return (4294967296 - previous) + current;
    }
    // Same 5-tuple was likely reused by a newly opened flow with lower byte count.
    return current;
  }

  ({double downSpeed, double upSpeed}) _computeDeltaSpeeds({
    required String mac,
    required int downBytes,
    required int upBytes,
    required DateTime now,
    double? fallbackDownSpeed,
    double? fallbackUpSpeed,
  }) {
    double downSpeed = 0.0;
    double upSpeed = 0.0;

    final prev = _previousDeviceTraffic[mac];
    if (prev != null && (downBytes > 0 || upBytes > 0)) {
      final deltaSeconds =
          now.difference(prev.timestamp).inMilliseconds / 1000.0;
      if (deltaSeconds >= 0.4 && deltaSeconds <= 60.0) {
        final dDown = _counterDelta(downBytes, prev.downBytes);
        final dUp = _counterDelta(upBytes, prev.upBytes);
        downSpeed = dDown / deltaSeconds;
        upSpeed = dUp / deltaSeconds;
      }
    } else if (prev == null) {
      if (fallbackDownSpeed != null) {
        downSpeed = fallbackDownSpeed;
      }
      if (fallbackUpSpeed != null) {
        upSpeed = fallbackUpSpeed;
      }
    }

    if (downSpeed > _maxPlausibleSpeedBytesPerSec) downSpeed = 0.0;
    if (upSpeed > _maxPlausibleSpeedBytesPerSec) upSpeed = 0.0;
    return (downSpeed: max(0.0, downSpeed), upSpeed: max(0.0, upSpeed));
  }

  bool _shouldRefreshNlbwmonPeriodic(DateTime now) {
    if (!state.isNlbwmonInstalled) return false;
    final last = _lastNlbwmonFetchTime;
    if (last == null) return true;
    return now.difference(last) >= _periodicNlbwmonRefreshInterval;
  }

  Future<({List<Client>? clients, String? error})> _safeFetchClients() async {
    try {
      final clients = await _appState.fetchClientsForSelectedRouter();
      return (clients: clients, error: null);
    } catch (e) {
      return (clients: null, error: e.toString());
    }
  }

  Future<void> _fetchConntrackAndDevices({
    bool refreshNlbwmonIfDue = false,
  }) async {
    // Run conntrack fetch and client discovery concurrently so slow ARP/wireless
    // probes do not stall conntrack sampling intervals.
    final (_, clientResult) = await (
      _fetchConntrackSamples(),
      _safeFetchClients(),
    ).wait;
    if (!mounted) return;
    if (refreshNlbwmonIfDue && _shouldRefreshNlbwmonPeriodic(DateTime.now())) {
      await _fetchNlbwmonData();
      if (!mounted) return;
    }
    if (clientResult.clients == null) {
      _latestConntrackFlows = null;
      _latestConntrackFetchTime = null;
      if (clientResult.error != null) {
        state = state.copyWith(errorMessage: clientResult.error);
      }
      return;
    }
    await _fetchConnectedDevices(prefetchedClients: clientResult.clients);
  }

  Future<void> pollTick() async {
    if (_isPolling) return;
    _isPolling = true;
    try {
      final currentIp = _ip;
      if (currentIp != _conntrackRouterIp) {
        _resetConntrackTracking(routerIp: currentIp);
      }
      await _fetchConntrackAndDevices(refreshNlbwmonIfDue: true);
    } finally {
      _isPolling = false;
    }
  }

  Future<void> refreshData() async {
    if (!mounted || _isPolling) return;
    _isPolling = true;
    try {
      final currentIp = _ip;
      if (currentIp != _conntrackRouterIp) {
        _resetConntrackTracking(routerIp: currentIp);
      }
      state = state.copyWith(isLoading: state.devices.isEmpty);
      await _checkNlbwmon();
      if (!mounted) return;
      if (state.isNlbwmonInstalled) {
        await _fetchNlbwmonData(forceBaseReset: true);
        if (!mounted) return;
        final activePeriod = state.selectedPeriod;
        if (activePeriod != null) {
          final usageReport = await _fetchUsageReportForPeriod(activePeriod);
          if (!mounted) return;
          if (state.selectedPeriod == activePeriod && usageReport != null) {
            state = state.copyWith(usageNlbwmonReport: usageReport);
          }
        }
      }
      if (!mounted) return;
      await _fetchConntrackAndDevices();
      if (!mounted) return;
      state = state.copyWith(isLoading: false);
    } finally {
      _isPolling = false;
    }
  }

  /// Installs `luci-app-nlbwmon` safely under a router-exclusive lock, pausing
  /// live polling during installation and automatically refreshing feed indexes
  /// once if the local package list cache is empty/stale.
  Future<RpcResult<String>> installNlbwmonPackage({
    VoidCallback? onUpdatingPackageLists,
    VoidCallback? onInstallingPackage,
    @visibleForTesting
    Future<RpcResult<String>> Function(String pkg)? packageInstallerOverride,
    @visibleForTesting
    Future<RpcResult<String>> Function()? packageListUpdaterOverride,
  }) async {
    const packageName = 'luci-app-nlbwmon';
    final appState = _appState;
    final routerId = appState.selectedRouter?.id ?? 'default';
    final wasStreaming = state.isStreaming;

    _pollTimer?.cancel();
    _pollTimer = null;

    try {
      return await RouterScopedOperationQueue.instance
          .runLocked<RpcResult<String>>(
            routerId: routerId,
            domain: '*',
            timeout: const Duration(seconds: 15),
            action: () async {
              Future<RpcResult<String>> runInstall() {
                if (packageInstallerOverride != null) {
                  return packageInstallerOverride(packageName);
                }
                return appState.installPackage(packageName);
              }

              Future<RpcResult<String>> runUpdate() {
                if (packageListUpdaterOverride != null) {
                  return packageListUpdaterOverride();
                }
                return appState.updatePackageLists();
              }

              var res = await runInstall();
              if (!res.isSuccess &&
                  !res.isInsufficientStorage &&
                  !res.isMemoryExhausted &&
                  !res.isPermissionDenied &&
                  !((res.errorMessage ?? '').toLowerCase().contains(
                    'read-only file system',
                  )) &&
                  res.isMissingPackageIndex) {
                onUpdatingPackageLists?.call();
                final updateRes = await runUpdate();
                if (!updateRes.isSuccess) {
                  return updateRes;
                }
                onInstallingPackage?.call();
                res = await runInstall();
              }

              if (res.isSuccess) {
                try {
                  await appState.redetectCapabilities();
                } catch (_) {}
                for (int i = 0; i < 20 && _isPolling; i++) {
                  await Future<void>.delayed(const Duration(milliseconds: 50));
                }
                await refreshData();
              }
              return res;
            },
          );
    } catch (e) {
      return RpcResult.failed(e.toString());
    } finally {
      if (mounted && wasStreaming && _pollTimer == null) {
        startStreaming();
      }
    }
  }

  Future<void> _fetchConntrackSamples() async {
    final ip = _ip;
    final auth = _sysauth;
    final api = _apiService;
    if (ip == null || auth == null || api == null) {
      _latestConntrackFlows = null;
      _latestConntrackFetchTime = null;
      return;
    }

    try {
      final flows = await api.fetchConntrackFlows(ip, auth, _useHttps);
      if (!mounted) return;
      if (flows != null) {
        _latestConntrackFlows = flows;
        _latestConntrackFetchTime = DateTime.now();
        _hasConntrackSupport = true;
      } else {
        // Preserve previous flow baseline and timestamps on transient errors.
        _latestConntrackFlows = null;
        _latestConntrackFetchTime = null;
      }
    } catch (_) {
      _latestConntrackFlows = null;
      _latestConntrackFetchTime = null;
    }
  }

  Future<void> _checkNlbwmon() async {
    final ip = _ip;
    final auth = _sysauth;
    final api = _apiService;
    if (ip == null || auth == null || api == null) return;

    try {
      final isInstalled = await api.checkNlbwmonInstalled(ip, auth, _useHttps);
      if (!mounted) return;
      List<String> periods = const [];
      NlbwmonConfig? config;
      if (isInstalled) {
        periods = await api.fetchNlbwmonPeriods(ip, auth, _useHttps);
        try {
          final uciRes = await api.call(
            ip,
            auth,
            _useHttps,
            object: 'uci',
            method: 'get',
            params: {'config': 'nlbwmon'},
          );
          final parsedCfg = NlbwmonConfig.fromUciResponse(uciRes);
          if (parsedCfg.databaseInterval != null ||
              parsedCfg.commitInterval != null ||
              parsedCfg.refreshInterval != null ||
              parsedCfg.databaseGenerations != null) {
            config = parsedCfg;
          }
        } catch (_) {}
      }
      if (!mounted) return;
      final normalizedSelected = _normalizeSelectablePeriodWith(
        state.selectedPeriod,
        periods,
        config,
      );
      state = state.copyWith(
        isNlbwmonInstalled: isInstalled,
        nlbwmonPeriods: periods,
        nlbwmonConfig: config,
        selectedPeriod: normalizedSelected,
        clearSelectedPeriod: normalizedSelected == null,
      );
    } catch (_) {}
  }

  String? _normalizeSelectablePeriodWith(
    String? period,
    List<String> periods,
    NlbwmonConfig? config,
  ) {
    if (period == null || period.trim().isEmpty) return null;
    final trimmed = period.trim();
    final options = NlbwmonPeriodOption.buildPeriodOptions(
      rawPeriods: periods,
      config: config,
    );
    if (options.isNotEmpty &&
        options.first.isCurrent &&
        options.first.periodKey == trimmed) {
      return null;
    }
    return trimmed;
  }

  Future<NlbwmonReport?> _fetchUsageReportForPeriod(String? period) async {
    final ip = _ip;
    final auth = _sysauth;
    final api = _apiService;
    if (ip == null ||
        auth == null ||
        api == null ||
        !state.isNlbwmonInstalled) {
      return null;
    }
    try {
      return await api.fetchNlbwmonData(
        ip,
        auth,
        _useHttps,
        groupBy: 'family,mac,ip,layer7',
        period: period,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _fetchNlbwmonData({bool forceBaseReset = false}) async {
    if (!mounted) return;
    final ip = _ip;
    final auth = _sysauth;
    final api = _apiService;
    if (ip == null ||
        auth == null ||
        api == null ||
        !state.isNlbwmonInstalled) {
      return;
    }

    try {
      final prevReport = state.nlbwmonReport;
      // Always query the active/live daemon cycle (`period: null`) for Live Devices
      // so browsing archived periods in Usage Stats never alters live baselines.
      final report = await api.fetchNlbwmonData(
        ip,
        auth,
        _useHttps,
        groupBy: 'family,mac,ip,layer7',
        period: null,
      );
      if (!mounted) return;
      final now = DateTime.now();
      _lastNlbwmonFetchTime = now;
      if (report != null) {
        _pendingNlbwBaseSync = (
          prevReport: prevReport,
          newReport: report,
          forceReset: forceBaseReset,
        );
      }
      state = state.copyWith(
        nlbwmonReport: report,
        usageNlbwmonReport: state.selectedPeriod == null ? report : null,
        nlbwmonLastSyncedAt: now,
      );
    } catch (_) {}
  }

  void _syncNlbwmonConntrackBase({
    required NlbwmonReport? prevReport,
    required NlbwmonReport newReport,
    required bool forceReset,
  }) {
    if (forceReset) {
      _conntrackBaseAtNlbwmonByMac.clear();
      return;
    }
    final prevByMac = <String, NlbwmonHostRecord>{};
    if (prevReport != null) {
      for (final rec in prevReport.aggregatedByMac) {
        prevByMac[NlbwmonReport.normalizeMac(rec.mac)] = rec;
      }
    }
    for (final rec in newReport.aggregatedByMac) {
      final mac = NlbwmonReport.normalizeMac(rec.mac);
      final prevRec = prevByMac[mac];
      final accum = _conntrackCumulativeByMac[mac];
      if (accum == null) {
        _conntrackBaseAtNlbwmonByMac.remove(mac);
        continue;
      }
      final existingBase = _conntrackBaseAtNlbwmonByMac[mac];
      final downUpdated = prevRec == null || rec.rxBytes > prevRec.rxBytes;
      final upUpdated = prevRec == null || rec.txBytes > prevRec.txBytes;
      _conntrackBaseAtNlbwmonByMac[mac] = (
        downBytes: downUpdated
            ? accum.downBytes
            : (existingBase?.downBytes ?? accum.downBytes),
        upBytes: upUpdated
            ? accum.upBytes
            : (existingBase?.upBytes ?? accum.upBytes),
      );
    }
  }

  Future<void> _fetchTrafficHistory() async {
    if (!mounted) return;
    final ip = _ip;
    final auth = _sysauth;
    final api = _apiService;
    if (ip == null || auth == null || api == null) return;

    try {
      final deviceName = _resolveDeviceForInterface(state.trafficInterface);
      final history = await api.fetchRealtimeStats(
        ip,
        auth,
        _useHttps,
        mode: 'interface',
        device: deviceName,
      );
      if (!mounted) return;
      if (history.isNotEmpty) {
        state = state.copyWith(trafficHistory: history);
      }
    } catch (_) {}
  }

  Map<String, String> _buildClientIpToMacMap(List<Client> activeClients) {
    final map = <String, String>{};
    for (final client in activeClients) {
      final mac = client.normalizedMac;
      if (mac.isEmpty) continue;
      final ipv4 = ConntrackFlow.canonicalizeIp(client.ipAddress);
      if (ipv4.isNotEmpty && !ConntrackFlow.isNonRoutableControlIp(ipv4)) {
        map.putIfAbsent(ipv4, () => mac);
      }
      final v6List = client.ipv6Addresses;
      if (v6List != null) {
        for (final rawV6 in v6List) {
          final ipv6 = ConntrackFlow.canonicalizeIp(rawV6);
          if (ipv6.isNotEmpty && !ConntrackFlow.isNonRoutableControlIp(ipv6)) {
            map.putIfAbsent(ipv6, () => mac);
          }
        }
      }
    }
    return map;
  }

  /// Diffs the latest conntrack 5-tuple snapshot against the prior snapshot,
  /// updating monotonic per-MAC cumulative totals, live rates, and connection counts.
  void _reconcileConntrackSample({
    required List<ConntrackFlow> flows,
    required DateTime fetchTime,
    required Map<String, String> clientIpToMac,
    String? excludePeerIp,
  }) {
    final prevTime = _prevConntrackSampleTime;
    final double dt = (_hasConntrackBaseline && prevTime != null)
        ? fetchTime.difference(prevTime).inMilliseconds / 1000.0
        : -1.0;
    final bool validInterval = _hasConntrackBaseline && dt >= 0.4 && dt <= 60.0;
    final excludedPeer = excludePeerIp != null
        ? ConntrackFlow.canonicalizeIp(excludePeerIp)
        : '';

    final nextPrevFlows = <String, ({int origBytes, int replyBytes})>{};
    final deltaDownByMac = <String, int>{};
    final deltaUpByMac = <String, int>{};
    final connsByMac = <String, int>{};

    for (final flow in flows) {
      if (excludedPeer.isNotEmpty &&
          (flow.origDst == excludedPeer || flow.origSrc == excludedPeer)) {
        continue;
      }

      nextPrevFlows[flow.flowKey] = (
        origBytes: flow.origBytes,
        replyBytes: flow.replyBytes,
      );

      final origMac = clientIpToMac[flow.origSrc];
      final replyMac = clientIpToMac[flow.replySrc];
      if (origMac == null && replyMac == null) continue;

      final int dOrig;
      final int dReply;
      if (!_hasConntrackBaseline) {
        dOrig = flow.origBytes;
        dReply = flow.replyBytes;
      } else {
        final prevFlow = _prevConntrackFlows[flow.flowKey];
        if (prevFlow == null) {
          dOrig = flow.origBytes;
          dReply = flow.replyBytes;
        } else {
          dOrig = _flowCounterDelta(flow.origBytes, prevFlow.origBytes);
          dReply = _flowCounterDelta(flow.replyBytes, prevFlow.replyBytes);
        }
      }

      if (origMac != null) {
        connsByMac[origMac] = (connsByMac[origMac] ?? 0) + 1;
        deltaDownByMac[origMac] = (deltaDownByMac[origMac] ?? 0) + dReply;
        deltaUpByMac[origMac] = (deltaUpByMac[origMac] ?? 0) + dOrig;
      }
      if (replyMac != null && replyMac != origMac) {
        connsByMac[replyMac] = (connsByMac[replyMac] ?? 0) + 1;
        deltaDownByMac[replyMac] = (deltaDownByMac[replyMac] ?? 0) + dOrig;
        deltaUpByMac[replyMac] = (deltaUpByMac[replyMac] ?? 0) + dReply;
      }
    }

    _conntrackActiveConnsByMac
      ..clear()
      ..addAll(connsByMac);
    _conntrackLiveSpeedsByMac.clear();

    final affectedMacs = <String>{...deltaDownByMac.keys, ...deltaUpByMac.keys};
    for (final mac in affectedMacs) {
      final dDown = deltaDownByMac[mac] ?? 0;
      final dUp = deltaUpByMac[mac] ?? 0;
      final prevAccum = _conntrackCumulativeByMac[mac];
      _conntrackCumulativeByMac[mac] = (
        downBytes: (prevAccum?.downBytes ?? 0) + dDown,
        upBytes: (prevAccum?.upBytes ?? 0) + dUp,
      );

      if (validInterval) {
        var downSpeed = dDown / dt;
        var upSpeed = dUp / dt;
        if (downSpeed > _maxPlausibleSpeedBytesPerSec) downSpeed = 0.0;
        if (upSpeed > _maxPlausibleSpeedBytesPerSec) upSpeed = 0.0;
        _conntrackLiveSpeedsByMac[mac] = (
          downSpeed: max(0.0, downSpeed),
          upSpeed: max(0.0, upSpeed),
        );
      }
    }

    _prevConntrackFlows = nextPrevFlows;
    _prevConntrackSampleTime = fetchTime;
    _hasConntrackBaseline = true;
  }

  Future<void> _fetchConnectedDevices({List<Client>? prefetchedClients}) async {
    try {
      final rawClients =
          prefetchedClients ?? await _appState.fetchClientsForSelectedRouter();
      if (!mounted) return;
      _lastKnownClients = rawClients;
      final now = DateTime.now();

      // Check if we have nlbwmon report to enrich clients with active connections & layer7
      final nlbwMap = <String, NlbwmonHostRecord>{};
      if (state.nlbwmonReport != null) {
        for (final rec in state.nlbwmonReport!.aggregatedByMac) {
          nlbwMap[NlbwmonReport.normalizeMac(rec.mac)] = rec;
        }
      }

      double currentTotalDown = 0.0;
      double currentTotalUp = 0.0;
      int totalBytesDown = 0;
      int totalBytesUp = 0;
      int activeTrafficCount = 0;

      final items = <DeviceBandwidthItem>[];

      // Only include actively connected clients in the live bandwidth monitor
      final activeClients = rawClients.where((c) => c.isConnected).toList();
      final activeMacs = activeClients.map((c) => c.normalizedMac).toSet();
      _previousDeviceTraffic.removeWhere((mac, _) => !activeMacs.contains(mac));
      _conntrackCumulativeByMac.removeWhere(
        (mac, _) => !activeMacs.contains(mac),
      );
      _conntrackBaseAtNlbwmonByMac.removeWhere(
        (mac, _) => !activeMacs.contains(mac),
      );

      bool conntrackUpdatedThisPass = false;
      final pendingFlows = _latestConntrackFlows;
      final pendingFetchTime = _latestConntrackFetchTime;
      _latestConntrackFlows = null;
      _latestConntrackFetchTime = null;
      if (pendingFlows != null && pendingFetchTime != null) {
        final clientIpToMac = _buildClientIpToMacMap(activeClients);
        _reconcileConntrackSample(
          flows: pendingFlows,
          fetchTime: pendingFetchTime,
          clientIpToMac: clientIpToMac,
          excludePeerIp: _ip,
        );
        conntrackUpdatedThisPass = true;
      } else {
        _conntrackLiveSpeedsByMac.clear();
      }

      final pendingSync = _pendingNlbwBaseSync;
      _pendingNlbwBaseSync = null;
      if (pendingSync != null) {
        _syncNlbwmonConntrackBase(
          prevReport: pendingSync.prevReport,
          newReport: pendingSync.newReport,
          forceReset: pendingSync.forceReset,
        );
      }

      for (final client in activeClients) {
        final mac = client.normalizedMac;
        final nlbwRec = nlbwMap[mac];

        final isWireless =
            client.connectionType == ConnectionType.wireless ||
            client.rxBytes != null ||
            client.txBytes != null;

        final int downBytes;
        final int upBytes;
        double downSpeed = 0.0;
        double upSpeed = 0.0;

        if (isWireless) {
          // For wireless stations: AP tx is client download, AP rx is client upload.
          // If nlbwmon fallback is needed (host perspective): host rx is download, host tx is upload.
          downBytes = client.txBytes ?? nlbwRec?.rxBytes ?? 0;
          upBytes = client.rxBytes ?? nlbwRec?.txBytes ?? 0;

          final speeds = _computeDeltaSpeeds(
            mac: mac,
            downBytes: downBytes,
            upBytes: upBytes,
            now: now,
            fallbackDownSpeed: client.txSpeed,
            fallbackUpSpeed: client.rxSpeed,
          );
          downSpeed = speeds.downSpeed;
          upSpeed = speeds.upSpeed;
        } else if (_hasConntrackSupport) {
          final accum = _conntrackCumulativeByMac[mac];
          final ctDown = accum?.downBytes ?? 0;
          final ctUp = accum?.upBytes ?? 0;

          if (nlbwRec != null) {
            final base = _conntrackBaseAtNlbwmonByMac.putIfAbsent(
              mac,
              () => (downBytes: ctDown, upBytes: ctUp),
            );
            downBytes = nlbwRec.rxBytes + max(0, ctDown - base.downBytes);
            upBytes = nlbwRec.txBytes + max(0, ctUp - base.upBytes);
          } else {
            downBytes = ctDown;
            upBytes = ctUp;
          }

          if (conntrackUpdatedThisPass) {
            final ctSpeed = _conntrackLiveSpeedsByMac[mac];
            downSpeed = ctSpeed?.downSpeed ?? 0.0;
            upSpeed = ctSpeed?.upSpeed ?? 0.0;
          }
        } else {
          // Conntrack unavailable: fall back to nlbwmon (host perspective: rx = download, tx = upload).
          downBytes = nlbwRec?.rxBytes ?? 0;
          upBytes = nlbwRec?.txBytes ?? 0;

          final speeds = _computeDeltaSpeeds(
            mac: mac,
            downBytes: downBytes,
            upBytes: upBytes,
            now: now,
          );
          downSpeed = speeds.downSpeed;
          upSpeed = speeds.upSpeed;
        }

        totalBytesDown += downBytes;
        totalBytesUp += upBytes;

        // Record for next cycle
        _previousDeviceTraffic[mac] = (
          downBytes: downBytes,
          upBytes: upBytes,
          timestamp: now,
        );

        // Update peak speeds
        final currentPeakDown = max(_devicePeakDownload[mac] ?? 0.0, downSpeed);
        final currentPeakUp = max(_devicePeakUpload[mac] ?? 0.0, upSpeed);
        _devicePeakDownload[mac] = currentPeakDown;
        _devicePeakUpload[mac] = currentPeakUp;

        if (downSpeed > 512 || upSpeed > 512) {
          activeTrafficCount++;
        }

        currentTotalDown += downSpeed;
        currentTotalUp += upSpeed;

        final int? resolvedActiveConns =
            nlbwRec?.conns ??
            (!isWireless && _hasConntrackSupport
                ? _conntrackActiveConnsByMac[mac]
                : null);

        items.add(
          DeviceBandwidthItem(
            client: client,
            downloadSpeed: downSpeed,
            uploadSpeed: upSpeed,
            totalDownloaded: downBytes,
            totalUploaded: upBytes,
            peakDownloadSpeed: currentPeakDown,
            peakUploadSpeed: currentPeakUp,
            activeConnections: resolvedActiveConns,
            topProtocol: nlbwRec?.layer7,
          ),
        );
      }

      _peakDownloadSpeed = max(_peakDownloadSpeed, currentTotalDown);
      _peakUploadSpeed = max(_peakUploadSpeed, currentTotalUp);

      final summary = BandwidthSummary(
        totalDownloadSpeed: currentTotalDown,
        totalUploadSpeed: currentTotalUp,
        peakDownloadSpeed: _peakDownloadSpeed,
        peakUploadSpeed: _peakUploadSpeed,
        totalSessionDownload: totalBytesDown,
        totalSessionUpload: totalBytesUp,
        connectedDevicesCount: activeClients.length,
        activeTrafficDevicesCount: activeTrafficCount,
      );

      // Build comprehensive usage stats for the active period in Usage Stats tab.
      final usageStatsList = buildUsageStats(
        report: state.effectiveUsageReport,
        rawClients: rawClients,
        includeLiveSessionClients: state.selectedPeriod == null,
      );

      if (!mounted) return;
      state = state.copyWith(
        devices: items,
        usageStats: usageStatsList,
        summary: summary,
      );
    } catch (e) {
      if (!mounted) return;
      state = state.copyWith(errorMessage: e.toString());
    }
  }

  /// Consolidates multi-dimensional [report] rows (`family,mac,ip,layer7`)
  /// into per-host [UsageStatsItem] records enriched with friendly names and
  /// per-protocol breakdowns. Only merges non-nlbwmon live session traffic when
  /// [includeLiveSessionClients] is true so archived cycles remain uncontaminated.
  List<UsageStatsItem> buildUsageStats({
    required NlbwmonReport? report,
    required List<Client> rawClients,
    required bool includeLiveSessionClients,
  }) {
    final clientByMac = <String, Client>{};
    final clientByIp = <String, Client>{};
    for (final c in rawClients) {
      final norm = c.normalizedMac;
      if (norm.isNotEmpty) clientByMac[norm] = c;
      if (c.ipAddress.trim().isNotEmpty) clientByIp[c.ipAddress.trim()] = c;
    }

    final accByKey = <String, _UsageHostAcc>{};
    final seenMacs = <String>{};

    if (report != null) {
      for (final rec in report.records) {
        final macNorm = NlbwmonReport.normalizeMac(rec.mac);
        final isZeroMac = macNorm.isEmpty || macNorm == '00:00:00:00:00:00';
        final recIp = rec.ip?.trim();
        final key = isZeroMac
            ? 'UNMAPPED|${recIp != null && recIp.isNotEmpty ? recIp : macNorm}'
            : macNorm;
        if (!isZeroMac) seenMacs.add(macNorm);

        accByKey
            .putIfAbsent(
              key,
              () => _UsageHostAcc(
                mac: macNorm.isNotEmpty ? macNorm : rec.mac,
                isZeroMac: isZeroMac,
              ),
            )
            .add(rec);
      }
    }

    final usageStatsList = <UsageStatsItem>[];
    for (final acc in accByKey.values) {
      Client? matchingClient;
      if (!acc.isZeroMac) {
        matchingClient = clientByMac[acc.mac];
      }
      if (matchingClient == null) {
        for (final ip in acc.ipAddresses) {
          matchingClient = clientByIp[ip];
          if (matchingClient != null) break;
        }
      }

      final primaryIp = acc.primaryIp ?? matchingClient?.ipAddress;
      final String displayName;
      if (matchingClient != null) {
        displayName = matchingClient.displayName;
      } else if (acc.isZeroMac) {
        displayName = primaryIp ?? 'Router / System';
      } else {
        displayName = primaryIp ?? acc.mac;
      }

      usageStatsList.add(
        acc.toItem(
          displayName: displayName,
          primaryIp: primaryIp,
          isConnected: matchingClient?.isConnected ?? false,
          connectionType:
              matchingClient?.connectionType ?? ConnectionType.unknown,
        ),
      );
    }

    if (includeLiveSessionClients) {
      for (final client in rawClients) {
        final macNorm = client.normalizedMac;
        if (seenMacs.contains(macNorm)) continue;

        final isWireless =
            client.connectionType == ConnectionType.wireless ||
            client.rxBytes != null ||
            client.txBytes != null;
        final ctTotals = (!isWireless && client.isConnected)
            ? _conntrackCumulativeByMac[macNorm]
            : null;
        final int downBytes = isWireless
            ? (client.txBytes ?? 0)
            : (client.rxBytes ?? ctTotals?.downBytes ?? 0);
        final int upBytes = isWireless
            ? (client.rxBytes ?? 0)
            : (client.txBytes ?? ctTotals?.upBytes ?? 0);
        final totalBytes = downBytes + upBytes;
        final connsCount =
            (!isWireless && client.isConnected && _hasConntrackSupport)
            ? (_conntrackActiveConnsByMac[macNorm] ?? 0)
            : 0;

        if (totalBytes > 0 || !client.isConnected || client.isStaticLease) {
          usageStatsList.add(
            UsageStatsItem(
              mac: client.macAddress,
              ip: client.ipAddress,
              displayName: client.displayName,
              isConnected: client.isConnected,
              downloadBytes: downBytes,
              uploadBytes: upBytes,
              totalBytes: totalBytes,
              conns: connsCount,
              layer7: null,
              connectionType: client.connectionType,
              fromNlbwmon: false,
              ipAddresses: client.ipAddress.trim().isNotEmpty
                  ? [client.ipAddress.trim()]
                  : const [],
            ),
          );
        }
      }
    }

    usageStatsList.sort((a, b) {
      final cmp = b.totalBytes.compareTo(a.totalBytes);
      if (cmp != 0) return cmp;
      return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
    });
    return usageStatsList;
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _pollTimer = null;
    super.dispose();
  }
}

class _UsageHostAcc {
  final String mac;
  final bool isZeroMac;
  int downloadBytes = 0;
  int uploadBytes = 0;
  int conns = 0;
  int rxPackets = 0;
  int txPackets = 0;
  int ipv4Bytes = 0;
  int ipv6Bytes = 0;
  final List<String> _ipv4List = [];
  final List<String> _ipv6List = [];
  final Set<String> _seenIps = {};
  final Map<String, _ProtoHostAcc> _protos = {};
  String? _topExplicitLayer7;
  int _topExplicitLayer7Bytes = -1;

  _UsageHostAcc({required this.mac, required this.isZeroMac});

  String? get primaryIp => _ipv4List.isNotEmpty
      ? _ipv4List.first
      : (_ipv6List.isNotEmpty ? _ipv6List.first : null);

  List<String> get ipAddresses => [..._ipv4List, ..._ipv6List];

  void add(NlbwmonHostRecord rec) {
    downloadBytes += rec.rxBytes;
    uploadBytes += rec.txBytes;
    conns += rec.conns;
    rxPackets += rec.rxPackets;
    txPackets += rec.txPackets;

    final rowTotal = rec.totalBytes;
    if (rec.family == 4) {
      ipv4Bytes += rowTotal;
    } else if (rec.family == 6) {
      ipv6Bytes += rowTotal;
    }

    final rawIp = rec.ip?.trim();
    if (rawIp != null && rawIp.isNotEmpty && _seenIps.add(rawIp)) {
      if (rawIp.contains(':')) {
        _ipv6List.add(rawIp);
      } else {
        _ipv4List.add(rawIp);
      }
    }

    final explicitL7 = rec.layer7?.trim();
    if (explicitL7 != null &&
        explicitL7.isNotEmpty &&
        rowTotal > _topExplicitLayer7Bytes) {
      _topExplicitLayer7 = explicitL7;
      _topExplicitLayer7Bytes = rowTotal;
    }

    if (rec.layer7 != null || rec.proto != null) {
      final protoName = NlbwmonReport.resolveProtocolLabel(rec);
      _protos
          .putIfAbsent(protoName, () => _ProtoHostAcc(name: protoName))
          .add(rec);
    }
  }

  UsageStatsItem toItem({
    required String displayName,
    required String? primaryIp,
    required bool isConnected,
    required ConnectionType connectionType,
  }) {
    final protos = _protos.values.map((p) => p.toEntry()).toList()
      ..sort((a, b) => b.totalBytes.compareTo(a.totalBytes));
    return UsageStatsItem(
      mac: mac,
      ip: primaryIp,
      displayName: displayName,
      isConnected: isConnected,
      downloadBytes: downloadBytes,
      uploadBytes: uploadBytes,
      totalBytes: downloadBytes + uploadBytes,
      conns: conns,
      layer7:
          _topExplicitLayer7 ?? (protos.isNotEmpty ? protos.first.name : null),
      connectionType: connectionType,
      fromNlbwmon: true,
      rxPackets: rxPackets,
      txPackets: txPackets,
      ipv4Bytes: ipv4Bytes,
      ipv6Bytes: ipv6Bytes,
      ipAddresses: ipAddresses,
      protocolBreakdown: protos,
    );
  }
}

class _ProtoHostAcc {
  final String name;
  int downloadBytes = 0;
  int uploadBytes = 0;
  int conns = 0;
  int packets = 0;

  _ProtoHostAcc({required this.name});

  void add(NlbwmonHostRecord rec) {
    downloadBytes += rec.rxBytes;
    uploadBytes += rec.txBytes;
    conns += rec.conns;
    packets += rec.totalPackets;
  }

  ProtocolUsageEntry toEntry() => ProtocolUsageEntry(
    name: name,
    downloadBytes: downloadBytes,
    uploadBytes: uploadBytes,
    totalBytes: downloadBytes + uploadBytes,
    conns: conns,
    packets: packets,
  );
}

final bandwidthMonitorProvider =
    StateNotifierProvider.autoDispose<
      BandwidthMonitorController,
      BandwidthMonitorState
    >((ref) {
      return BandwidthMonitorController(ref);
    });
