// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/screens/login_screen.dart';
import 'package:yet_another_luci_app/state/app_state.dart';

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

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    LuciTheme.clearThemeCacheForTesting();
    final appState = AppState.instance;
    await appState.initializationFuture;
    appState.sessionControllerForTesting?.resetAppearanceForTesting();
    appState.setError(null);
    appState.routerService?.clearAllRoutersInMemory();
  });

  Future<void> measureAndVerifyLoginUsernameField(
    WidgetTester tester, {
    required String label,
    required ThemeData theme,
  }) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    tester.view.physicalSize = const Size(500, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: theme,
          themeAnimationStyle: AnimationStyle.noAnimation,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const LoginScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final fieldFinder = find.byKey(const ValueKey('login_user_field'));
    expect(fieldFinder, findsOneWidget, reason: '$label: field missing');

    // Focus username field and select all text so both focused & selection roles are rendered.
    await tester.tap(fieldFinder);
    await tester.pumpAndSettle();

    final editableFinder = find.descendant(
      of: fieldFinder,
      matching: find.byType(EditableText),
    );
    final editableWidget = tester.widget<EditableText>(editableFinder);
    final editableState = tester.state<EditableTextState>(editableFinder);
    editableWidget.controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: editableWidget.controller.text.length,
    );
    await tester.pump();

    final decorator = tester.widget<InputDecorator>(
      find.descendant(of: fieldFinder, matching: find.byType(InputDecorator)),
    );
    final decoration = decorator.decoration;
    final prefixIcon = tester.widget<Icon>(
      find.descendant(
        of: fieldFinder,
        matching: find.byIcon(Icons.person_outlined),
      ),
    );

    final cs = theme.colorScheme;
    final cardSurface = cs.surfaceContainer.a < 0.99
        ? LuciContrast.compositeOver(
            cs.surfaceContainer,
            theme.scaffoldBackgroundColor,
          )
        : cs.surfaceContainer;
    final rawFill = decoration.fillColor ?? Colors.transparent;
    final compositedFieldBg = rawFill.a < 0.99
        ? LuciContrast.compositeOver(rawFill, cardSurface)
        : rawFill;

    // 1. Normal text vs field background (>= 4.5:1)
    final textColor =
        editableWidget.style.color ??
        theme.textTheme.bodyLarge?.color ??
        cs.onSurface;
    final normalTextRatio = LuciContrast.contrastRatio(
      textColor,
      compositedFieldBg,
    );
    expect(
      normalTextRatio,
      greaterThanOrEqualTo(4.5),
      reason:
          '$label normal text contrast=${normalTextRatio.toStringAsFixed(2)} (fg=$textColor, bg=$compositedFieldBg)',
    );

    // 2. Selected text vs composited selection background (>= 4.5:1)
    final rawSelectionColor =
        editableState.renderEditable.selectionColor ??
        theme.textSelectionTheme.selectionColor ??
        cs.primary.withValues(alpha: 0.35);
    final compositedSelectedBg = LuciContrast.compositeOver(
      rawSelectionColor,
      compositedFieldBg,
    );
    final selectedTextRatio = LuciContrast.contrastRatio(
      textColor,
      compositedSelectedBg,
    );
    expect(
      selectedTextRatio,
      greaterThanOrEqualTo(4.5),
      reason:
          '$label selected text contrast=${selectedTextRatio.toStringAsFixed(2)} (fg=$textColor, selBg=$compositedSelectedBg, rawSel=$rawSelectionColor)',
    );

    // 3. Focused boundary & cursor vs adjacent field & card backgrounds (>= 3.0:1)
    final focusedBorderColor =
        (decoration.focusedBorder as OutlineInputBorder?)?.borderSide.color ??
        cs.primary;
    final focusedComposited = focusedBorderColor.a < 0.99
        ? LuciContrast.compositeOver(focusedBorderColor, cardSurface)
        : focusedBorderColor;
    final focusedMinRatio = LuciContrast.minContrast(focusedComposited, [
      cardSurface,
      compositedFieldBg,
    ]);
    expect(
      focusedMinRatio,
      greaterThanOrEqualTo(3.0),
      reason:
          '$label focused border contrast=${focusedMinRatio.toStringAsFixed(2)} (border=$focusedComposited, card=$cardSurface, fill=$compositedFieldBg)',
    );

    // 4. Identifying enabled-control cue: enabled boundary & prefix icon vs adjacent surfaces (>= 3.0:1)
    final enabledBorderColor =
        (decoration.enabledBorder as OutlineInputBorder?)?.borderSide.color ??
        cs.outline;
    final enabledComposited = enabledBorderColor.a < 0.99
        ? LuciContrast.compositeOver(enabledBorderColor, cardSurface)
        : enabledBorderColor;
    final enabledMinRatio = LuciContrast.minContrast(enabledComposited, [
      cardSurface,
      compositedFieldBg,
    ]);
    expect(
      enabledMinRatio,
      greaterThanOrEqualTo(3.0),
      reason:
          '$label enabled border contrast=${enabledMinRatio.toStringAsFixed(2)} (border=$enabledComposited, card=$cardSurface, fill=$compositedFieldBg)',
    );

    final iconColor = prefixIcon.color ?? cs.onSurfaceVariant;
    final iconComposited = iconColor.a < 0.99
        ? LuciContrast.compositeOver(iconColor, compositedFieldBg)
        : iconColor;
    final iconRatio = LuciContrast.contrastRatio(
      iconComposited,
      compositedFieldBg,
    );
    expect(
      iconRatio,
      greaterThanOrEqualTo(3.0),
      reason:
          '$label prefix icon contrast=${iconRatio.toStringAsFixed(2)} (icon=$iconComposited, fill=$compositedFieldBg)',
    );
  }

  group('Phase 1.4 Login Username Field Accessibility & Contrast', () {
    testWidgets(
      'Dark LuCI Bootstrap with white custom accent meets WCAG contrast on rendered login_user_field',
      (tester) async {
        final theme = LuciTheme.resolveTheme(
          brightness: Brightness.dark,
          palette: AppThemePalette.openWrtMainline,
          dynamicColorScheme: fixtureDynamicDark,
          customAccentSeed: Colors.white,
        );
        await measureAndVerifyLoginUsernameField(
          tester,
          label: 'Dark LuCI Bootstrap + white custom accent',
          theme: theme,
        );
      },
    );

    testWidgets(
      'Dark Material You with white custom accent meets WCAG contrast on rendered login_user_field',
      (tester) async {
        final theme = LuciTheme.resolveTheme(
          brightness: Brightness.dark,
          palette: AppThemePalette.dynamicTheme,
          dynamicColorScheme: fixtureDynamicDark,
          customAccentSeed: Colors.white,
        );
        await measureAndVerifyLoginUsernameField(
          tester,
          label: 'Dark Dynamic + white custom accent',
          theme: theme,
        );
      },
    );

    testWidgets(
      'Dark AMOLED meets WCAG contrast on rendered login_user_field',
      (tester) async {
        for (final palette in AppThemePalette.values) {
          final theme = LuciTheme.resolveTheme(
            brightness: Brightness.dark,
            palette: palette,
            dynamicColorScheme: fixtureDynamicDark,
            customAccentSeed: palette == AppThemePalette.dynamicTheme
                ? Colors.white
                : null,
            amoledPitchBlack: true,
          );
          await measureAndVerifyLoginUsernameField(
            tester,
            label: 'Dark AMOLED ($palette)',
            theme: theme,
          );
        }
      },
    );

    testWidgets(
      'Light LuCI Bootstrap and Light Amber presets meet WCAG contrast on rendered login_user_field',
      (tester) async {
        for (final palette in [
          AppThemePalette.openWrtMainline,
          AppThemePalette.amber,
          AppThemePalette.dynamicTheme,
        ]) {
          final theme = LuciTheme.resolveTheme(
            brightness: Brightness.light,
            palette: palette,
            dynamicColorScheme: fixtureDynamicLight,
          );
          await measureAndVerifyLoginUsernameField(
            tester,
            label: 'Light ($palette)',
            theme: theme,
          );
        }
      },
    );

    testWidgets(
      'AppState-driven Dark LuCI Bootstrap with #FFFFFF accent meets WCAG contrast on LoginScreen',
      (tester) async {
        final appState = AppState.instance;
        await appState.setThemeMode(ThemeMode.dark);
        await appState.setThemePalette(AppThemePalette.openWrtMainline);
        await appState.setCustomAccentHex('#FFFFFF');

        final appearance = appState.appearance;
        final resolvedDarkTheme = LuciTheme.buildDarkTheme(
          palette: appearance.palette,
          customAccentSeed: appearance.effectiveCustomAccentColor,
          amoledPitchBlack: appearance.amoledPitchBlack,
        );
        await measureAndVerifyLoginUsernameField(
          tester,
          label: 'AppState Dark LuCI Bootstrap + #FFFFFF accent',
          theme: resolvedDarkTheme,
        );
      },
    );
  });
}
