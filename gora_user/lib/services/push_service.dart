import 'dart:async' show unawaited;
import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/app_config.dart';
import '../l10n/l10n.dart';
import '../screens/ride_chat_screen.dart' show RideChatScreen;
import 'api_service.dart';
import 'foreground_push.dart';
import 'permission_gate.dart';
import 'push_open.dart';

/// Push notifications (Firebase Cloud Messaging).
///
/// The server sends ride updates (accepted, arrived, started, completed,
/// cancelled, captain changed), chat messages, support replies and broadcasts
/// as notification messages (goraadmin lib/push.ts). With the app in the
/// background or closed Android shows them itself, in the channel the server
/// names (created in MainActivity); a tap opens the app, whose own polling
/// then shows the current state. With the app open FCM hands them to the app
/// instead, which shows them as a banner at the top ([ForegroundPush]); a tap
/// on it opens what a tap on the notification opens ([openFromTap]).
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
  // The token the server has, and the language it was sent with.
  static String? _sent;
  static String? _sentLang;

  /// This phone's FCM token. Replaceable in tests (no Firebase there).
  @visibleForTesting
  static Future<String?> Function() currentToken = _firebaseToken;
  static Future<String?> _firebaseToken() => FirebaseMessaging.instance.getToken();

  /// Off under flutter_test (no Firebase there).
  static bool enabled = !kIsWeb && Platform.isAndroid;

  /// Once, in main() before runApp. Never throws: a phone where Firebase
  /// cannot start just gets no pushes.
  static Future<void> init() async {
    if (!enabled || _ready) return;
    try {
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(_onBackgroundMessage);
      FirebaseMessaging.instance.onTokenRefresh.listen((t) => _send(t));
      // A tap with the app in the background: open what it is about.
      FirebaseMessaging.onMessageOpenedApp.listen((m) => openFromTap(m.data));
      // A push with the app open: Android shows nothing itself, so the app does.
      FirebaseMessaging.onMessage.listen(showForeground);
      _ready = true;
      watchLanguage();
    } catch (e) {
      debugPrint('[push] init failed: $e');
    }
  }

  /// Sends this phone's token for the signed-in rider. Called after sign-in
  /// and each time the app comes to the foreground (only the first call per
  /// token reaches the server). The notification permission (Android 13+) is
  /// asked once per install, or again after a sign-in ([ask]) — but only after
  /// home's location prompt, never at the same time ([PushPermission]). The
  /// token itself needs no permission.
  static Future<void> register({bool ask = false}) async {
    if (!_ready) return;
    try {
      PushPermission.want(force: ask);
      final t = await currentToken();
      if (t != null && t.isNotEmpty) await _send(t);
      // Opened from a push while the app was closed: once signed in, go
      // there (PushOpen waits for home).
      if (!_initialHandled) {
        _initialHandled = true;
        final m = await FirebaseMessaging.instance.getInitialMessage();
        if (m != null) await openFromTap(m.data);
      }
    } catch (e) {
      debugPrint('[push] register failed: $e');
    }
  }

  static bool _initialHandled = false;

  /// A tap on a push — the system notification (app in the background or
  /// closed) or the in-app banner (app open): a ride reminder or a lost-item
  /// answer opens its ride / ticket (PushOpen); a contact's "(name) started a
  /// Gora ride" (goraadmin lib/trip-share) opens that ride's live page.
  static Future<void> openFromTap(Map<String, dynamic> data) async {
    PushOpen.open(data);
    await openTripShare(data);
  }

  /// A push that arrived with the app open ([FirebaseMessaging.onMessage]):
  /// shown as a banner, unless its screen is already on view (the chat of the
  /// ride a message is for). A data-only push has nothing to show.
  @visibleForTesting
  static void showForeground(RemoteMessage m) {
    final data = m.data;
    final title = m.notification?.title ?? (data['title'] ?? '').toString();
    final body = m.notification?.body ?? (data['body'] ?? '').toString();
    if ('${data['type'] ?? ''}' == 'ride_message' && RideChatScreen.open.contains('${data['rideId'] ?? ''}')) return;
    ForegroundPush.show(title: title, body: body, onTap: () => openFromTap(data));
  }

  static bool _watching = false;

  /// From now on a language change in the app ([L10n.set]) re-sends the
  /// token with the new language. Once (from [init]).
  @visibleForTesting
  static void watchLanguage() {
    if (_watching) return;
    _watching = true;
    L10n.instance.addListener(() => unawaited(languageChanged()));
  }

  /// The rider picked another language: the server gets the current token
  /// again with it, so the next pushes come in that language. Never throws.
  @visibleForTesting
  static Future<void> languageChanged() async {
    try {
      final t = await currentToken();
      if (t != null && t.isNotEmpty) await _send(t);
    } catch (_) {}
  }

  static Future<void> _send(String token) async {
    final lang = pushLanguageCode(L10n.code);
    if (token == _sent && lang == _sentLang) return;
    final session = await ApiService.getToken();
    if (session == null || session.isEmpty) return; // signed out: nothing to tie it to
    try {
      final r = await ApiService.saveFcmToken(token, 'android', language: lang);
      if (r['success'] == true) {
        _sent = token;
        _sentLang = lang;
      }
    } catch (_) {
      // Offline: the next foreground tries again.
    }
  }

  /// Tests: forget what was sent and use Firebase's token again.
  @visibleForTesting
  static void debugReset() {
    _sent = null;
    _sentLang = null;
    currentToken = _firebaseToken;
  }

  /// Sign-out: this phone stops receiving the old account's notifications.
  /// Deleting the token makes Google refuse it, and the server drops it from
  /// the account on its next send; the next sign-in gets a new one.
  static Future<void> unregister() async {
    _sent = null;
    _sentLang = null;
    if (!_ready) return;
    try {
      await FirebaseMessaging.instance.deleteToken();
    } catch (_) {}
  }
}

