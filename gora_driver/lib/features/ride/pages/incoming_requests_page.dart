import 'dart:async';
import 'package:flutter/material.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';
import '../../../core/constants/app_colors.dart';
import '../../../config/app_config.dart';
import '../../../l10n/l10n.dart';
import '../../../models/models.dart';
import '../../../providers/driver_provider.dart';
import '../../../services/device_channel.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_service.dart';
import '../../../services/location_ping.dart' show sendLocationNow;
import '../../../services/ride_alert_service.dart';
import '../../home/logic/feed_status.dart';
import '../../wallet/widgets/add_balance_sheet.dart';
import '../logic/accept_outcome.dart';
import '../logic/dismissed_requests.dart';
import '../logic/parcel_size.dart';
import '../logic/request_announcement.dart';
import '../widgets/lower_tier_chip.dart';
import '../widgets/voice_guide.dart';
import '../widgets/swipe_to_confirm.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../../services/session.dart';
import 'on_ride_page.dart';
import '../../../utils/when_text.dart';
export '../../../utils/when_text.dart' show scheduledWhen;

// Shows up to 5 pending ride requests at once (taxi / rental / outstation /
// parcel / hire), the newest on top, each with its own slide-to-accept and
// decline. Rejected / taken ones drop off and fresh requests fill in. A card
// whose countdown runs out is only dismissed locally (DismissedRequests) — it
// is NOT rejected on the server. Accepting one navigates to the on-ride screen
// (an advance booking for later stays off it: the other requests stay up).
//
// The home poller opens it with the feed rows it just read as the route's
// arguments, so the cards (and the ringtone) are there at once, before this
// page's own first read of the feed comes back.
class IncomingRequestsPage extends StatefulWidget {
  static const route = '/incoming-requests';
  const IncomingRequestsPage({super.key});

  /// The admin's ringtone per service, from the last driver-config read: a
  /// page opened later rings with it at once instead of waiting for the read.
  static Map<String, String> _ringtoneCache = const {};
  @visibleForTesting
  static void resetRingtoneCache() => _ringtoneCache = const {};

  /// How many request pages are open right now. The home popup is never shown
  /// while one is, and closes itself when one opens (a request must never be
  /// covered, nor wait behind an announcement).
  static int _open = 0;
  static bool get isOpen => _open > 0;
  static final ValueNotifier<bool> openNotifier = ValueNotifier(false);

  /// The service whose ringtone (and buzz) is going now; null when quiet.
  static String? _ringing;
  @visibleForTesting
  static String? get ringingFor => _ringing;

  /// Tests: pretend [n] request pages are open.
  @visibleForTesting
  static void debugSetOpen(int n) {
    _open = n;
    openNotifier.value = n > 0;
  }

  @override
  State<IncomingRequestsPage> createState() => _IncomingRequestsPageState();
}

class _IncomingRequestsPageState extends State<IncomingRequestsPage> {
  static const int _maxRequests = 5;
  List<RideRequestModel> _requests = [];
  // The feed rows as received, so an accepted ride can be reopened from them
  // merged with the contact details the accept / active-ride reply carries.
  final Map<String, Map<String, dynamic>> _raw = {};
  final Set<String> _rejectedIds = {};
  Timer? _timer;
  bool _accepting = false;
  bool _firstLoaded = false;

  // Per-service ringtone (admin-managed) + player
  Map<String, String> _ringtones = {};
  final AudioPlayer _player = AudioPlayer();
  String? _playingService;
  bool _vibrating = false;

  // "New ride, 142 rupees, 1.2 km away", once per request (voice settings).
  final VoiceGuide _voice = VoiceGuide();
  bool _voiceReady = false;
  bool _announceOn = true;
  final Set<String> _announced = {};
  bool _closed = false; // guards against double-pop (which lands on the start screen)

  // Driver's current location — used to compute the driver → pickup distance
  // shown on each card. Fetched once when the screen opens.
  double? _driverLat, _driverLng;

  // Several requests at once: a rail of small entries on the left, one per
  // request, each with a red ring that is its card's own countdown; a tap
  // brings that card into view.
  final Map<String, GlobalKey> _cardKeys = {};
  final Map<String, Animation<double>> _rings = {};
  String? _railPicked;

  /// The narrowest screen that gets the rail; below it the cards keep the
  /// whole width.
  static const double railMinWidth = 360;

  /// Offers to this driver are paused until then (too many rejections). The
  /// open pool is still listed.
  DateTime? _cooldownUntil;

  bool _seeded = false;

