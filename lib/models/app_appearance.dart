// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';

/// Available curated palettes for Yet Another LuCI App (YALA).
enum AppThemePalette {
  amber,
  dynamicTheme,
  openWrtMainline;

  String get label => switch (this) {
    AppThemePalette.amber => 'YALA Amber',
    AppThemePalette.dynamicTheme => 'Material You',
    AppThemePalette.openWrtMainline => 'LuCI Bootstrap',
  };

  String get subtitle => switch (this) {
    AppThemePalette.amber => 'Warm terracotta & rich amber',
    AppThemePalette.dynamicTheme => 'Wallpaper extracted palette',
    AppThemePalette.openWrtMainline => 'Blue accents and neutral surfaces.',
  };

  IconData get icon => switch (this) {
    AppThemePalette.amber => Icons.palette_rounded,
    AppThemePalette.dynamicTheme => Icons.auto_awesome_rounded,
    AppThemePalette.openWrtMainline => Icons.layers_rounded,
  };

  Color swatchColor(bool isDark) => switch (this) {
    AppThemePalette.amber =>
      isDark ? const Color(0xFFFB923C) : const Color(0xFFC2410C),
    AppThemePalette.dynamicTheme => const Color(0xFF3B82F6),
    AppThemePalette.openWrtMainline =>
      isDark ? const Color(0xFF79C4E3) : const Color(0xFF185FA7),
  };
}

/// Device dynamic color availability reported by the platform provider.
enum DynamicColorAvailability { unknown, available, unavailable }

/// Immutable snapshot of user-selected app appearance settings.
@immutable
class AppAppearanceSettings {
  final ThemeMode themeMode;
  final AppThemePalette palette;

  /// Canonical uppercase `#RRGGBB` string when a custom accent is active, or null
  /// for palette default.
  final String? customAccentHex;
  final bool amoledPitchBlack;

  const AppAppearanceSettings({
    this.themeMode = ThemeMode.system,
    this.palette = AppThemePalette.amber,
    this.customAccentHex,
    this.amoledPitchBlack = false,
  });

  bool get useDynamicTheme => palette == AppThemePalette.dynamicTheme;

  /// Whether custom accent color overrides are unlocked for this palette.
  /// Fixed palettes ([AppThemePalette.amber] and [AppThemePalette.openWrtMainline])
  /// use their locked-in accent colors.
  bool get supportsCustomAccent => palette == AppThemePalette.dynamicTheme;

  /// Effective custom accent hex active for the current palette (`null` when locked).
  String? get effectiveCustomAccentHex =>
      supportsCustomAccent ? customAccentHex : null;

  /// Effective custom accent color active for the current palette (`null` when locked).
  Color? get effectiveCustomAccentColor =>
      supportsCustomAccent ? customAccentColor : null;

  bool get hasCustomAccent => supportsCustomAccent && customAccentHex != null;

  Color? get customAccentColor =>
      AppearanceHexCodec.tryParseColor(customAccentHex);

  /// Whether any new customization or preset beyond legacy defaults is active.
  bool get hasEnhancedAppearance =>
      palette == AppThemePalette.openWrtMainline ||
      hasCustomAccent ||
      amoledPitchBlack;

  /// Whether any new customization or preset beyond legacy defaults applies in
  /// [brightness]. [amoledPitchBlack] applies strictly to dark appearance so
  /// light appearance remains invariant when AMOLED is toggled.
  bool hasEnhancedAppearanceFor(Brightness brightness) =>
      palette == AppThemePalette.openWrtMainline ||
      hasCustomAccent ||
      (brightness == Brightness.dark && amoledPitchBlack);

  AppAppearanceSettings copyWith({
    ThemeMode? themeMode,
    AppThemePalette? palette,
    String? customAccentHex,
    bool clearCustomAccent = false,
    bool? amoledPitchBlack,
  }) {
    return AppAppearanceSettings(
      themeMode: themeMode ?? this.themeMode,
      palette: palette ?? this.palette,
      customAccentHex: clearCustomAccent
          ? null
          : (customAccentHex ?? this.customAccentHex),
      amoledPitchBlack: amoledPitchBlack ?? this.amoledPitchBlack,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AppAppearanceSettings &&
        other.themeMode == themeMode &&
        other.palette == palette &&
        other.customAccentHex == customAccentHex &&
        other.amoledPitchBlack == amoledPitchBlack;
  }

  @override
  int get hashCode =>
      Object.hash(themeMode, palette, customAccentHex, amoledPitchBlack);
}

/// Atomic snapshot of platform-extracted dynamic color schemes and availability.
@immutable
class DynamicColorPair {
  final ColorScheme? light;
  final ColorScheme? dark;
  final DynamicColorAvailability availability;

