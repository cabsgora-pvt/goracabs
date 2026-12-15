import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart' show Geolocator;

import '../l10n/l10n.dart';
import '../services/active_ride.dart';
import '../services/location_guard.dart';
import '../services/net_status.dart';
import 'captain_ui/cap_layout.dart' show CapEmpty;
import 'captain_ui/cap_tokens.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Small banners for what stops ride requests (no internet, location off, a
// fake location refused) and the dialogs for refused GO / Go offline /
// Logout. Shared by home, the trip screens and Account.
// ─────────────────────────────────────────────────────────────────────────────

/// "No internet" text (English; `.tr`).
const noInternetText = 'No internet';
const noInternetDetail = 'Reconnecting… ride requests and updates resume once you are back online.';

/// One slim banner: an icon and a line, in [color].
class StatusBanner extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;
  final Color color;
  final VoidCallback? onTap;
  const StatusBanner({super.key, required this.icon, required this.title, this.message, required this.color, this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
        liveRegion: true,
        child: Material(
          color: color,
          elevation: 4,
          shadowColor: Colors.black26,
          borderRadius: BorderRadius.circular(Cap.radius),
          child: InkWell(
            borderRadius: BorderRadius.circular(Cap.radius),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(children: [
                Icon(icon, color: Colors.white, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(title,
                        maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w800)),
                    if (message != null && message!.isNotEmpty)
                      Text(message!,
                          maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 11.5, height: 1.3)),
                  ]),
                ),
                if (onTap != null) const Icon(Icons.chevron_right_rounded, color: Colors.white, size: 20),
              ]),
            ),
          ),
        ),
      );
}

/// "No internet" while [NetStatus.offline] (fix 9). Nothing otherwise.
class NoInternetBanner extends StatelessWidget {
  final EdgeInsetsGeometry padding;
  const NoInternetBanner({super.key, this.padding = const EdgeInsets.only(top: 10)});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: NetStatus.offline,
        builder: (context, off, _) => !off
            ? const SizedBox.shrink()
            : Padding(
                padding: padding,
                child: StatusBanner(
                  key: const ValueKey('no_internet_banner'),
                  icon: Icons.wifi_off_rounded,
                  title: noInternetText.tr,
                  message: noInternetDetail.tr,
                  color: const Color(0xFF37474F),
                ),
              ),
      );
}

/// C7: the server refused this phone's position as fake. Blocking: it stays
/// until a real position is accepted.
class MockLocationBanner extends StatelessWidget {
  final EdgeInsetsGeometry padding;
  const MockLocationBanner({super.key, this.padding = const EdgeInsets.only(top: 10)});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: MockLocation.blocked,
        builder: (context, on, _) => !on
            ? const SizedBox.shrink()
            : Padding(
                padding: padding,
                child: StatusBanner(
                  key: const ValueKey('mock_location_banner'),
                  icon: Icons.location_disabled_rounded,
                  title: mockLocationText.tr,
                  message: 'Gora cannot use a fake location. Uninstall or switch off the app that changes your location.'.tr,
                  color: Cap.red,
                ),
              ),
      );
}

/// Fix 2: the phone's location is off while online. Tap: location settings.
class GpsOffBanner extends StatelessWidget {
  final EdgeInsetsGeometry padding;
  const GpsOffBanner({super.key, this.padding = const EdgeInsets.only(top: 10)});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: GpsWatch.off,
        builder: (context, off, _) => !off
            ? const SizedBox.shrink()
            : Padding(
                padding: padding,
                child: StatusBanner(
                  key: const ValueKey('gps_off_banner'),
                  icon: Icons.location_off_rounded,
                  title: gpsOffText.tr,
                  message: 'Tap to turn on location'.tr,
                  color: Cap.red,
                  onTap: () async {
                    try { await Geolocator.openLocationSettings(); } catch (_) {}
                  },
                ),
              ),
      );
}

/// C6: "Go offline" / Logout during a ride.
Future<void> showActiveRideBlocked(BuildContext context) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('active_ride_blocked'),
        icon: const Icon(Icons.directions_car_rounded, color: Cap.orange, size: 32),
        title: Text('You have a ride in progress'.tr),
        content: Text(activeRideBlockText.tr),
        actions: [
          FilledButton(onPressed: () => Navigator.pop(ctx), child: Text('OK'.tr)),
        ],
      ),
    );

/// Fix 9: a list that could not be loaded says so, with Retry — it used to
/// say "No data", as if there were nothing to show.
const loadFailedTitle = 'Could not load';
const loadFailedText = 'Check your internet and try again.';

class LoadFailedView extends StatelessWidget {
  final VoidCallback onRetry;
  const LoadFailedView({super.key, required this.onRetry});
  @override
  Widget build(BuildContext context) => CapEmpty(
        key: const ValueKey('load_failed'),
        icon: Icons.cloud_off_rounded,
        title: loadFailedTitle.tr,
        message: loadFailedText.tr,
        action: FilledButton.icon(
          key: const ValueKey('load_retry'),
          onPressed: onRetry,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: Text('Retry'.tr),
        ),
      );
}
