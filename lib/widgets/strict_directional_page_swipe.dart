// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/foundation.dart'
    show ValueListenable, clampDouble, precisionErrorTolerance;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Custom horizontal drag recognizer that enforces strict directional intent:
/// - Prioritizes vertical scrolling when initial vertical motion occurs.
/// - Rejects ambiguous/diagonal swipes before claiming the gesture arena.
/// - Requires dominant horizontal displacement before starting a page drag.
/// - Locks gesture classification for the full pointer sequence once decided.
class StrictHorizontalTabDragRecognizer
    extends HorizontalDragGestureRecognizer {
  StrictHorizontalTabDragRecognizer({
    super.debugOwner,
    super.supportedDevices,
    this.verticalPriorityThreshold = 12.0,
    this.minHorizontalCommitSlop = 28.0,
    this.horizontalDominanceRatio = 2.0,
  }) {
    onlyAcceptDragOnThreshold = true;
    dragStartBehavior = DragStartBehavior.start;
  }

  /// Vertical movement threshold (logical px) below standard touch slop at
  /// which horizontal tab switching immediately yields and locks out if
  /// horizontal intent is not strictly dominant.
  final double verticalPriorityThreshold;

  /// Minimum raw horizontal displacement (logical px) required before a swipe
  /// can capture the arena and begin sliding between tabs.
  final double minHorizontalCommitSlop;

  /// Required `dx / dy` ratio (both net displacement and cumulative path) for
  /// a movement to qualify as clearly horizontal rather than diagonal.
  final double horizontalDominanceRatio;

  final Map<int, Offset> _pointerDownOrigins = <int, Offset>{};
  final Map<int, Offset> _lastPointerPositions = <int, Offset>{};
  final Map<int, double> _cumulativeAbsDx = <int, double>{};
  final Map<int, double> _cumulativeAbsDy = <int, double>{};
  final Set<int> _lockedOutPointers = <int>{};
  final Set<int> _committedHorizontalPointers = <int>{};
  int? _evaluatingPointer;

  void _initPointerOrigin(int pointer, Offset origin) {
    _pointerDownOrigins[pointer] = origin;
    _lastPointerPositions[pointer] = origin;
    _cumulativeAbsDx[pointer] = 0.0;
    _cumulativeAbsDy[pointer] = 0.0;
    _lockedOutPointers.remove(pointer);
    _committedHorizontalPointers.remove(pointer);
  }

  void _clearPointer(int pointer) {
    _pointerDownOrigins.remove(pointer);
    _lastPointerPositions.remove(pointer);
    _cumulativeAbsDx.remove(pointer);
    _cumulativeAbsDy.remove(pointer);
    _committedHorizontalPointers.remove(pointer);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _initPointerOrigin(event.pointer, event.position);
    super.addAllowedPointer(event);
  }

  @override
  void addAllowedPointerPanZoom(PointerPanZoomStartEvent event) {
    _initPointerOrigin(event.pointer, Offset.zero);
    super.addAllowedPointerPanZoom(event);
  }

  @override
  void rejectGesture(int pointer) {
    _lockedOutPointers.add(pointer);
    _clearPointer(pointer);
    super.rejectGesture(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _clearPointer(pointer);
    _lockedOutPointers.clear();
    _evaluatingPointer = null;
    super.didStopTrackingLastPointer(pointer);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (_lockedOutPointers.contains(event.pointer)) {
      if (event is PointerUpEvent ||
          event is PointerCancelEvent ||
          event is PointerPanZoomEndEvent) {
        _lockedOutPointers.remove(event.pointer);
        _clearPointer(event.pointer);
      }
      return;
    }

    if ((event is PointerMoveEvent || event is PointerPanZoomUpdateEvent) &&
        !_committedHorizontalPointers.contains(event.pointer)) {
      final Offset currentPos = switch (event) {
        PointerPanZoomUpdateEvent() => event.pan,
        _ => event.position,
      };
      final Offset? origin = _pointerDownOrigins[event.pointer];
      if (origin != null) {
        final Offset prev = _lastPointerPositions[event.pointer] ?? origin;
        final Offset step = currentPos - prev;
        final double sumDx =
            (_cumulativeAbsDx[event.pointer] ?? 0.0) + step.dx.abs();
        final double sumDy =
            (_cumulativeAbsDy[event.pointer] ?? 0.0) + step.dy.abs();

        _lastPointerPositions[event.pointer] = currentPos;
        _cumulativeAbsDx[event.pointer] = sumDx;
        _cumulativeAbsDy[event.pointer] = sumDy;

        final double dx = (currentPos.dx - origin.dx).abs();
        final double dy = (currentPos.dy - origin.dy).abs();

        final bool hasVerticalIntent =
            dy >= verticalPriorityThreshold ||
            sumDy >= verticalPriorityThreshold;
        final bool hasDominantHorizontal =
            dx >= dy * horizontalDominanceRatio &&
            sumDx >= sumDy * horizontalDominanceRatio;

        if (hasVerticalIntent && !hasDominantHorizontal) {
          // Lock out horizontal recognition for the rest of this gesture so
          // vertical scrolling and diagonal swipes never switch mid-gesture.
          rejectGesture(event.pointer);
          return;
        }
      }
    }

    _evaluatingPointer = event.pointer;
    try {
      super.handleEvent(event);
    } finally {
      _evaluatingPointer = null;
      if (event is PointerUpEvent ||
          event is PointerCancelEvent ||
          event is PointerPanZoomEndEvent) {
        _lockedOutPointers.remove(event.pointer);
        _clearPointer(event.pointer);
      }
    }
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    final int? pointer = _evaluatingPointer;
    if (pointer == null || _lockedOutPointers.contains(pointer)) {
      return false;
    }
    final Offset? origin = _pointerDownOrigins[pointer];
    final Offset? last = _lastPointerPositions[pointer];
    if (origin == null || last == null) {
      return false;
    }

    final double dx = (last.dx - origin.dx).abs();
    final double dy = (last.dy - origin.dy).abs();
    final double sumDx = _cumulativeAbsDx[pointer] ?? 0.0;
    final double sumDy = _cumulativeAbsDy[pointer] ?? 0.0;

    final bool meetsDistance = dx >= minHorizontalCommitSlop;
    final bool meetsDominance =
        dx >= dy * horizontalDominanceRatio &&
        sumDx >= sumDy * horizontalDominanceRatio;

    if (!meetsDistance || !meetsDominance) {
      return false;
    }

    final bool accepted = super.hasSufficientGlobalDistanceToAccept(
      pointerDeviceKind,
      deviceTouchSlop,
    );
    if (accepted) {
      _committedHorizontalPointers.add(pointer);
    }
    return accepted;
  }
}

/// Custom [PageScrollPhysics] that pairs with [StrictDirectionalPageSwipe] to:
/// - Disable [PageView]'s default unconstrained horizontal drag recognizer.
/// - Require a meaningful swipe threshold before advancing to an adjacent tab.
class StrictTabPageScrollPhysics extends PageScrollPhysics {
  const StrictTabPageScrollPhysics({
    super.parent,
    required this.anchorPageListenable,
    this.minDragPageFraction = 0.35,
    this.minFlingPageFraction = 0.12,
    this.minFlingVelocityToAdvance = 450.0,
  });

  final ValueListenable<int?> anchorPageListenable;

  /// Fraction of page width required on slow/zero-velocity drags to switch tabs.
  final double minDragPageFraction;

  /// Minimum page-width fraction required even during high-velocity flings so
  /// short horizontal twitches cannot accidentally switch tabs.
  final double minFlingPageFraction;

  /// Minimum horizontal fling velocity (px/s) needed to advance with
  /// [minFlingPageFraction] instead of [minDragPageFraction].
  final double minFlingVelocityToAdvance;

  @override
  bool get allowUserScrolling => false;

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) => false;

  @override
  StrictTabPageScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return StrictTabPageScrollPhysics(
      parent: buildParent(ancestor),
      anchorPageListenable: anchorPageListenable,
      minDragPageFraction: minDragPageFraction,
      minFlingPageFraction: minFlingPageFraction,
      minFlingVelocityToAdvance: minFlingVelocityToAdvance,
    );
  }

  double _readPage(ScrollMetrics position, int fallbackPage) {
    if (position is PageMetrics && position.page != null) {
      return position.page!;
    }
    if (position.viewportDimension <= 0.0) {
      return fallbackPage.toDouble();
    }
    return position.pixels / position.viewportDimension;
  }

  double _computeTargetPage(
    ScrollMetrics position,
    double velocity,
    int activeAnchor,
  ) {
    final double currentPage = _readPage(position, activeAnchor);
    final double anchorPage = activeAnchor.toDouble();
    final double rawDelta = (currentPage - anchorPage).clamp(-1.0, 1.0);
    if (rawDelta.abs() <= precisionErrorTolerance) {
      return anchorPage;
    }

    final double direction = rawDelta.sign;
    final bool isSameDirectionFling =
        velocity.abs() >= minFlingVelocityToAdvance &&
        velocity.sign == direction &&
        rawDelta.abs() >= minFlingPageFraction;
    final bool exceededDragThreshold = rawDelta.abs() >= minDragPageFraction;

    if (isSameDirectionFling || exceededDragThreshold) {
      return anchorPage + direction;
    }
    return anchorPage;
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final int? activeAnchor = anchorPageListenable.value;
    if (activeAnchor == null ||
        (velocity <= 0.0 && position.pixels <= position.minScrollExtent) ||
        (velocity >= 0.0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }

    final Tolerance tolerance = toleranceFor(position);
    final double targetPage = _computeTargetPage(
      position,
      velocity,
      activeAnchor,
    );
    final double pageExtent =
        position.viewportDimension *
        (position is PageMetrics ? position.viewportFraction : 1.0);
    final double targetPixels = clampDouble(
      targetPage * pageExtent,
      position.minScrollExtent,
      position.maxScrollExtent,
    );

    if (targetPixels != position.pixels) {
      return ScrollSpringSimulation(
        spring,
        position.pixels,
        targetPixels,
        velocity,
        tolerance: tolerance,
      );
    }
    return null;
  }
}

