import 'package:flutter/widgets.dart';

import '../screens/hire_driver_screen.dart';
import '../screens/outstation_screen.dart';
import '../screens/parcel_booking_screen.dart';
import '../screens/rental_screen.dart';
import '../screens/taxi_booking_screen.dart';
import '../services/api_service.dart';
import 'geo.dart' show haversineMeters;

/// The booking screen for the same trip as [ride], ready to book again: the
/// ride's own service, with its pickup (and its drop, and for a taxi its
/// vehicle) filled in. Nothing is booked until the rider confirms there.
///
/// A rental or a hire booked without a destination stores its pickup as its
/// drop; that is not a destination and is left out.
Widget bookAgainScreenFor(Map<String, dynamic> ride) {
  final svc = (ride['service'] ?? 'taxi').toString();
  final pAddr = (ride['pickupAddress'] ?? '').toString().trim();
  final pLat = ApiService.toDoubleOrNull(ride['pickupLat']);
  final pLng = ApiService.toDoubleOrNull(ride['pickupLng']);
  final hasPickup = pLat != null && pLng != null;
  final dAddr = (ride['dropAddress'] ?? '').toString().trim();
  final dLat = ApiService.toDoubleOrNull(ride['dropLat']);
  final dLng = ApiService.toDoubleOrNull(ride['dropLng']);
  final hasDrop = dLat != null && dLng != null && dAddr.isNotEmpty &&
      !(hasPickup && haversineMeters(pLat, pLng, dLat, dLng) < 30);

  switch (svc) {
    case 'outstation':
      return OutstationScreen(
        initialPickupAddress: hasPickup ? pAddr : null,
        initialPickupLat: pLat,
        initialPickupLng: pLng,
        initialTo: hasDrop ? dAddr : null,
        initialToLat: hasDrop ? dLat : null,
        initialToLng: hasDrop ? dLng : null,
      );
    case 'rental':
      return RentalScreen(initialPickupAddress: hasPickup ? pAddr : null, initialPickupLat: pLat, initialPickupLng: pLng);
    case 'hire_driver':
      return HireDriverScreen(initialPickupAddress: hasPickup ? pAddr : null, initialPickupLat: pLat, initialPickupLng: pLng);
    case 'delivery':
      return ParcelBookingScreen(initialPickupAddress: hasPickup ? pAddr : null, initialPickupLat: pLat, initialPickupLng: pLng);
    default:
      final vehicle = (ride['vehicleType'] ?? '').toString().trim();
      return TaxiBookingScreen(
        fromLocation: !hasPickup
            ? 'Current Location'
            : (pAddr.isNotEmpty ? pAddr : TaxiBookingScreen.kPinnedPickupLabel),
        initialPickupLat: pLat,
        initialPickupLng: pLng,
        toLocation: hasDrop ? dAddr : null,
        initialDropLat: hasDrop ? dLat : null,
        initialDropLng: hasDrop ? dLng : null,
        preselectedVehicle: vehicle.isEmpty ? null : vehicle,
      );
  }
}
