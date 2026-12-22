import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import '../screens/active_ride_screen.dart';
import '../l10n/l10n.dart';
import '../services/api_service.dart';
import '../widgets/account_hold.dart';
import '../widgets/booking_for.dart' show passengerErrorMessage;

/// Books one ride: sends the booking with [clientRequestId] and returns the
/// server's answer. With [freshQuote] it first asks /fare/estimate again for
/// the same trip — the "Try again" after no driver was found, by which time
/// the original quote may have expired.
typedef RideBooker = Future<Map<String, dynamic>> Function(String clientRequestId, bool freshQuote);

/// The most a rider may tip at booking (the server refuses more: invalidTip).
const int kMaxTip = 500;

/// A random id for one booking attempt (RFC 4122 v4 layout). The server
/// returns the ride it already made for an id it has seen, so a retry after a
/// timeout can never book twice.
String newClientRequestId() {
  final r = Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  String h(int i) => b[i].toRadixString(16).padLeft(2, '0');
  final s = List.generate(16, h).join();
  return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}-${s.substring(16, 20)}-${s.substring(20)}';
}

/// How old a signed fare quote may be when a payment is taken or a booking is
/// sent with it. /rides/book refuses a quote older than 20 minutes (goraadmin
/// lib/quote.ts TTL_MS): one older than this is fetched again first, which
/// leaves room for a slow checkout or connection before the server's limit.
const Duration kQuoteMaxAge = Duration(minutes: 15);

/// The clock quotes are timed on. Only tests replace it.
@visibleForTesting
DateTime Function() quoteClock = DateTime.now;

/// Now, on [quoteClock]: when a quote is asked for.
DateTime quoteNow() => quoteClock();

/// True when a quote asked for at [askedAt] must be fetched again before it is
/// paid or booked with: never asked, [kQuoteMaxAge] or older, or the phone's
/// clock went back since.
bool quoteIsStale(DateTime? askedAt) {
  if (askedAt == null) return true;
  final age = quoteNow().difference(askedAt);
  return age.isNegative || age >= kQuoteMaxAge;
}

/// True when /rides/book refused the booking because its quote had expired
/// ("Fare quote rejected: Quote expired. Please refresh and try again.") and
/// no money was handed back with the refusal: asking /fare/estimate again
/// and booking with the new quote is what the rider wanted.
bool isQuoteExpiredAnswer(Map<String, dynamic> res) {
  if (res['ride'] is Map) return false;
  final refunded = res['refunded'];
  if (refunded is num && refunded > 0) return false;
  final error = '${res['error'] ?? ''}'.toLowerCase();
  return error.contains('quote') && error.contains('expired');
}

/// Runs [task] under the same spinner a booking shows (the rider cannot
/// dismiss it), for the quote asked again before a payment.
Future<T> underBookingSpinner<T>(BuildContext context, Future<T> Function() task) async {
  final nav = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const PopScope(canPop: false, child: Center(child: CircularProgressIndicator())),
  );
  nav.push(route);
  try {
    return await task();
  } finally {
    if (route.isActive) nav.removeRoute(route);
  }
}

/// A fresh signed quote for [vehicleType], from /fare/estimate called with
/// [estimate] (the same inputs the trip is booked with). Returns the vehicle's
/// entry ({fare, quoteToken, ...}), or null when it is no longer offered.
Future<Map<String, dynamic>?> freshQuoteFor(Map<String, dynamic> estimate, String? vehicleType) async {
  try {
    final res = await ApiService.fareEstimate(estimate);
    final list = res['vehicles'];
    if (list is! List) return null;
    for (final v in list) {
      if (v is Map && v['name'] == vehicleType) return Map<String, dynamic>.from(v);
    }
  } catch (_) {}
  return null;
}

/// The stops a quote was asked with, as one comparable string ("" for none):
/// each stop's point to ~1 m, in order. A booking whose stops give another key
/// than its quote's is quoted again first.
String stopsQuoteKey(List<Map<String, dynamic>> stops) => [
      for (final s in stops)
        if (s['lat'] is num && s['lng'] is num)
          '${(s['lat'] as num).toStringAsFixed(5)},${(s['lng'] as num).toStringAsFixed(5)}',
    ].join(';');

/// The answer a [RideBooker] gives, INSTEAD of booking, when the fresh quote
/// for the trip is not the price the rider was shown: nothing has been booked.
/// [bookAndTrack] then asks "₹[from] → ₹[to], continue?"; on Continue it calls
/// the booker again, which books at the new price (it is the one shown now).
const String kFareChangedCode = 'FARE_CHANGED';

