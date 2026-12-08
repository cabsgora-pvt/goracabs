import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../services/live_location_share.dart';
import 'fleet_perks.dart' show kBlackCta;
import 'ride_tokens.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Live location in the ride chat (rider side): the sheet behind the 📍, the
// "Sharing live location" bar above the input, and the location bubble. The
// sharing itself: services/live_location_share.dart.
// ─────────────────────────────────────────────────────────────────────────────

const _liveRed = Color(0xFFDC2626);

/// Is [m] (a chat message from the server) a location share?
bool isLocationMessage(Map m) => m['kind'] == 'location';

/// "10:43 AM" on this phone's clock; '' when [t] is not a time.
String chatTime(Object? t) {
  final d = (t is DateTime ? t : DateTime.tryParse('${t ?? ''}'))?.toLocal();
  if (d == null) return '';
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
}

/// The sheet behind the 📍: share (true), stop (false), or nothing (null).
Future<bool?> showShareLocationSheet(BuildContext context, {required String driverName, LiveShare? sharing}) {
  return showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    // Its own height (Hindi, big text, a short phone): scrolls if it must.
    isScrollControlled: true,
    backgroundColor: RideUi.surface(context),
    builder: (ctx) {
      final dark = Theme.of(ctx).brightness == Brightness.dark;
      final cta = dark ? RideUi.accent(ctx) : kBlackCta;
      final on = sharing != null;
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(color: _liveRed.withValues(alpha: 0.12), shape: BoxShape.circle),
                child: const Icon(Icons.share_location_rounded, color: _liveRed),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(on ? "You're sharing your live location".tr : 'Share live location'.tr,
                    style: RideUi.title(ctx, size: 18)),
              ),
            ]),
            const SizedBox(height: 14),
            Text(
              on
                  ? 'Until {time}. It stops by itself when your ride starts.'.trf({'time': chatTime(sharing.until)})
                  : '{name} sees where you are on a map, live, until your ride starts (30 min at most).'
                      .trf({'name': driverName}),
              style: RideUi.body(ctx, size: 14.5, weight: FontWeight.w500),
            ),
            if (!on) ...[
              const SizedBox(height: 10),
              _Note(icon: Icons.phone_android_rounded, text: 'Keep the Gora app open so it stays live.'.tr),
              const SizedBox(height: 6),
              _Note(icon: Icons.info_outline_rounded, text: 'Your pickup point and fare do not change.'.tr),
            ],
            const SizedBox(height: 18),
            SizedBox(
              height: 50,
              child: FilledButton(
                key: ValueKey(on ? 'live-share-sheet-stop' : 'live-share-go'),
                style: FilledButton.styleFrom(
                  backgroundColor: on ? _liveRed : cta,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: () => Navigator.pop(ctx, !on),
                child: Text(on ? 'Stop sharing'.tr : 'Share live location'.tr,
                    style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(height: 6),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(on ? 'Keep sharing'.tr : 'Cancel'.tr, style: RideUi.body(ctx, size: 14.5)),
            ),
          ]),
        ),
      );
    },
  );
}

class _Note extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Note({required this.icon, required this.text});
  @override
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 17, color: RideUi.muted(context)),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: RideUi.caption(context, size: 13))),
      ]);
}

/// Above the input while the rider shares: who sees it, till when, Stop.
class LiveShareBar extends StatelessWidget {
  final LiveShare share;
  final String driverName;
  final VoidCallback onStop;
  const LiveShareBar({super.key, required this.share, required this.driverName, required this.onStop});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('live-share-bar'),
      padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
      decoration: BoxDecoration(
        color: _liveRed.withValues(alpha: Theme.of(context).brightness == Brightness.dark ? 0.18 : 0.07),
        border: Border(top: BorderSide(color: RideUi.divider(context))),
      ),
      child: Row(children: [
        const _LiveDot(),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('Sharing live location with {name}'.trf({'name': driverName}),
                maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.body(context, size: 13.5, weight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(
              'Updated {time} · until {until}'.trf({'time': chatTime(share.lastSent), 'until': chatTime(share.until)}),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: RideUi.caption(context, size: 12),
            ),
          ]),
        ),
        TextButton(
          key: const ValueKey('live-share-stop'),
          onPressed: onStop,
          style: TextButton.styleFrom(foregroundColor: _liveRed),
          child: Text('Stop'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
        ),
      ]),
    );
  }
}

class _LiveDot extends StatelessWidget {
  const _LiveDot();
  @override
  Widget build(BuildContext context) => Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(
          color: _liveRed,
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: _liveRed.withValues(alpha: 0.35), blurRadius: 0, spreadRadius: 4)],
        ),
      );
}

/// A location share in the chat: live or ended, and when it last moved.
class LocationBubble extends StatelessWidget {
  final Map message;
  final bool mine;
  const LocationBubble({super.key, required this.message, required this.mine});

  @override
  Widget build(BuildContext context) {
    final live = message['live'] == true;
    final ink = mine ? Colors.white : RideUi.ink(context);
    final soft = mine ? Colors.white70 : RideUi.muted(context);
    final at = chatTime(message['locAt'] ?? message['createdAt']);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: mine ? Colors.white.withValues(alpha: 0.16) : _liveRed.withValues(alpha: 0.10),
          shape: BoxShape.circle,
        ),
        child: Icon(live ? Icons.share_location_rounded : Icons.location_on_outlined, color: mine ? Colors.white : _liveRed),
      ),
      const SizedBox(width: 10),
      Flexible(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text('Live location'.tr, style: TextStyle(color: ink, fontSize: 14.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 3),
          Row(mainAxisSize: MainAxisSize.min, children: [
            if (live) ...[
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: mine ? Colors.white : _liveRed, shape: BoxShape.circle),
              ),
              const SizedBox(width: 5),
            ],
            Flexible(
              child: Text(
                (live ? 'Live · updated {time}' : 'Ended · last updated {time}').trf({'time': at}),
                key: const ValueKey('location-status'),
                style: TextStyle(color: soft, fontSize: 12.5, fontWeight: FontWeight.w500),
              ),
            ),
          ]),
        ]),
      ),
    ]);
  }
}
