// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/models/dashboard_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/bandwidth_monitor/controllers/bandwidth_monitor_controller.dart';
import 'package:yet_another_luci_app/modules/bandwidth_monitor/screens/bandwidth_monitor_screen.dart';
import 'package:yet_another_luci_app/screens/dashboard_screen.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/mock_auth_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';

double _contrastRatio(Color fg, Color bg) {
  final l1 = fg.computeLuminance();
  final l2 = bg.computeLuminance();
  final lighter = l1 > l2 ? l1 : l2;
  final darker = l1 > l2 ? l2 : l1;
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState appState;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'hint_dismissed_rpc_missing_warning': true,
    });

    appState = AppState.instance;
    final testRouter = model.Router(
      id: 'test_router_bandwidth_shortcut',
      ipAddress: '192.168.1.1',
      username: 'root',
      password: 'password',
      useHttps: false,
    );
    await appState.routerService?.addRouter(testRouter);
    await appState.routerService?.selectRouter(testRouter.id);
    appState.setDashboardPreferencesForTesting(DashboardPreferences());
    appState.setDashboardDataForTesting({
      'sysInfo': {
        'uptime': 3600,
        'memory': {'total': 256000000, 'free': 128000000, 'buffered': 10000000},
        'load': [0.15, 0.20, 0.25],
      },
      'boardInfo': {
        'hostname': 'OpenWrt-Router',
        'model': 'Test Hardware',
        'release': {'version': '23.05.2'},
      },
      'wireless': <String, dynamic>{},
      'clients': <Map<String, dynamic>>[],
    });
  });

  Widget buildDashboardApp({
    required Size size,
    double textScale = 1.0,
    bool disableAnimations = false,
    ThemeData? theme,
  }) {
    final mockApi = MockApiService();
    return ProviderScope(
      overrides: [
        appStateProvider.overrideWith((ref) => appState),
        bandwidthMonitorProvider.overrideWith((ref) {
          return BandwidthMonitorController(
            ref,
            apiService: mockApi,
            autoStart: false,
          );
        }),
      ],
      child: MaterialApp(
        theme: theme ?? LuciTheme.buildLightTheme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
            disableAnimations: disableAnimations,
          ),
          child: const DashboardScreen(),
        ),
      ),
    );
  }

  testWidgets(
    'Portrait layout renders Bandwidth Monitor M3 button >=48dp without overflow or truncation across text scales',
    (WidgetTester tester) async {
      const portraitSize = Size(360, 640);
      tester.view.physicalSize = portraitSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final SemanticsHandle semantics = tester.ensureSemantics();
      try {
        for (final scale in [1.0, 1.35, 1.6, 2.0, 2.5]) {
          await tester.pumpWidget(
            buildDashboardApp(size: portraitSize, textScale: scale),
          );
          await tester.pumpAndSettle();

          final shortcutFinder = find.byKey(
            const Key('dashboard_bandwidth_monitor_shortcut'),
          );
          expect(shortcutFinder, findsOneWidget);
          expect(
            find.byKey(const Key('dashboard_realtime_traffic_tap_header')),
            findsNothing,
          );

          final size = tester.getSize(shortcutFinder);
          expect(
            size.width,
            greaterThanOrEqualTo(48.0),
            reason: 'Tap target width below 48dp at scale $scale',
          );
          expect(
            size.height,
            greaterThanOrEqualTo(48.0),
            reason: 'Tap target height below 48dp at scale $scale',
          );

          expect(
            tester.getSemantics(shortcutFinder),
            isSemantics(
              isButton: true,
              hasTapAction: true,
              label: 'Bandwidth Monitor',
            ),
          );

          // Chart area remains non-compressed even when text scales to 2.5x.
          final switcherFinder = find.descendant(
            of: find.byType(Card),
            matching: find.byType(AnimatedSwitcher),
          );
          expect(switcherFinder, findsOneWidget);
          expect(
            tester.getSize(switcherFinder).height,
            greaterThanOrEqualTo(132.0),
            reason: 'Chart viewport squeezed at scale $scale',
          );

          expect(tester.takeException(), isNull);
        }

        // Navigation check at portrait <600dp width (540x800 fits BandwidthMonitorScreen header under Ahem).
        const navSize = Size(540, 800);
        tester.view.physicalSize = navSize;
        await tester.pumpWidget(buildDashboardApp(size: navSize));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(
          find.byKey(const Key('dashboard_bandwidth_monitor_shortcut')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(BandwidthMonitorScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'Wide layout renders section heading and single Bandwidth Monitor M3 button inside traffic card',
    (WidgetTester tester) async {
      const wideSize = Size(800, 600);
      tester.view.physicalSize = wideSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final SemanticsHandle semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(buildDashboardApp(size: wideSize));
        await tester.pumpAndSettle();

        final shortcutFinder = find.byKey(
          const Key('dashboard_bandwidth_monitor_shortcut'),
        );
        expect(shortcutFinder, findsOneWidget);
        expect(
          find.byKey(const Key('dashboard_realtime_traffic_tap_header')),
          findsNothing,
        );
        expect(find.text('Real-time Network Traffic'), findsOneWidget);
        expect(
          tester.getSemantics(find.text('Real-time Network Traffic')),
          isSemantics(isHeader: true, label: 'Real-time Network Traffic'),
        );
        expect(
          tester.getSize(shortcutFinder).height,
          greaterThanOrEqualTo(48.0),
        );
        expect(tester.takeException(), isNull);

        await tester.tap(shortcutFinder);
        await tester.pumpAndSettle();

        expect(find.byType(BandwidthMonitorScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'All 4 themes preserve accessible RX/TX contrast, focusColor visibility, and zero exceptions',
    (WidgetTester tester) async {
      const portraitSize = Size(360, 640);
      tester.view.physicalSize = portraitSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final themes = [
        LuciTheme.buildLightTheme(palette: AppThemePalette.amber),
        LuciTheme.buildDarkTheme(palette: AppThemePalette.amber),
        LuciTheme.buildLightTheme(palette: AppThemePalette.dynamicTheme),
        LuciTheme.buildDarkTheme(palette: AppThemePalette.dynamicTheme),
      ];

      for (final theme in themes) {
        expect(theme.focusColor.a, greaterThan(0.0));

        await tester.pumpWidget(
          buildDashboardApp(size: portraitSize, theme: theme),
        );
        await tester.pumpAndSettle();

        final ctx = tester.element(
          find.byKey(const Key('dashboard_bandwidth_monitor_shortcut')),
        );
        final cardBg = theme.cardTheme.color ?? theme.colorScheme.surface;
        final rx = LuciColors.accessibleRx(ctx);
        final tx = LuciColors.accessibleTx(ctx);

        expect(_contrastRatio(rx, cardBg), greaterThanOrEqualTo(4.5));
        expect(_contrastRatio(tx, cardBg), greaterThanOrEqualTo(4.5));
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'Speed indicators, LineChart semantics, keyboard activation, reduced motion, and textContrastGuideline pass',
    (WidgetTester tester) async {
      const wideSize = Size(800, 600);
      tester.view.physicalSize = wideSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      appState.setApiServiceForTesting(MockApiService());
      appState.setAuthServiceForTesting(MockAuthService());
      appState.setDashboardTabActive(true);
      await tester.runAsync(() async {
        appState.startThroughputTimer();
        for (var i = 0; i < 40 && appState.rxHistory.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        appState.pauseThroughputTimer();
      });

      final SemanticsHandle semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          buildDashboardApp(
            size: wideSize,
            disableAnimations: true,
            theme: LuciTheme.buildLightTheme(),
          ),
        );
        await tester.pumpAndSettle();

        // Reduced motion propagates Duration.zero to AnimatedSwitcher.
        final switcher = tester.widget<AnimatedSwitcher>(
          find.byType(AnimatedSwitcher),
        );
        expect(switcher.duration, equals(Duration.zero));

        // Speed readouts expose Download/Upload semantic meaning.
        expect(
          find.bySemanticsLabel(RegExp(r'^Download:\s')),
          findsAtLeastNWidgets(1),
        );
        expect(
          find.bySemanticsLabel(RegExp(r'^Upload:\s')),
          findsAtLeastNWidgets(1),
        );

        // LineChart renders with accessible summary semantics.
        expect(find.byType(LineChart), findsOneWidget);
        expect(
          tester.getSemantics(find.byType(LineChart)),
          isSemantics(label: 'Real-time Network Traffic'),
        );

        // WCAG text contrast across DashboardScreen & accessible semantics on the M3 shortcut.
        await expectLater(tester, meetsGuideline(textContrastGuideline));

        // Verify keyboard Enter activates the focused Bandwidth Monitor button.
        final shortcutFinder = find.byKey(
          const Key('dashboard_bandwidth_monitor_shortcut'),
        );
        expect(
          tester.getSemantics(shortcutFinder),
          isSemantics(
            isButton: true,
            hasTapAction: true,
            isFocusable: true,
            isEnabled: true,
            label: 'Bandwidth Monitor',
          ),
        );
        final gestureElement = tester.element(
          find.descendant(
            of: shortcutFinder,
            matching: find.byType(GestureDetector),
          ),
        );
        final focusNode = Focus.of(gestureElement, scopeOk: false);
        focusNode.requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(find.byType(BandwidthMonitorScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
        appState.cancelThroughputTimer();
        appState.setDashboardTabActive(false);
      }
    },
  );

  testWidgets(
    'Isolated M3 Bandwidth Monitor button satisfies androidTapTargetGuideline and iOSTapTargetGuideline across all 4 themes',
    (WidgetTester tester) async {
      final themes = [
        LuciTheme.buildLightTheme(palette: AppThemePalette.amber),
        LuciTheme.buildDarkTheme(palette: AppThemePalette.amber),
        LuciTheme.buildLightTheme(palette: AppThemePalette.dynamicTheme),
        LuciTheme.buildDarkTheme(palette: AppThemePalette.dynamicTheme),
      ];

      final SemanticsHandle semantics = tester.ensureSemantics();
      try {
        for (final theme in themes) {
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                theme: theme,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Scaffold(
                  body: Center(
                    child: FilledButton.tonal(
                      onPressed: () {},
                      style: FilledButton.styleFrom(
                        backgroundColor: theme.colorScheme.secondaryContainer,
                        foregroundColor: theme.colorScheme.onSecondaryContainer,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        minimumSize: const Size(48, 34),
                        tapTargetSize: MaterialTapTargetSize.padded,
                        visualDensity: VisualDensity.standard,
                        shape: const StadiumBorder(),
                        textStyle: theme.textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ExcludeSemantics(
                            child: Icon(Icons.speed_rounded, size: 16),
                          ),
                          SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              'Bandwidth Monitor',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          SizedBox(width: 2),
                          ExcludeSemantics(
                            child: Icon(Icons.chevron_right_rounded, size: 16),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
        }
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'Skeleton loading state renders Bandwidth Monitor button cleanly in portrait and wide modes',
    (WidgetTester tester) async {
      appState.setDashboardDataForTesting(null);
      appState.setIsDashboardLoadingForTesting(true);
      addTearDown(() => appState.setIsDashboardLoadingForTesting(false));

      for (final size in [const Size(360, 640), const Size(800, 600)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(buildDashboardApp(size: size));
        await tester.pump();

        expect(
          find.byKey(const Key('dashboard_bandwidth_monitor_shortcut')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
    },
  );
}
