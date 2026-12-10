import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/otp_screen.dart';
import 'package:customer_app/services/session_guard.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/emergency_contacts_store.dart';
import 'package:customer_app/utils/pending_coupon.dart';
import 'package:customer_app/utils/recent_places.dart';
import 'package:customer_app/utils/rider_local_data.dart';
import 'package:customer_app/utils/saved_places.dart';
import 'package:customer_app/utils/sms_otp.dart';
import 'package:customer_app/widgets/booking_for.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Logout and the next rider on the same phone (item 13, "resets").
//
// The phone keeps lists that belong to the signed-in rider: emergency
// contacts (SOS calls the first one, offline from this copy), saved places
// and Home / Work changes not yet sent, the people they booked for, hidden
// recents, a coupon for the next booking. Another rider signing in used to
// get all of it — and the next sync sent the last rider's Home / Work (or
// their unsent clear) up to the new account. Now a sign-in by anyone else
// starts from nothing; the same rider keeps theirs.
// Each list is written and read through its own class, so the keys
// RiderLocalData drops are the ones the app really uses.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

const _home = FavouritePlace('A-wing, Vaishali Nagar, Jaipur', lat: 26.91, lng: 75.74);

/// Rider A's lists, through the app's own classes.
Future<void> _seedRiderA() async {
  await EmergencyContactsStore.save([
    {'id': 'c1', 'name': 'Mummy', 'phone': '9811111111', 'relation': 'Mother'},
    {'name': 'Bhai', 'phone': '9822222222', 'relation': 'Brother'}, // added offline
  ]);
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString('fav_locations',
      FavouritePlace.encodeAll({'Home': _home, 'Office': const FavouritePlace('Tonk Road office', lat: 26.85, lng: 75.80)}));
  await RecentPassengers.remember(const BookingFor.other('Asha', '9833333333'));
  await HiddenRecents.save([{'address': 'Old flat', 'lat': 26.9, 'lng': 75.8}]);
  await PendingCoupon.save('SAVE50');
  // A Home change made with no connection: still to go up.
  await http.runWithClient(() => SavedPlacesSync.push('Home', _home),
      () => MockClient((req) async => throw http.ClientException('offline', req.url)));
}

/// What the next sync of saved places sends: the PUT bodies.
Future<List<Map<String, dynamic>>> _syncSends(Map<String, FavouritePlace> local) async {
  final puts = <Map<String, dynamic>>[];
  await http.runWithClient(() => SavedPlacesSync.sync(local), () => MockClient((req) async {
        if (req.method == 'PUT') puts.add(jsonDecode(req.body) as Map<String, dynamic>);
        return _json({'places': {'home': null, 'work': null}});
      }));
  return puts;
}

Future<Map<String, FavouritePlace>> _favourites() async =>
    FavouritePlace.decodeAll((await SharedPreferences.getInstance()).getString('fav_locations'));

Future<void> _expectRiderAGone() async {
  expect(await EmergencyContactsStore.load(), isEmpty, reason: "SOS would call the last rider's contacts");
  expect(await _favourites(), isEmpty);
  expect(await RecentPassengers.load(), isEmpty);
  expect(await HiddenRecents.load(), isEmpty);
  expect(await PendingCoupon.load(), isNull);
  expect(await _syncSends({}), isEmpty, reason: "nothing of the last rider's goes up to this account");
}

Future<void> _expectRiderAKept() async {
  expect(await EmergencyContactsStore.load(), hasLength(2));
  expect((await _favourites()).keys, containsAll(['Home', 'Office']));
  expect(await RecentPassengers.load(), hasLength(1));
  expect(await PendingCoupon.load(), isNotNull);
}

