// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/utils/ssh_target_helper.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import 'package:yet_another_luci_app/widgets/rpc_permissions_dialog.dart';

/// Interactive setup & one-click SSH installer dialog shown when LuCI login
/// succeeds (e.g. OpenWrt 19.07 / minimal builds) but HTTP `/ubus` endpoints
/// return 404/405 because `uhttpd-mod-ubus` is missing or disabled.
class UhttpdModUbusSetupDialog extends StatefulWidget {
  final AppState appState;
  final String ipAddress;
  final String username;
  final String password;
  final bool useHttps;
  final String? routerName;
  final bool fromRouter;
  final VoidCallback? onConnected;

  const UhttpdModUbusSetupDialog({
    super.key,
    required this.appState,
    required this.ipAddress,
    required this.username,
    required this.password,
    required this.useHttps,
    this.routerName,
    this.fromRouter = false,
    this.onConnected,
  });

  static Future<bool?> show(
    BuildContext context, {
    required AppState appState,
    required String ipAddress,
    required String username,
    required String password,
    required bool useHttps,
    String? routerName,
    bool fromRouter = false,
    VoidCallback? onConnected,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => UhttpdModUbusSetupDialog(
        appState: appState,
        ipAddress: ipAddress,
        username: username,
        password: password,
        useHttps: useHttps,
        routerName: routerName,
        fromRouter: fromRouter,
        onConnected: onConnected,
      ),
    );
  }

  @override
  State<UhttpdModUbusSetupDialog> createState() =>
      _UhttpdModUbusSetupDialogState();
}

class _UhttpdModUbusSetupDialogState extends State<UhttpdModUbusSetupDialog> {
  bool _includeFullPermissionsAndPackages = true;
  late final TextEditingController _sshUserController;
  late final TextEditingController _sshPortController;
  late final TextEditingController _passwordController;
  bool _obscurePassword = true;

  bool _isRunning = false;
  String? _statusText;
  RpcRepairResult? _failureResult;
  String? _localValidationError;

  @override
  void initState() {
    super.initState();
    final initialUser = widget.username.trim().isEmpty
        ? 'root'
        : widget.username.trim();
    _sshUserController = TextEditingController(text: initialUser);
    _sshPortController = TextEditingController(text: '22');
    _passwordController = TextEditingController(text: widget.password);
  }

