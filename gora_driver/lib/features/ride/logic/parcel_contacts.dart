// ─────────────────────────────────────────────────────────────────────────────
// Who the driver deals with on a parcel: the sender at pickup, then whoever is
// at the drop.
//
// The rider app no longer asks for a receiver (Rapido-style): a new parcel
// comes with no receiverName / receiverPhone, and the drop OTP goes to the
// rider, who passes it on to whoever takes the parcel. The delivery screen
// used to show "Receiver" with no call button on the way to the drop, and a
// "Name —" line. Without a receiver, the driver's one number to ring is the
// sender's — the rider who booked. Parcels booked with a receiver (older rider
// apps) keep it.
// ─────────────────────────────────────────────────────────────────────────────

import '../../../l10n/l10n.dart';
import '../../../models/models.dart';
import '../widgets/ride_shell.dart';

/// The parcel was booked with a receiver: a name or a phone that is not blank.
bool parcelHasReceiver(RideRequestModel r) =>
    r.receiverName.trim().isNotEmpty || r.receiverPhone.trim().isNotEmpty;

/// The sender's name: the one typed in at booking, else the rider's own.
String _senderName(RideRequestModel r) {
  if (r.senderName.trim().isNotEmpty) return r.senderName.trim();
  if (r.userName.trim().isNotEmpty) return r.userName.trim();
  return 'Sender'.tr;
}

/// The person at the pickup. Only the account holder (the rider who booked)
/// has an uploaded photo, so it is theirs.
RideContact parcelSenderContact(RideRequestModel r) => RideContact(
      name: _senderName(r),
      phone: r.senderPhone.trim().isNotEmpty ? r.senderPhone : r.userPhone,
      role: 'Sender',
      picUrl: r.userProfilePicUrl,
    );

/// The person to reach on the way to the drop: the receiver when the parcel
/// has one, as before; otherwise the sender — on the number the rider's own
/// "Call rider" button rings (the account phone), the typed sender phone only
/// when that is missing.
RideContact parcelDropContact(RideRequestModel r) {
  if (parcelHasReceiver(r)) {
    return RideContact(
      name: r.receiverName.trim().isNotEmpty ? r.receiverName.trim() : 'Receiver',
      phone: r.receiverPhone,
      role: 'Receiver',
    );
  }
  return RideContact(
    name: _senderName(r),
    phone: r.userPhone.trim().isNotEmpty ? r.userPhone : r.senderPhone,
    role: 'Sender',
    picUrl: r.userProfilePicUrl,
  );
}
