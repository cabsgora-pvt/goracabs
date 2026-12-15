import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:share_plus/share_plus.dart';
import '../config/app_config.dart';
import '../l10n/l10n.dart';
import '../utils/duration_format.dart';
import '../services/api_service.dart';
import '../utils/vehicle_marker.dart';
import '../utils/polyline_utils.dart';
import '../utils/map_styles.dart';
import '../utils/map_markers.dart';
import '../services/payment_service.dart';
import '../services/update_gate.dart';
import '../providers/user_provider.dart';
import 'package:provider/provider.dart';
import '../utils/ride_booking.dart';
import '../theme/app_theme.dart';
import 'rating_screen.dart';
import 'ride_chat_screen.dart';
import '../utils/call_util.dart';
import '../widgets/driver_waiting_timer.dart';
import '../widgets/ride_service_panels.dart';
import '../utils/ride_payable.dart';
import '../utils/active_ride.dart';
import '../utils/geo.dart' show haversineMeters;
import '../utils/driver_distance.dart';
import '../widgets/booking_for.dart' show passengerLine, riderPhoneOf;
import '../widgets/rental_stops_panel.dart';
import '../widgets/cancel_reasons_sheet.dart';
import '../widgets/no_driver_found.dart';
import '../widgets/ride_cancelled_dialog.dart';
import '../utils/book_again.dart';
import '../utils/chat_block.dart';
import '../utils/share_origin.dart';
import '../widgets/ride_ui/ride_ui.dart';
import 'emergency_actions_screen.dart';
import 'live_trip_details_screen.dart';
import 'parcel_bill_screen.dart';
import 'support_screen.dart';

// Generic live-tracking screen for ANY active ride (taxi/rental/outstation/hire/delivery).
// Shows status, OTP, driver card, live driver map + ETA, and cancel.
class ActiveRideScreen extends StatefulWidget {
  final String rideId;
  /// Books the same trip again, for "Try again" when no driver is found.
  /// Null for a ride reopened from home, or one paid for before booking.
  final RideBooker? rebook;
  const ActiveRideScreen({super.key, required this.rideId, this.rebook});

  /// Rides with a tracking screen on the stack right now. Home's auto-resume
  /// checks it: it used to push a second screen over the one the booking flow
  /// had just opened, and that copy was left showing "Looking for nearby
  /// drivers" under the rating screen after the trip ended.
  static final Set<String> open = {};

  /// Rides whose "your captain cancelled, finding another" was already said,
  /// so reopening one that is still being re-dispatched does not say it again.
  static final Set<String> reassignNoted = {};

  @override
  State<ActiveRideScreen> createState() => _ActiveRideScreenState();
}

