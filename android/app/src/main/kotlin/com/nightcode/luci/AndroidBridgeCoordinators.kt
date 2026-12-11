// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

package com.nightcode.luci

/**
 * Pure Kotlin policy & lifecycle coordinators for Android permission and biometric
 * method-channel bridges.
 *
 * Kept free of Android framework imports so all state transitions execute directly
 * under JVM unit tests.
 */
enum class LanPermissionWireStatus(val wireValue: String, val isAllowed: Boolean) {
    NOT_REQUIRED("notRequired", true),
    GRANTED("granted", true),
    DENIED_RETRYABLE("deniedRetryable", false),
    DENIED_SETTINGS_REQUIRED("deniedSettingsRequired", false),
    CANCELLED("cancelled", false),
}

object LocalNetworkPermissionPolicy {
    const val ANDROID_17_API_LEVEL = 37

    /**
     * Android enforces ACCESS_LOCAL_NETWORK only when running on Android 17+ (API 37+)
     * AND the app targets API 37+. Apps targeting 36 or lower receive implicit LAN access
     * via INTERNET and must neither declare nor request ACCESS_LOCAL_NETWORK.
     */
    fun isPermissionRequired(sdkInt: Int, targetSdkVersion: Int): Boolean {
        return sdkInt >= ANDROID_17_API_LEVEL && targetSdkVersion >= ANDROID_17_API_LEVEL
    }

    fun classifyState(
        sdkInt: Int,
        targetSdkVersion: Int,
        isGranted: Boolean,
        shouldShowRationale: Boolean,
        hasRequestedBefore: Boolean,
    ): LanPermissionWireStatus {
        if (!isPermissionRequired(sdkInt, targetSdkVersion)) {
            return LanPermissionWireStatus.NOT_REQUIRED
        }
        if (isGranted) {
            return LanPermissionWireStatus.GRANTED
        }
        if (!hasRequestedBefore) {
            // Android reports shouldShowRequestPermissionRationale == false prior to any request.
            return LanPermissionWireStatus.DENIED_RETRYABLE
        }
        return if (shouldShowRationale) {
            LanPermissionWireStatus.DENIED_RETRYABLE
        } else {
            LanPermissionWireStatus.DENIED_SETTINGS_REQUIRED
        }
    }
}

/**
 * Coordinates single-flight Android LAN permission requests so concurrent callers
 * coalesce onto one active prompt, stale callbacks are ignored, and Activity
 * teardown settles every waiter cleanly once.
 */
class LanPermissionRequestCoordinator<T> {
    private var generation: Long = 0L
    private var inFlight: Boolean = false
    private val waiters: MutableList<T> = mutableListOf()

    data class EnqueueDecision(
        val generation: Long,
        val shouldLaunchSystemPrompt: Boolean,
    )

    val isRequestInFlight: Boolean
        get() = inFlight

    val activeGeneration: Long
        get() = generation

    fun enqueue(waiter: T): EnqueueDecision {
        waiters.add(waiter)
        return if (!inFlight) {
            inFlight = true
            generation += 1L
            EnqueueDecision(generation = generation, shouldLaunchSystemPrompt = true)
        } else {
            EnqueueDecision(generation = generation, shouldLaunchSystemPrompt = false)
        }
    }

    fun completeGeneration(expectedGeneration: Long): List<T> {
        if (!inFlight || expectedGeneration != generation) {
            return emptyList()
        }
        return drainAll()
    }

    fun cancelAll(): List<T> {
        if (!inFlight && waiters.isEmpty()) {
            return emptyList()
        }
        generation += 1L
        return drainAll()
    }

    private fun drainAll(): List<T> {
        inFlight = false
        if (waiters.isEmpty()) {
            return emptyList()
        }
        val drained = waiters.toList()
        waiters.clear()
        return drained
    }
}

/**
 * Explicit session-owner state machine for native Android BiometricPrompt flows.
 *
 * Prevents concurrent prompts, ensures each request settles its MethodChannel.Result
 * at most once, and cleanly handles queued DEVICE_CREDENTIAL fallback vs Activity teardown.
 */
class BiometricSessionCoordinator {
    private var nextToken: Long = 1L
    private var currentToken: Long = 0L
    private var inProgress: Boolean = false
    private var completed: Boolean = false
    private var retriedWithCredentialOnly: Boolean = false
    private var awaitingFallbackDispatch: Boolean = false

    val isInProgress: Boolean
        get() = inProgress

    val activeToken: Long
        get() = currentToken

    val hasRetriedWithCredentialOnly: Boolean
        get() = retriedWithCredentialOnly

    val isAwaitingFallbackDispatch: Boolean
        get() = awaitingFallbackDispatch

    fun tryStart(): Long? {
        if (inProgress) {
            return null
        }
        val token = nextToken++
        currentToken = token
        inProgress = true
        completed = false
        retriedWithCredentialOnly = false
        awaitingFallbackDispatch = false
        return token
    }

    fun canStartCredentialFallback(token: Long): Boolean {
        return inProgress && !completed && token == currentToken && !retriedWithCredentialOnly
    }

    fun markFallbackScheduled(token: Long): Boolean {
        if (!canStartCredentialFallback(token)) {
            return false
        }
        retriedWithCredentialOnly = true
        awaitingFallbackDispatch = true
        return true
    }

    fun consumeFallbackLaunch(token: Long): Boolean {
        if (!inProgress || completed || token != currentToken) {
            return false
        }
        awaitingFallbackDispatch = false
        return true
    }

    fun trySettle(token: Long): Boolean {
        if (!inProgress || completed || token != currentToken) {
            return false
        }
        completed = true
        inProgress = false
        awaitingFallbackDispatch = false
        return true
    }

    /**
     * Called when Dart invokes `stopAuthentication`.
     * Returns a settleable token if no live prompt can receive `cancelAuthentication()`
     * (for instance while a posted DEVICE_CREDENTIAL fallback is pending dispatch).
     */
    fun tokenToSettleDirectlyOnStop(hasLivePrompt: Boolean): Long? {
        if (!inProgress || completed) {
            return null
        }
        if (awaitingFallbackDispatch || !hasLivePrompt) {
            return currentToken
        }
        return null
    }

    /**
     * Called on Activity teardown (`onDestroy` / engine detachment).
     * Returns the still-open session token if Dart has not yet received a terminal outcome.
     */
    fun takeUnsettledTokenForTeardown(): Long? {
        if (!inProgress || completed || currentToken == 0L) {
            return null
        }
        return currentToken
    }
}
