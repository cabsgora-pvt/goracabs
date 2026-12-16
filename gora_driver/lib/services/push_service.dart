import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'driver_api_service.dart';

/// Push notifications (Firebase Cloud Messaging).
///
/// The server sends rider chat, cancellations, payment changes, document
/// expiry, vehicle and support news as notification messages (goraadmin
/// lib/push.ts). With the app in the background or closed Android shows them
/// itself, in the channel the server names (created in MainActivity); a tap
/// opens the app, whose own polling then shows the current state. Ride offers
/// come as data only: the online service rings for those (RideAlertService),
/// and a second system notification would ring twice.
///
/// Android only for now: iOS needs the APNs key and GoogleService-Info.plist
/// first, and without them Firebase.initializeApp would fail at start.
///
/// Uses FCM registration tokens (getToken / onTokenRefresh / deleteToken).
/// firebase_messaging 17 marks them deprecated in favour of the new
/// installation-id (FID) direct send, but the server sends to tokens
/// (`message.token`, HTTP v1) and tokens keep working; moving to FIDs means
/// changing lib/push.ts first.
// ignore_for_file: deprecated_member_use
class PushService {
  PushService._();

  static bool _ready = false;
  static String? _sent;

  /// Off under flutter_test (no Firebase there).
  static bool enabled = !kIsWeb && Platform.isAndroid;

  static const _askedKey = 'push_permission_asked_v1';

  /// Once, in main() before runApp. Never throws: a phone where Firebase
  /// cannot start just gets no pushes.
  static Future<void> init() async {
    if (!enabled || _ready) return;
    try {
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(_onBackgroundMessage);
      FirebaseMessaging.instance.onTokenRefresh.listen((t) => _send(t));
      _ready = true;
    } catch (e) {
      debugPrint('[push] init failed: $e');
    }
  }

  /// Sends this phone's token for the signed-in driver. Called after sign-in
  /// and each time the app comes to the foreground (only the first call per
  /// token reaches the server). Asks for the notification permission
  /// (Android 13+) once per install, or right away when [ask] is set.
  static Future<void> register({bool ask = false}) async {
    if (!_ready) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (ask || prefs.getBool(_askedKey) != true) {
        await prefs.setBool(_askedKey, true);
        await FirebaseMessaging.instance.requestPermission();
      }
      final t = await FirebaseMessaging.instance.getToken();
      if (t != null && t.isNotEmpty) await _send(t);
    } catch (e) {
      debugPrint('[push] register failed: $e');
    }
  }

  static Future<void> _send(String token) async {
    if (token == _sent) return;
    final session = await DriverApiService.getToken();
    if (session == null || session.isEmpty) return; // signed out: nothing to tie it to
    try {
      final r = await DriverApiService.saveFcmToken(token);
      if (r['success'] == true) _sent = token;
    } catch (_) {
      // Offline: the next foreground tries again.
    }
  }

  /// Sign-out: this phone stops receiving the old account's notifications.
  /// Deleting the token makes Google refuse it, and the server drops it from
  /// the account on its next send; the next sign-in gets a new one.
  static Future<void> unregister() async {
    _sent = null;
    if (!_ready) return;
    try {
      await FirebaseMessaging.instance.deleteToken();
    } catch (_) {}
  }
}

/// Runs in a background isolate for every message while the app is not in
/// the foreground. Notification messages are already shown by Android, so
/// there is nothing to do here; it only has to exist for the plugin.
@pragma('vm:entry-point')
Future<void> _onBackgroundMessage(RemoteMessage message) async {}
