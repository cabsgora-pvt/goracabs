import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/services/app_foreground.dart';
import 'package:customer_app/services/device_id.dart';
import 'package:customer_app/services/foreground_push.dart';
import 'package:customer_app/services/google_auth.dart';
import 'package:customer_app/services/push_service.dart';
import 'package:customer_app/services/location_service.dart';
import 'package:customer_app/services/payment_service.dart';
import 'package:customer_app/services/permission_gate.dart';
import 'package:customer_app/services/session_guard.dart';
import 'package:customer_app/services/session_refresh.dart';
import 'package:customer_app/services/update_gate.dart';
import 'package:customer_app/utils/chat_block.dart';
import 'package:customer_app/utils/siren.dart';
import 'package:customer_app/utils/store_links.dart';
import 'package:customer_app/widgets/app_open_popup.dart';

/// Runs around every test file in this directory.
///
/// The rider's token lives in flutter_secure_storage. There is no keystore
/// under flutter_tester, and a call to the missing plugin only fails on the
/// real event loop — which a widget test's fake clock never reaches, so every
/// API call would wait forever for its token. The plugin's own in-memory mock
/// stands in, emptied before each test so no token leaks from one to the next
/// (tests still seed SharedPreferences, which getToken migrates from).
/// The once-only 401 sign-out is re-armed for each test as well.
///
/// The app's start / resume work (update check, session refresh, payment
/// retry) is off: tests that cover it call it directly. Cached configs, the
/// refresh hint and the update state are cleared so no test sees another's.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  AppForeground.enabled = false;
  // No Firebase / Google Play services under flutter_tester.
  PushService.enabled = false;
  setUp(() {
    ApiService.resetConfigCaches();
    SessionRefresher.reset();
    UpdateGate.reset();
    FlutterSecureStorage.setMockInitialValues({});
    // The phone's id (x-device-id) comes from a native channel that does not
    // exist under flutter_tester; like the keystore, a call to it would never
    // answer on a widget test's fake clock. fix_s2_app_test covers the channel.
    DeviceId.debugSet('test-device');
    // A 401 in one test must not leave the next one "already signed out".
    SessionGuard.reset();
    // Every test is a fresh app start for the app-open popup.
    AppOpenPopups.reset();
    // The location explanation dialog is the real one unless a test swaps it.
    LocationService.reset();
    // No prompt left open by another test; push asks for nothing unless a
    // test says it wants to (there is no Firebase here).
    PermissionGate.reset();
    PushPermission.reset();
    ForegroundPush.reset();
    // The phone's real platform (Android under flutter_tester) for store links.
    StoreLinks.debugPlatform = null;
    // No audio plugin under flutter_tester: the SOS siren plays nothing.
    SirenKit.create = SilentSiren.new;
    ChatBlockStore.blocked.value = <String>{};
    // The Google button is Android-only; tests that cover it switch it on.
    GoogleAuth.available = false;
    GoogleAuth.debugIdToken = null;
    // No wallet top-up left "being confirmed" by another test (Add Money
    // would open with Add off), and no payment state carried over.
    PaymentService.debugReset();
    PushService.debugReset();
  });
  await testMain();
}

/// The SOS siren in tests: records nothing, plays nothing.
class SilentSiren implements SirenSound {
  @override
  Future<void> start() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
}
