// Copyright (C) 2026 @nightcodex7
// Copyright (C) 2025-2026 cogwheel0
// SPDX-License-Identifier: GPL-3.0-or-later

import 'router_temperature.dart';

typedef ProcStatSample = ({int totalTicks, int activeTicks, int coreCount});

class SystemMetrics {
  static final RegExp _loadTokenSplitRegex = RegExp(r'[\s,]+');
  static final RegExp _whitespaceSplitRegex = RegExp(r'\s+');
  static final RegExp _perCpuLineRegex = RegExp(r'^cpu\d+\s');

  final int uptimeSeconds;
  final double load1m;
  final double load5m;
  final double load15m;
  final double cpuUsagePercent;
  final int totalMemoryBytes;
  final int freeMemoryBytes;
  final int bufferedMemoryBytes;
  final int cachedMemoryBytes;
  final int sharedMemoryBytes;
  final int availableMemoryBytes;
  final int cpuCores;
  final bool isCpuEstimated;
  final RouterTemperature? temperature;

  const SystemMetrics({
    required this.uptimeSeconds,
    required this.load1m,
    required this.load5m,
    required this.load15m,
    required this.cpuUsagePercent,
    required this.totalMemoryBytes,
    required this.freeMemoryBytes,
    required this.bufferedMemoryBytes,
    required this.cachedMemoryBytes,
    this.sharedMemoryBytes = 0,
    this.availableMemoryBytes = 0,
    this.cpuCores = 0,
    this.isCpuEstimated = true,
    this.temperature,
  });

  /// Parses Linux `/proc/stat` into aggregate jiffy counters and physical/logical core count.
  static ProcStatSample? parseProcStat(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    int totalTicks = 0;
    int activeTicks = 0;
    bool foundSummary = false;
    int coreCount = 0;

    for (final line in raw.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      if (!foundSummary && trimmed.startsWith('cpu ')) {
        final parts = trimmed.split(_whitespaceSplitRegex);
        if (parts.length >= 5) {
          final user = int.tryParse(parts[1]) ?? 0;
          final nice = int.tryParse(parts[2]) ?? 0;
          final system = int.tryParse(parts[3]) ?? 0;
          final idle = int.tryParse(parts[4]) ?? 0;
          final iowait = parts.length > 5 ? (int.tryParse(parts[5]) ?? 0) : 0;
          final irq = parts.length > 6 ? (int.tryParse(parts[6]) ?? 0) : 0;
          final softirq = parts.length > 7 ? (int.tryParse(parts[7]) ?? 0) : 0;
          final steal = parts.length > 8 ? (int.tryParse(parts[8]) ?? 0) : 0;

          final idleAll = idle + iowait;
          activeTicks = user + nice + system + irq + softirq + steal;
          totalTicks = activeTicks + idleAll;
          foundSummary = totalTicks > 0;
        }
      } else if (_perCpuLineRegex.hasMatch(trimmed)) {
        coreCount++;
      }
    }

    if (!foundSummary) return null;
    return (
      totalTicks: totalTicks,
      activeTicks: activeTicks,
      coreCount: coreCount,
    );
  }

  /// Computes real CPU utilization (%) between two sequential `/proc/stat` samples.
  static double? computeCpuUsageFromSnapshots({
    required ProcStatSample previous,
    required ProcStatSample current,
  }) {
    final deltaTotal = current.totalTicks - previous.totalTicks;
    final deltaActive = current.activeTicks - previous.activeTicks;
    if (deltaTotal <= 0 || deltaActive < 0) return null;
    return ((deltaActive / deltaTotal) * 100.0).clamp(0.0, 100.0);
  }

