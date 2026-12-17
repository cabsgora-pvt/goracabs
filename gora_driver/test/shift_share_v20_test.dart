import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' hide Cap;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/history/ride_fare_lines.dart';
import 'package:gora_driver/features/history/ride_record.dart';
import 'package:gora_driver/features/home/bloc/home_bloc.dart';
import 'package:gora_driver/features/home/logic/home_map_feed.dart';
import 'package:gora_driver/features/home/logic/home_sounds.dart';
import 'package:gora_driver/features/home/logic/screen_awake.dart';
import 'package:gora_driver/features/home/pages/home_page.dart';
import 'package:gora_driver/features/home/pages/map_placeholder.dart';
import 'package:gora_driver/features/registration/vehicle_details_page.dart';
import 'package:gora_driver/features/ride/logic/job_settlement.dart';
import 'package:gora_driver/features/ride/pages/collect_fare_page.dart';
import 'package:gora_driver/features/ride/pages/hire_progress_page.dart';
import 'package:gora_driver/features/ride/widgets/nav_map.dart';
import 'package:gora_driver/features/vehicles/my_vehicles_page.dart';
import 'package:gora_driver/features/vehicles/vehicles_api.dart';
import 'package:gora_driver/features/wallet/bloc/wallet_bloc.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/models/models.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/map_start.dart';
import 'package:gora_driver/services/ride_alert_service.dart';

import 'ride_shell_test.dart' as shell;
import 'package:gora_driver/services/online_seen.dart';

// ─────────────────────────────────────────────────────────────────────────────
// v2.0 driver round (the server side is goraadmin's vehicle sharing / hire
// extras / ledger types):
//   A — My vehicles: shift taxis. Share an own vehicle with a co-driver by
//       mobile number, remove one; a borrowed vehicle says whose it is and,
//       once the owner took it back, can only be deleted.
//   B — GO answered 409 VEHICLE_IN_USE / VEHICLE_SHARE_REMOVED: the server's
//       own words in a dialog with "My vehicles", not "Could not go online".
//   C — The maps open at the last GPS fix (else the zone, else India) —
//       never in Ahmedabad.
//   D — Hire: night charge, food allowance and overnight stay lines.
//   E — Wallet: fleet owner share, cancellation fee and incentive bonus rows.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
http.Response? Function(http.Request req) _api = (_) => null;
bool _is(http.Request r, String method, String pathEnd) => r.method == method && r.url.path.endsWith(pathEnd);
List<http.Request> _sent(String method, String pathEnd) => _calls.where((r) => _is(r, method, pathEnd)).toList();
Map<String, dynamic> _bodyOf(http.Request r) => jsonDecode(r.body) as Map<String, dynamic>;

// ── home state (B) ───────────────────────────────────────────────────────────
late Map<String, dynamic> _profile;
late bool _gpsOn;
const _surat = LatLng(21.1702, 72.8311);
LatLng _position = _surat;

List<Map<String, double>> _square(LatLng c, double d) => [
      {'lat': c.latitude - d, 'lng': c.longitude - d},
      {'lat': c.latitude - d, 'lng': c.longitude + d},
      {'lat': c.latitude + d, 'lng': c.longitude + d},
      {'lat': c.latitude + d, 'lng': c.longitude - d},
    ];

http.Response _base(http.Request req) {
  final p = req.url.path;
  if (p.endsWith('/auth/driver/profile')) return _json({'driver': _profile});
  if (p.endsWith('/auth/driver/wallet')) return _json({'balance': 500, 'transactions': []});
  if (p.endsWith('/rides/driver/summary')) return _json({'today': 0, 'week': 0, 'todayRides': 0, 'totalRides': 0, 'todayDistance': 0});
  if (p.endsWith('/rides/driver/active')) return _json({'ride': null});
  if (p.endsWith('/rides/driver/pending')) return _json({'rides': []});
  if (p.endsWith('/rides/driver/history')) return _json({'rides': [], 'hasMore': false});
  if (p.endsWith('/auth/driver/zone-map')) {
    return _json({'zone': {'id': 'z1', 'name': 'Surat', 'polygon': _square(_surat, 0.05)}, 'zoneName': 'Surat', 'neighbours': [], 'refreshSec': 180});
  }
  if (p.endsWith('/auth/driver/peak-areas')) return _json({'window': 'none', 'cells': [], 'cellM': 500});
  if (p.endsWith('/driver-config')) return _json({'walletBlockEnabled': true, 'maxNegativeWallet': 500});
  if (p.endsWith('/vehicles/types')) return _json({'types': _types});
  if (p.endsWith('/document-types')) return _json({'documents': []});
  if (_is(req, 'POST', '/auth/driver/online')) {
    return _json({'success': true, 'isOnline': (jsonDecode(req.body) as Map)['isOnline'] == true});
  }
  return _json({});
}

MockClient get _client => MockClient((req) async {
      _calls.add(req);
      return _api(req) ?? _base(req);
    });
Future<T> _withApi<T>(Future<T> Function() body) => http.runWithClient(body, () => _client);

Map<String, Object?> _posMap(LatLng p) => {
      'latitude': p.latitude,
      'longitude': p.longitude,
      'timestamp': DateTime.now().millisecondsSinceEpoch.toDouble(),
      'accuracy': 5.0,
      'altitude': 0.0,
      'heading': 0.0,
      'speed': 0.0,
      'speed_accuracy': 0.0,
    };

