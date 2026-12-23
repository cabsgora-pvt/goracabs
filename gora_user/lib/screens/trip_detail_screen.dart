import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:share_plus/share_plus.dart';
import '../config/app_config.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../utils/receipt.dart';
import '../utils/share_origin.dart';
import '../utils/trip_map.dart';
import '../widgets/ride_service_panels.dart';
import '../widgets/ride_ui/ride_ui.dart';
import '../utils/map_markers.dart';
import 'invoice_screen.dart';
import 'lost_item_screen.dart';
import 'rating_screen.dart';
import 'support_screen.dart';
import '../utils/map_styles.dart';

// Unified trip detail page — works for taxi, bike, cab, rental, outstation.
// Shows route map, driver card, car image, full fare breakdown + service-specific extras.
class TripDetailScreen extends StatelessWidget {
  final Map<String, dynamic> ride;
  const TripDetailScreen({super.key, required this.ride});

  String get _service => (ride['service'] ?? 'taxi').toString();
  int _n(dynamic v) => (v as num?)?.toInt() ?? 0;
  double _d(dynamic v) => (v as num?)?.toDouble() ?? 0;

  @override
  Widget build(BuildContext context) {
    final from = ride['from']?.toString() ?? '';
    final to = ride['to']?.toString() ?? '';
    // A missing point is left off the map (no 0,0 pin); no point at all, no map.
    final m = TripMapPoints.of(ride);
    final pickup = m.pickup, drop = m.drop, pts = m.route, center = m.center;
    final receipt = TripReceipt.from(ride);
    final driverPic = (ride['driverPic'] as String?) ?? '';
    final carImg = (ride['vehicleImageUrl'] as String?) ?? '';
    final carImgUrl = carImg.isEmpty ? '' : AppConfig.imageUrl(carImg);

    return Scaffold(
      appBar: AppBar(
        title: Text('Trip Details'.tr, style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.bold)),
        elevation: 0,
        leading: IconButton(icon: Icon(Icons.arrow_back, color: Theme.of(context).colorScheme.onSurface), onPressed: () => Navigator.pop(context)),
        actions: [
          IconButton(
            icon: Icon(Icons.share_outlined, color: Theme.of(context).colorScheme.onSurface),
            onPressed: () => Share.share(_receiptText(),
                subject: 'Your Gora Cabs receipt'.tr, sharePositionOrigin: shareOriginOf(context)),
          ),
        ],
      ),
      body: ListView(children: [
        // Map
        if (center != null)
          SizedBox(
            height: 200,
            child: PlaceGlyphs(builder: (context, glyphs) => GoogleMap(style: mapStyleFor(context), 
              initialCameraPosition: CameraPosition(target: center, zoom: 12),
              onMapCreated: (c) {
                final b = m.bounds;
                if (b != null) Future.delayed(const Duration(milliseconds: 300), () => c.animateCamera(CameraUpdate.newLatLngBounds(b, 50)));
              },
              markers: {
                if (pickup != null)
                  Marker(markerId: const MarkerId('p'), position: pickup, anchor: glyphs.pickupAnchor, icon: glyphs.pickup),
                if (drop != null)
                  Marker(markerId: const MarkerId('d'), position: drop, anchor: glyphs.dropAnchor, icon: glyphs.drop),
              },
              polylines: {
                if (pts.length >= 2)
                  Polyline(polylineId: const PolylineId('r'), points: pts, color: AppTheme.primaryBlue, width: 5),
              },
              zoomControlsEnabled: false, myLocationButtonEnabled: false,
            )),
          ),

        // Service badge + status + date
        // The date takes what the badge leaves and wraps, rather than overflow
        // with a long label ("OUTSTATION · One Way") at a large text size. The
        // badge may take up to 3/5 of the row and ellipsizes past that (a
        // Hindi label is longer).
        _card(context, Row(children: [
          Flexible(flex: 3, child: _badge(context, _serviceLabel(), _serviceColor(context))),
          const SizedBox(width: 12),
          Expanded(flex: 2, child: Text(ride['date']?.toString() ?? '', textAlign: TextAlign.right,
            style: TextStyle(fontSize: 12, color: RideUi.muted(context)))),
        ])),

        // Route
        _card(context, Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _locRow(context, Icons.radio_button_checked, Colors.green, 'PICKUP'.tr, from),
          for (final (i, s) in receipt.stops.indexed) ...[
            const Padding(padding: EdgeInsets.only(left: 9), child: SizedBox(height: 14, child: VerticalDivider(width: 2, thickness: 2))),
            _locRow(context, Icons.more_vert, Colors.orange, 'STOP {n}'.trf({'n': i + 1}), s),
          ],
          if (to.isNotEmpty) ...[
            const Padding(padding: EdgeInsets.only(left: 9), child: SizedBox(height: 18, child: VerticalDivider(width: 2, thickness: 2))),
            _locRow(context, Icons.location_on, Colors.red, 'DROP'.tr, to),
          ],
        ])),

        // Cancelled: who and why
        if (receipt.isCancelled)
          _card(context, Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.cancel_outlined, color: _cancelRed(context), size: 20),
            const SizedBox(width: 10),
            Expanded(child: Text(_cancellationLine(receipt),
                key: const ValueKey('trip-cancel-line'),
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600))),
          ])),

        // Driver + car — the full driver card (photo, name, rating, trips,
        // vehicle, plate); a tap opens every detail.
        if (ride['driver'] != null && ride['driver'] != '—')
          Builder(builder: (context) {
            final info = ride['driverInfo'] is Map
                ? Map<String, dynamic>.from(ride['driverInfo'] as Map)
                : <String, dynamic>{
                    'name': ride['driver'],
                    'vehicleModel': ride['driverVehicleModel'],
                    'vehicleNumber': ride['driverVehicleNumber'],
                    'rating': ride['driverRatingVal'],
                  };
            final d = DriverDetails.fromApi(info,
                ride: {'service': _service, 'vehicleType': ride['vehicleType'], 'driverName': ride['driver']},
                photoUrl: driverPic);
            final car = carImgUrl.isEmpty
                ? null
                : Image.network(carImgUrl, fit: BoxFit.contain,
                    errorBuilder: (_, _, _) => Icon(Icons.directions_car, size: 36, color: RideUi.muted(context)));
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: DriverInfoCard(
                key: const ValueKey('trip-driver-card'),
                name: d.name,
                photoUrl: d.photoUrl,
                rating: d.rating > 0 ? d.rating : null,
                trips: d.trips,
                vehicleType: d.vehicleType,
                vehicleModel: d.modelLine,
                plate: d.plate,
                stats: d.drivesYourCar ? 'Drove your car'.tr : d.onGoraSince,
                vehicleImage: d.drivesYourCar ? null : car,
                onTap: () => showDriverDetails(context, d, vehicleImage: d.drivesYourCar ? null : car),
              ),
            );
          }),

        // Fare breakdown
        _card(context, Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Fare Breakdown'.tr, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          ..._fareRows(context, receipt),
        ])),

        // Same actions as the trip's row in "Your trips"
        _card(context, Wrap(spacing: 8, runSpacing: 8, children: [
          // A ticket from here is tied to this trip (rideId), so support sees
          // which ride it is about.
          _action(context, const ValueKey('trip-help'), Icons.support_agent, 'Help with this trip'.tr, () =>
              Navigator.push(context, MaterialPageRoute(builder: (_) => SupportScreen(
                rideId: (ride['id'] ?? '').toString().isEmpty ? null : ride['id'].toString(),
                rideAt: (ride['createdAt'] ?? '').toString(),
              )))),
          if (!receipt.isCancelled)
            _action(context, const ValueKey('trip-invoice'), Icons.receipt_long_outlined, 'Invoice'.tr, () =>
                Navigator.push(context, MaterialPageRoute(builder: (_) => InvoiceScreen(ride: ride)))),
          if (_canRate)
            _action(context, const ValueKey('trip-rate'), Icons.star_border_rounded, 'Rate'.tr, () =>
                Navigator.push(context, MaterialPageRoute(builder: (_) => RatingScreen(
                  driverName: (ride['driver'] ?? 'Driver'.tr).toString(),
                  vehicleName: (ride['vehicle'] ?? '').toString(),
                  selectedTip: 0,
                  rideId: (ride['id'] ?? '').toString().isEmpty ? null : ride['id'].toString(),
                )))),
        ])),

        // "Lost an item?" (completed taxi / rental / outstation, 7 days), or
        // the report already made and the captain's answer.
        LostItemCard(ride: ride),

        const SizedBox(height: 20),
      ]),
    );
  }

  // Service-specific fare rows
  /// Completed and not rated yet (the history row's rule).
  bool get _canRate {
    final st = (ride['status'] ?? '').toString().toLowerCase();
    final rated = (ride['rating'] as num?)?.toDouble() ?? 0;
    return st == 'completed' && rated <= 0 && (ride['id'] ?? '').toString().isNotEmpty;
  }

  Widget _action(BuildContext context, Key key, IconData icon, String label, VoidCallback onTap) => Material(
    key: key,
    color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
    borderRadius: BorderRadius.circular(18),
    child: InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 17, color: Theme.of(context).colorScheme.onSurface),
            const SizedBox(width: 6),
            Flexible(child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Theme.of(context).colorScheme.onSurface))),
          ]),
        ),
      ),
    ),
  );

  List<Widget> _fareRows(BuildContext context, TripReceipt receipt) {
    final rows = <Widget>[];
    final base = _n(ride['baseFare'] ?? ride['fare']);
    rows.add(_fareRow(context, 'Base fare'.tr, '₹$base'));

    if (_service == 'rental') {
      rows.add(_fareRow(context, 'Package'.tr, '{h} hr / {km} km'.trf({'h': _n(ride['packageHours']), 'km': _n(ride['packageKm'])})));
      if (_d(ride['actualHours']) > 0 || _d(ride['actualKm']) > 0)
        rows.add(_fareRow(context, 'Used'.tr, '{h} hr / {km} km'.trf({'h': _d(ride['actualHours']).toStringAsFixed(1), 'km': _d(ride['actualKm']).toStringAsFixed(1)})));
      if (_n(ride['extraHoursCharge']) > 0) rows.add(_fareRow(context, 'Extra hours'.tr, '₹${_n(ride['extraHoursCharge'])}', color: Colors.orange));
      if (_n(ride['extraKmCharge']) > 0) rows.add(_fareRow(context, 'Extra km'.tr, '₹${_n(ride['extraKmCharge'])}', color: Colors.orange));
      if (_n(ride['nightChargeRental']) > 0) rows.add(_fareRow(context, 'Night charge'.tr, '₹${_n(ride['nightChargeRental'])}'));
    } else if (_service == 'outstation') {
      rows.add(_fareRow(context, 'Trip type'.tr, ride['tripType'] == 'round_trip' ? 'Round Trip'.tr : 'One Way'.tr));
      if (_n(ride['numPassengers']) > 0) rows.add(_fareRow(context, 'Passengers'.tr, '${_n(ride['numPassengers'])}'));
      rows.add(_fareRow(context, 'Distance'.tr, '{km} km'.trf({'km': _d(ride['distance']).toStringAsFixed(0)})));
      if (_n(ride['nightHaltCharge']) > 0) rows.add(_fareRow(context, 'Night halt'.tr, '₹${_n(ride['nightHaltCharge'])}', color: Colors.orange));
      if (_n(ride['emptyReturnCharge']) > 0) rows.add(_fareRow(context, 'Empty return'.tr, '₹${_n(ride['emptyReturnCharge'])}', color: Colors.orange));
      // Always shown for outstation, even at ₹0. Paid to the driver directly,
      // so it sits outside the fare and is added to the total below.
      rows.add(_fareRow(context, 'Tolls (paid to driver)'.tr, '₹${_n(ride['tollCharge'])}'));
      if (tollsOf(ride).isNotEmpty) {
        final id = (ride['id'] ?? '').toString();
        rows.add(Padding(
          padding: const EdgeInsets.only(left: 12, bottom: 4),
          child: TollList(ride: ride, rideId: id.isEmpty ? null : id),
        ));
      }
    } else if (_service == 'hire_driver') {
      rows.add(_fareRow(context, 'Transmission'.tr, ride['transmission'] == 'automatic' ? 'Automatic'.tr : 'Manual'.tr));
      rows.add(_fareRow(context, 'Duration'.tr, '{h} hr'.trf({'h': _n(ride['hireTotalHours'])})));
      rows.add(_fareRow(context, 'Rate'.tr, '₹{n}/hr'.trf({'n': _n(ride['hirePerHour'])})));
      final s = _fmtDt(ride['hireStartAt']?.toString() ?? ''), e = _fmtDt(ride['hireEndAt']?.toString() ?? '');
      if (s.isNotEmpty || e.isNotEmpty) rows.add(_fareRow(context, 'Schedule'.tr, '$s → $e'));
      // What the hire was charged beyond its fare — all inside hireFinalFare,
      // so with the base fare they add up to the total.
      if (_n(ride['hireExtraCharge']) > 0) rows.add(_fareRow(context, 'Extra hours'.tr, '₹${_n(ride['hireExtraCharge'])}', color: Colors.orange));
      if (_n(ride['hireNightCharge']) > 0) rows.add(_fareRow(context, 'Night charge'.tr, '₹${_n(ride['hireNightCharge'])}'));
      if (_n(ride['hireFoodCharge']) > 0) rows.add(_fareRow(context, 'Food allowance'.tr, '₹${_n(ride['hireFoodCharge'])}'));
      if (_n(ride['hireOvernightCharge']) > 0) rows.add(_fareRow(context, 'Overnight stay'.tr, '₹${_n(ride['hireOvernightCharge'])}'));
    } else if (_service == 'delivery') {
      // Parcels are booked with just a size now: no item type, no receiver.
      // Older parcels keep their rows; an empty one is not shown.
      final item = (ride['itemType'] ?? '').toString().trim();
      final sender = (ride['senderName'] ?? '').toString().trim();
      final receiver = (ride['receiverName'] ?? '').toString().trim();
      if (item.isNotEmpty) rows.add(_fareRow(context, 'Item'.tr, item.tr));
      if (_d(ride['weightKg']) > 0) rows.add(_fareRow(context, 'Weight'.tr, '{n} kg'.trf({'n': _d(ride['weightKg']).toStringAsFixed(0)})));
      if ((ride['packageSize'] ?? '').toString().isNotEmpty) rows.add(_fareRow(context, 'Size'.tr, ride['packageSize'].toString().tr));
      if (sender.isNotEmpty) rows.add(_fareRow(context, 'Sender'.tr, sender));
      if (receiver.isNotEmpty) rows.add(_fareRow(context, 'Receiver'.tr, receiver));
      if ((ride['isFragile'] as bool?) ?? false) rows.add(_fareRow(context, 'Handling'.tr, 'Fragile'.tr, color: Colors.orange));
      if (_n(ride['codAmount']) > 0) rows.add(_fareRow(context, 'COD collected'.tr, '₹${_n(ride['codAmount'])}', color: Colors.orange));
      rows.add(_fareRow(context, 'Distance'.tr, '{km} km'.trf({'km': _d(ride['distance']).toStringAsFixed(1)})));
    } else {
      rows.add(_fareRow(context, 'Distance'.tr, '{km} km'.trf({'km': _d(ride['distance']).toStringAsFixed(1)})));
    }

    if (receipt.waiting > 0) rows.add(_fareRow(context, 'Waiting charge'.tr, '₹${receipt.waiting}'));
    if (receipt.extraKmCharge > 0) rows.add(_fareRow(context, receipt.extraKmLabel(), '₹${receipt.extraKmCharge}'));
    if (_n(ride['tip']) > 0) rows.add(_fareRow(context, 'Tip'.tr, '₹${_n(ride['tip'])}', color: Colors.green));
    if (receipt.autoToll > 0) rows.add(_fareRow(context, 'Toll charges'.tr, '₹${receipt.autoToll}'));
    if (receipt.parking > 0) rows.add(_fareRow(context, receipt.parkingLabel(), '₹${receipt.parking}'));
    if (receipt.couponDiscount > 0) {
      final code = receipt.couponCode.isEmpty ? '' : ' (${receipt.couponCode})';
      // A rental's fare already has the coupon off: shown, not subtracted again.
      rows.add(receipt.couponOff > 0
          ? _fareRow(context, '${'Coupon'.tr}$code', '-₹${receipt.couponOff}', color: Colors.green)
          : _fareRow(context, '${'Coupon'.tr}$code ${'(included)'.tr}', '₹${receipt.couponDiscount}', color: Colors.green));
    }
    if (receipt.isCancelled && receipt.cancellationFee > 0) {
      rows.add(_fareRow(context, 'Cancellation fee'.tr, '₹${receipt.cancellationFee}', color: Colors.orange));
    }
    rows.add(const Divider(height: 20));
    rows.add(_fareRow(context, receipt.totalLabel().tr, '₹${receipt.totalValue}', bold: true,
        color: receipt.isCancelled ? _cancelRed(context) : RideUi.accent(context)));
    rows.add(const SizedBox(height: 4));
    rows.add(Text('Payment: {line}'.trf({'line': _paymentLine(receipt)}),
        style: TextStyle(fontSize: 12, color: RideUi.muted(context))));
    return rows;
  }

  String _serviceLabel() {
    switch (_service) {
      case 'rental': return 'RENTAL · {h}hr'.trf({'h': _n(ride['packageHours'])});
      case 'outstation': return ride['tripType'] == 'round_trip' ? 'OUTSTATION · Round'.tr : 'OUTSTATION · One Way'.tr;
      case 'hire_driver': return 'HIRE DRIVER · {h}hr'.trf({'h': _n(ride['hireTotalHours'])});
      case 'delivery': return 'PARCEL · {item}'.trf({'item': (ride['itemType'] ?? '').toString().tr});
      default: return (ride['vehicle'] ?? 'TAXI'.tr).toString().toUpperCase();
    }
  }
  /// The badge colour; on the dark theme the darker hues are lifted so the
  /// badge text stays readable on the navy card.
  Color _serviceColor(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return _service == 'outstation' ? Colors.orange
        : _service == 'rental' ? (dark ? Colors.purple.shade200 : Colors.purple)
        : _service == 'hire_driver' ? (dark ? Colors.indigo.shade200 : Colors.indigo)
        : _service == 'delivery' ? (dark ? Colors.teal.shade200 : Colors.teal) : RideUi.accent(context);
  }

  static Color _cancelRed(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);

  /// [TripReceipt.cancellationLine] in the rider's language (the same text in
  /// English): who cancelled, then the reason (a known reason is translated).
  static String _cancellationLine(TripReceipt r) {
    if (!r.isCancelled) return '';
    final head = switch (r.cancelledBy) {
      'rider' || 'user' => 'Cancelled by you'.tr,
      'driver' => 'Cancelled by the driver'.tr,
      'admin' || 'system' => 'Cancelled by Gora'.tr,
      _ => 'Cancelled'.tr,
    };
    return r.cancellationReason.isEmpty ? head : '$head · ${r.cancellationReason.tr}';
  }

  /// [TripReceipt.paymentLine] in the rider's language: "CASH · Paid".
  String _paymentLine(TripReceipt receipt) {
    final mode = TripReceipt.paymentLine((ride['paymentMode'] ?? 'Cash').toString(), '');
    final p = receipt.paymentStatus.trim().toLowerCase();
    if (p == 'paid') return '${mode.tr} · ${'Paid'.tr}';
    if (p == 'pending') return '${mode.tr} · ${'Pending'.tr}';
    return mode.tr;
  }

  String _fmtDt(String iso) {
    if (iso.isEmpty) return '';
    try { final d = DateTime.parse(iso).toLocal(); return '${d.day}/${d.month} ${d.hour}:${d.minute.toString().padLeft(2, '0')}'; }
    catch (_) { return ''; }
  }

  // A plain-text version of this same receipt — same total the screen shows,
  // computed the same way — for sharing outside the app (WhatsApp, email, etc).
  String _receiptText() {
    final from = ride['from']?.toString() ?? '';
    final to = ride['to']?.toString() ?? '';
    final driver = ride['driver']?.toString();
    final receipt = TripReceipt.from(ride);
    final id = (ride['id'] ?? '').toString();
    final lines = <String>[
      'Gora Cabs — {service}'.trf({'service': _serviceLabel()}),
      if ((ride['date'] ?? '').toString().isNotEmpty) (ride['date']).toString(),
      '',
      'From: {a}'.trf({'a': from}),
      for (final (i, s) in receipt.stops.indexed) 'Stop {n}: {a}'.trf({'n': i + 1, 'a': s}),
      if (to.isNotEmpty) 'To: {a}'.trf({'a': to}),
      if (driver != null && driver.isNotEmpty && driver != '—') 'Driver: {name}'.trf({'name': driver}),
      if (receipt.isCancelled) _cancellationLine(receipt),
      '',
      if (receipt.waiting > 0) 'Waiting charge: ₹{n}'.trf({'n': receipt.waiting}),
      if (receipt.extraKmCharge > 0) '${receipt.extraKmLabel()}: ₹${receipt.extraKmCharge}',
      if (receipt.autoToll > 0) 'Toll charges: ₹{n}'.trf({'n': receipt.autoToll}),
      if (receipt.parking > 0) 'Parking charges: ₹{n}'.trf({'n': receipt.parking}),
      if (receipt.couponOff > 0) 'Coupon: -₹{n}'.trf({'n': receipt.couponOff}),
      '${receipt.totalLabel().tr}: ₹${receipt.totalValue}',
      'Payment: {line}'.trf({'line': _paymentLine(receipt)}),
      if (id.isNotEmpty) 'Ride ID: {id}'.trf({'id': id}),
    ];
    return lines.join('\n');
  }

  Widget _card(BuildContext context, Widget child) => Container(
    margin: const EdgeInsets.fromLTRB(16, 12, 16, 0), padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(color: Theme.of(context).cardColor, borderRadius: BorderRadius.circular(14), border: Border.all(color: RideUi.divider(context))),
    child: child,
  );
  Widget _badge(BuildContext context, String t, Color c) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(color: c.withValues(alpha: Theme.of(context).brightness == Brightness.dark ? 0.2 : 0.12), borderRadius: BorderRadius.circular(8)),
    child: Text(t, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: c, letterSpacing: 0.3)),
  );
  Widget _locRow(BuildContext context, IconData i, Color c, String label, String addr) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Icon(i, color: c, size: 18), const SizedBox(width: 10),
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: TextStyle(fontSize: 11.5, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6), fontWeight: FontWeight.w600)),
      Text(addr, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
    ])),
  ]);
  // The label takes the room left by the amount and wraps if it must: a long
  // label ("Tolls (paid to driver)") beside an amount overflowed a narrow
  // screen, and the amount is the part that must always show in full.
  Widget _fareRow(BuildContext context, String l, String v, {bool bold = false, Color? color}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(child: Text(l, maxLines: 2, overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w800 : FontWeight.w500, color: color ?? Theme.of(context).colorScheme.onSurface))),
      const SizedBox(width: 12),
      Text(v, style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: color ?? Theme.of(context).colorScheme.onSurface)),
    ]),
  );
}
