import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gora_driver/features/auth/sms_otp.dart';
import 'package:gora_driver/features/home/widgets/home_popup.dart';
import 'package:gora_driver/features/ride/logic/dismissed_requests.dart';
import 'package:gora_driver/features/ride/pages/incoming_requests_page.dart';
import 'package:gora_driver/features/ride/widgets/arrival_hint.dart';
import 'package:gora_driver/features/wallet/wallet_sync.dart';
import 'package:geolocator/geolocator.dart' show LocationAccuracyStatus, ServiceStatus;
import 'package:gora_driver/services/google_auth.dart';
import 'package:gora_driver/services/location_guard.dart';
import 'package:gora_driver/services/location_service.dart';
import 'package:gora_driver/services/map_start.dart';
import 'package:gora_driver/services/net_status.dart';
import 'package:gora_driver/services/online_seen.dart';
import 'package:gora_driver/services/push_service.dart';
import 'package:gora_driver/services/ride_location_watch.dart';
import 'package:gora_driver/services/temp_files.dart';
import 'package:gora_driver/services/token_store.dart';

/// Runs before every test file.
///
/// The session token lives in flutter_secure_storage (TokenStore). Widget tests
/// have no platform plugin, and an unanswered platform call never completes in
/// testWidgets' fake time — every screen that reads the token would hang. So
/// each test starts with an empty in-memory secure store on the plugin's
/// method channel. A test that installs its own handler on that channel
/// replaces this one; tests that seed a token through SharedPreferences still
/// work (TokenStore migrates it).
const _secureChannel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  // No Firebase / Google Play services under flutter_tester.
  PushService.enabled = false;
  setUp(() {
    // The Google button is Android-only; tests that cover it switch it on.
    GoogleAuth.available = false;
    GoogleAuth.debugIdToken = null;
    final store = <String, String>{};
    TokenStore.resetForTest();
    // Where the maps start: no fix remembered from an earlier test.
    LastFix.resetForTest();
    MapStart.zoneCentre = null;
    // A fresh app start for the app-open popup (one try per start).
    HomePopup.resetForTest();
    // No request declined / timed out on this phone in an earlier test (a
    // decline is remembered locally for 45 s), and no admin ringtone cached.
    DismissedRequests.clear();
    IncomingRequestsPage.resetRingtoneCache();
    // A fresh app run for "You have reached …" (once per ride and leg).
    ArrivalNotices.resetForTest();
    // No wallet balance remembered (or credit being looked for) from an
    // earlier test.
    WalletSync.resetForTest();
    // The OTP screen's SMS auto-read: no SMS, unless a test injects a source
    // (the real one would call a plugin that never answers here).
    SmsOtp.source = const NoSmsSource();
    // Fix round s2 (1.7.0): online, the location switch is on and never
    // changes; the location is precise; no fake-GPS refusal; internet is up;
    // nothing stamped "online"; a sign-out has no files to clear. A test that
    // needs otherwise sets it.
    GpsWatch.resetForTest();
    GpsWatch.statusStream = () => const Stream<ServiceStatus>.empty();
    GpsWatch.isEnabled = () async => true;
    LocationService.accuracyImpl = () async => LocationAccuracyStatus.precise;
    MockLocation.resetForTest();
    // Review 2026-12-22 item 15: on a ride, location is on and allowed; a
    // test that needs otherwise sets it.
    RideLocationWatch.resetForTest();
    NetStatus.resetForTest();
    OnlineSeen.resetForTest();
    TempFiles.resetForTest();
    TempFiles.cacheDir = () async => throw UnsupportedError('no cache folder in tests');
    TempFiles.documentsDir = () async => throw UnsupportedError('no documents folder in tests');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_secureChannel, (c) async {
      final args = (c.arguments as Map?) ?? const {};
      final key = args['key'] as String?;
      switch (c.method) {
        case 'read':
          return store[key];
        case 'write':
          if (key != null) store[key] = args['value'] as String;
          return null;
        case 'delete':
          store.remove(key);
          return null;
        case 'containsKey':
          return store.containsKey(key);
        case 'readAll':
          return Map<String, String>.from(store);
        case 'deleteAll':
          store.clear();
          return null;
      }
      return null;
    });
  });
  await testMain();
}
