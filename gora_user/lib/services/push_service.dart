import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/app_config.dart';
import 'api_service.dart';
import 'push_open.dart';

/// Push notifications (Firebase Cloud Messaging).
///
/// The server sends ride updates (accepted, arrived, started, completed,
/// cancelled, captain changed), chat messages, support replies and broadcasts
/// as notification messages (goraadmin lib/push.ts). With the app in the
/// background or closed Android shows them itself, in the channel the server
/// names (created in MainActivity); a tap opens the app, whose own polling
/// then shows the current state. In the foreground the screens already poll.
/// A ride reminder or a lost-item answer opens its ride / ticket when tapped
/// (push_open.dart).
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
      // A tap with the app in the background: open what it is about.
      FirebaseMessaging.onMessageOpenedApp.listen((m) => PushOpen.open(m.data));
      // A contact's "<name> started a Gora ride" (goraadmin lib/trip-share):
      // the tap opens that ride's live page.
      FirebaseMessaging.onMessageOpenedApp.listen((m) => openTripShare(m.data));
      _ready = true;
    } catch (e) {
      debugPrint('[push] init failed: $e');
    }
  }

  /// Sends this phone's token for the signed-in rider. Called after sign-in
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
      // Opened from a push while the app was closed: once signed in, go
      // there (PushOpen waits for home).
      if (!_initialHandled) {
        _initialHandled = true;
        final m = await FirebaseMessaging.instance.getInitialMessage();
        if (m != null) PushOpen.open(m.data);
        if (m != null) await openTripShare(m.data);
      }
    } catch (e) {
      debugPrint('[push] register failed: $e');
    }
  }

  static bool _initialHandled = false;

  static Future<void> _send(String token) async {
    if (token == _sent) return;
    final session = await ApiService.getToken();
    if (session == null || session.isEmpty) return; // signed out: nothing to tie it to
    try {
      final r = await ApiService.saveFcmToken(token, 'android');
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

/// The live-ride page a "trip_share" push points to — only Gora's own
/// `/track/<token>` page, never any other address a payload might carry.
Uri? tripShareUrlOf(Map<String, dynamic> data) {
  if ((data['type'] ?? '').toString() != 'trip_share') return null;
  final u = Uri.tryParse((data['url'] ?? '').toString().trim());
  final server = Uri.parse(AppConfig.serverBaseUrl);
  if (u == null || u.scheme != server.scheme || u.host != server.host || u.port != server.port) return null;
  if (u.userInfo.isNotEmpty) return null;
  // The page itself is track/<token>: exactly two path segments.
  final seg = u.pathSegments;
  if (seg.length != 2 || seg[0] != 'track' || seg[1].isEmpty) return null;
  return u;
}

/// Opens the live-ride page of a "trip_share" push in the browser.
Future<void> openTripShare(Map<String, dynamic> data) async {
  final u = tripShareUrlOf(data);
  if (u == null) return;
  try {
    await launchUrl(u, mode: LaunchMode.externalApplication);
  } catch (e) {
    debugPrint('[push] could not open the shared ride: $e');
  }
}

/// Runs in a background isolate for every message while the app is not in
/// the foreground. Notification messages are already shown by Android, so
/// there is nothing to do here; it only has to exist for the plugin.
@pragma('vm:entry-point')
Future<void> _onBackgroundMessage(RemoteMessage message) async {}
