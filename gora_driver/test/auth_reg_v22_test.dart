import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/account/pages/account_page.dart';
import 'package:gora_driver/features/account/pages/id_card_page.dart';
import 'package:gora_driver/features/account/pages/settings_page.dart';
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/auth/pages/driver_otp_page.dart';
import 'package:gora_driver/features/auth/pages/login_page.dart';
import 'package:gora_driver/features/auth/sms_otp.dart';
import 'package:gora_driver/features/home/logic/screen_awake.dart';
import 'package:gora_driver/core/widgets/date_field.dart' show fmtDate;
import 'package:gora_driver/features/registration/doc_expiry_check.dart' show firstValidExpiry;
import 'package:gora_driver/features/registration/document_detail_page.dart';
import 'package:gora_driver/features/registration/document_upload_page.dart';
import 'package:gora_driver/features/registration/face_capture_page.dart';
import 'package:gora_driver/features/registration/personal_details_page.dart';
import 'package:gora_driver/features/registration/resume_registration.dart';
import 'package:gora_driver/features/registration/vehicle_categories.dart';
import 'package:gora_driver/features/registration/vehicle_details_page.dart';
import 'package:gora_driver/features/registration/vehicle_selection_page.dart';
import 'package:gora_driver/features/registration/widgets/search_picker.dart';
import 'package:gora_driver/features/vehicles/my_vehicles_page.dart';
import 'package:gora_driver/features/vehicles/vehicle_docs.dart';
import 'package:gora_driver/features/vehicles/vehicles_api.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/driver_api_service.dart';
import 'package:gora_driver/services/ride_alert_service.dart';
import 'package:gora_driver/services/session.dart';
import 'package:gora_driver/services/token_store.dart';
import 'package:gora_driver/utils/phone_input.dart';

// v1.6.5 — login / registration (client items 14–21, 25, 30):
//   14 premium login + OTP (code-drawn hero, trust lines), the registration
//      stepper and cards — at 320 px, dark, Hindi;
//   15 the login OTP read from the SMS (User Consent API; a fake source here);
//   16 a pasted "+91 98765 43210" keeps the number, not the country code;
//   17 searchable state and city / zone;
//   18 the admin's vehicle-type photos with a fallback;
//   19/20 front + back when needsBack; documents follow the vehicle type;
//   25 adding a vehicle collects its documents (DOCS_REQUIRED; shared cars
//      need none);
//   30 Hire a Driver: registering without a vehicle;
//   21 one phone per account: SESSION_REVOKED signs out with its reason;
//      Settings → Log out from all devices.

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
FutureOr<http.Response?> Function(http.Request req) _api = (_) => null;
MockClient get _client => MockClient((req) async {
      _calls.add(req);
      return await _api(req) ?? _base(req) ?? _json({});
    });

const _types = [
  {'_id': 'bike', 'name': 'Bike', 'capacity': 1, 'services': ['taxi'], 'isActive': true, 'category': 'bike', 'categoryLabel': 'Bike', 'rank': 1},
  {'_id': 'cab', 'name': 'Cab', 'capacity': 4, 'services': ['taxi'], 'isActive': true, 'category': 'cab', 'categoryLabel': 'Cab', 'rank': 1},
];

/// The admin's document types; the fake server filters them like the real
/// one (?vehicleType, ?driverOnly) unless [_docsIgnoreFilter].
List<Map<String, dynamic>> _docRows = [];
bool _docsIgnoreFilter = false;
int _uploads = 0;

const _rc = {'key': 'rc', 'name': 'RC Book', 'category': 'vehicle', 'numberLabel': 'RC Book Number'};
const _insurance = {'key': 'insurance', 'name': 'Vehicle Insurance', 'category': 'vehicle', 'numberLabel': 'Insurance Number',
  'needsBack': true, 'needsExpiry': true};
const _helmet = {'key': 'helmet', 'name': 'Helmet photo', 'category': 'vehicle', 'needsNumber': false, 'vehicleTypes': ['Bike']};
const _aadhaar = {'key': 'aadhaar', 'name': 'Aadhaar Card', 'category': 'identity', 'numberLabel': 'Aadhaar Number', 'needsBack': true};
const _dl = {'key': 'dl', 'name': 'Driving License', 'category': 'driving', 'numberLabel': 'License Number'};
const _pan = {'key': 'pan', 'name': 'PAN Card', 'category': 'identity', 'numberLabel': 'PAN Number'};

http.Response? _base(http.Request r) {
  final p = r.url.path;
  if (p.endsWith('/vehicles/types')) return _json({'types': _types});
  if (p.endsWith('/document-types')) {
    final q = r.url.queryParameters;
    var rows = _docRows;
    if (!_docsIgnoreFilter) {
      if (q['driverOnly'] == '1') {
        rows = rows.where((d) => d['category'] != 'vehicle' && (d['vehicleTypes'] as List? ?? const []).isEmpty).toList();
      } else if ((q['vehicleType'] ?? '').isNotEmpty) {
        final t = q['vehicleType']!.toLowerCase();
        rows = rows.where((d) {
          final l = (d['vehicleTypes'] as List? ?? const []).map((e) => '$e'.toLowerCase()).toList();
          return l.isEmpty || l.contains(t);
        }).toList();
      }
    }
    return _json({'documents': rows});
  }
  if (p.endsWith('/upload')) return _json({'url': '/api/files/doc${++_uploads}.jpg'});
  if (p.endsWith('/zones')) return _json({'zones': _zones});
  if (p.endsWith('/register/vehicle')) return _json({'success': true, 'driver': {'registrationStep': 'documents'}});
  if (p.endsWith('/send-otp')) return _json({'success': true});
  if (r.method == 'GET' && p.endsWith('/auth/driver/vehicles')) {
    return _json({'vehicles': [], 'alerts': [], 'onRide': false, 'maxVehicles': 10});
  }
  return null;
}

const _zones = [
  {'_id': 'z1', 'name': 'Rajkot'},
  {'_id': 'z2', 'name': 'Surat West', 'city': 'Surat'},
  {'_id': 'z3', 'name': 'Ahmedabad', 'city': 'Ahmedabad'},
];

bool _is(http.Request r, String method, String pathEnd) => r.method == method && r.url.path.endsWith(pathEnd);
List<http.Request> _sent(String method, String pathEnd) => _calls.where((r) => _is(r, method, pathEnd)).toList();
Map<String, dynamic> _bodyOf(http.Request r) => jsonDecode(r.body) as Map<String, dynamic>;

Future<void> _pumpFor(WidgetTester tester, [int ms = 800]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _size(WidgetTester tester, [Size size = const Size(400, 1400)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
  while (tester.takeException() != null) {}
}

/// The real route table (the selfie page stubbed: no camera here) and
/// providers, rebuilt on a language / theme change like lib/app/app.dart.
Widget _app(Widget home, {Object? args, DriverProvider? dp, ThemeProvider? tp, GlobalKey<NavigatorState>? nav,
        Map<String, WidgetBuilder> routes = const {}}) =>
    MultiProvider(
      providers: [
        ChangeNotifierProvider<DriverProvider>.value(value: dp ?? DriverProvider()),
        ChangeNotifierProvider<ThemeProvider>.value(value: tp ?? ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: Consumer<ThemeProvider>(
          builder: (context, theme, _) => ListenableBuilder(
            listenable: L10n.instance,
            builder: (context, _) => MaterialApp(
              navigatorKey: nav,
              theme: AppTheme.light,
              darkTheme: AppTheme.dark,
              themeMode: theme.mode,
              routes: {
                ...AppRoutes.routes,
                FaceCapturePage.route: (_) => const Scaffold(body: Text('SELFIE STEP')),
                ...routes,
              },
              initialRoute: '/v22',
              onGenerateInitialRoutes: (name) => [
                MaterialPageRoute(settings: RouteSettings(name: name, arguments: args), builder: (_) => home),
              ],
            ),
          ),
        ),
      ),
    );

/// Opens [route] with [args] from a button and keeps what it closes with.
class _Launcher extends StatelessWidget {
  final String route;
  final Object? args;
  final void Function(Object? result) onResult;
  const _Launcher({required this.route, required this.onResult, this.args});

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () async => onResult(await Navigator.pushNamed(context, route, arguments: args)),
            child: const Text('OPEN'),
          ),
        ),
      );
}