class _ActiveRideScreenState extends State<ActiveRideScreen>
    // Two animations: the assigned driver's glide and the nearby vehicles'.
    with TickerProviderStateMixin, WidgetsBindingObserver {
  // The ride as last read. Also published on [_rideListenable] for the Trip
  // details page, which follows the ride while it is open.
  Map<String, dynamic>? _rideValue;
  Map<String, dynamic>? get _ride => _rideValue;
  set _ride(Map<String, dynamic>? r) {
    _rideValue = r;
    _rideListenable.value = r;
  }
  final ValueNotifier<Map<String, dynamic>?> _rideListenable = ValueNotifier<Map<String, dynamic>?>(null);
  // The Trip details page, while it is open (closed when the ride ends).
  Route<void>? _detailsRoute;

  // While a driver is being found: the available vehicles of the booked type
  // around the pickup, as on the booking map — the icons stay on the map from
  // choosing a ride until a driver is assigned.
  late final AmbientVehicleFleet _nearby;
  Timer? _nearbyPoll;
  bool _nearbyBusy = false;
  static const Duration _nearbyEvery = Duration(seconds: 5);
  // Where the vehicle is drawn right now (it glides between fixes).
  LatLng? get _driverLatLng => _vehicle.position;
  double get _driverHeading => _vehicle.bearing;
  int? _etaMin;
  // Ride polls in a row that got no answer. From 2 on, a "Reconnecting…"
  // bar shows; the next good answer hides it.
  int _failedPolls = 0;
  static const int kReconnectAfter = 2;
  // Driver messages the rider has not opened yet (badge on the chat button).
  int _unreadChat = 0;
  // How many driver messages there were when the rider last opened the chat;
  // null until the first count, so old messages are not counted as new.
  int? _chatSeen;
  int _chatPollTick = 0;
  Timer? _statusPoll, _locPoll, _etaPoll;
  // Glides the vehicle between 5s fixes instead of teleporting it.
  late final SmoothVehicleMarker _vehicle;
  BitmapDescriptor? _vehicleIcon;
  // Flat pickup dot and drop square, replacing Google's default teardrop pins.
  // Null until drawn; the default pin shows for that first frame or two.
  BitmapDescriptor? _pickupIcon;
  BitmapDescriptor? _dropIcon;
  double? _markerDpr;
  // Numbered stop glyphs, drawn on first use per stop number.
  final Map<int, BitmapDescriptor> _stopIcons = {};
  // Numbers being drawn, so a rebuild mid-draw does not start another.
  final Set<int> _stopIconsLoading = {};

  BitmapDescriptor _stopIcon(int number) {
    final hit = _stopIcons[number];
    if (hit != null) return hit;
    final dpr = _markerDpr;
    if (dpr != null && _stopIconsLoading.add(number)) {
      PlaceMarkers.stop(dpr, number).then((d) {
        if (mounted) setState(() => _stopIcons[number] = d);
      });
    }
    return BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueOrange);
  }
  // The road the driver is actually on, driver → current destination. The
  // screen used to draw three markers and nothing between them, so a driver
  // going around a lake looked like a driver going the wrong way.
  List<LatLng> _leg = const [];
  GoogleMapController? _mapCtrl;
  // Fit the camera to the whole leg once, rather than sitting on a hardcoded
  // zoom that lets the driver drift off screen as they approach.
  bool _fitted = false;

  // ── Phase ──
  // Server-computed (uiPhase), so this screen and the driver app cannot disagree
  // about what is happening. Falls back to deriving from `status` for rides
  // served by an older backend build.
  String _phase = 'finding';
  String _phaseLabel = '';
  bool _phaseOverrun = false;

  // Drives the sheet, so the map can take over the moment the trip starts.
  final DraggableScrollableController _sheet = DraggableScrollableController();
  static const double _peek = 0.22;
  static const double _half = 0.44;
  // Collapse to peek exactly once per leg change — otherwise every 3s poll
  // would yank the sheet back down while the rider is trying to read it.
  String? _collapsedFor;

  // ── Trip progress ──
  // Length of the CURRENT leg when it began. It cannot be derived from the live
  // route: that is re-fetched from the driver's present position every 30s, so
  // its length only ever shrinks and `remaining/total` would read 0% forever.
  double? _legTotalM;
  double? _legRemainingM;
  // At the last ETA call: road ÷ straight-line distance, and the straight-line
  // distance itself — so "1.2 km · 4 min away" can move on every 5 s location
  // poll between the 30 s (billed) Directions calls.
  double? _roadFactor;
  double? _etaAtM;
  // Which leg the totals belong to, so switching pickup→drop resets them.
  String? _legKey;

  // ── Camera follow ──
  // The camera used to fit the route once and then sit still, so as the driver
  // approached they drifted out of frame, and a single accidental pan left the
  // rider looking at an empty patch of map with no way back.
  bool _following = true;
  // Fingers on the map. onCameraMoveStarted cannot tell a rider's pan from our
  // own animateCamera — the plugin drops the native move reason — so only a
  // real pointer counts as the rider taking control. Counted, not a bool, since
  // a pinch is two pointers.
  int _mapPointers = 0;
  // Sheet height as a fraction of the screen, so the map's bottom padding (and
  // therefore where fits centre the route) follows the sheet as it moves.
  double _sheetExtent = _half;

  // ── Settlement ──
  // The app moves no money at completion: the server debits a wallet ride
  // itself, and an online ride is paid by the rider from the payment panel
  // (_payOnline) against the server's own amountDue. Closing the ride (bill,
  // rating) still runs exactly once.
  bool _finishing = false;
  // A Razorpay checkout is open for this ride.
  bool _paying = false;
  // The last online payment attempt did not go through: the panel says so and
  // keeps its "Pay" button for a retry.
  String? _payError;
  // What the last payment attempt told the rider (a refund, say), repeated
  // after the ride closes so it is not lost with the screen's snack bars.
  String? _payNotice;
  // Razorpay took the money for this ride but Gora has not confirmed it yet
  // (PaymentService.confirmingLater, or a proof for this ride still waiting
  // when the screen opens). No Pay button meanwhile — it sat, enabled, under a
  // red "please do not pay again", and a second tap charged twice — and the
  // waiting proof is sent again every [kProofRetryEvery] while this screen is
  // open, until it settles.
  bool _confirmingPayment = false;
  Timer? _proofRetry;
  bool _proofRetrying = false;
  static const Duration kProofRetryEvery = Duration(seconds: 10);

  // Polls skip while the previous one is still out, so a slow network cannot
  // pile requests up behind each other.
  bool _pollInFlight = false;
  bool _locInFlight = false;

  // The first read of the ride is in full; every poll after it asks for the
  // lite copy, without the chat (`messages`), which this screen never shows —
  // RideChatScreen reads /rides/{id}/messages itself.
  bool _fullLoaded = false;

  // In the background the polls stop (see didChangeAppLifecycleState).
  bool _inBackground = false;

  // The driver's extension request already put in front of the rider, so the
  // 3s poll does not open the sheet again.
  String? _extensionAsked;

  // Tolls already on screen, so each one the driver adds is announced once.
  // Null until the first answer, so tolls entered before this screen opened are
  // listed but not announced as new.
  Set<String>? _seenTolls;

  // Where the current leg ends: 'pickup', 'drop', or null when the trip has no
  // fixed destination. Tracked apart from the phase because it can change while
  // the phase does not — a parcel is collected, or is turned back to the sender,
  // all while the ride stays 'ongoing'.
  String? _target;

  // This screen's own route. Closing the ride closes this route — not
  // whatever happens to be on top of it (the SOS screen, the chat, a sheet).
  ModalRoute<dynamic>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route ??= ModalRoute.of(context);
    // The glyphs are drawn at the screen's pixel density, which is only
    // available from MediaQuery — hence here, not initState. Redrawn only if the
    // density actually changes (moving the app to another display).
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (_markerDpr == dpr) return;
    _markerDpr = dpr;
    PlaceMarkers.pickup(dpr).then((d) { if (mounted) setState(() => _pickupIcon = d); });
    PlaceMarkers.drop(dpr).then((d) { if (mounted) setState(() => _dropIcon = d); });
  }

  late final String _liveKey = 'ride-screen:${identityHashCode(this)}';

  @override
  void initState() {
    super.initState();
    ActiveRideScreen.open.add(widget.rideId);
    // No required-update screen over a live ride (it shows once this closes).
    UpdateGate.setRideLive(_liveKey, true);
    // Keep the map's bottom padding and the recenter button riding on top of
    // the sheet as it is dragged or auto-collapses. Only rebuild when the
    // extent moves meaningfully — this fires every frame during a drag.
    _sheet.addListener(() {
      if (!_sheet.isAttached) return;
      final e = _sheet.size;
      if ((e - _sheetExtent).abs() > 0.01 && mounted) setState(() => _sheetExtent = e);
    });
    // The glide between fixes redraws only the GoogleMap (a
    // ValueListenableBuilder on _vehicle.revision). It used to setState this
    // whole screen — sheet, driver card, buttons — on every animation frame.
    _vehicle = SmoothVehicleMarker(vsync: this);
    _nearby = AmbientVehicleFleet(vsync: this, duration: _nearbyEvery);
    WidgetsBinding.instance.addObserver(this);
    _poll();
    _loadTypeImages();
    _startTimers();
    Future.delayed(const Duration(seconds: 2), _eta);
    _resumeWaitingProof();
  }

  /// A payment for this ride that Razorpay took and Gora has not confirmed
  /// (saved by PaymentService): confirm it from here, with no Pay button.
  Future<void> _resumeWaitingProof() async {
    if (!await _proofWaiting() || !mounted) return;
    setState(() => _confirmingPayment = true);
    _startProofRetry();
  }

  Future<bool> _proofWaiting() async {
    try {
      final list = await PendingPaymentProofs.load();
      return list.any((p) => '${p['rideId'] ?? ''}' == widget.rideId);
    } catch (_) {
      return false;
    }
  }

  void _startProofRetry() {
    if (!_confirmingPayment || _inBackground) return;
    _proofRetry ??= Timer.periodic(kProofRetryEvery, (_) => _retryProof());
  }

  void _stopProofRetry() {
    _proofRetry?.cancel();
    _proofRetry = null;
  }

  /// Sends the waiting proof again. Once none is left for this ride (Gora
  /// accepted it, or refused it for good), the panel comes back and the ride
  /// is read again (a paid ride then closes).
  Future<void> _retryProof() async {
    if (_proofRetrying || !mounted) return;
    _proofRetrying = true;
    try {
      await PaymentService.retryPendingProofs();
      if (!mounted) return;
      if (await _proofWaiting()) return;
      if (!mounted) return;
      _stopProofRetry();
      setState(() => _confirmingPayment = false);
      _poll();
    } catch (_) {
      // Tried again on the next tick.
    } finally {
      _proofRetrying = false;
    }
  }

  void _startTimers() {
    _statusPoll?.cancel(); _locPoll?.cancel(); _etaPoll?.cancel();
    _statusPoll = Timer.periodic(const Duration(seconds: 3), (_) => _poll());
    // Marker position stays smooth at 5s (cheap — reads our own DB).
    _locPoll = Timer.periodic(const Duration(seconds: 5), (_) => _loc());
    // ETA is a billed Google Directions call, so it gets its own slower timer.
    // It used to piggyback on the 5s location poll: 12 calls/min per active
    // rider. At 30s that is 2/min, with no visible loss of accuracy.
    _etaPoll = Timer.periodic(const Duration(seconds: 30), (_) => _eta());
  }

  // Back from the background: the OS may have paused or frozen the process, so
  // the screen could still be showing an old phase ("driver on the way") long
  // after the trip started. Re-read the ride right away and restart the timers
  // rather than waiting for — or relying on — the old ones.
  //
  // Gone to the background: every poll stops. Polling a screen no one can see
  // cost the rider's data and battery (a request every 3 s, 5 s and 30 s) and
  // the server a steady load from phones left in a pocket.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _inBackground = true;
      _statusPoll?.cancel(); _locPoll?.cancel(); _etaPoll?.cancel();
      _stopNearby();
      _stopProofRetry();
      return;
    }
    if (state != AppLifecycleState.resumed) return;
    _inBackground = false;
    if (!mounted || _finishing || _closing || _ended) return;
    _startTimers();
    _startProofRetry();
    _poll();
    _loc();
    _eta();
    _syncNearby();
  }

  @override
  void dispose() {
    ActiveRideScreen.open.remove(widget.rideId);
    UpdateGate.setRideLive(_liveKey, false);
    WidgetsBinding.instance.removeObserver(this);
    _statusPoll?.cancel(); _locPoll?.cancel(); _etaPoll?.cancel(); _vehicle.dispose(); _sheet.dispose();
    _nearbyPoll?.cancel();
    _stopProofRetry();
    _nearby.dispose();
    // _rideListenable is left to the garbage collector: a Trip details page
    // still on its way out may read it once more.
    super.dispose();
  }

  /// The nearby layer runs while a driver is being found for a ride wanted
  /// now, on screen and in front; it stops (and empties) once one is assigned.
  bool get _wantsNearby {
    final r = _ride;
    return r != null && _phase == 'finding' && _scheduledFor(r) == null &&
        !_inBackground && !_finishing && !_closing && !_ended;
  }

  void _syncNearby() {
    if (!mounted) return;
    if (!_wantsNearby) {
      _stopNearby(clear: _phase != 'finding' || _ended || _closing || _finishing);
      return;
    }
    if (_nearbyPoll != null) return;
    _loadNearby();
    _nearbyPoll = Timer.periodic(_nearbyEvery, (_) => _loadNearby());
  }

  void _stopNearby({bool clear = false}) {
    _nearbyPoll?.cancel();
    _nearbyPoll = null;
    if (clear) _nearby.clear();
  }

  /// Available drivers of the booked type around the pickup.
  Future<void> _loadNearby() async {
    final r = _ride;
    if (r == null || _nearbyBusy || !_wantsNearby) return;
    final la = ApiService.toDoubleOrNull(r['pickupLat']), ln = ApiService.toDoubleOrNull(r['pickupLng']);
    if (la == null || ln == null) return;
    final type = (r['vehicleType'] ?? '').toString().trim();
    _nearbyBusy = true;
    try {
      final drivers = await ApiService.getNearbyDrivers(la, ln,
          radiusKm: 4,
          vehicleType: type.isEmpty ? null : type,
          service: (r['service'] ?? '').toString());
      if (!mounted || !_wantsNearby) return;
      _nearby.onlyType = type.isEmpty ? null : type;
      if (drivers.isEmpty) {
        _nearby.clear();
      } else {
        await _nearby.update(drivers);
      }
    } catch (_) {/* decoration only */} finally {
      _nearbyBusy = false;
    }
  }

  /// A ride the driver has ended that the rider still pays from here: an
  /// online ride, or what is left of a prepaid trip (prepaidShortfall) by
  /// wallet or online. It stays on this screen, on the payment panel, until it
  /// is paid or the driver marks the cash collected.
  static bool _awaitingOnlinePayment(Map<String, dynamic> r) => riderMustPay(r);

  // The poll that is out, for a caller that must read the ride after it.
  Future<void>? _pollOut;

  Future<void> _poll() async {
    if (_pollInFlight) return;
    _pollInFlight = true;
    final done = Completer<void>();
    _pollOut = done.future;
    try {
      await _pollOnce();
    } finally {
      _pollInFlight = false;
      _pollOut = null;
      done.complete();
    }
  }

  /// Reads the ride again now — after the poll that is already out, whose
  /// answer may be from before a change the rider just made.
  Future<void> _refreshRide() async {
    final out = _pollOut;
    if (out != null) await out;
    if (mounted) await _poll();
  }

  Future<void> _pollOnce() async {
    _loadTypeImages(); // no-op once loaded; retried at most once a minute
    if (_inBackground) return;
    try {
      final r = await ApiService.getRide(widget.rideId, lite: _fullLoaded);
      if (!mounted || _finishing || _closing || _ended) return;
      // Not this rider's ride any more, or signed out: nothing to show.
      if (r['error'] != null && r['status'] == null) {
        // No answer at all (dropped link, a 5xx / gateway page) is a failed
        // poll; a 4xx is the server answering.
        final hs = r['httpStatus'];
        if (hs == null || (hs is int && hs >= 500)) _pollFailed();
        return;
      }
      _pollSucceeded();
      _fullLoaded = true;
      _maybeCountChat(Map<String, dynamic>.from(r));
      final status = (r['status'] ?? '').toString();
      if (status == 'completed' && !_awaitingOnlinePayment(r)) {
        await _finish(Map<String, dynamic>.from(r));
        return;
      }
      if (status == 'cancelled') {
        final ride = Map<String, dynamic>.from(r);
        if (isNoDriverFound(ride)) {
          _onNoDriverFound();
        } else if (_reporting) {
          // "I can't reach my driver" is out and may be what cancelled it:
          // its answer says so. Should that answer never come, the next poll
          // after it explains the cancel.
        } else if (_cancelSending || cancelledByOther(ride) == null) {
          // The rider's own cancel (here, or from another phone).
          _close();
        } else {
          _onCancelledByOthers(ride);
        }
        return;
      }

      // The captain cancelled before the trip started and the server is
      // finding another (contract C5): the ride is 'pending' again. Back to
      // the search — the old driver's car, route and ETA go — with a one-time
      // word about why.
      final before = (_ride?['status'] ?? '').toString();
      final reassigned = status == 'pending' &&
          (before == 'accepted' || before == 'arrived' ||
              (_ride == null && r['reassigned'] == true && !ActiveRideScreen.reassignNoted.contains(widget.rideId)));
      if (reassigned) _dropDriver();

      // Prefer the server's computed phase. The local fallback keeps this screen
      // working against a backend that predates uiPhase.
      final phase = _awaitingOnlinePayment(r) ? 'payment' : (r['uiPhase'] ?? _localPhase(r)).toString();
      final phaseChanged = phase != _phase;
      final target = _targetFor(r, phase);
      final targetChanged = target != _target;

      // Payment due (the driver asked for it, or ended an online ride): the
      // payment panel below shows the server's amountDue, and for an online
      // ride a "Pay" button. No dialog and no charge from here: the old prompt
      // completed the ride itself before any money had moved.

      _announceNewTolls(r);

      setState(() {
        _ride = Map<String, dynamic>.from(r);
        _phase = phase;
        _phaseLabel = (r['uiPhaseLabel'] ?? '').toString();
        _phaseOverrun = r['uiPhaseOverrun'] == true;
        _target = target;
        // The old leg ends somewhere the driver is no longer going. Left in
        // place, a rental would keep drawing its approach route and a stale
        // "2 min" for the whole package.
        if (targetChanged) {
          _leg = const [];
          _etaMin = null;
        }
      });

      if (phaseChanged || targetChanged) {
        // A new phase usually means a new destination, so the progress baseline
        // has to be thrown away — otherwise the drop leg is measured against
        // the pickup leg's length and progress jumps or sticks.
        _legTotalM = null;
        _legRemainingM = null;
        _roadFactor = null;
        _etaAtM = null;
        _legKey = null;
        _fitted = false;
        _eta();
        _frameForPhase();
      }

      // Deliberately every poll, not only on change. The first poll runs from
      // initState, before the sheet controller is attached, so a rider opening
      // this screen mid-trip would otherwise never get the collapse: the call
      // would no-op on a detached controller and the phase would never change
      // again to trigger a retry. _collapsedFor keeps it idempotent, so a sheet
      // the rider has dragged open stays open.
      _applySheetForPhase(phase);
      _syncNearby();
      _maybeAskExtension(Map<String, dynamic>.from(r));
      if (reassigned) _noteReassigned();
    } catch (_) {}
  }

  /// Forgets the driver who cancelled: their car on the map, the route to
  /// the pickup, the ETA and the chat badge. The sheet goes back to "Looking
  /// for nearby drivers" with the phase.
  void _dropDriver() {
    _vehicle.clear();
    _vehicleIcon = null;
    _driverFixAt = null;
    _etaMin = null;
    _leg = const [];
    _unreadChat = 0;
    _chatSeen = null;
  }

  /// "Your captain cancelled. Finding you another captain." — once per
  /// reassignment (and once per ride when the screen opens on one).
  void _noteReassigned() {
    ActiveRideScreen.reassignNoted.add(widget.rideId);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        key: const ValueKey('reassigned-notice'),
        content: Text('Your captain cancelled. Finding you another captain.'.tr),
        duration: const Duration(seconds: 8),
      ));
  }

  static String _extensionKey(Map<String, dynamic> p) =>
      '${p['requestedAt'] ?? ''}|${p['hours']}|${p['amount']}';

  /// Puts a new extension request in front of the rider once. The same request
  /// stays answerable from the card in the sheet if this is dismissed.
  void _maybeAskExtension(Map<String, dynamic> r) {
    final p = pendingExtensionOf(r);
    if (p == null || !mounted) return;
    if (_extensionAsked == _extensionKey(p)) return;
    // Not over the SOS screen, the chat or Trip details: the sheet would open
    // on top of whatever the rider is in. It opens when they come back (the
    // card in the ride sheet has the same request meanwhile).
    if (!(_route?.isCurrent ?? true)) return;
    _askExtension(r, p);
  }

  /// The request in a sheet. [changed]: it replaces one the rider tried to
  /// confirm, so the sheet says the price is new.
  void _askExtension(Map<String, dynamic> r, Map<String, dynamic> p, {bool changed = false}) {
    if (!mounted) return;
    _extensionAsked = _extensionKey(p);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _sheetHandle(),
          if (changed) ...[
            Text('Updated request — please check the new price'.tr,
                key: const ValueKey('extension-changed'),
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Colors.orange[800])),
            const SizedBox(height: 8),
          ],
          _extensionCard(r, p, inSheet: true),
        ]),
      ),
    );
  }

  bool _answeringExtension = false;

  /// Confirms or declines the driver's request [p] — the one on the rider's
  /// screen. A confirm sends that request's requestedAt and amount, so the
  /// server applies exactly what the rider agreed to. Closes the sheet it came
  /// from.
  ///
  /// When the driver changed the request in between (409 EXTENSION_CHANGED),
  /// or the server needs the details again (400 EXTENSION_DETAILS_REQUIRED),
  /// the answer carries the current request: it is put in front of the rider
  /// again, with its own price, for a fresh confirm. Nothing is applied.
  Future<void> _answerExtension(Map<String, dynamic> r, Map<String, dynamic> p,
      {required bool confirm, BuildContext? sheet}) async {
    if (_answeringExtension) return;
    _answeringExtension = true;
    final messenger = ScaffoldMessenger.of(context);
    Map<String, dynamic> res;
    try {
      res = await ApiService.answerExtension(widget.rideId, (r['service'] ?? '').toString(),
          confirm: confirm, extension: p);
    } catch (_) {
      res = {'error': 'Could not reach Gora. Check your connection.'.tr};
    } finally {
      _answeringExtension = false;
    }
    if (sheet != null && sheet.mounted) Navigator.of(sheet).pop();
    if (!mounted) return;
    final code = res['code'];
    if (confirm && (code == 'EXTENSION_CHANGED' || code == 'EXTENSION_DETAILS_REQUIRED')) {
      final now = {...r, 'pendingExtension': res['pendingExtension']};
      final fresh = pendingExtensionOf(now);
      if (fresh != null) {
        setState(() => _ride = Map<String, dynamic>.from(now));
        messenger.showSnackBar(SnackBar(
          content: Text('The driver changed the request. Check the new price and confirm again.'.tr),
          duration: const Duration(seconds: 5),
        ));
        _askExtension(now, fresh, changed: true);
        _poll();
        return;
      }
    }
    final String text;
    if (code == 'NO_PENDING_EXTENSION' || code == 'EXTENSION_CHANGED' || code == 'EXTENSION_DETAILS_REQUIRED') {
      text = 'That request is no longer open — it expired or was already answered.'.tr;
    } else if (res['error'] != null) {
      text = confirm
          ? 'Could not confirm: {error}'.trf({'error': res['error']})
          : 'Could not decline: {error}'.trf({'error': res['error']});
    } else {
      text = confirm ? 'Extension confirmed.'.tr : 'Extension declined.'.tr;
    }
    // The answer replaces any earlier note ("the driver changed the request").
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(text)));
    _poll();
  }

  /// "Driver asked to extend by N h for ₹X" with Confirm / Decline. The rider
  /// cannot start, end or extend a trip themselves; they answer the driver.
  Widget _extensionCard(Map<String, dynamic> r, Map<String, dynamic> p, {bool inSheet = false}) {
    final hours = p['hours'] as num;
    final amount = p['amount'] is num ? p['amount'] as num : 0;
    final addKm = p['addKm'] is num ? p['addKm'] as num : 0;
    final h = hours == hours.roundToDouble() ? hours.toInt().toString() : hours.toString();
    return Builder(builder: (ctx) => Container(
      key: const ValueKey('extension-card'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: RideUi.accent(context).withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: RideUi.accent(context).withValues(alpha: 0.25)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Driver asked to extend by {h} h for {amount}'.trf({'h': h, 'amount': '${String.fromCharCode(0x20B9)}${amount.round()}'}),
            style: RideUi.body(ctx, size: 14.5, weight: FontWeight.w800)),
        if (addKm > 0) ...[
          const SizedBox(height: 3),
          Text('Includes {km} km more'.trf({'km': addKm.round()}), style: RideUi.caption(ctx, size: 12.5)),
        ],
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: OutlinedButton(
            onPressed: () => _answerExtension(r, p, confirm: false, sheet: inSheet ? ctx : null),
            child: Text('Decline'.tr),
          )),
          const SizedBox(width: 10),
          Expanded(child: ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.primaryBlue, foregroundColor: Colors.white),
            onPressed: () => _answerExtension(r, p, confirm: true, sheet: inSheet ? ctx : null),
            child: Text('Confirm'.tr),
          )),
        ]),
      ]),
    ));
  }

  /// Pays an online ride: a Razorpay order for THIS ride (the server charges
  /// its own amountDue), checkout, then verify with the ride id. Never ends
  /// the ride — the driver does. A failed or cancelled payment leaves the
  /// "Pay" button in place to try again.
  Future<void> _payOnline(Map<String, dynamic> r) async {
    if (_paying || _confirmingPayment) return;
    final due = rideAmountDue(r);
    if (due <= 0) { _poll(); return; }
    setState(() { _paying = true; _payError = null; });
    Map<String, dynamic>? user;
    try { user = context.read<UserProvider>().user; } catch (_) {}
    final res = await PaymentService.payRide(
      rideId: widget.rideId,
      amountDue: due,
      contact: user?['phone']?.toString(),
      email: user?['email']?.toString(),
    );
    if (!mounted) return;
    final rupee = String.fromCharCode(0x20B9);
    String? err;
    String? ok;
    if (res.paid || res.code == 'alreadyProcessed' && res.success) {
      ok = 'Payment received. Thank you!'.tr;
    } else if (res.success && res.paymentStatus == 'pending') {
      ok = 'Payment received. Your ride will close when the driver ends the trip.'.tr;
    } else if (res.code == 'amountShort') {
      err = res.error ?? 'The payment did not cover {due}. {refund} was added to your Gora wallet; please pay again.'.trf({
        'due': '$rupee${(res.amountDue ?? due).round()}',
        'refund': '$rupee${res.refundedToWallet.round()}',
      });
    } else if (res.code == 'confirmingLater') {
      // Razorpay has the money; only Gora's confirmation is missing. No
      // second Pay: the proof is sent again from here until it settles.
      ok = res.error ?? PaymentService.confirmingLater.tr;
      _confirmingPayment = true;
    } else if (res.code == 'notAwaitingPayment') {
      final refund = res.refundedToWallet > 0
          ? ' ${'{amount} was added to your Gora wallet.'.trf({'amount': '$rupee${res.refundedToWallet.round()}'})}'
          : '';
      ok = res.error ?? '${'This ride is no longer waiting for an online payment.'.tr}$refund';
    } else {
      err = res.cancelled
          ? 'Payment not completed. Tap "Pay" to try again.'.tr
          : (res.error ?? 'Payment failed. Tap "Pay" to try again.'.tr);
    }
    setState(() { _paying = false; _payError = err; });
    if (_confirmingPayment) _startProofRetry();
    if (res.refundedToWallet > 0) _payNotice = err ?? ok;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(err ?? ok ?? ''),
      backgroundColor: err != null ? Colors.red : null,
      duration: const Duration(seconds: 6),
    ));
    _poll();
  }

  /// Pays what is still due on a prepaid trip from the wallet (/wallet/pay with
  /// the ride id). The server charges its own amountDue.
  Future<void> _payShortfallFromWallet() async {
    if (_paying || _confirmingPayment) return;
    setState(() { _paying = true; _payError = null; });
    final err = await PaymentService.payRideFromWallet(widget.rideId);
    if (!mounted) return;
    setState(() { _paying = false; _payError = err; });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(err ?? 'Paid from your Gora wallet. Thank you!'.tr),
      backgroundColor: err != null ? Colors.red : null,
    ));
    _poll();
  }

  // ── "Driver not reachable" ──
  bool _reporting = false;

  /// Something is wrong with the driver before the trip starts: the rider
  /// tells Gora (/rides/{id}/report-issue). "I can't reach my driver" also
  /// cancels the ride, with no cancellation fee; the others flag it for the
  /// team to check.
  Future<void> _reportDriverIssue() async {
    if (_reporting) return;
    final picked = await showReportDriverIssueSheet(context);
    if (picked == null || !mounted || _closing) return;
    _reporting = true;
    Map<String, dynamic> res;
    try {
      res = await ApiService.reportRideIssue(widget.rideId, picked.kind, note: picked.note);
    } catch (_) {
      res = {'error': 'Could not reach Gora. Check your connection.'.tr};
    } finally {
      _reporting = false;
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (res['success'] == true && res['cancelled'] == true) {
      // Cancelled by Gora: no fee, and anything prepaid is refunded. Leaves
      // the ride screen only — an SOS screen over it stays.
      messenger.showSnackBar(SnackBar(
        key: const ValueKey('unreachable-cancelled'),
        content: Text('Your ride was cancelled with no cancellation fee. Anything you paid upfront is refunded. Sorry about that!'.tr),
        duration: const Duration(seconds: 7),
      ));
      _close();
      return;
    }
    // The server cancels free of charge only when the driver is late or their
    // location has stopped updating. A driver who is on the way, or already
    // at the pickup, is not cancelled: the rider is told so, with "Call
    // driver" one tap away. An older server always cancelled (above).
    final code = (res['code'] ?? '').toString();
    if (res['success'] == true && res['cancelled'] != true &&
        (code == 'DRIVER_ON_THE_WAY' || code == 'DRIVER_AT_PICKUP')) {
      _poll();
      await _showDriverStillComing(code, res);
      return;
    }
    final String text;
    if (res['success'] == true) {
      text = 'Thanks for telling us. Our team is checking this ride.'.tr;
    } else if (res['httpStatus'] == 429 || res['code'] == 'RATE_LIMITED') {
      text = (res['error'] ?? 'Too many reports. Please wait a few minutes or call support.'.tr).toString();
    } else {
      text = 'Could not send the report: {error}'.trf({'error': res['error'] ?? 'please try again'.tr});
    }
    messenger.showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: res['success'] == true ? null : Colors.red,
      duration: const Duration(seconds: 5),
    ));
    if (res['success'] == true) _poll();
  }

  /// "I can't reach my driver", answered with: the driver is on the way (and
  /// their location is live), or already at the pickup — so nothing was
  /// cancelled. Says so, with "Call driver".
  Future<void> _showDriverStillComing(String code, Map<String, dynamic> res) async {
    if (!mounted) return;
    final r = _ride;
    final dr = r?['driver'] is Map ? Map<String, dynamic>.from(r!['driver'] as Map) : null;
    final phone = (dr?['phone'] ?? r?['driverPhone'] ?? '').toString();
    final atPickup = code == 'DRIVER_AT_PICKUP';
    final eta = res['etaMin'];
    // From when a free cancel is possible if the driver has still not come
    // (the server's lateAt), while that is still ahead.
    final lateAt = DateTime.tryParse('${res['lateAt'] ?? ''}');
    final freeFrom = lateAt != null && lateAt.isAfter(ApiService.serverNow()) ? lateAt : null;
    final body = atPickup
        ? 'Your driver is at the pickup point. Call them to find each other.'.tr
        : (eta is num && eta > 0
            ? 'Your driver is coming to you and should reach in about {min} min. Call them if you need to.'.trf({'min': eta.round()})
            : 'Your driver is coming to you. Call them if you need to.'.tr);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('driver-still-coming'),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        contentPadding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
        actionsPadding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(atPickup ? Icons.where_to_vote_rounded : Icons.directions_car_rounded, size: 40, color: RideUi.accent(ctx)),
          const SizedBox(height: 12),
          Text(atPickup ? 'Your driver is at the pickup'.tr : 'Your driver is on the way'.tr,
              textAlign: TextAlign.center, style: RideUi.title(ctx, size: 18)),
          const SizedBox(height: 8),
          Text(body, textAlign: TextAlign.center, style: RideUi.body(ctx, size: 14)),
          const SizedBox(height: 8),
          Text(
              atPickup
                  ? 'Your ride is not cancelled.'.tr
                  : freeFrom != null
                      ? 'Your ride is not cancelled. If your driver has not come by {time}, you can cancel free of charge.'.trf({'time': clockTime(freeFrom)})
                      : 'Your ride is not cancelled. If your driver still has not come after that, you can cancel free of charge.'.tr,
              key: const ValueKey('still-coming-note'),
              textAlign: TextAlign.center, style: RideUi.caption(ctx, size: 12.5)),
        ]),
        actions: [
          if (phone.isNotEmpty) ...[
            PrimaryRideButton(
              key: const ValueKey('still-coming-call'),
              label: 'Call driver'.tr,
              height: 48,
              onPressed: () {
                Navigator.of(ctx).pop();
                dialPhone(phone, context: context);
              },
            ),
            const SizedBox(height: 6),
          ],
          SizedBox(
            width: double.infinity,
            child: TextButton(
              key: const ValueKey('still-coming-ok'),
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text('OK'.tr),
            ),
          ),
        ],
      ),
    );
  }

  Widget _reportIssueRow() => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: RideTile(
      key: const ValueKey('report-driver-issue'),
      onTap: _reportDriverIssue,
      child: Row(children: [
        Icon(Icons.phone_disabled_rounded, size: 19, color: Colors.red[700]),
        const SizedBox(width: 10),
        Expanded(child: Text('Driver not reachable?'.tr, style: RideUi.body(context, size: 13.5, weight: FontWeight.w700))),
        Icon(Icons.chevron_right_rounded, size: 20, color: RideUi.muted(context)),
      ]),
    ),
  );

  Widget _excessRefundNote(String text) => Container(
    key: const ValueKey('excess-refund-note'),
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: Colors.green.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: Colors.green.withValues(alpha: 0.3)),
    ),
    child: Row(children: [
      Icon(Icons.account_balance_wallet_outlined, color: Colors.green[700], size: 20),
      const SizedBox(width: 10),
      Expanded(child: Text(text, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _dark ? Colors.green[300] : Colors.green[800]))),
    ]),
  );

  /// "Driver location may be outdated": the driver's phone has not sent a
  /// position for over [kStaleDriverFix], so the car on the map is where they
  /// were, not where they are.
  Widget _staleLocationNote() => Container(
    key: const ValueKey('driver-location-stale'),
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: Colors.orange.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Row(children: [
      Icon(Icons.location_disabled_rounded, size: 18, color: _dark ? Colors.orange[300] : Colors.orange[800]),
      const SizedBox(width: 8),
      Expanded(child: Text('Driver location may be outdated'.tr,
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: _dark ? Colors.orange[200] : Colors.orange[900]))),
    ]),
  );

  // When the driver's phone last sent its position (driver-location's
  // updatedAt); null until known, or from a server that does not say.
  DateTime? _driverFixAt;
  static const Duration kStaleDriverFix = Duration(seconds: 60);

  /// The last position is over a minute old, by the server's clock (the
  /// phone's own clock may be off by minutes).
  bool get _driverLocationStale {
    final at = _driverFixAt;
    if (at == null || _phase == 'finding' || _phase == 'payment') return false;
    final st = (_ride?['status'] ?? '').toString();
    if (!(st == 'accepted' || st == 'arrived' || st == 'ongoing')) return false;
    return ApiService.serverNow().difference(at) > kStaleDriverFix;
  }

  /// "Our team is checking this ride" — the server flagged it (needsReview):
  /// a report, a stuck trip, a dispute.
  Widget _reviewBanner() => Container(
    key: const ValueKey('needs-review'),
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: RideUi.accent(context).withValues(alpha: 0.07),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: RideUi.accent(context).withValues(alpha: 0.25)),
    ),
    child: Row(children: [
      Icon(Icons.support_agent_rounded, color: RideUi.accent(context), size: 22),
      const SizedBox(width: 10),
      Expanded(child: Text('Our team is checking this ride'.tr,
          style: RideUi.body(context, size: 13.5, weight: FontWeight.w800))),
    ]),
  );

  /// A ride poll got no answer (offline, timeout, 5xx). From [kReconnectAfter]
  /// in a row the sheet shows "Reconnecting…" instead of a stale phase silently.
  void _pollFailed() {
    if (!mounted) return;
    _failedPolls++;
    if (_failedPolls == kReconnectAfter) setState(() {});
  }

  /// The server answered: hide "Reconnecting…".
  void _pollSucceeded() {
    if (_failedPolls >= kReconnectAfter) {
      if (mounted) setState(() => _failedPolls = 0);
    } else {
      _failedPolls = 0;
    }
  }

  bool get _reconnecting => _failedPolls >= kReconnectAfter;

  bool get _dark => Theme.of(context).brightness == Brightness.dark;

  /// Counts the driver's messages for the chat badge. Lite polls carry no
  /// messages, so the chat endpoint is read on every 3rd poll (~15 s) — the
  /// first read only sets the baseline, so old messages are never "new".
  /// A chat the rider blocked (ChatBlockStore) counts nothing: its messages
  /// are read as seen.
  Future<void> _maybeCountChat(Map<String, dynamic> r) async {
    final status = (r['status'] ?? '').toString();
    if (!const {'accepted', 'arrived', 'ongoing'}.contains(status)) return;
    if (_chatPollTick++ % 3 != 0) return;
    try {
      final res = await ApiService.getRideMessages(widget.rideId);
      final list = res['messages'];
      if (list is! List || !mounted) return;
      final fromDriver = list.where((m) => m is Map && m['sender'] == 'driver').length;
      if (await ChatBlockStore.isBlocked(widget.rideId)) {
        _chatSeen = fromDriver;
        if (mounted && _unreadChat != 0) setState(() => _unreadChat = 0);
        return;
      }
      if (!mounted) return;
      final seen = _chatSeen;
      if (seen == null) { _chatSeen = fromDriver; return; }
      final unread = (fromDriver - seen).clamp(0, 99);
      if (unread != _unreadChat) setState(() => _unreadChat = unread);
    } catch (_) {/* badge only */}
  }

  /// Opening the chat marks everything read.
  void _markChatRead() {
    _chatSeen = (_chatSeen ?? 0) + _unreadChat;
    if (_unreadChat != 0) setState(() => _unreadChat = 0);
  }

  /// The chat icon with the unread count on it.
  Widget _withChatBadge(Widget child) => Badge(
        isLabelVisible: _unreadChat > 0,
        label: Text('$_unreadChat', key: const ValueKey('chat-unread')),
        child: child,
      );

  /// "Reconnecting…" — the last polls got no answer; what is shown may be old.
  Widget _reconnectBanner() => Container(
    key: const ValueKey('reconnecting'),
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: Colors.orange.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: Colors.orange.withValues(alpha: 0.35)),
    ),
    child: Row(children: [
      const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.orange)),
      const SizedBox(width: 10),
      Expanded(child: Text('Reconnecting… check your internet'.tr,
          style: RideUi.body(context, size: 13.5, weight: FontWeight.w800))),
    ]),
  );

  /// Tells the rider about each toll the driver adds, with a way to report it —
  /// the in-app half of the push the server sends.
  void _announceNewTolls(Map<String, dynamic> r) {
    if (r['service'] != 'outstation') return;
    final tolls = tollsOf(r);
    final seen = _seenTolls;
    _seenTolls = {for (final t in tolls) t.id};
    if (seen == null) return;
    final fresh = tolls.where((t) => t.id.isNotEmpty && !seen.contains(t.id)).toList();
    if (fresh.isEmpty || !mounted) return;
    final t = fresh.last;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Your driver added a toll: {toll}'.trf({'toll': tollSummary(t)})),
      duration: const Duration(seconds: 8),
      // A snack bar with an action stays until tapped unless told otherwise:
      // this one stayed up for the rest of the trip, held every later toll back
      // in the queue, and followed the rider onto the rating screen. The toll
      // can still be reported from the tolls panel and the bill.
      persist: false,
      action: t.reported ? null : SnackBarAction(
        label: 'Report'.tr,
        onPressed: () async {
          if (await reportToll(context, widget.rideId, t)) _poll();
        },
      ),
    ));
  }

  /// Close a completed, settled ride: show the bill, then rating. Runs once.
  ///
  /// Charges nothing: the server settled the ride when the driver ended it — a
  /// wallet ride is debited there (or switched to cash when the wallet was
  /// short), and an online ride only reaches here once it is paid. What the
  /// server did is shown on the rating screen.
  Future<void> _finish(Map<String, dynamic> r) async {
    // Set before the first await, so no other poll can get past the check in
    // _poll — Dart runs this synchronously up to that point.
    if (_finishing) return;
    _finishing = true;
    _statusPoll?.cancel(); _locPoll?.cancel(); _etaPoll?.cancel();
    _stopNearby(clear: true);
    // The bill and the rating screen take over from the ride screen itself,
    // not from a Trip details page, the chat or a sheet left open over it —
    // and never from an SOS screen: they wait until the rider leaves it.
    // (The rating screen used to REPLACE whatever was on top, SOS included.)
    _dismissTripDetails();
    await _untilSosClosed();
    if (!mounted) return;
    _clearAbove();
    // A "driver added a toll" alert still up, or queued, is news about a trip
    // that is over; the bill lists every toll.
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    final notice = _payNotice;
    if (notice != null) messenger.showSnackBar(SnackBar(content: Text(notice), duration: const Duration(seconds: 6)));

    final svc = (r['service'] ?? '').toString();
    final amount = rideAmountDue(r);

    // Each service closes the way its booking screen always did.
    if (svc == 'delivery') {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => ParcelBillScreen(
        amount: amount,
        vehicleName: (r['vehicleType'] ?? 'Delivery'.tr).toString(),
        returned: r['deliveryPhase'] == 'returned',
      )));
      if (!mounted) return;
    } else if (hasItemisedBill(svc)) {
      await showRideBill(context, r);
      if (!mounted) return;
    }

    final dr = r['driver'] as Map<String, dynamic>?;
    _replaceWith(MaterialPageRoute(builder: (_) => RatingScreen(
      driverName: (dr?['name'] ?? r['driverName'] ?? 'Driver'.tr).toString(),
      vehicleName: (r['vehicleType'] ?? '').toString(),
      selectedTip: 0,
      rideId: widget.rideId,
      driverPhotoUrl: (dr?['profilePicUrl'] ?? '').toString().isNotEmpty
          ? AppConfig.imageUrl((dr?['profilePicUrl'] ?? '').toString())
          : '',
      paymentNote: paymentOutcome(r),
    )));
  }

  /// Where the driver is heading: 'pickup', 'drop', or null when there is no
  /// fixed destination to route, time or frame.
  static String? _targetFor(Map<String, dynamic> r, String phase) {
    switch (phase) {
      case 'finding':
      case 'assigned':
      case 'arrived':
        return 'pickup';
      case 'ongoing':
        break;
      // Payment, or a phase this build does not know: the driver is not
      // driving anywhere the rider is waiting on.
      default:
        return null;
    }
    switch ((r['service'] ?? '').toString()) {
      // A rental or a hire goes wherever the rider asks. Their "drop" is
      // optional and falls back to the pickup, so routing to it drew a line back
      // to where the trip began and an ETA that meant nothing. The usage panel
      // is what the rider watches instead.
      case 'rental':
      case 'hire_driver':
        return null;
      case 'delivery':
        final p = (r['deliveryPhase'] ?? '').toString();
        // Collected and on the way to the receiver.
        if (p == 'in_transit' || p == 'collected') return 'drop';
        // Still collecting, or the receiver was unavailable and it is coming
        // back to the sender — both end at the pickup.
        return 'pickup';
      default:
        return 'drop';
    }
  }

  /// How much of the current leg is behind the driver, 0..1, or null when there
  /// is not yet a baseline to measure against.
  double? get _tripFraction {
    final total = _legTotalM, rem = _legRemainingM;
    if (total == null || rem == null || total <= 0) return null;
    return (1 - rem / total).clamp(0.0, 1.0);
  }

  /// Phase derived locally, for backends that do not yet send uiPhase.
  /// Deliberately mirrors lib/ride-phase.ts so the two cannot disagree.
  String _localPhase(Map<String, dynamic> r) {
    if (r['awaitingPayment'] == true) return 'payment';
    switch ((r['status'] ?? '').toString()) {
      case 'pending': return 'finding';
      case 'accepted': return 'assigned';
      case 'arrived': return 'arrived';
      case 'ongoing': return 'ongoing';
      case 'completed': return 'completed';
      case 'cancelled': return 'cancelled';
    }
    return 'finding';
  }

  /// The map takes over the moment the trip starts, and the sheet comes back up
  /// when the rider has something to act on. This single gesture is most of what
  /// makes a ride screen feel live rather than static.
  void _applySheetForPhase(String phase) {
    if (!_sheet.isAttached) return;
    if (_collapsedFor == phase) return;
    _collapsedFor = phase;
    final target = switch (phase) {
      // Nothing to do but watch — give the map the screen.
      'ongoing' => _peek,
      // The rider must read an OTP or pay; put it in front of them.
      'arrived' || 'payment' => _half,
      _ => _half,
    };
    _sheet.animateTo(target,
        duration: const Duration(milliseconds: 420), curve: Curves.easeOutCubic);
  }

  // Position only — no billed calls, safe to run often.
  Future<void> _loc() async {
    if (_locInFlight) return;
    // No driver to place before one accepts; the server answers null then too.
    final st = (_ride?['status'] ?? '').toString();
    if (_ride == null || !(st == 'accepted' || st == 'arrived' || st == 'ongoing')) return;
    _locInFlight = true;
    try {
      final res = await ApiService.getDriverLocation(widget.rideId);
      // Null outside accepted / arrived / ongoing, and on any error answer.
      final d = res['driver'];
      if (d is! Map || _ride == null) return;
      final la = ApiService.toDoubleOrNull(d['lat']), ln = ApiService.toDoubleOrNull(d['lng']);
      if (la == null || ln == null || !mounted) return;
      _driverFixAt = DateTime.tryParse('${d['updatedAt'] ?? ''}');
      final firstFix = _driverLatLng == null;
      _vehicle.moveTo(LatLng(la, ln), heading: (d['heading'] as num?)?.toDouble());
      // Once per fix (not per frame): the sheet's "arriving now" and the
      // like read the driver's position too.
      setState(() {});
      // Resolve the sprite for the vehicle actually assigned to this ride.
      if (_vehicleIcon == null) {
        final vt = ((_ride?['driver'] as Map<String, dynamic>?)?['vehicleTypeName'] ??
                _ride?['vehicleType'] ?? '')
            .toString();
        VehicleMarkers.descriptorFor(vt).then((ic) {
          if (mounted) setState(() => _vehicleIcon = ic);
        });
      }
      // Don't make the rider wait a full ETA cycle for the first number.
      if (firstFix) _eta();
      // Once per 5s fix, not per animation frame: re-fitting while the vehicle
      // glides between fixes would make the whole map swim.
      if (_following) _followCamera();
    } catch (_) {
    } finally {
      _locInFlight = false;
    }
  }

  /// Keeps the driver and where they are heading in frame together.
  ///
  /// Frames the driver plus the CURRENT destination rather than the whole route:
  /// that is what the rider is actually waiting on, and it tightens naturally as
  /// the driver closes in instead of staying zoomed out on a long trip.
  void _followCamera() {
    final drv = _driverLatLng;
    final r = _ride;
    if (drv == null || r == null || _mapCtrl == null) return;
    final t = _target;
    final dLat = t == null ? null : r['${t}Lat'] as num?;
    final dLng = t == null ? null : r['${t}Lng'] as num?;
    if (dLat == null || dLng == null) {
      // No destination (a rental under way): keep the driver centred at a
      // street-level zoom, rather than holding whatever zoom the approach used.
      _mapCtrl!.animateCamera(t == null
          ? CameraUpdate.newLatLngZoom(drv, 16)
          : CameraUpdate.newLatLng(drv));
      return;
    }
    final dest = LatLng(dLat.toDouble(), dLng.toDouble());
    _mapCtrl!.animateCamera(frameDriverAndTarget(drv, dest));
  }

  /// First open and every phase change: driver and destination in frame, or
  /// the pickup at street level before there is a driver position.
  void _frameForPhase() {
    if (_mapCtrl == null || !_following) return;
    if (_phase == 'finding' || _driverLatLng == null) {
      _centerOnPickup();
    } else {
      _followCamera();
    }
  }

  /// While searching there is no driver to frame yet, so frame the pickup.
  void _centerOnPickup() {
    final r = _ride;
    final la = (r?['pickupLat'] as num?)?.toDouble();
    final ln = (r?['pickupLng'] as num?)?.toDouble();
    if (_mapCtrl == null || la == null || ln == null) return;
    _mapCtrl!.animateCamera(CameraUpdate.newLatLngZoom(LatLng(la, ln), 16));
  }

  void _recenter() {
    // Recenter is an explicit "no finger on the map", which also recovers from a
    // pointer-up lost while the app was backgrounded mid-gesture.
    _mapPointers = 0;
    setState(() => _following = true);
    if (_phase == 'finding') {
      _centerOnPickup();
    } else {
      _followCamera();
    }
  }

  // Traffic-aware ETA — one Directions call, reusing the last known driver
  // position rather than re-fetching it.
  Future<void> _eta() async {
    try {
      final from = _driverLatLng;
      final key = _target;
      // Nothing to route to. Also skipped while the driver is waiting at the
      // pickup: the ETA is not shown then, and each call is a billed Directions
      // request for a route a few metres long.
      if (from == null || _ride == null || key == null || _phase == 'arrived') return;
      final destLat = _ride!['${key}Lat'] as num?;
      final destLng = _ride!['${key}Lng'] as num?;
      if (destLat == null || destLng == null) return;
      final dir = await ApiService.getDirections(
        originLat: from.latitude, originLng: from.longitude,
        destLat: destLat.toDouble(), destLng: destLng.toDouble(),
      );
      final mins = (dir['durationMin'] as num?)?.toInt();
      // The destination changed while this request was out (the parcel was
      // collected mid-call): this route leads to the old one, so drop it.
      if (!mounted || _target != key) return;
      // A sudden jump against the last-shown ETA (not a running baseline) is a
      // real traffic signal worth a one-time nudge — small fluctuations between
      // 30s polls are normal and shouldn't say anything. Comparing against the
      // just-updated value means this can only fire again on a further jump,
      // not spam on every poll.
      if (mins != null && _etaMin != null && mins - _etaMin! >= 3 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Traffic ahead — ETA is now {now} (was {was})'.trf({'now': formatMinutes(mins), 'was': formatMinutes(_etaMin!)})),
          duration: const Duration(seconds: 5),
        ));
      }
      // The same call already pays for the geometry — it was being thrown away.
      final enc = (dir['polyline'] ?? '').toString();
      final pts = enc.isEmpty ? const <LatLng>[] : decodePolyline(enc);
      final lenM = pts.isEmpty ? null : polylineLengthMeters(pts);
      final straight = haversineMeters(from.latitude, from.longitude, destLat.toDouble(), destLng.toDouble());
      setState(() {
        if (mins != null) _etaMin = mins;
        _etaAtM = straight;
        _roadFactor = (lenM != null && lenM > 0 && straight > 50) ? lenM / straight : null;
        if (pts.isNotEmpty) _leg = pts;
        if (lenM != null && lenM > 0) {
          if (_legKey != key) { _legKey = key; _legTotalM = null; }
          // Baseline is the longest length seen for this leg. A reroute can be
          // longer than the original, and clamping progress backwards would
          // look like the driver had gone the wrong way.
          if (_legTotalM == null || lenM > _legTotalM!) _legTotalM = lenM;
          _legRemainingM = lenM;
        }
      });
      // Respect a rider who has panned away: this one-time route fit must not
      // yank the camera back any more than the 5s follow does.
      if (pts.isNotEmpty && !_fitted && _following) {
        _fitted = true;
        final u = frameRoute(pts);
        if (u != null) await _mapCtrl?.animateCamera(u);
      }
    } catch (_) {/* keep last known ETA and route */}
  }

  /// Leaves the screen exactly once.
  ///
  /// A cancel pops the screen, and so does a poll that sees 'cancelled'. The
  /// route stays mounted for the length of the pop animation, so a poll landing
  /// inside that window used to pop a SECOND time — taking the home screen with
  /// it and leaving the rider on a black screen.
  bool _closing = false;

  /// The server ended this ride for the rider — no driver took it, or the
  /// driver / Gora cancelled it — and a dialog says so. Every poll stops.
  bool _ended = false;

  /// Stops every poll and brings the ride screen to the front for a dialog
  /// about the ride ending. An SOS screen is never covered or closed: this
  /// waits until the rider leaves it. Anything else over the ride screen (the
  /// chat, Trip details, a sheet) closes. False when the screen went away.
  Future<bool> _endAndSurface() async {
    _statusPoll?.cancel(); _locPoll?.cancel(); _etaPoll?.cancel();
    _stopNearby(clear: true);
    _dismissTripDetails();
    await _untilSosClosed();
    if (!mounted) return false;
    _clearAbove();
    return true;
  }

  /// Completes once no SOS screen is open (at once when none is).
  Future<void> _untilSosClosed() async {
    if (!EmergencyActionsScreen.isOpen) return;
    final done = Completer<void>();
    void check() {
      if (!EmergencyActionsScreen.isOpen && !done.isCompleted) done.complete();
    }
    EmergencyActionsScreen.openCount.addListener(check);
    try {
      await done.future;
    } finally {
      EmergencyActionsScreen.openCount.removeListener(check);
    }
  }

  /// Closes whatever is over the ride screen (a sheet, a dialog, the chat),
  /// so what comes next opens from the ride screen itself. Never an SOS screen.
  void _clearAbove() {
    final route = _route;
    if (route == null || !route.isActive || route.isCurrent || EmergencyActionsScreen.isOpen) return;
    Navigator.of(context).popUntil((r) => r == route);
  }

  /// Puts [next] in the ride screen's place, wherever the ride screen is.
  void _replaceWith(Route<void> next) {
    final route = _route;
    final nav = Navigator.of(context);
    if (route != null && route.isActive && !route.isCurrent) {
      nav.replace(oldRoute: route, newRoute: next);
    } else {
      nav.pushReplacement(next);
    }
  }

  /// The server closed this ride: no driver took it in time. Stop every poll
  /// and say so plainly. "Try again" books the same trip again, with a fresh
  /// quote, and tracks the new ride here; "Change ride" leaves for where the
  /// rider came from — the same exit as a cancel. Only reacts to server state;
  /// no client timer.
  Future<void> _onNoDriverFound() async {
    if (_ended || _closing || !mounted) return;
    _ended = true;
    if (!await _endAndSurface() || !mounted) return;
    final rebook = widget.rebook;
    final choice = await showNoDriverFoundDialog(context, canTryAgain: rebook != null);
    if (!mounted) return;
    if (choice == NoDriverChoice.tryAgain && rebook != null) {
      final id = await bookAndTrack(context, book: rebook, freshQuote: true);
      // Booked: this screen has been replaced by the new ride's.
      if (id != null || !mounted) return;
    }
    _close();
  }

  /// The driver, Gora support or the system cancelled this ride. The screen
  /// used to just close, leaving the rider on home with no idea why. Now it
  /// says who cancelled (and why, when the server says) and offers "Book
  /// again" — the same trip on its booking screen, ready to book — or "OK".
  Future<void> _onCancelledByOthers(Map<String, dynamic> ride) async {
    if (_ended || _closing || !mounted) return;
    _ended = true;
    if (!await _endAndSurface() || !mounted) return;
    final choice = await showRideCancelledDialog(context, ride);
    if (!mounted || _closing) return;
    if (choice == RideCancelledChoice.bookAgain) {
      _closing = true;
      _replaceWith(MaterialPageRoute<void>(builder: (_) => bookAgainScreenFor(ride)));
      return;
    }
    _close();
  }

  void _close() {
    if (_closing || !mounted) return;
    _closing = true;
    _statusPoll?.cancel(); _locPoll?.cancel(); _etaPoll?.cancel();
    _stopNearby(clear: true);
    // Closing pops the ride screen: a Trip details page over it goes first.
    _dismissTripDetails();
    _leave();
  }

  /// Takes the ride screen off the stack — only the ride screen. It used to
  /// pop whatever was on top: an SOS screen the rider had open, or the chat,
  /// with the ride screen left behind under it.
  ///
  /// The ride screen in front: popped. An SOS screen over it: the SOS screen
  /// stays and the ride screen is removed from under it. Anything else over it
  /// (the chat, a sheet, a dialog): closed along with it.
  void _leave() {
    final nav = Navigator.of(context);
    final route = _route;
    if (route == null) {
      nav.pop();
      return;
    }
    if (!route.isActive) return;
    if (route.isCurrent) {
      nav.pop();
    } else if (EmergencyActionsScreen.isOpen) {
      nav.removeRoute(route);
    } else {
      nav.popUntil((r) => r == route);
      nav.pop();
    }
  }

  /// Closes the Trip details page if it is open.
  void _dismissTripDetails() {
    final route = _detailsRoute;
    _detailsRoute = null;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  /// Trip details: everything about the ride, and changing how it is paid.
  void _openTripDetails() {
    if (_detailsRoute != null || _ride == null || _closing || _finishing) return;
    final route = MaterialPageRoute<void>(builder: (_) => LiveTripDetailsScreen(
      ride: _rideListenable,
      rideId: widget.rideId,
      onPaymentChanged: _onPaymentChanged,
      onRefresh: _refreshRide,
      onShare: () { final r = _ride; if (r != null) _shareTrip(r); },
      onSupport: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SupportScreen())),
      onCancel: _cancel,
    ));
    _detailsRoute = route;
    Navigator.push(context, route).whenComplete(() {
      if (identical(_detailsRoute, route)) _detailsRoute = null;
    });
  }

  /// The server took a new payment method: show it at once, then read the
  /// ride again so every part of the screen has the server's own copy.
  void _onPaymentChanged(String mode) {
    final r = _ride;
    if (r != null && mounted) setState(() => _ride = {...r, 'paymentMode': mode});
    _refreshRide();
  }

  /// "Trip details" on the ride sheet, with how the ride will be paid.
  Widget _tripDetailsRow(Map<String, dynamic> r) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: RideTile(
      key: const ValueKey('trip-details-button'),
      onTap: _openTripDetails,
      child: Row(children: [
        Icon(Icons.receipt_long_rounded, size: 20, color: RideUi.accent(context)),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Trip details'.tr, style: RideUi.body(context, size: 14, weight: FontWeight.w800)),
          const SizedBox(height: 1),
          Text('Payment: {method}'.trf({'method': paymentModeLabel(rideModeOf(r))}),
              key: const ValueKey('trip-details-button-payment'),
              maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 12.5)),
        ])),
        Icon(Icons.chevron_right_rounded, size: 22, color: RideUi.muted(context)),
      ]),
    ),
  );

  /// Cancel, with a reason — as every service's own sheet asked for, and as
  /// support needs when a rider disputes a cancellation fee.
  ///
  /// The fee itself is fetched before the sheet opens, from the same rule the
  /// server applies when the cancel actually goes through (see
  /// /rides/{id}/cancel-fee) — so a rider cancelling after the driver has
  /// already committed sees the cost before they confirm, not only after.
  // The cancel flow is open (fee read, reasons sheet, request), so a second
  // tap does not open a second one.
  bool _cancelOpen = false;
  // The cancel request itself is out: a poll that sees the ride cancelled
  // now is seeing the rider's own cancel.
  bool _cancelSending = false;

  Future<void> _cancel() async {
    if (_cancelOpen || _closing || _ended) return;
    _cancelOpen = true;
    try {
      await _cancelFlow();
    } finally {
      _cancelOpen = false;
    }
  }

  Future<void> _cancelFlow() async {
    final searching = _phase == 'finding';
    final reasons = searching
        ? const ['Taking too long', 'Booked by mistake', 'Plan changed', 'Found another ride', 'Other']
        : const ['Driver is too far', 'Driver asked me to cancel', 'Plan changed',
            'Wrong pickup location', 'Other'];

    // `fee` is what will actually be taken now (0 when nothing is) and
    // `chargedFrom` where from ('wallet' / 'prepaid' / 'none'); the sheet
    // shows a fee line only for a fee above 0.
    num cancelFee = 0;
    String? chargedFrom;
    // When cancelling is free (waived, free until a time, or once the driver
    // is late): said in the sheet too.
    String? freeNotice;
    try {
      final feeRes = await ApiService.getCancelFee(widget.rideId);
      if (feeRes['error'] == null && feeRes['appliesNow'] == true) {
        final f = feeRes['fee'];
        cancelFee = f is num ? f : 0;
        final from = feeRes['chargedFrom'];
        chargedFrom = from is String ? from : null;
      }
      freeNotice = cancelFreeNotice(feeRes);
    } catch (_) {/* best effort: reasons sheet still works without it */}
    if (!mounted) return;

    // The shared reasons sheet (same as the booking screen): pick a reason,
    // then confirm. A reason used to cancel the moment it was tapped.
    final reason = await showCancelReasonsSheet(context,
        reasons: reasons, cancelFee: cancelFee, chargedFrom: chargedFrom, freeNotice: freeNotice);
    if (reason == null || !mounted || _closing || _ended) return;
    Map<String, dynamic> res;
    _cancelSending = true;
    try {
      res = await ApiService.cancelRide(widget.rideId, reason);
    } catch (_) {
      res = const {'offline': true};
    } finally {
      _cancelSending = false;
    }
    if (!mounted || _closing) return;
    if (res['offline'] == true) {
      // No answer at all. Nothing closes: whether the cancel reached Gora,
      // the next poll shows. "Retry" starts over — the fee is read again, so
      // the rider never confirms a fee that has changed meanwhile.
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const ValueKey('cancel-offline'),
        content: Text('Could not reach Gora to cancel. Check your connection and try again.'.tr),
        backgroundColor: Colors.red,
        duration: const Duration(seconds: 8),
        persist: false,
        action: SnackBarAction(label: 'Retry'.tr, textColor: Colors.white, onPressed: _cancel),
      ));
      _poll();
      return;
    }
    final error = res['error'];
    if (error != null) {
      // Previously ignored: the screen closed as if cancelled while the ride
      // stayed live on the server and a driver kept driving to the pickup.
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Could not cancel: {error}'.trf({'error': error})),
        backgroundColor: Colors.red,
      ));
      return;
    }
    _close();
  }

  /// Share the trip. Leads with the live tracking page, which follows the driver
  /// in real time; a maps link to one coordinate was out of date the moment it
  /// was sent.
  ///
  /// The link carries the ride's share token (GET /rides/{id}/share-token):
  /// the public tracker answers only to it, never to the ride id. Without the
  /// token nothing is shared: "Link not ready, try again".
  Future<void> _shareTrip(Map<String, dynamic> r) async {
    final dr = r['driver'] as Map<String, dynamic>?;
    final name = (dr?['name'] ?? r['driverName'] ?? 'Driver'.tr).toString();
    final veh = [dr?['vehicleModel'], dr?['vehicleNumber']].where((s) => (s as String?)?.isNotEmpty == true).join(' ');
    final track = await trackingLinkFor(widget.rideId);
    if (!mounted) return;
    if (track == null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Link not ready, try again'.tr)));
      return;
    }
    final origin = shareOriginOf(context);

    // A parcel's share usually goes to the receiver, who needs two things: where
    // the parcel is, and the PIN to hand the driver. Not the pickup PIN, which
    // only the sender uses.
    if (r['service'] == 'delivery') {
      final dropOtp = (r['dropOtp'] ?? '').toString();
      Share.share(
        [
          'Your Gora parcel is on its way 📦'.tr,
          'Track it live: {link}'.trf({'link': track}),
          if (dropOtp.isNotEmpty) 'Delivery PIN: {pin} (give this to the driver when it arrives)'.trf({'pin': dropOtp}),
        ].join('\n'),
        subject: 'Track your Gora parcel'.tr,
        sharePositionOrigin: origin,
      );
      return;
    }

    final phone = (r['driverPhone'] ?? dr?['phone'] ?? '').toString();
    // Never the pickup OTP: whoever holds it can start the ride with the
    // driver, and a shared message goes wherever it is forwarded.
    final msg = [
      "I'm on a Gora ride 🚖".tr,
      'Track me live: {link}'.trf({'link': track}),
      'Driver: {name}'.trf({'name': veh.isNotEmpty ? '$name ($veh)' : name}),
      if (phone.isNotEmpty) 'Driver phone: {phone}'.trf({'phone': phone}),
      'From: {address}'.trf({'address': r['pickupAddress'] ?? ''}),
      if ((r['dropAddress'] ?? '').toString().isNotEmpty) 'To: {address}'.trf({'address': r['dropAddress']}),
    ].join('\n');
    Share.share(msg, subject: 'Track my Gora ride'.tr, sharePositionOrigin: origin);
  }

  /// Lets the rider add up to 3 co-riders to split this ride's fare with.
  /// Each one pays their own share from their own Gora wallet — see
  /// /rides/{id}/split and the server's settlement for how the primary rider's own
  /// charge shrinks as shares get paid. Once set up it can't be edited from
  /// here (the server refuses once anyone has paid), so this just shows
  /// status when a split already exists.
  bool _splitBusy = false;

  Future<void> _splitFareDialog(Map<String, dynamic> r) async {
    if (_splitBusy) return;
    _splitBusy = true;
    try {
      await _splitFare(r);
    } finally {
      _splitBusy = false;
    }
  }

  /// No answer from Gora, with "Retry" running [retry].
  void _offlineSnack(String key, VoidCallback retry) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      key: ValueKey(key),
      content: Text(ApiService.offlineMessage.tr),
      backgroundColor: Colors.red,
      duration: const Duration(seconds: 8),
      persist: false,
      action: SnackBarAction(label: 'Retry'.tr, textColor: Colors.white, onPressed: retry),
    ));
  }

  Future<void> _splitFare(Map<String, dynamic> r) async {
    final Map<String, dynamic> res;
    try {
      res = await ApiService.getSplit(widget.rideId);
    } catch (_) {
      // It used to fail silently: the button did nothing at all.
      _offlineSnack('split-offline', () => _splitFareDialog(r));
      return;
    }
    if (!mounted) return;
    final existing = ((res['splitRequests'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final fare = (res['fare'] as num?) ?? (r['fare'] as num?) ?? 0;

    if (existing.isNotEmpty) {
      await showModalBottomSheet<void>(
        context: context,
        backgroundColor: Theme.of(context).cardColor,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
        builder: (_) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            _sheetHandle(),
            _splitHeader('Split fare'.tr, 'Total fare {amount}'.trf({'amount': '₹${fare.toStringAsFixed(0)}'})),
            const SizedBox(height: 18),
            ...existing.map((c) => _splitPersonCard(name: '${c['name']}', share: (c['share'] as num?) ?? 0, paid: c['status'] == 'paid')),
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: () => Navigator.pop(context),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  side: BorderSide(color: RideUi.divider(context)),
                ),
                child: Text('Close'.tr, style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
            ),
          ]),
        ),
      );
      return;
    }

    final contacts = await showModalBottomSheet<List<Map<String, String>>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (_) => _SplitFareSheet(
        fare: fare,
        ownPhone: riderPhoneOf(context),
        handle: _sheetHandle,
        header: _splitHeader,
        field: _splitFieldDecoration,
      ),
    );
    if (contacts == null || contacts.isEmpty || !mounted) return;
    await _sendSplit(contacts);
  }

  /// POST /rides/{id}/split. The server replaces the split with what is sent,
  /// so sending the same people again after a dropped answer is safe.
  Future<void> _sendSplit(List<Map<String, String>> contacts) async {
    final Map<String, dynamic> res2;
    try {
      res2 = await ApiService.createSplit(widget.rideId, contacts);
    } catch (_) {
      _offlineSnack('split-send-offline', () => _sendSplit(contacts));
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
      res2['success'] == true
          ? 'Split! Each pays {amount} from their Gora wallet.'.trf({'amount': '₹${((res2['share'] as num?) ?? 0).toStringAsFixed(0)}'})
          : (res2['error'] ?? 'Could not split the fare.'.tr).toString(),
    )));
  }

  Widget _sheetHandle() => Center(
    child: Container(
      width: 40, height: 4,
      margin: const EdgeInsets.only(bottom: 18),
      decoration: BoxDecoration(color: RideUi.divider(context), borderRadius: BorderRadius.circular(2)),
    ),
  );

  Widget _splitHeader(String title, String subtitle) => Row(children: [
    Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: RideUi.accent(context).withOpacity(0.1), borderRadius: BorderRadius.circular(12)),
      child: Icon(Icons.call_split, color: RideUi.accent(context)),
    ),
    const SizedBox(width: 12),
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: RideUi.ink(context))),
      const SizedBox(height: 2),
      Text(subtitle, style: TextStyle(fontSize: 12.5, color: RideUi.muted(context), height: 1.3)),
    ])),
  ]);

  InputDecoration _splitFieldDecoration(String label, IconData icon) => InputDecoration(
    labelText: label,
    prefixIcon: Icon(icon, size: 19, color: RideUi.muted(context)),
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: RideUi.divider(context))),
    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: RideUi.divider(context))),
    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: RideUi.accent(context), width: 1.5)),
  );

  Widget _splitPersonCard({required String name, required num share, required bool paid}) {
    final color = paid ? Colors.green : Colors.orange;
    final initial = name.trim().isNotEmpty ? name.trim()[0].toUpperCase() : '?';
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.06),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withOpacity(0.25)),
      ),
      child: Row(children: [
        CircleAvatar(
          radius: 18,
          backgroundColor: RideUi.accent(context).withOpacity(0.12),
          child: Text(initial, style: TextStyle(color: RideUi.accent(context), fontWeight: FontWeight.w700)),
        ),
        const SizedBox(width: 12),
        Expanded(child: Text(name, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5, color: RideUi.ink(context)))),
        Text('₹${share.toStringAsFixed(0)}', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5, color: RideUi.ink(context))),
        const SizedBox(width: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(20)),
          child: Text(paid ? 'Paid'.tr : 'Pending'.tr, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
        ),
      ]),
    );
  }

  /// SOS opens the real emergency screen.
  ///
  /// This used to show "Emergency helpline: 112" as plain text and offer a share
  /// — no call, and no alert to the safety team. Every booking screen's SOS went
  /// to EmergencyActionsScreen, which raises the alert with the ride and the
  /// rider's location the moment it opens, and dials police in one tap.
  ///
  /// Nothing this screen does closes it: a ride that ends or is cancelled
  /// while it is open waits for the rider to leave it (see [_leave]).
  void _sos() => Navigator.push(context, MaterialPageRoute(
      builder: (_) => EmergencyActionsScreen(rideId: widget.rideId)));

  @override
  Widget build(BuildContext context) {
    final r = _ride;
    if (r == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final status = (r['status'] ?? '').toString();
    final otp = (r['otp'] ?? '').toString();
    final dr = r['driver'] as Map<String, dynamic>?;
    final pic = (dr?['profilePicUrl'] ?? '').toString();
    final pLat = (r['pickupLat'] as num?)?.toDouble() ?? 0, pLng = (r['pickupLng'] as num?)?.toDouble() ?? 0;
    final dLat = (r['dropLat'] as num?)?.toDouble() ?? 0, dLng = (r['dropLng'] as num?)?.toDouble() ?? 0;
    // A rental or hire booked without a destination stores the pickup as its
    // drop, and a ride with no drop at all read as 0,0 — a pin off the coast of
    // Africa. Show a drop marker only for a real, separate destination.
    final hasDrop = r['dropLat'] is num && r['dropLng'] is num &&
        ((dLat - pLat).abs() > 0.0001 || (dLng - pLng).abs() > 0.0001);
    final svc = (r['service'] ?? 'taxi').toString();
    final vt = (r['vehicleType'] ?? '').toString().toLowerCase();
    IconData svcIcon = Icons.directions_car;
    if (svc == 'delivery') svcIcon = Icons.local_shipping;
    else if (svc == 'outstation') svcIcon = Icons.map;
    else if (svc == 'rental') svcIcon = Icons.access_time_filled;
    else if (svc == 'hire_driver') svcIcon = Icons.person_pin_circle;
    else if (vt.contains('bike')) svcIcon = Icons.two_wheeler;
    else if (vt.contains('auto')) svcIcon = Icons.electric_rickshaw;
    else if (vt.contains('suv')) svcIcon = Icons.airport_shuttle;

    // Resolved once per build so the basemap and the route colours agree — a
    // dark map with a light-theme route on it is the worst of both.
    final night = useNightMap(context);

    // The opaque AppBar took ~56pt off the top of a screen whose whole point is
    // the map. Controls now float over the map instead, so the space below the
    // status bar belongs to the journey.
    final topInset = MediaQuery.of(context).padding.top;
    final screenH = MediaQuery.of(context).size.height;
    // Room the floating controls occupy: safe area + 8pt margin + 48pt buttons
    // + 8pt breathing room. Used for both the map's top padding (so fits never
    // tuck the driver under a button) and the sheet's ceiling.
    final controlsH = topInset + 64;
    // The expanded sheet must stop BELOW the floating controls or it would slide
    // underneath them. DraggableScrollableSheet asserts every snap size sits in
    // [min, max], so the top snap is derived from the same ceiling rather than a
    // literal that could exceed it on a short screen.
    final maxSheet = (1 - controlsH / screenH).clamp(_half + 0.05, 0.9).toDouble();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      // With no AppBar the map runs under the status bar, so its icons must
      // contrast with the MAP: dark icons on the light basemap, light on the
      // night one. Otherwise the clock and battery vanish into the map.
      value: (night ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
          .copyWith(statusBarColor: Colors.transparent),
      child: Scaffold(
      // Full-bleed map with the ride card floating over it. This used to be a
      // fixed 280px box stacked above a list, which read as "an app with a map
      // in it" rather than a live journey.
      body: Stack(children: [
        // Pointer tracking wraps the map only, so taps on the sheet and the
        // floating buttons above it never count as panning the map.
        Positioned.fill(child: Listener(
          onPointerDown: (_) => _mapPointers++,
          onPointerUp: (_) => _mapPointers = _mapPointers > 0 ? _mapPointers - 1 : 0,
          onPointerCancel: (_) => _mapPointers = _mapPointers > 0 ? _mapPointers - 1 : 0,
          // Only the map redraws, each frame, while the driver glides between
          // fixes and the nearby vehicles drift (not the whole screen).
          child: AnimatedBuilder(
          animation: Listenable.merge([_vehicle.revision, _nearby.listenable]),
          builder: (context, _) => GoogleMap(
          initialCameraPosition: CameraPosition(target: _driverLatLng ?? LatLng(pLat, pLng), zoom: 13),
          markers: {
            // Vehicles of the booked type around the pickup, while a driver is
            // being found (under the pickup pin).
            if (_phase == 'finding') ..._nearby.listenable.value,
            // Flat glyphs sit ON the point (anchor 0.5, 0.5); a teardrop pin's
            // tip is its point, so these must not reuse the pin's bottom anchor.
            Marker(
              markerId: const MarkerId('p'),
              position: LatLng(pLat, pLng),
              anchor: _pickupIcon != null ? const Offset(0.5, 0.5) : const Offset(0.5, 1.0),
              icon: _pickupIcon ?? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen),
            ),
            if (hasDrop) Marker(
              markerId: const MarkerId('d'),
              position: LatLng(dLat, dLng),
              anchor: _dropIcon != null ? const Offset(0.5, 0.5) : const Offset(0.5, 1.0),
              icon: _dropIcon ?? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed),
            ),
            // Destinations added during a rental, so the rider can see the stops
            // they have sent the driver.
            for (final (i, s) in _rentalStops(r).indexed)
              Marker(
                markerId: MarkerId('stop$i'),
                position: s.$1,
                anchor: _stopIcons.containsKey(i + 1) ? const Offset(0.5, 0.5) : const Offset(0.5, 1.0),
                icon: _stopIcon(i + 1),
                infoWindow: InfoWindow(title: 'Stop {n}'.trf({'n': i + 1}), snippet: s.$2),
              ),
            if (_driverLatLng != null)
              Marker(
                markerId: const MarkerId('drv'),
                position: _driverLatLng!,
                rotation: _driverHeading,
                flat: true,
                anchor: const Offset(0.5, 0.5),
                icon: _vehicleIcon ?? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
              ),
          },
          // Casing under a bright core is what gives a nav route its crisp edge;
          // a single flat line reads as a scribble over the basemap.
          polylines: {
            if (_leg.length > 1)
              Polyline(
                polylineId: const PolylineId('leg_casing'),
                points: _leg,
                width: 10,
                color: routeCasingColor(night),
                startCap: Cap.roundCap, endCap: Cap.roundCap,
                zIndex: 1,
              ),
            if (_leg.length > 1)
              Polyline(
                polylineId: const PolylineId('leg'),
                points: _leg,
                width: 6,
                color: routeCoreColor(night),
                startCap: Cap.roundCap, endCap: Cap.roundCap,
                zIndex: 2,
              ),
          },
          trafficEnabled: true,
          style: night ? kMapStyleNight : kMapStyleDay,
          // Keeps the Google logo and controls above the sheet, and makes
          // camera fits centre the route in the VISIBLE part of the map.
          // Tracks the sheet, not a fixed 38%: at peek the old value left a
          // large dead band, so fits centred the route well above the middle of
          // what the rider could actually see.
          padding: EdgeInsets.only(
            top: controlsH,
            bottom: screenH * _sheetExtent,
          ),
          onMapCreated: (c) {
            _mapCtrl = c;
            // Frame the ride on open — the search's pickup, or the driver and
            // where they are heading. Only searches were framed, so a ride
            // opened at "Arriving now" kept whatever over-zoomed fit came first.
            _frameForPhase();
          },
          onCameraMoveStarted: () {
            if (_mapPointers > 0 && _following) setState(() => _following = false);
          },
          zoomControlsEnabled: false, myLocationButtonEnabled: false)))),
        // Only while the rider has panned away — a permanent button would just
        // be clutter over the map when the camera is already following.
        // Searching radar, pinned over the pickup point. While searching the
        // camera is centred on the pickup, and Google Maps centres the target
        // in the PADDED region — so the pin's screen position is exactly the
        // middle of the visible map, on Android and iOS alike. That avoids
        // getScreenCoordinate, which returns physical pixels on Android but
        // logical points on iOS. Hidden once the rider pans, since it would
        // then detach from the pin.
        if (_phase == 'finding' && _following && _scheduledFor(r) == null)
          Positioned(
            left: MediaQuery.of(context).size.width / 2 - 110,
            top: controlsH + (screenH - controlsH - screenH * _sheetExtent) / 2 - 110,
            child: const SearchRadar(size: 220),
          ),
        if (!_following)
          Positioned(
            right: 14,
            bottom: MediaQuery.of(context).size.height * _sheetExtent + 14,
            child: Material(
              color: Theme.of(context).cardColor,
              elevation: 4,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: _recenter,
                child: SizedBox(
                  width: 48, height: 48,
                  child: Tooltip(
                    message: 'Recenter on driver'.tr,
                    child: Icon(Icons.my_location, color: RideUi.accent(context)),
                  ),
                ),
              ),
            ),
          ),
        DraggableScrollableSheet(
          controller: _sheet,
          initialChildSize: _half,
          minChildSize: _peek,
          maxChildSize: maxSheet,
          // Snap points stop the sheet resting at an arbitrary height.
          snap: true,
          // The SAME list instance across builds. DraggableScrollableSheet
          // compares snapSizes by identity and, when it changes, re-snaps the
          // sheet (goBallistic) after the frame — which cancels any drag or
          // scroll in progress. A fresh list literal here, plus a screen that
          // rebuilds every animation frame while the driver marker glides,
          // meant the sheet could be neither dragged nor scrolled on a device.
          snapSizes: _snapSizesFor(maxSheet),
          builder: (ctx, scrollCtrl) => Container(
            decoration: BoxDecoration(
              color: Theme.of(context).cardColor,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.12), blurRadius: 18, offset: const Offset(0, -4))],
            ),
            child: ListView(
              controller: scrollCtrl,
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
              children: [
                // The handle first, then — when the server flagged the ride —
                // the review note, then the phase's own content.
                ...(() {
                  final kids = _sheetChildren(r, dr, pic, otp, status);
                  if (r['needsReview'] == true && kids.isNotEmpty) kids.insert(1, _reviewBanner());
                  if (_driverLocationStale && kids.isNotEmpty) kids.insert(1, _staleLocationNote());
                  if (_reconnecting && kids.isNotEmpty) kids.insert(1, _reconnectBanner());
                  // Prepaid more than the booking needed: the server put the
                  // difference back in the wallet (ride.prepaidExcessRefunded).
                  final excess = excessRefundMessage(r['prepaidExcessRefunded']);
                  if (excess != null && kids.isNotEmpty) kids.insert(1, _excessRefundNote(excess));
                  return kids;
                })(),
                // Appended after every phase's own content rather than woven into
                // the phase switch above — the safest way to add one more thing
                // to the sheet without touching its per-phase layouts.
                if ((r['service'] ?? '') == 'taxi' && status != 'completed' && status != 'cancelled')
                  _splitFareRow(r),
              ],
            ),
          ),
        ),
        // Last in the Stack so the controls stay tappable even when the sheet
        // is dragged up toward them.
        Positioned(
          top: 0, left: 0, right: 0,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Row(children: [
                _floatingButton(
                  icon: Icons.arrow_back,
                  tooltip: 'Back'.tr,
                  onTap: () => Navigator.maybePop(context),
                ),
                const SizedBox(width: 10),
                // Which service this is, at a glance — the sheet already carries
                // the phase, so this stays a short identity chip, not a title.
                Flexible(child: _serviceChip(svcIcon, _serviceLabel(svc))),
                const Spacer(),
                _floatingButton(
                  icon: Icons.share,
                  tooltip: 'Share trip'.tr,
                  onTap: () => _shareTrip(r),
                ),
                const SizedBox(width: 8),
                // Safety stays visually distinct: red, never tucked in a menu.
                _floatingButton(
                  icon: Icons.sos,
                  tooltip: 'Emergency SOS'.tr,
                  onTap: _sos,
                  foreground: Colors.white,
                  background: Colors.red,
                ),
              ]),
            ),
          ),
        ),
      ]),
    ),
    );
  }

  /// A tappable row offering to split this ride's fare, shown at the end of
  /// the sheet for every phase of a taxi ride that isn't over yet.
  Widget _splitFareRow(Map<String, dynamic> r) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: RideTile(
      onTap: () => _splitFareDialog(r),
      child: Row(children: [
        Icon(Icons.call_split, size: 19, color: RideUi.ink(context)),
        const SizedBox(width: 10),
        Expanded(child: Text('Split this fare with friends'.tr, style: RideUi.body(context, size: 13.5, weight: FontWeight.w700))),
        Icon(Icons.chevron_right_rounded, size: 20, color: RideUi.muted(context)),
      ]),
    ),
  );

  /// A 48pt circular control floating over the map. The elevation shadow is what
  /// keeps it readable over both a busy daytime map and the dark night map.
  Widget _floatingButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color? foreground,
    Color? background,
  }) => Tooltip(
    message: tooltip,
    child: Material(
      color: background ?? Theme.of(context).cardColor,
      elevation: 4,
      shadowColor: Colors.black38,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 48, height: 48,
          child: Icon(icon, size: 22,
            color: foreground ?? Theme.of(context).colorScheme.onSurface),
        ),
      ),
    ),
  );

  Widget _serviceChip(IconData icon, String label) => Material(
    color: Theme.of(context).cardColor,
    elevation: 4,
    shadowColor: Colors.black38,
    borderRadius: BorderRadius.circular(24),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 18, color: RideUi.accent(context)),
        const SizedBox(width: 6),
        Flexible(
          child: Text(label,
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: RideUi.ink(context))),
        ),
      ]),
    ),
  );

  String _serviceLabel(String svc) => switch (svc) {
    'rental' => 'Rental'.tr,
    'outstation' => 'Outstation'.tr,
    'delivery' => 'Parcel'.tr,
    'hire_driver' => 'Hire driver'.tr,
    _ => 'Ride'.tr,
  };

  // -- Sheet content, by phase -------------------------------------------------
  // The sheet used to render the same card at every stage: the rider saw an
  // almost identical panel whether the driver was ten minutes away, waiting
  // outside, or halfway to the destination. Each phase now shows the one thing
  // that matters at that moment, and hides what does not.

  Widget _handle() => const SheetHandle(bottom: 12);

  // Bold near-black heading. [color] stays null unless the phase asks for one
  // (an overrunning rental/hire turns it orange).
  Widget _title(String text, {Widget? trailing, Color? color, String? subtitle}) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // The heading colour unless a caller overrides it (orange past the
        // package). Left null it inherited the theme's bodyMedium — the grey
        // used for secondary text — so every phase title looked disabled.
        Text(text, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: -0.2,
            color: color ?? RideUi.ink(context))),
        if (subtitle != null && subtitle.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 13)),
        ],
      ])),
      if (trailing != null) ...[const SizedBox(width: 10), trailing],
    ],
  );

  List<double>? _snapSizes;
  List<double> _snapSizesFor(double maxSheet) {
    final s = _snapSizes;
    if (s != null && s.last == maxSheet) return s;
    return _snapSizes = List.unmodifiable([_peek, _half, maxSheet]);
  }

  /// A driver this close to the pickup — or a minute or less out — is
  /// arriving: "0 min" in a badge under "Driver on the way" read as a fault.
  static const double _arrivingKm = 0.15;
  bool _driverArrivingNow(Map<String, dynamic> r) {
    if (_etaMin != null && _etaMin! <= 1) return true;
    final d = _driverLatLng;
    final la = (r['pickupLat'] as num?)?.toDouble();
    final ln = (r['pickupLng'] as num?)?.toDouble();
    if (d == null || la == null || ln == null) return false;
    return polylineLengthMeters([d, LatLng(la, ln)]) / 1000 < _arrivingKm;
  }

  /// "Driver is 1.2 km · 4 min away" while the driver comes to the pickup,
  /// "1.2 km · 4 min to drop" on the trip. Recomputed from every location
  /// poll; null without a driver fix or a destination.
  Widget? _awayLine(Map<String, dynamic> r, {required bool toPickup}) {
    final d = _driverLatLng;
    final key = toPickup ? 'pickup' : _target;
    if (d == null || key == null) return null;
    final la = ApiService.toDoubleOrNull(r['${key}Lat']), ln = ApiService.toDoubleOrNull(r['${key}Lng']);
    if (la == null || ln == null) return null;
    final (m, mins) = liveDistanceAndEta(
      driverLat: d.latitude, driverLng: d.longitude, destLat: la, destLng: ln,
      roadFactor: _roadFactor, etaMin: _etaMin, etaAtM: _etaAtM,
    );
    final text = driverAwayLine(meters: m, mins: mins, toPickup: toPickup);
    if (text == null) return null;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Container(
        key: const ValueKey('driver-away'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(color: RideUi.tile(context), borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          Icon(toPickup ? Icons.near_me_rounded : Icons.flag_rounded, size: 16, color: RideUi.accent(context)),
          const SizedBox(width: 8),
          Expanded(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: RideUi.body(context, size: 13.5, weight: FontWeight.w800))),
        ]),
      ),
    );
  }

  /// The ETA badge, only for a real number of minutes — never "0 min".
  Widget? _etaTrailing() => (_etaMin == null || _etaMin! <= 0) ? null : _etaBadge();

  // Big ETA ("3 min") on navy, Uber style.
  Widget _etaBadge() => _etaMin == null ? const SizedBox.shrink() : Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: AppTheme.primaryBlue,
      borderRadius: BorderRadius.circular(12)),
    child: Text(formatMinutes(_etaMin!),
      style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900)),
  );

  /// The PIN card once the server has locked the PIN after too many wrong
  /// entries (otpLocked / dropOtpLocked): reading it out again cannot help.
  Widget _otpLocked() => Container(
    key: const ValueKey('otp-locked'),
    width: double.infinity,
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: Colors.red.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(RideUi.radius),
      border: Border.all(color: Colors.red.withValues(alpha: 0.3))),
    child: Row(children: [
      Icon(Icons.lock_outline, color: Colors.red[700]),
      const SizedBox(width: 10),
      Expanded(child: Text('Too many wrong codes — contact support'.tr,
        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: _dark ? Colors.red[300] : Colors.red[800]))),
    ]),
  );

  /// Compact PIN row, used while the driver is still travelling.
  ///
  /// [label] lets a parcel say which PIN this is: the pickup PIN before the
  /// parcel is collected, the delivery PIN once it is on its way.
  Widget _otpRow(String otp, {String? label}) => RideTile(
    padding: const EdgeInsets.all(10),
    child: Row(children: [
      PinChip(otp),
      const SizedBox(width: 12),
      Expanded(child: Text(label ?? 'Share PIN with driver to start'.tr,
        maxLines: 2, overflow: TextOverflow.ellipsis,
        style: RideUi.body(context, size: 12.5, weight: FontWeight.w600))),
    ]),
  );

  /// The driver is outside and the only thing the rider has to do is read four
  /// digits aloud, so here the PIN stops being a row and becomes the panel.
  Widget _otpHero(String otp, {String? label}) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
    decoration: BoxDecoration(
      color: AppTheme.primaryBlue,
      borderRadius: BorderRadius.circular(RideUi.radius)),
    child: Column(children: [
      Text(label ?? 'SHARE THIS PIN WITH YOUR DRIVER'.tr,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800,
          letterSpacing: L10n.isHindi ? 0 : 1.1, color: Colors.white70)),
      const SizedBox(height: 8),
      Text(otp, style: const TextStyle(fontSize: 42, fontWeight: FontWeight.w900,
        letterSpacing: 12, color: Colors.white)),
    ]),
  );

  /// Shown once, right when the driver has arrived — the moment a rider is
  /// about to get in a car. Points at the two things worth actually checking
  /// (photo, plate) instead of leaving the driver card to be read as just
  /// informational.
  Widget _verifyRideBanner(Map<String, dynamic> dr) {
    final plate = (dr['vehicleNumber'] ?? '').toString();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.green.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(children: [
        const Icon(Icons.verified_user_outlined, color: Colors.green, size: 20),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Verify before boarding'.tr, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: RideUi.ink(context))),
          const SizedBox(height: 2),
          Text("Check the driver's photo and plate number below match your car.".tr,
            style: TextStyle(fontSize: 11, color: RideUi.muted(context))),
        ])),
        if (plate.isNotEmpty) ...[
          const SizedBox(width: 8),
          Flexible(child: PlateBox(plate, fontSize: 12)),
        ],
      ]),
    );
  }

  /// Generic artwork for the booked vehicle type, shown beside the plate. A
  /// hired driver drives the rider's own car, so there is nothing to show.
  /// Admin's vehicle-type photos (name, lower-cased → image path), from the
  /// public /vehicles/types list. Loaded once per screen.
  Map<String, String> _typeImages = const {};
  DateTime? _typeImagesTried;

  /// Called from initState and each poll; fetches until it has the list, at
  /// most once a minute after a failure.
  Future<void> _loadTypeImages() async {
    if (_typeImages.isNotEmpty) return;
    final last = _typeImagesTried;
    if (last != null && DateTime.now().difference(last) < const Duration(minutes: 1)) return;
    _typeImagesTried = DateTime.now();
    try {
      final res = await ApiService.get('/vehicles/types');
      final list = (res['types'] as List?) ?? const [];
      final m = <String, String>{
        for (final t in list.whereType<Map>())
          if ((t['name'] ?? '').toString().trim().isNotEmpty && (t['imageUrl'] ?? '').toString().isNotEmpty)
            (t['name'] as Object).toString().trim().toLowerCase(): t['imageUrl'].toString(),
      };
      if (mounted && m.isNotEmpty) setState(() => _typeImages = m);
    } catch (_) {/* neutral icon until a later poll succeeds */}
  }

  /// The photo of the ride's ACTUAL vehicle type (the driver's registered type,
  /// else the booked one), as admin uploaded it. It used to be guessed from the
  /// type's name with bundled assets — and the fallback for any car was an SUV
  /// photo, so a "Maruti Dzire" Cab showed an SUV. Unknown → a neutral icon.
  Widget? _vehicleArt(Map<String, dynamic> r) {
    if ((r['service'] ?? '') == 'hire_driver') return null;
    final dr = r['driver'] as Map<String, dynamic>?;
    final name = (dr?['vehicleTypeName'] ?? r['vehicleType'] ?? '').toString().trim().toLowerCase();
    final neutral = Icon(Icons.directions_car_outlined, size: 30, color: RideUi.muted(context));
    final path = _typeImages[name];
    if (name.isEmpty || path == null) return neutral;
    return Image.network(AppConfig.imageUrl(path), fit: BoxFit.contain,
        errorBuilder: (_, _, _) => neutral);
  }

  /// Driver photo (with rating badge), name, vehicle and plate. The full card
  /// adds the Call / Message / Share / Safety row; the compact one (trip under
  /// way) keeps just message and call beside the name so the map keeps the
  /// screen.
  Widget _driverCard(Map<String, dynamic> r, Map<String, dynamic> dr, String pic,
      {bool compact = false}) {
    final name = (dr['name'] ?? r['driverName'] ?? 'Driver'.tr).toString();
    // Hire a driver: they drive the rider's own car, so their own vehicle is
    // not what arrives — showing its model and plate would mislead.
    final hire = (r['service'] ?? '') == 'hire_driver';
    final model = hire ? '' : (dr['vehicleModel'] ?? '').toString();
    final plate = hire ? '' : (dr['vehicleNumber'] ?? '').toString();
    final vType = hire ? '' : (dr['vehicleTypeName'] ?? r['vehicleType'] ?? '').toString();
    final rating = (dr['rating'] as num?)?.toDouble() ?? 0;
    final trips = (dr['totalRides'] as num?)?.toInt();
    final years = (dr['yearsActive'] as num?)?.toInt() ?? 0;
    final photo = pic.isNotEmpty ? AppConfig.imageUrl(pic) : '';
    // This used to show the number in a snackbar, leaving the rider to read it
    // and dial by hand. It now opens the dialer, and falls back to copying the
    // number when a dialer is not available. The live Driver record first; the
    // copy stamped on the ride at accept time only as a fallback.
    final phone = (dr['phone'] ?? r['driverPhone'] ?? '').toString();
    void call() => dialPhone(phone, context: context);
    // Chat was not reachable from this screen at all — RideChatScreen was
    // linked from five booking screens but not from the one a rider actually
    // sits on during the ride, so "I'm at gate 2" had nowhere to go.
    void chat() {
      _markChatRead();
      Navigator.push(context, MaterialPageRoute(
        builder: (_) => RideChatScreen(rideId: widget.rideId, otherName: name, phone: phone),
      ));
    }
    // Every detail of the driver, in full, in every phase of the ride (the
    // client asked for it on booking, on the way to pickup and on the trip):
    // the card shows them all, and a tap opens the big photo + vehicle sheet.
    final details = DriverDetails.fromApi(dr, ride: r, photoUrl: photo);
    final since = details.onGoraSince;
    void open() => showDriverDetails(context, details,
        onCall: phone.isNotEmpty ? call : null,
        onMessage: _chatOpen(r) ? chat : null,
        vehicleImage: hire ? null : _vehicleArt(r));
    final card = DriverInfoCard(
      name: name,
      photoUrl: photo,
      rating: rating > 0 ? rating : null,
      trips: trips,
      vehicleType: vType,
      vehicleModel: details.modelLine.isNotEmpty ? details.modelLine : model,
      plate: plate,
      // "On Gora since Mar 2025" (as in Trip details); the years count only
      // from an older server that sends no join date.
      stats: [
        if (hire) 'Drives your car'.tr,
        if (since.isNotEmpty) since
        else if (years > 0) years == 1 ? '1 year on Gora'.tr : '{n} years on Gora'.trf({'n': years}),
      ].join(' · '),
      vehicleImage: hire ? null : _vehicleArt(r),
      onTap: open,
    );

    if (compact) {
      // Trip under way / paying: the same full card, with call and message
      // under it (share and safety stay on the floating bar).
      if (phone.isEmpty && !_chatOpen(r)) return card;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        card,
        const SizedBox(height: 10),
        Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          if (phone.isNotEmpty)
            RoundActionButton(icon: Icons.call_rounded, label: 'Call'.tr, color: const Color(0xFF16A34A),
                tooltip: 'Call driver'.tr, onTap: call),
          if (_chatOpen(r))
            _withChatBadge(RoundActionButton(icon: Icons.chat_bubble_rounded, label: 'Message'.tr,
                tooltip: 'Message driver'.tr, onTap: chat)),
        ]),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      card,
      const SizedBox(height: 14),
      Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
        RoundActionButton(icon: Icons.call_rounded, label: 'Call'.tr, color: const Color(0xFF16A34A),
            tooltip: 'Call driver'.tr, onTap: call),
        _withChatBadge(RoundActionButton(icon: Icons.chat_bubble_rounded, label: 'Message'.tr,
            tooltip: 'Message driver'.tr, onTap: chat)),
        // The floating bar above carries the "Share trip" / "Emergency SOS"
        // tooltips; these are the same actions within thumb reach.
        RoundActionButton(icon: Icons.ios_share_rounded, label: 'Share'.tr, onTap: () => _shareTrip(r)),
        RoundActionButton(icon: Icons.shield_rounded, label: 'Safety'.tr, color: Colors.white,
            background: const Color(0xFFD32F2F), onTap: _sos),
      ]),
    ]);
  }

  /// Chat with the driver works while the ride is live.
  static bool _chatOpen(Map<String, dynamic> r) =>
      const {'accepted', 'arrived', 'ongoing'}.contains((r['status'] ?? '').toString());

  // Pickup → drop with the dot–line–square connector. A rental or hire booked
  // without a destination has no drop to show.
  List<Widget> _addresses(Map<String, dynamic> r) => [
    if (passengerLine(r) case final who?)
      Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 2),
        child: Container(
          key: const ValueKey('ride-passenger'),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(color: RideUi.tile(context), borderRadius: BorderRadius.circular(12)),
          child: Row(children: [
            Icon(Icons.people_alt_rounded, size: 17, color: RideUi.ink(context)),
            const SizedBox(width: 8),
            Expanded(child: Text(who, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: RideUi.body(context, size: 13.5, weight: FontWeight.w800))),
          ]),
        ),
      ),
    Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: TripRouteSummary(
        pickup: (r['pickupAddress'] ?? '').toString(),
        drop: (r['dropAddress'] ?? '').toString().trim(),
        fontSize: 12,
        // Full addresses, as before: on the live ride the rider reads them.
        maxLines: null,
      ),
    ),
  ];

  /// How far along this leg the driver is. Renders nothing until a baseline
  /// exists, rather than showing an empty bar that looks broken.
  Widget _progressBar() {
    final f = _tripFraction;
    if (f == null) return const SizedBox.shrink();
    final leftKm = (_legRemainingM ?? 0) / 1000;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: LinearProgressIndicator(
          value: f,
          minHeight: 6,
          backgroundColor: RideUi.tile(context),
          valueColor: AlwaysStoppedAnimation(RideUi.accent(context))),
      ),
      const SizedBox(height: 6),
      Text('{p}% covered - {km} km to go'.trf({'p': (f * 100).round(), 'km': leftKm.toStringAsFixed(1)}),
        style: RideUi.caption(context, size: 11.5)),
    ]);
  }

  /// In place of "Pay": a payment Razorpay took is being confirmed with Gora.
  Widget _confirmingPaymentPanel() => Column(
    key: const ValueKey('pay-confirming'),
    children: [
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        SizedBox(width: 18, height: 18,
            child: CircularProgressIndicator(strokeWidth: 2.2, color: RideUi.accent(context))),
        const SizedBox(width: 10),
        Flexible(child: Text('Confirming your payment…'.tr,
            style: RideUi.body(context, size: 14.5, weight: FontWeight.w800))),
      ]),
      const SizedBox(height: 8),
      _hint(PaymentService.confirmingLater.tr),
    ],
  );

  Widget _cancelButton() => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: RideTextAction(label: 'Cancel Ride'.tr, onPressed: _cancel),
  );

  /// "Arrive by 9:42 AM" from the live ETA, or null while it is unknown.
  String? _arriveBy() => _etaMin == null
      ? null
      : 'Arrive by {time}'.trf({'time': RideUi.clock(DateTime.now().add(Duration(minutes: _etaMin!)))});

  List<Widget> _sheetChildren(Map<String, dynamic> r, Map<String, dynamic>? dr,
      String pic, String otp, String status) {
    // The server's label (or ours) is English; shown in the rider's language.
    final heading = (_phaseLabel.isNotEmpty
        ? _phaseLabel
        : (const {
            'finding': 'Looking for nearby drivers',
            'assigned': 'Driver on the way',
            'arrived': 'Driver has arrived',
            'ongoing': 'Trip in progress',
            'payment': 'Payment due',
          }[_phase] ?? status)).tr;
    final svc = (r['service'] ?? '').toString();
    final parcel = svc == 'delivery';
    // Billed on time (and km) used rather than a fixed trip to a destination.
    final metered = svc == 'rental' || svc == 'hire_driver';
    final drop = (r['dropAddress'] ?? '').toString().trim();
    final dropShort = drop.contains(',') ? drop.substring(0, drop.indexOf(',')).trim() : drop;

    switch (_phase) {
      // A ride booked for later is 'pending' until it is dispatched, which may be
      // days away. It used to sit under a searching radar the whole time — and
      // home auto-opens any pending ride, so a rider with a rental booked for
      // next week was greeted by "Finding your driver" on every launch.
      case 'finding' when _scheduledFor(r) != null:
        final at = _scheduledFor(r)!;
        return [
          _handle(),
          _title('Ride scheduled'.tr),
          const SizedBox(height: 14),
          RideTile(
            padding: const EdgeInsets.all(14),
            child: Row(children: [
              Icon(Icons.event_available_rounded, color: RideUi.accent(context), size: 28),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_formatWhen(at),
                  style: RideUi.body(context, size: 16, weight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text("We'll assign a driver before your pickup time and let you know.".tr,
                  style: RideUi.caption(context, size: 12.5)),
              ])),
            ]),
          ),
          const SizedBox(height: 14),
          if (svc == 'outstation') ..._outstation(r),
          ..._addresses(r),
          _tripDetailsRow(r),
          _cancelButton(),
        ];

      // Nothing to show but reassurance and a way out.
      case 'finding':
        // What the server says this ride will cost, after the coupon IT
        // applied at booking.
        final fare = rideAmountDue(r);
        final coupon = svc == 'rental' ? 0 : rideCouponDiscount(r);
        final vt = (r['vehicleType'] ?? '').toString();
        return [
          _handle(),
          // Same words as the booking screen's search view, whatever label the
          // server sends ("Finding a driver"): one booking, one name for it.
          _title('Looking for nearby drivers'.tr),
          const SizedBox(height: 12),
          // The radar on the map carries the "searching" signal; a large
          // spinner here as well would compete with it.
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              minHeight: 4,
              backgroundColor: RideUi.tile(context),
              valueColor: AlwaysStoppedAnimation(RideUi.accent(context)),
            ),
          ),
          const SizedBox(height: 10),
          Text('Connecting you with nearby drivers'.tr, style: RideUi.caption(context, size: 13)),
          const RideDivider(vertical: 12),
          ..._addresses(r),
          if (vt.isNotEmpty || fare > 0) ...[
            const SizedBox(height: 10),
            RideTile(
              child: Row(children: [
                Icon(Icons.local_taxi_rounded, size: 20, color: RideUi.ink(context)),
                const SizedBox(width: 10),
                Expanded(child: Text(vt.isNotEmpty ? vt : _serviceLabel(svc), maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: RideUi.body(context, size: 14, weight: FontWeight.w800))),
                if (fare > 0)
                  Text('${String.fromCharCode(0x20B9)}${fare.round()}',
                      style: RideUi.body(context, size: 16, weight: FontWeight.w900)),
              ]),
            ),
            if (coupon > 0)
              Padding(
                padding: const EdgeInsets.only(top: 6, left: 4),
                child: Text(
                  (r['couponCode'] ?? '').toString().isNotEmpty
                      ? 'Coupon {code} applied: {amount} off'.trf({'code': r['couponCode'], 'amount': '${String.fromCharCode(0x20B9)}${coupon.round()}'})
                      : 'Coupon applied: {amount} off'.trf({'amount': '${String.fromCharCode(0x20B9)}${coupon.round()}'}),
                  key: const ValueKey('ride-coupon'),
                  style: TextStyle(fontSize: 12.5, color: _dark ? Colors.green[300] : Colors.green[700], fontWeight: FontWeight.w700)),
              ),
          ],
          _tripDetailsRow(r),
          _cancelButton(),
        ];

      // The PIN is the rider's job now, so it takes the whole panel.
      case 'arrived':
        return [
          _handle(),
          _title(heading),
          const SizedBox(height: 14),
          if (r['otpLocked'] == true) _otpLocked()
          else if (otp.isNotEmpty) parcel
              ? _otpHero(otp, label: 'GIVE THIS PICKUP PIN TO THE DRIVER'.tr)
              : _otpHero(otp),
          const SizedBox(height: 10),
          // How long the driver has been waiting — a gentle nudge to head out.
          // Seeded from the server's count, and it stays mounted at the same
          // position across the 3s polls, so it keeps counting instead of
          // restarting each time the sheet rebuilds.
          DriverWaitingTimer(
            key: ValueKey('wait-${widget.rideId}'),
            seedSeconds: (r['waitingSec'] as num?)?.toInt() ?? 0,
          ),
          const SizedBox(height: 14),
          if (dr != null) _verifyRideBanner(dr),
          if (dr != null) _driverCard(r, dr, pic),
          const SizedBox(height: 8),
          if (svc == 'outstation') ..._outstation(r),
          ..._addresses(r),
          _tripDetailsRow(r),
          if (status == 'arrived' || status == 'accepted') _reportIssueRow(),
          _cancelButton(),
        ];

      // Under way: the PIN is spent and would only be noise. Progress replaces
      // it, and the driver card shrinks so the map keeps the screen.
      //
      // No Cancel here. Once the trip has started, cancelling is how a rider
      // would end a three-hour rental without paying for it; every ride app
      // removes the button at this point. SOS, call and chat all remain.
      case 'ongoing':
        final arrive = metered ? null : _arriveBy();
        return [
          _handle(),
          // A rental or hire has no destination to be N minutes from. Past the
          // package ("Extra time", "Overtime") the heading turns orange, matching
          // the extra charges accruing in the panel below it.
          _title(heading,
            trailing: metered ? null : _etaTrailing(),
            color: _phaseOverrun ? Colors.orange[800] : null,
            // Shown with the live ETA, like the badge beside it.
            subtitle: arrive == null
                ? null
                : [
                    if (dropShort.isNotEmpty) 'Heading to {place}'.trf({'place': dropShort}),
                    arrive,
                  ].join(' · ')),
          if (!metered)
            if (_awayLine(r, toPickup: false) case final w?) w,
          const SizedBox(height: 14),
          // What a metered trip's rider watches is the package being used up and
          // what it will cost, not distance to a drop they may not have.
          if (svc == 'rental') RentalUsagePanel(ride: r)
          else if (svc == 'hire_driver') HireUsagePanel(ride: r)
          else _progressBar(),
          const SizedBox(height: 14),
          // The driver asked for more time: answerable here as well as from the
          // sheet that opened for it.
          if (pendingExtensionOf(r) case final ext?) ...[
            _extensionCard(r, ext),
            const SizedBox(height: 12),
          ],
          // With no fixed drop, "where next" is the one thing a rental rider
          // actually does during the trip.
          if (svc == 'rental') ...[
            RentalStopsPanel(rideId: widget.rideId, ride: r, onAdded: _poll),
            const SizedBox(height: 12),
          ],
          if (parcel) ..._parcelUnderWay(r),
          if (dr != null) _driverCard(r, dr, pic, compact: true),
          const SizedBox(height: 8),
          if (svc == 'outstation') ...[
            ..._outstation(r),
            OutstationTollPanel(ride: r, rideId: widget.rideId, onReported: _poll),
            const SizedBox(height: 8),
          ],
          ..._addresses(r),
          _tripDetailsRow(r),
        ];

      // The driver is waiting to be paid, so lead with the amount.
      case 'payment':
        final mode = (r['paymentMode'] ?? 'cash').toString();
        final byCash = mode == 'cash' || mode == 'cod';
        // Outstation takes online and wallet payments when the trip is booked.
        final prepaid = svc == 'outstation' && !byCash;
        // ...but extras added on the trip can leave part of it due.
        final shortfall = prepaid && hasPrepaidShortfall(r);
        // Outstation tolls are paid to the driver in hand, in every mode.
        final toll = svc == 'outstation' ? tollTotalOf(r) : 0;
        // The server's amountDue: what the driver ended the trip at, after the
        // server's coupon, split shares, waiting charges and any prepayment.
        final owed = rideAmountDue(r);
        final num paidUpfront = r['prepaidAmount'] is num && (r['prepaidAmount'] as num) > 0
            ? r['prepaidAmount'] as num
            : (r['fare'] is num ? r['fare'] as num : 0);
        // Cash covers the fare and the tolls together; prepaid shows the fare
        // that was already paid.
        final due = shortfall ? owed : (prepaid ? paidUpfront : owed + toll);
        final rupee = String.fromCharCode(0x20B9);
        return [
          _handle(),
          _title(heading),
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 18),
            decoration: BoxDecoration(
              color: RideUi.tile(context),
              borderRadius: BorderRadius.circular(RideUi.radius)),
            child: Column(children: [
              Text(shortfall ? 'STILL DUE'.tr : (prepaid ? 'PAID AT BOOKING'.tr : 'AMOUNT DUE'.tr), style: RideUi.caption(context, size: 11).copyWith(
                fontWeight: FontWeight.w800, letterSpacing: L10n.isHindi ? 0 : 1.1)),
              const SizedBox(height: 6),
              Text('${String.fromCharCode(0x20B9)}${due.round()}',
                style: TextStyle(fontSize: 38,
                  fontWeight: FontWeight.w900, color: RideUi.ink(context))),
            ])),
          const SizedBox(height: 12),
          // An online ride is paid from here, against the server's amountDue,
          // and only here: a failed or cancelled payment keeps this button for
          // a retry. The driver can also take cash instead, which the next poll
          // picks up. Cash and prepaid rides have nothing to pay in the app.
          if (shortfall) ...[
            _hint('{owed} still due — your payment at booking ({paid}) did not cover the whole trip.'.trf({
              'owed': '$rupee${owed.round()}',
              'paid': '$rupee${paidUpfront.round()}',
            })),
            const SizedBox(height: 10),
            if (_confirmingPayment)
              _confirmingPaymentPanel()
            else ...[
            if (_payError != null) ...[
              Text(_payError!, key: const ValueKey('pay-error'), textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: _dark ? Colors.red[300] : Colors.red[700], fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
            ],
            if (owed > 0)
              PrimaryRideButton(
                key: const ValueKey('pay-shortfall'),
                onPressed: _paying ? null : () => mode == 'wallet' ? _payShortfallFromWallet() : _payOnline(r),
                icon: mode == 'wallet' ? Icons.account_balance_wallet_outlined : Icons.lock_outline,
                label: _paying
                    ? 'Processing payment…'.tr
                    : mode == 'wallet'
                        ? 'Pay {amount} from wallet'.trf({'amount': '$rupee${owed.round()}'})
                        : 'Pay {amount}'.trf({'amount': '$rupee${owed.round()}'}),
              ),
            ],
            if (toll > 0) ...[
              const SizedBox(height: 6),
              _hint('Please pay {amount} for tolls to your driver.'.trf({'amount': '$rupee${toll.round()}'})),
            ],
          ] else if (prepaid)
            _hint(toll > 0
                ? 'Fare paid when you booked. Please pay {amount} for tolls to your driver.'.trf({'amount': '${String.fromCharCode(0x20B9)}${toll.round()}'})
                : 'Already paid when you booked. Nothing more to pay.'.tr)
          else if (byCash)
            _hint(toll > 0
                ? 'Please pay {amount} to your driver in cash — fare plus {toll} tolls.'.trf({
                    'amount': '${String.fromCharCode(0x20B9)}${due.round()}',
                    'toll': '${String.fromCharCode(0x20B9)}${toll.round()}',
                  })
                : 'Please pay {amount} to your driver in cash.'.trf({'amount': '${String.fromCharCode(0x20B9)}${due.round()}'}))
          else if (mode == 'wallet')
            _hint('Gora takes this from your wallet when the trip ends.'.tr)
          else if (owed > 0 && _confirmingPayment)
            _confirmingPaymentPanel()
          else if (owed > 0) ...[
            if (_payError != null) ...[
              Text(_payError!, key: const ValueKey('pay-error'), textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: _dark ? Colors.red[300] : Colors.red[700], fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
            ],
            PrimaryRideButton(
              onPressed: _paying ? null : () => _payOnline(r),
              icon: Icons.lock_outline,
              label: _paying ? 'Processing payment…'.tr : 'Pay {amount}'.trf({'amount': '$rupee${owed.round()}'}),
            ),
            const SizedBox(height: 6),
            _hint('You can also pay your driver in cash; they will mark it collected.'.tr),
          ] else
            _hint('Nothing more to pay.'.tr),
          const SizedBox(height: 14),
          if (svc == 'outstation') ...[
            OutstationTollPanel(ride: r, rideId: widget.rideId, onReported: _poll),
            const SizedBox(height: 12),
          ],
          if (dr != null) _driverCard(r, dr, pic, compact: true),
          const SizedBox(height: 8),
          ..._addresses(r),
          _tripDetailsRow(r),
        ];

      // 'assigned', plus any phase a newer backend introduces that this build
      // does not know about: the general-purpose panel.
      default:
        return [
          _handle(),
          if (_driverArrivingNow(r))
            _title('Arriving now'.tr, subtitle: 'Meet at the pickup point'.tr)
          else
            _title(heading, trailing: _etaTrailing(), subtitle: 'Meet at the pickup point'.tr),
          if (status == 'accepted')
            if (_awayLine(r, toPickup: true) case final w?) w,
          const SizedBox(height: 14),
          if (r['otpLocked'] == true) _otpLocked()
          else if (otp.isNotEmpty) parcel
              ? _otpRow(otp, label: 'Pickup PIN — give it to the driver when they collect'.tr)
              : _otpRow(otp),
          const SizedBox(height: 12),
          if (dr != null) _driverCard(r, dr, pic),
          const SizedBox(height: 8),
          if (svc == 'outstation') ..._outstation(r),
          ..._addresses(r),
          _tripDetailsRow(r),
          if (status == 'accepted' || status == 'arrived') _reportIssueRow(),
          _cancelButton(),
        ];
    }
  }

  List<Widget> _outstation(Map<String, dynamic> r) =>
      [OutstationTripPanel(ride: r), const SizedBox(height: 8)];

  /// A rental's added stops as (position, address). Entries without usable
  /// coordinates are skipped rather than drawn at 0,0.
  static List<(LatLng, String)> _rentalStops(Map<String, dynamic> r) {
    if (r['service'] != 'rental') return const [];
    return [
      for (final s in (r['rentalStops'] as List?) ?? const [])
        if (s is Map && s['lat'] is num && s['lng'] is num)
          (LatLng((s['lat'] as num).toDouble(), (s['lng'] as num).toDouble()),
           (s['address'] ?? '').toString()),
    ];
  }

  /// When a still-unassigned ride is booked for, if that is far enough ahead to
  /// be a scheduled booking rather than a ride wanted now. The margin absorbs
  /// the few minutes a phone's clock is commonly off from the server's.
  static DateTime? _scheduledFor(Map<String, dynamic> r) {
    // A rental / taxi booked for later carries scheduledAt; an outstation trip
    // its departureAt; a hired driver hireStartAt (contract C2).
    final raw = [r['scheduledAt'], r['departureAt'], r['hireStartAt']]
        .firstWhere((v) => v != null && '$v'.isNotEmpty, orElse: () => null);
    if (raw == null) return null;
    final at = DateTime.tryParse(raw.toString())?.toLocal();
    if (at == null) return null;
    return at.isAfter(DateTime.now().add(const Duration(minutes: 10))) ? at : null;
  }

  /// "Today, 9:30 AM", "Tomorrow, 6:05 PM", or "Tue 24 Sep, 9:30 AM".
  static String _formatWhen(DateTime at, {DateTime? now}) {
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

  /// A parcel carries two PINs. The pickup PIN started the job and is spent; the
  /// delivery PIN is what the receiver gives the driver at handover, so the
  /// sender needs it in front of them to pass on. The parcel screen only showed
  /// it once the parcel was collected; showing it from the start of the trip
  /// gives the sender time to send it before the driver reaches the door.
  List<Widget> _parcelUnderWay(Map<String, dynamic> r) {
    final p = (r['deliveryPhase'] ?? '').toString();
    if (p == 'returned' || p == 'failed') {
      final reason = (r['failReason'] ?? '').toString().trim();
      return [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.orange.withOpacity(0.10),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.orange.withOpacity(0.35))),
          child: Row(children: [
            Icon(Icons.keyboard_return_rounded, color: Colors.orange[800]),
            const SizedBox(width: 10),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Your parcel is coming back to you'.tr,
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: _dark ? Colors.orange[300] : Colors.orange[900])),
              const SizedBox(height: 2),
              // A parcel may name no receiver: nothing here assumes one.
              Text(reason.isEmpty ? 'The parcel could not be delivered.'.tr : reason,
                maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: _dark ? Colors.orange[200] : Colors.orange[900])),
            ])),
          ]),
        ),
        const SizedBox(height: 12),
      ];
    }
    if (r['dropOtpLocked'] == true) return [_otpLocked(), const SizedBox(height: 12)];
    final dropOtp = (r['dropOtp'] ?? '').toString();
    if (dropOtp.isEmpty) return const [];
    return [
      // Parcels are booked without a receiver: the rider passes this on to
      // whoever takes the parcel at the drop.
      _otpRow(dropOtp, label: 'Share this OTP with the person receiving the parcel'.tr),
      const SizedBox(height: 12),
    ];
  }

  Widget _hint(String text) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: Text(text,
      textAlign: TextAlign.center,
      style: TextStyle(fontSize: 13, color: RideUi.muted(context), fontWeight: FontWeight.w600)),
  );

}

