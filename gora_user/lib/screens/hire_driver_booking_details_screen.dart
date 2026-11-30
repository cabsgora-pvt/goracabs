import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../utils/fare_lines.dart';
import 'home_screen.dart';
import '../widgets/hire_extras.dart';
import '../widgets/ride_ui/ride_ui.dart';

class HireDriverBookingDetailsScreen extends StatelessWidget {
  final String inquiryId;
  final String pickupLocation;
  final String dropLocation;
  final String carType;
  final String hireDuration;
  final String package;
  final String price;
  final String tripStartDate;
  final String tripTime;
  final String? driverName;
  final String? driverRating;
  final String? driverPhone;
  final String? driverExperience;
  final String? vehicleNumber;
  final String? vehicleModel;
  final String? vehicleColor;
  // Extra summary fields (screenshot layout). All optional — sensible defaults
  // are derived from the existing fields when not supplied.
  final String? bookingDate;
  final String? bookingTime;
  final String? tripEndDate;
  final String? noOfDays;
  final String tripType; // 'one_way' | 'round_trip'
  final String? gearType;
  final String? visitingLocation;
  /// The zone's extra-charge rates the hire was booked with (ride.hireRates),
  /// listed as "Extra charges that apply". None (an older ride): not shown.
  final HireRates rates;
  /// The finished hire's bill line by line — base fare, then each extra it
  /// was charged (extra hours, night, food, overnight), tip and coupon —
  /// adding up to [price]. Empty (nothing beyond the fare): not shown, and
  /// [price] keeps its "Approximate Price" label.
  final List<FareLine> charges;

  const HireDriverBookingDetailsScreen({
    Key? key,
    required this.inquiryId,
    required this.pickupLocation,
    required this.dropLocation,
    required this.carType,
    required this.hireDuration,
    required this.package,
    required this.price,
    required this.tripStartDate,
    required this.tripTime,
    this.driverName,
    this.driverRating,
    this.driverPhone,
    this.driverExperience,
    this.vehicleNumber,
    this.vehicleModel,
    this.vehicleColor,
    this.bookingDate,
    this.bookingTime,
    this.tripEndDate,
    this.noOfDays,
    this.tripType = 'one_way',
    this.gearType,
    this.visitingLocation,
    this.rates = HireRates.none,
    this.charges = const [],
  }) : super(key: key);

  // ── Derived summary values (used by the screenshot-style rows) ──
  int _dayCount() {
    final m = RegExp(r'\d+').firstMatch(noOfDays ?? package);
    return m != null ? int.parse(m.group(0)!) : 1;
  }

  String _endDate() {
    if (tripEndDate != null && tripEndDate!.isNotEmpty) return tripEndDate!;
    try {
      final p = tripStartDate.split('/');
      if (p.length != 3) return '';
      final d = DateTime(int.parse(p[2]), int.parse(p[1]), int.parse(p[0])).add(Duration(days: _dayCount()));
      return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
    } catch (_) {
      return '';
    }
  }

  String get _tripLabel => tripType == 'round_trip' ? 'Round Trip'.tr : tripType == 'one_way' ? 'One Way'.tr : tripType;

  @override
  Widget build(BuildContext context) {
    void home() => Navigator.pushAndRemoveUntil(
          context,
          MaterialPageRoute(builder: (context) => const HomeScreen()),
          (route) => false,
        );
    return ServiceSummaryPage(
      title: 'Hire Driver Details'.tr,
      subtitle: 'Inquiry ID: {id}'.trf({'id': inquiryId}),
      onHome: home,
      children: [
        SummaryVehicleTile(
          leading: const VehicleThumb(fallbackIcon: Icons.person_pin_outlined, size: 48),
          name: carType,
          caption: '$hireDuration · $_tripLabel',
          price: price,
          priceCaption: charges.isEmpty ? 'Approximate Price'.tr : 'Total'.tr,
        ),
        const SizedBox(height: 12),
        SummaryRouteTile(pickup: pickupLocation, drop: dropLocation),

        // Driver (once assigned)
        if (driverName != null) ...[
          ServiceSection('Driver Details'.tr, top: 20),
          AssignedDriverCard(
            name: driverName!,
            rating: driverRating,
            experience: driverExperience,
            phone: driverPhone,
          ),
        ],
        // The rider's own car
        if (vehicleNumber != null) ...[
          ServiceSection('Your Vehicle Details'.tr, top: 20),
          SummaryVehicleTile(
            leading: const VehicleThumb(fallbackIcon: Icons.directions_car, size: 40),
            name: (vehicleModel == null || vehicleModel!.isEmpty) ? carType : vehicleModel!,
            caption: [vehicleNumber, vehicleColor].whereType<String>().where((s) => s.isNotEmpty).join(' · '),
          ),
        ],

        ServiceSection('Booking Summary'.tr, top: 20),
        SummaryRow('Booking Date'.tr, _orDash(bookingDate ?? tripStartDate)),
        SummaryRow('Booking Time'.tr, _orDash(bookingTime ?? tripTime)),
        SummaryRow('Trip start date'.tr, _orDash(tripStartDate)),
        SummaryRow('Trip end date'.tr, _orDash(_endDate())),
        SummaryRow('No. of days'.tr, '${_dayCount()}'),
        SummaryRow('Trip'.tr, _orDash(_tripLabel)),
        SummaryRow('Car Type'.tr, _orDash(carType)),
        SummaryRow('Gear Type'.tr, (gearType == null || gearType!.isEmpty) ? 'Manual'.tr : gearType!.tr),
        SummaryRow('Visiting Location'.tr,
            _orDash((visitingLocation == null || visitingLocation!.isEmpty) ? dropLocation : visitingLocation!)),
        const RideDivider(vertical: 8),
        SummaryRow('No of Days'.tr, package),
        if (charges.isNotEmpty) ...[
          for (final c in charges) SummaryRow(c.label, c.amount < 0 ? '−₹${-c.amount}' : '₹${c.amount}'),
          const RideDivider(vertical: 6),
        ],
        SummaryRow(charges.isEmpty ? 'Approximate Price'.tr : 'Total'.tr, price, bold: true),

        // The zone's night / extra hours / food / overnight rates this hire
        // was booked with — only those set (above ₹0).
        if (!rates.isEmpty) ...[
          const SizedBox(height: 16),
          RideTile(child: HireExtrasBlock(rates, title: 'Extra charges that apply'.tr)),
        ],

        const SizedBox(height: 16),
        CollapsibleInfo(
          title: 'Service Conditions'.tr,
          icon: Icons.info_outline,
          children: [
            InfoLine(Icons.person_outline, 'Professional verified driver will be assigned'.tr),
            InfoLine(Icons.directions_car_outlined, 'Driver will drive your personal vehicle'.tr),
            InfoLine(Icons.toll, 'Tolls and parking extra (pay directly)'.tr),
            InfoLine(Icons.schedule, 'Overtime charges apply beyond package duration'.tr),
            const SizedBox(height: 6),
            NoticeRow('Please ensure car documents and fuel are ready'.tr, tone: NoticeTone.warning),
          ],
        ),
        // No fixed "extra charges" list: it named rupee amounts (night ₹200,
        // overtime ₹100, ₹1500 next day, food ₹200/day) that the server never
        // charged. The price above is the trip's own fare.
      ],
    );
  }

  static String _orDash(String v) => v.isEmpty ? '—' : v;
}
