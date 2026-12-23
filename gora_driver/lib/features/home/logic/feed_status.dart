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
    return FeedBlock('walletBlocked', 'Wallet balance too low'.tr, walletBlockedText(res));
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

num? _num(Object? v) => v is num ? v : num.tryParse('${v ?? ''}'.replaceAll(',', '').trim());

String _rupees(num v) => v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(2);

/// The balance in the server's own sentence: "Low wallet balance (₹-650).
/// Please recharge to receive ride requests." (goraadmin
/// rides/driver/pending). Null when the text is not that sentence.
num? _balanceInReason(String reason) {
  final m = RegExp(r'^Low wallet balance \(₹\s*(-?[\d,]+(?:\.\d+)?)\)').firstMatch(reason.trim());
  return m == null ? null : _num(m.group(1));
}

/// an3-1223 item 7: the low-wallet line, written on the phone in the
/// captain's language. The feed's `reason` is English; shown as the server
/// wrote it only when no balance can be read from the reply.
///
/// The balance is the feed's walletBalance when it sends one, else the
/// figure in its own English sentence; the limit (requests stop below
/// −₹limit) is its maxNegativeWallet, when it sends one.
String walletBlockedText(Map<String, dynamic> res) {
  final reason = (res['reason'] ?? '').toString().trim();
  final balance = _num(res['walletBalance']) ?? _balanceInReason(reason);
  final limit = _num(res['maxNegativeWallet']);
  if (balance != null && limit != null) {
    return 'Low wallet balance (₹{balance}). Ride requests stop below ₹-{limit}. Recharge your wallet to receive ride requests.'
        .trf({'balance': _rupees(balance), 'limit': _rupees(limit.abs())});
  }
  if (balance != null) {
    return 'Low wallet balance (₹{balance}). Recharge your wallet to receive ride requests.'
        .trf({'balance': _rupees(balance)});
  }
  return reason.isNotEmpty ? reason : 'Recharge your wallet to receive ride requests.'.tr;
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
