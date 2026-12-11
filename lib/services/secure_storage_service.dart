// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show VoidCallback, visibleForTesting;
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/models/biometric_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart';
import 'package:yet_another_luci_app/modules/adguard_home/models/adguard_models.dart';
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import 'package:yet_another_luci_app/utils/url_parser.dart';
import '../utils/logger.dart';

/// Result of a targeted LuCI credential lookup distinguishing empty vault from
/// temporary storage/keychain unavailability so callers can retry safely.
class CredentialLookupResult {
  static const Map<String, String?> _emptyMap = <String, String?>{
    'ipAddress': null,
    'username': null,
    'password': null,
    'useHttps': null,
  };

  final Map<String, String?> credentials;
  final bool isTemporarilyUnavailable;
  final String? errorMessage;

  const CredentialLookupResult._({
    required this.credentials,
    required this.isTemporarilyUnavailable,
    this.errorMessage,
  });

  const CredentialLookupResult.empty()
    : this._(credentials: _emptyMap, isTemporarilyUnavailable: false);

  const CredentialLookupResult.found(Map<String, String?> credentials)
    : this._(credentials: credentials, isTemporarilyUnavailable: false);

  const CredentialLookupResult.temporarilyUnavailable(String message)
    : this._(
        credentials: _emptyMap,
        isTemporarilyUnavailable: true,
        errorMessage: message,
      );

  bool get isRetryable => isTemporarilyUnavailable;
}

enum SecureStorageReadStatus { found, missing, error }

class SecureStorageReadResult {
  final SecureStorageReadStatus status;
  final String? value;

  const SecureStorageReadResult.found(this.value)
    : status = SecureStorageReadStatus.found;

  const SecureStorageReadResult.missing()
    : status = SecureStorageReadStatus.missing,
      value = null;

  const SecureStorageReadResult.error()
    : status = SecureStorageReadStatus.error,
      value = null;
}

class SecureStorageService {
  FlutterSecureStorage get _storage =>
      storageOverrideForTesting ?? const FlutterSecureStorage();

  @visibleForTesting
  static FlutterSecureStorage? storageOverrideForTesting;

  @visibleForTesting
  static Future<void> Function(String stage)? migrationStageHookForTesting;

  @visibleForTesting
  static String? Function(String key, String? actual)?
  verifyReadOverrideForTesting;

  static const String _routersKey = 'routers';
  static const String _selectedRouterKey = 'selectedRouterId';
  static const String _adGuardProfilesKey = 'agh_instance_profiles';
  static const String _biometricPreferencesKey =
      'biometric_security_preferences';
  static const String sshProfileConfigPrefix = 'ssh_profile_config_';
  static const String sshProfilePendingPrefix = 'ssh_profile_config_pending_';

  static String sshProfileConfigKey(String routerId) =>
      '$sshProfileConfigPrefix$routerId';
  static String sshProfilePendingKey(String routerId) =>
      '$sshProfilePendingPrefix$routerId';

  static bool _sshOpLocked = false;
  static final List<Completer<void>> _sshOpWaiters = [];
  static int _sshStorageEpoch = 0;
  static final Map<String, SshProfileConfig> _reviewerSshConfigs = {};
  static final Set<VoidCallback> _sshRevocationListeners = {};

  static int get currentSshStorageEpoch => _sshStorageEpoch;

  static void registerSshRevocationListener(VoidCallback listener) {
    _sshRevocationListeners.add(listener);
  }

  static void unregisterSshRevocationListener(VoidCallback listener) {
    _sshRevocationListeners.remove(listener);
  }

  static void _notifySshRevoked() {
    for (final listener in List<VoidCallback>.from(_sshRevocationListeners)) {
      try {
        listener();
      } catch (_) {}
    }
  }

  static bool isMockSshProfileId(String routerId) =>
      routerId == 'reviewer-mock-router' ||
      routerId.startsWith('reviewer://') ||
      routerId == 'http://192.168.1.1-root-mock';

  static void clearReviewerSshConfigs() {
    _reviewerSshConfigs.clear();
  }

  @visibleForTesting
  static void resetSshStorageStateForTesting() {
    storageOverrideForTesting = null;
    _sshStorageEpoch++;
    _reviewerSshConfigs.clear();
    _sshOpLocked = false;
    while (_sshOpWaiters.isNotEmpty) {
      final waiter = _sshOpWaiters.removeAt(0);
      if (!waiter.isCompleted) {
        waiter.complete();
      }
    }
  }

  /// Serializes SSH/router profile storage mutations & reads via an async mutex
  /// without retaining cross-zone `Future` chains across callers or test zones.
  static Future<T> _serializeSshOp<T>(Future<T> Function() operation) async {
    if (_sshOpLocked) {
      final waiter = Completer<void>();
      _sshOpWaiters.add(waiter);
      await waiter.future;
    }
    _sshOpLocked = true;
    try {
      return await operation();
    } finally {
      if (_sshOpWaiters.isNotEmpty) {
        final next = _sshOpWaiters.removeAt(0);
        if (!next.isCompleted) {
          next.complete();
        }
      } else {
        _sshOpLocked = false;
      }
    }
  }

  Future<void> saveCredentials({
    required String ipAddress,
    required String username,
    required String password,
    required bool useHttps,
  }) async {
    try {
      await _storage.write(key: 'ipAddress', value: ipAddress);
      await _storage.write(key: 'username', value: username);
      await _storage.write(key: 'password', value: password);
      await _storage.write(key: 'useHttps', value: useHttps.toString());
    } catch (e, stack) {
      Logger.exception('Failed to save credentials', e, stack);
      rethrow;
    }
  }

