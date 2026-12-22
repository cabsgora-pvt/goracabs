import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/hi_account.dart';
import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/l10n/strings_hi.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/delete_account_screen.dart';
import 'package:customer_app/screens/login_screen.dart';
import 'package:customer_app/screens/notifications_screen.dart';
import 'package:customer_app/screens/offers_screen.dart';
import 'package:customer_app/screens/profile_screen.dart';
import 'package:customer_app/screens/settings_screen.dart';
import 'package:customer_app/screens/signup_screen.dart';
import 'package:customer_app/screens/support_screen.dart';
import 'package:customer_app/screens/welcome_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/net_errors.dart';

// Hindi and dark mode for the account screens: login / sign-up, profile,
// settings, emergency contacts, help & support, notifications, offers,
// delete account, legal, the account-hold and update notices.
//
// 1. Every `'…'.tr` / `'…'.trf(…)` literal in those files has a Hindi entry
//    (hiAccount, or hiCore for the shared language / theme words), with the
//    same {placeholders}.
// 2. In Hindi the screens show Hindi and nothing overflows at 320 px.
// 3. On the dark theme the cards, panels and pages are not light fills.

/// The files whose strings live in hiAccount.
const _files = [
  'lib/screens/login_screen.dart',
  'lib/screens/otp_screen.dart',
  'lib/screens/signup_screen.dart',
  'lib/screens/welcome_screen.dart',
  'lib/screens/splash_screen.dart',
  'lib/screens/profile_screen.dart',
  'lib/screens/settings_screen.dart',
  'lib/screens/support_screen.dart',
  'lib/screens/notifications_screen.dart',
  'lib/screens/offers_screen.dart',
  'lib/screens/delete_account_screen.dart',
  'lib/screens/legal_screens.dart',
  'lib/screens/language_screen.dart',
  'lib/widgets/premium.dart',
  'lib/widgets/account_hold.dart',
  'lib/services/update_gate.dart',
  'lib/utils/net_errors.dart',
  'lib/utils/otp_send.dart',
];

/// A small Dart lexer: every string literal directly followed by `.tr` or
/// `.trf(`, skipping comments and walking into `${…}` interpolations. A
/// literal that itself interpolates is reported separately — its key would
/// change with the data, so it could never be translated.
class _TrScan {
  final String s;
  final keys = <String>[];
  final interpolated = <String>[];
  _TrScan(this.s) {
    _code(0);
  }

  String? _at(int i) => i < s.length ? s[i] : null;
  static bool _ident(String c) => RegExp(r'[A-Za-z0-9_$]').hasMatch(c);

  /// Code from [i]; with [untilBrace], up to and past the `}` closing a `${`.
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
    if (RegExp(r'\s*\.trf?\b').matchAsPrefix(s, j) != null) {
      (interp ? interpolated : keys).add(buf.toString());
    }
    return j;
  }
}

Set<String> _placeholders(String s) => RegExp(r'\{(\w+)\}').allMatches(s).map((m) => m.group(1)!).toSet();

// ── Widget harness ──────────────────────────────────────────────────────────

final _config = {
  'config': {
    'support': {
      'phone': '9876543210',
      'email': 'help@gora.test',
      'whatsapp': '9876543210',
      'address': 'MG Road, Ahmedabad',
    },
    'offers': [
      {'title': 'Monsoon offer', 'desc': 'Flat ₹50 off on cabs', 'code': 'RAIN50', 'validity': 'Till 30 Nov'},
    ],
    'coupons': [
      {'code': 'SAVE20', 'desc': '20% off your ride', 'service': 'taxi'},
      {'code': 'ALL10', 'desc': '10% off', 'service': 'all'},
    ],
    // Refer & Earn is shown only while the admin has it on.
    'referral': {'enabled': true, 'rewardAmount': 100},
  },
};

