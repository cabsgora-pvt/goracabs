import 'dart:async';
import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';
import '../../../l10n/l10n.dart';
import '../../../models/models.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_guard.dart' show mockLocationText;
import '../../../services/settling.dart';
import '../../history/ride_fare_lines.dart' show rtExtraKmLabel;
import '../../history/ride_record.dart' show RideRecord;
import '../pages/collect_fare_page.dart';
import '../pages/invoice_page.dart';
import '../../../widgets/captain_ui/captain_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Finishing a job the server has already priced.
//
// Rental, hire and parcel all end the same way — the server prices the job,
// the driver collects any cash, then /complete settles it — and each screen
// wrote that out separately. Two gaps were common to all three:
//
//  * /complete's answer was ignored. If it failed, the driver was sent to the
//    invoice as if paid, while the ride sat unsettled: no earning, no
//    commission, and the ride still "active" in their home screen.
//  * A job priced but not yet settled could not be reopened. The screen started
//    over, pressed End again, and the server (rightly) refused to re-price it —
//    leaving the driver with no way to finish.
//
// Settlement (server, /complete): the DRIVER ends every job, whatever the
// payment mode.
//  * cash   — the driver has the money; commission comes off their wallet.
//  * wallet — the server debits the rider's wallet. If it is short the ride
//             switches to cash (paymentSwitchedToCash) and the driver collects
//             cashToCollect in hand.
//  * online — the ride is completed with paymentStatus 'pending'; the driver's
//             earning is credited only once the rider pays. The driver waits,
//             or records that the rider paid cash instead (/collect-cash).
//  * prepaid outstation whose prepayment did not cover the bill — /complete
//             answers prepaidShortfall + cashToCollect: the driver collects
//             that much (or the rider pays it online) — /collect-cash records it.
//
// The cash figure shown to the driver is ALWAYS the server's cashToCollect
// (fare + waiting + tip + extras − coupon − split shares already paid), read
// from /complete — or, for rental / hire, from their 'end' bill — never a sum
// the app works out. The app's own sum once disagreed with the settlement
// (no coupon, no split, no waiting), so the driver asked the rider for the
// wrong amount.
// ─────────────────────────────────────────────────────────────────────────────

num _n(dynamic v) => v is num ? v : (num.tryParse('${v ?? ''}') ?? 0);

/// What the driver must still take in hand for a priced ride, read from the
/// ride as the server holds it. Mirrors what each service's own pricing call
/// returns as the amount due, so a reopened job asks for the same figure the
/// screen would have asked for straight after pricing.
num cashDueFor(Map<String, dynamic> ride) {
  final cash = ride['paymentMode'] == 'cash';
  switch ('${ride['service'] ?? ''}') {
    case 'rental':
      // RentalProgressPage collects finalFare.
      return cash ? _n(ride['finalFare']) : 0;
    case 'hire_driver':
      // /hire 'end' → amountDue = totalFare for cash.
      return cash ? _n(ride['totalFare']) : 0;
    case 'delivery':
      // /delivery → fareDue (cash only) + codDue (a real handover only).
      final fare = cash ? _n(ride['totalFare']) : 0;
      final cod = ride['deliveryPhase'] == 'delivered' ? _n(ride['codCollected']) : 0;
      return fare + cod;
    default:
      return cash ? _n(ride['totalFare']) : 0;
  }
}

/// The server's cash-to-collect in a reply (/complete, rental / hire 'end'),
/// or null when the reply carries none.
num? serverCashToCollect(Map<String, dynamic> res) {
  final v = res['cashToCollect'];
  if (v is num) return v;
  return v == null ? null : num.tryParse('$v');
}

/// The cash for a rental's 'end' bill: the server's cashToCollect; from an
/// older server without it, the billed finalFare. Nothing for a non-cash ride.
num rentalCashToCollect(Map<String, dynamic> endReply, {required bool cash}) {
  if (!cash) return 0;
  final c = serverCashToCollect(endReply);
  if (c != null) return c;
  final bill = endReply['rental'];
  return bill is Map ? _n(bill['finalFare']) : 0;
}

/// The cash for a hire's 'end' bill: cashToCollect, else amountDue.
num hireCashToCollect(Map<String, dynamic> endReply, {required bool cash}) {
  if (!cash) return 0;
  return serverCashToCollect(endReply) ?? _n(endReply['amountDue']);
}

