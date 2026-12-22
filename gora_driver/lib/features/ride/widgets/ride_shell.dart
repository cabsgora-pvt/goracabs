import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/rendering.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' show LatLng;
import '../../../core/constants/app_colors.dart';
import '../../../l10n/l10n.dart';
import '../../../services/device_channel.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_ping.dart';
import '../../../services/location_service.dart';
import '../../../services/ride_location_watch.dart';
import '../../../utils/ride_code.dart';
import '../../../utils/call_util.dart';
import '../../../models/models.dart';
import '../../../widgets/captain_ui/cap_tokens.dart';
import '../../../widgets/ride_location_banner.dart';
import '../../../widgets/status_banners.dart' show MockLocationBanner, NoInternetBanner;
import '../logic/chat_block.dart';
import '../logic/share_location.dart';
import '../pages/emergency_actions_page.dart';
import '../pages/ride_chat_page.dart';
import 'lower_tier_chip.dart';
import 'ride_details_sheet.dart' show paymentModeLabel;
import 'safety_check_prompt.dart';
import 'nav_engine.dart';
import 'nav_map.dart';

// ─────────────────────────────────────────────────────────────────────────────
// One on-ride layout for every service.
//
// Taxi and outstation had a full-screen navigation map with the job in a sheet
// over it. Rental, hire and parcel each had their own app bar, a 210px map card
// in a scrolling form, and an SOS button in a different corner — and none of the
// three could call or message the customer at all. A driver switching between
// services met a different screen, with its controls in different places, for
// what is the same job: drive there, deal with this person, do the next thing.
//
//   ┌──────────────────────────────┐
//   │ PHASE                   SOS  │  top bar
//   │     turn-by-turn map     ⌖   │  three map buttons, bottom right:
//   │                          ⤢   │  recenter, overview, voice
//   │                          🔊  │
//   ├──────────────────────────────┤
//   │ ═══  status strip            │  always visible
//   │ (o) Contact name, in full    │  ┐ scroll together; tap the handle
//   │     ★4.8 · Rider ₹250  ☎ 💬  │  │ to fold the details away
//   │ [▶ Go to Pickup][≡][✕]       │  │ Go to · Ride details · Cancel
//   │ … service details …          │  ┘
//   │ [ primary action ]           │  always visible
//   └──────────────────────────────┘
//
// The same structure before and after the ride starts: only the content
// changes (the drop for the pickup, the end swipe for the OTP, no cancel).
//
// The sheet is measured, and the map is told its height, so the map buttons
// and the camera's centre sit in the part of the map the driver can see.
// ─────────────────────────────────────────────────────────────────────────────

/// How often an open ride screen checks for new rider messages (the chat
/// screen itself polls every 3 s while it is open; this only feeds the badge).
const chatBadgePollEvery = Duration(seconds: 10);

/// How often an open ride screen re-reads its ride while the app is on
/// screen. A rider (or support) cancelling used to go unnoticed until the
/// driver swiped something — they drove on to a pickup nobody was waiting
/// at — and a rider switching to cash or online was never seen at all.
const rideStatusPollEvery = Duration(seconds: 5);

/// How often an open ride screen sends the driver's position while the app
/// is on screen (the home screen's ping is every 15 s; the rider's map of the
/// car jumped). Minimised, the online service's own cadence carries on.
const tripLocationEvery = Duration(seconds: 5);

/// The title of the "ride cancelled" notice for a ride the server reports
/// cancelled: by the rider, by support (admin / system), or just cancelled.
/// English; shown through `.tr`.
String rideCancelledTitle(Map<String, dynamic> ride) => switch ((ride['cancelledBy'] ?? '').toString()) {
      'rider' => 'Rider cancelled this ride',
      'admin' || 'system' => 'Ride cancelled by Gora support',
      _ => 'Ride cancelled',
    };

/// The payment mode in the server's ride [doc] when it differs from
/// [current] (the rider switched cash / online), else null.
String? changedPaymentMode(Map<String, dynamic> doc, String current) {
  final m = (doc['paymentMode'] ?? '').toString();
  return m.isEmpty || m == current ? null : m;
}

/// Tells the driver the rider now pays by [mode].
void showPaymentModeChanged(BuildContext context, String mode) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    key: const ValueKey('payment-mode-changed'),
    content: Text('Payment changed: {mode}'.trf({'mode': paymentModeLabel(mode).tr})),
    duration: const Duration(seconds: 6),
  ));
}

