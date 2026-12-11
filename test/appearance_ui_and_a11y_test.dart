// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/screens/accent_color_picker_screen.dart';
import 'package:yet_another_luci_app/screens/appearance_settings_screen.dart';
import 'package:yet_another_luci_app/screens/settings_screen.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import 'package:yet_another_luci_app/widgets/theme_preview_thumbnail.dart';

class _FailingWritePrefs implements SharedPreferences {
  _FailingWritePrefs(this.delegate);
  final SharedPreferences delegate;
  bool failNextWrite = false;
  Completer<void>? writeGate;

  @override
  bool containsKey(String key) => delegate.containsKey(key);

  @override
  Object? get(String key) => delegate.get(key);

  @override
  bool? getBool(String key) => delegate.getBool(key);

  @override
  double? getDouble(String key) => delegate.getDouble(key);

  @override
  int? getInt(String key) => delegate.getInt(key);

  @override
  Set<String> getKeys() => delegate.getKeys();

  @override
  String? getString(String key) => delegate.getString(key);

  @override
  List<String>? getStringList(String key) => delegate.getStringList(key);

  @override
  Future<bool> clear() => delegate.clear();

  @override
  Future<bool> commit() async => true;

  @override
  Future<void> reload() => delegate.reload();

  Future<bool> _maybeFail(Future<bool> Function() inner) async {
    if (writeGate != null && !writeGate!.isCompleted) {
      await writeGate!.future;
    }
    if (failNextWrite) {
      return false;
    }
    return inner();
  }

  @override
  Future<bool> remove(String key) => _maybeFail(() => delegate.remove(key));

  @override
  Future<bool> setBool(String key, bool value) =>
      _maybeFail(() => delegate.setBool(key, value));

  @override
  Future<bool> setDouble(String key, double value) =>
      _maybeFail(() => delegate.setDouble(key, value));

  @override
  Future<bool> setInt(String key, int value) =>
      _maybeFail(() => delegate.setInt(key, value));

  @override
  Future<bool> setString(String key, String value) =>
      _maybeFail(() => delegate.setString(key, value));

  @override
  Future<bool> setStringList(String key, List<String> value) =>
      _maybeFail(() => delegate.setStringList(key, value));
}

