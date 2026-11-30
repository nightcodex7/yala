// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yet_another_luci_app/models/client_speed_limit.dart';
import 'package:yet_another_luci_app/models/router_capabilities.dart';
import 'package:yet_another_luci_app/services/api_service.dart';
import 'package:yet_another_luci_app/services/client_speed_limit_translator.dart';

class _ScriptedHttpAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _ScriptedHttpAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _rpcResult(dynamic result) {
  return ResponseBody.fromString(
    jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': result}),
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

void main() {
  group('ClientSpeedLimit conversion and formatting tests', () {
    test('10 Mbps download and 2 Mbps upload conversion accuracy', () {
      final limit = ClientSpeedLimit(
        targetMac: 'AA:BB:CC:DD:EE:FF',
        ipAddress: '192.168.1.150',
        downloadValue: 10,
        downloadUnit: 'Mbps',
        uploadValue: 2,
        uploadUnit: 'Mbps',
        enabled: true,
        updatedAt: DateTime(2026, 11, 3),
      );

      // Bits per second
      expect(limit.downloadBitsPerSecond, 10000000.0);
      expect(limit.uploadBitsPerSecond, 2000000.0);

      // Bytes per second (netfilter tokens)
      expect(limit.downloadBytesPerSecond, 1250000.0);
      expect(limit.uploadBytesPerSecond, 250000.0);
      expect(limit.downloadBytesPerSecondInt, 1250000);
      expect(limit.uploadBytesPerSecondInt, 250000);

      // Formatted speeds
      expect(limit.formattedDownloadSpeed, contains('10'));
      expect(limit.formattedDownloadSpeed, contains('Mbps'));
      expect(limit.formattedUploadSpeed, contains('2'));
      expect(limit.formattedUploadSpeed, contains('Mbps'));
      expect(limit.isEffectivelyRestricted, isTrue);
    });

    test('512 Kbps upload conversion accuracy', () {
      final limit = ClientSpeedLimit(
        targetMac: 'AA:BB:CC:DD:EE:FF',
        ipAddress: '192.168.1.150',
        downloadValue: 1,
        downloadUnit: 'Mbps',
        uploadValue: 512,
        uploadUnit: 'Kbps',
        enabled: true,
        updatedAt: DateTime(2026, 11, 3),
      );

      // 512 Kbps = 512,000 bits/sec
      expect(limit.uploadBitsPerSecond, 512000.0);
      // 512,000 / 8 = 64,000 bytes/sec
      expect(limit.uploadBytesPerSecond, 64000.0);
      expect(limit.uploadBytesPerSecondInt, 64000);
      expect(limit.formattedUploadSpeed, contains('512'));
      expect(limit.formattedUploadSpeed, contains('Kbps'));
    });

    test('Disabled or zero rate limit is not effectively restricted', () {
      final limit = ClientSpeedLimit.unrestricted(
        targetMac: 'AA:BB:CC:DD:EE:FF',
        ipAddress: '192.168.1.150',
      );
      expect(limit.isEffectivelyRestricted, isFalse);
      expect(limit.compactSummary, 'Unrestricted');
      expect(limit.formattedDownloadSpeed, 'Unlimited');
      expect(limit.formattedUploadSpeed, 'Unlimited');
    });

    test('JSON serialization round-trip', () {
      final original = ClientSpeedLimit(
        targetMac: 'AA:BB:CC:DD:EE:FF',
        ipAddress: '192.168.1.150',
        ipv6Addresses: const ['2400:1234::1'],
        downloadValue: 15,
        downloadUnit: 'Mbps',
        uploadValue: 5,
        uploadUnit: 'Mbps',
        enabled: true,
        hostname: 'Work-MacBook',
        updatedAt: DateTime(2026, 11, 3, 12, 0, 0),
      );

      final json = original.toJson();
      final reconstituted = ClientSpeedLimit.fromJson(json);

      expect(reconstituted, equals(original));
      expect(reconstituted.hostname, 'Work-MacBook');
      expect(reconstituted.ipv6Addresses, const ['2400:1234::1']);
    });
  });

  group('ClientSpeedLimitTranslator tests', () {
    test('generateQosScript creates valid tc HTB and nftables netdev rules', () {
      final limits = [
        ClientSpeedLimit(
          targetMac: 'AA:BB:CC:DD:EE:FF',
          ipAddress: '192.168.1.150',
          ipv6Addresses: const ['2400:abcd::50'],
          downloadValue: 10,
          downloadUnit: 'Mbps',
          uploadValue: 2,
          uploadUnit: 'Mbps',
          enabled: true,
          hostname: 'GuestPhone',
          updatedAt: DateTime(2026, 11, 3),
        ),
      ];

      final script = ClientSpeedLimitTranslator.generateQosScript(limits);

      expect(script, contains('#!/bin/sh'));
      expect(script, contains('stop_qos() {'));
      expect(script, contains('apply_qos() {'));
      expect(script, contains('TC_BIN='));
      expect(
        script,
        contains(
          'if [ -n "\$TC_BIN" ] && ! "\$TC_BIN" -V >/dev/null 2>&1; then TC_BIN=""; fi',
        ),
      );
      expect(script, contains('NFT_BIN='));
      expect(script, contains('BRIDGES='));
      expect(script, contains('YALA_QOS_ERR:TC_MISSING'));
      expect(script, contains('YALA_QOS_ERR:TC_APPLY_FAILED'));
      expect(
        script,
        contains(
          'for m in sch_htb cls_u32 sch_fq_codel; do modprobe "\$m" 2>/dev/null || true; done',
        ),
      );
      expect(script, contains('ROOT_RATE="10000mbit"'));
      expect(script, contains('ROOT_RATE="1000mbit"'));
      expect(
        script,
        contains(
          '"\$TC_BIN" qdisc add dev "\$dev" root handle 1: htb default 10',
        ),
      );
      expect(
        script,
        contains(
          '"\$TC_BIN" class add dev "\$dev" parent 1: classid 1:1 htb rate "\$ROOT_RATE"',
        ),
      );
      expect(
        script,
        contains(
          '"\$TC_BIN" class add dev "\$dev" parent 1:1 classid 1:10 htb rate "\$ROOT_RATE" ceil "\$ROOT_RATE"',
        ),
      );
      // 10 Mbps = 10000 kbit
      expect(
        script,
        contains(
          '"\$TC_BIN" class add dev "\$dev" parent 1:1 classid 1:100 htb rate 10000kbit ceil 10000kbit',
        ),
      );
      expect(script, contains('fq_codel'));
      expect(
        script,
        contains(
          '"\$TC_BIN" filter add dev "\$dev" parent 1:0 prio 1 protocol ip u32 match ip dst 192.168.1.150 flowid 1:100',
        ),
      );
      // 2 Mbps = 250 kbytes/s with non-zero burst (33 kbytes)
      expect(script, contains('"\$NFT_BIN" add table netdev yala_qos'));
      expect(script, contains('priority filter - 10'));
      // Single-point port hook: only falls back to $dev if BR_PORTS is empty
      expect(
        script,
        contains(
          'if [ -n "\$BR_PORTS" ]; then PORTS="\$BR_PORTS"; else PORTS="\$dev"; fi',
        ),
      );
      expect(
        script,
        contains(
          '"\$NFT_BIN" add rule netdev yala_qos "\${p}_upload" ether saddr aa:bb:cc:dd:ee:ff limit rate over 250 kbytes/second burst 33 kbytes drop',
        ),
      );
      expect(
        script,
        contains(
          '"\$NFT_BIN" add rule netdev yala_qos "\${p}_upload" ip saddr 192.168.1.150 limit rate over 250 kbytes/second burst 33 kbytes drop',
        ),
      );
      // IPv6 rules
      expect(
        script,
        contains(
          '"\$TC_BIN" filter add dev "\$dev" parent 1:0 prio 1 protocol ipv6 u32 match ip6 dst "\$v6" flowid 1:100',
        ),
      );
      expect(
        script,
        contains(
          '"\$NFT_BIN" add rule netdev yala_qos "\${p}_upload" ip6 saddr "\$v6" limit rate over 250 kbytes/second burst 33 kbytes drop',
        ),
      );
      // tc policer fallback for non-nft systems
      expect(script, contains('police rate 2000kbit burst 64k drop'));
    });

    test(
      'generateQosScript adds quantum 1514 for low download rates (< 200 kbit/s)',
      () {
        final limits = [
          ClientSpeedLimit(
            targetMac: 'AA:BB:CC:DD:EE:FF',
            ipAddress: '192.168.1.150',
            downloadValue: 128,
            downloadUnit: 'Kbps',
            uploadValue: 0,
            uploadUnit: 'Mbps',
            enabled: true,
            updatedAt: DateTime(2026, 11, 3),
          ),
        ];

        final script = ClientSpeedLimitTranslator.generateQosScript(limits);
        expect(script, contains('NEED_DOWNLOAD_TC=1'));
        expect(
          script,
          contains(
            '"\$TC_BIN" class add dev "\$dev" parent 1:1 classid 1:100 htb rate 128kbit ceil 128kbit quantum 1514',
          ),
        );
      },
    );

    test(
      'generateQosScript does not require tc when only upload limit exists',
      () {
        final limits = [
          ClientSpeedLimit(
            targetMac: 'AA:BB:CC:DD:EE:FF',
            ipAddress: '192.168.1.150',
            downloadValue: 0,
            downloadUnit: 'Mbps',
            uploadValue: 5,
            uploadUnit: 'Mbps',
            enabled: true,
            updatedAt: DateTime(2026, 11, 3),
          ),
        ];

        final script = ClientSpeedLimitTranslator.generateQosScript(limits);
        expect(script, contains('NEED_DOWNLOAD_TC=0'));
        expect(
          script,
          contains('limit rate over 625 kbytes/second burst 63 kbytes drop'),
        );
      },
    );

    test('generateQosScript handles empty limits safely', () {
      final script = ClientSpeedLimitTranslator.generateQosScript([]);
      expect(script, contains('apply_qos() {'));
      expect(script, contains('stop_qos'));
      expect(script, contains('return 0'));
      expect(script, isNot(contains('ROOT_RATE="1000mbit"')));
    });

    test(
      'generateInitServiceScript creates valid OpenWrt rc.common init script',
      () {
        final initScript =
            ClientSpeedLimitTranslator.generateInitServiceScript();
        expect(initScript, contains('#!/bin/sh /etc/rc.common'));
        expect(initScript, contains('START=99'));
        expect(initScript, contains('USE_PROCD=0'));
        expect(initScript, contains('/usr/sbin/yala-qos apply'));
        expect(initScript, contains('/usr/sbin/yala-qos stop'));
      },
    );

    test('generateNftablesSnippet creates valid forward chain with drop rules', () {
      final limits = [
        ClientSpeedLimit(
          targetMac: 'AA:BB:CC:DD:EE:FF',
          ipAddress: '192.168.1.150',
          ipv6Addresses: const ['2400:abcd::50'],
          downloadValue: 10,
          downloadUnit: 'Mbps',
          uploadValue: 2,
          uploadUnit: 'Mbps',
          enabled: true,
          hostname: 'GuestPhone',
          updatedAt: DateTime(2026, 11, 3),
        ),
      ];

      final snippet = ClientSpeedLimitTranslator.generateNftablesSnippet(
        limits,
      );

      expect(snippet, contains('chain yala_qos_forward {'));
      expect(
        snippet,
        contains('type filter hook forward priority -1; policy accept;'),
      );
      // 10 Mbps = 1,250,000 bytes/second
      expect(
        snippet,
        contains('ip daddr 192.168.1.150 limit rate over 1250000 bytes/second'),
      );
      // 2 Mbps = 250,000 bytes/second
      expect(
        snippet,
        contains(
          'ip saddr 192.168.1.150 oifname != "br-lan" limit rate over 250000 bytes/second',
        ),
      );
      // IPv6 drop rules
      expect(
        snippet,
        contains(
          'ip6 daddr 2400:abcd::50 limit rate over 1250000 bytes/second',
        ),
      );
      expect(
        snippet,
        contains(
          'ip6 saddr 2400:abcd::50 oifname != "br-lan" limit rate over 250000 bytes/second',
        ),
      );
    });

    test('generateNftablesSnippet handles empty or disabled limits safely', () {
      final snippet = ClientSpeedLimitTranslator.generateNftablesSnippet([]);
      expect(snippet, contains('chain yala_qos_forward {'));
      expect(snippet, contains('policy accept;'));
      expect(snippet, contains('# No clients currently restricted'));
      expect(snippet, isNot(contains('drop')));
    });

    test('generateIptablesScript creates valid hashlimit rules for fw3', () {
      final limits = [
        ClientSpeedLimit(
          targetMac: 'AA:BB:CC:DD:EE:FF',
          ipAddress: '192.168.1.150',
          downloadValue: 10,
          downloadUnit: 'Mbps',
          uploadValue: 1,
          uploadUnit: 'Mbps',
          enabled: true,
          updatedAt: DateTime(2026, 11, 3),
        ),
      ];

      final script = ClientSpeedLimitTranslator.generateIptablesScript(limits);
      expect(script, contains('iptables -N YALA_QOS_FWD'));
      expect(script, contains('--hashlimit-above 10000kb/s'));
      expect(script, contains('--hashlimit-above 1000kb/s'));
      expect(script, contains('-o ! br-lan'));
    });
  });

  group('BandwidthThrottlingPrerequisites tests', () {
    test('allCapable preset satisfies download, upload, and no offloading', () {
      const prereqs = BandwidthThrottlingPrerequisites.allCapable();
      expect(prereqs.isDownloadCapable, isTrue);
      expect(prereqs.isUploadCapable, isTrue);
      expect(prereqs.hasAnyFlowOffloading, isFalse);
      expect(prereqs.hasMissingRequiredPackages, isFalse);
      expect(
        prereqs.missingPackagesForLimit(needsDownload: true, needsUpload: true),
        isFalse,
      );
    });

    test('failed preset suppresses package and offloading warnings', () {
      const prereqs = BandwidthThrottlingPrerequisites.failed();
      expect(prereqs.probeFailed, isTrue);
      expect(prereqs.hasMissingRequiredPackages, isFalse);
      expect(prereqs.hasAnyFlowOffloading, isFalse);
      expect(
        prereqs.missingPackagesForLimit(needsDownload: true, needsUpload: true),
        isFalse,
      );
    });

    test(
      'upload-only on nft-capable router without tc does not require tc',
      () {
        const prereqs = BandwidthThrottlingPrerequisites(
          tcAvailable: false,
          schedModulesAvailable: false,
          nftAvailable: true,
          actPoliceAvailable: false,
          softwareFlowOffloading: true,
          hardwareFlowOffloading: true,
        );

        expect(prereqs.isDownloadCapable, isFalse);
        expect(prereqs.isUploadCapable, isTrue);
        expect(prereqs.hasMissingRequiredPackages, isTrue);
        expect(prereqs.primaryPackageToInstall, 'tc-tiny');
        expect(prereqs.hasAnyFlowOffloading, isTrue);
        expect(
          prereqs.missingPackagesForLimit(
            needsDownload: true,
            needsUpload: false,
          ),
          isTrue,
        );
        expect(
          prereqs.missingPackagesForLimit(
            needsDownload: false,
            needsUpload: true,
          ),
          isFalse,
        );
      },
    );

    test(
      'primaryPackageToInstall picks kmod-sched-core or act-police when tc exists',
      () {
        const missingSched = BandwidthThrottlingPrerequisites(
          tcAvailable: true,
          schedModulesAvailable: false,
          nftAvailable: true,
          actPoliceAvailable: false,
          softwareFlowOffloading: false,
          hardwareFlowOffloading: false,
        );
        expect(missingSched.primaryPackageToInstall, 'kmod-sched-core');
        expect(missingSched.estimatedSizeLabel, '~250 KB');

        const missingPoliceOnly = BandwidthThrottlingPrerequisites(
          tcAvailable: true,
          schedModulesAvailable: true,
          nftAvailable: false,
          actPoliceAvailable: false,
          softwareFlowOffloading: false,
          hardwareFlowOffloading: false,
        );
        expect(
          missingPoliceOnly.primaryPackageToInstall,
          'kmod-sched-act-police',
        );
        expect(
          missingPoliceOnly.missingPackagesForLimit(
            needsDownload: true,
            needsUpload: false,
          ),
          isFalse,
        );
        expect(
          missingPoliceOnly.missingPackagesForLimit(
            needsDownload: false,
            needsUpload: true,
          ),
          isTrue,
        );
      },
    );
  });

  group('RealApiService throttling RPC & fallback tests', () {
    test(
      'checkBandwidthThrottlingPrerequisites falls back to stock LuCI file.list/file.stat when /bin/sh returns [6] and ignores BusyBox tc stub',
      () async {
        final api = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              final body =
                  jsonDecode(options.data as String) as Map<String, dynamic>;
              final params = body['params'] as List<dynamic>;
              final obj = params[1] as String;
              final method = params[2] as String;
              final arg = params[3] as Map<String, dynamic>;

              if (obj == 'file' && method == 'exec') {
                final cmd = arg['command']?.toString() ?? '';
                if (cmd == '/bin/sh') {
                  return _rpcResult([6]); // stock ACL denies /bin/sh
                }
                if (cmd == '/usr/libexec/package-manager-call') {
                  return _rpcResult([
                    0,
                    {'code': 0, 'stdout': ''},
                  ]);
                }
              }
              if (obj == 'file' && method == 'list') {
                final path = arg['path']?.toString();
                if (path == '/sbin') {
                  return _rpcResult([
                    0,
                    {
                      'entries': [
                        {'name': 'tc', 'type': 'file'},
                      ],
                    },
                  ]);
                }
                if (path == '/usr/sbin') {
                  return _rpcResult([
                    0,
                    {
                      'entries': [
                        {'name': 'nft', 'type': 'file'},
                      ],
                    },
                  ]);
                }
                if (path == '/sys/module' || path == '/lib/modules/6.12.112') {
                  return _rpcResult([
                    0,
                    {'entries': const <dynamic>[]},
                  ]);
                }
              }
              if (obj == 'file' && method == 'stat') {
                final path = arg['path']?.toString();
                if (path == '/sbin/tc') {
                  // BusyBox alternative stub left after tc-tiny removal
                  return _rpcResult([
                    0,
                    {'path': '/bin/busybox', 'type': 'file'},
                  ]);
                }
                return _rpcResult([4]);
              }
              if (obj == 'system' && method == 'board') {
                return _rpcResult([
                  0,
                  {'kernel': '6.12.112'},
                ]);
              }
              if (obj == 'uci' &&
                  method == 'get' &&
                  arg['config'] == 'firewall') {
                return _rpcResult([
                  0,
                  {
                    'values': {
                      'cfg01': {
                        '.type': 'defaults',
                        'flow_offloading': '1',
                        'flow_offloading_hw': '1',
                      },
                    },
                  },
                ]);
              }
              return _rpcResult([4]);
            });
            return dio;
          },
        );

        final prereqs = await api.checkBandwidthThrottlingPrerequisites(
          '10.0.0.100',
          'sid',
          false,
        );
        expect(prereqs.probeFailed, isFalse);
        expect(prereqs.tcAvailable, isFalse);
        expect(prereqs.schedModulesAvailable, isFalse);
        expect(prereqs.nftAvailable, isTrue);
        expect(prereqs.softwareFlowOffloading, isTrue);
        expect(prereqs.hardwareFlowOffloading, isTrue);
      },
    );

