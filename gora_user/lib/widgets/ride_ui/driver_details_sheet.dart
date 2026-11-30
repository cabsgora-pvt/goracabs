import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';
import 'driver_card.dart';
import 'ride_actions.dart';
import 'ride_tokens.dart';

/// Everything the rider may know about their driver, in one place: a big
/// photo (tap to see it full size), full name, rating, trips, how long they
/// have been on Gora, and the vehicle — type, model, model year and the plate
/// the rider should look for. Opened by tapping the driver card on the live
/// ride screen and in the trip details. Call / Message only while the ride is
/// live (the caller passes them; a past trip passes none).
class DriverDetails {
  final String name;
  final String photoUrl;
  final double rating;
  final int? trips;
  final DateTime? joinedAt;
  final int yearsActive;
  final String vehicleType;
  final String vehicleModel;
  final int? vehicleYear;
  final String plate;
  /// Hire a driver: they drive the rider's own car, so no vehicle is shown.
  final bool drivesYourCar;
  const DriverDetails({
    required this.name,
    this.photoUrl = '',
    this.rating = 0,
    this.trips,
    this.joinedAt,
    this.yearsActive = 0,
    this.vehicleType = '',
    this.vehicleModel = '',
    this.vehicleYear,
    this.plate = '',
    this.drivesYourCar = false,
  });

  /// From the driver object the ride APIs send (GET /rides/:id `driver`,
  /// GET /rides/user `driver`), with the ride's own fields as fallbacks.
  factory DriverDetails.fromApi(Map<String, dynamic>? dr, {Map<String, dynamic>? ride, String photoUrl = ''}) {
    final d = dr ?? const <String, dynamic>{};
    final r = ride ?? const <String, dynamic>{};
    final hire = (r['service'] ?? '') == 'hire_driver';
    DateTime? joined;
    final j = d['joinedAt'];
    if (j is String && j.isNotEmpty) joined = DateTime.tryParse(j);
    final y = d['vehicleYear'];
    return DriverDetails(
      name: (d['name'] ?? r['driverName'] ?? '').toString().trim().isEmpty
          ? 'Driver'.tr
          : (d['name'] ?? r['driverName']).toString().trim(),
      photoUrl: photoUrl,
      rating: (d['rating'] as num?)?.toDouble() ?? 0,
      trips: (d['totalRides'] as num?)?.toInt(),
      joinedAt: joined,
      yearsActive: (d['yearsActive'] as num?)?.toInt() ?? 0,
      vehicleType: hire ? '' : (d['vehicleTypeName'] ?? r['vehicleType'] ?? '').toString(),
      vehicleModel: hire ? '' : (d['vehicleModel'] ?? '').toString(),
      vehicleYear: hire ? null : (y is num && y >= 1990 ? y.toInt() : null),
      plate: hire ? '' : (d['vehicleNumber'] ?? r['driverVehicleNumber'] ?? '').toString(),
      drivesYourCar: hire,
    );
  }

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// "On Gora since Nov 2026" (from the join date, local time), else
  /// "3 years on Gora", else ''.
  String get onGoraSince {
    final j = joinedAt;
    if (j != null) {
      final l = j.toLocal();
      return 'On Gora since {date}'.trf({'date': '${_months[l.month - 1].tr} ${l.year}'});
    }
    if (yearsActive == 1) return '1 year on Gora'.tr;
    if (yearsActive > 1) return '{n} years on Gora'.trf({'n': yearsActive});
    return '';
  }

  /// "Maruti Dzire · 2022" — the model, with the model year when known.
  String get modelLine => [
        if (vehicleModel.trim().isNotEmpty) vehicleModel.trim(),
        if (vehicleYear != null) '$vehicleYear',
      ].join(' · ');
}

/// Opens [DriverDetailsSheet] as a bottom sheet.
Future<void> showDriverDetails(BuildContext context, DriverDetails d,
    {VoidCallback? onCall, VoidCallback? onMessage, Widget? vehicleImage}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: RideUi.surface(context),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
    builder: (_) => DriverDetailsSheet(details: d, onCall: onCall, onMessage: onMessage, vehicleImage: vehicleImage),
  );
}

class DriverDetailsSheet extends StatelessWidget {
  final DriverDetails details;
  final VoidCallback? onCall;
  final VoidCallback? onMessage;
  final Widget? vehicleImage;
  const DriverDetailsSheet({super.key, required this.details, this.onCall, this.onMessage, this.vehicleImage});

  static String _thousands(int n) => n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');