Map<String, dynamic> fareChangedAnswer({required Object? from, required num to}) => {
      'code': kFareChangedCode,
      'oldFare': from is String ? num.tryParse(from.replaceAll('₹', '').trim()) : from,
      'newFare': to,
    };

/// Asks whether to book at the new fare: true for Continue.
Future<bool> confirmFareChange(BuildContext context, {Object? from, required Object? to}) async {
  final before = _rupees(from);
  final after = _rupees(to) ?? '';
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dctx) => AlertDialog(
      key: const ValueKey('fare-changed-dialog'),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text('Fare updated'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
          before != null ? '$before → $after' : after,
          key: const ValueKey('fare-changed-amounts'),
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 8),
        Text('The fare for this trip has changed. Book at the new fare?'.tr),
      ]),
      actions: [
        TextButton(
          key: const ValueKey('fare-changed-cancel'),
          onPressed: () => Navigator.pop(dctx, false),
          child: Text('Cancel'.tr),
        ),
        ElevatedButton(
          key: const ValueKey('fare-changed-continue'),
          onPressed: () => Navigator.pop(dctx, true),
          child: Text('Continue'.tr),
        ),
      ],
    ),
  );
  return ok == true;
}

/// Books a ride once, then hands it to the live ride screen.
///
/// Rental, hire, parcel and outstation each booked from INSIDE the builder of
/// their "finding a driver" sheet. A builder is not a one-time callback: it runs
/// again whenever the sheet rebuilds — the phone rotates, the keyboard or theme
/// changes — and every run booked another ride
/// (test/book_in_builder_repro_test.dart). Each screen then tracked the ride in
/// its own bottom sheets, re-implementing what the live ride screen already does
/// and drifting from it. Taxi did the same, and charged the ride itself.
///
/// Here the booking runs once, from a button press, and the ride is then tracked
/// — and paid — on [ActiveRideScreen], the same screen a rider returns to from
/// home, so a ride looks and behaves the same whether it was just booked or
/// reopened.
///
/// The booking carries one `clientRequestId` per attempt. When the request
/// times out or the connection drops, the rider is offered a retry with the
/// SAME id: if the first request did reach the server, the retry gets that ride
/// back (`duplicate: true`) instead of booking a second one.
///
/// When the server already has a live ride for this rider (409 activeRide),
/// that ride is opened instead of an error.
///
/// The booking screen is replaced rather than stacked under the ride: backing
/// out of a live ride goes home, not to a form for booking it again.
///
/// [rebook] (default: [book]) is kept by the ride screen for "Try again" when
/// no driver is found; pass [canRebook] false for a trip that was paid before
/// booking, which must not be re-booked without a new payment.
///
/// [clientRequestId]: the id to book with, for a booking that must find the
/// ride an earlier attempt may have made (an outstation trip paid before an
/// attempt that got no answer). A new one by default.
///
/// When the rider still owes for an earlier online ride (409 UNPAID_RIDE), a
/// dialog says how much, with "Pay now" opening that ride's payment panel.
///
/// Returns the new ride's id, or null when booking failed; the rider has been
/// told why, and is still on the booking screen to retry.
Future<String?> bookAndTrack(
  BuildContext context, {
  required RideBooker book,
  bool freshQuote = false,
  bool canRebook = true,
  String? clientRequestId,
  String Function(String error)? failureMessage,
  void Function(Map<String, dynamic> response)? onBooked,
  void Function(Map<String, dynamic> response)? onFailed,
}) async {
  final navigator = Navigator.of(context);
  final dialogs = Navigator.of(context, rootNavigator: true);
  final messenger = ScaffoldMessenger.of(context);
  final requestId = (clientRequestId ?? '').isNotEmpty ? clientRequestId! : newClientRequestId();
  var fresh = freshQuote;

  Map<String, dynamic> res;
  while (true) {
    // Blocks a second tap while the request is out, and gives the rider
    // something to look at on a slow network.
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: Center(child: CircularProgressIndicator()),
      ),
    );
    var unreachable = false;
    try {
      res = await book(requestId, fresh);
    } catch (_) {
      // post() throws, rather than returning an error map, when the request
      // timed out or there is no connection at all. The server may or may not
      // have made the ride.
      unreachable = true;
      res = {'error': 'Could not reach Gora. Check your connection and try again.'.tr};
    }
    dialogs.pop();
    // The trip's fresh quote is not the price on screen: nothing was booked.
    // Never a price the rider has not seen — they choose.
    if (!unreachable && res['code'] == kFareChangedCode) {
      if (!context.mounted) return null;
      final go = await confirmFareChange(context, from: res['oldFare'], to: res['newFare']);
      if (!go || !context.mounted) return null;
      // The new quote is the one on screen now: booked as it is.
      fresh = false;
      continue;
    }
    if (!unreachable) break;
    if (!context.mounted) return null;
    final retry = await _askRetry(context);
    if (retry != true || !context.mounted) {
      // A trip paid before booking (outstation): "payment taken, do not pay
      // again" — the no-answer path used to drop it and say only "Could not
      // reach Gora", and the rider paid a second time.
      final error = res['error'].toString();
      messenger.showSnackBar(SnackBar(
        key: const ValueKey('booking-no-answer'),
        content: Text(failureMessage?.call(error) ?? error),
        backgroundColor: Colors.red,
        duration: Duration(seconds: failureMessage == null ? 6 : 10),
      ));
      return null;
    }
    // Same id, same quote: a retry must find the ride the first one made.
    fresh = false;
  }

  final ride = res['ride'];
  final id = (ride is Map ? ride['id'] ?? ride['_id'] : null)?.toString() ?? '';
  if (id.isEmpty) {
    // Signed out (401): SessionGuard has already taken the rider to sign in.
    if (res['httpStatus'] == 401 || res['code'] == 'unauthorized') return null;

    // A live ride already exists: open it rather than report an error.
    final activeId = (res['activeRideId'] ?? '').toString();
    if (res['code'] == 'activeRide' && activeId.isNotEmpty) {
      messenger.showSnackBar(SnackBar(
        content: Text('You already have a ride in progress — here it is.'.tr),
        duration: const Duration(seconds: 5),
      ));
      navigator.pushReplacement(MaterialPageRoute(builder: (_) => ActiveRideScreen(rideId: activeId)));
      return activeId;
    }

    onFailed?.call(res);
    final error = (res['error'] ?? 'Please try again.'.tr).toString();
    final refundedNow = res['refunded'];

    // An earlier online ride is still unpaid (C4): say how much, and offer to
    // pay it on that ride's own payment panel.
    if (res['code'] == 'UNPAID_RIDE') {
      if (context.mounted) {
        await showUnpaidRideDialog(context, res,
            refundNote: refundedNow is num && refundedNow > 0 ? refundedMessage(error, refundedNow) : null);
      }
      return null;
    }
    // A payment taken before booking (outstation) that the server gave back
    // because the booking was refused: tell the rider where the money is,
    // instead of "contact support, do not pay again".
    final refunded = refundedNow;
    // Booking for someone else: the server checks the passenger (missing or
    // invalid details, or the rider's own number) — say exactly what to fix.
    final passenger = passengerErrorMessage(res);
    final message = refunded is num && refunded > 0
        ? refundedMessage(error, refunded)
        : passenger != null
            ? passenger
            : res['code'] == 'prepaymentRequired'
            ? error
            // Too many bookings / tries (429): the server's sentence says
            // what to do; "Booking failed: …" in front only muddles it.
            : failureMessage == null && isBookingLimit(res)
            ? error
            : (failureMessage?.call(error) ?? 'Booking failed: {error}'.trf({'error': error}));
    // A held account is not a failure worth retrying: say so plainly.
    if (isAccountHoldResponse(res)) {
      // A rider who has already paid must be told what happened to the money.
      final paidNote = refunded is num && refunded > 0 ? message : failureMessage?.call(error);
      if (context.mounted) await showAccountHoldDialog(context, paidNote ?? error);
      return null;
    }
    messenger.showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: Colors.red,
      duration: const Duration(seconds: 6),
    ));
    return null;
  }

  _announceCoupon(messenger, res);
  _announceExcessRefund(messenger, res);
  onBooked?.call(res);
  navigator.pushReplacement(MaterialPageRoute(
      builder: (_) => ActiveRideScreen(rideId: id, rebook: canRebook ? book : null)));
  return id;
}

