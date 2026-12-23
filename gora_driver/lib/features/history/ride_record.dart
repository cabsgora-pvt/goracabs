import '../../l10n/l10n.dart';
import '../../models/models.dart';
import '../../utils/format_minutes.dart';

/// How a past ride ended, for the status chip and the filters.
enum RideOutcome {
  completed,
  /// Completed, but ended well away from the drop (outstation ended > 10 km
  /// from where it should finish, or the server flagged it ended early).
  endedEarly,
  /// A parcel that came back to the sender instead of being delivered.
  returned,
  cancelledByRider,
  cancelledByDriver,
  /// Cancelled by Gora: no driver found, the driver unreachable, an admin …
  cancelledBySystem,
  /// The rider did not turn up at the pickup.
  noShow,
  /// Cancelled while the ride was already under way.
  stopped,
}

/// One ride from the driver's history (GET /rides/driver/history, or the
/// `range.rides` of GET /rides/driver/earnings): every field the ride list,
/// the ride detail page and the invoice show. Money is as the server recorded
/// it on the ride — nothing here recomputes a fare.
class RideRecord {
  final Map<String, dynamic> raw;
  RideRecord(Map<String, dynamic> raw) : raw = Map.unmodifiable(raw);

  // ── typed reads ────────────────────────────────────────────────────────────
  String _s(String k) => (raw[k] ?? '').toString().trim();
  num _n(String k) {
    final v = raw[k];
    if (v is num) return v;
    return num.tryParse('${v ?? ''}'.replaceAll(RegExp(r'[^0-9.\-]'), '')) ?? 0;
  }
  DateTime? _t(String k) => DateTime.tryParse(_s(k));

  String get id => _s('_id').isNotEmpty ? _s('_id') : _s('id');
  String get status => _s('status');
  bool get isCompleted => status == 'completed';
  bool get isCancelled => status == 'cancelled';
  String get service => _s('service').isEmpty ? 'taxi' : _s('service');
  String get vehicleType => _s('vehicleType');
  String get tripType => _s('tripType').isEmpty ? 'one_way' : _s('tripType');
  bool get isRoundTrip => tripType == 'round_trip';
  String get cityFrom => _s('cityFrom');
  String get cityTo => _s('cityTo');
  int get passengers => _n('numPassengers').toInt();
  String get riderName => riderNameIn();
  String riderNameIn({bool english = false}) => _s('riderName').isNotEmpty ? _s('riderName') : _tx('Rider', english);
  String get passengerName => _s('bookingFor') == 'other' ? _s('passengerName') : '';
  String get riderPhotoUrl => _s('riderProfilePicUrl');
  String get pickup => _s('pickupAddress');
  String get drop => _s('dropAddress');
  num get distanceKm => _n('actualDistance') > 0 && service == 'outstation' ? _n('actualDistance') : _n('distance');
  int get durationMin => _n('duration').round();
  num get rating => _n('riderRating');
  String get paymentMode => _s('paymentMode').isEmpty ? 'cash' : _s('paymentMode');
  String get paymentStatus => _s('paymentStatus');

  DateTime? get createdAt => _t('createdAt');
  DateTime? get acceptedAt => _t('acceptedAt');
  DateTime? get startedAt => _t('startedAt') ?? _t('rentalStartedAt') ?? _t('hireStartedAt');
  DateTime? get completedAt => _t('completedAt');
  DateTime? get scheduledAt => _t('scheduledAt') ?? _t('departureAt');
  DateTime? get cancelledAt => isCancelled ? _t('updatedAt') : null;
  /// When the ride happened: completed rides by completion, others by booking.
  DateTime? get when => (isCompleted ? completedAt : null) ?? createdAt;

  // money
  num get fare => _n('fare');
  num get tip => _n('tip');
  num get waitingCharge => _n('waitingChargeTotal');
  /// Batch C3: an outstation round trip's km above what its fare covered,
  /// billed at the end (server: lib/round-trip roundTripExtra).
  num get rtExtraKmCharge => _n('rtExtraKmCharge');
  num get rtExtraKm => _n('rtExtraKm');
  num get rtExtraKmRate => _n('rtExtraKmRate');
  num get tolls => _n('tollCharge');
  /// Toll per km the admin set (server lib/toll): part of the total, no
  /// commission on it, all of it the driver's.
  num get autoToll => _n('autoToll');
  /// Airport / station parking (server lib/parking): part of the total, no
  /// commission on it, all of it the driver's.
  num get parking => _n('parkingCharge');
  num get coupon => service == 'rental' ? 0 : _n('couponDiscount');
  num get commission => _n('commissionAmount');
  num get commissionPercent => _n('commissionPercent');
  num get driverEarning => _n('driverEarning');
  num get cancellationFee => _n('cancellationFee');
  /// an3-1223 item 5: the captain's share of a cancellation fee the rider
  /// paid (server lib/cancel-fee: the fee less Gora's commission, credited
  /// to the wallet). 0 when none.
  num get cancellationDriverCredit => _n('cancellationDriverCredit');
  /// What a cancelled ride earned the captain: the cancellation credit, else
  /// the ride's own driverEarning (an older server); 0 for any other ride.
  num get cancelEarning {
    if (!isCancelled) return 0;
    return cancellationDriverCredit > 0 ? cancellationDriverCredit : driverEarning;
  }
  num get amountDue => _n('amountDue');
  /// The ride's own final amount for rental / hire / parcel (with extras).
  num get serviceFinal => switch (service) {
        'rental' => _n('finalFare'),
        'hire_driver' => _n('hireFinalFare'),
        'delivery' => _n('deliveryFinalFare'),
        _ => 0,
      };
  /// What the ride is billed at before waiting and tip.
  num get billable => serviceFinal > 0 ? serviceFinal : fare;
  /// The whole fare: the server's totalFare, else billable + waiting + tip.
  num get totalFare => _n('totalFare') > 0 ? _n('totalFare') : billable + waitingCharge + rtExtraKmCharge + tip + autoToll + parking;
  bool get earningPending =>
      isCompleted && paymentMode == 'online' && paymentStatus.isNotEmpty && paymentStatus != 'paid';
  bool get switchedToCash => raw['paymentSwitchedToCash'] == true;

