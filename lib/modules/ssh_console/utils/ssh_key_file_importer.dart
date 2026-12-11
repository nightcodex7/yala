// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show Listenable, VoidCallback, kIsWeb, visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:path_provider/path_provider.dart';
import 'package:yet_another_luci_app/utils/app_lifecycle_coordinator.dart';
import 'package:yet_another_luci_app/utils/logger.dart';
import 'package:yet_another_luci_app/utils/ssh_key_validator.dart';

/// Result of picking and reading an SSH private key file from the host picker.
class SshKeyFileImportResult {
  final String? content;
  final String? errorMessage;
  final bool wasCancelled;
  final bool wasInvalidated;

  const SshKeyFileImportResult._({
    this.content,
    this.errorMessage,
    this.wasCancelled = false,
    this.wasInvalidated = false,
  });

  const SshKeyFileImportResult.success(String content)
    : this._(content: content);

  const SshKeyFileImportResult.cancelled() : this._(wasCancelled: true);

  const SshKeyFileImportResult.invalidated() : this._(wasInvalidated: true);

  const SshKeyFileImportResult.failure(String message)
    : this._(errorMessage: message);

  bool get isSuccess => content != null;
}

class _OversizedKeyFileException implements Exception {
  const _OversizedKeyFileException();
}

class _ImportAttemptInvalidatedException implements Exception {
  const _ImportAttemptInvalidatedException();
}

/// Abstracted handle for a picked document so production [PlatformFile] and
/// test documents with omitted size metadata or chunked streams share the exact
/// same bounded, cancellable reading & scoped cleanup path without whole-file
/// memory reads.
class SshKeyPickedDocument {
  final String? path;
  final FutureOr<int?> Function()? readReportedLength;
  final Stream<List<int>> Function()? openByteStream;

  /// Explicit ownership hint for any staging temporary copy returned by an
  /// underlying platform picker (`true` = staged copy created specifically for
  /// this import attempt, `false` = direct user/source document, `null` = infer
  /// strictly from platform staging rules).
  final bool? isOwnedTempCopy;

  const SshKeyPickedDocument({
    this.path,
    this.readReportedLength,
    this.openByteStream,
    this.isOwnedTempCopy,
  });

  factory SshKeyPickedDocument.fromPlatformFile(PlatformFile file) {
    final filePath = file.path;
    return SshKeyPickedDocument(
      path: filePath,
      // Read ONLY cached/sync metadata so omitting size never falls back to a
      // full-file read into memory inside PlatformFile.length().
      readReportedLength: file.lengthSync,
      openByteStream: file.readAsByteStream,
      isOwnedTempCopy: null,
    );
  }
}

/// Imports private keys (both extensionless e.g. `id_ed25519` and `.pem`/`.key`)
/// using a dedicated iOS security-scoped coordinated reader (avoiding extra
/// plaintext temp copies) and bounded `FileType.any` streaming on other platforms.
class SshKeyFileImporter {
  SshKeyFileImporter._();

  static const MethodChannel _iosChannel = MethodChannel(
    'com.nightcode.luci/ssh_key_import',
  );

  static int _attemptSeq = 0;

  @visibleForTesting
  static Future<SshKeyPickedDocument?> Function()?
  pickDocumentOverrideForTesting;

  @visibleForTesting
  static Future<Directory> Function()? tempDirectoryOverrideForTesting;

  @visibleForTesting
  static bool simulateIosChannelForTesting = false;

  @visibleForTesting
  static void resetForTesting() {
    pickDocumentOverrideForTesting = null;
    tempDirectoryOverrideForTesting = null;
    simulateIosChannelForTesting = false;
  }

  static Future<SshKeyFileImportResult> pickAndReadPrivateKey({
    required bool Function() isScopeValid,
    Listenable? cancelSignal,
    int maxBytes = SshKeyValidator.maxPemBytes,
  }) async {
    if (!isScopeValid()) {
      return const SshKeyFileImportResult.invalidated();
    }

    if (pickDocumentOverrideForTesting == null &&
        !kIsWeb &&
        (Platform.isIOS || simulateIosChannelForTesting)) {
      return _pickAndReadViaIosChannel(
        isScopeValid: isScopeValid,
        cancelSignal: cancelSignal,
        maxBytes: maxBytes,
      );
    }

    return _pickAndReadViaPlatformPicker(
      isScopeValid: isScopeValid,
      cancelSignal: cancelSignal,
      maxBytes: maxBytes,
    );
  }