/// The language code the server takes for pushes (POST /auth/user/fcm-token
/// `language`) for the app's [appCode] (L10n.code): the same seven codes —
/// Rajasthani is 'raj' — and English for anything else.
String pushLanguageCode(String appCode) =>
    const {'en', 'hi', 'gu', 'mr', 'pa', 'bn', 'raj'}.contains(appCode) ? appCode : 'en';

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

/// The notification permission prompt (Android 13+), asked after the location
/// one — never at the same time (see [PermissionGate]).
///
/// Push only says it wants the permission ([want], at start and at sign-in);
/// home asks for it once its own location prompt is over ([locationDone]).
/// Asked once per install (again after a sign-in); a "Don't allow" is never
/// asked again on every start or resume.
class PushPermission {
  PushPermission._();

  static const askedKey = 'push_permission_asked_v1';

  /// Shows the system prompt. Replaceable in tests (no Firebase there).
  static Future<void> Function() request = _firebaseRequest;

  static bool _wanted = false;
  static bool _force = false;
  // The home screens whose location prompt is over. A set, not a flag: a new
  // home's first frame comes before the old one's dispose.
  static final Set<Object> _homesDone = {};
  static bool get _locationDone => _homesDone.isNotEmpty;
  static Future<void>? _asking;

  static Future<void> _firebaseRequest() async {
    await FirebaseMessaging.instance.requestPermission();
  }

  /// Push wants the permission: asked once home's location prompt is over —
  /// at once when it already is. [force]: ask even if asked before (sign-in).
  static void want({bool force = false}) {
    _wanted = true;
    if (force) _force = true;
    if (_locationDone) askIfDue();
  }

  /// Home ([owner]) has had its location prompt answered (or needed none):
  /// the notification prompt may come now.
  static void locationDone([Object owner = PushPermission]) {
    _homesDone.add(owner);
    askIfDue();
  }

  /// Home [owner] left (sign-out): the next home asks for location first again.
  static void homeGone([Object owner = PushPermission]) => _homesDone.remove(owner);

  /// Asks now if push wants it and it is due. One prompt at a time.
  static Future<void> askIfDue() => _asking ??= _ask().whenComplete(() => _asking = null);

  static Future<void> _ask() async {
    if (!_wanted) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final force = _force;
      _wanted = false;
      _force = false;
      if (!force && prefs.getBool(askedKey) == true) return;
      await PermissionGate.run(request);
      // Saved once the prompt was really shown and answered.
      await prefs.setBool(askedKey, true);
    } catch (e) {
      debugPrint('[push] permission request failed: $e');
    }
  }

  @visibleForTesting
  static void reset() {
    request = _firebaseRequest;
    _wanted = false;
    _force = false;
    _homesDone.clear();
    _asking = null;
  }
}
