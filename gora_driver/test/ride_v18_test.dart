import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/features/ride/logic/job_settlement.dart';
import 'package:gora_driver/features/ride/logic/request_announcement.dart';
import 'package:gora_driver/features/ride/logic/ride_actions.dart';
import 'package:gora_driver/features/ride/logic/rider_rating.dart';
import 'package:gora_driver/features/ride/pages/incoming_requests_page.dart';
import 'package:gora_driver/features/ride/pages/invoice_page.dart';
import 'package:gora_driver/features/ride/pages/review_page.dart';
import 'package:gora_driver/features/ride/widgets/nav_map.dart';
import 'package:gora_driver/features/ride/widgets/otp_dialog.dart';
import 'package:gora_driver/features/ride/widgets/ride_details_sheet.dart';
import 'package:gora_driver/features/ride/widgets/swipe_to_confirm.dart';
import 'package:gora_driver/features/ride/widgets/voice_guide.dart';
import 'package:gora_driver/l10n/hi_ride.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/models/models.dart';

import 'ride_shell_test.dart' as shell;

// ─────────────────────────────────────────────────────────────────────────────
// Driver app v1.8 — the ride items from the client's list:
//  16 the request card shows only what the driver gets
//  17 the ride screen's rider block, "Ride details", "Cancel ride", and an
//     arrow (not a location pin) on every swipe
//  18 the OTP is four boxes, no "e.g. 1234"
//  19 SOS heads the right-hand map buttons, off the "TO PICKUP" chip
//  20 every service ends on a full "Ride completed" screen
//  21 the rating tags follow the stars
//  23 "arrived" only within 100 m of the pickup
//  plus: Hindi for every new string, "ride" never "trip"
// (25, the rider's fixed ride PIN, is server-side: see the backend test.)
// ─────────────────────────────────────────────────────────────────────────────

// shell.ride()'s pickup.
const _pickup = LatLng(23.0225, 72.5714);
LatLng _north(LatLng p, double metres) => LatLng(p.latitude + metres / 111320, p.longitude);

Map<String, dynamic> _feed(String id, {Map<String, dynamic> extra = const {}}) => {
  'id': id, 'service': 'taxi', 'riderName': 'Rahul Mehta', 'vehicleType': 'Cab',
  'pickupAddress': 'Law Garden, Ellisbridge, Ahmedabad', 'dropAddress': 'Prahlad Nagar, Ahmedabad',
  'pickupLat': 23.0266, 'pickupLng': 72.5609, 'dropLat': 23.0120, 'dropLng': 72.5108,
  'fare': 142, 'tip': 20, 'totalFare': 162, 'distance': 6.2, 'paymentMode': 'cash', 'status': 'pending',
  'estDriverEarning': 118.4,
  ...extra,
};

RideRequestModel _rideFor({String service = 'taxi', String status = 'accepted', Map<String, dynamic> extra = const {}}) =>
    RideRequestModel.fromJson({
      'id': 'ride-1', 'service': service, 'status': status, 'riderName': 'Rahul Mehta', 'riderPhone': '9876543210',
      'vehicleType': 'Cab', 'pickupAddress': 'Law Garden, Ellisbridge', 'dropAddress': 'Prahlad Nagar',
      'pickupLat': _pickup.latitude, 'pickupLng': _pickup.longitude, 'dropLat': 23.0732, 'dropLng': 72.6208,
      'fare': 250, 'totalFare': 250, 'distance': 7.4, 'duration': 18, 'paymentMode': 'cash',
      ...extra,
    });