  @override
  void initState() {
    super.initState();
    IncomingRequestsPage._open++;
    IncomingRequestsPage.openNotifier.value = true;
    _ringtones = IncomingRequestsPage._ringtoneCache;
    _init();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_seeded) return;
    _seeded = true;
    // The rows the home poller just read: shown (and rung) at once.
    final args = ModalRoute.of(context)?.settings.arguments;
    if (args is List && args.isNotEmpty) _show(args, initial: true);
  }

  Future<void> _init() async {
    // This page rings by itself: the "New ride request" notification (whose
    // sound repeats until it is taken down) comes down, so the two never ring
    // over each other when the page was opened from it.
    unawaited(RideAlertService.clearIncomingAlert());
    // Fetch driver location in the background (for pickup-distance display).
    // Quietly: a ringing request is no moment to throw the driver into
    // Location Settings (it did, when GPS was off).
    LocationService.getCurrentLocation(ask: false).then((pos) {
      if (pos != null && mounted) {
        setState(() { _driverLat = pos.latitude; _driverLng = pos.longitude; });
      }
    }).catchError((_) {});
    // The ringtone plays as an alarm-class sound (not media), so a phone with
    // its media volume down still rings for a request.
    unawaited(_setRingContext());
    unawaited(_initVoice());
    // Not waited for: on a slow network this read took up to 20 s, and the
    // page sat on a spinner with no sound while the offer ran out. The
    // bundled tone (or the cached admin one) rings meanwhile.
    unawaited(_loadRingtones());
    await _refresh();
    // Not after the page has gone (a slow first read can outlive it).
    if (mounted && !_closed && !_accepting) _timer ??= Timer.periodic(requestRefreshEvery, (_) => _refresh());
  }

  Future<void> _loadRingtones() async {
    try {
      final cfg = await DriverApiService.getDriverConfig();
      final r = cfg['ringtones'];
      if (r is! Map) return;
      final tones = r.map((k, v) => MapEntry(k.toString(), v.toString()));
      IncomingRequestsPage._ringtoneCache = tones;
      final playing = _playingService;
      final changed = playing != null && (tones[playing] ?? '') != (_ringtones[playing] ?? '');
      _ringtones = tones;
      // Already ringing with another tone: switch to the admin's.
      if (changed && !_closed && !_accepting && mounted) {
        _playingService = null;
        _updateRing();
      }
    } catch (_) {}
  }

  Future<void> _setRingContext() async {
    try { await _player.setAudioContext(requestRingContext); } catch (_) {}
  }

  Future<void> _initVoice() async {
    try {
      _announceOn = await RequestAnnouncer.enabled();
      if (!_announceOn) return;
      await _voice.init();
      _voiceReady = true;
      if (mounted && _requests.isNotEmpty) _announce(_requests.first);
    } catch (_) {}
  }

  /// Says the top request once. The ringtone is turned down while it speaks.
  void _announce(RideRequestModel r) {
    if (!_announceOn || !_voiceReady || _announced.contains(r.id) || _closed) return;
    _announced.add(r.id);
    final km = r.pickupDistanceKm > 0 ? r.pickupDistanceKm.toDouble() : _localPickupKm(r);
    final text = RequestAnnouncer.phrase(r, _voice.language, pickupKm: km);
    unawaited(_speakOverRing(text));
  }

  Future<void> _speakOverRing(String text) async {
    try { await _player.setVolume(0.3); } catch (_) {}
    // evenIfMuted: this has its own switch; the voice-guidance mute is for
    // turn-by-turn directions.
    await _voice.say(text, evenIfMuted: true);
    await Future<void>.delayed(const Duration(seconds: 4));
    try { if (!_closed) await _player.setVolume(1.0); } catch (_) {}
  }

  double? _localPickupKm(RideRequestModel r) {
    final lat = r.pickupLat, lng = r.pickupLng;
    if (_driverLat == null || _driverLng == null || lat == null || lng == null) return null;
    return Geolocator.distanceBetween(_driverLat!, _driverLng!, lat, lng) / 1000;
  }

  @override
  void dispose() {
    if (IncomingRequestsPage._open > 0) IncomingRequestsPage._open--;
    IncomingRequestsPage.openNotifier.value = IncomingRequestsPage.isOpen;
    _timer?.cancel();
    if (_playingService != null) IncomingRequestsPage._ringing = null;
    _player.stop();
    _player.dispose();
    if (_vibrating) unawaited(DeviceChannel.stopVibration());
    unawaited(_voice.stop());
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_accepting || _closed || !mounted) return;
    try {
      final res = await DriverApiService.getPendingRequests();
      // A refusal or an outage (401, 5xx, no network) is not an empty feed:
      // cards already up stay until the feed is read again (their countdowns
      // still run). With nothing on screen yet there is nothing to keep.
      if (res['error'] != null) {
        if (!_firstLoaded && mounted && !_closed && !_accepting) _close();
        return;
      }
      final until = offerCooldownUntilOf(res);
      if (mounted && until != _cooldownUntil) setState(() => _cooldownUntil = until);
      // Re-checked after the await. A refresh already in flight when Accept was
      // pressed comes back after the server has moved the ride out of
      // 'pending' — it used to see an empty feed and close this page under the
      // accept, leaving the driver on a half-closed "New ride request" screen
      // (or back home) with the ride accepted on the server.
      if (!mounted || _closed || _accepting) return;
      _show(res['rides']);
    } catch (_) {}
  }

  /// Puts the feed's [rides] on screen (the server's order) and rings for the top
  /// one; closes the page when none is left. [initial]: the rows the home
  /// poller handed over, before the first frame (no setState yet).
  void _show(Object? rides, {bool initial = false}) {
    final list = pendingRequestsOf(rides, skip: _rejectedIds);
    for (final p in list) {
      _raw[p.model.id] = p.raw;
    }
    final models = [for (final p in list.take(_maxRequests)) p.model];
    if (initial) {
      if (models.isEmpty) return; // the page's own read decides
      _firstLoaded = true;
      _requests = models;
    } else {
      _firstLoaded = true;
      if (models.isEmpty) { _close(); return; }
      setState(() => _requests = models);
    }
    _updateRing();
    _announce(models.first);
  }

  /// The low-wallet dialog (or its add-money sheet) is open: no ringtone.
  bool _holdRing = false;

  // Play the ringtone of the top request's service; loop until handled.
  void _updateRing() {
    if (_requests.isEmpty) { _stopRing(); return; }
    if (_holdRing) return;
    final svc = _requests.first.service;
    if (_playingService == svc) return;
    _playRing(svc);
  }

  Future<void> _playRing(String svc) async {
    final rel = _ringtones[svc] ?? '';
    _playingService = svc;
    IncomingRequestsPage._ringing = svc;
    // Buzzes too, for as long as a request is up: a phone on silent, or in a
    // pocket on a loud road, still gets the driver's attention.
    if (!_vibrating) {
      _vibrating = true;
      unawaited(DeviceChannel.startVibration());
    }
    try {
      await _player.stop();
      await _player.setReleaseMode(ReleaseMode.loop);
    } catch (_) {}
    // The admin's ringtone for the service, else the bundled one, else the
    // phone's own notification sound: a request must never arrive silently
    // because one file would not load (a bad upload, a 404, a codec).
    for (final src in ringtoneSources(rel)) {
      if (_playingService != svc) return; // handled meanwhile
      try {
        await _player.play(src);
        return;
      } catch (_) {}
    }
    if (_playingService == svc) await DeviceChannel.playSystemAlert();
  }

  Future<void> _stopRing() async {
    _playingService = null;
    IncomingRequestsPage._ringing = null;
    if (_vibrating) {
      _vibrating = false;
      unawaited(DeviceChannel.stopVibration());
    }
    unawaited(_voice.stop());
    try { await _player.stop(); } catch (_) {}
    unawaited(DeviceChannel.stopSystemAlert());
  }

  // Close the screen exactly once (timer's _refresh and button handlers could
  // otherwise both pop, removing the home screen and leaving a blank start view).
  void _close() {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    _stopRing();
    // Nothing left on this page (taken by someone else, no longer pending…).
    unawaited(RideAlertService.clearIncomingAlert());
    unawaited(DeviceChannel.releaseLockScreen());
    if (!mounted) return;
    // Remove THIS page, wherever it is in the stack. Navigator.pop removes the
    // top route — and when something had been pushed above this page (the
    // trip's OTP dialog, another screen), that was what got popped: this page
    // stayed behind, already marked closed and with its last card gone, as an
    // empty "New ride request" screen nothing could close.
    final route = ModalRoute.of(context);
    if (route == null || route.isCurrent) {
      Navigator.pop(context);
    } else {
      Navigator.removeRoute(context, route);
    }
  }

  Future<void> _accept(RideRequestModel m) async {
    if (_accepting) return;
    setState(() => _accepting = true);
    _timer?.cancel();
    // Not awaited: the ringtone stops in parallel. A stalled audio plugin call
    // must never hold up the accept itself.
    unawaited(_stopRing());
    unawaited(RideAlertService.clearIncomingAlert());
    Map<String, dynamic>? r;
    try {
      r = await DriverApiService.acceptRide(m.id);
    } catch (_) {
      // Timed out or the connection dropped: the server may well have assigned
      // the ride to us anyway. Telling the driver it failed would leave the
      // rider waiting for a captain who is not coming.
      r = null;
    }
    if (!mounted) return;
    if (r == null) {
      final active = await _activeRide();
      if (!mounted) return;
      if (active != null && active['id']?.toString() == m.id) {
        _open(m, active);
        return;
      }
      _resume(m, AcceptOutcome(AcceptAction.keepCard,
          'Could not reach the server — the ride was not accepted. Try again.'.tr));
      return;
    }
    final outcome = acceptOutcome(r);
    if (outcome.action == AcceptAction.open) {
      // Phone numbers are not in the feed: the active-ride reply has them.
      final active = await _activeRide();
      if (!mounted) return;
      final ride = r['ride'];
      _open(m, active != null && active['id']?.toString() == m.id
          ? active
          : (ride is Map ? _contactsOf(Map<String, dynamic>.from(ride)) : const {}));
      return;
    }
    _resume(m, outcome);
  }

  Future<Map<String, dynamic>?> _activeRide() async {
    try {
      final a = await DriverApiService.getActiveRide();
      final ride = a['ride'];
      return ride is Map ? Map<String, dynamic>.from(ride) : null;
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic> _contactsOf(Map<String, dynamic> ride) => {
    for (final k in const ['riderPhone', 'senderPhone', 'receiverPhone', 'senderName', 'receiverName', 'status',
        'bookingFor', 'passengerName', 'passengerPhone'])
      if (ride[k] != null) k: ride[k],
  };

  void _open(RideRequestModel m, Map<String, dynamic> extra) {
    final raw = _raw[m.id];
    final model = raw == null && extra.isEmpty
        ? m
        : RideRequestModel.fromJson({...?raw, ...extra, 'id': m.id});
    // An advance booking (outstation / rental / hire up to 48 h ahead) is not
    // a trip to drive to now: the server keeps offering this driver other
    // requests until an hour before it. Confirm it; the other requests on
    // screen stay up (it used to close them all). With none left, back home,
    // where it is listed as an upcoming trip; the trip screen opens once due.
    final due = model.dueAt;
    if (isUpcomingTrip(due)) {
      _acceptedForLater(m, due!);
      return;
    }
    // Nothing may close or refresh this page any more: it is being replaced.
    _closed = true;
    unawaited(DeviceChannel.releaseLockScreen());
    // A clean stack under the new trip: only home below it. This page could
    // open over the last trip's Order Complete (or any other screen), and a
    // plain replace left that screen underneath — Back from the new trip
    // then showed the previous trip's invoice.
    Navigator.pushNamedAndRemoveUntil(context, OnRidePage.route, (r) => r.isFirst, arguments: model);
  }

  /// [m] was accepted for later ([due]): its card goes, the rest stay.
  void _acceptedForLater(RideRequestModel m, DateTime due) {
    final messenger = ScaffoldMessenger.of(context);
    void say() => messenger.showSnackBar(SnackBar(
          content: Text(upcomingAcceptedText(due)),
          duration: const Duration(seconds: 8),
        ));
    // Ours now: never listed here again, even if a late feed still has it.
    _rejectedIds.add(m.id);
    unawaited(RideAlertService.clearIncomingAlert());
    final others = _requests.where((x) => x.id != m.id).toList();
    if (others.isEmpty) {
      _closed = true;
      _timer?.cancel();
      unawaited(DeviceChannel.releaseLockScreen());
      Navigator.of(context).popUntil((r) => r.isFirst);
      say();
      return;
    }
    say();
    setState(() {
      _requests = others;
      _accepting = false;
    });
    _timer?.cancel();
    _timer = Timer.periodic(requestRefreshEvery, (_) => _refresh());
    _updateRing();
  }

  /// The accept was refused (or did not get through): say why, then carry on
  /// with whatever requests are still up — or close if none can be taken.
  void _resume(RideRequestModel m, AcceptOutcome outcome) {
    // The server has no recent position from this phone: one goes now (if
    // the phone has a fix), so the next slide can go through.
    if (outcome.code == locationStaleCode) {
      unawaited(LocationService.fixForPing().then(sendLocationNow).catchError((_) => null));
    }
    if (outcome.lowWallet) {
      // Below this service's minimum wallet: the server's words and a way to
      // add money; the card stays, to slide again once it is in. No ringing
      // over the dialog and the payment sheet.
      _holdRing = true;
      unawaited(showLowWalletDialog(context, outcome).whenComplete(() {
        _holdRing = false;
        if (mounted && !_closed && !_accepting) _updateRing();
      }));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(outcome.message), duration: const Duration(seconds: 5)),
      );
    }
    if (outcome.action == AcceptAction.closeAll) {
      setState(() { _requests = []; _accepting = false; });
      _close();
      return;
    }
    setState(() {
      if (outcome.action == AcceptAction.dropCard) {
        _rejectedIds.add(m.id);
        _requests.removeWhere((x) => x.id == m.id);
      } else if (outcome.action == AcceptAction.dismissCard) {
        DismissedRequests.dismiss(m.id, offerExpiresAt: m.offerExpiresAt);
        _requests.removeWhere((x) => x.id == m.id);
      }
      _accepting = false;
    });
    _timer = Timer.periodic(requestRefreshEvery, (_) => _refresh());
    if (_requests.isEmpty) { _close(); } else { _updateRing(); }
  }

  // Explicit reject (tap on ✕ or swipe left): the server records rejectedBy so
  // this ride is not offered to this driver again.
  void _reject(RideRequestModel m) {
    _rejectedIds.add(m.id);
    // Kept off this phone too: if the reject call is slow or fails, the home
    // poller must not reopen the page for it a few seconds later.
    DismissedRequests.dismiss(m.id, offerExpiresAt: m.offerExpiresAt);
    // Not waited for; the server records rejectedBy. Too many rejections pause
    // this driver's offers (offerCooldownUntil): say so, wherever they are.
    final here = ScaffoldMessenger.maybeOf(context);
    DriverApiService.rejectRide(m.id).then((res) {
      final until = offerCooldownUntilOf(res);
      if (until == null) return;
      _cooldownUntil = until;
      if (mounted) setState(() {});
      final root = Session.navigatorKey.currentState?.overlay?.context;
      final messenger = (root != null && root.mounted ? ScaffoldMessenger.maybeOf(root) : null) ?? here;
      messenger?.showSnackBar(SnackBar(
        content: Text(cooldownText(until)), duration: const Duration(seconds: 6)));
    }).catchError((_) {});
    unawaited(RideAlertService.clearIncomingAlert());
    setState(() => _requests.removeWhere((x) => x.id == m.id));
    if (_requests.isEmpty) { _close(); } else { _updateRing(); }
  }

  // Countdown ran out (also happens while the app is in the background). Not a
  // rejection: the server's offer expiry already moves the offer on, and a
  // reject here would hide the ride from this driver for good. Only take the
  // card off screen, and keep it from popping straight back up on the next
  // poll — it can still come back later if the server offers it again.
  void _timedOut(RideRequestModel m) {
    DismissedRequests.dismiss(m.id, offerExpiresAt: m.offerExpiresAt);
    unawaited(RideAlertService.clearIncomingAlert());
    if (!mounted) return;
    setState(() => _requests.removeWhere((x) => x.id == m.id));
    if (_requests.isEmpty) { _close(); } else { _updateRing(); }
  }

  void _showCard(String id) {
    setState(() => _railPicked = id);
    final ctx = _cardKeys[id]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  Widget _rail() {
    final picked = _requests.any((r) => r.id == _railPicked) ? _railPicked : _requests.first.id;
    return SizedBox(
      width: 66,
      child: ListView(
        key: const ValueKey('request_rail'),
        padding: const EdgeInsets.fromLTRB(10, 4, 0, 16),
        children: [
          for (final r in _requests)
            _RailEntry(
              key: ValueKey('rail_${r.id}'),
              ride: r,
              ring: _rings[r.id],
              picked: r.id == picked,
              onTap: () => _showCard(r.id),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final single = _requests.length == 1;
    final ids = {for (final r in _requests) r.id};
    _cardKeys.removeWhere((id, _) => !ids.contains(id));
    _rings.removeWhere((id, _) => !ids.contains(id));
    final rail = _requests.length > 1 && MediaQuery.sizeOf(context).width >= railMinWidth;
    return Scaffold(
      backgroundColor: Cap.tile,
      body: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(single || _requests.isEmpty ? 'New ride request'.tr : '{n} new requests'.trf({'n': _requests.length}),
                  style: Cap.title(size: 24)),
              const SizedBox(height: 4),
              Text('Slide to accept · swipe left to decline'.tr,
                  style: Cap.caption(size: 13)),
              if (_cooldownUntil != null && _cooldownUntil!.isAfter(DateTime.now())) ...[
                const SizedBox(height: 8),
                Row(children: [
                  const Icon(Icons.pause_circle_outline_rounded, size: 16, color: AppColors.orange),
                  const SizedBox(width: 6),
                  Expanded(child: Text(cooldownText(_cooldownUntil!),
                      style: Cap.body(size: 12.5, weight: FontWeight.w700, color: AppColors.orange))),
                ]),
              ],
            ]),
          ),
          Expanded(
            child: !_firstLoaded
                ? Center(child: CircularProgressIndicator(color: Cap.accent, strokeWidth: 2.6))
                : _requests.isEmpty
                    ? const SizedBox()
                    // One list for one request or several, the newest on top.
                    // Its children are keyed by ride: a new request arriving
                    // above keeps every card below it as it was — countdown,
                    // and a slide the driver has started. (A builder list
                    // matched cards by position, so each one shifted down was
                    // rebuilt from scratch.)
                    : Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        if (rail) _rail(),
                        Expanded(
                          child: ListView(
                            key: const ValueKey('request_list'),
                            padding: EdgeInsets.fromLTRB(rail ? 8 : 12, 4, 12, 16),
                            // Every card is built (at most 5), so each one's
                            // countdown runs and a rail tap can reach it.
                            cacheExtent: 5000,
                            children: [
                              for (final r in _requests)
                                KeyedSubtree(
                                  key: _cardKeys.putIfAbsent(r.id, () => GlobalKey(debugLabel: 'card_${r.id}')),
                                  child: _requestCard(r),
                                ),
                            ],
                          ),
                        ),
                      ]),
          ),
        ]),
      ),
    );
  }

  ({Color color, String label}) _serviceMeta(String s) {
    switch (s) {
      case 'outstation': return (color: AppColors.orange, label: 'OUTSTATION'.tr);
      case 'rental': return (color: Cap.accent, label: 'RENTAL'.tr);
      case 'hire_driver': return (color: AppColors.dark ? const Color(0xFF8C9EFF) : Colors.indigo, label: 'HIRE DRIVER'.tr);
      case 'delivery': return (color: Colors.teal, label: 'PARCEL'.tr);
      default: return (color: Cap.accent, label: 'TAXI'.tr);
    }
  }

  Widget _requestCard(RideRequestModel r) {
    final meta = _serviceMeta(r.service);
    return _RequestCard(
      key: ValueKey(r.id),
      ride: r,
      serviceColor: meta.color,
      serviceLabel: meta.label,
      enabled: !_accepting,
      driverLat: _driverLat,
      driverLng: _driverLng,
      onAccept: () => _accept(r),
      onReject: () => _reject(r),
      onTimeout: () => _timedOut(r),
      onCountdown: (ring) {
        _rings[r.id] = ring;
        // The rail was built before this card: show the ring next frame.
        if (_requests.length > 1) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() {});
          });
        }
      },
    );
  }
}

