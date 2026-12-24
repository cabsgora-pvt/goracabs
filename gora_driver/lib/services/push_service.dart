import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../features/vehicles/vehicles_api.dart';
import '../l10n/l10n.dart';
import 'driver_api_service.dart';
import 'push_open.dart';
import 'session.dart';

/// Batch D15: the screen a tapped push should open, by its `type`. Null: just
/// open the app (its own polling shows the current state).
String? routeForPush(Map<String, dynamic> data) {
  final t = (data['type'] ?? '').toString();
  if (t.startsWith('help_')) return '/help-center';
  // R2: a document expiry reminder, and a renewal approved / not accepted
  // (goraadmin lib/doc-expiry.ts, lib/doc-renewal.ts — both 'doc_expiry'):
  // the Documents page, where the captain renews it.
  if (t.startsWith('doc_')) return '/documents';
  // 1.7.9: a vehicle approved / not approved (goraadmin lib/driver-vehicles.ts):
  // My vehicles (MyVehiclesPage.route), where a rejected one is sent again.
  if (t == vehicleReviewPush) return '/vehicles';
  return null;
}

/// The push for a vehicle's admin review: {type, vehicleId, status}.
const vehicleReviewPush = 'vehicle_review';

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
      // A tap on a Help Center push opens the Help Center (D15), on a lost
      // item report its page, on a ride reminder the ride (push_open.dart).
      FirebaseMessaging.onMessageOpenedApp.listen((m) => PushOpen.open(m.data));
      // In the foreground Android shows nothing: a captain on the home screen
      // still hears that someone nearby needs help, or what a rider lost.
      FirebaseMessaging.onMessage.listen(_onForeground);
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
      // Opened from a push while the app was closed: once signed in, go there
      // — on top of home, once it is up (PushOpen waits for it).
      if (!_initialHandled) {
        _initialHandled = true;
        final m = await FirebaseMessaging.instance.getInitialMessage();
        if (m != null) PushOpen.open(m.data);
      }
    } catch (e) {
      debugPrint('[push] register failed: $e');
    }
  }

  static bool _initialHandled = false;

  static void _onForeground(RemoteMessage m) {
    // A vehicle approved / not approved: My vehicles, if open, shows it now.
    if ((m.data['type'] ?? '').toString() == vehicleReviewPush) VehiclesApi.reloads.value++;
    if (pushTargetFor(m.data) == null) return;
    final ctx = Session.navigatorKey.currentContext;
    final title = m.notification?.title ?? '';
    final body = m.notification?.body ?? '';
    if (ctx == null || (title.isEmpty && body.isEmpty)) return;
    ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(SnackBar(
      key: const ValueKey('push_help_snack'),
      content: Text([title, body].where((x) => x.isNotEmpty).join('\n')),
      duration: const Duration(seconds: 8),
      action: SnackBarAction(label: 'View'.tr, onPressed: () => PushOpen.open(m.data)),
    ));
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

  /// Item 23: the next [register] sends the token again — with the app's
  /// language — even though the server already has it (the language alone
  /// could not be sent after a change).
  static void resendToken() => _sent = null;

  /// The token the server last took (tests).
  @visibleForTesting
  static String? get sentToken => _sent;
  @visibleForTesting
  static set sentToken(String? t) => _sent = t;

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