  @override
  void dispose() {
    _sshUserController.dispose();
    _sshPortController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _installAndConnect() async {
    final portText = _sshPortController.text.trim();
    final sshPort = int.tryParse(portText);
    if (sshPort == null || sshPort < 1 || sshPort > 65535) {
      setState(() {
        _localValidationError =
            'Enter a valid SSH port between 1 and 65535 (default: 22).';
        _failureResult = null;
      });
      return;
    }

    final effectivePass = _passwordController.text;
    if (effectivePass.isEmpty) {
      setState(() {
        _localValidationError =
            'Router password is required to connect over SSH and LuCI.';
        _failureResult = null;
      });
      return;
    }

    final sshUser = _sshUserController.text.trim().isEmpty
        ? 'root'
        : _sshUserController.text.trim();

    setState(() {
      _isRunning = true;
      _localValidationError = null;
      _failureResult = null;
      _statusText = _includeFullPermissionsAndPackages
          ? 'Connecting over SSH to install uhttpd-mod-ubus & YALA permissions...'
          : 'Connecting over SSH to install uhttpd-mod-ubus...';
    });

    final result = await widget.appState.installUhttpdModUbusViaSsh(
      ipAddress: widget.ipAddress,
      username: sshUser,
      luciUsername: widget.username,
      password: effectivePass,
      useHttps: widget.useHttps,
      includeFullPermissionsAndPackages: _includeFullPermissionsAndPackages,
      sshPort: sshPort,
      context: mounted ? context : null,
    );

    if (!mounted) return;

    if (!result.success) {
      setState(() {
        _isRunning = false;
        _statusText = null;
        _failureResult = result;
      });
      return;
    }

    setState(() {
      _statusText = 'Restarted uhttpd cleanly. Signing in to LuCI...';
    });

    final targetUseHttps =
        widget.appState.lastAuthResult?.actualUseHttps ?? widget.useHttps;
    final loggedIn = await widget.appState.login(
      widget.ipAddress,
      widget.username,
      effectivePass,
      targetUseHttps,
      fromRouter: widget.fromRouter,
      routerName: widget.routerName,
      context: mounted ? context : null,
    );

    if (!mounted) return;

    if (loggedIn) {
      if (result.warningMessage != null &&
          result.warningMessage!.trim().isNotEmpty) {
        context.showToastWarning(
          'uhttpd-mod-ubus Installed',
          subtitle: result.warningMessage!,
        );
      } else {
        LuciToastManager.safeShowSuccess(
          context,
          'Connected Successfully',
          subtitle: _includeFullPermissionsAndPackages
              ? 'Installed uhttpd-mod-ubus, ACL permissions, and RPC packages.'
              : 'Installed uhttpd-mod-ubus and enabled /ubus RPC.',
        );
      }
      Navigator.of(context).pop(true);
      widget.onConnected?.call();
    } else {
      final errMsg =
          widget.appState.errorMessage ??
          'Setup succeeded over SSH, but signing in to LuCI failed.';
      setState(() {
        _isRunning = false;
        _statusText = null;
        _failureResult = RpcRepairResult.failure(
          RpcRepairFailureReason.postRepairVerificationFailed,
          errMsg,
          sshPort: sshPort,
        );
      });
    }
  }

  Future<void> _retryLoginOnly() async {
    final effectivePass = _passwordController.text;
    if (effectivePass.isEmpty) {
      setState(() {
        _localValidationError = 'Router password is required to sign in.';
      });
      return;
    }

    setState(() {
      _isRunning = true;
      _localValidationError = null;
      _failureResult = null;
      _statusText = 'Re-checking /ubus endpoint & signing in...';
    });

    final targetUseHttps =
        widget.appState.lastAuthResult?.actualUseHttps ?? widget.useHttps;
    final loggedIn = await widget.appState.login(
      widget.ipAddress,
      widget.username,
      effectivePass,
      targetUseHttps,
      fromRouter: widget.fromRouter,
      routerName: widget.routerName,
      context: mounted ? context : null,
    );

    if (!mounted) return;

    if (loggedIn) {
      Navigator.of(context).pop(true);
      widget.onConnected?.call();
    } else {
      final isStillMissing =
          widget.appState.lastAuthStatus == AuthStatus.missingUbusEndpoint;
      setState(() {
        _isRunning = false;
        _statusText = null;
        _failureResult = RpcRepairResult.failure(
          RpcRepairFailureReason.postRepairVerificationFailed,
          isStillMissing
              ? 'Router still returns HTTP 404/405 for /ubus. Run the installer or execute the manual SSH command first.'
              : (widget.appState.errorMessage ??
                    'LuCI login failed during retry.'),
        );
      });
    }
  }

  String? _actionableHint(RpcRepairFailureReason? reason) {
    switch (reason) {
      case RpcRepairFailureReason.packageFeedUnreachable:
        return 'Tip: Ensure the router has internet/DNS access. On OpenWrt 19.07 (EOL), update /etc/opkg/distfeeds.conf URLs to archive.openwrt.org or install uhttpd-mod-ubus via SSH.';
      case RpcRepairFailureReason.packageNotFound:
        return 'Tip: Run "opkg update" cleanly or check /etc/opkg/distfeeds.conf on OpenWrt 19.07 (archived under archive.openwrt.org/releases/19.07.x/).';
      case RpcRepairFailureReason.insufficientSpace:
        return 'Tip: Free some space in /overlay (remove unused packages or temp files) or switch to "uhttpd-mod-ubus Only" above (~15 KB).';
      case RpcRepairFailureReason.readOnlyFilesystem:
        return 'Tip: The router overlay/flash is read-only. Reboot out of failsafe or check free flash space before installing packages.';
      case RpcRepairFailureReason.notUhttpdServer:
        return 'Tip: uhttpd-mod-ubus is only for OpenWrt uhttpd. If this router runs Nginx/GL.iNet firmware, verify nginx /ubus fastcgi/location config.';
      case RpcRepairFailureReason.notRoot:
        return 'Tip: Package installation requires UID 0 (root). Change SSH User below to "root" and retry.';
      case RpcRepairFailureReason.sshConnectionRefused:
        return 'Tip: Verify the SSH Port matches Dropbear (LuCI -> System -> Administration) and ensure SSH access is enabled on LAN.';
      case RpcRepairFailureReason.sshAuthFailed:
        return 'Tip: Check SSH password authentication (PasswordAuth) and verify your SSH User ("root") and password.';
      case RpcRepairFailureReason.localNetworkPermissionBlocked:
      case RpcRepairFailureReason.sshUnreachable:
        return 'Tip: Ensure Local Network access is enabled for YALA in device settings and you are on the router LAN.';
      default:
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final cleanHost = SshTargetHelper.extractHost(widget.ipAddress);
    final warnColor = LuciStatusColors.warningColor(context);

    final failureMsg =
        _localValidationError ?? _failureResult?.diagnosticMessage;
    final hintText = _actionableHint(_failureResult?.failureReason);
    final canOpenSettings =
        _failureResult?.failureReason ==
            RpcRepairFailureReason.localNetworkPermissionBlocked ||
        _failureResult?.failureReason == RpcRepairFailureReason.sshUnreachable;

    return AlertDialog(
      actionsOverflowButtonSpacing: 8,
      actionsOverflowDirection: VerticalDirection.down,
      title: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: warnColor.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.extension_rounded, color: warnColor, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Missing /ubus Endpoint (uhttpd-mod-ubus)',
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
              'LuCI credentials for $cleanHost succeeded, but the router does not expose an HTTP /ubus JSON-RPC endpoint (common on OpenWrt 19.07 and minimal builds). YALA can install uhttpd-mod-ubus over SSH in one click.',
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.4),
            ),
            const SizedBox(height: 12),
            Text(
              'Choose what to install & configure:',
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            _SetupOptionTile(
              selected: _includeFullPermissionsAndPackages,
              enabled: !_isRunning,
              title: 'Install uhttpd-mod-ubus + ACL & RPC Packages',
              badgeText: 'Recommended',
              subtitle:
                  'Installs uhttpd-mod-ubus, writes YALA rpcd ACL permissions, and installs rpcd-mod-luci, rpcd-mod-iwinfo & luci-mod-status.',
              onTap: () => setState(() {
                _includeFullPermissionsAndPackages = true;
              }),
            ),
            const SizedBox(height: 8),
            _SetupOptionTile(
              selected: !_includeFullPermissionsAndPackages,
              enabled: !_isRunning,
              title: 'Install uhttpd-mod-ubus Package Only',
              subtitle:
                  'Minimal install (~15 KB): installs uhttpd-mod-ubus, ensures ubus_prefix=/ubus, and restarts uhttpd.',
              onTap: () => setState(() {
                _includeFullPermissionsAndPackages = false;
              }),
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: _sshUserController,
                    enabled: !_isRunning,
                    decoration: const InputDecoration(
                      labelText: 'SSH User',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 1,
                  child: TextField(
                    controller: _sshPortController,
                    enabled: !_isRunning,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(5),
                    ],
                    decoration: const InputDecoration(
                      labelText: 'SSH Port',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            if (widget.password.isEmpty) ...[
              const SizedBox(height: 8),
              TextField(
                controller: _passwordController,
                enabled: !_isRunning,
                obscureText: _obscurePassword,
                decoration: InputDecoration(
                  labelText: 'Router Password',
                  isDense: true,
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_off_rounded
                          : Icons.visibility_rounded,
                      size: 18,
                    ),
                    onPressed: () =>
                        setState(() => _obscurePassword = !_obscurePassword),
                  ),
                ),
              ),
            ],
            if (_isRunning && _statusText != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: cs.primaryContainer.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _statusText!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onPrimaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (failureMsg != null && !_isRunning) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: cs.errorContainer,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: cs.error.withValues(alpha: 0.35)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          size: 18,
                          color: cs.onErrorContainer,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            failureMsg,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onErrorContainer,
                              fontWeight: FontWeight.w600,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (hintText != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        hintText,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onErrorContainer.withValues(alpha: 0.9),
                          height: 1.3,
                        ),
                      ),
                    ],
                    if (canOpenSettings) ...[
                      const SizedBox(height: 6),
                      TextButton.icon(
                        onPressed:
                            LocalNetworkPermissionService.openAppSettings,
                        icon: const Icon(Icons.settings_rounded, size: 15),
                        label: const Text('Open App Settings'),
                        style: TextButton.styleFrom(
                          foregroundColor: cs.onErrorContainer,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            RpcManualCommandBox(
              command: ApiService.getUhttpdModUbusSetupScript(
                includeFullPermissionsAndPackages:
                    _includeFullPermissionsAndPackages,
              ).trim(),
              title: _includeFullPermissionsAndPackages
                  ? 'Manual SSH Command (uhttpd-mod-ubus + Full Setup)'
                  : 'Manual SSH Command (uhttpd-mod-ubus Only)',
              maxHeight: 120,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isRunning ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        OutlinedButton(
          onPressed: _isRunning ? null : _retryLoginOnly,
          child: const Text('Retry Login'),
        ),
        FilledButton.icon(
          onPressed: _isRunning ? null : _installAndConnect,
          icon: Icon(
            _failureResult != null
                ? Icons.refresh_rounded
                : Icons.download_for_offline_rounded,
            size: 18,
          ),
          label: Text(
            _failureResult != null ? 'Retry Install' : 'Install & Connect',
          ),
        ),
      ],
    );
  }
}

class _SetupOptionTile extends StatelessWidget {
  final bool selected;
  final bool enabled;
  final String title;
  final String? badgeText;
  final String subtitle;
  final VoidCallback onTap;

  const _SetupOptionTile({
    required this.selected,
    required this.enabled,
    required this.title,
    this.badgeText,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final borderColor = selected
        ? cs.primary
        : cs.outlineVariant.withValues(alpha: 0.6);

    return Material(
      color: selected
          ? cs.primaryContainer.withValues(alpha: 0.35)
          : cs.surfaceContainerLow,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: borderColor, width: selected ? 1.5 : 1.0),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 18,
                  color: selected ? cs.primary : cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            style: theme.textTheme.labelLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: cs.onSurface,
                            ),
                          ),
                        ),
                        if (badgeText != null) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: cs.primary,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              badgeText!,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: cs.onPrimary,
                                fontWeight: FontWeight.bold,
                                fontSize: 10,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