/// What a request card's money line shows: the headline figure, and the tip
/// and toll on top of it as "+ ₹20 tip" / "+ ₹35 toll" (each 0 when none).
///
/// The headline is the driver's own part — never the rider's price. With the
/// server's estimate (fare − commission + tip + toll) the tip and the toll are
/// taken out of it and shown beside it, so "₹180 + ₹20 tip" adds up to what
/// the driver keeps. From a server without an estimate: the ride fare, named
/// as such, with the same extras.
({num headline, bool estimated, num tip, num toll, num parking}) requestMoney(RideRequestModel r) => requestMoneyOf(r);

/// "+ ₹20 tip" — the rider's tip, all the driver's.
String plusTipText(num tip) => '+ ₹{n} tip'.trf({'n': tip.round()});

/// "+ ₹35 toll" — the admin's toll per km, in the price and all the driver's.
String plusTollText(num toll) => '+ ₹{n} toll'.trf({'n': toll.round()});

/// "+ ₹50 parking" — airport / station parking, in the price and all the driver's.
String plusParkingText(num parking) => '+ ₹{n} parking'.trf({'n': parking.round()});

// The card's headline, as in the reference: "₹98 + ₹55" — what the DRIVER
// gets (never the rider's fare: the rider's price as the big figure had
// drivers reading it as their own), and in green what comes on top of it, all
// the driver's too: the tip, the toll per km, station / airport parking.
// Above it, small, what the figure is ("You get ≈", or "Ride fare" from a
// server without the estimate); below it the green part's pieces.
Widget _earningHeadline(RideRequestModel r) {
  final m = requestMoney(r);
  final extra = m.tip + m.toll + m.parking;
  Widget part(String key, String text, Color color) => Text(text,
      key: ValueKey(key), maxLines: 1, overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: color));
  return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
    Text(m.estimated ? 'You get ≈'.tr : 'Ride fare'.tr, style: Cap.caption(size: 12.5)),
    FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Text.rich(
        TextSpan(children: [
          TextSpan(text: '₹${m.headline.round()}'),
          if (extra > 0) TextSpan(text: ' + ₹${extra.round()}', style: const TextStyle(color: AppColors.green)),
        ]),
        key: ValueKey(m.estimated ? 'you_get_${r.id}' : 'fare_only_${r.id}'),
        style: TextStyle(fontWeight: FontWeight.w900, fontSize: 34, letterSpacing: -0.5, color: Cap.ink),
      ),
    ),
    if (extra > 0)
      Wrap(spacing: 10, runSpacing: 2, children: [
        if (m.tip > 0) part('tip_${r.id}', plusTipText(m.tip), AppColors.green),
        if (m.toll > 0) part('toll_${r.id}', plusTollText(m.toll), Cap.muted),
        if (m.parking > 0) part('parking_${r.id}', plusParkingText(m.parking), Cap.muted),
      ]),
  ]);
}

