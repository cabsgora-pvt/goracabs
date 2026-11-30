import 'package:flutter/material.dart';
import 'home_screen.dart';
import '../widgets/ride_ui/ride_ui.dart';
import '../l10n/l10n.dart';

class RentalBookingDetailsScreen extends StatelessWidget {
  final String inquiryId;
  final String pickupLocation;
  final String dropLocation;
  final String duration;
  final String vehicle;
  final String price;
  final String date;
  final String time;
  final String? driverName;
  final String? driverRating;
  final String? driverPhone;
  final String? driverExperience;
  final String? vehicleNumber;
  final String? vehicleModel;
  final String? vehicleColor;

  const RentalBookingDetailsScreen({
    Key? key,
    required this.inquiryId,
    required this.pickupLocation,
    required this.dropLocation,
    required this.duration,
    required this.vehicle,
    required this.price,
    required this.date,
    required this.time,
    this.driverName,
    this.driverRating,
    this.driverPhone,
    this.driverExperience,
    this.vehicleNumber,
    this.vehicleModel,
    this.vehicleColor,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    void home() => Navigator.pushAndRemoveUntil(
          context,
          MaterialPageRoute(builder: (context) => const HomeScreen()),
          (route) => false,
        );
    return ServiceSummaryPage(
      title: 'Rental Booking Details'.tr,
      subtitle: 'Inquiry ID: {id}'.trf({'id': inquiryId}),
      onHome: home,
      children: [
        SummaryVehicleTile(
          leading: const VehicleThumb(fallbackIcon: Icons.directions_car, size: 48),
          name: vehicle,
          caption: duration,
          price: price,
          priceCaption: 'Total Price'.tr,
        ),
        const SizedBox(height: 12),
        SummaryRouteTile(pickup: pickupLocation, drop: dropLocation),

        // Driver and vehicle (once assigned)
        if (driverName != null) ...[
          ServiceSection('Driver Details'.tr, top: 20),
          AssignedDriverCard(
            name: driverName!,
            rating: driverRating,
            experience: driverExperience,
            phone: driverPhone,
            vehicleModel: vehicleModel,
            vehicleColor: vehicleColor,
            vehicleNumber: vehicleNumber,
          ),
        ] else if (vehicleNumber != null) ...[
          ServiceSection('Vehicle Details'.tr, top: 20),
          SummaryVehicleTile(
            leading: const VehicleThumb(fallbackIcon: Icons.directions_car, size: 40),
            name: vehicleModel ?? vehicle,
            caption: [vehicleNumber, vehicleColor].whereType<String>().where((s) => s.isNotEmpty).join(' · '),
          ),
        ],

        ServiceSection('Booking Summary'.tr, top: 20),
        SummaryRow('Duration'.tr, duration, icon: Icons.schedule),
        SummaryRow('Vehicle'.tr, vehicle, icon: Icons.directions_car_outlined),
        SummaryRow('Date'.tr, date, icon: Icons.calendar_today_outlined),
        SummaryRow('Time'.tr, time, icon: Icons.access_time),
        const RideDivider(vertical: 8),
        SummaryRow('Total Price'.tr, price, bold: true),

        const SizedBox(height: 16),
        CollapsibleInfo(
          title: 'Rental Benefits'.tr,
          icon: Icons.verified_outlined,
          children: [
            InfoLine(Icons.alt_route, 'Unlimited stops within package duration'.tr),
            InfoLine(Icons.verified_user_outlined, 'Professional and verified pilot'.tr),
            InfoLine(Icons.cleaning_services_outlined, 'Clean and well-maintained vehicle'.tr),
            InfoLine(Icons.lock_clock_outlined, 'Fixed price with no surge charges'.tr),
          ],
        ),
        const SizedBox(height: 10),
        CollapsibleInfo(
          title: 'Rental Conditions'.tr,
          icon: Icons.info_outline,
          children: [
            InfoLine(Icons.toll, 'Tolls and parking charges are extra'.tr),
            InfoLine(Icons.local_gas_station_outlined, 'Fuel included in the package'.tr),
            InfoLine(Icons.more_time, 'Overtime charges ₹150 per hour beyond package duration'.tr),
            InfoLine(Icons.nightlight_outlined, 'Night charges (11 PM - 6 AM) ₹200 extra'.tr),
            InfoLine(Icons.person_outline, 'Driver allowance ₹200 per day for outstation'.tr),
            const SizedBox(height: 6),
            NoticeRow('Additional charges to be paid directly to driver'.tr, icon: Icons.payments_outlined, tone: NoticeTone.warning),
          ],
        ),
      ],
    );
  }
}
