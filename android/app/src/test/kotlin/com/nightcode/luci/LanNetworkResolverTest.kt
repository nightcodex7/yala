// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

package com.nightcode.luci

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LanNetworkResolverTest {
    @Test
    fun `unsigned IPv4 parsing validates octets and masks`() {
        assertEquals(0xAC10052AL, LanNetworkResolver.parseIpv4ToLong("172.16.5.42"))
        assertEquals("172.16.0.1", LanNetworkResolver.computeCidrGatewayIp("172.16.5.42", 16))
        assertEquals("192.168.1.129", LanNetworkResolver.computeCidrGatewayIp("192.168.1.130", 25))
        assertEquals("10.0.0.1", LanNetworkResolver.computeCidrGatewayIp("10.240.12.99", 8))

        assertNull(LanNetworkResolver.parseIpv4ToLong("256.1.1.1"))
        assertNull(LanNetworkResolver.parseIpv4ToLong("192.168.1.-1"))
        assertNull(LanNetworkResolver.parseIpv4ToLong("192.168.1"))
        assertNull(LanNetworkResolver.parseIpv4ToLong("fe80::1"))
    }

    @Test
    fun `prefixes 0 31 32 and null produce no CIDR guess`() {
        assertNull(LanNetworkResolver.computeCidrGatewayIp("192.168.1.42", 0))
        assertNull(LanNetworkResolver.computeCidrGatewayIp("192.168.1.42", 31))
        assertNull(LanNetworkResolver.computeCidrGatewayIp("192.168.1.42", 32))
        assertNull(LanNetworkResolver.computeCidrGatewayIp("192.168.1.42", null))
    }

    @Test
    fun `sanitizeGatewayCandidate rejects self IP out-of-subnet gateway and IPv6`() {
        // Hotspot self-IP must never be returned as gateway
        assertNull(
            LanNetworkResolver.sanitizeGatewayCandidate(
                candidateIp = "192.168.43.1",
                localIp = "192.168.43.1",
                prefixLength = 24,
                allLocalIpv4s = setOf("192.168.43.1", "10.0.0.2"),
            ),
        )
        assertNull(
            LanNetworkResolver.sanitizeGatewayCandidate(
                candidateIp = "10.0.0.2",
                localIp = "192.168.43.5",
                prefixLength = 24,
                allLocalIpv4s = setOf("192.168.43.5", "10.0.0.2"),
            ),
        )

        // Native gateway outside device subnet (/24 or /25) must be ignored
        assertNull(
            LanNetworkResolver.sanitizeGatewayCandidate(
                candidateIp = "10.0.0.1",
                localIp = "192.168.10.42",
                prefixLength = 24,
            ),
        )
        assertNull(
            LanNetworkResolver.sanitizeGatewayCandidate(
                candidateIp = "192.168.1.1",
                localIp = "192.168.1.130",
                prefixLength = 25,
            ),
        )

        // IPv6-only / loopback / unspecified ignored
        assertNull(
            LanNetworkResolver.sanitizeGatewayCandidate(
                candidateIp = "fe80::1",
                localIp = "192.168.1.42",
                prefixLength = 24,
            ),
        )
        assertNull(
            LanNetworkResolver.sanitizeGatewayCandidate(
                candidateIp = "127.0.0.1",
                localIp = "127.0.0.2",
                prefixLength = 8,
            ),
        )

        // In-subnet gateway passes cleanly
        assertEquals(
            "172.16.0.1",
            LanNetworkResolver.sanitizeGatewayCandidate(
                candidateIp = "172.16.0.1",
                localIp = "172.16.5.42",
                prefixLength = 16,
            ),
        )
    }

    @Test
    fun `deterministic selection prefers Ethernet over Wi-Fi when both active`() {
        val wifi = LanNetworkSnapshot(
            interfaceName = "wlan0",
            transport = LanTransport.WIFI,
            isValidated = true,
            hasInternet = true,
            localIp = "192.168.1.42",
            prefixLength = 24,
            defaultGatewayIpv4 = "192.168.1.1",
        )
        val ethernet = LanNetworkSnapshot(
            interfaceName = "eth0",
            transport = LanTransport.ETHERNET,
            isValidated = true,
            hasInternet = true,
            localIp = "172.16.5.42",
            prefixLength = 16,
            defaultGatewayIpv4 = "172.16.0.1",
        )

        val resolvedA = LanNetworkResolver.resolveFromSnapshots(listOf(wifi, ethernet))
        val resolvedB = LanNetworkResolver.resolveFromSnapshots(listOf(ethernet, wifi))
        assertEquals("eth0", resolvedA?.interfaceName)
        assertEquals("ethernet", resolvedA?.transport)
        assertEquals("172.16.0.1", resolvedA?.gatewayIp)
        assertEquals(resolvedA, resolvedB)
    }

    @Test
    fun `fallback callback accumulator pairs events filters VPN and preserves flags on timeout`() {
        val acc = LanNetworkResolver.FallbackCallbackAccumulator(
            isVpnActive = true,
            isCellularActive = false,
        )
        assertFalse(acc.hasUsableCandidate())

        // VPN event must be ignored even if link properties arrive
        acc.onCapabilities(
            networkKey = "net-vpn",
            transport = LanTransport.VPN,
            isValidated = true,
            hasInternet = true,
            hasVpnOrCellular = true,
        )
        acc.onLinkProperties(
            networkKey = "net-vpn",
            interfaceName = "tun0",
            localIp = "10.8.0.2",
            prefixLength = 24,
            defaultGatewayIpv4 = "10.8.0.1",
            dhcpServerIpv4 = null,
            hasIpv6DefaultGateway = false,
            allLocalIpv4s = setOf("10.8.0.2"),
        )
        assertFalse(acc.hasUsableCandidate())
        // Timeout state still preserves isVpnActive=true with null gateway/ip
        val timeoutResolved = acc.resolve()
        assertTrue(timeoutResolved?.isVpnActive == true)
        assertNull(timeoutResolved?.localIp)

        // Underlying offline Wi-Fi arrives in two callback steps (capabilities then linkProperties)
        acc.onCapabilities(
            networkKey = "net-wifi",
            transport = LanTransport.WIFI,
            isValidated = false,
            hasInternet = false,
            hasVpnOrCellular = false,
        )
        acc.onLinkProperties(
            networkKey = "net-wifi",
            interfaceName = "wlan0",
            localIp = "172.16.8.20",
            prefixLength = 16,
            defaultGatewayIpv4 = "172.16.0.1",
            dhcpServerIpv4 = null,
            hasIpv6DefaultGateway = false,
            allLocalIpv4s = setOf("172.16.8.20"),
        )
        assertTrue(acc.hasUsableCandidate())

        val resolved = acc.resolve()
        assertEquals("172.16.8.20", resolved?.localIp)
        assertEquals("172.16.0.1", resolved?.gatewayIp)
        assertEquals(16, resolved?.prefixLength)
        assertTrue(resolved?.isVpnActive == true)
    }
}
