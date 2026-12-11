// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

/// Granular user preferences controlling YALA's app-level biometric access gate.
///
/// Note: Biometric checks via `local_auth` act as an application-level UI
/// access gate protecting interactive flows. Saved credentials continue to use
/// `FlutterSecureStorage` without cryptographic biometric key binding.
class BiometricPreferences {
  /// Require biometrics to sign into a saved router profile on LoginScreen.
  final bool requireForProfileLogin;

  /// Automatically trigger biometric sign-in once on cold app launch when
  /// [requireForProfileLogin] is enabled (never auto-prompts right after logout).
  final bool autoPromptOnLaunch;

  /// Require biometrics before switching to another router profile in ManageRoutersScreen.
  final bool requireForProfileSwitch;

  /// Require biometrics to reveal saved router passwords or export router profiles JSON.
  final bool requireForRouterPasswords;

  /// Require biometrics to view/copy Wi-Fi passphrases and render/copy Wi-Fi QR codes.
  final bool requireForWifiPasswords;

  /// Require biometrics to reveal saved DDNS / service passwords and API tokens.
  final bool requireForServicePasswords;

  /// Require biometrics to install or uninstall router packages (upgrades excluded).
  final bool requireForPackageChanges;

  /// Require biometrics before flashing or upgrading router firmware.
  final bool requireForFirmwareUpgrade;

  /// Require biometrics before performing a router factory reset.
  final bool requireForFactoryReset;

  /// Require biometrics before opening or connecting the interactive SSH terminal.
  final bool requireForSsh;

  /// Prevent screenshots, screen recording, and task-switcher previews (Android FLAG_SECURE / iOS privacy protection).
  final bool preventScreenshots;

  /// OS device credential (PIN/pattern/passcode) fallback is always enabled
  /// when enrolled biometrics are unavailable or disabled on the OS.
  final bool allowDeviceCredentialsFallback;

  const BiometricPreferences({
    this.requireForProfileLogin = false,
    this.autoPromptOnLaunch = true,
    this.requireForProfileSwitch = false,
    this.requireForRouterPasswords = false,
    this.requireForWifiPasswords = false,
    this.requireForServicePasswords = false,
    this.requireForPackageChanges = false,
    this.requireForFirmwareUpgrade = false,
    this.requireForFactoryReset = false,
    this.requireForSsh = false,
    this.preventScreenshots = false,
    bool allowDeviceCredentialsFallback = true,
  }) : allowDeviceCredentialsFallback = true;

  /// Whether at least one biometric protection rule is currently active.
  bool get anyEnabled =>
      requireForProfileLogin ||
      requireForProfileSwitch ||
      requireForRouterPasswords ||
      requireForWifiPasswords ||
      requireForServicePasswords ||
      requireForPackageChanges ||
      requireForFirmwareUpgrade ||
      requireForFactoryReset ||
      requireForSsh;

  /// Whether any password/secret viewing rule is active.
  bool get anyPasswordProtectionEnabled =>
      requireForRouterPasswords ||
      requireForWifiPasswords ||
      requireForServicePasswords;

  /// OS security layer fallback (`biometricOnly: false`) is enabled so the OS
  /// can fall back across enrolled biometrics and device PIN/pattern/passcode.
  bool get isStrictBiometricOnly => false;

  /// Whether saved router profile passwords on LoginScreen must stay masked
  /// until authenticated.
  bool get protectsLoginScreenSavedCredentials =>
      requireForProfileLogin || requireForRouterPasswords;

  BiometricPreferences copyWith({
    bool? requireForProfileLogin,
    bool? autoPromptOnLaunch,
    bool? requireForProfileSwitch,
    bool? requireForRouterPasswords,
    bool? requireForWifiPasswords,
    bool? requireForServicePasswords,
    bool? requireForPackageChanges,
    bool? requireForFirmwareUpgrade,
    bool? requireForFactoryReset,
    bool? requireForSsh,
    bool? preventScreenshots,
    bool? allowDeviceCredentialsFallback,
  }) {
    return BiometricPreferences(
      requireForProfileLogin:
          requireForProfileLogin ?? this.requireForProfileLogin,
      autoPromptOnLaunch: autoPromptOnLaunch ?? this.autoPromptOnLaunch,
      requireForProfileSwitch:
          requireForProfileSwitch ?? this.requireForProfileSwitch,
      requireForRouterPasswords:
          requireForRouterPasswords ?? this.requireForRouterPasswords,
      requireForWifiPasswords:
          requireForWifiPasswords ?? this.requireForWifiPasswords,
      requireForServicePasswords:
          requireForServicePasswords ?? this.requireForServicePasswords,
      requireForPackageChanges:
          requireForPackageChanges ?? this.requireForPackageChanges,
      requireForFirmwareUpgrade:
          requireForFirmwareUpgrade ?? this.requireForFirmwareUpgrade,
      requireForFactoryReset:
          requireForFactoryReset ?? this.requireForFactoryReset,
      requireForSsh: requireForSsh ?? this.requireForSsh,
      preventScreenshots: preventScreenshots ?? this.preventScreenshots,
      allowDeviceCredentialsFallback: true,
    );
  }

