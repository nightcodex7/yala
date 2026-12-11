// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:yet_another_luci_app/config/app_config.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/utils/logger.dart';

/// Resolved distribution update channel for [UpdateCheckerService].
enum AppUpdateChannel { playStore, fdroid, githubIosBeta, githubStable }

/// Parsing outcome for an F-Droid `/api/v1/packages/{appId}` response.
enum FdroidReleaseStatus { available, noReleases, invalidPayload }

/// Structured result produced by [UpdateCheckerService.parseFdroidReleaseResponse].
class FdroidReleaseParseResult {
  final FdroidReleaseStatus status;
  final String? latestVersion;
  final String? errorReason;

  const FdroidReleaseParseResult._({
    required this.status,
    this.latestVersion,
    this.errorReason,
  });

  const FdroidReleaseParseResult.available(String version)
    : this._(status: FdroidReleaseStatus.available, latestVersion: version);

  const FdroidReleaseParseResult.noReleases()
    : this._(status: FdroidReleaseStatus.noReleases);

  const FdroidReleaseParseResult.invalidPayload(String reason)
    : this._(status: FdroidReleaseStatus.invalidPayload, errorReason: reason);
}

enum _UpdateOutcomeKind {
  updateAvailable,
  upToDate,
  aheadOfRelease,
  apiResourceNotFound404,
  emptyPublishedReleases,
  noReleasesFound,
  connectionOrApiError,
}

class _UpdateCheckOutcome {
  final _UpdateOutcomeKind kind;
  final String? currentVersion;
  final String? latestVersion;
  final String? releaseNotes;
  final String? downloadUrl;

  const _UpdateCheckOutcome({
    required this.kind,
    this.currentVersion,
    this.latestVersion,
    this.releaseNotes,
    this.downloadUrl,
  });

  const _UpdateCheckOutcome.connectionOrApiError()
    : this(kind: _UpdateOutcomeKind.connectionOrApiError);
}

/// Manages manual update checks across GitHub Releases and F-Droid.
/// For Play Store builds, in-app update checks are completely disabled.
/// For F-Droid builds and F-Droid-installed Community builds, checks query F-Droid.
/// For iOS IPA sideloadable builds, it checks for the latest iOS beta release.
/// For standard Android Community builds, it checks for the latest stable GitHub release.
class UpdateCheckerService {
  @visibleForTesting
  static const String githubReleasesUrl =
      'https://api.github.com/repos/nightcodex7/yala/releases';

  @visibleForTesting
  static const String fdroidApiBaseUrl = 'https://f-droid.org/api/v1/packages/';

  @visibleForTesting
  static const String fdroidPackagePageUrl =
      'https://f-droid.org/packages/com.nightcode.luci/';

  static const Duration _requestTimeout = Duration(seconds: 10);

  /// Exact set of recognized Android F-Droid client package IDs.
  /// Runtime installer detection is a best-effort heuristic fallback;
  /// compile-time [AppConfig.isFdroidBuild] remains authoritative.
  static const Set<String> _fdroidInstallers = {
    'org.fdroid.fdroid',
    'org.fdroid.basic',
    'org.fdroid.fdroid.privileged',
    'com.looker.droidify',
    'com.machiav3lli.fdroid',
    'com.machiav3lli.fdroid.neo',
  };

  static bool _isChecking = false;
  static DialogRoute<void>? _activeOutcomeRoute;
  static NavigatorState? _activeOutcomeNavigator;
  static bool _activeOutcomePending = false;

  @visibleForTesting
  static DialogRoute<void> Function(
    BuildContext context,
    WidgetBuilder builder,
  )?
  debugOutcomeRouteBuilder;

  @visibleForTesting
  static NavigatorState Function(BuildContext context)?
  debugRootNavigatorResolver;

  @visibleForTesting
  static bool get isCheckingForTesting => _isChecking;

  @visibleForTesting
  static bool get hasActiveOutcomeDialogForTesting => _hasActiveOutcomeDialog();

  @visibleForTesting
  static void resetForTesting() {
    _isChecking = false;
    _activeOutcomeRoute = null;
    _activeOutcomeNavigator = null;
    _activeOutcomePending = false;
    debugOutcomeRouteBuilder = null;
    debugRootNavigatorResolver = null;
  }

