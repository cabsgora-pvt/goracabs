// All models in one file for simplicity
import '../config/app_config.dart';

class DriverModel {
  final String id, name, phone, email, profilePic, vehicleNumber, vehicleModel, vehicleType, rating, totalRides, status;
  final double walletBalance;
  final bool isOnline, isApproved;

  const DriverModel({
    required this.id, required this.name, required this.phone, required this.email,
    required this.profilePic, required this.vehicleNumber, required this.vehicleModel,
    required this.vehicleType, required this.rating, required this.totalRides,
    required this.status, required this.walletBalance, required this.isOnline, required this.isApproved,
  });

  // Shared shape of the `driver` map returned by GET /auth/driver/profile and
  // POST /auth/driver/verify-otp — kept in one place so the two call sites
  // (session check, home load) can't drift apart.
  factory DriverModel.fromApi(Map<String, dynamic> d) => DriverModel(
    id: d['_id'] as String? ?? '',
    name: d['name'] as String? ?? '',
    phone: d['phone'] as String? ?? '',
    email: d['email'] as String? ?? '',
    profilePic: d['profilePicUrl'] as String? ?? '',
    vehicleNumber: d['vehicleRegistrationNumber'] as String? ?? d['vehicleNumber'] as String? ?? '',
    vehicleModel: d['vehicleModel'] as String? ?? '',
    vehicleType: d['selectedVehicleTypeName'] as String? ?? d['vehicleType'] as String? ?? '',
    rating: d['rating']?.toString() ?? '0',
    totalRides: d['totalRides']?.toString() ?? '0',
    status: d['status'] as String? ?? 'pending',
    walletBalance: (d['walletBalance'] as num?)?.toDouble() ?? 0.0,
    isOnline: d['isOnline'] as bool? ?? false,
    isApproved: (d['status'] as String?) == 'approved',
  );
}

/// What a request shows as money: the driver's own part (never the rider's
/// price), with the tip, the toll and airport / station parking on top of it.
/// Shared by the request card and the background heads-up alert so both say
/// the same figure.
///
/// With the server's estimate (fare - commission + tip + toll + parking) the
/// tip, the toll and the parking are taken out of it and shown beside it; from
/// a server without an estimate: the ride fare, with the same extras.
({num headline, bool estimated, num tip, num toll, num parking}) requestMoneyOf(RideRequestModel r) {
  final tip = r.tipAmount > 0 ? r.tipAmount : 0;
  final toll = r.autoToll > 0 ? r.autoToll : 0;
  final parking = r.parkingCharge > 0 ? r.parkingCharge : 0;
  final est = r.estDriverEarning;
  if (est != null) {
    final own = est - tip - toll - parking;
    return (headline: own > 0 ? own : 0, estimated: true, tip: tip, toll: toll, parking: parking);
  }
  final fare = r.baseFare > 0 ? r.baseFare : (r.totalFareValue - tip - toll - parking);
  return (headline: fare > 0 ? fare : 0, estimated: false, tip: tip, toll: toll, parking: parking);
}

/// The area names on a ride's `parkingLines`, each once, in order.
List<String> parkingPlacesOf(dynamic lines) {
  final out = <String>[];
  if (lines is! List) return out;
  for (final l in lines) {
    final name = l is Map ? (l['name'] ?? '').toString().trim() : '';
    if (name.isNotEmpty && !out.contains(name)) out.add(name);
  }
  return out;
}

