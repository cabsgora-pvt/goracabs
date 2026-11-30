import 'package:flutter/foundation.dart';
import '../../../l10n/l10n.dart';

/// Why the request feed is empty when the server says it is empty on purpose.
///
/// /rides/driver/pending answers {rides: [], notApproved | offline | hold |
/// busy | walletBlocked: true} when this driver cannot get requests right now.
/// The home screen showed nothing at all, so an online driver with a blocked
/// wallet waited for trips that could never come.
class FeedBlock {
  final String kind;
  final String title;
  final String message;
  const FeedBlock(this.kind, this.title, this.message);

  @override
  bool operator ==(Object other) =>
      other is FeedBlock && other.kind == kind && other.title == title && other.message == message;
  @override
  int get hashCode => Object.hash(kind, title, message);
}

FeedBlock? feedBlockFrom(Map<String, dynamic> res) {
  if (res['notApproved'] == true) {
    return FeedBlock('notApproved', 'Account not approved yet'.tr,
        'You will get ride requests once your account is approved.'.tr);
  }
  if (res['hold'] == true) {
    return FeedBlock('hold', 'Account on hold'.tr,
        'No ride requests while your account is on hold. Please contact support.'.tr);
  }
  if (res['walletBlocked'] == true) {
    final reason = (res['reason'] ?? '').toString();
    return FeedBlock('walletBlocked', 'Wallet balance too low'.tr,
        reason.isNotEmpty ? reason : 'Recharge your wallet to receive ride requests.'.tr);
  }
  if (res['offline'] == true) {
    return FeedBlock('offline', 'You are offline on the server'.tr,
        'Reconnecting… If this stays, go offline and online again.'.tr);
  }
  if (res['busy'] == true) {
    return FeedBlock('busy', 'You have a ride'.tr,
        'New requests come once your current or upcoming ride is done.'.tr);
  }
  final until = offerCooldownUntilOf(res);
  if (until != null) {
    return FeedBlock('cooldown', 'Requests paused'.tr,
        '{why}. Open requests are still shown.'.trf({'why': cooldownText(until)}));
  }
  return null;
}

/// offerCooldownUntil in a feed / reject reply, while it is still ahead.
/// Too many rejections in a short time pause the offers made to this driver
/// (lib/dispatch REJECT_COOLDOWN); the open pool stays visible.
DateTime? offerCooldownUntilOf(Map<String, dynamic> res, {DateTime? now}) {
  final t = DateTime.tryParse((res['offerCooldownUntil'] ?? '').toString())?.toLocal();
  if (t == null || !t.isAfter(now ?? DateTime.now())) return null;
  return t;
}

String _hhmm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// "Too many rejections — new requests paused until 18:40".
String cooldownText(DateTime until) =>
    'Too many rejections — new requests paused until {time}'.trf({'time': _hhmm(until.toLocal())});

/// The latest reason the feed is blocked, for the home banner. Cleared when
/// the feed answers normally or the driver goes offline.
final feedBlock = ValueNotifier<FeedBlock?>(null);
