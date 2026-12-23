import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/config/app_version.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/services/device_id.dart';
import 'package:customer_app/utils/otp_send.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The server reads `x-app-version` to know what this app can answer (RideCheck
// needs 1.8.3 or later). Every call to Gora sends it: the shared headers in
// ApiService, which every request — JSON, places, uploads, files, the OTP —
// goes through. The value is kAppVersion (lib/config/app_version.dart, kept
// equal to pubspec's version name; the app has no package_info_plus).
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body) => http.Response(jsonEncode(body), 200);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DeviceId.debugSet('dev-1');
  });

  test('kAppVersion is pubspec\'s version name (1.8.8 in 1.8.8+32)', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final name = RegExp(r'^version:\s*([0-9.]+)\+\d+\s*$', multiLine: true).firstMatch(pubspec)!.group(1);
    expect(kAppVersion, name);
  });

  test('every kind of call carries x-app-version: get, post, put, patch, delete, places, uploads, files, OTP', () async {
    await ApiService.saveToken('tok');
    final seen = <String, String?>{};
    final api = MockClient((req) async {
      seen['${req.method} ${req.url.path}'] = req.headers['x-app-version'];
      if (req.url.path.startsWith('/api/files/')) return http.Response.bytes([1, 2, 3], 200);
      return _json({'success': true, 'ok': true, 'url': '/api/files/x.jpg', 'predictions': [], 'address': 'A', 'lat': 1, 'lng': 2});
    });
    await http.runWithClient(() async {
      await requestLoginOtp('9876543210'); // mocked: never the real send-otp
      await ApiService.getWallet();
      await ApiService.bookRide({'service': 'taxi'});
      await ApiService.putSavedPlaces({'home': null});
      await ApiService.updateRideLocation('r1', 's1', 23.0, 72.0);
      await ApiService.withdrawAccountRequest('q1');
      await ApiService.placesSearch('Navrangpura');
      await ApiService.reverseGeocode(23.0, 72.0);
      await ApiService.placeDetails('p1');
      await ApiService.uploadSupportScreenshot([1, 2, 3]);
      await ApiService.uploadImage(XFile.fromData(Uint8List.fromList([1, 2, 3]), name: 'a.jpg'));
      await ApiService.sendRideVoice('r1', [1, 2, 3], 2000);
      await ApiService.rideVoiceBytes('/api/files/v.m4a');
      await ApiService.logout();
    }, () => api);
    expect(seen.keys, contains('POST /api/auth/user/send-otp'));
    expect(seen.length, greaterThanOrEqualTo(13));
    for (final e in seen.entries) {
      expect(e.value, kAppVersion, reason: e.key);
    }
  });

  test('signed out too (the server sees the version before any token)', () async {
    Map<String, String>? headers;
    await http.runWithClient(() => ApiService.placesSearch('Bodakdev'), () => MockClient((req) async {
          headers = req.headers;
          return _json({'predictions': []});
        }));
    expect(headers!['x-app-version'], kAppVersion);
    expect(headers!.containsKey('Authorization'), isFalse);
  });

  test('no other code in lib makes its own requests to Gora (all go through ApiService)', () {
    final offenders = <String>[];
    final call = RegExp(r'\bhttp\.(get|post|put|patch|delete|head|read|Client|MultipartRequest|Request|StreamedRequest)\s*\(');
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || f.path.replaceAll('\\', '/').endsWith('lib/services/api_service.dart')) continue;
      if (call.hasMatch(f.readAsStringSync())) offenders.add(f.path);
    }
    expect(offenders, isEmpty, reason: 'send these through ApiService so they carry x-app-version');
  });
}
