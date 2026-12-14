import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gora_driver/features/account/pages/legal_pages.dart';
import 'package:gora_driver/l10n/l10n.dart';
import 'package:gora_driver/services/app_links.dart';

// 1.6.8: Privacy / Terms are the published pages on the website (C1 `links`);
// the app keeps no older copy of the text. The old '/privacy' and '/terms'
// routes show a short page with the link.
void main() {
  late Future<bool> Function(Uri) realLaunch;
  final opened = <Uri>[];
  setUp(() {
    opened.clear();
    AppLinks.resetForTest();
    realLaunch = AppLinks.launch;
    AppLinks.launch = (u) async {
      opened.add(u);
      return true;
    };
  });
  tearDown(() {
    AppLinks.launch = realLaunch;
    AppLinks.resetForTest();
    L10n.debugSet('en');
  });

  test('the web links are the public pages on the live site', () {
    expect(legalWebUrl('/privacy'), 'https://goracabs.com/privacy');
    expect(legalWebUrl('/terms'), 'https://goracabs.com/terms');
    expect(AppLinks.current.privacyUrl, legalWebUrl('/privacy'));
    expect(AppLinks.current.termsUrl, legalWebUrl('/terms'));
  });

  for (final (page, title, hiTitle, url) in [
    (const PrivacyPolicyPage(), 'Privacy Policy', 'प्राइवेसी पॉलिसी', 'https://goracabs.com/privacy'),
    (const TermsPage(), 'Terms of Service', 'सेवा की शर्तें', 'https://goracabs.com/terms'),
  ]) {
    testWidgets('${page.runtimeType}: a link to the published page, no stale in-app copy', (tester) async {
      L10n.debugSet('en');
      await tester.pumpWidget(MaterialApp(home: page));
      expect(find.text('The latest version is published on our website.'), findsOneWidget);
      expect(find.text(url), findsOneWidget);
      expect(find.text('Open $title'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('legal_read_online')));
      await tester.pump();
      expect(opened, [Uri.parse(url)]);

      L10n.debugSet('hi');
      await tester.pumpWidget(MaterialApp(home: page, key: const ValueKey('hi')));
      expect(find.text('$hiTitle खोलें'), findsOneWidget);
      expect(find.text('इसका नया संस्करण हमारी वेबसाइट पर है।'), findsOneWidget);
    });
  }

  testWidgets('the link app-config sends (C1 links) is the one opened', (tester) async {
    AppLinks.remember({'config': {'links': {'privacyUrl': 'https://goracabs.com/legal/privacy-2026'}}});
    await tester.pumpWidget(const MaterialApp(home: PrivacyPolicyPage()));
    await tester.tap(find.byKey(const ValueKey('legal_read_online')));
    await tester.pump();
    expect(opened, [Uri.parse('https://goracabs.com/legal/privacy-2026')]);
  });

  testWidgets('a link that cannot open says so', (tester) async {
    AppLinks.launch = (u) async => false;
    await tester.pumpWidget(const MaterialApp(home: TermsPage()));
    await tester.tap(find.byKey(const ValueKey('legal_read_online')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('link_open_failed')), findsOneWidget);
    expect(find.text('Could not open https://goracabs.com/terms'), findsOneWidget);
  });
}
