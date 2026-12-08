import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../config/app_config.dart';
import '../l10n/l10n.dart';
import '../services/api_service.dart';
import '../utils/fare_lines.dart';
import '../utils/receipt.dart';
import '../utils/ride_payable.dart';
import '../widgets/booking_for.dart' show passengerLine;
import '../widgets/payment_method_picker.dart';
import '../widgets/ride_ui/ride_ui.dart';
import 'wallet_screen.dart' show showAddMoneySheet;

// ─────────────────────────────────────────────────────────────────────────────
// "Trip details" for a ride that is still live (Rapido style): everything about
// it on one page — ride id and when it was booked, where it stands, the route
// with its stops, the PIN while it is needed, the driver and the vehicle, the
// fare line by line, how it will be paid (and changing that before the trip
// ends), the coupon, and the Support / Share / Cancel shortcuts.
//
// The page shows the ride the live ride screen keeps polling ([ride]), so it
// moves with the trip; it never polls on its own. The payment change is the one
// thing it sends: POST /rides/{id}/payment-mode. The server decides — paid at
// booking, a wallet too short, payment already requested — and the page says
// what the server said.
// ─────────────────────────────────────────────────────────────────────────────

/// The rider's name for a payment mode.
String paymentModeLabel(String mode) => switch (mode) {
      'wallet' => 'Gora Wallet'.tr,
      'online' => 'Online'.tr,
      _ => 'Cash'.tr,
    };

IconData paymentModeIcon(String mode) => switch (mode) {
      'wallet' => Icons.account_balance_wallet_outlined,
      'online' => Icons.credit_card,
      _ => Icons.payments_outlined,
    };

/// The ride's payment mode ('cash' for 'cod' or none).
String rideModeOf(Map<String, dynamic> r) {
  final m = (r['paymentMode'] ?? 'cash').toString().trim().toLowerCase();
  return m == 'wallet' || m == 'online' ? m : 'cash';
}

/// Paid for before the trip (an outstation booked by wallet / online): its
/// payment method is settled.
bool ridePrepaid(Map<String, dynamic> r) {
  final prepaid = r['prepaidAmount'];
  if (prepaid is num && prepaid > 0) return true;
  return r['service'] == 'outstation' && rideModeOf(r) != 'cash';
}

/// The trip has not ended and payment has not been asked for: the server takes
/// a new payment method (status pending / accepted / arrived / ongoing).
bool rideLive(Map<String, dynamic> r) =>
    const {'pending', 'accepted', 'arrived', 'ongoing'}.contains((r['status'] ?? '').toString()) &&
    r['awaitingPayment'] != true &&
    r['uiPhase'] != 'payment';

/// The rider may change how this ride is paid from the phone.
bool canChangeRidePayment(Map<String, dynamic> r) => rideLive(r) && !ridePrepaid(r);

/// The rider may still cancel (as the ride screen's own Cancel button): before
/// the trip starts.
bool canCancelRide(Map<String, dynamic> r) =>
    const {'pending', 'accepted', 'arrived'}.contains((r['status'] ?? '').toString()) &&
    r['awaitingPayment'] != true;

/// What the server answered to a payment-mode change, in the rider's words.
@immutable
class PaymentChange {
  final bool ok;
  /// The mode the ride now has (on success).
  final String mode;
  /// The server's refusal code: PREPAID, INSUFFICIENT_WALLET, PAYMENT_LOCKED…
  final String? code;
  final String message;
  final num? walletBalance;
  final num? amountDue;
  const PaymentChange({
    required this.ok,
    required this.mode,
    this.code,
    this.message = '',
    this.walletBalance,
    this.amountDue,
  });

  bool get walletShort => code == 'INSUFFICIENT_WALLET';

  /// Whole rupees the wallet is short of [amountDue] (0 when unknown).
  int get shortBy {
    final b = walletBalance, d = amountDue;
    if (b == null || d == null || d <= b) return 0;
    return (d - b).ceil();
  }

