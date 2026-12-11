// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/ssh_console/controllers/ssh_console_controller.dart';
import 'package:yet_another_luci_app/modules/ssh_console/screens/ssh_console_screen.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/biometric_auth_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_persistent_session_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_auth_service.dart';
import 'package:yet_another_luci_app/services/mock_biometric_auth_service.dart';
import 'package:yet_another_luci_app/services/mock_ssh_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/services/service_factory.dart';
import 'package:yet_another_luci_app/services/ssh_persistent_session.dart';
import 'package:yet_another_luci_app/state/app_state.dart';

import 'helpers/loopback_ssh_server.dart';

const String _loopbackHostKeyPem = '''-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
QyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNAAAAJCCEeJHghHi
RwAAAAtzc2gtZWQyNTUxOQAAACDcsVOz6DZneKzuO1zxZ3dFzknaystztf/z9ov7MANFNA
AAAEAHTBETGbJscDqf6pHaYZsq66/ltg1g5XwwCjG6IozQiNyxU7PoNmd4rO47XPFnd0XO
SdrKy3O1//P2i/swA0U0AAAACXRlc3RAeWFsYQECAwQ=
-----END OPENSSH PRIVATE KEY-----''';

class _ControlledPersistentSession
    implements ISshConfigurablePersistentSession {
  final StreamController<String> _outputCtrl =
      StreamController<String>.broadcast();
  SshSessionStatus _status = SshSessionStatus.disconnected;
  final List<String> sentRaw = [];
  final List<(int, int)> resizes = [];
  int disconnectCalls = 0;

  @override
  Stream<String> get outputStream => _outputCtrl.stream;

  @override
  SshSessionStatus get status => _status;

  @override
  bool get isConnected => _status == SshSessionStatus.connected;

  @override
  Future<SshConnectResult> connect({
    required String host,
    required String username,
    required String password,
    int port = 22,
    Duration connectTimeout = const Duration(seconds: 15),
  }) async {
    _status = SshSessionStatus.connected;
    return const SshConnectResult(status: SshSessionStatus.connected);
  }

  @override
  Future<SshConnectResult> connectWithConfig({
    required String host,
    required String username,
    required String password,
    int port = 22,
    Duration connectTimeout = const Duration(seconds: 15),
    SshAuthOptions authOptions = const SshAuthOptions.password(),
    bool Function()? isCancelled,
  }) => connect(
    host: host,
    username: username,
    password: password,
    port: port,
    connectTimeout: connectTimeout,
  );

  void emitOutput(String chunk) => _outputCtrl.add(chunk);

  void simulateRemoteExit() {
    _status = SshSessionStatus.disconnected;
    _outputCtrl.add('\r\n[Session ended]\r\n');
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    _status = SshSessionStatus.disconnected;
  }

  @override
  void resizeTerminal(int width, int height) => resizes.add((width, height));

  @override
  void sendArrowDown() => sendBytes([0x1B, 0x5B, 0x42]);

  @override
  void sendArrowLeft() => sendBytes([0x1B, 0x5B, 0x44]);

  @override
  void sendArrowRight() => sendBytes([0x1B, 0x5B, 0x43]);

  @override
  void sendArrowUp() => sendBytes([0x1B, 0x5B, 0x41]);

  @override
  void sendBackspace() => sendBytes([0x7F]);

  @override
  void sendBytes(List<int> bytes) => sentRaw.add(String.fromCharCodes(bytes));

  @override
  void sendCtrlC() => sendBytes([3]);

  @override
  void sendCtrlZ() => sendBytes([0x1A]);

  @override
  void sendEscape() => sendBytes([0x1B]);

  @override
  void sendInput(String input) => sendRaw('$input\r');

  @override
  void sendNewline() => sendBytes([0x0D]);

  @override
  void sendRaw(String text) => sentRaw.add(text);

  @override
  void sendTab() => sendBytes([0x09]);
}

class _StubAuth extends MockAuthService {
  @override
  String? get sysauth => 'sid_terminal_test';

