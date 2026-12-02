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

import 'package:customer_app/l10n/hi_account.dart';
import 'package:customer_app/l10n/hi_home.dart';
import 'package:customer_app/l10n/hi_ride.dart';
import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/l10n/strings_hi.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/home_screen.dart';
import 'package:customer_app/screens/invoice_screen.dart';
import 'package:customer_app/screens/rental_screen.dart';
import 'package:customer_app/screens/taxi_booking_screen.dart';
import 'package:customer_app/screens/wallet_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/duration_format.dart';
import 'package:customer_app/utils/fare_lines.dart';
import 'package:customer_app/utils/home_services.dart';
import 'package:customer_app/utils/invoice_pdf.dart';
import 'package:customer_app/utils/receipt.dart';
import 'package:customer_app/utils/tax_invoice.dart';
import 'package:customer_app/utils/vehicle_marker.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Hindi and dark mode for home, taxi booking, wallet, rental and the invoice.
//
// 1. Every `'…'.tr` / `'…'.trf(…)` literal in those files (and every English
//    label passed to `t(…)` / `localized(…)` for the receipt and invoice) has
//    a Hindi entry in the merged map, with the same {placeholders}; hiHome
//    never changes another map's wording (it is merged last).
// 2. In Hindi the screens show Hindi and nothing overflows at 320 px.
// 3. What goes to the server, to prefs and into the tax-invoice PDF stays
//    English: saved-place labels, vehicle types, placeholder addresses, every
//    PDF label.
// 4. On the dark theme the home sheet, the account tab and the wallet (and
//    its Add Money sheet) have no light fills.
// ─────────────────────────────────────────────────────────────────────────────

/// The files whose strings are in hiHome (or reused from hiCore / hiAccount /
/// hiRide).
const _files = [
  'lib/screens/home_screen.dart',
  'lib/screens/taxi_booking_screen.dart',
  'lib/screens/wallet_screen.dart',
  'lib/screens/rental_screen.dart',
  'lib/screens/invoice_screen.dart',
  'lib/widgets/popular_places.dart',
  'lib/widgets/home_ending.dart',
  'lib/widgets/payment_method_picker.dart',
  'lib/widgets/app_open_popup.dart',
  'lib/utils/home_services.dart',
  'lib/utils/tax_invoice.dart',
  'lib/utils/receipt.dart',
  'lib/utils/fare_lines.dart',
];

/// A small Dart lexer: every string literal directly followed by `.tr` or
/// `.trf(` — or passed first to `t(` / `localized(` (the receipt's and the
/// invoice's "app language or English" labels) — skipping comments and
/// walking into `${…}` interpolations. A literal that itself interpolates is
/// reported separately: its key would change with the data.
class _TrScan {
  final String s;
  final keys = <String>[];
  final interpolated = <String>[];
  _TrScan(this.s) {
    _code(0);
  }

  String? _at(int i) => i < s.length ? s[i] : null;
  static bool _ident(String c) => RegExp(r'[A-Za-z0-9_$]').hasMatch(c);
  static final _callBefore = RegExp(r'(?:\bt|\blocalized)\(\s*$');

  int _code(int i, {bool untilBrace = false}) {
    var depth = 0;
    while (i < s.length) {
      final c = s[i];
      if (c == '/' && _at(i + 1) == '/') {
        final n = s.indexOf('\n', i);
        i = n < 0 ? s.length : n;
        continue;
      }
      if (c == '/' && _at(i + 1) == '*') {
        final n = s.indexOf('*/', i + 2);
        i = n < 0 ? s.length : n + 2;
        continue;
      }
      if (c == "'" || c == '"') {
        i = _string(i, raw: false);
        continue;
      }
      if (c == 'r' && (_at(i + 1) == "'" || _at(i + 1) == '"') && (i == 0 || !_ident(s[i - 1]))) {
        i = _string(i + 1, raw: true);
        continue;
      }
      if (untilBrace) {
        if (c == '{') depth++;
        if (c == '}') {
          if (depth == 0) return i + 1;
          depth--;
        }
      }
      i++;
    }
    return i;
  }

  int _string(int i, {required bool raw}) {
    final start = i;
    final q = s[i];
    final delim = s.startsWith(q * 3, i) ? q * 3 : q;
    var j = i + delim.length;
    final buf = StringBuffer();
    var interp = false;
    while (j < s.length && !s.startsWith(delim, j)) {
      final ch = s[j];
      if (!raw && ch == r'\') {
        final n = s[j + 1];
        buf.write(switch (n) { 'n' => '\n', 't' => '\t', _ => n });
        j += 2;
        continue;
      }
      if (!raw && ch == r'$') {
        interp = true;
        if (_at(j + 1) == '{') {
          j = _code(j + 2, untilBrace: true);
        } else {
          j++;
          while (j < s.length && _ident(s[j]) && s[j] != r'$') {
            j++;
          }
        }
        continue;
      }
      buf.write(ch);
      j++;
    }
    j += delim.length;
    final translated = RegExp(r'\s*\.trf?\b').matchAsPrefix(s, j) != null ||
        _callBefore.hasMatch(s.substring(math.max(0, start - 16), start));
    if (translated) (interp ? interpolated : keys).add(buf.toString());
    return j;
  }
}