/// Wraps a [PageView] (configured with `pageSnapping: false` and the provided
/// `physics`) with [StrictHorizontalTabDragRecognizer] so tab swiping enforces
/// strict horizontal-vs-vertical directional locking and displacement thresholds.
class StrictDirectionalPageSwipe extends StatefulWidget {
  const StrictDirectionalPageSwipe({
    super.key,
    required this.controller,
    required this.builder,
    this.enabled = true,
  });

  final PageController controller;
  final Widget Function(BuildContext context, ScrollPhysics physics) builder;
  final bool enabled;

  @override
  State<StrictDirectionalPageSwipe> createState() =>
      _StrictDirectionalPageSwipeState();
}

class _StrictDirectionalPageSwipeState
    extends State<StrictDirectionalPageSwipe> {
  final ValueNotifier<int?> _activeDragAnchorPage = ValueNotifier<int?>(null);
  Drag? _drag;
  ScrollHoldController? _hold;

  @override
  void didUpdateWidget(StrictDirectionalPageSwipe oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && oldWidget.enabled) {
      _handleDragCancel();
      _activeDragAnchorPage.value = null;
    }
  }

  @override
  void dispose() {
    // Do not drive goBallistic() during unmount because parent State may have
    // already disposed widget.controller; child Scrollable disposes its position.
    _drag = null;
    _hold = null;
    _activeDragAnchorPage.dispose();
    super.dispose();
  }

  void _disposeHold() {
    _hold = null;
  }

  void _disposeDrag() {
    _drag = null;
  }

  void _handleDragDown(DragDownDetails details) {
    final controller = widget.controller;
    if (!controller.hasClients) return;
    // Only interrupt if the PageView is actively moving so normal taps or
    // vertical scrolls do not emit spurious horizontal HoldScrollActivity ticks.
    if (controller.position.isScrollingNotifier.value) {
      _drag?.cancel();
      _drag = null;
      _hold?.cancel();
      _hold = controller.position.hold(_disposeHold);
    }
  }

  void _handleDragStart(DragStartDetails details) {
    final controller = widget.controller;
    if (!controller.hasClients) {
      _disposeHold();
      return;
    }
    _activeDragAnchorPage.value =
        controller.page?.round() ?? controller.initialPage;
    _drag?.cancel();
    _drag = controller.position.drag(details, _disposeDrag);
    if (_hold != null) {
      _disposeHold();
    }
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    _drag?.update(details);
  }

  void _handleDragEnd(DragEndDetails details) {
    _drag?.end(details);
  }

  void _handleDragCancel() {
    _hold?.cancel();
    _hold = null;
    _drag?.cancel();
    _drag = null;
  }

  @override
  Widget build(BuildContext context) {
    final ScrollBehavior scrollBehavior = ScrollConfiguration.of(context);
    final ScrollPhysics physics = widget.enabled
        ? StrictTabPageScrollPhysics(
            anchorPageListenable: _activeDragAnchorPage,
          )
        : const NeverScrollableScrollPhysics();

    final Map<Type, GestureRecognizerFactory> recognizers = widget.enabled
        ? <Type, GestureRecognizerFactory>{
            StrictHorizontalTabDragRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  StrictHorizontalTabDragRecognizer
                >(
                  () => StrictHorizontalTabDragRecognizer(
                    supportedDevices: scrollBehavior.dragDevices,
                  ),
                  (StrictHorizontalTabDragRecognizer instance) {
                    instance
                      ..onDown = _handleDragDown
                      ..onStart = _handleDragStart
                      ..onUpdate = _handleDragUpdate
                      ..onEnd = _handleDragEnd
                      ..onCancel = _handleDragCancel
                      ..minFlingDistance = physics.minFlingDistance
                      ..minFlingVelocity = physics.minFlingVelocity
                      ..maxFlingVelocity = physics.maxFlingVelocity
                      ..velocityTrackerBuilder = scrollBehavior
                          .velocityTrackerBuilder(context)
                      ..multitouchDragStrategy = scrollBehavior
                          .getMultitouchDragStrategy(context)
                      ..gestureSettings = MediaQuery.maybeGestureSettingsOf(
                        context,
                      )
                      ..supportedDevices = scrollBehavior.dragDevices;
                  },
                ),
          }
        : const <Type, GestureRecognizerFactory>{};

    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: recognizers,
      child: NotificationListener<ScrollEndNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) {
            _activeDragAnchorPage.value = null;
          }
          return false;
        },
        child: widget.builder(context, physics),
      ),
    );
  }
}
