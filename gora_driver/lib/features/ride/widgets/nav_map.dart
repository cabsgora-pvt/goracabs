import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../../utils/format_minutes.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/constants/app_colors.dart';
import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_service.dart';
import '../../../services/map_start.dart';
import '../../../utils/polyline_utils.dart';
import 'arrival_hint.dart';
import 'nav_engine.dart';
import 'nav_puck.dart';
import 'place_markers.dart';
import 'map_styles.dart';
import 'voice_guide.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Driver navigation, shared by every service.
//
// Beyond drawing a route, this is a working turn-by-turn system built on the
// manoeuvre steps Google already returns on the Directions calls we pay for:
//
//   • a manoeuvre banner — "In 250 m · Turn left onto MG Road"
//   • the route consumes itself: travelled polyline dims, remaining stays bold
//   • automatic reroute when the driver leaves the line (3 strikes, not 1)
//   • arrival detection on a geofence, surfacing the next action in place
//   • stationary detection, the alert Rapido raises off its SDK callback
//   • an expandable full step list, spoken guidance, and hand-off to Google Maps
//
// The public API is unchanged (leg, fallbackPolyline, height, insets,
// showHeader) so every existing call site keeps working untouched.
// ─────────────────────────────────────────────────────────────────────────────

/// One navigation target — "where is the driver heading right now".
class NavLeg {
  final String label;
  final double? destLat;
  final double? destLng;
  final String destAddress;

  const NavLeg({
    required this.label,
    required this.destLat,
    required this.destLng,
    this.destAddress = '',
  });

  bool get isValid => destLat != null && destLng != null && !(destLat == 0 && destLng == 0);
  String get key => '$label:$destLat,$destLng';
  LatLng? get target => isValid ? LatLng(destLat!, destLng!) : null;
}

/// How often an unchanged route is fetched again (for a fresh traffic ETA).
/// Going off it fetches a new one straight away.
const routeRefreshEvery = Duration(minutes: 2);

/// The map's round buttons: 44 pt, the least a driver hits reliably in a
/// mount, with a 10 pt gap.
const double mapButtonSize = 44;
const double mapButtonGap = 10;

/// Lets the screen around the map drive it: the trip sheet's "Go to Pickup"
/// hands navigation to Google Maps through here, so the map's own voice still
/// goes quiet while Google Maps speaks.
class NavMapController {
  _NavMapPanelState? _state;

  /// Opens Google Maps turn-by-turn to the current leg. False when there is
  /// nowhere to go, or nothing could be opened.
  Future<bool> openExternal() async => await _state?._openExternal() ?? false;

  /// Back to following the driver.
  void recenter() => _state?._recenter();

  /// The whole way ahead on screen; again: back to following.
  void toggleOverview() => _state?._toggleOverview();

  /// The camera follows the driver.
  bool get following => _state?._following ?? true;

  /// The camera shows the whole way ahead.
  bool get overview => _state?._overview ?? false;

  /// The last camera move the map asked for (the native map is not there in
  /// widget tests, so this is how a test sees a button move the camera).
  @visibleForTesting
  CameraUpdate? get lastCamera => _state?._lastCamera;
}

class NavMapPanel extends StatefulWidget {
  final NavLeg leg;
  final String? fallbackPolyline;
  final double height;
  final bool showHeader;
  final double topInset;
  final double bottomInset;

  /// Fired once when the driver enters the destination geofence. Lets the host
  /// screen surface its own next action (Arrived / Collected / Reached stop).
  final VoidCallback? onArrived;

  /// Fired once as the driver reaches each toll road, so the host can ask about
  /// the toll there and then. Null where tolls are not recorded — and then no
  /// toll prompt is spoken either.
  final ValueChanged<NavStep>? onTollRoad;

  /// Every GPS fix, for a host that needs to know where the driver is (the
  /// location of a toll as it is entered).
  final ValueChanged<LatLng>? onPosition;

  /// The driver's own vehicle type, so their marker is the vehicle they
  /// actually drive rather than a generic pin. Optional: an empty value falls
  /// back to the economy sprite.
  final String vehicleType;

  /// Drives the map from outside it (the trip sheet's "Go to …").
  final NavMapController? controller;

  /// Whose arrivals these are — the ride id on a trip screen. With it, "You
  /// have reached …" is announced once per ride and leg for the whole app run,
  /// not again each time the ride screen is opened. Empty: once per map.
  final String noticeScope;

  const NavMapPanel({
    super.key,
    required this.leg,
    this.fallbackPolyline,
    this.height = 260,
    this.showHeader = true,
    this.topInset = 10,
    this.bottomInset = 10,
    this.onArrived,
    this.onTollRoad,
    this.onPosition,
    this.vehicleType = '',
    this.controller,
    this.noticeScope = '',
  });

  @override
  State<NavMapPanel> createState() => _NavMapPanelState();
}

class _NavMapPanelState extends State<NavMapPanel> with WidgetsBindingObserver {
  GoogleMapController? _ctrl;
  LatLng? _me;
  double _heading = 0;

  List<LatLng> _route = [];
  List<double> _remaining = [];
  // Where each step ends on the route; worked out once per route.
  List<int> _stepEnds = const [];
  List<NavStep> _steps = [];
  NavProgress? _progress;

