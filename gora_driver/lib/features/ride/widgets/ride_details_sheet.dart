import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';
import '../../../l10n/l10n.dart';
import '../../../models/models.dart';
import '../../../utils/format_minutes.dart';
import '../../../widgets/captain_ui/cap_tokens.dart';
import '../logic/ride_actions.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The rider block of the ride screen, and everything about the ride in one
// sheet ("Ride details") — with the driver's own "Cancel ride" before the ride
// starts. Before v1.8 the screen showed a name and a phone button: the payment
// mode, the stops, who the ride was booked for and what the rider asked for
// were on the request card only, gone the moment it was accepted.
// ─────────────────────────────────────────────────────────────────────────────

/// "Cash — collect from rider" / "Paid from wallet" / "Paid online" (English;
/// shown through `.tr`).
String paymentModeLabel(String mode) => switch (mode) {
      'cash' => 'Cash — collect from rider',
      'wallet' => 'Paid from wallet',
      _ => 'Paid online',
    };

IconData paymentModeIcon(String mode) => switch (mode) {
      'cash' => Icons.payments_outlined,
      'wallet' => Icons.account_balance_wallet_outlined,
      _ => Icons.credit_card,
    };

/// The service, as a driver says it (English; shown through `.tr`).
String serviceName(String service) => switch (service) {
      'rental' => 'Rental',
      'outstation' => 'Outstation',
      'delivery' => 'Parcel',
      'hire_driver' => 'Hire driver',
      _ => 'Taxi',
    };

/// One line of the rider block: an icon and a short text (already translated).
class RiderFact {
  final IconData icon;
  final String text;
  final Color? color;
  const RiderFact(this.icon, this.text, {this.color});
  @override
  String toString() => text;
}

String _plural(int n, String one, String many) => n == 1 ? one.tr : many.trf({'n': n});

/// What the ride screen shows about the job under the rider's name: how they
/// pay, who it is for, the stops and passengers, and what they asked for.
List<RiderFact> riderBlockFacts(RideRequestModel r) => [
      RiderFact(paymentModeIcon(r.paymentMode), paymentModeLabel(r.paymentMode).tr,
          color: r.paymentMode == 'cash' ? AppColors.green : null),
      if (r.isForOther)
        RiderFact(Icons.person_pin_circle_rounded, 'For {name}'.trf({'name': r.passengerName.trim()}),
            color: Cap.accent),
      if (r.stops.isNotEmpty) RiderFact(Icons.more_horiz_rounded, _plural(r.stops.length, '1 stop', '{n} stops')),
      if (r.numPassengers > 1)
        RiderFact(Icons.people_alt_outlined, _plural(r.numPassengers, '1 passenger', '{n} passengers')),
      for (final p in r.preferences) RiderFact(Icons.sticky_note_2_outlined, p.tr),
    ];

/// The rider block's facts as small chips.
class RiderFactsWrap extends StatelessWidget {
  final List<RiderFact> facts;
  const RiderFactsWrap(this.facts, {super.key});
  @override
  Widget build(BuildContext context) => Wrap(spacing: 6, runSpacing: 6, children: [
        for (final f in facts)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: (f.color ?? Cap.ink).withValues(alpha: f.color == null ? 0.06 : 0.10),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(f.icon, size: 14, color: f.color ?? Cap.ink),
              const SizedBox(width: 4),
              Flexible(
                child: Text(f.text, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: Cap.body(size: 12, weight: FontWeight.w800, color: f.color ?? Cap.ink)),
              ),
            ]),
          ),
      ]);
}

/// "Ride details": the rider, how they pay, the route with every stop, the
/// ride itself, what they asked for — and, before the start, "Cancel ride".
class RideDetailsSheet extends StatelessWidget {
  final RideRequestModel ride;
  /// Before the start: the driver may cancel. Null hides the button.
  final VoidCallback? onCancel;
  const RideDetailsSheet({super.key, required this.ride, this.onCancel});

