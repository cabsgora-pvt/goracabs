import '../../l10n/l10n.dart';
import 'ride_record.dart';

enum FareLineKind {
  /// Part of the fare (adds up to the total).
  charge,
  /// The whole fare.
  total,
  /// Taken out of the fare (Gora's commission).
  deduction,
  /// What the driver keeps.
  earning,
  /// Shown for information, outside the sum (coupon Gora pays back, tolls the
  /// rider paid the driver directly, what an outstation fare includes).
  info,
}

class FareLine {
  final String label;
  final num amount;
  final FareLineKind kind;
  const FareLine(this.label, this.amount, this.kind);
  @override
  String toString() => '$label: $amount ($kind)';
}

/// English (the invoice PDF, whose font has no Devanagari) or the app's language.
String _t(String s, bool en) => en ? s : s.tr;
String _tf(String s, Map<String, Object?> a, bool en) {
  var out = _t(s, en);
  a.forEach((k, v) => out = out.replaceAll('{$k}', '${v ?? ''}'));
  return out;
}

String _n(num v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

/// "Extra km (68 km × ₹15)": an outstation round trip's km above what its
/// fare covered (server lib/round-trip roundTripExtra), or plain "Extra km"
/// when the km or the rate is not known. The ride details, the invoice PDF,
/// the Ride completed screen and the cash screen all word it with this.
String rtExtraKmLabel(num km, num rate, {bool english = false}) => km > 0 && rate > 0
    ? _tf('Extra km ({km} km × ₹{rate})', {'km': _n(km), 'rate': _n(rate)}, english)
    : _t('Extra km', english);

/// The fare of a completed ride line by line, from the server's own figures
/// (lib/settlement figuresFor): the booked fare / package, the service's
/// extras, waiting and tip make the total; Gora's commission comes off it and
/// the rest is the driver's earning. Shared by the ride detail page and the
/// invoice PDF so the two never disagree.
///
/// A cancelled ride has no fare lines, only what was quoted and any
/// cancellation fee ([cancelledLines]).
List<FareLine> fareLinesOf(RideRecord r, {bool english = false}) {
  final en = english;
  if (!r.isCompleted) return cancelledLines(r, english: en);
  final out = <FareLine>[];
  switch (r.service) {
    case 'rental':
      out.add(FareLine(
          r.packageHours > 0
              ? _tf('Rental package ({h} h / {km} km)', {'h': _n(r.packageHours), 'km': _n(r.packageKm)}, en)
              : _t('Rental package', en),
          r.fare,
          FareLineKind.charge));
      if (r.extraHoursCharge > 0) out.add(FareLine(_t('Extra hours', en), r.extraHoursCharge, FareLineKind.charge));
      if (r.extraKmCharge > 0) out.add(FareLine(_t('Extra km', en), r.extraKmCharge, FareLineKind.charge));
      final night = r.raw['nightChargeRental'];
      if (night is num && night > 0) out.add(FareLine(_t('Night charge', en), night, FareLineKind.charge));
    case 'hire_driver':
      out.add(FareLine(
          r.hireHours > 0 ? _tf('Driver for {h} h', {'h': _n(r.hireHours)}, en) : _t('Hire charge', en), r.fare, FareLineKind.charge));
      if (r.hireExtraCharge > 0) out.add(FareLine(_t('Extra hours', en), r.hireExtraCharge, FareLineKind.charge));
      if (r.hireNightCharge > 0) out.add(FareLine(_t('Night charge', en), r.hireNightCharge, FareLineKind.charge));
      if (r.hireFoodCharge > 0) out.add(FareLine(_t('Food allowance', en), r.hireFoodCharge, FareLineKind.charge));
      if (r.hireOvernightCharge > 0) out.add(FareLine(_t('Overnight stay', en), r.hireOvernightCharge, FareLineKind.charge));
    default:
      out.add(FareLine(_t('Ride fare', en), r.billable, FareLineKind.charge));
  }
  if (r.waitingCharge > 0) out.add(FareLine(_t('Waiting charge', en), r.waitingCharge, FareLineKind.charge));
  if (r.rtExtraKmCharge > 0) {
    out.add(FareLine(rtExtraKmLabel(r.rtExtraKm, r.rtExtraKmRate, english: en), r.rtExtraKmCharge, FareLineKind.charge));
  }
  if (r.tip > 0) out.add(FareLine(_t('Tip', en), r.tip, FareLineKind.charge));
  if (r.autoToll > 0) out.add(FareLine(_t('Toll charges (all yours, no commission)', en), r.autoToll, FareLineKind.charge));
  if (r.parking > 0) out.add(FareLine(_t('Parking charges (all yours, no commission)', en), r.parking, FareLineKind.charge));
  out.add(FareLine(_t('Total fare', en), r.totalFare, FareLineKind.total));
  if (r.commission > 0) {
    out.add(FareLine(
        r.commissionPercent > 0
            ? _tf('Gora commission ({p}%)', {'p': _n(r.commissionPercent)}, en)
            : _t('Gora commission', en),
        r.commission,
        FareLineKind.deduction));
  }
  if (r.driverEarning > 0) out.add(FareLine(_t('Your earning', en), r.driverEarning, FareLineKind.earning));
  // Outside the sum.
  if (r.service == 'outstation') {
    if (r.nightHaltCharge > 0) out.add(FareLine(_t('Includes night halt', en), r.nightHaltCharge, FareLineKind.info));
    if (r.emptyReturnCharge > 0) out.add(FareLine(_t('Includes return charge', en), r.emptyReturnCharge, FareLineKind.info));
  }
  if (r.coupon > 0) out.add(FareLine(_t('Rider coupon (Gora pays it to you)', en), r.coupon, FareLineKind.info));
  if (r.tolls > 0) out.add(FareLine(_t('Tolls (rider paid you directly)', en), r.tolls, FareLineKind.info));
  return out;
}

/// What a cancelled ride shows: the fare that was quoted and the
/// cancellation fee the rider was charged (it is not the driver's earning).
/// an3-1223 item 5: the captain's share of that fee
/// (cancellationDriverCredit, credited to the wallet) is "Your earning" —
/// one line, never alongside an older server's driverEarning as well.
List<FareLine> cancelledLines(RideRecord r, {bool english = false}) {
  final en = english;
  final earning = r.cancellationDriverCredit > 0 ? r.cancellationDriverCredit : r.driverEarning;
  return [
      if (r.fare > 0) FareLine(_t('Quoted fare', en), r.fare, FareLineKind.info),
      if (r.cancellationFee > 0) FareLine(_t('Cancellation fee (rider)', en), r.cancellationFee, FareLineKind.info),
      if (earning > 0) FareLine(_t('Your earning', en), earning, FareLineKind.earning),
    ];
}