/// The server decides every coupon at booking. Say what it decided: the
/// discount it gave, or why it gave none — never a discount the phone made up.
void _announceCoupon(ScaffoldMessengerState messenger, Map<String, dynamic> res) {
  final ride = res['ride'] is Map ? res['ride'] as Map : const {};
  final discount = ride['couponDiscount'];
  final code = (ride['couponCode'] ?? '').toString();
  final promo = res['promo'];
  if (discount is num && discount > 0) {
    final rupees = discount == discount.roundToDouble() ? discount.toInt().toString() : discount.toStringAsFixed(2);
    messenger.showSnackBar(SnackBar(
      content: Text(code.isNotEmpty
          ? 'Coupon {code} applied: ₹{amount} off'.trf({'code': code, 'amount': rupees})
          : 'Coupon applied: ₹{amount} off'.trf({'amount': rupees})),
      backgroundColor: Colors.green[700],
    ));
  } else if (promo is Map && promo['applied'] != true && (promo['reason'] ?? '').toString().isNotEmpty) {
    messenger.showSnackBar(SnackBar(
      content: Text('Coupon not applied: {reason}'.trf({'reason': promo['reason'].toString().tr})),
      backgroundColor: Colors.orange,
    ));
  }
}

/// A trip prepaid for more than the booking needed (a coupon the server took
/// off after the payment, say): the server put the difference straight back in
/// the wallet (ride.prepaidExcessRefunded). Say so.
void _announceExcessRefund(ScaffoldMessengerState messenger, Map<String, dynamic> res) {
  final ride = res['ride'] is Map ? res['ride'] as Map : const {};
  final text = excessRefundMessage(ride['prepaidExcessRefunded']);
  if (text == null) return;
  messenger.showSnackBar(SnackBar(
    key: const ValueKey('excess-refunded'),
    content: Text(text),
    backgroundColor: Colors.green[700],
    duration: const Duration(seconds: 6),
  ));
}

