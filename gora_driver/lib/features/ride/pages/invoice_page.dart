import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';
import '../../../l10n/l10n.dart';
import '../../../models/models.dart';
import '../../../services/driver_api_service.dart';
import '../../account/pages/support_page.dart';
import '../logic/rider_rating.dart';
import '../widgets/cash_not_paid_button.dart';
import '../widgets/ride_details_sheet.dart' show paymentModeIcon, serviceName;
import '../../../widgets/captain_ui/captain_ui.dart';

/// One line of a service's own bill on the completion screen ("Extra km
/// ₹120"). [label] is already in the app's language.
class FareLine {
  final String label;
  final num amount;
  /// An extra over what was booked (extra hours / km, overtime): in orange.
  final bool extra;
  const FareLine(this.label, this.amount, {this.extra = false});
}

// Arguments passed to the completion screen: the ride plus the money split
// returned by the complete-ride API (driver's earning + the admin commission).
class RideCompletionArgs {
  final RideRequestModel ride;
  final num driverEarning;
  final num adminProfit; // commission taken by admin; 0 when a subscription covers it
  /// Tolls the rider paid the driver back, in hand. Not earnings: no commission.
  final num tollCollected;
  /// The rider has not paid yet (an online ride, or a prepaid ride's rest):
  /// the earning reaches the wallet only once they do — shown as "Pending".
  final bool earningPending;
  /// What the ride billed, tip included (/complete's `fare`); 0 when not
  /// known — then the booked fare is shown.
  final num fare;
  /// How it was settled ('cash' | 'online' | 'wallet'); null: the ride's own.
  final String? paymentMode;
  /// The service's own bill, line by line (rental base / extra hours / extra
  /// km / night, hire booked fare / overtime). Empty: no breakdown is known.
  final List<FareLine> fareLines;
  /// What was used, for services priced by time: "2.5 hr · 34.2 km used".
  final String usage;
  /// The cash the driver took from the rider for the ride (the server's
  /// cashToCollect); 0 when none or not known.
  final num cashCollected;
  /// A parcel's cash on delivery, collected for the sender (not earnings).
  final num codCollected;
  const RideCompletionArgs(this.ride,
      {this.driverEarning = 0, this.adminProfit = 0, this.tollCollected = 0, this.earningPending = false,
      this.fare = 0, this.paymentMode, this.fareLines = const [], this.usage = '', this.cashCollected = 0,
      this.codCollected = 0});

  RideCompletionArgs copyWith({List<FareLine>? fareLines, String? usage}) => RideCompletionArgs(ride,
      driverEarning: driverEarning, adminProfit: adminProfit, tollCollected: tollCollected,
      earningPending: earningPending, fare: fare, paymentMode: paymentMode,
      fareLines: fareLines ?? this.fareLines, usage: usage ?? this.usage,
      cashCollected: cashCollected, codCollected: codCollected);
}

/// The money lines of the Ride completed screen.
class InvoiceFigures {
  /// Ride fare without the tip.
  final num tripFare;
  final num tip;
  final num commission;
  /// What the driver keeps: the server's driverEarning, or worked out from
  /// the lines above when an older reply did not send it.
  final num net;
  final bool cash;
  const InvoiceFigures({required this.tripFare, required this.tip, required this.commission, required this.net, required this.cash});

  factory InvoiceFigures.of(RideCompletionArgs a) {
    final r = a.ride;
    final tip = r.tipAmount;
    final gross = a.fare > 0 ? a.fare : (r.totalFareValue > 0 ? r.totalFareValue : r.baseFare + tip);
    final trip = (gross - tip) < 0 ? 0 : gross - tip;
    final net = a.driverEarning > 0 ? a.driverEarning : (gross - a.adminProfit < 0 ? 0 : gross - a.adminProfit);
    return InvoiceFigures(
      tripFare: trip, tip: tip, commission: a.adminProfit, net: net,
      cash: (a.paymentMode ?? r.paymentMode) == 'cash',
    );
  }
}

/// "₹18 commission taken from your wallet" — a cash ride: the rider paid the
/// driver the whole fare, so Gora's part comes out of the wallet.
String commissionFromWalletText(num c) => '₹{n} commission taken from your wallet'.trf({'n': c.round()});

