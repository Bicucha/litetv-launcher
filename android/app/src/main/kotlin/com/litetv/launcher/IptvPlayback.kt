package com.litetv.launcher

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.widget.FrameLayout
import android.widget.TextView
import android.widget.Button
import android.widget.LinearLayout
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.SystemClock
import android.util.Log
import androidx.media3.common.C
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import java.net.UnknownHostException
import java.net.SocketTimeoutException
import javax.net.ssl.SSLException
import androidx.media3.common.AudioAttributes
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import org.json.JSONArray
import java.util.concurrent.Executors

private const val PLAYBACK = "litetv_iptv"

private fun storedHistory(context: Context): List<String> {
    val preferences = context.getSharedPreferences(PLAYBACK, Context.MODE_PRIVATE)
    val json = runCatching { JSONArray(preferences.getString("history", "[]")) }.getOrElse { JSONArray() }
    return if (json.length() == 0) listOfNotNull(preferences.getString("last", null))
    else (0 until minOf(json.length(), 30)).map { json.getString(it) }
}

internal fun savePlayback(context: Context, id: String) {
    val ids = listOf(id) + storedHistory(context).filterNot { it == id }
    context.getSharedPreferences(PLAYBACK, Context.MODE_PRIVATE).edit()
        .putString("last", id)
        .putString("history", JSONArray(ids.take(30)).toString())
        .apply()
}
internal data class Channel(val id: String, val name: String, val url: Uri, val hls: Boolean, val now: String?, val next: String?)
internal data class Lineup(val channels: List<Channel>, val index: Int, val english: Boolean)

internal class IptvBridge(private val activity: Activity) {
    private var picker: MethodChannel.Result? = null
    private var playback: MethodChannel.Result? = null
    private val worker = Executors.newSingleThreadExecutor()