  static bool _isMockRouter(Router r) {
    return r.id == 'reviewer-mock-router' ||
        r.id.startsWith('reviewer://') ||
        r.lastKnownHostname == 'OpenWrt-Reviewer' ||
        (r.id == 'http://192.168.1.1-root' &&
            r.lastKnownHostname == 'OpenWrt-Reviewer');
  }

  static bool _isRetryableStorageError(Object error) =>
      error is PlatformException || error is TimeoutException;

  Future<Map<String, String?>?> _readLegacyCredentials({
    String? requiredNormalizedHost,
  }) async {
    final ipAddress = await _storage.read(key: 'ipAddress');
    if (ipAddress == null || ipAddress.isEmpty) {
      return null;
    }
    if (requiredNormalizedHost != null &&
        _normalizeCredentialHost(ipAddress) != requiredNormalizedHost) {
      return null;
    }
    final fields = await Future.wait<String?>([
      _storage.read(key: 'username'),
      _storage.read(key: 'password'),
      _storage.read(key: 'useHttps'),
    ]);
    final username = fields[0];
    final password = fields[1];
    final useHttps = fields[2];
    if (username == null || password == null) {
      return null;
    }
    if (ipAddress == '192.168.1.1' && username == 'root' && password.isEmpty) {
      final selectedId = await _storage.read(key: _selectedRouterKey);
      if (selectedId == 'reviewer-mock-router' ||
          selectedId?.startsWith('reviewer://') == true) {
        return null;
      }
    }
    return {
      'ipAddress': ipAddress,
      'username': username,
      'password': password,
      'useHttps': useHttps,
    };
  }

  Future<Map<String, String?>> getCredentials() async {
    try {
      final routers = await _readRoutersStrict();
      if (routers.isNotEmpty) {
        final selectedId = routers.length > 1
            ? await _storage.read(key: _selectedRouterKey)
            : null;
        final router = selectedId != null
            ? routers.firstWhere(
                (r) => r.id == selectedId,
                orElse: () => routers.first,
              )
            : routers.first;
        if (_isMockRouter(router)) {
          return CredentialLookupResult._emptyMap;
        }
        return {
          'ipAddress': router.ipAddress,
          'username': router.username,
          'password': router.password,
          'useHttps': router.useHttps.toString(),
        };
      }

      return await _readLegacyCredentials() ?? CredentialLookupResult._emptyMap;
    } on MissingPluginException {
      return CredentialLookupResult._emptyMap;
    } catch (e, stack) {
      if (_isRetryableStorageError(e)) {
        Logger.warning(
          'Secure storage temporarily unavailable reading credentials: $e',
        );
      } else {
        Logger.exception('Failed to get credentials', e, stack);
      }
      return CredentialLookupResult._emptyMap;
    }
  }

  static String _normalizeCredentialHost(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final parsed = UrlParser.parse(trimmed).hostWithPort.trim().toLowerCase();
    return parsed.isNotEmpty ? parsed : trimmed.toLowerCase();
  }

  /// Looks up stored credentials strictly for [ipAddress] using targeted key
  /// reads and returns a typed retryable result when the vault is locked.
  Future<CredentialLookupResult> lookupCredentialsForHost(
    String ipAddress,
    bool useHttps,
  ) async {
    final targetHost = _normalizeCredentialHost(ipAddress);
    if (targetHost.isEmpty) {
      return const CredentialLookupResult.empty();
    }

    try {
      List<Router> routers;
      try {
        routers = await _readRoutersStrict();
      } on FormatException catch (e, stack) {
        Logger.exception(
          'Malformed routers list during credential lookup',
          e,
          stack,
        );
        routers = const [];
      }

      final matchingRouters = routers
          .where((r) => _normalizeCredentialHost(r.ipAddress) == targetHost)
          .toList();

      if (matchingRouters.isNotEmpty) {
        final selectedId = matchingRouters.length > 1
            ? await _storage.read(key: _selectedRouterKey)
            : null;
        matchingRouters.sort((a, b) {
          final aHttps = a.useHttps == useHttps ? 0 : 1;
          final bHttps = b.useHttps == useHttps ? 0 : 1;
          if (aHttps != bHttps) return aHttps.compareTo(bHttps);
          final aSelected = a.id == selectedId ? 0 : 1;
          final bSelected = b.id == selectedId ? 0 : 1;
          return aSelected.compareTo(bSelected);
        });
        final router = matchingRouters.first;
        return CredentialLookupResult.found({
          'ipAddress': router.ipAddress,
          'username': router.username,
          'password': router.password,
          'useHttps': router.useHttps.toString(),
        });
      }

      final legacy = await _readLegacyCredentials(
        requiredNormalizedHost: targetHost,
      );
      if (legacy != null) {
        return CredentialLookupResult.found(legacy);
      }
      return const CredentialLookupResult.empty();
    } on MissingPluginException {
      return const CredentialLookupResult.empty();
    } catch (e, stack) {
      if (_isRetryableStorageError(e)) {
        Logger.warning(
          'Secure storage temporarily unavailable for host $ipAddress: $e',
        );
        return const CredentialLookupResult.temporarilyUnavailable(
          'Secure storage is temporarily unavailable (device may be locked).',
        );
      }
      Logger.exception(
        'Failed to get credentials for host $ipAddress',
        e,
        stack,
      );
      return const CredentialLookupResult.empty();
    }
  }

