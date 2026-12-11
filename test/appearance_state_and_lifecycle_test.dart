// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/models/app_appearance.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/state/controllers/session_controller.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';

class _FakeSecureStorageService extends SecureStorageService {
  _FakeSecureStorageService({
    Map<String, String>? initialValues,
    this.throwOnReadKeys = const <String>{},
    this.throwOnWriteKeys = const <String>{},
  }) : store = Map<String, String>.from(initialValues ?? <String, String>{});

  final Map<String, String> store;
  final Set<String> throwOnReadKeys;
  final Set<String> throwOnWriteKeys;
  final List<String> writeLog = <String>[];
  Future<void> Function(String key, String value)? onWrite;

  @override
  Future<String?> readValue(String key) async {
    if (throwOnReadKeys.contains(key)) {
      return null;
    }
    return store[key];
  }

  @override
  Future<SecureStorageReadResult> readValueWithStatus(String key) async {
    if (throwOnReadKeys.contains(key)) {
      return const SecureStorageReadResult.error();
    }
    if (!store.containsKey(key)) {
      return const SecureStorageReadResult.missing();
    }
    return SecureStorageReadResult.found(store[key]);
  }

  @override
  Future<void> writeValue(String key, String value) async {
    writeLog.add('$key=$value');
    if (onWrite != null) {
      await onWrite!(key, value);
    }
    if (throwOnWriteKeys.contains(key)) {
      throw PlatformException(
        code: 'KEYSTORE_WRITE_FAIL',
        message: 'Simulated write failure on $key',
      );
    }
    store[key] = value;
  }
}

/// Mimics `shared_preferences` 2.5.5 where `set*`/`remove` mutate the in-memory
/// cache BEFORE the backing store responds, and `reload()` refreshes from the
/// simulated disk map.
class _ScriptedSharedPreferences implements SharedPreferences {
  _ScriptedSharedPreferences({Map<String, Object>? initialDisk})
    : disk = Map<String, Object>.from(initialDisk ?? <String, Object>{}),
      _cache = Map<String, Object>.from(initialDisk ?? <String, Object>{});

  final Map<String, Object> disk;
  final Map<String, Object> _cache;

  bool returnFalseOnWrite = false;
  bool throwOnWrite = false;
  bool persistEvenWhenReturningFalse = false;
  bool throwOnReload = false;
  bool throwOnReadKey = false;
  Completer<void>? readDelay;
  Completer<void>? writeDelay;
  int reloadCount = 0;

  @override
  Object? get(String key) {
    if (throwOnReadKey) {
      throw StateError('Simulated read failure on $key');
    }
    return _cache[key];
  }

  @override
  bool? getBool(String key) {
    final val = get(key);
    return val is bool ? val : null;
  }

  @override
  double? getDouble(String key) {
    final val = get(key);
    return val is double ? val : null;
  }

  @override
  int? getInt(String key) {
    final val = get(key);
    return val is int ? val : null;
  }

  @override
  String? getString(String key) {
    final val = get(key);
    return val is String ? val : null;
  }

  @override
  List<String>? getStringList(String key) {
    final val = get(key);
    return val is List<String> ? val : null;
  }

  @override
  bool containsKey(String key) => _cache.containsKey(key);

  @override
  Set<String> getKeys() => _cache.keys.toSet();

  Future<bool> _mutate(String key, Object? value) async {
    // Emulate legacy SharedPreferences pre-mutation of in-memory cache.
    if (value == null) {
      _cache.remove(key);
    } else {
      _cache[key] = value;
    }

    if (writeDelay != null && !writeDelay!.isCompleted) {
      await writeDelay!.future;
    }
    if (throwOnWrite) {
      throw PlatformException(
        code: 'PREFS_WRITE_ERROR',
        message: 'Simulated SP write exception',
      );
    }
    if (returnFalseOnWrite) {
      if (persistEvenWhenReturningFalse) {
        if (value == null) {
          disk.remove(key);
        } else {
          disk[key] = value;
        }
      }
      return false;
    }
    if (value == null) {
      disk.remove(key);
    } else {
      disk[key] = value;
    }
    return true;
  }

  @override
  Future<bool> remove(String key) => _mutate(key, null);

  @override
  Future<bool> setBool(String key, bool value) => _mutate(key, value);

  @override
  Future<bool> setDouble(String key, double value) => _mutate(key, value);

  @override
  Future<bool> setInt(String key, int value) => _mutate(key, value);

