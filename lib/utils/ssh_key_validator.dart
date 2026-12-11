// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:isolate';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart'
    show Listenable, VoidCallback, kIsWeb, visibleForTesting;

typedef _InspectWorkerPayload = ({
  SendPort sendPort,
  String trimmedPem,
  String? passphrase,
  int artificialDelayMs,
});

typedef _DecodeWorkerPayload = ({
  SendPort sendPort,
  String trimmedPem,
  String? passphrase,
  int artificialDelayMs,
});

typedef _WorkerEnvelope = ({
  bool ok,
  Object? value,
  SshKeyDecodeException? error,
});

Future<void> _inspectWorkerEntry(_InspectWorkerPayload payload) async {
  if (payload.artificialDelayMs > 0) {
    await Future<void>.delayed(
      Duration(milliseconds: payload.artificialDelayMs),
    );
  }
  final raw = SshKeyValidator._inspectPemSync(
    payload.trimmedPem,
    payload.passphrase,
  );
  Isolate.exit(payload.sendPort, (ok: true, value: raw, error: null));
}

Future<void> _decodeWorkerEntry(_DecodeWorkerPayload payload) async {
  if (payload.artificialDelayMs > 0) {
    await Future<void>.delayed(
      Duration(milliseconds: payload.artificialDelayMs),
    );
  }
  try {
    final pairs = SshKeyValidator._decodeKeyPairsSync(
      payload.trimmedPem,
      payload.passphrase,
    );
    Isolate.exit(payload.sendPort, (ok: true, value: pairs, error: null));
  } on SshKeyDecodeException catch (e) {
    Isolate.exit(payload.sendPort, (ok: false, value: null, error: e));
  }
}

/// Specific validation/decryption failure categories for SSH private keys.
enum SshKeyErrorKind {
  empty,
  tooLarge,
  puttyPpkUnsupported,
  pkcs8Unsupported,
  publicKeyProvided,
  encryptedSec1EcUnsupported,
  unsupportedCipherOrCurve,
  passphraseRequired,
  wrongPassphrase,
  malformed,
}

/// Thrown when an in-flight key validation/decode operation is cancelled before
/// completion so callers can terminate the underlying isolate cleanly.
class SshKeyCancelledException implements Exception {
  final String message;

  const SshKeyCancelledException([
    this.message = 'Private key decryption cancelled.',
  ]);

  @override
  String toString() => 'SshKeyCancelledException: $message';
}

/// Non-secret inspection metadata returned after validating a PEM private key.
class SshKeyInspectionResult {
  final bool isValid;
  final bool isEncrypted;
  final String? keyTypeSummary;
  final SshKeyErrorKind? errorKind;
  final String? errorMessage;

  const SshKeyInspectionResult.valid({
    required this.isEncrypted,
    required this.keyTypeSummary,
  }) : isValid = true,
       errorKind = null,
       errorMessage = null;

  const SshKeyInspectionResult.invalid({
    required this.errorKind,
    required this.errorMessage,
    this.isEncrypted = false,
  }) : isValid = false,
       keyTypeSummary = null;
}

typedef _RawInspectTuple = ({
  bool isValid,
  bool isEncrypted,
  String? keyTypeSummary,
  String? errorKind,
  String? errorMessage,
});

/// Utilities for content-based validation and bounded off-UI decoding of
/// SSH private keys compatible with `dartssh2`.
///
/// Security note: Private key contents and passphrases are never logged or
/// echoed into error messages, and decoded identities are never cached.
class SshKeyValidator {
  SshKeyValidator._();

  /// Maximum allowed raw PEM text size (256 KiB) to avoid unbounded memory reads.
  static const int maxPemBytes = 256 * 1024;

  @visibleForTesting
  static int inspectCallsForTesting = 0;

  @visibleForTesting
  static int decodeCallsForTesting = 0;

  @visibleForTesting
  static int killedWorkersForTesting = 0;

  @visibleForTesting
  static Duration? artificialWorkerDelayForTesting;

