import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/hi_ride.dart';
import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/l10n/strings_hi.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/rating_screen.dart';
import 'package:customer_app/screens/ride_chat_screen.dart';
import 'package:customer_app/screens/ride_history_screen.dart';
import 'package:customer_app/screens/trip_detail_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/vehicle_marker.dart';
import 'package:customer_app/widgets/cancel_reasons_sheet.dart';
import 'package:customer_app/widgets/finding_driver_view.dart';
import 'package:customer_app/widgets/no_driver_found.dart';
import 'package:customer_app/widgets/ride_cancelled_dialog.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Hindi and dark mode on the booking / live ride / trips / service screens.
//
//  * every `'…'.tr` / `'…'.trf(` key in these files has a Hindi entry (a
//    missing one would silently show English), and no key is interpolated;
//  * the values the code translates only when it shows them (statuses,
//    reasons, option lists) have entries too;
//  * the screens show Hindi and fit a 320 px phone in Hindi;
//  * on the dark theme they paint no white surfaces and no dark text.
// ─────────────────────────────────────────────────────────────────────────────

/// The files this pass made bilingual.
const kRideFiles = [
  'lib/screens/active_ride_screen.dart',
  'lib/screens/trip_detail_screen.dart',
  'lib/screens/ride_history_screen.dart',
  'lib/screens/outstation_screen.dart',
  'lib/screens/parcel_booking_screen.dart',
  'lib/screens/parcel_bill_screen.dart',
  'lib/screens/hire_driver_screen.dart',
  'lib/screens/hire_driver_booking_details_screen.dart',
  'lib/screens/inquiry_screen.dart',
  'lib/screens/rating_screen.dart',
  'lib/screens/ride_chat_screen.dart',
  'lib/screens/emergency_actions_screen.dart',
  'lib/screens/split_requests_screen.dart',
  'lib/widgets/ride_service_panels.dart',
  'lib/widgets/hire_extras.dart',
  'lib/widgets/cancel_reasons_sheet.dart',
  'lib/widgets/finding_driver_view.dart',
  'lib/widgets/no_driver_found.dart',
  'lib/widgets/driver_waiting_timer.dart',
  'lib/widgets/booking_for.dart',
  'lib/widgets/ride_preferences.dart',
  'lib/widgets/rental_stops_panel.dart',
  'lib/widgets/sos_button.dart',
  'lib/widgets/payment_coupon_bar.dart',
  'lib/widgets/ride_ui/service_form.dart',
  'lib/widgets/ride_ui/ride_actions.dart',
  'lib/widgets/ride_ui/vehicle_option_row.dart',
  'lib/widgets/ride_ui/route_summary.dart',
  'lib/widgets/ride_ui/ride_sheet.dart',
  'lib/widgets/ride_ui/driver_card.dart',
  'lib/widgets/ride_ui/driver_details_sheet.dart',
  'lib/widgets/ride_ui/chat_ui.dart',
  'lib/widgets/ride_cancelled_dialog.dart',
];