/// Collects [cashDue] (when there is any — a figure the SERVER priced: the
/// service's own pricing reply), settles the ride, and opens the invoice.
/// [cashInHand]: the caller already collected the cash itself. Returns false,
/// leaving the driver where they are, if collection was cancelled or
/// settlement failed — in which case they have been told why and can retry.
Future<bool> collectAndSettle(
  BuildContext context, {
  required RideRequestModel ride,
  required num cashDue,
  bool cashInHand = false,
  String? afterSettleNote,
  /// The service's own bill for the completion screen (rental / hire).
  List<FareLine> fareLines = const [],
  String usage = '',
}) async {
  if (cashDue > 0 && !cashInHand) {
    final collected = await Navigator.push<bool>(
      context, MaterialPageRoute(builder: (_) => CollectFarePage(amount: cashDue.toDouble())));
    if (collected != true || !context.mounted) return false;
  }
  final settled = await settleForInvoice(context, ride, cashCollected: cashInHand || cashDue > 0);
  if (settled == null || !context.mounted) return false;
  final invoice = fareLines.isEmpty && usage.isEmpty ? settled : settled.copyWith(fareLines: fareLines, usage: usage);
  if (afterSettleNote != null) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(afterSettleNote), backgroundColor: AppColors.primary));
  }
  Navigator.pushReplacementNamed(context, InvoicePage.route, arguments: invoice);
  return true;
}

/// What the invoice shows for [ride], read from /complete's answer or from the
/// settled ride: the driver's earning after commission, as the server worked it
/// out. Rental, hire and parcel invoices were handed the bare ride and fell back
/// to showing the whole fare as the earning.
///
/// [earningPending]: the rider has not paid yet (online, or a prepaid trip's
/// shortfall) — the earning is credited once they do, so it is shown as
/// "Pending", not as money in the wallet.
RideCompletionArgs invoiceFor(RideRequestModel ride, Map<String, dynamic> settled,
        {num tollCollected = 0, bool earningPending = false}) {
  final mode = settled['paymentSwitchedToCash'] == true ? 'cash' : settled['paymentMode']?.toString();
  // The cash the rider handed over for the ride: the server's own figure
  // (cashToCollect, or the billed amountDue of a settled ride). Not known —
  // or not taken yet (pending) — then none is shown.
  final cash = (mode ?? ride.paymentMode) == 'cash' && !earningPending
      ? _n(settled['cashToCollect'] ?? settled['amountDue'])
      : 0;
  return RideCompletionArgs(
    ride,
    driverEarning: _n(settled['driverEarning'] ?? settled['pendingDriverEarning']),
    adminProfit: _n(settled['adminProfit'] ?? settled['commissionAmount'] ?? settled['pendingCommission']),
    tollCollected: tollCollected,
    earningPending: earningPending,
    fare: _n(settled['fare'] ?? settled['totalFare']),
    paymentMode: mode,
    cashCollected: cash,
    // A parcel's COD (the sender's money, settled at /complete).
    codCollected: _n(settled['codSettled'] ?? settled['codCollected']),
  );
}

/// A rental's 'end' bill as lines under the ride fare on the completion screen.
List<FareLine> rentalFareLines(Map<String, dynamic> bill) => [
      if (_n(bill['baseFare']) > 0) FareLine('Package fare'.tr, _n(bill['baseFare'])),
      if (_n(bill['extraHoursCharge']) > 0) FareLine('Extra hours'.tr, _n(bill['extraHoursCharge']), extra: true),
      if (_n(bill['extraKmCharge']) > 0) FareLine('Extra km'.tr, _n(bill['extraKmCharge']), extra: true),
      if (_n(bill['nightCharge']) > 0) FareLine('Night charge'.tr, _n(bill['nightCharge'])),
    ];

/// "3.5 hr · 42.0 km used of 4 hr · 40 km".
String rentalUsage(Map<String, dynamic> bill) =>
    '{h} hr · {km} km used of {ph} hr · {pkm} km'.trf({
      'h': _n(bill['actualHours']).toStringAsFixed(1),
      'km': _n(bill['actualKm']).toStringAsFixed(1),
      'ph': bill['packageHours'] ?? 0,
      'pkm': bill['packageKm'] ?? 0,
    });

/// A hire's extras besides overtime in its 'end' bill: night driving, the
/// driver's food allowance, an overnight stay (the server's nightCharge /
/// foodCharge / overnightCharge; 0 when not charged).
({num night, num food, num overnight}) hireExtras(Map<String, dynamic> h) =>
    (night: _n(h['nightCharge']), food: _n(h['foodCharge']), overnight: _n(h['overnightCharge']));

/// The booked part of a hire's bill: finalFare less overtime and the extras.
num hireBookedFare(Map<String, dynamic> h) {
  final x = hireExtras(h);
  final booked = _n(h['finalFare']) - _n(h['extraCharge']) - x.night - x.food - x.overnight;
  return booked < 0 ? 0 : booked;
}

