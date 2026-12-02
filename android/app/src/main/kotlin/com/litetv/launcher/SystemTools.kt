package com.litetv.launcher

import android.app.Activity
import android.app.role.RoleManager
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.media.tv.TvInputInfo
import android.media.tv.TvInputManager
import android.os.Build
import android.provider.Settings
import android.media.tv.TvContract
import io.flutter.plugin.common.MethodChannel

internal fun Activity.tryActivity(intent: Intent): Boolean = try {
    startActivity(intent)
    true
} catch (_: android.content.ActivityNotFoundException) {
    false
} catch (_: SecurityException) {
    false
}

internal class SystemTools(private val activity: Activity) {
    private val pm = activity.packageManager
    private val prefs = activity.getSharedPreferences("litetv_system", Activity.MODE_PRIVATE)
    private val homeIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
    private val sources = TvSources(activity)
    private val liteHome = ComponentName(activity, MainActivity::class.java)
    private var pendingHome: MethodChannel.Result? = null

    private fun currentHome(): ComponentName? {
        val info = pm.resolveActivity(homeIntent, PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo ?: return null
        if (info.packageName == "android") return null
        return ComponentName(info.packageName, info.name)
    }

    fun isDefaultHome() = currentHome() == liteHome

    fun info(): Map<String, Any?> {
        val current = currentHome()
        val saved = previousHome()
        val adbSetting = if (Build.VERSION.SDK_INT >= 30) null else try {
            Settings.Global.getInt(activity.contentResolver, Settings.Global.ADB_ENABLED, 0) == 1
        } catch (_: SecurityException) {
            null
        }
        return mapOf(
            "model" to Build.MODEL,
            "sdk" to Build.VERSION.SDK_INT,
            "abis" to Build.SUPPORTED_ABIS.toList(),
            "currentHome" to current?.packageName,
            "isHome" to (current == liteHome),
            "homeComponent" to current?.flattenToShortString(),
            "previousHomeComponent" to saved?.flattenToShortString(),
            "previousHome" to saved?.packageName,
            "adbSetting" to adbSetting,
        )
    }

    fun requestHome(result: MethodChannel.Result) {
        if (pendingHome != null) {
            result.success("busy")
            return
        }
        val current = currentHome()
        if (current == liteHome) {
            result.success("selected")
            return
        }
        if (!rememberHome(current)) {
            result.success("save_failed")
            return
        }

        val settings = Intent(Settings.ACTION_HOME_SETTINGS)
        val roles = if (Build.VERSION.SDK_INT >= 29) activity.getSystemService(RoleManager::class.java) else null
        val role = if (Build.VERSION.SDK_INT >= 29 && roles?.isRoleAvailable(RoleManager.ROLE_HOME) == true) {
            roles.createRequestRoleIntent(RoleManager.ROLE_HOME)
        } else null

        pendingHome = result
        if (openForResult(settings) || (role != null && openForResult(role))) return
        pendingHome = null
        result.success("unsupported")
    }

    private fun rememberHome(current: ComponentName?): Boolean =
        current == null || current.packageName == activity.packageName || previousHome() != null ||
            prefs.edit().putString("previous_home", current.flattenToString()).commit()

    private fun openForResult(intent: Intent): Boolean = try {
        activity.startActivityForResult(intent, CHOOSE_HOME)
        true
    } catch (_: android.content.ActivityNotFoundException) {
        false
    } catch (_: SecurityException) {
        false
    }

    fun onActivityResult(request: Int): Boolean {
        if (request != CHOOSE_HOME) return false
        val result = pendingHome
        pendingHome = null
        result?.success(if (isDefaultHome()) "selected" else "unchanged")
        return true
    }

    fun openHomeSettings(): Boolean = rememberHome(currentHome()) &&
        activity.tryActivity(Intent(Settings.ACTION_HOME_SETTINGS))

    private companion object {
        const val CHOOSE_HOME = 7123
    }


    fun launchPrevious(): Boolean {
        val previous = previousHome() ?: return false
        return activity.tryActivity(Intent(homeIntent).setComponent(previous))
    }

    private fun previousHome(): ComponentName? {
        val component = prefs.getString("previous_home", null)?.let(ComponentName::unflattenFromString) ?: return null
        return pm.queryIntentActivities(homeIntent, PackageManager.MATCH_DEFAULT_ONLY)
            .map { it.activityInfo }.firstOrNull {
                it.packageName == component.packageName && it.name == component.className && it.exported
            }?.let { component }
    }

    fun inputs() = sources.list()
    fun openInput(id: String, result: MethodChannel.Result) = sources.open(id, result)
    fun onInputResult(request: Int, status: Int) = sources.onResult(request, status)
    fun openSourceMenu() = sources.menu()

    fun yaosTvIntent(): Intent? {
        val intent = Intent("yandex.intent.action.TV_CHANNEL_RUBRICATOR").setPackage("com.yandex.tv.live")
        val info = activity.packageManager.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo
            ?: return null
        if (!info.exported || !info.enabled ||
            info.permission?.let { activity.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED } == true) {
            return null
        }
        return intent.setClassName(info.packageName, info.name)
    }

    fun openYaosTv() = yaosTvIntent()?.let { activity.tryActivity(it) } ?: false
}

private class TvSources(private val activity: Activity) {
    private val manager = activity.getSystemService(TvInputManager::class.java)
    private val cvte = CvteSources(activity)