/// "₹X extra refunded to wallet", or null when nothing was refunded.
String? excessRefundMessage(dynamic amount) {
  if (amount is! num || amount <= 0) return null;
  final rupees = amount == amount.roundToDouble() ? amount.toInt().toString() : amount.toStringAsFixed(2);
  return '₹{amount} extra refunded to wallet'.trf({'amount': rupees});
}

Future<bool?> _askRetry(BuildContext context) => showDialog<bool>(
  context: context,
  barrierDismissible: false,
  builder: (ctx) => AlertDialog(
    title: Text('Could not confirm your booking'.tr),
    content: Text('The connection dropped before Gora answered. Retrying is safe — it will not book a second ride.'.tr),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel'.tr)),
      ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Retry'.tr)),
    ],
  ),
);

/// What a rider reads when a booking they had already paid for was refused and
/// the server put the money back in their Gora wallet.
String refundedMessage(String error, num amount) {
  final rupees = amount == amount.roundToDouble() ? amount.toInt().toString() : amount.toStringAsFixed(2);
  const text = 'The trip could not be booked ({error}). Your payment of ₹{amount} has been returned to your Gora wallet.';
  return text.trf({'error': error, 'amount': rupees});
}

/// The server refused a booking for coming too often: 429 (BOOKING_LIMIT,
/// RATE_LIMITED) or too many rides booked for later (SCHEDULED_LIMIT).
bool isBookingLimit(Map<String, dynamic> res) =>
    res['httpStatus'] == 429 || const {'BOOKING_LIMIT', 'RATE_LIMITED', 'SCHEDULED_LIMIT'}.contains(res['code']);

/// The rupees of [v] ("₹850", "₹99.50"), or null when [v] is not a positive amount.
String? _rupees(dynamic v) {
  final n = v is num ? v : num.tryParse('${v ?? ''}');
  if (n == null || !n.isFinite || n <= 0) return null;
  final r = n == n.roundToDouble() ? n.toInt().toString() : n.toStringAsFixed(2);
  return '${String.fromCharCode(0x20B9)}$r';
}

/// 409 UNPAID_RIDE from /rides/book: the rider's last online ride is not paid
/// ({rideId, amountDue}). The amount and "Pay now", which opens that ride's
/// screen and its Pay panel; "Not now" stays on the booking screen.
/// [refundNote]: a payment made for THIS booking (outstation) that the server
/// put back in the wallet when it refused it.
Future<void> showUnpaidRideDialog(BuildContext context, Map<String, dynamic> res, {String? refundNote}) async {
  final rideId = '${res['rideId'] ?? ''}';
  final amount = _rupees(res['amountDue']);
  final text = amount != null
      ? 'Please pay {amount} for your last ride before booking a new one.'.trf({'amount': amount})
      : 'Please pay for your last ride before booking a new one.'.tr;
  final pay = await showDialog<bool>(
    context: context,
    builder: (dctx) => AlertDialog(
      key: const ValueKey('unpaid-ride-dialog'),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text('Last ride not paid'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
      content: Text(refundNote == null ? text : '$text\n\n$refundNote'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dctx, false), child: Text('Not now'.tr)),
        if (rideId.isNotEmpty)
          ElevatedButton(
            key: const ValueKey('unpaid-pay-now'),
            onPressed: () => Navigator.pop(dctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0A3CC8), foregroundColor: Colors.white),
            child: Text('Pay now'.tr),
          ),
      ],
    ),
  );
  if (pay != true || rideId.isEmpty || !context.mounted) return;
  // Pushed, not replacing the booking screen: once it is paid the rider comes
  // back here to book.
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ActiveRideScreen(rideId: rideId)));
}
