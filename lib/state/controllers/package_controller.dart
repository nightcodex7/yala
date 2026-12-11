// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/models/rpc_result.dart';
import 'package:yet_another_luci_app/modules/package_manager/models/package_info.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/utils/logger.dart';

List<OpenWrtPackage> _parseJsonPackagesIsolate(String rawJson) {
  return PackageManagerOverview.parseJsonPackages(
    rawJson,
    isInstalled: true,
    managerType: PackageManagerType.apk,
  );
}

List<OpenWrtPackage> _parseAvailableJsonPackagesIsolate(String rawJson) {
  return PackageManagerOverview.parseJsonPackages(
    rawJson,
    isInstalled: false,
    managerType: PackageManagerType.apk,
  );
}

/// Encapsulates all package manager RPC operations — install, remove,
/// upgrade, list-installed, list-available, and list-upgradable.
///
/// Designed to achieve 100% functional parity with the LuCI web package manager.
class PackageController {
  PackageController({
    required IApiService? Function() apiServiceRef,
    required IAuthService? Function() authServiceRef,
    required RouterService? Function() routerServiceRef,
    required RouterCapabilities? Function() capabilitiesRef,
    required bool Function() reviewerModeRef,
    required Future<void> Function() refreshDashboard,
    required Future<void> Function() redetectCapabilities,
    VoidCallback? clearOptionalUciCache,
  }) : _apiServiceRef = apiServiceRef,
       _authServiceRef = authServiceRef,
       _routerServiceRef = routerServiceRef,
       _capabilitiesRef = capabilitiesRef,
       _reviewerModeRef = reviewerModeRef,
       _refreshDashboard = refreshDashboard,
       _redetectCapabilities = redetectCapabilities,
       _clearOptionalUciCache = clearOptionalUciCache;

  // Accessor closures — avoid holding stale references after router switch
  final IApiService? Function() _apiServiceRef;
  final IAuthService? Function() _authServiceRef;
  final RouterService? Function() _routerServiceRef;
  final RouterCapabilities? Function() _capabilitiesRef;
  final bool Function() _reviewerModeRef;
  final Future<void> Function() _refreshDashboard;
  final Future<void> Function() _redetectCapabilities;
  final VoidCallback? _clearOptionalUciCache;

  // ── Convenience accessors ──────────────────────────────────────

  String? get _ip => _routerServiceRef()?.selectedRouter?.ipAddress;
  String? get _sysauth => _authServiceRef()?.sysauth;
  bool get _useHttps => _routerServiceRef()?.selectedRouter?.useHttps ?? false;
  bool get _isReviewerMode => _reviewerModeRef();
  PackageManagerEngine get _engine =>
      _capabilitiesRef()?.packageEngine ?? PackageManagerEngine.opkg;

  /// Critical packages that should never be accidentally uninstalled or upgraded blindly
  static const Set<String> criticalSystemPackages = {
    'base-files',
    'busybox',
    'dropbear',
    'fstools',
    'kernel',
    'libc',
    'libgcc',
    'libblobmsg-json',
    'libubox',
    'libubus',
    'libuci',
    'luci',
    'luci-base',
    'luci-light',
    'luci-lua-runtime',
    'luci-mod-admin-full',
    'luci-mod-status',
    'luci-app-package-manager',
    'mtd',
    'netifd',
    'procd',
    'rpcd',
    'rpcd-mod-file',
    'rpcd-mod-luci',
    'rpcd-mod-rrdns',
    'rpcd-mod-ucode',
    'ubox',
    'uhttpd',
    'apk-mbedtls',
    'apk-openssl',
    'opkg',
    'ubus',
    'ubusd',
    'uci',
  };

  /// Transport/daemon core packages ordered last when core upgrades are explicitly requested.
  static const Set<String> _lateCoreDaemonPackages = {
    'uci',
    'ubus',
    'ubusd',
    'netifd',
    'procd',
    'dropbear',
    'uhttpd',
    'rpcd',
    'luci-lua-runtime',
    'luci-base',
    'luci-light',
    'luci',
  };

  /// Check whether a package is a critical core package
  static bool isCriticalPackage(String name) {
    final lower = name.toLowerCase().trim();
    return criticalSystemPackages.contains(lower) ||
        lower.startsWith('luci-mod-') ||
        lower.startsWith('luci-lib-') ||
        lower.startsWith('rpcd-mod-') ||
        lower.startsWith('procd-') ||
        lower == 'kernel' ||
        lower.startsWith('kmod-');
  }

  /// Orders packages for safer bulk upgrades: non-core first, then general core
  /// libs, and transport/LuCI daemons (`rpcd`, `uhttpd`, `netifd`, `luci*`) last.
  static List<OpenWrtPackage> orderPackagesForUpgrade(
    List<OpenWrtPackage> packages,
  ) {
    final seen = <String>{};
    final unique = <OpenWrtPackage>[];
    for (final pkg in packages) {
      final clean = pkg.name.trim();
      if (clean.isEmpty || !seen.add(clean)) continue;
      unique.add(pkg);
    }
    int tier(OpenWrtPackage pkg) {
      final lower = pkg.name.toLowerCase().trim();
      if (!isCriticalPackage(lower)) return 0;
      if (_lateCoreDaemonPackages.contains(lower) ||
          lower.startsWith('luci-') ||
          lower.startsWith('rpcd-') ||
          lower.startsWith('procd-')) {
        return 2;
      }
      return 1;
    }

    final indexed = unique.indexed.toList();
    indexed.sort((a, b) {
      final cmp = tier(a.$2).compareTo(tier(b.$2));
      return cmp != 0 ? cmp : a.$1.compareTo(b.$1);
    });
    return indexed.map((e) => e.$2).toList();
  }

  void _syncDetectedEngine(PackageManagerEngine detected) {
    if (_capabilitiesRef()?.packageEngine != detected) {
      Logger.info(
        'Package engine mismatch detected: $detected vs cached ${_capabilitiesRef()?.packageEngine}. Requesting capability re-probe.',
      );
      unawaited(_redetectCapabilities());
    }
  }

  // ── Public API ─────────────────────────────────────────────────

