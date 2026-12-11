// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:collection';

import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:yet_another_luci_app/design/luci_theme_resolver.dart';
import 'package:yet_another_luci_app/models/app_appearance.dart';

export 'package:yet_another_luci_app/design/luci_theme_resolver.dart';
export 'package:yet_another_luci_app/models/app_appearance.dart';

/// Centralized theme provider for Yet Another LuCI App (YALA).
///
/// Supports YALA Amber (signature theme), Material You, and LuCI Bootstrap
/// across Light and Dark modes, custom accents, and AMOLED pitch-black surfaces.
class LuciTheme {
  LuciTheme._();

  static const PageTransitionsTheme _pageTransitionsTheme =
      PageTransitionsTheme(
        builders: {
          TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
        },
      );

  // YALA Amber (Warm terracotta / soft amber, eye-soothing brand signature)
  static const Color amberPrimaryLight = Color(0xFFC2410C);
  static const Color amberSecondaryLight = Color(0xFFB45309);
  static const Color amberPrimaryDark = Color(0xFFFB923C);
  static const Color amberSecondaryDark = Color(0xFFFBBF24);

  // Backward compatibility brand aliases
  static const Color orangePrimary = Color(0xFFF97316);
  static const Color orangeSecondary = Color(0xFFFB923C);

  // Classic Tertiary
  static const Color classicTertiary = Color(0xFFF59E0B);
  static const Color classicTertiaryLightContainer = Color(0xFFFEF3C7);
  static const Color classicTertiaryDarkContainer = Color(0xFF2C221A);

  // Soft Daylight Light Surfaces (Gentle paper off-white, zero glare)
  static const Color classicLightScaffold = Color(0xFFF8F9FA);
  static const Color classicLightSurface = Color(0xFFFFFFFF);
  static const Color classicLightSurfaceContainerLowest = Color(0xFFFFFFFF);
  static const Color classicLightSurfaceContainerLow = Color(0xFFF3F4F6);
  static const Color classicLightSurfaceContainer = Color(0xFFECEEF1);
  static const Color classicLightSurfaceContainerHigh = Color(0xFFE4E7EB);
  static const Color classicLightSurfaceContainerHighest = Color(0xFFDCDFE4);
  static const Color classicLightOutline = Color(0xFFB0B5BF);
  static const Color classicLightOutlineVariant = Color(0xFFE2E4E8);
  static const Color classicLightOnSurface = Color(0xFF111827);
  static const Color classicLightOnSurfaceVariant = Color(0xFF4B5563);

  // Neutral Charcoal Dark Surfaces (Calming, velvety, zero blue-light eye strain)
  static const Color classicDarkScaffold = Color(0xFF111318);
  static const Color classicDarkSurface = Color(0xFF181A20);
  static const Color classicDarkSurfaceContainerLowest = Color(0xFF0E1014);
  static const Color classicDarkSurfaceContainerLow = Color(0xFF14161B);
  static const Color classicDarkSurfaceContainer = Color(0xFF1E2128);
  static const Color classicDarkSurfaceContainerHigh = Color(0xFF252932);
  static const Color classicDarkSurfaceContainerHighest = Color(0xFF2C313B);
  static const Color classicDarkOutline = Color(0xFF3E4450);
  static const Color classicDarkOutlineVariant = Color(0xFF292D37);
  static const Color classicDarkOnSurface = Color(0xFFE5E7EB);
  static const Color classicDarkOnSurfaceVariant = Color(0xFF9CA3AF);

  // Modern naming aliases
  static const Color neutralLightScaffold = classicLightScaffold;
  static const Color neutralLightSurface = classicLightSurface;
  static const Color neutralDarkScaffold = classicDarkScaffold;
  static const Color neutralDarkSurface = classicDarkSurface;

  /// Fallback dynamic palette for platforms or test environments where
  /// wallpaper color extraction is unavailable.
  static final ColorScheme fallbackDynamicLight = ColorScheme.fromSeed(
    seedColor: const Color(0xFF3B82F6),
    brightness: Brightness.light,
  );

  /// Fallback dynamic dark palette for platforms or test environments where
  /// wallpaper color extraction is unavailable.
  static final ColorScheme fallbackDynamicDark = ColorScheme.fromSeed(
    seedColor: const Color(0xFF3B82F6),
    brightness: Brightness.dark,
  );

