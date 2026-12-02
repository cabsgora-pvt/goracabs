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
import '../utils/app_contact.dart' show rupees;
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
    with TickerProviderStateMixin, ServiceFleetMixin {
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
  /// The size the last estimate was ASKED for, and the one [_vehicles] were
  /// PRICED for. The quote is signed over the weight, so the parcel is only
  /// booked when the priced size is the chosen one.
  ParcelSize? _askedSize, _quotedSize;
  bool _loading = false;
  String? _error;
  bool _errorOffline = false;
  int _faresSeq = 0;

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

  // A parcel booked here is tracked on ActiveRideScreen (see bookAndTrack),
  // so this screen holds no live ride state.

  @override
  void initState() {
    super.initState();
    _initLocation();
    _loadSizes();
    startServiceFleet();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    disposeServiceFleet();
    _pickupCtrl.dispose();
    _dropCtrl.dispose();
    super.dispose();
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
          setState(() => _pickupCtrl.text = addr.isNotEmpty ? addr : 'Pinned location');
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
    });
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
    final seq = ++_faresSeq;
    final size = _size;
    _askedSize = size;
    setState(() { _loading = true; _error = null; _errorOffline = false; });
    try {
      final res = await ApiService.post('/fare/estimate', _estimateBody(size));
      // A newer pickup / drop / size owns the list now.
      if (!mounted || seq != _faresSeq) return;
      if (res['available'] != true || res['vehicles'] is! List) {
        // An error answer (offline page, 5xx) is not "not available here".
        final failed = res['error'] != null && res['available'] == null;
        final f = classifyResponse(res);
        setState(() {
          _loading = false;
          _errorOffline = failed && f == LoadFailure.offline;
          _error = failed ? loadFailureMessage(f, what: 'delivery prices') : (res['message'] ?? 'Delivery not available here'.tr).toString();
        });
        return;
      }
      setState(() {
        // The surge reason ("Rain") is the estimate's, shown with each surged vehicle's chip.
        final reason = surgeReasonOf(res);
        _vehicles = (res['vehicles'] as List).whereType<Map>()
            .map((v) => {...Map<String, dynamic>.from(v), 'surgeReason': reason}).toList();
        _quotedSize = size;
        // Rapido style: a vehicle is always chosen — the rider's, while it is
        // still offered, else the first — so the price is on show at once.
        if (!_vehicles.any((v) => v['name'] == _selectedVehicle)) {
          _selectedVehicle = _vehicles.isEmpty ? null : _vehicles.first['name']?.toString();
        }
        _loading = false;
        _error = _vehicles.isEmpty ? 'No delivery pricing configured for this zone'.tr : null;
      });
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
      && _quotedSize != null && _quotedSize == _size && _vehicle?['fare'] is num;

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
      'pickupAddress': _pickupCtrl.text, 'dropAddress': _dropCtrl.text,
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
    await bookAndTrack(context, book: (clientRequestId, freshQuote) async {
      final v = Map<String, dynamic>.from(quoted);
      if (freshQuote) {
        final q = await freshQuoteFor(estimate, vehicleName);
        if (q != null) v.addAll(q);
      }
      return ApiService.bookRide({
        ...body,
        'clientRequestId': clientRequestId,
        // The quoted fare in full; the server applies the coupon.
        'fare': (v['fare'] as num?) ?? 0,
        'quoteToken': v['quoteToken'],
      });
    });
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
    return Scaffold(
      backgroundColor: RideUi.surface(context),
      body: Column(children: [
        const ServiceBackBar(),
        Expanded(child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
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

          // ── 2 · Package size ──
          ParcelStepTitle(step: 2, title: 'Package size'.tr),
          ParcelSizeGrid(sizes: _sizes, selected: _size, onChanged: _chooseSize),

          // ── 3 · Photo (optional) ──
          ParcelStepTitle(step: 3, title: 'Parcel photo'.tr, trailing: const _OptionalTag()),
          _photos(),

          // ── 4 · Vehicle & fare ──
          ParcelStepTitle(step: 4, title: 'Vehicle & fare'.tr),
          if (_dLat == null)
            NoticeRow('Add a drop location to see vehicles and prices'.tr, icon: Icons.route_outlined)
          else if (_loading)
            const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator()))
          else if (_error != null)
            NoticeRow(_error!, tone: NoticeTone.warning,
                icon: _errorOffline ? Icons.wifi_off_rounded : Icons.info_outline, onRetry: _loadFares)
          else
            ..._vehicles.map(_vehicleCard),
          const SizedBox(height: 14),
          Row(children: [
            Icon(Icons.block_rounded, size: 15, color: RideUi.muted(context)),
            const SizedBox(width: 6),
            Expanded(child: Text('No illegal, alcohol or restricted items'.tr, style: RideUi.caption(context, size: 12))),
          ]),
        ])),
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
          onPressed: _ready ? _book : null,
        ),
      ]),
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

  // "Pickup in ~4 min", plus "incl. ₹9 toll" when the admin's toll per km is
  // inside the fare.
  String? _vehicleSubtitle(Map<String, dynamic> v) {
    final eta = v['etaMin'] != null ? 'Pickup in ~{n} min'.trf({'n': v['etaMin']}) : null;
    final toll = v['toll'] is num ? (v['toll'] as num) : 0;
    final tollText = toll > 0 ? 'incl. ₹{n} toll'.trf({'n': toll.round()}) : null;
    if (eta != null && tollText != null) return '$eta · $tollText';
    return eta ?? tollText;
  }

  Widget _vehicleCard(Map<String, dynamic> v) {
    final raw = (v['imageUrl'] as String?) ?? '';
    final img = raw.isEmpty ? '' : AppConfig.imageUrl(raw);
    return VehicleOptionRow(
      selected: _selectedVehicle == v['name'],
      onTap: () => setState(() => _selectedVehicle = v['name']?.toString()),
      leading: VehicleThumb(networkUrl: img, fallbackIcon: Icons.local_shipping),
      name: v['name']?.toString() ?? '',
      subtitle: _vehicleSubtitle(v),
      price: v['fare'] is num ? rupees(v['fare'] as num) : '₹${v['fare'] ?? 0}',
      surgeMultiplier: v['surgeMultiplier'] is num ? v['surgeMultiplier'] as num : null,
      surgeReason: v['surgeReason'] as String?,
    );
  }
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