  @override
  bool get isAuthenticated => true;
}

class _FastDropbearApi implements IApiService {
  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
    if (object == 'uci' && method == 'get' && params?['config'] == 'dropbear') {
      return [
        0,
        {
          'values': {
            'cfg01': {'.type': 'dropbear', 'enable': '1', 'Port': '22'},
          },
        },
      ];
    }
    return [4];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SessionSequenceFactory extends ProductionServiceFactory {
  final List<_ControlledPersistentSession> createdSessions = [];

  @override
  ISshPersistentSession createSshPersistentSession() {
    final s = _ControlledPersistentSession();
    createdSessions.add(s);
    return s;
  }

  @override
  ISshService createSshService() => MockSshService();

  @override
  IApiService createApiService() => _FastDropbearApi();

  @override
  IAuthService createAuthService() => _StubAuth();

  @override
  IBiometricAuthService createBiometricAuthService() =>
      MockBiometricAuthService();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RealSshPersistentSession Incremental UTF-8 Decoding', () {
    test(
      'decodes accented characters, CJK, box-drawing, 4-byte emoji, and ANSI split across byte boundaries cleanly',
      () async {
        final session = RealSshPersistentSession();
        final stdoutCtrl = StreamController<Uint8List>();
        final stderrCtrl = StreamController<Uint8List>();
        final received = <String>[];
        final sub = session.outputStream.listen(received.add);
        addTearDown(() async {
          await sub.cancel();
          await stdoutCtrl.close();
          await stderrCtrl.close();
          await session.disconnect();
        });

        await session.attachShellStreamsForTesting(
          stdout: stdoutCtrl.stream,
          stderr: stderrCtrl.stream,
        );

        const expected =
            '\x1B[32m┌──┬──┐\r\n'
            '│café │中文 │\r\n'
            '│naïve│日本語│\r\n'
            '│résumé│🚀✨ │\r\n'
            '└──┴──┘\x1B[0m\r\n';
        final encoded = utf8.encode(expected);

        // Emit one byte at a time across packet boundaries
        for (final b in encoded) {
          stdoutCtrl.add(Uint8List.fromList([b]));
          await Future<void>.delayed(Duration.zero);
        }

        expect(received.join(), expected);
      },
    );

    test(
      'maintains independent stdout and stderr decoders while tolerating malformed bytes and EOF truncation',
      () async {
        final session = RealSshPersistentSession();
        final stdoutCtrl = StreamController<Uint8List>();
        final stderrCtrl = StreamController<Uint8List>();
        final received = <String>[];
        final sub = session.outputStream.listen(received.add);
        addTearDown(() async {
          await sub.cancel();
          if (!stdoutCtrl.isClosed) await stdoutCtrl.close();
          if (!stderrCtrl.isClosed) await stderrCtrl.close();
          await session.disconnect();
        });

        await session.attachShellStreamsForTesting(
          stdout: stdoutCtrl.stream,
          stderr: stderrCtrl.stream,
        );

        // Split '中' (0xE4 0xB8 0xAD) across stdout chunks while stderr sends
        // split '┌' (0xE2 0x94 0x8C) and a malformed byte 0xFF in between.
        stdoutCtrl.add(Uint8List.fromList([0xE4]));
        stderrCtrl.add(Uint8List.fromList([0xE2]));
        await Future<void>.delayed(Duration.zero);

        stderrCtrl.add(Uint8List.fromList([0x94, 0x8C, 0xFF]));
        stdoutCtrl.add(Uint8List.fromList([0xB8]));
        await Future<void>.delayed(Duration.zero);

        stdoutCtrl.add(Uint8List.fromList([0xAD]));
        // Invalid prefix followed by valid ASCII, then truncated byte at EOF
        stdoutCtrl.add(Uint8List.fromList([0xE4, 0x41, 0xE6]));
        await Future<void>.delayed(Duration.zero);

        await stdoutCtrl.close();
        await Future<void>.delayed(Duration.zero);

        final combined = received.join();
        expect(combined, contains('中'));
        expect(combined, contains('┌\uFFFD'));
        expect(combined, contains('\uFFFDA'));
        expect(combined, endsWith('\uFFFD\r\n[Session ended]\r\n'));
      },
    );

    test(
      'retires decoders and subscriptions on disconnect/replace without emitting stale bytes or U+FFFD',
      () async {
        final session = RealSshPersistentSession();
        final oldOut = StreamController<Uint8List>();
        final oldErr = StreamController<Uint8List>();
        final newOut = StreamController<Uint8List>();
        final newErr = StreamController<Uint8List>();
        final received = <String>[];
        final sub = session.outputStream.listen(received.add);
        addTearDown(() async {
          await sub.cancel();
          if (!oldOut.isClosed) await oldOut.close();
          if (!oldErr.isClosed) await oldErr.close();
          if (!newOut.isClosed) await newOut.close();
          if (!newErr.isClosed) await newErr.close();
          await session.disconnect();
        });

        await session.attachShellStreamsForTesting(
          stdout: oldOut.stream,
          stderr: oldErr.stream,
        );

        // Leave incomplete 3-byte UTF-8 prefix in old stdout & stderr decoders
        oldOut.add(Uint8List.fromList([0xE4, 0xB8]));
        oldErr.add(Uint8List.fromList([0xE2, 0x94]));
        await Future<void>.delayed(Duration.zero);
        expect(received, isEmpty);

        // Replace with new shell streams (calls disconnect() internally)
        await session.attachShellStreamsForTesting(
          stdout: newOut.stream,
          stderr: newErr.stream,
        );
        await Future<void>.delayed(Duration.zero);
        // Must NOT flush stale U+FFFD from retired connection
        expect(received, isEmpty);

        if (!oldOut.isClosed) {
          oldOut.add(Uint8List.fromList(utf8.encode('LATE_OLD_DATA')));
        }
        newOut.add(Uint8List.fromList(utf8.encode('é_NEW_OK')));
        await Future<void>.delayed(Duration.zero);

        expect(received.join(), 'é_NEW_OK');
      },
    );

    test(
      'loopback SSH2 shell preserves accented, CJK, box-drawing, and ANSI output cleanly',
      () async {
        final hostKey =
            SSHKeyPair.fromPem(_loopbackHostKeyPem).first
                as OpenSSHEd25519KeyPair;
        final server = await LoopbackSshServer.start(hostKey: hostKey);
        server.shellWelcome = '\x1B[36m┌─ café 中文 ─┐\x1B[0m\r\n';
        addTearDown(() => server.close());

        final session = RealSshPersistentSession();
        final chunks = <String>[];
        final sub = session.outputStream.listen(chunks.add);
        addTearDown(() async {
          await sub.cancel();
          await session.disconnect();
        });

        final res = await session.connect(
          host: '127.0.0.1',
          username: 'root',
          password: 'password',
          port: server.port,
        );
        expect(res.status, SshSessionStatus.connected);

        for (var i = 0; i < 40 && !chunks.join().contains('café 中文'); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(chunks.join(), contains('\x1B[36m┌─ café 中文 ─┐\x1B[0m'));
      },
    );
  });

