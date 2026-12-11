// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/client_speed_limit.dart';
import 'package:yet_another_luci_app/models/rpc_result.dart';
import 'package:yet_another_luci_app/modules/core/luci_module_registry.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/biometric_gate_helper.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import 'package:yet_another_luci_app/widgets/package_install_dialog.dart';

/// Opens [PackageInstallDialog] to run full storage, read-only overlay,
/// package-engine, and RPC-permission checks before directly installing
/// `tc-tiny` (with automatic `tc` / `kmod-sched-core` handling).
///
/// Returns `true` if installation succeeded; `false` if cancelled or failed.
Future<bool> showThrottlingPackageInstallFlow(
  BuildContext context,
  AppState appState,
  BandwidthThrottlingPrerequisites prereqs, {
  String? routerId,
}) async {
  final l10n = AppLocalizations.of(context);
  final pkg = prereqs.primaryPackageToInstall;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (_) => PackageInstallDialog(
      title:
          l10n?.throttlingPkgInstallTitle ?? 'Install Traffic Control Packages',
      packageName: pkg,
      estimatedSizeLabel: prereqs.estimatedSizeLabel,
      minRecommendedBytes: prereqs.minRecommendedBytes,
      permissionActionName: 'Bandwidth Throttling Package Installation',
      icon: Icons.traffic_rounded,
      fallbackSubtitle:
          l10n?.bandwidthThrottlingTitle ?? 'Bandwidth Throttling',
      packageDescription:
          l10n?.throttlingPkgInstallDesc ??
          'Installs tc-tiny and kmod-sched-core kernel schedulers (sch_htb, cls_u32) required on OpenWrt to enforce per-client download bandwidth limits and legacy upload policing.',
      extraNotice:
          l10n?.throttlingPkgInstallNotice ??
          'Kernel scheduler modules are included automatically (with automatic tc fallback on legacy OpenWrt). Requires active router internet access and free /overlay storage.',
    ),
  );

  if (confirmed != true || !context.mounted) return false;

  if (appState.biometricPreferences.requireForPackageChanges) {
    final gate = await BiometricGateHelper.verify(
      context,
      appState: appState,
      localizedReason:
          l10n?.biometricPromptReasonPackageChanges ??
          'Authenticate to install or uninstall router packages',
    );
    if (!context.mounted || !gate.isVerified) return false;
  }

  const actionKey = 'throttling_package_install';
  final installingTitle = l10n?.pkgInstallingToast(pkg) ?? 'Installing $pkg...';
  final successTitle =
      l10n?.pkgInstalledSuccess(pkg) ?? '$pkg installed successfully.';
  final failTitle = l10n?.modSqmInstallFailedTitle ?? 'Installation Failed';

  context.showToastLoading(
    installingTitle,
    actionKey: actionKey,
    timeout: const Duration(seconds: 120),
  );

  late final RpcResult<String> res;
  try {
    res = await appState.installBandwidthThrottlingPackages(
      routerId: routerId,
      onUpdatingPackageLists: () {
        if (context.mounted) {
          context.showToastLoading(
            'Updating package lists...',
            actionKey: actionKey,
            timeout: const Duration(seconds: 120),
          );
        }
      },
      onInstallingPackage: () {
        if (context.mounted) {
          context.showToastLoading(
            installingTitle,
            actionKey: actionKey,
            timeout: const Duration(seconds: 120),
          );
        }
      },
    );
  } catch (e) {
    LuciToastManager.dismissAllLoading();
    LuciToastManager.safeShowError(
      context.mounted ? context : null,
      failTitle,
      subtitle: LuciToastManager.parseErrorReason(e),
      actionKey: actionKey,
    );
    return false;
  }

  if (!context.mounted) {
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
    return res.isSuccess;
  }

  if (res.isSuccess) {
    LuciToastManager.safeShowSuccess(
      context,
      successTitle,
      actionKey: actionKey,
    );
    return true;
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
    packageName: pkg,
    result: res,
    onOpenPackageManager: packageModule == null
        ? null
        : () {
            if (!context.mounted) return;
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (ctx) => packageModule.buildScreen(ctx),
              ),
            );
          },
  );
  return false;
}

