import 'package:flutter/material.dart';
import '../../../l10n/l10n.dart';
import '../../../widgets/captain_ui/captain_ui.dart';

/// "Ride service not available here": the driver is outside every active
/// zone. Amber while offline (a heads-up); red and plainer while online —
/// no request can come here.
class OutOfZoneBanner extends StatelessWidget {
  final bool online;
  final VoidCallback? onTap;
  const OutOfZoneBanner({super.key, required this.online, this.onTap});

  @override
  Widget build(BuildContext context) {
    final bg = online ? Cap.red : Cap.surface;
    final fg = online ? Colors.white : Cap.ink;
    final sub = online ? Colors.white : Cap.muted;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(Cap.radius),
      side: online ? BorderSide.none : const BorderSide(color: Cap.amber, width: 1.5),
    );
    return Material(
      key: const ValueKey('out_of_zone_banner'),
      color: bg,
      elevation: 4,
      shadowColor: Colors.black26,
      shape: shape,
      child: InkWell(
        customBorder: shape,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
          child: Row(children: [
            Icon(online ? Icons.wrong_location_rounded : Icons.location_off_rounded,
                color: online ? Colors.white : Cap.amber, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Ride service not available here — move into your zone'.tr,
                    maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: fg, fontSize: 13.5, fontWeight: FontWeight.w800, height: 1.25)),
                if (online)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text("You're online, but no ride requests come outside the service zones.".tr,
                        maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: sub, fontSize: 12, height: 1.3)),
                  ),
              ]),
            ),
            if (onTap != null) Icon(Icons.chevron_right_rounded, color: online ? Colors.white : Cap.muted, size: 22),
          ]),
        ),
      ),
    );
  }
}

/// The small red SOS button on the home map while online.
class HomeSosButton extends StatelessWidget {
  final VoidCallback onTap;
  const HomeSosButton({super.key, required this.onTap});
  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: 'Emergency SOS'.tr,
        excludeSemantics: true,
        child: Material(
          key: const ValueKey('home_sos'),
          color: Cap.red,
          elevation: 4,
          shadowColor: Colors.black38,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: const SizedBox(
              width: 46,
              height: 46,
              child: Center(
                child: Text('SOS', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 12.5, letterSpacing: 0.5)),
              ),
            ),
          ),
        ),
      );
}

/// The orange glossy fill used for peak areas, as a little swatch.
class PeakSwatch extends StatelessWidget {
  final double size;
  const PeakSwatch({super.key, this.size = 14});
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [
            Cap.orange.withValues(alpha: 0.95),
            Cap.orange.withValues(alpha: 0.55),
            Cap.orange.withValues(alpha: 0.18),
          ], stops: const [0, 0.55, 1]),
          border: Border.all(color: Cap.orange.withValues(alpha: 0.7), width: 1),
        ),
      );
}

/// "Peak areas" legend over the map, shown while peak areas are drawn.
class PeakLegend extends StatelessWidget {
  /// 'live' or 'week' (see PeakAreas.window).
  final String window;
  const PeakLegend({super.key, required this.window});
  @override
  Widget build(BuildContext context) => Material(
        key: const ValueKey('peak_legend'),
        color: Cap.surface,
        elevation: 3,
        shadowColor: Colors.black26,
        shape: const StadiumBorder(),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 7, 12, 7),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const PeakSwatch(),
            const SizedBox(width: 7),
            Flexible(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Peak areas'.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: Cap.body(size: 12, weight: FontWeight.w800)),
                Text(window == 'live' ? 'Most bookings, last hour'.tr : 'Busy at this hour'.tr,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 10.5)),
              ]),
            ),
          ]),
        ),
      );
}

/// The Rides tab's big button, and the small chip on home: opens the check.
class RideCheckButton extends StatelessWidget {
  final VoidCallback onTap;
  const RideCheckButton({super.key, required this.onTap});
  @override
  Widget build(BuildContext context) => Material(
        key: const ValueKey('rides_check_button'),
        borderRadius: BorderRadius.circular(Cap.radius + 2),
        clipBehavior: Clip.antiAlias,
        elevation: 3,
        shadowColor: Cap.orange.withValues(alpha: 0.4),
        child: Ink(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFFFF8A1F), Color(0xFFEA5E00)],
            ),
          ),
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
              child: Row(children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.2), shape: BoxShape.circle),
                  child: const Icon(Icons.verified_user_rounded, color: Colors.white, size: 23),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Check if I can get rides'.tr, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 15.5, fontWeight: FontWeight.w900)),
                    const SizedBox(height: 2),
                    Text('Internet, location, documents, wallet and zone — in one tap'.tr,
                        maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.9), fontSize: 12, height: 1.3)),
                  ]),
                ),
                const SizedBox(width: 6),
                const Icon(Icons.chevron_right_rounded, color: Colors.white, size: 26),
              ]),
            ),
          ),
        ),
      );
}

/// The small "Ride check" chip on the home status sheet.
class RideCheckChip extends StatelessWidget {
  final VoidCallback onTap;
  const RideCheckChip({super.key, required this.onTap});
  @override
  Widget build(BuildContext context) => Material(
        key: const ValueKey('home_ride_check_chip'),
        color: Cap.orange.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(22),
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.verified_user_rounded, size: 17, color: Cap.orange),
              const SizedBox(width: 6),
              Text('Ride check'.tr, style: Cap.body(size: 13, weight: FontWeight.w800, color: Cap.orange)),
            ]),
          ),
        ),
      );
}
