// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import '../design/luci_theme_resolver.dart';
import '../l10n/app_localizations.dart';
import '../utils/router_address_formatter.dart';

/// Shared router host/IP input field with a collapsible, attached HTTPS toggle
/// strip positioned directly beneath the address box.
class RouterAddressField extends StatefulWidget {
  final TextEditingController controller;
  final FocusNode? focusNode;
  final Key? fieldKey;
  final Key? toggleRowKey;
  final Key? expandToggleKey;
  final Key? collapseToggleKey;
  final Key? toggleKey;
  final bool useHttps;
  final ValueChanged<bool> onHttpsChanged;
  final bool? isExpanded;
  final ValueChanged<bool>? onExpandedChanged;
  final String? tooltipMessage;
  final String? labelText;
  final bool fitLabelToWidth;
  final String? helperText;
  final Widget? suffixIcon;
  final String? Function(String?)? validator;
  final TextInputAction? textInputAction;
  final EdgeInsets scrollPadding;
  final bool enabled;
  final bool compact;
  final double borderRadius;
  final Color? fillColor;
  final Color? borderColor;
  final Color? focusedBorderColor;
  final Color? activeAccentColor;

  const RouterAddressField({
    super.key,
    required this.controller,
    required this.useHttps,
    required this.onHttpsChanged,
    this.focusNode,
    this.fieldKey,
    this.toggleRowKey,
    this.expandToggleKey,
    this.collapseToggleKey,
    this.toggleKey,
    this.isExpanded,
    this.onExpandedChanged,
    this.tooltipMessage,
    this.labelText,
    this.fitLabelToWidth = false,
    this.helperText,
    this.suffixIcon,
    this.validator,
    this.textInputAction,
    this.scrollPadding = const EdgeInsets.all(20),
    this.enabled = true,
    this.compact = false,
    this.borderRadius = 14,
    this.fillColor,
    this.borderColor,
    this.focusedBorderColor,
    this.activeAccentColor,
  });

  /// Detects a typed or pasted `http://` or `https://` scheme in
  /// [controller.text], strips only the scheme/path while preserving `:port`
  /// and selection offset safely, and returns the extracted `useHttps` state or
  /// `null` when no scheme prefix was stripped.
  static bool? syncControllerScheme(TextEditingController controller) {
    final rawText = controller.text;
    final extracted = RouterAddressFormatter.extractSchemeOnInput(rawText);
    if (!extracted.didStripPrefix) {
      return null;
    }

    final prefixStartIdx = rawText.indexOf(extracted.formattedAddress);
    final prefixEndInRaw = prefixStartIdx >= 0
        ? prefixStartIdx
        : (rawText.length - extracted.formattedAddress.length).clamp(
            0,
            rawText.length,
          );
    final oldSelection = controller.selection;
    final int targetOffset;
    if (!oldSelection.isValid || oldSelection.baseOffset >= rawText.length) {
      targetOffset = extracted.formattedAddress.length;
    } else {
      targetOffset = (oldSelection.baseOffset - prefixEndInRaw).clamp(
        0,
        extracted.formattedAddress.length,
      );
    }

    controller.value = TextEditingValue(
      text: extracted.formattedAddress,
      selection: TextSelection.collapsed(offset: targetOffset),
    );
    return extracted.explicitUseHttps;
  }

  @override
  State<RouterAddressField> createState() => _RouterAddressFieldState();
}

class _RouterAddressFieldState extends State<RouterAddressField> {
  bool _internalExpanded = false;

  bool get _effectiveExpanded => widget.isExpanded ?? _internalExpanded;

  void _setExpanded(bool expanded) {
    if (widget.onExpandedChanged != null) {
      widget.onExpandedChanged!(expanded);
    } else if (_internalExpanded != expanded) {
      setState(() {
        _internalExpanded = expanded;
      });
    }
  }

