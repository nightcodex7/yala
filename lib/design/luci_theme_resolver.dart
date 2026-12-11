// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:math' as math;

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:yet_another_luci_app/models/app_appearance.dart';

/// W3C WCAG 2.2 quantized 8-bit sRGB luminance and alpha-compositing helpers.
class LuciContrast {
  LuciContrast._();

  static int _q(double unit) => (unit * 255.0).round().clamp(0, 255);

  static double _channelLinear(int c255) {
    final srgb = c255 / 255.0;
    return srgb <= 0.04045
        ? srgb / 12.92
        : math.pow((srgb + 0.055) / 1.055, 2.4).toDouble();
  }

  /// Relative luminance of the 8-bit quantized sRGB color per WCAG 2.2.
  static double relativeLuminance(Color color) {
    final r = _channelLinear(_q(color.r));
    final g = _channelLinear(_q(color.g));
    final b = _channelLinear(_q(color.b));
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
  }

  /// Standard Porter-Duff `source-over` compositing of [foreground] over opaque
  /// [background] in quantized 8-bit sRGB.
  static Color compositeOver(Color foreground, Color background) {
    final alpha = foreground.a.clamp(0.0, 1.0);
    if (alpha >= 1.0 - (0.5 / 255.0)) {
      return Color.fromARGB(
        255,
        _q(foreground.r),
        _q(foreground.g),
        _q(foreground.b),
      );
    }
    final bgAlpha = background.a.clamp(0.0, 1.0);
    final fgR = _q(foreground.r);
    final fgG = _q(foreground.g);
    final fgB = _q(foreground.b);
    final bgR = _q(background.r);
    final bgG = _q(background.g);
    final bgB = _q(background.b);
    final outA = alpha + bgAlpha * (1.0 - alpha);
    if (outA <= 0.0) {
      return const Color(0x00000000);
    }
    final inv = 1.0 - alpha;
    final r = ((fgR * alpha + bgR * bgAlpha * inv) / outA).round().clamp(
      0,
      255,
    );
    final g = ((fgG * alpha + bgG * bgAlpha * inv) / outA).round().clamp(
      0,
      255,
    );
    final b = ((fgB * alpha + bgB * bgAlpha * inv) / outA).round().clamp(
      0,
      255,
    );
    return Color.fromARGB(255, r, g, b);
  }

  /// Unrounded WCAG 2.2 contrast ratio `(L1 + 0.05) / (L2 + 0.05)`.
  static double contrastRatio(Color foreground, Color background) {
    final effectiveBg = background.a < 1.0
        ? compositeOver(background, Colors.black)
        : background;
    final effectiveFg = foreground.a < 1.0
        ? compositeOver(foreground, effectiveBg)
        : foreground;
    final l1 = relativeLuminance(effectiveFg);
    final l2 = relativeLuminance(effectiveBg);
    final lighter = math.max(l1, l2);
    final darker = math.min(l1, l2);
    return (lighter + 0.05) / (darker + 0.05);
  }

  /// Minimum unrounded contrast ratio of [foreground] against every substrate in
  /// [substrates].
  static double minContrast(Color foreground, Iterable<Color> substrates) {
    var minRatio = double.infinity;
    for (final bg in substrates) {
      final ratio = contrastRatio(foreground, bg);
      if (ratio < minRatio) {
        minRatio = ratio;
      }
    }
    return minRatio;
  }

  /// Picks whichever candidate in [candidates] achieves >= [minRatio] with
  /// preference in order; falls back to black/white maximizing contrast.
  static Color pickForeground(
    Color background, {
    List<Color> candidates = const <Color>[],
    double minRatio = 4.5,
  }) {
    final all = <Color>[...candidates, Colors.white, Colors.black];
    Color? best;
    var bestRatio = -1.0;
    for (final c in all) {
      final ratio = contrastRatio(c, background);
      if (ratio >= minRatio) {
        return c;
      }
      if (ratio > bestRatio) {
        bestRatio = ratio;
        best = c;
      }
    }
    return best ?? Colors.white;
  }
}

@immutable
class LuciSemanticPair {
  final Color background;
  final Color foreground;
  final Color border;
  final Color accent;

