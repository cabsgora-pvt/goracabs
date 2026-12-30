import 'dart:convert';
import 'dart:io';

import 'package:camera/camera.dart' show CameraException;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart' show TaskStarter;
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/config/app_version.dart';
import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/account/pages/delete_account_page.dart';
import 'package:gora_driver/features/account/pages/legal_pages.dart';
import 'package:gora_driver/features/account/pages/settings_page.dart';
import 'package:gora_driver/features/account/pages/sos_page.dart';
import 'package:gora_driver/features/auth/pages/login_page.dart';
import 'package:gora_driver/features/history/ride_invoice.dart';
import 'package:gora_driver/features/history/ride_record.dart';
import 'package:gora_driver/features/home/logic/ride_check.dart';
import 'package:gora_driver/features/registration/document_detail_page.dart';
import 'package:gora_driver/features/registration/face_consent.dart';
import 'package:gora_driver/features/ride/logic/chat_block.dart';
import 'package:gora_driver/features/ride/pages/emergency_actions_page.dart';
import 'package:gora_driver/features/ride/pages/ride_chat_page.dart';
import 'package:gora_driver/features/ride/widgets/face_camera_view.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/alert_launch.dart';
import 'package:gora_driver/services/app_links.dart';
import 'package:gora_driver/services/app_update.dart';
import 'package:gora_driver/services/device_channel.dart';
import 'package:gora_driver/services/driver_api_service.dart';
import 'package:gora_driver/services/location_service.dart';
import 'package:gora_driver/services/lock_screen_guard.dart';
import 'package:gora_driver/services/ride_alert_service.dart';
import 'package:gora_driver/services/session.dart';
import 'package:gora_driver/services/support_contact.dart';
import 'package:gora_driver/widgets/camera_permission.dart';
import 'package:gora_driver/widgets/location_settings_dialog.dart';
import 'package:gora_driver/widgets/update_gate.dart';

import 'pdf_text.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Driver 1.6.8 — store readiness: no floating bubble, no background location,
// a foreground service that never restarts itself, the lock screen only for
// the app's own ride alert, battery settings instead of the exemption prompt,
// camera refusals explained, face consent (C6), chat report / block (C3),
// published legal pages and per-platform store links (C1), account deletion
// terms (C5), receipt vs tax invoice (C2) and truthful SOS wording (C4).
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
http.Response? Function(http.Request r) _api = (_) => null;

Future<T> _withApi<T>(Future<T> Function() body) => http.runWithClient(body, () => MockClient((r) async {
      _calls.add(r);
      return _api(r) ?? _json({'error': 'not mocked: ${r.method} ${r.url.path}'}, 404);
    }));

List<http.Request> _sent(String method, String path) =>
    _calls.where((r) => r.method == method && r.url.path.endsWith(path)).toList();

Map<String, dynamic> _body(http.Request r) => jsonDecode(r.body) as Map<String, dynamic>;