  int? _etaMin;
  double? _distKm;
  // Length of THIS leg when it started, so trip progress can be a fraction.
  // It cannot be derived from the live route: every refresh re-routes from the
  // driver's current position, so the fetched polyline always starts at them
  // and "remaining / total" would sit at 0% forever.
  double? _legTotalM;
  bool _following = true;
  // The camera shows the whole way ahead (the overview button), until the
  // driver taps it again, taps Recenter or moves the map.
  bool _overview = false;
  // The last camera move asked for — see NavMapController.lastCamera.
  CameraUpdate? _lastCamera;
  // A directions call has come back without a route: only then is the dashed
  // straight line drawn, never as a flash while the first route loads.
  bool _routeFailed = false;
  // "You have reached …" on the map, briefly — see _checkArrival.
  bool _arrivalNotice = false;
  Timer? _arrivalNoticeTimer;
  // Fingers currently on the map. Counted rather than a bool because a pinch
  // is two pointers, and lifting one must not look like the gesture ended.
  int _mapPointers = 0;

  // Spoken turn-by-turn. The announcer decides what to say and when; the guide
  // just speaks. Kept apart so the timing rules are testable without an engine.
  final VoiceGuide _voice = VoiceGuide();
  final NavAnnouncer _announcer = NavAnnouncer();
  final TollWatcher _tollWatcher = TollWatcher();
  bool _voiceMuted = false;
  // Set when the driver hands navigation to Google Maps, cleared when they come
  // back. Location keeps flowing in the background on purpose, and so did this
  // voice — talking over Google Maps' own, every turn announced twice.
  bool _handedOff = false;
  // Own marker. Vehicle sprite for the flat overview, chevron once navigating —
  // a top-down car at 55 degrees of tilt reads as lying on its roof.
  BitmapDescriptor? _puckVehicle;
  BitmapDescriptor? _puckChevron;
  // Last bearing the camera was driven to, so heading noise while stationary
  // does not make the whole map twitch.
  double _camBearing = 0;
  // Current map zoom, so the route line can be widened to match. Seeded to the
  // initial camera zoom rather than 0, or the first frame draws a hairline.
  double _zoom = 15;
  bool _rerouting = false;
  bool _arrived = false;
  bool _showSteps = false;

  int _offRouteStrikes = 0;
  LatLng? _stationaryAnchor;
  DateTime _stationarySince = DateTime.now();
  bool _stationary = false;

  Timer? _routeTimer;
  StreamSubscription<Position>? _locSub;

  @override
  void initState() {
    super.initState();
    widget.controller?._state = this;
    final fb = widget.fallbackPolyline;
    if (fb != null && fb.isNotEmpty) {
      _route = decodePolyline(fb);
      _remaining = remainingDistances(_route);
    }
    _loadPucks();
    WidgetsBinding.instance.addObserver(this);
    _voice.init().then((_) {
      if (!mounted) return;
      setState(() => _voiceMuted = _voice.muted);
      _announcer.language = _voice.language;
      // The first route may already have been fetched in English; fetch it again
      // so the instructions, and so the prompts, are in the driver's language.
      if (_voice.language != VoiceLanguage.english) _fetchRoute();
    });
    _primeLocation();
    // background: true keeps the fix coming when the driver switches to Google
    // Maps or locks the screen — otherwise the route and ETA freeze mid-trip.
    _locSub = LocationService.liveLocation(
      background: true,
      notificationText: 'Navigating to your next stop'.tr,
    ).listen(_onPosition, onError: (_) {});
    // A reroute (off the line by more than NavThresholds.offRouteM) fetches a
    // new route at once; otherwise the route — and its traffic ETA — is only
    // refreshed every [routeRefreshEvery]. It was every 30 s, for a route that
    // had not changed.
    _routeTimer = Timer.periodic(routeRefreshEvery, (_) => _fetchRoute());
  }