  static Future<SshKeyFileImportResult> _pickAndReadViaIosChannel({
    required bool Function() isScopeValid,
    Listenable? cancelSignal,
    required int maxBytes,
  }) async {
    final attemptId = 'ssh_key_${++_attemptSeq}';
    var aborted = false;

    void requestNativeCancel() {
      if (aborted) return;
      aborted = true;
      unawaited(
        _iosChannel
            .invokeMethod<void>('cancelImport', <String, Object>{
              'attemptId': attemptId,
            })
            .catchError((_) {}),
      );
    }

    final raw = await AppLifecycleCoordinator.runWithTransientUi(
      TransientSystemUiKind.filePicker,
      () => _raceWithCancellation<dynamic>(
        _iosChannel.invokeMethod<dynamic>(
          'pickAndReadPrivateKey',
          <String, Object>{'attemptId': attemptId, 'maxBytes': maxBytes},
        ),
        onCancelValue: () => const <String, Object>{'status': 'invalidated'},
        isCancelled: () => !isScopeValid(),
        cancelSignal: cancelSignal,
        onAbort: requestNativeCancel,
      ),
    );

    if (!isScopeValid() || aborted) {
      requestNativeCancel();
      return const SshKeyFileImportResult.invalidated();
    }

    if (raw is! Map<Object?, Object?>) {
      return const SshKeyFileImportResult.failure(
        'Selected private key file could not be read.',
      );
    }

    final status = raw['status']?.toString() ?? 'failure';
    switch (status) {
      case 'cancelled':
        return const SshKeyFileImportResult.cancelled();
      case 'invalidated':
        return const SshKeyFileImportResult.invalidated();
      case 'tooLarge':
        return const SshKeyFileImportResult.failure(
          'Selected key file exceeds the 256 KB limit.',
        );
      case 'empty':
        return const SshKeyFileImportResult.failure(
          'Selected private key file is empty or unreadable.',
        );
      case 'failure':
        return SshKeyFileImportResult.failure(
          raw['errorMessage']?.toString().trim().isNotEmpty == true
              ? raw['errorMessage'].toString().trim()
              : 'Selected private key file could not be read.',
        );
      case 'success':
        final rawBytes = raw['bytes'];
        if (rawBytes is! Uint8List) {
          return const SshKeyFileImportResult.failure(
            'Selected private key file is empty or unreadable.',
          );
        }
        return _validateAndDecodeBytes(rawBytes, maxBytes: maxBytes);
      default:
        return const SshKeyFileImportResult.failure(
          'Selected private key file could not be read.',
        );
    }
  }