class _NoSms implements SmsCodeSource {
  @override
  Future<String?> listen() async => null;
  @override
  Future<void> stop() async {}
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('RiderLocalData', () {
    test('another account signs in: the last rider\'s lists are gone', () async {
      await RiderLocalData.signedIn('userA');
      await _seedRiderA();
      // Before: A's unsent Home would go up with the next sync.
      await RiderLocalData.signedIn('userB');
      await _expectRiderAGone();
      expect((await SharedPreferences.getInstance()).getString(RiderLocalData.ownerKey), 'userB');
    });

    test('the same rider signs in again: everything kept, the unsent Home still goes up', () async {
      await RiderLocalData.signedIn('userA');
      await _seedRiderA();
      await RiderLocalData.signedIn('userA');
      await _expectRiderAKept();
      final sends = await _syncSends(await _favourites());
      expect(sends, hasLength(1));
      expect((sends.single['home'] as Map)['address'], _home.address);
    });

    test('nobody on record: a sign-in drops what is there; a loaded profile claims it, dropping nothing', () async {
      await _seedRiderA();
      await RiderLocalData.adopt('userA');
      await _expectRiderAKept();
      expect((await SharedPreferences.getInstance()).getString(RiderLocalData.ownerKey), 'userA');
      await RiderLocalData.adopt('userB');
      expect((await SharedPreferences.getInstance()).getString(RiderLocalData.ownerKey), 'userA',
          reason: 'adopt never takes over data on record for someone');

      SharedPreferences.setMockInitialValues({});
      await _seedRiderA();
      await RiderLocalData.signedIn('userA');
      await _expectRiderAGone();
    });

    test('no account id: nothing happens', () async {
      await RiderLocalData.signedIn('userA');
      await _seedRiderA();
      await RiderLocalData.signedIn('');
      await RiderLocalData.adopt('');
      await _expectRiderAKept();
    });

    test('the account id of verify-otp (id) and of the profile (_id)', () {
      expect(RiderLocalData.idOf({'id': 'u1', 'name': 'A'}), 'u1');
      expect(RiderLocalData.idOf({'_id': 'u2'}), 'u2');
      expect(RiderLocalData.idOf(null), '');
      expect(RiderLocalData.idOf('u3'), '');
    });

    test('a loaded profile claims the data for its rider', () async {
      SharedPreferences.setMockInitialValues({'user_token': 't'});
      await http.runWithClient(() => UserProvider().loadProfile(),
          () => MockClient((req) async => _json({'user': {'_id': 'userA', 'name': 'Asha', 'phone': '9000000001'}})));
      expect((await SharedPreferences.getInstance()).getString(RiderLocalData.ownerKey), 'userA');
    });
  });

  group('OTP sign-in on a shared phone', () {
    Future<List<http.Request>> signIn(WidgetTester tester, String userId) async {
      final real = SmsOtp.source;
      SmsOtp.source = _NoSms();
      addTearDown(() => SmsOtp.source = real);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('flutter.baseflow.com/geolocator'),
          (call) async => call.method == 'isLocationServiceEnabled' ? false : null);
      tester.view.physicalSize = const Size(400, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final requests = <http.Request>[];
      final api = MockClient((req) async {
        requests.add(req);
        final p = req.url.path;
        if (p.endsWith('/verify-otp')) {
          return _json({'token': 'tok-$userId', 'isNewUser': false,
              'user': {'id': userId, 'name': 'Ravi', 'phone': '9000000002'}});
        }
        if (p.endsWith('/auth/user/profile')) return _json({'user': {'_id': userId, 'name': 'Ravi', 'phone': '9000000002'}});
        if (p.endsWith('/rides/active')) return _json({'ride': null});
        if (p.endsWith('/rides/user')) return _json({'rides': [], 'hasMore': false});
        if (p.endsWith('/auth/user/saved-places')) return _json({'places': {'home': null, 'work': null}});
        if (p.endsWith('/user/sos-contacts')) return _json({'contacts': []});
        return _json({});
      });
      await http.runWithClient(() async {
        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => UserProvider()),
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ],
          child: MaterialApp(theme: AppTheme.lightTheme, navigatorKey: SessionGuard.navigatorKey,
              home: const OtpScreen(phone: '9000000002')),
        ));
        await tester.enterText(find.byKey(const ValueKey('otp-field')), '123456');
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }, () => api);
      return requests;
    }

    Future<void> done(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
      while (tester.takeException() != null) {}
    }

    testWidgets("a different rider: none of the last rider's lists, and A's Home is not sent as theirs", (tester) async {
      await RiderLocalData.signedIn('userA');
      await _seedRiderA();
      final requests = await signIn(tester, 'userB');
      final puts = requests.where((r) => r.method == 'PUT' && r.url.path.endsWith('/saved-places')).toList();
      expect(puts, isEmpty, reason: "home's first sync used to send A's unsent Home to B's account");
      expect(requests.where((r) => r.method == 'POST' && r.url.path.endsWith('/user/sos-contacts')), isEmpty,
          reason: "A's offline contact is not uploaded as B's");
      expect(await EmergencyContactsStore.load(), isEmpty);
      expect(await RecentPassengers.load(), isEmpty);
      expect((await SharedPreferences.getInstance()).getString(RiderLocalData.ownerKey), 'userB');
      await done(tester);
    });

    testWidgets('the same rider: kept', (tester) async {
      await RiderLocalData.signedIn('userA');
      await _seedRiderA();
      await signIn(tester, 'userA');
      expect(await RecentPassengers.load(), hasLength(1));
      expect((await _favourites()).keys, contains('Office'));
      await done(tester);
    });
  });
}