  @visibleForTesting
  static void resetTestCounters() {
    inspectCallsForTesting = 0;
    decodeCallsForTesting = 0;
    killedWorkersForTesting = 0;
    artificialWorkerDelayForTesting = null;
  }

  /// Checks quickly whether [pemText] appears to be an encrypted PEM key.
  /// Returns `false` if unencrypted or unrecognized.
  static bool tryDetectEncrypted(String pemText) {
    final trimmed = pemText.trim();
    if (trimmed.isEmpty || trimmed.length > maxPemBytes) return false;
    try {
      return SSHKeyPair.isEncryptedPem(trimmed);
    } catch (_) {
      return false;
    }
  }

  static Future<R> _runSpawnedWorker<R, P>({
    required Future<void> Function(P payload) entryPoint,
    required P Function(SendPort sendPort) buildPayload,
    required Duration timeout,
    bool Function()? isCancelled,
    Listenable? cancelSignal,
  }) async {
    if (isCancelled?.call() ?? false) {
      throw const SshKeyCancelledException();
    }
    if (timeout <= Duration.zero) {
      throw TimeoutException('Private key decryption timed out.', timeout);
    }

    final resultPort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();
    final completer = Completer<R>();

    Isolate? worker;
    Timer? timeoutTimer;
    Timer? pollTimer;
    VoidCallback? signalListener;
    var settled = false;

    void cleanup() {
      timeoutTimer?.cancel();
      timeoutTimer = null;
      pollTimer?.cancel();
      pollTimer = null;
      if (signalListener != null && cancelSignal != null) {
        try {
          cancelSignal.removeListener(signalListener!);
        } catch (_) {}
      }
      signalListener = null;
      resultPort.close();
      errorPort.close();
      exitPort.close();
    }

    void abortWorker(Object error) {
      if (settled) return;
      settled = true;
      if (worker != null) {
        killedWorkersForTesting++;
        worker!.kill(priority: Isolate.immediate);
        worker = null;
      }
      cleanup();
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }

    resultPort.listen((dynamic message) {
      if (settled) return;
      settled = true;
      cleanup();
      if (message is _WorkerEnvelope) {
        if (message.ok) {
          completer.complete(message.value as R);
        } else {
          completer.completeError(
            message.error ??
                const SshKeyDecodeException(
                  SshKeyErrorKind.malformed,
                  'Invalid or malformed PEM private key.',
                ),
          );
        }
      } else {
        completer.completeError(
          const SshKeyDecodeException(
            SshKeyErrorKind.malformed,
            'Unexpected key validation worker response.',
          ),
        );
      }
    });

    errorPort.listen((dynamic _) {
      abortWorker(
        const SshKeyDecodeException(
          SshKeyErrorKind.malformed,
          'Invalid or malformed PEM private key.',
        ),
      );
    });

    exitPort.listen((_) {
      if (settled) return;
      // Defer one microtask/tick so an in-flight Isolate.exit result already
      // queued on resultPort wins before treating exit as aborted.
      Future<void>.delayed(Duration.zero, () {
        if (!settled) {
          abortWorker(const SshKeyCancelledException());
        }
      });
    });

    if (cancelSignal != null) {
      signalListener = () {
        if (isCancelled == null || isCancelled()) {
          abortWorker(const SshKeyCancelledException());
        }
      };
      cancelSignal.addListener(signalListener!);
    }

    if (isCancelled != null) {
      pollTimer = Timer.periodic(const Duration(milliseconds: 25), (_) {
        if (isCancelled()) {
          abortWorker(const SshKeyCancelledException());
        }
      });
    }

    timeoutTimer = Timer(timeout, () {
      abortWorker(
        TimeoutException('Private key decryption timed out.', timeout),
      );
    });

    try {
      final spawned = await Isolate.spawn<P>(
        entryPoint,
        buildPayload(resultPort.sendPort),
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
        errorsAreFatal: true,
      );
      worker = spawned;
      if (settled) {
        killedWorkersForTesting++;
        spawned.kill(priority: Isolate.immediate);
        worker = null;
      } else if (isCancelled?.call() ?? false) {
        abortWorker(const SshKeyCancelledException());
      }
    } catch (e) {
      if (!settled) {
        settled = true;
        cleanup();
        if (e is UnsupportedError) {
          rethrow;
        }
        rethrow;
      }
    }

    return completer.future;
  }

