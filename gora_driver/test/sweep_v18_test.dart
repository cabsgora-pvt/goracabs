import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/account/pages/delete_account_page.dart';
import 'package:gora_driver/features/account/pages/faq_page.dart';
import 'package:gora_driver/features/account/pages/incentive_page.dart';
import 'package:gora_driver/features/account/pages/misc_pages.dart';
import 'package:gora_driver/features/account/pages/sos_page.dart';
import 'package:gora_driver/features/account/pages/support_page.dart';
import 'package:gora_driver/features/account/pages/zone_page.dart';
import 'package:gora_driver/features/wallet/pages/withdraw_page.dart';
import 'package:gora_driver/l10n/hi_account.dart';
import 'package:gora_driver/l10n/hi_home.dart';
import 'package:gora_driver/l10n/hi_misc.dart';
import 'package:gora_driver/l10n/hi_go_home.dart';
import 'package:gora_driver/l10n/hi_reg.dart';
import 'package:gora_driver/l10n/hi_ride.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/providers/driver_provider.dart';

// Driver app v18 — the whole-app sweep: every `.tr` string has Hindi (and none
// interpolates), no user-visible English says "trip", the Hindi maps agree,
// the screens translated last read in Hindi on a 320 px phone, and the same
// screens have no white slabs or unreadable text in the dark theme.

// ── Source scanning ─────────────────────────────────────────────────────────

/// One string literal in a Dart file (nested ones inside `${}` included).
class _Lit {
  final int start, end; // the whole literal, prefix and quotes included
  final String? value; // decoded; null when it interpolates
  const _Lit(this.start, this.end, this.value);
}

bool _ident(String c) => RegExp(r'[A-Za-z0-9_$]').hasMatch(c);

/// A small Dart lexer: comments are skipped, strings (raw, triple-quoted,
/// with `${…}` holding further strings) are returned in source order.
List<_Lit> _literals(String src) {
  final out = <_Lit>[];
  final n = src.length;
  late int Function(int) str;

  int code(int i, {required bool toBrace}) {
    var depth = 0;
    while (i < n) {
      final c = src[i];
      if (src.startsWith('//', i)) {
        final j = src.indexOf('\n', i);
        i = j < 0 ? n : j;
        continue;
      }
      if (src.startsWith('/*', i)) {
        final j = src.indexOf('*/', i + 2);
        i = j < 0 ? n : j + 2;
        continue;
      }
      final rawStart = (c == 'r' || c == 'R') && i + 1 < n && (src[i + 1] == "'" || src[i + 1] == '"') &&
          (i == 0 || !_ident(src[i - 1]));
      if (c == "'" || c == '"' || rawStart) {
        i = str(i);
        continue;
      }
      if (toBrace) {
        if (c == '{') {
          depth++;
        } else if (c == '}') {
          if (depth == 0) return i + 1;
          depth--;
        }
      }
      i++;
    }
    return i;
  }

  str = (int s) {
    var i = s;
    var raw = false;
    if (src[i] == 'r' || src[i] == 'R') {
      raw = true;
      i++;
    }
    final q = src[i];
    final quote = src.startsWith(q * 3, i) ? q * 3 : q;
    i += quote.length;
    final buf = StringBuffer();
    var interp = false;
    while (i < n) {
      if (src.startsWith(quote, i)) {
        i += quote.length;
        break;
      }
      final c = src[i];
      if (quote.length == 1 && c == '\n') break;
      if (!raw && c == r'\' && i + 1 < n) {
        final e = src[i + 1];
        buf.write(switch (e) { 'n' => '\n', 't' => '\t', 'r' => '\r', _ => e });
        i += 2;
        continue;
      }
      if (!raw && c == r'$') {
        interp = true;
        if (i + 1 < n && src[i + 1] == '{') {
          i = code(i + 2, toBrace: true);
        } else {
          i++;
          while (i < n && _ident(src[i]) && src[i] != r'$') {
            i++;
          }
        }
        continue;
      }
      buf.write(c);
      i++;
    }
    out.add(_Lit(s, i, interp ? null : buf.toString()));
    return i;
  };

  code(0, toBrace: false);
  out.sort((a, b) => a.start.compareTo(b.start));
  return out;
}

