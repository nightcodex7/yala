// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoActivityIndicator;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/widgets/luci_refresh_components.dart';

void main() {
  Widget buildTestApp({
    required Widget child,
    TargetPlatform platform = TargetPlatform.android,
  }) {
    return MaterialApp(
      scrollBehavior: const LuciScrollBehavior(),
      theme: ThemeData(platform: platform),
      home: Scaffold(body: child),
    );
  }

  testWidgets(
    'triggers refresh once on deliberate downward pull while preserving elastic stretch',
    (tester) async {
      int refreshCount = 0;
      final completer = Completer<void>();

      await tester.pumpWidget(
        buildTestApp(
          child: LuciPullToRefresh(
            onRefresh: () {
              refreshCount++;
              return completer.future;
            },
            child: ListView.builder(
              itemCount: 30,
              itemBuilder: (context, index) =>
                  SizedBox(height: 60, child: Text('Item $index')),
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(const Offset(200, 120));
      // 180dp downward drag well past 132dp arm threshold.
      for (int i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(0, 30));
        await tester.pump(const Duration(milliseconds: 16));
      }

      // Indicator should be visible before release (Material on Android),
      // and constrained top stretch remains active.
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);
      expect(
        tester
            .widget<StretchEffect>(find.byType(StretchEffect))
            .stretchStrength,
        greaterThan(0.0),
      );
      expect(refreshCount, 0);

      // Release finger -> commits refresh on release.
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      expect(refreshCount, 1);

      // Complete async refresh and settle dismiss animation.
      completer.complete();
      await tester.pumpAndSettle();
      expect(find.byType(RefreshProgressIndicator), findsNothing);
    },
  );

  testWidgets('renders CupertinoActivityIndicator when platform is iOS', (
    tester,
  ) async {
    int refreshCount = 0;

    await tester.pumpWidget(
      buildTestApp(
        platform: TargetPlatform.iOS,
        child: LuciPullToRefresh(
          onRefresh: () async {
            refreshCount++;
          },
          child: ListView.builder(
            itemCount: 20,
            itemBuilder: (context, index) =>
                SizedBox(height: 50, child: Text('Item $index')),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(const Offset(200, 120));
    for (int i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(0, 30));
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(find.byType(CupertinoActivityIndicator), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(refreshCount, 1);
  });

  testWidgets(
    'ignores accidental small downward pulls and stays hidden inside deadzone',
    (tester) async {
      int refreshCount = 0;

      await tester.pumpWidget(
        buildTestApp(
          child: LuciPullToRefresh(
            onRefresh: () async => refreshCount++,
            child: ListView.builder(
              itemCount: 30,
              itemBuilder: (context, index) =>
                  SizedBox(height: 60, child: Text('Item $index')),
            ),
          ),
        ),
      );

      // Micro drag inside 20dp deadzone -> indicator never appears.
      final microGesture = await tester.startGesture(const Offset(200, 120));
      await microGesture.moveBy(const Offset(0, 14));
      await tester.pump();
      expect(find.byType(RefreshProgressIndicator), findsNothing);
      await microGesture.up();
      await tester.pumpAndSettle();
      expect(refreshCount, 0);

      // Moderate short pull (85dp < 132dp threshold) -> shows feedback while
      // pulling but must NOT trigger accidental refresh on release.
      final shortGesture = await tester.startGesture(const Offset(200, 120));
      for (int i = 0; i < 5; i++) {
        await shortGesture.moveBy(const Offset(0, 17));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);

      await shortGesture.up();
      await tester.pumpAndSettle();
      expect(refreshCount, 0);
      expect(find.byType(RefreshProgressIndicator), findsNothing);
    },
  );

  testWidgets(
    'retreating upward before release un-arms and cancels without refreshing',
    (tester) async {
      int refreshCount = 0;

      await tester.pumpWidget(
        buildTestApp(
          child: LuciPullToRefresh(
            onRefresh: () async => refreshCount++,
            child: ListView.builder(
              itemCount: 30,
              itemBuilder: (context, index) =>
                  SizedBox(height: 60, child: Text('Item $index')),
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(const Offset(200, 120));
      // Pull past trigger threshold (160dp > 132dp).
      for (int i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(0, 20));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);

      // Slide finger back UP by 80dp (net ~80dp < 112dp unarm floor).
      for (int i = 0; i < 4; i++) {
        await gesture.moveBy(const Offset(0, -20));
        await tester.pump(const Duration(milliseconds: 16));
      }

      // Releasing after sliding back up must cancel cleanly.
      await gesture.up();
      await tester.pumpAndSettle();
      expect(refreshCount, 0);
    },
  );

  testWidgets(
    'retreating upward on a non-overflowing list un-arms and cancels cleanly',
    (tester) async {
      int refreshCount = 0;

      await tester.pumpWidget(
        buildTestApp(
          child: LuciPullToRefresh(
            onRefresh: () async => refreshCount++,
            child: ListView(
              children: const [
                SizedBox(height: 100, child: Text('Short item')),
              ],
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(const Offset(200, 120));
      for (int i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(0, 20));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);

      // Slide finger back UP by 80dp on a list with maxScrollExtent == 0.0.
      for (int i = 0; i < 4; i++) {
        await gesture.moveBy(const Offset(0, -20));
        await tester.pump(const Duration(milliseconds: 16));
      }

      await gesture.up();
      await tester.pumpAndSettle();
      expect(refreshCount, 0);
    },
  );

  testWidgets(
    'scrolling back to top from scrolled offset does not trigger refresh',
    (tester) async {
      int refreshCount = 0;
      final controller = ScrollController(initialScrollOffset: 180);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        buildTestApp(
          child: LuciPullToRefresh(
            onRefresh: () async => refreshCount++,
            child: ListView.builder(
              controller: controller,
              itemCount: 40,
              itemBuilder: (context, index) =>
                  SizedBox(height: 60, child: Text('Item $index')),
            ),
          ),
        ),
      );

      // Drag downward to scroll back to top and overshoot well past 0.
      await tester.drag(find.byType(ListView), const Offset(0, 420));
      await tester.pumpAndSettle();

      expect(refreshCount, 0);
    },
  );

  testWidgets(
    'fast downward flick below threshold does not arm via ballistic coasting',
    (tester) async {
      int refreshCount = 0;

      await tester.pumpWidget(
        buildTestApp(
          child: LuciPullToRefresh(
            onRefresh: () async => refreshCount++,
            child: ListView.builder(
              itemCount: 30,
              itemBuilder: (context, index) =>
                  SizedBox(height: 60, child: Text('Item $index')),
            ),
          ),
        ),
      );

      await tester.fling(find.byType(ListView), const Offset(0, 75), 1800);
      await tester.pumpAndSettle();

      expect(refreshCount, 0);
    },
  );

  testWidgets(
    'diagonal swipe inside PageView does not accidentally trigger refresh',
    (tester) async {
      int refreshCount = 0;
      final pageController = PageController();
      addTearDown(pageController.dispose);

      await tester.pumpWidget(
        buildTestApp(
          child: PageView(
            controller: pageController,
            children: [
              LuciPullToRefresh(
                onRefresh: () async => refreshCount++,
                child: ListView.builder(
                  itemCount: 25,
                  itemBuilder: (context, index) =>
                      SizedBox(height: 60, child: Text('Row $index')),
                ),
              ),
              const Center(child: Text('Tab 2')),
            ],
          ),
        ),
      );

      // Swipe that starts with a vertical slant but has strong horizontal drift.
      final gesture = await tester.startGesture(const Offset(300, 120));
      await gesture.moveBy(const Offset(-8, 22));
      await tester.pump(const Duration(milliseconds: 16));
      for (int i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(-28, 25));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();

      expect(refreshCount, 0);
    },
  );

  testWidgets('ignores duplicate pull attempts while refresh is in-flight', (
    tester,
  ) async {
    int refreshCount = 0;
    final completer = Completer<void>();

    await tester.pumpWidget(
      buildTestApp(
        child: LuciPullToRefresh(
          onRefresh: () {
            refreshCount++;
            return completer.future;
          },
          child: ListView.builder(
            itemCount: 25,
            itemBuilder: (context, index) =>
                SizedBox(height: 60, child: Text('Item $index')),
          ),
        ),
      ),
    );

    await tester.drag(find.byType(ListView), const Offset(0, 220));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(refreshCount, 1);

    // Second deliberate pull while first refresh has not completed yet.
    await tester.drag(find.byType(ListView), const Offset(0, 220));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));
    expect(refreshCount, 1);

    completer.complete();
    await tester.pumpAndSettle();
  });

  testWidgets(
    'works cleanly with NestedScrollView body pull and LuciListPullToRefresh empty state',
    (tester) async {
      int nestedRefreshCount = 0;
      int emptyRefreshCount = 0;

      await tester.pumpWidget(
        buildTestApp(
          child: DefaultTabController(
            length: 1,
            child: LuciPullToRefresh(
              onRefresh: () async => nestedRefreshCount++,
              notificationPredicate: (n) => n.depth == 2,
              child: NestedScrollView(
                headerSliverBuilder: (context, _) => [
                  const SliverToBoxAdapter(
                    child: SizedBox(height: 100, child: Text('Header')),
                  ),
                ],
                body: TabBarView(
                  children: [
                    CustomScrollView(
                      slivers: [
                        SliverList.builder(
                          itemCount: 20,
                          itemBuilder: (_, i) =>
                              SizedBox(height: 60, child: Text('Inner $i')),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      await tester.drag(find.text('Inner 1'), const Offset(0, 220));
      await tester.pumpAndSettle();
      expect(nestedRefreshCount, 1);

      await tester.pumpWidget(
        buildTestApp(
          child: LuciListPullToRefresh(
            onRefresh: () async => emptyRefreshCount++,
            itemCount: 0,
            itemBuilder: (_, _) => const SizedBox.shrink(),
          ),
        ),
      );

      await tester.drag(find.text('No items to display'), const Offset(0, 220));
      await tester.pumpAndSettle();
      expect(emptyRefreshCount, 1);
    },
  );

  testWidgets(
    'progressively lowers indicator smoothly past displacement during pull and settles at displacement on release',
    (tester) async {
      final completer = Completer<void>();

      await tester.pumpWidget(
        buildTestApp(
          child: LuciPullToRefresh(
            displacement: 40.0,
            onRefresh: () => completer.future,
            child: ListView.builder(
              itemCount: 30,
              itemBuilder: (context, index) =>
                  SizedBox(height: 60, child: Text('Row $index')),
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(const Offset(200, 120));

      Future<double> pullAndMeasure(double deltaY) async {
        await gesture.moveBy(Offset(0, deltaY));
        await tester.pump(const Duration(milliseconds: 16));
        return tester.getTopLeft(find.byType(RefreshProgressIndicator)).dy;
      }

      // Cross 20dp deadzone -> enters at shallow peek depth.
      final yAt60 = await pullAndMeasure(60);
      final yAt100 = await pullAndMeasure(40);
      final yAt150 = await pullAndMeasure(50);
      final yAt220 = await pullAndMeasure(70);

      // Must continuously travel downward with the user's finger instead of
      // stalling near the top edge, and reach cleanly past 40dp displacement.
      expect(yAt100, greaterThan(yAt60));
      expect(yAt150, greaterThan(yAt100));
      expect(yAt220, greaterThan(yAt150));
      expect(yAt150, greaterThan(50.0));

      // Release -> settles back to ~40dp displacement while spinning.
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      final settledY = tester
          .getTopLeft(find.byType(RefreshProgressIndicator))
          .dy;
      expect(settledY, closeTo(40.0, 2.0));

      completer.complete();
      await tester.pumpAndSettle();
      expect(find.byType(RefreshProgressIndicator), findsNothing);
    },
  );

  testWidgets(
    'swiping upward after pulling down smoothly retracts indicator back to top edge instead of vanishing instantly',
    (tester) async {
      int refreshCount = 0;

      await tester.pumpWidget(
        buildTestApp(
          child: LuciPullToRefresh(
            displacement: 40.0,
            onRefresh: () async => refreshCount++,
            child: ListView.builder(
              itemCount: 30,
              itemBuilder: (context, index) =>
                  SizedBox(height: 60, child: Text('Row $index')),
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(const Offset(200, 120));
      // Pull down 160dp -> indicator descends cleanly past 50dp.
      for (int i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(0, 20));
        await tester.pump(const Duration(milliseconds: 16));
      }
      final double peakY = tester
          .getTopLeft(find.byType(RefreshProgressIndicator))
          .dy;
      expect(peakY, greaterThan(50.0));

      // Swipe UP while finger is still down -> ListView scrolls off top edge;
      // indicator MUST stay visible mid-retract and move steadily upward.
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);
      final double midRetractY = tester
          .getTopLeft(find.byType(RefreshProgressIndicator))
          .dy;
      expect(midRetractY, lessThan(peakY));

      await tester.pump(const Duration(milliseconds: 64));
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);
      final double lateRetractY = tester
          .getTopLeft(find.byType(RefreshProgressIndicator))
          .dy;
      expect(lateRetractY, lessThan(midRetractY));

      await gesture.up();
      await tester.pumpAndSettle();
      expect(refreshCount, 0);
      expect(find.byType(RefreshProgressIndicator), findsNothing);
    },
  );
}
