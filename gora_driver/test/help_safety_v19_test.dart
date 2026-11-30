import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/features/account/pages/faq_page.dart';
import 'package:gora_driver/features/account/pages/incentive_page.dart';
import 'package:gora_driver/features/account/pages/misc_pages.dart';
import 'package:gora_driver/features/account/pages/sos_page.dart';
import 'package:gora_driver/features/account/pages/support_page.dart';
import 'package:gora_driver/features/account/support_contact_card.dart';
import 'package:gora_driver/features/registration/widgets/status_views.dart';
import 'package:gora_driver/features/ride/logic/ride_actions.dart';
import 'package:gora_driver/features/ride/logic/trip_end_check.dart';
import 'package:gora_driver/features/ride/pages/emergency_actions_page.dart';
import 'package:gora_driver/features/ride/widgets/nav_map.dart';
import 'package:gora_driver/features/ride/widgets/swipe_to_confirm.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/models/models.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/services/support_contact.dart';
import 'package:gora_driver/utils/call_util.dart';

import 'ride_shell_test.dart' as shell;

// Driver app — help & safety round:
//  A  FAQ from the admin (GET /faqs?for=driver), a corrected built-in list
//  B  "Call Safety Team" and the support screens use App Config → support
//  C  the SOS default contact is the driver's first server SOS contact
//  D  incentives say when the bonus was paid into the wallet
//  E  referral: the reward is paid when Gora approves the referred driver
//  F  the unreachable Driver levels / Rewards / Vehicle info pages are gone
//  G  a ride with no coordinates is not placed in Ahmedabad

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _sent = <http.Request>[];
typedef _Api = http.Response? Function(http.Request r);

Future<T> _withApi<T>(_Api api, Future<T> Function() body) => http.runWithClient(body, () => MockClient((req) async {
      _sent.add(req);
      return api(req) ?? _json({});
    }));

bool _at(http.Request r, String pathEnd) => r.url.path.endsWith(pathEnd);

void _phone(WidgetTester tester, [Size size = const Size(420, 1600)]) {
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

Widget _app(Widget home) => ChangeNotifierProvider<DriverProvider>.value(
      value: DriverProvider(),
      child: MaterialApp(home: home),
    );

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

/// Every url the app hands to the phone (tel:, https://wa.me, mailto:).
final _launched = <String>[];
void _mockPhone() {
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (call) async {
    final url = (call.arguments as Map?)?['url'];
    if (url != null) _launched.add(url.toString());
    return true;
  });
  m.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'),
      (call) async => call.method == 'isLocationServiceEnabled' ? false : null);
}

http.Response _config(Map<String, dynamic> support) => _json({'config': {'support': support, 'version': {}}});

