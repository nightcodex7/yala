// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/config/app_config.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/main.dart';
import 'package:yet_another_luci_app/screens/settings_screen.dart';
import 'package:yet_another_luci_app/services/update_checker_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';

class _TrackingHttpClient extends http.BaseClient {
  final http.Client _inner;
  int closeCount = 0;

  _TrackingHttpClient(this._inner);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _inner.send(request);

  @override
  void close() {
    closeCount++;
    _inner.close();
  }
}

class _SpyNavigatorObserver extends NavigatorObserver {
  final List<Route<dynamic>> pushedRoutes = [];
  final List<Route<dynamic>> removedRoutes = [];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushedRoutes.add(route);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    removedRoutes.add(route);
  }
}

class _ThrowingPushNavigator extends Navigator {
  const _ThrowingPushNavigator({super.key, super.onGenerateRoute});

  @override
  NavigatorState createState() => _ThrowingPushNavigatorState();
}

class _ThrowingPushNavigatorState extends NavigatorState {
  bool throwSync = false;
  bool failAsync = false;
  int _pushCount = 0;

  @override
  Future<T?> push<T extends Object?>(Route<T> route) {
    _pushCount++;
    // First push after init is loadingRoute; fail only the second (outcome) push.
    if (_pushCount >= 2) {
      if (throwSync) {
        throw StateError('Simulated synchronous Navigator.push failure');
      }
      if (failAsync) {
        return Future<T?>.error(
          StateError('Simulated async Navigator.push failure'),
        );
      }
    }
    return super.push(route);
  }
}

class _ManualPopDialogRoute extends DialogRoute<void> {
  final Completer<void> customPopCompleter = Completer<void>();

  _ManualPopDialogRoute({required super.context, required super.builder});

  @override
  Future<void> get popped => customPopCompleter.future;
}

