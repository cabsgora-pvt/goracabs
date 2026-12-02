import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/features/ride/logic/parcel_contacts.dart';
import 'package:gora_driver/features/ride/logic/parcel_size.dart';
import 'package:gora_driver/features/ride/pages/delivery_progress_page.dart';
import 'package:gora_driver/features/ride/pages/incoming_requests_page.dart';
import 'package:gora_driver/features/ride/widgets/nav_map.dart';
import 'package:gora_driver/features/ride/widgets/otp_dialog.dart';
import 'package:gora_driver/features/ride/widgets/ride_shell.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/models/models.dart';

import 'ride_shell_test.dart' as shell;

// ─────────────────────────────────────────────────────────────────────────────
// A parcel booked with no receiver (the rider app stopped asking, Rapido-style).
//
// The delivery screen showed "Receiver" with no call button all the way to
// the drop, a "Name —" line, and asked the driver for "the receiver's OTP".
// Without a receiver, the sender — the rider who booked, who has the drop OTP
// — is the one shown and called. A parcel that has a receiver is unchanged.
// ─────────────────────────────────────────────────────────────────────────────

const _sender = 'Venkataraman Subramanian Iyer';
const _rider = 'Chandrashekhar Balasubramanian';
const _riderPhone = '+91 98765 43210';
const _senderPhone = '+91 90000 11111';

/// A parcel as the new rider app books it: no receiver, no item type, a size
/// key and that size's kg.
RideRequestModel parcel({
  RideProgress progress = const RideProgress(),
  String senderName = _sender,
  String senderPhone = _senderPhone,
  String userName = _rider,
  String userPhone = _riderPhone,
  String receiverName = '',
  String receiverPhone = '',
  String packageSize = 'small',
}) => RideRequestModel(
  id: 'parcel-1',
  userName: userName,
  userPhone: userPhone,
  userRating: '4.9',
  userProfilePicUrl: '',
  pickupAddress: 'Shop 14, Ground Floor, Sardar Patel Complex, Near Municipal Market, Navrangpura, Ahmedabad',
  dropAddress: 'Block C, Tower 3, Flat 1802, Silver Oak Residency, Off S.G. Highway, Bodakdev, Ahmedabad',
  distance: '18.4 km',
  fare: '₹ 1,249',
  eta: '12 min',
  rideType: 'Bike',
  pickupLat: 23.0225, pickupLng: 72.5714,
  dropLat: 23.0732, dropLng: 72.6208,
  service: 'delivery',
  status: 'ongoing',
  senderName: senderName,
  senderPhone: senderPhone,
  receiverName: receiverName,
  receiverPhone: receiverPhone,
  weightKg: 5,
  packageSize: packageSize,
  distanceKm: 18.4, durationMin: 42, totalFareValue: 1249, baseFare: 1249,
  progress: progress,
);

const _inTransit = RideProgress(deliveryPhase: 'in_transit');

/// Every url the app hands to the phone.
final _launched = <String>[];

RideShell _shellOf(WidgetTester tester) => tester.widget<RideShell>(find.byType(RideShell));
String _legOf(WidgetTester tester) => tester.widget<NavMapPanel>(find.byType(NavMapPanel)).leg.label;

Future<void> _pumpFor(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Opens the folded ride details by their handle — in the app's language —
/// and scrolls them to the end; the overflows met on the way.
Future<List<String>> _openAndScrollDetails(WidgetTester tester) async {
  final overflows = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (d) {
    final t = d.exceptionAsString();
    if (t.contains('overflowed') || t.contains('RenderFlex')) {
      overflows.add(t.split('\n').first);
      return;
    }
    previous?.call(d);
  };
  try {
    final handle = find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Show ride details'.tr);
    expect(handle, findsWidgets, reason: 'the details handle');
    await tester.tap(handle.first);
    await tester.pump();
    final area = find.descendant(of: find.byType(RideShell), matching: find.byType(SingleChildScrollView));
    for (var i = 0; i < 3; i++) {
      await tester.drag(area.first, const Offset(0, -400), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 200));
    }
  } finally {
    FlutterError.onError = previous;
  }
  return overflows;
}

Future<void> _call(WidgetTester tester, String tooltip) async {
  await tester.tap(find.byTooltip(tooltip));
  await _pumpFor(tester, 300);
}

