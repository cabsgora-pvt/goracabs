import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:customer_app/widgets/app_text_scale.dart';

// The app holds text scale between 1.0 and 1.3 (AppTextScale). Flutter's date
// picker clamps that scaler again to the current scale (1.0 on a normal
// phone); a clamped scaler of 1.0–1.0 failed an assert, so every date / time
// picker (round trip, schedule) crashed in debug builds. Pickers must open.
void main() {
  Future<void> openPicker(WidgetTester tester, double phoneScale, {bool time = false}) async {
    tester.platformDispatcher.textScaleFactorTestValue = phoneScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => AppTextScale(child: child!),
      home: Builder(builder: (context) => Scaffold(body: Center(child: ElevatedButton(
        onPressed: () => time
            ? showTimePicker(context: context, initialTime: const TimeOfDay(hour: 9, minute: 30))
            : showDatePicker(context: context, initialDate: DateTime(2026, 12, 18), firstDate: DateTime(2026, 12, 1), lastDate: DateTime(2027, 1, 31)),
        child: const Text('open'),
      )))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  for (final s in [1.0, 0.85, 1.3, 2.0]) {
    testWidgets('date picker opens with the phone at ${s}x', (tester) async {
      await openPicker(tester, s);
      expect(tester.takeException(), isNull);
      expect(find.byType(DatePickerDialog), findsOneWidget);
    });
    testWidgets('time picker opens with the phone at ${s}x', (tester) async {
      await openPicker(tester, s, time: true);
      expect(tester.takeException(), isNull);
      expect(find.byType(TimePickerDialog), findsOneWidget);
    });
  }

  test('scale still held between 1.0 and 1.3', () {
    expect(appTextScaler(const TextScaler.linear(2.0)).scale(10), closeTo(13, 1e-9));
    expect(appTextScaler(const TextScaler.linear(0.8)).scale(10), closeTo(10, 1e-9));
    expect(appTextScaler(const TextScaler.linear(1.15)).scale(10), closeTo(11.5, 1e-9));
  });
}