// A single ride-request card, styled after the reference layout:
// vehicle badge → the driver's earning (big) → pickup/drop route → reject
// (with a countdown ring) + a brand-coloured Accept button.
//
// The WHOLE card is swipeable: drag it RIGHT to accept, LEFT to reject.
// Each card also counts down; when it reaches zero it is dismissed locally
// (onTimeout) — not rejected on the server.
class _RequestCard extends StatefulWidget {
  final RideRequestModel ride;
  final Color serviceColor;
  /// PARCEL, OUTSTATION… — shown for every service but a plain taxi ride.
  final String serviceLabel;
  final bool enabled;
  final double? driverLat, driverLng;
  final VoidCallback onAccept;
  final VoidCallback onReject;
  /// Countdown reached zero. Separate from [onReject] so a timeout never
  /// records a server-side rejection.
  final VoidCallback onTimeout;
  /// Gets the card's countdown (1 → 0) once, for the rail.
  final ValueChanged<Animation<double>>? onCountdown;
  const _RequestCard({
    super.key,
    required this.ride,
    required this.serviceColor,
    required this.serviceLabel,
    required this.enabled,
    required this.driverLat,
    required this.driverLng,
    required this.onAccept,
    required this.onReject,
    required this.onTimeout,
    this.onCountdown,
  });
  @override
  State<_RequestCard> createState() => _RequestCardState();
}

