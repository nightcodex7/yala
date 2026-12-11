// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/models/rpc_result.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/biometric_gate_helper.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import 'package:yet_another_luci_app/widgets/rpc_permissions_dialog.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import '../models/package_info.dart';

import '../../../state/controllers/package_controller.dart';

class PackageManagerScreen extends ConsumerStatefulWidget {
  const PackageManagerScreen({super.key});

  @override
  ConsumerState<PackageManagerScreen> createState() =>
      _PackageManagerScreenState();
}

class _PackageManagerScreenState extends ConsumerState<PackageManagerScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounceTimer;
  String _searchQuery = '';
  List<OpenWrtPackage> _filteredInstalled = const [];
  List<OpenWrtPackage> _filteredAvailable = const [];
  List<OpenWrtPackage> _filteredUpgradable = const [];
  PackageManagerOverview? _overview;
  bool _isLoading = true;
  bool _isUpdatingLists = false;
  bool _isBulkUpgrading = false;
  int _loadEpoch = 0;
  String? _errorMessage;
  bool _isPermissionDenied = false;

  void _recomputeFilteredPackages() {
    final installedList = _overview?.installedPackages ?? const [];
    final availableList = _overview?.availablePackages ?? const [];
    final upgradableList = _overview?.upgradablePackages ?? const [];

    if (_searchQuery.isEmpty) {
      _filteredInstalled = installedList;
      _filteredAvailable = availableList;
      _filteredUpgradable = upgradableList;
      return;
    }

    _filteredInstalled = installedList.where((p) {
      return p.name.toLowerCase().contains(_searchQuery) ||
          p.description.toLowerCase().contains(_searchQuery);
    }).toList();

    _filteredAvailable = availableList.where((p) {
      return p.name.toLowerCase().contains(_searchQuery) ||
          p.description.toLowerCase().contains(_searchQuery);
    }).toList();

    _filteredUpgradable = upgradableList.where((p) {
      return p.name.toLowerCase().contains(_searchQuery) ||
          p.description.toLowerCase().contains(_searchQuery);
    }).toList();
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(() {
      if (mounted) setState(() {});
    });
    _searchController.addListener(() {
      _searchDebounceTimer?.cancel();
      _searchDebounceTimer = Timer(const Duration(milliseconds: 250), () {
        if (!mounted) return;
        final newQuery = _searchController.text.trim().toLowerCase();
        if (_searchQuery != newQuery) {
          setState(() {
            _searchQuery = newQuery;
            _recomputeFilteredPackages();
          });
        }
      });
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadPackages();
    });
  }

  @override
  void dispose() {
    _searchDebounceTimer?.cancel();
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<bool> _loadPackages({bool silent = false}) async {
    final epoch = ++_loadEpoch;
    if (!silent) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
        _isPermissionDenied = false;
      });
    }

    try {
      final appState = ref.read(appStateProvider);
      final res = await appState.fetchPackageManagerOverview();
      if (!mounted || epoch != _loadEpoch) return false;
      final l10n = AppLocalizations.of(context);
      final isOk = res.isSuccess && res.data != null;
      setState(() {
        _isLoading = false;
        if (isOk) {
          _overview = res.data;
          _errorMessage = null;
          _isPermissionDenied = false;
          _recomputeFilteredPackages();
          if (_overview != null &&
              _overview!.activeManager !=
                  appState.capabilities?.packageEngine) {
            appState.updatePackageEngine(_overview!.activeManager);
          }
        } else {
          _errorMessage =
              res.errorMessage ??
              (l10n?.pkgOverviewLoadError ??
                  'Could not read package overview from router.');
          _isPermissionDenied =
              res.isPermissionDenied ||
              (res.errorMessage != null &&
                  (res.errorMessage!.contains('code 6') ||
                      res.errorMessage!.toLowerCase().contains(
                        'permission denied',
                      )));
        }
      });
      return isOk;
    } catch (e) {
      if (mounted && epoch == _loadEpoch) {
        setState(() {
          _isLoading = false;
          _errorMessage = e.toString();
          _isPermissionDenied =
              e.toString().toLowerCase().contains('permission denied') ||
              e.toString().contains('code 6');
        });
      }
      return false;
    }
  }

  void _showCommandOutputDialog({
    required String title,
    required String output,
    int? exitCode,
    bool isError = true,
  }) {
    final isReadOnlyError = output.toLowerCase().contains(
      'read-only file system',
    );
    showDialog(
      context: context,
      builder: (context) {
        final l10n = AppLocalizations.of(context);
        final theme = Theme.of(context);
        return AlertDialog(
          actionsOverflowButtonSpacing: 8,
          actionsOverflowDirection: VerticalDirection.down,
          title: Row(
            children: [
              Icon(
                isError
                    ? Icons.error_outline_rounded
                    : Icons.info_outline_rounded,
                color: isError
                    ? theme.colorScheme.error
                    : theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isReadOnlyError) ...[
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: LuciStatusColors.warningBg(context),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: LuciStatusColors.warningBorder(context),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          color: LuciStatusColors.warningColor(context),
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            l10n?.pkgOverlayReadOnlyAdvice ??
                                'The router\'s root filesystem is mounted read-only because there is no space left in the flash overlay partition (/overlay).\n\nTo resolve this:\n• Free up flash space or remove unused packages\n• Run "firstboot" via SSH to reset the overlay\n• Use Extroot (USB drive) for expanded storage',
                            style: TextStyle(
                              fontSize: 12,
                              color: LuciStatusColors.warningText(context),
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (exitCode != null) ...[
                  Text(
                    l10n?.pkgCmdExitCode(exitCode) ?? 'Exit code: $exitCode',
                    style: TextStyle(
                      color: isError
                          ? theme.colorScheme.error
                          : theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.88),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    output.isNotEmpty
                        ? output
                        : (l10n?.pkgCmdNoOutput ?? 'No output returned.'),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      color: Colors.white,
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            if (output.isNotEmpty)
              TextButton.icon(
                icon: const Icon(Icons.copy_rounded, size: 14),
                label: Text(l10n?.pkgBtnCopyLog ?? 'Copy Log'),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: output));
                  context.showToastSuccess(
                    l10n?.pkgLogCopiedToast ?? 'Log copied to clipboard',
                  );
                },
              ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n?.actionConfirm ?? 'OK'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _handleUpdateLists() async {
    if (_isUpdatingLists || _isBulkUpgrading) return;
    final appState = ref.read(appStateProvider);
    final l10n = AppLocalizations.of(context);

    if (appState.isMissingPackageManagerPermissions) {
      await RpcPermissionsDialog.show(
        context,
        actionName: l10n?.pkgBtnUpdateLists ?? 'Update lists',
      );
      return;
    }

    setState(() => _isUpdatingLists = true);
    final loadingTitle = l10n?.pkgBtnUpdateLists ?? 'Updating package lists...';
    final loadingSubtitle =
        l10n?.pkgUpdatingListsToast ?? 'Fetching repository feeds...';
    final successTitle = l10n?.pkgBtnUpdateLists ?? 'Lists Updated';
    final successSubtitle =
        l10n?.pkgListsUpdatedSuccess ?? 'Package lists updated successfully.';
    final failTitle = l10n?.pkgListsUpdateFailed ?? 'Update Failed';
    final overviewErrFallback =
        l10n?.pkgOverviewLoadError ??
        'Could not read package overview from router.';
    final outputDialogTitle =
        l10n?.pkgExecutionOutputTitle ?? 'Package Manager Output';
    final commandFailedFallback =
        l10n?.pkgListsUpdateFailed ?? 'Command failed';

    context.showToastLoading(
      loadingTitle,
      subtitle: loadingSubtitle,
      actionKey: 'pkg_update_lists',
      timeout: const Duration(seconds: 120),
    );

    try {
      final res = await appState.updatePackageLists();
      if (!mounted) {
        LuciToastManager.dismissAllLoading();
        if (res.isSuccess) {
          LuciToastManager.safeShowSuccess(
            null,
            successTitle,
            subtitle: successSubtitle,
            actionKey: 'pkg_update_lists',
          );
        } else {
          LuciToastManager.safeShowError(
            null,
            failTitle,
            subtitle: res.userFriendlyPackageError,
            actionKey: 'pkg_update_lists',
          );
        }
        return;
      }

      if (res.isSuccess) {
        final reloaded = await _loadPackages(silent: true);
        if (!mounted) {
          LuciToastManager.dismissAllLoading();
          if (reloaded) {
            LuciToastManager.safeShowSuccess(
              null,
              successTitle,
              subtitle: successSubtitle,
              actionKey: 'pkg_update_lists',
            );
          } else {
            LuciToastManager.safeShowError(
              null,
              failTitle,
              subtitle: _errorMessage ?? overviewErrFallback,
              actionKey: 'pkg_update_lists',
            );
          }
          return;
        }
        setState(() => _isUpdatingLists = false);
        if (reloaded) {
          LuciToastManager.safeShowSuccess(
            context,
            successTitle,
            subtitle: successSubtitle,
            actionKey: 'pkg_update_lists',
          );
        } else {
          LuciToastManager.safeShowError(
            context,
            failTitle,
            subtitle: _errorMessage ?? overviewErrFallback,
            actionKey: 'pkg_update_lists',
          );
        }
      } else {
        setState(() => _isUpdatingLists = false);
        LuciToastManager.safeShowError(
          context,
          failTitle,
          subtitle: res.userFriendlyPackageError,
          actionKey: 'pkg_update_lists',
        );
        _showCommandOutputDialog(
          title: outputDialogTitle,
          output: res.errorMessage ?? commandFailedFallback,
          exitCode: res.errorCode,
          isError: true,
        );
      }
    } catch (e) {
      LuciToastManager.dismissAllLoading();
      LuciToastManager.safeShowError(
        mounted ? context : null,
        failTitle,
        subtitle: LuciToastManager.parseErrorReason(e),
        actionKey: 'pkg_update_lists',
      );
    } finally {
      if (mounted && _isUpdatingLists) {
        setState(() => _isUpdatingLists = false);
      }
    }
  }

  /// Executes a single package mutation (`install`, `remove`, `upgrade`) with
  /// a 120s loading toast, reload on success, and unmounted-safe resolution.
  Future<void> _runPackageMutation({
    required String actionKey,
    required String loadingTitle,
    String? loadingSubtitle,
    required String successTitle,
    String? successSubtitle,
    required String failTitle,
    required String outputDialogTitle,
    required Future<RpcResult<String>> Function() action,
  }) async {
    LuciToastManager.safeShowLoading(
      mounted ? context : null,
      loadingTitle,
      subtitle: loadingSubtitle,
      actionKey: actionKey,
      timeout: const Duration(seconds: 120),
    );

    late final RpcResult<String> res;
    try {
      res = await action();
    } catch (e) {
      LuciToastManager.dismissAllLoading();
      LuciToastManager.safeShowError(
        mounted ? context : null,
        failTitle,
        subtitle: LuciToastManager.parseErrorReason(e),
        actionKey: actionKey,
      );
      return;
    }

    if (!mounted) {
      LuciToastManager.dismissAllLoading();
      if (res.isSuccess) {
        LuciToastManager.safeShowSuccess(
          null,
          successTitle,
          subtitle: successSubtitle,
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

    if (res.isSuccess) {
      await _loadPackages(silent: true);
      if (!mounted) {
        LuciToastManager.dismissAllLoading();
        LuciToastManager.safeShowSuccess(
          null,
          successTitle,
          subtitle: successSubtitle,
          actionKey: actionKey,
        );
        return;
      }
      LuciToastManager.safeShowSuccess(
        context,
        successTitle,
        subtitle: successSubtitle,
        actionKey: actionKey,
      );
    } else {
      LuciToastManager.safeShowError(
        context,
        failTitle,
        subtitle: res.userFriendlyPackageError,
        actionKey: actionKey,
      );
      _showCommandOutputDialog(
        title: outputDialogTitle,
        output: res.errorMessage ?? failTitle,
        exitCode: res.errorCode,
        isError: true,
      );
    }
  }

  Future<void> _showInstallCustomDialog() async {
    final l10n = AppLocalizations.of(context);
    final appState = ref.read(appStateProvider);

    if (appState.isMissingPackageManagerPermissions) {
      await RpcPermissionsDialog.show(
        context,
        actionName: l10n?.pkgBtnInstallCustom ?? 'Install Custom Package',
      );
      return;
    }

    final isApk =
        (_overview?.activeManager ?? appState.capabilities?.packageEngine) ==
            PackageManagerType.apk ||
        (appState.capabilities?.isApk ?? false);
    final ext = isApk ? '.apk' : '.ipk';

    final controller = TextEditingController();
    final target = await showDialog<String>(
      context: context,
      builder: (context) {
        final theme = Theme.of(context);
        return AlertDialog(
          actionsOverflowButtonSpacing: 8,
          actionsOverflowDirection: VerticalDirection.down,
          title: Text(l10n?.pkgInstallCustomTitle ?? 'Install Custom Package'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n?.pkgInstallCustomDesc(ext) ??
                      'Enter package name, or URL to an $ext package:',
                  style: TextStyle(
                    fontSize: 13,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: InputDecoration(
                    hintText:
                        l10n?.pkgInstallCustomHint ??
                        'e.g. luci-app-wireguard or https://...',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n?.actionCancel ?? 'Cancel'),
            ),
            ElevatedButton(
              onPressed: () {
                final val = controller.text.trim();
                if (val.isNotEmpty) Navigator.pop(context, val);
              },
              child: Text(l10n?.pkgActionInstall ?? 'Install'),
            ),
          ],
        );
      },
    );

    if (target == null || target.isEmpty) return;

    if (appState.biometricPreferences.requireForPackageChanges) {
      if (!mounted) return;
      final gate = await BiometricGateHelper.verify(
        context,
        appState: appState,
        localizedReason:
            l10n?.biometricPromptReasonPackageChanges ??
            'Authenticate to install or uninstall router packages',
      );
      if (!mounted || !gate.isVerified) return;
    }

    await _runPackageMutation(
      actionKey: 'pkg_install_$target',
      loadingTitle: l10n?.pkgInstallingToast(target) ?? 'Installing $target...',
      successTitle:
          l10n?.pkgInstalledSuccess(target) ??
          '$target installed successfully.',
      failTitle: l10n?.pkgInstallFailedToast ?? 'Installation Failed',
      outputDialogTitle: l10n?.pkgExecutionOutputTitle ?? 'Installation Output',
      action: () => appState.installCustomPackage(target),
    );
  }

  Future<void> _confirmAndUninstall(OpenWrtPackage pkg) async {
    final appState = ref.read(appStateProvider);
    final l10n = AppLocalizations.of(context);

    if (appState.isMissingPackageManagerPermissions) {
      await RpcPermissionsDialog.show(
        context,
        actionName: '${l10n?.pkgActionUninstall ?? "Uninstall"} ${pkg.name}',
      );
      return;
    }

    final isCritical = PackageController.isCriticalPackage(pkg.name);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        if (isCritical) {
          return AlertDialog(
            actionsOverflowButtonSpacing: 8,
            actionsOverflowDirection: VerticalDirection.down,
            backgroundColor: Theme.of(context).colorScheme.errorContainer,
            title: Row(
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  color: Theme.of(context).colorScheme.error,
                  size: 28,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n?.pkgCriticalWarningTitle ?? 'Critical System Package',
                    style: const TextStyle(
                      color: Colors.red,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Text(
                l10n?.pkgCriticalWarningDesc(pkg.name) ??
                    '${pkg.name} is an essential system component. Removing it may permanently break router connectivity or the LuCI interface. Do you still wish to proceed?',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onErrorContainer,
                  fontSize: 13,
                  height: 1.4,
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l10n?.actionCancel ?? 'Cancel'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.pop(context, true),
                child: Text(l10n?.pkgActionUninstall ?? 'Uninstall Anyway'),
              ),
            ],
          );
        }

        return AlertDialog(
          actionsOverflowButtonSpacing: 8,
          actionsOverflowDirection: VerticalDirection.down,
          title: Text(
            l10n?.pkgMgrRemoveTitle(pkg.name) ?? 'Uninstall ${pkg.name}?',
          ),
          content: SingleChildScrollView(
            child: Text(
              l10n?.pkgMgrRemoveConfirm(pkg.name) ??
                  'Are you sure you want to uninstall ${pkg.name} from the router?',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n?.actionCancel ?? 'Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n?.pkgActionUninstall ?? 'Uninstall'),
            ),
          ],
        );
      },
    );

    if (confirmed != true) return;

    if (appState.biometricPreferences.requireForPackageChanges) {
      if (!mounted) return;
      final gate = await BiometricGateHelper.verify(
        context,
        appState: appState,
        localizedReason:
            l10n?.biometricPromptReasonPackageChanges ??
            'Authenticate to install or uninstall router packages',
      );
      if (!mounted || !gate.isVerified) return;
    }

    await _runPackageMutation(
      actionKey: 'pkg_remove_${pkg.name}',
      loadingTitle: l10n?.pkgMgrToastRemoving ?? 'Removing Package',
      loadingSubtitle:
          l10n?.pkgMgrToastRemovingSubtitle(pkg.name) ??
          'Removing ${pkg.name}...',
      successTitle: l10n?.pkgMgrToastRemoved ?? 'Package Removed',
      successSubtitle:
          l10n?.pkgMgrToastRemovedSubtitle(pkg.name) ??
          '${pkg.name} uninstalled successfully.',
      failTitle: l10n?.pkgUninstallFailedToast ?? 'Uninstall Failed',
      outputDialogTitle:
          l10n?.pkgExecutionOutputTitle ?? 'Package Removal Output',
      action: () => appState.removePackage(pkg.name),
    );
  }

  Future<void> _confirmAndInstall(OpenWrtPackage pkg) async {
    final appState = ref.read(appStateProvider);
    final l10n = AppLocalizations.of(context);

    if (appState.isMissingPackageManagerPermissions) {
      await RpcPermissionsDialog.show(
        context,
        actionName: '${l10n?.pkgActionInstall ?? "Install"} ${pkg.name}',
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        actionsOverflowButtonSpacing: 8,
        actionsOverflowDirection: VerticalDirection.down,
        title: Text(
          l10n?.pkgConfirmInstallTitle(pkg.name) ?? 'Install ${pkg.name}?',
        ),
        content: SingleChildScrollView(
          child: Text(
            l10n?.pkgConfirmInstallPrompt(pkg.name) ??
                'Are you sure you want to install ${pkg.name} on the router?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n?.actionCancel ?? 'Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n?.pkgActionInstall ?? 'Install'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    if (appState.biometricPreferences.requireForPackageChanges) {
      if (!mounted) return;
      final gate = await BiometricGateHelper.verify(
        context,
        appState: appState,
        localizedReason:
            l10n?.biometricPromptReasonPackageChanges ??
            'Authenticate to install or uninstall router packages',
      );
      if (!mounted || !gate.isVerified) return;
    }

    await _runPackageMutation(
      actionKey: 'pkg_install_${pkg.name}',
      loadingTitle:
          l10n?.pkgInstallingToast(pkg.name) ?? 'Installing ${pkg.name}...',
      successTitle:
          l10n?.pkgInstalledSuccess(pkg.name) ??
          '${pkg.name} installed successfully.',
      failTitle: l10n?.pkgInstallFailedToast ?? 'Installation Failed',
      outputDialogTitle: l10n?.pkgExecutionOutputTitle ?? 'Installation Output',
      action: () => appState.installPackage(pkg.name),
    );
  }

  Future<void> _confirmAndUpgrade(OpenWrtPackage pkg) async {
    final appState = ref.read(appStateProvider);
    final l10n = AppLocalizations.of(context);

    if (appState.isMissingPackageManagerPermissions) {
      await RpcPermissionsDialog.show(
        context,
        actionName: '${l10n?.pkgActionUpgrade ?? "Upgrade"} ${pkg.name}',
      );
      return;
    }

    final newVer = pkg.newVersion ?? 'latest';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        actionsOverflowButtonSpacing: 8,
        actionsOverflowDirection: VerticalDirection.down,
        title: Text(
          l10n?.pkgConfirmUpgradeTitle(pkg.name) ?? 'Upgrade ${pkg.name}?',
        ),
        content: SingleChildScrollView(
          child: Text(
            l10n?.pkgConfirmUpgradePrompt(pkg.name, pkg.version, newVer) ??
                'Upgrade ${pkg.name} from ${pkg.version} to $newVer?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n?.actionCancel ?? 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n?.pkgActionUpgrade ?? 'Upgrade'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    await _runPackageMutation(
      actionKey: 'pkg_upgrade_${pkg.name}',
      loadingTitle:
          l10n?.pkgUpgradingToast(pkg.name) ?? 'Upgrading ${pkg.name}...',
      successTitle:
          l10n?.pkgUpgradedSuccess(pkg.name) ??
          '${pkg.name} upgraded successfully.',
      failTitle: l10n?.pkgUpgradeFailedToast ?? 'Upgrade Failed',
      outputDialogTitle: l10n?.pkgExecutionOutputTitle ?? 'Upgrade Output',
      action: () => appState.upgradePackage(pkg.name),
    );
  }

  Future<void> _handleUpgradeExceptCorePressed(
    List<OpenWrtPackage> allUpdates,
  ) async {
    if (_isUpdatingLists || _isBulkUpgrading || allUpdates.isEmpty) return;
    final appState = ref.read(appStateProvider);
    final l10n = AppLocalizations.of(context);

    if (appState.isMissingPackageManagerPermissions) {
      await RpcPermissionsDialog.show(
        context,
        actionName: l10n?.pkgBtnUpgradeExceptCore ?? 'Upgrade Except Core',
      );
      return;
    }

    final nonCorePackages = allUpdates
        .where((p) => !PackageController.isCriticalPackage(p.name))
        .toList();
    if (nonCorePackages.isEmpty) return;

    final skippedCoreCount = allUpdates.length - nonCorePackages.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        actionsOverflowButtonSpacing: 8,
        actionsOverflowDirection: VerticalDirection.down,
        title: Text(
          l10n?.pkgConfirmBulkUpgradeTitle(nonCorePackages.length) ??
              'Upgrade ${nonCorePackages.length} Package(s)?',
        ),
        content: SingleChildScrollView(
          child: Text(
            skippedCoreCount > 0
                ? (l10n?.pkgConfirmBulkNonCoreBody(
                        nonCorePackages.length,
                        skippedCoreCount,
                      ) ??
                      'Upgrade ${nonCorePackages.length} non-core package(s) now? Core system packages ($skippedCoreCount) will be skipped safely.')
                : (l10n?.pkgConfirmBulkAllSafeBody(nonCorePackages.length) ??
                      'Upgrade ${nonCorePackages.length} package(s) now?'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text(l10n?.actionCancel ?? 'Cancel'),
          ),
          FilledButton(
            key: const Key('confirm_bulk_noncore_upgrade_btn'),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: Text(l10n?.pkgActionUpgrade ?? 'Upgrade'),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      await _runBulkUpgrade(allUpdates, includeCore: false);
    }
  }

  Future<void> _handleUpgradeAllPressed(List<OpenWrtPackage> allUpdates) async {
    if (_isUpdatingLists || _isBulkUpgrading || allUpdates.isEmpty) return;
    final appState = ref.read(appStateProvider);
    final l10n = AppLocalizations.of(context);

    if (appState.isMissingPackageManagerPermissions) {
      await RpcPermissionsDialog.show(
        context,
        actionName: l10n?.pkgBtnUpgradeAll ?? 'Upgrade All',
      );
      return;
    }

    final corePackages = allUpdates
        .where((p) => PackageController.isCriticalPackage(p.name))
        .toList();
    final nonCorePackages = allUpdates
        .where((p) => !PackageController.isCriticalPackage(p.name))
        .toList();

    if (corePackages.isEmpty) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          actionsOverflowButtonSpacing: 8,
          actionsOverflowDirection: VerticalDirection.down,
          title: Text(
            l10n?.pkgConfirmBulkUpgradeTitle(allUpdates.length) ??
                'Upgrade ${allUpdates.length} Package(s)?',
          ),
          content: SingleChildScrollView(
            child: Text(
              l10n?.pkgConfirmBulkAllSafeBody(allUpdates.length) ??
                  'Upgrade ${allUpdates.length} package(s) now?',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: Text(l10n?.actionCancel ?? 'Cancel'),
            ),
            FilledButton(
              key: const Key('confirm_bulk_all_safe_upgrade_btn'),
              onPressed: () => Navigator.of(dialogCtx).pop(true),
              child: Text(l10n?.pkgBtnUpgradeAll ?? 'Upgrade All'),
            ),
          ],
        ),
      );
      if (confirmed == true && mounted) {
        await _runBulkUpgrade(allUpdates, includeCore: true);
      }
      return;
    }

    final choice = await _showCoreUpgradeAdvisoryDialog(
      corePackages: corePackages,
      nonCoreCount: nonCorePackages.length,
    );
    if (!mounted || choice == null) return;

    switch (choice) {
      case _CoreUpgradeChoice.nonCoreOnly:
        if (nonCorePackages.isNotEmpty) {
          await _runBulkUpgrade(allUpdates, includeCore: false);
        }
        break;
      case _CoreUpgradeChoice.allAnyway:
        await _runBulkUpgrade(allUpdates, includeCore: true);
        break;
    }
  }

  Future<_CoreUpgradeChoice?> _showCoreUpgradeAdvisoryDialog({
    required List<OpenWrtPackage> corePackages,
    required int nonCoreCount,
  }) {
    final previewNames = corePackages.take(4).map((p) => p.name).join(', ');
    final overflowCount = corePackages.length - 4;
    final formattedList = overflowCount > 0
        ? '$previewNames +$overflowCount'
        : previewNames;

    return showDialog<_CoreUpgradeChoice>(
      context: context,
      builder: (dialogCtx) {
        final l10n = AppLocalizations.of(dialogCtx);
        final theme = Theme.of(dialogCtx);
        final colorScheme = theme.colorScheme;
        return AlertDialog(
          actionsOverflowButtonSpacing: 8,
          actionsOverflowDirection: VerticalDirection.down,
          title: Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                color: LuciStatusColors.warningColor(dialogCtx),
                size: 24,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n?.pkgCoreUpgradeWarnTitle ?? 'Core Package Warning',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n?.pkgCoreUpgradeWarnBody(corePackages.length) ??
                      'Upgrading ${corePackages.length} core system package(s) manually is not recommended. Live core updates may cause dependency mismatches or break network and LuCI access.\n\nUse Firmware Upgrade for core updates instead.',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.65,
                    ),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Text(
                    l10n?.pkgCoreUpgradeAffectedList(formattedList) ??
                        'Core packages: $formattedList',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onSurface,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: colorScheme.primary.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        nonCoreCount > 0
                            ? Icons.recommend_rounded
                            : Icons.info_outline_rounded,
                        size: 18,
                        color: colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          nonCoreCount > 0
                              ? (l10n?.pkgCoreUpgradeRecommendedHint(
                                      nonCoreCount,
                                    ) ??
                                    'Recommended: Upgrade the $nonCoreCount non-core package(s) safely instead.')
                              : (l10n?.pkgCoreUpgradeOnlyCoreHint ??
                                    'All pending updates are core system packages. A firmware upgrade is recommended instead.'),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: colorScheme.onPrimaryContainer,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            if (nonCoreCount > 0)
              FilledButton(
                key: const Key('core_warn_upgrade_except_core_btn'),
                onPressed: () =>
                    Navigator.of(dialogCtx).pop(_CoreUpgradeChoice.nonCoreOnly),
                child: _buildFlexibleButtonContent(
                  Icons.verified_user_outlined,
                  l10n?.pkgBtnUpgradeExceptCoreRecommended ??
                      'Upgrade Except Core (Recommended)',
                ),
              ),
            OutlinedButton(
              key: const Key('core_warn_upgrade_all_anyway_btn'),
              style: OutlinedButton.styleFrom(
                foregroundColor: LuciStatusColors.errorText(dialogCtx),
                side: BorderSide(
                  color: LuciStatusColors.errorBorder(dialogCtx),
                ),
              ),
              onPressed: () =>
                  Navigator.of(dialogCtx).pop(_CoreUpgradeChoice.allAnyway),
              child: _buildFlexibleButtonContent(
                Icons.upgrade_rounded,
                l10n?.pkgBtnUpgradeAllAnyway ?? 'Upgrade All Anyway',
              ),
            ),
            TextButton(
              key: const Key('core_warn_cancel_btn'),
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: Text(l10n?.actionCancel ?? 'Cancel'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _runBulkUpgrade(
    List<OpenWrtPackage> allUpdates, {
    required bool includeCore,
  }) async {
    if (!mounted || _isBulkUpgrading) return;
    setState(() => _isBulkUpgrading = true);

    PackageBulkUpgradeProgress? finalSummary;
    try {
      final appState = ref.read(appStateProvider);
      final targetCount = PackageController.orderPackagesForUpgrade(
        includeCore
            ? allUpdates
            : allUpdates
                  .where((p) => !PackageController.isCriticalPackage(p.name))
                  .toList(),
      ).length;

      finalSummary = await showDialog<PackageBulkUpgradeProgress>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _BulkUpgradeProgressDialog(
          totalPackages: targetCount,
          runUpgrade: ({required isCancelled, required onProgress}) =>
              appState.upgradePackagesBatch(
                allUpdates,
                includeCore: includeCore,
                isCancelled: isCancelled,
                onProgress: onProgress,
              ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isBulkUpgrading = false);
      }
    }

    if (mounted && finalSummary != null && finalSummary.succeededCount > 0) {
      await _loadPackages(silent: true);
    }
  }

  void _showPackageDetails(BuildContext context, OpenWrtPackage pkg) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final isRpcMissing = ref
        .read(appStateProvider)
        .isMissingPackageManagerPermissions;

    final hostContext = this.context;
    showModalBottomSheet(
      context: hostContext,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetCtx) {
        return DraggableScrollableSheet(
          initialChildSize: 0.6,
          minChildSize: 0.4,
          maxChildSize: 0.9,
          expand: false,
          builder: (sheetInnerCtx, scrollController) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
              child: ListView(
                controller: scrollController,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        backgroundColor: pkg.isInstalled
                            ? LuciStatusColors.connectedColor(
                                sheetInnerCtx,
                              ).withValues(alpha: 0.15)
                            : theme.colorScheme.primary.withValues(alpha: 0.15),
                        child: Icon(
                          pkg.isInstalled
                              ? Icons.inventory_2_outlined
                              : Icons.cloud_download_outlined,
                          color: pkg.isInstalled
                              ? LuciStatusColors.connectedColor(sheetInnerCtx)
                              : theme.colorScheme.primary,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              pkg.name,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.primary.withValues(
                                      alpha: 0.1,
                                    ),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    pkg.fileExtension,
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                if (PackageController.isCriticalPackage(
                                  pkg.name,
                                ))
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.red.withValues(alpha: 0.1),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      l10n?.pkgBadgeCore ?? 'CORE',
                                      style: const TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.red,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const Divider(height: 24),
                  _buildDetailRow(
                    l10n?.pkgDetailsVersion ?? 'Version',
                    pkg.hasUpdate && pkg.newVersion != null
                        ? '${pkg.version} ➔ ${pkg.newVersion}'
                        : pkg.version,
                  ),
                  if (pkg.formattedSize != null)
                    _buildDetailRow(
                      l10n?.pkgDetailsSize ?? 'Size',
                      pkg.formattedSize!,
                    ),
                  if (pkg.architecture != null)
                    _buildDetailRow(
                      l10n?.pkgDetailsArchitecture ?? 'Architecture',
                      pkg.architecture!,
                    ),
                  if (pkg.section != null)
                    _buildDetailRow(
                      l10n?.pkgDetailsSection ?? 'Section',
                      pkg.section!,
                    ),
                  if (pkg.license != null)
                    _buildDetailRow(
                      l10n?.pkgDetailsLicense ?? 'License',
                      pkg.license!,
                    ),
                  _buildDetailRow(
                    l10n?.pkgDetailsDependencies ?? 'Dependencies',
                    pkg.dependencies?.isNotEmpty == true
                        ? pkg.dependencies!
                        : (l10n?.pkgDetailsNoDeps ?? 'None'),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    l10n?.pkgDetailsDescription ?? 'Description',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(
                        sheetInnerCtx,
                      ).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    pkg.description,
                    style: const TextStyle(fontSize: 13, height: 1.4),
                  ),
                  const SizedBox(height: 24),
                  if (pkg.isInstalled)
                    Row(
                      children: [
                        if (pkg.hasUpdate) ...[
                          Expanded(
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: isRpcMissing
                                    ? theme.colorScheme.surfaceContainerHighest
                                    : theme.colorScheme.primary,
                                foregroundColor: isRpcMissing
                                    ? theme.colorScheme.onSurfaceVariant
                                    : theme.colorScheme.onPrimary,
                              ),
                              onPressed: () {
                                Navigator.pop(sheetCtx);
                                if (isRpcMissing) {
                                  if (!mounted) return;
                                  RpcPermissionsDialog.show(
                                    hostContext,
                                    actionName:
                                        '${l10n?.pkgActionUpgrade ?? "Upgrade"} ${pkg.name}',
                                  );
                                } else {
                                  _confirmAndUpgrade(pkg);
                                }
                              },
                              icon: Icon(
                                isRpcMissing
                                    ? Icons.lock_outline_rounded
                                    : Icons.upgrade_rounded,
                                size: 18,
                                color: isRpcMissing
                                    ? LuciStatusColors.warningColor(
                                        sheetInnerCtx,
                                      )
                                    : null,
                              ),
                              label: Text(l10n?.pkgActionUpgrade ?? 'Upgrade'),
                            ),
                          ),
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: isRpcMissing
                                  ? theme.colorScheme.onSurfaceVariant
                                  : theme.colorScheme.error,
                              side: BorderSide(
                                color: isRpcMissing
                                    ? theme.colorScheme.outlineVariant
                                    : theme.colorScheme.error.withValues(
                                        alpha: 0.5,
                                      ),
                              ),
                            ),
                            onPressed: () {
                              Navigator.pop(sheetCtx);
                              if (isRpcMissing) {
                                if (!mounted) return;
                                RpcPermissionsDialog.show(
                                  hostContext,
                                  actionName:
                                      '${l10n?.pkgActionUninstall ?? "Uninstall"} ${pkg.name}',
                                );
                              } else {
                                _confirmAndUninstall(pkg);
                              }
                            },
                            icon: Icon(
                              isRpcMissing
                                  ? Icons.lock_outline_rounded
                                  : Icons.delete_outline,
                              size: 18,
                              color: isRpcMissing
                                  ? LuciStatusColors.warningColor(sheetInnerCtx)
                                  : null,
                            ),
                            label: Text(
                              l10n?.pkgActionUninstall ?? 'Uninstall',
                            ),
                          ),
                        ),
                      ],
                    )
                  else
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isRpcMissing
                            ? theme.colorScheme.surfaceContainerHighest
                            : theme.colorScheme.primary,
                        foregroundColor: isRpcMissing
                            ? theme.colorScheme.onSurfaceVariant
                            : theme.colorScheme.onPrimary,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: () {
                        Navigator.pop(sheetCtx);
                        if (isRpcMissing) {
                          if (!mounted) return;
                          RpcPermissionsDialog.show(
                            hostContext,
                            actionName:
                                '${l10n?.pkgActionInstall ?? "Install"} ${pkg.name}',
                          );
                        } else {
                          _confirmAndInstall(pkg);
                        }
                      },
                      icon: Icon(
                        isRpcMissing
                            ? Icons.lock_outline_rounded
                            : Icons.download_rounded,
                        size: 18,
                        color: isRpcMissing
                            ? LuciStatusColors.warningColor(sheetInnerCtx)
                            : null,
                      ),
                      label: Text(l10n?.pkgActionInstall ?? 'Install Package'),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildDetailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(child: Text(value, style: const TextStyle(fontSize: 13))),
        ],
      ),
    );
  }

  Widget _buildRpcPermissionsBanner(
    BuildContext context,
    AppState appState,
    AppLocalizations? l10n,
  ) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: LuciStatusColors.warningBg(context),
        border: Border(
          bottom: BorderSide(color: LuciStatusColors.warningBorder(context)),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.lock_outline_rounded,
            size: 20,
            color: LuciStatusColors.warningColor(context),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l10n?.rpcdPermissionDenied ?? 'Permissions Required',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: LuciStatusColors.warningText(context),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  l10n != null
                      ? l10n.rpcdPermissionDeniedMessage(
                          l10n.pkgCardPackageManager,
                        )
                      : 'Package updates, installations, and removals are restricted until RPC permissions are granted.',
                  style: TextStyle(
                    fontSize: 11,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonal(
            style: FilledButton.styleFrom(
              backgroundColor: theme.colorScheme.primary,
              foregroundColor: theme.colorScheme.onPrimary,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => RpcPermissionsDialog.show(
              context,
              actionName: l10n?.pkgCardPackageManager ?? 'Package Manager',
            ),
            child: Text(
              l10n?.btnFixAutomatically ?? 'Fix Permissions',
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final caps = ref.watch(appStateProvider.select((s) => s.capabilities));
    final isRpcMissing = ref.watch(
      appStateProvider.select((s) => s.isMissingPackageManagerPermissions),
    );
    final isApk =
        (_overview?.activeManager ?? caps?.packageEngine) ==
            PackageManagerType.apk ||
        (caps?.isApk ?? false);
    final title = isApk
        ? (l10n?.pkgMgrTitleApk ?? 'APK Package Manager')
        : (l10n?.pkgMgrTitleOpkg ?? 'OPKG Package Manager');

    if (caps != null && caps.packageEngine == PackageManagerEngine.none) {
      return Scaffold(
        appBar: AppBar(title: Text(title)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.extension_off_rounded,
                  size: 64,
                  color: Theme.of(
                    context,
                  ).colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
                ),
                const SizedBox(height: 16),
                Text(
                  l10n?.pkgMgrNotDetectedTitle ??
                      'Package Manager Not Detected',
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text(
                  l10n?.pkgMgrNotDetectedDesc ??
                      'This router image does not have an active OPKG or APK package manager installed, or capability probing failed to detect one.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 24),
                ElevatedButton.icon(
                  onPressed: () async {
                    context.showToastInfo(
                      l10n?.reprobeCapabilities ?? 'Re-probe Capabilities',
                      subtitle:
                          l10n?.pkgReProbingCapabilities ??
                          'Re-probing router capabilities...',
                    );
                    await ref.read(appStateProvider).redetectCapabilities();
                    await _loadPackages();
                  },
                  icon: const Icon(Icons.refresh),
                  label: Text(
                    l10n?.pkgMgrBtnRedetect ?? 'Re-detect Router Capabilities',
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final installedList = _overview?.installedPackages ?? [];
    final availableList = _overview?.availablePackages ?? [];
    final upgradableList = _overview?.upgradablePackages ?? [];

    final filteredInstalled = _filteredInstalled;
    final filteredAvailable = _filteredAvailable;
    final filteredUpgradable = _filteredUpgradable;

    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          IconButton(
            icon: _isLoading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
            tooltip: l10n?.pkgMgrTooltipRefresh ?? 'Refresh Packages',
            onPressed: _isLoading ? null : () => _loadPackages(),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          padding: EdgeInsets.zero,
          labelPadding: const EdgeInsets.symmetric(horizontal: 6),
          tabs: [
            for (final (label, count, isAmber) in [
              (
                l10n?.pkgTabInstalled ?? 'Installed',
                installedList.length,
                false,
              ),
              (
                l10n?.pkgTabAvailable ?? 'Available',
                availableList.length,
                false,
              ),
              (l10n?.pkgTabUpdates ?? 'Updates', upgradableList.length, true),
            ])
              Tab(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(label),
                      if (count > 0) ...[
                        const SizedBox(width: 4),
                        _buildBadgeCount(count, isAmber: isAmber),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
      body: _isLoading
          ? Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Text(
                    l10n?.pkgMgrLoadingPackages ??
                        'Fetching software packages...',
                  ),
                ],
              ),
            )
          : Column(
              children: [
                if (isRpcMissing)
                  _buildRpcPermissionsBanner(
                    context,
                    ref.read(appStateProvider),
                    l10n,
                  ),
                // Top Action Toolbar
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainer,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.04),
                        blurRadius: 4,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      // Search bar
                      TextField(
                        controller: _searchController,
                        decoration: InputDecoration(
                          hintText:
                              l10n?.pkgMgrSearchHint ??
                              'Search packages (e.g. luci-app, wireguard)...',
                          prefixIcon: const Icon(Icons.search, size: 20),
                          suffixIcon: _searchQuery.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear, size: 18),
                                  onPressed: () {
                                    _searchDebounceTimer?.cancel();
                                    _searchController.clear();
                                    setState(() {
                                      _searchQuery = '';
                                      _recomputeFilteredPackages();
                                    });
                                  },
                                )
                              : null,
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      // Top Buttons & Free space indicator
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final updateListsButton = OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              side: isRpcMissing
                                  ? BorderSide(
                                      color: theme.colorScheme.outline
                                          .withValues(alpha: 0.3),
                                    )
                                  : null,
                            ),
                            onPressed: _isUpdatingLists
                                ? null
                                : (isRpcMissing
                                      ? () => RpcPermissionsDialog.show(
                                          context,
                                          actionName:
                                              l10n?.pkgBtnUpdateLists ??
                                              'Update lists',
                                        )
                                      : _handleUpdateLists),
                            icon: _isUpdatingLists
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Icon(
                                    isRpcMissing
                                        ? Icons.lock_outline_rounded
                                        : Icons.sync_rounded,
                                    size: 16,
                                    color: isRpcMissing
                                        ? LuciStatusColors.warningColor(context)
                                        : null,
                                  ),
                            label: Text(
                              l10n?.pkgBtnUpdateLists ?? 'Update lists...',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: isRpcMissing
                                    ? theme.colorScheme.onSurface.withValues(
                                        alpha: 0.6,
                                      )
                                    : null,
                              ),
                            ),
                          );

                          final installCustomButton = IconButton.outlined(
                            tooltip: isRpcMissing
                                ? (l10n?.rpcdPermissionDenied ??
                                      'Permissions Required')
                                : (l10n?.pkgBtnInstallCustom ??
                                      'Install custom package'),
                            style: IconButton.styleFrom(
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              side: isRpcMissing
                                  ? BorderSide(
                                      color: theme.colorScheme.outline
                                          .withValues(alpha: 0.3),
                                    )
                                  : null,
                            ),
                            icon: Icon(
                              isRpcMissing
                                  ? Icons.lock_outline_rounded
                                  : Icons.add_box_outlined,
                              size: 18,
                              color: isRpcMissing
                                  ? LuciStatusColors.warningColor(context)
                                  : null,
                            ),
                            onPressed: isRpcMissing
                                ? () => RpcPermissionsDialog.show(
                                    context,
                                    actionName:
                                        l10n?.pkgBtnInstallCustom ??
                                        'Install custom package',
                                  )
                                : _showInstallCustomDialog,
                          );

                          final freeSpace = _overview?.formattedFreeSpace;
                          final freeSpaceChip = freeSpace == null
                              ? null
                              : Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.blue.withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        Icons.storage_outlined,
                                        size: 14,
                                        color: Colors.blue,
                                      ),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          l10n?.pkgFreeSpace(freeSpace) ??
                                              'Free: $freeSpace',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                            color: Colors.blue,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );

                          final stackFreeSpaceBelow =
                              freeSpaceChip != null &&
                              constraints.maxWidth < 400;

                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Expanded(child: updateListsButton),
                                  const SizedBox(width: 8),
                                  installCustomButton,
                                  if (freeSpaceChip != null &&
                                      !stackFreeSpaceBelow) ...[
                                    const SizedBox(width: 8),
                                    ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth: constraints.maxWidth * 0.4,
                                      ),
                                      child: freeSpaceChip,
                                    ),
                                  ],
                                ],
                              ),
                              if (stackFreeSpaceBelow) ...[
                                const SizedBox(height: 8),
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: freeSpaceChip,
                                ),
                              ],
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),

                // Error or Permission Denied banner
                if (_errorMessage != null &&
                    (_overview == null || installedList.isEmpty)) ...[
                  Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Card(
                      elevation: 2,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      color: _isPermissionDenied
                          ? theme.colorScheme.errorContainer.withValues(
                              alpha: 0.3,
                            )
                          : theme.colorScheme.surfaceContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(20.0),
                        child: Column(
                          children: [
                            Icon(
                              _isPermissionDenied
                                  ? Icons.lock_outline_rounded
                                  : Icons.cloud_off_rounded,
                              size: 48,
                              color: _isPermissionDenied
                                  ? theme.colorScheme.error
                                  : theme.colorScheme.outline,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _isPermissionDenied
                                  ? (l10n?.pkgMgrPermDeniedTitle ??
                                        'Router Permission Denied (ubus code 6)')
                                  : (l10n?.pkgMgrListUnavailable ??
                                        'Package List Unavailable'),
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.titleMedium
                                  ?.copyWith(
                                    fontWeight: FontWeight.bold,
                                    color: _isPermissionDenied
                                        ? theme.colorScheme.onErrorContainer
                                        : null,
                                  ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _isPermissionDenied
                                  ? (l10n?.pkgMgrPermDeniedDesc ??
                                        'Stock LuCI images require /usr/libexec/package-manager-call.')
                                  : _errorMessage!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: _isPermissionDenied
                                    ? theme.colorScheme.onErrorContainer
                                    : theme.colorScheme.onSurfaceVariant,
                                fontSize: 12,
                              ),
                            ),
                            const SizedBox(height: 16),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                ElevatedButton.icon(
                                  onPressed: () => _loadPackages(),
                                  icon: const Icon(Icons.refresh, size: 16),
                                  label: Text(l10n?.pkgMgrBtnRetry ?? 'Retry'),
                                ),
                                if (_isPermissionDenied || isRpcMissing) ...[
                                  const SizedBox(width: 12),
                                  FilledButton.icon(
                                    style: FilledButton.styleFrom(
                                      backgroundColor:
                                          theme.colorScheme.primary,
                                      foregroundColor:
                                          theme.colorScheme.onPrimary,
                                    ),
                                    onPressed: () => RpcPermissionsDialog.show(
                                      context,
                                      actionName:
                                          l10n?.pkgCardPackageManager ??
                                          'Package Manager',
                                    ),
                                    icon: const Icon(
                                      Icons.build_circle_outlined,
                                      size: 16,
                                    ),
                                    label: Text(
                                      l10n?.btnFixAutomatically ??
                                          'Fix Permissions',
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],

                // Tab Views
                Expanded(
                  child: TabBarView(
                    controller: _tabController,
                    children: [
                      // Tab 0: Installed
                      _buildPackageList(
                        packages: filteredInstalled,
                        emptyMessage: _searchQuery.isNotEmpty
                            ? (l10n?.pkgMgrNoMatching(_searchQuery) ??
                                  'No installed packages matching "$_searchQuery".')
                            : (l10n?.pkgMgrNoPackages ??
                                  'No installed packages found.'),
                        actionType: _PackageActionType.uninstall,
                      ),

                      // Tab 1: Available
                      _buildPackageList(
                        packages: filteredAvailable,
                        emptyMessage: _searchQuery.isNotEmpty
                            ? (l10n?.pkgAvailableNoMatching(_searchQuery) ??
                                  'No available packages matching "$_searchQuery".')
                            : (l10n?.pkgAvailableEmpty ??
                                  'No repository packages available. Tap "Update lists..." to refresh feeds.'),
                        actionType: _PackageActionType.install,
                      ),

                      // Tab 2: Updates
                      _buildPackageList(
                        packages: filteredUpgradable,
                        emptyMessage: _searchQuery.isNotEmpty
                            ? (l10n?.pkgUpdatesNoMatching(_searchQuery) ??
                                  'No updates matching "$_searchQuery".')
                            : (l10n?.pkgUpdatesEmpty ??
                                  'All packages are up to date.'),
                        actionType: _PackageActionType.upgrade,
                        header: upgradableList.isNotEmpty
                            ? _buildUpdatesActionHeader(
                                upgradableList,
                                l10n,
                                isRpcMissing,
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildBadgeCount(int count, {bool isAmber = false}) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: isAmber
            ? theme.colorScheme.primary
            : theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        '$count',
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: isAmber
              ? theme.colorScheme.onPrimary
              : theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _buildUpdatesActionHeader(
    List<OpenWrtPackage> allUpdates,
    AppLocalizations? l10n,
    bool isRpcMissing,
  ) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final coreCount = allUpdates
        .where((p) => PackageController.isCriticalPackage(p.name))
        .length;
    final nonCoreCount = allUpdates.length - coreCount;
    final isBusy = _isUpdatingLists || _isBulkUpgrading;

    final String subtitleText;
    if (coreCount > 0 && nonCoreCount > 0) {
      subtitleText =
          l10n?.pkgUpdatesCoreSplit(nonCoreCount, coreCount) ??
          '$nonCoreCount non-core • $coreCount core';
    } else if (coreCount > 0 && nonCoreCount == 0) {
      subtitleText =
          l10n?.pkgUpdatesOnlyCoreNotice ??
          'Only core package updates are available';
    } else {
      subtitleText = '';
    }

    return Card(
      margin: EdgeInsets.zero,
      elevation: 1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.system_update_rounded,
                  size: 20,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n?.pkgUpdatesAvailableCount(allUpdates.length) ??
                            '${allUpdates.length} update(s) available',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (subtitleText.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitleText,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  key: const Key('pkg_upgrade_except_core_btn'),
                  style: FilledButton.styleFrom(
                    backgroundColor: isRpcMissing
                        ? colorScheme.surfaceContainerHighest
                        : null,
                    foregroundColor: isRpcMissing
                        ? colorScheme.onSurfaceVariant
                        : null,
                  ),
                  onPressed: isBusy
                      ? null
                      : (isRpcMissing
                            ? () => RpcPermissionsDialog.show(
                                context,
                                actionName:
                                    l10n?.pkgBtnUpgradeExceptCore ??
                                    'Upgrade Except Core',
                              )
                            : (nonCoreCount > 0
                                  ? () => _handleUpgradeExceptCorePressed(
                                      allUpdates,
                                    )
                                  : null)),
                  child: _buildFlexibleButtonContent(
                    isRpcMissing
                        ? Icons.lock_outline_rounded
                        : Icons.verified_user_outlined,
                    '${l10n?.pkgBtnUpgradeExceptCore ?? 'Upgrade Except Core'} ($nonCoreCount)',
                    iconColor: isRpcMissing
                        ? LuciStatusColors.warningColor(context)
                        : null,
                  ),
                ),
                OutlinedButton(
                  key: const Key('pkg_upgrade_all_btn'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: isRpcMissing
                        ? colorScheme.onSurfaceVariant
                        : (coreCount > 0
                              ? LuciStatusColors.warningText(context)
                              : colorScheme.primary),
                    side: BorderSide(
                      color: isRpcMissing
                          ? colorScheme.outlineVariant
                          : (coreCount > 0
                                ? LuciStatusColors.warningBorder(context)
                                : colorScheme.outline),
                    ),
                  ),
                  onPressed: isBusy
                      ? null
                      : (isRpcMissing
                            ? () => RpcPermissionsDialog.show(
                                context,
                                actionName:
                                    l10n?.pkgBtnUpgradeAll ?? 'Upgrade All',
                              )
                            : () => _handleUpgradeAllPressed(allUpdates)),
                  child: _buildFlexibleButtonContent(
                    isRpcMissing
                        ? Icons.lock_outline_rounded
                        : Icons.upgrade_rounded,
                    '${l10n?.pkgBtnUpgradeAll ?? 'Upgrade All'} (${allUpdates.length})',
                    iconColor: isRpcMissing
                        ? LuciStatusColors.warningColor(context)
                        : (coreCount > 0
                              ? LuciStatusColors.warningColor(context)
                              : null),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPackageList({
    required List<OpenWrtPackage> packages,
    required String emptyMessage,
    required _PackageActionType actionType,
    Widget? header,
  }) {
    if (packages.isEmpty) {
      return Column(
        children: [
          if (header != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: header,
            ),
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24.0),
                child: Text(
                  emptyMessage,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 13,
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    final hasHeader = header != null;
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 80),
      itemCount: packages.length + (hasHeader ? 1 : 0),
      itemBuilder: (context, index) {
        if (hasHeader) {
          if (index == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: header,
            );
          }
          return _buildPackageItem(packages[index - 1], actionType);
        }
        return _buildPackageItem(packages[index], actionType);
      },
    );
  }

  Widget _buildPackageItem(OpenWrtPackage pkg, _PackageActionType actionType) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final isCore = PackageController.isCriticalPackage(pkg.name);
    final isRpcMissing = ref
        .watch(appStateProvider)
        .isMissingPackageManagerPermissions;

    final Widget actionButton;
    switch (actionType) {
      case _PackageActionType.uninstall:
        actionButton = OutlinedButton(
          style: OutlinedButton.styleFrom(
            side: BorderSide(
              color: isRpcMissing
                  ? theme.colorScheme.outlineVariant
                  : Colors.red,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: isRpcMissing
              ? () => RpcPermissionsDialog.show(
                  context,
                  actionName:
                      '${l10n?.pkgActionUninstall ?? "Uninstall"} ${pkg.name}',
                )
              : () => _confirmAndUninstall(pkg),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isRpcMissing) ...[
                Icon(
                  Icons.lock_outline_rounded,
                  size: 12,
                  color: LuciStatusColors.warningColor(context),
                ),
                const SizedBox(width: 4),
              ],
              Text(
                l10n?.pkgActionUninstall ?? 'Uninstall',
                style: TextStyle(
                  color: isRpcMissing
                      ? theme.colorScheme.onSurfaceVariant
                      : theme.colorScheme.error,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        );
        break;

      case _PackageActionType.install:
        actionButton = ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: isRpcMissing
                ? theme.colorScheme.surfaceContainerHighest
                : theme.colorScheme.primary,
            foregroundColor: isRpcMissing
                ? theme.colorScheme.onSurfaceVariant
                : theme.colorScheme.onPrimary,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: isRpcMissing
              ? () => RpcPermissionsDialog.show(
                  context,
                  actionName:
                      '${l10n?.pkgActionInstall ?? "Install"} ${pkg.name}',
                )
              : () => _confirmAndInstall(pkg),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isRpcMissing) ...[
                Icon(
                  Icons.lock_outline_rounded,
                  size: 12,
                  color: LuciStatusColors.warningColor(context),
                ),
                const SizedBox(width: 4),
              ],
              Text(
                l10n?.pkgActionInstall ?? 'Install',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        );
        break;

      case _PackageActionType.upgrade:
        actionButton = ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: isRpcMissing
                ? theme.colorScheme.surfaceContainerHighest
                : theme.colorScheme.primary,
            foregroundColor: isRpcMissing
                ? theme.colorScheme.onSurfaceVariant
                : theme.colorScheme.onPrimary,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: isRpcMissing
              ? () => RpcPermissionsDialog.show(
                  context,
                  actionName:
                      '${l10n?.pkgActionUpgrade ?? "Upgrade"} ${pkg.name}',
                )
              : () => _confirmAndUpgrade(pkg),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isRpcMissing) ...[
                Icon(
                  Icons.lock_outline_rounded,
                  size: 12,
                  color: LuciStatusColors.warningColor(context),
                ),
                const SizedBox(width: 4),
              ],
              Text(
                l10n?.pkgActionUpgrade ?? 'Upgrade',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        );
        break;
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 1,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _showPackageDetails(context, pkg),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: pkg.isInstalled
                    ? LuciStatusColors.successBg(context)
                    : theme.colorScheme.primary.withValues(alpha: 0.15),
                child: Icon(
                  actionType == _PackageActionType.upgrade
                      ? Icons.upgrade_rounded
                      : (pkg.isInstalled
                            ? Icons.inventory_2_outlined
                            : Icons.cloud_download_outlined),
                  color: actionType == _PackageActionType.upgrade
                      ? theme.colorScheme.primary
                      : (pkg.isInstalled
                            ? LuciStatusColors.connectedColor(context)
                            : theme.colorScheme.primary),
                  size: 18,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        Text(
                          pkg.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary.withValues(
                              alpha: 0.1,
                            ),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            pkg.fileExtension,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ),
                        if (isCore)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.red.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              l10n?.pkgBadgeCore ?? 'CORE',
                              style: const TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.bold,
                                color: Colors.red,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      actionType == _PackageActionType.upgrade &&
                              pkg.newVersion != null
                          ? 'v${pkg.version} ➔ v${pkg.newVersion} • ${pkg.description}'
                          : 'v${pkg.version}${pkg.formattedSize != null ? " • ${pkg.formattedSize}" : ""} • ${pkg.description}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              actionButton,
            ],
          ),
        ),
      ),
    );
  }
}

enum _PackageActionType { install, uninstall, upgrade }

enum _CoreUpgradeChoice { nonCoreOnly, allAnyway }

Widget _buildFlexibleButtonContent(
  IconData icon,
  String label, {
  Color? iconColor,
}) {
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 17, color: iconColor),
      const SizedBox(width: 8),
      Flexible(child: Text(label, softWrap: true)),
    ],
  );
}

/// Self-contained modal dialog driving bulk package upgrades with a bounded,
/// collapsible live console output stream and an error-resilient final summary.
class _BulkUpgradeProgressDialog extends StatefulWidget {
  final int totalPackages;
  final Future<PackageBulkUpgradeProgress> Function({
    required bool Function() isCancelled,
    required void Function(PackageBulkUpgradeProgress progress) onProgress,
  })
  runUpgrade;

  const _BulkUpgradeProgressDialog({
    required this.totalPackages,
    required this.runUpgrade,
  });

  @override
  State<_BulkUpgradeProgressDialog> createState() =>
      _BulkUpgradeProgressDialogState();
}

class _BulkUpgradeProgressDialogState
    extends State<_BulkUpgradeProgressDialog> {
  final ScrollController _consoleScrollController = ScrollController();
  late PackageBulkUpgradeProgress _progress;
  bool _consoleExpanded = false;
  bool _cancelRequested = false;
  bool _userScrolledConsoleUp = false;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _progress = PackageBulkUpgradeProgress(
      totalCount: widget.totalPackages,
      completedCount: 0,
      currentIndex: 0,
    );
    Future.microtask(_start);
  }

  @override
  void dispose() {
    _disposed = true;
    _consoleScrollController.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    if (_disposed || !mounted) return;
    try {
      final result = await widget.runUpgrade(
        isCancelled: () => _cancelRequested || _disposed,
        onProgress: _handleProgress,
      );
      if (!_disposed && mounted) {
        setState(() {
          _progress = result;
        });
        _scrollConsoleToBottom();
      }
    } catch (e) {
      if (!_disposed && mounted) {
        final l10n = AppLocalizations.of(context);
        setState(() {
          _progress = PackageBulkUpgradeProgress(
            totalCount: _progress.totalCount,
            completedCount: _progress.completedCount,
            currentIndex: _progress.currentIndex,
            consoleOutput: '${_progress.consoleOutput}\n[ERROR] $e'.trimLeft(),
            itemResults: _progress.itemResults,
            isFinished: true,
            stoppedDueToFatalError: true,
          );
        });
        if (context.mounted) {
          context.showToastError(
            l10n?.pkgUpgradeSummaryWithErrors ?? 'Completed with Errors',
            subtitle: e.toString(),
          );
        }
      }
    }
  }

  void _handleProgress(PackageBulkUpgradeProgress progress) {
    if (_disposed || !mounted) return;
    setState(() {
      _progress = progress;
    });
    _scrollConsoleToBottom();
  }

  void _scrollConsoleToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed ||
          !mounted ||
          !_consoleExpanded ||
          _userScrolledConsoleUp ||
          !_consoleScrollController.hasClients) {
        return;
      }
      try {
        _consoleScrollController.jumpTo(
          _consoleScrollController.position.maxScrollExtent,
        );
      } catch (_) {}
    });
  }

  void _requestStop() {
    if (_disposed || !mounted || _cancelRequested || _progress.isFinished) {
      return;
    }
    setState(() {
      _cancelRequested = true;
    });
  }

  void _copyConsoleLog() {
    final text = _progress.consoleOutput.trim();
    if (text.isEmpty) return;
    Clipboard.setData(ClipboardData(text: text));
    final l10n = AppLocalizations.of(context);
    context.showToastSuccess(
      l10n?.pkgLogCopiedToast ?? 'Log copied to clipboard',
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final screenHeight = MediaQuery.sizeOf(context).height;

    final isFinished = _progress.isFinished;
    final hasFailures = _progress.failedCount > 0;
    final wasStopped = _progress.isCancelled && !hasFailures;

    final IconData headerIcon;
    final Color headerColor;
    final String headerTitle;
    if (!isFinished) {
      headerIcon = Icons.system_update_alt_rounded;
      headerColor = colorScheme.primary;
      headerTitle = l10n?.pkgUpgradeProgressTitle ?? 'Upgrading Packages';
    } else if (hasFailures || _progress.stoppedDueToFatalError) {
      headerIcon = Icons.error_outline_rounded;
      headerColor = colorScheme.error;
      headerTitle =
          l10n?.pkgUpgradeSummaryWithErrors ?? 'Completed with Errors';
    } else if (wasStopped) {
      headerIcon = Icons.pause_circle_outline_rounded;
      headerColor = LuciStatusColors.warningColor(context);
      headerTitle = l10n?.pkgUpgradeSummaryStopped ?? 'Upgrade Stopped';
    } else {
      headerIcon = Icons.check_circle_outline_rounded;
      headerColor = LuciStatusColors.connectedColor(context);
      headerTitle =
          l10n?.pkgUpgradeSummaryAllSuccess ?? 'All Upgrades Completed';
    }

    final String subtitleText;
    if (!isFinished) {
      if (_cancelRequested || _progress.isStopping) {
        subtitleText =
            l10n?.pkgUpgradeStoppingStatus ??
            'Stopping after current package...';
      } else if (_progress.currentPackage != null) {
        subtitleText =
            l10n?.pkgUpgradeStepStatus(
              _progress.currentIndex,
              _progress.totalCount,
              _progress.currentPackage!.name,
            ) ??
            'Upgrading ${_progress.currentIndex} of ${_progress.totalCount}: ${_progress.currentPackage!.name}';
      } else {
        subtitleText = '${_progress.completedCount} / ${_progress.totalCount}';
      }
    } else {
      subtitleText = '${_progress.completedCount} / ${_progress.totalCount}';
    }

    return PopScope(
      canPop: isFinished,
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 460,
            maxHeight: screenHeight * 0.85,
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    if (!isFinished)
                      SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: colorScheme.primary,
                        ),
                      )
                    else
                      Icon(headerIcon, size: 24, color: headerColor),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            headerTitle,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            subtitleText,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: _progress.totalCount > 0
                        ? _progress.progressFraction
                        : (isFinished ? 1.0 : null),
                    minHeight: 6,
                    backgroundColor: colorScheme.surfaceContainerHighest,
                    color: hasFailures
                        ? colorScheme.error
                        : colorScheme.primary,
                  ),
                ),
                if (isFinished) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _buildStatBadge(
                        label:
                            l10n?.pkgUpgradeStatUpgraded(
                              _progress.succeededCount,
                            ) ??
                            '${_progress.succeededCount} Upgraded',
                        bgColor: LuciStatusColors.successBg(context),
                        borderColor: LuciStatusColors.successBorder(context),
                        textColor: LuciStatusColors.successText(context),
                      ),
                      if (_progress.failedCount > 0)
                        _buildStatBadge(
                          label:
                              l10n?.pkgUpgradeStatFailed(
                                _progress.failedCount,
                              ) ??
                              '${_progress.failedCount} Failed',
                          bgColor: colorScheme.errorContainer,
                          borderColor: colorScheme.error.withValues(alpha: 0.4),
                          textColor: colorScheme.onErrorContainer,
                        ),
                      if (_progress.skippedCount > 0)
                        _buildStatBadge(
                          label:
                              l10n?.pkgUpgradeStatSkipped(
                                _progress.skippedCount,
                              ) ??
                              '${_progress.skippedCount} Skipped',
                          bgColor: LuciStatusColors.warningBg(context),
                          borderColor: LuciStatusColors.warningBorder(context),
                          textColor: LuciStatusColors.warningText(context),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (isFinished &&
                            _progress.hasStorageOrMemoryIssue) ...[
                          Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: LuciStatusColors.warningBg(context),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: LuciStatusColors.warningBorder(context),
                              ),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.warning_amber_rounded,
                                  size: 18,
                                  color: LuciStatusColors.warningColor(context),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    l10n?.pkgUpgradeStorageOrMemNotice ??
                                        'Stopped early because router storage is full, read-only, or out of memory.',
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 1.35,
                                      color: LuciStatusColors.warningText(
                                        context,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (isFinished && _progress.failedItems.isNotEmpty) ...[
                          Text(
                            l10n?.pkgUpgradeFailedListTitle ??
                                'Failed Packages',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: LuciStatusColors.errorText(context),
                            ),
                          ),
                          const SizedBox(height: 6),
                          ..._progress.failedItems.map(
                            (item) => Container(
                              margin: const EdgeInsets.only(bottom: 6),
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: LuciStatusColors.errorBg(context),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: LuciStatusColors.errorBorder(context),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          item.package.name,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.bold,
                                            color: LuciStatusColors.errorText(
                                              context,
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (item.exitCode != null)
                                        Text(
                                          'exit ${item.exitCode}',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                            color: LuciStatusColors.errorText(
                                              context,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    item.errorMessage ??
                                        (l10n?.pkgUpgradeFailedDefault ??
                                            'Upgrade failed'),
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: colorScheme.onSurface,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                        ],
                        Container(
                          decoration: BoxDecoration(
                            color: colorScheme.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: colorScheme.outlineVariant.withValues(
                                alpha: 0.5,
                              ),
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Semantics(
                                button: true,
                                expanded: _consoleExpanded,
                                child: InkWell(
                                  key: const Key('pkg_upgrade_console_toggle'),
                                  borderRadius: BorderRadius.circular(12),
                                  onTap: () {
                                    setState(() {
                                      _consoleExpanded = !_consoleExpanded;
                                      if (_consoleExpanded) {
                                        _userScrolledConsoleUp = false;
                                      }
                                    });
                                    if (_consoleExpanded) {
                                      _scrollConsoleToBottom();
                                    }
                                  },
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minHeight: 48,
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.terminal_rounded,
                                            size: 16,
                                            color: colorScheme.primary,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              l10n?.pkgUpgradeConsoleTitle ??
                                                  'Console Output',
                                              style: const TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                          Icon(
                                            _consoleExpanded
                                                ? Icons.expand_less_rounded
                                                : Icons.expand_more_rounded,
                                            size: 20,
                                            color: colorScheme.onSurfaceVariant,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (_consoleExpanded)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    10,
                                    0,
                                    10,
                                    10,
                                  ),
                                  child: Container(
                                    height: math.min(
                                      200.0,
                                      math.max(96.0, screenHeight * 0.28),
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF111318),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Theme(
                                      data: theme.copyWith(
                                        scrollbarTheme: ScrollbarThemeData(
                                          thumbColor: WidgetStatePropertyAll(
                                            const Color(
                                              0xFF8B949E,
                                            ).withValues(alpha: 0.75),
                                          ),
                                          radius: const Radius.circular(4),
                                          thickness:
                                              const WidgetStatePropertyAll(5),
                                        ),
                                      ),
                                      child: Scrollbar(
                                        controller: _consoleScrollController,
                                        thumbVisibility: true,
                                        interactive: true,
                                        child: NotificationListener<ScrollNotification>(
                                          onNotification: (notification) {
                                            if (notification
                                                    is ScrollUpdateNotification &&
                                                notification.metrics.axis ==
                                                    Axis.vertical) {
                                              final metrics =
                                                  notification.metrics;
                                              final atBottom =
                                                  metrics.pixels >=
                                                  metrics.maxScrollExtent - 16;
                                              _userScrolledConsoleUp =
                                                  !atBottom;
                                            }
                                            return false;
                                          },
                                          child: SingleChildScrollView(
                                            key: const Key(
                                              'pkg_upgrade_console_scroll',
                                            ),
                                            controller:
                                                _consoleScrollController,
                                            primary: false,
                                            padding: const EdgeInsets.all(10),
                                            child: SizedBox(
                                              width: double.infinity,
                                              child: SelectionArea(
                                                child: Text(
                                                  _progress
                                                          .consoleOutput
                                                          .isNotEmpty
                                                      ? _progress.consoleOutput
                                                      : '# ${l10n?.pkgUpgradeConsoleInitializing ?? 'Initializing...'}',
                                                  softWrap: true,
                                                  style: const TextStyle(
                                                    fontFamily: 'monospace',
                                                    fontSize: 11.5,
                                                    height: 1.4,
                                                    color: Color(0xFFE6EDF3),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (!isFinished)
                      OutlinedButton.icon(
                        key: const Key('pkg_upgrade_stop_btn'),
                        onPressed: _cancelRequested ? null : _requestStop,
                        icon: const Icon(Icons.stop_circle_outlined, size: 17),
                        label: Text(
                          _cancelRequested
                              ? (l10n?.pkgBtnStopping ?? 'Stopping...')
                              : (l10n?.pkgBtnStopUpgrade ?? 'Stop'),
                        ),
                      )
                    else ...[
                      if (_progress.consoleOutput.trim().isNotEmpty)
                        TextButton.icon(
                          key: const Key('pkg_upgrade_copy_log_btn'),
                          onPressed: _copyConsoleLog,
                          icon: const Icon(Icons.copy_rounded, size: 16),
                          label: Text(l10n?.pkgBtnCopyLog ?? 'Copy Log'),
                        ),
                      FilledButton(
                        key: const Key('pkg_upgrade_done_btn'),
                        onPressed: () => Navigator.of(context).pop(_progress),
                        child: Text(l10n?.pkgBtnDone ?? 'Done'),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatBadge({
    required String label,
    required Color bgColor,
    required Color borderColor,
    required Color textColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: borderColor),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: textColor,
        ),
      ),
    );
  }
}
