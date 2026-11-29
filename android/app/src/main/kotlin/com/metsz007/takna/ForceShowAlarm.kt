package com.metsz007.takna

import android.app.AppComponentFactory
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import androidx.annotation.RequiresApi
import com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver
import org.json.JSONObject

// "Show over other apps": while the phone is unlocked and in use, Android turns
// a full-screen intent into a heads-up banner. With the overlay permission an
// app may start activities from the background, so open the ring screen here.
//
// ponytail: flutter_local_notifications' alarms target its own receiver class
// explicitly and offer no fire-time hook. Substituting a subclass as the OS
// instantiates it reuses the existing queue (reboot, dead app and background
// isolate included) — a parallel AlarmManager queue would be a second source
// of truth. Ceiling: API 28+; older phones keep the banner.
@RequiresApi(Build.VERSION_CODES.P)
class TaknaComponentFactory : AppComponentFactory() {
    override fun instantiateReceiver(
        cl: ClassLoader, className: String, intent: Intent?): BroadcastReceiver =
        if (className == ScheduledNotificationReceiver::class.java.name) ForceShowReceiver()
        else super.instantiateReceiver(cl, className, intent)
}

class ForceShowReceiver : ScheduledNotificationReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // The notification always posts first: if anything below fails, the
        // banner is still there, ringing.
        super.onReceive(context, intent)
        try {
            forceShow(context, intent)
        } catch (e: Exception) {
            Log.w("ForceShowReceiver", "Could not open the ring screen", e)
        }
    }

    private fun forceShow(context: Context, intent: Intent) {
        // Written by the Settings toggle (shared_preferences' file and key prefix).
        val on = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .getBoolean("flutter.forceShowAlarm", false)
        if (!on || !Settings.canDrawOverlays(context)) return
        // Takna in front: the Dart watcher opens the ring screen itself.
        if (MainActivity.resumed) return
        // Locked or asleep: the full-screen intent already handles it.
        val keyguard = context.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
        val power = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        if (keyguard.isKeyguardLocked || !power.isInteractive) return

        val details = JSONObject(intent.getStringExtra("notificationDetails") ?: return)
        // Alarm reminders only — notification-style ones must never take over.
        if (details.optString("channelId") != "takna_alarms") return
        // Same intent as the notification's own tap / full-screen intent.
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        launch.action = "SELECT_NOTIFICATION"
        launch.putExtra("notificationId", details.getInt("id"))
        launch.putExtra("payload", details.getString("payload"))
        context.startActivity(launch)
    }
}
