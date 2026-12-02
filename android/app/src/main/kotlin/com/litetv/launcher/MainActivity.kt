/*
 * FLauncher
 * Copyright (C) 2021  Étienne Fesser
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

package com.litetv.launcher

import android.content.Intent
import android.content.Intent.*
import android.content.pm.*
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Process
import android.os.UserHandle
import android.provider.Settings
import android.view.KeyEvent
import androidx.annotation.NonNull
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.EventChannel.EventSink
import io.flutter.plugin.common.EventChannel.StreamHandler
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.Serializable
import java.util.concurrent.Executors
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log

private const val METHOD_CHANNEL = "com.litetv.launcher/method"
private const val EVENT_CHANNEL = "com.litetv.launcher/event"

class MainActivity : FlutterActivity() {
    private val appsWorker = Executors.newSingleThreadExecutor { task ->
        Thread(task, "LiteTV-apps").apply { priority = Thread.NORM_PRIORITY - 1 }
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val launchStarted = SystemClock.elapsedRealtime()
    private var measure = false
    private var sequence = 0
    private var inputSample: InputSample? = null
    private var flutterDisplayed = false

    private data class InputSample(val id: Int, val key: Int, val eventTime: Long, val dispatchUs: Long)

    override fun onCreate(savedInstanceState: Bundle?) {
        measure = intent.getBooleanExtra("litetvMeasure", false)
        if (measure) {
            phase("activity_create", launchStarted - Process.getStartElapsedRealtime())
        }
        super.onCreate(savedInstanceState)
        if (measure) phase("activity_on_create_return", SystemClock.elapsedRealtime() - launchStarted)
    }

    override fun getDartEntrypointArgs(): List<String>? {
        if (!measure) return null
        return buildList {
            add("--litetv-measure")
            if (intent.getBooleanExtra("litetvSkipInventory", false)) add("--litetv-skip-inventory")
        }
    }

    override fun onFlutterUiDisplayed() {
        super.onFlutterUiDisplayed()
        if (measure && !flutterDisplayed) {
            flutterDisplayed = true
            phase("flutter_ui_displayed_callback", SystemClock.elapsedRealtime() - launchStarted)
        }
    }

    private fun phase(name: String, ms: Long) {
        Log.i("LiteTVPerf", "phase=$name ms=$ms")
    }
    private var readyReported = false
    private val systemTools by lazy { SystemTools(this) }
    private val appStores by lazy { AppStores(this) }
    private val deviceDependencies by lazy { DeviceDependencies(this) }
    private val iptv by lazy { IptvBridge(this) }
    private val broadcast by lazy { BroadcastCatalog(this, measure) }
    private var iptvChannel: MethodChannel? = null
    private val ambient by lazy { AmbientMode(this) { apkInstaller.status() == "installing" } }
    private var ambientChannel: MethodChannel? = null
    private val apkInstaller by lazy { ApkInstaller(this) }
    private val trustedApks by lazy { TrustedApks(packageManager, apkInstaller) }
    private var systemChannel: MethodChannel? = null
    private val connectivityMonitor by lazy { ConnectivityMonitor(this) }
    private var connectivityChannel: EventChannel? = null

    val launcherAppsCallbacks = ArrayList<LauncherApps.Callback>()

    private var homeEvents: EventChannel? = null
    private var homeSink: EventChannel.EventSink? = null
    private var pendingHome = false

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.action != Intent.ACTION_MAIN || !intent.hasCategory(Intent.CATEGORY_HOME)) return
        if (ambient.handleHome()) return
        val sink = homeSink
        if (sink == null) pendingHome = true else sink.success(null)
    }

    override fun onResume() {
        super.onResume()
        ambient.foreground(true)
    }

    override fun onPause() {
        ambient.foreground(false)
        super.onPause()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        ambient.focusChanged()
    }

    override fun onUserInteraction() {
        super.onUserInteraction()
        ambient.userInteraction()
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (ambient.handleKey(event)) return true
        if (measure && event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0 &&
            event.keyCode in KeyEvent.KEYCODE_DPAD_UP..KeyEvent.KEYCODE_DPAD_RIGHT) {
            inputSample = InputSample(++sequence, event.keyCode, event.eventTime, SystemClock.elapsedRealtimeNanos() / 1_000)
        }
        return super.dispatchKeyEvent(event)
    }

    private fun appsWork(send: (List<Map<String, Serializable?>>) -> Unit, work: () -> List<Map<String, Serializable?>>) {
        appsWorker.execute {
            val started = SystemClock.elapsedRealtime()
            val apps = runCatching(work).getOrElse {
                Log.w("LiteTVStartup", "app inventory failed: ${it.javaClass.simpleName}")
                mainHandler.post { if (!isDestroyed) send(emptyList()) }
                return@execute
            }
            Log.i("LiteTVStartup", "app inventory count=${apps.size} ms=${SystemClock.elapsedRealtime() - started}")
            mainHandler.post { if (!isDestroyed) send(apps) }
        }
    }

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (measure) phase("flutter_engine_configured", SystemClock.elapsedRealtime() - launchStarted)
        homeEvents = EventChannel(flutterEngine.dartExecutor.binaryMessenger, "com.litetv.launcher/home").also {
            it.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    homeSink = events
                    if (pendingHome) {
                        pendingHome = false
                        events.success(null)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    homeSink = null
                }
            })
        }
        ambientChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.litetv.launcher/ambient")
            .also { it.setMethodCallHandler(ambient::handle) }
        iptvChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.litetv.launcher/iptv").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "pick" -> iptv.pick(result)
                    "last" -> result.success(iptv.last())
                    "history" -> result.success(iptv.history())
                    "play" -> iptv.play(call.arguments as? Map<*, *>, result)
                    "broadcastChannels" -> broadcast.load(result)
                    "broadcastDetails", "broadcastLogo" ->
                        broadcast.details(call.arguments as? String ?: "", result, call.method == "broadcastDetails")
                    "playBroadcast" -> {
                        val id = call.arguments as? String
                        if (id != null && broadcast.play(id)) {
                            savePlayback(this, id)
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
        systemChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.litetv.launcher/system").also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "deviceReport" -> result.success(systemTools.info())
                    "storesAvailable" -> result.success(appStores.available())
                    "openStore" -> result.success(appStores.open(call.arguments as? Map<*, *>))
                    "requestHome" -> systemTools.requestHome(result)
                    "homeSettings" -> result.success(systemTools.openHomeSettings())
                    "previousHome" -> result.success(systemTools.launchPrevious())
                    "developerSettings" -> result.success(tryActivity(Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)))
                    "inputs" -> result.success(systemTools.inputs())
                    "openInput" -> systemTools.openInput(call.arguments as String, result)
                    "sourceMenu" -> result.success(systemTools.openSourceMenu())
                    "hasYaosTv" -> result.success(systemTools.yaosTvIntent() != null)
                    "openYaosTv" -> result.success(systemTools.openYaosTv())
                    "pickApk" -> apkInstaller.pick(result, call.arguments == true)
                    "downloadAurora" -> apkInstaller.run(result) { trustedApks.download(TrustedApk.aurora) }
                    "dependencies" -> result.success(deviceDependencies.report())
                    "systemUpdates" -> result.success(deviceDependencies.showUpdates())
                    "removeDependency" -> result.success(deviceDependencies.removeIfUnchanged(call.arguments as? Map<*, *>))
                    "vpnSettings" -> result.success(tryActivity(Intent(Settings.ACTION_VPN_SETTINGS)))
                    "canInstallApk" -> result.success(apkInstaller.canInstall())
                    "installPermission" -> result.success(apkInstaller.openPermission())
                    "installApk" -> apkInstaller.start(call.arguments as String, result)
                    "installStatus" -> result.success(apkInstaller.status())
                    "discardApk" -> {
                        apkInstaller.discard(call.arguments as String)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        connectivityChannel = EventChannel(flutterEngine.dartExecutor.binaryMessenger, "com.litetv.launcher/connectivity").also {
            it.setStreamHandler(connectivityMonitor)
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getApplications" -> appsWork({ apps ->
                    if (apps.isEmpty()) result.error("inventory_unavailable", null, null) else result.success(apps)
                }) { getApplications(call.arguments as? Map<*, *>) }
                "uiReady" -> {
                    if (!readyReported) {
                        readyReported = true
                        reportFullyDrawn()
                        Log.i("LiteTVStartup", "cached home ready ms=${SystemClock.elapsedRealtime() - launchStarted}")
                        if (measure) phase("ui_ready", SystemClock.elapsedRealtime() - launchStarted)
                    }
                    result.success(null)
                }
                "perfFocusAvailable" -> {
                    if (measure) phase("first_focus_available", SystemClock.elapsedRealtime() - launchStarted)
                    result.success(null)
                }
                "perfStartup" -> {
                    if (measure) {
                        for (name in listOf("dart_binding", "shared_preferences", "dart_app_cache")) {
                            call.argument<Number>(name)?.let { phase(name, it.toLong()) }
                        }
                    }
                    result.success(null)
                }
                "perfNavigation" -> {
                    val stamp = call.argument<Number>("stamp")?.toLong()
                    val key = call.argument<Number>("key")?.toInt()
                    val sample = inputSample
                    if (measure && sample != null && sample.key == key &&
                        (sample.eventTime == stamp || sample.eventTime * 1_000 == stamp)) {
                        inputSample = null
                        val elapsed = SystemClock.elapsedRealtimeNanos() / 1_000 - sample.dispatchUs
                        val focusUs = call.argument<Number>("focusUs")?.toLong()
                        val callbackUs = call.argument<Number>("callbackUs")?.toLong()
                        if (elapsed in 0..3_000_000 && focusUs != null && callbackUs != null) {
                            Log.i("LiteTVPerf", "navigation id=${sample.id} key=$key dartKeyToFocusUs=$focusUs callbackUs=$callbackUs dispatchToAckUs=$elapsed")
                        }
                    }
                    result.success(null)
                }
                "perfFrames" -> {
                    if (measure) {
                        val frames = call.arguments as? List<*>
                        frames.orEmpty().take(32).forEach { item ->
                            val row = item as? List<*> ?: return@forEach
                            if (row.size == 3 && row.all { it is Number }) {
                                Log.i("LiteTVPerf", "frame buildUs=${row[0]} rasterUs=${row[1]} totalUs=${row[2]}")
                            }
                        }
                    }
                    result.success(null)
                }
                "applicationExists" -> result.success(applicationExists(call.arguments as String))
                "launchApp" -> result.success(launchApp(call.arguments as String))
                "openSettings" -> result.success(openSettings())
                "openAppInfo" -> result.success(openAppInfo(call.arguments as String))
                "uninstallApp" -> result.success(uninstallApp(call.arguments as String))
                "isDefaultLauncher" -> result.success(systemTools.isDefaultHome())
                "checkForGetContentAvailability" -> result.success(checkForGetContentAvailability())
                "startAmbientMode" -> result.success(ambient.show())
                else -> throw IllegalArgumentException()
            }
        }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL).setStreamHandler(object : StreamHandler {
            lateinit var launcherAppsCallback: LauncherApps.Callback
            val launcherApps = getSystemService(LAUNCHER_APPS_SERVICE) as LauncherApps
            override fun onListen(arguments: Any?, events: EventSink) {
                launcherAppsCallback = object : LauncherApps.Callback() {
                    override fun onPackageRemoved(packageName: String, user: UserHandle) {
                        events.success(mapOf("action" to "PACKAGE_REMOVED", "packageName" to packageName))
                    }

                    override fun onPackageAdded(packageName: String, user: UserHandle) {
                        publishAppChange(packageName, "PACKAGE_ADDED")
                    }

                    override fun onPackageChanged(packageName: String, user: UserHandle) {
                        publishAppChange(packageName, "PACKAGE_CHANGED")
                    }

                    override fun onPackagesAvailable(packageNames: Array<out String>, user: UserHandle, replacing: Boolean) {
                        appsWork({ applications ->
                            if (applications.isNotEmpty()) {
                                events.success(mapOf("action" to "PACKAGES_AVAILABLE", "activitiesInfo" to applications))
                            }
                        }) { packageNames.mapNotNull(::getApplication) }
                    }

                    private fun publishAppChange(packageName: String, action: String) {
                        appsWork({ apps -> apps.firstOrNull()?.let {
                            events.success(mapOf("action" to action, "activitiyInfo" to it))
                        } }) { listOfNotNull(getApplication(packageName)) }
                    }

                    override fun onPackagesUnavailable(packageNames: Array<out String>, user: UserHandle, replacing: Boolean) {}
                }

                launcherAppsCallbacks.add(launcherAppsCallback)
                launcherApps.registerCallback(launcherAppsCallback)
            }

            override fun onCancel(arguments: Any?) {
                launcherApps.unregisterCallback(launcherAppsCallback)
                launcherAppsCallbacks.remove(launcherAppsCallback)
            }
        })
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        homeEvents?.setStreamHandler(null)
        homeEvents = null
        homeSink = null
        ambientChannel?.setMethodCallHandler(null)
        ambientChannel = null
        iptvChannel?.setMethodCallHandler(null)
        iptvChannel = null
        systemChannel?.setMethodCallHandler(null)
        systemChannel = null
        connectivityMonitor.onCancel(null)
        connectivityChannel?.setStreamHandler(null)
        connectivityChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Deprecated("Android activity results for the document picker")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!systemTools.onActivityResult(requestCode) && !systemTools.onInputResult(requestCode, resultCode) && !apkInstaller.onActivityResult(requestCode, resultCode, data) && !iptv.onResult(requestCode, resultCode, data) && !ambient.onResult(requestCode, resultCode, data)) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun onDestroy() {
        appsWorker.shutdownNow()
        ambient.close()
        iptv.close()
        broadcast.close()
        apkInstaller.close()
        val launcherApps = getSystemService(LAUNCHER_APPS_SERVICE) as LauncherApps
        launcherAppsCallbacks.forEach(launcherApps::unregisterCallback)
        super.onDestroy()
    }

    private fun getApplications(known: Map<*, *>?): List<Map<String, Serializable?>> {
        val seen = mutableSetOf<String>()
        val versions = packageManager.getInstalledPackages(0).associate {
            it.packageName to (it.versionName ?: "(unknown)")
        }
        return listOf(false, true).flatMap { sideloaded ->
            queryIntentActivities(sideloaded).filter { seen.add(it.packageName) }.mapNotNull { activity ->
                val packageName = activity.packageName
                runCatching {
                    buildAppMap(activity, sideloaded, known?.get(packageName) as? String, versions[packageName])
                }.getOrNull()
            }
        }
    }

    private fun getApplication(packageName: String): Map<String, Serializable?>? {
        return packageManager.getLeanbackLaunchIntentForPackage(packageName)
            ?.resolveActivityInfo(packageManager, 0)
            ?.let { buildAppMap(it, false) }
            ?: return packageManager.getLaunchIntentForPackage(packageName)
                ?.resolveActivityInfo(packageManager, 0)
                ?.let { buildAppMap(it, true) }
    }

    private fun applicationExists(packageName: String) = try {
        val flag = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            PackageManager.MATCH_UNINSTALLED_PACKAGES
        } else {
            @Suppress("DEPRECATION")
            PackageManager.GET_UNINSTALLED_PACKAGES
        }
        packageManager.getApplicationInfo(packageName, flag)
        true
    } catch (e: PackageManager.NameNotFoundException) {
        false
    }

    private fun queryIntentActivities(sideloaded: Boolean) = packageManager
            .queryIntentActivities(Intent(ACTION_MAIN, null)
                    .addCategory(if (sideloaded) CATEGORY_LAUNCHER else CATEGORY_LEANBACK_LAUNCHER), 0)
            .map(ResolveInfo::activityInfo)

    private fun buildAppMap(
        activityInfo: ActivityInfo,
        sideloaded: Boolean,
        known: String? = null,
        versionFromSnapshot: String? = null,
    ): Map<String, Serializable?> {
        val version = versionFromSnapshot ?: packageManager.getPackageInfo(activityInfo.packageName, 0).versionName ?: "(unknown)"
        return buildMap {
            put("name", activityInfo.loadLabel(packageManager).toString())
            put("packageName", activityInfo.packageName)
            put("version", version)
            put("sideloaded", sideloaded)
            if (version != known) {
                put("banner", activityInfo.loadBanner(packageManager)?.let { drawableToByteArray(it, 400) })
                put("icon", activityInfo.loadIcon(packageManager)?.let { drawableToByteArray(it, 128) })
            }
        }
    }

    private fun launchApp(packageName: String) = try {
        val intent = packageManager.getLeanbackLaunchIntentForPackage(packageName)
                ?: packageManager.getLaunchIntentForPackage(packageName)
        startActivity(intent)
        true
    } catch (e: Exception) {
        false
    }

    private fun openSettings() = try {
        startActivity(Intent(Settings.ACTION_SETTINGS))
        true
    } catch (e: Exception) {
        false
    }

    private fun openAppInfo(packageName: String) = try {
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                .setData(Uri.fromParts("package", packageName, null))
                .let(::startActivity)
        true
    } catch (e: Exception) {
        false
    }

    private fun uninstallApp(packageName: String) = try {
        Intent(ACTION_DELETE)
                .setData(Uri.fromParts("package", packageName, null))
                .let(::startActivity)
        true
    } catch (e: Exception) {
        false
    }

    private fun checkForGetContentAvailability() = try {
        val intentActivities = packageManager.queryIntentActivities(Intent(ACTION_GET_CONTENT, null).setTypeAndNormalize("image/*"), 0)
        intentActivities.isNotEmpty()
    } catch (e: Exception) {
        false
    }

     private fun drawableToByteArray(drawable: Drawable, maxEdge: Int): ByteArray? {
        if (drawable.intrinsicWidth <= 0 || drawable.intrinsicHeight <= 0) {
            return null
        }

        fun drawableToBitmap(drawable: Drawable): Bitmap {
            val scale = minOf(1.0, maxEdge.toDouble() / maxOf(drawable.intrinsicWidth, drawable.intrinsicHeight))
            val width = maxOf(1, (drawable.intrinsicWidth * scale).toInt())
            val height = maxOf(1, (drawable.intrinsicHeight * scale).toInt())
            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            drawable.setBounds(0, 0, canvas.width, canvas.height)
            drawable.draw(canvas)
            return bitmap
        }

        val bitmap = drawableToBitmap(drawable)
        val stream = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
        bitmap.recycle()
        return stream.toByteArray()
    }
}
