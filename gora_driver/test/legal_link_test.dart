import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gora_driver/features/account/pages/legal_pages.dart';
import 'package:gora_driver/l10n/l10n.dart';

// Privacy / Terms keep their in-app text and link to the full public pages on
// the website (goraadmin app/privacy, app/terms).
void main() {
  tearDown(() => L10n.debugSet('en'));

  test('the web links are the public pages on the live site', () {
    expect(legalWebUrl('/privacy'), 'https://goracabs.com/privacy');
    expect(legalWebUrl('/terms'), 'https://goracabs.com/terms');
  });

  for (final page in [const PrivacyPolicyPage(), const TermsPage()]) {
    testWidgets('${page.runtimeType}: "Read the full version online" link', (tester) async {
      L10n.debugSet('en');
      await tester.pumpWidget(MaterialApp(home: page));
      await tester.scrollUntilVisible(find.byKey(const ValueKey('legal_read_online')), 200);
      expect(find.text('Read the full version online'), findsOneWidget);
      L10n.debugSet('hi');
      await tester.pumpWidget(MaterialApp(home: page, key: const ValueKey('hi')));
      await tester.scrollUntilVisible(find.byKey(const ValueKey('legal_read_online')), 200);
      expect(find.text('पूरा संस्करण ऑनलाइन पढ़ें'), findsOneWidget);
    });
  }
}
