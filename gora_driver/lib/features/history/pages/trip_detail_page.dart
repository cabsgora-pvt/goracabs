import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../l10n/l10n.dart';
import '../../../models/models.dart';
import '../../../providers/driver_provider.dart';
import '../../../utils/format_minutes.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../ride/widgets/cash_not_paid_button.dart';
import '../lost_item.dart';
import '../ride_fare_lines.dart';
import '../ride_invoice.dart';
import '../ride_record.dart';
import 'history_page.dart' show outcomeColor, outcomeIcon, serviceIcon;
import '../../../utils/ride_code.dart';

/// "Ride details" for one past ride, for every service (taxi, rental,
/// outstation, parcel, hire a driver): what the driver earned, the fare line
/// by line with Gora's commission, payment, distance / time, pickup, stops and
/// drop, the rider, the service's own details, how it ended (with the cancel
/// reason) and a "Download invoice" button for completed rides.
class TripDetailPage extends StatelessWidget {
  final TripModel? trip;
  final RideRecord? ride;
  /// From the older list model (only its fields are shown).
  const TripDetailPage({super.key, required TripModel this.trip}) : ride = null;
  /// From a full history / earnings record.
  const TripDetailPage.record({super.key, required RideRecord this.ride}) : trip = null;

  RideRecord get _r => ride ?? RideRecord.fromTripModel(trip!);