/// English values the code keeps (they go to the server or drive logic) and
/// translates only when it shows them — `reason.tr`, `status.tr` — so the
/// source scan below cannot see them.
const kShownWithTr = [
  // Cancel reasons (live ride), sent to the server in English.
  'Taking too long', 'Booked by mistake', 'Plan changed', 'Found another ride', 'Other',
  'Driver is too far', 'Driver asked me to cancel', 'Wrong pickup location',
  // Live ride phase headings from the server.
  'Cancelled', 'Completed', 'Payment due', 'Finding a driver', 'Driver on the way', 'Driver has arrived',
  'Waiting', 'Extra time', 'Rental in progress', 'Overtime', 'Driver on duty', 'Returning to sender',
  'Out for delivery', 'Collecting parcel', 'On trip', 'Looking for nearby drivers', 'Trip in progress',
  // Dates.
  'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun',
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  // Report-driver options, rating words, chat quick replies.
  "I can't reach my driver", "Driver isn't coming to the pickup", 'Something else',
  'Terrible', 'Bad', 'Okay', 'Good', 'Excellent',
  "I'm at the pickup point", 'Please wait 2 minutes', 'Where are you?', 'Coming in a moment',
  'Please call me', 'Okay, thank you', 'Driver',
  // Intercity / parcel options.
  'One Way', 'Round Trip', 'All', 'Mini', 'Sedan', 'SUV', 'Quick', 'Comfortable', 'Spacious',
  'Quick rides', 'Affordable', 'Luxury sedan', 'Economical',
  'Base fare', 'Empty return charge', 'Night halt', 'Driver allowance', 'Tolls', 'GST', 'Other charges', 'Adjustment',
  'Documents', 'Electronics', 'Clothing', 'Food', 'Fragile', 'Delivery',
  'ACCEPTED', 'ARRIVED', 'ONGOING', 'SEARCHING', 'PENDING', 'CANCELLED', 'COMPLETED', 'COLLECTED', 'IN_TRANSIT',
  'Small', 'Medium', 'Large',
  // Service tiles, inquiry purposes and events, toll report reasons, gears.
  'Bike ride', 'Auto ride', 'Cab ride', 'Rentals', 'Outstation', 'Parcel', 'Hire driver', 'Mini Ride', 'Prime Ride',
  'Any inquiry', 'Family tour package', 'Marriage,Event cabs', 'Airport pick up drop', 'Luxury car',
  'Tempo travels, luxury bus', 'Hotels room booking', 'Corporate work car', 'Monthly cars booking',
  'Personal', 'Business', 'Wedding', 'Sightseeing',
  'No toll was paid here', 'The amount is wrong', 'Manual', 'Automatic',
  // Trips list: filter chips, statuses, receipt totals, payment modes.
  'Rides', 'Parcels', 'Intercity', 'Ongoing', 'Accepted', 'Arrived', 'Searching', 'Pending', 'Scheduled', 'Started',
  'Cancellation fee', 'Total Paid', 'Amount due', 'Estimated fare', 'Total', 'CASH', 'WALLET', 'ONLINE', 'Paid',
  // Driver card: vehicle types and the PIN chip.
  'Cab', 'Bike', 'Auto', 'PIN',
  // Server reasons / messages shown as they are.
  'No driver found', kNoDriverMessage,
  // Report-driver option details.
  'Driver late or not moving? We cancel for free.', 'Our team will check on your ride.', 'Tell us what happened.',
  // Why a driver cancelled (their app's reasons), in the cancel popup.
  ...kDriverCancelReasons,
];

/// The `.tr` keys in a Dart source file: string literals directly followed
/// by `.tr` or `.trf(`, with comments skipped and interpolation followed (a
/// key inside `${…}` counts). [interpolated] collects `'…$x…'.tr` mistakes.
class _TrScanner {
  _TrScanner(this.src);
  final String src;
  final keys = <String>[];
  final interpolated = <String>[];
  static const _esc = {'n': '\n', 't': '\t', 'r': '\r'};
  static final _ident = RegExp(r'[A-Za-z0-9_$]');
  static final _trCall = RegExp(r'^\s*\.(trf|tr)(?![A-Za-z0-9_])');

  List<String> scan() {
    _code(0);
    return keys;
  }

  bool _isTr(int at) => _trCall.hasMatch(src.substring(at, math.min(at + 12, src.length)));

