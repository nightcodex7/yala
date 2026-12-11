// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

package com.nightcode.luci

enum class LanTransport {
    ETHERNET,
    WIFI,
    VPN,
    CELLULAR,
    OTHER,
}

data class LanNetworkSnapshot(
    val interfaceName: String,
    val transport: LanTransport,
    val isValidated: Boolean,
    val hasInternet: Boolean,
    val localIp: String,
    val prefixLength: Int?,
    val defaultGatewayIpv4: String? = null,
    val dhcpServerIpv4: String? = null,
    val hasIpv6DefaultGateway: Boolean = false,
    val allLocalIpv4s: Set<String> = emptySet(),
)

data class ResolvedLanInfo(
    val localIp: String?,
    val gatewayIp: String?,
    val prefixLength: Int?,
    val interfaceName: String?,
    val transport: String?,
    val isVpnActive: Boolean,
    val isCellularActive: Boolean,
) {
    fun toPlatformMap(): Map<String, Any?> = mapOf(
        "localIp" to localIp,
        "gatewayIp" to gatewayIp,
        "prefixLength" to prefixLength,
        "interfaceName" to interfaceName,
        "transport" to transport,
        "isVpnActive" to isVpnActive,
        "isCellularActive" to isCellularActive,
    )
}

/**
 * Pure Kotlin LAN IPv4 / CIDR / gateway resolver and callback snapshot accumulator.
 *
 * Kept free of Android framework imports so it executes directly on the JVM via JUnit tests.
 */
object LanNetworkResolver {
    fun parseIpv4ToLong(ip: String?): Long? {
        if (ip == null) return null
        val trimmed = ip.trim()
        if (trimmed.isEmpty()) return null
        val parts = trimmed.split('.')
        if (parts.size != 4) return null

        var value = 0L
        for (part in parts) {
            if (part.isEmpty() || part.length > 3) return null
            for (ch in part) {
                if (ch !in '0'..'9') return null
            }
            val octet = part.toIntOrNull() ?: return null
            if (octet !in 0..255) return null
            value = ((value shl 8) or octet.toLong()) and 0xFFFFFFFFL
        }
        return value
    }

    fun longToIpv4(value: Long): String {
        val masked = value and 0xFFFFFFFFL
        val o0 = (masked ushr 24) and 0xFFL
        val o1 = (masked ushr 16) and 0xFFL
        val o2 = (masked ushr 8) and 0xFFL
        val o3 = masked and 0xFFL
        return "$o0.$o1.$o2.$o3"
    }

    fun isRfc1918Ipv4(ip: String?): Boolean {
        val value = parseIpv4ToLong(ip) ?: return false
        val o0 = (value ushr 24) and 0xFFL
        val o1 = (value ushr 16) and 0xFFL
        return o0 == 10L || (o0 == 172L && o1 in 16L..31L) || (o0 == 192L && o1 == 168L)
    }

    fun isLoopbackOrUnspecifiedIpv4(ipLong: Long): Boolean {
        val masked = ipLong and 0xFFFFFFFFL
        if (masked == 0L) return true
        val o0 = (masked ushr 24) and 0xFFL
        return o0 == 127L
    }

    /**
     * Checks whether [candidateLong] lies strictly inside the host range `(network + 1 .. broadcast - 1)`
     * of `[selfLong]/[prefixLength]`.
     */
    fun isIpInSubnet(candidateLong: Long, selfLong: Long, prefixLength: Int?): Boolean {
        if (prefixLength == null || prefixLength !in 1..30) return false
        val mask = ((-1L shl (32 - prefixLength)) and 0xFFFFFFFFL)
        val networkBase = selfLong and mask
        val broadcast = (networkBase or (mask.inv() and 0xFFFFFFFFL)) and 0xFFFFFFFFL
        val cand = candidateLong and 0xFFFFFFFFL
        return cand > networkBase && cand < broadcast
    }