    fun pick(result: MethodChannel.Result) {
        if (picker != null) {
            result.error("busy", null, null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
        try {
            picker = result
            activity.startActivityForResult(intent, PICK)
        } catch (_: RuntimeException) {
            picker = null
            result.error("no_picker", null, null)
        }
    }

    fun history() = storedHistory(activity)
    fun last() = history().firstOrNull()

    fun play(args: Map<*, *>?, result: MethodChannel.Result) {
        if (playback != null || args == null) {
            result.error("busy", null, null)
            return
        }
        val list = (args["channels"] as? List<*>)?.take(10_000).orEmpty().mapNotNull { item ->
            val data = item as? Map<*, *> ?: return@mapNotNull null
            val id = data["id"] as? String ?: return@mapNotNull null
            val name = data["name"] as? String ?: return@mapNotNull null
            val url = (data["url"] as? String)?.let(Uri::parse) ?: return@mapNotNull null
            if (url.scheme !in listOf("http", "https") || url.host.isNullOrEmpty() || url.userInfo != null) return@mapNotNull null
            Channel(id, name, url, data["hls"] == true, data["now"] as? String, data["next"] as? String)
        }
        val index = list.indexOfFirst { it.id == args["selected"] }
        if (index < 0) {
            result.error("invalid_channel", null, null)
            return
        }
        IptvActivity.lineup = Lineup(list, index, args["english"] == true)
        playback = result
        activity.startActivityForResult(Intent(activity, IptvActivity::class.java), PLAY)
    }

    fun onResult(code: Int, status: Int, intent: Intent?): Boolean {
        if (code == PLAY) {
            playback?.success(last())
            playback = null
            IptvActivity.lineup = null
            return true
        }
        if (code != PICK) return false
        val result = picker ?: return true
        picker = null
        val uri = intent?.data
        if (status != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return true
        }
        worker.execute {
            try {
                val bytes = activity.contentResolver.openInputStream(uri)?.use { input ->
                    val out = ByteArrayOutputStream()
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        if (out.size() + count > 16 * 1024 * 1024) error("source_too_large")
                        out.write(buffer, 0, count)
                    }
                    out.toByteArray()
                } ?: error("read_failed")
                activity.runOnUiThread { result.success(bytes) }
            } catch (_: Exception) {
                activity.runOnUiThread { result.error("read_failed", null, null) }
            }
        }
        return true
    }

    fun close() {
        worker.shutdown()
    }

    private companion object {
        const val PLAY = 7121
        const val PICK = 7122
    }
}

@androidx.annotation.OptIn(markerClass = [UnstableApi::class])
class IptvActivity : Activity() {
    private lateinit var view: PlayerView
    private lateinit var message: TextView
    private lateinit var recovery: LinearLayout
    private lateinit var retryButton: Button
    private var diagnostic = ""
    private var openedAt = 0L
    private var rendered = false
    private var stopping = false
    private val deadline = Runnable { playbackFailure(null) }
    private lateinit var session: Lineup
    private var player: ExoPlayer? = null
    private val retries = Handler(Looper.getMainLooper())
    private var index = 0

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val data = lineup
        if (data == null) {
            finish()
            return
        }
        session = data
        index = state?.getInt("index")?.takeIf { it in session.channels.indices } ?: data.index
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        view = PlayerView(this).apply {
            useController = false
            setShutterBackgroundColor(Color.BLACK)
        }
        message = TextView(this).apply {
            setTextColor(Color.WHITE)
            setBackgroundColor(0xcd151922.toInt())
            textSize = 19f
            setPadding(24, 14, 24, 14)
            visibility = View.GONE
        }
        retryButton = Button(this).apply {
            text = t("Повторить", "Retry")
            setOnClickListener { tune(index) }
        }
        recovery = LinearLayout(this).apply {
            gravity = Gravity.CENTER
            visibility = View.GONE
            addView(retryButton)
            addView(Button(context).apply {
                text = t("Каналы", "Channels")
                setOnClickListener { showChannels() }
            })
            addView(Button(context).apply {
                text = t("Диагностика", "Diagnostics")
                setOnClickListener {
                    AlertDialog.Builder(this@IptvActivity)
                        .setTitle(text).setMessage(diagnostic)
                        .setPositiveButton(t("Закрыть", "Close"), null).show()
                }
            })
        }
        setContentView(FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            addView(view, FrameLayout.LayoutParams(-1, -1))
            addView(message, FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply {
                topMargin = 36
            })
            addView(recovery, FrameLayout.LayoutParams(-2, -2, Gravity.CENTER))
        })
        if (android.os.Build.VERSION.SDK_INT >= 30) {
            window.insetsController?.apply {
                systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                hide(WindowInsets.Type.systemBars())
            }
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = 5894
        }
    }

    override fun onStart() {
        super.onStart()
        stopping = false
        if (!::session.isInitialized) return
        val http = DefaultHttpDataSource.Factory()
            .setConnectTimeoutMs(6000)
            .setReadTimeoutMs(8000)
        val playback = ExoPlayer.Builder(this, DefaultRenderersFactory(this).setEnableDecoderFallback(true))
            .setMediaSourceFactory(DefaultMediaSourceFactory(DefaultDataSource.Factory(this, http)))
            .setLoadControl(DefaultLoadControl.Builder()
                .setBufferDurationsMs(5000, 16000, 1000, 1500)
                .setTargetBufferBytes(12 * 1024 * 1024)
                .setPrioritizeTimeOverSizeThresholds(false)
                .build())
            .setDetachSurfaceTimeoutMs(450)
            .setReleaseTimeoutMs(600)
            .build().apply {
                setAudioAttributes(AudioAttributes.DEFAULT, true)
                addListener(object : Player.Listener {
                    override fun onPlaybackStateChanged(state: Int) {
                        if (state == Player.STATE_READY) {
                            if (rendered || (!currentTracks.containsType(C.TRACK_TYPE_VIDEO) &&
                                    currentTracks.isTypeSelected(C.TRACK_TYPE_AUDIO))) playbackReady()
                        } else if (state == Player.STATE_BUFFERING) {
                            show(loadingLabel())
                            armDeadline()
                        } else if (state == Player.STATE_ENDED && !rendered) {
                            playbackFailure(null)
                        }
                    }

                    override fun onRenderedFirstFrame() = playbackReady()

                    override fun onPlayerError(error: PlaybackException) = playbackFailure(error)
                })
            }
        player = playback
        view.player = playback
        tune(index)
    }

    override fun onSaveInstanceState(state: Bundle) {
        state.putInt("index", index)
        super.onSaveInstanceState(state)
    }

    override fun onStop() {
        stopping = true
        retries.removeCallbacksAndMessages(null)
        if (::view.isInitialized) view.player = null
        player?.release()
        player = null
        super.onStop()
    }

    private fun t(ru: String, en: String) = if (session.english) en else ru

    private fun show(text: String) {
        message.text = text
        message.visibility = View.VISIBLE
    }

    private fun loadingLabel() = session.channels[index].name + " · " + t("Загрузка…", "Loading…")

    private fun armDeadline() {
        retries.removeCallbacks(deadline)
        retries.postDelayed(deadline, 18000)
    }

    private fun playbackReady() {
        retries.removeCallbacks(deadline)
        if (!rendered) {
            rendered = true
            savePlayback(this, session.channels[index].id)
            Log.i("LiteTVIptv", "rendered channel=${session.channels[index].url.host} ms=${SystemClock.elapsedRealtime()-openedAt} video=${player?.videoFormat?.sampleMimeType} audio=${player?.audioFormat?.sampleMimeType}")
        }
        message.visibility = View.GONE
    }

    private fun playbackFailure(error: PlaybackException?) {
        if (stopping || recovery.visibility == View.VISIBLE) return
        retries.removeCallbacks(deadline)
        val errorChain = generateSequence<Throwable>(error) { it.cause }.take(10).toList()
        val http = errorChain.filterIsInstance<HttpDataSource.InvalidResponseCodeException>().firstOrNull()?.responseCode
        val manager = getSystemService(ConnectivityManager::class.java)
        val capabilities = manager?.getNetworkCapabilities(manager.activeNetwork)
        val vpn = capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
        val code = error?.errorCode ?: PlaybackException.ERROR_CODE_TIMEOUT
        val summary = when {
            http in listOf(401, 403, 451) -> t("Источник ограничил доступ. Возможна подписка или региональное ограничение.", "The source restricted access. A subscription or regional restriction may apply.")
            http in listOf(404, 410) -> t("Этот поток удалён у источника.", "This stream was removed by the source.")
            http != null -> t("Источник ответил ошибкой HTTP $http.", "The source returned HTTP $http.")
            errorChain.any { it is UnknownHostException } -> t("DNS не нашёл адрес источника.", "DNS could not resolve the source.")
            errorChain.any { it is SSLException } -> t("Не удалось установить защищённое соединение TLS.", "Could not establish a secure TLS connection.")
            code in 4000..5999 -> t("Телевизор не смог декодировать видео или звук.", "The device could not decode the video or audio.")
            code in 3000..3999 -> t("Поток имеет неподдерживаемый или повреждённый формат.", "The stream is unsupported or malformed.")
            capabilities == null -> t("Нет подключения к сети.", "No network connection.")
            code == 1003 || code == 2002 || errorChain.any { it is SocketTimeoutException } ->
                t("Время ожидания потока истекло.", "The stream timed out.")
            else -> t("Не удалось воспроизвести поток.", "The stream could not be played.")
        }
        val source = session.channels[index]
        diagnostic = listOfNotNull(
            source.url.host,
            "Media3: ${error?.errorCodeName ?: "START_TIMEOUT"} ($code)",
            http?.let { "HTTP $it" },
            "VPN: ${vpn?.toString() ?: "unknown"}",
            "T: ${SystemClock.elapsedRealtime() - openedAt} ms",
            "V: ${player?.videoFormat?.sampleMimeType ?: "-"}",
            "A: ${player?.audioFormat?.sampleMimeType ?: "-"}",
            errorChain.drop(1).joinToString(" / ") { it.javaClass.simpleName }.takeIf { it.isNotEmpty() },
        ).joinToString("\n")
        Log.w("LiteTVIptv", diagnostic.replace('\n', ' '))
        show(summary)
        recovery.visibility = View.VISIBLE
        player?.stop()
        retryButton.requestFocus()
    }

    private fun tune(position: Int) {
        retries.removeCallbacksAndMessages(null)
        recovery.visibility = View.GONE
        rendered = false
        openedAt = SystemClock.elapsedRealtime()
        index = Math.floorMod(position, session.channels.size)
        val channel = session.channels[index]
        val stream = MediaItem.Builder().setUri(channel.url)
        if (channel.hls) stream.setMimeType(MimeTypes.APPLICATION_M3U8)
        show(loadingLabel())
        armDeadline()
        player?.apply {
            setMediaItem(stream.build())
            prepare()
            play()
        }
    }

    private fun showChannels() {
        val names = session.channels.map { channel ->
            buildString {
                append(channel.name)
                channel.now?.let { append("\n" + t("Сейчас", "Now") + " · " + it) }
                channel.next?.let { append("\n" + t("Далее", "Next") + " · " + it) }
            }
        }.toTypedArray()
        val dialog = AlertDialog.Builder(this)
            .setTitle(t("Телеканалы", "Channels"))
            .setSingleChoiceItems(names, index) { box, selection ->
                tune(selection)
                box.dismiss()
            }
            .create()
        dialog.setOnShowListener {
            val density = resources.displayMetrics.density
            val focus = android.graphics.drawable.GradientDrawable().apply {
                setColor(0xff334b74.toInt())
                cornerRadius = 7 * density
                setStroke((3 * density).toInt(), android.graphics.Color.WHITE)
            }
            dialog.listView.selector = android.graphics.drawable.StateListDrawable().apply {
                addState(intArrayOf(android.R.attr.state_focused), focus)
                addState(intArrayOf(), android.graphics.drawable.ColorDrawable(android.graphics.Color.TRANSPARENT))
            }
            dialog.listView.requestFocus()
            dialog.listView.setSelection(index)
        }
        dialog.show()
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (!::session.isInitialized || recovery.visibility == View.VISIBLE) return super.dispatchKeyEvent(event)
        val key = event.keyCode
        val supported = key in listOf(
            KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_MENU,
            KeyEvent.KEYCODE_CHANNEL_UP, KeyEvent.KEYCODE_CHANNEL_DOWN,
            KeyEvent.KEYCODE_DPAD_UP, KeyEvent.KEYCODE_DPAD_DOWN, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE,
        )
        if (!supported) return super.dispatchKeyEvent(event)
        if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
            when (key) {
                KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_MENU -> showChannels()
                KeyEvent.KEYCODE_CHANNEL_UP, KeyEvent.KEYCODE_DPAD_UP -> tune(index - 1)
                KeyEvent.KEYCODE_CHANNEL_DOWN, KeyEvent.KEYCODE_DPAD_DOWN -> tune(index + 1)
                KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> player?.let { if (it.isPlaying) it.pause() else it.play() }
            }
        }
        return true
    }

    companion object {
        internal var lineup: Lineup? = null
    }
}