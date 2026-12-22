import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../services/ride_location_watch.dart';
import 'captain_ui/cap_tokens.dart';

/// Item 15: the warning on a ride screen while the phone's location is off.
/// English; shown through `.tr`.
const rideGpsOffTitle = 'Location is off';
const rideGpsOffText = "Your rider can't see your car, and the ride's distance is not being counted. Turn location back on.";

/// …and while Gora Captain may not use the location at all.
const rideLocationDeniedTitle = 'Location permission is off';
const rideLocationDeniedText = "Gora Captain can't use your location, so your rider can't see your car. Allow location to carry on.";

const rideGpsOffFix = 'Turn on';
const rideLocationDeniedFix = 'Allow';

/// The red warning on a ride screen while [RideLocationWatch.problem] is set:
/// what is wrong, why it matters, and one button that fixes it (location
/// settings, or the permission). It cannot be dismissed; it goes by itself
/// once location is back.
class RideLocationBanner extends StatelessWidget {
  final EdgeInsetsGeometry padding;
  const RideLocationBanner({super.key, this.padding = const EdgeInsets.fromLTRB(14, 0, 14, 8)});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<RideLocationProblem?>(
        valueListenable: RideLocationWatch.problem,
        builder: (context, problem, _) {
          if (problem == null) return const SizedBox.shrink();
          final gps = problem == RideLocationProblem.gpsOff;
          return Padding(
            padding: padding,
            child: Semantics(
              liveRegion: true,
              child: Material(
                key: const ValueKey('ride_location_banner'),
                color: Cap.red,
                elevation: 4,
                shadowColor: Colors.black26,
                borderRadius: BorderRadius.circular(Cap.radius),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
                  child: Row(children: [
                    Icon(gps ? Icons.location_off_rounded : Icons.location_disabled_rounded, color: Colors.white, size: 22),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        Text((gps ? rideGpsOffTitle : rideLocationDeniedTitle).tr,
                            maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w800)),
                        Text((gps ? rideGpsOffText : rideLocationDeniedText).tr,
                            maxLines: 3, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 11.5, height: 1.3)),
                      ]),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('ride_location_fix'),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Cap.red,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        minimumSize: const Size(0, 36),
                        textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                      ),
                      onPressed: RideLocationWatch.fix,
                      child: Text((gps ? rideGpsOffFix : rideLocationDeniedFix).tr),
                    ),
                  ]),
                ),
              ),
            ),
          );
        },
      );
}