/// A hire's 'end' bill as lines under the ride fare.
List<FareLine> hireFareLines(Map<String, dynamic> h) {
  final total = _n(h['finalFare']), extra = _n(h['extraCharge']);
  final x = hireExtras(h);
  return [
    if (total > 0) FareLine('Booked fare'.tr, hireBookedFare(h)),
    if (extra > 0) FareLine('Overtime ({h} hr)'.trf({'h': h['extraHours'] ?? 0}), extra, extra: true),
    if (x.night > 0) FareLine('Night charge'.tr, x.night),
    if (x.food > 0) FareLine('Food allowance'.tr, x.food),
    if (x.overnight > 0) FareLine('Overnight stay'.tr, x.overnight),
  ];
}

/// "Worked 6.5 hr of 8 hr booked".
String hireUsage(Map<String, dynamic> h) => 'Worked {w} hr of {b} hr booked'
    .trf({'w': _n(h['actualHours']).toStringAsFixed(1), 'b': h['totalHours'] ?? 0});

// ── R8: a round trip's extra km, where the captain collects the money ──────
//
// An outstation round trip bills each km above what its fare covered at the
// end (server lib/round-trip roundTripExtra → ride.rtExtraKm / rtExtraKmCharge
// / rtExtraKmRate, decided by /complete). /complete's reply carries the new
// total but not the km or the rate, so the cash screen asked the rider for
// more than the booked fare with no reason shown, and the Ride completed
// screen folded it into "Ride fare". The settled ride is read once for them.

/// An outstation round trip (its bill may carry extra km).
bool isRoundTripRide(RideRequestModel r) => r.service == 'outstation' && r.tripType == 'round_trip';

/// How long the settled ride is waited for; after that the cash screen and
/// the invoice open with the total alone, as before.
const settledRideTimeout = Duration(seconds: 6);

/// The ride as the server settled it (GET /rides/:id?lite=1), or null when it
/// cannot be read in time. Never throws.
Future<Map<String, dynamic>?> settledRideOf(String rideId) async {
  if (rideId.isEmpty) return null;
  try {
    final res = await DriverApiService.getRideLite(rideId).timeout(settledRideTimeout);
    if (res['error'] != null) return null;
    final doc = _rideOf(res);
    return doc['status'] == 'completed' ? doc : null;
  } catch (_) {
    return null;
  }
}

/// Lines adding up to [total] within a rupee (the server rounds what it bills).
bool _addsUp(List<FareLine> lines, num total) =>
    (lines.fold<num>(0, (s, l) => s + l.amount) - total).abs() <= 1;

/// The bill on the cash screen, line by line, so the captain can show the
/// rider how [amount] is made up: the ride fare, waiting, a round trip's
/// extra km, tip, toll, parking, less the coupon and anything already paid,
/// plus the tolls the captain paid on the way ([tollsInHand]). Read from the
/// settled ride [doc]; [res] is /complete's reply (the coupon it applied).
///
/// Empty when there is nothing besides the fare, or when the lines would not
/// add up to [amount] — a wrong breakdown is worse than none.
List<FareLine> cashLinesFor(Map<String, dynamic> doc,
    {required num amount, Map<String, dynamic> res = const {}, num tollsInHand = 0}) {
  final r = RideRecord(doc);
  final base = r.billable + r.waitingCharge + r.rtExtraKmCharge;
  final split = _n(doc['splitCollected']).clamp(0, base < 0 ? 0 : base);
  final remaining = base - split;
  final couponRaw = res.containsKey('couponDiscount') ? _n(res['couponDiscount']) : r.coupon;
  final coupon = couponRaw.clamp(0, remaining < 0 ? 0 : remaining);
  final lines = [
    FareLine('Ride fare'.tr, r.billable),
    if (r.waitingCharge > 0) FareLine('Waiting charge'.tr, r.waitingCharge),
    if (r.rtExtraKmCharge > 0) FareLine(rtExtraKmLabel(r.rtExtraKm, r.rtExtraKmRate), r.rtExtraKmCharge, extra: true),
    if (r.tip > 0) FareLine('Tip'.tr, r.tip),
    if (r.autoToll > 0) FareLine('Toll charges'.tr, r.autoToll),
    if (r.parking > 0) FareLine('Parking charges'.tr, r.parking),
    if (coupon > 0) FareLine('Coupon discount'.tr, -coupon),
    if (split > 0) FareLine('Already paid'.tr, -split),
    if (tollsInHand > 0) FareLine('Tolls'.tr, tollsInHand),
  ];
  if (lines.length < 2 || !_addsUp(lines, amount)) return const [];
  return lines;
}

