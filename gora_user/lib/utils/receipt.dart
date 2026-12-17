import '../l10n/l10n.dart';

/// [en] in the app's language — or in English with [english] (the tax
/// invoice PDF stays English whatever the app's language). `{name}`
/// placeholders are filled from [args] either way.
String localized(String en, {bool english = false, Map<String, Object?> args = const {}}) {
  if (!english) return en.trf(args);
  var s = en;
  args.forEach((k, v) => s = s.replaceAll('{$k}', '${v ?? ''}'));
  return s;
}

/// The note on a vehicle card for what the quoted price already holds: the
/// admin's toll per km and airport / station parking. Null when neither.
String? includedExtrasNote(num toll, num parking) {
  final t = toll.round(), p = parking.round();
  if (t > 0 && p > 0) return 'incl. ₹{t} toll + ₹{p} parking'.trf({'t': t, 'p': p});
  if (t > 0) return 'incl. ₹{n} toll'.trf({'n': t});
  if (p > 0) return 'incl. ₹{n} parking'.trf({'n': p});
  return null;
}

/// The money on one trip's receipt, read from the ride record (display only:
/// nothing here is ever charged).
///
/// Accepts either the raw ride from the server (GET /rides/user, /rides/{id}:
/// `fare`, `totalFare`, `status: 'completed'`) or the summary map the history
/// screen builds from it (`baseFare`, `total`, `status: 'Completed'`), or the
/// two merged. The rules mirror the server's settlement (lib/settlement.ts):
///
///  * totalFare = the service's final amount (or the booked fare) + multi-stop
///    waiting + tip;
///  * couponDiscount comes off what the rider pays, except on a rental, whose
///    fare already had it taken off at booking (shown, not subtracted again);
///  * outstation tolls are paid to the driver outside the fare and added;
///  * the admin's toll per km (`autoToll`) is inside totalFare, outside the
///    fare (no GST, no coupon on it) — shown as its own "Toll charges" line;
///  * airport / station parking (`parkingCharge`, server lib/parking) the
///    same: inside totalFare, outside the fare, its own "Parking charges" line;
///  * a cancelled trip owes only its cancellation fee.
class TripReceipt {
  final String service;
  /// 'completed' | 'cancelled' | the raw status of a live / pending trip.
  final String status;
  /// 'paid' | 'pending' | '' when the record does not say.
  final String paymentStatus;
  final int billable;
  final int waiting;
  /// Batch C3: an outstation round trip's km above what its fare covered,
  /// billed at the end (server lib/round-trip): the charge, the km, the rate.
  final int extraKmCharge;
  final int extraKm;
  final int extraKmRate;
  final int tip;
  final int couponDiscount;
  final String couponCode;
  final int tolls;
  /// Toll per km set by the admin (server lib/toll): part of [recordedTotal].
  final int autoToll;
  /// Airport / station parking (server lib/parking): part of [recordedTotal].
  final int parking;
  /// Where the parking was charged, e.g. "Jaipur Airport" (one per area).
  final List<String> parkingPlaces;
  final int cancellationFee;
  final String cancellationReason;
  final String cancelledBy;
  final List<String> stops;
  final int recordedTotal;
  final int? amountDue;

  const TripReceipt({
    required this.service,
    required this.status,
    required this.paymentStatus,
    required this.billable,
    required this.waiting,
    this.extraKmCharge = 0,
    this.extraKm = 0,
    this.extraKmRate = 0,
    required this.tip,
    required this.couponDiscount,
    required this.couponCode,
    required this.tolls,
    this.autoToll = 0,
    this.parking = 0,
    this.parkingPlaces = const [],
    required this.cancellationFee,
    required this.cancellationReason,
    required this.cancelledBy,
    required this.stops,
    required this.recordedTotal,
    required this.amountDue,
  });

  static int _n(dynamic v) {
    if (v is num) return v.isFinite ? v.round() : 0;
    return num.tryParse('${v ?? ''}')?.round() ?? 0;
  }

  static int? _nOrNull(dynamic v) {
    if (v is num) return v.isFinite ? v.round() : null;
    return num.tryParse('${v ?? ''}')?.round();
  }

  static String _s(dynamic v) => (v ?? '').toString().trim();

  /// The area names on `parkingLines`, each once, in order.
  static List<String> parkingPlacesOf(Map<String, dynamic> ride) {
    final out = <String>[];
    final list = ride['parkingLines'];
    if (list is! List) return out;
    for (final l in list) {
      final name = l is Map ? _s(l['name']) : '';
      if (name.isNotEmpty && !out.contains(name)) out.add(name);
    }
    return out;
  }

  /// Stop addresses from `stops` (taxi / outstation / rental) and
  /// `deliveryStops` (parcel), as maps or as already-extracted strings.
  static List<String> stopsOf(Map<String, dynamic> ride) {
    final out = <String>[];
    for (final key in const ['stops', 'deliveryStops']) {
      final list = ride[key];
      if (list is! List) continue;
      for (final s in list) {
        final a = s is Map ? _s(s['address']) : _s(s);
        if (a.isNotEmpty) out.add(a);
      }
    }
    return out;
  }

