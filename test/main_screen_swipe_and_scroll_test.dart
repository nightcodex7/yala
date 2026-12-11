// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/modules/wireless_management/screens/wireless_management_screen.dart';
import 'package:yet_another_luci_app/screens/clients_screen.dart';
import 'package:yet_another_luci_app/screens/dashboard_screen.dart';
import 'package:yet_another_luci_app/screens/interfaces_screen.dart';
import 'package:yet_another_luci_app/screens/main_screen.dart';
import 'package:yet_another_luci_app/screens/more_screen.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/widgets/luci_toast.dart';
import 'package:yet_another_luci_app/widgets/strict_directional_page_swipe.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final appState = AppState.instance;
    await appState.initializationFuture;
    await appState.setReviewerMode(true);
    appState.markReviewerNoticeShown();
  });

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    LuciToastManager.dismissAll();
    final appState = AppState.instance;
    await appState.setReviewerMode(true);
    appState.markReviewerNoticeShown();
  });

  tearDown(() {
    AppState.instance.cancelThroughputTimer();
    LuciToastManager.dismissAll();
  });

  Widget wrap(Widget home) {
    return ProviderScope(
      child: MaterialApp(
        scrollBehavior: const LuciScrollBehavior(),
        theme: LuciTheme.buildLightTheme(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: home,
      ),
    );
  }

  Future<void> drainMainScreenTimers(WidgetTester tester) async {
    AppState.instance.cancelThroughputTimer();
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 350));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    await tester.pump(const Duration(milliseconds: 350));
  }

  testWidgets(
    'MainScreen supports swiping right and left across all 5 tabs matching bottom nav bar order',
    (tester) async {
      tester.view.physicalSize = const Size(480, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(wrap(const MainScreen(initialTab: 0)));
      await tester.pumpAndSettle();

      // Starts on center Dashboard tab (visual order: Interfaces | Clients | Dashboard | Wireless | More)
      expect(find.byType(DashboardScreen), findsOneWidget);
      final pageViewFinder = find.byType(PageView);
      expect(pageViewFinder, findsOneWidget);

      // Swipe right -> switches to Clients
      await tester.fling(pageViewFinder, const Offset(300, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.byType(ClientsScreen), findsOneWidget);

      // Swipe right -> switches to Interfaces
      await tester.fling(pageViewFinder, const Offset(300, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.byType(InterfacesScreen), findsOneWidget);

      // Swipe left -> switches back to Clients
      await tester.fling(pageViewFinder, const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.byType(ClientsScreen), findsOneWidget);

      // Swipe left -> switches back to Dashboard
      await tester.fling(pageViewFinder, const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.byType(DashboardScreen), findsOneWidget);

      // Swipe left -> switches to Wireless
      await tester.fling(pageViewFinder, const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.byType(WirelessManagementScreen), findsOneWidget);

      // Swipe left -> switches to More
      await tester.fling(pageViewFinder, const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.byType(MoreScreen), findsOneWidget);

      await drainMainScreenTimers(tester);
    },
  );

  testWidgets(
    'MainScreen animates smoothly on tab tap rather than jumping instantaneously',
    (tester) async {
      tester.view.physicalSize = const Size(480, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(wrap(const MainScreen(initialTab: 0)));
      await tester.pumpAndSettle();

      final controller = tester
          .widget<PageView>(find.byType(PageView))
          .controller!;
      expect(controller.page, equals(2.0));

      // Tap Wireless (page index 3): after 100ms (mid 220ms animation), page is actively animating
      await tester.tap(find.text('Wireless'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final midPage = controller.page!;
      expect(midPage, greaterThan(2.0));
      expect(midPage, lessThan(3.0));

      await tester.pumpAndSettle();
      expect(controller.page, equals(3.0));
      expect(find.byType(WirelessManagementScreen), findsOneWidget);

      await drainMainScreenTimers(tester);
    },
  );

  testWidgets(
    'LuciScrollBehavior enforces constrained elastic overscroll with spring-back and native transitions on Android and iOS',
    (tester) async {
      for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);
        debugDefaultTargetPlatformOverride = platform;
        try {
          late ScrollPhysics resolvedPhysics;
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey(platform),
              scrollBehavior: const LuciScrollBehavior(),
              theme: LuciTheme.buildLightTheme(),
              home: Builder(
                builder: (context) {
                  resolvedPhysics = const LuciScrollBehavior().getScrollPhysics(
                    context,
                  );
                  return Scaffold(
                    body: ListView.builder(
                      controller: scrollCtrl,
                      itemCount: 30,
                      itemBuilder: (_, i) =>
                          SizedBox(height: 80, child: Text('Row $i')),
                    ),
                  );
                },
              ),
            ),
          );

          expect(resolvedPhysics, isA<ClampingScrollPhysics>());
          expect(resolvedPhysics.parent, isA<AlwaysScrollableScrollPhysics>());
          expect(find.byType(StretchingOverscrollIndicator), findsOneWidget);

          // 1 & 3 & 5. Top overscroll stays anchored (offset == 0.0), grows with
          // diminishing resistance, and stays tightly constrained.
          final topGesture = await tester.startGesture(const Offset(200, 300));
          await topGesture.moveBy(const Offset(0, 80));
          await tester.pump();
          final s1 = tester
              .widget<StretchEffect>(find.byType(StretchEffect))
              .stretchStrength;
          expect(scrollCtrl.offset, 0.0);
          expect(s1, greaterThan(0.0));

          await topGesture.moveBy(const Offset(0, 80));
          await tester.pump();
          final s2 = tester
              .widget<StretchEffect>(find.byType(StretchEffect))
              .stretchStrength;

          await topGesture.moveBy(const Offset(0, 80));
          await tester.pump();
          final s3 = tester
              .widget<StretchEffect>(find.byType(StretchEffect))
              .stretchStrength;

          expect(scrollCtrl.offset, 0.0);
          expect(s2, greaterThan(s1));
          expect(s3, greaterThan(s2));
          // Increasing resistance: equal increments produce smaller stretch gains.
          expect(s2 - s1, lessThan(s1));
          expect(s3 - s2, lessThan(s2 - s1));
          expect(s3, lessThanOrEqualTo(0.035));

          // 4. Spring-back smoothly returns stretchStrength back to 0 on release.
          await topGesture.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));
          final midSpring = tester
              .widget<StretchEffect>(find.byType(StretchEffect))
              .stretchStrength;
          expect(midSpring, lessThan(s3));
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<StretchEffect>(find.byType(StretchEffect))
                .stretchStrength,
            closeTo(0.0, 0.0001),
          );

          // 2. Bottom overscroll stays anchored at maxScrollExtent and stretches upward (< 0).
          scrollCtrl.jumpTo(scrollCtrl.position.maxScrollExtent);
          await tester.pump();
          final bottomGesture = await tester.startGesture(
            const Offset(200, 300),
          );
          await bottomGesture.moveBy(const Offset(0, -120));
          await tester.pump();
          final bottomStretch = tester
              .widget<StretchEffect>(find.byType(StretchEffect))
              .stretchStrength;
          expect(scrollCtrl.offset, scrollCtrl.position.maxScrollExtent);
          expect(bottomStretch, lessThan(0.0));
          await bottomGesture.up();
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<StretchEffect>(find.byType(StretchEffect))
                .stretchStrength,
            closeTo(0.0, 0.0001),
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      }

      final themeBuilders =
          LuciTheme.buildLightTheme().pageTransitionsTheme.builders;
      expect(
        themeBuilders[TargetPlatform.android],
        isA<PredictiveBackPageTransitionsBuilder>(),
      );
      expect(
        themeBuilders[TargetPlatform.iOS],
        isA<CupertinoPageTransitionsBuilder>(),
      );
      expect(
        themeBuilders[TargetPlatform.linux],
        isA<FadeForwardsPageTransitionsBuilder>(),
      );
    },
  );

  group('Strict directional gesture recognition', () {
    Widget buildHarness({
      required PageController pageController,
      required ScrollController verticalController,
    }) {
      return MaterialApp(
        scrollBehavior: const LuciScrollBehavior(),
        theme: LuciTheme.buildLightTheme(),
        home: Scaffold(
          body: StrictDirectionalPageSwipe(
            controller: pageController,
            builder: (context, physics) => PageView(
              controller: pageController,
              pageSnapping: false,
              physics: physics,
              children: [
                const Center(child: Text('Left Page')),
                ListView.builder(
                  controller: verticalController,
                  itemCount: 40,
                  itemBuilder: (_, i) =>
                      SizedBox(height: 80, child: Text('Row $i')),
                ),
                const Center(child: Text('Right Page')),
              ],
            ),
          ),
        ),
      );
    }

    testWidgets(
      'vertical scroll takes priority and locks against mid-gesture horizontal drift',
      (tester) async {
        tester.view.physicalSize = const Size(480, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final pageCtrl = PageController(initialPage: 1);
        final vertCtrl = ScrollController();
        addTearDown(pageCtrl.dispose);
        addTearDown(vertCtrl.dispose);

        await tester.pumpWidget(
          buildHarness(pageController: pageCtrl, verticalController: vertCtrl),
        );

        // Start vertically (with small horizontal wobble) -> then drift far
        // horizontally mid-gesture; must stay strictly locked to vertical.
        final gesture = await tester.startGesture(const Offset(240, 480));
        await gesture.moveBy(const Offset(-4, -14));
        await tester.pump();
        await gesture.moveBy(const Offset(-8, -24));
        await tester.pump();
        for (int i = 0; i < 6; i++) {
          await gesture.moveBy(const Offset(-30, -10));
          await tester.pump(const Duration(milliseconds: 16));
        }

        expect(pageCtrl.page, equals(1.0));
        expect(vertCtrl.offset, greaterThan(0.0));

        await gesture.up();
        await tester.pumpAndSettle();
        expect(pageCtrl.page, equals(1.0));
      },
    );

    testWidgets('ambiguous diagonal swipe does not trigger tab switching', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(480, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final pageCtrl = PageController(initialPage: 1);
      final vertCtrl = ScrollController();
      addTearDown(pageCtrl.dispose);
      addTearDown(vertCtrl.dispose);

      await tester.pumpWidget(
        buildHarness(pageController: pageCtrl, verticalController: vertCtrl),
      );

      // ~39 deg diagonal gesture
      final gesture = await tester.startGesture(const Offset(360, 480));
      for (int i = 0; i < 10; i++) {
        await gesture.moveBy(const Offset(-16, -13));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(pageCtrl.page, equals(1.0));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(pageCtrl.page, equals(1.0));
    });

    testWidgets(
      'horizontal lock stays locked despite subsequent vertical wobble and respects displacement threshold',
      (tester) async {
        tester.view.physicalSize = const Size(480, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final pageCtrl = PageController(initialPage: 1);
        final vertCtrl = ScrollController();
        addTearDown(pageCtrl.dispose);
        addTearDown(vertCtrl.dispose);

        await tester.pumpWidget(
          buildHarness(pageController: pageCtrl, verticalController: vertCtrl),
        );

        // 1. Sub-threshold horizontal slow drag (28dp slop + 62dp < 35% of 480dp)
        // must snap back cleanly to page 1.
        final shortDrag = await tester.startGesture(const Offset(360, 480));
        for (int i = 0; i < 9; i++) {
          await shortDrag.moveBy(const Offset(-10, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(pageCtrl.page!, greaterThan(1.0));
        await shortDrag.up();
        await tester.pumpAndSettle();
        expect(pageCtrl.page, equals(1.0));

        // 2. Short high-velocity horizontal flick (< 12% page displacement) must
        // not accidentally switch tabs.
        await tester.fling(find.byType(PageView), const Offset(-50, 0), 700);
        await tester.pumpAndSettle();
        expect(pageCtrl.page, equals(1.0));

        // 3. Clearly dominant horizontal swipe locks horizontal against later
        // vertical drift and completes tab switch without scrolling the list.
        final swipe = await tester.startGesture(const Offset(400, 480));
        for (int i = 0; i < 4; i++) {
          await swipe.moveBy(const Offset(-12, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        // Now drag far diagonally/downward while keeping horizontal displacement
        // past threshold -> vertical list must remain untouched at 0.0.
        for (int i = 0; i < 8; i++) {
          await swipe.moveBy(const Offset(-25, -18));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(vertCtrl.offset, equals(0.0));
        await swipe.up();
        await tester.pumpAndSettle();
        expect(pageCtrl.page, equals(2.0));
      },
    );

    testWidgets(
      'MainScreen ignores diagonal swipe and keeps Dashboard active on vertical-dominant movement',
      (tester) async {
        tester.view.physicalSize = const Size(480, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(wrap(const MainScreen(initialTab: 0)));
        await tester.pumpAndSettle();
        expect(find.byType(DashboardScreen), findsOneWidget);

        // Diagonal swipe must not switch off Dashboard
        final diag = await tester.startGesture(const Offset(360, 480));
        for (int i = 0; i < 10; i++) {
          await diag.moveBy(const Offset(-14, -14));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await diag.up();
        await tester.pumpAndSettle();
        expect(find.byType(DashboardScreen), findsOneWidget);

        // Clear dominant horizontal swipe switches to Wireless
        await tester.fling(find.byType(PageView), const Offset(-260, 0), 900);
        await tester.pumpAndSettle();
        expect(find.byType(WirelessManagementScreen), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
