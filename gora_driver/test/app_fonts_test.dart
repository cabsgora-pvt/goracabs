import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/account/pages/support_page.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/widgets/captain_ui/captain_ui.dart';

// Client item 27: "driver app text font type size same like user app karo so
// acha lage" — the driver app takes the rider app's type (gora_user
// lib/theme/app_theme.dart): Baloo 2 headings, Poppins text, through
// google_fonts, with the rider app's text sizes and weights; off in tests and
// previews (no font is ever fetched there), on in main(). Hindi: no letter
// spacing, which would cut gaps into the Devanagari headline.

/// Runs [body] with the real google_fonts. Its font loads cannot succeed in a
/// test (no network, no bundled font files) and fail asynchronously: they are
/// let finish and swallowed inside this zone, so only [body]'s result counts.
Future<T> _withRealFonts<T>(T Function() body) {
  final out = Completer<T>();
  runZonedGuarded(() async {
    final T v;
    try {
      v = body();
    } catch (e, s) {
      out.completeError(e, s);
      return;
    }
    try {
      await GoogleFonts.pendingFonts();
    } catch (_) {}
    out.complete(v);
  }, (_, __) {}, zoneSpecification: ZoneSpecification(print: (_, __, ___, ____) {}));
  return out.future;
}

/// The family a rendered text really uses (its RichText's merged style).
TextStyle _rendered(WidgetTester tester, String text) => tester
    .widget<RichText>(find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == text))
    .text
    .style!;

http.Response _json(Object body) =>
    http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});

