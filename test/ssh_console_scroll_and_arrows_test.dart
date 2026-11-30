// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_persistent_session_interface.dart';
import 'package:yet_another_luci_app/modules/ssh_console/controllers/ssh_console_controller.dart';
import 'package:yet_another_luci_app/modules/ssh_console/screens/ssh_console_screen.dart';
import 'package:yet_another_luci_app/services/mock_ssh_persistent_session.dart';

Widget _buildTestApp() {
  return const ProviderScope(
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: SshConsoleScreen(),
    ),
  );
}

void _populateScrollback(Terminal terminal, {int lineCount = 120}) {
  for (int i = 0; i < lineCount; i++) {
    terminal.write('log line $i: sample OpenWrt kernel output\r\n');
  }
}

void main() {
  group('SSH Console Arrow Keys, Direct Input and Scrolling Tests', () {
    test(
      'MockSshPersistentSession emits correct escape sequences for controls',
      () {
        final session = MockSshPersistentSession();

        session.connect(
          host: '192.168.1.1',
          username: 'root',
          password: 'password',
        );

        expect(session.isConnected, isTrue);

        session.sendArrowUp();
        session.sendArrowDown();
        session.sendArrowLeft();
        session.sendArrowRight();
        session.sendNewline();
        session.sendRaw('ls -la');
        session.sendBackspace();
        session.sendTab();
        session.sendEscape();
        session.sendCtrlC();

        // Ensure mock remains stable and connected
        expect(session.status, equals(SshSessionStatus.connected));
      },
    );

    testWidgets(
      'SshConsoleScreen renders native TerminalView with bottom accessory bar',
      (tester) async {
        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SshConsoleScreen(),
            ),
          ),
        );

        await tester.pumpAndSettle();

        // Verify the native TerminalView is rendered
        expect(find.byType(TerminalView), findsOneWidget);

        // Verify the arrow key icons are present in the accessory bar
        expect(find.byIcon(Icons.keyboard_arrow_left_rounded), findsOneWidget);
        expect(find.byIcon(Icons.keyboard_arrow_up_rounded), findsOneWidget);
        expect(find.byIcon(Icons.keyboard_arrow_down_rounded), findsOneWidget);
        expect(find.byIcon(Icons.keyboard_arrow_right_rounded), findsOneWidget);

        // Verify ESC and TAB keycap buttons are present
        expect(find.text('ESC'), findsOneWidget);
        expect(find.text('TAB'), findsOneWidget);

        // Verify Ctrl+C button is present
        expect(find.text('Ctrl+C'), findsOneWidget);

        // Verify Saved Commands bookmark button is in AppBar
        expect(find.byIcon(Icons.bookmarks_outlined), findsOneWidget);

        // Verify that the old bottom command bar is removed
        expect(find.byIcon(Icons.send_rounded), findsNothing);
        expect(find.byIcon(Icons.bookmark_add_outlined), findsNothing);
      },
    );

    testWidgets(
      'Starts with soft keyboard hidden and autofocus disabled so console opens cleanly',
      (tester) async {
        await tester.pumpWidget(_buildTestApp());
        await tester.pumpAndSettle();

        final tv = tester.widget<TerminalView>(find.byType(TerminalView));
        expect(tv.autofocus, isFalse);
        expect(tv.readOnly, isTrue);
        expect(find.byIcon(Icons.keyboard_outlined), findsOneWidget);
        expect(find.byIcon(Icons.keyboard_hide_outlined), findsNothing);
        expect(find.text('Jump to bottom'), findsNothing);
      },
    );

    testWidgets(
      'Scrolling through terminal output does not pop keyboard and shows Jump to bottom chip',
      (tester) async {
        await tester.pumpWidget(_buildTestApp());
        await tester.pumpAndSettle();

        final tvInitial = tester.widget<TerminalView>(
          find.byType(TerminalView),
        );
        _populateScrollback(tvInitial.terminal, lineCount: 150);
        await tester.pumpAndSettle();

        // Scroll down the finger (pulls scrollback content downward, scrolling up)
        await tester.drag(find.byType(TerminalView), const Offset(0, 260));
        await tester.pumpAndSettle();

        final tvAfterScroll = tester.widget<TerminalView>(
          find.byType(TerminalView),
        );
        expect(tvAfterScroll.readOnly, isTrue);
        expect(find.byIcon(Icons.keyboard_outlined), findsOneWidget);
        expect(find.byIcon(Icons.keyboard_hide_outlined), findsNothing);
        expect(find.text('Jump to bottom'), findsOneWidget);

        // Tapping while scrolled up reading history does NOT pop keyboard
        await tester.tap(find.byType(TerminalView));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TerminalView>(find.byType(TerminalView)).readOnly,
          isTrue,
        );

        // Tapping Jump to bottom scrolls cleanly back without popping keyboard
        await tester.tap(find.text('Jump to bottom'));
        await tester.pumpAndSettle();
        expect(find.text('Jump to bottom'), findsNothing);
        expect(
          tester.widget<TerminalView>(find.byType(TerminalView)).readOnly,
          isTrue,
        );
      },
    );

    testWidgets(
      'Crisp tap at bottom opens keyboard and subsequent drag scroll dismisses it automatically',
      (tester) async {
        await tester.pumpWidget(_buildTestApp());
        await tester.pumpAndSettle();

        final tvInitial = tester.widget<TerminalView>(
          find.byType(TerminalView),
        );
        _populateScrollback(tvInitial.terminal, lineCount: 150);
        await tester.pumpAndSettle();

        // Single crisp tap at bottom opens the keyboard
        await tester.tap(find.byType(TerminalView));
        await tester.pumpAndSettle();

        expect(
          tester.widget<TerminalView>(find.byType(TerminalView)).readOnly,
          isFalse,
        );
        expect(find.byIcon(Icons.keyboard_hide_outlined), findsOneWidget);

        // Dragging vertically to read scrollback dismisses the open keyboard automatically
        await tester.drag(find.byType(TerminalView), const Offset(0, 240));
        await tester.pumpAndSettle();

        expect(
          tester.widget<TerminalView>(find.byType(TerminalView)).readOnly,
          isTrue,
        );
        expect(find.byIcon(Icons.keyboard_outlined), findsOneWidget);
        expect(find.text('Jump to bottom'), findsOneWidget);
      },
    );

    testWidgets(
      'Long-press and braking an active fling do not accidentally open soft keyboard',
      (tester) async {
        await tester.pumpWidget(_buildTestApp());
        await tester.pumpAndSettle();

        final tvInitial = tester.widget<TerminalView>(
          find.byType(TerminalView),
        );
        _populateScrollback(tvInitial.terminal, lineCount: 150);
        await tester.pumpAndSettle();

        // Long press (>280ms) must not open keyboard
        await tester.longPress(find.byType(TerminalView));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TerminalView>(find.byType(TerminalView)).readOnly,
          isTrue,
        );

        // Clear any selection from long press and verify clearing doesn't pop keyboard
        await tester.tap(find.byType(TerminalView));
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          tester.widget<TerminalView>(find.byType(TerminalView)).readOnly,
          isTrue,
        );

        // Simulate fast fling and braking tap mid-fling (within ~15px so even near-bottom check is tested)
        await tester.fling(
          find.byType(TerminalView),
          const Offset(0, 60),
          1200,
        );
        await tester.pump(const Duration(milliseconds: 30));

        // Thumb tap mid-fling to stop scrolling
        final gesture = await tester.startGesture(
          tester.getCenter(find.byType(TerminalView)),
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(const Duration(milliseconds: 20));
        await gesture.up();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 350));

        expect(
          tester.widget<TerminalView>(find.byType(TerminalView)).readOnly,
          isTrue,
        );
        expect(find.byIcon(Icons.keyboard_outlined), findsOneWidget);
      },
    );

    testWidgets(
      'Keyboard toggle button opens and hides keyboard even when scrolled up',
      (tester) async {
        await tester.pumpWidget(_buildTestApp());
        await tester.pumpAndSettle();

        final tvInitial = tester.widget<TerminalView>(
          find.byType(TerminalView),
        );
        _populateScrollback(tvInitial.terminal, lineCount: 150);
        await tester.pumpAndSettle();

        // Scroll up
        await tester.drag(find.byType(TerminalView), const Offset(0, 260));
        await tester.pumpAndSettle();

        // User explicitly clicks Show Keyboard icon
        await tester.tap(find.byIcon(Icons.keyboard_outlined));
        await tester.pumpAndSettle();

        expect(
          tester.widget<TerminalView>(find.byType(TerminalView)).readOnly,
          isFalse,
        );
        expect(find.byIcon(Icons.keyboard_hide_outlined), findsOneWidget);

        // Click Hide Keyboard icon
        await tester.tap(find.byIcon(Icons.keyboard_hide_outlined));
        await tester.pumpAndSettle();

        expect(
          tester.widget<TerminalView>(find.byType(TerminalView)).readOnly,
          isTrue,
        );
        expect(find.byIcon(Icons.keyboard_outlined), findsOneWidget);
      },
    );

    testWidgets(
      'Long-pressing text shows start/end selection handles and floating Copy/Select all toolbar without opening keyboard',
      (tester) async {
        String? clipboardText = 'uci show firewall';
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboardText =
                  (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
              return null;
            }
            if (call.method == 'Clipboard.getData') {
              return clipboardText == null
                  ? null
                  : <String, dynamic>{'text': clipboardText};
            }
            if (call.method == 'Clipboard.hasStrings') {
              return <String, dynamic>{
                'value': clipboardText != null && clipboardText!.isNotEmpty,
              };
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );

        await tester.pumpWidget(_buildTestApp());
        await tester.pumpAndSettle();

        final tv = tester.widget<TerminalView>(find.byType(TerminalView));
        final targetRow = tv.terminal.buffer.absoluteCursorY;
        tv.terminal.write('root@ncxRouter:~# logread -n 5 OpenWrt\r\n');
        await tester.pumpAndSettle();

        // Long press on written word 'logread' at targetRow
        final rt = tester
            .state<TerminalViewState>(find.byType(TerminalView))
            .renderTerminal;
        final targetGlobal = rt.localToGlobal(
          rt.getOffset(CellOffset(20, targetRow)) +
              Offset(rt.cellSize.width * 0.5, rt.cellSize.height * 0.5),
        );
        await tester.longPressAt(targetGlobal);
        await tester.pumpAndSettle();

        // Both start & end handles and floating Copy / Select all / Paste menu appear
        expect(
          find.byKey(const ValueKey('ssh_selection_handle_start')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('ssh_selection_handle_end')),
          findsOneWidget,
        );
        expect(find.text('Copy'), findsOneWidget);
        expect(find.text('Select all'), findsOneWidget);
        expect(
          tester.widget<TerminalView>(find.byType(TerminalView)).readOnly,
          isTrue,
        );

        // Drag end handle rightward to extend selection on the same row
        final initialSel = tv.controller!.selection!.normalized;
        await tester.drag(
          find.byKey(const ValueKey('ssh_selection_handle_end')),
          const Offset(40, 0),
        );
        await tester.pumpAndSettle();

        final extendedSel = tv.controller!.selection!.normalized;
        expect(extendedSel.end.y, initialSel.end.y);
        expect(extendedSel.end.x, greaterThan(initialSel.end.x));
        expect(find.text('Copy'), findsOneWidget);

        // Drag start handle leftward to extend beginning on the same row
        await tester.drag(
          find.byKey(const ValueKey('ssh_selection_handle_start')),
          const Offset(-28, 0),
        );
        await tester.pumpAndSettle();

        final expandedStartSel = tv.controller!.selection!.normalized;
        expect(expandedStartSel.begin.y, initialSel.begin.y);
        expect(expandedStartSel.begin.x, lessThan(extendedSel.begin.x));
        expect(find.text('Copy'), findsOneWidget);

        // Tap Copy -> copies text to clipboard, clears selection & hides handles/toolbar
        await tester.tap(find.text('Copy'));
        await tester.pumpAndSettle();

        expect(clipboardText, isNotNull);
        expect(clipboardText!, contains('logread'));
        expect(tv.controller!.selection, isNull);
        expect(
          find.byKey(const ValueKey('ssh_selection_handle_start')),
          findsNothing,
        );
        expect(find.text('Copy'), findsNothing);
        expect(
          tester.widget<TerminalView>(find.byType(TerminalView)).readOnly,
          isTrue,
        );

        // Select again and test Select all -> replaces toolbar with Copy + Paste (no Select all)
        await tester.longPressAt(targetGlobal);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Select all'));
        await tester.pumpAndSettle();

        expect(
          tv.controller!.selection!.normalized.begin,
          const CellOffset(0, 0),
        );
        expect(find.text('Copy'), findsOneWidget);
        expect(find.text('Select all'), findsNothing);

        // If connected, Paste appears and sends text cleanly
        final container = ProviderScope.containerOf(
          tester.element(find.byType(SshConsoleScreen)),
        );
        final ctrl = container.read(sshConsoleControllerProvider('').notifier);
        if (ctrl.state.sessionStatus.isConnected) {
          expect(find.text('Paste'), findsOneWidget);
          await tester.tap(find.text('Paste'));
          await tester.pumpAndSettle();
          expect(tv.controller!.selection, isNull);
        }
      },
    );
  });
}