/// The public live-tracking link for [rideId]: the share-token page
/// (`/track/<shareToken>`), the only link the tracker answers to. Null when
/// the token cannot be had (offline, an error): the caller says "Link not
/// ready, try again" — a link by ride id is never built.
Future<String?> trackingLinkFor(String rideId) async {
  try {
    final res = await ApiService.getShareToken(rideId);
    final token = (res['shareToken'] ?? '').toString().trim();
    if (res['error'] == null && token.isNotEmpty) {
      return '${AppConfig.serverBaseUrl}/track/${Uri.encodeComponent(token)}';
    }
  } catch (_) {}
  return null;
}

/// What the rider reported about the driver: a kind the server knows
/// ('driver_unreachable' | 'driver_not_arrived' | 'other') and a note.
typedef DriverIssue = ({String kind, String note});

/// Asks what is wrong with the driver; null when the rider backs out.
Future<DriverIssue?> showReportDriverIssueSheet(BuildContext context) {
  return showModalBottomSheet<DriverIssue>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Theme.of(context).cardColor,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
    builder: (_) => const _ReportIssueSheet(),
  );
}

/// The "Problem with your driver?" sheet. A widget of its own so the note's
/// controller is disposed with it (it used to be created per open and never
/// disposed).
class _ReportIssueSheet extends StatefulWidget {
  const _ReportIssueSheet();
  @override
  State<_ReportIssueSheet> createState() => _ReportIssueSheetState();
}

