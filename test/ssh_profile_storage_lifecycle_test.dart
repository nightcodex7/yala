// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/json_export/json_export_service.dart';
import 'package:yet_another_luci_app/modules/ssh_console/models/saved_ssh_command.dart';
import 'package:yet_another_luci_app/modules/ssh_console/models/ssh_profile_config.dart';
import 'package:yet_another_luci_app/modules/ssh_console/services/saved_commands_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const oldRouterId = 'http://192.168.1.1-root';
  const newRouterId = 'https://192.168.1.1-root';

  model.Router makeRouter(String id, {bool https = false}) {
    return model.Router(
      id: id,
      ipAddress: '192.168.1.1',
      username: 'root',
      password: 'LuciPassword!',
      useHttps: https,
      name: 'Lab Router',
    );
  }

  SshProfileConfig sampleConfig(String routerId) {
    return SshProfileConfig(
      routerId: routerId,
      portMode: SshPortMode.custom,
      customPort: 2244,
      authMethod: SshAuthMethod.publicKeyWithPasswordFallback,
      sshUsernameOverride: 'sshadmin',
      sshPasswordOverride: 'SshSecretOverride!',
      privateKeyPem:
          '-----BEGIN OPENSSH PRIVATE KEY-----\nDUMMY\n-----END OPENSSH PRIVATE KEY-----',
      keyPassphrase: 'KeyPassphraseSecret!',
      rememberPassphrase: true,
      keyTypeSummary: 'OpenSSH Ed25519 (encrypted)',
      isKeyEncrypted: true,
    );
  }

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Yet Another LuCI App',
      packageName: 'com.nightcode.yala',
      version: '2.2.5',
      buildNumber: '220',
      buildSignature: '',
    );
    SecureStorageService.migrationStageHookForTesting = null;
    SecureStorageService.verifyReadOverrideForTesting = null;
    SecureStorageService.resetSshStorageStateForTesting();
  });

  tearDown(() {
    SecureStorageService.migrationStageHookForTesting = null;
    SecureStorageService.verifyReadOverrideForTesting = null;
    SecureStorageService.resetSshStorageStateForTesting();
  });

  group('SshProfileConfig Strict Schema & Validation', () {
    test('enforces port invariants cleanly', () {
      expect(
        () => SshProfileConfig(
          routerId: oldRouterId,
          portMode: SshPortMode.auto,
          customPort: 2222,
        ),
        throwsArgumentError,
      );
      expect(
        () => SshProfileConfig(
          routerId: oldRouterId,
          portMode: SshPortMode.custom,
          customPort: 0,
        ),
        throwsArgumentError,
      );
      expect(
        () => SshProfileConfig(
          routerId: oldRouterId,
          portMode: SshPortMode.custom,
          customPort: 70000,
        ),
        throwsArgumentError,
      );
    });

    test(
      'surfaces corrupt or newer-schema records without silent fallback and preserves raw data until reset',
      () async {
        final key = SecureStorageService.sshProfileConfigKey(oldRouterId);
        FlutterSecureStorage.setMockInitialValues({
          key: jsonEncode({
            'schemaVersion': 99,
            'routerId': oldRouterId,
            'portMode': 'custom',
            'customPort': 2244,
          }),
        });
        final storage = SecureStorageService();

        final readRes = await storage.readSshProfileConfig(oldRouterId);
        expect(readRes.isCorrupt, isTrue);
        expect(readRes.errorMessage, contains('schemaVersion 99'));

        // Normal save is blocked while corrupt unless allowOverwriteCorrupt: true
        final blockedSave = await storage.saveSshProfileConfig(
          SshProfileConfig(
            routerId: oldRouterId,
            portMode: SshPortMode.custom,
            customPort: 2222,
          ),
        );
        expect(blockedSave.status, SshStorageWriteStatus.revisionConflict);
        expect(
          (await storage.readSshProfileConfig(oldRouterId)).isCorrupt,
          isTrue,
        );

        // Explicit reset / allowOverwriteCorrupt succeeds
        final resetSave = await storage.saveSshProfileConfig(
          SshProfileConfig(
            routerId: oldRouterId,
            portMode: SshPortMode.custom,
            customPort: 2222,
          ),
          allowOverwriteCorrupt: true,
        );
        expect(resetSave.isOk, isTrue);
        final reloaded = await storage.readSshProfileConfig(oldRouterId);
        expect(reloaded.config?.customPort, 2222);
      },
    );

    test(
      'compare-and-save rejects stale revision and storage epoch conflicts',
      () async {
        final storage = SecureStorageService();
        final epochBefore = SecureStorageService.currentSshStorageEpoch;
        final first = await storage.saveSshProfileConfig(
          sampleConfig(oldRouterId),
          expectedRevision: 0,
          expectedStorageEpoch: epochBefore,
        );
        expect(first.isOk, isTrue);
        expect(first.metadata?.revision, 1);

        // Stale revision 0 conflicts cleanly
        final staleRev = await storage.saveSshProfileConfig(
          sampleConfig(oldRouterId).copyWith(customPort: 3333),
          expectedRevision: 0,
        );
        expect(staleRev.status, SshStorageWriteStatus.revisionConflict);
        expect(
          (await storage.readSshProfileConfig(oldRouterId)).config?.customPort,
          2244,
        );

        // Stale epoch after delete conflicts cleanly
        await storage.deleteSshProfileConfig(oldRouterId);
        final staleEpoch = await storage.saveSshProfileConfig(
          sampleConfig(oldRouterId),
          expectedStorageEpoch: epochBefore,
        );
        expect(staleEpoch.status, SshStorageWriteStatus.revisionConflict);
        expect(
          (await storage.readSshProfileConfig(oldRouterId)).exists,
          isFalse,
        );
      },
    );
  });

  group('Router Rename/ID Migration Crash Recovery & Collision Safety', () {
    test('migrates SSH profile config cleanly and rewrites routerId', () async {
      final storage = SecureStorageService();
      await storage.saveRouters([makeRouter(oldRouterId)]);
      await storage.saveSelectedRouterId(oldRouterId);
      await storage.saveSshProfileConfig(sampleConfig(oldRouterId));

      await storage.updateRouter(
        makeRouter(newRouterId, https: true),
        oldId: oldRouterId,
      );

      final migrated = await storage.readSshProfileConfig(newRouterId);
      expect(migrated.config?.routerId, newRouterId);
      expect(migrated.config?.customPort, 2244);
      expect(migrated.config?.sshUsernameOverride, 'sshadmin');
      expect((await storage.readSshProfileConfig(oldRouterId)).exists, isFalse);

      const rawStore = FlutterSecureStorage();
      expect(
        await rawStore.read(
          key: SecureStorageService.sshProfilePendingKey(newRouterId),
        ),
        isNull,
      );
    });

    test(
      'crash at after_copy_secondary preserves old key and isolates pending from wrong target',
      () async {
        final storage = SecureStorageService();
        await storage.saveRouters([makeRouter(oldRouterId)]);
        await storage.saveSelectedRouterId(oldRouterId);
        await storage.saveSshProfileConfig(sampleConfig(oldRouterId));

        SecureStorageService.migrationStageHookForTesting = (stage) async {
          if (stage == 'after_copy_secondary') {
            throw StateError('Simulated crash after staging pending SSH key');
          }
        };

        await expectLater(
          storage.updateRouter(
            makeRouter(newRouterId, https: true),
            oldId: oldRouterId,
          ),
          throwsStateError,
        );

        // Old profile still owns its SSH config; uncommitted newRouterId does NOT read pending
        expect(
          (await storage.readSshProfileConfig(oldRouterId)).config?.customPort,
          2244,
        );
        expect(
          (await storage.readSshProfileConfig(newRouterId)).exists,
          isFalse,
        );

        // Retrying without simulated crash resumes and completes migration
        SecureStorageService.migrationStageHookForTesting = null;
        await storage.updateRouter(
          makeRouter(newRouterId, https: true),
          oldId: oldRouterId,
        );
        expect(
          (await storage.readSshProfileConfig(newRouterId)).config?.customPort,
          2244,
        );
        expect(
          (await storage.readSshProfileConfig(oldRouterId)).exists,
          isFalse,
        );
      },
    );

    test(
      'crash at after_save_routers auto-promotes pending SSH config on next read',
      () async {
        final storage = SecureStorageService();
        await storage.saveRouters([makeRouter(oldRouterId)]);
        await storage.saveSshProfileConfig(sampleConfig(oldRouterId));

        const rawStore = FlutterSecureStorage();
        await rawStore.write(
          key: SecureStorageService.sshProfilePendingKey(newRouterId),
          value: jsonEncode({
            'pendingMigrationFrom': oldRouterId,
            'targetRouterId': newRouterId,
            'payload': jsonEncode(sampleConfig(newRouterId).toJson()),
          }),
        );
        await storage.saveRouters([makeRouter(newRouterId, https: true)]);

        final recovered = await storage.readSshProfileConfig(newRouterId);
        expect(recovered.config?.customPort, 2244);
        expect(recovered.config?.routerId, newRouterId);
        expect(
          await rawStore.read(
            key: SecureStorageService.sshProfilePendingKey(newRouterId),
          ),
          isNull,
        );
        expect(
          (await storage.readSshProfileConfig(oldRouterId)).exists,
          isFalse,
        );
      },
    );

    test(
      'destination collision aborts migration without clobbering existing profile SSH config',
      () async {
        final storage = SecureStorageService();
        await storage.saveRouters([makeRouter(oldRouterId)]);
        await storage.saveSshProfileConfig(sampleConfig(oldRouterId));
        // Orphaned/existing config already at newRouterId
        await storage.saveSshProfileConfig(
          SshProfileConfig(
            routerId: newRouterId,
            portMode: SshPortMode.custom,
            customPort: 9022,
          ),
        );

        await expectLater(
          storage.updateRouter(
            makeRouter(newRouterId, https: true),
            oldId: oldRouterId,
          ),
          throwsStateError,
        );

        expect(
          (await storage.readSshProfileConfig(oldRouterId)).config?.customPort,
          2244,
        );
        expect(
          (await storage.readSshProfileConfig(newRouterId)).config?.customPort,
          9022,
        );
      },
    );
  });

  group(
    'Deletion, Recreated Profile Safety, Reviewer Isolation & Export Exclusion',
    () {
      test(
        'removeRouter verifies deletion, clears orphaned pending records, and recreated ID starts clean',
        () async {
          final storage = SecureStorageService();
          final routerService = RouterService();
          await routerService.addRouter(makeRouter(oldRouterId));
          await storage.saveSshProfileConfig(sampleConfig(oldRouterId));

          const rawStore = FlutterSecureStorage();
          await rawStore.write(
            key: SecureStorageService.sshProfilePendingKey(newRouterId),
            value: jsonEncode({
              'pendingMigrationFrom': oldRouterId,
              'targetRouterId': newRouterId,
              'payload': jsonEncode(sampleConfig(newRouterId).toJson()),
            }),
          );

          await routerService.removeRouter(oldRouterId);
          expect(
            (await storage.readSshProfileConfig(oldRouterId)).exists,
            isFalse,
          );
          expect(
            await rawStore.read(
              key: SecureStorageService.sshProfilePendingKey(newRouterId),
            ),
            isNull,
          );

          // Recreating the same router ID later yields clean defaults
          await routerService.addRouter(makeRouter(oldRouterId));
          final recreated = await storage.readSshProfileConfig(oldRouterId);
          expect(recreated.exists, isFalse);
        },
      );

      test(
        'clearAllSecretsForBiometricRecovery wipes all SSH configs and reviewer configs',
        () async {
          final storage = SecureStorageService();
          await storage.saveSshProfileConfig(sampleConfig(oldRouterId));
          await storage.saveSshProfileConfig(
            sampleConfig('reviewer-mock-router'),
          );

          await storage.clearAllSecretsForBiometricRecovery();
          expect(
            (await storage.readSshProfileConfig(oldRouterId)).exists,
            isFalse,
          );
          expect(
            (await storage.readSshProfileConfig('reviewer-mock-router')).exists,
            isFalse,
          );
        },
      );

      test(
        'reviewer SSH config stays off disk and never persists across wipe',
        () async {
          final storage = SecureStorageService();
          await storage.saveSshProfileConfig(
            sampleConfig('reviewer-mock-router'),
          );
          const rawStore = FlutterSecureStorage();
          expect(
            await rawStore.read(
              key: SecureStorageService.sshProfileConfigKey(
                'reviewer-mock-router',
              ),
            ),
            isNull,
          );
          expect(
            (await storage.readSshProfileConfig(
              'reviewer-mock-router',
            )).config?.customPort,
            2244,
          );

          SecureStorageService.clearReviewerSshConfigs();
          expect(
            (await storage.readSshProfileConfig('reviewer-mock-router')).exists,
            isFalse,
          );
        },
      );

      test(
        'JSON configuration export strictly excludes SSH profile config, keys, passphrases, and overrides',
        () async {
          final appState = AppState.instance;
          await appState.initializationFuture;
          await appState.logout();
          await appState.routerService?.clearAllRouters();

          final router = makeRouter(oldRouterId);
          await appState.addRouter(router);
          await appState.selectRouter(router.id);

          final storage = SecureStorageService();
          await storage.saveSshProfileConfig(sampleConfig(router.id));
          await SavedCommandsService().save(
            router.id,
            SavedSshCommand(
              id: 'cmd1',
              routerId: router.id,
              name: 'Uptime',
              command: 'uptime',
              createdAt: DateTime(2026),
            ),
          );

          final doc = await ConfigExportService.buildAllCategoriesExport(
            appState,
          );
          final encoded = jsonEncode(doc);

          expect(encoded, isNot(contains('SshSecretOverride!')));
          expect(encoded, isNot(contains('KeyPassphraseSecret!')));
          expect(encoded, isNot(contains('BEGIN OPENSSH PRIVATE KEY')));
          expect(encoded, isNot(contains('ssh_profile_config')));
          expect(encoded, contains('uptime'));
        },
      );
    },
  );
}