  // service specifics
  num get nightHaltCharge => _n('nightHaltCharge');
  num get emptyReturnCharge => _n('emptyReturnCharge');
  num get endedAwayKm => _n('endedAwayKm');
  num get packageHours => _n('packageHours');
  num get packageKm => _n('packageKm');
  num get actualHours => _n('actualHours');
  num get actualKm => _n('actualKm');
  num get extraHoursCharge => _n('extraHoursCharge');
  num get extraKmCharge => _n('extraKmCharge');
  num get hireHours => _n('hireTotalHours');
  num get hireActualHours => _n('hireActualHours');
  num get hirePerHour => _n('hirePerHour');
  num get hireExtraCharge => _n('hireExtraCharge');
  /// A hire's extras once it ended: night driving, the driver's food
  /// allowance (per day), an overnight stay. 0 / missing on older rides.
  num get hireNightCharge => _n('hireNightCharge');
  num get hireFoodCharge => _n('hireFoodCharge');
  num get hireOvernightCharge => _n('hireOvernightCharge');
  String get transmission => _s('transmission');
  String get senderName => _s('senderName');
  String get receiverName => _s('receiverName');
  String get itemType => _s('itemType');
  num get weightKg => _n('weightKg');
  String get deliveryPhase => _s('deliveryPhase');
  String get failReason => _s('failReason');
  num get codCollected => _n('codCollected');
  String get cancelledBy => _s('cancelledBy');
  String get cancelReasonRaw => _s('cancellationReason');
  String get cancelledFrom => _s('cancelledFromStatus');

  /// Every stop between pickup and drop, in order (multi-stop, outstation
  /// stops, parcel drops, rental stops).
  List<String> get stops {
    final out = <String>[];
    for (final k in const ['stops', 'multiStops', 'deliveryStops', 'rentalStops']) {
      final l = raw[k];
      if (l is! List) continue;
      for (final s in l) {
        if (s is Map) {
          final a = (s['address'] ?? '').toString().trim();
          if (a.isNotEmpty && a != drop) out.add(a);
        }
      }
    }
    return out;
  }

  // ── how it ended ───────────────────────────────────────────────────────────
  static final _noShowRe = RegExp(r"no[\s_-]?show|did\s?n[o']?t\s+(come|show|turn)|not\s+at\s+(the\s+)?pickup|not\s+reachable\s+at\s+pickup",
      caseSensitive: false);

  RideOutcome get outcome {
    if (isCompleted) {
      if (service == 'delivery' && (deliveryPhase == 'returned' || deliveryPhase == 'failed')) return RideOutcome.returned;
      if (endedAwayKm > 0 || raw['endedEarly'] == true || raw['endedEarlyAt'] != null) return RideOutcome.endedEarly;
      return RideOutcome.completed;
    }
    if (_noShowRe.hasMatch(cancelReasonRaw) || raw['noShow'] == true) return RideOutcome.noShow;
    if (cancelledFrom == 'ongoing') return RideOutcome.stopped;
    switch (cancelledBy) {
      case 'rider':
      case 'user':
        return RideOutcome.cancelledByRider;
      case 'driver':
        return RideOutcome.cancelledByDriver;
      default:
        return RideOutcome.cancelledBySystem;
    }
  }

  /// The status chip text.
  String get outcomeLabel => switch (outcome) {
        RideOutcome.completed => 'Completed'.tr,
        RideOutcome.endedEarly => 'Ended early'.tr,
        RideOutcome.returned => 'Returned to sender'.tr,
        RideOutcome.cancelledByRider => 'Cancelled by rider'.tr,
        RideOutcome.cancelledByDriver => 'Cancelled by you'.tr,
        RideOutcome.cancelledBySystem => cancelledBy == 'admin' ? 'Cancelled by Gora'.tr : 'Cancelled by system'.tr,
        RideOutcome.noShow => 'Rider no-show'.tr,
        RideOutcome.stopped => 'Stopped mid-ride'.tr,
      };

