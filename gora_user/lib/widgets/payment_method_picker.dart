import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import 'ride_ui/ride_tokens.dart';

const _brand = Color(0xFF0A3CC8);

// Bottom sheet to change the payment method during a ride. Returns the chosen
// value ('cash' | 'wallet' | 'online') or null if dismissed. [wallet] /
// [online] false leave out a method the admin has switched off.
Future<String?> showPaymentPicker(BuildContext context, String current, {bool wallet = true, bool online = true}) {
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (_) {
      // The navy is too dark on the dark sheet: the lighter brand blue there.
      final accent = RideUi.accent(context);
      Widget opt(String value, String label, IconData icon) => ListTile(
            key: ValueKey('pay-option-$value'),
            leading: Icon(icon, color: accent),
            title: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            trailing: current == value ? Icon(Icons.check_circle, color: accent) : null,
            onTap: () => Navigator.pop(context, value),
          );
      return Container(
        decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(height: 12),
            Container(width: 40, height: 4, decoration: BoxDecoration(color: Theme.of(context).dividerColor, borderRadius: BorderRadius.circular(2))),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Align(alignment: Alignment.centerLeft, child: Text('Payment method'.tr, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
            ),
            opt('cash', 'Cash'.tr, Icons.payments_outlined),
            if (wallet || current == 'wallet') opt('wallet', 'Gora Wallet'.tr, Icons.account_balance_wallet_outlined),
            if (online || current == 'online') opt('online', 'Online (UPI / Card)'.tr, Icons.credit_card),
            const SizedBox(height: 12),
          ]),
        ),
      );
    },
  );
}

// A tappable "Payment: Cash  ▾ Change" row shown on the ongoing/assigned view.
Widget paymentMethodRow(BuildContext context, String mode, VoidCallback onTap) {
  final label = mode == 'online' ? 'Online'.tr : mode == 'wallet' ? 'Wallet'.tr : 'Cash'.tr;
  final icon = mode == 'online' ? Icons.credit_card : mode == 'wallet' ? Icons.account_balance_wallet_outlined : Icons.payments_outlined;
  return InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(14),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      // Light-grey tile, matching the rest of the ride sheet.
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? Colors.white.withValues(alpha: 0.08)
            : const Color(0xFFF3F4F6),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(children: [
        Icon(icon, size: 20, color: _brand),
        const SizedBox(width: 10),
        Text('Payment'.tr, style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6))),
        const SizedBox(width: 8),
        // Flexible so a narrow phone ellipsizes instead of overflowing.
        Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700))),
        Text('Change'.tr, style: const TextStyle(color: _brand, fontWeight: FontWeight.w700, fontSize: 12)),
        const Icon(Icons.keyboard_arrow_down_rounded, color: _brand, size: 20),
      ]),
    ),
  );
}