class RideRequestModel {
  final String id, userName, userPhone, userRating, pickupAddress, dropAddress, distance, fare, eta, rideType;
  /// Where the pickup and the drop are; null when the server sent none (or
  /// 0,0). Unknown stays unknown: nothing is drawn or measured for it. A
  /// ride with no coordinates used to be placed in Ahmedabad.
  final double? pickupLat, pickupLng, dropLat, dropLng;
  final String userProfilePicUrl;
  // When this request was offered exclusively to this driver, the moment that
  // offer lapses. The request card counts down to THIS instead of a hardcoded
  // guess, so the ring can no longer expire while the server still holds the
  // offer open (or linger after it has moved on).
  final DateTime? offerExpiresAt;
  /// True when the server's current offer for this ride is addressed to this
  /// driver (feed field offeredToMe). Used to tell a genuine re-offer apart
  /// from a request whose countdown already ran out here.
  final bool offeredToMe;
  /// Server-side ride status ('accepted' | 'arrived' | 'ongoing' | ...). Empty for
  /// a request not yet accepted. Lets a resumed screen start at the right step
  /// instead of always at "arrive".
  final String status;
  /// Server-computed seconds the driver has already waited at pickup, or null
  /// when not waiting. Seeds the resumed waiting timer without trusting the
  /// phone's clock.
  final int? waitingSec;
  // Outstation extras — empty for taxi rides
  final String service;       // 'taxi' | 'outstation' | ...
  final String tripType;      // 'one_way' | 'round_trip'
  final String cityFrom;
  final String cityTo;
  final String departureAt;   // ISO string from backend; '' if not scheduled
  final String returnAt;      // ISO string from backend; '' if not round trip
  final int numPassengers;    // 0 if not provided
  // Rental extras
  final int packageHours;
  final int packageKm;
  // Hire extras
  final int hireTotalHours;
  final String transmission;
  // Delivery extras
  final String senderName, senderPhone, receiverName, receiverPhone, itemType;
  final double weightKg;
  final String packageSize;
  final bool isFragile;
  final double codAmount;
  final List<String> parcelPhotos;
  // Multi-stop (in-city A→B→C)
  final List<Map<String, dynamic>> stops;
  // Payment + fare details (numeric, for display)
  final String paymentMode;      // 'cash' | 'wallet' | 'online'
  final num baseFare;            // fare before tip
  final num tipAmount;           // tip added by rider
  final num totalFareValue;      // fare + tip (numeric)
  /// Toll per km the admin set (server lib/toll), already in the rider's
  /// price; while > 0 the driver does not add tolls by hand.
  final num autoToll;
  /// Airport / station parking (server lib/parking), already in the rider's
  /// price: all the driver's, no commission. 0 when none.
  final num parkingCharge;
  /// Where it was charged ("Jaipur Airport"), each area once.
  final List<String> parkingPlaces;
  final num distanceKm;          // trip road distance (km, numeric)
  final num pickupDistanceKm;    // driver → pickup distance (km); 0 if backend omits it
  final int durationMin;         // road duration (min)
  final String routePolyline;    // encoded polyline (pickup→drop)
  // Hire schedule (start/end ISO strings)
  final String hireStartAt, hireEndAt;
  /// When a booked-ahead ride is due (feed field scheduledAt); null for "now".
  final DateTime? scheduledAt;
  /// 5 wrong pickup / drop OTPs were tried: the code is locked until support
  /// unlocks it (from /rides/driver/active).
  final bool otpLocked, dropOtpLocked;
  /// Where an in-progress job had got to, as the server last saw it. Default
  /// (nothing started) for a request that has not begun.
  final RideProgress progress;
  /// The rider's real rating (feed riderRating), 0 when they have none yet.
  /// [userRating] shows "5.0" for a rider with no rating; this does not.
  final double riderRating;
  /// What the driver would keep if they accepted: fare + tip − commission,
  /// worked out by the server's own commission rule (feed estDriverEarning).
  /// An estimate — the bill is settled at the end. Null on an older server.
  final num? estDriverEarning;
  /// 'self' (the rider travels) or 'other' (the rider booked for someone
  /// else — feed/active field bookingFor).
  final String bookingFor;
  /// Who the driver picks up when [bookingFor] is 'other'; '' otherwise.
  final String passengerName;
  /// The passenger's phone (only from /rides/driver/active, only for 'other').
  final String passengerPhone;
  /// The vehicle type the rider booked, exactly as sent ('' when the server
  /// sent none — unlike [rideType], which then falls back to 'taxi'). A
  /// higher-tier driver who takes lower-tier rides gets ones booked for a
  /// type other than their own (see lowerTierRideLabel).
  final String vehicleTypeName;
  /// What the rider asked for, by name ("Pet friendly", "Extra luggage") —
  /// /rides/driver/active `preferences` (v1.8). Empty when none / older server.
  final List<String> preferences;
  /// An outstation two-way booking: how many days, and the least km billed
  /// (feed rtDays / rtMinKm); 0 when the server sent none.
  final num rtDays, rtMinKm;
  /// When the request was made (feed createdAt); the request list shows the
  /// newest on top. Null when the server sent none.
  final DateTime? createdAt;

  /// The rider booked this trip for someone else and named them.
  bool get isForOther => bookingFor == 'other' && passengerName.trim().isNotEmpty;