/// A round trip's bill under "Ride fare" on the Ride completed screen: the
/// booked fare, waiting, the extra km, toll, parking. Only when extra km was
/// billed; just the extra km line when the rest would not add up to the
/// ride fare ([fare] − tip; [fare] 0 = not known, not checked).
List<FareLine> roundTripFareLines(Map<String, dynamic> doc, {num fare = 0}) {
  final r = RideRecord(doc);
  if (r.rtExtraKmCharge <= 0) return const [];
  final extra = FareLine(rtExtraKmLabel(r.rtExtraKm, r.rtExtraKmRate), r.rtExtraKmCharge, extra: true);
  final lines = [
    FareLine('Booked fare'.tr, r.billable),
    if (r.waitingCharge > 0) FareLine('Waiting charge'.tr, r.waitingCharge),
    extra,
    if (r.autoToll > 0) FareLine('Toll charges'.tr, r.autoToll),
    if (r.parking > 0) FareLine('Parking charges'.tr, r.parking),
  ];
  if (fare > 0 && !_addsUp(lines, fare - r.tip)) return [extra];
  return lines;
}

// ── Bug 6 (2026-12-22): the cash screen after /complete always opens ───────
//
// Reading the settled round trip (above) put up to [settledRideTimeout] of
// silence between /complete's reply and the cash screen. A captain who
// pressed Back then closed the ride screen, the cash screen was never opened
// (its context was gone) — while the server had already settled the ride as
// cash, extra km included. The captain asked for the booked fare only.
// Now the wait shows "Ending the ride…", which Back does not close, and the
// cash screen opens through the navigator taken before /complete was sent,
// so a ride screen closed meanwhile cannot swallow it.

/// Shown while the settled ride is read after /complete. English; `.tr`.
const endingRideText = 'Ending the ride…';

/// "Ending the ride…" with a spinner. Back does nothing while it is up.
class EndingRideDialog extends StatelessWidget {
  const EndingRideDialog({super.key});
  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        child: AlertDialog(
          key: const ValueKey('ending_ride'),
          content: Row(children: [
            CircularProgressIndicator(color: Cap.accent),
            const SizedBox(width: 18),
            Expanded(child: Text(endingRideText.tr, style: const TextStyle(fontWeight: FontWeight.w700))),
          ]),
        ),
      );
}

/// Runs [work] with [EndingRideDialog] up on [nav], and takes it down after,
/// whatever happened to the screens beneath it meanwhile.
Future<T> _whileEndingRide<T>(NavigatorState nav, BuildContext context, Future<T> Function() work) async {
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const EndingRideDialog(),
  );
  unawaited(nav.push(route));
  try {
    return await work();
  } finally {
    if (route.isActive && nav.mounted) nav.removeRoute(route);
  }
}

/// [inv] with a round trip's lines ([roundTripFareLines]) when [doc] has any.
RideCompletionArgs _withRoundTripLines(RideCompletionArgs inv, Map<String, dynamic>? doc, {num fare = 0}) {
  if (doc == null) return inv;
  final lines = roundTripFareLines(doc, fare: fare);
  return lines.isEmpty ? inv : inv.copyWith(fareLines: lines);
}

/// Calls /complete and reports a failure instead of swallowing it, then walks
/// the driver through what the answer says: the cash to collect (the server's
/// cashToCollect), an online payment to wait for, or a prepaid trip's
/// shortfall. A ride the server already settled counts as done.
/// [cashCollected]: the cash was already taken (from a rental / hire / parcel
/// bill) — not asked for again. [tollsInHand]: tolls collected together with
/// the fare (a cash trip). Returns the invoice, or null when settlement failed.
///
/// Counted in [Settling] while it runs (an3-1223 item 1): a required app
/// update waits for it before it covers the app.
Future<RideCompletionArgs?> settleForInvoice(BuildContext context, RideRequestModel ride,
        {num tollCollected = 0, bool cashCollected = false, num tollsInHand = 0}) =>
    Settling.during(() => _settleForInvoice(context, ride,
        tollCollected: tollCollected, cashCollected: cashCollected, tollsInHand: tollsInHand));