  void _openPhoto(BuildContext context) {
    if (details.photoUrl.isEmpty) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        key: const ValueKey('driver-photo-full'),
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(20),
        child: GestureDetector(
          onTap: () => Navigator.pop(ctx),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: InteractiveViewer(
              child: Image.network(details.photoUrl, fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const SizedBox(height: 200, child: Icon(Icons.person, size: 80))),
            ),
          ),
        ),
      ),
    );
  }

  Widget _fact(BuildContext context, IconData icon, String label, String value, {Key? key}) => Padding(
        key: key,
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(children: [
          Container(
            width: 36, height: 36,
            decoration: BoxDecoration(color: RideUi.tile(context), borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, size: 19, color: RideUi.accent(context)),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(label, style: RideUi.caption(context, size: 13))),
          const SizedBox(width: 8),
          Flexible(
            child: Text(value,
                textAlign: TextAlign.end,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: RideUi.body(context, size: 14.5, weight: FontWeight.w800)),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final d = details;
    final initial = d.name.isNotEmpty ? d.name[0].toUpperCase() : 'D';
    final since = d.onGoraSince;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Center(
            child: Container(width: 40, height: 4,
                decoration: BoxDecoration(color: RideUi.divider(context), borderRadius: BorderRadius.circular(2))),
          ),
          const SizedBox(height: 18),
          Center(
            child: GestureDetector(
              key: const ValueKey('driver-details-photo'),
              onTap: () => _openPhoto(context),
              child: CircleAvatar(
                radius: 52,
                backgroundColor: RideUi.tile(context),
                backgroundImage: d.photoUrl.isNotEmpty ? NetworkImage(d.photoUrl) : null,
                child: d.photoUrl.isEmpty
                    ? Text(initial, style: TextStyle(fontSize: 40, fontWeight: FontWeight.w800, color: RideUi.accent(context)))
                    : null,
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(d.name,
              key: const ValueKey('driver-details-name'),
              textAlign: TextAlign.center,
              style: RideUi.title(context, size: 22)),
          const SizedBox(height: 6),
          Center(
            child: d.rating > 0
                ? Row(mainAxisSize: MainAxisSize.min, children: [
                    RatingStars(d.rating, size: 18),
                    const SizedBox(width: 6),
                    Text(d.rating.toStringAsFixed(1), style: RideUi.body(context, size: 15, weight: FontWeight.w800)),
                  ])
                : Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                    decoration: BoxDecoration(color: RideUi.tile(context), borderRadius: BorderRadius.circular(8)),
                    child: Text('New driver'.tr, style: RideUi.caption(context, size: 12.5)),
                  ),
          ),
          if (since.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(since, textAlign: TextAlign.center, style: RideUi.caption(context, size: 12.5)),
          ],
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(RideUi.radius),
              border: Border.all(color: RideUi.divider(context)),
            ),
            child: Column(children: [
              if (d.trips != null && d.trips! > 0)
                _fact(context, Icons.route_rounded, 'Trips completed'.tr, _thousands(d.trips!), key: const ValueKey('driver-details-trips')),
              if (d.drivesYourCar)
                _fact(context, Icons.key_rounded, 'Vehicle'.tr, 'Drives your car'.tr)
              else ...[
                if (d.vehicleType.trim().isNotEmpty)
                  _fact(context, Icons.local_taxi_rounded, 'Vehicle type'.tr, d.vehicleType.trim().tr, key: const ValueKey('driver-details-type')),
                if (d.modelLine.isNotEmpty)
                  _fact(context, Icons.directions_car_filled_rounded, 'Model'.tr, d.modelLine, key: const ValueKey('driver-details-model')),
              ],
            ]),
          ),
          if (!d.drivesYourCar && d.plate.trim().isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('Look for this number plate'.tr, textAlign: TextAlign.center, style: RideUi.caption(context, size: 12.5)),
            const SizedBox(height: 8),
            Center(child: PlateBox(d.plate, fontSize: 24)),
            if (vehicleImage != null) ...[
              const SizedBox(height: 12),
              Center(child: SizedBox(height: 64, child: vehicleImage)),
            ],
          ],
          if (onCall != null || onMessage != null) ...[
            const SizedBox(height: 20),
            Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              if (onCall != null)
                RoundActionButton(icon: Icons.call_rounded, label: 'Call'.tr, color: const Color(0xFF16A34A),
                    tooltip: 'Call driver'.tr, onTap: () { Navigator.pop(context); onCall!(); }),
              if (onMessage != null)
                RoundActionButton(icon: Icons.chat_bubble_rounded, label: 'Message'.tr,
                    tooltip: 'Message driver'.tr, onTap: () { Navigator.pop(context); onMessage!(); }),
            ]),
          ],
        ]),
      ),
    );
  }
}
