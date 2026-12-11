// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/design/luci_theme_resolver.dart';

/// Compact miniature UI preview card showing how a resolved candidate
/// [previewTheme] looks across YALA's dashboard anatomy (scaffold, app bar,
/// accent pills, telemetry chart card, progress indicator, and bottom
/// navigation bar).
class ThemePreviewThumbnail extends StatelessWidget {
  final ThemeData previewTheme;
  final bool isSelected;
  final Size? size;
  final String? semanticLabel;

  const ThemePreviewThumbnail({
    super.key,
    required this.previewTheme,
    this.isSelected = false,
    this.size,
    this.semanticLabel,
  });

  /// Responsive thumbnail dimensions keeping standard two-line palette rows
  /// compact within [ListTile]'s 56dp leading height while shrinking on tight
  /// viewports or large text scale.
  static Size responsiveSizeFor(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final textScale = MediaQuery.textScalerOf(context).scale(14.0) / 14.0;
    if (screenWidth < 360 || textScale >= 1.8) {
      return const Size(36, 50);
    }
    return const Size(42, 56);
  }

  @override
  Widget build(BuildContext context) {
    final resolvedSize = size ?? responsiveSizeFor(context);
    final outerTheme = Theme.of(context);
    final outerCs = outerTheme.colorScheme;
    final outerTokens = outerTheme.extension<LuciAppearanceTokens>();
    final outerCardBg = outerTheme.cardTheme.color ?? outerCs.surface;

    final Color outerBorderColor;
    if (isSelected) {
      outerBorderColor = outerCs.primary;
    } else if (outerTokens != null && outerTokens.isEnhancedPath) {
      outerBorderColor = outerTokens.controlOutline;
    } else {
      final outline = outerCs.outline.withValues(alpha: 0.72);
      outerBorderColor = LuciContrast.contrastRatio(outline, outerCardBg) >= 2.0
          ? outline
          : outerCs.outline;
    }

    final previewCs = previewTheme.colorScheme;
    final previewTokens = previewTheme.extension<LuciAppearanceTokens>();
    final scaffoldBg = previewTheme.scaffoldBackgroundColor;
    final rawAppBarBg = previewTheme.appBarTheme.backgroundColor;
    final appBarBg =
        (rawAppBarBg != null &&
            rawAppBarBg != Colors.transparent &&
            rawAppBarBg.a > 0.05)
        ? rawAppBarBg
        : scaffoldBg;
    final cardBg = previewTheme.cardTheme.color ?? previewCs.surface;
    final cardBorderColor = switch (previewTheme.cardTheme.shape) {
      RoundedRectangleBorder(:final side)
          when side.style == BorderStyle.solid =>
        side.color,
      _ =>
        previewTokens?.subtleBorder ??
            previewCs.outlineVariant.withValues(alpha: 0.55),
    };
    final navBarBg =
        previewTheme.navigationBarTheme.backgroundColor ??
        previewCs.surfaceContainer;
    final navIndicator =
        previewTheme.navigationBarTheme.indicatorColor ??
        previewTokens?.selectionContainer ??
        previewCs.primaryContainer;
    final navIndicatorIcon =
        previewTheme.navigationBarTheme.iconTheme?.resolve(const {
          WidgetState.selected,
        })?.color ??
        previewTokens?.onSelectionContainer ??
        previewCs.onPrimaryContainer;

    final paletteSpec = _ThumbnailColorSpec(
      scaffoldBg: scaffoldBg,
      appBarBg: appBarBg,
      headerStatusDot: previewTokens?.success.accent ?? previewCs.tertiary,
      headerTitle: previewCs.onSurface.withValues(alpha: 0.78),
      cardBg: cardBg,
      cardBorder: cardBorderColor,
      primary: previewCs.primary,
      onPrimary: previewCs.onPrimary,
      secondary: previewCs.secondary,
      secondaryContainer: previewCs.secondaryContainer,
      onSecondaryContainer: previewCs.onSecondaryContainer,
      selectionContainer:
          previewTokens?.selectionContainer ?? previewCs.primaryContainer,
      onSelectionContainer:
          previewTokens?.onSelectionContainer ?? previewCs.onPrimaryContainer,
      progressTrack: previewCs.surfaceContainerHighest,
      cardLabel: previewCs.onSurface.withValues(alpha: 0.72),
      navBarBg: navBarBg,
      navDivider:
          (previewTokens?.isAmoled == true ||
              previewTokens?.isEnhancedPath == true)
          ? cardBorderColor
          : previewCs.outlineVariant.withValues(alpha: 0.45),
      navIndicator: navIndicator,
      navIndicatorIcon: navIndicatorIcon,
      navMutedIcon: previewCs.onSurfaceVariant.withValues(alpha: 0.58),
      outerBorder: outerBorderColor,
      outerBorderWidth: isSelected ? 2.0 : 1.15,
    );

    final painted = RepaintBoundary(
      child: SizedBox.fromSize(
        size: resolvedSize,
        child: CustomPaint(painter: _ThemeThumbnailPainter(paletteSpec)),
      ),
    );

    if (semanticLabel == null || semanticLabel!.isEmpty) {
      return ExcludeSemantics(child: painted);
    }
    return Semantics(
      label: semanticLabel,
      excludeSemantics: true,
      child: painted,
    );
  }
}

