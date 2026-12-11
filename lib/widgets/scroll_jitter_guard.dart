// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/state/app_state.dart';

/// Reusable widget wrapper that catches scroll notifications up to [maxDepth]
/// to pause background periodic data rebuilds during active gesture scrolling.
///
/// Completely eliminates mid-scrolling refresh jitters and dropped frames.
class ScrollJitterGuard extends ConsumerStatefulWidget {
  final Widget child;
  final int maxDepth;

  const ScrollJitterGuard({super.key, required this.child, this.maxDepth = 0});

  @override
  ConsumerState<ScrollJitterGuard> createState() => _ScrollJitterGuardState();
}

class _ScrollJitterGuardState extends ConsumerState<ScrollJitterGuard> {
  final Set<int> _activeDepths = <int>{};
  AppState? _appState;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _appState = ref.read(appStateProvider);
  }

  @override
  void dispose() {
    _activeDepths.clear();
    _appState?.setScrollState(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth > widget.maxDepth) return false;
        final appState = _appState ?? ref.read(appStateProvider);
        if (notification is ScrollStartNotification) {
          _activeDepths.add(notification.depth);
          appState?.setScrollState(true);
        } else if (notification is ScrollEndNotification) {
          _activeDepths.remove(notification.depth);
          if (_activeDepths.isEmpty) {
            appState?.setScrollState(false);
          }
        }
        return false; // allow notification to continue bubbling
      },
      child: widget.child,
    );
  }
}
