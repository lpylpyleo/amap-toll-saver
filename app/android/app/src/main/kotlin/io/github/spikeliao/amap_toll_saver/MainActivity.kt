package io.github.spikeliao.amap_toll_saver

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val LOCATION_CHANNEL = "io.github.spikeliao.amap_toll_saver/location"
        private const val REQ_LOCATION_PERMISSION = 4102
        private const val DEFAULT_TIMEOUT_MS = 10_000L
        private const val DEFAULT_MAX_CACHE_AGE_MS = 120_000L
        private const val FALLBACK_CACHE_AGE_MS = 600_000L
        private const val NETWORK_GRACE_MS = 2_500L
    }

    private data class PendingLocationRequest(
        val result: MethodChannel.Result,
        val forceRefresh: Boolean,
        val timeoutMs: Long,
        val maxCacheAgeMs: Long,
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingRequest: PendingLocationRequest? = null
    private var activeCancellationSignal: CancellationSignal? = null
    private val activeListeners = mutableListOf<LocationListener>()
    private var timeoutRunnable: Runnable? = null
    private var networkGraceRunnable: Runnable? = null
    private var bestNetworkFix: Location? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, LOCATION_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getCurrentPosition" -> handleGetCurrentPosition(call, result)
                    "openLocationSettings" -> {
                        openSettingsIntent(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS), result)
                    }
                    "openAppSettings" -> {
                        val intent = Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.fromParts("package", packageName, null),
                        )
                        openSettingsIntent(intent, result)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun openSettingsIntent(intent: Intent, result: MethodChannel.Result) {
        try {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            result.success(true)
        } catch (e: Exception) {
            result.error("SETTINGS_ERROR", e.message ?: "无法打开系统设置", null)
        }
    }

    private fun handleGetCurrentPosition(call: MethodCall, result: MethodChannel.Result) {
        cancelActiveRequest(code = "CANCELLED", message = "定位请求已被新的定位替代")

        val requestPermission = call.argument<Boolean>("requestPermission") ?: true
        val forceRefresh = call.argument<Boolean>("forceRefresh") ?: false
        val timeoutMs = (call.argument<Number>("timeoutMs")?.toLong() ?: DEFAULT_TIMEOUT_MS)
            .coerceIn(2_000L, 30_000L)
        val maxCacheAgeMs =
            (call.argument<Number>("maxCacheAgeMs")?.toLong() ?: DEFAULT_MAX_CACHE_AGE_MS)
                .coerceAtLeast(0L)

        val request = PendingLocationRequest(
            result = result,
            forceRefresh = forceRefresh,
            timeoutMs = timeoutMs,
            maxCacheAgeMs = maxCacheAgeMs,
        )
        pendingRequest = request

        if (!hasLocationPermission()) {
            if (!requestPermission) {
                finishError("PERMISSION_DENIED", "未授予定位权限")
                return
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                requestPermissions(
                    arrayOf(
                        Manifest.permission.ACCESS_FINE_LOCATION,
                        Manifest.permission.ACCESS_COARSE_LOCATION,
                    ),
                    REQ_LOCATION_PERMISSION,
                )
                return
            }
        }

        proceedWithLocation(request)
    }

    private fun hasLocationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return true
        }
        return checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED ||
            checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQ_LOCATION_PERMISSION) return

        val request = pendingRequest ?: return
        if (hasLocationPermission()) {
            proceedWithLocation(request)
            return
        }

        val permanentlyDenied = Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            !shouldShowRequestPermissionRationale(Manifest.permission.ACCESS_FINE_LOCATION) &&
            !shouldShowRequestPermissionRationale(Manifest.permission.ACCESS_COARSE_LOCATION)

        if (permanentlyDenied) {
            finishError("PERMISSION_DENIED_FOREVER", "定位权限已被拒绝，请在系统设置中开启")
        } else {
            finishError("PERMISSION_DENIED", "未授予定位权限")
        }
    }

    @SuppressLint("MissingPermission")
    private fun proceedWithLocation(request: PendingLocationRequest) {
        val locationManager = getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        if (locationManager == null) {
            finishError("UNSUPPORTED", "当前设备不支持定位服务")
            return
        }

        if (!isLocationEnabled(locationManager)) {
            finishError("LOCATION_DISABLED", "系统定位服务未开启")
            return
        }

        if (!request.forceRefresh) {
            val cached = findBestLastKnownLocation(
                locationManager = locationManager,
                maxAgeMs = request.maxCacheAgeMs,
                maxAccuracyM = 300f,
            )
            if (cached != null) {
                finishSuccess(cached)
                return
            }
        }

        val timeout = Runnable {
            val fallback = bestNetworkFix ?: findBestLastKnownLocation(
                locationManager = locationManager,
                maxAgeMs = FALLBACK_CACHE_AGE_MS,
                maxAccuracyM = 1_000f,
            )
            if (fallback != null) {
                finishSuccess(fallback)
            } else {
                finishError("TIMEOUT", "获取当前位置超时，请稍后重试")
            }
        }
        timeoutRunnable = timeout
        mainHandler.postDelayed(timeout, request.timeoutMs)

        // Android 12+ 优先使用系统自带 FUSED_PROVIDER（无需 Google Play 服务）。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            locationManager.allProviders.contains(LocationManager.FUSED_PROVIDER) &&
            safeIsProviderEnabled(locationManager, LocationManager.FUSED_PROVIDER)
        ) {
            val signal = CancellationSignal()
            activeCancellationSignal = signal
            try {
                locationManager.getCurrentLocation(
                    LocationManager.FUSED_PROVIDER,
                    signal,
                    mainExecutor,
                ) { loc ->
                    if (pendingRequest !== request) return@getCurrentLocation
                    if (loc != null) {
                        finishSuccess(loc)
                    } else {
                        startGpsAndNetworkListeners(locationManager, request)
                    }
                }
                return
            } catch (_: Exception) {
                activeCancellationSignal = null
            }
        }

        startGpsAndNetworkListeners(locationManager, request)
    }

    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    private fun startGpsAndNetworkListeners(
        locationManager: LocationManager,
        request: PendingLocationRequest,
    ) {
        val gpsEnabled = safeIsProviderEnabled(locationManager, LocationManager.GPS_PROVIDER)
        val networkEnabled = safeIsProviderEnabled(locationManager, LocationManager.NETWORK_PROVIDER)

        if (!gpsEnabled && !networkEnabled) {
            val fallback = findBestLastKnownLocation(
                locationManager = locationManager,
                maxAgeMs = FALLBACK_CACHE_AGE_MS,
                maxAccuracyM = 1_000f,
            )
            if (fallback != null) {
                finishSuccess(fallback)
            } else {
                finishError("LOCATION_DISABLED", "未检测到可用的定位源")
            }
            return
        }

        if (gpsEnabled) {
            val gpsListener = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    if (pendingRequest !== request) return
                    finishSuccess(location)
                }

                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
            }
            activeListeners.add(gpsListener)
            try {
                locationManager.requestLocationUpdates(
                    LocationManager.GPS_PROVIDER,
                    0L,
                    0f,
                    gpsListener,
                    Looper.getMainLooper(),
                )
            } catch (_: Exception) {
                activeListeners.remove(gpsListener)
            }
        }

        if (networkEnabled) {
            val networkListener = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    if (pendingRequest !== request) return
                    bestNetworkFix = location
                    if (!gpsEnabled) {
                        finishSuccess(location)
                        return
                    }
                    // 室内场景 GPS 往往很慢，拿到网络定位后给 GPS 2.5 秒窗口，无响应则立即采用网络定位。
                    if (networkGraceRunnable == null) {
                        val grace = Runnable {
                            if (pendingRequest !== request) return@Runnable
                            bestNetworkFix?.let { finishSuccess(it) }
                        }
                        networkGraceRunnable = grace
                        mainHandler.postDelayed(grace, NETWORK_GRACE_MS)
                    }
                }

                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
            }
            activeListeners.add(networkListener)
            try {
                locationManager.requestLocationUpdates(
                    LocationManager.NETWORK_PROVIDER,
                    0L,
                    0f,
                    networkListener,
                    Looper.getMainLooper(),
                )
            } catch (_: Exception) {
                activeListeners.remove(networkListener)
            }
        }
    }

    private fun isLocationEnabled(locationManager: LocationManager): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            return locationManager.isLocationEnabled
        }
        return safeIsProviderEnabled(locationManager, LocationManager.GPS_PROVIDER) ||
            safeIsProviderEnabled(locationManager, LocationManager.NETWORK_PROVIDER)
    }

    private fun safeIsProviderEnabled(locationManager: LocationManager, provider: String): Boolean {
        return try {
            locationManager.isProviderEnabled(provider)
        } catch (_: Exception) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    private fun findBestLastKnownLocation(
        locationManager: LocationManager,
        maxAgeMs: Long,
        maxAccuracyM: Float,
    ): Location? {
        val providers = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                add(LocationManager.FUSED_PROVIDER)
            }
            add(LocationManager.GPS_PROVIDER)
            add(LocationManager.NETWORK_PROVIDER)
        }.filter { locationManager.allProviders.contains(it) }

        var best: Location? = null
        var bestAgeMs = Long.MAX_VALUE

        for (provider in providers) {
            val loc = try {
                locationManager.getLastKnownLocation(provider)
            } catch (_: Exception) {
                null
            } ?: continue

            val ageMs = locationAgeMs(loc)
            if (ageMs < 0 || ageMs > maxAgeMs) continue
            if (loc.hasAccuracy() && loc.accuracy > maxAccuracyM) continue

            if (best == null) {
                best = loc
                bestAgeMs = ageMs
            } else {
                val locAcc = if (loc.hasAccuracy()) loc.accuracy else Float.MAX_VALUE
                val bestAcc = if (best.hasAccuracy()) best.accuracy else Float.MAX_VALUE
                if (locAcc < bestAcc - 20f || (kotlin.math.abs(locAcc - bestAcc) <= 20f && ageMs < bestAgeMs)) {
                    best = loc
                    bestAgeMs = ageMs
                }
            }
        }
        return best
    }

    private fun locationAgeMs(location: Location): Long {
        if (location.elapsedRealtimeNanos > 0L) {
            val diffNanos = SystemClock.elapsedRealtimeNanos() - location.elapsedRealtimeNanos
            return diffNanos / 1_000_000L
        }
        return System.currentTimeMillis() - location.time
    }

    private fun finishSuccess(location: Location) {
        val request = pendingRequest ?: return
        cleanupLocationCallbacks()
        pendingRequest = null
        request.result.success(
            mapOf(
                "lat" to location.latitude,
                "lng" to location.longitude,
                "accuracy" to if (location.hasAccuracy()) location.accuracy.toDouble() else null,
                "provider" to (location.provider ?: ""),
            ),
        )
    }

    private fun finishError(code: String, message: String) {
        val request = pendingRequest ?: return
        cleanupLocationCallbacks()
        pendingRequest = null
        request.result.error(code, message, null)
    }

    private fun cancelActiveRequest(code: String, message: String) {
        if (pendingRequest != null) {
            finishError(code, message)
        } else {
            cleanupLocationCallbacks()
        }
    }

    private fun cleanupLocationCallbacks() {
        timeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        timeoutRunnable = null
        networkGraceRunnable?.let { mainHandler.removeCallbacks(it) }
        networkGraceRunnable = null
        bestNetworkFix = null

        activeCancellationSignal?.cancel()
        activeCancellationSignal = null

        val locationManager = getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        if (locationManager != null && activeListeners.isNotEmpty()) {
            for (listener in activeListeners) {
                try {
                    locationManager.removeUpdates(listener)
                } catch (_: Exception) {
                }
            }
        }
        activeListeners.clear()
    }

    override fun onDestroy() {
        cancelActiveRequest(code = "CANCELLED", message = "页面已关闭")
        super.onDestroy()
    }
}