  /// Validates [pemText] (and optional [passphrase]) in a cancellable background
  /// isolate with a bounded timeout so bcrypt decryption never blocks UI frames
  /// and aborts underlying worker CPU work on cancellation or timeout.
  static Future<SshKeyInspectionResult> inspectPemAsync(
    String pemText, {
    String? passphrase,
    Duration timeout = const Duration(seconds: 6),
    bool Function()? isCancelled,
    Listenable? cancelSignal,
  }) async {
    inspectCallsForTesting++;
    final trimmed = pemText.trim();
    if (trimmed.isEmpty) {
      return const SshKeyInspectionResult.invalid(
        errorKind: SshKeyErrorKind.empty,
        errorMessage: 'Private key content is empty.',
      );
    }
    if (trimmed.length > maxPemBytes) {
      return const SshKeyInspectionResult.invalid(
        errorKind: SshKeyErrorKind.tooLarge,
        errorMessage: 'Selected key file exceeds the 256 KB limit.',
      );
    }

    final preflight = _preflightHeaderCheck(trimmed);
    if (preflight != null) {
      return preflight;
    }

    SshKeyInspectionResult mapTuple(_RawInspectTuple raw) {
      if (raw.isValid) {
        return SshKeyInspectionResult.valid(
          isEncrypted: raw.isEncrypted,
          keyTypeSummary: raw.keyTypeSummary,
        );
      }
      return SshKeyInspectionResult.invalid(
        errorKind: SshKeyErrorKind.values.byName(raw.errorKind!),
        errorMessage: raw.errorMessage,
        isEncrypted: raw.isEncrypted,
      );
    }

    if (kIsWeb) {
      if (isCancelled?.call() ?? false) {
        return const SshKeyInspectionResult.invalid(
          errorKind: SshKeyErrorKind.malformed,
          errorMessage: 'Private key validation cancelled.',
        );
      }
      return mapTuple(_inspectPemSync(trimmed, passphrase));
    }

    try {
      final delayMs = artificialWorkerDelayForTesting?.inMilliseconds ?? 0;
      final raw =
          await _runSpawnedWorker<_RawInspectTuple, _InspectWorkerPayload>(
            entryPoint: _inspectWorkerEntry,
            buildPayload: (sendPort) => (
              sendPort: sendPort,
              trimmedPem: trimmed,
              passphrase: passphrase,
              artificialDelayMs: delayMs,
            ),
            timeout: timeout,
            isCancelled: isCancelled,
            cancelSignal: cancelSignal,
          );
      return mapTuple(raw);
    } on SshKeyCancelledException {
      return const SshKeyInspectionResult.invalid(
        errorKind: SshKeyErrorKind.malformed,
        errorMessage: 'Private key validation cancelled.',
      );
    } on TimeoutException {
      return const SshKeyInspectionResult.invalid(
        errorKind: SshKeyErrorKind.malformed,
        errorMessage: 'Private key decryption timed out.',
      );
    }
  }

