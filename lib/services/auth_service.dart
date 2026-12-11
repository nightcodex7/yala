// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/local_network_permission_service.dart';
import 'package:yet_another_luci_app/services/secure_storage_service.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/utils/logger.dart';
import 'package:yet_another_luci_app/utils/url_parser.dart';

class RealAuthService implements IAuthService {
  final SecureStorageService _secureStorageService = SecureStorageService();
  final IApiService _apiService;

  String? _sysauth;
  String? _ipAddress;
  bool _useHttps = false;

  int _authEpoch = 0;
  bool _isPasswordTransitionActive = false;

  @override
  int get authEpoch => _authEpoch;

  @override
  int startPasswordTransition() {
    _authEpoch++;
    _isPasswordTransitionActive = true;
    Logger.info(
      'Auth epoch advanced to $_authEpoch: Password transition started',
    );
    return _authEpoch;
  }

  @override
  void completePasswordTransition({
    required String newToken,
    required String newPassword,
    required String ipAddress,
    required bool useHttps,
  }) {
    _authEpoch++;
    _isPasswordTransitionActive = false;
    _sysauth = newToken;
    _ipAddress = ipAddress;
    _useHttps = useHttps;
    Logger.info(
      'Auth epoch advanced to $_authEpoch: Password transition completed',
    );
  }

  @override
  void cancelPasswordTransition() {
    _authEpoch++;
    _isPasswordTransitionActive = false;
    Logger.info(
      'Auth epoch advanced to $_authEpoch: Password transition cancelled',
    );
  }

  @override
  void updateSessionToken(String? token) {
    _sysauth = token;
  }

  RealAuthService(this._apiService) {
    if (_apiService is RealApiService) {
      _apiService.onSessionRenew = _renewSession;
    }
  }

  static String _normalizeTargetHost(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final parsed = UrlParser.parse(trimmed).hostWithPort.trim().toLowerCase();
    return parsed.isNotEmpty ? parsed : trimmed.toLowerCase();
  }

  Future<String?> _renewSession(String ipAddress, bool useHttps) async {
    if (_isPasswordTransitionActive) {
      Logger.info(
        'Session renewal rejected: password transition active in epoch $_authEpoch',
      );
      return null;
    }
    final targetIp = ipAddress.trim().isNotEmpty
        ? ipAddress.trim()
        : (_ipAddress?.trim() ?? '');
    if (targetIp.isEmpty) {
      return null;
    }
    final normalizedTarget = _normalizeTargetHost(targetIp);
    final activeHost = _ipAddress != null
        ? _normalizeTargetHost(_ipAddress!)
        : '';
    if (activeHost.isNotEmpty && activeHost != normalizedTarget) {
      Logger.info(
        'Session renewal rejected: target host $targetIp does not match active router $_ipAddress',
      );
      return null;
    }
    final capturedEpoch = _authEpoch;

    final credentials = await _secureStorageService.getCredentialsForHost(
      targetIp,
      useHttps,
    );
    if (capturedEpoch != _authEpoch || _isPasswordTransitionActive) {
      Logger.info(
        'Discarding stale session renewal credentials from expired auth epoch $capturedEpoch (current: $_authEpoch)',
      );
      return null;
    }
    final user = credentials['username'];
    final pass = credentials['password'];
    if (user == null || pass == null) {
      return null;
    }

    try {
      final result = await _apiService.authenticate(
        targetIp,
        user,
        pass,
        useHttps,
      );
      final latestActiveHost = _ipAddress != null
          ? _normalizeTargetHost(_ipAddress!)
          : '';
      if (capturedEpoch != _authEpoch ||
          _isPasswordTransitionActive ||
          (latestActiveHost.isNotEmpty &&
              latestActiveHost != normalizedTarget)) {
        Logger.info(
          'Discarding stale session renewal result from expired auth epoch $capturedEpoch (current: $_authEpoch)',
        );
        return null;
      }
      if (result.isSuccess && result.token != null) {
        _sysauth = result.token;
        _ipAddress = targetIp;
        _useHttps = result.actualUseHttps;
        return result.token;
      }
    } catch (e) {
      Logger.warning('Failed to transparently renew session: $e');
    }
    return null;
  }

