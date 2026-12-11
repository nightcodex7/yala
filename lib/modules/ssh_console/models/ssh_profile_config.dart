// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/utils/ssh_target_helper.dart';

/// Port resolution strategy persisted per router profile.
enum SshPortMode { auto, custom }

/// Supported SSH authentication modes for a router profile.
enum SshAuthMethod {
  password,
  publicKey,
  publicKeyWithPasswordFallback,
  keyboardInteractive,
}

/// Typed source explaining how the active SSH port was resolved.
enum SshPortResolutionSource {
  custom,
  detected,
  confirmedAbsent,
  explicitlyDisabled,
  unavailable,
  mock,
  preLoginDefault,
}

/// Non-secret status result returned by SSH port discovery/resolution.
class SshPortResolution {
  final int port;
  final SshPortResolutionSource source;
  final bool isConfirmed;
  final DropbearSshConfig? dropbearConfig;

  const SshPortResolution({
    required this.port,
    required this.source,
    this.isConfirmed = false,
    this.dropbearConfig,
  });

  bool get isAutoDetected => source == SshPortResolutionSource.detected;
  bool get isCustom => source == SshPortResolutionSource.custom;
  bool get isUnavailable => source == SshPortResolutionSource.unavailable;
}

/// Non-secret metadata view of a stored SSH profile configuration.
/// Safe to keep in UI/controller state and display in diagnostics.
class SshProfileMetadata {
  final String routerId;
  final SshPortMode portMode;
  final int? customPort;
  final SshAuthMethod authMethod;
  final String? sshUsernameOverride;
  final bool hasPasswordOverride;
  final bool hasPrivateKey;
  final String? keyTypeSummary;
  final bool isKeyEncrypted;
  final bool rememberPassphrase;
  final bool hasStoredPassphrase;
  final int revision;
  final bool isCorrupt;
  final String? corruptReason;

  const SshProfileMetadata({
    required this.routerId,
    this.portMode = SshPortMode.auto,
    this.customPort,
    this.authMethod = SshAuthMethod.password,
    this.sshUsernameOverride,
    this.hasPasswordOverride = false,
    this.hasPrivateKey = false,
    this.keyTypeSummary,
    this.isKeyEncrypted = false,
    this.rememberPassphrase = false,
    this.hasStoredPassphrase = false,
    this.revision = 0,
    this.isCorrupt = false,
    this.corruptReason,
  });

  factory SshProfileMetadata.defaults(String routerId) =>
      SshProfileMetadata(routerId: routerId);

  bool get hasCustomPort =>
      portMode == SshPortMode.custom &&
      customPort != null &&
      customPort! >= 1 &&
      customPort! <= 65535;

  bool get hasConfiguredSshSecrets =>
      hasPasswordOverride ||
      hasPrivateKey ||
      (sshUsernameOverride != null && sshUsernameOverride!.trim().isNotEmpty) ||
      authMethod != SshAuthMethod.password;

  bool get requiresKeyPassphrasePrompt =>
      (authMethod == SshAuthMethod.publicKey ||
          authMethod == SshAuthMethod.publicKeyWithPasswordFallback) &&
      hasPrivateKey &&
      isKeyEncrypted &&
      !hasStoredPassphrase;

  bool get requiresInteractiveChallenge =>
      authMethod == SshAuthMethod.keyboardInteractive;

  /// Returns true when the profile has enough non-interactive credentials
  /// (either a usable router/override password or a usable private key).
  bool hasUsableCredentialsFor(model.Router? router) {
    if (isCorrupt) return false;
    final profilePass = router?.password ?? '';
    final hasAnyPass = profilePass.isNotEmpty || hasPasswordOverride;
    switch (authMethod) {
      case SshAuthMethod.password:
        return hasAnyPass;
      case SshAuthMethod.publicKey:
        return hasPrivateKey && (!isKeyEncrypted || hasStoredPassphrase);
      case SshAuthMethod.publicKeyWithPasswordFallback:
        return (hasPrivateKey && (!isKeyEncrypted || hasStoredPassphrase)) ||
            hasAnyPass;
      case SshAuthMethod.keyboardInteractive:
        // Requires live interactive prompts; never uses unattended passwords.
        return false;
    }
  }
}