  /// Code from [i]; with [inner], up to the `}` that closes an interpolation.
  int _code(int i, {bool inner = false}) {
    var depth = 0;
    while (i < src.length) {
      if (src.startsWith('//', i)) {
        final j = src.indexOf('\n', i);
        if (j < 0) return src.length;
        i = j;
        continue;
      }
      if (src.startsWith('/*', i)) {
        final j = src.indexOf('*/', i + 2);
        i = j < 0 ? src.length : j + 2;
        continue;
      }
      final c = src[i];
      final raw = c == 'r' && i + 1 < src.length && (src[i + 1] == "'" || src[i + 1] == '"') &&
          !(i > 0 && _ident.hasMatch(src[i - 1]));
      if (c == "'" || c == '"' || raw) {
        final start = i;
        final (end, value) = _string(i);
        if (_isTr(end)) {
          if (value != null) {
            keys.add(value);
          } else {
            interpolated.add(src.substring(start, end));
          }
        }
        i = end;
        continue;
      }
      if (c == '{') depth++;
      if (c == '}') {
        if (inner && depth == 0) return i + 1;
        depth--;
      }
      i++;
    }
    return i;
  }

  /// A string literal at [i]: (index after it, its value or null when it
  /// interpolates).
  (int, String?) _string(int i) {
    var raw = false;
    if (src[i] == 'r') {
      raw = true;
      i++;
    }
    final q = src[i];
    final triple = src.startsWith(q * 3, i);
    final delim = triple ? q * 3 : q;
    i += delim.length;
    final b = StringBuffer();
    var interp = false;
    while (i < src.length) {
      if (src.startsWith(delim, i)) return (i + delim.length, interp ? null : b.toString());
      final c = src[i];
      if (!raw && c == r'\') {
        final nx = src[i + 1];
        b.write(_esc[nx] ?? nx);
        i += 2;
        continue;
      }
      if (!raw && c == r'$') {
        interp = true;
        if (src[i + 1] == '{') {
          i = _code(i + 2, inner: true);
        } else {
          i++;
        }
        continue;
      }
      if (!triple && c == '\n') return (i, null);
      b.write(c);
      i++;
    }
    return (i, null);
  }
}

/// [en] in Hindi, checked to be translated (Hindi mode must be on).
String hi(String en) {
  final t = en.tr;
  expect(t, isNot(en), reason: 'no Hindi for "$en"');
  return t;
}

Set<String> _placeholders(String s) => RegExp(r'\{(\w+)\}').allMatches(s).map((m) => m.group(1)!).toSet();

// ── Pump helpers ──

Widget _app(Widget child, {bool dark = false}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: child,
      ),
    );

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Runs [body] with overflow errors collected instead of thrown.
Future<List<String>> _overflows(Future<void> Function() body) async {
  final found = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (d) {
    final t = d.exceptionAsString();
    if (t.contains('overflowed')) {
      found.add(t.split('\n').first);
      return;
    }
    previous?.call(d);
  };
  try {
    await body();
  } finally {
    FlutterError.onError = previous;
  }
  return found;
}