  const LuciSemanticPair({
    required this.background,
    required this.foreground,
    required this.border,
    required this.accent,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LuciSemanticPair &&
          other.background == background &&
          other.foreground == foreground &&
          other.border == border &&
          other.accent == accent;

  @override
  int get hashCode => Object.hash(background, foreground, border, accent);
}

/// Verified theme-level appearance roles consumed by screens, toasts, charts,
/// badges, navigation pills, and custom accent previews.
@immutable
class LuciAppearanceTokens extends ThemeExtension<LuciAppearanceTokens> {
  final AppThemePalette palette;
  final bool isEnhancedPath;
  final bool isAmoled;
  final bool hasCustomAccent;
  final bool highContrast;
  final Color? rawCustomSeed;
  final Color scaffoldBackground;
  final Color accentForeground;
  final Color selectionContainer;
  final Color onSelectionContainer;
  final Color controlOutline;
  final Color subtleBorder;
  final Color supportingHintText;
  final Color textSelectionColor;
  final LuciSemanticPair success;
  final LuciSemanticPair warning;
  final LuciSemanticPair info;
  final LuciSemanticPair error;
  final Color txData;
  final Color rxData;

  const LuciAppearanceTokens({
    required this.palette,
    required this.isEnhancedPath,
    required this.isAmoled,
    required this.hasCustomAccent,
    required this.highContrast,
    required this.rawCustomSeed,
    required this.scaffoldBackground,
    required this.accentForeground,
    required this.selectionContainer,
    required this.onSelectionContainer,
    required this.controlOutline,
    required this.subtleBorder,
    required this.supportingHintText,
    required this.textSelectionColor,
    required this.success,
    required this.warning,
    required this.info,
    required this.error,
    required this.txData,
    required this.rxData,
  });

  @override
  LuciAppearanceTokens copyWith({
    AppThemePalette? palette,
    bool? isEnhancedPath,
    bool? isAmoled,
    bool? hasCustomAccent,
    bool? highContrast,
    Color? rawCustomSeed,
    Color? scaffoldBackground,
    Color? accentForeground,
    Color? selectionContainer,
    Color? onSelectionContainer,
    Color? controlOutline,
    Color? subtleBorder,
    Color? supportingHintText,
    Color? textSelectionColor,
    LuciSemanticPair? success,
    LuciSemanticPair? warning,
    LuciSemanticPair? info,
    LuciSemanticPair? error,
    Color? txData,
    Color? rxData,
  }) {
    return LuciAppearanceTokens(
      palette: palette ?? this.palette,
      isEnhancedPath: isEnhancedPath ?? this.isEnhancedPath,
      isAmoled: isAmoled ?? this.isAmoled,
      hasCustomAccent: hasCustomAccent ?? this.hasCustomAccent,
      highContrast: highContrast ?? this.highContrast,
      rawCustomSeed: rawCustomSeed ?? this.rawCustomSeed,
      scaffoldBackground: scaffoldBackground ?? this.scaffoldBackground,
      accentForeground: accentForeground ?? this.accentForeground,
      selectionContainer: selectionContainer ?? this.selectionContainer,
      onSelectionContainer: onSelectionContainer ?? this.onSelectionContainer,
      controlOutline: controlOutline ?? this.controlOutline,
      subtleBorder: subtleBorder ?? this.subtleBorder,
      supportingHintText: supportingHintText ?? this.supportingHintText,
      textSelectionColor: textSelectionColor ?? this.textSelectionColor,
      success: success ?? this.success,
      warning: warning ?? this.warning,
      info: info ?? this.info,
      error: error ?? this.error,
      txData: txData ?? this.txData,
      rxData: rxData ?? this.rxData,
    );
  }

  @override
  LuciAppearanceTokens lerp(
    covariant ThemeExtension<LuciAppearanceTokens>? other,
    double t,
  ) {
    if (other is! LuciAppearanceTokens) return this;
    return LuciAppearanceTokens(
      palette: t < 0.5 ? palette : other.palette,
      isEnhancedPath: t < 0.5 ? isEnhancedPath : other.isEnhancedPath,
      isAmoled: t < 0.5 ? isAmoled : other.isAmoled,
      hasCustomAccent: t < 0.5 ? hasCustomAccent : other.hasCustomAccent,
      highContrast: t < 0.5 ? highContrast : other.highContrast,
      rawCustomSeed: t < 0.5 ? rawCustomSeed : other.rawCustomSeed,
      scaffoldBackground:
          Color.lerp(scaffoldBackground, other.scaffoldBackground, t) ??
          scaffoldBackground,
      accentForeground:
          Color.lerp(accentForeground, other.accentForeground, t) ??
          accentForeground,
      selectionContainer:
          Color.lerp(selectionContainer, other.selectionContainer, t) ??
          selectionContainer,
      onSelectionContainer:
          Color.lerp(onSelectionContainer, other.onSelectionContainer, t) ??
          onSelectionContainer,
      controlOutline:
          Color.lerp(controlOutline, other.controlOutline, t) ?? controlOutline,
      subtleBorder:
          Color.lerp(subtleBorder, other.subtleBorder, t) ?? subtleBorder,
      supportingHintText:
          Color.lerp(supportingHintText, other.supportingHintText, t) ??
          supportingHintText,
      textSelectionColor:
          Color.lerp(textSelectionColor, other.textSelectionColor, t) ??
          textSelectionColor,
      success: t < 0.5 ? success : other.success,
      warning: t < 0.5 ? warning : other.warning,
      info: t < 0.5 ? info : other.info,
      error: t < 0.5 ? error : other.error,
      txData: Color.lerp(txData, other.txData, t) ?? txData,
      rxData: Color.lerp(rxData, other.rxData, t) ?? rxData,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LuciAppearanceTokens &&
          other.palette == palette &&
          other.isEnhancedPath == isEnhancedPath &&
          other.isAmoled == isAmoled &&
          other.hasCustomAccent == hasCustomAccent &&
          other.highContrast == highContrast &&
          other.rawCustomSeed == rawCustomSeed &&
          other.scaffoldBackground == scaffoldBackground &&
          other.accentForeground == accentForeground &&
          other.selectionContainer == selectionContainer &&
          other.onSelectionContainer == onSelectionContainer &&
          other.controlOutline == controlOutline &&
          other.subtleBorder == subtleBorder &&
          other.supportingHintText == supportingHintText &&
          other.textSelectionColor == textSelectionColor &&
          other.success == success &&
          other.warning == warning &&
          other.info == info &&
          other.error == error &&
          other.txData == txData &&
          other.rxData == rxData;

  @override
  int get hashCode => Object.hash(
    palette,
    isEnhancedPath,
    isAmoled,
    hasCustomAccent,
    highContrast,
    rawCustomSeed,
    scaffoldBackground,
    accentForeground,
    selectionContainer,
    onSelectionContainer,
    controlOutline,
    subtleBorder,
    supportingHintText,
    textSelectionColor,
    success,
    warning,
    info,
    error,
    txData,
    rxData,
  );
}

class ResolvedAppearancePalette {
  final ColorScheme colorScheme;
  final Color scaffoldBackgroundColor;
  final LuciAppearanceTokens tokens;
  final bool useLegacyClassicSurfaces;

  const ResolvedAppearancePalette({
    required this.colorScheme,
    required this.scaffoldBackgroundColor,
    required this.tokens,
    required this.useLegacyClassicSurfaces,
  });
}

/// Pure, contrast-verified appearance color resolver built exclusively on public
/// Dart and Flutter Material APIs (no direct `material_color_utilities` imports).
class LuciAppearanceResolver {
  LuciAppearanceResolver._();

  // LuCI Bootstrap Light palette constants
  static const Color bootstrapLightScaffold = Color(0xFFF5F7FA);
  static const Color bootstrapLightSurface = Color(0xFFFFFFFF);
  static const Color bootstrapLightLowest = Color(0xFFFFFFFF);
  static const Color bootstrapLightLow = Color(0xFFF8FAFC);
  static const Color bootstrapLightContainer = Color(0xFFF1F5F9);
  static const Color bootstrapLightHigh = Color(0xFFEDF2F7);
  static const Color bootstrapLightHighest = Color(0xFFE6EDF4);

  // LuCI Bootstrap Dark palette constants
  static const Color bootstrapDarkScaffold = Color(0xFF191C20);
  static const Color bootstrapDarkSurface = Color(0xFF22262B);
  static const Color bootstrapDarkLowest = Color(0xFF191C20);
  static const Color bootstrapDarkLow = Color(0xFF1E2227);
  static const Color bootstrapDarkContainer = Color(0xFF262B30);
  static const Color bootstrapDarkHigh = Color(0xFF2C3137);
  static const Color bootstrapDarkHighest = Color(0xFF333A42);

  // AMOLED Pitch Black neutral surfaces
  static const Color amoledBlack = Color(0xFF000000);
  static const Color amoledLow = Color(0xFF0A0A0A);
  static const Color amoledRaised = Color(0xFF121212);
  static const Color amoledHigh = Color(0xFF1C1C1C);
  static const Color amoledHighest = Color(0xFF262626);
  static const Color amoledBright = Color(0xFF2E2E2E);

  /// YALA-authored OpenWrt LuCI Bootstrap light/dark Material 3 ColorSchemes.
  static ColorScheme buildBootstrapColorScheme(Brightness brightness) {
    if (brightness == Brightness.dark) {
      return const ColorScheme.dark(
        primary: Color(0xFF79C4E3),
        onPrimary: Color(0xFF102934),
        primaryContainer: Color(0xFF173E4E),
        onPrimaryContainer: Color(0xFFD2F2FF),
        secondary: Color(0xFFAEC9DD),
        onSecondary: Color(0xFF173244),
        secondaryContainer: Color(0xFF294456),
        onSecondaryContainer: Color(0xFFD6EAF9),
        tertiary: Color(0xFFFFCF76),
        onTertiary: Color(0xFF452D00),
        tertiaryContainer: Color(0xFF4B350E),
        onTertiaryContainer: Color(0xFFFFE6AF),
        error: Color(0xFFFFB4AB),
        onError: Color(0xFF410C0E),
        errorContainer: Color(0xFF5A1D22),
        onErrorContainer: Color(0xFFFFDAD6),
        surface: bootstrapDarkSurface,
        onSurface: Color(0xFFF2F5F7),
        surfaceDim: bootstrapDarkLowest,
        surfaceBright: bootstrapDarkHighest,
        surfaceContainerLowest: bootstrapDarkLowest,
        surfaceContainerLow: bootstrapDarkLow,
        surfaceContainer: bootstrapDarkContainer,
        surfaceContainerHigh: bootstrapDarkHigh,
        surfaceContainerHighest: bootstrapDarkHighest,
        onSurfaceVariant: Color(0xFFBBC6D0),
        outline: Color(0xFF8A99A8),
        outlineVariant: Color(0xFF505E6B),
        inverseSurface: Color(0xFFE8EFF4),
        onInverseSurface: Color(0xFF1A252E),
        inversePrimary: Color(0xFF185FA7),
        surfaceTint: Color(0xFF79C4E3),
      );
    }

    return const ColorScheme.light(
      primary: Color(0xFF185FA7),
      onPrimary: Color(0xFFFFFFFF),
      primaryContainer: Color(0xFFD8EBFF),
      onPrimaryContainer: Color(0xFF143F68),
      secondary: Color(0xFF34546B),
      onSecondary: Color(0xFFFFFFFF),
      secondaryContainer: Color(0xFFDCEBF4),
      onSecondaryContainer: Color(0xFF1D394C),
      tertiary: Color(0xFF825400),
      onTertiary: Color(0xFFFFFFFF),
      tertiaryContainer: Color(0xFFFFF0CE),
      onTertiaryContainer: Color(0xFF573700),
      error: Color(0xFFB4232B),
      onError: Color(0xFFFFFFFF),
      errorContainer: Color(0xFFFFE3E2),
      onErrorContainer: Color(0xFF7A1D23),
      surface: bootstrapLightSurface,
      onSurface: Color(0xFF161C24),
      surfaceDim: bootstrapLightHighest,
      surfaceBright: bootstrapLightSurface,
      surfaceContainerLowest: bootstrapLightLowest,
      surfaceContainerLow: bootstrapLightLow,
      surfaceContainer: bootstrapLightContainer,
      surfaceContainerHigh: bootstrapLightHigh,
      surfaceContainerHighest: bootstrapLightHighest,
      onSurfaceVariant: Color(0xFF455464),
      outline: Color(0xFF69798D),
      outlineVariant: Color(0xFFAEBAC7),
      inverseSurface: Color(0xFF25313C),
      onInverseSurface: Color(0xFFF3F7FA),
      inversePrimary: Color(0xFF92C9F4),
      surfaceTint: Color(0xFF185FA7),
    );
  }

  /// Resolves the complete color scheme, scaffold background, and semantic tokens.
  static ResolvedAppearancePalette resolve({
    required Brightness brightness,
    required AppThemePalette palette,
    required ColorScheme amberLightScheme,
    required ColorScheme amberDarkScheme,
    required ColorScheme fallbackDynamicLight,
    required ColorScheme fallbackDynamicDark,
    required Color classicLightScaffold,
    required Color classicDarkScaffold,
    ColorScheme? dynamicColorScheme,
    Color? customAccentSeed,
    bool amoledPitchBlack = false,
    bool highContrast = false,
  }) {
    final isDark = brightness == Brightness.dark;
    final isAmoled = isDark && amoledPitchBlack;
    // Fixed palettes (YALA Amber, LuCI Bootstrap) use locked-in accent colors;
    // custom accent overrides apply only to Material You.
    final rawSeed =
        (palette == AppThemePalette.dynamicTheme && customAccentSeed != null)
        ? Color.fromARGB(
            255,
            (customAccentSeed.r * 255.0).round().clamp(0, 255),
            (customAccentSeed.g * 255.0).round().clamp(0, 255),
            (customAccentSeed.b * 255.0).round().clamp(0, 255),
          )
        : null;
    final isEnhancedPath =
        palette == AppThemePalette.openWrtMainline ||
        isAmoled ||
        rawSeed != null ||
        highContrast;
    final useLegacyClassicSurfaces =
        palette == AppThemePalette.amber &&
        !isAmoled &&
        rawSeed == null &&
        !highContrast;

    // 1. Resolve Light/Dark base independently per palette
    ColorScheme scheme;
    if (palette == AppThemePalette.dynamicTheme) {
      scheme = dynamicColorScheme != null
          ? dynamicColorScheme.harmonized()
          : (isDark ? fallbackDynamicDark : fallbackDynamicLight);
    } else if (palette == AppThemePalette.openWrtMainline) {
      scheme = buildBootstrapColorScheme(brightness);
    } else {
      scheme = isDark ? amberDarkScheme : amberLightScheme;
    }

    // 2. Resolve surfaces before accent colors (AMOLED, neutral contrast, scaffold)
    late Color scaffoldBg;
    if (isAmoled) {
      scheme = scheme.copyWith(
        surface: amoledBlack,
        surfaceDim: amoledBlack,
        surfaceBright: amoledBright,
        surfaceContainerLowest: amoledBlack,
        surfaceContainerLow: amoledLow,
        surfaceContainer: amoledRaised,
        surfaceContainerHigh: amoledHigh,
        surfaceContainerHighest: amoledHighest,
        surfaceTint: Colors.transparent,
      );
      scaffoldBg = amoledBlack;
    } else if (palette == AppThemePalette.openWrtMainline) {
      scaffoldBg = isDark ? bootstrapDarkScaffold : bootstrapLightScaffold;
    } else if (palette == AppThemePalette.amber &&
        !highContrast &&
        rawSeed == null) {
      scaffoldBg = isDark ? classicDarkScaffold : classicLightScaffold;
    } else if (palette == AppThemePalette.amber) {
      // Custom accent or high contrast on non-AMOLED Amber keeps Amber neutral tones
      // with scaffold matching Amber's dark/light canvas.
      scaffoldBg = isDark ? classicDarkScaffold : classicLightScaffold;
    } else {
      scaffoldBg = scheme.surfaceContainerLowest;
    }

    final neutralSurfaces = _collectNeutralSurfaces(
      scheme,
      scaffoldBg,
      includeBright: isEnhancedPath,
    );

    // Ensure opaque errorContainer and verified neutral text on enhanced paths
    if (isEnhancedPath) {
      final minBodyRatio = highContrast ? 7.0 : 5.5;
      final minSupportingRatio = highContrast ? 7.0 : 4.5;
      final verifiedOnSurface = _ensureNeutralText(
        scheme.onSurface,
        neutralSurfaces,
        isDark: isDark,
        minRatio: minBodyRatio,
      );
      final verifiedOnSurfaceVar = _ensureNeutralText(
        scheme.onSurfaceVariant,
        neutralSurfaces,
        isDark: isDark,
        minRatio: minSupportingRatio,
      );
      final fixedErrorPair = _resolveErrorPair(
        baseError: scheme.error,
        baseOnError: scheme.onError,
        baseErrorContainer: scheme.errorContainer,
        baseOnErrorContainer: scheme.onErrorContainer,
        neutralSurfaces: neutralSurfaces,
        isDark: isDark,
        highContrast: highContrast,
      );
      scheme = scheme.copyWith(
        onSurface: verifiedOnSurface,
        onSurfaceVariant: verifiedOnSurfaceVar,
        error: fixedErrorPair.error,
        onError: fixedErrorPair.onError,
        errorContainer: fixedErrorPair.errorContainer,
        onErrorContainer: fixedErrorPair.onErrorContainer,
      );
    }

    // 3. Apply custom accent override OR high-contrast primary strengthening
    if (rawSeed != null) {
      scheme = _applyCustomAccentSeed(
        baseScheme: scheme,
        seed: rawSeed,
        brightness: brightness,
        neutralSurfaces: neutralSurfaces,
        isAmoled: isAmoled,
        highContrast: highContrast,
      );
    } else if (highContrast) {
      scheme = _strengthenSchemeForHighContrast(
        baseScheme: scheme,
        brightness: brightness,
        neutralSurfaces: neutralSurfaces,
        isAmoled: isAmoled,
      );
    }

    // 4. Resolve control outline, subtle structural border, semantic pairs, data
    final controlOutline = _resolveControlOutline(
      baseOutline: scheme.outline,
      neutralSurfaces: neutralSurfaces,
      isDark: isDark,
      isEnhancedPath: isEnhancedPath,
      highContrast: highContrast,
    );
    final subtleBorder = _resolveSubtleBorder(
      baseVariant: scheme.outlineVariant,
      scaffoldBg: scaffoldBg,
      isDark: isDark,
      isAmoled: isAmoled,
      highContrast: highContrast,
      controlOutline: controlOutline,
    );

    if (isEnhancedPath) {
      scheme = scheme.copyWith(
        outline: controlOutline,
        outlineVariant: subtleBorder,
      );
    }

    // 5. Explicit selection routing:
    // Enhanced selection (Custom Accent, LuCI Bootstrap, AMOLED, High Contrast)
    // routes non-Dashboard bottom nav pills & SegmentedButton through primaryContainer;
    // uncustomized Amber and Material You preserve secondaryContainer baseline.
    final routeSelectionToAccent =
        rawSeed != null ||
        palette == AppThemePalette.openWrtMainline ||
        isAmoled ||
        highContrast;
    final selectionContainer = routeSelectionToAccent
        ? scheme.primaryContainer
        : scheme.secondaryContainer;
    final onSelectionContainer = routeSelectionToAccent
        ? scheme.onPrimaryContainer
        : scheme.onSecondaryContainer;

    final accentForeground = isEnhancedPath
        ? _ensureAccentForeground(
            scheme.primary,
            neutralSurfaces,
            isDark: isDark,
            minRatio: highContrast ? 7.0 : 4.5,
          )
        : scheme.primary;

    final supportingHintText = isEnhancedPath
        ? scheme.onSurfaceVariant
        : scheme.onSurfaceVariant.withValues(alpha: 0.7);

    final textSelectionColor = _resolveTextSelectionColor(
      primary: scheme.primary,
      onSurface: scheme.onSurface,
      selectionContainer: selectionContainer,
      neutralSurfaces: neutralSurfaces,
      highContrast: highContrast,
    );

    final semantic = _buildSemanticPairs(
      isDark: isDark,
      highContrast: highContrast,
      scheme: scheme,
      neutralSurfaces: neutralSurfaces,
    );

    final txData = _resolveDataColor(
      isDark: isDark,
      highContrast: highContrast,
      lightBase: const Color(0xFF1D4ED8).harmonizeWith(scheme.primary),
      lightHighContrast: const Color(0xFF1E40AF).harmonizeWith(scheme.primary),
      darkBase: const Color(0xFF60A5FA).harmonizeWith(scheme.primary),
      darkHighContrast: const Color(0xFF93C5FD).harmonizeWith(scheme.primary),
      surfaces: neutralSurfaces,
    );
    final rxData = _resolveDataColor(
      isDark: isDark,
      highContrast: highContrast,
      lightBase: const Color(0xFFC2410C).harmonizeWith(scheme.primary),
      lightHighContrast: const Color(0xFF9A3412).harmonizeWith(scheme.primary),
      darkBase: const Color(0xFFFB923C).harmonizeWith(scheme.primary),
      darkHighContrast: const Color(0xFFFDBA74).harmonizeWith(scheme.primary),
      surfaces: neutralSurfaces,
    );

    final tokens = LuciAppearanceTokens(
      palette: palette,
      isEnhancedPath: isEnhancedPath,
      isAmoled: isAmoled,
      hasCustomAccent: rawSeed != null,
      highContrast: highContrast,
      rawCustomSeed: rawSeed,
      scaffoldBackground: scaffoldBg,
      accentForeground: accentForeground,
      selectionContainer: selectionContainer,
      onSelectionContainer: onSelectionContainer,
      controlOutline: controlOutline,
      subtleBorder: subtleBorder,
      supportingHintText: supportingHintText,
      textSelectionColor: textSelectionColor,
      success: semantic.success,
      warning: semantic.warning,
      info: semantic.info,
      error: semantic.error,
      txData: txData,
      rxData: rxData,
    );

    return ResolvedAppearancePalette(
      colorScheme: scheme,
      scaffoldBackgroundColor: scaffoldBg,
      tokens: tokens,
      useLegacyClassicSurfaces: useLegacyClassicSurfaces,
    );
  }

  static List<Color> _collectNeutralSurfaces(
    ColorScheme scheme,
    Color scaffoldBg, {
    bool includeBright = false,
  }) {
    final seen = <int>{};
    final list = <Color>[];
    void addOpaque(Color c) {
      final opaque = Color.fromARGB(
        255,
        (c.r * 255.0).round().clamp(0, 255),
        (c.g * 255.0).round().clamp(0, 255),
        (c.b * 255.0).round().clamp(0, 255),
      );
      if (seen.add(opaque.toARGB32())) {
        list.add(opaque);
      }
    }

    addOpaque(scaffoldBg);
    addOpaque(scheme.surface);
    addOpaque(scheme.surfaceContainerLowest);
    addOpaque(scheme.surfaceContainerLow);
    addOpaque(scheme.surfaceContainer);
    addOpaque(scheme.surfaceContainerHigh);
    addOpaque(scheme.surfaceContainerHighest);
    if (includeBright) {
      addOpaque(scheme.surfaceBright);
    }
    return list;
  }

  static Color _ensureNeutralText(
    Color candidate,
    List<Color> surfaces, {
    required bool isDark,
    required double minRatio,
  }) {
    if (LuciContrast.minContrast(candidate, surfaces) >= minRatio) {
      return candidate;
    }
    final target = isDark ? Colors.white : const Color(0xFF0B0E12);
    for (var i = 1; i <= 24; i++) {
      final t = i / 24.0;
      final blended = Color.lerp(candidate, target, t)!;
      if (LuciContrast.minContrast(blended, surfaces) >= minRatio) {
        return blended;
      }
    }
    return target;
  }

  static Color _ensureAccentForeground(
    Color candidate,
    List<Color> surfaces, {
    required bool isDark,
    required double minRatio,
  }) {
    if (LuciContrast.minContrast(candidate, surfaces) >= minRatio) {
      return candidate;
    }
    final target = isDark ? Colors.white : const Color(0xFF0A0D12);
    for (var i = 1; i <= 28; i++) {
      final blended = Color.lerp(candidate, target, i / 28.0)!;
      if (LuciContrast.minContrast(blended, surfaces) >= minRatio) {
        return blended;
      }
    }
    return target;
  }

  static ColorScheme _applyCustomAccentSeed({
    required ColorScheme baseScheme,
    required Color seed,
    required Brightness brightness,
    required List<Color> neutralSurfaces,
    required bool isAmoled,
    required bool highContrast,
  }) {
    final isDark = brightness == Brightness.dark;
    final hsl = HSLColor.fromColor(seed);
    final isGrayscale = hsl.saturation < 0.04;
    final variant = isGrayscale
        ? DynamicSchemeVariant.monochrome
        : DynamicSchemeVariant.tonalSpot;
    final generated = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      dynamicSchemeVariant: variant,
      contrastLevel: highContrast ? 1.0 : 0.0,
    );

    final textMin = highContrast ? 7.0 : 4.5;
    final onPrimaryMin = highContrast ? 5.0 : 4.5;

    final resolvedPair = _resolveAccentPair(
      rawSeed: seed,
      generatedPrimary: generated.primary,
      generatedOnPrimary: generated.onPrimary,
      isDark: isDark,
      isGrayscale: isGrayscale,
      neutralSurfaces: neutralSurfaces,
      minSurfaceRatio: textMin,
      minOnPrimaryRatio: onPrimaryMin,
    );

    // Opposite-brightness primary candidate for inversePrimary against inverseSurface
    final oppPair = _resolveAccentPair(
      rawSeed: seed,
      generatedPrimary: generated.inversePrimary,
      generatedOnPrimary: isDark ? Colors.white : Colors.black,
      isDark: !isDark,
      isGrayscale: isGrayscale,
      neutralSurfaces: <Color>[baseScheme.inverseSurface],
      minSurfaceRatio: 4.5,
      minOnPrimaryRatio: 3.0,
    );

    final containerPair = _resolvePrimaryContainerPair(
      baseScheme: baseScheme,
      seed: seed,
      resolvedPrimary: resolvedPair.primary,
      isDark: isDark,
      isAmoled: isAmoled,
      highContrast: highContrast,
      isGrayscale: isGrayscale,
    );

    return baseScheme.copyWith(
      primary: resolvedPair.primary,
      onPrimary: resolvedPair.onPrimary,
      primaryContainer: containerPair.container,
      onPrimaryContainer: containerPair.onContainer,
      inversePrimary: oppPair.primary,
      surfaceTint: isAmoled ? Colors.transparent : resolvedPair.primary,
    );
  }

  static ColorScheme _strengthenSchemeForHighContrast({
    required ColorScheme baseScheme,
    required Brightness brightness,
    required List<Color> neutralSurfaces,
    required bool isAmoled,
  }) {
    final isDark = brightness == Brightness.dark;
    final hsl = HSLColor.fromColor(baseScheme.primary);
    final isGrayscale = hsl.saturation < 0.04;
    final resolvedPair = _resolveAccentPair(
      rawSeed: baseScheme.primary,
      generatedPrimary: baseScheme.primary,
      generatedOnPrimary: baseScheme.onPrimary,
      isDark: isDark,
      isGrayscale: isGrayscale,
      neutralSurfaces: neutralSurfaces,
      minSurfaceRatio: 7.0,
      minOnPrimaryRatio: 5.0,
    );

    final containerPair = _resolvePrimaryContainerPair(
      baseScheme: baseScheme,
      seed: baseScheme.primary,
      resolvedPrimary: resolvedPair.primary,
      isDark: isDark,
      isAmoled: isAmoled,
      highContrast: true,
      isGrayscale: isGrayscale,
    );

    final onSec = _ensureNeutralText(
      baseScheme.onSecondaryContainer,
      <Color>[baseScheme.secondaryContainer],
      isDark: isDark,
      minRatio: 7.0,
    );

    return baseScheme.copyWith(
      primary: resolvedPair.primary,
      onPrimary: resolvedPair.onPrimary,
      primaryContainer: containerPair.container,
      onPrimaryContainer: containerPair.onContainer,
      onSecondaryContainer: onSec,
      surfaceTint: isAmoled ? Colors.transparent : resolvedPair.primary,
    );
  }

  static ({Color primary, Color onPrimary}) _resolveAccentPair({
    required Color rawSeed,
    required Color generatedPrimary,
    required Color generatedOnPrimary,
    required bool isDark,
    required bool isGrayscale,
    required List<Color> neutralSurfaces,
    required double minSurfaceRatio,
    required double minOnPrimaryRatio,
  }) {
    final candidates = <Color>[];
    final seen = <int>{};
    void addCandidate(Color c) {
      final q = Color.fromARGB(
        255,
        (c.r * 255.0).round().clamp(0, 255),
        (c.g * 255.0).round().clamp(0, 255),
        (c.b * 255.0).round().clamp(0, 255),
      );
      if (seen.add(q.toARGB32())) {
        candidates.add(q);
      }
    }

    // 1. Try faithful raw seed and generated candidate first
    addCandidate(rawSeed);
    addCandidate(generatedPrimary);

    // 2. Bounded HSL lightness ramp along the seed hue in direction away from surfaces
    final seedHsl = HSLColor.fromColor(rawSeed);
    final sat = isGrayscale ? 0.0 : seedHsl.saturation.clamp(0.15, 1.0);
    if (isDark) {
      for (var step = 0; step <= 24; step++) {
        final l =
            (seedHsl.lightness + (0.95 - seedHsl.lightness) * (step / 24.0))
                .clamp(0.55, 0.96);
        addCandidate(HSLColor.fromAHSL(1.0, seedHsl.hue, sat, l).toColor());
      }
      for (var step = 1; step <= 18; step++) {
        addCandidate(Color.lerp(generatedPrimary, Colors.white, step / 18.0)!);
      }
    } else {
      for (var step = 0; step <= 24; step++) {
        final l = (seedHsl.lightness * (1.0 - step / 24.0)).clamp(0.08, 0.55);
        addCandidate(HSLColor.fromAHSL(1.0, seedHsl.hue, sat, l).toColor());
      }
      for (var step = 1; step <= 18; step++) {
        addCandidate(
          Color.lerp(generatedPrimary, const Color(0xFF0A0D12), step / 18.0)!,
        );
      }
    }

    // 3. Guaranteed terminal extreme fallbacks
    addCandidate(isDark ? const Color(0xFFF3F6FA) : const Color(0xFF101820));

    for (final candidate in candidates) {
      if (LuciContrast.minContrast(candidate, neutralSurfaces) <
          minSurfaceRatio) {
        continue;
      }
      final onCand = _pickOnPrimary(
        candidate,
        preferred: generatedOnPrimary,
        isDark: isDark,
        minRatio: minOnPrimaryRatio,
      );
      if (LuciContrast.contrastRatio(onCand, candidate) >= minOnPrimaryRatio) {
        return (primary: candidate, onPrimary: onCand);
      }
    }

    final fallbackPrimary = isDark
        ? const Color(0xFFE5EDF5)
        : const Color(0xFF102030);
    return (
      primary: fallbackPrimary,
      onPrimary: LuciContrast.pickForeground(
        fallbackPrimary,
        minRatio: minOnPrimaryRatio,
      ),
    );
  }

  static Color _pickOnPrimary(
    Color bg, {
    required Color preferred,
    required bool isDark,
    required double minRatio,
  }) {
    final seedDarkTone = isDark ? const Color(0xFF0D1419) : Colors.white;
    return LuciContrast.pickForeground(
      bg,
      candidates: <Color>[preferred, seedDarkTone, Colors.white, Colors.black],
      minRatio: minRatio,
    );
  }

  static ({Color container, Color onContainer}) _resolvePrimaryContainerPair({
    required ColorScheme baseScheme,
    required Color seed,
    required Color resolvedPrimary,
    required bool isDark,
    required bool isAmoled,
    required bool highContrast,
    required bool isGrayscale,
  }) {
    final textTarget = highContrast ? 7.0 : 4.5;
    final neutralBase = isDark
        ? (isAmoled ? const Color(0xFF1D2024) : const Color(0xFF21262D))
        : const Color(0xFFEBF0F6);
    final tintTarget = isGrayscale
        ? (isDark ? const Color(0xFF3A414A) : const Color(0xFF6B7785))
        : (isDark ? resolvedPrimary : seed);

    final alphas = highContrast
        ? const <double>[0.16, 0.12, 0.08, 0.04, 0.0]
        : const <double>[0.28, 0.22, 0.17, 0.12, 0.08, 0.04, 0.0];

    for (final alpha in alphas) {
      final bg = Color.lerp(neutralBase, tintTarget, alpha)!;
      // Enforce bright/dark polarity invariant so Light stays light and Dark stays dark.
      final bgLum = LuciContrast.relativeLuminance(bg);
      if (isDark && bgLum > 0.22) continue;
      if (!isDark && bgLum < 0.55) continue;

      // Any remaining neutral foreground (onSurface & onSurfaceVariant) that may
      // render on top of primaryContainer (e.g. chips, banners) must pass >= 4.5:1.
      if (LuciContrast.contrastRatio(baseScheme.onSurface, bg) < 4.5 ||
          LuciContrast.contrastRatio(baseScheme.onSurfaceVariant, bg) < 4.5) {
        continue;
      }

      final seedFg = isDark
          ? Color.lerp(
              resolvedPrimary,
              Colors.white,
              highContrast ? 0.85 : 0.72,
            )!
          : Color.lerp(
              seed,
              const Color(0xFF0A1018),
              highContrast ? 0.88 : 0.72,
            )!;
      final fg = LuciContrast.pickForeground(
        bg,
        candidates: <Color>[
          seedFg,
          baseScheme.onSurface,
          Colors.black,
          Colors.white,
        ],
        minRatio: textTarget,
      );
      if (LuciContrast.contrastRatio(fg, bg) >= textTarget) {
        return (container: bg, onContainer: fg);
      }
    }

    final fg = LuciContrast.pickForeground(
      neutralBase,
      candidates: <Color>[baseScheme.onSurface],
      minRatio: textTarget,
    );
    return (container: neutralBase, onContainer: fg);
  }

  static ({
    Color error,
    Color onError,
    Color errorContainer,
    Color onErrorContainer,
  })
  _resolveErrorPair({
    required Color baseError,
    required Color baseOnError,
    required Color baseErrorContainer,
    required Color baseOnErrorContainer,
    required List<Color> neutralSurfaces,
    required bool isDark,
    required bool highContrast,
  }) {
    final textTarget = highContrast ? 7.0 : 4.5;
    var resolvedError = baseError;
    if (LuciContrast.minContrast(resolvedError, neutralSurfaces) < textTarget) {
      final fallback = isDark
          ? (highContrast ? const Color(0xFFFFD2CC) : const Color(0xFFFFB4AB))
          : (highContrast ? const Color(0xFF8C141B) : const Color(0xFFB4232B));
      resolvedError = fallback;
    }

    final onError = LuciContrast.pickForeground(
      resolvedError,
      candidates: <Color>[baseOnError],
      minRatio: highContrast ? 5.0 : 4.5,
    );

    final opaqueContainer = baseErrorContainer.a < 0.99
        ? (isDark ? const Color(0xFF4F171B) : const Color(0xFFFFE3E2))
        : baseErrorContainer;
    final onContainer = LuciContrast.pickForeground(
      opaqueContainer,
      candidates: <Color>[
        baseOnErrorContainer,
        isDark ? const Color(0xFFFFDAD6) : const Color(0xFF7A1D23),
      ],
      minRatio: textTarget,
    );

    return (
      error: resolvedError,
      onError: onError,
      errorContainer: opaqueContainer,
      onErrorContainer: onContainer,
    );
  }

  static Color _resolveControlOutline({
    required Color baseOutline,
    required List<Color> neutralSurfaces,
    required bool isDark,
    required bool isEnhancedPath,
    required bool highContrast,
  }) {
    if (!isEnhancedPath) {
      return baseOutline;
    }
    final target = highContrast ? 4.5 : 3.0;
    if (LuciContrast.minContrast(baseOutline, neutralSurfaces) >= target) {
      return baseOutline;
    }
    final goal = isDark ? const Color(0xFFEDF2F7) : const Color(0xFF1F2937);
    for (var step = 1; step <= 24; step++) {
      final blended = Color.lerp(baseOutline, goal, step / 24.0)!;
      if (LuciContrast.minContrast(blended, neutralSurfaces) >= target) {
        return blended;
      }
    }
    return isDark ? const Color(0xFFAAB6C4) : const Color(0xFF475569);
  }

  static Color _resolveSubtleBorder({
    required Color baseVariant,
    required Color scaffoldBg,
    required bool isDark,
    required bool isAmoled,
    required bool highContrast,
    required Color controlOutline,
  }) {
    if (highContrast) {
      return controlOutline;
    }
    if (isAmoled) {
      const amoledWall = Color(0xFF3A3F47);
      if (LuciContrast.contrastRatio(baseVariant, scaffoldBg) >= 1.8) {
        return baseVariant;
      }
      return amoledWall;
    }
    return baseVariant;
  }

  static ({
    LuciSemanticPair success,
    LuciSemanticPair warning,
    LuciSemanticPair info,
    LuciSemanticPair error,
  })
  _buildSemanticPairs({
    required bool isDark,
    required bool highContrast,
    required ColorScheme scheme,
    required List<Color> neutralSurfaces,
  }) {
    final textTarget = highContrast ? 7.0 : 4.5;

    final successBg = isDark
        ? const Color(0xFF0E2A1A)
        : const Color(0xFFDCFCE7);
    final successFg = LuciContrast.pickForeground(
      successBg,
      candidates: <Color>[
        isDark
            ? (highContrast ? const Color(0xFFBBF7D0) : const Color(0xFF86EFAC))
            : (highContrast
                  ? const Color(0xFF0A361B)
                  : const Color(0xFF14532D)),
      ],
      minRatio: textTarget,
    );
    final successAccent = _resolveDataColor(
      isDark: isDark,
      highContrast: highContrast,
      lightBase: const Color(0xFF157339),
      lightHighContrast: const Color(0xFF0B4D24),
      darkBase: const Color(0xFF4ADE80),
      darkHighContrast: const Color(0xFF86EFAC),
      surfaces: neutralSurfaces,
    );

    final warningBg = isDark
        ? const Color(0xFF3E2B0A)
        : const Color(0xFFFFF0CE);
    final warningFg = LuciContrast.pickForeground(
      warningBg,
      candidates: <Color>[
        isDark
            ? (highContrast ? const Color(0xFFFFEDC2) : const Color(0xFFFFE6AF))
            : (highContrast
                  ? const Color(0xFF422800)
                  : const Color(0xFF573700)),
      ],
      minRatio: textTarget,
    );
    final warningAccent = _resolveDataColor(
      isDark: isDark,
      highContrast: highContrast,
      lightBase: const Color(0xFF825400),
      lightHighContrast: const Color(0xFF573700),
      darkBase: const Color(0xFFFFCF76),
      darkHighContrast: const Color(0xFFFFE09E),
      surfaces: neutralSurfaces,
    );

    final infoBg = isDark ? const Color(0xFF0C2A36) : const Color(0xFFE0F2FE);
    final infoFg = LuciContrast.pickForeground(
      infoBg,
      candidates: <Color>[
        isDark
            ? (highContrast ? const Color(0xFFE0F2FE) : const Color(0xFFBAE6FD))
            : (highContrast
                  ? const Color(0xFF082F49)
                  : const Color(0xFF0C4A6E)),
      ],
      minRatio: textTarget,
    );
    final infoAccent = _resolveDataColor(
      isDark: isDark,
      highContrast: highContrast,
      lightBase: const Color(0xFF035F8C),
      lightHighContrast: const Color(0xFF083F5E),
      darkBase: const Color(0xFF38BDF8),
      darkHighContrast: const Color(0xFF7DD3FC),
      surfaces: neutralSurfaces,
    );

    final errorPair = LuciSemanticPair(
      background: scheme.errorContainer,
      foreground: scheme.onErrorContainer,
      border: scheme.error,
      accent: _resolveDataColor(
        isDark: isDark,
        highContrast: highContrast,
        lightBase: scheme.error,
        lightHighContrast: const Color(0xFF8C141B),
        darkBase: scheme.error,
        darkHighContrast: const Color(0xFFFFD2CC),
        surfaces: neutralSurfaces,
      ),
    );

    return (
      success: LuciSemanticPair(
        background: successBg,
        foreground: successFg,
        border: successAccent,
        accent: successAccent,
      ),
      warning: LuciSemanticPair(
        background: warningBg,
        foreground: warningFg,
        border: warningAccent,
        accent: warningAccent,
      ),
      info: LuciSemanticPair(
        background: infoBg,
        foreground: infoFg,
        border: infoAccent,
        accent: infoAccent,
      ),
      error: errorPair,
    );
  }

  static Color _resolveTextSelectionColor({
    required Color primary,
    required Color onSurface,
    required Color selectionContainer,
    required List<Color> neutralSurfaces,
    required bool highContrast,
  }) {
    final target = highContrast ? 7.0 : 4.5;
    const alphas = <double>[
      0.40,
      0.34,
      0.26,
      0.22,
      0.18,
      0.15,
      0.12,
      0.09,
      0.06,
      0.04,
    ];
    for (final alpha in alphas) {
      final candidate = primary.withValues(alpha: alpha);
      var passes = true;
      for (final surface in neutralSurfaces) {
        final effectiveBg = LuciContrast.compositeOver(candidate, surface);
        if (LuciContrast.contrastRatio(onSurface, effectiveBg) < target) {
          passes = false;
          break;
        }
      }
      if (passes) {
        return candidate;
      }
    }
    return selectionContainer.withValues(alpha: highContrast ? 0.45 : 0.65);
  }

  static Color _resolveDataColor({
    required bool isDark,
    required bool highContrast,
    required Color lightBase,
    required Color lightHighContrast,
    required Color darkBase,
    required Color darkHighContrast,
    required List<Color> surfaces,
  }) {
    final target = highContrast ? 7.0 : 4.5;
    final preferred = isDark
        ? (highContrast ? darkHighContrast : darkBase)
        : (highContrast ? lightHighContrast : lightBase);
    return _ensureAccentForeground(
      preferred,
      surfaces,
      isDark: isDark,
      minRatio: target,
    );
  }
}