void main() {
  setUp(() {
    _launched.clear();
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'),
        (call) async => call.method == 'isLocationServiceEnabled' ? false : null);
    m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (call) async {
      final url = (call.arguments as Map?)?['url'];
      if (url != null) _launched.add(url.toString());
      return true;
    });
  });
  tearDown(() => L10n.debugSet('en'));

  // ══ The helpers ═══════════════════════════════════════════════════════════
  group('parcelHasReceiver', () {
    test('no receiver: both fields empty, or only blanks', () {
      expect(parcelHasReceiver(parcel()), isFalse);
      expect(parcelHasReceiver(parcel(receiverName: '   ', receiverPhone: ' \t')), isFalse);
    });
    test('a name or a phone is a receiver', () {
      expect(parcelHasReceiver(parcel(receiverName: 'Asha')), isTrue);
      expect(parcelHasReceiver(parcel(receiverPhone: '+91 90000 22222')), isTrue);
    });
  });

  group('parcelDropContact', () {
    test('no receiver: the sender by name, on the rider\'s own number, role Sender', () {
      final c = parcelDropContact(RideRequestModel.fromJson({
        'id': 'p', 'service': 'delivery', 'riderName': _rider, 'riderPhone': _riderPhone,
        'riderProfilePicUrl': 'https://cdn.example.com/u.jpg',
        'senderName': _sender, 'senderPhone': _senderPhone,
        // The new rider app sends none; an older server may send empty strings.
        'receiverName': '', 'receiverPhone': '',
      }));
      expect(c.name, _sender);
      expect(c.phone, _riderPhone);
      expect(c.role, 'Sender');
      expect(c.picUrl, 'https://cdn.example.com/u.jpg');
    });
    test('falls back: no sender name → the rider\'s; no rider phone → the sender\'s', () {
      final c = parcelDropContact(parcel(senderName: '  ', userPhone: ''));
      expect(c.name, _rider);
      expect(c.phone, _senderPhone);
      expect(c.role, 'Sender');
    });
    test('absent from the JSON altogether: still the sender', () {
      final c = parcelDropContact(RideRequestModel.fromJson({
        'id': 'p', 'service': 'delivery', 'riderName': _rider, 'riderPhone': _riderPhone,
        'senderName': _sender, 'senderPhone': _riderPhone,
      }));
      expect((c.name, c.phone, c.role), (_sender, _riderPhone, 'Sender'));
    });
    test('never a blank name', () {
      final c = parcelDropContact(parcel(senderName: '', userName: ' '));
      expect(c.name.trim(), isNotEmpty);
      expect(c.name, isNot('Receiver'));
    });
    test('with a receiver: the receiver, as before', () {
      final c = parcelDropContact(parcel(receiverName: 'Asha Patel', receiverPhone: '+91 90000 22222'));
      expect((c.name, c.phone, c.role), ('Asha Patel', '+91 90000 22222', 'Receiver'));
      // A receiver booked with a phone only kept its old stand-in name.
      final p = parcelDropContact(parcel(receiverPhone: '+91 90000 22222'));
      expect((p.name, p.phone, p.role), ('Receiver', '+91 90000 22222', 'Receiver'));
    });
  });

  group('parcelSenderContact', () {
    test('the typed sender, else the rider', () {
      final a = parcelSenderContact(parcel());
      expect((a.name, a.phone, a.role), (_sender, _senderPhone, 'Sender'));
      final b = parcelSenderContact(parcel(senderName: '', senderPhone: ''));
      expect((b.name, b.phone, b.role), (_rider, _riderPhone, 'Sender'));
    });
  });

  group('parcelSizeLabel', () {
    test('a size key or an old letter reads as a word, any case', () {
      expect(parcelSizeLabel('small'), 'Small');
      expect(parcelSizeLabel('S'), 'Small');
      expect(parcelSizeLabel('MEDIUM'), 'Medium');
      expect(parcelSizeLabel('m'), 'Medium');
      expect(parcelSizeLabel(' Large '), 'Large');
      expect(parcelSizeLabel('l'), 'Large');
    });
    test('anything else: as a name', () {
      expect(parcelSizeLabel('extra_large'), 'Extra large');
      expect(parcelSizeLabel('xl'), 'Xl');
      expect(parcelSizeLabel('Bulky'), 'Bulky');
      expect(parcelSizeLabel(''), '');
    });
    test('in Hindi', () {
      L10n.debugSet('hi');
      expect(parcelSizeLabel('small'), 'छोटा');
      expect(parcelSizeLabel('M'), 'मीडियम');
      expect(parcelSizeLabel('large'), 'बड़ा');
    });
  });

  // ══ The delivery screen ═══════════════════════════════════════════════════
  group('no receiver', () {
    testWidgets('on its way: the sender is shown and called — on the rider\'s number', (tester) async {
      final semantics = tester.ensureSemantics();
      await shell.openScreen(tester, page: DeliveryProgressPage(ride: parcel(progress: _inTransit)));

      final c = _shellOf(tester).contact;
      expect((c.name, c.role), (_sender, 'Sender'));
      expect(find.text(_sender), findsOneWidget, reason: 'the header names the sender');
      expect(find.byTooltip('Call sender'), findsOneWidget);
      expect(find.byTooltip('Call receiver'), findsNothing);
      expect(_legOf(tester), 'Drop');
      expect(find.text('PARCEL · TO DROP'), findsOneWidget);
      expect(find.text('TO DROP'), findsOneWidget, reason: 'the status strip');
      expect(find.text('Delivered — enter delivery OTP'), findsOneWidget);
      expect(find.text('Cannot deliver — return to sender'), findsOneWidget);

      await _call(tester, 'Call sender');
      expect(_launched, ['tel:+919876543210']);

      // The details: a Drop card with the sender to contact — no "Receiver",
      // no "—" name.
      await shell.scrollSheet(tester);
      expect(find.text('Drop'), findsWidgets);
      expect(find.text('Contact'), findsOneWidget);
      expect(find.text('$_sender (sender)'), findsOneWidget);
      expect(find.text('Small'), findsOneWidget, reason: 'the size key reads as a word');
      expect(find.text('5 kg'), findsOneWidget);
      expect(find.text('—'), findsNothing);
      expect(find.text('Receiver'), findsNothing);
      expect(find.textContaining(RegExp('receiver', caseSensitive: false)), findsNothing);
      semantics.dispose();
      await shell.teardown(tester);
    });

    testWidgets('arriving at the drop, and the OTP: no receiver mentioned', (tester) async {
      await shell.openScreen(tester, page: DeliveryProgressPage(ride: parcel(progress: _inTransit),
          initialProofPhoto: 'https://cdn.example.com/proof.jpg'));
      tester.widget<NavMapPanel>(find.byType(NavMapPanel)).onArrived!();
      await _pumpFor(tester, 400);
      expect(find.text('You have reached the drop — capture proof and enter the OTP'), findsOneWidget);

      await tester.tap(find.text('Delivered — enter delivery OTP'));
      await _pumpFor(tester, 600);
      expect(find.byType(OtpDialog), findsOneWidget);
      expect(find.text('Ask for the 4-digit delivery OTP — the sender has it'), findsOneWidget);
      expect(find.textContaining(RegExp('receiver', caseSensitive: false)), findsNothing);
      await shell.teardown(tester);
    });

    testWidgets('before pickup: the sender, as before', (tester) async {
      final semantics = tester.ensureSemantics();
      await shell.openScreen(tester, page: DeliveryProgressPage(ride: parcel()));
      final c = _shellOf(tester).contact;
      expect((c.name, c.phone, c.role), (_sender, _senderPhone, 'Sender'));
      expect(find.byTooltip('Call sender'), findsOneWidget);
      expect(_legOf(tester), 'Pickup');
      expect(find.text('PARCEL · TO SENDER'), findsOneWidget);
      expect(find.text('Swipe once parcel is collected'), findsOneWidget);
      await _call(tester, 'Call sender');
      expect(_launched, ['tel:+919000011111']);
      semantics.dispose();
      await shell.teardown(tester);
    });

    testWidgets('a parcel with a receiver still shows and calls the receiver', (tester) async {
      final semantics = tester.ensureSemantics();
      await shell.openScreen(tester, page: DeliveryProgressPage(
          ride: shell.ride(service: 'delivery', status: 'ongoing', progress: _inTransit),
          initialProofPhoto: 'https://cdn.example.com/proof.jpg'));
      final c = _shellOf(tester).contact;
      expect((c.name, c.phone, c.role), ('Lakshminarayanan Venkatasubramanian', '+91 90000 22222', 'Receiver'));
      expect(find.byTooltip('Call receiver'), findsOneWidget);
      expect(find.byTooltip('Call sender'), findsNothing);
      expect(_legOf(tester), 'Receiver');
      expect(find.text('PARCEL · TO RECEIVER'), findsOneWidget);
      expect(find.text('Delivered — enter receiver OTP'), findsOneWidget);
      expect(find.text('Receiver unavailable — return to sender'), findsOneWidget);
      await _call(tester, 'Call receiver');
      expect(_launched, ['tel:+919000022222']);

      await tester.tap(find.text('Delivered — enter receiver OTP'));
      await _pumpFor(tester, 600);
      expect(find.text('Ask the receiver for their 4-digit OTP'), findsOneWidget);
      semantics.dispose();
      await shell.teardown(tester);
    });

    testWidgets('a parcel with a receiver: its details card, as before', (tester) async {
      await shell.openScreen(tester, page: DeliveryProgressPage(
          ride: shell.ride(service: 'delivery', status: 'ongoing', progress: _inTransit)), scroll: true);
      expect(find.text('Receiver'), findsWidgets);
      expect(find.text('Lakshminarayanan Venkatasubramanian'), findsWidgets);
      expect(find.textContaining('(sender)'), findsNothing);
      await shell.teardown(tester);
    });
  });

  // ══ 320 px, English and Hindi ═════════════════════════════════════════════
  group('no receiver at 320 px', () {
    final states = <String, RideProgress>{
      'before pickup': const RideProgress(),
      'on its way': _inTransit,
      'delivered, unsettled': const RideProgress(deliveryPhase: 'delivered'),
    };
    states.forEach((name, progress) {
      testWidgets('$name: nothing overflows', (tester) async {
        final overflows = await shell.openScreen(tester, page: DeliveryProgressPage(ride: parcel(progress: progress)),
            size: shell.kSmall, scroll: true);
        expect(find.byType(RideShell), findsOneWidget);
        expect(overflows, isEmpty, reason: '$name overflowed: $overflows');
        await shell.teardown(tester);
      });
    });

    testWidgets('on its way, in Hindi: the new wording is Hindi, nothing overflows', (tester) async {
      L10n.debugSet('hi');
      final overflows = await shell.openScreen(tester, page: DeliveryProgressPage(ride: parcel(progress: _inTransit)),
          size: shell.kSmall);
      // shell.scrollSheet looks for the English handle; this one is in Hindi.
      overflows.addAll(await _openAndScrollDetails(tester));
      expect(overflows, isEmpty, reason: '$overflows');
      expect(find.text('पार्सल · ड्रॉप की ओर'), findsOneWidget);
      // The status strip (the map's "To {place}" says the same in Hindi).
      expect(find.text('ड्रॉप की ओर'), findsWidgets);
      expect(find.text('डिलीवर हो गया — डिलीवरी OTP डालें'), findsOneWidget);
      expect(find.text('डिलीवर नहीं हो सका — भेजने वाले को वापस करें'), findsOneWidget);
      expect(find.text('$_sender (भेजने वाला)'), findsOneWidget);
      expect(find.text('संपर्क'), findsOneWidget);
      expect(find.text('छोटा'), findsOneWidget);
      expect(find.text('Delivered — enter delivery OTP'), findsNothing);
      expect(find.text('PARCEL · TO DROP'), findsNothing);
      await shell.teardown(tester);
    });
  });

  // ══ The request card ══════════════════════════════════════════════════════
  group('request card', () {
    Future<void> show(WidgetTester tester, Map<String, dynamic> extra) async {
      tester.view.physicalSize = const Size(320, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final ride = {
        'id': 'p1', 'service': 'delivery', 'riderName': _rider, 'vehicleType': 'Bike',
        'pickupAddress': 'Law Garden, Ellisbridge, Ahmedabad', 'dropAddress': 'Prahlad Nagar, Ahmedabad',
        'pickupLat': 23.0266, 'pickupLng': 72.5609, 'dropLat': 23.0120, 'dropLng': 72.5108,
        'fare': 85, 'totalFare': 85, 'distance': 6.2, 'paymentMode': 'cash', 'status': 'pending',
        ...extra,
      };
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: IncomingRequestsPage()));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }, () => MockClient((req) async => http.Response(
          jsonEncode(req.url.path.endsWith('/rides/driver/pending') ? {'rides': [ride]} : {}), 200)));
      // The ringtone player has no plugin in a test; that is not what is checked.
      while (tester.takeException() != null) {}
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      while (tester.takeException() != null) {}
    }

    testWidgets('a size key shows as its name, not the raw key', (tester) async {
      await show(tester, {'senderName': _rider, 'senderPhone': _riderPhone, 'weightKg': 5, 'packageSize': 'small'});
      expect(find.text('Parcel · 5 kg · Size Small'), findsOneWidget);
      expect(find.textContaining('Size small'), findsNothing);
      await close(tester);
    });

    testWidgets('in Hindi', (tester) async {
      L10n.debugSet('hi');
      await show(tester, {'weightKg': 10, 'packageSize': 'medium'});
      expect(find.text('पार्सल · 10 kg · साइज़ मीडियम'), findsOneWidget);
      await close(tester);
    });
  });
}
