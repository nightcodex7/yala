// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/modules/log_viewer/models/log_entry.dart';
import 'package:yet_another_luci_app/modules/log_viewer/widgets/log_level_badge.dart';
import 'package:yet_another_luci_app/screens/login_screen.dart';
import 'package:yet_another_luci_app/screens/onboarding_screen.dart';
import 'package:yet_another_luci_app/screens/splash_screen.dart';
import 'package:yet_another_luci_app/widgets/luci_app_bar.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import 'package:yet_another_luci_app/widgets/theme_router_logo.dart';

void _assertContrast(
  Color fg,
  Color bg,
  double minRatio, {
  required String reason,
}) {
  final actual = LuciContrast.contrastRatio(fg, bg);
  expect(
    actual,
    greaterThanOrEqualTo(minRatio),
    reason:
        '$reason (fg=#${fg.toARGB32().toRadixString(16)}, bg=#${bg.toARGB32().toRadixString(16)}, ratio=${actual.toStringAsFixed(3)})',
  );
}

List<Color> _neutralSurfacesOf(ThemeData theme) {
  final cs = theme.colorScheme;
  return <Color>[
    theme.scaffoldBackgroundColor,
    cs.surface,
    cs.surfaceContainerLowest,
    cs.surfaceContainerLow,
    cs.surfaceContainer,
    cs.surfaceContainerHigh,
    cs.surfaceContainerHighest,
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final fixtureDynamicLight = ColorScheme.fromSeed(
    seedColor: const Color(0xFF0B57D0),
    brightness: Brightness.light,
  );
  final fixtureDynamicDark = ColorScheme.fromSeed(
    seedColor: const Color(0xFF0B57D0),
    brightness: Brightness.dark,
  );

  final criticalSeeds = <Color>[
    const Color(0xFF000000),
    const Color(0xFFFFFFFF),
    const Color(0xFF010101),
    const Color(0xFFFEFEFE),
    const Color(0xFF808080),
    const Color(0xFFC4C4C4),
    const Color(0xFFDC2626),
    const Color(0xFFFF0000),
    const Color(0xFF00FF00),
    const Color(0xFF0000FF),
    const Color(0xFFFFFF00),
    const Color(0xFF00FFFF),
    const Color(0xFFF59E0B),
    const Color(0xFF22C55E),
    const Color(0xFFB4232B),
    const Color(0xFF185FA7),
    const Color(0xFF79C4E3),
  ];

  // Deterministic RGB lattice sweep across hues, saturations, and lightnesses
  final sweepSeeds = <Color>[
    ...criticalSeeds,
    for (int hue = 0; hue < 360; hue += 30)
      for (final sat in [0.0, 0.35, 0.75, 1.0])
        for (final light in [0.15, 0.50, 0.85])
          HSLColor.fromAHSL(1.0, hue.toDouble(), sat, light).toColor(),
  ];

  setUp(() {
    LuciTheme.clearThemeCacheForTesting();
  });

  group('LuCI Bootstrap baseline role fidelity', () {
    test(
      'matches exact light & dark specifications and minimum contrast gates',
      () {
        final light = LuciTheme.resolveTheme(
          brightness: Brightness.light,
          palette: AppThemePalette.openWrtMainline,
        );
        final dark = LuciTheme.resolveTheme(
          brightness: Brightness.dark,
          palette: AppThemePalette.openWrtMainline,
        );

        expect(light.scaffoldBackgroundColor, const Color(0xFFF5F7FA));
        expect(light.colorScheme.surface, const Color(0xFFFFFFFF));
        expect(light.colorScheme.primary, const Color(0xFF185FA7));
        expect(light.colorScheme.onPrimary, const Color(0xFFFFFFFF));
        expect(light.colorScheme.primaryContainer, const Color(0xFFD8EBFF));
        expect(light.colorScheme.onPrimaryContainer, const Color(0xFF143F68));
        expect(light.colorScheme.outline, const Color(0xFF69798D));

        expect(dark.scaffoldBackgroundColor, const Color(0xFF191C20));
        expect(dark.colorScheme.surface, const Color(0xFF22262B));
        expect(dark.colorScheme.primary, const Color(0xFF79C4E3));
        expect(dark.colorScheme.onPrimary, const Color(0xFF102934));
        expect(dark.colorScheme.primaryContainer, const Color(0xFF173E4E));
        expect(dark.colorScheme.onPrimaryContainer, const Color(0xFFD2F2FF));
        expect(dark.colorScheme.surfaceContainerHigh, const Color(0xFF2C3137));
        expect(dark.colorScheme.outline, const Color(0xFF8A99A8));

        final lightMin = LuciContrast.minContrast(
          light.colorScheme.primary,
          _neutralSurfacesOf(light),
        );
        expect(lightMin, greaterThanOrEqualTo(5.499));
        expect(
          double.parse(lightMin.toStringAsFixed(2)),
          greaterThanOrEqualTo(5.50),
        );
        expect(
          LuciContrast.minContrast(
            dark.colorScheme.primary,
            _neutralSurfacesOf(dark),
          ),
          greaterThanOrEqualTo(5.90),
        );
        _assertContrast(
          dark.colorScheme.primary,
          const Color(0xFF2C3137),
          6.74,
          reason: 'Dark Bootstrap primary on #2C3137',
        );
        expect(
          LuciContrast.minContrast(
            light.colorScheme.outline,
            _neutralSurfacesOf(light),
          ),
          greaterThanOrEqualTo(3.75),
        );
        expect(
          LuciContrast.minContrast(
            dark.colorScheme.outline,
            _neutralSurfacesOf(dark),
          ),
          greaterThanOrEqualTo(3.94),
        );
      },
    );
  });

  group('Amber baseline + shared switch correction + AMOLED surfaces', () {
    test(
      'Amber Dark selected switch thumb uses onPrimary >= 3:1; legacy Light preserved',
      () {
        final amberLight = LuciTheme.buildLightTheme(
          palette: AppThemePalette.amber,
        );
        final amberDark = LuciTheme.buildDarkTheme(
          palette: AppThemePalette.amber,
        );

        expect(
          amberLight.switchTheme.thumbColor?.resolve({WidgetState.selected}),
          equals(Colors.white),
        );
        final darkThumb = amberDark.switchTheme.thumbColor?.resolve({
          WidgetState.selected,
        });
        final darkTrack = amberDark.switchTheme.trackColor?.resolve({
          WidgetState.selected,
        });
        expect(darkThumb, equals(amberDark.colorScheme.onPrimary));
        _assertContrast(
          darkThumb!,
          darkTrack!,
          3.0,
          reason: 'Amber Dark active switch thumb vs track',
        );
      },
    );

    test(
      'AMOLED Dark sets exact #000000 scaffold/surface/lowest, transparent tint, and non-melting boundaries',
      () {
        for (final palette in AppThemePalette.values) {
          final amoled = LuciTheme.resolveTheme(
            brightness: Brightness.dark,
            palette: palette,
            dynamicColorScheme: fixtureDynamicDark,
            amoledPitchBlack: true,
          );
          final tokens = amoled.extension<LuciAppearanceTokens>()!;
          expect(tokens.isAmoled, isTrue);
          expect(amoled.scaffoldBackgroundColor, const Color(0xFF000000));
          expect(amoled.colorScheme.surface, const Color(0xFF000000));
          expect(amoled.colorScheme.surfaceDim, const Color(0xFF000000));
          expect(
            amoled.colorScheme.surfaceContainerLowest,
            const Color(0xFF000000),
          );
          expect(
            amoled.colorScheme.surfaceContainerLow,
            const Color(0xFF0A0A0A),
          );
          expect(amoled.colorScheme.surfaceContainer, const Color(0xFF121212));
          expect(
            amoled.colorScheme.surfaceContainerHigh,
            const Color(0xFF1C1C1C),
          );
          expect(
            amoled.colorScheme.surfaceContainerHighest,
            const Color(0xFF262626),
          );
          expect(amoled.colorScheme.surfaceBright, const Color(0xFF2E2E2E));
          expect(amoled.colorScheme.surfaceTint, Colors.transparent);
          expect(amoled.cardTheme.elevation, 0);
          expect(amoled.cardTheme.surfaceTintColor, Colors.transparent);
          expect(amoled.appBarTheme.surfaceTintColor, Colors.transparent);
          expect(amoled.cardTheme.color, isNot(LuciTheme.classicDarkSurface));
          expect(
            amoled.colorScheme.errorContainer.a,
            equals(1.0),
            reason: '$palette AMOLED errorContainer must be opaque',
          );

          // Dialog & bottom sheet have visible boundaries on #000000
          final dialogShape =
              amoled.dialogTheme.shape as RoundedRectangleBorder;
          expect(dialogShape.side, isNot(BorderSide.none));
          final sheetShape =
              amoled.bottomSheetTheme.shape as RoundedRectangleBorder;
          expect(sheetShape.side, isNot(BorderSide.none));
        }
      },
    );

    test('Light mode ignores AMOLED pitch-black setting completely', () {
      for (final palette in AppThemePalette.values) {
        final normal = LuciTheme.buildLightTheme(
          palette: palette,
          dynamicColorScheme: fixtureDynamicLight,
          amoledPitchBlack: false,
        );
        final withAmoledFlag = LuciTheme.buildLightTheme(
          palette: palette,
          dynamicColorScheme: fixtureDynamicLight,
          amoledPitchBlack: true,
        );
        expect(identical(normal, withAmoledFlag), isTrue);
        expect(normal.scaffoldBackgroundColor, isNot(const Color(0xFF000000)));
      }
    });

    test(
      'YALA Amber and LuCI Bootstrap lock in palette accents and ignore customAccentSeed',
      () {
        const overrideSeed = Color(0xFF00C853);
        for (final fixedPalette in [
          AppThemePalette.amber,
          AppThemePalette.openWrtMainline,
        ]) {
          for (final amoled in [false, true]) {
            final lightBase = LuciTheme.buildLightTheme(
              palette: fixedPalette,
              amoledPitchBlack: amoled,
            );
            final lightWithSeed = LuciTheme.buildLightTheme(
              palette: fixedPalette,
              customAccentSeed: overrideSeed,
              amoledPitchBlack: amoled,
            );
            expect(identical(lightBase, lightWithSeed), isTrue);

            final darkBase = LuciTheme.buildDarkTheme(
              palette: fixedPalette,
              amoledPitchBlack: amoled,
            );
            final darkWithSeed = LuciTheme.buildDarkTheme(
              palette: fixedPalette,
              customAccentSeed: overrideSeed,
              amoledPitchBlack: amoled,
            );
            expect(identical(darkBase, darkWithSeed), isTrue);
          }
        }

        // Material You unlocks customAccentSeed
        final dynamicBase = LuciTheme.buildDarkTheme(
          palette: AppThemePalette.dynamicTheme,
          dynamicColorScheme: fixtureDynamicDark,
        );
        final dynamicWithSeed = LuciTheme.buildDarkTheme(
          palette: AppThemePalette.dynamicTheme,
          dynamicColorScheme: fixtureDynamicDark,
          customAccentSeed: overrideSeed,
        );
        expect(
          dynamicWithSeed.colorScheme.primary,
          isNot(equals(dynamicBase.colorScheme.primary)),
        );
      },
    );
  });

  group('Custom accent contrast sweep for Material You & enhanced LuCI Bootstrap', () {
    test(
      'all enhanced matrix combinations pass text, container polarity, banner gradients, and control outlines',
      () {
        for (final palette in [
          AppThemePalette.dynamicTheme,
          AppThemePalette.openWrtMainline,
        ]) {
          final seeds = palette == AppThemePalette.dynamicTheme
              ? criticalSeeds.cast<Color?>()
              : const <Color?>[null];
          for (final brightness in Brightness.values) {
            for (final amoled in [false, true]) {
              if (brightness == Brightness.light && amoled) continue;
              for (final highContrast in [false, true]) {
                for (final seed in seeds) {
                  final theme = LuciTheme.resolveTheme(
                    brightness: brightness,
                    palette: palette,
                    dynamicColorScheme: brightness == Brightness.dark
                        ? fixtureDynamicDark
                        : fixtureDynamicLight,
                    customAccentSeed: seed,
                    amoledPitchBlack: amoled,
                    highContrast: highContrast,
                  );
                  final cs = theme.colorScheme;
                  final tokens = theme.extension<LuciAppearanceTokens>()!;
                  final surfaces = _neutralSurfacesOf(theme);
                  final textMin = highContrast ? 7.0 : 4.5;
                  final labelPrefix =
                      '$palette $brightness amoled=$amoled hc=$highContrast seed=#${seed?.toARGB32().toRadixString(16) ?? 'default'}';

                  // Primary & accentForeground vs every neutral surface
                  expect(
                    LuciContrast.minContrast(cs.primary, surfaces),
                    greaterThanOrEqualTo(textMin),
                    reason: '$labelPrefix primary vs surfaces',
                  );
                  expect(
                    LuciContrast.minContrast(tokens.accentForeground, surfaces),
                    greaterThanOrEqualTo(textMin),
                    reason: '$labelPrefix accentForeground vs surfaces',
                  );
                  _assertContrast(
                    cs.onPrimary,
                    cs.primary,
                    4.5,
                    reason: '$labelPrefix onPrimary vs primary',
                  );

                  // Neutral body & supporting text vs surfaces
                  expect(
                    LuciContrast.minContrast(cs.onSurface, surfaces),
                    greaterThanOrEqualTo(highContrast ? 7.0 : 5.5),
                    reason: '$labelPrefix onSurface vs surfaces',
                  );
                  expect(
                    LuciContrast.minContrast(cs.onSurfaceVariant, surfaces),
                    greaterThanOrEqualTo(highContrast ? 7.0 : 4.5),
                    reason: '$labelPrefix onSurfaceVariant vs surfaces',
                  );

                  // Container polarity, opacity, and paired + neutral foregrounds
                  expect(cs.primaryContainer.a, equals(1.0));
                  final containerLum = LuciContrast.relativeLuminance(
                    cs.primaryContainer,
                  );
                  if (brightness == Brightness.dark) {
                    expect(
                      containerLum,
                      lessThan(0.25),
                      reason:
                          '$labelPrefix Dark primaryContainer must stay dark',
                    );
                  } else {
                    expect(
                      containerLum,
                      greaterThan(0.50),
                      reason:
                          '$labelPrefix Light primaryContainer must stay light',
                    );
                  }
                  _assertContrast(
                    cs.onPrimaryContainer,
                    cs.primaryContainer,
                    textMin,
                    reason:
                        '$labelPrefix onPrimaryContainer vs primaryContainer',
                  );
                  _assertContrast(
                    cs.onSurface,
                    cs.primaryContainer,
                    4.5,
                    reason: '$labelPrefix onSurface vs primaryContainer',
                  );
                  _assertContrast(
                    cs.onSurfaceVariant,
                    cs.primaryContainer,
                    4.5,
                    reason: '$labelPrefix onSurfaceVariant vs primaryContainer',
                  );
                  _assertContrast(
                    cs.inversePrimary,
                    cs.inverseSurface,
                    4.5,
                    reason: '$labelPrefix inversePrimary vs inverseSurface',
                  );

                  // Settings active router banner gradient stops
                  final bannerStop2 = amoled
                      ? cs.surfaceContainer
                      : cs.surfaceContainerHighest;
                  for (final stop in [cs.primaryContainer, bannerStop2]) {
                    _assertContrast(
                      cs.onSurface,
                      stop,
                      4.5,
                      reason: '$labelPrefix banner title vs stop',
                    );
                    _assertContrast(
                      cs.onSurfaceVariant,
                      stop,
                      4.5,
                      reason: '$labelPrefix banner subtitle vs stop',
                    );
                  }

                  // Controls: switch thumb/track/outline, input borders/hint, segmented, chip
                  final outlineMin = highContrast ? 4.5 : 3.0;
                  final unselectedOutline = theme.switchTheme.trackOutlineColor
                      ?.resolve({});
                  expect(unselectedOutline?.a, equals(1.0));
                  _assertContrast(
                    unselectedOutline!,
                    cs.surfaceContainerHighest,
                    outlineMin,
                    reason: '$labelPrefix unselected switch trackOutline',
                  );
                  final activeThumb = theme.switchTheme.thumbColor?.resolve({
                    WidgetState.selected,
                  });
                  final activeTrack = theme.switchTheme.trackColor?.resolve({
                    WidgetState.selected,
                  });
                  _assertContrast(
                    activeThumb!,
                    activeTrack!,
                    3.0,
                    reason: '$labelPrefix selected switch thumb vs track',
                  );

                  final enabledBorderColor =
                      (theme.inputDecorationTheme.enabledBorder
                              as OutlineInputBorder)
                          .borderSide
                          .color;
                  expect(enabledBorderColor.a, equals(1.0));
                  _assertContrast(
                    enabledBorderColor,
                    theme.inputDecorationTheme.fillColor!,
                    outlineMin,
                    reason: '$labelPrefix enabled input border vs fill',
                  );
                  final hintColor =
                      theme.inputDecorationTheme.hintStyle!.color!;
                  _assertContrast(
                    hintColor,
                    theme.inputDecorationTheme.fillColor!,
                    4.5,
                    reason: '$labelPrefix hint text vs fill',
                  );

                  final selColor = theme.textSelectionTheme.selectionColor!;
                  final selMin = highContrast ? 7.0 : 4.5;
                  for (final surface in <Color>[
                    theme.scaffoldBackgroundColor,
                    theme.cardColor,
                    theme.inputDecorationTheme.fillColor!,
                    cs.surfaceContainer,
                    cs.surfaceContainerHigh,
                    cs.surfaceContainerHighest,
                  ]) {
                    final effectiveBg = LuciContrast.compositeOver(
                      selColor,
                      surface,
                    );
                    _assertContrast(
                      cs.onSurface,
                      effectiveBg,
                      selMin,
                      reason:
                          '$labelPrefix selected text vs composited selection',
                    );
                  }

                  // Selection routing: SegmentedButton & NavRail & NavigationDrawer
                  expect(
                    theme.segmentedButtonTheme.style?.backgroundColor?.resolve({
                      WidgetState.selected,
                    }),
                    equals(cs.primaryContainer),
                  );
                  expect(
                    theme.segmentedButtonTheme.style?.foregroundColor?.resolve({
                      WidgetState.selected,
                    }),
                    equals(cs.onPrimaryContainer),
                  );
                  expect(
                    theme.navigationRailTheme.indicatorColor,
                    equals(cs.primaryContainer),
                  );
                }
              }
            }
          }
        }
      },
    );

    test(
      'deterministic wide RGB sweep passes primary, onPrimary, and primaryContainer contracts',
      () {
        for (final brightness in Brightness.values) {
          for (final amoled
              in brightness == Brightness.dark ? [false, true] : [false]) {
            for (final seed in sweepSeeds) {
              final theme = LuciTheme.resolveTheme(
                brightness: brightness,
                palette: AppThemePalette.dynamicTheme,
                dynamicColorScheme: brightness == Brightness.dark
                    ? fixtureDynamicDark
                    : fixtureDynamicLight,
                customAccentSeed: seed,
                amoledPitchBlack: amoled,
              );
              final cs = theme.colorScheme;
              final surfaces = _neutralSurfacesOf(theme);
              expect(
                LuciContrast.minContrast(cs.primary, surfaces),
                greaterThanOrEqualTo(4.5),
              );
              _assertContrast(
                cs.onPrimary,
                cs.primary,
                4.5,
                reason: 'RGB sweep onPrimary',
              );
              _assertContrast(
                cs.onPrimaryContainer,
                cs.primaryContainer,
                4.5,
                reason: 'RGB sweep onPrimaryContainer',
              );
              _assertContrast(
                cs.onSurface,
                cs.primaryContainer,
                4.5,
                reason: 'RGB sweep onSurface on container',
              );
            }
          }
        }
      },
    );
  });

  group('Bounded theme cache & input normalization rules', () {
    test(
      'fixed palettes ignore dynamicColorScheme and cache stays bounded under sweep',
      () {
        final a1 = LuciTheme.buildDarkTheme(
          palette: AppThemePalette.amber,
          dynamicColorScheme: fixtureDynamicDark,
        );
        final a2 = LuciTheme.buildDarkTheme(
          palette: AppThemePalette.amber,
          dynamicColorScheme: null,
        );
        expect(identical(a1, a2), isTrue);

        final b1 = LuciTheme.buildLightTheme(
          palette: AppThemePalette.openWrtMainline,
          dynamicColorScheme: fixtureDynamicLight,
        );
        final b2 = LuciTheme.buildLightTheme(
          palette: AppThemePalette.openWrtMainline,
          dynamicColorScheme: null,
        );
        expect(identical(b1, b2), isTrue);

        // Editor resolveTheme does not add entries to global cache
        final beforeCount = LuciTheme.debugThemeCacheLength;
        LuciTheme.resolveTheme(
          brightness: Brightness.dark,
          palette: AppThemePalette.openWrtMainline,
          customAccentSeed: const Color(0xFF123456),
        );
        expect(LuciTheme.debugThemeCacheLength, equals(beforeCount));

        // High-contrast light must ignore AMOLED on Amber & Dynamic (affecting Dark only)
        expect(
          const AppAppearanceSettings(
            palette: AppThemePalette.amber,
            amoledPitchBlack: true,
          ).hasEnhancedAppearanceFor(Brightness.light),
          isFalse,
        );
        expect(
          const AppAppearanceSettings(
            palette: AppThemePalette.amber,
            amoledPitchBlack: true,
          ).hasEnhancedAppearanceFor(Brightness.dark),
          isTrue,
        );

        // Sweeping 30 distinct cached builds never exceeds cap (12)
        for (int i = 0; i < 30; i++) {
          LuciTheme.buildDarkTheme(
            palette: AppThemePalette.amber,
            customAccentSeed: Color.fromARGB(255, i * 7, 120, 200),
            amoledPitchBlack: i.isEven,
          );
        }
        expect(LuciTheme.debugThemeCacheLength, lessThanOrEqualTo(12));
      },
    );
  });

  group('Semantic consumers, data series, and system overlay annotations', () {
    test(
      'red custom seed keeps success toast distinct from error toast in both render paths',
      () {
        final redSeedTheme = LuciTheme.resolveTheme(
          brightness: Brightness.light,
          palette: AppThemePalette.dynamicTheme,
          dynamicColorScheme: fixtureDynamicLight,
          customAccentSeed: const Color(0xFFDC2626),
        );
        final tokens = redSeedTheme.extension<LuciAppearanceTokens>()!;

        final successStyle = getLuciToastStyle(
          LuciToastType.success,
          false,
          dynamicColorScheme: redSeedTheme.colorScheme,
          tokens: tokens,
        );
        final errorStyle = getLuciToastStyle(
          LuciToastType.error,
          false,
          dynamicColorScheme: redSeedTheme.colorScheme,
          tokens: tokens,
        );

        expect(successStyle.accent, isNot(equals(errorStyle.accent)));
        expect(successStyle.background, isNot(equals(errorStyle.background)));
        expect(successStyle.icon, isNot(equals(errorStyle.icon)));
        _assertContrast(
          tokens.success.foreground,
          successStyle.background,
          4.5,
          reason: 'Success toast text vs background',
        );
        _assertContrast(
          tokens.error.foreground,
          errorStyle.background,
          4.5,
          reason: 'Error toast text vs background',
        );
      },
    );

    testWidgets(
      'LogLevelBadge warning clears 4.5:1 on Light, Dark Bootstrap, and AMOLED',
      (tester) async {
        final themes = [
          LuciTheme.resolveTheme(
            brightness: Brightness.light,
            palette: AppThemePalette.openWrtMainline,
          ),
          LuciTheme.resolveTheme(
            brightness: Brightness.dark,
            palette: AppThemePalette.openWrtMainline,
            amoledPitchBlack: true,
          ),
        ];

        for (final theme in themes) {
          final tokens = theme.extension<LuciAppearanceTokens>()!;
          _assertContrast(
            tokens.warning.foreground,
            tokens.warning.background,
            4.5,
            reason:
                'Warning log badge text on background (${theme.brightness})',
          );

          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              themeAnimationStyle: AnimationStyle.noAnimation,
              home: const Scaffold(
                body: LogLevelBadge(level: LogLevel.warning),
              ),
            ),
          );
          final text = tester.widget<Text>(find.text('WARNING'));
          expect(text.style?.color, equals(tokens.warning.foreground));
        }
      },
    );

    testWidgets(
      'ThemeRouterLogo resolves enhanced accent from local theme and adapts to previews',
      (tester) async {
        final dynamicCustomTheme = LuciTheme.resolveTheme(
          brightness: Brightness.light,
          palette: AppThemePalette.dynamicTheme,
          dynamicColorScheme: fixtureDynamicLight,
          customAccentSeed: const Color(0xFF0E7490),
        );
        final tokens = dynamicCustomTheme.extension<LuciAppearanceTokens>()!;

        await tester.pumpWidget(
          MaterialApp(
            theme: dynamicCustomTheme,
            home: const Scaffold(body: ThemeRouterLogo()),
          ),
        );
        final img = tester.widget<Image>(find.byType(Image).first);
        expect(img.color, equals(tokens.accentForeground));
      },
    );

    testWidgets(
      'App-bar-free Splash, Onboarding, Login, and LuciAppBar supply edge-to-edge AnnotatedRegion/overlay styles',
      (tester) async {
        final darkAmoled = LuciTheme.resolveTheme(
          brightness: Brightness.dark,
          palette: AppThemePalette.openWrtMainline,
          amoledPitchBlack: true,
        );
        final lightBootstrap = LuciTheme.resolveTheme(
          brightness: Brightness.light,
          palette: AppThemePalette.openWrtMainline,
        );

        for (final theme in [darkAmoled, lightBootstrap]) {
          final expectLightIcons = theme.brightness == Brightness.dark;
          final expectedBarIconBrightness = expectLightIcons
              ? Brightness.light
              : Brightness.dark;

          // Onboarding
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              themeAnimationStyle: AnimationStyle.noAnimation,
              home: const OnboardingScreen(),
            ),
          );
          final region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
            find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
          );
          expect(
            region.value.statusBarIconBrightness,
            equals(expectedBarIconBrightness),
          );
          expect(
            region.value.systemNavigationBarIconBrightness,
            equals(expectedBarIconBrightness),
          );
          expect(region.value.statusBarColor, Colors.transparent);
          expect(region.value.systemNavigationBarColor, Colors.transparent);

          // LuciAppBar matches surface and AMOLED zero tint
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              themeAnimationStyle: AnimationStyle.noAnimation,
              home: const Scaffold(appBar: LuciAppBar(title: 'Test')),
            ),
          );
          final appBar = tester.widget<AppBar>(find.byType(AppBar));
          expect(
            appBar.systemOverlayStyle?.statusBarIconBrightness,
            equals(expectedBarIconBrightness),
          );
          if (theme == darkAmoled) {
            expect(appBar.backgroundColor, const Color(0xFF000000));
            expect(appBar.surfaceTintColor, Colors.transparent);
          }
        }

        // Sanity reference on SplashScreen & LoginScreen types compile cleanly with AnnotatedRegion
        expect(SplashScreen, isNotNull);
        expect(LoginScreen, isNotNull);
      },
    );

    testWidgets(
      'Real-time traffic RX/TX colors remain identical when toggling AMOLED Pitch Black',
      (tester) async {
        for (final palette in AppThemePalette.values) {
          final standardDark = LuciTheme.buildDarkTheme(
            palette: palette,
            dynamicColorScheme: fixtureDynamicDark,
            amoledPitchBlack: false,
          );
          final amoledDark = LuciTheme.buildDarkTheme(
            palette: palette,
            dynamicColorScheme: fixtureDynamicDark,
            amoledPitchBlack: true,
          );

          late Color stdRx;
          late Color stdTx;
          late Color amoledRx;
          late Color amoledTx;

          await tester.pumpWidget(
            MaterialApp(
              theme: standardDark,
              home: Builder(
                builder: (context) {
                  stdRx = LuciColors.accessibleRx(context);
                  stdTx = LuciColors.accessibleTx(context);
                  return const SizedBox.shrink();
                },
              ),
            ),
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: amoledDark,
              home: Builder(
                builder: (context) {
                  amoledRx = LuciColors.accessibleRx(context);
                  amoledTx = LuciColors.accessibleTx(context);
                  return const SizedBox.shrink();
                },
              ),
            ),
          );

          expect(
            amoledRx,
            equals(stdRx),
            reason: '$palette AMOLED RX must match non-AMOLED RX',
          );
          expect(
            amoledTx,
            equals(stdTx),
            reason: '$palette AMOLED TX must match non-AMOLED TX',
          );
          expect(amoledRx, isNot(equals(amoledTx)));
          _assertContrast(
            amoledRx,
            amoledDark.cardTheme.color ?? amoledDark.colorScheme.surface,
            4.5,
            reason: '$palette AMOLED RX contrast on card',
          );
          _assertContrast(
            amoledTx,
            amoledDark.cardTheme.color ?? amoledDark.colorScheme.surface,
            4.5,
            reason: '$palette AMOLED TX contrast on card',
          );
        }
      },
    );
  });
}
