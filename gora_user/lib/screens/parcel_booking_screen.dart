import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../config/app_config.dart';
import '../providers/user_provider.dart';
import '../services/api_service.dart';
import '../services/location_service.dart';
import '../utils/vehicle_art.dart';
import '../utils/app_contact.dart' show rupees;
import '../utils/duration_format.dart';
import '../utils/map_markers.dart';
import '../utils/polyline_utils.dart';
import '../utils/map_start.dart';
import '../utils/map_styles.dart';
import '../utils/net_errors.dart';
import '../utils/parcel_sizes.dart';
import '../utils/phone.dart';
import '../utils/ride_booking.dart';
import '../utils/service_fleet.dart';
import '../widgets/payment_coupon_bar.dart';
import '../widgets/ride_ui/ride_ui.dart';
import '../l10n/l10n.dart';
import '../utils/receipt.dart';
import '../utils/parking_areas.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Parcel, Rapido style: one page, four steps, one button.
//
//   1  Pickup & drop      the location fields, search and the map pin
//   2  Package size       the admin's sizes (app-config parcel.sizes)
//   3  Parcel photo       optional
//   4  Vehicle & fare     the /fare/estimate prices for that size
//   ──────────────
//   Cash ▾ | Coupon ▾
//   ₹84   [ Book Bike ]
//
// Once both points are chosen the page turns into the route view: the map
// with the route on top, and a sheet with the parcel header, the route
// ("Change" goes back to the fields), what the service gives, the size,
// photo and vehicle, the bill of the chosen vehicle and its fleet. Same
// estimate, same booking — only the layout differs.
//
// There is no receiver: the rider gets the drop OTP on the live ride screen
// and shares it with whoever takes the parcel. No item type, fragile switch,
// COD, item value, schedule or extra stops either. The booking carries the
// size's key and weight limit, the photos when there are any, and the rider's
// own name and phone as the sender.
// ─────────────────────────────────────────────────────────────────────────────

/// The most parcel photos a booking carries.
const kMaxParcelPhotos = 3;

class ParcelBookingScreen extends StatefulWidget {
  /// The pickup the rider pinned on the home map (address may be empty: it is
  /// then looked up). Given, it is the pickup — GPS does not replace it.
  final String? initialPickupAddress;
  final double? initialPickupLat, initialPickupLng;

  /// Replaces the camera. Only tests set it: the camera cannot run there.
  @visibleForTesting
  final Future<XFile?> Function()? pickPhoto;

  const ParcelBookingScreen({super.key, this.initialPickupAddress, this.initialPickupLat, this.initialPickupLng, this.pickPhoto});
  @override
  State<ParcelBookingScreen> createState() => _ParcelBookingScreenState();
}

