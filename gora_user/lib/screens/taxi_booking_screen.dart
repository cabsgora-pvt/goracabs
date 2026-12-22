import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import '../config/app_config.dart';
import '../l10n/l10n.dart';
import '../utils/vehicle_art.dart';
import '../utils/receipt.dart';
import '../utils/parking_areas.dart';
import '../utils/duration_format.dart';
import '../utils/geo.dart' show haversineMeters;
import '../services/api_service.dart';
import '../services/route_observer.dart';
import '../utils/vehicle_marker.dart';
import '../utils/map_markers.dart';
import '../services/location_service.dart';
import '../utils/polyline_utils.dart';
import '../widgets/booking_for.dart';
import '../widgets/payment_coupon_bar.dart';
import '../widgets/ride_ui/ride_ui.dart';
import '../widgets/ride_preferences.dart';
import '../widgets/ride_fare_sheet.dart';
import '../utils/ride_booking.dart';
import 'outstation_screen.dart';
import '../utils/map_styles.dart';

class TaxiBookingScreen extends StatefulWidget {
  final String? fromLocation;
  final String? toLocation;
  final bool hideLocationInputs;
  final String? preselectedVehicle;
  // Real coordinates for [toLocation] — e.g. "Book Again" from a past ride —
  // so the drop pin and fare estimate are correct from the first frame
  // instead of waiting on a geocode of the address text.
  final double? initialDropLat;
  final double? initialDropLng;
  // The pickup the rider set on the home map by moving its centre pin, with
  // [fromLocation] as its address. Given, it IS the pickup — GPS is not read
  // and cannot move it. Without it the pickup is the phone's GPS position, as
  // before. A missing / placeholder [fromLocation] is looked up from the point.
  final double? initialPickupLat;
  final double? initialPickupLng;

  const TaxiBookingScreen({
    super.key,
    this.fromLocation,
    this.toLocation,
    this.hideLocationInputs = false,
    this.preselectedVehicle,
    this.initialDropLat,
    this.initialDropLng,
    this.initialPickupLat,
    this.initialPickupLng,
  });

  /// Pickup labels that are not an address ("Current Location" is the GPS
  /// placeholder): a pinned pickup with one of these is reverse-geocoded.
  static bool isPlaceholderPickup(String? label) {
    final t = (label ?? '').trim();
    // In English or in the app's language (the field shows the translation).
    return t.isEmpty || const ['Current Location', 'Locating…', kPinnedPickupLabel].any((p) => t == p || t == p.tr);
  }

  /// Shown while a pinned pickup's address is looked up.
  static const String kPinnedPickupLabel = 'Pinned location';

  /// The placeholders the pickup / drop fields can hold instead of an address.
  /// The fields show them in the app's language; the server gets English.
  static const _placeholders = ['Current Location', 'Locating…', kPinnedPickupLabel, 'Selected location'];

  /// [label] as a field shows it: a placeholder translated, an address as it is.
  static String shownLabel(String label) => _placeholders.contains(label) ? label.tr : label;

  /// A field's [text] as the booking sends it: a translated placeholder back
  /// in English, an address as it is.
  static String serverLabel(String text) {
    for (final p in _placeholders) {
      if (text == p.tr) return p;
    }
    return text;
  }

  @override
  State<TaxiBookingScreen> createState() => _TaxiBookingScreenState();
}

