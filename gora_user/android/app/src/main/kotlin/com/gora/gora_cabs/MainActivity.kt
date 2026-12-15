package com.gora.gora_cabs

import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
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
