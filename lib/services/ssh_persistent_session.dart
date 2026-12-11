// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import '../utils/logger.dart';
import '../utils/ssh_key_validator.dart';
import '../utils/ssh_network_auth_watchdog.dart';
import '../utils/ssh_target_helper.dart';
import 'interfaces/ssh_persistent_session_interface.dart';
import 'interfaces/ssh_service_interface.dart';

class _ImmediateStringSink extends StringConversionSinkBase {
  _ImmediateStringSink(this._onChunk);

  final void Function(String text) _onChunk;
  bool _closed = false;

  @override
  void add(String str) {
    if (_closed || str.isEmpty) return;
    _onChunk(str);
  }

  @override
  void addSlice(String str, int start, int end, bool isLast) {
    if (!_closed && end > start) {
      _onChunk(
        start == 0 && end == str.length ? str : str.substring(start, end),
      );
    }
    if (isLast) {
      _closed = true;
    }
  }

  @override
  void close() {
    _closed = true;
  }
}

class _IncrementalUtf8Decoder {
  _IncrementalUtf8Decoder(void Function(String text) onText)
    : _byteSink = const Utf8Decoder(
        allowMalformed: true,
      ).startChunkedConversion(_ImmediateStringSink(onText));

  final ByteConversionSink _byteSink;
  bool _retired = false;

  void add(List<int> bytes) {
    if (_retired || bytes.isEmpty) return;
    _byteSink.add(bytes);
  }

  void finish() {
    if (_retired) return;
    _retired = true;
    _byteSink.close();
  }

  void retireWithoutFlush() {
    _retired = true;
  }
}

