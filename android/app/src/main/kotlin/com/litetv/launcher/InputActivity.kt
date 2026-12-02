package com.litetv.launcher

import android.app.Activity
import android.media.tv.TvContract
import android.media.tv.TvInputManager
import android.media.tv.TvView
import android.os.Bundle
import android.widget.Toast

/** Foreground-only playback for standard TV passthrough inputs. */
class InputActivity : Activity() {
    private var tvView: TvView? = null
    private var inputId: String? = null
    private lateinit var status: android.widget.TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val id = intent.getStringExtra("input")
        val input = getSystemService(TvInputManager::class.java)?.let { manager -> id?.let { manager.getTvInputInfo(it) } }
        if (id == null || input?.isPassthroughInput != true) {
            fail()
            return
        }
        inputId = id
        val container = android.widget.FrameLayout(this)
        status = android.widget.TextView(this).apply {
            setText(R.string.input_connecting)
            setTextColor(android.graphics.Color.WHITE)
            setBackgroundColor(0xcc101722.toInt())
            setPadding(32, 24, 32, 24)
            textSize = 20f
        }
        tvView = TvView(this).also { view ->
            view.setCallback(object : TvView.TvInputCallback() {
                override fun onVideoAvailable(inputId: String) {
                    status.visibility = android.view.View.GONE
                }

                override fun onVideoUnavailable(inputId: String, reason: Int) {
                    status.visibility = android.view.View.VISIBLE
                    status.setText(if (reason == TvInputManager.VIDEO_UNAVAILABLE_REASON_TUNING)
                        R.string.input_connecting else R.string.input_no_signal)
                }

                override fun onConnectionFailed(inputId: String) {
                    fail()
                }
            })
            container.addView(view, android.widget.FrameLayout.LayoutParams(-1, -1))
        }
        container.addView(status, android.widget.FrameLayout.LayoutParams(-2, -2, android.view.Gravity.CENTER))
        setContentView(container)
    }

    override fun onStart() {
        super.onStart()
        val id = inputId ?: return
        try {
            tvView?.tune(id, TvContract.buildChannelUriForPassthroughInput(id))
        } catch (_: SecurityException) {
            fail()
        }
    }

    private fun fail() {
        setResult(INPUT_FAILED)
        Toast.makeText(this, R.string.input_connection_failed, Toast.LENGTH_LONG).show()
        finish()
    }

    companion object {
        const val INPUT_FAILED = Activity.RESULT_FIRST_USER
    }

    override fun onStop() {
        tvView?.reset()
        super.onStop()
    }
}