  @override
  void didUpdateWidget(covariant NavMapPanel old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) {
      if (identical(old.controller?._state, this)) old.controller?._state = null;
      widget.controller?._state = this;
    }
    if (old.leg.label != widget.leg.label) _loadDestGlyph();
    if (old.leg.key != widget.leg.key) {
      // New destination (pickup→drop, or the rider added a stop) — start clean.
      _route = [];
      _remaining = [];
      _steps = [];
      _stepEnds = const [];
      _progress = null;
      _etaMin = null;
      _distKm = null;
      _legTotalM = null;
      _arrived = false;
      _arrivalNotice = false;
      _arrivalNoticeTimer?.cancel();
      _routeFailed = false;
      _offRouteStrikes = 0;
      _following = true;
      _overview = false;
      // A new destination starts announcements over. Deliberately NOT done on
      // the periodic route refresh: steps are keyed by start + instruction, so a
      // refreshed but unchanged step is recognised and not announced twice.
      _announcer.reset();
      _tollWatcher.reset();
      _fetchRoute();
    }
  }

  @override
  void dispose() {
    // Stop mid-sentence rather than let a stale instruction play on after the
    // driver has left this screen.
    WidgetsBinding.instance.removeObserver(this);
    if (identical(widget.controller?._state, this)) widget.controller?._state = null;
    _voice.dispose();
    _locSub?.cancel();
    _routeTimer?.cancel();
    _arrivalNoticeTimer?.cancel();
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _handedOff) {
      // Back from Google Maps: this app's guidance takes over again.
      _handedOff = false;
    }
  }

  Future<void> _primeLocation() async {
    final p = await LocationService.getCurrentLocation();
    if (p != null) _onPosition(p);
  }

  // Flat destination glyph for the current leg (dot, square or numbered stop).
  BitmapDescriptor? _destGlyph;
  String? _destGlyphKey;
  double? _dpr;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (dpr != _dpr) {
      _dpr = dpr;
      _loadDestGlyph();
    }
  }

  Future<void> _loadDestGlyph() async {
    final dpr = _dpr;
    if (dpr == null) return;
    final key = '${widget.leg.label}@$dpr';
    if (key == _destGlyphKey) return;
    _destGlyphKey = key;
    // Until the new leg's glyph is drawn, show its fallback pin — never the
    // previous leg's glyph, which would mark a drop as a pickup.
    // No setState: both callers (a dependency or widget change) rebuild next.
    _destGlyph = null;
    final d = await PlaceMarkers.forLeg(widget.leg.label, dpr);
    if (!mounted || _destGlyphKey != key) return;
    setState(() => _destGlyph = d);
  }

  Future<void> _loadPucks() async {
    final v = await NavPuck.vehicle(widget.vehicleType);
    final c = await NavPuck.chevron();
    if (!mounted) return;
    setState(() { _puckVehicle = v; _puckChevron = c; });
  }

  /// True while we are actively guiding — route loaded, not yet arrived. Drives
  /// both the marker shape and whether the camera tilts into nav mode.
  bool get _navigating => !_arrived && _route.length > 1;

  /// Camera for turn-by-turn: tilted, rotated to travel direction, and aimed a
  /// little AHEAD of the driver so the road they are about to drive fills the
  /// screen instead of the road behind them.
  ///
  /// Zoom tightens approaching a manoeuvre and relaxes afterwards, which is the
  /// behaviour that makes junctions legible without the driver pinching.
  CameraPosition _navCamera(LatLng me) {
    final toTurn = _progress?.toManeuverM;
    double zoom = 16.5;
    if (toTurn != null) {
      if (toTurn < 120) {
        zoom = 18;
      } else if (toTurn < 350) {
        zoom = 17.2;
      }
    }
    // Bias the target forward along the current heading so the puck sits low in
    // frame. Scaled to zoom: less shift when zoomed in, or the puck falls off.
    final aheadM = toTurn != null && toTurn < 120 ? 25.0 : 70.0;
    final rad = _camBearing * math.pi / 180;
    const mPerDegLat = 111320.0;
    final dLat = (aheadM * math.cos(rad)) / mPerDegLat;
    final dLng = (aheadM * math.sin(rad)) /
        (mPerDegLat * math.cos(me.latitude * math.pi / 180));
    return CameraPosition(
      target: LatLng(me.latitude + dLat, me.longitude + dLng),
      zoom: zoom,
      tilt: 55,
      bearing: _camBearing,
    );
  }

  void _onPosition(Position p) {
    if (!mounted) return;
    final me = LatLng(p.latitude, p.longitude);
    final first = _me == null;
    widget.onPosition?.call(me);

    setState(() {
      _me = me;
      if (p.heading.isFinite && p.heading >= 0) _heading = p.heading;
      if (_route.length > 1) {
        _progress = computeProgress(
          me: me, route: _route, remaining: _remaining, steps: _steps, stepEnds: _stepEnds,
        );
      }
    });

    if (_following) {
      // Only rotate the map when actually moving. GPS heading is noise at a
      // standstill, and letting it drive the camera makes the whole world spin
      // while the driver waits at a light.
      final moving = p.speed.isFinite && p.speed > 1.5; // ~5.4 km/h
      if (_navigating && moving) {
        _camBearing = lerpBearing(_camBearing, _heading, 0.35);
      }
      _move(
        _navigating
            ? CameraUpdate.newCameraPosition(_navCamera(me))
            // The first fix also zooms in: the camera may have started on
            // the zone or all of India.
            : first
                ? CameraUpdate.newLatLngZoom(me, 15)
                : CameraUpdate.newLatLng(me),
      );
    }

    _checkArrival(me);
    _checkToll(me);
    _checkStationary(me);
    _announce();
    _checkOffRoute();

    if (first) _fetchRoute();
  }

  void _checkToll(LatLng me) {
    if (widget.onTollRoad == null) return;
    final reached = _tollWatcher.update(active: _progress?.activeStep);
    if (reached == null) return;
    widget.onTollRoad!(reached);
    // Said as well as shown: the driver is watching the road, not the phone.
    // Any turn instruction on the same fix is spoken after this and wins.
    if (_maySpeak) _voice.say(NavAnnouncer.tollPhrase(_announcer.language));
  }

  /// The arrival key: this ride (or this map) and this leg.
  String get _arrivalKey => ArrivalNotices.keyOf(widget.noticeScope, widget.leg.key);

  /// Inside the destination geofence: arrived, for the rest of this leg.
  ///
  /// "You have reached …" — the host's nudge, the spoken line and, with no
  /// host to nudge, the map's own green strip — comes once per ride and leg,
  /// for [arrivalNoticeFor]. Every later fix at the pickup changes nothing,
  /// and nor does opening the ride screen again: the arrival is remembered
  /// across screens (see [ArrivalNotices]). The strip used to sit over the top
  /// of the map for the whole wait at the pickup.
  void _checkArrival(LatLng me) {
    final target = widget.leg.target;
    if (target == null || _arrived) return;
    if (metersBetween(me, target) > NavThresholds.arrivalM) return;
    final fresh = widget.noticeScope.isEmpty ? true : ArrivalNotices.claim(_arrivalKey);
    setState(() {
      _arrived = true;
      _arrivalNotice = fresh && widget.onArrived == null;
    });
    if (!fresh) {
      // Already said on an earlier screen for this ride: not again.
      _announcer.markArrived();
      return;
    }
    _arrivalNoticeTimer?.cancel();
    if (_arrivalNotice) {
      _arrivalNoticeTimer = Timer(arrivalNoticeFor, () {
        if (mounted) setState(() => _arrivalNotice = false);
      });
    }
    widget.onArrived?.call();
  }

  void _checkStationary(LatLng me) {
    final anchor = _stationaryAnchor;
    if (anchor == null || metersBetween(me, anchor) > NavThresholds.stationaryM) {
      _stationaryAnchor = me;
      _stationarySince = DateTime.now();
      if (_stationary) setState(() => _stationary = false);
      return;
    }
    final stoppedFor = DateTime.now().difference(_stationarySince).inSeconds;
    final isStopped = stoppedFor >= NavThresholds.stationarySec && !_arrived;
    if (isStopped != _stationary) setState(() => _stationary = isStopped);
  }

  void _checkOffRoute() {
    final pr = _progress;
    if (pr == null || _route.length < 2 || _rerouting) return;
    if (pr.offRouteM > NavThresholds.offRouteM) {
      _offRouteStrikes++;
      // Three consecutive bad fixes, so a single GPS jump cannot trigger a
      // reroute storm in an urban canyon.
      if (_offRouteStrikes >= NavThresholds.offRouteStrikes) {
        _offRouteStrikes = 0;
        _fetchRoute(reroute: true);
      }
    } else {
      _offRouteStrikes = 0;
    }
  }

  Future<void> _fetchRoute({bool reroute = false}) async {
    final me = _me;
    if (me == null || !widget.leg.isValid || !mounted) return;
    if (reroute) setState(() => _rerouting = true);
    try {
      final d = await DriverApiService.getDirections(
        originLat: me.latitude, originLng: me.longitude,
        destLat: widget.leg.destLat!, destLng: widget.leg.destLng!,
        steps: true,
        language: _announcer.language,
      );
      if (!mounted) return;
      if (reroute && d['error'] == null) {
        final phrase = _announcer.rerouted();
        if (phrase != null && _maySpeak) _voice.say(phrase);
      }
      final enc = (d['polyline'] as String?) ?? '';
      final rawSteps = (d['steps'] as List?) ?? const [];
      setState(() {
        _routeFailed = enc.isEmpty && _route.length < 2;
        if (enc.isNotEmpty) {
          _route = decodePolyline(enc);
          _remaining = remainingDistances(_route);
          final legLength = _remaining.isNotEmpty ? _remaining.first : 0.0;
          // First route for this leg sets the baseline. A later reroute can be
          // LONGER than the original (detour, wrong turn) — grow the baseline
          // then, otherwise the bar would pin at 0% for the rest of the trip.
          if (_legTotalM == null || legLength > _legTotalM!) _legTotalM = legLength;
        }
        _steps = rawSteps
            .map((e) => NavStep.fromJson(Map<String, dynamic>.from(e as Map)))
            .whereType<NavStep>()
            .toList();
        _stepEnds = stepEndIndices(_route, _steps);
        _etaMin = (d['durationMin'] as num?)?.toInt();
        _distKm = (d['distanceKm'] as num?)?.toDouble();
        if (_route.length > 1) {
          _progress = computeProgress(
            me: me, route: _route, remaining: _remaining, steps: _steps, stepEnds: _stepEnds,
          );
        }
      });
    } catch (_) {
      // Keep the last good route and ETA rather than blanking the screen.
      if (mounted && _route.length < 2 && !_routeFailed) setState(() => _routeFailed = true);
    } finally {
      if (mounted && reroute) setState(() => _rerouting = false);
    }
  }

  Future<bool> _openExternal() async {
    if (!widget.leg.isValid) return false;
    final lat = widget.leg.destLat, lng = widget.leg.destLng;
    final uri = Uri.parse('google.navigation:q=$lat,$lng&mode=d');
    final web = Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$lat,$lng&travelmode=driving');
    // Try the native Google Maps intent directly and fall back only if it fails.
    // Gating on canLaunchUrl meant Android 11+ (no query declared for this
    // scheme) ALWAYS answered no, so drivers always got browser Maps instead
    // of the Maps app and its turn-by-turn voice guidance.
    // Google Maps speaks from here on; this voice stops mid-sentence and stays
    // quiet until the driver returns to the app.
    _handedOff = true;
    _voice.stop();
    var opened = false;
    try { opened = await launchUrl(uri); } catch (_) { opened = false; }
    if (!opened) {
      try { opened = await launchUrl(web, mode: LaunchMode.externalApplication); } catch (_) { opened = false; }
    }
    // Nothing opened: nothing else is guiding, so this voice carries on.
    if (!opened) _handedOff = false;
    return opened;
  }

  bool get _maySpeak => !_voiceMuted && !_handedOff;

  /// The banner on the last stretch, where the destination is what lies ahead.
  String _arriveText(String label) => _announcer.language == VoiceLanguage.hindi
      ? '${NavAnnouncer.spokenLabel(label, VoiceLanguage.hindi)} पर पहुँचें'
      : _announcer.language == VoiceLanguage.gujarati
          ? '${NavAnnouncer.spokenLabel(label, VoiceLanguage.gujarati)} પર પહોંચો'
          : 'Arrive at the ${NavAnnouncer.spokenLabel(label, VoiceLanguage.english)}';

  void _announce() {
    final p = _progress;
    final current = p?.activeStep;
    // As the drive begins, where to go now: the opening "Head north on ...".
    String? phrase;
    if (!_arrived && current != null && _steps.isNotEmpty && identical(current, _steps.first)) {
      phrase = _announcer.depart(current);
    }
    // Then the turn ahead — the step after the one being driven, which begins
    // where it ends. The current step's own instruction is the turn already
    // taken: counting down to it said "turn left" as the driver came up to a
    // right turn.
    phrase ??= _announcer.update(
      step: p?.nextStep,
      toManeuverM: p?.toManeuverM ?? double.infinity,
      arrived: _arrived,
      destinationLabel: widget.leg.label,
    );
    // Worked out even while silent, so a muted or handed-off stretch does not
    // leave a backlog of stale prompts to blurt out when the voice returns.
    if (phrase != null && _maySpeak) _voice.say(phrase);
  }

  Future<void> _toggleVoice() async {
    final next = !_voiceMuted;
    setState(() => _voiceMuted = next);
    await _voice.setMuted(next);
  }

  /// Every camera move goes through here.
  void _move(CameraUpdate u) {
    _lastCamera = u;
    _ctrl?.animateCamera(u);
  }

  void _recenter() {
    // Tapping Recenter means no finger is on the map. Resetting here recovers
    // from a pointer-up that was lost (app backgrounded mid-gesture), which
    // would otherwise leave every later programmatic move looking like a pan.
    _mapPointers = 0;
    setState(() { _following = true; _overview = false; });
    final me = _me;
    if (me != null) {
      // Straight back into the driving view while navigating — a flat
      // zoom-to-point kept the tilt and bearing of wherever the map was left.
      _move(_navigating ? CameraUpdate.newCameraPosition(_navCamera(me)) : CameraUpdate.newLatLngZoom(me, 16));
    } else if (widget.leg.target != null) {
      // No fix yet: at least show where the driver is going.
      _move(CameraUpdate.newLatLngZoom(widget.leg.target!, 15));
    }
  }

  /// The whole way ahead — the driver, the route still to drive and the
  /// destination — on screen; tapped again, back to following.
  void _toggleOverview() {
    if (_overview) {
      _recenter();
      return;
    }
    final pts = <LatLng>[
      ...(_ahead.length > 1 ? _ahead : _route),
      if (_me != null) _me!,
      if (widget.leg.target != null) widget.leg.target!,
    ];
    final b = boundsFromPoints(pts);
    if (b == null) return;
    setState(() { _following = false; _overview = true; });
    // One point (or all the same): a bounds of no size zooms to the street
    // level of a single house. Show that place instead.
    final flat = b.southwest == b.northeast;
    _move(flat ? CameraUpdate.newLatLngZoom(b.southwest, 15) : CameraUpdate.newLatLngBounds(b, 60));
  }

  /// Fraction of this leg covered, 0..1. Null until a route exists.
  double? get _tripFraction {
    final total = _legTotalM;
    if (total == null || total <= 0) return null;
    if (_arrived) return 1;
    final remaining = _progress?.remainingM;
    if (remaining == null) return null;
    return (1 - remaining / total).clamp(0.0, 1.0);
  }

  // ── Only the way still to drive is drawn ──
  // The road already driven used to stay on the map as a dimmed grey line; a
  // nav line that shortens as the driver goes is the Google / Uber look, and
  // the one thing on the map that needs reading at a glance.
  List<LatLng> get _ahead {
    final i = _progress?.nearestIndex ?? 0;
    if (_route.isEmpty) return const [];
    return _route.sublist(math.min(i, _route.length - 1));
  }

  @override
  Widget build(BuildContext context) {
    final leg = widget.leg;
    final dest = leg.target;
    // Before GPS answers (and with no destination): the last fix this phone
    // had, else the driver's zone, else all of India — never a made-up city.
    final near = _me ?? dest;
    final start = near != null ? CameraPosition(target: near, zoom: 15) : MapStart.initial();
    final step = _progress?.activeStep;
    // What the banner shows: the turn ahead, or the destination on the last
    // stretch — never the turn that led onto this road.
    final next = _progress?.nextStep;
    final bannerText = next?.instruction ?? _arriveText(leg.label);
    final bannerKind = next != null ? maneuverKind(next.maneuver) : 'arrive';

    // Resolved once per build: the map style and every route colour must agree,
    // or a dark basemap ends up with a light-theme route drawn on it.
    final night = useNightMap(context);

    return SizedBox(
      height: widget.height,
      child: Stack(children: [
        // A real finger on the map is the only reliable signal that the DRIVER
        // moved the camera. onCameraMoveStarted cannot tell: the plugin receives
        // the native move reason and drops it, so our own animateCamera calls
        // fire it too. Keying "stop following" off that callback alone made the
        // nav camera switch itself off after its very first move, and made the
        // Recenter button undo itself instantly. Pointers, not callbacks.
        Listener(
          onPointerDown: (_) => _mapPointers++,
          onPointerUp: (_) => _mapPointers = math.max(0, _mapPointers - 1),
          onPointerCancel: (_) => _mapPointers = math.max(0, _mapPointers - 1),
          child: GoogleMap(
          initialCameraPosition: start,
          onMapCreated: (c) {
            _ctrl = c;
            if (_me != null) c.animateCamera(CameraUpdate.newLatLngZoom(_me!, 16));
          },
          onCameraMoveStarted: () {
            // Only a gesture stops following — see the Listener above. A
            // hand on the map also ends the overview: it is the driver's view
            // now, and Recenter is the way back.
            if (_mapPointers > 0 && (_following || _overview)) {
              setState(() { _following = false; _overview = false; });
            }
          },
          onCameraMove: (pos) {
            // Only repaint when the width bucket actually changes — this fires
            // continuously during a pinch and a setState per frame would make
            // the gesture stutter.
            if (routeWidthForZoom(pos.zoom) != routeWidthForZoom(_zoom)) {
              setState(() => _zoom = pos.zoom);
            } else {
              _zoom = pos.zoom;
            }
          },
          style: night ? kMapStyleNight : kMapStyleDay,
          // Centres the camera — and so the driver's own position while
          // following — in the part of the map not covered by the page's top bar
          // and bottom sheet. Without it a full-screen map put the driver's puck
          // at the middle of the screen, behind the sheet.
          padding: EdgeInsets.only(top: widget.topInset, bottom: widget.bottomInset + 8),
          trafficEnabled: true,
          // None of Google's own buttons: the map has exactly its three (see
          // "Map controls"). The compass popped up over the route card each
          // time the map turned with the road, and tapping it fought the
          // driving camera, which turns the map straight back.
          myLocationButtonEnabled: false,
          zoomControlsEnabled: false,
          mapToolbarEnabled: false,
          compassEnabled: false,
          indoorViewEnabled: false,
          markers: {
            if (_me != null)
              Marker(
                markerId: const MarkerId('me'),
                position: _me!,
                // The map is already rotated to the travel direction while
                // navigating, so the puck only needs the residual angle;
                // otherwise it would double-rotate and point sideways.
                rotation: _navigating ? _heading - _camBearing : _heading,
                flat: true,
                anchor: const Offset(0.5, 0.5),
                icon: (_navigating ? _puckChevron : _puckVehicle)
                    ?? _puckVehicle
                    ?? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
                infoWindow: InfoWindow(title: 'You'.tr),
              ),
            if (dest != null)
              Marker(
                markerId: const MarkerId('dest'),
                position: dest,
                // Flat glyphs sit ON the point; a teardrop pin points with its tip.
                anchor: _destGlyph != null ? const Offset(0.5, 0.5) : const Offset(0.5, 1.0),
                icon: _destGlyph ?? PlaceMarkers.fallbackForLeg(leg.label),
                infoWindow: InfoWindow(title: leg.label, snippet: leg.destAddress),
              ),
          },
          polylines: routePolylines(
            ahead: _ahead,
            night: night,
            zoom: _zoom,
            // No road to follow (directions failed, or none exists): the
            // straight way there, dashed and thin so it never passes for one.
            direct: _route.length < 2 && _routeFailed && !_arrived && _me != null && dest != null
                ? [_me!, dest]
                : null,
          ),
        ),
        ),

        // ── Manoeuvre banner ──
        if (step != null && !_arrived)
          Positioned(
            top: widget.topInset, left: 10, right: 10,
            // Compact (client ask, Dec 2026): one line of text, a smaller
            // glyph and distance — less of the road hidden under it.
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: AppColors.primary,
                borderRadius: BorderRadius.circular(12),
                boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 8)],
              ),
              child: Row(children: [
                _ManeuverGlyph(kind: bannerKind, compact: true),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        formatDistance(_progress?.toManeuverM ?? step.distanceM.toDouble()),
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: Colors.white),
                      ),
                      Text(
                        bannerText,
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, height: 1.2, color: Colors.white),
                      ),
                    ],
                  ),
                ),
                if (_steps.length > 1)
                  GestureDetector(
                    onTap: () => setState(() => _showSteps = !_showSteps),
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Icon(_showSteps ? Icons.expand_less : Icons.expand_more,
                          color: Colors.white70, size: 22),
                    ),
                  ),
              ]),
            ),
          ),

        // ── Full step list ──
        if (_showSteps && _steps.isNotEmpty && !_arrived)
          Positioned(
            top: widget.topInset + 56, left: 10, right: 10,
            child: Container(
              constraints: const BoxConstraints(maxHeight: 190),
              decoration: BoxDecoration(
                color: AppColors.white,
                borderRadius: BorderRadius.circular(12),
                boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 8)],
              ),
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(vertical: 6),
                shrinkWrap: true,
                itemCount: _steps.length,
                separatorBuilder: (_, __) => Divider(height: 1, color: AppColors.divider),
                itemBuilder: (_, i) {
                  final s = _steps[i];
                  // The turn ahead is the one to pick out, as on the banner.
                  final active = identical(s, next ?? step);
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Row(children: [
                      _ManeuverGlyph(kind: maneuverKind(s.maneuver), small: true, dark: true),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(s.instruction,
                            maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                              color: active ? AppColors.primaryInk : AppColors.textDark,
                            )),
                      ),
                      const SizedBox(width: 8),
                      Text(formatDistance(s.distanceM.toDouble()),
                          style: TextStyle(fontSize: 11, color: AppColors.textGrey)),
                    ]),
                  );
                },
              ),
            ),
          ),

        // ── Leg header (destination + ETA) ──
        if (widget.showHeader)
          Positioned(
            top: (step != null && !_arrived) ? widget.topInset + 56 : widget.topInset,
            left: 10, right: 10,
            child: (_showSteps && !_arrived)
                ? const SizedBox.shrink()
                : Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: AppColors.white,
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 8)],
                    ),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Row(children: [
                      Icon(Icons.navigation, size: 18, color: AppColors.primaryInk),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(children: [
                              Text('To {place}'.trf({'place': navLegLabel(leg.label)}),
                                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: AppColors.textGrey)),
                              if (_tripFraction != null) ...[
                                const SizedBox(width: 6),
                                Text('{n}% covered'.trf({'n': (_tripFraction! * 100).round()}),
                                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: AppColors.primaryInk)),
                              ],
                            ]),
                            Text(leg.destAddress.isNotEmpty ? leg.destAddress : 'Destination'.tr,
                                maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                          ],
                        ),
                      ),
                      if (_etaMin != null) ...[
                        const SizedBox(width: 8),
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(formatMinutes(_etaMin!),
                                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: AppColors.primaryInk)),
                            Text(
                              _progress != null && _progress!.remainingM > 0
                                  ? formatDistance(_progress!.remainingM)
                                  : '${(_distKm ?? 0).toStringAsFixed(1)} km',
                              style: TextStyle(fontSize: 10, color: AppColors.textGrey),
                            ),
                          ],
                        ),
                      ],
                    ]),
                    // Trip progress — how much of this leg is behind the driver.
                    if (_tripFraction != null) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: _tripFraction,
                          minHeight: 5,
                          backgroundColor: AppColors.divider,
                          valueColor: AlwaysStoppedAnimation(
                            _arrived ? AppColors.green : AppColors.primaryInk,
                          ),
                        ),
                      ),
                    ],
                    ]),
                  ),
          ),

        // ── Status strips ──
        if (_rerouting) _strip(top: widget.topInset + 56, color: AppColors.orange, icon: Icons.autorenew, text: 'Off route — finding a new way'.tr),
        if (_stationary && !_rerouting) _strip(top: widget.topInset + 56, color: AppColors.textGrey, icon: Icons.pause_circle_outline, text: 'Not moving — tap if you need help'.tr),
        // Brief, once per ride and leg, and only when no screen around the
        // map says it already (the trip screens show their own nudge). It
        // used to stay over the map for the whole wait at the pickup.
        if (_arrivalNotice)
          _strip(top: widget.topInset, color: AppColors.green, icon: Icons.check_circle,
              key: const Key('map-arrival-strip'),
              text: 'You have reached {place}'.trf({'place': navLegLabel(leg.label)})),

        // ── Map controls ──
        // One column of exactly three, bottom right, just above the sheet:
        // follow, the whole way ahead, and the voice. The full-width "Go to
        // Pickup" bar that floated over the bottom of the map now sits in the
        // trip sheet's button row, and Google's own compass is off.
        // Never higher than [topInset]: with the sheet at its tallest on a
        // small phone the column would run off the top of the screen.
        Positioned(
          right: 10, bottom: _controlsBottom(),
          child: Column(key: const Key('map-controls'), children: [
            // Lit when the map has stopped following — the button to press.
            _circleBtn(
              key: const Key('map-recenter'),
              icon: _following ? Icons.my_location_rounded : Icons.navigation_rounded,
              tooltip: 'Recenter'.tr,
              onTap: _recenter,
              active: !_following,
            ),
            const SizedBox(height: mapButtonGap),
            _circleBtn(
              key: const Key('map-overview'),
              icon: _overview ? Icons.zoom_in_map_rounded : Icons.zoom_out_map_rounded,
              tooltip: 'Fit route'.tr,
              onTap: _toggleOverview,
              active: _overview,
            ),
            const SizedBox(height: mapButtonGap),
            // Remembered across rides: a driver who mutes it does not want to
            // turn it off again on every trip.
            _circleBtn(
              key: const Key('map-voice'),
              icon: _voiceMuted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              tooltip: _voiceMuted ? 'Turn voice guidance on'.tr : 'Mute voice guidance'.tr,
              onTap: _toggleVoice,
              muted: _voiceMuted,
            ),
          ]),
        ),
      ]),
    );
  }

  /// Where the button column sits (see "Map controls").
  double _controlsBottom() {
    const col = 3 * mapButtonSize + 2 * mapButtonGap;
    final want = widget.bottomInset + 12;
    final highest = widget.height - widget.topInset - col;
    return math.max(0.0, math.min(want, highest));
  }

  Widget _strip({required double top, required Color color, required IconData icon, required String text, Key? key}) =>
      Positioned(
        top: top, left: 10, right: 10,
        child: Container(
          key: key,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(10),
            boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 6)],
          ),
          child: Row(children: [
            Icon(icon, size: 17, color: Colors.white),
            const SizedBox(width: 8),
            Expanded(child: Text(text,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: Colors.white))),
          ]),
        ),
      );

  /// A 44 pt round map button. Lit (brand blue) when it is the one to press,
  /// otherwise the surface colour, so it reads on the day and the night map.
  Widget _circleBtn({
    required Key key,
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool active = false,
    bool muted = false,
  }) =>
      Tooltip(
        key: key,
        message: tooltip,
        child: Semantics(
          button: true,
          label: tooltip,
          excludeSemantics: true,
          child: Material(
            color: active ? AppColors.primary : AppColors.white,
            shape: CircleBorder(side: BorderSide(color: AppColors.divider.withValues(alpha: active ? 0 : 0.9))),
            elevation: 4,
            shadowColor: Colors.black45,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: SizedBox(
                width: mapButtonSize, height: mapButtonSize,
                child: Icon(icon, size: 22,
                    color: active ? Colors.white : (muted ? AppColors.textGrey : AppColors.primaryInk)),
              ),
            ),
          ),
        ),
      );
}