void _size(WidgetTester tester, [Size size = const Size(420, 1400)]) {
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
Widget _app(Widget home, {DriverProvider? dp, ThemeData? theme}) => MultiProvider(
      providers: [
        ChangeNotifierProvider<DriverProvider>.value(value: dp ?? DriverProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(theme: theme ?? AppTheme.light, routes: {...AppRoutes.routes}, home: home),
      ),
    );

// ── vehicles ─────────────────────────────────────────────────────────────────
const _types = [
  {'_id': 'bike', 'name': 'Bike', 'capacity': 1, 'services': ['taxi'], 'isActive': true, 'category': 'bike', 'categoryLabel': 'Bike', 'rank': 1},
  {'_id': 'cab', 'name': 'Cab', 'capacity': 4, 'services': ['taxi'], 'isActive': true, 'category': 'cab', 'categoryLabel': 'Cab', 'rank': 1},
];

Map<String, dynamic> _veh(String id, String plate,
        {bool active = false, String type = 'Cab', List<Map<String, dynamic>>? sharedWith, String? owner, bool shareActive = true}) =>
    {
      'id': id, 'vehicleTypeId': type.toLowerCase(), 'vehicleTypeName': type, 'model': 'Swift', 'year': 2019,
      'registrationNumber': plate, 'active': active, 'source': owner != null ? 'shared' : 'app', 'addedAt': '2026-11-20T10:00:00.000Z',
      'vehicleType': {'_id': type.toLowerCase(), 'name': type},
      'owned': owner == null,
      'sharedWith': owner == null ? (sharedWith ?? []) : [],
      'sharedFrom': owner == null ? null : {'id': 'o1', 'name': owner},
      'shareActive': owner == null ? true : shareActive,
    };
Map<String, dynamic> _co(String id, String name, [String phone = '98•••••10']) => {'id': id, 'name': name, 'phoneMasked': phone};
Map<String, dynamic> _list(List<Map<String, dynamic>> v) =>
    {'success': true, 'vehicles': v, 'activeVehicleId': v.where((x) => x['active'] == true).map((x) => x['id']).firstOrNull,
      'alerts': [], 'onRide': false, 'maxVehicles': 10};

Finder _inCard(String id, Finder f) => find.descendant(of: find.byKey(ValueKey('vehicle-$id')), matching: f);

void main() {
  setUp(() {
    _calls.clear();
    _api = (_) => null;
    L10n.debugSet('en');
    AppColors.dark = false;
    _gpsOn = false;
    _position = _surat;
    _profile = {'_id': 'd1', 'name': 'Suresh', 'status': 'approved', 'zoneId': 'z1', 'zoneName': 'Surat',
      'documents': [{'type': 'dl', 'status': 'verified'}], 'rating': 4.8};
    SharedPreferences.setMockInitialValues({'driver_token': 't', 'bg_location_disclosure_seen': true, 'battery_opt_asked': true});
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'), (c) async {
      switch (c.method) {
        case 'isLocationServiceEnabled':
          return _gpsOn;
        case 'checkPermission':
        case 'requestPermission':
          return 3;
        case 'getLastKnownPosition':
        case 'getCurrentPosition':
          return _gpsOn ? _posMap(_position) : null;
      }
      return null;
    });
    for (final ch in ['xyz.luan/audioplayers', 'xyz.luan/audioplayers.global', 'flutter_tts']) {
      m.setMockMethodCallHandler(MethodChannel(ch), (c) async => null);
    }
    m.setMockMethodCallHandler(const MethodChannel('flutter_foreground_task/methods'),
        (c) async => throw PlatformException(code: 'unavailable'));
    RideAlertService.startImpl = () async => true;
    RideAlertService.stopImpl = () async {};
    HomeSounds.playImpl = (a) async {};
    ScreenAwake.reset();
    ScreenAwake.setImpl = (on) async {};
  });
  tearDown(() {
    L10n.debugSet('en');
    AppColors.dark = false;
  });

  // ══ A. My vehicles: sharing ══════════════════════════════════════════════
  group('A vehicle sharing', () {
    test('parsing: owned (also with no "owned" key), co-drivers, borrowed, access removed', () {
      final old = MyVehicle.fromJson({'id': 'x', 'registrationNumber': 'RJ19AB1234'});
      expect(old.owned, isTrue, reason: 'a reply from before sharing: the driver\'s own');
      expect(old.shareActive, isTrue);
      expect(old.sharedWith, isEmpty);
      expect(old.accessRemoved, isFalse);

      final own = MyVehicle.fromJson(_veh('v1', 'RJ19AB1234', sharedWith: [_co('c1', 'Mahesh'), _co('c2', 'Kiran', '97•••••01')]));
      expect(own.owned, isTrue);
      expect(own.sharedWith.map((c) => c.name), ['Mahesh', 'Kiran']);
      expect(own.sharedWith.last.phoneMasked, '97•••••01');
      expect(own.canShareMore, isTrue);
      expect(MyVehicle.fromJson(_veh('v1', 'X', sharedWith: [_co('a', 'A'), _co('b', 'B'), _co('c', 'C')])).canShareMore, isFalse);

      final borrowed = MyVehicle.fromJson(_veh('v2', 'GJ05AB1234', owner: 'Ramesh'));
      expect(borrowed.owned, isFalse);
      expect(borrowed.sharedFromName, 'Ramesh');
      expect(borrowed.sharedFromId, 'o1');
      expect(borrowed.accessRemoved, isFalse);
      expect(borrowed.canShareMore, isFalse, reason: 'only the owner shares');
      expect(MyVehicle.fromJson(_veh('v2', 'GJ05AB1234', owner: 'Ramesh', shareActive: false)).accessRemoved, isTrue);
    });

    test('the share refusals read clearly, in Hindi too; an unknown one shows the server', () {
      expect(shareRefusalText({'code': 'DRIVER_NOT_FOUND', 'error': 'x'}), 'No Gora Captain has this number. Ask them to sign up first.');
      expect(shareRefusalText({'code': 'SELF'}), "That is your own number. Enter your co-driver's number.");
      expect(shareRefusalText({'code': 'NOT_OWNER'}), 'Only the owner can share this vehicle.');
      expect(shareRefusalText({'code': 'SHARE_LIMIT'}), 'A vehicle can be shared with up to 3 co-drivers. Remove one to add another.');
      expect(shareRefusalText({'code': 'ALREADY_SHARED'}), 'This vehicle is already shared with this driver.');
      expect(shareRefusalText({'code': 'BAD_PHONE'}), 'Enter a valid 10-digit phone number');
      expect(shareRefusalText({'code': 'CONFLICT', 'error': 'Could not share. Try again.'}), 'Could not share. Try again.');
      expect(shareRefusalText({}), 'Could not share the vehicle');
      L10n.debugSet('hi');
      expect(shareRefusalText({'code': 'SHARE_LIMIT'}), contains('3 सह-ड्राइवरों'));
      expect(shareRefusalText({'code': 'DRIVER_NOT_FOUND'}), 'इस नंबर पर कोई Gora कैप्टन नहीं है। पहले उन्हें साइन अप करने को कहें।');
    });

    test('the number: 10 digits starting 6-9; +91 / 0 dropped', () {
      expect(shareablePhone('9876543210'), '9876543210');
      expect(shareablePhone('+91 98765 43210'), '9876543210');
      expect(shareablePhone('09876543210'), '9876543210');
      expect(shareablePhone('5876543210'), isNull);
      expect(shareablePhone('98765'), isNull);
      expect(shareablePhone(''), isNull);
    });

    testWidgets('owned: co-drivers with masked numbers + share; borrowed: "Shared by"; access removed: delete only', (tester) async {
      _size(tester);
      _api = (r) => _is(r, 'GET', '/auth/driver/vehicles')
          ? _json(_list([
              _veh('v1', 'RJ19AB1234', active: true, sharedWith: [_co('c1', 'Mahesh Patel', '98•••••10')]),
              _veh('v2', 'GJ05CD5678', owner: 'Ramesh'),
              _veh('v3', 'GJ01EF9012', owner: 'Dinesh', shareActive: false),
            ]))
          : null;
      await _withApi(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester);
        // Own vehicle.
        expect(_inCard('v1', find.text('Mahesh Patel')), findsOneWidget);
        expect(_inCard('v1', find.text('98•••••10')), findsOneWidget);
        expect(_inCard('v1', find.text('CO-DRIVERS')), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle-share-v1')), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle-unshare-v1-c1')), findsOneWidget);
        expect(_inCard('v1', find.textContaining('Shared by')), findsNothing);
        // Borrowed, still shared.
        expect(_inCard('v2', find.text('Shared by Ramesh')), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle-share-v2')), findsNothing, reason: 'only the owner shares');
        expect(find.byKey(const ValueKey('vehicle-access-removed-v2')), findsNothing);
        expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('vehicle-activate-v2'))).onPressed, isNotNull);
        // Borrowed, access removed: cannot be made active, can be deleted.
        expect(_inCard('v3', find.text('Shared by Dinesh')), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle-access-removed-v3')), findsOneWidget);
        expect(find.text('Access removed by the owner'), findsOneWidget);
        expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('vehicle-activate-v3'))).onPressed, isNull);
        expect(tester.widget<IconButton>(find.byKey(const ValueKey('vehicle-delete-v3'))).onPressed, isNotNull);
      });
      await _teardown(tester);
    });

    testWidgets('share: bad number stays local; a refusal stays on the sheet; then shared and listed', (tester) async {
      _size(tester);
      var shares = 0;
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/vehicles')) return _json(_list([_veh('v1', 'RJ19AB1234', active: true)]));
        if (_is(r, 'POST', '/auth/driver/vehicles/v1/share')) {
          shares++;
          if (shares == 1) return _json({'error': 'No Gora Captain has this number.', 'code': 'DRIVER_NOT_FOUND'}, 404);
          return _json(_list([_veh('v1', 'RJ19AB1234', active: true, sharedWith: [_co('c9', 'Mahesh', '98•••••10')])]));
        }
        return null;
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('vehicle-share-v1')));
        await _pumpFor(tester, 600);
        expect(find.byType(ShareVehicleSheet), findsOneWidget);
        expect(find.text('Share with a co-driver'), findsWidgets);

        await tester.enterText(find.byKey(const ValueKey('vehicle-share-phone')), '12345');
        await tester.tap(find.byKey(const ValueKey('vehicle-share-submit')));
        await _pumpFor(tester, 300);
        expect(find.text('Enter a valid 10-digit phone number'), findsOneWidget);
        expect(_sent('POST', '/share'), isEmpty, reason: 'a bad number is not sent');

        await tester.enterText(find.byKey(const ValueKey('vehicle-share-phone')), '9876543210');
        await tester.tap(find.byKey(const ValueKey('vehicle-share-submit')));
        await _pumpFor(tester, 600);
        expect(find.byKey(const ValueKey('vehicle-share-error')), findsOneWidget);
        expect(find.text('No Gora Captain has this number. Ask them to sign up first.'), findsOneWidget);
        expect(find.byType(ShareVehicleSheet), findsOneWidget, reason: 'stays open to fix the number');
        expect(_bodyOf(_sent('POST', '/auth/driver/vehicles/v1/share').single), {'phone': '9876543210'});

        await tester.tap(find.byKey(const ValueKey('vehicle-share-submit')));
        await _pumpFor(tester, 800);
        expect(find.byType(ShareVehicleSheet), findsNothing);
        expect(_inCard('v1', find.text('Mahesh')), findsOneWidget);
        expect(find.text('Shared with Mahesh. They can now add RJ 19 AB 1234 in their app.'), findsOneWidget);
        expect(shares, 2);
      });
      await _teardown(tester);
    });

    testWidgets('three co-drivers: the limit is said, no sheet, nothing sent', (tester) async {
      _size(tester);
      _api = (r) => _is(r, 'GET', '/auth/driver/vehicles')
          ? _json(_list([_veh('v1', 'RJ19AB1234', active: true, sharedWith: [_co('a', 'A'), _co('b', 'B'), _co('c', 'C')])]))
          : null;
      await _withApi(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester);
        expect(find.text('Up to 3 co-drivers'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('vehicle-share-v1')));
        await _pumpFor(tester, 500);
        expect(find.byType(ShareVehicleSheet), findsNothing);
        expect(find.text('A vehicle can be shared with up to 3 co-drivers. Remove one to add another.'), findsOneWidget);
        expect(_sent('POST', '/share'), isEmpty);
      });
      await _teardown(tester);
    });

    testWidgets('remove a co-driver: confirm (cancel sends nothing), DELETE, gone', (tester) async {
      _size(tester);
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/vehicles')) {
          return _json(_list([_veh('v1', 'RJ19AB1234', active: true, sharedWith: [_co('c1', 'Mahesh')]), _veh('v2', 'GJ05CD5678')]));
        }
        if (_is(r, 'DELETE', '/auth/driver/vehicles/v1/share/c1')) {
          return _json(_list([_veh('v1', 'RJ19AB1234', active: true), _veh('v2', 'GJ05CD5678')]));
        }
        return null;
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('vehicle-unshare-v1-c1')));
        await _pumpFor(tester, 400);
        expect(find.text('Remove Mahesh?'), findsOneWidget);
        expect(find.text('Mahesh will no longer be able to drive RJ 19 AB 1234 on Gora.'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await _pumpFor(tester, 400);
        expect(_sent('DELETE', '/share/c1'), isEmpty);

        await tester.tap(find.byKey(const ValueKey('vehicle-unshare-v1-c1')));
        await _pumpFor(tester, 400);
        await tester.tap(find.byKey(const ValueKey('vehicle-unshare-confirm')));
        await _pumpFor(tester, 800);
        expect(_sent('DELETE', '/auth/driver/vehicles/v1/share/c1'), hasLength(1));
        expect(find.byKey(const ValueKey('vehicle-codriver-v1-c1')), findsNothing);
        expect(find.text('Co-driver removed'), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets('delete a vehicle with co-drivers: the confirm says they lose access', (tester) async {
      _size(tester);
      _api = (r) => _is(r, 'GET', '/auth/driver/vehicles')
          ? _json(_list([_veh('v1', 'RJ19AB1234', active: true), _veh('v2', 'GJ05CD5678', sharedWith: [_co('c1', 'Mahesh')])]))
          : null;
      await _withApi(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('vehicle-delete-v2')));
        await _pumpFor(tester, 400);
        expect(find.textContaining('Your co-drivers will lose access to it.'), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets('adding a plate shared with me: the hint on a refusal, then "shared by" once added', (tester) async {
      _size(tester);
      var adds = 0;
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/vehicles')) {
          return _json(_list([_veh('v1', 'RJ19AB1234', active: true, type: 'Bike'), if (adds > 1) _veh('v9', 'GJ05CD5678', owner: 'Ramesh', type: 'Bike')]));
        }
        if (_is(r, 'POST', '/auth/driver/vehicles')) {
          adds++;
          if (adds == 1) return _json({'error': 'On another account', 'code': 'VEHICLE_ON_OTHER_ACCOUNT'}, 409);
          return _json({'success': true, 'vehicle': _veh('v9', 'GJ05CD5678', owner: 'Ramesh', type: 'Bike'),
            ..._list([_veh('v1', 'RJ19AB1234', active: true, type: 'Bike'), _veh('v9', 'GJ05CD5678', owner: 'Ramesh', type: 'Bike')])}, 201);
        }
        return null;
      };
      // Batch D12: a bike rider adds another bike (a car driver adds only cars).
      await _withApi(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester);
        await tester.tap(find.byKey(const ValueKey('vehicle-add')));
        await _pumpFor(tester, 1000);
        await tester.tap(find.byKey(const ValueKey('vehicle_category_bike')));
        await _pumpFor(tester, 300);
        await tester.tap(find.text('Continue'));
        await _pumpFor(tester, 1000);
        expect(find.byType(VehicleDetailsPage), findsOneWidget);
        await tester.enterText(find.byType(TextFormField).at(0), 'Pulsar');
        await tester.enterText(find.byType(TextFormField).at(1), 'GJ05CD5678');
        await tester.tap(find.byType(DropdownButtonFormField<int>));
        await _pumpFor(tester, 500);
        await tester.tap(find.text('${DateTime.now().year - 1}').last);
        await _pumpFor(tester, 500);
        await tester.tap(find.text('Add vehicle'));
        await _pumpFor(tester, 1000);
        expect(find.byKey(const ValueKey('vehicle_other_account')), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle_other_account_share_hint')), findsOneWidget,
            reason: 'how a shift driver gets the owner\'s car');

        await tester.tap(find.text('Add vehicle'));
        await _pumpFor(tester, 1500);
        expect(find.byType(MyVehiclesPage), findsOneWidget);
        expect(find.text('Vehicle added — shared by Ramesh. Tap "Set active" to drive it.'), findsOneWidget);
        expect(_inCard('v9', find.text('Shared by Ramesh')), findsOneWidget);
      });
      await _teardown(tester);
    });

    for (final dark in [false, true]) {
      testWidgets('Hindi at 320 px, text 1.3, ${dark ? 'dark' : 'light'}: list and share sheet do not overflow', (tester) async {
        _size(tester, const Size(320, 640));
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        L10n.debugSet('hi');
        // (_app's ThemeProvider is lazy and never read here, so this holds.)
        AppColors.dark = dark;
        _api = (r) => _is(r, 'GET', '/auth/driver/vehicles')
            ? _json(_list([
                _veh('v1', 'RJ19AB1234', active: true, type: 'Prime Sedan',
                    sharedWith: [_co('c1', 'Mahesh Kumar Ramanathan Iyer'), _co('c2', 'Kiran')]),
                _veh('v3', 'GJ01EF9012', owner: 'Dineshbhai Chandrakant Patel', shareActive: false),
              ]))
            : null;
        await _withApi(() async {
          await tester.pumpWidget(_app(const MyVehiclesPage(), theme: dark ? AppTheme.dark : AppTheme.light));
          await _pumpFor(tester);
          expect(tester.takeException(), isNull);
          expect(find.text('सह-ड्राइवर के साथ शेयर करें'), findsOneWidget);
          expect(AppColors.dark, dark);
          await tester.scrollUntilVisible(find.byKey(const ValueKey('vehicle-access-removed-v3')), 200,
              scrollable: find.byType(Scrollable).first);
          await _pumpFor(tester, 300);
          expect(find.text('मालिक ने आपकी पहुँच हटा दी'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.ensureVisible(find.byKey(const ValueKey('vehicle-share-v1')));
          await _pumpFor(tester, 300);
          await tester.tap(find.byKey(const ValueKey('vehicle-share-v1')));
          await _pumpFor(tester, 600);
          expect(find.byType(ShareVehicleSheet), findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('vehicle-share-submit')));
          await _pumpFor(tester, 300);
          expect(find.text('सही 10 अंकों का मोबाइल नंबर डालें'), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
        await _teardown(tester);
      });
    }
  });

  // ══ B. Going online with a shared vehicle ═══════════════════════════════
  group('B GO refused over the vehicle', () {
    const inUse = {'error': 'RJ19AB1234 is being driven by Ramesh right now. Go online once they go offline.', 'code': 'VEHICLE_IN_USE'};
    const removed = {'error': 'The owner of RJ19AB1234 has removed your access. Choose another vehicle in My vehicles.', 'code': 'VEHICLE_SHARE_REMOVED'};

    test("the server's words for the two vehicle codes; Hindi in Hindi; others unchanged", () {
      expect(goOnlineRefusedText(Map.of(inUse)), inUse['error']);
      expect(goOnlineRefusedText(Map.of(removed)), removed['error']);
      expect(goOnlineRefusedText({'code': 'VEHICLE_IN_USE'}),
          'Another driver is online with this vehicle right now. Go online once they go offline, or switch vehicles in My vehicles.');
      expect(goOnlineRefusedText({'error': 'Zone is closed'}), 'Could not go online: Zone is closed');
      expect(vehicleOnlineRefusal(Map.of(inUse)), 'VEHICLE_IN_USE');
      expect(vehicleOnlineRefusal({'code': 'ON_RIDE'}), isNull);
      L10n.debugSet('hi');
      expect(goOnlineRefusedText(Map.of(inUse)), startsWith('इस गाड़ी के साथ अभी कोई दूसरा ड्राइवर ऑनलाइन है।'));
      expect(goOnlineRefusedText(Map.of(removed)), startsWith('मालिक ने इस गाड़ी पर आपकी पहुँच हटा दी है।'));
    });

    test('bloc: 409 VEHICLE_IN_USE keeps the driver offline, with the code', () async {
      _api = (r) => _is(r, 'POST', '/auth/driver/online') ? _json(Map.of(inUse), 409) : null;
      await _withApi(() async {
        final bloc = HomeBloc();
        bloc.add(ToggleOnlineEvent(true));
        final s = await bloc.stream.firstWhere((s) => s is GoOnlineFailedState || s is OnlineStatusChanged)
            .timeout(const Duration(seconds: 5));
        expect(s, isA<GoOnlineFailedState>());
        expect((s as GoOnlineFailedState).code, 'VEHICLE_IN_USE');
        expect(s.message, inUse['error']);
        expect(bloc.isOnline, isFalse);
        await bloc.close();
      });
    });

    Future<void> home(WidgetTester tester) async {
      _size(tester, const Size(420, 900));
      final dp = DriverProvider();
      await dp.loadProfile();
      await tester.pumpWidget(_app(const HomePage(), dp: dp));
      await _pumpFor(tester, 1200);
    }

    testWidgets('GO → a dialog with the server text (not the generic snackbar); "My vehicles" opens the list', (tester) async {
      _gpsOn = true;
      _api = (r) {
        if (_is(r, 'POST', '/auth/driver/online')) return _json(Map.of(inUse), 409);
        if (_is(r, 'GET', '/auth/driver/vehicles')) return _json(_list([_veh('v1', 'RJ19AB1234', active: true)]));
        return null;
      };
      await _withApi(() async {
        await home(tester);
        await tester.tap(find.text('GO'));
        await _pumpFor(tester, 1200);
        expect(find.byKey(const ValueKey('vehicle_online_refused')), findsOneWidget);
        expect(find.text(inUse['error']!), findsOneWidget);
        expect(find.byKey(const ValueKey('go_online_failed')), findsNothing);
        expect(find.textContaining('Could not go online'), findsNothing);
        expect(find.text("You're online"), findsNothing);
        await tester.tap(find.byKey(const ValueKey('vehicle_online_refused_vehicles')));
        await _pumpFor(tester, 1000);
        expect(find.byType(MyVehiclesPage), findsOneWidget);
      });
      await _teardown(tester);
    });

    testWidgets('reopened while online, the owner took the car back: offline, and why', (tester) async {
      _gpsOn = true;
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'driver_online': true, OnlineSeen.key: _onlineJustNow(),
        'bg_location_disclosure_seen': true, 'battery_opt_asked': true});
      _api = (r) => _is(r, 'POST', '/auth/driver/online') ? _json(Map.of(removed), 409) : null;
      await _withApi(() async {
        await home(tester);
        expect(find.byKey(const ValueKey('vehicle_online_refused')), findsOneWidget);
        expect(find.text(removed['error']!), findsOneWidget);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('driver_online'), isFalse);
        await tester.tap(find.text('OK'));
        await _pumpFor(tester, 400);
        expect(find.text("You're offline"), findsOneWidget);
      });
      await _teardown(tester);
    });

    // The home screen no longer puts a driver the server has offline back
    // online by itself (that undid the server's "an hour without a location
    // stays offline"): it says so, and GO — here from that notice — is the
    // ordinary go-online, refusals and all.
    testWidgets('online, taken offline on the server, the co-driver has the car now: said so; GO shows the refusal', (tester) async {
      _gpsOn = true;
      var onlinePosts = 0;
      _api = (r) {
        if (_is(r, 'POST', '/auth/driver/online')) {
          if ((jsonDecode(r.body) as Map)['isOnline'] != true) return _json({'success': true, 'isOnline': false});
          onlinePosts++;
          return onlinePosts == 1 ? _json({'success': true, 'isOnline': true}) : _json(Map.of(inUse), 409);
        }
        if (_is(r, 'GET', '/rides/driver/pending')) return _json({'rides': [], 'offline': true});
        return null;
      };
      await _withApi(() async {
        await home(tester);
        await tester.tap(find.text('GO'));
        await _pumpFor(tester, 1200);
        expect(find.text("You're online"), findsOneWidget);
        await _pumpFor(tester, 9000); // two feed answers say "offline" → offline here too
        expect(onlinePosts, 1, reason: 'never back online by itself');
        expect(find.byKey(const ValueKey('server_offline_dialog')), findsOneWidget);
        expect(find.text('You were taken offline. Press GO to get rides again.'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('server_offline_go')));
        await _pumpFor(tester, 1200);
        expect(onlinePosts, 2);
        expect(find.byKey(const ValueKey('vehicle_online_refused')), findsOneWidget);
        await tester.tap(find.text('OK'));
        await _pumpFor(tester, 400);
        expect(find.text("You're offline"), findsOneWidget);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('driver_online'), isFalse);
        await _pumpFor(tester, 5000);
        expect(onlinePosts, 2, reason: 'no more re-online tries once offline');
      });
      await _teardown(tester);
    });
  });

  // ══ C. Where the maps start ══════════════════════════════════════════════
  group('C map start', () {
    test('LastFix: stored, read back, throttled, junk ignored', () async {
      await LastFix.remember(21.1702, 72.8311, now: DateTime(2026, 11, 30, 10));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(LastFix.prefsKey), '21.170200,72.831100');
      // 100 m later within 2 min: kept in memory, not written again.
      await LastFix.remember(21.1711, 72.8311, now: DateTime(2026, 11, 30, 10, 1));
      expect(prefs.getString(LastFix.prefsKey), '21.170200,72.831100');
      expect(LastFix.current, const LatLng(21.1711, 72.8311));
      // 5 km away: written at once.
      await LastFix.remember(21.2152, 72.8311, now: DateTime(2026, 11, 30, 10, 1, 30));
      expect(prefs.getString(LastFix.prefsKey), '21.215200,72.831100');
      // A 0,0 "fix" is no fix.
      await LastFix.remember(0, 0, now: DateTime(2026, 11, 30, 11));
      expect(LastFix.current, const LatLng(21.2152, 72.8311));

      LastFix.resetForTest();
      SharedPreferences.setMockInitialValues({LastFix.prefsKey: '26.912400,75.787300'});
      expect(await LastFix.load(), const LatLng(26.9124, 75.7873));
      expect(LastFix.parse('abc'), isNull);
      expect(LastFix.parse('95,10'), isNull);
    });

    test('MapStart: last fix close in, else the zone centre, else all of India', () async {
      final zone = [const LatLng(26.2, 73.0), const LatLng(26.2, 73.1), const LatLng(26.4, 73.1), const LatLng(26.4, 73.0)];
      expect(MapStart.initial(), const CameraPosition(target: LatLng(22.0, 79.0), zoom: 4.5));
      final z = MapStart.initial(zone: zone);
      expect(z.target.latitude, closeTo(26.3, 1e-9));
      expect(z.target.longitude, closeTo(73.05, 1e-9));
      expect(z.zoom, 11);
      MapStart.zoneCentre = const LatLng(23.2, 72.6);
      expect(MapStart.initial(), const CameraPosition(target: LatLng(23.2, 72.6), zoom: 11));
      await LastFix.remember(21.1702, 72.8311);
      expect(MapStart.initial(zone: zone), const CameraPosition(target: LatLng(21.1702, 72.8311), zoom: 15));
    });

    Future<GoogleMap> homeMap(WidgetTester tester, {HomeMapFeed? feed}) async {
      _size(tester, const Size(400, 800));
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: MapPlaceholder(feed: feed))));
      await _pumpFor(tester, 600);
      return tester.widget<GoogleMap>(find.byType(GoogleMap));
    }

    testWidgets('home map, no GPS yet: opens at the stored fix, no vehicle drawn there', (tester) async {
      SharedPreferences.setMockInitialValues({LastFix.prefsKey: '26.912400,75.787300'});
      await LastFix.load();
      final map = await homeMap(tester);
      expect(map.initialCameraPosition, const CameraPosition(target: LatLng(26.9124, 75.7873), zoom: 15));
      expect(map.markers, isEmpty, reason: 'no made-up position for the driver');
      await _teardown(tester);
    });

    testWidgets('home map, nothing stored, the zone is known: its centre; nothing at all: India', (tester) async {
      final feed = HomeMapFeed(
        zoneMapApi: ({lat, lng}) async => {'zone': {'id': 'z1', 'name': 'Jodhpur', 'polygon': _square(const LatLng(26.24, 73.02), 0.1)}, 'neighbours': []},
        peakApi: () async => {'window': 'none', 'cells': []},
      )..start();
      final map = await homeMap(tester, feed: feed);
      expect(map.initialCameraPosition.target.latitude, closeTo(26.24, 1e-9));
      expect(map.initialCameraPosition.target.longitude, closeTo(73.02, 1e-9));
      expect(map.initialCameraPosition.zoom, MapStart.zoneZoom);
      expect(MapStart.zoneCentre, isNotNull, reason: 'the ride maps can use it too');
      await _teardown(tester);
      feed.dispose();

      MapStart.zoneCentre = null;
      final bare = await homeMap(tester);
      expect(bare.initialCameraPosition, const CameraPosition(target: MapStart.india, zoom: MapStart.indiaZoom));
      expect(bare.initialCameraPosition.target, isNot(const LatLng(23.0225, 72.5714)), reason: 'never Ahmedabad');
      await _teardown(tester);
    });

    testWidgets('a GPS fix is drawn, followed, and remembered for the next start', (tester) async {
      _gpsOn = true;
      final map = await homeMap(tester);
      expect(map.markers.single.position, _surat);
      expect(LastFix.current, _surat);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(LastFix.prefsKey), '21.170200,72.831100');
      await _teardown(tester);
    });

    testWidgets('ride map with no fix and no destination: the stored fix, not Ahmedabad', (tester) async {
      SharedPreferences.setMockInitialValues({LastFix.prefsKey: '26.912400,75.787300'});
      await LastFix.load();
      _size(tester, const Size(400, 800));
      await http.runWithClient(() async {
        await tester.pumpWidget(const MaterialApp(home: Scaffold(body: NavMapPanel(
            leg: NavLeg(label: 'Customer', destLat: null, destLng: null), height: 600))));
        await _pumpFor(tester, 600);
        expect(tester.widget<GoogleMap>(find.byType(GoogleMap)).initialCameraPosition,
            const CameraPosition(target: LatLng(26.9124, 75.7873), zoom: 15));
        LastFix.resetForTest();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(const MaterialApp(home: Scaffold(body: NavMapPanel(
            leg: NavLeg(label: 'Customer', destLat: null, destLng: null), height: 600))));
        await _pumpFor(tester, 600);
        expect(tester.widget<GoogleMap>(find.byType(GoogleMap)).initialCameraPosition,
            const CameraPosition(target: MapStart.india, zoom: MapStart.indiaZoom));
      }, () => MockClient((_) async => _json({'error': 'No route'})));
      await _teardown(tester);
    });
  });

  // ══ D. Hire extras ═══════════════════════════════════════════════════════
  group('D hire extras', () {
    Map<String, dynamic> hire([Map<String, dynamic> extra = const {}]) => {
          '_id': 'h1', 'status': 'completed', 'service': 'hire_driver', 'fare': 800, 'hireTotalHours': 8, 'hireActualHours': 10,
          'hireExtraCharge': 300, 'hireNightCharge': 250, 'hireFoodCharge': 150, 'hireOvernightCharge': 500,
          'hireFinalFare': 2000, 'totalFare': 2000, 'commissionAmount': 200, 'commissionPercent': 10, 'driverEarning': 1800,
          'hireRates': {'nightCharge': 250, 'overtimePerHour': 150, 'foodPerDay': 150, 'overnightCharge': 500},
          ...extra,
        };

    test('ride detail: night / food / overnight next to extra hours; the charges add up to the total', () {
      final lines = fareLinesOf(RideRecord(hire()));
      final labels = lines.map((l) => l.label).toList();
      expect(labels.sublist(0, 6), ['Driver for 8 h', 'Extra hours', 'Night charge', 'Food allowance', 'Overnight stay', 'Total fare']);
      num sum(FareLineKind k) => lines.where((x) => x.kind == k).fold<num>(0, (s, x) => s + x.amount);
      expect(sum(FareLineKind.charge), 2000);
      expect(sum(FareLineKind.total), 2000);
      expect(lines.firstWhere((l) => l.label == 'Overnight stay').amount, 500);

      final none = fareLinesOf(RideRecord(hire({'hireNightCharge': 0, 'hireFoodCharge': null, 'hireOvernightCharge': 0,
        'hireFinalFare': 1100, 'totalFare': 1100})));
      expect(none.map((l) => l.label), isNot(anyElement(isIn(['Night charge', 'Food allowance', 'Overnight stay']))));

      L10n.debugSet('hi');
      final hi = fareLinesOf(RideRecord(hire())).map((l) => l.label).toList();
      expect(hi, containsAll(['रात का चार्ज', 'खाने का भत्ता', 'रात रुकने का चार्ज']));
      // The invoice PDF stays English.
      expect(fareLinesOf(RideRecord(hire()), english: true).map((l) => l.label), contains('Food allowance'));
    });

    test("end bill: the booked fare leaves the extras out; every line adds up to the server's finalFare", () {
      final bill = {'finalFare': 2000, 'extraCharge': 300, 'extraHours': 2, 'nightCharge': 250, 'foodCharge': 150, 'overnightCharge': 500};
      final lines = hireFareLines(bill);
      expect(lines.map((l) => l.label), ['Booked fare', 'Overtime (2 hr)', 'Night charge', 'Food allowance', 'Overnight stay']);
      expect(lines.first.amount, 800);
      expect(lines.fold<num>(0, (s, l) => s + l.amount), 2000);
      // An older server's bill (no extras) reads as before.
      expect(hireFareLines({'finalFare': 900, 'extraCharge': 150, 'extraHours': 1}).map((l) => '${l.label} ${l.amount}'),
          ['Booked fare 750', 'Overtime (1 hr) 150']);
    });

    testWidgets('hire ended: the bill sheet shows each extra and the right booked fare', (tester) async {
      final log = <shell.ApiCall>[];
      await shell.openScreen(tester, log: log, size: const Size(400, 900),
          page: HireProgressPage(ride: shell.ride(service: 'hire_driver', status: 'ongoing',
              progress: const RideProgress(hireElapsedSec: 60))),
          override: (req) async {
            if (req.url.path.endsWith('/hire') && req.body.contains('"end"')) {
              return http.Response(jsonEncode({'success': true, 'amountDue': 2000,
                'hire': {'finalFare': 2000, 'extraCharge': 300, 'extraHours': 2, 'totalHours': 8, 'actualHours': 10,
                  'nightCharge': 250, 'foodCharge': 150, 'overnightCharge': 500}}), 200);
            }
            if (req.url.path.endsWith('/complete')) return http.Response(jsonEncode({'success': true}), 200);
            return null;
          });
      await shell.act(() async {
        await shell.swipe(tester, 'Swipe to end hire');
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(CollectFarePage), findsOneWidget);
        await tester.scrollUntilVisible(find.text('Collect Fare'), 300,
            scrollable: find.descendant(of: find.byType(CollectFarePage), matching: find.byType(Scrollable)).first);
        await tester.tap(find.text('Collect Fare'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 800));
      });
      expect(find.text('Hire Complete'), findsOneWidget);
      expect(find.text('₹800'), findsOneWidget, reason: 'booked fare without the extras');
      expect(find.text('Night charge'), findsOneWidget);
      expect(find.text('₹250'), findsOneWidget);
      expect(find.text('Food allowance'), findsOneWidget);
      expect(find.text('₹150'), findsOneWidget);
      expect(find.text('Overnight stay'), findsOneWidget);
      expect(find.text('₹500'), findsOneWidget);
      expect(find.text('₹2000'), findsOneWidget);
      await shell.teardown(tester);
    });
  });

  // ══ E. Wallet ledger types ═══════════════════════════════════════════════
  group('E ledger types', () {
    test('fleet share, cancellation fee and incentive have names (and Hindi)', () {
      expect(walletTypeLabel('fleet_share'), 'Fleet owner share');
      expect(walletTypeLabel('cancellation_fee'), 'Cancellation fee');
      expect(walletTypeLabel('incentive'), 'Incentive bonus');
      expect(walletTypeLabel('ride_earning'), 'Ride Earning', reason: 'the old ones unchanged');
      L10n.debugSet('hi');
      expect(walletTypeLabel('fleet_share'), 'फ़्लीट मालिक का हिस्सा');
      expect(walletTypeLabel('cancellation_fee'), 'रद्द करने की फ़ीस');
      expect(walletTypeLabel('incentive'), 'इंसेंटिव बोनस');
    });

    test('the wallet reads them: named, signed, with their description', () async {
      _api = (r) => _is(r, 'GET', '/auth/driver/wallet')
          ? _json({'balance': 1250, 'transactions': [
              {'_id': 't1', 'type': 'fleet_share', 'amount': -120, 'description': 'Fleet owner share for ride #A12', 'createdAt': '2026-11-30T09:00:00Z'},
              {'_id': 't2', 'type': 'cancellation_fee', 'amount': 25, 'description': 'Rider cancelled late', 'createdAt': '2026-11-30T09:10:00Z'},
              {'_id': 't3', 'type': 'incentive', 'amount': 500, 'description': '20 rides this week', 'createdAt': '2026-11-30T09:20:00Z'},
            ]})
          : null;
      await _withApi(() async {
        final bloc = WalletBloc()..add(LoadWalletEvent());
        final s = await bloc.stream.firstWhere((s) => s is WalletLoaded || s is WalletError).timeout(const Duration(seconds: 5));
        final t = (s as WalletLoaded).transactions;
        expect(t.map((x) => x.type), ['Fleet owner share', 'Cancellation fee', 'Incentive bonus']);
        expect(t.map((x) => x.amount), ['-₹120', '+₹25', '+₹500']);
        expect(t.map((x) => x.isCredit), [false, true, true]);
        expect(t.first.description, 'Fleet owner share for ride #A12');
        await bloc.close();
      });
    });
  });
}

/// Online a moment ago: 1.7.0 (fix 5) brings "online" back on reopen only if
/// the driver was online within the last 30 minutes.
int _onlineJustNow() => DateTime.now().millisecondsSinceEpoch;
