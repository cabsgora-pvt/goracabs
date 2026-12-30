import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/config/app_version.dart';
import 'package:customer_app/main.dart' show kRiderOrientations;
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/login_screen.dart';
import 'package:customer_app/screens/otp_screen.dart';
import 'package:customer_app/screens/settings_screen.dart';
import 'package:customer_app/screens/signup_screen.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/services/update_gate.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/app_contact.dart';
import 'package:customer_app/utils/sms_otp.dart';
import 'package:customer_app/utils/store_links.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Rider v1.7.9 — store readiness (Google Play / App Store):
//
//  A  One store link per platform (config.versions.{android,ios}; an older
//     server's single `version` block as the fallback). None set → no "Rate
//     us", no update button, and the share text links the website. An iPhone
//     never gets a Google Play link.
//  B  Legal: the Privacy Policy / Terms are the web pages (config.links, then
//     config.legal, then goracabs.com). Login and sign-up say "By continuing
//     you agree…" with working links; verify-otp carries the policy versions.
//  C  Sign-up asks for no ID number / ID proof.
//  D  The live-trip link is only ever the share-token one (no /track/<rideId>).
//  E  iOS project: usage strings, iOS 15, iPhone only, portrait, privacy
//     manifest, Podfile. Android: portrait.
//  F  Assets: the siren, the WebP backgrounds, the unused images gone.
//
// Every call goes to a MockClient; send-otp is never requested.
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json; charset=utf-8'});

const _play = 'https://play.google.com/store/apps/details?id=com.gora.gora_cabs';
const _appStore = 'https://apps.apple.com/in/app/gora-cabs/id6700000000';

Map<String, dynamic> config = {'app': 'user'};
final requests = <http.Request>[];
final launched = <String>[];
final shared = <String>[];

MockClient get client => MockClient((req) async {
      requests.add(req);
      final p = req.url.path;
      if (p.endsWith('/send-otp')) fail('send-otp must never be called from tests');
      if (p.endsWith('/app-config')) return _json({'config': config});
      if (p.endsWith('/verify-otp')) return _json({'error': 'Invalid OTP'}, 400);
      if (p.endsWith('/auth/user/register')) return _json({'error': 'Stopped by the test'}, 400);
      return _json({});
    });

Future<T> act<T>(Future<T> Function() body) => http.runWithClient(body, () => client);

Widget _app(Widget home) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: AppTheme.lightTheme, home: home),
    );

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _wait(WidgetTester tester, int ms) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The tappable span [text] inside the RichText under [key].
TapGestureRecognizer _link(WidgetTester tester, Key key, String text) {
  final rich = tester.widget<RichText>(find.descendant(of: find.byKey(key), matching: find.byType(RichText)).first);
  TextSpan? hit;
  rich.text.visitChildren((s) {
    if (s is TextSpan && s.text == text) hit = s;
    return hit == null;
  });
  expect(hit, isNotNull, reason: text);
  return hit!.recognizer! as TapGestureRecognizer;
}

class _NoSms implements SmsCodeSource {
  @override
  Future<String?> listen() => Future<String?>.value(null);
  @override
  Future<void> stop() async {}
}