bool _sameSet(Set<String> a, Set<String> b) => a.length == b.length && a.containsAll(b);
Set<String> _placeholders(String s) => RegExp(r'\{(\w+)\}').allMatches(s).map((m) => m.group(1)!).toSet();
final _devanagari = RegExp('[ऀ-ॿ]');

/// The Hindi for [en] — failing when there is none, or it is not Hindi.
String _hi(String en) {
  final v = hiStrings[en];
  expect(v, isNotNull, reason: 'no Hindi for "$en"');
  expect(_devanagari.hasMatch(v!), isTrue, reason: 'not Hindi: "$en" → "$v"');
  return v;
}

/// [en] is on screen in Hindi, and not in English.
void _shows(String en, {Matcher count = findsWidgets}) {
  expect(find.text(_hi(en)), count, reason: en);
  expect(find.text(en), findsNothing, reason: 'English left: $en');
}

// ── Canned server ───────────────────────────────────────────────────────────

const _gps = (26.2389, 73.0243);
const _rideId = '66f0c0ffee0000000000abcd';

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

/// What /places/reverse answers ('' = no name for the point).
String _reverse = 'Ratanada, Jodhpur';
Map<String, dynamic> _invoiceRide = {};
final _requests = <http.Request>[];

Map<String, dynamic> _pkg(String vehicle, int hours, int km, int price) => {
      'vehicleTypeName': vehicle, 'hours': hours, 'km': km, 'basePrice': price, 'capacity': 4,
      'extraHourRate': 180, 'extraKmRate': 14, 'imageUrl': '',
    };

Map<String, dynamic> _fullRide({String status = 'completed', String paymentStatus = 'paid'}) => {
      '_id': _rideId,
      'status': status, 'service': 'taxi', 'vehicleType': 'Prime Sedan',
      'pickupAddress': 'Paota C Road, Jodhpur', 'dropAddress': 'Jodhpur Railway Station',
      'stops': [{'address': 'Sardarpura'}],
      'distance': 6.4, 'duration': 22, 'fare': 142, 'tip': 20, 'waitingChargeTotal': 10, 'totalFare': 172,
      'couponCode': 'SAVE40', 'couponDiscount': 40,
      'paymentMode': 'cash', 'paymentStatus': paymentStatus,
      if (status == 'cancelled') ...{'cancelledBy': 'rider', 'cancellationFee': 50, 'cancellationReason': 'Driver not moving'},
      'createdAt': '2026-10-14T12:35:00.000Z',
      'startedAt': '2026-10-14T12:40:00.000Z',
      'completedAt': '2026-10-14T13:02:00.000Z',
      'rider': {'id': 'u1', 'name': 'Priya Bhandari', 'phone': '9876500000'},
      'driver': {'name': 'Ramesh Choudhary', 'vehicleModel': 'Maruti Dzire', 'vehicleNumber': 'RJ19 TA 4521'},
    };