List<File> _dartFiles(String dir) =>
    Directory(dir).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')).toList();

String _rel(File f) => f.path.replaceAll(r'\', '/');

/// Every `'…'.tr` / `'…'.trf(` in lib/** (outside the maps): the key, with
/// adjacent literals joined ('a' 'b'.tr), or null when a part interpolates.
List<({String where, String? key})> _trKeys() {
  final found = <({String where, String? key})>[];
  final trAfter = RegExp(r'^\s*\.(?:tr(?![A-Za-z0-9_$])|trf\s*\()');
  for (final f in _dartFiles('lib')) {
    if (_rel(f).contains('lib/l10n/')) continue;
    final src = f.readAsStringSync();
    final lits = _literals(src);
    final byEnd = {for (final l in lits) l.end: l};
    for (final l in lits) {
      if (!trAfter.hasMatch(src.substring(l.end, (l.end + 12).clamp(0, src.length)))) continue;
      final parts = <_Lit>[l];
      while (true) {
        var p = parts.first.start - 1;
        while (p >= 0 && ' \t\r\n'.contains(src[p])) {
          p--;
        }
        final prev = byEnd[p + 1];
        if (prev == null) break;
        parts.insert(0, prev);
      }
      final line = '\n'.allMatches(src.substring(0, parts.first.start)).length + 1;
      final key = parts.any((x) => x.value == null) ? null : parts.map((x) => x.value).join();
      found.add((where: '${_rel(f)}:$line', key: key));
    }
  }
  return found;
}

final _tripWord = RegExp(r'\b[Tt]rips?\b|\bTRIPS?\b');

/// User-visible literals in lib/** that say "trip". A widget key such as
/// Key('trip-sos') and an import / export / part URI are code, not text.
List<String> _tripLiterals() {
  final bad = <String>[];
  for (final f in _dartFiles('lib')) {
    final src = f.readAsStringSync();
    for (final l in _literals(src)) {
      final text = src.substring(l.start, l.end);
      if (!_tripWord.hasMatch(l.value ?? text)) continue;
      final lineStart = src.lastIndexOf('\n', l.start) + 1;
      final before = src.substring(lineStart, l.start);
      if (RegExp(r'(?:\bValueKey|\bKey)\s*\(\s*(?:<[^>]*>\s*\()?\s*$').hasMatch(before)) continue;
      if (RegExp(r'^\s*(?:import|export|part)\b').hasMatch(before)) continue;
      bad.add('${_rel(f)}:${'\n'.allMatches(src.substring(0, l.start)).length + 1} $text');
    }
  }
  return bad;
}

// ── Widget harness ──────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json'});

/// What the screens below ask the server for.
http.Response _api(http.Request r) {
  final p = r.url.path;
  if (p.endsWith('/auth/driver/banks')) {
    return _json({
      'driverName': 'Ravi Kumar',
      'banks': [
        {'_id': 'b1', 'bankName': 'State Bank of India', 'accountNumber': '123456789012', 'ifscCode': 'SBIN0001234'},
      ],
    });
  }
  if (p.endsWith('/auth/driver/withdraw')) {
    return _json({
      'minWithdrawal': 200,
      'pendingHeld': 300,
      'withdrawals': [
        {'_id': 'w1', 'amount': 300, 'status': 'pending', 'createdAt': '2026-11-25T06:30:00.000Z', 'bankName': 'SBI',
          'accountNumber': '123456789012', 'holdPlaced': true},
        {'_id': 'w2', 'amount': 800, 'status': 'approved', 'createdAt': '2026-11-02T06:30:00.000Z', 'bankName': 'SBI',
          'accountNumber': '123456789012', 'payoutRef': 'UTR998877'},
      ],
    });
  }
  if (p.endsWith('/auth/driver/zone')) {
    return _json({
      'zoneId': 'z1', 'zoneName': 'Ahmedabad West', 'zoneAuto': true,
      'zones': [{'id': 'z1', 'name': 'Ahmedabad West'}, {'id': 'z2', 'name': 'Gandhinagar'}],
      'pendingRequest': {'id': 'r1', 'kind': 'zone_change', 'status': 'pending', 'toZoneName': 'Gandhinagar',
        'createdAt': '2026-11-20T06:30:00.000Z'},
      'history': [
        {'fromName': 'Ahmedabad East', 'toName': 'Ahmedabad West', 'by': 'auto', 'at': '2026-11-18T06:30:00.000Z'},
        {'fromName': '', 'toName': 'Ahmedabad East', 'by': 'admin:ops', 'at': '2026-10-02T06:30:00.000Z'},
      ],
    });
  }
  if (p.endsWith('/auth/driver/sos-contacts')) {
    return _json({
      'contacts': [
        {'id': 'c1', 'name': 'Gora Control Room', 'phone': '+91 79 4000 1234', 'relation': '', 'editable': false},
        {'id': 'c2', 'name': 'Sunita', 'phone': '9876543210', 'relation': 'Wife', 'editable': true},
      ],
    });
  }
  if (p.endsWith('/auth/driver/account-request')) {
    return _json({
      'reasons': ['I no longer need the app', 'I have another account', 'Privacy concerns', 'Too expensive', 'Bad experience', 'Other'],
      'requests': [],
    });
  }
  if (p.endsWith('/auth/driver/support/tickets')) {
    return _json({
      'tickets': [
        {'_id': 't1', 'subject': 'Payment not received', 'status': 'open', 'createdAt': '2026-11-24T06:30:00.000Z',
          'messages': [{'sender': 'driver', 'message': 'My wallet did not get the fare', 'sentAt': '2026-11-24T06:30:00.000Z'}]},
        {'_id': 't2', 'subject': 'App issue', 'status': 'in_progress', 'createdAt': '2026-11-20T06:30:00.000Z', 'messages': []},
      ],
    });
  }
  if (p.endsWith('/auth/driver/incentives')) {
    return _json({
      'incentives': [
        {'title': 'Weekend warrior', 'description': 'Complete 10 rides this weekend', 'metric': 'rides', 'current': 3,
          'target': 10, 'reward': 500, 'progress': 0.3, 'endsAt': DateTime.now().add(const Duration(days: 2)).toUtc().toIso8601String()},
        {'title': 'Morning rush', 'description': '', 'metric': 'earnings', 'current': 1000, 'target': 1000, 'reward': 150,
          'progress': 1, 'achieved': true, 'endsAt': DateTime.now().add(const Duration(hours: 5)).toUtc().toIso8601String()},
        {'title': 'Festival bonus', 'description': '', 'metric': 'rides', 'current': 20, 'target': 20, 'reward': 1000,
          'progress': 1, 'achieved': true, 'paid': true, 'paidAt': '2026-11-26T06:30:00.000Z',
          'endsAt': DateTime.now().add(const Duration(days: 1)).toUtc().toIso8601String()},
      ],
    });
  }
  if (p.endsWith('/auth/driver/referral')) {
    return _json({'code': 'RAVI2026', 'referrerReward': 100, 'refereeReward': 50, 'referredCount': 3, 'referralEarnings': 300});
  }
  // The support contact card (Support tickets, FAQ) in Hindi and dark too.
  if (p.endsWith('/app-config')) {
    return _json({'config': {'support': {'phone': '1800 120 4455', 'email': 'captains@goracabs.com', 'whatsapp': '9876500000'}}});
  }
  return _json({});
}

Future<T> _withApi<T>(Future<T> Function() body) =>
    http.runWithClient(body, () => MockClient((req) async => _api(req)));

Future<void> _pumpFor(WidgetTester tester, [int ms = 800]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _screen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _app(Widget home, {bool dark = false}) => ChangeNotifierProvider<DriverProvider>.value(
      value: DriverProvider(),
      child: MaterialApp(
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: home,
      ),
    );

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

/// The screens translated in this sweep, each with a line it must show in
/// Hindi and the English it replaces.
final _screens = <({String name, Widget Function() page, String hindi, String english})>[
  (name: 'Withdraw', page: () => const WithdrawPage(balance: 1500), hindi: 'कमाई निकालें', english: 'Withdraw Earnings'),
  (name: 'Zone', page: () => const ZonePage(), hindi: 'ज़ोन बदलने की रिक्वेस्ट भेजी है', english: 'Zone change requested'),
  (name: 'SOS', page: () => const SosPage(), hindi: 'SOS अलर्ट भेजें', english: 'SEND SOS ALERT'),
  (name: 'Delete account', page: () => const DeleteAccountPage(), hindi: 'आप क्यों जा रहे हैं?', english: 'Why are you leaving?'),
  (name: 'Support tickets', page: () => const SupportPage(), hindi: 'चल रहा है', english: 'In Progress'),
  (name: 'Incentives', page: () => const IncentivePage(), hindi: '₹ 500 बोनस', english: '₹ 500 Bonus'),
  (name: 'FAQ', page: () => const FaqPage(), hindi: 'मेरा किराया कैसे तय होता है?', english: 'How is my fare calculated?'),
  (name: 'Refer & earn', page: () => const ReferralPage(), hindi: 'ड्राइवर बुलाएं, ₹100 कमाएं!', english: 'Invite Drivers, Earn ₹100!'),
];

// ── Dark-theme checks ───────────────────────────────────────────────────────

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

/// The opaque colour an element paints, if it paints one.
Color? _fill(Element e) {
  final w = e.widget;
  Color? c;
  if (w is ColoredBox) c = w.color;
  if (w is DecoratedBox && w.decoration is BoxDecoration) {
    final d = w.decoration as BoxDecoration;
    c = d.color ?? (d.gradient?.colors.isNotEmpty == true ? d.gradient!.colors.first : null);
  }
  if (w is Material && w.type != MaterialType.transparency) {
    final theme = Theme.of(e);
    c = w.color ?? (w.type == MaterialType.card ? theme.cardColor : theme.canvasColor);
  }
  if (c == null || c.a < 0.9) return null;
  return c;
}

/// Big pure-white boxes on screen (a light-mode slab left in the dark theme).
List<String> _whiteSlabs(WidgetTester tester) {
  final out = <String>[];
  for (final e in tester.allElements) {
    final c = _fill(e);
    if (c == null || c.toARGB32() != 0xFFFFFFFF) continue;
    final ro = e.renderObject;
    if (ro is! RenderBox || !ro.hasSize || !ro.attached) continue;
    if (ro.size.width >= 150 && ro.size.height >= 100) out.add('${e.widget.runtimeType} ${ro.size}');
  }
  return out;
}

/// Text (and icons) whose colour has under 3:1 contrast with what it sits on.
List<String> _unreadable(WidgetTester tester) {
  final out = <String>[];
  for (final e in tester.allElements) {
    final w = e.widget;
    if (w is! RichText) continue;
    final ro = e.renderObject;
    if (ro is! RenderBox || !ro.hasSize || ro.size.isEmpty) continue;
    final text = w.text.toPlainText().trim();
    final color = w.text.style?.color;
    if (text.isEmpty || color == null || color.a < 0.3) continue;
    Color? bg;
    e.visitAncestorElements((a) {
      bg = _fill(a);
      return bg == null;
    });
    if (bg == null) continue;
    final ratio = _contrast(color, bg!);
    if (ratio < 3.0) {
      out.add('"${text.length > 40 ? text.substring(0, 40) : text}" ${color.toARGB32().toRadixString(16)} '
          'on ${bg!.toARGB32().toRadixString(16)} (${ratio.toStringAsFixed(2)}:1)');
    }
  }
  return out;
}

void main() {
  setUp(() {
    L10n.debugSet('en');
    AppColors.dark = false;
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
  });
  tearDown(() {
    L10n.debugSet('en');
    AppColors.dark = false;
  });

  // ══ (a) every .tr string has Hindi ═══════════════════════════════════════
  group('every translated string', () {
    test("every literal '…'.tr / .trf( in lib/** has a Hindi key, and none interpolates", () {
      final keys = _trKeys();
      final interpolated = [for (final k in keys) if (k.key == null) k.where];
      final missing = [for (final k in keys) if (k.key != null && !hiStrings.containsKey(k.key)) '${k.where}: ${k.key}'];
      expect(keys.length, greaterThan(1400), reason: 'the scan finds the app\'s strings');
      expect(interpolated, isEmpty, reason: r"'$x'.tr looks up a key that cannot exist — use '{x}'.trf");
      expect(missing, isEmpty);
    });

    test('the scanner reads Dart the way the compiler does', () {
      const src = "// 'Not this'.tr\nfinal a = 'One'.tr; final b = 'Two ' 'parts'.tr; final c = r'Raw \$x'.tr;\n"
          "final d = '\${'Nested {n}'.trf({'n': 1})} x'; final e = '\$v'.tr; /* 'Gone'.tr */ final f = \"It's\".tr;";
      final lits = _literals(src);
      final values = lits.map((l) => l.value).toList();
      expect(values, containsAll(['One', 'Two ', 'parts', r'Raw $x', 'Nested {n}', "It's"]));
      expect(values, isNot(contains('Not this')));
      expect(values, isNot(contains('Gone')));
      expect(lits.where((l) => l.value == null), hasLength(2), reason: "'\${…} x' and '\$v' interpolate");
    });
  });

  // ══ (b) "ride", never "trip" ════════════════════════════════════════════
  test('no user-visible English literal in lib/** says "trip"', () {
    expect(_tripLiterals(), isEmpty);
    // The Hindi says राइड too.
    for (final m in [hiCore, hiHome, hiRide, hiAccount, hiReg, hiMisc, hiGoHome]) {
      for (final e in m.entries) {
        expect(e.value.contains('ट्रिप') || e.value.contains('यात्रा'), isFalse, reason: '${e.key} → ${e.value}');
      }
    }
  });

  // ══ (c) the Hindi maps agree ════════════════════════════════════════════
  group('Hindi maps', () {
    final maps = {'hiCore': hiCore, 'hiHome': hiHome, 'hiRide': hiRide, 'hiAccount': hiAccount, 'hiReg': hiReg, 'hiMisc': hiMisc, 'hiGoHome': hiGoHome};

    test('a key in two maps has the same Hindi in both (hiMisc included)', () {
      final names = maps.keys.toList();
      final clashes = <String>[];
      for (var i = 0; i < names.length; i++) {
        for (var j = i + 1; j < names.length; j++) {
          final a = maps[names[i]]!, b = maps[names[j]]!;
          for (final k in a.keys) {
            if (b.containsKey(k) && b[k] != a[k]) clashes.add('${names[i]}/${names[j]}: "$k" = "${a[k]}" vs "${b[k]}"');
          }
        }
      }
      expect(clashes, isEmpty);
    });

    test('hiMisc is merged into hiStrings; its placeholders survive; nothing is left empty or in English', () {
      expect(hiMisc.length, greaterThan(250));
      for (final e in hiMisc.entries) {
        expect(hiStrings[e.key], e.value, reason: e.key);
        expect(e.value.trim(), isNotEmpty, reason: e.key);
        final words = e.key.replaceAll(RegExp(r'\{\w+\}'), '');
        expect(e.value == e.key && RegExp(r'[a-z]{4,}').hasMatch(words), isFalse, reason: 'untranslated: ${e.key}');
        final a = RegExp(r'\{\w+\}').allMatches(e.key).map((m) => m[0]).toList()..sort();
        final b = RegExp(r'\{\w+\}').allMatches(e.value).map((m) => m[0]).toList()..sort();
        expect(b, a, reason: e.key);
      }
    });
  });

  // ══ (d) Hindi on a 320 px phone ═════════════════════════════════════════
  group('Hindi at 320 px', () {
    for (final s in _screens) {
      testWidgets('${s.name}: Hindi shows, no overflow', (tester) async {
        _screen(tester, const Size(320, 640));
        L10n.debugSet('hi');
        await _withApi(() async {
          await tester.pumpWidget(_app(s.page()));
          await _pumpFor(tester);
        });
        expect(tester.takeException(), isNull);
        expect(find.textContaining(s.hindi), findsWidgets, reason: s.hindi);
        expect(find.textContaining(s.english), findsNothing, reason: s.english);
        await _teardown(tester);
      });
    }

    testWidgets('the withdraw page: its labels, history and figures in Hindi', (tester) async {
      _screen(tester, const Size(320, 1400));
      L10n.debugSet('hi');
      await _withApi(() async {
        await tester.pumpWidget(_app(const WithdrawPage(balance: 1500)));
        await _pumpFor(tester);
      });
      expect(find.text('कम से कम ₹200'), findsOneWidget);
      expect(find.text('बैंक खाता'), findsOneWidget);
      expect(find.text('अभी निकालें'), findsOneWidget);
      expect(find.text('आपकी निकासी'), findsOneWidget);
      expect(find.text('बाकी'), findsOneWidget, reason: 'a pending withdrawal');
      expect(find.text('पेमेंट हो गया'), findsOneWidget, reason: 'a paid one');
      expect(find.textContaining('रेफ़ UTR998877'), findsOneWidget);
      expect(find.textContaining('नव 2026'), findsWidgets, reason: 'the month in Hindi');
      await _teardown(tester);
    });
  });

  // ══ (e) the dark theme ══════════════════════════════════════════════════
  group('dark theme', () {
    for (final s in _screens) {
      testWidgets('${s.name}: no white slabs, all text readable', (tester) async {
        _screen(tester, const Size(360, 1400));
        AppColors.dark = true;
        await _withApi(() async {
          await tester.pumpWidget(_app(s.page(), dark: true));
          await _pumpFor(tester);
        });
        expect(tester.takeException(), isNull);
        expect(find.textContaining(s.english), findsWidgets, reason: 'the screen is up');
        expect(_whiteSlabs(tester), isEmpty);
        expect(_unreadable(tester), isEmpty);
        await _teardown(tester);
      });
    }

    testWidgets('the checks do catch light-mode leftovers', (tester) async {
      _screen(tester, const Size(360, 800));
      AppColors.dark = true;
      await tester.pumpWidget(_app(dark: true, Scaffold(
        body: Column(children: [
          Container(width: 300, height: 120, color: Colors.white, child: const Text('slab')),
          const Text('navy on navy', style: TextStyle(color: AppColors.primary)),
        ]),
      )));
      expect(_whiteSlabs(tester), hasLength(1));
      final bad = _unreadable(tester);
      expect(bad.where((b) => b.contains('navy on navy')), hasLength(1));
      expect(bad.where((b) => b.contains('slab')), hasLength(1), reason: 'light text on the white slab');
      await _teardown(tester);
    });

    testWidgets('a coloured snackbar keeps white text in the dark theme', (tester) async {
      _screen(tester, const Size(360, 800));
      AppColors.dark = true;
      await tester.pumpWidget(_app(dark: true, Builder(builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () => ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Bank account added'), backgroundColor: AppColors.green)),
          child: const Text('go'),
        ),
      ))));
      await tester.tap(find.text('go'));
      await tester.pump(const Duration(milliseconds: 600));
      final style = tester.widget<RichText>(find.descendant(of: find.text('Bank account added'), matching: find.byType(RichText))).text.style;
      expect(style?.color, Colors.white);
      await _teardown(tester);
    });
  });
}
