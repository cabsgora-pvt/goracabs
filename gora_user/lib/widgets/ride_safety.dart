import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/l10n.dart';
import '../screens/emergency_actions_screen.dart' show sosSmsUri;
import '../utils/share_origin.dart';
import 'premium.dart';
import 'ride_ui/ride_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Rider safety on the live ride (goraadmin lib/ride-check, lib/trip-share):
//
//  • RideCheck: the server noticed a long stop or the car going a different
//    way and asks "Is everything OK?" — GET /rides/{id} carries `rideCheck`
//    {id, kind, at} until the rider answers. "I'm OK" closes it; "Get help"
//    opens the SOS screen (and tells Gora).
//  • Auto-share: with "Share my rides automatically" on, the server texts the
//    live link to the rider's emergency contacts when the ride starts. When it
//    could not (no SMS set up) the ride's `autoShare.manual` is true and the
//    live ride shows a one-tap "Share with <contacts>" banner instead.
// ─────────────────────────────────────────────────────────────────────────────

/// The RideCheck question the rider still has to answer, or null.
Map<String, dynamic>? openRideCheckOf(Map<String, dynamic>? ride) {
  if (ride == null || (ride['status'] ?? '').toString() != 'ongoing') return null;
  final c = ride['rideCheck'];
  if (c is! Map) return null;
  final id = (c['id'] ?? '').toString();
  if (id.isEmpty) return null;
  return {'id': id, 'kind': (c['kind'] ?? '').toString(), 'at': c['at']};
}

/// The line under "Is everything OK?" for a check of [kind].
String rideCheckMessage(String kind) => kind == 'deviation'
    ? 'Your ride seems to be going a different way.'
    : 'Your ride has been stopped for a while.';

/// "Is everything OK?" with "I'm OK" and "Get help".
class RideCheckCard extends StatelessWidget {
  final String kind;
  final bool busy;
  final VoidCallback onOk;
  final VoidCallback onHelp;
  const RideCheckCard({super.key, required this.kind, required this.onOk, required this.onHelp, this.busy = false});

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const ValueKey('ride-check-card'),
      color: Theme.of(context).cardColor,
      elevation: 6,
      shadowColor: Colors.black38,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Container(
              width: 40, height: 40,
              decoration: BoxDecoration(color: RideUi.accent(context).withValues(alpha: 0.1), shape: BoxShape.circle),
              child: Icon(Icons.health_and_safety_rounded, color: RideUi.accent(context)),
            ),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Is everything OK?'.tr, style: RideUi.title(context, size: 17)),
              const SizedBox(height: 2),
              Text(rideCheckMessage(kind).tr, style: RideUi.caption(context, size: 13)),
            ])),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: OutlinedButton.icon(
              key: const ValueKey('ride-check-help'),
              onPressed: busy ? null : onHelp,
              icon: const Icon(Icons.sos_rounded, size: 18),
              label: Text('Get help'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.red[700],
                side: BorderSide(color: Colors.red.shade300),
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            )),
            const SizedBox(width: 10),
            Expanded(child: ElevatedButton.icon(
              key: const ValueKey('ride-check-ok'),
              onPressed: busy ? null : onOk,
              icon: const Icon(Icons.check_rounded, size: 18),
              label: Text("I'm OK".tr, maxLines: 1, overflow: TextOverflow.ellipsis),
              style: ElevatedButton.styleFrom(
                backgroundColor: RideUi.ctaOf(context),
                foregroundColor: Colors.white,
                elevation: 0,
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            )),
          ]),
        ]),
      ),
    );
  }
}

// ── Auto-share ───────────────────────────────────────────────────────────────

/// The rider's "Share my rides automatically" choices, in the order shown.
const autoShareModes = ['off', 'always', 'night'];

/// What a mode is called in the app (shown with .tr).
String autoShareModeLabel(String mode) => switch (mode) {
      'always' => 'Every ride',
      'night' => 'Only at night (10 PM–6 AM)',
      _ => 'Off',
    };

/// Should the live ride offer the one-tap share? Only while it is under way,
/// when the server shared nothing itself, and the rider has contacts.
bool showTripShareBanner(Map<String, dynamic>? ride) {
  if (ride == null || (ride['status'] ?? '').toString() != 'ongoing') return false;
  final a = ride['autoShare'];
  if (a is! Map || a['manual'] != true) return false;
  final n = a['contacts'];
  return n is num && n > 0;
}

/// "Asha", "Asha and Ravi", "Asha, Ravi and 2 more".
String contactNamesLine(List<Map<String, String>> contacts) {
  final names = contacts.map((c) => (c['name'] ?? '').trim()).where((n) => n.isNotEmpty).toList();
  if (names.isEmpty) return 'your emergency contacts'.tr;
  if (names.length == 1) return names.first;
  if (names.length == 2) return '{a} and {b}'.trf({'a': names[0], 'b': names[1]});
  return '{a}, {b} and {n} more'.trf({'a': names[0], 'b': names[1], 'n': names.length - 2});
}

/// The text the contacts get with the live link.
String tripShareText(String link) => 'I am on a Gora ride. Follow it live here: {link}'.trf({'link': link});

