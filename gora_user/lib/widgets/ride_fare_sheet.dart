import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../utils/app_contact.dart' show rupees;
import '../utils/duration_format.dart';
import 'ride_ui/ride_ui.dart';

/// A ride's details before it is booked — what a tap on the ride shows on the
/// confirm step — laid out like Ola's vehicle sheet: the vehicle and its
/// tagline with its picture, three features, the fare card (the total, what it
/// is made of, the fine print), "Our fleet" and a Done button.
///
/// Display only. Every figure is the fare estimate's own for this vehicle:
/// [fare] already has [toll] and [parking] in it, so "Your trip" is the rest.
/// The features are things every in-city ride has: the driver comes to the
/// pickup, the rider can follow the ride live, and it only starts with the
/// rider's OTP (/rides/{id}/start always checks it).
class RideFareSheet extends StatelessWidget {
  /// The admin's vehicle type name ("Bike").
  final String name;

  /// The admin's tagline for the type, else the app's default ("Quick Rides").
  final String tagline;

  /// The estimate's fare; null when there is none yet.
  final num? fare;
  final num toll;
  final num parking;

  /// The estimate's parking lines ({name, side, fee}).
  final dynamic parkingLines;

  /// The admin's allowed models for the type.
  final List<dynamic>? models;
  final double distanceKm;
  final int tripMin;

  /// The trip has stops: the fine print adds the waiting charge.
  final bool withStops;
  final String? networkUrl;
  final String? asset;
  final IconData fallbackIcon;
  final VoidCallback onDone;

  const RideFareSheet({
    super.key,
    required this.name,
    this.tagline = '',
    required this.fare,
    this.toll = 0,
    this.parking = 0,
    this.parkingLines,
    this.models,
    this.distanceKm = 0,
    this.tripMin = 0,
    this.withStops = false,
    this.networkUrl,
    this.asset,
    this.fallbackIcon = Icons.directions_car,
    required this.onDone,
  });

  static num _n(dynamic v) => v is num ? v : 0;

  /// "Your trip (6.4 km · 17 min)", or just "Your trip" with no route yet.
  String _tripLabel() {
    if (distanceKm <= 0 || tripMin <= 0) return 'Your trip'.tr;
    return 'Your trip ({km} km · {time})'.trf({'km': distanceKm.toStringAsFixed(1), 'time': formatMinutes(tripMin)});
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final f = fare;
    final trip = f == null ? null : math.max<num>(0, f - toll - parking);
    final places = <String>[
      if (parkingLines is List)
        for (final l in parkingLines as List)
          if (l is Map && _n(l['fee']) > 0 && '${l['name'] ?? ''}'.trim().isNotEmpty) '${l['name']}'.trim(),
    ];
    Widget line(String label, String value, {Key? key}) => Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Text(label, style: RideUi.caption(context, size: 13))),
            const SizedBox(width: 8),
            Text(value, key: key, style: RideUi.body(context, size: 13, weight: FontWeight.w600)),
          ]),
        );
    final tag = tagline.trim();
    // Scrolls on a small phone: OK/Done must stay reachable under the fine print.
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 10, 20, 20 + MediaQuery.paddingOf(context).bottom),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Center(
          child: Container(
            width: 40,
            height: 4,
            margin: const EdgeInsets.only(bottom: 14),
            decoration: BoxDecoration(color: RideUi.divider(context), borderRadius: BorderRadius.circular(2)),
          ),
        ),
        // The vehicle and what it is, its picture on the right.
        Row(key: const ValueKey('ride-sheet-header'), crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(name.tr, maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.title(context, size: 26)),
              if (tag.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(tag.tr, maxLines: 3, overflow: TextOverflow.ellipsis,
                    style: RideUi.caption(context, size: 14).copyWith(height: 1.35)),
              ],
            ]),
          ),
          const SizedBox(width: 12),
          VehicleHeroTile(networkUrl: networkUrl, asset: asset, fallbackIcon: fallbackIcon),
        ]),
        const SizedBox(height: 18),
        PerkRow(key: const ValueKey('ride-perks'), perks: [
          PerkItem(Icons.hail, 'Doorstep\npickup'.tr),
          PerkItem(Icons.my_location_rounded, 'Live\ntracking'.tr),
          PerkItem(Icons.pin_outlined, 'OTP\nride start'.tr),
        ]),
        const SizedBox(height: 18),
        // The fare and what it covers in one card.
        Container(
          key: const ValueKey('fare-card'),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: RideUi.surface(context),
            borderRadius: BorderRadius.circular(RideUi.radius),
            border: Border.all(color: RideUi.divider(context)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Expanded(child: Text('Total fare'.tr, style: RideUi.body(context, size: 15.5, weight: FontWeight.w800))),
              const SizedBox(width: 8),
              Text(f == null ? '—' : rupees(f), key: const ValueKey('ride-fare-total'), style: RideUi.title(context, size: 18)),
            ]),
            const SizedBox(height: 4),
            if (trip != null) line(_tripLabel(), rupees(trip), key: const ValueKey('ride-fare-trip')),
            if (f != null && toll > 0) line('Toll charges'.tr, rupees(toll), key: const ValueKey('ride-fare-toll')),
            if (f != null && parking > 0)
              line(places.isEmpty ? 'Parking charges'.tr : 'Parking charges ({place})'.trf({'place': places.join(', ')}),
                  rupees(parking), key: const ValueKey('ride-fare-parking')),
            const SizedBox(height: 10),
            Container(height: 1, color: RideUi.divider(context)),
            const SizedBox(height: 8),
            FareNote(withStops: withStops),
          ]),
        ),
        const SizedBox(height: 20),
        FleetCard(
          tileKey: const ValueKey('ride-fleet'),
          name: name.tr,
          kind: name,
          networkUrl: networkUrl,
          asset: asset,
          fallbackIcon: fallbackIcon,
          models: models,
        ),
        const SizedBox(height: 20),
        PrimaryRideButton(
          key: const ValueKey('ride-sheet-done'),
          label: 'Done'.tr,
          onPressed: onDone,
          // Ola's black button on light; dark keeps the brand orange.
          color: dark ? null : kBlackCta,
        ),
      ]),
    );
  }
}
