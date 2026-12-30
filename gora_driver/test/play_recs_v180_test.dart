// Play Console recommendations (2026-12-30 release dashboard):
// edge-to-edge for older Android, and R8 optimized resource shrinking.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final activity = File('android/app/src/main/kotlin/com/gora/gora_driver/MainActivity.kt').readAsStringSync();

  test('MainActivity is a FlutterFragmentActivity (a ComponentActivity, needed for enableEdgeToEdge)', () {
    expect(activity, contains('class MainActivity : FlutterFragmentActivity()'));
    expect(activity, contains('import io.flutter.embedding.android.FlutterFragmentActivity'));
    expect(activity, isNot(contains('import io.flutter.embedding.android.FlutterActivity\n')));
  });

  test('enableEdgeToEdge() runs before super.onCreate', () {
    expect(activity, contains('import androidx.activity.enableEdgeToEdge'));
    final onCreate = activity.indexOf('override fun onCreate(savedInstanceState: Bundle?)');
    final edge = activity.indexOf('enableEdgeToEdge()', onCreate);
    final sup = activity.indexOf('super.onCreate(savedInstanceState)', onCreate);
    expect(onCreate, greaterThan(0));
    expect(edge, greaterThan(onCreate));
    expect(sup, greaterThan(edge));
  });

  test('R8 optimized resource shrinking is on, with minify + shrinkResources in release', () {
    final props = File('android/gradle.properties').readAsStringSync();
    expect(RegExp(r'^android\.r8\.optimizedResourceShrinking=true\s*$', multiLine: true).hasMatch(props), isTrue);
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, contains('isMinifyEnabled = true'));
    expect(gradle, contains('isShrinkResources = true'));
  });
}
