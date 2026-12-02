import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/hi_ride.dart';
import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/providers/theme_provider.dart';
import 'package:customer_app/providers/user_provider.dart';
import 'package:customer_app/screens/rating_screen.dart';
import 'package:customer_app/theme/app_theme.dart';
import 'package:customer_app/utils/driver_rating.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Rating the driver ("review system like star par suggestion like driver"):
// quick suggestions that follow the stars — praise at 4–5, what could be
// better at 3, what went wrong at 1–2 — under a heading that asks the
// matching question. Multi-select; a star change keeps only the tags the new
// stars offer; the comment box stays. POST /rides/:id/rate {rating, review,
// tags} with the English tags (≤ 8), shown in Hindi through .tr.
// ─────────────────────────────────────────────────────────────────────────────

Widget _app(Widget child, {bool dark = false}) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: child,
      ),
    );

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await tester.pump();
}

Finder _tag(String t) => find.byKey(ValueKey('rating-tag-$t'));
Finder _star(int n) => find.byKey(ValueKey('rating-star-$n'));

/// The tags shown as picked (they carry a check mark).
List<String> _picked(WidgetTester tester) => [
      for (final t in [...driverPraiseTags, ...driverNeutralTags, ...driverIssueTags])
        if (_tag(t).evaluate().isNotEmpty &&
            find.descendant(of: _tag(t), matching: find.byIcon(Icons.check_rounded)).evaluate().isNotEmpty)
          t,
    ];

/// Submits and returns what reached POST /rides/r-1/rate. The screen then
/// goes home; the tree is cleared before the home screen gets going.
Future<Map<String, dynamic>> _submit(WidgetTester tester, List<Map<String, dynamic>> sent) async {
  await _tap(tester, find.text('Submit Rating'));
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 10));
  while (tester.takeException() != null) {}
  expect(sent, hasLength(1));
  return sent.single;
}