void main() {
  setUp(() {
    _sent.clear();
    _launched.clear();
    L10n.debugSet('en');
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    SupportContact.resetForTest();
    _mockPhone();
  });
  tearDown(() => L10n.debugSet('en'));

  // ══ A. FAQ ═══════════════════════════════════════════════════════════════
  group('A FAQ', () {
    test('the admin\'s FAQs are read from {faqs: [{q, a, category}]}', () {
      final items = faqsFrom({
        'faqs': [
          {'q': ' How do I change my zone? ', 'a': 'Account → My zone.', 'category': 'driver'},
          {'q': '', 'a': 'no question — skipped'},
          'junk',
          {'question': 'Older shape', 'answer': 'Still read'},
        ],
      });
      expect(items.map((f) => f.q), ['How do I change my zone?', 'Older shape']);
      expect(items.first.category, 'driver');
      expect(items.first.local, isFalse);
      expect(faqsFrom({'faqs': []}), isEmpty);
      expect(faqsFrom({'error': 'x'}), isEmpty);
    });

    test('the built-in answers promise only what the app does, and all have Hindi', () {
      final all = localFaqs.map((f) => '${f.q} ${f.a}').join('\n');
      expect(all, isNot(contains('auto-credited')), reason: 'a cancellation fee is not paid automatically');
      expect(all, isNot(contains('24–48')), reason: 'no promised payout time');
      expect(all, isNot(contains('within 24 hours')), reason: 'no promised reply time');
      expect(all, isNot(contains('Driving License, Vehicle RC')), reason: 'no fixed list of documents');
      expect(all, contains("paid to your bank account by Gora's team after review"));
      expect(all, contains('The ones the app asks for during registration'));
      expect(all, contains('Gora approves their account'));
      for (final f in localFaqs) {
        expect(hiStrings[f.q], isNotNull, reason: f.q);
        expect(hiStrings[f.a], isNotNull, reason: f.a);
        expect(hiStrings[f.a], isNot(contains('24–48')));
      }
    });

    testWidgets('the admin\'s FAQs are shown, under their categories', (tester) async {
      _phone(tester);
      await _withApi((r) => _at(r, '/faqs')
          ? _json({'faqs': [
              {'q': 'How do I change my zone?', 'a': 'Ask from Account → My zone.', 'category': 'driver'},
              {'q': 'Is Gora in my city?', 'a': 'See the zones in the app.', 'category': 'general'},
            ]})
          : null, () async {
        await tester.pumpWidget(_app(const FaqPage()));
        await _pumpFor(tester);
        final req = _sent.singleWhere((r) => _at(r, '/faqs'));
        expect(req.url.queryParameters['for'], 'driver');
        expect(find.text('How do I change my zone?'), findsOneWidget);
        expect(find.text('Is Gora in my city?'), findsOneWidget);
        expect(find.text('DRIVING WITH GORA'), findsOneWidget);
        expect(find.text('GENERAL'), findsOneWidget);
        expect(find.text('How is my fare calculated?'), findsNothing, reason: 'the built-in list is not mixed in');
        await tester.tap(find.text('How do I change my zone?'));
        await tester.pump();
        expect(find.text('Ask from Account → My zone.'), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'city');
        await tester.pump();
        expect(find.text('Is Gora in my city?'), findsOneWidget);
        expect(find.text('How do I change my zone?'), findsNothing);
        await _teardown(tester);
      });
    });

    testWidgets('one category: no heading over a single group', (tester) async {
      _phone(tester);
      await _withApi((r) => _at(r, '/faqs')
          ? _json({'faqs': [
              {'q': 'Q one', 'a': 'A', 'category': 'driver'},
              {'q': 'Q two', 'a': 'B', 'category': 'driver'},
            ]})
          : null, () async {
        await tester.pumpWidget(_app(const FaqPage()));
        await _pumpFor(tester);
        expect(find.text('Q one'), findsOneWidget);
        expect(find.text('DRIVING WITH GORA'), findsNothing);
        await _teardown(tester);
      });
    });

    for (final reply in <String, http.Response>{
      'none written yet': _json({'faqs': []}),
      'a server error': _json({'error': 'x'}, 500),
      'an HTML error page': http.Response('<html>502</html>', 502),
    }.entries) {
      testWidgets('${reply.key}: the corrected built-in list', (tester) async {
        _phone(tester);
        await _withApi((r) => _at(r, '/faqs') ? reply.value : null, () async {
          await tester.pumpWidget(_app(const FaqPage()));
          await _pumpFor(tester);
          expect(find.text('How is my fare calculated?'), findsOneWidget);
          await tester.tap(find.text('How do I withdraw my wallet balance?'));
          await tester.tap(find.text('What should I do if a rider cancels?'));
          await tester.tap(find.text('What documents do I need to drive?'));
          await tester.pump();
          expect(find.textContaining("by Gora's team after review"), findsOneWidget);
          expect(find.textContaining('24–48'), findsNothing);
          expect(find.textContaining('auto-credited'), findsNothing);
          expect(find.textContaining('The ones the app asks for during registration'), findsOneWidget);
          await _teardown(tester);
        });
      });
    }

    testWidgets('Hindi: the built-in list in Hindi', (tester) async {
      _phone(tester);
      L10n.debugSet('hi');
      await _withApi((r) => null, () async {
        await tester.pumpWidget(_app(const FaqPage()));
        await _pumpFor(tester);
        await tester.tap(find.text('वॉलेट बैलेंस कैसे निकालूं?'));
        await tester.pump();
        expect(find.textContaining('Gora की टीम जांच के बाद'), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('"Still need help?" with the admin\'s support contacts', (tester) async {
      _phone(tester);
      await _withApi((r) => _at(r, '/app-config') ? _config({'phone': '+91 79 4000 5555', 'email': '', 'whatsapp': ''}) : null,
          () async {
        await tester.pumpWidget(_app(const FaqPage()));
        await _pumpFor(tester);
        expect(find.text('STILL NEED HELP?'), findsOneWidget);
        expect(find.byKey(const ValueKey('support-call')), findsOneWidget);
        expect(find.byKey(const ValueKey('support-email')), findsNothing, reason: 'not set → not shown');
        expect(find.byKey(const ValueKey('support-whatsapp')), findsNothing);
        await _teardown(tester);
      });
    });
  });

  // ══ B. Safety + support number ═══════════════════════════════════════════
  group('B support number', () {
    test('the support contact comes from config.support; empty fields stay empty', () {
      final c = SupportContact.fromConfig({'support': {'phone': ' 07940005555 ', 'email': 'help@gora.in', 'whatsapp': null}});
      expect(c.phone, '07940005555');
      expect(c.email, 'help@gora.in');
      expect(c.whatsapp, '');
      expect(c.isEmpty, isFalse);
      expect(SupportContact.fromConfig({}).isEmpty, isTrue);
      expect(SupportContact.fromConfig(null).isEmpty, isTrue);
    });

    test('112 unless a real number is configured', () {
      expect(safetyNumberOr112(null), '112');
      expect(safetyNumberOr112(''), '112');
      expect(safetyNumberOr112(' - '), '112');
      expect(safetyNumberOr112('+91 79 4000 5555'), '+91 79 4000 5555');
    });

    test('WhatsApp links: digits, with 91 in front of an Indian number', () {
      expect(whatsAppUri('98765 43210').toString(), 'https://wa.me/919876543210');
      expect(whatsAppUri('09876543210').toString(), 'https://wa.me/919876543210');
      expect(whatsAppUri('+91 98765 43210').toString(), 'https://wa.me/919876543210');
      expect(whatsAppUri('12'), isNull);
    });

    Future<void> tapSafety(WidgetTester tester) async {
      await tester.tap(find.text('Call Safety Team').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('"Call Safety Team" dials the admin\'s support number', (tester) async {
      _phone(tester);
      await _withApi((r) => _at(r, '/app-config') ? _config({'phone': '+91 79 4000 5555'}) : null, () async {
        await tester.pumpWidget(_app(const EmergencyActionsPage()));
        await _pumpFor(tester);
        await tapSafety(tester);
        await _teardown(tester);
      });
      expect(_launched, ['tel:+917940005555']);
    });

    testWidgets('no support number configured (or no answer): 112', (tester) async {
      _phone(tester);
      await _withApi((r) => _at(r, '/app-config') ? _config({'phone': ''}) : null, () async {
        await tester.pumpWidget(_app(const EmergencyActionsPage()));
        await _pumpFor(tester);
        await tapSafety(tester);
        await _teardown(tester);
      });
      await _withApi((r) => _at(r, '/app-config') ? _json({'error': 'down'}, 500) : null, () async {
        await tester.pumpWidget(_app(const EmergencyActionsPage()));
        await _pumpFor(tester);
        await tapSafety(tester);
        await _teardown(tester);
      });
      expect(_launched, ['tel:112', 'tel:112']);
    });

    testWidgets('offline later in the same run: the number already read is kept', (tester) async {
      _phone(tester);
      await _withApi((r) => _at(r, '/app-config') ? _config({'phone': '07940005555'}) : null, () async {
        await tester.pumpWidget(_app(const EmergencyActionsPage()));
        await _pumpFor(tester);
        await _teardown(tester);
      });
      await _withApi((r) => _at(r, '/app-config') ? http.Response('<html>offline</html>', 503) : null, () async {
        await tester.pumpWidget(_app(const EmergencyActionsPage()));
        await _pumpFor(tester);
        await tapSafety(tester);
        await _teardown(tester);
      });
      expect(_launched, ['tel:07940005555']);
    });

    testWidgets('Support tickets: call, WhatsApp and email Gora, as set by the admin', (tester) async {
      _phone(tester);
      await _withApi((r) {
        if (_at(r, '/app-config')) {
          return _config({'phone': '1800 120 4455', 'email': 'captains@goracabs.com', 'whatsapp': '98765 00000'});
        }
        if (_at(r, '/support/tickets')) return _json({'tickets': []});
        return null;
      }, () async {
        await tester.pumpWidget(_app(const SupportPage()));
        await _pumpFor(tester);
        expect(find.text('CONTACT GORA'), findsOneWidget);
        expect(find.text('1800 120 4455'), findsOneWidget);
        expect(find.text('captains@goracabs.com'), findsOneWidget);
        expect(find.text('98765 00000'), findsOneWidget);
        expect(find.text('No support tickets yet'), findsOneWidget, reason: 'the tickets are still there');
        await tester.tap(find.byKey(const ValueKey('support-call')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('support-whatsapp')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('support-email')));
        await tester.pump();
        await _teardown(tester);
      });
      expect(_launched, ['tel:18001204455', 'https://wa.me/919876500000', 'mailto:captains@goracabs.com']);
    });

    testWidgets('Support tickets: nothing set → no contact card (no made-up number)', (tester) async {
      _phone(tester);
      await _withApi((r) => _at(r, '/app-config') ? _config({'phone': '', 'email': '', 'whatsapp': ''}) : null, () async {
        await tester.pumpWidget(_app(const SupportPage()));
        await _pumpFor(tester);
        expect(find.text('CONTACT GORA'), findsNothing);
        expect(find.byKey(const ValueKey('support-call')), findsNothing);
        await _teardown(tester);
      });
    });

    Widget underReview() => _app(const Scaffold(
        body: UnderReviewView(title: 'Application under review', subtitle: 'We are checking your documents')));

    Future<void> tapContactSupport(WidgetTester tester) async {
      await tester.ensureVisible(find.text('Contact support'));
      await tester.tap(find.text('Contact support'));
      await _pumpFor(tester, 800);
    }

    testWidgets('application under review: "Contact support" opens the admin\'s contacts', (tester) async {
      _phone(tester);
      await _withApi((r) => _at(r, '/app-config') ? _config({'phone': '1800 120 4455', 'email': 'captains@goracabs.com'}) : null,
          () async {
        await tester.pumpWidget(underReview());
        await _pumpFor(tester, 1500);
        await tapContactSupport(tester);
        expect(find.byKey(const ValueKey('support-sheet')), findsOneWidget);
        expect(find.text('1800 120 4455'), findsOneWidget);
        expect(find.text('captains@goracabs.com'), findsOneWidget);
        expect(find.textContaining(fallbackSupportEmail), findsNothing);
        await tester.tap(find.byKey(const ValueKey('support-call')));
        await tester.pump();
        await _teardown(tester);
      });
      expect(_launched, ['tel:18001204455']);
    });

    testWidgets('application under review, nothing set: the support email as before', (tester) async {
      _phone(tester);
      await _withApi((r) => _at(r, '/app-config') ? _config({'phone': '', 'email': ''}) : null, () async {
        await tester.pumpWidget(underReview());
        await _pumpFor(tester, 1500);
        await tapContactSupport(tester);
        expect(find.byKey(const ValueKey('support-sheet')), findsNothing);
        expect(find.text('Support: support@goracabs.com'), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('Hindi: the support rows', (tester) async {
      _phone(tester);
      L10n.debugSet('hi');
      await _withApi((r) => _at(r, '/app-config') ? _config({'phone': '1800 120 4455', 'email': 'a@b.in', 'whatsapp': '9876500000'}) : null,
          () async {
        await tester.pumpWidget(_app(const SupportPage()));
        await _pumpFor(tester);
        expect(find.text('सपोर्ट को कॉल करें'), findsOneWidget);
        expect(find.text('WhatsApp पर सपोर्ट'), findsOneWidget);
        expect(find.text('सपोर्ट को ईमेल करें'), findsOneWidget);
        await _teardown(tester);
      });
    });
  });

  // ══ C. SOS default contact ═══════════════════════════════════════════════
  group('C SOS default contact', () {
    const control = {'id': 'c1', 'name': 'Gora Control Room', 'phone': '+91 79 4000 1234', 'relation': '', 'editable': false};
    const wife = {'id': 'c2', 'name': 'Sunita', 'phone': '9876543210', 'relation': 'Wife', 'editable': true};
    const brother = {'id': 'c3', 'name': 'Ramesh', 'phone': '9822001122', 'relation': 'Brother', 'editable': true};

    test('the driver\'s own first contact; else the first listed; else none', () {
      expect(defaultSosContact([control, wife, brother])!.phone, '9876543210');
      expect(defaultSosContact([control, wife, brother])!.name, 'Sunita');
      expect(defaultSosContact([control])!.phone, '+91 79 4000 1234');
      expect(defaultSosContact([{'id': 'x', 'name': 'No phone', 'phone': '', 'editable': true}, brother])!.name, 'Ramesh');
      expect(defaultSosContact(const []), isNull);
      expect(defaultSosContact(null), isNull);
    });

    Future<void> open(WidgetTester tester) async {
      await tester.pumpWidget(_app(const EmergencyActionsPage()));
      await _pumpFor(tester);
    }

    _Api contactsApi(List<Map<String, dynamic>> contacts) =>
        (r) => _at(r, '/auth/driver/sos-contacts') ? _json({'contacts': contacts}) : null;

    testWidgets('the default is the server contact: shown, and the switch calls it', (tester) async {
      _phone(tester);
      await _withApi(contactsApi([control, wife]), () async {
        await open(tester);
        expect(find.textContaining('Calls Sunita (9876543210), your first SOS contact.'), findsOneWidget);
        await tester.tap(find.byKey(const Key('sos-default-switch')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.widget<Switch>(find.byKey(const Key('sos-default-switch'))).value, isTrue);
        await _teardown(tester);
      });
      expect(_launched, ['tel:9876543210']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('sos_call_default'), isTrue);
    });

    testWidgets('no SOS contact: says so, and the way to add one opens SOS contacts', (tester) async {
      _phone(tester);
      await _withApi(contactsApi([]), () async {
        await open(tester);
        expect(find.textContaining('No SOS contact yet.'), findsOneWidget);
        expect(find.textContaining('Add SOS Contact'), findsOneWidget);
        await tester.tap(find.byKey(const Key('sos-default-manage')));
        await _pumpFor(tester);
        expect(find.byType(SosPage), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('no SOS contact: turning the switch on opens SOS contacts; back with none, it stays off', (tester) async {
      _phone(tester);
      await _withApi(contactsApi([]), () async {
        await open(tester);
        await tester.tap(find.byKey(const Key('sos-default-switch')));
        await _pumpFor(tester);
        expect(find.byType(SosPage), findsOneWidget);
        Navigator.of(tester.element(find.byType(SosPage))).pop();
        await _pumpFor(tester);
        expect(tester.widget<Switch>(find.byKey(const Key('sos-default-switch'))).value, isFalse);
        await _teardown(tester);
      });
      expect(_launched, isEmpty);
    });

    testWidgets('a contact added on the SOS screen becomes the default on the way back', (tester) async {
      _phone(tester);
      var contacts = <Map<String, dynamic>>[];
      await _withApi((r) => _at(r, '/auth/driver/sos-contacts') ? _json({'contacts': contacts}) : null, () async {
        await open(tester);
        await tester.tap(find.byKey(const Key('sos-default-manage')));
        await _pumpFor(tester);
        contacts = [wife];
        Navigator.of(tester.element(find.byType(SosPage))).pop();
        await _pumpFor(tester);
        expect(find.textContaining('Calls Sunita (9876543210)'), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('the old phone-only default is removed and never dialled', (tester) async {
      _phone(tester);
      SharedPreferences.setMockInitialValues({'driver_token': 't', 'sos_default_contact': '1111111111', 'sos_call_default': true});
      await _withApi(contactsApi([]), () async {
        await open(tester);
        expect(tester.widget<Switch>(find.byKey(const Key('sos-default-switch'))).value, isFalse,
            reason: 'no server contact → nothing to call, whatever was saved');
        expect(find.textContaining('1111111111'), findsNothing);
        await _teardown(tester);
      });
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(legacySosDefaultKey), isNull);
      expect(_launched, isEmpty);
    });

    test('no separate default-number storage left in the emergency screen', () {
      final src = File('lib/features/ride/pages/emergency_actions_page.dart').readAsStringSync();
      expect(src, isNot(contains("setString('sos_default_contact'")));
      expect(src, isNot(contains("getString('sos_default_contact'")));
    });
  });

  // ══ D. Incentives: paid into the wallet ══════════════════════════════════
  group('D incentives', () {
    final ends = DateTime.now().add(const Duration(days: 2)).toUtc().toIso8601String();
    Map<String, dynamic> inc(String title, {required num cur, required num tgt, num reward = 500, bool achieved = false,
            bool paid = false, String? paidAt, String metric = 'rides'}) =>
        {'title': title, 'description': '', 'metric': metric, 'current': cur, 'target': tgt, 'reward': reward,
          'progress': tgt == 0 ? 0 : (cur / tgt).clamp(0, 1), 'achieved': achieved, 'paid': paid, 'paidAt': paidAt, 'endsAt': ends};

    _Api api(List<Map<String, dynamic>> items) => (r) => _at(r, '/auth/driver/incentives') ? _json({'incentives': items}) : null;

    test('the status line for each state', () {
      expect(IncentivePayout.fromJson({'achieved': true, 'paid': true, 'reward': 500, 'paidAt': '2026-11-28T06:30:00.000Z'}).statusText,
          '₹500 added to your wallet on 28 Nov 2026');
      expect(IncentivePayout.fromJson({'achieved': true, 'paid': true, 'reward': 120.5, 'paidAt': null}).statusText,
          '₹120.50 added to your wallet');
      expect(IncentivePayout.fromJson({'achieved': true, 'paid': false, 'reward': 500}).statusText,
          'Target reached — bonus on its way');
      expect(IncentivePayout.fromJson({'achieved': false, 'reward': 500}).statusText, isNull);
      expect(IncentivePayout.fromJson({'paid': true, 'reward': 50}).done, isTrue, reason: 'paid means reached');
    });

    testWidgets('paid: "added to your wallet" with the date; reached: on its way; else the progress', (tester) async {
      _phone(tester);
      await _withApi(api([
        inc('Weekend warrior', cur: 10, tgt: 10, achieved: true, paid: true, paidAt: '2026-11-28T06:30:00.000Z'),
        inc('Morning rush', cur: 1000, tgt: 1000, reward: 150, achieved: true, metric: 'earnings'),
        inc('Night owl', cur: 3, tgt: 10, reward: 200),
      ]), () async {
        await tester.pumpWidget(_app(const IncentivePage()));
        await _pumpFor(tester);
        expect(find.text('₹500 added to your wallet on 28 Nov 2026'), findsOneWidget);
        expect(find.text('Target reached — bonus on its way'), findsOneWidget);
        expect(find.text('Progress: 3/10'), findsOneWidget);
        expect(find.text('Progress: 10/10'), findsNothing, reason: 'a paid bonus shows the payment, not a full bar');
        expect(find.text('Progress: ₹1000/₹1000'), findsNothing);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        await _teardown(tester);
      });
    });

    testWidgets('Hindi', (tester) async {
      _phone(tester);
      L10n.debugSet('hi');
      await _withApi(api([
        inc('Weekend warrior', cur: 10, tgt: 10, achieved: true, paid: true, paidAt: '2026-11-28T06:30:00.000Z'),
        inc('Morning rush', cur: 5, tgt: 5, reward: 150, achieved: true),
      ]), () async {
        await tester.pumpWidget(_app(const IncentivePage()));
        await _pumpFor(tester);
        expect(find.textContaining('₹500 आपके वॉलेट में जुड़ गए'), findsOneWidget);
        expect(find.text('टारगेट पूरा — बोनस जल्द मिलेगा'), findsOneWidget);
        await _teardown(tester);
      });
    });
  });

  // ══ E. Referral copy ═════════════════════════════════════════════════════
  group('E referral', () {
    _Api api() => (r) => _at(r, '/auth/driver/referral')
        ? _json({'code': 'RAVI2026', 'referrerReward': 100, 'refereeReward': 50, 'referredCount': 0, 'referralEarnings': 0})
        : null;

    testWidgets('the reward is paid when Gora approves the referred driver, not instantly', (tester) async {
      _phone(tester);
      await _withApi(api(), () async {
        await tester.pumpWidget(_app(const ReferralPage()));
        await _pumpFor(tester);
        expect(find.text('3. When Gora approves their account, the reward is added to both wallets'), findsOneWidget);
        expect(find.textContaining('instantly'), findsNothing);
        await _teardown(tester);
      });
      L10n.debugSet('hi');
      await _withApi(api(), () async {
        await tester.pumpWidget(_app(const ReferralPage()));
        await _pumpFor(tester);
        expect(find.textContaining('अप्रूव करने पर इनाम'), findsOneWidget);
        expect(find.textContaining('तुरंत'), findsNothing);
        await _teardown(tester);
      });
    });
  });

  // ══ F. Unreachable pages ═════════════════════════════════════════════════
  group('F unreachable pages', () {
    test('Driver levels, Rewards and Vehicle info are gone with their routes', () {
      final routes = AppRoutes.routes.keys.toSet();
      for (final r in ['/driver-levels', '/rewards', '/vehicle-info']) {
        expect(routes, isNot(contains(r)));
      }
      final misc = File('lib/features/account/pages/misc_pages.dart').readAsStringSync();
      for (final c in ['class DriverLevelsPage', 'class RewardsPage', 'class VehicleInfoPage']) {
        expect(misc, isNot(contains(c)));
      }
    });

    test('every screen opened by name in lib/** is still registered', () {
      final used = <String>{};
      final call = RegExp(r"""(?:pushNamed|pushReplacementNamed|pushNamedAndRemoveUntil|popAndPushNamed|go)\(\s*(?:context\s*,\s*)?'(/[A-Za-z0-9_\-/]*)'""");
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        for (final m in call.allMatches(f.readAsStringSync())) {
          used.add(m.group(1)!);
        }
      }
      expect(used, isNotEmpty);
      expect(used.difference(AppRoutes.routes.keys.toSet()), isEmpty);
    });
  });

  // ══ G. Rides with no coordinates ═════════════════════════════════════════
  group('G no coordinates', () {
    Map<String, dynamic> json({Map<String, dynamic> extra = const {}}) => {
          'id': 'ride-9', 'service': 'taxi', 'status': 'accepted', 'riderName': 'Asha', 'riderPhone': '9876543210',
          'vehicleType': 'Cab', 'pickupAddress': 'Station Road, Rajkot', 'dropAddress': 'Kalawad Road, Rajkot',
          'fare': 180, 'totalFare': 180, 'distance': 6, 'paymentMode': 'cash',
          ...extra,
        };

    test('missing stays unknown — not Ahmedabad', () {
      final r = RideRequestModel.fromJson(json());
      expect([r.pickupLat, r.pickupLng, r.dropLat, r.dropLng], [null, null, null, null]);
      expect(r.hasPickupPoint, isFalse);
      expect(r.hasDropPoint, isFalse);
    });

    test('a real point is read; 0,0, half a point, out of range or text that is not a number are not', () {
      final r = RideRequestModel.fromJson(json(extra: {'pickupLat': 22.3039, 'pickupLng': 70.8022, 'dropLat': '22.29', 'dropLng': '70.78'}));
      expect(r.pickupLat, 22.3039);
      expect(r.pickupLng, 70.8022);
      expect(r.dropLat, 22.29);
      expect(r.hasDropPoint, isTrue);
      expect(latLngOf(0, 0), isNull);
      expect(latLngOf(22.3, null), isNull);
      expect(latLngOf(122.3, 70.8), isNull);
      expect(latLngOf('north', 70.8), isNull);
      expect(latLngOf(double.nan, 70.8), isNull);
      expect(latLngOf(-33.86, 151.2), (-33.86, 151.2));
    });

    test('nothing is measured to an unknown point', () {
      const here = LatLng(22.3039, 70.8022);
      final r = RideRequestModel.fromJson(json(extra: {'service': 'outstation', 'status': 'ongoing'}));
      expect(kmFromTripEnd(r, here), isNull, reason: 'used to be the distance to Ahmedabad');
      expect(metresToPickup(r, here), isNull);
      final round = RideRequestModel.fromJson(json(extra: {'service': 'outstation', 'tripType': 'round_trip', 'dropLat': 23.0, 'dropLng': 72.5}));
      expect(kmFromTripEnd(round, here), isNull, reason: 'a round trip ends at the (unknown) start point');
    });

    test('"arrived": gated by distance when the pickup is known; not blocked for good when it is not', () {
      final known = RideRequestModel.fromJson(json(extra: {'pickupLat': 22.3039, 'pickupLng': 70.8022}));
      expect(arriveAllowed(known, null), isFalse, reason: 'no location yet');
      expect(arriveAllowed(known, const LatLng(22.3039, 70.8022)), isTrue);
      expect(arriveAllowed(known, const LatLng(22.40, 70.8022)), isFalse);
      final unknown = RideRequestModel.fromJson(json());
      expect(arriveAllowed(unknown, null), isTrue, reason: 'the server does not check a ride with no pickup point');
    });

    testWidgets('on the ride screen: no map target, and the arrived swipe works', (tester) async {
      await shell.openScreen(tester, onRide: RideRequestModel.fromJson(json()));
      final leg = tester.widget<NavMapPanel>(find.byType(NavMapPanel)).leg;
      expect(leg.isValid, isFalse, reason: 'nothing drawn for an unknown pickup');
      expect(leg.destLat, isNull);
      expect(tester.widget<SwipeToConfirm>(find.byKey(const Key('arrive-swipe'))).enabled, isTrue);
      expect(find.byKey(const Key('arrive-gate-hint')), findsNothing);
      await shell.teardown(tester);
    });
  });
}
