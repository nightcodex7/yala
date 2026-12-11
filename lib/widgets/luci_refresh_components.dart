// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/cupertino.dart' show CupertinoActivityIndicator;
import 'package:flutter/foundation.dart' show clampDouble;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design/luci_design_system.dart';
import 'luci_toast.dart';

/// A standardized pull-to-refresh widget that provides consistent
/// visual feedback and behavior across all screens in the app.
class LuciPullToRefresh extends StatefulWidget {
  const LuciPullToRefresh({
    super.key,
    required this.onRefresh,
    required this.child,
    this.displacement = 40.0,
    this.edgeOffset = 0.0,
    this.backgroundColor,
    this.color,
    this.strokeWidth = RefreshProgressIndicator.defaultStrokeWidth,
    this.semanticsLabel,
    this.semanticsValue,
    this.triggerMode = RefreshIndicatorTriggerMode.onEdge,
    this.notificationPredicate = defaultScrollNotificationPredicate,
  });

  /// The function to call when the user pulls to refresh.
  final RefreshCallback onRefresh;

  /// The widget below this widget in the tree.
  final Widget child;

  /// The distance from the child's top or bottom edge to where the refresh
  /// indicator will settle.
  final double displacement;

  /// The offset where [RefreshProgressIndicator] starts to appear on drag start.
  final double edgeOffset;

  /// The progress indicator's background color.
  final Color? backgroundColor;

  /// The progress indicator's foreground color.
  final Color? color;

  /// The progress indicator's stroke width.
  final double strokeWidth;

  /// The semantic label for the refresh indicator.
  final String? semanticsLabel;

  /// The semantic value for the refresh indicator.
  final String? semanticsValue;

  /// Defines how the refresh is triggered.
  final RefreshIndicatorTriggerMode triggerMode;

  /// A check that specifies whether a [ScrollNotification] should be
  /// handled by this widget.
  final ScrollNotificationPredicate notificationPredicate;

  @override
  State<LuciPullToRefresh> createState() => _LuciPullToRefreshState();
}

enum _PullRefreshPhase { idle, dragging, armed, refreshing }

