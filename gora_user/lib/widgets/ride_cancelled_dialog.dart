import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import 'ride_ui/ride_ui.dart';

/// Why a driver cancels, as the driver app sends it (in English — see
/// driverCancelReasons in the driver app). Listed here so each one has Hindi
/// (hi_ride.dart) and reaches the rider translated.
const kDriverCancelReasons = <String>[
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

/// Who cancelled [ride] when it was not the rider: 'driver', 'admin' (Gora
/// support) or 'system'. Null for the rider's own cancel, a ride that is not
/// cancelled, or a server that did not say — there is nothing to explain then.
String? cancelledByOther(Map<String, dynamic> ride) {
  if ((ride['status'] ?? '').toString() != 'cancelled') return null;
  final by = (ride['cancelledBy'] ?? '').toString();
  return const {'driver', 'admin', 'system'}.contains(by) ? by : null;
}

/// The dialog's heading for a cancel by [by].
String rideCancelledTitle(String by) => switch (by) {
      'driver' => 'Your driver cancelled the ride'.tr,
      'admin' => 'Ride cancelled by Gora support'.tr,
      _ => 'Your ride was cancelled'.tr,
    };

// A reason that is a code ("face_verification_failed"), not words.
final _codeLike = RegExp(r'^[a-z0-9]+(_[a-z0-9]+)+$');

/// Why the ride was cancelled, in words a rider can read, or null when the
/// server gave no reason worth showing. The system's own reasons are codes;
/// the known ones are put in words and any other code is left out.
String? rideCancelledReason(Map<String, dynamic> ride) {
  final reason = (ride['cancellationReason'] ?? '').toString().trim();
  if (reason.isEmpty || reason == 'Other') return null;
  switch (reason) {
    case 'face_verification_failed':
      return 'Your driver did not pass a safety check.'.tr;
    case 'driver_unreachable':
      return 'You told us you could not reach your driver.'.tr;
  }
  if (_codeLike.hasMatch(reason)) return null;
  return reason.tr;
}

/// What the rider chose on the "ride cancelled" dialog.
enum RideCancelledChoice { bookAgain, ok }

/// Tells the rider their ride was cancelled by someone else — the driver,
/// Gora support or the system — and why, when the server says. "Book again"
/// opens the same trip on its booking screen; "OK" (or system Back) just
/// closes. No fee is ever taken for a cancel the rider did not make, and the
/// dialog says so.
Future<RideCancelledChoice> showRideCancelledDialog(BuildContext context, Map<String, dynamic> ride) async {
  final by = cancelledByOther(ride) ?? 'system';
  final reason = rideCancelledReason(ride);
  final fee = ride['cancellationFee'];
  final noFee = fee == null || (fee is num && fee <= 0);
  final choice = await showDialog<RideCancelledChoice>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      key: const ValueKey('ride-cancelled-dialog'),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      contentPadding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
      actionsPadding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(by == 'admin' ? Icons.support_agent_rounded : Icons.cancel_outlined, size: 44, color: RideUi.ink(ctx)),
        const SizedBox(height: 12),
        Text(rideCancelledTitle(by),
            key: const ValueKey('ride-cancelled-title'),
            textAlign: TextAlign.center,
            style: RideUi.title(ctx, size: 19)),
        if (reason != null) ...[
          const SizedBox(height: 8),
          Text('Reason: {reason}'.trf({'reason': reason}),
              key: const ValueKey('ride-cancelled-reason'),
              textAlign: TextAlign.center,
              style: RideUi.body(ctx, size: 14)),
        ],
        if (noFee) ...[
          const SizedBox(height: 8),
          Text('No cancellation fee was charged.'.tr,
              textAlign: TextAlign.center, style: RideUi.caption(ctx, size: 13)),
        ],
      ]),
      actions: [
        PrimaryRideButton(
          key: const ValueKey('ride-cancelled-book-again'),
          label: 'Book again'.tr,
          height: 48,
          onPressed: () => Navigator.of(ctx).pop(RideCancelledChoice.bookAgain),
        ),
        const SizedBox(height: 6),
        SizedBox(
          width: double.infinity,
          child: TextButton(
            key: const ValueKey('ride-cancelled-ok'),
            onPressed: () => Navigator.of(ctx).pop(RideCancelledChoice.ok),
            child: Text('OK'.tr),
          ),
        ),
      ],
    ),
  );
  return choice ?? RideCancelledChoice.ok;
}
