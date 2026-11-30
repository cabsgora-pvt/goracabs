import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import 'home_screen.dart';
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
          priceCaption: 'Approximate Price'.tr,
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
        SummaryRow('Approximate Price'.tr, price, bold: true),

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
        const SizedBox(height: 10),
        CollapsibleInfo(
          title: 'Extra charges'.tr,
          icon: Icons.receipt_long_outlined,
          children: [
            InfoLine(Icons.nightlight_outlined, 'At 11pm ₹200 for night allowance'.tr),
            InfoLine(Icons.wb_twilight, 'Till 6am ₹200 for early morning charge'.tr),
            InfoLine(Icons.more_time, 'Per hour overtime ₹100'.tr),
            InfoLine(Icons.event_busy_outlined, 'If you release the driver at 4 am then next day charges ₹1500 is applicable'.tr),
            InfoLine(Icons.restaurant_outlined, 'Food charges ₹200 per day'.tr),
          ],
        ),
      ],
    );
  }

  static String _orDash(String v) => v.isEmpty ? '—' : v;
}