void main() {
  setUp(() {
    config = {'app': 'user'};
    requests.clear();
    launched.clear();
    shared.clear();
    SharedPreferences.setMockInitialValues({'user_token': 't'});
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (call) async {
      final url = (call.arguments as Map?)?['url'];
      if (url is String) launched.add(url);
      return true;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/share'), (call) async {
      final text = (call.arguments as Map?)?['text'];
      if (text is String) shared.add(text);
      return 'dev.fluttercommunity.plus/share/unavailable';
    });
  });

  // ── A · store links per platform ─────────────────────────────────────────
  group('A · store links per platform', () {
    final both = {
      'versions': {
        'android': {'latestVersion': '1.8.0', 'minVersion': '1.7.0', 'forceUpdate': false, 'message': 'a', 'storeUrl': _play},
        'ios': {'latestVersion': '1.9.0', 'minVersion': '1.6.0', 'forceUpdate': true, 'message': 'i', 'storeUrl': _appStore},
      },
      'version': {'latestVersion': '1.8.0', 'minVersion': '1.7.0', 'storeUrl': _play},
    };

    test('each platform reads its own block', () {
      expect(StoreLinks.storeUrlOf(both, on: StorePlatform.android), _play);
      expect(StoreLinks.storeUrlOf(both, on: StorePlatform.ios), _appStore);
      final a = AppVersionPolicy.fromConfig(both, platform: StorePlatform.android)!;
      final i = AppVersionPolicy.fromConfig(both, platform: StorePlatform.ios)!;
      expect((a.latestVersion, a.minVersion, a.forceUpdate, a.message), ('1.8.0', '1.7.0', false, 'a'));
      expect((i.latestVersion, i.minVersion, i.forceUpdate, i.message), ('1.9.0', '1.6.0', true, 'i'));
    });

    test('an older server (only `version`): its block for both; the Play link never on iOS', () {
      final old = {'version': {'latestVersion': '1.8.0', 'minVersion': '1.7.0', 'storeUrl': _play}};
      expect(StoreLinks.storeUrlOf(old, on: StorePlatform.android), _play);
      expect(StoreLinks.storeUrlOf(old, on: StorePlatform.ios), '');
      expect(AppVersionPolicy.fromConfig(old, platform: StorePlatform.ios)!.minVersion, '1.7.0');
      expect(AppVersionPolicy.fromConfig(old, platform: StorePlatform.ios)!.hasStore, isFalse);
      // A Play link put in the iOS slot by mistake is dropped too.
      expect(StoreLinks.storeUrlOf({'versions': {'ios': {'storeUrl': 'market://details?id=x'}}}, on: StorePlatform.ios), '');
      expect(StoreLinks.storeUrlOf({'versions': {'ios': {'storeUrl': _play}}}, on: StorePlatform.ios), '');
    });

    test('none set, not https, or no config: no link; the share text links the website', () {
      expect(StoreLinks.storeUrlOf({'version': {'storeUrl': ''}}, on: StorePlatform.android), '');
      expect(StoreLinks.storeUrlOf({'version': {'storeUrl': 'http://example.com/app'}}, on: StorePlatform.android), '');
      expect(StoreLinks.storeUrlOf({'version': {'storeUrl': 'javascript:alert(1)'}}, on: StorePlatform.android), '');
      expect(StoreLinks.storeUrlOf(null, on: StorePlatform.ios), '');
      expect(StoreLinks.shareUrlOf({'version': {'storeUrl': ''}}, on: StorePlatform.android), 'https://goracabs.com');
      expect(StoreLinks.shareUrlOf(both, on: StorePlatform.ios), _appStore);
      expect(AppVersionPolicy.fromConfig(const {'app': 'user'}), isNull);
    });

    test('the phone\'s platform: overridable, and sent with the config request', () async {
      expect(StoreLinks.platform, StorePlatform.android, reason: 'flutter_tester runs as Android');
      await act(() => ApiService.getAppConfig(force: true));
      expect(requests.last.url.queryParameters, {'app': 'user', 'platform': 'android'});
      StoreLinks.debugPlatform = StorePlatform.ios;
      ApiService.resetConfigCaches();
      await act(() => ApiService.getAppConfig(force: true));
      expect(requests.last.url.queryParameters, {'app': 'user', 'platform': 'ios'});
      expect(StoreLinks.storeUrlOf(both), _appStore);
    });

    Future<void> showGate(WidgetTester tester, AppVersionPolicy p) async {
      UpdateGate.currentVersion = '1.7.9';
      UpdateGate.apply(p);
      await tester.pumpWidget(MaterialApp(theme: AppTheme.lightTheme, home: const UpdateOverlay(child: Scaffold())));
      await tester.pump();
    }

    testWidgets('required update, no store link: says to update from the store, no dead button', (tester) async {
      await showGate(tester, const AppVersionPolicy(minVersion: '9.0.0'));
      expect(find.byKey(const ValueKey('update-required')), findsOneWidget);
      expect(find.byKey(const ValueKey('update-store')), findsNothing);
      expect(find.text('Please update Gora Cabs from your app store.'), findsOneWidget);
    });

    testWidgets('required update with a store link: the button opens it', (tester) async {
      await showGate(tester, const AppVersionPolicy(minVersion: '9.0.0', storeUrl: _appStore));
      expect(find.byKey(const ValueKey('update-no-store')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('update-store')));
      await tester.pump();
      expect(launched, [_appStore]);
    });

    testWidgets('optional update: the banner\'s Update button only with a store link', (tester) async {
      await showGate(tester, const AppVersionPolicy(latestVersion: '9.0.0'));
      expect(find.byKey(const ValueKey('update-banner')), findsOneWidget);
      expect(find.byKey(const ValueKey('update-banner-store')), findsNothing);
      UpdateGate.reset();
      await showGate(tester, const AppVersionPolicy(latestVersion: '9.0.0', storeUrl: _play));
      await tester.tap(find.byKey(const ValueKey('update-banner-store')));
      await tester.pump();
      expect(launched, [_play]);
    });

    test('an iOS update check never offers the Play link', () async {
      StoreLinks.debugPlatform = StorePlatform.ios;
      config = {'app': 'user', 'version': {'latestVersion': '9.0.0', 'minVersion': '9.0.0', 'storeUrl': _play}};
      await act(() => UpdateGate.check(force: true));
      expect(UpdateGate.state.value.level, UpdateLevel.required);
      expect(UpdateGate.state.value.policy!.storeUrl, '');
    });

    Future<void> openSettings(WidgetTester tester) async {
      _size(tester, const Size(400, 2400));
      await act(() async {
        await tester.pumpWidget(_app(const SettingsScreen()));
        await _wait(tester, 400);
      });
    }

    testWidgets('Settings on Android: Rate us opens the Play page; Share links it', (tester) async {
      config = {'app': 'user', ...both};
      await openSettings(tester);
      expect(find.text('Rate us on Play Store'), findsOneWidget);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('settings-rate-us')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('settings-share-app')));
        await tester.pump();
      });
      expect(launched, [_play]);
      expect(shared.single, contains(_play));
    });

    testWidgets('Settings on iOS: Rate us opens the App Store page; Share links it', (tester) async {
      StoreLinks.debugPlatform = StorePlatform.ios;
      config = {'app': 'user', ...both};
      await openSettings(tester);
      expect(find.text('Rate us on the App Store'), findsOneWidget);
      await act(() async {
        await tester.tap(find.byKey(const ValueKey('settings-rate-us')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('settings-share-app')));
        await tester.pump();
      });
      expect(launched, [_appStore]);
      expect(shared.single, contains(_appStore));
      expect(shared.single, isNot(contains('play.google.com')));
    });

    for (final ios in [false, true]) {
      testWidgets('Settings, no store link for ${ios ? 'iOS' : 'Android'}: no Rate us; Share links the website',
          (tester) async {
        if (ios) StoreLinks.debugPlatform = StorePlatform.ios;
        // An older server with only the Android Play link: nothing for an iPhone.
        config = {'app': 'user', 'version': {'storeUrl': ios ? _play : ''}};
        await openSettings(tester);
        expect(find.byKey(const ValueKey('settings-rate-us')), findsNothing);
        await act(() async {
          await tester.tap(find.byKey(const ValueKey('settings-share-app')));
          await tester.pump();
        });
        expect(shared.single, contains('https://goracabs.com'));
        expect(shared.single, isNot(contains('play.google.com')));
      });
    }

    test('the referral share uses the same per-platform link (source)', () {
      final src = File('lib/screens/offers_screen.dart').readAsStringSync();
      expect(src, contains('StoreLinks.shareUrlOf(_cfg)'));
      expect(src, isNot(contains('play.google.com')));
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        expect(f.readAsStringSync(), isNot(contains('play.google.com/store/apps/details?id=')),
            reason: '${f.path}: no hard-coded Play link');
      }
    });
  });

  // ── B · legal pages and consent ──────────────────────────────────────────
  group('B · legal pages and consent', () {
    test('legal links: config.links, then config.legal, then goracabs.com', () {
      final cfg = {
        'links': {'privacyUrl': 'https://goracabs.com/p-new', 'termsUrl': 'https://goracabs.com/t-new'},
        'legal': {'privacyUrl': 'https://goracabs.com/p-old', 'termsUrl': 'https://goracabs.com/t-old'},
      };
      expect(legalUrlOf(cfg, terms: false), 'https://goracabs.com/p-new');
      expect(legalUrlOf(cfg, terms: true), 'https://goracabs.com/t-new');
      expect(legalUrlOf({'legal': cfg['legal']}, terms: true), 'https://goracabs.com/t-old');
      expect(legalUrlOf({'links': {'termsUrl': 'ftp://x'}}, terms: true), 'https://goracabs.com/terms');
      expect(legalUrlOf(null, terms: false), 'https://goracabs.com/privacy');
    });

    test('the policy versions: both, or none (an older server)', () {
      expect(consentVersionsOf({'legal': {'termsVersion': '2026-12', 'privacyVersion': '2026-11'}}),
          {'terms': '2026-12', 'privacy': '2026-11'});
      expect(consentVersionsOf({'legal': {'termsVersion': '2026-12'}}), isNull);
      expect(consentVersionsOf({'legal': {'termsUrl': 'https://goracabs.com/terms'}}), isNull);
      expect(consentVersionsOf(null), isNull);
    });

    test('verify-otp: consent only when there is one', () async {
      await act(() => ApiService.verifyOtp('9876543210', '123456', consent: {'terms': 'a', 'privacy': 'b'}));
      await act(() => ApiService.verifyOtp('9876543210', '123456'));
      final bodies = requests.where((r) => r.url.path.endsWith('/verify-otp')).map((r) => jsonDecode(r.body)).toList();
      expect(bodies[0], {'phone': '9876543210', 'otp': '123456', 'consent': {'terms': 'a', 'privacy': 'b'}});
      expect(bodies[1], {'phone': '9876543210', 'otp': '123456'});
    });

    testWidgets('the OTP screen sends the versions shown at sign-in', (tester) async {
      final real = SmsOtp.source;
      SmsOtp.source = _NoSms();
      addTearDown(() => SmsOtp.source = real);
      config = {'app': 'user', 'legal': {'termsVersion': 't-3', 'privacyVersion': 'p-2'}};
      await act(() async {
        await tester.pumpWidget(_app(const OtpScreen(phone: '9876543210')));
        await _wait(tester, 300);
        await tester.enterText(find.byKey(const ValueKey('otp-field')), '482913');
        await _wait(tester, 300);
      });
      final verify = requests.where((r) => r.url.path.endsWith('/verify-otp')).single;
      expect(jsonDecode(verify.body)['consent'], {'terms': 't-3', 'privacy': 'p-2'});
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('login: "By continuing you agree…" and the links open the web pages', (tester) async {
      config = {
        'app': 'user',
        'links': {'termsUrl': 'https://goracabs.com/terms-v3', 'privacyUrl': 'https://goracabs.com/privacy-v2'},
      };
      _size(tester, const Size(400, 900));
      await act(() async {
        await ApiService.getAppConfig();
        await tester.pumpWidget(_app(const LoginScreen()));
        await _wait(tester, 300);
      });
      expect(find.byKey(const ValueKey('login-legal')), findsOneWidget);
      await act(() async {
        _link(tester, const ValueKey('login-legal'), 'Terms & Conditions').onTap!();
        await _wait(tester, 200);
        _link(tester, const ValueKey('login-legal'), 'Privacy Policy').onTap!();
        await _wait(tester, 200);
      });
      expect(launched, ['https://goracabs.com/terms-v3', 'https://goracabs.com/privacy-v2']);
      await tester.pumpWidget(const SizedBox());
    });

    test('no in-app copy of the policy or terms is left', () {
      final src = File('lib/screens/legal_screens.dart').readAsStringSync();
      expect(src, isNot(contains('class RiderPrivacyScreen')));
      expect(src, isNot(contains('class RiderTermsScreen')));
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final s = f.readAsStringSync();
        expect(s.contains('RiderPrivacyScreen') || s.contains('RiderTermsScreen'), isFalse, reason: f.path);
      }
    });
  });

  // ── C · sign-up without ID ───────────────────────────────────────────────
  group('C · sign-up', () {
    testWidgets('no ID number, no ID proof; the consent line with links instead of a tick box', (tester) async {
      _size(tester, const Size(400, 1400));
      await act(() async {
        await tester.pumpWidget(_app(const SignupScreen(phone: '9876543210')));
        await _wait(tester, 300);
      });
      expect(find.textContaining('ID Number'), findsNothing);
      expect(find.textContaining('ID Proof'), findsNothing);
      expect(find.textContaining('ID number'), findsNothing);
      expect(find.byType(Checkbox), findsNothing);
      expect(find.byKey(const ValueKey('signup-legal')), findsOneWidget);
      await act(() async {
        _link(tester, const ValueKey('signup-legal'), 'Privacy Policy').onTap!();
        await _wait(tester, 200);
      });
      expect(launched, ['https://goracabs.com/privacy']);
    });

    testWidgets('the register call carries no idNumber', (tester) async {
      _size(tester, const Size(400, 1400));
      await act(() async {
        await tester.pumpWidget(_app(const SignupScreen(phone: '9876543210')));
        await _wait(tester, 300);
        await tester.enterText(find.widgetWithText(TextField, 'Enter your full name'), 'Asha Mehta');
        await tester.enterText(find.widgetWithText(TextField, 'Type to search city'), 'Jodhpur');
        await tester.pump();
        await tester.tap(find.widgetWithText(ElevatedButton, 'Create Account'));
        await _wait(tester, 500);
      });
      final body = jsonDecode(requests.where((r) => r.url.path.endsWith('/auth/user/register')).single.body) as Map;
      expect(body['name'], 'Asha Mehta');
      expect(body.containsKey('idNumber'), isFalse);
      await tester.pump(const Duration(seconds: 5));
    });

    test('the source has no ID fields or their checks left', () {
      final src = File('lib/screens/signup_screen.dart').readAsStringSync();
      for (final gone in ['_idNumberController', '_idPhotoBytes', '_captureIdPhoto', 'ID Proof', 'ID Number', 'idNumber']) {
        expect(src, isNot(contains(gone)), reason: gone);
      }
    });

    test('mailto: the subject is %20-encoded, never "+"', () {
      final u = mailtoUri('support@goracabs.com', subject: 'Gora Cabs support');
      expect(u.toString(), 'mailto:support@goracabs.com?subject=Gora%20Cabs%20support');
      expect(u.toString(), isNot(contains('+')));
    });
  });

  // ── D · no ride-id tracking links ────────────────────────────────────────
  test('D · lib/ builds the live-trip link only from the share token', () {
    final rideIdLink = RegExp(r'/track/\$\{?(widget\.)?(rideId|ride\w*Id|id|_id)\b');
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        expect(rideIdLink.hasMatch(line), isFalse, reason: '${f.path}:${i + 1}: $line');
        if (line.contains("/track/")) {
          expect(line, contains('encodeComponent(token)'), reason: '${f.path}:${i + 1}: $line');
        }
      }
    }
  });

  // ── E · platform files ───────────────────────────────────────────────────
  group('E · iOS and Android project', () {
    final plist = File('ios/Runner/Info.plist').readAsStringSync();

    String? plistString(String key) =>
        RegExp('<key>${RegExp.escape(key)}</key>\\s*<string>([^<]*)</string>').firstMatch(plist)?.group(1);
    List<String> plistArray(String key) {
      final m = RegExp('<key>${RegExp.escape(key)}</key>\\s*<array>(.*?)</array>', dotAll: true).firstMatch(plist);
      return m == null ? [] : RegExp(r'<string>([^<]*)</string>').allMatches(m.group(1)!).map((x) => x.group(1)!).toList();
    }

    test('Info.plist: the usage strings, name, export answer, languages, UPI apps, portrait', () {
      expect(plistString('NSLocationWhenInUseUsageDescription'),
          'Gora uses your location to set your pickup, show nearby drivers and track your trip.');
      expect(plistString('NSLocationAlwaysAndWhenInUseUsageDescription'), contains('only asks for your location while you are using it'));
      expect(plistString('NSCameraUsageDescription'), contains('parcel'));
      expect(plistString('NSCameraUsageDescription'), contains('profile photo'));
      expect(plistString('NSPhotoLibraryUsageDescription'), contains('profile photo'));
      expect(plistString('NSMicrophoneUsageDescription'), isNotEmpty);
      expect(plistString('CFBundleDisplayName'), 'Gora Cabs');
      expect(plist, isNot(contains('UIStatusBarHidden')));
      expect(RegExp(r'<key>ITSAppUsesNonExemptEncryption</key>\s*<false/>').hasMatch(plist), isTrue);
      expect(plistArray('CFBundleLocalizations'), ['en', 'hi']);
      expect(plistArray('LSApplicationQueriesSchemes'), ['tez', 'phonepe', 'paytmmp', 'credpay', 'bhim', 'upi']);
      expect(plistArray('UISupportedInterfaceOrientations'), ['UIInterfaceOrientationPortrait']);
    });

    test('Xcode project: iOS 15 everywhere, iPhone only, the privacy manifest in Resources', () {
      final pbx = File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
      final targets = RegExp(r'IPHONEOS_DEPLOYMENT_TARGET = ([0-9.]+);').allMatches(pbx).map((m) => m.group(1)).toList();
      expect(targets, ['15.0', '15.0', '15.0']);
      final families = RegExp(r'TARGETED_DEVICE_FAMILY = ([^;]+);').allMatches(pbx).map((m) => m.group(1)).toSet();
      expect(families, {'1'});
      expect(RegExp(r'PrivacyInfo\.xcprivacy in Resources \*/,').hasMatch(pbx), isTrue, reason: 'in the Resources phase');
      expect(RegExp(r'/\* PrivacyInfo\.xcprivacy \*/ = \{isa = PBXFileReference;').hasMatch(pbx), isTrue);
      expect(File('ios/Flutter/AppFrameworkInfo.plist').readAsStringSync(), contains('<string>15.0</string>'));
    });

    test('privacy manifest: no tracking, what is collected, the API reasons', () {
      final p = File('ios/Runner/PrivacyInfo.xcprivacy').readAsStringSync();
      expect(RegExp(r'<key>NSPrivacyTracking</key>\s*<false/>').hasMatch(p), isTrue);
      for (final t in ['Name', 'PhoneNumber', 'PreciseLocation', 'PaymentInfo', 'PurchaseHistory', 'AudioData',
          'PhotosorVideos', 'OtherUserContent', 'UserID']) {
        expect(p, contains('<string>NSPrivacyCollectedDataType$t</string>'), reason: t);
      }
      expect(p, isNot(contains('<key>NSPrivacyCollectedDataTypeTracking</key>\n\t\t\t<true/>')));
      for (final r in ['CA92.1', 'C617.1', '35F9.1', 'E174.1']) {
        expect(p, contains('<string>$r</string>'), reason: r);
      }
    });

    test('Podfile: iOS 15, only the permissions the app uses; the xcconfigs include the Pods', () {
      final pod = File('ios/Podfile').readAsStringSync();
      expect(pod, contains("platform :ios, '15.0'"));
      for (final on in ['PERMISSION_LOCATION_WHENINUSE=1', 'PERMISSION_CAMERA=1', 'PERMISSION_PHOTOS=1', 'PERMISSION_MICROPHONE=1']) {
        expect(pod, contains(on));
      }
      expect(pod, contains('PERMISSION_LOCATION=0'));
      expect(pod, contains('PERMISSION_CONTACTS=0'));
      expect(File('ios/Flutter/Debug.xcconfig').readAsStringSync(),
          contains('#include? "Pods/Target Support Files/Pods-Runner/Pods-Runner.debug.xcconfig"'));
      expect(File('ios/Flutter/Release.xcconfig').readAsStringSync(),
          contains('#include? "Pods/Target Support Files/Pods-Runner/Pods-Runner.release.xcconfig"'));
    });

    test('portrait on Android too: the manifest and the app at start', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      final activity = RegExp(r'<activity[^>]*android:name="\.MainActivity"[^>]*>', dotAll: true).firstMatch(manifest)!.group(0)!;
      expect(activity, contains('android:screenOrientation="portrait"'));
      expect(kRiderOrientations, [DeviceOrientation.portraitUp]);
      expect(File('lib/main.dart').readAsStringSync(), contains('SystemChrome.setPreferredOrientations(kRiderOrientations)'));
    });

    // Bumped since: 1.8.0+24 (fix round s2), 1.8.1+25 (push + Google sign-in), 1.8.2+26 (batch 2026-12-16), 1.8.3+27 (RideCheck, lost item, auto-share, extra km), 1.8.4+28 (orange round), 1.8.5+29 (review 2 red), 1.8.6+30 (review 2 rest), 1.8.7+31 (analysis 3: scheduled rides, ride tickets, bill push, wallet confirm), 1.8.8+32 (live-test fixes: paid cash, pickup wording), now 1.8.9+33 (edge-to-edge on older Android, R8 resource shrinking). The build number only grows.
    test('version 1.8.9+33', () {
      expect(kAppVersion, '1.8.9');
      expect(File('pubspec.yaml').readAsStringSync(), contains('\nversion: 1.8.9+33\n'));
    });
  });

  // ── F · assets ───────────────────────────────────────────────────────────
  group('F · assets', () {
    test('the siren: a short looping WAV, declared in pubspec', () {
      final f = File('assets/sounds/siren.wav');
      final b = f.readAsBytesSync();
      expect(b.length, lessThan(300 * 1024));
      expect(String.fromCharCodes(b.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(b.sublist(8, 12)), 'WAVE');
      final d = ByteData.sublistView(b);
      expect(d.getUint16(22, Endian.little), 1, reason: 'mono');
      expect(d.getUint32(24, Endian.little), 22050);
      expect(File('pubspec.yaml').readAsStringSync(), contains('- assets/sounds/siren.wav'));
    });

    test('the login / OTP backgrounds are WebP, and the screens use them', () {
      for (final n in ['login_bg', 'otp_bg']) {
        final b = File('assets/images/$n.webp').readAsBytesSync();
        expect(String.fromCharCodes(b.sublist(8, 12)), 'WEBP', reason: n);
        expect(b.length, lessThan(500 * 1024), reason: n);
      }
      expect(File('lib/screens/login_screen.dart').readAsStringSync(), contains('assets/images/login_bg.webp'));
      expect(File('lib/screens/signup_screen.dart').readAsStringSync(), contains('assets/images/login_bg.webp'));
      expect(File('lib/screens/otp_screen.dart').readAsStringSync(), contains('assets/images/otp_bg.webp'));
    });

    test('the unused images are gone and nothing asks for them', () {
      const gone = [
        '123456789.png', '123456123.png', 'applogo.png', 'auto.jpg', 'auto2.jpg', 'bike.png', 'economy-16-9.png',
        'economy.png', 'ev-auto.png', 'hiredriver.png', 'logo.jpeg', 'mini-truck.png', 'ola.png', 'out-station.png',
        'outstation.png', 'outstation2.png', 'parcel.jpg', 'query.jpg', 'rental.png', 'scooter.png',
        'splashscreen.jpeg', 'texi-16-9.png', 'texi-bluebg.png', 'texi.png', 'texi2-16-9.png', 'texi2.png',
        'texi20.png', 'texi3-16-9.png', 'texi3.png',
      ];
      final sources = [
        for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
          f.readAsStringSync(),
        File('pubspec.yaml').readAsStringSync(),
      ].join('\n');
      for (final n in gone) {
        expect(File('assets/images/$n').existsSync(), isFalse, reason: n);
        expect(sources, isNot(contains('images/$n')), reason: n);
      }
      // Every image the app names is there.
      for (final m in RegExp(r"assets/images/[A-Za-z0-9_./-]+\.(png|jpe?g|webp)").allMatches(sources)) {
        expect(File(m.group(0)!).existsSync(), isTrue, reason: m.group(0));
      }
    });
  });
}