  factory TripReceipt.from(Map<String, dynamic> ride) {
    final service = _s(ride['service']).isEmpty ? 'taxi' : _s(ride['service']);
    final svcFinal = service == 'rental'
        ? _n(ride['finalFare'])
        : service == 'hire_driver'
            ? _n(ride['hireFinalFare'])
            : service == 'delivery'
                ? _n(ride['deliveryFinalFare'])
                : 0;
    return TripReceipt(
      service: service,
      status: _s(ride['status']).toLowerCase(),
      paymentStatus: _s(ride['paymentStatus']).toLowerCase(),
      billable: svcFinal > 0 ? svcFinal : _n(ride['baseFare'] ?? ride['fare']),
      waiting: _n(ride['waitingChargeTotal']),
      extraKmCharge: _n(ride['rtExtraKmCharge']),
      extraKm: _n(ride['rtExtraKm']),
      extraKmRate: _n(ride['rtExtraKmRate']),
      tip: _n(ride['tip']),
      couponDiscount: _n(ride['couponDiscount']),
      couponCode: _s(ride['couponCode']),
      tolls: service == 'outstation' ? _n(ride['tollCharge']) : 0,
      autoToll: _n(ride['autoToll']),
      parking: _n(ride['parkingCharge']),
      parkingPlaces: parkingPlacesOf(ride),
      cancellationFee: _n(ride['cancellationFee']),
      cancellationReason: _s(ride['cancellationReason']),
      cancelledBy: _s(ride['cancelledBy']),
      stops: stopsOf(ride),
      recordedTotal: _n(ride['totalFare'] ?? ride['total']),
      amountDue: _nOrNull(ride['amountDue']),
    );
  }

  bool get isCancelled => status == 'cancelled';
  bool get isCompleted => status == 'completed';
  bool get isPaid => paymentStatus == 'paid';

  /// The fare before the coupon: what the server recorded, else its parts.
  int get gross => recordedTotal > 0 ? recordedTotal : billable + waiting + extraKmCharge + tip + autoToll + parking;

  /// "Extra km (52 km × ₹10)" — the round trip's extra km line (C3).
  String extraKmLabel({bool english = false}) => extraKm > 0 && extraKmRate > 0
      ? localized('Extra km ({km} km × ₹{rate})', english: english, args: {'km': extraKm, 'rate': extraKmRate})
      : localized('Extra km', english: english);

  /// The coupon actually taken off what the rider pays (0 on a rental, whose
  /// fare already has it off).
  int get couponOff {
    if (service == 'rental' || couponDiscount <= 0) return 0;
    return couponDiscount > gross ? gross : couponDiscount;
  }

  /// The trip's total: the fare less the coupon, plus tolls; for a cancelled
  /// trip, its cancellation fee.
  int get total => isCancelled ? cancellationFee : gross - couponOff + tolls;

  /// What the total row says: "Total Paid" only when the server says paid.
  /// [unknown] (English) is used when the record carries no payment status at
  /// all. In the app's language, or in English with [english].
  String totalLabel({String unknown = 'Total', bool english = false}) {
    String t(String s) => localized(s, english: english);
    if (isCancelled) return cancellationFee > 0 ? t('Cancellation fee') : t('Cancelled');
    if (isPaid) return t('Total Paid');
    if (paymentStatus == 'pending') return isCompleted ? t('Amount due') : t('Estimated fare');
    return t(unknown);
  }

  /// The amount on the total row: what is still owed when the trip is
  /// completed but unpaid (amountDue, when the server sent it), else [total].
  int get totalValue {
    if (!isCancelled && isCompleted && paymentStatus == 'pending' && amountDue != null) {
      return amountDue! + tolls;
    }
    return total;
  }

  /// "Cancelled by you · Driver not moving" style line, or '' (in the app's
  /// language; the reason as the record has it).
  String get cancellationLine => cancellationLineIn();

  /// "Parking charges", or "Parking charges (Jaipur Airport)" when the record
  /// names the areas — in the app's language, or in English with [english].
  String parkingLabel({bool english = false}) => parkingPlaces.isEmpty
      ? localized('Parking charges', english: english)
      : localized('Parking charges ({place})', english: english, args: {'place': parkingPlaces.join(', ')});

  /// [cancellationLine], in English with [english] (the PDF).
  String cancellationLineIn({bool english = false}) {
    if (!isCancelled) return '';
    String t(String s) => localized(s, english: english);
    final head = switch (cancelledBy) {
      'rider' || 'user' => t('Cancelled by you'),
      'driver' => t('Cancelled by the driver'),
      'admin' || 'system' => t('Cancelled by Gora'),
      _ => t('Cancelled'),
    };
    return cancellationReason.isEmpty ? head : '$head · $cancellationReason';
  }

  /// Payment line, e.g. "CASH · Paid" / "WALLET · Pending" — in the app's
  /// language, or in English with [english] (the PDF).
  static String paymentLine(String mode, String paymentStatus, {bool english = false}) {
    String t(String s) => localized(s, english: english);
    final m = mode.trim().isEmpty ? 'CASH' : mode.trim().toUpperCase();
    // CASH / WALLET / ONLINE translated; any other mode as it is.
    final shown = t(m);
    final p = paymentStatus.trim().toLowerCase();
    if (p == 'paid') return '$shown · ${t('Paid')}';
    if (p == 'pending') return '$shown · ${t('Pending')}';
    return shown;
  }
}
