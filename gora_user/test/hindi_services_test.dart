import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/l10n/strings_hi.dart';
import 'package:customer_app/services/api_service.dart';
import 'package:customer_app/services/payment_service.dart';
import 'package:customer_app/services/session_guard.dart';
import 'package:customer_app/utils/ride_booking.dart';
import 'package:customer_app/utils/server_errors.dart';
import 'package:customer_app/widgets/ride_cancelled_dialog.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Hindi beyond the screens: the services and helpers that put words on screen
// (sign-out reasons, the dialer, booking results, payments, the location
// prompt), the server's refusals by code, and a lib-wide check that no
// `Text('English sentence')` is left without `.tr`.
// ─────────────────────────────────────────────────────────────────────────────

/// Files outside the other Hindi tests' screen lists whose words reach the
/// rider.
const kServiceFiles = [
  'lib/services/session_guard.dart',
  'lib/services/payment_service.dart',
  'lib/services/location_service.dart',
  'lib/services/api_service.dart',
  'lib/utils/call_util.dart',
  'lib/utils/ride_booking.dart',
  'lib/utils/server_errors.dart',
  'lib/utils/book_again.dart',
  'lib/widgets/ride_cancelled_dialog.dart',
  'lib/services/foreground_push.dart',
];

/// The `.tr` keys in a Dart source file: string literals directly followed
/// by `.tr` or `.trf(`, with comments skipped and interpolation followed (a
/// key inside `${…}` counts). [interpolated] collects `'…$x…'.tr` mistakes.
/// (The same scanner as hindi_ride_test.dart.)
class _TrScanner {
  _TrScanner(this.src);
  final String src;
  final keys = <String>[];
  final interpolated = <String>[];
  static const _esc = {'n': '\n', 't': '\t', 'r': '\r'};
  static final _ident = RegExp(r'[A-Za-z0-9_$]');
  static final _trCall = RegExp(r'^\s*\.(trf|tr)(?![A-Za-z0-9_])');

  List<String> scan() {
    _code(0);
    return keys;
  }

  bool _isTr(int at) => _trCall.hasMatch(src.substring(at, math.min(at + 12, src.length)));

  int _code(int i, {bool inner = false}) {
    var depth = 0;
    while (i < src.length) {
      if (src.startsWith('//', i)) {
        final j = src.indexOf('\n', i);
        if (j < 0) return src.length;
        i = j;
        continue;
      }
      if (src.startsWith('/*', i)) {
        final j = src.indexOf('*/', i + 2);
        i = j < 0 ? src.length : j + 2;
        continue;
      }
      final c = src[i];
      final raw = c == 'r' && i + 1 < src.length && (src[i + 1] == "'" || src[i + 1] == '"') &&
          !(i > 0 && _ident.hasMatch(src[i - 1]));
      if (c == "'" || c == '"' || raw) {
        final start = i;
        final (end, value) = _string(i);
        if (_isTr(end)) {
          if (value != null) {
            keys.add(value);
          } else {
            interpolated.add(src.substring(start, end));
          }
        }
        i = end;
        continue;
      }
      if (c == '{') depth++;
      if (c == '}') {
        if (inner && depth == 0) return i + 1;
        depth--;
      }
      i++;
    }
    return i;
  }

  (int, String?) _string(int i) {
    var raw = false;
    if (src[i] == 'r') {
      raw = true;
      i++;
    }
    final q = src[i];
    final triple = src.startsWith(q * 3, i);
    final delim = triple ? q * 3 : q;
    i += delim.length;
    final b = StringBuffer();
    var interp = false;
    while (i < src.length) {
      if (src.startsWith(delim, i)) return (i + delim.length, interp ? null : b.toString());
      final c = src[i];
      if (!raw && c == r'\') {
        final nx = src[i + 1];
        b.write(_esc[nx] ?? nx);
        i += 2;
        continue;
      }
      if (!raw && c == r'$') {
        interp = true;
        if (src[i + 1] == '{') {
          i = _code(i + 2, inner: true);
        } else {
          i++;
        }
        continue;
      }
      if (!triple && c == '\n') return (i, null);
      b.write(c);
      i++;
    }
    return (i, null);
  }
}