/// The route on the map, Google / Uber style: a thick brand-blue core over a
/// darker casing, round at the ends and at every bend, drawn for the way still
/// ahead only. With no route at all, [direct] — the straight way there — is
/// drawn instead: thin, dashed and muted, so it never passes for a road.
Set<Polyline> routePolylines({
  required List<LatLng> ahead,
  required bool night,
  required double zoom,
  List<LatLng>? direct,
}) => {
  // The casing is what gives the line its crisp edge against the basemap and
  // the traffic colours; a single flat line reads as a scribble.
  if (ahead.length > 1)
    Polyline(
      polylineId: const PolylineId('route_casing'),
      points: ahead,
      color: routeCasingColor(night),
      width: casingWidthForZoom(zoom).round(),
      startCap: Cap.roundCap,
      endCap: Cap.roundCap,
      jointType: JointType.round,
      zIndex: 2,
    ),
  if (ahead.length > 1)
    Polyline(
      polylineId: const PolylineId('route_core'),
      points: ahead,
      color: routeCoreColor(night),
      width: routeWidthForZoom(zoom).round(),
      startCap: Cap.roundCap,
      endCap: Cap.roundCap,
      jointType: JointType.round,
      zIndex: 3,
    ),
  if (ahead.length < 2 && direct != null && direct.length > 1)
    Polyline(
      polylineId: const PolylineId('route_direct'),
      points: direct,
      color: routeDirectColor(night),
      width: directWidth,
      patterns: [PatternItem.dash(18), PatternItem.gap(12)],
      jointType: JointType.round,
      geodesic: true,
      zIndex: 1,
    ),
};