  factory SystemMetrics.fromSysInfo(
    Map<String, dynamic>? sysInfo, {
    Map<String, dynamic>? boardInfo,
    dynamic temperature,
  }) {
    if (sysInfo == null) {
      final RouterTemperature? tempObj = temperature is RouterTemperature
          ? temperature
          : (temperature != null ? RouterTemperature.parse(temperature) : null);
      return SystemMetrics(
        uptimeSeconds: 0,
        load1m: 0.0,
        load5m: 0.0,
        load15m: 0.0,
        cpuUsagePercent: 0.0,
        totalMemoryBytes: 0,
        freeMemoryBytes: 0,
        bufferedMemoryBytes: 0,
        cachedMemoryBytes: 0,
        temperature: tempObj,
      );
    }

    final uptime =
        (sysInfo['uptime'] as num?)?.toInt() ??
        int.tryParse(sysInfo['uptime']?.toString() ?? '') ??
        0;

    // Load averages
    double l1 = 0.0;
    double l5 = 0.0;
    double l15 = 0.0;
    final rawLoad =
        sysInfo['load'] ??
        sysInfo['sysload'] ??
        sysInfo['cpu_load'] ??
        sysInfo['loadavg'];
    List<dynamic>? loadList;
    if (rawLoad is List) {
      loadList = rawLoad;
    } else if (rawLoad is Map) {
      if (rawLoad.containsKey('1m') ||
          rawLoad.containsKey('1') ||
          rawLoad.containsKey('load1')) {
        loadList = [
          rawLoad['1m'] ?? rawLoad['1'] ?? rawLoad['load1'],
          rawLoad['5m'] ?? rawLoad['5'] ?? rawLoad['load5'],
          rawLoad['15m'] ?? rawLoad['15'] ?? rawLoad['load15'],
        ];
      } else {
        loadList = rawLoad.values.toList();
      }
    } else if (rawLoad is String) {
      final tokens = rawLoad
          .trim()
          .split(_loadTokenSplitRegex)
          .where((t) => num.tryParse(t) != null)
          .take(3)
          .toList();
      loadList = tokens.isNotEmpty ? tokens : [rawLoad];
    } else if (rawLoad != null) {
      loadList = [rawLoad];
    }

    if (loadList != null && loadList.isNotEmpty) {
      // On Dart VM (Android/Linux/iOS/macOS/Windows), identical(1, 1.0) is false so JSON doubles
      // preserve decimal type even for whole numbers like 12.0; strings preserve '.' on all platforms.
      const bool nativeTypedNumbers = !identical(1, 1.0);
      final bool hasDecimals = loadList.any((val) {
        if (val is double) {
          return nativeTypedNumbers || val != val.truncateToDouble();
        }
        if (val is String && val.contains('.')) return true;
        return false;
      });

      final bool isKernelFixedPoint =
          !hasDecimals &&
          loadList.any((val) {
            final num? n = val is num
                ? val
                : num.tryParse(val.toString().trim());
            return n != null && n > 0;
          });

      double parseLoad(dynamic val) {
        if (val == null) return 0.0;
        final num? n = val is num ? val : num.tryParse(val.toString().trim());
        if (n == null) return 0.0;
        final double dVal = n.toDouble();
        if (isKernelFixedPoint || dVal >= 256.0) {
          return dVal / 65536.0;
        }
        return dVal;
      }

      l1 = parseLoad(loadList[0]);
      if (loadList.length > 1) l5 = parseLoad(loadList[1]);
      if (loadList.length > 2) l15 = parseLoad(loadList[2]);
    }

    // Direct CPU percentage override if provided (e.g. from /proc/stat delta or custom RPC)
    double? directCpu;
    final rawCpuDirect =
        sysInfo['cpu'] ??
        sysInfo['cpu_usage'] ??
        sysInfo['cpuload'] ??
        sysInfo['cpu_percent'];
    if (rawCpuDirect != null) {
      if (rawCpuDirect is Map) {
        final usageVal =
            rawCpuDirect['usage'] ??
            rawCpuDirect['percent'] ??
            rawCpuDirect['load'] ??
            rawCpuDirect['total'];
        final idleVal = rawCpuDirect['idle'];
        if (usageVal != null) {
          final num? n = usageVal is num
              ? usageVal
              : num.tryParse(usageVal.toString().replaceAll('%', '').trim());
          if (n != null) directCpu = n.toDouble();
        } else if (idleVal != null) {
          final num? n = idleVal is num
              ? idleVal
              : num.tryParse(idleVal.toString().replaceAll('%', '').trim());
          if (n != null) directCpu = 100.0 - n.toDouble();
        }
      } else {
        final num? parsedCpu = rawCpuDirect is num
            ? rawCpuDirect
            : num.tryParse(rawCpuDirect.toString().replaceAll('%', '').trim());
        if (parsedCpu != null) {
          directCpu = parsedCpu.toDouble();
        }
      }
    }

    final int cores = _detectCpuCores(sysInfo, boardInfo);
    final bool cpuEstimated = directCpu == null;
    double cpuPercent;
    if (directCpu != null) {
      final double val = directCpu;
      cpuPercent =
          (val > 500.0
                  ? (val / 65536.0 * 100.0)
                  : (val > 0.0 && val < 1.0 && sysInfo['cpu_usage'] == null
                        ? val * 100.0
                        : val))
              .clamp(0.0, 100.0);
    } else {
      // Smooth, strictly monotonic load-average estimate anchored at l1 <= 0.15 -> 0..15%
      if (l1 <= 0.15) {
        cpuPercent = (l1 * 100.0).clamp(0.0, 100.0);
      } else {
        final double excessPerCore = (l1 - 0.15) / cores;
        cpuPercent = (15.0 + excessPerCore * 85.0).clamp(0.0, 100.0);
      }
    }

    // Memory parsing
    final memMap = sysInfo['memory'] is Map
        ? Map<String, dynamic>.from(sysInfo['memory'] as Map)
        : null;
    int parseMemField(String key) {
      final raw = memMap?[key];
      if (raw == null) return 0;
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      return int.tryParse(raw.toString()) ?? 0;
    }

    final total = parseMemField('total');
    final free = parseMemField('free');
    final buffered = parseMemField('buffered');
    final cached = parseMemField('cached');
    final shared = parseMemField('shared');
    final available = parseMemField('available');

    RouterTemperature? tempObj;
    if (temperature is RouterTemperature) {
      tempObj = temperature;
    } else if (temperature != null) {
      tempObj = RouterTemperature.parse(temperature);
    } else if (sysInfo['temperature'] != null) {
      tempObj = RouterTemperature.parse(sysInfo['temperature']);
    }

    return SystemMetrics(
      uptimeSeconds: uptime,
      load1m: l1,
      load5m: l5,
      load15m: l15,
      cpuUsagePercent: cpuPercent,
      totalMemoryBytes: total,
      freeMemoryBytes: free,
      bufferedMemoryBytes: buffered,
      cachedMemoryBytes: cached,
      sharedMemoryBytes: shared,
      availableMemoryBytes: available,
      cpuCores: cores,
      isCpuEstimated: cpuEstimated,
      temperature: tempObj,
    );
  }

