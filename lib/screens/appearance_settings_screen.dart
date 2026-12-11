// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/screens/accent_color_picker_screen.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/luci_app_bar.dart';
import 'package:yet_another_luci_app/widgets/theme_preview_thumbnail.dart';

class AppearanceSettingsScreen extends ConsumerStatefulWidget {
  const AppearanceSettingsScreen({super.key});

  @override
  ConsumerState<AppearanceSettingsScreen> createState() =>
      _AppearanceSettingsScreenState();
}

class _AppearanceSettingsScreenState
    extends ConsumerState<AppearanceSettingsScreen> {
  final FocusNode _accentRowFocusNode = FocusNode(
    debugLabel: 'appearance_accent_color_row',
  );

  bool _saveFailed = false;
  Future<bool> Function(AppState appState)? _lastFailedAction;

  // Lightweight memoized cache for candidate palette ThemeData previews.
  Brightness? _cachedPreviewBrightness;
  bool? _cachedPreviewAmoled;
  bool? _cachedPreviewHighContrast;
  String? _cachedPreviewCustomHex;
  DynamicColorPair? _cachedPreviewDynamicPair;
  Map<AppThemePalette, ThemeData>? _cachedPalettePreviewThemes;

  Map<AppThemePalette, ThemeData> _resolvePalettePreviewThemes({
    required Brightness previewBrightness,
    required AppAppearanceSettings appearance,
    required DynamicColorPair dynamicPair,
    required bool highContrast,
  }) {
    if (_cachedPalettePreviewThemes != null &&
        _cachedPreviewBrightness == previewBrightness &&
        _cachedPreviewAmoled == appearance.amoledPitchBlack &&
        _cachedPreviewHighContrast == highContrast &&
        _cachedPreviewCustomHex == appearance.customAccentHex &&
        _cachedPreviewDynamicPair == dynamicPair) {
      return _cachedPalettePreviewThemes!;
    }

    final resolved = <AppThemePalette, ThemeData>{};
    final customSeed = appearance.customAccentColor;
    for (final palette in AppThemePalette.values) {
      final isDynamic = palette == AppThemePalette.dynamicTheme;
      final dynamicScheme = isDynamic
          ? (previewBrightness == Brightness.dark
                ? (dynamicPair.dark ?? LuciTheme.fallbackDynamicDark)
                : (dynamicPair.light ?? LuciTheme.fallbackDynamicLight))
          : null;
      final paletteHighContrast =
          highContrast &&
          appearance
              .copyWith(palette: palette)
              .hasEnhancedAppearanceFor(previewBrightness);

      resolved[palette] = LuciTheme.resolveTheme(
        brightness: previewBrightness,
        palette: palette,
        dynamicColorScheme: dynamicScheme,
        customAccentSeed: isDynamic ? customSeed : null,
        amoledPitchBlack: appearance.amoledPitchBlack,
        highContrast: paletteHighContrast,
      );
    }

    _cachedPreviewBrightness = previewBrightness;
    _cachedPreviewAmoled = appearance.amoledPitchBlack;
    _cachedPreviewHighContrast = highContrast;
    _cachedPreviewCustomHex = appearance.customAccentHex;
    _cachedPreviewDynamicPair = dynamicPair;
    _cachedPalettePreviewThemes = resolved;
    return resolved;
  }

  @override
  void dispose() {
    _accentRowFocusNode.dispose();
    super.dispose();
  }

  Future<void> _executeSave(
    AppState appState,
    Future<bool> Function(AppState state) action,
  ) async {
    setState(() {
      _saveFailed = false;
      _lastFailedAction = action;
    });
    final ok = await action(appState);
    if (!mounted) return;
    setState(() {
      _saveFailed = !ok;
      if (ok) {
        _lastFailedAction = null;
      }
    });
  }

  Future<void> _openAccentPicker(BuildContext context) async {
    if (!ref.read(appStateProvider).appearance.supportsCustomAccent) return;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (context) => const AccentColorPickerScreen(),
      ),
    );
    if (mounted) {
      _accentRowFocusNode.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final baseTheme = Theme.of(context);
    final routeTheme = LuciTheme.withVerifiedControlOutlines(baseTheme);
    final appearance = ref.watch(appStateProvider.select((s) => s.appearance));
    final dynamicPair = ref.watch(
      appStateProvider.select((s) => s.dynamicColorPair),
    );
    final accentSaveInProgress = ref.watch(
      appStateProvider.select((s) => s.customAccentSaveInProgress),
    );
    final accentSaveFailed = ref.watch(
      appStateProvider.select((s) => s.lastCustomAccentSaveFailed),
    );
    final failedAccentHex = ref.watch(
      appStateProvider.select((s) => s.failedCustomAccentHex),
    );
    final appState = ref.read(appStateProvider);

    return Theme(
      data: routeTheme,
      child: Builder(
        builder: (context) {
          final theme = Theme.of(context);
          final colorScheme = theme.colorScheme;
          final tokens = LuciTheme.tokensOf(context);
          final previewBrightness = switch (appearance.themeMode) {
            ThemeMode.light => Brightness.light,
            ThemeMode.dark => Brightness.dark,
            ThemeMode.system => MediaQuery.platformBrightnessOf(context),
          };
          final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
          final palettePreviewThemes = _resolvePalettePreviewThemes(
            previewBrightness: previewBrightness,
            appearance: appearance,
            dynamicPair: dynamicPair,
            highContrast: highContrast,
          );
          final outlineColor = colorScheme.outline;

          return Scaffold(
            appBar: LuciAppBar(title: l10n?.appearanceSection ?? 'Appearance'),
            body: SafeArea(
              top: false,
              child: ListView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16.0,
                  vertical: 12.0,
                ),
                children: [
                  if (_saveFailed ||
                      accentSaveInProgress ||
                      accentSaveFailed) ...[
                    _buildSaveStatusBanner(
                      context,
                      appState: appState,
                      l10n: l10n,
                      tokens: tokens,
                      accentSaveInProgress: accentSaveInProgress,
                      accentSaveFailed: accentSaveFailed,
                      failedAccentHex: failedAccentHex,
                    ),
                    const SizedBox(height: 16),
                  ],
                  _buildGroupHeader(
                    context,
                    l10n?.appearanceDisplayGroup ?? 'Display',
                    Icons.brightness_medium_rounded,
                  ),
                  const SizedBox(height: 8),
                  _buildDisplaySection(
                    context,
                    appState,
                    appearance.themeMode,
                    l10n,
                  ),
                  const SizedBox(height: 24),
                  _buildGroupHeader(
                    context,
                    l10n?.appearancePaletteGroup ?? 'Palette',
                    Icons.palette_outlined,
                  ),
                  const SizedBox(height: 8),
                  _buildPaletteSection(
                    context,
                    appState,
                    appearance: appearance,
                    dynamicPair: dynamicPair,
                    palettePreviewThemes: palettePreviewThemes,
                    l10n: l10n,
                  ),
                  const SizedBox(height: 24),
                  _buildGroupHeader(
                    context,
                    l10n?.appearanceCustomizationGroup ?? 'Customization',
                    Icons.tune_rounded,
                  ),
                  const SizedBox(height: 8),
                  _buildCustomizationSection(
                    context,
                    appState,
                    appearance: appearance,
                    effectiveBrightness: previewBrightness,
                    outlineColor: outlineColor,
                    tokens: tokens,
                    l10n: l10n,
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSaveStatusBanner(
    BuildContext context, {
    required AppState appState,
    required AppLocalizations? l10n,
    required LuciAppearanceTokens tokens,
    required bool accentSaveInProgress,
    required bool accentSaveFailed,
    required String? failedAccentHex,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    if (accentSaveInProgress && !_saveFailed && !accentSaveFailed) {
      return Semantics(
        liveRegion: true,
        container: true,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: tokens.info.background,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tokens.info.border),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: tokens.info.accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  l10n?.appearanceAccentSaveInProgress ??
                      'Saving accent color…',
                  style: TextStyle(
                    color: tokens.info.foreground,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final isAccentErr = accentSaveFailed;
    final msg = isAccentErr
        ? (failedAccentHex != null
              ? (l10n?.appearanceAccentSaveFailedHex(failedAccentHex) ??
                    'Couldn\'t save custom accent color ($failedAccentHex).')
              : (l10n?.appearanceAccentSaveFailed ??
                    'Couldn\'t save accent preference.'))
        : (l10n?.appearanceSaveError ??
              'Couldn\'t save appearance preference.');

    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        key: const ValueKey('appearance_save_error_banner'),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: colorScheme.errorContainer,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: colorScheme.error),
        ),
        child: Row(
          children: [
            Icon(
              Icons.error_outline_rounded,
              color: colorScheme.onErrorContainer,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                msg,
                style: TextStyle(
                  color: colorScheme.onErrorContainer,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () {
                if (isAccentErr) {
                  final hex = failedAccentHex;
                  unawaited(
                    _executeSave(
                      appState,
                      (state) => state.setCustomAccentHex(hex),
                    ),
                  );
                } else if (_lastFailedAction != null) {
                  unawaited(_executeSave(appState, _lastFailedAction!));
                }
              },
              style: TextButton.styleFrom(
                foregroundColor: colorScheme.onErrorContainer,
                minimumSize: const Size(48, 48),
              ),
              child: Text(l10n?.actionRetry ?? 'Retry'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGroupHeader(BuildContext context, String title, IconData icon) {
    final tokens = LuciTheme.tokensOf(context);
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 4),
      child: Row(
        children: [
          Icon(icon, size: 16, color: tokens.accentForeground),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.bold,
                color: colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDisplaySection(
    BuildContext context,
    AppState appState,
    ThemeMode currentMode,
    AppLocalizations? l10n,
  ) {
    final options = <(ThemeMode mode, String label, IconData icon)>[
      (
        ThemeMode.system,
        l10n?.themeModeSystem ?? 'System',
        Icons.brightness_auto_rounded,
      ),
      (
        ThemeMode.light,
        l10n?.themeModeLight ?? 'Light',
        Icons.light_mode_rounded,
      ),
      (ThemeMode.dark, l10n?.themeModeDark ?? 'Dark', Icons.dark_mode_rounded),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final fitsSegmented = _canFitDisplaySegments(
          context,
          maxWidth: constraints.maxWidth,
          labels: options.map((o) => o.$2).toList(),
        );
        if (fitsSegmented) {
          return SizedBox(
            width: double.infinity,
            child: SegmentedButton<ThemeMode>(
              key: const ValueKey('appearance_display_segmented'),
              style: const ButtonStyle(
                visualDensity: VisualDensity.standard,
                tapTargetSize: MaterialTapTargetSize.padded,
                minimumSize: WidgetStatePropertyAll(Size(48, 48)),
              ),
              segments: options
                  .map(
                    (opt) => ButtonSegment<ThemeMode>(
                      value: opt.$1,
                      icon: Icon(opt.$3, size: 18),
                      label: Text(opt.$2, maxLines: 1, softWrap: false),
                    ),
                  )
                  .toList(),
              selected: <ThemeMode>{currentMode},
              onSelectionChanged: (selection) {
                if (selection.isEmpty) return;
                unawaited(
                  _executeSave(
                    appState,
                    (state) => state.setThemeMode(selection.first),
                  ),
                );
              },
            ),
          );
        }

        // Fallback to stacked RadioGroup when labels or 48x48 targets don't fit
        return Container(
          key: const ValueKey('appearance_display_radio_group'),
          decoration: LuciCardStyles.standardCard(context),
          clipBehavior: Clip.antiAlias,
          child: Material(
            type: MaterialType.transparency,
            child: RadioGroup<ThemeMode>(
              groupValue: currentMode,
              onChanged: (mode) {
                if (mode == null) return;
                unawaited(
                  _executeSave(appState, (state) => state.setThemeMode(mode)),
                );
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < options.length; i++) ...[
                    if (i > 0) const Divider(height: 1),
                    RadioListTile<ThemeMode>(
                      value: options[i].$1,
                      title: Text(options[i].$2),
                      secondary: Icon(options[i].$3),
                      controlAffinity: ListTileControlAffinity.trailing,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 4,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  bool _canFitDisplaySegments(
    BuildContext context, {
    required double maxWidth,
    required List<String> labels,
  }) {
    if (!maxWidth.isFinite || maxWidth <= 0) return false;
    final perSegment = maxWidth / labels.length;
    if (perSegment < 48.0) return false;

    final textScaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.maybeOf(context) ?? TextDirection.ltr;
    final labelStyle =
        Theme.of(context).textTheme.labelLarge ??
        const TextStyle(fontSize: 14, fontWeight: FontWeight.w500);

    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: labelStyle),
        textDirection: direction,
        textScaler: textScaler,
        maxLines: 1,
      )..layout();
      // Account for icon/check + horizontal segment padding + borders
      final neededWidth = painter.width + 44.0;
      if (neededWidth > perSegment) {
        return false;
      }
    }
    return true;
  }

  Widget _buildPaletteSection(
    BuildContext context,
    AppState appState, {
    required AppAppearanceSettings appearance,
    required DynamicColorPair dynamicPair,
    required Map<AppThemePalette, ThemeData> palettePreviewThemes,
    required AppLocalizations? l10n,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    const palettes = AppThemePalette.values;

    String paletteTitle(AppThemePalette p) => switch (p) {
      AppThemePalette.amber => l10n?.paletteAmberLabel ?? 'YALA Amber',
      AppThemePalette.dynamicTheme =>
        l10n?.paletteMaterialYouLabel ?? 'Material You',
      AppThemePalette.openWrtMainline =>
        l10n?.paletteLuciBootstrapLabel ?? 'LuCI Bootstrap',
    };

    String paletteSubtitle(AppThemePalette p) {
      switch (p) {
        case AppThemePalette.amber:
          return l10n?.paletteAmberDesc ?? p.subtitle;
        case AppThemePalette.dynamicTheme:
          if (dynamicPair.isKnownUnavailable) {
            return l10n?.paletteMaterialYouUnavailable ??
                'Dynamic wallpaper colors are unavailable on this device. Using built-in fallback.';
          }
          if (dynamicPair.isAvailable && appearance.hasCustomAccent) {
            return l10n?.paletteMaterialYouCustomActive ??
                'Wallpaper colors still provide base surfaces while your custom accent overrides the primary color.';
          }
          return l10n?.paletteMaterialYouDesc ?? p.subtitle;
        case AppThemePalette.openWrtMainline:
          return l10n?.paletteLuciBootstrapDesc ??
              'Blue accents and neutral surfaces.';
      }
    }

    return Container(
      decoration: LuciCardStyles.standardCard(context),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: RadioGroup<AppThemePalette>(
          groupValue: appearance.palette,
          onChanged: (palette) {
            if (palette == null) return;
            unawaited(
              _executeSave(appState, (state) => state.setThemePalette(palette)),
            );
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < palettes.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                RadioListTile<AppThemePalette>(
                  key: ValueKey('appearance_palette_${palettes[i].name}'),
                  value: palettes[i],
                  secondary: ThemePreviewThumbnail(
                    key: ValueKey(
                      'appearance_palette_preview_${palettes[i].name}',
                    ),
                    previewTheme: palettePreviewThemes[palettes[i]]!,
                    isSelected: appearance.palette == palettes[i],
                    semanticLabel:
                        l10n?.appearancePalettePreviewSemantics(
                          paletteTitle(palettes[i]),
                        ) ??
                        '${paletteTitle(palettes[i])} theme preview',
                  ),
                  title: Text(
                    paletteTitle(palettes[i]),
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: colorScheme.onSurface,
                    ),
                  ),
                  subtitle: Text(
                    paletteSubtitle(palettes[i]),
                    style: TextStyle(color: colorScheme.onSurfaceVariant),
                  ),
                  controlAffinity: ListTileControlAffinity.trailing,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 6,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCustomizationSection(
    BuildContext context,
    AppState appState, {
    required AppAppearanceSettings appearance,
    required Brightness effectiveBrightness,
    required Color outlineColor,
    required LuciAppearanceTokens tokens,
    required AppLocalizations? l10n,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final canCustomizeAccent = appearance.supportsCustomAccent;
    final customColor = appearance.effectiveCustomAccentColor;
    final displaySwatchColor = customColor ?? colorScheme.primary;
    final hexLabel = appearance.effectiveCustomAccentHex;
    final paletteLabel = switch (appearance.palette) {
      AppThemePalette.amber => l10n?.paletteAmberLabel ?? 'YALA Amber',
      AppThemePalette.dynamicTheme =>
        l10n?.paletteMaterialYouLabel ?? 'Material You',
      AppThemePalette.openWrtMainline =>
        l10n?.paletteLuciBootstrapLabel ?? 'LuCI Bootstrap',
    };
    final disabledTitleColor = colorScheme.onSurface.withValues(alpha: 0.45);
    final disabledSubtitleColor = colorScheme.onSurfaceVariant.withValues(
      alpha: 0.6,
    );

    return Container(
      decoration: LuciCardStyles.standardCard(context),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const ValueKey('appearance_accent_color_tile'),
              focusNode: _accentRowFocusNode,
              enabled: canCustomizeAccent,
              minTileHeight: 56,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 6,
              ),
              leading: Opacity(
                opacity: canCustomizeAccent ? 1.0 : 0.42,
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: displaySwatchColor,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: canCustomizeAccent
                          ? outlineColor
                          : outlineColor.withValues(alpha: 0.45),
                      width: tokens.highContrast ? 2.0 : 1.5,
                    ),
                  ),
                ),
              ),
              title: Text(
                l10n?.accentColorTitle ?? 'Accent color',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: canCustomizeAccent
                      ? colorScheme.onSurface
                      : disabledTitleColor,
                ),
              ),
              subtitle: !canCustomizeAccent
                  ? Text(
                      l10n?.accentLockedForPalette(paletteLabel) ??
                          'Locked to $paletteLabel. Switch to Material You to customize.',
                      style: TextStyle(color: disabledSubtitleColor),
                    )
                  : (hexLabel == null
                        ? Text(
                            l10n?.accentPaletteDefault ?? 'Palette default',
                            style: TextStyle(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          )
                        : Text.rich(
                            TextSpan(
                              text:
                                  l10n?.accentCustomSummary(
                                    '\u2066$hexLabel\u2069',
                                  ) ??
                                  'Custom · \u2066$hexLabel\u2069',
                            ),
                            style: TextStyle(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          )),
              trailing: Icon(
                canCustomizeAccent
                    ? Icons.chevron_right_rounded
                    : Icons.lock_outline_rounded,
                size: canCustomizeAccent ? 24 : 20,
                color: canCustomizeAccent
                    ? colorScheme.onSurfaceVariant
                    : colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
              ),
              onTap: canCustomizeAccent
                  ? () => _openAccentPicker(context)
                  : null,
            ),
            const Divider(height: 1),
            SwitchListTile(
              key: const ValueKey('appearance_amoled_switch'),
              value: appearance.amoledPitchBlack,
              onChanged: (enabled) {
                unawaited(
                  _executeSave(
                    appState,
                    (state) => state.setAmoledPitchBlack(enabled),
                  ),
                );
              },
              title: Text(
                l10n?.amoledPitchBlackTitle ?? 'AMOLED pitch black',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: colorScheme.onSurface,
                ),
              ),
              subtitle: Text(
                effectiveBrightness == Brightness.dark
                    ? (l10n?.amoledPitchBlackDesc ??
                          'Use true black surfaces in dark mode.')
                    : (l10n?.amoledPitchBlackLightHint ??
                          'Applies automatically whenever app brightness is dark.'),
                style: TextStyle(color: colorScheme.onSurfaceVariant),
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 6,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