Future<RideCompletionArgs?> _settleForInvoice(BuildContext context, RideRequestModel ride,
    {num tollCollected = 0, bool cashCollected = false, num tollsInHand = 0}) async {
  // Bug 6: taken before /complete is sent. Once the server has settled the
  // ride, what the captain must collect is shown through it even if the
  // ride screen ([context]) was closed while waiting — dialogs then use the
  // navigator's own context (it outlives the ride screen).
  final nav = Navigator.of(context);
  Map<String, dynamic> res;
  try {
    res = await DriverApiService.completeRide(ride.id);
  } catch (_) {
    res = {'error': 'No connection'.tr};
  }
  var error = res['error']?.toString();
  // C7: refused over a fake location — said plainly.
  if (res['code'] == 'MOCK_LOCATION') error = mockLocationText.tr;
  if (error == null) {
    if (!nav.mounted) return null;
    return afterComplete(context.mounted ? context : nav.context, ride, res,
        tollCollected: tollCollected, cashCollected: cashCollected, tollsInHand: tollsInHand, navigator: nav);
  }
  if (error == 'Already completed') {
    // Settled elsewhere (or an earlier reply was lost): the ride itself holds
    // what it billed — and whether the rider has paid yet.
    Map<String, dynamic> doc;
    try { doc = _rideOf(await DriverApiService.getRide(ride.id)); } catch (_) { doc = const {}; }
    if (!nav.mounted) return null;
    var pending = false;
    if (doc['prepaidShortfall'] == true && doc['paymentStatus'] != 'paid') {
      pending = await waitForOnlinePayment(context.mounted ? context : nav.context, ride,
          amountDue: _n(doc['amountDue'] ?? res['amountDue']), shortfall: true) == OnlinePayment.later;
    } else if (_onlineUnpaid(doc, ride)) {
      pending = await waitForOnlinePayment(context.mounted ? context : nav.context, ride,
          amountDue: _n(doc['amountDue'] ?? res['amountDue'])) == OnlinePayment.later;
    } else if ((doc['paymentMode'] ?? ride.paymentMode) == 'cash' && !cashCollected) {
      // The first reply never arrived, so the driver was never shown what to
      // take: the server's billed amount (amountDue), plus tolls — and how it
      // is made up (R8), from the settled ride already read.
      final cash = _n(doc['amountDue'] ?? res['amountDue']);
      final total = cash + tollsInHand;
      if (total > 0 && nav.mounted) {
        await nav.push<bool>(MaterialPageRoute(builder: (_) => CollectFarePage(
          amount: total.toDouble(), title: cashTitle(tollsInHand), rideId: ride.id,
          lines: cashLinesFor(doc, amount: total, tollsInHand: tollsInHand))));
      }
    }
    // The ride's `fare` is the booked fare; what it billed (tip, a round
    // trip's extra km … included, as /complete's `fare`) is its totalFare.
    final billed = doc['totalFare'] != null ? {...doc, 'fare': doc['totalFare']} : doc;
    return _withRoundTripLines(invoiceFor(ride, billed, tollCollected: tollCollected, earningPending: pending), doc,
        fare: _n(doc['totalFare']));
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Could not finish the ride: {error}. Swipe again to retry.'.trf({'error': error})),
      backgroundColor: AppColors.red,
      duration: const Duration(seconds: 6),
    ));
  }
  return null;
}

Map<String, dynamic> _rideOf(Map<String, dynamic> r) =>
    r['ride'] is Map ? Map<String, dynamic>.from(r['ride'] as Map) : r;

bool _onlineUnpaid(Map<String, dynamic> doc, RideRequestModel ride) =>
    (doc['paymentMode'] ?? ride.paymentMode) == 'online' &&
    doc['paymentStatus'] != null && doc['paymentStatus'] != 'paid';

