import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import '../l10n/l10n.dart';
import '../widgets/ride_ui/ride_tokens.dart';

// Ola-style bill screen shown when a delivery completes.
class ParcelBillScreen extends StatelessWidget {
  final num amount;
  final String vehicleName;
  /// The receiver was unavailable and the parcel came back to the sender. The
  /// fare still stands, but the screen must not announce a delivery.
  final bool returned;
  const ParcelBillScreen({super.key, required this.amount, this.vehicleName = 'Delivery', this.returned = false});

  @override
  Widget build(BuildContext context) {
    final amt = '₹${amount.toStringAsFixed(0)}';
    // Theme colours rather than white: in dark mode the body text is light, and
    // on a hard-coded white page the whole bill was invisible.
    final card = Theme.of(context).cardColor;
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Column(children: [
        // Header (delivered)
        Container(
          height: MediaQuery.of(context).size.height * 0.22,
          width: double.infinity,
          decoration: const BoxDecoration(gradient: LinearGradient(colors: [AppTheme.primaryBlue, Color(0xFF3B6BF0)])),
          child: SafeArea(
            child: Center(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(returned ? Icons.keyboard_return_rounded : Icons.check_circle, color: Colors.white, size: 56),
                const SizedBox(height: 8),
                Text(returned ? 'Parcel Returned'.tr : 'Parcel Delivered'.tr,
                  style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800)),
              ]),
            ),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Parcel'.tr, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: RideUi.ink(context))),
                  const SizedBox(height: 2),
                  Text('Deliver anything'.tr, style: TextStyle(fontSize: 14, color: RideUi.muted(context))),
                ])),
                Container(
                  width: 60, height: 60,
                  decoration: BoxDecoration(color: RideUi.accent(context).withValues(alpha: 0.12), borderRadius: BorderRadius.circular(14)),
                  child: Icon(Icons.local_shipping, color: RideUi.accent(context), size: 30),
                ),
              ]),
              const SizedBox(height: 20),
              // Feature row
              Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
                Flexible(child: _Feature(Icons.door_front_door_outlined, 'Doorstep\nDelivery'.tr)),
                Flexible(child: _Feature(Icons.bolt, 'Fast\nDelivery'.tr)),
                Flexible(child: _Feature(Icons.auto_awesome, 'Best in Class\nExperience'.tr)),
              ]),
              const SizedBox(height: 24),
              // Bill card
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(16), border: Border.all(color: RideUi.divider(context))),
                child: Column(children: [
                  Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    Expanded(child: Text('Total Bill (with convenience fees)'.tr, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: RideUi.ink(context)))),
                    Text(amt, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: RideUi.ink(context))),
                  ]),
                  const SizedBox(height: 14),
                  _row(context, 'Delivery charge'.tr, amt),
                  const SizedBox(height: 8),
                  _row(context, 'Total Bill (with convenience fees)'.tr, amt),
                  const SizedBox(height: 12),
                  Text(
                    'A 100% fee will be charged if orders are cancelled any time after they are accepted. However, in case of unusual delays you will not be charged a cancellation fee.'.tr,
                    style: TextStyle(fontSize: 11.5, color: RideUi.muted(context), height: 1.4),
                  ),
                ]),
              ),
              const SizedBox(height: 24),
              Text('Our fleet'.tr, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: RideUi.ink(context))),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(Icons.two_wheeler, size: 40, color: RideUi.muted(context)), const SizedBox(width: 16),
                  Icon(Icons.electric_moped, size: 40, color: RideUi.muted(context)), const SizedBox(width: 16),
                  Icon(Icons.moped, size: 40, color: RideUi.muted(context)),
                ]),
              ),
              Text(vehicleName.tr, style: TextStyle(fontSize: 13, color: RideUi.muted(context))),
            ]),
          ),
        ),
        // Done
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.pop(context),
                style: ElevatedButton.styleFrom(backgroundColor: AppTheme.primaryBlue, padding: const EdgeInsets.symmetric(vertical: 16), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))),
                child: Text('Done'.tr, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700)),
              ),
            ),
          ),
        ),
      ]),
    );
  }

  static Widget _row(BuildContext context, String l, String v) => Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Expanded(child: Text(l, style: TextStyle(fontSize: 13, color: RideUi.muted(context)))),
        const SizedBox(width: 8),
        Text(v, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: RideUi.ink(context))),
      ]);
}

class _Feature extends StatelessWidget {
  final IconData icon;
  final String label;
  const _Feature(this.icon, this.label);
  @override
  Widget build(BuildContext context) => Column(children: [
        Icon(icon, size: 26, color: Theme.of(context).colorScheme.onSurface.withOpacity(0.87)),
        const SizedBox(height: 8),
        Text(label, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: RideUi.muted(context), height: 1.3)),
      ]);
}