  /// Returns true when [installerStore] exactly matches an allowlisted F-Droid client.
  @visibleForTesting
  static bool isFdroidInstaller(String? installerStore) {
    final normalized = installerStore?.trim().toLowerCase() ?? '';
    return _fdroidInstallers.contains(normalized);
  }

  static Future<String?> _getInstallerStoreSafe() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return info.installerStore;
    } catch (_) {
      return null;
    }
  }

  /// Resolves the authoritative update channel using exact precedence:
  /// 1. Play Store flavor -> [AppUpdateChannel.playStore]
  /// 2. Compile-time F-Droid flag or explicit `isFdroid: true` -> [AppUpdateChannel.fdroid]
  /// 3. iOS IPA build -> [AppUpdateChannel.githubIosBeta] (never runs Android installer lookup)
  /// 4. Runtime Android F-Droid installer -> [AppUpdateChannel.fdroid]
  /// 5. Everything else -> [AppUpdateChannel.githubStable]
  static Future<AppUpdateChannel> resolveUpdateChannel({
    bool? isIpa,
    bool? isFdroid,
    Future<String?> Function()? installerStoreProvider,
  }) async {
    if (!AppConfig.isCommunityFlavor) {
      return AppUpdateChannel.playStore;
    }
    if (AppConfig.isFdroidBuild || isFdroid == true) {
      return AppUpdateChannel.fdroid;
    }
    if (isIpa ?? AppConfig.isIpaBuild) {
      return AppUpdateChannel.githubIosBeta;
    }

    final installerStore = installerStoreProvider != null
        ? await installerStoreProvider()
        : await _getInstallerStoreSafe();
    if (isFdroidInstaller(installerStore)) {
      return AppUpdateChannel.fdroid;
    }

    return AppUpdateChannel.githubStable;
  }

  /// Validates an F-Droid `versionName` against strict 3-part `X.Y.Z` release format
  /// matching `fdroiddata` tags (`^v[0-9]+\.[0-9]+\.[0-9]+$`), stripping optional leading `v`.
  @visibleForTesting
  static String? normalizeAndValidateFdroidVersion(String raw) {
    final version = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
    if (!RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version)) {
      return null;
    }
    return version;
  }

  /// Parses an F-Droid `/api/v1/packages/{appId}` JSON payload with strict checks:
  /// - Requires `packageName == expectedPackageName`
  /// - Requires `packages` list
  /// - Accepts `versionCode` and `suggestedVersionCode` only when `is int && > 0`
  /// - Ignores invalid `versionCode` values while retaining valid `versionName` entries
  /// - Matches positive `suggestedVersionCode` only against published entries;
  ///   never synthesizes a version from `suggestedVersionCode`.
  @visibleForTesting
  static FdroidReleaseParseResult parseFdroidReleaseResponse(
    dynamic decoded, {
    String expectedPackageName = AppConfig.androidPackageId,
  }) {
    if (decoded is! Map) {
      return const FdroidReleaseParseResult.invalidPayload(
        'F-Droid response root is not a JSON object.',
      );
    }

    final pkgName = decoded['packageName'];
    if (pkgName is! String || pkgName.trim() != expectedPackageName) {
      return const FdroidReleaseParseResult.invalidPayload(
        'Missing or mismatched packageName in F-Droid response.',
      );
    }

    final rawPackages = decoded['packages'];
    if (rawPackages is! List) {
      return const FdroidReleaseParseResult.invalidPayload(
        'Missing or invalid packages list in F-Droid response.',
      );
    }

    if (rawPackages.isEmpty) {
      return const FdroidReleaseParseResult.noReleases();
    }

    final validEntries = <({String versionName, int? versionCode})>[];
    for (final entry in rawPackages) {
      if (entry is! Map) continue;
      final rawVersion = entry['versionName'];
      if (rawVersion is! String) continue;
      final validVersion = normalizeAndValidateFdroidVersion(rawVersion);
      if (validVersion == null) continue;
      final rawCode = entry['versionCode'];
      final int? usableCode = (rawCode is int && rawCode > 0) ? rawCode : null;
      validEntries.add((versionName: validVersion, versionCode: usableCode));
    }

    if (validEntries.isEmpty) {
      return const FdroidReleaseParseResult.invalidPayload(
        'No valid version entries present in F-Droid packages list.',
      );
    }

    final rawSuggested = decoded['suggestedVersionCode'];
    final int? usableSuggested = (rawSuggested is int && rawSuggested > 0)
        ? rawSuggested
        : null;

    if (usableSuggested != null) {
      for (final entry in validEntries) {
        if (entry.versionCode == usableSuggested) {
          return FdroidReleaseParseResult.available(entry.versionName);
        }
      }
    }

    var best = validEntries.first;
    for (final candidate in validEntries.skip(1)) {
      final cmp = compareVersions(best.versionName, candidate.versionName);
      if (cmp < 0) {
        best = candidate;
      } else if (cmp == 0) {
        final bestCode = best.versionCode ?? 0;
        final candCode = candidate.versionCode ?? 0;
        if (candCode > bestCode) {
          best = candidate;
        }
      }
    }

    return FdroidReleaseParseResult.available(best.versionName);
  }

  static bool _hasActiveOutcomeDialog() {
    final route = _activeOutcomeRoute;
    final nav = _activeOutcomeNavigator;
    if (!_activeOutcomePending && route == null) {
      _activeOutcomeNavigator = null;
      return false;
    }
    if (nav != null && !nav.mounted) {
      _activeOutcomeRoute = null;
      _activeOutcomeNavigator = null;
      _activeOutcomePending = false;
      return false;
    }
    if (_activeOutcomePending) {
      return true;
    }
    if (route == null || nav == null || !route.isActive) {
      _activeOutcomeRoute = null;
      _activeOutcomeNavigator = null;
      return false;
    }
    return true;
  }

  /// Performs a manual update check against F-Droid or GitHub Releases (depending on channel)
  /// and displays an interactive result dialog cleanly after closing the loading indicator.
  static Future<void> checkForUpdates(
    BuildContext context, {
    bool? isIpa,
    bool? isFdroid,
    http.Client? client,
    @visibleForTesting Future<String?> Function()? installerStoreProvider,
  }) async {
    if (_isChecking || _hasActiveOutcomeDialog()) {
      return;
    }
    _isChecking = true;

    http.Client? ownedClient;
    NavigatorState? rootNavigator;
    DialogRoute<void>? loadingRoute;
    var dismissedByUser = false;
    var programmaticDismiss = false;
    AppUpdateChannel? resolvedChannel;

    void dismissLoadingRoute() {
      programmaticDismiss = true;
      final route = loadingRoute;
      final nav = rootNavigator;
      if (route != null && nav != null && route.isActive && nav.mounted) {
        nav.removeRoute(route);
      }
    }

    _UpdateCheckOutcome? outcome;
    try {
      try {
        final channel = await resolveUpdateChannel(
          isIpa: isIpa,
          isFdroid: isFdroid,
          installerStoreProvider: installerStoreProvider,
        );
        resolvedChannel = channel;
        if (channel == AppUpdateChannel.playStore || !context.mounted) {
          return;
        }

        final nav = debugRootNavigatorResolver != null
            ? debugRootNavigatorResolver!(context)
            : Navigator.of(context, rootNavigator: true);
        if (!nav.mounted) {
          return;
        }
        rootNavigator = nav;

        loadingRoute = DialogRoute<void>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) {
            final l10n = AppLocalizations.of(dialogContext);
            return PopScope(
              onPopInvokedWithResult: (didPop, _) {
                if (didPop && !programmaticDismiss) {
                  dismissedByUser = true;
                }
              },
              child: Center(
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 16),
                        Text(
                          l10n?.checkingForUpdates ?? 'Checking for updates...',
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
        unawaited(nav.push(loadingRoute));

        final httpClient = client ?? (ownedClient = http.Client());
        final info = await PackageInfo.fromPlatform();
        final currentVersionStr = info.version.trim();

        outcome = channel == AppUpdateChannel.fdroid
            ? await _fetchFdroidOutcome(httpClient, currentVersionStr, info)
            : await _fetchGithubOutcome(
                httpClient,
                currentVersionStr,
                info,
                isIpaBuild: channel == AppUpdateChannel.githubIosBeta,
              );
      } catch (error, stackTrace) {
        Logger.exception(
          'Unexpected error checking for updates',
          error,
          stackTrace,
        );
        if (resolvedChannel != null &&
            resolvedChannel != AppUpdateChannel.playStore) {
          outcome = const _UpdateCheckOutcome.connectionOrApiError();
        }
      }

      final shouldAbort =
          outcome == null ||
          dismissedByUser ||
          !context.mounted ||
          (loadingRoute != null && !loadingRoute.isActive);
      dismissLoadingRoute();
      if (shouldAbort) {
        return;
      }

      if (!shouldAbort &&
          context.mounted &&
          rootNavigator != null &&
          rootNavigator.mounted &&
          resolvedChannel != null) {
        _presentOutcomeDialog(context, outcome, resolvedChannel, rootNavigator);
      }
    } finally {
      dismissLoadingRoute();
      ownedClient?.close();
      _isChecking = false;
    }
  }

  static Future<_UpdateCheckOutcome> _fetchFdroidOutcome(
    http.Client httpClient,
    String currentVersionStr,
    PackageInfo info,
  ) async {
    try {
      final response = await httpClient
          .get(
            Uri.parse('$fdroidApiBaseUrl${AppConfig.androidPackageId}'),
            headers: {
              'Accept': 'application/json',
              'User-Agent': 'YetAnotherLuCIApp/${info.version} (F-Droid)',
            },
          )
          .timeout(_requestTimeout);

      if (response.statusCode == 404) {
        // Note: HTTP 404 means the package API resource was not found on F-Droid
        // (distinct from HTTP 200 with packages: []).
        return const _UpdateCheckOutcome(
          kind: _UpdateOutcomeKind.apiResourceNotFound404,
        );
      }

      if (response.statusCode != 200) {
        return const _UpdateCheckOutcome.connectionOrApiError();
      }

      final rawData = json.decode(response.body);
      final parsed = parseFdroidReleaseResponse(rawData);

      switch (parsed.status) {
        case FdroidReleaseStatus.noReleases:
          return const _UpdateCheckOutcome(
            kind: _UpdateOutcomeKind.emptyPublishedReleases,
          );
        case FdroidReleaseStatus.invalidPayload:
          Logger.warning(
            'F-Droid invalid payload response: ${parsed.errorReason}',
          );
          return const _UpdateCheckOutcome.connectionOrApiError();
        case FdroidReleaseStatus.available:
          final latestVersionStr = parsed.latestVersion!;
          final comparison = compareVersions(
            currentVersionStr,
            latestVersionStr,
          );
          if (comparison < 0) {
            return _UpdateCheckOutcome(
              kind: _UpdateOutcomeKind.updateAvailable,
              currentVersion: currentVersionStr,
              latestVersion: latestVersionStr,
              releaseNotes: '',
              downloadUrl: fdroidPackagePageUrl,
            );
          } else if (comparison > 0) {
            return _UpdateCheckOutcome(
              kind: _UpdateOutcomeKind.aheadOfRelease,
              currentVersion: currentVersionStr,
              latestVersion: latestVersionStr,
            );
          } else {
            return _UpdateCheckOutcome(
              kind: _UpdateOutcomeKind.upToDate,
              currentVersion: currentVersionStr,
            );
          }
      }
    } catch (e, stack) {
      Logger.exception('F-Droid update check failed', e, stack);
      return const _UpdateCheckOutcome.connectionOrApiError();
    }
  }

  static Future<_UpdateCheckOutcome> _fetchGithubOutcome(
    http.Client httpClient,
    String currentVersionStr,
    PackageInfo info, {
    required bool isIpaBuild,
  }) async {
    try {
      final response = await httpClient
          .get(
            Uri.parse(githubReleasesUrl),
            headers: {
              'Accept': 'application/vnd.github.v3+json',
              'User-Agent':
                  'YetAnotherLuCIApp/${info.version}${isIpaBuild ? " (iOS-IPA)" : ""}',
            },
          )
          .timeout(_requestTimeout);

      if (response.statusCode != 200) {
        return const _UpdateCheckOutcome(
          kind: _UpdateOutcomeKind.connectionOrApiError,
          releaseNotes: 'http_status_error',
        );
      }

      final rawData = json.decode(response.body);
      Map<String, dynamic>? latestRelease;

      if (rawData is List && rawData.isNotEmpty) {
        latestRelease = selectTargetRelease(rawData, isIpaBuild: isIpaBuild);
      } else if (rawData is Map<String, dynamic>) {
        if (isIpaBuild) {
          if (isIpaBetaRelease(rawData)) latestRelease = rawData;
        } else {
          if (isStableRelease(rawData)) latestRelease = rawData;
        }
      }

      if (latestRelease == null) {
        return const _UpdateCheckOutcome(
          kind: _UpdateOutcomeKind.noReleasesFound,
        );
      }

      final rawTagName = (latestRelease['tag_name'] as String? ?? '').trim();
      final latestVersionStr = rawTagName.startsWith('v')
          ? rawTagName.substring(1)
          : rawTagName;
      final htmlUrl =
          latestRelease['html_url'] as String? ??
          'https://github.com/nightcodex7/yala/releases';
      final releaseNotes =
          latestRelease['body'] as String? ?? 'No release notes available.';

      final int comparison = compareVersions(
        currentVersionStr,
        latestVersionStr,
      );

      if (comparison < 0) {
        return _UpdateCheckOutcome(
          kind: _UpdateOutcomeKind.updateAvailable,
          currentVersion: currentVersionStr,
          latestVersion: latestVersionStr,
          releaseNotes: releaseNotes,
          downloadUrl: htmlUrl,
        );
      } else if (comparison > 0) {
        return _UpdateCheckOutcome(
          kind: _UpdateOutcomeKind.aheadOfRelease,
          currentVersion: currentVersionStr,
          latestVersion: latestVersionStr,
        );
      } else {
        return _UpdateCheckOutcome(
          kind: _UpdateOutcomeKind.upToDate,
          currentVersion: currentVersionStr,
        );
      }
    } catch (e, stack) {
      Logger.exception('GitHub update check failed', e, stack);
      return const _UpdateCheckOutcome.connectionOrApiError();
    }
  }

  static void _presentOutcomeDialog(
    BuildContext context,
    _UpdateCheckOutcome outcome,
    AppUpdateChannel channel,
    NavigatorState rootNavigator,
  ) {
    if (!context.mounted || !rootNavigator.mounted) {
      return;
    }

    final isFdroid = channel == AppUpdateChannel.fdroid;
    final isIpaBuild = channel == AppUpdateChannel.githubIosBeta;

    _activeOutcomePending = true;
    DialogRoute<void>? route;

    void clearState() {
      if (route == null || identical(_activeOutcomeRoute, route)) {
        _activeOutcomeRoute = null;
        _activeOutcomeNavigator = null;
        _activeOutcomePending = false;
      }
    }

    try {
      Widget builder(BuildContext dialogContext) {
        final l10n = AppLocalizations.of(dialogContext);
        switch (outcome.kind) {
          case _UpdateOutcomeKind.updateAvailable:
            return _buildUpdateAvailableDialogWidget(
              dialogContext,
              currentVersion: outcome.currentVersion!,
              latestVersion: outcome.latestVersion!,
              releaseNotes: outcome.releaseNotes ?? '',
              downloadUrl: outcome.downloadUrl!,
              isIpaBuild: isIpaBuild,
              isFdroid: isFdroid,
            );
          case _UpdateOutcomeKind.upToDate:
            return _buildUpToDateDialogWidget(
              dialogContext,
              currentVersion: outcome.currentVersion!,
              isIpaBuild: isIpaBuild,
              isFdroid: isFdroid,
            );
          case _UpdateOutcomeKind.aheadOfRelease:
            return _buildAheadOfReleaseDialogWidget(
              dialogContext,
              currentVersion: outcome.currentVersion!,
              latestVersion: outcome.latestVersion!,
              isIpaBuild: isIpaBuild,
              isFdroid: isFdroid,
            );
          case _UpdateOutcomeKind.apiResourceNotFound404:
          case _UpdateOutcomeKind.emptyPublishedReleases:
          case _UpdateOutcomeKind.noReleasesFound:
            final noRelMsg = isFdroid
                ? (l10n?.updateNoReleasesFoundFdroid ??
                      'No releases found on F-Droid.')
                : isIpaBuild
                ? (l10n?.updateNoBetaReleasesFound ??
                      'No iOS beta releases found on GitHub.')
                : (l10n?.updateNoReleasesFound ??
                      'No releases found on GitHub.');
            return _buildErrorDialogWidget(dialogContext, noRelMsg);
          case _UpdateOutcomeKind.connectionOrApiError:
            final errMsg = isFdroid
                ? (l10n?.updateConnectionErrorFdroid ??
                      'Could not connect to F-Droid to check for updates.')
                : outcome.releaseNotes == 'http_status_error'
                ? (l10n?.updateCheckFailedDesc ??
                      'Unable to check for updates at this time.')
                : (l10n?.updateConnectionError ??
                      'Could not connect to GitHub to check for updates.');
            return _buildErrorDialogWidget(dialogContext, errMsg);
        }
      }

      final builtRoute = debugOutcomeRouteBuilder != null
          ? debugOutcomeRouteBuilder!(context, builder)
          : DialogRoute<void>(context: context, builder: builder);

      route = builtRoute;
      _activeOutcomeRoute = builtRoute;
      _activeOutcomeNavigator = rootNavigator;
      unawaited(builtRoute.popped.whenComplete(clearState));

      if (!rootNavigator.mounted) {
        clearState();
        return;
      }

      unawaited(
        rootNavigator
            .push(builtRoute)
            .then<void>((_) {}, onError: (_, _) => clearState()),
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (identical(_activeOutcomeRoute, builtRoute) && builtRoute.isActive) {
          _activeOutcomePending = false;
        }
      });
    } catch (e, stack) {
      Logger.exception('Failed to present update check dialog', e, stack);
      clearState();
    }
  }

  /// Returns true if a release represents an iOS IPA beta release.
  @visibleForTesting
  static bool isIpaBetaRelease(Map<String, dynamic> release) {
    if (release['draft'] == true) return false;
    final tagName = (release['tag_name'] as String? ?? '').trim().toLowerCase();
    final releaseName = (release['name'] as String? ?? '').trim().toLowerCase();
    final isPrerelease = release['prerelease'] == true;
    final assets = release['assets'] as List? ?? [];
    final hasIpaAsset = assets.any(
      (a) =>
          a is Map &&
          (a['name'] as String? ?? '').toLowerCase().endsWith('.ipa'),
    );

    final isBeta =
        isPrerelease ||
        tagName.contains('beta') ||
        releaseName.contains('beta');
    final isIosOrIpa =
        tagName.contains('ipa') ||
        tagName.contains('ios') ||
        releaseName.contains('ios') ||
        releaseName.contains('ipa') ||
        hasIpaAsset;

    return isBeta && isIosOrIpa;
  }

  /// Returns true if a release represents a stable release (non-beta, non-prerelease, non-IPA).
  @visibleForTesting
  static bool isStableRelease(Map<String, dynamic> release) {
    if (release['draft'] == true) return false;
    if (release['prerelease'] == true) return false;
    final tagName = (release['tag_name'] as String? ?? '').trim().toLowerCase();
    final releaseName = (release['name'] as String? ?? '').trim().toLowerCase();
    if (tagName.contains('beta') || releaseName.contains('beta')) return false;
    if (isIpaBetaRelease(release)) return false;
    return true;
  }

  /// Selects the target release from GitHub release list.
  /// For IPA builds: selects the latest iOS beta release.
  /// For standard/Android builds: selects the latest stable release.
  @visibleForTesting
  static Map<String, dynamic>? selectTargetRelease(
    List<dynamic> releases, {
    required bool isIpaBuild,
  }) {
    final validReleases = releases.whereType<Map<String, dynamic>>().where(
      (r) => r['draft'] != true,
    );

    if (isIpaBuild) {
      for (final r in validReleases) {
        if (isIpaBetaRelease(r)) return r;
      }
      return null;
    } else {
      for (final r in validReleases) {
        if (isStableRelease(r)) return r;
      }
      return null;
    }
  }

  /// Compares two semver strings (current vs latest).
  /// Returns:
  /// - Negative integer if current < latest (update available)
  /// - 0 if current == latest (up to date)
  /// - Positive integer if current > latest (ahead of GitHub release / local dev build)
  @visibleForTesting
  static int compareVersions(String current, String latest) {
    if (current == latest) return 0;

    final currentClean = current.split('+').first.split('-').first.trim();
    final latestClean = latest.split('+').first.split('-').first.trim();

    final currentParts = currentClean
        .split('.')
        .map((e) => int.tryParse(e.replaceAll(RegExp(r'\D'), '')) ?? 0)
        .toList();
    final latestParts = latestClean
        .split('.')
        .map((e) => int.tryParse(e.replaceAll(RegExp(r'\D'), '')) ?? 0)
        .toList();

    final maxLength = currentParts.length > latestParts.length
        ? currentParts.length
        : latestParts.length;

    for (int i = 0; i < maxLength; i++) {
      final cPart = i < currentParts.length ? currentParts[i] : 0;
      final lPart = i < latestParts.length ? latestParts[i] : 0;
      if (cPart < lPart) return -1;
      if (cPart > lPart) return 1;
    }

    if (currentClean == latestClean) {
      // If base versions are identical, compare build numbers if both have '+'
      final currentBuild = current.contains('+')
          ? int.tryParse(current.split('+').last)
          : null;
      final latestBuild = latest.contains('+')
          ? int.tryParse(latest.split('+').last)
          : null;
      if (currentBuild != null &&
          latestBuild != null &&
          currentBuild != latestBuild) {
        return currentBuild.compareTo(latestBuild);
      }
    }

    return 0;
  }

  @visibleForTesting
  static void showUpdateAvailableDialog(
    BuildContext context, {
    required String currentVersion,
    required String latestVersion,
    required String releaseNotes,
    required String downloadUrl,
    bool isIpaBuild = false,
    bool isFdroid = false,
  }) {
    showDialog(
      context: context,
      builder: (dialogContext) => _buildUpdateAvailableDialogWidget(
        dialogContext,
        currentVersion: currentVersion,
        latestVersion: latestVersion,
        releaseNotes: releaseNotes,
        downloadUrl: downloadUrl,
        isIpaBuild: isIpaBuild,
        isFdroid: isFdroid,
      ),
    );
  }

  static Widget _buildUpdateAvailableDialogWidget(
    BuildContext context, {
    required String currentVersion,
    required String latestVersion,
    required String releaseNotes,
    required String downloadUrl,
    bool isIpaBuild = false,
    bool isFdroid = false,
  }) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final effectiveUrl = isFdroid ? fdroidPackagePageUrl : downloadUrl;
    final cleanLatest = latestVersion.startsWith('v')
        ? latestVersion.substring(1)
        : latestVersion;

    return AlertDialog(
      actionsOverflowButtonSpacing: 8,
      actionsOverflowDirection: VerticalDirection.down,
      title: Row(
        children: [
          Icon(Icons.system_update_rounded, color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(l10n?.updateAvailableTitle ?? 'Update Available'),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    Text(
                      '${currentVersion.startsWith("v") ? "" : "v"}$currentVersion',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(width: 8),
                    const Icon(Icons.arrow_forward_rounded, size: 16),
                    const SizedBox(width: 8),
                    Text(
                      '${latestVersion.startsWith("v") ? "" : "v"}$latestVersion',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (isFdroid)
              Text(
                l10n?.updateFdroidAvailableDesc(cleanLatest) ??
                    'Version v$cleanLatest is available on F-Droid. Open F-Droid to view the changelog and install the update.',
                style: theme.textTheme.bodyMedium,
              )
            else ...[
              Text(
                l10n?.updateReleaseNotes ?? 'Release Notes:',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 180),
                child: SingleChildScrollView(
                  child: Text(releaseNotes, style: theme.textTheme.bodyMedium),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n?.updateLater ?? 'Later'),
        ),
        FilledButton.icon(
          onPressed: () async {
            Navigator.of(context).pop();
            await launchUrlString(
              effectiveUrl,
              mode: LaunchMode.externalApplication,
            );
          },
          icon: Icon(
            (isFdroid || isIpaBuild)
                ? Icons.open_in_new_rounded
                : Icons.download_rounded,
            size: 18,
          ),
          label: Text(
            isFdroid
                ? (l10n?.updateOpenFdroid ?? 'Open F-Droid')
                : isIpaBuild
                ? (l10n?.updateRedirectToRelease ?? 'View Release')
                : (l10n?.updateDownload ?? 'Download'),
          ),
        ),
      ],
    );
  }

  @visibleForTesting
  static void showUpToDateDialog(
    BuildContext context, {
    required String currentVersion,
    bool isIpaBuild = false,
    bool isFdroid = false,
  }) {
    showDialog(
      context: context,
      builder: (dialogContext) => _buildUpToDateDialogWidget(
        dialogContext,
        currentVersion: currentVersion,
        isIpaBuild: isIpaBuild,
        isFdroid: isFdroid,
      ),
    );
  }

  static Widget _buildUpToDateDialogWidget(
    BuildContext context, {
    required String currentVersion,
    bool isIpaBuild = false,
    bool isFdroid = false,
  }) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      actionsOverflowButtonSpacing: 8,
      actionsOverflowDirection: VerticalDirection.down,
      title: Row(
        children: [
          Icon(Icons.check_circle_outline, color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(child: Text(l10n?.updateUpToDate ?? 'Up to Date')),
        ],
      ),
      content: SingleChildScrollView(
        child: Text(
          l10n?.updateUpToDateDesc(currentVersion) ??
              'You are running the latest version of Yet Another LuCI App (v$currentVersion).',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n?.actionConfirm ?? 'OK'),
        ),
      ],
    );
  }

  @visibleForTesting
  static void showAheadOfReleaseDialog(
    BuildContext context, {
    required String currentVersion,
    required String latestGithubVersion,
    bool isIpaBuild = false,
    bool isFdroid = false,
  }) {
    showDialog(
      context: context,
      builder: (dialogContext) => _buildAheadOfReleaseDialogWidget(
        dialogContext,
        currentVersion: currentVersion,
        latestVersion: latestGithubVersion,
        isIpaBuild: isIpaBuild,
        isFdroid: isFdroid,
      ),
    );
  }

  static Widget _buildAheadOfReleaseDialogWidget(
    BuildContext context, {
    required String currentVersion,
    required String latestVersion,
    bool isIpaBuild = false,
    bool isFdroid = false,
  }) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      actionsOverflowButtonSpacing: 8,
      actionsOverflowDirection: VerticalDirection.down,
      title: Row(
        children: [
          Icon(Icons.verified_rounded, color: theme.colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(l10n?.updatePreReleaseTitle ?? 'Pre-Release Build'),
          ),
        ],
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n?.updatePreReleaseNotice(currentVersion) ??
                  'You are running an unreleased / local build (v$currentVersion).',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              isFdroid
                  ? (l10n?.updateNoUpdateRequiredFdroid(latestVersion) ??
                        'The latest public release on F-Droid is v$latestVersion. No update is required.')
                  : (l10n?.updateNoUpdateRequired(latestVersion) ??
                        'The latest public release on GitHub is v$latestVersion. No update is required.'),
              style: theme.textTheme.bodyMedium,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n?.actionConfirm ?? 'OK'),
        ),
      ],
    );
  }

  static Widget _buildErrorDialogWidget(BuildContext context, String message) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      actionsOverflowButtonSpacing: 8,
      actionsOverflowDirection: VerticalDirection.down,
      title: Row(
        children: [
          Icon(
            Icons.error_outline,
            color: LuciStatusColors.warningColor(context),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(l10n?.updateCheckFailedTitle ?? 'Check Failed')),
        ],
      ),
      content: SingleChildScrollView(child: Text(message)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n?.actionConfirm ?? 'OK'),
        ),
      ],
    );
  }
}