/// What to do once /complete has answered [res]. The amount the driver is
/// asked to take is the server's cashToCollect, never a figure worked out here.
///
/// [navigator]: the one taken before /complete was sent ([settleForInvoice]);
/// else [context]'s. What the captain must collect is shown through it, so a
/// ride screen closed meanwhile cannot keep it from opening (bug 6).
Future<RideCompletionArgs> afterComplete(BuildContext context, RideRequestModel ride, Map<String, dynamic> res,
    {num tollCollected = 0, bool cashCollected = false, num tollsInHand = 0, NavigatorState? navigator}) async {
  final nav = navigator ?? Navigator.of(context);
  final mode = (res['paymentMode'] ?? ride.paymentMode).toString();
  var pending = false;
  // R8: a round trip may have billed extra km — the settled ride has the km
  // and the rate, for the cash screen and the invoice. Read under "Ending the
  // ride…" (bug 6): Back cannot close the ride screen while it is read.
  final doc = isRoundTripRide(ride) && nav.mounted
      ? await _whileEndingRide(nav, context.mounted ? context : nav.context, () => settledRideOf(ride.id))
      : null;
  if (!nav.mounted) {
    return _withRoundTripLines(invoiceFor(ride, res, tollCollected: tollCollected), doc, fare: _n(res['fare']));
  }
  if (res['prepaidShortfall'] == true) {
    // A prepaid outstation trip whose prepayment did not cover the bill: the
    // rest is due now — in cash to the driver, or online by the rider.
    final due = _n(res['cashToCollect'] ?? res['amountDue']);
    if (due > 0) {
      pending = await waitForOnlinePayment(context.mounted ? context : nav.context, ride,
          amountDue: due, shortfall: true) == OnlinePayment.later;
    }
  } else if (res['paymentSwitchedToCash'] == true) {
    // The rider's wallet could not cover it: the ride is now a cash ride.
    final cash = _n(res['cashToCollect'] ?? res['amountDue']);
    if (cash > 0) {
      await nav.push<bool>(MaterialPageRoute(builder: (_) => CollectFarePage(
        amount: cash.toDouble(),
        title: walletShortTitle(cash),
        rideId: ride.id,
      )));
    }
  } else if (mode == 'cash' && !cashCollected) {
    // Settled as a cash ride: take exactly what the server billed.
    final cash = serverCashToCollect(res) ?? _n(res['amountDue']);
    final total = cash + tollsInHand;
    if (total > 0) {
      await nav.push<bool>(MaterialPageRoute(builder: (_) => CollectFarePage(
        amount: total.toDouble(), title: cashTitle(tollsInHand), rideId: ride.id,
        lines: doc == null ? const [] : cashLinesFor(doc, amount: total, res: res, tollsInHand: tollsInHand))));
    }
  } else if (res['awaitingPayment'] == true && mode == 'online') {
    pending = await waitForOnlinePayment(context.mounted ? context : nav.context, ride,
        amountDue: _n(res['amountDue'])) == OnlinePayment.later;
  }
  return _withRoundTripLines(invoiceFor(ride, res, tollCollected: tollCollected, earningPending: pending), doc,
      fare: _n(res['fare']));
}

/// "Rider's wallet was short — collect ₹X in cash".
String walletShortTitle(num cash) => "Rider's wallet was short — collect ₹{n} in cash".trf({'n': cash.round()});

/// The collect-cash heading: the fare alone, or the fare with the tolls.
String cashTitle(num tolls) => tolls > 0 ? 'Fare + tolls — collect from the rider'.tr : 'Collect from the rider'.tr;

/// The end-ride swipe on a cash ride. No amount: the server's figure is shown
/// once the ride is ended. English; shown through `.tr`.
const cashEndLabel = 'Swipe to end & collect cash';

/// "Collect ₹X" — what is left on a prepaid trip.
String shortfallText(num due) => 'Collect ₹{n}'.trf({'n': due.round()});

/// [settleForInvoice], for a caller that only needs to know it worked.
Future<bool> settleRide(BuildContext context, RideRequestModel ride) async =>
    await settleForInvoice(context, ride) != null;

/// How waiting for the rider's online payment ended.
enum OnlinePayment {
  /// The rider paid in the app.
  paidOnline,
  /// The rider paid the driver in cash; recorded with /collect-cash.
  paidCash,
  /// The driver moved on; the earning is credited once the rider pays.
  later,
}

/// Waits, with the driver, for the rider to pay [amountDue] online on a ride
/// that is already ended. The driver can record that the rider paid cash
/// instead, or move on (Later). [shortfall]: what a prepaid trip's prepayment
/// did not cover — shown as "Collect ₹X".
Future<OnlinePayment> waitForOnlinePayment(BuildContext context, RideRequestModel ride,
    {required num amountDue, bool shortfall = false}) async {
  final r = await showDialog<OnlinePayment>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PaymentWaitDialog(rideId: ride.id, amountDue: amountDue, shortfall: shortfall),
  );
  final out = r ?? OnlinePayment.later;
  if (out == OnlinePayment.later && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Payment pending — your earning is added once the rider pays.'.tr),
      duration: const Duration(seconds: 6),
    ));
  }
  return out;
}

/// Ends an online ride: prompts the rider to pay, ends the trip (/complete),
/// waits for the payment, then opens the invoice.
Future<void> waitForRiderPayment(
  BuildContext context,
  RideRequestModel ride, {
  bool request = true,
  /// What the invoice shows once paid; the bare ride when null.
  Object? invoiceArgs,
}) async {
  if (request) {
    try { await DriverApiService.requestPayment(ride.id); } catch (_) {}
  }
  if (!context.mounted) return;
  final toll = invoiceArgs is RideCompletionArgs ? invoiceArgs.tollCollected : 0;
  final invoice = await settleForInvoice(context, ride, tollCollected: toll);
  if (invoice != null && context.mounted) {
    Navigator.pushReplacementNamed(context, InvoicePage.route, arguments: invoice);
  }
}

