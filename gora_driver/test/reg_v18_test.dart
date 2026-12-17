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
import 'package:gora_driver/features/account/pages/face_reverify_page.dart';
import 'package:gora_driver/features/account/pages/face_single_capture_page.dart';
import 'package:gora_driver/features/account/pages/settings_page.dart';
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/onboarding/language_pick_page.dart';
import 'package:gora_driver/features/onboarding/onboarding_page.dart';
import 'package:gora_driver/features/registration/face_consent.dart';
import 'package:gora_driver/features/registration/face_capture_page.dart';
import 'package:gora_driver/features/registration/kyc_pending_page.dart';
import 'package:gora_driver/features/registration/vehicle_details_page.dart';
import 'package:gora_driver/features/registration/vehicle_selection_page.dart';
import 'package:gora_driver/features/ride/widgets/face_camera_view.dart';
import 'package:gora_driver/features/splash/splash_page.dart';
import 'package:gora_driver/features/vehicles/my_vehicles_page.dart';
import 'package:gora_driver/features/vehicles/vehicles_api.dart';
import 'package:gora_driver/l10n/hi_reg.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/face_service.dart';

// v1.8 (items 13, 14, 26):
//   13 — first-run language picker (once per install), Settings → Language and
//        Settings → Appearance (Light / Dark / Same as phone);
//   14 — ONE front-facing selfie instead of four poses, with a liveness-lite
//        check (one face, straight, centred, close enough, eyes open), for
//        registration and re-verification; the server contract is unchanged;
//   26 — My vehicles: list, set active, delete, add (category → tier picker
//        and details form), 409 VEHICLE_ON_OTHER_ACCOUNT, the "someone tried
//        to add your vehicle" alert. The server side (migration, dispatch
//        fields, duplicate + notification) is covered by the node test
//        driver-vehicles-v18-test.js.

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
http.Response? Function(http.Request req) _api = (_) => null;
MockClient get _client => MockClient((req) async {
      _calls.add(req);
      return _api(req) ?? _base(req) ?? _json({});
    });

const _types = [
  {'_id': 'bike', 'name': 'Bike', 'capacity': 1, 'services': ['taxi'], 'isActive': true, 'category': 'bike', 'categoryLabel': 'Bike', 'rank': 1},
  {'_id': 'cab', 'name': 'Cab', 'capacity': 4, 'services': ['taxi'], 'isActive': true, 'category': 'cab', 'categoryLabel': 'Cab', 'rank': 1},
  {'_id': 'sedan', 'name': 'Prime Sedan', 'capacity': 4, 'services': ['taxi'], 'isActive': true, 'category': 'cab', 'categoryLabel': 'Cab', 'rank': 2,
    'requirements': {'minModelYear': 2019}, 'requirementsText': '2019 or newer'},
];

http.Response? _base(http.Request r) {
  final p = r.url.path;
  if (p.endsWith('/vehicles/types')) return _json({'types': _types});
  if (p.endsWith('/document-types')) return _json({'documents': []});
  if (p.endsWith('/upload')) return _json({'url': '/api/files/face-qa.jpg'});
  return null;
}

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

final _nav = GlobalKey<NavigatorState>();

/// The real route table and providers, rebuilt on a language change like
/// lib/app/app.dart, with [home] as the first route.
Widget _app(Widget home, {Object? args, DriverProvider? dp, ThemeProvider? tp}) => MultiProvider(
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
              navigatorKey: _nav,
              theme: AppTheme.light,
              darkTheme: AppTheme.dark,
              themeMode: theme.mode,
              routes: {...AppRoutes.routes},
              initialRoute: '/v18',
              onGenerateInitialRoutes: (name) => [
                MaterialPageRoute(settings: RouteSettings(name: name, arguments: args), builder: (_) => home),
              ],
            ),
          ),
        ),
      ),
    );

/// A page that reads one string and does not listen to the language: it is
/// only redrawn by rebuildAllForLanguage.
class _Probe extends StatelessWidget {
  const _Probe();
  @override
  Widget build(BuildContext context) => Scaffold(body: Center(child: Text('My vehicles'.tr, key: const ValueKey('probe'))));
}

// ── face helpers ─────────────────────────────────────────────────────────────
const _img = Size(480, 640);
final _vec = List<double>.generate(20, (i) => (i - 10) / 10);
FaceShot _shot({
  int faces = 1,
  double yaw = 2,
  double pitch = 1,
  double? leftEye = 0.95,
  double? rightEye = 0.93,
  Rect box = const Rect.fromLTWH(140, 180, 200, 260),
  Size? image = _img,
  List<double>? vector,
  bool noVector = false,
}) =>
    FaceShot(
      faces: faces,
      yaw: yaw,
      pitch: pitch,
      leftEyeOpen: leftEye,
      rightEyeOpen: rightEye,
      box: box,
      image: image,
      vector: noVector ? null : (vector ?? _vec),
    );

int _captures = 0;
int _analyses = 0;
List<FaceShot> _shots = [];
void _fakeCamera() {
  _captures = 0;
  _analyses = 0;
  FaceCameraView.debugCapture = () async {
    _captures++;
    return XFile.fromData(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]), name: 'face.jpg', path: 'face.jpg');
  };
  FaceService.analyzerOverride = (path) async => _shots[(_analyses++).clamp(0, _shots.length - 1)];
}