  /// Looks up stored credentials strictly for [ipAddress] so a background
  /// session renewal for one router never reads another router's secret.
  Future<Map<String, String?>> getCredentialsForHost(
    String ipAddress,
    bool useHttps,
  ) async {
    final res = await lookupCredentialsForHost(ipAddress, useHttps);
    return res.credentials;
  }

  Future<void> clearCredentials() async {
    try {
      await _storage.delete(key: 'ipAddress');
      await _storage.delete(key: 'username');
      await _storage.delete(key: 'password');
      await _storage.delete(key: 'useHttps');
    } catch (e, stack) {
      Logger.exception('Failed to clear credentials', e, stack);
      // Don't rethrow as this is often called during cleanup
    }
  }

  Future<String?> readValue(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (e, stack) {
      Logger.exception('Failed to read value for key: $key', e, stack);
      return null;
    }
  }

  /// Reads [key] while distinguishing a truly absent entry from a read error
  /// so migration paths never overwrite unreadable values.
  Future<SecureStorageReadResult> readValueWithStatus(String key) async {
    try {
      final value = await _storage.read(key: key);
      if (value == null) {
        return const SecureStorageReadResult.missing();
      }
      return SecureStorageReadResult.found(value);
    } catch (e, stack) {
      Logger.exception('Failed to read value for key: $key', e, stack);
      return const SecureStorageReadResult.error();
    }
  }