  static Future<SshKeyFileImportResult> _pickAndReadViaPlatformPicker({
    required bool Function() isScopeValid,
    Listenable? cancelSignal,
    required int maxBytes,
  }) async {
    SshKeyPickedDocument? pickedDoc;
    SshKeyPickedDocument? lateResolvedDoc;
    bool pickerCancelledByInvalidation = false;
    Future<void>? pendingLateCleanup;
    try {
      final pickOutcome = await AppLifecycleCoordinator.runWithTransientUi(
        TransientSystemUiKind.filePicker,
        () async {
          final pickFuture = () async {
            final testOverride = pickDocumentOverrideForTesting;
            if (testOverride != null) {
              return await testOverride();
            }
            final pickedFile = await FilePicker.pickFile(type: FileType.any);
            return pickedFile == null
                ? null
                : SshKeyPickedDocument.fromPlatformFile(pickedFile);
          }();

          // Record resolution & ensure cleanup runs for late/cancelled selections
          // without ever blocking if the platform picker itself is stalled.
          pendingLateCleanup = pickFuture.then<void>((lateDoc) async {
            lateResolvedDoc = lateDoc;
            if (pickerCancelledByInvalidation && lateDoc != null) {
              await _cleanupIfOwned(lateDoc);
            }
          }, onError: (_) {});
          unawaited(pendingLateCleanup!);

          return await _raceWithCancellation<
            (bool invalidated, SshKeyPickedDocument? doc)
          >(
            pickFuture.then((doc) => (false, doc)),
            onCancelValue: () => (true, null),
            isCancelled: () => !isScopeValid(),
            cancelSignal: cancelSignal,
            onAbort: () => pickerCancelledByInvalidation = true,
          );
        },
      );
      if (pickOutcome.$1) {
        pickerCancelledByInvalidation = true;
        // Flush pending microtasks once so already-resolved pick futures populate
        // `lateResolvedDoc` and finish deleting any owned staging copy before return.
        await Future<void>.microtask(() {});
        if (lateResolvedDoc != null) {
          await (pendingLateCleanup ?? _cleanupIfOwned(lateResolvedDoc!));
        }
        return const SshKeyFileImportResult.invalidated();
      }
      pickedDoc = pickOutcome.$2;
    } catch (e, stack) {
      Logger.exception('SSH key FilePicker failed', e, stack);
      return const SshKeyFileImportResult.failure(
        'Failed to open system file picker.',
      );
    }

    if (pickedDoc == null) {
      return isScopeValid()
          ? const SshKeyFileImportResult.cancelled()
          : const SshKeyFileImportResult.invalidated();
    }

    final String? tempPath = pickedDoc.path;
    final bool isOwnedTempCopy = await _isStagingCopyOwnedByImport(pickedDoc);

    try {
      if (!isScopeValid()) {
        return const SshKeyFileImportResult.invalidated();
      }

      final reportedLen = await _tryReadReportedLength(pickedDoc, tempPath);
      if (!isScopeValid()) {
        return const SshKeyFileImportResult.invalidated();
      }
      if (reportedLen != null && reportedLen > maxBytes) {
        return const SshKeyFileImportResult.failure(
          'Selected key file exceeds the 256 KB limit.',
        );
      }

      List<int>? bytes;
      try {
        bytes = await _readBoundedBytes(
          pickedDoc,
          tempPath,
          maxBytes: maxBytes,
          isCancelled: () => !isScopeValid(),
          cancelSignal: cancelSignal,
        );
      } on _ImportAttemptInvalidatedException {
        return const SshKeyFileImportResult.invalidated();
      } on _OversizedKeyFileException {
        return const SshKeyFileImportResult.failure(
          'Selected key file exceeds the 256 KB limit.',
        );
      }

      if (!isScopeValid()) {
        return const SshKeyFileImportResult.invalidated();
      }
      if (bytes == null || bytes.isEmpty) {
        return const SshKeyFileImportResult.failure(
          'Selected private key file is empty or unreadable.',
        );
      }

      return _validateAndDecodeBytes(bytes, maxBytes: maxBytes);
    } finally {
      if (isOwnedTempCopy) {
        // Delete ONLY this import's established app-owned staging copy, leaving
        // user source files and unrelated temporary files untouched.
        await cleanupAppOwnedTempCopy(tempPath);
      }
    }
  }

  static Future<void> _cleanupIfOwned(SshKeyPickedDocument doc) async {
    if (await _isStagingCopyOwnedByImport(doc)) {
      await cleanupAppOwnedTempCopy(doc.path);
    }
  }

  static SshKeyFileImportResult _validateAndDecodeBytes(
    List<int> bytes, {
    required int maxBytes,
  }) {
    if (bytes.isEmpty) {
      return const SshKeyFileImportResult.failure(
        'Selected private key file is empty or unreadable.',
      );
    }
    if (bytes.length > maxBytes) {
      return const SshKeyFileImportResult.failure(
        'Selected key file exceeds the 256 KB limit.',
      );
    }
    if (bytes.contains(0)) {
      return const SshKeyFileImportResult.failure(
        'Selected file appears to be binary rather than a text private key.',
      );
    }

    final String decoded;
    try {
      decoded = utf8.decode(bytes, allowMalformed: false);
    } on FormatException {
      return const SshKeyFileImportResult.failure(
        'Selected file is not valid UTF-8 private key text.',
      );
    }

    if (decoded.trim().isEmpty) {
      return const SshKeyFileImportResult.failure(
        'Selected private key file is empty or unreadable.',
      );
    }
    return SshKeyFileImportResult.success(decoded);
  }