  /// Decodes [SSHKeyPair] instances in a cancellable background isolate.
  /// Throws [SshKeyDecodeException] on invalid keys/passphrases/timeouts or
  /// [SshKeyCancelledException] when cancelled mid-decode.
  static Future<List<SSHKeyPair>> decodeKeyPairsAsync(
    String pemText, {
    String? passphrase,
    Duration timeout = const Duration(seconds: 6),
    bool Function()? isCancelled,
    Listenable? cancelSignal,
  }) async {
    decodeCallsForTesting++;
    final trimmed = pemText.trim();
    if (trimmed.isEmpty) {
      throw const SshKeyDecodeException(
        SshKeyErrorKind.empty,
        'Private key content is empty.',
      );
    }
    if (trimmed.length > maxPemBytes) {
      throw const SshKeyDecodeException(
        SshKeyErrorKind.tooLarge,
        'Private key exceeds maximum allowed size.',
      );
    }
    final preflight = _preflightHeaderCheck(trimmed);
    if (preflight != null) {
      throw SshKeyDecodeException(
        preflight.errorKind!,
        preflight.errorMessage ?? 'Unsupported private key format.',
      );
    }

    if (kIsWeb) {
      if (isCancelled?.call() ?? false) {
        throw const SshKeyCancelledException();
      }
      return _decodeKeyPairsSync(trimmed, passphrase);
    }

    try {
      final delayMs = artificialWorkerDelayForTesting?.inMilliseconds ?? 0;
      return await _runSpawnedWorker<List<SSHKeyPair>, _DecodeWorkerPayload>(
        entryPoint: _decodeWorkerEntry,
        buildPayload: (sendPort) => (
          sendPort: sendPort,
          trimmedPem: trimmed,
          passphrase: passphrase,
          artificialDelayMs: delayMs,
        ),
        timeout: timeout,
        isCancelled: isCancelled,
        cancelSignal: cancelSignal,
      );
    } on SshKeyDecodeException {
      rethrow;
    } on SshKeyCancelledException {
      rethrow;
    } on TimeoutException {
      throw const SshKeyDecodeException(
        SshKeyErrorKind.malformed,
        'Private key decryption timed out.',
      );
    }
  }

  static SshKeyInspectionResult? _preflightHeaderCheck(String trimmed) {
    final upper = trimmed.toUpperCase();
    if (trimmed.startsWith('PuTTY-User-Key-File-') ||
        upper.contains('PUTTY-USER-KEY-FILE')) {
      return const SshKeyInspectionResult.invalid(
        errorKind: SshKeyErrorKind.puttyPpkUnsupported,
        errorMessage:
            'PuTTY (.ppk) keys are not supported. Export as OpenSSH or PEM format.',
      );
    }
    if (upper.contains('-----BEGIN PUBLIC KEY-----') ||
        upper.contains('-----BEGIN SSH2 PUBLIC KEY-----') ||
        upper.contains('-----BEGIN RSA PUBLIC KEY-----') ||
        trimmed.startsWith('ssh-ed25519 ') ||
        trimmed.startsWith('ssh-rsa ') ||
        trimmed.startsWith('ecdsa-sha2-')) {
      return const SshKeyInspectionResult.invalid(
        errorKind: SshKeyErrorKind.publicKeyProvided,
        errorMessage:
            'This appears to be a public key. Provide the private key file instead.',
      );
    }
    if (upper.contains('-----BEGIN PRIVATE KEY-----') ||
        upper.contains('-----BEGIN ENCRYPTED PRIVATE KEY-----')) {
      return const SshKeyInspectionResult.invalid(
        errorKind: SshKeyErrorKind.pkcs8Unsupported,
        errorMessage:
            'PKCS#8 keys are not supported. Convert to OpenSSH or PEM format (ssh-keygen -p -m PEM).',
      );
    }
    return null;
  }

  static ({
    bool isValid,
    bool isEncrypted,
    String? keyTypeSummary,
    String? errorKind,
    String? errorMessage,
  })
  _inspectPemSync(String trimmed, String? passphrase) {
    var encrypted = false;
    try {
      final headerLine = trimmed.split(RegExp(r'\r?\n')).first.trim();
      encrypted = SSHKeyPair.isEncryptedPem(trimmed);
      if (encrypted &&
          headerLine.toUpperCase().contains('BEGIN EC PRIVATE KEY')) {
        return (
          isValid: false,
          isEncrypted: true,
          keyTypeSummary: null,
          errorKind: SshKeyErrorKind.encryptedSec1EcUnsupported.name,
          errorMessage:
              'Encrypted legacy EC (SEC1) keys are not supported. Convert to OpenSSH format (ssh-keygen -p -o).',
        );
      }
      if (encrypted && (passphrase == null || passphrase.isEmpty)) {
        return (
          isValid: false,
          isEncrypted: true,
          keyTypeSummary: null,
          errorKind: SshKeyErrorKind.passphraseRequired.name,
          errorMessage: 'Passphrase is required to unlock this encrypted key.',
        );
      }
      final pairs = _decodeKeyPairsSync(trimmed, passphrase);
      final types = pairs.map((p) => p.type).toSet().join(', ');
      return (
        isValid: true,
        isEncrypted: encrypted,
        keyTypeSummary: types.isNotEmpty ? types : 'SSH Private Key',
        errorKind: null,
        errorMessage: null,
      );
    } on SshKeyDecodeException catch (e) {
      return (
        isValid: false,
        isEncrypted: encrypted,
        keyTypeSummary: null,
        errorKind: e.kind.name,
        errorMessage: e.message,
      );
    } catch (e) {
      final classified = _classifyKeyError(e, encrypted: encrypted);
      return (
        isValid: false,
        isEncrypted: encrypted,
        keyTypeSummary: null,
        errorKind: classified.kind.name,
        errorMessage: classified.message,
      );
    }
  }

