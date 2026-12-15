import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart' show Geolocator;
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import '../../../l10n/l10n.dart';
import '../../../models/models.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_guard.dart' show MockLocation, mockLocationText;
import '../../../utils/server_text.dart';
import '../../../widgets/captain_ui/captain_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// What the server's refusal codes mean to the driver, for the in-trip actions
// (start / deliver OTP, arrived, stops, rental / hire / parcel actions).
// ─────────────────────────────────────────────────────────────────────────────

/// The line to show for a refused ride action. The server's text is used for
/// a code with nothing better to say.
String rideActionError(Map<String, dynamic> res) {
  final code = (res['code'] ?? '').toString();
  final server = (res['error'] ?? '').toString();
  switch (code) {
    case 'OTP_INVALID':
    case 'OTP_LOCKED':
    case 'OTP_RATE_LIMITED':
    case 'OTP_MISSING':
      return otpErrorMessage(res);
    case 'TOO_FAR_FROM_PICKUP':
      // Metres since v1.8 (distanceM); an older server sent only km.
      final m = res['distanceM'] ?? (res['distanceKm'] is num ? (res['distanceKm'] as num) * 1000 : null);
      return m is num
          ? 'You are {d} from the pickup. Reach within {max} m to mark arrived.'
              .trf({'d': distanceText(m), 'max': arriveMaxMeters})
          : (server.isNotEmpty ? server : 'You are too far from the pickup.'.tr);
    case 'LOCATION_REQUIRED':
      return 'Could not get your location. Turn on GPS and try again at the pickup.'.tr;
    case 'TOO_FAR_FROM_STOP':
      final m = res['distanceM'];
      final max = res['maxM'];
      return m is num
          ? 'You are {d} from this stop. Reach within {max} m to mark it reached.'
              .trf({'d': distanceText(m), 'max': max is num ? max.round() : stopReachMaxMeters})
          : 'You are too far from this stop.'.tr;
    case 'NOT_ONGOING':
      return 'This ride is not in progress any more. Go back and refresh.'.tr;
    case 'STOP_DONE':
      return 'This stop is already done.'.tr;
    case 'STOP_ALREADY_REACHED':
      return 'You are already marked at this stop.'.tr;
    case 'STOP_NOT_REACHED':
      return 'Mark the stop as reached first.'.tr;
    case 'STOP_CHANGED':
    case 'DELIVERY_CHANGED':
      return 'The ride changed — go back and open it again.'.tr;
    case 'NOT_COLLECTED':
      return 'Collect the parcel first.'.tr;
    case 'DELIVERY_FINISHED':
      return 'This delivery is already finished.'.tr;
    case 'REASON_REQUIRED':
      return 'Choose why the delivery failed.'.tr;
    case 'reasonRequired':
      return 'Choose a reason first.'.tr;
    case 'PHOTO_REQUIRED':
      return 'Take a photo to mark the delivery as failed.'.tr;
    case 'EXTENSION_PENDING':
      return "An extension is already waiting for the rider's answer. Wait for them to accept or decline it.".tr;
    case 'EXTENSION_LIMIT':
      return 'You can ask for at most {n} extensions on one ride.'.trf({'n': maxExtensionRequests});
    case 'RIDE_CANCELLED':
      return rideCancelledText.tr;
    case 'NOT_AT_PICKUP':
      // C3: the ride starts only at the pickup (within 200 m when Arrived
      // was skipped).
      final m = res['distanceM'];
      return m is num
          ? 'Reach the pickup point first ({d} away)'.trf({'d': distanceText(m)})
          : 'Reach the pickup point first'.tr;
    case 'MOCK_LOCATION':
      // C7: the location came from a fake-GPS app.
      return mockLocationText.tr;
    case 'FACE_CHECK_REQUIRED':
      return 'Verify your face to start this ride'.tr;
  }
  // Plain-English refusals with no code ("Cannot mark arrived from status
  // 'cancelled'" …) in the driver's language.
  return serverText(server);
}

/// How near a stop the driver must be to mark it reached (the server refuses
/// beyond this with TOO_FAR_FROM_STOP, and says its own limit as maxM).
const stopReachMaxMeters = 250;

/// A stop marked reached without the phone's position (no fix): the server
/// records it but bills no waiting there (waitingBilled: false). Null when the
/// waiting is billed, or the server does not say (an older server).
String? stopWaitingNote(Map<String, dynamic> res) => res['waitingBilled'] == false
    ? 'Stop marked. Your location could not be confirmed, so waiting at this stop will not be charged.'.tr
    : null;