  /// The name to greet at pickup: the passenger when booked for someone else.
  String get travellerName => isForOther ? passengerName.trim() : userName;

  /// The number the Call button rings: the passenger's when booked for someone
  /// else and the server sent it, else the rider's.
  String get callPhone =>
      (bookingFor == 'other' && passengerPhone.trim().isNotEmpty) ? passengerPhone.trim() : userPhone;

  const RideRequestModel({
    required this.id, required this.userName, required this.userPhone, required this.userRating,
    required this.pickupAddress, required this.dropAddress, required this.distance,
    required this.fare, required this.eta, required this.rideType,
    required this.pickupLat, required this.pickupLng, required this.dropLat, required this.dropLng,
    this.userProfilePicUrl = '',
    this.paymentMode = 'cash',
    this.baseFare = 0,
    this.tipAmount = 0,
    this.totalFareValue = 0,
    this.autoToll = 0,
    this.parkingCharge = 0,
    this.parkingPlaces = const [],
    this.distanceKm = 0,
    this.pickupDistanceKm = 0,
    this.durationMin = 0,
    this.routePolyline = '',
    this.hireStartAt = '',
    this.hireEndAt = '',
    this.scheduledAt,
    this.otpLocked = false,
    this.dropOtpLocked = false,
    this.service = 'taxi',
    this.tripType = 'one_way',
    this.cityFrom = '',
    this.cityTo = '',
    this.departureAt = '',
    this.returnAt = '',
    this.numPassengers = 0,
    this.offerExpiresAt,
    this.offeredToMe = false,
    this.status = '',
    this.waitingSec,
    this.packageHours = 0,
    this.packageKm = 0,
    this.hireTotalHours = 0,
    this.transmission = '',
    this.senderName = '', this.senderPhone = '', this.receiverName = '', this.receiverPhone = '', this.itemType = '',
    this.weightKg = 0,
    this.packageSize = '', this.isFragile = false, this.codAmount = 0, this.parcelPhotos = const [],
    this.stops = const [],
    this.progress = const RideProgress(),
    this.riderRating = 0,
    this.estDriverEarning,
    this.bookingFor = 'self',
    this.passengerName = '',
    this.passengerPhone = '',
    this.vehicleTypeName = '',
    this.preferences = const [],
    this.rtDays = 0,
    this.rtMinKm = 0,
    this.createdAt,
  });

  /// The same ride, paid by [mode] — the rider changed how they pay while
  /// the ride was open (the trip screen re-reads the ride and keeps up).
  RideRequestModel withPaymentMode(String mode) => mode == paymentMode
      ? this
      : RideRequestModel(
        id: id,
        userName: userName,
        userPhone: userPhone,
        userRating: userRating,
        pickupAddress: pickupAddress,
        dropAddress: dropAddress,
        distance: distance,
        fare: fare,
        eta: eta,
        rideType: rideType,
        pickupLat: pickupLat,
        pickupLng: pickupLng,
        dropLat: dropLat,
        dropLng: dropLng,
        userProfilePicUrl: userProfilePicUrl,
        paymentMode: mode,
        baseFare: baseFare,
        tipAmount: tipAmount,
        totalFareValue: totalFareValue,
        autoToll: autoToll,
        parkingCharge: parkingCharge,
        parkingPlaces: parkingPlaces,
        distanceKm: distanceKm,
        pickupDistanceKm: pickupDistanceKm,
        durationMin: durationMin,
        routePolyline: routePolyline,
        hireStartAt: hireStartAt,
        hireEndAt: hireEndAt,
        scheduledAt: scheduledAt,
        otpLocked: otpLocked,
        dropOtpLocked: dropOtpLocked,
        service: service,
        tripType: tripType,
        cityFrom: cityFrom,
        cityTo: cityTo,
        departureAt: departureAt,
        returnAt: returnAt,
        numPassengers: numPassengers,
        offerExpiresAt: offerExpiresAt,
        offeredToMe: offeredToMe,
        status: status,
        waitingSec: waitingSec,
        packageHours: packageHours,
        packageKm: packageKm,
        hireTotalHours: hireTotalHours,
        transmission: transmission,
        senderName: senderName,
        senderPhone: senderPhone,
        receiverName: receiverName,
        receiverPhone: receiverPhone,
        itemType: itemType,
        weightKg: weightKg,
        packageSize: packageSize,
        isFragile: isFragile,
        codAmount: codAmount,
        parcelPhotos: parcelPhotos,
        stops: stops,
        progress: progress,
        riderRating: riderRating,
        estDriverEarning: estDriverEarning,
        bookingFor: bookingFor,
        passengerName: passengerName,
        passengerPhone: passengerPhone,
        vehicleTypeName: vehicleTypeName,
        preferences: preferences,
        rtDays: rtDays,
        rtMinKm: rtMinKm,
        createdAt: createdAt,
        );