  /// Fetch installed OpenWrt packages using LuCI's official backend with fallbacks
  Future<RpcResult<List<OpenWrtPackage>>> fetchInstalledPackages() async {
    if (_isReviewerMode) {
      final overview = PackageManagerOverview.fromDashboardData(
        null,
        isReviewerMode: true,
      );
      return RpcResult.success(overview.installedPackages);
    }

    if (_ip == null || _sysauth == null) {
      return RpcResult.networkError('No active router session');
    }

    final api = _apiServiceRef()!;
    final ip = _ip!;
    final sysauth = _sysauth!;
    final useHttps = _useHttps;
    var engine = _engine;
    bool sawPermissionDenied = false;

    // 1. Primary: LuCI streaming cgi-exec for /usr/libexec/package-manager-call list-installed
    // This bypasses the 256KB rpcd buffer limit (RPC_FILE_MAX_SIZE) that causes file.exec to fail
    // with code 8 on routers with large package counts (e.g. 237 packages returning 728KB JSON).
    try {
      final cgiOutput = await api.execDirectCgi(
        ip,
        sysauth,
        useHttps,
        command: '/usr/libexec/package-manager-call',
        params: ['list-installed'],
      );

      if (cgiOutput != null && cgiOutput.trim().isNotEmpty) {
        final trimmed = cgiOutput.trim();
        if (trimmed.startsWith('[')) {
          engine = PackageManagerEngine.apk;
          final packages = await compute(_parseJsonPackagesIsolate, trimmed);
          if (packages.isNotEmpty) {
            _syncDetectedEngine(engine);
            return RpcResult.success(packages);
          }
        } else if (trimmed.contains('Package: ') || trimmed.contains('P:')) {
          if (trimmed.contains('Package: apk-mbedtls') ||
              trimmed.contains('Package: apk-openssl') ||
              trimmed.contains('P:')) {
            engine = PackageManagerEngine.apk;
          }
          final packages = PackageManagerOverview.parseControlBlocks(
            trimmed,
            isInstalled: true,
            type: engine,
          );
          if (packages.isNotEmpty) {
            _syncDetectedEngine(engine);
            return RpcResult.success(packages);
          }
        }
      }
    } catch (e) {
      Logger.warning('execDirectCgi list-installed failed: $e');
    }

    // 2. Secondary fallback: file.exec /usr/libexec/package-manager-call list-installed
    try {
      final helperRpc = await api.call(
        ip,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/usr/libexec/package-manager-call',
          'params': ['list-installed'],
        },
      );

      if (helperRpc is List && helperRpc.isNotEmpty && helperRpc[0] == 6) {
        sawPermissionDenied = true;
      }
      if (helperRpc is List && helperRpc.length > 1 && helperRpc[0] == 0) {
        final data = helperRpc[1];
        if (data is Map && data['stdout'] != null) {
          final stdout = data['stdout'].toString().trim();
          if (stdout.startsWith('[')) {
            engine = PackageManagerEngine.apk;
            final packages = await compute(_parseJsonPackagesIsolate, stdout);
            if (packages.isNotEmpty) {
              _syncDetectedEngine(engine);
              return RpcResult.success(packages);
            }
          } else if (stdout.contains('Package: ') || stdout.contains('P:')) {
            if (stdout.contains('Package: apk-mbedtls') ||
                stdout.contains('Package: apk-openssl') ||
                stdout.contains('P:')) {
              engine = PackageManagerEngine.apk;
            }
            final packages = PackageManagerOverview.parseControlBlocks(
              stdout,
              isInstalled: true,
              type: engine,
            );
            if (packages.isNotEmpty) {
              _syncDetectedEngine(engine);
              return RpcResult.success(packages);
            }
          }
        }
      }
    } catch (_) {}

    // 2. Secondary fallback: file.exec apk list / opkg list-installed
    try {
      final cmd = engine == PackageManagerEngine.apk ? 'apk' : 'opkg';
      final listArgs = engine == PackageManagerEngine.apk
          ? ['list', '--installed']
          : ['list-installed'];
      final rawRpc = await api.call(
        ip,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {'command': cmd, 'params': listArgs},
      );

      if (rawRpc is List && rawRpc.isNotEmpty && rawRpc[0] == 6) {
        sawPermissionDenied = true;
      }
      if (rawRpc is List && rawRpc.length > 1 && rawRpc[0] == 0) {
        final data = rawRpc[1];
        if (data is Map && data['stdout'] != null) {
          final stdout = data['stdout'].toString();
          if (stdout.trim().isNotEmpty) {
            final overview = PackageManagerOverview.fromDashboardData({
              'installedPackages': stdout,
              'packageManager': engine.name,
            });
            if (overview.installedPackages.isNotEmpty) {
              return RpcResult.success(overview.installedPackages);
            }
          }
        }
      }
    } catch (_) {}

    // 3. Tertiary fallback: rpc-sys packagelist
    try {
      final sysRpc = await api.call(
        ip,
        sysauth,
        useHttps,
        object: 'rpc-sys',
        method: 'packagelist',
        params: <String, dynamic>{},
      );

      if (sysRpc is List && sysRpc.length > 1 && sysRpc[0] == 0) {
        final data = sysRpc[1];
        if (data is Map && data['packages'] is Map) {
          final overview = PackageManagerOverview.fromDashboardData({
            'installedPackages': data,
            'packageManager': engine.name,
          });
          if (overview.installedPackages.isNotEmpty) {
            return RpcResult.success(overview.installedPackages);
          }
        }
      }
    } catch (_) {}

    // 4. Quaternary fallback: file.read on /lib/apk/db/installed or /usr/lib/opkg/status
    try {
      final path = engine == PackageManagerEngine.apk
          ? '/lib/apk/db/installed'
          : '/usr/lib/opkg/status';
      final readRpc = await api.call(
        ip,
        sysauth,
        useHttps,
        object: 'file',
        method: 'read',
        params: {'path': path},
      );

      if (readRpc is List && readRpc.isNotEmpty && readRpc[0] == 6) {
        sawPermissionDenied = true;
      }
      if (readRpc is List && readRpc.length > 1 && readRpc[0] == 0) {
        final data = readRpc[1];
        if (data is Map && data['data'] != null) {
          final content = data['data'].toString();
          final overview = PackageManagerOverview.fromDashboardData({
            'installedPackages': content,
            'packageManager': engine.name,
          });
          if (overview.installedPackages.isNotEmpty) {
            return RpcResult.success(overview.installedPackages);
          }
        }
      }
    } catch (_) {}

