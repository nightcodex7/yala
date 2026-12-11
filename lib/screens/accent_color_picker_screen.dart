// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/luci_app_bar.dart';

class AccentColorPickerScreen extends ConsumerStatefulWidget {
  const AccentColorPickerScreen({super.key});

  @override
  ConsumerState<AccentColorPickerScreen> createState() =>
      _AccentColorPickerScreenState();
}

class _AccentColorPickerScreenState
    extends ConsumerState<AccentColorPickerScreen> {
  late final TextEditingController _hexController;
  final FocusNode _hexFocusNode = FocusNode(debugLabel: 'accent_hex_input');

  late bool _draftIsDefault;
  late HSVColor _draftHsv;
  late HexInputValidation _hexValidation;
  Brightness? _previewBrightness;
  bool _isSubmitting = false;
  bool _submitFailed = false;
  bool _initializedDraft = false;

  // 1-slot local preview ThemeData memoization to keep dragging responsive
  Brightness? _cachedPreviewBrightness;
  AppThemePalette? _cachedPreviewPalette;
  ColorScheme? _cachedPreviewDynamic;
  int? _cachedPreviewSeedArgb;
  bool? _cachedPreviewAmoled;
  bool? _cachedPreviewHighContrast;
  ThemeData? _cachedPreviewTheme;

  @override
  void initState() {
    super.initState();
    _hexController = TextEditingController();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initializedDraft) return;
    _initializedDraft = true;

    final theme = Theme.of(context);
    final appState = ref.read(appStateProvider);
    final savedColor = appState.appearance.effectiveCustomAccentColor;
    final seedColor = savedColor ?? theme.colorScheme.primary;

    _previewBrightness ??= theme.brightness;
    _draftIsDefault = savedColor == null;
    _draftHsv = _hsvFromColorPreservingHue(seedColor, fallbackHue: 210.0);
    final canonical = AppearanceHexCodec.format(seedColor);
    _hexController.text = canonical;
    _hexValidation = AppearanceHexCodec.validateInput(canonical);
  }

  @override
  void dispose() {
    _hexController.dispose();
    _hexFocusNode.dispose();
    super.dispose();
  }

  HSVColor _hsvFromColorPreservingHue(
    Color color, {
    required double fallbackHue,
  }) {
    final hsv = HSVColor.fromColor(color);
    final useFallbackHue = hsv.saturation < 0.001 || hsv.value < 0.001;
    return useFallbackHue ? hsv.withHue(fallbackHue) : hsv;
  }

  Color _paletteBasePrimaryForBrightness(
    AppAppearanceSettings appearance,
    DynamicColorPair dynamicPair,
    Brightness brightness,
  ) {
    final dyn = brightness == Brightness.dark
        ? (dynamicPair.dark ?? LuciTheme.fallbackDynamicDark)
        : (dynamicPair.light ?? LuciTheme.fallbackDynamicLight);
    final baseTheme = LuciTheme.resolveTheme(
      brightness: brightness,
      palette: appearance.palette,
      dynamicColorScheme: dyn,
      amoledPitchBlack: appearance.amoledPitchBlack,
    );
    return baseTheme.colorScheme.primary;
  }

  ThemeData _resolvePreviewTheme({
    required Brightness previewBrightness,
    required AppAppearanceSettings appearance,
    required DynamicColorPair dynamicPair,
    required bool highContrast,
  }) {
    final dynamicScheme = appearance.palette == AppThemePalette.dynamicTheme
        ? (previewBrightness == Brightness.dark
              ? (dynamicPair.dark ?? LuciTheme.fallbackDynamicDark)
              : (dynamicPair.light ?? LuciTheme.fallbackDynamicLight))
        : null;
    final seedColor = (!appearance.supportsCustomAccent || _draftIsDefault)
        ? null
        : _draftHsv.toColor();
    final seedArgb = seedColor?.toARGB32();
    final amoled =
        previewBrightness == Brightness.dark && appearance.amoledPitchBlack;

    if (_cachedPreviewTheme != null &&
        _cachedPreviewBrightness == previewBrightness &&
        _cachedPreviewPalette == appearance.palette &&
        _cachedPreviewDynamic == dynamicScheme &&
        _cachedPreviewSeedArgb == seedArgb &&
        _cachedPreviewAmoled == amoled &&
        _cachedPreviewHighContrast == highContrast) {
      return _cachedPreviewTheme!;
    }

    final resolved = LuciTheme.resolveTheme(
      brightness: previewBrightness,
      palette: appearance.palette,
      dynamicColorScheme: dynamicScheme,
      customAccentSeed: seedColor,
      amoledPitchBlack: amoled,
      highContrast: highContrast,
    );
    _cachedPreviewBrightness = previewBrightness;
    _cachedPreviewPalette = appearance.palette;
    _cachedPreviewDynamic = dynamicScheme;
    _cachedPreviewSeedArgb = seedArgb;
    _cachedPreviewAmoled = amoled;
    _cachedPreviewHighContrast = highContrast;
    _cachedPreviewTheme = resolved;
    return resolved;
  }

  void _updateFromHsv(HSVColor nextHsv) {
    final normalizedColor = nextHsv.toColor();
    final hex = AppearanceHexCodec.format(normalizedColor);
    setState(() {
      _draftIsDefault = false;
      _submitFailed = false;
      _draftHsv = nextHsv;
      _hexValidation = HexInputValidation.valid(hex, normalizedColor);
    });
    _syncControllerWithoutBreakingIme(hex);
  }

  void _syncControllerWithoutBreakingIme(String hex) {
    if (_hexController.text == hex) return;
    _hexController.value = TextEditingValue(
      text: hex,
      selection: TextSelection.collapsed(offset: hex.length),
    );
  }

  void _onHexTextChanged(String raw) {
    final validation = AppearanceHexCodec.validateInput(raw);
    setState(() {
      _draftIsDefault = false;
      _submitFailed = false;
      _hexValidation = validation;
      if (validation.isValid && validation.color != null) {
        _draftHsv = _hsvFromColorPreservingHue(
          validation.color!,
          fallbackHue: _draftHsv.hue,
        );
      }
    });
  }

  void _selectResetDraft(
    AppAppearanceSettings appearance,
    DynamicColorPair dynamicPair,
    Brightness effectiveAppBrightness,
  ) {
    final defaultColor = _paletteBasePrimaryForBrightness(
      appearance,
      dynamicPair,
      effectiveAppBrightness,
    );
    final canonical = AppearanceHexCodec.format(defaultColor);
    setState(() {
      _draftIsDefault = true;
      _submitFailed = false;
      _draftHsv = _hsvFromColorPreservingHue(
        defaultColor,
        fallbackHue: _draftHsv.hue,
      );
      _hexValidation = HexInputValidation.valid(canonical, defaultColor);
    });
    _syncControllerWithoutBreakingIme(canonical);
  }

  Future<void> _submit(AppState appState) async {
    if (_isSubmitting || !appState.appearance.supportsCustomAccent) return;
    final String? canonicalToSave;
    if (_draftIsDefault) {
      canonicalToSave = null;
    } else {
      if (!_hexValidation.isValid || _hexValidation.canonicalHex == null) {
        return;
      }
      canonicalToSave = _hexValidation.canonicalHex;
    }

    setState(() {
      _isSubmitting = true;
      _submitFailed = false;
    });

    final ok = await appState.setCustomAccentHex(canonicalToSave);
    if (!mounted) {
      // Caller popped while async write was still in progress;
      // AppearanceSettingsScreen observes AppState save status directly.
      return;
    }

    final route = ModalRoute.of(context);
    if (ok) {
      if (route != null && !route.isCurrent) {
        // Already popping (e.g., Cancel/Back pressed during exit animation) or
        // covered by another route; never pop AppearanceSettingsScreen below.
        if (route.isActive) {
          setState(() {
            _isSubmitting = false;
            _submitFailed = false;
          });
        }
        return;
      }
      Navigator.of(context).pop(true);
      return;
    }

    if (route != null && !route.isActive) {
      return;
    }

    setState(() {
      _isSubmitting = false;
      _submitFailed = true;
    });
  }

  String? _errorMessageForValidation(
    HexInputValidation validation,
    AppLocalizations? l10n,
  ) {
    if (_draftIsDefault || validation.isValid) return null;
    return switch (validation.error) {
      HexInputErrorReason.empty =>
        l10n?.accentPickerHexErrorEmpty ??
            'Enter a 6-digit hex color such as #185FA7.',
      HexInputErrorReason.alphaNotAllowed =>
        l10n?.accentPickerHexErrorAlpha ??
            'Alpha transparency is not supported. Use 6 hex digits (#RRGGBB).',
      HexInputErrorReason.shorthandNotAllowed =>
        l10n?.accentPickerHexErrorShorthand ??
            'Shorthand hex is not supported. Enter all 6 digits (#RRGGBB).',
      HexInputErrorReason.incomplete || HexInputErrorReason.tooLong =>
        l10n?.accentPickerHexErrorLength ??
            'Enter all 6 hexadecimal digits (0-9, A-F).',
      HexInputErrorReason.invalidCharacters =>
        l10n?.accentPickerHexErrorInvalid ??
            'Use only hexadecimal characters (0-9, A-F) with an optional #.',
      null => null,
    };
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
    final appState = ref.read(appStateProvider);
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;

    final previewBrightness = _previewBrightness ?? baseTheme.brightness;
    final previewTheme = _resolvePreviewTheme(
      previewBrightness: previewBrightness,
      appearance: appearance,
      dynamicPair: dynamicPair,
      highContrast: highContrast,
    );

    final canCustomizeAccent = appearance.supportsCustomAccent;
    final basePalettePrimary = _paletteBasePrimaryForBrightness(
      appearance,
      dynamicPair,
      previewBrightness,
    );
    final inputSwatchColor = (!canCustomizeAccent || _draftIsDefault)
        ? basePalettePrimary
        : _draftHsv.toColor();
    final canApply =
        canCustomizeAccent &&
        !_isSubmitting &&
        (_draftIsDefault || _hexValidation.isValid);

    final quickSwatches = <(String label, Color color)>[
      (l10n?.accentSwatchTerracotta ?? 'Terracotta', const Color(0xFFC2410C)),
      (l10n?.accentSwatchCobalt ?? 'Cobalt', const Color(0xFF185FA7)),
      (l10n?.accentSwatchEmerald ?? 'Emerald', const Color(0xFF15803D)),
      (l10n?.accentSwatchIndigo ?? 'Indigo', const Color(0xFF4338CA)),
      (l10n?.accentSwatchPlum ?? 'Plum', const Color(0xFF7E22CE)),
      (l10n?.accentSwatchCrimson ?? 'Crimson', const Color(0xFFB91C1C)),
      (l10n?.accentSwatchTeal ?? 'Teal', const Color(0xFF0F766E)),
      (l10n?.accentSwatchSlate ?? 'Slate', const Color(0xFF475569)),
    ];

    return Theme(
      data: routeTheme,
      child: Builder(
        builder: (context) {
          final colorScheme = Theme.of(context).colorScheme;
          return Scaffold(
            appBar: LuciAppBar(
              title: l10n?.accentPickerTitle ?? 'Accent color',
            ),
            body: SafeArea(
              top: false,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final useTwoColumns =
                      constraints.maxWidth >= 720 &&
                      constraints.maxHeight >= 360;

                  final controlsColumn = Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!canCustomizeAccent) ...[
                        Container(
                          key: const ValueKey('accent_picker_locked_notice'),
                          padding: const EdgeInsets.all(12),
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: colorScheme.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: colorScheme.outline),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.lock_outline_rounded,
                                size: 20,
                                color: colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  l10n?.accentPickerRequiresMaterialYou ??
                                      'Custom accent colors unlock only when Material You is selected.',
                                  style: TextStyle(
                                    color: colorScheme.onSurfaceVariant,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      Opacity(
                        opacity: canCustomizeAccent ? 1.0 : 0.55,
                        child: _buildControlsCard(
                          context,
                          l10n: l10n,
                          colorScheme: colorScheme,
                          quickSwatches: quickSwatches,
                          enabled: canCustomizeAccent,
                          validationError: canCustomizeAccent
                              ? _errorMessageForValidation(_hexValidation, l10n)
                              : null,
                        ),
                      ),
                      if (_submitFailed) ...[
                        const SizedBox(height: 12),
                        Semantics(
                          liveRegion: true,
                          container: true,
                          child: Container(
                            key: const ValueKey('accent_picker_save_error'),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: colorScheme.errorContainer,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: colorScheme.error),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.error_outline_rounded,
                                  color: colorScheme.onErrorContainer,
                                  size: 20,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    l10n?.appearanceSaveError ??
                                        "Couldn't save appearance preference.",
                                    style: TextStyle(
                                      color: colorScheme.onErrorContainer,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                      if (canCustomizeAccent &&
                          _draftIsDefault &&
                          appearance.effectiveCustomAccentHex != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          key: const ValueKey('accent_picker_reset_notice'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: colorScheme.surfaceContainerHigh,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: colorScheme.outline),
                          ),
                          child: Text(
                            l10n?.accentPickerResetPendingNotice ??
                                'Reset to palette default queued. Tap Apply to save.',
                            style: TextStyle(
                              color: colorScheme.onSurfaceVariant,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      _buildActionButtons(
                        context,
                        l10n: l10n,
                        canApply: canApply,
                        onResetDefault: canCustomizeAccent
                            ? () => _selectResetDraft(
                                appearance,
                                dynamicPair,
                                baseTheme.brightness,
                              )
                            : null,
                        onCancel: () {
                          final route = ModalRoute.of(context);
                          if (route != null && !route.isCurrent) return;
                          Navigator.of(context).pop(false);
                        },
                        onApply: () => _submit(appState),
                      ),
                    ],
                  );

                  final previewSection = _buildPreviewCard(
                    context,
                    l10n: l10n,
                    previewTheme: previewTheme,
                    previewBrightness: previewBrightness,
                    inputSwatchColor: inputSwatchColor,
                    onPreviewBrightnessChanged: (b) {
                      setState(() {
                        _previewBrightness = b;
                      });
                    },
                  );

                  return SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    child: useTwoColumns
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(flex: 5, child: previewSection),
                              const SizedBox(width: 16),
                              Expanded(flex: 6, child: controlsColumn),
                            ],
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              previewSection,
                              const SizedBox(height: 16),
                              controlsColumn,
                            ],
                          ),
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildPreviewCard(
    BuildContext context, {
    required AppLocalizations? l10n,
    required ThemeData previewTheme,
    required Brightness previewBrightness,
    required Color inputSwatchColor,
    required ValueChanged<Brightness> onPreviewBrightnessChanged,
  }) {
    final outerCs = Theme.of(context).colorScheme;
    final previewCs = previewTheme.colorScheme;
    final previewTokens = previewTheme.extension<LuciAppearanceTokens>()!;

    return Container(
      decoration: LuciCardStyles.standardCard(context),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                Text(
                  l10n?.accentPickerPreviewTitle ?? 'Preview',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: outerCs.onSurface,
                  ),
                ),
                SegmentedButton<Brightness>(
                  key: const ValueKey('accent_preview_brightness_toggle'),
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.standard,
                    tapTargetSize: MaterialTapTargetSize.padded,
                    minimumSize: WidgetStatePropertyAll(Size(48, 48)),
                  ),
                  segments: [
                    ButtonSegment<Brightness>(
                      value: Brightness.light,
                      icon: const Icon(Icons.light_mode_rounded, size: 16),
                      label: Text(l10n?.themeModeLight ?? 'Light'),
                    ),
                    ButtonSegment<Brightness>(
                      value: Brightness.dark,
                      icon: const Icon(Icons.dark_mode_rounded, size: 16),
                      label: Text(l10n?.themeModeDark ?? 'Dark'),
                    ),
                  ],
                  selected: <Brightness>{previewBrightness},
                  onSelectionChanged: (sel) {
                    if (sel.isNotEmpty) {
                      onPreviewBrightnessChanged(sel.first);
                    }
                  },
                ),
              ],
            ),
          ),
          Theme(
            data: previewTheme,
            child: Container(
              key: const ValueKey('accent_preview_surface'),
              color: previewTheme.scaffoldBackgroundColor,
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      _SwatchPairChip(
                        label: l10n?.accentPickerInputSwatchLabel ?? 'Input',
                        swatchColor: inputSwatchColor,
                        borderColor: previewTokens.controlOutline,
                        textColor: previewCs.onSurface,
                      ),
                      _SwatchPairChip(
                        label:
                            l10n?.accentPickerResolvedSwatchLabel ?? 'Resolved',
                        swatchColor: previewCs.primary,
                        borderColor: previewTokens.controlOutline,
                        textColor: previewCs.onSurface,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: previewTheme.cardTheme.color ?? previewCs.surface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: previewTokens.subtleBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 12,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            FilledButton(
                              onPressed: () {},
                              child: Text(
                                l10n?.accentPickerPreviewSampleAction ??
                                    'Primary action',
                              ),
                            ),
                            Text(
                              l10n?.accentPickerPreviewSampleLink ??
                                  'Accent label',
                              style: TextStyle(
                                color: previewTokens.accentForeground,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          l10n?.accentPickerPreviewSampleBody ??
                              'Body text remains legible across neutral surfaces.',
                          style: TextStyle(
                            color: previewCs.onSurface,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: previewTokens.selectionContainer,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  l10n?.accentPickerPreviewSampleControl ??
                                      'Selected option',
                                  style: TextStyle(
                                    color: previewTokens.onSelectionContainer,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ),
                            Semantics(
                              label:
                                  l10n?.accentPickerPreviewSampleControl ??
                                  'Selected option',
                              child: Switch(value: true, onChanged: (_) {}),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildControlsCard(
    BuildContext context, {
    required AppLocalizations? l10n,
    required ColorScheme colorScheme,
    required List<(String label, Color color)> quickSwatches,
    required bool enabled,
    required String? validationError,
  }) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      decoration: LuciCardStyles.standardCard(context),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SvColorPad(
            hsv: _draftHsv,
            semanticsLabel:
                l10n?.accentPickerSvPadLabel ?? 'Saturation and value selector',
            borderColor: colorScheme.outline,
            onChanged: enabled ? _updateFromHsv : null,
          ),
          const SizedBox(height: 16),
          _ColorComponentSlider(
            key: const ValueKey('accent_hue_slider'),
            label: l10n?.accentPickerHueLabel ?? 'Hue',
            value: _draftHsv.hue,
            max: 360.0,
            valueLabel: '${_draftHsv.hue.round()}°',
            onChanged: enabled
                ? (val) => _updateFromHsv(_draftHsv.withHue(val))
                : null,
          ),
          _ColorComponentSlider(
            key: const ValueKey('accent_saturation_slider'),
            label: l10n?.accentPickerSaturationLabel ?? 'Saturation',
            value: _draftHsv.saturation * 100.0,
            max: 100.0,
            valueLabel: '${(_draftHsv.saturation * 100).round()}%',
            onChanged: enabled
                ? (val) => _updateFromHsv(_draftHsv.withSaturation(val / 100.0))
                : null,
          ),
          _ColorComponentSlider(
            key: const ValueKey('accent_value_slider'),
            label: l10n?.accentPickerValueLabel ?? 'Brightness',
            value: _draftHsv.value * 100.0,
            max: 100.0,
            valueLabel: '${(_draftHsv.value * 100).round()}%',
            onChanged: enabled
                ? (val) => _updateFromHsv(_draftHsv.withValue(val / 100.0))
                : null,
          ),
          const SizedBox(height: 12),
          Semantics(
            enabled: enabled,
            child: Text(
              l10n?.accentPickerQuickSwatchesLabel ?? 'Suggested swatches',
              style: textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.bold,
                color: colorScheme.onSurface,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            key: const ValueKey('accent_suggested_swatches_wrap'),
            alignment: WrapAlignment.start,
            spacing: 8,
            runSpacing: 8,
            children: quickSwatches.map((entry) {
              final isSelected =
                  enabled &&
                  !_draftIsDefault &&
                  _draftHsv.toColor().toARGB32() == entry.$2.toARGB32();
              return Semantics(
                button: true,
                selected: isSelected,
                enabled: enabled,
                label: entry.$1,
                child: InkWell(
                  onTap: enabled
                      ? () {
                          final hsv = _hsvFromColorPreservingHue(
                            entry.$2,
                            fallbackHue: _draftHsv.hue,
                          );
                          _updateFromHsv(hsv);
                        }
                      : null,
                  customBorder: const CircleBorder(),
                  child: SizedBox(
                    width: 48,
                    height: 48,
                    child: Center(
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: entry.$2,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: isSelected
                                ? colorScheme.primary
                                : colorScheme.outline,
                            width: isSelected ? 2.5 : 1.5,
                          ),
                        ),
                        child: isSelected
                            ? Icon(
                                Icons.check_rounded,
                                size: 18,
                                color: LuciContrast.pickForeground(entry.$2),
                              )
                            : null,
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 16),
          Directionality(
            textDirection: TextDirection.ltr,
            child: TextField(
              key: const ValueKey('accent_hex_text_field'),
              controller: _hexController,
              focusNode: _hexFocusNode,
              enabled: enabled,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                labelText: l10n?.accentPickerHexLabel ?? 'Hex color',
                hintText: '#185FA7',
                helperText:
                    l10n?.accentPickerHexHelper ??
                    'Enter 6-digit sRGB hex (#RRGGBB).',
                helperMaxLines: 2,
                errorText: validationError,
                errorMaxLines: 3,
              ),
              onChanged: enabled ? _onHexTextChanged : null,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionButtons(
    BuildContext context, {
    required AppLocalizations? l10n,
    required bool canApply,
    required VoidCallback? onResetDefault,
    required VoidCallback onCancel,
    required VoidCallback onApply,
  }) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 12,
      children: [
        OutlinedButton.icon(
          key: const ValueKey('accent_use_default_button'),
          onPressed: (_isSubmitting || onResetDefault == null)
              ? null
              : onResetDefault,
          style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
          icon: const Icon(Icons.restart_alt_rounded, size: 18),
          label: Text(
            l10n?.accentPickerUseDefaultAction ?? 'Use palette default',
          ),
        ),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            TextButton(
              key: const ValueKey('accent_cancel_button'),
              onPressed: onCancel,
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              child: Text(l10n?.actionCancel ?? 'Cancel'),
            ),
            FilledButton(
              key: const ValueKey('accent_apply_button'),
              onPressed: canApply ? onApply : null,
              style: FilledButton.styleFrom(minimumSize: const Size(88, 48)),
              child: _isSubmitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2.2),
                    )
                  : Text(l10n?.actionApply ?? 'Apply'),
            ),
          ],
        ),
      ],
    );
  }
}

class _SwatchPairChip extends StatelessWidget {
  final String label;
  final Color swatchColor;
  final Color borderColor;
  final Color textColor;

  const _SwatchPairChip({
    required this.label,
    required this.swatchColor,
    required this.borderColor,
    required this.textColor,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: swatchColor,
            shape: BoxShape.circle,
            border: Border.all(color: borderColor, width: 1.5),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            color: textColor,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _ColorComponentSlider extends StatelessWidget {
  final String label;
  final double value;
  final double max;
  final String valueLabel;
  final ValueChanged<double>? onChanged;

  const _ColorComponentSlider({
    super.key,
    required this.label,
    required this.value,
    required this.max,
    required this.valueLabel,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isEnabled = onChanged != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          enabled: isEnabled,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    color: colorScheme.onSurface,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                valueLabel,
                style: TextStyle(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
        Semantics(
          label: label,
          value: valueLabel,
          enabled: isEnabled,
          child: Slider(
            value: value.clamp(0.0, max),
            min: 0.0,
            max: max,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}

class _SvColorPad extends StatelessWidget {
  final HSVColor hsv;
  final String semanticsLabel;
  final Color borderColor;
  final ValueChanged<HSVColor>? onChanged;

  const _SvColorPad({
    required this.hsv,
    required this.semanticsLabel,
    required this.borderColor,
    required this.onChanged,
  });

  void _updateFromOffset(Offset localPosition, Size size) {
    final handler = onChanged;
    if (handler == null || size.width <= 0 || size.height <= 0) return;
    final sat = (localPosition.dx / size.width).clamp(0.0, 1.0);
    final val = (1.0 - localPosition.dy / size.height).clamp(0.0, 1.0);
    handler(hsv.withSaturation(sat).withValue(val));
  }

  @override
  Widget build(BuildContext context) {
    final pureHueColor = HSVColor.fromAHSV(1.0, hsv.hue, 1.0, 1.0).toColor();
    return Semantics(
      label: semanticsLabel,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          const height = 160.0;
          final size = Size(width, height);
          return GestureDetector(
            onPanDown: onChanged != null
                ? (d) => _updateFromOffset(d.localPosition, size)
                : null,
            onPanUpdate: onChanged != null
                ? (d) => _updateFromOffset(d.localPosition, size)
                : null,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Container(
                height: height,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: borderColor, width: 1.5),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    CustomPaint(
                      painter: _SvPadPainter(
                        hueColor: pureHueColor,
                        saturation: hsv.saturation,
                        value: hsv.value,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _SvPadPainter extends CustomPainter {
  final Color hueColor;
  final double saturation;
  final double value;

  const _SvPadPainter({
    required this.hueColor,
    required this.saturation,
    required this.value,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;

    final satShader = LinearGradient(
      colors: [Colors.white, hueColor],
    ).createShader(rect);
    canvas.drawRect(rect, Paint()..shader = satShader);

    final valShader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Colors.transparent, Colors.black],
    ).createShader(rect);
    canvas.drawRect(rect, Paint()..shader = valShader);

    final cx = (saturation * size.width).clamp(0.0, size.width);
    final cy = ((1.0 - value) * size.height).clamp(0.0, size.height);
    final center = Offset(cx, cy);

    canvas.drawCircle(
      center,
      10,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0,
    );
    canvas.drawCircle(
      center,
      10,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8,
    );
  }

  @override
  bool shouldRepaint(covariant _SvPadPainter oldDelegate) =>
      oldDelegate.hueColor != hueColor ||
      oldDelegate.saturation != saturation ||
      oldDelegate.value != value;
}
