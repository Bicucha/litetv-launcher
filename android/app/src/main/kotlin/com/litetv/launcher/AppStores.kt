package com.litetv.launcher

import android.app.Activity
import android.content.Intent
import android.net.Uri

internal class AppStores(private val activity: Activity) {
    private val providers = listOf("com.android.vending", "com.aurora.store")

    private fun target(store: String, uri: Uri): Intent =
        Intent(Intent.ACTION_VIEW, uri).setPackage(store).addCategory(Intent.CATEGORY_DEFAULT)

    fun available(): List<String> {
        val uri = Uri.parse("market://details?id=org.videolan.vlc")
        return providers.filter { target(it, uri).resolveActivity(activity.packageManager) != null }
    }

    fun open(args: Map<*, *>?): Boolean {
        val store = args?.get("store") as? String ?: return false
        if (store !in providers) return false
        val packageName = args["app"] as? String
        val query = args["query"] as? String
        val uri = when {
            packageName != null && packageName.matches(Regex("[a-zA-Z0-9_]+(?:\\.[a-zA-Z0-9_]+)+")) ->
                Uri.Builder().scheme("market").authority("details").appendQueryParameter("id", packageName).build()
            query != null && query.isNotBlank() && query.length <= 150 ->
                Uri.Builder().scheme("market").authority("search").appendQueryParameter("q", query).build()
            else -> return false
        }
        return activity.tryActivity(target(store, uri))
    }
}