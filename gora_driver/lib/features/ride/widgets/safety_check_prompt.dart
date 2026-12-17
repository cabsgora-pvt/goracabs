import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';
import '../../../l10n/l10n.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Safety check on the live ride (goraadmin lib/ride-check): the server noticed
// a long stop or the car going off the route and asks the driver "Are you
// OK?" — GET /rides/{id}?lite=1 carries `rideCheck` {id, kind, at} until the
// driver answers. "I'm OK" closes it; "SOS" tells Gora and opens SOS.
//
// Not the home screen's "Check if I can get rides" (features/home …ride_check):
// a different thing, hence the different name here.
// ─────────────────────────────────────────────────────────────────────────────

/// The safety check the driver still has to answer, or null.
Map<String, String>? openSafetyCheckOf(Map<String, dynamic>? doc) {
  if (doc == null || (doc['status'] ?? '').toString() != 'ongoing') return null;
  final c = doc['rideCheck'];
  if (c is! Map) return null;
  final id = (c['id'] ?? '').toString();
  if (id.isEmpty) return null;
  return {'id': id, 'kind': (c['kind'] ?? '').toString()};
}

/// The line under "Are you OK?" for a check of [kind].
String safetyCheckMessage(String kind) => kind == 'deviation'
    ? 'You seem to be off the route of this ride.'
    : 'You have been stopped for a while on this ride.';

/// "Are you OK?" with "SOS" and "I'm OK".
class SafetyCheckPrompt extends StatelessWidget {
  final String kind;
  final bool busy;
  final VoidCallback onOk;
  final VoidCallback onSos;
  const SafetyCheckPrompt({super.key, required this.kind, required this.onOk, required this.onSos, this.busy = false});

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const ValueKey('safety-check-prompt'),
      color: AppColors.white,
      elevation: 6,
      shadowColor: Colors.black38,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Container(
              width: 38, height: 38,
              decoration: BoxDecoration(color: AppColors.primaryInk.withValues(alpha: 0.12), shape: BoxShape.circle),
              child: Icon(Icons.health_and_safety_rounded, color: AppColors.primaryInk),
            ),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Are you OK?'.tr,
                  style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800, color: AppColors.textDark)),
              const SizedBox(height: 2),
              Text(safetyCheckMessage(kind).tr, style: TextStyle(fontSize: 13, color: AppColors.textGrey)),
            ])),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: OutlinedButton(
              key: const ValueKey('safety-check-sos'),
              onPressed: busy ? null : onSos,
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.red,
                side: const BorderSide(color: AppColors.red),
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: const Text('SOS', style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: 0.5)),
            )),
            const SizedBox(width: 10),
            Expanded(child: FilledButton(
              key: const ValueKey('safety-check-ok'),
              onPressed: busy ? null : onOk,
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.green,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: Text("I'm OK".tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w800)),
            )),
          ]),
        ]),
      ),
    );
  }
}
