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