  group('SshConsoleController & TerminalView Scrollback Optimization', () {
    late _SessionSequenceFactory factory;
    late model.Router router;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      PackageInfo.setMockInitialValues(
        appName: 'YALA',
        packageName: 'com.nightcode.yala',
        version: '2.2.5',
        buildNumber: '220',
        buildSignature: '',
      );
      SecureStorageService.resetSshStorageStateForTesting();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.getData') {
              return const <String, dynamic>{'text': ''};
            }
            if (call.method == 'Clipboard.hasStrings') {
              return const <String, dynamic>{'value': false};
            }
            return null;
          });

      final appState = AppState.instance;
      await appState.initializationFuture;
      await appState.logout();
      await appState.routerService?.clearAllRouters();
      await appState.setReviewerMode(false);

      factory = _SessionSequenceFactory();
      ServiceContainer.instance.setFactory(factory);

      appState.setBiometricPreferencesForTesting(const BiometricPreferences());
      appState.setApiServiceForTesting(_FastDropbearApi());
      appState.setAuthServiceForTesting(_StubAuth());
      appState.setSshServiceForTesting(MockSshService());
      appState.setBiometricAuthServiceForTesting(MockBiometricAuthService());
      appState.resetSshCachesForTesting();

      router = model.Router(
        id: 'router_term_perf',
        ipAddress: '10.0.0.100',
        username: 'root',
        password: 'pw',
        useHttps: false,
        lastKnownHostname: 'PerfRouter',
      );
      appState.setSelectedRouterForTesting(router);
      appState.routerService?.setSelectedRouterInMemory(router);
    });

    tearDown(() async {
      AppState.instance.cancelThroughputTimer();
      AppState.instance.setSelectedRouterForTesting(null);
      ServiceContainer.configure(reviewerMode: false);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    test(
      'normal streaming preserves ordering & 2000-line scrollback with zero full-buffer serialization or per-chunk state copies',
      () async {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final stateEmissions = <SshTerminalState>[];
        final sub = container.listen(
          sshConsoleControllerProvider(router.id),
          (_, next) => stateEmissions.add(next),
        );
        addTearDown(sub.close);

        final controller = container.read(
          sshConsoleControllerProvider(router.id).notifier,
        );

        for (var i = 0; i < 30; i++) {
          if (controller.state.sessionStatus == SshSessionStatus.connected) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(controller.state.sessionStatus, SshSessionStatus.connected);
        expect(controller.terminal.maxLines, 2000);
        expect(controller.fullBufferSerializationCountForTesting, 0);

        final session = factory.createdSessions.single;
        final emissionsBeforeStream = stateEmissions.length;

        // Stream 2400 ordered lines across 600 chunks (beyond maxLines 2000)
        for (var chunkIdx = 0; chunkIdx < 600; chunkIdx++) {
          final b = chunkIdx * 4;
          session.emitOutput(
            'line $b: café 中文\r\n'
            'line ${b + 1}: ┌─┐\r\n'
            'line ${b + 2}: ok\r\n'
            'line ${b + 3}: 🚀\r\n',
          );
        }
        await Future<void>.delayed(Duration.zero);

        expect(controller.fullBufferSerializationCountForTesting, 0);
        expect(stateEmissions.length, emissionsBeforeStream);
        expect(
          controller.terminal.buffer.lines.length,
          lessThanOrEqualTo(2000),
        );

        // Explicit Copy All (getAllText) generates text only when requested
        final allText = controller.getAllText();
        expect(controller.fullBufferSerializationCountForTesting, 1);
        expect(allText, contains('line 2399: 🚀'));
        expect(allText, isNot(contains('line 0:')));

        final idx2396 = allText.indexOf('line 2396:');
        final idx2397 = allText.indexOf('line 2397:');
        final idx2399 = allText.indexOf('line 2399:');
        expect(idx2396, greaterThanOrEqualTo(0));
        expect(idx2397, greaterThan(idx2396));
        expect(idx2399, greaterThan(idx2397));

        // Reconnect clears & retires old session so late chunks do not leak
        await controller.reconnect();
        final secondSession = factory.createdSessions[1];
        expect(session.disconnectCalls, greaterThanOrEqualTo(1));

        session.emitOutput('ZOMBIE_OLD_OUTPUT\r\n');
        secondSession.emitOutput('FRESH_RECONNECT_OK\r\n');
        await Future<void>.delayed(Duration.zero);

        final postReconnectText = controller.getAllText();
        expect(postReconnectText, contains('FRESH_RECONNECT_OK'));
        expect(postReconnectText, isNot(contains('ZOMBIE_OLD_OUTPUT')));

        // Remote EOF updates sessionStatus once
        final countBeforeEof = stateEmissions.length;
        secondSession.simulateRemoteExit();
        await Future<void>.delayed(Duration.zero);
        expect(controller.state.sessionStatus, SshSessionStatus.disconnected);
        expect(stateEmissions.length, countBeforeEof + 1);
      },
    );

    testWidgets(
      'SshConsoleScreen avoids surrounding widget rebuilds during output streaming while Copy All, arrows, and Clear work',
      (tester) async {
        String? copiedClipboardText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>;
                copiedClipboardText = args['text'] as String?;
                return null;
              }
              if (call.method == 'Clipboard.hasStrings') {
                return const <String, dynamic>{'value': true};
              }
              return null;
            });

        await tester.pumpWidget(
          const ProviderScope(
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: SshConsoleScreen(biometricallyVerified: true),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final container = ProviderScope.containerOf(
          tester.element(find.byType(SshConsoleScreen)),
        );
        final controller = container.read(
          sshConsoleControllerProvider(router.id).notifier,
        );
        expect(controller.state.sessionStatus, SshSessionStatus.connected);

        var riverpodNotifications = 0;
        final sub = container.listen(
          sshConsoleControllerProvider(router.id),
          (_, _) => riverpodNotifications++,
        );
        addTearDown(sub.close);

        final session = factory.createdSessions.single;

        for (var i = 0; i < 120; i++) {
          session.emitOutput('pkg[$i] ┌─ café 中文 ─┐\r\n');
        }
        await tester.pump();

        expect(riverpodNotifications, 0);
        expect(controller.fullBufferSerializationCountForTesting, 0);

        await tester.tap(find.byIcon(Icons.keyboard_arrow_up_rounded));
        await tester.pump();
        expect(session.sentRaw, isNotEmpty);

        await tester.tap(find.byIcon(Icons.copy_all_outlined));
        await tester.pump();
        expect(controller.fullBufferSerializationCountForTesting, 1);
        expect(copiedClipboardText, contains('pkg[119] ┌─ café 中文 ─┐'));

        await tester.tap(find.byIcon(Icons.delete_sweep_outlined));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(FilledButton),
          ),
        );
        await tester.pumpAndSettle();
        expect(controller.getAllText(), isNot(contains('pkg[119]')));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(minutes: 2));
      },
    );

    test(
      'benchmark: streaming without per-chunk getAllText is substantially faster than legacy per-chunk serialization at 2000 lines',
      () async {
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final sub = container.listen(
          sshConsoleControllerProvider(router.id),
          (_, _) {},
        );
        addTearDown(sub.close);
        final controller = container.read(
          sshConsoleControllerProvider(router.id).notifier,
        );
        for (var i = 0; i < 30; i++) {
          if (controller.state.sessionStatus == SshSessionStatus.connected) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }

        final session = factory.createdSessions.single;
        final transcript = List<String>.generate(
          400,
          (i) => 'row-$i: 0123456789abcdef ┌──┬──┐ café 中文 [${i * 10}]\r\n',
        );

        // Pre-warm terminal to full 2000-line scrollback capacity
        for (var i = 0; i < 5; i++) {
          for (final line in transcript) {
            session.emitOutput(line);
          }
        }
        await Future<void>.delayed(Duration.zero);

        final fastSw = Stopwatch()..start();
        for (final line in transcript) {
          session.emitOutput(line);
        }
        await Future<void>.delayed(Duration.zero);
        fastSw.stop();
        expect(controller.fullBufferSerializationCountForTesting, 0);

        final legacySw = Stopwatch()..start();
        var legacyCharsAllocated = 0;
        for (final line in transcript) {
          controller.terminal.write(line);
          legacyCharsAllocated += controller.getAllText().length;
        }
        legacySw.stop();

        expect(legacyCharsAllocated, greaterThan(1000000));
        expect(
          fastSw.elapsedMicroseconds,
          lessThan(legacySw.elapsedMicroseconds),
        );
      },
    );
  });
}
