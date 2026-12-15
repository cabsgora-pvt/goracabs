import 'package:flutter/material.dart';

import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';
import '../../account/pages/face_single_capture_page.dart';

/// C1: the face check happens at the pickup, before the ride starts — never
/// mid-trip. (Mid-trip checks went unanswered while driving and cancelled
/// rides on the road.)
enum PickupFace {
  /// Matched, or not needed for this ride: the ride may start.
  verified,
  /// Did not match: the server gave the ride to another captain.
  reassigned,
  /// Answered after the deadline, or the time ran out: ask again.
  late,
  /// The check could not be made (no internet, server error): ask again.
  failed,
}

const pickupFaceReassignedText = 'This ride was given to another captain because the face check did not match';
const pickupFaceLateText = 'The face check took too long. Please try again.';
const pickupFaceFailedText = "Couldn't check your face right now. Check your internet and try again.";
const pickupFaceNeededText = 'Verify your face to start this ride';
const pickupFaceNeededDetail = 'A quick photo at the pickup confirms you are the captain on this ride. The OTP opens after it.';

class PickupFaceCheck {
  PickupFaceCheck._();

  /// Opens the camera for the attempt and gives back face-respond's reply
  /// (or {matched:false, timedOut:true} when the time runs out). A test
  /// replaces it.
  @visibleForTesting
  static Future<Map<String, dynamic>?> Function(BuildContext context, String attemptId, int deadlineSec) capture = _capture;

  static Future<Map<String, dynamic>?> _capture(BuildContext context, String attemptId, int deadlineSec) =>
      Navigator.push<Map<String, dynamic>>(context, MaterialPageRoute(
        builder: (_) => FaceSingleCapturePage(
          title: 'Identity check'.tr,
          subtitle: 'Look straight at the camera to start this ride'.tr,
          deadlineSec: deadlineSec,
          submit: (embedding, photoUrl) => DriverApiService.respondFaceVerification(attemptId, embedding, photoUrl),
        ),
      ));

  /// Asks the server whether this ride needs the check (stage=pickup) and,
  /// if so, takes it. A server that does not know the pickup check answers
  /// {required:false} — the ride starts as before (and a server that wants
  /// it refuses the start with FACE_CHECK_REQUIRED, which comes back here).
  static Future<PickupFace> run(BuildContext context, String rideId) async {
    final Map<String, dynamic> due;
    try {
      due = await DriverApiService.checkFaceVerificationDue(rideId, stage: 'pickup');
    } catch (_) {
      return PickupFace.failed;
    }
    if (due['error'] != null || due['_status'] != null) return PickupFace.failed;
    if (due['required'] != true) return PickupFace.verified;
    final attemptId = due['attemptId']?.toString() ?? '';
    if (attemptId.isEmpty) return PickupFace.failed;
    final deadlineSec = (due['deadlineSec'] as num?)?.toInt() ?? 120;
    if (!context.mounted) return PickupFace.failed;
    return outcomeOf(await capture(context, attemptId, deadlineSec.clamp(10, 600)));
  }

  /// What face-respond's reply means for the ride.
  static PickupFace outcomeOf(Map<String, dynamic>? res) {
    if (res == null) return PickupFace.failed;
    if (res['matched'] == true) return PickupFace.verified;
    if (res['reassigned'] == true) return PickupFace.reassigned;
    if (res['late'] == true || res['timedOut'] == true) return PickupFace.late;
    return PickupFace.failed;
  }
}