/// "Waiting for online payment ₹X", with "Rider paid cash" and "Later".
/// Polls the ride until it is paid. Owns its timer, so the polling stops with
/// the dialog — including when the screen beneath it is closed.
class PaymentWaitDialog extends StatefulWidget {
  final String rideId;
  final num amountDue;
  /// A prepaid trip's uncovered rest: "Collect ₹X" rather than "Waiting for
  /// online payment".
  final bool shortfall;
  const PaymentWaitDialog({super.key, required this.rideId, required this.amountDue, this.shortfall = false});
  @override
  State<PaymentWaitDialog> createState() => _PaymentWaitDialogState();
}

class _PaymentWaitDialogState extends State<PaymentWaitDialog> {
  Timer? _poll;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) async {
      try {
        final r = _rideOf(await DriverApiService.getRide(widget.rideId));
        if (r['paymentStatus'] == 'paid' && mounted) _done(OnlinePayment.paidOnline);
      } catch (_) {}
    });
  }

  void _done(OnlinePayment p) {
    _poll?.cancel();
    if (mounted) Navigator.pop(context, p);
  }

  Future<void> _paidCash() async {
    final ok = await showDialog<bool>(context: context, builder: (c) => AlertDialog(
      title: Text('Rider paid cash?'.tr),
      content: Text('Confirm you have collected ₹{n} in cash. The commission is taken from your wallet, as for a cash ride.'
          .trf({'n': widget.amountDue.round()})),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text('Cancel'.tr)),
        ElevatedButton(onPressed: () => Navigator.pop(c, true), child: Text('Cash collected'.tr)),
      ],
    ));
    if (ok != true || !mounted) return;
    setState(() { _busy = true; _error = null; });
    Map<String, dynamic> r;
    try {
      r = await DriverApiService.collectCash(widget.rideId);
    } catch (_) {
      r = {'error': 'No connection — try again'.tr};
    }
    if (!mounted) return;
    if (r['success'] == true) return _done(OnlinePayment.paidCash);
    // The rider's online payment got there first: nothing to record.
    if (r['code'] == 'paidOnline' || r['code'] == 'alreadyPaid') return _done(OnlinePayment.paidOnline);
    setState(() { _busy = false; _error = (r['error'] ?? 'Could not record the cash'.tr).toString(); });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    content: Column(mainAxisSize: MainAxisSize.min, children: [
      if (widget.shortfall)
        const Icon(Icons.payments_outlined, color: AppColors.green, size: 36)
      else
        CircularProgressIndicator(color: Cap.accent),
      const SizedBox(height: 16),
      Text(widget.shortfall ? shortfallText(widget.amountDue) : onlineWaitText(widget.amountDue),
          textAlign: TextAlign.center,
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: widget.shortfall ? 22 : 14)),
      const SizedBox(height: 6),
      Text(
          widget.shortfall
              ? "The prepayment didn't cover the whole bill. Take this in cash, or the rider can pay it in the app.".tr
              : 'Your earning is added once the rider pays.'.tr,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 12)),
      if (_error != null) ...[
        const SizedBox(height: 10),
        Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: AppColors.red, fontSize: 12.5)),
      ],
    ]),
    actions: [
      TextButton(onPressed: _busy ? null : () => _done(OnlinePayment.later), child: Text('Later'.tr)),
      ElevatedButton(onPressed: _busy ? null : _paidCash,
          child: Text(widget.shortfall ? 'Cash collected'.tr : 'Rider paid cash'.tr)),
    ],
  );
}

/// "Waiting for online payment ₹X".
String onlineWaitText(num amountDue) => 'Waiting for online payment ₹{n}'.trf({'n': amountDue.round()});

/// Rental / hire: asks the server for the bill again — a repeated 'end'
/// answers {alreadyEnded: true, …bill, cashToCollect} — so a reopened job
/// collects the server's figure. Null when it could not be read.
Future<Map<String, dynamic>?> reEndBill(RideRequestModel ride) async {
  Map<String, dynamic> res;
  try {
    res = ride.service == 'rental'
        ? await DriverApiService.rentalAction(ride.id, {'action': 'end'})
        : await DriverApiService.hireAction(ride.id, {'action': 'end'});
  } catch (_) {
    return null;
  }
  return res['error'] == null ? res : null;
}