class _TaxiBookingScreenState extends State<TaxiBookingScreen>
    // The nearby fleet's animation. The booked ride is tracked, and paid, on
    // ActiveRideScreen — this screen only books it.
    with TickerProviderStateMixin, WidgetsBindingObserver, RouteAware {
  String? _selectedVehicle;

  // Polls (nearby vehicles 5 s, fare refresh 20 s) stop while another page
  // covers this one or the app is in the background.
  bool _covered = false;
  bool _backgrounded = false;
  bool _fareRefreshWanted = false;
  bool _nearbyBusy = false;

  // The selected vehicle's fare changed on a refresh: flagged on its row for
  // a few seconds (and announced) instead of changing silently.
  String? _priceUpdatedFor;
  Timer? _priceFlashTimer;

  // One Places session per search (keystrokes + the details call that ends
  // it), and whether _myLocation is a real fix to bias the search with.
  final PlacesSession _places = PlacesSession();
  bool _hasFix = false;
  // Why the last search came back empty (rate limit / offline), if not "no match".
  String? _dropProblem;
  String? _pickupProblem;

  // Real available vehicles around the pickup. These were hard-coded Delhi
  // coordinates, so in any other city the "nearby" vehicles a rider saw while
  // choosing were not there at all — and in Delhi they never moved and were
  // never real. Every type shows until the rider picks one; then only that
  // type (Rapido style), on the vehicle list and the confirm step alike.
  late final AmbientVehicleFleet _fleet;
  Timer? _nearbyTimer;
  // The vehicle list is the server's (real admin type names), not the
  // placeholder list shown before the first estimate.
  bool _vehiclesFromServer = false;

  // ── The fare estimate ──
  // The first list is on its way ("Getting fares…" over the placeholders).
  bool _faresLoading = false;
  // Why there is nothing to book: the server's "not available here" /
  // "service off" message, or an error answer. Shown with Retry, instead of
  // placeholder rows priced "—" that could be chosen and booked at ₹0.
  String? _fareProblem;
  // The estimate got no answer at all (offline / timed out).
  bool _faresOffline = false;

  /// A real pickup: a GPS fix, a place the rider picked, the pin they
  /// dragged, or the home pin — never the map's starting point (New Delhi),
  /// which is what a ride was priced and booked from when GPS failed.
  bool get _pickupKnown => _hasFix || _pickupChosen;

  static num _fareOf(Map<String, dynamic> v) =>
      num.tryParse('${v['price'] ?? ''}'.replaceAll('₹', '').trim()) ?? 0;

  /// The picked vehicle comes from a real, priced estimate for this pickup.
  bool get _canChoose {
    final v = _selectedVehicleData;
    return _pickupKnown && _vehiclesFromServer && _fareProblem == null && v != null && _fareOf(v) > 0;
  }

  // Flat pickup dot and drop square, as on every other ride map. The pickup is
  // drawn larger here because the rider presses and drags it.
  BitmapDescriptor? _pickupGlyph, _dropGlyph;
  double? _glyphDpr;

  // ── Ola-style payment + coupon selection (UI only) ──
  String _paymentMode = 'cash';
  bool _preferFemaleDriver = false;
  // Admin-defined ride preferences for taxi, and the keys the rider picked.
  List<RidePreference> _ridePrefs = const [];
  Set<String> _selectedPrefs = {};
  String _couponCode = '';
  int _couponDiscount = 0;
  final _pickupController = TextEditingController();
  final _dropController = TextEditingController();
  bool _showPickupConfirmation = false;
  // At most kMaxTip (the server refuses more).
  int? _selectedTip;
  bool _locationConfirmed = false;
  bool _showMapPicker = false;
  LatLng _selectedMapLocation = const LatLng(28.6139, 77.2090);
  // The drop's coordinates are a real place (a picked suggestion, the map
  // pin, or passed in) rather than the stand-in that sits on the pickup until
  // a drop is chosen. Only then can pickup and drop be "the same place".
  bool _dropPicked = false;

  /// The airport / station parking areas this trip starts or ends in (from
  /// the estimate): their border on the map and a note in the sheet.
  List<ParkingArea> _parkingAreas = const [];

  /// Pickup and drop are (nearly) the same spot: nothing to book.
  bool get _samePlace => _hasFix && _dropPicked && _dropController.text.trim().isNotEmpty &&
      isSamePlace(_myLocation, _selectedMapLocation);

  /// Says why the trip cannot go ahead (snack bar).
  void _saySamePlace() {
    final m = ScaffoldMessenger.of(context);
    m.hideCurrentSnackBar();
    m.showSnackBar(SnackBar(
      key: const ValueKey('same-place-snack'),
      content: Text(kSamePlaceMessage.tr),
    ));
  }

  /// A drop picked on the pickup itself is taken off again, with the reason.
  void _rejectSameDrop() {
    setState(() {
      _dropController.clear();
      _dropPicked = false;
      _selectedMapLocation = _myLocation;
      _routePoints = [];
    });
    _saySamePlace();
  }
  LatLng _myLocation = const LatLng(28.6139, 77.2090);
  GoogleMapController? _mapController;
  List<TextEditingController> _stopControllers = [];
  final List<LatLng?> _stopLatLng = [];   // resolved coords per stop (parallel to controllers)

  Timer? _fareRefreshTimer;
  // A fare refresh came due (or answered) while a booking was out and was
  // skipped: it runs once the booking is over without a ride.
  bool _fareRefreshMissed = false;

  // Who the ride is for (the "Booking for" chip by the book button).
  BookingFor _bookingFor = const BookingFor.self();

  // ── Route ───────────────────────────────────────────────────
  List<LatLng> _routePoints = [];           // decoded pickup → drop polyline

  // ── Places autocomplete state ──
  List<Map<String, dynamic>> _dropSuggestions = [];
  List<Map<String, dynamic>> _mapPickerSuggestions = [];
  Timer? _searchDebounce;
  final _mapSearchController = TextEditingController();

  // Drop search state. "Searching…" used to be shown whenever the field had
  // text and the list was empty — so it stuck after a suggestion was picked
  // (which empties the list) and whenever a search found nothing.
  bool _searchingDrop = false;
  bool _dropSearchEmpty = false;
  // Bumped per query and on selection, so a slow answer to an older query
  // cannot refill the list after the rider has moved on.
  int _searchSeq = 0;

  // Pickup search. The pickup field had no search at all: typing a new
  // address changed only the text, and the ride was still booked at the GPS
  // point (_myLocation), so the driver went to the wrong place.
  List<Map<String, dynamic>> _pickupSuggestions = [];
  bool _searchingPickup = false;
  bool _pickupSearchEmpty = false;
  // True while the pickup text was typed but no place was picked for it yet.
  bool _pickupEdited = false;
  // The rider set the pickup themselves (suggestion, pin drag): a late GPS
  // fix must not move it back to where the phone is.
  bool _pickupChosen = false;
  // Which field the list under the inputs belongs to.
  bool _listForPickup = false;

  // Stop search. A stop field used to be plain text: typing showed no
  // suggestions and the stop was geocoded blind at booking. It now searches
  // like pickup/drop; [_stopSearchFor] is the stop field the list belongs to
  // (the controller, not an index, so removing another stop cannot retarget it).
  TextEditingController? _stopSearchFor;
  List<Map<String, dynamic>> _stopSuggestions = [];
  bool _searchingStop = false;
  bool _stopSearchEmpty = false;
  String? _stopProblem;

  void _searchPlaces(String q,
      {required bool forMapPicker, bool forPickup = false, TextEditingController? forStop}) {
    _searchDebounce?.cancel();
    final seq = ++_searchSeq;
    if (!forMapPicker) {
      _listForPickup = forPickup && forStop == null;
      _stopSearchFor = forStop;
    }
    if (q.trim().length < 2) {
      setState(() {
        if (forMapPicker) {
          _mapPickerSuggestions = [];
        } else if (forStop != null) {
          _stopSuggestions = [];
          _searchingStop = false;
          _stopSearchEmpty = false;
        } else if (forPickup) {
          _pickupSuggestions = [];
          _searchingPickup = false;
          _pickupSearchEmpty = false;
        } else {
          _dropSuggestions = [];
          _searchingDrop = false;
          _dropSearchEmpty = false;
        }
      });
      return;
    }
    if (!forMapPicker) {
      setState(() {
        if (forStop != null) {
          _searchingStop = true;
          _stopSearchEmpty = false;
        } else if (forPickup) {
          _searchingPickup = true;
          _pickupSearchEmpty = false;
        } else {
          _searchingDrop = true;
          _dropSearchEmpty = false;
        }
      });
    }
    _searchDebounce = Timer(const Duration(milliseconds: 350), () async {
      PlacesResult r = const PlacesResult([], failed: true);
      try {
        r = await ApiService.placesSearch(q,
            lat: _hasFix ? _myLocation.latitude : null,
            lng: _hasFix ? _myLocation.longitude : null,
            sessionToken: _places.token);
      } catch (_) {/* shown as a failed search */}
      if (!mounted || seq != _searchSeq) return;
      final results = r.predictions;
      setState(() {
        if (forMapPicker) {
          _mapPickerSuggestions = results;
        } else if (forStop != null) {
          _stopSuggestions = results;
          _searchingStop = false;
          _stopSearchEmpty = results.isEmpty;
          _stopProblem = r.problem;
        } else if (forPickup) {
          _pickupSuggestions = results;
          _searchingPickup = false;
          _pickupSearchEmpty = results.isEmpty;
          _pickupProblem = r.problem;
        } else {
          _dropSuggestions = results;
          _searchingDrop = false;
          _dropSearchEmpty = results.isEmpty;
          _dropProblem = r.problem;
        }
      });
    });
  }

  void _onPickupTyped(String q) {
    _pickupEdited = true;
    _searchPlaces(q, forMapPicker: false, forPickup: true);
  }

  void _clearPickupSearch() {
    _pickupSuggestions = [];
    _searchingPickup = false;
    _pickupSearchEmpty = false;
    _listForPickup = false;
  }

  // Sets the pickup to a place the rider picked (coordinates, not just text).
  Future<bool> _selectPickupSuggestion(Map<String, dynamic> s) async {
    _searchDebounce?.cancel();
    _searchSeq++;
    final placeId = s['placeId'] as String? ?? '';
    final desc = s['description'] as String? ?? '';
    final details = await ApiService.placeDetails(placeId, sessionToken: _places.token);
    _places.renew(); // the pick ends this search session
    if (!mounted) return false;
    if (details == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not load that place. Please try again.'.tr)),
      );
      return false;
    }
    final ll = LatLng((details['lat'] as num).toDouble(), (details['lng'] as num).toDouble());
    setState(() {
      _myLocation = ll;
      _hasFix = true;
      _pickupController.text = details['address'] as String? ?? desc;
      _pickupEdited = false;
      _pickupChosen = true;
      _clearPickupSearch();
    });
    FocusScope.of(context).unfocus();
    _loadRealFares();
    return true;
  }

  void _clearStopSearch() {
    _stopSearchFor = null;
    _stopSuggestions = [];
    _searchingStop = false;
    _stopSearchEmpty = false;
    _stopProblem = null;
  }

  /// Sets a stop to a place the rider picked: its address and coordinates,
  /// resolved through /places/details like pickup and drop.
  Future<bool> _selectStopSuggestion(Map<String, dynamic> s) async {
    final ctrl = _stopSearchFor;
    _searchDebounce?.cancel();
    _searchSeq++;
    if (ctrl == null) return false;
    final placeId = s['placeId'] as String? ?? '';
    final desc = s['description'] as String? ?? '';
    final details = await ApiService.placeDetails(placeId, sessionToken: _places.token);
    _places.renew(); // the pick ends this search session
    if (!mounted) return false;
    if (details == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not load that place. Please try again.'.tr)),
      );
      return false;
    }
    final i = _stopControllers.indexOf(ctrl);
    if (i < 0) return false; // the stop was removed meanwhile
    final ll = LatLng((details['lat'] as num).toDouble(), (details['lng'] as num).toDouble());
    setState(() {
      ctrl.text = details['address'] as String? ?? desc;
      while (_stopLatLng.length <= i) {
        _stopLatLng.add(null);
      }
      _stopLatLng[i] = ll;
      _clearStopSearch();
    });
    FocusScope.of(context).unfocus();
    return true;
  }

  // "Use current location" in the pickup list: back to the phone's GPS.
  Future<void> _useCurrentLocationForPickup() async {
    _searchDebounce?.cancel();
    _searchSeq++;
    final pos = await LocationService.getCurrentLocation();
    if (!mounted) return;
    if (pos == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Enable GPS / location permission to use this'.tr)),
      );
      return;
    }
    final ll = LatLng(pos.latitude, pos.longitude);
    setState(() {
      _myLocation = ll;
      _hasFix = true;
      _pickupEdited = false;
      _pickupChosen = true;
      _clearPickupSearch();
      _pickupController.text = 'Current Location'.tr;
    });
    FocusScope.of(context).unfocus();
    final addr = await ApiService.reverseGeocode(ll.latitude, ll.longitude);
    if (mounted && addr.isNotEmpty) setState(() => _pickupController.text = addr);
    _loadRealFares();
  }

  /// The rider tapped a destination in the "Plan your ride" list: like
  /// "Confirm Location", straight on to the vehicle list — when there is a
  /// real pickup to price from and nothing else is half-edited (a typed
  /// pickup not picked yet, a stop being searched). Otherwise the drop is
  /// just filled in and Confirm Location stays the way on.
  Future<void> _pickDropSuggestion(Map<String, dynamic> s) async {
    final ok = await _selectSuggestion(s, forMapPicker: false);
    if (!ok || !mounted) return;
    // The drop is where the rider is being picked up: not a trip.
    if (_samePlace) {
      _rejectSameDrop();
      return;
    }
    if (_locationConfirmed || _showMapPicker) return;
    if (!_canContinueFromDrop) return;
    FocusScope.of(context).unfocus();
    setState(() => _locationConfirmed = true);
    // As Confirm Location does: priced (and the route fitted) on the map
    // the vehicle list now shows.
    _loadRealFares();
  }

  /// A pickup is set (a GPS fix, a picked place, the home pin) and neither the
  /// pickup field nor a stop is mid-edit.
  bool get _canContinueFromDrop =>
      _hasFix && !_pickupEdited && !_listForPickup && _stopSearchFor == null &&
      _dropController.text.trim().isNotEmpty;

  Future<bool> _selectSuggestion(Map<String, dynamic> s, {required bool forMapPicker}) async {
    // A choice ends the search: drop any pending or in-flight query.
    _searchDebounce?.cancel();
    _searchSeq++;
    if (!forMapPicker && (_searchingDrop || _dropSearchEmpty)) {
      setState(() {
        _searchingDrop = false;
        _dropSearchEmpty = false;
      });
    }
    final placeId = s['placeId'] as String? ?? '';
    final desc = s['description'] as String? ?? '';
    final details = await ApiService.placeDetails(placeId, sessionToken: _places.token);
    _places.renew(); // the pick ends this search session
    if (!mounted) return false;
    if (details == null) return false;
    final lat = (details['lat'] as num).toDouble();
    final lng = (details['lng'] as num).toDouble();
    setState(() {
      _selectedMapLocation = LatLng(lat, lng);
      _dropPicked = true;
      _dropController.text = details['address'] as String? ?? desc;
      if (forMapPicker) {
        _mapSearchController.text = details['address'] as String? ?? desc;
        _mapPickerSuggestions = [];
      } else {
        _dropSuggestions = [];
      }
    });
    _mapController?.animateCamera(CameraUpdate.newLatLngZoom(_selectedMapLocation, 16));
    // Drop changed → refresh fares using real distance
    _loadRealFares();
    return true;
  }

  final List<int> _tipAmounts = [10, 20, 50, 100];

  // Vehicles to display. Backend already returns only taxi-service vehicles, so we show
  // them all (the entry tab is just a hint). Filter loosely by name if a preselect is given.
  List<Map<String, dynamic>> get _displayVehicles {
    final pre = widget.preselectedVehicle;
    if (pre == null) return _vehicles;
    final p = pre.toLowerCase();
    if (p == 'bike') {
      final m = _vehicles.where((v) => (v['name'] as String).toLowerCase().contains('bike')).toList();
      return m.isNotEmpty ? m : _vehicles;
    }
    if (p == 'auto') {
      final m = _vehicles.where((v) => (v['name'] as String).toLowerCase().contains('auto')).toList();
      return m.isNotEmpty ? m : _vehicles;
    }
    // Cab → cars (everything that isn't bike/auto)
    final m = _vehicles.where((v) {
      final n = (v['name'] as String).toLowerCase();
      return !n.contains('bike') && !n.contains('auto');
    }).toList();
    return m.isNotEmpty ? m : _vehicles;
  }

  String _typeFor(String name, [Object? fromAdmin]) {
    // The admin's own tagline for this tier (Vehicle Types page) wins.
    final own = fromAdmin is String ? fromAdmin.trim() : '';
    if (own.isNotEmpty) return own;
    final n = name.toLowerCase();
    // English here: translated where the row shows it (with the defaults').
    if (n.contains('bike')) return 'Quick Rides';
    if (n.contains('auto')) return 'Affordable';
    if (n.contains('suv')) return 'Spacious';
    if (n.contains('premium') || n.contains('prime')) return 'Luxury';
    return 'Comfortable';
  }
  IconData _iconFor(String name) {
    final n = name.toLowerCase();
    if (n.contains('bike')) return Icons.two_wheeler;
    if (n.contains('auto')) return Icons.electric_rickshaw;
    if (n.contains('suv')) return Icons.airport_shuttle;
    return Icons.directions_car;
  }
  /// Gora's own picture for the type (lib/utils/vehicle_art.dart); a name
  /// that matches none gets the cab's, as it used to.
  String _assetFor(String name) => vehicleArtAsset(name) ?? vehicleArtAsset('cab')!;

  /// The bundled picture of a vehicle in the list: under the admin's picture
  /// when there is one (shown if that does not load), else in its place.
  String? _assetOf(Map v) => (v['asset'] as String?) ?? (v['image'] == '__net__' ? null : v['image'] as String?);

  @override
  void initState() {
    super.initState();
    // Markers reach the map through _fleet.listenable (a ValueListenableBuilder
    // around the GoogleMap) - not a whole-screen setState every frame.
    _fleet = AmbientVehicleFleet(
      vsync: this,
      // One poll long, so a moving vehicle keeps a steady pace between polls.
      duration: kNearbyPoll,
    );
    WidgetsBinding.instance.addObserver(this);
    _startNearbyTimer();
    loadRidePreferences('taxi').then((p) {
      if (mounted) setState(() => _ridePrefs = p);
    });
    // Set default locations (a placeholder in the app's language).
    _pickupController.text = TaxiBookingScreen.shownLabel(widget.fromLocation ?? 'Current Location');
    // Empty so the hint/placeholder shows; user types to search
    _dropController.text = widget.toLocation ?? '';
    // Passed in as real coordinates (not geocoded from the text) — the same
    // field _selectSuggestion sets when the rider picks a place themselves.
    if (widget.initialDropLat != null && widget.initialDropLng != null) {
      _selectedMapLocation = LatLng(widget.initialDropLat!, widget.initialDropLng!);
      _dropPicked = true;
    }
    // The home pin: the pickup from the first frame, chosen by the rider (so
    // no GPS fix replaces it), and the search bias.
    if (_hasInitialPickup) {
      _myLocation = LatLng(widget.initialPickupLat!, widget.initialPickupLng!);
      _hasFix = true;
      _pickupChosen = true;
      if (TaxiBookingScreen.isPlaceholderPickup(widget.fromLocation)) {
        _pickupController.text = TaxiBookingScreen.kPinnedPickupLabel.tr;
      }
      // No drop yet: "selected" sits on the pickup, as after a GPS fix.
      if (widget.initialDropLat == null || widget.initialDropLng == null) _selectedMapLocation = _myLocation;
    }

    // Set preselected vehicle if provided
    if (widget.preselectedVehicle != null) {
      _selectedVehicle = widget.preselectedVehicle;
    }
    
    // If locations are already provided, consider it confirmed
    if (widget.fromLocation != null && widget.toLocation != null) {
      _locationConfirmed = true;
    }
    _initLocation();
    // A drop handed over as text only (an old saved place with no
    // coordinates): find where it is, or it would be booked at the pickup.
    if ((widget.toLocation ?? '').trim().isNotEmpty && !_dropPicked) _resolveDropText();
  }

  /// Looks the drop text up (the way stops are) and sets it as the drop.
  /// Not found: the drop is cleared and the rider asked to choose it again.
  Future<void> _resolveDropText() async {
    final txt = _dropController.text.trim();
    LatLng? ll;
    try {
      final results = await ApiService.placesAutocomplete(txt,
          lat: _hasFix ? _myLocation.latitude : null, lng: _hasFix ? _myLocation.longitude : null);
      if (results.isNotEmpty) {
        final d = await ApiService.placeDetails(results.first['placeId'] as String? ?? '');
        if (d != null && d['lat'] is num && d['lng'] is num) ll = LatLng((d['lat'] as num).toDouble(), (d['lng'] as num).toDouble());
      }
    } catch (_) {}
    if (!mounted || _dropPicked || _dropController.text.trim() != txt) return; // the rider chose meanwhile
    if (ll == null) {
      setState(() { _dropController.clear(); _routePoints = []; });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const ValueKey('drop-not-found-snack'),
        content: Text("Couldn't find that drop. Please choose it again.".tr),
      ));
      return;
    }
    setState(() { _selectedMapLocation = ll!; _dropPicked = true; });
    if (_samePlace) { _rejectSameDrop(); return; }
    _loadRealFares();
  }

  bool get _hasInitialPickup => widget.initialPickupLat != null && widget.initialPickupLng != null &&
      !(widget.initialPickupLat == 0 && widget.initialPickupLng == 0);

  Future<void> _initLocation() async {
    if (_hasInitialPickup) {
      // The pickup came from the home pin: no GPS read. Only its address may
      // still be needed (the pin moved faster than home's lookup).
      _loadRealFares();
      // The vehicles around it now, not at the first 5 s poll.
      _loadNearby();
      if (_pickupController.text == TaxiBookingScreen.kPinnedPickupLabel.tr) {
        final at = _myLocation;
        final addr = await ApiService.reverseGeocode(at.latitude, at.longitude);
        if (mounted && addr.isNotEmpty && _myLocation == at &&
            _pickupController.text == TaxiBookingScreen.kPinnedPickupLabel.tr) {
          setState(() => _pickupController.text = addr);
        }
      }
      return;
    }
    final pos = await LocationService.getCurrentLocation();
    // The rider already set the pickup themselves while GPS was slow.
    if (_pickupChosen || _pickupEdited) {
      _loadRealFares();
      return;
    }
    if (pos != null && mounted) {
      setState(() {
        _myLocation = LatLng(pos.latitude, pos.longitude);
        _hasFix = true;
        // Only set selected = pickup if no drop has been picked yet
        if (_dropController.text.trim().isEmpty) _selectedMapLocation = _myLocation;
      });
      _mapController?.animateCamera(CameraUpdate.newLatLngZoom(_myLocation, 16));
      _loadNearby();
      // Replace generic "Current Location" with the real street/area name
      if (_pickupController.text.trim().isEmpty || _pickupController.text == 'Current Location'.tr) {
        final addr = await ApiService.reverseGeocode(pos.latitude, pos.longitude);
        if (mounted && addr.isNotEmpty) setState(() => _pickupController.text = addr);
      }
    } else if (mounted) {
      // Show a clear message + retry button so the user understands why pickup is wrong
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Could not get your location. Check GPS/location permission.'.tr),
        action: SnackBarAction(label: 'Retry'.tr, onPressed: _initLocation),
        persist: false,
        duration: const Duration(seconds: 6),
      ));
    }
    _loadRealFares();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) {
      appRouteObserver.unsubscribe(this);
      appRouteObserver.subscribe(this, route);
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (dpr == _glyphDpr) return;
    _glyphDpr = dpr;
    PlaceMarkers.pickup(dpr, size: 34).then((d) { if (mounted) setState(() => _pickupGlyph = d); });
    PlaceMarkers.drop(dpr).then((d) { if (mounted) setState(() => _dropGlyph = d); });
  }

  /// The vehicle type the nearby layer shows: the one the rider picked, once
  /// the list holds the server's own type names. Null (every type) before.
  String? get _nearbyType {
    final sel = _selectedVehicle;
    if (!_vehiclesFromServer || sel == null) return null;
    return _vehicles.any((v) => v['name'] == sel) ? sel : null;
  }

  /// Available vehicles near the pickup — every type until the rider picks
  /// one, then only that type. Shown through the vehicle list and the confirm
  /// step, until the booked ride's own screen takes over.
  Future<void> _loadNearby() async {
    if (!mounted || _nearbyBusy) return;
    _nearbyBusy = true;
    final type = _nearbyType;
    var stale = false;
    try {
      final drivers = await ApiService.getNearbyDrivers(
        _myLocation.latitude, _myLocation.longitude,
        radiusKm: 4, vehicleType: type, service: 'taxi',
      );
      // The rider picked another type while this was out: its answer is for
      // the old one. Asked again for the new one right away (below).
      stale = type != _nearbyType;
      if (mounted && !stale) {
        _fleet.onlyType = type;
        if (drivers.isEmpty) {
          _fleet.clear();
        } else {
          await _fleet.update(drivers);
        }
      }
    } catch (_) {/* decoration only — never let it break booking */} finally {
      _nearbyBusy = false;
    }
    // Also when the type changed while the markers were being placed: that
    // narrowing called here, found it busy, and would be lost until the next
    // poll (the map showing every type meanwhile).
    if (mounted && (stale || type != _nearbyType)) _loadNearby();
  }

  void _startNearbyTimer() {
    _nearbyTimer?.cancel();
    _nearbyTimer = Timer.periodic(kNearbyPoll, (_) => _loadNearby());
  }

  /// A vehicle type was picked: only that type on the map, from now.
  void _showOnlySelectedType() {
    _fleet.onlyType = _nearbyType;
    _loadNearby();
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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _backgrounded = true;
      _pausePolls();
    } else if (state == AppLifecycleState.resumed) {
      _backgrounded = false;
      _resumePolls();
    }
  }

  /// True while both polls are stopped.
  @visibleForTesting
  bool get pollsPaused => _nearbyTimer == null && _fareRefreshTimer == null;

  void _pausePolls() {
    _nearbyTimer?.cancel();
    _nearbyTimer = null;
    _fareRefreshTimer?.cancel();
    _fareRefreshTimer = null;
  }

  void _resumePolls() {
    if (!mounted || _covered || _backgrounded) return;
    if (_nearbyTimer == null) {
      _loadNearby();
      _startNearbyTimer();
    }
    // Fares go stale while the rider is away: refresh now, then every 20 s.
    if (_fareRefreshWanted && _fareRefreshTimer == null) _loadRealFares();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    appRouteObserver.unsubscribe(this);
    _priceFlashTimer?.cancel();
    _nearbyTimer?.cancel();
    _fleet.dispose();
    _fareRefreshTimer?.cancel();
    _searchDebounce?.cancel();
    _pickupController.dispose();
    _dropController.dispose();
    _mapSearchController.dispose();
    for (var controller in _stopControllers) {
      controller.dispose();
    }
    super.dispose();
  }

  List<Map<String, dynamic>> _vehicles = [
    {'name': 'Bike', 'type': 'Quick Rides', 'price': '—', 'eta': '—', 'capacity': '1', 'icon': Icons.two_wheeler, 'color': Color(0xFF0A3CC8), 'image': 'assets/images/vehicles/bike.webp'},
    {'name': 'Auto', 'type': 'Affordable', 'price': '—', 'eta': '—', 'capacity': '3', 'icon': Icons.electric_rickshaw, 'color': Color(0xFF0A3CC8), 'image': 'assets/images/vehicles/auto.webp'},
    {'name': 'Cab Economy', 'type': 'Comfortable', 'price': '—', 'eta': '—', 'capacity': '4', 'icon': Icons.directions_car, 'color': Color(0xFF0A3CC8), 'image': 'assets/images/vehicles/cab.webp'},
    {'name': 'SUV', 'type': 'Spacious', 'price': '—', 'eta': '—', 'capacity': '6', 'icon': Icons.airport_shuttle, 'color': Color(0xFF0A3CC8), 'image': 'assets/images/vehicles/suv.webp'},
    {'name': 'Premium', 'type': 'Luxury Sedan', 'price': '—', 'eta': '—', 'capacity': '4', 'icon': Icons.directions_car, 'color': Color(0xFF0A3CC8), 'image': 'assets/images/vehicles/sedan.webp'},
  ];

  // Distance + duration from latest fare estimate (used at booking)
  double _rideDistance = 0;
  int _rideDuration = 0;
  // Trip time to SHOW the rider. Kept separate from _rideDuration because that
  // one is sent back to /rides/book, where it feeds the fare — so it must keep
  // its original semantics and cannot be "improved" here.
  //
  // Preference order: real traffic-aware Directions time > the backend's learned
  // tripEtaMin > the crow-flies fallback. The old UI showed _rideDuration, i.e.
  // straight-line km x 3, which is a flat 20 km/h with no detour and no traffic.
  int _displayTripMin = 0;

  // Which estimate is the latest: an older answer (a 20 s refresh sent before
  // the stops changed) never replaces a newer one.
  int _fareSeq = 0;

  // Fetch real fares from admin zone pricing — uses drop coords if available
  Future<void> _loadRealFares() async {
    if (_fareFrozen()) return;
    // No pickup yet: an estimate from the map's starting point would price a
    // trip that is not the rider's. The list asks them to set one instead.
    if (!_pickupKnown) return;
    final seq = ++_fareSeq;
    if (!_vehiclesFromServer && mounted && !_faresLoading) {
      setState(() {
        _faresLoading = true;
        _faresOffline = false;
      });
    }
    try {
      // Only send drop coords if a real drop was picked (not equal to pickup)
      final hasDrop = _dropController.text.trim().isNotEmpty &&
          (_selectedMapLocation.latitude != _myLocation.latitude ||
              _selectedMapLocation.longitude != _myLocation.longitude);
      // Priced with the stops it will be booked with (a stop is only part of
      // a trip with a drop, as /fare/estimate measures it).
      final stops = hasDrop ? await _resolveStops() : const <Map<String, dynamic>>[];
      if (!mounted || seq != _fareSeq || _fareFrozen()) return;
      final quotedStops = stopsQuoteKey(stops);
      final askedAt = quoteNow();
      final res = await ApiService.estimateFare(
        pickupLat: _myLocation.latitude,
        pickupLng: _myLocation.longitude,
        dropLat: hasDrop ? _selectedMapLocation.latitude : null,
        dropLng: hasDrop ? _selectedMapLocation.longitude : null,
        service: 'taxi',
        stops: [for (final s in stops) {'lat': s['lat'], 'lng': s['lng']}],
      );
      // An answer that comes while a booking is out is dropped too.
      if (seq != _fareSeq || _fareFrozen()) return;
      // Drop is outside the city zone — prompt the user to switch to Outstation
      if (res['outOfZone'] == true && mounted) {
        final zoneName = (res['zone'] as Map?)?['name']?.toString() ?? 'this city'.tr;
        _showOutOfZoneDialog(zoneName);
        return;
      }
      if (!mounted) return;
      if (res['available'] == false) {
        // Switched off, or no zone here: nothing to book, and the server says
        // why. A list already on screen is no longer bookable.
        setState(() {
          _fareProblem = (res['message'] ?? res['error'] ?? 'Rides are not available here right now.').toString();
          _vehiclesFromServer = false;
          _showPickupConfirmation = false;
        });
        return;
      }
      if (res['error'] != null && res['available'] != true) {
        // An error answer (too many requests, a server fault). Before any
        // list it is said, with Retry; a failed refresh keeps the list.
        if (!_vehiclesFromServer) setState(() => _fareProblem = res['error'].toString());
        return;
      }
      if (res['available'] == true && res['vehicles'] is List) {
        final apiVehicles = res['vehicles'] as List;
        final sel = _selectedVehicle;
        final oldPrice = sel == null ? null : _priceOf(sel);
        setState(() {
          _rideDistance = (res['distance'] as num?)?.toDouble() ?? 0;
          _rideDuration = (res['duration'] as num?)?.toInt() ?? 0;
          _displayTripMin = (res['tripEtaMin'] as num?)?.toInt() ?? _rideDuration;
          // Build the vehicle list straight from backend (real admin VehicleType names,
          // so the booked vehicleType matches what the driver registered with).
          if (apiVehicles.isNotEmpty) {
            // Why prices are up ("Rain"), shown on each surged vehicle's chip.
            final surgeReason = surgeReasonOf(res);
            // A type priced 0 for this trip (no pricing set up) is not offered.
            _vehicles = apiVehicles.where((a) => a is! Map || a['fare'] is! num || (a['fare'] as num) > 0).map<Map<String, dynamic>>((a) {
              final name = (a['name'] as String?) ?? 'Vehicle';
              final eta = a['etaMin'];
              final raw = (a['imageUrl'] as String?) ?? '';
              return {
                'name': name,
                'type': _typeFor(name, a['tagline']),
                'price': a['fare'] != null ? '₹${a['fare']}' : '—',
                'eta': eta is num ? '$eta min' : 'No driver',
                'capacity': '${a['capacity'] ?? 4}',
                'icon': _iconFor(name),
                'color': const Color(0xFF0A3CC8),
                'image': raw.isEmpty ? _assetFor(name) : '__net__',
                'networkImage': raw.isEmpty ? '' : AppConfig.imageUrl(raw),
                'asset': _assetFor(name),
                // Server-signed price — replayed at booking so the backend only
                // ever accepts a fare it produced itself.
                'quoteToken': a['quoteToken'],
                // The stops that price includes ([stopsQuoteKey]). The estimate
                // is asked WITH the trip's stops, so the list, the confirm step
                // and the booking show one figure: a ride used to be listed at
                // its stop-less price (₹150) and booked, silently, at the
                // price with its stops (₹230).
                'quotedStops': quotedStops,
                // When it was asked: an old quote is asked again before it
                // is booked with (quoteIsStale).
                'quotedAt': askedAt,
                // Above 1: the fare includes surge ("High demand" chip).
                'surgeMultiplier': a['surgeMultiplier'] is num ? a['surgeMultiplier'] : null,
                'surgeReason': surgeReason,
                // ₹ of the fare that is the admin's toll per km (0 = none).
                'toll': a['toll'] is num ? (a['toll'] as num).round() : 0,
                // ₹ of the fare that is airport / station parking (0 = none).
                'parking': a['parking'] is num ? (a['parking'] as num).round() : 0,
                // Which areas and sides (the note under the trip names them).
                'parkingLines': a['parkingLines'],
                // The admin's allowed models ("Our fleet" on the ride's sheet).
                'models': a['models'],
              };
            }).toList();
            // Keep selection valid. A home tile preselects by a loose name
            // ("Cab Economy" while the admin's type is "Cab"): instead of
            // leaving nothing selected (Book disabled until the rider taps
            // one), pick the first vehicle of that tile's group.
            if (_selectedVehicle != null && !_vehicles.any((v) => v['name'] == _selectedVehicle)) {
              final group = _displayVehicles;
              _selectedVehicle = widget.preselectedVehicle != null && group.isNotEmpty
                  ? group.first['name'] as String?
                  : null;
            }
            _vehiclesFromServer = true;
            _fareProblem = _vehicles.isEmpty ? 'No rides are available here right now.' : null;
            _faresOffline = false;
            _parkingAreas = ParkingArea.fromEstimate(res);
            // The ride on the confirm step is no longer offered: back to the
            // list rather than a confirm step for nothing.
            if (_showPickupConfirmation && _selectedVehicleData == null) _showPickupConfirmation = false;
          } else {
            _fareProblem = 'No rides are available here right now.';
          }
        });
        // A home tile's pick now has its real type name: narrow the map to it.
        if (_fleet.onlyType != _nearbyType) _showOnlySelectedType();
        final newPrice = sel == null || _selectedVehicle != sel ? null : _priceOf(sel);
        if (sel != null && fareChanged(oldPrice, newPrice)) _flashPriceUpdated(sel, newPrice!);
      }
      // Once we have a drop, also fetch real road directions for polyline + road distance
      if (hasDrop) await _loadDirections();
      // Keep ETAs/fares fresh while the user is picking a vehicle (until ride is booked)
      _startFareRefresh();
    } catch (_) {
      // No answer. Before any list: said, with Retry (no "—" rows to book).
      // A failed refresh keeps the list it had.
      if (mounted && !_vehiclesFromServer && seq == _fareSeq) setState(() => _faresOffline = true);
    } finally {
      if (mounted && _faresLoading && seq == _fareSeq) setState(() => _faresLoading = false);
    }
  }

  /// True — and the refresh noted as skipped — while a booking is out: its
  /// spinner, or "Fare updated ₹X → ₹Y, continue?". A refresh then replaced
  /// the list under the dialog, and Continue booked the refreshed price and
  /// quote (stops unchanged, so not asked again), not the one the rider
  /// accepted. The list now stays as it is until the booking is over
  /// (_startBooking), and the booking goes out with [_bookingQuote].
  bool _fareFrozen() {
    if (!_booking) return false;
    _fareRefreshMissed = true;
    return true;
  }

  /// Retry on the "no fares" card.
  void _retryFares() {
    setState(() {
      _fareProblem = null;
      _faresOffline = false;
    });
    _loadRealFares();
  }

  /// No pickup yet (GPS failed or is off): say so, with the way out.
  void _askForPickup() {
    final m = ScaffoldMessenger.of(context);
    m.hideCurrentSnackBar();
    m.showSnackBar(SnackBar(
      key: const ValueKey('set-pickup-snack'),
      content: Text('Set your pickup first: use your current location or search for it.'.tr),
      persist: false,
      duration: const Duration(seconds: 6),
      action: SnackBarAction(label: 'Use current location'.tr, onPressed: _useCurrentLocationForPickup),
    ));
  }

  // Refresh fare estimate every 20s so driver ETA stays current. Stops once a ride is booked.
  void _startFareRefresh() {
    _fareRefreshWanted = true;
    if (_covered || _backgrounded) return; // resumes on didPopNext / resume
    if (_fareRefreshTimer != null && _fareRefreshTimer!.isActive) return;
    _fareRefreshTimer = Timer.periodic(const Duration(seconds: 20), (t) {
      if (!mounted) { t.cancel(); _fareRefreshTimer = null; return; }
      _loadRealFares();
    });
  }

  String? _priceOf(String name) {
    for (final v in _vehicles) {
      if (v['name'] == name) return v['price'] as String?;
    }
    return null;
  }

  void _flashPriceUpdated(String name, String price) {
    _priceFlashTimer?.cancel();
    setState(() => _priceUpdatedFor = name);
    // For screen readers too: the number under their finger just changed.
    SemanticsService.announce('Price updated: {name} is now {price}'.trf({'name': name, 'price': price}), TextDirection.ltr);
    _priceFlashTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _priceUpdatedFor = null);
    });
  }

  // Shown when user picks a drop OUTSIDE the pickup city zone — offers to switch to Outstation
  bool _outOfZoneDialogShown = false;
  void _showOutOfZoneDialog(String zoneName) {
    if (_outOfZoneDialogShown) return; // don't spam the user on every refresh
    _outOfZoneDialogShown = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(children: [
          const Icon(Icons.swap_horizontal_circle, color: Color(0xFFFF9800), size: 28),
          const SizedBox(width: 8),
          Expanded(child: Text('Out of City'.tr, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
        ]),
        content: Text(
          "Your destination is outside the {zone} zone. Local taxi rides aren't available across cities — please switch to Outstation (Intercity) ride."
              .trf({'zone': zoneName}),
          style: const TextStyle(fontSize: 14, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () { _outOfZoneDialogShown = false; Navigator.pop(context); },
            child: Text('Cancel'.tr),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0A3CC8), foregroundColor: Colors.white),
            onPressed: () {
              Navigator.pop(context); // close dialog
              // To Outstation with this trip already in it: the pickup and the
              // drop the rider picked (a popular place 40 km off, say). It used
              // to open blank, and the rider had to find both again.
              final out = outstationForTrip(
                pickupText: _pickupController.text,
                pickup: _hasFix ? _myLocation : null,
                dropText: _dropController.text,
                drop: _dropPicked ? _selectedMapLocation : null,
              );
              Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => out));
            },
            icon: const Icon(Icons.map, size: 16),
            label: Text('Switch to Outstation'.tr),
          ),
        ],
      ),
    );
  }

  // Fetch encoded polyline + road distance + duration; decode + draw + fit-bounds
  Future<void> _loadDirections() async {
    try {
      final d = await ApiService.getDirections(
        originLat: _myLocation.latitude,
        originLng: _myLocation.longitude,
        destLat: _selectedMapLocation.latitude,
        destLng: _selectedMapLocation.longitude,
      );
      if (d['polyline'] is String && (d['polyline'] as String).isNotEmpty) {
        final pts = decodePolyline(d['polyline'] as String);
        if (!mounted) return;
        setState(() {
          _routePoints = pts;
          // Prefer road distance + duration from Directions over Haversine
          if (d['distanceKm'] != null) _rideDistance = (d['distanceKm'] as num).toDouble();
          if (d['durationMin'] != null) {
            _rideDuration = (d['durationMin'] as num).toInt();
            // Measured and traffic-aware — better than any model estimate.
            _displayTripMin = _rideDuration;
          }
        });
        _fitMapToRoute();
      }
    } catch (_) {/* fallback to estimateFare values */}
  }

  /// The "Confirm pickup" step, before anything is booked.
  bool get _confirmingPickup => _showPickupConfirmation;

  /// Close in on the pickup, for the rider to check (and drag) the pin.
  void _focusPickup() =>
      _mapController?.animateCamera(CameraUpdate.newLatLngZoom(_myLocation, 17));

  // Fit map to pickup + drop + driver (if known) bounds
  void _fitMapToRoute() {
    // While the rider checks the pickup the map stays on it: a fare refresh
    // (every 20s) used to zoom back out to the whole route.
    if (_confirmingPickup) {
      _focusPickup();
      return;
    }
    final pts = <LatLng>[];
    pts.add(_myLocation);
    if (_routePoints.isNotEmpty) pts.addAll(_routePoints);
    if (_dropController.text.trim().isNotEmpty) pts.add(_selectedMapLocation);
    final b = boundsFromPoints(pts);
    if (b == null || _mapController == null) return;
    _mapController!.animateCamera(CameraUpdate.newLatLngBounds(b, 60));
  }

  // Book the ride against the backend (keeps UI; only sends real data)
  // Resolve each non-empty stop text to {address, lat, lng} (geocode if coords missing)
  Future<List<Map<String, dynamic>>> _resolveStops() async {
    final out = <Map<String, dynamic>>[];
    for (int i = 0; i < _stopControllers.length; i++) {
      final txt = _stopControllers[i].text.trim();
      if (txt.isEmpty) continue;
      LatLng? ll = i < _stopLatLng.length ? _stopLatLng[i] : null;
      if (ll == null) {
        final ctrl = _stopControllers[i];
        final results = await ApiService.placesAutocomplete(txt,
            lat: _hasFix ? _myLocation.latitude : null, lng: _hasFix ? _myLocation.longitude : null);
        if (results.isNotEmpty) {
          final d = await ApiService.placeDetails(results.first['placeId'] as String? ?? '');
          if (d != null && d['lat'] != null) ll = LatLng((d['lat'] as num).toDouble(), (d['lng'] as num).toDouble());
        }
        // Kept for this text, so the fare refresh and the booking use the
        // same point (and do not look it up again) — unless the stop was
        // edited or removed meanwhile.
        final j = _stopControllers.indexOf(ctrl);
        if (ll != null && j >= 0 && ctrl.text.trim() == txt) {
          while (_stopLatLng.length <= j) {
            _stopLatLng.add(null);
          }
          _stopLatLng[j] = ll;
        }
      }
      if (ll != null) out.add({'address': txt, 'lat': ll.latitude, 'lng': ll.longitude});
    }
    return out;
  }

  // A booking request is out: every booking control is locked.
  bool _booking = false;

  /// The ride as the rider accepted it, which the booking goes out with: the
  /// picked row as it was when Book was tapped (price, signed quote, the stops
  /// and time it was quoted for) — after a "Fare updated" Continue, the quote
  /// that dialog showed. A copy: a refresh replacing the list never changes
  /// it. Kept after a booking for the ride screen's "Try again" ([_bookRide]).
  Map<String, dynamic>? _bookingQuote;

  /// True while a booking request is out. Booking controls are hidden and
  /// inert while it is. Once booked, the ride replaces this screen.
  bool get _bookingLocked => _booking;

  /// Books once, then tracks — and pays for — the ride on ActiveRideScreen,
  /// like every other service. This screen used to track the ride in its own
  /// sheets and charge it on completion itself, a second payment path beside
  /// the live ride screen's.
  Future<void> _startBooking() async {
    if (_bookingLocked) return;
    if (!_pickupKnown) {
      _askForPickup();
      return;
    }
    // Never a placeholder row ("—", booked at ₹0) or a list the server has
    // since said is not available.
    if (!_canChoose) return;
    // The pickup pin dragged onto the drop (or a drop passed in that is where
    // the rider stands): no trip to book.
    if (_samePlace) {
      _saySamePlace();
      return;
    }
    final picked = _selectedVehicleData;
    if (picked == null) return;
    _bookingQuote = Map<String, dynamic>.of(picked);
    setState(() => _booking = true);
    String? booked;
    try {
      booked = await bookAndTrack(context, book: _bookRide);
    } finally {
      if (mounted) {
        setState(() => _booking = false);
        if (booked == null) {
          // Not booked (cancelled, refused): the next Book takes the list as
          // it is then, and the prices go on refreshing — first the one
          // skipped while the booking was out.
          _bookingQuote = null;
          if (_fareRefreshMissed) {
            _fareRefreshMissed = false;
            _loadRealFares();
          }
        }
      }
    }
  }

  /// What /fare/estimate is asked for this trip. The quote is signed over it,
  /// so a ride with stops is quoted with the same stops it is booked with.
  Map<String, dynamic> _estimateBody({List<Map<String, dynamic>> stops = const []}) {
    final hasDrop = _dropController.text.trim().isNotEmpty &&
        (_selectedMapLocation.latitude != _myLocation.latitude ||
            _selectedMapLocation.longitude != _myLocation.longitude);
    return {
      'pickupLat': _myLocation.latitude,
      'pickupLng': _myLocation.longitude,
      'dropLat': hasDrop ? _selectedMapLocation.latitude : null,
      'dropLng': hasDrop ? _selectedMapLocation.longitude : null,
      'service': 'taxi',
      'weightKg': 0,
      'totalHours': 0,
      'tripType': 'one_way',
      if (stops.isNotEmpty) 'stops': [for (final s in stops) {'lat': s['lat'], 'lng': s['lng']}],
    };
  }

  /// Books the ride and returns the server's answer.
  ///
  /// It goes out with [_bookingQuote] — what the rider accepted — never with
  /// whatever a refresh has put in the list since. A ride whose stops changed,
  /// a quote older than [kQuoteMaxAge] (the rider sat on "Fare updated", say;
  /// /rides/book refuses one past 20 minutes) or a "Try again" ([freshQuote])
  /// is quoted again first with exactly the inputs it is booked with: the same
  /// price books with the new quote, another is put to the rider ("₹X → ₹Y")
  /// and nothing is booked until they Continue. The fare sent is the quoted
  /// one in full: the server validates the coupon (only the code is sent) and
  /// takes its discount off what the rider pays.
  Future<Map<String, dynamic>> _bookRide(String clientRequestId, bool freshQuote) async {
    // Never book a drop that is only text: its point would be the pickup's.
    if (_dropController.text.trim().isNotEmpty && !_dropPicked) {
      return {'error': 'Please choose your drop from the list'.tr};
    }
    final quote = _bookingQuote ??= Map<String, dynamic>.of(_vehicles.firstWhere((v) => v['name'] == _selectedVehicle));
    final vehicle = quote['name'] as String?;
    final stops = await _resolveStops();
    // The list was priced with these stops: its quote is the one to book.
    // Stops changed since, an old quote, or a "Try again" (whose quote may
    // have expired): quoted again with exactly what is booked — and a price
    // that is not the one accepted is put to the rider first, never booked
    // silently.
    final stopsKey = stopsQuoteKey(stops);
    final stopsChanged = stopsKey != (quote['quotedStops'] ?? '');
    final stale = quoteIsStale(quote['quotedAt'] as DateTime?);
    if (freshQuote || stopsChanged || stale) {
      final shown = quote['price'] as String?;
      final askedAt = quoteNow();
      final q = await freshQuoteFor(_estimateBody(stops: stops), vehicle);
      if (q == null || q['fare'] is! num) {
        // No price for the stops as they are now: the one on screen is not it.
        if (stopsChanged) return {'error': 'Could not get the fare for your stops. Check your connection and try again.'.tr};
      } else {
        final fresh = <String, dynamic>{
          'quoteToken': q['quoteToken'],
          'price': '₹${q['fare']}',
          if (q['toll'] is num) 'toll': (q['toll'] as num).round(),
          if (q['parking'] is num) 'parking': (q['parking'] as num).round(),
          if (q.containsKey('parkingLines')) 'parkingLines': q['parkingLines'],
          'quotedStops': stopsKey,
          'quotedAt': askedAt,
        };
        // What Continue on "Fare updated" books — and what the row shows.
        quote.addAll(fresh);
        for (final v in _vehicles) {
          if (v['name'] == vehicle) v.addAll(fresh);
        }
        if (fareChanged(shown, quote['price'] as String?)) {
          return fareChangedAnswer(from: shown, to: q['fare'] as num);
        }
      }
    }
    final basePrice = int.tryParse((quote['price'] as String).replaceAll('₹', '')) ?? 0;
    final tip = (_selectedTip ?? 0).clamp(0, kMaxTip);
    return ApiService.bookRide({
      'clientRequestId': clientRequestId,
      // A placeholder still in a field goes out in English, never translated.
      'pickupAddress': TaxiBookingScreen.serverLabel(_pickupController.text),
      'dropAddress': TaxiBookingScreen.serverLabel(_dropController.text),
      'pickupLat': _myLocation.latitude,
      'pickupLng': _myLocation.longitude,
      'dropLat': _selectedMapLocation.latitude,
      'dropLng': _selectedMapLocation.longitude,
      'service': 'taxi',
      'vehicleType': vehicle,
      'fare': basePrice,
      'tip': tip,
      'distance': _rideDistance,
      'duration': _rideDuration,
      'stops': stops,
      'paymentMode': _paymentMode,
      if (_couponCode.isNotEmpty) 'couponCode': _couponCode,
      'quoteToken': quote['quoteToken'],
      'preferFemaleDriver': _preferFemaleDriver,
      ..._bookingFor.toBody(),
      // Only keys still on offer: the list may have changed since the pick.
      if (_selectedPrefs.isNotEmpty)
        'preferences': _ridePrefs.map((p) => p.key).where(_selectedPrefs.contains).toList(),
    });
  }

  // A tap on the ride: its details sheet, Ola-style (the vehicle, three
  // features, the fare card with its fine print, our fleet, Done). Before
  // booking it shows the quote as the estimate gave it; the ride screen shows
  // the server's own figures once it is booked.
  void _showFareBreakdown() {
    final v = _selectedVehicleData;
    if (v == null) return;
    final name = (v['name'] ?? '').toString();
    final net = (v['image'] == '__net__') ? (v['networkImage'] as String?) : null;
    final price = (v['price'] ?? '').toString();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheet) => RideFareSheet(
        name: name,
        tagline: (v['type'] ?? '').toString(),
        // The row's own figure ("₹75"); none yet shows "—".
        fare: num.tryParse(price.replaceAll('₹', '').trim()),
        toll: v['toll'] is num ? v['toll'] as num : 0,
        parking: v['parking'] is num ? v['parking'] as num : 0,
        parkingLines: v['parkingLines'],
        models: v['models'] is List ? v['models'] as List : null,
        distanceKm: _rideDistance,
        tripMin: _displayTripMin,
        withStops: _stopControllers.any((c) => c.text.trim().isNotEmpty),
        networkUrl: net,
        asset: _assetOf(v),
        fallbackIcon: v['icon'] as IconData? ?? Icons.directions_car,
        onDone: () => Navigator.pop(sheet),
      ),
    );
  }

  // Build Google Maps marker set
  Set<Marker> _buildMapMarkers(Set<Marker> fleet) {
    final markers = <Marker>{};

    // Pickup (your location) — draggable so rider can fine-tune.
    // Green, as pickup is everywhere else in the app; this map alone had pickup
    // red and drop green, the reverse of the ride screen it leads to.
    // On "Confirm pickup" it is a full green pin, drawn above the vehicles: the
    // small dot was hidden under the GPS dot and nearby cars, so the "drag the
    // green pin" the sheet asks for could not be found.
    final pickupPin = _confirmingPickup || _pickupGlyph == null;
    markers.add(Marker(
      markerId: const MarkerId('pickup'),
      position: _myLocation,
      draggable: true,
      zIndexInt: 5,
      anchor: pickupPin ? const Offset(0.5, 1.0) : const Offset(0.5, 0.5),
      icon: pickupPin ? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen) : _pickupGlyph!,
      infoWindow: InfoWindow(title: 'Pickup (drag to adjust)'.tr),
      onDragEnd: (LatLng p) async {
        setState(() {
          _myLocation = p;
          _hasFix = true;
          _pickupChosen = true;
          _pickupEdited = false;
        });
        // Update pickup address via reverse geocode
        final addr = await ApiService.reverseGeocode(p.latitude, p.longitude);
        if (mounted && addr.isNotEmpty) setState(() => _pickupController.text = addr);
        // Recompute fares + polyline with new pickup
        _loadRealFares();
      },
    ));

    // Drop marker (whenever a drop is set)
    if (_dropController.text.trim().isNotEmpty) {
      markers.add(Marker(
        markerId: const MarkerId('drop'),
        position: _selectedMapLocation,
        anchor: _dropGlyph != null ? const Offset(0.5, 0.5) : const Offset(0.5, 1.0),
        icon: _dropGlyph ?? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRed),
        infoWindow: InfoWindow(title: 'Drop'.tr, snippet: _dropController.text),
      ));
    }

    // Real nearby vehicles of the selected type.
    markers.addAll(fleet);

    return markers;
  }

  Set<Polyline> _buildMapPolylines() {
    final lines = <Polyline>{};
    // Trip polyline (pickup → drop) — drawn whenever route is available
    if (_routePoints.isNotEmpty) {
      lines.add(Polyline(
        polylineId: const PolylineId('trip'),
        points: _routePoints,
        color: const Color(0xFF0A3CC8),
        width: 5,
      ));
    }
    return lines;
  }

  /// The picked vehicle's row from the fare estimate, or null.
  /// The parking lines the note shows: the chosen ride's, else the first
  /// ride that has any (before one is chosen).
  dynamic get _parkingLinesShown {
    final sel = _selectedVehicleData;
    if (sel != null) return sel['parkingLines'];
    for (final v in _vehicles) {
      if ((v['parking'] as num? ?? 0) > 0) return v['parkingLines'];
    }
    return null;
  }

  Map<String, dynamic>? get _selectedVehicleData {
    for (final v in _vehicles) {
      if (v['name'] == _selectedVehicle) return v;
    }
    return null;
  }

  /// From the confirm step back to the vehicle list.
  void _backToVehicles() {
    setState(() => _showPickupConfirmation = false);
    WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _fitMapToRoute(); });
  }

  /// Vehicle list → the confirm step.
  void _toConfirmStep() {
    if (!_pickupKnown) {
      _askForPickup();
      return;
    }
    if (!_canChoose) return;
    if (_samePlace) {
      _saySamePlace();
      return;
    }
    setState(() => _showPickupConfirmation = true);
    // After the frame, so the map padding for the confirm sheet is in place
    // and the pin lands in the visible part.
    WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _focusPickup(); });
  }

  @override
  Widget build(BuildContext context) {
    // Show full screen location selection first
    if (!_locationConfirmed) {
      return _buildLocationSelectionScreen();
    }

    // The confirm step: one screen with the pickup (on the map, draggable),
    // the ride and its fare, payment, coupon, tip and options, and one
    // "Book" button — what used to be "Confirm pickup" and then a separate
    // "Confirm your ride" sheet.
    final picked = _selectedVehicleData;
    final confirming = _showPickupConfirmation && picked != null;
    // Sheet sizes: the vehicle list rests at ~45%, the confirm step a little
    // higher (it carries more), both drag up to see everything.
    final sheetInit = confirming ? 0.50 : 0.45;
    final sheetMin = confirming ? 0.30 : 0.35;
    const sheetMax = 0.88;

    // Show map and vehicle selection after location is confirmed
    return PopScope(
      // Back on the confirm step returns to the vehicle list (it used to
      // leave the booking altogether).
      canPop: !confirming,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_bookingLocked) _backToVehicles();
      },
      child: Scaffold(
      body: LayoutBuilder(builder: (context, box) => Stack(
              children: [
                // Only the map rebuilds while the nearby vehicles glide.
                ValueListenableBuilder<Set<Marker>>(
                  valueListenable: _fleet.listenable,
                  builder: (context, fleet, _) => GoogleMap(style: mapStyleFor(context), 
                  initialCameraPosition: CameraPosition(target: _myLocation, zoom: 15),
                  onMapCreated: (c) {
                    _mapController = c;
                    _mapController?.animateCamera(CameraUpdate.newLatLngZoom(_myLocation, 15));
                  },
                  myLocationEnabled: true,
                  myLocationButtonEnabled: false,
                  zoomControlsEnabled: false,
                  mapToolbarEnabled: false,
                  // Route fits land in the part of the map the sheet leaves visible.
                  padding: EdgeInsets.only(
                    top: MediaQuery.of(context).padding.top + 56,
                    bottom: box.maxHeight * sheetInit,
                  ),
                  markers: _buildMapMarkers(fleet),
                  polylines: _buildMapPolylines(),
                  // The airport / station the trip starts or ends in, outlined.
                  polygons: parkingPolygons(_parkingAreas),
                )),
                // Back — same as the system back button.
                Positioned(
                    top: 0, left: 0,
                    child: SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 0, 0),
                        child: MapCircleButton(
                          icon: Icons.arrow_back,
                          tooltip: 'Back'.tr,
                          onTap: () => Navigator.maybePop(context),
                        ),
                      ),
                    ),
                  ),
                if (!_bookingLocked)
                  DraggableScrollableSheet(
                    // A new key per step, so switching to the confirm step
                    // rebuilds the sheet at its own resting size.
                    key: ValueKey(confirming),
                    initialChildSize: sheetInit,
                    minChildSize: sheetMin,
                    maxChildSize: sheetMax,
                    builder: (context, scrollController) {
                      return RideSheetContainer(
                        radius: 24,
                        child: ListView(
                          controller: scrollController,
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                          children: [
                            const SheetHandle(bottom: 14),
                            if (confirming)
                              ..._confirmStep(picked)
                            else ...[
                              // ── Pickup → Drop + Distance card ──
                              _buildTripSummaryCard(),
                              if (_samePlace) ...[const SizedBox(height: 10), _samePlaceBanner()],
                              if (_parkingAreas.isNotEmpty) ...[
                                const SizedBox(height: 10),
                                ParkingAreaNote(areas: _parkingAreas, lines: _parkingLinesShown),
                              ],
                              const SizedBox(height: 18),
                              RideSectionTitle('Choose a ride'.tr, size: 20),
                              const SizedBox(height: 8),
                              if (!_pickupKnown)
                                _setPickupCard()
                              else if (_fareProblem != null || _faresOffline)
                                _fareProblemCard()
                              else ...[
                                if (!_vehiclesFromServer) _gettingFares(),
                                ..._displayVehicles.map((v) => _buildVehicleCard(v)),
                              ],
                              const SizedBox(height: 12),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
              ],
            )),
      // The bar is the Scaffold's bottom bar, so a snack bar (a coupon applied,
      // a refusal) shows above it instead of over the Book button.
      bottomNavigationBar: _bookingLocked
          ? null
          : confirming
          ? PrimaryCtaBar(
              key: const ValueKey('confirm-cta'),
              // Payment method and coupon right above the button (Rapido's
              // "Cash · Offers" row), for the fare the rider is booking, and
              // who the ride is for.
              top: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                PaymentCouponBar(
                baseFare: int.tryParse((picked['price'] as String).replaceAll('₹', '')) ?? 0,
                // The server's preview (/promos/preview) for this trip, tip
                // included, as the booking will see it.
                service: 'taxi',
                tip: (_selectedTip ?? 0).clamp(0, kMaxTip),
                pickupLat: _myLocation.latitude,
                pickupLng: _myLocation.longitude,
                // Show what the booking already holds (display only).
                initialPaymentMode: _paymentMode,
                initialCouponCode: _couponCode,
                initialCouponDiscount: _couponDiscount,
                onChanged: (pm, cc, cd) {
                  setState(() {
                    _paymentMode = pm;
                    _couponCode = cc;
                    _couponDiscount = cd;
                  });
                },
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: BookingForChip(
                    value: _bookingFor,
                    onChanged: (b) => setState(() => _bookingFor = b),
                  ),
                ),
              ]),
              // The vehicle's name as shown (Bike → बाइक); the booking still
              // sends the admin's own name.
              label: 'Book {vehicle}'.trf({'vehicle': (picked['name'] as String).tr}),
              onPressed: _bookingLocked || !_canChoose ? null : _startBooking,
            )
          : PrimaryCtaBar(
              // The method and coupon are picked on the confirm step (where the
              // vehicle, and so the fare, is fixed); this chip shows the choice.
              leading: _paymentChip(),
              top: Align(
                alignment: Alignment.centerLeft,
                child: BookingForChip(
                  value: _bookingFor,
                  onChanged: (v) => setState(() => _bookingFor = v),
                ),
              ),
              label: _selectedVehicle == null
                  ? 'Select a vehicle'.tr
                  // The vehicle's name as shown (Bike → बाइक); the booking
                  // still sends the admin's own name.
                  : 'Choose {vehicle}'.trf({'vehicle': _selectedVehicle!.tr}),
              // Only a real, priced ride from this pickup's estimate.
              onPressed: _selectedVehicle == null || _bookingLocked || !_canChoose ? null : _toConfirmStep,
            ),
    ),
    );
  }

  /// "Getting fares…" above the placeholder rows until the estimate lands.
  Widget _gettingFares() => Padding(
    key: const ValueKey('fares-loading'),
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(children: [
      SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: RideUi.accent(context))),
      const SizedBox(width: 10),
      Text('Getting fares…'.tr, style: RideUi.caption(context, size: 13)),
    ]),
  );

  /// No GPS fix and no pickup picked: nothing can be priced until there is one.
  Widget _setPickupCard() => Container(
    key: const ValueKey('set-pickup'),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: RideUi.accent(context).withValues(alpha: 0.07),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: RideUi.accent(context).withValues(alpha: 0.25)),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(Icons.location_searching_rounded, color: RideUi.accent(context), size: 22),
        const SizedBox(width: 10),
        Expanded(child: Text('Set your pickup'.tr, style: RideUi.body(context, size: 15, weight: FontWeight.w800))),
      ]),
      const SizedBox(height: 6),
      Text("We couldn't find where you are. Turn on location, or search for your pickup.".tr,
          style: RideUi.caption(context, size: 13)),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 4, children: [
        OutlinedButton.icon(
          key: const ValueKey('set-pickup-gps'),
          onPressed: _useCurrentLocationForPickup,
          icon: const Icon(Icons.my_location_rounded, size: 18),
          label: Text('Use current location'.tr),
        ),
        TextButton(
          key: const ValueKey('set-pickup-search'),
          onPressed: () => setState(() => _locationConfirmed = false),
          child: Text('Search pickup'.tr),
        ),
      ]),
    ]),
  );

  /// The estimate said no (not here, service off, an error) or got no answer.
  Widget _fareProblemCard() {
    final offline = _fareProblem == null;
    final msg = offline ? ApiService.offlineMessage.tr : _fareProblem!.tr;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? Colors.orange[200]! : Colors.orange[900]!;
    return Container(
      key: const ValueKey('fare-problem'),
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 6),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(offline ? Icons.wifi_off_rounded : Icons.info_outline_rounded, color: fg, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(msg, key: const ValueKey('fare-problem-text'),
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: fg))),
        ]),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            key: const ValueKey('fare-retry'),
            onPressed: _retryFares,
            child: Text('Retry'.tr),
          ),
        ),
      ]),
    );
  }

  /// "Pickup and drop can't be the same place", with a way to change the drop.
  Widget _samePlaceBanner() {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);
    return Container(
      key: const ValueKey('same-place-warning'),
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: dark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: fg.withValues(alpha: 0.35)),
      ),
      child: Row(children: [
        Icon(Icons.wrong_location_outlined, size: 20, color: fg),
        const SizedBox(width: 8),
        Expanded(
          child: Text(kSamePlaceMessage.tr, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: fg)),
        ),
        TextButton(
          key: const ValueKey('same-place-change'),
          onPressed: () => setState(() {
            _showPickupConfirmation = false;
            _locationConfirmed = false;
          }),
          style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8), minimumSize: const Size(0, 32)),
          child: Text('Change drop'.tr, style: TextStyle(fontWeight: FontWeight.w800, color: RideUi.accent(context))),
        ),
      ]),
    );
  }

  /// The confirm step's sheet: pickup (drag the pin on the map), the picked
  /// ride and its fare, tip, preferences. Payment, coupon, who the ride is
  /// for and the Book button sit in the bar under it.
  List<Widget> _confirmStep(Map<String, dynamic> v) {
    final name = (v['name'] ?? '').toString();
    final net = (v['image'] == '__net__') ? (v['networkImage'] as String?) : null;
    final etaText = (v['eta'] ?? '').toString();
    final etaMatch = RegExp(r'^(\d+) min$').firstMatch(etaText);
    final etaMin = etaMatch != null ? int.tryParse(etaMatch.group(1)!) : null;
    final etaLine = etaMin != null
        ? '{time} away'.trf({'time': formatMinutes(etaMin)})
        : etaText == 'No driver' ? 'No driver nearby'.tr : '(Tap to see breakdown)'.tr;
    return [
      Text('Confirm pickup'.tr, style: RideUi.title(context, size: 22)),
      const SizedBox(height: 4),
      Text('Double check your pickup point — press and hold the green pin, then drag to adjust.'.tr,
          style: RideUi.caption(context, size: 13)),
      const SizedBox(height: 14),
      RideTile(
        key: const ValueKey('confirm-route'),
        child: TripRouteSummary(
          pickup: _pickupController.text,
          drop: _dropController.text,
          fontSize: 14,
          maxLines: 2,
        ),
      ),
      if (_samePlace) ...[const SizedBox(height: 10), _samePlaceBanner()],
      if (_parkingAreas.isNotEmpty) ...[
        const SizedBox(height: 10),
        ParkingAreaNote(areas: _parkingAreas, lines: v['parkingLines']),
      ],
      const SizedBox(height: 12),
      // The ride and its fare. A tap shows the breakdown; Change goes back to
      // the list.
      RideTile(
        key: const ValueKey('confirm-vehicle'),
        onTap: _showFareBreakdown,
        padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
        child: Row(children: [
          VehicleThumb(
            networkUrl: net,
            asset: _assetOf(v),
            fallbackIcon: v['icon'] as IconData? ?? Icons.directions_car,
            size: 48,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: RideUi.body(context, size: 15.5, weight: FontWeight.w800)),
              const SizedBox(height: 2),
              Text(etaLine, maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 12)),
              if (_selectedTip != null)
                Text('(₹{n} tip added)'.trf({'n': _selectedTip}), maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11.5, color: Color(0xFF16A34A), fontWeight: FontWeight.w700)),
            ]),
          ),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('Total Fare'.tr, style: RideUi.caption(context, size: 11)),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Text('${v['price']}', style: RideUi.body(context, size: 18, weight: FontWeight.w900)),
              const SizedBox(width: 4),
              Icon(Icons.info_outline, size: 15, color: RideUi.muted(context)),
            ]),
            if (_priceUpdatedFor == name)
              Text('Price updated'.tr, style: RideUi.caption(context, size: 11))
            else
              InkWell(
                key: const ValueKey('confirm-change-vehicle'),
                onTap: _backToVehicles,
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text('Change'.tr,
                      style: RideUi.body(context, size: 12.5, weight: FontWeight.w800).copyWith(color: RideUi.accent(context))),
                ),
              ),
          ]),
        ]),
      ),
      const RideDivider(vertical: 16),
      Text('Add Tip'.tr, style: RideUi.body(context, size: 15, weight: FontWeight.w800)),
      const SizedBox(height: 2),
      Text('Support your driver by adding a tip'.tr, style: RideUi.caption(context, size: 12.5)),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: _tipAmounts.map((amount) {
          final isSelected = _selectedTip == amount;
          return ChoiceChip(
            label: Text('₹$amount'),
            selected: isSelected,
            showCheckmark: false,
            onSelected: (_) => setState(() => _selectedTip = isSelected ? null : amount),
            labelStyle: TextStyle(
              color: isSelected ? Colors.white : RideUi.ink(context),
              fontWeight: FontWeight.w700,
            ),
            selectedColor: RideUi.navy,
            backgroundColor: RideUi.tile(context),
            side: BorderSide.none,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          );
        }).toList(),
      ),
      const SizedBox(height: 16),
      RideTile(
        padding: const EdgeInsets.fromLTRB(14, 2, 6, 2),
        child: Row(children: [
          Icon(Icons.female_rounded, size: 20, color: RideUi.ink(context)),
          const SizedBox(width: 10),
          Expanded(child: Text('Prefer a female driver'.tr, style: RideUi.body(context, size: 13.5, weight: FontWeight.w700))),
          Switch(
            value: _preferFemaleDriver,
            activeThumbColor: const Color(0xFF0A3CC8),
            onChanged: (on) => setState(() => _preferFemaleDriver = on),
          ),
        ]),
      ),
      if (_preferFemaleDriver)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
          child: Text("We'll try to match you with one nearby — if none are free, your next-best driver is offered instead.".tr,
              style: RideUi.caption(context, size: 11)),
        ),
      // Admin-defined preferences (pet friendly, luggage ...); hidden when
      // none apply to taxi.
      if (_ridePrefs.isNotEmpty) ...[
        const RideDivider(vertical: 16),
        RidePreferenceChips(
          preferences: _ridePrefs,
          selected: _selectedPrefs,
          onChanged: (s) => setState(() => _selectedPrefs = s),
        ),
      ],
      const SizedBox(height: 8),
    ];
  }

  // Read-only payment summary for the vehicle list's bottom bar.
  Widget _paymentChip() {
    final label = _paymentMode == 'online' ? 'Online'.tr : (_paymentMode == 'wallet' ? 'Wallet'.tr : 'Cash'.tr);
    final icon = _paymentMode == 'online'
        ? Icons.credit_card
        : (_paymentMode == 'wallet' ? Icons.account_balance_wallet_outlined : Icons.payments_outlined);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 120),
      child: RidePillChip(
        icon: icon,
        label: _couponDiscount > 0 ? '$label · −₹$_couponDiscount' : label,
        showChevron: false,
      ),
    );
  }

  Widget _buildLocationSelectionScreen() {
    if (_showMapPicker) {
      return _buildMapPickerScreen();
    }

    // Field rows, top to bottom: pickup, any stops, drop. Each is drawn with
    // its slot of the dot–line–square connector on the left (Uber style).
    final fields = <Widget>[
      _buildLocationInput(Icons.radio_button_checked, _pickupController, const Color(0xFF4CAF50), 'Search pickup location'.tr,
          onChanged: _onPickupTyped,
          // "Current Location" is a label, not an address: select it so typing replaces it.
          onTap: () {
            final t = _pickupController.text;
            _pickupController.selection = TextSelection(baseOffset: 0, extentOffset: t.length);
          }),
      ..._stopControllers.asMap().entries.map((entry) => _buildStopInput(entry.value, entry.key)),
      _buildLocationInput(Icons.location_on, _dropController, const Color(0xFFFF5252), 'Where to?'.tr,
          onChanged: (q) => _searchPlaces(q, forMapPicker: false)),
    ];
    final last = fields.length - 1;
    Widget marker(int i) => i == 0
        ? const RouteDot()
        : i == last
            ? const RouteSquare()
            : Container(
                width: 9, height: 9,
                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: RideUi.ink(context), width: 2)),
              );
    Widget line({required bool show}) => show
        ? Container(width: 2, color: RideUi.muted(context).withValues(alpha: 0.5))
        : const SizedBox(width: 2);

    return Scaffold(
      resizeToAvoidBottomInset: true,
      backgroundColor: RideUi.surface(context),
      appBar: AppBar(
        elevation: 0,
        backgroundColor: RideUi.surface(context),
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: Theme.of(context).colorScheme.onSurface),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text('Plan your ride'.tr, style: RideUi.title(context, size: 18)),
        centerTitle: true,
      ),
      body: Column(
        children: [
          // Inputs + stops scroll so the keyboard never overflows them
          Flexible(child: SingleChildScrollView(child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < fields.length; i++) ...[
                  if (i > 0)
                    // Gap between fields, with the connector running through it.
                    SizedBox(height: 8, child: Row(children: [
                      SizedBox(width: 22, child: Center(child: line(show: true))),
                    ])),
                  SizedBox(
                    height: 48,
                    child: Row(children: [
                      SizedBox(
                        width: 22,
                        child: Column(children: [
                          Expanded(child: line(show: i > 0)),
                          marker(i),
                          Expanded(child: line(show: i < last)),
                        ]),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: fields[i]),
                    ]),
                  ),
                ],
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () {
                      setState(() {
                        _stopControllers.add(TextEditingController());
                        _stopLatLng.add(null);
                      });
                    },
                    icon: Icon(Icons.add_rounded, color: RideUi.ink(context), size: 20),
                    label: Text('Add stop'.tr, style: RideUi.body(context, size: 13.5, weight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ))),
          const RideDivider(),
          // "Set location on map"
          InkWell(
            onTap: () {
              setState(() {
                _showMapPicker = true;
              });
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Container(
                    width: 40, height: 40,
                    decoration: BoxDecoration(color: RideUi.tile(context), shape: BoxShape.circle),
                    child: Icon(Icons.location_on_rounded, color: RideUi.ink(context), size: 20),
                  ),
                  const SizedBox(width: 14),
                  Expanded(child: Text('Set location on map'.tr, style: RideUi.body(context, size: 15, weight: FontWeight.w700))),
                  Icon(Icons.chevron_right_rounded, color: RideUi.muted(context)),
                ],
              ),
            ),
          ),
          const RideDivider(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              children: [
                if (_stopSearchFor != null) ...[
                  // Stop search: the same Google places as pickup / drop.
                  if (_stopSuggestions.isNotEmpty)
                    for (var i = 0; i < _stopSuggestions.length; i++) ...[
                      if (i > 0) const RideDivider(indent: 54),
                      _buildSuggestionTile(_stopSuggestions[i], forMapPicker: false, forStop: true),
                    ]
                  else if (_searchingStop || _stopSearchEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: Text(_searchingStop ? 'Searching…'.tr : (_stopProblem?.tr ?? 'No places found — try another name'.tr),
                            style: RideUi.caption(context, size: 13)),
                      ),
                    ),
                ] else if (_listForPickup) ...[
                  // Pickup search: GPS first, then Google's places.
                  _buildCurrentLocationTile(),
                  if (_pickupSuggestions.isNotEmpty)
                    for (var i = 0; i < _pickupSuggestions.length; i++) ...[
                      const RideDivider(indent: 54),
                      _buildSuggestionTile(_pickupSuggestions[i], forMapPicker: false, forPickup: true),
                    ]
                  else if (_searchingPickup || _pickupSearchEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: Text(_searchingPickup ? 'Searching…'.tr : (_pickupProblem?.tr ?? 'No places found — try another name'.tr),
                            style: RideUi.caption(context, size: 13)),
                      ),
                    ),
                ] else if (_dropSuggestions.isNotEmpty) ...[
                  for (var i = 0; i < _dropSuggestions.length; i++) ...[
                    if (i > 0) const RideDivider(indent: 54),
                    _buildSuggestionTile(_dropSuggestions[i], forMapPicker: false),
                  ],
                ] else if (_searchingDrop || _dropSearchEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Center(
                      child: Text(_searchingDrop ? 'Searching…'.tr : (_dropProblem?.tr ?? 'No places found — try another name'.tr),
                          style: RideUi.caption(context, size: 13)),
                    ),
                  ),
                ] else if (_dropController.text.trim().isNotEmpty) ...[
                  // A destination is chosen: nothing more to list.
                  const SizedBox.shrink(),
                ] else ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 32),
                    child: Column(children: [
                      Icon(Icons.search_rounded, size: 44, color: RideUi.muted(context).withValues(alpha: 0.5)),
                      const SizedBox(height: 10),
                      Text('Search for your destination'.tr,
                          style: RideUi.body(context, size: 14, weight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      Text('Type to see Google suggestions'.tr, style: RideUi.caption(context, size: 12)),
                    ]),
                  ),
                ],
              ],
            ),
          ),
          PrimaryCtaBar(
            label: 'Confirm Location'.tr,
            onPressed: () async {
              // A typed pickup must become a real place, or the ride would be
              // booked at the GPS point under someone else's address.
              if (_pickupEdited) {
                final typed = _pickupController.text.trim();
                var picked = false;
                if (_pickupSuggestions.isNotEmpty) {
                  picked = await _selectPickupSuggestion(_pickupSuggestions.first);
                } else if (typed.length >= 2) {
                  final results = await ApiService.placesAutocomplete(typed,
                      lat: _hasFix ? _myLocation.latitude : null, lng: _hasFix ? _myLocation.longitude : null,
                      sessionToken: _places.token);
                  if (results.isNotEmpty) picked = await _selectPickupSuggestion(results.first);
                }
                if (!mounted) return;
                if (!picked) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text("Couldn't find that pickup. Pick it from the suggestions.".tr)),
                  );
                  return;
                }
              }
              // No GPS fix and no pickup picked: there is nowhere to price
              // from (the map's starting point is not the rider's).
              if (!_pickupKnown) {
                _askForPickup();
                return;
              }
              final dropText = _dropController.text.trim();
              if (dropText.isEmpty || dropText == 'Select Destination') {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Please enter your destination'.tr)),
                );
                return;
              }
              // If drop coords are stale (still equal to pickup), resolve them now.
              final coordsLookValid = _selectedMapLocation.latitude != _myLocation.latitude ||
                  _selectedMapLocation.longitude != _myLocation.longitude;
              if (!coordsLookValid) {
                // If there's a queued autocomplete suggestion, take the top one
                if (_dropSuggestions.isNotEmpty) {
                  await _selectSuggestion(_dropSuggestions.first, forMapPicker: false);
                } else {
                  // Otherwise try to autocomplete + take first hit
                  final results = await ApiService.placesAutocomplete(dropText,
                      lat: _hasFix ? _myLocation.latitude : null, lng: _hasFix ? _myLocation.longitude : null,
                      sessionToken: _places.token);
                  if (results.isNotEmpty) {
                    await _selectSuggestion(results.first, forMapPicker: false);
                  } else {
                    if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text("Couldn't find that place. Pick from the suggestions.".tr)),
                    );
                    return;
                  }
                }
              }
              if (!mounted) return;
              // Same spot as the pickup: no trip to price. The drop is taken
              // off so the rider picks another one.
              if (_samePlace) {
                _rejectSameDrop();
                return;
              }
              setState(() => _locationConfirmed = true);
              _loadRealFares();
            },
          ),
        ],
      ),
    );
  }

  Widget _buildMapPickerScreen() {
    return Scaffold(
      body: Stack(
        children: [
          GoogleMap(style: mapStyleFor(context), 
            initialCameraPosition: CameraPosition(target: _myLocation, zoom: 15),
            onMapCreated: (c) {
              _mapController = c;
              // Always center on user's real location when picker opens
              c.animateCamera(CameraUpdate.newLatLngZoom(_myLocation, 16));
              _selectedMapLocation = _myLocation;
            },
            myLocationEnabled: true,
            myLocationButtonEnabled: false,
            zoomControlsEnabled: false,
            mapToolbarEnabled: false,
            onCameraMove: (pos) {
              _selectedMapLocation = pos.target;
            },
            onCameraIdle: () async {
              setState(() {});
              // Reverse geocode the pin position → show real place name
              final addr = await ApiService.reverseGeocode(
                _selectedMapLocation.latitude, _selectedMapLocation.longitude);
              if (addr.isNotEmpty && mounted) {
                setState(() => _mapSearchController.text = addr);
              }
            },
          ),
          // Center pin
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.location_on,
                  color: Color(0xFFFF5252),
                  size: 50,
                  shadows: [
                    Shadow(
                      color: Colors.black26,
                      blurRadius: 4,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                Container(
                  margin: const EdgeInsets.only(top: 50),
                  width: 4,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.black26,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ),
          ),
          // Top bar
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Container(
              color: Theme.of(context).cardColor,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      GestureDetector(
                        onTap: () {
                          setState(() {
                            _showMapPicker = false;
                          });
                        },
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Theme.of(context).cardColor,
                            borderRadius: BorderRadius.circular(10),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withOpacity(0.1),
                                blurRadius: 4,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: const Icon(Icons.arrow_back, size: 20),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                              decoration: BoxDecoration(
                                color: Theme.of(context).cardColor,
                                borderRadius: BorderRadius.circular(12),
                                boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.1), blurRadius: 4, offset: const Offset(0, 2))],
                              ),
                              child: Row(children: [
                                Icon(Icons.search, color: RideUi.muted(context), size: 20),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextField(
                                    controller: _mapSearchController,
                                    onChanged: (q) => _searchPlaces(q, forMapPicker: true),
                                    decoration: InputDecoration(
                                      hintText: 'Search for a place'.tr,
                                      border: InputBorder.none,
                                      isDense: true,
                                    ),
                                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                                  ),
                                ),
                              ]),
                            ),
                            if (_mapPickerSuggestions.isNotEmpty)
                              Container(
                                margin: const EdgeInsets.only(top: 6),
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                decoration: BoxDecoration(
                                  color: Theme.of(context).cardColor,
                                  borderRadius: BorderRadius.circular(12),
                                  boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.1), blurRadius: 4, offset: const Offset(0, 2))],
                                ),
                                constraints: const BoxConstraints(maxHeight: 260),
                                child: ListView(
                                  shrinkWrap: true,
                                  children: _mapPickerSuggestions
                                      .map((s) => _buildSuggestionTile(s, forMapPicker: true))
                                      .toList(),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // Bottom confirm button
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.12),
                    blurRadius: 18,
                    offset: const Offset(0, -4),
                  ),
                ],
              ),
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // The pin's reverse-geocoded address (falls back to coordinates).
                    RideTile(
                      child: Row(
                        children: [
                          const RouteSquare(size: 12),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Selected Location'.tr, style: RideUi.caption(context, size: 12)),
                                const SizedBox(height: 2),
                                Text(
                                  _mapSearchController.text.trim().isNotEmpty
                                      ? _mapSearchController.text.trim()
                                      : 'Lat: ${_selectedMapLocation.latitude.toStringAsFixed(4)}, Lng: ${_selectedMapLocation.longitude.toStringAsFixed(4)}',
                                  maxLines: 2, overflow: TextOverflow.ellipsis,
                                  style: RideUi.body(context, size: 14.5, weight: FontWeight.w700),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: () async {
                          // The pin still on the pickup: move the map to the drop first.
                          if (_hasFix && isSamePlace(_myLocation, _selectedMapLocation)) {
                            _saySamePlace();
                            return;
                          }
                          // Always reverse-geocode the actual pin position — typed search text
                          // may be stale if the user dragged the map after typing.
                          final addr = await ApiService.reverseGeocode(
                            _selectedMapLocation.latitude, _selectedMapLocation.longitude);
                          if (!mounted) return;
                          setState(() {
                            _dropController.text = addr.isNotEmpty
                                ? addr
                                : (_mapSearchController.text.trim().isNotEmpty
                                    ? _mapSearchController.text.trim()
                                    : 'Selected location'.tr);
                            _dropPicked = true;
                            _showMapPicker = false;
                            _locationConfirmed = true;
                          });
                          _loadRealFares();
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF0A3CC8),
                          padding: const EdgeInsets.symmetric(vertical: 17),
                          elevation: 0,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        ),
                        child: Text(
                          'Confirm Location'.tr,
                          style: const TextStyle(fontSize: 16, color: Colors.white, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          // Current location button (fetches fresh GPS, not cached)
          Positioned(
            bottom: 200,
            right: 16,
            child: FloatingActionButton(
              mini: true,
              backgroundColor: Theme.of(context).cardColor,
              onPressed: () async {
                final pos = await LocationService.getCurrentLocation();
                if (pos == null) {
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Enable GPS / location permission to use this'.tr)),
                  );
                  return;
                }
                final ll = LatLng(pos.latitude, pos.longitude);
                if (!mounted) return;
                setState(() {
                  _myLocation = ll;
                  _hasFix = true;
                  _selectedMapLocation = ll;
                });
                _mapController?.animateCamera(CameraUpdate.newLatLngZoom(ll, 16));
              },
              child: const Icon(Icons.my_location, color: Color(0xFF0A3CC8)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStopInput(TextEditingController controller, int index) {
    return Container(
      padding: const EdgeInsets.only(left: 14, right: 4),
      decoration: BoxDecoration(
        color: RideUi.tile(context),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              onChanged: (q) {
                // Typed → the old coordinates no longer match the text.
                if (index < _stopLatLng.length) _stopLatLng[index] = null;
                _searchPlaces(q, forMapPicker: false, forStop: controller);
              },
              decoration: InputDecoration(
                hintText: 'Add stop {n} (address)'.trf({'n': index + 1}),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                hintStyle: RideUi.caption(context, size: 15),
              ),
              style: RideUi.body(context, size: 15, weight: FontWeight.w600),
            ),
          ),
          IconButton(
            tooltip: 'Remove stop'.tr,
            onPressed: () {
              setState(() {
                if (identical(_stopSearchFor, controller)) {
                  _searchDebounce?.cancel();
                  _searchSeq++;
                  _clearStopSearch();
                }
                controller.dispose();
                _stopControllers.removeAt(index);
                if (index < _stopLatLng.length) _stopLatLng.removeAt(index);
              });
            },
            icon: Icon(Icons.close_rounded, color: RideUi.muted(context), size: 20),
          ),
        ],
      ),
    );
  }

  Widget _buildCurrentLocationTile() {
    return InkWell(
      onTap: _useCurrentLocationForPickup,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(children: [
          Container(
            width: 40, height: 40,
            decoration: BoxDecoration(color: RideUi.tile(context), shape: BoxShape.circle),
            child: Icon(Icons.my_location_rounded, color: RideUi.ink(context), size: 19),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Use current location'.tr, style: RideUi.body(context, size: 15, weight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text('Pick up from where you are now'.tr, style: RideUi.caption(context, size: 12.5)),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _buildSuggestionTile(Map<String, dynamic> s,
      {required bool forMapPicker, bool forPickup = false, bool forStop = false}) {
    final main = s['mainText'] as String? ?? s['description'] as String? ?? '';
    final sub = s['secondaryText'] as String? ?? '';
    return InkWell(
      onTap: () => forStop
          ? _selectStopSuggestion(s)
          : forPickup
              ? _selectPickupSuggestion(s)
              : forMapPicker
                  ? _selectSuggestion(s, forMapPicker: true)
                  : _pickDropSuggestion(s),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Container(
              width: 40, height: 40,
              decoration: BoxDecoration(color: RideUi.tile(context), shape: BoxShape.circle),
              child: Icon(Icons.location_on_rounded, color: RideUi.ink(context), size: 19),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(main, style: RideUi.body(context, size: 15, weight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
                if (sub.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(sub, style: RideUi.caption(context, size: 12.5), maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
              ]),
            ),
          ],
        ),
      ),
    );
  }

  // Grey, borderless field (Uber style). The marker that used to sit inside it
  // is now drawn by the dot–line–square connector beside the field.
  Widget _buildLocationInput(IconData icon, TextEditingController controller, Color iconColor, String hint,
      {ValueChanged<String>? onChanged, VoidCallback? onTap}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        color: RideUi.tile(context),
        borderRadius: BorderRadius.circular(10),
      ),
      child: TextField(
        controller: controller,
        onChanged: onChanged,
        onTap: onTap,
        decoration: InputDecoration(
          hintText: hint,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          filled: false,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 12),
          hintStyle: RideUi.caption(context, size: 15),
        ),
        style: RideUi.body(context, size: 15, weight: FontWeight.w600),
      ),
    );
  }

  // Pickup → Drop + distance/time, shown above the vehicle list.
  Widget _buildTripSummaryCard() {
    final pickup = _pickupController.text.trim().isEmpty ? 'Current Location'.tr : _pickupController.text;
    final drop = _dropController.text.trim().isEmpty ? 'Drop'.tr : _dropController.text;
    final dist = '{km} km'.trf({'km': _rideDistance > 0 ? _rideDistance.toStringAsFixed(1) : '—'});
    final eta = _displayTripMin > 0 ? formatMinutes(_displayTripMin) : '— min';

    return RideTile(
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TripRouteSummary(pickup: pickup, drop: drop, fontSize: 13.5),
          const SizedBox(height: 8),
          Row(children: [
            Icon(Icons.route_rounded, size: 15, color: RideUi.muted(context)),
            const SizedBox(width: 4),
            // One flexible label so a narrow phone ellipsizes instead of overflowing.
            Expanded(
              child: Text('$dist · $eta', maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: RideUi.body(context, size: 12.5, weight: FontWeight.w700)),
            ),
            TextButton(
              onPressed: () => setState(() => _locationConfirmed = false),
              style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10), minimumSize: const Size(0, 30)),
              child: Text('Change'.tr, style: RideUi.body(context, size: 13, weight: FontWeight.w800).copyWith(color: RideUi.accent(context))),
            ),
          ]),
        ],
      ),
    );
  }

  // One "Choose a ride" row. Prices, ETAs and seats are the fare estimate's;
  // the drop-off time is just now + driver ETA + trip time from that estimate.
  Widget _buildVehicleCard(Map<String, dynamic> v) {
    final isSelected = _selectedVehicle == v['name'];
    final etaText = (v['eta'] ?? '').toString();
    final etaMatch = RegExp(r'^(\d+) min$').firstMatch(etaText);
    final etaMin = etaMatch != null ? int.tryParse(etaMatch.group(1)!) : null;
    final noDriver = etaText == 'No driver';
    String subtitle;
    if (etaMin != null) {
      final hasTrip = _dropController.text.trim().isNotEmpty && _displayTripMin > 0;
      subtitle = hasTrip
          ? '{time} away · Drop {clock}'.trf({
              'time': formatMinutes(etaMin),
              'clock': RideUi.clock(DateTime.now().add(Duration(minutes: etaMin + _displayTripMin))),
            })
          : '{time} away'.trf({'time': formatMinutes(etaMin)});
    } else {
      subtitle = noDriver ? 'No driver nearby'.tr : '';
    }
    // The admin's toll per km and airport / station parking are inside the
    // price: say so.
    final extras = includedExtrasNote(v['toll'] is num ? v['toll'] as num : 0, v['parking'] is num ? v['parking'] as num : 0);
    if (extras != null) {
      subtitle = subtitle.isEmpty ? extras : '$subtitle · $extras';
    }
    final net = (v['image'] == '__net__') ? (v['networkImage'] as String?) : null;
    return VehicleOptionRow(
      selected: isSelected,
      unavailable: noDriver,
      leading: VehicleThumb(
        networkUrl: net,
        asset: _assetOf(v),
        fallbackIcon: v['icon'] as IconData,
      ),
      // Shown in the app's language where there is a translation (Bike →
      // बाइक, Affordable → किफ़ायती); the admin's own names as they are.
      name: (v['name'] as String).tr,
      seats: (v['capacity'] ?? '').toString(),
      subtitle: subtitle,
      tagline: (v['type'] as String?)?.tr,
      price: v['price'] as String?,
      priceCaption: _priceUpdatedFor == v['name'] ? 'Price updated'.tr : null,
      surgeMultiplier: v['surgeMultiplier'] as num?,
      surgeReason: v['surgeReason'] as String?,
      onTap: () {
        setState(() => _selectedVehicle = v['name']);
        // Only the chosen type's vehicles on the map, now, not at the next poll.
        _showOnlySelectedType();
      },
    );
  }

}

