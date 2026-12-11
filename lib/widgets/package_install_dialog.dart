// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/models/rpc_result.dart';
import 'package:yet_another_luci_app/modules/storage_monitoring/models/storage_info.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/rpc_permissions_dialog.dart';

/// Modal preflight dialog for one-click OpenWrt package installation.
///
/// Performs live on-demand storage verification ([AppState.getFreeDiskSpace]),
/// read-only overlay detection ([StorageOverview]), package manager engine
/// validation ([PackageManagerEngine]), package-manager execution checks
/// ([AppState.isMissingPackageManagerPermissions]), and low-storage warnings before
/// returning `true` on confirmation.
class PackageInstallDialog extends ConsumerStatefulWidget {
  final String title;
  final String packageName;
  final String packageDescription;
  final IconData icon;
  final int minRecommendedBytes;
  final String estimatedSizeLabel;
  final String permissionActionName;
  final String? fallbackSubtitle;
  final String? extraNotice;

  const PackageInstallDialog({
    super.key,
    required this.title,
    required this.packageName,
    required this.packageDescription,
    required this.permissionActionName,
    this.icon = Icons.extension_rounded,
    this.minRecommendedBytes = 500 * 1024,
    this.estimatedSizeLabel = '~500 KB',
    this.fallbackSubtitle,
    this.extraNotice,
  });