class _ReportIssueSheetState extends State<_ReportIssueSheet> {
  // The server cancels free of charge only when the driver is late or their
  // location has stopped updating; a driver on the way is not cancelled.
  static const _options = [
    ('driver_unreachable', "I can't reach my driver", 'Driver late or not moving? We cancel for free.'),
    ('driver_not_arrived', "Driver isn't coming to the pickup", 'Our team will check on your ride.'),
    ('other', 'Something else', 'Tell us what happened.'),
  ];
  String _kind = 'driver_unreachable';
  final TextEditingController _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext ctx) => Padding(
    padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
    child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SheetHandle(bottom: 14),
      Text('Problem with your driver?'.tr, style: RideUi.title(ctx, size: 18)),
      const SizedBox(height: 4),
      Text('Tell us and we will sort it out.'.tr, style: RideUi.caption(ctx, size: 13)),
      const SizedBox(height: 14),
      for (final o in _options)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: RideTile(
            key: ValueKey('issue-${o.$1}'),
            onTap: () => setState(() => _kind = o.$1),
            child: Row(children: [
              Icon(_kind == o.$1 ? Icons.radio_button_checked : Icons.radio_button_off,
                  size: 20, color: _kind == o.$1 ? RideUi.accent(ctx) : RideUi.muted(ctx)),
              const SizedBox(width: 10),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(o.$2.tr, style: RideUi.body(ctx, size: 14, weight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(o.$3.tr, style: RideUi.caption(ctx, size: 12)),
              ])),
            ]),
          ),
        ),
      const SizedBox(height: 4),
      TextField(
        controller: _note,
        maxLength: 500,
        maxLines: 2,
        decoration: InputDecoration(
          hintText: 'Add a note (optional)'.tr,
          isDense: true,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      const SizedBox(height: 8),
      PrimaryRideButton(
        key: const ValueKey('issue-send'),
        onPressed: () => Navigator.pop(ctx, (kind: _kind, note: _note.text.trim())),
        label: 'Send to Gora'.tr,
      ),
    ])),
  );
}