class _ParcelBookingScreenState extends State<ParcelBookingScreen>
    with TickerProviderStateMixin, ServiceFleetMixin, WidgetsBindingObserver {
  // The pickup map shows parcel vehicles only.
  @override
  String get fleetService => 'delivery';
  @override
  LatLng? serviceFleetCenter() => _showMap ? _center : null;

  final _pickupCtrl = TextEditingController(), _dropCtrl = TextEditingController();
  double? _pLat, _pLng, _dLat, _dLng;

  // ── Size ──
  /// The admin's sizes: the config already fetched this session at once,
  /// then the server's current list (see [_loadSizes]).
  List<ParcelSize> _sizes = parcelSizesFrom(ApiService.cachedAppConfig);
  late ParcelSize _size = _sizes.first;
  /// The rider tapped a size (else the first of the list is the choice).
  bool _sizeTapped = false;

  // ── Photos (optional) ──
  final List<String> _photoUrls = [];   // relative urls of uploaded parcel photos
  bool _uploading = false;
  final _imgPicker = ImagePicker();

  // ── Payment ──
  String _paymentMode = 'cash';
  String _couponCode = '';
  int _couponDiscount = 0;

  // ── Prices ──
  String? _selectedVehicle;
  List<Map<String, dynamic>> _vehicles = [];
  // The airport / station parking areas the pickup or drop is in (the note
  // above the vehicles).
  List<ParkingArea> _parkingAreas = const [];
  /// The size the last estimate was ASKED for, and the one [_vehicles] were
  /// PRICED for. The quote is signed over the weight, so the parcel is only
  /// booked when the priced size is the chosen one.
  ParcelSize? _askedSize, _quotedSize;
  bool _loading = false;
  String? _error;
  bool _errorOffline = false;
  int _faresSeq = 0;
  /// When the prices on show were asked for (see [kQuoteMaxAge]).
  DateTime? _faresAskedAt;

  // ── Search: one Places session per search, _searchSeq drops stale answers ──
  final PlacesSession _places = PlacesSession();
  int _searchSeq = 0;
  bool _searching = false, _searchingPickup = true;
  String? _searchProblem;
  String _searched = '';
  List<Map<String, dynamic>> _pickSug = [], _dropSug = [];
  Timer? _debounce;

  // ── Map pin ──
  bool _showMap = false, _pickingPickup = true;
  LatLng _center = MapStart.point;
  GoogleMapController? _mapCtrl;
  String _mapAddr = '';

  // ── Route view (both points chosen) ──
  /// The rider went back to the fields ("Change", back) with both points set.
  bool _editingRoute = false;
  List<LatLng> _routePoints = const [];
  String _routeKey = '';
  GoogleMapController? _routeMap;
  /// The route view's size and top inset (status bar), for the camera fit.
  Size _routeBox = Size.zero;
  double _routeTop = 0;
  /// The estimate's trip distance (km) and time (min), for the route card.
  num? _tripKm, _tripMin;

  /// How much of the route view the sheet covers at rest.
  static const double _sheetRest = 0.6;

  // A parcel booked here is tracked on ActiveRideScreen (see bookAndTrack),
  // so this screen holds no live ride state.

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initLocation();
    _loadSizes();
    startServiceFleet();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel();
    disposeServiceFleet();
    _pickupCtrl.dispose();
    _dropCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshStalePrices();
  }

  /// Back in the app after a while: prices older than [kQuoteMaxAge] are asked
  /// for again (one estimate; the route is not fetched again). Not while
  /// something is open over the screen or a load is under way.
  void _refreshStalePrices() {
    if (!mounted || _loading || _showMap || _vehicles.isEmpty || !quoteIsStale(_faresAskedAt)) return;
    if (ModalRoute.of(context)?.isCurrent == false) return;
    _loadFares();
  }

  /// The admin's current sizes. A size the rider tapped stays chosen while it
  /// is still offered; otherwise the first is the choice. Prices asked for
  /// another weight are asked again.
  Future<void> _loadSizes() async {
    Map<String, dynamic> cfg;
    try {
      cfg = await ApiService.getAppConfig(force: true);
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final sizes = parcelSizesFrom(cfg);
    if (listEquals(sizes, _sizes)) return;
    final kept = _sizeTapped ? sizes.where((s) => s.key == _size.key).firstOrNull : null;
    setState(() { _sizes = sizes; _size = kept ?? sizes.first; });
    if (_askedSize != null && _askedSize != _size) _loadFares();
  }

  Future<void> _initLocation() async {
    final pinLat = widget.initialPickupLat, pinLng = widget.initialPickupLng;
    if (pinLat != null && pinLng != null) {
      _pLat = pinLat; _pLng = pinLng;
      _center = LatLng(pinLat, pinLng);
      _pickupCtrl.text = (widget.initialPickupAddress ?? '').trim();
      // Off initState: the fare load below sets state.
      await Future<void>.value();
      if (!mounted) return;
      if (_pickupCtrl.text.isEmpty) {
        final addr = await ApiService.reverseGeocode(pinLat, pinLng);
        if (!mounted) return;
        if (_pLat == pinLat && _pLng == pinLng && _pickupCtrl.text.isEmpty) {
          // Shown in the rider's language; sent in English (below, the booking).
          setState(() => _pickupCtrl.text = addr.isNotEmpty ? addr : 'Pinned location'.tr);
        }
      }
      _loadFares();
      return;
    }
    final pos = await LocationService.getCurrentLocation();
    if (pos == null || !mounted) return;
    _pLat = pos.latitude; _pLng = pos.longitude;
    _center = LatLng(pos.latitude, pos.longitude);
    final addr = await ApiService.reverseGeocode(pos.latitude, pos.longitude);
    if (mounted && addr.isNotEmpty) setState(() => _pickupCtrl.text = addr);
    _loadFares();
  }

  void _search(String q, {required bool pickup}) {
    _debounce?.cancel();
    final seq = ++_searchSeq;
    if (q.trim().length < 2) {
      setState(() { if (pickup) { _pickSug = []; } else { _dropSug = []; } _searching = false; _searchProblem = null; _searched = ''; });
      return;
    }
    setState(() {
      _searching = true; _searchingPickup = pickup; _searchProblem = null;
      if (pickup) { _dropSug = []; } else { _pickSug = []; }
    });
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      // Biased towards the pickup (the GPS fix until one is chosen).
      final r = await ApiService.placesSearch(q, lat: _pLat, lng: _pLng, sessionToken: _places.token);
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        if (pickup) { _pickSug = r.predictions; } else { _dropSug = r.predictions; }
        _searching = false; _searchProblem = r.problem; _searched = q.trim();
      });
    });
  }

  /// Under the fields while the active list is empty: searching / problem / none found.
  Widget _searchStatus() {
    if ((_searchingPickup ? _pickSug : _dropSug).isNotEmpty) return const SizedBox.shrink();
    if (_searching) return const SearchStatusLine(searching: true);
    if (_searchProblem != null) return SearchStatusLine(message: _searchProblem);
    final text = (_searchingPickup ? _pickupCtrl : _dropCtrl).text.trim();
    if (_searched.isNotEmpty && text.length >= 2) return SearchStatusLine(message: 'No places found for "{q}"'.trf({'q': _searched}));
    return const SizedBox.shrink();
  }

  Future<void> _pick(Map<String, dynamic> s, {required bool pickup}) async {
    final d = await ApiService.placeDetails(s['placeId'] as String? ?? '', sessionToken: _places.token);
    _places.renew(); // the pick ends this search session
    if (d == null || !mounted) return;
    // placeDetails returns numeric lat/lng or null, never an error map.
    final lat = ApiService.toDoubleOrNull(d['lat']), lng = ApiService.toDoubleOrNull(d['lng']);
    if (lat == null || lng == null) return;
    setState(() {
      if (pickup) { _pLat = lat; _pLng = lng; _pickupCtrl.text = '${d['address'] ?? ''}'; _pickSug = []; }
      else { _dLat = lat; _dLng = lng; _dropCtrl.text = '${d['address'] ?? ''}'; _dropSug = []; }
      _searched = ''; _searchProblem = null;
      // A place chosen: with both points set, the route view comes back.
      _editingRoute = false;
    });
    // The route view has nothing to type: the keyboard goes.
    if (_routeView) FocusManager.instance.primaryFocus?.unfocus();
    _loadFares();
  }

  /// What /fare/estimate is asked for [size]: the same drop and weight the
  /// parcel is booked with, so the signed quote matches the booking.
  Map<String, dynamic> _estimateBody(ParcelSize size) => {
        'pickupLat': _pLat, 'pickupLng': _pLng,
        'dropLat': _dLat ?? _pLat, 'dropLng': _dLng ?? _pLng,
        'service': 'delivery', 'weightKg': size.maxKg,
        'totalHours': 0, 'tripType': 'one_way',
      };

  Future<void> _loadFares() async {
    // Reached after awaits (location, geocode, place details): the rider may
    // already have left the screen, and setState on it then throws.
    if (_pLat == null || !mounted) return;
    _loadRoute();
    final seq = ++_faresSeq;
    final size = _size;
    _askedSize = size;
    setState(() { _loading = true; _error = null; _errorOffline = false; });
    // Timed from the ask: the server's 20 minutes start when it signs them.
    final askedAt = quoteNow();
    try {
      final res = await ApiService.fareEstimate(_estimateBody(size));
      // A newer pickup / drop / size owns the list now.
      if (!mounted || seq != _faresSeq) return;
      if (res['available'] != true || res['vehicles'] is! List) {
        // An error answer (offline page, 5xx) is not "not available here".
        final failed = res['error'] != null && res['available'] == null;
        // A weight the server refuses (INVALID_WEIGHT / WEIGHT_TOO_HIGH) is
        // said as such, not as a server fault.
        final weight = const {'INVALID_WEIGHT', 'WEIGHT_TOO_HIGH'}.contains(res['code']);
        final f = classifyResponse(res);
        setState(() {
          _loading = false;
          _errorOffline = failed && !weight && f == LoadFailure.offline;
          _error = weight
              ? (res['error'] ?? 'This parcel is too heavy to send.'.tr).toString()
              : failed ? loadFailureMessage(f, what: 'delivery prices') : (res['message'] ?? 'Delivery not available here'.tr).toString();
        });
        return;
      }
      setState(() {
        // The surge reason ("Rain") is the estimate's, shown with each surged vehicle's chip.
        final reason = surgeReasonOf(res);
        // Each quote keeps when it was asked for: older than kQuoteMaxAge, it
        // is asked again before the parcel is booked with it.
        _vehicles = (res['vehicles'] as List).whereType<Map>()
            .map((v) => {...Map<String, dynamic>.from(v), 'surgeReason': reason, 'quotedAt': askedAt}).toList();
        _faresAskedAt = askedAt;
        _quotedSize = size;
        _parkingAreas = ParkingArea.fromEstimate(res);
        _tripKm = res['distance'] is num ? res['distance'] as num : null;
        _tripMin = res['duration'] is num ? res['duration'] as num : null;
        // Rapido style: a vehicle is always chosen — the rider's, while it is
        // still offered, else the first — so the price is on show at once.
        // A vehicle too small for this size (Admin → Vehicle types → Parcel
        // max kg) is shown greyed out and never chosen.
        final fits = _vehicles.where((v) => parcelVehicleFits(v, size.maxKg)).toList();
        if (!fits.any((v) => v['name'] == _selectedVehicle)) {
          _selectedVehicle = fits.isEmpty ? null : fits.first['name']?.toString();
        }
        _loading = false;
        _error = _vehicles.isEmpty
            ? 'No delivery pricing configured for this zone'.tr
            : fits.isEmpty ? 'No vehicle here carries {kg} kg. Pick a smaller size.'.trf({'kg': size.maxKg}) : null;
      });
      // The station / airport border is part of the view now.
      _fitRoute();
    } catch (e) {
      if (!mounted || seq != _faresSeq) return;
      final f = classifyFailure(e);
      setState(() { _loading = false; _errorOffline = f == LoadFailure.offline; _error = loadFailureMessage(f, what: 'delivery prices'); });
    }
  }

  void _chooseSize(ParcelSize s) {
    _sizeTapped = true;
    if (s == _size) return;
    setState(() => _size = s);
    // The price depends on the weight: ask again for this size.
    _loadFares();
  }

  Map<String, dynamic>? get _vehicle => _vehicles.where((v) => v['name'] == _selectedVehicle).firstOrNull;

  /// Everything the booking needs, priced for the size on show.
  bool get _ready => _pLat != null && _dLat != null && !_loading && _error == null
      && _quotedSize != null && _quotedSize == _size && _vehicle?['fare'] is num
      && parcelVehicleFits(_vehicle!, _size.maxKg);

  /// Books once, from the button, then tracks the parcel on the live ride
  /// screen. The server validates the coupon and keeps its discount on the
  /// ride. Everything is read now: "Try again" on the ride screen books the
  /// same parcel after this screen is gone.
  Future<void> _book() async {
    final size = _quotedSize!;
    final vehicleName = _selectedVehicle!;
    final quoted = Map<String, dynamic>.from(_vehicle!);
    final estimate = _estimateBody(size);
    final user = Provider.of<UserProvider>(context, listen: false);
    final senderName = user.name.trim();
    final senderPhone = indianMobile(user.phone) ?? user.phone.trim();
    final body = <String, dynamic>{
      // An unnamed home pin: the English placeholder, never its translation.
      'pickupAddress': _pickupCtrl.text == 'Pinned location'.tr ? 'Pinned location' : _pickupCtrl.text,
      'dropAddress': _dropCtrl.text,
      'pickupLat': estimate['pickupLat'], 'pickupLng': estimate['pickupLng'],
      'dropLat': estimate['dropLat'], 'dropLng': estimate['dropLng'],
      'service': 'delivery', 'vehicleType': vehicleName,
      // The rider is the sender; the driver calls them at both ends.
      if (senderName.isNotEmpty) 'senderName': senderName,
      if (senderPhone.isNotEmpty) 'senderPhone': senderPhone,
      // The size and the weight the quote was signed over.
      'packageSize': size.key, 'weightKg': size.maxKg,
      if (_photoUrls.isNotEmpty) 'parcelPhotos': List<String>.of(_photoUrls),
      'paymentMode': _paymentMode,
      if (_couponCode.isNotEmpty) 'couponCode': _couponCode,
    };
    // The fare on the button when the rider tapped it: the parcel is never
    // booked at another without asking ("₹X → ₹Y").
    var shown = quoted['fare'] as num?;

    // Asks for this parcel's price again; the new quote is the one booked
    // from now on (and shown on this screen while it is open). False: none.
    Future<bool> requote() async {
      final askedAt = quoteNow();
      final q = await freshQuoteFor(estimate, vehicleName);
      final fare = q?['fare'];
      if (q == null || fare is! num || fare <= 0) return false;
      quoted..addAll(q)..['quotedAt'] = askedAt;
      _showFreshQuote(size, vehicleName, q, askedAt);
      return true;
    }

    // The new quote's fare is not the one shown: put to the rider (and it is
    // the one shown from now on).
    Map<String, dynamic>? fareChange() {
      final fare = quoted['fare'] as num;
      final from = shown;
      shown = fare;
      return from != null && from > 0 && from != fare ? fareChangedAnswer(from: from, to: fare) : null;
    }

    Future<Map<String, dynamic>> send(String clientRequestId) => ApiService.bookRide({
          ...body,
          'clientRequestId': clientRequestId,
          // The quoted fare in full; the server applies the coupon.
          'fare': (quoted['fare'] as num?) ?? 0,
          'quoteToken': quoted['quoteToken'],
        });

    await bookAndTrack(context, book: (clientRequestId, freshQuote) async {
      // A "Try again" (its quote may have expired) or a quote older than
      // kQuoteMaxAge (the server refuses it at 20 minutes) is asked again first.
      final stale = quoteIsStale(quoted['quotedAt'] as DateTime?);
      if (freshQuote || stale) {
        if (await requote()) {
          final change = fareChange();
          if (change != null) return change;
        } else if (stale) {
          return {'error': 'Could not get the latest fare. Check your connection and try again.'.tr};
        }
      }
      final res = await send(clientRequestId);
      // Refused because its quote expired: priced again and booked at once at
      // the same price, else "₹X → ₹Y" first — never a dead "Please refresh".
      if (!isQuoteExpiredAnswer(res)) return res;
      if (!await requote()) {
        return {...res, 'error': 'Could not get the latest fare. Check your connection and try again.'.tr};
      }
      return fareChange() ?? await send(clientRequestId);
    });
  }

  /// A quote asked again while booking: the list shows it, while this screen
  /// is open on the same size.
  void _showFreshQuote(ParcelSize size, String vehicleName, Map<String, dynamic> q, DateTime askedAt) {
    if (!mounted || _quotedSize != size) return;
    final i = _vehicles.indexWhere((v) => v['name'] == vehicleName);
    if (i < 0) return;
    setState(() => _vehicles[i] = {..._vehicles[i], ...q, 'quotedAt': askedAt});
  }

  Future<void> _addPhoto() async {
    XFile? x;
    try {
      x = widget.pickPhoto != null
          ? await widget.pickPhoto!()
          : await _imgPicker.pickImage(source: ImageSource.camera, imageQuality: 60);
    } catch (_) {
      x = null;
      if (mounted) _snack('Could not open the camera'.tr);
    }
    if (x == null || !mounted) return;
    setState(() => _uploading = true);
    final url = await ApiService.uploadImage(x);
    if (!mounted) return;
    setState(() { if (url != null) _photoUrls.add(url); _uploading = false; });
    if (url == null) _snack('Could not upload the photo — try again'.tr);
  }

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  // Opens on the point being edited, else the pickup.
  void _openMap({required bool pickup}) => setState(() {
    final lat = pickup ? _pLat : (_dLat ?? _pLat), lng = pickup ? _pLng : (_dLng ?? _pLng);
    if (lat != null && lng != null) _center = LatLng(lat, lng);
    _pickingPickup = pickup; _mapAddr = ''; _showMap = true;
  });

  @override
  Widget build(BuildContext context) {
    if (_showMap) return _buildMapPicker();
    final fare = _vehicle?['fare'];
    final routeView = _routeView;
    return PopScope(
      // In the route view, back returns to the fields first (as "Change").
      canPop: !routeView,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _routeView) _editRoute();
      },
      child: Scaffold(
        backgroundColor: RideUi.surface(context),
        // The route view has no field: a keyboard still closing must not
        // squeeze the map (its camera is worked out from its size).
        resizeToAvoidBottomInset: !routeView,
        body: Column(children: [
          if (routeView)
            Expanded(child: _routeViewBody())
          else ...[
            const ServiceBackBar(),
            Expanded(child: _form()),
          ],
          PrimaryCtaBar(
            top: PaymentCouponBar(
              baseFare: (fare as num?) ?? 0,
              // The discount shown is the server's preview (/promos/preview) for
              // this parcel; the booking applies the same rules.
              service: 'delivery',
              pickupLat: _pLat, pickupLng: _pLng,
              onChanged: (pm, cc, discount) => setState(() { _paymentMode = pm; _couponCode = cc; _couponDiscount = discount; }),
            ),
            leading: _dLat != null && fare is num ? _fareBlock(fare) : null,
            label: _ctaLabel(),
            // The big dark button of the parcel sheet (the brand orange on the
            // dark theme, where a black button would not show).
            color: Theme.of(context).brightness == Brightness.dark ? null : kParcelCtaColor,
            onPressed: _ready ? _book : null,
          ),
        ]),
      ),
    );
  }

  /// Both points chosen and the rider is not changing them.
  bool get _routeView => _pLat != null && _dLat != null && !_editingRoute;

  void _editRoute() => setState(() { _editingRoute = true; _routeMap = null; });

  /// The four steps, as typed before both points are chosen (and on "Change").
  Widget _form() => ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        ServiceTitle(title: 'Send a parcel'.tr, subtitle: 'Door-to-door delivery within the city'.tr),

        // ── 1 · Pickup & drop ──
        ParcelStepTitle(step: 1, title: 'Pickup & drop'.tr, top: 0),
        RouteInputBlock(rows: [
          RouteFieldRow(
            marker: RouteMarkerKind.pickup,
            trailing: MapPickAction(tooltip: 'Pick pickup on map'.tr, onTap: () => _openMap(pickup: true)),
            child: _locField('Pickup'.tr, _pickupCtrl, 'Where should we pick it up?'.tr, pickup: true),
          ),
          RouteFieldRow(
            marker: RouteMarkerKind.drop,
            trailing: MapPickAction(tooltip: 'Pick drop on map'.tr, onTap: () => _openMap(pickup: false)),
            child: _locField('Drop'.tr, _dropCtrl, 'Where should it go?'.tr, pickup: false),
          ),
        ]),
        ..._pickSug.map((s) => _sugTile(s, pickup: true)),
        ..._dropSug.map((s) => _sugTile(s, pickup: false)),
        _searchStatus(),
        // Back from "Change" without a new place: the route view again.
        if (_editingRoute && _pLat != null && _dLat != null)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              key: const ValueKey('parcel-route-done'),
              onPressed: () => setState(() => _editingRoute = false),
              style: TextButton.styleFrom(foregroundColor: RideUi.accent(context)),
              icon: const Icon(Icons.map_outlined, size: 18),
              label: Text('See route on map'.tr),
            ),
          ),

        // ── 2 · Package size ──
        ParcelStepTitle(step: 2, title: 'Package size'.tr),
        ParcelSizeGrid(sizes: _sizes, selected: _size, onChanged: _chooseSize),

        // ── 3 · Photo (optional) ──
        ParcelStepTitle(step: 3, title: 'Parcel photo'.tr, trailing: const _OptionalTag()),
        _photos(),

        // ── 4 · Vehicle & fare ──
        ParcelStepTitle(step: 4, title: 'Vehicle & fare'.tr),
        ..._vehicleBlock(),
        const SizedBox(height: 14),
        _restrictedItems(),
      ]);

  /// The prices for the size on show: the drop still missing, loading, the
  /// problem, or the parking note and one row per vehicle.
  List<Widget> _vehicleBlock() {
    if (_dLat == null) return [NoticeRow('Add a drop location to see vehicles and prices'.tr, icon: Icons.route_outlined)];
    if (_loading) return const [Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator()))];
    if (_error != null) {
      return [NoticeRow(_error!, tone: NoticeTone.warning,
          icon: _errorOffline ? Icons.wifi_off_rounded : Icons.info_outline, onRetry: _loadFares)];
    }
    return [
      if (_parkingAreas.isNotEmpty) ...[
        ParkingAreaNote(areas: _parkingAreas, lines: _selectedParkingLines),
        const SizedBox(height: 10),
      ],
      ..._vehicles.map(_vehicleCard),
    ];
  }

  Widget _restrictedItems() => Row(children: [
        Icon(Icons.block_rounded, size: 15, color: RideUi.muted(context)),
        const SizedBox(width: 6),
        Expanded(child: Text('No illegal, alcohol or restricted items'.tr, style: RideUi.caption(context, size: 12))),
      ]);

  // ── Route view ──

  /// The road route for the chosen points, once per pair of points.
  Future<void> _loadRoute() async {
    final pLat = _pLat, pLng = _pLng, dLat = _dLat, dLng = _dLng;
    if (pLat == null || pLng == null || dLat == null || dLng == null) return;
    final key = '$pLat,$pLng,$dLat,$dLng';
    if (key == _routeKey) return;
    _routeKey = key;
    if (_routePoints.isNotEmpty) setState(() => _routePoints = const []);
    try {
      final d = await ApiService.getDirections(originLat: pLat, originLng: pLng, destLat: dLat, destLng: dLng);
      if (!mounted || key != _routeKey) return;
      final enc = d['polyline'];
      if (enc is String && enc.isNotEmpty) setState(() => _routePoints = decodePolyline(enc));
    } catch (_) {
      // No route line: the two markers still show the trip.
    }
    _fitRoute();
  }

  /// What the route view's map frames: pickup, drop, the route and any
  /// airport / station border.
  List<LatLng> _routeFitPoints() => [
        if (_pLat != null && _pLng != null) LatLng(_pLat!, _pLng!),
        if (_dLat != null && _dLng != null) LatLng(_dLat!, _dLng!),
        ..._routePoints,
        for (final a in _parkingAreas) ...a.path,
      ];

  /// The camera the route view's map is built with: the trip in the band the
  /// sheet and the back button leave open. Worked out by hand because a map
  /// that is just being built has no size and no padding yet — its target is
  /// drawn in the middle of the whole map, so it is moved for the band.
  CameraPosition? _routeCamera() {
    final h = _routeBox.height, bandTop = _routeTop + 56, bandBottom = h * (1 - _sheetRest);
    return cameraToFit(_routeFitPoints(), Size(_routeBox.width, bandBottom - bandTop),
        margin: 36, viewCentre: Offset(0, (bandTop + bandBottom) / 2 - h / 2));
  }

  /// Fits the built map to the trip with its padding (the band above the
  /// sheet): once it has a size, and again when the route, a border or the
  /// map's size arrives. A map not laid out yet refuses: tried once more.
  Future<void> _fitRoute({int tries = 2}) async {
    final c = _routeMap, b = boundsFromPoints(_routeFitPoints());
    if (c == null || b == null || !mounted) return;
    final tiny = (b.northeast.latitude - b.southwest.latitude).abs() < 0.0005
        && (b.northeast.longitude - b.southwest.longitude).abs() < 0.0005;
    try {
      await c.animateCamera(tiny
          ? CameraUpdate.newLatLngZoom(LatLng((b.northeast.latitude + b.southwest.latitude) / 2,
              (b.northeast.longitude + b.southwest.longitude) / 2), 16)
          : CameraUpdate.newLatLngBounds(b, 48));
    } catch (_) {
      if (tries > 1 && mounted) {
        await Future<void>.delayed(const Duration(milliseconds: 400));
        return _fitRoute(tries: tries - 1);
      }
    }
  }

  Widget _routeViewBody() => LayoutBuilder(builder: (context, box) {
        final top = MediaQuery.paddingOf(context).top;
        if (box.biggest != _routeBox || top != _routeTop) {
          _routeBox = box.biggest;
          _routeTop = top;
          // A map already built is moved to fit its new size.
          if (_routeMap != null) WidgetsBinding.instance.addPostFrameCallback((_) => _fitRoute());
        }
        final pickup = LatLng(_pLat!, _pLng!), drop = LatLng(_dLat!, _dLng!);
        return Stack(children: [
          Positioned.fill(
            child: PlaceGlyphs(builder: (context, glyphs) => GoogleMap(
              key: const ValueKey('parcel-route-map'),
              style: mapStyleFor(context),
              // Built already framing the trip: no wait for the map's size.
              initialCameraPosition: _routeCamera() ?? CameraPosition(target: pickup, zoom: 13),
              onMapCreated: (c) {
                _routeMap = c;
                // Its padding is on once it has drawn: fit then.
                Future<void>.delayed(const Duration(milliseconds: 600), () { if (_routeMap == c) _fitRoute(); });
              },
              myLocationEnabled: false,
              myLocationButtonEnabled: false,
              zoomControlsEnabled: false,
              mapToolbarEnabled: false,
              // The fit lands above the sheet, under the back button.
              padding: EdgeInsets.only(top: top + 56, bottom: box.maxHeight * _sheetRest),
              markers: {
                Marker(markerId: const MarkerId('pickup'), position: pickup,
                    anchor: glyphs.pickupAnchor, icon: glyphs.pickup,
                    infoWindow: InfoWindow(title: 'Pickup'.tr, snippet: _pickupCtrl.text)),
                Marker(markerId: const MarkerId('drop'), position: drop,
                    anchor: glyphs.dropAnchor, icon: glyphs.drop,
                    infoWindow: InfoWindow(title: 'Drop'.tr, snippet: _dropCtrl.text)),
              },
              polylines: {
                if (_routePoints.isNotEmpty)
                  Polyline(polylineId: const PolylineId('parcel-route'), points: _routePoints,
                      color: kParkingAreaColor, width: 5),
              },
              polygons: parkingPolygons(_parkingAreas),
            )),
          ),
          Positioned(
            top: top + 10,
            left: 12,
            child: MapCircleButton(icon: Icons.arrow_back, tooltip: 'Back'.tr, onTap: _editRoute),
          ),
          DraggableScrollableSheet(
            initialChildSize: _sheetRest,
            minChildSize: 0.4,
            maxChildSize: 0.92,
            builder: (context, scroll) => RideSheetContainer(
              child: Column(children: [
                const Padding(padding: EdgeInsets.only(top: 10), child: SheetHandle(bottom: 6)),
                Expanded(
                  child: ListView(
                    key: const ValueKey('parcel-sheet'),
                    controller: scroll,
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                    children: _sheet(),
                  ),
                ),
              ]),
            ),
          ),
        ]);
      });

  /// The sheet under the route: header, route, perks, size, vehicle, the
  /// chosen vehicle's bill and fleet, then the optional photo.
  List<Widget> _sheet() {
    final v = _vehicle;
    final priced = !_loading && _error == null && v != null && v['fare'] is num && _quotedSize == _size;
    return [
      _parcelHeader(),
      const SizedBox(height: 14),
      _routeCard(),
      const SizedBox(height: 16),
      const ParcelPerks(),
      ServiceSection('Package size'.tr, top: 20),
      ParcelSizeGrid(sizes: _sizes, selected: _size, onChanged: _chooseSize),
      ServiceSection('Vehicle & fare'.tr),
      ..._vehicleBlock(),
      if (priced) ...[
        const SizedBox(height: 16),
        ParcelBillCard(vehicle: v, couponDiscount: _couponDiscount, couponCode: _couponCode),
        const SizedBox(height: 20),
        ParcelFleetCard(vehicle: v),
      ],
      ServiceSection('Parcel photo'.tr, trailing: const _OptionalTag()),
      _photos(),
      const SizedBox(height: 16),
      _restrictedItems(),
    ];
  }

  Widget _parcelHeader() => Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('Parcel'.tr, maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.title(context, size: 26)),
            const SizedBox(height: 2),
            Text('Door-to-door delivery within the city'.tr, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: RideUi.caption(context, size: 13)),
          ]),
        ),
        const SizedBox(width: 8),
        Image.asset('assets/images/services/parcel.png', key: const ValueKey('parcel-art'),
            width: 82, height: 64, fit: BoxFit.contain,
            errorBuilder: (_, _, _) => Icon(Icons.inventory_2_outlined, size: 40, color: RideUi.accent(context))),
      ]);

  /// Pickup → drop as chosen, the trip's distance and time, and "Change".
  Widget _routeCard() {
    Widget place(String text, String empty) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 13),
          child: Text(text.trim().isEmpty ? empty : text.trim(), maxLines: 1, overflow: TextOverflow.ellipsis,
              style: RideUi.body(context, size: 14, weight: FontWeight.w600)),
        );
    final km = _tripKm, min = _tripMin;
    final trip = km != null && km > 0
        ? '{km} km · {dur}'.trf({'km': km < 10 ? km.toStringAsFixed(1) : km.toStringAsFixed(0), 'dur': formatMinutes((min ?? 0).round())})
        : '';
    return RouteInputBlock(
      key: const ValueKey('parcel-route'),
      rows: [
        RouteFieldRow(marker: RouteMarkerKind.pickup, child: place(_pickupCtrl.text, 'Pickup'.tr)),
        RouteFieldRow(marker: RouteMarkerKind.drop, child: place(_dropCtrl.text, 'Drop'.tr)),
      ],
      footer: Padding(
        padding: const EdgeInsets.only(right: 4),
        child: Row(children: [
          Icon(Icons.route, size: 16, color: RideUi.ink(context)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(trip, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: RideUi.body(context, size: 13, weight: FontWeight.w700)),
          ),
          Flexible(
            child: TextButton.icon(
              key: const ValueKey('parcel-route-change'),
              onPressed: _editRoute,
              style: TextButton.styleFrom(
                foregroundColor: RideUi.accent(context),
                visualDensity: VisualDensity.compact,
                textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
              ),
              icon: const Icon(Icons.edit_location_alt_outlined, size: 18),
              label: Text('Change'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
        ]),
      ),
    );
  }

  /// The one button says what it will do, or what is still missing.
  String _ctaLabel() {
    if (_pLat == null) return 'Add pickup location'.tr;
    if (_dLat == null) return 'Add drop location'.tr;
    if (_loading || (_error == null && _quotedSize != _size)) return 'Getting prices…'.tr;
    if (_error != null || _vehicles.isEmpty) return 'Book parcel'.tr;
    if (_vehicle == null) return 'Choose a vehicle'.tr;
    return 'Book {vehicle}'.trf({'vehicle': _selectedVehicle});
  }

  /// The price, big, beside the button. With a coupon the server previewed,
  /// what the rider pays, the quoted fare struck through above it.
  Widget _fareBlock(num fare) {
    final pay = _couponDiscount > 0 ? math.max(0, fare - _couponDiscount) : fare;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 120),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(_couponDiscount > 0 ? rupees(fare) : 'Fare'.tr,
          maxLines: 1, overflow: TextOverflow.ellipsis,
          style: RideUi.caption(context, size: 12).copyWith(
            decoration: _couponDiscount > 0 ? TextDecoration.lineThrough : null)),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(rupees(pay), key: const ValueKey('parcel-fare'), style: RideUi.title(context, size: 26)),
        ),
      ]),
    );
  }

  /// Photos taken so far, each removable, and the add tile.
  Widget _photos() => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
    Wrap(spacing: 10, runSpacing: 10, children: [
      for (var i = 0; i < _photoUrls.length; i++) _photoThumb(i),
      if (_photoUrls.length < kMaxParcelPhotos)
        SizedBox(width: 76, height: 76, child: RideTile(
          key: const ValueKey('parcel-add-photo'),
          onTap: _uploading ? null : _addPhoto,
          padding: EdgeInsets.zero,
          child: Center(child: _uploading
            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
            : Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.add_a_photo_outlined, color: RideUi.ink(context), size: 22),
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text('Add photo'.tr, maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 11)),
                ),
              ])),
        )),
    ]),
    const SizedBox(height: 8),
    Text('A photo helps the driver find your parcel'.tr, style: RideUi.caption(context, size: 12)),
  ]);

  Widget _photoThumb(int i) => SizedBox(
    key: ValueKey('parcel-photo-$i'),
    width: 76, height: 76,
    child: Stack(children: [
      Positioned.fill(child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Image.network(AppConfig.imageUrl(_photoUrls[i]), fit: BoxFit.cover,
          errorBuilder: (_, _, _) => Container(color: RideUi.tile(context),
            child: Icon(Icons.image_outlined, color: RideUi.muted(context)))),
      )),
      Positioned(top: 4, right: 4, child: Tooltip(
        message: 'Remove photo'.tr,
        child: Material(
          color: Colors.black54,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => setState(() => _photoUrls.removeAt(i)),
            child: const Padding(padding: EdgeInsets.all(3), child: Icon(Icons.close, size: 15, color: Colors.white)),
          ),
        ),
      )),
    ]),
  );

  Widget _buildMapPicker() {
    return ServiceMapPicker(
      title: _pickingPickup ? 'Pick pickup'.tr : 'Pick drop'.tr,
      forPickup: _pickingPickup,
      address: _mapAddr,
      onBack: () => setState(() => _showMap = false),
      onLocate: () async {
        final pos = await LocationService.getCurrentLocation();
        if (pos == null) return;
        _mapCtrl?.animateCamera(CameraUpdate.newLatLngZoom(LatLng(pos.latitude, pos.longitude), 15));
      },
      map: ValueListenableBuilder<Set<Marker>>(
        // Only the map rebuilds as the vehicles glide.
        valueListenable: serviceFleetListenable,
        builder: (_, fleet, _) => GoogleMap(style: mapStyleFor(context), initialCameraPosition: CameraPosition(target: _center, zoom: MapStart.zoom(14)),
        markers: fleet,
        onMapCreated: (c) => _mapCtrl = c, onCameraMove: (p) => _center = p.target,
        onCameraIdle: () async {
          unawaited(refreshServiceFleet());
          // A failed lookup used to leave "Locating address…" up for good, with
          // Confirm disabled. The pin itself is still a valid place to send.
          final at = _center;
          var a = '';
          try { a = await ApiService.reverseGeocode(at.latitude, at.longitude); } catch (_) {}
          if (a.isEmpty) a = 'Pinned location (${at.latitude.toStringAsFixed(5)}, ${at.longitude.toStringAsFixed(5)})';
          if (mounted) setState(() => _mapAddr = a);
        },
        myLocationEnabled: true, myLocationButtonEnabled: false, zoomControlsEnabled: false)),
      onConfirm: _mapAddr.isEmpty ? null : () {
        setState(() {
          if (_pickingPickup) { _pLat = _center.latitude; _pLng = _center.longitude; _pickupCtrl.text = _mapAddr; }
          else { _dLat = _center.latitude; _dLng = _center.longitude; _dropCtrl.text = _mapAddr; }
          _showMap = false;
          _editingRoute = false;
        });
        _loadFares();
      },
    );
  }

  // ── builders ──

  /// A location field inside the route block, with its small label above.
  Widget _locField(String label, TextEditingController ctrl, String hint, {required bool pickup}) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(label, style: RideUi.caption(context, size: 11.5).copyWith(fontWeight: FontWeight.w600)),
      TextField(controller: ctrl, onChanged: (q) => _search(q, pickup: pickup),
        decoration: RideUi.bareInput(context, hint, vertical: 8), style: RideUi.body(context, size: 14.5, weight: FontWeight.w600)),
    ]));

  Widget _sugTile(Map<String, dynamic> s, {required bool pickup}) => PlaceSuggestionTile(
    title: s['mainText']?.toString() ?? '',
    subtitle: s['secondaryText']?.toString(),
    onTap: () => _pick(s, pickup: pickup));

  // "Pickup in ~4 min", plus "incl. ₹9 toll" / "incl. ₹50 parking" when the
  // admin's toll per km or airport / station parking is inside the fare.
  String? _vehicleSubtitle(Map<String, dynamic> v) {
    final limit = parcelLimitLine(v, _size.maxKg);
    if (limit != null && !parcelVehicleFits(v, _size.maxKg)) return limit;
    final eta = v['etaMin'] != null ? 'Pickup in ~{n} min'.trf({'n': v['etaMin']}) : null;
    final tollText = includedExtrasNote(v['toll'] is num ? v['toll'] as num : 0, v['parking'] is num ? v['parking'] as num : 0);
    final parts = [?limit, ?eta, ?tollText];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// The chosen vehicle's parking lines (the note's ₹ figure).
  dynamic get _selectedParkingLines {
    for (final v in _vehicles) {
      if (v['name'] == _selectedVehicle) return v['parkingLines'];
    }
    return null;
  }

  Widget _vehicleCard(Map<String, dynamic> v) {
    final raw = (v['imageUrl'] as String?) ?? '';
    final img = raw.isEmpty ? '' : AppConfig.imageUrl(raw);
    final fits = parcelVehicleFits(v, _size.maxKg);
    final row = VehicleOptionRow(
      selected: fits && _selectedVehicle == v['name'],
      unavailable: !fits,
      onTap: fits ? () => setState(() => _selectedVehicle = v['name']?.toString()) : null,
      leading: VehicleThumb(networkUrl: img, asset: vehicleArtAsset(v['name']?.toString()), fallbackIcon: Icons.local_shipping),
      name: v['name']?.toString() ?? '',
      subtitle: _vehicleSubtitle(v),
      price: v['fare'] is num ? rupees(v['fare'] as num) : '₹${v['fare'] ?? 0}',
      surgeMultiplier: v['surgeMultiplier'] is num ? v['surgeMultiplier'] as num : null,
      surgeReason: v['surgeReason'] as String?,
    );
    return fits ? row : Opacity(opacity: 0.5, child: row);
  }
}