/// Disables software and hardware firewall flow offloading and shows progress
/// feedback via toasts, then refreshes cached throttling prerequisites.
Future<bool> disableThrottlingFlowOffloading(
  BuildContext context,
  AppState appState, {
  String? routerId,
}) async {
  final l10n = AppLocalizations.of(context);
  const actionKey = 'throttling_disable_flow_offload';

  if (context.mounted) {
    context.showToastLoading(
      l10n?.throttlingDisablingOffloadTitle ?? 'Disabling Flow Offloading',
      subtitle:
          l10n?.throttlingDisablingOffloadSubtitle ??
          'Disabling firewall flow offloading and reloading...',
      actionKey: actionKey,
    );
  }

  final success = await appState.updateFirewallFlowOffloading(
    software: false,
    hardware: false,
    context: context.mounted ? context : null,
  );

  if (success) {
    await appState.checkBandwidthThrottlingPrerequisites(
      routerId: routerId,
      forceRefresh: true,
    );
  }

  if (context.mounted) {
    if (success) {
      context.showToastSuccess(
        l10n?.throttlingOffloadDisabledTitle ?? 'Flow Offloading Disabled',
        subtitle:
            l10n?.throttlingOffloadDisabledSubtitle ??
            'Firewall flow offloading disabled. Bandwidth limits are active.',
        actionKey: actionKey,
      );
    } else {
      context.showToastError(
        l10n?.throttlingOffloadDisableFailedTitle ??
            'Failed to Disable Offloading',
        subtitle:
            l10n?.throttlingOffloadDisableFailedSubtitle ??
            'Please check your firewall settings.',
        actionKey: actionKey,
      );
    }
  }
  return success;
}

/// Shows a conflict warning when hardware or software firewall flow offloading
/// is active before applying a per-client bandwidth limit.
///
/// Mirrors [showFlowOffloadingWarningDialog] in `sqm_flow_offloading_dialog.dart`.
/// Returns `true` if the user chooses "Apply Anyway" or disables offloading,
/// or `false` if cancelled.
Future<bool> showThrottlingFlowOffloadWarningDialog(
  BuildContext context,
  AppState appState,
  BandwidthThrottlingPrerequisites prereqs, {
  String? routerId,
}) async {
  final l10n = AppLocalizations.of(context);
  final theme = Theme.of(context);

  final String offloadSummary;
  if (prereqs.hardwareFlowOffloading) {
    offloadSummary =
        l10n?.throttlingFlowOffloadBannerHwDesc ??
        'Hardware flow offloading is enabled in your firewall. Active connections bypass both download and upload speed limits in hardware.';
  } else {
    offloadSummary =
        l10n?.throttlingFlowOffloadBannerSwDesc ??
        'Software flow offloading is enabled in your firewall. Forwarded bridge traffic may bypass per-client download speed limits.';
  }

  final result = await showDialog<dynamic>(
    context: context,
    builder: (ctx) => AlertDialog(
      actionsOverflowButtonSpacing: 8,
      actionsOverflowDirection: VerticalDirection.down,
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: theme.colorScheme.error.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.warning_amber_rounded,
              color: theme.colorScheme.error,
              size: 24,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              l10n?.throttlingFlowOffloadBannerTitle ??
                  'Flow Offloading Active',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Text(
          l10n?.throttlingFlowOffloadDialogContent(offloadSummary) ??
              '$offloadSummary\n\nTo make per-client download and upload limits take effect reliably on all flows, disable flow offloading in Firewall settings.\n\nDo you want to apply the limit anyway?',
          style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(l10n?.actionCancel ?? 'Cancel'),
        ),
        FilledButton.tonal(
          onPressed: () => Navigator.of(ctx).pop('disable'),
          child: Text(
            l10n?.throttlingDisableOffloadBtn ?? 'Disable in Firewall',
          ),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: theme.colorScheme.error,
            foregroundColor: theme.colorScheme.onError,
          ),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(l10n?.throttlingProceedAnywayBtn ?? 'Apply Anyway'),
        ),
      ],
    ),
  );

  if (result == 'disable' && context.mounted) {
    return await disableThrottlingFlowOffloading(
      context,
      appState,
      routerId: routerId,
    );
  }

  return result == true;
}

/// Shared inline advisory cards surfacing missing QoS packages (`tc-tiny`)
/// and conflicting firewall flow offloading across throttling UI surfaces.
class ThrottlingPreflightBanners extends StatelessWidget {
  final BandwidthThrottlingPrerequisites prerequisites;
  final bool isBusy;
  final bool compact;
  final VoidCallback onInstallPackages;
  final VoidCallback onDisableOffloading;

