// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show cupertinoTextSelectionControls;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xterm/xterm.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_persistent_session_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/utils/app_lifecycle_coordinator.dart';
import 'package:yet_another_luci_app/utils/logger.dart';
import 'package:yet_another_luci_app/widgets/biometric_gate_helper.dart';
import 'package:yet_another_luci_app/widgets/luci_guardrail.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import '../controllers/ssh_console_controller.dart';
import '../models/saved_ssh_command.dart';
import '../models/ssh_command_risk.dart';
import '../models/ssh_profile_config.dart';
import '../services/saved_commands_service.dart';
import '../widgets/save_command_dialog.dart';
import '../widgets/saved_commands_sheet.dart';
import '../widgets/ssh_interactive_dialogs.dart';

class SshConsoleScreen extends ConsumerStatefulWidget {
  final bool biometricallyVerified;

  const SshConsoleScreen({super.key, this.biometricallyVerified = false});

  @override
  ConsumerState<SshConsoleScreen> createState() => _SshConsoleScreenState();
}

class _SshConsoleScreenState extends ConsumerState<SshConsoleScreen>
    with WidgetsBindingObserver {
  static const double _bottomScrollThreshold = 48.0;
  static const Duration _tapMaxDuration = Duration(milliseconds: 280);
  static const Duration _flingGuardWindow = Duration(milliseconds: 140);
  static const double _handleTouchPadding = 10.0;

  final GlobalKey _terminalStackKey = GlobalKey();
  final GlobalKey<TerminalViewState> _terminalViewKey =
      GlobalKey<TerminalViewState>();
  final FocusNode _terminalFocusNode = FocusNode();
  final TerminalController _terminalController = TerminalController();
  final ScrollController _scrollController = ScrollController();
  final OverlayPortalController _toolbarController = OverlayPortalController();

  bool _isAuthorized = false;
  bool _hasBiometricGrant = false;
  bool _isAuthorizing = false;
  bool _isOpeningConfig = false;
  bool _noteDismissed = false;
  bool _softKeyboardEnabled = false;
  bool _isScrolledUp = false;
  double _lastBottomInset = 0.0;

  String? _attachedRouterId;
  SshConsoleController? _attachedController;
  final SshPromptCancelTrigger _promptCancelTrigger = SshPromptCancelTrigger();

  // Selection handle & context menu tracking
  bool _isPointerDown = false;
  bool _isDraggingHandle = false;
  bool _showSelectionToolbar = false;
  bool _clipboardHasText = false;
  CellOffset? _dragFixedAnchor;
  Offset _dragPointerOffset = Offset.zero;

  // Pointer & scroll tracking so scrolling, fling-braking, and long-press
  // selection never accidentally pop up the software keyboard.
  int? _activePointer;
  Offset? _pointerDownPos;
  DateTime? _pointerDownTime;
  bool _dragOrMultiTouchExceeded = false;
  bool _wasScrollingAtDown = false;
  bool _wasSelectingAtDown = false;
  bool _wasKeyboardOpenAtDown = false;
  bool _wasDragScrollActive = false;
  DateTime? _lastUserScrollAt;

  @override
  void initState() {
    super.initState();
    final appState = ref.read(appStateProvider);
    _hasBiometricGrant = widget.biometricallyVerified;
    _isAuthorized =
        widget.biometricallyVerified ||
        !appState.biometricPreferences.requireForSsh;
    WidgetsBinding.instance.addObserver(this);
    _terminalFocusNode.addListener(_onFocusChange);
    _scrollController.addListener(_onScrollPositionChanged);
    _terminalController.addListener(_onSelectionChanged);
    if (!_isAuthorized) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _authenticateDirectEntry(),
      );
    }
  }

  Future<void> _authenticateDirectEntry() async {
    if (!mounted || _isAuthorized || _isAuthorizing) return;
    final appState = ref.read(appStateProvider);
    if (!appState.biometricPreferences.requireForSsh) {
      setState(() => _isAuthorized = true);
      return;
    }

    setState(() => _isAuthorizing = true);
    try {
      final l10n = AppLocalizations.of(context);
      final gate = await BiometricGateHelper.verify(
        context,
        appState: appState,
        localizedReason:
            l10n?.biometricPromptReasonSsh ??
            'Authenticate to open SSH Terminal',
      );
      if (!mounted) return;
      if (gate.isVerified) {
        setState(() {
          _hasBiometricGrant = true;
          _isAuthorized = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isAuthorizing = false);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    final appState = ref.read(appStateProvider);
    final disposition = AppLifecycleCoordinator.classify(
      state,
      isBiometricAuthenticating: BiometricGateHelper.isAuthenticating(appState),
    );
    if (disposition == AppLifecycleDisposition.trueBackgroundOrLock) {
      _promptCancelTrigger.cancel();
      _attachedController?.handleAppBackground();
    } else if (disposition == AppLifecycleDisposition.resumed) {
      unawaited(_attachedController?.handleAppResume() ?? Future.value());
    }
  }

  @override
  void dispose() {
    _promptCancelTrigger.cancel();
    _attachedController?.detachForegroundHandlers();
    unawaited(_attachedController?.retireActiveSession() ?? Future.value());
    _attachedController = null;
    _attachedRouterId = null;
    _promptCancelTrigger.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _terminalFocusNode.removeListener(_onFocusChange);
    _terminalFocusNode.dispose();
    _scrollController.removeListener(_onScrollPositionChanged);
    _scrollController.dispose();
    _terminalController.removeListener(_onSelectionChanged);
    _terminalController.dispose();
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    final view = View.maybeOf(context);
    if (view == null || !mounted) return;
    final bottomInset = view.viewInsets.bottom;
    if (_lastBottomInset > 0 && bottomInset == 0 && _softKeyboardEnabled) {
      setState(() => _softKeyboardEnabled = false);
    }
    _lastBottomInset = bottomInset;
  }

  void _onFocusChange() {
    if (!_terminalFocusNode.hasFocus && _softKeyboardEnabled && mounted) {
      setState(() => _softKeyboardEnabled = false);
      return;
    }
    if (mounted) {
      setState(() {});
    }
  }

  bool get _isNearBottom {
    if (!_scrollController.hasClients) return true;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions) return true;
    return (pos.maxScrollExtent - pos.pixels) <= _bottomScrollThreshold;
  }

  void _onScrollPositionChanged() {
    final scrolledUp = !_isNearBottom;
    final hasSelection = _terminalController.selection != null;
    if ((scrolledUp != _isScrolledUp || hasSelection) && mounted) {
      setState(() => _isScrolledUp = scrolledUp);
    }
  }

  void _onSelectionChanged() {
    final sel = _terminalController.selection;
    if (sel == null) {
      _showSelectionToolbar = false;
    } else if (!_isPointerDown && !_isDraggingHandle) {
      _showSelectionToolbar = true;
      unawaited(_refreshClipboardStatus());
    }
    if (mounted) {
      setState(() {});
    }
    _syncToolbarOverlay();
  }

  void _syncToolbarOverlay() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final shouldShow =
          _terminalController.selection != null &&
          _showSelectionToolbar &&
          !_isDraggingHandle;
      if (shouldShow) {
        if (!_toolbarController.isShowing) {
          _toolbarController.show();
        }
      } else {
        if (_toolbarController.isShowing) {
          _toolbarController.hide();
        }
      }
    });
  }

  Future<void> _refreshClipboardStatus() async {
    try {
      final hasStrings = await Clipboard.hasStrings();
      if (mounted && hasStrings != _clipboardHasText) {
        setState(() => _clipboardHasText = hasStrings);
      }
    } catch (_) {
      // Clipboard queries may fail in restricted sandboxes/tests; default safely.
    }
  }

  TextSelectionControls _selectionControlsFor(TargetPlatform platform) {
    if (platform == TargetPlatform.iOS || platform == TargetPlatform.macOS) {
      return cupertinoTextSelectionControls;
    }
    return materialTextSelectionControls;
  }

  int _lastNonEmptyBufferRow(Terminal terminal) {
    final lines = terminal.buffer.lines;
    for (int i = lines.length - 1; i >= 0; i--) {
      if (lines[i].getText().trimRight().isNotEmpty) {
        return i;
      }
    }
    return math.min(
      terminal.buffer.absoluteCursorY,
      math.max(0, lines.length - 1),
    );
  }

  bool _isEntireOutputSelected(BufferRange sel, Terminal terminal) {
    final norm = sel.normalized;
    final lastRow = _lastNonEmptyBufferRow(terminal);
    return norm.begin.y == 0 &&
        norm.begin.x == 0 &&
        norm.end.y >= lastRow &&
        norm.end.x >= terminal.viewWidth;
  }

  void _selectAllOutput(Terminal terminal) {
    final lastRow = _lastNonEmptyBufferRow(terminal);
    final endX = terminal.viewWidth;
    _showSelectionToolbar = true;
    _terminalController.setSelection(
      terminal.buffer.createAnchor(0, 0),
      terminal.buffer.createAnchor(endX, lastRow),
      mode: SelectionMode.line,
    );
    unawaited(_refreshClipboardStatus());
  }

  Future<void> _copySelectedText(Terminal terminal, BufferRange sel) async {
    final text = terminal.buffer.getText(sel);
    await Clipboard.setData(ClipboardData(text: text));
    unawaited(HapticFeedback.selectionClick());
    _terminalController.clearSelection();
  }

  Future<void> _pasteToTerminal(Terminal terminal) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text != null && text.isNotEmpty) {
      terminal.paste(text);
    }
    _terminalController.clearSelection();
  }

  void _updateSelectionFromHandleDrag({
    required Terminal terminal,
    required Offset globalPosition,
    required bool isStartHandle,
  }) {
    final rt = _terminalViewKey.currentState?.renderTerminal;
    final anchor = _dragFixedAnchor;
    if (rt == null || !rt.attached || !rt.hasSize || anchor == null) return;

    final cellHeight = rt.cellSize.height;
    final localPos = rt.globalToLocal(globalPosition + _dragPointerOffset);
    final rawCell = rt.getCellOffset(
      Offset(
        localPos.dx,
        localPos.dy.clamp(
          0.0,
          math.max(0.0, rt.size.height - cellHeight * 0.1),
        ),
      ),
    );
    final viewWidth = math.max(1, terminal.viewWidth);
    final maxRow = math.max(0, terminal.buffer.lines.length - 1);

    if (isStartHandle) {
      CellOffset nextBegin = rawCell;
      if (nextBegin.y > anchor.y ||
          (nextBegin.y == anchor.y && nextBegin.x >= anchor.x)) {
        if (anchor.x > 0) {
          nextBegin = CellOffset(anchor.x - 1, anchor.y);
        } else if (anchor.y > 0) {
          nextBegin = CellOffset(viewWidth - 1, anchor.y - 1);
        } else {
          nextBegin = const CellOffset(0, 0);
        }
      }
      _terminalController.setSelection(
        terminal.buffer.createAnchorFromOffset(nextBegin),
        terminal.buffer.createAnchorFromOffset(anchor),
        mode: SelectionMode.line,
      );
    } else {
      CellOffset nextEnd = CellOffset(
        (rawCell.x + 1).clamp(1, viewWidth),
        rawCell.y,
      );
      if (nextEnd.y < anchor.y ||
          (nextEnd.y == anchor.y && nextEnd.x <= anchor.x)) {
        if (anchor.x < viewWidth) {
          nextEnd = CellOffset(anchor.x + 1, anchor.y);
        } else if (anchor.y < maxRow) {
          nextEnd = CellOffset(1, anchor.y + 1);
        } else {
          nextEnd = CellOffset(viewWidth, anchor.y);
        }
      }
      _terminalController.setSelection(
        terminal.buffer.createAnchorFromOffset(anchor),
        terminal.buffer.createAnchorFromOffset(nextEnd),
        mode: SelectionMode.line,
      );
    }
  }

  void _finishHandleDrag() {
    setState(() {
      _isDraggingHandle = false;
      _dragFixedAnchor = null;
      _dragPointerOffset = Offset.zero;
      _showSelectionToolbar = _terminalController.selection != null;
    });
    _syncToolbarOverlay();
    unawaited(_refreshClipboardStatus());
  }

  List<Widget> _buildSelectionHandles(BuildContext context, Terminal terminal) {
    final sel = _terminalController.selection;
    if (sel == null) return const <Widget>[];

    final rt = _terminalViewKey.currentState?.renderTerminal;
    final stackObj = _terminalStackKey.currentContext?.findRenderObject();
    if (rt == null ||
        !rt.attached ||
        !rt.hasSize ||
        stackObj is! RenderBox ||
        !stackObj.attached ||
        !stackObj.hasSize) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _terminalController.selection != null) {
          setState(() {});
        }
      });
      return const <Widget>[];
    }

    final norm = sel.normalized;
    final linesLen = terminal.buffer.lines.length;
    if (norm.begin.y < 0 ||
        norm.end.y < 0 ||
        norm.begin.y >= linesLen ||
        norm.end.y >= linesLen) {
      return const <Widget>[];
    }

    final cellHeight = rt.cellSize.height;
    final controls = _selectionControlsFor(Theme.of(context).platform);

    Widget? buildSingleHandle({
      required Key key,
      required CellOffset cell,
      required TextSelectionHandleType type,
      required bool isStartHandle,
      required CellOffset fixedAnchor,
    }) {
      final vertexInTerminal = rt.getOffset(cell) + Offset(0, cellHeight);
      final vertexInStack = stackObj.globalToLocal(
        rt.localToGlobal(vertexInTerminal),
      );
      if (vertexInStack.dy < cellHeight * 0.4 ||
          vertexInStack.dy > stackObj.size.height + 2) {
        return null;
      }

      final clampedX = vertexInStack.dx.clamp(0.0, stackObj.size.width);
      final anchor = controls.getHandleAnchor(type, cellHeight);

      return Positioned(
        left: clampedX - anchor.dx - _handleTouchPadding,
        top: vertexInStack.dy - anchor.dy - _handleTouchPadding,
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onPanStart: (details) {
            final targetCell = isStartHandle
                ? cell
                : CellOffset(math.max(0, cell.x - 1), cell.y);
            final targetGlobal = rt.localToGlobal(
              rt.getOffset(targetCell) +
                  Offset(rt.cellSize.width * 0.5, cellHeight * 0.5),
            );
            setState(() {
              _isDraggingHandle = true;
              _showSelectionToolbar = false;
              _dragFixedAnchor = fixedAnchor;
              _dragPointerOffset = targetGlobal - details.globalPosition;
            });
            _syncToolbarOverlay();
          },
          onPanUpdate: (details) => _updateSelectionFromHandleDrag(
            terminal: terminal,
            globalPosition: details.globalPosition,
            isStartHandle: isStartHandle,
          ),
          onPanEnd: (_) => _finishHandleDrag(),
          onPanCancel: _finishHandleDrag,
          child: Padding(
            padding: const EdgeInsets.all(_handleTouchPadding),
            child: controls.buildHandle(context, type, cellHeight),
          ),
        ),
      );
    }

    final handles = <Widget>[];
    final startHandle = buildSingleHandle(
      key: const ValueKey('ssh_selection_handle_start'),
      cell: norm.begin,
      type: TextSelectionHandleType.left,
      isStartHandle: true,
      fixedAnchor: norm.end,
    );
    if (startHandle != null) handles.add(startHandle);

    final endHandle = buildSingleHandle(
      key: const ValueKey('ssh_selection_handle_end'),
      cell: norm.end,
      type: TextSelectionHandleType.right,
      isStartHandle: false,
      fixedAnchor: norm.begin,
    );
    if (endHandle != null) handles.add(endHandle);
    return handles;
  }

  Widget _buildSelectionToolbarOverlay(
    BuildContext overlayContext,
    SshConsoleController consoleController,
    SshSessionStatus sessionStatus,
  ) {
    final sel = _terminalController.selection;
    final rt = _terminalViewKey.currentState?.renderTerminal;
    if (sel == null ||
        !_showSelectionToolbar ||
        _isDraggingHandle ||
        rt == null ||
        !rt.attached ||
        !rt.hasSize) {
      return const SizedBox.shrink();
    }

    final norm = sel.normalized;
    final linesLen = consoleController.terminal.buffer.lines.length;
    if (norm.begin.y < 0 ||
        norm.end.y < 0 ||
        norm.begin.y >= linesLen ||
        norm.end.y >= linesLen) {
      return const SizedBox.shrink();
    }

    final cellHeight = rt.cellSize.height;
    final maxWidth = rt.size.width;
    final maxHeight = rt.size.height;

    final rawStart = rt.getOffset(norm.begin) + Offset(0, cellHeight);
    final rawEnd = rt.getOffset(norm.end) + Offset(0, cellHeight);
    final startPoint = Offset(
      rawStart.dx.clamp(0.0, maxWidth),
      rawStart.dy.clamp(cellHeight, maxHeight),
    );
    final endPoint = Offset(
      rawEnd.dx.clamp(0.0, maxWidth),
      rawEnd.dy.clamp(cellHeight, maxHeight),
    );

    final baseAnchors = TextSelectionToolbarAnchors.fromSelection(
      renderBox: rt,
      startGlyphHeight: cellHeight,
      endGlyphHeight: cellHeight,
      selectionEndpoints: [
        TextSelectionPoint(startPoint, TextDirection.ltr),
        TextSelectionPoint(endPoint, TextDirection.ltr),
      ],
    );
    final anchors = TextSelectionToolbarAnchors(
      primaryAnchor: baseAnchors.primaryAnchor.translate(0, -6),
      secondaryAnchor: baseAnchors.secondaryAnchor?.translate(0, 26),
    );

    final terminal = consoleController.terminal;
    final hasAnyText =
        terminal.buffer.lines.length > 0 &&
        (_lastNonEmptyBufferRow(terminal) > 0 ||
            terminal.buffer.lines[0].getText().trimRight().isNotEmpty);

    final buttonItems = <ContextMenuButtonItem>[
      if (!sel.isCollapsed)
        ContextMenuButtonItem(
          type: ContextMenuButtonType.copy,
          onPressed: () => unawaited(_copySelectedText(terminal, sel)),
        ),
      if (sessionStatus.isConnected && _clipboardHasText)
        ContextMenuButtonItem(
          type: ContextMenuButtonType.paste,
          onPressed: () => unawaited(_pasteToTerminal(terminal)),
        ),
      if (hasAnyText && !_isEntireOutputSelected(sel, terminal))
        ContextMenuButtonItem(
          type: ContextMenuButtonType.selectAll,
          onPressed: () => _selectAllOutput(terminal),
        ),
    ];

    if (buttonItems.isEmpty) {
      return const SizedBox.shrink();
    }

    return AdaptiveTextSelectionToolbar.buttonItems(
      buttonItems: buttonItems,
      anchors: anchors,
    );
  }

  void _scrollToBottom() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    if (!pos.hasContentDimensions) return;
    unawaited(
      pos.animateTo(
        pos.maxScrollExtent,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      ),
    );
  }

  void _showSoftKeyboard() {
    if (!mounted) return;
    if (!_softKeyboardEnabled) {
      setState(() => _softKeyboardEnabled = true);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_softKeyboardEnabled) return;
      _terminalFocusNode.requestFocus();
      _terminalViewKey.currentState?.requestKeyboard();
    });
  }

  void _hideSoftKeyboard({bool unfocus = true}) {
    if (_softKeyboardEnabled && mounted) {
      setState(() => _softKeyboardEnabled = false);
    }
    _terminalViewKey.currentState?.closeKeyboard();
    if (unfocus && _terminalFocusNode.hasFocus) {
      _terminalFocusNode.unfocus();
    }
  }

  bool _onTerminalScrollNotification(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;

    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _wasDragScrollActive = true;
      _dragOrMultiTouchExceeded = true;
      _lastUserScrollAt = DateTime.now();
      if (_softKeyboardEnabled) {
        _hideSoftKeyboard();
      }
      if (_showSelectionToolbar && mounted) {
        setState(() => _showSelectionToolbar = false);
        _syncToolbarOverlay();
      }
    } else if (notification is ScrollUpdateNotification) {
      if (notification.dragDetails != null || _wasDragScrollActive) {
        _lastUserScrollAt = DateTime.now();
      }
    } else if (notification is ScrollEndNotification) {
      if (_wasDragScrollActive) {
        _lastUserScrollAt = DateTime.now();
      }
      _wasDragScrollActive = false;
    }
    return false;
  }

  void _resetPointerTracking() {
    _isPointerDown = false;
    _activePointer = null;
    _pointerDownPos = null;
    _pointerDownTime = null;
    _dragOrMultiTouchExceeded = false;
    _wasScrollingAtDown = false;
    _wasSelectingAtDown = false;
    _wasKeyboardOpenAtDown = false;
  }

  void _handleTerminalPointerDown(PointerDownEvent event) {
    _isPointerDown = true;
    if (_activePointer != null) {
      _dragOrMultiTouchExceeded = true;
      return;
    }
    final now = DateTime.now();
    final isPosScrolling =
        _scrollController.hasClients &&
        _scrollController.position.isScrollingNotifier.value;
    final recentUserScroll =
        _lastUserScrollAt != null &&
        now.difference(_lastUserScrollAt!) < _flingGuardWindow;

    _activePointer = event.pointer;
    _pointerDownPos = event.position;
    _pointerDownTime = now;
    _dragOrMultiTouchExceeded = false;
    _wasKeyboardOpenAtDown = _softKeyboardEnabled;
    _wasSelectingAtDown = _terminalController.selection != null;
    _wasScrollingAtDown =
        _wasDragScrollActive || isPosScrolling || recentUserScroll;
  }

  void _handleTerminalPointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointer || _pointerDownPos == null) return;
    if ((event.position - _pointerDownPos!).distance > kTouchSlop) {
      _dragOrMultiTouchExceeded = true;
    }
  }

  void _handleTerminalPointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointer) return;
    final downTime = _pointerDownTime;
    final movedTooFar = _dragOrMultiTouchExceeded;
    final wasScrolling = _wasScrollingAtDown;
    final wasSelecting = _wasSelectingAtDown;
    final wasKeyboardOpen = _wasKeyboardOpenAtDown;
    _resetPointerTracking();

    if (_terminalController.selection != null && !_isDraggingHandle) {
      setState(() => _showSelectionToolbar = true);
      _syncToolbarOverlay();
      unawaited(_refreshClipboardStatus());
      return;
    }

    if (wasKeyboardOpen || movedTooFar || wasScrolling || wasSelecting) {
      return;
    }
    if (!_isNearBottom) {
      return;
    }
    if (downTime != null &&
        DateTime.now().difference(downTime) > _tapMaxDuration) {
      return;
    }
    _showSoftKeyboard();
  }

  void _copyAll(String text) {
    Clipboard.setData(ClipboardData(text: text));
    final l10n = AppLocalizations.of(context);
    LuciToastManager.showSuccess(
      context,
      l10n?.sshTerminalAllCopied ?? 'Terminal output copied to clipboard',
    );
  }

  Future<void> _clearBuffer(SshConsoleController controller) async {
    _hideSoftKeyboard();
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n?.sshTerminalClearConfirm ?? 'Clear terminal output?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n?.actionCancel ?? 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n?.actionDelete ?? 'Clear'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      _terminalController.clearSelection();
      controller.clearBuffer();
    }
  }

  Widget _buildKeycapButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    required ThemeData theme,
  }) {
    final enabled = onPressed != null;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled
              ? () {
                  unawaited(HapticFeedback.selectionClick());
                  onPressed();
                }
              : null,
          borderRadius: BorderRadius.circular(6),
          child: Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: enabled ? 0.9 : 0.4,
              ),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: theme.colorScheme.outlineVariant.withValues(
                  alpha: enabled ? 0.6 : 0.25,
                ),
                width: 0.8,
              ),
            ),
            child: Icon(
              icon,
              size: 18,
              color: enabled
                  ? theme.colorScheme.onSurface
                  : theme.colorScheme.onSurface.withValues(alpha: 0.3),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTextKeycapButton({
    required String label,
    required String tooltip,
    required VoidCallback? onPressed,
    required ThemeData theme,
  }) {
    final enabled = onPressed != null;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled
              ? () {
                  unawaited(HapticFeedback.selectionClick());
                  onPressed();
                }
              : null,
          borderRadius: BorderRadius.circular(6),
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: enabled ? 0.9 : 0.4,
              ),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: theme.colorScheme.outlineVariant.withValues(
                  alpha: enabled ? 0.6 : 0.25,
                ),
                width: 0.8,
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: enabled
                    ? theme.colorScheme.onSurface
                    : theme.colorScheme.onSurface.withValues(alpha: 0.3),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showSaveDialog(
    String initialCommand,
    SshConsoleController controller,
    AppLocalizations? l10n,
  ) async {
    final res = await SaveCommandDialog.show(
      context,
      initialCommand: initialCommand,
    );
    if (res != null && mounted) {
      final saveResult = await controller.saveCommand(
        res['name']!,
        res['command']!,
      );
      if (!mounted) return;
      if (saveResult == SaveResult.ok) {
        LuciToastManager.showSuccess(
          context,
          l10n?.sshCommandSaved ?? 'Command saved',
        );
      } else if (saveResult == SaveResult.limitReached) {
        LuciToastManager.showError(
          context,
          l10n?.sshTerminalMaxCommandsReached ??
              'Maximum of 50 saved commands reached. Delete one to save another.',
        );
      } else {
        LuciToastManager.showError(context, 'Failed to save command');
      }
    }
  }

  void _showSavedCommandsSheet(
    List<SavedSshCommand> commands,
    SshConsoleController controller,
    AppLocalizations? l10n,
  ) {
    _hideSoftKeyboard();
    SavedCommandsSheet.show(
      context,
      commands: commands,
      onRun: (cmd) async {
        final risk = controller.classifyCommand(cmd.command);
        if (risk == SshCommandRisk.destructive) {
          final confirmed = await LuciGuardrail.confirmCriticalOperation(
            context,
            title:
                l10n?.sshTerminalRiskDestructiveTitle ??
                'Potentially Destructive Command',
            description:
                l10n?.sshTerminalRiskDestructiveBody ??
                'This command may cause service interruption or data loss. Proceed only if you understand the consequences.',
            requireAcknowledgement: true,
            isDestructive: true,
          );
          if (!confirmed || !mounted) return;
        } else if (risk == SshCommandRisk.elevated) {
          LuciToastManager.showWarning(
            context,
            l10n?.sshTerminalRiskElevatedBody ??
                'This command modifies router configuration. Review carefully before sending.',
          );
        }

        controller.sendCommand(cmd.command);
      },
      onDelete: (cmd) async {
        await controller.deleteSavedCommand(cmd.id);
        if (mounted) {
          LuciToastManager.showSuccess(
            context,
            l10n?.sshCommandDeleted ?? 'Command deleted',
          );
        }
      },
      onAdd: () => _showSaveDialog('', controller, l10n),
      onImport: () => _importSavedCommands(controller, l10n),
    );
  }

  Future<void> _importSavedCommands(
    SshConsoleController controller,
    AppLocalizations? l10n,
  ) async {
    try {
      PlatformFile? pickedFile;
      bool pickerAttempted = false;
      try {
        pickedFile = await AppLifecycleCoordinator.runWithTransientUi(
          TransientSystemUiKind.filePicker,
          () => FilePicker.pickFile(
            type: FileType.custom,
            allowedExtensions: ['json'],
          ),
        );
        pickerAttempted = true;
      } catch (e, stack) {
        Logger.exception('FilePicker custom extension failed', e, stack);
      }

      if (!pickerAttempted) {
        try {
          pickedFile = await AppLifecycleCoordinator.runWithTransientUi(
            TransientSystemUiKind.filePicker,
            () => FilePicker.pickFile(type: FileType.any),
          );
        } catch (e, stack) {
          Logger.exception('FilePicker any fallback failed', e, stack);
          return;
        }
      }

      if (pickedFile == null) return;

      String? content;
      try {
        final bytes = await pickedFile.readAsBytes();
        if (bytes.isNotEmpty) {
          content = utf8.decode(bytes);
        }
      } catch (_) {
        if (pickedFile.path != null) {
          try {
            content = await File(pickedFile.path!).readAsString();
          } catch (e, stack) {
            Logger.exception('Reading file from path failed', e, stack);
          }
        }
      }

      if (content == null || content.trim().isEmpty) {
        if (mounted) {
          LuciToastManager.showError(
            context,
            l10n?.sshImportCommandsEmpty ?? 'The selected file is empty.',
          );
        }
        return;
      }

      final count = await controller.importCommands(content);
      if (!mounted) return;

      if (count > 0) {
        LuciToastManager.showSuccess(
          context,
          l10n?.sshImportCommandsSuccess(count) ??
              'Successfully imported $count command(s)',
        );
      } else {
        LuciToastManager.showWarning(
          context,
          l10n?.sshImportCommandsNoValid ??
              'No valid SSH commands found in JSON.',
        );
      }
    } catch (e) {
      if (mounted) {
        LuciToastManager.showError(context, 'Import failed: $e');
      }
    }
  }

  String _statusLabel(SshSessionStatus status, AppLocalizations? l10n) {
    switch (status) {
      case SshSessionStatus.connected:
        return l10n?.sshTerminalConnected ?? 'Connected';
      case SshSessionStatus.connecting:
        return 'Connecting...';
      case SshSessionStatus.authFailed:
        return l10n?.sshTerminalAuthFailed ?? 'Auth Failed';
      case SshSessionStatus.connectionFailed:
        return l10n?.sshTerminalConnectionFailed ?? 'Connection Failed';
      case SshSessionStatus.disconnected:
        return l10n?.sshTerminalDisconnected ?? 'Disconnected';
    }
  }

  Color _statusColor(SshSessionStatus status) {
    switch (status) {
      case SshSessionStatus.connected:
        return Colors.green;
      case SshSessionStatus.connecting:
        return Colors.amber;
      case SshSessionStatus.authFailed:
      case SshSessionStatus.connectionFailed:
        return Colors.red;
      case SshSessionStatus.disconnected:
        return Colors.grey;
    }
  }

  void _syncControllerHandlers(
    String routerId,
    SshConsoleController controller,
  ) {
    if (_attachedController == controller && _attachedRouterId == routerId) {
      return;
    }
    if (_attachedController != null && _attachedController != controller) {
      _promptCancelTrigger.cancel();
      _attachedController!.detachForegroundHandlers();
      unawaited(_attachedController!.retireActiveSession());
    }
    _attachedController = controller;
    _attachedRouterId = routerId;

    bool isScopeValid() {
      if (!mounted || !_isAuthorized) return false;
      final appState = ref.read(appStateProvider);
      if (appState.reviewerModeEnabled) return true;
      return appState.selectedRouter?.id == routerId;
    }

    controller.attachForegroundHandlers(
      onPassphrasePrompt: (keySummary, isAttemptValid) {
        return showSshPassphrasePromptDialog(
          context,
          keySummary: keySummary,
          isStillValid: () => isScopeValid() && isAttemptValid(),
          cancelTrigger: _promptCancelTrigger,
        );
      },
      onKeyboardInteractive: (request, isAttemptValid) {
        return showSshKeyboardInteractiveDialog(
          context,
          request: request,
          isStillValid: () => isScopeValid() && isAttemptValid(),
          cancelTrigger: _promptCancelTrigger,
        );
      },
      onCancelPendingPrompts: _promptCancelTrigger.cancel,
    );
  }

  Future<void> _openConfigure(
    String routerId,
    SshConsoleController controller,
  ) async {
    if (_isOpeningConfig || !mounted) return;
    final appState = ref.read(appStateProvider);
    if (routerId.isEmpty && !appState.reviewerModeEnabled) return;
    _isOpeningConfig = true;
    try {
      final saved = await BiometricGateHelper.openSshConfig(
        context,
        appState: appState,
        expectedRouterId: routerId,
        alreadyVerified:
            _isAuthorized &&
            (_hasBiometricGrant ||
                !appState.biometricPreferences.requireForSsh),
      );
      if (!mounted) return;
      final latestState = ref.read(appStateProvider);
      final currentRouterId = latestState.selectedRouter?.id ?? '';
      if (saved == true &&
          (currentRouterId == routerId ||
              (latestState.reviewerModeEnabled && routerId.isEmpty))) {
        await controller.reconnect();
      }
    } finally {
      _isOpeningConfig = false;
    }
  }

  String _subtitleText(
    String routerName,
    String statusLabel,
    SshTerminalState state,
  ) {
    final buffer = StringBuffer('$routerName • $statusLabel');
    if (state.activePort != null) {
      final sourceLabel = switch (state.portSource) {
        SshPortResolutionSource.custom => 'Custom',
        SshPortResolutionSource.detected => 'Auto',
        SshPortResolutionSource.confirmedAbsent ||
        SshPortResolutionSource.explicitlyDisabled ||
        SshPortResolutionSource.unavailable ||
        SshPortResolutionSource.preLoginDefault => 'Default',
        SshPortResolutionSource.mock => 'Demo',
        null => '',
      };
      if (sourceLabel.isNotEmpty) {
        buffer.write(' • :${state.activePort} ($sourceLabel)');
      } else {
        buffer.write(' • :${state.activePort}');
      }
    }
    return buffer.toString();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String>(
      appStateProvider.select((s) => s.selectedRouter?.id ?? ''),
      (prev, next) {
        if (prev != null && prev != next) {
          _promptCancelTrigger.cancel();
          _attachedController?.detachForegroundHandlers();
          unawaited(
            _attachedController?.retireActiveSession() ?? Future.value(),
          );
          _attachedController = null;
          _attachedRouterId = null;
        }
      },
    );
    ref.listen<bool>(
      appStateProvider.select((s) => s.biometricPreferences.requireForSsh),
      (_, requireForSsh) {
        if (requireForSsh && !_hasBiometricGrant && _isAuthorized) {
          _promptCancelTrigger.cancel();
          _attachedController?.detachForegroundHandlers();
          unawaited(
            _attachedController?.retireActiveSession() ?? Future.value(),
          );
          _attachedController = null;
          _attachedRouterId = null;
          if (mounted) {
            setState(() => _isAuthorized = false);
          }
        }
      },
    );

    final router = ref.watch(appStateProvider.select((s) => s.selectedRouter));
    final routerId = router?.id ?? '';
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    if (!_isAuthorized) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n?.sshTerminalTitle ?? 'SSH Terminal')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.lock_outline_rounded,
                  size: 48,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(height: 16),
                Text(
                  l10n?.biometricSshTitle ?? 'SSH Terminal',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  l10n?.biometricSshLockedMessage ??
                      'Authenticate to unlock and connect the interactive SSH terminal.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _isAuthorizing ? null : _authenticateDirectEntry,
                  icon: const Icon(Icons.lock_open_rounded),
                  label: Text(
                    l10n?.biometricSshUnlockBtn ?? 'Unlock SSH Terminal',
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final state = ref.watch(sshConsoleControllerProvider(routerId));
    final controller = ref.read(
      sshConsoleControllerProvider(routerId).notifier,
    );
    _syncControllerHandlers(routerId, controller);

    final statusColor = _statusColor(state.sessionStatus);
    final statusLabel = _statusLabel(state.sessionStatus, l10n);
    final hasSessionError =
        state.sessionStatus == SshSessionStatus.authFailed ||
        state.sessionStatus == SshSessionStatus.connectionFailed;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n?.sshTerminalTitle ?? 'SSH Terminal'),
            Text(
              _subtitleText(
                router?.displayName ?? 'Router',
                statusLabel,
                state,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(color: statusColor),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.tune_rounded),
            tooltip: l10n?.sshConfigureBtn ?? 'Configure',
            onPressed: () => unawaited(_openConfigure(routerId, controller)),
          ),
          Badge(
            isLabelVisible: state.savedCommands.isNotEmpty,
            label: Text('${state.savedCommands.length}'),
            child: IconButton(
              icon: const Icon(Icons.bookmarks_outlined),
              tooltip: l10n?.sshTerminalSavedCommands ?? 'Saved Commands',
              onPressed: () => _showSavedCommandsSheet(
                state.savedCommands,
                controller,
                l10n,
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.copy_all_outlined),
            tooltip: l10n?.sshTerminalCopyAll ?? 'Copy All',
            onPressed: () => _copyAll(controller.getAllText()),
          ),
          IconButton(
            icon: const Icon(Icons.delete_sweep_outlined),
            tooltip: l10n?.sshTerminalClear ?? 'Clear Terminal',
            onPressed: () => _clearBuffer(controller),
          ),
        ],
      ),
      body: Column(
        children: [
          // Dismissible session note banner
          if (!_noteDismissed)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: theme.colorScheme.surfaceContainerHighest,
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline,
                    size: 18,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n?.sshTerminalSessionNote ??
                          'Shell state persists within this session (cd, exports work). Closing the screen ends the session.',
                      style: theme.textTheme.labelSmall,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: () => setState(() => _noteDismissed = true),
                  ),
                ],
              ),
            ),

          if (hasSessionError)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: theme.colorScheme.errorContainer,
              child: Row(
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 18,
                    color: theme.colorScheme.onErrorContainer,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      state.lastErrorMessage?.isNotEmpty == true
                          ? state.lastErrorMessage!
                          : statusLabel,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => controller.reconnect(),
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.onErrorContainer,
                      visualDensity: VisualDensity.compact,
                    ),
                    child: Text(l10n?.sshTerminalReconnect ?? 'Reconnect'),
                  ),
                  if (state.isLocalNetworkDenied) ...[
                    const SizedBox(width: 4),
                    TextButton.icon(
                      onPressed: () => unawaited(
                        LocalNetworkPermissionService.openAppSettings(),
                      ),
                      icon: const Icon(Icons.settings_rounded, size: 16),
                      label: const Text('Open Settings'),
                      style: TextButton.styleFrom(
                        foregroundColor: theme.colorScheme.onErrorContainer,
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ],
                  const SizedBox(width: 4),
                  FilledButton.tonalIcon(
                    onPressed: () =>
                        unawaited(_openConfigure(routerId, controller)),
                    icon: const Icon(Icons.tune_rounded, size: 16),
                    label: Text(l10n?.sshConfigureBtn ?? 'Configure'),
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
              ),
            ),

          // Interactive VT100 / xterm Terminal View
          Expanded(
            child: OverlayPortal(
              controller: _toolbarController,
              overlayChildBuilder: (overlayCtx) =>
                  _buildSelectionToolbarOverlay(
                    overlayCtx,
                    controller,
                    state.sessionStatus,
                  ),
              child: Stack(
                key: _terminalStackKey,
                clipBehavior: Clip.none,
                children: [
                  ClipRect(
                    child: Container(
                      color: theme.colorScheme.surface,
                      width: double.infinity,
                      height: double.infinity,
                      child: Listener(
                        behavior: HitTestBehavior.translucent,
                        onPointerDown: _handleTerminalPointerDown,
                        onPointerMove: _handleTerminalPointerMove,
                        onPointerUp: _handleTerminalPointerUp,
                        onPointerCancel: (_) => _resetPointerTracking(),
                        child: NotificationListener<ScrollNotification>(
                          onNotification: _onTerminalScrollNotification,
                          child: TerminalView(
                            controller.terminal,
                            key: _terminalViewKey,
                            controller: _terminalController,
                            scrollController: _scrollController,
                            focusNode: _terminalFocusNode,
                            autofocus: false,
                            readOnly: !_softKeyboardEnabled,
                            autoResize: true,
                            deleteDetection: true,
                            cursorType: TerminalCursorType.block,
                            keyboardType: TextInputType.emailAddress,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            theme: TerminalTheme(
                              cursor: theme.colorScheme.primary,
                              selection: theme.colorScheme.primary.withValues(
                                alpha: 0.35,
                              ),
                              foreground: theme.colorScheme.onSurface,
                              background: theme.colorScheme.surface,
                              black: const Color(0XFF1E1E1E),
                              red: const Color(0XFFCD3131),
                              green: const Color(0XFF0DBC79),
                              yellow: const Color(0XFFE5E510),
                              blue: const Color(0XFF2472C8),
                              magenta: const Color(0XFFBC3FBC),
                              cyan: const Color(0XFF11A8CD),
                              white: const Color(0XFFE5E5E5),
                              brightBlack: const Color(0XFF666666),
                              brightRed: const Color(0XFFF14C4C),
                              brightGreen: const Color(0XFF23D18B),
                              brightYellow: const Color(0XFFF5F543),
                              brightBlue: const Color(0XFF3B8EEA),
                              brightMagenta: const Color(0XFFD670D6),
                              brightCyan: const Color(0XFF29B8DB),
                              brightWhite: const Color(0XFFFFFFFF),
                              searchHitBackground: const Color(0XFFFFFF2B),
                              searchHitBackgroundCurrent: const Color(
                                0XFF31FF26,
                              ),
                              searchHitForeground: const Color(0XFF000000),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  ..._buildSelectionHandles(context, controller.terminal),
                  if (_isScrolledUp)
                    Positioned(
                      right: 12,
                      bottom: 12,
                      child: Material(
                        elevation: 3,
                        borderRadius: BorderRadius.circular(20),
                        color: theme.colorScheme.secondaryContainer.withValues(
                          alpha: 0.92,
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(20),
                          onTap: _scrollToBottom,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 7,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.arrow_downward_rounded,
                                  size: 16,
                                  color: theme.colorScheme.onSecondaryContainer,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  l10n?.sshTerminalScrollToBottom ??
                                      'Jump to bottom',
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color:
                                        theme.colorScheme.onSecondaryContainer,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),

          // Bottom Accessory Bar (ESC, TAB, Ctrl+C, arrow keys, keyboard toggle)
          // Located at the bottom of the screen; rises above the software keyboard when opened
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              color: theme.colorScheme.surfaceContainerLow,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    // ESC key
                    _buildTextKeycapButton(
                      label: 'ESC',
                      tooltip: 'Escape (ESC)',
                      onPressed: state.sessionStatus.isConnected
                          ? () => controller.sendEscape()
                          : null,
                      theme: theme,
                    ),
                    const SizedBox(width: 4),
                    // TAB key
                    _buildTextKeycapButton(
                      label: 'TAB',
                      tooltip: 'Tab (Auto-complete)',
                      onPressed: state.sessionStatus.isConnected
                          ? () => controller.sendTab()
                          : null,
                      theme: theme,
                    ),
                    const SizedBox(width: 6),
                    // Prominent Ctrl+C button
                    Tooltip(
                      message:
                          l10n?.sshTerminalCtrlCTooltip ??
                          'Send interrupt signal (Ctrl+C) to current process',
                      child: OutlinedButton.icon(
                        icon: Icon(
                          Icons.stop_circle_outlined,
                          size: 16,
                          color: theme.colorScheme.error,
                        ),
                        label: Text(
                          l10n?.sshTerminalCtrlC ?? 'Ctrl+C',
                          style: TextStyle(
                            color: theme.colorScheme.error,
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        onPressed: state.sessionStatus.isConnected
                            ? () {
                                unawaited(HapticFeedback.lightImpact());
                                controller.sendCtrlC();
                              }
                            : null,
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(
                            color: theme.colorScheme.error.withValues(
                              alpha: state.sessionStatus.isConnected
                                  ? 1.0
                                  : 0.3,
                            ),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          minimumSize: const Size(0, 32),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    // Keyboard Arrow Controls
                    _buildKeycapButton(
                      icon: Icons.keyboard_arrow_left_rounded,
                      tooltip: l10n?.sshTerminalArrowLeft ?? 'Left (←)',
                      onPressed: state.sessionStatus.isConnected
                          ? () => controller.sendArrowLeft()
                          : null,
                      theme: theme,
                    ),
                    const SizedBox(width: 4),
                    _buildKeycapButton(
                      icon: Icons.keyboard_arrow_up_rounded,
                      tooltip: l10n?.sshTerminalArrowUp ?? 'Up (↑)',
                      onPressed: state.sessionStatus.isConnected
                          ? () => controller.sendArrowUp()
                          : null,
                      theme: theme,
                    ),
                    const SizedBox(width: 4),
                    _buildKeycapButton(
                      icon: Icons.keyboard_arrow_down_rounded,
                      tooltip: l10n?.sshTerminalArrowDown ?? 'Down (↓)',
                      onPressed: state.sessionStatus.isConnected
                          ? () => controller.sendArrowDown()
                          : null,
                      theme: theme,
                    ),
                    const SizedBox(width: 4),
                    _buildKeycapButton(
                      icon: Icons.keyboard_arrow_right_rounded,
                      tooltip: l10n?.sshTerminalArrowRight ?? 'Right (→)',
                      onPressed: state.sessionStatus.isConnected
                          ? () => controller.sendArrowRight()
                          : null,
                      theme: theme,
                    ),
                    const SizedBox(width: 6),
                    // Keyboard toggle button
                    Tooltip(
                      message: _softKeyboardEnabled
                          ? (l10n?.sshTerminalHideKeyboard ?? 'Hide Keyboard')
                          : (l10n?.sshTerminalShowKeyboard ?? 'Show Keyboard'),
                      child: IconButton(
                        icon: Icon(
                          _softKeyboardEnabled
                              ? Icons.keyboard_hide_outlined
                              : Icons.keyboard_outlined,
                          size: 20,
                        ),
                        onPressed: () {
                          if (_softKeyboardEnabled) {
                            _hideSoftKeyboard();
                          } else {
                            _showSoftKeyboard();
                          }
                        },
                      ),
                    ),
                    if (!state.sessionStatus.isConnected) ...[
                      const SizedBox(width: 8),
                      TextButton.icon(
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: Text(l10n?.sshTerminalReconnect ?? 'Reconnect'),
                        onPressed: () => controller.reconnect(),
                      ),
                      if (hasSessionError) ...[
                        const SizedBox(width: 4),
                        TextButton.icon(
                          icon: const Icon(Icons.tune_rounded, size: 16),
                          label: Text(l10n?.sshConfigureBtn ?? 'Configure'),
                          onPressed: () =>
                              unawaited(_openConfigure(routerId, controller)),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
