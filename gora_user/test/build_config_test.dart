import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Item 12: what the app asks Android for and what it ships with.
//  * no CALL_PHONE: "Call driver" opens the dialer (tel:), it never dials;
//  * no unused packages (location, flutter_map, latlong2); intl, which the
//    inquiry form imports, is a real dependency;
//  * a release build is signed with the upload keystore or not built at all
//    (it used to fall back to the debug key when key.properties was missing).
// ─────────────────────────────────────────────────────────────────────────────

void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
  final pubspec = File('pubspec.yaml').readAsStringSync();
  final gradle = File('android/app/build.gradle.kts').readAsStringSync();

  test('no CALL_PHONE; the dialer is reached through tel: only', () {
    expect(manifest, isNot(contains('android.permission.CALL_PHONE')));
    expect(manifest, contains('android:scheme="tel"'), reason: 'the dialer query stays');
    final dial = File('lib/utils/call_util.dart').readAsStringSync();
    expect(dial, contains("Uri(scheme: 'tel'"));
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      expect(f.readAsStringSync(), isNot(contains('ACTION_CALL')), reason: f.path);
    }
  });

  test('unused packages are gone, intl is declared', () {
    final deps = RegExp(r'^dependencies:\n((?:  .*\n|\s*\n|\s*#.*\n)*)', multiLine: true).firstMatch(pubspec)!.group(1)!;
    for (final gone in ['location', 'flutter_map', 'latlong2']) {
      expect(RegExp('^  $gone:', multiLine: true).hasMatch(deps), isFalse, reason: gone);
    }
    expect(RegExp(r'^  intl:', multiLine: true).hasMatch(deps), isTrue);
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      final src = f.readAsStringSync();
      for (final gone in ['package:location/', 'package:flutter_map/', 'package:latlong2/']) {
        expect(src, isNot(contains(gone)), reason: f.path);
      }
    }
  });

  test('release builds: the upload keystore or a failed build, never the debug key', () {
    final release = RegExp(r'release \{([\s\S]*?)\n        \}').firstMatch(gradle)!.group(1)!;
    expect(release, isNot(contains('signingConfigs.getByName("debug")')));
    expect(release, contains('signingConfigs.getByName("release")'));
    expect(gradle, contains('requireReleaseKeystore'));
    expect(gradle, contains('it.name == "preReleaseBuild"'));
    expect(gradle, contains('throw GradleException('));
  });
}
