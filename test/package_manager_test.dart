// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yet_another_luci_app/design/luci_theme.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import 'package:yet_another_luci_app/models/router.dart' as model;
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/models/rpc_result.dart';
import 'package:yet_another_luci_app/modules/package_manager/models/package_info.dart';
import 'package:yet_another_luci_app/modules/package_manager/screens/package_manager_screen.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/interfaces/api_service_interface.dart';
import 'package:yet_another_luci_app/services/interfaces/auth_service_interface.dart';
import 'package:yet_another_luci_app/services/mock_api_service.dart';
import 'package:yet_another_luci_app/services/mock_ssh_service.dart';
import 'package:yet_another_luci_app/services/router_service.dart';
import 'package:yet_another_luci_app/state/app_state.dart';
import 'package:yet_another_luci_app/state/controllers/package_controller.dart';

void main() {
  group('Package Manager Engine Wiring Tests', () {
    test('PackageManagerType is unified with PackageManagerEngine', () {
      expect(PackageManagerType.opkg, equals(PackageManagerEngine.opkg));
      expect(PackageManagerType.apk, equals(PackageManagerEngine.apk));
      expect(PackageManagerType.none, equals(PackageManagerEngine.none));
    });

    test('classifyExecResult maps exit code 127 to methodNotFound', () {
      final execPayload = [
        0,
        {'code': 127, 'stdout': '', 'stderr': 'opkg: command not found'},
      ];

      final result = RpcResult.classifyExecResult<String>(
        execPayload,
        (data) => data['stdout'],
      );
      expect(result.status, equals(RpcCallStatus.methodNotFound));
      expect(result.isMethodNotFound, isTrue);
    });

    test(
      'classifyExecResult maps exit code 126 and permission denied stderr to permissionDenied',
      () {
        final execPayload = [
          0,
          {
            'code': 126,
            'stdout': '',
            'stderr': 'Permission denied executing command',
          },
        ];

        final result = RpcResult.classifyExecResult<String>(
          execPayload,
          (data) => data['stdout'],
        );
        expect(result.status, equals(RpcCallStatus.permissionDenied));
        expect(result.isPermissionDenied, isTrue);
      },
    );

    test(
      'classifyExecResult maps non-zero exit code to failed with raw stderr detail',
      () {
        final execPayload = [
          0,
          {
            'code': 1,
            'stdout': '',
            'stderr':
                'opkg_install_cmd: Cannot install package luci-app-test: No space left on device',
          },
        ];

        final result = RpcResult.classifyExecResult<String>(
          execPayload,
          (data) => data['stdout'],
        );
        expect(result.status, equals(RpcCallStatus.failed));
        expect(result.errorMessage, contains('No space left on device'));
      },
    );

    test('classifyExecResult maps exit code 0 to success', () {
      final execPayload = [
        0,
        {'code': 0, 'stdout': 'base-files - 1570-r23805\n', 'stderr': ''},
      ];

      final result = RpcResult.classifyExecResult<String>(
        execPayload,
        (data) => data['stdout'],
      );
      expect(result.status, equals(RpcCallStatus.success));
      expect(result.isSuccess, isTrue);
      expect(result.data, equals('base-files - 1570-r23805\n'));
    });

    test(
      'fromDashboardData parses package-manager-call OPKG status output on APK routers',
      () {
        const sampleOutput = '''
Package: apk-mbedtls
Version: 3.0.5-r2
Depends: libc, libmbedtls21
Status: install ok installed
Description: apk package manager (mbedtls)

Package: base-files
Version: 1696~b21cfa8f8c
Status: install ok installed
Description: OpenWrt base files
''';
        final overview = PackageManagerOverview.fromDashboardData({
          'packageManager': 'apk',
          'installedPackages': sampleOutput,
        });
        expect(overview.installedPackages.length, 2);
        expect(overview.installedPackages[0].name, 'apk-mbedtls');
        expect(overview.installedPackages[0].version, '3.0.5-r2');
        expect(overview.installedPackages[1].name, 'base-files');
      },
    );

    test(
      'fromDashboardData returns empty installed list when RPC data is missing',
      () {
        final overview = PackageManagerOverview.fromDashboardData({
          'packageManager': 'apk',
          'installedPackages': null,
        });
        expect(overview.installedPackages, isEmpty);
        expect(overview.availablePackages, isEmpty);
      },
    );

    test('OpenWrtPackageRepository correctly parses OPKG feeds', () {
      const line =
          'src/gz openwrt_core https://downloads.openwrt.org/snapshots/packages/x86_64/base';
      final repo = OpenWrtPackageRepository.parseOpkgLine(line);

      expect(repo, isNotNull);
      expect(repo!.name, equals('openwrt_core'));
      expect(
        repo.url,
        equals('https://downloads.openwrt.org/snapshots/packages/x86_64/base'),
      );
      expect(repo.engine, equals(PackageManagerEngine.opkg));
    });

    test('OpenWrtPackageRepository correctly parses APK repositories', () {
      const line =
          'https://downloads.openwrt.org/snapshots/packages/x86_64/base';
      final repo = OpenWrtPackageRepository.parseApkLine(line);

      expect(repo, isNotNull);
      expect(
        repo!.url,
        equals('https://downloads.openwrt.org/snapshots/packages/x86_64/base'),
      );
      expect(repo.engine, equals(PackageManagerEngine.apk));
    });

    test(
      'PackageManagerOverview parses OPKG status file blocks (/usr/lib/opkg/status)',
      () {
        const opkgStatus = '''
Package: base-files
Version: 1570-r23805
Status: install ok installed
Architecture: x86_64
Description: OpenWrt core base files

Package: luci-app-firewall
Version: 1.0.0-1
Status: install ok installed
Description: Firewall configuration user interface
''';
        final overview = PackageManagerOverview.fromDashboardData({
          'packageManager': 'opkg',
          'installedPackages': opkgStatus,
        });

        expect(overview.installedPackages.length, equals(2));
        expect(overview.installedPackages[0].name, equals('base-files'));
        expect(overview.installedPackages[0].version, equals('1570-r23805'));
        expect(overview.installedPackages[1].name, equals('luci-app-firewall'));
      },
    );

    test(
      'PackageManagerOverview parses APK database blocks (/lib/apk/db/installed)',
      () {
        const apkDb = '''
C:Q1abc123
P:zlib
V:1.2.13-r1
T:Compression library

C:Q1def456
P:busybox
V:1.36.1-r2
T:Essential command line utilities
''';
        final overview = PackageManagerOverview.fromDashboardData({
          'packageManager': 'apk',
          'installedPackages': apkDb,
        });

        expect(overview.installedPackages.length, equals(2));
        expect(overview.installedPackages[0].name, equals('zlib'));
        expect(overview.installedPackages[0].version, equals('1.2.13-r1'));
        expect(overview.installedPackages[1].name, equals('busybox'));
      },
    );

    test(
      'PackageManagerOverview parses apk info -v single-word output lines',
      () {
        const apkInfo = '''
zlib-1.2.13-r1
busybox-1.36.1-r2
luci-mod-status-24.10.0-r1
''';
        final overview = PackageManagerOverview.fromDashboardData({
          'packageManager': 'apk',
          'installedPackages': apkInfo,
        });

        expect(overview.installedPackages.length, equals(3));
        expect(overview.installedPackages[0].name, equals('zlib'));
        expect(overview.installedPackages[0].version, equals('1.2.13-r1'));
        expect(overview.installedPackages[1].name, equals('busybox'));
        expect(overview.installedPackages[1].version, equals('1.36.1-r2'));
      },
    );

    test(
      'fileExecParams and fileExecArgs preserve RPC compatibility for file.exec',
      () {
        final params = RealApiService.fileExecParams(
          '/usr/libexec/package-manager-call',
          ['list-installed'],
        );
        expect(
          params,
          containsPair('command', '/usr/libexec/package-manager-call'),
        );
        expect(params, contains('params'));
        expect(params, isNot(contains('args')));

        final args = RealApiService.fileExecArgs(
          '/usr/libexec/package-manager-call',
          ['list-installed'],
        );
        expect(
          args,
          containsPair('command', '/usr/libexec/package-manager-call'),
        );
        expect(args, contains('args'));
        expect(args, isNot(contains('params')));
      },
    );

    test(
      'RpcResult correctly identifies permissionDenied status (ubus code 6)',
      () {
        final ubusPermError = [6, 'Access denied'];
        final res = RpcResult.fromUbusResponse<String>(
          ubusPermError,
          (d) => d.toString(),
        );
        expect(res.isPermissionDenied, isTrue);
        expect(res.status, equals(RpcCallStatus.permissionDenied));
      },
    );

    test(
      'OpenWrtPackage formattedSize formats bytes, KB, and MB accurately',
      () {
        const pkgBytes = OpenWrtPackage(
          name: 'tiny',
          version: '1.0',
          description: 'tiny pkg',
          managerType: PackageManagerType.opkg,
          installedSize: '512',
          isInstalled: true,
        );
        expect(pkgBytes.formattedSize, equals('512 B'));

        const pkgKb = OpenWrtPackage(
          name: 'medium',
          version: '1.0',
          description: 'medium pkg',
          managerType: PackageManagerType.opkg,
          installedSize: '20480',
          isInstalled: true,
        );
        expect(pkgKb.formattedSize, equals('20.0 KB'));

        const pkgMb = OpenWrtPackage(
          name: 'large',
          version: '1.0',
          description: 'large pkg',
          managerType: PackageManagerType.apk,
          installedSize: '2097152',
          isInstalled: true,
        );
        expect(pkgMb.formattedSize, equals('2.00 MB'));
      },
    );

    test('OpenWrtPackage fileExtension reflects engine correctly', () {
      const opkgPkg = OpenWrtPackage(
        name: 'test',
        version: '1.0',
        description: '',
        managerType: PackageManagerType.opkg,
        isInstalled: true,
      );
      expect(opkgPkg.fileExtension, equals('.ipk'));

      const apkPkg = OpenWrtPackage(
        name: 'test',
        version: '1.0',
        description: '',
        managerType: PackageManagerType.apk,
        isInstalled: true,
      );
      expect(apkPkg.fileExtension, equals('.apk'));
    });

    test('parseControlBlocks parses full metadata for opkg/apk output', () {
      const blockData = '''
Package: luci-app-wireguard
Version: 1.2.3-1
Depends: wireguard-tools, luci-base
Section: luci
Architecture: all
Installed-Size: 15360
License: Apache-2.0
Description: WireGuard Status and Configuration Web UI

Package: wireguard-tools
Version: 1.0.20210914-1
Depends: kmod-wireguard
Section: net
Architecture: x86_64
Installed-Size: 32768
License: GPL-2.0
Description: WireGuard tools (wg, wg-quick)
''';

      final packages = PackageManagerOverview.parseControlBlocks(
        blockData,
        isInstalled: true,
        type: PackageManagerType.opkg,
      );

      expect(packages.length, equals(2));

      final p1 = packages[0];
      expect(p1.name, equals('luci-app-wireguard'));
      expect(p1.version, equals('1.2.3-1'));
      expect(p1.dependencies, equals('wireguard-tools, luci-base'));
      expect(p1.section, equals('luci'));
      expect(p1.architecture, equals('all'));
      expect(p1.installedSize, equals('15360'));
      expect(p1.license, equals('Apache-2.0'));
      expect(
        p1.description,
        equals('WireGuard Status and Configuration Web UI'),
      );
      expect(p1.isInstalled, isTrue);

      final p2 = packages[1];
      expect(p2.name, equals('wireguard-tools'));
      expect(p2.version, equals('1.0.20210914-1'));
      expect(p2.dependencies, equals('kmod-wireguard'));
      expect(p2.section, equals('net'));
      expect(p2.architecture, equals('x86_64'));
      expect(p2.installedSize, equals('32768'));
      expect(p2.license, equals('GPL-2.0'));
    });

    test(
      'parseApkDb parses APK db installed entries with dependencies and license',
      () {
        const apkData = '''
C:Q1test123
P:curl
V:8.5.0-r0
T:Command line tool for transferring data with URLs
I:450560
D:libcurl ca-certificates
L:MIT

C:Q1test456
P:libcurl
V:8.5.0-r0
T:Multi-protocol file transfer library
I:720896
D:libmbedtls
L:MIT
''';

        final packages = PackageManagerOverview.parseApkDb(apkData);
        expect(packages.length, equals(2));

        final curl = packages[0];
        expect(curl.name, equals('curl'));
        expect(curl.version, equals('8.5.0-r0'));
        expect(
          curl.description,
          equals('Command line tool for transferring data with URLs'),
        );
        expect(curl.installedSize, equals('450560'));
        expect(curl.dependencies, equals('libcurl ca-certificates'));
        expect(curl.license, equals('MIT'));
        expect(curl.managerType, equals(PackageManagerType.apk));
        expect(curl.isInstalled, isTrue);
      },
    );

    test(
      'upgradablePackages identifies packages with newer versions available',
      () {
        final overview = PackageManagerOverview.fromDashboardData({
          'packageManager': 'apk',
          'installedPackages': [
            {'name': 'curl', 'version': '8.4.0-r0'},
            {'name': 'busybox', 'version': '1.36.1-r1'},
          ],
          'availablePackages': [
            {'name': 'curl', 'version': '8.5.0-r0'},
            {'name': 'busybox', 'version': '1.36.1-r1'},
            {'name': 'htop', 'version': '3.3.0'},
          ],
        });

        final updates = overview.upgradablePackages;
        expect(updates.length, equals(1));
        expect(updates[0].name, equals('curl'));
        expect(updates[0].version, equals('8.4.0-r0'));
        expect(updates[0].newVersion, equals('8.5.0-r0'));
        expect(updates[0].hasUpdate, isTrue);
      },
    );

    test(
      'PackageController.isCriticalPackage safeguards system core components',
      () {
        // Core system components must be detected as critical
        expect(PackageController.isCriticalPackage('luci'), isTrue);
        expect(PackageController.isCriticalPackage('luci-base'), isTrue);
        expect(PackageController.isCriticalPackage('base-files'), isTrue);
        expect(PackageController.isCriticalPackage('dropbear'), isTrue);
        expect(PackageController.isCriticalPackage('busybox'), isTrue);
        expect(PackageController.isCriticalPackage('kernel'), isTrue);
        expect(PackageController.isCriticalPackage('netifd'), isTrue);
        expect(PackageController.isCriticalPackage('rpcd'), isTrue);
        expect(PackageController.isCriticalPackage('apk-mbedtls'), isTrue);
        expect(PackageController.isCriticalPackage('opkg'), isTrue);
        expect(PackageController.isCriticalPackage('libc'), isTrue);

        // User applications should not be critical
        expect(
          PackageController.isCriticalPackage('luci-app-wireguard'),
          isFalse,
        );
        expect(PackageController.isCriticalPackage('curl'), isFalse);
        expect(PackageController.isCriticalPackage('htop'), isFalse);
        expect(PackageController.isCriticalPackage('iperf3'), isFalse);
      },
    );

    test('Package name regex validator enforces single package isolation', () {
      final validRegex = RegExp(r'^[a-zA-Z0-9_\-\.\+]+$');

      // Valid names
      expect(validRegex.hasMatch('luci-app-wireguard'), isTrue);
      expect(validRegex.hasMatch('kmod-crypto-aead+test'), isTrue);
      expect(validRegex.hasMatch('libopenssl3'), isTrue);
      expect(validRegex.hasMatch('base-files_1570'), isTrue);

      // Invalid names containing command injection, spaces, shell chars
      expect(validRegex.hasMatch('pkg1 pkg2'), isFalse);
      expect(validRegex.hasMatch('pkg1; rm -rf /'), isFalse);
      expect(validRegex.hasMatch('pkg1 && evil'), isFalse);
      expect(validRegex.hasMatch('pkg1 | cat'), isFalse);
      expect(validRegex.hasMatch('`reboot`'), isFalse);
      expect(validRegex.hasMatch('*'), isFalse);
      expect(validRegex.hasMatch(''), isFalse);
    });

    test(
      'parseJsonPackages accurately parses APK package-manager-call JSON output',
      () {
        final jsonList = [
          {
            'package': 'apk-mbedtls-3.0.5-r2',
            'name': 'apk-mbedtls',
            'version': '3.0.5-r2',
            'description': 'apk package manager (mbedtls)',
            'arch': 'x86_64',
            'license': 'GPL-2.0',
            'installed-size': 19821,
            'file-size': 9821,
            'depends': ['libc', 'libmbedtls21', 'zlib'],
            'status': ['installed'],
          },
          {
            'package': 'luci-base-git-24.010',
            'name': 'luci-base',
            'version': 'git-24.010',
            'description': 'LuCI core libraries',
            'arch': 'all',
            'license': 'Apache-2.0',
            'installed-size': 145000,
            'file-size': 65000,
            'depends': ['rpcd', 'ucode'],
            'status': ['installed'],
          },
        ];

        final packages = PackageManagerOverview.parseJsonPackages(
          jsonList,
          isInstalled: true,
          managerType: PackageManagerType.apk,
        );

        expect(packages.length, equals(2));
        final apkPkg = packages[0];
        expect(apkPkg.name, equals('apk-mbedtls'));
        expect(apkPkg.version, equals('3.0.5-r2'));
        expect(apkPkg.dependencies, equals('libc, libmbedtls21, zlib'));
        expect(apkPkg.installedSize, equals('19821'));
        expect(apkPkg.size, equals('9821'));
        expect(apkPkg.isInstalled, isTrue);
        expect(apkPkg.managerType, equals(PackageManagerType.apk));
        expect(apkPkg.fileExtension, equals('.apk'));
      },
    );

    test(
      'fromDashboardData detects JSON array string and switches engine to APK',
      () {
        final jsonString = jsonEncode([
          {
            'package': 'wireguard-tools-1.0.20210914-1',
            'name': 'wireguard-tools',
            'version': '1.0.20210914-1',
            'description': 'WireGuard tools',
            'arch': 'x86_64',
            'installed-size': 32768,
            'status': ['installed'],
          },
        ]);

        // Even if router capabilities or cache erroneously said 'opkg':
        final overview = PackageManagerOverview.fromDashboardData({
          'packageManager': 'opkg',
          'installedPackages': jsonString,
        });

        expect(overview.activeManager, equals(PackageManagerType.apk));
        expect(overview.installedPackages.length, equals(1));
        expect(
          overview.installedPackages.first.name,
          equals('wireguard-tools'),
        );
        expect(overview.installedPackages.first.fileExtension, equals('.apk'));
      },
    );

    test(
      '237 packages payload parses accurately without truncation or data loss',
      () {
        final sampleList = List.generate(
          237,
          (i) => {
            'package': 'pkg-$i-1.0.0',
            'name': 'pkg-$i',
            'version': '1.0.0',
            'description': 'Sample package number $i',
            'arch': 'x86_64',
            'installed-size': 1024 * (i + 1),
            'file-size': 512 * (i + 1),
            'status': ['installed'],
          },
        );

        final overview = PackageManagerOverview.fromDashboardData({
          'packageManager': 'apk',
          'installedPackages': sampleList,
        });

        expect(overview.installedPackages.length, equals(237));
        expect(overview.activeManager, equals(PackageManagerType.apk));
        expect(overview.installedPackages[0].fileExtension, equals('.apk'));
        expect(overview.installedPackages[236].fileExtension, equals('.apk'));
      },
    );

    test('isInsufficientStorage detects out of space errors accurately', () {
      final apkError = RpcResult<String>.failed(
        'ERROR: ip-tiny-6.18.0-r2: failed to extract usr/libexec/ip-tiny: No space left on device\n'
        'ERROR: ip-tiny-6.18.0-r2: No space left on device\n'
        'ERROR: System state may be inconsistent: failed to write database: No space left on device',
        code: 5,
      );
      expect(apkError.isInsufficientStorage, isTrue);
      expect(
        apkError.userFriendlyPackageError,
        equals(
          'Insufficient storage space on router (No space left on device).',
        ),
      );

      final opkgError = RpcResult<String>.failed(
        'Collected errors:\n'
        ' * verify_pkg_installable: Only 64kb available on filesystem /overlay, pkg ddns-scripts needs 350kb.\n'
        ' * opkg_install_cmd: Cannot install package ddns-scripts.',
        code: 1,
      );
      expect(opkgError.isInsufficientStorage, isTrue);
      expect(
        opkgError.userFriendlyPackageError,
        equals(
          'Insufficient storage space on router (No space left on device).',
        ),
      );

      final normalError = RpcResult<String>.failed(
        'ERROR: unable to select packages:\n  ddns-scripts-bogus (no such package)',
        code: 1,
      );
      expect(normalError.isInsufficientStorage, isFalse);
      expect(
        normalError.userFriendlyPackageError,
        equals('unable to select packages:'),
      );
    });

    test(
      'fromUbusResponse and classifyExecResult recognize ubus timeout code 7',
      () {
        final ubusTimeout = RpcResult.fromUbusResponse<String>([
          7,
        ], (d) => d.toString());
        expect(ubusTimeout.status, equals(RpcCallStatus.failed));
        expect(ubusTimeout.errorCode, equals(7));
        expect(
          ubusTimeout.errorMessage,
          contains('timed out on router (ubus error 7)'),
        );

        final execTimeout = RpcResult.classifyExecResult<String>([
          7,
        ], (d) => d.toString());
        expect(execTimeout.status, equals(RpcCallStatus.failed));
        expect(execTimeout.errorCode, equals(7));
        expect(
          execTimeout.errorMessage,
          contains('timed out on router (ubus error 7)'),
        );
      },
    );

    test(
      'PackageController.getFreeDiskSpace returns mock bytes in reviewer mode',
      () async {
        final controller = PackageController(
          apiServiceRef: () => null,
          authServiceRef: () => null,
          routerServiceRef: () => null,
          capabilitiesRef: () => null,
          reviewerModeRef: () => true,
          refreshDashboard: () async {},
          redetectCapabilities: () async {},
        );

        final freeSpace = await controller.getFreeDiskSpace();
        expect(freeSpace, isNotNull);
        expect(freeSpace, equals(50 * 1024 * 1024));
      },
    );
  });

  group('PackageController Bulk Upgrade & Ordering Tests', () {
    test(
      'orderPackagesForUpgrade puts non-core first and transport/LuCI daemons last',
      () {
        const packages = [
          OpenWrtPackage(
            name: 'luci',
            version: '1.0',
            description: 'LuCI',
            isInstalled: true,
          ),
          OpenWrtPackage(
            name: 'curl',
            version: '8.4.0',
            description: 'curl',
            isInstalled: true,
          ),
          OpenWrtPackage(
            name: 'kmod-nf-nat',
            version: '6.1',
            description: 'kernel mod',
            isInstalled: true,
          ),
          OpenWrtPackage(
            name: 'rpcd',
            version: '2024',
            description: 'rpcd',
            isInstalled: true,
          ),
          OpenWrtPackage(
            name: 'htop',
            version: '3.2',
            description: 'htop',
            isInstalled: true,
          ),
          OpenWrtPackage(
            name: 'curl',
            version: '8.4.0',
            description: 'duplicate ignored',
            isInstalled: true,
          ),
        ];

        final ordered = PackageController.orderPackagesForUpgrade(packages);
        expect(
          ordered.map((p) => p.name).toList(),
          equals(['curl', 'htop', 'kmod-nf-nat', 'luci', 'rpcd']),
        );
      },
    );

    test(
      'upgradePackagesBatch with includeCore=false skips core packages, streams console, and refreshes once',
      () async {
        final mockApi = _BatchMockApiService(engine: PackageManagerEngine.apk);
        final routerService = RouterService()
          ..updateRouterInMemory(
            model.Router(
              id: 'r1',
              ipAddress: '192.168.1.1',
              username: 'root',
              password: 'pw',
              useHttps: false,
            ),
          );
        var refreshCalls = 0;
        final controller = PackageController(
          apiServiceRef: () => mockApi,
          authServiceRef: () => _PackageStubAuthService(),
          routerServiceRef: () => routerService,
          capabilitiesRef: () => _completeCaps(PackageManagerEngine.apk),
          reviewerModeRef: () => false,
          refreshDashboard: () async => refreshCalls++,
          redetectCapabilities: () async {},
        );

        const updates = [
          OpenWrtPackage(
            name: 'luci-base',
            version: '24.1',
            newVersion: '24.2',
            description: 'LuCI base',
            isInstalled: true,
            hasUpdate: true,
          ),
          OpenWrtPackage(
            name: 'curl',
            version: '8.4',
            newVersion: '8.5',
            description: 'curl',
            isInstalled: true,
            hasUpdate: true,
          ),
          OpenWrtPackage(
            name: 'htop',
            version: '3.2',
            newVersion: '3.3',
            description: 'htop',
            isInstalled: true,
            hasUpdate: true,
          ),
        ];

        final snapshots = <PackageBulkUpgradeProgress>[];
        final summary = await controller.upgradePackagesBatch(
          updates,
          includeCore: false,
          onProgress: snapshots.add,
        );

        expect(mockApi.upgradedPackageCalls, equals(['curl', 'htop']));
        expect(summary.isFinished, isTrue);
        expect(summary.totalCount, equals(2));
        expect(summary.succeededCount, equals(2));
        expect(summary.failedCount, equals(0));
        expect(summary.skippedCount, equals(0));
        expect(summary.consoleOutput, contains('APK batch upgrade started'));
        expect(summary.consoleOutput, contains(r'$ apk upgrade curl'));
        expect(summary.consoleOutput, contains('[OK] curl upgraded'));
        expect(snapshots.length, greaterThanOrEqualTo(4));
        expect(refreshCalls, equals(1));
      },
    );

    test(
      'upgradePackagesBatch halts early on fatal disk/memory error and marks remaining skipped',
      () async {
        final mockApi = _BatchMockApiService(
          engine: PackageManagerEngine.opkg,
          failingErrors: const {
            'curl':
                'Collected errors:\n * verify_pkg_installable: No space left on device',
          },
        );
        final routerService = RouterService()
          ..updateRouterInMemory(
            model.Router(
              id: 'r1',
              ipAddress: '192.168.1.1',
              username: 'root',
              password: 'pw',
              useHttps: false,
            ),
          );
        final controller = PackageController(
          apiServiceRef: () => mockApi,
          authServiceRef: () => _PackageStubAuthService(),
          routerServiceRef: () => routerService,
          capabilitiesRef: () => _completeCaps(PackageManagerEngine.opkg),
          reviewerModeRef: () => false,
          refreshDashboard: () async {},
          redetectCapabilities: () async {},
        );

        const updates = [
          OpenWrtPackage(
            name: 'curl',
            version: '8.4',
            newVersion: '8.5',
            description: 'curl',
            isInstalled: true,
            hasUpdate: true,
          ),
          OpenWrtPackage(
            name: 'htop',
            version: '3.2',
            newVersion: '3.3',
            description: 'htop',
            isInstalled: true,
            hasUpdate: true,
          ),
          OpenWrtPackage(
            name: 'luci-base',
            version: '24.1',
            newVersion: '24.2',
            description: 'LuCI base',
            isInstalled: true,
            hasUpdate: true,
          ),
        ];

        final summary = await controller.upgradePackagesBatch(
          updates,
          includeCore: true,
        );

        expect(mockApi.upgradedPackageCalls, equals(['curl']));
        expect(summary.stoppedDueToFatalError, isTrue);
        expect(summary.hasStorageOrMemoryIssue, isTrue);
        expect(summary.failedCount, equals(1));
        expect(summary.skippedCount, equals(2));
        expect(summary.failedItems.first.package.name, equals('curl'));
        expect(summary.consoleOutput, contains('No space left on device'));
      },
    );

    test(
      'upgradePackagesBatch supports safe cancellation before starting next package',
      () async {
        var cancelFlag = false;
        final mockApi = _BatchMockApiService(
          engine: PackageManagerEngine.opkg,
          onPackageUpgrade: (pkg) {
            if (pkg == 'curl') cancelFlag = true;
          },
        );
        final routerService = RouterService()
          ..updateRouterInMemory(
            model.Router(
              id: 'r1',
              ipAddress: '192.168.1.1',
              username: 'root',
              password: 'pw',
              useHttps: false,
            ),
          );
        final controller = PackageController(
          apiServiceRef: () => mockApi,
          authServiceRef: () => _PackageStubAuthService(),
          routerServiceRef: () => routerService,
          capabilitiesRef: () => _completeCaps(PackageManagerEngine.opkg),
          reviewerModeRef: () => false,
          refreshDashboard: () async {},
          redetectCapabilities: () async {},
        );

        const updates = [
          OpenWrtPackage(
            name: 'curl',
            version: '8.4',
            newVersion: '8.5',
            description: 'curl',
            isInstalled: true,
            hasUpdate: true,
          ),
          OpenWrtPackage(
            name: 'htop',
            version: '3.2',
            newVersion: '3.3',
            description: 'htop',
            isInstalled: true,
            hasUpdate: true,
          ),
        ];

        final summary = await controller.upgradePackagesBatch(
          updates,
          includeCore: false,
          isCancelled: () => cancelFlag,
        );

        expect(mockApi.upgradedPackageCalls, equals(['curl']));
        expect(summary.isCancelled, isTrue);
        expect(summary.succeededCount, equals(1));
        expect(summary.skippedCount, equals(1));
        expect(summary.consoleOutput, contains('Stopped by user'));
      },
    );
  });

  group('PackageManagerScreen Upgrade All & Live Console UI Tests', () {
    testWidgets(
      'Updates tab renders Upgrade Except Core and Upgrade All, shows localized core warning popup, collapsible live console, and summary without overflow at 360dp @ 1.2x',
      (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({});

        final mockApi = _BatchMockApiService(engine: PackageManagerEngine.apk);
        final appState = AppState.instance;
        await tester.runAsync(() => appState.initializationFuture);
        final router = model.Router(
          id: 'r1',
          ipAddress: '192.168.1.1',
          username: 'root',
          password: 'pw',
          useHttps: false,
        );
        appState.setSelectedRouterForTesting(router);
        appState.routerService?.updateRouterInMemory(router);
        appState.setAuthServiceForTesting(_PackageStubAuthService());
        appState.setApiServiceForTesting(mockApi);
        appState.setSshServiceForTesting(MockSshService());
        appState.setCapabilitiesForTesting(
          _completeCaps(PackageManagerEngine.apk),
        );
        addTearDown(() {
          appState.cancelThroughputTimer();
          appState.setDashboardDataForTesting(null);
          appState.setIsDashboardLoadingForTesting(false);
          appState.setSelectedRouterForTesting(null);
          appState.routerService?.clearAllRoutersInMemory();
          appState.setCapabilitiesForTesting(null);
          appState.clientControllerForTesting?.resetState();
        });

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: LuciTheme.buildDarkTheme(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const MediaQuery(
                data: MediaQueryData(
                  size: Size(360, 640),
                  textScaler: TextScaler.linear(1.2),
                ),
                child: PackageManagerScreen(),
              ),
            ),
          ),
        );
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
          if (find.byType(TabBarView).evaluate().isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Switch to Updates tab.
        await tester.tap(find.text('Updates'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('pkg_upgrade_except_core_btn')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('pkg_upgrade_all_btn')), findsOneWidget);
        expect(find.text('Upgrade Except Core (2)'), findsOneWidget);
        expect(find.text('Upgrade All (3)'), findsOneWidget);

        // Tapping Upgrade All triggers localized core warning dialog.
        await tester.tap(find.byKey(const Key('pkg_upgrade_all_btn')));
        await tester.pumpAndSettle();
        expect(find.text('Core Package Warning'), findsOneWidget);
        expect(
          find.byKey(const Key('core_warn_upgrade_except_core_btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('core_warn_upgrade_all_anyway_btn')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('core_warn_cancel_btn')), findsOneWidget);

        // Follow recommended choice: Upgrade Except Core (Recommended).
        await tester.tap(
          find.byKey(const Key('core_warn_upgrade_except_core_btn')),
        );
        await tester.pumpAndSettle();

        // Non-core packages upgraded, luci-base skipped.
        expect(mockApi.upgradedPackageCalls, equals(['curl', 'htop']));
        expect(find.text('All Upgrades Completed'), findsOneWidget);
        expect(find.text('2 Upgraded'), findsOneWidget);
        expect(
          find.byKey(const Key('pkg_upgrade_console_toggle')),
          findsOneWidget,
        );
        // Collapsed by default during and after upgrade.
        expect(
          find.byKey(const Key('pkg_upgrade_console_scroll')),
          findsNothing,
        );
        expect(find.textContaining(r'$ apk upgrade curl'), findsNothing);

        // Expand and collapse console output panel.
        await tester.tap(find.byKey(const Key('pkg_upgrade_console_toggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('pkg_upgrade_console_scroll')),
          findsOneWidget,
        );
        expect(find.textContaining(r'$ apk upgrade curl'), findsOneWidget);
        await tester.tap(find.byKey(const Key('pkg_upgrade_console_toggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('pkg_upgrade_console_scroll')),
          findsNothing,
        );
        expect(find.textContaining(r'$ apk upgrade curl'), findsNothing);

        // Close summary cleanly and verify the Updates tab reloads remaining counts.
        await tester.tap(find.byKey(const Key('pkg_upgrade_done_btn')));
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
          if (find.text('Upgrade All (1)').evaluate().isNotEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();
        expect(find.text('Upgrade Except Core (0)'), findsOneWidget);
        expect(find.text('Upgrade All (1)'), findsOneWidget);
        appState.cancelThroughputTimer();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Upgrade All Anyway renders error summary when a package fails and passes German localization @ 360dp',
      (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({});

        final mockApi = _BatchMockApiService(
          engine: PackageManagerEngine.opkg,
          failingErrors: const {'luci-base': 'Checksum verification failed'},
        );
        final appState = AppState.instance;
        await tester.runAsync(() => appState.initializationFuture);
        final router = model.Router(
          id: 'r1',
          ipAddress: '192.168.1.1',
          username: 'root',
          password: 'pw',
          useHttps: false,
        );
        appState.setSelectedRouterForTesting(router);
        appState.routerService?.updateRouterInMemory(router);
        appState.setAuthServiceForTesting(_PackageStubAuthService());
        appState.setApiServiceForTesting(mockApi);
        appState.setSshServiceForTesting(MockSshService());
        appState.setCapabilitiesForTesting(
          _completeCaps(PackageManagerEngine.opkg),
        );
        addTearDown(() {
          appState.cancelThroughputTimer();
          appState.setDashboardDataForTesting(null);
          appState.setIsDashboardLoadingForTesting(false);
          appState.setSelectedRouterForTesting(null);
          appState.routerService?.clearAllRoutersInMemory();
          appState.setCapabilitiesForTesting(null);
          appState.clientControllerForTesting?.resetState();
        });

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              locale: const Locale('de'),
              theme: LuciTheme.buildLightTheme(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const MediaQuery(
                data: MediaQueryData(
                  size: Size(360, 640),
                  textScaler: TextScaler.linear(1.2),
                ),
                child: PackageManagerScreen(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('Aktualisierungen'));
        await tester.pumpAndSettle();

        expect(find.text('3 Updates verfügbar'), findsOneWidget);
        expect(find.text('2 Nicht-Core • 1 Core'), findsOneWidget);
        expect(find.text('Ohne Core aktualisieren (2)'), findsOneWidget);
        expect(find.text('Alle aktualisieren (3)'), findsOneWidget);

        await tester.tap(find.byKey(const Key('pkg_upgrade_all_btn')));
        await tester.pumpAndSettle();
        expect(find.text('Core-Paket-Warnung'), findsOneWidget);
        expect(
          find.text('Ohne Core aktualisieren (Empfohlen)'),
          findsOneWidget,
        );
        expect(find.text('Trotzdem alle aktualisieren'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('core_warn_upgrade_all_anyway_btn')),
        );
        await tester.pumpAndSettle();

        expect(
          mockApi.upgradedPackageCalls,
          equals(['curl', 'htop', 'luci-base']),
        );
        expect(find.text('Mit Fehlern abgeschlossen'), findsOneWidget);
        expect(find.text('2 aktualisiert'), findsOneWidget);
        expect(find.text('1 fehlgeschlagen'), findsOneWidget);
        expect(find.text('Fehlgeschlagene Pakete'), findsOneWidget);
        expect(find.text('Konsolenausgabe'), findsOneWidget);
        expect(find.text('Log kopieren'), findsOneWidget);
        expect(find.text('Fertig'), findsOneWidget);
        expect(find.text('exit 1'), findsOneWidget);
        expect(
          find.textContaining('Checksum verification failed'),
          findsWidgets,
        );

        await tester.tap(find.byKey(const Key('pkg_upgrade_done_btn')));
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField).first, 'nonexistent_pkg');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(
          find.text('Keine Updates für „nonexistent_pkg“ gefunden.'),
          findsOneWidget,
        );
        appState.cancelThroughputTimer();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Update lists keeps loading indicator and loading toast active until Updates tab finishes refreshing',
      (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({});

        final postUpdateListCompleter = Completer<String?>();
        final mockApi = _DelayedUpdateMockApiService(
          postUpdateAvailableCompleter: postUpdateListCompleter,
        );
        final appState = AppState.instance;
        await tester.runAsync(() => appState.initializationFuture);
        final router = model.Router(
          id: 'r1',
          ipAddress: '192.168.1.1',
          username: 'root',
          password: 'pw',
          useHttps: false,
        );
        appState.setSelectedRouterForTesting(router);
        appState.routerService?.updateRouterInMemory(router);
        appState.setAuthServiceForTesting(_PackageStubAuthService());
        appState.setApiServiceForTesting(mockApi);
        appState.setSshServiceForTesting(MockSshService());
        appState.setCapabilitiesForTesting(
          _completeCaps(PackageManagerEngine.opkg),
        );
        addTearDown(() {
          appState.cancelThroughputTimer();
          appState.setDashboardDataForTesting(null);
          appState.setIsDashboardLoadingForTesting(false);
          appState.setSelectedRouterForTesting(null);
          appState.routerService?.clearAllRoutersInMemory();
          appState.setCapabilitiesForTesting(null);
          appState.clientControllerForTesting?.resetState();
        });

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: LuciTheme.buildDarkTheme(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const MediaQuery(
                data: MediaQueryData(size: Size(360, 640)),
                child: PackageManagerScreen(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Start in Updates tab with zero updates before running Update lists...
        await tester.tap(find.text('Updates'));
        await tester.pumpAndSettle();
        expect(find.text('All packages are up to date.'), findsOneWidget);

        // Tap Update lists...; update command completes immediately while
        // post-update feed refresh stays pending on postUpdateListCompleter.
        await tester.tap(find.text('Update lists...'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final indeterminateSpinner = find.byWidgetPredicate(
          (w) => w is CircularProgressIndicator && w.value == null,
        );

        // Loading spinner & toast must STILL be active (not vanished early!).
        expect(indeterminateSpinner, findsOneWidget);
        expect(find.text('Updating package lists...'), findsOneWidget);
        expect(find.text('Package lists updated successfully.'), findsNothing);
        expect(find.byKey(const Key('pkg_upgrade_all_btn')), findsNothing);

        // Now resolve the feed reload returning a newer curl package.
        postUpdateListCompleter.complete('''
Package: curl
Version: 8.5
Description: Command line transfer tool
''');
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        // Button spinner stops and success toast appears in sync with the
        // already-refreshed Updates tab.
        expect(indeterminateSpinner, findsNothing);
        expect(
          find.text('Package lists updated successfully.'),
          findsOneWidget,
        );
        expect(find.text('Upgrade All (1)'), findsOneWidget);

        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Console Output starts collapsed mid-upgrade and scrolls smoothly when expanded',
      (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({});

        final firstPkgCompleter = Completer<String?>();
        final secondPkgCompleter = Completer<String?>();
        final mockApi = _PendingUpgradeMockApiService(
          completers: {'curl': firstPkgCompleter, 'htop': secondPkgCompleter},
        );
        final appState = AppState.instance;
        await tester.runAsync(() => appState.initializationFuture);
        final router = model.Router(
          id: 'r1',
          ipAddress: '192.168.1.1',
          username: 'root',
          password: 'pw',
          useHttps: false,
        );
        appState.setSelectedRouterForTesting(router);
        appState.routerService?.updateRouterInMemory(router);
        appState.setAuthServiceForTesting(_PackageStubAuthService());
        appState.setApiServiceForTesting(mockApi);
        appState.setSshServiceForTesting(MockSshService());
        appState.setCapabilitiesForTesting(
          _completeCaps(PackageManagerEngine.opkg),
        );
        addTearDown(() {
          appState.cancelThroughputTimer();
          appState.setDashboardDataForTesting(null);
          appState.setIsDashboardLoadingForTesting(false);
          appState.setSelectedRouterForTesting(null);
          appState.routerService?.clearAllRoutersInMemory();
          appState.setCapabilitiesForTesting(null);
          appState.clientControllerForTesting?.resetState();
        });

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: LuciTheme.buildLightTheme(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const MediaQuery(
                data: MediaQueryData(
                  size: Size(360, 640),
                  textScaler: TextScaler.linear(1.2),
                ),
                child: PackageManagerScreen(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Updates'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('pkg_upgrade_except_core_btn')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('confirm_bulk_noncore_upgrade_btn')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // While actively upgrading, Console Output is collapsed by default.
        expect(find.text('Upgrading 1 of 2: curl'), findsOneWidget);
        expect(
          find.byKey(const Key('pkg_upgrade_console_toggle')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('pkg_upgrade_console_scroll')),
          findsNothing,
        );

        // Finish curl with verbose multi-line output so console is scrollable.
        final verboseStdout = List<String>.generate(
          35,
          (idx) => 'line-$idx: Downloading and configuring chunk $idx',
        ).join('\n');
        firstPkgCompleter.complete(
          jsonEncode({
            'code': 0,
            'pkmcmd': 'opkg upgrade curl',
            'stdout': verboseStdout,
            'stderr': '',
          }),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Still collapsed mid-upgrade while htop is in flight.
        expect(find.text('Upgrading 2 of 2: htop'), findsOneWidget);
        expect(
          find.byKey(const Key('pkg_upgrade_console_scroll')),
          findsNothing,
        );

        // Expand console mid-upgrade and verify vertical scrollability.
        await tester.tap(find.byKey(const Key('pkg_upgrade_console_toggle')));
        await tester.pump();
        await tester.pump();

        final scrollFinder = find.byKey(
          const Key('pkg_upgrade_console_scroll'),
        );
        expect(scrollFinder, findsOneWidget);
        final scrollView = tester.widget<SingleChildScrollView>(scrollFinder);
        final ctrl = scrollView.controller!;
        expect(ctrl.position.maxScrollExtent, greaterThan(0));
        final bottomBeforeDrag = ctrl.offset;
        await tester.drag(scrollFinder, const Offset(0, 120));
        await tester.pump();
        expect(ctrl.offset, lessThan(bottomBeforeDrag));

        // Finish second package cleanly and close dialog.
        secondPkgCompleter.complete(
          jsonEncode({
            'code': 0,
            'pkmcmd': 'opkg upgrade htop',
            'stdout': 'OK: htop upgraded',
            'stderr': '',
          }),
        );
        await tester.pumpAndSettle();

        expect(find.text('All Upgrades Completed'), findsOneWidget);
        await tester.tap(find.byKey(const Key('pkg_upgrade_done_btn')));
        await tester.pumpAndSettle();
        appState.cancelThroughputTimer();
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('PackageController Helper Parsing & Profile Switch Resilience Tests', () {
    PackageController createController(
      IApiService api, {
      VoidCallback? clearOptionalUciCache,
      PackageManagerEngine engine = PackageManagerEngine.apk,
    }) {
      final routerService = RouterService()
        ..updateRouterInMemory(
          model.Router(
            id: 'r1',
            ipAddress: '192.168.1.1',
            username: 'root',
            password: 'pw',
            useHttps: false,
          ),
        );
      return PackageController(
        apiServiceRef: () => api,
        authServiceRef: () => _PackageStubAuthService(),
        routerServiceRef: () => routerService,
        capabilitiesRef: () => _completeCaps(engine),
        reviewerModeRef: () => false,
        refreshDashboard: () async {},
        redetectCapabilities: () async {},
        clearOptionalUciCache: clearOptionalUciCache,
      );
    }

    test(
      'execDirectCgi preamble warnings before trailing failure JSON are never misclassified as success',
      () async {
        final api = _CustomHelperOutputApiService(
          cgiResponse:
              'WARNING: opening /var/cache/apk: No such file or directory\n'
              '${jsonEncode({'code': 1, 'pkmcmd': 'apk add ddns-scripts', 'stdout': '', 'stderr': 'ERROR: unable to select packages: ddns-scripts (no such package)'})}',
        );
        var clearedUciCache = 0;
        final controller = createController(
          api,
          clearOptionalUciCache: () => clearedUciCache++,
        );

        final res = await controller.managePackageResult(
          packageName: 'ddns-scripts',
          action: 'install',
        );
        expect(res.isSuccess, isFalse);
        expect(res.errorCode, equals(1));
        expect(res.isMissingPackageIndex, isTrue);
        expect(res.errorMessage, contains('unable to select packages'));
        expect(clearedUciCache, equals(0));
      },
    );

    test(
      'execDirectCgi plain Usage or ERROR text fails instead of returning false success',
      () async {
        final api = _CustomHelperOutputApiService(
          cgiResponse:
              'Usage: /usr/libexec/package-manager-call {install|upgrade|remove} pkg',
        );
        final controller = createController(api);

        final res = await controller.managePackageResult(
          packageName: 'ddns-scripts',
          action: 'install',
        );
        expect(res.isSuccess, isFalse);
        expect(res.errorMessage, contains('Usage:'));
      },
    );

    test(
      'execDirectCgi helper not-found falls back to direct binary and clears optional UCI cache on success',
      () async {
        final api = _CustomHelperOutputApiService(
          cgiResponse: '/bin/sh: /usr/libexec/package-manager-call: not found',
          helperExecResponse: [
            0,
            {
              'code': 127,
              'stdout': '',
              'stderr': '/usr/libexec/package-manager-call: not found',
            },
          ],
          directExecResponse: [
            0,
            {
              'code': 0,
              'stdout': '(1/1) Installing ddns-scripts',
              'stderr': '',
            },
          ],
        );
        var clearedUciCache = 0;
        final controller = createController(
          api,
          clearOptionalUciCache: () => clearedUciCache++,
        );

        final res = await controller.managePackageResult(
          packageName: 'ddns-scripts',
          action: 'install',
        );
        expect(res.isSuccess, isTrue);
        expect(api.directCommandCalls, equals(['apk']));
        expect(clearedUciCache, equals(1));
      },
    );
  });

  group('APK vs OPKG Accuracy & Edge Cases', () {
    test(
      'parseApkNameAndVersion accurately splits NVR tokens with digits in name',
      () {
        expect(
          PackageManagerOverview.parseApkNameAndVersion(
            'kmod-6lowpan-6.12.112-r1',
          ),
          equals((name: 'kmod-6lowpan', version: '6.12.112-r1')),
        );
        expect(
          PackageManagerOverview.parseApkNameAndVersion('464xlat-13'),
          equals((name: '464xlat', version: '13')),
        );
        expect(
          PackageManagerOverview.parseApkNameAndVersion('kmod-6to4-29'),
          equals((name: 'kmod-6to4', version: '29')),
        );
        expect(
          PackageManagerOverview.parseApkNameAndVersion('adguardhome-1.0.0-r1'),
          equals((name: 'adguardhome', version: '1.0.0-r1')),
        );
      },
    );

    test(
      'fromDashboardData parses apk list arch cleanly and handles duplicate [installed] + [upgradable] entries in any order',
      () {
        final overviewInstalledFirst =
            PackageManagerOverview.fromDashboardData({
              'packageManager': 'apk',
              'installedPackages': '''
kmod-6lowpan-6.12.112-r1 x86_64 {base} (GPL-2.0-only) [installed]
464xlat-13 x86_64 {base} (GPL-2.0-only) [installed]
adguardhome-0.107.55-r1 x86_64 {packages} (GPL-3.0-only) [installed]
''',
              'availablePackages': '''
adguardhome-0.107.55-r1 x86_64 {packages} (GPL-3.0-only) [installed]
adguardhome-0.107.56-r1 x86_64 {packages} (GPL-3.0-only) [upgradable from: adguardhome-0.107.55-r1]
kmod-6lowpan-6.12.112-r1 x86_64 {base} (GPL-2.0-only) [installed]
464xlat-13 x86_64 {base} (GPL-2.0-only) [installed]
''',
            });

        expect(
          overviewInstalledFirst.activeManager,
          equals(PackageManagerType.apk),
        );
        final agh1 = overviewInstalledFirst.installedPackages.firstWhere(
          (p) => p.name == 'adguardhome',
        );
        expect(agh1.version, equals('0.107.55-r1'));
        expect(agh1.architecture, equals('x86_64'));
        expect(agh1.hasUpdate, isTrue);
        expect(agh1.newVersion, equals('0.107.56-r1'));

        final kmod = overviewInstalledFirst.installedPackages.firstWhere(
          (p) => p.name == 'kmod-6lowpan',
        );
        expect(kmod.version, equals('6.12.112-r1'));
        expect(kmod.architecture, equals('x86_64'));

        final overviewUpgradableFirst =
            PackageManagerOverview.fromDashboardData({
              'packageManager': 'apk',
              'installedPackages': '''
adguardhome-0.107.55-r1 x86_64 {packages} (GPL-3.0-only) [installed]
''',
              'availablePackages': '''
adguardhome-0.107.56-r1 x86_64 {packages} (GPL-3.0-only) [upgradable from: adguardhome-0.107.55-r1]
adguardhome-0.107.55-r1 x86_64 {packages} (GPL-3.0-only) [installed]
''',
            });
        final agh2 = overviewUpgradableFirst.installedPackages.firstWhere(
          (p) => p.name == 'adguardhome',
        );
        expect(agh2.hasUpdate, isTrue);
        expect(agh2.newVersion, equals('0.107.56-r1'));
      },
    );

    test(
      'OPKG feeds containing apk-mbedtls do not flip activeManager to apk',
      () {
        final overview = PackageManagerOverview.fromDashboardData({
          'packageManager': 'opkg',
          'installedPackages': '''
base-files - 1562-r24106
''',
          'availablePackages': '''
apk-mbedtls - 3.0.0_pre20241008-r1 - Alpine Package Keeper
apk-openssl - 3.0.0_pre20241008-r1 - Alpine Package Keeper
curl - 8.10.1-r1 - Client URL tool
''',
        });

        expect(overview.activeManager, equals(PackageManagerType.opkg));
        expect(
          overview.availablePackages.any((p) => p.name == 'apk-mbedtls'),
          isTrue,
        );
      },
    );

    test(
      'CLI aria2 installed does not falsely mark luci-app-aria2 as installed',
      () {
        final overview = PackageManagerOverview.fromDashboardData({
          'packageManager': 'opkg',
          'installedPackages': '''
aria2 - 1.37.0-1
adguardhome - 0.107.55-1
''',
          'availablePackages': '''
luci-app-aria2 - git-24.001 - LuCI support for aria2
luci-app-adguardhome - 1.8-1 - LuCI support for AdGuard Home
''',
        });

        final aria2App = overview.discoveredLuciApps.firstWhere(
          (a) => a.packageName == 'luci-app-aria2',
        );
        final aghApp = overview.discoveredLuciApps.firstWhere(
          (a) => a.packageName == 'luci-app-adguardhome',
        );
        expect(aria2App.isInstalled, isFalse);
        expect(aghApp.isInstalled, isFalse);
      },
    );
  });
}

class _CustomHelperOutputApiService extends MockApiService {
  final String? cgiResponse;
  final dynamic helperExecResponse;
  final dynamic directExecResponse;
  final List<String> directCommandCalls = [];

  _CustomHelperOutputApiService({
    required this.cgiResponse,
    this.helperExecResponse,
    this.directExecResponse,
  });

  @override
  Future<String?> execDirectCgi(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String command,
    List<String>? params,
    int stderr = 0,
  }) async {
    return cgiResponse;
  }

  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
    if (object == 'file' && method == 'exec') {
      final cmd = params?['command']?.toString() ?? '';
      if (cmd == '/usr/libexec/package-manager-call' &&
          helperExecResponse != null) {
        return helperExecResponse;
      }
      directCommandCalls.add(cmd);
      if (directExecResponse != null) {
        return directExecResponse;
      }
    }
    return [0, <String, dynamic>{}];
  }
}

class _PackageStubAuthService implements IAuthService {
  @override
  String? get sysauth => 'mock_auth_token';

  @override
  bool get useHttps => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

RouterCapabilities _completeCaps(PackageManagerEngine engine) {
  return RouterCapabilities(
    routerId: 'r1',
    ubusObjects: const {'uci', 'system', 'file', 'luci', 'iwinfo'},
    ubusMethods: const {
      'uci': ['get', 'set'],
      'system': ['info'],
      'file': ['exec', 'read'],
      'luci': ['getMountPoints'],
      'iwinfo': ['info', 'scan'],
    },
    packageEngine: engine,
    firewallBackend: FirewallBackend.fw4,
    networkModel: NetworkModel.dsa,
    releaseVersion: 'OpenWrt 25.12.6',
    boardName: 'test-board',
    probedAt: DateTime.now(),
  );
}

class _BatchMockApiService extends MockApiService {
  final PackageManagerEngine engine;
  final Map<String, String> failingErrors;
  final void Function(String pkg)? onPackageUpgrade;
  final List<String> upgradedPackageCalls = [];

  _BatchMockApiService({
    required this.engine,
    this.failingErrors = const {},
    this.onPackageUpgrade,
  });

  String get _installedPayload {
    final luciVer =
        upgradedPackageCalls.contains('luci-base') &&
            !failingErrors.containsKey('luci-base')
        ? '24.2'
        : '24.1';
    final curlVer =
        upgradedPackageCalls.contains('curl') &&
            !failingErrors.containsKey('curl')
        ? '8.5'
        : '8.4';
    final htopVer =
        upgradedPackageCalls.contains('htop') &&
            !failingErrors.containsKey('htop')
        ? '3.3'
        : '3.2';

    if (engine == PackageManagerEngine.apk) {
      return jsonEncode([
        {
          'name': 'luci-base',
          'version': luciVer,
          'description': 'LuCI base core framework',
          'status': ['installed'],
        },
        {
          'name': 'curl',
          'version': curlVer,
          'description': 'Command line transfer tool',
          'status': ['installed'],
        },
        {
          'name': 'htop',
          'version': htopVer,
          'description': 'Interactive process viewer',
          'status': ['installed'],
        },
      ]);
    }
    return '''
Package: luci-base
Version: $luciVer
Status: install ok installed
Description: LuCI base core framework

Package: curl
Version: $curlVer
Status: install ok installed
Description: Command line transfer tool

Package: htop
Version: $htopVer
Status: install ok installed
Description: Interactive process viewer
''';
  }

  String get _availablePayload {
    if (engine == PackageManagerEngine.apk) {
      return jsonEncode([
        {
          'name': 'luci-base',
          'version': '24.2',
          'description': 'LuCI base core framework',
        },
        {
          'name': 'curl',
          'version': '8.5',
          'description': 'Command line transfer tool',
        },
        {
          'name': 'htop',
          'version': '3.3',
          'description': 'Interactive process viewer',
        },
      ]);
    }
    return '''
Package: luci-base
Version: 24.2
Description: LuCI base core framework

Package: curl
Version: 8.5
Description: Command line transfer tool

Package: htop
Version: 3.3
Description: Interactive process viewer
''';
  }

  @override
  Future<String?> execDirectCgi(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String command,
    List<String>? params,
    int stderr = 0,
  }) async {
    if (command == '/usr/libexec/package-manager-call') {
      final args = params ?? const <String>[];
      if (args.contains('list-installed')) return _installedPayload;
      if (args.contains('list-available')) return _availablePayload;
      if (args.isNotEmpty && args.first == 'upgrade' && args.length > 1) {
        final pkg = args[1];
        upgradedPackageCalls.add(pkg);
        onPackageUpgrade?.call(pkg);
        final err = failingErrors[pkg];
        final bin = engine == PackageManagerEngine.apk ? 'apk' : 'opkg';
        if (err != null) {
          return jsonEncode({
            'code': 1,
            'pkmcmd': '$bin upgrade $pkg',
            'stdout': 'Upgrading $pkg...',
            'stderr': err,
          });
        }
        return jsonEncode({
          'code': 0,
          'pkmcmd': '$bin upgrade $pkg',
          'stdout': 'Upgrading $pkg...\nOK: $pkg upgraded cleanly',
          'stderr': '',
        });
      }
    }
    return super.execDirectCgi(
      ipAddress,
      sysauth,
      useHttps,
      command: command,
      params: params,
      stderr: stderr,
    );
  }

  @override
  Future<dynamic> call(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String object,
    required String method,
    Map<String, dynamic>? params,
  }) async {
    if (object == 'luci' && method == 'getMountPoints') {
      return [
        0,
        {
          'result': [
            {'mount': '/overlay', 'free': 42 * 1024 * 1024},
          ],
        },
      ];
    }
    if (object == 'system' && method == 'info') {
      return [
        0,
        {
          'root': {'avail': 42 * 1024},
          'memory': {'total': 512 * 1024 * 1024, 'free': 256 * 1024 * 1024},
        },
      ];
    }
    if (object == 'session' && method == 'access') {
      return [
        0,
        {
          'ubus': {
            'uci': ['get', 'set'],
            'system': ['info', 'board'],
            'file': ['exec', 'read', 'stat'],
            'luci': ['getMountPoints'],
            'iwinfo': ['info', 'scan'],
          },
          'uci': {
            '*': ['read', 'write'],
          },
          'file': {
            '*': ['read', 'write', 'exec'],
          },
        },
      ];
    }
    if (object == 'file' && method == 'stat') {
      final path = params?['path']?.toString() ?? '';
      if (path == '/etc/apk' && engine == PackageManagerEngine.apk) {
        return [
          0,
          {'type': 'directory'},
        ];
      }
      if (path == '/etc/board.json') {
        return [
          0,
          {'type': 'file'},
        ];
      }
      return [4];
    }
    if (object == 'file' && method == 'exec') {
      if (params?['command'] == '/usr/libexec/package-manager-call') {
        final rawParams = (params?['params'] as List?)
            ?.map((e) => e.toString())
            .toList();
        final out = await execDirectCgi(
          ipAddress,
          sysauth,
          useHttps,
          command: '/usr/libexec/package-manager-call',
          params: rawParams,
          stderr: 1,
        );
        return [
          0,
          {'code': 0, 'stdout': out ?? '', 'stderr': ''},
        ];
      }
      return [
        0,
        {'code': 0, 'stdout': '', 'stderr': ''},
      ];
    }
    if (object == 'system' && method == 'board') {
      return [
        0,
        {
          'hostname': 'OpenWrt-Test',
          'board_name': 'test-board',
          'release': {'version': '25.12.6', 'description': 'OpenWrt 25.12.6'},
        },
      ];
    }
    if (object == 'luci-rpc' && method == 'getBoardJSON') {
      return [
        0,
        {
          'model': {'name': 'Test Router'},
          'network': {'lan': {}, 'wan': {}},
        },
      ];
    }
    return [0, <String, dynamic>{}];
  }
}

class _DelayedUpdateMockApiService extends _BatchMockApiService {
  final Completer<String?> postUpdateAvailableCompleter;
  bool _updateExecuted = false;

  _DelayedUpdateMockApiService({required this.postUpdateAvailableCompleter})
    : super(engine: PackageManagerEngine.opkg);

  @override
  Future<String?> execDirectCgi(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String command,
    List<String>? params,
    int stderr = 0,
  }) async {
    if (command == '/usr/libexec/package-manager-call') {
      final args = params ?? const <String>[];
      if (args.contains('update')) {
        _updateExecuted = true;
        return jsonEncode({
          'code': 0,
          'pkmcmd': 'opkg update',
          'stdout': 'Updated list of available packages.',
          'stderr': '',
        });
      }
      if (args.contains('list-available')) {
        if (!_updateExecuted) {
          // Before Update lists, available feed has same version (no updates).
          return '''
Package: curl
Version: 8.4
Description: Command line transfer tool
''';
        }
        return postUpdateAvailableCompleter.future;
      }
    }
    return super.execDirectCgi(
      ipAddress,
      sysauth,
      useHttps,
      command: command,
      params: params,
      stderr: stderr,
    );
  }
}

class _PendingUpgradeMockApiService extends _BatchMockApiService {
  final Map<String, Completer<String?>> completers;

  _PendingUpgradeMockApiService({required this.completers})
    : super(engine: PackageManagerEngine.opkg);

  @override
  Future<String?> execDirectCgi(
    String ipAddress,
    String sysauth,
    bool useHttps, {
    required String command,
    List<String>? params,
    int stderr = 0,
  }) async {
    if (command == '/usr/libexec/package-manager-call') {
      final args = params ?? const <String>[];
      if (args.isNotEmpty && args.first == 'upgrade' && args.length > 1) {
        final pkg = args[1];
        upgradedPackageCalls.add(pkg);
        final c = completers[pkg];
        if (c != null) {
          return c.future;
        }
      }
    }
    return super.execDirectCgi(
      ipAddress,
      sysauth,
      useHttps,
      command: command,
      params: params,
      stderr: stderr,
    );
  }
}
