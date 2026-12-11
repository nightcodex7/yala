// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/services/router_discovery_service.dart';
import 'package:yet_another_luci_app/widgets/luci_smooth_spinner.dart';

/// On-demand modal bottom sheet that scans the active private LAN subnet
/// for OpenWrt / LuCI routers and lets the user pick one to populate login or setup forms.
class RouterDiscoverySheet extends StatefulWidget {
  final RouterDiscoveryService? discoveryService;

  const RouterDiscoverySheet({super.key, this.discoveryService});

  /// Requests local network permission (if needed) with Play Store-compliant rationale,
  /// then opens the discovery bottom sheet and returns the tapped [DiscoveredRouter], if any.
  static Future<DiscoveredRouter?> show(
    BuildContext context, {
    RouterDiscoveryService? discoveryService,
  }) async {
    final hasPermission =
        await LocalNetworkPermissionService.requestWithRationale(context);
    if (!hasPermission || !context.mounted) return null;

    return showModalBottomSheet<DiscoveredRouter>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) =>
          RouterDiscoverySheet(discoveryService: discoveryService),
    );
  }

  @override
  State<RouterDiscoverySheet> createState() => _RouterDiscoverySheetState();
}

class _RouterDiscoverySheetState extends State<RouterDiscoverySheet> {
  late final RouterDiscoveryService _discoveryService;
  DiscoveryCancelToken? _cancelToken;

  bool _isScanning = false;
  int _completedHosts = 0;
  int _totalHosts = 0;
  List<DiscoveredRouter> _discoveredRouters = const [];
  DiscoveryScanResult? _lastResult;