MockClient get _client => MockClient((req) async {
      _requests.add(req);
      final p = req.url.path;
      if (p.endsWith('/app-config')) {
        return _json({'config': {
          'banners': [
            {'title': 'Diwali Dhamaka', 'subtitle': '20% off', 'color': '#0A3CC8', 'isActive': true},
          ],
          'company': {'name': 'Gora Cabs & Travels Pvt Ltd', 'gstin': '08ABCDE1234F1Z5', 'address': 'Jodhpur', 'sac': '996412', 'gstPercent': 5},
        }});
      }
      if (p.endsWith('/banners/active')) return _json({'banners': []});
      if (p.endsWith('/rides/user')) {
        return _json({'rides': [
          {'_id': 'r1', 'status': 'completed', 'service': 'taxi', 'vehicleType': 'Bike',
            'pickupAddress': 'Somewhere, Jodhpur', 'dropAddress': 'Clock Tower, Sardar Market, Jodhpur',
            'dropLat': 26.2934, 'dropLng': 73.0240},
        ]});
      }
      if (p.endsWith('/rides/active')) return _json({'ride': null});
      if (p.endsWith('/places/popular')) {
        return _json({'places': [
          for (final (i, n) in ['Mehrangarh Fort', 'Jodhpur Junction', 'Umaid Bhawan Palace with a long name'].indexed)
            {'id': 'p$i', 'name': n, 'category': 'Tourist place', 'type': 'tourist_attraction', 'address': 'Jodhpur',
              'lat': 26.29 + i * 0.01, 'lng': 73.01, 'rating': 4.6, 'distanceKm': 3.2, 'photoUrl': null},
        ]});
      }
      if (p.endsWith('/places/reverse')) return _json({'address': _reverse});
      if (p.endsWith('/fare/estimate')) {
        return _json({'available': true, 'distance': 4.1, 'duration': 12, 'vehicles': [
          {'name': 'Bike', 'fare': 60, 'etaMin': 3, 'capacity': 1, 'quoteToken': 'q1'},
          {'name': 'Auto', 'fare': 90, 'etaMin': 5, 'capacity': 3, 'quoteToken': 'q2'},
          {'name': 'Cab', 'fare': 140, 'capacity': 4, 'quoteToken': 'q3'},
          {'name': 'Prime Sedan Executive Long Name', 'fare': 210, 'etaMin': 9, 'capacity': 4, 'quoteToken': 'q4'},
        ]});
      }
      if (p.endsWith('/places/autocomplete')) {
        return _json({'predictions': [
          {'placeId': 'fort', 'description': 'Mehrangarh Fort, Jodhpur', 'mainText': 'Mehrangarh Fort', 'secondaryText': 'Jodhpur'},
        ]});
      }
      if (p.endsWith('/places/details')) return _json({'lat': 26.2978, 'lng': 73.0185, 'address': 'Mehrangarh Fort, Jodhpur'});
      // Refused, so the test reads the body and stays on the screen.
      if (p.endsWith('/rides/book')) return _json({'error': 'Pickup is outside our service area'}, 400);
      if (p.endsWith('/rides/nearby-drivers')) return _json({'drivers': []});
      if (p.endsWith('/wallet')) {
        return _json({'balance': 412.5, 'transactions': [
          {'type': 'credit', 'source': 'recharge', 'amount': 500, 'balanceAfter': 412.5, 'createdAt': '2026-11-20T09:30:00.000Z'},
          {'type': 'debit', 'source': 'ride', 'amount': 87.5, 'balanceAfter': -87.5, 'createdAt': '2026-11-21T10:00:00.000Z'},
          {'type': 'credit', 'source': 'refund', 'amount': 40, 'createdAt': '2026-11-22T18:15:00.000Z'},
        ]});
      }
      if (p.endsWith('/payment/config')) {
        return _json({'razorpay': {'enabled': true, 'keyId': 'rzp_test_x'}, 'walletEnabled': true});
      }
      if (p.endsWith('/rental/packages')) {
        return _json({'available': true, 'packages': [_pkg('Cab', 4, 40, 848), _pkg('Prime Sedan', 4, 40, 1100)]});
      }
      if (p.endsWith('/rides/$_rideId')) return _json(_invoiceRide);
      if (p.endsWith('/directions')) return _json({});
      return _json({});
    });

Future<void> _act(Future<void> Function() body) => http.runWithClient(body, () => _client);

void _gpsOn() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'), (call) async {
    switch (call.method) {
      case 'isLocationServiceEnabled':
        return true;
      case 'checkPermission':
      case 'requestPermission':
        return 3;
      case 'getCurrentPosition':
      case 'getLastKnownPosition':
        return <String, dynamic>{
          'latitude': _gps.$1, 'longitude': _gps.$2, 'accuracy': 5.0, 'altitude': 0.0,
          'heading': 0.0, 'speed': 0.0, 'speed_accuracy': 1.0,
          'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': false,
        };
    }
    return null;
  });
}

/// Location allowed, but the phone's GPS switched off.
void _gpsOff() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'), (call) async => switch (call.method) {
            'isLocationServiceEnabled' => false,
            'checkPermission' || 'requestPermission' => 3,
            _ => null,
          });
}

Widget _app(Widget home, {ThemeData? theme}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: theme ?? AppTheme.lightTheme, home: home),
    );

Future<void> _advance(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Shows [screen] at [size], runs [check] on it (HTTP answered by the canned
/// server), and fails on any layout overflow, naming the widget.
Future<void> _show(
  WidgetTester tester,
  Widget screen, {
  Size size = const Size(320, 640),
  ThemeData? theme,
  Future<void> Function()? check,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(() => VehicleMarkers.descriptorFor('Bike'));
  final overflows = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    final text = details.exceptionAsString();
    if (text.contains('overflowed')) {
      final info = (details.informationCollector?.call() ?? const [])
          .map((n) => n.toStringDeep())
          .join(' ')
          .replaceAll(RegExp(r'\s+'), ' ');
      overflows.add('${text.split('\n').first} :: ${info.length > 400 ? info.substring(0, 400) : info}');
      return;
    }
    previous?.call(details);
  };
  try {
    await _act(() async {
      await tester.pumpWidget(_app(screen, theme: theme));
      await _advance(tester, 1200);
      if (check != null) await check();
    });
  } finally {
    FlutterError.onError = previous;
  }
  // Let the screens' timers run out.
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 9));
  while (tester.takeException() != null) {}
  expect(overflows, isEmpty, reason: 'layout overflow at ${size.width.toInt()} px');
}

