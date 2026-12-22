import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../../../l10n/l10n.dart';
import '../../../models/models.dart';
import '../widgets/nav_engine.dart';

/// Beyond this, ending an outstation trip needs the driver's explicit say-so.
const earlyEndKm = 10.0;

/// How far [here] is from where an outstation trip should finish — the drop,
/// or the start point on a round trip. Null for other services, with no fix,
/// or when that point is not known (then there is nothing to measure).
double? kmFromTripEnd(RideRequestModel r, LatLng? here) {
  if (r.service != 'outstation' || here == null) return null;
  final round = r.tripType == 'round_trip';
  final lat = round ? r.pickupLat : r.dropLat;
  final lng = round ? r.pickupLng : r.dropLng;
  if (lat == null || lng == null) return null;
  return metersBetween(here, LatLng(lat, lng)) / 1000;
}

/// The booked fare an outstation ride is billed at wherever it ends.
num bookedFareOf(RideRequestModel r) => r.totalFareValue > 0
    ? r.totalFareValue
    : (double.tryParse(r.fare.replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0);

/// What "End the ride here?" says [km] away from where the ride should finish.
///
/// /complete bills an outstation ride at its booked fare wherever it ends. A
/// round trip also gets each km above what its fare covered (server
/// lib/round-trip roundTripExtra), worked out from the km counted when it is
/// ended — so the round trip's line says so instead of "the full booked fare"
/// alone (R8).
String earlyEndText(RideRequestModel r, num km) {
  final args = {'km': km.round(), 'fare': bookedFareOf(r).round()};
  return r.tripType == 'round_trip'
      ? 'You are about {km} km from the start point. The rider is charged the full booked fare of ₹{fare}, plus extra km if the ride went over the km the fare covers. End here only if the rider asked to stop.'
          .trf(args)
      : 'You are about {km} km from the drop. The rider is charged the full booked fare of ₹{fare}. End here only if the rider asked to stop.'
          .trf(args);
}