class _RequestCardState extends State<_RequestCard> with SingleTickerProviderStateMixin {
  // Fallback window for a request that was never offered exclusively (the open
  // pool). When the server DID offer this ride to us it sends offerExpiresAt,
  // and we count down to that instead — a fixed 15s here disagreed with the
  // server's 20s offer window, so the ring expired while the offer was still
  // ours to take.
  static const int _fallbackTotal = 15;
  late final int _total;
  late int _left;
  Timer? _t;
  bool _handled = false;
  // Drains the ring round the decline button smoothly, full → empty over the
  // offer window (the 1 s timer below still decides when the card times out).
  late final AnimationController _ring;

  int _secondsLeft() {
    final until = widget.ride.offerExpiresAt;
    if (until == null) return _fallbackTotal;
    // Measured against the server's clock: offerExpiresAt is server time,
    // and a phone clock a minute off showed a full ring on a lapsed offer.
    final s = until.difference(DriverApiService.serverNow()).inSeconds;
    // Clamp: a clock-skewed or already-lapsed offer should not render a
    // negative ring, and should not sit there forever either.
    return s.clamp(1, 120);
  }

  @override
  void initState() {
    super.initState();
    _total = _secondsLeft();
    _left = _total;
    _ring = AnimationController(vsync: this, duration: Duration(seconds: _total), value: 1.0)
      ..reverse(from: 1.0);
    widget.onCountdown?.call(_ring);
    _startTicking();
  }