    test(
      'applyClientSpeedLimitsDetailed proceeds to /bin/sh heredoc when file.write returns [6] and returns permissionDenied only when /bin/sh is also denied',
      () async {
        bool allowSh = true;
        final api = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              final body =
                  jsonDecode(options.data as String) as Map<String, dynamic>;
              final params = body['params'] as List<dynamic>;
              final obj = params[1] as String;
              final method = params[2] as String;

              if (obj == 'file' && method == 'write') {
                // Standard Yala rpcd ACL denies file.write on /usr/sbin/*
                return _rpcResult([6]);
              }
              if (obj == 'file' && method == 'exec') {
                if (!allowSh) return _rpcResult([6]);
                return _rpcResult([
                  0,
                  {'code': 0, 'stdout': '', 'stderr': ''},
                ]);
              }
              return _rpcResult([0]);
            });
            return dio;
          },
        );

        final limit = ClientSpeedLimit(
          targetMac: 'AA:BB:CC:DD:EE:FF',
          ipAddress: '192.168.1.50',
          downloadValue: 10,
          downloadUnit: 'Mbps',
          uploadValue: 2,
          uploadUnit: 'Mbps',
          enabled: true,
          updatedAt: DateTime(2026, 11, 28),
        );

        // When /bin/sh is permitted (fullAclJson), file.write [6] falls through and succeeds
        final okRes = await api.applyClientSpeedLimitsDetailed(
          '10.0.0.100',
          'sid',
          false,
          limits: [limit],
          capabilities: RouterCapabilities.mock(),
        );
        expect(okRes.isSuccess, isTrue);

        // When both file.write and /bin/sh return [6] (stock ACLs), returns permissionDenied
        allowSh = false;
        final deniedRes = await api.applyClientSpeedLimitsDetailed(
          '10.0.0.100',
          'sid',
          false,
          limits: [limit],
          capabilities: RouterCapabilities.mock(),
        );
        expect(deniedRes.isSuccess, isFalse);
        expect(deniedRes.isPermissionDenied, isTrue);
      },
    );

    test(
      'probeFlowOffloadingRuntime parses PPE/WED/flowtable shell probe and falls back cleanly on stock ACLs',
      () async {
        bool allowSh = true;
        int ppeStatCode = 4;

        final api = RealApiService(
          httpClientFactory: (useHttps, host) {
            final dio = Dio();
            dio.httpClientAdapter = _ScriptedHttpAdapter((options) async {
              final body =
                  jsonDecode(options.data as String) as Map<String, dynamic>;
              final params = body['params'] as List<dynamic>;
              final obj = params[1] as String;
              final method = params[2] as String;
              final arg = params[3] as Map<String, dynamic>;

              if (obj == 'luci' && method == 'getFeatures') {
                return _rpcResult([
                  0,
                  {'offloading': true, 'firewall4': true},
                ]);
              }
              if (obj == 'file' && method == 'exec') {
                if (!allowSh) return _rpcResult([6]);
                return _rpcResult([
                  0,
                  {
                    'code': 0,
                    'stdout':
                        'PPE=1\nHW_MOD=1\nWED=N\nFT_PRESENT=0\nFT_HW=0\nPPE_BND=2\n',
                  },
                ]);
              }
              if (obj == 'file' && method == 'stat') {
                if (arg['path'] == '/sys/kernel/debug/ppe0') {
                  return _rpcResult([ppeStatCode]);
                }
                return _rpcResult([0]);
              }
              if (obj == 'file' && method == 'read') {
                return _rpcResult([6]);
              }
              return _rpcResult([4]);
            });
            return dio;
          },
        );

        final shellRes = await api.probeFlowOffloadingRuntime(
          '10.0.0.1',
          'sid',
          false,
        );
        expect(shellRes.luciOffloadingSupported, isTrue);
        expect(shellRes.hasPpeDebugfs, isTrue);
        expect(shellRes.hasHwOffloadModule, isTrue);
        expect(shellRes.wedEnabled, isFalse);
        expect(shellRes.flowtablePresent, isFalse);
        expect(shellRes.flowtableHwFlagActive, isFalse);
        expect(shellRes.residualHwBoundFlows, equals(2));
        expect(shellRes.probeRestricted, isFalse);

        // Stock ACL with /bin/sh [6] and ppe0 absent [4]
        allowSh = false;
        ppeStatCode = 4;
        final stockNoPpe = await api.probeFlowOffloadingRuntime(
          '10.0.0.100',
          'sid',
          false,
        );
        expect(stockNoPpe.luciOffloadingSupported, isTrue);
        expect(stockNoPpe.hasPpeDebugfs, isFalse);
        expect(stockNoPpe.probeRestricted, isFalse);

        // Restricted stock ACL where file.stat also returns [6] stays unknown
        ppeStatCode = 6;
        final restricted = await api.probeFlowOffloadingRuntime(
          '10.0.0.100',
          'sid',
          false,
        );
        expect(restricted.hasPpeDebugfs, isNull);
        expect(restricted.probeRestricted, isTrue);
      },
    );
  });
}
