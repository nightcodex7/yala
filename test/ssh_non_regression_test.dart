// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/modules/account_access/services/account_access_inspector.dart';
import 'package:yet_another_luci_app/modules/ssh_console/controllers/ssh_console_controller.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_persistent_session_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/ssh_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/services/ssh_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';

class _RecordingSshService implements ISshService {
  final List<
    ({String host, String username, String password, int port, String command})
  >
  calls = [];

  @override
  Future<SshCommandResult> executeCommand({
    required String host,
    required String username,
    required String password,
    required String command,
    int port = 22,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    calls.add((
      host: host,
      username: username,
      password: password,
      port: port,
      command: command,
    ));
    return SshCommandResult(
      exitCode: 0,
      stdout: username,
      stderr: '',
      success: true,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  group('SSH Non-Regression Suite (Release A Scope Guard)', () {
    test(
      'SSH regression suite verifies call paths and inputs unchanged across AccountAccessInspector and RealSshService',
      () async {
        final recordingSsh = _RecordingSshService();
        final mockApi = MockApiService();
        final inspector = AccountAccessInspector(
          apiService: mockApi,
          sshService: recordingSsh,
        );

        final routerWithPassword = model.Router(
          id: 'https://192.168.1.1:8443-admin',
          ipAddress: '192.168.1.1:8443',
          username: 'admin',
          password: 'ssh_password_123',
          useHttps: true,
        );
        await inspector.inspect(
          router: routerWithPassword,
          sysauth: 'mock_sid',
          capabilities: null,
          isReviewerMode: false,
        );

        // Must preserve exact host stripping (:8443 -> host), username, password,
        // Dropbear UCI port forwarding (MockApiService provides port 1194), and empty-password guard
        expect(recordingSsh.calls.length, 1);
        expect(recordingSsh.calls.first.host, '192.168.1.1');
        expect(recordingSsh.calls.first.username, 'admin');
        expect(recordingSsh.calls.first.password, 'ssh_password_123');
        expect(recordingSsh.calls.first.port, 1194);
        expect(recordingSsh.calls.first.command, 'id -u -n');

        // Without custom Dropbear UCI config, default port remains 22
        recordingSsh.calls.clear();
        const fallbackInspector = AccountAccessInspector(
          apiService: null,
          sshService: null,
        );
        expect(fallbackInspector, isNotNull);
        final defaultPortInspector = AccountAccessInspector(
          sshService: recordingSsh,
        );
        await defaultPortInspector.inspect(
          router: routerWithPassword,
          sysauth: 'mock_sid',
          capabilities: null,
          isReviewerMode: false,
        );
        expect(recordingSsh.calls.length, 1);
        expect(recordingSsh.calls.first.port, 22);

        // Empty-password guardrail must still short-circuit without calling SSH
        recordingSsh.calls.clear();
        final routerEmptyPass = routerWithPassword.copyWith(password: '');
        await inspector.inspect(
          router: routerEmptyPass,
          sysauth: 'mock_sid',
          capabilities: null,
          isReviewerMode: false,
        );
        expect(recordingSsh.calls, isEmpty);

        // Router.id & RealSshService default signature remain intact
        expect(
          RouterService.generateId('192.168.1.1:8443', 'admin', true),
          'https://192.168.1.1:8443-admin',
        );
        final realSsh = RealSshService();
        final invalidHostRes = await realSsh.executeCommand(
          host: '   ',
          username: 'root',
          password: 'pw',
          command: 'id',
        );
        expect(invalidHostRes.success, isFalse);
      },
    );

    test(
      'SshConsoleController retains password-only authFailed guard when router password is empty',
      () async {
        final appState = AppState.instance;
        await appState.setReviewerMode(false);
        for (final r in List.of(appState.routers)) {
          await appState.removeRouter(r.id);
        }

        final routerNoPass = model.Router(
          id: 'http://192.168.1.50-root',
          ipAddress: '192.168.1.50',
          username: 'root',
          password: '',
          useHttps: false,
        );
        await appState.addRouter(routerNoPass);
        await appState.selectRouter(routerNoPass.id);

        final container = ProviderContainer();
        addTearDown(container.dispose);

        final sub = container.listen(
          sshConsoleControllerProvider(routerNoPass.id),
          (_, _) {},
        );
        addTearDown(sub.close);

        final state = container.read(
          sshConsoleControllerProvider(routerNoPass.id),
        );
        for (var i = 0; i < 40; i++) {
          final current = container.read(
            sshConsoleControllerProvider(routerNoPass.id),
          );
          if (current.sessionStatus != SshSessionStatus.connecting) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }

        expect(
          container
              .read(sshConsoleControllerProvider(routerNoPass.id))
              .sessionStatus,
          SshSessionStatus.authFailed,
        );
        expect(state.routerId, routerNoPass.id);
      },
    );
  });
}
