import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gora_driver/app/app.dart';
import 'package:gora_driver/features/splash/splash_page.dart';
import 'package:gora_driver/services/session.dart';

// Smoke test: the driver app builds and mounts a MaterialApp.
//
// This file previously held the unmodified Flutter counter template — it
// referenced a `MyApp` class that has never existed in this project, so the
// suite did not compile at all.
//
// GoraDriverApp supplies its own providers and bloc, so it can be pumped
// directly. Assertions run on the first frame — pumpAndSettle would never
// return, because the splash screen polls.
void main() {
  testWidgets('Driver app boots without throwing', (WidgetTester tester) async {
    await tester.pumpWidget(const GoraDriverApp());

    expect(find.byType(GoraDriverApp), findsOneWidget);
    expect(find.byType(MaterialApp), findsOneWidget);

    // The splash schedules a 2s Future.delayed before routing. The test binding
    // asserts no timer outlives the widget tree, so drain it rather than leave
    // it pending — otherwise this passes locally and fails as a timer leak.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('one splash at the bottom — nothing under it for popUntil(isFirst) to land on', (tester) async {
    await tester.pumpWidget(const GoraDriverApp());
    final nav = Session.navigatorKey.currentState!;
    // A '/splash' deep link used to push '/' first: a second, dead SplashPage
    // under Home, where "Cancel ride" and back then got stuck.
    expect(nav.canPop(), isFalse, reason: 'the splash is the only route');
    expect(find.byType(SplashPage, skipOffstage: false), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });
}
