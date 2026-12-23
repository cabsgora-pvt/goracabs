import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../widgets/captain_ui/cap_tokens.dart';
import '../../../l10n/l10n.dart';
import '../../../models/models.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_ping.dart' show quietFix;
import '../../../utils/format_minutes.dart';
import '../bloc/ride_bloc.dart';
import '../../home/bloc/home_bloc.dart' show cancelLimitOfflineText;
import '../logic/job_settlement.dart';
import '../logic/pickup_face_check.dart';
import '../logic/ride_actions.dart';
import '../logic/trip_end_check.dart';
import '../widgets/nav_engine.dart';
import '../widgets/next_ride_offer.dart';
import '../widgets/arrival_hint.dart';
import '../widgets/nav_map.dart';
import '../widgets/otp_dialog.dart';
import '../widgets/ride_details_sheet.dart';
import '../widgets/ride_shell.dart';
import '../widgets/ride_status_strip.dart';
import '../widgets/swipe_to_confirm.dart';
import '../widgets/waiting_timer.dart';
import '../../../utils/call_util.dart';
import 'invoice_page.dart';
import 'collect_fare_page.dart';
import 'rental_progress_page.dart';
import 'hire_progress_page.dart';
import 'delivery_progress_page.dart';

class OnRidePage extends StatelessWidget {
  static const route = '/on-ride';
  const OnRidePage({super.key});

  @override
  Widget build(BuildContext context) {
    final args = ModalRoute.of(context)?.settings.arguments;
    // Every caller passes the ride. This used to fall back to a MOCK ride, so a
    // navigation mistake produced a working-looking screen whose Arrived and
    // Start buttons sent requests for a ride that does not exist.
    if (args is! RideRequestModel) return const _NoRide();
    // Keyed on the ride, so progress can never carry over from another one.
    return _OnRideView(key: ValueKey(args.id), ride: args);
  }
}

class _NoRide extends StatelessWidget {
  const _NoRide();
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: blueAppBar('Ride'.tr),
    body: EmptyState(message: 'No active ride'.tr, icon: Icons.directions_car_outlined),
  );
}

class _OnRideView extends StatefulWidget {
  final RideRequestModel ride;
  const _OnRideView({super.key, required this.ride});
  @override
  State<_OnRideView> createState() => _OnRideViewState();
}

class _OnRideViewState extends State<_OnRideView> {
  // Round-trip leg and multi-stop progress. These were STATIC notifiers, shared
  // by every ride for the life of the app and reset only by a completed End
  // swipe — so a ride cancelled mid-trip handed its "returning" leg or its stop
  // number to the next ride. They also started from scratch when a ride was
  // reopened. Now they belong to this ride and start where the server says.
  late String _leg;          // 'enroute' | 'at_destination' | 'returning'
  late bool _nightHaltConfirmed;
  late int _stopIndex;
  late bool _waitingAtStop;
  bool _stepBusy = false;

  // ── Outstation tolls ──
  // Each toll the driver pays, as the server holds it. The rider pays them back
  // at the end of the trip, outside the fare.
  late List<TollEntry> _tolls;
  bool _tollBusy = false;
  // Frozen once the trip is being ended: the list is what the rider settles.
  late bool _tollsLocked;
  bool _ending = false;
  // The toll road the driver has just reached, waiting on "add the toll".
  NavStep? _tollPrompt;
  // Where the driver was when it was reached — where the toll is paid.
  LatLng? _tollPromptAt;
  // The latest GPS fix, for the location of a toll added by hand. Not state:
  // it changes every second and nothing on screen shows it.
  LatLng? _lastFix;
  // The same fix for the arrived swipe, which opens only within 100 m of the
  // pickup. A notifier: on each fix only the swipe rebuilds, never the map.
  final ValueNotifier<LatLng?> _fix = ValueNotifier<LatLng?>(null);
  // The driver's cancel is on its way to the server.
  bool _cancelling = false;
  // An add that did not reach the server, kept so a retry reuses its reference
  // and cannot be counted twice.
  ({int amount, String ref, String source, LatLng? at, NavStep? step})? _unsent;
  // "You have reached the pickup / drop", until the driver acts on it.
  final _arrivalHint = ArrivalHint();
  // What this screen has already seen happen. The BLoC state moves on to
  // loading / failed while the trip is being ended, and deriving "started" from
  // it alone flipped a failed end back to "At pickup · Enter OTP" on a trip
  // the server had ongoing. Progress only moves forward.
  bool _arrivedHere = false;
  bool _startedHere = false;
  // The server refused "Arrived" (too far from the pin, no location): the
  // OTP is then offered under the swipe even while the swipe is on.
  bool _arriveRefused = false;
  // Too many wrong pickup OTPs (server otpLocked / 423 OTP_LOCKED).
  late bool _otpLocked = widget.ride.otpLocked;

  // ── Face check at the pickup (C1) ──
  // Taken once the driver is at the pickup, before the OTP: the start stays
  // off until it has matched (or the server says this ride needs none). It
  // used to run every 45 s DURING the trip, went unanswered while driving
  // and cancelled rides on the road.
  bool _faceVerified = false;
  bool _faceChecking = false;
  // The ride went to another captain (face did not match): leaving.
  bool _leaving = false;

  // The ride as this screen knows it: the payment mode follows the server
  // (the rider can switch cash / online while the ride is open).
  late RideRequestModel _ride = widget.ride;
  RideRequestModel get r => _ride;
  RideBloc? _bloc;

  /// The ride as the server has it now (RideShell checks every 5 s). A new
  /// payment mode changes the end swipe, and what is collected, at once.
  void _onRideDoc(Map<String, dynamic> doc) {
    final mode = changedPaymentMode(doc, r.paymentMode);
    if (!mounted || mode == null) return;
    setState(() => _ride = r.withPaymentMode(mode));
    _bloc?.currentRide = _ride;
    showPaymentModeChanged(context, mode);
  }
  bool get _isRound => r.service == 'outstation' && r.tripType == 'round_trip';
  // Tolls are entered by hand on an outstation trip — unless the admin's toll
  // per km is already in its price (the server refuses a second toll then).
  bool get _tracksTolls => r.service == 'outstation' && r.autoToll <= 0;
  num get _tollTotal => TollEntry.total(_tolls);
  bool get _tollsEditable => _tracksTolls && !_tollsLocked && !_ending;