Widget _wrapTestApp(
  AppState appState, {
  required Widget home,
  ThemeData? theme,
  Locale locale = const Locale('en'),
  double textScale = 1.0,
}) {
  return ProviderScope(
    overrides: [appStateProvider.overrideWith((ref) => appState)],
    child: MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme:
          theme ??
          LuciTheme.buildLightTheme(palette: AppThemePalette.openWrtMainline),
      themeAnimationStyle: AnimationStyle.noAnimation,
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(textScaler: TextScaler.linear(textScale)),
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: home,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    AppState.instance.sessionControllerForTesting?.resetAppearanceForTesting();
    AppState
            .instance
            .sessionControllerForTesting
            ?.sharedPreferencesGetterForTesting =
        null;
    await AppState.preHydrate();
    await AppState.instance.initializationFuture;
  });

  tearDown(() {
    AppState.instance.sessionControllerForTesting?.resetAppearanceForTesting();
    AppState
            .instance
            .sessionControllerForTesting
            ?.sharedPreferencesGetterForTesting =
        null;
  });

  group('AppearanceSettingsScreen layout, controls, and persistence', () {
    testWidgets(
      'orders Display, Palette, Customization and adapts Display between SegmentedButton (>=48x48) and RadioGroup',
      (tester) async {
        final appState = AppState.instance;
        tester.view.physicalSize = const Size(420, 840);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(
          _wrapTestApp(appState, home: const AppearanceSettingsScreen()),
        );
        await tester.pumpAndSettle();

        // Group ordering
        expect(
          tester.getTopLeft(find.text('Display')).dy,
          lessThan(tester.getTopLeft(find.text('Palette')).dy),
        );
        expect(
          tester.getTopLeft(find.text('Palette')).dy,
          lessThan(tester.getTopLeft(find.text('Customization')).dy),
        );

        // Wide standard scale renders SegmentedButton with >= 48x48 hit & semantics targets
        expect(
          find.byKey(const ValueKey('appearance_display_segmented')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('appearance_display_radio_group')),
          findsNothing,
        );
        for (final label in ['System', 'Light', 'Dark']) {
          final segSemantics = tester.getSemantics(
            find.bySemanticsLabel(label),
          );
          expect(segSemantics.rect.width, greaterThanOrEqualTo(48.0));
          expect(segSemantics.rect.height, greaterThanOrEqualTo(48.0));
        }
        final segmentedBox = tester.getSize(
          find.byKey(const ValueKey('appearance_display_segmented')),
        );
        expect(segmentedBox.height, greaterThanOrEqualTo(48.0));

        // Selecting Light mode updates AppState & AMOLED helper wording
        await tester.tap(find.text('Light'));
        await tester.pumpAndSettle();
        expect(appState.themeMode, ThemeMode.light);
        expect(
          find.text('Applies automatically whenever app brightness is dark.'),
          findsOneWidget,
        );

        // AMOLED switch remains enabled in Light mode
        final switchTile = tester.widget<SwitchListTile>(
          find.byKey(const ValueKey('appearance_amoled_switch')),
        );
        expect(switchTile.onChanged, isNotNull);
        await tester.tap(
          find.byKey(const ValueKey('appearance_amoled_switch')),
        );
        await tester.pumpAndSettle();
        expect(appState.amoledPitchBlack, isTrue);

        // Narrow screen with 2.5x text scale falls back cleanly to stacked RadioGroup
        tester.view.physicalSize = const Size(290, 840);
        await tester.pumpWidget(
          _wrapTestApp(
            appState,
            home: const AppearanceSettingsScreen(),
            textScale: 2.5,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('appearance_display_radio_group')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('appearance_display_segmented')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'renders reactive miniature UI dashboard theme thumbnails reflecting each palette, display mode, AMOLED, dynamic colors, and custom accent cleanly',
      (tester) async {
        addTearDown(() {
          tester.binding.platformDispatcher.clearPlatformBrightnessTestValue();
        });

        final appState = AppState.instance;
        final session = appState.sessionControllerForTesting!;
        final wallLight = ColorScheme.fromSeed(
          seedColor: const Color(0xFF7E22CE),
          brightness: Brightness.light,
        );
        final wallDark = ColorScheme.fromSeed(
          seedColor: const Color(0xFF7E22CE),
          brightness: Brightness.dark,
        );
        session.setPreloadedDynamicColorSchemes(
          light: wallLight,
          dark: wallDark,
          availability: DynamicColorAvailability.available,
        );
        await appState.setThemeMode(ThemeMode.light);
        await appState.setThemePalette(AppThemePalette.amber);
        await appState.setAmoledPitchBlack(false);

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _wrapTestApp(appState, home: const AppearanceSettingsScreen()),
        );
        await tester.pumpAndSettle();

        ThemePreviewThumbnail thumbFor(AppThemePalette p) =>
            tester.widget<ThemePreviewThumbnail>(
              find.byKey(ValueKey('appearance_palette_preview_${p.name}')),
            );

        // 1. All 3 thumbnails resolve their own distinct candidate ThemeData in Light mode
        final lightAmber = thumbFor(AppThemePalette.amber);
        final lightDyn = thumbFor(AppThemePalette.dynamicTheme);
        final lightBoot = thumbFor(AppThemePalette.openWrtMainline);

        expect(lightAmber.isSelected, isTrue);
        expect(lightDyn.isSelected, isFalse);
        expect(lightBoot.isSelected, isFalse);
        expect(lightAmber.previewTheme.brightness, Brightness.light);
        expect(lightDyn.previewTheme.brightness, Brightness.light);
        expect(lightBoot.previewTheme.brightness, Brightness.light);
        expect(
          lightAmber.previewTheme.colorScheme.primary,
          LuciTheme.amberPrimaryLight,
        );
        expect(lightDyn.previewTheme.colorScheme.primary, wallLight.primary);
        expect(
          lightBoot.previewTheme.colorScheme.primary,
          const Color(0xFF185FA7),
        );

        // Compact sizing & semantic accessibility labels
        final semanticsHandle = tester.ensureSemantics();
        final amberThumbSize = tester.getSize(
          find.byKey(const ValueKey('appearance_palette_preview_amber')),
        );
        expect(amberThumbSize, const Size(42, 56));
        final rowSemantics = tester.getSemantics(
          find.byKey(const ValueKey('appearance_palette_amber')),
        );
        expect(rowSemantics.label, contains('YALA Amber theme preview'));
        expect(
          find.bySemanticsLabel(RegExp('YALA Amber theme preview')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('appearance_palette_preview_amber')),
            matching: find.byType(InkWell),
          ),
          findsNothing,
        );
        semanticsHandle.dispose();

        // Row height remains compact (similar to two-line ListTile)
        final rowSize = tester.getSize(
          find.byKey(const ValueKey('appearance_palette_amber')),
        );
        expect(rowSize.height, lessThanOrEqualTo(92.0));

        // 2. Switching to Dark mode updates all 3 thumbnails reactively
        await tester.tap(find.text('Dark'));
        await tester.pumpAndSettle();
        expect(
          thumbFor(AppThemePalette.amber).previewTheme.brightness,
          Brightness.dark,
        );
        expect(
          thumbFor(
            AppThemePalette.dynamicTheme,
          ).previewTheme.colorScheme.primary,
          wallDark.primary,
        );
        expect(
          thumbFor(
            AppThemePalette.openWrtMainline,
          ).previewTheme.colorScheme.primary,
          const Color(0xFF79C4E3),
        );

        // 3. Toggling AMOLED switches all dark thumbnails to pitch black #000000 scaffold
        await appState.setAmoledPitchBlack(true);
        await tester.pumpAndSettle();
        for (final p in AppThemePalette.values) {
          expect(
            thumbFor(p).previewTheme.scaffoldBackgroundColor,
            const Color(0xFF000000),
            reason: '$p thumbnail should reflect AMOLED dark background',
          );
        }

        // Switching to Light mode leaves AMOLED ignored in thumbnails
        await appState.setThemeMode(ThemeMode.light);
        await tester.pumpAndSettle();
        for (final p in AppThemePalette.values) {
          expect(
            thumbFor(p).previewTheme.scaffoldBackgroundColor,
            isNot(const Color(0xFF000000)),
          );
        }

        // 4. System mode reacts to platform brightness dynamically
        tester.binding.platformDispatcher.platformBrightnessTestValue =
            Brightness.dark;
        await appState.setThemeMode(ThemeMode.system);
        await tester.pumpAndSettle();
        expect(
          thumbFor(AppThemePalette.openWrtMainline).previewTheme.brightness,
          Brightness.dark,
        );
        expect(
          thumbFor(
            AppThemePalette.openWrtMainline,
          ).previewTheme.scaffoldBackgroundColor,
          const Color(0xFF000000),
        );

        // 5. Custom accent affects ONLY Material You thumbnail; Amber/Bootstrap stay locked
        await appState.setThemePalette(AppThemePalette.dynamicTheme);
        await appState.setCustomAccentHex('#DC2626');
        await tester.pumpAndSettle();
        expect(
          thumbFor(
            AppThemePalette.dynamicTheme,
          ).previewTheme.colorScheme.primary,
          isNot(equals(wallDark.primary)),
        );
        expect(
          thumbFor(AppThemePalette.amber).previewTheme.colorScheme.primary,
          LuciTheme.amberPrimaryDark,
        );
        expect(
          thumbFor(
            AppThemePalette.openWrtMainline,
          ).previewTheme.colorScheme.primary,
          const Color(0xFF79C4E3),
        );

        // 6. Unavailable Material You falls back cleanly to built-in fallback dynamic scheme
        await appState.setCustomAccentHex(null);
        session.setPreloadedDynamicColorSchemes(
          availability: DynamicColorAvailability.unavailable,
        );
        await tester.pumpAndSettle();
        expect(
          thumbFor(
            AppThemePalette.dynamicTheme,
          ).previewTheme.colorScheme.primary,
          isNot(equals(wallDark.primary)),
        );

        // 7. Tight viewport & 2.5x text scale keeps compact thumbnail cleanly with zero overflow
        tester.view.physicalSize = const Size(290, 840);
        await tester.pumpWidget(
          _wrapTestApp(
            appState,
            home: const AppearanceSettingsScreen(),
            textScale: 2.5,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getSize(
            find.byKey(const ValueKey('appearance_palette_preview_amber')),
          ),
          const Size(36, 50),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'locks and greys out Accent color for YALA Amber and LuCI Bootstrap while unlocking Material You, and hides stale custom summary on fixed palettes',
      (tester) async {
        final appState = AppState.instance;
        await appState.setThemePalette(AppThemePalette.dynamicTheme);
        await appState.setCustomAccentHex('#0F766E');
        await appState.setThemePalette(AppThemePalette.amber);

        expect(appState.appearance.supportsCustomAccent, isFalse);
        expect(appState.appearance.effectiveCustomAccentHex, isNull);

        await tester.pumpWidget(
          _wrapTestApp(appState, home: const SettingsScreen()),
        );
        await tester.pumpAndSettle();

        // Settings summary omits custom hex while fixed YALA Amber palette is active.
        expect(find.textContaining('YALA Amber'), findsOneWidget);
        expect(find.textContaining('#0F766E'), findsNothing);

        // Open Appearance -> Accent color tile is disabled / greyed out with lock icon.
        await tester.tap(
          find.byKey(const ValueKey('settings_appearance_tile')),
        );
        await tester.pumpAndSettle();

        final amberTile = tester.widget<ListTile>(
          find.byKey(const ValueKey('appearance_accent_color_tile')),
        );
        expect(amberTile.enabled, isFalse);
        expect(amberTile.onTap, isNull);
        expect(
          find.text(
            'Locked to YALA Amber. Switch to Material You to customize.',
          ),
          findsOneWidget,
        );
        expect(find.byIcon(Icons.lock_outline_rounded), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('appearance_accent_color_tile')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        expect(find.byType(AccentColorPickerScreen), findsNothing);

        // Switching to LuCI Bootstrap keeps Accent color locked & disabled.
        await tester.tap(
          find.byKey(const ValueKey('appearance_palette_openWrtMainline')),
        );
        await tester.pumpAndSettle();
        final bootstrapTile = tester.widget<ListTile>(
          find.byKey(const ValueKey('appearance_accent_color_tile')),
        );
        expect(bootstrapTile.enabled, isFalse);
        expect(bootstrapTile.onTap, isNull);
        expect(
          find.text(
            'Locked to LuCI Bootstrap. Switch to Material You to customize.',
          ),
          findsOneWidget,
        );

        // Switching to Material You unlocks Accent color and restores stored hex.
        await tester.tap(
          find.byKey(const ValueKey('appearance_palette_dynamicTheme')),
        );
        await tester.pumpAndSettle();
        final dynamicTile = tester.widget<ListTile>(
          find.byKey(const ValueKey('appearance_accent_color_tile')),
        );
        expect(dynamicTile.enabled, isTrue);
        expect(dynamicTile.onTap, isNotNull);
        expect(find.byIcon(Icons.lock_outline_rounded), findsNothing);
        expect(find.textContaining('#0F766E'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('appearance_accent_color_tile')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AccentColorPickerScreen), findsOneWidget);

        // Directly navigating to AccentColorPickerScreen on fixed palette shows locked state.
        await appState.setThemePalette(AppThemePalette.amber);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('accent_picker_locked_notice')),
          findsOneWidget,
        );
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(const ValueKey('accent_apply_button')),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextField>(
                find.byKey(const ValueKey('accent_hex_text_field')),
              )
              .enabled,
          isFalse,
        );
      },
    );

    testWidgets(
      'shows Material You unavailable & custom-override explanations accurately',
      (tester) async {
        final appState = AppState.instance;
        final session = appState.sessionControllerForTesting!;

        // Unavailable platform dynamic color
        session.setPreloadedDynamicColorSchemes(
          availability: DynamicColorAvailability.unavailable,
        );
        await tester.pumpWidget(
          _wrapTestApp(appState, home: const AppearanceSettingsScreen()),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Dynamic wallpaper colors are unavailable'),
          findsOneWidget,
        );

        // Available wallpaper + custom accent shows base explanation
        session.setPreloadedDynamicColorSchemes(
          light: ColorScheme.fromSeed(seedColor: Colors.teal),
          dark: ColorScheme.fromSeed(
            seedColor: Colors.teal,
            brightness: Brightness.dark,
          ),
          availability: DynamicColorAvailability.available,
        );
        await appState.setThemePalette(AppThemePalette.dynamicTheme);
        await appState.setCustomAccentHex('#185FA7');
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Wallpaper colors still provide base surfaces'),
          findsOneWidget,
        );
        expect(find.textContaining('Custom ·'), findsOneWidget);
      },
    );

    testWidgets(
      'retains committed state on failed write, retries cleanly, and surfaces async accent save outcome',
      (tester) async {
        final basePrefs = await SharedPreferences.getInstance();
        final failingPrefs = _FailingWritePrefs(basePrefs)
          ..failNextWrite = true;
        final appState = AppState.instance;
        final session = appState.sessionControllerForTesting!;
        session.dynamicColorFirstFrameWaitForTesting = Duration.zero;
        session.sharedPreferencesGetterForTesting = () async => failingPrefs;
        await session.preHydratePreferences(prefs: failingPrefs);
        session.disposeDynamicColorTimersForTesting();

        await tester.pumpWidget(
          _wrapTestApp(appState, home: const AppearanceSettingsScreen()),
        );
        await tester.pumpAndSettle();

        // Failing AMOLED toggle preserves committed false & shows retry banner
        await tester.tap(
          find.byKey(const ValueKey('appearance_amoled_switch')),
        );
        await tester.pumpAndSettle();
        expect(appState.amoledPitchBlack, isFalse);
        expect(
          find.byKey(const ValueKey('appearance_save_error_banner')),
          findsOneWidget,
        );

        // Retry succeeds when storage recovers
        failingPrefs.failNextWrite = false;
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(appState.amoledPitchBlack, isTrue);
        expect(
          find.byKey(const ValueKey('appearance_save_error_banner')),
          findsNothing,
        );

        // Leave AccentColorPickerScreen while custom accent write is still in flight;
        // AppearanceSettingsScreen surfaces pending & failed outcome + Retry safely.
        await tester.tap(
          find.byKey(const ValueKey('appearance_palette_dynamicTheme')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('appearance_accent_color_tile')),
        );
        await tester.pumpAndSettle();
        final hexField = find.byKey(const ValueKey('accent_hex_text_field'));
        await tester.ensureVisible(hexField);
        await tester.pumpAndSettle();
        await tester.enterText(hexField, '#0F766E');
        await tester.pumpAndSettle();

        final writeGate = Completer<void>();
        failingPrefs
          ..writeGate = writeGate
          ..failNextWrite = true;

        final applyBtn = find.byKey(const ValueKey('accent_apply_button'));
        final cancelBtn = find.byKey(const ValueKey('accent_cancel_button'));
        await tester.ensureVisible(applyBtn);
        await tester.pumpAndSettle();

        // Tap Apply (starts in-flight write); button immediately disables against duplicate taps
        expect(tester.widget<FilledButton>(applyBtn).onPressed, isNotNull);
        await tester.tap(applyBtn);
        await tester.pump();
        expect(appState.customAccentSaveInProgress, isTrue);
        expect(tester.widget<FilledButton>(applyBtn).onPressed, isNull);

        // Pop back while write is pending (avoid pumpAndSettle while spinner is animating)
        await tester.ensureVisible(cancelBtn);
        await tester.pump();
        await tester.tap(cancelBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('Saving accent color…'), findsOneWidget);

        // Finish failing write -> error banner + Retry on Appearance screen
        writeGate.complete();
        failingPrefs.writeGate = null;
        await tester.pumpAndSettle();
        expect(find.textContaining('#0F766E'), findsWidgets);
        expect(
          find.byKey(const ValueKey('appearance_save_error_banner')),
          findsOneWidget,
        );

        // Retry succeeds cleanly
        failingPrefs.failNextWrite = false;
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(appState.customAccentHex, '#0F766E');
        expect(
          find.byKey(const ValueKey('appearance_save_error_banner')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'canceling picker and completing save mid-exit-animation never pops AppearanceSettingsScreen',
      (tester) async {
        final basePrefs = await SharedPreferences.getInstance();
        final gatedPrefs = _FailingWritePrefs(basePrefs);
        final appState = AppState.instance;
        final session = appState.sessionControllerForTesting!;
        session.dynamicColorFirstFrameWaitForTesting = Duration.zero;
        session.sharedPreferencesGetterForTesting = () async => gatedPrefs;
        await session.preHydratePreferences(prefs: gatedPrefs);
        session.disposeDynamicColorTimersForTesting();
        await appState.setThemePalette(AppThemePalette.dynamicTheme);

        await tester.pumpWidget(
          _wrapTestApp(appState, home: const SettingsScreen()),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('settings_appearance_tile')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AppearanceSettingsScreen), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('appearance_accent_color_tile')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AccentColorPickerScreen), findsOneWidget);

        final hexField = find.byKey(const ValueKey('accent_hex_text_field'));
        await tester.ensureVisible(hexField);
        await tester.pumpAndSettle();
        await tester.enterText(hexField, '#0F766E');
        await tester.pumpAndSettle();

        final writeGate = Completer<void>();
        gatedPrefs
          ..writeGate = writeGate
          ..failNextWrite = false;

        final applyBtn = find.byKey(const ValueKey('accent_apply_button'));
        final cancelBtn = find.byKey(const ValueKey('accent_cancel_button'));
        await tester.ensureVisible(applyBtn);
        await tester.pumpAndSettle();
        await tester.tap(applyBtn);
        await tester.pump();
        expect(appState.customAccentSaveInProgress, isTrue);

        // Start popping the picker and stop mid-transition so the picker state is
        // still mounted while its route is !isCurrent.
        await tester.ensureVisible(cancelBtn);
        await tester.pump();
        await tester.tap(cancelBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(AccentColorPickerScreen), findsOneWidget);

        // Save finishes with ok == true while exit animation is still active.
        writeGate.complete();
        gatedPrefs.writeGate = null;
        await tester.pumpAndSettle();

        expect(find.byType(AccentColorPickerScreen), findsNothing);
        expect(find.byType(AppearanceSettingsScreen), findsOneWidget);
        expect(appState.customAccentHex, '#0F766E');
      },
    );
  });

  group(
    'AccentColorPickerScreen interactions, validation, reflow, and focus restoration',
    () {
      testWidgets(
        'initializes Palette default, previews dark AMOLED from Light without saving, validates hex, and cancels/applies cleanly',
        (tester) async {
          final appState = AppState.instance;
          await appState.setThemePalette(AppThemePalette.dynamicTheme);
          await appState.setThemeMode(ThemeMode.light);
          await appState.setAmoledPitchBlack(true);

          await tester.pumpWidget(
            _wrapTestApp(
              appState,
              theme: LuciTheme.buildLightTheme(
                palette: AppThemePalette.dynamicTheme,
                amoledPitchBlack: true,
              ),
              home: const SettingsScreen(),
            ),
          );
          await tester.pumpAndSettle();

          // Navigate Settings -> Appearance -> Accent color
          await tester.tap(
            find.byKey(const ValueKey('settings_appearance_tile')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('appearance_accent_color_tile')),
          );
          await tester.pumpAndSettle();

          // Starts at Palette default without redundant reset notice; switching preview brightness keeps default & shows AMOLED dark preview
          expect(
            find.byKey(const ValueKey('accent_picker_reset_notice')),
            findsNothing,
          );
          await tester.tap(
            find.descendant(
              of: find.byKey(
                const ValueKey('accent_preview_brightness_toggle'),
              ),
              matching: find.text('Dark'),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('accent_picker_reset_notice')),
            findsNothing,
          );
          final darkPreviewBox = tester.widget<Container>(
            find.byKey(const ValueKey('accent_preview_surface')),
          );
          expect(darkPreviewBox.color, const Color(0xFF000000));
          expect(appState.customAccentHex, isNull);

          // Invalid hex shows inline error and disables Apply without silent truncation
          final hexField = find.byKey(const ValueKey('accent_hex_text_field'));
          await tester.ensureVisible(hexField);
          await tester.pumpAndSettle();
          await tester.enterText(hexField, '#12345678');
          await tester.pumpAndSettle();
          expect(
            find.textContaining('Alpha transparency is not supported'),
            findsOneWidget,
          );
          expect(
            tester
                .widget<FilledButton>(
                  find.byKey(const ValueKey('accent_apply_button')),
                )
                .onPressed,
            isNull,
          );

          // Enter valid lowercase with whitespace -> enables Apply
          await tester.enterText(hexField, '  1a2b3c  ');
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<FilledButton>(
                  find.byKey(const ValueKey('accent_apply_button')),
                )
                .onPressed,
            isNotNull,
          );

          // Cancel discards draft
          final cancelBtn = find.byKey(const ValueKey('accent_cancel_button'));
          await tester.ensureVisible(cancelBtn);
          await tester.pumpAndSettle();
          await tester.tap(cancelBtn);
          await tester.pumpAndSettle();
          expect(appState.customAccentHex, isNull);

          // Focus restored to accent row after pop!
          final focusedNode = FocusManager.instance.primaryFocus;
          expect(
            focusedNode?.debugLabel,
            equals('appearance_accent_color_row'),
          );

          // Re-open, select named quick swatch & Apply
          await tester.tap(
            find.byKey(const ValueKey('appearance_accent_color_tile')),
          );
          await tester.pumpAndSettle();
          final crimsonSwatch = find.bySemanticsLabel('Crimson');
          await tester.ensureVisible(crimsonSwatch);
          await tester.pumpAndSettle();
          await tester.tap(crimsonSwatch);
          await tester.pumpAndSettle();
          final applyBtn = find.byKey(const ValueKey('accent_apply_button'));
          await tester.ensureVisible(applyBtn);
          await tester.pumpAndSettle();
          await tester.tap(applyBtn);
          await tester.pumpAndSettle();

          expect(appState.customAccentHex, '#B91C1C');
          expect(find.textContaining('#B91C1C'), findsOneWidget);

          // Re-open, tap Use palette default & Apply removes stored accent while preserving AMOLED
          await tester.tap(
            find.byKey(const ValueKey('appearance_accent_color_tile')),
          );
          await tester.pumpAndSettle();
          final resetBtn = find.byKey(
            const ValueKey('accent_use_default_button'),
          );
          await tester.ensureVisible(resetBtn);
          await tester.pumpAndSettle();
          await tester.tap(resetBtn);
          await tester.pumpAndSettle();
          expect(
            find.textContaining('Reset to palette default queued'),
            findsOneWidget,
          );
          await tester.ensureVisible(applyBtn);
          await tester.pumpAndSettle();
          await tester.tap(applyBtn);
          await tester.pumpAndSettle();
          expect(appState.customAccentHex, isNull);
          expect(appState.amoledPitchBlack, isTrue);
        },
      );

      testWidgets(
        'preserves hue across grayscale SV drag, lays out suggested swatches horizontally, and supports RTL hex + narrow landscape with keyboard IME',
        (tester) async {
          final appState = AppState.instance;
          await appState.setThemePalette(AppThemePalette.dynamicTheme);
          // Verify horizontal swatch wrap on 360dp phone portrait first.
          tester.view.physicalSize = const Size(360, 780);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);

          await tester.pumpWidget(
            _wrapTestApp(appState, home: const AccentColorPickerScreen()),
          );
          await tester.pumpAndSettle();

          final swatchesWrap = find.byKey(
            const ValueKey('accent_suggested_swatches_wrap'),
          );
          await tester.ensureVisible(swatchesWrap);
          await tester.pumpAndSettle();
          final terracottaRect = tester.getRect(
            find.bySemanticsLabel('Terracotta'),
          );
          final cobaltRect = tester.getRect(find.bySemanticsLabel('Cobalt'));
          final emeraldRect = tester.getRect(find.bySemanticsLabel('Emerald'));
          expect(cobaltRect.top, equals(terracottaRect.top));
          expect(emeraldRect.top, equals(terracottaRect.top));
          expect(cobaltRect.left, greaterThan(terracottaRect.left));

          // Now verify grayscale SV hue preservation & RTL + narrow landscape with IME.
          tester.view.physicalSize = const Size(560, 320);

          await tester.pumpWidget(
            _wrapTestApp(
              appState,
              locale: const Locale('ar'),
              home: const AccentColorPickerScreen(),
            ),
          );
          await tester.pumpAndSettle();

          // Verify Hex field enforces LTR direction inside RTL locale
          final textField = tester.widget<TextField>(
            find.byKey(const ValueKey('accent_hex_text_field')),
          );
          expect(textField.textDirection, TextDirection.ltr);

          // Adjust Hue to ~120°, then drop Saturation to 0 (grayscale), then raise Saturation -> hue stays 120°!
          final hueSliderFinder = find.descendant(
            of: find.byKey(const ValueKey('accent_hue_slider')),
            matching: find.byType(Slider),
          );
          final satSliderFinder = find.descendant(
            of: find.byKey(const ValueKey('accent_saturation_slider')),
            matching: find.byType(Slider),
          );
          tester.widget<Slider>(hueSliderFinder).onChanged?.call(120.0);
          await tester.pump();
          tester.widget<Slider>(satSliderFinder).onChanged?.call(0.0);
          await tester.pump();
          expect(
            tester.widget<Slider>(hueSliderFinder).value,
            closeTo(120.0, 1.0),
          );
          tester.widget<Slider>(satSliderFinder).onChanged?.call(80.0);
          await tester.pump();
          expect(
            tester.widget<Slider>(hueSliderFinder).value,
            closeTo(120.0, 1.0),
          );

          // Scroll down cleanly to Apply button under narrow landscape + simulated IME bottom inset
          await tester.ensureVisible(
            find.byKey(const ValueKey('accent_apply_button')),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        'meets Flutter accessibility guidelines across Amber, Light Bootstrap, and AMOLED Custom Accent',
        (tester) async {
          final appState = AppState.instance;
          final cases =
              <
                (
                  AppThemePalette palette,
                  String? hex,
                  bool amoled,
                  ThemeData theme,
                )
              >[
                (
                  AppThemePalette.openWrtMainline,
                  null,
                  false,
                  LuciTheme.buildLightTheme(
                    palette: AppThemePalette.openWrtMainline,
                  ),
                ),
                (
                  AppThemePalette.dynamicTheme,
                  '#0E7490',
                  true,
                  LuciTheme.buildDarkTheme(
                    palette: AppThemePalette.dynamicTheme,
                    customAccentSeed: const Color(0xFF0E7490),
                    amoledPitchBlack: true,
                  ),
                ),
                (
                  AppThemePalette.amber,
                  null,
                  false,
                  LuciTheme.buildDarkTheme(palette: AppThemePalette.amber),
                ),
              ];

          for (final entry in cases) {
            await appState.setThemePalette(entry.$1);
            await appState.setCustomAccentHex(entry.$2);
            await appState.setAmoledPitchBlack(entry.$3);

            final handle = tester.ensureSemantics();
            await tester.pumpWidget(
              _wrapTestApp(
                appState,
                theme: entry.$4,
                home: const AppearanceSettingsScreen(),
              ),
            );
            await tester.pumpAndSettle();
            await expectLater(
              tester,
              meetsGuideline(androidTapTargetGuideline),
            );
            await expectLater(
              tester,
              meetsGuideline(labeledTapTargetGuideline),
            );
            await expectLater(tester, meetsGuideline(textContrastGuideline));

            await tester.pumpWidget(
              _wrapTestApp(
                appState,
                theme: entry.$4,
                home: const AccentColorPickerScreen(),
              ),
            );
            await tester.pumpAndSettle();
            await expectLater(
              tester,
              meetsGuideline(androidTapTargetGuideline),
            );
            await expectLater(
              tester,
              meetsGuideline(labeledTapTargetGuideline),
            );
            await expectLater(tester, meetsGuideline(textContrastGuideline));
            handle.dispose();
          }
        },
      );
    },
  );

  group('LuCIApp root integration & resume lifecycle', () {
    testWidgets(
      'mounts with saved appearance, skips interpolation on brightness/AMOLED flip, preserves form state, and refreshes dynamic colors on resume',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'themeMode': 'dark',
          'appThemePalette': 'openWrtMainline',
          'amoledPitchBlack': true,
        });
        final appState = AppState.instance;
        final session = appState.sessionControllerForTesting!;
        session.dynamicColorFirstFrameWaitForTesting = Duration.zero;
        var dynamicProbeCount = 0;
        session.getCorePaletteOverrideForTesting = () async {
          dynamicProbeCount++;
          return (
            light: ColorScheme.fromSeed(seedColor: Colors.blue),
            dark: ColorScheme.fromSeed(
              seedColor: Colors.blue,
              brightness: Brightness.dark,
            ),
          );
        };
        final mockPrefs = await SharedPreferences.getInstance();
        await AppState.preHydrate(prefs: mockPrefs);
        session.disposeDynamicColorTimersForTesting();

        await tester.pumpWidget(const ProviderScope(child: LuCIApp()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final materialApp = tester.widget<MaterialApp>(
          find.byType(MaterialApp),
        );
        expect(materialApp.themeMode, ThemeMode.dark);
        expect(
          materialApp.darkTheme?.scaffoldBackgroundColor,
          const Color(0xFF000000),
        );
        expect(materialApp.highContrastDarkTheme, isNotNull);
        expect(
          materialApp.highContrastDarkTheme?.scaffoldBackgroundColor,
          const Color(0xFF000000),
        );

        // Verify splash timer completes cleanly without hanging
        await tester.pump(const Duration(seconds: 3));
        await tester.pump(const Duration(milliseconds: 350));

        // Push stateful form route and confirm user input survives live appearance updates
        final navState = LuciToastManager.navigatorKey.currentState!;
        final formController = TextEditingController();
        addTearDown(formController.dispose);
        unawaited(
          navState.push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: TextFormField(
                  key: const ValueKey('stateful_form_field'),
                  controller: formController,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('stateful_form_field')),
          'preserved-across-theme',
        );

        // Resume lifecycle triggers single dynamic color refresh through root listener
        final countBeforeResume = dynamicProbeCount;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(dynamicProbeCount, greaterThan(countBeforeResume));

        // Brightness flip sets no-animation transition style and keeps form route intact
        await appState.setThemeMode(ThemeMode.light);
        await appState.setCustomAccentHex('#0F766E');
        await tester.pump();
        final switchedApp = tester.widget<MaterialApp>(
          find.byType(MaterialApp),
        );
        expect(switchedApp.themeAnimationStyle, AnimationStyle.noAnimation);
        expect(formController.text, equals('preserved-across-theme'));
        expect(
          find.byKey(const ValueKey('stateful_form_field')),
          findsOneWidget,
        );

        session.disposeDynamicColorTimersForTesting();
      },
    );

    testWidgets(
      'high-contrast Light Amber primary (#C2410C) is invariant when toggling AMOLED',
      (tester) async {
        addTearDown(() {
          tester.binding.platformDispatcher
              .clearAccessibilityFeaturesTestValue();
          tester.binding.platformDispatcher.clearPlatformBrightnessTestValue();
        });
        tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(highContrast: true);
        tester.binding.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;

        SharedPreferences.setMockInitialValues({
          'themeMode': 'light',
          'appThemePalette': 'amber',
          'amoledPitchBlack': false,
        });
        final appState = AppState.instance;
        final session = appState.sessionControllerForTesting!;
        session.dynamicColorFirstFrameWaitForTesting = Duration.zero;
        final mockPrefs = await SharedPreferences.getInstance();
        await AppState.preHydrate(prefs: mockPrefs);
        session.disposeDynamicColorTimersForTesting();

        await tester.pumpWidget(const ProviderScope(child: LuCIApp()));
        await tester.pump();
        await tester.pump(const Duration(seconds: 3));
        await tester.pump(const Duration(milliseconds: 350));

        final appBefore = tester.widget<MaterialApp>(find.byType(MaterialApp));
        expect(appBefore.highContrastTheme, isNull);
        final navContextBefore = LuciToastManager.navigatorKey.currentContext!;
        expect(
          Theme.of(navContextBefore).colorScheme.primary,
          const Color(0xFFC2410C),
        );

        // Enable AMOLED while staying in Light mode + OS High Contrast
        await appState.setAmoledPitchBlack(true);
        await tester.pump();

        final appAfter = tester.widget<MaterialApp>(find.byType(MaterialApp));
        expect(appAfter.highContrastTheme, isNull);
        expect(
          appAfter.highContrastDarkTheme?.scaffoldBackgroundColor,
          const Color(0xFF000000),
        );
        final navContextAfter = LuciToastManager.navigatorKey.currentContext!;
        expect(
          Theme.of(navContextAfter).colorScheme.primary,
          const Color(0xFFC2410C),
        );

        session.disposeDynamicColorTimersForTesting();
      },
    );
  });
}