  /// Reads POST /rides/{id}/payment-mode's answer for a change to [requested].
  /// The server's own error text is what the rider reads; a fixed line per
  /// refusal only when it sent none.
  factory PaymentChange.of(Map<String, dynamic> res, String requested) {
    final status = res['httpStatus'];
    if (status == null && res['error'] == null && res['success'] == true) {
      final m = (res['paymentMode'] ?? requested).toString();
      return PaymentChange(ok: true, mode: m == 'wallet' || m == 'online' ? m : 'cash');
    }
    final code = res['code']?.toString();
    final server = (res['error'] ?? res['message'] ?? '').toString().trim();
    final fallback = switch (code) {
      'PREPAID' => 'This ride was paid for when you booked, so its payment method cannot be changed.'.tr,
      'INSUFFICIENT_WALLET' => 'Not enough money in your Gora wallet for this ride.'.tr,
      'PAYMENT_LOCKED' => 'Payment for this ride has already been requested, so the method cannot be changed now.'.tr,
      _ => status == 400
          ? 'That payment method is not available for this ride.'.tr
          : 'Could not change the payment method. Please try again.'.tr,
    };
    num? n(dynamic v) => v is num ? v : num.tryParse('${v ?? ''}');
    return PaymentChange(
      ok: false,
      mode: requested,
      code: code,
      message: server.isNotEmpty ? server : fallback,
      walletBalance: n(res['walletBalance']),
      amountDue: n(res['amountDue']),
    );
  }
}

/// The live ride's fare, line by line, from the server's own fields (display
/// only — the server settles the ride). Built on [TripReceipt], as the trip
/// history and invoice are; the lines add up to [liveFareTotal], any part of
/// the server's amountDue they do not itemise shown as one "Other charges" /
/// "Adjustment" line.
List<FareLine> liveFareLines(Map<String, dynamic> ride) {
  num n(dynamic v) => v is num ? v : (num.tryParse('${v ?? ''}') ?? 0);
  final rc = TripReceipt.from(ride);
  final lines = <FareLine>[FareLine('Ride fare'.tr, rc.billable)];
  if (rc.waiting > 0) lines.add(FareLine('Waiting charge'.tr, rc.waiting));
  final split = n(ride['splitCollected']);
  if (split > 0) lines.add(FareLine('Paid by co-riders'.tr, -split));
  if (rc.tip > 0) lines.add(FareLine('Tip'.tr, rc.tip));
  if (rc.autoToll > 0) lines.add(FareLine('Toll charges'.tr, rc.autoToll));
  if (rc.parking > 0) lines.add(FareLine(rc.parkingLabel(), rc.parking));
  if (rc.couponOff > 0) {
    lines.add(FareLine(rc.couponCode.isEmpty ? 'Coupon'.tr : '${'Coupon'.tr} (${rc.couponCode})', -rc.couponOff));
  }
  final mode = rideModeOf(ride);
  final prepaid = ride['service'] == 'outstation' && mode != 'cash' ? n(ride['prepaidAmount']) : 0;
  if (prepaid > 0) lines.add(FareLine('Paid at booking'.tr, -prepaid));
  final sum = lines.fold<num>(0, (a, l) => a + l.amount);
  final rest = liveFareTotal(ride) - sum;
  if (rest.abs() >= 1) lines.add(FareLine(rest > 0 ? 'Other charges'.tr : 'Adjustment'.tr, rest));
  return lines;
}

/// What the rider pays for the live ride: the server's figure (rideAmountDue).
num liveFareTotal(Map<String, dynamic> ride) => rideAmountDue(ride);

/// The ride's short id for people: the last 6 characters, upper case.
String shortRideId(String id) {
  final t = id.trim();
  return (t.length <= 6 ? t : t.substring(t.length - 6)).toUpperCase();
}

/// "Today, 9:30 AM", "Tomorrow, 6:05 PM", or "Tue 24 Sep, 9:30 AM".
String rideWhen(DateTime at, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(at.year, at.month, at.day);
  final h = at.hour % 12 == 0 ? 12 : at.hour % 12;
  final time = '$h:${at.minute.toString().padLeft(2, '0')} ${at.hour < 12 ? 'AM' : 'PM'}';
  final diff = day.difference(today).inDays;
  if (diff == 0) return 'Today, {time}'.trf({'time': time});
  if (diff == 1) return 'Tomorrow, {time}'.trf({'time': time});
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${days[at.weekday - 1].tr} ${at.day} ${months[at.month - 1].tr}, $time';
}

/// Where the ride stands, in the rider's words (the server's label first).
String rideStatusLabel(Map<String, dynamic> r) {
  final own = (r['uiPhaseLabel'] ?? '').toString().trim();
  if (own.isNotEmpty) return own.tr;
  if (r['awaitingPayment'] == true || r['uiPhase'] == 'payment') return 'Payment due'.tr;
  return switch ((r['status'] ?? '').toString()) {
    'accepted' => 'Driver on the way'.tr,
    'arrived' => 'Driver has arrived'.tr,
    'ongoing' => 'Trip in progress'.tr,
    'completed' => 'Completed'.tr,
    'cancelled' => 'Cancelled'.tr,
    _ => 'Looking for nearby drivers'.tr,
  };
}