Future<void> _tap(WidgetTester tester, Finder f, {int ms = 600}) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await _advance(tester, ms);
}

List<Map<String, dynamic>> _bodies(String suffix) => _requests
    .where((r) => r.url.path.endsWith(suffix))
    .map((r) => jsonDecode(r.body) as Map<String, dynamic>)
    .toList();

/// Opaque light fills the size of a sheet, card or panel (at least 120 × 40)
/// on screen. Buttons are left out — a white button on a blue banner is meant
/// to be white — and so are small marks such as the white avatar ring on the
/// blue account header.
List<String> _lightFills(WidgetTester tester) {
  bool light(Color? c) => c != null && c.a > 0.5 && c.computeLuminance() > 0.8;
  final bad = <String>[];
  void note(Element e, Color c) {
    final r = e.renderObject;
    if (r is RenderBox && r.hasSize && (r.size.width < 120 || r.size.height < 40)) return;
    bad.add('${c.toARGB32().toRadixString(16)} at ${e.debugGetCreatorChain(4)}');
  }
  for (final e in find.byType(DecoratedBox).evaluate()) {
    final d = (e.widget as DecoratedBox).decoration;
    if (d is BoxDecoration && light(d.color)) note(e, d.color!);
  }
  for (final e in find.byType(ColoredBox).evaluate()) {
    final c = (e.widget as ColoredBox).color;
    if (light(c)) note(e, c);
  }
  for (final e in find.byType(Scaffold).evaluate()) {
    final c = (e.widget as Scaffold).backgroundColor;
    if (light(c)) note(e, c!);
  }
  for (final e in find.byType(Material).evaluate()) {
    final m = e.widget as Material;
    if (m.type == MaterialType.button || m.type == MaterialType.transparency) continue;
    if (light(m.color)) note(e, m.color!);
  }
  return bad;
}

bool _hasHindi(String s) => _devanagari.hasMatch(s);

