import 'package:shared_preferences/shared_preferences.dart';

/// What this phone keeps for the signed-in rider: their emergency contacts
/// (the SOS screen calls from this copy when offline), saved places (Home,
/// Work, Office, Other) and the Home / Work changes not yet sent, the people
/// they booked rides for, the recent places they hid, a coupon picked for
/// the next booking.
///
/// It belongs to that rider. A different rider signing in on the same phone
/// used to get all of it: the last rider's emergency contacts (and SOS
/// calling them), their places — and the next sync sent the last rider's
/// Home / Work, and their unsent changes, up to the new account as its own.
/// Now the phone remembers whose it is, and a sign-in by anyone else starts
/// from nothing. The same rider signing in again keeps it (contacts and
/// places added offline are still waiting to go up).
class RiderLocalData {
  RiderLocalData._();

  /// Whose data this phone holds (the account id).
  static const ownerKey = 'rider_data_owner_v1';

  /// The rider's own lists, by the key each is kept under.
  static const keys = [
    'fav_locations', // saved places (home screen)
    'saved_places_pending_v1', // SavedPlacesSync: changes still to send
    'saved_places_synced_v1', // SavedPlacesSync: first upload done
    'sos_contacts_v1', // EmergencyContactsStore
    'recent_passengers_v1', // RecentPassengers ("booking for")
    'home_hidden_recents', // HiddenRecents
    'pending_coupon_v1', // PendingCoupon
    'chat_blocked_rides_v1', // ChatBlockStore: chats blocked on this phone
  ];

  /// The account id in a server user object (`id` from verify-otp, `_id`
  /// from the profile), or '' when it has none.
  static String idOf(Object? user) {
    if (user is! Map) return '';
    return '${user['id'] ?? user['_id'] ?? ''}'.trim();
  }

  /// A sign-in (OTP) of [userId] answered. Data kept for another account —
  /// or for no account known, left from before this phone kept track — is
  /// dropped; then it is [userId]'s.
  static Future<void> signedIn(String userId) async {
    if (userId.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(ownerKey) != userId) {
        for (final k in keys) {
          await prefs.remove(k);
        }
      }
      await prefs.setString(ownerKey, userId);
    } catch (_) {}
  }

  /// The rider already signed in (their profile loaded): what the phone holds
  /// is theirs when nobody is on record yet — an app updated from a build
  /// that did not keep track. Never drops anything.
  static Future<void> adopt(String userId) async {
    if (userId.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(ownerKey) == null) await prefs.setString(ownerKey, userId);
    } catch (_) {}
  }
}