Future<void> _pumpFor(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _feedFix(WidgetTester tester, LatLng at) =>
    tester.widget<NavMapPanel>(find.byType(NavMapPanel)).onPosition!(at);

void main() {
  setUp(() {
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
    );
  });
  tearDown(() => L10n.debugSet('en'));

  // ── 16 ─────────────────────────────────────────────────────────────────────
  group('16 request card: only the driver\'s income', () {
    Future<void> show(WidgetTester tester, List<Map<String, dynamic>> rides) async {
      tester.view.physicalSize = const Size(360, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: IncomingRequestsPage()));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }, () => MockClient((req) async => http.Response(
          jsonEncode(req.url.path.endsWith('/rides/driver/pending') ? {'rides': rides} : {}), 200)));
      while (tester.takeException() != null) {}
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      while (tester.takeException() != null) {}
    }

    // v2.1 (item 33): the tip shows beside the driver's part as "+ ₹20 tip",
    // so the headline is the estimate without it (₹118 − ₹20 tip = ₹98).
    testWidgets('"₹98 + ₹20" under "You get ≈" is the headline; the rider\'s ₹142 / ₹162 is nowhere', (tester) async {
      await show(tester, [_feed('r1')]);
      final big = find.byKey(const ValueKey('you_get_r1'));
      expect(big, findsOneWidget);
      expect(tester.widget<Text>(big).textSpan!.toPlainText(), '₹98 + ₹20');
      expect(find.text('You get ≈'), findsOneWidget);
      expect(tester.widget<Text>(big).style!.fontSize, greaterThanOrEqualTo(30), reason: 'big, not a footnote');
      expect(find.text('+ ₹20 tip'), findsOneWidget, reason: 'the tip is the driver\'s');
      expect(find.textContaining('₹142'), findsNothing);
      expect(find.textContaining('₹162'), findsNothing);
      expect(find.text('New ride request'), findsOneWidget);
      await close(tester);
    });

    testWidgets('no tip: no tip line', (tester) async {
      await show(tester, [_feed('r2', extra: {'tip': 0, 'totalFare': 142})]);
      expect(find.byKey(const ValueKey('you_get_r2')), findsOneWidget);
      expect(find.textContaining('tip'), findsNothing);
      await close(tester);
    });

    testWidgets('an older server without an estimate: the fare, labelled as the fare', (tester) async {
      await show(tester, [_feed('r3', extra: {'estDriverEarning': null})]);
      final big = find.byKey(const ValueKey('fare_only_r3'));
      expect(big, findsOneWidget);
      expect(tester.widget<Text>(big).textSpan!.toPlainText(), '₹142 + ₹20');
      expect(find.text('Ride fare'), findsOneWidget);
      expect(find.textContaining('You get'), findsNothing);
      await close(tester);
    });

    test('the spoken request says the earning too', () {
      final r = RideRequestModel.fromJson(_feed('r4'));
      expect(RequestAnnouncer.phrase(r, VoiceLanguage.english), 'New ride, 118 rupees');
      final old = RideRequestModel.fromJson(_feed('r5', extra: {'estDriverEarning': null}));
      expect(RequestAnnouncer.phrase(old, VoiceLanguage.english), 'New ride, 162 rupees');
      final out = RideRequestModel.fromJson(_feed('r6', extra: {'service': 'outstation'}));
      expect(RequestAnnouncer.phrase(out, VoiceLanguage.english), 'New outstation ride, 118 rupees');
    });
  });

  // ── 17 ─────────────────────────────────────────────────────────────────────
  group('17 ride screen: rider block, details, cancel, arrow thumbs', () {
    test('/active preferences parse to names; bare keys read as words', () {
      expect(RideRequestModel.preferenceNamesOf([{'key': 'pet', 'name': 'Pet friendly'}, {'key': 'x_l'}]), ['Pet friendly', 'x_l']);
      expect(RideRequestModel.preferenceNamesOf(['extra_luggage', 'extra_luggage']), ['Extra luggage']);
      expect(RideRequestModel.preferenceNamesOf(null), isEmpty);
    });

    testWidgets('the rider block: rating, payment, booked for, stops, preferences', (tester) async {
      final r = _rideFor(extra: {
        'riderRating': 4.6, 'bookingFor': 'other', 'passengerName': 'Asha Sharma', 'passengerPhone': '9000000001',
        'stops': [{'address': 'Stop A', 'lat': 23.03, 'lng': 72.55}, {'address': 'Stop B', 'lat': 23.04, 'lng': 72.56}],
        'preferences': [{'key': 'pet', 'name': 'Pet friendly'}, {'key': 'lug', 'name': 'Extra luggage'}],
      });
      await shell.openScreen(tester, onRide: r);
      expect(find.byKey(const Key('contact-rating')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('contact-rating'))).data, '4.6');
      expect(find.text('Asha Sharma'), findsOneWidget, reason: 'the passenger is who the driver meets');
      final facts = find.byKey(const Key('rider-block-facts'));
      expect(facts, findsOneWidget);
      for (final t in ['Cash — collect from rider', 'For Asha Sharma', '2 stops', 'Pet friendly', 'Extra luggage']) {
        expect(find.descendant(of: facts, matching: find.text(t)), findsOneWidget, reason: t);
      }
      await shell.teardown(tester);
    });

    testWidgets('every swipe on the ride screens has the double-chevron thumb, never a pin', (tester) async {
      await shell.openScreen(tester, onRide: _rideFor());
      _feedFix(tester, _pickup);
      await tester.pump();
      expect(find.byType(SwipeToConfirm), findsWidgets);
      expect(find.byIcon(Icons.place_rounded), findsNothing);
      expect(find.byKey(const ValueKey('swipe_thumb')), findsNWidgets(find.byType(SwipeToConfirm).evaluate().length));
      expect(tester.widget<Icon>(find.byKey(const ValueKey('swipe_thumb')).first).icon,
          Icons.keyboard_double_arrow_right_rounded);
      await shell.teardown(tester);
    });

    testWidgets('"Ride details" opens everything in one sheet', (tester) async {
      final r = _rideFor(extra: {'riderRating': 4.2, 'stops': [{'address': 'Iscon Mall', 'lat': 23.03, 'lng': 72.55}],
          'preferences': [{'key': 'pet', 'name': 'Pet friendly'}], 'paymentMode': 'online'});
      await shell.openScreen(tester, onRide: r);
      await tester.tap(find.byKey(const Key('trip-ride-details')));
      await tester.pumpAndSettle();
      final sheet = find.byType(RideDetailsSheet);
      expect(sheet, findsOneWidget);
      for (final t in ['Ride details', 'Rahul Mehta', '4.2', 'Paid online', 'Law Garden, Ellisbridge', 'Iscon Mall',
          'Prahlad Nagar', 'Pet friendly', 'Taxi · Cab']) {
        expect(find.descendant(of: sheet, matching: find.text(t)), findsOneWidget, reason: t);
      }
      expect(find.descendant(of: sheet, matching: find.byKey(const Key('details-cancel-ride'))), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('"Cancel ride": a reason is required, then the server\'s cancel, then home', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, onRide: _rideFor(status: 'arrived'), log: log,
          override: (req) async => req.url.path.endsWith('/cancel')
              ? http.Response(jsonEncode({'success': true, 'cancellationFee': 0}), 200) : null);
      final confirm = find.byKey(const Key('confirm-cancel-ride'));
      await shell.act(() async {
        await tester.tap(find.byKey(const Key('trip-cancel-ride')));
        await _pumpFor(tester, 600);
        expect(find.text('Please select a reason to cancel the ride'), findsOneWidget);
        expect(tester.widget<ElevatedButton>(confirm).onPressed, isNull, reason: 'no reason yet');
        await tester.tap(find.byKey(const ValueKey('cancel_reason_Wrong pickup location')));
        await tester.pump();
        expect(tester.widget<ElevatedButton>(confirm).onPressed, isNotNull);
        await tester.tap(confirm);
        await _pumpFor(tester, 1200);
      });
      final sent = shell.posts(log, '/rides/ride-1/cancel');
      expect(sent, hasLength(1));
      expect(sent.single.body, {'reason': 'Wrong pickup location'}, reason: 'who cancels is the token, not the body');
      expect(find.text('Ride cancelled'), findsOneWidget);
      expect(find.text('HOME'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('"Go back" sends nothing', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, onRide: _rideFor(), log: log);
      await tester.tap(find.byKey(const Key('trip-cancel-ride')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('cancel-sheet-go-back')));
      await tester.pumpAndSettle();
      expect(shell.posts(log, '/cancel'), isEmpty);
      expect(find.byKey(const Key('trip-cancel-ride')), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('a refused cancel says why and stays on the ride', (tester) async {
      await shell.openScreen(tester, onRide: _rideFor(),
          override: (req) async => req.url.path.endsWith('/cancel')
              ? http.Response(jsonEncode({'error': 'Ride already completed'}), 400) : null);
      await shell.act(() async {
        await tester.tap(find.byKey(const Key('trip-cancel-ride')));
        await _pumpFor(tester, 600);
        await tester.tap(find.byKey(const ValueKey('cancel_reason_Heavy traffic')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('confirm-cancel-ride')));
        await _pumpFor(tester, 1200);
      });
      expect(find.text('Could not cancel the ride: Ride already completed'), findsOneWidget);
      expect(find.text('HOME'), findsNothing);
      await shell.teardown(tester);
    });

    // v1.9 (#10): the bar keeps its shape once the ride starts — "Go to Drop"
    // and "Ride details" stay; only the cancel goes.
    testWidgets('once the ride has started there is no cancel; the details and "Go to Drop" stay', (tester) async {
      await shell.openScreen(tester, onRide: _rideFor(status: 'ongoing'));
      expect(find.byKey(const Key('trip-cancel-ride')), findsNothing);
      expect(find.byKey(const Key('trip-ride-details')), findsOneWidget);
      expect(find.text('Go to Drop'), findsOneWidget);
      await tester.tap(find.byKey(const Key('trip-ride-details')));
      await tester.pumpAndSettle();
      expect(find.byType(RideDetailsSheet), findsOneWidget);
      expect(find.byKey(const Key('details-cancel-ride')), findsNothing, reason: 'no cancel inside the sheet either');
      await shell.teardown(tester);
    });
  });

  // ── 18 ─────────────────────────────────────────────────────────────────────
  group('18 OTP: four boxes, no sample code', () {
    Future<Future<String?>> open(WidgetTester tester) async {
      late Future<String?> result;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () => result = OtpDialog.show(context, title: 'Enter Ride OTP',
              label: 'Ask the rider for their 4-digit OTP', action: 'Start'),
          child: const Text('open'),
        ),
      ))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('four boxes, a numeric keypad, no "e.g." hint', (tester) async {
      await open(tester);
      for (var i = 0; i < otpLength; i++) {
        expect(find.byKey(ValueKey('otp_box_$i')), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('otp_box_4')), findsNothing);
      expect(find.textContaining('e.g.'), findsNothing);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.keyboardType, TextInputType.number);
      expect(field.decoration?.hintText, isNull);
      expect(field.autofocus, isTrue);
    });

    testWidgets('each digit lands in the next box, and the 4th submits by itself', (tester) async {
      final result = await open(tester);
      await tester.enterText(find.byType(TextField), '48');
      await tester.pump();
      String box(int i) => (tester.widget<Text>(find.descendant(of: find.byKey(ValueKey('otp_box_$i')), matching: find.byType(Text))).data ?? '');
      expect([box(0), box(1), box(2), box(3)], ['4', '8', '', '']);
      await tester.enterText(find.byType(TextField), '4821');
      await tester.pump();
      expect([box(0), box(1), box(2), box(3)], ['4', '8', '2', '1']);
      await tester.pump(otpAutoSubmitAfter + const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
      expect(await result, '4821');
    });

    testWidgets('a pasted "OTP: 48 21 thanks 9" fills the four boxes with its digits', (tester) async {
      final result = await open(tester);
      await tester.enterText(find.byType(TextField), 'OTP: 48 21 thanks 9');
      await tester.pump();
      expect(tester.widget<TextField>(find.byType(TextField)).controller, isNull);
      await tester.pump(otpAutoSubmitAfter + const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
      expect(await result, '4821');
    });

    test('otpDigitsOf keeps digits only, at most four', () {
      expect(otpDigitsOf('48a2-1'), '4821');
      expect(otpDigitsOf('123456'), '1234');
      expect(otpDigitsOf(''), '');
    });

    testWidgets('the ride screen opens it with no sample code', (tester) async {
      await shell.openScreen(tester, onRide: _rideFor(status: 'arrived'));
      await shell.act(() async {
        await tester.tap(find.text('Enter OTP to start ride'));
        await _pumpFor(tester, 500);
      });
      expect(find.text('Enter Ride OTP'), findsOneWidget);
      expect(find.textContaining('e.g.'), findsNothing);
      expect(find.byKey(const ValueKey('otp_box_3')), findsOneWidget);
      await shell.teardown(tester);
    });
  });

  // ── 19 ─────────────────────────────────────────────────────────────────────
  group('19 SOS: top-right corner, clear of the phase chip, the route card and the map buttons', () {
    // 411 × 914: a Pixel-size phone, where the phase pill is far narrower than
    // half the row — SOS must still sit in the corner, not drift to the middle.
    for (final size in [shell.kSmall, shell.kCommon, const Size(411, 914)]) {
      testWidgets('at ${size.width.round()}pt wide', (tester) async {
        await shell.openScreen(tester, onRide: _rideFor(), size: size);
        final sos = find.byKey(const Key('trip-sos'));
        expect(sos, findsOneWidget);
        final sosRect = tester.getRect(sos);
        expect(sosRect.width, 48);
        expect(sosRect.height, 48);
        expect(tester.widget<Material>(sos).color, const Color(0xFFE53935), reason: 'clearly red');
        // Top-right corner, above the map's buttons and the route card, so it
        // never covers the ETA.
        final recenter = tester.getRect(find.byTooltip('Recenter'));
        expect(sosRect.bottom, lessThanOrEqualTo(recenter.top), reason: 'above Recenter');
        expect(sosRect.right, closeTo(size.width - 14, 1), reason: 'in the corner: the 14 pt page margin, no gap');
        expect(sosRect.center.dx, greaterThan(size.width / 2));
        final toCard = find.textContaining('To ');
        for (final e in toCard.evaluate()) {
          final r = tester.getRect(find.byWidget(e.widget));
          expect(sosRect.overlaps(r), isFalse, reason: 'clear of the route card text');
        }
        // Nowhere near "TO PICKUP".
        final chip = tester.getRect(find.byKey(const Key('trip-phase-chip')));
        expect(tester.widget<Text>(find.byKey(const Key('trip-phase-chip'))).data, 'TO PICKUP');
        expect(sosRect.overlaps(chip.inflate(8)), isFalse);
        await shell.teardown(tester);
      });
    }
  });

  // ── 20 ─────────────────────────────────────────────────────────────────────
  group('20 every service ends on a full "Ride completed" screen', () {
    Future<List<shell.ApiCall>> showInvoice(WidgetTester tester, RideCompletionArgs args) async {
      tester.view.physicalSize = const Size(400, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final log = <shell.ApiCall>[];
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          routes: {'/home': (_) => const Scaffold(body: Text('HOME'))},
          onGenerateRoute: (_) => MaterialPageRoute(
            settings: RouteSettings(arguments: args),
            builder: (_) => const InvoicePage(),
          ),
        ));
        await tester.pump();
      }, () => shell.mockApi(log, null));
      return log;
    }

    final services = <String, (RideRequestModel, RideCompletionArgs Function(RideRequestModel), List<String>)>{
      'taxi': (
        _rideFor(extra: {'riderRating': 4.8, 'stops': [{'address': 'Iscon Mall', 'lat': 1, 'lng': 1}]}),
        (r) => RideCompletionArgs(r, driverEarning: 200, adminProfit: 50, fare: 250, paymentMode: 'cash', cashCollected: 250),
        ['Taxi · Cab', 'Ride fare', '₹200', 'Cash', 'Cash collected from rider', 'Law Garden, Ellisbridge', 'Iscon Mall',
         'Prahlad Nagar', 'Rahul Mehta', '4.8', '7.40 km · 18 min'],
      ),
      'rental': (
        _rideFor(service: 'rental', extra: {'packageHours': 4, 'packageKm': 40, 'dropAddress': ''}),
        (r) => RideCompletionArgs(r, driverEarning: 960, adminProfit: 240, fare: 1200, paymentMode: 'online',
            fareLines: rentalFareLines({'baseFare': 999, 'extraHoursCharge': 151, 'extraKmCharge': 50, 'nightCharge': 0}),
            usage: rentalUsage({'actualHours': 4.5, 'actualKm': 44, 'packageHours': 4, 'packageKm': 40})),
        ['Rental · Cab', 'Package fare', '₹999', 'Extra hours', '₹151', 'Extra km', '₹50',
         '4.5 hr · 44.0 km used of 4 hr · 40 km', 'Online', 'Package 4 hr · 40 km', 'Rahul Mehta'],
      ),
      'outstation': (
        _rideFor(service: 'outstation', extra: {'cityFrom': 'Ahmedabad', 'cityTo': 'Surat', 'tripType': 'round_trip'}),
        (r) => RideCompletionArgs(r, driverEarning: 4000, adminProfit: 1000, fare: 5000, tollCollected: 170, paymentMode: 'wallet'),
        ['Outstation · Cab', 'Toll collected from rider', 'Gora wallet', 'Ahmedabad ⇄ Surat', 'Rahul Mehta'],
      ),
      'parcel': (
        _rideFor(service: 'delivery', extra: {'itemType': 'Documents', 'receiverName': 'Meera'}),
        (r) => RideCompletionArgs(r, driverEarning: 80, adminProfit: 20, fare: 100, paymentMode: 'cash', codCollected: 1500),
        ['Parcel · Cab', 'COD collected for the sender', '₹1500', 'Documents · to Meera', 'Sender'],
      ),
      'hire': (
        _rideFor(service: 'hire_driver', extra: {'hireTotalHours': 8, 'dropAddress': ''}),
        (r) => RideCompletionArgs(r, driverEarning: 720, adminProfit: 180, fare: 900, paymentMode: 'cash',
            fareLines: hireFareLines({'finalFare': 900, 'extraCharge': 150, 'extraHours': 1}),
            usage: hireUsage({'actualHours': 9.2, 'totalHours': 8})),
        ['Hire driver · Cab', 'Booked fare', '₹750', 'Overtime (1 hr)', '₹150', 'Worked 9.2 hr of 8 hr booked', 'Booked 8 hr'],
      ),
    };
    services.forEach((name, c) {
      testWidgets(name, (tester) async {
        await showInvoice(tester, c.$2(c.$1));
        expect(find.text('Ride completed'), findsOneWidget);
        expect(find.text('Net earning'), findsOneWidget);
        expect(find.text('Payment'.toUpperCase()), findsOneWidget);
        expect(find.text('Pickup'), findsOneWidget);
        for (final t in c.$3) {
          expect(find.text(t), findsWidgets, reason: '$name: "$t"');
        }
        if (c.$1.dropAddress.isEmpty) expect(find.text('Drop'), findsNothing, reason: 'no empty drop row');
      });
    });

    test('invoiceFor carries the cash taken and a parcel\'s COD; nothing for a pending ride', () {
      final r = _rideFor();
      final a = invoiceFor(r, {'driverEarning': 200, 'adminProfit': 50, 'fare': 250, 'paymentMode': 'cash', 'cashToCollect': 240, 'codSettled': 0});
      expect(a.cashCollected, 240);
      expect(a.codCollected, 0);
      final p = invoiceFor(r, {'paymentMode': 'cash', 'amountDue': 100, 'codSettled': 1500});
      expect(p.cashCollected, 100);
      expect(p.codCollected, 1500);
      final o = invoiceFor(r, {'paymentMode': 'online', 'amountDue': 250}, earningPending: true);
      expect(o.cashCollected, 0);
      // copyWith keeps the money as it was.
      final w = a.copyWith(usage: 'u');
      expect([w.driverEarning, w.adminProfit, w.fare, w.cashCollected, w.usage], [200, 50, 250, 240, 'u']);
    });
  });

  // ── 21 ─────────────────────────────────────────────────────────────────────
  group('21 rating tags follow the stars', () {
    test('praise for 4–5, better for 3, issues for 1–2', () {
      expect(riderRatingTags(5), containsAll(['Polite', 'On time at pickup', 'Clear directions']));
      expect(riderRatingTags(4), riderRatingTags(5));
      expect(riderRatingTags(3), riderNeutralTags);
      expect(riderRatingTags(2), containsAll(['Rude', 'Late', 'Wrong pickup', 'Extra stops', 'Asked to cancel']));
      expect(riderRatingTags(1), riderRatingTags(2));
      expect(riderRatingTags(1).toSet().intersection(riderPraiseTags.toSet()), isEmpty);
      expect(riderRatingQuestion(5), 'What did you like?');
      expect(riderRatingQuestion(3), 'What could be better?');
      expect(riderRatingQuestion(2), 'What went wrong?');
      expect(riderRatingQuestion(1), 'What went wrong?');
      expect(riderReviewText(5, {'Rude', 'Polite'}), 'Polite', reason: 'a tag of other stars is never sent');
    });

    testWidgets('Ride completed: chips and heading change with the stars; the sent review matches', (tester) async {
      tester.view.physicalSize = const Size(400, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final log = <shell.ApiCall>[];
      final api = shell.mockApi(log, null);
      await http.runWithClient(() async {
        await tester.pumpWidget(MaterialApp(
          routes: {'/home': (_) => const Scaffold(body: Text('HOME'))},
          onGenerateRoute: (_) => MaterialPageRoute(
            settings: RouteSettings(arguments: RideCompletionArgs(_rideFor(), driverEarning: 200, adminProfit: 50)),
            builder: (_) => const InvoicePage(),
          ),
        ));
        await tester.pump();
      }, () => api);
      expect(find.text('What did you like?'), findsOneWidget, reason: '5 stars by default');
      expect(find.text('Polite'), findsOneWidget);
      await tester.tap(find.text('Polite'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('invoice_star_2')));
      await tester.pump();
      expect(find.text('What went wrong?'), findsOneWidget);
      expect(find.text('What did you like?'), findsNothing);
      expect(find.text('Polite'), findsNothing);
      for (final t in ['Rude', 'Late', 'Wrong pickup', 'Extra stops', 'Asked to cancel']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      await tester.tap(find.text('Rude'));
      await tester.tap(find.text('Wrong pickup'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('invoice_star_3')));
      await tester.pump();
      expect(find.text('What could be better?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('invoice_star_1')));
      await tester.pump();
      expect(find.text('What went wrong?'), findsOneWidget);
      await tester.tap(find.text('Late'));
      await tester.pump();
      await http.runWithClient(() async {
        await tester.tap(find.text('Done'));
        await _pumpFor(tester, 500);
      }, () => api);
      final rate = shell.posts(log, '/rides/ride-1/rate').single.body;
      expect(rate['rating'], 1);
      expect(rate['review'], 'Late', reason: 'the 2-star picks went when the stars changed');
    });

    testWidgets('the Rate Rider page follows the same rule', (tester) async {
      await tester.pumpWidget(MaterialApp(
        onGenerateRoute: (_) => MaterialPageRoute(
          settings: RouteSettings(arguments: _rideFor()),
          builder: (_) => const ReviewPage(),
        ),
      ));
      await tester.pump();
      expect(find.text('Tap a star to rate the rider'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('review_star_5')));
      await tester.pump();
      expect(find.text('What did you like?'), findsOneWidget);
      expect(find.text('Polite'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('review_star_1')));
      await tester.pump();
      expect(find.text('What went wrong?'), findsOneWidget);
      expect(find.text('Rude'), findsOneWidget);
      expect(find.text('Polite'), findsNothing);
    });
  });

  // ── 23 ─────────────────────────────────────────────────────────────────────
  group('23 "arrived" only within 100 m of the pickup', () {
    test('the gate and its hint', () {
      expect(arriveMaxMeters, 100);
      expect(canMarkArrived(null), isFalse, reason: 'no location: no arrive');
      expect(canMarkArrived(100), isTrue);
      expect(canMarkArrived(100.5), isFalse);
      expect(arriveGateHint(243), 'Reach within 100 m of pickup · 240 m away');
      expect(arriveGateHint(1520), 'Reach within 100 m of pickup · 1.5 km away');
      expect(arriveGateHint(null), startsWith('Getting your location'));
      expect(distanceText(42), '42 m');
      expect(metresToPickup(_rideFor(), _north(_pickup, 240))!, closeTo(240, 2));
      expect(rideActionError({'code': 'LOCATION_REQUIRED', 'error': 'x'}),
          'Could not get your location. Turn on GPS and try again at the pickup.');
    });

    SwipeToConfirm arriveSwipe(WidgetTester tester) => tester.widget<SwipeToConfirm>(find.byKey(const Key('arrive-swipe')));

    testWidgets('no location yet: the swipe is off and says why', (tester) async {
      await shell.openScreen(tester, onRide: _rideFor());
      expect(arriveSwipe(tester).enabled, isFalse);
      expect(find.text('Getting your location… Reach within 100 m of pickup'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('240 m away: off, "· 240 m away"; at 60 m: on, and the swipe sends where the phone is', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, onRide: _rideFor(), log: log,
          override: (req) async => req.url.path.endsWith('/arrived')
              ? http.Response('{"success":true,"waitingSec":0}', 200) : null);
      _feedFix(tester, _north(_pickup, 240));
      await tester.pump();
      expect(arriveSwipe(tester).enabled, isFalse);
      expect(find.text('Reach within 100 m of pickup · 240 m away'), findsOneWidget);
      // A swipe while it is off does nothing.
      await shell.act(() async {
        await shell.swipe(tester, 'Swipe when you have arrived');
        await _pumpFor(tester, 500);
      });
      expect(shell.posts(log, '/arrived'), isEmpty);

      final near = _north(_pickup, 60);
      _feedFix(tester, near);
      await tester.pump();
      expect(arriveSwipe(tester).enabled, isTrue);
      expect(find.byKey(const Key('arrive-gate-hint')), findsNothing);
      await shell.act(() async {
        await shell.swipe(tester, 'Swipe when you have arrived');
        await _pumpFor(tester, 1000);
      });
      final sent = shell.posts(log, '/rides/ride-1/arrived').single.body;
      expect(sent['lat'], closeTo(near.latitude, 1e-9));
      expect(sent['lng'], closeTo(near.longitude, 1e-9));
      expect(find.text('Enter OTP to start ride'), findsOneWidget);
      await shell.teardown(tester);
    });

    testWidgets('the server\'s TOO_FAR_FROM_PICKUP is shown in metres', (tester) async {
      await shell.openScreen(tester, onRide: _rideFor(),
          override: (req) async => req.url.path.endsWith('/arrived')
              ? http.Response(jsonEncode({'error': 'x', 'code': 'TOO_FAR_FROM_PICKUP', 'distanceM': 130, 'distanceKm': 0.13}), 409)
              : null);
      _feedFix(tester, _north(_pickup, 90));
      await tester.pump();
      await shell.act(() async {
        await shell.swipe(tester, 'Swipe when you have arrived');
        await _pumpFor(tester, 1000);
      });
      expect(find.text('You are 130 m from the pickup. Reach within 100 m to mark arrived.'), findsOneWidget);
      expect(find.byKey(const Key('arrive-swipe')), findsOneWidget, reason: 'still on the arrive step');
      await shell.teardown(tester);
    });
  });

  // ── Language + wording ─────────────────────────────────────────────────────
  group('Hindi and "ride" wording', () {
    test('no hiCore key is given different Hindi; hiStrings carries every ride string', () {
      for (final e in hiRide.entries) {
        if (hiCore.containsKey(e.key)) expect(e.value, hiCore[e.key], reason: e.key);
        expect(hiStrings.containsKey(e.key), isTrue, reason: e.key);
      }
    });

    test('placeholders survive translation', () {
      final re = RegExp(r'\{\w+\}');
      for (final e in hiRide.entries) {
        final a = re.allMatches(e.key).map((m) => m[0]).toList()..sort();
        final b = re.allMatches(e.value).map((m) => m[0]).toList()..sort();
        expect(b, a, reason: e.key);
      }
    });

    testWidgets('in Hindi the request card and the OTP dialog are Hindi', (tester) async {
      L10n.debugSet('hi');
      expect(youGetText(118), 'आपको मिलेंगे ≈ ₹118');
      expect(arriveGateHint(243), 'पिकअप के 100 मीटर अंदर पहुँचें · अभी 240 मीटर दूर');
      expect(riderRatingQuestion(1).tr, 'क्या गड़बड़ हुई?');
      expect(paymentModeLabel('cash').tr, 'कैश — राइडर से लें');
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(
        body: TextButton(onPressed: () => OtpDialog.show(context, title: 'Enter Ride OTP'.tr,
            label: 'Ask the rider for their 4-digit OTP'.tr, action: 'Start'.tr), child: const Text('open')),
      ))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('राइड OTP डालें'), findsOneWidget);
      expect(find.text('रद्द करें'), findsOneWidget, reason: "hiCore's Cancel");
    });

    test('no user-visible "trip" in the ride feature', () {
      final lit = RegExp(r"'(?:[^'\\\n]|\\.)*'" '|' r'"(?:[^"\\\n]|\\.)*"');
      final bad = <String>[];
      for (final f in Directory('lib/features/ride').listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.dart')) continue;
        for (final (i, line) in f.readAsLinesSync().indexed) {
          final code = line.trimLeft();
          if (code.startsWith('//') || code.startsWith('///')) continue;
          for (final m in lit.allMatches(line)) {
            final s = m[0]!;
            if (s.contains('round_trip') || s.startsWith("'trip-") || s.contains('import')) continue;
            if (RegExp(r'\b[Tt]rips?\b|\bTRIPS?\b').hasMatch(s)) bad.add('${f.path}:${i + 1} $s');
          }
        }
      }
      expect(bad, isEmpty);
    });
  });
}
