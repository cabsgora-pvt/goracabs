package com.gora.gora_driver

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Bundle
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.net.Uri
import android.provider.Settings
import android.view.WindowManager
import androidx.activity.enableEdgeToEdge
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FlutterFragmentActivity (a ComponentActivity) so enableEdgeToEdge() can run:
// Android 15+ draws apps edge-to-edge anyway; this gives older Android the
// same layout (the screens already pad for the status and navigation bars).
class MainActivity : FlutterFragmentActivity() {
    private var ringtone: Ringtone? = null
    private var vibrating = false
    private var channel: MethodChannel? = null
    // Opened (or brought back) by the "New ride request" alert, and the app
    // has not asked yet ("takeAlertLaunch"): it then skips the splash pause
    // and reads the request feed at once.
    private var alertLaunch = false

    private fun vibrator(): Vibrator? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }

    // Ride request: buzz-buzz, pause — repeated until stopVibration.
    private fun startVibration(): Boolean {
        val v = vibrator() ?: return false
        if (!v.hasVibrator()) return false
        val pattern = longArrayOf(0, 700, 400, 700, 1200)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            v.vibrate(VibrationEffect.createWaveform(pattern, 0))
        } else {
            @Suppress("DEPRECATION")
            v.vibrate(pattern, 0)
        }
        vibrating = true
        return true
    }

    private fun stopVibration() {
        try { vibrator()?.cancel() } catch (_: Exception) {}
        vibrating = false
    }

    // A short beep + buzz (a new chat message from the rider).
    private fun beep() {
        try {
            val tone = ToneGenerator(AudioManager.STREAM_NOTIFICATION, 90)
            tone.startTone(ToneGenerator.TONE_PROP_BEEP2, 250)
            window.decorView.postDelayed({ try { tone.release() } catch (_: Exception) {} }, 600)
        } catch (_: Exception) {}
        if (vibrating) return
        try {
            val v = vibrator()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                v?.vibrate(VibrationEffect.createOneShot(180, VibrationEffect.DEFAULT_AMPLITUDE))
            } else {
                @Suppress("DEPRECATION")
                v?.vibrate(180)
            }
        } catch (_: Exception) {}
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        createPushChannels()
        // A re-created activity (savedInstanceState) still holds its first
        // intent: an old alert is not honoured again.
        if (savedInstanceState == null && isRideAlert(intent)) {
            setLockScreen(true)
            alertLaunch = true
        }
    }

    // The channels the server's pushes name (goraadmin lib/push.ts channelId):
    // chat, cancellations and payment changes on a ride; documents, vehicles
    // and support news. Ride offers come as data only — the online service's
    // own "Incoming Ride Requests" channel rings for those. Creating an
    // existing channel again changes nothing.
    private fun createPushChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(NotificationManager::class.java) ?: return
        nm.createNotificationChannel(
            NotificationChannel("ride_updates", "Ride updates", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Rider messages, cancellations and payment changes on a trip"
            }
        )
        nm.createNotificationChannel(
            NotificationChannel("general", "Account and announcements", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "Documents, vehicles, support replies and news from Gora"
            }
        )
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // The app was running: tell it now, so it looks for the request at
        // once instead of on its next poll.
        if (isRideAlert(intent)) {
            setLockScreen(true)
            alertLaunch = true
            try { channel?.invokeMethod("alertTapped", null) } catch (_: Exception) {}
        }
    }

    // No longer on screen (screen off, another app, Home): never left showing
    // over the lock screen. The next ride alert turns it on again.
    override fun onStop() {
        setLockScreen(false)
        super.onStop()
    }

    // The per-install secret that only this app's own "New ride request"
    // notification carries (lib/services/alert_launch.dart, AlertToken). Dart
    // keeps it in shared_preferences — its Android file "FlutterSharedPreferences",
    // keys prefixed "flutter." — which no other app can read.
    private fun alertToken(): String? = try {
        getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .getString("flutter.alert_launch_token", null)
    } catch (_: Exception) {
        null
    }

    // This launcher activity is exported: any app can start it with any extra.
    // Only a launch from our own notification counts as a ride alert — the
    // action flutter_local_notifications sets on the notification's intent
    // AND the payload "ride_request:<token>" with this install's secret.
    private fun isRideAlert(intent: Intent?): Boolean {
        if (intent == null || intent.action != "SELECT_NOTIFICATION") return false
        // Reopened from Recents: the old alert's intent again, not a new alert.
        if ((intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return false
        val token = alertToken() ?: return false
        if (token.length < 32) return false
        return intent.getStringExtra("payload") == "ride_request:$token"
    }

    // Android 14+ lets the user switch off full-screen alerts per app; the
    // "New ride request" alert is then only a small heads-up on a locked phone.
    private fun canUseFullScreenIntent(): Boolean {
        if (Build.VERSION.SDK_INT < 34) return true
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return true
        return nm.canUseFullScreenIntent()
    }

    private fun openSettings(action: String, withPackageUri: Boolean, extras: Intent.() -> Unit = {}): Boolean {
        return try {
            val i = Intent(action)
            if (withPackageUri) i.data = Uri.parse("package:$packageName")
            i.extras()
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(i)
            true
        } catch (_: Exception) {
            false
        }
    }

    // This app's own page in Settings, when a more precise page is missing.
    private fun openAppDetails() = openSettings(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, true)

    // The full-screen "New ride request" notification (isRideAlert) shows the
    // app over the lock screen with the screen turned on, so a request is seen
    // on a locked phone. It is switched off again when the request screen
    // closes or the feed is empty, when any other screen opens (the app's
    // "releaseLockScreen"), and in onStop — the wallet, bank and withdraw
    // screens are never reachable over the keyguard.
    private fun setLockScreen(on: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(on)
            setTurnScreenOn(on)
        } else {
            @Suppress("DEPRECATION")
            val flags = WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            if (on) window.addFlags(flags) else window.clearFlags(flags)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "gora/device")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                // True once after a launch from the ride-request alert.
                "takeAlertLaunch" -> {
                    result.success(alertLaunch)
                    alertLaunch = false
                }
                "canUseFullScreenIntent" -> {
                    result.success(try { canUseFullScreenIntent() } catch (_: Exception) { true })
                }
                "openFullScreenIntentSettings" -> {
                    val ok = Build.VERSION.SDK_INT >= 34 &&
                        openSettings("android.settings.MANAGE_APP_USE_FULL_SCREEN_INTENT", true)
                    result.success(ok || openAppDetails())
                }
                "openNotificationSettings" -> {
                    val ok = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        openSettings(Settings.ACTION_APP_NOTIFICATION_SETTINGS, false) {
                            putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                        }
                    result.success(ok || openAppDetails())
                }
                "releaseLockScreen" -> {
                    setLockScreen(false)
                    result.success(true)
                }
                // Android's "Battery optimisation" list (no permission needed;
                // REQUEST_IGNORE_BATTERY_OPTIMIZATIONS is not used), else this
                // app's own settings page.
                "openBatteryOptimizationSettings" -> {
                    val ok = Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
                        openSettings(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS, false)
                    result.success(ok || openAppDetails())
                }
                // Ride-request ringtone fallback: the phone's own notification
                // sound, when the admin ringtone and the bundled one both fail.
                "playSystemAlert" -> {
                    try {
                        ringtone?.stop()
                        val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                        ringtone = RingtoneManager.getRingtone(applicationContext, uri)
                        ringtone?.play()
                        result.success(ringtone != null)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "stopSystemAlert" -> {
                    try { ringtone?.stop() } catch (_: Exception) {}
                    ringtone = null
                    result.success(true)
                }
                // Ride-request vibration, looping until stopped.
                "startVibration" -> {
                    result.success(try { startVibration() } catch (e: Exception) { false })
                }
                "stopVibration" -> {
                    stopVibration()
                    result.success(true)
                }
                "beep" -> {
                    beep()
                    result.success(true)
                }
                // The trip screen keeps the display on (FLAG_KEEP_SCREEN_ON is
                // window-scoped: it only applies while this activity is shown).
                "keepScreenOn" -> {
                    if (call.arguments == true) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        channel?.setMethodCallHandler(null)
        channel = null
        try { ringtone?.stop() } catch (_: Exception) {}
        stopVibration()
        super.onDestroy()
    }
}
