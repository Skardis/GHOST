package dev.ghost.ghost_app

import android.Manifest
import android.app.Activity
import android.app.StatusBarManager
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.drawable.Icon
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterFragmentActivity() {
    companion object {
        private const val WIDGET_CHANNEL = "dev.ghost.ghost_app/widget"
        private const val WIFI_CHANNEL = "dev.ghost.ghost_app/wifi"
        private const val FILES_CHANNEL = "dev.ghost.ghost_app/files"
        private const val SHARE_CHANNEL = "dev.ghost.ghost_app/share"
        private const val NETWORK_CHANNEL = "dev.ghost.ghost_app/network"
        private const val PROXIMITY_CHANNEL = "dev.ghost.ghost_app/proximity"
        private const val LINK_CHANNEL = "dev.ghost.ghost_app/link"
        private const val LOCAL_INPUT_CHANNEL = "dev.ghost.ghost_app/local_input"
        private const val GYRO_CTRL_CHANNEL = "dev.ghost.ghost_app/gyro_ctrl"
        private const val GYRO_STREAM_CHANNEL = "dev.ghost.ghost_app/gyro_stream"
        private const val REQ_PICK_FILE = 4101
        private const val REQ_SAVE_FILE = 4102
        private const val REQ_POST_NOTIFICATIONS = 4103

        @Volatile
        var activeWidgetChannel: MethodChannel? = null

        @Volatile
        var activeProximityChannel: MethodChannel? = null

        @Volatile
        var activeLinkChannel: MethodChannel? = null
    }

    private var widgetMethodChannel: MethodChannel? = null
    private var shareMethodChannel: MethodChannel? = null
    private var networkMethodChannel: MethodChannel? = null
    private var proximityMethodChannel: MethodChannel? = null
    private var linkMethodChannel: MethodChannel? = null
    private var pendingNotifPermResult: MethodChannel.Result? = null
    private var internetNetworkCallback: ConnectivityManager.NetworkCallback? = null
    private var pendingPresetId: String? = null
    private var pendingSharedText: String? = null
    private var pendingDeepLink: String? = null

    private var activeWifiCallback: ConnectivityManager.NetworkCallback? = null
    private var activeWifiNetwork: Network? = null
    private var activeWifiSsid: String? = null
    private var pendingWifiResult: MethodChannel.Result? = null
    private var pendingWifiReplied: AtomicBoolean? = null
    private var pendingFileResult: MethodChannel.Result? = null
    private var pendingSaveBytes: ByteArray? = null
    private var gyroSensorManager: SensorManager? = null
    private var gyroListener: SensorEventListener? = null
    private var lastGyroTimestampNs: Long = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        capturePresetIntent(intent)
        captureShareIntent(intent)
        captureDeepLinkIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val triggeredId = extractPresetId(intent)
        if (triggeredId != null) {
            val ch = widgetMethodChannel
            if (ch != null) {
                ch.invokeMethod("triggerPreset", triggeredId)
            } else {
                pendingPresetId = triggeredId
            }
        }
        val shared = extractSharedText(intent)
        if (shared != null) {
            val ch = shareMethodChannel
            if (ch != null) {
                ch.invokeMethod("sharedText", shared)
            } else {
                pendingSharedText = shared
            }
        }
        val deepLink = extractDeepLink(intent)
        if (deepLink != null) {
            val ch = shareMethodChannel
            if (ch != null) {
                ch.invokeMethod("deepLink", deepLink)
            } else {
                pendingDeepLink = deepLink
            }
        }
    }

    override fun onDestroy() {
        if (activeWidgetChannel === widgetMethodChannel) {
            activeWidgetChannel = null
        }
        if (activeProximityChannel === proximityMethodChannel) {
            activeProximityChannel = null
        }
        proximityMethodChannel = null
        internetNetworkCallback?.let { cb ->
            try {
                val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                cm?.unregisterNetworkCallback(cb)
            } catch (_: Exception) {
            }
        }
        internetNetworkCallback = null
        networkMethodChannel = null
        stopGyroStream()
        disconnectWifiInternal()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // 1. Home screen widget channel
        val wChannel = MethodChannel(messenger, WIDGET_CHANNEL)
        wChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "updateWidget" -> {
                    val json = call.argument<String>("presetsJson") ?: "[]"
                    val prefs = getSharedPreferences(
                        GhostWidgetProvider.PREFS_NAME,
                        Context.MODE_PRIVATE
                    )
                    prefs.edit().putString(GhostWidgetProvider.KEY_PRESETS_JSON, json).apply()
                    GhostWidgetProvider.refreshAllWidgets(this)
                    result.success(null)
                }

                "getPendingPresetId" -> {
                    val pending = pendingPresetId
                    pendingPresetId = null
                    result.success(pending)
                }

                "requestPinWidget" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        val manager = AppWidgetManager.getInstance(this)
                        if (manager.isRequestPinAppWidgetSupported) {
                            val provider = ComponentName(this, GhostWidgetProvider::class.java)
                            val ok = manager.requestPinAppWidget(provider, null, null)
                            result.success(ok)
                            return@setMethodCallHandler
                        }
                    }
                    result.success(false)
                }

                "setQuickTilePreset" -> {
                    val presetId = call.argument<String>("presetId")?.trim()
                    val presetName = call.argument<String>("presetName")?.trim()
                    val iconKey = call.argument<String>("iconKey")?.trim() ?: "bolt"
                    val prefs = getSharedPreferences(
                        GhostWidgetProvider.PREFS_NAME,
                        Context.MODE_PRIVATE
                    )
                    val editor = prefs.edit()
                    if (presetId.isNullOrEmpty()) {
                        editor.remove(GhostQuickTileService.KEY_QS_PRESET_ID)
                        editor.remove(GhostQuickTileService.KEY_QS_PRESET_NAME)
                        editor.remove(GhostQuickTileService.KEY_QS_PRESET_ICON)
                    } else {
                        editor.putString(GhostQuickTileService.KEY_QS_PRESET_ID, presetId)
                        editor.putString(
                            GhostQuickTileService.KEY_QS_PRESET_NAME,
                            if (!presetName.isNullOrEmpty()) presetName else "GHOST Preset"
                        )
                        editor.putString(GhostQuickTileService.KEY_QS_PRESET_ICON, iconKey)
                    }
                    editor.apply()
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                        GhostQuickTileService.requestTileRefresh(this)
                    }
                    result.success(null)
                }

                "requestAddQuickTile" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        val label = call.argument<String>("presetName")?.trim()
                            ?.takeIf { it.isNotEmpty() } ?: "GHOST Preset"
                        val iconKey = call.argument<String>("iconKey")?.trim() ?: "bolt"
                        val iconRes = GhostWidgetProvider.iconResForKey(iconKey)
                        val sbm = getSystemService(StatusBarManager::class.java)
                        if (sbm != null) {
                            sbm.requestAddTileService(
                                ComponentName(this, GhostQuickTileService::class.java),
                                label,
                                Icon.createWithResource(this, iconRes),
                                mainExecutor
                            ) { _ -> }
                            result.success(true)
                            return@setMethodCallHandler
                        }
                    }
                    result.success(false)
                }

                else -> result.notImplemented()
            }
        }
        widgetMethodChannel = wChannel
        activeWidgetChannel = wChannel

        // 2. Direct Wi-Fi SoftAP bridge channel
        MethodChannel(messenger, WIFI_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "connectWifiAp" -> {
                    val ssid = call.argument<String>("ssid") ?: ""
                    val password = call.argument<String>("password") ?: ""
                    connectWifiInternal(ssid, password, result)
                }

                "disconnectWifiAp" -> {
                    disconnectWifiInternal()
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }

        // 3. SAF document picker & storage directory channel
        MethodChannel(messenger, FILES_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getAppFilesDir" -> {
                    result.success(filesDir.absolutePath)
                }

                "getAppCacheDir" -> {
                    result.success(cacheDir.absolutePath)
                }

                "getAppVersion" -> {
                    try {
                        val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            packageManager.getPackageInfo(
                                packageName,
                                android.content.pm.PackageManager.PackageInfoFlags.of(0)
                            )
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(packageName, 0)
                        }
                        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            pkgInfo.longVersionCode
                        } else {
                            @Suppress("DEPRECATION")
                            pkgInfo.versionCode.toLong()
                        }
                        result.success(
                            mapOf(
                                "versionName" to (pkgInfo.versionName ?: "1.0.0"),
                                "versionCode" to versionCode
                            )
                        )
                    } catch (e: Exception) {
                        result.error("VERSION_ERROR", e.message, null)
                    }
                }

                "installApk" -> {
                    val rawPath = call.argument<String>("path")?.trim()
                    if (rawPath.isNullOrEmpty()) {
                        result.error("INVALID_ARG", "Missing APK path", null)
                        return@setMethodCallHandler
                    }
                    val apkFile = File(rawPath)
                    if (!apkFile.exists() || !apkFile.isFile) {
                        result.error("NOT_FOUND", "APK file not found", null)
                        return@setMethodCallHandler
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        !packageManager.canRequestPackageInstalls()
                    ) {
                        val permIntent = Intent(
                            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                            Uri.parse("package:$packageName")
                        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(permIntent)
                        result.success("permission_required")
                        return@setMethodCallHandler
                    }
                    try {
                        val contentUri = FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            apkFile
                        )
                        val installIntent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(contentUri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(installIntent)
                        result.success("started")
                    } catch (e: Exception) {
                        result.error("INSTALL_FAILED", e.message, null)
                    }
                }

                "pickFile" -> {
                    if (pendingFileResult != null) {
                        result.error("BUSY", "File dialog already open", null)
                        return@setMethodCallHandler
                    }
                    pendingFileResult = result
                    val pickIntent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                    }
                    @Suppress("DEPRECATION")
                    startActivityForResult(pickIntent, REQ_PICK_FILE)
                }

                "saveFile" -> {
                    if (pendingFileResult != null) {
                        result.error("BUSY", "File dialog already open", null)
                        return@setMethodCallHandler
                    }
                    val name = call.argument<String>("name") ?: "file.bin"
                    val bytes = call.argument<ByteArray>("bytes") ?: ByteArray(0)
                    pendingFileResult = result
                    pendingSaveBytes = bytes
                    val createIntent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                        putExtra(Intent.EXTRA_TITLE, name)
                    }
                    @Suppress("DEPRECATION")
                    startActivityForResult(createIntent, REQ_SAVE_FILE)
                }

                else -> result.notImplemented()
            }
        }

        // 4. Android Share Target ("Type via GHOST") & ghost://link deep link channel
        val sChannel = MethodChannel(messenger, SHARE_CHANNEL)
        sChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getPendingSharedText" -> {
                    val pending = pendingSharedText
                    pendingSharedText = null
                    result.success(pending)
                }
                "getPendingDeepLink" -> {
                    val pending = pendingDeepLink
                    pendingDeepLink = null
                    result.success(pending)
                }
                else -> result.notImplemented()
            }
        }
        shareMethodChannel = sChannel

        // 5. Internet connectivity observer for automatic GHOST Link reconnect/sync
        val nChannel = MethodChannel(messenger, NETWORK_CHANNEL)
        networkMethodChannel = nChannel
        try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            internetNetworkCallback?.let { oldCb ->
                try {
                    cm?.unregisterNetworkCallback(oldCb)
                } catch (_: Exception) {
                }
            }
            if (cm != null) {
                val mainHandler = Handler(Looper.getMainLooper())
                val cb = object : ConnectivityManager.NetworkCallback() {
                    override fun onAvailable(network: Network) {
                        if (network == activeWifiNetwork) return
                        mainHandler.post {
                            networkMethodChannel?.invokeMethod("online", true)
                        }
                    }
                }
                val req = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .build()
                cm.registerNetworkCallback(req, cb)
                internetNetworkCallback = cb
            }
        } catch (_: Exception) {
        }

        // 6. BLE Proximity Auto-Lock foreground service & notification channel
        val pChannel = MethodChannel(messenger, PROXIMITY_CHANNEL)
        pChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "requestNotificationPermission" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                        result.success(true)
                        return@setMethodCallHandler
                    }
                    val granted = ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.POST_NOTIFICATIONS
                    ) == PackageManager.PERMISSION_GRANTED
                    if (granted) {
                        result.success(true)
                        return@setMethodCallHandler
                    }
                    pendingNotifPermResult?.success(false)
                    pendingNotifPermResult = result
                    ActivityCompat.requestPermissions(
                        this,
                        arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                        REQ_POST_NOTIFICATIONS
                    )
                }

                "startOrUpdate" -> {
                    val title = call.argument<String>("title") ?: "GHOST Proximity"
                    val body = call.argument<String>("body") ?: "Monitoring BLE signal"
                    val svcIntent = Intent(this, GhostProximityService::class.java).apply {
                        action = GhostProximityService.ACTION_START_OR_UPDATE
                        putExtra(GhostProximityService.EXTRA_TITLE, title)
                        putExtra(GhostProximityService.EXTRA_BODY, body)
                    }
                    try {
                        ContextCompat.startForegroundService(this, svcIntent)
                    } catch (_: Exception) {
                    }
                    result.success(null)
                }

                "stop" -> {
                    val svcIntent = Intent(this, GhostProximityService::class.java).apply {
                        action = GhostProximityService.ACTION_STOP
                    }
                    try {
                        startService(svcIntent)
                    } catch (_: Exception) {
                    }
                    result.success(null)
                }

                "showUnlockPrompt" -> {
                    val title = call.argument<String>("title") ?: "Unlock PC?"
                    val body = call.argument<String>("body")
                        ?: "You are back in range of your GHOST Dongle."
                    val svcIntent = Intent(this, GhostProximityService::class.java).apply {
                        action = GhostProximityService.ACTION_SHOW_UNLOCK_PROMPT
                        putExtra(GhostProximityService.EXTRA_TITLE, title)
                        putExtra(GhostProximityService.EXTRA_BODY, body)
                    }
                    try {
                        startService(svcIntent)
                    } catch (_: Exception) {
                    }
                    result.success(null)
                }

                "cancelUnlockPrompt" -> {
                    val svcIntent = Intent(this, GhostProximityService::class.java).apply {
                        action = GhostProximityService.ACTION_CANCEL_UNLOCK_PROMPT
                    }
                    try {
                        startService(svcIntent)
                    } catch (_: Exception) {
                    }
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }
        proximityMethodChannel = pChannel
        activeProximityChannel = pChannel

        // 7. GHOST Link foreground hosting service
        val lChannel = MethodChannel(messenger, LINK_CHANNEL)
        lChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "requestNotificationPermission" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                        result.success(true)
                        return@setMethodCallHandler
                    }
                    val granted = ContextCompat.checkSelfPermission(
                        this,
                        Manifest.permission.POST_NOTIFICATIONS
                    ) == PackageManager.PERMISSION_GRANTED
                    if (granted) {
                        result.success(true)
                        return@setMethodCallHandler
                    }
                    pendingNotifPermResult?.success(false)
                    pendingNotifPermResult = result
                    ActivityCompat.requestPermissions(
                        this,
                        arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                        REQ_POST_NOTIFICATIONS
                    )
                }

                "startOrUpdate" -> {
                    val title = call.argument<String>("title") ?: "GHOST Link active"
                    val body = call.argument<String>("body") ?: "Hosting dongle remotely"
                    val svcIntent = Intent(this, GhostLinkService::class.java).apply {
                        action = GhostLinkService.ACTION_START_OR_UPDATE
                        putExtra(GhostLinkService.EXTRA_TITLE, title)
                        putExtra(GhostLinkService.EXTRA_BODY, body)
                    }
                    try {
                        ContextCompat.startForegroundService(this, svcIntent)
                    } catch (_: Exception) {
                    }
                    result.success(null)
                }

                "stop" -> {
                    val svcIntent = Intent(this, GhostLinkService::class.java).apply {
                        action = GhostLinkService.ACTION_STOP
                    }
                    try {
                        startService(svcIntent)
                    } catch (_: Exception) {
                    }
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }
        linkMethodChannel = lChannel
        activeLinkChannel = lChannel

        // 7b. Local Direct Input (AccessibilityService + AudioManager)
        MethodChannel(messenger, LOCAL_INPUT_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isAccessibilityEnabled" -> {
                    result.success(GhostInputAccessibilityService.isServiceEnabled(this))
                }

                "isServiceConnected" -> {
                    result.success(GhostInputAccessibilityService.instance != null)
                }

                "getDeviceModel" -> {
                    val mfg = (Build.MANUFACTURER ?: "").trim()
                    val model = (Build.MODEL ?: "").trim()
                    val display = when {
                        model.isEmpty() -> if (mfg.isNotEmpty()) mfg else "Android Phone"
                        mfg.isEmpty() -> model
                        model.startsWith(mfg, ignoreCase = true) -> model
                        else -> "$mfg $model"
                    }
                    result.success(display)
                }

                "openAccessibilitySettings" -> {
                    try {
                        val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }

                "openAppDetailsSettings" -> {
                    try {
                        val intent = Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.parse("package:$packageName")
                        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }

                "typeText" -> {
                    val svc = GhostInputAccessibilityService.instance
                    if (svc == null) {
                        result.success(
                            mapOf(
                                "ok" to false,
                                "code" to "permission_required",
                                "detail" to "Enable GHOST Direct Input in Android Accessibility settings"
                            )
                        )
                        return@setMethodCallHandler
                    }
                    val text = call.argument<String>("text") ?: ""
                    val pressEnter = call.argument<Boolean>("pressEnter") ?: false
                    val (ok, detail) = svc.typeText(text, pressEnter)
                    result.success(
                        mapOf(
                            "ok" to ok,
                            "code" to if (ok) "ok" else "error",
                            "detail" to detail
                        )
                    )
                }

                "sendKeystrokes" -> {
                    val svc = GhostInputAccessibilityService.instance
                    if (svc == null) {
                        result.success(
                            mapOf(
                                "ok" to false,
                                "code" to "permission_required",
                                "detail" to "Enable GHOST Direct Input in Android Accessibility settings"
                            )
                        )
                        return@setMethodCallHandler
                    }
                    val bytes = call.argument<ByteArray>("bytes") ?: ByteArray(0)
                    val pairs = ArrayList<Pair<Int, Int>>(bytes.size / 2)
                    var i = 0
                    while (i + 1 < bytes.size) {
                        pairs.add((bytes[i].toInt() and 0xFF) to (bytes[i + 1].toInt() and 0xFF))
                        i += 2
                    }
                    val (ok, detail) = svc.executeKeystrokes(pairs)
                    result.success(
                        mapOf(
                            "ok" to ok,
                            "code" to if (ok) "ok" else "error",
                            "detail" to detail
                        )
                    )
                }

                "sendConsumerKey" -> {
                    val usageId = call.argument<Int>("usageId") ?: 0
                    val (ok, detail) = GhostInputAccessibilityService.dispatchConsumerKey(this, usageId)
                    result.success(
                        mapOf(
                            "ok" to ok,
                            "code" to if (ok) "ok" else "error",
                            "detail" to detail
                        )
                    )
                }

                else -> result.notImplemented()
            }
        }

        // 8. Gyroscope Air Mouse channels
        MethodChannel(messenger, GYRO_CTRL_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "hasGyroscope" -> {
                    val sm = getSystemService(Context.SENSOR_SERVICE) as? SensorManager
                    val sensor = sm?.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
                        ?: sm?.getDefaultSensor(Sensor.TYPE_GYROSCOPE_UNCALIBRATED)
                    result.success(sensor != null)
                }

                else -> result.notImplemented()
            }
        }

        EventChannel(messenger, GYRO_STREAM_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    startGyroStream(events)
                }

                override fun onCancel(arguments: Any?) {
                    stopGyroStream()
                }
            }
        )
    }

    private fun startGyroStream(events: EventChannel.EventSink?) {
        stopGyroStream()
        if (events == null) return
        val sm = getSystemService(Context.SENSOR_SERVICE) as? SensorManager ?: return
        val sensor = sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
            ?: sm.getDefaultSensor(Sensor.TYPE_GYROSCOPE_UNCALIBRATED)
            ?: return
        gyroSensorManager = sm
        lastGyroTimestampNs = 0L
        val listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                val ts = event.timestamp
                val prev = lastGyroTimestampNs
                lastGyroTimestampNs = ts
                val dt = if (prev == 0L) {
                    0.02
                } else {
                    ((ts - prev) / 1_000_000_000.0).coerceIn(0.001, 0.1)
                }
                val gx = event.values.getOrNull(0)?.toDouble() ?: 0.0
                val gy = event.values.getOrNull(1)?.toDouble() ?: 0.0
                val gz = event.values.getOrNull(2)?.toDouble() ?: 0.0
                events.success(listOf(gx, gy, gz, dt))
            }

            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }
        gyroListener = listener
        sm.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_GAME)
    }

    private fun stopGyroStream() {
        val listener = gyroListener
        if (listener != null) {
            gyroSensorManager?.unregisterListener(listener)
        }
        gyroListener = null
        gyroSensorManager = null
        lastGyroTimestampNs = 0L
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_POST_NOTIFICATIONS) {
            val res = pendingNotifPermResult
            pendingNotifPermResult = null
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            res?.success(granted)
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_PICK_FILE) {
            val res = pendingFileResult ?: return
            pendingFileResult = null
            val uri: Uri? = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri == null) {
                res.success(null)
                return
            }
            try {
                val name = queryDisplayName(uri)
                val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                if (bytes == null) {
                    res.success(null)
                } else {
                    res.success(mapOf("name" to name, "bytes" to bytes))
                }
            } catch (e: Exception) {
                res.error("PICK_FAILED", e.message, null)
            }
        } else if (requestCode == REQ_SAVE_FILE) {
            val res = pendingFileResult ?: return
            val bytes = pendingSaveBytes
            pendingFileResult = null
            pendingSaveBytes = null
            val uri: Uri? = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri == null || bytes == null) {
                res.success(false)
                return
            }
            try {
                contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                res.success(true)
            } catch (e: Exception) {
                res.error("SAVE_FAILED", e.message, null)
            }
        }
    }

    private fun queryDisplayName(uri: Uri): String {
        contentResolver.query(uri, null, null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) {
                    val v = cursor.getString(idx)
                    if (!v.isNullOrBlank()) return v
                }
            }
        }
        return uri.lastPathSegment?.substringAfterLast('/') ?: "file.bin"
    }

    private fun connectWifiInternal(
        ssid: String,
        password: String,
        result: MethodChannel.Result
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || ssid.isEmpty()) {
            result.success(false)
            return
        }
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val existingNet = activeWifiNetwork
        if (activeWifiSsid == ssid && existingNet != null) {
            cm.bindProcessToNetwork(existingNet)
            result.success(true)
            return
        }

        disconnectWifiInternal()
        val specifier = WifiNetworkSpecifier.Builder()
            .setSsid(ssid)
            .setWpa2Passphrase(password)
            .build()
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .setNetworkSpecifier(specifier)
            .build()

        val replied = AtomicBoolean(false)
        pendingWifiResult = result
        pendingWifiReplied = replied
        val mainHandler = Handler(Looper.getMainLooper())
        val cb = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                activeWifiNetwork = network
                activeWifiSsid = ssid
                cm.bindProcessToNetwork(network)
                if (replied.compareAndSet(false, true)) {
                    mainHandler.post {
                        pendingWifiResult = null
                        result.success(true)
                    }
                }
            }

            override fun onUnavailable() {
                activeWifiNetwork = null
                activeWifiSsid = null
                if (replied.compareAndSet(false, true)) {
                    mainHandler.post {
                        pendingWifiResult = null
                        result.success(false)
                    }
                }
            }

            override fun onLost(network: Network) {
                if (activeWifiNetwork == network) {
                    activeWifiNetwork = null
                    activeWifiSsid = null
                    cm.bindProcessToNetwork(null)
                }
            }
        }
        activeWifiCallback = cb
        cm.requestNetwork(request, cb, 15000)
    }

    private fun disconnectWifiInternal() {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        activeWifiNetwork = null
        activeWifiSsid = null
        cm.bindProcessToNetwork(null)
        val cb = activeWifiCallback
        activeWifiCallback = null
        if (cb != null) {
            try {
                cm.unregisterNetworkCallback(cb)
            } catch (_: Exception) {
            }
        }
        val pending = pendingWifiResult
        val replied = pendingWifiReplied
        pendingWifiResult = null
        pendingWifiReplied = null
        if (pending != null && replied != null && replied.compareAndSet(false, true)) {
            Handler(Looper.getMainLooper()).post { pending.success(false) }
        }
    }

    private fun capturePresetIntent(intent: Intent?) {
        val id = extractPresetId(intent)
        if (id != null) {
            pendingPresetId = id
        }
    }

    private fun extractPresetId(intent: Intent?): String? {
        if (intent?.action != GhostWidgetProvider.ACTION_RUN_PRESET) return null
        val id = intent.getStringExtra(GhostWidgetProvider.EXTRA_PRESET_ID)?.trim()
        return if (id.isNullOrEmpty()) null else id
    }

    private fun captureShareIntent(intent: Intent?) {
        val shared = extractSharedText(intent)
        if (shared != null) {
            pendingSharedText = shared
        }
    }

    private fun extractSharedText(intent: Intent?): String? {
        if (intent?.action != Intent.ACTION_SEND) return null
        if (intent.type?.startsWith("text/") != true) return null
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)
        return if (text.isNullOrEmpty()) null else text
    }

    private fun captureDeepLinkIntent(intent: Intent?) {
        val uri = extractDeepLink(intent)
        if (uri != null) {
            pendingDeepLink = uri
        }
    }

    private fun extractDeepLink(intent: Intent?): String? {
        if (intent?.action != Intent.ACTION_VIEW) return null
        val data = intent.data ?: return null
        if (data.scheme == "ghost" && data.host == "link") {
            return data.toString()
        }
        return null
    }
}