/// Up to three friends to split the fare with. Pops the people to send
/// ({name, phone}), or null when the rider backs out. Owns its text
/// controllers, and disposes them — the old sheet never did.
class _SplitFareSheet extends StatefulWidget {
  final num fare;
  // The rider's own number: a split is with other people.
  final String? ownPhone;
  final Widget Function() handle;
  final Widget Function(String title, String subtitle) header;
  final InputDecoration Function(String label, IconData icon) field;
  const _SplitFareSheet({required this.fare, this.ownPhone, required this.handle, required this.header, required this.field});
  @override
  State<_SplitFareSheet> createState() => _SplitFareSheetState();
}

class _SplitFareSheetState extends State<_SplitFareSheet> {
  final _fields = <({TextEditingController name, TextEditingController phone})>[
    (name: TextEditingController(), phone: TextEditingController()),
  ];

  @override
  void dispose() {
    for (final f in _fields) {
      f.name.dispose();
      f.phone.dispose();
    }
    super.dispose();
  }

  void _remove(int i) {
    final f = _fields[i];
    setState(() => _fields.removeAt(i));
    // Disposed once the row's text fields have let go of them.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      f.name.dispose();
      f.phone.dispose();
    });
  }

  // Why the list cannot be sent as it is, or null.
  String? _error;

  void _submit() {
    final contacts = _fields
        .where((f) => f.phone.text.trim().isNotEmpty)
        .map((f) => {'name': f.name.text.trim().isEmpty ? 'Friend' : f.name.text.trim(), 'phone': f.phone.text.trim()})
        .toList();
    // What the server refuses (400 OWN_NUMBER / DUPLICATE_NUMBER) is said
    // here, before anything is sent.
    final problem = splitContactsProblem(contacts.map((c) => c['phone']!).toList(), ownPhone: widget.ownPhone);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    Navigator.pop(context, contacts);
  }

  @override
  Widget build(BuildContext ctx) {
    final fare = widget.fare;
    final people = _fields.length + 1;
    final each = fare / people;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          widget.handle(),
          widget.header('Split this fare'.tr,
              "{fare} split {n} ways — {each} each, from each person's own Gora wallet.".trf({
                'fare': '₹${fare.toStringAsFixed(0)}',
                'n': people,
                'each': '₹${each.toStringAsFixed(0)}',
              })),
          const SizedBox(height: 20),
          for (int i = 0; i < _fields.length; i++) ...[
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Column(children: [
                TextField(controller: _fields[i].name, decoration: widget.field('Name'.tr, Icons.person_outline)),
                const SizedBox(height: 10),
                TextField(controller: _fields[i].phone, keyboardType: TextInputType.phone,
                    decoration: widget.field('Phone number'.tr, Icons.phone_outlined)),
              ])),
              if (_fields.length > 1)
                IconButton(
                  icon: Icon(Icons.close_rounded, color: RideUi.muted(ctx), size: 20),
                  onPressed: () => _remove(i),
                ),
            ]),
            const SizedBox(height: 14),
          ],
          if (_fields.length < 3)
            TextButton.icon(
              onPressed: () => setState(
                  () => _fields.add((name: TextEditingController(), phone: TextEditingController()))),
              icon: const Icon(Icons.add_circle_outline, size: 18),
              label: Text('Add another friend'.tr),
              style: TextButton.styleFrom(foregroundColor: RideUi.accent(ctx)),
            ),
          if (_error != null) ...[
            Text(_error!, key: const ValueKey('split-error'),
                style: const TextStyle(color: Color(0xFFD32F2F), fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
          ],
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _submit,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primaryBlue,
                padding: const EdgeInsets.symmetric(vertical: 15),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: Text('Split fare'.tr, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15.5)),
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: TextButton(onPressed: () => Navigator.pop(ctx), child: Text('Cancel'.tr)),
          ),
        ]),
      ),
    );
  }
}