/// "Share this ride with Asha and Ravi" — one tap opens WhatsApp / SMS.
class TripShareBanner extends StatelessWidget {
  final String names;
  final VoidCallback onShare;
  final VoidCallback onDismiss;
  const TripShareBanner({super.key, required this.names, required this.onShare, required this.onDismiss});

  @override
  Widget build(BuildContext context) {
    final accent = RideUi.accent(context);
    return Container(
      key: const ValueKey('trip-share-banner'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.25)),
      ),
      child: Row(children: [
        Icon(Icons.share_location_rounded, color: accent, size: 22),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Share this ride with {names}'.trf({'names': names}),
              style: RideUi.body(context, size: 13.5, weight: FontWeight.w800)),
          const SizedBox(height: 2),
          Text('They can follow it live until it ends.'.tr, style: RideUi.caption(context, size: 12)),
        ])),
        TextButton(
          key: const ValueKey('trip-share-now'),
          onPressed: onShare,
          child: Text('Share'.tr, style: TextStyle(fontWeight: FontWeight.w800, color: accent)),
        ),
        IconButton(
          key: const ValueKey('trip-share-dismiss'),
          tooltip: 'Close'.tr,
          visualDensity: VisualDensity.compact,
          onPressed: onDismiss,
          icon: Icon(Icons.close_rounded, size: 18, color: RideUi.muted(context)),
        ),
      ]),
    );
  }
}

/// WhatsApp, a text to [phones], or the share sheet, with the live [link].
Future<void> shareRideWithContacts(BuildContext context, {required String link, required List<String> phones}) async {
  final text = tripShareText(link);
  final how = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: Theme.of(context).cardColor,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(
          padding: const EdgeInsets.all(14),
          child: Text('Share live ride'.tr, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
        ),
        ListTile(
          key: const ValueKey('trip-share-wa'),
          leading: const Icon(Icons.chat_outlined, color: Color(0xFF25D366)),
          title: const Text('WhatsApp'),
          onTap: () => Navigator.pop(ctx, 'wa'),
        ),
        ListTile(
          key: const ValueKey('trip-share-sms'),
          leading: Icon(Icons.sms_outlined, color: Theme.of(ctx).colorScheme.primary),
          title: Text(phones.isEmpty ? 'Text message'.tr : 'Text my emergency contacts ({n})'.trf({'n': phones.length})),
          onTap: () => Navigator.pop(ctx, 'sms'),
        ),
        ListTile(
          leading: Icon(Icons.share_outlined, color: Theme.of(ctx).colorScheme.primary),
          title: Text('More options'.tr),
          onTap: () => Navigator.pop(ctx, 'share'),
        ),
      ]),
    ),
  );
  if (how == null || !context.mounted) return;
  var opened = false;
  try {
    if (how == 'sms') {
      opened = await launchUrl(sosSmsUri(phones, text));
    } else if (how == 'wa') {
      opened = await launchUrl(Uri.parse('https://wa.me/?text=${Uri.encodeComponent(text)}'),
          mode: LaunchMode.externalApplication);
    }
  } catch (_) {
    opened = false;
  }
  if ((how == 'share' || !opened) && context.mounted) {
    await Share.share(text, subject: 'My live Gora ride'.tr, sharePositionOrigin: shareOriginOf(context));
  }
}

/// Settings → "Share my rides automatically": Off / Every ride / Only at night.
/// Returns the mode picked, or null when the rider closed the sheet.
Future<String?> showAutoShareSheet(BuildContext context,
    {required String current, required bool smsReady, required int contacts, VoidCallback? onAddContacts}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Premium.page(context),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 12),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text('Share my rides automatically'.tr, style: Premium.title(ctx, size: 20)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              (smsReady
                      ? 'When a ride starts, your emergency contacts get a text with a link to follow it live.'
                      : 'When a ride starts, you get a one-tap button to send your emergency contacts a link to follow it live.')
                  .tr,
              style: Premium.label(ctx, size: 12.5),
            ),
          ),
          for (final m in autoShareModes)
            ListTile(
              key: ValueKey('auto-share-$m'),
              title: Text(autoShareModeLabel(m).tr, style: Premium.body(ctx, size: 15.5, weight: FontWeight.w700)),
              trailing: Icon(m == current ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                  color: m == current ? Premium.accent(ctx) : Premium.muted(ctx)),
              onTap: () => Navigator.pop(ctx, m),
            ),
          if (contacts == 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
              child: Row(children: [
                Icon(Icons.info_outline_rounded, size: 18, color: Colors.orange[800]),
                const SizedBox(width: 8),
                Expanded(child: Text('Add an emergency contact first, so there is someone to share with.'.tr,
                    key: const ValueKey('auto-share-no-contacts'),
                    style: Premium.label(ctx, size: 12.5, color: Colors.orange[800]))),
                if (onAddContacts != null)
                  TextButton(
                    onPressed: () {
                      Navigator.pop(ctx);
                      onAddContacts();
                    },
                    child: Text('Add'.tr),
                  ),
              ]),
            ),
        ]),
      ),
    ),
  );
}