  static ColorScheme _buildPaletteColorScheme(
    Brightness brightness,
    AppThemePalette palette,
  ) {
    final isDark = brightness == Brightness.dark;

    if (palette == AppThemePalette.dynamicTheme) {
      return isDark ? fallbackDynamicDark : fallbackDynamicLight;
    }

    if (isDark) {
      return ColorScheme.dark(
        primary: amberPrimaryDark,
        onPrimary: const Color(0xFF1E1B18),
        primaryContainer: const Color(0xFF431407),
        onPrimaryContainer: const Color(0xFFFED7AA),
        secondary: amberSecondaryDark,
        onSecondary: const Color(0xFF1E1B18),
        secondaryContainer: const Color(0xFF451A03),
        onSecondaryContainer: const Color(0xFFFDE68A),
        tertiary: amberSecondaryDark,
        onTertiary: const Color(0xFF1E1B18),
        tertiaryContainer: const Color(0xFF451A03),
        onTertiaryContainer: const Color(0xFFFDE68A),
        error: const Color(0xFFF87171),
        onError: const Color(0xFF450A0A),
        errorContainer: const Color(0xFF7F1D1D).withValues(alpha: 0.3),
        onErrorContainer: const Color(0xFFFECACA),
        surface: classicDarkSurface,
        onSurface: classicDarkOnSurface,
        surfaceContainerLowest: classicDarkSurfaceContainerLowest,
        surfaceContainerLow: classicDarkSurfaceContainerLow,
        surfaceContainer: classicDarkSurfaceContainer,
        surfaceContainerHigh: classicDarkSurfaceContainerHigh,
        surfaceContainerHighest: classicDarkSurfaceContainerHighest,
        onSurfaceVariant: classicDarkOnSurfaceVariant,
        outline: classicDarkOutline,
        outlineVariant: classicDarkOutlineVariant,
        inverseSurface: const Color(0xFFF8FAFC),
        onInverseSurface: const Color(0xFF0F172A),
        inversePrimary: amberPrimaryDark,
      );
    } else {
      return const ColorScheme.light(
        primary: amberPrimaryLight,
        onPrimary: Colors.white,
        primaryContainer: Color(0xFFFFEDD5),
        onPrimaryContainer: Color(0xFF7C2D12),
        secondary: amberSecondaryLight,
        onSecondary: Colors.white,
        secondaryContainer: Color(0xFFFEF3C7),
        onSecondaryContainer: Color(0xFF78350F),
        tertiary: amberSecondaryLight,
        onTertiary: Colors.white,
        tertiaryContainer: Color(0xFFFEF3C7),
        onTertiaryContainer: Color(0xFF78350F),
        error: Color(0xFFDC2626),
        onError: Colors.white,
        errorContainer: Color(0xFFFEE2E2),
        onErrorContainer: Color(0xFF991B1B),
        surface: classicLightSurface,
        onSurface: classicLightOnSurface,
        surfaceContainerLowest: classicLightSurfaceContainerLowest,
        surfaceContainerLow: classicLightSurfaceContainerLow,
        surfaceContainer: classicLightSurfaceContainer,
        surfaceContainerHigh: classicLightSurfaceContainerHigh,
        surfaceContainerHighest: classicLightSurfaceContainerHighest,
        onSurfaceVariant: classicLightOnSurfaceVariant,
        outline: classicLightOutline,
        outlineVariant: classicLightOutlineVariant,
        inverseSurface: Color(0xFF1E293B),
        onInverseSurface: Color(0xFFF8FAFC),
        inversePrimary: amberPrimaryLight,
      );
    }
  }

  static const List<String> _uiFallbacks = [
    'Noto Sans',
    'Roboto',
    'Arial',
    'sans-serif',
  ];

  static TextTheme? _cachedLightTextTheme;
  static TextTheme? _cachedDarkTextTheme;

  static const int _maxThemeCacheEntries = 12;
  static final LinkedHashMap<_ThemeCacheKey, ThemeData> _themeCache =
      LinkedHashMap<_ThemeCacheKey, ThemeData>();

  @visibleForTesting
  static int get debugThemeCacheLength => _themeCache.length;

  @visibleForTesting
  static void clearThemeCacheForTesting() {
    _themeCache.clear();
  }

