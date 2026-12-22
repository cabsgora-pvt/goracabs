import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/app/app_routes.dart';
import 'package:gora_driver/core/constants/app_colors.dart';
import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/core/widgets/date_field.dart' show fmtDate;
import 'package:gora_driver/features/account/document_renewal.dart';
import 'package:gora_driver/features/account/pages/documents_page.dart';
import 'package:gora_driver/features/account/pages/renew_document_page.dart';
import 'package:gora_driver/features/auth/bloc/auth_bloc.dart';
import 'package:gora_driver/features/home/bloc/home_bloc.dart' show ExpiredDoc;
import 'package:gora_driver/features/home/pages/home_page.dart' show showDocsExpiredDialog;
import 'package:gora_driver/features/notifications/pages/notification_page.dart';
import 'package:gora_driver/features/registration/doc_expiry_check.dart' show expiryTooEarlyText;
import 'package:gora_driver/features/registration/document_detail_page.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/l10n/strings_hi.dart';
import 'package:gora_driver/providers/driver_provider.dart';
import 'package:gora_driver/providers/theme_provider.dart';
import 'package:gora_driver/services/push_open.dart';
import 'package:gora_driver/services/push_service.dart';

// ─────────────────────────────────────────────────────────────────────────────
// R2 (red fix 2026-12-22): an approved captain whose document with an expiry
// (Driving Licence, insurance …) expired was refused GO (DOCS_EXPIRED) and had
// no way to send the renewed copy — Account → Documents was view-only.
//   · Documents lists what to renew (GET /auth/driver/documents/renewals):
//     a chip each (Expired / Expires in N days / Renewal under review /
//     Renewal not accepted: reason) and Renew (hidden while under review);
//     every document still shows below as before
//   · Renew = the registration KYC form: front (+ back), number, new expiry
//     (after today and after the current expiry only) → POST → "Sent for review"
//   · refusals in the captain's words; the expiry push opens Documents
// ─────────────────────────────────────────────────────────────────────────────

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

final _calls = <http.Request>[];
FutureOr<http.Response?> Function(http.Request r) _api = (_) => null;

Future<T> _withApi<T>(Future<T> Function() body) => http.runWithClient(body, () => MockClient((r) async {
      _calls.add(r);
      return await _api(r) ?? _json({'error': 'not mocked: ${r.method} ${r.url.path}'}, 404);
    }));

List<http.Request> _sent(String method, String path) =>
    _calls.where((r) => r.method == method && r.url.path.endsWith(path)).toList();

