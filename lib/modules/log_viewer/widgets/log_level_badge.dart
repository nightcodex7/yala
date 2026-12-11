// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import '../../../design/luci_design_system.dart';
import '../models/log_entry.dart';

class LogLevelBadge extends StatelessWidget {
  final LogLevel level;

  const LogLevelBadge({super.key, required this.level});

  ({Color foreground, Color background, Color border}) _badgeColors(
    BuildContext context,
  ) {
    final theme = Theme.of(context);
    final tokens = theme.extension<LuciAppearanceTokens>();
    final isEnhanced = tokens?.isEnhancedPath ?? false;

    switch (level) {
      case LogLevel.emergency:
      case LogLevel.alert:
      case LogLevel.critical:
      case LogLevel.error:
        if (isEnhanced) {
          return (
            foreground: tokens!.error.foreground,
            background: tokens.error.background,
            border: tokens.error.border,
          );
        }
        final err = theme.colorScheme.error;
        return (
          foreground: err,
          background: err.withValues(alpha: 0.15),
          border: err.withValues(alpha: 0.5),
        );
      case LogLevel.warning:
        if (isEnhanced) {
          return (
            foreground: tokens!.warning.foreground,
            background: tokens.warning.background,
            border: tokens.warning.border,
          );
        }
        return (
          foreground: LuciStatusColors.warningText(context),
          background: LuciStatusColors.warningBg(context),
          border: LuciStatusColors.warningBorder(context),
        );
      case LogLevel.notice:
      case LogLevel.info:
        if (isEnhanced) {
          return (
            foreground: tokens!.info.foreground,
            background: tokens.info.background,
            border: tokens.info.border,
          );
        }
        final primary = theme.colorScheme.primary;
        return (
          foreground: primary,
          background: primary.withValues(alpha: 0.15),
          border: primary.withValues(alpha: 0.5),
        );
      case LogLevel.debug:
      case LogLevel.unknown:
        final fg = theme.colorScheme.onSurfaceVariant;
        return (
          foreground: fg,
          background: theme.colorScheme.surfaceContainerHigh,
          border: isEnhanced
              ? tokens!.controlOutline
              : fg.withValues(alpha: 0.5),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = _badgeColors(context);
    final label = level.name.toUpperCase();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: palette.border, width: 1),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: palette.foreground,
          fontSize: 10,
          fontWeight: FontWeight.bold,
          letterSpacing: 0.5,
        ),
      ),
    );
  }
}