  const DynamicColorPair({
    this.light,
    this.dark,
    this.availability = DynamicColorAvailability.unknown,
  });

  bool get isAvailable =>
      availability == DynamicColorAvailability.available &&
      light != null &&
      dark != null;

  bool get isKnownUnavailable =>
      availability == DynamicColorAvailability.unavailable;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DynamicColorPair &&
        other.light == light &&
        other.dark == dark &&
        other.availability == availability;
  }

  @override
  int get hashCode => Object.hash(light, dark, availability);
}

enum HexInputErrorReason {
  empty,
  alphaNotAllowed,
  shorthandNotAllowed,
  incomplete,
  tooLong,
  invalidCharacters,
}

@immutable
class HexInputValidation {
  final String? canonicalHex;
  final Color? color;
  final HexInputErrorReason? error;

  const HexInputValidation.valid(this.canonicalHex, this.color) : error = null;

  const HexInputValidation.invalid(this.error)
    : canonicalHex = null,
      color = null;

  bool get isValid => error == null && canonicalHex != null && color != null;
}

/// Strict `#RRGGBB` opaque sRGB parser and formatter shared across UI and storage.
class AppearanceHexCodec {
  AppearanceHexCodec._();

  static final RegExp _canonicalBody = RegExp(r'^[0-9a-fA-F]{6}$');
  static final RegExp _hexDigitsOnly = RegExp(r'^[0-9a-fA-F]+$');

  /// Validates [raw] text without silent truncation.
  ///
  /// Accepts an optional leading `#`, six ASCII hex digits, case-insensitive
  /// letters, and surrounding whitespace. Rejects alpha (`8` digits), shorthand
  /// (`3`/`4` digits), malformed characters, and oversized strings.
  static HexInputValidation validateInput(String? raw) {
    if (raw == null) {
      return const HexInputValidation.invalid(HexInputErrorReason.empty);
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == '#') {
      return const HexInputValidation.invalid(HexInputErrorReason.empty);
    }
    final hasHash = trimmed.startsWith('#');
    final body = hasHash ? trimmed.substring(1) : trimmed;
    if (body.isEmpty) {
      return const HexInputValidation.invalid(HexInputErrorReason.empty);
    }
    if (!_hexDigitsOnly.hasMatch(body)) {
      return const HexInputValidation.invalid(
        HexInputErrorReason.invalidCharacters,
      );
    }
    if (body.length == 8) {
      return const HexInputValidation.invalid(
        HexInputErrorReason.alphaNotAllowed,
      );
    }
    if (body.length == 3 || body.length == 4) {
      return const HexInputValidation.invalid(
        HexInputErrorReason.shorthandNotAllowed,
      );
    }
    if (body.length > 6) {
      return const HexInputValidation.invalid(HexInputErrorReason.tooLong);
    }
    if (body.length < 6) {
      return const HexInputValidation.invalid(HexInputErrorReason.incomplete);
    }
    if (!_canonicalBody.hasMatch(body)) {
      return const HexInputValidation.invalid(
        HexInputErrorReason.invalidCharacters,
      );
    }
    final upper = '#${body.toUpperCase()}';
    final rgb = int.parse(body, radix: 16);
    return HexInputValidation.valid(upper, Color(0xFF000000 | rgb));
  }

  /// Parses [raw] into canonical uppercase `#RRGGBB`, returning null if invalid.
  static String? tryParseCanonical(String? raw) {
    final result = validateInput(raw);
    return result.isValid ? result.canonicalHex : null;
  }

  /// Parses [raw] into an opaque sRGB [Color], returning null if invalid.
  static Color? tryParseColor(String? raw) {
    final result = validateInput(raw);
    return result.isValid ? result.color : null;
  }

  /// Formats an opaque sRGB [color] as uppercase `#RRGGBB`.
  static String format(Color color) {
    final argb = color.toARGB32();
    final rgbHex = (argb & 0x00FFFFFF)
        .toRadixString(16)
        .padLeft(6, '0')
        .toUpperCase();
    return '#$rgbHex';
  }
}
