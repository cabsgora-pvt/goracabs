import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/app_config.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../providers/user_provider.dart';
import '../services/api_service.dart';
import '../services/live_location_share.dart';
import '../services/payment_service.dart';
import '../services/permission_gate.dart';
import '../services/push_open.dart';
import '../services/push_service.dart' show PushPermission;
import '../services/sign_out.dart';
import '../services/route_observer.dart';
import '../services/update_gate.dart';
import '../utils/active_ride.dart';
import '../utils/geo.dart';
import '../utils/home_services.dart';
import '../utils/rating_prompt.dart';
import '../utils/ride_payable.dart';
import '../utils/recent_places.dart';
import '../utils/saved_places.dart';
import '../utils/vehicle_marker.dart';
import '../widgets/home_ending.dart';
import '../widgets/popular_places.dart';
import '../widgets/premium.dart';
import '../widgets/ride_ui/ride_ui.dart';
import 'active_ride_screen.dart';
import 'live_trip_details_screen.dart' show rideWhen;
import 'welcome_screen.dart';
import 'signup_screen.dart';
import 'rating_screen.dart';
import 'taxi_booking_screen.dart';
import 'outstation_screen.dart';
import 'rental_screen.dart';
import 'hire_driver_screen.dart';
import 'parcel_booking_screen.dart';
import 'inquiry_screen.dart';
import 'wallet_screen.dart';
import 'ride_history_screen.dart';
import 'support_screen.dart';
import 'settings_screen.dart';
import 'profile_screen.dart';
import 'offers_screen.dart';
import 'notifications_screen.dart';
import '../widgets/account_hold.dart';
import '../widgets/app_open_popup.dart';
import '../utils/map_styles.dart';
import '../utils/map_start.dart';
import 'legal_screens.dart' show shareInvite;

// FavouritePlace moved to utils/saved_places.dart (with the server sync); it
// is still reachable from here.
export '../utils/saved_places.dart' show FavouritePlace;

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  /// Tests: the next home opens the current ride by itself again, as on a
  /// fresh app start.
  @visibleForTesting
  static void debugResetAutoResume() => _HomeScreenState._autoResumed = false;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

/// The labels a place can be saved as. 'Others' (saved by older builds) is
/// still shown and opened, just no longer offered.
///
/// These are the keys stored in prefs ('fav_locations') and stay English;
/// [savedPlaceLabel] is what the rider reads.
const kSavedPlaceLabels = ['Home', 'Work', 'Office', 'Other'];

/// A saved place's label in the app's language: "Home" → "घर" in Hindi.
/// ('Home' alone is the bottom-bar tab; the saved place has its own key,
/// "Saved place: Home".) A label the app does not know is shown as stored.
String savedPlaceLabel(String label) {
  final key = 'Saved place: $label';
  final t = key.tr;
  return t == key ? label.tr : t;
}

/// Why the home screen has no GPS fix, for the banner that says so.
enum HomeLocationIssue { none, gpsOff, denied, deniedForever }