  static Future<T> _raceWithCancellation<T>(
    Future<T> future, {
    required T Function() onCancelValue,
    bool Function()? isCancelled,
    Listenable? cancelSignal,
    VoidCallback? onAbort,
  }) async {
    if (isCancelled == null && cancelSignal == null) {
      return await future;
    }
    if (isCancelled?.call() ?? false) {
      onAbort?.call();
      return onCancelValue();
    }

    final completer = Completer<T>();
    Timer? pollTimer;
    VoidCallback? signalListener;

    void cancelNow() {
      if (completer.isCompleted) return;
      onAbort?.call();
      completer.complete(onCancelValue());
    }

    if (cancelSignal != null) {
      signalListener = cancelNow;
      cancelSignal.addListener(signalListener);
    }
    if (isCancelled != null) {
      pollTimer = Timer.periodic(const Duration(milliseconds: 25), (_) {
        if (isCancelled()) {
          cancelNow();
        }
      });
    }

    unawaited(future.then<void>((_) {}, onError: (_) {}));
    try {
      return await Future.any<T>([future, completer.future]);
    } finally {
      pollTimer?.cancel();
      if (signalListener != null) {
        cancelSignal?.removeListener(signalListener);
      }
    }
  }

  static Future<int?> _tryReadReportedLength(
    SshKeyPickedDocument doc,
    String? tempPath,
  ) async {
    final reader = doc.readReportedLength;
    if (reader != null) {
      try {
        final len = await reader();
        if (len != null && len > 0) return len;
      } catch (_) {}
    }
    if (tempPath != null && tempPath.isNotEmpty) {
      try {
        final stat = await File(tempPath).stat();
        if (stat.type == FileSystemEntityType.file && stat.size > 0) {
          return stat.size;
        }
      } catch (_) {}
    }
    return null;
  }

  static Future<List<int>?> _readBoundedBytes(
    SshKeyPickedDocument doc,
    String? tempPath, {
    required int maxBytes,
    bool Function()? isCancelled,
    Listenable? cancelSignal,
  }) async {
    final streamOpener = doc.openByteStream;
    if (streamOpener != null) {
      try {
        return await readStreamBounded(
          streamOpener(),
          maxBytes: maxBytes,
          isCancelled: isCancelled,
          cancelSignal: cancelSignal,
        );
      } on _OversizedKeyFileException {
        rethrow;
      } on _ImportAttemptInvalidatedException {
        rethrow;
      } catch (_) {}
    }

    if (tempPath != null && tempPath.isNotEmpty) {
      try {
        final file = File(tempPath);
        if (await file.exists()) {
          final stream = file.openRead(0, maxBytes + 1);
          return await readStreamBounded(
            stream,
            maxBytes: maxBytes,
            isCancelled: isCancelled,
            cancelSignal: cancelSignal,
          );
        }
      } on _OversizedKeyFileException {
        rethrow;
      } on _ImportAttemptInvalidatedException {
        rethrow;
      } catch (_) {}
    }

    return null;
  }

  /// Collects up to [maxBytes] from [stream], stopping immediately on byte
  /// `maxBytes + 1` or cancellation without waiting for stalled providers to
  /// finish tearing down.
  static Future<List<int>> readStreamBounded(
    Stream<List<int>> stream, {
    required int maxBytes,
    bool Function()? isCancelled,
    Listenable? cancelSignal,
  }) {
    if (isCancelled?.call() ?? false) {
      return Future<List<int>>.error(
        const _ImportAttemptInvalidatedException(),
      );
    }

    final completer = Completer<List<int>>();
    final collected = <int>[];
    late final StreamSubscription<List<int>> sub;
    Timer? pollTimer;
    VoidCallback? signalListener;
    var cleanupDone = false;

    void finishCleanup() {
      if (cleanupDone) return;
      cleanupDone = true;
      pollTimer?.cancel();
      if (signalListener != null) {
        cancelSignal?.removeListener(signalListener);
      }
    }

    void cancelForInvalidation() {
      if (!completer.isCompleted) {
        completer.completeError(const _ImportAttemptInvalidatedException());
      }
      finishCleanup();
      final cancelResult = sub.cancel().catchError((_) {});
      unawaited(cancelResult);
    }

    sub = stream.listen(
      (chunk) {
        if (completer.isCompleted) return;
        if (isCancelled?.call() ?? false) {
          cancelForInvalidation();
          return;
        }
        final remaining = maxBytes - collected.length;
        if (chunk.length > remaining) {
          completer.completeError(const _OversizedKeyFileException());
          finishCleanup();
          unawaited(sub.cancel().catchError((_) {}));
          return;
        }
        collected.addAll(chunk);
      },
      onError: (Object err, StackTrace st) {
        finishCleanup();
        if (!completer.isCompleted) {
          completer.completeError(err, st);
        }
      },
      onDone: () {
        finishCleanup();
        if (!completer.isCompleted) {
          completer.complete(collected);
        }
      },
      cancelOnError: true,
    );

    if (cancelSignal != null) {
      signalListener = cancelForInvalidation;
      cancelSignal.addListener(signalListener);
    }
    if (isCancelled != null) {
      pollTimer = Timer.periodic(const Duration(milliseconds: 25), (_) {
        if (isCancelled()) {
          cancelForInvalidation();
        }
      });
    }

    return completer.future;
  }