  const ThrottlingPreflightBanners({
    super.key,
    required this.prerequisites,
    required this.onInstallPackages,
    required this.onDisableOffloading,
    this.isBusy = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    if (prerequisites.probeFailed ||
        (!prerequisites.hasMissingRequiredPackages &&
            !prerequisites.hasAnyFlowOffloading)) {
      return const SizedBox.shrink();
    }

    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final pkg = prerequisites.primaryPackageToInstall;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (prerequisites.hasMissingRequiredPackages) ...[
          _PreflightBannerCard(
            icon: Icons.extension_off_rounded,
            iconColor: LuciStatusColors.errorColor(context),
            bgColor: LuciStatusColors.errorBg(context),
            borderColor: LuciStatusColors.errorBorder(context),
            titleColor: LuciStatusColors.errorText(context),
            title:
                l10n?.throttlingPkgMissingBannerTitle ??
                'Traffic Control (tc) Package Missing',
            description:
                l10n?.throttlingPkgMissingBannerDesc(pkg) ??
                'OpenWrt requires $pkg to enforce download speed limits. Upload limits on nftables routers still apply, while download limits require tc.',
            actionLabel:
                l10n?.throttlingInstallPackagesBtn ?? 'Install Packages',
            actionIcon: Icons.download_rounded,
            actionBgColor: theme.colorScheme.error,
            actionFgColor: theme.colorScheme.onError,
            isBusy: isBusy,
            compact: compact,
            onPressed: onInstallPackages,
          ),
          if (prerequisites.hasAnyFlowOffloading)
            SizedBox(height: compact ? 8 : 10),
        ],
        if (prerequisites.hasAnyFlowOffloading)
          _PreflightBannerCard(
            icon: Icons.warning_amber_rounded,
            iconColor: LuciStatusColors.warningColor(context),
            bgColor: LuciStatusColors.warningBg(context),
            borderColor: LuciStatusColors.warningBorder(context),
            titleColor: LuciStatusColors.warningText(context),
            title:
                l10n?.throttlingFlowOffloadBannerTitle ??
                'Flow Offloading Active',
            description: prerequisites.hardwareFlowOffloading
                ? (l10n?.throttlingFlowOffloadBannerHwDesc ??
                      'Hardware flow offloading is enabled in your firewall. Active connections bypass both download and upload speed limits in hardware.')
                : (l10n?.throttlingFlowOffloadBannerSwDesc ??
                      'Software flow offloading is enabled in your firewall. Forwarded bridge traffic may bypass per-client download speed limits.'),
            actionLabel:
                l10n?.throttlingDisableOffloadBtn ?? 'Disable in Firewall',
            actionIcon: Icons.flash_off_rounded,
            actionBgColor: LuciStatusColors.warningColor(context),
            actionFgColor:
                ThemeData.estimateBrightnessForColor(
                      LuciStatusColors.warningColor(context),
                    ) ==
                    Brightness.light
                ? Colors.black87
                : Colors.white,
            isBusy: isBusy,
            compact: compact,
            onPressed: onDisableOffloading,
          ),
      ],
    );
  }
}

class _PreflightBannerCard extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final Color bgColor;
  final Color borderColor;
  final Color titleColor;
  final String title;
  final String description;
  final String actionLabel;
  final IconData actionIcon;
  final Color actionBgColor;
  final Color actionFgColor;
  final bool isBusy;
  final bool compact;
  final VoidCallback onPressed;

  const _PreflightBannerCard({
    required this.icon,
    required this.iconColor,
    required this.bgColor,
    required this.borderColor,
    required this.titleColor,
    required this.title,
    required this.description,
    required this.actionLabel,
    required this.actionIcon,
    required this.actionBgColor,
    required this.actionFgColor,
    required this.isBusy,
    required this.compact,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: EdgeInsets.all(compact ? 10 : 12),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, color: iconColor, size: compact ? 18 : 20),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: titleColor,
                        fontSize: compact ? 12.5 : 13.5,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      description,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: titleColor.withValues(alpha: 0.9),
                        fontSize: compact ? 11.5 : 12,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              onPressed: isBusy ? null : onPressed,
              style: FilledButton.styleFrom(
                backgroundColor: actionBgColor,
                foregroundColor: actionFgColor,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
              ),
              icon: Icon(actionIcon, size: 15),
              label: Text(
                actionLabel,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