/// Marks stop [index] of [rideId] reached, with where the phone is — the same
/// {lat, lng} as "arrived": the server checks the driver is at the stop and
/// bills waiting only from a stop it could confirm. Without a fix it is still
/// recorded (no waiting billed).
Future<Map<String, dynamic>> reachStop(String rideId, int index, {LatLng? at}) =>
    DriverApiService.stopAction(rideId, {
      'action': 'reached',
      'index': index,
      if (at != null) 'lat': at.latitude,
      if (at != null) 'lng': at.longitude,
    });

/// The OTP refusal, with attempts left / locked guidance.
String otpErrorMessage(Map<String, dynamic> res) {
  switch ((res['code'] ?? '').toString()) {
    case 'OTP_INVALID':
      final left = res['attemptsLeft'];
      if (left is num) {
        return left <= 0
            ? 'Wrong OTP. The code is now locked — ask the rider to contact support.'.tr
            : (left == 1 ? 'Wrong OTP. 1 attempt left.'.tr : 'Wrong OTP. {n} attempts left.'.trf({'n': left.toInt()}));
      }
      return 'Wrong OTP. Please check and try again.'.tr;
    case 'OTP_LOCKED':
      return otpLockedMessage.tr;
    case 'OTP_RATE_LIMITED':
      return 'Too many wrong OTPs. Wait a few minutes and try again.'.tr;
    case 'OTP_MISSING':
      return 'This ride has no OTP. Please contact support.'.tr;
  }
  final e = (res['error'] ?? '').toString();
  return e.isNotEmpty ? e : 'Invalid OTP'.tr;
}

/// English; shown through `.tr` where it is used.
const otpLockedMessage = 'Too many wrong OTPs — the code is locked. Ask the rider to contact support.';

// ── Arriving at the pickup (v1.8) ─────────────────────────────────────────────

/// "Arrived" can be marked only this close to the pickup — the server's
/// ARRIVE_MAX_M (app/api/rides/[id]/arrived), which refuses it farther away.
const arriveMaxMeters = 100;

/// Metres from [fix] to [r]'s pickup; null without a fix or pickup point.
double? metresToPickup(RideRequestModel r, LatLng? fix) {
  final lat = r.pickupLat, lng = r.pickupLng;
  if (fix == null || lat == null || lng == null) return null;
  return Geolocator.distanceBetween(fix.latitude, fix.longitude, lat, lng);
}

/// The arrived swipe is enabled only with a fix within [arriveMaxMeters].
bool canMarkArrived(double? metres) => metres != null && metres <= arriveMaxMeters;

/// Whether the arrived swipe is on for [r]: within [arriveMaxMeters] of its
/// pickup — or always for a ride with no pickup point, which the server does
/// not measure either (it accepts "arrived" then). Without this the swipe
/// stayed off for good and the ride could not go on.
bool arriveAllowed(RideRequestModel r, LatLng? fix) =>
    !r.hasPickupPoint || canMarkArrived(metresToPickup(r, fix));

/// "240 m" / "1.2 km". Over 100 m it moves in 10 m steps, so a GPS jitter of a
/// metre or two does not make the hint flicker.
String distanceText(num metres) {
  if (metres >= 1000) return '{n} km'.trf({'n': (metres / 1000).toStringAsFixed(1)});
  final m = metres >= 100 ? (metres / 10).round() * 10 : metres.round();
  return '{n} m'.trf({'n': m});
}

/// Under the disabled arrived swipe: "Reach within 100 m of pickup · 240 m away".
String arriveGateHint(double? metres) => metres == null
    ? 'Getting your location… Reach within {max} m of pickup'.trf({'max': arriveMaxMeters})
    : 'Reach within {max} m of pickup · {d} away'.trf({'max': arriveMaxMeters, 'd': distanceText(metres)});

/// Marks the driver arrived, with where the phone is: the server checks it is
/// within [arriveMaxMeters] of the pickup (and refuses without a location).
/// `mocked` (C7): whether the newest fix came from a fake-GPS app.
Future<Map<String, dynamic>> arriveAtPickup(String rideId, {LatLng? at}) => DriverApiService.post(
      '/rides/$rideId/arrived',
      {
        if (at != null) 'lat': at.latitude,
        if (at != null) 'lng': at.longitude,
        'mocked': MockLocation.lastMocked,
      },
      auth: true,
    );