Future<void> _settle(WidgetTester tester, {int frames = 6}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

const _white = Color(0xFFFFFFFF);

bool _isWhite(Color? c) => c != null && c.toARGB32() == _white.toARGB32();

/// Surfaces painted pure white under [root]: Containers, decorations,
/// Materials, Cards, ColoredBoxes and the Scaffold background.
List<String> _whiteSurfaces(WidgetTester tester, Finder root) {
  final hits = <String>[];
  for (final e in find.descendant(of: root, matching: find.byWidgetPredicate((_) => true)).evaluate()) {
    final w = e.widget;
    Color? c;
    if (w is Container) {
      c = w.color ?? (w.decoration is BoxDecoration ? (w.decoration as BoxDecoration).color : null);
    } else if (w is DecoratedBox && w.decoration is BoxDecoration) {
      c = (w.decoration as BoxDecoration).color;
    } else if (w is Material) {
      c = w.color;
    } else if (w is Card) {
      c = w.color;
    } else if (w is ColoredBox) {
      c = w.color;
    } else if (w is Scaffold) {
      c = w.backgroundColor;
    }
    if (_isWhite(c)) hits.add('${w.runtimeType} ${w.key ?? ''}');
  }
  return hits;
}

/// Text drawn in a dark colour (hard to read on the navy dark theme).
List<String> _darkTexts(WidgetTester tester, Finder root) {
  final hits = <String>[];
  for (final e in find.descendant(of: root, matching: find.byType(RichText)).evaluate()) {
    final rt = e.widget as RichText;
    void visit(InlineSpan span, Color? inherited) {
      final color = span.style?.color ?? inherited;
      if (span is TextSpan) {
        final text = span.text ?? '';
        if (text.trim().isNotEmpty && color != null && color.a > 0.5 && color.computeLuminance() < 0.12) {
          hits.add('"$text" $color');
        }
        for (final child in span.children ?? const <InlineSpan>[]) {
          visit(child, color);
        }
      }
    }
    visit(rt.text, null);
  }
  return hits;
}

// ── Fixtures ──

const _paidTaxi = {
  'id': 'r-1', 'service': 'taxi', 'status': 'Completed', 'paymentStatus': 'paid', 'paymentMode': 'wallet',
  'from': 'Paota Circle, Jodhpur', 'to': 'Station Road, Jodhpur', 'baseFare': 200, 'tip': 0, 'total': 215,
  'waitingChargeTotal': 15, 'couponCode': 'GORA50', 'couponDiscount': 50,
  'stops': ['Sardarpura'], 'driver': 'Ramesh Kumar', 'rating': 0.0, 'vehicle': 'Cab',
  'date': '20/10/2026, 10:00',
};

const _outstation = {
  'id': 'r-5', 'service': 'outstation', 'status': 'Completed', 'paymentStatus': 'pending', 'paymentMode': 'cash',
  'from': 'Jodhpur', 'to': 'Jaipur', 'baseFare': 4200, 'total': 4200, 'amountDue': 4200,
  'tripType': 'one_way', 'numPassengers': 3, 'distance': 336.0, 'tollCharge': 240,
  'nightHaltCharge': 300, 'emptyReturnCharge': 900, 'driver': 'Suresh', 'rating': 4.0,
  'date': '21/10/2026, 06:30',
};

const _cancelledHire = {
  'id': 'r-3', 'service': 'hire_driver', 'status': 'Cancelled', 'paymentStatus': 'pending',
  'from': 'Paota', 'to': '', 'baseFare': 600, 'total': 600, 'hireTotalHours': 8, 'hirePerHour': 75,
  'transmission': 'automatic', 'cancellationFee': 0, 'cancelledBy': 'rider', 'cancellationReason': 'Plan changed',
};

final _historyRides = [
  {
    '_id': 'h-1', 'service': 'taxi', 'status': 'completed', 'paymentStatus': 'paid', 'paymentMode': 'cash',
    'fare': 200, 'totalFare': 200, 'pickupAddress': 'Paota, Jodhpur', 'dropAddress': 'Station Rd, Jodhpur',
    'vehicleType': 'Cab', 'createdAt': '2026-10-20T10:00:00.000Z',
  },
  {
    '_id': 'h-2', 'service': 'delivery', 'status': 'cancelled', 'paymentStatus': 'pending',
    'fare': 90, 'totalFare': 90, 'pickupAddress': 'Sardarpura, Jodhpur', 'dropAddress': 'Ratanada, Jodhpur',
    'receiverName': 'Anita', 'createdAt': '2026-10-18T15:30:00.000Z', 'cancelledBy': 'rider',
  },
  {
    '_id': 'h-3', 'service': 'outstation', 'status': 'ongoing', 'paymentStatus': 'pending',
    'fare': 4200, 'totalFare': 4200, 'pickupAddress': 'Jodhpur', 'dropAddress': 'Jaipur',
    'tripType': 'round_trip', 'createdAt': '2026-10-17T05:00:00.000Z',
  },
];

MockClient _api() => MockClient((req) async {
      final p = req.url.path;
      if (p.endsWith('/rides/user')) return http.Response(jsonEncode({'rides': _historyRides, 'hasMore': false}), 200);
      if (p.endsWith('/rides/nearby-drivers')) return http.Response(jsonEncode({'drivers': []}), 200);
      if (p.endsWith('/messages')) {
        return http.Response(jsonEncode({'messages': [
          {'sender': 'driver', 'text': 'Reaching in 2 minutes', 'createdAt': '2026-10-20T10:00:00.000Z'},
          {'sender': 'user', 'text': 'OK', 'createdAt': '2026-10-20T10:01:00.000Z'},
        ]}), 200);
      }
      return http.Response('{}', 200);
    });

/// A page with a button that opens the cancel sheet; [onResult] gets its answer.
Widget _cancelHost(void Function(String?) onResult, {num fee = 50}) => Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () async => onResult(await showCancelReasonsSheet(context,
                reasons: const ['Taking too long', 'Plan changed', 'Found another ride', 'Other'], cancelFee: fee)),
            child: const Text('open'),
          ),
        ),
      ),
    );