MockClient get _client => MockClient((req) async {
      final p = req.url.path;
      Object body = const {};
      if (p.endsWith('/app-config')) body = _config;
      if (p.endsWith('/faqs')) body = {'faqs': []};
      if (p.endsWith('/auth/user/referral')) {
        body = {'enabled': true, 'code': 'GORA123', 'rewardAmount': 100, 'referredCount': 3, 'referralEarnings': 300};
      }
      if (p.endsWith('/auth/user/notifications')) {
        body = {
          'notifications': [
            {'title': 'Weekend offer', 'body': 'Ride more, pay less.', 'type': 'broadcast', 'sentAt': DateTime.now().toIso8601String()},
          ],
        };
      }
      if (p.endsWith('/user/support/tickets')) {
        body = {
          'tickets': [
            {
              'id': 't1',
              'subject': 'Refund not received',
              'status': 'in_progress',
              'messages': [
                {'sender': 'user', 'message': 'Hi'},
                {'sender': 'admin', 'message': 'Looking into it'},
              ],
              'updatedAt': '2026-11-20T09:30:00.000Z',
            },
          ],
        };
      }
      if (p.endsWith('/auth/user/account-request')) {
        body = {
          'reasons': const [
            'I no longer need the app',
            'I have another account',
            'Privacy concerns',
            'Too expensive',
            'Bad experience',
            'Other',
          ],
          'requests': const [],
        };
      }
      return http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json; charset=utf-8'});
    });

Widget _app(Widget home, {ThemeData? theme}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(theme: theme ?? AppTheme.lightTheme, home: home),
    );

/// Shows [screen] at [size], runs [check] on it, and fails on any layout
/// overflow (with the widget that overflowed in the message).
Future<void> _show(
  WidgetTester tester,
  Widget screen, {
  Size size = const Size(320, 568),
  ThemeData? theme,
  Future<void> Function()? check,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(screen, theme: theme));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      if (check != null) await check();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    }, () => _client);
  } finally {
    FlutterError.onError = previous;
  }
  expect(overflows, isEmpty, reason: 'layout overflow at ${size.width.toInt()} px');
}

Future<void> _tap(WidgetTester tester, Finder f) => http.runWithClient(() async {
      await tester.tap(f);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }, () => _client);