    /**
     * Computes `(ip & mask) + 1` for prefix lengths `1..30`.
     * Prefix `0`, `31`, `32`, and `null` intentionally produce `null` ("no CIDR guess").
     */
    fun computeCidrGatewayIp(localIp: String?, prefixLength: Int?): String? {
        if (prefixLength == null || prefixLength !in 1..30) return null
        val selfLong = parseIpv4ToLong(localIp) ?: return null
        val mask = ((-1L shl (32 - prefixLength)) and 0xFFFFFFFFL)
        val networkBase = selfLong and mask
        val broadcast = (networkBase or (mask.inv() and 0xFFFFFFFFL)) and 0xFFFFFFFFL
        val gatewayLong = (networkBase + 1L) and 0xFFFFFFFFL
        if (gatewayLong >= broadcast || gatewayLong == selfLong) return null
        return longToIpv4(gatewayLong)
    }

    /**
     * Filters and validates an OS-reported gateway candidate against IPv4 validity,
     * IPv6 rejection, loopback/unspecified exclusion, self-IP exclusion (hotspot protection),
     * and device subnet containment (when `prefixLength in 1..30`).
     */
    fun sanitizeGatewayCandidate(
        candidateIp: String?,
        localIp: String?,
        prefixLength: Int?,
        allLocalIpv4s: Set<String> = emptySet(),
    ): String? {
        val candLong = parseIpv4ToLong(candidateIp) ?: return null
        if (isLoopbackOrUnspecifiedIpv4(candLong)) return null

        val selfLong = parseIpv4ToLong(localIp) ?: return null
        if (candLong == selfLong) return null

        for (ownedIp in allLocalIpv4s) {
            val ownedLong = parseIpv4ToLong(ownedIp)
            if (ownedLong != null && ownedLong == candLong) return null
        }

        if (prefixLength != null) {
            if (prefixLength !in 1..30) {
                return null
            }
            if (!isIpInSubnet(candLong, selfLong, prefixLength)) {
                return null
            }
        }

        return longToIpv4(candLong)
    }

    fun selectBestSnapshot(snapshots: List<LanNetworkSnapshot>): LanNetworkSnapshot? {
        val eligible = snapshots.filter { snap ->
            (snap.transport == LanTransport.ETHERNET || snap.transport == LanTransport.WIFI) &&
                parseIpv4ToLong(snap.localIp) != null &&
                !isLoopbackOrUnspecifiedIpv4(parseIpv4ToLong(snap.localIp)!!)
        }
        if (eligible.isEmpty()) return null

        return eligible.sortedWith { a, b ->
            val validatedCmp = b.isValidated.compareTo(a.isValidated)
            if (validatedCmp != 0) return@sortedWith validatedCmp

            val aHasGw = extractUsableGateway(a) != null
            val bHasGw = extractUsableGateway(b) != null
            val gwCmp = bHasGw.compareTo(aHasGw)
            if (gwCmp != 0) return@sortedWith gwCmp

            val privateCmp = isRfc1918Ipv4(b.localIp).compareTo(isRfc1918Ipv4(a.localIp))
            if (privateCmp != 0) return@sortedWith privateCmp

            val transportCmp = transportPriority(b.transport).compareTo(transportPriority(a.transport))
            if (transportCmp != 0) return@sortedWith transportCmp

            val ifaceCmp = a.interfaceName.compareTo(b.interfaceName)
            if (ifaceCmp != 0) return@sortedWith ifaceCmp

            a.localIp.compareTo(b.localIp)
        }.first()
    }

    private fun transportPriority(transport: LanTransport): Int = when (transport) {
        LanTransport.ETHERNET -> 2
        LanTransport.WIFI -> 1
        else -> 0
    }

    fun extractUsableGateway(snapshot: LanNetworkSnapshot): String? {
        val owned = buildSet {
            addAll(snapshot.allLocalIpv4s)
            add(snapshot.localIp)
        }
        val fromRoute = sanitizeGatewayCandidate(
            candidateIp = snapshot.defaultGatewayIpv4,
            localIp = snapshot.localIp,
            prefixLength = snapshot.prefixLength,
            allLocalIpv4s = owned,
        )
        if (fromRoute != null) return fromRoute

        return sanitizeGatewayCandidate(
            candidateIp = snapshot.dhcpServerIpv4,
            localIp = snapshot.localIp,
            prefixLength = snapshot.prefixLength,
            allLocalIpv4s = owned,
        )
    }