  void _startTicking() {
    _t?.cancel();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_left <= 1) _fire(widget.onTimeout);
      else setState(() => _left--);
    });
  }

  @override
  void didUpdateWidget(covariant _RequestCard old) {
    super.didUpdateWidget(old);
    // The accept this card fired did not go through (no network, a refusal
    // that keeps the card) and the page enabled the cards again. The card had
    // marked itself handled and stopped its countdown, so it sat frozen: no
    // slide, no decline, no timeout. It is live again — counting down from
    // what is left of the offer. (Not keyed to an enabled false → true
    // change: a request that fails at once — no network — can disable and
    // re-enable the cards before the next frame, and none is ever seen.)
    // A declined or lapsed card is gone from the page, and an accepted one
    // stays disabled, so only a card still on offer is re-armed here.
    if (_handled && widget.enabled) {
      _handled = false;
      if (widget.ride.offerExpiresAt != null) {
        _left = _secondsLeft().clamp(1, _total);
      }
      _ring.reverse(from: (_left / _total).clamp(0.0, 1.0));
      _startTicking();
    }
  }

  @override
  void dispose() {
    _t?.cancel();
    _ring.dispose();
    super.dispose();
  }

  // Run accept/reject exactly once (swipe, tap and the timer can all race).
  void _fire(VoidCallback cb) {
    if (_handled) return;
    _handled = true;
    _t?.cancel();
    _ring.stop();
    cb();
  }

  // Decline button wrapped in the countdown ring, red as in the reference: the
  // card's only countdown (no seconds, no bar).
  Widget _declineWithRing() {
    const color = AppColors.red;
    return SizedBox(
      width: 64, height: 64,
      child: Stack(alignment: Alignment.center, children: [
        Positioned.fill(
          child: AnimatedBuilder(
            animation: _ring,
            builder: (context, child) => CircularProgressIndicator(
              key: const ValueKey('decline_countdown_ring'),
              value: _ring.value,
              strokeWidth: 4,
              strokeCap: StrokeCap.round,
              backgroundColor: Cap.tile,
              color: color,
            ),
          ),
        ),
        Tooltip(
          message: 'Decline'.tr,
          child: Material(
            color: AppColors.red.withValues(alpha: 0.10),
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: widget.enabled ? () => _fire(widget.onReject) : null,
              child: const SizedBox(
                width: 50, height: 50,
                child: Icon(Icons.close, color: AppColors.red, size: 24),
              ),
            ),
          ),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.ride;
    return Dismissible(
      key: ValueKey('dis_${r.id}'),
      // Swiping the card left declines. Accepting is ONLY the slide track below
      // — a right-swipe of the whole card accepted on a brush.
      direction: widget.enabled ? DismissDirection.endToStart : DismissDirection.none,
      confirmDismiss: (dir) async {
        if (!widget.enabled) return false;
        _fire(widget.onReject);
        return false; // parent handles removal / navigation
      },
      background: _swipeBg(Alignment.centerRight, AppColors.red, Icons.close, 'REJECT'.tr),
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Cap.surface,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 16, offset: const Offset(0, 4))],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // Vehicle, and the service when it is not a plain taxi ride.
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: Row(children: [
              Flexible(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(color: Cap.tile, borderRadius: BorderRadius.circular(20)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(_vehicleIcon(r.rideType), size: 16, color: Cap.ink),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(_cap(r.rideType.isNotEmpty ? r.rideType : 'Auto'.tr),
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: Cap.body(size: 13, weight: FontWeight.w800)),
                    ),
                  ]),
                ),
              ),
              // What kind of job this is. A parcel or a 300 km outstation ride
              // must not look like a ride across town.
              if (r.service != 'taxi') ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  decoration: BoxDecoration(
                    color: widget.serviceColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(widget.serviceLabel,
                      style: TextStyle(fontWeight: FontWeight.w900, fontSize: 11.5,
                          letterSpacing: 0.4, color: widget.serviceColor)),
                ),
              ],
            ]),
          ),
          // The driver's earning (big) and what comes on top of it.
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: _earningHeadline(r),
          ),
          // Booked for a lower tier than this driver's own (a Prime SUV driver
          // taking a Cab ride): the earning above is that tier's.
          if (lowerTierRideLabel(r.vehicleTypeName, ownVehicleTypeOf(context)) case final tier?)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: LowerTierChip(tier, key: ValueKey('lower_tier_${r.id}')),
              ),
            ),
          // Booked for someone else: who to look for at pickup, and who booked.
          if (bookedForLabel(r) != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Container(
                key: ValueKey('booked_for_${r.id}'),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: Cap.accent.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Cap.accent.withValues(alpha: 0.35)),
                ),
                child: Row(children: [
                  Icon(Icons.person_pin_circle_rounded, size: 20, color: Cap.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(bookedForLabel(r)!,
                        maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: Cap.body(size: 13.5, weight: FontWeight.w900, color: Cap.accent)),
                  ),
                ]),
              ),
            ),
          // What defines the job beyond the fare: stops, a two-way ride and its
          // return, the rental package, the hire's hours and gearbox, the
          // outstation cities (the card is kept short: no rating, no
          // passenger count).
          if (requestFacts(r, brief: true).isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Wrap(spacing: 6, runSpacing: 6, children: [
                for (final f in requestFacts(r, brief: true)) _factChip(f),
              ]),
            ),
          // A booking for later (a scheduled taxi, or outstation / rental /
          // hire listed up to 48 h ahead): when it is due, plainly.
          if (showsScheduledTime(r))
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Container(
                key: ValueKey('scheduled_${r.id}'),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: AppColors.orange.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(children: [
                  const Icon(Icons.event_outlined, size: 18, color: AppColors.orange),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(scheduledLabel(r.dueAt!),
                        maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: Cap.body(size: 13.5, weight: FontWeight.w900, color: AppColors.orange)),
                  ),
                ]),
              ),
            ),
          if (r.service == 'delivery')
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: _parcelLine(r),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Container(height: 1, color: Cap.divider),
          ),
          // Route (pickup → drop) with the dot / line / square connector.
          // Rental and hire have no drop: then only the pickup is shown, never
          // a "DROP 0 km" row with no address.
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: r.dropAddress.trim().isEmpty
                ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 7, left: 2, right: 2),
                      child: Container(width: 10, height: 10,
                          decoration: BoxDecoration(color: Cap.ink, shape: BoxShape.circle)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: _leg('Pickup'.tr, _pickupKm(), r.pickupAddress)),
                  ])
                : IntrinsicHeight(
                    child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      SizedBox(
                        width: 14,
                        child: Column(children: [
                          const SizedBox(height: 7),
                          Container(width: 10, height: 10, decoration: BoxDecoration(color: Cap.ink, shape: BoxShape.circle)),
                          Expanded(child: Container(width: 2, margin: const EdgeInsets.only(top: 2), color: Cap.ink)),
                          Icon(Icons.arrow_drop_down_rounded, key: const ValueKey('route_arrow'), size: 18, color: Cap.ink),
                          const SizedBox(height: 22),
                        ]),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          _leg('Pickup'.tr, _pickupKm(), r.pickupAddress),
                          const SizedBox(height: 14),
                          _leg('Drop'.tr, _dropKm(), r.dropAddress),
                        ]),
                      ),
                    ]),
                  ),
          ),
          // Actions: decline + big Accept
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Row(children: [
              _declineWithRing(),
              const SizedBox(width: 12),
              Expanded(
                // Slide to accept (Uber / Rapido style): commits only past 85%
                // of the track; released earlier it snaps back. Disabled while
                // an accept is in flight, and _fire runs it exactly once.
                child: SwipeToConfirm(
                  key: ValueKey('accept_${r.id}'),
                  label: 'Slide to accept'.tr,
                  tone: SwipeTone.success,
                  enabled: widget.enabled && !_handled,
                  onConfirm: () async => _fire(widget.onAccept),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _factChip(RequestFact f) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
    decoration: BoxDecoration(color: Cap.tile, borderRadius: BorderRadius.circular(20)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(f.icon, size: 14, color: f.icon == Icons.star_rounded ? AppColors.orange : Cap.ink),
      const SizedBox(width: 4),
      Flexible(
        child: Text(f.text, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: Cap.body(size: 12, weight: FontWeight.w800)),
      ),
    ]),
  );

  // What the parcel is, before the driver takes it on: a bike will not carry
  // every carton, and a fragile or cash-on-delivery job asks more of them.
  Widget _parcelLine(RideRequestModel r) {
    String kg(double w) => w == w.roundToDouble() ? '${w.round()} kg' : '${w.toStringAsFixed(1)} kg';
    final facts = [
      r.itemType.isNotEmpty ? r.itemType : 'Parcel'.tr,
      if (r.weightKg > 0) kg(r.weightKg),
      // A size key ("small") or an old app's letter ("M") reads as a word.
      if (r.packageSize.trim().isNotEmpty) 'Size {s}'.trf({'s': parcelSizeLabel(r.packageSize)}),
    ];
    Widget chip(String text, Color color) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
      child: Text(text, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: color)),
    );
    return Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
      Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.inventory_2_outlined, size: 16, color: widget.serviceColor),
        const SizedBox(width: 6),
        Flexible(child: Text(facts.join(' · '),
            style: Cap.body(size: 13, weight: FontWeight.w700))),
      ]),
      if (r.isFragile) chip('Fragile'.tr, AppColors.orange),
      if (r.codAmount > 0) chip('COD ₹{n}'.trf({'n': r.codAmount.toStringAsFixed(0)}), Colors.teal),
    ]);
  }

  // Driver → pickup distance heading. Prefers a backend-supplied value;
  // otherwise computes it from the driver's location and the pickup coords.
  String _pickupKm() {
    final r = widget.ride;
    // Server value is road-corrected and carries the learned-speed ETA with it.
    if (r.pickupDistanceKm > 0) {
      final km = '${r.pickupDistanceKm.toStringAsFixed(1)} Km';
      return r.eta != '—' ? '$km · ${r.eta}' : km;
    }
    final lat = r.pickupLat, lng = r.pickupLng;
    if (widget.driverLat != null && widget.driverLng != null && lat != null && lng != null) {
      final m = Geolocator.distanceBetween(widget.driverLat!, widget.driverLng!, lat, lng);
      return '${(m / 1000).toStringAsFixed(1)} Km';
    }
    return ''; // no location yet → show pickup without a distance heading
  }

  // Ride distance heading (pickup → drop).
  String _dropKm() {
    final r = widget.ride;
    if (r.distanceKm > 0) return '${r.distanceKm.toStringAsFixed(1)} Km';
    return r.distance;
  }

  // One leg of the route, as in the reference: the km big ("3.1 Km") with the
  // leg's name small beside it, then "Name - address" with the name in bold.
  Widget _leg(String label, String km, String address) {
    final split = address.split(' - ');
    final name = split.first.trim();
    final rest = split.length > 1 ? split.sublist(1).join(' - ').trim() : '';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
        if (km.isNotEmpty) ...[
          Flexible(
            child: Text(km, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: Cap.body(size: 19, weight: FontWeight.w900)),
          ),
          const SizedBox(width: 8),
        ],
        Text(label.toUpperCase(),
            style: Cap.caption(size: 10.5).copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.8)),
      ]),
      const SizedBox(height: 2),
      // Text.rich, not RichText: it follows the theme's font and the
      // driver's text size setting like the rest of the card.
      Text.rich(
        TextSpan(children: [
          TextSpan(text: name, style: Cap.body(size: 14, weight: FontWeight.w800)),
          if (rest.isNotEmpty)
            TextSpan(text: ' - $rest', style: Cap.body(size: 13.5, weight: FontWeight.w400)),
        ]),
        maxLines: 3, overflow: TextOverflow.ellipsis,
      ),
    ]);
  }

  // Full-bleed coloured background revealed while swiping the card.
  Widget _swipeBg(Alignment align, Color c, IconData ic, String label) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.symmetric(horizontal: 28),
    alignment: align,
    decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(20)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(ic, color: Colors.white),
      const SizedBox(width: 8),
      Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 16)),
    ]),
  );

  static String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  static IconData _vehicleIcon(String v) {
    final s = v.toLowerCase();
    if (s.contains('auto')) return Icons.electric_rickshaw;
    if (s.contains('bike') || s.contains('moto')) return Icons.two_wheeler;
    if (s.contains('suv') || s.contains('xl')) return Icons.airport_shuttle;
    return Icons.local_taxi;
  }
}

