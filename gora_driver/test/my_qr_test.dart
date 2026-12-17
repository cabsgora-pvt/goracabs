import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gora_driver/core/theme/app_theme.dart';
import 'package:gora_driver/features/account/pages/misc_pages.dart';
import 'package:gora_driver/features/ride/pages/collect_fare_page.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/providers/driver_provider.dart';

// Account → "My QR — collect fare" (Dec 2026): the QR is made from the
// driver's UPI ID (no amount: the rider types the fare), so no photo is
// needed; without a UPI ID the page asks for one, an uploaded photo is the
// fallback. Money goes straight to the driver's UPI — no Gora money flow.

http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json'});

Widget _app(DriverProvider dp) => ChangeNotifierProvider<DriverProvider>.value(
      value: dp,
      child: MaterialApp(theme: AppTheme.light, home: const QrCodePage()),
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    L10n.debugSet('en');
  });

  test('the open pay-me link: UPI ID and name, no amount', () {
    expect(upiOpenPayUri('ravi@okaxis', 'Ravi K'), 'upi://pay?pa=ravi%40okaxis&pn=Ravi%20K&cu=INR');
    expect(upiOpenPayUri('ravi@okaxis', 'Ravi K'), isNot(contains('am=')));
  });

  testWidgets('with a UPI ID: the QR is that UPI pay-me link, the ID under it, "Change UPI ID"', (tester) async {
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/auth/driver/profile')) {
        return _json({'driver': {'_id': 'd1', 'name': 'Ravi K', 'upiId': 'ravi@okaxis'}});
      }
      return _json({});
    });
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(DriverProvider()..setData({'_id': 'd1'})));
      await tester.pump(const Duration(milliseconds: 300));
    }, () => client);
    final qr = tester.widget<QrImageView>(find.byKey(const ValueKey('my_upi_qr')));
    expect(qr, isNotNull);
    expect(find.text('ravi@okaxis'), findsOneWidget);
    expect(find.text('Change UPI ID'), findsOneWidget);
    expect(find.byKey(const ValueKey('my_qr_upload')), findsNothing, reason: 'no photo needed with a UPI ID');
  });

  testWidgets('no UPI ID: asks for one, offers a photo as the fallback, shows no QR', (tester) async {
    final client = MockClient((req) async {
      if (req.url.path.endsWith('/auth/driver/profile')) return _json({'driver': {'_id': 'd1', 'name': 'Ravi K'}});
      return _json({});
    });
    await http.runWithClient(() async {
      await tester.pumpWidget(_app(DriverProvider()..setData({'_id': 'd1'})));
      await tester.pump(const Duration(milliseconds: 300));
    }, () => client);
    expect(find.byType(QrImageView), findsNothing);
    expect(find.byKey(const ValueKey('my_qr_missing')), findsOneWidget);
    expect(find.text('Set UPI ID'), findsOneWidget);
    expect(find.byKey(const ValueKey('my_qr_upload')), findsOneWidget);
  });
}
