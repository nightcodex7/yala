// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/screens/login_screen.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/utils/gateway_utils.dart';
import 'package:yet_another_luci_app/utils/http_client_manager.dart';

/// Shared helper for showing the logout confirmation dialog and navigating back
/// to [LoginScreen] with consistent cleanup across screens.
class LogoutDialogHelper {
  const LogoutDialogHelper._();

  /// Builds a header-bar icon button that opens the shared logout dialog.
  static Widget buildAppBarAction(BuildContext context, AppState appState) {
    final l10n = AppLocalizations.of(context);
    final isReviewer = appState.reviewerModeEnabled;

    return IconButton(
      key: const ValueKey('appbar_logout_btn'),
      icon: Icon(
        Icons.logout_rounded,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
      tooltip: isReviewer
          ? 'Exit Reviewer Mode'
          : (l10n?.tileLogout ?? 'Logout'),
      onPressed: () => show(context, appState),
    );
  }

  /// Shows the confirmation dialog for logging out (or exiting Reviewer Mode),
  /// clears active session/certificates, and resets navigation to [LoginScreen].
  static Future<void> show(BuildContext context, AppState appState) {
    final rootNavigator = Navigator.of(context, rootNavigator: true);
    final isReviewer = appState.reviewerModeEnabled;
    final l10n = AppLocalizations.of(context);

    return showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          actionsOverflowButtonSpacing: 8,
          actionsOverflowDirection: VerticalDirection.down,
          title: Text(
            isReviewer
                ? 'Exit Reviewer Mode?'
                : (l10n?.dialogLogoutTitle ?? 'Logout?'),
          ),
          content: SingleChildScrollView(
            child: Text(
              isReviewer
                  ? 'Are you sure you want to exit Reviewer Mode and return to the login screen?'
                  : (l10n?.dialogLogoutMessage ??
                        'Are you sure you want to logout?'),
            ),
          ),
          actions: <Widget>[
            TextButton(
              child: Text(l10n?.actionCancel ?? 'Cancel'),
              onPressed: () {
                Navigator.of(dialogContext).pop();
              },
            ),
            TextButton(
              child: Text(isReviewer ? 'Exit' : (l10n?.tileLogout ?? 'Logout')),
              onPressed: () async {
                await appState.logout();
                // Clear all accepted certificates on logout
                await HttpClientManager().clearAcceptedCertificates();
                if (!rootNavigator.mounted) return;

                final creds = isReviewer
                    ? <String, String?>{}
                    : await SecureStorageService().getCredentials();
                final detectedGateway = await GatewayUtils.detectGatewayIp();
                final effectiveIp =
                    (creds['ipAddress'] != null &&
                        creds['ipAddress']!.isNotEmpty)
                    ? creds['ipAddress']
                    : detectedGateway;

                if (!rootNavigator.mounted) return;
                await rootNavigator.pushAndRemoveUntil(
                  MaterialPageRoute(
                    builder: (_) => LoginScreen(
                      initialIp: isReviewer ? detectedGateway : effectiveIp,
                      initialUsername: isReviewer ? 'root' : creds['username'],
                      initialPassword:
                          (isReviewer ||
                              appState
                                  .biometricPreferences
                                  .protectsLoginScreenSavedCredentials)
                          ? null
                          : creds['password'],
                      autoPromptBiometrics: false,
                    ),
                  ),
                  (Route<dynamic> route) => false,
                );
              },
            ),
          ],
        );
      },
    );
  }
}