  @override
  void didUpdateWidget(covariant RouterAddressField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Unmanaged dialogs auto-reveal the switch only when HTTPS becomes active.
    if (widget.isExpanded == null && !oldWidget.useHttps && widget.useHttps) {
      _internalExpanded = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final tokens = theme.extension<LuciAppearanceTokens>();
    final l10n = AppLocalizations.of(context);

    final effectiveBorderColor =
        widget.borderColor ??
        ((tokens != null && tokens.isEnhancedPath)
            ? tokens.controlOutline
            : colorScheme.outlineVariant.withValues(alpha: 0.55));
    final effectiveFocusedColor =
        widget.focusedBorderColor ?? colorScheme.primary;
    final effectiveAccent = widget.activeAccentColor ?? colorScheme.primary;
    final effectiveFillColor =
        widget.fillColor ??
        colorScheme.surfaceContainerHighest.withValues(alpha: 0.35);

    final topBorderRadius = BorderRadius.vertical(
      top: Radius.circular(widget.borderRadius),
      bottom: Radius.zero,
    );
    final bottomBorderRadius = BorderRadius.vertical(
      top: Radius.zero,
      bottom: Radius.circular(widget.borderRadius),
    );

    final resolvedLabelText =
        widget.labelText ?? l10n?.routerAddressLabel ?? 'Router Address';

    Widget textField = TextFormField(
      key: widget.fieldKey,
      controller: widget.controller,
      focusNode: widget.focusNode,
      enabled: widget.enabled,
      style: TextStyle(color: colorScheme.onSurface),
      keyboardType: TextInputType.url,
      scrollPadding: widget.scrollPadding,
      autofillHints: const [AutofillHints.url],
      textInputAction: widget.textInputAction,
      validator: widget.validator,
      decoration: InputDecoration(
        label: widget.fitLabelToWidth
            ? FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(resolvedLabelText),
              )
            : Text(resolvedLabelText),
        hintText: widget.compact ? widget.helperText : null,
        isDense: widget.compact,
        filled: true,
        fillColor: effectiveFillColor,
        border: OutlineInputBorder(
          borderRadius: topBorderRadius,
          borderSide: BorderSide(color: effectiveBorderColor),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: topBorderRadius,
          borderSide: BorderSide(color: effectiveBorderColor),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: topBorderRadius,
          borderSide: BorderSide(
            color: effectiveBorderColor.withValues(alpha: 0.5),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: topBorderRadius,
          borderSide: BorderSide(color: effectiveFocusedColor, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: topBorderRadius,
          borderSide: BorderSide(color: colorScheme.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: topBorderRadius,
          borderSide: BorderSide(color: colorScheme.error, width: 1.5),
        ),
        prefixIcon: Icon(Icons.router_outlined, color: effectiveAccent),
        suffixIcon: widget.suffixIcon,
        errorMaxLines: 2,
      ),
    );

    if (widget.tooltipMessage != null && widget.tooltipMessage!.isNotEmpty) {
      textField = Tooltip(message: widget.tooltipMessage, child: textField);
    }

    final borderSide = BorderSide(
      color: widget.useHttps
          ? effectiveAccent.withValues(alpha: 0.45)
          : effectiveBorderColor,
    );
    final toggleLabel = l10n?.loginHttpsToggleLabel ?? 'Use HTTPS';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        textField,
        DecoratedBox(
          key: widget.toggleRowKey,
          decoration: BoxDecoration(
            color: widget.useHttps
                ? effectiveAccent.withValues(alpha: 0.08)
                : effectiveFillColor.withValues(alpha: 0.72),
            borderRadius: bottomBorderRadius,
            border: Border(
              left: borderSide,
              right: borderSide,
              bottom: borderSide,
            ),
          ),
          child: AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeInOut,
            alignment: Alignment.topCenter,
            child: _effectiveExpanded
                ? _buildExpandedBar(
                    context: context,
                    theme: theme,
                    colorScheme: colorScheme,
                    l10n: l10n,
                    toggleLabel: toggleLabel,
                    effectiveAccent: effectiveAccent,
                    bottomBorderRadius: bottomBorderRadius,
                  )
                : _buildCollapsedBar(
                    colorScheme: colorScheme,
                    toggleLabel: toggleLabel,
                    effectiveAccent: effectiveAccent,
                    bottomBorderRadius: bottomBorderRadius,
                  ),
          ),
        ),
        if (!widget.compact &&
            widget.helperText != null &&
            widget.helperText!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 14, right: 14, top: 6),
            child: Text(
              widget.helperText!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildCollapsedBar({
    required ColorScheme colorScheme,
    required String toggleLabel,
    required Color effectiveAccent,
    required BorderRadius bottomBorderRadius,
  }) {
    return Semantics(
      button: true,
      expanded: false,
      label: '$toggleLabel (${widget.useHttps ? 'HTTPS' : 'HTTP'})',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: widget.expandToggleKey,
          borderRadius: bottomBorderRadius,
          onTap: widget.enabled ? () => _setExpanded(true) : null,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: widget.compact ? 22 : 24),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 12,
                vertical: widget.compact ? 2 : 3,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    widget.useHttps
                        ? Icons.lock_rounded
                        : Icons.lock_open_rounded,
                    size: 13,
                    color: widget.useHttps
                        ? effectiveAccent
                        : colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      widget.useHttps ? 'HTTPS' : 'HTTP',
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.0,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.4,
                        color: widget.useHttps
                            ? effectiveAccent
                            : colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildExpandedBar({
    required BuildContext context,
    required ThemeData theme,
    required ColorScheme colorScheme,
    required AppLocalizations? l10n,
    required String toggleLabel,
    required Color effectiveAccent,
    required BorderRadius bottomBorderRadius,
  }) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: bottomBorderRadius,
        onTap: widget.enabled
            ? () => widget.onHttpsChanged(!widget.useHttps)
            : null,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: widget.compact ? 38 : 48),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 12,
              vertical: widget.compact ? 2 : 6,
            ),
            child: Row(
              children: [
                Icon(
                  widget.useHttps
                      ? Icons.lock_rounded
                      : Icons.lock_open_rounded,
                  size: widget.compact ? 17 : 18,
                  color: widget.useHttps
                      ? effectiveAccent
                      : colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: widget.compact
                      ? Text(
                          toggleLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: widget.useHttps
                                ? effectiveAccent
                                : colorScheme.onSurface,
                          ),
                        )
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              toggleLabel,
                              style: theme.textTheme.labelLarge?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: widget.useHttps
                                    ? effectiveAccent
                                    : colorScheme.onSurface,
                              ),
                            ),
                            Text(
                              widget.useHttps
                                  ? (l10n?.loginHttpsToggleOnHint ??
                                        'Encrypted connection (HTTPS)')
                                  : (l10n?.loginHttpsToggleOffHint ??
                                        'Standard local connection (HTTP)'),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                ),
                const SizedBox(width: 6),
                Switch.adaptive(
                  key: widget.toggleKey,
                  value: widget.useHttps,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: widget.enabled ? widget.onHttpsChanged : null,
                ),
                const SizedBox(width: 2),
                IconButton(
                  key: widget.collapseToggleKey,
                  padding: const EdgeInsets.all(4),
                  constraints: const BoxConstraints(
                    minWidth: 32,
                    minHeight: 32,
                  ),
                  visualDensity: VisualDensity.compact,
                  tooltip: toggleLabel,
                  icon: Icon(
                    Icons.keyboard_arrow_up_rounded,
                    size: 18,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  onPressed: widget.enabled ? () => _setExpanded(false) : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