class LiveTripDetailsScreen extends StatefulWidget {
  /// The ride as the live ride screen last read it; the page follows it.
  final ValueListenable<Map<String, dynamic>?> ride;
  final String rideId;
  /// A new payment mode the server accepted: the ride screen shows it and
  /// reads the ride again.
  final ValueChanged<String> onPaymentChanged;
  /// The server refused a change because the ride moved on: read it again.
  final VoidCallback? onRefresh;
  final VoidCallback? onShare;
  final VoidCallback? onSupport;
  /// The ride screen's own cancel (reasons sheet, fee), after this page closes.
  final VoidCallback? onCancel;
  final VoidCallback? onDriverTap;

  const LiveTripDetailsScreen({
    super.key,
    required this.ride,
    required this.rideId,
    required this.onPaymentChanged,
    this.onRefresh,
    this.onShare,
    this.onSupport,
    this.onCancel,
    this.onDriverTap,
  });

  @override
  State<LiveTripDetailsScreen> createState() => _LiveTripDetailsScreenState();
}

class _LiveTripDetailsScreenState extends State<LiveTripDetailsScreen> {
  bool _changing = false;
  // The last refusal for a short wallet: kept on the page with "Add money".
  PaymentChange? _short;

  static const _rupee = '₹';
  String _money(num v) => v < 0 ? '−$_rupee${(-v).round()}' : '$_rupee${v.round()}';

  Future<void> _changePayment(Map<String, dynamic> r) async {
    if (_changing) return;
    final current = rideModeOf(r);
    // Only methods the admin has on (cached after the first read).
    final cfg = await ApiService.getPaymentConfig();
    if (!mounted) return;
    final online = cfg['razorpay'] is Map && (cfg['razorpay'] as Map)['enabled'] == true;
    final picked = await showPaymentPicker(context, current, wallet: cfg['walletEnabled'] != false, online: online);
    if (picked == null || picked == current || !mounted) return;
    await _submit(picked);
  }

  Future<void> _submit(String mode) async {
    setState(() {
      _changing = true;
      _short = null;
    });
    Map<String, dynamic> res;
    try {
      res = await ApiService.changeRidePaymentMode(widget.rideId, mode);
    } catch (_) {
      res = {'error': 'Could not reach Gora. Check your connection.'.tr};
    }
    if (!mounted) return;
    final c = PaymentChange.of(res, mode);
    setState(() {
      _changing = false;
      _short = c.walletShort ? c : null;
    });
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    if (c.ok) {
      widget.onPaymentChanged(c.mode);
      messenger.showSnackBar(SnackBar(
        key: const ValueKey('payment-changed'),
        content: Text('Payment method changed to {method}'.trf({'method': paymentModeLabel(c.mode)})),
      ));
      return;
    }
    messenger.showSnackBar(SnackBar(
      key: ValueKey('payment-refused-${c.code ?? 'error'}'),
      content: Text(c.message),
      backgroundColor: Colors.red[700],
      duration: const Duration(seconds: 6),
      persist: false,
      action: c.walletShort ? SnackBarAction(label: 'Add money'.tr, textColor: Colors.white, onPressed: _addMoney) : null,
    ));
    // Paid at booking, or payment already asked for: the ride has moved on.
    if (c.code == 'PREPAID' || c.code == 'PAYMENT_LOCKED') widget.onRefresh?.call();
  }

  /// Tops the wallet up by what it is short, then asks for the wallet again.
  Future<void> _addMoney() async {
    final need = _short?.shortBy ?? 0;
    final added = await showAddMoneySheet(context, initialAmount: need > 0 ? need : null);
    if (added && mounted) await _submit('wallet');
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Map<String, dynamic>?>(
      valueListenable: widget.ride,
      builder: (context, ride, _) {
        final r = ride ?? const <String, dynamic>{};
        return Scaffold(
          backgroundColor: RideUi.surface(context),
          appBar: AppBar(
            backgroundColor: RideUi.surface(context),
            elevation: 0,
            leading: IconButton(
              tooltip: 'Back'.tr,
              icon: Icon(Icons.arrow_back, color: RideUi.ink(context)),
              onPressed: () => Navigator.maybePop(context),
            ),
            title: Text('Trip details'.tr, style: RideUi.title(context, size: 18)),
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            children: [
              _header(r),
              if (_pin(r) case final pin?) ...[const SizedBox(height: 12), pin],
              const SizedBox(height: 12),
              _route(r),
              const SizedBox(height: 12),
              _driver(r),
              const SizedBox(height: 12),
              _fare(r),
              const SizedBox(height: 12),
              _payment(r),
              const SizedBox(height: 16),
              _actions(r),
            ],
          ),
        );
      },
    );
  }

