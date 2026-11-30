import 'package:google_maps_flutter/google_maps_flutter.dart';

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