MockClient _server(List<Map<String, dynamic>> sent) => MockClient((req) async {
      if (req.method == 'POST' && req.url.path == '/api/rides/r-1/rate') {
        sent.add(jsonDecode(req.body) as Map<String, dynamic>);
        return http.Response(jsonEncode({'success': true, 'rated': 'driver', 'rating': 5}), 200);
      }
      return http.Response('{}', 200);
    });

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({'user_token': 'rider-token'}));

  group('the tag lists', () {
    test('follow the stars', () {
      expect(driverRatingTags(0), isEmpty);
      expect(driverRatingTags(1), driverIssueTags);
      expect(driverRatingTags(2), driverIssueTags);
      expect(driverRatingTags(3), driverNeutralTags);
      expect(driverRatingTags(4), driverPraiseTags);
      expect(driverRatingTags(5), driverPraiseTags);
      expect(driverPraiseTags, ['Polite', 'Safe driving', 'Clean vehicle', 'On time', 'Knew the route', 'Smooth ride']);
      expect(driverNeutralTags,
          ['Could be more polite', 'Vehicle could be cleaner', 'Took a longer route', 'Late for pickup', 'Loud music']);
      expect(driverIssueTags, [
        'Rude', 'Unsafe driving', 'Dirty vehicle', 'Late', 'Wrong route', 'Asked for extra money',
        'Asked to pay outside the app', 'Vehicle did not match the app',
      ]);
      expect(driverRatingQuestion(0), isNull);
      expect(driverRatingQuestion(2), 'What went wrong?');
      expect(driverRatingQuestion(3), 'What could be better?');
      expect(driverRatingQuestion(4), 'What did you like?');
    });

    test('a star change keeps only what the new stars offer', () {
      expect(keepDriverTagsFor(4, {'Polite', 'On time'}), {'Polite', 'On time'});
      expect(keepDriverTagsFor(1, {'Polite', 'On time'}), isEmpty);
      expect(keepDriverTagsFor(5, {'Rude', 'Polite'}), {'Polite'});
      expect(keepDriverTagsFor(0, {'Rude'}), isEmpty);
    });

    test('what is sent: offered tags only, in the shown order, at most 8, within the server\'s 40 chars', () {
      expect(driverRatingTagsToSend(5, {'On time', 'Polite', 'Rude'}), ['Polite', 'On time']);
      expect(driverRatingTagsToSend(1, driverIssueTags.reversed), driverIssueTags);
      expect(driverRatingTagsToSend(1, driverIssueTags), hasLength(kMaxRatingTags));
      expect(driverRatingTagsToSend(0, {'Rude'}), isEmpty);
      for (final t in [...driverPraiseTags, ...driverNeutralTags, ...driverIssueTags]) {
        expect(t.length, lessThanOrEqualTo(40), reason: t);
        expect(t.trim(), t);
      }
    });

    test('every tag and question has Hindi (hiRide)', () {
      final keys = [
        ...driverPraiseTags, ...driverNeutralTags, ...driverIssueTags,
        for (final s in [1, 3, 5]) driverRatingQuestion(s)!,
      ];
      for (final k in keys) {
        expect(hiRide[k], isNotNull, reason: k);
        expect(RegExp('[ऀ-ॿ]').hasMatch(hiRide[k]!), isTrue, reason: k);
      }
      // No two tags read the same in Hindi.
      final tags = [...driverPraiseTags, ...driverNeutralTags, ...driverIssueTags];
      expect(tags.map((t) => hiRide[t]).toSet(), hasLength(tags.length));
    });
  });

  group('the rating screen', () {
    testWidgets('chips follow the stars; a star change prunes; the body carries the tags', (tester) async {
      _size(tester, const Size(400, 1000));
      final sent = <Map<String, dynamic>>[];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const RatingScreen(driverName: 'Ramesh', vehicleName: 'Cab', rideId: 'r-1')));
        await tester.pump();
        // No suggestions before a star.
        expect(find.byKey(const ValueKey('rating-tags')), findsNothing);
        expect(find.byKey(const ValueKey('rating-question')), findsNothing);

        await _tap(tester, _star(5));
        expect(find.text('What did you like?'), findsOneWidget);
        for (final t in driverPraiseTags) {
          expect(_tag(t), findsOneWidget, reason: t);
        }
        expect(_tag('Rude'), findsNothing);
        await _tap(tester, _tag('Polite'));
        await _tap(tester, _tag('On time'));
        await _tap(tester, _tag('Smooth ride'));
        await _tap(tester, _tag('Smooth ride')); // and off again
        expect(_picked(tester), ['Polite', 'On time']);

        // 4 stars: still praise, the picks stay.
        await _tap(tester, _star(4));
        expect(find.text('What did you like?'), findsOneWidget);
        expect(_picked(tester), ['Polite', 'On time']);

        // 3 stars: what could be better; the praise goes.
        await _tap(tester, _star(3));
        expect(find.text('What could be better?'), findsOneWidget);
        expect(_tag('Loud music'), findsOneWidget);
        expect(_picked(tester), isEmpty);
        await _tap(tester, _tag('Loud music'));

        // 1 star: what went wrong; "Loud music" is not offered, so not kept.
        await _tap(tester, _star(1));
        expect(find.text('What went wrong?'), findsOneWidget);
        for (final t in driverIssueTags) {
          expect(_tag(t), findsOneWidget, reason: t);
        }
        expect(_picked(tester), isEmpty);
        // Dropped for good: back at 3 or 5 stars nothing old comes back picked.
        await _tap(tester, _star(3));
        expect(_picked(tester), isEmpty, reason: '"Loud music" was dropped at 1 star');
        await _tap(tester, _star(5));
        expect(_picked(tester), isEmpty, reason: 'the praise was dropped at 3 stars');
        await _tap(tester, _star(1));
        await _tap(tester, _tag('Asked to pay outside the app'));
        await _tap(tester, _tag('Rude'));
        await tester.enterText(find.byKey(const ValueKey('rating-comment')), '  Wanted ₹100 in cash  ');

        final body = await _submit(tester, sent);
        expect(body['rating'], 1);
        expect(body['review'], 'Wanted ₹100 in cash');
        expect(body['tags'], ['Rude', 'Asked to pay outside the app'], reason: 'English, in the shown order');
      }, () => _server(sent));
    });

    testWidgets('no tags picked: none sent; the comment alone still goes', (tester) async {
      _size(tester, const Size(400, 1000));
      final sent = <Map<String, dynamic>>[];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const RatingScreen(driverName: 'Ramesh', vehicleName: 'Cab', rideId: 'r-1')));
        await tester.pump();
        await _tap(tester, _star(5));
        await tester.enterText(find.byKey(const ValueKey('rating-comment')), 'Great');
        final body = await _submit(tester, sent);
        expect(body, {'rating': 5, 'review': 'Great'});
      }, () => _server(sent));
    });

    testWidgets('all eight issues can be picked and all eight go', (tester) async {
      _size(tester, const Size(400, 1200));
      final sent = <Map<String, dynamic>>[];
      await http.runWithClient(() async {
        await tester.pumpWidget(_app(const RatingScreen(driverName: 'Ramesh', vehicleName: 'Cab', rideId: 'r-1')));
        await tester.pump();
        await _tap(tester, _star(2));
        for (final t in driverIssueTags) {
          await _tap(tester, _tag(t));
        }
        final body = await _submit(tester, sent);
        expect(body['rating'], 2);
        expect(body['tags'], driverIssueTags);
      }, () => _server(sent));
    });
  });

  group('Hindi at 320 px, light and dark', () {
    tearDown(() => L10n.debugSet('en'));

    /// White panels / dark text on the dark theme.
    List<String> darkProblems(WidgetTester tester) {
      final hits = <String>[];
      bool white(Color? c) => c != null && c.a > 0.5 && c.computeLuminance() > 0.85;
      for (final e in find.byWidgetPredicate((_) => true).evaluate()) {
        final w = e.widget;
        Color? c;
        if (w is Container) c = w.color ?? (w.decoration is BoxDecoration ? (w.decoration as BoxDecoration).color : null);
        if (w is DecoratedBox && w.decoration is BoxDecoration) c = (w.decoration as BoxDecoration).color;
        if (w is Material) c = w.color;
        if (w is Scaffold) c = w.backgroundColor;
        if (white(c)) hits.add('white ${w.runtimeType}');
      }
      for (final e in find.byType(RichText).evaluate()) {
        final rt = e.widget as RichText;
        void visit(InlineSpan span, Color? inherited) {
          final color = span.style?.color ?? inherited;
          if (span is TextSpan) {
            final text = span.text ?? '';
            if (text.trim().isNotEmpty && color != null && color.a > 0.5 && color.computeLuminance() < 0.12) {
              hits.add('dark text "$text"');
            }
            for (final child in span.children ?? const <InlineSpan>[]) {
              visit(child, color);
            }
          }
        }

        visit(rt.text, null);
      }
      return hits;
    }

    for (final dark in [false, true]) {
      testWidgets('every star level (${dark ? 'dark' : 'light'})', (tester) async {
        L10n.debugSet('hi');
        _size(tester, const Size(320, 640));
        await tester.pumpWidget(_app(const RatingScreen(driverName: 'Ramesh Kumar Choudhary', vehicleName: 'Prime SUV', rideId: 'r-1'),
            dark: dark));
        await tester.pump();
        for (final stars in [5, 3, 1]) {
          await _tap(tester, _star(stars));
          expect(find.text(hiRide[driverRatingQuestion(stars)]!), findsOneWidget);
          for (final t in driverRatingTags(stars)) {
            expect(find.text(hiRide[t]!), findsOneWidget, reason: t);
            expect(find.text(t), findsNothing, reason: 'English left: $t');
          }
          // Pick them all: the check mark must fit too.
          for (final t in driverRatingTags(stars)) {
            await _tap(tester, _tag(t));
          }
          expect(tester.takeException(), isNull, reason: 'no overflow at 320 px ($stars stars)');
          if (dark) expect(darkProblems(tester), isEmpty);
        }
      });
    }
  });
}
