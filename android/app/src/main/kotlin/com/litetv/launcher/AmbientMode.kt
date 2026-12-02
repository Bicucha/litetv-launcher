package com.litetv.launcher

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.ActivityNotFoundException
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.media.MediaCodecList
import android.util.Log
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.provider.OpenableColumns
import android.provider.Settings
import android.text.format.DateFormat
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import androidx.media3.common.AudioAttributes
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.Date
import java.util.UUID
import java.util.concurrent.Executors

@androidx.annotation.OptIn(markerClass = [UnstableApi::class])
internal class AmbientMode(
    private val activity: Activity,
    private val apkInstalling: () -> Boolean,
) {
    private val preferences = activity.getSharedPreferences("litetv_ambient", Context.MODE_PRIVATE)
    private val handler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val cache = File(activity.cacheDir, "ambient-videos")
    private val local = File(activity.filesDir, "ambient-videos")
    private val bundledVideos by lazy { activity.assets.list("ambient").orEmpty().toSet() }

    private fun bundled(clip: AmbientClip): Uri? {
        val name = "${clip.id}.mp4"
        return if (name in bundledVideos) Uri.parse("asset:///ambient/$name") else null
    }
    private var picker: MethodChannel.Result? = null
    private var foreground = false
    private var lastInteraction = 0L
    private var blocked = false
    private var timedOut = false
    private var swallowedKey: Int? = null
    private var pausedOverlayAt: Long? = null
    private var opening: FrameLayout? = null
    private var previousFocus: View? = null
    private var fallback: View? = null
    private var video: PlayerView? = null
    private var playback: ExoPlayer? = null
    private data class Video(val id: String, val uri: Uri)
    private var videos = emptyList<Video>()
    private val remaining = ArrayDeque<Video>()
    private val failedVideos = mutableSetOf<String>()
    private var currentVideo: Video? = null
    private var preview = false
    private var inheritedKeepAwake = false
    private var videoStarted = 0L
    private var clockSlot = 0
    private var previousUi = 0
    private var clock: TextView? = null

    private fun idleMinutes() = preferences.getInt("idle", 5)
    private fun clipMinutes() = preferences.getInt("interval", 0)
    private fun sleepMinutes() = preferences.getInt("sleep", 0)
    private fun quality() = preferences.getInt("quality", 0).takeIf { it != 0 }
        ?: if (Process.is64Bit()) 720 else 480
    private fun cacheBytes() = preferences.getInt("cacheLimit", 64) * MIB
    private fun enabled() = preferences.getBoolean("enabled", true)
    private fun selected() = preferences.getStringSet("themes", null) ?: ambientCatalog.map { it.id }.toSet()

    private val idle = Runnable {
        if (foreground && activity.hasWindowFocus() && !blocked && !timedOut) {
            if (apkInstalling()) handler.postDelayed(idleTask(), 3000)
            else if (show()) android.util.Log.i("LiteTVAmbient", "idle started ms=${SystemClock.uptimeMillis() - lastInteraction}")
        }
    }
    private fun idleTask(): Runnable = idle
    private val advance = Runnable { next() }
    private val loadTimeout = Runnable { failed() }
    private val sleep = Runnable {
        timedOut = true
        dismiss()
    }
    private val moveClock = object : Runnable {
        override fun run() {
            val view = clock ?: return
            val positions = listOf(
                Gravity.TOP or Gravity.START, Gravity.BOTTOM or Gravity.END,
                Gravity.TOP or Gravity.END, Gravity.BOTTOM or Gravity.START,
            )
            view.layoutParams = FrameLayout.LayoutParams(-2, -2, positions[clockSlot++ % positions.size]).apply {
                setMargins(50, 42, 50, 42)
            }
            val now = Date()
            view.text = DateFormat.getTimeFormat(activity).format(now) + "  " + DateFormat.getDateFormat(activity).format(now)
            handler.postDelayed(this, MINUTE)
        }
    }

    fun foreground(resumed: Boolean) {
        if (resumed && !foreground) lastInteraction = SystemClock.uptimeMillis()
        foreground = resumed
        if (!resumed) {
            if (opening != null) pausedOverlayAt = SystemClock.uptimeMillis()
            dismiss()
            swallowedKey = null
        }
        schedule()
    }

    fun focusChanged() = schedule()

    fun userInteraction() {
        lastInteraction = SystemClock.uptimeMillis()
        timedOut = false
        schedule()
    }

    private fun schedule() {
        handler.removeCallbacks(idle)
        if (foreground && activity.hasWindowFocus() && enabled() && !blocked && !timedOut && opening == null) {
            handler.postDelayed(idle, (lastInteraction + idleMinutes() * MINUTE - SystemClock.uptimeMillis()).coerceAtLeast(0))
        }
    }

    fun handleHome(): Boolean {
        // Android can pause the activity before delivering a HOME intent to the same instance.
        val paused = pausedOverlayAt
        pausedOverlayAt = null
        if (opening == null && (paused == null || SystemClock.uptimeMillis() - paused > 1500)) return false
        userInteraction()
        dismiss()
        return true
    }

    fun handleKey(event: KeyEvent): Boolean {
        if (event.keyCode == swallowedKey) {
            if (event.action == KeyEvent.ACTION_UP) swallowedKey = null
            return true
        }
        if (opening == null) return false
        if (event.action == KeyEvent.ACTION_DOWN) {
            swallowedKey = event.keyCode
            userInteraction()
            dismiss()
        }
        return true
    }

    fun show(clipId: String? = null): Boolean {
        if (!foreground || blocked || apkInstalling() || opening != null) return false
        val root = activity.findViewById<FrameLayout>(android.R.id.content) ?: return false
        val online = activity.getSystemService(ConnectivityManager::class.java)?.activeNetwork != null
        val clips = if (clipId == null) ambientCatalog.filter { it.id in selected() }
            else ambientCatalog.filter { it.id == clipId }
        videos = clips.mapNotNull { clip ->
            val url = clip.url(quality())
            val uri = bundled(clip) ?: cacheFile(url).takeIf { it.isFile }?.let(Uri::fromFile)
                ?: Uri.parse(url).takeIf { online }
            uri?.let { Video(clip.id, it) }
        } + if (clipId == null) localFiles().map { Video("local:${it.name}", Uri.fromFile(it)) } else emptyList()
        preview = clipId != null
        remaining.clear()
        failedVideos.clear()
        currentVideo = null
        clockSlot = 0
        previousFocus = activity.currentFocus
        val screen = FrameLayout(activity).apply {
            setBackgroundColor(Color.BLACK)
            isFocusableInTouchMode = true
            isClickable = true
            setOnClickListener { userInteraction(); dismiss() }
        }
        opening = screen
        root.addView(screen, FrameLayout.LayoutParams(-1, -1))
        screen.requestFocus()
        inheritedKeepAwake = activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0
        activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        hideBars()
        val atmosphere = AmbientFallback(activity)
        fallback = atmosphere
        screen.addView(atmosphere, FrameLayout.LayoutParams(-1, -1))
        if (videos.isNotEmpty()) createPlayer(screen)
        if (preferences.getBoolean("clock", false)) {
            clock = TextView(activity).apply {
                setTextColor(Color.WHITE)
                textSize = 24f
                setShadowLayer(5f, 0f, 2f, Color.BLACK)
                screen.addView(this)
            }
            moveClock.run()
        }
        handler.removeCallbacks(idle)
        sleepMinutes().takeIf { it != 0 }?.let { handler.postDelayed(sleep, it * MINUTE) }
        return true
    }

    private fun hideBars() {
        if (Build.VERSION.SDK_INT >= 30) {
            activity.window.insetsController?.apply {
                systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                hide(WindowInsets.Type.systemBars())
            }
        } else {
            @Suppress("DEPRECATION")
            activity.window.decorView.let { previousUi = it.systemUiVisibility; it.systemUiVisibility = 5894 }
        }
    }

    private fun createPlayer(screen: FrameLayout) {
        val playerView = PlayerView(activity).apply {
            useController = false
            resizeMode = AspectRatioFrameLayout.RESIZE_MODE_ZOOM
        }
        video = playerView
        screen.addView(playerView, 0, FrameLayout.LayoutParams(-1, -1))
        val network = DefaultHttpDataSource.Factory()
            .setUserAgent(USER_AGENT)
            .setConnectTimeoutMs(6000)
            .setReadTimeoutMs(7000)
        val factory = DefaultMediaSourceFactory(DefaultDataSource.Factory(activity, network))
        playback = ExoPlayer.Builder(activity).setMediaSourceFactory(factory).build().apply {
            val sound = preferences.getBoolean("sound", false)
            setAudioAttributes(AudioAttributes.DEFAULT, sound)
            volume = if (sound) 1f else 0f
            repeatMode = if (preview) Player.REPEAT_MODE_ONE else Player.REPEAT_MODE_OFF
            addAnalyticsListener(object : AnalyticsListener {
                override fun onVideoDecoderInitialized(
                    eventTime: AnalyticsListener.EventTime,
                    decoderName: String,
                    initializedTimestampMs: Long,
                    initializationDurationMs: Long,
                ) {
                    worker.execute {
                        val hardware = if (Build.VERSION.SDK_INT >= 29) runCatching {
                            MediaCodecList(MediaCodecList.ALL_CODECS).codecInfos
                                .firstOrNull { it.name == decoderName || it.canonicalName == decoderName }
                                ?.isHardwareAccelerated
                        }.getOrNull() else null
                        Log.i("LiteTVAmbient", "decoder=$decoderName hardware=${hardware ?: "unknown"}")
                    }
                }
            })
            addListener(object : Player.Listener {
                override fun onRenderedFirstFrame() {
                    handler.removeCallbacks(loadTimeout)
                    if (videoStarted != 0L) return
                    val current = currentVideo ?: return
                    if (!preview) {
                        val visibleIds = videos.map { it.id }.toSet()
                        val played = (preferences.getStringSet("rotation_seen_v2", emptySet()).orEmpty() + current.id)
                            .intersect(visibleIds)
                        preferences.edit().putStringSet("rotation_seen_v2", played)
                            .putString("rotation_last_v2", current.id).apply()
                    }
                    videoStarted = SystemClock.uptimeMillis()
                    Log.i("LiteTVAmbient", "rendered bundled=${current.uri.scheme == "asset"} clip=${current.id.substringBefore(':')} video=${videoFormat?.sampleMimeType}")
                    fallback?.visibility = View.GONE
                    if (!preview && clipMinutes() > 0) handler.postDelayed(advance, clipMinutes() * MINUTE)
                }

                override fun onPlaybackStateChanged(state: Int) {
                    if (state == Player.STATE_ENDED && !preview && playback != null) {
                        handler.removeCallbacks(advance)
                        handler.post(advance)
                    }
                }

                override fun onPlayerError(error: PlaybackException) {
                    handler.removeCallbacks(loadTimeout)
                    handler.post(loadTimeout)
                }
            })
            playerView.player = this
        }
        next()
    }

    private fun next() {
        val player = playback ?: return
        handler.removeCallbacks(advance)
        handler.removeCallbacks(loadTimeout)
        if (remaining.isEmpty()) refillQueue()
        val video = remaining.removeFirstOrNull()
        if (video == null) {
            releasePlayer()
            this.video?.visibility = View.GONE
            fallback?.visibility = View.VISIBLE
            return
        }
        currentVideo = video
        videoStarted = 0
        player.setMediaItem(MediaItem.fromUri(video.uri))
        player.prepare()
        player.play()
        handler.postDelayed(loadTimeout, 12000)
    }

    private fun refillQueue() {
        val playable = videos.filterNot { it.id in failedVideos }
        if (playable.isEmpty()) return
        if (preview) {
            remaining.addAll(playable)
            return
        }
        val seen = preferences.getStringSet("rotation_seen_v2", emptySet()).orEmpty()
        val unseen = playable.filterNot { it.id in seen }
        var candidates = unseen.ifEmpty {
            preferences.edit().remove("rotation_seen_v2").apply()
            playable
        }
        if (preferences.getBoolean("shuffle", true)) candidates = candidates.shuffled()
        val last = preferences.getString("rotation_last_v2", null)
        if (candidates.size > 1 && candidates.first().id == last) candidates = candidates.drop(1) + candidates.first()
        remaining.addAll(candidates)
    }

    private fun failed() {
        if (playback == null) return
        currentVideo?.let { failedVideos.add(it.id) }
        next()
    }

    private fun releasePlayer() {
        handler.removeCallbacks(advance)
        handler.removeCallbacks(loadTimeout)
        video?.player = null
        playback?.release()
        playback = null
    }

    private fun dismiss() {
        val screen = opening ?: return
        opening = null
        handler.removeCallbacks(sleep)
        handler.removeCallbacks(moveClock)
        releasePlayer()
        (screen.parent as? FrameLayout)?.removeView(screen)
        video = null
        fallback = null
        clock = null
        videos = emptyList()
        remaining.clear()
        currentVideo = null
        if (!inheritedKeepAwake || timedOut) activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (Build.VERSION.SDK_INT >= 30) {
            // Android TV's launcher uses the default edge-to-edge bar policy.
            if (!activity.packageManager.hasSystemFeature("android.software.leanback")) {
                activity.window.insetsController?.show(WindowInsets.Type.systemBars())
            }
        } else {
            @Suppress("DEPRECATION")
            activity.window.decorView.systemUiVisibility = previousUi
        }
        previousFocus?.requestFocus()
        previousFocus = null
        schedule()
    }

    fun close() {
        dismiss()
        handler.removeCallbacksAndMessages(null)
        worker.shutdownNow()
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "state" -> result.success(state())
            "save" -> {
                val key = call.argument<String>("key")
                val value = call.argument<Any>("value")
                val edit = preferences.edit()
                when (key) {
                    "enabled", "shuffle", "sound", "clock" -> edit.putBoolean(key, value == true)
                    "idle" -> edit.putInt(key, (value as? Int)?.takeIf { it in listOf(1, 3, 5, 10, 15, 30) } ?: 5)
                    "interval" -> edit.putInt(key, (value as? Int)?.takeIf { it in listOf(0, 1, 3, 5, 10, 15, 30) } ?: 0)
                    "sleep" -> edit.putInt(key, (value as? Int)?.takeIf { it in listOf(0, 30, 60, 120, 180) } ?: 0)
                    "quality" -> edit.putInt(key, (value as? Int)?.takeIf { it in listOf(0, 480, 720, 1080) } ?: 0)
                    "cacheLimit" -> edit.putInt(key, (value as? Int)?.takeIf { it in listOf(32, 64, 128) } ?: 64)
                    "themes" -> edit.putStringSet(key, (value as? List<*>)?.filterIsInstance<String>()?.toSet().orEmpty())
                    else -> { result.notImplemented(); return }
                }
                edit.apply()
                schedule()
                if (key == "cacheLimit") work(result) { evict(); state() } else result.success(state())
            }
            "block" -> { blocked = call.arguments == true; schedule(); result.success(null) }
            "show" -> result.success(show(call.arguments as? String))
            "powerSettings" -> result.success(
                openSettings(Settings.ACTION_DISPLAY_SETTINGS) || openSettings(Settings.ACTION_SETTINGS),
            )
            "dreamSettings" -> result.success(openSettings(Settings.ACTION_DREAM_SETTINGS))
            "import" -> importVideo(result)
            "remove" -> work(result) {
                val id = call.arguments as? String
                localFiles().firstOrNull { it.name == id }?.let {
                    if (it.delete()) preferences.edit().remove("label_${it.name}").apply()
                }
                state()
            }
            "download" -> {
                val clip = ambientCatalog.firstOrNull { it.id == call.arguments }
                if (clip == null) result.error("unknown_clip", null, null)
                else if (bundled(clip) != null) result.success(state())
                else work(result) { download(clip.url(quality())); state() }
            }
            "clearCache" -> work(result) { cache.listFiles()?.forEach(File::delete); state() }
            "source" -> {
                val clip = ambientCatalog.firstOrNull { it.id == call.arguments }
                result.success(clip != null && openSettings(Intent.ACTION_VIEW, Uri.parse(clip.source)))
            }
            else -> result.notImplemented()
        }
    }

    private fun state(): Map<String, Any> = mapOf(
        "enabled" to enabled(), "idle" to idleMinutes(), "interval" to clipMinutes(), "sleep" to sleepMinutes(),
        "quality" to preferences.getInt("quality", 0),
        "cacheLimit" to preferences.getInt("cacheLimit", 64), "themes" to selected().toList(),
        "sound" to preferences.getBoolean("sound", false), "clock" to preferences.getBoolean("clock", false),
        "shuffle" to preferences.getBoolean("shuffle", true),
        "cachedBytes" to (cache.listFiles()?.filter { it.extension == "media" }?.sumOf(File::length) ?: 0L),
        "clips" to ambientCatalog.map {
            mapOf("id" to it.id, "ru" to it.title, "en" to it.titleEnglish, "author" to it.author,
                "license" to it.license, "licenseUrl" to it.licenseUrl, "source" to it.source,
                "cached" to cacheFile(it.url(quality())).isFile, "bundled" to (bundled(it) != null))
        },
        "local" to localFiles().map {
            mapOf("id" to it.name, "label" to (preferences.getString("label_${it.name}", null) ?: it.name))
        },
    )

    private fun openSettings(action: String, uri: Uri? = null): Boolean = try {
        activity.startActivity(Intent(action, uri))
        true
    } catch (_: ActivityNotFoundException) {
        false
    } catch (_: SecurityException) {
        false
    }

    @Suppress("DEPRECATION")
    private fun importVideo(result: MethodChannel.Result) {
        if (picker != null) { result.error("busy", null, null); return }
        try {
            picker = result
            activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                .setType("video/*"), PICK_CODE)
        } catch (_: ActivityNotFoundException) {
            picker = null
            result.error("no_picker", null, null)
        }
    }

    fun onResult(code: Int, status: Int, data: Intent?): Boolean {
        if (code != PICK_CODE) return false
        val result = picker ?: return true
        picker = null
        val uri = data?.data
        if (status == Activity.RESULT_OK && uri != null) {
            work(result) {
                val resolver = activity.contentResolver
                val label = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                    if (it.moveToFirst()) it.getString(0)?.take(120) else null
                } ?: "Video"
                val id = UUID.randomUUID().toString() + ".media"
                val remaining = 256 * MIB - localFiles().sumOf(File::length)
                resolver.openInputStream(uri)?.use { writeMedia(it, File(local, id), minOf(128 * MIB, remaining)) }
                    ?: error("open")
                preferences.edit().putString("label_$id", label).apply()
                state()
            }
        } else result.success(state())
        return true
    }

    private fun work(result: MethodChannel.Result, action: () -> Map<String, Any>) {
        worker.execute {
            val value = runCatching(action)
            handler.post {
                value.fold({ result.success(it) }, { result.error("ambient_io", null, null) })
            }
        }
    }

    private fun localFiles() = local.listFiles()?.filter { it.isFile && it.extension == "media" }.orEmpty()
        .sortedBy(File::lastModified)

    private fun cacheFile(url: String): File {
        val hash = MessageDigest.getInstance("SHA-256").digest(url.toByteArray()).joinToString("") { "%02x".format(it) }
        return File(cache, "$hash.media")
    }

    private fun download(url: String) {
        val target = cacheFile(url)
        if (target.isFile) return
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.instanceFollowRedirects = false
        connection.connectTimeout = 8000
        connection.readTimeout = 8000
        connection.setRequestProperty("User-Agent", USER_AGENT)
        try {
            check(connection.responseCode == 200 && connection.contentType?.startsWith("video/") == true)
            val size = connection.contentLengthLong
            check(size < 0 || size <= cacheBytes())
            connection.inputStream.use { writeMedia(it, target, cacheBytes()) }
            evict()
        } finally {
            connection.disconnect()
        }
    }

    private fun evict() {
        val files = cache.listFiles()?.filter { it.isFile && it.extension == "media" }.orEmpty()
        var bytes = files.sumOf(File::length)
        for (file in files.sortedBy(File::lastModified)) {
            if (bytes <= cacheBytes()) break
            val size = file.length()
            if (file.delete()) bytes -= size
        }
    }

    private fun writeMedia(input: InputStream, target: File, limit: Long) {
        check(limit > 0)
        target.parentFile?.mkdirs()
        val temporary = File(target.parentFile, target.name + ".tmp")
        try {
            temporary.outputStream().use { output ->
                val buffer = ByteArray(64 * 1024)
                val started = SystemClock.elapsedRealtime()
                var total = 0L
                while (true) {
                    val count = input.read(buffer)
                    if (count == -1) break
                    total += count
                    check(total <= limit && SystemClock.elapsedRealtime() - started < 120000)
                    output.write(buffer, 0, count)
                }
                check(total > 0)
            }
            check(temporary.renameTo(target))
        } finally {
            temporary.delete()
        }
    }

    companion object {
        private const val PICK_CODE = 9163
        private const val MINUTE = 60000L
        private const val MIB = 1024L * 1024L
        private const val USER_AGENT = "LiteTV/0.9.1 (Android TV; Ambient Mode)"
    }
}

private class AmbientFallback(context: Context) : View(context) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val started = SystemClock.uptimeMillis()
    override fun onDraw(canvas: Canvas) {
        canvas.drawColor(0xff080c14.toInt())
        val seconds = (SystemClock.uptimeMillis() - started) / 1000.0
        val x = (width * (0.5 + 0.32 * kotlin.math.sin(seconds / 17))).toFloat()
        val y = (height * (0.5 + 0.28 * kotlin.math.cos(seconds / 13))).toFloat()
        val radius = height * 0.19f
        for (layer in 7 downTo 1) {
            paint.color = Color.argb(22, 24, 66, 109)
            canvas.drawCircle(x, y, radius * layer / 7, paint)
        }
        postInvalidateDelayed(100)
    }
}