/// Under the earning on an unpaid ride (English; shown through `.tr`).
const earningPendingText = 'Pending — added to your wallet once the rider pays';

/// "Cash" / "Online" / "Wallet" — how the rider paid (English; `.tr`).
String paidByText(String mode) => switch (mode) {
      'cash' => 'Cash',
      'wallet' => 'Gora wallet',
      _ => 'Online',
    };

// "Ride completed": shown after every service — taxi, rental, outstation,
// parcel, hire. What the ride billed and what the driver keeps (never the
// gross fare as "earning"), how it was paid, the ride itself (distance and
// time, pickup → stops → drop), the rider, and the rating.
class InvoicePage extends StatefulWidget {
  static const route = '/invoice';
  const InvoicePage({super.key});
  @override
  State<InvoicePage> createState() => _InvoicePageState();
}

class _InvoicePageState extends State<InvoicePage> {
  int _stars = 5;
  final Set<String> _selected = {};
  bool _submitting = false;

  void _rate(int stars) => setState(() {
        _stars = stars;
        // Tags of the old stars do not carry over ("Rude" with 5 stars).
        _selected.retainAll(keepTagsFor(stars, _selected));
      });

  Future<void> _done(RideRequestModel? ride) async {
    if (_submitting) return;
    setState(() => _submitting = true);
    if (ride != null && ride.id.isNotEmpty && _stars > 0) {
      try {
        await DriverApiService.rateRide(ride.id, _stars, riderReviewText(_stars, _selected));
      } catch (_) {}
    }
    if (!mounted) return;
    Navigator.pushNamedAndRemoveUntil(context, '/home', (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    final args = ModalRoute.of(context)?.settings.arguments;
    // Accept the new args object, but stay backward-compatible with a bare ride.
    final RideCompletionArgs data = args is RideCompletionArgs
        ? args
        : RideCompletionArgs(args as RideRequestModel? ?? _fallbackRide());
    final ride = data.ride;

    final fig = InvoiceFigures.of(data);
    final earning = fig.net;
    final distKm = ride.distanceKm > 0 ? ride.distanceKm : ride.pickupDistanceKm;
    final perKm = distKm > 0 ? earning / distKm : 0;
    // Rentals and hires carry no ride distance or duration here (they are
    // priced by time), so "0.00 km · 0 min" and "₹0.00 per km" were shown for
    // rides that did cover ground. Leave out what is not known.
    final tripLine = [
      if (distKm > 0) '${distKm.toStringAsFixed(2)} km',
      if (ride.durationMin > 0) '${ride.durationMin} min',
    ].join(' · ');
    final mode = data.paymentMode ?? ride.paymentMode;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.white,
        surfaceTintColor: AppColors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        bottom: PreferredSize(preferredSize: const Size.fromHeight(1), child: Container(height: 1, color: AppColors.divider)),
        automaticallyImplyLeading: false,
        title: Text('Ride completed'.tr,
            style: TextStyle(color: AppColors.textDark, fontWeight: FontWeight.w800, fontSize: 20)),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: OutlinedButton.icon(
              onPressed: () => Navigator.pushNamed(context, SupportPage.route),
              icon: Icon(Icons.headset_mic_outlined, size: 18, color: AppColors.textDark),
              label: Text('Help'.tr, style: TextStyle(color: AppColors.textDark, fontWeight: FontWeight.w600)),
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: AppColors.divider),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
              ),
            ),
          ),
        ],
      ),
      body: Column(children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              // ── Which ride ──
              Row(children: [
                Container(
                  width: 36, height: 36,
                  decoration: BoxDecoration(color: AppColors.green.withValues(alpha: 0.14), shape: BoxShape.circle),
                  child: const Icon(Icons.check_rounded, color: AppColors.green, size: 22),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    [serviceName(ride.service).tr, if (ride.vehicleTypeName.isNotEmpty) ride.vehicleTypeName].join(' · '),
                    key: const ValueKey('invoice_service'),
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: AppColors.textDark),
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              // ── Earning ── what the driver keeps, then how it was made up.
              _Card(child: Column(children: [
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(data.earningPending ? 'Net earning · Pending'.tr : 'Net earning'.tr, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.textDark)),
                    const SizedBox(height: 6),
                    Text('₹${earning.toStringAsFixed(0)}',
                        style: TextStyle(fontSize: 40, fontWeight: FontWeight.w900,
                            color: data.earningPending ? AppColors.orange : AppColors.green)),
                    if (data.earningPending) ...[
                      const SizedBox(height: 2),
                      Text(earningPendingText.tr,
                          key: const ValueKey('earning_pending'),
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.orange)),
                    ],
                    if (tripLine.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(tripLine,
                          style: TextStyle(fontSize: 13, color: AppColors.textGrey, fontWeight: FontWeight.w600)),
                    ],
                    if (data.usage.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(data.usage,
                          key: const ValueKey('invoice_usage'),
                          style: TextStyle(fontSize: 13, color: AppColors.textGrey, fontWeight: FontWeight.w600)),
                    ],
                  ])),
                ]),
                Divider(color: AppColors.divider, height: 28),
                _line('Ride fare'.tr, '₹${fig.tripFare.toStringAsFixed(0)}'),
                // The service's own bill under the fare: base, extra hours /
                // km, overtime, night charge.
                for (final l in data.fareLines)
                  Padding(
                    padding: const EdgeInsets.only(left: 12),
                    child: _line(l.label, '₹${l.amount.round()}', small: true,
                        color: l.extra ? AppColors.orange : AppColors.textGrey),
                  ),
                if (fig.tip > 0) _line('Tip from rider'.tr, '+ ₹${fig.tip.toStringAsFixed(0)}', color: AppColors.green),
                _line(fig.commission > 0 ? 'Gora commission'.tr : 'Commission (none on this ride)'.tr,
                    fig.commission > 0 ? '- ₹${fig.commission.toStringAsFixed(0)}' : '₹0'),
                if (fig.cash && fig.commission > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(children: [
                      Icon(Icons.account_balance_wallet_outlined, size: 16, color: AppColors.textGrey),
                      const SizedBox(width: 6),
                      Expanded(child: Text(commissionFromWalletText(fig.commission),
                          key: const ValueKey('commission_from_wallet'),
                          style: TextStyle(fontSize: 12, color: AppColors.textGrey, fontWeight: FontWeight.w600))),
                    ]),
                  ),
                if (data.tollCollected > 0) ...[
                  Divider(color: AppColors.divider, height: 28),
                  Row(children: [
                    Icon(Icons.toll, color: Cap.accent, size: 20),
                    const SizedBox(width: 8),
                    Expanded(child: Text('Toll collected from rider'.tr,
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textDark))),
                    Text('₹${data.tollCollected.toStringAsFixed(0)}',
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: AppColors.textDark)),
                  ]),
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('Repays the tolls you paid — not part of your earning, no commission.'.tr,
                        style: TextStyle(fontSize: 11.5, color: AppColors.textGrey)),
                  ),
                ],
                if (perKm > 0) ...[
                  Divider(color: AppColors.divider, height: 28),
                  Row(children: [
                    const Icon(Icons.check_circle, color: AppColors.green, size: 20),
                    const SizedBox(width: 8),
                    Text('₹{n} per km earned'.trf({'n': perKm.toStringAsFixed(2)}),
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.textDark)),
                  ]),
                ],
              ])),
              const SizedBox(height: 14),
              // ── Payment ──
              _Card(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _title('Payment'.tr),
                const SizedBox(height: 8),
                Row(children: [
                  Icon(paymentModeIcon(mode), size: 20, color: mode == 'cash' ? AppColors.green : Cap.accent),
                  const SizedBox(width: 8),
                  Expanded(child: Text(paidByText(mode).tr,
                      key: const ValueKey('invoice_paid_by'),
                      style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: AppColors.textDark))),
                  _statusPill(data.earningPending ? 'Payment pending'.tr : 'Paid'.tr,
                      data.earningPending ? AppColors.orange : AppColors.green),
                ]),
                if (data.cashCollected > 0)
                  _line('Cash collected from rider'.tr, '₹${data.cashCollected.round()}'),
                if (data.codCollected > 0) ...[
                  _line('COD collected for the sender'.tr, '₹${data.codCollected.round()}'),
                  Text("The sender's money — not part of your earning.".tr,
                      style: TextStyle(fontSize: 11.5, color: AppColors.textGrey)),
                ],
                // C9: the rider left without paying the cash.
                if (mode == 'cash' && ride.id.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  CashNotPaidButton(rideId: ride.id),
                ],
              ])),
              const SizedBox(height: 14),
              // ── The ride ──
              _Card(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _title('Ride'.tr),
                const SizedBox(height: 8),
                _place(Icons.radio_button_checked, AppColors.green, 'Pickup'.tr, ride.pickupAddress),
                for (final (i, s) in ride.stops.indexed)
                  _place(Icons.trip_origin, AppColors.orange, 'Stop {n}'.trf({'n': i + 1}), (s['address'] ?? '').toString()),
                if (ride.dropAddress.trim().isNotEmpty)
                  _place(Icons.location_on, AppColors.red, 'Drop'.tr, ride.dropAddress),
                if (ride.service == 'outstation' && (ride.cityFrom.isNotEmpty || ride.cityTo.isNotEmpty))
                  _fact(Icons.alt_route_rounded, '${ride.cityFrom} ${ride.tripType == 'round_trip' ? '⇄' : '→'} ${ride.cityTo}'),
                if (ride.service == 'rental' && (ride.packageHours > 0 || ride.packageKm > 0))
                  _fact(Icons.timer_outlined, 'Package {h} hr · {km} km'.trf({'h': ride.packageHours, 'km': ride.packageKm})),
                if (ride.service == 'hire_driver' && ride.hireTotalHours > 0)
                  _fact(Icons.timer_outlined, 'Booked {h} hr'.trf({'h': ride.hireTotalHours})),
                if (ride.service == 'delivery')
                  _fact(Icons.inventory_2_outlined, [
                    ride.itemType.isNotEmpty ? ride.itemType : 'Parcel'.tr,
                    if (ride.receiverName.isNotEmpty) 'to {name}'.trf({'name': ride.receiverName}),
                  ].join(' · ')),
              ])),
              const SizedBox(height: 14),
              // ── Rider ──
              _Card(child: Row(children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: AppColors.cardBg,
                  backgroundImage: ride.userProfilePicUrl.isNotEmpty && !ride.isForOther ? NetworkImage(ride.userProfilePicUrl) : null,
                  child: ride.userProfilePicUrl.isNotEmpty && !ride.isForOther
                      ? null
                      : Text(ride.travellerName.trim().isNotEmpty ? ride.travellerName.trim()[0].toUpperCase() : '?',
                          style: TextStyle(color: AppColors.textDark, fontWeight: FontWeight.w800)),
                ),
                const SizedBox(width: 12),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(ride.travellerName,
                      key: const ValueKey('invoice_rider'),
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.textDark)),
                  Text(
                    ride.isForOther
                        ? 'Passenger · booked by {name}'.trf({'name': ride.userName})
                        : (ride.service == 'delivery' ? 'Sender'.tr : 'Rider'.tr),
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, color: AppColors.textGrey)),
                ])),
                if (ride.riderRating > 0) ...[
                  const Icon(Icons.star_rounded, size: 18, color: Color(0xFFFFB300)),
                  const SizedBox(width: 2),
                  Text(ride.riderRating.toStringAsFixed(1),
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: AppColors.textDark)),
                ],
              ])),
              const SizedBox(height: 14),
              // ── Rate the rider ──
              _Card(child: Column(children: [
                Text('Rate your rider'.tr, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.textDark)),
                const SizedBox(height: 12),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: List.generate(5, (i) =>
                  GestureDetector(
                    key: ValueKey('invoice_star_${i + 1}'),
                    onTap: () => _rate(i + 1),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Icon(i < _stars ? Icons.star_rounded : Icons.star_border_rounded,
                          color: AppColors.orange, size: 46),
                    ),
                  ),
                )),
                const SizedBox(height: 6),
                Text(_ratingLabel(_stars),
                    style: TextStyle(color: _stars <= 2 ? AppColors.red : AppColors.green,
                        fontWeight: FontWeight.w800, fontSize: 13, letterSpacing: 0.5)),
              ])),
              const SizedBox(height: 14),
              // ── Quick tags: what they are follows the stars ──
              if (riderRatingTags(_stars).isNotEmpty)
                _Card(child: Column(children: [
                  Text(riderRatingQuestion(_stars).tr,
                      key: const ValueKey('rating_question'),
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.textDark)),
                  const SizedBox(height: 12),
                  Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: riderRatingTags(_stars).map((tag) {
                    final sel = _selected.contains(tag);
                    final c = _stars <= 2 ? AppColors.red : (AppColors.dark ? AppColors.primaryLight : AppColors.primary);
                    return GestureDetector(
                      key: ValueKey('rating_tag_$tag'),
                      onTap: () => setState(() => sel ? _selected.remove(tag) : _selected.add(tag)),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                        decoration: BoxDecoration(
                          color: sel ? c.withValues(alpha: 0.12) : AppColors.cardBg,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(color: sel ? c : AppColors.divider),
                        ),
                        child: Text(tag.tr, style: TextStyle(
                          color: sel ? c : AppColors.textGrey,
                          fontWeight: sel ? FontWeight.w700 : FontWeight.w500, fontSize: 13,
                        )),
                      ),
                    );
                  }).toList()),
                ])),
            ]),
          ),
        ),
        // ── Done (brand colour, not yellow) ──
        Container(
          padding: EdgeInsets.fromLTRB(16, 10, 16, 12 + MediaQuery.of(context).padding.bottom),
          decoration: BoxDecoration(
            color: AppColors.white,
            border: Border(top: BorderSide(color: AppColors.divider)),
          ),
          child: SizedBox(
            width: double.infinity,
            height: 54,
            child: ElevatedButton(
              onPressed: _submitting ? null : () => _done(ride),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                disabledBackgroundColor: AppColors.primary.withValues(alpha: 0.5),
                elevation: 0,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              child: _submitting
                  ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : Text('Done'.tr, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _title(String t) => Text(t.toUpperCase(),
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.4, color: AppColors.textGrey));

  Widget _statusPill(String text, Color c) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
    child: Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: c)),
  );

  Widget _place(IconData icon, Color color, String label, String address) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, size: 17, color: color),
      const SizedBox(width: 10),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(fontSize: 10.5, color: AppColors.textGrey, fontWeight: FontWeight.w700)),
        Text(address, maxLines: 2, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textDark)),
      ])),
    ]),
  );

  Widget _fact(IconData icon, String text) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(children: [
      Icon(icon, size: 17, color: AppColors.textGrey),
      const SizedBox(width: 10),
      Expanded(child: Text(text, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textDark))),
    ]),
  );

  Widget _line(String label, String value, {bool bold = false, bool small = false, Color? color}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(children: [
      Expanded(child: Text(label, style: TextStyle(fontSize: small ? 12.5 : 13.5,
          fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: small ? (color ?? AppColors.textGrey) : AppColors.textDark))),
      Text(value, style: TextStyle(fontSize: bold ? 15.5 : (small ? 12.5 : 14),
          fontWeight: bold ? FontWeight.w900 : FontWeight.w700, color: color ?? AppColors.textDark)),
    ]),
  );

  String _ratingLabel(int s) {
    if (s <= 0) return 'TAP TO RATE'.tr;
    if (s <= 2) return 'POOR'.tr;
    if (s == 3) return 'OKAY'.tr;
    if (s == 4) return 'GOOD'.tr;
    return 'EXCELLENT'.tr;
  }

  RideRequestModel _fallbackRide() => const RideRequestModel(
        id: '', userName: 'Customer', userPhone: '', userRating: '5.0',
        pickupAddress: '', dropAddress: '', distance: '0 km', fare: '₹ 0', eta: '0 min',
        rideType: 'taxi', pickupLat: null, pickupLng: null, dropLat: null, dropLng: null,
      );
}

class _Card extends StatelessWidget {
  final Widget child;
  const _Card({required this.child});
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.divider),
        ),
        child: child,
      );
}