@immutable
class _ThumbnailColorSpec {
  final Color scaffoldBg;
  final Color appBarBg;
  final Color headerStatusDot;
  final Color headerTitle;
  final Color cardBg;
  final Color cardBorder;
  final Color primary;
  final Color onPrimary;
  final Color secondary;
  final Color secondaryContainer;
  final Color onSecondaryContainer;
  final Color selectionContainer;
  final Color onSelectionContainer;
  final Color progressTrack;
  final Color cardLabel;
  final Color navBarBg;
  final Color navDivider;
  final Color navIndicator;
  final Color navIndicatorIcon;
  final Color navMutedIcon;
  final Color outerBorder;
  final double outerBorderWidth;

  const _ThumbnailColorSpec({
    required this.scaffoldBg,
    required this.appBarBg,
    required this.headerStatusDot,
    required this.headerTitle,
    required this.cardBg,
    required this.cardBorder,
    required this.primary,
    required this.onPrimary,
    required this.secondary,
    required this.secondaryContainer,
    required this.onSecondaryContainer,
    required this.selectionContainer,
    required this.onSelectionContainer,
    required this.progressTrack,
    required this.cardLabel,
    required this.navBarBg,
    required this.navDivider,
    required this.navIndicator,
    required this.navIndicatorIcon,
    required this.navMutedIcon,
    required this.outerBorder,
    required this.outerBorderWidth,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _ThumbnailColorSpec &&
          other.scaffoldBg == scaffoldBg &&
          other.appBarBg == appBarBg &&
          other.headerStatusDot == headerStatusDot &&
          other.headerTitle == headerTitle &&
          other.cardBg == cardBg &&
          other.cardBorder == cardBorder &&
          other.primary == primary &&
          other.onPrimary == onPrimary &&
          other.secondary == secondary &&
          other.secondaryContainer == secondaryContainer &&
          other.onSecondaryContainer == onSecondaryContainer &&
          other.selectionContainer == selectionContainer &&
          other.onSelectionContainer == onSelectionContainer &&
          other.progressTrack == progressTrack &&
          other.cardLabel == cardLabel &&
          other.navBarBg == navBarBg &&
          other.navDivider == navDivider &&
          other.navIndicator == navIndicator &&
          other.navIndicatorIcon == navIndicatorIcon &&
          other.navMutedIcon == navMutedIcon &&
          other.outerBorder == outerBorder &&
          other.outerBorderWidth == outerBorderWidth;

  @override
  int get hashCode => Object.hashAll(<Object?>[
    scaffoldBg,
    appBarBg,
    headerStatusDot,
    headerTitle,
    cardBg,
    cardBorder,
    primary,
    onPrimary,
    secondary,
    secondaryContainer,
    onSecondaryContainer,
    selectionContainer,
    onSelectionContainer,
    progressTrack,
    cardLabel,
    navBarBg,
    navDivider,
    navIndicator,
    navIndicatorIcon,
    navMutedIcon,
    outerBorder,
    outerBorderWidth,
  ]);
}

class _ThemeThumbnailPainter extends CustomPainter {
  final _ThumbnailColorSpec spec;

  const _ThemeThumbnailPainter(this.spec);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final outerRadius = (w * 0.21).clamp(7.0, 10.5);
    final outerRect = Offset.zero & size;
    final clipRRect = RRect.fromRectAndRadius(
      outerRect,
      Radius.circular(outerRadius),
    );

    canvas.save();
    canvas.clipRRect(clipRRect);

    // 1. Application background
    canvas.drawRect(outerRect, Paint()..color = spec.scaffoldBg);

    // 2. App bar / Header
    final headerH = h * 0.145;
    canvas.drawRect(
      Rect.fromLTWH(0, 0, w, headerH),
      Paint()..color = spec.appBarBg,
    );
    final statusRadius = (w * 0.042).clamp(1.4, 2.2);
    canvas.drawCircle(
      Offset(w * 0.26, headerH * 0.54),
      statusRadius,
      Paint()..color = spec.headerStatusDot,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.34, headerH * 0.42, w * 0.40, h * 0.042),
        const Radius.circular(1.5),
      ),
      Paint()..color = spec.headerTitle,
    );
    canvas.drawLine(
      Offset(w * 0.08, headerH),
      Offset(w * 0.92, headerH),
      Paint()
        ..color = spec.cardBorder.withValues(alpha: 0.45)
        ..strokeWidth = 0.6,
    );