  /// Displays detailed diagnostics when package installation fails due to
  /// OOM termination, read-only overlay, insufficient space, or execution error.
  static Future<void> showErrorOutputDialog(
    BuildContext context, {
    required String packageName,
    required RpcResult<String> result,
    VoidCallback? onOpenPackageManager,
  }) {
    final l10n = AppLocalizations.of(context);
    final errorText =
        result.errorMessage ??
        'Unknown error occurred while installing $packageName';
    final isReadOnlyError = errorText.toLowerCase().contains(
      'read-only file system',
    );
    final isStorageError = result.isInsufficientStorage || isReadOnlyError;
    final isOomError = result.isMemoryExhausted;

    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        actionsOverflowButtonSpacing: 8,
        actionsOverflowDirection: VerticalDirection.down,
        title: Row(
          children: [
            Icon(
              Icons.error_outline_rounded,
              color: Theme.of(ctx).colorScheme.error,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                isStorageError
                    ? (isReadOnlyError
                          ? 'Filesystem is Read-Only'
                          : 'Insufficient Storage Space')
                    : (isOomError
                          ? 'Memory Exhaustion (OOM)'
                          : (l10n?.pkgExecutionOutputTitle ??
                                'Installation Output')),
                style: const TextStyle(fontSize: 16),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isOomError) ...[
                _DiagnosisNoticeBox(
                  icon: Icons.memory_rounded,
                  text:
                      'The router ran out of RAM while resolving package dependencies and terminated the package manager.\n\nTo resolve this:\n• Enable zram-swap or configure external swap space\n• Stop memory-intensive background services temporarily\n• Install packages individually or update feeds separately',
                  color: Colors.amber.shade800,
                  textColor: Colors.amber.shade900,
                ),
                const SizedBox(height: 12),
              ],
              if (isStorageError) ...[
                _DiagnosisNoticeBox(
                  icon: Icons.warning_amber_rounded,
                  text: isReadOnlyError
                      ? 'The router\'s root filesystem is mounted read-only because there is no space left in the flash overlay partition (/overlay).\n\nTo resolve this:\n• Free up flash space or remove unused packages\n• Run "firstboot" via SSH to reset the overlay\n• Use Extroot (USB drive) for expanded storage'
                      : 'The router does not have enough storage space on the flash partition to install $packageName.\n\nTo resolve this:\n• Free up flash space or remove unused packages\n• Use Extroot (USB drive) for expanded storage',
                  color: Colors.amber.shade800,
                  textColor: Colors.amber.shade900,
                ),
                const SizedBox(height: 12),
              ],
              if (result.errorCode != null) ...[
                Text(
                  'Exit code: ${result.errorCode}',
                  style: TextStyle(
                    color: Theme.of(ctx).colorScheme.error,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.88),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: SelectableText(
                  errorText,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11.5,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (onOpenPackageManager != null)
            TextButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                onOpenPackageManager();
              },
              child: Text(l10n?.pkgCardPackageManager ?? 'Package Manager'),
            ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  @override
  ConsumerState<PackageInstallDialog> createState() =>
      _PackageInstallDialogState();
}

class _DiagnosisNoticeBox extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;
  final Color textColor;

  const _DiagnosisNoticeBox({
    required this.icon,
    required this.text,
    required this.color,
    required this.textColor,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12, color: textColor, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}

class _PackageInstallDialogState extends ConsumerState<PackageInstallDialog> {
  bool _isLoadingStorage = true;
  bool _isStorageReadOnly = false;
  int? _availableBytes;
  String _targetMountPath = '/overlay';
  PackageManagerEngine _pkgMgr = PackageManagerEngine.none;

  @override
  void initState() {
    super.initState();
    final appState = ref.read(appStateProvider);
    _pkgMgr = appState.capabilities?.packageEngine ?? PackageManagerEngine.none;
    _assessStorageAndCapabilities(appState);
  }

  Future<void> _assessStorageAndCapabilities(AppState appState) async {
    _pkgMgr = appState.capabilities?.packageEngine ?? PackageManagerEngine.none;

    final dashboardData = appState.dashboardData;
    final storageOverview = StorageOverview.fromRpcData(
      dashboardData?['mountPoints'] ?? dashboardData?['sysInfo'],
      isReviewerMode: appState.reviewerModeEnabled,
    );
    final targetMount = storageOverview.overlayFs ?? storageOverview.rootFs;

    _targetMountPath = targetMount?.mountPath ?? '/overlay';
    _isStorageReadOnly =
        targetMount != null &&
        targetMount.isReadOnly &&
        targetMount.mountPath != '/rom';

    int? freeBytes;
    try {
      freeBytes = await appState.getFreeDiskSpace();
    } catch (_) {}

    if (mounted) {
      setState(() {
        _availableBytes = freeBytes;
        _isLoadingStorage = false;
      });
    }
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 KB';
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024).round()} KB';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final appState = ref.watch(appStateProvider);
    final caps = appState.capabilities;
    final effectivePkgMgr = caps?.packageEngine ?? _pkgMgr;
    final isRpcMissing = appState.isMissingPackageManagerPermissions;
    final isNoPackageManager =
        !appState.reviewerModeEnabled &&
        caps != null &&
        !caps.probeFailed &&
        caps.packageEngine == PackageManagerEngine.none;
    final isStorageFull =
        !_isLoadingStorage && _availableBytes != null && _availableBytes! <= 0;
    final isStorageBlocked = _isStorageReadOnly || isStorageFull;
    final isLowStorage =
        !isStorageBlocked &&
        _availableBytes != null &&
        _availableBytes! > 0 &&
        _availableBytes! < widget.minRecommendedBytes;
    final canInstall =
        !_isLoadingStorage &&
        !isStorageBlocked &&
        !isRpcMissing &&
        !isNoPackageManager;

    return AlertDialog(
      actionsOverflowButtonSpacing: 8,
      actionsOverflowDirection: VerticalDirection.down,
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              widget.icon,
              color: theme.colorScheme.primary,
              size: 24,
            ),
          ),
          const SizedBox(width: LuciSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  effectivePkgMgr == PackageManagerEngine.apk
                      ? 'Package Engine: APK'
                      : effectivePkgMgr == PackageManagerEngine.opkg
                      ? 'Package Engine: OPKG'
                      : (widget.fallbackSubtitle ?? 'OpenWrt Package'),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Live storage availability indicator
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.5,
                ),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: theme.colorScheme.outlineVariant.withValues(
                    alpha: 0.3,
                  ),
                ),
              ),
              child: Row(
                children: [
                  if (_isLoadingStorage)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    Icon(
                      isStorageBlocked
                          ? Icons.error_outline_rounded
                          : (isLowStorage
                                ? Icons.warning_amber_rounded
                                : (_availableBytes == null
                                      ? Icons.help_outline_rounded
                                      : Icons.storage_rounded)),
                      size: 16,
                      color: isStorageBlocked
                          ? theme.colorScheme.error
                          : (isLowStorage
                                ? LuciStatusColors.warningColor(context)
                                : (_availableBytes == null
                                      ? theme.colorScheme.onSurfaceVariant
                                      : LuciStatusColors.connectedColor(
                                          context,
                                        ))),
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _isLoadingStorage
                          ? 'Checking storage in $_targetMountPath...'
                          : (_availableBytes != null
                                ? 'Free space in $_targetMountPath: ${_formatBytes(_availableBytes!)}'
                                : 'Free space in $_targetMountPath: Unavailable'),
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: LuciSpacing.md),

            if (isRpcMissing) ...[
              _buildAlertBanner(
                context,
                icon: Icons.lock_outline_rounded,
                iconColor: LuciStatusColors.warningColor(context),
                bgColor: LuciStatusColors.warningBg(context),
                borderColor: LuciStatusColors.warningBorder(context),
                textColor: LuciStatusColors.warningText(context),
                message:
                    'Package installation is restricted because router RPC permissions are missing.',
              ),
              const SizedBox(height: LuciSpacing.sm),
            ],

            if (isNoPackageManager) ...[
              _buildAlertBanner(
                context,
                icon: Icons.extension_off_rounded,
                iconColor: theme.colorScheme.error,
                bgColor: LuciStatusColors.errorBg(context),
                borderColor: LuciStatusColors.errorBorder(context),
                textColor: LuciStatusColors.errorText(context),
                message:
                    l10n?.pkgMgrNotDetectedDesc ??
                    'This router image does not have an active OPKG or APK package manager installed.',
              ),
              const SizedBox(height: LuciSpacing.sm),
            ],

            if (isStorageBlocked) ...[
              _buildAlertBanner(
                context,
                icon: Icons.error_outline_rounded,
                iconColor: theme.colorScheme.error,
                bgColor: LuciStatusColors.errorBg(context),
                borderColor: LuciStatusColors.errorBorder(context),
                textColor: LuciStatusColors.errorText(context),
                message:
                    l10n?.modSqmStorageReadOnlyNotice ??
                    'Storage filesystem is read-only or full. Package installation cannot proceed.',
              ),
              const SizedBox(height: LuciSpacing.sm),
            ] else if (isLowStorage) ...[
              _buildAlertBanner(
                context,
                icon: Icons.warning_amber_rounded,
                iconColor: LuciStatusColors.warningColor(context),
                bgColor: LuciStatusColors.warningBg(context),
                borderColor: LuciStatusColors.warningBorder(context),
                textColor: LuciStatusColors.warningText(context),
                message:
                    'Storage is limited (${_formatBytes(_availableBytes!)} free). Installing ${widget.packageName} requires ${widget.estimatedSizeLabel} of flash space and may fail if insufficient.',
              ),
              const SizedBox(height: LuciSpacing.sm),
            ],

            Text(
              'Package to Install:',
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: LuciSpacing.xs),

            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: theme.colorScheme.primary, width: 2),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.check_circle_rounded,
                        color: theme.colorScheme.primary,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          widget.packageName,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          widget.estimatedSizeLabel,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 10,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    widget.packageDescription,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (widget.extraNotice != null &&
                      widget.extraNotice!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary.withValues(
                          alpha: 0.08,
                        ),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: theme.colorScheme.primary.withValues(
                            alpha: 0.25,
                          ),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 14,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              widget.extraNotice!,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurface,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n?.actionCancel ?? 'Cancel'),
        ),
        if (isRpcMissing)
          FilledButton.icon(
            onPressed: () {
              Navigator.of(context).pop(false);
              RpcPermissionsDialog.show(
                context,
                actionName: widget.permissionActionName,
              );
            },
            icon: const Icon(Icons.build_circle_outlined, size: 18),
            label: const Text('Fix Permissions'),
            style: FilledButton.styleFrom(
              backgroundColor: LuciStatusColors.warningColor(context),
            ),
          )
        else
          FilledButton.icon(
            onPressed: canInstall
                ? () => Navigator.of(context).pop(true)
                : null,
            icon: const Icon(Icons.download_rounded, size: 18),
            label: Text(l10n?.actionInstallNow ?? 'Install Now'),
          ),
      ],
    );
  }

  Widget _buildAlertBanner(
    BuildContext context, {
    required IconData icon,
    required Color iconColor,
    required Color bgColor,
    required Color borderColor,
    required Color textColor,
    required String message,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: iconColor, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12,
                color: textColor,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