/// What the driver was credited for the cancellation (the fee less Gora's
/// commission), or 0 — cancellationDriverCredit on the ride.
num cancelCreditOf(Map<String, dynamic> ride) {
  final v = ride['cancellationDriverCredit'];
  final n = v is num ? v : num.tryParse('${v ?? ''}') ?? 0;
  return n > 0 ? n : 0;
}

/// Messages in a ride's chat that the rider (not this driver) sent.
int riderMessageCount(Iterable<Object?> messages) => messages
    .where((m) => m is Map && m['sender'] != null && m['sender'] != 'driver')
    .length;

/// Who the driver is dealing with right now — the rider, or for a parcel the
/// sender and then the receiver.
class RideContact {
  final String name;
  final String phone;
  /// What they are to this job: "Rider", "Sender", "Receiver".
  final String role;
  final String picUrl;
  /// Set when the rider booked this ride for someone else: the rider's name,
  /// shown as a small "Booked by …" line under the passenger.
  final String bookedBy;
  /// The rider's rating (0: none yet — not shown).
  final double rating;
  const RideContact({required this.name, this.phone = '', this.role = '', this.picUrl = '', this.bookedBy = '',
      this.rating = 0});

  /// The person the driver meets on [r]. For a trip booked for someone else
  /// that is the passenger: their name, their phone (falling back to the
  /// rider's), role "Passenger" and the booker on a line below. Otherwise the
  /// rider, as before.
  factory RideContact.forRide(RideRequestModel r, {String role = 'Rider'}) => r.isForOther
      ? RideContact(name: r.travellerName, phone: r.callPhone, role: 'Passenger', bookedBy: r.userName,
          rating: r.riderRating)
      : RideContact(name: r.userName, phone: r.userPhone, role: role, picUrl: r.userProfilePicUrl,
          rating: r.riderRating);
}

/// The number the call button in the chat's bar rings: the contact's, when
/// the chat is with them. Not when the one to meet is someone else — a
/// passenger booked for, a parcel's receiver — since the chat is always with
/// the customer who booked; the ride screen's own button calls the contact.
String chatCallPhone(RideContact c, String chatWith) =>
    c.bookedBy.isEmpty && c.name.trim() == chatWith.trim() ? c.phone.trim() : '';

class RideShell extends StatefulWidget {
  /// How many ride screens are open right now. While one is, the home screen's
  /// request poller does not open the request page on top of the ride.
  static int _open = 0;
  static bool get tripOpen => _open > 0;
  /// Turns true when the first ride screen opens and false when the last one
  /// closes, so home can refresh its "ride in progress" banner at once.
  static final ValueNotifier<bool> openNotifier = ValueNotifier(false);
  /// Tests: pretend [n] ride screens are open (no map, no shell).
  @visibleForTesting
  static void debugSetOpen(int n) {
    _open = n;
    openNotifier.value = n > 0;
  }

  final String rideId;
  final String vehicleType;
  /// The vehicle type the rider booked, as sent ('' if unknown). When it is
  /// not the driver's own (a Prime SUV driver on a Cab ride) the sheet says
  /// "Cab ride · lower tier": the fare is that tier's.
  final String rideVehicleType;
  final NavLeg leg;
  final String? fallbackPolyline;
  final VoidCallback? onArrived;
  final ValueChanged<NavStep>? onTollRoad;
  final ValueChanged<LatLng>? onPosition;

  /// Short, upper-case state for the top bar — "TO PICKUP", "ON RENTAL".
  final String phase;
  final Widget status;
  final RideContact contact;

  /// In-app chat is always with the customer who booked, whoever [contact] is.
  final String chatWith;
  final Widget? contactTrailing;

  /// Service detail. Scrolls, and folds away when the driver wants the map.
  final List<Widget> details;

  /// The next thing to do. Always visible, never scrolled out of reach.
  final List<Widget> actions;

  /// Pinned at the top of the sheet, above the job's state (batch D11: the
  /// next-ride request during a trip). Null: nothing.
  final Widget? banner;

  /// Opens everything about the ride in one sheet; shows a "Ride details"
  /// button under the contact. Null: no button.
  final VoidCallback? onRideDetails;

  /// The driver cancels (before the ride starts); shows a "Cancel ride"
  /// button beside "Ride details". Null: no button.
  final VoidCallback? onCancelRide;

  /// The trip is under way — the rider (or the parcel) is on board and there is
  /// a destination to drive to. The details fold away so the map, with the turn
  /// ahead, gets the screen; the handle still opens them. Before, the sheet
  /// stayed open over all but the top 170pt of the map for the whole drive.
  final bool driving;