    fun resolveFromSnapshots(
        snapshots: List<LanNetworkSnapshot>,
        isVpnActive: Boolean = false,
        isCellularActive: Boolean = false,
    ): ResolvedLanInfo? {
        val best = selectBestSnapshot(snapshots) ?: return if (isVpnActive || isCellularActive) {
            ResolvedLanInfo(
                localIp = null,
                gatewayIp = null,
                prefixLength = null,
                interfaceName = null,
                transport = null,
                isVpnActive = isVpnActive,
                isCellularActive = isCellularActive,
            )
        } else {
            null
        }

        return ResolvedLanInfo(
            localIp = best.localIp,
            gatewayIp = extractUsableGateway(best),
            prefixLength = best.prefixLength,
            interfaceName = best.interfaceName,
            transport = best.transport.name.lowercase(),
            isVpnActive = isVpnActive,
            isCellularActive = isCellularActive,
        )
    }

    /**
     * Thread-safe accumulator pairing `NetworkCallback` capabilities and link properties events
     * without invoking synchronous ConnectivityManager IPC inside callbacks.
     */
    class FallbackCallbackAccumulator(
        private val isVpnActive: Boolean,
        private val isCellularActive: Boolean,
    ) {
        private data class PartialNetworkState(
            var transport: LanTransport? = null,
            var isValidated: Boolean = false,
            var hasInternet: Boolean = false,
            var hasVpnOrCellular: Boolean = false,
            var interfaceName: String? = null,
            var localIp: String? = null,
            var prefixLength: Int? = null,
            var defaultGatewayIpv4: String? = null,
            var dhcpServerIpv4: String? = null,
            var hasIpv6DefaultGateway: Boolean = false,
            var allLocalIpv4s: Set<String> = emptySet(),
        )

        private val byNetworkKey = linkedMapOf<String, PartialNetworkState>()

        @Synchronized
        fun onCapabilities(
            networkKey: String,
            transport: LanTransport,
            isValidated: Boolean,
            hasInternet: Boolean,
            hasVpnOrCellular: Boolean,
        ) {
            val state = byNetworkKey.getOrPut(networkKey) { PartialNetworkState() }
            state.transport = transport
            state.isValidated = isValidated
            state.hasInternet = hasInternet
            state.hasVpnOrCellular = hasVpnOrCellular
        }

        @Synchronized
        fun onLinkProperties(
            networkKey: String,
            interfaceName: String,
            localIp: String?,
            prefixLength: Int?,
            defaultGatewayIpv4: String?,
            dhcpServerIpv4: String?,
            hasIpv6DefaultGateway: Boolean,
            allLocalIpv4s: Set<String>,
        ) {
            val state = byNetworkKey.getOrPut(networkKey) { PartialNetworkState() }
            state.interfaceName = interfaceName
            state.localIp = localIp
            state.prefixLength = prefixLength
            state.defaultGatewayIpv4 = defaultGatewayIpv4
            state.dhcpServerIpv4 = dhcpServerIpv4
            state.hasIpv6DefaultGateway = hasIpv6DefaultGateway
            state.allLocalIpv4s = allLocalIpv4s
        }

        @Synchronized
        fun onLost(networkKey: String) {
            byNetworkKey.remove(networkKey)
        }

        @Synchronized
        fun hasUsableCandidate(): Boolean = currentSnapshots().isNotEmpty()

        @Synchronized
        fun resolve(): ResolvedLanInfo? = resolveFromSnapshots(
            snapshots = currentSnapshots(),
            isVpnActive = isVpnActive,
            isCellularActive = isCellularActive,
        )

        private fun currentSnapshots(): List<LanNetworkSnapshot> {
            return byNetworkKey.values.mapNotNull { st ->
                val tr = st.transport ?: return@mapNotNull null
                if (st.hasVpnOrCellular || (tr != LanTransport.ETHERNET && tr != LanTransport.WIFI)) {
                    return@mapNotNull null
                }
                val ip = st.localIp ?: return@mapNotNull null
                LanNetworkSnapshot(
                    interfaceName = st.interfaceName ?: "",
                    transport = tr,
                    isValidated = st.isValidated,
                    hasInternet = st.hasInternet,
                    localIp = ip,
                    prefixLength = st.prefixLength,
                    defaultGatewayIpv4 = st.defaultGatewayIpv4,
                    dhcpServerIpv4 = st.dhcpServerIpv4,
                    hasIpv6DefaultGateway = st.hasIpv6DefaultGateway,
                    allLocalIpv4s = st.allLocalIpv4s,
                )
            }
        }
    }
}
