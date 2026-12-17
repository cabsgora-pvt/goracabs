import '../l10n/l10n.dart';

/// The server answers in English only. These are the refusals a rider meets,
/// worded by the app per `code`, so a rider using Hindi reads Hindi instead of
/// the server's English. Riders using English keep the server's own words
/// (they can carry details such as a count or a time).
///
/// Only codes go here, never text matching: code that reads an error's words
/// (PaymentService.verifyIsFinal) sees the server's English unchanged
/// whenever the code is not in this table.
const Map<String, String> kServerErrorText = {
  'RATE_LIMITED': 'Too many tries. Please wait a moment and try again.',
  'BOOKING_LIMIT': 'Too many bookings in a short time. Please wait a few minutes and try again.',
  'SCHEDULED_LIMIT': 'You already have the most rides booked for later. Cancel one to book another.',
  'SERVICE_OFF': 'This service is not available right now. Please try another service.',
  'INSUFFICIENT_WALLET': 'Not enough money in your Gora wallet. Add money and try again.',
  'ALREADY_RATED': 'You have already rated this trip.',
  'NOT_COMPLETED': 'You can rate once the ride is completed.',
  'NOT_ACTIVE': 'This ride is no longer active. Contact support from Help.',
  'RIDE_CANCELLED': 'This ride was cancelled.',
  'NOT_PARTICIPANT': 'This is not your ride.',
  'LOCATION_CLOSED': 'Live location is for the pickup only. Your ride has started.',
  'LOCATION_ENDED': 'This live location has ended.',
  'VOICE_TOO_SHORT': 'Voice message is too short.',
  'VOICE_TOO_LONG': 'Voice message is too long (60 seconds at most).',
  'VOICE_TOO_LARGE': 'Voice message is too large.',
  'VOICE_BAD_FILE': 'Not a voice recording.',
  'OWN_NUMBER': "You can't split a ride with your own number.",
  'DUPLICATE_NUMBER': 'The same number is added more than once.',
  'OWN_RIDE': 'You pay your part at the end of the ride.',
  'INVALID_WEIGHT': 'The parcel weight is not valid. Choose a parcel size.',
  'WEIGHT_TOO_HIGH': 'This parcel is too heavy to send.',
  'INVALID_PHONE': 'Enter a valid 10-digit mobile number.',
  'PREPAID': "This ride was paid when you booked it, so the payment method can't be changed.",
  'TICKET_FIELDS': 'Subject and message are required.',
  'DELIVERY_CHANGED': 'This trip changed. Refresh and try again.',
  'RENTAL_CHANGED': 'This trip changed. Refresh and try again.',
  'STOP_CHANGED': 'This trip changed. Refresh and try again.',
  'SESSION_REVOKED': 'Your session has ended. Please sign in again.',
  'ACCOUNT_DELETED': 'This account has been deleted. You have been signed out.',
  'ACCOUNT_BLOCKED': 'Your account is blocked, contact support',
  'UNPAID_RIDE': 'Please pay for your last ride before booking a new one.',
  'DEVICE_ALREADY_USED': 'This offer has already been used on this phone.',
  // "Lost an item?" (POST /rides/:id/lost-item).
  'LOST_NOT_COMPLETED': 'You can report a lost item once the ride is completed.',
  'LOST_NOT_AVAILABLE': 'Lost items can be reported for rides you travelled in.',
  'LOST_NO_DRIVER': 'This ride has no captain to ask.',
  'LOST_WINDOW_PASSED': 'Lost items can be reported up to 7 days after the ride. Please contact support.',
  'LOST_DESCRIPTION_REQUIRED': 'Please say what you lost',
  'LOST_DESCRIPTION_TOO_LONG': 'Please describe the item in at most 300 characters.',
  'LOST_BAD_PHOTO': 'Attach a photo uploaded from the app.',
};

/// Fuller words for some codes, with the figures the answer carries
/// (`limit`, `windowMin`, `maxKg`). Used only when every figure is there;
/// otherwise the plain [kServerErrorText].
const Map<String, String> kServerErrorDetail = {
  'BOOKING_LIMIT': 'You can book up to {limit} rides in {windowMin} minutes. Please wait a few minutes and try again.',
  'SCHEDULED_LIMIT': 'You can have up to {limit} rides booked for later. Cancel one to book another.',
  'WEIGHT_TOO_HIGH': 'A parcel can weigh at most {maxKg} kg.',
};

String _figure(num n) => n == n.roundToDouble() ? n.round().toString() : n.toString();

/// The app's own words for the `code` of [res], in the app's language, or
/// null for a code the app does not know.
String? serverErrorText(Map res) {
  final code = '${res['code'] ?? ''}';
  final detail = kServerErrorDetail[code];
  if (detail != null) {
    final names = RegExp(r'\{(\w+)\}').allMatches(detail).map((m) => m.group(1)!).toList();
    if (names.every((n) => res[n] is num && (res[n] as num).isFinite)) {
      return detail.trf({for (final n in names) n: _figure(res[n] as num)});
    }
  }
  return kServerErrorText[code]?.tr;
}

/// In Hindi, swaps the English `error` (and `message`) of a server answer
/// with a known [kServerErrorText] code for the app's Hindi text, keeping the
/// server's words in `serverError`. Changes nothing in English, or for a code
/// the app does not know.
void localizeServerError(Map<String, dynamic> res) {
  if (L10n.isEnglish) return;
  final hi = serverErrorText(res);
  if (hi == null) return;
  if (res['error'] is String) {
    res['serverError'] = res['error'];
    res['error'] = hi;
  }
  if (res['message'] is String) res['message'] = hi;
}
