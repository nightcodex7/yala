// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/dashboard_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/system_monitoring/models/router_temperature.dart';
import 'package:yet_another_luci_app/modules/system_monitoring/screens/system_monitoring_screen.dart';
import 'package:yet_another_luci_app/modules/system_monitoring/widgets/add_rpc_handler_dialog.dart';
import 'package:yet_another_luci_app/screens/dashboard_screen.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/mock_auth_service.dart';
import 'package:yet_another_luci_app/services/mock_ssh_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';

class _TempHandlerTestApiService extends MockApiService {
  bool handlerEnabled = false;
  int getSensorsCalls = 0;

  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
    if (object == 'luci.temp-status' && method == 'getSensors') {
      getSensorsCalls++;
      if (!handlerEnabled) {
        return [-32000, 'Object not found'];
      }
      return [
        0,
        {
          'sensors': {
            '0': [
              {
                'title': 'cpu-thermal',
                'item': 'hwmon0',
                'sources': [
                  {'item': 'temp1_input', 'label': 'Core 0', 'temp': 48500},
                ],
              },
            ],
            '1': <dynamic>[],
          },
        },
      ];
    }
    return super.call(
      ipAddress,
      sysauth,
      useHttps,
      object: object,
      method: method,
      params: params,
    );
  }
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
      id: 'test_router',
      ipAddress: '192.168.1.1',
      username: 'root',
      password: 'password',
      useHttps: false,
    );
    await appState.routerService?.addRouter(testRouter);
    await appState.routerService?.selectRouter(testRouter.id);
  });

  Map<String, dynamic> createDashboardData({
    required RouterTemperature temperature,
  }) {
    return {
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
      'temperature': temperature,
      'wireless': <String, dynamic>{},
      'clients': <Map<String, dynamic>>[],
    };
  }

  testWidgets(
    'DashboardScreen does NOT show temperature prompt pill when router hardware is unsupported (no sensors)',
    (WidgetTester tester) async {
      final unsupportedTemp = RouterTemperature.unavailable(
        hasPhysicalSensors: false,
        isHandlerInstalled: false,
        reason: 'Thermal sensors are not supported on this router hardware.',
      );

      appState.setDashboardPreferencesForTesting(
        DashboardPreferences(dismissTemperaturePrompt: false),
      );
      appState.setDashboardDataForTesting(
        createDashboardData(temperature: unsupportedTemp),
      );

      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: DashboardScreen())),
      );
      await tester.pumpAndSettle();

      expect(find.text('Temp Script Missing'), findsNothing);
      expect(find.byIcon(Icons.thermostat_outlined), findsNothing);
    },
  );

  testWidgets(
    'DashboardScreen does NOT show temperature prompt pill when temperature monitoring is already supported and active',
    (WidgetTester tester) async {
      final activeTemp = RouterTemperature.mock();

      appState.setDashboardPreferencesForTesting(
        DashboardPreferences(dismissTemperaturePrompt: false),
      );
      appState.setDashboardDataForTesting(
        createDashboardData(temperature: activeTemp),
      );

      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: DashboardScreen())),
      );
      await tester.pumpAndSettle();

      expect(find.text('Temp Script Missing'), findsNothing);
    },
  );

  testWidgets(
    'DashboardScreen does NOT show temperature prompt pill when handler is installed but sensors are offline/empty',
    (WidgetTester tester) async {
      final installedHandlerOfflineTemp = RouterTemperature.unavailable(
        hasPhysicalSensors: true,
        isHandlerInstalled: true,
        reason:
            'Temperature script is installed, but thermal sensors are currently offline or inactive.',
      );

      appState.setDashboardPreferencesForTesting(
        DashboardPreferences(dismissTemperaturePrompt: false),
      );
      appState.setDashboardDataForTesting(
        createDashboardData(temperature: installedHandlerOfflineTemp),
      );

      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: DashboardScreen())),
      );
      await tester.pumpAndSettle();

      expect(find.text('Temp Script Missing'), findsNothing);
      expect(find.byIcon(Icons.thermostat_outlined), findsNothing);
    },
  );

  testWidgets(
    'DashboardScreen DOES show temperature prompt pill when hardware sensors exist but script is missing',
    (WidgetTester tester) async {
      final needsHandlerTemp = RouterTemperature.unavailable(
        hasPhysicalSensors: true,
        isHandlerInstalled: false,
        reason:
            'Hardware thermal sensors detected, but native OpenWrt RPC handler is not installed.',
      );

      appState.setDashboardPreferencesForTesting(
        DashboardPreferences(dismissTemperaturePrompt: false),
      );
      appState.setDashboardDataForTesting(
        createDashboardData(temperature: needsHandlerTemp),
      );

      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: DashboardScreen())),
      );
      await tester.pumpAndSettle();

      expect(find.text('Temp Script Missing'), findsOneWidget);
      expect(find.byIcon(Icons.thermostat_outlined), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    },
  );

  testWidgets(
    'Tapping the temperature prompt pill opens the AddRpcHandlerDialog',
    (WidgetTester tester) async {
      final needsHandlerTemp = RouterTemperature.unavailable(
        hasPhysicalSensors: true,
        isHandlerInstalled: false,
      );

      appState.setDashboardPreferencesForTesting(
        DashboardPreferences(dismissTemperaturePrompt: false),
      );
      appState.setDashboardDataForTesting(
        createDashboardData(temperature: needsHandlerTemp),
      );

      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: DashboardScreen())),
      );
      await tester.pumpAndSettle();

      final pillFinder = find.text('Temp Script Missing');
      expect(pillFinder, findsOneWidget);

      await tester.tap(pillFinder);
      await tester.pumpAndSettle();

      expect(find.byType(AddRpcHandlerDialog), findsOneWidget);
      expect(find.text('Enable Temperature'), findsOneWidget);
      expect(find.text('Install Automatically'), findsOneWidget);
      expect(find.text("Don't Show Again"), findsOneWidget);
    },
  );

  testWidgets(
    'Tapping the dismiss ✕ button permanently dismisses the prompt and saves preference',
    (WidgetTester tester) async {
      final needsHandlerTemp = RouterTemperature.unavailable(
        hasPhysicalSensors: true,
        isHandlerInstalled: false,
      );

      appState.setDashboardPreferencesForTesting(
        DashboardPreferences(dismissTemperaturePrompt: false),
      );
      appState.setDashboardDataForTesting(
        createDashboardData(temperature: needsHandlerTemp),
      );

      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: DashboardScreen())),
      );
      await tester.pumpAndSettle();

      expect(find.text('Temp Script Missing'), findsOneWidget);

      final closeButtonFinder = find.byIcon(Icons.close_rounded);
      expect(closeButtonFinder, findsOneWidget);

      await tester.tap(closeButtonFinder);
      await tester.pumpAndSettle();

      expect(appState.dashboardPreferences.dismissTemperaturePrompt, isTrue);
      expect(find.text('Temp Script Missing'), findsNothing);
    },
  );

  testWidgets(
    'DashboardScreen does NOT show temperature prompt pill when dismissTemperaturePrompt is true',
    (WidgetTester tester) async {
      final needsHandlerTemp = RouterTemperature.unavailable(
        hasPhysicalSensors: true,
        isHandlerInstalled: false,
      );

      appState.setDashboardPreferencesForTesting(
        DashboardPreferences(dismissTemperaturePrompt: true),
      );
      appState.setDashboardDataForTesting(
        createDashboardData(temperature: needsHandlerTemp),
      );

      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: DashboardScreen())),
      );
      await tester.pumpAndSettle();

      expect(find.text('Temp Script Missing'), findsNothing);
    },
  );

  testWidgets(
    'DashboardScreen does NOT show temperature prompt pill when showTemperature preference is false',
    (WidgetTester tester) async {
      final needsHandlerTemp = RouterTemperature.unavailable(
        hasPhysicalSensors: true,
        isHandlerInstalled: false,
      );

      appState.setDashboardPreferencesForTesting(
        DashboardPreferences(
          showTemperature: false,
          dismissTemperaturePrompt: false,
        ),
      );
      appState.setDashboardDataForTesting(
        createDashboardData(temperature: needsHandlerTemp),
      );

      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: DashboardScreen())),
      );
      await tester.pumpAndSettle();

      expect(find.text('Temp Script Missing'), findsNothing);
    },
  );

  testWidgets(
    'SystemMonitoringScreen thermal card remains visible and non-dismissible even when dismissTemperaturePrompt is true',
    (WidgetTester tester) async {
      final needsHandlerTemp = RouterTemperature.unavailable(
        hasPhysicalSensors: true,
        isHandlerInstalled: false,
      );

      appState.setDashboardPreferencesForTesting(
        DashboardPreferences(dismissTemperaturePrompt: true),
      );
      appState.setDashboardDataForTesting(
        createDashboardData(temperature: needsHandlerTemp),
      );

      await tester.pumpWidget(
        const ProviderScope(child: MaterialApp(home: SystemMonitoringScreen())),
      );
      await tester.scrollUntilVisible(find.text('RPC Handler Missing'), 300);
      await tester.pumpAndSettle();

      expect(find.text('RPC Handler Missing'), findsOneWidget);
      expect(find.text('Add Native RPC Handler'), findsOneWidget);
    },
  );

  testWidgets(
    'SystemMonitoringScreen shows Sensors Offline badge (not Unsupported Hardware) when handler and sensors exist but are inactive',
    (WidgetTester tester) async {
      final offlineTemp = RouterTemperature.unavailable(
        hasPhysicalSensors: true,
        isHandlerInstalled: true,
        reason:
            'Temperature script is installed, but thermal sensors are currently offline or inactive.',
      );

      appState.setDashboardDataForTesting(
        createDashboardData(temperature: offlineTemp),
      );

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SystemMonitoringScreen(),
          ),
        ),
      );
      await tester.scrollUntilVisible(find.text('Sensors Offline'), 300);
      await tester.pumpAndSettle();

      expect(find.text('Sensors Offline'), findsOneWidget);
      expect(find.text('Unsupported Hardware'), findsNothing);
      expect(find.text('Add Native RPC Handler'), findsNothing);
      expect(
        find.textContaining('currently offline or inactive'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'SystemMonitoringScreen shows Unsupported Hardware when physical sensors are absent even if handler is installed',
    (WidgetTester tester) async {
      final unsupportedWithHandler = RouterTemperature.unavailable(
        hasPhysicalSensors: false,
        isHandlerInstalled: true,
        reason:
            'Temperature script is installed, but no thermal sensors are detected on this hardware.',
      );

      appState.setDashboardDataForTesting(
        createDashboardData(temperature: unsupportedWithHandler),
      );

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: SystemMonitoringScreen(),
          ),
        ),
      );
      await tester.scrollUntilVisible(find.text('Unsupported Hardware'), 300);
      await tester.pumpAndSettle();

      expect(find.text('Unsupported Hardware'), findsOneWidget);
      expect(find.text('Sensors Offline'), findsNothing);
    },
  );

  testWidgets(
    'AddRpcHandlerDialog fallback displays manual script with trailing newline and copies cleanly',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final api = _TempHandlerTestApiService()
        ..installNativeTemperatureHandlerReturns = false;
      final ssh = MockSshService()..shouldSucceed = false;
      appState.setApiServiceForTesting(api);
      appState.setAuthServiceForTesting(MockAuthService());
      appState.setSshServiceForTesting(ssh);
      addTearDown(appState.cancelThroughputTimer);

      String? copiedClipboardText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copiedClipboardText = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () => AddRpcHandlerDialog.show(ctx),
                  child: const Text('Open Handler Dialog'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open Handler Dialog'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Install Automatically'));
      await tester.pumpAndSettle();

      expect(find.textContaining('1-line'), findsNothing);
      final selectable = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );
      expect(
        selectable.data,
        equals(ApiService.getNativeTemperatureHandlerScript()),
      );
      expect(selectable.data, endsWith('\n'));

      await tester.ensureVisible(find.text('Copy Command'));
      await tester.tap(find.text('Copy Command'));
      await tester.pumpAndSettle();
      expect(
        copiedClipboardText,
        equals(ApiService.getNativeTemperatureHandlerScript()),
      );
      expect(copiedClipboardText, endsWith('\n'));
    },
  );

  testWidgets(
    'AddRpcHandlerDialog Verify & Refresh forces temperature probe even when showTemperature preference is false',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final api = _TempHandlerTestApiService()
        ..installNativeTemperatureHandlerReturns = false
        ..handlerEnabled = false;
      final ssh = MockSshService()..shouldSucceed = false;
      appState.setApiServiceForTesting(api);
      appState.setAuthServiceForTesting(MockAuthService());
      appState.setSshServiceForTesting(ssh);
      addTearDown(appState.cancelThroughputTimer);

      appState.setDashboardPreferencesForTesting(
        DashboardPreferences(
          showTemperature: false,
          dismissTemperaturePrompt: false,
        ),
      );
      appState.setDashboardDataForTesting(
        createDashboardData(
          temperature: RouterTemperature.unavailable(
            hasPhysicalSensors: true,
            isHandlerInstalled: false,
          ),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () => AddRpcHandlerDialog.show(ctx),
                  child: const Text('Open Handler Dialog'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open Handler Dialog'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Install Automatically'));
      await tester.pumpAndSettle();

      // Simulate user installing luci.temp-status manually via SSH before clicking Verify & Refresh.
      api.handlerEnabled = true;

      await tester.ensureVisible(find.text('Verify & Refresh'));
      await tester.tap(find.text('Verify & Refresh'));
      await tester.pumpAndSettle();

      expect(api.getSensorsCalls, greaterThan(0));
      expect(find.byType(AddRpcHandlerDialog), findsNothing);
      final updatedTemp =
          appState.dashboardData?['temperature'] as RouterTemperature?;
      expect(updatedTemp, isNotNull);
      expect(updatedTemp!.isSupported, isTrue);
      expect(updatedTemp.mainTemperature, equals(48.5));
      appState.cancelThroughputTimer();
    },
  );
}
