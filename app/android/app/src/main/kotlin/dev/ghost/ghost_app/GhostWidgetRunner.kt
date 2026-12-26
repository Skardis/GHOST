package dev.ghost.ghost_app

import android.content.BroadcastReceiver
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.widget.Toast
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean

object GhostWidgetRunner {
    private const val BG_CHANNEL = "dev.ghost.ghost_app/widget_bg"
    private const val ENTRYPOINT = "ghostWidgetBackgroundMain"
    private const val RECEIVER_TIMEOUT_MS = 9000L
    private const val IDLE_DESTROY_MS = 25000L

    private val mainHandler = Handler(Looper.getMainLooper())
    private var bgEngine: FlutterEngine? = null
    private var bgChannel: MethodChannel? = null
    private var bgReady = false
    private val pendingRuns = mutableListOf<Pair<String, () -> Unit>>()
    private var activeCount = 0

    private val destroyRunnable = Runnable {
        if (activeCount == 0) {
            bgChannel?.setMethodCallHandler(null)
            bgChannel = null
            bgEngine?.destroy()
            bgEngine = null
            bgReady = false
        }
    }

    fun runPresetSilently(
        appContext: Context,
        presetId: String,
        pendingResult: BroadcastReceiver.PendingResult
    ) {
        runPresetInternal(appContext, presetId) {
            try {
                pendingResult.finish()
            } catch (_: Exception) {
            }
        }
    }

    fun runPresetFromService(
        appContext: Context,
        presetId: String,
        onFinished: (() -> Unit)? = null
    ) {
        runPresetInternal(appContext, presetId) {
            onFinished?.invoke()
        }
    }

    private fun runPresetInternal(
        appContext: Context,
        presetId: String,
        onDone: () -> Unit
    ) {
        val finished = AtomicBoolean(false)
        fun finishOnce() {
            if (finished.compareAndSet(false, true)) {
                onDone()
            }
        }

        mainHandler.postDelayed({ finishOnce() }, RECEIVER_TIMEOUT_MS)

        mainHandler.post {
            val activeChannel = MainActivity.activeWidgetChannel
            if (activeChannel != null) {
                activeChannel.invokeMethod("runPresetSilent", presetId, object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        val msg = result?.toString()?.takeIf { it.isNotBlank() } ?: "Preset sent"
                        Toast.makeText(appContext, msg, Toast.LENGTH_SHORT).show()
                        finishOnce()
                    }

                    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                        val msg = errorMessage?.takeIf { it.isNotBlank() } ?: "Preset error: $errorCode"
                        Toast.makeText(appContext, msg, Toast.LENGTH_SHORT).show()
                        finishOnce()
                    }

                    override fun notImplemented() {
                        runViaHeadlessEngine(appContext, presetId, ::finishOnce)
                    }
                })
                return@post
            }

            runViaHeadlessEngine(appContext, presetId, ::finishOnce)
        }
    }

    private fun runViaHeadlessEngine(
        appContext: Context,
        presetId: String,
        finishOnce: () -> Unit
    ) {
        mainHandler.removeCallbacks(destroyRunnable)
        activeCount++

        val doneCallback = {
            activeCount = (activeCount - 1).coerceAtLeast(0)
            if (activeCount == 0) {
                mainHandler.postDelayed(destroyRunnable, IDLE_DESTROY_MS)
            }
            finishOnce()
        }

        if (bgEngine == null) {
            try {
                val loader = FlutterInjector.instance().flutterLoader()
                loader.startInitialization(appContext)
                loader.ensureInitializationComplete(appContext, null)

                val engine = FlutterEngine(appContext)
                val channel = MethodChannel(engine.dartExecutor.binaryMessenger, BG_CHANNEL)
                bgReady = false
                bgEngine = engine
                bgChannel = channel

                channel.setMethodCallHandler { call, result ->
                    if (call.method == "ready") {
                        bgReady = true
                        result.success(null)
                        val queued = pendingRuns.toList()
                        pendingRuns.clear()
                        for ((id, done) in queued) {
                            invokeHeadlessPreset(appContext, channel, id, done)
                        }
                    } else {
                        result.notImplemented()
                    }
                }

                val entrypoint = DartExecutor.DartEntrypoint(loader.findAppBundlePath(), ENTRYPOINT)
                engine.dartExecutor.executeDartEntrypoint(entrypoint)
            } catch (e: Exception) {
                Toast.makeText(appContext, "GHOST widget error: ${e.message}", Toast.LENGTH_SHORT).show()
                bgEngine?.destroy()
                bgEngine = null
                bgChannel = null
                bgReady = false
                doneCallback()
                return
            }
        }

        val ch = bgChannel
        if (bgReady && ch != null) {
            invokeHeadlessPreset(appContext, ch, presetId, doneCallback)
        } else {
            pendingRuns.add(presetId to doneCallback)
        }
    }

    private fun invokeHeadlessPreset(
        appContext: Context,
        channel: MethodChannel,
        presetId: String,
        doneCallback: () -> Unit
    ) {
        channel.invokeMethod("runPreset", presetId, object : MethodChannel.Result {
            override fun success(result: Any?) {
                val msg = result?.toString()?.takeIf { it.isNotBlank() } ?: "Preset sent"
                Toast.makeText(appContext, msg, Toast.LENGTH_SHORT).show()
                doneCallback()
            }

            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                val msg = errorMessage?.takeIf { it.isNotBlank() } ?: "Preset error: $errorCode"
                Toast.makeText(appContext, msg, Toast.LENGTH_SHORT).show()
                doneCallback()
            }

            override fun notImplemented() {
                doneCallback()
            }
        })
    }
}