/// Opaque light fills (pages, cards, panels, sheets) on screen. Buttons are
/// left out: a white button on a blue banner is meant to be white.
List<String> _lightFills(WidgetTester tester) {
  bool light(Color? c) => c != null && c.a > 0.5 && c.computeLuminance() > 0.8;
  final bad = <String>[];
  void note(Element e, Color c) => bad.add('${c.toARGB32().toRadixString(16)} at ${e.debugGetCreatorChain(4)}');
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'user_token': 't'});
    for (final name in const ['flutter.baseflow.com/geolocator', 'flutter.baseflow.com/geolocator_android']) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (call) async {
        switch (call.method) {
          case 'isLocationServiceEnabled':
            return true;
          case 'checkPermission':
          case 'requestPermission':
            return 1;
          case 'getCurrentPosition':
          case 'getLastKnownPosition':
            return <String, dynamic>{
              'latitude': 23.0225, 'longitude': 72.5714, 'accuracy': 5.0, 'altitude': 0.0,
              'heading': 0.0, 'speed': 0.0, 'speed_accuracy': 1.0,
              'timestamp': DateTime.now().millisecondsSinceEpoch, 'is_mocked': true,
            };
        }
        return null;
      });
    }
  });

  group('hiAccount covers the account screens', () {
    test('every .tr / .trf literal has a Hindi entry', () {
      final missing = <String>[];
      final interpolated = <String>[];
      var count = 0;
      for (final path in _files) {
        final scan = _TrScan(File(path).readAsStringSync());
        count += scan.keys.length;
        for (final k in scan.keys) {
          if (!hiAccount.containsKey(k) && !hiCore.containsKey(k)) missing.add('$path: $k');
        }
        interpolated.addAll(scan.interpolated.map((k) => '$path: $k'));
      }
      expect(interpolated, isEmpty, reason: r'use {placeholders} with .trf, not $ interpolation, in a .tr key');
      expect(missing, isEmpty, reason: 'add these to lib/l10n/hi_account.dart');
      // The scan really found the strings (it would pass vacuously otherwise).
      expect(count, greaterThan(250));
    });

    test('translations keep their {placeholders} and are real Hindi', () {
      for (final e in hiAccount.entries) {
        expect(_placeholders(e.value), _placeholders(e.key), reason: e.key);
        expect(e.value.trim(), isNotEmpty, reason: e.key);
        expect(RegExp('[ऀ-ॿ]').hasMatch(e.value), isTrue, reason: 'not Hindi: ${e.key}');
      }
    });

    test('the merged map serves them', () {
      L10n.debugSet('hi');
      addTearDown(() => L10n.debugSet('en'));
      expect(hiStrings['Help & Support'], hiAccount['Help & Support']);
      expect('Sent to +91 {phone}'.trf({'phone': '9876543210'}), '+91 9876543210 पर भेजा गया');
      expect(loadFailureMessage(LoadFailure.server, what: 'your wallet'), startsWith('आपका वॉलेट लोड नहीं हो सका'));
      expect(loadFailureMessage(LoadFailure.offline), startsWith('आप ऑफ़लाइन हैं'));
      L10n.debugSet('en');
      expect(loadFailureMessage(LoadFailure.server, what: 'your wallet'), contains("Couldn't load your wallet"));
    });
  });

  group('in Hindi, at 320 px', () {
    setUp(() => L10n.debugSet('hi'));
    tearDown(() => L10n.debugSet('en'));

    testWidgets('settings', (tester) async {
      await _show(tester, const SettingsScreen(), check: () async {
        expect(find.text('सेटिंग्स'), findsOneWidget);
        expect(find.text('इमरजेंसी कॉन्टैक्ट'), findsOneWidget);
        expect(find.text('भाषा'), findsOneWidget); // hiCore
        expect(find.text('Settings'), findsNothing);
        expect(find.text('Emergency Contacts'), findsNothing);
        await tester.scrollUntilVisible(find.text('अकाउंट डिलीट करें'), 200,
            scrollable: find.byType(Scrollable).first);
        expect(find.text('अकाउंट डिलीट करें'), findsOneWidget);
        expect(find.text('नियम और शर्तें'), findsOneWidget);
      });
    });

    testWidgets('emergency contacts', (tester) async {
      await _show(tester, const EmergencyContactsScreen(), check: () async {
        expect(find.text('इमरजेंसी कॉन्टैक्ट'), findsOneWidget);
        expect(find.text('कोई इमरजेंसी कॉन्टैक्ट नहीं जोड़ा गया'), findsOneWidget);
      });
    });

    testWidgets('help & support', (tester) async {
      await _show(tester, const SupportScreen(), check: () async {
        expect(find.text('मदद और सपोर्ट'), findsOneWidget);
        expect(find.text('सपोर्ट टिकट बनाएँ'), findsOneWidget);
        expect(find.text('Help & Support'), findsNothing);
        await tester.scrollUntilVisible(find.text('राइड कैसे कैंसिल करें?'), 200,
            scrollable: find.byType(Scrollable).first);
        expect(find.text('राइड कैसे कैंसिल करें?'), findsOneWidget); // built-in FAQ
        await tester.scrollUntilVisible(find.text('हमें ईमेल करें'), 200, scrollable: find.byType(Scrollable).first);
        expect(find.text('हमें कॉल करें'), findsOneWidget);
        // The row keys stay English in every language.
        expect(find.byKey(const ValueKey('contact-Call Us')), findsOneWidget);
        expect(find.byKey(const ValueKey('contact-Email Us')), findsOneWidget);
      });
    });

    testWidgets('my tickets, new ticket, enquiry', (tester) async {
      await _show(tester, const MyTicketsScreen(), check: () async {
        expect(find.text('मेरे टिकट'), findsOneWidget);
        expect(find.text('जारी है'), findsOneWidget);
        expect(find.text('सपोर्ट ने जवाब दिया — पढ़ने के लिए टैप करें'), findsOneWidget);
      });
      await _show(tester, const CreateTicketScreen(), check: () async {
        expect(find.text('सपोर्ट टिकट बनाएँ'), findsOneWidget);
        expect(find.text('टिकट भेजें'), findsOneWidget);
      });
      await _show(tester, const EnquiryScreen(), check: () async {
        expect(find.text('कोई पूछताछ'), findsOneWidget);
        expect(find.text('पूछताछ भेजें'), findsOneWidget);
      });
    });

    testWidgets('offers: all three tabs', (tester) async {
      await _show(tester, const OffersScreen(), check: () async {
        expect(find.text('ऑफ़र और प्रोमो'), findsOneWidget);
        expect(find.text('चालू ऑफ़र'), findsOneWidget);
        expect(find.text('अगली राइड पर लगाएँ'), findsOneWidget);
        await _tap(tester, find.text('प्रोमो कोड'));
        expect(find.text('SAVE20'), findsOneWidget);
        expect(find.text('राइड'), findsOneWidget); // the coupon's service label
        expect(find.text('सभी राइड'), findsOneWidget);
        await _tap(tester, find.text('रेफ़रल'));
        expect(find.text('रेफ़र करें और कमाएँ'), findsOneWidget);
        expect(find.text('जब कोई दोस्त आपके कोड से साइन अप करके अपनी पहली राइड पूरी करेगा, तब आप दोनों को अपने गोरा वॉलेट में ₹100 मिलेंगे।'),
            findsOneWidget);
        expect(find.text('GORA123'), findsOneWidget);
      });
    });

    testWidgets('notifications', (tester) async {
      await _show(tester, const NotificationsScreen(), check: () async {
        expect(find.text('सूचनाएँ'), findsOneWidget);
        expect(find.text('अभी'), findsOneWidget); // "Just now"
        expect(find.text('Weekend offer'), findsOneWidget); // admin text as written
      });
    });

    testWidgets('delete account', (tester) async {
      await _show(tester, const DeleteAccountScreen(), check: () async {
        expect(find.text('अकाउंट डिलीट करें'), findsOneWidget);
        expect(find.text('आप क्यों जा रहे हैं?'), findsOneWidget);
        expect(find.text('प्राइवेसी की चिंता'), findsOneWidget); // server reason, shown in Hindi
        expect(find.text('कारण चुनें'), findsOneWidget);
      });
    });

    testWidgets('profile, login, welcome, sign-up', (tester) async {
      await _show(tester, const ProfileScreen(), check: () async {
        expect(find.text('प्रोफ़ाइल'), findsOneWidget);
        expect(find.text('निजी जानकारी'), findsOneWidget);
      });
      await _show(tester, const LoginScreen(), check: () async {
        expect(find.text('OTP भेजें'), findsOneWidget);
      });
      await _show(tester, const WelcomeScreen(), check: () async {
        expect(find.text('फ़ोन नंबर से आगे बढ़ें'), findsOneWidget);
      });
      await _show(tester, const SignupScreen(phone: '9876543210'), check: () async {
        expect(find.text('अकाउंट बनाएँ'), findsWidgets);
        // "By continuing, you agree…" with the links inside the Hindi sentence.
        expect(find.textContaining('आगे बढ़कर आप मानते हैं', findRichText: true), findsOneWidget);
      });
      await _show(tester, const LoginScreen(), check: () async {
        expect(find.textContaining('आगे बढ़कर आप मानते हैं', findRichText: true), findsOneWidget);
      });
    });
  });

  group('dark theme: no light panels', () {
    final dark = AppTheme.darkTheme;

    testWidgets('settings and emergency contacts', (tester) async {
      await _show(tester, const SettingsScreen(), theme: dark, check: () async {
        expect(_lightFills(tester), isEmpty);
      });
      await _show(tester, const EmergencyContactsScreen(), theme: dark, check: () async {
        expect(_lightFills(tester), isEmpty);
      });
    });

    testWidgets('help & support, tickets and the enquiry form', (tester) async {
      for (final s in const [SupportScreen(), MyTicketsScreen(), CreateTicketScreen(), EnquiryScreen()]) {
        await _show(tester, s, theme: dark, check: () async {
          expect(_lightFills(tester), isEmpty, reason: '${s.runtimeType}');
        });
      }
    });

    testWidgets('offers: promo codes and referral', (tester) async {
      await _show(tester, const OffersScreen(), theme: dark, check: () async {
        await _tap(tester, find.text('Promo Codes'));
        expect(_lightFills(tester), isEmpty, reason: 'promo codes');
        await _tap(tester, find.text('Referral'));
        expect(_lightFills(tester), isEmpty, reason: 'referral');
      });
    });

    testWidgets('sign-up, notifications, delete account', (tester) async {
      for (final s in const [SignupScreen(phone: '9876543210'), NotificationsScreen(), DeleteAccountScreen()]) {
        await _show(tester, s, theme: dark, check: () async {
          expect(_lightFills(tester), isEmpty, reason: '${s.runtimeType}');
        });
      }
    });
  });
}
