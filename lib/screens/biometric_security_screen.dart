// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/widgets/biometric_gate_helper.dart';
import 'package:yet_another_luci_app/widgets/luci_app_bar.dart';

/// Granular configuration screen for YALA's app-level biometric access gate.
class BiometricSecurityScreen extends ConsumerStatefulWidget {
  static int _activeInstanceCount = 0;

  /// Whether an instance of [BiometricSecurityScreen] is currently mounted.
  static bool get isActive => _activeInstanceCount > 0;

  const BiometricSecurityScreen({super.key});

  @override
  ConsumerState<BiometricSecurityScreen> createState() =>
      _BiometricSecurityScreenState();
}

class _BiometricSecurityScreenState
    extends ConsumerState<BiometricSecurityScreen>
    with WidgetsBindingObserver {
  BiometricAvailability? _availability;
  bool _isCheckingAvailability = true;
  bool _isApplyingUpdate = false;

  @override
  void initState() {
    super.initState();
    BiometricSecurityScreen._activeInstanceCount++;
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refreshAvailability());
  }

  @override
  void dispose() {
    if (BiometricSecurityScreen._activeInstanceCount > 0) {
      BiometricSecurityScreen._activeInstanceCount--;
    }
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshAvailability());
    }
  }

  Future<void> _refreshAvailability() async {
    final service = ref.read(appStateProvider).biometricAuthService;
    if (service == null) {
      if (mounted) {
        setState(() {
          _availability = BiometricAvailability.unavailable;
          _isCheckingAvailability = false;
        });
      }
      return;
    }

    final result = await service.checkAvailability();
    if (!mounted) return;
    setState(() {
      _availability = result;
      _isCheckingAvailability = false;
    });
  }

  bool _isWeakeningProtection(
    BiometricPreferences oldPrefs,
    BiometricPreferences nextPrefs,
  ) {
    return (oldPrefs.requireForProfileLogin &&
            !nextPrefs.requireForProfileLogin) ||
        (oldPrefs.requireForProfileSwitch &&
            !nextPrefs.requireForProfileSwitch) ||
        (oldPrefs.requireForRouterPasswords &&
            !nextPrefs.requireForRouterPasswords) ||
        (oldPrefs.requireForWifiPasswords &&
            !nextPrefs.requireForWifiPasswords) ||
        (oldPrefs.requireForServicePasswords &&
            !nextPrefs.requireForServicePasswords) ||
        (oldPrefs.requireForPackageChanges &&
            !nextPrefs.requireForPackageChanges) ||
        (oldPrefs.requireForFirmwareUpgrade &&
            !nextPrefs.requireForFirmwareUpgrade) ||
        (oldPrefs.requireForFactoryReset &&
            !nextPrefs.requireForFactoryReset) ||
        (oldPrefs.requireForSsh && !nextPrefs.requireForSsh);
  }

  Future<void> _updatePreferences(BiometricPreferences nextPrefs) async {
    if (_isApplyingUpdate) return;
    final appState = ref.read(appStateProvider);
    final oldPrefs = appState.biometricPreferences;
    if (oldPrefs == nextPrefs) return;

    final l10n = AppLocalizations.of(context);
    final reason =
        l10n?.biometricPromptReasonSecuritySettings ??
        'Authenticate to modify biometric security settings';

    setState(() => _isApplyingUpdate = true);
    try {
      final isWeakening = _isWeakeningProtection(oldPrefs, nextPrefs);
      final isEnablingFirstProtection =
          !oldPrefs.anyEnabled && nextPrefs.anyEnabled;
      final isTogglingFlagSecureWhileBiometricsOn =
          oldPrefs.anyEnabled &&
          oldPrefs.preventScreenshots != nextPrefs.preventScreenshots;

      if (isWeakening ||
          isEnablingFirstProtection ||
          isTogglingFlagSecureWhileBiometricsOn) {
        final gate = await BiometricGateHelper.verify(
          context,
          appState: appState,
          localizedReason: reason,
        );
        if (!mounted || !gate.isVerified) {
          unawaited(_refreshAvailability());
          return;
        }
      }

      await appState.setBiometricPreferences(nextPrefs);
    } finally {
      if (mounted) {
        setState(() => _isApplyingUpdate = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final appState = ref.watch(appStateProvider);
    final prefs = appState.biometricPreferences;
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      appBar: LuciAppBar(
        title: l10n?.biometricSecurityTitle ?? 'Biometric & App Security',
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _buildAvailabilityCard(context, l10n, theme, colorScheme),
            const SizedBox(height: 16),
            _buildQuickActionsRow(prefs, l10n, theme, colorScheme),
            const SizedBox(height: 12),
            Container(
              decoration: LuciCardStyles.standardCard(context),
              child: Material(
                type: MaterialType.transparency,
                borderRadius: LuciCardStyles.standardRadius,
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    SwitchListTile(
                      value: prefs.requireForProfileLogin,
                      onChanged: _isApplyingUpdate
                          ? null
                          : (val) => _updatePreferences(
                              prefs.copyWith(requireForProfileLogin: val),
                            ),
                      secondary: Icon(
                        Icons.login_rounded,
                        color: colorScheme.primary,
                      ),
                      title: Text(
                        l10n?.biometricProfileLoginTitle ??
                            'Router Profile Login',
                      ),
                      subtitle: Text(
                        l10n?.biometricProfileLoginSubtitle ??
                            'Require biometrics when signing into a saved router profile',
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      value: prefs.requireForProfileSwitch,
                      onChanged: _isApplyingUpdate
                          ? null
                          : (val) => _updatePreferences(
                              prefs.copyWith(requireForProfileSwitch: val),
                            ),
                      secondary: Icon(
                        Icons.swap_horiz_rounded,
                        color: colorScheme.primary,
                      ),
                      title: Text(
                        l10n?.biometricProfileSwitchTitle ??
                            'Profile Switching',
                      ),
                      subtitle: Text(
                        l10n?.biometricProfileSwitchSubtitle ??
                            'Require biometrics before switching to another saved router profile',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Container(
              decoration: LuciCardStyles.standardCard(context),
              child: Material(
                type: MaterialType.transparency,
                borderRadius: LuciCardStyles.standardRadius,
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    SwitchListTile(
                      value: prefs.requireForRouterPasswords,
                      onChanged: _isApplyingUpdate
                          ? null
                          : (val) => _updatePreferences(
                              prefs.copyWith(requireForRouterPasswords: val),
                            ),
                      secondary: Icon(
                        Icons.key_rounded,
                        color: colorScheme.primary,
                      ),
                      title: Text(
                        l10n?.biometricRouterPasswordsTitle ??
                            'Router Passwords & JSON Export',
                      ),
                      subtitle: Text(
                        l10n?.biometricRouterPasswordsSubtitle ??
                            'Require biometrics to reveal saved router passwords or export router profiles as JSON',
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      value: prefs.requireForWifiPasswords,
                      onChanged: _isApplyingUpdate
                          ? null
                          : (val) => _updatePreferences(
                              prefs.copyWith(requireForWifiPasswords: val),
                            ),
                      secondary: Icon(
                        Icons.wifi_password_rounded,
                        color: colorScheme.primary,
                      ),
                      title: Text(
                        l10n?.biometricWifiPasswordsTitle ??
                            'Wi-Fi Passwords & QR Codes',
                      ),
                      subtitle: Text(
                        l10n?.biometricWifiPasswordsSubtitle ??
                            'Require biometrics to view/copy Wi-Fi passphrases and QR codes',
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      value: prefs.requireForServicePasswords,
                      onChanged: _isApplyingUpdate
                          ? null
                          : (val) => _updatePreferences(
                              prefs.copyWith(requireForServicePasswords: val),
                            ),
                      secondary: Icon(
                        Icons.dns_outlined,
                        color: colorScheme.primary,
                      ),
                      title: Text(
                        l10n?.biometricServicePasswordsTitle ??
                            'DDNS & Service Credentials',
                      ),
                      subtitle: Text(
                        l10n?.biometricServicePasswordsSubtitle ??
                            'Require biometrics to reveal saved DDNS passwords and API tokens',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            Container(
              decoration: LuciCardStyles.standardCard(context),
              child: Material(
                type: MaterialType.transparency,
                borderRadius: LuciCardStyles.standardRadius,
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    SwitchListTile(
                      value: prefs.requireForPackageChanges,
                      onChanged: _isApplyingUpdate
                          ? null
                          : (val) => _updatePreferences(
                              prefs.copyWith(requireForPackageChanges: val),
                            ),
                      secondary: Icon(
                        Icons.extension_outlined,
                        color: colorScheme.primary,
                      ),
                      title: Text(
                        l10n?.biometricPackageChangesTitle ??
                            'Package Install & Uninstall',
                      ),
                      subtitle: Text(
                        l10n?.biometricPackageChangesSubtitle ??
                            'Require authentication to install or uninstall packages (package upgrades excluded)',
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      value: prefs.requireForFirmwareUpgrade,
                      onChanged: _isApplyingUpdate
                          ? null
                          : (val) => _updatePreferences(
                              prefs.copyWith(requireForFirmwareUpgrade: val),
                            ),
                      secondary: Icon(
                        Icons.system_update_outlined,
                        color: colorScheme.primary,
                      ),
                      title: Text(
                        l10n?.biometricFirmwareUpgradeTitle ??
                            'Firmware Upgrade',
                      ),
                      subtitle: Text(
                        l10n?.biometricFirmwareUpgradeSubtitle ??
                            'Require authentication before flashing or upgrading router firmware',
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      value: prefs.requireForFactoryReset,
                      onChanged: _isApplyingUpdate
                          ? null
                          : (val) => _updatePreferences(
                              prefs.copyWith(requireForFactoryReset: val),
                            ),
                      secondary: Icon(
                        Icons.restart_alt_rounded,
                        color: colorScheme.primary,
                      ),
                      title: Text(
                        l10n?.biometricFactoryResetTitle ?? 'Factory Reset',
                      ),
                      subtitle: Text(
                        l10n?.biometricFactoryResetSubtitle ??
                            'Require authentication before resetting the router to factory defaults',
                      ),
                    ),
                    const Divider(height: 1, indent: 16, endIndent: 16),
                    SwitchListTile(
                      value: prefs.requireForSsh,
                      onChanged: _isApplyingUpdate
                          ? null
                          : (val) => _updatePreferences(
                              prefs.copyWith(requireForSsh: val),
                            ),
                      secondary: Icon(
                        Icons.terminal_rounded,
                        color: colorScheme.primary,
                      ),
                      title: Text(l10n?.biometricSshTitle ?? 'SSH Terminal'),
                      subtitle: Text(
                        l10n?.biometricSshSubtitle ??
                            'Require authentication before opening interactive SSH shell sessions',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (!kIsWeb &&
                (defaultTargetPlatform == TargetPlatform.android ||
                    defaultTargetPlatform == TargetPlatform.iOS)) ...[
              const SizedBox(height: 16),
              _buildAppSecuritySectionHeader(l10n, theme, colorScheme),
              const SizedBox(height: 8),
              Container(
                decoration: LuciCardStyles.standardCard(context),
                child: Material(
                  type: MaterialType.transparency,
                  borderRadius: LuciCardStyles.standardRadius,
                  clipBehavior: Clip.antiAlias,
                  child: SwitchListTile(
                    value: prefs.preventScreenshots,
                    onChanged: _isApplyingUpdate
                        ? null
                        : (val) => _updatePreferences(
                            prefs.copyWith(preventScreenshots: val),
                          ),
                    secondary: Icon(
                      Icons.phonelink_lock_rounded,
                      color: colorScheme.primary,
                    ),
                    title: Text(
                      l10n?.biometricPreventScreenshotsTitle ??
                          'Block Screenshots & Screen Recording',
                    ),
                    subtitle: Text(
                      defaultTargetPlatform == TargetPlatform.iOS
                          ? (l10n?.biometricPreventScreenshotsSubtitleIos ??
                                'Prevent screenshots and screen recording captures, and hide app previews in the App Switcher')
                          : (l10n?.biometricPreventScreenshotsSubtitle ??
                                'Enable Android FLAG_SECURE to prevent screenshots, screen recording, and hide app previews in Recents'),
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _buildAppSecuritySectionHeader(
    AppLocalizations? l10n,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          Icon(Icons.shield_outlined, size: 16, color: colorScheme.primary),
          const SizedBox(width: 6),
          Text(
            (l10n?.biometricAppSecuritySection ?? 'App Security').toUpperCase(),
            style: theme.textTheme.labelMedium?.copyWith(
              color: colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAvailabilityCard(
    BuildContext context,
    AppLocalizations? l10n,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final availability = _availability;
    if (_isCheckingAvailability || availability == null) {
      return Container(
        decoration: LuciCardStyles.standardCard(context),
        padding: const EdgeInsets.all(16),
        child: const Row(
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ],
        ),
      );
    }

    final IconData icon;
    final Color badgeBg;
    final Color badgeFg;
    final String title;
    final String subtitle;

    final isIosFaceOnly =
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.iOS &&
        availability.availableBiometrics.contains(BiometricType.face) &&
        !availability.availableBiometrics.contains(BiometricType.fingerprint);

    if (availability.hasEnrolledBiometrics) {
      icon = isIosFaceOnly ? Icons.face_rounded : Icons.verified_user_outlined;
      badgeBg = colorScheme.primaryContainer;
      badgeFg = colorScheme.onPrimaryContainer;
      title = l10n?.biometricStatusReady ?? 'Biometrics Ready';
      subtitle =
          l10n?.biometricStatusReadyDesc ??
          'Enrolled biometrics on this device can unlock protected actions.';
    } else if (availability.isDeviceSupported) {
      final isDeniedOrLocked =
          availability.unavailableReason ==
              BiometricFailureReason.biometricHardwareTemporarilyUnavailable ||
          availability.unavailableReason ==
              BiometricFailureReason.biometricLockout;
      icon = Icons.lock_outline_rounded;
      badgeBg = colorScheme.primaryContainer;
      badgeFg = colorScheme.onPrimaryContainer;
      title = l10n?.biometricStatusPasscodeOnly ?? 'Device Passcode Only';
      subtitle = isDeniedOrLocked
          ? (l10n?.biometricStatusPermissionDeniedOrLockedDesc ??
                'Biometrics are disabled for this app or temporarily locked; your device passcode can still verify your identity.')
          : (l10n?.biometricStatusPasscodeOnlyDesc ??
                'No biometrics are enrolled, though your device lock screen is active for fallback.');
    } else if (availability.unavailableReason ==
        BiometricFailureReason.noCredentialsSet) {
      icon = Icons.warning_amber_rounded;
      badgeBg = colorScheme.errorContainer;
      badgeFg = colorScheme.onErrorContainer;
      title = l10n?.biometricStatusUnavailable ?? 'Biometrics Unavailable';
      subtitle =
          l10n?.biometricStatusPasscodeMissingDesc ??
          'Set a device passcode or biometrics in your device settings to enable security gates.';
    } else if (availability.canCheckBiometrics) {
      icon = (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS)
          ? Icons.face_rounded
          : Icons.fingerprint_outlined;
      badgeBg = colorScheme.errorContainer;
      badgeFg = colorScheme.onErrorContainer;
      title = l10n?.biometricStatusNotEnrolled ?? 'No Biometrics Enrolled';
      subtitle =
          l10n?.biometricStatusNotEnrolledDesc ??
          'Enroll a fingerprint or Face ID in your device settings to use biometric locks.';
    } else {
      icon = Icons.warning_amber_rounded;
      badgeBg = colorScheme.errorContainer;
      badgeFg = colorScheme.onErrorContainer;
      title = l10n?.biometricStatusUnavailable ?? 'Biometrics Unavailable';
      subtitle =
          l10n?.biometricStatusUnavailableDesc ??
          'Biometric hardware or device lock screen credentials are unavailable on this device.';
    }

    return Container(
      decoration: LuciCardStyles.standardCard(context),
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: badgeBg,
            child: Icon(icon, color: badgeFg, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickActionsRow(
    BiometricPreferences prefs,
    AppLocalizations? l10n,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final anyEnabled = prefs.anyEnabled;
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        OutlinedButton.icon(
          onPressed: _isApplyingUpdate
              ? null
              : () => _updatePreferences(prefs.withAllProtections(!anyEnabled)),
          icon: Icon(
            anyEnabled
                ? Icons.lock_open_rounded
                : Icons.enhanced_encryption_outlined,
            size: 18,
          ),
          label: Text(
            anyEnabled
                ? (l10n?.biometricQuickDisableAll ?? 'Disable All')
                : (l10n?.biometricQuickToggleAll ?? 'Enable All'),
          ),
        ),
      ],
    );
  }
}
