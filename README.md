# YALA (Yet Another LuCI App): OpenWrt & LuCI Router Manager

<div align="center">
  <img src="assets/images/app_logo_transparent.png" width="120" alt="YALA OpenWrt & LuCI Router Manager Logo" />
  <h2>Open-Source OpenWrt & LuCI Client for Android and iOS</h2>

  [![Version](https://img.shields.io/github/v/release/nightcodex7/yala?style=for-the-badge&logo=github&color=blue&label=Version)](https://github.com/nightcodex7/yala/releases/latest)
  [![Downloads](https://img.shields.io/github/downloads/nightcodex7/yala/total.svg?style=for-the-badge&logo=github&color=blue)](https://github.com/nightcodex7/yala/releases)
  [![Page Views](https://api.visitorbadge.io/api/visitors?path=nightcodex7%2Fyala&label=Page%20Views&style=for-the-badge&labelColor=555555&countColor=0175C2)](https://github.com/nightcodex7/yala)
  [![Platform Android](https://img.shields.io/badge/Platform-Android-3DDC84?style=for-the-badge&logo=android&logoColor=white)](https://play.google.com/store/apps/details?id=com.nightcode.luci)
  [![Platform iOS](https://img.shields.io/badge/Platform-iOS_(Beta)-000000?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/nightcodex7/yala/releases)
  [![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg?style=for-the-badge)](LICENSE)
  [![OpenWrt](https://img.shields.io/badge/OpenWrt-19.07--25.x-1589F0?style=for-the-badge&logo=openwrt&logoColor=white)](https://openwrt.org)

  <br>

  <a href="https://play.google.com/store/apps/details?id=com.nightcode.luci&referrer=utm_source%3Dgithub%26utm_medium%3Dreadme%26utm_campaign%3Dplay_badge">
    <img src="store-badges/google.webp" alt="Get it on Google Play" height="60" />
  </a>
  &nbsp;&nbsp;
  <a href="https://github.com/nightcodex7/yala/releases/latest">
    <img src="store-badges/github.webp" alt="Get it on GitHub" height="60" />
  </a>

  <p>
    <a href="https://github.com/nightcodex7/yala/releases/tag/v2.8.10-beta-ipa">
      <b>iOS Beta IPA Available on GitHub Releases</b>
    </a>
  </p>
  <!-- &nbsp;&nbsp;
  <a href="https://f-droid.org/packages/com.nightcode.luci/">
    <img src="store-badges/fdroid.webp" alt="Get it on F-Droid" height="60" />
  </a> -->

  <p>
    <a href="#key-features">Features</a> •
    <a href="#supported-devices--compatibility">Compatibility</a> •
    <a href="#screenshots">Screenshots</a> •
    <a href="#router-requirements--setup">Router Setup</a> •
    <a href="#building--running">Build from Source</a> •
    <a href="PRIVACY_POLICY.md">Privacy Policy</a>
  </p>

  <br>

  <h3>Dashboard Preview (Light & Dark Theme)</h3>
  <p>
    <img src="assets/screenshots/1_dashboard-light.jpeg" width="340" alt="YALA OpenWrt Dashboard Light Mode" />
    &nbsp;&nbsp;&nbsp;&nbsp;
    <img src="assets/screenshots/2_dashboard-dark.jpeg" width="340" alt="YALA OpenWrt Dashboard Dark Mode" />
  </p>
</div>

<br>

**YALA (Yet Another LuCI App)** is a GPLv3 open-source mobile app for managing OpenWrt routers on Android and iOS without opening a desktop browser. It talks straight to your router over LuCI JSON-RPC, `ubus`, and SSH, with no cloud accounts, relay servers, or tracking SDKs.

Use YALA on your home LAN or over VPN to watch live wired and wireless client traffic, cap per-device bandwidth, manage Wi-Fi radios and guest networks, control AdGuard Home DNS filtering, monitor WireGuard, OpenVPN, and Tailscale tunnels, tune SQM/Cake QoS, inspect `logread`/`dmesg` logs, run router-side WAN speed tests and diagnostics, switch dual-boot firmware slots, and install `opkg` or `apk` packages from your phone or tablet.

---

## Supported Devices & Compatibility

### Mobile & Tablet Form Factors

- **Phones:** Android (8.0 Oreo through Android 16) and iPhone (iOS 15.0+).
- **Tablets & iPads:** Multi-column adaptive layouts for Android tablets and iPadOS split views.
- **Foldables & ChromeOS:** Hinge/fold-aware layouts for foldable phones and Chromebook Android runtimes, plus Android XR support.

> [!NOTE]
> **Project Scope:** YALA is designed specifically for phone, tablet, and handheld touch interfaces. Native desktop builds (Windows, macOS, desktop Linux) are out of scope, aside from Chromebooks running the Android app.

### Compatible Router Firmwares

Works with stock **OpenWrt (19.07 through 25.x and snapshots)** as well as LuCI/ubus-based forks including **ImmortalWrt**, **Turris OS**, **GL.iNet** (with LuCI/RPC enabled), **FriendlyWrt**, and **Gargoyle** across ARM, MIPS, and x86_64 hardware (Linksys, TP-Link, Netgear, ASUS, Xiaomi, NanoPi, x86 boxes, etc.), including **Dumb AP** setups.

---

## Key Features

| Area | What You Can Do |
|---|---|
| **Router Discovery & Auth** | LAN subnet scanner (`Find Routers`), multi-router profiles, KeyStore/Keychain vault, `/ubus` & `/cgi-bin/luci/admin/ubus` fallback |
| **Dashboard & System Health** | Live CPU, RAM, Swap, flash/USB storage gauges, throughput chart, interface cards, and SoC/Wi-Fi thermal sensors |
| **Clients & Bandwidth Monitor** | Unified DHCP + ARP + Wi-Fi + Dumb AP clients, live wired (`conntrack`) & Wi-Fi speeds, `nlbwmon` history & protocol stats, per-device speed caps |
| **Wireless & Guest Wi-Fi** | 2.4/5/6 GHz radios, station signal/bitrate list, MAC ACLs with lockout guard, 1-tap isolated Guest Wi-Fi, Wi-Fi QR sharing |
| **AdGuard Home** | Multi-instance DNS control, filter lists, top domains/clients, protection timer, and `/etc/config/dhcp` DNS redirect setup |
| **VPN & Tunneling** | WireGuard peers & handshakes, OpenVPN, Tailscale mesh/exit nodes, NextDNS, and Cloudflare Tunnels (`cloudflared`) |
| **SQM / QoS & Firewall** | Cake / FQ-CoDel bufferbloat tuning, hardware/software flow-offloading warnings, zones, traffic rules, and port forwarding (`fw3`/`fw4`) |
| **Parental Controls** | Device profiles with avatars, scheduled WAN block windows, domain blocking, and instant bypass toggles |
| **Package Manager (OPKG & APK)** | Auto-detects `opkg` (19.07–23.05) and `apk` (24.10–25.x+), searches feeds, updates/upgrades packages, and finds `luci-app-*` modules |
| **SSH Terminal & Logs** | Persistent `xterm` SSH shell with shortcuts/snippets, plus live `logread` syslog and `dmesg` kernel log viewer |
| **Firmware & Backups** | Official OpenWrt sysupgrade checks & SHA256-verified flashing, redacted JSON config export, backup/restore validation, MTD dump |
| **Advanced Reboot & Access** | Dual-partition boot switching (U-Boot / UBI), ACPI power-off, and read-only RPC/SSH/account permission inspector |
| **Network Diagnostics** | Router-side WAN speed test, ping, traceroute, DNS lookup, ARP, routing tables, conntrack table, and diagnostic export |
| **UI & Localization** | Material 3 / Material You dynamic color, Light/Dark themes, tablet/foldable layouts, and 12 languages |

<details>
<summary><b>Show Full Feature Breakdown</b></summary>
<br>

### Router Discovery, Profiles & Authentication

- **LAN Router Discovery:** Scan the active local Wi-Fi or LAN subnet (`Find Routers`) from the login or router management screens to auto-fill router addresses.
- **Multi-Router Profiles:** Save multiple routers (main gateway, Dumb APs, test routers) with separate credentials and connection preferences.
- **Encrypted Local Vault:** Credentials and session tokens are stored locally using Android KeyStore or Apple iOS Keychain via `flutter_secure_storage`.
- **Legacy & Modern RPC Support:** Works across OpenWrt 19.07 through 25.x with automatic fallback across `/ubus`, `/cgi-bin/luci/admin/ubus`, `/cgi-bin/luci/rpc/auth`, and CGI `sysauth`/`stok` login flows, over HTTP or HTTPS (including custom ports and self-signed local certs).

### Dashboard, Vitals & Thermal Monitoring

- **System Gauges & Uptime:** Live CPU load, RAM breakdown (used/free/buffered/cached), Swap, and root/overlay storage usage.
- **Real-Time Interface Charts:** Live `luci-bwc` (`getRealtimeStats`) throughput graphs across selectable WAN/LAN interfaces.
- **Hardware Thermal Sensors:** Reads `/sys/class/hwmon` and `/sys/class/thermal` via `luci.temp-status`, `file.exec`, or `file.read`, with guided one-tap setup for `/usr/libexec/rpcd/luci.temp-status` and clear `Sensors Offline` reporting when Wi-Fi radio sensors (such as `ath10k_hwmon`) are asleep because wireless interfaces are disabled.

### Connected Clients, Bandwidth Monitor & Speed Throttling

- **Unified Device List:** Combines DHCP leases, ARP entries, wireless station stats, static leases, OUI/hostname fingerprinting, and IPv6 addresses, including Dumb AP clients.
- **Live Wired & Wireless Traffic:** Wireless clients use AP station counters while wired LAN devices track live per-flow deltas from `/proc/net/nf_conntrack` (or `/proc/net/ip_conntrack`), escalating automatically when router conntrack tables exceed `file.read`'s 4 KB page cap.
- **Usage Stats (`nlbwmon`):** Shows current and archived accounting cycles, per-device and per-protocol breakdowns, IPv4/IPv6 splits, and an in-app `luci-app-nlbwmon` installer with preflight flash space and RPC permission checks.
- **Per-Device Speed Limits:** Set per-MAC download/upload caps with automatic `tc-tiny` / `kmod-sched-core` preflight checks, flow-offloading warnings, and a central throttling summary view.

### Wireless Networks, Access Control & Guest Wi-Fi

- **Multi-Band Radios:** Inspect 2.4 GHz, 5 GHz, and 6 GHz radios, channels, widths, transmit power, and connected stations (dBm, RX/TX bitrates).
- **MAC Filtering with Self-Guard:** Manage allowlists/denylists per SSID without accidentally locking out the managing phone.
- **Isolated Guest Wi-Fi & QR Codes:** Create guest SSIDs with client isolation (`ap_isolate=1`) and firewall isolation, and generate Wi-Fi QR codes for guests.

### AdGuard Home DNS Management

- **Local or External Instances:** Manage AdGuard Home running on the router or on a separate host, with per-instance encrypted credentials.
- **DNS Topology & DHCP Integration:** Visualizes client → AdGuard Home → upstream DNS routing and offers one-tap configuration/revert for `/etc/config/dhcp` DNS forwarding.
- **Filtering & Stats:** Toggle protection, pause blocking temporarily, edit blocklists/allowlists and custom rules, and review top queried/blocked domains.

### VPN, Tunneling & Smart Queue Management (SQM)

- **Tunnel Monitoring:** View status, handshakes, endpoints, and traffic for WireGuard, OpenVPN, Tailscale, NextDNS, and `cloudflared`.
- **SQM / Bufferbloat Control:** Configure `cake` and `fq_codel` queues per interface with link-layer overhead tuning, live telemetry, `luci-app-sqm` install checks, and warnings when firewall software/hardware flow offloading bypasses `tc` shaping.

### Package Manager, Services, Cron & DDNS

- **OPKG & APK Support:** Automatically switches between `opkg` and `apk` depending on the OpenWrt release, with search, feed updates, `Upgrade All`, and `luci-app-*` discovery.
- **Services, Cron & DDNS:** Control `procd` / `/etc/init.d/` scripts, edit `/etc/crontabs/root`, and trigger or inspect Dynamic DNS updates.

### Parental Controls, SSH Terminal & Logs

- **Parental Controls:** Group devices into profiles, enforce scheduled WAN access blocks and domain filters, or toggle temporary bypasses.
- **SSH Console:** Full `xterm` interactive shell with quick modifier/navigation keys (Tab, Ctrl+C, arrows), risk labels, and importable/exportable command snippets.
- **System & Kernel Logs:** Read `logread` and `dmesg` buffers with BusyBox fallbacks, severity filters, quick top/bottom jump, and clipboard copy.

### Firmware Upgrade Center, Backups, Advanced Reboot & Diagnostics

- **Firmware Upgrades:** Queries official OpenWrt sysupgrade metadata for your board target, checks preserved config and storage impact, verifies SHA256 hashes, and runs sysupgrade.
- **Config Export & Partitions:** Export privacy-redacted JSON snapshots, validate `.tar.gz` backups before restore, inspect `sysupgrade -l` preserved files, and dump `mtdblock` partitions.
- **Advanced Reboot & Account Inspector:** Switch dual-boot U-Boot (`boot_part`, `DualImageFlag`) or UBI slots safely, trigger ACPI power-off where supported, and inspect active RPC/SSH permissions in read-only mode.
- **Router Diagnostics:** Run router-side WAN speed tests, ping, traceroute, DNS lookup, ARP/route/conntrack inspection, and copy formatted diagnostic reports.

### Safety Guardrails & Design

- **Self-Device Guard & Atomic UCI Rollback:** Protects the controlling phone from accidental firewall/MAC lockouts and runs `uci revert` if a multi-step edit fails partway through.
- **Themes & Languages:** Material 3 / Material You dynamic color + YALA Amber theme, Light/Dark modes, and 12 locales (`en`, `de`, `es`, `fr`, `id`, `it`, `ja`, `pt`, `pt_BR`, `ru`, `uk`, `zh`).

</details>

---

## Screenshots


<div align="center">
  <p><b>Explore full resolution screenshots of Yet Another LuCI App features:</b></p>
</div>

<table>
  <tr>
    <td width="25%" align="center" valign="top">
      <b>Login Screen</b><br/><br/>
      <img src="assets/screenshots/3_login_page.jpeg" width="165" height="350" alt="Login Screen"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>Dashboard (Light)</b><br/><br/>
      <img src="assets/screenshots/1_dashboard-light.jpeg" width="165" height="350" alt="Dashboard Light Mode"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>Dashboard (Dark)</b><br/><br/>
      <img src="assets/screenshots/2_dashboard-dark.jpeg" width="165" height="350" alt="Dashboard Dark Mode"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>System Vitals</b><br/><br/>
      <img src="assets/screenshots/4_dashboard-2.jpeg" width="165" height="350" alt="System Vitals"/>
    </td>
  </tr>
  <tr>
    <td width="25%" align="center" valign="top">
      <b>Network Cards</b><br/><br/>
      <img src="assets/screenshots/5_dashboard-3.jpeg" width="165" height="350" alt="Network Cards"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>Connected Clients</b><br/><br/>
      <img src="assets/screenshots/6_clients.jpeg" width="165" height="350" alt="Connected Clients"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>Interfaces</b><br/><br/>
      <img src="assets/screenshots/7_interfaces.jpeg" width="165" height="350" alt="Interfaces"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>Interface Details</b><br/><br/>
      <img src="assets/screenshots/8_interfaces-1.jpeg" width="165" height="350" alt="Interface Details"/>
    </td>
  </tr>
  <tr>
    <td width="25%" align="center" valign="top">
      <b>Wireless Radios</b><br/><br/>
      <img src="assets/screenshots/9_wireless.jpeg" width="165" height="350" alt="Wireless Radios"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>System Info</b><br/><br/>
      <img src="assets/screenshots/10_system.jpeg" width="165" height="350" alt="System Info"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>Storage Monitor</b><br/><br/>
      <img src="assets/screenshots/11_storage.jpeg" width="165" height="350" alt="Storage Monitor"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>Real-Time Charts</b><br/><br/>
      <img src="assets/screenshots/12_realtime_charts.jpeg" width="165" height="350" alt="Real-Time Charts"/>
    </td>
  </tr>
  <tr>
    <td width="25%" align="center" valign="top">
      <b>DHCP & DNS</b><br/><br/>
      <img src="assets/screenshots/13_dhcp_dns.jpeg" width="165" height="350" alt="DHCP & DNS"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>Firewall Rules</b><br/><br/>
      <img src="assets/screenshots/14_firewall.jpeg" width="165" height="350" alt="Firewall Rules"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>Port Forwarding</b><br/><br/>
      <img src="assets/screenshots/15_firewall-1.jpeg" width="165" height="350" alt="Port Forwarding"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>Services & System</b><br/><br/>
      <img src="assets/screenshots/16_services_system.jpeg" width="165" height="350" alt="Services & System"/>
    </td>
  </tr>
  <tr>
    <td width="25%" align="center" valign="top">
      <b>Parental Controls</b><br/><br/>
      <img src="assets/screenshots/17_parental_controls.jpeg" width="165" height="350" alt="Parental Controls"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>Parental Rules</b><br/><br/>
      <img src="assets/screenshots/18_parental_controls-1.jpeg" width="165" height="350" alt="Parental Rules"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>Settings (PlayStore)</b><br/><br/>
      <img src="assets/screenshots/20-settings-playstore.jpeg" width="165" height="350" alt="Settings PlayStore"/>
    </td>
    <td width="25%" align="center" valign="top">
      <b>Settings (Community)</b><br/><br/>
      <img src="assets/screenshots/20-settings-community.jpeg" width="165" height="350" alt="Settings Community"/>
    </td>
  </tr>
  <tr>
    <td colspan="2" width="50%" align="center" valign="top">
      <b>Tools & More Menu</b><br/><br/>
      <img src="assets/screenshots/21-more.jpeg" width="165" height="350" alt="Tools & More Menu"/>
    </td>
    <td colspan="2" width="50%" align="center" valign="top">
      <b>Network Diagnostics</b><br/><br/>
      <img src="assets/screenshots/19_diagnostic.jpeg" width="165" height="350" alt="Network Diagnostics"/>
    </td>
  </tr>
  <tr>
    <td colspan="2" width="50%" align="center" valign="top">
      <b>Package Manager (Tablet)</b><br/><br/>
      <img src="assets/screenshots/19_packagemanager.png" width="340" style="max-width: 100%; height: auto;" alt="Package Manager Tablet"/>
    </td>
    <td colspan="2" width="50%" align="center" valign="top">
      <b>About & App Info (Tablet)</b><br/><br/>
      <img src="assets/screenshots/22-about.png" width="340" style="max-width: 100%; height: auto;" alt="About & App Info Tablet"/>
    </td>
  </tr>
</table>

<br>

<details>
  <summary><b>Show More Tablet & Large Screen Screenshots (8 Views)</b></summary>
  <br>
  <p>YALA automatically adapts its layout on tablets, iPads, foldables, and Chromebooks to take full advantage of wider screens:</p>
  <table>
    <tr>
      <td width="50%" align="center" valign="top">
        <b>Multi-Router Profiles & Quick Switch</b><br/><br/>
        <img src="assets/screenshots/Tab/tab_1.png" width="480" style="max-width: 100%; height: auto;" alt="Tablet Login & Profiles"/>
      </td>
      <td width="50%" align="center" valign="top">
        <b>Connected Clients & Device Details</b><br/><br/>
        <img src="assets/screenshots/Tab/tab_2.png" width="480" style="max-width: 100%; height: auto;" alt="Tablet Connected Clients"/>
      </td>
    </tr>
    <tr>
      <td width="50%" align="center" valign="top">
        <b>Network Interfaces & DSA Switch Topology</b><br/><br/>
        <img src="assets/screenshots/Tab/tab_3.png" width="480" style="max-width: 100%; height: auto;" alt="Tablet Network Interfaces"/>
      </td>
      <td width="50%" align="center" valign="top">
        <b>Wireless Overview & Multi-Radio Management</b><br/><br/>
        <img src="assets/screenshots/Tab/tab_4.png" width="480" style="max-width: 100%; height: auto;" alt="Tablet Wireless Management"/>
      </td>
    </tr>
    <tr>
      <td width="50%" align="center" valign="top">
        <b>Device Management & Modules Menu</b><br/><br/>
        <img src="assets/screenshots/Tab/tab_5.png" width="480" style="max-width: 100%; height: auto;" alt="Tablet Device Management Menu"/>
      </td>
      <td width="50%" align="center" valign="top">
        <b>DHCP & DNS Management</b><br/><br/>
        <img src="assets/screenshots/Tab/tab_6.png" width="480" style="max-width: 100%; height: auto;" alt="Tablet DHCP and DNS"/>
      </td>
    </tr>
    <tr>
      <td width="50%" align="center" valign="top">
        <b>Services, Init Scripts, Cron & Dynamic DNS</b><br/><br/>
        <img src="assets/screenshots/Tab/tab_7.png" width="480" style="max-width: 100%; height: auto;" alt="Tablet Services and System"/>
      </td>
      <td width="50%" align="center" valign="top">
        <b>App Settings & Customization</b><br/><br/>
        <img src="assets/screenshots/Tab/tab_8.png" width="480" style="max-width: 100%; height: auto;" alt="Tablet Settings"/>
      </td>
    </tr>
  </table>
</details>

<br>

<div align="center">
  <p><i>Browse <a href="assets/screenshots/">assets/screenshots/</a> to view the full resolution collection of screenshots.</i></p>
</div>

---

## Repository Structure

<details>
<summary><b>Show Directory Layout</b></summary>
<br>

```
yala/
├── .github/                   # CI checks, Android/Play Store releases & iOS IPA workflows
├── android/                   # Android native runner, flavors & signing configs
├── assets/                    # Bundled app assets
│   ├── fingerprints/          # Local OUI and hostname device fingerprints
│   ├── fonts/                 # Bundled Geist & Geist Mono font families (OFL-1.1)
│   ├── icons/                 # App launcher icons
│   ├── images/                # Brand graphics & logos
│   ├── mock/                  # Mock diagnostic data for reviewer mode
│   └── screenshots/           # Phone and Tab/ tablet screenshots
├── fastlane/                  # Google Play & F-Droid store metadata and changelogs
├── fdroid-metadata/           # F-Droid build metadata
├── ios/                       # iOS/iPadOS runner & Podfile configurations
├── lib/                       # Flutter application source
│   ├── config/                # App configuration, flavors, constants & routes
│   ├── design/                # LuciTheme, Material 3 tokens, breakpoints & typography
│   ├── l10n/                  # ARB localization files (12 locales)
│   ├── models/                # Core data models (Client, Interface, Router, etc.)
│   ├── modules/               # Feature modules
│   │   ├── account_access/    # Read-only router account, RPC permission & SSH inspector
│   │   ├── adguard_home/      # AdGuard Home DNS sinkhole management & telemetry
│   │   ├── advanced_reboot/   # Dual-partition switching, power management & boot diagnostics
│   │   ├── bandwidth_monitor/ # Wired conntrack + nlbwmon traffic & speed limits summary
│   │   ├── charting/          # Real-time throughput charts & graph widgets
│   │   ├── core/              # Module contract & dynamic registry
│   │   ├── dhcp_dns/          # DHCP leases, static reservations & DNS settings
│   │   ├── diagnostics/       # Speed test, ping, traceroute, DNS lookup, routes & ARP
│   │   ├── domain_blocking/   # Domain-level blocking rules & per-profile overrides
│   │   ├── firewall_security/ # Firewall zones, rules, NAT & port forwarding
│   │   ├── json_export/       # Privacy-redacted JSON router configuration export
│   │   ├── log_viewer/        # System log (logread) & kernel buffer (dmesg) viewer
│   │   ├── network_diagnostic/# Gateway/WAN diagnostic checks
│   │   ├── package_manager/   # OPKG/APK dual-engine package management
│   │   ├── parental_controls/ # Device profiles, timed access & domain filtering
│   │   ├── services_system/   # Init scripts, cron scheduler & Dynamic DNS
│   │   ├── sqm/               # Smart Queue Management (SQM/QoS) bufferbloat control
│   │   ├── ssh_console/       # Interactive SSH shell & saved command library
│   │   ├── storage_monitoring/# Root/overlay flash & external USB storage tracking
│   │   ├── system_backup_upgrade/ # Config backup, sysupgrade & MTD partition tools
│   │   ├── system_monitoring/ # CPU, RAM, swap, uptime & hardware thermal sensors
│   │   ├── vpn_connectivity/  # WireGuard, OpenVPN, Tailscale, NextDNS & Cloudflare
│   │   └── wireless_management/ # Wireless radios, stations, QR share & MAC ACL
│   ├── screens/               # Core screens (Dashboard, Clients, Interfaces, Login, Settings, More)
│   ├── services/              # LuCI/ubus JSON-RPC client, LAN discovery, SSH & secure storage
│   ├── state/                 # Riverpod state controllers
│   ├── utils/                 # Security guardrails, HTTP client managers & platform utilities
│   ├── widgets/               # Shared UI widgets, gauges, preflight dialogs & charts
│   └── main.dart              # Application entry point & LicenseRegistry setup
├── store-badges/              # Store and release download badges
├── test/                      # Unit, widget, and integration tests
├── pubspec.yaml               # Flutter package specification & dependencies
├── CHANGELOG.md               # Version history
├── CONTRIBUTING.md            # Contributor guidelines
├── LICENSE                    # GNU General Public License v3.0 (GPLv3)
├── PRIVACY_POLICY.md          # Privacy policy
└── README.md                  # Project documentation
```

</details>

---

## Router Requirements & Setup

YALA connects directly to your OpenWrt router over HTTP or HTTPS. Most stock OpenWrt builds with LuCI installed already work out of the box; for full dashboard, wireless, and bandwidth coverage, make sure the standard RPC packages below are present.

### OpenWrt 19.07 to 23.05 (OPKG)

```bash
opkg update
opkg install luci-mod-rpc rpcd-mod-luci rpcd-mod-iwinfo luci-mod-status
/etc/init.d/rpcd restart
```

### OpenWrt 24.10, 25.x & Snapshots (APK)

```bash
apk update
apk add rpcd-mod-luci rpcd-mod-iwinfo luci-mod-status
/etc/init.d/rpcd restart
```

> [!TIP]
> Optional packages such as `luci-app-nlbwmon` (persistent monthly usage & protocol stats), `luci-app-sqm` / `sqm-scripts` (Cake / FQ-CoDel QoS), and `tc-tiny` (per-device throttling) can be installed directly from inside YALA with built-in flash-space and RPC permission checks.

---

## Security & Privacy

- **No Telemetry or Analytics:** No tracking SDKs, crash telemetry, or ad identifiers are bundled in any edition (Google Play, GitHub Releases, F-Droid, or iOS Beta).
- **On-Device Credential Vault:** Router hosts, passwords, SSH credentials, and session tokens stay on your device inside Android KeyStore or Apple iOS Keychain.
- **Self-Device Guard:** Checks your device's active IP, MAC, and Wi-Fi interface before applying firewall or MAC filter rules so you don't lock yourself out.
- **Atomic UCI Rollback:** Runs `uci revert` automatically when a multi-step configuration update fails partway through.
- **HTTPS & Custom Ports:** Supports HTTPS, custom ports, and optional self-signed certificate trust for local subnets.

---

## Building & Running

<details>
<summary><b>Prerequisites, Quick Run & Release Package Instructions</b></summary>
<br>

### Prerequisites

- **Flutter SDK:** 3.47.1+ (minimum 3.27.0+)
- **Dart SDK:** 3.8.1+
- **JDK:** OpenJDK 21 (17+ supported)
- **Android SDK:** API level 36/37 (`compileSdk 37`, `targetSdk 36`)
- **Xcode:** 15.0+ (optional, for macOS/iOS builds)

### Quick Local Run

```bash
# 1. Clone repository
git clone https://github.com/nightcodex7/yala.git
cd yala

# 2. Install dependencies
flutter pub get

# 3. Check formatting and static analysis
dart format --output=none --set-exit-if-changed .
flutter analyze --fatal-warnings --no-fatal-infos

# 4. Run test suite
flutter test

# 5. Run application on connected device
flutter run
```

### Building Release Packages

- **Android APK (split by ABI):**
  ```bash
  flutter build apk --release --split-per-abi --flavor community
  ```
  *(Outputs architecture-specific APKs for `arm64-v8a`, `armeabi-v7a`, and `x86_64`; pass `--dart-define=FDROID_BUILD=true` for an F-Droid-style FOSS build without GitHub update checks.)*

- **iOS Unsigned IPA (Local / CI):**
  ```bash
  flutter build ios --no-codesign --release
  ```
  *(Or run the manual `.github/workflows/build-ipa.yml` workflow. Pre-built test IPAs are published on [GitHub Releases](https://github.com/nightcodex7/yala/releases/tag/v2.8.10-beta-ipa).)*

</details>

---

## Contributing

Contributions, bug reports, and suggestions are welcome! Please read [CONTRIBUTING.md](CONTRIBUTING.md) before submitting pull requests.

1. Fork this repository on GitHub (`nightcodex7/yala`).
2. Create your feature branch (`git checkout -b feature/your-feature-name`).
3. Commit your changes (`git commit -m 'feat: description of change'`).
4. Push to the branch (`git push origin feature/your-feature-name`).
5. Open a Pull Request.

---

## Disclaimer & Trademarks

> [!NOTE]
> **YALA is an independent, community-developed open-source project. It is not affiliated with, endorsed by, or sponsored by any of the following organizations or projects:**
>
> - **OpenWrt Project** — YALA communicates with OpenWrt-based routers via their published LuCI JSON-RPC and ubus APIs. "OpenWrt" is a registered trademark of the OpenWrt Project.
> - **AdGuard Ltd.** — The AdGuard Home module manages AdGuard Home instances via their published REST API. "AdGuard" and "AdGuard Home" are trademarks of AdGuard Ltd.
> - **WireGuard LLC** — YALA reads WireGuard interface status from the kernel. "WireGuard" is a registered trademark of Jason A. Donenfeld.
> - **Tailscale Inc.** — YALA reads Tailscale status output exposed through the router. "Tailscale" is a trademark of Tailscale Inc.
> - **Cloudflare, Inc.** — YALA reads `cloudflared` tunnel service status. "Cloudflare" is a trademark of Cloudflare, Inc.
> - **NextDNS Inc.** — YALA reads NextDNS integration status from the router. "NextDNS" is a trademark of NextDNS Inc.
> - **Apple Inc.** — iOS, iPadOS, iPhone, iPad are trademarks of Apple Inc.
> - **Google LLC** — Android, Google Play are trademarks of Google LLC.
>
> All product names, logos, brands, trademarks, and registered trademarks are the property of their respective owners and are used here for identification purposes only.

---

## Origin, Attribution & Licensing

> [!IMPORTANT]
> **YALA** is an independent, standalone project originally based on [`cogwheel0/luci-mobile`](https://github.com/cogwheel0/luci-mobile), created and authored by **cogwheel0**.
>
> Since diverging from the original codebase, YALA has been extensively refactored, modernized, and expanded by **@nightcodex7** with new capabilities including dual package managers (`apk` / `opkg`), a complete network diagnostics suite, tablet & foldable responsive layouts, hardware thermal monitoring, atomic rollbacks, and multi-language support.
>
> The complete codebase — including original upstream code and all subsequent modifications — is licensed under the [GNU General Public License v3.0 (GPL-3.0-or-later)](LICENSE).
>
> I express my sincere thanks to **cogwheel0** for creating the original foundation for mobile LuCI management.

> [!NOTE]
> **Licensing Historical Correction:**  
> Early releases of this project were inadvertently published with an Apache-2.0 identifier. That has since been completely corrected. The project is strictly licensed under GPL-3.0-or-later in accordance with the original project's copyleft terms.

### Copyright

- Original work Copyright (C) 2025–2026 cogwheel0.
- Modifications and enhancements Copyright (C) 2026 @nightcodex7.
