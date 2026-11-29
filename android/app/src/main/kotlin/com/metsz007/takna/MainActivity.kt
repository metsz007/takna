package com.metsz007.takna

import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioAttributes
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// ponytail: THE calibration knob. Hardware/OEM alarm-stream volume curves
// vary — a value that's a gentle wake on a Pixel can be too soft on some
// skins. Tune these three, nothing else. Guardrails that must hold:
// START must stay clearly audible (never near 0) and the ramp must reach
// full (1.0) within ~60s — a too-quiet/too-slow ramp is a slept-through
// alarm, which attacks the app's core promise.
private const val RAMP_START = 0.4f        // initial per-ring volume (0..1)
private const val RAMP_END = 1.0f          // full volume
private const val RAMP_DURATION_MS = 45_000L
private const val RAMP_STEP_MS = 3_000L    // step cadence (~15 steps)

class MainActivity : FlutterActivity() {
    companion object {
        // Read by ForceShowReceiver (same process).
        @Volatile var resumed = false
            private set
    }

    private var ringtone: Ringtone? = null
    private var vibrator: Vibrator? = null
    private val rampHandler = Handler(Looper.getMainLooper())

    // ponytail: reuse the established channel idiom (takna/settings above);
    // no new plugin, no ShortcutManagerCompat, no dynamic shortcuts — static
    // XML covers two fixed entries, which is all this feature is.
    private var shortcutChannel: MethodChannel? = null
    private var pendingShortcut: String? = null

    // Where Snooze/Dismiss should return to. `away` = not on screen since the
    // last onStop; `arrivedByNotification` = the latest trip from away to on
    // screen was caused by a notification (full-screen intent or tap), i.e.
    // something other than Takna was showing before the alarm.
    private var away = true
    private var notificationIntent = false
    private var arrivedByNotification = false
    private var pendingLeave: MethodChannel.Result? = null

    // The action flutter_local_notifications puts on its launch intents.
    private fun isNotification(intent: Intent?) = intent?.action == "SELECT_NOTIFICATION"

