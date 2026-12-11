// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/services.dart';
import 'package:yet_another_luci_app/utils/logger.dart';

/// Platform bridge controlling Android `FLAG_SECURE` and iOS screen-capture /
/// App Switcher privacy shielding (`com.nightcode.luci/app_security`).
class ScreenSecurityService {
  static const MethodChannel _defaultChannel = MethodChannel(
    'com.nightcode.luci/app_security',
  );

  static MethodChannel _channel = _defaultChannel;
  static bool? _forceAndroidForTesting;
  static bool? _forceIosForTesting;

  @visibleForTesting
  static void configureForTesting({
    MethodChannel? channel,
    bool? forceAndroid,
    bool? forceIos,
  }) {
    _channel = channel ?? _defaultChannel;
    _forceAndroidForTesting = forceAndroid;
    _forceIosForTesting = forceIos;
  }

  @visibleForTesting
  static void resetForTesting() {
    _channel = _defaultChannel;
    _forceAndroidForTesting = null;
    _forceIosForTesting = null;
  }

  static bool get _isAndroid =>
      _forceAndroidForTesting ?? (!kIsWeb && Platform.isAndroid);

  static bool get _isIos =>
      _forceIosForTesting ??
      (_forceAndroidForTesting == true ? false : (!kIsWeb && Platform.isIOS));

  static bool get _isSupportedPlatform => _isAndroid || _isIos;

  /// Enables or disables screen-capture protection (`FLAG_SECURE` on Android,
  /// secure layer + App Switcher/capture shield on iOS).
  ///
  /// Returns `true` on unsupported platforms or when no native host is attached.
  static Future<bool> setFlagSecureEnabled(bool enabled) async {
    if (!_isSupportedPlatform) return true;
    try {
      final result = await _channel.invokeMethod<bool>(
        'setFlagSecureEnabled',
        <String, dynamic>{'enabled': enabled},
      );
      return result ?? true;
    } on MissingPluginException {
      return true;
    } on PlatformException catch (e) {
      Logger.info(
        'ScreenSecurityService.setFlagSecureEnabled failed: ${e.code}',
      );
      return false;
    }
  }

  /// Queries whether screen-capture protection is currently active on the window.
  static Future<bool> isFlagSecureEnabled() async {
    if (!_isSupportedPlatform) return false;
    try {
      final result = await _channel.invokeMethod<bool>('isFlagSecureEnabled');
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      Logger.info(
        'ScreenSecurityService.isFlagSecureEnabled failed: ${e.code}',
      );
      return false;
    }
  }
}