  static List<SSHKeyPair> _decodeKeyPairsSync(
    String trimmed,
    String? passphrase,
  ) {
    var encrypted = false;
    try {
      encrypted = SSHKeyPair.isEncryptedPem(trimmed);
      if (encrypted &&
          trimmed.toUpperCase().startsWith('-----BEGIN EC PRIVATE KEY-----')) {
        throw const SshKeyDecodeException(
          SshKeyErrorKind.encryptedSec1EcUnsupported,
          'Encrypted legacy EC (SEC1) keys are not supported. Convert to OpenSSH format.',
        );
      }
      if (encrypted && (passphrase == null || passphrase.isEmpty)) {
        throw const SshKeyDecodeException(
          SshKeyErrorKind.passphraseRequired,
          'Passphrase is required to decrypt this private key.',
        );
      }
      // dartssh2 throws ArgumentError if non-null passphrase is passed to unencrypted SEC1 EC.
      final effectivePassphrase = encrypted ? passphrase : null;
      final pairs = SSHKeyPair.fromPem(trimmed, effectivePassphrase);
      if (pairs.isEmpty) {
        throw const SshKeyDecodeException(
          SshKeyErrorKind.malformed,
          'No valid private keys were found in the PEM data.',
        );
      }
      return pairs;
    } on SshKeyDecodeException {
      rethrow;
    } catch (e) {
      throw _classifyKeyError(e, encrypted: encrypted);
    }
  }

  static SshKeyDecodeException _classifyKeyError(
    Object e, {
    required bool encrypted,
  }) {
    final msg = e.toString().toLowerCase();
    if (e is UnsupportedError) {
      if (msg.contains('ec private key')) {
        return const SshKeyDecodeException(
          SshKeyErrorKind.encryptedSec1EcUnsupported,
          'Encrypted legacy EC (SEC1) keys are not supported. Convert to OpenSSH format.',
        );
      }
      if (msg.contains('cipher') ||
          msg.contains('curve') ||
          msg.contains('kdf') ||
          msg.contains('key type')) {
        return const SshKeyDecodeException(
          SshKeyErrorKind.unsupportedCipherOrCurve,
          'Unsupported private key format, cipher, or elliptic curve.',
        );
      }
      return const SshKeyDecodeException(
        SshKeyErrorKind.unsupportedCipherOrCurve,
        'Unsupported private key format.',
      );
    }
    if (e is SSHKeyDecryptError ||
        (encrypted &&
            (msg.contains('decrypt') ||
                msg.contains('passphrase') ||
                msg.contains('padding') ||
                msg.contains('checkint') ||
                msg.contains('magic')))) {
      return const SshKeyDecodeException(
        SshKeyErrorKind.wrongPassphrase,
        'Incorrect passphrase or unable to decrypt private key.',
      );
    }
    return const SshKeyDecodeException(
      SshKeyErrorKind.malformed,
      'Invalid or malformed PEM private key.',
    );
  }
}

class SshKeyDecodeException implements Exception {
  final SshKeyErrorKind kind;
  final String message;

  const SshKeyDecodeException(this.kind, this.message);

  @override
  String toString() => 'SshKeyDecodeException($kind): $message';
}
