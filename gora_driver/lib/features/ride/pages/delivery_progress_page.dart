import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:geolocator/geolocator.dart' show Position;
import 'package:image_picker/image_picker.dart';
import '../../../core/constants/app_colors.dart';
import '../../../config/app_config.dart';
import '../../../l10n/l10n.dart';
import '../../../models/models.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_guard.dart' show MockLocation;
import '../../../services/location_service.dart';
import '../logic/job_settlement.dart';
import '../logic/parcel_contacts.dart';
import '../logic/parcel_size.dart';
import '../logic/ride_actions.dart';
import 'collect_fare_page.dart';
import '../widgets/arrival_hint.dart';
import '../widgets/nav_map.dart';
import '../widgets/otp_dialog.dart';
import '../widgets/ride_shell.dart';
import '../widgets/ride_status_strip.dart';
import '../widgets/swipe_to_confirm.dart';
import '../../../widgets/captain_ui/captain_ui.dart';

// Delivery flow after the pickup-OTP start: collect from the sender, deliver to
// the receiver (drop OTP). Laid out in the shared RideShell.
class DeliveryProgressPage extends StatefulWidget {
  static const route = '/delivery-progress';
  final RideRequestModel ride;

  /// Opened straight after the pickup OTP: that code is the sender's handover,
  /// so the parcel is marked collected at once and navigation heads for the
  /// receiver. It used to wait on a separate "Swipe once parcel is collected",
  /// with the map still pointing at the sender the driver was standing beside
  /// — and the sender's app still saying "Collecting parcel". The swipe stays
  /// as the way to retry if marking it collected fails.
  final bool collectOnOpen;

  /// A proof photo already taken. Only tests set it: the camera cannot run in
  /// a widget test, and the hand-over after it is what they need to drive.
  @visibleForTesting
  final String? initialProofPhoto;

  /// Replaces the camera. Only tests set it.
  @visibleForTesting
  final Future<XFile?> Function()? pickPhoto;

  const DeliveryProgressPage({super.key, required this.ride, this.collectOnOpen = false, this.initialProofPhoto, this.pickPhoto});
  @override
  State<DeliveryProgressPage> createState() => _DeliveryProgressPageState();
}

class _DeliveryProgressPageState extends State<DeliveryProgressPage> {
  late bool _collected;
  /// Delivered or returned before this screen opened; only settlement is left.
  late bool _pricedEarlier;
  bool _busy = false;
  // Too many wrong drop OTPs: support has to unlock the code.
  late bool _dropOtpLocked = widget.ride.dropOtpLocked;
  String? _proofPhoto; // full url of captured proof
  String? _signatureUrl;
  final _picker = ImagePicker();
  StreamSubscription<Position>? _ping;
  final List<Offset?> _sigPoints = [];

  /// The last delivered/returned answer, kept so a cancelled collection or a
  /// failed settlement can be retried without pricing the job again.
  Map<String, dynamic>? _priced;
  bool _cashInHand = false;