  /// False while the job has no place to drive to right now — a rental or hire
  /// under way (the customer directs), or any job being finished. The map then
  /// shows only the driver: no route, no "You have reached …" banner and no
  /// "Navigate to …" button pointing back at a pickup already left behind.
  final bool hasDestination;

  const RideShell({
    super.key,
    required this.rideId,
    required this.leg,
    required this.phase,
    required this.status,
    required this.contact,
    required this.chatWith,
    this.banner,
    this.vehicleType = '',
    this.rideVehicleType = '',
    this.fallbackPolyline,
    this.onArrived,
    this.onTollRoad,
    this.onPosition,
    this.contactTrailing,
    this.details = const [],
    this.actions = const [],
    this.driving = false,
    this.hasDestination = true,
    this.onRideDetails,
    this.onCancelRide,
    this.onRideUpdate,
  });

  /// The ride as the server has it, after each check (every
  /// [rideStatusPollEvery] while on screen) — for the payment mode, which the
  /// rider can change while the ride is open. Not called for a cancelled ride:
  /// the shell itself tells the driver and closes the trip.
  final ValueChanged<Map<String, dynamic>>? onRideUpdate;

  @override
  State<RideShell> createState() => _RideShellState();
}

class _RideShellState extends State<RideShell> with WidgetsBindingObserver {
  /// Rider messages the driver has seen, per ride: survives the trip screen
  /// being replaced by the next service screen of the same ride.
  static final Map<String, int> _seenByRide = {};

  Timer? _chatPoll;
  Timer? _statusPoll;
  Timer? _locationPing;
  bool _statusBusy = false;
  bool _pingBusy = false;
  bool _cancelled = false;
  /// Rides whose "cancelled" notice is up or was shown: the trip screen can be
  /// two shells for a moment (one service screen replacing another).
  static final Set<String> _cancelNoticeFor = {};
  bool _chatOpen = false;
  int _riderMessages = 0;
  // "Go to Pickup" in the sheet hands navigation over through the map, which
  // silences its own voice while Google Maps speaks.
  final NavMapController _nav = NavMapController();

  int get _unread => (_riderMessages - (_seenByRide[widget.rideId] ?? 0)).clamp(0, 999);

  /// The ride's open safety check ("Are you OK?"), from the status read.
  Map<String, String>? _safetyCheck;
  bool _safetyBusy = false;
  /// Checks answered here: hidden even while the server still lists them
  /// (a poll in flight), and across the shells of one ride.
  static final Set<String> _safetyAnswered = {};

  // A first guess until the sheet has been measured, close to its usual height
  // so the map controls do not visibly jump on the first frame.
  double _sheetHeight = 300;
  // Folded while driving — including a trip reopened mid-drive.
  late bool _detailsOpen = !widget.driving;

  @override
  void initState() {
    super.initState();
    // The display stays on for the whole trip — a driver following the map
    // should not have to tap a dimmed screen awake at every junction.
    if (RideShell._open == 0) unawaited(DeviceChannel.keepScreenOn(true));
    RideShell._open++;
    RideShell.openNotifier.value = true;
    // Item 15: location switched off or its permission taken away during the
    // ride — a warning that stays until it is fixed.
    RideLocationWatch.start();
    WidgetsBinding.instance.addObserver(this);
    _chatPoll = Timer.periodic(chatBadgePollEvery, (_) => _checkMessages());
    _statusPoll = Timer.periodic(rideStatusPollEvery, (_) => _checkStatus());
    _locationPing = Timer.periodic(tripLocationEvery, (_) => _pingLocation());
  }

  static bool get _inFront {
    final st = WidgetsBinding.instance.lifecycleState;
    return st == null || st == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back in front: the ride as it is now, not up to 5 s later — and the
    // location as it is now (back from Settings, the warning goes at once).
    if (state == AppLifecycleState.resumed) {
      unawaited(_checkStatus());
      unawaited(RideLocationWatch.check());
    }
  }

  /// One look at the ride's status (lite: without the chat). Only while the
  /// app is on screen; minimised, nothing is polled from here.
  Future<void> _checkStatus() async {
    if (_statusBusy || _cancelled || !mounted || widget.rideId.isEmpty || !_inFront) return;
    _statusBusy = true;
    try {
      final res = await DriverApiService.getRideLite(widget.rideId);
      if (!mounted || _cancelled || res['error'] != null) return;
      if ((res['status'] ?? '').toString() == 'cancelled') {
        // The driver's own cancel closes the screen by itself.
        if ((res['cancelledBy'] ?? '').toString() == 'driver') return;
        await _rideCancelled(res);
        return;
      }
      final check = openSafetyCheckOf(res);
      if (check?['id'] != _safetyCheck?['id']) setState(() => _safetyCheck = check);
      widget.onRideUpdate?.call(res);
    } catch (_) {
      // A network blip: the next check tries again.
    } finally {
      _statusBusy = false;
    }
  }