/// The heaviest parcel this vehicle takes (the estimate's `parcelMaxKg`,
/// Admin → Vehicle types; 0 / missing = no limit of its own).
num parcelMaxKgOf(Map v) => v['parcelMaxKg'] is num ? v['parcelMaxKg'] as num : 0;

/// Whether the vehicle takes a parcel of [kg]: the server's `overWeight`
/// flag, or the limit itself when an older server sent only that.
bool parcelVehicleFits(Map v, num kg) {
  if (v['overWeight'] == true) return false;
  final max = parcelMaxKgOf(v);
  return max <= 0 || kg <= max;
}

/// "Up to 20 kg", or "Up to 5 kg · too small for this parcel" when [kg] is
/// over it; null when the vehicle has no limit of its own.
String? parcelLimitLine(Map v, num kg) {
  final max = parcelMaxKgOf(v);
  if (max <= 0) return null;
  final up = 'Up to {n} kg'.trf({'n': kgText(max)});
  return parcelVehicleFits(v, kg) ? up : '$up · ${'too small for this parcel'.tr}';
}

/// A numbered step heading: a navy disc with the number, then the title.
class ParcelStepTitle extends StatelessWidget {
  final int step;
  final String title;
  final Widget? trailing;
  final double top;
  const ParcelStepTitle({super.key, required this.step, required this.title, this.trailing, this.top = 24});

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: top, bottom: 12),
    child: Row(children: [
      Container(
        width: 26, height: 26,
        alignment: Alignment.center,
        decoration: const BoxDecoration(color: RideUi.navy, shape: BoxShape.circle),
        child: Text('$step', style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800)),
      ),
      const SizedBox(width: 10),
      Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.title(context, size: 18))),
      if (trailing != null) ...[const SizedBox(width: 8), trailing!],
    ]),
  );
}