void _size(WidgetTester tester, Size size) {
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

void main() {
  late TextStyle Function(String, TextStyle) realFontFor;
  setUp(() {
    realFontFor = AppTheme.fontFor;
    L10n.debugSet('en');
    AppColors.dark = false;
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
  });
  tearDown(() {
    AppTheme.useAppFonts = false;
    AppTheme.fontFor = realFontFor;
    GoogleFonts.config.allowRuntimeFetching = true;
    L10n.debugSet('en');
    AppColors.dark = false;
  });

  /// Names the family instead of fetching it — for screens rendered with
  /// the fonts on.
  void fakeFonts() => AppTheme.fontFor = (family, base) => base.copyWith(fontFamily: family);

  test('off by default: no Google font anywhere, so tests and previews never fetch one', () {
    expect(AppTheme.useAppFonts, isFalse);
    final t = AppTheme.light;
    expect(t.textTheme.bodyMedium!.fontFamily, 'Roboto');
    expect(t.textTheme.headlineSmall!.fontFamily, 'Roboto');
    expect(t.appBarTheme.titleTextStyle!.fontFamily, isNull);
    expect([Cap.title().fontFamily, Cap.body().fontFamily, Cap.caption().fontFamily, Cap.display().fontFamily], everyElement(isNull));
    expect(identical(AppTheme.light, AppTheme.light), isTrue, reason: 'the plain theme, built once');
  });

  test("the rider app's sizes and weights (light and dark), and its app-bar title", () {
    for (final t in [AppTheme.light, AppTheme.dark]) {
      final tt = t.textTheme;
      // gora_user AppTheme.lightTheme textTheme.
      expect((tt.headlineLarge!.fontSize, tt.headlineLarge!.fontWeight), (32, FontWeight.bold));
      expect((tt.headlineMedium!.fontSize, tt.headlineMedium!.fontWeight), (24, FontWeight.bold));
      expect((tt.headlineSmall!.fontSize, tt.headlineSmall!.fontWeight), (20, FontWeight.w600));
      expect((tt.titleLarge!.fontSize, tt.titleLarge!.fontWeight), (18, FontWeight.w600));
      expect((tt.titleMedium!.fontSize, tt.titleMedium!.fontWeight), (16, FontWeight.w500));
      expect((tt.bodyLarge!.fontSize, tt.bodyLarge!.height), (16, 1.5));
      expect((tt.bodyMedium!.fontSize, tt.bodyMedium!.height), (14, 1.4));
      expect((tt.bodySmall!.fontSize, tt.bodySmall!.height), (12, 1.3));
      // The rider app's app bar: 18, semi-bold.
      expect((t.appBarTheme.titleTextStyle!.fontSize, t.appBarTheme.titleTextStyle!.fontWeight), (18, FontWeight.w600));
    }
    final bar = capAppBar('Support') as AppBar;
    expect((bar.titleTextStyle!.fontSize, bar.titleTextStyle!.fontWeight), (18, FontWeight.w600));
  });

  test('fonts on (the real google_fonts): headings Baloo 2, text Poppins, each weight its own file', () async {
    GoogleFonts.config.allowRuntimeFetching = false;
    AppTheme.useAppFonts = true;
    final got = await _withRealFonts(() {
      final l = AppTheme.light, d = AppTheme.dark;
      return {
        'body': l.textTheme.bodyMedium!,
        'bodyDark': d.textTheme.bodyMedium!,
        'label': l.textTheme.labelLarge!,
        'headline': l.textTheme.headlineSmall!,
        'titleLarge': d.textTheme.titleLarge!,
        'display': l.textTheme.displayLarge!,
        'appBar': l.appBarTheme.titleTextStyle!,
        'button': l.elevatedButtonTheme.style!.textStyle!.resolve({})!,
        'snack': d.snackBarTheme.contentTextStyle!,
        'capTitle': Cap.title(size: 20),
        'capDisplay': Cap.display(),
        'capBody': Cap.body(),
        'capCaption': Cap.caption(),
        'capBar': (capAppBar('Support') as AppBar).titleTextStyle!,
      };
    });
    String? f(String k) => got[k]!.fontFamily;
    expect([f('body'), f('bodyDark')], ['Poppins_regular', 'Poppins_regular']);
    expect(got['body']!.fontFamilyFallback, ['Poppins']);
    expect(f('label'), 'Poppins_500', reason: "Material's label weight, its own file");
    expect([f('headline'), f('titleLarge'), f('appBar'), f('capBar')], everyElement('Baloo2_600'));
    expect(f('display'), 'Baloo2_regular');
    expect(f('button'), 'Poppins_800');
    expect(f('snack'), 'Poppins_500');
    expect(f('capTitle'), 'Baloo2_800');
    expect(f('capDisplay'), 'Baloo2_800', reason: 'w900 → the heaviest Baloo 2');
    expect(f('capBody'), 'Poppins_600');
    expect(f('capCaption'), 'Poppins_500');
    // As the rider app: Baloo 2 6 % larger, no letter spacing.
    expect(got['capTitle']!.fontSize, closeTo(21.2, 0.001));
    expect(got['capTitle']!.letterSpacing, 0);
    expect(got['capTitle']!.height, 1.2, reason: 'its own line height kept');
    expect(got['appBar']!.fontSize, closeTo(18 * 1.06, 0.001));
    expect(got['appBar']!.height, 1.15, reason: "Baloo 2's tall line height tightened");
    expect(got['capBody']!.fontSize, 14, reason: 'Poppins at the same size');
  });

  test('Hindi with fonts on: no letter spacing anywhere; English keeps it', () {
    fakeFonts();
    AppTheme.useAppFonts = true;
    expect(Cap.overline().letterSpacing, 1.5);
    expect(AppTheme.light.textTheme.bodyMedium!.letterSpacing, isNull, reason: "left to Material's 0.25");
    expect(AppTheme.light.textTheme.bodyMedium!.fontFamily, 'Poppins');
    L10n.debugSet('hi');
    final t = AppTheme.light;
    expect(t.textTheme.bodyMedium!.letterSpacing, 0);
    expect(t.textTheme.labelLarge!.letterSpacing, 0);
    expect(t.textTheme.headlineLarge!.letterSpacing, 0, reason: 'was -0.5');
    expect(Cap.overline().letterSpacing, 0);
    expect(Cap.title().letterSpacing, 0);
    expect(Cap.display().letterSpacing, 0);
    expect(AppTheme.dark.inputDecorationTheme.hintStyle, isNull, reason: 'none set: the text theme gives it');
  });

  testWidgets('Hindi app (hi locale, dense script): the theme a screen reads has Poppins and no letter spacing',
      (tester) async {
    fakeFonts();
    AppTheme.useAppFonts = true;
    L10n.debugSet('hi');
    late ThemeData seen;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('hi'),
      supportedLocales: const [Locale('en'), Locale('hi')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: AppTheme.light,
      home: Builder(builder: (ctx) {
        seen = Theme.of(ctx);
        return const Scaffold(body: Text('नमस्ते'));
      }),
    ));
    await tester.pump();
    expect(seen.textTheme.bodyMedium!.fontFamily, 'Poppins');
    expect(seen.textTheme.bodyMedium!.letterSpacing, 0, reason: "beats the dense script's 0.25");
    expect(seen.textTheme.bodyLarge!.letterSpacing, 0);
    expect(seen.textTheme.headlineSmall!.fontFamily, 'Baloo 2');
    expect(_rendered(tester, 'नमस्ते').fontFamily, 'Poppins');
    expect(_rendered(tester, 'नमस्ते').letterSpacing, 0);
  });

  testWidgets('a real screen with fonts on, 320 px, dark, Hindi: Baloo 2 headings, Poppins text, no overflow',
      (tester) async {
    fakeFonts();
    AppTheme.useAppFonts = true;
    L10n.debugSet('hi');
    AppColors.dark = true;
    _size(tester, const Size(320, 640));
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/auth/driver/support/tickets')) {
        return _json({'tickets': [
          {'_id': 't1', 'subject': 'Payment not received for my last ride', 'status': 'in_progress',
            'messages': [{'sender': 'driver', 'message': 'Hello', 'sentAt': '2026-12-02T10:00:00Z'}],
            'createdAt': '2026-12-02T10:00:00Z', 'updatedAt': '2026-12-02T10:00:00Z'},
        ]});
      }
      return _json({});
    });
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(theme: AppTheme.dark, home: const SupportPage()));
      await _pumpFor(tester);
      expect(tester.takeException(), isNull);
      // App bar title (capAppBar): Baloo 2.
      expect(_rendered(tester, 'Support tickets'.tr).fontFamily, 'Baloo 2');
      // Plain text (no font of its own) inherits Poppins from the theme.
      expect(_rendered(tester, 'Payment not received for my last ride').fontFamily, 'Poppins');
      await tester.tap(find.byIcon(Icons.add_rounded));
      await _pumpFor(tester);
      expect(tester.takeException(), isNull);
      expect(_rendered(tester, 'New Support Ticket'.tr).fontFamily, 'Baloo 2');
      expect(_rendered(tester, 'Submit Ticket'.tr).fontFamily, 'Poppins', reason: "the button theme's font");
      expect(_rendered(tester, 'Screenshots (optional)'.tr).fontFamily, 'Poppins');
      expect(_rendered(tester, 'Screenshots (optional)'.tr).letterSpacing, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    }, () => client);
  });
}