/// The request ringtone: the admin's file for the service, else the bundled
/// default.
Source ringtoneSource(String adminPath) => adminPath.trim().isEmpty
    ? AssetSource(defaultRingtoneAsset)
    : UrlSource(AppConfig.imageUrl(adminPath));

/// How often the open request page re-reads the feed (taken / new requests).
/// The home screen's poller already found these; 3 s was more than needed.
const requestRefreshEvery = Duration(seconds: 5);

/// One request in the rail: its card's red countdown ring around the
/// vehicle, the driver's ₹ and, in green, what comes on top.
class _RailEntry extends StatelessWidget {
  final RideRequestModel ride;
  /// The card's countdown; null until the card is built (a full ring).
  final Animation<double>? ring;
  final bool picked;
  final VoidCallback onTap;
  const _RailEntry({super.key, required this.ride, required this.ring, required this.picked, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final r = ride;
    final m = requestMoney(r);
    final extra = m.tip + m.toll + m.parking;
    final countdown = ring ?? const AlwaysStoppedAnimation<double>(1.0);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: picked ? Cap.surface : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: picked ? Cap.ink : Cap.divider, width: picked ? 1.6 : 1),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              SizedBox(
                width: 40, height: 40,
                child: Stack(fit: StackFit.expand, children: [
                  AnimatedBuilder(
                    animation: countdown,
                    builder: (context, child) => CircularProgressIndicator(
                      key: ValueKey('rail_ring_${r.id}'),
                      value: countdown.value,
                      strokeWidth: 3,
                      strokeCap: StrokeCap.round,
                      backgroundColor: Cap.tile,
                      color: AppColors.red,
                    ),
                  ),
                  Center(child: Icon(_RequestCardState._vehicleIcon(r.rideType), size: 19, color: Cap.ink)),
                ]),
              ),
              const SizedBox(height: 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('₹${m.headline.round()}', key: ValueKey('rail_amount_${r.id}'),
                    maxLines: 1, style: Cap.body(size: 15, weight: FontWeight.w900)),
              ),
              if (extra > 0)
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('+ ₹${extra.round()}', key: ValueKey('rail_extra_${r.id}'),
                      maxLines: 1, style: Cap.body(size: 11.5, weight: FontWeight.w800, color: AppColors.green)),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The ringtone's audio: an alarm-class sound, so it follows the alarm volume
/// and is heard with media muted, and it keeps the CPU awake while it rings.
final requestRingContext = AudioContext(
  android: const AudioContextAndroid(
    usageType: AndroidUsageType.alarm,
    contentType: AndroidContentType.sonification,
    audioFocus: AndroidAudioFocus.gainTransientMayDuck,
    stayAwake: true,
  ),
  iOS: AudioContextIOS(category: AVAudioSessionCategory.playback),
);

/// "You get ≈ ₹118" — the server's estimate of the driver's part (fare + tip
/// − commission). The request card's headline.
String youGetText(num est) => 'You get ≈ ₹{n}'.trf({'n': est.round()});

/// From a server too old to send estDriverEarning: the fare, named as such.
String rideFareOnlyText(num fare) => 'Ride fare ₹{n}'.trf({'n': fare.round()});

/// One fact on a request card.
/// "For: Asha (booked by Rahul)" when the rider booked this request for
/// someone else; null for a rider travelling themselves.
String? bookedForLabel(RideRequestModel r) {
  if (!r.isForOther) return null;
  final booker = r.userName.trim();
  return booker.isEmpty || booker == 'Rider'
      ? 'For: {name}'.trf({'name': r.passengerName.trim()})
      : 'For: {name} (booked by {booker})'.trf({'name': r.passengerName.trim(), 'booker': booker});
}

class RequestFact {
  final IconData icon;
  final String text;
  const RequestFact(this.icon, this.text);
  @override
  String toString() => text;
}

String _plural(int n, String one, String many) => n == 1 ? one.tr : many.trf({'n': n});

/// 2 → "2", 2.5 → "2.5".
String _num(num v) => v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);

/// The extra facts a request card shows, in order. [brief]: only those that
/// define the job — without the rider's rating and the passenger count.
List<RequestFact> requestFacts(RideRequestModel r, {DateTime? now, bool brief = false}) {
  String when(String iso) {
    final t = DateTime.tryParse(iso)?.toLocal();
    return t == null ? '' : scheduledWhen(t, now: now);
  }
  final facts = <RequestFact>[];
  if (!brief && r.riderRating > 0) facts.add(RequestFact(Icons.star_rounded, r.riderRating.toStringAsFixed(1)));
  if (r.service == 'outstation' && r.cityFrom.trim().isNotEmpty && r.cityTo.trim().isNotEmpty) {
    facts.add(RequestFact(Icons.alt_route_rounded, '${r.cityFrom.trim()} → ${r.cityTo.trim()}'));
  }
  if (r.tripType == 'round_trip') {
    // How many days the booking runs (feed rtDays), when the server says;
    // else when the rider comes back.
    final back = when(r.returnAt);
    final days = r.rtDays;
    facts.add(RequestFact(Icons.sync_alt_rounded, days > 0
        ? (days == 1 ? 'Two-way · 1 day'.tr : 'Two-way · {n} days'.trf({'n': _num(days)}))
        : back.isEmpty ? 'Two-way'.tr : 'Two-way · back {when}'.trf({'when': back})));
    // The least distance it is billed for (feed rtMinKm).
    if (r.rtMinKm > 0) facts.add(RequestFact(Icons.route_rounded, 'Min {n} km'.trf({'n': _num(r.rtMinKm)})));
  }
  if (r.stops.isNotEmpty) facts.add(RequestFact(Icons.more_horiz_rounded, _plural(r.stops.length, '1 stop', '{n} stops')));
  if (!brief && r.numPassengers > 0) {
    facts.add(RequestFact(Icons.people_alt_outlined, _plural(r.numPassengers, '1 passenger', '{n} passengers')));
  }
  if (r.service == 'rental' && (r.packageHours > 0 || r.packageKm > 0)) {
    facts.add(RequestFact(Icons.timer_outlined, [
      if (r.packageHours > 0) '{n} hr'.trf({'n': r.packageHours}),
      if (r.packageKm > 0) '{n} km'.trf({'n': r.packageKm}),
    ].join(' · ')));
  }
  if (r.service == 'hire_driver') {
    if (r.hireTotalHours > 0) facts.add(RequestFact(Icons.timer_outlined, '{n} hr hire'.trf({'n': r.hireTotalHours})));
    final gear = r.transmission.trim().toLowerCase();
    if (gear.isNotEmpty) {
      facts.add(RequestFact(Icons.settings_outlined,
          gear.startsWith('auto') ? 'Automatic'.tr : gear.startsWith('man') ? 'Manual'.tr : r.transmission.trim()));
    }
  }
  return facts;
}

/// One pending request: its card's model and the feed row it was read from.
typedef PendingRequest = ({RideRequestModel model, Map<String, dynamic> raw});

/// The pending feed's [rides] as the requests to put on screen — the one rule
/// the home poller (open the page or not) and the page (which cards) share:
///
/// * a row the app cannot read is left out, never the whole feed (one odd
///   value used to throw, and the page sat on a spinner with no card and no
///   ringtone for every service);
/// * a row with no id, one in [skip] (declined here) or one whose countdown
///   already ran out on this phone (DismissedRequests) is left out;
/// * the SERVER'S order, kept as it is: the feed comes sorted by how soon
///   this driver can reach each pickup, and the background alert names the
///   feed's first row. Re-sorting newest-first here put a far request on top
///   while the alert had rung for the near one.
List<PendingRequest> pendingRequestsOf(Object? rides, {Set<String> skip = const {}}) {
  if (rides is! List) return const [];
  final out = <PendingRequest>[];
  final seen = <String>{};
  for (final e in rides) {
    if (e is! Map) continue;
    try {
      final raw = Map<String, dynamic>.from(e);
      final m = RideRequestModel.fromJson(raw);
      if (m.id.isEmpty || skip.contains(m.id) || !seen.add(m.id)) continue;
      if (DismissedRequests.isSuppressed(m.id, offeredToMe: m.offeredToMe, offerExpiresAt: m.offerExpiresAt)) continue;
      out.add((model: m, raw: raw));
    } catch (_) {/* this row only */}
  }
  return out;
}

/// "Needs ₹300 · your wallet has ₹120" under a LOW_WALLET refusal.
String lowWalletAmountsText(num min, num balance) =>
    'Needs ₹{min} · your wallet has ₹{bal}'.trf({'min': min.round(), 'bal': balance.round()});

/// An accept refused because this service needs more in the wallet (403
/// LOW_WALLET): the server's own words, the amounts when it sent them, and
/// "Add balance" — the wallet's own top-up sheet. The request stays up: once
/// the money is in, the driver slides again.
Future<void> showLowWalletDialog(BuildContext context, AcceptOutcome o) async {
  final add = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: const ValueKey('low_wallet_dialog'),
      icon: const Icon(Icons.account_balance_wallet_rounded, color: AppColors.orange, size: 34),
      title: Text('Low wallet balance'.tr),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(o.message, style: Cap.body(size: 14, weight: FontWeight.w500)),
        if (o.minWallet != null && o.walletBalance != null) ...[
          const SizedBox(height: 10),
          Text(lowWalletAmountsText(o.minWallet!, o.walletBalance!),
              key: const ValueKey('low_wallet_amounts'),
              style: Cap.body(size: 13.5, weight: FontWeight.w800, color: AppColors.orange)),
        ],
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Not now'.tr)),
        FilledButton(
          key: const ValueKey('low_wallet_add'),
          onPressed: () => Navigator.pop(ctx, true),
          child: Text('Add balance'.tr),
        ),
      ],
    ),
  );
  if (add != true || !context.mounted) return;
  DriverProvider? dp;
  try {
    dp = Provider.of<DriverProvider>(context, listen: false);
  } catch (_) {/* no provider above (a bare test host) */}
  final balance = await showAddBalanceSheet(context, phone: dp?.phone);
  if (balance == null || !context.mounted) return;
  unawaited(dp?.loadProfile());
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text('Money added. Wallet balance ₹{amount}'.trf({'amount': balance.toStringAsFixed(2)})),
    backgroundColor: Cap.green,
  ));
}