class _OptionalTag extends StatelessWidget {
  const _OptionalTag();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
    decoration: BoxDecoration(color: RideUi.tile(context), borderRadius: BorderRadius.circular(8)),
    child: Text('Optional'.tr, style: RideUi.caption(context, size: 11.5).copyWith(fontWeight: FontWeight.w700)),
  );
}

/// The admin's package sizes as cards, two to a row (one size: full width).
/// Each card: a box that grows with the size, the name, "Up to N kg" and
/// what fits. Exactly one is chosen.
class ParcelSizeGrid extends StatelessWidget {
  final List<ParcelSize> sizes;
  final ParcelSize selected;
  final ValueChanged<ParcelSize> onChanged;
  const ParcelSizeGrid({super.key, required this.sizes, required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    if (sizes.length == 1) return _card(context, sizes.first, 0);
    final rows = <Widget>[];
    for (var i = 0; i < sizes.length; i += 2) {
      if (i > 0) rows.add(const SizedBox(height: 10));
      rows.add(IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(child: _card(context, sizes[i], i)),
        const SizedBox(width: 10),
        Expanded(child: i + 1 < sizes.length ? _card(context, sizes[i + 1], i + 1) : const SizedBox.shrink()),
      ])));
    }
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }

  Widget _card(BuildContext context, ParcelSize s, int index) {
    final sel = s.key == selected.key;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final accent = RideUi.accent(context);
    return Semantics(
      selected: sel,
      button: true,
      child: Material(
        key: ValueKey('parcel-size-${s.key}'),
        color: sel ? RideUi.navy.withValues(alpha: dark ? 0.28 : 0.07) : RideUi.tile(context),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: sel ? accent : Colors.transparent, width: 1.6),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => onChanged(s),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 10, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(height: 32, child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Icon(Icons.inventory_2_outlined, size: 20.0 + 4 * math.min(index, 3),
                      color: sel ? accent : RideUi.ink(context)),
                )),
                const Spacer(),
                Icon(sel ? Icons.check_circle_rounded : Icons.circle_outlined, size: 20,
                    color: sel ? accent : RideUi.muted(context)),
              ]),
              const SizedBox(height: 6),
              Text(s.shownLabel, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: RideUi.body(context, size: 15, weight: FontWeight.w800)),
              Text(s.limitText, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: RideUi.body(context, size: 12.5, weight: FontWeight.w700).copyWith(color: accent)),
              if (s.note.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(s.shownNote, maxLines: 2, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 11.5)),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