/// Versioned per-profile SSH configuration stored in `FlutterSecureStorage`.
///
/// Invariants:
/// - `portMode == SshPortMode.auto` => `customPort == null`
/// - `portMode == SshPortMode.custom` => `customPort != null && 1 <= customPort <= 65535`
class SshProfileConfig {
  static const int currentSchemaVersion = 1;

  final int schemaVersion;
  final String routerId;
  final SshPortMode portMode;
  final int? customPort;
  final SshAuthMethod authMethod;
  final String? sshUsernameOverride;
  final String? sshPasswordOverride;
  final String? privateKeyPem;
  final String? keyPassphrase;
  final bool rememberPassphrase;
  final String? keyTypeSummary;
  final bool isKeyEncrypted;
  final int revision;

  SshProfileConfig({
    this.schemaVersion = currentSchemaVersion,
    required this.routerId,
    this.portMode = SshPortMode.auto,
    this.customPort,
    this.authMethod = SshAuthMethod.password,
    String? sshUsernameOverride,
    String? sshPasswordOverride,
    String? privateKeyPem,
    String? keyPassphrase,
    this.rememberPassphrase = false,
    String? keyTypeSummary,
    this.isKeyEncrypted = false,
    this.revision = 0,
  }) : sshUsernameOverride = _cleanOptional(sshUsernameOverride),
       sshPasswordOverride =
           (sshPasswordOverride != null && sshPasswordOverride.isNotEmpty)
           ? sshPasswordOverride
           : null,
       privateKeyPem = _cleanOptional(privateKeyPem),
       keyPassphrase = (keyPassphrase != null && keyPassphrase.isNotEmpty)
           ? keyPassphrase
           : null,
       keyTypeSummary = _cleanOptional(keyTypeSummary) {
    if (portMode == SshPortMode.auto && customPort != null) {
      throw ArgumentError.value(
        customPort,
        'customPort',
        'customPort must be null when portMode is auto',
      );
    }
    if (portMode == SshPortMode.custom && !isValidPort(customPort)) {
      throw ArgumentError.value(
        customPort,
        'customPort',
        'customPort must be between 1 and 65535 when portMode is custom',
      );
    }
  }

  static bool isValidPort(int? port) =>
      port != null && port >= 1 && port <= 65535;

