import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/home/bloc/home_bloc.dart' show goOnlineRefusedText, vehicleOnlineRefusal;
import 'package:gora_driver/features/registration/vehicle_details_page.dart';
import 'package:gora_driver/features/registration/vehicle_selection_page.dart';
import 'package:gora_driver/features/vehicles/my_vehicles_page.dart';
import 'package:gora_driver/features/vehicles/vehicle_review.dart';
import 'package:gora_driver/features/vehicles/vehicles_api.dart';
import 'package:gora_driver/features/notifications/pages/notification_page.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/push_open.dart';
import 'package:gora_driver/services/push_service.dart' show routeForPush;
import 'package:gora_driver/services/session.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Captain 1.7.9 — admin approval of vehicles (goraadmin lib/driver-vehicles.ts):
// a vehicle added under My vehicles is "Approval pending" until Gora has
// checked its documents; only an approved one can be set active. A rejected
// one shows "Not approved", the reason, and "Upload documents again" (PUT
// /auth/driver/vehicles/{id}, pending again). A server from before approval
// sends no reviewStatus: approved. Every line is the phone's own, translated
// — never the server's English.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
http.Response? Function(http.Request req) _api = (_) => null;
bool _is(http.Request r, String method, String pathEnd) => r.method == method && r.url.path.endsWith(pathEnd);
List<http.Request> _sent(String method, String pathEnd) => _calls.where((r) => _is(r, method, pathEnd)).toList();
Map<String, dynamic> _bodyOf(http.Request r) => jsonDecode(r.body) as Map<String, dynamic>;

const _types = [
  {'_id': 'bike', 'name': 'Bike', 'capacity': 1, 'services': ['taxi'], 'isActive': true, 'category': 'bike', 'categoryLabel': 'Bike', 'rank': 1},
  {'_id': 'cab', 'name': 'Cab', 'capacity': 4, 'services': ['taxi'], 'isActive': true, 'category': 'cab', 'categoryLabel': 'Cab', 'rank': 1},
];

/// The vehicle documents a Cab needs (GET /document-types?vehicleType=Cab).
const _docTypes = [
  {'key': 'rc', 'name': 'RC Book', 'numberLabel': 'RC Number', 'category': 'vehicle', 'required': true},
  {'key': 'insurance', 'name': 'Vehicle Insurance', 'numberLabel': 'Policy Number', 'category': 'vehicle', 'required': true, 'needsExpiry': true},
];

http.Response _base(http.Request r) {
  final p = r.url.path;
  if (p.endsWith('/vehicles/types')) return _json({'types': _types});
  if (p.endsWith('/document-types')) {
    return _json({'documents': r.url.queryParameters['vehicleType'] == 'Cab' ? _docTypes : []});
  }
  return _json({});
}

MockClient get _client => MockClient((req) async {
      _calls.add(req);
      return _api(req) ?? _base(req);
    });
Future<T> _withApi<T>(Future<T> Function() body) => http.runWithClient(body, () => _client);

/// A vehicle as GET /auth/driver/vehicles sends it; [review] null: no
/// reviewStatus at all (a server from before approval).
/// [owner]: a car that captain shared with this one (its review is the
/// owner's vehicle's).
Map<String, dynamic> _veh(String id, String plate,
        {bool active = false, String type = 'Cab', String? review = 'approved', String? note, List<Map<String, dynamic>>? docs,
        String? owner}) =>
    {
      'id': id, 'vehicleTypeId': type.toLowerCase(), 'vehicleTypeName': type, 'model': 'Swift', 'year': 2019,
      'registrationNumber': plate, 'active': active, 'source': owner != null ? 'shared' : 'app', 'addedAt': '2026-11-20T10:00:00.000Z',
      'vehicleType': {'_id': type.toLowerCase(), 'name': type},
      'owned': owner == null, 'sharedWith': [], 'sharedFrom': owner == null ? null : {'id': 'o1', 'name': owner}, 'shareActive': true,
      if (docs != null) 'documents': docs,
      if (review != null) ...{
        'reviewStatus': review,
        'reviewNote': note,
        'reviewedAt': review == 'pending' ? null : '2026-12-22T10:00:00.000Z',
      },
    };