/// A stand-in for the SMS User Consent API: each listen waits for [deliver].
class _FakeSms implements SmsCodeSource {
  final listens = <Completer<String?>>[];
  var stops = 0;
  Object? throwOnListen;

  @override
  Future<String?> listen() {
    if (throwOnListen != null) return Future.error(throwOnListen!);
    final c = Completer<String?>();
    listens.add(c);
    return c.future;
  }

  void deliver(String? sms) => listens.last.complete(sms);

  @override
  Future<void> stop() async => stops++;
}

const _sms = 'Your Gora Cabs OTP is 482913. It is valid for 5 minutes. Do not share it with anyone.';

String _box(WidgetTester tester, int i) =>
    tester.widget<TextFormField>(find.byKey(ValueKey('otp_box_$i'))).controller!.text;
String _boxes(WidgetTester tester) => [for (var i = 0; i < 6; i++) _box(tester, i)].join();

/// Fills one document on the registration's document page (already open):
/// number, expiry, photos.
Future<void> _fillDoc(WidgetTester tester, {String? number, bool expiry = false, int photos = 1}) async {
  if (number != null) {
    await tester.enterText(find.byType(TextField).first, number);
    await tester.pump();
  }
  if (expiry) {
    await tester.tap(find.text('Select expiry date (dd-mm-yyyy)'));
    await _pumpFor(tester, 500);
    await tester.tap(find.text('OK'));
    await _pumpFor(tester, 500);
  }
  for (var i = 0; i < photos; i++) {
    await tester.ensureVisible(find.text('Tap to upload').first);
    await tester.tap(find.text('Tap to upload').first);
    await _pumpFor(tester, 500);
    await tester.tap(find.byKey(const ValueKey('photo_source_camera')));
    await _pumpFor(tester, 600);
  }
  await tester.tap(find.text('Save'));
  await _pumpFor(tester, 600);
}

Future<void> _pickYear(WidgetTester tester) async {
  await tester.tap(find.byType(DropdownButtonFormField<int>));
  await _pumpFor(tester, 500);
  await tester.tap(find.text('${DateTime.now().year - 1}').last);
  await _pumpFor(tester, 500);
}

int _stops = 0;
final _wakes = <bool>[];

/// The driver was online with the app minimised: the screen-on lock held
/// (fake plugin seam). (The floating bubble is gone — driver 1.6.8.)
Future<void> _onlineInBackground() async {
  ScreenAwake.set(true);
}