  String get formattedTemperature => temperature?.formattedTemperature ?? 'N/A';

  String formattedTemperatureForUnit(String unit, {bool precise = false}) =>
      temperature?.formattedTemperatureForUnit(unit, precise: precise) ?? 'N/A';

  int get usedMemoryBytes {
    if (totalMemoryBytes <= 0) return 0;
    if (availableMemoryBytes > 0) {
      final used = totalMemoryBytes - availableMemoryBytes;
      return used.clamp(0, totalMemoryBytes);
    }
    final reclaimableCached = (cachedMemoryBytes - sharedMemoryBytes).clamp(
      0,
      cachedMemoryBytes,
    );
    final used =
        totalMemoryBytes -
        freeMemoryBytes -
        bufferedMemoryBytes -
        reclaimableCached;
    return used.clamp(0, totalMemoryBytes);
  }

  double get memoryUsagePercent {
    if (totalMemoryBytes <= 0) return 0.0;
    return ((usedMemoryBytes / totalMemoryBytes) * 100.0).clamp(0.0, 100.0);
  }

  String get formattedUptime {
    if (uptimeSeconds <= 0) return 'N/A';
    final days = uptimeSeconds ~/ 86400;
    final hours = (uptimeSeconds % 86400) ~/ 3600;
    final minutes = (uptimeSeconds % 3600) ~/ 60;

    final parts = <String>[];
    if (days > 0) parts.add('${days}d');
    if (hours > 0 || days > 0) parts.add('${hours}h');
    parts.add('${minutes}m');
    return parts.join(' ');
  }

