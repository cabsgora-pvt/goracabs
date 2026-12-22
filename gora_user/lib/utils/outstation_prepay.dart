// ─────────────────────────────────────────────────────────────────────────────
// What an outstation trip paid at booking (wallet / online) must prepay — the
// server's own arithmetic (goraadmin app/api/rides/book/route.ts), so the app
// never charges a figure the booking then refuses (402 prepaymentRequired:
// the money lands in the wallet and the rider is asked to pay again).
//
// The quoted fare (/fare/estimate `fare`, what the quote token signs) HOLDS
// the admin's toll per km (`toll`) and airport / station parking (`parking`).
// Booking takes both out of the fare before anything else:
//
//   autoToll = max(0, round(toll));   fare = round(quoted − autoToll)  (if > 0)
//   parking  = max(0, round(parking)); fare = round(fare − parking)    (if > 0)
//
// The coupon is validated on THAT fare (evaluatePromo(code, fare): its
// percentage, its cap and its minimum fare), never on the quoted one; and the
// prepayment required is
//
//   max(0, round(fare + tip − couponDiscount + autoToll + parking)).
//
// round is JavaScript's Math.round: a half goes up.
// ─────────────────────────────────────────────────────────────────────────────

/// JavaScript's Math.round (how the server rounds): floor(x + 0.5).
int jsRound(num x) => (x + 0.5).floor();

/// An outstation quote split the way /rides/book books it.
class OutstationBooking {
  /// The fare the ride is booked at — what the coupon is checked against
  /// (POST /promos/preview `fare`).
  final num fare;

  /// The toll per km inside the quote (the ride's `autoToll`).
  final int autoToll;

  /// The airport / station parking inside the quote (`parkingCharge`).
  final int parking;

  const OutstationBooking._(this.fare, this.autoToll, this.parking);

  /// [quotedFare]: the estimate row's `fare`; [toll] / [parking]: the same
  /// row's `toll` / `parking` (0 when it has none).
  factory OutstationBooking.of(num quotedFare, {num toll = 0, num parking = 0}) {
    num fare = quotedFare;
    final t = toll.isFinite ? jsRound(toll) : 0;
    final autoToll = t > 0 ? t : 0;
    if (autoToll > 0) fare = jsRound(fare - autoToll);
    final p = parking.isFinite ? jsRound(parking) : 0;
    final park = p > 0 ? p : 0;
    if (park > 0) fare = jsRound(fare - park);
    return OutstationBooking._(fare, autoToll, park);
  }

  /// What must be paid at booking with the server's [couponDiscount] (0: no
  /// coupon) and [tip] — exactly the booking's `required`.
  int prepay({num couponDiscount = 0, num tip = 0}) {
    final due = jsRound(fare + tip - couponDiscount + autoToll + parking);
    return due < 0 ? 0 : due;
  }
}

/// The toll per km inside one /fare/estimate vehicle row: its `toll`, else
/// its breakdown's (0 when neither).
num quoteTollOf(dynamic row) => _inQuote(row, 'toll');

/// The airport / station parking inside one /fare/estimate vehicle row: its
/// `parking`, else its breakdown's (0 when neither).
num quoteParkingOf(dynamic row) => _inQuote(row, 'parking');

num _inQuote(dynamic row, String key) {
  if (row is! Map) return 0;
  num? v(dynamic x) => x is num && x.isFinite && x > 0 ? x : null;
  final bk = row['breakdown'];
  return v(row[key]) ?? (bk is Map ? v(bk[key]) : null) ?? 0;
}