  /// The reason in words ('' when none was recorded).
  String get cancelReason {
    final r = cancelReasonRaw;
    if (r.isEmpty) return '';
    const codes = {
      'no_driver_found': 'No driver was found',
      'no_driver': 'No driver was found',
      'driver_unreachable': 'Driver could not be reached',
      'face_verification_failed': 'Face check failed',
      'rider_no_show': 'Rider did not come to the pickup',
      'no_show': 'Rider did not come to the pickup',
    };
    final known = codes[r.toLowerCase()];
    if (known != null) return known.tr;
    // A snake_case code the app does not know: readable words.
    if (RegExp(r'^[a-z]+(_[a-z]+)+$').hasMatch(r)) {
      final w = r.replaceAll('_', ' ');
      return w[0].toUpperCase() + w.substring(1);
    }
    return r;
  }

  /// "Taxi", "Outstation · Two-way", "Parcel", "Rental", "Hire a driver".
  String get serviceLabel => serviceLabelIn();
  String serviceLabelIn({bool english = false}) => switch (service) {
        'outstation' => '${_tx('Outstation', english)} · ${isRoundTrip ? _tx('Two-way', english) : _tx('One way', english)}',
        'rental' => _tx('Rental', english),
        'delivery' => _tx('Parcel', english),
        'hire_driver' => _tx('Hire a driver', english),
        _ => _tx('Taxi', english),
      };

  String get paymentLabel => paymentLabelIn();
  String paymentLabelIn({bool english = false}) => switch (paymentMode) {
        'online' => _tx('Online', english),
        'wallet' => _tx('Wallet', english),
        _ => _tx('Cash', english),
      };

  /// The older list / detail model, for code that still takes it.
  TripModel toTripModel() => TripModel(
        id: id,
        userName: riderName,
        pickupAddress: pickup,
        dropAddress: drop,
        distance: '${_fmtNum(distanceKm)} km',
        fare: '₹ ${_fmtNum(totalFare)}',
        date: fmtDateTime(when),
        status: status,
        paymentMode: paymentMode,
        duration: formatMinutes(durationMin),
        rating: rating.toDouble(),
        userProfilePicUrl: riderPhotoUrl,
        service: service,
        vehicleType: vehicleType,
        tripType: tripType,
        cityFrom: cityFrom,
        cityTo: cityTo,
        numPassengers: passengers,
        driverEarning: driverEarning,
        commission: commission,
        paymentStatus: paymentStatus,
      );

  /// A record from the older model (screens / tests that only have that).
  factory RideRecord.fromTripModel(TripModel t) {
    num parse(String s) => num.tryParse(s.replaceAll(RegExp(r'[^0-9.\-]'), '')) ?? 0;
    return RideRecord({
      '_id': t.id,
      'status': t.status,
      'service': t.service,
      'vehicleType': t.vehicleType,
      'tripType': t.tripType,
      'cityFrom': t.cityFrom,
      'cityTo': t.cityTo,
      'numPassengers': t.numPassengers,
      'riderName': t.userName,
      'riderProfilePicUrl': t.userProfilePicUrl,
      'pickupAddress': t.pickupAddress,
      'dropAddress': t.dropAddress,
      'distance': parse(t.distance),
      'duration': parse(t.duration),
      'fare': parse(t.fare),
      'totalFare': parse(t.fare),
      'driverEarning': t.driverEarning,
      'commissionAmount': t.commission,
      'paymentMode': t.paymentMode,
      'paymentStatus': t.paymentStatus,
      'riderRating': t.rating,
      '_dateText': t.date,
    });
  }

  /// The date line for lists: "27 Nov 2026, 14:05" (local time).
  String get dateText {
    final pre = _s('_dateText');
    if (pre.isNotEmpty && when == null) return pre;
    return fmtDateTime(when);
  }
}

/// English (the invoice PDF) or the app's language.
String _tx(String s, bool english) => english ? s : s.tr;

String _fmtNum(num v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

/// ₹ with no paise when whole: 120 → "₹120", 120.5 → "₹120.50".
String rupees(num v) => '₹${v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2)}';

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "27 Nov 2026, 14:05" in the phone's time; '' for null.
String fmtDateTime(DateTime? t, {bool english = false}) {
  if (t == null) return '';
  final d = t.toLocal();
  return '${d.day} ${_tx(_months[d.month - 1], english)} ${d.year}, ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

/// "27 Nov 2026"; '' for null.
String fmtDate(DateTime? t) {
  if (t == null) return '';
  final d = t.toLocal();
  return '${d.day} ${_months[d.month - 1].tr} ${d.year}';
}

/// "14:05"; '' for null.
String fmtTime(DateTime? t) {
  if (t == null) return '';
  final d = t.toLocal();
  return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

/// Month short name (translated) for 1..12.
String monthShort(int m) => _months[(m - 1).clamp(0, 11)].tr;

/// The parsed `rides` of a history / earnings reply.
List<RideRecord> rideRecordsFrom(Object? list) => list is List
    ? list.whereType<Map>().map((m) => RideRecord(Map<String, dynamic>.from(m))).toList()
    : <RideRecord>[];
