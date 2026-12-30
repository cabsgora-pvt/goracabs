package com.gora.gora_cabs

import android.app.NotificationChannel
import android.app.NotificationManager
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.activity.enableEdgeToEdge
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FlutterFragmentActivity (a ComponentActivity) so enableEdgeToEdge() can run:
// Android 15+ draws apps edge-to-edge anyway; this gives older Android the
// same layout (the screens already pad for the status and navigation bars).
class MainActivity : FlutterFragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        createPushChannels()
    }

    // The channels the server's pushes name (goraadmin lib/push.ts channelId).
    // Without them Android files every push under one generic channel the
    // rider cannot tune. Creating an existing channel again changes nothing.
    private fun createPushChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(NotificationManager::class.java) ?: return
        nm.createNotificationChannel(
            NotificationChannel("ride_updates", "Ride updates", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Captain assigned, arrived, trip started and ended, chat messages"
            }
        )
        nm.createNotificationChannel(
            NotificationChannel("general", "Offers and announcements", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "Offers, support replies and news from Gora"
            }
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // This phone's id for the x-device-id header (lib/services/device_id.dart):
        // ANDROID_ID, or "" when it cannot be read.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "gora/device").setMethodCallHandler { call, result ->
            if (call.method == "deviceId") {
                val id = try {
                    Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID)
                } catch (e: Exception) {
                    null
                }
                result.success(id ?: "")
            } else {
                result.notImplemented()
            }
        }
    }
}