  /// Resolves a [LuciAppearanceTokens] instance from [context], building one
  /// on demand if rendered inside a generic Flutter [Theme] without [LuciTheme].
  static LuciAppearanceTokens tokensOf(BuildContext context) {
    final theme = Theme.of(context);
    final ext = theme.extension<LuciAppearanceTokens>();
    if (ext != null) return ext;
    final brightness = theme.brightness;
    final fallback = resolveTheme(
      brightness: brightness,
      palette: AppThemePalette.amber,
    );
    return fallback.extension<LuciAppearanceTokens>()!;
  }

  /// Computes a full edge-to-edge [SystemUiOverlayStyle] from actual rendered
  /// top and bottom background colors so status and navigation icons maintain
  /// strong legibility across light, dark, AMOLED, and forced-theme routes.
  static SystemUiOverlayStyle overlayStyleForBackground({
    required Color topBackground,
    Color? bottomBackground,
    Color scaffoldFallback = Colors.black,
  }) {
    final effectiveTop = topBackground.a < 0.99
        ? LuciContrast.compositeOver(topBackground, scaffoldFallback)
        : topBackground;
    final rawBottom = bottomBackground ?? effectiveTop;
    final effectiveBottom = rawBottom.a < 0.99
        ? LuciContrast.compositeOver(rawBottom, scaffoldFallback)
        : rawBottom;
    final topIsDark =
        ThemeData.estimateBrightnessForColor(effectiveTop) == Brightness.dark;
    final bottomIsDark =
        ThemeData.estimateBrightnessForColor(effectiveBottom) ==
        Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: topIsDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: topIsDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: bottomIsDark
          ? Brightness.light
          : Brightness.dark,
      systemNavigationBarContrastEnforced: false,
    );
  }

  /// Applies verified >= 3.0:1 opaque control outlines for new settings/picker
  /// routes even when rendering legacy Amber/Material You defaults.
  static ThemeData withVerifiedControlOutlines(ThemeData base) {
    final tokens = base.extension<LuciAppearanceTokens>();
    if (tokens != null && tokens.isEnhancedPath) {
      return base;
    }
    final isDark = base.brightness == Brightness.dark;
    final cs = base.colorScheme;
    final goal = isDark ? const Color(0xFFE5E7EB) : const Color(0xFF374151);
    var verified = cs.outline;
    final surfaces = <Color>[
      base.scaffoldBackgroundColor,
      cs.surface,
      cs.surfaceContainerLow,
      cs.surfaceContainerHigh,
      cs.surfaceContainerHighest,
    ];
    if (LuciContrast.minContrast(verified, surfaces) < 3.1) {
      for (var step = 1; step <= 24; step++) {
        final cand = Color.lerp(cs.outline, goal, step / 24.0)!;
        if (LuciContrast.minContrast(cand, surfaces) >= 3.1) {
          verified = cand;
          break;
        }
      }
    }
    return base.copyWith(
      colorScheme: cs.copyWith(outline: verified),
      switchTheme: base.switchTheme.copyWith(
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return Colors.transparent;
          if (states.contains(WidgetState.disabled)) {
            return cs.onSurface.withValues(alpha: 0.12);
          }
          return verified;
        }),
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return cs.onSurface.withValues(alpha: 0.38);
          }
          if (states.contains(WidgetState.selected)) return cs.onPrimary;
          return verified;
        }),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return cs.onSurface.withValues(alpha: 0.38);
          }
          if (states.contains(WidgetState.selected)) return cs.primary;
          return verified;
        }),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: base.segmentedButtonTheme.style?.copyWith(
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return BorderSide(color: cs.primary, width: 2.0);
            }
            return BorderSide(color: verified);
          }),
        ),
      ),
      inputDecorationTheme: base.inputDecorationTheme.copyWith(
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: verified),
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: verified),
        ),
      ),
    );
  }

  static TextStyle _uiStyle({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
  }) => TextStyle(
    fontFamily: 'Geist',
    fontFamilyFallback: _uiFallbacks,
    fontSize: fontSize,
    fontWeight: fontWeight,
    color: color,
  );

  /// Helper to build Geist TextTheme with robust international font fallbacks
  /// (Devanagari, Bengali, Cyrillic, Chinese, Arabic, and system glyphs)
  /// so non-Latin scripts never render as missing-glyph boxes.
  static TextTheme _buildGeistTextTheme(Brightness brightness) {
    if (brightness == Brightness.dark && _cachedDarkTextTheme != null) {
      return _cachedDarkTextTheme!;
    }
    if (brightness == Brightness.light && _cachedLightTextTheme != null) {
      return _cachedLightTextTheme!;
    }
    final built = ThemeData(
      brightness: brightness,
    ).textTheme.apply(fontFamily: 'Geist', fontFamilyFallback: _uiFallbacks);
    if (brightness == Brightness.dark) {
      _cachedDarkTextTheme = built;
    } else {
      _cachedLightTextTheme = built;
    }
    return built;
  }

  static ThemeData _getOrBuildCachedTheme({
    required Brightness brightness,
    ColorScheme? dynamicColorScheme,
    required AppThemePalette palette,
    Color? customAccentSeed,
    required bool amoledPitchBlack,
    required bool highContrast,
  }) {
    // Fixed palettes ignore dynamicColorScheme and customAccentSeed; Light mode ignores AMOLED.
    final effectiveDynamic = palette == AppThemePalette.dynamicTheme
        ? dynamicColorScheme
        : null;
    final effectiveCustomSeed = palette == AppThemePalette.dynamicTheme
        ? customAccentSeed
        : null;
    final effectiveAmoled = brightness == Brightness.dark && amoledPitchBlack;

    final key = _ThemeCacheKey(
      brightness: brightness,
      palette: palette,
      dynamicColorScheme: effectiveDynamic,
      customAccentArgb: effectiveCustomSeed?.toARGB32(),
      amoledPitchBlack: effectiveAmoled,
      highContrast: highContrast,
    );

    final hit = _themeCache.remove(key);
    if (hit != null) {
      _themeCache[key] = hit;
      return hit;
    }

    final built = _buildTheme(
      brightness: brightness,
      dynamicColorScheme: effectiveDynamic,
      palette: palette,
      customAccentSeed: effectiveCustomSeed,
      amoledPitchBlack: effectiveAmoled,
      highContrast: highContrast,
    );
    _themeCache[key] = built;
    if (_themeCache.length > _maxThemeCacheEntries) {
      _themeCache.remove(_themeCache.keys.first);
    }
    return built;
  }

  /// Resolves an uncached [ThemeData] directly — intended for editor previews
  /// so interactive drag updates never churn the global app theme cache.
  static ThemeData resolveTheme({
    required Brightness brightness,
    ColorScheme? dynamicColorScheme,
    AppThemePalette palette = AppThemePalette.amber,
    Color? customAccentSeed,
    bool amoledPitchBlack = false,
    bool highContrast = false,
  }) {
    final effectiveDynamic = palette == AppThemePalette.dynamicTheme
        ? dynamicColorScheme
        : null;
    final effectiveCustomSeed = palette == AppThemePalette.dynamicTheme
        ? customAccentSeed
        : null;
    final effectiveAmoled = brightness == Brightness.dark && amoledPitchBlack;
    return _buildTheme(
      brightness: brightness,
      dynamicColorScheme: effectiveDynamic,
      palette: palette,
      customAccentSeed: effectiveCustomSeed,
      amoledPitchBlack: effectiveAmoled,
      highContrast: highContrast,
    );
  }

  /// Builds the light [ThemeData] from the bounded app theme cache.
  static ThemeData buildLightTheme({
    ColorScheme? dynamicColorScheme,
    AppThemePalette palette = AppThemePalette.amber,
    Color? customAccentSeed,
    bool amoledPitchBlack = false,
    bool highContrast = false,
  }) {
    return _getOrBuildCachedTheme(
      brightness: Brightness.light,
      dynamicColorScheme: dynamicColorScheme,
      palette: palette,
      customAccentSeed: customAccentSeed,
      amoledPitchBlack: amoledPitchBlack,
      highContrast: highContrast,
    );
  }

  /// Builds the dark [ThemeData] from the bounded app theme cache.
  static ThemeData buildDarkTheme({
    ColorScheme? dynamicColorScheme,
    AppThemePalette palette = AppThemePalette.amber,
    Color? customAccentSeed,
    bool amoledPitchBlack = false,
    bool highContrast = false,
  }) {
    return _getOrBuildCachedTheme(
      brightness: Brightness.dark,
      dynamicColorScheme: dynamicColorScheme,
      palette: palette,
      customAccentSeed: customAccentSeed,
      amoledPitchBlack: amoledPitchBlack,
      highContrast: highContrast,
    );
  }

  static ThemeData _buildTheme({
    required Brightness brightness,
    ColorScheme? dynamicColorScheme,
    required AppThemePalette palette,
    Color? customAccentSeed,
    bool amoledPitchBlack = false,
    bool highContrast = false,
  }) {
    final isDark = brightness == Brightness.dark;
    final resolved = LuciAppearanceResolver.resolve(
      brightness: brightness,
      palette: palette,
      amberLightScheme: _buildPaletteColorScheme(
        Brightness.light,
        AppThemePalette.amber,
      ),
      amberDarkScheme: _buildPaletteColorScheme(
        Brightness.dark,
        AppThemePalette.amber,
      ),
      fallbackDynamicLight: fallbackDynamicLight,
      fallbackDynamicDark: fallbackDynamicDark,
      classicLightScaffold: classicLightScaffold,
      classicDarkScaffold: classicDarkScaffold,
      dynamicColorScheme: dynamicColorScheme,
      customAccentSeed: customAccentSeed,
      amoledPitchBlack: amoledPitchBlack,
      highContrast: highContrast,
    );

    final colorScheme = resolved.colorScheme;
    final tokens = resolved.tokens;
    final useClassic = resolved.useLegacyClassicSurfaces;
    final scaffoldBg = resolved.scaffoldBackgroundColor;
    final isAmoled = tokens.isAmoled;
    final isEnhanced = tokens.isEnhancedPath;

    final cardColor = useClassic
        ? (isDark ? classicDarkSurface : classicLightSurface)
        : (isAmoled
              ? colorScheme.surfaceContainer
              : (palette == AppThemePalette.openWrtMainline && !isDark
                    ? colorScheme.surface
                    : (isDark
                          ? colorScheme.surfaceContainer
                          : colorScheme.surface)));

    final navBarBg = useClassic
        ? (isDark ? classicDarkSurface : classicLightSurface)
        : (isAmoled
              ? colorScheme.surfaceContainerLow
              : colorScheme.surfaceContainer);

    final navRailBg = useClassic
        ? (isDark ? classicDarkScaffold : classicLightScaffold)
        : (isAmoled ? colorScheme.surface : colorScheme.surfaceContainerLowest);

    final navDrawerBg = useClassic
        ? (isDark ? classicDarkSurface : classicLightSurface)
        : (isAmoled
              ? colorScheme.surfaceContainer
              : colorScheme.surfaceContainerLow);

    final inputFillColor = useClassic
        ? (isDark
              ? classicDarkSurfaceContainerLow
              : classicLightSurfaceContainerLow)
        : colorScheme.surfaceContainerLow;

    final bottomSheetBg = isAmoled
        ? colorScheme.surfaceContainer
        : (useClassic
              ? (isDark ? classicDarkSurface : classicLightSurface)
              : (isDark
                    ? colorScheme.surfaceContainer
                    : colorScheme.surfaceContainerLow));

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      canvasColor: colorScheme.surfaceContainerHigh,
      textTheme: _buildGeistTextTheme(brightness),
      scaffoldBackgroundColor: scaffoldBg,
      extensions: <ThemeExtension<dynamic>>[tokens],
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: colorScheme.primary,
        selectionColor: tokens.textSelectionColor,
        selectionHandleColor: colorScheme.primary,
      ),
      focusColor: colorScheme.primary.withValues(alpha: 0.14),
      highlightColor: Colors.transparent,
      hoverColor: Colors.transparent,
      expansionTileTheme: const ExpansionTileThemeData(
        shape: Border(),
        collapsedShape: Border(),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: isAmoled ? colorScheme.surface : Colors.transparent,
        surfaceTintColor: isAmoled ? Colors.transparent : null,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        systemOverlayStyle: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
          statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
          systemNavigationBarColor: Colors.transparent,
          systemNavigationBarIconBrightness: isDark
              ? Brightness.light
              : Brightness.dark,
          systemNavigationBarContrastEnforced: false,
        ),
        titleTextStyle: _uiStyle(
          fontSize: 20,
          fontWeight: FontWeight.bold,
          color: colorScheme.onSurface,
        ),
      ),
      cardTheme: CardThemeData(
        elevation: isAmoled ? 0 : (isDark ? 2 : 1),
        surfaceTintColor: isEnhanced ? Colors.transparent : null,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: isEnhanced
                ? tokens.subtleBorder
                : colorScheme.outlineVariant.withValues(
                    alpha: isDark ? 0.4 : 0.5,
                  ),
            width: highContrast ? 1.5 : 1.0,
          ),
        ),
        color: cardColor,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return colorScheme.onSurface.withValues(alpha: 0.38);
          }
          if (states.contains(WidgetState.selected)) {
            return colorScheme.onPrimary;
          }
          return isEnhanced ? tokens.controlOutline : colorScheme.outline;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return states.contains(WidgetState.selected)
                ? colorScheme.onSurface.withValues(alpha: 0.12)
                : colorScheme.surfaceContainerHighest.withValues(alpha: 0.12);
          }
          if (states.contains(WidgetState.selected)) {
            return colorScheme.primary;
          }
          return colorScheme.surfaceContainerHighest;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return Colors.transparent;
          }
          if (states.contains(WidgetState.disabled)) {
            return colorScheme.onSurface.withValues(alpha: 0.12);
          }
          if (isEnhanced) {
            return tokens.controlOutline;
          }
          return colorScheme.outline.withValues(alpha: 0.5);
        }),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return colorScheme.onSurface.withValues(alpha: 0.38);
          }
          if (states.contains(WidgetState.selected)) {
            return colorScheme.primary;
          }
          return isEnhanced ? tokens.controlOutline : colorScheme.outline;
        }),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) {
            return colorScheme.onSurface.withValues(alpha: 0.38);
          }
          if (states.contains(WidgetState.selected)) {
            return colorScheme.primary;
          }
          return Colors.transparent;
        }),
        checkColor: WidgetStatePropertyAll(colorScheme.onPrimary),
        side: BorderSide(
          color: isEnhanced ? tokens.controlOutline : colorScheme.outline,
          width: highContrast ? 2.0 : 1.75,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: colorScheme.surfaceContainerHigh,
        selectedColor: colorScheme.primaryContainer,
        secondarySelectedColor: colorScheme.primaryContainer,
        labelStyle: TextStyle(color: colorScheme.onSurface),
        secondaryLabelStyle: TextStyle(color: colorScheme.onPrimaryContainer),
        checkmarkColor: colorScheme.onPrimaryContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        side: BorderSide(
          color: isEnhanced
              ? tokens.controlOutline
              : colorScheme.outlineVariant.withValues(alpha: 0.3),
          width: highContrast ? 1.4 : 1.0,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: navBarBg,
        surfaceTintColor: isAmoled ? Colors.transparent : null,
        indicatorColor: colorScheme.primaryContainer,
        iconTheme: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return IconThemeData(color: colorScheme.onPrimaryContainer);
          }
          return IconThemeData(color: colorScheme.onSurfaceVariant);
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return _uiStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: tokens.accentForeground,
            );
          }
          return _uiStyle(
            fontSize: 11,
            fontWeight: FontWeight.normal,
            color: colorScheme.onSurfaceVariant,
          );
        }),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: navRailBg,
        indicatorColor: tokens.selectionContainer,
        selectedIconTheme: IconThemeData(color: tokens.onSelectionContainer),
        unselectedIconTheme: IconThemeData(color: colorScheme.onSurfaceVariant),
        selectedLabelTextStyle: _uiStyle(
          color: tokens.accentForeground,
          fontWeight: FontWeight.bold,
          fontSize: 12,
        ),
        unselectedLabelTextStyle: _uiStyle(
          color: colorScheme.onSurfaceVariant,
          fontSize: 12,
        ),
      ),
      navigationDrawerTheme: NavigationDrawerThemeData(
        backgroundColor: navDrawerBg,
        surfaceTintColor: isAmoled ? Colors.transparent : null,
        indicatorColor: tokens.selectionContainer,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: inputFillColor,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: isEnhanced
                ? tokens.controlOutline
                : colorScheme.outlineVariant.withValues(alpha: 0.5),
            width: highContrast ? 1.5 : 1.0,
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: isEnhanced
                ? tokens.controlOutline
                : colorScheme.outlineVariant.withValues(alpha: 0.5),
            width: highContrast ? 1.5 : 1.0,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: colorScheme.primary,
            width: highContrast ? 2.2 : 1.8,
          ),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: colorScheme.error,
            width: highContrast ? 2.0 : 1.5,
          ),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: colorScheme.error,
            width: highContrast ? 2.4 : 2.0,
          ),
        ),
        hintStyle: TextStyle(color: tokens.supportingHintText, fontSize: 14),
        labelStyle: TextStyle(
          color: colorScheme.onSurfaceVariant,
          fontSize: 14,
        ),
        prefixIconColor: colorScheme.onSurfaceVariant,
        suffixIconColor: colorScheme.onSurfaceVariant,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          elevation: isAmoled ? 0 : 1,
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          textStyle: _uiStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          textStyle: _uiStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: const StadiumBorder(),
          side: BorderSide(
            color: isEnhanced
                ? tokens.controlOutline
                : colorScheme.outlineVariant,
            width: highContrast ? 1.5 : 1.0,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          textStyle: _uiStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        backgroundColor: colorScheme.primaryContainer,
        foregroundColor: colorScheme.onPrimaryContainer,
        elevation: isAmoled ? 0 : 3,
        focusElevation: isAmoled ? 0 : 3,
        hoverElevation: isAmoled ? 0 : 4,
        highlightElevation: isAmoled ? 0 : 6,
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          textStyle: _uiStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: colorScheme.onSurfaceVariant,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: isEnhanced
            ? (highContrast
                  ? tokens.controlOutline
                  : colorScheme.outlineVariant.withValues(
                      alpha: isAmoled ? 0.85 : 0.45,
                    ))
            : colorScheme.outlineVariant.withValues(alpha: 0.3),
        thickness: 1.0,
        space: 1.0,
      ),
      tabBarTheme: TabBarThemeData(
        indicatorColor: tokens.accentForeground,
        labelColor: tokens.accentForeground,
        unselectedLabelColor: colorScheme.onSurfaceVariant,
        dividerColor: Colors.transparent,
        labelStyle: _uiStyle(fontWeight: FontWeight.bold, fontSize: 14),
        unselectedLabelStyle: _uiStyle(
          fontWeight: FontWeight.normal,
          fontSize: 14,
        ),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: colorScheme.onSurfaceVariant,
        textColor: colorScheme.onSurface,
        titleTextStyle: _uiStyle(
          fontWeight: FontWeight.w600,
          fontSize: 15,
          color: colorScheme.onSurface,
        ),
        subtitleTextStyle: _uiStyle(
          fontSize: 12,
          color: colorScheme.onSurfaceVariant,
        ),
      ),
      badgeTheme: BadgeThemeData(
        backgroundColor: colorScheme.error,
        textColor: colorScheme.onError,
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: colorScheme.inverseSurface,
          borderRadius: BorderRadius.circular(8),
        ),
        textStyle: TextStyle(color: colorScheme.onInverseSurface, fontSize: 12),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: colorScheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        elevation: isAmoled ? 0 : 3,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: isAmoled || highContrast
              ? BorderSide(
                  color: highContrast
                      ? tokens.controlOutline
                      : tokens.subtleBorder,
                  width: highContrast ? 1.5 : 1.0,
                )
              : BorderSide.none,
        ),
        textStyle: _uiStyle(fontSize: 14, color: colorScheme.onSurface),
      ),
      dropdownMenuTheme: DropdownMenuThemeData(
        menuStyle: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(
            colorScheme.surfaceContainerHigh,
          ),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          side: isAmoled || highContrast
              ? WidgetStatePropertyAll(
                  BorderSide(
                    color: highContrast
                        ? tokens.controlOutline
                        : tokens.subtleBorder,
                    width: highContrast ? 1.5 : 1.0,
                  ),
                )
              : null,
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
          elevation: WidgetStatePropertyAll(isAmoled ? 0 : 4),
        ),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(
            colorScheme.surfaceContainerHigh,
          ),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          side: isAmoled || highContrast
              ? WidgetStatePropertyAll(
                  BorderSide(
                    color: highContrast
                        ? tokens.controlOutline
                        : tokens.subtleBorder,
                    width: highContrast ? 1.5 : 1.0,
                  ),
                )
              : null,
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: colorScheme.inverseSurface,
        contentTextStyle: TextStyle(color: colorScheme.onInverseSurface),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        behavior: SnackBarBehavior.floating,
      ),
      searchBarTheme: SearchBarThemeData(
        elevation: const WidgetStatePropertyAll(0),
        backgroundColor: WidgetStatePropertyAll(
          isAmoled || highContrast
              ? colorScheme.surfaceContainerHigh
              : colorScheme.surfaceContainerHighest.withValues(alpha: 0.65),
        ),
        side: isEnhanced
            ? WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.focused)) {
                  return BorderSide(color: colorScheme.primary, width: 1.8);
                }
                return BorderSide(
                  color: tokens.controlOutline,
                  width: highContrast ? 1.5 : 1.0,
                );
              })
            : null,
        hintStyle: WidgetStatePropertyAll(
          TextStyle(fontSize: 13, color: tokens.supportingHintText),
        ),
        textStyle: WidgetStatePropertyAll(
          TextStyle(fontSize: 13, color: colorScheme.onSurface),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return tokens.selectionContainer;
            }
            return isAmoled
                ? colorScheme.surfaceContainer
                : colorScheme.surfaceContainerLow;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return tokens.onSelectionContainer;
            }
            return isEnhanced
                ? colorScheme.onSurface
                : colorScheme.onSurfaceVariant;
          }),
          iconColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return tokens.onSelectionContainer;
            }
            return isEnhanced
                ? colorScheme.onSurface
                : colorScheme.onSurfaceVariant;
          }),
          side: isEnhanced
              ? WidgetStateProperty.resolveWith((states) {
                  if (states.contains(WidgetState.disabled)) {
                    return BorderSide(
                      color: colorScheme.onSurface.withValues(alpha: 0.24),
                    );
                  }
                  if (states.contains(WidgetState.focused)) {
                    return BorderSide(color: colorScheme.primary, width: 2.0);
                  }
                  return BorderSide(
                    color: tokens.controlOutline,
                    width: highContrast ? 1.5 : 1.0,
                  );
                })
              : WidgetStatePropertyAll(
                  BorderSide(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
        ),
      ),
      splashFactory: InkRipple.splashFactory,
      pageTransitionsTheme: _pageTransitionsTheme,
      dialogTheme: DialogThemeData(
        backgroundColor: colorScheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        elevation: isAmoled ? 0 : 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(28),
          side: isAmoled || highContrast
              ? BorderSide(
                  color: highContrast
                      ? tokens.controlOutline
                      : tokens.subtleBorder,
                  width: highContrast ? 1.5 : 1.0,
                )
              : BorderSide.none,
        ),
        titleTextStyle: _uiStyle(
          fontSize: 18,
          fontWeight: FontWeight.bold,
          color: colorScheme.onSurface,
        ),
        contentTextStyle: _uiStyle(
          fontSize: 14,
          color: colorScheme.onSurfaceVariant,
        ),
        actionsPadding: const EdgeInsets.symmetric(
          horizontal: 24,
          vertical: 16,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: bottomSheetBg,
        surfaceTintColor: Colors.transparent,
        elevation: isAmoled ? 0 : 1,
        showDragHandle: true,
        dragHandleColor: isEnhanced
            ? tokens.controlOutline
            : colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
        dragHandleSize: const Size(32, 4),
        constraints: const BoxConstraints(maxWidth: 640),
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          side: isAmoled || highContrast
              ? BorderSide(
                  color: highContrast
                      ? tokens.controlOutline
                      : tokens.subtleBorder,
                  width: highContrast ? 1.5 : 1.0,
                )
              : BorderSide.none,
        ),
      ),
    );
  }
}

@immutable
class _ThemeCacheKey {
  final Brightness brightness;
  final AppThemePalette palette;
  final ColorScheme? dynamicColorScheme;
  final int? customAccentArgb;
  final bool amoledPitchBlack;
  final bool highContrast;

  const _ThemeCacheKey({
    required this.brightness,
    required this.palette,
    required this.dynamicColorScheme,
    required this.customAccentArgb,
    required this.amoledPitchBlack,
    required this.highContrast,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _ThemeCacheKey &&
          other.brightness == brightness &&
          other.palette == palette &&
          other.dynamicColorScheme == dynamicColorScheme &&
          other.customAccentArgb == customAccentArgb &&
          other.amoledPitchBlack == amoledPitchBlack &&
          other.highContrast == highContrast;

  @override
  int get hashCode => Object.hash(
    brightness,
    palette,
    dynamicColorScheme,
    customAccentArgb,
    amoledPitchBlack,
    highContrast,
  );
}
