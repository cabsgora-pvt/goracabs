import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/features/ride/logic/ride_actions.dart';
import 'package:gora_driver/features/ride/widgets/ride_details_sheet.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The driver's "Cancel ride" sheet: the reasons as a list with a radio on the
// right, "Go back" | "Cancel ride" across the bottom, a close (X) above it.
// Picking a reason never cancels by itself; the server gets the English reason.
// ─────────────────────────────────────────────────────────────────────────────

const _reasons = [
  'Unsafe pickup area',
  'Heavy traffic',
  'Unable to swipe Arrived',
  'Asked to buy items',
  'Wrong pickup location',
  'Long pickup',
  'Asked to send parcel',
  'Vehicle issue',
  'Other',
];

/// Opens the sheet from a button; [result] gets what it resolves to.
Future<void> _open(WidgetTester tester, List<Object?> result) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () async => result.add(await showDriverCancelSheet(context)),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

Finder _confirm() => find.byKey(const Key('confirm-cancel-ride'));

void main() {
  tearDown(() {
    L10n.debugSet('en');
    AppColors.dark = false;
  });

  test('the nine reasons, in this order', () {
    expect(driverCancelReasons, _reasons);
  });

  testWidgets('title, line, the reasons top to bottom, and the two buttons', (tester) async {
    final result = <Object?>[];
    await _open(tester, result);
    expect(find.text('Cancel ride'), findsNWidgets(2), reason: 'the title and the button');
    expect(find.text('Please select a reason to cancel the ride'), findsOneWidget);
    expect(find.text('Go back'), findsOneWidget);
    expect(find.byKey(const Key('cancel-sheet-close')), findsOneWidget);
    var lastY = -1.0;
    for (final r in _reasons) {
      final f = find.byKey(ValueKey('cancel_reason_$r'));
      expect(f, findsOneWidget, reason: r);
      final y = tester.getTopLeft(f).dy;
      expect(y, greaterThan(lastY), reason: '$r comes after the one before');
      lastY = y;
      // The radio is on the right of the words.
      final words = tester.getCenter(find.descendant(of: f, matching: find.text(r)));
      final radio = tester.getCenter(find.descendant(of: f, matching: find.byIcon(Icons.radio_button_off)));
      expect(radio.dx, greaterThan(words.dx), reason: r);
    }
    // Go back on the left, Cancel ride on the right, side by side.
    final back = tester.getCenter(find.byKey(const Key('cancel-sheet-go-back')));
    final cancel = tester.getCenter(_confirm());
    expect(back.dx, lessThan(cancel.dx));
    expect((back.dy - cancel.dy).abs(), lessThan(1));
  });

  testWidgets('a reason only marks itself; "Cancel ride" then sends it', (tester) async {
    final result = <Object?>[];
    await _open(tester, result);
    expect(tester.widget<ElevatedButton>(_confirm()).onPressed, isNull, reason: 'off until a reason is picked');
    await tester.tap(find.byKey(const ValueKey('cancel_reason_Heavy traffic')));
    await tester.pump();
    expect(result, isEmpty, reason: 'picking a reason does not cancel');
    expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('cancel_reason_Heavy traffic')), matching: find.byIcon(Icons.radio_button_checked)),
        findsOneWidget);
    // Another one: the mark moves.
    await tester.tap(find.byKey(const ValueKey('cancel_reason_Long pickup')));
    await tester.pump();
    expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('cancel_reason_Long pickup')), matching: find.byIcon(Icons.radio_button_checked)),
        findsOneWidget);
    await tester.tap(_confirm());
    await tester.pumpAndSettle();
    expect(result, ['Long pickup']);
  });

  testWidgets('"Go back" and the X both leave without a reason', (tester) async {
    final result = <Object?>[];
    await _open(tester, result);
    final other = find.byKey(const ValueKey('cancel_reason_Other'));
    await tester.ensureVisible(other);
    await tester.pumpAndSettle();
    await tester.tap(other);
    await tester.pump();
    expect(find.descendant(of: other, matching: find.byIcon(Icons.radio_button_checked)), findsOneWidget,
        reason: 'a reason picked, and still nothing sent on Go back');
    await tester.tap(find.byKey(const Key('cancel-sheet-go-back')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('cancel-sheet-close')));
    await tester.pumpAndSettle();
    expect(result, [null, null]);
  });

  testWidgets('Hindi, dark, 320 × 568: fits; the last reason scrolls into reach and goes in English', (tester) async {
    L10n.debugSet('hi');
    AppColors.dark = true;
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    // The phone's gesture bar.
    tester.view.padding = const FakeViewPadding(bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(bottom: 34);
    addTearDown(tester.view.reset);
    final result = <Object?>[];
    await _open(tester, result);
    expect(tester.takeException(), isNull);
    expect(find.text('राइड कैंसिल करने का कारण चुनें'), findsOneWidget);
    expect(find.text('वापस जाएं'), findsOneWidget);
    final last = find.byKey(const ValueKey('cancel_reason_Other'));
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pump();
    // The buttons stay on screen, below the list and above the gesture bar.
    final cancel = tester.getRect(_confirm());
    expect(cancel.bottom, lessThanOrEqualTo(568 - 34));
    expect(tester.getRect(last).bottom, lessThanOrEqualTo(cancel.top + 0.5));
    await tester.tap(_confirm());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(result, ['Other'], reason: 'the server gets the English reason');
  });

  test('every reason and the sheet\'s words have Hindi', () {
    for (final s in [..._reasons, 'Cancel ride', 'Please select a reason to cancel the ride', 'Go back']) {
      expect(hiStrings[s], isNotNull, reason: s);
    }
  });
}