// ── vehicles helpers ─────────────────────────────────────────────────────────
Map<String, dynamic> _veh(String id, String plate, {bool active = false, String type = 'Cab', String model = 'Swift', int year = 2019}) => {
      'id': id, 'vehicleTypeId': type.toLowerCase(), 'vehicleTypeName': type, 'model': model, 'year': year,
      'registrationNumber': plate, 'active': active, 'source': 'app', 'addedAt': '2026-11-20T10:00:00.000Z',
      'vehicleType': {'_id': type.toLowerCase(), 'name': type},
    };
Map<String, dynamic> _list(List<Map<String, dynamic>> v, {List alerts = const [], bool onRide = false}) =>
    {'vehicles': v, 'activeVehicleId': v.where((x) => x['active'] == true).map((x) => x['id']).firstOrNull,
      'alerts': alerts, 'onRide': onRide, 'maxVehicles': 10};

void main() {
  setUp(() {
    _calls.clear();
    _api = (_) => null;
    L10n.debugSet('en');
    AppColors.dark = false;
    FaceCameraView.debugCapture = null;
    FaceService.analyzerOverride = null;
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null,
    );
  });
  tearDown(() {
    L10n.debugSet('en');
    AppColors.dark = false;
    FaceCameraView.debugCapture = null;
    FaceService.analyzerOverride = null;
  });

  // ══ 13. Language ═════════════════════════════════════════════════════════
  group('13 first-run language picker', () {
    testWidgets('fresh install: the picker comes before onboarding; Hindi applies at once and is saved', (tester) async {
      _size(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const SplashPage()));
        await _pumpFor(tester, 3000);
        expect(find.byType(LanguagePickPage), findsOneWidget);
        expect(find.byType(OnboardingPage), findsNothing);
        expect(find.byKey(const ValueKey('lang-en')), findsOneWidget);
        expect(find.byKey(const ValueKey('lang-hi')), findsOneWidget);
        expect(find.byType(BackButton), findsNothing, reason: 'first step: nothing to go back to');
        expect(find.text('Choose your language'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('lang-hi')));
        await _pumpFor(tester, 400);
        expect(L10n.code, 'hi');
        expect(find.text('अपनी भाषा चुनें'), findsOneWidget, reason: 'the page itself switches to Hindi');
        expect(find.text('आगे बढ़ें'), findsOneWidget, reason: 'Continue (hiCore)');

        await tester.tap(find.byKey(const ValueKey('lang-continue')));
        await _pumpFor(tester, 800);
        expect(find.byType(OnboardingPage), findsOneWidget);
        expect(find.text('Gora के साथ गाड़ी चलाएँ'), findsOneWidget, reason: 'onboarding in Hindi');
        expect(find.text('अगला'), findsOneWidget);
        final p = await SharedPreferences.getInstance();
        expect(p.getBool(FirstRunLanguage.key), isTrue);
        expect(p.getString('app_lang'), 'hi');
      }, () => _client);
      await _teardown(tester);
    });

    testWidgets('next launch: never asked again — straight to onboarding', (tester) async {
      _size(tester);
      SharedPreferences.setMockInitialValues({FirstRunLanguage.key: true});
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const SplashPage()));
        await _pumpFor(tester, 3000);
        expect(find.byType(OnboardingPage), findsOneWidget);
        expect(find.byType(LanguagePickPage), findsNothing);
      }, () => _client);
      await _teardown(tester);
    });

    testWidgets('Continue without a tap keeps English and is remembered', (tester) async {
      _size(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const SplashPage()));
        await _pumpFor(tester, 3000);
        await tester.tap(find.byKey(const ValueKey('lang-continue')));
        await _pumpFor(tester, 800);
        expect(find.byType(OnboardingPage), findsOneWidget);
        expect(L10n.code, 'en');
        expect(find.text('Next'), findsOneWidget);
        expect(await FirstRunLanguage.needed(), isFalse);
      }, () => _client);
      await _teardown(tester);
    });

    testWidgets('a signed-in driver goes to their screen, not the picker', (tester) async {
      _size(tester);
      SharedPreferences.setMockInitialValues({'driver_token': 't'});
      _api = (r) => _is(r, 'GET', '/auth/driver/profile')
          ? _json({'driver': {'_id': 'd1', 'status': 'pending', 'registrationStep': 'submitted'}})
          : null;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const SplashPage()));
        await _pumpFor(tester, 3000);
        expect(find.byType(KycPendingPage), findsOneWidget);
        expect(find.byType(LanguagePickPage), findsNothing);
      }, () => _client);
      await _teardown(tester);
    });
  });

  group('13 Settings → Language and Appearance', () {
    testWidgets('Language from Settings: saves, returns, and every screen below redraws in Hindi', (tester) async {
      _size(tester);
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const _Probe()));
        await tester.pump();
        expect(find.text('My vehicles'), findsOneWidget);
        _nav.currentState!.pushNamed(SettingsPage.route);
        await _pumpFor(tester, 600);
        expect(find.descendant(of: find.byKey(const ValueKey('settings-language')), matching: find.text('English')), findsOneWidget,
            reason: 'the current language under "App language"');

        await tester.tap(find.byKey(const ValueKey('settings-language')));
        await _pumpFor(tester, 600);
        expect(find.byType(LanguagePickPage), findsOneWidget);
        expect(find.byType(BackButton), findsOneWidget, reason: 'from Settings it has a back button');
        await tester.tap(find.byKey(const ValueKey('lang-hi')));
        await _pumpFor(tester, 800);

        expect(find.byType(LanguagePickPage), findsNothing, reason: 'returns to Settings');
        expect(find.byType(SettingsPage), findsOneWidget);
        expect(find.text('सेटिंग्स'), findsOneWidget);
        expect(find.text('भाषा बदल दी गई'), findsOneWidget, reason: 'Language changed (hiCore)');
        expect(find.descendant(of: find.byKey(const ValueKey('settings-language')), matching: find.text('हिंदी')), findsOneWidget);
        final p = await SharedPreferences.getInstance();
        expect(p.getString('app_lang'), 'hi');
        expect(p.getBool(FirstRunLanguage.key), isTrue, reason: 'a choice made in Settings also ends the first-run step');

        _nav.currentState!.pop();
        await _pumpFor(tester, 600);
        expect(find.text('मेरी गाड़ियाँ'), findsOneWidget, reason: 'a screen that was already open is redrawn too');
      }, () => _client);
      await _teardown(tester);
    });

    testWidgets('Appearance: Light / Dark / Same as phone (follows the phone live)', (tester) async {
      _size(tester);
      final tp = ThemeProvider();
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const SettingsPage(), tp: tp));
        await _pumpFor(tester, 300);
        expect(find.byKey(const ValueKey('theme-light')), findsOneWidget);
        expect(find.byKey(const ValueKey('theme-dark')), findsOneWidget);
        expect(find.byKey(const ValueKey('theme-system')), findsOneWidget);
        expect(tp.choice, ThemeMode.light);

        await tester.tap(find.byKey(const ValueKey('theme-dark')));
        await _pumpFor(tester, 300);
        expect(tp.choice, ThemeMode.dark);
        expect(tp.isDark, isTrue);
        expect(AppColors.dark, isTrue);
        expect(Theme.of(tester.element(find.byType(SettingsPage))).brightness, Brightness.dark);
        var p = await SharedPreferences.getInstance();
        expect(p.getString('driver_theme_mode'), 'dark');
        expect(p.getBool('driver_dark'), isTrue, reason: 'the older flag is still written');

        tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        await tester.ensureVisible(find.byKey(const ValueKey('theme-system')));
        await tester.tap(find.byKey(const ValueKey('theme-system')));
        await _pumpFor(tester, 300);
        expect(tp.choice, ThemeMode.system);
        expect(tp.isDark, isFalse, reason: 'phone is light');
        expect(AppColors.dark, isFalse);
        expect(tp.mode, ThemeMode.light, reason: 'the resolved look, never ThemeMode.system');

        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        await _pumpFor(tester, 300);
        expect(tp.isDark, isTrue, reason: 'phone switched to dark → the app follows');
        expect(AppColors.dark, isTrue);
        expect(Theme.of(tester.element(find.byType(SettingsPage))).brightness, Brightness.dark);
        p = await SharedPreferences.getInstance();
        expect(p.getString('driver_theme_mode'), 'system');

        await tester.tap(find.byKey(const ValueKey('theme-light')));
        await _pumpFor(tester, 300);
        expect(tp.isDark, isFalse, reason: 'Light ignores the dark phone');
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        await _pumpFor(tester, 200);
        expect(tp.isDark, isFalse);
      }, () => _client);
      await _teardown(tester);
    });

    testWidgets('saved choices load back; an old dark-mode switch is kept', (tester) async {
      SharedPreferences.setMockInitialValues({'driver_dark': true});
      final old = ThemeProvider();
      await tester.pump(const Duration(milliseconds: 50));
      expect(old.choice, ThemeMode.dark);
      expect(old.isDark, isTrue);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      SharedPreferences.setMockInitialValues({'driver_theme_mode': 'system', 'driver_dark': false});
      final sys = ThemeProvider();
      await tester.pump(const Duration(milliseconds: 50));
      expect(sys.choice, ThemeMode.system);
      expect(sys.isDark, isTrue);
      old.dispose();
      sys.dispose();
    });

    testWidgets('Settings → My vehicles opens the vehicles page', (tester) async {
      _size(tester);
      _api = (r) => _is(r, 'GET', '/auth/driver/vehicles') ? _json(_list([_veh('v1', 'RJ19AB1234', active: true)])) : null;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const SettingsPage()));
        await _pumpFor(tester, 300);
        await tester.tap(find.byKey(const ValueKey('settings-vehicles')));
        await _pumpFor(tester, 800);
        expect(find.byType(MyVehiclesPage), findsOneWidget);
        expect(find.text('RJ 19 AB 1234'), findsOneWidget);
      }, () => _client);
      await _teardown(tester);
    });
  });

  // ══ 14. One front-facing selfie ══════════════════════════════════════════
  group('14 single front capture — the check', () {
    test('a good front photo passes; each problem has its own reason', () {
      expect(FaceService.frontIssue(_shot()), isNull);
      expect(FaceService.frontIssue(_shot(faces: 0)), FrontFaceIssue.noFace);
      expect(FaceService.frontIssue(_shot(faces: 2)), FrontFaceIssue.manyFaces);
      expect(FaceService.frontIssue(_shot(yaw: 25)), FrontFaceIssue.notStraight, reason: 'a turned head is not a front photo');
      expect(FaceService.frontIssue(_shot(pitch: -20)), FrontFaceIssue.notStraight);
      expect(FaceService.frontIssue(_shot(box: const Rect.fromLTWH(200, 280, 60, 80))), FrontFaceIssue.tooFar);
      expect(FaceService.frontIssue(_shot(box: const Rect.fromLTWH(0, 180, 150, 220))), FrontFaceIssue.notCentred);
      expect(FaceService.frontIssue(_shot(box: const Rect.fromLTWH(140, 0, 200, 150))), FrontFaceIssue.notCentred);
      expect(FaceService.frontIssue(_shot(leftEye: 0.05)), FrontFaceIssue.eyesClosed);
      expect(FaceService.frontIssue(_shot(rightEye: 0.2)), FrontFaceIssue.eyesClosed);
      expect(FaceService.frontIssue(_shot(noVector: true)), FrontFaceIssue.unreadable);
    });

    test('unknown eye state / photo size does not block; a landscape-stored photo is measured that way', () {
      expect(FaceService.frontIssue(_shot(leftEye: null, rightEye: null)), isNull);
      expect(FaceService.frontIssue(_shot(image: null, box: const Rect.fromLTWH(0, 0, 10, 10))), isNull);
      // Stored 640 x 480 (EXIF not applied): the box is in landscape pixels.
      expect(FaceService.frontIssue(_shot(box: const Rect.fromLTWH(220, 110, 200, 260))), isNull);
    });

    test('every reason reads in Hindi', () {
      L10n.debugSet('hi');
      for (final i in FrontFaceIssue.values) {
        final t = frontFaceIssueText(i);
        expect(RegExp(r'[ऀ-ॿ]').hasMatch(t), isTrue, reason: '$i: $t');
      }
    });
  });

  group('14 registration selfie: one photo, then the vehicle step', () {
    testWidgets('one instruction, no poses; a closed-eyes shot is refused; the next good one is saved', (tester) async {
      _size(tester, const Size(411, 914));
      _fakeCamera();
      _shots = [_shot(leftEye: 0.02, rightEye: 0.04), _shot()];
      _api = (r) => _is(r, 'POST', '/auth/driver/face-signature') ? _json({'success': true}) : null;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const FaceCapturePage(), args: {'zoneId': 'z1', 'zoneName': 'Jodhpur'}));
        await _pumpFor(tester, 800);
        // 1.6.8 (C6): the consent step comes before the camera opens.
        expect(find.byKey(const ValueKey('face_shutter')), findsNothing);
        expect(find.text('What we capture'), findsOneWidget);
        expect(find.text('Step 2 of 4'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('face_consent_agree')));
        await _pumpFor(tester, 300);
        expect(find.byKey(const ValueKey('face_shutter')), findsNothing, reason: 'not before the box is ticked');
        await tester.ensureVisible(find.byKey(const ValueKey('face_consent_check')));
        await tester.tap(find.byKey(const ValueKey('face_consent_check')));
        await _pumpFor(tester, 200);
        await tester.ensureVisible(find.byKey(const ValueKey('face_consent_agree')));
        await tester.tap(find.byKey(const ValueKey('face_consent_agree')));
        await _pumpFor(tester, 800);
        expect(_captures, 0);
        expect(find.text('Look straight at the camera'), findsOneWidget);
        expect(find.textContaining('Turn'), findsNothing, reason: 'no side poses any more');
        expect(find.textContaining('Tilt'), findsNothing);
        expect(find.textContaining('of 4 ·'), findsNothing, reason: 'no "Step 1 of 4 · pose" counter');
        expect(find.text('Step 2 of 4'), findsOneWidget, reason: 'still registration step 2');

        await tester.tap(find.byKey(const ValueKey('face_shutter')));
        await _pumpFor(tester, 500);
        expect(find.text('Keep your eyes open.'), findsOneWidget);
        expect(_sent('POST', '/upload'), isEmpty);
        expect(_sent('POST', '/face-signature'), isEmpty);

        await tester.tap(find.byKey(const ValueKey('face_shutter')));
        await _pumpFor(tester, 1500);
        expect(_captures, 2, reason: 'one photo per tap — the whole check is one capture');
        expect(_analyses, 2);
        expect(_sent('POST', '/upload'), hasLength(1));
        final upload = _sent('POST', '/upload').single;
        expect(upload.url.queryParameters['private'], '1');
        expect(upload.url.queryParameters['purpose'], 'face');
        final sig = _sent('POST', '/auth/driver/face-signature');
        expect(sig, hasLength(1));
        final body = _bodyOf(sig.single);
        expect((body['embedding'] as List).map((e) => (e as num).toDouble()).toList(), _vec);
        expect(body['photoUrl'].toString(), contains('/api/files/face-qa.jpg'));
        expect(body['faceConsent'], isTrue, reason: 'C6');
        expect(find.byType(VehicleSelectionPage), findsOneWidget);
        expect(ModalRoute.of(tester.element(find.byType(VehicleSelectionPage)))!.settings.arguments, {'zoneId': 'z1', 'zoneName': 'Jodhpur'});
      }, () => _client);
      await _teardown(tester);
    });

    testWidgets('FACE_LOCKED (already registered) moves on without a retry loop', (tester) async {
      _size(tester, const Size(411, 914));
      _fakeCamera();
      _shots = [_shot()];
      _api = (r) => _is(r, 'POST', '/auth/driver/face-signature')
          ? _json({'error': 'Your face is already registered. Contact support to reset it.', 'code': 'FACE_LOCKED'}, 409)
          : null;
      // Consent already given on this phone: straight to the camera.
      SharedPreferences.setMockInitialValues({'face_consent_at': '2026-12-14T05:00:00.000Z'});
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const FaceCapturePage()));
        await _pumpFor(tester, 600);
        await tester.tap(find.byKey(const ValueKey('face_shutter')));
        await _pumpFor(tester, 1500);
        expect(find.byType(VehicleSelectionPage), findsOneWidget);
      }, () => _client);
      await _teardown(tester);
    });
  });

  group('14 re-verification: same single photo', () {
    testWidgets('an off-centre shot is refused, the good one is sent and clears the lock', (tester) async {
      _size(tester, const Size(411, 914));
      _fakeCamera();
      _shots = [_shot(box: const Rect.fromLTWH(0, 180, 150, 220)), _shot()];
      _api = (r) => _is(r, 'POST', '/auth/driver/face-reverify') ? _json({'matched': true, 'cleared': true}) : null;
      Object? result;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(Builder(builder: (context) => Scaffold(
              body: Center(child: ElevatedButton(
                onPressed: () async => result = await Navigator.push(context,
                    MaterialPageRoute(builder: (_) => const FaceReverifyPage(reason: 'mismatch'))),
                child: const Text('open'),
              )),
            ))));
        await tester.tap(find.text('open'));
        await _pumpFor(tester, 600);
        await tester.tap(find.text('Verify now'));
        await _pumpFor(tester, 800);
        // 1.6.8 (C6): consent first, then the camera.
        expect(find.byType(FaceConsentPage), findsOneWidget);
        expect(find.byType(FaceSingleCapturePage), findsNothing);
        await tester.scrollUntilVisible(find.byKey(const ValueKey('face_consent_check')), 200,
            scrollable: find.descendant(of: find.byType(FaceConsentPage), matching: find.byType(Scrollable)).first);
        await tester.tap(find.byKey(const ValueKey('face_consent_check')));
        await _pumpFor(tester, 200);
        await tester.ensureVisible(find.byKey(const ValueKey('face_consent_agree')));
        await tester.tap(find.byKey(const ValueKey('face_consent_agree')));
        await _pumpFor(tester, 800);
        expect(find.byType(FaceSingleCapturePage), findsOneWidget);
        expect(find.text('Verify your identity'), findsOneWidget);
        expect(find.text('Step 2 of 4'), findsNothing, reason: 'not a registration step');

        await tester.tap(find.byKey(const ValueKey('face_shutter')));
        await _pumpFor(tester, 500);
        expect(find.text('Keep your face in the middle of the oval.'), findsOneWidget);
        expect(_sent('POST', '/face-reverify'), isEmpty);

        await tester.tap(find.byKey(const ValueKey('face_shutter')));
        await _pumpFor(tester, 1500);
        final sent = _sent('POST', '/auth/driver/face-reverify');
        expect(sent, hasLength(1));
        expect((_bodyOf(sent.single)['embedding'] as List).length, 20);
        expect(_bodyOf(sent.single)['faceConsent'], isTrue, reason: 'C6');
        expect(result, isTrue, reason: 'cleared → the reverify page pops true');
      }, () => _client);
      await _teardown(tester);
    });

    testWidgets('mid-ride check: the countdown still runs out with timedOut', (tester) async {
      _size(tester, const Size(411, 914));
      _fakeCamera();
      _shots = [_shot()];
      Object? result;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(Builder(builder: (context) => Scaffold(
              body: Center(child: ElevatedButton(
                onPressed: () async => result = await Navigator.push(context, MaterialPageRoute(
                    builder: (_) => FaceSingleCapturePage(title: 'Identity check', subtitle: 'Look straight', deadlineSec: 3,
                        submit: (e, u) async => {'matched': true}))),
                child: const Text('open'),
              )),
            ))));
        await tester.tap(find.text('open'));
        await _pumpFor(tester, 300);
        expect(find.byKey(const ValueKey('face_countdown')), findsOneWidget);
        await _pumpFor(tester, 3600);
        expect(result, {'matched': false, 'timedOut': true});
      }, () => _client);
      await _teardown(tester);
    });
  });

  // ══ 26. My vehicles ══════════════════════════════════════════════════════
  group('26 My vehicles', () {
    test('parsing: active first, plates formatted, alerts read', () {
      final l = VehicleList.fromJson(_list([_veh('a', 'RJ14EF1111'), _veh('b', 'RJ19AB1234', active: true)],
          alerts: [{'type': 'claim_attempt', 'registrationNumber': 'RJ19AB1234', 'at': '2026-11-26T08:00:00Z'}], onRide: true));
      expect(l.vehicles.map((v) => v.id), ['b', 'a']);
      expect(l.active?.registrationNumber, 'RJ19AB1234');
      expect(l.alerts.single.registrationNumber, 'RJ19AB1234');
      expect(l.onRide, isTrue);
      expect(formatPlate('RJ19AB1234'), 'RJ 19 AB 1234');
      expect(formatPlate('dl1c1234'), 'DL 1 C 1234');
      expect(formatPlate('22BH1234AA'), '22BH1234AA', reason: 'BH series shown as stored');
    });

    testWidgets('list: Active badge, Set active on the others, the alert banner (dismissable)', (tester) async {
      _size(tester);
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/vehicles')) {
          return _json(_list([_veh('v1', 'RJ19AB1234', active: true), _veh('v2', 'RJ14EF1111', type: 'Prime Sedan', model: 'Dzire', year: 2021)],
              alerts: [{'type': 'claim_attempt', 'registrationNumber': 'RJ19AB1234', 'at': '2026-11-26T08:00:00Z'}]));
        }
        if (_is(r, 'POST', '/vehicles/alerts/seen')) return _json({'success': true});
        return null;
      };
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester, 800);
        expect(find.byKey(const ValueKey('vehicle-active-chip')), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('vehicle-v1')), matching: find.byKey(const ValueKey('vehicle-active-chip'))), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle-activate-v2')), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle-activate-v1')), findsNothing, reason: 'the active one has no "Set active"');
        expect(find.text('RJ 14 EF 1111'), findsOneWidget);
        expect(find.text('Dzire · 2021'), findsOneWidget);
        expect(find.textContaining('Someone tried to add your vehicle RJ 19 AB 1234 to another account'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('vehicle-alert-dismiss')));
        await _pumpFor(tester, 400);
        expect(find.textContaining('Someone tried to add your vehicle'), findsNothing);
        expect(_sent('POST', '/vehicles/alerts/seen'), hasLength(1));
      }, () => _client);
      await _teardown(tester);
    });

    testWidgets('Set active: the dispatch fields come back and the profile follows', (tester) async {
      _size(tester);
      final dp = DriverProvider()..setData({'_id': 'd1', 'vehicleRegistrationNumber': 'RJ19AB1234', 'selectedVehicleTypeName': 'Cab', 'vehicleModel': 'Swift'});
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/vehicles')) return _json(_list([_veh('v1', 'RJ19AB1234', active: true), _veh('v2', 'RJ14EF1111', type: 'Prime Sedan', model: 'Dzire')]));
        if (_is(r, 'POST', '/auth/driver/vehicles/v2/activate')) {
          return _json({'success': true,
            'driver': {'selectedVehicleTypeId': 'sedan', 'selectedVehicleTypeName': 'Prime Sedan', 'vehicleType': 'Prime Sedan',
              'vehicleNumber': 'RJ14EF1111', 'vehicleRegistrationNumber': 'RJ14EF1111', 'vehicleModel': 'Dzire', 'vehicleYear': 2019},
            ..._list([_veh('v1', 'RJ19AB1234'), _veh('v2', 'RJ14EF1111', type: 'Prime Sedan', model: 'Dzire', active: true)])});
        }
        return null;
      };
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage(), dp: dp));
        await _pumpFor(tester, 800);
        await tester.tap(find.byKey(const ValueKey('vehicle-activate-v2')));
        await _pumpFor(tester, 800);
        expect(_sent('POST', '/auth/driver/vehicles/v2/activate'), hasLength(1));
        expect(dp.vehicleNumber, 'RJ14EF1111');
        expect(dp.vehicleType, 'Prime Sedan');
        expect(dp.vehicleModel, 'Dzire');
        expect(dp.data?['_id'], 'd1', reason: 'the rest of the profile is kept');
        expect(find.text('Now driving RJ 14 EF 1111'), findsOneWidget);
        expect(find.descendant(of: find.byKey(const ValueKey('vehicle-v2')), matching: find.byKey(const ValueKey('vehicle-active-chip'))), findsOneWidget);
        expect(find.byKey(const ValueKey('vehicle-activate-v1')), findsOneWidget);
      }, () => _client);
      await _teardown(tester);
    });

    testWidgets('on a ride: switching is off with a banner; the server refusal reads in the app language', (tester) async {
      _size(tester);
      var onRide = true;
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/vehicles')) return _json(_list([_veh('v1', 'RJ19AB1234', active: true), _veh('v2', 'RJ14EF1111')], onRide: onRide));
        if (_is(r, 'POST', '/activate')) return _json({'error': 'Finish your ride before switching vehicles.', 'code': 'ON_RIDE'}, 409);
        return null;
      };
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester, 800);
        expect(find.byKey(const ValueKey('vehicle-on-ride')), findsOneWidget);
        final btn = tester.widget<OutlinedButton>(find.byKey(const ValueKey('vehicle-activate-v2')));
        expect(btn.onPressed, isNull);
        await _teardown(tester);

        // The ride started after the list loaded: the server says no.
        onRide = false;
        L10n.debugSet('hi');
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester, 800);
        await tester.tap(find.byKey(const ValueKey('vehicle-activate-v2')));
        await _pumpFor(tester, 600);
        expect(find.text('आप राइड पर हैं। राइड खत्म होने के बाद गाड़ी बदल सकते हैं।'), findsOneWidget);
      }, () => _client);
      await _teardown(tester);
    });

    testWidgets('delete: confirm, gone; the last vehicle cannot be deleted', (tester) async {
      _size(tester);
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/vehicles')) return _json(_list([_veh('v1', 'RJ19AB1234', active: true), _veh('v2', 'RJ14EF1111')]));
        if (_is(r, 'DELETE', '/auth/driver/vehicles/v2')) return _json({'success': true, ..._list([_veh('v1', 'RJ19AB1234', active: true)])});
        return null;
      };
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester, 800);
        await tester.tap(find.byKey(const ValueKey('vehicle-delete-v2')));
        await _pumpFor(tester, 400);
        expect(find.text('Delete this vehicle?'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await _pumpFor(tester, 400);
        expect(_sent('DELETE', '/vehicles/v2'), isEmpty, reason: 'cancel deletes nothing');

        await tester.tap(find.byKey(const ValueKey('vehicle-delete-v2')));
        await _pumpFor(tester, 400);
        await tester.tap(find.byKey(const ValueKey('vehicle-delete-confirm')));
        await _pumpFor(tester, 800);
        expect(_sent('DELETE', '/auth/driver/vehicles/v2'), hasLength(1));
        expect(find.byKey(const ValueKey('vehicle-v2')), findsNothing);
        expect(find.text('Vehicle deleted'), findsOneWidget);

        await tester.pump(const Duration(seconds: 5)); // snackbar away
        await tester.tap(find.byKey(const ValueKey('vehicle-delete-v1')));
        await _pumpFor(tester, 400);
        expect(find.text('Delete this vehicle?'), findsNothing, reason: 'no confirm for the last one');
        expect(find.text('You need at least one vehicle. Add another vehicle before deleting this one.'), findsOneWidget);
        expect(_sent('DELETE', '/vehicles/v1'), isEmpty);
      }, () => _client);
      await _teardown(tester);
    });

    // A Bike captain adds a second bike (Dec 2026: a vehicle of the same kind only).
    testWidgets('add: category → type → details; 409 other account shown; then added and the list reloads', (tester) async {
      _size(tester);
      var gets = 0;
      var adds = 0;
      _api = (r) {
        if (_is(r, 'GET', '/auth/driver/vehicles')) {
          gets++;
          return _json(_list([_veh('v1', 'RJ19AB1234', active: true, type: 'Bike', model: 'Pulsar'), if (adds > 1) _veh('v9', 'RJ14ZZ0001', type: 'Bike', model: 'Splendor')]));
        }
        if (_is(r, 'POST', '/auth/driver/vehicles')) {
          adds++;
          if (adds == 1) {
            return _json({'error': 'This vehicle is already registered on another account.', 'code': 'VEHICLE_ON_OTHER_ACCOUNT'}, 409);
          }
          return _json({'success': true, 'vehicle': _veh('v9', 'RJ14ZZ0001', type: 'Bike', model: 'Splendor'),
            ..._list([_veh('v1', 'RJ19AB1234', active: true, type: 'Bike', model: 'Pulsar'), _veh('v9', 'RJ14ZZ0001', type: 'Bike', model: 'Splendor')])}, 201);
        }
        return null;
      };
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const MyVehiclesPage()));
        await _pumpFor(tester, 800);
        await tester.tap(find.byKey(const ValueKey('vehicle-add')));
        await _pumpFor(tester, 1000);

        expect(find.byType(VehicleSelectionPage), findsOneWidget);
        expect(find.text('Add a vehicle'), findsOneWidget);
        expect(find.textContaining('of 4'), findsNothing, reason: 'not a registration step here');
        await tester.tap(find.byKey(const ValueKey('vehicle_category_bike')));
        await _pumpFor(tester, 300);
        await tester.tap(find.text('Continue'));
        await _pumpFor(tester, 1000);

        expect(find.byType(VehicleDetailsPage), findsOneWidget);
        expect(find.textContaining('of 4'), findsNothing);
        expect(find.text('Add vehicle'), findsOneWidget, reason: 'the CTA');
        await tester.enterText(find.byType(TextFormField).at(0), 'Hero Splendor');
        await tester.enterText(find.byType(TextFormField).at(1), 'rj19ab1234');
        await tester.tap(find.byType(DropdownButtonFormField<int>));
        await _pumpFor(tester, 500);
        await tester.tap(find.text('${DateTime.now().year - 1}').last);
        await _pumpFor(tester, 500);
        await tester.tap(find.text('Add vehicle'));
        await _pumpFor(tester, 1000);

        expect(find.byKey(const ValueKey('vehicle_other_account')), findsOneWidget);
        expect(find.byType(VehicleDetailsPage), findsOneWidget, reason: 'stays to fix the plate');
        final first = _bodyOf(_sent('POST', '/auth/driver/vehicles').first);
        expect(first, {'vehicleTypeId': 'bike', 'model': 'Hero Splendor', 'year': DateTime.now().year - 1, 'registrationNumber': 'RJ19AB1234'});
        expect(_sent('POST', '/register/vehicle'), isEmpty, reason: 'never the registration endpoint');

        await tester.enterText(find.byType(TextFormField).at(1), 'RJ14ZZ0001');
        await tester.tap(find.text('Add vehicle'));
        await _pumpFor(tester, 1500);
        expect(find.byType(MyVehiclesPage), findsOneWidget);
        expect(find.byType(VehicleDetailsPage), findsNothing);
        expect(find.byType(VehicleSelectionPage), findsNothing);
        expect(gets, 2, reason: 'the list is loaded again');
        expect(find.text('RJ 14 ZZ 0001'), findsOneWidget);
        expect(find.text('Vehicle added. Tap "Set active" to drive it.'), findsOneWidget);
        final p = await SharedPreferences.getInstance();
        expect(p.getString('reg_draft_vehicle'), isNull, reason: 'adding a vehicle writes no registration draft');
      }, () => _client);
      await _teardown(tester);
    });

    testWidgets('registration: the same plate on another account is explained, not a raw error', (tester) async {
      _size(tester);
      _api = (r) => _is(r, 'POST', '/register/vehicle')
          ? _json({'error': 'This vehicle is already registered on another account.', 'code': 'VEHICLE_ON_OTHER_ACCOUNT'}, 409)
          : null;
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const VehicleDetailsPage(), args: {'vehicle': Map<String, dynamic>.from(_types[1])}));
        await _pumpFor(tester);
        expect(find.text('Step 3 of 4'), findsOneWidget);
        await tester.enterText(find.byType(TextFormField).at(0), 'Swift');
        await tester.enterText(find.byType(TextFormField).at(1), 'RJ19AB1234');
        await tester.tap(find.byType(DropdownButtonFormField<int>));
        await _pumpFor(tester, 500);
        await tester.tap(find.text('${DateTime.now().year - 1}').last);
        await _pumpFor(tester, 500);
        await tester.tap(find.text('Continue'));
        await _pumpFor(tester, 1000);
        expect(find.byKey(const ValueKey('vehicle_other_account')), findsOneWidget);
        expect(find.text('This vehicle is on another account'), findsOneWidget);
      }, () => _client);
      await _teardown(tester);
    });
  });

  // ══ Hindi + small phones ═════════════════════════════════════════════════
  group('Hindi', () {
    test("every literal '…'.tr in the login / onboarding / registration / settings / vehicles files has Hindi", () {
      final files = <File>[
        ...Directory('lib/features/registration').listSync(recursive: true).whereType<File>(),
        ...Directory('lib/features/onboarding').listSync(recursive: true).whereType<File>(),
        ...Directory('lib/features/auth').listSync(recursive: true).whereType<File>(),
        ...Directory('lib/features/vehicles').listSync(recursive: true).whereType<File>(),
        File('lib/features/account/pages/settings_page.dart'),
        File('lib/features/account/pages/face_reverify_page.dart'),
        File('lib/features/account/pages/face_single_capture_page.dart'),
      ].where((f) => f.path.endsWith('.dart'));
      final lit = RegExp(r"""'((?:[^'\\\n]|\\.)*)'\s*\.(?:tr\b|trf\()|"((?:[^"\\\n]|\\.)*)"\s*\.(?:tr\b|trf\()""");
      final missing = <String>[];
      var n = 0;
      for (final f in files) {
        for (final line in f.readAsLinesSync()) {
          if (line.trimLeft().startsWith('//')) continue;
          for (final m in lit.allMatches(line)) {
            final key = (m.group(1) ?? m.group(2)!).replaceAll(r"\'", "'").replaceAll(r'\"', '"').replaceAll(r'\$', r'$');
            n++;
            if (!hiStrings.containsKey(key)) missing.add('${f.path}: $key');
          }
        }
      }
      expect(n, greaterThan(150));
      expect(missing, isEmpty);
    });

    test('hiReg never gives a shared (hiCore) word a different Hindi', () {
      for (final e in hiReg.entries) {
        if (hiCore.containsKey(e.key)) expect(e.value, hiCore[e.key], reason: e.key);
      }
    });

    test('no "trip" in the English or Hindi of these screens', () {
      for (final e in hiReg.entries) {
        expect(RegExp(r'\btrips?\b', caseSensitive: false).hasMatch(e.key.replaceAll('Tripura', '')), isFalse, reason: e.key);
        expect(e.value.contains('ट्रिप'), isFalse, reason: e.value);
      }
    });

    for (final dark in [false, true]) {
      testWidgets('Hindi at 320x568, text 1.3, ${dark ? 'dark' : 'light'}: no overflow on the new screens', (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        if (dark) SharedPreferences.setMockInitialValues({'driver_theme_mode': 'dark'});
        L10n.debugSet('hi');
        _api = (r) => _is(r, 'GET', '/auth/driver/vehicles')
            ? _json(_list([_veh('v1', 'RJ19AB1234', active: true, type: 'Prime SUV Extra Long', model: 'Toyota Innova Crysta'), _veh('v2', 'RJ14EF1111')],
                alerts: [{'type': 'claim_attempt', 'registrationNumber': 'RJ19AB1234', 'at': '2026-11-26T08:00:00Z'}], onRide: true))
            : null;
        final screens = <String, Widget>{
          'language': const LanguagePickPage(firstRun: true),
          'settings': const SettingsPage(),
          'vehicles': const MyVehiclesPage(),
          'face': FaceCaptureChrome(instruction: 'Look straight at the camera'.tr,
              error: frontFaceIssueText(FrontFaceIssue.noFace), onCapture: () {}),
        };
        await http.runWithClient(() async {
          for (final e in screens.entries) {
            // Unmount first: the shared navigator key would otherwise carry
            // the previous screen's routes over.
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pumpWidget(KeyedSubtree(key: ValueKey(e.key), child: _app(e.value)));
            await _pumpFor(tester, 900);
            expect(find.byType(e.value.runtimeType), findsOneWidget, reason: e.key);
            final errs = <Object>[];
            Object? x;
            while ((x = tester.takeException()) != null) {
              errs.add(x!);
            }
            expect(errs, isEmpty, reason: '${e.key}: $errs');
            if (dark) expect(AppColors.dark, isTrue);
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpWidget(KeyedSubtree(key: const ValueKey('add'), child: _app(const VehicleDetailsPage(),
              args: {'vehicle': Map<String, dynamic>.from(_types[2]), 'mode': VehicleFlowMode.add})));
          await _pumpFor(tester, 900);
          expect(tester.takeException(), isNull, reason: 'add-vehicle details');
          expect(find.text('गाड़ी की जानकारी'), findsOneWidget, reason: 'Vehicle details, in Hindi');
          expect(find.textContaining('of 4'), findsNothing);
        }, () => _client);
        await _teardown(tester);
      });
    }
  });
}
