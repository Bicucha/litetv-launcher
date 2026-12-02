package com.litetv.launcher

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.tv.TvContract
import android.media.tv.TvInputInfo
import android.media.tv.TvInputManager
import android.net.Uri
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

internal class BroadcastCatalog(private val activity: Activity, private val diagnostics: Boolean) {
    private val worker = Executors.newSingleThreadExecutor()
    private var channels = emptyMap<String, NativeChannel>()

    private data class NativeChannel(val uri: Uri, val authority: String, val route: Intent?, val locked: Boolean)
    private data class Logo(val bytes: ByteArray, val expiresAt: Long)

    // Accessed only by the catalog worker. EPG refreshes do not invalidate logos.
    private val logos = LinkedHashMap<Uri, Logo>(16, 0.75f, true)
    private var logoBytes = 0

    fun load(result: MethodChannel.Result) {
        val requested = tick()
        worker.execute {
            val started = tick()
            val inputs = try {
                activity.getSystemService(TvInputManager::class.java)?.tvInputList.orEmpty().associateBy { it.id }
            } catch (_: RuntimeException) {
                activity.runOnUiThread { result.error("broadcast_unavailable", null, null) }
                return@execute
            }
            val rows = linkedMapOf<String, Map<String, Any?>>()
            var yaosComponentResolved = false
            var yaosComponent: android.content.ComponentName? = null
            val targets = mutableMapOf<String, NativeChannel>()
            var complete = true
            fun read(uri: Uri) {
                var scanned = 0
                var added = 0
                val inputsSeen = linkedMapOf<String, Int>()
                try {
                    val providerCursor = activity.contentResolver.query(uri, columns, null, null, null)
                    // The optional HiSi adapter returns null on other tuner platforms.
                    if (providerCursor == null && uri.authority != HISI_PROVIDER) {
                        complete = false
                        Log.i(TAG, "${uri.authority}: provider returned no cursor")
                    }
                    providerCursor?.use { cursor ->
                        while (scanned < 10000 && cursor.moveToNext()) {
                            scanned++
                            val inputId = cursor.string("input_id") ?: continue
                            val type = cursor.string("type").orEmpty()
                            val browsable = cursor.getInt(cursor.getColumnIndexOrThrow("browsable")) == 1
                            val searchable = cursor.getInt(cursor.getColumnIndexOrThrow("searchable")) == 1
                            val key = "$inputId | $type | browsable=$browsable | searchable=$searchable | registered=${inputId in inputs}"
                            inputsSeen[key] = (inputsSeen[key] ?: 0) + 1
                            val input = inputs[inputId] ?: continue
                            val kind = when {
                                input.serviceInfo.packageName == "com.yandex.tv.input.efir" -> "yaos"
                                input.type == TvInputInfo.TYPE_TUNER && type in terrestrialTypes -> "antenna"
                                else -> continue
                            }
                            val rowId = cursor.getLong(cursor.getColumnIndexOrThrow("_id"))
                            if (rowId <= 0 || !(browsable || kind == "yaos" && searchable && uri.authority in yaosProviders)) continue
                            val name = cursor.string("display_name")?.trim()?.takeIf { it.isNotEmpty() } ?: continue
                            val id = "tif:$inputId:$rowId"
                            if (id in rows) continue
                            val uriForChannel = TvContract.buildChannelUri(rowId)
                            val route = if (kind == "yaos") {
                                if (!yaosComponentResolved) {
                                    yaosComponent = launchIntent(uriForChannel, kind)?.component
                                    yaosComponentResolved = true
                                }
                                yaosComponent?.let { Intent(Intent.ACTION_VIEW, uriForChannel).setComponent(it) }
                            } else {
                                launchIntent(uriForChannel, kind)
                            }
                            val locked = cursor.getInt(cursor.getColumnIndexOrThrow("locked")) == 1
                            targets[id] = NativeChannel(uriForChannel, uri.authority ?: TvContract.AUTHORITY, route, locked)
                            added++
                            rows[id] = mapOf(
                                "id" to id, "name" to name, "kind" to kind,
                                "number" to cursor.string("display_number").orEmpty(),
                                "blocked" to locked,
                                "available" to (route != null),
                            )
                        }
                    }
                } catch (error: RuntimeException) {
                    complete = false
                    Log.i(TAG, "${uri.authority}: ${error.javaClass.simpleName}")
                }
                Log.i(TAG, "${uri.authority}: rows=$scanned usable=$added")
                for ((key, count) in inputsSeen.entries.take(15)) Log.i(TAG, "source count=$count $key")
            }
            read(TvContract.Channels.CONTENT_URI)
            if (activity.checkSelfPermission(YAOS_PERMISSION) == PackageManager.PERMISSION_GRANTED) {
                for (authority in yaosProviders) {
                    val provider = activity.packageManager.resolveContentProvider(authority, 0)
                    if (provider?.packageName == "com.yandex.tv.input.efir" && provider.exported && provider.enabled) {
                        read(TvContract.Channels.CONTENT_URI.buildUpon().authority(authority).build())
                    }
                }
            }
            Log.i(TAG, "discovered yaos=${rows.values.count { it["kind"] == "yaos" }} antenna=${rows.values.count { it["kind"] == "antenna" }}")
            activity.runOnUiThread {
                if (diagnostics) Log.i("LiteTVPerf", "catalog rows=${rows.size} queueUs=${started - requested} totalUs=${tick() - requested}")
                if (complete) {
                    channels = targets
                    result.success(rows.values.toList())
                } else {
                    result.error("broadcast_unavailable", null, null)
                }
            }
        }
    }