void _phone(WidgetTester tester, [Size size = const Size(420, 1400)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Widget _app(Widget home, {GlobalKey<NavigatorState>? nav}) => MultiProvider(
      providers: [
        ChangeNotifierProvider<DriverProvider>.value(value: DriverProvider()),
        ChangeNotifierProvider<ThemeProvider>.value(value: ThemeProvider()),
      ],
      child: MaterialApp(navigatorKey: nav, theme: AppTheme.light, routes: AppRoutes.routes, home: home),
    );

String _read(String path) => File(path).readAsStringSync();

/// Every `<uses-permission android:name="X" …/>` in the app's manifest, with
/// whether it is a tools:node="remove".
Map<String, String> _permissions(String xml) => {
      for (final m in RegExp(r'<uses-permission\s+([^>]*?)/>', dotAll: true).allMatches(xml))
        RegExp(r'android:name="android\.permission\.([A-Z_]+)"').firstMatch(m.group(1)!)!.group(1)!: m.group(1)!,
    };

final _device = <MethodCall>[];

void main() {
  final manifest = _read('android/app/src/main/AndroidManifest.xml');
  final kotlin = _read('android/app/src/main/kotlin/com/gora/gora_driver/MainActivity.kt');

  setUp(() {
    _calls.clear();
    _api = (_) => null;
    _device.clear();
    L10n.debugSet('en');
    AppColors.dark = false;
    AppLinks.resetForTest();
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    DriverApiService.onUnauthorized = null;
    DriverApiService.resetUnauthorized();
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('gora/device'), (c) async {
      _device.add(c);
      return null;
    });
  });
  tearDown(() {
    L10n.debugSet('en');
    AppLinks.resetForTest();
    platformName = () => Platform.isIOS ? 'ios' : 'android';
    DriverApiService.onUnauthorized = null;
  });

  // ── 1, 2, 5, 6, 15: the manifest ─────────────────────────────────────────
  group('manifest', () {
    test('the permissions the app asks for — and the ones removed from every library', () {
      final perms = _permissions(manifest);
      final kept = {for (final e in perms.entries) if (!e.value.contains('tools:node="remove"')) e.key};
      final removed = {for (final e in perms.entries) if (e.value.contains('tools:node="remove"')) e.key};
      expect(kept, {
        'INTERNET', 'ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION', 'RECORD_AUDIO', 'CAMERA',
        'FOREGROUND_SERVICE', 'FOREGROUND_SERVICE_LOCATION', 'WAKE_LOCK', 'VIBRATE', 'POST_NOTIFICATIONS',
        'USE_FULL_SCREEN_INTENT', 'READ_EXTERNAL_STORAGE',
      });
      expect(removed, {
        'ACCESS_BACKGROUND_LOCATION', 'SYSTEM_ALERT_WINDOW', 'FOREGROUND_SERVICE_SPECIAL_USE',
        'REQUEST_IGNORE_BATTERY_OPTIMIZATIONS', 'RECEIVE_BOOT_COMPLETED',
        // 1.7.0 (fix 8): merged in by Razorpay / androidx.biometric, unused.
        'NFC', 'USE_BIOMETRIC', 'USE_FINGERPRINT', 'READ_BASIC_PHONE_STATE',
      });
      expect(perms['READ_EXTERNAL_STORAGE'], contains('android:maxSdkVersion="32"'));
    });

    test('no bubble service, no specialUse; the online service is a location service that survives a swipe', () {
      expect(manifest, isNot(contains('OverlayService')));
      expect(manifest, isNot(contains('specialUse')));
      expect(manifest, isNot(contains('PROPERTY_SPECIAL_USE_FGS_SUBTYPE')));
      final service = RegExp(r'<service\s[^>]*ForegroundService"[^>]*>', dotAll: true).firstMatch(manifest)!.group(0)!;
      expect(service, contains('android:foregroundServiceType="location"'));
      // Survives a swipe from Recents (driver stays online): no stopWithTask.
      expect(service, isNot(contains('stopWithTask="true"')));
      expect(service, contains('android:exported="false"'));
      for (final r in ['RestartReceiver', 'RebootReceiver']) {
        expect(RegExp('<receiver[^>]*flutter_foreground_task\\.service\\.$r"[^>]*tools:node="remove"').hasMatch(manifest), isTrue,
            reason: '$r must be taken out of the merged manifest');
      }
    });

    test('portrait only', () {
      final activity = RegExp(r'<activity\s[^>]*\.MainActivity"[^>]*>', dotAll: true).firstMatch(manifest)!.group(0)!;
      expect(activity, contains('android:screenOrientation="portrait"'));
      expect(_read('lib/main.dart'), contains('DeviceOrientation.portraitUp'));
    });
  });

  // ── 1: no bubble anywhere ────────────────────────────────────────────────
  test('flutter_overlay_window is gone: not a dependency, not imported, no bubble files', () {
    final pubspec = _read('pubspec.yaml');
    expect(pubspec, isNot(contains('flutter_overlay_window')));
    for (final dir in ['lib', 'test']) {
      for (final f in Directory(dir).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        if (f.path.endsWith('store_ready_v168_test.dart')) continue;
        final src = f.readAsStringSync();
        expect(src.contains('flutter_overlay_window'), isFalse, reason: f.path);
        expect(src.contains('online_bubble.dart'), isFalse, reason: f.path);
        expect(src.contains('overlayMain'), isFalse, reason: f.path);
      }
    }
    expect(File('lib/widgets/online_bubble.dart').existsSync(), isFalse);
    expect(File('lib/features/home/pages/background_location_disclosure.dart').existsSync(), isFalse);
  });

  // ── 2: no background location ────────────────────────────────────────────
  group('location: while in use only', () {
    test('nothing in the app asks for "all the time"', () {
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final src = f.readAsStringSync();
        for (final bad in ['Allow all the time', 'ensureBackgroundPermission', 'backgroundLocationCheck', 'ACCESS_BACKGROUND_LOCATION"']) {
          expect(src.contains(bad), isFalse, reason: '${f.path}: $bad');
        }
      }
      expect(rideCheckStepsWithAlerts, isNot(contains('background')));
      expect(locationCheck(const LocationState(true, LocationPermission.whileInUse)).state, CheckState.pass);
    });

    test('Android is asked only after the explanation, and not at all on "Not now"', () async {
      final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'),
          (c) async => c.method == 'checkPermission' ? 0 /* denied */ : null);
      addTearDown(() => m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'), null));
      final realRequest = LocationService.requestPermissionImpl;
      addTearDown(() {
        LocationService.requestPermissionImpl = realRequest;
        LocationService.explainBeforeAsk = null;
      });
      var asked = 0;
      LocationService.requestPermissionImpl = () async {
        asked++;
        return LocationPermission.whileInUse;
      };
      var explained = 0;
      LocationService.explainBeforeAsk = () async {
        explained++;
        return false;
      };
      expect(await LocationService.requestWhileInUse(), LocationPermission.denied);
      expect((explained, asked), (1, 0), reason: '"Not now": no system prompt');
      LocationService.explainBeforeAsk = () async {
        explained++;
        return true;
      };
      expect(await LocationService.requestWhileInUse(), LocationPermission.whileInUse);
      expect((explained, asked), (2, 1));
    });

    testWidgets('the explanation is accurate: offline the map still looks up the zone; online also minimised', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ForegroundLocationExplainer())));
      const body = ForegroundLocationExplainer.body;
      expect(body, contains('online or offline'));
      expect(body, contains('look up your zone'), reason: 'offline home sends the position to /auth/driver/zone-map');
      expect(body, contains('also when the app is minimised'));
      expect(body, contains('When you are offline and the app is not on screen, your location is not used.'));
      expect(body, isNot(contains('not collected while you are offline')));
      expect(find.text('Allow location while using the app'), findsOneWidget);
      expect(hiStrings[body], isNotNull);
      expect(hiStrings['On the next screen, choose "While using the app".'], isNotNull);
    });
  });

  // ── 3: the foreground service never restarts itself ──────────────────────
  group('online service start / restart', () {
    test('starts only from the screen, with a location grant', () {
      expect(inForegroundFor(null), isTrue);
      expect(inForegroundFor(AppLifecycleState.resumed), isTrue);
      expect(inForegroundFor(AppLifecycleState.paused), isFalse);
      expect(inForegroundFor(AppLifecycleState.hidden), isFalse);
      expect(serviceStartBlocker(foreground: false, permission: LocationPermission.whileInUse), notInForegroundStartText);
      expect(serviceStartBlocker(foreground: true, permission: LocationPermission.deniedForever), locationBlockedStartText);
      expect(serviceStartBlocker(foreground: true, permission: LocationPermission.denied), locationNeededStartText);
      expect(serviceStartBlocker(foreground: true, permission: LocationPermission.whileInUse), isNull);
      expect(serviceStartBlocker(foreground: true, permission: LocationPermission.always), isNull);
      for (final t in [notInForegroundStartText, locationBlockedStartText, locationNeededStartText]) {
        expect(hiStrings[t], isNotNull, reason: t);
      }
    });

    test('a start by the system (restart / boot) or without location stops at once', () {
      expect(taskShouldStopOnStart(starter: TaskStarter.system, locationGranted: true), isTrue);
      expect(taskShouldStopOnStart(starter: TaskStarter.developer, locationGranted: false), isTrue);
      expect(taskShouldStopOnStart(starter: TaskStarter.developer, locationGranted: true), isFalse);
    });

    test('the task handler: restarted by the system → stops the service and does nothing more', () async {
      final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final fgt = <String>[];
      var running = true;
      m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'),
          (c) async => c.method == 'checkPermission' ? 2 /* whileInUse */ : null);
      m.setMockMethodCallHandler(const MethodChannel('flutter_foreground_task/methods'), (c) async {
        fgt.add(c.method);
        if (c.method == 'stopService') running = false;
        return c.method == 'isRunningService' ? running : true;
      });
      addTearDown(() {
        m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'), null);
        m.setMockMethodCallHandler(const MethodChannel('flutter_foreground_task/methods'), null);
      });
      final h = RideAlertTaskHandler();
      await h.onStart(DateTime.now(), TaskStarter.system);
      expect(h.stoppedOnStart, isTrue);
      expect(fgt, contains('stopService'));
      expect(h.alertPayload, isEmpty, reason: 'no alert can be shown');

      // Started by the app with location: runs, its alerts carry the token.
      fgt.clear();
      running = true;
      final ok = RideAlertTaskHandler();
      try {
        await ok.onStart(DateTime.now(), TaskStarter.developer);
      } catch (_) {} // the notifications plugin is not on a test host
      expect(ok.stoppedOnStart, isFalse);
      expect(fgt, isNot(contains('stopService')));
      final token = (await SharedPreferences.getInstance()).getString(AlertToken.prefsKey)!;
      expect(ok.alertPayload, 'ride_request:$token');
    });

    test('RideAlertService guards the start: the token is made first, failures are caught', () {
      final src = _read('lib/services/ride_alert_service.dart');
      final start = src.substring(src.indexOf('static Future<bool> _startService()'));
      expect(start.indexOf('serviceStartBlocker('), lessThan(start.indexOf('FlutterForegroundTask.startService(')));
      expect(start.indexOf('AlertToken.ensure()'), lessThan(start.indexOf('FlutterForegroundTask.startService(')));
      expect(RegExp(r'try \{[^}]*AlertToken\.ensure\(\);[\s\S]*?startService\(').hasMatch(start), isTrue);
      // Nothing starts the activity from the background (no launchApp()).
      expect(src, contains('void onNotificationPressed() {}'));
      expect(RegExp(r'FlutterForegroundTask\.launchApp\(\)\s*;').hasMatch(src), isFalse);
    });
  });

  // ── 4: lock screen only for our own alert ────────────────────────────────
  group('lock screen', () {
    test('a per-install token, kept; the payload carries it; only our notification launch is trusted', () async {
      final a = await AlertToken.ensure();
      expect(a, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(await AlertToken.ensure(), a, reason: 'kept');
      expect(AlertToken.generate(), isNot(a));
      expect(AlertToken.payloadFor(a), 'ride_request:$a');
      bool trusted({String? action = 'SELECT_NOTIFICATION', String? payload, String? token, bool recents = false}) =>
          AlertToken.isTrustedLaunch(action: action, payload: payload ?? 'ride_request:$a', token: token ?? a, fromRecents: recents);
      expect(trusted(), isTrue);
      expect(trusted(payload: 'ride_request'), isFalse, reason: 'an old-style payload anyone could send');
      expect(trusted(payload: 'ride_request:${AlertToken.generate()}'), isFalse);
      expect(trusted(action: 'android.intent.action.MAIN'), isFalse);
      expect(trusted(action: null), isFalse);
      expect(trusted(recents: true), isFalse, reason: 'reopened from Recents');
      expect(trusted(token: 'short', payload: 'ride_request:short'), isFalse);
    });

    test('MainActivity reads the same token and shows over the lock screen only for it; leaving clears it', () {
      expect(kotlin, contains('getSharedPreferences("FlutterSharedPreferences"'));
      expect(kotlin, contains('"flutter.${AlertToken.prefsKey}"'));
      expect(kotlin, contains('"$notificationLaunchAction"'));
      expect(kotlin, contains('"ride_request:\$token"'));
      expect(kotlin, contains('FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY'));
      expect(kotlin, contains('savedInstanceState == null && isRideAlert(intent)'));
      expect(RegExp(r'override fun onStop\(\) \{\s*setLockScreen\(false\)').hasMatch(kotlin), isTrue);
      expect(kotlin, isNot(contains('applyLockScreen')));
      // No other way onto the lock screen.
      expect(RegExp(r'setLockScreen\(true\)').allMatches(kotlin).length, 2, reason: 'onCreate and onNewIntent, both after isRideAlert');
    });

    test('LockScreenGuard: any screen but splash / home / the request page lets the lock screen go', () {
      var released = 0;
      final g = LockScreenGuard(release: () async => released++);
      Route<void> page(String? name) => MaterialPageRoute<void>(settings: RouteSettings(name: name), builder: (_) => const SizedBox());
      g.didPush(page('/home'), null);
      g.didPush(page('/incoming-requests'), page('/home'));
      g.didPush(RawDialogRoute<void>(pageBuilder: (_, __, ___) => const SizedBox()), page('/incoming-requests'));
      expect(released, 0);
      g.didPush(page('/wallet'), page('/home'));
      expect(released, 1);
      g.didPush(page(null), page('/home'));
      expect(released, 2, reason: 'an unnamed screen (withdraw, bank, a ride) too');
      g.didPop(page('/incoming-requests'), page('/home'));
      expect(released, 2);
      g.didReplace(newRoute: page('/settings'), oldRoute: page('/home'));
      expect(released, 3);
    });

    test('home lets the lock screen go when the feed is empty', () {
      final src = _read('lib/features/home/pages/home_page.dart');
      // (driver_fixes_home_test runs it: an empty feed → releaseLockScreen.)
      expect(RegExp(r'if \(rides\.isEmpty\) \{(\s*//[^\n]*)*\s*unawaited\(DeviceChannel\.releaseLockScreen\(\)\);').hasMatch(src), isTrue);
      expect(_read('lib/app/app.dart'), contains('navigatorObservers: [_lockScreenGuard]'));
    });
  });

  // ── 5: battery ───────────────────────────────────────────────────────────
  group('battery', () {
    testWidgets('the reason first; "Open settings" opens the battery optimisation list', (tester) async {
      final real = BatteryOptimisation.openSettings;
      addTearDown(() => BatteryOptimisation.openSettings = real);
      var opened = 0;
      BatteryOptimisation.openSettings = () async => opened++;
      bool? result;
      await tester.pumpWidget(MaterialApp(home: Builder(builder: (c) => ElevatedButton(
          onPressed: () async => result = await BatteryOptimisation.explainAndOpen(c), child: const Text('go')))));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('battery_explainer')), findsOneWidget);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect((opened, result), (0, false));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('battery_open_settings')));
      await tester.pumpAndSettle();
      expect((opened, result), (1, true));
      expect(hiStrings[BatteryOptimisation.explanation], isNotNull);
    });

    test('the channel method opens the settings list, never the exemption prompt', () async {
      await DeviceChannel.openBatteryOptimizationSettings();
      expect(_device.single.method, 'openBatteryOptimizationSettings');
      expect(kotlin, contains('Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS'));
      expect(kotlin, isNot(contains('ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS')));
      expect(checkFixLabel(CheckFix.batterySettings), 'Open battery settings');
    });
  });

  // ── 7: camera refused ────────────────────────────────────────────────────
  group('camera refused', () {
    test('what counts as a refusal', () {
      expect(isCameraPermissionDenied(PlatformException(code: 'camera_access_denied')), isTrue);
      expect(isCameraPermissionDenied(CameraException('CameraAccessDenied', 'no')), isTrue);
      expect(isCameraPermissionDenied(CameraException('CameraAccessDeniedWithoutPrompt', 'no')), isTrue);
      expect(isCameraPermissionDenied(PlatformException(code: 'no_available_camera')), isFalse);
      expect(isCameraPermissionDenied(StateError('x')), isFalse);
    });

    testWidgets('document photo: refused → explained, with Open settings; another failure → a plain line', (tester) async {
      _phone(tester, const Size(400, 1600));
      final realOpen = CameraSettings.openImpl;
      addTearDown(() {
        CameraSettings.openImpl = realOpen;
        DocumentDetailPage.pickOverride = null;
      });
      var settings = 0;
      CameraSettings.openImpl = () async => settings++;
      Object error = PlatformException(code: 'camera_access_denied', message: 'The user did not allow camera access.');
      DocumentDetailPage.pickOverride = (_) async => throw error;
      const spec = DocSpec(key: 'dl', name: 'Driving Licence', numberLabel: 'Licence Number');
      await tester.pumpWidget(_app(DocumentDetailPage(spec: spec, initial: DocData())));
      await _pumpFor(tester, 400);
      Future<void> pick() async {
        await tester.ensureVisible(find.text('Tap to upload').first);
        await tester.tap(find.text('Tap to upload').first);
        await _pumpFor(tester, 500);
        await tester.tap(find.byKey(const ValueKey('photo_source_camera')));
        await _pumpFor(tester, 500);
      }

      await pick();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('camera_blocked_dialog')), findsOneWidget);
      expect(find.text(cameraBlockedText), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('camera_blocked_settings')));
      await _pumpFor(tester, 500);
      expect(settings, 1);

      error = PlatformException(code: 'no_available_camera');
      await pick();
      expect(find.byKey(const ValueKey('camera_blocked_dialog')), findsNothing);
      expect(find.text('Could not open the camera. Please try again.'), findsOneWidget);
      expect(hiStrings[cameraBlockedText], isNotNull);
      expect(hiStrings[cameraBlockedTitle], isNotNull);
    });

    testWidgets('face camera: refused → Open settings and Try again; back from Settings it looks again', (tester) async {
      final realOpen = FaceCameraView.openCamera;
      final realSettings = CameraSettings.openImpl;
      addTearDown(() {
        FaceCameraView.openCamera = realOpen;
        CameraSettings.openImpl = realSettings;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      });
      var opens = 0;
      var settings = 0;
      FaceCameraView.debugCapture = null;
      FaceCameraView.openCamera = () async {
        opens++;
        throw CameraException('CameraAccessDenied', 'Camera access permission was denied.');
      };
      CameraSettings.openImpl = () async => settings++;
      await tester.pumpWidget(MaterialApp(home: Scaffold(backgroundColor: Colors.black,
          body: FaceCameraView(builder: (_, __) => const SizedBox()))));
      await _pumpFor(tester, 300);
      expect(opens, 1);
      expect(find.text(cameraBlockedTitle), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('face_camera_settings')));
      await _pumpFor(tester, 200);
      expect(settings, 1);

      // Android's own prompt only makes the app inactive: no retry loop.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _pumpFor(tester, 300);
      expect(opens, 1);

      // Away to Settings and back: tried again by itself.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _pumpFor(tester, 300);
      expect(opens, 2);

      // "Try again" by hand.
      await tester.tap(find.byKey(const ValueKey('face_camera_retry')));
      await _pumpFor(tester, 300);
      expect(opens, 3);

      // Another failure: no Settings button, still Try again.
      FaceCameraView.openCamera = () async {
        opens++;
        throw CameraException('cameraNotReadable', 'busy');
      };
      await tester.tap(find.byKey(const ValueKey('face_camera_retry')));
      await _pumpFor(tester, 300);
      expect(find.byKey(const ValueKey('face_camera_settings')), findsNothing);
      expect(find.text('Could not open the camera. Please try again.'), findsOneWidget);
      expect(find.byKey(const ValueKey('face_camera_retry')), findsOneWidget);
    });
  });

  // ── 8: face consent (C6) ─────────────────────────────────────────────────
  group('face consent', () {
    test('kept per signed-in driver; cleared at sign-out with the chat blocks', () async {
      expect(Session.sessionKeys, containsAll([FaceConsent.prefsKey, ChatBlock.prefsKey]));
      expect(await FaceConsent.given(), isFalse);
      await FaceConsent.record();
      expect(await FaceConsent.given(), isTrue);
      for (final t in [FaceConsent.whatText, FaceConsent.whyText, FaceConsent.keepText, FaceConsent.agreeText]) {
        expect(hiStrings[t], isNotNull, reason: t);
        expect(t.toLowerCase(), isNot(contains('trip')));
      }
      expect(FaceConsent.whatText, contains('face template'));
      expect(FaceConsent.keepText, contains('deleted when your account is deleted'));
    });

    testWidgets('the consent page: the button waits for the tick; agreeing records it and pops true', (tester) async {
      _phone(tester);
      bool? result;
      await tester.pumpWidget(_app(Builder(builder: (c) => ElevatedButton(
          onPressed: () async => result = await FaceConsent.ensure(c), child: const Text('go')))));
      await tester.tap(find.text('go'));
      await _pumpFor(tester, 800);
      expect(find.text('What we capture'), findsOneWidget);
      expect(find.text('Why'), findsOneWidget);
      expect(find.text('How long we keep it'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('face_consent_agree')));
      await _pumpFor(tester, 300);
      expect(result, isNull, reason: 'not before the box is ticked');
      expect(await FaceConsent.given(), isFalse);
      await tester.ensureVisible(find.byKey(const ValueKey('face_consent_check')));
      await tester.tap(find.byKey(const ValueKey('face_consent_check')));
      await _pumpFor(tester, 200);
      await tester.tap(find.byKey(const ValueKey('face_consent_agree')));
      await _pumpFor(tester, 800);
      expect(result, isTrue);
      expect(await tester.runAsync(FaceConsent.given), isTrue);
      // Asked once.
      await tester.tap(find.text('go'));
      await _pumpFor(tester, 400);
      expect(find.byType(FaceConsentPage), findsNothing);
    });

    test('face-signature / face-reverify send faceConsent: true only when given', () async {
      _api = (r) => _json({'success': true});
      await _withApi(() async {
        await DriverApiService.saveFaceSignature([0.1], 'https://goracabs.com/api/files/f.jpg', faceConsent: true);
        await DriverApiService.reverifyFace([0.1], 'https://goracabs.com/api/files/f.jpg', faceConsent: true);
        await DriverApiService.saveFaceSignature([0.1], 'https://goracabs.com/api/files/f.jpg');
      });
      expect(_body(_sent('POST', '/face-signature').first)['faceConsent'], isTrue);
      expect(_body(_sent('POST', '/face-reverify').single)['faceConsent'], isTrue);
      expect(_body(_sent('POST', '/face-signature').last).containsKey('faceConsent'), isFalse);
    });

    test('verify-otp sends the legal versions only when app-config named both', () async {
      _api = (r) => _json({'error': 'Invalid OTP'}, 400);
      await _withApi(() async {
        await DriverApiService.verifyOtp('9876543210', '1234', consent: AppLinks.current.consent);
        AppLinks.remember({'config': {'legal': {'termsVersion': '2026-12', 'privacyVersion': '2026-11'}}});
        await DriverApiService.verifyOtp('9876543210', '1234', consent: AppLinks.current.consent);
      });
      final sent = _sent('POST', '/auth/driver/verify-otp');
      expect(_body(sent.first).containsKey('consent'), isFalse);
      expect(_body(sent.last)['consent'], {'terms': '2026-12', 'privacy': '2026-11'});
      expect(_read('lib/features/auth/pages/driver_otp_page.dart'), contains('consent: AppLinks.current.consent'));
    });
  });

  // ── 9: chat report / block (C3) ──────────────────────────────────────────
  group('chat report and block', () {
    const at = '2026-12-14T04:30:00.000Z';
    List<Map<String, dynamic>> msgs() => [
          {'_id': 'm1', 'sender': 'driver', 'text': 'I have arrived', 'createdAt': at},
          {'_id': 'm2', 'sender': 'user', 'text': 'You are useless', 'createdAt': at},
        ];
    http.Response? Function(http.Request) chatApi(http.Response report) => (r) {
          if (r.url.path == '/api/rides/r1/messages' && r.method == 'GET') return _json({'messages': msgs()});
          if (r.url.path == '/api/rides/r1/report-issue') return report;
          return null;
        };

    Future<void> open(WidgetTester tester) async {
      _phone(tester, const Size(420, 900));
      await tester.pumpWidget(const MaterialApp(home: RideChatPage(rideId: 'r1', otherName: 'Manjeet')));
      await _pumpFor(tester, 400);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    }

    Future<void> report(WidgetTester tester, String reason, String details) async {
      await tester.tap(find.byKey(const ValueKey('chat-menu')));
      await _pumpFor(tester, 400);
      await tester.tap(find.byKey(const ValueKey('chat-menu-report')));
      await _pumpFor(tester, 500);
      expect(find.byKey(const ValueKey('chat-report-sheet')), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('chat-report-send'))).onPressed, isNull,
          reason: 'a reason first');
      await tester.tap(find.byKey(ValueKey('chat-report-reason-$reason')));
      await tester.pump();
      if (details.isNotEmpty) await tester.enterText(find.byKey(const ValueKey('chat-report-note')), details);
      await tester.tap(find.byKey(const ValueKey('chat-report-send')));
      await _pumpFor(tester, 600);
    }

    testWidgets('Report: reason + details → chat_report; then block; the banner hides the rider until Unblock', (tester) async {
      _api = chatApi(_json({'success': true, 'reported': true}));
      await _withApi(() async {
        await open(tester);
        expect(find.text('You are useless'), findsOneWidget);
        await report(tester, 'Abusive language', 'Swore at me twice');
        final sent = _sent('POST', '/api/rides/r1/report-issue').single;
        expect(_body(sent), {'kind': 'chat_report', 'note': 'Abusive language: Swore at me twice', 'messageId': 'm2'});
        expect(sent.headers['Authorization'], 'Bearer t');
        expect(find.byKey(const ValueKey('chat-report-done')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('chat-report-block')));
        await _pumpFor(tester, 400);
        expect(find.byKey(const ValueKey('chat-blocked-banner')), findsOneWidget);
        expect(find.text('You blocked messages from this rider for this ride.'), findsOneWidget);
        expect(find.text('You are useless'), findsNothing);
        expect(find.text('I have arrived'), findsOneWidget, reason: "the driver's own stay");
        await _pumpFor(tester, 3200); // a poll: still hidden
        expect(find.text('You are useless'), findsNothing);
        await tester.tap(find.byKey(const ValueKey('chat-unblock')));
        await _pumpFor(tester, 400);
        expect(find.byKey(const ValueKey('chat-blocked-banner')), findsNothing);
        expect(find.text('You are useless'), findsOneWidget);
        await close(tester);
      });
    });

    testWidgets('Block from the menu, kept for this ride only (reopened: still blocked)', (tester) async {
      _api = chatApi(_json({'success': true}));
      await _withApi(() async {
        await open(tester);
        await tester.tap(find.byKey(const ValueKey('chat-menu')));
        await _pumpFor(tester, 400);
        await tester.tap(find.byKey(const ValueKey('chat-menu-block')));
        await _pumpFor(tester, 400);
        await tester.tap(find.byKey(const ValueKey('chat-block-confirm')));
        await _pumpFor(tester, 400);
        expect(find.text('You are useless'), findsNothing);
        await close(tester);
        await open(tester);
        expect(find.byKey(const ValueKey('chat-blocked-banner')), findsOneWidget);
        expect(find.text('You are useless'), findsNothing);
        await close(tester);
      });
      expect(await tester.runAsync(() => ChatBlock.isBlocked('r1')), isTrue);
      expect(await tester.runAsync(() => ChatBlock.isBlocked('r2')), isFalse);
      expect(_sent('POST', '/report-issue'), isEmpty, reason: 'blocking sends nothing');
    });

    testWidgets('an older server answers a driver with 401: "could not send" — and the driver stays signed in', (tester) async {
      var signedOut = 0;
      DriverApiService.onUnauthorized = () {
        signedOut++;
      };
      _api = chatApi(_json({'error': 'Unauthorized'}, 401));
      await _withApi(() async {
        await open(tester);
        await report(tester, 'Spam', '');
        expect(_body(_sent('POST', '/report-issue').single)['note'], 'Spam');
        expect(find.text('Could not send the report. Please try again.'), findsOneWidget);
        expect(find.byKey(const ValueKey('chat-report-done')), findsNothing);
        await close(tester);
      });
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      expect(signedOut, 0);
    });

    testWidgets('429 REPORT_LIMIT: already reported', (tester) async {
      _api = chatApi(_json({'error': 'Too many', 'code': 'REPORT_LIMIT'}, 429));
      await _withApi(() async {
        await open(tester);
        await report(tester, 'Harassment', '');
        expect(find.text("You have already reported this chat. Gora's team will review it."), findsOneWidget);
        await close(tester);
      });
    });

    test('blocks: only the driver\'s own messages shown; old ones forgotten; the ride screen stays quiet', () async {
      final list = [
        {'sender': 'driver', 'text': 'a'},
        {'sender': 'user', 'text': 'b'},
        {'sender': 'user', 'kind': 'location'},
      ];
      expect(ChatBlock.visible(list, blocked: false), hasLength(3));
      expect(ChatBlock.visible(list, blocked: true).single['text'], 'a');
      SharedPreferences.setMockInitialValues({
        ChatBlock.prefsKey: jsonEncode({'old': DateTime.now().subtract(const Duration(days: 30)).toIso8601String()}),
      });
      expect(await ChatBlock.isBlocked('old'), isTrue);
      await ChatBlock.set('new', true);
      expect(await ChatBlock.isBlocked('old'), isFalse, reason: 'pruned on the next write');
      expect(await ChatBlock.isBlocked('new'), isTrue);
      await ChatBlock.set('new', false);
      expect(await ChatBlock.isBlocked('new'), isFalse);
      final shell = _read('lib/features/ride/widgets/ride_shell.dart');
      final check = shell.substring(shell.indexOf('Future<void> _checkMessages()'), shell.indexOf('void didUpdateWidget('));
      final guard = check.indexOf('if (await ChatBlock.isBlocked(widget.rideId)) {');
      expect(guard, greaterThan(0), reason: 'a blocked chat neither beeps nor counts');
      expect(guard, lessThan(check.indexOf('DeviceChannel.beep()')));
    });
  });

  // ── 10, 12: legal pages and store links (C1) ─────────────────────────────
  group('links (C1)', () {
    test('links: config.links, else config.legal, else the live site; only https', () {
      expect(AppLinks.fromConfig(null).privacyUrl, 'https://goracabs.com/privacy');
      expect(AppLinks.fromConfig(null).termsUrl, 'https://goracabs.com/terms');
      final old = AppLinks.fromConfig({'config': {'legal': {'privacyUrl': 'https://goracabs.com/p-old', 'termsUrl': 'http://x'}}});
      expect(old.privacyUrl, 'https://goracabs.com/p-old');
      expect(old.termsUrl, 'https://goracabs.com/terms', reason: 'not https');
      final now = AppLinks.fromConfig({'config': {
        'links': {'privacyUrl': 'https://goracabs.com/privacy?v=2', 'termsUrl': 'https://goracabs.com/terms?v=2',
          'supportUrl': 'https://goracabs.com/support', 'deleteAccountUrl': 'https://goracabs.com/delete-account'},
        'legal': {'privacyUrl': 'https://goracabs.com/p-old', 'termsVersion': 't3', 'privacyVersion': 'p4'},
      }});
      expect(now.privacyUrl, 'https://goracabs.com/privacy?v=2');
      expect(now.termsUrl, 'https://goracabs.com/terms?v=2');
      expect(now.consent, {'terms': 't3', 'privacy': 'p4'});
      expect(AppLinks.fromConfig({'config': {'legal': {'termsVersion': 't3'}}}).consent, isNull, reason: 'both or none');
    });

    test('store link per platform: Android falls back to Play; iOS never gets a Play link', () {
      expect(storeUrlFor('android', ''), defaultStoreUrl);
      expect(storeUrlFor('android', 'https://x.example/app'), 'https://x.example/app');
      expect(storeUrlFor('ios', ''), '');
      expect(storeUrlFor('ios', defaultStoreUrl), '');
      expect(storeUrlFor('ios', 'https://apps.apple.com/app/id1'), 'https://apps.apple.com/app/id1');
      final cfg = {
        'version': {'latestVersion': '1.6.9', 'minVersion': '1.0.0', 'storeUrl': ''},
        'versions': {
          'android': {'latestVersion': '1.7.0', 'minVersion': '1.6.8', 'storeUrl': ''},
          'ios': {'latestVersion': '9.0.0', 'minVersion': '9.0.0', 'storeUrl': ''},
        },
      };
      expect((versionSettingsFor(cfg, 'android') as Map)['latestVersion'], '1.7.0');
      expect((versionSettingsFor({'version': cfg['version']}, 'android') as Map)['latestVersion'], '1.6.9', reason: 'old server');
      expect(versionSettingsFor({'version': cfg['version']}, 'ios'), isNull, reason: "Android's settings are not iOS's");
      final ios = updateNoticeFor('1.6.8', versionSettingsFor(cfg, 'ios'), platform: 'ios');
      expect((ios.level, ios.storeUrl), (UpdateLevel.required, ''));
      final android = updateNoticeFor('1.6.8', versionSettingsFor(cfg, 'android'), platform: 'android');
      expect((android.level, android.storeUrl), (UpdateLevel.optional, defaultStoreUrl));
    });

    test('app-config is asked for this platform; its links and versions are kept', () async {
      AppUpdate.resetForTest();
      addTearDown(AppUpdate.resetForTest);
      _api = (r) => _json({'config': {
            'version': {'latestVersion': '1.0.0', 'minVersion': '1.0.0'},
            'versions': {'android': {'latestVersion': '9.9.9', 'minVersion': '1.0.0', 'storeUrl': ''}},
            'links': {'privacyUrl': 'https://goracabs.com/privacy-x'},
            'legal': {'termsVersion': 'T', 'privacyVersion': 'P'},
          }});
      await _withApi(() => AppUpdate.check(force: true));
      final q = _calls.single.url.queryParameters;
      expect((q['app'], q['platform']), ('driver', 'android'));
      expect(AppUpdate.notice.value.latestVersion, '9.9.9', reason: 'versions.android, not the old version');
      expect(AppLinks.current.privacyUrl, 'https://goracabs.com/privacy-x');
      expect(AppLinks.current.consent, {'terms': 'T', 'privacy': 'P'});
    });

    testWidgets('no store link (iOS): the update screen has no store button', (tester) async {
      AppUpdate.resetForTest();
      addTearDown(AppUpdate.resetForTest);
      await tester.pumpWidget(MaterialApp(builder: (c, child) => UpdateGate(child: child!), home: const Scaffold(body: Text('APP'))));
      AppUpdate.apply(const UpdateNotice(UpdateLevel.required, latestVersion: '2.0.0', storeUrl: ''));
      await tester.pump();
      expect(find.text('Update required'), findsOneWidget);
      expect(find.byKey(const ValueKey('update_required_button')), findsNothing);
      AppUpdate.apply(const UpdateNotice(UpdateLevel.optional, latestVersion: '2.0.0', storeUrl: ''));
      await tester.pump();
      expect(find.byKey(const ValueKey('update_banner_button')), findsNothing);
      AppUpdate.apply(const UpdateNotice(UpdateLevel.optional, latestVersion: '2.0.1'));
      await tester.pump();
      expect(find.byKey(const ValueKey('update_banner_button')), findsOneWidget);
    });

    testWidgets('Settings: Privacy / Terms open the published pages; Rate the app only with a store link', (tester) async {
      _phone(tester, const Size(420, 2600));
      final opened = <Uri>[];
      final realLaunch = AppLinks.launch;
      final realStore = openStoreImpl;
      addTearDown(() {
        AppLinks.launch = realLaunch;
        openStoreImpl = realStore;
      });
      AppLinks.launch = (u) async {
        opened.add(u);
        return true;
      };
      openStoreImpl = (u) async {
        opened.add(u);
        return true;
      };
      AppLinks.remember({'config': {'links': {'privacyUrl': 'https://goracabs.com/privacy?x=1', 'termsUrl': 'https://goracabs.com/terms?x=1'}}});
      await _withApi(() async {
        await tester.pumpWidget(_app(const SettingsPage()));
        await _pumpFor(tester, 400);
        await tester.ensureVisible(find.byKey(const ValueKey('settings-privacy')));
        await tester.tap(find.byKey(const ValueKey('settings-privacy')));
        await tester.ensureVisible(find.byKey(const ValueKey('settings-terms')));
        await tester.tap(find.byKey(const ValueKey('settings-terms')));
        await _pumpFor(tester, 200);
        expect(opened, [Uri.parse('https://goracabs.com/privacy?x=1'), Uri.parse('https://goracabs.com/terms?x=1')]);
        expect(find.byType(PrivacyPolicyPage), findsNothing, reason: 'no in-app copy');
        opened.clear();
        await tester.ensureVisible(find.byKey(const ValueKey('settings-rate')));
        await tester.tap(find.byKey(const ValueKey('settings-rate')));
        await _pumpFor(tester, 200);
        expect(opened.first, Uri.parse('market://details?id=com.goracaptain.app'), reason: 'Android: the Play Store app');

        platformName = () => 'ios';
        await tester.pumpWidget(_app(const SettingsPage(), nav: GlobalKey()));
        await _pumpFor(tester, 400);
        expect(find.byKey(const ValueKey('settings-rate')), findsNothing);
        expect(find.byKey(const ValueKey('settings-version')), findsOneWidget);
      });
    });

    testWidgets('login: "By continuing you agree to the Terms & Privacy Policy" with working links', (tester) async {
      _phone(tester, const Size(420, 1000));
      final opened = <Uri>[];
      final realLaunch = AppLinks.launch;
      addTearDown(() => AppLinks.launch = realLaunch);
      AppLinks.launch = (u) async {
        opened.add(u);
        return true;
      };
      await tester.pumpWidget(_app(const LoginPage()));
      await _pumpFor(tester, 1500);
      final text = tester.widgetList<RichText>(find.byType(RichText)).map((r) => r.text.toPlainText()).join('\n');
      expect(text, contains('By continuing, you agree to our'));
      await tester.tap(find.byKey(const ValueKey('login_terms_link')));
      await tester.tap(find.byKey(const ValueKey('login_privacy_link')));
      await _pumpFor(tester, 200);
      expect(opened, [Uri.parse(AppLinks.defaultTermsUrl), Uri.parse(AppLinks.defaultPrivacyUrl)]);
    });

    testWidgets('the old /privacy route: a link to the published page, no stale copy', (tester) async {
      final opened = <Uri>[];
      final realLaunch = AppLinks.launch;
      addTearDown(() => AppLinks.launch = realLaunch);
      AppLinks.launch = (u) async {
        opened.add(u);
        return true;
      };
      await tester.pumpWidget(const MaterialApp(home: PrivacyPolicyPage()));
      expect(find.textContaining('Information We Collect'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('legal_read_online')));
      await tester.pump();
      expect(opened, [Uri.parse('https://goracabs.com/privacy')]);
    });
  });

  // ── 11: account deletion (C5) ────────────────────────────────────────────
  group('account deletion', () {
    Map<String, dynamic> getRes({Map<String, dynamic>? deletion, List<Map<String, dynamic>> requests = const []}) => {
          'reasons': ['I no longer need the app', 'Other'],
          'requests': requests,
          if (deletion != null) 'deletion': deletion,
        };

    Future<void> open(WidgetTester tester) async {
      _phone(tester, const Size(420, 1400));
      await tester.pumpWidget(_app(const DeleteAccountPage()));
      await _pumpFor(tester, 500);
    }

    bool submitEnabled(WidgetTester tester) => tester
        .widget<ElevatedButton>(find.descendant(of: find.byKey(const ValueKey('delete-submit')), matching: find.byType(ElevatedButton)))
        .onPressed != null;

    Future<void> submit(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('delete-submit')));
      await _pumpFor(tester, 400);
      await tester.tap(find.text('Yes, request deletion'));
      await _pumpFor(tester, 600);
    }

    testWidgets('N days; a balance must be ticked as lost before the button works; walletAck: true is sent', (tester) async {
      _api = (r) {
        if (r.method == 'GET') {
          return _json(getRes(deletion: {'processInDays': 5, 'walletBalance': 120, 'needsWalletAck': true, 'blockedReason': null}));
        }
        return _json({'success': true, 'request': {'id': 'q1', 'kind': 'delete', 'status': 'pending', 'createdAt': '2026-12-14T05:00:00Z', 'reason': 'Other'}}, 201);
      };
      await _withApi(() async {
        await open(tester);
        expect(find.text('Your account will be deleted within 5 days. You can cancel before then.'), findsOneWidget);
        expect(find.text('I understand my wallet balance of ₹120 will be lost'), findsOneWidget);
        await tester.tap(find.text('Other'));
        await tester.pump();
        expect(submitEnabled(tester), isFalse, reason: 'the button stays disabled until the tick');
        await tester.tap(find.byKey(const ValueKey('delete-submit')));
        await _pumpFor(tester, 300);
        expect(find.byKey(const ValueKey('delete-confirm-dialog')), findsNothing, reason: 'not before the tick');
        expect(_sent('POST', '/account-request'), isEmpty);
        await tester.tap(find.byKey(const ValueKey('delete-wallet-ack')));
        await tester.pump();
        expect(submitEnabled(tester), isTrue);
        await submit(tester);
        expect(_body(_sent('POST', '/auth/driver/account-request').single),
            {'kind': 'delete', 'reason': 'Other', 'note': '', 'walletAck': true});
        expect(find.byKey(const ValueKey('delete-pending-days')), findsOneWidget);
        expect(find.textContaining('within 5 days'), findsOneWidget);
      });
    });

    testWidgets('dues: cleared first, but the request can still be sent; a declined request shows why', (tester) async {
      _api = (r) => r.method == 'GET'
          ? _json(getRes(
              deletion: {'processInDays': 7, 'walletBalance': -80, 'needsWalletAck': false, 'blockedReason': 'DRIVER_DUES', 'duesAmount': 80},
              requests: [
                {'id': 'old', 'kind': 'delete', 'status': 'rejected', 'adminNote': 'Pending police verification', 'createdAt': '2026-12-01T00:00:00Z'},
              ]))
          : _json({'success': true, 'request': {'id': 'q2', 'kind': 'delete', 'status': 'pending', 'createdAt': '2026-12-14T05:00:00Z'}}, 201);
      await _withApi(() async {
        await open(tester);
        expect(find.text('Clear your dues of ₹80 first; your request will be processed after that.'), findsOneWidget);
        expect(find.byKey(const ValueKey('delete-declined')), findsOneWidget);
        expect(find.text('Pending police verification'), findsOneWidget);
        expect(find.byKey(const ValueKey('delete-wallet-ack')), findsNothing);
        await tester.tap(find.text('I no longer need the app'));
        await tester.pump();
        await submit(tester);
        expect(_body(_sent('POST', '/auth/driver/account-request').single)['walletAck'], isFalse);
      });
    });

    testWidgets('WALLET_ACK_REQUIRED (the balance changed): read again, the box appears', (tester) async {
      var gets = 0;
      _api = (r) {
        if (r.method == 'GET') {
          gets++;
          return _json(getRes(deletion: gets == 1
              ? {'processInDays': 7, 'walletBalance': 0, 'needsWalletAck': false}
              : {'processInDays': 7, 'walletBalance': 50, 'needsWalletAck': true}));
        }
        return _json({'error': 'Your wallet balance of ₹50 will be lost.', 'code': 'WALLET_ACK_REQUIRED', 'walletBalance': 50}, 400);
      };
      await _withApi(() async {
        await open(tester);
        await tester.tap(find.text('Other'));
        await tester.pump();
        await submit(tester);
        await _pumpFor(tester, 400);
        expect(gets, 2);
        expect(find.text('I understand my wallet balance of ₹50 will be lost'), findsOneWidget);
      });
    });

    testWidgets('an older server (no deletion terms): the admin reviews; no walletAck is sent', (tester) async {
      _api = (r) => r.method == 'GET'
          ? _json(getRes())
          : _json({'success': true, 'request': {'id': 'q3', 'kind': 'delete', 'status': 'pending'}}, 201);
      await _withApi(() async {
        await open(tester);
        expect(find.text('The admin reviews this request'), findsOneWidget);
        await tester.tap(find.text('Other'));
        await tester.pump();
        await submit(tester);
        expect(_body(_sent('POST', '/auth/driver/account-request').single).containsKey('walletAck'), isFalse);
      });
    });

    test('decline reason: deletion.declineReason, else the newest rejected delete request', () {
      expect(declineReasonOf({'deletion': {'declineReason': 'Fraud hold'}}), 'Fraud hold');
      expect(declineReasonOf({'requests': [
        {'kind': 'delete', 'status': 'rejected', 'declineReason': 'Legal hold', 'createdAt': '2026-12-02'},
        {'kind': 'delete', 'status': 'approved', 'createdAt': '2026-11-01'},
      ]}), 'Legal hold');
      expect(declineReasonOf({'requests': [
        {'kind': 'delete', 'status': 'rejected', 'adminNote': 'x', 'createdAt': '2026-11-01'},
        {'kind': 'delete', 'status': 'pending', 'createdAt': '2026-12-02'},
      ]}), '', reason: 'the newest is not a refusal');
    });
  });

  // ── 13: receipt or tax invoice (C2) ──────────────────────────────────────
  group('invoice title', () {
    Map<String, dynamic> ride({Object? taxInvoice}) => {
          '_id': '6b0965680795203cd3458bfe', 'status': 'completed', 'service': 'taxi', 'vehicleType': 'Cab',
          'riderName': 'Rahul', 'pickupAddress': 'A', 'dropAddress': 'B', 'fare': 200, 'totalFare': 200,
          'commissionAmount': 40, 'driverEarning': 160, 'paymentMode': 'cash', 'createdAt': '2026-11-27T08:20:00Z',
          if (taxInvoice != null) 'taxInvoice': taxInvoice,
        };
    const withGst = InvoiceCompany(name: 'Gora', gstin: '08ABCDE1234F1Z5', gstPercent: 5, taxInvoice: true);
    const noGst = InvoiceCompany(name: 'Gora', gstPercent: 0, taxInvoice: false);
    const oldServer = InvoiceCompany(name: 'Gora', gstPercent: 5);
    const oldNoGst = InvoiceCompany(name: 'Gora', gstPercent: 0);

    test('TAX INVOICE only when the server says so; RECEIPT when it says not; old servers as before', () {
      expect(invoiceKindFor(RideRecord(ride()), withGst), InvoiceKind.taxInvoice);
      expect(invoiceKindFor(RideRecord(ride()), noGst), InvoiceKind.receipt);
      expect(invoiceKindFor(RideRecord(ride(taxInvoice: false)), withGst), InvoiceKind.receipt, reason: "the ride's own flag first");
      expect(invoiceKindFor(RideRecord(ride()), oldServer), InvoiceKind.legacy);
      expect(invoiceKindFor(RideRecord(ride()), oldNoGst), InvoiceKind.receipt);
      expect(InvoiceCompany.fromJson({'taxInvoice': true}).taxInvoice, isTrue);
      expect(InvoiceCompany.fromJson({'gstPercent': 5}).taxInvoice, isNull);
      expect(hiStrings['Download receipt'], contains('रसीद'));
    });

    test('the PDF: TAX INVOICE with the GST note; RECEIPT without any GST line', () async {
      final tax = pdfText(await buildRideInvoicePdf(RideRecord(ride()), company: withGst));
      expect(tax, contains('TAX INVOICE'));
      expect(tax, contains('GST'));
      final receipt = pdfText(await buildRideInvoicePdf(RideRecord(ride()), company: noGst));
      expect(receipt, contains('RECEIPT'));
      expect(receipt, isNot(contains('INVOICE')));
      expect(receipt, isNot(contains('GST')));
      expect(receipt, contains('Receipt no.'));
      // The ride says "no tax invoice" while the company still carries a GST
      // rate (an older cached app-config): a receipt, still without GST.
      final mixed = pdfText(await buildRideInvoicePdf(RideRecord(ride(taxInvoice: false)), company: oldServer));
      expect(mixed, contains('RECEIPT'));
      expect(mixed, isNot(contains('GST')));
      final legacy = pdfText(await buildRideInvoicePdf(RideRecord(ride()), company: oldServer));
      expect(legacy, contains('Ride invoice'));
      expect(legacy, contains('GST'));
    });

    test('Gora Captain branding (Dec 2026): the name, the logo image, the footer — amounts as before', () async {
      final bytes = await buildRideInvoicePdf(RideRecord(ride()), company: withGst);
      final text = pdfText(bytes);
      expect(text, contains('GORA CAPTAIN'));
      expect(text, contains('Gora Captain'));
      expect(text, contains('TAX INVOICE'), reason: 'the kind of document is unchanged');
      expect(await invoiceLogo(), isNotNull, reason: 'the logo asset loads, so the header has it');
    });
  });

  // ── 14: SOS (C4) ─────────────────────────────────────────────────────────
  group('SOS wording', () {
    test('alerted only when the server escalated it', () {
      expect(sosOutcomeOf({'success': true, 'escalated': true}), SosOutcome.escalated);
      expect(sosOutcomeOf({'success': true, 'escalated': false}), SosOutcome.recorded);
      expect(sosOutcomeOf({'success': true}), SosOutcome.recorded, reason: 'an older server');
      expect(sosOutcomeOf({'error': 'x'}), SosOutcome.failed);
      expect(sosOutcomeText(SosOutcome.escalated), 'Gora safety team has been alerted');
      expect(sosOutcomeText(SosOutcome.recorded), 'Your SOS has been recorded. Call 112 now for immediate help.');
      for (final f in ['lib/features/account/pages/sos_page.dart', 'lib/features/home/pages/home_page.dart',
          'lib/features/ride/pages/emergency_actions_page.dart']) {
        final src = _read(f);
        expect(src.contains('control room has your location'), isFalse, reason: f);
        expect(src.contains('will see your location and call you'), isFalse, reason: f);
      }
    });

    for (final (escalated, text) in [
      (true, 'Gora safety team has been alerted'),
      (false, 'Your SOS has been recorded. Call 112 now for immediate help.'),
      (null, 'Your SOS has been recorded. Call 112 now for immediate help.'),
    ]) {
      testWidgets('emergency screen, escalated: $escalated → "$text"; 112 first', (tester) async {
        _phone(tester, const Size(420, 1600));
        SupportContact.resetForTest();
        final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'),
            (c) async => c.method == 'isLocationServiceEnabled' ? false : null);
        m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (c) async => true);
        addTearDown(() {
          m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'), null);
          m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), null);
        });
        _api = (r) {
          if (r.url.path.endsWith('/support/sos-alert')) return _json({'success': true, if (escalated != null) 'escalated': escalated});
          if (r.url.path.endsWith('/app-config')) return _json({'config': {}});
          if (r.url.path.endsWith('/sos-contacts')) return _json({'contacts': []});
          return null;
        };
        await _withApi(() async {
          await tester.pumpWidget(_app(const EmergencyActionsPage(rideId: 'r1')));
          await _pumpFor(tester, 800);
          expect(find.text(text), findsOneWidget);
          final call = tester.getRect(find.byKey(const ValueKey('sos-call-112')));
          expect(call.top, lessThan(tester.getRect(find.text('Call Police').first).top), reason: '112 before everything else');
          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFor(tester, 200);
        });
      });
    }

    test('the confirm before an SOS promises no call back', () {
      expect(sosConfirmText, contains('call 112'));
      expect(hiStrings[sosConfirmText], isNotNull);
    });
  });

  // ── 17: version ──────────────────────────────────────────────────────────
  test('the version: 1.6.8+21, then 1.7.0+22 (fix round s2), 1.7.1+23, 1.7.2+24, 1.7.3+25, 1.7.4+26, 1.7.5+27, 1.7.6+28, 1.7.7+29, 1.7.8+30, 1.7.9+31, now 1.8.0+32', () {
    expect(appVersion, '1.8.0');
    expect(RegExp(r'^version:\s*1\.8\.0\+32\s*$', multiLine: true).hasMatch(_read('pubspec.yaml')), isTrue);
  });
}

