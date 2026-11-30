import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../widgets/ride_ui/ride_tokens.dart';
import 'home_screen.dart';

class BookingInquiryScreen extends StatelessWidget {
  final String inquiryId;
  final String pickupLocation;
  final String dropLocation;
  final String carType;
  final String gearType;
  final String tripType;
  final String tripStartDate;
  final String tripEndDate;
  final String tripTime;

  const BookingInquiryScreen({
    Key? key,
    required this.inquiryId,
    required this.pickupLocation,
    required this.dropLocation,
    required this.carType,
    required this.gearType,
    required this.tripType,
    required this.tripStartDate,
    required this.tripEndDate,
    required this.tripTime,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvoked: (didPop) {
        if (didPop) return;
        Navigator.pushAndRemoveUntil(
          context,
          MaterialPageRoute(builder: (context) => const HomeScreen()),
          (route) => false,
        );
      },
      child: Scaffold(
        appBar: AppBar(
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () {
              Navigator.pushAndRemoveUntil(
                context,
                MaterialPageRoute(builder: (context) => const HomeScreen()),
                (route) => false,
              );
            },
          ),
          title: Text(
            'Booking Details'.tr,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                borderRadius: BorderRadius.circular(12),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.1),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                children: [
                  _buildDetailRow(context, 'Inquiry Id'.tr, inquiryId),
                  const SizedBox(height: 12),
                  _buildDetailRow(context, 'Pickup Location'.tr, pickupLocation),
                  const SizedBox(height: 12),
                  _buildDetailRow(context, 'Drop Location'.tr, dropLocation),
                  const SizedBox(height: 12),
                  _buildDetailRow(context, 'Car type'.tr, carType),
                  const SizedBox(height: 12),
                  _buildDetailRow(context, 'Trip Type'.tr, tripType.tr),
                  const SizedBox(height: 12),
                  _buildDetailRow(context, 'Trip start date'.tr, tripStartDate),
                  if (tripType == 'Round Trip') ...[
                    const SizedBox(height: 12),
                    _buildDetailRow(context, 'Trip end date'.tr, tripEndDate),
                  ],
                  const SizedBox(height: 12),
                  _buildDetailRow(context, 'Trip time'.tr, tripTime),
                ],
              ),
            ),
            const SizedBox(height: 24),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                borderRadius: BorderRadius.circular(12),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.1),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Trip Conditions'.tr,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (tripType == 'One Way') ...[
                    _buildConditionItem(context, Icons.toll, 'Tolls and state taxi extra pay'.tr),
                    const SizedBox(height: 8),
                    _buildConditionItem(context, Icons.local_parking, 'Parking charges extra'.tr),
                  ] else ...[
                    _buildConditionItem(context, Icons.toll, 'Tolls and state taxi extra pay'.tr),
                    const SizedBox(height: 8),
                    _buildConditionItem(context, Icons.local_parking, 'Parking charges extra'.tr),
                    const SizedBox(height: 8),
                    _buildConditionItem(context, Icons.route, 'Minimum per day 250km running'.tr),
                    const SizedBox(height: 8),
                    _buildConditionItem(context, Icons.person, 'Driver allowance per 24 hours - ₹250'.tr),
                    const SizedBox(height: 8),
                    _buildConditionItem(context, Icons.nightlight, 'Night drive allowance - ₹250/night'.tr),
                  ],
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.orange.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.orange.withOpacity(0.3)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.payment, color: Colors.orange, size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Customer - pay the driver directly'.tr,
                            style: TextStyle(
                              fontSize: 13,
                              color: Theme.of(context).brightness == Brightness.dark ? Colors.orange[300] : Colors.orange[800],
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Spacer(),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () {
                  Navigator.pushAndRemoveUntil(
                    context,
                    MaterialPageRoute(builder: (context) => const HomeScreen()),
                    (route) => false,
                  );
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blue,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                child: Text(
                  'Go Home'.tr,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

  Widget _buildConditionItem(BuildContext context, IconData icon, String text) {
    return Row(
      children: [
        Icon(icon, size: 18, color: RideUi.muted(context)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 14,
              color: RideUi.muted(context),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDetailRow(BuildContext context, String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 120,
          child: Text(
            '$label :',
            style: TextStyle(
              fontSize: 14,
              color: RideUi.muted(context),
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              fontSize: 14,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
      ],
    );
  }
}