  /// The ride was cancelled under the driver: say who cancelled it (and any
  /// cancellation fee credited to them), then back to home.
  Future<void> _rideCancelled(Map<String, dynamic> ride) async {
    _cancelled = true;
    _statusPoll?.cancel();
    _locationPing?.cancel();
    if (!_cancelNoticeFor.add(widget.rideId)) return;
    final nav = Navigator.of(context);
    final credit = cancelCreditOf(ride);
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (d) => AlertDialog(
        key: const ValueKey('ride-cancelled-dialog'),
        title: Text(rideCancelledTitle(ride).tr),
        content: Text(credit > 0
            ? 'A cancellation fee of ₹{amount} has been added to your wallet.'.trf({'amount': credit.round()})
            : 'You can take your next ride now.'.tr),
        actions: [
          FilledButton(
            key: const ValueKey('ride-cancelled-ok'),
            onPressed: () => Navigator.pop(d),
            child: Text('OK'.tr),
          ),
        ],
      ),
    );
    _cancelNoticeFor.remove(widget.rideId);
    // Every screen of the ride goes (the chat, details …): home is next.
    if (nav.mounted) nav.popUntil((r) => r.isFirst);
  }

  /// The driver's position every [tripLocationEvery] while the trip is on
  /// screen. Silent: never a permission dialog or a settings screen.
  Future<void> _pingLocation() async {
    if (_cancelled || !mounted || !_inFront) return;
    // Item 15: the permission has no stream to follow — looked at here.
    unawaited(RideLocationWatch.check());
    if (_pingBusy) return;
    _pingBusy = true;
    try {
      await pushFreshLocation(await LocationService.fixForPing());
    } catch (_) {
    } finally {
      _pingBusy = false;
    }
  }

  @override
  void dispose() {
    _chatPoll?.cancel();
    _statusPoll?.cancel();
    _locationPing?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    RideLocationWatch.stop();
    RideShell._open--;
    if (RideShell._open == 0) {
      unawaited(DeviceChannel.keepScreenOn(false));
      RideShell.openNotifier.value = false;
    }
    super.dispose();
  }

  /// One look at the ride's chat. A new rider message beeps once and shows on
  /// the badge. Not while the chat itself is open (it polls), nor in the
  /// background.
  Future<void> _checkMessages() async {
    if (_chatOpen || !mounted || widget.rideId.isEmpty) return;
    final st = WidgetsBinding.instance.lifecycleState;
    if (st != null && st != AppLifecycleState.resumed) return;
    try {
      final res = await DriverApiService.getRideMessages(widget.rideId);
      if (res['error'] != null || !mounted || _chatOpen) return;
      final n = riderMessageCount((res['messages'] as List?) ?? const []);
      // Messages blocked for this ride (C3, the chat's ⋮ menu): no beep, no
      // count — they are taken as seen.
      if (await ChatBlock.isBlocked(widget.rideId)) {
        if (!mounted) return;
        setState(() {
          _riderMessages = n;
          _seenByRide[widget.rideId] = n;
        });
        return;
      }
      if (n > _riderMessages && n > (_seenByRide[widget.rideId] ?? 0)) unawaited(DeviceChannel.beep());
      if (n != _riderMessages) setState(() => _riderMessages = n);
    } catch (_) {}
  }

  @override
  void didUpdateWidget(covariant RideShell old) {
    super.didUpdateWidget(old);
    // Setting off (the OTP just went in): hand the screen to the map.
    if (widget.driving && !old.driving) _detailsOpen = false;
  }

  void _onSheetSize(Size size) {
    if (!mounted || (size.height - _sheetHeight).abs() < 1) return;
    setState(() => _sheetHeight = size.height);
  }

  String get _chatPhone => chatCallPhone(widget.contact, widget.chatWith);

  Future<void> _openChat() async {
    _chatOpen = true;
    setState(() => _seenByRide[widget.rideId] = _riderMessages);
    await Navigator.push(context, MaterialPageRoute(
        builder: (_) => RideChatPage(
            rideId: widget.rideId,
            otherName: widget.chatWith,
            // The call in the chat's bar rings the person the chat is with:
            // not shown when the one to meet is someone else (a passenger
            // booked for, a parcel's receiver) — the ride screen calls them.
            phone: _chatPhone)));
    if (!mounted) return;
    // Everything up to now was on screen: read it again as the new baseline.
    try {
      final res = await DriverApiService.getRideMessages(widget.rideId);
      if (res['error'] == null) _riderMessages = riderMessageCount((res['messages'] as List?) ?? const []);
    } catch (_) {}
    if (!mounted) return;
    setState(() => _seenByRide[widget.rideId] = _riderMessages);
    _chatOpen = false;
  }

  void _openSos() => Navigator.push(context, MaterialPageRoute(
      builder: (_) => EmergencyActionsPage(rideId: widget.rideId)));

  /// The driver's answer to "Are you OK?". "SOS" opens SOS at once — the
  /// answer goes out alongside, and SOS never waits on it.
  Future<void> _answerSafetyCheck(String checkId, String answer) async {
    if (_safetyBusy) return;
    if (answer == 'help') {
      setState(() => _safetyAnswered.add(checkId));
      unawaited(DriverApiService.answerRideCheck(widget.rideId, checkId, 'help')
          .catchError((_) => <String, dynamic>{}));
      _openSos();
      return;
    }
    setState(() => _safetyBusy = true);
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.answerRideCheck(widget.rideId, checkId, answer);
    } catch (_) {
      res = {'error': 'offline'};
    }
    if (!mounted) return;
    final ok = res['error'] == null || res['code'] == 'CHECK_NOT_FOUND';
    setState(() {
      _safetyBusy = false;
      if (ok) _safetyAnswered.add(checkId);
    });
    if (!ok) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Could not send. Check your connection.'.tr)));
    }
  }

  /// "Are you OK?" under the top row, while the driver has one to answer.
  Widget? _safetyPrompt() {
    final c = _safetyCheck;
    if (c == null || _safetyAnswered.contains(c['id'])) return null;
    final id = c['id']!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      child: SafetyCheckPrompt(
        kind: c['kind'] ?? '',
        busy: _safetyBusy,
        onOk: () => _answerSafetyCheck(id, 'ok'),
        onSos: () => _answerSafetyCheck(id, 'help'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final topBar = media.padding.top + 56;
    // The sheet may take most of the screen, but always leaves enough map for
    // the manoeuvre banner and the driver's own position to stay visible.
    final maxSheet = (media.size.height - topBar - 170).clamp(220.0, double.infinity);

    return Scaffold(
      backgroundColor: AppColors.background,
      // The sheet is the Scaffold's bottom bar, with the map extended behind it.
      // As a plain overlay in the body, every snackbar was drawn ON TOP of the
      // sheet — so "Could not finish, swipe again" sat over the very swipe it
      // asked for, for six seconds. The Scaffold lifts snackbars above its
      // bottom bar, for every screen and every message, with no per-call setup.
      extendBody: true,
      body: Stack(children: [
        Positioned.fill(
          child: NavMapPanel(
            vehicleType: widget.vehicleType,
            // Same label (the map's marker glyph keys off it) but no target, so
            // no route, no arrival geofence and no hand-off button.
            leg: widget.hasDestination
                ? widget.leg
                : NavLeg(label: widget.leg.label, destLat: null, destLng: null),
            showHeader: widget.hasDestination,
            fallbackPolyline: widget.fallbackPolyline,
            height: media.size.height,
            topInset: topBar + 8,
            bottomInset: _sheetHeight + 10,
            onArrived: widget.hasDestination ? widget.onArrived : null,
            onTollRoad: widget.onTollRoad,
            onPosition: widget.onPosition,
            controller: _nav,
            // "You have reached …" once per ride and leg, however often the
            // ride screen is opened again.
            noticeScope: widget.rideId,
          ),
        ),
        Positioned(
          top: 0, left: 0, right: 0,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _topBar(media.padding.top),
            // Item 15: location off / not allowed — the rider cannot follow.
            const RideLocationBanner(),
            // Fix 9 / C7: no internet, or the position refused as fake —
            // under the top row, over the map.
            const NoInternetBanner(padding: EdgeInsets.fromLTRB(14, 0, 14, 8)),
            const MockLocationBanner(padding: EdgeInsets.fromLTRB(14, 0, 14, 8)),
            // The server's safety check: a long stop or off the route.
            if (_safetyPrompt() case final prompt?) prompt,
          ]),
        ),
      ]),
      bottomNavigationBar: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxSheet),
        child: _MeasureSize(onChange: _onSheetSize, child: _sheet(media.padding.bottom)),
      ),
    );
  }

  // Floating over the map, Uber-style: the phase pill on the left and the SOS
  // at the far right — no solid bar hiding the top of the map. The pill takes
  // the free width (and ellipsises on a narrow phone), so SOS stays in the
  // corner, clear of "TO PICKUP" and above the route card's ETA.
  Widget _topBar(double safeTop) => Padding(
    padding: EdgeInsets.only(top: safeTop + 8, left: 14, right: 14, bottom: 8),
    child: Row(children: [
      Expanded(
        child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Material(
          color: AppColors.white,
          elevation: 3,
          shadowColor: Colors.black38,
          borderRadius: BorderRadius.circular(24),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 9, height: 9,
                decoration: const BoxDecoration(color: AppColors.green, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Flexible(child: Text(widget.phase,
                key: const Key('trip-phase-chip'),
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w900, letterSpacing: 0.3,
                    color: AppColors.textDark))),
            ]),
          ),
        ),
        ),
      ),
      // SOS at the far right of the top row (Uber's corner), level with the
      // phase pill: above the manoeuvre banner and the route card, so it never
      // covers the ETA (in the map's button column it sat on the route card
      // whenever the banner was shown).
      const SizedBox(width: 12),
      // Batch D7: the live-tracking link of this trip + the current spot.
      Material(
        key: const Key('trip-share-location'),
        color: AppColors.white,
        elevation: 4,
        shadowColor: Colors.black38,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: () => shareMyLocation(context, rideId: widget.rideId),
          child: Tooltip(
            message: 'Share live location'.tr,
            child: SizedBox(width: 44, height: 44,
              child: Icon(Icons.share_location_rounded, size: 22, color: Cap.accent)),
          ),
        ),
      ),
      const SizedBox(width: 10),
      _sosButton(),
    ]),
  );

  /// Red, 48 pt, at the right end of the top row.
  Widget _sosButton() => Semantics(
    button: true,
    label: 'Emergency SOS'.tr,
    excludeSemantics: true,
    child: Material(
      key: const Key('trip-sos'),
      color: AppColors.red,
      elevation: 4,
      shadowColor: Colors.black38,
      shape: const CircleBorder(side: BorderSide(color: Colors.white, width: 2)),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: _openSos,
        child: const SizedBox(
          width: 48, height: 48,
          child: Center(
            child: Text('SOS', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w900,
              fontSize: 13, letterSpacing: 0.5)),
          ),
        ),
      ),
    ),
  );

  Widget _sheet(double safeBottom) => Container(
    padding: EdgeInsets.fromLTRB(16, 6, 16, 12 + safeBottom),
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.14), blurRadius: 18, offset: const Offset(0, -4))],
    ),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      // The handle folds the details away, giving the map back to the driver.
      Semantics(
        button: true,
        label: _detailsOpen ? 'Hide ride details'.tr : 'Show ride details'.tr,
        excludeSemantics: true,
        child: InkWell(
          onTap: widget.details.isEmpty ? null : () => setState(() => _detailsOpen = !_detailsOpen),
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: 72, height: 20,
            child: Center(child: Container(width: 40, height: 4,
              decoration: BoxDecoration(color: AppColors.textGrey.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(2)))),
          ),
        ),
      ),
      const SizedBox(height: 4),
      if (widget.banner != null) widget.banner!,
      // Pinned: the job's state and the next action. Everything between them
      // shares one scroll area, so however much a service has to show — and
      // however small the phone or large the text — the sheet scrolls instead
      // of overflowing, and neither the state nor the action is ever pushed off.
      widget.status,
      Flexible(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(top: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _contactRow(),
            if (_canNavigate || widget.onRideDetails != null || widget.onCancelRide != null) ...[
              const SizedBox(height: 12),
              _actionBar(),
            ],
            // The ride code (rider app: "Ride ID #…", admin search): what the
            // captain reads out to support or the rider. Tap to copy.
            if (widget.rideId.trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              _rideCodeRow(),
            ],
            if (lowerTierRideLabel(widget.rideVehicleType, ownVehicleTypeOf(context)) case final tier?) ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: LowerTierChip(tier, key: const Key('trip-lower-tier')),
              ),
            ],
            if (_detailsOpen && widget.details.isNotEmpty) ...[
              const SizedBox(height: 12),
              ...widget.details,
            ],
          ]),
        ),
      ),
      if (widget.actions.isNotEmpty) ...[
        const SizedBox(height: 12),
        ...widget.actions,
      ],
    ]),
  );

  /// The rider (or sender, receiver, customer): the name in full, up to two
  /// lines, with the rating, role and fare under it and call / chat beside
  /// that second line.
  ///
  /// Call and chat used to share the name's row with the fare: at 320 pt the
  /// name had about 60 pt left, so "Chandrashekhar Balasubramanian" read as
  /// "Chandr…". Under the name they take no width from it.
  Widget _contactRow() {
    final c = widget.contact;
    final initial = c.name.trim().isNotEmpty ? c.name.trim()[0].toUpperCase() : '?';
    return Row(key: const Key('trip-contact'), crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.only(top: 2),
        child: CircleAvatar(
          radius: 22,
          backgroundColor: AppColors.cardBg,
          backgroundImage: c.picUrl.isNotEmpty ? NetworkImage(c.picUrl) : null,
          child: c.picUrl.isEmpty
              ? Text(initial, style: TextStyle(color: AppColors.textDark, fontWeight: FontWeight.w800, fontSize: 17))
              : null,
        ),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(c.name,
            key: const Key('trip-contact-name'),
            maxLines: 2, softWrap: true, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, height: 1.2, color: AppColors.textDark)),
          const SizedBox(height: 4),
          Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Expanded(
              child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (c.role.isNotEmpty || c.rating > 0) _contactMeta(c),
                // A six-figure fare shrinks rather than pushing anything off a
                // 320 pt screen.
                if (widget.contactTrailing != null)
                  FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: widget.contactTrailing!),
              ]),
            ),
            const SizedBox(width: 8),
            if (c.phone.trim().isNotEmpty) ...[
              _roundAction(
                key: const Key('trip-call'),
                icon: Icons.call_rounded,
                color: AppColors.green,
                tooltip: c.role.isEmpty ? 'Call'.tr : 'Call {who}'.trf({'who': c.role.tr.toLowerCase()}),
                onTap: () => dialPhone(c.phone, context: context),
              ),
              const SizedBox(width: 8),
            ],
            _roundAction(
              key: const Key('trip-chat'),
              icon: Icons.chat_bubble_outline_rounded,
              color: AppColors.textDark,
              tooltip: 'Message rider'.tr,
              onTap: _openChat,
              badge: _unread,
            ),
          ]),
          if (c.bookedBy.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text('Booked by {name}'.trf({'name': c.bookedBy.trim()}),
                key: const Key('contact-booked-by'),
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: AppColors.primaryInk)),
            ),
        ]),
      ),
    ]);
  }

  /// "★ 4.8 · Rider".
  Widget _contactMeta(RideContact c) => Row(mainAxisSize: MainAxisSize.min, children: [
    if (c.rating > 0) ...[
      const Icon(Icons.star_rounded, size: 15, color: Color(0xFFFFB300)),
      const SizedBox(width: 2),
      Text(c.rating.toStringAsFixed(1),
        key: const Key('contact-rating'),
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: AppColors.textDark)),
      if (c.role.isNotEmpty)
        Text('  ·  ', style: TextStyle(fontSize: 12.5, color: AppColors.textGrey)),
    ],
    if (c.role.isNotEmpty)
      Flexible(
        child: Text(c.role.tr,
          maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: AppColors.textGrey)),
      ),
  ]);

  /// Somewhere to drive to right now, so "Go to …" has a target.
  Widget _rideCodeRow() {
    final code = rideCode(widget.rideId);
    return Align(
      alignment: Alignment.centerLeft,
      child: InkWell(
        key: const Key('trip-ride-code'),
        borderRadius: BorderRadius.circular(8),
        onTap: () {
          Clipboard.setData(ClipboardData(text: code));
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text('Ride code copied'.tr), duration: const Duration(seconds: 2)));
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.tag_rounded, size: 15, color: Cap.muted),
            const SizedBox(width: 4),
            Text('Ride code {code}'.trf({'code': code}), style: Cap.caption(size: 12).copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(width: 4),
            Icon(Icons.copy_rounded, size: 13, color: Cap.muted),
          ]),
        ),
      ),
    );
  }

  bool get _canNavigate => widget.hasDestination && widget.leg.isValid;

  /// One bar under the contact: "Go to Pickup" (Google Maps turn-by-turn to
  /// the current leg) leads; "Ride details" and, before the ride starts,
  /// "Cancel ride" sit beside it as compact buttons. The same bar after the
  /// start — "Go to Drop", details, no cancel — so the screen keeps its shape.
  ///
  /// "Go to Pickup" was a full-width bar floating over the bottom of the map,
  /// apart from the other two and on top of the road the driver was watching.
  Widget _actionBar() {
    final go = _canNavigate;
    final details = widget.onRideDetails;
    final cancel = widget.onCancelRide;
    // Without "Go to …" the other two share the bar instead of sitting small
    // at one end of it.
    final expand = !go;
    return Row(key: const Key('trip-action-bar'), children: [
      if (go) Expanded(child: _goButton()),
      if (details != null) ...[
        if (go) const SizedBox(width: 8),
        _barTile(key: const Key('trip-ride-details'), icon: Icons.receipt_long_rounded, label: 'Ride details'.tr,
            color: Cap.accent, onTap: details, expand: expand),
      ],
      if (cancel != null) ...[
        if (go || details != null) const SizedBox(width: 8),
        _barTile(key: const Key('trip-cancel-ride'), icon: Icons.close_rounded, label: 'Cancel ride'.tr,
            color: AppColors.red, onTap: cancel, expand: expand),
      ],
    ]);
  }

  // Smaller (client ask, Dec 2026: "direction wala chhota karo"): 44, was 52.
  static const double _barHeight = 44;

  Widget _goButton() {
    final label = 'Go to {place}'.trf({'place': navLegLabel(widget.leg.label)});
    return SizedBox(
      height: _barHeight,
      child: ElevatedButton(
        key: const Key('trip-go-to'),
        onPressed: () => _nav.openExternal(),
        style: ElevatedButton.styleFrom(
          backgroundColor: Cap.navy,
          foregroundColor: Colors.white,
          elevation: 0,
          shadowColor: Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          minimumSize: const Size(0, _barHeight),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
        // Shrinks to fit rather than cutting "Go to Start point" short.
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.assistant_direction_rounded, size: 18, color: Colors.white),
            const SizedBox(width: 8),
            Text(label, maxLines: 1,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: Colors.white)),
          ]),
        ),
      ),
    );
  }

  /// A compact secondary button for the bar: an icon over a short label.
  Widget _barTile({
    required Key key,
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
    bool expand = false,
  }) {
    final tile = Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Material(
        key: key,
        color: color.withValues(alpha: AppColors.dark ? 0.16 : 0.08),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: color.withValues(alpha: 0.35)),
        ),
        child: InkWell(
          customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          onTap: onTap,
          child: SizedBox(
            width: expand ? null : 72,
            height: _barHeight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                // Fits two Hindi lines in the 44 pt bar.
                Icon(icon, size: 17, color: color),
                const SizedBox(height: 1),
                Text(label,
                    maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                    style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 10.5, height: 1.15)),
              ]),
            ),
          ),
        ),
      ),
    );
    return expand ? Expanded(child: tile) : tile;
  }

  /// A 40 pt round button beside the rider's details (call, chat).
  Widget _roundAction({
    required Key key,
    required IconData icon,
    required Color color,
    required String tooltip,
    required VoidCallback onTap,
    int badge = 0,
  }) => Tooltip(
    key: key,
    message: tooltip,
    child: Stack(clipBehavior: Clip.none, children: [
      Material(
        color: AppColors.cardBg,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(width: 40, height: 40, child: Icon(icon, color: color, size: 20)),
        ),
      ),
      if (badge > 0)
        Positioned(
          top: -3, right: -3,
          child: IgnorePointer(
            child: Container(
              key: const ValueKey('chat_unread_badge'),
              constraints: const BoxConstraints(minWidth: 18),
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
              decoration: BoxDecoration(
                color: AppColors.red,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: AppColors.white, width: 1.5),
              ),
              child: Text(badge > 9 ? '9+' : '$badge', textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w900)),
            ),
          ),
        ),
    ]),
  );
}

/// Reports its child's laid-out size after each layout that changes it.
class _MeasureSize extends SingleChildRenderObjectWidget {
  final ValueChanged<Size> onChange;
  const _MeasureSize({required this.onChange, required Widget child}) : super(child: child);

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMeasureSize(onChange);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasureSize renderObject) {
    renderObject.onChange = onChange;
  }
}

class _RenderMeasureSize extends RenderProxyBox {
  ValueChanged<Size> onChange;
  Size? _last;
  _RenderMeasureSize(this.onChange);

  @override
  void performLayout() {
    super.performLayout();
    final s = child?.size ?? Size.zero;
    if (s == _last) return;
    _last = s;
    // Never setState during layout: report once the frame is done.
    WidgetsBinding.instance.addPostFrameCallback((_) => onChange(s));
  }
}