Future<void> _pumpFor(WidgetTester tester, [int ms = 600]) async {
  for (var i = 0; i < ms ~/ 100; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void _phone(WidgetTester tester, [Size size = const Size(420, 1800)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _app(Widget home, {bool dark = false}) => MultiProvider(
      providers: [
        ChangeNotifierProvider<DriverProvider>(create: (_) => DriverProvider()),
        ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: MaterialApp(theme: dark ? AppTheme.dark : AppTheme.light, routes: AppRoutes.routes, home: home),
      ),
    );

Future<void> _teardown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
  while (tester.takeException() != null) {}
}

String _iso(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
DateTime _today() {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day);
}

DateTime _inDays(int n) {
  final t = _today();
  return DateTime(t.year, t.month, t.day + n);
}

/// GET /auth/driver/documents/renewals as goraadmin lib/doc-renewal renewalList sends it.
Map<String, dynamic> _renewals({String dlStatus = 'none'}) => {
      'docs': [
        {
          'type': 'dl', 'name': 'Driving Licence', 'expiry': _iso(_inDays(-21)), 'state': 'expired', 'daysLeft': -21,
          'needsBack': true, 'needsNumber': true,
          'renewal': dlStatus == 'pending'
              ? {'status': 'pending', 'expiryDate': _iso(_inDays(400)), 'uploadedAt': '2026-12-22T06:00:00.000Z', 'reason': ''}
              : null,
        },
        {
          'type': 'insurance', 'name': 'Vehicle Insurance', 'expiry': _iso(_inDays(12)), 'state': 'expiring', 'daysLeft': 12,
          'needsBack': false, 'needsNumber': false, 'renewal': null,
        },
        {
          'type': 'puc', 'name': 'PUC Certificate', 'expiry': _iso(_inDays(-3)), 'state': 'expired', 'daysLeft': -3,
          'needsBack': false, 'needsNumber': true,
          'renewal': {'status': 'rejected', 'expiryDate': _iso(_inDays(180)), 'uploadedAt': '2026-12-20T06:00:00.000Z', 'reason': 'Photo is blurry'},
        },
        {
          'type': 'permit', 'name': 'Permit', 'expiry': _iso(_inDays(40)), 'state': 'expiring', 'daysLeft': 40,
          'needsBack': false, 'needsNumber': true,
          'renewal': {'status': 'pending', 'expiryDate': _iso(_inDays(800)), 'uploadedAt': '2026-12-21T06:00:00.000Z', 'reason': ''},
        },
      ],
    };

/// The profile's registration documents (unchanged view).
Map<String, dynamic> _profile() => {
      'driver': {
        'name': 'Ravi', 'documents': [
          {'type': 'aadhaar', 'name': 'Aadhaar Card', 'number': 'XXXX1234', 'fileUrl': '', 'status': 'verified'},
          {'type': 'dl', 'name': 'Driving Licence', 'number': 'GJ01 2020 1234567', 'fileUrl': '', 'status': 'verified'},
        ],
      },
    };

var _uploads = 0;

/// The common replies: profile, renewals, document types, uploads.
http.Response? _base(http.Request r, {Map<String, dynamic>? renewals}) {
  final p = r.url.path;
  if (r.method == 'GET' && p.endsWith('/auth/driver/profile')) return _json(_profile());
  if (r.method == 'GET' && p.endsWith('/auth/driver/documents/renewals')) return _json(renewals ?? _renewals());
  if (r.method == 'GET' && p.endsWith('/document-types')) {
    return _json({
      'documents': [
        {'key': 'dl', 'name': 'Driving Licence', 'numberLabel': 'Licence Number', 'needsBack': true, 'needsExpiry': true,
          'frontLabel': 'Front of licence', 'backLabel': 'Back of licence'},
      ],
    });
  }
  if (r.method == 'POST' && p.endsWith('/upload')) {
    _uploads++;
    return _json({'url': '/api/files/17350000000$_uploads-abcdef01234$_uploads.jpg', 'private': true});
  }
  return null;
}

void main() {
  setUp(() {
    _calls.clear();
    _api = (r) => _base(r);
    _uploads = 0;
    L10n.debugSet('en');
    AppColors.dark = false;
    SharedPreferences.setMockInitialValues({'driver_token': 't'});
    PushOpen.reset();
    DocumentDetailPage.pickOverride =
        (_) async => XFile.fromData(Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]), name: 'doc.jpg', path: 'doc.jpg');
  });
  tearDown(() {
    L10n.debugSet('en');
    AppColors.dark = false;
    DocumentDetailPage.pickOverride = null;
  });

  group('rules', () {
    test('the list is read as the server sends it', () {
      final docs = RenewalDoc.listOf(_renewals());
      expect(docs.map((d) => d.type), ['dl', 'insurance', 'puc', 'permit']);
      expect(docs[0].expired, isTrue);
      expect(docs[0].needsBack, isTrue);
      expect(docs[1].needsNumber, isFalse);
      expect(docs[2].rejected, isTrue);
      expect(docs[3].pending, isTrue);
      expect(RenewalDoc.listOf({'docs': [{'type': '', 'name': 'x'}, 'junk']}), isEmpty);
      expect(RenewalDoc.listOf({'error': 'x'}), isEmpty);
    });

    test('a chip for where each stands', () {
      RenewalDoc doc(String state, int? days, [Map<String, dynamic>? renewal]) => RenewalDoc.fromJson(
          {'type': 't', 'name': 'T', 'state': state, 'daysLeft': days, 'renewal': renewal})!;
      expect(renewalChipText(doc('expired', -21)), 'Expired');
      expect(renewalChipText(doc('expiring', 12)), 'Expires in 12 days');
      expect(renewalChipText(doc('expiring', 1)), 'Expires tomorrow');
      expect(renewalChipText(doc('expiring', 0)), 'Expires today');
      expect(renewalChipText(doc('expired', -2, {'status': 'pending'})), 'Renewal under review');
      expect(renewalChipText(doc('expired', -2, {'status': 'rejected', 'reason': 'Photo is blurry'})),
          'Renewal not accepted: Photo is blurry');
      expect(renewalChipText(doc('expired', -2, {'status': 'rejected', 'reason': ''})), 'Renewal not accepted');
    });

    test('the new expiry: after today, and after the current expiry when that is later', () {
      final now = DateTime(2026, 12, 22, 18, 30);
      final expired = RenewalDoc.fromJson({'type': 'dl', 'name': 'DL', 'expiry': '2026-12-01', 'state': 'expired'})!;
      expect(expired.minNewExpiry(now), DateTime(2026, 12, 23));
      final expiring = RenewalDoc.fromJson({'type': 'ins', 'name': 'Ins', 'expiry': '2027-01-05', 'state': 'expiring'})!;
      expect(expiring.minNewExpiry(now), DateTime(2027, 1, 6));
      final unknown = RenewalDoc.fromJson({'type': 'x', 'name': 'X', 'expiry': null})!;
      expect(unknown.minNewExpiry(now), DateTime(2026, 12, 23));
    });

    test('refusals in the captain\'s words', () {
      expect(renewalError({'error': 'x', 'code': 'RENEWAL_NOT_ALLOWED', '_status': 409}),
          'This document does not need renewing now.');
      expect(renewalError({'error': 'x', 'code': 'BAD_EXPIRY', '_status': 400}),
          'Check the new expiry date: it must be after today and after the current expiry.');
      expect(renewalError({'error': 'x', 'code': 'BACK_REQUIRED', '_status': 400}), 'Please add a photo of the back side too.');
      expect(renewalError({'error': 'x', 'code': 'FRONT_REQUIRED', '_status': 400}), 'Please add a photo of the renewed document.');
      expect(renewalError({'error': 'Upload the front photo again', 'code': 'NOT_OWN_UPLOAD', '_status': 403}),
          'These photos could not be used. Please take them again and send.');
      expect(renewalError({'error': 'x', 'code': 'PRIVATE_UPLOAD_REQUIRED', '_status': 400}),
          'These photos could not be used. Please take them again and send.');
      expect(renewalError({'error': 'Forbidden', '_status': 403}), 'These photos could not be used. Please take them again and send.');
      expect(renewalError({'error': 'x', '_status': 429}), 'Too many tries. Please wait a while and try again.');
      expect(renewalError({'error': 'x', 'code': 'RATE_LIMITED', '_status': 429}), 'Too many tries. Please wait a while and try again.');
      expect(renewalError({'error': 'x', 'code': 'ACCOUNT_BLOCKED', '_status': 403}), 'Your account is blocked. Please contact support.');
      expect(renewalError({'_status': 500}), 'Could not send the renewal. Please try again.');
    });

    test('the expiry reminder and the renewal outcome push open Documents', () {
      expect(routeForPush({'type': 'doc_expiry', 'docType': 'dl', 'expiry': '2026-12-31'}), '/documents');
      expect(routeForPush({'type': 'doc_expiry', 'docType': 'dl', 'renewal': 'approved'}), '/documents');
      expect(pushTargetFor({'type': 'doc_expiry'}), const PushTarget('route', '/documents'));
      expect(DocumentsPage.route, '/documents');
      expect(routeForPush({'type': 'chat'}), isNull);
    });
  });

  group('Documents page', () {
    testWidgets('what to renew, with a chip each and Renew — and every document as before', (tester) async {
      _phone(tester);
      await _withApi(() async {
        await tester.pumpWidget(_app(const DocumentsPage()));
        await _pumpFor(tester, 400);
      });
      expect(find.text('Renew documents'), findsOneWidget);
      expect(find.text('All documents'), findsOneWidget);
      // Chips.
      expect(find.descendant(of: find.byKey(const ValueKey('renewal_chip_dl')), matching: find.text('Expired')), findsOneWidget);
      expect(find.text('Expires in 12 days'), findsOneWidget);
      expect(find.text('Renewal not accepted: Photo is blurry'), findsOneWidget);
      expect(find.text('Renewal under review'), findsOneWidget);
      expect(find.text('Expired on ${fmtDate(_inDays(-21))}'), findsOneWidget);
      expect(find.text('Expires on ${fmtDate(_inDays(12))}'), findsOneWidget);
      expect(find.text('New expiry ${fmtDate(_inDays(800))}'), findsOneWidget);
      // Renew everywhere except the one under review.
      expect(find.byKey(const ValueKey('renew_dl')), findsOneWidget);
      expect(find.byKey(const ValueKey('renew_insurance')), findsOneWidget);
      expect(find.byKey(const ValueKey('renew_puc')), findsOneWidget);
      expect(find.byKey(const ValueKey('renew_permit')), findsNothing, reason: 'hidden while under review');
      expect(find.descendant(of: find.byKey(const ValueKey('renew_puc')), matching: find.text('Send again')), findsOneWidget);
      // Every document as before; the expired licence is not "Verified".
      expect(find.text('Aadhaar Card'), findsOneWidget);
      expect(find.text('XXXX1234'), findsOneWidget);
      expect(find.text('GJ01 2020 1234567'), findsOneWidget);
      expect(find.text('Verified'), findsOneWidget, reason: 'Aadhaar only');
      final calls = _sent('GET', '/auth/driver/documents/renewals');
      expect(calls, hasLength(1));
      expect(calls.single.headers['Authorization'] ?? calls.single.headers['authorization'], 'Bearer t');
      await _teardown(tester);
    });

    testWidgets('nothing to renew: the page is as it was', (tester) async {
      _phone(tester);
      _api = (r) => _base(r, renewals: {'docs': []});
      await _withApi(() async {
        await tester.pumpWidget(_app(const DocumentsPage()));
        await _pumpFor(tester, 400);
      });
      expect(find.text('Renew documents'), findsNothing);
      expect(find.text('All documents'), findsNothing);
      expect(find.text('Aadhaar Card'), findsOneWidget);
      expect(find.text('Verified'), findsNWidgets(2));
      await _teardown(tester);
    });

    testWidgets('the renewals cannot be read: the documents still show', (tester) async {
      _phone(tester);
      _api = (r) => r.url.path.endsWith('/renewals') ? _json({'error': 'Server error'}, 500) : _base(r);
      await _withApi(() async {
        await tester.pumpWidget(_app(const DocumentsPage()));
        await _pumpFor(tester, 400);
      });
      expect(find.text('Renew documents'), findsNothing);
      expect(find.text('Driving Licence'), findsOneWidget);
      await _teardown(tester);
    });

    testWidgets('renew the licence: photos, number, a future date → POST → sent → under review', (tester) async {
      _phone(tester);
      var status = 'none';
      _api = (r) {
        if (r.method == 'POST' && r.url.path.endsWith('/auth/driver/documents/renewals')) {
          status = 'pending';
          final b = jsonDecode(r.body) as Map<String, dynamic>;
          return _json({'success': true, 'renewal': {'status': 'pending', 'expiryDate': b['expiryDate'], 'uploadedAt': '2026-12-22T07:00:00.000Z'}});
        }
        return _base(r, renewals: _renewals(dlStatus: status));
      };
      await _withApi(() async {
        await tester.pumpWidget(_app(const DocumentsPage()));
        await _pumpFor(tester, 400);
        await tester.tap(find.byKey(const ValueKey('renew_dl')));
        await _pumpFor(tester, 800);
        expect(find.byType(RenewDocumentPage), findsOneWidget);
        // The admin's labels for this document.
        expect(find.text('Licence Number *', findRichText: true), findsOneWidget);
        expect(find.text('Back of licence *', findRichText: true), findsOneWidget);
        expect(find.text('Send for review'), findsOneWidget);

        // Front only, then Send: the back is asked for (needsBack).
        await tester.enterText(find.byType(TextField).first, 'GJ01 2026 7654321');
        await tester.ensureVisible(find.text('Tap to upload').first);
        await tester.tap(find.text('Tap to upload').first);
        await _pumpFor(tester, 400);
        await tester.tap(find.byKey(const ValueKey('photo_source_camera')));
        await _pumpFor(tester, 600);
        await tester.tap(find.text('Select expiry date (dd-mm-yyyy)'));
        await _pumpFor(tester, 500);
        // Only dates the server takes: from tomorrow on.
        final picker = tester.widget<DatePickerDialog>(find.byType(DatePickerDialog));
        expect(picker.firstDate, _inDays(1));
        expect(picker.initialDate, _inDays(1));
        await tester.tap(find.text('OK'));
        await _pumpFor(tester, 500);
        await tester.tap(find.text('Send for review'));
        await _pumpFor(tester, 400);
        expect(find.text('Please upload the photo: Back of licence'), findsOneWidget);
        expect(_sent('POST', '/auth/driver/documents/renewals'), isEmpty);
        // The message sits over the button: gone before the next tap.
        tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
        await _pumpFor(tester, 300);

        await tester.ensureVisible(find.text('Tap to upload').first);
        await tester.tap(find.text('Tap to upload').first);
        await _pumpFor(tester, 400);
        await tester.tap(find.byKey(const ValueKey('photo_source_camera')));
        await _pumpFor(tester, 600);
        await tester.tap(find.text('Send for review'));
        await _pumpFor(tester, 600);
      });
      // The registration KYC upload: private, purpose kyc.
      final ups = _sent('POST', '/upload');
      expect(ups, hasLength(2));
      expect(ups.first.url.queryParameters, {'private': '1', 'purpose': 'kyc'});
      final posts = _sent('POST', '/auth/driver/documents/renewals');
      expect(posts, hasLength(1));
      expect(jsonDecode(posts.single.body), {
        'type': 'dl',
        'frontUrl': endsWith('/api/files/173500000001-abcdef012341.jpg'),
        'backUrl': endsWith('/api/files/173500000002-abcdef012342.jpg'),
        'number': 'GJ01 2026 7654321',
        'expiryDate': _iso(_inDays(1)),
      });
      expect(posts.single.headers['Authorization'] ?? posts.single.headers['authorization'], 'Bearer t');
      expect(find.byKey(const ValueKey('renewal_sent')), findsOneWidget);
      expect(find.text('Sent for review. You can go online once Gora approves it.'), findsOneWidget);

      await _withApi(() async {
        await tester.tap(find.byKey(const ValueKey('renewal_done')));
        await _pumpFor(tester, 800);
      });
      expect(find.byType(DocumentsPage), findsOneWidget);
      expect(_sent('GET', '/auth/driver/documents/renewals'), hasLength(2), reason: 'read again on the way back');
      expect(find.descendant(of: find.byKey(const ValueKey('renewal_chip_dl')), matching: find.text('Renewal under review')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('renew_dl')), findsNothing, reason: 'under review: no Renew');
      await _teardown(tester);
    });

    testWidgets('photo only, no number: the body has neither back nor number', (tester) async {
      _phone(tester);
      _api = (r) => r.method == 'POST' && r.url.path.endsWith('/documents/renewals')
          ? _json({'success': true, 'renewal': {'status': 'pending'}})
          : _base(r);
      await _withApi(() async {
        await tester.pumpWidget(_app(RenewDocumentPage(doc: RenewalDoc.listOf(_renewals())[1])));
        await _pumpFor(tester, 400);
        expect(find.byType(TextField), findsNothing, reason: 'needsNumber false');
        expect(find.text('Front side *', findRichText: true), findsOneWidget);
        expect(find.textContaining('Back side', findRichText: true), findsNothing, reason: 'needsBack false');
        expect(find.text('Tap to upload'), findsOneWidget);
        await tester.ensureVisible(find.text('Tap to upload'));
        await tester.tap(find.text('Tap to upload'));
        await _pumpFor(tester, 400);
        await tester.tap(find.byKey(const ValueKey('photo_source_camera')));
        await _pumpFor(tester, 600);
        await tester.tap(find.text('Select expiry date (dd-mm-yyyy)'));
        await _pumpFor(tester, 500);
        // Expires in 12 days: the new one must be after that.
        expect(tester.widget<DatePickerDialog>(find.byType(DatePickerDialog)).firstDate, _inDays(13));
        await tester.tap(find.text('OK'));
        await _pumpFor(tester, 500);
        await tester.tap(find.text('Send for review'));
        await _pumpFor(tester, 600);
      });
      final b = jsonDecode(_sent('POST', '/documents/renewals').single.body) as Map<String, dynamic>;
      expect(b.keys.toSet(), {'type', 'frontUrl', 'expiryDate'});
      expect(b['type'], 'insurance');
      expect(b['expiryDate'], _iso(_inDays(13)));
      await _teardown(tester);
    });

    testWidgets('a refusal is said in the captain\'s words and the form stays', (tester) async {
      _phone(tester);
      _api = (r) => r.method == 'POST' && r.url.path.endsWith('/documents/renewals')
          ? _json({'error': 'Enter the new expiry date …', 'code': 'BAD_EXPIRY'}, 400)
          : _base(r);
      await _withApi(() async {
        await tester.pumpWidget(_app(RenewDocumentPage(doc: RenewalDoc.listOf(_renewals())[1])));
        await _pumpFor(tester, 400);
        await tester.ensureVisible(find.text('Tap to upload'));
        await tester.tap(find.text('Tap to upload'));
        await _pumpFor(tester, 400);
        await tester.tap(find.byKey(const ValueKey('photo_source_camera')));
        await _pumpFor(tester, 600);
        await tester.tap(find.text('Select expiry date (dd-mm-yyyy)'));
        await _pumpFor(tester, 500);
        await tester.tap(find.text('OK'));
        await _pumpFor(tester, 500);
        await tester.tap(find.text('Send for review'));
        await _pumpFor(tester, 600);
      });
      expect(find.byKey(const ValueKey('doc_submit_error')), findsOneWidget);
      expect(find.text('Check the new expiry date: it must be after today and after the current expiry.'), findsOneWidget);
      expect(find.byKey(const ValueKey('renewal_sent')), findsNothing);
      expect(find.text('Send for review'), findsOneWidget);
      await _teardown(tester);
    });
  });

  group('the form refuses a past expiry', () {
    testWidgets('a date before the earliest allowed is refused before anything is sent', (tester) async {
      _phone(tester);
      var sent = 0;
      await tester.pumpWidget(_app(DocumentDetailPage(
        spec: RenewalDoc.listOf(_renewals())[1].spec(),
        initial: DocData(expiry: fmtDate(_inDays(-1)), frontUrl: 'https://goracabs.com/api/files/1-aaaaaaaaaaaa.jpg'),
        showSteps: false,
        minExpiry: _inDays(1),
        saveLabel: 'Send for review',
        onSubmit: (_) async { sent++; return null; },
      )));
      await _pumpFor(tester, 400);
      await tester.tap(find.text('Send for review'));
      await _pumpFor(tester, 400);
      expect(find.text('The new expiry date must be after ${fmtDate(_today())}.'), findsOneWidget);
      expect(sent, 0);
      await _teardown(tester);
    });

    // Registration has no renewal limit; since review 2026-12-22 (item 21)
    // it refuses an expiry of today or earlier — any later date saves.
    for (final (days, saved) in [(-400, false), (0, false), (400, true)]) {
      testWidgets('registration: no renewal limit; expiry in $days days ${saved ? 'saves' : 'is refused'}', (tester) async {
        _phone(tester);
        DocData? got;
        Widget form(BuildContext _) => DocumentDetailPage(
              spec: const DocSpec(key: 'insurance', name: 'Insurance', numberLabel: 'Policy', needsExpiry: true, needsNumber: false),
              initial: DocData(expiry: fmtDate(_inDays(days)), frontUrl: 'https://goracabs.com/api/files/1-aaaaaaaaaaaa.jpg'),
            );
        await tester.pumpWidget(_app(Builder(builder: (c) => Scaffold(body: TextButton(
          onPressed: () async {
            got = await Navigator.push<DocData>(c, MaterialPageRoute(builder: form));
          },
          child: const Text('open'),
        )))));
        await tester.tap(find.text('open'));
        await _pumpFor(tester, 600);
        expect(find.text('Save'), findsOneWidget);
        await tester.tap(find.text('Save'));
        await _pumpFor(tester, 600);
        if (saved) {
          expect(got?.expiry, fmtDate(_inDays(days)));
        } else {
          expect(got, isNull);
          expect(find.text(expiryTooEarlyText), findsOneWidget);
        }
        await _teardown(tester);
      });
    }
  });

  testWidgets('"Update documents" on the expired-documents dialog opens Documents', (tester) async {
    _phone(tester);
    await _withApi(() async {
      await tester.pumpWidget(_app(Builder(builder: (c) => Scaffold(body: TextButton(
        onPressed: () => showDocsExpiredDialog(c, [ExpiredDoc(type: 'dl', name: 'Driving Licence', expiry: _inDays(-21))]),
        child: const Text('go'),
      )))));
      await tester.tap(find.text('go'));
      await _pumpFor(tester, 500);
      await tester.tap(find.byKey(const ValueKey('docs_expired_open')));
      await _pumpFor(tester, 800);
    });
    expect(find.byType(DocumentsPage), findsOneWidget);
    expect(find.byKey(const ValueKey('renew_dl')), findsOneWidget);
    await _teardown(tester);
  });

  testWidgets('the renewal outcome in Notifications (source doc_expiry) opens Documents; a broadcast does not', (tester) async {
    _phone(tester);
    _api = (r) {
      if (r.method == 'GET' && r.url.path.endsWith('/auth/driver/notifications')) {
        return _json({'notifications': [
          {'id': 'n1', 'title': 'Driving Licence renewal approved', 'body': 'Your new expiry is saved.',
           'type': 'personal', 'source': 'doc_expiry', 'sentAt': DateTime.now().toIso8601String()},
          {'id': 'n2', 'title': 'Welcome', 'body': 'Hello', 'type': 'broadcast'},
        ]});
      }
      return _base(r);
    };
    await _withApi(() async {
      await tester.pumpWidget(_app(const NotificationPage()));
      await _pumpFor(tester, 300);
      expect(find.byKey(const ValueKey('notif_docs_n2')), findsNothing, reason: 'only the document row is a link');
      await tester.tap(find.byKey(const ValueKey('notif_docs_n1')));
      await _pumpFor(tester, 800);
    });
    expect(find.byType(DocumentsPage), findsOneWidget);
    expect(find.byKey(const ValueKey('renew_dl')), findsOneWidget);
    await _teardown(tester);
  });

  group('Hindi, 320 px, dark', () {
    const lines = [
      'Renew documents', 'All documents', 'Renew', 'Send again', 'Renewal under review', 'Renewal not accepted',
      'Renewal not accepted: {reason}', 'Expires today', 'Expires tomorrow', 'Expires in {n} days', 'Expires on {date}',
      'Expired', 'Expired on {date}', 'Renew soon', 'New expiry {date}', 'Send for review',
      'Add clear photos of the renewed document and its new expiry date. Gora checks it before it counts.',
      'The new expiry date must be after {date}.', 'Renewal sent', 'Sent for review. You can go online once Gora approves it.',
      'This document does not need renewing now.',
      'Check the new expiry date: it must be after today and after the current expiry.',
      'Please add a photo of the back side too.', 'Please add a photo of the renewed document.',
      'These photos could not be used. Please take them again and send.',
      'Too many tries. Please wait a while and try again.', 'Could not send the renewal. Please try again.',
    ];

    test('every new line has Hindi with its placeholders, and none says "trip"', () {
      for (final l in lines) {
        final hi = hiStrings[l];
        expect(hi, isNotNull, reason: l);
        expect(hi!.contains('ट्रिप') || hi.contains('यात्रा'), isFalse, reason: l);
        expect(RegExp(r'\btrips?\b', caseSensitive: false).hasMatch(l), isFalse, reason: l);
        final a = RegExp(r'\{\w+\}').allMatches(l).map((m) => m[0]).toList()..sort();
        final b = RegExp(r'\{\w+\}').allMatches(hi).map((m) => m[0]).toList()..sort();
        expect(b, a, reason: l);
      }
    });

    for (final dark in [false, true]) {
      testWidgets('the renewal cards fit 320 px in Hindi (${dark ? 'dark' : 'light'})', (tester) async {
        L10n.debugSet('hi');
        AppColors.dark = dark;
        _phone(tester, const Size(320, 1800));
        await _withApi(() async {
          await tester.pumpWidget(_app(const DocumentsPage(), dark: dark));
          await _pumpFor(tester, 400);
        });
        expect(tester.takeException(), isNull);
        expect(find.text('डॉक्यूमेंट रिन्यू करें'), findsOneWidget);
        expect(find.text('रिन्यूअल मंज़ूर नहीं हुआ: Photo is blurry'), findsOneWidget);
        expect(find.text('12 दिन में एक्सपायर होगा'), findsOneWidget);
        await _teardown(tester);
      });
    }
  });
}