  static Future<void> show(BuildContext context, RideRequestModel ride, {VoidCallback? onCancel}) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Cap.surface,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
        builder: (_) => RideDetailsSheet(ride: ride, onCancel: onCancel),
      );

  @override
  Widget build(BuildContext context) {
    final r = ride;
    final media = MediaQuery.of(context);
    final rows = <Widget>[];
    void section(String title, List<Widget> children) {
      if (children.isEmpty) return;
      rows.add(Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 6),
        child: Text(title.tr.toUpperCase(), style: Cap.overline()),
      ));
      rows.addAll(children);
    }

    // ── Rider ──
    section('Rider', [
      _line(Icons.person_outline, r.isForOther ? 'Passenger'.tr : 'Rider'.tr, r.travellerName),
      if (r.isForOther) _line(Icons.how_to_reg_outlined, 'Booked by'.tr, r.userName),
      if (r.riderRating > 0) _line(Icons.star_rounded, 'Rating'.tr, r.riderRating.toStringAsFixed(1),
          iconColor: Cap.amber),
      _line(paymentModeIcon(r.paymentMode), 'Payment'.tr, paymentModeLabel(r.paymentMode).tr),
    ]);

    // ── Route ──
    section('Route', [
      _line(Icons.radio_button_checked, 'Pickup'.tr, r.pickupAddress, iconColor: AppColors.green),
      for (final (i, s) in r.stops.indexed)
        _line(Icons.trip_origin, 'Stop {n}'.trf({'n': i + 1}), (s['address'] ?? '').toString(),
            iconColor: AppColors.orange),
      if (r.dropAddress.trim().isNotEmpty)
        _line(Icons.location_on, 'Drop'.tr, r.dropAddress, iconColor: AppColors.red),
    ]);

    // ── The ride ──
    String? when(String iso) {
      final t = DateTime.tryParse(iso)?.toLocal();
      if (t == null) return null;
      return '${t.day}/${t.month} · ${t.hour == 0 ? 12 : (t.hour > 12 ? t.hour - 12 : t.hour)}:'
          '${t.minute.toString().padLeft(2, '0')} ${t.hour >= 12 ? 'PM' : 'AM'}';
    }
    section('Ride', [
      _line(Icons.local_taxi_outlined, 'Service'.tr,
          [serviceName(r.service).tr, if (r.vehicleTypeName.isNotEmpty) r.vehicleTypeName].join(' · ')),
      if (r.distanceKm > 0 || r.durationMin > 0)
        _line(Icons.route, 'Distance'.tr, [
          if (r.distanceKm > 0) '{n} km'.trf({'n': r.distanceKm.toStringAsFixed(1)}),
          if (r.durationMin > 0) formatMinutes(r.durationMin),
        ].join(' · ')),
      if (r.service == 'outstation') ...[
        if (r.cityFrom.isNotEmpty || r.cityTo.isNotEmpty)
          _line(Icons.alt_route_rounded, 'Cities'.tr, '${r.cityFrom} → ${r.cityTo}'),
        _line(Icons.sync_alt_rounded, 'Type'.tr, r.tripType == 'round_trip' ? 'Two-way'.tr : 'One way'.tr),
        if (when(r.departureAt) case final d?) _line(Icons.event_outlined, 'Leaves'.tr, d),
        if (r.tripType == 'round_trip')
          if (when(r.returnAt) case final d?) _line(Icons.event_repeat_outlined, 'Returns'.tr, d),
      ],
      if (r.numPassengers > 0)
        _line(Icons.people_alt_outlined, 'Passengers'.tr, '${r.numPassengers}'),
      if (r.service == 'rental' && (r.packageHours > 0 || r.packageKm > 0))
        _line(Icons.timer_outlined, 'Package'.tr, '{h} hr · {km} km'.trf({'h': r.packageHours, 'km': r.packageKm})),
      if (r.service == 'hire_driver') ...[
        if (r.hireTotalHours > 0) _line(Icons.timer_outlined, 'Hours'.tr, '{h} hr'.trf({'h': r.hireTotalHours})),
        if (r.transmission.trim().isNotEmpty)
          _line(Icons.settings_outlined, 'Gearbox'.tr,
              r.transmission.toLowerCase().startsWith('auto') ? 'Automatic'.tr : 'Manual'.tr),
      ],
      if (r.service == 'delivery') ...[
        _line(Icons.inventory_2_outlined, 'Item'.tr, r.itemType.isNotEmpty ? r.itemType : 'Parcel'.tr),
        if (r.isFragile) _line(Icons.warning_amber, 'Care'.tr, 'Fragile — handle carefully'.tr, iconColor: AppColors.orange),
        if (r.codAmount > 0) _line(Icons.payments, 'COD'.tr, '₹${r.codAmount.toStringAsFixed(0)}'),
      ],
    ]);

    // ── What the rider asked for ──
    section('Rider preferences', [
      if (r.preferences.isEmpty)
        Text('No special requests'.tr, style: Cap.caption(size: 13))
      else
        RiderFactsWrap([for (final p in r.preferences) RiderFact(Icons.sticky_note_2_outlined, p.tr)]),
    ]);

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: media.size.height * 0.88),
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 10, 20, 16 + media.viewPadding.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(
              color: Cap.muted.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(2)))),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: Text('Ride details'.tr, style: Cap.title(size: 20))),
            IconButton(
              tooltip: 'Close'.tr,
              onPressed: () => Navigator.pop(context),
              icon: Icon(Icons.close_rounded, color: Cap.muted),
            ),
          ]),
          Flexible(
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
            ),
          ),
          if (onCancel != null) ...[
            const SizedBox(height: 14),
            OutlinedButton.icon(
              key: const Key('details-cancel-ride'),
              onPressed: () {
                Navigator.pop(context);
                onCancel!();
              },
              icon: const Icon(Icons.close_rounded, color: AppColors.red),
              label: Text('Cancel ride'.tr,
                  style: const TextStyle(color: AppColors.red, fontWeight: FontWeight.w800)),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(double.infinity, 48),
                side: BorderSide(color: AppColors.red.withValues(alpha: 0.5)),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
            ),
          ],
        ]),
      ),
    );
  }

  Widget _line(IconData icon, String label, String value, {Color? iconColor}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: iconColor ?? Cap.muted),
          const SizedBox(width: 10),
          SizedBox(width: 92, child: Text(label, style: Cap.caption(size: 12.5))),
          Expanded(child: Text(value, style: Cap.body(size: 13.5))),
        ]),
      );
}