  String get formattedLoadAverage {
    return '${load1m.toStringAsFixed(2)}, ${load5m.toStringAsFixed(2)}, ${load15m.toStringAsFixed(2)}';
  }

  String get formattedMemoryUsage {
    if (totalMemoryBytes <= 0) return 'N/A';
    final usedMB = (usedMemoryBytes / (1024 * 1024)).toStringAsFixed(0);
    final totalMB = (totalMemoryBytes / (1024 * 1024)).toStringAsFixed(0);
    return '$usedMB / $totalMB MB (${memoryUsagePercent.toStringAsFixed(0)}%)';
  }

  static int _detectCpuCores(
    Map<String, dynamic>? sysInfo,
    Map<String, dynamic>? boardInfo,
  ) {
    final directCount =
        sysInfo?['cpu_cores'] ??
        sysInfo?['cpus'] ??
        sysInfo?['cpu_count'] ??
        sysInfo?['cores'] ??
        boardInfo?['cpu_count'] ??
        boardInfo?['cores'];
    if (directCount != null) {
      final int? c = directCount is int
          ? directCount
          : int.tryParse(directCount.toString());
      if (c != null && c > 0) return c;
    }

    final model =
        (boardInfo?['model']?.toString() ?? sysInfo?['model']?.toString() ?? '')
            .toLowerCase();
    final system =
        (boardInfo?['system']?.toString() ??
                sysInfo?['system']?.toString() ??
                '')
            .toLowerCase();
    final boardName = boardInfo?['board_name']?.toString().toLowerCase() ?? '';
    final release = boardInfo?['release'];
    final target =
        (release is Map ? release['target']?.toString() : null)
            ?.toLowerCase() ??
        '';
    final combined = '$model $system $boardName $target';

    if (combined.contains('octa') || combined.contains('8-core')) return 8;
    if (combined.contains('quad') ||
        combined.contains('4-core') ||
        combined.contains('mt7621') ||
        combined.contains('ipq40') ||
        combined.contains('ipq60') ||
        combined.contains('ipq807') ||
        combined.contains('ipq95') ||
        combined.contains('mt7986') ||
        combined.contains('mt7988') ||
        combined.contains('rk3399') ||
        combined.contains('rk3568') ||
        combined.contains('bcm4908') ||
        combined.contains('filogic 830') ||
        combined.contains('filogic 880') ||
        combined.contains('ax6000') ||
        combined.contains('mt6000')) {
      return 4;
    }
    if (combined.contains('dual') ||
        combined.contains('2-core') ||
        combined.contains('mt7981') ||
        combined.contains('ipq50') ||
        combined.contains('ipq806') ||
        combined.contains('filogic 820') ||
        combined.contains('ax3000') ||
        combined.contains('mt3000') ||
        combined.contains('x86') ||
        combined.contains('r2s') ||
        combined.contains('r4s')) {
      return 2;
    }
    if (combined.contains('mediatek/filogic')) {
      return 4;
    }
    if (combined.contains('qca953') ||
        combined.contains('qca955') ||
        combined.contains('qca956') ||
        combined.contains('ar933') ||
        combined.contains('ar934') ||
        combined.contains('mt7620') ||
        combined.contains('mt7628') ||
        combined.contains('mt7688') ||
        combined.contains('single-core')) {
      return 1;
    }
    return 2;
  }
}
