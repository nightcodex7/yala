// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

package com.nightcode.luci

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AndroidBridgeCoordinatorsTest {
    @Test
    fun `permission requirement strictly requires BOTH API 37+ and targetSdk 37+`() {
        assertFalse(LocalNetworkPermissionPolicy.isPermissionRequired(sdkInt = 36, targetSdkVersion = 36))
        assertFalse(LocalNetworkPermissionPolicy.isPermissionRequired(sdkInt = 36, targetSdkVersion = 37))
        assertFalse(LocalNetworkPermissionPolicy.isPermissionRequired(sdkInt = 37, targetSdkVersion = 36))
        assertFalse(LocalNetworkPermissionPolicy.isPermissionRequired(sdkInt = 33, targetSdkVersion = 37))
        assertTrue(LocalNetworkPermissionPolicy.isPermissionRequired(sdkInt = 37, targetSdkVersion = 37))
        assertTrue(LocalNetworkPermissionPolicy.isPermissionRequired(sdkInt = 38, targetSdkVersion = 37))
    }

    @Test
    fun `classifyState distinguishes first request, retryable denial, and permanent denial`() {
        // Phase 1 / target 36 always returns NOT_REQUIRED even on Android 17
        assertEquals(
            LanPermissionWireStatus.NOT_REQUIRED,
            LocalNetworkPermissionPolicy.classifyState(
                sdkInt = 37,
                targetSdkVersion = 36,
                isGranted = false,
                shouldShowRationale = false,
                hasRequestedBefore = false,
            ),
        )

        // First launch on target 37 before asking: shouldShowRationale is false -> MUST stay retryable
        assertEquals(
            LanPermissionWireStatus.DENIED_RETRYABLE,
            LocalNetworkPermissionPolicy.classifyState(
                sdkInt = 37,
                targetSdkVersion = 37,
                isGranted = false,
                shouldShowRationale = false,
                hasRequestedBefore = false,
            ),
        )

        // First denial: shouldShowRationale is true -> retryable
        assertEquals(
            LanPermissionWireStatus.DENIED_RETRYABLE,
            LocalNetworkPermissionPolicy.classifyState(
                sdkInt = 37,
                targetSdkVersion = 37,
                isGranted = false,
                shouldShowRationale = true,
                hasRequestedBefore = true,
            ),
        )

        // Repeated / Don't Ask Again denial: requested before & rationale false -> Settings required
        assertEquals(
            LanPermissionWireStatus.DENIED_SETTINGS_REQUIRED,
            LocalNetworkPermissionPolicy.classifyState(
                sdkInt = 37,
                targetSdkVersion = 37,
                isGranted = false,
                shouldShowRationale = false,
                hasRequestedBefore = true,
            ),
        )

        // Granted overrides everything when enforced
        assertEquals(
            LanPermissionWireStatus.GRANTED,
            LocalNetworkPermissionPolicy.classifyState(
                sdkInt = 37,
                targetSdkVersion = 37,
                isGranted = true,
                shouldShowRationale = false,
                hasRequestedBefore = true,
            ),
        )
    }

    @Test
    fun `lan request coordinator coalesces concurrent waiters, resists stale callbacks, and cancels on teardown`() {
        val coord = LanPermissionRequestCoordinator<String>()
        val first = coord.enqueue("caller1")
        val second = coord.enqueue("caller2")

        assertTrue(first.shouldLaunchSystemPrompt)
        assertFalse(second.shouldLaunchSystemPrompt)
        assertEquals(first.generation, second.generation)
        assertTrue(coord.isRequestInFlight)

        // Stale generation cannot settle current waiters
        assertTrue(coord.completeGeneration(first.generation + 99L).isEmpty())
        assertTrue(coord.isRequestInFlight)

        // Valid generation settles all coalesced waiters once
        val settled = coord.completeGeneration(first.generation)
        assertEquals(listOf("caller1", "caller2"), settled)
        assertFalse(coord.isRequestInFlight)

        // Teardown cancels in-flight waiters and bumps generation so late callbacks are ignored
        val next = coord.enqueue("caller3")
        val cancelled = coord.cancelAll()
        assertEquals(listOf("caller3"), cancelled)
        assertFalse(coord.isRequestInFlight)
        assertTrue(coord.completeGeneration(next.generation).isEmpty())
    }

    @Test
    fun `biometric coordinator rejects overlap, settles queued fallback on teardown, and ignores late callbacks`() {
        val bio = BiometricSessionCoordinator()
        val token1 = bio.tryStart()
        assertNotNull(token1)
        assertNull(bio.tryStart())

        // Schedule queued DEVICE_CREDENTIAL fallback
        assertTrue(bio.markFallbackScheduled(token1!!))
        assertTrue(bio.isAwaitingFallbackDispatch)
        assertFalse(bio.canStartCredentialFallback(token1))

        // If Activity tears down while fallback runnable is queued, settle exactly once
        val teardownToken = bio.takeUnsettledTokenForTeardown()
        assertEquals(token1, teardownToken)
        assertTrue(bio.trySettle(teardownToken!!))
        assertFalse(bio.trySettle(token1))
        assertFalse(bio.isInProgress)

        // Queued runnable later wakes up -> sees consumed=false and cannot launch or settle again
        assertFalse(bio.consumeFallbackLaunch(token1))

        // New request gets a fresh token cleanly
        val token2 = bio.tryStart()
        assertNotNull(token2)
        assertTrue(token2!! > token1)
        // Old token cannot interfere with new session
        assertFalse(bio.trySettle(token1))
        assertTrue(bio.isInProgress)

        // stopAuthentication while awaiting fallback settles directly
        assertTrue(bio.markFallbackScheduled(token2))
        val stopToken = bio.tokenToSettleDirectlyOnStop(hasLivePrompt = true)
        assertEquals(token2, stopToken)
        assertTrue(bio.trySettle(stopToken!!))
        assertNull(bio.takeUnsettledTokenForTeardown())
    }
}