/// Coordinates for a legacy (address-only) favourite: the address's top Places
/// match, biased to [near]; null when nothing is found.
Future<FavouritePlace?> resolveFavouriteCoords(FavouritePlace p, {LatLng? near}) async {
  try {
    final session = PlacesSession();
    final r = await ApiService.placesSearch(p.address,
        lat: near?.latitude, lng: near?.longitude, sessionToken: session.token);
    if (r.predictions.isEmpty) return null;
    final id = (r.predictions.first['placeId'] ?? '').toString();
    if (id.isEmpty) return null;
    final d = await ApiService.placeDetails(id, sessionToken: session.token);
    if (d == null) return null;
    return FavouritePlace(p.address, lat: d['lat'] as double, lng: d['lng'] as double);
  } catch (_) {
    return null;
  }
}

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver, RouteAware {
  int _currentIndex = 0;
  late PageController _promoController;
  Timer? _promoTimer;
  // Active ride guard — user can't book a new ride while one is in progress
  // (GET /rides/active). The banner shows [_activeRide]; [_blocksBooking] is
  // the server's say on whether a new booking must wait (a ride under review
  // for half an hour no longer blocks one).
  Map<String, dynamic>? _activeRide;
  bool _blocksBooking = false;
  // The rider's own recent drop-offs (newest first, each place once), from the
  // first page of the ride history (/rides/user?limit=20), read at start and
  // when a ride ends. Replaces a hardcoded Pune/Delhi list; the section is
  // hidden when the rider has none. See utils/recent_places.dart.
  List<Map<String, dynamic>> _recentPlaces = const [];
  // Recent places the rider removed (kept on this phone).
  List<Map<String, dynamic>> _hiddenRecents = const [];

  /// The recents shown: the first three not removed and not where the rider
  /// is now (the pickup) — removing one brings up the next.
  List<Map<String, dynamic>> get _recentDrops {
    final at = _currentLatLng;
    return visibleRecentPlaces(_recentPlaces,
        hidden: _hiddenRecents, here: at == null ? null : (lat: at.latitude, lng: at.longitude));
  }
  static bool _autoResumed = false; // auto-open the active ride once per app launch
  Timer? _activeTimer;
  // Current location for the home mini-map + chip
  LatLng? _currentLatLng;
  String _currentAddress = 'Locating…';
  // Where [_currentAddress] was looked up — the pin may have moved on since.
  LatLng? _addressAt;
  // The rider touched the map (dragged / zoomed it) since the last GPS fix:
  // the centre pin, not the phone's GPS, is then the pickup (see _pinnedPickup).
  bool _pinTouched = false;
  GoogleMapController? _homeMapCtrl;
  // Live nearby-vehicle markers on the home map (Rapido/Ola style)
  // Ambient "vehicles nearby" layer. One shared ticker diffs the set by driver
  // id so persisting vehicles drift to their new fix instead of jumping every
  // 4s poll — rather than 40 separate animation controllers.
  late final AmbientVehicleFleet _fleet;
  Timer? _vehiclesTimer;
  // label → place: 'Home' / 'Work' / 'Office' / 'Other' (and 'Others', saved by
  // builds before Office/Other existed).
  Map<String, FavouritePlace> _favourites = {};
  // Bumped by every save / removal here, so a server answer that was asked
  // for before it never overwrites it.
  int _favEdits = 0;
  // No GPS fix and why (banner with "Open settings").
  HomeLocationIssue _locIssue = HomeLocationIssue.none;
  // Another page covers home (RouteAware) / the app is in the background.
  bool _covered = false;
  bool _backgrounded = false;
  Timer? _homeGeoDebounce;
  // Admin-managed app config (banners / places / whyChooseUs)
  Map<String, dynamic>? _cfg;
  // Listens for the server saying the account was deleted (see _onUserChanged).
  UserProvider? _userProv;
  bool _signingOut = false;

  // The service tiles: the admin's (app config `services` — label, image,
  // hidden) over the built-in set; see utils/home_services.dart.
  List<Map<String, dynamic>> get _services => homeServicesFrom(_cfg?['services']);

  // Ads from the "Banners" admin page (GET /banners/active), shown after the
  // app-config banners in "Offers for you".
  List<Map<String, dynamic>> _pageBanners = const [];
  // The page the "Offers for you" carousel shows (drives its dots).
  final ValueNotifier<int> _adPage = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    _promoController = PageController(initialPage: 0, viewportFraction: 0.9);
    _startPromoTimer();
    _userProv = context.read<UserProvider>()..addListener(_onUserChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<UserProvider>().loadProfile();
      // A tapped push (ride reminder, lost-item answer) that started the app.
      if (mounted) PushOpen.homeReady(this);
    });
    WidgetsBinding.instance.addObserver(this);
    _checkActiveRide();
    _loadRecentHistory();
    HiddenRecents.load().then((h) {
      if (mounted && h.isNotEmpty) setState(() => _hiddenRecents = h);
    });
    // Re-check periodically so the banner clears when the ride completes/cancels
    _startActiveTimer();
    _fetchCurrentLocation();
    // Live vehicles on the map — first load shortly after location is known,
    // then refresh every few seconds so they appear to move.
    // Markers reach the map through _fleet.listenable (ValueListenableBuilder
    // around the GoogleMap only) — no whole-screen setState every frame.
    _fleet = AmbientVehicleFleet(
      vsync: this,
      duration: const Duration(seconds: 4),
    );
    _loadNearbyVehicles();
    _startVehiclesTimer();
    _loadFavourites();
    ApiService.getAppConfig().then((c) {
      if (mounted) setState(() => _cfg = c);
    });
    ApiService.getHomeBanners().then((b) {
      if (mounted && b.isNotEmpty) setState(() => _pageBanners = b);
    });
  }

  void _setLocIssue(HomeLocationIssue i) {
    if (mounted && _locIssue != i) setState(() => _locIssue = i);
  }

  /// The phone's position for the pickup. [ask]: show the location prompt if
  /// it is needed — at start and from the banner's button only. Coming back to
  /// the app only checks again: the prompt itself pauses and resumes the app,
  /// so asking on every resume asked again right after "Don't allow".
  Future<void> _fetchCurrentLocation({bool ask = true}) async {
    try {
      LocationPermission perm;
      try {
        perm = await Geolocator.checkPermission();
        if (perm == LocationPermission.denied && ask) perm = await PermissionGate.requestLocation();
      } finally {
        // The location prompt is over (or was not needed): the notification
        // prompt may come now — after it, never at the same time.
        if (ask && mounted) PushPermission.locationDone(this);
      }
      if (perm == LocationPermission.deniedForever) return _setLocIssue(HomeLocationIssue.deniedForever);
      if (perm == LocationPermission.denied) return _setLocIssue(HomeLocationIssue.denied);
      if (!await Geolocator.isLocationServiceEnabled()) return _setLocIssue(HomeLocationIssue.gpsOff);
      final pos = await Geolocator.getCurrentPosition(desiredAccuracy: LocationAccuracy.high, timeLimit: const Duration(seconds: 10));
      MapStart.remember(pos.latitude, pos.longitude);
      if (!mounted) return;
      final fix = LatLng(pos.latitude, pos.longitude);
      setState(() {
        _currentLatLng = fix;
        _locIssue = HomeLocationIssue.none;
        // Back on the phone's position: booking reads GPS again.
        _pinTouched = false;
      });
      _homeMapCtrl?.animateCamera(CameraUpdate.newLatLng(fix));
      _loadNearbyVehicles(); // refresh live vehicles for the new location

      // Reverse-geocode for the chip label — unless the rider has dragged the
      // pin elsewhere meanwhile (its own lookup names that spot).
      final addr = await ApiService.reverseGeocode(pos.latitude, pos.longitude);
      if (mounted && addr.isNotEmpty && !_pinTouched) {
        setState(() {
          _currentAddress = addr;
          _addressAt = fix;
        });
      }
    } on LocationServiceDisabledException {
      _setLocIssue(HomeLocationIssue.gpsOff);
    } catch (_) {}
  }

  /// "Open settings" on the location banner: the phone's location switch when
  /// GPS is off, the app's permission page otherwise (a permanent "deny" can
  /// only be undone there). A plain denial asks again first.
  Future<void> _openLocationFix() async {
    try {
      switch (_locIssue) {
        case HomeLocationIssue.gpsOff:
          await Geolocator.openLocationSettings();
        case HomeLocationIssue.denied:
          final p = await PermissionGate.requestLocation();
          if (p == LocationPermission.denied || p == LocationPermission.deniedForever) {
            await Geolocator.openAppSettings();
          } else {
            await _fetchCurrentLocation();
          }
        case HomeLocationIssue.deniedForever:
          await Geolocator.openAppSettings();
        case HomeLocationIssue.none:
          break;
      }
    } catch (_) {}
  }

  Widget _buildLocationBanner() {
    final gpsOff = _locIssue == HomeLocationIssue.gpsOff;
    return Container(
      key: const ValueKey('home-location-banner'),
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 8),
      decoration: BoxDecoration(
        color: AppTheme.orangeSoft.withValues(alpha: Theme.of(context).brightness == Brightness.dark ? 0.15 : 1),
        borderRadius: BorderRadius.circular(RideUi.radius),
        border: Border.all(color: AppTheme.ctaOrange.withValues(alpha: 0.4)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.location_off_rounded, color: AppTheme.ctaOrange, size: 22),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(gpsOff ? 'Location (GPS) is off'.tr : 'Location permission is off'.tr,
                style: RideUi.body(context, size: 14, weight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(
              gpsOff
                  ? 'Turn on location to find vehicles near you — or just type your pickup address.'.tr
                  : 'Allow location to set your pickup automatically — or just type your pickup address.'.tr,
              style: RideUi.caption(context, size: 12.5),
            ),
          ])),
        ]),
        // Wraps (instead of overflowing) when the two labels are long.
        SizedBox(
          width: double.infinity,
          child: Wrap(alignment: WrapAlignment.end, children: [
            TextButton(
              key: const ValueKey('home-location-type'),
              onPressed: _openSearch,
              child: Text('Type pickup'.tr),
            ),
            TextButton(
              key: const ValueKey('home-location-settings'),
              onPressed: _openLocationFix,
              child: Text('Open settings'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
          ]),
        ),
      ]),
    );
  }

  // ── Live nearby vehicles on the home map ───────────────────
  // Sprite lookup + caching now live in utils/vehicle_marker.dart so the
  // idle layer and the assigned-driver marker share one implementation.
  // One request per poll at a time: on a slow network the 4s / 8s timers
  // otherwise stack requests behind each other.
  bool _nearbyInFlight = false;
  bool _activeInFlight = false;

  Future<void> _loadNearbyVehicles() async {
    final at = _currentLatLng;
    if (at == null || !mounted || _nearbyInFlight) return;
    _nearbyInFlight = true;
    try {
      final drivers = await ApiService.getNearbyDrivers(at.latitude, at.longitude, radiusKm: 6);
      if (!mounted) return;
      if (drivers.isEmpty) {
        _fleet.clear();
        return;
      }
      await _fleet.update(drivers);
    } catch (_) {
      // Never let the eye-candy layer break the home screen.
    } finally {
      _nearbyInFlight = false;
    }
  }

  void _startActiveTimer() {
    _activeTimer?.cancel();
    _activeTimer = Timer.periodic(const Duration(seconds: 8), (_) => _checkActiveRide());
  }

  void _startVehiclesTimer() {
    _vehiclesTimer?.cancel();
    _vehiclesTimer = Timer.periodic(const Duration(seconds: 4), (_) => _loadNearbyVehicles());
  }

  // Nothing on this screen is worth polling for while the app is in the
  // background; both polls stop there and catch up the moment it returns.
  //
  // The same goes for when another page is pushed over home (RouteAware): the
  // nearby-vehicle (4 s), active-ride (8 s) and promo (3 s) timers used to keep
  // running under the booking and ride screens.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _backgrounded = true;
      _pausePolls();
    } else if (state == AppLifecycleState.resumed && mounted) {
      _backgrounded = false;
      _resumePolls();
      // Back from the settings page the banner sent the rider to: checked
      // again, never asked again (see _fetchCurrentLocation).
      if (_locIssue != HomeLocationIssue.none) _fetchCurrentLocation(ask: false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      appRouteObserver.unsubscribe(this);
      appRouteObserver.subscribe(this, route);
    }
  }

  @override
  void didPushNext() {
    _covered = true;
    _pausePolls();
  }

  @override
  void didPopNext() {
    _covered = false;
    _resumePolls();
  }

  /// True while the home polls are stopped.
  @visibleForTesting
  bool get pollsPaused => _activeTimer == null && _vehiclesTimer == null && _promoTimer == null;

  void _pausePolls() {
    _activeTimer?.cancel();
    _vehiclesTimer?.cancel();
    _promoTimer?.cancel();
    _activeTimer = null;
    _vehiclesTimer = null;
    _promoTimer = null;
  }

  /// Restarts whatever is stopped — only once home is both visible and in
  /// the foreground — and catches up at once.
  void _resumePolls() {
    if (!mounted || _covered || _backgrounded) return;
    if (_activeTimer == null) {
      _checkActiveRide();
      _startActiveTimer();
    }
    if (_vehiclesTimer == null) {
      _loadNearbyVehicles();
      _startVehiclesTimer();
    }
    if (_promoTimer == null) _startPromoTimer();
  }

  // Finds any in-progress ride (pending/accepted/arrived/ongoing) for the user
  Future<void> _checkActiveRide() async {
    if (_activeInFlight) return;
    _activeInFlight = true;
    try {
      await _checkActiveRideOnce();
    } finally {
      _activeInFlight = false;
    }
    // The admin's app-open popup, once per app start: after this first
    // answer, so a ride resumed at start opens first and keeps it away.
    if (!_popupAsked && mounted) {
      _popupAsked = true;
      unawaited(AppOpenPopups.maybeShow(context, canShow: _popupMayShow));
    }
  }

  // The app-open popup has been asked for by this screen.
  bool _popupAsked = false;
  // A ride check has answered (so _activeRide is the server's word).
  bool _activeKnown = false;

  /// The app-open popup only goes over home itself: the Home tab, nothing
  /// pushed or opened over it (a booking page, the ride screen, a dialog or a
  /// sheet), no ride in progress, the app in the foreground, no required
  /// update covering it.
  bool _popupMayShow() {
    if (!mounted || _signingOut || _covered || _backgrounded) return false;
    if (_currentIndex != 0 || !_activeKnown || _liveRide != null) return false;
    if (UpdateGate.state.value.level == UpdateLevel.required) return false;
    return ModalRoute.of(context)?.isCurrent ?? false;
  }

  /// A ride under way or about to be: a ride booked for later (pickup more
  /// than an hour off) does not hold a required update back.
  static bool _rideIsLive(Map<String, dynamic>? ride) {
    if (ride == null) return false;
    // Booked for later (the server's `upcoming`, C2): not under way.
    if (isUpcomingRide(ride)) return false;
    if ((ride['status'] ?? '').toString() != 'pending') return true;
    final at = DateTime.tryParse('${ride['scheduledAt'] ?? ''}');
    return at == null || at.difference(DateTime.now()) < const Duration(hours: 1);
  }

  Future<void> _checkActiveRideOnce() async {
    try {
      // The one current ride, from the server — pending / accepted / arrived /
      // ongoing, or a completed one the rider still has to pay (online, or
      // the rest of a prepaid trip): the ride screen is where it is paid.
      final res = await ApiService.getActiveRide();
      final st = ActiveRideState.fromResponse(res);
      // An error answer keeps what is on screen rather than dropping a live
      // ride's banner over one failed poll.
      if (st == null || !mounted) return;
      final hadRide = _activeRide != null;
      _activeKnown = true;
      setState(() {
        _activeRide = st.ride;
        _blocksBooking = st.blocksBooking;
      });
      UpdateGate.setRideLive('home', _rideIsLive(st.ride));
      _maybeAskForSignup();
      _maybeAskToRate();
      // The ride just ended: the recent drops move on.
      if (hadRide && st.ride == null) _loadRecentHistory();
      // Auto-resume a ride that was already active when the app was opened —
      // only on this first check. Later checks used to fire too, pushing a
      // duplicate screen over a ride the rider had just booked.
      final firstCheck = !_autoResumed;
      _autoResumed = true;
      // A ride booked for later (upcoming) is not opened by itself: it is not
      // being searched for, and "Finding a driver" greeted the rider on every
      // start. Home shows it as a small "Upcoming trip" card instead.
      if (_liveRide != null && firstCheck && mounted) {
        final rideId = (_activeRide!['_id'] ?? _activeRide!['id'] ?? '').toString();
        if (rideId.isNotEmpty && !ActiveRideScreen.open.contains(rideId)) {
          Navigator.push(context, MaterialPageRoute(builder: (_) => ActiveRideScreen(rideId: rideId)))
              .then((_) => _checkActiveRide());
        }
      }
    } catch (_) {}
  }

  /// The recent drop-offs, from the first page of the ride history (newest
  /// first). Taxi only: re-running rental / outstation / parcel / hire means
  /// re-picking a package or a delivery, not a one-tap repeat.
  Future<void> _loadRecentHistory() async {
    try {
      final res = await ApiService.getMyRides(limit: 20);
      final list = res['rides'];
      if (list is! List || !mounted) return;
      final recent = recentPlacesFrom(list);
      setState(() => _recentPlaces = recent);
      _toRate = RatingPrompts.candidate(list);
      _maybeAskToRate();
    } catch (_) {}
  }

  // A trip that ended while the app was closed, still to rate (see
  // RatingPrompts); asked about once home is on top with no ride live.
  Map<String, dynamic>? _toRate;
  bool _askingToRate = false;

  Future<void> _maybeAskToRate() async {
    final r = _toRate;
    if (r == null || _askingToRate || !mounted || _signingOut || _sentToSignup) return;
    if (!_activeKnown || _liveRide != null || ActiveRideScreen.open.isNotEmpty) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
    _askingToRate = true;
    try {
      _toRate = null;
      final id = RatingPrompts.idOf(r);
      if (await RatingPrompts.asked(id) || !mounted) return;
      // Marked by the rating screen itself once it shows: a prompt that
      // cannot show now (something opened over home meanwhile) is asked next time.
      if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
      final dr = r['driver'] is Map ? Map<String, dynamic>.from(r['driver'] as Map) : null;
      final photo = '${dr?['profilePicUrl'] ?? ''}';
      // What happened to the money, never a "please pay" about a cash trip
      // that is long over (the driver took the cash when it ended). A cash
      // trip the server marked paid reads "Paid ₹X in cash" (paymentOutcome);
      // a wallet trip switched to cash says so only once the cash was taken.
      final cash = const {'cash', 'cod'}.contains('${r['paymentMode'] ?? ''}');
      final paidCash = r['paymentSwitchedToCash'] == true
          ? r['cashCollectedAt'] != null
          : r['paymentStatus'] == 'paid';
      Navigator.push(context, MaterialPageRoute(builder: (_) => RatingScreen(
        driverName: '${dr?['name'] ?? r['driverName'] ?? 'Driver'.tr}',
        vehicleName: '${r['vehicleType'] ?? ''}',
        selectedTip: 0,
        rideId: id,
        driverPhotoUrl: photo.isNotEmpty ? AppConfig.imageUrl(photo) : '',
        paymentNote: cash && !paidCash ? null : paymentOutcome(r),
      )));
    } finally {
      _askingToRate = false;
    }
  }

  /// The current ride unless it is one booked for later (upcoming): what
  /// home treats as "a ride in progress".
  Map<String, dynamic>? get _liveRide => isUpcomingRide(_activeRide) ? null : _activeRide;

  // Returns true if a new booking is allowed; otherwise shows a blocker dialog.
  // A trip booked for later never blocks booking one now (C2).
  bool _canBook() {
    if (_activeRide == null || !_blocksBooking || isUpcomingRide(_activeRide)) return true;
    showDialog(context: context, builder: (dctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text('Ride in progress'.tr, style: const TextStyle(fontWeight: FontWeight.bold)),
      content: Text('You already have an active ride. Please complete or cancel it before booking a new one.'.tr),
      actions: [TextButton(onPressed: () => Navigator.pop(dctx), child: Text('OK'.tr))],
    ));
    return false;
  }

  void _startPromoTimer() {
    _promoTimer?.cancel();
    // Turns the "Offers for you" carousel on from wherever the rider left it.
    _promoTimer = Timer.periodic(const Duration(seconds: 4), (Timer timer) {
      final n = _adBanners().length;
      if (n < 2 || !_promoController.hasClients) return;
      final next = ((_promoController.page ?? 0).round() + 1) % n;
      _promoController.animateToPage(
        next,
        duration: const Duration(milliseconds: 800),
        curve: Curves.easeInOutQuart,
      );
    });
  }

  /// An admin approved this rider's deletion request: the profile call answered
  /// 401 {accountDeleted: true} and the provider cleared the token. Leave for
  /// the welcome screen — from wherever in the app the rider is — and say why.
  void _onUserChanged() {
    final u = _userProv;
    if (u == null || _signingOut || !mounted) return;
    if (!u.accountDeleted) {
      _maybeAskForSignup();
      return;
    }
    _signingOut = true;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final nav = Navigator.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      u.clear();
      nav.pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const WelcomeScreen()), (route) => false);
      messenger?.showSnackBar(SnackBar(
        content: Text('Your account has been deleted. You have been signed out.'.tr),
        duration: const Duration(seconds: 6),
      ));
    });
  }

  // Sent to the sign-up form already (see _maybeAskForSignup).
  bool _sentToSignup = false;

  /// A rider who verified the OTP but left before finishing the sign-up form
  /// has an account with no name, and used to land on home for good. When
  /// the server's profile says so, show the form again: once the ride check
  /// has answered, and never over a ride.
  void _maybeAskForSignup() {
    final u = _userProv;
    if (u == null || !u.needsSignup || _sentToSignup || _signingOut || !mounted) return;
    if (!_activeKnown || _liveRide != null || ActiveRideScreen.open.isNotEmpty) return;
    _sentToSignup = true;
    final nav = Navigator.of(context);
    final phone = u.phone;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      nav.pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => SignupScreen(phone: phone)), (route) => false);
    });
  }

  @override
  void dispose() {
    UpdateGate.setRideLive('home', false);
    PushOpen.homeGone(this);
    PushPermission.homeGone(this);
    WidgetsBinding.instance.removeObserver(this);
    appRouteObserver.unsubscribe(this);
    _userProv?.removeListener(_onUserChanged);
    _promoTimer?.cancel();
    _activeTimer?.cancel();
    _vehiclesTimer?.cancel();
    _fleet.dispose();
    _promoController.dispose();
    _adPage.dispose();
    _homeGeoDebounce?.cancel();
    _homeMapCtrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    context.watch<UserProvider>(); // rebuild when user data changes
    return PopScope(
      // If we're not on the Home tab, intercept back → switch to Home tab.
      // If we're already on Home → allow system to close the app.
      canPop: _currentIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_currentIndex != 0) {
          setState(() => _currentIndex = 0);
        } else {
          SystemNavigator.pop();
        }
      },
      child: Scaffold(
        body: _getSelectedPage(),
        bottomNavigationBar: _buildBottomNavBar(),
      ),
    );
  }

  Widget _getSelectedPage() {
    switch (_currentIndex) {
      case 0:
        return _buildHomePage();
      case 1:
        return const RideHistoryScreen();
      case 2:
        return _buildProfilePage();
      default:
        return _buildHomePage();
    }
  }

  // Custom bottom nav: 3 tabs with a sliding coloured capsule behind the active one.
  Widget _buildBottomNavBar() {
    final items = [
      (Icons.home_rounded, 'Home'.tr),
      (Icons.receipt_long_rounded, 'Trips'.tr),
      (Icons.person_rounded, 'Profile'.tr),
    ];
    final dark = Theme.of(context).brightness == Brightness.dark;
    final capsule = dark ? const Color(0xFF5A6CB8) : const Color(0xFF0A3CC8);
    final inactive = dark ? Colors.white60 : Colors.grey[500]!;
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.08), blurRadius: 12, offset: const Offset(0, -2))],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: LayoutBuilder(builder: (context, constraints) {
            final itemW = constraints.maxWidth / items.length;
            const h = 46.0;
            return SizedBox(
              height: h,
              child: Stack(alignment: Alignment.center, children: [
                // Sliding capsule (slightly inset from item edges)
                AnimatedAlign(
                  duration: const Duration(milliseconds: 280),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment(items.length == 1 ? 0 : (_currentIndex / (items.length - 1)) * 2 - 1, 0),
                  child: Container(
                    width: itemW - 12,
                    height: h,
                    decoration: BoxDecoration(color: capsule, borderRadius: BorderRadius.circular(h / 2)),
                  ),
                ),
                // Tab items
                Row(children: List.generate(items.length, (i) {
                  final sel = _currentIndex == i;
                  return Expanded(child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _currentIndex = i),
                    child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Icon(items[i].$1, size: 21, color: sel ? Colors.white : inactive),
                      // Flexible: a long label (Hindi) ellipsizes inside the capsule.
                      Flexible(child: AnimatedSize(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeOut,
                        child: sel
                          ? Padding(padding: const EdgeInsets.only(left: 7),
                              child: Text(items[i].$2, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12.5)))
                          : const SizedBox.shrink(),
                      )),
                    ]),
                  ));
                })),
              ]),
            );
          }),
        ),
      ),
    );
  }

  // Uber/Ola-style home: a full-bleed live map on top with floating controls,
  // and a white draggable sheet holding "Where to?", recent drops, services
  // and offers.
  Widget _buildHomePage() {
    // The map is light in both themes (mapStyleFor), and it runs under the
    // status bar: dark status icons, or the clock vanishes in dark mode.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark.copyWith(statusBarColor: Colors.transparent),
      child: Scaffold(
      backgroundColor: RideUi.surface(context),
      body: LayoutBuilder(builder: (context, box) {
        final h = box.maxHeight;
        final topInset = MediaQuery.of(context).padding.top;
        // The sheet rests at ~half the screen; the map owns the rest.
        const sheetMin = 0.5;
        const overlap = 24.0; // the sheet's rounded top sits over the map
        final mapH = h * (1 - sheetMin) + overlap;
        // Expanded sheet stops below the floating top controls.
        final sheetMax = (1 - (topInset + 64) / h).clamp(sheetMin + 0.05, 1.0).toDouble();
        return Stack(children: [
          // ── Live map (movable, centre pin) ──
          Positioned(
            top: 0, left: 0, right: 0, height: mapH,
            // Only the map rebuilds while the nearby vehicles glide.
            // A finger on the map (drag, pinch) makes the centre pin the
            // pickup; programmatic moves (GPS fix, "My location") do not.
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) => _pinTouched = true,
              child: ValueListenableBuilder<Set<Marker>>(
              valueListenable: _fleet.listenable,
              builder: (context, vehicleMarkers, _) => GoogleMap(style: mapStyleFor(context), 
              // A STABLE key. It used to be keyed on _currentLatLng, which
              // onCameraMove rewrites: every rebuild after the camera moved (the
              // vehicle layer rebuilds every few seconds) threw the map away and
              // made a new one — a blank white map recreated every ~1.5s, its
              // centre creeping off the rider each time. The camera is moved
              // through the controller instead.
              key: const ValueKey('home-map'),
              initialCameraPosition: CameraPosition(
                target: _currentLatLng ?? const LatLng(26.2389, 73.0243),
                zoom: 16,
              ),
              onMapCreated: (c) {
                _homeMapCtrl = c;
                // The GPS fix may have landed before the map existed.
                final at = _currentLatLng;
                if (at != null) c.moveCamera(CameraUpdate.newLatLng(at));
              },
              myLocationEnabled: true,
              myLocationButtonEnabled: false,
              zoomControlsEnabled: false,
              mapToolbarEnabled: false,
              // Centre the camera target in the part of the map the sheet does
              // not cover, which is where the pin is drawn.
              padding: const EdgeInsets.only(bottom: overlap),
              markers: vehicleMarkers,
              onCameraMove: (pos) => _currentLatLng = pos.target,
              onCameraIdle: _onHomeMapIdle,
            ))),
          ),
          // Live centre pin. Its TIP sits on the camera target: the map's
          // bottom padding puts the target at the centre of the uncovered band
          // (0 … mapH - overlap), and the pin is lifted so the point of the
          // glyph, not the middle of the icon, lands there.
          Positioned(
            top: 0, left: 0, right: 0, height: mapH - overlap,
            child: const IgnorePointer(
              child: Center(child: CentrePin(key: ValueKey('home-centre-pin'))),
            ),
          ),
          // Recenter on the rider's GPS position
          Positioned(
            right: 14, top: mapH - overlap - 14 - 46,
            child: MapCircleButton(icon: Icons.my_location, tooltip: 'My location'.tr, onTap: _fetchCurrentLocation,
                foreground: AppTheme.primaryBlue),
          ),
          // ── Bottom sheet ──
          DraggableScrollableSheet(
            initialChildSize: sheetMin,
            minChildSize: sheetMin,
            maxChildSize: sheetMax,
            builder: (context, scrollCtrl) => RideSheetContainer(
              radius: 24,
              child: ListView(
                controller: scrollCtrl,
                // Room under the footer's skyline, so the sheet's end sits
                // clear of the bottom bar when scrolled all the way down.
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
                children: [
                  const SheetHandle(bottom: 14),
                  // An admin hold blocks booking; say so before anything else.
                  if (context.watch<UserProvider>().hold case final hold?) ...[
                    AccountHoldBanner(
                      message: (hold['message'] ?? '').toString().isNotEmpty
                          ? hold['message'].toString()
                          : 'Your account is on hold. Please contact support.'.tr,
                      onContactSupport: () => Navigator.push(
                          context, MaterialPageRoute(builder: (_) => const SupportScreen())),
                    ),
                    const SizedBox(height: 14),
                  ],
                  // A live ride leads the sheet when there is one.
                  if (_liveRide != null) ...[_buildActiveRideBanner(), const SizedBox(height: 14)]
                  else if (_activeRide != null) ...[_buildUpcomingTripCard(_activeRide!), const SizedBox(height: 14)],
                  if (_locIssue != HomeLocationIssue.none) ...[_buildLocationBanner(), const SizedBox(height: 14)],
                  _homeSearchBar(),
                  // Saved places: Home and Work always ("Add Home" / "Add Work"
                  // until saved), then Office / Other when saved.
                  const SizedBox(height: 12),
                  _buildFavouritesRow(),
                  // Recent drops — the rider's real recent destinations; hidden when none.
                  if (_recentDrops case final recents when recents.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    _buildRecentList(recents),
                  ],
                  const SizedBox(height: 22),
                  RideSectionTitle('Services'.tr),
                  const SizedBox(height: 12),
                  _buildServicesGrid(),
                  // Popular places near the rider (stations, airport, tourist
                  // spots, temples …) — tap to book a ride there.
                  PopularPlacesSection(at: _currentLatLng, onTap: _openPopularPlace),
                  // The admin's ads, then the sign-off — the end of the sheet.
                  _buildAdsSection(),
                  const HomeFooter(key: ValueKey('home-footer')),
                ],
              ),
            ),
          ),
          // ── Floating top controls: current address · save favourite ──
          Positioned(
            top: 0, left: 0, right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: Row(children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      decoration: BoxDecoration(
                        color: RideUi.surface(context),
                        borderRadius: BorderRadius.circular(24),
                        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.12), blurRadius: 8)],
                      ),
                      child: Row(children: [
                        const Icon(Icons.circle, size: 9, color: Color(0xFF16A34A)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(_shownAddress(_currentAddress), maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: RideUi.body(context, size: 13.5, weight: FontWeight.w700)),
                        ),
                      ]),
                    ),
                  ),
                  const SizedBox(width: 8),
                  MapCircleButton(icon: Icons.favorite_border_rounded, tooltip: 'Save as favourite'.tr, onTap: () => _openSaveFavourite()),
                ]),
              ),
            ),
          ),
        ]);
      }),
    ),
    );
  }

  void _openSearch() => Navigator.push(context, MaterialPageRoute(builder: (_) => _taxiBooking()));

  /// A popular place opens the normal taxi booking with the drop already set:
  /// the place's own pin (exact lat / lng from the server, never looked up
  /// again from text) and its name as the drop text ("Mehrangarh Fort").
  /// The pickup is the home pin / GPS, as for every other destination.
  void _openPopularPlace(PopularPlace p) {
    if (!_canBook()) return;
    Navigator.push(context, MaterialPageRoute(
        builder: (_) => _taxiBooking(to: p.dropLabel, toLat: p.lat, toLng: p.lng)));
  }

  // Big grey "Where to?" pill with a "Now" chip on the right. Taxi rides are
  // booked for now (there is no scheduling in the taxi flow), so the chip
  // opens the same search.
  Widget _homeSearchBar() => Material(
        color: RideUi.tile(context),
        borderRadius: BorderRadius.circular(30),
        child: InkWell(
          borderRadius: BorderRadius.circular(30),
          onTap: _openSearch,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 8, 8),
            child: Row(children: [
              Container(
                width: 36, height: 36,
                decoration: BoxDecoration(color: RideUi.ctaOf(context), shape: BoxShape.circle),
                child: const Icon(Icons.search_rounded, color: Colors.white, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text('Where to?'.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: RideUi.title(context, size: 19)),
              ),
              RidePillChip(
                icon: Icons.schedule_rounded,
                label: 'Now'.tr,
                background: Theme.of(context).brightness == Brightness.dark
                    ? RideUi.surface(context) : AppTheme.orangeSoft,
                onTap: _openSearch,
              ),
            ]),
          ),
        ),
      );

  static const kFavouriteLabels = kSavedPlaceLabels;
  static String placeLabel(String label) => savedPlaceLabel(label);

  /// [_currentAddress] as shown: its placeholder in the app's language. The
  /// field itself keeps the English placeholder, which other code checks for.
  static String _shownAddress(String a) => a == 'Locating…' ? 'Locating…'.tr : a;

  static IconData _favIcon(String label, {bool outlined = false}) => switch (label) {
        'Home' => outlined ? Icons.home_outlined : Icons.home_rounded,
        'Work' => outlined ? Icons.work_outline_rounded : Icons.work_rounded,
        'Office' => outlined ? Icons.business_outlined : Icons.business_rounded,
        'Other' => outlined ? Icons.place_outlined : Icons.place_rounded,
        _ => outlined ? Icons.favorite_border : Icons.favorite_rounded,
      };

  Widget _favChip(String label, FavouritePlace place) {
    // A long press offers to remove the saved place.
    return GestureDetector(
      onLongPress: () => _confirmRemoveFavourite(label),
      child: RidePillChip(
        key: ValueKey('fav-$label'),
        icon: _favIcon(label),
        label: placeLabel(label),
        showChevron: false,
        onTap: () => _openFavourite(label, place),
      ),
    );
  }

  Future<void> _confirmRemoveFavourite(String label) async {
    final place = _favourites[label];
    if (place == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove saved {place}?'.trf({'place': placeLabel(label)})),
        content: Text(place.address, maxLines: 3, overflow: TextOverflow.ellipsis),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel'.tr)),
          TextButton(
            key: const ValueKey('fav-remove-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Remove'.tr, style: const TextStyle(color: Color(0xFFD32F2F), fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _favEdits++;
    setState(() => _favourites.remove(label));
    await _persistFavourites();
    unawaited(SavedPlacesSync.push(label, null));
  }

  // "Add Home" / "Add Work": saves the place under the pin as that label.
  Widget _addFavChip(String label) => RidePillChip(
        key: ValueKey('fav-add-$label'),
        icon: _favIcon(label, outlined: true),
        label: 'Add {place}'.trf({'place': placeLabel(label)}),
        showChevron: false,
        labelColor: RideUi.accent(context),
        onTap: () => _openSaveFavourite(initialLabel: label),
      );

  // Home and Work first (saved, or "Add …"), then the other saved places:
  // Office, Other, a legacy "Others", anything else.
  Widget _buildFavouritesRow() {
    const order = ['Office', 'Other', 'Others'];
    int rank(String k) {
      final i = order.indexOf(k);
      return i < 0 ? order.length : i;
    }
    final rest = _favourites.keys.where((k) => k != 'Home' && k != 'Work').toList()
      ..sort((a, b) => rank(a).compareTo(rank(b)));
    return Wrap(
      key: const ValueKey('home-favourites'),
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final l in const ['Home', 'Work'])
          if (_favourites[l] case final p?) _favChip(l, p) else _addFavChip(l),
        for (final k in rest) _favChip(k, _favourites[k]!),
      ],
    );
  }

  bool _favLookup = false;

  /// A favourite opens booking with its drop filled in (address + pin), the
  /// way a recent drop does. One saved by an older build has only the address:
  /// it is looked up once (Places), and the coordinates are saved with it;
  /// when the lookup fails the rider is asked to save it again.
  Future<void> _openFavourite(String label, FavouritePlace place) async {
    if (!_canBook() || _favLookup) return;
    var p = place;
    if (!p.hasCoords) {
      _favLookup = true;
      FavouritePlace? found;
      try {
        found = await resolveFavouriteCoords(p, near: _currentLatLng);
      } finally {
        _favLookup = false;
      }
      if (!mounted) return;
      if (found == null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text("Couldn't find the saved {place} address. Move the map to it and save it again."
              .trf({'place': placeLabel(label)})),
          action: SnackBarAction(label: 'Save again'.tr, onPressed: () => _openSaveFavourite(initialLabel: label)),
        ));
        return;
      }
      p = found;
      _favEdits++;
      _favourites[label] = found;
      unawaited(_persistFavourites());
      // Now it has coordinates, Home / Work can go to the server too.
      unawaited(SavedPlacesSync.push(label, found));
    }
    Navigator.push(context, MaterialPageRoute(
        builder: (_) => _taxiBooking(to: p.address, toLat: p.lat, toLng: p.lng)));
  }

  // Reverse-geocode the map centre (debounced) → update the pickup address.
  void _onHomeMapIdle() {
    _homeGeoDebounce?.cancel();
    _homeGeoDebounce = Timer(const Duration(milliseconds: 400), () async {
      final at = _currentLatLng;
      if (at == null) return;
      final addr = await ApiService.reverseGeocode(at.latitude, at.longitude);
      if (mounted && addr.isNotEmpty) {
        setState(() {
          _currentAddress = addr;
          _addressAt = at;
        });
      }
    });
  }

  /// The pickup booking starts from: the centre pin once the rider has moved
  /// the map (its address when that is known for this spot, else empty for
  /// booking to look up). Null while the pin is still on the GPS fix — booking
  /// then reads GPS itself, as it always has.
  ({String address, double lat, double lng})? _pinnedPickup() {
    final at = _currentLatLng;
    if (!_pinTouched || at == null) return null;
    final a = _addressAt;
    final named = a != null && _currentAddress.trim().isNotEmpty && _currentAddress != 'Locating…' &&
        haversineMeters(a.latitude, a.longitude, at.latitude, at.longitude) <= 25;
    return (address: named ? _currentAddress.trim() : '', lat: at.latitude, lng: at.longitude);
  }

  /// The taxi booking screen, picking up at the home pin when it was moved.
  Widget _taxiBooking({String? to, double? toLat, double? toLng, String? vehicle}) {
    final pin = _pinnedPickup();
    return TaxiBookingScreen(
      fromLocation: pin == null
          ? 'Current Location'
          : (pin.address.isNotEmpty ? pin.address : TaxiBookingScreen.kPinnedPickupLabel),
      initialPickupLat: pin?.lat,
      initialPickupLng: pin?.lng,
      toLocation: to,
      initialDropLat: toLat,
      initialDropLng: toLng,
      preselectedVehicle: vehicle,
      hideLocationInputs: false,
    );
  }

  /// The phone's copy first (at once), then Home / Work from the server
  /// (GET /auth/user/saved-places) — they follow the rider to a new phone. A
  /// failed request leaves the phone's copy as it is.
  Future<void> _loadFavourites() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final favs = FavouritePlace.decodeAll(prefs.getString('fav_locations'));
      if (mounted && favs.isNotEmpty) setState(() => _favourites = favs);
    } catch (_) {}
    if (!mounted) return;
    final edits = _favEdits;
    final server = await SavedPlacesSync.sync(Map.of(_favourites));
    // Nothing to do, or the rider saved / removed one meanwhile (that change
    // is already on its way to the server).
    if (server == null || !mounted || edits != _favEdits) return;
    final next = SavedPlacesSync.apply(_favourites, server);
    if (FavouritePlace.encodeAll(next) == FavouritePlace.encodeAll(_favourites)) return;
    setState(() => _favourites = next);
    await _persistFavourites();
  }

  Future<void> _persistFavourites() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('fav_locations', FavouritePlace.encodeAll(_favourites));
    } catch (_) {}
  }

  /// Saves a place as [label]: the one under the pin, or [address] at [at]
  /// (a recent drop's bookmark).
  Future<void> _saveFavourite(String label, {String? address, LatLng? at}) async {
    final String addr;
    final LatLng? point;
    if (address != null) {
      addr = address.trim();
      point = at;
    } else {
      // The pin's own address: not one looked up for where it was before.
      final pin = _currentLatLng, a = _addressAt;
      final fresh = pin != null && a != null &&
          haversineMeters(a.latitude, a.longitude, pin.latitude, pin.longitude) <= 25;
      addr = fresh ? _currentAddress.trim() : '';
      point = pin;
    }
    if (addr.isEmpty || addr == 'Locating…') {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Wait for the address to load, then save it.'.tr)));
      return;
    }
    final place = FavouritePlace(addr, lat: point?.latitude, lng: point?.longitude);
    _favEdits++;
    setState(() => _favourites[label] = place);
    await _persistFavourites();
    // Home / Work also go to the server (a failed send is retried later).
    unawaited(SavedPlacesSync.push(label, place));
  }

  /// "Save as favourite" sheet — Home / Work / Office / Other — for the place
  /// under the pin (heart, "Add Home") or [address] at [at] (a recent drop).
  void _openSaveFavourite({String? address, LatLng? at, String initialLabel = 'Home'}) {
    final shown = (address ?? _currentAddress).trim();
    String selected = kFavouriteLabels.contains(initialLabel) ? initialLabel : 'Home';
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: RideUi.surface(context),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        final accent = RideUi.accent(ctx);
        Widget chip(String label) {
          final sel = selected == label;
          return GestureDetector(
            key: ValueKey('save-fav-$label'),
            onTap: () => setSheet(() => selected = label),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: sel ? accent.withValues(alpha: 0.12) : RideUi.tile(ctx),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: sel ? accent : RideUi.divider(ctx)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(_favIcon(label, outlined: !sel), size: 18, color: sel ? accent : RideUi.ink(ctx)),
                const SizedBox(width: 8),
                Text(placeLabel(label), style: RideUi.body(ctx, size: 14, weight: FontWeight.w700).copyWith(color: sel ? accent : null)),
              ]),
            ),
          );
        }
        final replaces = _favourites[selected];
        return Padding(
          padding: EdgeInsets.fromLTRB(20, 20, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Save as favourite'.tr, style: RideUi.title(ctx, size: 22)),
            const SizedBox(height: 8),
            Text(_shownAddress(shown), maxLines: 3, overflow: TextOverflow.ellipsis, style: RideUi.caption(ctx, size: 14)),
            const SizedBox(height: 20),
            Text('Save location as'.tr, style: RideUi.body(ctx, size: 15, weight: FontWeight.w700)),
            const SizedBox(height: 14),
            Wrap(spacing: 10, runSpacing: 10, children: [for (final l in kFavouriteLabels) chip(l)]),
            if (replaces != null && replaces.address != shown) ...[
              const SizedBox(height: 10),
              Text('Replaces your saved {place}: {address}'.trf({'place': placeLabel(selected), 'address': replaces.address}),
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: RideUi.caption(ctx, size: 12)),
            ],
            const SizedBox(height: 24),
            Row(children: [
              Expanded(child: OutlinedButton(
                onPressed: () => Navigator.pop(ctx),
                style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
                child: Text('Cancel'.tr, style: RideUi.body(ctx, size: 14, weight: FontWeight.w700)),
              )),
              const SizedBox(width: 12),
              Expanded(child: ElevatedButton(
                key: const ValueKey('save-fav-save'),
                onPressed: () { _saveFavourite(selected, address: address, at: at); Navigator.pop(ctx); },
                style: ElevatedButton.styleFrom(backgroundColor: AppTheme.primaryBlue, padding: const EdgeInsets.symmetric(vertical: 14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
                child: Text('Save'.tr, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
              )),
            ]),
          ]),
        );
      }),
    );
  }

  /// A ride booked for later (C2): "Upcoming trip · Tomorrow, 9:30 AM", the
  /// route underneath; a tap opens its details on the ride screen.
  Widget _buildUpcomingTripCard(Map<String, dynamic> r) {
    final at = rideStartsAt(r);
    final rideId = (r['_id'] ?? r['id'] ?? '').toString();
    final title = at == null
        ? 'Upcoming trip'.tr
        : 'Upcoming trip · {when}'.trf({'when': rideWhen(at)});
    final route = [r['pickupAddress'], r['dropAddress']]
        .map((v) => (v ?? '').toString().trim())
        .where((v) => v.isNotEmpty)
        .join(' → ');
    return Material(
      key: const ValueKey('upcoming-trip-card'),
      color: Premium.card(context),
      borderRadius: BorderRadius.circular(RideUi.radius),
      child: InkWell(
        borderRadius: BorderRadius.circular(RideUi.radius),
        onTap: rideId.isEmpty ? null : () async {
          await Navigator.push(context, MaterialPageRoute(builder: (_) => ActiveRideScreen(rideId: rideId)));
          _checkActiveRide();
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(RideUi.radius),
            border: Border.all(color: Premium.hairline(context)),
          ),
          child: Row(children: [
            Icon(Icons.event_available_rounded, color: RideUi.accent(context), size: 24),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: RideUi.body(context, size: 14.5, weight: FontWeight.w800)),
              if (route.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(route, maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 12)),
              ],
            ])),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, color: RideUi.caption(context).color),
          ]),
        ),
      ),
    );
  }

  Widget _buildActiveRideBanner() {
    final r = _activeRide!;
    final status = (r['status'] ?? '').toString();
    final svc = (r['service'] ?? 'taxi').toString();
    // A trip the driver has ended that the rider still pays in the app (an
    // online ride, the rest of a prepaid one): "Payment due" and "Pay now".
    // It said "Active ride" with a green "Live" — for a trip that was over.
    // The tap opens the ride screen, which is where it is paid.
    final payDue = riderMustPay(r);
    final label = payDue ? 'Payment due'.tr : switch (status) {
      'pending' => 'Finding your driver…'.tr,
      'accepted' => 'Driver on the way'.tr,
      'arrived' => 'Driver has arrived'.tr,
      'ongoing' => 'Trip in progress'.tr,
      _ => 'Active ride'.tr,
    };
    final svcName = switch (svc) {
      'rental' => 'Rental'.tr,
      'outstation' => 'Outstation'.tr,
      'hire_driver' => 'Hire Driver'.tr,
      'delivery' => 'Parcel'.tr,
      _ => 'Ride'.tr,
    };
    // Service image asset + fallback icon
    final vt = (r['vehicleType'] ?? '').toString().toLowerCase();
    String svcAsset; IconData svcIcon;
    if (svc == 'delivery') { svcAsset = 'assets/images/parcel-bluebg.webp'; svcIcon = Icons.local_shipping; }
    else if (svc == 'outstation') { svcAsset = 'assets/images/out-station-bluebg.webp'; svcIcon = Icons.map; }
    else if (svc == 'rental') { svcAsset = 'assets/images/rental-bluebg.webp'; svcIcon = Icons.access_time_filled; }
    else if (svc == 'hire_driver') { svcAsset = 'assets/images/hiredriver-bluebg.webp'; svcIcon = Icons.person_pin_circle; }
    else if (vt.contains('bike')) { svcAsset = 'assets/images/bike-bluebg.webp'; svcIcon = Icons.two_wheeler; }
    else if (vt.contains('auto')) { svcAsset = 'assets/images/auto-bluebg.webp'; svcIcon = Icons.electric_rickshaw; }
    else { svcAsset = 'assets/images/texi2-bluebg.webp'; svcIcon = Icons.directions_car; }
    final rideId = (r['_id'] ?? r['id'] ?? '').toString();
    return Material(
      key: const ValueKey('active-ride-banner'),
      color: RideUi.navy,
      borderRadius: BorderRadius.circular(RideUi.radius),
      child: InkWell(
        borderRadius: BorderRadius.circular(RideUi.radius),
        onTap: rideId.isEmpty ? null : () async {
          await Navigator.push(context, MaterialPageRoute(builder: (_) => ActiveRideScreen(rideId: rideId)));
          _checkActiveRide(); // refresh after returning (may have completed/cancelled)
        },
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(children: [
            ClipRRect(borderRadius: BorderRadius.circular(12),
              child: Image.asset(svcAsset, width: 52, height: 52, fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Container(width: 52, height: 52, alignment: Alignment.center,
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                  child: Icon(svcIcon, color: RideUi.navy, size: 24)))),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 15.5)),
              const SizedBox(height: 2),
              Text(svcName, style: const TextStyle(color: Colors.white70, fontWeight: FontWeight.w600, fontSize: 12)),
              const SizedBox(height: 2),
              Text('${r['pickupAddress'] ?? ''} → ${r['dropAddress'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70, fontSize: 11.5)),
            ])),
            const SizedBox(width: 8),
            Container(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (payDue)
                  const Icon(Icons.payments_outlined, size: 14, color: RideUi.navy)
                else
                  const Icon(Icons.circle, size: 7, color: Color(0xFF16A34A)),
                const SizedBox(width: 5),
                Text(payDue ? 'Pay now'.tr : 'Live'.tr,
                    key: const ValueKey('active-ride-banner-chip'),
                    style: const TextStyle(color: RideUi.navy, fontWeight: FontWeight.w800, fontSize: 12)),
              ])),
          ]),
        ),
      ),
    );
  }

  // The recent drops, one row each, hairlines between and around them so the
  // rows read as separate places.
  Widget _buildRecentList(List<Map<String, dynamic>> recents) => Column(
        key: const ValueKey('home-recents'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < recents.length; i++) ...[
            const RideDivider(),
            _buildRecentTile(recents[i], i),
          ],
          const RideDivider(),
        ],
      );

  /// Hides [place] from the recents on this phone (and every visit to the
  /// same place); the next recent place moves up. "Undo" brings it back.
  Future<void> _removeRecent(Map<String, dynamic> place) async {
    final before = List<Map<String, dynamic>>.of(_hiddenRecents);
    setState(() => _hiddenRecents = [..._hiddenRecents, place]);
    await HiddenRecents.save(_hiddenRecents);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text('Removed from recent places'.tr),
      // A snack bar with an action stays until dismissed by default: this one
      // goes after a few seconds, so it never follows the rider to other screens.
      persist: false,
      duration: const Duration(seconds: 4),
      action: SnackBarAction(
        label: 'Undo'.tr,
        onPressed: () {
          if (!mounted) return;
          setState(() => _hiddenRecents = before);
          HiddenRecents.save(before);
        },
      ),
    ));
  }

  /// The recent row's options (the ⋮ button, or a long press): save the
  /// place, or remove it from the recents.
  void _openRecentActions(Map<String, dynamic> place, String? saved) {
    final full = (place['fullAddress'] ?? '').toString();
    final lat = place['lat'] as double?, lng = place['lng'] as double?;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: RideUi.surface(context),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 14, 8, 8),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(full, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: RideUi.body(ctx, size: 14.5, weight: FontWeight.w700)),
            ),
            ListTile(
              key: const ValueKey('recent-action-save'),
              leading: Icon(saved != null ? Icons.bookmark_rounded : Icons.bookmark_border_rounded, color: RideUi.accent(ctx)),
              title: Text(saved != null ? 'Saved as {place}'.trf({'place': placeLabel(saved)}) : 'Save place'.tr,
                  style: RideUi.body(ctx, size: 14.5)),
              onTap: () {
                Navigator.pop(ctx);
                _openSaveFavourite(
                  address: full,
                  at: lat != null && lng != null ? LatLng(lat, lng) : null,
                  initialLabel: saved ?? 'Home',
                );
              },
            ),
            ListTile(
              key: const ValueKey('recent-action-remove'),
              leading: const Icon(Icons.delete_outline_rounded, color: Color(0xFFD32F2F)),
              title: Text('Remove'.tr,
                  style: RideUi.body(ctx, size: 14.5).copyWith(color: const Color(0xFFD32F2F))),
              onTap: () {
                Navigator.pop(ctx);
                _removeRecent(place);
              },
            ),
          ]),
        ),
      ),
    );
  }

  // Recent location row (Uber shortcut style: clock · title/subtitle ·
  // bookmark · ⋮) → opens a normal ride with that drop already filled in
  // (address + pin). The bookmark saves it as Home / Work / Office / Other;
  // the ⋮ menu (or a long press) can also remove it from the recents.
  Widget _buildRecentTile(Map<String, dynamic> l, int index) {
    final full = (l['fullAddress'] ?? '').toString();
    final lat = l['lat'] as double?, lng = l['lng'] as double?;
    final saved = _favourites.entries.where((e) => e.value.address == full).map((e) => e.key).firstOrNull;
    return InkWell(
      key: ValueKey('recent-$index'),
      onTap: () {
        if (!_canBook()) return;
        Navigator.push(context, MaterialPageRoute(
            builder: (_) => _taxiBooking(to: full, toLat: lat, toLng: lng)));
      },
      onLongPress: () => _openRecentActions(l, saved),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 12, 0, 12),
        child: Row(children: [
          Container(
            width: 40, height: 40,
            decoration: BoxDecoration(color: RideUi.tile(context), shape: BoxShape.circle),
            child: Icon(Icons.access_time_filled_rounded, size: 20, color: RideUi.ink(context)),
          ),
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text((l['name'] ?? '').toString(), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: RideUi.body(context, size: 15, weight: FontWeight.w700)),
            if ((l['address'] ?? '').toString().isNotEmpty) ...[
              const SizedBox(height: 3),
              Text((l['address'] ?? '').toString(), maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: RideUi.caption(context, size: 12.5)),
            ],
          ])),
          const SizedBox(width: 2),
          IconButton(
            key: ValueKey('recent-save-$index'),
            visualDensity: VisualDensity.compact,
            tooltip: saved != null ? 'Saved as {place}'.trf({'place': placeLabel(saved)}) : 'Save place'.tr,
            onPressed: () => _openSaveFavourite(
              address: full,
              at: lat != null && lng != null ? LatLng(lat, lng) : null,
              initialLabel: saved ?? 'Home',
            ),
            icon: Icon(saved != null ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
                color: saved != null ? RideUi.accent(context) : RideUi.muted(context)),
          ),
          IconButton(
            key: ValueKey('recent-menu-$index'),
            visualDensity: VisualDensity.compact,
            tooltip: 'More options'.tr,
            onPressed: () => _openRecentActions(l, saved),
            icon: Icon(Icons.more_vert_rounded, color: RideUi.muted(context)),
          ),
        ]),
      ),
    );
  }

  // Routes a service tile to its booking flow by its key (the caption is the
  // admin's to change). Same targets and the same active-ride guard as
  // before. The pickup is the home pin when the rider moved it, for every
  // flow that takes one (taxi, rental, outstation, parcel, hire driver).
  void _openService(Map<String, dynamic> s) {
    if (!_canBook()) return; // block new booking while a ride is active
    final pin = _pinnedPickup();
    final Widget? screen = switch (s['key']) {
      'bike' => _taxiBooking(vehicle: 'Bike'),
      'auto' => _taxiBooking(vehicle: 'Auto'),
      'cab' => _taxiBooking(vehicle: 'Cab Economy'),
      'outstation' => OutstationScreen(
          initialPickupAddress: pin?.address, initialPickupLat: pin?.lat, initialPickupLng: pin?.lng),
      'rental' => RentalScreen(
          initialPickupAddress: pin?.address, initialPickupLat: pin?.lat, initialPickupLng: pin?.lng),
      'hire_driver' => HireDriverScreen(
          initialPickupAddress: pin?.address, initialPickupLat: pin?.lat, initialPickupLng: pin?.lng),
      'parcel' => ParcelBookingScreen(
          initialPickupAddress: pin?.address, initialPickupLat: pin?.lat, initialPickupLng: pin?.lng),
      'inquiry' => const InquiryScreen(),
      _ => null,
    };
    if (screen != null) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('{service} service coming soon!'.trf({'service': (s['short'] ?? s['label']).toString().tr})),
        backgroundColor: AppTheme.primaryBlue,
      ),
    );
  }

  // Rapido-style service tile: a soft blue rounded tile with the service image
  // centred in it, short label underneath. An admin image (app config)
  // replaces the bundled art, which stays as the placeholder while it loads
  // and the fallback when it fails.
  Widget _buildServiceItem(Map<String, dynamic> s, double width, int index) {
    // Every tile the same soft brand blue (light theme), unless the admin gave
    // this one its own background (Settings → User app → services bgColor).
    // The dark theme keeps a dark tile.
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tileColor = dark ? RideUi.tile(context) : (s['bgColor'] as Color? ?? AppTheme.blueSoft);
    final art = s['tile'] as String?;
    final tileIcon = s['tileIcon'] as IconData?;
    final net = (s['imageUrl'] as String?) ?? '';
    // The picture fills the tile's inner box (the same padding on every side,
    // whatever the image's own size or shape), centred and never cropped.
    Widget fit(Widget img) => SizedBox.expand(child: img);
    final Widget bundled = tileIcon != null
        ? Center(child: Icon(tileIcon, size: width * 0.40, color: RideUi.accent(context)))
        : fit(Image.asset(
            art ?? s['icon'] as String,
            fit: BoxFit.contain,
            alignment: Alignment.center,
            errorBuilder: (_, _, _) => Center(child: Icon(Icons.local_taxi, color: RideUi.accent(context))),
          ));
    final inset = (width * 0.13).roundToDouble();
    return SizedBox(
      width: width,
      child: InkWell(
        key: ValueKey('service-${s['key']}'),
        borderRadius: BorderRadius.circular(RideUi.radius),
        onTap: () => _openService(s),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            key: ValueKey('service-tile-${s['key']}'),
            width: width,
            height: width * 0.82,
            padding: EdgeInsets.all(inset),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: tileColor,
              borderRadius: BorderRadius.circular(RideUi.radius),
            ),
            child: net.isEmpty
                ? bundled
                : fit(Image.network(
                    net,
                    fit: BoxFit.contain,
                    alignment: Alignment.center,
                    // The bundled art until the first frame arrives.
                    frameBuilder: (_, child, frame, sync) => sync || frame != null ? child : bundled,
                    errorBuilder: (_, _, _) => bundled,
                  )),
          ),
          const SizedBox(height: 6),
          // The built-in captions in the app's language; an admin's own label
          // (one the app has no translation for) is shown as the admin wrote it.
          Text(((s['short'] ?? s['label']) as String).tr,
              textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: RideUi.body(context, size: 12.5, weight: FontWeight.w700)),
        ]),
      ),
    );
  }

  // 4-per-row services grid; the tile width follows the sheet width so it
  // never overflows on a 320pt phone.
  Widget _buildServicesGrid() => LayoutBuilder(builder: (context, box) {
        const gap = 10.0;
        final w = ((box.maxWidth - gap * 3) / 4).floorToDouble();
        return Wrap(
          spacing: gap,
          runSpacing: 14,
          children: [for (final (i, s) in _services.indexed) _buildServiceItem(s, w, i)],
        );
      });

  // An admin image path made absolute: "/uploads/…" (or "uploads/…") on the
  // server, an https link as it is.
  static String _absImage(String raw) {
    final v = raw.trim();
    if (v.isEmpty) return '';
    return AppConfig.imageUrl(v.startsWith('http') || v.startsWith('/') ? v : '/$v');
  }

  /// The admin's ads: the active app-config banners (Settings → User app),
  /// then the "Banners" page's (GET /banners/active). Each comes out as
  /// {title, sub, color, imageUrl (absolute)}; the same title + image twice is
  /// shown once, and an entry with neither is skipped.
  List<Map<String, String>> _adBanners() {
    final out = <Map<String, String>>[];
    final seen = <String>{};
    void add(Map b) {
      if (b['isActive'] == false) return;
      final title = (b['title'] ?? '').toString().trim();
      final img = _absImage((b['imageUrl'] ?? '').toString());
      if (title.isEmpty && img.isEmpty) return;
      if (!seen.add('${title.toLowerCase()}|$img')) return;
      out.add({
        'title': title,
        'sub': (b['subtitle'] ?? '').toString().trim(),
        'color': (b['color'] ?? '').toString(),
        'imageUrl': img,
      });
    }
    final raw = _cfg?['banners'];
    if (raw is List) {
      for (final b in raw.whereType<Map>()) {
        add(b);
      }
    }
    for (final b in _pageBanners) {
      add(b);
    }
    return out;
  }

  // "Offers for you" — the admin's ads as a swipeable carousel (it also turns
  // every few seconds), at the end of the sheet. Hidden when there are none.
  // A text-only ad is a designed card (HomeAdCard: a gradient, its title and
  // subtitle, an illustration badge), never a bare colour block. One ad fills
  // the width; several peek at the next one and get page dots.
  Widget _buildAdsSection() {
    final ads = _adBanners();
    if (ads.isEmpty) return const SizedBox.shrink();
    Widget card(int i) => HomeAdCard(
          key: ValueKey('home-ad-$i'),
          title: ads[i]['title'] ?? '',
          sub: ads[i]['sub'] ?? '',
          color: ads[i]['color'] ?? '',
          imageUrl: ads[i]['imageUrl'] ?? '',
          index: i,
        );
    return Column(
      key: const ValueKey('home-ads'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 26),
        RideSectionTitle('Offers for you'.tr),
        const SizedBox(height: 12),
        LayoutBuilder(builder: (context, box) {
          // Cards about 2:1 on any phone width.
          final h = (box.maxWidth * 0.9 / 2.1).clamp(120.0, 210.0).toDouble();
          if (ads.length == 1) return SizedBox(height: h, width: double.infinity, child: card(0));
          return SizedBox(
            height: h,
            child: PageView.builder(
              controller: _promoController,
              padEnds: false,
              itemCount: ads.length,
              onPageChanged: (i) => _adPage.value = i,
              itemBuilder: (_, i) => Padding(padding: const EdgeInsets.only(right: 10), child: card(i)),
            ),
          );
        }),
        if (ads.length > 1) ...[
          const SizedBox(height: 12),
          ValueListenableBuilder<int>(
            valueListenable: _adPage,
            builder: (context, page, _) => AdPageDots(count: ads.length, page: page.clamp(0, ads.length - 1)),
          ),
        ],
      ],
    );
  }

  Widget _buildProfilePage() {
    final u = context.watch<UserProvider>();
    final picUrl = u.profilePicUrl;
    final displayName = u.name.isNotEmpty ? u.name : (u.phone.isNotEmpty ? '+91 ${u.phone}' : 'Guest'.tr);

    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            children: [
              // Premium header: gradient card, ringed photo, overline + big name.
              PremiumHeaderCard(
                margin: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Column(children: [
                  Row(children: [
                    Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2.5)),
                      child: CircleAvatar(
                        radius: 38,
                        backgroundColor: Colors.white,
                        backgroundImage: picUrl.isNotEmpty ? NetworkImage(AppConfig.imageUrl(picUrl)) : null,
                        child: picUrl.isEmpty
                            ? Text(displayName.isNotEmpty ? displayName[0].toUpperCase() : '?',
                                style: Premium.figure(context, size: 30, color: AppTheme.primaryBlue))
                            : null,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('MY ACCOUNT'.tr, style: Premium.overline(context, color: Colors.white70)),
                        const SizedBox(height: 4),
                        Text(displayName, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: Premium.title(context, size: 24, color: Colors.white)),
                        const SizedBox(height: 3),
                        Text(u.email.isNotEmpty ? u.email : (u.phone.isNotEmpty ? '+91 ${u.phone}' : ''),
                            style: Premium.label(context, size: 13.5, color: Colors.white.withValues(alpha: 0.85))),
                      ]),
                    ),
                  ]),
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: () {
                        Navigator.push(context, MaterialPageRoute(builder: (_) => const ProfileScreen()));
                      },
                      icon: const Icon(Icons.edit_rounded, size: 18),
                      label: Text('Edit Profile'.tr),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: AppTheme.primaryBlue,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                    ),
                  ),
                ]),
              ),
              const SizedBox(height: 16),
              _buildProfileMenuItem(Icons.account_balance_wallet_outlined, 'Wallet'.tr, () {
                Navigator.push(context, MaterialPageRoute(builder: (_) => const WalletScreen()));
              }),
              _buildProfileMenuItem(Icons.history, 'Trip Details'.tr, () {
                Navigator.push(context, MaterialPageRoute(builder: (_) => const RideHistoryScreen()));
              }),
              // No "Split Requests" here (client ask, Dec 2026).
              _buildProfileMenuItem(Icons.card_giftcard_outlined, 'Offers & Promos'.tr, () {
                Navigator.push(context, MaterialPageRoute(builder: (_) => const OffersScreen()));
              }),
              // Share & Invite (client ask, Dec 2026): the rider's referral
              // invite when Refer & Earn is on, else the app link.
              _buildProfileMenuItem(Icons.ios_share_rounded, 'Share & Invite'.tr, () => shareInvite(context)),
              _buildProfileMenuItem(Icons.notifications_none_rounded, 'Notifications'.tr, () {
                Navigator.push(context, MaterialPageRoute(builder: (_) => const NotificationsScreen()));
              }),
              _buildProfileMenuItem(Icons.help_outline, 'Help & Support'.tr, () {
                Navigator.push(context, MaterialPageRoute(builder: (_) => const SupportScreen()));
              }),
              _buildProfileMenuItem(Icons.settings_outlined, 'Settings'.tr, () {
                Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScreen()));
              }),
              _buildProfileMenuItem(Icons.logout, 'Logout'.tr, () => _confirmLogout(), color: Colors.red),
              const SizedBox(height: 20),
            ],
          ),
        ),
      ),
    );
  }

  void _confirmLogout() {
    showDialog(
      context: context,
      builder: (dctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text('Logout?'.tr, style: const TextStyle(fontWeight: FontWeight.bold)),
        content: Text('Are you sure you want to logout?'.tr),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx), child: Text('Cancel'.tr)),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () {
              Navigator.pop(dctx);
              _logout();
            },
            child: Text('Logout'.tr, style: const TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  /// Logs out for real. Not during a ride (its screen, payment and SOS need
  /// the session). Otherwise: sends any payment proof still waiting, ends the
  /// session on the server, forgets this rider's state in the app (a live
  /// location share, cached configs, the session refresher, waiting proofs,
  /// the coupon picked on Offers, hidden recents) and opens the welcome screen.
  Future<void> _logout() async {
    if (_signingOut || !mounted) return;
    if (_rideIsLive(_activeRide) || ActiveRideScreen.open.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const ValueKey('logout-ride-live'),
        content: Text('You have a ride in progress. Finish or cancel it before you log out.'.tr),
      ));
      return;
    }
    _signingOut = true;
    final nav = Navigator.of(context);
    final users = context.read<UserProvider>();
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          key: const ValueKey('logging-out'),
          content: Row(children: [
            const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
            const SizedBox(width: 16),
            Expanded(child: Text('Logging out…'.tr)),
          ]),
        ),
      ),
    );
    try {
      await PaymentService.retryPendingProofs().timeout(const Duration(seconds: 8), onTimeout: () => 0);
    } catch (_) {}
    try {
      await LiveLocationShare.stop().timeout(const Duration(seconds: 5));
    } catch (_) {}
    await ApiService.logout();
    // The same cleanup as a sign-out the server forces (SessionGuard).
    await SignOutCleanup.run(users: users);
    if (!nav.mounted) return;
    nav.pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const WelcomeScreen()), (route) => false);
  }

  Widget _buildProfileMenuItem(IconData icon, String title, VoidCallback onTap, {Color? color}) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(
        color: Premium.card(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Premium.hairline(context)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withAlpha(10),
            blurRadius: 4,
            offset: const Offset(0, 2),
          )
        ],
      ),
      child: ListTile(
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: (color ?? AppTheme.primaryBlue).withAlpha(20),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: color ?? AppTheme.primaryBlue, size: 22),
        ),
        title: Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500, color: color ?? Theme.of(context).colorScheme.onSurface)),
        trailing: Icon(Icons.arrow_forward_ios, size: 16, color: Premium.muted(context)),
        onTap: onTap,
      ),
    );
  }
}

class RajasthaniPatternPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.orange.withOpacity(0.15)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;

    final fillPaint = Paint()
      ..color = Colors.orange.withOpacity(0.08)
      ..style = PaintingStyle.fill;

    // Draw palace-inspired arches and geometric patterns
    final centerY = size.height / 2;

    // Draw decorative arches (like palace windows)
    for (int i = 0; i < 3; i++) {
      final x = (size.width / 4) * (i + 0.5);
      final archRect = Rect.fromCenter(
        center: Offset(x, centerY - 10),
        width: 45,
        height: 30,
      );
      
      // Draw arch
      canvas.drawArc(archRect, 0, 3.14159, false, paint);
      canvas.drawArc(archRect, 0, 3.14159, false, fillPaint);
      
      // Draw small decorative circles (like palace domes)
      canvas.drawCircle(Offset(x, centerY - 25), 4, paint);
      canvas.drawCircle(Offset(x, centerY - 25), 4, fillPaint);
    }

    // Draw geometric border patterns
    final borderPaint = Paint()
      ..color = Colors.orange.withOpacity(0.12)
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;

    // Top border pattern
    for (double x = 0; x < size.width; x += 25) {
      canvas.drawLine(
        Offset(x, 8),
        Offset(x + 12, 20),
        borderPaint,
      );
      canvas.drawLine(
        Offset(x + 12, 20),
        Offset(x + 25, 8),
        borderPaint,
      );
    }

    // Bottom border pattern
    for (double x = 0; x < size.width; x += 25) {
      canvas.drawLine(
        Offset(x, size.height - 8),
        Offset(x + 12, size.height - 20),
        borderPaint,
      );
      canvas.drawLine(
        Offset(x + 12, size.height - 20),
        Offset(x + 25, size.height - 8),
        borderPaint,
      );
    }

    // Side decorative elements
    final sidePaint = Paint()
      ..color = Colors.orange.withOpacity(0.1)
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;

    // Left side pattern
    for (double y = 25; y < size.height - 25; y += 18) {
      canvas.drawCircle(Offset(12, y), 3, sidePaint);
      canvas.drawLine(Offset(6, y), Offset(18, y), sidePaint);
    }

    // Right side pattern
    for (double y = 25; y < size.height - 25; y += 18) {
      canvas.drawCircle(Offset(size.width - 12, y), 3, sidePaint);
      canvas.drawLine(Offset(size.width - 18, y), Offset(size.width - 6, y), sidePaint);
    }
  }

  @override
  bool shouldRepaint(CustomPainter oldDelegate) => false;
}