    private fun available(): List<TvInputInfo> = try {
        manager?.tvInputList.orEmpty().filter { it.type == TvInputInfo.TYPE_HDMI || it.type == TvInputInfo.TYPE_TUNER }
    } catch (_: SecurityException) {
        emptyList()
    }

    fun list(): List<Map<String, Any>> = available().map {
        mapOf(
            "id" to it.id,
            "label" to it.loadLabel(activity).toString(),
            "kind" to if (it.type == TvInputInfo.TYPE_HDMI) "hdmi" else "tuner",
        )
    }

    private var pendingInput: MethodChannel.Result? = null

    fun open(id: String, result: MethodChannel.Result) {
        val input = available().firstOrNull { it.id == id }
        if (input == null) {
            result.success("unavailable")
            return
        }
        if (pendingInput != null) {
            result.success("busy")
            return
        }
        if (input.isPassthroughInput) {
            pendingInput = result
            try {
                activity.startActivityForResult(
                    Intent(activity, InputActivity::class.java).putExtra("input", id),
                    SHOW_INPUT,
                )
                return
            } catch (_: android.content.ActivityNotFoundException) {
                pendingInput = null
                result.success("unavailable")
            } catch (_: SecurityException) {
                pendingInput = null
                result.success("unavailable")
            }
            return
        }

        val target = Intent(Intent.ACTION_VIEW, TvContract.buildChannelsUriForInput(input.id))
        result.success(if (activity.tryActivity(target)) "tuner_requested" else "unavailable")
    }

    fun onResult(request: Int, status: Int): Boolean {
        if (request != SHOW_INPUT) return false
        val result = pendingInput
        pendingInput = null
        result?.success(if (status == InputActivity.INPUT_FAILED) "unavailable" else "closed")
        return true
    }

    private companion object {
        const val SHOW_INPUT = 7124
    }

    fun menu(): String {
        if (cvte.open()) return "menu"
        if (activity.tryActivity(Intent(Intent.ACTION_VIEW, TvContract.Channels.CONTENT_URI))) return "tv_app"
        return "unsupported"
    }
}

private class CvteSources(private val activity: Activity) {
    private val component = ComponentName("com.cvte.tv.globalui", "com.cvte.tv.globalui.InputSourceActivity")

    fun open(): Boolean {
        val info = try {
            activity.packageManager.getActivityInfo(component, 0)
        } catch (_: PackageManager.NameNotFoundException) {
            return false
        }
        return info.exported && info.enabled &&
            (info.permission == null || activity.checkSelfPermission(info.permission) == PackageManager.PERMISSION_GRANTED) &&
            activity.tryActivity(Intent().setComponent(component))
    }
}