  @override
  void initState() {
    super.initState();
    _discoveryService = widget.discoveryService ?? RouterDiscoveryService();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_startScan());
      }
    });
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _startScan() async {
    if (_isScanning) return;
    _cancelToken?.cancel();
    final token = DiscoveryCancelToken();
    _cancelToken = token;

    setState(() {
      _isScanning = true;
      _completedHosts = 0;
      _totalHosts = 0;
      _discoveredRouters = const [];
      _lastResult = null;
    });

    try {
      final result = await _discoveryService.discoverRouters(
        cancelToken: token,
        onProgress: (progress) {
          if (!mounted || token.isCancelled) return;
          setState(() {
            _completedHosts = progress.completedHosts;
            _totalHosts = progress.totalHosts;
            _discoveredRouters = progress.discoveredRouters;
          });
        },
      );

      if (!mounted) return;
      setState(() {
        _isScanning = false;
        _lastResult = result;
        _discoveredRouters = result.routers;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isScanning = false;
      });
    }
  }

  void _stopScan() {
    _cancelToken?.cancel();
    if (mounted) {
      setState(() {
        _isScanning = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final maxHeight = MediaQuery.of(context).size.height * 0.72;

    final scanStatus = _lastResult?.status;
    final bool permissionBlocked =
        !_isScanning &&
        (scanStatus == DiscoveryScanStatus.permissionBlocked ||
            scanStatus == DiscoveryScanStatus.permissionRevoked);
    final bool permissionBridgeError =
        !_isScanning && scanStatus == DiscoveryScanStatus.permissionBridgeError;
    final bool networkChanged =
        !_isScanning && scanStatus == DiscoveryScanStatus.networkChanged;
    final bool noPrivateLan =
        !_isScanning &&
        !permissionBlocked &&
        !permissionBridgeError &&
        !networkChanged &&
        _lastResult != null &&
        (!_lastResult!.hasActiveLanInterface || !_lastResult!.isPrivateLan);
    final bool hasStaleResults =
        !_isScanning && (_lastResult?.hasStalePartialResults ?? false);

    final double? progressValue = _totalHosts > 0
        ? (_completedHosts / _totalHosts).clamp(0.0, 1.0)
        : null;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          4,
          20,
          MediaQuery.of(context).viewInsets.bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.wifi_find_rounded,
                    color: colorScheme.primary,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n?.discoverRoutersTitle ?? 'Find Routers on Network',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l10n?.discoverRoutersSubtitle ??
                            'Scan your local Wi-Fi or LAN subnet for OpenWrt routers.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Progress bar and status line
            if (_isScanning) ...[
              Row(
                children: [
                  LuciSmoothSpinner(
                    size: 16,
                    strokeWidth: 2,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _totalHosts > 0
                          ? (l10n?.discoverRoutersScanning(
                                  _completedHosts,
                                  _totalHosts,
                                ) ??
                                'Scanning network... ($_completedHosts/$_totalHosts)')
                          : (l10n?.discoverRoutersSubtitle ??
                                'Scanning local network...'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: colorScheme.primary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: progressValue,
                  minHeight: 6,
                  backgroundColor: colorScheme.surfaceContainerHighest,
                ),
              ),
              const SizedBox(height: 14),
            ] else if (_lastResult != null &&
                !noPrivateLan &&
                !permissionBlocked &&
                !permissionBridgeError) ...[
              Row(
                children: [
                  Icon(
                    hasStaleResults || networkChanged
                        ? Icons.warning_amber_rounded
                        : _discoveredRouters.isNotEmpty
                        ? Icons.check_circle_rounded
                        : Icons.info_outline_rounded,
                    size: 16,
                    color: hasStaleResults || networkChanged
                        ? colorScheme.error
                        : _discoveredRouters.isNotEmpty
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      hasStaleResults
                          ? (scanStatus == DiscoveryScanStatus.permissionRevoked
                                ? 'Scan stopped: Local Network permission revoked (partial results may be stale)'
                                : scanStatus ==
                                      DiscoveryScanStatus.networkChanged
                                ? 'Scan stopped: Active network changed (partial results may be stale)'
                                : 'Scan interrupted • ${_discoveredRouters.length} partial router(s)')
                          : networkChanged
                          ? 'Active Wi-Fi or LAN changed during scan. Run a fresh scan.'
                          : (l10n?.discoverRoutersCompleteCount(
                                  _discoveredRouters.length,
                                ) ??
                                'Scan complete • ${_discoveredRouters.length} router(s) found'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: hasStaleResults || networkChanged
                            ? colorScheme.error
                            : colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],

            // Discovered routers list or empty/recovery states
            Flexible(
              child: permissionBridgeError && _discoveredRouters.isEmpty
                  ? SingleChildScrollView(
                      child: _buildEmptyState(
                        context,
                        icon: Icons.warning_amber_rounded,
                        title: 'Permission Status Unavailable',
                        description:
                            'Could not verify Android Local Network permission state with the system bridge. Retry the scan or restart the app.',
                      ),
                    )
                  : permissionBlocked && _discoveredRouters.isEmpty
                  ? SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildEmptyState(
                            context,
                            icon: Icons.gpp_bad_rounded,
                            title:
                                l10n?.localNetworkPermissionDeniedTitle ??
                                'Local Network Access Denied',
                            description:
                                l10n?.localNetworkPermissionDeniedDesc ??
                                'Local network access was denied or revoked. Allow Local Network access to discover routers on Wi-Fi or LAN.',
                          ),
                          const SizedBox(height: 12),
                          FilledButton.tonalIcon(
                            key: const ValueKey('discovery_grant_perm_btn'),
                            onPressed: () async {
                              final ok =
                                  await LocalNetworkPermissionService.requestWithRationale(
                                    context,
                                  );
                              if (ok && mounted) {
                                unawaited(_startScan());
                              }
                            },
                            icon: const Icon(Icons.security_rounded, size: 18),
                            label: Text(
                              _lastResult?.permissionStatus ==
                                      LocalNetworkPermissionStatus
                                          .deniedSettingsRequired
                                  ? (l10n?.localNetworkPermissionBtnOpenSettings ??
                                        'Open App Settings')
                                  : (l10n?.actionRetry ?? 'Allow Access'),
                            ),
                          ),
                        ],
                      ),
                    )
                  : noPrivateLan
                  ? SingleChildScrollView(
                      child: _buildEmptyState(
                        context,
                        icon: Icons.wifi_off_rounded,
                        title:
                            l10n?.discoverRoutersNoLanTitle ??
                            'No Local Wi-Fi or LAN Detected',
                        description:
                            l10n?.discoverRoutersNoLanDesc ??
                            'Connect to your router\'s Wi-Fi or local Ethernet network (private IPv4 subnet) to scan for routers.',
                      ),
                    )
                  : networkChanged && _discoveredRouters.isEmpty
                  ? SingleChildScrollView(
                      child: _buildEmptyState(
                        context,
                        icon: Icons.wifi_find_rounded,
                        title: 'Network Changed During Scan',
                        description:
                            'Your Wi-Fi or LAN interface changed while scanning. Tap Scan Again to probe the current subnet.',
                      ),
                    )
                  : _discoveredRouters.isEmpty && !_isScanning
                  ? SingleChildScrollView(
                      child: _buildEmptyState(
                        context,
                        icon: Icons.router_outlined,
                        title:
                            l10n?.discoverRoutersNoneFoundTitle ??
                            'No OpenWrt Routers Found',
                        description:
                            l10n?.discoverRoutersNoneFoundDesc ??
                            'No devices responded as OpenWrt/LuCI on ports 80 or 443. You can still enter the router IP manually.',
                      ),
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (permissionBlocked && hasStaleResults)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: OutlinedButton.icon(
                              key: const ValueKey('discovery_grant_perm_btn'),
                              onPressed: () async {
                                final ok =
                                    await LocalNetworkPermissionService.requestWithRationale(
                                      context,
                                    );
                                if (ok && mounted) {
                                  unawaited(_startScan());
                                }
                              },
                              icon: const Icon(
                                Icons.security_rounded,
                                size: 18,
                              ),
                              label: Text(
                                l10n?.localNetworkPermissionBtnOpenSettings ??
                                    'Open App Settings',
                              ),
                            ),
                          ),
                        Flexible(
                          child: ListView.separated(
                            shrinkWrap: true,
                            itemCount: _discoveredRouters.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 8),
                            itemBuilder: (context, index) {
                              final router = _discoveredRouters[index];
                              return _buildRouterTile(context, router);
                            },
                          ),
                        ),
                      ],
                    ),
            ),

            const SizedBox(height: 16),

            // Bottom action buttons
            Row(
              children: [
                if (_isScanning) ...[
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const ValueKey('discovery_stop_btn'),
                      onPressed: _stopScan,
                      icon: const Icon(Icons.stop_rounded, size: 18),
                      label: Text(l10n?.discoverRoutersStopScan ?? 'Stop Scan'),
                    ),
                  ),
                  const SizedBox(width: 10),
                ] else ...[
                  Expanded(
                    child: FilledButton.icon(
                      key: const ValueKey('discovery_rescan_btn'),
                      onPressed: _startScan,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(
                        l10n?.discoverRoutersScanAgain ?? 'Scan Again',
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                TextButton(
                  key: const ValueKey('discovery_close_btn'),
                  onPressed: () {
                    _cancelToken?.cancel();
                    Navigator.of(context).pop();
                  },
                  child: Text(l10n?.actionClose ?? 'Close'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRouterTile(BuildContext context, DiscoveredRouter router) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Material(
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          _cancelToken?.cancel();
          Navigator.of(context).pop(router);
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: colorScheme.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
          child: Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: colorScheme.primaryContainer,
                child: Icon(
                  router.useHttps ? Icons.https_outlined : Icons.router_rounded,
                  size: 18,
                  color: colorScheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      router.ipAddress,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      router.label ?? 'OpenWrt / LuCI',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: router.useHttps
                      ? colorScheme.primaryContainer
                      : colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  router.useHttps ? 'HTTPS' : 'HTTP',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: router.useHttps
                        ? colorScheme.onPrimaryContainer
                        : colorScheme.onSecondaryContainer,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                color: colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String description,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        children: [
          Icon(icon, size: 36, color: colorScheme.outline),
          const SizedBox(height: 10),
          Text(
            title,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            description,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