  /// Returns a copy with all biometric protection rules enabled or disabled,
  /// preserving [autoPromptOnLaunch] and optional [preventScreenshots].
  BiometricPreferences withAllProtections(
    bool enabled, {
    bool? allowDeviceCredentialsFallback,
  }) {
    return copyWith(
      requireForProfileLogin: enabled,
      requireForProfileSwitch: enabled,
      requireForRouterPasswords: enabled,
      requireForWifiPasswords: enabled,
      requireForServicePasswords: enabled,
      requireForPackageChanges: enabled,
      requireForFirmwareUpgrade: enabled,
      requireForFactoryReset: enabled,
      requireForSsh: enabled,
      allowDeviceCredentialsFallback: true,
    );
  }

  factory BiometricPreferences.fromJson(Map<String, dynamic> json) {
    return BiometricPreferences(
      requireForProfileLogin: json['requireForProfileLogin'] == true,
      autoPromptOnLaunch: true,
      requireForProfileSwitch: json['requireForProfileSwitch'] == true,
      requireForRouterPasswords: json['requireForRouterPasswords'] == true,
      requireForWifiPasswords: json['requireForWifiPasswords'] == true,
      requireForServicePasswords: json['requireForServicePasswords'] == true,
      requireForPackageChanges: json['requireForPackageChanges'] == true,
      requireForFirmwareUpgrade: json['requireForFirmwareUpgrade'] == true,
      requireForFactoryReset: json['requireForFactoryReset'] == true,
      requireForSsh: json['requireForSsh'] == true,
      preventScreenshots: json['preventScreenshots'] == true,
      allowDeviceCredentialsFallback: true,
    );
  }

  Map<String, dynamic> toJson() => {
    'requireForProfileLogin': requireForProfileLogin,
    'autoPromptOnLaunch': autoPromptOnLaunch,
    'requireForProfileSwitch': requireForProfileSwitch,
    'requireForRouterPasswords': requireForRouterPasswords,
    'requireForWifiPasswords': requireForWifiPasswords,
    'requireForServicePasswords': requireForServicePasswords,
    'requireForPackageChanges': requireForPackageChanges,
    'requireForFirmwareUpgrade': requireForFirmwareUpgrade,
    'requireForFactoryReset': requireForFactoryReset,
    'requireForSsh': requireForSsh,
    'preventScreenshots': preventScreenshots,
    'allowDeviceCredentialsFallback': allowDeviceCredentialsFallback,
  };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BiometricPreferences &&
        other.requireForProfileLogin == requireForProfileLogin &&
        other.autoPromptOnLaunch == autoPromptOnLaunch &&
        other.requireForProfileSwitch == requireForProfileSwitch &&
        other.requireForRouterPasswords == requireForRouterPasswords &&
        other.requireForWifiPasswords == requireForWifiPasswords &&
        other.requireForServicePasswords == requireForServicePasswords &&
        other.requireForPackageChanges == requireForPackageChanges &&
        other.requireForFirmwareUpgrade == requireForFirmwareUpgrade &&
        other.requireForFactoryReset == requireForFactoryReset &&
        other.requireForSsh == requireForSsh &&
        other.preventScreenshots == preventScreenshots &&
        other.allowDeviceCredentialsFallback == allowDeviceCredentialsFallback;
  }

  @override
  int get hashCode => Object.hash(
    requireForProfileLogin,
    autoPromptOnLaunch,
    requireForProfileSwitch,
    requireForRouterPasswords,
    requireForWifiPasswords,
    requireForServicePasswords,
    requireForPackageChanges,
    requireForFirmwareUpgrade,
    requireForFactoryReset,
    requireForSsh,
    preventScreenshots,
    allowDeviceCredentialsFallback,
  );
}