  @override
  void initState() {
    super.initState();
    final p = r.progress;
    _leg = p.outstationPhase.isEmpty ? 'enroute' : p.outstationPhase;
    _nightHaltConfirmed = p.nightHaltConfirmed;
    _stopIndex = p.currentStopIndex.clamp(0, r.stops.length);
    _waitingAtStop = p.waitingAtStop;
    _tolls = List.of(p.tolls);
    // Reopened after payment was requested: the server has frozen the list.
    _tollsLocked = p.awaitingPayment;
    // Reopened already at the pickup (Arrived swiped before): that arrival
    // has been and gone — the map must not announce it again.
    if (r.status == 'arrived') {
      _pickupArrivalSeen();
      // Reopened at the pickup: the face check (C1) before the OTP.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_ensureFaceVerified());
      });
    }
    // Already started: the check was done at the pickup.
    if (r.status == 'ongoing') _faceVerified = true;
  }

  /// The pickup arrival counts as announced for this ride (see ArrivalNotices).
  void _pickupArrivalSeen() => ArrivalNotices.claim(ArrivalNotices.keyOf(r.id, _currentLeg(false).key));

  /// C1: the face check at the pickup. True once it has matched (or the
  /// ride needs none); otherwise says why and gives false. A mismatch gives
  /// the ride to another captain: the screen closes.
  Future<bool> _ensureFaceVerified() async {
    if (_faceVerified) return true;
    if (_faceChecking || _leaving || !mounted) return false;
    setState(() => _faceChecking = true);
    final out = await PickupFaceCheck.run(context, r.id);
    if (!mounted) return false;
    setState(() {
      _faceChecking = false;
      if (out == PickupFace.verified) _faceVerified = true;
    });
    switch (out) {
      case PickupFace.verified:
        return true;
      case PickupFace.reassigned:
        _leaving = true;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          key: const ValueKey('pickup-face-reassigned'),
          content: Text(pickupFaceReassignedText.tr),
          backgroundColor: AppColors.red,
          duration: const Duration(seconds: 8),
        ));
        Navigator.popUntil(context, (route) => route.isFirst);
        return false;
      case PickupFace.late:
      case PickupFace.failed:
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          key: const ValueKey('pickup-face-retry'),
          content: Text((out == PickupFace.late ? pickupFaceLateText : pickupFaceFailedText).tr),
          duration: const Duration(seconds: 6),
        ));
        return false;
    }
  }

  // Bug 6: while the ride is being ended (from the end swipe until the cash
  // screen or the invoice opens) Back does nothing. It used to close this
  // screen with /complete on its way, and the cash screen after it — the
  // server's figure, a round trip's extra km included — never opened.
  @override
  Widget build(BuildContext context) => PopScope(canPop: !_ending, child: _screen(context));

  Widget _screen(BuildContext context) {
    return BlocProvider(
      create: (_) => _bloc = (RideBloc()..currentRide = r),
      child: BlocListener<RideBloc, RideState>(
        listener: (context, state) {
          if (state is ArrivedAtPickupState) {
            _arrivedHere = true;
            // Swiped before the map's 60 m geofence noticed: it need not
            // announce the pickup afterwards.
            _pickupArrivalSeen();
            // At the pickup: the face check (C1) before the OTP.
            unawaited(_ensureFaceVerified());
          }
          if (state is FaceCheckRequiredState) {
            // The server wants the pickup face check before the start: take
            // it, then send the OTP the driver already entered.
            final bloc = context.read<RideBloc>();
            _faceVerified = false;
            unawaited(_ensureFaceVerified().then((ok) {
              if (ok && mounted && !bloc.isClosed) bloc.add(StartRideEvent(state.otp));
            }));
            return;
          }
          if (state is StartRefusedState) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              key: const ValueKey('start-refused'),
              content: Text(state.message),
              backgroundColor: AppColors.red,
              duration: const Duration(seconds: 6),
            ));
            return;
          }
          if (state is RideStartedState) { _arrivedHere = true; _startedHere = true; }
          // Rental, hire and parcel continue on their own screens once started.
          if (state is RideStartedState && r.service == 'rental') {
            Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => RentalProgressPage(ride: r)));
            return;
          }
          if (state is RideStartedState && r.service == 'hire_driver') {
            Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => HireProgressPage(ride: r)));
            return;
          }
          if (state is RideStartedState && r.service == 'delivery') {
            // The pickup OTP is the sender's handover code: the parcel is in
            // hand, so the page marks it collected and heads for the receiver.
            Navigator.pushReplacement(context, MaterialPageRoute(
                builder: (_) => DeliveryProgressPage(ride: r, collectOnOpen: true)));
            return;
          }
          // Done what the nudge asked (or skipped it with the OTP): it has
          // nothing more to say.
          if (state is ArrivedAtPickupState || state is RideStartedState) _arrivalHint.dismiss();
          if (state is RideCancelledState) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(state.message.tr), backgroundColor: AppColors.red, duration: const Duration(seconds: 6)));
            Navigator.popUntil(context, (route) => route.isFirst);
            return;
          }
          if (state is ArriveFailedState) {
            // Refused as too far from the booked pin: the rider may well be
            // standing at the car anyway. Their OTP starts the ride from here
            // (the server takes it from 'accepted'), so offer that at once.
            final bloc = context.read<RideBloc>();
            _arriveRefused = true;
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              key: const ValueKey('arrive-refused'),
              content: Text(state.message),
              backgroundColor: AppColors.red,
              duration: const Duration(seconds: 6),
              persist: false,
              action: state.tooFar
                  ? SnackBarAction(
                      label: (_isParcel ? 'Enter PIN' : 'Start with OTP').tr,
                      textColor: Colors.white,
                      onPressed: () { if (context.mounted) _showOtpDialog(context, bloc); },
                    )
                  : null,
            ));
            return;
          }
          if (state is RideEndedState) {
            Navigator.pushReplacementNamed(
              context, InvoicePage.route,
              arguments: RideCompletionArgs(
                state.ride,
                driverEarning: state.driverEarning,
                adminProfit: state.adminProfit,
                tollCollected: _tollTotal,
                fare: state.fare,
                paymentMode: state.paymentMode,
              ),
            );
          }
          if (state is EndFailedState) {
            // Still on the ride: let the driver swipe End again.
            setState(() => _ending = false);
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('Could not finish the ride: {error} Swipe again to retry.'.trf({'error': state.message})),
              backgroundColor: AppColors.red,
              duration: const Duration(seconds: 6),
            ));
          }
          if (state is OtpErrorState) {
            if (state.locked) _otpLocked = true;
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(state.message),
              backgroundColor: state.locked ? AppColors.red : null,
              duration: const Duration(seconds: 6),
            ));
          }
        },
        child: BlocBuilder<RideBloc, RideState>(
          builder: (context, state) {
            final bloc = context.read<RideBloc>();
            // A resumed screen starts its BLoC at RideInitial, so deriving these from
            // BLoC state alone put an already-arrived — or even already-started —
            // ride back at "arrive". The server status can only move forward, so
            // OR-ing it in is safe: it can make these true, never false.
            final serverArrived = r.status == 'arrived' || r.status == 'ongoing';
            // A wrong OTP is not an arrival: the OTP can now be entered before
            // arriving ("Start with OTP"), and a wrong one there must leave the
            // driver on the way, not at a pickup the server never recorded.
            // After a real arrival _arrivedHere already holds it.
            final arrived = serverArrived || _arrivedHere || state is ArrivedAtPickupState || state is RideStartedState || state is RideEndedState;
            final started = r.status == 'ongoing' || _startedHere || state is RideStartedState;
            final leg = _currentLeg(started);

            return RideShell(
              rideId: r.id,
              // Batch D11: the next taxi request near the drop (back-to-back).
              banner: r.service == 'taxi' && r.tripType != 'round_trip'
                  ? NextRideOffer(rideId: r.id, active: started)
                  : null,
              vehicleType: r.rideType,
              rideVehicleType: r.vehicleTypeName,
              driving: started,
              leg: leg,
              // The booked route runs pickup → drop. As a stand-in for the leg
              // to the pickup it put "223 km" and a % covered on the way to the
              // rider whenever the first directions call was slow or failed.
              fallbackPolyline: leg.label == 'Drop' ? r.routePolyline : null,
              // Geofence hit — prompt the action rather than performing it, so
              // the driver stays in control of ride state.
              onArrived: () {
                if (!context.mounted) return;
                // Already marked arrived (the screen reopened at the pickup):
                // there is no Arrived swipe left to ask for.
                if (arrived && !started) return;
                _arrivalHint.show(context, started
                    ? 'You have reached the drop — end the ride when the rider is out'.tr
                    : 'You have reached the pickup — swipe Arrived'.tr);
              },
              // Asks as each toll road is reached on an outstation trip.
              onTollRoad: _tracksTolls && started ? _onTollRoad : null,
              onPosition: (p) { _lastFix = p; _fix.value = p; },
              phase: _phaseChip(started: started, arrived: arrived),
              status: RideStatusStrip(
                phase: started ? 'On ride'.tr : (arrived ? 'At pickup'.tr : 'To pickup'.tr),
                metrics: [
                  // Before the start this sat beside "To pickup" and read as the
                  // way to the rider; it is the length of the booked ride.
                  RideStatusMetric(Icons.route, (started ? '{n} km' : '{n} km ride')
                      .trf({'n': r.distanceKm.toStringAsFixed(1)})),
                  if (r.durationMin > 0) RideStatusMetric(Icons.schedule, formatMinutes(r.durationMin)),
                  // Once there is a toll pill, the fare gives way to it: the
                  // fare is on the rider card just below, and with both the
                  // time was cut to a bare "310" on a common phone.
                  if (_tollTotal <= 0) RideStatusMetric(Icons.payments_outlined, r.fare),
                ],
                // Tolls are owed on top of the fare, so they take the pill that
                // never scrolls away — as a fourth metric they sat past the
                // edge of a common phone.
                accruing: _tollTotal,
                accruingLabel: 'toll'.tr,
              ),
              contact: RideContact.forRide(r, role: _isParcel ? 'Sender' : 'Rider'),
              chatWith: r.userName,
              contactTrailing: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(color: AppColors.cardBg, borderRadius: BorderRadius.circular(8)),
                child: Text(r.fare, style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.primaryInk, fontSize: 14)),
              ),
              details: _details(started),
              actions: _actions(context, state, bloc, arrived: arrived, started: started),
              // Everything about the ride in one sheet, before and after the
              // start — the bar keeps its shape ("Go to Drop" for "Go to
              // Pickup"). The driver's own cancel, with a reason, only until
              // the ride starts.
              onRideDetails: () => RideDetailsSheet.show(context, r,
                  onCancel: started || _cancelling ? null : () => _cancelRide(context)),
              onCancelRide: started || _cancelling ? null : () => _cancelRide(context),
              onRideUpdate: _onRideDoc,
            );
          },
        ),
      ),
    );
  }

  /// Heading to the rider until the trip starts, then to the next stop, then to
  /// the drop — and on a round trip, back to the start once returning.
  NavLeg _currentLeg(bool started) {
    if (!started) {
      return NavLeg(label: 'Pickup', destLat: r.pickupLat, destLng: r.pickupLng, destAddress: r.pickupAddress);
    }
    if (r.stops.isNotEmpty && _stopIndex < r.stops.length) {
      final s = r.stops[_stopIndex];
      return NavLeg(
        label: 'Stop ${_stopIndex + 1}',
        destLat: (s['lat'] as num?)?.toDouble(),
        destLng: (s['lng'] as num?)?.toDouble(),
        destAddress: (s['address'] ?? '').toString(),
      );
    }
    if (_isRound && _leg == 'returning') {
      // Navigation kept pointing at the destination for the whole drive home.
      return NavLeg(label: 'Start point', destLat: r.pickupLat, destLng: r.pickupLng, destAddress: r.pickupAddress);
    }
    return NavLeg(label: 'Drop', destLat: r.dropLat, destLng: r.dropLng, destAddress: r.dropAddress);
  }

  String _phaseChip({required bool started, required bool arrived}) {
    if (!started) return arrived ? 'AT PICKUP'.tr : 'TO PICKUP'.tr;
    if (_isRound && _leg == 'at_destination') return 'AT DESTINATION'.tr;
    if (_isRound && _leg == 'returning') return 'RETURN RIDE'.tr;
    if (r.stops.isNotEmpty && _stopIndex < r.stops.length) {
      return (_waitingAtStop ? 'WAITING AT STOP {n}' : 'TO STOP {n}').trf({'n': _stopIndex + 1});
    }
    return 'ON RIDE'.tr;
  }

  // The rider block: how they pay, who it is for, stops, passengers and what
  // they asked for. Before the start it leads the details, under the name,
  // call and chat; under way the ride's own controls (stop, tolls) come first.
  Widget _riderFacts({required bool top}) => Padding(
    key: const Key('rider-block-facts'),
    padding: EdgeInsets.only(bottom: top ? 12 : 0, top: top ? 0 : 12),
    child: RiderFactsWrap(riderBlockFacts(r)),
  );

  List<Widget> _details(bool started) => [
    if (!started) _riderFacts(top: true),
    if (started && r.stops.isNotEmpty && _stopIndex < r.stops.length) _stopInfo(),
    if (r.service == 'outstation' && (r.cityFrom.isNotEmpty || r.cityTo.isNotEmpty))
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(children: [
          Icon(Icons.map_outlined, size: 18, color: AppColors.primaryInk),
          const SizedBox(width: 8),
          Expanded(child: Text('${r.cityFrom} ${_isRound ? '⇄' : '→'} ${r.cityTo}',
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.textDark))),
          Text(_isRound ? 'TWO-WAY'.tr : 'ONE WAY'.tr,
            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900, color: AppColors.primaryInk)),
        ]),
      ),
    if (_tracksTolls && started) _tollPanel(),
    if (r.service == 'outstation' && r.autoToll > 0 && started)
      Container(
        key: const ValueKey('toll_included_note'),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: AppColors.cardBg, borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          Icon(Icons.toll, size: 18, color: AppColors.primaryInk),
          const SizedBox(width: 8),
          Expanded(child: Text('Tolls are included in this fare (₹{n}) — all yours, no need to add them.'.trf({'n': r.autoToll.round()}),
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.textDark))),
        ]),
      ),
    if (r.parkingCharge > 0)
      Container(
        key: const ValueKey('parking_included_note'),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: AppColors.cardBg, borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          Icon(Icons.local_parking_rounded, size: 18, color: AppColors.primaryInk),
          const SizedBox(width: 8),
          Expanded(child: Text(
            (r.parkingPlaces.isEmpty
                    ? 'Parking ₹{n} is included in this fare — all yours, no commission.'
                    : 'Parking ₹{n} ({place}) is included in this fare — all yours, no commission.')
                .trf({'n': r.parkingCharge.round(), 'place': r.parkingPlaces.join(', ')}),
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.textDark))),
        ]),
      ),
    _locationRow(Icons.radio_button_checked, AppColors.green, started ? 'From'.tr : 'Pickup'.tr, r.pickupAddress),
    for (final (i, s) in r.stops.indexed)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: _locationRow(
          i < _stopIndex ? Icons.check_circle : Icons.trip_origin,
          i < _stopIndex ? AppColors.green : AppColors.orange,
          (i < _stopIndex ? 'Stop {n} · done' : 'Stop {n}').trf({'n': i + 1}),
          (s['address'] ?? '').toString(),
        ),
      ),
    const SizedBox(height: 8),
    if (r.dropAddress.trim().isNotEmpty)
      _locationRow(Icons.location_on, AppColors.red, 'Drop'.tr, r.dropAddress),
    if (started) _riderFacts(top: false),
  ];

  List<Widget> _actions(BuildContext context, RideState state, RideBloc bloc,
      {required bool arrived, required bool started}) {
    if (state is RideLoading) return const [AppLoader()];
    return [
      // Swipe, not tap: a misfired "arrived" tells the rider their driver is
      // outside when they are not, and starts the wait. Labels carry no emoji —
      // TalkBack reads them aloud by name.
      // Only within 100 m of the pickup (the server refuses it farther away,
      // or with no location): until then the swipe is greyed out and says how
      // far there is still to go.
      if (!arrived)
        ValueListenableBuilder<LatLng?>(
          valueListenable: _fix,
          builder: (context, fix, _) {
            final m = metresToPickup(r, fix);
            final ok = arriveAllowed(r, fix);
            return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SwipeToConfirm(
                key: const Key('arrive-swipe'),
                label: 'Swipe when you have arrived'.tr,
                enabled: ok,
                onConfirm: () async => bloc.add(ArrivedEvent(at: fix)),
              ),
              if (!ok)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(Icons.near_me_outlined, size: 15, color: AppColors.textGrey),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(arriveGateHint(m),
                          key: const Key('arrive-gate-hint'),
                          textAlign: TextAlign.center,
                          maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.textGrey)),
                    ),
                  ]),
                ),
              // The rider walked up to the car away from the booked pin, so
              // Arrived cannot be marked (over 100 m, or no location) or was
              // refused: the ride can still start with the rider's OTP — the
              // server takes it straight from 'accepted'. Only on the
              // driver's tap, and only with the code the rider reads out.
              // Near the pin, with the swipe on, the one action is the swipe.
              if (!ok || _arriveRefused) _startWithOtpLink(context, bloc),
            ]);
          },
        ),
      if (arrived && !started) ...[
        // Keyed on the ride so it keeps counting through state changes while
        // waiting (arrived -> wrong OTP -> retry) instead of restarting at zero.
        Padding(
          key: ValueKey('wait-${r.id}'),
          padding: const EdgeInsets.only(bottom: 10),
          child: WaitingTimer(
            // Fresh arrival: 0. Resumed mid-wait: the server's count.
            seedSeconds: state is ArrivedAtPickupState ? state.waitingSec : (r.waitingSec ?? 0),
            onCallRider: () => dialPhone(r.callPhone, context: context),
            // A parcel is collected from its sender, who has the pickup PIN.
            who: _isParcel ? 'sender' : 'rider',
          ),
        ),
        // C1: the face check first; the OTP stays off until it has matched.
        if (!_faceVerified) ...[
          _pickupFaceCard(),
          const SizedBox(height: 10),
        ],
        PrimaryButton(key: const Key('start-otp-button'),
            label: _isParcel ? 'Enter pickup PIN'.tr : 'Enter OTP to start ride'.tr,
            onTap: _faceVerified ? () => _showOtpDialog(context, bloc) : null),
      ],
      if (started && r.stops.isNotEmpty && _stopIndex < r.stops.length) ...[
        _stopControl(),
        const SizedBox(height: 10),
      ],
      if (started && _tollPrompt != null && _tollsEditable) ...[
        _tollPromptCard(),
        const SizedBox(height: 10),
      ],
      if (started) ..._tripEnd(context, bloc),
    ];
  }

  /// C1: "Verify your face to start this ride", with the button that takes
  /// the check (while one is running, a spinner).
  Widget _pickupFaceCard() => Container(
        key: const Key('pickup-face-card'),
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        decoration: BoxDecoration(
          color: Cap.accent.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(Cap.radius),
          border: Border.all(color: Cap.accent.withValues(alpha: 0.35)),
        ),
        child: Row(children: [
          Icon(Icons.face_retouching_natural_rounded, color: Cap.accent, size: 26),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(pickupFaceNeededText.tr,
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: AppColors.textDark)),
              const SizedBox(height: 2),
              Text(pickupFaceNeededDetail.tr,
                  style: TextStyle(fontSize: 11.5, height: 1.3, color: AppColors.textGrey)),
            ]),
          ),
          const SizedBox(width: 6),
          _faceChecking
              ? const Padding(
                  padding: EdgeInsets.all(10),
                  child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4)),
                )
              : TextButton(
                  key: const Key('pickup-face-verify'),
                  onPressed: () => unawaited(_ensureFaceVerified()),
                  child: Text('Verify face'.tr, style: TextStyle(fontWeight: FontWeight.w800, color: Cap.accent)),
                ),
        ]),
      );

  /// "Rider is with you? Start with OTP" — under the arrive swipe, before
  /// arriving. Opens the same OTP entry as at the pickup.
  Widget _startWithOtpLink(BuildContext context, RideBloc bloc) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Center(
      child: TextButton.icon(
        key: const Key('start-with-otp'),
        onPressed: () => _showOtpDialog(context, bloc),
        icon: Icon(Icons.pin_outlined, size: 18, color: Cap.accent),
        label: Text(
          (_isParcel ? 'Sender is with you? Enter pickup PIN' : 'Rider is with you? Start with OTP').tr,
          textAlign: TextAlign.center,
          maxLines: 2, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Cap.accent),
        ),
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 40),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
    ),
  );

  /// Which stop is next, and whether the rider is there now. Sits with the
  /// details; only its control is pinned with the actions.
  Widget _stopInfo() {
    final stopName = (r.stops[_stopIndex]['address'] ?? 'Stop {n}'.trf({'n': _stopIndex + 1})).toString();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: AppColors.orange.withOpacity(0.08), borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.orange.withOpacity(0.4))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Stop {i} of {n}'.trf({'i': _stopIndex + 1, 'n': r.stops.length}), style: const TextStyle(fontWeight: FontWeight.w800, color: AppColors.orange, fontSize: 12)),
        Text(stopName, maxLines: 2, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textDark)),
        if (_waitingAtStop)
          Padding(padding: const EdgeInsets.only(top: 4),
            child: Text('Waiting while the rider is at the stop'.tr, style: TextStyle(fontSize: 12, color: AppColors.textGrey))),
      ]),
    );
  }

  Widget _stopControl() => !_waitingAtStop
      // Reaching a stop starts the rider's billable waiting time.
      ? SwipeToConfirm(
          label: 'Swipe at stop {n}'.trf({'n': _stopIndex + 1}),
          enabled: !_stepBusy,
          onConfirm: () => _stopAction('reached'),
        )
      : PrimaryButton(
          label: _stopIndex + 1 < r.stops.length
              ? 'Continue to stop {n}'.trf({'n': _stopIndex + 2})
              : 'Continue to drop'.tr,
          loading: _stepBusy,
          onTap: () => _stopAction('resume'),
        );

  /// Advances a multi-stop ride. The screen used to move on whether or not the
  /// server accepted it, so its stop number and the server's billing of waiting
  /// time could drift apart. It now takes the server's answer.
  Future<void> _stopAction(String action) async {
    setState(() => _stepBusy = true);
    Map<String, dynamic> res;
    try {
      // "Reached" says where the phone is, like "arrived": the server checks
      // the driver is at the stop (TOO_FAR_FROM_STOP otherwise) before it
      // bills the rider for waiting there.
      res = action == 'reached'
          ? await reachStop(r.id, _stopIndex, at: _lastFix ?? await _quickFix())
          : await DriverApiService.stopAction(r.id, {'action': action, 'index': _stopIndex});
    } catch (_) {
      res = {'error': 'No connection'.tr};
    }
    if (!mounted) return;
    setState(() {
      _stepBusy = false;
      if (res['error'] == null) {
        _stopIndex = ((res['currentStopIndex'] as num?)?.toInt() ?? (action == 'resume' ? _stopIndex + 1 : _stopIndex))
            .clamp(0, r.stops.length);
        _waitingAtStop = res['isWaitingAtStop'] == true;
      }
    });
    if (res['error'] != null) _fail('Could not update the stop'.tr, rideActionError(res));
    final note = action == 'reached' && res['error'] == null ? stopWaitingNote(res) : null;
    if (note != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const ValueKey('stop-waiting-not-billed'),
        content: Text(note),
        duration: const Duration(seconds: 6),
      ));
    }
  }

  // an3-1223 item 3: a timeout / dropped connection throws from
  // updatePhase. It used to leave _stepBusy set, so the round trip's swipes
  // (reached the destination, starting back) and the night halt button
  // stayed disabled for the rest of the trip. Handled like _stopAction.
  Future<void> _setLeg(String leg) async {
    setState(() => _stepBusy = true);
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.updatePhase(r.id, {'phase': leg});
    } catch (_) {
      res = {'error': 'No connection'.tr};
    } finally {
      if (mounted) setState(() => _stepBusy = false);
    }
    if (!mounted) return;
    if (res['error'] == null) setState(() => _leg = leg);
    if (res['error'] != null) _fail('Could not update the ride'.tr, rideActionError(res));
  }

  Future<void> _confirmNightHalt() async {
    setState(() => _stepBusy = true);
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.updatePhase(r.id, {'confirmNightHalt': true});
    } catch (_) {
      res = {'error': 'No connection'.tr};
    } finally {
      if (mounted) setState(() => _stepBusy = false);
    }
    if (!mounted) return;
    if (res['error'] == null) setState(() => _nightHaltConfirmed = true);
    if (res['error'] != null) {
      _fail('Could not confirm the night halt'.tr, rideActionError(res));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Night halt confirmed'.tr), backgroundColor: AppColors.green));
    }
  }

  // ── Tolls ──────────────────────────────────────────────────────────────────

  void _onTollRoad(NavStep step) {
    if (!mounted || !_tollsEditable) return;
    setState(() { _tollPrompt = step; _tollPromptAt = _lastFix ?? step.start; });
  }

  /// Every toll entered this ride, and the way to add or remove one.
  Widget _tollPanel() => Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.fromLTRB(12, 10, 4, 6),
    decoration: BoxDecoration(color: AppColors.cardBg, borderRadius: BorderRadius.circular(12)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Row(children: [
          Icon(Icons.toll, size: 18, color: AppColors.primaryInk),
          const SizedBox(width: 8),
          Expanded(child: Text('Tolls'.tr, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.textDark))),
          Text('₹${_tollTotal.round()}', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: AppColors.textDark)),
        ]),
      ),
      if (_tolls.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4, right: 8),
          child: Text('Add each toll you pay. The rider pays them back at the end of the ride.'.tr,
            style: TextStyle(fontSize: 12, color: AppColors.textGrey)),
        ),
      for (final (i, t) in _tolls.indexed)
        Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${'Toll {n}'.trf({'n': i + 1})}${t.at != null ? ' · ${_clock(t.at!)}' : ''}',
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: AppColors.textDark)),
            if (t.place.isNotEmpty)
              Text(t.place, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: AppColors.textGrey)),
            if (t.reported)
              Text('Reported by the rider — support will review it'.tr,
                style: const TextStyle(fontSize: 11.5, color: AppColors.red, fontWeight: FontWeight.w700)),
          ])),
          Text('₹${t.amount.round()}', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.textDark)),
          if (_tollsEditable)
            IconButton(
              tooltip: 'Remove toll {n}'.trf({'n': i + 1}),
              visualDensity: VisualDensity.compact,
              onPressed: _tollBusy ? null : () => _removeToll(t, i + 1),
              icon: Icon(Icons.close, size: 18, color: AppColors.textGrey),
            )
          else
            const SizedBox(width: 8, height: 36),
        ]),
      if (_tollsEditable)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _tollBusy ? null : () => _addToll(),
            icon: const Icon(Icons.add, size: 18),
            label: Text('Add toll'.tr),
          ),
        ),
    ]),
  );

  /// Pinned with the actions, so it is seen without scrolling. The question on
  /// one line and the answers under it: side by side, the question broke into
  /// three short lines on a common phone.
  Widget _tollPromptCard() => Container(
    padding: const EdgeInsets.fromLTRB(12, 10, 8, 4),
    decoration: BoxDecoration(
      color: AppColors.orange.withOpacity(0.10),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: AppColors.orange.withOpacity(0.45)),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        const Icon(Icons.toll, color: AppColors.orange),
        const SizedBox(width: 10),
        Expanded(child: Text('Toll road. Paying a toll here? Add it.'.tr,
          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: AppColors.textDark))),
      ]),
      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        TextButton(
          onPressed: () => setState(() => _tollPrompt = null),
          child: Text('No toll'.tr),
        ),
        const SizedBox(width: 6),
        ElevatedButton(
          onPressed: _tollBusy ? null : () => _addToll(fromPrompt: _tollPrompt),
          // Sized for the card, not the theme's full-width 56pt primary button.
          style: ElevatedButton.styleFrom(backgroundColor: AppColors.orange, foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10), minimumSize: const Size(0, 40)),
          child: Text('Add toll'.tr),
        ),
      ]),
    ]),
  );

  static String _clock(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _addToll({NavStep? fromPrompt}) async {
    final amount = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => const _TollAmountSheet(),
    );
    if (amount == null || !mounted) return;
    await _sendToll((
      amount: amount,
      ref: '${r.id}-${DateTime.now().microsecondsSinceEpoch}',
      source: fromPrompt != null ? 'prompt' : 'manual',
      // Where it was paid: where the toll road was reached, or — added by
      // hand — where the driver is now. The server turns it into an address.
      at: fromPrompt != null ? _tollPromptAt : _lastFix,
      step: fromPrompt,
    ));
  }

  Future<void> _sendToll(({int amount, String ref, String source, LatLng? at, NavStep? step}) toll) async {
    setState(() => _tollBusy = true);
    Map<String, dynamic> res;
    var offline = false;
    try {
      res = await DriverApiService.tollAction(r.id, {
        'action': 'add',
        'amount': toll.amount,
        'clientRef': toll.ref,
        'source': toll.source,
        if (toll.at != null) 'lat': toll.at!.latitude,
        if (toll.at != null) 'lng': toll.at!.longitude,
      });
    } catch (_) {
      offline = true;
      res = {'error': 'No connection'.tr};
    }
    if (!mounted) return;
    setState(() {
      _tollBusy = false;
      if (res['error'] == null) {
        _tolls = TollEntry.listFrom(res['tolls']);
        _unsent = null;
        if (toll.step != null && identical(_tollPrompt, toll.step)) _tollPrompt = null;
      } else if (offline) {
        _unsent = toll;
      }
    });
    if (res['error'] == null) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(offline
          ? 'Toll of ₹{amount} not saved — no connection'.trf({'amount': toll.amount})
          : 'Could not add the toll: {error}'.trf({'error': res['error']})),
      backgroundColor: AppColors.red,
      duration: const Duration(seconds: 8),
      // An unsaved toll must not slip away unseen — the driver would not be
      // repaid — so Retry stays until tapped, or until the ride is ended.
      persist: offline,
      // Same reference, so if the first attempt did reach the server after
      // all, the retry is recognised instead of adding the toll twice.
      action: offline
          ? SnackBarAction(label: 'Retry'.tr, textColor: Colors.white,
              onPressed: () { final u = _unsent; if (mounted && u != null) _sendToll(u); })
          : null,
    ));
  }

  Future<void> _removeToll(TollEntry t, int number) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text('Remove toll {n}?'.trf({'n': number})),
        content: Text("₹{amount} will be taken off the rider's bill.".trf({'amount': t.amount.round()})),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx, false), child: Text('Keep'.tr)),
          TextButton(onPressed: () => Navigator.pop(dctx, true), child: Text('Remove'.tr)),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _tollBusy = true);
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.tollAction(r.id, {'action': 'remove', 'tollId': t.id});
    } catch (_) {
      res = {'error': 'No connection'.tr};
    }
    if (!mounted) return;
    setState(() {
      _tollBusy = false;
      if (res['error'] == null) _tolls = TollEntry.listFrom(res['tolls']);
    });
    if (res['error'] != null) _fail('Could not remove the toll'.tr, res['error']);
  }

  /// A fix right now, when the map has not reported one yet. Never prompts.
  Future<LatLng?> _quickFix() async {
    final p = await quietFix();
    return p == null ? null : LatLng(p.latitude, p.longitude);
  }

  void _fail(String what, dynamic error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('$what: $error'), backgroundColor: AppColors.red));
  }

  List<Widget> _tripEnd(BuildContext context, RideBloc bloc) {
    // Outstation round trip: arrive at the destination, optional night halt,
    // then the return leg, before the ride can end.
    if (_isRound && _leg == 'enroute') {
      return [
        SwipeToConfirm(
          label: 'Swipe at your destination'.tr,
          enabled: !_stepBusy,
          onConfirm: () => _setLeg('at_destination'),
        ),
      ];
    }
    if (_isRound && _leg == 'at_destination') {
      return [
        OutlinedButton.icon(
          onPressed: (_nightHaltConfirmed || _stepBusy) ? null : _confirmNightHalt,
          icon: Icon(Icons.bedtime, color: _nightHaltConfirmed ? Colors.grey : AppColors.orange),
          label: Text(_nightHaltConfirmed ? 'Night halt confirmed'.tr : 'Confirm night halt (optional)'.tr),
          style: OutlinedButton.styleFrom(minimumSize: const Size(double.infinity, 46),
            side: BorderSide(color: _nightHaltConfirmed ? Colors.grey : AppColors.orange)),
        ),
        const SizedBox(height: 10),
        SwipeToConfirm(
          label: 'Swipe to start the return'.tr,
          enabled: !_stepBusy,
          onConfirm: () => _setLeg('returning'),
        ),
      ];
    }
    // The label states what ending actually does for this payment mode —
    // including any tolls, which the rider pays the driver in every mode.
    final toll = _tollTotal;
    // Cash: no figure here — the amount to take is the server's, shown once
    // the ride is ended (fare + waiting + tip − coupon − split, plus tolls).
    final endLabel = r.paymentMode == 'cash'
        ? cashEndLabel.tr
        : r.paymentMode == 'online'
            ? (toll > 0 ? 'Swipe to collect toll & request payment'.tr : 'Swipe to request payment'.tr)
            : (toll > 0 ? 'Swipe to collect toll & end ride'.tr : 'Swipe to end ride'.tr);
    return [
      SwipeToConfirm(
        label: endLabel,
        tone: SwipeTone.danger,
        onConfirm: () => _endRide(context, bloc),
      ),
    ];
  }

  Widget _locationRow(IconData icon, Color color, String label, String addr) {
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, color: color, size: 18),
      const SizedBox(width: 10),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(fontSize: 10, color: AppColors.textGrey)),
        Text(addr, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: AppColors.textDark),
          maxLines: 2, overflow: TextOverflow.ellipsis),
      ])),
    ]);
  }

  bool get _isParcel => r.service == 'delivery';

  Future<void> _showOtpDialog(BuildContext context, RideBloc bloc) async {
    // Locked after too many wrong codes: only support can unlock it, so asking
    // for another code would only be refused.
    if (_otpLocked) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(otpLockedMessage.tr), backgroundColor: AppColors.red, duration: const Duration(seconds: 6)));
      return;
    }
    // C1: the face check comes before the OTP (also on "Start with OTP"
    // before Arrived).
    if (!await _ensureFaceVerified()) return;
    if (!context.mounted) return;
    // Four boxes, no "e.g. 5678": a sample code was being read out as the code.
    final dlg = _isParcel
        ? OtpDialog.show(context, title: 'Enter Pickup PIN'.tr, label: 'PIN from the sender'.tr, action: 'Collect'.tr)
        : OtpDialog.show(context, title: 'Enter Ride OTP'.tr, label: "Ask the rider for their 4-digit OTP".tr, action: 'Start'.tr);
    dlg
        .then((otp) { if (otp != null) bloc.add(StartRideEvent(otp)); });
  }

  /// Ends the ride for its payment mode. The swipe that calls this is itself
  /// the confirmation. Cash still gets a real one: the collect-fare screen,
  /// where the driver confirms the money is in hand.
  ///
  /// Tolls are always paid to the driver in hand, whatever the fare was paid
  /// with: in cash they are collected with the fare; otherwise on their own,
  /// before the ride is closed. They never pass through the wallet.
  /// An outstation trip is billed at its fixed booked fare wherever it ends.
  /// One was ended at the pickup 38 seconds after starting a 223 km trip, and
  /// the full fare was taken. Far from where the trip should finish, the driver
  /// has to say so on purpose; the server also records it for the admin.
  Future<bool> _confirmEarlyEnd(BuildContext context) async {
    final km = kmFromTripEnd(r, _lastFix);
    if (km == null || km <= earlyEndKm) return true;
    return confirmEarlyEndDialog(context, r, km);
  }

  Future<void> _endRide(BuildContext context, RideBloc bloc) async {
    if (!await _confirmEarlyEnd(context) || !context.mounted) return;
    // No toll can be added or removed from here on: this is the bill. A Retry
    // still up for an unsaved toll could only be refused now.
    if (_unsent != null) ScaffoldMessenger.of(context).hideCurrentSnackBar();
    _arrivalHint.dismiss();
    setState(() { _ending = true; _tollPrompt = null; });
    final toll = _tollTotal;
    var done = false;
    try {
      if (r.paymentMode == 'cash') {
        // End first, then collect what the SERVER billed (cashToCollect: fare
        // + waiting + tip − coupon − split shares), with the tolls on top. The
        // app's own fare once disagreed with the settlement, so the driver
        // asked the rider for the wrong amount.
        final invoice = await settleForInvoice(context, r, tollCollected: toll, tollsInHand: toll);
        if (invoice == null || !context.mounted) return;
        done = true;
        Navigator.pushReplacementNamed(context, InvoicePage.route, arguments: invoice);
        return;
      }
      if (toll > 0) {
        final collected = await Navigator.push<bool>(
          context, MaterialPageRoute(builder: (_) => CollectFarePage(
            amount: toll.toDouble(), title: 'Collect tolls from the rider'.tr)));
        if (collected != true || !context.mounted) return;
      }
      if (r.paymentMode == 'online') {
        // Online: the rider is asked to pay (which also freezes the tolls on
        // the server), then the DRIVER ends the trip. It stays completed with
        // the payment pending; the earning is credited once the rider pays —
        // or the driver records that the rider paid cash instead.
        setState(() => _tollsLocked = true);
        try { await DriverApiService.requestPayment(r.id); } catch (_) {}
        if (!context.mounted) return;
      }
      // Online and wallet: /complete settles it. A wallet ride is debited from
      // the rider's wallet by the server; if that is short it turns into a cash
      // ride and the driver is asked to collect the cash (afterComplete).
      final invoice = await settleForInvoice(context, r, tollCollected: toll);
      if (invoice == null || !context.mounted) return;
      done = true;
      Navigator.pushReplacementNamed(context, InvoicePage.route, arguments: invoice);
    } finally {
      // Backed out before anything was sent: the trip, and its tolls, go on.
      if (!done && mounted) setState(() => _ending = false);
    }
  }

  /// The driver cancels before the ride starts: a reason, a confirm, then the
  /// server's own cancel (it records the reason, tells the rider, refunds any
  /// prepayment and counts the cancel against the driver).
  Future<void> _cancelRide(BuildContext context) async {
    if (_cancelling) return;
    final reason = await showDriverCancelSheet(context);
    if (reason == null || !mounted || !context.mounted) return;
    setState(() => _cancelling = true);
    final res = await cancelRideByDriver(r.id, reason);
    if (!mounted || !context.mounted) return;
    setState(() => _cancelling = false);
    if (res['error'] != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Could not cancel the ride: {error}'.trf({'error': rideActionError(res)})),
        backgroundColor: AppColors.red, duration: const Duration(seconds: 6)));
      return;
    }
    _arrivalHint.dismiss();
    // Batch D8: this cancel reached the admin's daily limit — offline until
    // tomorrow. Said plainly before the driver is back on the home screen.
    if (res['cancelLimitReached'] == true) {
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          key: const Key('cancel_limit_dialog'),
          title: Text('Daily cancel limit reached'.tr),
          content: Text(cancelLimitOfflineText.tr),
          actions: [TextButton(onPressed: () => Navigator.pop(c), child: Text('OK'.tr))],
        ),
      );
      if (!mounted || !context.mounted) return;
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(res['alreadyCancelled'] == true ? 'This ride was already cancelled.'.tr : 'Ride cancelled'.tr),
        duration: const Duration(seconds: 4)));
    }
    Navigator.popUntil(context, (route) => route.isFirst);
  }

  @override
  void dispose() {
    _fix.dispose();
    super.dispose();
  }
}