/// Asks the driver why they are cancelling. Resolves to the English reason
/// (what the server stores) once confirmed, or null when they go back.
Future<String?> showDriverCancelSheet(BuildContext context) => showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      // The sheet draws its own white card, with the close (X) above it on
      // the dimmed screen.
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (_) => const DriverCancelSheet(),
    );

/// "Cancel ride": the reasons as a list with a radio on the right, then
/// "Go back" | "Cancel ride" across the bottom. Tapping a reason does not
/// cancel — an accidental tap in a moving car must not; "Cancel ride" stays
/// off until a reason is picked.
class DriverCancelSheet extends StatefulWidget {
  const DriverCancelSheet({super.key});
  @override
  State<DriverCancelSheet> createState() => _DriverCancelSheetState();
}

class _DriverCancelSheetState extends State<DriverCancelSheet> {
  String? _reason;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: media.size.height * 0.92),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 8, bottom: 4),
            child: IconButton(
              key: const Key('cancel-sheet-close'),
              tooltip: 'Go back'.tr,
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close_rounded, color: Colors.white, size: 30),
            ),
          ),
        ),
        Flexible(
          child: Material(
            color: Cap.surface,
            clipBehavior: Clip.antiAlias,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 14),
                child: Column(children: [
                  Text('Cancel ride'.tr, textAlign: TextAlign.center, style: Cap.title(size: 19)),
                  const SizedBox(height: 6),
                  Text('Please select a reason to cancel the ride'.tr,
                      textAlign: TextAlign.center, style: Cap.body(size: 14, weight: FontWeight.w500)),
                ]),
              ),
              Divider(height: 1, thickness: 1, color: Cap.divider),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Column(children: [
                    for (final reason in driverCancelReasons) ...[
                      _reasonRow(reason),
                      Divider(height: 1, thickness: 1, color: Cap.divider),
                    ],
                  ]),
                ),
              ),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: ElevatedButton(
                    key: const Key('cancel-sheet-go-back'),
                    onPressed: () => Navigator.pop(context),
                    style: _footStyle(Cap.tile, Cap.ink),
                    child: Text('Go back'.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5)),
                  ),
                ),
                Expanded(
                  child: ElevatedButton(
                    key: const Key('confirm-cancel-ride'),
                    onPressed: _reason == null ? null : () => Navigator.pop(context, _reason),
                    style: _footStyle(AppColors.red, Colors.white),
                    child: Text('Cancel ride'.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5)),
                  ),
                ),
              ]),
              SizedBox(height: media.viewPadding.bottom),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _reasonRow(String reason) {
    final picked = _reason == reason;
    return InkWell(
      key: ValueKey('cancel_reason_$reason'),
      onTap: () => setState(() => _reason = reason),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 15),
        child: Row(children: [
          Expanded(child: Text(reason.tr, style: Cap.body(size: 15, weight: picked ? FontWeight.w700 : FontWeight.w500))),
          const SizedBox(width: 12),
          Icon(picked ? Icons.radio_button_checked : Icons.radio_button_off,
              color: picked ? AppColors.red : Cap.muted, size: 24),
        ]),
      ),
    );
  }

  /// The two buttons across the bottom: square, flat, full height.
  static ButtonStyle _footStyle(Color bg, Color fg) => ElevatedButton.styleFrom(
        backgroundColor: bg,
        foregroundColor: fg,
        disabledBackgroundColor: bg.withValues(alpha: 0.35),
        disabledForegroundColor: fg.withValues(alpha: 0.8),
        elevation: 0,
        minimumSize: const Size.fromHeight(56),
        shape: const RoundedRectangleBorder(),
      );
}