/// The last 10 digits of [phone], as the server compares numbers.
String _last10(String phone) {
  final d = phone.replaceAll(RegExp(r'\D'), '');
  return d.length <= 10 ? d : d.substring(d.length - 10);
}

/// Why a split with [phones] would be refused, in the app's language, or
/// null: the rider's own number ([ownPhone]) or one number twice — the
/// server's OWN_NUMBER / DUPLICATE_NUMBER, compared on the last 10 digits.
@visibleForTesting
String? splitContactsProblem(List<String> phones, {String? ownPhone}) {
  final nums = phones.map(_last10).toList();
  final mine = ownPhone == null ? '' : _last10(ownPhone);
  if (mine.isNotEmpty && nums.contains(mine)) return "You can't split a ride with your own number.".tr;
  if (nums.toSet().length != nums.length) return 'The same number is added more than once.'.tr;
  return null;
}

/// Closer than this, two points are framed at a fixed street-level zoom
/// instead of fitted: fitting bounds a few metres across zooms the map to its
/// maximum — a plain grey road with no car or pin in view — which is exactly
/// what a rider saw when the driver was at the pickup ("Arriving now").
const double kFrameMinSpanMeters = 300;
const double kFrameCloseZoom = 16;

/// Driver and where they are heading, in one frame. Close together, centres on
/// the destination (the pickup, while the driver is coming) at street level.
@visibleForTesting
CameraUpdate frameDriverAndTarget(LatLng driver, LatLng target, {double padding = 64}) {
  if (polylineLengthMeters([driver, target]) < kFrameMinSpanMeters) {
    return CameraUpdate.newLatLngZoom(target, kFrameCloseZoom);
  }
  return CameraUpdate.newLatLngBounds(boundsFromPoints([driver, target])!, padding);
}