class RealSshPersistentSession
    implements ISshConfigurablePersistentSession, ISshLivenessCheckableSession {
  SSHSocket? _socket;
  SSHClient? _client;
  SSHSession? _shell;
  SshNetworkAuthWatchdog? _activeWatchdog;
  StreamSubscription<Uint8List>? _stdoutSub;
  StreamSubscription<Uint8List>? _stderrSub;
  _IncrementalUtf8Decoder? _stdoutDecoder;
  _IncrementalUtf8Decoder? _stderrDecoder;
  int _connectGeneration = 0;

  final StreamController<String> _outputController =
      StreamController<String>.broadcast();

  SshSessionStatus _status = SshSessionStatus.disconnected;

  @override
  Stream<String> get outputStream => _outputController.stream;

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
  }) {
    return connectWithConfig(
      host: host,
      username: username,
      password: password,
      port: port,
      connectTimeout: connectTimeout,
      authOptions: const SshAuthOptions.password(),
    );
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
  }) async {
    await disconnect();
    final attemptGen = ++_connectGeneration;

    bool stale() =>
        attemptGen != _connectGeneration || (isCancelled?.call() ?? false);

    if (stale()) {
      _status = SshSessionStatus.disconnected;
      return const SshConnectResult(
        status: SshSessionStatus.disconnected,
        errorMessage: 'Connection cancelled.',
      );
    }

    final cleanHost = SshTargetHelper.extractHost(host);
    if (cleanHost.isEmpty || !SshProfileConfig.isValidPort(port)) {
      _status = SshSessionStatus.connectionFailed;
      return const SshConnectResult(
        status: SshSessionStatus.connectionFailed,
        errorType: SshTransportErrorType.unknown,
        errorMessage: 'Invalid SSH host or port.',
      );
    }

    if (authOptions.authMethod == SshAuthMethod.keyboardInteractive &&
        (!authOptions.isForegroundInteractive ||
            authOptions.onKeyboardInteractive == null)) {
      _status = SshSessionStatus.authFailed;
      return const SshConnectResult(
        status: SshSessionStatus.authFailed,
        errorType: SshTransportErrorType.interactiveInputRequired,
        errorMessage: 'Keyboard-interactive authentication is unavailable.',
      );
    }

    _status = SshSessionStatus.connecting;
    SSHSocket? localSocket;
    SSHClient? localClient;
    SshNetworkAuthWatchdog? watchdog;

    bool combinedCancelled() =>
        stale() || (authOptions.isCancelled?.call() ?? false);

    Future<void> abortActiveTransport() async {
      await _closeResources(localSocket, localClient, null);
    }

    watchdog = SshNetworkAuthWatchdog(
      networkTimeout: connectTimeout,
      onAbortConnection: abortActiveTransport,
      isCancelled: combinedCancelled,
      cancelSignal: authOptions.cancelSignal,
      onCancelPendingPrompts: authOptions.onCancelPendingPrompts,
    );
    _activeWatchdog = watchdog;

    try {
      List<SSHIdentity>? identities;
      if (authOptions.authMethod == SshAuthMethod.publicKey ||
          authOptions.authMethod ==
              SshAuthMethod.publicKeyWithPasswordFallback) {
        final pem = authOptions.privateKeyPem?.trim() ?? '';
        if (pem.isEmpty) {
          _status = SshSessionStatus.authFailed;
          return const SshConnectResult(
            status: SshSessionStatus.authFailed,
            errorType: SshTransportErrorType.authenticationFailed,
            errorMessage: 'No SSH private key configured for this profile.',
          );
        }
        try {
          identities = await SshKeyValidator.decodeKeyPairsAsync(
            pem,
            passphrase: authOptions.keyPassphrase,
            timeout: connectTimeout,
            isCancelled: combinedCancelled,
            cancelSignal: authOptions.cancelSignal,
          );
        } on SshKeyCancelledException {
          _status = SshSessionStatus.disconnected;
          return const SshConnectResult(
            status: SshSessionStatus.disconnected,
            errorMessage: 'Connection cancelled.',
          );
        } on SshKeyDecodeException catch (e) {
          _status = SshSessionStatus.authFailed;
          return SshConnectResult(
            status: SshSessionStatus.authFailed,
            errorType: SshTransportErrorType.authenticationFailed,
            errorMessage: e.message,
          );
        }
      }

      if (combinedCancelled()) {
        _status = SshSessionStatus.disconnected;
        return const SshConnectResult(
          status: SshSessionStatus.disconnected,
          errorMessage: 'Connection cancelled.',
        );
      }

      localSocket = await watchdog.guardSocketConnect(
        SSHSocket.connect(cleanHost, port, timeout: connectTimeout),
      );
      if (combinedCancelled() || watchdog.isRetired) {
        await _closeResources(localSocket, null, null);
        _status = SshSessionStatus.disconnected;
        return const SshConnectResult(
          status: SshSessionStatus.disconnected,
          errorMessage: 'Connection cancelled.',
        );
      }
      _socket = localSocket;

      var passwordSubmitted = false;
      String? boundedPasswordRequest() {
        if (combinedCancelled() || passwordSubmitted || password.isEmpty) {
          return null;
        }
        passwordSubmitted = true;
        return password;
      }

      final SSHPasswordRequestHandler? passwordHandler;
      switch (authOptions.authMethod) {
        case SshAuthMethod.password:
          passwordHandler = boundedPasswordRequest;
          break;
        case SshAuthMethod.publicKeyWithPasswordFallback:
          passwordHandler = password.isNotEmpty ? boundedPasswordRequest : null;
          break;
        case SshAuthMethod.publicKey:
        case SshAuthMethod.keyboardInteractive:
          passwordHandler = null;
          break;
      }

      localClient = SSHClient(
        localSocket,
        username: username,
        identities: identities,
        onVerifyHostKey: (type, fingerprint) {
          // Accept host keys (including rotated server keys) per LAN posture
          // while advancing handshake -> auth wait timer on KEX completion.
          watchdog?.onHandshakeComplete();
          return true;
        },
        onPasswordRequest: passwordHandler,
        onUserInfoRequest:
            authOptions.authMethod == SshAuthMethod.keyboardInteractive
            ? (req) => watchdog!.handleUserInfoRequest(
                req,
                authOptions.onKeyboardInteractive,
              )
            : null,
        // Secrets are never logged.
      );
      _client = localClient;

      if (authOptions.authMethod == SshAuthMethod.keyboardInteractive) {
        await watchdog.awaitAuthenticated(localClient);
      } else {
        await watchdog.guardChannelOperation(
          localClient.authenticated,
          deadline: connectTimeout,
        );
      }

      if (combinedCancelled() || watchdog.isRetired) {
        await _closeResources(localSocket, localClient, null);
        _status = SshSessionStatus.disconnected;
        return const SshConnectResult(
          status: SshSessionStatus.disconnected,
          errorMessage: 'Connection cancelled.',
        );
      }

      final localShell = await watchdog.guardChannelOperation(
        localClient.shell(
          pty: const SSHPtyConfig(
            type: 'xterm-256color',
            width: 80,
            height: 24,
          ),
        ),
        deadline: connectTimeout,
      );

      if (combinedCancelled() || watchdog.isRetired) {
        await _closeResources(localSocket, localClient, localShell);
        _status = SshSessionStatus.disconnected;
        return const SshConnectResult(
          status: SshSessionStatus.disconnected,
          errorMessage: 'Connection cancelled.',
        );
      }

      _shell = localShell;

      _attachShellStreams(localShell.stdout, localShell.stderr, attemptGen);

      _status = SshSessionStatus.connected;
      return const SshConnectResult(status: SshSessionStatus.connected);
    } on SshAuthCancelledException catch (e) {
      await _closeResources(localSocket, localClient, null);
      if (e.isUserCancelled && !combinedCancelled()) {
        _status = SshSessionStatus.authFailed;
        return const SshConnectResult(
          status: SshSessionStatus.authFailed,
          errorType: SshTransportErrorType.authenticationFailed,
          errorMessage: 'Authentication cancelled.',
        );
      }
      _status = SshSessionStatus.disconnected;
      return const SshConnectResult(
        status: SshSessionStatus.disconnected,
        errorMessage: 'Connection cancelled.',
      );
    } on SSHAuthFailError catch (e) {
      await _closeResources(localSocket, localClient, null);
      if (combinedCancelled()) {
        _status = SshSessionStatus.disconnected;
        return const SshConnectResult(
          status: SshSessionStatus.disconnected,
          errorMessage: 'Connection cancelled.',
        );
      }
      _status = SshSessionStatus.authFailed;
      Logger.warning('SSH auth failed for $username@$cleanHost:$port: $e');
      final msg = switch (authOptions.authMethod) {
        SshAuthMethod.publicKey =>
          'Authentication failed — server rejected the private key',
        SshAuthMethod.publicKeyWithPasswordFallback =>
          'Authentication failed — private key and password rejected',
        SshAuthMethod.keyboardInteractive =>
          'Authentication failed — challenge rejected or method unsupported',
        SshAuthMethod.password =>
          'Authentication failed — check router password',
      };
      return SshConnectResult(
        status: SshSessionStatus.authFailed,
        errorType: SshTransportErrorType.authenticationFailed,
        errorMessage: msg,
      );
    } on SSHAuthAbortError catch (e) {
      await _closeResources(localSocket, localClient, null);
      if (combinedCancelled()) {
        _status = SshSessionStatus.disconnected;
        return const SshConnectResult(
          status: SshSessionStatus.disconnected,
          errorMessage: 'Connection cancelled.',
        );
      }
      _status = SshSessionStatus.connectionFailed;
      Logger.warning('SSH auth aborted for $username@$cleanHost:$port: $e');
      return const SshConnectResult(
        status: SshSessionStatus.connectionFailed,
        errorType: SshTransportErrorType.authenticationAborted,
        errorMessage:
            'Authentication aborted — connection dropped during handshake',
      );
    } on SocketException catch (e) {
      await _closeResources(localSocket, localClient, null);
      if (combinedCancelled()) {
        _status = SshSessionStatus.disconnected;
        return const SshConnectResult(
          status: SshSessionStatus.disconnected,
          errorMessage: 'Connection cancelled.',
        );
      }
      _status = SshSessionStatus.connectionFailed;
      final errorType = SshTransportErrorTypeX.fromException(e);
      Logger.warning('SSH socket error for $cleanHost:$port: $e');
      return SshConnectResult(
        status: SshSessionStatus.connectionFailed,
        errorType: errorType,
        errorMessage: switch (errorType) {
          SshTransportErrorType.connectionRefused =>
            'Connection refused on port $port — verify Dropbear port and LAN access',
          SshTransportErrorType.permissionDenied =>
            'Local network socket permission denied for $cleanHost:$port',
          _ => 'Connection failed — router unreachable',
        },
      );
    } on TimeoutException catch (_) {
      await _closeResources(localSocket, localClient, null);
      if (combinedCancelled()) {
        _status = SshSessionStatus.disconnected;
        return const SshConnectResult(
          status: SshSessionStatus.disconnected,
          errorMessage: 'Connection cancelled.',
        );
      }
      _status = SshSessionStatus.connectionFailed;
      Logger.warning('SSH connect timeout for $cleanHost:$port');
      return const SshConnectResult(
        status: SshSessionStatus.connectionFailed,
        errorType: SshTransportErrorType.connectionTimeout,
        errorMessage: 'Connection timed out',
      );
    } catch (e, stack) {
      await _closeResources(localSocket, localClient, null);
      if (combinedCancelled()) {
        _status = SshSessionStatus.disconnected;
        return const SshConnectResult(
          status: SshSessionStatus.disconnected,
          errorMessage: 'Connection cancelled.',
        );
      }
      _status = SshSessionStatus.connectionFailed;
      final errorType = SshTransportErrorTypeX.fromException(e);
      Logger.exception(
        'SSH persistent session connect failed ($errorType)',
        e,
        stack,
      );
      return SshConnectResult(
        status: SshSessionStatus.connectionFailed,
        errorType: errorType,
        errorMessage: errorType == SshTransportErrorType.handshakeFailed
            ? 'SSH handshake/algorithm negotiation failed: $e'
            : errorType == SshTransportErrorType.permissionDenied
            ? 'Local network socket permission denied for $cleanHost:$port'
            : 'SSH error: ${e.runtimeType}',
      );
    } finally {
      watchdog.dispose();
      if (identical(_activeWatchdog, watchdog)) {
        _activeWatchdog = null;
      }
    }
  }

  Future<void> _closeResources(
    SSHSocket? socket,
    SSHClient? client,
    SSHSession? shell,
  ) async {
    try {
      shell?.close();
    } catch (_) {}
    // Destroy the underlying OS socket before awaiting client/socket close so
    // half-open or silent peers abort immediately instead of stalling on FIN.
    try {
      socket?.destroy();
    } catch (_) {}
    try {
      unawaited(client?.close().catchError((_) {}));
    } catch (_) {}
    try {
      await socket?.close().timeout(const Duration(milliseconds: 50));
    } catch (_) {}
    if (identical(_shell, shell)) _shell = null;
    if (identical(_client, client)) _client = null;
    if (identical(_socket, socket)) _socket = null;
  }

  void _attachShellStreams(
    Stream<Uint8List> stdout,
    Stream<Uint8List> stderr,
    int attemptGen,
  ) {
    final stdoutDecoder = _IncrementalUtf8Decoder((text) {
      if (attemptGen != _connectGeneration) return;
      _outputController.add(text);
    });
    final stderrDecoder = _IncrementalUtf8Decoder((text) {
      if (attemptGen != _connectGeneration) return;
      _outputController.add(text);
    });
    _stdoutDecoder = stdoutDecoder;
    _stderrDecoder = stderrDecoder;

    _stdoutSub = stdout.listen(
      (data) {
        if (attemptGen != _connectGeneration) return;
        stdoutDecoder.add(data);
      },
      onDone: () {
        if (attemptGen != _connectGeneration) return;
        stdoutDecoder.finish();
        stderrDecoder.finish();
        unawaited(_retireShellStreams());
        _onShellDone();
      },
      onError: (e) => Logger.warning('SSH shell stdout error: $e'),
    );

    _stderrSub = stderr.listen(
      (data) {
        if (attemptGen != _connectGeneration) return;
        stderrDecoder.add(data);
      },
      onDone: () {
        if (attemptGen != _connectGeneration) return;
        stderrDecoder.finish();
      },
      onError: (e) => Logger.warning('SSH shell stderr error: $e'),
    );
  }

  Future<void> _retireShellStreams() async {
    final stdoutDecoder = _stdoutDecoder;
    final stderrDecoder = _stderrDecoder;
    _stdoutDecoder = null;
    _stderrDecoder = null;
    stdoutDecoder?.retireWithoutFlush();
    stderrDecoder?.retireWithoutFlush();

    final stdoutSub = _stdoutSub;
    final stderrSub = _stderrSub;
    _stdoutSub = null;
    _stderrSub = null;
    await stdoutSub?.cancel();
    await stderrSub?.cancel();
  }

  @visibleForTesting
  Future<void> attachShellStreamsForTesting({
    required Stream<Uint8List> stdout,
    required Stream<Uint8List> stderr,
  }) async {
    await disconnect();
    final attemptGen = ++_connectGeneration;
    _status = SshSessionStatus.connected;
    _attachShellStreams(stdout, stderr, attemptGen);
  }

  void _onShellDone() {
    _status = SshSessionStatus.disconnected;
    _outputController.add('\r\n[Session ended]\r\n');
    Logger.info('SSH persistent shell session ended');
  }

  @override
  void sendInput(String input) {
    if (!isConnected || _shell == null) return;
    final bytes = utf8.encode('$input\r');
    _shell!.write(Uint8List.fromList(bytes));
  }

  @override
  void sendBytes(List<int> bytes) {
    if (!isConnected || _shell == null) return;
    _shell!.write(Uint8List.fromList(bytes));
  }

  @override
  void sendCtrlC() => sendBytes([3]);

  @override
  void sendCtrlZ() => sendBytes([0x1A]);

  @override
  void sendArrowUp() => sendBytes([0x1B, 0x5B, 0x41]);

  @override
  void sendArrowDown() => sendBytes([0x1B, 0x5B, 0x42]);

  @override
  void sendArrowRight() => sendBytes([0x1B, 0x5B, 0x43]);

  @override
  void sendArrowLeft() => sendBytes([0x1B, 0x5B, 0x44]);

  @override
  void sendNewline() => sendBytes([0x0D]);

  @override
  void sendRaw(String text) {
    if (!isConnected || _shell == null) return;
    _shell!.write(Uint8List.fromList(utf8.encode(text)));
  }

  @override
  void sendBackspace() => sendBytes([0x7F]);

  @override
  void sendTab() => sendBytes([0x09]);

  @override
  void sendEscape() => sendBytes([0x1B]);

  @override
  void resizeTerminal(int width, int height) {
    if (!isConnected || _shell == null) return;
    _shell!.resizeTerminal(width, height);
  }

  @override
  Future<bool> checkConnectionAlive() async {
    final client = _client;
    if (_status != SshSessionStatus.connected ||
        client == null ||
        _shell == null ||
        client.isClosed) {
      return false;
    }
    try {
      await client.ping().timeout(const Duration(milliseconds: 800));
      return _status == SshSessionStatus.connected && !client.isClosed;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> disconnect() async {
    _connectGeneration++;
    _activeWatchdog?.abortExternally();
    _activeWatchdog = null;
    await _retireShellStreams();
    await _closeResources(_socket, _client, _shell);
    _status = SshSessionStatus.disconnected;
  }

  /// Comprehensive ANSI/control character sanitizer.
  static String sanitizeOutput(String raw) {
    var s = raw;
    // Remove OSC sequences: ESC ] ... (ST=ESC\\ or BEL=0x07)
    s = s.replaceAll(RegExp(r'\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)'), '');
    // Remove CSI sequences: ESC [ params final-byte.
    // Built via adjacent string literals to safely include a single-quote.
    s = s.replaceAll(
      RegExp(
        r'\x1B\[[0-9;:<=>?]*'
        r'[ !"#'
        "'"
        r'$%&()*+,\-./]*[@-~]',
      ),
      '',
    );
    // Remove remaining ESC + one char (other escape sequences)
    s = s.replaceAll(RegExp(r'\x1B[@-_]'), '');
    // Remove C0 control characters EXCEPT: 0x09=TAB, 0x0A=LF, 0x0D=CR
    s = s.replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]'), '');
    // Remove C1 control characters (0x80–9F)
    s = s.replaceAll(RegExp(r'[\x80-\x9F]'), '');
    // Normalize CRLF to LF
    s = s.replaceAll('\r\n', '\n');
    // Remove standalone CR (not followed by LF)
    s = s.replaceAll(RegExp(r'\r(?!\n)'), '');
    return s;
  }
}