/// Finishes a job that was priced before this screen opened.
///
/// Reads the ride from the server rather than trusting the resumed model, so
/// the amount is the one the server billed.
Future<void> finishPricedJob(BuildContext context, RideRequestModel ride) async {
  Map<String, dynamic> r;
  try {
    r = _rideOf(await DriverApiService.getRide(ride.id));
  } catch (_) {
    r = {'error': 'No connection'.tr};
  }
  if (!context.mounted) return;
  if (r['error'] != null) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Could not load the bill: {error}'.trf({'error': r['error']})), backgroundColor: AppColors.red));
    return;
  }
  if ((r['status'] ?? '').toString() == 'completed') {
    // Ended already; an online ride may still be waiting for the rider.
    if (_onlineUnpaid(r, ride)) await waitForOnlinePayment(context, ride, amountDue: _n(r['amountDue']));
    if (context.mounted) Navigator.pushReplacementNamed(context, InvoicePage.route, arguments: invoiceFor(ride, r));
    return;
  }
  // Priced, not yet ended: collect any cash, then end it here — the driver
  // ends every job now, an online one included. Rental and hire take the
  // amount from the server's repeated 'end' (cashToCollect); a parcel's from
  // the server too (see finishPricedDelivery).
  if (ride.service == 'rental' || ride.service == 'hire_driver') {
    final bill = await reEndBill(ride);
    if (!context.mounted) return;
    final cash = bill == null ? null : serverCashToCollect(bill);
    if (cash == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Could not load the bill — check your connection and try again.'.tr), backgroundColor: AppColors.red));
      return;
    }
    final b = bill?[ride.service == 'rental' ? 'rental' : 'hire'];
    final lines = b is Map ? Map<String, dynamic>.from(b) : const <String, dynamic>{};
    await collectAndSettle(context, ride: ride, cashDue: cash,
        fareLines: lines.isEmpty ? const [] : (ride.service == 'rental' ? rentalFareLines(lines) : hireFareLines(lines)),
        usage: lines.isEmpty ? '' : (ride.service == 'rental' ? rentalUsage(lines) : hireUsage(lines)));
    return;
  }
  if (ride.service == 'delivery') {
    await finishPricedDelivery(context, ride, r);
    return;
  }
  await collectAndSettle(context, ride: ride, cashDue: cashDueFor(r));
}

/// The amount due at the door in a /delivery reply (fare after coupon, split
/// and prepayment, plus COD on a handover), or null when it carries none.
num? deliveryAmountDue(Map<String, dynamic>? res) {
  final v = res?['amountDue'];
  if (v is num) return v;
  return v == null ? null : num.tryParse('$v');
}

/// "COD ₹500 recorded — …" after a delivery with cash-on-delivery settles.
String? codRecordedNote(num cod) => cod > 0
    ? 'COD ₹{n} recorded — deducted from your wallet and paid to the sender'.trf({'n': cod.toStringAsFixed(0)})
    : null;

/// Finishes a parcel delivered (or returned) before this screen opened.
///
/// The cash to take is the SERVER's: the app used to add the ride's totalFare
/// and COD itself, so a parcel with a coupon, a split or a prepayment asked
/// the driver for more than the rider owed. The server is asked for the bill
/// (/delivery's amountDue); a server that does not answer it on a finished
/// delivery bills through /complete instead (its cashToCollect), after the
/// COD it recorded (codCollected) is taken.
Future<void> finishPricedDelivery(BuildContext context, RideRequestModel ride, Map<String, dynamic> doc) async {
  Map<String, dynamic>? bill;
  try {
    bill = await DriverApiService.deliveryAction(ride.id, {'action': 'ping'});
  } catch (_) {
    bill = null;
  }
  if (!context.mounted) return;
  final due = deliveryAmountDue(bill);
  if (due != null) {
    final cod = _n(bill!['codDue']);
    await collectAndSettle(context, ride: ride, cashDue: due, afterSettleNote: codRecordedNote(cod));
    return;
  }
  final cod = doc['deliveryPhase'] == 'delivered' ? _n(doc['codCollected']) : 0;
  if (cod > 0) {
    final taken = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => CollectFarePage(
        amount: cod.toDouble(), title: 'Collect the COD from the receiver'.tr)));
    if (taken != true || !context.mounted) return;
  }
  // cashCollected false: /complete's cashToCollect is the fare to take.
  final settled = await settleForInvoice(context, ride);
  if (settled == null || !context.mounted) return;
  final note = codRecordedNote(cod);
  if (note != null) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(note), backgroundColor: AppColors.primary));
  }
  Navigator.pushReplacementNamed(context, InvoicePage.route, arguments: settled);
}

/// Whether the DRIVER ends (settles) this service. Always, now: the server
/// completes an online job with its payment pending and credits the earning
/// once the rider pays, so no service waits on the rider's app to end.
bool driverSettles(String service) => true;