/// The parcel button on the light theme: the near-black of the reference sheet.
const kParcelCtaColor = kBlackCta;

/// What the service gives, three across: the doorstep, live tracking on the
/// ride screen, and the drop OTP the rider shares with whoever takes it.
class ParcelPerks extends StatelessWidget {
  const ParcelPerks({super.key});

  @override
  Widget build(BuildContext context) => PerkRow(
        key: const ValueKey('parcel-perks'),
        perks: [
          PerkItem(Icons.door_front_door_outlined, 'Doorstep\nDelivery'.tr),
          PerkItem(Icons.my_location_rounded, 'Live\ntracking'.tr),
          PerkItem(Icons.pin_outlined, 'OTP\nhandover'.tr),
        ],
      );
}

/// The chosen vehicle's bill, from its estimate row: the delivery charge, the
/// toll and airport / station parking already inside the fare, the coupon the
/// server previewed, and the total the rider pays. Display only — the lines
/// are the fare split as the server quoted it, nothing is added.
class ParcelBillCard extends StatelessWidget {
  final Map<String, dynamic> vehicle;
  final int couponDiscount;
  final String couponCode;
  const ParcelBillCard({super.key, required this.vehicle, this.couponDiscount = 0, this.couponCode = ''});

  static num _n(dynamic v) => v is num ? v : 0;