  static String? _cleanOptional(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  factory SshProfileConfig.defaults(String routerId) =>
      SshProfileConfig(routerId: routerId);

  bool get hasPrivateKey =>
      privateKeyPem != null && privateKeyPem!.trim().isNotEmpty;

  bool get hasPasswordOverride =>
      sshPasswordOverride != null && sshPasswordOverride!.isNotEmpty;

  bool get hasStoredPassphrase =>
      keyPassphrase != null && keyPassphrase!.isNotEmpty;

  /// Projects strictly non-secret metadata for UI and state.
  SshProfileMetadata toMetadata() {
    return SshProfileMetadata(
      routerId: routerId,
      portMode: portMode,
      customPort: customPort,
      authMethod: authMethod,
      sshUsernameOverride: sshUsernameOverride,
      hasPasswordOverride: hasPasswordOverride,
      hasPrivateKey: hasPrivateKey,
      keyTypeSummary: keyTypeSummary,
      isKeyEncrypted: isKeyEncrypted,
      rememberPassphrase: rememberPassphrase,
      hasStoredPassphrase: hasStoredPassphrase,
      revision: revision,
    );
  }

  /// Resolves effective username against [router].
  String effectiveUsername(model.Router? router) {
    final override = sshUsernameOverride?.trim();
    if (override != null && override.isNotEmpty) return override;
    final routerUser = router?.username.trim();
    if (routerUser != null && routerUser.isNotEmpty) return routerUser;
    return 'root';
  }

  /// Resolves effective password against [router] (empty string if none).
  /// Never returns LuCI credentials unless [authMethod] permits password auth
  /// and no SSH password override is set.
  String effectivePassword(model.Router? router) {
    if (sshPasswordOverride != null && sshPasswordOverride!.isNotEmpty) {
      return sshPasswordOverride!;
    }
    return router?.password ?? '';
  }

  /// Returns whether a connection attempt can proceed in the given context.
  bool canAttemptConnection(
    model.Router? router, {
    required bool isForegroundInteractive,
    String? sessionPassphrase,
  }) {
    final pass = effectivePassword(router);
    switch (authMethod) {
      case SshAuthMethod.password:
        return pass.isNotEmpty;
      case SshAuthMethod.publicKey:
        if (!hasPrivateKey) return false;
        if (!isKeyEncrypted) return true;
        return hasStoredPassphrase ||
            (isForegroundInteractive &&
                sessionPassphrase != null &&
                sessionPassphrase.isNotEmpty);
      case SshAuthMethod.publicKeyWithPasswordFallback:
        final keyUsable =
            hasPrivateKey &&
            (!isKeyEncrypted ||
                hasStoredPassphrase ||
                (isForegroundInteractive &&
                    sessionPassphrase != null &&
                    sessionPassphrase.isNotEmpty));
        return keyUsable || pass.isNotEmpty;
      case SshAuthMethod.keyboardInteractive:
        return isForegroundInteractive;
    }
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schemaVersion': schemaVersion,
    'routerId': routerId,
    'portMode': portMode.name,
    if (portMode == SshPortMode.custom && customPort != null)
      'customPort': customPort,
    'authMethod': authMethod.name,
    if (sshUsernameOverride != null) 'sshUsernameOverride': sshUsernameOverride,
    if (sshPasswordOverride != null) 'sshPasswordOverride': sshPasswordOverride,
    if (privateKeyPem != null) 'privateKeyPem': privateKeyPem,
    if (rememberPassphrase && keyPassphrase != null)
      'keyPassphrase': keyPassphrase,
    'rememberPassphrase': rememberPassphrase,
    if (keyTypeSummary != null) 'keyTypeSummary': keyTypeSummary,
    'isKeyEncrypted': isKeyEncrypted,
    'revision': revision,
  };

  /// Strictly decodes JSON; throws [FormatException] for invalid, malformed,
  /// invariant-violating, or newer-schema payloads so callers never silently
  /// downgrade to legacy defaults.
  factory SshProfileConfig.fromJsonStrict(
    Map<String, dynamic> json, {
    String? expectedRouterId,
  }) {
    final rawSchema = json['schemaVersion'];
    if (rawSchema is! int || rawSchema < 1) {
      throw const FormatException(
        'Missing or invalid SSH config schemaVersion',
      );
    }
    if (rawSchema > currentSchemaVersion) {
      throw FormatException(
        'Unsupported SSH config schemaVersion $rawSchema (supported: <= $currentSchemaVersion)',
      );
    }

    final rawRouterId = json['routerId']?.toString().trim() ?? '';
    if (rawRouterId.isEmpty) {
      throw const FormatException('Missing SSH config routerId');
    }
    if (expectedRouterId != null &&
        expectedRouterId.isNotEmpty &&
        rawRouterId != expectedRouterId) {
      // Allow migrated IDs only if caller rewrote routerId explicitly; otherwise mismatch is corrupt.
      throw FormatException(
        'SSH config routerId mismatch ($rawRouterId != $expectedRouterId)',
      );
    }

    final rawPortMode = json['portMode']?.toString();
    final SshPortMode portMode;
    if (rawPortMode == SshPortMode.auto.name) {
      portMode = SshPortMode.auto;
    } else if (rawPortMode == SshPortMode.custom.name) {
      portMode = SshPortMode.custom;
    } else {
      throw FormatException('Invalid SSH portMode: $rawPortMode');
    }

    final rawCustomPort = json['customPort'];
    final int? customPort;
    if (rawCustomPort == null) {
      customPort = null;
    } else if (rawCustomPort is int) {
      customPort = rawCustomPort;
    } else if (rawCustomPort is num && rawCustomPort == rawCustomPort.toInt()) {
      customPort = rawCustomPort.toInt();
    } else {
      throw FormatException('Invalid customPort value: $rawCustomPort');
    }

    if (portMode == SshPortMode.auto && customPort != null) {
      throw const FormatException(
        'Invalid SSH config: customPort must be omitted in auto mode',
      );
    }
    if (portMode == SshPortMode.custom && !isValidPort(customPort)) {
      throw FormatException(
        'Invalid SSH config: customPort $customPort out of range (1-65535)',
      );
    }

    final rawAuth =
        json['authMethod']?.toString() ?? SshAuthMethod.password.name;
    final SshAuthMethod authMethod;
    try {
      authMethod = SshAuthMethod.values.byName(rawAuth);
    } catch (_) {
      throw FormatException('Unsupported SSH authMethod: $rawAuth');
    }

    final rawRevision = json['revision'];
    final int revision;
    if (rawRevision == null) {
      revision = 0;
    } else if (rawRevision is int && rawRevision >= 0) {
      revision = rawRevision;
    } else {
      throw FormatException('Invalid SSH config revision: $rawRevision');
    }

    final rawUser = json['sshUsernameOverride'];
    if (rawUser != null && rawUser is! String) {
      throw const FormatException('Invalid sshUsernameOverride');
    }
    final rawPass = json['sshPasswordOverride'];
    if (rawPass != null && rawPass is! String) {
      throw const FormatException('Invalid sshPasswordOverride');
    }
    final rawPem = json['privateKeyPem'];
    if (rawPem != null && rawPem is! String) {
      throw const FormatException('Invalid privateKeyPem');
    }
    final rawPassphrase = json['keyPassphrase'];
    if (rawPassphrase != null && rawPassphrase is! String) {
      throw const FormatException('Invalid keyPassphrase');
    }
    final rawSummary = json['keyTypeSummary'];
    if (rawSummary != null && rawSummary is! String) {
      throw const FormatException('Invalid keyTypeSummary');
    }

    final rememberPassphrase = json['rememberPassphrase'] == true;
    final isKeyEncrypted = json['isKeyEncrypted'] == true;

    return SshProfileConfig(
      schemaVersion: rawSchema,
      routerId: rawRouterId,
      portMode: portMode,
      customPort: customPort,
      authMethod: authMethod,
      sshUsernameOverride: rawUser as String?,
      sshPasswordOverride: rawPass as String?,
      privateKeyPem: rawPem as String?,
      keyPassphrase: rememberPassphrase ? (rawPassphrase as String?) : null,
      rememberPassphrase: rememberPassphrase,
      keyTypeSummary: rawSummary as String?,
      isKeyEncrypted: isKeyEncrypted,
      revision: revision,
    );
  }

  SshProfileConfig copyWith({
    String? routerId,
    SshPortMode? portMode,
    int? customPort,
    bool clearCustomPort = false,
    SshAuthMethod? authMethod,
    String? sshUsernameOverride,
    bool clearSshUsernameOverride = false,
    String? sshPasswordOverride,
    bool clearSshPasswordOverride = false,
    String? privateKeyPem,
    bool clearPrivateKeyPem = false,
    String? keyPassphrase,
    bool clearKeyPassphrase = false,
    bool? rememberPassphrase,
    String? keyTypeSummary,
    bool clearKeyTypeSummary = false,
    bool? isKeyEncrypted,
    int? revision,
  }) {
    final nextMode = portMode ?? this.portMode;
    final nextPort = nextMode == SshPortMode.auto
        ? null
        : (clearCustomPort ? null : (customPort ?? this.customPort));
    return SshProfileConfig(
      schemaVersion: schemaVersion,
      routerId: routerId ?? this.routerId,
      portMode: nextMode,
      customPort: nextPort,
      authMethod: authMethod ?? this.authMethod,
      sshUsernameOverride: clearSshUsernameOverride
          ? null
          : (sshUsernameOverride ?? this.sshUsernameOverride),
      sshPasswordOverride: clearSshPasswordOverride
          ? null
          : (sshPasswordOverride ?? this.sshPasswordOverride),
      privateKeyPem: clearPrivateKeyPem
          ? null
          : (privateKeyPem ?? this.privateKeyPem),
      keyPassphrase: clearKeyPassphrase
          ? null
          : (keyPassphrase ?? this.keyPassphrase),
      rememberPassphrase: rememberPassphrase ?? this.rememberPassphrase,
      keyTypeSummary: clearKeyTypeSummary
          ? null
          : (keyTypeSummary ?? this.keyTypeSummary),
      isKeyEncrypted: isKeyEncrypted ?? this.isKeyEncrypted,
      revision: revision ?? this.revision,
    );
  }
}

/// Result of reading a profile's SSH settings from secure storage.
class SshProfileStorageReadResult {
  final SshProfileConfig? config;
  final bool exists;
  final bool isCorrupt;
  final bool isTemporarilyUnavailable;
  final String? errorMessage;