void main() {
  setUp(() {
    _requests.clear();
    _reverse = 'Ratanada, Jodhpur';
    _invoiceRide = _fullRide();
    SharedPreferences.setMockInitialValues({'token': 't', 'user_token': 't'});
    _gpsOn();
  });

  group('hiHome covers home, booking, wallet, rental, invoice', () {
    test('every .tr / .trf literal (and t(…) / localized(…) label) has a Hindi entry', () {
      final missing = <String>[];
      final interpolated = <String>[];
      final badPlaceholders = <String>[];
      var count = 0;
      for (final path in _files) {
        final scan = _TrScan(File(path).readAsStringSync());
        count += scan.keys.length;
        for (final k in scan.keys) {
          final v = hiStrings[k];
          if (v == null) {
            missing.add('$path: $k');
          } else if (!_sameSet(_placeholders(v), _placeholders(k))) {
            badPlaceholders.add('$path: $k → $v');
          }
        }
        interpolated.addAll(scan.interpolated.map((k) => '$path: $k'));
      }
      expect(interpolated, isEmpty, reason: r'use {placeholders} with .trf, not $ interpolation, in a .tr key');
      expect(missing, isEmpty, reason: 'add these to lib/l10n/hi_home.dart');
      expect(badPlaceholders, isEmpty);
      // The scan really found the strings (it would pass vacuously otherwise).
      expect(count, greaterThan(300));
    });

    test('labels picked at run time have Hindi too', () {
      // Service tiles, saved places, top-up methods, wallet sources, taxi
      // taglines, receipt modes / statuses, places-search problems.
      for (final s in kHomeServices) {
        _hi(s['short'] as String);
      }
      for (final l in [...kSavedPlaceLabels, 'Others']) {
        _hi('Saved place: $l');
      }
      for (final m in kTopupMethods) {
        if (m.label != 'UPI') _hi(m.label);
        if (m.hint != 'Visa, Mastercard, RuPay') _hi(m.hint);
      }
      for (final k in ['Quick Rides', 'Affordable', 'Spacious', 'Luxury', 'Comfortable', 'Luxury Sedan',
          'CASH', 'WALLET', 'ONLINE', 'Paid', 'Pending', 'Cancelled', 'Accepted', 'Arrived', 'Ongoing',
          'Current Location', 'Locating…', 'Pinned location', 'Selected location',
          'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']) {
        _hi(k);
      }
      _hi(const PlacesResult([], rateLimited: true).problem!);
      _hi(const PlacesResult([], failed: true).problem!);
    });

    test('hiHome: real Hindi, same {placeholders}', () {
      for (final e in hiHome.entries) {
        expect(_placeholders(e.value), _placeholders(e.key), reason: e.key);
        expect(_devanagari.hasMatch(e.value), isTrue, reason: 'not Hindi: ${e.key}');
      }
    });

    test('one vocabulary: a key in more than one map has the same Hindi in each', () {
      // The maps are merged (later wins), so a key repeated with other wording
      // would silently change the earlier map's screens.
      const maps = {'hiCore': hiCore, 'hiRide': hiRide, 'hiAccount': hiAccount, 'hiHome': hiHome};
      final keys = {for (final m in maps.values) ...m.keys};
      final clashes = <String>[];
      for (final k in keys) {
        final values = {for (final e in maps.entries) if (e.value.containsKey(k)) e.key: e.value[k]!};
        if (values.length > 1 && values.values.toSet().length > 1) {
          clashes.add('"$k": ${values.entries.map((e) => '${e.key}=${e.value}').join(' | ')}');
        }
      }
      expect(clashes, isEmpty, reason: 'the same English key has different Hindi in different maps');
    });

    test('the tax-invoice PDF never goes through translation', () {
      // Everything it prints comes from TaxInvoice (built with english: true)
      // or its own English text; formatMinutes follows the app's language, so
      // the PDF uses invoiceDuration.
      final src = File('lib/utils/invoice_pdf.dart').readAsStringSync();
      expect(src.contains('l10n'), isFalse);
      expect(RegExp(r'\.trf?\b').hasMatch(src), isFalse);
      expect(src.contains('formatMinutes'), isFalse);
      expect(src.contains('duration_format'), isFalse);
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      expect(_hasHindi(formatMinutes(262)), isTrue, reason: 'the app side is translated…');
      expect(invoiceDuration(262), '4 h 22 min', reason: '…the invoice is not');
      expect((invoiceDuration(45), invoiceDuration(60)), ('45 min', '1 h'));
    });

    test('English stays English by default; the helpers translate in Hindi', () {
      expect(L10n.code, 'en');
      expect(savedPlaceLabel('Home'), 'Home');
      expect(walletSourceLabel('recharge'), 'Money added');
      expect(TopupLimits.fallback.check('5'), 'Minimum top-up is ₹10');
      expect(rentalScheduleProblem(null, null, DateTime(2026)), startsWith('Choose a date and a time'));
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      expect(savedPlaceLabel('Home'), 'घर', reason: 'the saved place, not the Home tab');
      expect('Home'.tr, isNot('घर'));
      expect(savedPlaceLabel('Others'), 'अन्य');
      expect(savedPlaceLabel('Gym'), 'Gym', reason: 'an unknown label as stored');
      expect(walletSourceLabel('recharge'), 'पैसे जोड़े गए');
      expect(TopupLimits.fallback.check('5'), 'कम से कम ₹10 जोड़ने होंगे');
      expect(TopupLimits.fallback.hint, 'कम से कम ₹10 · ज़्यादा से ज़्यादा ₹100000');
      expect(_hasHindi(rentalScheduleProblem(null, null, DateTime(2026))!), isTrue);
      // The receipt: the app's language, or English on request (the PDF).
      final r = TripReceipt.from(_fullRide(status: 'cancelled', paymentStatus: 'pending'));
      expect(_hasHindi(r.totalLabel()), isTrue);
      expect(r.totalLabel(english: true), 'Cancellation fee');
      expect(_hasHindi(r.cancellationLine), isTrue);
      expect(r.cancellationLineIn(english: true), 'Cancelled by you · Driver not moving');
      expect(TripReceipt.paymentLine('cash', 'paid', english: true), 'CASH · Paid');
      expect(TripReceipt.paymentLine('cash', 'paid'), '${hiStrings['CASH']} · ${hiStrings['Paid']}');
      expect(TripReceipt.paymentLine('upi', ''), 'UPI', reason: 'a mode without a translation as it is');
      // Outstation fare lines.
      final lines = outstationFareLines({'base': 300, 'perKm': 14, 'kmCharge': 2800, 'totalKm': 200, 'nights': 2, 'nightHalt': 500}, 3600);
      expect(lines.map((l) => l.label), everyElement(predicate<String>(_hasHindi)));
    });
  });

  group('in Hindi, at 320 px', () {
    setUp(() => L10n.debugSet('hi'));
    tearDown(() => L10n.debugSet('en'));

    testWidgets('home: search, saved places, services, popular places, offers, footer', (tester) async {
      await _show(tester, const HomeScreen(), size: const Size(320, 2600), check: () async {
        _shows('Where to?');
        _shows('Services');
        _shows('Popular places near you');
        _shows('Offers for you');
        _shows('Made for India');
        _shows('Crafted in Rajasthan');
        expect(find.text('#GoGora'), findsOneWidget, reason: 'the hashtag stays');
        for (final t in ['Bike', 'Auto', 'Cab', 'Rental', 'Outstation', 'Parcel', 'Hire driver', 'Inquiry']) {
          _shows(t);
        }
        // Saved places: the place, not the tab ("घर", not "होम").
        expect(find.text('घर जोड़ें'), findsOneWidget);
        expect(find.text('काम जोड़ें'), findsOneWidget);
        expect(find.text('Add Home'), findsNothing);
        expect(find.byTooltip(_hi('Save place')), findsOneWidget, reason: 'recent drop bookmark');
        expect(find.byTooltip(_hi('Save as favourite')), findsOneWidget);
        expect(find.byTooltip(_hi('My location')), findsOneWidget);
        // The bottom bar.
        expect(find.text(_hi('Home')), findsOneWidget);
        // Popular place semantics.
        expect(find.byWidgetPredicate((w) => w is Semantics && (w.properties.label ?? '').startsWith('Mehrangarh Fort के लिए राइड बुक करें')),
            findsOneWidget);
      });
    });

    testWidgets('home on a short 320 px phone, GPS off: the banner fits', (tester) async {
      _gpsOff();
      await _show(tester, const HomeScreen(), size: const Size(320, 568), check: () async {
        _shows('Location (GPS) is off');
        _shows('Type pickup');
        _shows('Open settings');
        // Below the banner on a short phone: drag the sheet up to it.
        await tester.drag(find.text(_hi('Open settings')), const Offset(0, -250));
        await _advance(tester, 400);
        _shows('Where to?');
      });
    });

    testWidgets('saving a place: Hindi labels, English key in prefs', (tester) async {
      await _show(tester, const HomeScreen(), check: () async {
        await _tap(tester, find.byKey(const ValueKey('fav-add-Home')));
        _shows('Save as favourite');
        _shows('Save location as');
        for (final h in ['घर', 'काम', 'ऑफ़िस', 'अन्य']) {
          expect(find.text(h), findsWidgets, reason: h);
        }
        await _tap(tester, find.byKey(const ValueKey('save-fav-Office')), ms: 200);
        await _tap(tester, find.byKey(const ValueKey('save-fav-save')));
        expect(find.byKey(const ValueKey('fav-Office')), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('fav-Office')), matching: find.text('ऑफ़िस')), findsOneWidget);
      });
      final prefs = await SharedPreferences.getInstance();
      final saved = FavouritePlace.decodeAll(prefs.getString('fav_locations'));
      expect(saved.keys, ['Office'], reason: 'the stored label stays English');
    });

    testWidgets('account tab', (tester) async {
      await _show(tester, const HomeScreen(), check: () async {
        await _tap(tester, find.byIcon(Icons.person_rounded));
        _shows('MY ACCOUNT');
        _shows('Edit Profile');
        for (final t in ['Wallet', 'Trip Details', 'Offers & Promos', 'Notifications',
            'Help & Support', 'Settings', 'Logout']) {
          _shows(t);
        }
        // No Split Requests on the profile (client ask, Dec 2026).
        expect(find.text(_hi('Split Requests')), findsNothing);
        expect(find.text(_hi('Profile')), findsOneWidget, reason: 'the selected tab');
      });
    });

    testWidgets('taxi: vehicle list, pickup check and confirm sheet; the server still gets English', (tester) async {
      // No name for the GPS point: the pickup keeps its placeholder.
      _reverse = '';
      await _show(tester, const TaxiBookingScreen(
          fromLocation: 'Current Location', toLocation: 'Mehrangarh Fort, Jodhpur',
          initialDropLat: 26.2978, initialDropLng: 73.0185), size: const Size(320, 1000), check: () async {
        _shows('Choose a ride');
        _shows('Select a vehicle');
        _shows('Cash');
        expect(find.text(_hi('Bike')), findsOneWidget);
        expect(find.text(_hi('Quick Rides')), findsOneWidget);
        expect(find.text(_hi('Affordable')), findsOneWidget);
        expect(find.textContaining('{time} away'.trf({'time': formatMinutes(3)})), findsOneWidget);
        expect(find.text(_hi('No driver nearby')), findsOneWidget);
        expect(find.textContaining(_hi('Current Location')), findsWidgets, reason: 'the pickup placeholder, translated');
        expect(find.text(_hi('Change')), findsOneWidget);
        await _tap(tester, find.text(_hi('Bike')));
        expect(find.text('Choose {vehicle}'.trf({'vehicle': _hi('Bike')})), findsOneWidget);
        await _tap(tester, find.text('Choose {vehicle}'.trf({'vehicle': _hi('Bike')})));
        // One confirm step: pickup, the ride, tip, options, payment and Book.
        _shows('Confirm pickup');
        // Tip and options are further down the sheet.
        await tester.drag(find.text(_hi('Confirm pickup')), const Offset(0, -600));
        await _advance(tester, 400);
        _shows('Add Tip');
        _shows('Total Fare');
        _shows('Prefer a female driver');
        await _tap(tester, find.text('₹20'), ms: 200);
        expect(find.text('(₹{n} tip added)'.trf({'n': 20})), findsOneWidget);
        final bookLabel = 'Book {vehicle}'.trf({'vehicle': _hi('Bike')});
        expect(bookLabel, isNot(contains('Book')), reason: 'the Book button in Hindi');
        await _tap(tester, find.text(bookLabel), ms: 1500);
      });
      final book = _bodies('/rides/book').single;
      expect(book['vehicleType'], 'Bike');
      expect(book['pickupAddress'], 'Current Location', reason: 'the placeholder goes out in English');
      expect(book['dropAddress'], 'Mehrangarh Fort, Jodhpur');
      expect(book['tip'], 20);
    });

    testWidgets('taxi: plan your ride', (tester) async {
      await _show(tester, const TaxiBookingScreen(fromLocation: 'Current Location'), size: const Size(320, 568),
          check: () async {
        _shows('Plan your ride');
        expect(find.widgetWithText(TextField, _hi('Where to?')), findsOneWidget);
        _shows('Set location on map');
        _shows('Search for your destination');
        _shows('Confirm Location');
        await _tap(tester, find.text(_hi('Add stop')));
        expect(find.widgetWithText(TextField, 'स्टॉप 1 जोड़ें (पता)'), findsOneWidget);
        await tester.enterText(find.widgetWithText(TextField, _hi('Where to?')), 'Mehr');
        await _advance(tester, 700);
        expect(find.text('Mehrangarh Fort'), findsOneWidget, reason: 'Google names as they are');
      });
    });

    testWidgets('wallet and the Add Money sheet', (tester) async {
      await _show(tester, const WalletScreen(), check: () async {
        _shows('My Wallet');
        _shows('GORA WALLET');
        _shows('Available Balance');
        _shows('Add Money');
        _shows('Transactions');
        expect(find.text('3 एंट्री'), findsOneWidget);
        expect(find.text(_hi('All')), findsOneWidget);
        expect(find.text(_hi('Added')), findsOneWidget);
        expect(find.text(_hi('Refunds')), findsOneWidget);
        expect(find.textContaining(_hi('Money added')), findsOneWidget);
        expect(find.textContaining(hiStrings['Nov']!), findsWidgets, reason: 'the month in Hindi');
        expect(find.text('बैलेंस ₹412.50'), findsOneWidget);
        expect(find.text(_hi('Credited')), findsWidgets);
        await _tap(tester, find.text(_hi('Add Money')));
        _shows('Add Money to Wallet');
        _shows('SELECT AMOUNT');
        expect(find.text('कम से कम ₹10 · ज़्यादा से ज़्यादा ₹100000'), findsOneWidget);
        await _tap(tester, find.text('₹500'), ms: 300);
        _shows('PAY USING');
        expect(find.text(_hi('Debit / Credit card')), findsOneWidget);
        expect(find.text(_hi('Net banking')), findsOneWidget);
        expect(find.text('₹500 जोड़ें'), findsOneWidget);
        await tester.enterText(find.byKey(const ValueKey('wallet-topup-amount')), '5');
        await _advance(tester, 200);
        await _tap(tester, find.byKey(const ValueKey('wallet-topup-add')), ms: 300);
        expect(find.text('कम से कम ₹10 जोड़ने होंगे'), findsOneWidget);
      });
    });

    testWidgets('rental: form, schedule and the confirm sheet', (tester) async {
      await _show(tester, const RentalScreen(), size: const Size(320, 1400), check: () async {
        _shows('Rent by the hour');
        _shows('Pickup time');
        _shows('Now');
        _shows('Schedule');
        _shows('Select Package');
        _shows('Select Hours');
        _shows('Select Vehicle');
        await _tap(tester, find.text(_hi('Schedule')), ms: 300);
        _shows('Select Date');
        _shows('Select Time');
        expect(find.text('अभी से कम से कम 15 मिनट बाद'), findsOneWidget);
        await _tap(tester, find.text(_hi('Now')), ms: 300);
        await tester.scrollUntilVisible(find.text(_hi('Cab')), 200, scrollable: find.byType(Scrollable).first);
        await _tap(tester, find.text(_hi('Cab')), ms: 300);
        expect(find.text('40 किमी शामिल'), findsOneWidget);
        await _tap(tester, find.text('पैकेज बुक करें · ₹848'));
        _shows('Confirm your rental');
        _shows('Starting now');
        _shows('Package Details');
        _shows('Confirm Booking');
        expect(find.textContaining('4 घंटे'), findsWidgets);
      });
    });

    testWidgets('rental from an unnamed home pin: Hindi placeholder on screen, English to the server', (tester) async {
      _reverse = '';
      await _show(tester, const RentalScreen(initialPickupAddress: '', initialPickupLat: 26.27, initialPickupLng: 73.01),
          size: const Size(320, 1400), check: () async {
        expect(find.widgetWithText(TextField, _hi('Pinned location')), findsOneWidget);
        await tester.scrollUntilVisible(find.text(_hi('Cab')), 200, scrollable: find.byType(Scrollable).first);
        await _tap(tester, find.text(_hi('Cab')), ms: 300);
        await _tap(tester, find.text('पैकेज बुक करें · ₹848'));
        await _tap(tester, find.text(_hi('Confirm Booking')), ms: 1500);
      });
      final book = _bodies('/rides/book').single;
      expect(book['pickupAddress'], 'Pinned location');
      expect(book['vehicleType'], 'Cab');
      expect((book['pickupLat'], book['pickupLng']), (26.27, 73.01));
    });

    testWidgets('invoice in Hindi; the PDF it makes is all English', (tester) async {
      final made = <TaxInvoice>[];
      final old = InvoicePdf.download;
      addTearDown(() => InvoicePdf.download = old);
      InvoicePdf.download = (inv) async => made.add(inv);
      await _show(tester, const InvoiceScreen(ride: {'id': _rideId, 'service': 'taxi', 'total': 172}), size: const Size(320, 1400),
          check: () async {
        _shows('Invoice');
        expect(find.text('राइड (Prime Sedan) · 6.4 किमी'), findsOneWidget);
        _shows('Fare');
        _shows('Waiting charge');
        _shows('Tip');
        expect(find.text('कूपन (SAVE40)'), findsOneWidget);
        _shows('Total Paid');
        expect(find.text('${hiStrings['Payment: {payment}']!.replaceAll('{payment}', '')}'
            '${hiStrings['CASH']} · ${hiStrings['Paid']}'), findsOneWidget);
        expect(find.text('ड्राइवर: Ramesh Choudhary'), findsOneWidget);
        _shows('Download PDF');
        await _tap(tester, find.byKey(const ValueKey('invoice-download-pdf')), ms: 500);
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -1200));
        await _advance(tester, 300);
        _shows('Details of ECO under GST:');
      });
      final inv = made.single;
      expect(inv.lines.map((l) => l.toString()).toList(), [
        'Ride (Prime Sedan) · 6.4 km: 142',
        'Waiting charge: 10',
        'Tip: 20',
        'Coupon (SAVE40): -40',
      ]);
      expect((inv.serviceLabel, inv.totalLabel, inv.paymentLine, inv.statusLine), ('Ride', 'Total Paid', 'CASH · Paid', ''));
      final texts = [inv.serviceLabel, inv.totalLabel, inv.paymentLine, inv.statusLine, inv.vehicleType,
          ...inv.lines.map((l) => l.label)];
      expect(texts.where(_hasHindi), isEmpty, reason: 'no Hindi in the tax invoice');
    });

    testWidgets('a cancelled trip: Hindi status on screen, English status in the PDF', (tester) async {
      _invoiceRide = _fullRide(status: 'cancelled', paymentStatus: 'pending');
      final made = <TaxInvoice>[];
      final old = InvoicePdf.download;
      addTearDown(() => InvoicePdf.download = old);
      InvoicePdf.download = (inv) async => made.add(inv);
      await _show(tester, const InvoiceScreen(ride: {'id': _rideId, 'service': 'taxi'}), size: const Size(320, 1400),
          check: () async {
        expect(find.text('Status: {status}'.trf({'status': _hi('Cancelled')})), findsOneWidget);
        expect(find.text('${_hi('Cancelled by you')} · Driver not moving'), findsOneWidget);
        expect(find.text(_hi('Cancellation fee')), findsWidgets);
        await _tap(tester, find.byKey(const ValueKey('invoice-download-pdf')), ms: 500);
      });
      final inv = made.single;
      expect(inv.statusLine, 'Cancelled · Cancelled by you · Driver not moving');
      expect(inv.totalLabel, 'Cancellation fee');
      expect(inv.paymentLine, 'CASH · Pending');
      expect(inv.lines.last.toString(), 'Cancellation fee: 50');
    });
  });

  group('dark theme: no light sheets or cards', () {
    testWidgets('home sheet', (tester) async {
      await _show(tester, const HomeScreen(), size: const Size(360, 2600), theme: AppTheme.darkTheme, check: () async {
        expect(_lightFills(tester), isEmpty);
      });
    });

    testWidgets('home account tab', (tester) async {
      await _show(tester, const HomeScreen(), theme: AppTheme.darkTheme, check: () async {
        await _tap(tester, find.byIcon(Icons.person_rounded));
        expect(_lightFills(tester), isEmpty);
      });
    });

    testWidgets('home, in Hindi too', (tester) async {
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      await _show(tester, const HomeScreen(), size: const Size(320, 2600), theme: AppTheme.darkTheme, check: () async {
        expect(_lightFills(tester), isEmpty);
      });
    });

    testWidgets('wallet and the Add Money sheet', (tester) async {
      await _show(tester, const WalletScreen(), theme: AppTheme.darkTheme, check: () async {
        expect(_lightFills(tester), isEmpty);
        await _tap(tester, find.text('Add Money'));
        await _tap(tester, find.text('₹500'), ms: 300);
        expect(find.text('PAY USING'), findsOneWidget);
        expect(_lightFills(tester), isEmpty);
      });
    });
  });
}