Set<String> _placeholders(String s) => RegExp(r'\{(\w+)\}').allMatches(s).map((m) => m.group(1)!).toSet();

http.Response _json(Object body, [int status = 200]) => http.Response(jsonEncode(body), status);

/// Latin words of 4+ letters: English left in a Hindi text.
final _english = RegExp('[A-Za-z]{4,}');

void main() {
  tearDown(() => L10n.debugSet('en'));

  group('every key has Hindi', () {
    test('every .tr / .trf key in the service files', () {
      final missing = <String>[];
      final interpolated = <String>[];
      var count = 0;
      for (final path in kServiceFiles) {
        final scanner = _TrScanner(File(path).readAsStringSync());
        final keys = scanner.scan();
        count += keys.length;
        for (final k in keys) {
          if (!hiStrings.containsKey(k)) missing.add('$path: $k');
        }
        interpolated.addAll(scanner.interpolated.map((s) => '$path: $s'));
      }
      expect(count, greaterThan(40), reason: 'the scan found the keys');
      expect(missing, isEmpty, reason: 'English would show in Hindi mode');
      expect(interpolated, isEmpty, reason: r"use '{name}'.trf({...}), not '$name'.tr");
    });

    test('values shown with .tr: server refusals, payment note, cancel reasons, fare answers', () {
      final shown = [
        ...kServerErrorText.values,
        ...kServerErrorDetail.values,
        PaymentService.confirmingLater,
        PaymentService.kPaymentStartUnreachable,
        ApiService.offlineMessage,
        ...kDriverCancelReasons,
        'This service is not available right now. Please try another service.',
        'Service not available here',
        'Rides are not available here right now.',
        'No rides are available here right now.',
      ];
      expect([for (final k in shown) if (!hiStrings.containsKey(k)) k], isEmpty);
    });

    test('Hindi keeps every placeholder and is never empty', () {
      final bad = <String>[];
      hiStrings.forEach((en, hi) {
        if (hi.trim().isEmpty || !_placeholders(en).containsAll(_placeholders(hi)) ||
            !_placeholders(hi).containsAll(_placeholders(en))) {
          bad.add(en);
        }
      });
      expect(bad, isEmpty);
    });

    // Finds them all: a Text widget given an English sentence without .tr,
    // anywhere in the app. (The tax invoice PDF is English on purpose and uses
    // pw.Text, which this does not match.)
    test("no Text('English sentence') without .tr anywhere in lib", () {
      final plain = RegExp(r'''(?<![A-Za-z_.])Text\(\s*(['"])([A-Z][^'"$\n]* [^'"$\n]*)\1\s*[,)]''');
      final found = <String>[];
      var files = 0;
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
        final path = f.path.replaceAll(r'\', '/');
        if (!path.endsWith('.dart') || path.contains('/l10n/')) continue;
        files++;
        for (final m in plain.allMatches(f.readAsStringSync())) {
          found.add('$path: ${m.group(2)}');
        }
      }
      expect(files, greaterThan(100));
      expect(found, isEmpty, reason: 'wrap these in .tr and add Hindi');
      // The pattern itself: it would have caught the old dialer message.
      expect(plain.hasMatch("const SnackBar(content: Text('Phone number is not available yet'))"), isTrue);
      expect(plain.hasMatch("Text('Phone number is not available yet'.tr)"), isFalse);
    });
  });

  group('the words the services show, in Hindi', () {
    test('sign-out reasons', () {
      L10n.debugSet('hi');
      for (final r in SignOutReason.values) {
        final text = SessionGuard.messageFor(r);
        expect(_english.hasMatch(text), isFalse, reason: '$r: $text');
      }
    });

    test('booking results', () {
      L10n.debugSet('hi');
      expect(refundedMessage('Account on hold', 800), contains('₹800'));
      expect(refundedMessage('Account on hold', 800), startsWith('यात्रा बुक नहीं हो सकी'));
      expect(excessRefundMessage(50), '₹50 अतिरिक्त राशि वॉलेट में वापस');
      L10n.debugSet('en');
      expect(refundedMessage('Account on hold', 800),
          'The trip could not be booked (Account on hold). Your payment of ₹800 has been returned to your Gora wallet.');
      expect(excessRefundMessage(50), '₹50 extra refunded to wallet');
    });

    test('a booking refused for coming too often is a limit, not a failure', () {
      expect(isBookingLimit({'httpStatus': 429, 'code': 'BOOKING_LIMIT'}), isTrue);
      expect(isBookingLimit({'httpStatus': 409, 'code': 'SCHEDULED_LIMIT'}), isTrue);
      expect(isBookingLimit({'httpStatus': 400, 'error': 'Bad pickup'}), isFalse);
    });
  });

  group('server refusals by code', () {
    test('Hindi: a known code reads Hindi; the server words are kept aside', () {
      L10n.debugSet('hi');
      final res = <String, dynamic>{'error': 'Too many tries. Please try again later.', 'code': 'RATE_LIMITED'};
      localizeServerError(res);
      expect(res['error'], hiStrings[kServerErrorText['RATE_LIMITED']]);
      expect(res['serverError'], 'Too many tries. Please try again later.');
      expect(res['code'], 'RATE_LIMITED');
    });

    test('English, or a code the app does not know: unchanged', () {
      final en = <String, dynamic>{'error': 'You already have 3 rides booked for later.', 'code': 'SCHEDULED_LIMIT'};
      localizeServerError(en);
      expect(en['error'], 'You already have 3 rides booked for later.');
      L10n.debugSet('hi');
      final unknown = <String, dynamic>{'error': 'Payment not completed', 'code': 'SOMETHING_NEW'};
      localizeServerError(unknown);
      expect(unknown['error'], 'Payment not completed');
      expect(unknown.containsKey('serverError'), isFalse);
    });

    test('through ApiService: a 429 on booking and SERVICE_OFF on a fare answer', () async {
      SharedPreferences.setMockInitialValues({'user_token': 't'});
      L10n.debugSet('hi');
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/rides/book')) {
          // The server's contract: 429 {error, code, limit: 10, windowMin: 10}.
          return _json({
            'error': 'Too many bookings in a short time. Please wait a few minutes and try again.',
            'code': 'BOOKING_LIMIT', 'limit': 10, 'windowMin': 10,
          }, 429);
        }
        return _json({
          'available': false, 'code': 'SERVICE_OFF',
          'message': 'This service is not available right now. Please try another service.',
        });
      });
      await http.runWithClient(() async {
        final book = await ApiService.post('/rides/book', {'service': 'taxi'}, auth: true);
        expect(book['httpStatus'], 429);
        expect(book['code'], 'BOOKING_LIMIT');
        expect(book['error'], 'आप 10 मिनट में ज़्यादा से ज़्यादा 10 राइड बुक कर सकते हैं। कृपया कुछ मिनट रुककर फिर से कोशिश करें।');
        expect(isBookingLimit(book), isTrue);
        final fare = await ApiService.fareEstimate({'service': 'taxi'});
        expect(fare['message'], hiStrings[kServerErrorText['SERVICE_OFF']]);
        expect(fare['available'], isFalse);
      }, () => client);
    });

    test('409 SCHEDULED_LIMIT {limit: 3}: Hindi with the figure; English keeps the server words', () async {
      SharedPreferences.setMockInitialValues({'user_token': 't'});
      final client = MockClient((req) async => _json({
            'error': 'You already have 3 rides booked for later. Cancel one to book another.',
            'code': 'SCHEDULED_LIMIT', 'limit': 3,
          }, 409));
      await http.runWithClient(() async {
        L10n.debugSet('hi');
        final hi = await ApiService.post('/rides/book', {'service': 'taxi'}, auth: true);
        expect(hi['error'], 'आप बाद के लिए ज़्यादा से ज़्यादा 3 राइड बुक रख सकते हैं। दूसरी बुक करने के लिए एक कैंसिल करें।');
        expect(isBookingLimit(hi), isTrue);
        L10n.debugSet('en');
        final en = await ApiService.post('/rides/book', {'service': 'taxi'}, auth: true);
        expect(en['error'], 'You already have 3 rides booked for later. Cancel one to book another.');
      }, () => client);
    });

    test('the figures are used only when the answer carries them all', () {
      L10n.debugSet('en');
      expect(serverErrorText({'code': 'BOOKING_LIMIT', 'limit': 10, 'windowMin': 10}),
          'You can book up to 10 rides in 10 minutes. Please wait a few minutes and try again.');
      expect(serverErrorText({'code': 'BOOKING_LIMIT', 'limit': 10}), kServerErrorText['BOOKING_LIMIT']);
      expect(serverErrorText({'code': 'WEIGHT_TOO_HIGH', 'maxKg': 500}), 'A parcel can weigh at most 500 kg.');
      expect(serverErrorText({'code': 'WEIGHT_TOO_HIGH', 'maxKg': 'lots'}), 'This parcel is too heavy to send.');
      expect(serverErrorText({'code': 'OWN_RIDE'}), 'You pay your part at the end of the ride.');
      expect(serverErrorText({'code': 'NOPE'}), isNull);
    });

    test('parcel weight: 0 or none goes; below 0, not a number or over 500 kg is never sent', () async {
      final sent = <Object?>[];
      final client = MockClient((req) async {
        sent.add(jsonDecode(req.body)['weightKg']);
        return _json({'available': true, 'vehicles': []});
      });
      await http.runWithClient(() async {
        L10n.debugSet('en');
        expect((await ApiService.fareEstimate({'service': 'delivery', 'weightKg': 0}))['available'], isTrue);
        expect((await ApiService.fareEstimate({'service': 'delivery'}))['available'], isTrue);
        expect((await ApiService.fareEstimate({'service': 'delivery', 'weightKg': 500}))['available'], isTrue);

        final neg = await ApiService.fareEstimate({'service': 'delivery', 'weightKg': -2});
        expect(neg['code'], 'INVALID_WEIGHT');
        expect(neg['error'], 'The parcel weight is not valid. Choose a parcel size.');
        expect((await ApiService.fareEstimate({'service': 'delivery', 'weightKg': double.nan}))['code'], 'INVALID_WEIGHT');
        expect((await ApiService.fareEstimate({'service': 'delivery', 'weightKg': 'heavy'}))['code'], 'INVALID_WEIGHT');
        final heavy = await ApiService.fareEstimate({'service': 'delivery', 'weightKg': 501});
        expect(heavy['code'], 'WEIGHT_TOO_HIGH');
        expect(heavy['maxKg'], 500);
        expect(heavy['error'], 'A parcel can weigh at most 500 kg.');
        L10n.debugSet('hi');
        expect((await ApiService.fareEstimate({'service': 'delivery', 'weightKg': 900}))['error'],
            'पार्सल का वज़न ज़्यादा से ज़्यादा 500 किलो हो सकता है।');
      }, () => client);
      expect(sent, [0, null, 500], reason: 'only what the server accepts goes out');
      expect(ApiService.parcelWeightProblem('7.5'), isNull, reason: 'the server reads a number in a string');
      expect(ApiService.parcelWeightProblem(''), isNull);
      expect(ApiService.parcelWeightProblem(-0.1)?['code'], 'INVALID_WEIGHT');
    });

    test("the server's own 400 WEIGHT_TOO_HIGH reads Hindi too", () async {
      L10n.debugSet('hi');
      await http.runWithClient(() async {
        final res = await ApiService.fareEstimate({'service': 'delivery', 'weightKg': 5});
        expect(res['httpStatus'], 400);
        expect(res['error'], 'पार्सल का वज़न ज़्यादा से ज़्यादा 500 किलो हो सकता है।');
        expect(res['serverError'], 'Parcels can weigh at most 500 kg');
      }, () => MockClient((_) async => _json(
          {'error': 'Parcels can weigh at most 500 kg', 'code': 'WEIGHT_TOO_HIGH', 'maxKg': 500}, 400)));
    });
  });
}
