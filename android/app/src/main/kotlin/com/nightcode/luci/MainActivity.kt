// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

package com.nightcode.luci

import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import android.app.KeyguardManager
import android.content.Context
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import java.net.Inet4Address
import java.net.Inet6Address
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterFragmentActivity() {
    private val PERMISSION_CHANNEL = "com.nightcode.luci/local_network_permission"
    private val LIFECYCLE_CHANNEL = "com.nightcode.luci/app_lifecycle"
    private val BIOMETRIC_CHANNEL = "com.nightcode.luci/biometric_guard"
    private val SECURITY_CHANNEL = "com.nightcode.luci/app_security"
    private val NETWORK_INFO_CHANNEL = "com.nightcode.luci/network_info"
    private val SECURITY_PREFS_NAME = "yala_app_security_prefs"
    private val KEY_FLAG_SECURE_ENABLED = "flag_secure_enabled"
    private val KEY_LAN_PERMISSION_REQUESTED = "lan_permission_requested_v1"
    private val ACCESS_LOCAL_NETWORK_PERMISSION = "android.permission.ACCESS_LOCAL_NETWORK"

    private data class PendingLanWaiter(
        val result: MethodChannel.Result,
        val detailed: Boolean,
    )

    private val lanRequestCoordinator = LanPermissionRequestCoordinator<PendingLanWaiter>()
    private val biometricCoordinator = BiometricSessionCoordinator()

    private var activeBiometricPrompt: BiometricPrompt? = null
    private var activeBiometricSettler: ((String, String?, Int) -> Unit)? = null
    private var activeBiometricFailedTouches: Int = 0
    private var activeBiometricToken: Long = 0L

    private val localNetworkPermissionLauncher: ActivityResultLauncher<String> =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { isGrantedCallback ->
            onLocalNetworkPermissionLauncherResult(isGrantedCallback)
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        // Apply cached FLAG_SECURE state before the first Flutter frame renders (default false).
        applyFlagSecure(isFlagSecureEnabledCached())

        // Unlock high refresh rate (90Hz/120Hz/144Hz) for ultra-smooth 120fps scrolling
        unlockHighRefreshRate()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LIFECYCLE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "exitApp" -> {
                    try {
                        moveTaskToBack(true)
                        finish()
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("EXIT_ERROR", e.message, null)
                    }
                }
                "moveTaskToBack" -> {
                    try {
                        val moved = moveTaskToBack(true)
                        result.success(moved)
                    } catch (e: Exception) {
                        result.error("MOVE_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PERMISSION_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "checkLocalNetworkPermission" -> {
                    val status = classifyLocalNetworkPermissionState()
                    result.success(status.isAllowed)
                }
                "getLocalNetworkPermissionState" -> {
                    val status = classifyLocalNetworkPermissionState()
                    result.success(buildLanStatePayload(status))
                }
                "requestLocalNetworkPermission" -> {
                    handleLocalNetworkPermissionRequest(result, detailed = false)
                }
                "requestLocalNetworkPermissionDetailed" -> {
                    handleLocalNetworkPermissionRequest(result, detailed = true)
                }
                "openAppSettings" -> {
                    try {
                        val intent = android.content.Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                            data = android.net.Uri.fromParts("package", packageName, null)
                            addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SETTINGS_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BIOMETRIC_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "checkBiometricAvailability" -> {
                    result.success(checkBiometricAvailabilityNative())
                }
                "authenticateBiometric" -> {
                    val reason = (call.argument<String>("reason") ?: "").trim().ifEmpty {
                        "Verify your identity to continue"
                    }
                    val signInTitle = (call.argument<String>("signInTitle") ?: "").trim().ifEmpty {
                        "Biometric Verification"
                    }
                    val signInHint = (call.argument<String>("signInHint") ?: "").trim()
                    val cancelButton = (call.argument<String>("cancelButton") ?: "").trim().ifEmpty {
                        "Cancel"
                    }
                    val biometricOnly = call.argument<Boolean>("biometricOnly") ?: false
                    val sensitiveTransaction = call.argument<Boolean>("sensitiveTransaction") ?: true
                    val maxFailedTouches = (call.argument<Int>("maxFailedTouches") ?: 4).let {
                        if (it > 0) it else 4
                    }
                    authenticateBiometricNative(
                        reason = reason,
                        signInTitle = signInTitle,
                        signInHint = signInHint,
                        cancelButton = cancelButton,
                        biometricOnly = biometricOnly,
                        sensitiveTransaction = sensitiveTransaction,
                        maxFailedTouches = maxFailedTouches,
                        result = result
                    )
                }
                "stopAuthentication" -> {
                    try {
                        val prompt = activeBiometricPrompt
                        val directToken = biometricCoordinator.tokenToSettleDirectlyOnStop(
                            hasLivePrompt = prompt != null
                        )
                        if (directToken != null && directToken == activeBiometricToken) {
                            activeBiometricSettler?.invoke(
                                "systemCanceled",
                                "Biometric verification was stopped.",
                                activeBiometricFailedTouches
                            )
                        }
                        prompt?.cancelAuthentication()
                        result.success(true)
                    } catch (_: Exception) {
                        val teardownToken = biometricCoordinator.takeUnsettledTokenForTeardown()
                        if (teardownToken != null && teardownToken == activeBiometricToken) {
                            activeBiometricSettler?.invoke(
                                "systemCanceled",
                                "Biometric verification was stopped.",
                                activeBiometricFailedTouches
                            )
                        }
                        activeBiometricPrompt = null
                        result.success(false)
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SECURITY_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "setFlagSecureEnabled" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    runOnUiThread {
                        result.success(setFlagSecureState(enabled))
                    }
                }
                "isFlagSecureEnabled" -> {
                    result.success(isFlagSecureActive())
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NETWORK_INFO_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getActiveLanInfo" -> getActiveLanInfoNative(result)
                else -> result.notImplemented()
            }
        }
    }

    private fun extractTransport(caps: NetworkCapabilities): LanTransport {
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) -> LanTransport.VPN
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> LanTransport.CELLULAR
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> LanTransport.ETHERNET
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> LanTransport.WIFI
            else -> LanTransport.OTHER
        }
    }

    private fun extractSnapshot(caps: NetworkCapabilities, lp: LinkProperties): LanNetworkSnapshot? {
        val transport = extractTransport(caps)
        val ipv4Links = lp.linkAddresses.mapNotNull { linkAddr ->
            val addr = linkAddr.address
            if (addr is Inet4Address && !addr.isLoopbackAddress && !addr.isAnyLocalAddress) {
                linkAddr to addr.hostAddress
            } else {
                null
            }
        }
        val primary = ipv4Links.firstOrNull { pair ->
            val ip = pair.second
            ip != null && LanNetworkResolver.parseIpv4ToLong(ip) != null
        } ?: return null

        val localIp = primary.second ?: return null
        val prefixLen = primary.first.prefixLength.takeIf { it in 0..32 }
        val allLocalIps = ipv4Links.mapNotNull { it.second }.toSet()

        var defaultGatewayIpv4: String? = null
        var hasIpv6DefaultGateway = false
        for (route in lp.routes) {
            val isDefault = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                route.isDefaultRoute || (route.destination.address is Inet4Address && route.destination.prefixLength == 0)
            } else {
                route.isDefaultRoute
            }
            if (!isDefault) continue
            val hasGw = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) route.hasGateway() else route.gateway != null
            if (!hasGw) continue
            val gw = route.gateway ?: continue
            if (gw is Inet4Address && !gw.isAnyLocalAddress && !gw.isLoopbackAddress) {
                if (defaultGatewayIpv4 == null) {
                    defaultGatewayIpv4 = gw.hostAddress
                }
            } else if (gw is Inet6Address && !gw.isAnyLocalAddress && !gw.isLoopbackAddress) {
                hasIpv6DefaultGateway = true
            }
        }

        val dhcpServerIpv4 = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            lp.dhcpServerAddress?.takeIf {
                !it.isAnyLocalAddress && !it.isLoopbackAddress
            }?.hostAddress
        } else {
            null
        }

        return LanNetworkSnapshot(
            interfaceName = lp.interfaceName ?: "",
            transport = transport,
            isValidated = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
            hasInternet = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET),
            localIp = localIp,
            prefixLength = prefixLen,
            defaultGatewayIpv4 = defaultGatewayIpv4,
            dhcpServerIpv4 = dhcpServerIpv4,
            hasIpv6DefaultGateway = hasIpv6DefaultGateway,
            allLocalIpv4s = allLocalIps,
        )
    }

    private fun getActiveLanInfoNative(result: MethodChannel.Result) {
        val mainHandler = Handler(Looper.getMainLooper())
        val completed = AtomicBoolean(false)

        fun postResultOnce(payload: Map<String, Any?>?) {
            if (completed.compareAndSet(false, true)) {
                mainHandler.post {
                    try {
                        result.success(payload)
                    } catch (_: Exception) {
                    }
                }
            }
        }

        try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            if (cm == null) {
                postResultOnce(null)
                return
            }

            val activeNet = cm.activeNetwork
            val activeCaps = if (activeNet != null) cm.getNetworkCapabilities(activeNet) else null
            val activeLinks = if (activeNet != null) cm.getLinkProperties(activeNet) else null
            val isVpnActive = activeCaps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
            val isCellularActive = activeCaps?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true

            // Fast path: non-VPN, non-cellular active LAN interface available immediately
            if (!isVpnActive && !isCellularActive && activeCaps != null && activeLinks != null) {
                val snap = extractSnapshot(activeCaps, activeLinks)
                if (snap != null) {
                    val resolved = LanNetworkResolver.resolveFromSnapshots(
                        snapshots = listOf(snap),
                        isVpnActive = false,
                        isCellularActive = false,
                    )
                    postResultOnce(resolved?.toPlatformMap())
                    return
                }
            }

            // Fallback path (~500 ms bound): activeNetwork is null, VPN, or Cellular (e.g., offline OpenWrt LAN)
            val request = NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .addTransportType(NetworkCapabilities.TRANSPORT_ETHERNET)
                .build()

            val accumulator = LanNetworkResolver.FallbackCallbackAccumulator(
                isVpnActive = isVpnActive,
                isCellularActive = isCellularActive,
            )

            lateinit var callback: ConnectivityManager.NetworkCallback
            fun finishFallback() {
                if (!completed.compareAndSet(false, true)) return
                var payload: Map<String, Any?>? = null
                try {
                    payload = accumulator.resolve()?.toPlatformMap()
                } catch (_: Exception) {
                    payload = null
                } finally {
                    try {
                        cm.unregisterNetworkCallback(callback)
                    } catch (_: Exception) {
                    }
                }
                mainHandler.post {
                    try {
                        result.success(payload)
                    } catch (_: Exception) {
                    }
                }
            }

            val settleScheduled = AtomicBoolean(false)
            callback = object : ConnectivityManager.NetworkCallback() {
                override fun onCapabilitiesChanged(network: Network, networkCapabilities: NetworkCapabilities) {
                    try {
                        val tr = extractTransport(networkCapabilities)
                        accumulator.onCapabilities(
                            networkKey = network.toString(),
                            transport = tr,
                            isValidated = networkCapabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED),
                            hasInternet = networkCapabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET),
                            hasVpnOrCellular = tr == LanTransport.VPN || tr == LanTransport.CELLULAR,
                        )
                        if (accumulator.hasUsableCandidate() && settleScheduled.compareAndSet(false, true)) {
                            mainHandler.postDelayed({ finishFallback() }, 80L)
                        }
                    } catch (_: Exception) {
                    }
                }

                override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                    try {
                        val ipv4Links = linkProperties.linkAddresses.mapNotNull { linkAddr ->
                            val addr = linkAddr.address
                            if (addr is Inet4Address && !addr.isLoopbackAddress && !addr.isAnyLocalAddress) {
                                linkAddr to addr.hostAddress
                            } else {
                                null
                            }
                        }
                        val primary = ipv4Links.firstOrNull { pair ->
                            val ip = pair.second
                            ip != null && LanNetworkResolver.parseIpv4ToLong(ip) != null
                        }
                        var gwIpv4: String? = null
                        var hasV6 = false
                        for (route in linkProperties.routes) {
                            val isDefault = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                route.isDefaultRoute || (route.destination.address is Inet4Address && route.destination.prefixLength == 0)
                            } else {
                                route.isDefaultRoute
                            }
                            if (!isDefault) continue
                            val hasGw = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) route.hasGateway() else route.gateway != null
                            if (!hasGw) continue
                            val gw = route.gateway ?: continue
                            if (gw is Inet4Address && !gw.isAnyLocalAddress && !gw.isLoopbackAddress) {
                                if (gwIpv4 == null) gwIpv4 = gw.hostAddress
                            } else if (gw is Inet6Address && !gw.isAnyLocalAddress && !gw.isLoopbackAddress) {
                                hasV6 = true
                            }
                        }
                        val dhcpIpv4 = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            linkProperties.dhcpServerAddress?.takeIf {
                                !it.isAnyLocalAddress && !it.isLoopbackAddress
                            }?.hostAddress
                        } else {
                            null
                        }
                        accumulator.onLinkProperties(
                            networkKey = network.toString(),
                            interfaceName = linkProperties.interfaceName ?: "",
                            localIp = primary?.second,
                            prefixLength = primary?.first?.prefixLength?.takeIf { it in 0..32 },
                            defaultGatewayIpv4 = gwIpv4,
                            dhcpServerIpv4 = dhcpIpv4,
                            hasIpv6DefaultGateway = hasV6,
                            allLocalIpv4s = ipv4Links.mapNotNull { it.second }.toSet(),
                        )
                        if (accumulator.hasUsableCandidate() && settleScheduled.compareAndSet(false, true)) {
                            mainHandler.postDelayed({ finishFallback() }, 80L)
                        }
                    } catch (_: Exception) {
                    }
                }

                override fun onLost(network: Network) {
                    try {
                        accumulator.onLost(network.toString())
                    } catch (_: Exception) {
                    }
                }
            }

            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    cm.registerNetworkCallback(request, callback, mainHandler)
                } else {
                    cm.registerNetworkCallback(request, callback)
                }
            } catch (_: Exception) {
                try {
                    cm.unregisterNetworkCallback(callback)
                } catch (_: Exception) {
                }
                postResultOnce(accumulator.resolve()?.toPlatformMap())
                return
            }

            mainHandler.postDelayed({ finishFallback() }, 500L)
        } catch (_: Exception) {
            postResultOnce(null)
        }
    }

    private fun hasDeviceCredentialNative(biometricManager: BiometricManager): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                biometricManager.canAuthenticate(BiometricManager.Authenticators.DEVICE_CREDENTIAL) ==
                    BiometricManager.BIOMETRIC_SUCCESS
            } else {
                val keyguardManager = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
                keyguardManager?.isDeviceSecure == true
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun checkBiometricAvailabilityNative(): Map<String, Any> {
        val biometricManager = BiometricManager.from(this)
        val weakOrStrong = BiometricManager.Authenticators.BIOMETRIC_WEAK or
            BiometricManager.Authenticators.BIOMETRIC_STRONG
        val bioStatus = biometricManager.canAuthenticate(weakOrStrong)
        val hasStrong = biometricManager.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
            BiometricManager.BIOMETRIC_SUCCESS
        val hasWeak = biometricManager.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_WEAK) ==
            BiometricManager.BIOMETRIC_SUCCESS
        val hasHardware = bioStatus != BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE
        val hasEnrolled = bioStatus == BiometricManager.BIOMETRIC_SUCCESS
        val hasDeviceCredential = hasDeviceCredentialNative(biometricManager)
        val isDeviceSupported = hasEnrolled || hasDeviceCredential

        val statusCode = when {
            hasEnrolled -> "success"
            hasDeviceCredential -> "deviceCredentialOnly"
            bioStatus == BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE -> "biometricHardwareTemporarilyUnavailable"
            bioStatus == BiometricManager.BIOMETRIC_ERROR_SECURITY_UPDATE_REQUIRED -> "deviceError"
            else -> "noCredentialsSet"
        }

        return mapOf(
            "canCheckBiometrics" to hasHardware,
            "isDeviceSupported" to isDeviceSupported,
            "hasStrong" to hasStrong,
            "hasWeak" to hasWeak,
            "hasEnrolled" to hasEnrolled,
            "hasDeviceCredential" to hasDeviceCredential,
            "statusCode" to statusCode
        )
    }

    private fun authenticateBiometricNative(
        reason: String,
        signInTitle: String,
        signInHint: String,
        cancelButton: String,
        biometricOnly: Boolean,
        sensitiveTransaction: Boolean,
        maxFailedTouches: Int,
        result: MethodChannel.Result
    ) {
        val token = biometricCoordinator.tryStart()
        if (token == null) {
            result.success(
                mapOf(
                    "code" to "authInProgress",
                    "message" to "An authentication prompt is already in progress.",
                    "failedTouches" to 0
                )
            )
            return
        }

        val biometricManager = BiometricManager.from(this)
        val weakOrStrong = BiometricManager.Authenticators.BIOMETRIC_WEAK or
            BiometricManager.Authenticators.BIOMETRIC_STRONG
        val bioStatus = biometricManager.canAuthenticate(weakOrStrong)
        val hasEnrolledBiometrics = bioStatus == BiometricManager.BIOMETRIC_SUCCESS
        val hasDeviceCredential = hasDeviceCredentialNative(biometricManager)
        val allowCredentials = !biometricOnly && hasDeviceCredential

        if (!hasEnrolledBiometrics && !allowCredentials) {
            biometricCoordinator.trySettle(token)
            val code = if (!biometricOnly && !hasDeviceCredential) {
                "noCredentialsSet"
            } else {
                when (bioStatus) {
                    BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE -> "noBiometricHardware"
                    BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> "noBiometricsEnrolled"
                    BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE -> "biometricHardwareTemporarilyUnavailable"
                    BiometricManager.BIOMETRIC_ERROR_SECURITY_UPDATE_REQUIRED -> "deviceError"
                    else -> "unknownError"
                }
            }
            result.success(mapOf("code" to code, "failedTouches" to 0))
            return
        }

        activeBiometricToken = token
        activeBiometricFailedTouches = 0
        var cancelledByTouchLimit = false
        val startingWithBiometrics = hasEnrolledBiometrics

        fun finishOnce(code: String, message: String? = null, touches: Int = activeBiometricFailedTouches) {
            if (!biometricCoordinator.trySettle(token)) return
            activeBiometricPrompt = null
            if (activeBiometricToken == token) {
                activeBiometricSettler = null
                activeBiometricToken = 0L
            }
            val payload = HashMap<String, Any>()
            payload["code"] = code
            payload["failedTouches"] = touches
            if (message != null) {
                payload["message"] = message
            }
            try {
                result.success(payload)
            } catch (_: Exception) {
                // Channel already detached during Activity/Engine teardown
            }
        }
        activeBiometricSettler = ::finishOnce

        fun buildPromptInfo(forceDeviceCredentialOnly: Boolean): BiometricPrompt.PromptInfo {
            val builder = BiometricPrompt.PromptInfo.Builder()
                .setTitle(signInTitle)
                .setDescription(reason)
                .setConfirmationRequired(sensitiveTransaction)

            if (signInHint.isNotEmpty()) {
                builder.setSubtitle(signInHint)
            }

            val allowedAuthenticators = when {
                forceDeviceCredentialOnly && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R ->
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL
                allowCredentials && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R ->
                    if (hasEnrolledBiometrics) {
                        weakOrStrong or BiometricManager.Authenticators.DEVICE_CREDENTIAL
                    } else {
                        BiometricManager.Authenticators.DEVICE_CREDENTIAL
                    }
                allowCredentials ->
                    BiometricManager.Authenticators.BIOMETRIC_WEAK or
                        BiometricManager.Authenticators.DEVICE_CREDENTIAL
                else -> weakOrStrong
            }

            builder.setAllowedAuthenticators(allowedAuthenticators)
            if ((allowedAuthenticators and BiometricManager.Authenticators.DEVICE_CREDENTIAL) == 0) {
                builder.setNegativeButtonText(cancelButton)
            }
            return builder.build()
        }

        try {
            val promptInfo = buildPromptInfo(forceDeviceCredentialOnly = false)
            val prompt = BiometricPrompt(
                this,
                ContextCompat.getMainExecutor(this),
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(authResult: BiometricPrompt.AuthenticationResult) {
                        finishOnce("success", null, activeBiometricFailedTouches)
                    }

                    override fun onAuthenticationFailed() {
                        if (!biometricCoordinator.isInProgress || biometricCoordinator.activeToken != token) return
                        activeBiometricFailedTouches++
                        if (!allowCredentials && maxFailedTouches > 0 && activeBiometricFailedTouches >= maxFailedTouches) {
                            cancelledByTouchLimit = true
                            val promptToCancel = activeBiometricPrompt
                            finishOnce(
                                "touchLimitReached",
                                "Biometric attempt limit reached before OS lockout.",
                                activeBiometricFailedTouches
                            )
                            try {
                                promptToCancel?.cancelAuthentication()
                            } catch (_: Exception) {
                            }
                        }
                    }

                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                        if (!biometricCoordinator.isInProgress || biometricCoordinator.activeToken != token) return
                        if (cancelledByTouchLimit) {
                            finishOnce(
                                "touchLimitReached",
                                "Biometric attempt limit reached before OS lockout.",
                                activeBiometricFailedTouches
                            )
                            return
                        }
                        val canFallbackToDeviceCredential =
                            allowCredentials &&
                                startingWithBiometrics &&
                                biometricCoordinator.canStartCredentialFallback(token) &&
                                Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                                hasDeviceCredential &&
                                (errorCode == BiometricPrompt.ERROR_LOCKOUT ||
                                    errorCode == BiometricPrompt.ERROR_LOCKOUT_PERMANENT ||
                                    errorCode == BiometricPrompt.ERROR_NO_BIOMETRICS ||
                                    errorCode == BiometricPrompt.ERROR_HW_UNAVAILABLE)
                        if (canFallbackToDeviceCredential && biometricCoordinator.markFallbackScheduled(token)) {
                            val executor = ContextCompat.getMainExecutor(this@MainActivity)
                            val callbackRef = this
                            executor.execute {
                                if (!biometricCoordinator.consumeFallbackLaunch(token)) return@execute
                                if (isFinishing || isDestroyed) {
                                    finishOnce(
                                        "systemCanceled",
                                        "Activity torn down before device credential fallback could launch.",
                                        activeBiometricFailedTouches
                                    )
                                    return@execute
                                }
                                try {
                                    val fallbackPromptInfo = buildPromptInfo(forceDeviceCredentialOnly = true)
                                    val fallbackPrompt = BiometricPrompt(this@MainActivity, executor, callbackRef)
                                    activeBiometricPrompt = fallbackPrompt
                                    fallbackPrompt.authenticate(fallbackPromptInfo)
                                } catch (e: Exception) {
                                    finishOnce("unknownError", e.message, activeBiometricFailedTouches)
                                }
                            }
                            return
                        }
                        val mappedCode = when (errorCode) {
                            BiometricPrompt.ERROR_USER_CANCELED,
                            BiometricPrompt.ERROR_NEGATIVE_BUTTON -> "userCanceled"
                            BiometricPrompt.ERROR_CANCELED -> "systemCanceled"
                            BiometricPrompt.ERROR_TIMEOUT -> "timeout"
                            BiometricPrompt.ERROR_LOCKOUT -> "temporaryLockout"
                            BiometricPrompt.ERROR_LOCKOUT_PERMANENT -> "biometricLockout"
                            BiometricPrompt.ERROR_NO_BIOMETRICS -> "noBiometricsEnrolled"
                            BiometricPrompt.ERROR_NO_DEVICE_CREDENTIAL -> "noCredentialsSet"
                            BiometricPrompt.ERROR_HW_UNAVAILABLE -> "biometricHardwareTemporarilyUnavailable"
                            BiometricPrompt.ERROR_HW_NOT_PRESENT -> "noBiometricHardware"
                            BiometricPrompt.ERROR_SECURITY_UPDATE_REQUIRED -> "deviceError"
                            else -> "unknownError"
                        }
                        finishOnce(mappedCode, errString.toString(), activeBiometricFailedTouches)
                    }
                }
            )
            activeBiometricPrompt = prompt
            prompt.authenticate(promptInfo)
        } catch (e: Exception) {
            finishOnce("unknownError", e.message, activeBiometricFailedTouches)
        }
    }

    private fun retireActiveBridgesOnTeardown(reason: String) {
        val unsettledBioToken = biometricCoordinator.takeUnsettledTokenForTeardown()
        val promptToCancel = activeBiometricPrompt
        if (unsettledBioToken != null && unsettledBioToken == activeBiometricToken) {
            activeBiometricSettler?.invoke("systemCanceled", reason, activeBiometricFailedTouches)
        }
        try {
            promptToCancel?.cancelAuthentication()
        } catch (_: Exception) {
        }
        activeBiometricPrompt = null
        activeBiometricSettler = null

        val cancelledLanWaiters = lanRequestCoordinator.cancelAll()
        if (cancelledLanWaiters.isNotEmpty()) {
            settleLanWaiters(cancelledLanWaiters, LanPermissionWireStatus.CANCELLED)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        retireActiveBridgesOnTeardown("Flutter engine detached while authentication was in progress.")
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        retireActiveBridgesOnTeardown("Activity destroyed while authentication was in progress.")
        super.onDestroy()
    }

    private fun isLocalNetworkPermissionEnforced(): Boolean {
        return LocalNetworkPermissionPolicy.isPermissionRequired(
            sdkInt = Build.VERSION.SDK_INT,
            targetSdkVersion = applicationInfo.targetSdkVersion,
        )
    }

    private fun hasRequestedLocalNetworkBefore(): Boolean {
        return try {
            getSharedPreferences(SECURITY_PREFS_NAME, Context.MODE_PRIVATE)
                .getBoolean(KEY_LAN_PERMISSION_REQUESTED, false)
        } catch (_: Exception) {
            false
        }
    }

    private fun markLocalNetworkRequested() {
        try {
            getSharedPreferences(SECURITY_PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putBoolean(KEY_LAN_PERMISSION_REQUESTED, true)
                .apply()
        } catch (_: Exception) {
        }
    }

    private fun classifyLocalNetworkPermissionState(callbackGrantedHint: Boolean? = null): LanPermissionWireStatus {
        val enforced = isLocalNetworkPermissionEnforced()
        if (!enforced) {
            return LanPermissionWireStatus.NOT_REQUIRED
        }
        val osGranted = callbackGrantedHint == true ||
            ContextCompat.checkSelfPermission(this, ACCESS_LOCAL_NETWORK_PERMISSION) == PackageManager.PERMISSION_GRANTED
        val showRationale = if (osGranted) {
            false
        } else {
            ActivityCompat.shouldShowRequestPermissionRationale(this, ACCESS_LOCAL_NETWORK_PERMISSION)
        }
        return LocalNetworkPermissionPolicy.classifyState(
            sdkInt = Build.VERSION.SDK_INT,
            targetSdkVersion = applicationInfo.targetSdkVersion,
            isGranted = osGranted,
            shouldShowRationale = showRationale,
            hasRequestedBefore = hasRequestedLocalNetworkBefore(),
        )
    }

    private fun buildLanStatePayload(status: LanPermissionWireStatus): Map<String, Any> {
        val enforced = isLocalNetworkPermissionEnforced()
        val hasRequestedBefore = hasRequestedLocalNetworkBefore()
        val showRationale = if (enforced && !status.isAllowed) {
            ActivityCompat.shouldShowRequestPermissionRationale(this, ACCESS_LOCAL_NETWORK_PERMISSION)
        } else {
            false
        }
        return mapOf(
            "status" to status.wireValue,
            "granted" to status.isAllowed,
            "required" to enforced,
            "shouldShowRationale" to showRationale,
            "hasRequestedBefore" to hasRequestedBefore,
            "apiLevel" to Build.VERSION.SDK_INT,
            "targetSdk" to applicationInfo.targetSdkVersion,
        )
    }

    private fun settleLanWaiters(waiters: List<PendingLanWaiter>, status: LanPermissionWireStatus) {
        for (waiter in waiters) {
            try {
                if (waiter.detailed) {
                    waiter.result.success(buildLanStatePayload(status))
                } else {
                    waiter.result.success(status.isAllowed)
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun handleLocalNetworkPermissionRequest(result: MethodChannel.Result, detailed: Boolean) {
        runOnUiThread {
            val current = classifyLocalNetworkPermissionState()
            if (current == LanPermissionWireStatus.NOT_REQUIRED || current == LanPermissionWireStatus.GRANTED) {
                settleLanWaiters(listOf(PendingLanWaiter(result, detailed)), current)
                return@runOnUiThread
            }
            if (isFinishing || isDestroyed) {
                settleLanWaiters(listOf(PendingLanWaiter(result, detailed)), LanPermissionWireStatus.CANCELLED)
                return@runOnUiThread
            }

            val decision = lanRequestCoordinator.enqueue(PendingLanWaiter(result, detailed))
            if (decision.shouldLaunchSystemPrompt) {
                markLocalNetworkRequested()
                try {
                    localNetworkPermissionLauncher.launch(ACCESS_LOCAL_NETWORK_PERMISSION)
                } catch (e: Exception) {
                    val failedWaiters = lanRequestCoordinator.completeGeneration(decision.generation)
                    for (waiter in failedWaiters) {
                        try {
                            waiter.result.error("PERMISSION_LAUNCH_FAILED", e.message, null)
                        } catch (_: Exception) {
                        }
                    }
                }
            }
        }
    }

    private fun onLocalNetworkPermissionLauncherResult(isGrantedCallback: Boolean) {
        if (!lanRequestCoordinator.isRequestInFlight) return
        val generation = lanRequestCoordinator.activeGeneration
        val waiters = lanRequestCoordinator.completeGeneration(generation)
        if (waiters.isEmpty()) return
        val status = classifyLocalNetworkPermissionState(callbackGrantedHint = isGrantedCallback)
        settleLanWaiters(waiters, status)
    }

    override fun onPostCreate(savedInstanceState: Bundle?) {
        super.onPostCreate(savedInstanceState)
        setupScrollCaptureSupport()
    }

    override fun onResume() {
        super.onResume()
        applyFlagSecure(isFlagSecureEnabledCached())
        unlockHighRefreshRate()
        setupScrollCaptureSupport()
    }

    private fun isFlagSecureEnabledCached(): Boolean {
        return try {
            getSharedPreferences(SECURITY_PREFS_NAME, Context.MODE_PRIVATE)
                .getBoolean(KEY_FLAG_SECURE_ENABLED, false)
        } catch (_: Exception) {
            false
        }
    }

    private fun isFlagSecureActive(): Boolean {
        return try {
            (window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE) != 0
        } catch (_: Exception) {
            false
        }
    }

    private fun applyFlagSecure(enabled: Boolean): Boolean {
        return try {
            val currentlyActive = isFlagSecureActive()
            if (enabled && !currentlyActive) {
                window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            } else if (!enabled && currentlyActive) {
                window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun setFlagSecureState(enabled: Boolean): Boolean {
        try {
            getSharedPreferences(SECURITY_PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putBoolean(KEY_FLAG_SECURE_ENABLED, enabled)
                .apply()
        } catch (_: Exception) {
            // Best-effort cache write; live window flag update still proceeds.
        }
        return applyFlagSecure(enabled)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            unlockHighRefreshRate()
            setupScrollCaptureSupport()
        }
    }

    /**
     * Enables native long screenshot / scroll capture support across OEM engines
     * (Xiaomi HyperOS/MIUI, Samsung OneUI, Oppo/OnePlus ColorOS/OxygenOS, Vivo FuntouchOS,
     * and Android 12+ AOSP ScrollCapture API).
     */
    private fun setupScrollCaptureSupport() {
        try {
            window.decorView.isScrollContainer = true
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                window.decorView.scrollCaptureHint = View.SCROLL_CAPTURE_HINT_INCLUDE
            }

            val contentView = findViewById<View>(android.R.id.content)
            contentView?.let { root ->
                root.isScrollContainer = true
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    root.scrollCaptureHint = View.SCROLL_CAPTURE_HINT_INCLUDE
                }
                if (root is ViewGroup) {
                    enableScrollCaptureRecursively(root)
                }
            }
        } catch (_: Exception) {
            // Defensive fallback ensuring zero startup crashes on non-standard device hardware/ROMs
        }
    }

    private fun enableScrollCaptureRecursively(viewGroup: ViewGroup) {
        for (i in 0 until viewGroup.childCount) {
            val child = viewGroup.getChildAt(i)
            child.isScrollContainer = true
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                child.scrollCaptureHint = View.SCROLL_CAPTURE_HINT_INCLUDE
            }
            if (child is ViewGroup) {
                enableScrollCaptureRecursively(child)
            }
        }
    }

    private fun unlockHighRefreshRate() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val display = this.display ?: return
                val currentMode = display.mode
                val supportedModes = display.supportedModes ?: return
                val maxMode = supportedModes
                    .filter { it.physicalWidth == currentMode.physicalWidth && it.physicalHeight == currentMode.physicalHeight }
                    .maxByOrNull { it.refreshRate }
                    ?: supportedModes.maxByOrNull { it.refreshRate }

                if (maxMode != null && window.attributes.preferredDisplayModeId != maxMode.modeId) {
                    val lp = window.attributes
                    lp.preferredDisplayModeId = maxMode.modeId
                    window.attributes = lp
                }
            } catch (_: Exception) {
                // High refresh rate API unsupported or managed by OS
            }
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                @Suppress("DEPRECATION")
                val display = windowManager.defaultDisplay ?: return
                val currentMode = display.mode
                val supportedModes = display.supportedModes ?: return
                val maxMode = supportedModes
                    .filter { it.physicalWidth == currentMode.physicalWidth && it.physicalHeight == currentMode.physicalHeight }
                    .maxByOrNull { it.refreshRate }
                    ?: supportedModes.maxByOrNull { it.refreshRate }

                if (maxMode != null && window.attributes.preferredDisplayModeId != maxMode.modeId) {
                    val lp = window.attributes
                    lp.preferredDisplayModeId = maxMode.modeId
                    window.attributes = lp
                }
            } catch (_: Exception) {
                // High refresh rate API unsupported or managed by OS
            }
        }
    }

    override fun onLowMemory() {
        super.onLowMemory()
        flutterEngine?.systemChannel?.sendMemoryPressureWarning()
    }
}