    private fun launchIntent(uri: Uri, kind: String): Intent? {
        val intent = Intent(Intent.ACTION_VIEW, uri)
        if (kind == "yaos") intent.setPackage("com.yandex.tv.live")
        val matches = activity.packageManager.queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY)
            .map { it.activityInfo }.filter {
                it.exported && it.enabled && it.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_SYSTEM != 0 &&
                    (it.permission == null || activity.checkSelfPermission(it.permission) == PackageManager.PERMISSION_GRANTED)
            }
        val info = matches.firstOrNull { it.packageName == "com.yandex.tv.live" &&
            it.name == "com.yandex.tv.live.playback.ChannelPlaybackActivity" } ?: matches.singleOrNull() ?: return null
        return intent.setClassName(info.packageName, info.name)
    }

    fun play(id: String): Boolean = channels[id]?.takeUnless { it.locked }?.route?.let(activity::tryActivity) ?: false

    fun details(id: String, result: MethodChannel.Result, includeGuide: Boolean) {
        val channel = channels[id]
        if (channel == null) {
            result.success(null)
            return
        }
        val requested = tick()
        worker.execute {
            val started = tick()
            val logo = runCatching { cachedLogo(channel) }.getOrNull()
            val logoDone = tick()
            val programs = if (includeGuide) runCatching { readPrograms(channel) }.getOrDefault(emptyList()) else emptyList()
            val guideDone = tick()
            activity.runOnUiThread {
                if (diagnostics) Log.i("LiteTVPerf", "details queueUs=${started - requested} logoUs=${logoDone - started} epgUs=${guideDone - logoDone} bytes=${logo?.size ?: 0}")
                result.success(mapOf("logo" to logo, "programs" to programs))
            }
        }
    }

    private fun tick(): Long = if (diagnostics) SystemClock.elapsedRealtimeNanos() / 1_000 else 0

    private fun cachedLogo(channel: NativeChannel): ByteArray? {
        val uri = TvContract.buildChannelLogoUri(channel.uri).buildUpon().authority(channel.authority).build()
        val now = SystemClock.uptimeMillis()
        logos[uri]?.let { cached ->
            if (cached.expiresAt > now) {
                if (diagnostics) Log.i("LiteTVPerf", "logo_cache hit bytes=${cached.bytes.size}")
                return cached.bytes
            }
            logoBytes -= cached.bytes.size
            logos.remove(uri)
        }
        val bytes = readLogo(uri) ?: return null
        if (bytes.size <= MAX_LOGO_BYTES) {
            while (logos.size >= MAX_LOGOS || logoBytes + bytes.size > MAX_LOGO_BYTES) {
                val eldest = logos.entries.iterator()
                logoBytes -= eldest.next().value.bytes.size
                eldest.remove()
            }
            logos[uri] = Logo(bytes, now + LOGO_TTL_MS)
            logoBytes += bytes.size
        }
        return bytes
    }

    private fun readLogo(uri: Uri): ByteArray? {
        val start = tick()
        val resolver = activity.contentResolver
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) }
        val bounds = tick()
        if (options.outWidth <= 0 || options.outHeight <= 0) return null
        var sample = 1
        while (maxOf(options.outWidth, options.outHeight) / sample > 160) sample *= 2
        options.inJustDecodeBounds = false
        options.inSampleSize = sample
        val bitmap = resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) } ?: return null
        val decoded = tick()
        try {
            val bytes = ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
            if (diagnostics) Log.i("LiteTVPerf", "logo boundsUs=${bounds - start} decodeUs=${decoded - bounds} encodeUs=${tick() - decoded}")
            return bytes
        } finally {
            bitmap.recycle()
        }
    }

    private fun readPrograms(channel: NativeChannel): List<List<Any>> {
        val now = System.currentTimeMillis()
        val programs = TvContract.buildProgramsUriForChannel(channel.uri, now, now + 6 * 60 * 60 * 1000)
            .buildUpon().authority(channel.authority).build()
        val columns = arrayOf("start_time_utc_millis", "end_time_utc_millis", "title")
        return activity.contentResolver.query(programs, columns, null, null, "${columns.first()} ASC")?.use { cursor ->
            buildList {
                while (size < 2 && cursor.moveToNext()) {
                    val title = cursor.getString(2) ?: continue
                    val start = cursor.getLong(0)
                    val end = cursor.getLong(1)
                    if (end > now && end > start && title.isNotBlank()) add(listOf(start, end, title))
                }
            }
        }.orEmpty()
    }

    fun close() = worker.shutdownNow()

    private fun Cursor.string(column: String): String? = getString(getColumnIndexOrThrow(column))

    private companion object {
        const val TAG = "LiteTVBroadcast"
        const val MAX_LOGOS = 48
        const val MAX_LOGO_BYTES = 256 * 1024
        const val LOGO_TTL_MS = 10L * 60 * 1000
        const val HISI_PROVIDER = "com.yandex.tv.channels_hisi_proxy"
        val yaosProviders = listOf("com.yandex.tv.channels_redirect_proxy", HISI_PROVIDER)
        const val YAOS_PERMISSION = "yandex.tv.permission.ACCESS_TV_SOURCE"
        val terrestrialTypes = setOf(TvContract.Channels.TYPE_DVB_T, TvContract.Channels.TYPE_DVB_T2)
        val columns = arrayOf("_id", "input_id", "type", "browsable", "searchable", "locked", "display_name", "display_number")
    }
}