  // Build a request model from a pending-request JSON row (backend /rides/driver/pending)
  factory RideRequestModel.fromJson(Map<String, dynamic> r) {
    final num fare = (r['fare'] as num?) ?? 0;
    final num tip = (r['tip'] as num?) ?? 0;
    final num total = (r['totalFare'] as num?) ?? (fare + tip);
    final ratingNum = r['riderRating'];
    final ratingStr = ratingNum is num && ratingNum > 0 ? ratingNum.toStringAsFixed(1) : '5.0';
    final picRaw = (r['riderProfilePicUrl'] ?? '').toString();
    final picUrl = picRaw.isEmpty ? '' : AppConfig.imageUrl(picRaw);
    final pickup = latLngOf(r['pickupLat'], r['pickupLng']);
    final drop = latLngOf(r['dropLat'], r['dropLng']);
    return RideRequestModel(
      id: r['id']?.toString() ?? '',
      userName: (r['riderName'] ?? 'Rider').toString(),
      userPhone: (r['riderPhone'] ?? '').toString(),
      userRating: ratingStr,
      userProfilePicUrl: picUrl,
      pickupAddress: (r['pickupAddress'] ?? '').toString(),
      dropAddress: (r['dropAddress'] ?? '').toString(),
      distance: '${r['distance'] ?? 0} km',
      fare: '₹ $total',
      // Arrival ETA = this driver → pickup (server-computed, ETA-ranked feed).
      // This used to show r['duration'], which is the pickup→drop TRIP time,
      // with a made-up default of 4 min.
      eta: r['pickupEtaMin'] != null ? '${r['pickupEtaMin']} min' : '—',
      rideType: (r['vehicleType'] ?? 'taxi').toString(),
      pickupLat: pickup?.$1, pickupLng: pickup?.$2,
      dropLat: drop?.$1, dropLng: drop?.$2,
      service: (r['service'] ?? 'taxi').toString(),
      tripType: (r['tripType'] ?? 'one_way').toString(),
      cityFrom: (r['cityFrom'] ?? '').toString(),
      cityTo: (r['cityTo'] ?? '').toString(),
      departureAt: (r['departureAt'] ?? '').toString(),
      returnAt: (r['returnAt'] ?? '').toString(),
      numPassengers: (r['numPassengers'] as num?)?.toInt() ?? 0,
      packageHours: (r['packageHours'] as num?)?.toInt() ?? 0,
      packageKm: (r['packageKm'] as num?)?.toInt() ?? 0,
      hireTotalHours: (r['hireTotalHours'] as num?)?.toInt() ?? 0,
      transmission: (r['transmission'] ?? '').toString(),
      senderName: (r['senderName'] ?? '').toString(), senderPhone: (r['senderPhone'] ?? '').toString(),
      receiverName: (r['receiverName'] ?? '').toString(), receiverPhone: (r['receiverPhone'] ?? '').toString(),
      itemType: (r['itemType'] ?? '').toString(), weightKg: (r['weightKg'] as num?)?.toDouble() ?? 0,
      packageSize: (r['packageSize'] ?? '').toString(), isFragile: (r['isFragile'] as bool?) ?? false,
      codAmount: (r['codAmount'] as num?)?.toDouble() ?? 0,
      parcelPhotos: ((r['parcelPhotos'] as List?) ?? []).map((e) => e.toString()).toList(),
      stops: ((r['stops'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList(),
      paymentMode: (r['paymentMode'] ?? 'cash').toString(),
      baseFare: fare,
      tipAmount: tip,
      totalFareValue: total,
      autoToll: (r['autoToll'] as num?) ?? 0,
      parkingCharge: (r['parkingCharge'] as num?) ?? 0,
      parkingPlaces: parkingPlacesOf(r['parkingLines']),
      distanceKm: (r['distance'] as num?) ?? 0,
      pickupDistanceKm: (r['pickupDistance'] as num?) ?? 0,
      offerExpiresAt: DateTime.tryParse((r['offerExpiresAt'] ?? '').toString())?.toLocal(),
      offeredToMe: r['offeredToMe'] == true,
      status: (r['status'] ?? '').toString(),
      waitingSec: (r['waitingSec'] as num?)?.toInt(),
      durationMin: (r['duration'] as num?)?.toInt() ?? 0,
      routePolyline: (r['routePolyline'] ?? '').toString(),
      hireStartAt: (r['hireStartAt'] ?? '').toString(),
      hireEndAt: (r['hireEndAt'] ?? '').toString(),
      scheduledAt: DateTime.tryParse((r['scheduledAt'] ?? '').toString())?.toLocal(),
      otpLocked: r['otpLocked'] == true,
      dropOtpLocked: r['dropOtpLocked'] == true,
      progress: RideProgress.fromJson(r),
      riderRating: ratingNum is num && ratingNum > 0 ? ratingNum.toDouble() : 0,
      estDriverEarning: r['estDriverEarning'] is num
          ? r['estDriverEarning'] as num
          : (r['estEarning'] is num ? r['estEarning'] as num : null),
      bookingFor: r['bookingFor'] == 'other' ? 'other' : 'self',
      passengerName: r['bookingFor'] == 'other' ? (r['passengerName'] ?? '').toString() : '',
      passengerPhone: r['bookingFor'] == 'other' ? (r['passengerPhone'] ?? '').toString() : '',
      vehicleTypeName: (r['vehicleType'] ?? '').toString().trim(),
      preferences: preferenceNamesOf(r['preferences']),
      rtDays: r['rtDays'] is num ? r['rtDays'] as num : 0,
      rtMinKm: r['rtMinKm'] is num ? r['rtMinKm'] as num : 0,
      createdAt: DateTime.tryParse((r['createdAt'] ?? '').toString())?.toLocal(),
    );
  }

  /// Whether the pickup / drop point is known.
  bool get hasPickupPoint => pickupLat != null && pickupLng != null;
  bool get hasDropPoint => dropLat != null && dropLng != null;

  /// The names of a ride's preferences: {key, name} maps from /active, or bare
  /// keys ("extra_luggage" → "Extra luggage") from anything older.
  static List<String> preferenceNamesOf(dynamic v) {
    if (v is! List) return const [];
    final out = <String>[];
    for (final e in v) {
      String name = '';
      if (e is Map) {
        name = (e['name'] ?? e['key'] ?? '').toString().trim();
      } else if (e != null) {
        final k = e.toString().trim().replaceAll('_', ' ');
        name = k.isEmpty ? '' : k[0].toUpperCase() + k.substring(1);
      }
      if (name.isNotEmpty && !out.contains(name)) out.add(name);
    }
    return out;
  }

  /// When this job is due: the latest of scheduledAt, departureAt (outstation
  /// / rental) and hireStartAt — the server's own rule (lib/dispatch
  /// rideDueAt). Null when none is set (a ride for now).
  DateTime? get dueAt {
    DateTime? best = scheduledAt;
    for (final s in [departureAt, hireStartAt]) {
      final t = DateTime.tryParse(s)?.toLocal();
      if (t != null && (best == null || t.isAfter(best))) best = t;
    }
    return best;
  }
}

/// A usable (lat, lng) from a server reply, or null: missing, not a number,
/// out of range, or 0,0 (which the server never means as a real place).
(double, double)? latLngOf(Object? lat, Object? lng) {
  double? n(Object? v) => v is num ? v.toDouble() : (v is String ? double.tryParse(v.trim()) : null);
  final a = n(lat), b = n(lng);
  if (a == null || b == null || !a.isFinite || !b.isFinite) return null;
  if (a.abs() > 90 || b.abs() > 180 || (a == 0 && b == 0)) return null;
  return (a, b);
}

/// How long before its due time an accepted booking makes the driver busy —
/// the server's BUSY.ACCEPTED_DUE_WITHIN_MIN (lib/dispatch). Until then it is
/// an upcoming trip: the driver keeps taking other requests, and the trip
/// screen does not open.
const upcomingTripLead = Duration(minutes: 60);

/// True while an accepted job is still too far off to start ([upcomingTripLead]).
bool isUpcomingTrip(DateTime? dueAt, {DateTime? now}) =>
    dueAt != null && dueAt.isAfter((now ?? DateTime.now()).add(upcomingTripLead));

/// How far an in-progress job had got, from /rides/driver/active.
///
/// A reopened ride screen knew none of this and started every job over: a
/// rental's clock read 0:00, a parcel already on its way asked to be collected
/// again, a round trip at its destination asked for "arrived at destination"
/// a second time, and a multi-stop ride went back to stop 1. Every field
/// defaults to "not started", which is also what an older backend that does not
/// send them yields — so a screen given one behaves exactly as it did before.
class RideProgress {
  /// Server-clock seconds since the rental began; null until it has.
  final int? rentalElapsedSec;
  final String rentalPhase;
  final bool rentalWaiting;
  final double actualKm;
  final List<Map<String, dynamic>> rentalStops;

  /// Server-clock seconds since the hire began; null until it has.
  final int? hireElapsedSec;
  final String hirePhase;

  /// 'pending' | 'in_transit' | 'collected' | 'delivered' | 'returned'.
  final String deliveryPhase;

  /// Round-trip outstation leg: 'at_destination' | 'returning', else ''.
  final String outstationPhase;
  final bool nightHaltConfirmed;

  final int currentStopIndex;
  final bool waitingAtStop;

  /// The driver has ended the job and the rider has not paid online yet.
  final bool awaitingPayment;

  /// Tolls entered so far on an outstation trip, and their total.
  final List<TollEntry> tolls;
  final num tollCharge;

  const RideProgress({
    this.rentalElapsedSec,
    this.rentalPhase = '',
    this.rentalWaiting = false,
    this.actualKm = 0,
    this.rentalStops = const [],
    this.hireElapsedSec,
    this.hirePhase = '',
    this.deliveryPhase = '',
    this.outstationPhase = '',
    this.nightHaltConfirmed = false,
    this.currentStopIndex = 0,
    this.waitingAtStop = false,
    this.awaitingPayment = false,
    this.tolls = const [],
    this.tollCharge = 0,
  });

  bool get rentalStarted => rentalElapsedSec != null;
  bool get hireStarted => hireElapsedSec != null;
  /// The parcel is with the driver, on its way to the receiver.
  bool get parcelCollected => deliveryPhase == 'in_transit' || deliveryPhase == 'collected';

  factory RideProgress.fromJson(Map<String, dynamic> r) {
    int? secs(dynamic v) => v is num ? v.toInt() : null;
    final leg = (r['outstationPhase'] ?? '').toString();
    return RideProgress(
      rentalElapsedSec: secs(r['rentalElapsedSec']),
      rentalPhase: (r['rentalPhase'] ?? '').toString(),
      rentalWaiting: r['isWaiting'] == true,
      actualKm: (r['actualKm'] as num?)?.toDouble() ?? 0,
      rentalStops: ((r['rentalStops'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(),
      hireElapsedSec: secs(r['hireElapsedSec']),
      hirePhase: (r['hirePhase'] ?? '').toString(),
      deliveryPhase: (r['deliveryPhase'] ?? '').toString(),
      // The server's model defaults this to 'pickup_pending'; only the two legs
      // the driver screen acts on mean anything to it.
      outstationPhase: (leg == 'at_destination' || leg == 'returning') ? leg : '',
      nightHaltConfirmed: r['nightHaltConfirmed'] == true,
      currentStopIndex: (r['currentStopIndex'] as num?)?.toInt() ?? 0,
      waitingAtStop: r['isWaitingAtStop'] == true,
      awaitingPayment: r['awaitingPayment'] == true,
      tolls: TollEntry.listFrom(r['tolls']),
      tollCharge: (r['tollCharge'] as num?) ?? 0,
    );
  }
}

/// One toll the driver paid on an outstation trip, as the server holds it.
class TollEntry {
  final String id;
  final num amount;
  final DateTime? at;
  /// 'prompt' when added from the toll-road prompt, else 'manual'.
  final String source;
  /// Where it was paid, as an address; '' when unknown.
  final String place;
  /// The rider has reported this toll to support.
  final bool reported;
  const TollEntry({required this.id, required this.amount, this.at, this.source = 'manual',
      this.place = '', this.reported = false});

  factory TollEntry.fromJson(Map<String, dynamic> j) => TollEntry(
    id: (j['id'] ?? j['_id'] ?? '').toString(),
    amount: (j['amount'] as num?) ?? 0,
    at: DateTime.tryParse((j['at'] ?? '').toString())?.toLocal(),
    source: (j['source'] ?? 'manual').toString(),
    place: (j['place'] ?? '').toString(),
    reported: j['reported'] == true,
  );

  static List<TollEntry> listFrom(dynamic v) => (v is List ? v : const [])
      .whereType<Map>()
      .map((e) => TollEntry.fromJson(Map<String, dynamic>.from(e)))
      .where((t) => t.id.isNotEmpty && t.amount > 0)
      .toList();

  static num total(List<TollEntry> tolls) => tolls.fold<num>(0, (s, t) => s + t.amount);
}

class TripModel {
  final String id, userName, pickupAddress, dropAddress, distance, fare, date, status, paymentMode, duration;
  final String userProfilePicUrl;
  final double rating;
  // Service info — taxi / outstation / rental / hire_driver
  final String service;
  final String vehicleType;
  final String tripType;
  final String cityFrom;
  final String cityTo;
  final int numPassengers;
  /// What the driver actually earned (after commission) and the commission
  /// taken, as the server recorded them on the ride. 0 when not recorded —
  /// then only the fare is shown, never presented as earnings.
  final num driverEarning;
  final num commission;
  /// 'paid' | 'pending' … as the server recorded it.
  final String paymentStatus;

  /// A completed online ride the rider has not paid yet: the earning is not
  /// in the wallet — shown as "Pending" until it is.
  bool get earningPending =>
      status == 'completed' && paymentMode == 'online' && paymentStatus.isNotEmpty && paymentStatus != 'paid';

  const TripModel({
    required this.id, required this.userName, required this.pickupAddress, required this.dropAddress,
    required this.distance, required this.fare, required this.date, required this.status,
    required this.paymentMode, required this.duration, required this.rating,
    this.userProfilePicUrl = '',
    this.service = 'taxi',
    this.vehicleType = '',
    this.tripType = 'one_way',
    this.cityFrom = '',
    this.cityTo = '',
    this.numPassengers = 0,
    this.driverEarning = 0,
    this.commission = 0,
    this.paymentStatus = '',
  });
}

class EarningsModel {
  final String date, amount, rides, distance, duration;
  const EarningsModel({required this.date, required this.amount, required this.rides, required this.distance, required this.duration});
}

class WalletTransaction {
  final String id, type, description, amount, date;
  final bool isCredit;
  /// The server's own type ('recharge', 'ride_earning', 'commission' …):
  /// [type] is its label in the app's language. Drives the filters and icons.
  final String kind;
  /// Rounds to ₹0 (a 0% commission row under Captain Pass): nothing came in
  /// or went out, so it is shown neutral — grey "₹0", never green "+₹0".
  final bool isZero;
  const WalletTransaction({required this.id, required this.type, required this.description, required this.amount, required this.date, required this.isCredit, this.kind = '', this.isZero = false});
}

class NotificationModel {
  final String id, title, body, time, type;
  final bool isRead;
  /// '' or an /uploads/... path or a full https URL.
  final String imageUrl;
  /// 'lost_item' (a rider's lost item report on [rideId]) or ''.
  final String source;
  final String rideId;
  const NotificationModel({required this.id, required this.title, required this.body, required this.time, required this.type, required this.isRead, this.imageUrl = '', this.source = '', this.rideId = ''});
}

class LeaderboardEntry {
  final int rank;
  final String name, rides, earnings, badge;
  final bool isMe;
  const LeaderboardEntry({required this.rank, required this.name, required this.rides, required this.earnings, required this.badge, required this.isMe});
}

class IncentiveModel {
  final String title, description, target, current, reward, deadline;
  final double progress;
  const IncentiveModel({required this.title, required this.description, required this.target, required this.current, required this.reward, required this.deadline, required this.progress});
}

class SOSContact {
  final String name, phone, relation;
  const SOSContact({required this.name, required this.phone, required this.relation});
}

class DocumentModel {
  final String name, status, expiryDate;
  const DocumentModel({required this.name, required this.status, required this.expiryDate});
}

class SupportTicket {
  final String id, subject, status, date, lastMessage;
  const SupportTicket({required this.id, required this.subject, required this.status, required this.date, required this.lastMessage});
}