/// Asks how much the toll was. Pops the whole-rupee amount, or null.
///
/// Checks the same bounds as the server, so a mistyped amount is caught here
/// rather than after a round trip.
class _TollAmountSheet extends StatefulWidget {
  const _TollAmountSheet();
  static const maxRupees = 2000;
  @override
  State<_TollAmountSheet> createState() => _TollAmountSheetState();
}

class _TollAmountSheetState extends State<_TollAmountSheet> {
  final _ctrl = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final v = int.tryParse(_ctrl.text.trim());
    if (v == null || v < 1) {
      setState(() => _error = 'Enter the toll amount'.tr);
      return;
    }
    if (v > _TollAmountSheet.maxRupees) {
      setState(() => _error = 'A single toll cannot be more than ₹{max}'.trf({'max': _TollAmountSheet.maxRupees}));
      return;
    }
    Navigator.pop(context, v);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Add toll'.tr, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.textDark)),
      const SizedBox(height: 4),
      Text('The amount you paid at the toll plaza.'.tr, style: TextStyle(fontSize: 12.5, color: AppColors.textGrey)),
      const SizedBox(height: 14),
      TextField(
        controller: _ctrl,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(5)],
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          prefixText: '₹ ',
          labelText: 'Toll amount'.tr,
          errorText: _error,
          border: const OutlineInputBorder(),
        ),
        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 14),
      Row(children: [
        Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(context), child: Text('Cancel'.tr))),
        const SizedBox(width: 10),
        Expanded(child: ElevatedButton(onPressed: _submit, child: Text('Add'.tr))),
      ]),
    ]),
  );
}

/// "End the ride here?" for an outstation ride [km] away from where it should
/// finish ([earlyEndText]): true when the captain chose "End here".
Future<bool> confirmEarlyEndDialog(BuildContext context, RideRequestModel r, num km) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: const ValueKey('early_end_dialog'),
      title: Text('End the ride here?'.tr),
      content: Text(earlyEndText(r, km)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Keep driving'.tr)),
        TextButton(onPressed: () => Navigator.pop(ctx, true),
            child: Text('End here'.tr, style: const TextStyle(color: AppColors.red))),
      ],
    ),
  );
  return ok == true;
}