Widget _finding() => FindingDriverView(
      pickupLat: 26.29, pickupLng: 73.02, dropLat: 26.28, dropLng: 73.03,
      pickupAddress: 'Paota Circle, Jodhpur', dropAddress: 'Station Road, Jodhpur',
      fareText: '₹245', serviceLabel: 'Cab', serviceIcon: Icons.local_taxi, etaMin: 4,
      vehicleType: 'Cab', onCancel: () {},
    );

void main() {
  // ── Every key has Hindi ──
  group('translations', () {
    final have = {...hiCore, ...hiRide};

    test('every .tr / .trf key in the ride files has a Hindi entry', () {
      final missing = <String>[];
      final interpolated = <String>[];
      var count = 0;
      for (final path in kRideFiles) {
        final scanner = _TrScanner(File(path).readAsStringSync());
        final keys = scanner.scan();
        count += keys.length;
        for (final k in keys) {
          if (!have.containsKey(k)) missing.add('$path: $k');
        }
        interpolated.addAll(scanner.interpolated.map((s) => '$path: $s'));
      }
      expect(count, greaterThan(500), reason: 'the scan found the keys');
      expect(missing, isEmpty, reason: 'English would show in Hindi mode');
      expect(interpolated, isEmpty, reason: r"use '{name}'.trf({...}), not '$name'.tr");
    });

    test('the scanner reads the forms the code uses', () {
      final s = _TrScanner(r'''
        Text('Plain'.tr); Text("Don't cancel".tr); 'Fee {n}'.trf({'n': 1});
        '${'Coupon'.tr}$code'; // 'Commented'.tr
        x.trim(); 'Not a key'.trim(); '$bad'.tr; 'Two\nlines'.tr;
      ''');
      expect(s.scan(), ['Plain', "Don't cancel", 'Fee {n}', 'Coupon', 'Two\nlines']);
      expect(s.interpolated, [r"'$bad'"]);
    });

    test('values shown with .tr have Hindi too', () {
      expect([for (final k in kShownWithTr) if (!have.containsKey(k)) k], isEmpty);
    });

    test('Hindi keeps every placeholder and is never empty', () {
      final bad = <String>[];
      hiRide.forEach((en, hi) {
        if (hi.trim().isEmpty || !_placeholders(en).containsAll(_placeholders(hi)) ||
            !_placeholders(hi).containsAll(_placeholders(en))) {
          bad.add(en);
        }
      });
      expect(bad, isEmpty);
    });

    test('hiRide is part of the app strings', () {
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      expect('Cancel Ride'.tr, hiRide['Cancel Ride']);
      expect('Cancel Ride'.tr, isNot('Cancel Ride'));
      expect('Stop {n}: {a}'.trf({'n': 2, 'a': 'Paota'}), 'स्टॉप 2: Paota');
    });
  });

  // ── Hindi screens at 320 px ──
  //
  // Expected text is read through the app's own lookup (another area's map
  // may word a shared string its own way); [hi] also checks it is not English.
  group('Hindi', () {
    setUp(() {
      L10n.debugSet('hi');
      SharedPreferences.setMockInitialValues({'user_token': 'rider-token'});
    });
    tearDown(() => L10n.debugSet('en'));

    testWidgets('trip details: Hindi labels, fits 320 px', (tester) async {
      _size(tester, const Size(320, 1800));
      final overflows = await _overflows(() async {
        await tester.pumpWidget(_app(const TripDetailScreen(ride: _paidTaxi)));
        await tester.pump();
      });
      expect(overflows, isEmpty);
      expect(find.text(hi('Trip Details')), findsOneWidget);
      expect(find.text(hi('Fare Breakdown')), findsOneWidget);
      expect(find.text(hi('Waiting charge')), findsOneWidget);
      expect(find.text('${hi('Coupon')} (GORA50)'), findsOneWidget);
      expect(find.text(hi('Total Paid')), findsOneWidget);
      expect(find.text('Payment: {line}'.trf({'line': '${hi('WALLET')} · ${hi('Paid')}'})), findsOneWidget);
      expect(find.text('स्टॉप 1'), findsOneWidget);
      expect(find.text(hi('Help with this trip')), findsOneWidget);
      // Addresses and names stay as they are.
      expect(find.text('Sardarpura'), findsOneWidget);
      expect(find.text('Ramesh Kumar'), findsOneWidget);
      expect(find.text('Fare Breakdown'), findsNothing);
    });

    testWidgets('intercity trip details: the long labels fit 320 px', (tester) async {
      _size(tester, const Size(320, 1800));
      final overflows = await _overflows(() async {
        await tester.pumpWidget(_app(const TripDetailScreen(ride: _outstation)));
        await tester.pump();
      });
      expect(overflows, isEmpty);
      expect(find.text(hi('OUTSTATION · One Way')), findsOneWidget);
      expect(find.text(hi('Tolls (paid to driver)')), findsOneWidget);
      expect(find.text(hi('Amount due')), findsOneWidget);
      expect(find.text('336 किमी'), findsOneWidget);
    });

    testWidgets('cancelled trip: who cancelled and a known reason in Hindi', (tester) async {
      _size(tester, const Size(320, 1600));
      final overflows = await _overflows(() async {
        await tester.pumpWidget(_app(const TripDetailScreen(ride: _cancelledHire)));
        await tester.pump();
      });
      expect(overflows, isEmpty);
      expect(find.text('${hi('Cancelled by you')} · ${hi('Plan changed')}'), findsOneWidget);
      expect(find.text(hi('Automatic')), findsOneWidget); // the gear row
    });

    testWidgets('cancel sheet: Hindi text, but the English reason goes back', (tester) async {
      _size(tester, const Size(320, 640));
      String? result = 'unset';
      final overflows = await _overflows(() async {
        await tester.pumpWidget(_app(_cancelHost((r) => result = r)));
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
      });
      expect(overflows, isEmpty);
      expect(find.text(hi('Cancel Ride')), findsOneWidget);
      expect(find.text(hi('Please select a reason for cancellation')), findsOneWidget);
      expect(find.text('रद्द करने पर ₹50 शुल्क लगेगा — आपके ड्राइवर रास्ते में हैं।'), findsOneWidget);
      expect(find.text('Plan changed'), findsNothing);
      await tester.tap(find.text(hi('Plan changed')));
      await tester.pump();
      await tester.tap(find.text(hi('Confirm Cancellation')));
      await tester.pumpAndSettle();
      expect(result, 'Plan changed');
    });

    testWidgets('no driver found: Hindi dialog', (tester) async {
      _size(tester, const Size(320, 640));
      NoDriverChoice? choice;
      await tester.pumpWidget(_app(Builder(builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () async => choice = await showNoDriverFoundDialog(context, canTryAgain: true),
              child: const Text('open'),
            ),
          ))));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(hi('No driver found')), findsOneWidget);
      expect(find.text(hi(kNoDriverMessage)), findsOneWidget);
      await tester.tap(find.text(hi('Try again')));
      await tester.pumpAndSettle();
      expect(choice, NoDriverChoice.tryAgain);
    });

    testWidgets('finding a driver: Hindi, fits 320 px', (tester) async {
      _size(tester, const Size(320, 568));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('flutter.baseflow.com/geolocator'),
        (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
      );
      await tester.runAsync(() => VehicleMarkers.descriptorFor('Cab'));
      final overflows = await _overflows(() => http.runWithClient(() async {
            await tester.pumpWidget(_app(_finding()));
            await _settle(tester);
          }, _api));
      expect(overflows, isEmpty);
      expect(find.text(hi('Looking for nearby drivers')), findsOneWidget);
      expect(find.text(hi('Estimated fare')), findsOneWidget);
      expect(find.text(hi('Cancel Ride')), findsOneWidget);
      expect(find.text(hi('Cab')), findsWidgets); // the service chip
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('your trips: Hindi title, statuses and actions, fits 320 px', (tester) async {
      _size(tester, const Size(320, 900));
      final overflows = await _overflows(() => http.runWithClient(() async {
            await tester.pumpWidget(_app(const RideHistoryScreen()));
            await _settle(tester);
          }, _api));
      expect(overflows, isEmpty);
      expect(find.text(hi('Your trips')), findsOneWidget);
      expect(find.text(hi('Completed')), findsWidgets); // the chip (+ the summary)
      expect(find.text(hi('Cancelled')), findsOneWidget); // the chip
      expect(find.text(hi('Ongoing')), findsOneWidget);
      expect(find.text('Parcel to {name}'.trf({'name': 'Anita'})), findsOneWidget);
      expect(find.text(hi('Invoice')), findsWidgets);
      expect(find.text('Your trips'), findsNothing);
    });
  });

  // ── Dark theme ──
  group('dark theme', () {
    setUp(() => SharedPreferences.setMockInitialValues({'user_token': 'rider-token'}));

    Future<void> check(WidgetTester tester, {Finder? root}) async {
      final r = root ?? find.byType(MaterialApp);
      expect(_whiteSurfaces(tester, r), isEmpty, reason: 'white surfaces on the dark theme');
      expect(_darkTexts(tester, r), isEmpty, reason: 'dark text on the dark theme');
    }

    testWidgets('trip details', (tester) async {
      _size(tester, const Size(360, 1800));
      await tester.pumpWidget(_app(const TripDetailScreen(ride: _paidTaxi), dark: true));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await check(tester);
    });

    testWidgets('intercity and cancelled trip details', (tester) async {
      _size(tester, const Size(360, 1800));
      await tester.pumpWidget(_app(const TripDetailScreen(ride: _outstation), dark: true));
      await tester.pump();
      await check(tester);
      await tester.pumpWidget(_app(const TripDetailScreen(ride: _cancelledHire), dark: true));
      await tester.pump();
      await check(tester);
    });

    testWidgets('your trips', (tester) async {
      _size(tester, const Size(360, 900));
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const RideHistoryScreen(), dark: true));
        await _settle(tester);
      }, _api);
      expect(find.byKey(const ValueKey('trip-h-1')), findsOneWidget);
      await check(tester);
    });

    testWidgets('cancel sheet', (tester) async {
      _size(tester, const Size(360, 700));
      await tester.pumpWidget(_app(_cancelHost((_) {}), dark: true));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await check(tester, root: find.byType(CancelReasonsSheet));
    });

    testWidgets('ride chat', (tester) async {
      _size(tester, const Size(360, 700));
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const RideChatScreen(rideId: 'r-1', otherName: 'Ramesh'), dark: true));
        await _settle(tester);
      }, _api);
      expect(find.text('Reaching in 2 minutes'), findsOneWidget);
      await check(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('rating', (tester) async {
      _size(tester, const Size(360, 800));
      await tester.pumpWidget(_app(const RatingScreen(driverName: 'Ramesh', vehicleName: 'Cab', rideId: 'r-1'), dark: true));
      await _settle(tester, frames: 3);
      expect(tester.takeException(), isNull);
      await check(tester);
    });
  });
}
