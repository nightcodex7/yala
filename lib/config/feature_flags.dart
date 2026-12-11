// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

/// Compile-time feature flags controlling staged Release A/B rollouts.
///
/// All flags here are strictly compile-time constants (`const bool`), allowing
/// instant one-line rollback at build time without any runtime preferences or
/// storage migration.
class FeatureFlags {
  const FeatureFlags._();

  /// Compile-time constant gating OS native LAN gateway/CIDR detection and
  /// CIDR-aware bounded discovery in Release A.
  ///
  /// Setting this to `false` restores exact `v2.8.14` `/24` `.1` detection and
  /// `/24` scan behavior without data migration.
  static const bool enableNativeNetworkDiscovery = true;
}
