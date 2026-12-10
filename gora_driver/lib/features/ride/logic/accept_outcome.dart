import '../../../l10n/l10n.dart';
import '../../../utils/server_text.dart';
import '../../../utils/when_text.dart';

// ─────────────────────────────────────────────────────────────────────────────
// What a refused "accept" means for the request screen.
//
// POST /rides/:id/accept answers a refusal with {error, code}. Some codes are
// about this one request (another captain has it, wrong vehicle, too far …) —
// that card goes. Some are about the driver (not approved, on hold, offline,
// wallet blocked …) — no request can be accepted, so the screen closes. Two are
// "try again" (another accept for this ride is still in flight).
// ─────────────────────────────────────────────────────────────────────────────

enum AcceptAction {
  /// Accepted (or already ours — a repeated accept): open the ride.
  open,
  /// Refused for this request only: take its card off.
  dropCard,
  /// Refused for this request for now (a scheduled ride not open yet): take
  /// the card off, but it may be offered again later.
  dismissCard,
  /// Nothing wrong with the request: leave it up so the driver can retry.
  keepCard,
  /// Refused for every request: close the request screen.
  closeAll,
}

class AcceptOutcome {
  final AcceptAction action;
  final String message;
  /// The server's refusal code ('' when none), e.g. LOW_WALLET.
  final String code;
  /// LOW_WALLET: the wallet this service needs, and what the driver has.
  final num? minWallet, walletBalance;
  const AcceptOutcome(this.action, [this.message = '', this.code = '', this.minWallet, this.walletBalance]);

  /// Below the wallet this service needs: the request page offers "Add balance".
  bool get lowWallet => code == lowWalletCode;
}

/// A service needs a minimum wallet balance (403 {code, error, minWallet,
/// walletBalance}). Only this service's requests are refused: the card stays,
/// so the driver can add money and slide again.
const lowWalletCode = 'LOW_WALLET';

/// 403: a ride for now needs a position from the last 2 minutes, and the
/// server has none from this phone (GPS off, no fix). The card stays: the
/// request page sends a fresh position, and the driver can slide again.
const locationStaleCode = 'LOCATION_STALE';

/// 409 OVERLAPPING_BOOKING {overlapDueAt}: when the booking this one clashes
/// with is due, in the driver's language ("Tomorrow, 9:00 AM").
String overlappingBookingText(Map<String, dynamic> r, {DateTime? now}) {
  final at = DateTime.tryParse((r['overlapDueAt'] ?? '').toString());
  if (at == null) return acceptMessages['OVERLAPPING_BOOKING']!.tr;
  return 'This ride overlaps your booking at {when}. You cannot take both.'
      .trf({'when': scheduledWhen(at.toLocal(), now: now)});
}

/// The driver-facing line for each refusal code (English; shown through
/// `.tr`). The server's own text is used for a code not listed here.
const acceptMessages = <String, String>{
  'NOT_APPROVED': 'Your account is not approved yet. You can accept rides once it is approved.',
  'FACE_VERIFICATION_REQUIRED': 'Verify your face again before accepting rides.',
  'ACCOUNT_HOLD': 'Your account is on hold. Please contact support.',
  'OFFLINE': 'You are offline. Go online to accept rides.',
  'WALLET_BLOCKED': 'Your wallet balance is too low. Recharge to accept rides.',
  'VEHICLE_MISMATCH': 'This ride needs a different vehicle type.',
  'SERVICE_NOT_ALLOWED': 'Your vehicle cannot take this kind of ride.',
  'SERVICE_NOT_ENABLED': 'Turn this service on in your preferences to take these rides.',
  'WRONG_ZONE': 'This ride is outside your zone.',
  'OUT_OF_RANGE': 'You are too far from this pickup.',
  'CASH_PAUSED': 'Your wallet is negative, so cash rides are paused. Recharge to take cash rides.',
  'FEMALE_DRIVER_REQUESTED': 'The rider asked for a female captain.',
  'REJECTED': 'You declined this ride.',
  'OFFERED_TO_OTHER': 'This ride is being offered to another captain.',
  'NOT_OPEN_YET': 'This scheduled ride is not open for accepting yet.',
  'DRIVER_BUSY': 'Finish your current ride before accepting another.',
  'RIDE_TAKEN': 'Another captain took this ride.',
  // 409: an advance booking whose time clashes with one already accepted.
  'OVERLAPPING_BOOKING': 'You already have a booking at this time, so this one cannot be accepted.',
  'ACCEPT_IN_PROGRESS': 'Still confirming this ride — try again in a moment.',
  'LOCATION_STALE': 'Your location is not updating. Turn on location (GPS) and wait a moment for it to find you, then slide again.',
};

const _closeAll = {'NOT_APPROVED', 'FACE_VERIFICATION_REQUIRED', 'ACCOUNT_HOLD', 'OFFLINE', 'WALLET_BLOCKED', 'DRIVER_BUSY'};
const _keep = {'ACCEPT_IN_PROGRESS', locationStaleCode};
const _dismiss = {'NOT_OPEN_YET'};

AcceptOutcome acceptOutcome(Map<String, dynamic> r) {
  if (r['success'] == true || r['repeated'] == true) return const AcceptOutcome(AcceptAction.open);
  final code = (r['code'] ?? '').toString();
  final server = (r['error'] ?? r['message'] ?? '').toString();
  // A code with no line of its own: the server's words, in the driver's
  // language when they are a common one ("Ride not found" …).
  final msg = code == 'OVERLAPPING_BOOKING'
      ? overlappingBookingText(r)
      : acceptMessages[code]?.tr ?? (server.isNotEmpty ? serverText(server) : 'Could not accept this ride'.tr);
  final status = r['_status'];
  if (code == lowWalletCode) {
    // The server's own words: it names the service and the amount.
    num? n(Object? v) => v is num ? v : num.tryParse('${v ?? ''}');
    return AcceptOutcome(AcceptAction.keepCard,
        server.isNotEmpty ? server : 'Add money to your wallet to take this ride.'.tr,
        code, n(r['minWallet']), n(r['walletBalance']));
  }
  // The session ended (signed in on another phone …): nothing can be taken
  // here; the app signs out on its own (DriverApiService.onUnauthorized).
  if (status == 401) return AcceptOutcome(AcceptAction.closeAll, msg, code);
  if (r['accountHold'] == true || _closeAll.contains(code)) return AcceptOutcome(AcceptAction.closeAll, msg);
  if (_keep.contains(code)) return AcceptOutcome(AcceptAction.keepCard, msg, code);
  if (_dismiss.contains(code)) return AcceptOutcome(AcceptAction.dismissCard, msg);
  // A 5xx or an unreadable reply is not a refusal of this ride.
  if (code.isEmpty && status is int && status >= 500) {
    return AcceptOutcome(AcceptAction.keepCard, server.isNotEmpty ? server : 'Server error — try again'.tr);
  }
  return AcceptOutcome(AcceptAction.dropCard, msg);
}