// ── The driver cancelling before the ride starts (v1.8) ──────────────────────

/// Why a driver cancels, in the order the cancel sheet lists them. Sent to
/// the server in English (as the rider app does), shown translated. The
/// server keeps it on the ride (cancellationReason), puts it in the rider's
/// "Your ride was cancelled: …" message and counts the cancel against the
/// driver; no reason changes a fee or a refund.
const driverCancelReasons = [
  'Unsafe pickup area',
  'Heavy traffic',
  'Unable to swipe Arrived',
  'Asked to buy items',
  'Wrong pickup location',
  'Long pickup',
  'Asked to send parcel',
  'Vehicle issue',
  'Other',
];

/// POST /rides/{id}/cancel as this driver — who cancelled comes from the
/// token on the server, never from the body. Never throws.
Future<Map<String, dynamic>> cancelRideByDriver(String rideId, String reason) async {
  try {
    return await DriverApiService.post('/rides/$rideId/cancel', {'reason': reason}, auth: true);
  } catch (_) {
    return {'error': 'Could not reach the server. Check your connection and try again.'.tr};
  }
}

// ── Rental / hire extension ──────────────────────────────────────────────────

/// The server accepts 1..12 whole hours.
const maxExtendHours = 12;

/// Extension requests allowed per trip (lib/ride-extension MAX_EXTENSION_REQUESTS).
const maxExtensionRequests = 3;

/// /start answered 409 RIDE_CANCELLED: the rider cancelled meanwhile.
/// English; shown through `.tr`.
const rideCancelledText = 'This ride was cancelled by the rider.';

/// Cancelled, without saying by whom (a refusal that names only the status).
const rideCancelledPlainText = 'This ride was cancelled.';

/// The line for a refusal that says the ride is cancelled: by the rider
/// (RIDE_CANCELLED, or cancelledBy 'rider'), by support, or just cancelled
/// when the reply does not say. English; shown through `.tr`.
String cancelledLineOf(Map<String, dynamic> res) {
  final by = (res['cancelledBy'] ?? '').toString();
  if (by == 'admin' || by == 'system') return 'This ride was cancelled by Gora support.';
  if (by == 'rider' || (res['code'] ?? '').toString() == 'RIDE_CANCELLED') return rideCancelledText;
  return rideCancelledPlainText;
}
const extendOptions = [1, 2, 4, 6];
bool validExtraHours(int h) => h >= 1 && h <= maxExtendHours;

/// An extension waiting for the rider: {hours, amount, addKm, expiresAt}.
class PendingExtension {
  final int hours;
  final num amount;
  final num addKm;
  final DateTime? expiresAt;
  const PendingExtension({required this.hours, required this.amount, this.addKm = 0, this.expiresAt});

  static PendingExtension? tryParse(dynamic v) {
    if (v is! Map) return null;
    final h = v['hours'];
    if (h is! num) return null;
    final exp = DateTime.tryParse((v['expiresAt'] ?? '').toString())?.toLocal();
    // Lapsed: the rider did not confirm in time.
    if (exp != null && exp.isBefore(DateTime.now())) return null;
    return PendingExtension(
      hours: h.toInt(),
      amount: v['amount'] is num ? v['amount'] as num : 0,
      addKm: v['addKm'] is num ? v['addKm'] as num : 0,
      expiresAt: exp,
    );
  }
}

/// The extension an 'extend' reply asked the rider to confirm.
PendingExtension? extensionFrom(Map<String, dynamic> res) {
  if (res['awaitingRiderConfirmation'] != true) return null;
  return PendingExtension.tryParse(res['pendingExtension']);
}

String waitingForRiderText(PendingExtension e) =>
    'Waiting for rider to confirm (₹{amount}) — +{h} hr'.trf({'amount': e.amount.round(), 'h': e.hours});

class PendingExtensionNote extends StatelessWidget {
  final PendingExtension ext;
  const PendingExtensionNote({super.key, required this.ext});
  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(color: Cap.accent.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(10)),
    child: Row(children: [
      Icon(Icons.hourglass_top_rounded, size: 18, color: Cap.accent),
      const SizedBox(width: 8),
      Expanded(child: Text(waitingForRiderText(ext),
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Cap.accent))),
    ]),
  );
}