    private fun completeLeave() {
        pendingLeave?.success(true)
        pendingLeave = null
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        notificationIntent = isNotification(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        if (away) arrivedByNotification = notificationIntent
        notificationIntent = false
        away = false
        completeLeave() // came back before ever stopping — never strand the UI
    }

    override fun onPause() {
        super.onPause()
        resumed = false
    }

    override fun onStop() {
        super.onStop()
        away = true
        completeLeave()
    }

    private fun shortcutIdFrom(intent: Intent?): String? = when (intent?.action) {
        "com.metsz007.takna.NEW_REMINDER" -> "new_reminder"
        "com.metsz007.takna.QUICK_TIMER" -> "quick_timer"
        else -> null
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pendingShortcut = shortcutIdFrom(intent)
        shortcutChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "takna/shortcuts")
        shortcutChannel!!.setMethodCallHandler { call, result ->
            if (call.method == "consumeLaunch") {
                result.success(pendingShortcut)   // cold-start hand-off
                pendingShortcut = null
            } else result.notImplemented()
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "takna/settings")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openAlarmChannelSettings" -> {
                        startActivity(Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).apply {
                            putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                            putExtra(Settings.EXTRA_CHANNEL_ID, "takna_alarms")
                        })
                        result.success(null)
                    }
                    "playAlarm" -> {
                        ringtone?.stop()
                        rampHandler.removeCallbacksAndMessages(null) // clear any prior ramp
                        // Resolve the reminder's soundKey to a bundled raw resource
                        // by name; null/unknown key → the default alarm tone.
                        val key = call.argument<String>("sound")
                        val uri = if (key != null &&
                            resources.getIdentifier(key, "raw", packageName) != 0) {
                            android.net.Uri.parse("android.resource://$packageName/raw/$key")
                        } else {
                            RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                        }
                        ringtone = RingtoneManager.getRingtone(this, uri).apply {
                            audioAttributes = AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_ALARM)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                                .build()
                            isLooping = true
                            play()
                        }
                        // Ringtone.volume (setVolume) is API 28+ — below that the
                        // alarm rings at full stream volume, exactly as before.
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            ringtone?.volume = RAMP_START
                            val steps = (RAMP_DURATION_MS / RAMP_STEP_MS).toInt()
                            for (i in 1..steps) {
                                rampHandler.postDelayed({
                                    // linear climb RAMP_START -> RAMP_END across the window
                                    val v = RAMP_START + (RAMP_END - RAMP_START) * i / steps
                                    ringtone?.let { if (it.isPlaying) it.volume = v.coerceAtMost(RAMP_END) }
                                }, RAMP_STEP_MS * i)
                            }
                        }
                        // ponytail: THE vibration calibration knob — timings in ms, [wait, buzz,
                        // wait, buzz, …]. null/'default'/unknown → the standard buzz. Tune these
                        // arrays, nothing else. 'none' → empty array → no vibration (the opt-out).
                        // To restore the pre-plan-34 no-buzz default, make the null branch emptyPattern.
                        val vibe = call.argument<String>("vibe")
                        val pattern = when (vibe) {
                            "none"   -> longArrayOf()
                            "gentle" -> longArrayOf(0, 250, 900)
                            "strong" -> longArrayOf(0, 700, 300)
                            else     -> longArrayOf(0, 500, 500)   // null/default/unknown
                        }
                        vibrator?.cancel()
                        if (pattern.isNotEmpty()) {
                            // ponytail: plain `VIBRATOR_SERVICE`, not the API-31 `VibratorManager`.
                            // The deprecated getter still works on all supported levels; upgrade to
                            // VibratorManager only if a lint/target-SDK bump forces it. Ceiling: one
                            // deprecation warning, behavior identical.
                            vibrator = getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                vibrator?.vibrate(VibrationEffect.createWaveform(pattern, 0)) // repeat at index 0
                            } else {
                                @Suppress("DEPRECATION") vibrator?.vibrate(pattern, 0)
                            }
                        }
                        result.success(null)
                    }
                    "setTorch" -> {
                        // Blink the flashlight. setTorchMode is API 23+ and needs NO
                        // permission. Best-effort: no flash unit / torch busy / older
                        // OS → silently ignore; the alarm sound and screen pulse are
                        // unaffected.
                        setTorch(call.argument<Boolean>("on") ?: false)
                        result.success(null)
                    }
                    "stopAlarm" -> {
                        rampHandler.removeCallbacksAndMessages(null)
                        ringtone?.stop()
                        ringtone = null
                        vibrator?.cancel()
                        setTorch(false) // an alarm that ends any way kills the LED
                        result.success(null)
                    }
                    // TaknaComponentFactory is only honored on API 28+.
                    "forceShowSupported" ->
                        result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
                    "leaveAlarm" -> {
                        // Hand the screen back to whatever the alarm covered: the
                        // lock screen, or the app/launcher underneath. Replies
                        // false when the user was already inside Takna. A true
                        // reply waits for onStop so Dart only swaps routes once
                        // nothing of Takna is visible.
                        val locked = (getSystemService(Context.KEYGUARD_SERVICE)
                            as KeyguardManager).isKeyguardLocked
                        if ((locked || arrivedByNotification) && moveTaskToBack(true)) {
                            arrivedByNotification = false
                            pendingLeave = result
                            if (away) completeLeave()
                        } else {
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    // ponytail: one guarded helper drives the LED for the "setTorch" case AND
    // the belt-and-suspenders off in stopAlarm/onDestroy — same ceiling, same
    // swallow, no duplicated try/catch. firstOrNull { FLASH_INFO_AVAILABLE }
    // picks whichever lens has an LED (usually the back) instead of assuming
    // id "0". Recomputing the id each call is fine at ~1.4 calls/sec; caching
    // it would be premature.
    private fun setTorch(on: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        try {
            val cm = getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val id = cm.cameraIdList.firstOrNull {
                cm.getCameraCharacteristics(it)
                    .get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            }
            if (id != null) cm.setTorchMode(id, on)
        } catch (e: Exception) { /* torch unavailable — ignore */ }
    }

    // singleTop: a shortcut tapped while the app is alive delivers here, not a
    // fresh main() — push the tag to Dart to route the live navigator.
    override fun onNewIntent(intent: Intent) {
        // Before super: a leave in flight must finish (route → home) ahead of the
        // new alarm's route, or it would close the alarm that just arrived.
        completeLeave()
        notificationIntent = isNotification(intent)
        super.onNewIntent(intent)
        setIntent(intent)
        shortcutIdFrom(intent)?.let { shortcutChannel?.invokeMethod("shortcut", it) }
    }

    override fun onDestroy() {
        completeLeave()
        rampHandler.removeCallbacksAndMessages(null)
        ringtone?.stop()
        vibrator?.cancel()
        setTorch(false)
        super.onDestroy()
    }
}
