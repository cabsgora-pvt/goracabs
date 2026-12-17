import 'package:flutter_test/flutter_test.dart';

import 'package:customer_app/l10n/l10n.dart';
import 'package:customer_app/screens/legal_screens.dart';

// Home menu "Share & Invite" (Dec 2026): the rider's referral invite when the
// admin has Refer & Earn on and the rider has a code, else the app link.
void main() {
  setUp(() => L10n.debugSet('en'));
  const cfg = {
    'referral': {'enabled': true, 'rewardAmount': 50},
    'links': {'website': 'https://goracabs.com'},
  };

  test('Refer & Earn on with a code: the code and the reward', () {
    final t = inviteText(cfg, {'code': 'YASH50', 'rewardAmount': 75});
    expect(t, contains('YASH50'));
    expect(t, contains('₹75'), reason: "the rider's own reward wins over the config's");
  });

  test("no own reward: the config's", () {
    expect(inviteText(cfg, {'code': 'YASH50'}), contains('₹50'));
  });

  test('Refer & Earn off, no code, or switched off for the rider: the plain app link', () {
    final plain = shareAppText(cfg);
    expect(inviteText({'referral': {'enabled': false}}, {'code': 'YASH50'}), shareAppText({'referral': {'enabled': false}}));
    expect(inviteText(cfg, null), plain);
    expect(inviteText(cfg, {'code': ''}), plain);
    expect(inviteText(cfg, {'code': 'YASH50', 'enabled': false}), plain);
    expect(plain, isNot(contains('YASH50')));
  });
}