void main() {
  late _FakeSms sms;

  setUp(() {
    _calls.clear();
    _api = (_) => null;
    _docRows = [_rc, _insurance, _helmet, _aadhaar, _dl, _pan];
    _docsIgnoreFilter = false;
    _uploads = 0;
    _stops = 0;
    L10n.debugSet('en');
    AppColors.dark = false;
    sms = _FakeSms();
    SmsOtp.source = sms;
    RideAlertService.stopImpl = () async { _stops++; };
    RideAlertService.startImpl = () async => true;
    _wakes.clear();
    ScreenAwake.reset();
    ScreenAwake.setImpl = (on) async => _wakes.add(on);
    DriverApiService.onUnauthorized = null;
    DriverApiService.resetUnauthorized();
    DocumentDetailPage.pickOverride =
        (_) async => XFile.fromData(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]), name: 'doc.jpg', path: 'doc.jpg');
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
    );
  });
  tearDown(() {
    L10n.debugSet('en');
    AppColors.dark = false;
    DocumentDetailPage.pickOverride = null;
    DriverApiService.onUnauthorized = null;
  });

  // ══ 16. Pasting a number with the country code ════════════════════════════
  group('16 phone paste', () {
    test('normalisation table: digits only, +91 / 91 / 0 / 0091 dropped, the last 10 kept', () {
      const cases = {
        '+91 98765 43210': '9876543210',
        '919876543210': '9876543210',
        '+919876543210': '9876543210',
        '098765 43210': '9876543210',
        '09876543210': '9876543210',
        '+91-98765-43210': '9876543210',
        '0091 98765 43210': '9876543210',
        '+91 098765 43210': '9876543210',
        '(+91) 98765-43210': '9876543210',
        // The country code twice (some contact apps): still the LAST 10.
        '+91 +91 98765 43210': '9876543210',
        '9876543210': '9876543210',
        '98765 43210': '9876543210',
        // A number that itself starts with 91.
        '+91 91234 56789': '9123456789',
        '9123456789': '9123456789',
        // Short ones are left as they are (the screen says "10 digits").
        '98765': '98765',
        '+91 98765': '9198765',
        '': '',
      };
      cases.forEach((input, want) => expect(normalizeIndianPhone(input), want, reason: input));
    });

    test('formatter: a paste is normalised; a key in a full field is ignored; non-digits dropped', () {
      const f = IndianPhoneInputFormatter();
      TextEditingValue v(String t) => TextEditingValue(text: t, selection: TextSelection.collapsed(offset: t.length));
      expect(f.formatEditUpdate(v(''), v('+91 98765 43210')).text, '9876543210');
      expect(f.formatEditUpdate(v(''), v('919876543210')).text, '9876543210');
      expect(f.formatEditUpdate(v(''), v('098765 43210')).text, '9876543210');
      // Typing an 11th digit does not shift the number.
      expect(f.formatEditUpdate(v('9876543210'), v('98765432105')).text, '9876543210');
      // Plain typing is untouched (cursor too); spaces are dropped.
      expect(f.formatEditUpdate(v('987'), v('9876')), v('9876'));
      expect(f.formatEditUpdate(v('98765'), v('98765 ')).text, '98765');
      // Pasted after part of a number already typed: the pasted number wins.
      expect(f.formatEditUpdate(v('98'), v('98+919876543210')).text, '9876543210');
      // Select-all + paste over a full field.
      expect(f.formatEditUpdate(v('1111111111'), v('+91 98765 43210')).text, '9876543210');
    });

    test('control: the old digits-then-cut formatters keep the country code (the bug)', () {
      var value = const TextEditingValue(text: '+91 98765 43210');
      for (final f in [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(10)]) {
        value = f.formatEditUpdate(TextEditingValue.empty, value);
      }
      expect(value.text, '9198765432');
    });

    testWidgets('login: a pasted +91 number lands as 10 digits and is what send-otp gets', (tester) async {
      _size(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const LoginPage()));
        await _pumpFor(tester);
        await tester.enterText(find.byKey(const ValueKey('login_phone')), '+91 98765 43210');
        await tester.pump();
        expect(tester.widget<TextField>(find.byKey(const ValueKey('login_phone'))).controller!.text, '9876543210');
        await tester.tap(find.byKey(const ValueKey('login_continue')));
        await _pumpFor(tester, 800);
        expect(_sent('POST', '/send-otp').map(_bodyOf), [{'phone': '9876543210'}]);
        expect(find.byType(DriverOtpPage), findsOneWidget);
        expect(sms.listens, hasLength(1), reason: 'the OTP screen listens for the SMS');
        await _teardown(tester);
      }, () => _client);
    });

    testWidgets('co-driver share sheet: a pasted number keeps its last 10 digits', (tester) async {
      _size(tester);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ShareVehicleSheet(vehicle: MyVehicle.fromJson(const {
        'id': 'v1', 'vehicleTypeName': 'Cab', 'model': 'Swift', 'year': 2020, 'registrationNumber': 'RJ19AB1234', 'active': true,
      })))));
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('vehicle-share-phone')), '+91 98765 43210');
      await tester.pump();
      expect(tester.widget<TextField>(find.byKey(const ValueKey('vehicle-share-phone'))).controller!.text, '9876543210');
      await _teardown(tester);
    });

    test('every phone field in the app uses the formatter (login, SOS contacts, co-driver)', () {
      final files = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'));
      final missing = <String>[];
      var fields = 0;
      for (final f in files) {
        final src = f.readAsStringSync();
        final phones = 'TextInputType.phone'.allMatches(src).length;
        if (phones == 0) continue;
        fields += phones;
        final formatted = 'IndianPhoneInputFormatter()'.allMatches(src).length;
        if (formatted < phones) missing.add('${f.path}: $phones phone fields, $formatted formatted');
        if (src.contains('LengthLimitingTextInputFormatter(10)')) missing.add('${f.path}: still cuts at 10');
      }
      expect(fields, greaterThanOrEqualTo(3));
      expect(missing, isEmpty);
    });
  });

  // ══ 15. OTP read from the SMS ══════════════════════════════════════════════
  group('15 OTP auto-read', () {
    test('extractOtpCode: the 6-digit code in the DLT template, never a phone number', () {
      expect(extractOtpCode(_sms), '482913');
      expect(extractOtpCode('Call 9876543210 if this was not you. OTP: 551204'), '551204');
      expect(extractOtpCode('Valid for 5 minutes'), isNull);
    });

    Future<void> openOtp(WidgetTester tester) async {
      _size(tester);
      await tester.pumpWidget(_app(const DriverOtpPage(), args: '9876543210'));
      await tester.pump();
    }

    testWidgets('listens on open; the SMS fills the six boxes and verifies as if typed', (tester) async {
      final gate = Completer<http.Response>();
      _api = (r) => _is(r, 'POST', '/verify-otp') ? gate.future : null;
      await http.runWithClient(() async {
        await openOtp(tester);
        expect(sms.listens, hasLength(1), reason: 'listening from the start');
        expect(_sent('POST', '/send-otp'), isEmpty, reason: 'the screen never sends an OTP by itself');
        sms.deliver(_sms);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(_boxes(tester), '482913');
        for (var i = 0; i < 6; i++) {
          expect(_box(tester, i), '482913'[i], reason: 'one digit per box');
        }
        expect(_sent('POST', '/verify-otp').map(_bodyOf), [{'phone': '9876543210', 'otp': '482913'}]);
        gate.complete(_json({'error': 'Invalid OTP'}, 400));
        await _pumpFor(tester, 300);
        expect(find.text('Invalid OTP'), findsOneWidget, reason: 'the same answer as a typed code');
        expect(_boxes(tester), '', reason: 'cleared for another try, as before');
        // Typed by hand afterwards: still works.
        for (var i = 0; i < 6; i++) {
          await tester.enterText(find.byKey(ValueKey('otp_box_$i')), '${i + 1}');
          await tester.pump();
        }
        await _pumpFor(tester, 300);
        expect(_sent('POST', '/verify-otp'), hasLength(2));
        expect(_bodyOf(_sent('POST', '/verify-otp').last)['otp'], '123456');
        await _teardown(tester);
      }, () => _client);
      expect(sms.stops, 0, reason: 'nothing left listening once the SMS came');
    });

    for (final (what, outcome) in [('denied / timed out', null), ('an SMS without a code', 'Welcome to Gora Captain')]) {
      testWidgets('$what: nothing filled, manual entry works', (tester) async {
        _api = (r) => _is(r, 'POST', '/verify-otp') ? _json({'error': 'Invalid OTP'}, 400) : null;
        await http.runWithClient(() async {
          await openOtp(tester);
          sms.deliver(outcome);
          await _pumpFor(tester, 200);
          expect(_boxes(tester), '');
          expect(_sent('POST', '/verify-otp'), isEmpty);
          for (var i = 0; i < 6; i++) {
            await tester.enterText(find.byKey(ValueKey('otp_box_$i')), '${9 - i}');
            await tester.pump();
          }
          await _pumpFor(tester, 300);
          expect(_sent('POST', '/verify-otp').map((r) => _bodyOf(r)['otp']), ['987654']);
          await _teardown(tester);
        }, () => _client);
      });
    }

    testWidgets('a listener that throws changes nothing', (tester) async {
      sms.throwOnListen = PlatformException(code: 'channel-error');
      await http.runWithClient(() async {
        await openOtp(tester);
        await _pumpFor(tester, 200);
        expect(tester.takeException(), isNull);
        await tester.enterText(find.byKey(const ValueKey('otp_box_0')), '246802');
        await _pumpFor(tester, 300);
        expect(_sent('POST', '/verify-otp').map((r) => _bodyOf(r)['otp']), ['246802']);
        await _teardown(tester);
      }, () => _client);
    });

    testWidgets('a pasted code (or the keyboard suggestion) fills every box', (tester) async {
      await http.runWithClient(() async {
        await openOtp(tester);
        await tester.enterText(find.byKey(const ValueKey('otp_box_0')), '135790');
        await _pumpFor(tester, 300);
        expect(_boxes(tester), '135790');
        expect(_sent('POST', '/verify-otp').map((r) => _bodyOf(r)['otp']), ['135790']);
        await _teardown(tester);
      }, () => _client);
    });

    testWidgets('leaving the screen stops the listener; a late SMS is ignored', (tester) async {
      await http.runWithClient(() async {
        await openOtp(tester);
        await tester.pumpWidget(const SizedBox());
        expect(sms.stops, 1);
        sms.deliver(_sms);
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
      }, () => _client);
      expect(_sent('POST', '/verify-otp'), isEmpty);
    });

    testWidgets('after a resend the listener is armed again; send-otp only on the tap', (tester) async {
      await http.runWithClient(() async {
        await openOtp(tester);
        sms.deliver(null); // the first listen timed out
        await tester.pump(const Duration(seconds: 31));
        expect(_sent('POST', '/send-otp'), isEmpty);
        await tester.tap(find.byKey(const ValueKey('otp_resend')));
        await tester.pump();
        expect(_sent('POST', '/send-otp').map(_bodyOf), [{'phone': '9876543210'}]);
        expect(sms.listens, hasLength(2));
        sms.deliver(_sms);
        await _pumpFor(tester, 300);
        expect(_sent('POST', '/verify-otp').map((r) => _bodyOf(r)['otp']), ['482913']);
        await _teardown(tester);
      }, () => _client);
    });
  });

  // ══ 14. The new login / OTP / registration look ════════════════════════════
  group('14 premium login + registration', () {
    testWidgets('login: code-drawn hero, headline, trust lines; one number field; terms kept', (tester) async {
      _size(tester, const Size(360, 760));
      await tester.pumpWidget(_app(const LoginPage()));
      await _pumpFor(tester, 1200);
      expect(find.byKey(const ValueKey('captain_hero_art')), findsOneWidget);
      expect(find.text('Drive with Gora.\nEarn every day.'), findsOneWidget);
      for (final t in ['Earn on your own time', 'Weekly payouts', '24×7 support']) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Enter your mobile number'), findsOneWidget);
      expect(find.text('Terms'), findsOneWidget);
      // Continue with fewer than 10 digits says why.
      await tester.tap(find.byKey(const ValueKey('login_continue')));
      await tester.pump();
      expect(find.text('Enter a valid 10-digit phone number'), findsOneWidget);
      await _teardown(tester);
    });

    for (final dark in [false, true]) {
      testWidgets('Hindi at 320x568, text 1.3, ${dark ? 'dark' : 'light'}: no overflow on login, OTP and registration',
          (tester) async {
        _size(tester, const Size(320, 568));
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        if (dark) SharedPreferences.setMockInitialValues({'driver_theme_mode': 'dark'});
        L10n.debugSet('hi');
        _docRows = [
          {'key': 'rc', 'name': 'Registration Certificate (RC Book) — front and back, all four corners', 'category': 'vehicle',
            'numberLabel': 'RC Book Number', 'needsBack': true},
          _insurance, _aadhaar, _dl,
        ];
        final hire = DriverProvider()..setData({'name': 'Suresh', 'driverOnly': true, 'status': 'approved'});
        final screens = <String, (Widget, Object?, DriverProvider?)>{
          'login': (const LoginPage(), null, null),
          'otp': (const DriverOtpPage(), '9876543210', null),
          'personal': (const PersonalDetailsPage(), {'phone': '9876543210'}, null),
          'vehicle': (const VehicleSelectionPage(), null, null),
          'add vehicle': (const VehicleDetailsPage(),
              {'vehicle': Map<String, dynamic>.from(_types[1]), 'mode': VehicleFlowMode.add}, null),
          'documents (hire)': (const DocumentUploadPage(), {'driverOnly': true}, null),
          'my vehicles (hire)': (const MyVehiclesPage(), null, hire),
          'settings': (const SettingsPage(), null, hire),
        };
        await http.runWithClient(() async {
          for (final e in screens.entries) {
            await tester.pumpWidget(const SizedBox.shrink());
            final (page, args, dp) = e.value;
            await tester.pumpWidget(KeyedSubtree(key: ValueKey(e.key), child: _app(page, args: args, dp: dp)));
            await _pumpFor(tester, 1300);
            expect(find.byType(page.runtimeType), findsOneWidget, reason: e.key);
            final errs = <Object>[];
            Object? x;
            while ((x = tester.takeException()) != null) {
              errs.add(x!);
            }
            expect(errs, isEmpty, reason: '${e.key}: $errs');
            if (dark) expect(AppColors.dark, isTrue);
            if (e.key == 'login') {
              expect(find.text('Gora के साथ गाड़ी चलाएँ।\nहर दिन कमाएँ।'), findsOneWidget);
              expect(find.text('अपने समय पर कमाएँ'), findsOneWidget);
            }
            if (e.key == 'vehicle') {
              await tester.scrollUntilVisible(find.byKey(const ValueKey('vehicle_driver_only')), 200,
                  scrollable: find.byType(Scrollable).first);
              expect(find.text('मेरे पास गाड़ी नहीं है'), findsOneWidget);
              expect(tester.takeException(), isNull);
            }
          }
        }, () => _client);
        await _teardown(tester);
      });
    }

    test('every new screen string has Hindi, and none says "trip"', () {
      const keys = [
        'Drive with Gora.', 'Earn every day.', 'Earn on your own time', 'Weekly payouts', '24×7 support',
        'Waiting for the SMS. We will fill in the code for you.', 'Search state', 'Search city or zone',
        "I don't have a vehicle", "Drive customers' own cars (Hire a Driver)", 'Vehicle documents',
        'Upload these documents to add this vehicle', 'Log out from all devices', 'Log out from all devices?',
        'You are logged out from all devices.', 'You signed in on another phone. Please sign in again.',
        "Hire a Driver · You drive customers' cars",
      ];
      for (final k in keys) {
        expect(hiStrings[k], isNotNull, reason: k);
        expect(hiStrings[k]!.contains('ट्रिप'), isFalse, reason: k);
        expect(RegExp(r'\btrips?\b', caseSensitive: false).hasMatch(k), isFalse, reason: k);
      }
      for (final (_, t) in kLoginTrustLines) {
        expect(hiStrings[t], isNotNull, reason: t);
      }
    });
  });

  // ══ 17. Searchable state and city / zone ═══════════════════════════════════
  group('17 state / city search', () {
    final states = [for (final s in ['Gujarat', 'Madhya Pradesh', 'Andhra Pradesh', 'Rajasthan', 'Tamil Nadu', 'Uttar Pradesh'])
      SearchOption(value: s, label: s)];

    test('filters by any part, case-insensitive; word starts first; empty query = all', () {
      List<String> f(String q) => filterSearchOptions(states, q).map((o) => o.value).toList();
      expect(f('guj'), ['Gujarat']);
      expect(f('GUJ'), ['Gujarat']);
      expect(f('pradesh'), ['Madhya Pradesh', 'Andhra Pradesh', 'Uttar Pradesh']);
      expect(f('nadu'), ['Tamil Nadu']);
      expect(f('ra'), ['Rajasthan', 'Gujarat', 'Madhya Pradesh', 'Andhra Pradesh', 'Uttar Pradesh'],
          reason: '"Ra…" starts a name; the others only contain it');
      expect(f(''), states.map((o) => o.value));
      expect(f('zzz'), isEmpty);
      // A Hindi label still matches the English keyword, and a zone its city.
      final hi = [const SearchOption(value: 'Gujarat', label: 'गुजरात', keywords: ['Gujarat'])];
      expect(filterSearchOptions(hi, 'guj').single.value, 'Gujarat');
      expect(filterSearchOptions(hi, 'गुज').single.value, 'Gujarat');
      const zones = [SearchOption(value: 'z2', label: 'West Zone', subtitle: 'Surat', keywords: ['Surat'])];
      expect(filterSearchOptions(zones, 'sur').single.value, 'z2');
    });

    testWidgets('personal details: type to find the state and the zone (by its city); both are sent', (tester) async {
      _size(tester, const Size(400, 1600));
      Map<String, dynamic>? sent;
      _api = (r) {
        if (_is(r, 'POST', '/register/personal')) {
          sent = _bodyOf(r);
          return _json({'success': true});
        }
        return null;
      };
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const PersonalDetailsPage(), args: {'phone': '9876543210'}));
        await _pumpFor(tester);
        await tester.enterText(find.byType(TextFormField).first, 'Suresh Kumar');

        await tester.tap(find.byKey(const ValueKey('reg_state_field')));
        await _pumpFor(tester, 500);
        expect(find.byKey(const ValueKey('search_picker_query')), findsOneWidget);
        await tester.enterText(find.byKey(const ValueKey('search_picker_query')), 'tamil');
        await tester.pump();
        expect(find.text('Tamil Nadu'), findsOneWidget);
        expect(find.text('Gujarat'), findsNothing, reason: 'filtered out');
        await tester.tap(find.text('Tamil Nadu'));
        await _pumpFor(tester, 500);
        expect(find.descendant(of: find.byKey(const ValueKey('reg_state_field')), matching: find.text('Tamil Nadu')),
            findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('reg_zone_field')));
        await _pumpFor(tester, 500);
        await tester.enterText(find.byKey(const ValueKey('search_picker_query')), 'xyz');
        await tester.pump();
        expect(find.byKey(const ValueKey('search_picker_empty')), findsOneWidget);
        expect(find.text('City not listed? Pick the zone nearest to where you will drive.'), findsOneWidget);
        await tester.enterText(find.byKey(const ValueKey('search_picker_query')), 'surat');
        await tester.pump();
        expect(find.text('Surat West'), findsOneWidget);
        expect(find.text('Rajkot'), findsNothing);
        await tester.tap(find.text('Surat West'));
        await _pumpFor(tester, 500);
        expect(find.descendant(of: find.byKey(const ValueKey('reg_zone_field')), matching: find.text('Surat West')),
            findsOneWidget);

        await tester.tap(find.text('Continue'));
        await _pumpFor(tester, 800);
        expect(sent?['state'], 'Tamil Nadu');
        expect(sent?['zoneId'], 'z2');
        expect(sent?['zoneName'], 'Surat West');
        expect(find.text('SELFIE STEP'), findsOneWidget);
        await _teardown(tester);
      }, () => _client);
    });
  });

  // ══ 18. Vehicle-type photos ════════════════════════════════════════════════
  group('18 vehicle images', () {
    test('a category shows the admin photo of any of its types when the basic one has none', () {
      final c = groupVehicleTypes([
        {'_id': 'cab', 'name': 'Cab', 'category': 'cab', 'rank': 1},
        {'_id': 'suv', 'name': 'Prime SUV', 'category': 'cab', 'rank': 3, 'imageUrl': '/uploads/suv.png'},
      ]).single;
      expect(c.photoType['imageUrl'], '/uploads/suv.png');
      expect(c.photoType['name'], 'Cab', reason: 'its fallback is still the category\'s own photo');
      final own = groupVehicleTypes([
        {'_id': 'cab', 'name': 'Cab', 'category': 'cab', 'rank': 1, 'imageUrl': '/uploads/cab.png'},
        {'_id': 'suv', 'name': 'Prime SUV', 'category': 'cab', 'rank': 3, 'imageUrl': '/uploads/suv.png'},
      ]).single;
      expect(own.photoType['imageUrl'], '/uploads/cab.png');
    });

    testWidgets('every card shows the admin photo (bundled photo while loading / on error); a bad imageUrl is ignored',
        (tester) async {
      _size(tester);
      _api = (r) => _is(r, 'GET', '/vehicles/types')
          ? _json({'types': [
              {'_id': 'bike', 'name': 'Bike', 'category': 'bike', 'imageUrl': '/uploads/vehicles/bike.png'},
              {'_id': 'cab', 'name': 'Cab', 'category': 'cab', 'rank': 1},
              {'_id': 'suv', 'name': 'Prime SUV', 'category': 'cab', 'rank': 3, 'imageUrl': 'https://cdn.example.com/suv.webp'},
              {'_id': 'auto', 'name': 'Auto', 'category': 'auto', 'imageUrl': 42},
            ]})
          : null;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const VehicleSelectionPage()));
        await _pumpFor(tester);
        expect(tester.takeException(), isNull);
        final urls = tester.widgetList<Image>(find.byKey(const ValueKey('vehicle_network')))
            .map((i) => (i.image as NetworkImage).url).toList();
        expect(urls, unorderedEquals(['https://goracabs.com/uploads/vehicles/bike.png', 'https://cdn.example.com/suv.webp']));
        // Three category cards, each with a photo: network ones show the bundled photo until loaded.
        expect(find.byKey(const ValueKey('vehicle_asset')), findsNWidgets(3));
        expect(find.byKey(const ValueKey('vehicle_icon')), findsNothing);
        // The tier list: the admin photo on the tier that has one.
        await tester.tap(find.byKey(const ValueKey('vehicle_category_cab')));
        await _pumpFor(tester, 400);
        expect(find.descendant(of: find.byKey(const ValueKey('vehicle_type_suv')), matching: find.byKey(const ValueKey('vehicle_network'))),
            findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('vehicle_type_cab')), matching: find.byKey(const ValueKey('vehicle_network'))),
            findsNothing);
        await _teardown(tester);
      }, () => _client);
    });
  });

  // ══ 19/20. Front + back, and documents per vehicle type ═══════════════════
  group('19/20 documents', () {
    testWidgets('needsBack asks for both photos and will not save with the front alone; without it one photo', (tester) async {
      _size(tester);
      final results = <Object?>[];
      final insurance = DocSpec.fromJson(Map<String, dynamic>.from(_insurance))!;
      final pan = DocSpec.fromJson(Map<String, dynamic>.from(_pan))!;
      await http.runWithClient(() async {
        for (final spec in [insurance, pan]) {
          await tester.pumpWidget(KeyedSubtree(key: ValueKey(spec.key), child: MaterialApp(home: Builder(
            builder: (context) => Scaffold(body: TextButton(
              onPressed: () async => results.add(await Navigator.push(context,
                  MaterialPageRoute(builder: (_) => DocumentDetailPage(spec: spec, initial: DocData())))),
              child: const Text('OPEN'),
            )),
          ))));
          await tester.tap(find.text('OPEN'));
          await _pumpFor(tester, 600);
          expect(find.text('Front side'), findsWidgets);
          expect(find.text('Back side'), spec.needsBack ? findsWidgets : findsNothing, reason: spec.key);
          expect(find.text('Tap to upload'), findsNWidgets(spec.needsBack ? 2 : 1));
          if (spec.needsBack) {
            await tester.enterText(find.byType(TextField).first, 'POL-1');
            await tester.tap(find.text('Select expiry date (dd-mm-yyyy)'));
            await _pumpFor(tester, 500);
            await tester.tap(find.text('OK'));
            await _pumpFor(tester, 500);
            await tester.tap(find.text('Tap to upload').first);
            await _pumpFor(tester, 500);
            await tester.tap(find.byKey(const ValueKey('photo_source_camera')));
            await _pumpFor(tester, 600);
            await tester.tap(find.text('Save'));
            await _pumpFor(tester, 300);
            expect(find.text('Please upload the photo: Back side'), findsOneWidget);
            expect(results, isEmpty, reason: 'not saved with the front alone');
            ScaffoldMessenger.of(tester.element(find.byType(DocumentDetailPage))).hideCurrentSnackBar();
            await _pumpFor(tester, 300);
            await tester.ensureVisible(find.text('Tap to upload'));
            await tester.tap(find.text('Tap to upload'));
            await _pumpFor(tester, 500);
            await tester.tap(find.byKey(const ValueKey('photo_source_camera')));
            await _pumpFor(tester, 600);
            await tester.tap(find.text('Save'));
            await _pumpFor(tester, 600);
            final d = results.single as DocData;
            expect(d.frontUrl, endsWith('/api/files/doc1.jpg'));
            expect(d.backUrl, endsWith('/api/files/doc2.jpg'));
            expect(d.isComplete(spec), isTrue);
            expect(DocData(number: 'x', expiry: '01-01-2030', frontUrl: 'f').isComplete(spec), isFalse,
                reason: 'incomplete without the back');
          }
          await tester.pumpWidget(const SizedBox.shrink());
        }
      }, () => _client);
      await _teardown(tester);
    });

    testWidgets('the document list follows the vehicle type, also after the driver changes the vehicle', (tester) async {
      _size(tester);
      final nav = GlobalKey<NavigatorState>();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const VehicleSelectionPage(), nav: nav));
        await _pumpFor(tester);
        Future<void> pick(String category) async {
          await tester.tap(find.byKey(ValueKey('vehicle_category_$category')));
          await _pumpFor(tester, 300);
          await tester.tap(find.byKey(const ValueKey('vehicle_continue')));
          await _pumpFor(tester, 800);
          expect(find.byType(VehicleDetailsPage), findsOneWidget);
          await tester.enterText(find.byType(TextFormField).at(0), 'Model X');
          await tester.enterText(find.byType(TextFormField).at(1), 'GJ05AB1234');
          await _pickYear(tester);
          await tester.tap(find.text('Continue'));
          await _pumpFor(tester, 1000);
          expect(find.byType(DocumentUploadPage), findsOneWidget);
        }

        await pick('bike');
        expect(_sent('GET', '/document-types').last.url.queryParameters['vehicleType'], 'Bike');
        expect(find.byKey(const ValueKey('doc_card_helmet')), findsOneWidget, reason: 'a Bike document');
        expect(find.byKey(const ValueKey('doc_card_rc')), findsOneWidget);

        // Back to the vehicle types and a Cab instead.
        nav.currentState!.pop();
        await _pumpFor(tester, 500);
        nav.currentState!.pop();
        await _pumpFor(tester, 500);
        expect(find.byType(VehicleSelectionPage), findsOneWidget);
        await pick('cab');
        expect(_sent('GET', '/document-types').map((r) => r.url.queryParameters['vehicleType']), ['Bike', 'Cab']);
        expect(_sent('POST', '/register/vehicle').map((r) => _bodyOf(r)['selectedVehicleTypeName']), ['Bike', 'Cab']);
        expect(find.byKey(const ValueKey('doc_card_helmet')), findsNothing, reason: 'not asked of a Cab');
        expect(find.byKey(const ValueKey('doc_card_insurance')), findsOneWidget);
        await _teardown(tester);
      }, () => _client);
    });

    test('client side too: documents of other vehicle types are dropped (an older server)', () {
      final rows = {'documents': [_rc, _helmet, _aadhaar]};
      expect(docSpecsFromApi(rows, vehicleType: 'Cab').map((s) => s.key), ['rc', 'aadhaar']);
      expect(docSpecsFromApi(rows, vehicleType: 'bike').map((s) => s.key), ['rc', 'helmet', 'aadhaar']);
    });
  });

  // ══ 25. Add vehicle → its documents ════════════════════════════════════════
  group('25 add vehicle with documents', () {
    Future<Object?> openAdd(WidgetTester tester, void Function(Object?) onResult) async {
      _size(tester, const Size(400, 1800));
      await tester.pumpWidget(_app(_Launcher(
        route: VehicleDetailsPage.route,
        args: {'vehicle': Map<String, dynamic>.from(_types[1]), 'mode': VehicleFlowMode.add},
        onResult: onResult,
      )));
      await tester.pump();
      await tester.tap(find.text('OPEN'));
      await _pumpFor(tester, 900);
      return null;
    }

    Future<void> fillVehicle(WidgetTester tester) async {
      await tester.enterText(find.byType(TextFormField).at(0), 'Maruti Dzire');
      await tester.enterText(find.byType(TextFormField).at(1), 'gj05ab1234');
      await _pickYear(tester);
    }

    test('only category "vehicle" documents for the vehicle type; an unreadable reply falls back to RC + insurance', () {
      final rows = {'documents': [_rc, _insurance, _helmet, _aadhaar, _dl, {..._pan, 'isActive': false}]};
      expect(vehicleDocSpecsFromApi(rows, vehicleType: 'Cab').map((s) => s.key), ['rc', 'insurance']);
      expect(vehicleDocSpecsFromApi(rows, vehicleType: 'Bike').map((s) => s.key), ['rc', 'insurance', 'helmet']);
      expect(vehicleDocSpecsFromApi(const {'documents': []}, vehicleType: 'Cab'), isEmpty, reason: 'none asked');
      expect(vehicleDocSpecsFromApi(const {'error': 'offline'}).map((s) => s.key), ['rc', 'insurance']);
      expect(missingVehicleDocs(const {'code': 'DOCS_REQUIRED', 'missing': [{'type': 'rc', 'name': 'RC Book'}, {'type': 'x'}]})
          .map((m) => '${m.type}:${m.name}'), ['rc:RC Book', 'x:x']);
      expect(missingVehicleDocs(const {'code': 'BAD_PLATE', 'missing': [{'type': 'rc'}]}), isEmpty);
    });

    testWidgets('the vehicle documents are filled in (front + back, number, expiry) and sent with the add', (tester) async {
      Object? result;
      _api = (r) => _is(r, 'POST', '/auth/driver/vehicles')
          ? _json({'success': true, 'vehicle': {'id': 'v9', 'vehicleTypeName': 'Cab', 'registrationNumber': 'GJ05AB1234', 'owned': true},
              'vehicles': []}, 201)
          : null;
      await http.runWithClient(() async {
        await openAdd(tester, (r) => result = r);
        expect(_sent('GET', '/document-types').single.url.queryParameters['vehicleType'], 'Cab');
        expect(find.byKey(const ValueKey('vehicle_docs_section')), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle_doc_rc')), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle_doc_insurance')), findsOneWidget);
        for (final k in ['helmet', 'aadhaar', 'dl', 'pan']) {
          expect(find.byKey(ValueKey('vehicle_doc_$k')), findsNothing, reason: '$k is not a Cab vehicle document');
        }
        await fillVehicle(tester);

        await tester.tap(find.byKey(const ValueKey('vehicle_doc_rc')));
        await _pumpFor(tester, 600);
        expect(find.byType(DocumentDetailPage), findsOneWidget);
        expect(find.textContaining('of 4'), findsNothing, reason: 'not a registration step');
        await _fillDoc(tester, number: 'RC123');
        expect(find.descendant(of: find.byKey(const ValueKey('vehicle_doc_state_rc')), matching: find.text('Uploaded')),
            findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('vehicle_doc_insurance')));
        await _pumpFor(tester, 600);
        await _fillDoc(tester, number: 'POL9', expiry: true, photos: 2);

        await tester.tap(find.text('Add vehicle'));
        await _pumpFor(tester, 1000);
        final body = _bodyOf(_sent('POST', '/auth/driver/vehicles').single);
        expect(body['vehicleTypeId'], 'cab');
        expect(body['registrationNumber'], 'GJ05AB1234');
        final docs = (body['documents'] as List).cast<Map>();
        expect(docs, hasLength(2));
        expect(docs[0], {'type': 'rc', 'name': 'RC Book', 'frontUrl': endsWith('/api/files/doc1.jpg'), 'number': 'RC123'});
        // The picker opens on the first date it takes: tomorrow (India's day;
        // an expiry of today or earlier is refused — review 2026-12-22 item 21).
        expect(docs[1], {
          'type': 'insurance', 'name': 'Vehicle Insurance', 'frontUrl': endsWith('/api/files/doc2.jpg'),
          'backUrl': endsWith('/api/files/doc3.jpg'), 'number': 'POL9', 'expiry': fmtDate(firstValidExpiry()),
        });
        expect(_sent('POST', '/upload').map((r) => r.url.queryParameters['private']), ['1', '1', '1'],
            reason: 'the same private KYC uploads as registration');
        expect(result, isA<Map>(), reason: 'added: the page closes with the vehicle');
        await _teardown(tester);
      }, () => _client);
    });

    testWidgets('400 DOCS_REQUIRED: the missing documents are named and marked; the page stays', (tester) async {
      Object? result = 'none';
      _api = (r) => _is(r, 'POST', '/auth/driver/vehicles')
          ? _json({'error': 'Please upload: RC Book, Vehicle Insurance', 'code': 'DOCS_REQUIRED',
              'missing': [{'type': 'rc', 'name': 'RC Book'}, {'type': 'insurance', 'name': 'Vehicle Insurance'}]}, 400)
          : null;
      await http.runWithClient(() async {
        await openAdd(tester, (r) => result = r);
        await fillVehicle(tester);
        await tester.tap(find.text('Add vehicle'));
        await _pumpFor(tester, 1000);
        expect(_bodyOf(_sent('POST', '/auth/driver/vehicles').single).containsKey('documents'), isFalse,
            reason: 'none were filled in');
        final card = find.byKey(const ValueKey('vehicle_docs_required'));
        expect(card, findsOneWidget);
        expect(find.descendant(of: card, matching: find.text('RC Book')), findsOneWidget);
        expect(find.descendant(of: card, matching: find.text('Vehicle Insurance')), findsOneWidget);
        for (final k in ['rc', 'insurance']) {
          expect(find.descendant(of: find.byKey(ValueKey('vehicle_doc_state_$k')), matching: find.text('Missing')), findsOneWidget);
        }
        expect(find.byType(VehicleDetailsPage), findsOneWidget);
        expect(result, 'none');
        // Filling one in clears its mark.
        await tester.tap(find.byKey(const ValueKey('vehicle_doc_rc')));
        await _pumpFor(tester, 600);
        await _fillDoc(tester, number: 'RC123');
        expect(find.descendant(of: find.byKey(const ValueKey('vehicle_docs_required')), matching: find.text('RC Book')),
            findsNothing);
        expect(find.descendant(of: find.byKey(const ValueKey('vehicle_doc_state_insurance')), matching: find.text('Missing')),
            findsOneWidget);
        await _teardown(tester);
      }, () => _client);
    });

    testWidgets('a car shared by its owner: added without any document, the app never blocks it', (tester) async {
      Object? result;
      _api = (r) => _is(r, 'POST', '/auth/driver/vehicles')
          ? _json({'success': true, 'vehicle': {'id': 'v9', 'vehicleTypeName': 'Cab', 'registrationNumber': 'GJ05AB1234',
              'owned': false, 'sharedFrom': {'id': 'd2', 'name': 'Ramesh'}}, 'vehicles': []}, 201)
          : null;
      await http.runWithClient(() async {
        await openAdd(tester, (r) => result = r);
        await fillVehicle(tester);
        await tester.tap(find.text('Add vehicle'));
        await _pumpFor(tester, 1000);
        final posts = _sent('POST', '/auth/driver/vehicles');
        expect(posts, hasLength(1));
        expect(_bodyOf(posts.single).containsKey('documents'), isFalse);
        expect(MyVehicle.fromJson(result as Map).owned, isFalse);
        expect(find.byType(VehicleDetailsPage), findsNothing);
        await _teardown(tester);
      }, () => _client);
    });
  });

  // ══ 30. Hire a Driver — registering without a vehicle ══════════════════════
  group('30 Hire a Driver', () {
    testWidgets('the card sends {driverOnly: true}, skips the vehicle details and asks only the driver\'s documents',
        (tester) async {
      _size(tester);
      _docsIgnoreFilter = true; // an older server: vehicle documents come too
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const VehicleSelectionPage()));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('vehicle_driver_only')), findsOneWidget);
        expect(find.text("I don't have a vehicle"), findsOneWidget);
        expect(find.text("Drive customers' own cars (Hire a Driver)"), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('vehicle_driver_only')));
        await tester.pump();
        expect(find.descendant(of: find.byKey(const ValueKey('vehicle_driver_only')), matching: find.byIcon(Icons.check_rounded)),
            findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('vehicle_continue')));
        await _pumpFor(tester, 1000);
        expect(_sent('POST', '/register/vehicle').map(_bodyOf), [{'driverOnly': true}]);
        expect(find.byType(VehicleDetailsPage), findsNothing, reason: 'the vehicle details step is skipped');
        expect(find.byType(DocumentUploadPage), findsOneWidget);
        final get = _sent('GET', '/document-types').single;
        expect(get.url.queryParameters, {'driverOnly': '1'});
        expect(find.byKey(const ValueKey('doc_card_aadhaar')), findsOneWidget);
        expect(find.byKey(const ValueKey('doc_card_dl')), findsOneWidget);
        for (final k in ['rc', 'insurance', 'helmet']) {
          expect(find.byKey(ValueKey('doc_card_$k')), findsNothing, reason: 'no vehicle documents ($k)');
        }
        await _teardown(tester);
      }, () => _client);
    });

    testWidgets('picking a vehicle type again drops the choice; a refusal stays on the step', (tester) async {
      _size(tester);
      _api = (r) => _is(r, 'POST', '/register/vehicle') ? _json({'error': 'Hire a Driver is not open in your zone'}, 400) : null;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const VehicleSelectionPage()));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('vehicle_driver_only')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('vehicle_continue')));
        await _pumpFor(tester, 800);
        expect(find.text('Hire a Driver is not open in your zone'), findsOneWidget);
        expect(find.byType(DocumentUploadPage), findsNothing);
        ScaffoldMessenger.of(tester.element(find.byType(VehicleSelectionPage))).hideCurrentSnackBar();
        await _pumpFor(tester, 400);
        await tester.tap(find.byKey(const ValueKey('vehicle_category_bike')));
        await tester.pump();
        expect(find.descendant(of: find.byKey(const ValueKey('vehicle_driver_only')), matching: find.byIcon(Icons.check_rounded)),
            findsNothing);
        await tester.tap(find.byKey(const ValueKey('vehicle_continue')));
        await _pumpFor(tester, 800);
        expect(find.byType(VehicleDetailsPage), findsOneWidget, reason: 'a vehicle again: its details');
        expect(_sent('POST', '/register/vehicle'), hasLength(1));
        await _teardown(tester);
      }, () => _client);
    });

    testWidgets('My vehicles → Add: no Hire a Driver card there', (tester) async {
      _size(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const VehicleSelectionPage(), args: {'mode': VehicleFlowMode.add}));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('vehicle_category_bike')), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle_driver_only')), findsNothing);
        await _teardown(tester);
      }, () => _client);
    });

    testWidgets("My vehicles → Add for a Cab driver: Cab only, never Bike, and it says why", (tester) async {
      _size(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const VehicleSelectionPage(), args: {'mode': VehicleFlowMode.add, 'families': ['cab']}));
        await _pumpFor(tester);
        expect(find.byKey(const ValueKey('vehicle_category_cab')), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle_category_bike')), findsNothing);
        expect(find.text('You can add only the kind of vehicle you already drive (Cab).'), findsOneWidget);
        await _teardown(tester);
      }, () => _client);
    });

    test('vehicle families: a scooter is a bike; no families = every category', () {
      expect(vehicleFamilyOf({'name': 'Scooty', 'category': 'scooter'}), 'bike');
      expect(vehicleFamilyOf({'name': 'Prime SUV'}), 'cab');
      final cats = groupVehicleTypes([for (final t in _types) Map<String, dynamic>.from(t)]);
      expect(categoriesInFamilies(cats, const {}).map((c) => c.key), containsAll(['bike', 'cab']));
      expect(categoriesInFamilies(cats, {'bike'}).map((c) => c.key), ['bike']);
      expect(addFamiliesOf({'mode': VehicleFlowMode.add, 'families': ['cab']}), {'cab'});
      expect(addFamiliesOf({'mode': VehicleFlowMode.add}), isEmpty);
    });

    testWidgets('resumed at the documents step: still only the driver\'s documents', (tester) async {
      _size(tester);
      final nav = GlobalKey<NavigatorState>();
      expect(resumeStepFor({'registrationStep': 'documents', 'driverOnly': true}), ResumeStep.documents);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const Scaffold(body: Text('SPLASH')), nav: nav));
        await tester.pump();
        openRegistrationStep(nav.currentState!, ResumeStep.documents,
            driver: {'registrationStep': 'documents', 'driverOnly': true, 'selectedVehicleTypeName': null});
        await _pumpFor(tester, 900);
        expect(find.byType(DocumentUploadPage), findsOneWidget);
        expect(_sent('GET', '/document-types').single.url.queryParameters, {'driverOnly': '1'});
        await _teardown(tester);
      }, () => _client);
    });

    testWidgets('ID card: a driver-only captain shows the service, not empty vehicle / plate rows', (tester) async {
      _size(tester, const Size(420, 1300));
      const card = {'goraId': 'GC-XXXX-RAJ-0007', 'name': 'Suresh', 'vehicleNumber': '', 'vehicleType': '', 'vehicleModel': '',
        'zone': 'Rajkot', 'joiningDate': '2026-11-01T00:00:00Z', 'mobile': '9876543210', 'approved': true};
      _api = (r) => r.url.path.endsWith('/auth/driver/idcard') ? _json(card) : null;
      final dp = DriverProvider()..setData({'name': 'Suresh', 'status': 'approved', 'driverOnly': true});
      await http.runWithClient(() async {
        await tester.pumpWidget(KeyedSubtree(key: const ValueKey('id1'), child: _app(const IdCardPage(), dp: dp)));
        await _pumpFor(tester, 800);
        expect(find.byKey(const ValueKey('id_driver_only')), findsOneWidget);
        expect(find.text('Hire a Driver'), findsOneWidget);
        expect(find.text('Number plate'), findsNothing);
        expect(find.text('Vehicle'), findsNothing);
        expect(find.text('Rajkot'), findsOneWidget);

        // Control: a driver with a vehicle keeps the vehicle and plate rows.
        final car = DriverProvider()..setData({'name': 'Ravi', 'status': 'approved', 'vehicleType': 'Cab'});
        _api = (r) => r.url.path.endsWith('/auth/driver/idcard')
            ? _json({...card, 'vehicleNumber': 'GJ03AB1234', 'vehicleType': 'Cab', 'vehicleModel': 'Dzire'})
            : null;
        await tester.pumpWidget(KeyedSubtree(key: const ValueKey('id2'), child: _app(const IdCardPage(), dp: car)));
        await _pumpFor(tester, 800);
        expect(find.byKey(const ValueKey('id_driver_only')), findsNothing);
        expect(find.text('Number plate'), findsOneWidget);
        expect(find.text('GJ03AB1234'), findsOneWidget);
        await _teardown(tester);
      }, () => _client);
    });

    testWidgets('approved driver-only captain: "Hire a Driver" as the service; no vehicle UI to add', (tester) async {
      _size(tester);
      final dp = DriverProvider()..setData({'name': 'Suresh', 'phone': '9876543210', 'status': 'approved', 'driverOnly': true});
      await http.runWithClient(() async {
        await tester.pumpWidget(KeyedSubtree(key: const ValueKey('acc'), child: _app(const AccountPage(), dp: dp)));
        await _pumpFor(tester, 500);
        expect(find.byKey(const ValueKey('account-driver-only')), findsOneWidget);
        expect(find.text('My vehicles'), findsNothing);

        await tester.pumpWidget(KeyedSubtree(key: const ValueKey('set'), child: _app(const SettingsPage(), dp: dp)));
        await _pumpFor(tester, 500);
        expect(find.byKey(const ValueKey('settings-driver-only')), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-vehicles')), findsNothing);

        await tester.pumpWidget(KeyedSubtree(key: const ValueKey('veh'), child: _app(const MyVehiclesPage(), dp: dp)));
        await _pumpFor(tester, 800);
        expect(find.byKey(const ValueKey('vehicle-driver-only')), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle-add')), findsNothing);
        expect(find.text('No vehicles yet'), findsNothing);

        // Control: a driver with a vehicle keeps all of it.
        final car = DriverProvider()..setData({'name': 'Ravi', 'status': 'approved', 'vehicleModel': 'Swift', 'vehicleType': 'Cab'});
        await tester.pumpWidget(KeyedSubtree(key: const ValueKey('acc2'), child: _app(const AccountPage(), dp: car)));
        await _pumpFor(tester, 500);
        expect(find.text('My vehicles'), findsOneWidget);
        expect(find.byKey(const ValueKey('account-driver-only')), findsNothing);
        await tester.pumpWidget(KeyedSubtree(key: const ValueKey('veh2'), child: _app(const MyVehiclesPage(), dp: car)));
        await _pumpFor(tester, 800);
        expect(find.byKey(const ValueKey('vehicle-add')), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle-driver-only')), findsNothing);
        await tester.pumpWidget(KeyedSubtree(key: const ValueKey('set2'), child: _app(const SettingsPage(), dp: car)));
        await _pumpFor(tester, 500);
        expect(find.byKey(const ValueKey('settings-vehicles')), findsOneWidget);
        await _teardown(tester);
      }, () => _client);
    });
  });

  // ══ 21. One phone per account ══════════════════════════════════════════════
  group('21 sessions', () {
    test('401 SESSION_REVOKED reads "signed in on another phone"', () {
      expect(sessionEndReason(401, {'code': 'SESSION_REVOKED', 'error': 'Your session has ended.'}),
          'You signed in on another phone. Please sign in again.');
      expect(sessionEndReason(401, {'error': 'Unauthorized'}), sessionExpiredText);
    });

    for (final hindi in [false, true]) {
      testWidgets('SESSION_REVOKED from any request: service stopped, session cleared, login with the reason'
          '${hindi ? ' (Hindi)' : ''}', (tester) async {
        _size(tester);
        if (hindi) L10n.debugSet('hi');
        SharedPreferences.setMockInitialValues({'driver_online': true, 'logged_in': true});
        await DriverApiService.saveToken('old-phone-token');
        Session.install();
        _api = (r) => _json({'error': 'Your session has ended. Please sign in again.', 'code': 'SESSION_REVOKED'}, 401);
        await _onlineInBackground();
        await tester.pumpWidget(_app(const Scaffold(body: Text('HOME')), nav: Session.navigatorKey));
        await tester.pump();
        await http.runWithClient(() async {
          await DriverApiService.getWallet();
          await _pumpFor(tester, 600);
        }, () => _client);
        expect(find.byType(LoginPage), findsOneWidget);
        expect(find.text(hindi ? 'आपने दूसरे फ़ोन पर साइन इन किया है। कृपया फिर से साइन इन करें।'
            : 'You signed in on another phone. Please sign in again.'), findsOneWidget);
        expect(_stops, 1, reason: 'the online service is stopped, as on logout');
        expect(_wakes.last, isFalse, reason: 'the screen may sleep again');
        expect(await TokenStore.read(), isNull);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('driver_online'), isNull);
        expect(prefs.getBool('logged_in'), isNull);
        await _teardown(tester);
      });
    }

    test('splash check: a revoked session is signed out, not "offline — retry"', () async {
      SharedPreferences.setMockInitialValues({});
      await DriverApiService.saveToken('old-phone-token');
      _api = (r) => _json({'error': 'Your session has ended. Please sign in again.', 'code': 'SESSION_REVOKED'}, 401);
      final states = <AuthState>[];
      await http.runWithClient(() async {
        // Made in the fake client's zone, so its requests go there.
        final bloc = AuthBloc();
        final sub = bloc.stream.listen(states.add);
        bloc.add(CheckAuthEvent());
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await sub.cancel();
        await bloc.close();
      }, () => _client);
      expect(_sent('GET', '/auth/driver/profile'), hasLength(1));
      expect(states.single, isA<UnauthenticatedState>());
    });

    Future<void> openSettings(WidgetTester tester) async {
      _size(tester);
      SharedPreferences.setMockInitialValues({'driver_online': true});
      await DriverApiService.saveToken('this-phone');
      Session.install();
      await tester.pumpWidget(_app(const SettingsPage(), nav: Session.navigatorKey));
      await _pumpFor(tester, 400);
      await tester.scrollUntilVisible(find.byKey(const ValueKey('settings-logout-all')), 200,
          scrollable: find.byType(Scrollable).first);
    }

    testWidgets('Log out from all devices: confirm → offline, POST logout-all (Bearer) → signed out here', (tester) async {
      _api = (r) => _is(r, 'POST', '/logout-all') ? _json({'success': true}) : null;
      await _onlineInBackground();
      await http.runWithClient(() async {
        await openSettings(tester);
        await tester.tap(find.byKey(const ValueKey('settings-logout-all')));
        await _pumpFor(tester, 400);
        expect(find.byKey(const ValueKey('logout-all-dialog')), findsOneWidget);
        expect(_sent('POST', '/logout-all'), isEmpty, reason: 'nothing before the confirm');
        await tester.tap(find.byKey(const ValueKey('logout-all-confirm')));
        await _pumpFor(tester, 800);
      }, () => _client);
      final out = _sent('POST', '/logout-all').single;
      expect(out.headers['Authorization'], 'Bearer this-phone');
      final online = _sent('POST', '/auth/driver/online').single;
      expect(_bodyOf(online)['isOnline'], isFalse);
      expect(_calls.indexOf(online), lessThan(_calls.indexOf(out)), reason: 'offline while the token still works');
      expect(_sent('POST', '/auth/driver/online'), hasLength(1), reason: 'stays offline');
      expect(find.byType(LoginPage), findsOneWidget);
      expect(find.text('You are logged out from all devices.'), findsOneWidget);
      expect(find.text('You signed in on another phone. Please sign in again.'), findsNothing);
      expect(_stops, 1);
      expect(_wakes.last, isFalse);
      expect(await TokenStore.read(), isNull);
      await _teardown(tester);
    });

    testWidgets('Log out from all devices: Cancel does nothing', (tester) async {
      await http.runWithClient(() async {
        await openSettings(tester);
        await tester.tap(find.byKey(const ValueKey('settings-logout-all')));
        await _pumpFor(tester, 400);
        await tester.tap(find.text('Cancel'));
        await _pumpFor(tester, 400);
      }, () => _client);
      expect(_sent('POST', '/logout-all'), isEmpty);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(await TokenStore.read(), 'this-phone');
      await _teardown(tester);
    });

    for (final (what, reply) in [
      ('refused', () => _json({'error': 'Server error'}, 500)),
      ('no connection', () => throw const SocketException('offline')),
    ]) {
      testWidgets('Log out from all devices, $what: still signed in, with the reason', (tester) async {
        _api = (r) => _is(r, 'POST', '/logout-all') ? reply() : null;
        await http.runWithClient(() async {
          await openSettings(tester);
          await tester.tap(find.byKey(const ValueKey('settings-logout-all')));
          await _pumpFor(tester, 400);
          await tester.tap(find.byKey(const ValueKey('logout-all-confirm')));
          await _pumpFor(tester, 800);
        }, () => _client);
        expect(find.byType(SettingsPage), findsOneWidget);
        expect(find.byType(LoginPage), findsNothing);
        expect(find.textContaining(what == 'refused' ? 'Server error' : 'Check your internet'), findsOneWidget);
        expect(_sent('POST', '/auth/driver/online').map((r) => _bodyOf(r)['isOnline']), [false, true],
            reason: 'an online driver is put back online');
        expect(await TokenStore.read(), 'this-phone');
        expect(_stops, 0);
        await _teardown(tester);
      });
    }

    testWidgets('Log out from all devices on a phone already signed out elsewhere: the revoked reason, '
        'nothing put back online, no second message', (tester) async {
      _api = (r) => _is(r, 'POST', '/logout-all')
          ? _json({'error': 'Your session has ended. Please sign in again.', 'code': 'SESSION_REVOKED'}, 401)
          : null;
      await http.runWithClient(() async {
        await openSettings(tester);
        await tester.tap(find.byKey(const ValueKey('settings-logout-all')));
        await _pumpFor(tester, 400);
        await tester.tap(find.byKey(const ValueKey('logout-all-confirm')));
        await _pumpFor(tester, 1000);
      }, () => _client);
      expect(find.byType(LoginPage), findsOneWidget);
      expect(find.text('You signed in on another phone. Please sign in again.'), findsOneWidget);
      expect(find.text('Your session has ended. Please sign in again.'), findsNothing);
      expect(_sent('POST', '/auth/driver/online').map((r) => _bodyOf(r)['isOnline']), [false],
          reason: 'a signed-out phone is not put back online');
      expect(_stops, 1);
      expect(await TokenStore.read(), isNull);
      await _teardown(tester);
    });
  });
}