/// Bundled request ringtone, played when no admin ringtone is set.
const defaultRingtoneAsset = 'sounds/ride_request.mp3';

/// What to try, in order: the admin's file (if any), then the bundled one.
/// The phone's own notification sound comes after both (DeviceChannel).
List<Source> ringtoneSources(String adminPath) => [
  if (adminPath.trim().isNotEmpty) UrlSource(AppConfig.imageUrl(adminPath)),
  AssetSource(defaultRingtoneAsset),
];

/// A card shows its due time when the job is booked for later: a scheduledAt,
/// or a departure / hire start more than 10 minutes ahead (the server's
/// SCHEDULED_AFTER_MS).
bool showsScheduledTime(RideRequestModel r, {DateTime? now}) {
  final due = r.dueAt;
  if (due == null) return false;
  if (r.scheduledAt != null) return true;
  return due.isAfter((now ?? DateTime.now()).add(const Duration(minutes: 10)));
}

/// After accepting an advance booking.
String upcomingAcceptedText(DateTime due, {DateTime? now}) =>
    'Ride accepted for {when}. It is listed on Home as your upcoming ride; you keep getting other requests until an hour before.'
        .trf({'when': scheduledWhen(due, now: now)});

/// "Scheduled for Today, 6:30 PM" / "Scheduled for 28 Nov, 9:05 AM".
String scheduledLabel(DateTime at, {DateTime? now}) =>
    'Scheduled for {when}'.trf({'when': scheduledWhen(at, now: now)});