  @override
  String? get sysauth => _sysauth;
  @override
  String? get ipAddress => _ipAddress;
  @override
  bool get useHttps => _useHttps;
  AuthResult? _lastAuthResult;
  AuthResult? get lastAuthResult => _lastAuthResult;

  @override
  bool get isAuthenticated => _sysauth != null;

  @override
  Future<void> login(
    String ipAddress,
    String username,
    String password,
    bool useHttps, {
    BuildContext? context,
  }) async {
    final capturedEpoch = ++_authEpoch;
    _lastAuthResult = null;
    final result = await _apiService.authenticate(
      ipAddress,
      username,
      password,
      useHttps,
    );
    if (capturedEpoch != _authEpoch) {
      Logger.info(
        'Discarding stale login result from expired auth epoch $capturedEpoch (current: $_authEpoch)',
      );
      return;
    }

    _lastAuthResult = result;
    if (result.isSuccess && result.token != null) {
      _sysauth = result.token;
      _ipAddress = ipAddress;
      _useHttps = result.actualUseHttps;

      await _secureStorageService.saveCredentials(
        ipAddress: ipAddress,
        username: username,
        password: password,
        useHttps: result.actualUseHttps,
      );

      if (result.actualUseHttps != useHttps) {
        Logger.info(
          'Protocol changed from ${useHttps ? "HTTPS" : "HTTP"} to ${result.actualUseHttps ? "HTTPS" : "HTTP"} due to redirect',
        );
      }
    } else {
      _sysauth = null;
    }
  }

  @override
  Future<bool> tryAutoLogin(
    String? ipAddress,
    String? username,
    String? password,
    bool? useHttps, {
    bool force = false,
    BuildContext? context,
  }) async {
    if (!force && isAuthenticated) {
      return true;
    }

    if (force) {
      _sysauth = null;
    }

    if (ipAddress != null &&
        username != null &&
        password != null &&
        useHttps != null) {
      final access =
          await LocalNetworkPermissionService.evaluateDestinationAccessNoPrompt(
            host: ipAddress,
          );
      if (!access.isAllowed) {
        _lastAuthResult = const AuthResult(
          status: AuthStatus.unreachable,
          failureCause: AuthFailureCause.hostUnreachable,
          errorHint: AuthErrorHint.permissionBlocked,
          technicalDetail: 'LOCAL_NETWORK_DENIED',
        );
        return false;
      }
      await login(
        ipAddress,
        username,
        password,
        useHttps,
        context: (context != null && context.mounted) ? context : null,
      );
      return isAuthenticated;
    }

    final credentials = await _secureStorageService.getCredentials();
    final ip = credentials['ipAddress'];
    final user = credentials['username'];
    final pass = credentials['password'];
    final storedHttps = credentials['useHttps'] == 'true';

    if (ip != null && user != null && pass != null) {
      final access =
          await LocalNetworkPermissionService.evaluateDestinationAccessNoPrompt(
            host: ip,
          );
      if (!access.isAllowed) {
        _lastAuthResult = const AuthResult(
          status: AuthStatus.unreachable,
          failureCause: AuthFailureCause.hostUnreachable,
          errorHint: AuthErrorHint.permissionBlocked,
          technicalDetail: 'LOCAL_NETWORK_DENIED',
        );
        return false;
      }
      await login(
        ip,
        user,
        pass,
        storedHttps,
        context: context?.mounted == true ? context : null,
      );
      return isAuthenticated;
    }

    return false;
  }

  @override
  Future<void> logout() async {
    _authEpoch++;
    _lastAuthResult = null;
    _sysauth = null;
    _ipAddress = null;
    _useHttps = false;
    // Session token cleared. Saved router profile credentials in SecureStorageService are preserved
    // so auto-login on app restart or router profile selection functions reliably.
  }

  @override
  Future<bool> checkRouterAvailability(
    String ipAddress,
    bool useHttps, {
    BuildContext? context,
  }) async {
    if (ipAddress.isEmpty) return false;

    try {
      final result = await _apiService.call(
        ipAddress,
        '',
        useHttps,
        object: 'system',
        method: 'board',
        params: {},
      );
      return result != null;
    } catch (e) {
      return false;
    }
  }
}
