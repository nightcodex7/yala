// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/state/controllers/session_controller.dart';
import 'package:yet_another_luci_app/widgets/luci_app_bar.dart';
import 'package:yet_another_luci_app/widgets/luci_refresh_components.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import 'package:yet_another_luci_app/widgets/router_address_field.dart';
import 'package:yet_another_luci_app/widgets/router_discovery_sheet.dart';
import 'package:yet_another_luci_app/widgets/uhttpd_ubus_setup_dialog.dart';
import 'package:yet_another_luci_app/utils/router_address_formatter.dart';
import 'package:yet_another_luci_app/utils/url_parser.dart';
import 'package:yet_another_luci_app/utils/os_platform_integration.dart';
import 'package:yet_another_luci_app/utils/logger.dart';
import 'package:yet_another_luci_app/screens/main_screen.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/widgets/biometric_gate_helper.dart';

class ManageRoutersScreen extends ConsumerStatefulWidget {
  final bool isFromLogin;

  const ManageRoutersScreen({super.key, this.isFromLogin = false});

  @override
  ConsumerState<ManageRoutersScreen> createState() =>
      _ManageRoutersScreenState();
}

class _ManageRoutersScreenState extends ConsumerState<ManageRoutersScreen> {
  String? _switchingRouterId;

  Future<void> _showEditRouterDialog(
    BuildContext context,
    model.Router router,
  ) async {
    final appState = ref.read(appStateProvider);
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) =>
          _EditRouterProfileDialog(router: router, appState: appState),
    );

    if (saved == true && context.mounted) {
      final updL10n = AppLocalizations.of(context);
      context.showToastSuccess(
        updL10n?.manageRouterProfileUpdated ?? 'Profile Updated',
        subtitle: 'Locally saved profile credentials updated.',
      );
    }
  }

  Future<void> _exportProfiles(BuildContext context, AppState appState) async {
    final l10n = AppLocalizations.of(context);
    if (appState.reviewerModeEnabled) {
      context.showToastInfo('Export is disabled in Reviewer Mode.');
      return;
    }
    if (appState.routers.isEmpty) {
      context.showToastInfo(
        l10n?.manageRouterNoProfiles ?? 'No router profiles to export.',
      );
      return;
    }

    if (!appState.isBiometricPreferencesHydrated) {
      try {
        await appState.initializationFuture;
      } catch (_) {}
      if (!context.mounted) return;
    }

    if (appState.biometricPreferences.requireForRouterPasswords) {
      final gate = await BiometricGateHelper.verify(
        context,
        appState: appState,
        localizedReason:
            l10n?.biometricPromptReasonExportProfiles ??
            'Authenticate to export router profiles and passwords',
      );
      if (!context.mounted || !gate.isVerified) return;
    }

    try {
      context.showToastLoading(
        l10n?.manageRouterExporting ?? 'Exporting Profiles...',
        actionKey: 'export_profiles',
      );
      final result = await appState.exportRouterProfiles();
      LuciToastManager.dismissAllLoading();

      if (!context.mounted) return;

      if (result != null) {
        final exportL10n = AppLocalizations.of(context);
        context.showToastSuccess(
          exportL10n?.manageRouterExportSuccess ?? 'Profiles Exported',
          subtitle:
              exportL10n?.manageRouterExportSaved(
                result.filePath.split('/').last,
              ) ??
              'Saved to Downloads: ${result.filePath.split('/').last}',
        );
        await OsPlatformIntegration.showFileDownloadedPrompt(
          context,
          result,
          title:
              exportL10n?.manageRouterExportedSuccessfully ??
              'Profiles Exported Successfully',
          fileLabel: exportL10n?.filePathLabel ?? 'File Path',
          icon: Icons.file_download_done_rounded,
          accentColor: Theme.of(context).colorScheme.primary,
        );
      } else {
        final failL10n = AppLocalizations.of(context);
        context.showToastError(
          failL10n?.manageRouterExportFailed ?? 'Export Failed',
          subtitle:
              failL10n?.manageRouterExportFailedSubtitle ??
              'Could not save file to downloads directory.',
        );
      }
    } catch (e) {
      LuciToastManager.dismissAllLoading();
      if (context.mounted) {
        final errL10n = AppLocalizations.of(context);
        context.showToastError(
          errL10n?.manageRouterExportError ?? 'Export Error',
          subtitle: e.toString(),
        );
      }
    }
  }

  Future<void> _importProfiles(BuildContext context, AppState appState) async {
    if (appState.reviewerModeEnabled) {
      context.showToastInfo('Import is disabled in Reviewer Mode.');
      return;
    }
    try {
      final result = await appState.importRouterProfilesFromFile();

      if (!context.mounted) return;

      if (result.errorMessage == 'No file selected.') {
        // User cancelled file picker; quietly return
        return;
      }

      if (result.success) {
        final importL10n = AppLocalizations.of(context);
        final buffer = StringBuffer();
        if (result.importedCount > 0) {
          buffer.write('Imported ${result.importedCount} new profile(s)');
        }
        if (result.updatedCount > 0) {
          if (buffer.isNotEmpty) buffer.write(', ');
          buffer.write('updated ${result.updatedCount} existing profile(s)');
        }
        if (buffer.isEmpty) {
          buffer.write('Profiles processed successfully');
        }

        context.showToastSuccess(
          importL10n?.manageRouterImportSuccess ?? 'Import Successful',
          subtitle: buffer.toString(),
        );

        await appState.loadRouters();
      } else {
        final failL10n = AppLocalizations.of(context);
        context.showToastError(
          failL10n?.manageRouterImportFailed ?? 'Import Failed',
          subtitle: result.errorMessage ?? 'Could not import profiles.',
        );
      }
    } catch (e, stack) {
      Logger.exception('Unexpected error during profile import', e, stack);
      if (context.mounted) {
        final errL10n = AppLocalizations.of(context);
        context.showToastError(
          errL10n?.manageRouterImportFailed ?? 'Import Failed',
          subtitle:
              errL10n?.manageRouterImportFailedSubtitle ??
              'Unable to import router profiles. Please check the file and try again.',
        );
      }
    }
  }

  Future<void> _openRouterDiscovery(
    BuildContext context,
    AppState appState,
  ) async {
    final discovered = await RouterDiscoverySheet.show(context);
    if (discovered == null || !context.mounted) return;
    final initialName =
        (discovered.label != null &&
            discovered.label!.isNotEmpty &&
            discovered.label != 'OpenWrt / LuCI')
        ? discovered.label
        : null;
    await _showAddRouterDialog(
      context,
      appState,
      initialAddress: discovered.formattedAddress,
      initialName: initialName,
    );
  }

  Future<void> _showAddRouterDialog(
    BuildContext context,
    AppState appState, {
    String? initialAddress,
    String? initialName,
  }) async {
    final added = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => _AddRouterDialog(
        appState: appState,
        initialAddress: initialAddress,
        initialName: initialName,
      ),
    );
    if (mounted) {
      setState(() {
        _switchingRouterId = null;
      });
    }
    if (added == true &&
        widget.isFromLogin &&
        appState.hasActiveSession &&
        mounted) {
      unawaited(
        Navigator.of(this.context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (context) => const MainScreen()),
          (route) => false,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final appState = ref.watch(appStateProvider);
    final List<model.Router> routers = appState.routers;
    final String? selectedId = appState.selectedRouter?.id;
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: LuciAppBar(
        title: l10n?.manageRoutersTitle ?? 'Routers',
        showBack: true,
        actions: [
          if (!appState.reviewerModeEnabled) ...[
            IconButton(
              key: const ValueKey('manage_routers_find_btn'),
              icon: const Icon(Icons.wifi_find_rounded),
              tooltip: l10n?.discoverRoutersTitle ?? 'Find Routers on Network',
              onPressed: () => _openRouterDiscovery(context, appState),
            ),
            IconButton(
              icon: const Icon(Icons.file_download_outlined),
              tooltip:
                  l10n?.manageRouterImportTooltip ??
                  'Import Profiles from JSON',
              onPressed: () => _importProfiles(context, appState),
            ),
            if (routers.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.file_upload_outlined),
                tooltip:
                    l10n?.manageRouterExportTooltip ??
                    'Export Profiles as JSON',
                onPressed: () => _exportProfiles(context, appState),
              ),
          ],
          const SizedBox(width: 8),
        ],
      ),
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: Column(
        children: [
          if (appState.reviewerModeEnabled)
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(
                  context,
                ).colorScheme.tertiaryContainer.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: Theme.of(
                    context,
                  ).colorScheme.tertiary.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline,
                    color: Theme.of(context).colorScheme.tertiary,
                    size: 20,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Reviewer Mode Active: Profiles displayed here are in demo mode. Any added or modified profiles will not be saved permanently or exported.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(
                          context,
                        ).colorScheme.onTertiaryContainer,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 8),
          Expanded(
            child: LuciPullToRefresh(
              onRefresh: () async => appState.loadRouters(),
              child: routers.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: [
                        SizedBox(
                          height: MediaQuery.of(context).size.height * 0.15,
                        ),
                        Center(
                          child: Icon(
                            Icons.router_outlined,
                            size: 56,
                            color: Theme.of(context).colorScheme.outline,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Center(
                          child: Text(
                            l10n?.manageRouterNoRoutersYet ??
                                'No routers added yet.',
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 32.0),
                          child: Text(
                            l10n?.manageRouterEmptyDesc ??
                                'Add your router credentials manually or restore profiles from a JSON backup.',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                          ),
                        ),
                        const SizedBox(height: 24),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 32.0),
                          child: Column(
                            children: [
                              SizedBox(
                                width: double.infinity,
                                child: ElevatedButton.icon(
                                  icon: const Icon(Icons.add, size: 20),
                                  label: Text(
                                    l10n?.manageRouterAddRouter ?? 'Add Router',
                                  ),
                                  style: ElevatedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 14,
                                      horizontal: 20,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    backgroundColor: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                    foregroundColor: Theme.of(
                                      context,
                                    ).colorScheme.onPrimary,
                                    elevation: 2,
                                  ),
                                  onPressed: () =>
                                      _showAddRouterDialog(context, appState),
                                ),
                              ),
                              const SizedBox(height: 12),
                              SizedBox(
                                width: double.infinity,
                                child: OutlinedButton.icon(
                                  icon: const Icon(
                                    Icons.file_download_outlined,
                                    size: 20,
                                  ),
                                  label: Text(
                                    l10n?.manageRouterImportTooltip ??
                                        'Import Profiles from JSON',
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 14,
                                      horizontal: 20,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                  onPressed: () =>
                                      _importProfiles(context, appState),
                                ),
                              ),
                              if (!appState.reviewerModeEnabled) ...[
                                const SizedBox(height: 12),
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    key: const ValueKey(
                                      'manage_routers_empty_find_btn',
                                    ),
                                    icon: const Icon(
                                      Icons.wifi_find_rounded,
                                      size: 20,
                                    ),
                                    label: Text(
                                      l10n?.discoverRoutersTitle ??
                                          'Find Routers on Network',
                                    ),
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 14,
                                        horizontal: 20,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                    ),
                                    onPressed: () =>
                                        _openRouterDiscovery(context, appState),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    )
                  : ListView(
                      padding: const EdgeInsets.symmetric(vertical: 8.0),
                      children: [
                        ...List.generate(routers.length, (index) {
                          final model.Router router = routers[index];
                          final bool isSelected = router.id == selectedId;
                          final bool isSwitching =
                              router.id == _switchingRouterId;
                          String routerTitle;
                          if (router.name != null &&
                              router.name!.trim().isNotEmpty) {
                            routerTitle = router.name!.trim();
                          } else if (isSelected &&
                              appState.dashboardData != null) {
                            final boardInfo =
                                appState.dashboardData?['boardInfo']
                                    as Map<String, dynamic>?;
                            final hostname = boardInfo?['hostname']?.toString();
                            routerTitle =
                                (hostname != null && hostname.isNotEmpty)
                                ? hostname
                                : router.displayName;
                          } else {
                            routerTitle = router.displayName;
                          }
                          return Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16.0,
                              vertical: 8.0,
                            ),
                            child: _UnifiedRouterCard(
                              routerIndex: index,
                              routerTitle: routerTitle,
                              subtitle:
                                  '${router.ipAddress} (${router.username})',
                              isSelected: isSelected,
                              isSwitching: isSwitching,
                              onEdit: () =>
                                  _showEditRouterDialog(context, router),
                              onTap: () async {
                                if (_switchingRouterId != null) return;
                                if (isSelected && !widget.isFromLogin) {
                                  Navigator.of(
                                    context,
                                  ).popUntil((route) => route.isFirst);
                                  WidgetsBinding.instance.addPostFrameCallback((
                                    _,
                                  ) {
                                    ref.read(appStateProvider).requestTab(0);
                                  });
                                  return;
                                }
                                if (!isSelected || widget.isFromLogin) {
                                  if (!appState
                                      .isBiometricPreferencesHydrated) {
                                    try {
                                      await appState.initializationFuture;
                                    } catch (_) {}
                                    if (!context.mounted) return;
                                  }
                                  final bioPrefs =
                                      appState.biometricPreferences;
                                  final isMock = RouterService.isMockRouter(
                                    router,
                                  );
                                  final needsSwitchGate =
                                      !isSelected &&
                                      bioPrefs.requireForProfileSwitch &&
                                      !isMock;
                                  final needsLoginGate =
                                      widget.isFromLogin &&
                                      bioPrefs.requireForProfileLogin &&
                                      !isMock;

                                  if (needsLoginGate || needsSwitchGate) {
                                    final tapL10n = AppLocalizations.of(
                                      context,
                                    );
                                    final gate = await BiometricGateHelper.verify(
                                      context,
                                      appState: appState,
                                      localizedReason:
                                          (needsSwitchGate &&
                                              !widget.isFromLogin)
                                          ? (tapL10n?.biometricPromptReasonSwitch ??
                                                'Authenticate to switch router profile')
                                          : (tapL10n?.biometricPromptReasonLogin ??
                                                'Authenticate to log into saved router profile'),
                                      allowManualPasswordFallback:
                                          widget.isFromLogin &&
                                          !needsSwitchGate,
                                    );
                                    if (!context.mounted) return;
                                    if (gate.isManualFallback &&
                                        widget.isFromLogin) {
                                      await appState.routerService
                                          ?.selectRouter(router.id);
                                      if (!context.mounted) return;
                                      Navigator.of(context).pop();
                                      return;
                                    }
                                    if (!gate.isVerified) {
                                      return;
                                    }
                                    if (widget.isFromLogin) {
                                      appState.biometricAuthService
                                          ?.issueScopedGrant(
                                            routerId: router.id,
                                            operation: BiometricScopedOperation
                                                .profileLogin,
                                          );
                                    }
                                  }

                                  setState(() {
                                    _switchingRouterId = router.id;
                                  });
                                  if (widget.isFromLogin) {
                                    context.showToastLoading(
                                      'Connecting...',
                                      subtitle:
                                          'Connecting to ${router.displayName}...',
                                    );
                                  }

                                  try {
                                    await appState.selectRouter(
                                      router.id,
                                      context: context,
                                    );
                                    LuciToastManager.dismissAllLoading();
                                    if (appState.hasActiveSession) {
                                      if (!context.mounted) return;
                                      if (widget.isFromLogin) {
                                        unawaited(
                                          Navigator.of(
                                            context,
                                          ).pushAndRemoveUntil(
                                            MaterialPageRoute(
                                              builder: (context) =>
                                                  const MainScreen(),
                                            ),
                                            (route) => false,
                                          ),
                                        );
                                      } else {
                                        Navigator.of(
                                          context,
                                        ).popUntil((route) => route.isFirst);
                                        WidgetsBinding.instance
                                            .addPostFrameCallback((_) {
                                              ref
                                                  .read(appStateProvider)
                                                  .requestTab(0);
                                            });
                                      }
                                    } else if (context.mounted) {
                                      if (appState.lastAuthStatus ==
                                          AuthStatus.missingUbusEndpoint) {
                                        await UhttpdModUbusSetupDialog.show(
                                          context,
                                          appState: appState,
                                          ipAddress: router.ipAddress,
                                          username: router.username,
                                          password: router.password,
                                          useHttps:
                                              appState
                                                  .lastAuthResult
                                                  ?.actualUseHttps ??
                                              router.useHttps,
                                          routerName: router.name,
                                          fromRouter: true,
                                          onConnected: () {
                                            if (!context.mounted) return;
                                            if (widget.isFromLogin) {
                                              unawaited(
                                                Navigator.of(
                                                  context,
                                                ).pushAndRemoveUntil(
                                                  MaterialPageRoute(
                                                    builder: (context) =>
                                                        const MainScreen(),
                                                  ),
                                                  (route) => false,
                                                ),
                                              );
                                            } else {
                                              Navigator.of(context).popUntil(
                                                (route) => route.isFirst,
                                              );
                                              WidgetsBinding.instance
                                                  .addPostFrameCallback((_) {
                                                    ref
                                                        .read(appStateProvider)
                                                        .requestTab(0);
                                                  });
                                            }
                                          },
                                        );
                                      } else {
                                        final toastL10n = AppLocalizations.of(
                                          context,
                                        );
                                        final msg = appState.errorMessage;
                                        final err =
                                            (msg != null &&
                                                msg.trim().isNotEmpty)
                                            ? msg
                                            : 'Failed to connect to ${router.displayName}. Please verify host reachability and credentials.';
                                        final title =
                                            appState.lastAuthStatus ==
                                                AuthStatus.tlsError
                                            ? (toastL10n?.loginTlsFailed ??
                                                  'HTTPS TLS Failed')
                                            : (toastL10n
                                                      ?.loginConnectionFailed ??
                                                  'Connection Failed');
                                        context.showToastError(
                                          title,
                                          subtitle: err,
                                        );
                                      }
                                    }
                                  } finally {
                                    LuciToastManager.dismissAllLoading();
                                    if (mounted) {
                                      setState(() {
                                        _switchingRouterId = null;
                                      });
                                    }
                                  }
                                }
                              },
                              onDelete: () async {
                                final routerLabel = router.displayName;
                                final confirm = await showDialog<bool>(
                                  context: context,
                                  builder: (context) => AlertDialog(
                                    actionsOverflowButtonSpacing: 8,
                                    actionsOverflowDirection:
                                        VerticalDirection.down,
                                    title: Text(
                                      l10n?.deleteRouterDialogTitle ??
                                          'Remove Router',
                                    ),
                                    content: SingleChildScrollView(
                                      child: Text(
                                        'Are you sure you want to remove $routerLabel?',
                                      ),
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(context, false),
                                        child: Text(
                                          l10n?.actionCancel ?? 'Cancel',
                                        ),
                                      ),
                                      TextButton(
                                        style: TextButton.styleFrom(
                                          foregroundColor: Theme.of(
                                            context,
                                          ).colorScheme.error,
                                        ),
                                        onPressed: () =>
                                            Navigator.pop(context, true),
                                        child: Text(
                                          l10n?.actionDelete ?? 'Remove',
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                                if (!context.mounted) return;
                                if (confirm == true) {
                                  await appState.removeRouter(router.id);
                                }
                              },
                            ),
                          );
                        }),
                        const SizedBox(height: 24),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16.0),
                          child: SizedBox(
                            width: double.infinity,
                            child: ElevatedButton.icon(
                              icon: const Icon(Icons.add, size: 20),
                              label: Text(
                                l10n?.addRouterButton ?? 'Add Router',
                              ),
                              style: ElevatedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 16,
                                  horizontal: 24,
                                ),
                                textStyle: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                backgroundColor: Theme.of(
                                  context,
                                ).colorScheme.primary,
                                foregroundColor: Theme.of(
                                  context,
                                ).colorScheme.onPrimary,
                                elevation: 2,
                              ),
                              onPressed: () =>
                                  _showAddRouterDialog(context, appState),
                            ),
                          ),
                        ),
                        if (!appState.reviewerModeEnabled) ...[
                          const SizedBox(height: 12),
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16.0,
                            ),
                            child: SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                key: const ValueKey(
                                  'manage_routers_list_find_btn',
                                ),
                                icon: const Icon(
                                  Icons.wifi_find_rounded,
                                  size: 20,
                                ),
                                label: Text(
                                  l10n?.discoverRoutersTitle ??
                                      'Find Routers on Network',
                                ),
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 14,
                                    horizontal: 20,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                onPressed: () =>
                                    _openRouterDiscovery(context, appState),
                              ),
                            ),
                          ),
                        ],
                        if (routers.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16.0,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: OutlinedButton.icon(
                                    icon: const Icon(
                                      Icons.file_download_outlined,
                                      size: 18,
                                    ),
                                    label: Text(
                                      l10n?.manageRouterImportJson ??
                                          'Import JSON',
                                    ),
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 14,
                                        horizontal: 12,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                    ),
                                    onPressed: () =>
                                        _importProfiles(context, appState),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: OutlinedButton.icon(
                                    icon: const Icon(
                                      Icons.file_upload_outlined,
                                      size: 18,
                                    ),
                                    label: Text(
                                      l10n?.manageRouterExportJson ??
                                          'Export JSON',
                                    ),

                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 14,
                                        horizontal: 12,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                    ),
                                    onPressed: () =>
                                        _exportProfiles(context, appState),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 100),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _UnifiedRouterCard extends StatelessWidget {
  final int routerIndex;
  final String routerTitle;
  final String subtitle;
  final bool isSelected;
  final bool isSwitching;
  final VoidCallback? onTap;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  const _UnifiedRouterCard({
    required this.routerIndex,
    required this.routerTitle,
    required this.subtitle,
    required this.isSelected,
    required this.isSwitching,
    this.onTap,
    this.onEdit,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Card(
      elevation: isSelected ? 6 : 2,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18.0),
        side: BorderSide(
          color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.10),
          width: 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(18.0),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
          child: Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: isSelected
                    ? colorScheme.primary
                    : colorScheme.surfaceContainerHighest,
                child: Text(
                  '${routerIndex + 1}',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: isSelected
                        ? colorScheme.onPrimary
                        : colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      routerTitle,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: colorScheme.onSurface,
                      ),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontSize: 12,
                        fontWeight: FontWeight.w400,
                        letterSpacing: 0.1,
                      ),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (isSelected && !isSwitching)
                Padding(
                  padding: const EdgeInsets.only(left: 8.0),
                  child: Chip(
                    label: Text(
                      AppLocalizations.of(context)?.manageRouterActive ??
                          'Active',
                    ),
                    labelStyle: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onPrimary,
                    ),
                    backgroundColor: colorScheme.primary,
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                  ),
                ),
              if (isSwitching)
                Padding(
                  padding: const EdgeInsets.only(left: 8.0),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        colorScheme.primary,
                      ),
                    ),
                  ),
                ),
              if (onEdit != null)
                IconButton(
                  icon: const Icon(Icons.edit_outlined),
                  tooltip: AppLocalizations.of(context)?.actionEdit ?? 'Edit',
                  onPressed: onEdit,
                ),
              if (onDelete != null)
                IconButton(
                  icon: const Icon(Icons.delete_outline),
                  tooltip: 'Remove',
                  onPressed: onDelete,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EditRouterProfileDialog extends StatefulWidget {
  final model.Router router;
  final AppState appState;

  const _EditRouterProfileDialog({
    required this.router,
    required this.appState,
  });

  @override
  State<_EditRouterProfileDialog> createState() =>
      _EditRouterProfileDialogState();
}

class _EditRouterProfileDialogState extends State<_EditRouterProfileDialog>
    with WidgetsBindingObserver {
  late final TextEditingController _nameController;
  late final TextEditingController _ipController;
  late final TextEditingController _userController;
  late final TextEditingController _passController;
  final _formKey = GlobalKey<FormState>();

  bool _useHttps = false;
  bool _isProgrammaticIpUpdate = false;
  bool _obscureText = true;
  bool _passwordLocked = false;
  bool _isProgrammaticPassUpdate = false;
  bool _isSaving = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final router = widget.router;
    final parsedInitial = RouterAddressFormatter.parseInitialAddress(
      router.ipAddress,
    );
    _useHttps = parsedInitial.explicitUseHttps ?? router.useHttps;
    _nameController = TextEditingController(text: router.name ?? '');
    _ipController = TextEditingController(text: parsedInitial.cleanAddress);
    _userController = TextEditingController(text: router.username);
    _passwordLocked =
        widget.appState.biometricPreferences.requireForRouterPasswords &&
        router.password.isNotEmpty;
    _passController = TextEditingController(
      text: _passwordLocked ? '' : router.password,
    );
    _ipController.addListener(_onIpTextChanged);
    _passController.addListener(_onPasswordTextChanged);
  }

  void _onIpTextChanged() {
    if (_isProgrammaticIpUpdate || !mounted) return;
    bool? extracted;
    _isProgrammaticIpUpdate = true;
    try {
      extracted = RouterAddressField.syncControllerScheme(_ipController);
    } finally {
      _isProgrammaticIpUpdate = false;
    }
    if (extracted != null && _useHttps != extracted) {
      setState(() {
        _useHttps = extracted!;
        _errorMessage = null;
      });
    }
  }

  void _onPasswordTextChanged() {
    if (_isProgrammaticPassUpdate) return;
    if (_passwordLocked && _passController.text.isNotEmpty) {
      setState(() => _passwordLocked = false);
    }
  }

  void _setPassProgrammatically(String value) {
    _isProgrammaticPassUpdate = true;
    try {
      _passController.text = value;
    } finally {
      _isProgrammaticPassUpdate = false;
    }
  }

  void _clearPassProgrammatically() {
    _isProgrammaticPassUpdate = true;
    try {
      _passController.clear();
    } finally {
      _isProgrammaticPassUpdate = false;
    }
  }

  void _relockPassword() {
    if (!mounted) return;
    if (BiometricGateHelper.isAuthenticating(widget.appState)) return;
    if (!widget.appState.biometricPreferences.requireForRouterPasswords) return;
    if (!_obscureText ||
        (!_passwordLocked && _passController.text == widget.router.password)) {
      _clearPassProgrammatically();
      setState(() {
        _obscureText = true;
        _passwordLocked = widget.router.password.isNotEmpty;
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _relockPassword();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ipController.removeListener(_onIpTextChanged);
    _passController.removeListener(_onPasswordTextChanged);
    _clearPassProgrammatically();
    _obscureText = true;
    _nameController.dispose();
    _ipController.dispose();
    _userController.dispose();
    _passController.dispose();
    super.dispose();
  }

  Future<void> _togglePasswordVisibility() async {
    final l10n = AppLocalizations.of(context);
    final requiresBio =
        widget.appState.biometricPreferences.requireForRouterPasswords;
    final hasSavedPassword = widget.router.password.isNotEmpty;

    if (_obscureText) {
      if (requiresBio &&
          hasSavedPassword &&
          (_passwordLocked || _passController.text == widget.router.password)) {
        final gate = await BiometricGateHelper.verify(
          context,
          appState: widget.appState,
          localizedReason:
              l10n?.biometricPromptReasonRouterPassword ??
              'Authenticate to reveal saved router password',
        );
        if (!mounted) return;
        if (gate.wasWiped) {
          Navigator.pop(context, false);
          return;
        }
        if (!gate.isVerified) return;
        setState(() {
          _passwordLocked = false;
          _setPassProgrammatically(widget.router.password);
          _obscureText = false;
        });
        return;
      }
      setState(() => _obscureText = false);
    } else {
      setState(() {
        _obscureText = true;
        if (requiresBio &&
            hasSavedPassword &&
            _passController.text == widget.router.password) {
          _passwordLocked = true;
          _clearPassProgrammatically();
        }
      });
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final input = _ipController.text.trim();
    final user = _userController.text.trim();
    final pass = (_passwordLocked && _passController.text.isEmpty)
        ? widget.router.password
        : _passController.text;

    final endpoint = RouterAddressFormatter.resolveEndpoint(
      input,
      useHttps: _useHttps,
    );
    if (!endpoint.isValid) {
      final l10n = AppLocalizations.of(context);
      setState(() {
        _errorMessage =
            endpoint.error ??
            (l10n?.loginInvalidAddress ?? 'Invalid address format');
      });
      return;
    }

    final hostWithPort = endpoint.hostWithPort;
    final useHttps = endpoint.useHttps;
    final newId = RouterService.generateId(hostWithPort, user, useHttps);

    final duplicateExists = widget.appState.routers.any(
      (r) =>
          r.id != widget.router.id &&
          !RouterService.isMockRouter(r) &&
          r.id == newId,
    );
    if (duplicateExists) {
      setState(() {
        _errorMessage =
            'A profile with this address and username already exists.';
      });
      return;
    }

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      final customName = _nameController.text.trim().isEmpty
          ? null
          : _nameController.text.trim();

      final updatedRouter = widget.router.copyWith(
        id: newId,
        ipAddress: hostWithPort,
        username: user,
        password: pass,
        useHttps: useHttps,
        name: customName,
        clearName: customName == null,
      );

      await widget.appState.updateRouter(
        updatedRouter,
        oldId: widget.router.id,
      );
      if (mounted) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = 'Failed to save changes: $e';
          _isSaving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      actionsOverflowButtonSpacing: 8,
      actionsOverflowDirection: VerticalDirection.down,
      title: Text(l10n?.renameRouterDialogTitle ?? 'Edit Router Profile'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: AutofillGroup(
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n?.editRouterProfileSubtitle ??
                        'Update locally saved credentials and settings for this profile.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _nameController,
                    decoration: InputDecoration(
                      labelText:
                          l10n?.manageRouterProfileName ??
                          'Profile Name (Optional)',
                      border: const OutlineInputBorder(),
                      prefixIcon: const Icon(Icons.label_outline_rounded),
                      helperText:
                          l10n?.manageRouterProfileNameHint ??
                          'e.g. Home Lab, Living Room, Travel Router',
                      suffixIcon: (_nameController.text.isNotEmpty)
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 18),
                              onPressed: () {
                                setState(() {
                                  _nameController.clear();
                                });
                              },
                              tooltip:
                                  l10n?.manageRouterClearName ?? 'Clear Name',
                            )
                          : null,
                    ),
                    textCapitalization: TextCapitalization.words,
                  ),
                  const SizedBox(height: 16),
                  RouterAddressField(
                    fieldKey: const ValueKey('edit_router_ip_field'),
                    toggleRowKey: const ValueKey(
                      'edit_router_https_toggle_row',
                    ),
                    expandToggleKey: const ValueKey(
                      'edit_router_https_expand_toggle',
                    ),
                    collapseToggleKey: const ValueKey(
                      'edit_router_https_collapse_btn',
                    ),
                    toggleKey: const ValueKey('edit_router_https_toggle'),
                    controller: _ipController,
                    useHttps: _useHttps,
                    enabled: !_isSaving,
                    compact: true,
                    borderRadius: 10,
                    labelText: l10n?.routerAddressLabel ?? 'Router Address',
                    helperText:
                        l10n?.loginRouterAddressHelper ??
                        'e.g. 192.168.1.1, router.local:8080',
                    onHttpsChanged: (value) {
                      setState(() {
                        _useHttps = value;
                        _errorMessage = null;
                      });
                    },
                    validator: (value) {
                      if (value == null || value.trim().isEmpty) {
                        return l10n?.loginRequiredField ??
                            'This field is required';
                      }
                      final parsed = UrlParser.parse(value.trim());
                      if (!parsed.isValid) {
                        return parsed.error ??
                            (l10n?.loginInvalidAddress ??
                                'Invalid address format');
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _userController,
                    decoration: InputDecoration(
                      labelText: l10n?.usernameLabel ?? 'Username',
                      border: const OutlineInputBorder(),
                      prefixIcon: const Icon(Icons.person_outline),
                      helperText:
                          l10n?.loginUsernameHelper ??
                          'Default is usually root',
                    ),
                    validator: (v) => v == null || v.trim().isEmpty
                        ? (l10n?.loginRequiredField ?? 'This field is required')
                        : null,
                    autofillHints: const [AutofillHints.username],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const ValueKey('edit_router_pass_field'),
                    controller: _passController,
                    decoration: InputDecoration(
                      labelText: l10n?.passwordLabel ?? 'Password',
                      border: const OutlineInputBorder(),
                      prefixIcon: const Icon(Icons.lock_outline),
                      floatingLabelBehavior: _passwordLocked
                          ? FloatingLabelBehavior.always
                          : null,
                      hintText: _passwordLocked ? '**************' : null,
                      helperText: _passwordLocked
                          ? (l10n?.biometricLoginLockedHelper ??
                                'Saved profile password is locked behind biometrics')
                          : (l10n?.loginPasswordHelper ??
                                'Your router password'),
                      helperMaxLines: 2,
                      suffixIcon: IconButton(
                        key: const ValueKey('edit_router_pass_visibility_btn'),
                        icon: Icon(
                          _obscureText
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                        ),
                        onPressed: _togglePasswordVisibility,
                        tooltip: _obscureText
                            ? (l10n?.loginShowPassword ?? 'Show password')
                            : (l10n?.loginHidePassword ?? 'Hide password'),
                      ),
                    ),
                    obscureText: _obscureText,
                    autofillHints: _passwordLocked
                        ? null
                        : const [AutofillHints.password],
                  ),
                  if (_errorMessage != null) ...[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Theme.of(
                          context,
                        ).colorScheme.errorContainer.withValues(alpha: 1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.error_outline,
                            color: Theme.of(
                              context,
                            ).colorScheme.onErrorContainer,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              _errorMessage!,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onErrorContainer,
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
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.pop(context, false),
          child: Text(l10n?.actionCancel ?? 'Cancel'),
        ),
        FilledButton(
          onPressed: _isSaving ? null : _save,
          child: Text(l10n?.actionSave ?? 'Save'),
        ),
      ],
    );
  }
}

class _AddRouterDialog extends StatefulWidget {
  final AppState appState;
  final String? initialAddress;
  final String? initialName;

  const _AddRouterDialog({
    required this.appState,
    this.initialAddress,
    this.initialName,
  });

  @override
  State<_AddRouterDialog> createState() => _AddRouterDialogState();
}

class _AddRouterDialogState extends State<_AddRouterDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _ipController;
  late final TextEditingController _userController;
  late final TextEditingController _passController;
  late bool _useHttps;
  bool _isProgrammaticIpUpdate = false;
  bool _obscureText = true;
  bool _isConnecting = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    final initialParsed = RouterAddressFormatter.parseInitialAddress(
      widget.initialAddress ?? '',
    );
    _nameController = TextEditingController(text: widget.initialName ?? '');
    _ipController = TextEditingController(text: initialParsed.cleanAddress);
    _userController = TextEditingController(text: 'root');
    _passController = TextEditingController();
    _useHttps = initialParsed.explicitUseHttps ?? false;
    _ipController.addListener(_onIpChanged);
  }

  void _onIpChanged() {
    if (_isProgrammaticIpUpdate || !mounted) return;
    bool? extracted;
    _isProgrammaticIpUpdate = true;
    try {
      extracted = RouterAddressField.syncControllerScheme(_ipController);
    } finally {
      _isProgrammaticIpUpdate = false;
    }
    if (extracted != null && _useHttps != extracted && mounted) {
      setState(() {
        _useHttps = extracted!;
        _errorMessage = null;
      });
    }
  }

  @override
  void dispose() {
    _ipController.removeListener(_onIpChanged);
    _nameController.dispose();
    _ipController.dispose();
    _userController.dispose();
    _passController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    final input = _ipController.text.trim();
    final user = _userController.text.trim();
    final pass = _passController.text;

    // Resolve host, port, and explicit HTTPS toggle state
    final endpoint = RouterAddressFormatter.resolveEndpoint(
      input,
      useHttps: _useHttps,
    );

    if (!endpoint.isValid) {
      final l10n = AppLocalizations.of(context);
      setState(() {
        _errorMessage =
            endpoint.error ??
            (l10n?.loginInvalidAddress ?? 'Invalid address format');
      });
      return;
    }

    final hostWithPort = endpoint.hostWithPort;
    final effectiveUseHttps = endpoint.useHttps;
    final id = RouterService.generateId(hostWithPort, user, effectiveUseHttps);

    if (widget.appState.routers.any(
      (r) => !RouterService.isMockRouter(r) && r.id == id,
    )) {
      setState(() {
        _errorMessage = 'Router already exists.';
      });
      return;
    }

    // Route-aware pre-mutation foreground LAN gate before touching router profiles or logging in
    final access =
        await LocalNetworkPermissionService.ensureForegroundAccessForTarget(
          host: endpoint.host,
          context: context,
          allowPrompt: true,
        );
    if (!mounted) return;
    if (!access.isAllowed) {
      final l10n = AppLocalizations.of(context);
      setState(() {
        _errorMessage = SessionController.resolvePermissionBlockedMessage(
          l10n: l10n,
          outcome: access.permissionOutcome,
        );
        _isConnecting = false;
      });
      return;
    }

    // Show connecting state
    setState(() {
      _errorMessage = null;
      _isConnecting = true;
    });

    // Always fetch hostname from router after login
    try {
      final customName = _nameController.text.trim().isEmpty
          ? null
          : _nameController.text.trim();
      final loginSuccess = await widget.appState.login(
        hostWithPort,
        user,
        pass,
        effectiveUseHttps,
        fromRouter: false,
        routerName: customName,
        createNewProfile: true,
        context: context,
      );
      if (!mounted) return;

      if (!loginSuccess) {
        if (widget.appState.lastAuthStatus == AuthStatus.missingUbusEndpoint) {
          setState(() {
            _errorMessage = widget.appState.errorMessage;
            _isConnecting = false;
          });
          final installed = await UhttpdModUbusSetupDialog.show(
            context,
            appState: widget.appState,
            ipAddress: hostWithPort,
            username: user,
            password: pass,
            useHttps:
                widget.appState.lastAuthResult?.actualUseHttps ??
                effectiveUseHttps,
            routerName: customName,
          );
          if (installed == true && mounted) {
            Navigator.pop(context, true);
          }
          return;
        }
        setState(() {
          final msg = widget.appState.errorMessage;
          _errorMessage = (msg != null && msg.trim().isNotEmpty)
              ? msg
              : 'Failed to connect: Invalid credentials or host unreachable.';
          _isConnecting = false;
        });
        return;
      }

      // Do NOT addRouter here; login already adds it if needed
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage =
              'Failed to connect: ${AuthDiagnosticsSanitizer.redactSensitiveText(e.toString())}';
          _isConnecting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 60),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: AutofillGroup(
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.only(top: 32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      controller: _nameController,
                      decoration: InputDecoration(
                        labelText:
                            l10n?.manageRouterProfileName ??
                            'Profile Name (Optional)',
                        border: const OutlineInputBorder(),
                        prefixIcon: const Icon(Icons.label_outline_rounded),
                        helperText:
                            l10n?.manageRouterProfileNameHint ??
                            'e.g. Home Lab, Living Room, Travel Router',
                      ),
                    ),
                    const SizedBox(height: 16),
                    RouterAddressField(
                      fieldKey: const ValueKey('add_router_ip_field'),
                      toggleRowKey: const ValueKey(
                        'add_router_https_toggle_row',
                      ),
                      expandToggleKey: const ValueKey(
                        'add_router_https_expand_toggle',
                      ),
                      collapseToggleKey: const ValueKey(
                        'add_router_https_collapse_btn',
                      ),
                      toggleKey: const ValueKey('add_router_https_toggle'),
                      controller: _ipController,
                      useHttps: _useHttps,
                      enabled: !_isConnecting,
                      compact: true,
                      borderRadius: 10,
                      labelText: l10n?.routerAddressLabel ?? 'Router Address',
                      helperText:
                          l10n?.loginRouterAddressHelper ??
                          'e.g. 192.168.1.1, router.local:8080',
                      onHttpsChanged: (value) {
                        setState(() {
                          _useHttps = value;
                          _errorMessage = null;
                        });
                      },
                      validator: (value) {
                        if (value == null || value.isEmpty) {
                          return l10n?.loginRequiredField ??
                              'This field is required';
                        }
                        final parsed = UrlParser.parse(value);
                        if (!parsed.isValid) {
                          return parsed.error ??
                              (l10n?.loginInvalidAddress ??
                                  'Invalid address format');
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 20),
                    TextFormField(
                      controller: _userController,
                      decoration: InputDecoration(
                        labelText: l10n?.usernameLabel ?? 'Username',
                        border: const OutlineInputBorder(),
                        prefixIcon: const Icon(Icons.person_outline),
                        helperText:
                            l10n?.loginUsernameHelper ??
                            'Default is usually root',
                      ),
                      validator: (v) => v == null || v.isEmpty
                          ? (l10n?.loginRequiredField ??
                                'This field is required')
                          : null,
                      autofillHints: const [AutofillHints.username],
                    ),
                    const SizedBox(height: 20),
                    TextFormField(
                      controller: _passController,
                      decoration: InputDecoration(
                        labelText: l10n?.passwordLabel ?? 'Password',
                        border: const OutlineInputBorder(),
                        prefixIcon: const Icon(Icons.lock_outline),
                        helperText:
                            l10n?.loginPasswordHelper ?? 'Your router password',
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscureText
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                          ),
                          onPressed: () =>
                              setState(() => _obscureText = !_obscureText),
                          tooltip: _obscureText
                              ? (l10n?.loginShowPassword ?? 'Show password')
                              : (l10n?.loginHidePassword ?? 'Hide password'),
                        ),
                      ),
                      obscureText: _obscureText,
                      autofillHints: const [AutofillHints.password],
                    ),
                    if (_errorMessage != null) ...[
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.errorContainer.withValues(alpha: 1),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.error_outline,
                              color: Theme.of(
                                context,
                              ).colorScheme.onErrorContainer,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                _errorMessage!,
                                style: Theme.of(context).textTheme.bodyMedium
                                    ?.copyWith(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onErrorContainer,
                                    ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 28),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: _isConnecting ? null : _submit,
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 18),
                          textStyle: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          elevation: 4,
                          backgroundColor: Theme.of(
                            context,
                          ).colorScheme.primary,
                          foregroundColor: Theme.of(
                            context,
                          ).colorScheme.onPrimary,
                        ),
                        child: _isConnecting
                            ? Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(
                                    width: 22,
                                    height: 22,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 3,
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        Theme.of(context).colorScheme.onPrimary,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Text(
                                    l10n?.manageRouterConnecting ??
                                        'Connecting...',
                                  ),
                                ],
                              )
                            : Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.add),
                                  const SizedBox(width: 12),
                                  Text(l10n?.actionAdd ?? 'Add'),
                                ],
                              ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
