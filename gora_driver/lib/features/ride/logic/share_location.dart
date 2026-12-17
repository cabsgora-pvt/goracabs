import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../../../config/app_config.dart';
import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_service.dart';

// Batch D7: the captain shares where they are — with family, a friend, the
// owner of the car. During a live ride: the public live-tracking page of that
// ride (/track/<token>, the same page riders share), plus the current spot as
// a map link. Any other time: the current spot.

/// A Google Maps link to a point (opens in any browser or maps app).
String currentLocationLink(double lat, double lng) =>
    'https://maps.google.com/?q=${lat.toStringAsFixed(6)},${lng.toStringAsFixed(6)}';

/// The public tracking page for a share token.
String trackPageUrl(String token) => '${AppConfig.serverBaseUrl}/track/${Uri.encodeComponent(token)}';

/// The message shared: the live link (when there is one) and the current spot
/// (when known). Empty when neither is known.
String shareLocationText({String? trackUrl, double? lat, double? lng}) => [
      if (trackUrl != null && trackUrl.isNotEmpty) 'Track my Gora Captain ride live: {url}'.trf({'url': trackUrl}),
      if (lat != null && lng != null) 'My current location: {url}'.trf({'url': currentLocationLink(lat, lng)}),
    ].join('\n');

/// Test hooks: where the phone is, the live link, and the share sheet.
@visibleForTesting
Future<({double lat, double lng})?> Function()? debugLocate;
@visibleForTesting
Future<String?> Function(String rideId)? debugTrackUrl;
@visibleForTesting
Future<void> Function(String text)? debugShare;

Future<({double lat, double lng})?> _locate() async {
  if (debugLocate != null) return debugLocate!();
  try {
    final p = await LocationService.getCurrentLocation().timeout(const Duration(seconds: 8));
    return p == null ? null : (lat: p.latitude, lng: p.longitude);
  } catch (_) {
    return null;
  }
}

Future<String?> _trackUrl(String rideId) async {
  if (debugTrackUrl != null) return debugTrackUrl!(rideId);
  try {
    final res = await DriverApiService.getRideShareToken(rideId).timeout(const Duration(seconds: 8));
    final t = (res['shareToken'] ?? '').toString();
    return t.isEmpty ? null : trackPageUrl(t);
  } catch (_) {
    return null;
  }
}

/// Opens the phone's share sheet with the captain's location. [rideId]: the
/// live ride, whose tracking link goes first. Says so when nothing could be
/// found (no location and no link).
Future<void> shareMyLocation(BuildContext context, {String? rideId}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final results = await Future.wait<Object?>([
    _locate(),
    rideId == null || rideId.isEmpty ? Future<String?>.value(null) : _trackUrl(rideId),
  ]);
  final pos = results[0] as ({double lat, double lng})?;
  final url = results[1] as String?;
  final text = shareLocationText(trackUrl: url, lat: pos?.lat, lng: pos?.lng);
  if (text.isEmpty) {
    messenger?.showSnackBar(SnackBar(
      key: const ValueKey('share_location_failed'),
      content: Text('Could not find your location. Turn on location and try again.'.tr),
    ));
    return;
  }
  if (debugShare != null) return debugShare!(text);
  await Share.share(text, subject: 'My location'.tr);
}