class _LuciPullToRefreshState extends State<LuciPullToRefresh>
    with TickerProviderStateMixin {
  // Deadzone before the indicator appears so accidental micro-taps and small
  // top bounces stay visually quiet.
  static const double _kPullDeadzone = 20.0;

  // Deliberate downward finger travel required past the leading edge to arm.
  static const double _kTriggerPullDistance = 132.0;

  // Hysteresis floor: retreating back above this threshold cleanly un-arms.
  static const double _kUnarmPullDistance = 112.0;

  // Caps minimum bouncing overscroll proportionally on compact viewports/dialogs.
  static const double _kMaxMinBouncingOverscroll = 44.0;
  static const double _kMinBouncingViewportRatio = 0.08;

  // Anti-accidental-refresh guards.
  static const double _kMaxEdgeExtentAtStart = 1.0;
  static const double _kMaxEdgeDriftDuringDrag = 24.0;
  static const double _kMaxPreOverscrollDownward = 36.0;
  static const double _kDiagonalMinDx = 24.0;
  static const double _kDiagonalRatio = 0.75;

  // Native overlay vertical motion parameters (relative to edgeOffset).
  static const double _kHiddenTopOffset = -40.0;
  static const double _kPeekTopOffset = -24.0;
  static const double _kMinArmedOffset = 56.0;
  static const double _kArmedExtraOffset = 24.0;
  static const double _kMaxOverPullExtra = 28.0;

  static const Duration _kMotionDuration = Duration(milliseconds: 200);
  static const Duration _kHapticCooldown = Duration(milliseconds: 300);

  late final AnimationController _snapController;
  late final AnimationController _retractController;
  late final AnimationController _dismissController;

  _PullRefreshPhase _phase = _PullRefreshPhase.idle;
  bool _isTrackingDrag = false;
  bool _disqualified = false;
  bool _enteredOverscroll = false;

  Offset? _dragStartGlobalPosition;
  double? _overscrollAnchorY;
  double _rawPull = 0.0;
  double _visualOverscroll = 0.0;
  double _pullProgress = 0.0;
  double _maxExtentBeforeSeen = 0.0;

  double _retractStartProgress = 0.0;
  double _retractStartY = 0.0;
  double _snapStartY = 0.0;
  DateTime? _lastHapticAt;

  @override
  void initState() {
    super.initState();
    _snapController = AnimationController(
      duration: _kMotionDuration,
      vsync: this,
    );
    _retractController = AnimationController(
      duration: _kMotionDuration,
      vsync: this,
    )..addStatusListener(_handleRetractStatusChanged);
    _dismissController = AnimationController(
      duration: _kMotionDuration,
      vsync: this,
    )..addStatusListener(_handleDismissStatusChanged);
  }

  @override
  void dispose() {
    _snapController.dispose();
    _retractController.dispose();
    _dismissController.dispose();
    super.dispose();
  }

  void _handleRetractStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      setState(() {
        _retractStartProgress = 0.0;
        _retractStartY = 0.0;
      });
    }
  }

  void _handleDismissStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed &&
        mounted &&
        _phase == _PullRefreshPhase.refreshing) {
      _dismissController.reset();
      _snapController.reset();
      setState(() {
        _phase = _PullRefreshPhase.idle;
        _resetPullMetrics();
      });
    }
  }

  void _resetPullMetrics() {
    _isTrackingDrag = false;
    _disqualified = false;
    _enteredOverscroll = false;
    _dragStartGlobalPosition = null;
    _overscrollAnchorY = null;
    _rawPull = 0.0;
    _visualOverscroll = 0.0;
    _pullProgress = 0.0;
    _maxExtentBeforeSeen = 0.0;
  }

  /// Resting vertical offset (relative to [widget.edgeOffset]) while spinning,
  /// matching Flutter's native `RefreshIndicator.displacement` behavior.
  double get _restTopOffset => widget.displacement;

  double get _armedDragOffset =>
      math.max(widget.displacement + _kArmedExtraOffset, _kMinArmedOffset);

  double _dragFractionForRawPull(double rawPull) {
    if (rawPull <= _kPullDeadzone) return 0.0;
    return (rawPull - _kPullDeadzone) /
        (_kTriggerPullDistance - _kPullDeadzone);
  }

  double _computeDragTopOffset(double progress, double dragFraction) {
    if (progress <= 0.0 || dragFraction <= 0.0) {
      return _kHiddenTopOffset;
    }
    if (dragFraction <= 1.0) {
      final double eased = Curves.easeOutQuad.transform(dragFraction);
      return lerpDouble(_kPeekTopOffset, _armedDragOffset, eased)!;
    }
    final double excess = dragFraction - 1.0;
    final double overPull =
        _kMaxOverPullExtra * (1.0 - math.exp(-excess * 1.35));
    return _armedDragOffset + overPull;
  }

  void _emitHaptic(Future<void> Function() feedback) {
    final now = DateTime.now();
    if (_lastHapticAt != null &&
        now.difference(_lastHapticAt!) < _kHapticCooldown) {
      return;
    }
    _lastHapticAt = now;
    unawaited(feedback());
  }

  bool _isDiagonalSwipe(Offset currentGlobal) {
    final start = _dragStartGlobalPosition;
    if (start == null) return false;
    final double dx = (currentGlobal.dx - start.dx).abs();
    final double dy = (currentGlobal.dy - start.dy).abs();
    return dx > _kDiagonalMinDx && dx > dy * _kDiagonalRatio;
  }

  void _retractAndCancelDrag({required bool disqualify}) {
    final double startProgress = _pullProgress;
    final double startY = _computeDragTopOffset(
      _pullProgress,
      _dragFractionForRawPull(_rawPull),
    );
    _isTrackingDrag = false;
    if (disqualify) {
      _disqualified = true;
    }
    _enteredOverscroll = false;
    _overscrollAnchorY = null;
    _rawPull = 0.0;
    _visualOverscroll = 0.0;
    _pullProgress = 0.0;
    _maxExtentBeforeSeen = 0.0;

    if (startProgress > 0.0) {
      _retractStartProgress = startProgress;
      _retractStartY = startY;
      _retractController.forward(from: 0.0);
    }
    if (mounted) {
      setState(() {
        _phase = _PullRefreshPhase.idle;
      });
    } else {
      _phase = _PullRefreshPhase.idle;
    }
  }

  void _disqualifyCurrentDrag() {
    if (_phase == _PullRefreshPhase.dragging ||
        _phase == _PullRefreshPhase.armed) {
      _retractAndCancelDrag(disqualify: true);
      return;
    }
    _disqualified = true;
    _isTrackingDrag = false;
    _enteredOverscroll = false;
    _overscrollAnchorY = null;
    _rawPull = 0.0;
    _visualOverscroll = 0.0;
    _pullProgress = 0.0;
  }

  void _updateDragState({
    required double rawPull,
    required double visualOverscroll,
    required double minRequiredOverscroll,
  }) {
    final double nextProgress = clampDouble(
      (rawPull - _kPullDeadzone) / (_kTriggerPullDistance - _kPullDeadzone),
      0.0,
      1.0,
    );
    if (_pullProgress > 0.0 && nextProgress <= 0.0) {
      final double startProgress = _pullProgress;
      final double startY = _computeDragTopOffset(
        _pullProgress,
        _dragFractionForRawPull(_rawPull),
      );
      _rawPull = rawPull;
      _visualOverscroll = visualOverscroll;
      _pullProgress = 0.0;
      _retractStartProgress = startProgress;
      _retractStartY = startY;
      _retractController.forward(from: 0.0);
      if (mounted) {
        setState(() {
          _phase = _PullRefreshPhase.idle;
        });
      } else {
        _phase = _PullRefreshPhase.idle;
      }
      return;
    }

    if (_retractController.isAnimating && nextProgress > 0.0) {
      _retractController.stop();
      _retractStartProgress = 0.0;
    }

    final bool wasArmed = _phase == _PullRefreshPhase.armed;
    final bool meetsOverscroll = visualOverscroll >= minRequiredOverscroll;
    final bool nextArmed = wasArmed
        ? (rawPull >= _kUnarmPullDistance && meetsOverscroll)
        : (rawPull >= _kTriggerPullDistance && meetsOverscroll);
    final _PullRefreshPhase nextPhase = nextArmed
        ? _PullRefreshPhase.armed
        : (nextProgress > 0.0 || _enteredOverscroll
              ? _PullRefreshPhase.dragging
              : _PullRefreshPhase.idle);

    if (!wasArmed && nextArmed) {
      _emitHaptic(HapticFeedback.selectionClick);
    }

    final bool visualChanged =
        nextPhase != _phase ||
        (nextProgress - _pullProgress).abs() > 0.002 ||
        (nextProgress > 0.0 &&
            ((rawPull - _rawPull).abs() > 0.5 ||
                (visualOverscroll - _visualOverscroll).abs() > 0.5));

    _rawPull = rawPull;
    _visualOverscroll = visualOverscroll;
    _pullProgress = nextProgress;

    if (visualChanged && mounted) {
      setState(() {
        _phase = nextPhase;
      });
    } else {
      _phase = nextPhase;
    }
  }

  void _beginTrackingDrag({
    required Offset startGlobalPosition,
    required double extentBefore,
  }) {
    if (_retractController.isAnimating) {
      _retractController.stop();
      _retractStartProgress = 0.0;
    }
    _isTrackingDrag = true;
    _disqualified = false;
    _enteredOverscroll = false;
    _dragStartGlobalPosition = startGlobalPosition;
    _overscrollAnchorY = null;
    _rawPull = 0.0;
    _visualOverscroll = 0.0;
    _pullProgress = 0.0;
    _maxExtentBeforeSeen = extentBefore;
  }

  void _handleDragReleaseOrEnd() {
    if (!_isTrackingDrag &&
        _phase != _PullRefreshPhase.dragging &&
        _phase != _PullRefreshPhase.armed) {
      return;
    }

    final bool shouldRefresh =
        !_disqualified && _phase == _PullRefreshPhase.armed;
    final double currentY = _computeDragTopOffset(
      _pullProgress,
      _dragFractionForRawPull(_rawPull),
    );
    if (shouldRefresh) {
      _resetPullMetrics();
      _snapStartY = currentY;
      _dismissController.reset();
      _snapController.forward(from: 0.0);
      setState(() {
        _phase = _PullRefreshPhase.refreshing;
      });
      unawaited(_executeRefresh());
      return;
    }

    _retractAndCancelDrag(disqualify: false);
    _dragStartGlobalPosition = null;
  }

  Future<void> _executeRefresh() async {
    _emitHaptic(HapticFeedback.mediumImpact);

    try {
      await Future.sync(widget.onRefresh);
    } catch (_) {
      if (mounted) {
        context.showToastError(
          'Refresh Failed',
          subtitle: 'Unable to refresh router data. Please check connection.',
        );
      }
    } finally {
      if (mounted && _phase == _PullRefreshPhase.refreshing) {
        unawaited(_dismissController.forward(from: 0.0));
      }
    }
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (!widget.notificationPredicate(notification)) {
      return false;
    }
    if (notification.metrics.axis != Axis.vertical ||
        notification.metrics.axisDirection != AxisDirection.down) {
      if (_isTrackingDrag && notification.metrics.axis == Axis.vertical) {
        _disqualifyCurrentDrag();
      }
      return false;
    }
    if (_phase == _PullRefreshPhase.refreshing) {
      return false;
    }

    if (notification is ScrollStartNotification) {
      final dragDetails = notification.dragDetails;
      if (dragDetails == null) {
        _resetPullMetrics();
        return false;
      }
      if (widget.triggerMode == RefreshIndicatorTriggerMode.onEdge &&
          notification.metrics.extentBefore > _kMaxEdgeExtentAtStart) {
        _resetPullMetrics();
        return false;
      }
      _beginTrackingDrag(
        startGlobalPosition: dragDetails.globalPosition,
        extentBefore: notification.metrics.extentBefore,
      );
      return false;
    }

    if (notification is ScrollUpdateNotification) {
      final dragDetails = notification.dragDetails;
      if (dragDetails == null) {
        // BouncingScrollSimulation releases into ballistic scrolling immediately
        // on pointer-up; evaluate commit vs cancel right here without letting
        // post-release momentum push progress over the threshold.
        _handleDragReleaseOrEnd();
        return false;
      }

      if (!_isTrackingDrag) {
        if (widget.triggerMode == RefreshIndicatorTriggerMode.anywhere &&
            !_disqualified &&
            notification.metrics.extentBefore <= _kMaxEdgeExtentAtStart) {
          _beginTrackingDrag(
            startGlobalPosition: dragDetails.globalPosition,
            extentBefore: notification.metrics.extentBefore,
          );
        } else {
          return false;
        }
      }
      if (_disqualified) return false;

      if (_isDiagonalSwipe(dragDetails.globalPosition)) {
        _disqualifyCurrentDrag();
        return false;
      }

      _maxExtentBeforeSeen = math.max(
        _maxExtentBeforeSeen,
        notification.metrics.extentBefore,
      );
      if (widget.triggerMode == RefreshIndicatorTriggerMode.onEdge &&
          _maxExtentBeforeSeen > _kMaxEdgeDriftDuringDrag) {
        _disqualifyCurrentDrag();
        return false;
      }

      final double bouncingOverscroll = math.max(
        0.0,
        notification.metrics.minScrollExtent - notification.metrics.pixels,
      );

      if (bouncingOverscroll > 0.0) {
        final double stepDy = math.max(0.0, dragDetails.primaryDelta ?? 0.0);
        if (!_enteredOverscroll) {
          final double preDown =
              (dragDetails.globalPosition.dy - _dragStartGlobalPosition!.dy) -
              stepDy;
          if (widget.triggerMode == RefreshIndicatorTriggerMode.onEdge &&
              preDown > _kMaxPreOverscrollDownward) {
            _disqualifyCurrentDrag();
            return false;
          }
          _enteredOverscroll = true;
          final double initialRaw = math.min(stepDy, bouncingOverscroll / 0.52);
          _overscrollAnchorY = dragDetails.globalPosition.dy - initialRaw;
        }
        final double nextRawPull = math.max(
          0.0,
          dragDetails.globalPosition.dy - _overscrollAnchorY!,
        );
        final double minOverscroll = math.min(
          _kMaxMinBouncingOverscroll,
          notification.metrics.viewportDimension * _kMinBouncingViewportRatio,
        );
        _updateDragState(
          rawPull: nextRawPull,
          visualOverscroll: bouncingOverscroll,
          minRequiredOverscroll: minOverscroll,
        );
      } else if (_enteredOverscroll || _pullProgress > 0.0) {
        // User swiped back up away from top edge (or left bouncing overscroll):
        // smoothly retract the indicator back into the top edge instead of
        // disappearing mid-air.
        _retractAndCancelDrag(disqualify: true);
      }
      return false;
    }

    if (notification is OverscrollNotification) {
      final dragDetails = notification.dragDetails;
      if (dragDetails == null) {
        _handleDragReleaseOrEnd();
        return false;
      }
      if (!_isTrackingDrag || _disqualified) {
        return false;
      }
      if (_isDiagonalSwipe(dragDetails.globalPosition)) {
        _disqualifyCurrentDrag();
        return false;
      }

      if (notification.overscroll >= 0.0) {
        // Ignore bottom-edge push unless retreating upward on a short clamping
        // scrollable (where maxScrollExtent == 0.0) after pulling past top.
        if (!_enteredOverscroll) {
          return false;
        }
        final double nextRawPull = math.max(
          0.0,
          dragDetails.globalPosition.dy - _overscrollAnchorY!,
        );
        if (nextRawPull <= 0.0) {
          _enteredOverscroll = false;
          _overscrollAnchorY = null;
          _updateDragState(
            rawPull: 0.0,
            visualOverscroll: 0.0,
            minRequiredOverscroll: 0.0,
          );
        } else {
          _updateDragState(
            rawPull: nextRawPull,
            visualOverscroll: nextRawPull * 0.52,
            minRequiredOverscroll: _kTriggerPullDistance * 0.52,
          );
        }
        return false;
      }

      final double stepDy = math.max(
        0.0,
        dragDetails.primaryDelta ?? -notification.overscroll,
      );
      if (!_enteredOverscroll) {
        final double preDown =
            (dragDetails.globalPosition.dy - _dragStartGlobalPosition!.dy) -
            stepDy;
        if (widget.triggerMode == RefreshIndicatorTriggerMode.onEdge &&
            preDown > _kMaxPreOverscrollDownward) {
          _disqualifyCurrentDrag();
          return false;
        }
        _enteredOverscroll = true;
        _overscrollAnchorY = dragDetails.globalPosition.dy - stepDy;
      }
      final double nextRawPull = math.max(
        0.0,
        dragDetails.globalPosition.dy - _overscrollAnchorY!,
      );
      _updateDragState(
        rawPull: nextRawPull,
        visualOverscroll: nextRawPull * 0.52,
        minRequiredOverscroll: _kTriggerPullDistance * 0.52,
      );
      return false;
    }

    if (notification is ScrollEndNotification) {
      _handleDragReleaseOrEnd();
    }

    return false;
  }

  Widget _buildSpinner(
    BuildContext context, {
    required bool isRefreshing,
    required double progress,
    required Color indicatorColor,
    required Color indicatorBackgroundColor,
  }) {
    final TargetPlatform platform = Theme.of(context).platform;
    if (platform == TargetPlatform.iOS || platform == TargetPlatform.macOS) {
      return isRefreshing
          ? CupertinoActivityIndicator(radius: 12.0, color: indicatorColor)
          : CupertinoActivityIndicator.partiallyRevealed(
              radius: 12.0,
              progress: clampDouble(progress, 0.0, 1.0),
              color: indicatorColor,
            );
    }

    final Widget materialIndicator = RefreshProgressIndicator(
      semanticsLabel:
          widget.semanticsLabel ??
          MaterialLocalizations.of(context).refreshIndicatorSemanticLabel,
      semanticsValue: widget.semanticsValue,
      value: isRefreshing
          ? null
          : clampDouble(0.05 + progress * 0.72, 0.0, 0.77),
      valueColor: AlwaysStoppedAnimation<Color>(indicatorColor),
      backgroundColor: indicatorBackgroundColor,
      strokeWidth: widget.strokeWidth,
    );

    if (isRefreshing) {
      return materialIndicator;
    }
    return Transform.rotate(
      angle: progress * math.pi * 1.15,
      child: materialIndicator,
    );
  }

  Widget _buildOverlayIndicator(
    BuildContext context, {
    required Color indicatorColor,
    required Color indicatorBackgroundColor,
  }) {
    if (_phase == _PullRefreshPhase.refreshing) {
      final double settleT = Curves.easeOutCubic.transform(
        _snapController.value,
      );
      final double dismissT = Curves.easeInCubic.transform(
        _dismissController.value,
      );
      final double topOffset = lerpDouble(
        _snapStartY,
        _restTopOffset,
        settleT,
      )!;
      final double scale = 1.0 - dismissT * 0.35;
      final double opacity = 1.0 - dismissT;

      return Positioned(
        top: topOffset,
        left: 0.0,
        right: 0.0,
        child: Align(
          alignment: Alignment.topCenter,
          child: Opacity(
            opacity: clampDouble(opacity, 0.0, 1.0),
            child: Transform.scale(
              scale: clampDouble(scale, 0.0, 1.2),
              child: _buildSpinner(
                context,
                isRefreshing: true,
                progress: 1.0,
                indicatorColor: indicatorColor,
                indicatorBackgroundColor: indicatorBackgroundColor,
              ),
            ),
          ),
        ),
      );
    }

    final bool isRetracting =
        _phase == _PullRefreshPhase.idle && _retractController.isAnimating;
    final double retractT = isRetracting
        ? Curves.easeOutCubic.transform(_retractController.value)
        : 0.0;
    final double displayProgress = isRetracting
        ? lerpDouble(_retractStartProgress, 0.0, retractT)!
        : _pullProgress;

    if (!isRetracting && displayProgress <= 0.0) {
      return const SizedBox.shrink();
    }

    final double topOffset = isRetracting
        ? lerpDouble(_retractStartY, _kHiddenTopOffset, retractT)!
        : _computeDragTopOffset(
            displayProgress,
            _dragFractionForRawPull(_rawPull),
          );

    double revealFor(double progress) => clampDouble(progress / 0.14, 0.0, 1.0);

    final double opacity;
    final double dragScale;
    if (isRetracting) {
      // Preserve current opacity/scale at retract start and glide all the way
      // back behind the top clip edge, fading only as it finishes tucking away.
      final double baseReveal = revealFor(_retractStartProgress);
      final double baseOpacity = Curves.easeOut.transform(baseReveal);
      final double baseScale =
          0.82 + 0.18 * Curves.easeOutCubic.transform(baseReveal);
      final double fadeOut = clampDouble(
        (_retractController.value - 0.65) / 0.35,
        0.0,
        1.0,
      );
      opacity = baseOpacity * (1.0 - Curves.easeIn.transform(fadeOut));
      dragScale = lerpDouble(baseScale, 0.80, retractT)!;
    } else {
      final double reveal = revealFor(displayProgress);
      opacity = Curves.easeOut.transform(reveal);
      dragScale = 0.82 + 0.18 * Curves.easeOutCubic.transform(reveal);
    }
    final bool isArmed = _phase == _PullRefreshPhase.armed;

    return Positioned(
      top: topOffset,
      left: 0.0,
      right: 0.0,
      child: Align(
        alignment: Alignment.topCenter,
        child: Opacity(
          opacity: opacity,
          child: Transform.scale(
            scale: dragScale,
            child: AnimatedScale(
              scale: isArmed ? 1.05 : 1.0,
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutBack,
              child: _buildSpinner(
                context,
                isRefreshing: false,
                progress: displayProgress,
                indicatorColor: indicatorColor,
                indicatorBackgroundColor: indicatorBackgroundColor,
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final indicatorColor = widget.color ?? colorScheme.primary;
    final indicatorBackgroundColor =
        widget.backgroundColor ?? colorScheme.surfaceContainerHigh;

    final Widget scrollChild = NotificationListener<ScrollNotification>(
      onNotification: _handleScrollNotification,
      child: widget.child,
    );

    final bool shouldBuildOverlay =
        _phase != _PullRefreshPhase.idle ||
        _retractController.isAnimating ||
        _dismissController.isAnimating;

    return Stack(
      children: [
        scrollChild,
        if (shouldBuildOverlay)
          Positioned(
            top: widget.edgeOffset,
            left: 0.0,
            right: 0.0,
            bottom: 0.0,
            child: IgnorePointer(
              child: ClipRect(
                child: AnimatedBuilder(
                  animation: Listenable.merge([
                    _snapController,
                    _retractController,
                    _dismissController,
                  ]),
                  builder: (context, _) => Stack(
                    children: [
                      _buildOverlayIndicator(
                        context,
                        indicatorColor: indicatorColor,
                        indicatorBackgroundColor: indicatorBackgroundColor,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Ensures non-list content (such as empty or error states) fills the available
/// viewport and remains vertically scrollable for pull-to-refresh gestures.
class LuciScrollableFill extends StatelessWidget {
  const LuciScrollableFill({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: child,
        ),
      ),
    );
  }
}

/// A specialized pull-to-refresh widget for list views that ensures
/// proper scrolling behavior and provides visual feedback for empty lists.
class LuciListPullToRefresh extends StatelessWidget {
  const LuciListPullToRefresh({
    super.key,
    required this.onRefresh,
    required this.itemCount,
    required this.itemBuilder,
    this.separatorBuilder,
    this.scrollController,
    this.physics,
    this.shrinkWrap = false,
    this.padding,
    this.emptyMessage = 'No items to display',
    this.emptyIcon = Icons.inbox_outlined,
    this.showEmptyState = true,
  });

  /// The function to call when the user pulls to refresh.
  final RefreshCallback onRefresh;

  /// The number of items in the list.
  final int itemCount;

  /// Builder for list items.
  final IndexedWidgetBuilder itemBuilder;

  /// Builder for separators between list items.
  final IndexedWidgetBuilder? separatorBuilder;

  /// Controls the scroll offset of the list.
  final ScrollController? scrollController;

  /// How the scroll view should respond to user input.
  final ScrollPhysics? physics;

  /// Whether the extent of the scroll view should be determined by its contents.
  final bool shrinkWrap;

  /// The amount of space by which to inset the list.
  final EdgeInsetsGeometry? padding;

  /// Message to show when the list is empty.
  final String emptyMessage;

  /// Icon to show when the list is empty.
  final IconData emptyIcon;

  /// Whether to show the empty state when itemCount is 0.
  final bool showEmptyState;

  @override
  Widget build(BuildContext context) {
    if (itemCount == 0 && showEmptyState) {
      return LuciPullToRefresh(
        onRefresh: onRefresh,
        child: LuciScrollableFill(
          child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  emptyIcon,
                  size: 64,
                  color: Theme.of(context).colorScheme.outline,
                ),
                const SizedBox(height: LuciSpacing.md),
                Text(
                  emptyMessage,
                  style: LuciTextStyles.cardTitle(
                    context,
                  ).copyWith(color: Theme.of(context).colorScheme.outline),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: LuciSpacing.sm),
                Text(
                  'Pull down to refresh',
                  style: LuciTextStyles.cardSubtitle(
                    context,
                  ).copyWith(color: Theme.of(context).colorScheme.outline),
                ),
              ],
            ),
          ),
        ),
      );
    }

    Widget listView;
    if (separatorBuilder != null) {
      listView = ListView.separated(
        controller: scrollController,
        physics: physics,
        shrinkWrap: shrinkWrap,
        padding: padding,
        itemCount: itemCount,
        itemBuilder: itemBuilder,
        separatorBuilder: separatorBuilder!,
        // ignore: deprecated_member_use
        cacheExtent: 350.0,
        addAutomaticKeepAlives: true,
        addRepaintBoundaries: true,
      );
    } else {
      listView = ListView.builder(
        controller: scrollController,
        physics: physics,
        shrinkWrap: shrinkWrap,
        padding: padding,
        itemCount: itemCount,
        itemBuilder: itemBuilder,
        // ignore: deprecated_member_use
        cacheExtent: 350.0,
        addAutomaticKeepAlives: true,
        addRepaintBoundaries: true,
      );
    }

    return LuciPullToRefresh(onRefresh: onRefresh, child: listView);
  }
}