  @override
  Widget build(BuildContext context) {
    final fare = _n(vehicle['fare']);
    final toll = _n(vehicle['toll']), parking = _n(vehicle['parking']);
    final delivery = math.max<num>(0, fare - toll - parking);
    final off = math.min<num>(math.max(0, couponDiscount), fare);
    final places = <String>[
      if (vehicle['parkingLines'] is List)
        for (final l in vehicle['parkingLines'] as List)
          if (l is Map && _n(l['fee']) > 0 && '${l['name'] ?? ''}'.trim().isNotEmpty) '${l['name']}'.trim(),
    ];
    Widget line(String label, String value, {Key? key}) => Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: Text(label, style: RideUi.caption(context, size: 13))),
            const SizedBox(width: 8),
            Text(value, key: key, style: RideUi.body(context, size: 13, weight: FontWeight.w600)),
          ]),
        );
    return Container(
      key: const ValueKey('parcel-bill'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: RideUi.surface(context),
        borderRadius: BorderRadius.circular(RideUi.radius),
        border: Border.all(color: RideUi.divider(context)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Expanded(child: Text('Total bill'.tr, style: RideUi.body(context, size: 15.5, weight: FontWeight.w800))),
          const SizedBox(width: 8),
          Text(rupees(fare - off), key: const ValueKey('parcel-bill-total'), style: RideUi.title(context, size: 18)),
        ]),
        const SizedBox(height: 4),
        line('Delivery charge'.tr, rupees(delivery), key: const ValueKey('parcel-bill-delivery')),
        if (toll > 0) line('Toll charges'.tr, rupees(toll), key: const ValueKey('parcel-bill-toll')),
        if (parking > 0)
          line(places.isEmpty ? 'Parking charges'.tr : 'Parking charges ({place})'.trf({'place': places.join(', ')}),
              rupees(parking), key: const ValueKey('parcel-bill-parking')),
        if (off > 0)
          line(couponCode.isEmpty ? 'Coupon'.tr : 'Coupon ({code})'.trf({'code': couponCode}), '−${rupees(off)}',
              key: const ValueKey('parcel-bill-coupon')),
        const SizedBox(height: 10),
        Container(height: 1, color: RideUi.divider(context)),
        const SizedBox(height: 8),
        // What the price is and what can still come on top (Ola's fare card
        // has a paragraph like it).
        const FareNote(parcel: true),
      ]),
    );
  }
}

/// "Our fleet": three of the chosen vehicle's kind (Gora's own picture; the
/// vehicle's own picture for a kind without one) and the admin's allowed
/// models ("Activa, Splendor or similar") or tagline, when set.
class ParcelFleetCard extends StatelessWidget {
  final Map<String, dynamic> vehicle;
  const ParcelFleetCard({super.key, required this.vehicle});

  @override
  Widget build(BuildContext context) {
    final raw = (vehicle['imageUrl'] as String?) ?? '';
    return FleetCard(
      tileKey: const ValueKey('parcel-fleet'),
      name: '${vehicle['name'] ?? ''}',
      networkUrl: raw.isEmpty ? '' : AppConfig.imageUrl(raw),
      asset: vehicleArtAsset('${vehicle['name'] ?? ''}'),
      fallbackIcon: Icons.local_shipping,
      models: vehicle['models'] is List ? vehicle['models'] as List : null,
      subtitle: '${vehicle['tagline'] ?? ''}',
    );
  }
}
