import '../l10n/l10n.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The server's English error lines, in the driver's language.
//
// Most refusals carry a code the screens translate, but several common ones
// are plain English with no code — "Cannot mark arrived from status
// 'cancelled'", "Minimum withdrawal is ₹100", "Insufficient wallet balance" —
// and a Hindi-speaking driver saw them raw (or, for the status ones, saw an
// internal status name). Each is matched here and given a driver-facing line.
// Anything not listed is shown as the server sent it.
// ─────────────────────────────────────────────────────────────────────────────

/// A ride status the server put in its error text ('cancelled', 'ongoing'…),
/// or null when the text names none.
String? statusInServerText(String server) =>
    RegExp(r"status[:\s]+'?([a-z_]+)'?", caseSensitive: false).firstMatch(server)?.group(1)?.toLowerCase();

/// True when [res] says the ride is cancelled: the RIDE_CANCELLED code, or an
/// older server's "… from status 'cancelled'" / "(status: cancelled)".
bool saysRideCancelled(Map<String, dynamic> res) {
  if ((res['code'] ?? '').toString() == 'RIDE_CANCELLED') return true;
  final server = (res['error'] ?? res['message'] ?? '').toString();
  return statusInServerText(server) == 'cancelled';
}

/// The driver-facing line for the server's [server] text.
String serverText(String server) {
  final s = server.trim();
  if (s.isEmpty) return 'Something went wrong. Please try again.'.tr;
  final exact = _exact[s];
  if (exact != null) return exact.tr;

  // "Cannot mark arrived from status 'X'" (409) and
  // "Ride cannot be started (status: X)" (400).
  final status = statusInServerText(s);
  if (status != null) {
    if (status == 'cancelled') return 'This ride was cancelled.'.tr;
    if (status == 'completed') return 'This ride is already complete.'.tr;
    if (s.startsWith('Cannot mark arrived')) return 'This ride can no longer be marked as arrived. Go back and refresh.'.tr;
    if (s.startsWith('Ride cannot be started')) return 'This ride can no longer be started. Go back and refresh.'.tr;
  }

  final min = RegExp(r'^Minimum withdrawal is ₹\s*([\d,.]+)$').firstMatch(s);
  if (min != null) return 'Minimum withdrawal is ₹{n}'.trf({'n': min.group(1)!});

  return s;
}

const _exact = <String, String>{
  'Ride not found': 'This ride could not be found.',
  'Not your ride': 'This ride is not assigned to you.',
  'This ride is not assigned to you': 'This ride is not assigned to you.',
  'Driver not found': 'Your account could not be found. Please log in again.',
  'Unauthorized': 'Your session has expired. Please log in again.',
  'Server error': 'Something went wrong. Please try again.',
  'Failed': 'Something went wrong. Please try again.',
  'Unknown action': 'The ride changed — go back and open it again.',
  'No stops on this ride': 'The ride changed — go back and open it again.',
  'Invalid stop index': 'The ride changed — go back and open it again.',
  // Withdrawals (POST /auth/driver/withdraw).
  'Enter a valid amount': 'Enter a valid amount',
  'Enter a whole amount': 'Enter the amount in whole rupees.',
  'Amount too large': 'This amount is too large.',
  'Insufficient wallet balance': 'Not enough balance in your wallet.',
  'You already have a withdrawal request pending. Please wait for it to be processed.':
      'You already have a withdrawal request pending. Please wait for it to be processed.',
  'Withdrawals are not available on this account right now.':
      'Withdrawals are not available on this account right now.',
  'Select one of your saved bank accounts': 'Select one of your saved bank accounts.',
  'Add a bank account first': 'Add a bank account to withdraw to.',
};