  const SshProfileStorageReadResult._({
    this.config,
    required this.exists,
    required this.isCorrupt,
    this.isTemporarilyUnavailable = false,
    this.errorMessage,
  });

  const SshProfileStorageReadResult.missing()
    : this._(exists: false, isCorrupt: false);

  const SshProfileStorageReadResult.loaded(SshProfileConfig cfg)
    : this._(config: cfg, exists: true, isCorrupt: false);

  const SshProfileStorageReadResult.corrupt(String message)
    : this._(exists: true, isCorrupt: true, errorMessage: message);

  const SshProfileStorageReadResult.temporarilyUnavailable(String message)
    : this._(
        exists: false,
        isCorrupt: false,
        isTemporarilyUnavailable: true,
        errorMessage: message,
      );

  bool get isRetryable => isTemporarilyUnavailable;

  SshProfileMetadata metadataFor(String routerId) {
    if (isCorrupt) {
      return SshProfileMetadata(
        routerId: routerId,
        isCorrupt: true,
        corruptReason:
            errorMessage ??
            'Stored SSH settings for this profile are unreadable or from a newer version.',
      );
    }
    if (isTemporarilyUnavailable) {
      return SshProfileMetadata.defaults(routerId);
    }
    return config?.toMetadata() ?? SshProfileMetadata.defaults(routerId);
  }
}

/// Status of an SSH profile config storage write/delete operation.
enum SshStorageWriteStatus {
  ok,
  revisionConflict,
  validationError,
  storageError,
}

class SshStorageWriteResult {
  final SshStorageWriteStatus status;
  final SshProfileMetadata? metadata;
  final String? errorMessage;