  Widget _card({Key? key, required Widget child}) => Container(
        key: key,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: RideUi.tile(context),
          borderRadius: BorderRadius.circular(RideUi.radius),
        ),
        child: child,
      );

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(text, style: RideUi.caption(context, size: 12).copyWith(fontWeight: FontWeight.w800)),
      );

  // Ride id (tap to copy), when it was booked, the vehicle and the status.
  Widget _header(Map<String, dynamic> r) {
    final id = (r['_id'] ?? r['id'] ?? widget.rideId).toString();
    final created = DateTime.tryParse('${r['createdAt'] ?? ''}')?.toLocal();
    final vehicle = (r['vehicleType'] ?? '').toString().trim();
    return _card(
      key: const ValueKey('trip-details-header'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text(vehicle.isEmpty ? 'Ride'.tr : vehicle.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: RideUi.body(context, size: 17, weight: FontWeight.w900)),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Container(
              key: const ValueKey('trip-details-status'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: RideUi.accent(context).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(rideStatusLabel(r), maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: RideUi.accent(context))),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        InkWell(
          key: const ValueKey('trip-details-id'),
          onTap: () {
            Clipboard.setData(ClipboardData(text: id));
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(SnackBar(content: Text('Ride ID copied'.tr)));
          },
          child: Row(children: [
            Flexible(
              child: Text('Ride ID #{id}'.trf({'id': shortRideId(id)}), maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: RideUi.body(context, size: 13, weight: FontWeight.w700)),
            ),
            const SizedBox(width: 6),
            Icon(Icons.copy_rounded, size: 14, color: RideUi.muted(context)),
          ]),
        ),
        if (created != null) ...[
          const SizedBox(height: 2),
          Text('Booked {when}'.trf({'when': rideWhen(created)}), style: RideUi.caption(context, size: 12.5)),
        ],
        if (passengerLine(r) case final who?) ...[
          const SizedBox(height: 6),
          Text(who, maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.body(context, size: 12.5, weight: FontWeight.w700)),
        ],
      ]),
    );
  }

  /// The PIN the rider must give the driver, while it is still needed.
  Widget? _pin(Map<String, dynamic> r) {
    final status = (r['status'] ?? '').toString();
    final parcel = r['service'] == 'delivery';
    String otp = '';
    String label = '';
    String? sub;
    if (const {'pending', 'accepted', 'arrived'}.contains(status) && r['otpLocked'] != true) {
      otp = (r['otp'] ?? '').toString();
      if (parcel) {
        label = 'Pickup PIN — give it to the driver when they collect'.tr;
      } else {
        label = 'Ride PIN'.tr;
        sub = 'Share PIN with driver to start'.tr;
      }
    } else if (parcel && status == 'ongoing' && r['dropOtpLocked'] != true) {
      otp = (r['dropOtp'] ?? '').toString();
      // The same words as the ride screen's own delivery-PIN row.
      label = 'Share this OTP with the person receiving the parcel'.tr;
    }
    if (otp.isEmpty) return null;
    return _card(
      key: const ValueKey('trip-details-pin'),
      child: Row(children: [
        PinChip(otp),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: RideUi.body(context, size: 14, weight: FontWeight.w800)),
            if (sub != null) ...[
              const SizedBox(height: 2),
              Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 12)),
            ],
          ]),
        ),
      ]),
    );
  }

  // Pickup, each stop, drop.
  Widget _route(Map<String, dynamic> r) {
    final pickup = (r['pickupAddress'] ?? '').toString().trim();
    final drop = (r['dropAddress'] ?? '').toString().trim();
    final stops = TripReceipt.stopsOf(r);
    Widget row(Widget marker, String label, String text, {bool line = true}) => IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: 16,
              child: Column(children: [
                const SizedBox(height: 4),
                marker,
                if (line) Expanded(child: Container(width: 2, margin: const EdgeInsets.symmetric(vertical: 3),
                    color: RideUi.muted(context).withValues(alpha: 0.4))),
              ]),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(bottom: line ? 12 : 0),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label, style: RideUi.caption(context, size: 11.5).copyWith(fontWeight: FontWeight.w800)),
                  Text(text, style: RideUi.body(context, size: 13.5, weight: FontWeight.w600)),
                ]),
              ),
            ),
          ]),
        );
    final hasDrop = drop.isNotEmpty;
    return _card(
      key: const ValueKey('trip-details-route'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        row(const RouteDot(), 'Pickup'.tr, pickup, line: stops.isNotEmpty || hasDrop),
        for (final (i, s) in stops.indexed)
          row(Container(width: 10, height: 10, decoration: BoxDecoration(shape: BoxShape.circle,
              border: Border.all(color: RideUi.ink(context), width: 2))),
              'Stop {n}'.trf({'n': i + 1}), s, line: i < stops.length - 1 || hasDrop),
        if (hasDrop) row(const RouteSquare(), 'Drop'.tr, drop, line: false),
      ]),
    );
  }

  // Driver (photo, name, rating) and vehicle (type, model, plate).
  Widget _driver(Map<String, dynamic> r) {
    final dr = r['driver'] is Map ? Map<String, dynamic>.from(r['driver'] as Map) : null;
    final assigned = dr != null && const {'accepted', 'arrived', 'ongoing', 'completed'}.contains('${r['status']}');
    if (!assigned) {
      return _card(
        key: const ValueKey('trip-details-no-driver'),
        child: Row(children: [
          Icon(Icons.hourglass_top_rounded, size: 20, color: RideUi.muted(context)),
          const SizedBox(width: 10),
          Expanded(child: Text('A driver has not been assigned yet'.tr, style: RideUi.body(context, size: 13.5, weight: FontWeight.w700))),
        ]),
      );
    }
    final pic = (dr['profilePicUrl'] ?? '').toString();
    final photo = pic.isNotEmpty ? AppConfig.imageUrl(pic) : '';
    final d = DriverDetails.fromApi(dr, ride: r, photoUrl: photo);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _label('Driver & vehicle'.tr),
      DriverInfoCard(
        key: const ValueKey('trip-details-driver'),
        name: d.name,
        photoUrl: d.photoUrl,
        rating: d.rating > 0 ? d.rating : null,
        trips: d.trips,
        vehicleType: d.drivesYourCar ? '' : d.vehicleType,
        vehicleModel: d.drivesYourCar ? '' : d.modelLine,
        plate: d.drivesYourCar ? '' : d.plate,
        stats: d.drivesYourCar ? 'Drives your car'.tr : d.onGoraSince,
        onTap: widget.onDriverTap ?? () => showDriverDetails(context, d),
      ),
    ]);
  }

  // The fare, line by line, and what the rider will pay.
  Widget _fare(Map<String, dynamic> r) {
    final lines = liveFareLines(r);
    final settled = hasServerAmountDue(r);
    Widget row(String label, String value, {bool bold = false, Color? color, Key? key}) => Padding(
          key: key,
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: RideUi.body(context, size: 13.5, weight: bold ? FontWeight.w900 : FontWeight.w600).copyWith(color: color)),
            ),
            const SizedBox(width: 12),
            Text(value, style: RideUi.body(context, size: 13.5, weight: bold ? FontWeight.w900 : FontWeight.w700).copyWith(color: color)),
          ]),
        );
    final green = Theme.of(context).brightness == Brightness.dark ? Colors.green[300] : Colors.green[700];
    return _card(
      key: const ValueKey('trip-details-fare'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Fare Breakdown'.tr, style: RideUi.body(context, size: 15, weight: FontWeight.w800)),
        const SizedBox(height: 8),
        for (final l in lines) row(l.label, _money(l.amount), color: l.amount < 0 ? green : null),
        Divider(height: 18, color: RideUi.divider(context)),
        row(settled ? 'Amount due'.tr : 'Estimated fare'.tr, _money(liveFareTotal(r)),
            bold: true, color: RideUi.accent(context), key: const ValueKey('trip-details-total')),
        if (!settled) ...[
          const SizedBox(height: 4),
          Text('The final fare is confirmed when the trip ends.'.tr, style: RideUi.caption(context, size: 11.5)),
        ],
      ]),
    );
  }

  // How the ride will be paid, with "Change" while the server takes one; the
  // coupon under it.
  Widget _payment(Map<String, dynamic> r) {
    final mode = rideModeOf(r);
    final can = canChangeRidePayment(r);
    final why = can
        ? null
        : ridePrepaid(r)
            ? 'Paid when you booked — it cannot be changed'.tr
            : rideLive(r) ? null : 'Payment has been requested — it cannot be changed now'.tr;
    final warn = Theme.of(context).brightness == Brightness.dark ? Colors.orange[300]! : Colors.orange[800]!;
    final short = _short;
    final coupon = rideCouponDiscount(r);
    final code = (r['couponCode'] ?? '').toString().trim();
    final green = Theme.of(context).brightness == Brightness.dark ? Colors.green[300] : Colors.green[700];
    return _card(
      key: const ValueKey('trip-details-payment'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _label('Payment method'.tr),
        Row(children: [
          Icon(paymentModeIcon(mode), size: 22, color: RideUi.accent(context)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(paymentModeLabel(mode), key: const ValueKey('trip-details-mode'),
                maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.body(context, size: 15, weight: FontWeight.w800)),
          ),
          if (_changing)
            const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2))
          else if (can)
            TextButton(
              key: const ValueKey('trip-details-change-payment'),
              onPressed: () => _changePayment(r),
              child: Text('Change'.tr, style: TextStyle(fontWeight: FontWeight.w800, color: RideUi.accent(context))),
            ),
        ]),
        if (why != null) ...[
          const SizedBox(height: 4),
          Text(why, key: const ValueKey('trip-details-payment-fixed'), style: RideUi.caption(context, size: 12)),
        ],
        if (short != null) ...[
          const SizedBox(height: 8),
          Row(key: const ValueKey('trip-details-wallet-short'), children: [
            Icon(Icons.info_outline_rounded, size: 16, color: warn),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                short.walletBalance != null && short.amountDue != null
                    ? 'Wallet ₹{balance} · ₹{due} needed'.trf({
                        'balance': short.walletBalance!.round(),
                        'due': short.amountDue!.round(),
                      })
                    : short.message,
                maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: warn),
              ),
            ),
            TextButton(
              key: const ValueKey('trip-details-add-money'),
              onPressed: _changing ? null : _addMoney,
              child: Text('Add money'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
          ]),
        ],
        Divider(height: 20, color: RideUi.divider(context)),
        Row(key: const ValueKey('trip-details-coupon'), children: [
          Icon(Icons.local_offer_outlined, size: 18, color: coupon > 0 ? green : RideUi.muted(context)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              coupon > 0
                  ? (code.isNotEmpty
                      ? 'Coupon {code} applied: {amount} off'.trf({'code': code, 'amount': _money(coupon)})
                      : 'Coupon applied: {amount} off'.trf({'amount': _money(coupon)}))
                  : 'No coupon applied'.tr,
              style: RideUi.body(context, size: 13, weight: FontWeight.w700).copyWith(color: coupon > 0 ? green : null),
            ),
          ),
        ]),
      ]),
    );
  }

  // Support / Share ride / Cancel — the ride screen's own actions.
  Widget _actions(Map<String, dynamic> r) {
    Widget pill(Key key, IconData icon, String label, VoidCallback onTap, {Color? color}) => Material(
          key: key,
          color: RideUi.tile(context),
          borderRadius: BorderRadius.circular(22),
          child: InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(icon, size: 18, color: color ?? RideUi.ink(context)),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: RideUi.body(context, size: 13, weight: FontWeight.w800).copyWith(color: color)),
                  ),
                ]),
              ),
            ),
          ),
        );
    final red = Theme.of(context).brightness == Brightness.dark ? const Color(0xFFF87171) : const Color(0xFFD32F2F);
    return Wrap(spacing: 8, runSpacing: 8, children: [
      if (widget.onSupport != null)
        pill(const ValueKey('trip-details-support'), Icons.support_agent_rounded, 'Support'.tr, widget.onSupport!),
      if (widget.onShare != null)
        pill(const ValueKey('trip-details-share'), Icons.ios_share_rounded, 'Share ride'.tr, widget.onShare!),
      if (widget.onCancel != null && canCancelRide(r))
        pill(const ValueKey('trip-details-cancel'), Icons.close_rounded, 'Cancel Ride'.tr, () {
          // Back on the ride screen, which asks why and cancels.
          Navigator.maybePop(context);
          widget.onCancel!();
        }, color: red),
    ]);
  }
}