/// Turn glyph for a manoeuvre. Drawn, not emoji, so it recolours and scales.
class _ManeuverGlyph extends StatelessWidget {
  final String kind;
  final bool small;
  final bool dark;
  /// The banner's size: between [small] (the step list) and the old 30.
  final bool compact;
  const _ManeuverGlyph({required this.kind, this.small = false, this.dark = false, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final size = small ? 18.0 : compact ? 24.0 : 30.0;
    final color = dark ? AppColors.primary : Colors.white;
    IconData icon;
    switch (kind) {
      case 'left': icon = Icons.turn_left; break;
      case 'right': icon = Icons.turn_right; break;
      case 'slight-left': icon = Icons.turn_slight_left; break;
      case 'slight-right': icon = Icons.turn_slight_right; break;
      case 'sharp-left': icon = Icons.turn_sharp_left; break;
      case 'sharp-right': icon = Icons.turn_sharp_right; break;
      case 'uturn': icon = Icons.u_turn_left; break;
      case 'roundabout': icon = Icons.roundabout_left; break;
      case 'merge': icon = Icons.merge; break;
      case 'arrive': icon = Icons.place; break;
      case 'depart': icon = Icons.navigation; break;
      default: icon = Icons.straight;
    }
    return Icon(icon, size: size, color: color);
  }
}

/// A leg's label as shown ("Pickup", "Stop 2", "Drop") in the app's language.
/// The label itself stays English: the destination marker keys off it.
String navLegLabel(String label) {
  final stop = RegExp(r'^Stop (\d+)$').firstMatch(label);
  if (stop != null) return 'Stop {n}'.trf({'n': stop.group(1)});
  return label.tr;
}