  const SshStorageWriteResult._({
    required this.status,
    this.metadata,
    this.errorMessage,
  });

  const SshStorageWriteResult.ok(SshProfileMetadata metadata)
    : this._(status: SshStorageWriteStatus.ok, metadata: metadata);

  const SshStorageWriteResult.conflict([String? message])
    : this._(
        status: SshStorageWriteStatus.revisionConflict,
        errorMessage:
            message ??
            'SSH settings were modified concurrently. Reload and try again.',
      );

  const SshStorageWriteResult.validationError(String message)
    : this._(
        status: SshStorageWriteStatus.validationError,
        errorMessage: message,
      );

  const SshStorageWriteResult.storageError(String message)
    : this._(status: SshStorageWriteStatus.storageError, errorMessage: message);

  bool get isOk => status == SshStorageWriteStatus.ok;
  bool get isRetryable => status == SshStorageWriteStatus.storageError;
}

/// Short-lived connection resolution outcome including non-secret metadata
/// and an optional on-demand credentials snapshot (never stored on AppState).
class SshResolvedConnection {
  final String routerId;
  final String rawAddress;
  final String normalizedHost;
  final bool useHttps;
  final int generation;
  final SshPortResolution portResolution;
  final SshProfileMetadata metadata;
  final SshProfileConfig? _credentialsSnapshot;
  final String? errorMessage;
  final bool isCancelled;
  final bool isStorageTemporarilyUnavailable;

  const SshResolvedConnection({
    required this.routerId,
    required this.rawAddress,
    required this.normalizedHost,
    required this.useHttps,
    required this.generation,
    required this.portResolution,
    required this.metadata,
    SshProfileConfig? credentialsSnapshot,
    this.errorMessage,
    this.isCancelled = false,
    this.isStorageTemporarilyUnavailable = false,
  }) : _credentialsSnapshot = credentialsSnapshot;

  int get port => portResolution.port;
  SshPortResolutionSource get portSource => portResolution.source;
  bool get hasValidSettings =>
      !metadata.isCorrupt &&
      !isCancelled &&
      !isStorageTemporarilyUnavailable &&
      errorMessage == null;

  /// Returns short-lived effective credentials for immediate connection dispatch.
  SshProfileConfig? takeCredentialsSnapshot() => _credentialsSnapshot;
}