Widget _wrapWithMaterialApp(Widget child, {NavigatorObserver? observer}) {
  return MaterialApp(
    navigatorObservers: [?observer],
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: AppLocalizations.supportedLocales,
    home: child,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    AppConfig.debugIsFdroidBuild = false;
    AppConfig.debugIsIpaBuild = false;
    UpdateCheckerService.resetForTesting();
    PackageInfo.setMockInitialValues(
      appName: 'Yet Another LuCI App',
      packageName: AppConfig.androidPackageId,
      version: '2.8.14',
      buildNumber: '2382',
      buildSignature: '',
    );
  });

  tearDown(() {
    AppConfig.debugIsFdroidBuild = null;
    AppConfig.debugIsIpaBuild = null;
    UpdateCheckerService.resetForTesting();
  });

  group('Channel resolution precedence & strict installer allowlist', () {
    test('exact F-Droid installer allowlist and negative cases', () {
      const allowed = [
        'org.fdroid.fdroid',
        '  ORG.FDROID.FDROID  ',
        'org.fdroid.basic',
        'org.fdroid.fdroid.privileged',
        'com.looker.droidify',
        'com.machiav3lli.fdroid',
        'com.machiav3lli.fdroid.neo',
      ];
      for (final installer in allowed) {
        expect(
          UpdateCheckerService.isFdroidInstaller(installer),
          isTrue,
          reason: 'Expected $installer to be recognized as F-Droid client',
        );
      }

      const rejected = [
        'org.fdroid.unrecognized',
        'dev.imranr.obtainium',
        'dev.imranr.obtainium.fdroid',
        'com.android.vending',
        'com.google.android.packageinstaller',
        '',
        '   ',
        null,
      ];
      for (final installer in rejected) {
        expect(
          UpdateCheckerService.isFdroidInstaller(installer),
          isFalse,
          reason: 'Expected $installer NOT to be treated as F-Droid client',
        );
      }
    });

    test(
      'precedence: compile-time F-Droid / isFdroid:true > iOS > runtime installer > githubStable',
      () async {
        // Compile-time F-Droid beats isFdroid: false and isIpa: true
        AppConfig.debugIsFdroidBuild = true;
        AppConfig.debugIsIpaBuild = true;
        expect(
          await UpdateCheckerService.resolveUpdateChannel(
            isFdroid: false,
            isIpa: true,
            installerStoreProvider: () async => 'com.android.vending',
          ),
          AppUpdateChannel.fdroid,
        );

        // Explicit isFdroid: true beats iOS & non-F-Droid installer
        AppConfig.debugIsFdroidBuild = false;
        expect(
          await UpdateCheckerService.resolveUpdateChannel(
            isFdroid: true,
            isIpa: true,
            installerStoreProvider: () async => null,
          ),
          AppUpdateChannel.fdroid,
        );

        // iOS IPA resolves githubIosBeta WITHOUT calling Android installer provider
        var providerCalls = 0;
        expect(
          await UpdateCheckerService.resolveUpdateChannel(
            isIpa: true,
            installerStoreProvider: () async {
              providerCalls++;
              return 'org.fdroid.fdroid';
            },
          ),
          AppUpdateChannel.githubIosBeta,
        );
        expect(providerCalls, 0);

        // Runtime installer detection STILL runs when isFdroid: false is passed!
        AppConfig.debugIsIpaBuild = false;
        expect(
          await UpdateCheckerService.resolveUpdateChannel(
            isFdroid: false,
            installerStoreProvider: () async => 'com.looker.droidify',
          ),
          AppUpdateChannel.fdroid,
        );
        expect(
          await UpdateCheckerService.resolveUpdateChannel(
            isFdroid: false,
            installerStoreProvider: () async => 'org.fdroid.fdroid',
          ),
          AppUpdateChannel.fdroid,
        );

        // Deterministic null installer invokes provider and resolves githubStable
        var nullProviderCalls = 0;
        expect(
          await UpdateCheckerService.resolveUpdateChannel(
            installerStoreProvider: () async {
              nullProviderCalls++;
              return null;
            },
          ),
          AppUpdateChannel.githubStable,
        );
        expect(nullProviderCalls, 1);

        // Obtainium & unrecognized org.fdroid.* stay on GitHub stable
        expect(
          await UpdateCheckerService.resolveUpdateChannel(
            installerStoreProvider: () async => 'dev.imranr.obtainium',
          ),
          AppUpdateChannel.githubStable,
        );
        expect(
          await UpdateCheckerService.resolveUpdateChannel(
            installerStoreProvider: () async => 'org.fdroid.unrecognized',
          ),
          AppUpdateChannel.githubStable,
        );
      },
    );
  });

  group('F-Droid strict version & typed response parser', () {
    test(
      'normalizeAndValidateFdroidVersion only accepts 3-part X.Y.Z strings',
      () {
        expect(
          UpdateCheckerService.normalizeAndValidateFdroidVersion('2.8.14'),
          '2.8.14',
        );
        expect(
          UpdateCheckerService.normalizeAndValidateFdroidVersion('  v2.8.14  '),
          '2.8.14',
        );
        expect(
          UpdateCheckerService.normalizeAndValidateFdroidVersion('V10.0.1'),
          '10.0.1',
        );

        for (final invalid in [
          '',
          '   ',
          '2.8',
          '2.8.14.1',
          '2.8.15-beta',
          '2.8.15-rc1',
          '2.8.15+239',
          'abc',
          'v',
        ]) {
          expect(
            UpdateCheckerService.normalizeAndValidateFdroidVersion(invalid),
            isNull,
            reason: 'Expected "$invalid" to be rejected',
          );
        }
      },
    );

    test(
      'parses suggestedVersionCode match, empty list, wrong package, and malformed payloads cleanly',
      () {
        final ok = UpdateCheckerService.parseFdroidReleaseResponse({
          'packageName': 'com.nightcode.luci',
          'suggestedVersionCode': 2383,
          'packages': [
            {'versionName': '2.8.14', 'versionCode': 2383},
            {'versionName': '2.8.14', 'versionCode': 2382},
            {'versionName': '2.8.10', 'versionCode': 2373},
          ],
        });
        expect(ok.status, FdroidReleaseStatus.available);
        expect(ok.latestVersion, '2.8.14');

        // Empty packages list -> noReleases (NOT invalidPayload)
        final empty = UpdateCheckerService.parseFdroidReleaseResponse({
          'packageName': 'com.nightcode.luci',
          'suggestedVersionCode': 0,
          'packages': <dynamic>[],
        });
        expect(empty.status, FdroidReleaseStatus.noReleases);

        // Missing or wrong packageName -> invalidPayload
        expect(
          UpdateCheckerService.parseFdroidReleaseResponse({
            'suggestedVersionCode': 2383,
            'packages': [
              {'versionName': '2.8.14', 'versionCode': 2383},
            ],
          }).status,
          FdroidReleaseStatus.invalidPayload,
        );
        expect(
          UpdateCheckerService.parseFdroidReleaseResponse({
            'packageName': 'com.wrong.pkg',
            'suggestedVersionCode': 2383,
            'packages': [
              {'versionName': '2.8.14', 'versionCode': 2383},
            ],
          }).status,
          FdroidReleaseStatus.invalidPayload,
        );

        // Malformed structures -> invalidPayload
        expect(
          UpdateCheckerService.parseFdroidReleaseResponse(['bad']).status,
          FdroidReleaseStatus.invalidPayload,
        );
        expect(
          UpdateCheckerService.parseFdroidReleaseResponse({
            'packageName': 'com.nightcode.luci',
            'packages': 'not-a-list',
          }).status,
          FdroidReleaseStatus.invalidPayload,
        );

        // Non-empty packages with only invalid versions -> invalidPayload
        expect(
          UpdateCheckerService.parseFdroidReleaseResponse({
            'packageName': 'com.nightcode.luci',
            'packages': [
              {'versionName': '2.8.15-beta', 'versionCode': 2391},
              {'versionName': 'invalid', 'versionCode': 2392},
            ],
          }).status,
          FdroidReleaseStatus.invalidPayload,
        );
      },
    );

    test(
      'handles string/zero/negative/queued suggestedVersionCode and invalid entry versionCodes',
      () {
        // String suggestedVersionCode ignored -> selects highest published valid version
        final stringSuggested = UpdateCheckerService.parseFdroidReleaseResponse(
          {
            'packageName': 'com.nightcode.luci',
            'suggestedVersionCode': '2383',
            'packages': [
              {'versionName': '2.8.10', 'versionCode': 2373},
              {'versionName': '2.8.14', 'versionCode': 2382},
            ],
          },
        );
        expect(stringSuggested.status, FdroidReleaseStatus.available);
        expect(stringSuggested.latestVersion, '2.8.14');

        // Zero/negative/queued suggestedVersionCode never manufactures a version
        final queuedSuggested = UpdateCheckerService.parseFdroidReleaseResponse(
          {
            'packageName': 'com.nightcode.luci',
            'suggestedVersionCode': 999999,
            'packages': [
              {'versionName': '2.8.14', 'versionCode': 2381},
            ],
          },
        );
        expect(queuedSuggested.status, FdroidReleaseStatus.available);
        expect(queuedSuggested.latestVersion, '2.8.14');

        // Entry with valid versionName and missing/0/negative/string versionCode cannot
        // match suggestedVersionCode, yet participates cleanly in fallback selection
        final missingCodeEntry =
            UpdateCheckerService.parseFdroidReleaseResponse({
              'packageName': 'com.nightcode.luci',
              'suggestedVersionCode': 0,
              'packages': [
                {'versionName': '2.8.14', 'versionCode': 2381},
                {'versionName': '2.8.15'},
                {'versionName': '2.8.12', 'versionCode': -5},
                {'versionName': '2.8.11', 'versionCode': 'bad'},
              ],
            });
        expect(missingCodeEntry.status, FdroidReleaseStatus.available);
        expect(missingCodeEntry.latestVersion, '2.8.15');

        // Invalid zero/negative versionCode cannot accidentally match suggestedVersionCode
        final nonPositiveSuggested =
            UpdateCheckerService.parseFdroidReleaseResponse({
              'packageName': 'com.nightcode.luci',
              'suggestedVersionCode': -1,
              'packages': [
                {'versionName': '2.8.10', 'versionCode': -1},
                {'versionName': '2.8.14', 'versionCode': 2382},
              ],
            });
        expect(nonPositiveSuggested.status, FdroidReleaseStatus.available);
        expect(nonPositiveSuggested.latestVersion, '2.8.14');
      },
    );
  });

  group('End-to-end F-Droid HTTP flows, ABI codes & UI dialog checks', () {
    testWidgets(
      'all 3 ABI codes (2381, 2382, 2383) on 2.8.14 report Up to Date with 1 F-Droid GET and 0 GitHub calls',
      (tester) async {
        for (final abi in [
          ('armeabi-v7a', '2381'),
          ('arm64-v8a', '2382'),
          ('x86_64', '2383'),
        ]) {
          UpdateCheckerService.resetForTesting();
          AppConfig.debugIsFdroidBuild = true;
          PackageInfo.setMockInitialValues(
            appName: 'Yet Another LuCI App',
            packageName: 'com.nightcode.luci',
            version: '2.8.14',
            buildNumber: abi.$2,
            buildSignature: '',
          );

          final requested = <Uri>[];
          final client = MockClient((req) async {
            requested.add(req.url);
            return http.Response(
              json.encode({
                'packageName': 'com.nightcode.luci',
                'suggestedVersionCode': 2383,
                'packages': [
                  {'versionName': '2.8.14', 'versionCode': 2383},
                  {'versionName': '2.8.14', 'versionCode': 2382},
                  {'versionName': '2.8.14', 'versionCode': 2381},
                ],
              }),
              200,
            );
          });

          await tester.pumpWidget(
            _wrapWithMaterialApp(Scaffold(body: Text('ABI-${abi.$1}'))),
          );
          final ctx = tester.element(find.text('ABI-${abi.$1}'));
          await UpdateCheckerService.checkForUpdates(ctx, client: client);
          await tester.pumpAndSettle();

          expect(requested, [
            Uri.parse('https://f-droid.org/api/v1/packages/com.nightcode.luci'),
          ]);
          expect(find.text('Up to Date'), findsOneWidget);
          expect(find.textContaining('GitHub'), findsNothing);
          await tester.pumpWidget(const SizedBox());
        }
      },
    );

    testWidgets(
      'runtime F-Droid installer routes check to F-Droid even with isFdroid: false',
      (tester) async {
        AppConfig.debugIsFdroidBuild = false;
        PackageInfo.setMockInitialValues(
          appName: 'Yet Another LuCI App',
          packageName: 'com.nightcode.luci',
          version: '2.8.10',
          buildNumber: '2372',
          buildSignature: '',
        );

        final requested = <Uri>[];
        final client = MockClient((req) async {
          requested.add(req.url);
          return http.Response(
            json.encode({
              'packageName': 'com.nightcode.luci',
              'suggestedVersionCode': 2382,
              'packages': [
                {'versionName': '2.8.14', 'versionCode': 2382},
              ],
            }),
            200,
          );
        });

        await tester.pumpWidget(
          _wrapWithMaterialApp(const Scaffold(body: Text('Host'))),
        );
        final ctx = tester.element(find.text('Host'));

        await UpdateCheckerService.checkForUpdates(
          ctx,
          isFdroid: false,
          client: client,
          installerStoreProvider: () async => 'org.fdroid.fdroid',
        );
        await tester.pumpAndSettle();

        expect(requested.single.host, 'f-droid.org');
        expect(find.text('Update Available'), findsOneWidget);
        expect(find.text('Open F-Droid'), findsOneWidget);
        expect(find.textContaining('v2.8.14'), findsWidgets);
        expect(find.textContaining('GitHub'), findsNothing);
      },
    );

    testWidgets(
      'HTTP 404, empty list, malformed JSON, wrong package, and ahead-of-release show exact F-Droid messages & 0 GitHub requests',
      (tester) async {
        AppConfig.debugIsFdroidBuild = true;

        Future<void> runCase({
          required String currentVersion,
          required int statusCode,
          required String body,
          required String expectedTitle,
          required String expectedText,
        }) async {
          UpdateCheckerService.resetForTesting();
          PackageInfo.setMockInitialValues(
            appName: 'Yet Another LuCI App',
            packageName: 'com.nightcode.luci',
            version: currentVersion,
            buildNumber: '2382',
            buildSignature: '',
          );

          final requested = <Uri>[];
          final client = MockClient((req) async {
            requested.add(req.url);
            return http.Response(body, statusCode);
          });

          await tester.pumpWidget(
            _wrapWithMaterialApp(const Scaffold(body: Text('CaseHost'))),
          );
          final ctx = tester.element(find.text('CaseHost'));

          await UpdateCheckerService.checkForUpdates(ctx, client: client);
          await tester.pumpAndSettle();

          expect(requested.length, 1);
          expect(requested.single.host, 'f-droid.org');
          expect(find.text(expectedTitle), findsOneWidget);
          expect(find.textContaining(expectedText), findsOneWidget);
          expect(find.textContaining('GitHub'), findsNothing);
          await tester.pumpWidget(const SizedBox());
        }

        await runCase(
          currentVersion: '2.8.14',
          statusCode: 404,
          body: 'Not Found',
          expectedTitle: 'Check Failed',
          expectedText: 'No releases found on F-Droid.',
        );

        await runCase(
          currentVersion: '2.8.14',
          statusCode: 200,
          body: json.encode({
            'packageName': 'com.nightcode.luci',
            'packages': <dynamic>[],
          }),
          expectedTitle: 'Check Failed',
          expectedText: 'No releases found on F-Droid.',
        );

        await runCase(
          currentVersion: '2.8.14',
          statusCode: 200,
          body: '{broken-json',
          expectedTitle: 'Check Failed',
          expectedText: 'Could not connect to F-Droid to check for updates.',
        );

        await runCase(
          currentVersion: '2.8.14',
          statusCode: 200,
          body: json.encode({
            'packageName': 'com.evil.other',
            'packages': [
              {'versionName': '9.9.9', 'versionCode': 9999},
            ],
          }),
          expectedTitle: 'Check Failed',
          expectedText: 'Could not connect to F-Droid to check for updates.',
        );

        await runCase(
          currentVersion: '2.8.15',
          statusCode: 200,
          body: json.encode({
            'packageName': 'com.nightcode.luci',
            'suggestedVersionCode': 2383,
            'packages': [
              {'versionName': '2.8.14', 'versionCode': 2383},
            ],
          }),
          expectedTitle: 'Pre-Release Build',
          expectedText: 'The latest public release on F-Droid is v2.8.14.',
        );
      },
    );
  });

  group('Dialog lifecycle, single-flight lock, cancellation & error resilience', () {
    testWidgets(
      'Back cancellation suppresses delayed result dialog and allows follow-up check after HTTP settles',
      (tester) async {
        AppConfig.debugIsFdroidBuild = true;
        final observer = _SpyNavigatorObserver();
        var calls = 0;
        late Completer<http.Response> pendingResponse;

        final client = MockClient((req) {
          calls++;
          if (calls == 1) {
            pendingResponse = Completer<http.Response>();
            return pendingResponse.future;
          }
          return Future.value(
            http.Response(
              json.encode({
                'packageName': 'com.nightcode.luci',
                'suggestedVersionCode': 2383,
                'packages': [
                  {'versionName': '2.8.14', 'versionCode': 2383},
                ],
              }),
              200,
            ),
          );
        });

        await tester.pumpWidget(
          _wrapWithMaterialApp(
            const Scaffold(body: Text('MainPage')),
            observer: observer,
          ),
        );
        final ctx = tester.element(find.text('MainPage'));

        final checkFuture = UpdateCheckerService.checkForUpdates(
          ctx,
          client: client,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        // User presses Android Back during in-flight HTTP request
        final handled = await tester.binding.handlePopRoute();
        expect(handled, isTrue);
        await tester.pumpAndSettle();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('MainPage'), findsOneWidget);

        // Late HTTP completion must NOT pop MainPage or display result dialog
        pendingResponse.complete(
          http.Response(
            json.encode({
              'packageName': 'com.nightcode.luci',
              'suggestedVersionCode': 2391,
              'packages': [
                {'versionName': '2.8.15', 'versionCode': 2391},
              ],
            }),
            200,
          ),
        );
        await checkFuture;
        await tester.pumpAndSettle();

        expect(find.text('Update Available'), findsNothing);
        expect(find.text('MainPage'), findsOneWidget);

        // Follow-up check works cleanly once lock released
        await UpdateCheckerService.checkForUpdates(ctx, client: client);
        await tester.pumpAndSettle();
        expect(calls, 2);
        expect(find.text('Up to Date'), findsOneWidget);
      },
    );

    testWidgets(
      'Widget disposal mid-request exits cleanly without exceptions and releases lock',
      (tester) async {
        AppConfig.debugIsFdroidBuild = true;
        final pending = Completer<http.Response>();
        final client = MockClient((_) => pending.future);

        await tester.pumpWidget(
          _wrapWithMaterialApp(
            const Scaffold(key: ValueKey('page-a'), body: Text('Disappearing')),
          ),
        );
        final ctx = tester.element(find.text('Disappearing'));

        final checkFuture = UpdateCheckerService.checkForUpdates(
          ctx,
          client: client,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Dispose host page genuinely via distinct ValueKey while HTTP call is still open
        await tester.pumpWidget(
          _wrapWithMaterialApp(
            const Scaffold(key: ValueKey('page-b'), body: Text('Replacement')),
          ),
        );
        expect(ctx.mounted, isFalse);

        pending.complete(
          http.Response(
            json.encode({
              'packageName': 'com.nightcode.luci',
              'packages': [
                {'versionName': '2.8.14', 'versionCode': 2382},
              ],
            }),
            200,
          ),
        );
        await checkFuture;
        await tester.pumpAndSettle();

        expect(UpdateCheckerService.isCheckingForTesting, isFalse);
        expect(UpdateCheckerService.hasActiveOutcomeDialogForTesting, isFalse);
        expect(find.text('Replacement'), findsOneWidget);
      },
    );

    testWidgets(
      'Timeout dismisses loading dialog cleanly before showing error dialog',
      (tester) async {
        AppConfig.debugIsFdroidBuild = true;
        final client = MockClient((_) {
          throw TimeoutException('Timed out');
        });

        await tester.pumpWidget(
          _wrapWithMaterialApp(const Scaffold(body: Text('TimeoutPage'))),
        );
        final ctx = tester.element(find.text('TimeoutPage'));

        await UpdateCheckerService.checkForUpdates(ctx, client: client);
        await tester.pumpAndSettle();

        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('Check Failed'), findsOneWidget);
        expect(
          find.text('Could not connect to F-Droid to check for updates.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Rapid repeated taps send single HTTP request, and immediate second call while outcome dialog is open is ignored',
      (tester) async {
        AppConfig.debugIsFdroidBuild = true;
        var requests = 0;
        final blocker = Completer<http.Response>();
        final client = MockClient((_) {
          requests++;
          if (requests == 1) {
            return blocker.future;
          }
          return Future.value(
            http.Response(
              json.encode({
                'packageName': 'com.nightcode.luci',
                'packages': [
                  {'versionName': '2.8.14', 'versionCode': 2382},
                ],
              }),
              200,
            ),
          );
        });

        await tester.pumpWidget(
          _wrapWithMaterialApp(const Scaffold(body: Text('LockHost'))),
        );
        final ctx = tester.element(find.text('LockHost'));

        // 1. Overlapping taps during in-flight HTTP
        final first = UpdateCheckerService.checkForUpdates(ctx, client: client);
        await tester.pump();
        final second = UpdateCheckerService.checkForUpdates(
          ctx,
          client: client,
        );
        await second;
        expect(requests, 1);

        blocker.complete(
          http.Response(
            json.encode({
              'packageName': 'com.nightcode.luci',
              'packages': [
                {'versionName': '2.8.14', 'versionCode': 2382},
              ],
            }),
            200,
          ),
        );
        await first;

        // 2. Immediately invoke checkForUpdates BEFORE frame ticks (pending guard)
        await UpdateCheckerService.checkForUpdates(ctx, client: client);
        await tester.pumpAndSettle();

        // 3. Also verify while outcome dialog IS active after pumpAndSettle
        expect(UpdateCheckerService.hasActiveOutcomeDialogForTesting, isTrue);
        await UpdateCheckerService.checkForUpdates(ctx, client: client);
        expect(requests, 1);
        expect(find.text('Up to Date'), findsOneWidget);

        // 4. Close dialog -> next check proceeds cleanly
        await tester.tap(find.text('Confirm'));
        await tester.pumpAndSettle();
        expect(UpdateCheckerService.hasActiveOutcomeDialogForTesting, isFalse);

        await UpdateCheckerService.checkForUpdates(ctx, client: client);
        await tester.pumpAndSettle();
        expect(requests, 2);
      },
    );

    testWidgets(
      'Navigator unmount clears active outcome state without deadlocking next screen',
      (tester) async {
        AppConfig.debugIsFdroidBuild = true;
        var requests = 0;
        final client = MockClient((_) async {
          requests++;
          return http.Response(
            json.encode({
              'packageName': 'com.nightcode.luci',
              'packages': [
                {'versionName': '2.8.14', 'versionCode': 2382},
              ],
            }),
            200,
          );
        });

        await tester.pumpWidget(
          _wrapWithMaterialApp(const Scaffold(body: Text('Screen1'))),
        );
        await UpdateCheckerService.checkForUpdates(
          tester.element(find.text('Screen1')),
          client: client,
        );
        await tester.pumpAndSettle();
        expect(find.text('Up to Date'), findsOneWidget);

        // Replace entire MaterialApp / Navigator WITHOUT tapping OK on Screen1 dialog
        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            home: const Scaffold(body: Text('Screen2')),
          ),
        );
        await tester.pumpAndSettle();

        await UpdateCheckerService.checkForUpdates(
          tester.element(find.text('Screen2')),
          client: client,
        );
        await tester.pumpAndSettle();
        expect(requests, 2);
        expect(find.text('Up to Date'), findsOneWidget);
      },
    );

    testWidgets(
      'Synchronous route-build throw, sync/async push errors, and stale route callbacks recover cleanly',
      (tester) async {
        AppConfig.debugIsFdroidBuild = true;
        final client = MockClient(
          (_) async => http.Response(
            json.encode({
              'packageName': 'com.nightcode.luci',
              'packages': [
                {'versionName': '2.8.14', 'versionCode': 2382},
              ],
            }),
            200,
          ),
        );

        // A. Synchronous route construction failure
        UpdateCheckerService.debugOutcomeRouteBuilder = (ctx, builder) {
          throw StateError('Simulated route construction failure');
        };
        await tester.pumpWidget(
          _wrapWithMaterialApp(const Scaffold(body: Text('RouteErrHost'))),
        );
        await UpdateCheckerService.checkForUpdates(
          tester.element(find.text('RouteErrHost')),
          client: client,
        );
        await tester.pumpAndSettle();
        expect(UpdateCheckerService.isCheckingForTesting, isFalse);
        expect(UpdateCheckerService.hasActiveOutcomeDialogForTesting, isFalse);

        // B. Sync push throw & Async push error
        for (final mode in ['syncThrow', 'asyncError']) {
          UpdateCheckerService.resetForTesting();
          final navKey = GlobalKey<_ThrowingPushNavigatorState>();
          await tester.pumpWidget(
            MaterialApp(
              home: _ThrowingPushNavigator(
                key: navKey,
                onGenerateRoute: (_) => MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('CustomNavHome')),
                ),
              ),
            ),
          );
          final state = navKey.currentState!;
          if (mode == 'syncThrow') state.throwSync = true;
          if (mode == 'asyncError') state.failAsync = true;
          UpdateCheckerService.debugRootNavigatorResolver = (_) => state;

          await UpdateCheckerService.checkForUpdates(
            tester.element(find.text('CustomNavHome')),
            client: client,
          );
          await tester.pumpAndSettle();
          expect(UpdateCheckerService.isCheckingForTesting, isFalse);
          expect(
            UpdateCheckerService.hasActiveOutcomeDialogForTesting,
            isFalse,
            reason: 'mode=$mode must clean active dialog state cleanly',
          );
        }

        // C. Stale route.popped callback must NOT clear a newer active dialog
        UpdateCheckerService.resetForTesting();
        late _ManualPopDialogRoute staleRoute;
        var routeBuildCount = 0;
        UpdateCheckerService.debugOutcomeRouteBuilder = (ctx, builder) {
          routeBuildCount++;
          if (routeBuildCount == 1) {
            staleRoute = _ManualPopDialogRoute(context: ctx, builder: builder);
            return staleRoute;
          }
          return DialogRoute<void>(context: ctx, builder: builder);
        };

        await tester.pumpWidget(
          _wrapWithMaterialApp(const Scaffold(body: Text('StaleHost'))),
        );
        final staleCtx = tester.element(find.text('StaleHost'));

        // Push route 1 (uses _ManualPopDialogRoute whose popped won't finish yet)
        await UpdateCheckerService.checkForUpdates(staleCtx, client: client);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Confirm'));
        await tester.pumpAndSettle();
        // Route 1 is removed from Navigator tree (`isActive == false`) even while
        // customPopCompleter has NOT yet completed
        expect(staleRoute.isActive, isFalse);
        expect(UpdateCheckerService.hasActiveOutcomeDialogForTesting, isFalse);

        // Open route 2 cleanly
        await UpdateCheckerService.checkForUpdates(staleCtx, client: client);
        await tester.pumpAndSettle();
        expect(UpdateCheckerService.hasActiveOutcomeDialogForTesting, isTrue);

        // Now complete staleRoute's delayed pop Future -> MUST NOT clear route 2!
        staleRoute.customPopCompleter.complete();
        await tester.pump();
        expect(UpdateCheckerService.hasActiveOutcomeDialogForTesting, isTrue);
      },
    );

    testWidgets(
      'Injected http.Client stays open while internal http.Client is closed in finally',
      (tester) async {
        AppConfig.debugIsFdroidBuild = true;
        final injectedInner = MockClient(
          (_) async => http.Response(
            json.encode({
              'packageName': 'com.nightcode.luci',
              'packages': [
                {'versionName': '2.8.14', 'versionCode': 2382},
              ],
            }),
            200,
          ),
        );
        final injectedSpy = _TrackingHttpClient(injectedInner);

        await tester.pumpWidget(
          _wrapWithMaterialApp(const Scaffold(body: Text('ClientHost'))),
        );
        final ctx = tester.element(find.text('ClientHost'));

        await UpdateCheckerService.checkForUpdates(ctx, client: injectedSpy);
        await tester.pumpAndSettle();
        expect(injectedSpy.closeCount, 0);
        await tester.tap(find.text('Confirm'));
        await tester.pumpAndSettle();

        // Test internally created client via http.runWithClient
        final internalSpy = _TrackingHttpClient(
          MockClient(
            (_) async => http.Response(
              json.encode({
                'packageName': 'com.nightcode.luci',
                'packages': [
                  {'versionName': '2.8.14', 'versionCode': 2382},
                ],
              }),
              200,
            ),
          ),
        );
        await http.runWithClient(() async {
          await UpdateCheckerService.checkForUpdates(ctx);
        }, () => internalSpy);
        await tester.pumpAndSettle();
        expect(internalSpy.closeCount, 1);
      },
    );
  });

  group('SettingsScreen runtime F-Droid presentation', () {
    testWidgets(
      'SettingsScreen updates subtitle when runtime installer detection finishes and never checks GitHub',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        SharedPreferences.setMockInitialValues({});
        AppConfig.debugIsFdroidBuild = false;
        PackageInfo.setMockInitialValues(
          appName: 'Yet Another LuCI App',
          packageName: 'com.nightcode.luci',
          version: '2.8.14',
          buildNumber: '2382',
          buildSignature: '',
          installerStore: 'org.fdroid.fdroid',
        );

        final appState = AppState.instance;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appStateProvider.overrideWith((ref) => appState)],
            child: const MaterialApp(home: SettingsScreen()),
          ),
        );
        await tester.pumpAndSettle();

        final updateTile = find.text('Check for Updates');
        await tester.scrollUntilVisible(
          updateTile,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(find.text('Check for new releases on F-Droid'), findsOneWidget);
        expect(find.textContaining('GitHub'), findsNothing);
      },
    );
  });
}