  Future<void> writeValue(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
    } catch (e, stack) {
      Logger.exception('Failed to write value for key: $key', e, stack);
      rethrow;
    }
  }

  Future<void> deleteValue(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (e, stack) {
      Logger.exception('Failed to delete value for key: $key', e, stack);
      rethrow;
    }
  }

  /// Purges stored AdGuard credentials for a specific router ID.
  Future<void> deleteAdGuardCredentials(String routerId) async {
    try {
      await _storage.delete(key: 'agh_creds_$routerId');
      await _storage.delete(key: 'agh_creds_local_$routerId');
    } catch (e, stack) {
      Logger.exception(
        'Failed to delete AdGuard credentials for router: $routerId',
        e,
        stack,
      );
    }
  }

  /// Retrieves stored AdGuard instance profiles.
  Future<List<AdGuardInstanceProfile>> getAdGuardProfiles() async {
    try {
      final jsonString = await _storage.read(key: _adGuardProfilesKey);
      if (jsonString == null || jsonString.isEmpty) return [];
      final List<dynamic> jsonList = jsonDecode(jsonString);
      return jsonList
          .whereType<Map>()
          .map(
            (e) =>
                AdGuardInstanceProfile.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList();
    } catch (e, stack) {
      Logger.exception('Failed to get AdGuard instance profiles', e, stack);
      return [];
    }
  }

  /// Saves a list of AdGuard instance profiles.
  Future<void> saveAdGuardProfiles(
    List<AdGuardInstanceProfile> profiles,
  ) async {
    try {
      final jsonList = profiles.map((p) => p.toJson()).toList();
      await _storage.write(
        key: _adGuardProfilesKey,
        value: jsonEncode(jsonList),
      );
    } catch (e, stack) {
      Logger.exception('Failed to save AdGuard instance profiles', e, stack);
      rethrow;
    }
  }

  /// Saves or updates a single AdGuard instance profile.
  Future<void> saveAdGuardProfile(AdGuardInstanceProfile profile) async {
    try {
      final profiles = await getAdGuardProfiles();
      final updated = [
        for (final p in profiles)
          if (p.id != profile.id) p,
        profile,
      ];
      await saveAdGuardProfiles(updated);
    } catch (e, stack) {
      Logger.exception(
        'Failed to save AdGuard instance profile: ${profile.id}',
        e,
        stack,
      );
      rethrow;
    }
  }

  /// Deletes an AdGuard instance profile and its credentials.
  Future<void> deleteAdGuardProfile(String profileId) async {
    try {
      final profiles = await getAdGuardProfiles();
      final updated = profiles.where((p) => p.id != profileId).toList();
      await saveAdGuardProfiles(updated);
      await _storage.delete(key: 'agh_creds_$profileId');
    } catch (e, stack) {
      Logger.exception(
        'Failed to delete AdGuard instance profile: $profileId',
        e,
        stack,
      );
      rethrow;
    }
  }

  /// Saves instance-scoped AdGuard credentials.
  Future<void> saveAdGuardCredentialsForInstance(
    String instanceId,
    String username,
    String password,
  ) async {
    try {
      await _storage.write(
        key: 'agh_creds_$instanceId',
        value: jsonEncode({'username': username, 'password': password}),
      );
    } catch (e, stack) {
      Logger.exception(
        'Failed to save AdGuard credentials for instance: $instanceId',
        e,
        stack,
      );
      rethrow;
    }
  }

  /// Retrieves the active AdGuard profile ID for the specified router context.
  Future<String?> getActiveAdGuardProfileId(String routerId) async {
    try {
      return await _storage.read(key: 'agh_active_profile_$routerId');
    } catch (e, stack) {
      Logger.exception(
        'Failed to get active AdGuard profile ID for router: $routerId',
        e,
        stack,
      );
      return null;
    }
  }

  /// Persists the active AdGuard profile ID for the specified router context.
  Future<void> saveActiveAdGuardProfileId(
    String routerId,
    String profileId,
  ) async {
    try {
      await _storage.write(
        key: 'agh_active_profile_$routerId',
        value: profileId,
      );
    } catch (e, stack) {
      Logger.exception(
        'Failed to save active AdGuard profile ID for router: $routerId',
        e,
        stack,
      );
      rethrow;
    }
  }

  /// Clears the active AdGuard profile ID for the specified router context.
  Future<void> clearActiveAdGuardProfileId(String routerId) async {
    try {
      await _storage.delete(key: 'agh_active_profile_$routerId');
    } catch (e, stack) {
      Logger.exception(
        'Failed to clear active AdGuard profile ID for router: $routerId',
        e,
        stack,
      );
    }
  }

  Future<void> saveRouters(List<Router> routers) async {
    try {
      final cleanList = routers.where((r) => !_isMockRouter(r)).toList();
      final jsonList = cleanList.map((r) => r.toJson()).toList();
      await _storage.write(key: _routersKey, value: jsonEncode(jsonList));
    } catch (e, stack) {
      Logger.exception('Failed to save routers', e, stack);
      rethrow;
    }
  }

  Future<List<Router>> _readRoutersStrict() async {
    final jsonString = await _storage.read(key: _routersKey);
    if (jsonString == null || jsonString.isEmpty) return [];
    final decoded = jsonDecode(jsonString);
    if (decoded is! List) {
      throw const FormatException('Stored routers list is not a JSON array.');
    }
    return decoded
        .whereType<Map>()
        .map((e) => Router.fromJson(Map<String, dynamic>.from(e)))
        .where(
          (r) => r.id.isNotEmpty && r.ipAddress.isNotEmpty && !_isMockRouter(r),
        )
        .toList();
  }

  Future<List<Router>> getRouters() async {
    try {
      return await _readRoutersStrict();
    } catch (e, stack) {
      Logger.exception('Failed to get routers', e, stack);
      return [];
    }
  }

  Future<void> deleteRouter(String id) async {
    return _serializeSshOp(() async {
      try {
        _sshStorageEpoch++;
        _notifySshRevoked();
        final routers = await getRouters();
        final updated = routers.where((r) => r.id != id).toList();
        await saveRouters(updated);
        await deleteAdGuardCredentials(id);
        await clearActiveAdGuardProfileId(id);
        await _deleteSshProfileConfigInternal(id);
        // Remove local AdGuard profiles associated with this router; preserve external profiles!
        final profiles = await getAdGuardProfiles();
        final keptProfiles = profiles.where((p) => p.routerId != id).toList();
        if (keptProfiles.length != profiles.length) {
          await saveAdGuardProfiles(keptProfiles);
        }
      } catch (e, stack) {
        Logger.exception('Failed to delete router: $id', e, stack);
        rethrow;
      }
    });
  }

  Future<void> updateRouter(Router router, {String? oldId}) async {
    return _serializeSshOp(() async {
      try {
        final targetId = oldId ?? router.id;
        final routers = await getRouters();
        final isIdMigration = oldId != null && oldId != router.id;

        // Never overwrite an existing profile on router ID collision.
        if (isIdMigration && routers.any((r) => r.id == router.id)) {
          throw StateError(
            'Router ID collision migrating $oldId -> ${router.id}',
          );
        }

        final verifiedOldSecureKeys = <String>[];
        String? verifiedOldSpeedLimitPrefKey;
        var hasPendingSshMigration = false;
        String? pendingSshSourceKey;

        if (isIdMigration) {
          await migrationStageHookForTesting?.call('before_copy_secondary');

          // Check SSH config destination collision / pending state BEFORE router commit.
          final sshDestKey = sshProfileConfigKey(router.id);
          final existingSshDest = await _storage.read(key: sshDestKey);
          if (existingSshDest != null && existingSshDest.isNotEmpty) {
            throw StateError(
              'SSH config destination collision migrating $oldId -> ${router.id}',
            );
          }

          final sshPendingKey = sshProfilePendingKey(router.id);
          final existingPending = await _storage.read(key: sshPendingKey);
          if (existingPending != null && existingPending.isNotEmpty) {
            final parsedPending = _parsePendingSshMigration(existingPending);
            if (parsedPending == null ||
                parsedPending.pendingFromOldId != oldId) {
              throw StateError(
                'Pending SSH config collision migrating $oldId -> ${router.id}',
              );
            }
            hasPendingSshMigration = true;
            pendingSshSourceKey = sshProfileConfigKey(oldId);
          } else {
            final sshOldKey = sshProfileConfigKey(oldId);
            final oldSshRaw = await _storage.read(key: sshOldKey);
            if (oldSshRaw != null && oldSshRaw.isNotEmpty) {
              final rewritten = _rewriteSshConfigRouterId(oldSshRaw, router.id);
              final pendingEnvelope = jsonEncode(<String, dynamic>{
                'pendingMigrationFrom': oldId,
                'targetRouterId': router.id,
                'payload': rewritten,
              });
              await _storage.write(key: sshPendingKey, value: pendingEnvelope);
              final verifiedPending =
                  verifyReadOverrideForTesting?.call(
                    sshPendingKey,
                    await _storage.read(key: sshPendingKey),
                  ) ??
                  await _storage.read(key: sshPendingKey);
              if (verifiedPending != pendingEnvelope) {
                throw StateError(
                  'Read-back verification failed staging SSH config $oldId -> ${router.id}',
                );
              }
              hasPendingSshMigration = true;
              pendingSshSourceKey = sshOldKey;
            }
          }

          // Phase A: Copy new router-ID-keyed entries and read-back verify BEFORE
          // changing the router list or deleting any old key.
          final keySpecs =
              <({String oldKey, String newKey, String Function(String)? map})>[
                (
                  oldKey: 'agh_creds_$oldId',
                  newKey: 'agh_creds_${router.id}',
                  map: null,
                ),
                (
                  oldKey: 'agh_creds_local_$oldId',
                  newKey: 'agh_creds_local_${router.id}',
                  map: null,
                ),
                (
                  oldKey: 'agh_active_profile_$oldId',
                  newKey: 'agh_active_profile_${router.id}',
                  map: (v) => v == 'local_$oldId' ? 'local_${router.id}' : v,
                ),
                (
                  oldKey: 'ssh_saved_commands_$oldId',
                  newKey: 'ssh_saved_commands_${router.id}',
                  map: null,
                ),
                (
                  oldKey: 'dashboard_preferences:$oldId',
                  newKey: 'dashboard_preferences:${router.id}',
                  map: null,
                ),
                (
                  oldKey: 'parental_controls_store_v1:$oldId',
                  newKey: 'parental_controls_store_v1:${router.id}',
                  map: null,
                ),
                (
                  oldKey: 'router_capabilities_$oldId',
                  newKey: 'router_capabilities_${router.id}',
                  map: null,
                ),
              ];

          for (final spec in keySpecs) {
            final migrated = await _copyAndVerifySecureKey(
              spec.oldKey,
              spec.newKey,
              transform: spec.map,
            );
            if (migrated) {
              verifiedOldSecureKeys.add(spec.oldKey);
            }
          }

          final migratedPrefs = await _copyAndVerifySpeedLimitsPref(
            'router_${oldId}_speed_limits',
            'router_${router.id}_speed_limits',
          );
          if (migratedPrefs) {
            verifiedOldSpeedLimitPrefKey = 'router_${oldId}_speed_limits';
          }

          await _migrateAdGuardProfiles(oldId, router.id);
          await migrationStageHookForTesting?.call('after_copy_secondary');
        }

        // Phase B: Commit updated router entry and verify read-back before deleting old keys.
        final hasTargetOnDisk = routers.any((r) => r.id == targetId);
        final updated = hasTargetOnDisk
            ? [
                for (final r in routers)
                  if (r.id == targetId) router else r,
              ]
            : [...routers, router];
        await saveRouters(updated);

        final verifiedRouters = await getRouters();
        final persisted = verifiedRouters
            .where((r) => r.id == router.id)
            .firstOrNull;
        if (persisted == null || persisted.password != router.password) {
          throw StateError(
            'Router write verification failed during update of ${router.id}',
          );
        }

        if (isIdMigration && hasPendingSshMigration) {
          final promoted = await _promotePendingSshMigrationInternal(
            targetRouterId: router.id,
            expectedOldId: oldId,
          );
          if (promoted && pendingSshSourceKey != null) {
            verifiedOldSecureKeys.add(pendingSshSourceKey);
          }
        }

        await migrationStageHookForTesting?.call('after_save_routers');

        if (isIdMigration) {
          try {
            if (await getSelectedRouterId() == oldId) {
              await saveSelectedRouterId(router.id);
              final verifiedSelected =
                  verifyReadOverrideForTesting?.call(
                    _selectedRouterKey,
                    await getSelectedRouterId(),
                  ) ??
                  await getSelectedRouterId();
              if (verifiedSelected != router.id) {
                Logger.warning(
                  'Selected router verification mismatch for ${router.id}',
                );
              }
            }
          } catch (e, stack) {
            Logger.exception('Failed migrating selected router ID', e, stack);
          }

          await migrationStageHookForTesting?.call('after_save_selected');

          // Phase C: Delete old keys ONLY after new records are persisted and verified.
          for (final oldKey in verifiedOldSecureKeys) {
            try {
              await _storage.delete(key: oldKey);
            } catch (e, stack) {
              Logger.exception(
                'Failed deleting obsolete storage key $oldKey',
                e,
                stack,
              );
            }
          }
          if (hasPendingSshMigration) {
            try {
              await _storage.delete(key: sshProfilePendingKey(router.id));
            } catch (e, stack) {
              Logger.exception(
                'Failed deleting pending SSH migration key for ${router.id}',
                e,
                stack,
              );
            }
          }
          if (verifiedOldSpeedLimitPrefKey != null) {
            try {
              final prefs = await SharedPreferences.getInstance();
              await prefs.remove(verifiedOldSpeedLimitPrefKey);
            } catch (e, stack) {
              Logger.exception(
                'Failed deleting obsolete preference $verifiedOldSpeedLimitPrefKey',
                e,
                stack,
              );
            }
          }
          _sshStorageEpoch++;
          _notifySshRevoked();
          await migrationStageHookForTesting?.call('after_delete_old');
        }
      } catch (e, stack) {
        Logger.exception('Failed to update router: ${router.id}', e, stack);
        rethrow;
      }
    });
  }

  Future<void> _migrateAdGuardProfiles(String oldId, String newId) async {
    try {
      final profiles = await getAdGuardProfiles();
      final hasLocalCollision = profiles.any((p) => p.id == 'local_$newId');
      bool profilesChanged = false;
      final updatedProfiles = profiles.map((p) {
        if (p.routerId == oldId) {
          profilesChanged = true;
          final nextId =
              (!hasLocalCollision &&
                  p.type == AdGuardInstanceType.localRouter &&
                  p.id == 'local_$oldId')
              ? 'local_$newId'
              : null;
          return p.copyWith(id: nextId, routerId: newId);
        }
        return p;
      }).toList();
      if (profilesChanged) {
        await saveAdGuardProfiles(updatedProfiles);
        final verified = await getAdGuardProfiles();
        if (!verified.any((p) => p.routerId == newId)) {
          Logger.warning('AdGuard profile migration read-back missed $newId');
        }
      }
    } catch (e, stack) {
      Logger.exception(
        'Failed migrating AdGuard profiles $oldId -> $newId',
        e,
        stack,
      );
    }
  }

  /// Copies [oldKey] -> [newKey] in secure storage and verifies read-back before
  /// returning `true` (indicating the caller may delete [oldKey]).
  /// Skips without overwriting if [newKey] already contains a non-empty value.
  Future<bool> _copyAndVerifySecureKey(
    String oldKey,
    String newKey, {
    String Function(String value)? transform,
  }) async {
    if (oldKey == newKey) return false;
    try {
      final existingNew = await _storage.read(key: newKey);
      if (existingNew != null && existingNew.isNotEmpty) {
        // Collision guard: never overwrite pre-existing destination key.
        return false;
      }
      final value = await _storage.read(key: oldKey);
      if (value == null || value.isEmpty) {
        return false;
      }
      final mappedValue = transform != null ? transform(value) : value;
      await _storage.write(key: newKey, value: mappedValue);
      final actualReadBack = await _storage.read(key: newKey);
      final verified = verifyReadOverrideForTesting != null
          ? verifyReadOverrideForTesting!(newKey, actualReadBack)
          : actualReadBack;
      if (verified != mappedValue) {
        Logger.warning(
          'Read-back verification failed migrating $oldKey -> $newKey; preserving $oldKey',
        );
        return false;
      }
      return true;
    } catch (e, stack) {
      Logger.exception(
        'Failed migrating storage key $oldKey -> $newKey',
        e,
        stack,
      );
      return false;
    }
  }

  Future<bool> _copyAndVerifySpeedLimitsPref(
    String oldKey,
    String newKey,
  ) async {
    if (oldKey == newKey) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final existingNew = prefs.getString(newKey);
      if (existingNew != null && existingNew.isNotEmpty) {
        return false;
      }
      final value = prefs.getString(oldKey);
      if (value == null || value.isEmpty) {
        return false;
      }
      await prefs.setString(newKey, value);
      final verified = verifyReadOverrideForTesting != null
          ? verifyReadOverrideForTesting!(newKey, prefs.getString(newKey))
          : prefs.getString(newKey);
      if (verified != value) {
        Logger.warning(
          'Preference read-back verification failed $oldKey -> $newKey; preserving $oldKey',
        );
        return false;
      }
      return true;
    } catch (e, stack) {
      Logger.exception(
        'Failed migrating speed-limits preference $oldKey -> $newKey',
        e,
        stack,
      );
      return false;
    }
  }

  Future<void> saveSelectedRouterId(String? id) async {
    try {
      if (id == null ||
          id == 'reviewer-mock-router' ||
          id.startsWith('reviewer://')) {
        await _storage.delete(key: _selectedRouterKey);
      } else {
        await _storage.write(key: _selectedRouterKey, value: id);
      }
    } catch (e, stack) {
      Logger.exception('Failed to save selected router ID', e, stack);
      rethrow;
    }
  }

  Future<String?> getSelectedRouterId() async {
    try {
      return await _storage.read(key: _selectedRouterKey);
    } catch (e, stack) {
      Logger.exception('Failed to get selected router ID', e, stack);
      return null;
    }
  }

  /// Loads persisted granular biometric security preferences.
  Future<BiometricPreferences> getBiometricPreferences() async {
    try {
      final raw = await _storage.read(key: _biometricPreferencesKey);
      if (raw == null || raw.isEmpty) {
        return const BiometricPreferences();
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return BiometricPreferences.fromJson(
          Map<String, dynamic>.from(decoded),
        );
      }
      return const BiometricPreferences();
    } catch (e, stack) {
      Logger.exception('Failed to load biometric preferences', e, stack);
      return const BiometricPreferences();
    }
  }

  /// Persists granular biometric security preferences.
  Future<void> saveBiometricPreferences(BiometricPreferences prefs) async {
    try {
      await _storage.write(
        key: _biometricPreferencesKey,
        value: jsonEncode(prefs.toJson()),
      );
    } catch (e, stack) {
      Logger.exception('Failed to save biometric preferences', e, stack);
      rethrow;
    }
  }

  /// Destructive recovery wipe: clears all stored router credentials, AdGuard
  /// credentials/profiles, SSH profile configurations, and resets biometric
  /// preferences to defaults so an inaccessible biometric lock can never expose
  /// existing stored secrets.
  Future<void> clearAllSecretsForBiometricRecovery() async {
    _sshStorageEpoch++;
    _notifySshRevoked();
    clearReviewerSshConfigs();
    return _serializeSshOp(() async {
      try {
        _sshStorageEpoch++;
        final all = await _storage.readAll();
        final allKeys = List<String>.of(all.keys);
        await _storage.delete(key: _routersKey);
        await _storage.delete(key: _selectedRouterKey);
        await _storage.delete(key: _adGuardProfilesKey);
        await _storage.delete(key: _biometricPreferencesKey);
        await clearCredentials();
        for (final key in allKeys) {
          if (key.startsWith('agh_creds_') ||
              key.startsWith('agh_active_profile_') ||
              key.startsWith(sshProfileConfigPrefix)) {
            await _storage.delete(key: key);
          }
        }
        final remaining = await _storage.readAll();
        for (final key in List<String>.of(remaining.keys)) {
          if (key.startsWith(sshProfileConfigPrefix)) {
            throw StateError('Failed to verify wipe of SSH key $key');
          }
        }
      } catch (e, stack) {
        Logger.exception(
          'Failed to clear secrets during biometric recovery',
          e,
          stack,
        );
        rethrow;
      }
    });
  }

  /// Reads the SSH configuration for [routerId] through the shared storage owner.
  Future<SshProfileStorageReadResult> readSshProfileConfig(String routerId) {
    final trimmed = routerId.trim();
    if (trimmed.isEmpty) {
      return Future.value(const SshProfileStorageReadResult.missing());
    }
    return _serializeSshOp(() => _readSshProfileConfigInternal(trimmed));
  }

  Future<SshProfileStorageReadResult> _readSshProfileConfigInternal(
    String routerId,
  ) async {
    if (isMockSshProfileId(routerId)) {
      final mockCfg = _reviewerSshConfigs[routerId];
      return mockCfg != null
          ? SshProfileStorageReadResult.loaded(mockCfg)
          : const SshProfileStorageReadResult.missing();
    }
    try {
      // Narrow read: load live SSH record first and consult pending migration
      // entry only when recovery is relevant.
      var raw = await _storage.read(key: sshProfileConfigKey(routerId));
      if (raw == null || raw.isEmpty) {
        final pendingRaw = await _storage.read(
          key: sshProfilePendingKey(routerId),
        );
        if (pendingRaw != null && pendingRaw.isNotEmpty) {
          final pending = _parsePendingSshMigration(pendingRaw);
          if (pending != null) {
            final routers = await _readRoutersStrict();
            final targetCommitted = routers.any((r) => r.id == routerId);
            final oldStillPresent = routers.any(
              (r) => r.id == pending.pendingFromOldId,
            );
            if (targetCommitted && !oldStillPresent) {
              final promoted = await _promotePendingSshMigrationInternal(
                targetRouterId: routerId,
                expectedOldId: pending.pendingFromOldId,
              );
              if (promoted) {
                await _storage.delete(
                  key: sshProfileConfigKey(pending.pendingFromOldId),
                );
                await _storage.delete(key: sshProfilePendingKey(routerId));
                raw = await _storage.read(key: sshProfileConfigKey(routerId));
              }
            }
          }
        }
      }
      if (raw == null || raw.isEmpty) {
        return const SshProfileStorageReadResult.missing();
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return const SshProfileStorageReadResult.corrupt(
          'SSH settings record is not a valid JSON object.',
        );
      }
      final cfg = SshProfileConfig.fromJsonStrict(
        Map<String, dynamic>.from(decoded),
        expectedRouterId: routerId,
      );
      return SshProfileStorageReadResult.loaded(cfg);
    } on MissingPluginException {
      return const SshProfileStorageReadResult.missing();
    } on FormatException catch (e) {
      return SshProfileStorageReadResult.corrupt(e.message);
    } catch (e, stack) {
      if (_isRetryableStorageError(e)) {
        Logger.warning(
          'Secure storage temporarily unavailable reading SSH config for $routerId: $e',
        );
        return const SshProfileStorageReadResult.temporarilyUnavailable(
          'Secure storage is temporarily unavailable (device may be locked). Unlock and try again.',
        );
      }
      Logger.exception(
        'Failed reading SSH profile configuration for $routerId',
        e,
        stack,
      );
      return SshProfileStorageReadResult.corrupt(
        'Unable to read SSH settings record ($e).',
      );
    }
  }

  /// Atomically writes [config] with compare-and-save revision and epoch checks.
  Future<SshStorageWriteResult> saveSshProfileConfig(
    SshProfileConfig config, {
    int? expectedRevision,
    int? expectedStorageEpoch,
    bool allowOverwriteCorrupt = false,
  }) {
    return _serializeSshOp(() async {
      if (expectedStorageEpoch != null &&
          expectedStorageEpoch != _sshStorageEpoch) {
        return const SshStorageWriteResult.conflict();
      }
      if (isMockSshProfileId(config.routerId)) {
        final existing = _reviewerSshConfigs[config.routerId];
        final currentRev = existing?.revision ?? 0;
        if (expectedRevision != null && currentRev != expectedRevision) {
          return const SshStorageWriteResult.conflict();
        }
        final saved = config.copyWith(revision: currentRev + 1);
        _reviewerSshConfigs[config.routerId] = saved;
        return SshStorageWriteResult.ok(saved.toMetadata());
      }

      try {
        final current = await _readSshProfileConfigInternal(config.routerId);
        if (current.isTemporarilyUnavailable) {
          return SshStorageWriteResult.storageError(
            current.errorMessage ??
                'Secure storage is temporarily unavailable. Unlock your device and try again.',
          );
        }
        if (current.isCorrupt && !allowOverwriteCorrupt) {
          return SshStorageWriteResult.conflict(
            current.errorMessage ??
                'Existing SSH settings record is unreadable. Reset it before saving.',
          );
        }
        final currentRev = current.config?.revision ?? 0;
        if (expectedRevision != null && currentRev != expectedRevision) {
          return const SshStorageWriteResult.conflict();
        }
        if (expectedStorageEpoch != null &&
            expectedStorageEpoch != _sshStorageEpoch) {
          return const SshStorageWriteResult.conflict();
        }

        final nextConfig = config.copyWith(revision: currentRev + 1);
        final key = sshProfileConfigKey(config.routerId);
        final payload = jsonEncode(nextConfig.toJson());
        await _storage.write(key: key, value: payload);
        final readBack =
            verifyReadOverrideForTesting?.call(
              key,
              await _storage.read(key: key),
            ) ??
            await _storage.read(key: key);
        if (readBack != payload) {
          return const SshStorageWriteResult.storageError(
            'Read-back verification failed after saving SSH settings.',
          );
        }
        return SshStorageWriteResult.ok(nextConfig.toMetadata());
      } catch (e, stack) {
        Logger.exception(
          'Failed saving SSH profile configuration for ${config.routerId}',
          e,
          stack,
        );
        return SshStorageWriteResult.storageError(
          'Failed saving SSH settings: $e',
        );
      }
    });
  }

  /// Deletes SSH configuration and any pending migration records for [routerId].
  Future<void> deleteSshProfileConfig(String routerId) {
    final trimmed = routerId.trim();
    if (trimmed.isEmpty) return Future<void>.value();
    _sshStorageEpoch++;
    _notifySshRevoked();
    return _serializeSshOp(() => _deleteSshProfileConfigInternal(trimmed));
  }

  Future<void> _deleteSshProfileConfigInternal(String routerId) async {
    if (isMockSshProfileId(routerId)) {
      _reviewerSshConfigs.remove(routerId);
      return;
    }
    final liveKey = sshProfileConfigKey(routerId);
    final pendingKey = sshProfilePendingKey(routerId);
    await _storage.delete(key: liveKey);
    await _storage.delete(key: pendingKey);

    // Clean up any pending migration records originating from this router ID.
    final all = await _storage.readAll();
    final orphanedPending = <String>[];
    for (final entry in List<MapEntry<String, String>>.of(all.entries)) {
      if (entry.key.startsWith(sshProfilePendingPrefix)) {
        final parsed = _parsePendingSshMigration(entry.value);
        if (parsed != null && parsed.pendingFromOldId == routerId) {
          orphanedPending.add(entry.key);
          await _storage.delete(key: entry.key);
        }
      }
    }

    final verifyLive = await _storage.read(key: liveKey);
    final verifyPending = await _storage.read(key: pendingKey);
    if ((verifyLive != null && verifyLive.isNotEmpty) ||
        (verifyPending != null && verifyPending.isNotEmpty)) {
      throw StateError(
        'Failed to verify deletion of SSH settings for $routerId',
      );
    }
    for (final orphanKey in orphanedPending) {
      final verifyOrphan = await _storage.read(key: orphanKey);
      if (verifyOrphan != null && verifyOrphan.isNotEmpty) {
        throw StateError(
          'Failed to verify deletion of pending SSH key $orphanKey',
        );
      }
    }
  }

  /// Deletes ALL SSH configuration keys (live, pending, and orphaned).
  Future<void> clearAllSshProfileConfigs() {
    _sshStorageEpoch++;
    _notifySshRevoked();
    clearReviewerSshConfigs();
    return _serializeSshOp(() async {
      _sshStorageEpoch++;
      final all = await _storage.readAll();
      for (final key in List<String>.of(all.keys)) {
        if (key.startsWith(sshProfileConfigPrefix)) {
          await _storage.delete(key: key);
        }
      }
      final remaining = await _storage.readAll();
      for (final key in List<String>.of(remaining.keys)) {
        if (key.startsWith(sshProfileConfigPrefix)) {
          throw StateError('Failed to verify wipe of SSH key $key');
        }
      }
    });
  }

  ({String pendingFromOldId, String targetRouterId, String payload})?
  _parsePendingSshMigration(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final oldId = decoded['pendingMigrationFrom']?.toString();
      final targetId = decoded['targetRouterId']?.toString();
      final payload = decoded['payload']?.toString();
      if (oldId == null ||
          oldId.isEmpty ||
          targetId == null ||
          targetId.isEmpty ||
          payload == null ||
          payload.isEmpty) {
        return null;
      }
      return (
        pendingFromOldId: oldId,
        targetRouterId: targetId,
        payload: payload,
      );
    } catch (_) {
      return null;
    }
  }

  String _rewriteSshConfigRouterId(String rawJson, String newRouterId) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is Map) {
        final map = Map<String, dynamic>.from(decoded);
        map['routerId'] = newRouterId;
        return jsonEncode(map);
      }
    } catch (_) {}
    return rawJson;
  }

  Future<bool> _promotePendingSshMigrationInternal({
    required String targetRouterId,
    required String expectedOldId,
  }) async {
    final pendingKey = sshProfilePendingKey(targetRouterId);
    final rawPending = await _storage.read(key: pendingKey);
    if (rawPending == null || rawPending.isEmpty) return false;
    final parsed = _parsePendingSshMigration(rawPending);
    if (parsed == null ||
        parsed.pendingFromOldId != expectedOldId ||
        parsed.targetRouterId != targetRouterId) {
      return false;
    }
    final destKey = sshProfileConfigKey(targetRouterId);
    final existingDest = await _storage.read(key: destKey);
    if (existingDest != null && existingDest.isNotEmpty) {
      return false;
    }
    await _storage.write(key: destKey, value: parsed.payload);
    final actualReadBack = await _storage.read(key: destKey);
    final verified = verifyReadOverrideForTesting != null
        ? verifyReadOverrideForTesting!(destKey, actualReadBack)
        : actualReadBack;
    if (verified != parsed.payload) {
      await _storage.delete(key: destKey);
      throw StateError(
        'Read-back verification failed promoting SSH config for $targetRouterId',
      );
    }
    return true;
  }
}