  @override
  void initState() {
    super.initState();
    final p = widget.ride.progress;
    // A parcel already on its way used to reopen at "swipe once collected",
    // and swiping again re-anchored its distance to wherever the driver was.
    _pricedEarlier = p.deliveryPhase == 'delivered' || p.deliveryPhase == 'returned';
    // Delivered/returned implies it was collected. Reopened at 'delivered',
    // this was false, so the map pointed back at the sender and its geofence
    // raised "You have reached Pickup" / "collect the parcel" on the bill.
    _collected = p.parcelCollected || _pricedEarlier;
    _proofPhoto = widget.initialProofPhoto;
    if (_collected && !_pricedEarlier) _startPinging();
    if (widget.collectOnOpen && !_collected && !_pricedEarlier) {
      WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _markCollected(); });
    }
  }

  @override
  void dispose() { _ping?.cancel(); super.dispose(); }

  // Accumulate distance while delivering — from the same background location
  // stream a rental uses, so it keeps counting with the screen off or another
  // app (Maps) in front. It was a fresh GPS fix every 20 s from a timer that
  // stopped in the background. `at` is when the fix was taken.
  void _startPinging() {
    _ping ??= LocationService.liveLocation(
      background: true,
      distanceFilter: 25,
      notificationText: 'Parcel on its way — tracking distance'.tr,
    ).listen((pos) {
      DriverApiService.deliveryAction(widget.ride.id, {
        'action': 'ping', 'lat': pos.latitude, 'lng': pos.longitude,
        'at': pos.timestamp.millisecondsSinceEpoch,
        'mocked': MockLocation.flagOf(pos), // C7
      }).catchError((_) => <String, dynamic>{});
    }, onError: (_) {});
  }

  // Capture receiver signature via a simple draw pad, upload as PNG
  Future<void> _captureSignature() async {
    _sigPoints.clear();
    final key = GlobalKey();
    await showDialog(context: context, builder: (dctx) => StatefulBuilder(builder: (dctx, setS) => AlertDialog(
      title: Text('Receiver Signature'.tr),
      content: RepaintBoundary(key: key,
        child: Container(width: 300, height: 200, color: Colors.grey[100],
          child: GestureDetector(
            onPanUpdate: (d) {
              final box = key.currentContext!.findRenderObject() as RenderBox;
              setS(() => _sigPoints.add(box.globalToLocal(d.globalPosition)));
            },
            onPanEnd: (_) => setS(() => _sigPoints.add(null)),
            child: CustomPaint(painter: _SigPainter(_sigPoints), size: const Size(300, 200)),
          ))),
      actions: [
        TextButton(onPressed: () => setS(() => _sigPoints.clear()), child: Text('Clear'.tr)),
        ElevatedButton(onPressed: () async {
          final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 2);
          final bd = await image.toByteData(format: ui.ImageByteFormat.png);
          if (dctx.mounted) Navigator.pop(dctx);
          if (bd == null) return;
          setState(() => _busy = true);
          final url = await DriverApiService.uploadBytes(bd.buffer.asUint8List(), 'signature.png');
          if (!mounted) return;
          setState(() { _signatureUrl = url ?? _signatureUrl; _busy = false; });
          if (url == null) _uploadFailed();
        }, child: Text('Save'.tr)),
      ])));
  }

  // "You have reached the sender / receiver", until the driver acts on it.
  final _arrivalHint = ArrivalHint();

  Future<void> _markCollected() async {
    setState(() => _busy = true);
    final pos = await LocationService.getCurrentLocation();
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.deliveryAction(widget.ride.id, {
        'action': 'collected', 'lat': pos?.latitude, 'lng': pos?.longitude,
        'mocked': MockLocation.flagOf(pos),
      });
    } catch (_) {
      res = {'error': 'No connection'.tr};
    }
    if (!mounted) return;
    if (res['error'] != null) {
      // Used to move on regardless: the screen said "in transit" while the
      // server — and the sender's app — still said the parcel was uncollected.
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Could not mark collected: {error}'.trf({'error': res['code'] == null ? res['error'] : rideActionError(res)})),
        backgroundColor: AppColors.red));
      return;
    }
    _arrivalHint.dismiss();
    _startPinging();
    setState(() { _collected = true; _busy = false; });
  }

  Future<void> _markFailed() async {
    _arrivalHint.dismiss();
    // Sent in English (the server stores it); shown translated.
    final reasons = ['Receiver unavailable', 'Wrong address', 'Receiver refused', 'Could not contact'];
    final reason = await showDialog<String>(context: context, builder: (dctx) => SimpleDialog(
      title: Text('Return to Sender — reason'.tr),
      children: reasons.map((x) => SimpleDialogOption(onPressed: () => Navigator.pop(dctx, x), child: Text(x.tr))).toList()));
    if (reason == null || !mounted) return;
    // A failed delivery needs a photo (the door, the address board …): the
    // server refuses one without it (PHOTO_REQUIRED).
    final go = await showDialog<bool>(context: context, builder: (dctx) => AlertDialog(
      title: Text('Photo needed'.tr),
      content: Text('Take a photo at the drop point (door, building or address board) as proof.'.tr),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dctx, false), child: Text('Cancel'.tr)),
        ElevatedButton(onPressed: () => Navigator.pop(dctx, true), child: Text('Take photo'.tr)),
      ],
    ));
    if (go != true || !mounted) return;
    final photo = await _takePhoto();
    if (photo == null || !mounted) return;
    setState(() => _busy = true);
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.deliveryAction(widget.ride.id, {'action': 'failed', 'reason': reason, 'photoUrl': photo});
    } catch (_) {
      res = {'error': 'No connection'.tr};
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (res['error'] != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(rideActionError(res)), backgroundColor: AppColors.red));
      return;
    }
    _ping?.cancel();
    // The driver still drove the job, so the delivery fare is still due — but no
    // COD, because the receiver never took the parcel.
    setState(() => _priced = res);
    await _collectAndSettle();
  }

  /// Takes a photo and uploads it; the url, or null after telling the driver
  /// why. The upload used to have no timeout and no error path, so on a weak
  /// network its spinner turned for ever.
  Future<String?> _takePhoto() async {
    XFile? x;
    try {
      x = widget.pickPhoto != null
          ? await widget.pickPhoto!()
          : await _picker.pickImage(source: ImageSource.camera, imageQuality: 70,
              maxWidth: DriverApiService.maxImageSide, maxHeight: DriverApiService.maxImageSide);
    } catch (_) {
      x = null;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Could not open the camera'.tr), backgroundColor: AppColors.red));
      }
    }
    if (x == null || !mounted) return null;
    setState(() => _busy = true);
    final url = await DriverApiService.uploadFile(x);
    if (!mounted) return null;
    setState(() => _busy = false);
    if (url == null) _uploadFailed();
    return url;
  }

  void _uploadFailed() {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(DriverApiService.lastUploadError ?? 'Upload failed — try again'.tr),
      backgroundColor: AppColors.red));
  }

  /// Takes the money at the door, then settles the ride — the server priced the
  /// job and said what is owed; the app never works the figure out itself.
  Future<void> _collectAndSettle() async {
    final res = _priced;
    if (res == null) return;
    final amountDue = deliveryAmountDue(res);
    if (amountDue == null) {
      // The reply carried no amount: never a figure worked out here (nor 0,
      // which settled the parcel with nothing collected). The server's
      // bill decides — the same path as reopening a priced parcel.
      await _finishEarlier();
      return;
    }
    final due = amountDue.toDouble();
    final cod = (res['codDue'] as num?)?.toDouble() ?? 0;
    // Once confirmed, a retry after a failed settlement goes straight to
    // settling — the driver is not asked to collect the same cash twice.
    if (due > 0 && !_cashInHand) {
      final collected = await Navigator.push<bool>(
        context, MaterialPageRoute(builder: (_) => CollectFarePage(amount: due)));
      if (collected != true || !mounted) return;
      _cashInHand = true;
    }
    // The cash (fare + COD) was taken above from the server's delivery bill:
    // /complete's cashToCollect must not ask for the fare a second time.
    await _withBusy(() => collectAndSettle(context, ride: widget.ride, cashDue: 0, cashInHand: true,
      afterSettleNote: codRecordedNote(cod)));
  }

  Future<void> _withBusy(Future<void> Function() body) async {
    setState(() => _busy = true);
    await body();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _captureProof() async {
    final url = await _takePhoto();
    if (url != null && mounted) setState(() => _proofPhoto = url);
  }

  Future<void> _deliver() async {
    if (_proofPhoto == null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Capture proof-of-delivery photo first'.tr)));
      return;
    }
    _arrivalHint.dismiss();
    if (_dropOtpLocked) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(otpLockedMessage.tr), backgroundColor: AppColors.red, duration: const Duration(seconds: 6)));
      return;
    }
    // The parcel's own drop code (not the sender's ride PIN): the receiver's,
    // or — with no receiver booked — the one the sender was given to pass on.
    final otp = await OtpDialog.show(context,
        title: 'Enter Delivery OTP'.tr,
        label: parcelHasReceiver(widget.ride)
            ? 'Ask the receiver for their 4-digit OTP'.tr
            : 'Ask for the 4-digit delivery OTP — the sender has it'.tr,
        action: 'Deliver'.tr);
    if (otp == null || otp.isEmpty || !mounted) return;
    setState(() => _busy = true);
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.deliveryAction(widget.ride.id, {'action': 'deliver', 'dropOtp': otp, 'proofPhoto': _proofPhoto, 'signature': _signatureUrl});
    } catch (_) {
      res = {'error': 'No connection'.tr};
    }
    if (!mounted) return;
    if (res['error'] != null) {
      // The hand-over may have gone through even though this reply did not
      // (a dropped connection after the server saved it). Ask the server: if
      // the parcel is delivered, move on to the bill instead of leaving the
      // driver on "enter receiver OTP" until the app is restarted.
      final delivered = await _deliveredOnServer();
      // Fix 10: the screen can close while the server is asked.
      if (!mounted) return;
      if (delivered) {
        _ping?.cancel();
        setState(() { _busy = false; _pricedEarlier = true; });
        await _finishEarlier();
        return;
      }
      if (!mounted) return;
      setState(() { _busy = false; if (res['code'] == 'OTP_LOCKED') _dropOtpLocked = true; });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(rideActionError(res)),
          backgroundColor: AppColors.red, duration: const Duration(seconds: 6)));
      return;
    }
    setState(() => _busy = false);
    _ping?.cancel();
    // Straight to the finishing step with the server's own bill.
    setState(() => _priced = res);
    await _collectAndSettle();
  }

  Future<bool> _deliveredOnServer() async {
    try {
      final r = await DriverApiService.getRide(widget.ride.id);
      final ride = r['ride'] is Map ? r['ride'] as Map : r;
      return ride['deliveryPhase'] == 'delivered';
    } catch (_) {
      return false;
    }
  }

  Future<void> _finishEarlier() => _withBusy(() => finishPricedJob(context, widget.ride));

  @override
  Widget build(BuildContext context) {
    final r = widget.ride;
    final finishing = _pricedEarlier || _priced != null;
    // Only the account holder (the rider who booked) has an uploaded photo —
    // a typed-in sender name has no photo of its own. Used to only show it
    // when senderName was left blank, which it almost never is (the booking
    // form requires it), so the sender's photo was effectively always blank.
    final sender = parcelSenderContact(r);
    // New parcels have no receiver (the rider app stopped asking): the way to
    // the drop is then "Drop", and the one to call is the sender — never a
    // "Receiver" with no number.
    final hasReceiver = parcelHasReceiver(r);
    final dropContact = parcelDropContact(r);

    return RideShell(
      rideId: r.id,
      vehicleType: r.rideType,
      rideVehicleType: r.vehicleTypeName,
      // On the way to the receiver the map leads; at the sender, and when
      // finishing, the details do.
      driving: _collected && !finishing,
      // Sender until the parcel is collected, then receiver (or the drop).
      leg: _collected
          ? NavLeg(label: hasReceiver ? 'Receiver' : 'Drop', destLat: r.dropLat, destLng: r.dropLng, destAddress: r.dropAddress)
          : NavLeg(label: 'Pickup', destLat: r.pickupLat, destLng: r.pickupLng, destAddress: r.pickupAddress),
      // Sender → receiver: a stand-in only once the parcel is on its way.
      fallbackPolyline: _collected ? r.routePolyline : null,
      // Finishing: the parcel is handed over, there is nowhere left to go.
      hasDestination: !finishing,
      onArrived: () {
        if (!mounted || _pricedEarlier || _priced != null) return;
        // Straight after the OTP the driver is standing at the sender with the
        // parcel in hand: "collect the parcel" would only be noise.
        if (!_collected && widget.collectOnOpen) return;
        _arrivalHint.show(context, !_collected
            ? 'You have reached the sender — collect the parcel'.tr
            : hasReceiver
                ? 'You have reached the receiver — capture proof and enter the OTP'.tr
                : 'You have reached the drop — capture proof and enter the OTP'.tr);
      },
      phase: finishing
          ? 'PARCEL · FINISHING'.tr
          : !_collected
              ? 'PARCEL · TO SENDER'.tr
              : hasReceiver ? 'PARCEL · TO RECEIVER'.tr : 'PARCEL · TO DROP'.tr,
      // The COD reminder — the thing the driver must not forget at the door —
      // lives in the always-visible strip, not in anything that scrolls.
      status: RideStatusStrip(
        phase: finishing
            ? 'Finishing'.tr
            : !_collected
                ? 'To sender'.tr
                : hasReceiver ? 'To receiver'.tr : 'To drop'.tr,
        accruing: finishing ? null : r.codAmount,
        accruingLabel: 'COD to collect'.tr,
        metrics: [
          RideStatusMetric(Icons.inventory_2_outlined, r.itemType.isNotEmpty ? r.itemType : 'Parcel'.tr),
          if (r.isFragile) RideStatusMetric(Icons.warning_amber, 'Fragile'.tr, warn: true),
        ],
      ),
      // The person at the door is the one the driver needs to reach — at the
      // drop, the receiver, or the sender when there is none.
      contact: _collected ? dropContact : sender,
      chatWith: r.userName,
      details: [
        if (r.codAmount > 0 && !finishing) Container(margin: const EdgeInsets.only(bottom: 10), padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: AppColors.orange.withOpacity(0.1), borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.orange)),
          child: Row(children: [const Icon(Icons.payments, color: AppColors.orange), const SizedBox(width: 10),
            Expanded(child: Text('COLLECT ₹{n} CASH from receiver'.trf({'n': r.codAmount.toStringAsFixed(0)}), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.orange)))])),
        _card('Parcel'.tr, [
          _line(Icons.inventory_2, 'Item'.tr, r.itemType.isNotEmpty ? r.itemType : 'Parcel'.tr),
          // No weight is asked for any more (weightKg 0): then no Weight row
          // at all. Older parcels keep theirs, with the decimal they were
          // booked with — 0.5 kg used to round to "1 kg", 0.4 kg to "0 kg".
          if (r.weightKg > 0) _line(Icons.fitness_center, 'Weight'.tr,
              r.weightKg == r.weightKg.roundToDouble() ? '${r.weightKg.round()} kg' : '${r.weightKg.toStringAsFixed(1)} kg'),
          if (r.packageSize.trim().isNotEmpty) _line(Icons.straighten, 'Size'.tr, parcelSizeLabel(r.packageSize)),
          if (r.isFragile) _line(Icons.warning_amber, 'Care'.tr, 'FRAGILE — handle carefully'.tr),
        ]),
        // Sender's parcel photos
        if (r.parcelPhotos.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: SizedBox(height: 72,
          child: ListView(scrollDirection: Axis.horizontal, children: r.parcelPhotos.map((u) => Container(width: 72, height: 72, margin: const EdgeInsets.only(right: 8),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), image: DecorationImage(image: NetworkImage(AppConfig.imageUrl(u)), fit: BoxFit.cover)))).toList()))),
        const SizedBox(height: 10),
        // Phone numbers deliberately not printed here — the header's call
        // button (RideShell's `contact`) already reaches this same person by
        // number, without leaving the digits sitting in plain text where a
        // screenshot or a glance at the driver's phone could pick them up.
        _card('Sender'.tr, [
          _line(Icons.person_outline, 'Name'.tr, sender.name),
          _line(Icons.radio_button_checked, 'Pickup'.tr, r.pickupAddress),
        ]),
        const SizedBox(height: 10),
        if (hasReceiver)
          _card('Receiver'.tr, [
            _line(Icons.person, 'Name'.tr, r.receiverName.isNotEmpty ? r.receiverName : '—'),
            _line(Icons.location_on, 'Drop'.tr, r.dropAddress),
          ])
        else
          // No receiver booked: whoever is at the drop has the OTP from the
          // sender, and the sender is the one to call.
          _card('Drop'.tr, [
            _line(Icons.person, 'Contact'.tr, '{name} (sender)'.trf({'name': dropContact.name})),
            _line(Icons.location_on, 'Drop'.tr, r.dropAddress),
          ]),
        if (_proofPhoto != null) Padding(padding: const EdgeInsets.only(top: 10), child: ClipRRect(borderRadius: BorderRadius.circular(8),
          child: Image.network(_proofPhoto!, height: 120, width: double.infinity, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const SizedBox()))),
      ],
      actions: finishing
          ? [
              SwipeToConfirm(
                label: 'Swipe to finish the delivery'.tr,
                tone: SwipeTone.success,
                enabled: !_busy,
                onConfirm: _pricedEarlier && _priced == null ? _finishEarlier : _collectAndSettle,
              ),
            ]
          : !_collected
              ? [
                  // Swipe: unlike the final hand-over, collection has no OTP behind
                  // it, so one accidental tap would mark a parcel in transit that is not.
                  SwipeToConfirm(
                    label: 'Swipe once parcel is collected'.tr,
                    tone: SwipeTone.success,
                    enabled: !_busy,
                    onConfirm: _markCollected,
                  ),
                ]
              : [
                  Row(children: [
                    Expanded(child: _evidenceButton(
                      done: _proofPhoto != null,
                      icon: Icons.camera_alt,
                      label: _proofPhoto != null ? 'Photo taken'.tr : 'Proof photo'.tr,
                      onTap: _captureProof,
                    )),
                    const SizedBox(width: 8),
                    Expanded(child: _evidenceButton(
                      done: _signatureUrl != null,
                      icon: Icons.draw,
                      label: _signatureUrl != null ? 'Signed'.tr : 'Signature'.tr,
                      onTap: _captureSignature,
                    )),
                  ]),
                  const SizedBox(height: 8),
                  SizedBox(width: double.infinity, child: ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: AppColors.green, foregroundColor: Colors.white, minimumSize: const Size(double.infinity, 50)),
                    onPressed: _busy ? null : _deliver,
                    child: Text(_busy
                        ? 'Verifying…'.tr
                        : hasReceiver ? 'Delivered — enter receiver OTP'.tr : 'Delivered — enter delivery OTP'.tr,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)))),
                  TextButton.icon(onPressed: _busy ? null : _markFailed,
                    icon: const Icon(Icons.assignment_return, size: 16, color: AppColors.red),
                    label: Text(hasReceiver ? 'Receiver unavailable — return to sender'.tr : 'Cannot deliver — return to sender'.tr,
                        style: const TextStyle(color: AppColors.red, fontSize: 13))),
                ],
    );
  }

  Widget _evidenceButton({required bool done, required IconData icon, required String label, required VoidCallback onTap}) =>
      OutlinedButton.icon(
        onPressed: _busy ? null : onTap,
        icon: Icon(done ? Icons.check_circle : icon, size: 18, color: done ? AppColors.green : Cap.accent),
        label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, color: done ? AppColors.green : Cap.accent)),
        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          side: BorderSide(color: done ? AppColors.green : Cap.accent)),
      );

  Widget _card(String title, List<Widget> rows) => Container(
    width: double.infinity, padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(color: AppColors.cardBg, borderRadius: BorderRadius.circular(14)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Colors.teal)),
      const SizedBox(height: 8), ...rows,
    ]));

  Widget _line(IconData i, String l, String v) => Padding(padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(children: [Icon(i, size: 16, color: AppColors.textGrey), const SizedBox(width: 8),
      SizedBox(width: 60, child: Text(l, style: TextStyle(fontSize: 12, color: AppColors.textGrey))),
      Expanded(child: Text(v, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textDark), maxLines: 2, overflow: TextOverflow.ellipsis))]));
}

class _SigPainter extends CustomPainter {
  final List<Offset?> points;
  _SigPainter(this.points);
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = Colors.black..strokeWidth = 2.5..strokeCap = StrokeCap.round;
    for (int i = 0; i < points.length - 1; i++) {
      if (points[i] != null && points[i + 1] != null) canvas.drawLine(points[i]!, points[i + 1]!, p);
    }
  }
  @override bool shouldRepaint(_SigPainter old) => true;
}