  static Future<bool> _isStagingCopyOwnedByImport(
    SshKeyPickedDocument doc,
  ) async {
    if (kIsWeb) return false;
    final candidatePath = doc.path;
    if (candidatePath == null || candidatePath.isEmpty) return false;
    if (doc.isOwnedTempCopy == false) return false;

    try {
      final tmpDir =
          await (tempDirectoryOverrideForTesting ?? getTemporaryDirectory)();
      if (doc.isOwnedTempCopy == true ||
          tempDirectoryOverrideForTesting != null) {
        return isPathWithinTempRoot(candidatePath, tmpDir.path);
      }
      if (Platform.isAndroid) {
        // Android file_picker stages copied content:// URIs strictly under
        // <cacheDir>/file_picker/<timestamp>/<name>. Never touch anything else.
        final androidStagingRoot =
            '${tmpDir.path}${Platform.pathSeparator}file_picker';
        return isPathWithinTempRoot(candidatePath, androidStagingRoot);
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Deletes [candidatePath] if and only if it is an existing file strictly
  /// nested inside an established app-owned staging directory, leaving source
  /// documents and unrelated temp files untouched.
  @visibleForTesting
  static Future<bool> cleanupAppOwnedTempCopy(String? candidatePath) async {
    if (kIsWeb || candidatePath == null || candidatePath.isEmpty) {
      return false;
    }
    try {
      final tmpDir =
          await (tempDirectoryOverrideForTesting ?? getTemporaryDirectory)();
      final effectiveRoot =
          (tempDirectoryOverrideForTesting == null && Platform.isAndroid)
          ? '${tmpDir.path}${Platform.pathSeparator}file_picker'
          : tmpDir.path;
      if (!isPathWithinTempRoot(candidatePath, effectiveRoot)) {
        return false;
      }
      final file = File(candidatePath);
      if (!await file.exists()) {
        return false;
      }
      await file.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Pure boundary check verifying [candidatePath] is strictly inside [tempRoot]
  /// (handling Darwin `/private/var` symlinks and separator boundaries).
  @visibleForTesting
  static bool isPathWithinTempRoot(String candidatePath, String tempRoot) {
    final normCandidate = _canonicalizePath(candidatePath);
    final normRoot = _canonicalizePath(tempRoot);
    if (normCandidate.isEmpty || normRoot.isEmpty) return false;
    if (normCandidate == normRoot) return false;
    final prefix = normRoot.endsWith(Platform.pathSeparator)
        ? normRoot
        : '$normRoot${Platform.pathSeparator}';
    return normCandidate.startsWith(prefix);
  }

  static String _canonicalizePath(String rawPath) {
    var path = File(rawPath).absolute.path;
    try {
      path = File(path).resolveSymbolicLinksSync();
    } catch (_) {
      if (path.startsWith('/private/var/')) {
        path = path.substring('/private'.length);
      }
    }
    if (path.startsWith('/private/var/')) {
      path = path.substring('/private'.length);
    }
    while (path.length > 1 && path.endsWith(Platform.pathSeparator)) {
      path = path.substring(0, path.length - 1);
    }
    return path;
  }
}