/// A route's one-time fit, with the same floor for a route only metres long.
@visibleForTesting
CameraUpdate? frameRoute(List<LatLng> pts, {double padding = 56}) {
  final b = boundsFromPoints(pts);
  if (b == null) return null;
  if (polylineLengthMeters([b.southwest, b.northeast]) < kFrameMinSpanMeters) {
    return CameraUpdate.newLatLngZoom(pts.last, kFrameCloseZoom);
  }
  return CameraUpdate.newLatLngBounds(b, padding);
}

/// The driver's live extension request on a rental or a hire, or null.
/// GET /rides/{id} returns the stored request as it is, so one past its
/// `expiresAt` is ignored here as the server ignores it.
Map<String, dynamic>? pendingExtensionOf(Map<String, dynamic> r, {DateTime? now}) {
  final p = r['pendingExtension'];
  if (p is! Map) return null;
  if ((r['status'] ?? '') != 'ongoing') return null;
  final svc = (r['service'] ?? '').toString();
  if (svc != 'rental' && svc != 'hire_driver') return null;
  final exp = DateTime.tryParse('${p['expiresAt'] ?? ''}');
  if (exp != null && exp.isBefore(now ?? DateTime.now())) return null;
  final hours = p['hours'];
  if (hours is! num || hours <= 0) return null;
  return Map<String, dynamic>.from(p);
}
