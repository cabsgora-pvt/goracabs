import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'driver_api_service.dart';
import 'location_guard.dart' show MockLocation;

/// The oldest GPS fix still sent as the driver's position.
///
/// A backgrounded phone often hands back its last known fix — minutes or hours
/// old — and the server stamped it with the time it arrived. Dispatch then
/// matched riders to a driver who had long since moved on.
const maxFixAge = Duration(seconds: 60);

/// True when [pos] was taken within [maxFixAge] of [now].
bool isFreshFix(Position? pos, {DateTime? now}) {
  if (pos == null) return false;
  final age = (now ?? DateTime.now()).difference(pos.timestamp);
  // A fix stamped in the future (clock skew) is not trusted to be current either.
  return age <= maxFixAge && age >= const Duration(seconds: -maxFixSkewSeconds);
}

const maxFixSkewSeconds = 30;

/// The least time between two location pings from this isolate. The server
/// stores at most one fix per 3 s and acknowledges the rest with
/// {throttled: true} (a success — nothing to retry); sending faster only
/// costs battery and data. This guards against two callers (a resume, a
/// timer) firing together; it is under the online service's 4 s tick, which
/// pings on every tick during a ride (a tick can come a few ms early).
const minPingGap = Duration(seconds: 3);
DateTime? _lastPingAt;

@visibleForTesting
void resetLocationThrottle() => _lastPingAt = null;

/// Sends [pos] now when it is fresh, whatever the last ping was: the server
/// said it has no recent position from this phone (an accept refused with
/// LOCATION_STALE, or the feed saying the driver was set offline for sending
/// none). Returns the server's reply — {backOnline: true} when this position
/// put an auto-offlined driver back online — or null when there was no fresh
/// fix to send.
Future<Map<String, dynamic>?> sendLocationNow(Position? pos) async {
  if (!isFreshFix(pos)) return null;
  _lastPingAt = DateTime.now();
  MockLocation.note(pos);
  try {
    return await DriverApiService.updateLocation(pos!.latitude, pos.longitude, mocked: pos.isMocked, accuracy: pos.accuracy);
  } catch (_) {
    return const {'error': 'No connection'};
  }
}

/// Sends [pos] as the driver's location only when it is fresh, and not within
/// [minPingGap] of the last ping. Returns whether it was sent. A refused point
/// (400 INVALID_LOCATION / 422 LOCATION_JUMP) or a {throttled: true} reply is
/// simply not stored by the server; the caller keeps pinging either way.
Future<bool> pushFreshLocation(Position? pos, {DateTime? now}) async {
  if (!isFreshFix(pos, now: now)) return false;
  final wall = DateTime.now();
  if (_lastPingAt != null && wall.difference(_lastPingAt!).abs() < minPingGap) return false;
  _lastPingAt = wall;
  MockLocation.note(pos);
  try {
    // C7: whether the fix came from a fake-GPS app; the server refuses it
    // then (403 MOCK_LOCATION) and the app says so.
    await DriverApiService.updateLocation(pos!.latitude, pos.longitude, mocked: pos.isMocked, accuracy: pos.accuracy);
  } catch (_) {/* network blip: the next ping retries */}
  return true;
}

/// A position without prompting: no permission dialog, no settings screen —
/// safe to call from the background service. Null when there is no permission
/// or no fix.
Future<Position?> quietFix() async {
  try {
    final p = await Geolocator.checkPermission();
    if (p != LocationPermission.always && p != LocationPermission.whileInUse) return null;
    if (!await Geolocator.isLocationServiceEnabled()) return null;
    try {
      return MockLocation.note(await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 10),
      ));
    } catch (_) {
      // Last known is returned as-is; [pushFreshLocation] drops it if stale.
      return MockLocation.note(await Geolocator.getLastKnownPosition());
    }
  } catch (_) {
    return null;
  }
}