  static InvoiceDriver _driverOf(BuildContext context) {
    try {
      final dp = Provider.of<DriverProvider>(context, listen: false);
      return InvoiceDriver(name: dp.name, vehicleNumber: dp.vehicleNumber);
    } catch (_) {
      return const InvoiceDriver();
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _r;
    final lines = fareLinesOf(r);
    final details = _serviceDetails(r);
    return Scaffold(
      appBar: blueAppBar('Ride details'.tr),
      backgroundColor: Cap.tile,
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _summary(r),
          if (r.isCompleted) ...[
            const SizedBox(height: 10),
            Row(children: [
              Expanded(child: CapStatCard(label: 'Distance'.tr, value: r.distanceKm > 0 ? '${_n(r.distanceKm)} km' : '—', icon: Icons.route_outlined, compact: true)),
              const SizedBox(width: 8),
              Expanded(child: CapStatCard(label: 'Ride time'.tr, value: r.durationMin > 0 ? formatMinutes(r.durationMin) : '—', icon: Icons.timer_outlined, compact: true)),
              const SizedBox(width: 8),
              Expanded(child: CapStatCard(label: 'Payment'.tr, value: r.paymentLabel, icon: Icons.payments_outlined, compact: true)),
            ]),
          ],
          if (lines.isNotEmpty) ...[
            const SizedBox(height: 10),
            _section(r.isCompleted ? 'Fare details'.tr : 'Fare'.tr, Column(children: [for (final l in lines) _fareRow(l)])),
          ],
          // C9: a cash ride the rider left without paying, within 48 hours.
          if (r.id.isNotEmpty &&
              cashReportOpen(
                completed: r.isCompleted,
                paymentMode: r.raw['paymentMode']?.toString(),
                completedAt: r.completedAt,
              )) ...[
            const SizedBox(height: 6),
            CashNotPaidButton(rideId: r.id, alreadyReported: cashAlreadyReported(r.raw)),
          ],
          // A rider's lost item report on this ride, and the driver's answer.
          if (r.id.isNotEmpty && lostItemLookup(completed: r.isCompleted, service: r.service, completedAt: r.completedAt))
            LostItemCard(key: ValueKey('lost_item_${r.id}'), rideId: r.id),
          if (r.isCancelled) ...[
            const SizedBox(height: 10),
            _section('Cancellation'.tr, Column(children: [
              _kv('Status'.tr, r.outcomeLabel),
              if (r.cancelReason.isNotEmpty) _kv('Reason'.tr, r.cancelReason),
              if (r.cancelledFrom.isNotEmpty) _kv('Cancelled at'.tr, _stage(r.cancelledFrom)),
              if (r.cancelledAt != null) _kv('Time'.tr, fmtDateTime(r.cancelledAt)),
            ])),
          ],
          const SizedBox(height: 10),
          _section('Route'.tr, Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (r.service == 'outstation' && (r.cityFrom.isNotEmpty || r.cityTo.isNotEmpty)) ...[
              Text('${r.cityFrom} → ${r.cityTo}', style: Cap.body(size: 13.5, weight: FontWeight.w800, color: AppColors.orange)),
              const SizedBox(height: 10),
            ],
            CapRoute(pickup: r.pickup.isNotEmpty ? r.pickup : '—', drop: r.drop, maxLines: 3),
            if (r.stops.isNotEmpty) ...[
              const SizedBox(height: 12),
              for (final (i, s) in r.stops.indexed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Container(
                      width: 20, height: 20, alignment: Alignment.center,
                      decoration: BoxDecoration(color: Cap.tile, shape: BoxShape.circle),
                      child: Text('${i + 1}', style: Cap.body(size: 10.5, weight: FontWeight.w900)),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(s, maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.body(size: 12.5, weight: FontWeight.w500))),
                  ]),
                ),
            ],
            const SizedBox(height: 8),
            if (r.id.isNotEmpty) _kv('Ride code'.tr, rideCode(r.id)),
            if (r.createdAt != null) _kv('Booked'.tr, fmtDateTime(r.createdAt)),
            if (r.scheduledAt != null) _kv('Scheduled for'.tr, fmtDateTime(r.scheduledAt)),
            if (r.startedAt != null) _kv('Started'.tr, fmtDateTime(r.startedAt)),
            if (r.completedAt != null) _kv('Ended'.tr, fmtDateTime(r.completedAt)),
          ])),
          if (details.isNotEmpty) ...[
            const SizedBox(height: 10),
            _section(r.serviceLabel, Column(children: [for (final (k, v) in details) _kv(k, v)])),
          ],
          const SizedBox(height: 10),
          // Rider
          CapCard(
            child: Row(children: [
              CapAvatar(name: r.riderName, url: r.riderPhotoUrl, radius: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(r.riderName, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 15, weight: FontWeight.w800)),
                  Text(r.passengerName.isNotEmpty ? 'Booked for {name}'.trf({'name': r.passengerName}) : 'Rider'.tr,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12)),
                ]),
              ),
              if (r.rating > 0)
                Row(mainAxisSize: MainAxisSize.min, children: List.generate(5, (i) => Icon(
                  i < r.rating ? Icons.star_rounded : Icons.star_border_rounded,
                  size: 16, color: i < r.rating ? Cap.amber : Cap.divider))),
            ]),
          ),
          if (invoiceAvailableFor(r)) ...[
            const SizedBox(height: 16),
            InvoiceButton(ride: r, driver: _driverOf(context)),
            const SizedBox(height: 12),
            // Who issues the invoice: legal name, address, GSTIN (no phones).
            const InvoiceCompanyNote(),
          ],
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  static String _n(num v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

  static String _stage(String s) => switch (s) {
        'pending' => 'Before a driver was assigned'.tr,
        'accepted' => 'On the way to pickup'.tr,
        'arrived' => 'At the pickup'.tr,
        'ongoing' => 'During the ride'.tr,
        _ => s,
      };

  Widget _summary(RideRecord r) {
    final color = outcomeColor(r.outcome);
    final earned = r.isCompleted && r.driverEarning > 0;
    return CapCard(
      padding: const EdgeInsets.all(18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(serviceIcon(r.service), size: 18, color: Cap.accent),
          const SizedBox(width: 6),
          Expanded(child: Text([r.serviceLabel, if (r.vehicleType.isNotEmpty) r.vehicleType].join(' · '),
              maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 13, weight: FontWeight.w800))),
          const SizedBox(width: 6),
          Flexible(child: CapChip(r.outcomeLabel, color: color, icon: outcomeIcon(r.outcome))),
        ]),
        const SizedBox(height: 4),
        Text(r.dateText, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12.5)),
        const SizedBox(height: 12),
        // The fare is what the rider paid, not what the driver earned.
        // Earnings are shown only from the ride's own driverEarning.
        if (earned) ...[
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(rupees(r.driverEarning), key: const ValueKey('ride_detail_hero'),
                style: TextStyle(fontSize: 36, fontWeight: FontWeight.w900, color: Cap.ink, letterSpacing: -0.6)),
          ),
          if (r.earningPending)
            Text('Pending — added to your wallet once the rider pays'.tr,
                key: const ValueKey('trip_earning_pending'),
                style: Cap.body(size: 12.5, weight: FontWeight.w800, color: AppColors.orange))
          else
            Text('You earned'.tr, style: Cap.caption(size: 12.5)),
        ] else if (r.isCompleted) ...[
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(rupees(r.totalFare), key: const ValueKey('ride_detail_hero'),
                style: TextStyle(fontSize: 36, fontWeight: FontWeight.w900, color: Cap.ink, letterSpacing: -0.6)),
          ),
          Text('Total fare'.tr, style: Cap.caption(size: 12.5)),
        ] else ...[
          Text(r.outcomeLabel, key: const ValueKey('ride_detail_hero'), style: Cap.display(size: 24, color: color)),
          if (r.cancelReason.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text('Reason: {r}'.trf({'r': r.cancelReason}), style: Cap.body(size: 13, weight: FontWeight.w600)),
          ],
        ],
      ]),
    );
  }

  /// The service's own details (label, value).
  List<(String, String)> _serviceDetails(RideRecord r) {
    String h(num v) => '${_n(v)} h';
    String km(num v) => '${_n(v)} km';
    switch (r.service) {
      case 'rental':
        return [
          if (r.packageHours > 0 || r.packageKm > 0) ('Package'.tr, '${h(r.packageHours)} / ${km(r.packageKm)}'),
          if (r.actualHours > 0 || r.actualKm > 0) ('Used'.tr, '${h(r.actualHours)} / ${km(r.actualKm)}'),
        ];
      case 'hire_driver':
        return [
          if (r.hireHours > 0) ('Hours booked'.tr, h(r.hireHours)),
          if (r.hireActualHours > 0) ('Hours driven'.tr, h(r.hireActualHours)),
          if (r.hirePerHour > 0) ('Per hour'.tr, rupees(r.hirePerHour)),
          if (r.transmission.isNotEmpty) ('Car'.tr, r.transmission == 'automatic' ? 'Automatic'.tr : 'Manual'.tr),
        ];
      case 'delivery':
        return [
          if (r.senderName.isNotEmpty) ('Sender'.tr, r.senderName),
          if (r.receiverName.isNotEmpty) ('Receiver'.tr, r.receiverName),
          if (r.itemType.isNotEmpty) ('Item'.tr, r.itemType),
          if (r.weightKg > 0) ('Weight'.tr, '${_n(r.weightKg)} kg'),
          if (r.deliveryPhase.isNotEmpty && r.isCompleted)
            ('Parcel'.tr, r.outcome == RideOutcome.returned ? 'Returned to sender'.tr : 'Delivered'.tr),
          if (r.failReason.isNotEmpty) ('Not delivered because'.tr, r.failReason),
          if (r.codCollected > 0) ('Cash collected for sender (COD)'.tr, rupees(r.codCollected)),
        ];
      case 'outstation':
        return [
          ('Ride type'.tr, r.isRoundTrip ? 'Two-way'.tr : 'One way'.tr),
          if (r.passengers > 0) ('Passengers'.tr, '${r.passengers}'),
          if (r.endedAwayKm > 0) ('Ended away from the drop'.tr, km(r.endedAwayKm)),
        ];
      default:
        return [
          if (r.passengers > 1) ('Passengers'.tr, '${r.passengers}'),
        ];
    }
  }

  Widget _section(String title, Widget child) => CapCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: Cap.body(size: 14.5, weight: FontWeight.w800)),
          const SizedBox(height: 10),
          child,
        ]),
      );

  Widget _kv(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: 5, child: Text(label, style: Cap.caption(size: 13))),
          const SizedBox(width: 10),
          Expanded(flex: 6, child: Text(value, textAlign: TextAlign.end, style: Cap.body(size: 13.5, weight: FontWeight.w700))),
        ]),
      );

  Widget _fareRow(FareLine l) {
    final strong = l.kind == FareLineKind.total || l.kind == FareLineKind.earning;
    final color = switch (l.kind) {
      FareLineKind.earning => AppColors.green,
      FareLineKind.deduction => AppColors.red,
      FareLineKind.info => Cap.muted,
      _ => null,
    };
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        Expanded(child: Text(l.label, style: strong ? Cap.body(size: 14, weight: FontWeight.w800) : Cap.caption(size: 13, color: l.kind == FareLineKind.info ? Cap.muted : null))),
        const SizedBox(width: 10),
        Text('${l.kind == FareLineKind.deduction ? '− ' : ''}${rupees(l.amount)}',
            style: Cap.body(size: strong ? 15 : 13.5, weight: strong ? FontWeight.w900 : FontWeight.w700, color: color)),
      ]),
    );
    if (l.kind != FareLineKind.total) return row;
    return Column(children: [
      Container(height: 1, color: Cap.divider, margin: const EdgeInsets.only(top: 4)),
      row,
      Container(height: 1, color: Cap.divider, margin: const EdgeInsets.only(bottom: 4)),
    ]);
  }
}