    return sawPermissionDenied
        ? RpcResult.permissionDenied(
            'Permission denied (ubus code 6) reading installed packages.',
          )
        : RpcResult.failed('Could not read installed packages from router.');
  }

  /// Backward-compatible method returning raw data payload
  Future<RpcResult<dynamic>> fetchPackagesDataResult() async {
    final res = await fetchInstalledPackages();
    if (res.isSuccess && res.data != null) {
      return RpcResult.success(res.data);
    }
    return RpcResult(
      status: res.status,
      errorMessage: res.errorMessage,
      errorCode: res.errorCode,
    );
  }

  /// Fetch available repository packages from OpenWrt package feeds
  Future<RpcResult<List<OpenWrtPackage>>> fetchAvailablePackages() async {
    if (_isReviewerMode) {
      final overview = PackageManagerOverview.fromDashboardData(
        null,
        isReviewerMode: true,
      );
      return RpcResult.success(overview.availablePackages);
    }

    if (_ip == null || _sysauth == null) {
      return RpcResult.networkError('No active router session');
    }

    final api = _apiServiceRef()!;
    final ip = _ip!;
    final sysauth = _sysauth!;
    final useHttps = _useHttps;
    var engine = _engine;

    // 1. Primary: LuCI streaming cgi-exec for /usr/libexec/package-manager-call list-available
    // LuCI available feeds can be 12MB+; streaming cgi-exec handles this with zero rpcd limit.
    try {
      final cgiOutput = await api.execDirectCgi(
        ip,
        sysauth,
        useHttps,
        command: '/usr/libexec/package-manager-call',
        params: ['list-available'],
      );

      if (cgiOutput != null && cgiOutput.trim().isNotEmpty) {
        final trimmed = cgiOutput.trim();
        if (trimmed.startsWith('[')) {
          engine = PackageManagerEngine.apk;
          final packages = await compute(
            _parseAvailableJsonPackagesIsolate,
            trimmed,
          );
          if (packages.isNotEmpty) {
            _syncDetectedEngine(engine);
            return RpcResult.success(packages);
          }
        } else if (trimmed.contains('Package: ')) {
          final packages = PackageManagerOverview.parseControlBlocks(
            trimmed,
            isInstalled: false,
            type: engine,
          );
          if (packages.isNotEmpty) {
            return RpcResult.success(packages);
          }
        }
      }
    } catch (e) {
      Logger.warning('execDirectCgi list-available failed: $e');
    }

    // 2. Secondary fallback: file.exec /usr/libexec/package-manager-call list-available
    try {
      final helperRpc = await api.call(
        ip,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {
          'command': '/usr/libexec/package-manager-call',
          'params': ['list-available'],
        },
      );

      if (helperRpc is List && helperRpc.length > 1 && helperRpc[0] == 0) {
        final data = helperRpc[1];
        if (data is Map && data['stdout'] != null) {
          final stdout = data['stdout'].toString().trim();
          if (stdout.startsWith('[')) {
            engine = PackageManagerEngine.apk;
            final packages = await compute(
              _parseAvailableJsonPackagesIsolate,
              stdout,
            );
            if (packages.isNotEmpty) {
              _syncDetectedEngine(engine);
              return RpcResult.success(packages);
            }
          } else if (stdout.contains('Package: ')) {
            final packages = PackageManagerOverview.parseControlBlocks(
              stdout,
              isInstalled: false,
              type: engine,
            );
            if (packages.isNotEmpty) {
              return RpcResult.success(packages);
            }
          }
        }
      }
    } catch (_) {}

    // 3. Tertiary fallback: file.exec apk list / opkg list
    try {
      final cmd = engine == PackageManagerEngine.apk ? 'apk' : 'opkg';
      final listArgs = ['list'];
      final rawRpc = await api.call(
        ip,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: {'command': cmd, 'params': listArgs},
      );

      if (rawRpc is List && rawRpc.length > 1 && rawRpc[0] == 0) {
        final data = rawRpc[1];
        if (data is Map && data['stdout'] != null) {
          final stdout = data['stdout'].toString();
          if (stdout.trim().isNotEmpty) {
            final overview = PackageManagerOverview.fromDashboardData({
              'availablePackages': stdout,
              'packageManager': engine.name,
            });
            if (overview.availablePackages.isNotEmpty) {
              return RpcResult.success(overview.availablePackages);
            }
          }
        }
      }
    } catch (_) {}

    return RpcResult.success([]);
  }

  /// Backward-compatible method returning available packages
  Future<RpcResult<dynamic>> fetchAvailablePackagesDataResult() async {
    final res = await fetchAvailablePackages();
    if (res.isSuccess && res.data != null) {
      return RpcResult.success(res.data);
    }
    return RpcResult(
      status: res.status,
      errorMessage: res.errorMessage,
      errorCode: res.errorCode,
    );
  }

  /// Check and fetch upgradable packages returning classified RpcResult
  Future<RpcResult<List<OpenWrtPackage>>>
  fetchUpgradablePackagesResult() async {
    if (_isReviewerMode) {
      final overview = PackageManagerOverview.fromDashboardData(
        null,
        isReviewerMode: true,
      );
      return RpcResult.success(overview.upgradablePackages);
    }

    final installedRes = await fetchInstalledPackages();
    final availableRes = await fetchAvailablePackages();

    final installed = installedRes.data ?? [];
    final available = availableRes.data ?? [];

    final overview = PackageManagerOverview.fromDashboardData({
      'installedPackages': installed,
      'availablePackages': available,
      'packageManager': _engine.name,
    });

    return RpcResult.success(overview.upgradablePackages);
  }

  /// Backward-compatible wrapper for fetchUpgradablePackages
  Future<List<OpenWrtPackage>> fetchUpgradablePackages() async {
    final res = await fetchUpgradablePackagesResult();
    return res.data ?? [];
  }

  /// Query free disk space in bytes for package operations (inspecting /overlay and fallback to /)
  Future<int?> getFreeDiskSpace() async {
    if (_isReviewerMode) {
      return 1024 * 1024 * 50; // 50 MB mock in reviewer mode
    }
    if (_ip == null || _sysauth == null) return null;

    try {
      final api = _apiServiceRef()!;
      final ip = _ip!;
      final sysauth = _sysauth!;
      final useHttps = _useHttps;
      final mountRpc = await api.call(
        ip,
        sysauth,
        useHttps,
        object: 'luci',
        method: 'getMountPoints',
        params: <String, dynamic>{},
      );
      if (mountRpc is List && mountRpc.length > 1 && mountRpc[0] == 0) {
        final data = mountRpc[1];
        final list = (data is Map && data['result'] is List)
            ? data['result'] as List
            : (data is List ? data : []);
        Map? overlayMount;
        Map? rootMount;
        for (final m in list) {
          if (m is Map) {
            if (m['mount'] == '/overlay') overlayMount = m;
            if (m['mount'] == '/') rootMount = m;
          }
        }
        final target = overlayMount ?? rootMount;
        if (target != null && target['free'] is num) {
          return (target['free'] as num).toInt();
        } else if (target != null && target['avail'] is num) {
          return (target['avail'] as num).toInt();
        }
      }

      final sysInfo = await api.call(
        ip,
        sysauth,
        useHttps,
        object: 'system',
        method: 'info',
        params: <String, dynamic>{},
      );
      if (sysInfo is List && sysInfo.length > 1 && sysInfo[0] == 0) {
        final data = sysInfo[1];
        if (data is Map &&
            data['root'] is Map &&
            data['root']['avail'] is num) {
          return (data['root']['avail'] as num).toInt() * 1024;
        }
      }
    } catch (_) {}
    return null;
  }

  /// Fetch full LuCI overview: installed, available, upgradable, and free disk space
  Future<RpcResult<PackageManagerOverview>>
  fetchPackageManagerOverview() async {
    if (_isReviewerMode) {
      final overview = PackageManagerOverview.fromDashboardData(
        null,
        isReviewerMode: true,
      );
      return RpcResult.success(overview);
    }

    final installedRes = await fetchInstalledPackages();
    if (!installedRes.isSuccess || installedRes.data == null) {
      return RpcResult(
        status: installedRes.status,
        errorMessage:
            installedRes.errorMessage ?? 'Failed to load installed packages',
        errorCode: installedRes.errorCode,
      );
    }

    final installed = installedRes.data!;

    // Fetch available in parallel or sequential
    final availableRes = await fetchAvailablePackages();
    final available = availableRes.data ?? [];

    // Query free disk space via luci.getMountPoints (matching LuCI web), falling back to system.info
    final freeDiskSpace = await getFreeDiskSpace();

    final activeEngine =
        (installed.isNotEmpty &&
            installed.first.managerType == PackageManagerEngine.apk)
        ? PackageManagerEngine.apk
        : _engine;

    final overview = PackageManagerOverview.fromDashboardData({
      'packageManager': activeEngine.name,
      'installedPackages': installed,
      'availablePackages': available,
      'freeDiskSpace': freeDiskSpace,
    });

    return RpcResult.success(overview);
  }

  /// Update package lists from feeds/repositories (/usr/libexec/package-manager-call update)
  Future<RpcResult<String>> updatePackageLists() async {
    if (_isReviewerMode) {
      return RpcResult.success(
        'Package lists updated successfully (Reviewer Mode)',
      );
    }
    // Feed metadata refresh does not alter router dashboard telemetry or
    // clients; avoid delaying list/update-tab reload behind dashboard probes.
    final exec = await _managePackageDetailed(
      packageName: '',
      action: 'update',
      refreshDashboardOnSuccess: false,
    );
    return exec.rpcResult;
  }

  /// Safely install a single package by exact name
  Future<RpcResult<String>> installPackage(String packageName) async {
    final clean = packageName.trim();
    if (clean.isEmpty) {
      return RpcResult.failed('Package name cannot be empty');
    }
    if (!RegExp(r'^[a-zA-Z0-9_\-\.\+]+$').hasMatch(clean)) {
      return RpcResult.failed(
        'Invalid package name "$clean". Only alphanumeric characters, dashes, underscores, dots, and plus signs are permitted.',
      );
    }
    return managePackageResult(packageName: clean, action: 'install');
  }

  /// Safely uninstall a single package by exact name without cascading deletion
  Future<RpcResult<String>> removePackage(String packageName) async {
    final clean = packageName.trim();
    if (clean.isEmpty) {
      return RpcResult.failed('Package name cannot be empty');
    }
    if (!RegExp(r'^[a-zA-Z0-9_\-\.\+]+$').hasMatch(clean)) {
      return RpcResult.failed(
        'Invalid package name "$clean". Only alphanumeric characters, dashes, underscores, dots, and plus signs are permitted.',
      );
    }
    return managePackageResult(packageName: clean, action: 'remove');
  }

  static final RegExp _validPackageNameRegex = RegExp(r'^[a-zA-Z0-9_\-\.\+]+$');

  static bool _isAlreadyUpToDateOutput(String stdout, String stderr) {
    final lower = '$stdout\n$stderr'.toLowerCase();
    return lower.contains('up to date') ||
        lower.contains('already installed') ||
        lower.contains('not downgrading') ||
        lower.contains('nothing to do') ||
        lower.contains('is already the newest');
  }

  static bool _isFatalSystemFailure(
    RpcResult<String> rpcResult,
    String stdout,
    String stderr,
  ) {
    final combinedLower = '$stdout\n$stderr\n${rpcResult.errorMessage ?? ''}'
        .toLowerCase();
    return rpcResult.isPermissionDenied ||
        rpcResult.isMethodNotFound ||
        rpcResult.isInsufficientStorage ||
        rpcResult.isMemoryExhausted ||
        combinedLower.contains('read-only file system') ||
        combinedLower.contains('no space left on device');
  }

  static ({Map<String, dynamic> json, String preamble})?
  _extractHelperJsonPayload(String trimmed) {
    if (trimmed.isEmpty) return null;

    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          return (json: Map<String, dynamic>.from(decoded), preamble: '');
        }
      } catch (_) {}
    }

    // With stderr=1, package managers or shell wrappers may emit warning lines
    // before dumping the trailing JSON status object.
    final lastOpenBrace = trimmed.lastIndexOf('{');
    if (lastOpenBrace != -1 && trimmed.endsWith('}')) {
      final candidate = trimmed.substring(lastOpenBrace).trim();
      try {
        final decoded = jsonDecode(candidate);
        if (decoded is Map &&
            (decoded.containsKey('code') || decoded.containsKey('pkmcmd'))) {
          final preamble = trimmed.substring(0, lastOpenBrace).trim();
          return (json: Map<String, dynamic>.from(decoded), preamble: preamble);
        }
      } catch (_) {}
    }
    return null;
  }

  static PackageUpgradeExecutionResult _parseDetailedHelperOutputString({
    required String raw,
    required String packageName,
    required String fallbackCommandLine,
  }) {
    final trimmed = raw.trim();
    final extracted = _extractHelperJsonPayload(trimmed);
    if (extracted != null) {
      final json = extracted.json;
      final preamble = extracted.preamble;
      final innerCode = json['code'] is num
          ? (json['code'] as num).toInt()
          : (int.tryParse('${json['code']}') ?? 0);
      final pkmcmd = json['pkmcmd']?.toString().trim();
      final rawStderr = json['stderr']?.toString().trim() ?? '';
      final innerStderr =
          (preamble.isNotEmpty &&
              innerCode != 0 &&
              !rawStderr.contains(preamble))
          ? (rawStderr.isEmpty ? preamble : '$preamble\n$rawStderr')
          : rawStderr;
      final innerStdout = json['stdout']?.toString().trim() ?? '';
      final cmdLine = (pkmcmd != null && pkmcmd.isNotEmpty)
          ? pkmcmd
          : fallbackCommandLine;

      if (innerCode != 0) {
        final err = innerStderr.isNotEmpty
            ? innerStderr
            : (innerStdout.isNotEmpty
                  ? innerStdout
                  : 'Package manager command failed (exit code $innerCode)');
        final RpcResult<String> rpc;
        if (innerCode == 127) {
          rpc = RpcResult.methodNotFound(err);
        } else if (innerCode == 126 ||
            err.toLowerCase().contains('permission denied')) {
          rpc = RpcResult.permissionDenied(err);
        } else {
          rpc = RpcResult.failed(err, code: innerCode);
        }
        return PackageUpgradeExecutionResult(
          packageName: packageName,
          rpcResult: rpc,
          commandLine: cmdLine,
          stdout: innerStdout,
          stderr: innerStderr,
          exitCode: innerCode,
          isFatalSystemError: _isFatalSystemFailure(
            rpc,
            innerStdout,
            innerStderr,
          ),
        );
      }

      return PackageUpgradeExecutionResult(
        packageName: packageName,
        rpcResult: RpcResult.success(
          innerStdout.isNotEmpty
              ? innerStdout
              : 'Action completed successfully',
        ),
        commandLine: cmdLine,
        stdout: innerStdout,
        stderr: innerStderr,
        exitCode: 0,
        alreadyUpToDate: _isAlreadyUpToDateOutput(innerStdout, innerStderr),
      );
    }

    final lower = trimmed.toLowerCase();
    if (lower.contains('not found') ||
        lower.contains('no such file') ||
        lower.contains('command not found') ||
        lower.contains("can't open")) {
      final rpc = RpcResult<String>.methodNotFound(trimmed);
      return PackageUpgradeExecutionResult(
        packageName: packageName,
        rpcResult: rpc,
        commandLine: fallbackCommandLine,
        stderr: trimmed,
        exitCode: 127,
        isFatalSystemError: _isFatalSystemFailure(rpc, '', trimmed),
      );
    }

    if (lower.contains('permission denied') ||
        lower.contains('access denied') ||
        lower.contains('unauthorized') ||
        lower.contains('not authorized') ||
        lower.contains('session expired')) {
      final rpc = RpcResult<String>.permissionDenied(trimmed);
      return PackageUpgradeExecutionResult(
        packageName: packageName,
        rpcResult: rpc,
        commandLine: fallbackCommandLine,
        stderr: trimmed,
        exitCode: 126,
        isFatalSystemError: _isFatalSystemFailure(rpc, '', trimmed),
      );
    }

    if (lower.contains('usage:') ||
        lower.contains('error:') ||
        lower.contains('collected errors') ||
        lower.contains('opkg_install_cmd') ||
        lower.contains('unable to select') ||
        lower.contains('unknown package') ||
        lower.contains('failed to acquire lock') ||
        lower.contains('no space left') ||
        lower.contains('read-only file system')) {
      final rpc = RpcResult<String>.failed(trimmed, code: 1);
      return PackageUpgradeExecutionResult(
        packageName: packageName,
        rpcResult: rpc,
        commandLine: fallbackCommandLine,
        stderr: trimmed,
        exitCode: 1,
        isFatalSystemError: _isFatalSystemFailure(rpc, '', trimmed),
      );
    }

    final rpc = RpcResult.success(
      trimmed.isNotEmpty ? trimmed : 'Action completed successfully',
    );
    return PackageUpgradeExecutionResult(
      packageName: packageName,
      rpcResult: rpc,
      commandLine: fallbackCommandLine,
      stdout: trimmed,
      exitCode: 0,
      alreadyUpToDate: _isAlreadyUpToDateOutput(trimmed, ''),
    );
  }

  static PackageUpgradeExecutionResult _parseDetailedHelperRpc({
    required dynamic rpcResponse,
    required String packageName,
    required String fallbackCommandLine,
  }) {
    if (rpcResponse is List && rpcResponse.length > 1 && rpcResponse[0] == 0) {
      final resMap = rpcResponse[1];
      if (resMap is Map) {
        final rawStdout = resMap['stdout']?.toString().trim() ?? '';
        final rawStderr = resMap['stderr']?.toString().trim() ?? '';
        final execCode = resMap['code'] is num
            ? (resMap['code'] as num).toInt()
            : (int.tryParse('${resMap['code']}') ?? 0);

        if (rawStdout.startsWith('{') && rawStdout.endsWith('}')) {
          return _parseDetailedHelperOutputString(
            raw: rawStdout,
            packageName: packageName,
            fallbackCommandLine: fallbackCommandLine,
          );
        }

        if (execCode != 0) {
          final err = rawStderr.isNotEmpty
              ? rawStderr
              : (rawStdout.isNotEmpty
                    ? rawStdout
                    : 'Command failed with exit code $execCode');
          final RpcResult<String> rpc;
          if (execCode == 127) {
            rpc = RpcResult.methodNotFound(err);
          } else if (execCode == 126 ||
              err.toLowerCase().contains('permission denied')) {
            rpc = RpcResult.permissionDenied(err);
          } else {
            rpc = RpcResult.failed(err, code: execCode);
          }
          return PackageUpgradeExecutionResult(
            packageName: packageName,
            rpcResult: rpc,
            commandLine: fallbackCommandLine,
            stdout: rawStdout,
            stderr: rawStderr,
            exitCode: execCode,
            isFatalSystemError: _isFatalSystemFailure(
              rpc,
              rawStdout,
              rawStderr,
            ),
          );
        }

        return PackageUpgradeExecutionResult(
          packageName: packageName,
          rpcResult: RpcResult.success(
            rawStdout.isNotEmpty ? rawStdout : 'Action completed successfully',
          ),
          commandLine: fallbackCommandLine,
          stdout: rawStdout,
          stderr: rawStderr,
          exitCode: 0,
          alreadyUpToDate: _isAlreadyUpToDateOutput(rawStdout, rawStderr),
        );
      }
    }

    final rpc = RpcResult.fromUbusResponse<String>(
      rpcResponse,
      (d) => d.toString(),
    );
    return PackageUpgradeExecutionResult(
      packageName: packageName,
      rpcResult: rpc,
      commandLine: fallbackCommandLine,
      stdout: rpc.data ?? '',
      stderr: rpc.errorMessage ?? '',
      exitCode: rpc.errorCode,
      isFatalSystemError: _isFatalSystemFailure(
        rpc,
        rpc.data ?? '',
        rpc.errorMessage ?? '',
      ),
    );
  }

  /// Safely upgrade a single package by exact name
  Future<RpcResult<String>> upgradePackage(String packageName) async {
    final detailed = await upgradePackageDetailed(
      packageName,
      refreshDashboardOnSuccess: true,
    );
    return detailed.rpcResult;
  }

  /// Upgrades a single package returning full command, stdout/stderr, and exit details.
  Future<PackageUpgradeExecutionResult> upgradePackageDetailed(
    String packageName, {
    bool refreshDashboardOnSuccess = false,
  }) async {
    final clean = packageName.trim();
    if (clean.isEmpty) {
      return PackageUpgradeExecutionResult(
        packageName: packageName,
        rpcResult: RpcResult.failed('Package name cannot be empty'),
        commandLine: '',
      );
    }
    if (!_validPackageNameRegex.hasMatch(clean)) {
      return PackageUpgradeExecutionResult(
        packageName: clean,
        rpcResult: RpcResult.failed(
          'Invalid package name "$clean". Only alphanumeric characters, dashes, underscores, dots, and plus signs are permitted.',
        ),
        commandLine: '',
      );
    }
    return _managePackageDetailed(
      packageName: clean,
      action: 'upgrade',
      refreshDashboardOnSuccess: refreshDashboardOnSuccess,
    );
  }

  /// Sequentially upgrades [packages] (optionally skipping critical core packages),
  /// emitting live console-style [PackageBulkUpgradeProgress] snapshots.
  Future<PackageBulkUpgradeProgress> upgradePackagesBatch(
    List<OpenWrtPackage> packages, {
    bool includeCore = false,
    bool Function()? isCancelled,
    void Function(PackageBulkUpgradeProgress progress)? onProgress,
  }) async {
    final filtered = includeCore
        ? packages
        : packages.where((p) => !isCriticalPackage(p.name)).toList();
    final queue = orderPackagesForUpgrade(filtered);
    final engineLabel = _engine == PackageManagerEngine.apk ? 'APK' : 'OPKG';

    if (queue.isEmpty) {
      const emptyProgress = PackageBulkUpgradeProgress(
        totalCount: 0,
        completedCount: 0,
        currentIndex: 0,
        consoleOutput: '# No eligible packages selected for upgrade.',
        isFinished: true,
      );
      onProgress?.call(emptyProgress);
      return emptyProgress;
    }

    final buffer = StringBuffer()
      ..writeln(
        '# $engineLabel batch upgrade started (${queue.length} package${queue.length == 1 ? '' : 's'})',
      );
    final results = <PackageUpgradeItemResult>[];
    var stoppedEarlyByUser = false;
    var stoppedDueToFatal = false;

    void appendLine(String line) {
      if (buffer.length > 400000) return;
      buffer.writeln(line);
    }

    void emit({
      required int completedCount,
      required int currentIndex,
      OpenWrtPackage? currentPackage,
      bool isFinished = false,
    }) {
      onProgress?.call(
        PackageBulkUpgradeProgress(
          totalCount: queue.length,
          completedCount: completedCount,
          currentIndex: currentIndex,
          currentPackage: currentPackage,
          consoleOutput: buffer.toString().trimRight(),
          itemResults: List.unmodifiable(results),
          isFinished: isFinished,
          isCancelled: stoppedEarlyByUser,
          isStopping: !isFinished && (isCancelled?.call() ?? false),
          stoppedDueToFatalError: stoppedDueToFatal,
        ),
      );
    }

    for (var i = 0; i < queue.length; i++) {
      if (isCancelled?.call() == true) {
        stoppedEarlyByUser = true;
        for (var j = i; j < queue.length; j++) {
          final rem = queue[j];
          results.add(
            PackageUpgradeItemResult(
              package: rem,
              outcome: PackageUpgradeOutcome.skipped,
              errorMessage: 'Cancelled by user',
              isCore: isCriticalPackage(rem.name),
            ),
          );
        }
        appendLine('\n# Stopped by user before starting ${queue[i].name}.');
        break;
      }

      final pkg = queue[i];
      final pkgIsCore = isCriticalPackage(pkg.name);
      final verDiff = (pkg.newVersion != null && pkg.newVersion!.isNotEmpty)
          ? ' (${pkg.version} -> ${pkg.newVersion})'
          : '';

      appendLine(
        '\n[${i + 1}/${queue.length}] Upgrading ${pkg.name}$verDiff...',
      );
      emit(
        completedCount: results.length,
        currentIndex: i + 1,
        currentPackage: pkg,
      );

      final stopwatch = Stopwatch()..start();
      PackageUpgradeExecutionResult exec;
      try {
        exec = await upgradePackageDetailed(
          pkg.name,
          refreshDashboardOnSuccess: false,
        );
      } catch (e) {
        exec = PackageUpgradeExecutionResult(
          packageName: pkg.name,
          rpcResult: RpcResult.networkError('Unexpected error: $e'),
          commandLine:
              '${_engine == PackageManagerEngine.apk ? 'apk' : 'opkg'} upgrade ${pkg.name}',
        );
      }
      stopwatch.stop();

      if (exec.commandLine.isNotEmpty) {
        appendLine('\$ ${exec.commandLine}');
      }
      final combined = exec.combinedOutput;
      if (combined.isNotEmpty) {
        appendLine(combined);
      }

      final PackageUpgradeOutcome outcome;
      String? errSummary;
      if (exec.isSuccess) {
        outcome = exec.alreadyUpToDate
            ? PackageUpgradeOutcome.alreadyUpToDate
            : PackageUpgradeOutcome.upgraded;
        appendLine(
          '[OK] ${pkg.name} ${exec.alreadyUpToDate ? 'already up to date' : 'upgraded'} (${stopwatch.elapsedMilliseconds} ms)',
        );
      } else {
        outcome = PackageUpgradeOutcome.failed;
        errSummary = exec.rpcResult.userFriendlyPackageError;
        final codeSuffix = exec.exitCode != null
            ? ' (exit ${exec.exitCode})'
            : '';
        appendLine('[ERROR$codeSuffix] ${pkg.name}: $errSummary');
      }

      results.add(
        PackageUpgradeItemResult(
          package: pkg,
          outcome: outcome,
          commandLine: exec.commandLine,
          stdout: exec.stdout,
          stderr: exec.stderr,
          exitCode: exec.exitCode,
          errorMessage: errSummary,
          duration: stopwatch.elapsed,
          isCore: pkgIsCore,
          isStorageOrReadOnlyError: exec.hasStorageOrReadOnlyError,
          isMemoryError: exec.hasMemoryError,
        ),
      );

      if (!exec.isSuccess && exec.isFatalSystemError) {
        stoppedDueToFatal = true;
        for (var j = i + 1; j < queue.length; j++) {
          final rem = queue[j];
          results.add(
            PackageUpgradeItemResult(
              package: rem,
              outcome: PackageUpgradeOutcome.skipped,
              errorMessage: errSummary ?? 'Halted due to system error',
              isCore: isCriticalPackage(rem.name),
            ),
          );
        }
        appendLine('\n# Upgrade halted early due to system error: $errSummary');
        emit(
          completedCount: results.length,
          currentIndex: i + 1,
          currentPackage: pkg,
        );
        break;
      }

      emit(
        completedCount: results.length,
        currentIndex: i + 1,
        currentPackage: pkg,
      );
    }

    if (results.any((r) => r.isSuccess)) {
      // Trigger dashboard telemetry refresh in the background so finishing a
      // batch upgrade immediately unlocks the summary UI instead of stalling on
      // unrelated dashboard/client RPCs or momentary web-server restarts.
      try {
        unawaited(_refreshDashboard().then((_) {}, onError: (_) {}));
      } catch (_) {}
    }

    appendLine(
      '\n# Finished: ${results.where((r) => r.isSuccess).length} succeeded, '
      '${results.where((r) => r.outcome == PackageUpgradeOutcome.failed).length} failed, '
      '${results.where((r) => r.outcome == PackageUpgradeOutcome.skipped).length} skipped.',
    );

    final finalProgress = PackageBulkUpgradeProgress(
      totalCount: queue.length,
      completedCount: results.length,
      currentIndex: queue.length,
      consoleOutput: buffer.toString().trimRight(),
      itemResults: List.unmodifiable(results),
      isFinished: true,
      isCancelled: stoppedEarlyByUser,
      stoppedDueToFatalError: stoppedDueToFatal,
    );
    onProgress?.call(finalProgress);
    return finalProgress;
  }

  /// Install a custom package from a URL or custom package name
  Future<RpcResult<String>> installCustomPackage(String target) async {
    final clean = target.trim();
    if (clean.isEmpty) {
      return RpcResult.failed(
        'Package name, URL, or file path cannot be empty',
      );
    }
    return managePackageResult(packageName: clean, action: 'install');
  }

  /// Manage software packages on OpenWrt (OPKG / APK) returning classified RpcResult
  Future<RpcResult<String>> managePackageResult({
    required String packageName,
    required String action,
  }) async {
    final detailed = await _managePackageDetailed(
      packageName: packageName,
      action: action,
      refreshDashboardOnSuccess: true,
    );
    return detailed.rpcResult;
  }

  Future<PackageUpgradeExecutionResult> _managePackageDetailed({
    required String packageName,
    required String action,
    required bool refreshDashboardOnSuccess,
  }) async {
    final engine = _engine;
    final isApk = engine == PackageManagerEngine.apk;
    final cmd = isApk ? 'apk' : 'opkg';
    final cleanPkg = packageName.trim();
    final fallbackCmdLine = cleanPkg.isEmpty
        ? '$cmd $action'
        : '$cmd $action $cleanPkg';

    if (_isReviewerMode) {
      final rpc = RpcResult.success(
        'Action $action on "$cleanPkg" completed successfully (Reviewer Mode)',
      );
      if (refreshDashboardOnSuccess) {
        await _refreshDashboard();
      }
      return PackageUpgradeExecutionResult(
        packageName: cleanPkg,
        rpcResult: rpc,
        commandLine: fallbackCmdLine,
        stdout: 'OK: Action $action on $cleanPkg completed (Reviewer Mode)',
        exitCode: 0,
      );
    }
    if (_ip == null || _sysauth == null) {
      return PackageUpgradeExecutionResult(
        packageName: cleanPkg,
        rpcResult: RpcResult.networkError('No active router session'),
        commandLine: fallbackCmdLine,
      );
    }

    if (engine == PackageManagerEngine.none) {
      return PackageUpgradeExecutionResult(
        packageName: cleanPkg,
        rpcResult: RpcResult.methodNotFound(
          'No package manager detected on this router',
        ),
        commandLine: fallbackCmdLine,
      );
    }

    final api = _apiServiceRef()!;
    final ip = _ip!;
    final sysauth = _sysauth!;
    final useHttps = _useHttps;
    final List<String> helperArgs;
    if (action == 'update') {
      helperArgs = ['update'];
    } else if (cleanPkg.isNotEmpty) {
      helperArgs = [action, cleanPkg];
    } else {
      helperArgs = [action];
    }

    Future<void> onActionSucceeded() async {
      if (action == 'install' || action == 'remove') {
        _clearOptionalUciCache?.call();
      }
      if (refreshDashboardOnSuccess) {
        await _refreshDashboard();
      }
    }

    Future<dynamic> callExecWithLongTimeout(Map<String, dynamic> params) {
      if (api is RealApiService) {
        return api.callWithTimeout(
          ip,
          sysauth,
          useHttps,
          object: 'file',
          method: 'exec',
          params: params,
          receiveTimeout: const Duration(seconds: 90),
        );
      }
      return api.call(
        ip,
        sysauth,
        useHttps,
        object: 'file',
        method: 'exec',
        params: params,
      );
    }

    // 1. LuCI universal backend via streaming cgi-exec:
    try {
      final cgiRes = await api.execDirectCgi(
        ip,
        sysauth,
        useHttps,
        command: '/usr/libexec/package-manager-call',
        params: helperArgs,
        stderr: 1,
      );

      if (cgiRes != null && cgiRes.trim().isNotEmpty) {
        final trimmed = cgiRes.trim();
        final lower = trimmed.toLowerCase();
        if (!lower.startsWith('<!doctype') && !lower.startsWith('<html')) {
          final parsed = _parseDetailedHelperOutputString(
            raw: trimmed,
            packageName: cleanPkg,
            fallbackCommandLine: fallbackCmdLine,
          );
          if (!parsed.rpcResult.isMethodNotFound &&
              !parsed.rpcResult.isPermissionDenied) {
            if (parsed.isSuccess) {
              await onActionSucceeded();
            }
            return parsed;
          }
        }
      }
    } catch (_) {}

    // 2. Secondary fallback: file.exec /usr/libexec/package-manager-call
    try {
      final helperRpc = await callExecWithLongTimeout({
        'command': '/usr/libexec/package-manager-call',
        'params': helperArgs,
      });

      final parsedHelper = _parseDetailedHelperRpc(
        rpcResponse: helperRpc,
        packageName: cleanPkg,
        fallbackCommandLine: fallbackCmdLine,
      );
      if (!parsedHelper.rpcResult.isMethodNotFound) {
        if (parsedHelper.isSuccess) {
          await onActionSucceeded();
        }
        return parsedHelper;
      }
    } catch (_) {}

    // 3. Direct binary fallback (apk / opkg)
    try {
      final List<String> rawArgs;
      if (action == 'install') {
        rawArgs = isApk ? ['add', cleanPkg] : ['install', cleanPkg];
      } else if (action == 'remove') {
        rawArgs = isApk ? ['del', cleanPkg] : ['remove', cleanPkg];
      } else if (action == 'update') {
        rawArgs = ['update'];
      } else if (action == 'upgrade') {
        rawArgs = ['upgrade', cleanPkg];
      } else {
        rawArgs = [action];
        if (cleanPkg.isNotEmpty) rawArgs.add(cleanPkg);
      }

      final directCmdLine = '$cmd ${rawArgs.join(' ')}';
      final rawRpc = await callExecWithLongTimeout({
        'command': cmd,
        'params': rawArgs,
      });

      String rawStdout = '';
      String rawStderr = '';
      int? rawCode;
      if (rawRpc is List && rawRpc.length > 1 && rawRpc[1] is Map) {
        final m = rawRpc[1] as Map;
        rawStdout = m['stdout']?.toString().trim() ?? '';
        rawStderr = m['stderr']?.toString().trim() ?? '';
        rawCode = m['code'] is num ? (m['code'] as num).toInt() : null;
      }

      final result = RpcResult.classifyExecResult<String>(rawRpc, (data) {
        if (data is Map && data['stdout'] != null) {
          return data['stdout'].toString();
        }
        return 'Action completed successfully';
      });

      if (result.status == RpcCallStatus.methodNotFound) {
        Logger.warning(
          'Package action returned methodNotFound. Triggering background capability re-probe.',
        );
        unawaited(_redetectCapabilities());
      }

      if (result.isSuccess) {
        await onActionSucceeded();
      }

      return PackageUpgradeExecutionResult(
        packageName: cleanPkg,
        rpcResult: result,
        commandLine: directCmdLine,
        stdout: rawStdout.isNotEmpty ? rawStdout : (result.data ?? ''),
        stderr: rawStderr,
        exitCode: rawCode ?? result.errorCode ?? (result.isSuccess ? 0 : null),
        alreadyUpToDate:
            result.isSuccess && _isAlreadyUpToDateOutput(rawStdout, rawStderr),
        isFatalSystemError:
            !result.isSuccess &&
            _isFatalSystemFailure(result, rawStdout, rawStderr),
      );
    } catch (e) {
      Logger.error('Failed package action $action for $cleanPkg: $e');
      final rpc = RpcResult<String>.networkError(
        'Network error executing package action: $e',
      );
      return PackageUpgradeExecutionResult(
        packageName: cleanPkg,
        rpcResult: rpc,
        commandLine: fallbackCmdLine,
        stderr: e.toString(),
      );
    }
  }

  /// Backward-compatible wrapper for managePackage
  Future<bool> managePackage({
    required String packageName,
    required String action,
  }) async {
    final res = await managePackageResult(
      packageName: packageName,
      action: action,
    );
    return res.isSuccess;
  }
}
