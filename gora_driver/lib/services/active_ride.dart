import '../models/models.dart' show RideRequestModel, isUpcomingTrip;
import 'driver_api_service.dart';

/// C6: no going offline and no logout during a ride. English; shown via `.tr`.
const activeRideBlockText = 'Finish or cancel your current ride first';

/// The server's refusal of "offline" while a ride is on (409 ACTIVE_RIDE).
const activeRideCode = 'ACTIVE_RIDE';

/// The ride statuses that hold the driver (the server's own rule).
const activeRideStatuses = {'accepted', 'arrived', 'ongoing'};

/// Whether [res] is the server refusing offline for a ride in progress.
bool isActiveRideRefusal(Map<String, dynamic>? res) => (res?['code'] ?? '').toString() == activeRideCode;

/// Whether the driver has a ride in progress right now (GET
/// /rides/driver/active). False when it cannot be told (no connection): the
/// server still refuses with 409 ACTIVE_RIDE, which the callers handle too.
Future<bool> hasActiveRide() async {
  try {
    final res = await DriverApiService.getActiveRide();
    final ride = res['ride'];
    return ride is Map && activeRideStatuses.contains((ride['status'] ?? '').toString());
  } catch (_) {
    return false;
  }
}

/// Item 13: whether [ride] (a /rides/driver/active row) is a ride in progress
/// — at the pickup, under way, or accepted and due within the hour (the
/// server's busy rule; the same test that opens the ride screen by itself).
/// An advance booking accepted for later is not: no location is tracked for it.
bool isRideInProgress(Object? ride, {DateTime? now}) {
  if (ride is! Map) return false;
  final status = (ride['status'] ?? '').toString();
  if (status == 'arrived' || status == 'ongoing') return true;
  if (status != 'accepted') return false;
  try {
    return !isUpcomingTrip(RideRequestModel.fromJson(Map<String, dynamic>.from(ride)).dueAt, now: now);
  } catch (_) {
    return true; // a row the app cannot read: as the ride screen treats it
  }
}

/// Item 13: whether a ride is in progress right now, as the server says —
/// null when it cannot be told (no connection, an error reply).
Future<bool?> rideInProgressNow() async {
  try {
    final res = await DriverApiService.getActiveRide();
    if (res['error'] != null) return null;
    return isRideInProgress(res['ride']);
  } catch (_) {
    return null;
  }
}