    final padX = w * 0.11;
    final contentW = w - padX * 2;

    // 3. Action row (primary accent pill + secondary container chip)
    final actionY = h * 0.185;
    final actionH = h * 0.085;
    final primaryPillW = contentW * 0.50;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(padX, actionY, primaryPillW, actionH),
        Radius.circular(actionH * 0.5),
      ),
      Paint()..color = spec.primary,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          padX + primaryPillW * 0.22,
          actionY + actionH * 0.34,
          primaryPillW * 0.56,
          actionH * 0.32,
        ),
        const Radius.circular(1.0),
      ),
      Paint()..color = spec.onPrimary.withValues(alpha: 0.92),
    );

    final secPillX = padX + primaryPillW + w * 0.06;
    final secPillW = contentW - primaryPillW - w * 0.06;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(secPillX, actionY, secPillW, actionH),
        Radius.circular(actionH * 0.5),
      ),
      Paint()..color = spec.secondaryContainer,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          secPillX + secPillW * 0.24,
          actionY + actionH * 0.34,
          secPillW * 0.52,
          actionH * 0.32,
        ),
        const Radius.circular(1.0),
      ),
      Paint()..color = spec.onSecondaryContainer.withValues(alpha: 0.85),
    );

    // 4. Dashboard Card 1 (Real-time graph / telemetry card)
    final card1Rect = Rect.fromLTWH(padX, h * 0.305, contentW, h * 0.285);
    _drawMiniCard(canvas, card1Rect, radius: w * 0.10);

    final innerPad = w * 0.065;
    final card1TextY = card1Rect.top + h * 0.048;
    canvas.drawCircle(
      Offset(card1Rect.left + innerPad + w * 0.03, card1TextY + h * 0.018),
      (w * 0.032).clamp(1.2, 1.8),
      Paint()..color = spec.primary,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          card1Rect.left + innerPad + w * 0.09,
          card1TextY,
          contentW * 0.44,
          h * 0.036,
        ),
        const Radius.circular(1.0),
      ),
      Paint()..color = spec.cardLabel,
    );

    // Simplified sparkline / graphical element
    final gx0 = card1Rect.left + innerPad;
    final gx1 = card1Rect.right - innerPad;
    final gyBase = card1Rect.bottom - h * 0.045;
    final gyTop = card1Rect.top + h * 0.115;
    final spanX = gx1 - gx0;
    final spanY = gyBase - gyTop;

    final primaryLine = Path()
      ..moveTo(gx0, gyBase - spanY * 0.22)
      ..lineTo(gx0 + spanX * 0.26, gyBase - spanY * 0.68)
      ..lineTo(gx0 + spanX * 0.50, gyBase - spanY * 0.34)
      ..lineTo(gx0 + spanX * 0.76, gyBase - spanY * 0.92)
      ..lineTo(gx1, gyBase - spanY * 0.48);

    final fillPath = Path.from(primaryLine)
      ..lineTo(gx1, gyBase)
      ..lineTo(gx0, gyBase)
      ..close();
    canvas.drawPath(
      fillPath,
      Paint()..color = spec.primary.withValues(alpha: 0.18),
    );
    canvas.drawPath(
      primaryLine,
      Paint()
        ..color = spec.primary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    final secondaryLine = Path()
      ..moveTo(gx0, gyBase - spanY * 0.08)
      ..lineTo(gx0 + spanX * 0.34, gyBase - spanY * 0.24)
      ..lineTo(gx0 + spanX * 0.68, gyBase - spanY * 0.14)
      ..lineTo(gx1, gyBase - spanY * 0.30);
    canvas.drawPath(
      secondaryLine,
      Paint()
        ..color = spec.secondary.withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    // 5. Dashboard Card 2 (Secondary container pill + progress indicator)
    final card2Rect = Rect.fromLTWH(padX, h * 0.625, contentW, h * 0.165);
    _drawMiniCard(canvas, card2Rect, radius: w * 0.09);

    final badgeRect = Rect.fromLTWH(
      card2Rect.left + innerPad,
      card2Rect.top + (card2Rect.height - h * 0.065) * 0.5,
      contentW * 0.28,
      h * 0.065,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        badgeRect,
        Radius.circular(badgeRect.height * 0.5),
      ),
      Paint()..color = spec.selectionContainer,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          badgeRect.left + badgeRect.width * 0.25,
          badgeRect.top + badgeRect.height * 0.32,
          badgeRect.width * 0.50,
          badgeRect.height * 0.36,
        ),
        const Radius.circular(1.0),
      ),
      Paint()..color = spec.onSelectionContainer,
    );

    final trackX = badgeRect.right + w * 0.055;
    final trackW = card2Rect.right - innerPad - trackX;
    final trackH = h * 0.044;
    final trackY = card2Rect.top + (card2Rect.height - trackH) * 0.5;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(trackX, trackY, trackW, trackH),
        Radius.circular(trackH * 0.5),
      ),
      Paint()..color = spec.progressTrack,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(trackX, trackY, trackW * 0.66, trackH),
        Radius.circular(trackH * 0.5),
      ),
      Paint()..color = spec.primary,
    );

    // 6. Bottom Navigation Bar
    final navTop = h * 0.835;
    final navH = h - navTop;
    canvas.drawRect(
      Rect.fromLTWH(0, navTop, w, navH),
      Paint()..color = spec.navBarBg,
    );
    canvas.drawLine(
      Offset(0, navTop),
      Offset(w, navTop),
      Paint()
        ..color = spec.navDivider
        ..strokeWidth = 0.7,
    );

    final navCy = navTop + navH * 0.5;
    final mutedDotR = (w * 0.040).clamp(1.3, 2.0);
    canvas.drawCircle(
      Offset(w * 0.22, navCy),
      mutedDotR,
      Paint()..color = spec.navMutedIcon,
    );
    canvas.drawCircle(
      Offset(w * 0.78, navCy),
      mutedDotR,
      Paint()..color = spec.navMutedIcon,
    );

    final activePillW = w * 0.28;
    final activePillH = navH * 0.58;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(w * 0.5, navCy),
          width: activePillW,
          height: activePillH,
        ),
        Radius.circular(activePillH * 0.5),
      ),
      Paint()..color = spec.navIndicator,
    );
    canvas.drawCircle(
      Offset(w * 0.5, navCy),
      (w * 0.046).clamp(1.5, 2.2),
      Paint()..color = spec.navIndicatorIcon,
    );

    canvas.restore();

    // 7. Crisp outer frame border
    final strokeHalf = spec.outerBorderWidth * 0.5;
    final frameRRect = RRect.fromRectAndRadius(
      outerRect.deflate(strokeHalf),
      Radius.circular((outerRadius - strokeHalf).clamp(4.0, outerRadius)),
    );
    canvas.drawRRect(
      frameRRect,
      Paint()
        ..color = spec.outerBorder
        ..style = PaintingStyle.stroke
        ..strokeWidth = spec.outerBorderWidth,
    );
  }

  void _drawMiniCard(Canvas canvas, Rect rect, {required double radius}) {
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    canvas.drawRRect(rrect, Paint()..color = spec.cardBg);
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = spec.cardBorder
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.75,
    );
  }

  @override
  bool shouldRepaint(covariant _ThemeThumbnailPainter oldDelegate) =>
      oldDelegate.spec != spec;
}