Map<String, dynamic> _list(List<Map<String, dynamic>> v) =>
    {'success': true, 'vehicles': v, 'activeVehicleId': v.where((x) => x['active'] == true).map((x) => x['id']).firstOrNull,
      'alerts': [], 'onRide': false, 'maxVehicles': 10};

void _size(WidgetTester tester, [Size size = const Size(420, 1600)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpFor(WidgetTester tester, [int ms = 800]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 2));
  while (tester.takeException() != null) {}
}

/// The real route table and providers, with [home] as the first screen.
Widget _app(Widget home, {GlobalKey<NavigatorState>? navigatorKey}) => MultiProvider(
      providers: [
        ChangeNotifierProvider<DriverProvider>(create: (_) => DriverProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(navigatorKey: navigatorKey, theme: AppTheme.light, routes: {...AppRoutes.routes}, home: home),
      ),
    );

Finder _inCard(String id, Finder f) => find.descendant(of: find.byKey(ValueKey('vehicle-$id')), matching: f);
OutlinedButton _activate(WidgetTester tester, String id) => tester.widget<OutlinedButton>(find.byKey(ValueKey('vehicle-activate-$id')));

void main() {
  setUp(() {
    _calls.clear();
    _api = (_) => null;
    L10n.debugSet('en');
    AppColors.dark = false;
    PushOpen.reset();
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
  });
  tearDown(() {
    L10n.debugSet('en');
    AppColors.dark = false;
    PushOpen.reset();
  });

  // ══ The model ════════════════════════════════════════════════════════════
  group('parsing', () {
    test('no reviewStatus (an older server) is approved; pending / rejected with the reason', () {
      final old = MyVehicle.fromJson(_veh('v1', 'RJ19AB1234', review: null));
      expect(old.reviewStatus, VehicleReview.approved);
      expect(old.approved, isTrue);
      expect(old.canActivate, isTrue);
      expect(old.reviewNote, '');
      expect(old.documents, isEmpty);
      expect(MyVehicle.fromJson({'id': 'x', 'reviewStatus': null}).approved, isTrue, reason: 'null is approved too');
      expect(MyVehicle.fromJson({'id': 'x', 'reviewStatus': 'something-new'}).approved, isTrue);

      final p = MyVehicle.fromJson(_veh('v2', 'GJ05AB1234', review: 'pending'));
      expect(p.reviewPending, isTrue);
      expect(p.approved, isFalse);
      expect(p.canActivate, isFalse);
      expect(p.reviewedAt, isNull);

      final r = MyVehicle.fromJson(_veh('v3', 'GJ05CD5678', review: 'rejected', note: '  RC photo is blurry ',
          docs: [{'type': 'rc', 'name': 'RC Book', 'frontUrl': '/api/files/private/rc1.jpg', 'number': 'RC12345'}]));
      expect(r.rejected, isTrue);
      expect(r.canActivate, isFalse);
      expect(r.reviewNote, 'RC photo is blurry');
      expect(r.reviewedAt, DateTime.parse('2026-12-22T10:00:00.000Z'));
      expect(r.documents.single['number'], 'RC12345');
    });

    test('the stored documents fill the form again: full photo urls, IST expiry day, a past expiry left empty', () {
      final now = DateTime.utc(2026, 12, 23, 6);
      final d = prefillVehicleDocs([
        {'type': 'rc', 'name': 'RC Book', 'frontUrl': '/api/files/private/rc1.jpg', 'number': 'RC12345'},
        // 2027-05-01 in IST is kept as the end of that day: 18:29:59.999Z.
        {'type': 'insurance', 'frontUrl': 'https://goracabs.com/api/files/private/in1.jpg', 'backUrl': '/api/files/private/in2.jpg',
          'number': 'POL1', 'expiry': '2027-05-01T18:29:59.999Z'},
        {'type': 'permit', 'frontUrl': '/api/files/private/p1.jpg', 'expiry': '2026-12-23T18:29:59.999Z'},
        {'type': '', 'frontUrl': '/x.jpg'},
      ], now: now);
      expect(d.keys, ['rc', 'insurance', 'permit']);
      expect(d['rc']!.frontUrl, 'https://goracabs.com/api/files/private/rc1.jpg');
      expect(d['rc']!.number, 'RC12345');
      expect(d['rc']!.backUrl, isNull);
      expect(d['insurance']!.frontUrl, 'https://goracabs.com/api/files/private/in1.jpg');
      expect(d['insurance']!.backUrl, 'https://goracabs.com/api/files/private/in2.jpg');
      expect(d['insurance']!.expiry, '2027-05-01');
      expect(d['permit']!.expiry, '', reason: 'expires today (IST): it has to be renewed');
      expect(vehicleDocExpiryDay('2027-05-01'), '2027-05-01');
      expect(vehicleDocExpiryDay(null), '');
      expect(vehicleDocExpiryDay('soon'), '');
    });
  });

  // ══ My vehicles ══════════════════════════════════════════════════════════
  group('My vehicles', () {
    testWidgets('pending: amber chip, the explanation, "Set active" disabled; no reviewStatus: as before', (tester) async {
      _size(tester);
      _api = (r) => _is(r, 'GET', '/auth/driver/vehicles')
          ? _json(_list([
              _veh('v1', 'RJ19AB1234', active: true),
              _veh('v2', 'GJ05AB1234', review: 'pending'),
              _veh('v3', 'GJ01EF9012', review: null),
              _veh('v4', 'GJ01XY0001', review: 'rejected', note: 'Insurance expired', owner: 'Ramesh'),
            ]))
          : null;
      await _withApi(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester);

        expect(find.byKey(const ValueKey('vehicle-pending-chip-v2')), findsOneWidget);
        expect(_inCard('v2', find.text('Approval pending')), findsOneWidget);
        expect(_inCard('v2', find.text('You can use this vehicle once Gora approves its documents.')), findsOneWidget);
        expect(_activate(tester, 'v2').onPressed, isNull, reason: 'a pending vehicle cannot be set active');
        expect(find.byKey(const ValueKey('vehicle-upload-again-v2')), findsNothing, reason: 'only a rejected one');

        // No reviewStatus (an older server): approved, exactly as before.
        expect(find.byKey(const ValueKey('vehicle-review-v3')), findsNothing);
        expect(_activate(tester, 'v3').onPressed, isNotNull);
        expect(find.byKey(const ValueKey('vehicle-review-v1')), findsNothing);
        expect(_inCard('v1', find.text('You get rides for this vehicle')), findsOneWidget);

        // A car shared by its owner, whose documents were not accepted: the
        // reason, but the owner sends them again — no upload here.
        expect(_inCard('v4', find.text('Not approved')), findsOneWidget);
        expect(_inCard('v4', find.text('Reason: Insurance expired')), findsOneWidget);
        expect(_inCard('v4', find.text("The owner's documents for this vehicle were not approved. Ask the owner to upload them again.")),
            findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle-upload-again-v4')), findsNothing);
        expect(_activate(tester, 'v4').onPressed, isNull);

        // A tap on the disabled button sends nothing.
        await tester.tap(find.byKey(const ValueKey('vehicle-activate-v2')), warnIfMissed: false);
        await _pumpFor(tester, 400);
        expect(_sent('POST', '/activate'), isEmpty);
      });
      await _teardown(tester);
    });

    testWidgets('rejected: red chip with the reason; Upload documents again → PUT → pending', (tester) async {
      _size(tester);
      var puts = 0;
      final rejected = _veh('v2', 'GJ05AB1234', review: 'rejected', note: 'RC photo is blurry', docs: [
        {'type': 'rc', 'name': 'RC Book', 'frontUrl': '/api/files/private/rc1.jpg', 'number': 'RC12345'},
        {'type': 'insurance', 'name': 'Vehicle Insurance', 'frontUrl': '/api/files/private/in1.jpg', 'number': 'POL1',
          'expiry': '2026-01-01T18:29:59.999Z'},
      ]);
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/vehicles')) return _json(_list([_veh('v1', 'RJ19AB1234', active: true), rejected]));
        if (_is(r, 'PUT', '/auth/driver/vehicles/v2')) {
          puts++;
          if (puts == 1) {
            return _json({'error': 'Upload these documents: Vehicle Insurance', 'code': 'DOCS_REQUIRED',
              'missing': [{'type': 'insurance', 'name': 'Vehicle Insurance'}]}, 400);
          }
          return _json(_list([_veh('v1', 'RJ19AB1234', active: true), _veh('v2', 'GJ05AB1234', review: 'pending')]));
        }
        return null;
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester);

        expect(find.byKey(const ValueKey('vehicle-rejected-chip-v2')), findsOneWidget);
        expect(_inCard('v2', find.text('Not approved')), findsOneWidget);
        expect(_inCard('v2', find.text('Reason: RC photo is blurry')), findsOneWidget);
        expect(_activate(tester, 'v2').onPressed, isNull);

        await tester.ensureVisible(find.byKey(const ValueKey('vehicle-upload-again-v2')));
        await tester.tap(find.byKey(const ValueKey('vehicle-upload-again-v2')));
        await _pumpFor(tester, 1000);
        expect(find.byType(VehicleDocsResubmitPage), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle-resubmit-reason')), findsOneWidget);
        expect(find.text('RC photo is blurry'), findsOneWidget);
        // Filled in from before; the insurance expired, so it is asked again.
        expect(find.descendant(of: find.byKey(const ValueKey('vehicle_doc_state_rc')), matching: find.text('Uploaded')), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('vehicle_doc_state_insurance')), matching: find.text('Required')),
            findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('vehicle-resubmit-send')));
        await _pumpFor(tester, 800);
        expect(find.byKey(const ValueKey('vehicle_docs_required')), findsOneWidget);
        expect(find.text('Upload these documents to send this vehicle for approval'), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('vehicle_doc_state_insurance')), matching: find.text('Missing')),
            findsOneWidget);
        expect(find.byType(VehicleDocsResubmitPage), findsOneWidget, reason: 'stays to fix it');
        final body = _bodyOf(_sent('PUT', '/auth/driver/vehicles/v2').single);
        expect(body, {
          'documents': [
            {'type': 'rc', 'name': 'RC Book', 'frontUrl': 'https://goracabs.com/api/files/private/rc1.jpg', 'number': 'RC12345'},
          ],
        });

        await tester.tap(find.byKey(const ValueKey('vehicle-resubmit-send')));
        await _pumpFor(tester, 1200);
        expect(_sent('PUT', '/auth/driver/vehicles/v2'), hasLength(2));
        expect(find.byType(VehicleDocsResubmitPage), findsNothing);
        expect(find.byType(MyVehiclesPage), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle-pending-chip-v2')), findsOneWidget, reason: 'pending again');
        expect(find.byKey(const ValueKey('vehicle-rejected-chip-v2')), findsNothing);
        expect(find.text('Documents sent. Gora will check them and let you know.'), findsOneWidget);
        expect(_activate(tester, 'v2').onPressed, isNull);
      });
      await _teardown(tester);
    });

    testWidgets('upload again on a vehicle approved meanwhile (409 VEHICLE_ALREADY_APPROVED): said so, list reloaded', (tester) async {
      _size(tester);
      var approved = false;
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/vehicles')) {
          return _json(_list([
            _veh('v1', 'RJ19AB1234', active: true),
            _veh('v2', 'GJ05AB1234', review: approved ? 'approved' : 'rejected', note: 'Blurry'),
          ]));
        }
        if (_is(r, 'PUT', '/auth/driver/vehicles/v2')) {
          approved = true;
          return _json({'error': 'This vehicle is already approved.', 'code': 'VEHICLE_ALREADY_APPROVED'}, 409);
        }
        return null;
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester);
        await tester.ensureVisible(find.byKey(const ValueKey('vehicle-upload-again-v2')));
        await tester.tap(find.byKey(const ValueKey('vehicle-upload-again-v2')));
        await _pumpFor(tester, 1000);
        await tester.tap(find.byKey(const ValueKey('vehicle-resubmit-send')));
        await _pumpFor(tester, 1200);
        expect(find.byType(VehicleDocsResubmitPage), findsNothing);
        expect(find.text('This vehicle is already approved.'), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle-review-v2')), findsNothing);
        expect(_activate(tester, 'v2').onPressed, isNotNull);
      });
      await _teardown(tester);
    });

    testWidgets('add: the phone says it was sent for approval (not the server text); the new vehicle is pending', (tester) async {
      _size(tester);
      var adds = 0;
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/vehicles')) {
          return _json(_list([
            _veh('v1', 'RJ19AB1234', active: true, type: 'Bike'),
            if (adds > 0) _veh('v9', 'RJ14ZZ0001', type: 'Bike', review: 'pending'),
          ]));
        }
        if (_is(r, 'POST', '/auth/driver/vehicles')) {
          adds++;
          return _json({
            'success': true,
            'vehicle': _veh('v9', 'RJ14ZZ0001', type: 'Bike', review: 'pending'),
            'message': 'SERVER TEXT: sent for approval',
            ..._list([_veh('v1', 'RJ19AB1234', active: true, type: 'Bike'), _veh('v9', 'RJ14ZZ0001', type: 'Bike', review: 'pending')]),
          }, 201);
        }
        return null;
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('vehicle-add')));
        await _pumpFor(tester, 1000);
        expect(find.byType(VehicleSelectionPage), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('vehicle_category_bike')));
        await _pumpFor(tester, 300);
        await tester.tap(find.text('Continue'));
        await _pumpFor(tester, 1000);
        expect(find.byType(VehicleDetailsPage), findsOneWidget);
        await tester.enterText(find.byType(TextFormField).at(0), 'Hero Splendor');
        await tester.enterText(find.byType(TextFormField).at(1), 'RJ14ZZ0001');
        await tester.tap(find.byType(DropdownButtonFormField<int>));
        await _pumpFor(tester, 500);
        await tester.tap(find.text('${DateTime.now().year - 1}').last);
        await _pumpFor(tester, 500);
        await tester.tap(find.text('Add vehicle'));
        await _pumpFor(tester, 1500);

        expect(adds, 1);
        expect(find.byType(MyVehiclesPage), findsOneWidget);
        expect(find.byType(VehicleDetailsPage), findsNothing);
        expect(find.text('Sent to Gora for approval. You can use this vehicle once its documents are approved.'), findsOneWidget);
        expect(find.textContaining('SERVER TEXT'), findsNothing, reason: 'never the server\'s English');
        expect(find.text('Vehicle added. Tap "Set active" to drive it.'), findsNothing, reason: 'it cannot be set active yet');
        expect(find.byKey(const ValueKey('vehicle-pending-chip-v9')), findsOneWidget);
        expect(_activate(tester, 'v9').onPressed, isNull);
      });
      await _teardown(tester);
    });

    testWidgets('Set active refused with 409 VEHICLE_NOT_APPROVED: the phone\'s words, then the list again', (tester) async {
      _size(tester);
      var gets = 0;
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/vehicles')) {
          gets++;
          return _json(_list([_veh('v1', 'RJ19AB1234', active: true), _veh('v2', 'GJ05AB1234', review: gets > 1 ? 'pending' : null)]));
        }
        if (_is(r, 'POST', '/auth/driver/vehicles/v2/activate')) {
          return _json({'error': 'SERVER TEXT: not approved', 'code': 'VEHICLE_NOT_APPROVED', 'reviewStatus': 'pending'}, 409);
        }
        return null;
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester);
        expect(_activate(tester, 'v2').onPressed, isNotNull, reason: 'no reviewStatus: approved as far as the app knows');
        await tester.tap(find.byKey(const ValueKey('vehicle-activate-v2')));
        await _pumpFor(tester, 800);
        expect(_sent('POST', '/auth/driver/vehicles/v2/activate'), hasLength(1));
        expect(find.text('This vehicle is waiting for approval. You can use it once Gora approves its documents.'), findsOneWidget);
        expect(find.textContaining('SERVER TEXT'), findsNothing);
        expect(gets, 2, reason: 'the list is loaded again');
        expect(find.byKey(const ValueKey('vehicle-pending-chip-v2')), findsOneWidget);
        expect(_activate(tester, 'v2').onPressed, isNull);
      });
      await _teardown(tester);
    });

    test('409 VEHICLE_NOT_APPROVED texts by reviewStatus, in Hindi too', () {
      expect(vehicleNotApprovedText('pending'), 'This vehicle is waiting for approval. You can use it once Gora approves its documents.');
      expect(vehicleNotApprovedText('rejected'), 'This vehicle was not approved. Upload its documents again to send it for approval.');
      expect(vehicleNotApprovedText(null), vehicleNotApprovedText('pending'));
      expect(vehicleNotApprovedText('rejected', owned: false),
          "The owner's documents for this vehicle were not approved. Ask the owner to upload them again.");
      expect(vehicleNotApprovedText('pending', owned: false), vehicleNotApprovedText('pending'));
      L10n.debugSet('hi');
      expect(vehicleNotApprovedText('pending'), startsWith('यह गाड़ी अप्रूवल का इंतज़ार कर रही है।'));
      expect(vehicleNotApprovedText('rejected'), startsWith('यह गाड़ी अप्रूव नहीं हुई।'));
    });

    test('GO refused with 409 VEHICLE_NOT_APPROVED: a vehicle refusal (My vehicles offered), the phone\'s words', () {
      final pending = {'code': 'VEHICLE_NOT_APPROVED', 'reviewStatus': 'pending', 'error': 'SERVER TEXT', '_status': 409};
      final rejected = {...pending, 'reviewStatus': 'rejected'};
      expect(vehicleOnlineRefusal(pending), 'VEHICLE_NOT_APPROVED');
      expect(goOnlineRefusedText(pending),
          "Your active vehicle is waiting for Gora's approval. Choose an approved vehicle in My vehicles, or go online once it is approved.");
      expect(goOnlineRefusedText(rejected),
          'Your active vehicle was not approved by Gora. Open My vehicles to see why, or choose another vehicle.');
      L10n.debugSet('hi');
      expect(goOnlineRefusedText(rejected), contains('"मेरी गाड़ियाँ"'));
      expect(goOnlineRefusedText(pending), isNot(contains('SERVER TEXT')));
    });

    testWidgets('Hindi: the chips, the reason and the button', (tester) async {
      _size(tester);
      L10n.debugSet('hi');
      _api = (r) => _is(r, 'GET', '/auth/driver/vehicles')
          ? _json(_list([
              _veh('v1', 'RJ19AB1234', active: true),
              _veh('v2', 'GJ05AB1234', review: 'pending'),
              _veh('v3', 'GJ01EF9012', review: 'rejected', note: 'RC photo is blurry'),
            ]))
          : null;
      await _withApi(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester);
        expect(_inCard('v2', find.text('अप्रूवल बाकी')), findsOneWidget);
        expect(_inCard('v2', find.text('Gora के इस गाड़ी के डॉक्यूमेंट अप्रूव करते ही आप इसे चला सकेंगे।')), findsOneWidget);
        expect(_inCard('v3', find.text('अप्रूव नहीं हुई')), findsOneWidget);
        expect(_inCard('v3', find.text('कारण: RC photo is blurry')), findsOneWidget);
        expect(_inCard('v3', find.text('डॉक्यूमेंट फिर से अपलोड करें')), findsOneWidget);
        expect(find.text('Approval pending'), findsNothing);
        expect(find.text('Not approved'), findsNothing);
        expect(find.text('Upload documents again'), findsNothing);
      });
      await _teardown(tester);
    });
  });

  // ══ The push ═════════════════════════════════════════════════════════════
  group('push vehicle_review', () {
    test('opens My vehicles', () {
      final data = {'type': 'vehicle_review', 'vehicleId': 'v2', 'status': 'approved'};
      expect(routeForPush(data), MyVehiclesPage.route);
      expect(pushTargetFor(data), const PushTarget('route', MyVehiclesPage.route));
      expect(pushTargetFor({...data, 'status': 'rejected'}), const PushTarget('route', MyVehiclesPage.route));
    });

    testWidgets('a tap opens My vehicles; a tap while it is open loads the list again', (tester) async {
      _size(tester);
      var gets = 0;
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/vehicles')) {
          gets++;
          return _json(_list([_veh('v1', 'RJ19AB1234', active: true), _veh('v2', 'GJ05AB1234', review: gets > 1 ? 'approved' : 'pending')]));
        }
        return null;
      };
      final home = Object();
      await _withApi(() async {
        await tester.pumpWidget(_app(const Scaffold(body: Text('home')), navigatorKey: Session.navigatorKey));
        PushOpen.homeReady(home);
        PushOpen.open({'type': 'vehicle_review', 'vehicleId': 'v2', 'status': 'approved'});
        await _pumpFor(tester, 1000);
        expect(find.byType(MyVehiclesPage), findsOneWidget);
        expect(gets, 1);
        expect(find.byKey(const ValueKey('vehicle-pending-chip-v2')), findsOneWidget);

        // Approved while the page is open: the same page, its list again.
        PushOpen.open({'type': 'vehicle_review', 'vehicleId': 'v2', 'status': 'approved'});
        await _pumpFor(tester, 800);
        expect(find.byType(MyVehiclesPage), findsOneWidget, reason: 'not a second copy');
        expect(gets, 2);
        expect(find.byKey(const ValueKey('vehicle-review-v2')), findsNothing);
        expect(_activate(tester, 'v2').onPressed, isNotNull);
      });
      PushOpen.homeGone(home);
      await _teardown(tester);
    });

    testWidgets('the notification in the list (source vehicle_review) opens My vehicles too', (tester) async {
      _size(tester);
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/notifications')) {
          return _json({'notifications': [
            {'id': 'n1', 'title': 'Vehicle approved', 'body': 'GJ05AB1234 is approved', 'type': 'personal', 'source': 'vehicle_review',
              'sentAt': DateTime.now().toIso8601String()},
            {'id': 'n2', 'title': 'Welcome', 'body': 'Hello', 'type': 'broadcast'},
          ]});
        }
        if (_is(r, 'GET', '/auth/driver/vehicles')) return _json(_list([_veh('v1', 'RJ19AB1234', active: true)]));
        return null;
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const NotificationPage()));
        await _pumpFor(tester, 400);
        expect(find.byKey(const ValueKey('notif_vehicles_n2')), findsNothing, reason: 'only the review is a link');
        await tester.tap(find.byKey(const ValueKey('notif_vehicles_n1')));
        await _pumpFor(tester, 800);
      });
      expect(find.byType(MyVehiclesPage), findsOneWidget);
      await _teardown(tester);
    });
  });
}