  @override
  Future<bool> setString(String key, String value) => _mutate(key, value);

  @override
  Future<bool> setStringList(String key, List<String> value) =>
      _mutate(key, List<String>.from(value));

  @override
  Future<void> reload() async {
    reloadCount++;
    if (readDelay != null && !readDelay!.isCompleted) {
      await readDelay!.future;
    }
    if (throwOnReload) {
      throw StateError('Simulated SP reload exception');
    }
    _cache
      ..clear()
      ..addAll(disk);
  }

  @override
  Future<bool> clear() async {
    _cache.clear();
    disk.clear();
    return true;
  }

  @override
  Future<bool> commit() async => true;
}

SessionController _makeController({
  required SecureStorageService secureStorage,
  List<int>? notifications,
}) {
  return SessionController(
    apiServiceRef: () => null,
    authServiceRef: () => null,
    routerServiceRef: () => null,
    secureStorageServiceRef: () => secureStorage,
    httpClientManagerRef: () => HttpClientManager(),
    dashboardControllerRef: () => null,
    cancelThroughputTimer: () {},
    startThroughputTimer: () {},
    fetchDashboardData: ({bool force = false}) async {},
    initializeServices: () {},
    setLoadingState: (_) {},
    setErrorState: (_) {},
    notifyListeners: () {
      notifications?.add(notifications.length + 1);
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    AppState.instance.sessionControllerForTesting?.resetAppearanceForTesting();
  });

  tearDown(() async {
    AppState.instance.sessionControllerForTesting?.resetAppearanceForTesting();
  });

  group('AppearanceHexCodec', () {
    test(
      'normalizes valid hex inputs and rejects malformed without truncation',
      () {
        expect(AppearanceHexCodec.tryParseCanonical('#1a2b3c'), '#1A2B3C');
        expect(AppearanceHexCodec.tryParseCanonical('  #ff00aa  '), '#FF00AA');
        expect(AppearanceHexCodec.tryParseCanonical('00cc88'), '#00CC88');
        expect(
          AppearanceHexCodec.tryParseColor('#000000'),
          const Color(0xFF000000),
        );
        expect(AppearanceHexCodec.format(const Color(0xFF185FA7)), '#185FA7');

        final emptyRes = AppearanceHexCodec.validateInput('   ');
        expect(emptyRes.isValid, isFalse);
        expect(emptyRes.error, HexInputErrorReason.empty);

        final shortRes = AppearanceHexCodec.validateInput('#FFF');
        expect(shortRes.isValid, isFalse);
        expect(shortRes.error, HexInputErrorReason.shorthandNotAllowed);

        final short4Res = AppearanceHexCodec.validateInput('#12AB');
        expect(short4Res.isValid, isFalse);
        expect(short4Res.error, HexInputErrorReason.shorthandNotAllowed);

        final partialRes = AppearanceHexCodec.validateInput('#12ABC');
        expect(partialRes.isValid, isFalse);
        expect(partialRes.error, HexInputErrorReason.incomplete);

        final alphaRes = AppearanceHexCodec.validateInput('#FF112233');
        expect(alphaRes.isValid, isFalse);
        expect(alphaRes.error, HexInputErrorReason.alphaNotAllowed);

        final bareEight = AppearanceHexCodec.validateInput('11223344');
        expect(bareEight.isValid, isFalse);
        expect(bareEight.error, HexInputErrorReason.alphaNotAllowed);

        final oversized = AppearanceHexCodec.validateInput('#1122334455');
        expect(oversized.isValid, isFalse);
        expect(oversized.error, HexInputErrorReason.tooLong);

        final badChar = AppearanceHexCodec.validateInput('#12GG45');
        expect(badChar.isValid, isFalse);
        expect(badChar.error, HexInputErrorReason.invalidCharacters);

        // Oversized strings are never silently truncated
        expect(AppearanceHexCodec.tryParseCanonical('#11223344'), isNull);
      },
    );
  });

  group('Preference precedence, migration, and corruption tolerance', () {
    test(
      'precedence order: SP explicit > Secure explicit > SP legacy > Secure legacy',
      () async {
        final prefs1 = _ScriptedSharedPreferences(
          initialDisk: {
            'appThemePalette': 'openWrtMainline',
            'themeMode': 'dark',
            'customAccentHex': '#112233',
            'amoledPitchBlack': true,
          },
        );
        final sec1 = _FakeSecureStorageService(
          initialValues: {
            'appThemePalette': 'dynamicTheme',
            'useDynamicTheme': 'false',
            'themeMode': 'light',
          },
        );
        final c1 = _makeController(secureStorage: sec1)
          ..sharedPreferencesGetterForTesting = () async => prefs1;
        await c1.preHydratePreferences(prefs: prefs1);
        expect(c1.themePalette, AppThemePalette.openWrtMainline);
        expect(c1.themeMode, ThemeMode.dark);
        expect(c1.customAccentHex, '#112233');
        expect(c1.amoledPitchBlack, isTrue);

        // Secure explicit wins over SP legacy flag when SP explicit is absent
        final prefs2 = _ScriptedSharedPreferences(
          initialDisk: {'useDynamicTheme': true},
        );
        final sec2 = _FakeSecureStorageService(
          initialValues: {
            'appThemePalette': 'openWrtMainline',
            'themeMode': 'light',
          },
        );
        final c2 = _makeController(secureStorage: sec2)
          ..sharedPreferencesGetterForTesting = () async => prefs2;
        await c2.preHydratePreferences(prefs: prefs2);
        expect(c2.themePalette, AppThemePalette.openWrtMainline);
        expect(c2.themeMode, ThemeMode.light);
        expect(prefs2.disk['appThemePalette'], 'openWrtMainline');
        expect(prefs2.disk['themeMode'], 'light');

        // SP legacy flag beats secure legacy flag when both explicit keys absent
        final prefs3 = _ScriptedSharedPreferences(
          initialDisk: {'useDynamicTheme': false},
        );
        final sec3 = _FakeSecureStorageService(
          initialValues: {'useDynamicTheme': 'true'},
        );
        final c3 = _makeController(secureStorage: sec3)
          ..sharedPreferencesGetterForTesting = () async => prefs3;
        await c3.preHydratePreferences(prefs: prefs3);
        expect(c3.themePalette, AppThemePalette.amber);
      },
    );

    test(
      'retired palette IDs backfill to Amber while unknown future IDs are preserved untouched',
      () async {
        for (final retired in ['emerald', 'teal', 'indigo']) {
          final prefs = _ScriptedSharedPreferences(
            initialDisk: {'appThemePalette': retired},
          );
          final c = _makeController(secureStorage: _FakeSecureStorageService())
            ..sharedPreferencesGetterForTesting = () async => prefs;
          await c.preHydratePreferences(prefs: prefs);
          expect(c.themePalette, AppThemePalette.amber);
          expect(prefs.disk['appThemePalette'], 'amber');
          expect(prefs.disk['useDynamicTheme'], isFalse);
        }

        // Unknown future ID in SP stays preserved and stops fallback to secure
        final prefsFutureSp = _ScriptedSharedPreferences(
          initialDisk: {'appThemePalette': 'futureTheme99'},
        );
        final secFutureSp = _FakeSecureStorageService(
          initialValues: {'appThemePalette': 'dynamicTheme'},
        );
        final cFutureSp = _makeController(secureStorage: secFutureSp)
          ..sharedPreferencesGetterForTesting = () async => prefsFutureSp;
        await cFutureSp.preHydratePreferences(prefs: prefsFutureSp);
        expect(cFutureSp.themePalette, AppThemePalette.amber);
        expect(prefsFutureSp.disk['appThemePalette'], 'futureTheme99');

        // Unknown future ID ONLY in secure: memory falls back to Amber, SP stays absent, secure stays intact
        final prefsFutureSec = _ScriptedSharedPreferences(initialDisk: {});
        final secFutureSec = _FakeSecureStorageService(
          initialValues: {'appThemePalette': 'futureVault7'},
        );
        final cFutureSec = _makeController(secureStorage: secFutureSec)
          ..sharedPreferencesGetterForTesting = () async => prefsFutureSec;
        await cFutureSec.preHydratePreferences(prefs: prefsFutureSec);
        expect(cFutureSec.themePalette, AppThemePalette.amber);
        expect(prefsFutureSec.disk.containsKey('appThemePalette'), isFalse);
        expect(secFutureSec.store['appThemePalette'], 'futureVault7');

        // Explicit Amber user selection IS NOT treated as a no-op because SP lacks canonical 'amber'
        final committed = await cFutureSec.setThemePalette(
          AppThemePalette.amber,
        );
        expect(committed, isTrue);
        expect(prefsFutureSec.disk['appThemePalette'], 'amber');
        expect(secFutureSec.store['appThemePalette'], 'amber');
      },
    );

    test(
      'corrupted field types degrade per field and preserve valid siblings; unreadable secure storage prevents erroneous backfill',
      () async {
        final prefs = _ScriptedSharedPreferences(
          initialDisk: {
            'themeMode': 123, // wrong type
            'appThemePalette': true, // wrong type
            'customAccentHex': '#12345', // malformed string
            'amoledPitchBlack': 'yes', // wrong type
            'app_locale': 'ja',
          },
        );
        final sec = _FakeSecureStorageService(
          throwOnReadKeys: {'appThemePalette', 'themeMode'},
        );
        final c = _makeController(secureStorage: sec)
          ..sharedPreferencesGetterForTesting = () async => prefs;
        await c.preHydratePreferences(prefs: prefs);

        expect(c.themeMode, ThemeMode.system);
        expect(c.themePalette, AppThemePalette.amber);
        expect(c.customAccentHex, isNull);
        expect(c.amoledPitchBlack, isFalse);
        expect(c.locale, const Locale('ja'));

        // Now verify unreadable keystore when SP is empty does NOT backfill
        final emptyPrefs = _ScriptedSharedPreferences(initialDisk: {});
        final failingSec = _FakeSecureStorageService(
          throwOnReadKeys: {'appThemePalette', 'themeMode', 'useDynamicTheme'},
          initialValues: {'useDynamicTheme': 'true'},
        );
        final c2 = _makeController(secureStorage: failingSec)
          ..sharedPreferencesGetterForTesting = () async => emptyPrefs;
        await c2.preHydratePreferences(prefs: emptyPrefs);
        expect(c2.themePalette, AppThemePalette.amber);
        expect(emptyPrefs.disk.containsKey('appThemePalette'), isFalse);

        // Verify customAccentHex masked fallback clears malformed canonical SP on explicit null apply
        final prefsMaskedAccent = _ScriptedSharedPreferences(
          initialDisk: {'customAccentHex': 'not-a-hex'},
        );
        final c3 = _makeController(secureStorage: _FakeSecureStorageService())
          ..sharedPreferencesGetterForTesting = () async => prefsMaskedAccent;
        await c3.preHydratePreferences(prefs: prefsMaskedAccent);
        expect(c3.customAccentHex, isNull);
        final cleared = await c3.setCustomAccentHex(null);
        expect(cleared, isTrue);
        expect(prefsMaskedAccent.disk.containsKey('customAccentHex'), isFalse);
      },
    );
  });

  group('Startup hydration, races, and serialized canonical writes', () {
    test(
      'repeated AppState.preHydrate(prefs: ...) on same singleton loads new values',
      () async {
        SharedPreferences.setMockInitialValues({
          'themeMode': 'dark',
          'appThemePalette': 'openWrtMainline',
          'customAccentHex': '#2266AA',
          'amoledPitchBlack': true,
        });
        final prefsA = await SharedPreferences.getInstance();
        await AppState.preHydrate(prefs: prefsA);

        final appState = AppState.instance;
        expect(appState.themeMode, ThemeMode.dark);
        expect(appState.themePalette, AppThemePalette.openWrtMainline);
        expect(appState.customAccentHex, '#2266AA');
        expect(appState.amoledPitchBlack, isTrue);

        SharedPreferences.setMockInitialValues({
          'themeMode': 'light',
          'appThemePalette': 'dynamicTheme',
          'amoledPitchBlack': false,
        });
        final prefsB = await SharedPreferences.getInstance();
        await AppState.preHydrate(prefs: prefsB);

        expect(appState.themeMode, ThemeMode.light);
        expect(appState.themePalette, AppThemePalette.dynamicTheme);
        expect(appState.customAccentHex, isNull);
        expect(appState.amoledPitchBlack, isFalse);
      },
    );

    test(
      'slow startup read racing a newer user write cannot overwrite or backfill stale state',
      () async {
        final prefs = _ScriptedSharedPreferences(
          initialDisk: {'app_locale': 'de'},
        );
        final readGate = Completer<void>();
        final sec = _FakeSecureStorageService(
          initialValues: {'appThemePalette': 'dynamicTheme'},
        );
        // Stall secure storage read of appThemePalette by wrapping SecureStorageService
        final slowSec = _SlowReadSecureStorageService(
          delegate: sec,
          delayedKey: 'appThemePalette',
          delayCompleter: readGate,
        );
        final c = _makeController(secureStorage: slowSec)
          ..sharedPreferencesGetterForTesting = () async => prefs;

        final startupFuture = c.preHydratePreferences(prefs: prefs);
        // Allow preHydrate to enter slow secure read
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // User explicitly selects OpenWrt LuCI Bootstrap while startup read is stalled
        final writeOk = await c.setThemePalette(
          AppThemePalette.openWrtMainline,
        );
        expect(writeOk, isTrue);
        expect(c.themePalette, AppThemePalette.openWrtMainline);

        // Now unblock stale startup read
        readGate.complete();
        await startupFuture;

        expect(c.themePalette, AppThemePalette.openWrtMainline);
        expect(prefs.disk['appThemePalette'], 'openWrtMainline');
        expect(c.locale, const Locale('de'));
      },
    );

    test(
      'canonical write failures rollback via reload, ambiguous true read-back recovers, and reload failure blocks false no-op',
      () async {
        final prefs = _ScriptedSharedPreferences(
          initialDisk: {'themeMode': 'system'},
        );
        final c = _makeController(secureStorage: _FakeSecureStorageService())
          ..sharedPreferencesGetterForTesting = () async => prefs;
        await c.preHydratePreferences(prefs: prefs);

        // 1. False return without disk write -> reconciles via reload, returns false
        prefs.returnFalseOnWrite = true;
        expect(await c.setThemeMode(ThemeMode.dark), isFalse);
        expect(c.themeMode, ThemeMode.system);
        expect(prefs.get('themeMode'), 'system');
        expect(prefs.reloadCount, 1);

        // 2. Ambiguous false return where disk actually persisted -> reload confirms success!
        prefs.persistEvenWhenReturningFalse = true;
        expect(await c.setThemeMode(ThemeMode.dark), isTrue);
        expect(c.themeMode, ThemeMode.dark);

        // 3. Custom accent failure sets recoverable failure status & preserves previous accent
        prefs
          ..persistEvenWhenReturningFalse = false
          ..returnFalseOnWrite = false
          ..throwOnWrite = true
          ..throwOnReload = true;
        expect(await c.setCustomAccentHex('#00AA44'), isFalse);
        expect(c.customAccentHex, isNull);
        expect(c.lastCustomAccentSaveFailed, isTrue);
        expect(c.failedCustomAccentHex, '#00AA44');

        // 4. Subsequent recovery succeeds even when retrying same committed mode (not masked by stale _cache)
        prefs
          ..throwOnWrite = false
          ..throwOnReload = false;
        expect(await c.setCustomAccentHex('#00AA44'), isTrue);
        expect(c.customAccentHex, '#00AA44');
        expect(c.lastCustomAccentSaveFailed, isFalse);
        expect(c.failedCustomAccentHex, isNull);
      },
    );

    test(
      'mirror failures preserve canonical value and serialized writes keep mirrors ordered',
      () async {
        final sec = _FakeSecureStorageService(
          throwOnWriteKeys: {'useDynamicTheme'},
        );
        final prefs = _ScriptedSharedPreferences();
        final c = _makeController(secureStorage: sec)
          ..sharedPreferencesGetterForTesting = () async => prefs;
        await c.preHydratePreferences(prefs: prefs);

        final firstGate = Completer<void>();
        sec.onWrite = (key, value) async {
          if (key == 'appThemePalette' && value == 'openWrtMainline') {
            await firstGate.future;
          }
        };

        final f1 = c.setThemePalette(AppThemePalette.openWrtMainline);
        final f2 = c.setThemePalette(AppThemePalette.amber);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        firstGate.complete();

        expect(await f1, isTrue);
        expect(await f2, isTrue);
        expect(c.themePalette, AppThemePalette.amber);
        expect(prefs.disk['appThemePalette'], 'amber');
        expect(sec.store['appThemePalette'], 'amber');

        // setDynamicTheme(false) does not override openWrtMainline
        await c.setThemePalette(AppThemePalette.openWrtMainline);
        expect(await c.setDynamicTheme(false), isTrue);
        expect(c.themePalette, AppThemePalette.openWrtMainline);
        expect(await c.setDynamicTheme(true), isTrue);
        expect(c.themePalette, AppThemePalette.dynamicTheme);
        expect(await c.setDynamicTheme(false), isTrue);
        expect(c.themePalette, AppThemePalette.amber);

        // Disabling legacy dynamic theme while enable is still saving queues cleanly
        // after enable instead of prematurely returning true and leaving dynamic on.
        final toggleGate = Completer<void>();
        prefs.writeDelay = toggleGate;
        final enableFuture = c.setDynamicTheme(true);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        final disableFuture = c.setDynamicTheme(false);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        prefs.writeDelay = null;
        toggleGate.complete();
        expect(await enableFuture, isTrue);
        expect(await disableFuture, isTrue);
        expect(c.themePalette, AppThemePalette.amber);
        expect(prefs.disk['appThemePalette'], 'amber');
        expect(prefs.disk['useDynamicTheme'], isFalse);
      },
    );

    test(
      'biometric credential recovery does not wipe SharedPreferences appearance',
      () async {
        SharedPreferences.setMockInitialValues({
          'themeMode': 'dark',
          'appThemePalette': 'openWrtMainline',
          'customAccentHex': '#2A9D8F',
          'amoledPitchBlack': true,
        });
        await AppState.preHydrate();
        final sec = SecureStorageService();
        await sec.clearAllSecretsForBiometricRecovery();

        final freshPrefs = await SharedPreferences.getInstance();
        final freshController = _makeController(secureStorage: sec)
          ..sharedPreferencesGetterForTesting = () async => freshPrefs;
        await freshController.preHydratePreferences(prefs: freshPrefs);
        expect(freshController.themeMode, ThemeMode.dark);
        expect(freshController.themePalette, AppThemePalette.openWrtMainline);
        expect(freshController.customAccentHex, '#2A9D8F');
        expect(freshController.amoledPitchBlack, isTrue);
      },
    );
  });

  group('Material You dynamic color source and lifecycle', () {
    test(
      'core palette availability, accent fallback, unavailable clearing stale, and transient error/timeout retention',
      () async {
        final sec = _FakeSecureStorageService();
        final coreLight = ColorScheme.fromSeed(
          seedColor: const Color(0xFF0066CC),
          brightness: Brightness.light,
        );
        final coreDark = ColorScheme.fromSeed(
          seedColor: const Color(0xFF0066CC),
          brightness: Brightness.dark,
        );

        final c = _makeController(secureStorage: sec);
        c.dynamicColorFirstFrameWaitForTesting = const Duration(
          milliseconds: 50,
        );
        c.dynamicColorProbeTimeoutForTesting = const Duration(
          milliseconds: 120,
        );
        c.getCorePaletteOverrideForTesting = () async =>
            (light: coreLight, dark: coreDark);
        c.getAccentColorOverrideForTesting = () async => Colors.purple;

        expect(c.dynamicColorAvailability, DynamicColorAvailability.unknown);
        await c.refreshDynamicColors();
        expect(c.dynamicColorAvailability, DynamicColorAvailability.available);
        expect(c.preloadedLightDynamic, equals(coreLight));
        expect(c.preloadedDarkDynamic, equals(coreDark));

        // Transient error when both fail retains last authoritative available pair
        c.getCorePaletteOverrideForTesting = () async =>
            throw PlatformException(code: 'TRANSIENT');
        c.getAccentColorOverrideForTesting = () async => null;
        await c.refreshDynamicColors();
        expect(c.dynamicColorAvailability, DynamicColorAvailability.available);
        expect(c.preloadedLightDynamic, equals(coreLight));

        // Core palette throws, working OS accent fallback still succeeds
        c.getCorePaletteOverrideForTesting = () async =>
            throw PlatformException(code: 'CORE_UNSUPPORTED');
        c.getAccentColorOverrideForTesting = () async =>
            const Color(0xFF0F766E);
        await c.refreshDynamicColors();
        expect(c.dynamicColorAvailability, DynamicColorAvailability.available);
        expect(c.preloadedLightDynamic, isNot(equals(coreLight)));

        // Core null -> falls back to accent color
        c.getCorePaletteOverrideForTesting = () async => null;
        c.getAccentColorOverrideForTesting = () async =>
            const Color(0xFF2E7D32);
        await c.refreshDynamicColors();
        expect(c.dynamicColorAvailability, DynamicColorAvailability.available);
        expect(c.preloadedLightDynamic, isNot(equals(coreLight)));

        // Timeout retains last authoritative pair
        final stallCompleter =
            Completer<({ColorScheme light, ColorScheme dark})?>();
        c.dynamicColorProbeTimeoutForTesting = const Duration(milliseconds: 20);
        c.getCorePaletteOverrideForTesting = () => stallCompleter.future;
        c.getAccentColorOverrideForTesting = () async => null;
        await c.refreshDynamicColors();
        expect(c.dynamicColorAvailability, DynamicColorAvailability.available);

        // Both null -> unavailable clears stale pair
        c.dynamicColorProbeTimeoutForTesting = const Duration(
          milliseconds: 200,
        );
        c.getCorePaletteOverrideForTesting = () async => null;
        c.getAccentColorOverrideForTesting = () async => null;
        await c.refreshDynamicColors();
        expect(
          c.dynamicColorAvailability,
          DynamicColorAvailability.unavailable,
        );
        expect(c.preloadedLightDynamic, isNull);
        expect(c.preloadedDarkDynamic, isNull);

        c.disposeDynamicColorTimersForTesting();
      },
    );

    test(
      'coalescing duplicate startup probes, late publish after waitLimit, and out-of-order supersession',
      () async {
        final notifications = <int>[];
        final c =
            _makeController(
                secureStorage: _FakeSecureStorageService(),
                notifications: notifications,
              )
              ..dynamicColorFirstFrameWaitForTesting = const Duration(
                milliseconds: 15,
              )
              ..dynamicColorProbeTimeoutForTesting = const Duration(
                milliseconds: 200,
              );

        var callCount = 0;
        final startupGate =
            Completer<({ColorScheme light, ColorScheme dark})?>();
        c.getCorePaletteOverrideForTesting = () {
          callCount++;
          return startupGate.future;
        };
        c.getAccentColorOverrideForTesting = () async => null;

        // Two overlapping startup probes in same generation coalesce to 1 call
        await Future.wait([
          c.refreshDynamicColors(
            isStartup: true,
            waitLimit: const Duration(milliseconds: 15),
          ),
          c.refreshDynamicColors(
            isStartup: true,
            waitLimit: const Duration(milliseconds: 15),
          ),
        ]);
        expect(callCount, 1);
        expect(c.dynamicColorAvailability, DynamicColorAvailability.unknown);

        final lateLight = ColorScheme.fromSeed(seedColor: Colors.teal);
        final lateDark = ColorScheme.fromSeed(
          seedColor: Colors.teal,
          brightness: Brightness.dark,
        );
        startupGate.complete((light: lateLight, dark: lateDark));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(c.dynamicColorAvailability, DynamicColorAvailability.available);
        expect(c.preloadedLightDynamic, equals(lateLight));

        // Resume probe supersedes an older stalled resume probe even if older returns later
        final oldStalled =
            Completer<({ColorScheme light, ColorScheme dark})?>();
        final newLight = ColorScheme.fromSeed(seedColor: Colors.indigo);
        final newDark = ColorScheme.fromSeed(
          seedColor: Colors.indigo,
          brightness: Brightness.dark,
        );
        var seq = 0;
        c.getCorePaletteOverrideForTesting = () {
          seq++;
          return seq == 1
              ? oldStalled.future
              : Future.value((light: newLight, dark: newDark));
        };

        final oldFuture = c.refreshDynamicColors();
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await c.refreshDynamicColors();
        expect(c.preloadedLightDynamic, equals(newLight));

        // Late stale result must NOT overwrite newer resume result
        oldStalled.complete((
          light: ColorScheme.fromSeed(seedColor: Colors.pink),
          dark: ColorScheme.fromSeed(
            seedColor: Colors.pink,
            brightness: Brightness.dark,
          ),
        ));
        await oldFuture;
        expect(c.preloadedLightDynamic, equals(newLight));

        c.disposeDynamicColorTimersForTesting();
      },
    );
  });
}

class _SlowReadSecureStorageService extends SecureStorageService {
  _SlowReadSecureStorageService({
    required this.delegate,
    required this.delayedKey,
    required this.delayCompleter,
  });

  final SecureStorageService delegate;
  final String delayedKey;
  final Completer<void> delayCompleter;

  @override
  Future<SecureStorageReadResult> readValueWithStatus(String key) async {
    if (key == delayedKey && !delayCompleter.isCompleted) {
      await delayCompleter.future;
    }
    return delegate.readValueWithStatus(key);
  }

  @override
  Future<String?> readValue(String key) => delegate.readValue(key);

  @override
  Future<void> writeValue(String key, String value) =>
      delegate.writeValue(key, value);
}