/// True when a refresh changed a real fare ("₹120" -> "₹135"); a placeholder
/// ("—") on either side is not a change worth flagging.
@visibleForTesting
bool fareChanged(String? before, String? after) {
  bool real(String? p) => p != null && RegExp(r'\d').hasMatch(p);
  return real(before) && real(after) && before != after;
}

/// How often the booking map asks for the vehicles around the pickup.
const Duration kNearbyPoll = Duration(seconds: 5);

/// Pickup and drop closer than this are "the same place": nothing to book.
const double kSamePlaceMeters = 100;

/// What the rider is told when pickup and drop are the same place.
const String kSamePlaceMessage = "Pickup and drop can't be the same place";

/// True when [a] and [b] are within [kSamePlaceMeters] of each other.
bool isSamePlace(LatLng a, LatLng b) =>
    haversineMeters(a.latitude, a.longitude, b.latitude, b.longitude) < kSamePlaceMeters;

/// The Outstation screen for a taxi trip whose drop is outside the city: the
/// trip's pickup ([pickup], named by [pickupText] unless that is only a
/// placeholder — Outstation then looks it up) and its drop when the rider
/// picked one ([drop], named by [dropText]).
OutstationScreen outstationForTrip({
  required String pickupText,
  LatLng? pickup,
  required String dropText,
  LatLng? drop,
}) {
  final from = TaxiBookingScreen.serverLabel(pickupText.trim());
  final to = TaxiBookingScreen.serverLabel(dropText.trim());
  final hasTo = drop != null && to.isNotEmpty;
  return OutstationScreen(
    initialPickupAddress: pickup == null || TaxiBookingScreen.isPlaceholderPickup(pickupText) ? null : from,
    initialPickupLat: pickup?.latitude,
    initialPickupLng: pickup?.longitude,
    initialTo: hasTo ? to : null,
    initialToLat: hasTo ? drop.latitude : null,
    initialToLng: hasTo ? drop.longitude : null,
  );
}
