// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/models/client.dart';
import 'package:yet_another_luci_app/models/rpc_result.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/controllers/bandwidth_monitor_controller.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/models/bandwidth_data.dart';
import 'package:yet_another_luci_app/modules/core/luci_module_registry.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/screens/bandwidth_throttling_summary_screen.dart';
import 'package:yet_another_luci_app/widgets/biometric_gate_helper.dart';
import 'package:yet_another_luci_app/widgets/luci_app_bar.dart';
import 'package:yet_another_luci_app/widgets/luci_refresh_components.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import 'package:yet_another_luci_app/widgets/package_install_dialog.dart';

class BandwidthMonitorScreen extends ConsumerStatefulWidget {
  const BandwidthMonitorScreen({super.key});

  @override
  ConsumerState<BandwidthMonitorScreen> createState() =>
      _BandwidthMonitorScreenState();
}

class _BandwidthMonitorScreenState extends ConsumerState<BandwidthMonitorScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late TabController _tabController;
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _usageSearchController = TextEditingController();
  final Set<String> _expandedMacs = {};
  final Set<String> _expandedUsageMacs = {};
  final Set<String> _expandedUsageProtocols = {};
  String _usageFilter = 'all'; // 'all', 'connected', 'offline'
  bool _isInstallingNlbwmon = false;
  bool _pausedStreamForLifecycle = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState appState) {
    super.didChangeAppLifecycleState(appState);
    if (!mounted) return;
    if (appState == AppLifecycleState.paused ||
        appState == AppLifecycleState.inactive ||
        appState == AppLifecycleState.hidden) {
      if (ref.read(bandwidthMonitorProvider).isStreaming) {
        _pausedStreamForLifecycle = true;
        ref.read(bandwidthMonitorProvider.notifier).pauseStreaming();
      }
    } else if (appState == AppLifecycleState.resumed) {
      if (_pausedStreamForLifecycle) {
        _pausedStreamForLifecycle = false;
        ref.read(bandwidthMonitorProvider.notifier).startStreaming();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tabController.dispose();
    _searchController.dispose();
    _usageSearchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(bandwidthMonitorProvider);
    final controller = ref.read(bandwidthMonitorProvider.notifier);
    final speedUnit = ref.watch(
      appStateProvider.select((s) => s.dashboardPreferences.speedUnit),
    );
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      appBar: LuciAppBar(
        title: l10n?.modBandwidthMonitorName ?? 'Bandwidth Monitor',
        showBack: true,
        actions: [
          IconButton(
            icon: Icon(
              state.isStreaming
                  ? Icons.pause_circle_outline_rounded
                  : Icons.play_circle_outline_rounded,
              color: state.isStreaming ? colorScheme.primary : Colors.grey,
            ),
            tooltip: state.isStreaming
                ? (l10n?.bandwidthPauseStream ?? 'Pause Live Stream')
                : (l10n?.bandwidthResumeStream ?? 'Resume Live Stream'),
            onPressed: () => controller.toggleStreaming(),
          ),
          IconButton(
            icon: const Icon(Icons.traffic_rounded),
            tooltip: l10n?.bandwidthThrottlingTooltip ?? 'Bandwidth Throttling',
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (ctx) => const BandwidthThrottlingSummaryScreen(),
                ),
              );
            },
          ),
          PopupMenuButton<int>(
            icon: const Icon(Icons.timer_outlined),
            tooltip: 'Polling Interval',
            initialValue: state.pollingIntervalSeconds,
            onSelected: (val) => controller.setPollingInterval(val),
            itemBuilder: (ctx) => [
              const PopupMenuItem(value: 1, child: Text('1s Interval')),
              const PopupMenuItem(value: 2, child: Text('2s Interval')),
              const PopupMenuItem(value: 3, child: Text('3s Interval')),
              const PopupMenuItem(value: 5, child: Text('5s Interval')),
            ],
          ),
        ],
      ),
      body: LuciPullToRefresh(
        onRefresh: () async {
          await controller.refreshData();
        },
        notificationPredicate: (notification) =>
            notification.depth == 2 ||
            (notification.depth == 0 &&
                state.isLoading &&
                state.devices.isEmpty),
        child: NestedScrollView(
          headerSliverBuilder: (context, innerBoxIsScrolled) => [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: _buildHeaderSummary(
                  context,
                  state,
                  speedUnit,
                  l10n,
                  colorScheme,
                ),
              ),
            ),
            SliverOverlapAbsorber(
              handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
              sliver: SliverPersistentHeader(
                pinned: true,
                delegate: _SliverTabBarDelegate(
                  TabBar(
                    controller: _tabController,
                    labelColor: colorScheme.primary,
                    unselectedLabelColor: colorScheme.onSurfaceVariant,
                    indicatorColor: colorScheme.primary,
                    indicatorSize: TabBarIndicatorSize.tab,
                    tabs: [
                      Tab(
                        icon: const Icon(Icons.devices_rounded, size: 18),
                        text: l10n?.bandwidthLiveDevices ?? 'Live Devices',
                      ),
                      Tab(
                        icon: const Icon(Icons.analytics_outlined, size: 18),
                        text: l10n?.bandwidthUsageStats ?? 'Usage Stats',
                      ),
                    ],
                  ),
                  colorScheme.surface,
                ),
              ),
            ),
          ],
          body: TabBarView(
            controller: _tabController,
            children: [
              _buildLiveDevicesTab(
                context,
                state,
                controller,
                speedUnit,
                l10n,
                colorScheme,
              ),
              _buildUsageStatsTab(
                context,
                state,
                controller,
                l10n,
                colorScheme,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNestedTabScrollView({
    required Key storageKey,
    required List<Widget> children,
  }) {
    return SafeArea(
      top: false,
      bottom: false,
      child: Builder(
        builder: (tabContext) => CustomScrollView(
          key: storageKey,
          slivers: [
            SliverOverlapInjector(
              handle: NestedScrollView.sliverOverlapAbsorberHandleFor(
                tabContext,
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              sliver: SliverList.list(children: children),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeaderSummary(
    BuildContext context,
    BandwidthMonitorState state,
    String speedUnit,
    AppLocalizations? l10n,
    ColorScheme colorScheme,
  ) {
    final summary = state.summary;
    final isStreaming = state.isStreaming;
    final rxColor = LuciColors.accessibleRx(context);
    final txColor = LuciColors.accessibleTx(context);
    final statusColor = isStreaming
        ? LuciStatusColors.successText(context)
        : colorScheme.onSurfaceVariant;

    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: statusColor,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          isStreaming ? 'STREAMING LIVE' : 'STREAM PAUSED',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.8,
                            color: statusColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    '${state.pollingIntervalSeconds}s interval • ${summary.connectedDevicesCount} devices',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      fontSize: 11,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _buildMetricBlock(
                    label: l10n?.bandwidthTotalDownload ?? 'Download',
                    value: summary.formattedDownloadSpeed(speedUnit),
                    icon: Icons.arrow_downward_rounded,
                    color: rxColor,
                    peakValue: summary.formattedPeakDownload(speedUnit),
                  ),
                ),
                Container(
                  width: 1,
                  height: 48,
                  color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                ),
                Expanded(
                  child: _buildMetricBlock(
                    label: l10n?.bandwidthTotalUpload ?? 'Upload',
                    value: summary.formattedUploadSpeed(speedUnit),
                    icon: Icons.arrow_upward_rounded,
                    color: txColor,
                    peakValue: summary.formattedPeakUpload(speedUnit),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMetricBlock({
    required String label,
    required String value,
    required IconData icon,
    required Color color,
    required String peakValue,
  }) {
    final onSurfaceVariant = Theme.of(context).colorScheme.onSurfaceVariant;
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: color,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          'Peak: $peakValue',
          style: TextStyle(fontSize: 10, color: onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _buildLiveDevicesTab(
    BuildContext context,
    BandwidthMonitorState state,
    BandwidthMonitorController controller,
    String speedUnit,
    AppLocalizations? l10n,
    ColorScheme colorScheme,
  ) {
    if (state.isLoading && state.devices.isEmpty) {
      return const LuciLoadingWidget();
    }

    final devices = state.filteredAndSortedDevices;

    return _buildNestedTabScrollView(
      storageKey: const PageStorageKey('live_devices_tab'),
      children: [
        // Search & Filter controls
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 40,
                child: TextField(
                  controller: _searchController,
                  onChanged: (val) => controller.setSearchQuery(val),
                  style: const TextStyle(fontSize: 13),
                  decoration: InputDecoration(
                    hintText:
                        l10n?.bandwidthSearchPlaceholder ??
                        'Search devices by name, IP, MAC...',
                    prefixIcon: const Icon(Icons.search, size: 18),
                    prefixIconConstraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    suffixIcon: _searchController.text.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear, size: 16),
                            onPressed: () {
                              _searchController.clear();
                              controller.setSearchQuery('');
                            },
                          )
                        : null,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 0,
                    ),
                    filled: true,
                    fillColor: colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.5,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            PopupMenuButton<BandwidthSortMode>(
              icon: Icon(Icons.sort_rounded, color: colorScheme.primary),
              tooltip: 'Sort by',
              initialValue: state.sortMode,
              onSelected: (mode) => controller.setSortMode(mode),
              itemBuilder: (ctx) => [
                CheckedPopupMenuItem(
                  value: BandwidthSortMode.name,
                  checked: state.sortMode == BandwidthSortMode.name,
                  child: Text(
                    l10n?.bandwidthSortName ?? 'Device Name',
                    style: TextStyle(
                      fontWeight: state.sortMode == BandwidthSortMode.name
                          ? FontWeight.bold
                          : FontWeight.normal,
                      color: state.sortMode == BandwidthSortMode.name
                          ? colorScheme.primary
                          : null,
                    ),
                  ),
                ),
                CheckedPopupMenuItem(
                  value: BandwidthSortMode.downloadSpeed,
                  checked: state.sortMode == BandwidthSortMode.downloadSpeed,
                  child: Text(
                    l10n?.bandwidthSortDownload ?? 'Highest Download',
                    style: TextStyle(
                      fontWeight:
                          state.sortMode == BandwidthSortMode.downloadSpeed
                          ? FontWeight.bold
                          : FontWeight.normal,
                      color: state.sortMode == BandwidthSortMode.downloadSpeed
                          ? colorScheme.primary
                          : null,
                    ),
                  ),
                ),
                CheckedPopupMenuItem(
                  value: BandwidthSortMode.uploadSpeed,
                  checked: state.sortMode == BandwidthSortMode.uploadSpeed,
                  child: Text(
                    l10n?.bandwidthSortUpload ?? 'Highest Upload',
                    style: TextStyle(
                      fontWeight:
                          state.sortMode == BandwidthSortMode.uploadSpeed
                          ? FontWeight.bold
                          : FontWeight.normal,
                      color: state.sortMode == BandwidthSortMode.uploadSpeed
                          ? colorScheme.primary
                          : null,
                    ),
                  ),
                ),
                CheckedPopupMenuItem(
                  value: BandwidthSortMode.totalUsage,
                  checked: state.sortMode == BandwidthSortMode.totalUsage,
                  child: Text(
                    l10n?.bandwidthSortTotal ?? 'Highest Total Data',
                    style: TextStyle(
                      fontWeight: state.sortMode == BandwidthSortMode.totalUsage
                          ? FontWeight.bold
                          : FontWeight.normal,
                      color: state.sortMode == BandwidthSortMode.totalUsage
                          ? colorScheme.primary
                          : null,
                    ),
                  ),
                ),
                CheckedPopupMenuItem(
                  value: BandwidthSortMode.ip,
                  checked: state.sortMode == BandwidthSortMode.ip,
                  child: Text(
                    l10n?.bandwidthSortIp ?? 'IP Address',
                    style: TextStyle(
                      fontWeight: state.sortMode == BandwidthSortMode.ip
                          ? FontWeight.bold
                          : FontWeight.normal,
                      color: state.sortMode == BandwidthSortMode.ip
                          ? colorScheme.primary
                          : null,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),

        if (devices.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 40),
            child: LuciEmptyState(
              icon: Icons.devices_other,
              title: state.searchQuery.isEmpty
                  ? (l10n?.bandwidthNoDevicesFound ?? 'No Connected Devices')
                  : (l10n?.bandwidthNoMatchingDevices ?? 'No Matching Devices'),
              message: state.searchQuery.isEmpty
                  ? 'No active client devices are currently reporting traffic.'
                  : 'Try searching with a different device name, IP, or MAC.',
            ),
          )
        else
          ...devices.map(
            (item) =>
                _buildDeviceCard(context, item, speedUnit, colorScheme, l10n),
          ),
        const SizedBox(height: 80),
      ],
    );
  }

  Widget _buildDeviceCard(
    BuildContext context,
    DeviceBandwidthItem item,
    String speedUnit,
    ColorScheme colorScheme,
    AppLocalizations? l10n,
  ) {
    final isExpanded = _expandedMacs.contains(item.macAddress);
    final hasActiveTraffic = item.hasActiveSpeed;
    final rxColor = LuciColors.accessibleRx(context);
    final txColor = LuciColors.accessibleTx(context);

    return Card(
      elevation: isExpanded ? 2.5 : 1,
      margin: const EdgeInsets.symmetric(vertical: 4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: hasActiveTraffic
            ? BorderSide(color: rxColor.withValues(alpha: 0.45), width: 1.2)
            : BorderSide.none,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () {
          setState(() {
            if (isExpanded) {
              _expandedMacs.remove(item.macAddress);
            } else {
              _expandedMacs.add(item.macAddress);
            }
          });
        },
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: item.isWireless
                          ? colorScheme.primary.withValues(alpha: 0.12)
                          : colorScheme.secondary.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      item.isWireless
                          ? Icons.wifi_rounded
                          : Icons.settings_ethernet_rounded,
                      size: 20,
                      color: item.isWireless
                          ? colorScheme.primary
                          : colorScheme.secondary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                item.ipAddress,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            if (item.ssid != null && item.ssid!.isNotEmpty) ...[
                              const SizedBox(width: 6),
                              Text(
                                '•',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  item.ssid!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: colorScheme.primary,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Live Speed Pills
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: hasActiveTraffic
                              ? rxColor.withValues(alpha: 0.12)
                              : colorScheme.surfaceContainerHighest.withValues(
                                  alpha: 0.4,
                                ),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: hasActiveTraffic
                                ? rxColor.withValues(alpha: 0.4)
                                : Colors.transparent,
                            width: 0.8,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.arrow_downward_rounded,
                              size: 11,
                              color: rxColor,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              item.formattedDownloadSpeed(speedUnit),
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.bold,
                                color: rxColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 3),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: hasActiveTraffic
                              ? txColor.withValues(alpha: 0.12)
                              : colorScheme.surfaceContainerHighest.withValues(
                                  alpha: 0.4,
                                ),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: hasActiveTraffic
                                ? txColor.withValues(alpha: 0.4)
                                : Colors.transparent,
                            width: 0.8,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.arrow_upward_rounded,
                              size: 11,
                              color: txColor,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              item.formattedUploadSpeed(speedUnit),
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.bold,
                                color: txColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),

              // Expanded details
              if (isExpanded) ...[
                const SizedBox(height: 10),
                const Divider(height: 1),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _buildDetailRow('MAC Address', item.macAddress),
                    ),
                    if (item.formattedPhyRate != null)
                      Expanded(
                        child: _buildDetailRow(
                          'Link Rate (PHY)',
                          item.formattedPhyRate!,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Expanded(
                      child: _buildDetailRow(
                        'Session Transfer',
                        '↓ ${item.formattedTotalDownloaded}  ↑ ${item.formattedTotalUploaded}',
                      ),
                    ),
                    Expanded(
                      child: _buildDetailRow(
                        'Peak Speed',
                        '↓ ${item.formattedPeakDownload(speedUnit)}  ↑ ${item.formattedPeakUpload(speedUnit)}',
                      ),
                    ),
                  ],
                ),
                if (item.formattedConnectedTime != null) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: _buildDetailRow(
                          'Connection Duration',
                          item.formattedConnectedTime!,
                        ),
                      ),
                    ],
                  ),
                ],
                if (item.signalDbm != null ||
                    item.activeConnections != null) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      if (item.signalDbm != null)
                        Expanded(
                          child: _buildDetailRow(
                            'Signal',
                            '${item.signalDbm} dBm (${item.signalQuality ?? ""})',
                          ),
                        ),
                      if (item.activeConnections != null)
                        Expanded(
                          child: _buildDetailRow(
                            'Active Connections',
                            '${item.activeConnections} conns',
                          ),
                        ),
                    ],
                  ),
                ],
                if (item.topProtocol != null) ...[
                  const SizedBox(height: 4),
                  _buildDetailRow(
                    'Primary Layer 7 Protocol',
                    item.topProtocol!,
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDetailRow(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 10.5, color: Colors.grey)),
        Text(
          value,
          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500),
        ),
      ],
    );
  }

  Future<void> _promptAndInstallNlbwmon(
    BuildContext context,
    BandwidthMonitorController controller,
  ) async {
    if (_isInstallingNlbwmon) return;
    final l10n = AppLocalizations.of(context);
    const packageName = 'luci-app-nlbwmon';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => const PackageInstallDialog(
        title: 'Install Bandwidth Accounting',
        packageName: packageName,
        estimatedSizeLabel: '~500 KB',
        minRecommendedBytes: 500 * 1024,
        permissionActionName: 'nlbwmon Installation',
        icon: Icons.analytics_outlined,
        fallbackSubtitle: 'Persistent Usage Accounting',
        packageDescription:
            'Installs nlbwmon and its LuCI helper backend to record persistent monthly usage and Layer-7 protocol breakdowns across router reboots.',
        extraNotice:
            'Requires active router internet access and sufficient flash overlay storage for accounting history.',
      ),
    );

    if (confirmed != true || !mounted || !context.mounted) return;

    final appState = ref.read(appStateProvider);
    if (appState.biometricPreferences.requireForPackageChanges) {
      final gate = await BiometricGateHelper.verify(
        context,
        appState: appState,
        localizedReason:
            l10n?.biometricPromptReasonPackageChanges ??
            'Authenticate to install or uninstall router packages',
      );
      if (!mounted || !context.mounted || !gate.isVerified) return;
    }

    setState(() => _isInstallingNlbwmon = true);
    const actionKey = 'nlbwmon_package_install';
    final installingTitle =
        l10n?.pkgInstallingToast(packageName) ?? 'Installing $packageName...';
    final successTitle =
        l10n?.pkgInstalledSuccess(packageName) ??
        '$packageName installed successfully.';
    final failTitle = l10n?.modSqmInstallFailedTitle ?? 'Installation Failed';

    context.showToastLoading(
      installingTitle,
      actionKey: actionKey,
      timeout: const Duration(seconds: 120),
    );

    late final RpcResult<String> res;
    try {
      res = await controller.installNlbwmonPackage(
        onUpdatingPackageLists: () {
          if (mounted && context.mounted) {
            context.showToastLoading(
              'Updating package lists...',
              actionKey: actionKey,
              timeout: const Duration(seconds: 120),
            );
          }
        },
        onInstallingPackage: () {
          if (mounted && context.mounted) {
            context.showToastLoading(
              installingTitle,
              actionKey: actionKey,
              timeout: const Duration(seconds: 120),
            );
          }
        },
      );
    } catch (e) {
      if (mounted) {
        setState(() => _isInstallingNlbwmon = false);
      }
      LuciToastManager.dismissAllLoading();
      LuciToastManager.safeShowError(
        mounted && context.mounted ? context : null,
        failTitle,
        subtitle: LuciToastManager.parseErrorReason(e),
        actionKey: actionKey,
      );
      return;
    }

    if (!mounted || !context.mounted) {
      if (mounted) {
        setState(() => _isInstallingNlbwmon = false);
      }
      LuciToastManager.dismissAllLoading();
      if (res.isSuccess) {
        LuciToastManager.safeShowSuccess(
          null,
          successTitle,
          actionKey: actionKey,
        );
      } else {
        LuciToastManager.safeShowError(
          null,
          failTitle,
          subtitle: res.userFriendlyPackageError,
          actionKey: actionKey,
        );
      }
      return;
    }

    setState(() => _isInstallingNlbwmon = false);

    if (res.isSuccess) {
      LuciToastManager.safeShowSuccess(
        context,
        successTitle,
        actionKey: actionKey,
      );
      return;
    }

    LuciToastManager.safeShowError(
      context,
      failTitle,
      subtitle: res.userFriendlyPackageError,
      actionKey: actionKey,
    );

    final packageModule = LuciModuleRegistry.instance.getModule(
      'package_manager',
    );
    await PackageInstallDialog.showErrorOutputDialog(
      context,
      packageName: packageName,
      result: res,
      onOpenPackageManager: packageModule == null
          ? null
          : () {
              if (!mounted || !context.mounted) return;
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (ctx) => packageModule.buildScreen(ctx),
                ),
              );
            },
    );
  }

  Widget _buildUsageStatsTab(
    BuildContext context,
    BandwidthMonitorState state,
    BandwidthMonitorController controller,
    AppLocalizations? l10n,
    ColorScheme colorScheme,
  ) {
    final effectiveReport = state.effectiveUsageReport;
    if (state.isLoading &&
        state.usageStats.isEmpty &&
        effectiveReport == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final knownClients = ref.read(appStateProvider).clients;
    final List<UsageStatsItem> baseUsage;
    final BandwidthMonitorState effectiveState;
    if (state.usageStats.isNotEmpty || effectiveReport == null) {
      baseUsage = state.usageStats;
      effectiveState = state;
    } else {
      baseUsage = controller.buildUsageStats(
        report: effectiveReport,
        rawClients: knownClients,
        includeLiveSessionClients: state.selectedPeriod == null,
      );
      effectiveState = state.copyWith(usageStats: baseUsage);
    }

    final totalCount = baseUsage.length;
    final connectedCount = baseUsage.where((i) => i.isConnected).length;
    final offlineCount = baseUsage.where((i) => !i.isConnected).length;

    final periodSummary = effectiveState.usagePeriodSummary;
    final filteredItems = effectiveState.filteredAndSortedUsageStats(
      statusFilter: _usageFilter,
    );
    final filteredProtocols = effectiveState.filteredAndSortedProtocols;
    final hasProtocols =
        effectiveReport != null &&
        effectiveReport.records.any(
          (r) =>
              (r.layer7 != null && r.layer7!.trim().isNotEmpty) ||
              (r.proto != null && r.proto!.trim().isNotEmpty),
        );
    final periodOptions = effectiveState.periodOptions;
    final activePeriod = effectiveState.activePeriodOption;

    final rxColor = LuciColors.accessibleRx(context);
    final txColor = LuciColors.accessibleTx(context);
    final onlineColor = LuciStatusColors.successText(context);

    return _buildNestedTabScrollView(
      storageKey: const PageStorageKey('usage_stats_tab'),
      children: [
        if (!state.isNlbwmonInstalled) ...[
          _buildNlbwmonInstallBanner(context, controller, l10n, colorScheme),
          const SizedBox(height: 8),
        ],
        _buildUsagePeriodOverviewCard(
          context,
          state: effectiveState,
          controller: controller,
          options: periodOptions,
          activeOption: state.isNlbwmonInstalled ? activePeriod : null,
          summary: periodSummary,
          colorScheme: colorScheme,
          rxColor: rxColor,
          txColor: txColor,
          l10n: l10n,
        ),
        const SizedBox(height: 8),
        _buildUsageControls(
          context,
          state: effectiveState,
          controller: controller,
          colorScheme: colorScheme,
          hasProtocols: hasProtocols,
          hasIpv6: periodSummary.ipv6Bytes > 0,
          totalCount: totalCount,
          connectedCount: connectedCount,
          offlineCount: offlineCount,
          onlineColor: onlineColor,
        ),
        const SizedBox(height: 8),
        Card(
          elevation: 1.5,
          semanticContainer: false,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        container: true,
                        header: true,
                        child: Text(
                          state.usageViewMode == UsageStatsViewMode.protocols &&
                                  hasProtocols
                              ? 'Application & Protocol Usage'
                              : (state.isNlbwmonInstalled
                                    ? (l10n?.bandwidthNlbwmonTitle ??
                                          'Persistent Bandwidth Accounting (nlbwmon)')
                                    : 'Device Bandwidth Usage'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      state.usageViewMode == UsageStatsViewMode.protocols &&
                              hasProtocols
                          ? '${filteredProtocols.length} protocols'
                          : '${filteredItems.length} devices',
                      style: TextStyle(
                        fontSize: 11,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (state.usageViewMode == UsageStatsViewMode.protocols &&
                    hasProtocols)
                  if (filteredProtocols.isEmpty)
                    _buildUsageEmptyNotice(
                      colorScheme,
                      'No matching protocols found for this period.',
                    )
                  else
                    ...filteredProtocols.map(
                      (proto) => _buildUsageProtocolRow(
                        context,
                        proto: proto,
                        periodTotalBytes: periodSummary.totalBytes,
                        colorScheme: colorScheme,
                        rxColor: rxColor,
                        txColor: txColor,
                      ),
                    )
                else if (filteredItems.isEmpty)
                  _buildUsageEmptyNotice(
                    colorScheme,
                    state.usageSearchQuery.trim().isNotEmpty ||
                            state.usageIpFamilyFilter != 'all'
                        ? 'No matching devices found for the current filters.'
                        : (_usageFilter == 'offline'
                              ? 'No disconnected/offline devices found with recorded usage.'
                              : (_usageFilter == 'connected'
                                    ? 'No connected devices currently found.'
                                    : 'No usage records found for this period.')),
                  )
                else
                  ...filteredItems.map(
                    (item) => _buildUsageDeviceRow(
                      context,
                      item: item,
                      periodTotalBytes: periodSummary.totalBytes,
                      colorScheme: colorScheme,
                      rxColor: rxColor,
                      txColor: txColor,
                      onlineColor: onlineColor,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 80),
      ],
    );
  }

  Widget _buildNlbwmonInstallBanner(
    BuildContext context,
    BandwidthMonitorController controller,
    AppLocalizations? l10n,
    ColorScheme colorScheme,
  ) {
    return Card(
      elevation: 0,
      color: colorScheme.primaryContainer.withValues(alpha: 0.45),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: colorScheme.primary.withValues(alpha: 0.3)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Icon(
              Icons.info_outline_rounded,
              color: colorScheme.primary,
              size: 22,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Session Bandwidth Usage',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                      color: colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l10n?.bandwidthNlbwmonNotInstalledDesc ??
                        'Install luci-app-nlbwmon to track persistent monthly usage across reboots.',
                    style: TextStyle(
                      fontSize: 11,
                      color: colorScheme.onSurfaceVariant,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: _isInstallingNlbwmon
                  ? null
                  : () => _promptAndInstallNlbwmon(context, controller),
              style: TextButton.styleFrom(
                backgroundColor: colorScheme.secondaryContainer,
                foregroundColor: colorScheme.onSecondaryContainer,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                shape: const StadiumBorder(),
              ),
              child: _isInstallingNlbwmon
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      l10n?.pkgActionInstall ?? 'Install',
                      style: const TextStyle(fontSize: 12),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUsagePeriodOverviewCard(
    BuildContext context, {
    required BandwidthMonitorState state,
    required BandwidthMonitorController controller,
    required List<NlbwmonPeriodOption> options,
    required NlbwmonPeriodOption? activeOption,
    required UsagePeriodSummary summary,
    required ColorScheme colorScheme,
    required Color rxColor,
    required Color txColor,
    required AppLocalizations? l10n,
  }) {
    final activeIndex = activeOption != null
        ? options.indexOf(activeOption)
        : -1;
    final hasOlder = activeIndex >= 0 && activeIndex + 1 < options.length;
    final hasNewer = activeIndex > 0;
    final familyTotal = summary.familyTotalBytes;
    final v4Ratio = familyTotal > 0 ? summary.ipv4Bytes / familyTotal : 1.0;

    final String subtitleText = activeOption != null
        ? _formatPeriodSubtitle(activeOption, state.nlbwmonConfig)
        : '';

    return Card(
      elevation: 1,
      semanticContainer: false,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (activeOption != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Row(
                children: [
                  if (options.length > 1)
                    IconButton(
                      key: const Key('usage_period_prev_button'),
                      tooltip: 'Older accounting period',
                      icon: const Icon(Icons.chevron_left_rounded),
                      onPressed: (!state.isUsagePeriodLoading && hasOlder)
                          ? () => controller.setSelectedPeriod(
                              options[activeIndex + 1].queryPeriod,
                            )
                          : null,
                    ),
                  Expanded(
                    child: InkWell(
                      key: const Key('usage_period_selector_button'),
                      borderRadius: BorderRadius.circular(10),
                      onTap: state.isUsagePeriodLoading
                          ? null
                          : () => _showPeriodPickerSheet(
                              context,
                              options: options,
                              activeOption: activeOption,
                              config: state.nlbwmonConfig,
                              onSelect: (period) =>
                                  controller.setSelectedPeriod(period),
                            ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.calendar_month_rounded,
                              size: 18,
                              color: colorScheme.primary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 3,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        activeOption.formattedDateRange,
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 1.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: activeOption.isCurrent
                                              ? colorScheme.secondaryContainer
                                              : colorScheme
                                                    .surfaceContainerHighest,
                                          borderRadius: BorderRadius.circular(
                                            20,
                                          ),
                                        ),
                                        child: Text(
                                          activeOption.isCurrent
                                              ? 'LIVE'
                                              : 'ARCHIVED',
                                          style: TextStyle(
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: 0.4,
                                            color: activeOption.isCurrent
                                                ? colorScheme
                                                      .onSecondaryContainer
                                                : colorScheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 1.5),
                                  Text(
                                    subtitleText,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (options.length > 1) ...[
                              const SizedBox(width: 4),
                              Icon(
                                Icons.unfold_more_rounded,
                                size: 18,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (options.length > 1)
                    IconButton(
                      key: const Key('usage_period_next_button'),
                      tooltip: 'Newer accounting period',
                      icon: const Icon(Icons.chevron_right_rounded),
                      onPressed: (!state.isUsagePeriodLoading && hasNewer)
                          ? () => controller.setSelectedPeriod(
                              options[activeIndex - 1].queryPeriod,
                            )
                          : null,
                    ),
                ],
              ),
            ),
            if (state.isUsagePeriodLoading)
              const LinearProgressIndicator(minHeight: 2.5)
            else
              Divider(
                height: 1,
                color: colorScheme.outlineVariant.withValues(alpha: 0.35),
              ),
          ],
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _buildCompactKpiCell(
                        label: l10n?.bandwidthTotalDownload ?? 'Download',
                        value: summary.formattedDownloadBytes,
                        color: rxColor,
                        onSurfaceVariant: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    Expanded(
                      child: _buildCompactKpiCell(
                        label: l10n?.bandwidthTotalUpload ?? 'Upload',
                        value: summary.formattedUploadBytes,
                        color: txColor,
                        onSurfaceVariant: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    Expanded(
                      child: _buildCompactKpiCell(
                        label: 'Total',
                        value: summary.formattedTotalBytes,
                        color: colorScheme.onSurface,
                        onSurfaceVariant: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    Expanded(
                      child: _buildCompactKpiCell(
                        label: 'Conns',
                        value: _formatCompactCount(summary.totalConnections),
                        color: colorScheme.onSurface,
                        onSurfaceVariant: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                if (summary.hasFamilyBreakdown && summary.ipv6Bytes > 0) ...[
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: SizedBox(
                      height: 4,
                      child: Row(
                        children: [
                          Flexible(
                            flex: (v4Ratio * 1000).round().clamp(1, 1000),
                            child: Container(color: rxColor),
                          ),
                          Flexible(
                            flex: ((1 - v4Ratio) * 1000).round().clamp(1, 1000),
                            child: Container(color: txColor),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    spacing: 8,
                    runSpacing: 2,
                    children: [
                      Text(
                        'IPv4 ${(v4Ratio * 100).toStringAsFixed(0)}% (${summary.formattedIpv4Bytes})',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        'IPv6 ${((1 - v4Ratio) * 100).toStringAsFixed(0)}% (${summary.formattedIpv6Bytes})',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatPeriodSubtitle(
    NlbwmonPeriodOption option,
    NlbwmonConfig? config,
  ) {
    final dayLabel =
        '${option.dayCount} ${option.dayCount == 1 ? 'day' : 'days'}';
    if (!option.isCurrent) {
      return '$dayLabel • Saved archive (${option.startIso})';
    }
    final nextReset = config?.resolveNextCycleStart(DateTime.now());
    if (nextReset != null) {
      final resetLabel = NlbwmonPeriodOption.formatDateRange(
        nextReset,
        nextReset,
      ).replaceAll(RegExp(r',\s*\d{4}$'), '');
      return '$dayLabel • Resets $resetLabel';
    }
    return '$dayLabel • Active cycle';
  }

  Future<void> _showPeriodPickerSheet(
    BuildContext context, {
    required List<NlbwmonPeriodOption> options,
    required NlbwmonPeriodOption activeOption,
    required NlbwmonConfig? config,
    required void Function(String? queryPeriod) onSelect,
  }) async {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final scheduleDesc = config?.describeCycleSchedule();

    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Accounting Period',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  scheduleDesc != null
                      ? '$scheduleDesc cycle'
                      : 'Select an accounting cycle',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: options.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (_, idx) {
                      final opt = options[idx];
                      final isSelected =
                          opt.queryPeriod == activeOption.queryPeriod &&
                          opt.startDate == activeOption.startDate;
                      return ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(
                            color: isSelected
                                ? colorScheme.primary
                                : colorScheme.outlineVariant.withValues(
                                    alpha: 0.4,
                                  ),
                          ),
                        ),
                        tileColor: isSelected
                            ? colorScheme.secondaryContainer.withValues(
                                alpha: 0.45,
                              )
                            : null,
                        leading: Icon(
                          opt.isCurrent
                              ? Icons.bolt_rounded
                              : Icons.inventory_2_outlined,
                          color: opt.isCurrent
                              ? colorScheme.primary
                              : colorScheme.onSurfaceVariant,
                        ),
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                opt.formattedDateRange,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13.5,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: opt.isCurrent
                                    ? colorScheme.secondaryContainer
                                    : colorScheme.surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Text(
                                opt.isCurrent ? 'LIVE' : '${opt.dayCount}d',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: opt.isCurrent
                                      ? colorScheme.onSecondaryContainer
                                      : colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                        subtitle: Text(
                          _formatPeriodSubtitle(opt, config),
                          style: TextStyle(
                            fontSize: 11.5,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                        trailing: isSelected
                            ? Icon(
                                Icons.check_circle_rounded,
                                color: colorScheme.primary,
                              )
                            : null,
                        onTap: () {
                          Navigator.of(sheetCtx).pop();
                          onSelect(opt.queryPeriod);
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildCompactKpiCell({
    required String label,
    required String value,
    required Color color,
    required Color onSurfaceVariant,
  }) {
    return Semantics(
      container: true,
      label: '$label: $value',
      excludeSemantics: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10.5, color: onSurfaceVariant),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUsageControls(
    BuildContext context, {
    required BandwidthMonitorState state,
    required BandwidthMonitorController controller,
    required ColorScheme colorScheme,
    required bool hasProtocols,
    required bool hasIpv6,
    required int totalCount,
    required int connectedCount,
    required int offlineCount,
    required Color onlineColor,
  }) {
    final isProtocolView =
        state.usageViewMode == UsageStatsViewMode.protocols && hasProtocols;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 38,
                child: TextField(
                  key: const Key('usage_search_field'),
                  controller: _usageSearchController,
                  onChanged: controller.setUsageSearchQuery,
                  style: const TextStyle(fontSize: 13),
                  decoration: InputDecoration(
                    hintText: isProtocolView
                        ? 'Search Layer-7 protocols or devices...'
                        : 'Filter by name, IP, MAC, protocol...',
                    prefixIcon: const Icon(Icons.search, size: 18),
                    prefixIconConstraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    suffixIcon: state.usageSearchQuery.isNotEmpty
                        ? IconButton(
                            tooltip: 'Clear filter',
                            icon: const Icon(Icons.clear, size: 16),
                            onPressed: () {
                              _usageSearchController.clear();
                              controller.setUsageSearchQuery('');
                            },
                          )
                        : null,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 0,
                    ),
                    filled: true,
                    fillColor: colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.5,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            PopupMenuButton<UsageStatsSortMode>(
              key: const Key('usage_sort_button'),
              icon: Icon(Icons.sort_rounded, color: colorScheme.primary),
              tooltip: 'Sort usage',
              initialValue: state.usageSortMode,
              onSelected: controller.setUsageSortMode,
              itemBuilder: (_) => [
                for (final entry in const [
                  (UsageStatsSortMode.totalBytes, 'Highest Total Data'),
                  (UsageStatsSortMode.downloadBytes, 'Highest Download'),
                  (UsageStatsSortMode.uploadBytes, 'Highest Upload'),
                  (UsageStatsSortMode.conns, 'Most Connections'),
                  (UsageStatsSortMode.name, 'Name (A–Z)'),
                ])
                  CheckedPopupMenuItem(
                    value: entry.$1,
                    checked: state.usageSortMode == entry.$1,
                    child: Text(
                      entry.$2,
                      style: TextStyle(
                        fontWeight: state.usageSortMode == entry.$1
                            ? FontWeight.bold
                            : FontWeight.normal,
                        color: state.usageSortMode == entry.$1
                            ? colorScheme.primary
                            : null,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              if (hasProtocols) ...[
                SegmentedButton<UsageStatsViewMode>(
                  key: const Key('usage_view_mode_segmented'),
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: UsageStatsViewMode.devices,
                      icon: Icon(Icons.devices_rounded, size: 15),
                      label: Text('By Device', style: TextStyle(fontSize: 12)),
                    ),
                    ButtonSegment(
                      value: UsageStatsViewMode.protocols,
                      icon: Icon(Icons.apps_rounded, size: 15),
                      label: Text(
                        'By Protocol',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                  selected: {state.usageViewMode},
                  onSelectionChanged: (sel) =>
                      controller.setUsageViewMode(sel.first),
                  style: SegmentedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              if (!isProtocolView) ...[
                ChoiceChip(
                  label: Text('All ($totalCount)'),
                  selected: _usageFilter == 'all',
                  onSelected: (sel) {
                    if (sel) setState(() => _usageFilter = 'all');
                  },
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  avatar: Icon(Icons.circle, size: 9, color: onlineColor),
                  label: Text('Connected ($connectedCount)'),
                  selected: _usageFilter == 'connected',
                  onSelected: (sel) {
                    if (sel) setState(() => _usageFilter = 'connected');
                  },
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  avatar: Icon(
                    Icons.circle_outlined,
                    size: 9,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  label: Text('Not Connected ($offlineCount)'),
                  selected: _usageFilter == 'offline',
                  onSelected: (sel) {
                    if (sel) setState(() => _usageFilter = 'offline');
                  },
                ),
              ],
              if (hasIpv6 || state.usageIpFamilyFilter != 'all') ...[
                if (!isProtocolView) const SizedBox(width: 8),
                if (isProtocolView) ...[
                  ChoiceChip(
                    label: const Text('All Families'),
                    selected: state.usageIpFamilyFilter == 'all',
                    onSelected: (sel) {
                      if (sel) controller.setUsageIpFamilyFilter('all');
                    },
                  ),
                  const SizedBox(width: 8),
                ],
                ChoiceChip(
                  label: const Text('IPv4'),
                  selected: state.usageIpFamilyFilter == 'ipv4',
                  onSelected: (sel) =>
                      controller.setUsageIpFamilyFilter(sel ? 'ipv4' : 'all'),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('IPv6'),
                  selected: state.usageIpFamilyFilter == 'ipv6',
                  onSelected: (sel) =>
                      controller.setUsageIpFamilyFilter(sel ? 'ipv6' : 'all'),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildUsageEmptyNotice(ColorScheme colorScheme, String message) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 20),
      child: Center(
        child: Text(
          message,
          style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant),
          textAlign: TextAlign.center,
        ),
      ),
    );
  }

  Widget _buildUsageDeviceRow(
    BuildContext context, {
    required UsageStatsItem item,
    required int periodTotalBytes,
    required ColorScheme colorScheme,
    required Color rxColor,
    required Color txColor,
    required Color onlineColor,
  }) {
    final normMac = NlbwmonReport.normalizeMac(item.mac);
    final expandKey = normMac == '00:00:00:00:00:00'
        ? '$normMac|${item.ip ?? ''}'
        : normMac;
    final isExpanded = _expandedUsageMacs.contains(expandKey);
    final canExpand =
        item.protocolBreakdown.isNotEmpty ||
        item.ipAddresses.length > 1 ||
        item.totalPackets > 0 ||
        (item.ipv4Bytes > 0 && item.ipv6Bytes > 0);

    final isMacName =
        NlbwmonReport.normalizeMac(item.displayName) == normMac &&
        normMac.isNotEmpty;
    final isIpName =
        item.ip != null &&
        item.ip!.isNotEmpty &&
        item.displayName.trim() == item.ip!.trim();
    final shareRatio = periodTotalBytes > 0
        ? (item.totalBytes / periodTotalBytes).clamp(0.0, 1.0)
        : 0.0;

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: !canExpand
          ? null
          : () => setState(() {
              if (isExpanded) {
                _expandedUsageMacs.remove(expandKey);
              } else {
                _expandedUsageMacs.add(expandKey);
              }
            }),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: item.isConnected
                        ? onlineColor
                        : colorScheme.outlineVariant,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 4,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.displayName,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.bold,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (!isMacName) ...[
                        const SizedBox(height: 1.5),
                        Text(
                          item.mac,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      if (item.ip != null &&
                          item.ip!.isNotEmpty &&
                          !isIpName) ...[
                        const SizedBox(height: 1),
                        Text(
                          item.ip!,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      if (item.conns > 0 || item.layer7 != null) ...[
                        const SizedBox(height: 1.5),
                        Text(
                          item.layer7 != null
                              ? '${_formatCompactCount(item.conns)} conns • ${item.layer7}'
                              : '${_formatCompactCount(item.conns)} conns',
                          style: TextStyle(
                            fontSize: 10,
                            color: colorScheme.onSurfaceVariant,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          item.formattedTotalBytes,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (canExpand) ...[
                          const SizedBox(width: 2),
                          Icon(
                            isExpanded
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                            size: 16,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    _buildUsageRxTxRow(
                      item.formattedDownloadBytes,
                      item.formattedUploadBytes,
                      rxColor,
                      txColor,
                    ),
                  ],
                ),
              ],
            ),
            if (periodTotalBytes > 0 && item.totalBytes > 0)
              _buildShareProgressBar(
                leftInset: 18,
                shareRatio: shareRatio,
                colorScheme: colorScheme,
              ),
            if (isExpanded && canExpand)
              _buildUsageDeviceDrilldown(
                item: item,
                shareRatio: shareRatio,
                colorScheme: colorScheme,
                rxColor: rxColor,
                txColor: txColor,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildUsageDeviceDrilldown({
    required UsageStatsItem item,
    required double shareRatio,
    required ColorScheme colorScheme,
    required Color rxColor,
    required Color txColor,
  }) {
    final sharePct = (shareRatio * 100).toStringAsFixed(1);
    return Container(
      margin: const EdgeInsets.only(left: 18, top: 8, bottom: 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Text(
                'Share: $sharePct%',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: colorScheme.onSurface,
                ),
              ),
              if (item.totalPackets > 0)
                Text(
                  'Packets: ↓ ${_formatCompactCount(item.rxPackets)} • ↑ ${_formatCompactCount(item.txPackets)}',
                  style: TextStyle(
                    fontSize: 11,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              if (item.ipv4Bytes > 0 && item.ipv6Bytes > 0)
                Text(
                  'IPv4 ${Client.formatBytes(item.ipv4Bytes)} • IPv6 ${Client.formatBytes(item.ipv6Bytes)}',
                  style: TextStyle(
                    fontSize: 11,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          if (item.ipAddresses.length > 1) ...[
            const SizedBox(height: 4),
            Text(
              'IPs: ${item.ipAddresses.join(' • ')}',
              style: TextStyle(
                fontSize: 10.5,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (item.protocolBreakdown.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Top Protocols',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.bold,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            ...item.protocolBreakdown.take(5).map((proto) {
              final protoRatio = item.totalBytes > 0
                  ? (proto.totalBytes / item.totalBytes).clamp(0.0, 1.0)
                  : 0.0;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 2.5),
                child: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Text(
                        proto.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: protoRatio,
                          minHeight: 4,
                          backgroundColor: colorScheme.surfaceContainerHighest,
                          valueColor: AlwaysStoppedAnimation<Color>(rxColor),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      proto.formattedTotalBytes,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '(${(protoRatio * 100).toStringAsFixed(0)}%)',
                      style: TextStyle(
                        fontSize: 10,
                        color: txColor,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _buildUsageProtocolRow(
    BuildContext context, {
    required ProtocolUsageSummary proto,
    required int periodTotalBytes,
    required ColorScheme colorScheme,
    required Color rxColor,
    required Color txColor,
  }) {
    final isExpanded = _expandedUsageProtocols.contains(proto.name);
    final shareRatio = periodTotalBytes > 0
        ? (proto.totalBytes / periodTotalBytes).clamp(0.0, 1.0)
        : 0.0;

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: proto.topDevices.isEmpty
          ? null
          : () => setState(() {
              if (isExpanded) {
                _expandedUsageProtocols.remove(proto.name);
              } else {
                _expandedUsageProtocols.add(proto.name);
              }
            }),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.lan_outlined, size: 18, color: colorScheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        proto.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 1.5),
                      Text(
                        '${proto.deviceCount} devices • ${_formatCompactCount(proto.conns)} conns • ${(shareRatio * 100).toStringAsFixed(1)}%',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          proto.formattedTotalBytes,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (proto.topDevices.isNotEmpty) ...[
                          const SizedBox(width: 2),
                          Icon(
                            isExpanded
                                ? Icons.expand_less_rounded
                                : Icons.expand_more_rounded,
                            size: 16,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    _buildUsageRxTxRow(
                      proto.formattedDownloadBytes,
                      proto.formattedUploadBytes,
                      rxColor,
                      txColor,
                    ),
                  ],
                ),
              ],
            ),
            if (periodTotalBytes > 0 && proto.totalBytes > 0)
              _buildShareProgressBar(
                leftInset: 28,
                shareRatio: shareRatio,
                colorScheme: colorScheme,
              ),
            if (isExpanded && proto.topDevices.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(left: 28, top: 8, bottom: 4),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Top Devices Using ${proto.name}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    ...proto.topDevices.map(
                      (d) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                d.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              Client.formatBytes(d.totalBytes),
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildUsageRxTxRow(
    String down,
    String up,
    Color rxColor,
    Color txColor,
  ) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.arrow_downward_rounded, size: 10, color: rxColor),
        Text(
          down,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w600,
            color: rxColor,
          ),
        ),
        const SizedBox(width: 4),
        Icon(Icons.arrow_upward_rounded, size: 10, color: txColor),
        Text(
          up,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w600,
            color: txColor,
          ),
        ),
      ],
    );
  }

  Widget _buildShareProgressBar({
    required double leftInset,
    required double shareRatio,
    required ColorScheme colorScheme,
  }) {
    return Padding(
      padding: EdgeInsets.only(left: leftInset, top: 4),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(3),
        child: LinearProgressIndicator(
          value: shareRatio,
          minHeight: 3,
          backgroundColor: colorScheme.surfaceContainerHighest,
          valueColor: AlwaysStoppedAnimation<Color>(colorScheme.primary),
        ),
      ),
    );
  }

  static String _formatCompactCount(int count) {
    if (count >= 1000000) return '${(count / 1000000).toStringAsFixed(1)}M';
    if (count >= 1000) return '${(count / 1000).toStringAsFixed(1)}K';
    return '$count';
  }
}

class _SliverTabBarDelegate extends SliverPersistentHeaderDelegate {
  final TabBar tabBar;
  final Color backgroundColor;

  _SliverTabBarDelegate(this.tabBar, this.backgroundColor);

  @override
  double get minExtent => tabBar.preferredSize.height;
  @override
  double get maxExtent => tabBar.preferredSize.height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return Container(color: backgroundColor, child: tabBar);
  }

  @override
  bool shouldRebuild(_SliverTabBarDelegate oldDelegate) {
    return tabBar != oldDelegate.tabBar ||
        backgroundColor != oldDelegate.backgroundColor;
  }
}
