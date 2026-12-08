import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import 'ride_tokens.dart';

/// The fine print under an in-city fare (an auto/bike/cab ride or a parcel),
/// like the paragraph in Ola's fare card, but in our words and only rules
/// the server really keeps:
/// - the fare is locked at booking by the signed quote (/rides/book);
/// - it is base + km + minutes (+ the weight charge for a parcel), times any
///   surge, with toll per km and airport/station parking already in it
///   (/fare/estimate) — in-city trips have no driver-added tolls;
/// - the only thing added later is waiting at a stop past 5 free minutes
///   (/rides/{id}/stop) — said only when the trip has stops;
/// - a cancellation fee only once a driver has accepted (lib/cancel-fee);
/// - every trip not cancelled has an Invoice in "Your trips".
class FareNote extends StatelessWidget {
  const FareNote({super.key, this.parcel = false, this.withStops = false});

  /// A parcel: "price" and "delivery" wording, no stops.
  final bool parcel;

  /// The trip has stops, so the waiting charge applies.
  final bool withStops;

  /// The note's sentences, in English (the keys of the Hindi map).
  static List<String> sentences({bool parcel = false, bool withStops = false}) => [
        parcel
            ? 'This price is fixed when you book. It is based on the route, the vehicle and the parcel size, and already includes any toll and parking.'
            : 'This fare, with any coupon, is fixed when you book. It is based on the distance and time of your route, and already includes any toll and parking.',
        if (withStops && !parcel) 'Waiting at a stop beyond 5 free minutes is charged extra.',
        'A cancellation fee may apply once a driver has accepted.',
        parcel ? 'The invoice is in Your trips after delivery.' : 'The invoice is in Your trips after the trip.',
      ];

  @override
  Widget build(BuildContext context) => Text(
        sentences(parcel: parcel, withStops: withStops).map((s) => s.tr).join(' '),
        key: const ValueKey('fare-note'),
        style: RideUi.caption(context, size: 12.5).copyWith(height: 1.4),
      );
}
