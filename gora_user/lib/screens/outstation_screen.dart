import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import '../config/app_config.dart';
import '../services/api_service.dart';
import '../widgets/booking_for.dart';
import '../widgets/ride_ui/ride_ui.dart';
import '../l10n/l10n.dart';
import '../services/location_service.dart';
import '../utils/map_markers.dart';
import '../utils/place_names.dart';
import '../services/payment_service.dart';
import '../utils/polyline_utils.dart';
import '../utils/fare_lines.dart';
import '../utils/ride_booking.dart';
import '../utils/service_fleet.dart';
import '../widgets/ride_preferences.dart';
import '../widgets/account_hold.dart';
import '../providers/user_provider.dart';
import 'package:provider/provider.dart';
import '../utils/map_start.dart';
import '../utils/map_styles.dart';

class OutstationScreen extends StatefulWidget {
  /// A destination to start with — "Book return to Gondal" from home when the
  /// return trip leaves the city.
  final String? initialTo;
  final double? initialToLat, initialToLng;
  /// The pickup the rider pinned on the home map (address may be empty: it is
  /// then looked up). Given, it is the From — GPS does not replace it.
  final String? initialPickupAddress;
  final double? initialPickupLat, initialPickupLng;
  const OutstationScreen({super.key, this.initialTo, this.initialToLat, this.initialToLng,
      this.initialPickupAddress, this.initialPickupLat, this.initialPickupLng});

  @override
  State<OutstationScreen> createState() => _OutstationScreenState();
}

class _OutstationScreenState extends State<OutstationScreen>
    with TickerProviderStateMixin, ServiceFleetMixin {
  // The pickup map shows outstation vehicles only.
  @override
  String get fleetService => 'outstation';
  @override
  LatLng? serviceFleetCenter() => _showMapPicker ? _pickerCenter : null;

  String? _selectedVehicle;
  final _fromController = TextEditingController();
  final _toController = TextEditingController();
  final _departureDateController = TextEditingController();
  final _departureTimeController = TextEditingController();
  final _returnDateController = TextEditingController();
  final _returnTimeController = TextEditingController();
  String _tripType = 'One Way';
  bool _showTripDetails = false;
  // Open by default: the vehicles are cards the rider sees straight away (it
  // used to start collapsed, so Intercity looked like a dropdown).
  bool _showVehicleSelection = true;
  bool _locationConfirmed = false;

  // ── Backend-wired state ──
  double? _fromLat, _fromLng, _toLat, _toLng;
  double _distanceKm = 0;
  int _durationMin = 0;
  List<Map<String, dynamic>> _fromSuggestions = [];
  List<Map<String, dynamic>> _toSuggestions = [];
  Timer? _searchDebounce;
  // Search state for the From/To fields: one Places session per search (the
  // token is renewed once a place is picked), a sequence number so an older,
  // slower answer never overwrites a newer one, and what to show while the
  // list is empty (searching, rate-limited, offline, nothing found).
  final PlacesSession _places = PlacesSession();
  int _searchSeq = 0;
  bool _searching = false;
  String? _searchProblem;
  String _searchedQuery = '';
  double? _gpsLat, _gpsLng;
  bool _loadingFares = false;
  // Google Maps state
  GoogleMapController? _mapController;
  List<LatLng> _routePoints = [];
  // Real DateTime values backing the date/time text controllers
  DateTime? _departureDateTime;
  DateTime? _returnDateTime;
  // Additional outstation form state
  int _numPassengers = 2;
  final List<Map<String, dynamic>> _stops = []; // {address, lat, lng}
  // Ola-style category filter for the cab list
  String _vehCategory = 'All'; // All | Mini | Sedan | SUV
  // Ola-style: payment mode + coupon
  String _paymentMode = 'cash'; // cash | wallet | online
  bool _walletPayEnabled = true;
  bool _onlinePayEnabled = false;
  String _couponCode = '';
  int _couponDiscount = 0;
  // Who travels: sent as bookingFor / passengerName / passengerPhone.
  BookingFor _bookingFor = const BookingFor.self();
  // Map-picker state (for choosing From/To by dragging a pin)
  bool _showMapPicker = false;
  bool _pickingFrom = true; // which field the picker is currently filling
  LatLng _pickerCenter = MapStart.point; // the last GPS fix, else all of India
  GoogleMapController? _pickerMapController;
  String _pickerAddress = '';

  // A booked trip is tracked on ActiveRideScreen (see _confirmOutstation), so
  // this screen holds no live ride state.

  // Vehicles list — populated from backend (admin-configured outstation-enabled VehicleTypes)
  List<Map<String, dynamic>> _vehicles = [];

  // Admin-defined ride preferences for outstation, and the keys the rider picked.
  List<RidePreference> _ridePrefs = const [];
  Set<String> _selectedPrefs = {};

  @override
  void initState() {
    super.initState();
    _fromController.text = '';
    startServiceFleet();
    _toController.text = '';
    if (widget.initialTo != null && widget.initialToLat != null && widget.initialToLng != null) {
      _toController.text = widget.initialTo!;
      _toLat = widget.initialToLat; _toLng = widget.initialToLng;
    }
    if (_pinnedFrom) {
      _fromLat = widget.initialPickupLat; _fromLng = widget.initialPickupLng;
      _fromController.text = (widget.initialPickupAddress ?? '').trim();
    }
    _initCurrentLocation();
    _loadPaymentConfig();
    loadRidePreferences('outstation').then((p) {
      if (mounted) setState(() => _ridePrefs = p);
    });
  }

  Future<void> _loadPaymentConfig() async {
    final cfg = await ApiService.getPaymentConfig();
    if (!mounted) return;
    setState(() {
      _walletPayEnabled = cfg['walletEnabled'] != false;
      _onlinePayEnabled = (cfg['razorpay'] is Map) && (cfg['razorpay']['enabled'] == true);
    });
  }

  bool get _pinnedFrom => widget.initialPickupLat != null && widget.initialPickupLng != null;

  // Pre-fill From field with the user's real current location — or, with a
  // pickup pinned on home, name that point (when home had no name for it yet).
  Future<void> _initCurrentLocation() async {
    if (_pinnedFrom) {
      // Off initState: the fare load below sets state.
      await Future<void>.value();
      if (!mounted) return;
      final lat = widget.initialPickupLat!, lng = widget.initialPickupLng!;
      if (_fromController.text.isEmpty) {
        final addr = await ApiService.reverseGeocode(lat, lng);
        if (!mounted) return;
        if (_fromLat == lat && _fromLng == lng && _fromController.text.isEmpty) {
          setState(() => _fromController.text = addr.isNotEmpty ? addr : 'Pinned location');
        }
      }
      if (!mounted) return;
      _mapController?.animateCamera(CameraUpdate.newLatLngZoom(LatLng(lat, lng), 11));
      if (_toLat != null && _toLng != null) _loadOutstationFares();
      return;
    }
    final pos = await LocationService.getCurrentLocation();
    if (pos == null || !mounted) return;
    _fromLat = pos.latitude; _fromLng = pos.longitude;
    _gpsLat = pos.latitude; _gpsLng = pos.longitude;
    final addr = await ApiService.reverseGeocode(pos.latitude, pos.longitude);
    if (!mounted) return;
    setState(() {
      _fromController.text = addr.isNotEmpty ? addr : 'Current location';
    });
    _mapController?.animateCamera(CameraUpdate.newLatLngZoom(LatLng(pos.latitude, pos.longitude), 11));
    // Opened with a destination (return trip): price it straight away.
    if (_toLat != null && _toLng != null) _loadOutstationFares();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    disposeServiceFleet();
    super.dispose();
  }

  // Format DateTime as "DD/MM, h:MM AM/PM"
  String _formatDateTime(DateTime dt) {
    final h = dt.hour > 12 ? dt.hour - 12 : (dt.hour == 0 ? 12 : dt.hour);
    final ampm = dt.hour >= 12 ? 'PM' : 'AM';
    final mm = dt.minute.toString().padLeft(2, '0');
    return '${dt.day}/${dt.month}, $h:$mm $ampm';
  }

  /// How much of the screen the bottom sheet covers at rest.
  double get _sheetRestFraction => _locationConfirmed ? 0.4 : 0.15;

  // Animate Google Map to fit from + to + route polyline
  void _fitMapToRoute() {
    if (_mapController == null) return;
    final pts = <LatLng>[];
    if (_fromLat != null && _fromLng != null) pts.add(LatLng(_fromLat!, _fromLng!));
    if (_toLat != null && _toLng != null) pts.add(LatLng(_toLat!, _toLng!));
    pts.addAll(_routePoints);
    final b = boundsFromPoints(pts);
    if (b == null) return;
    Future.delayed(const Duration(milliseconds: 200), () {
      _mapController?.animateCamera(CameraUpdate.newLatLngBounds(b, 80));
    });
  }

  /// Where to bias a search: the From point when known, else the GPS fix.
  (double?, double?) _searchBias() =>
      _fromLat != null && _fromLng != null ? (_fromLat, _fromLng) : (_gpsLat, _gpsLng);

  // Debounced places autocomplete for From/To city inputs
  void _searchPlaces(String q, {required bool isFrom}) {
    _searchDebounce?.cancel();
    final seq = ++_searchSeq;
    if (q.trim().length < 2) {
      setState(() {
        if (isFrom) {
          _fromSuggestions = [];
        } else {
          _toSuggestions = [];
        }
        _searching = false;
        _searchProblem = null;
        _searchedQuery = '';
      });
      return;
    }
    setState(() { _searching = true; _searchProblem = null; });
    _searchDebounce = Timer(const Duration(milliseconds: 350), () async {
      final (lat, lng) = _searchBias();
      final r = await ApiService.placesSearch(q, lat: lat, lng: lng, sessionToken: _places.token);
      // A newer keystroke (or a cleared field) owns the list now.
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        if (isFrom) {
          _fromSuggestions = r.predictions;
        } else {
          _toSuggestions = r.predictions;
        }
        _searching = false;
        _searchProblem = r.problem;
        _searchedQuery = q.trim();
      });
    });
  }

  // Payment method chooser (Ola-style bottom sheet)
  Future<String?> _pickPayment() {
    Widget tile(String mode, IconData ic, String label, String sub) => ListTile(
      leading: Icon(ic, color: RideUi.accent(context)),
      title: Text(label, style: TextStyle(fontWeight: FontWeight.w700, color: RideUi.ink(context))),
      subtitle: Text(sub, style: TextStyle(fontSize: 11, color: RideUi.muted(context))),
      trailing: _paymentMode == mode ? Icon(Icons.check_circle, color: RideUi.accent(context)) : null,
      onTap: () => Navigator.pop(context, mode),
    );
    return showModalBottomSheet<String>(
      context: context, backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Column(mainAxisSize: MainAxisSize.min, children: [
        Padding(padding: const EdgeInsets.all(8), child: Text('Payment method'.tr, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: RideUi.ink(context)))),
        tile('cash', Icons.payments_outlined, 'Cash'.tr, 'Pay the driver directly'.tr),
        if (_walletPayEnabled) tile('wallet', Icons.account_balance_wallet_outlined, 'Gora Wallet'.tr, 'Pay from your wallet balance'.tr),
        if (_onlinePayEnabled) tile('online', Icons.credit_card, 'Online'.tr, 'UPI / card / net banking'.tr),
      ])),
    );
  }

  // Coupon dialog
  Future<void> _pickCoupon(Map selectedVehicleData) async {
    final ctrl = TextEditingController(text: _couponCode);
    await showDialog(context: context, builder: (dctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text('Apply coupon'.tr),
      content: TextField(controller: ctrl, textCapitalization: TextCapitalization.characters,
        decoration: InputDecoration(hintText: 'e.g. FLAT100, GORA10'.tr, prefixIcon: const Icon(Icons.local_offer_outlined),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)))),
      actions: [
        TextButton(onPressed: () { _couponCode = ''; _couponDiscount = 0; Navigator.pop(dctx); }, child: Text('Remove'.tr)),
        ElevatedButton(
          style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0A3CC8)),
          onPressed: () async {
            final code = ctrl.text.trim().toUpperCase();
            final f = (_tripType == 'One Way' ? selectedVehicleData['oneWayFare'] : selectedVehicleData['roundTripFare']) as num? ?? 0;
            // The server's own verdict on this code for this trip — the rules
            // /rides/book applies. The app no longer works a discount out.
            final p = await _previewCoupon(code, f);
            if (dctx.mounted) Navigator.pop(dctx);
            if (!mounted) return;
            final String msg;
            if (p == null) {
              _couponCode = code;
              _couponDiscount = 0;
              msg = 'Could not check the coupon right now. It is checked again when you book.'.tr;
            } else if (p['valid'] == true) {
              _couponCode = code;
              _couponDiscount = ((p['discount'] as num?) ?? 0).round();
              msg = 'Coupon applied: −₹{d} · you pay ₹{p}'.trf({'d': _couponDiscount, 'p': ((p['payable'] as num?) ?? 0).round()});
            } else {
              _couponCode = '';
              _couponDiscount = 0;
              final why = (p['reason'] ?? '').toString();
              msg = why.isNotEmpty ? 'Coupon not applied: {why}'.trf({'why': why}) : 'Coupon not valid for this trip'.tr;
            }
            setState(() {});
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
          },
          child: Text('Apply'.tr, style: const TextStyle(color: Colors.white)),
        ),
      ],
    ));
  }

  /// POST /promos/preview for [code] on [fare] from this pickup:
  /// {valid, discount, reason?, payable}, or null when the server could not be
  /// asked. Nothing is redeemed.
  Future<Map<String, dynamic>?> _previewCoupon(String code, num fare) async {
    if (code.isEmpty || fare <= 0) return null;
    try {
      final res = await ApiService.previewPromo(
        code: code, service: 'outstation', fare: fare, tip: 0,
        pickupLat: _fromLat, pickupLng: _fromLng,
      );
      if (res['error'] != null || res['valid'] is! bool || res['payable'] is! num) return null;
      return res;
    } catch (_) {
      return null;
    }
  }

  String _fmtDateShort(DateTime d) {
    const m = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${d.day} ${m[d.month - 1].tr}, ${_fmtTime(d)}';
  }

  // Ola-style "Schedule trip" drawer (separate sheet) — Leave on / Return by
  Future<void> _showScheduleDrawer() async {
    await showModalBottomSheet(
      context: context, isScrollControlled: true, backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        Widget pickRow(String label, DateTime? dt, bool isReturn) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: PickerPill(
            icon: isReturn ? Icons.event_repeat : Icons.event_outlined,
            label: label,
            value: dt != null ? _fmtDateShort(dt) : 'Select date & time'.tr,
            placeholder: dt == null,
            onTap: () async {
              final date = await showDatePicker(context: ctx, initialDate: dt ?? DateTime.now(),
                firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 365)));
              if (date == null) return;
              final time = await showTimePicker(context: ctx, initialTime: TimeOfDay.fromDateTime(dt ?? DateTime.now()));
              if (time == null) return;
              final picked = DateTime(date.year, date.month, date.day, time.hour, time.minute);
              setSheet(() {
                if (isReturn) { _returnDateTime = picked; _returnDateController.text = '${picked.day}/${picked.month}/${picked.year}'; _returnTimeController.text = time.format(ctx); }
                else { _departureDateTime = picked; _departureDateController.text = '${picked.day}/${picked.month}/${picked.year}'; _departureTimeController.text = time.format(ctx); }
              });
              setState(() {});
            },
          ),
        );
        final isRT = _tripType == 'Round Trip';
        return Padding(
          padding: EdgeInsets.only(left: 16, right: 16, top: 10, bottom: MediaQuery.of(ctx).viewInsets.bottom + 16 + MediaQuery.of(ctx).viewPadding.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SheetHandle(bottom: 14),
            Text(isRT ? 'Schedule round trip'.tr : 'Schedule trip'.tr, style: RideUi.title(ctx, size: 22)),
            const SizedBox(height: 16),
            pickRow('Leave on'.tr, _departureDateTime, false),
            if (isRT) pickRow('Return by'.tr, _returnDateTime, true),
            const SizedBox(height: 6),
            PrimaryRideButton(
              label: 'Confirm'.tr,
              onPressed: () { if (mounted && _fromLat != null && _toLat != null) _loadOutstationFares(); Navigator.pop(ctx); },
            ),
          ]),
        );
      }),
    );
  }

  String _fmtTime(DateTime d) {
    final h = d.hour == 0 ? 12 : (d.hour > 12 ? d.hour - 12 : d.hour);
    final m = d.minute.toString().padLeft(2, '0');
    final ap = d.hour >= 12 ? 'PM' : 'AM';
    return '$h:$m $ap';
  }

  // Ola-style "add city" — search a place, append it as an intermediate stop, refresh fares.
  Future<void> _addStopCity() async {
    final ctrl = TextEditingController();
    List<Map<String, dynamic>> sugg = [];
    Timer? deb;
    // The sheet's own search: answers that land after the sheet closed are
    // dropped (setSheet on a disposed StatefulBuilder threw), and a slower,
    // older answer never replaces a newer one.
    var closed = false;
    var seq = 0;
    var searching = false;
    String? problem;
    var searched = '';
    final session = PlacesSession();
    await showModalBottomSheet(
      context: context, isScrollControlled: true, backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) => Padding(
        padding: EdgeInsets.only(left: 16, right: 16, top: 10, bottom: MediaQuery.of(ctx).viewInsets.bottom + 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SheetHandle(bottom: 14),
          Text('Add a city / stop'.tr, style: RideUi.title(ctx, size: 20)),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: RideUi.fieldBox(ctx),
            child: Row(children: [
              Icon(Icons.search, size: 20, color: RideUi.muted(ctx)),
              const SizedBox(width: 10),
              Expanded(child: TextField(controller: ctrl, autofocus: true,
                decoration: RideUi.bareInput(ctx, 'Search city or place'.tr, vertical: 14),
                style: RideUi.body(ctx, size: 14.5, weight: FontWeight.w600),
                onChanged: (q) {
                  deb?.cancel();
                  final mine = ++seq;
                  if (q.trim().length < 2) {
                    setSheet(() { sugg = []; searching = false; problem = null; searched = ''; });
                    return;
                  }
                  setSheet(() { searching = true; problem = null; });
                  deb = Timer(const Duration(milliseconds: 350), () async {
                    final (lat, lng) = _searchBias();
                    final r = await ApiService.placesSearch(q, lat: lat, lng: lng, sessionToken: session.token);
                    if (closed || mine != seq || !ctx.mounted) return;
                    setSheet(() {
                      sugg = r.predictions;
                      searching = false;
                      problem = r.problem;
                      searched = q.trim();
                    });
                  });
                })),
            ]),
          ),
          const SizedBox(height: 8),
          if (searching && sugg.isEmpty)
            const SearchStatusLine(searching: true)
          else if (sugg.isEmpty && (problem != null || searched.isNotEmpty))
            SearchStatusLine(message: problem ?? 'No places found for "{q}"'.trf({'q': searched})),
          ...sugg.take(5).map((s) => PlaceSuggestionTile(
            title: s['mainText']?.toString() ?? s['description']?.toString() ?? '',
            subtitle: s['mainText'] != null ? s['secondaryText']?.toString() : null,
            onTap: () async {
              final d = await ApiService.placeDetails(s['placeId'] as String? ?? '', sessionToken: session.token);
              session.renew();
              if (d == null) return;
              // placeDetails returns numeric lat/lng or null, never an error map.
              final lat = ApiService.toDoubleOrNull(d['lat']), lng = ApiService.toDoubleOrNull(d['lng']);
              if (lat == null || lng == null) return;
              _stops.add({'address': '${d['address'] ?? ''}'.isNotEmpty ? d['address'] : s['description'], 'lat': lat, 'lng': lng});
              if (ctx.mounted) Navigator.pop(ctx);
            },
          )),
        ]),
      )),
    );
    closed = true;
    deb?.cancel();
    if (mounted) { setState(() {}); _loadOutstationFares(); }
  }

  Future<void> _selectSuggestion(Map<String, dynamic> s, {required bool isFrom}) async {
    final desc = s['description'] as String? ?? '';
    final details = await ApiService.placeDetails(s['placeId'] as String? ?? '', sessionToken: _places.token);
    _places.renew(); // the pick ends this search session
    if (details == null || !mounted) return;
    final lat = ApiService.toDoubleOrNull(details['lat']), lng = ApiService.toDoubleOrNull(details['lng']);
    if (lat == null || lng == null) return;
    setState(() {
      if (isFrom) {
        _fromLat = lat; _fromLng = lng;
        _fromController.text = details['address'] as String? ?? desc;
        _fromSuggestions = [];
      } else {
        _toLat = lat; _toLng = lng;
        _toController.text = details['address'] as String? ?? desc;
        _toSuggestions = [];
      }
    });
  }

  // Fetch real outstation fares from backend (one-way + round-trip prices per vehicle)
  Future<void> _loadOutstationFares() async {
    if (_fromLat == null || _fromLng == null || _toLat == null || _toLng == null) return;
    setState(() => _loadingFares = true);

    // Fetch both one-way and round-trip in parallel so user can switch trip type freely
    final oneWayF = ApiService.post('/fare/estimate', _estimateBody(roundTrip: false));
    final roundF = ApiService.post('/fare/estimate', _estimateBody(roundTrip: true));

    try {
      // Together, so a failed one-way never leaves the round-trip error unhandled.
      final both = await Future.wait([oneWayF, roundF]);
      final oneWay = both[0], round = both[1];
      if (oneWay['available'] == false) {
        if (!mounted) return;
        setState(() { _vehicles = []; _loadingFares = false; });
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text((oneWay['message'] as String?) ?? 'Outstation not available from here'.tr)));
        return;
      }
      // Fetch actual road polyline so the map shows the real city-to-city route.
      // Only the map line depends on it: a failure here used to discard the
      // fares already in hand and leave an empty, silent vehicle list.
      Map<String, dynamic> dir = const {};
      try {
        dir = await ApiService.getDirections(
          originLat: _fromLat!, originLng: _fromLng!,
          destLat: _toLat!, destLng: _toLng!,
        );
      } catch (_) {}
      if (!mounted) return;
      final encoded = dir['polyline'] as String?;
      if (encoded != null && encoded.isNotEmpty) {
        _routePoints = decodePolyline(encoded);
      }
      setState(() {
        _distanceKm = (oneWay['oneWayKm'] as num?)?.toDouble() ?? (oneWay['distance'] as num?)?.toDouble() ?? 0;
        _durationMin = (oneWay['oneWayMin'] as num?)?.toInt() ?? (oneWay['duration'] as num?)?.toInt() ?? 0;

        // Build the vehicle list straight from backend — this picks up exactly what
        // admin has configured (Bike / Auto / Cab Economy / SUV / Premium / etc.)
        // A type with no price for this route (fare 0 / missing — no pricing set
        // up for it) is not offered: booking it is refused anyway (invalidFare).
        final oneWayVehicles = ((oneWay['vehicles'] as List?) ?? [])
            .where((v) => v is Map && (v['fare'] is! num || (v['fare'] as num) > 0))
            .toList();
        final roundVehicles = (round['vehicles'] as List?) ?? [];
        final rtByName = {for (final v in roundVehicles) (v['name'] as String? ?? '').toLowerCase(): v};

        _vehicles = oneWayVehicles.map<Map<String, dynamic>>((ow) {
          final name = (ow['name'] as String?) ?? 'Vehicle';
          final rt = rtByName[name.toLowerCase()];
          final raw = (ow['imageUrl'] as String?) ?? '';
          final cap = (ow['capacity'] as num?)?.toInt() ?? 4;
          // Keep the active breakdown for the currently picked trip type so booking
          // can send the correct night-halt / empty-return values to backend.
          final Map? bk = _tripType == 'Round Trip' ? (rt?['breakdown'] as Map?) : (ow['breakdown'] as Map?);
          return {
            'name': name,
            'type': cap >= 6 ? 'Spacious' : (cap >= 4 ? 'Comfortable' : 'Quick'),
            // Admin-set tier tagline + allowed models (empty → the defaults below).
            'tagline': ow['tagline'],
            'models': ow['models'],
            'oneWayFare':    ow['fare'] ?? 0,
            'oneWayPrice':   '₹${ow['fare'] ?? 0}',
            'roundTripFare': rt?['fare'] ?? (ow['fare'] ?? 0),
            'roundTripPrice':'₹${rt?['fare'] ?? (ow['fare'] ?? 0)}',
            'capacity': cap.toString(),
            'icon': Icons.directions_car,
            'image': raw.isEmpty ? 'assets/images/economy.png' : '__network__',
            'networkImage': raw.isEmpty ? '' : AppConfig.imageUrl(raw),
            'breakdown': bk ?? {},
            'owBreakdown': ow['breakdown'] ?? {},
            'rtBreakdown': rt?['breakdown'] ?? {},
            // The trip's terms as the estimate states them, per trip type
            // (see tripTermsOf): km limit, allowances, extra-km rate.
            'owTerms': tripTermsOf(ow),
            'rtTerms': tripTermsOf(rt),
            // Surge on the fare, per trip type (1 / missing = none).
            'owSurge': ow['surgeMultiplier'],
            'rtSurge': rt?['surgeMultiplier'],
            // And why ("Festival rush"), from each estimate's surge.reason.
            'owSurgeReason': surgeReasonOf(oneWay),
            'rtSurgeReason': surgeReasonOf(round),
            'extras': ow['extras'] ?? 0,
            // Shown on the empty-return line of the breakdown (display only).
            'owEmptyReturnPct': ow['emptyReturnPercent'] ?? 0,
            'rtEmptyReturnPct': rt?['emptyReturnPercent'] ?? 0,
            'etaMin': ow['etaMin'],
            // One signed quote per trip type — booking replays the matching one.
            'owQuoteToken': ow['quoteToken'],
            'rtQuoteToken': rt?['quoteToken'],
            'cat': cap >= 6 ? 'SUV' : (cap >= 4 ? 'Sedan' : 'Mini'),
          };
        }).toList();
        _loadingFares = false;
      });
      _fitMapToRoute();
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingFares = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Could not load prices. Check your connection.'.tr),
        action: SnackBarAction(label: 'Retry'.tr, onPressed: _loadOutstationFares),
        persist: false,
        duration: const Duration(seconds: 6),
      ));
    }
  }

  /// Razorpay order/payment/signature of the payment made for this booking.
  Map<String, String>? _prepaidProof;

  /// What /fare/estimate is asked for one trip type. The quote is signed over
  /// the trip type and the stops, so they are exactly what is booked:
  /// `tripType`, and `stops` = the booking's `multiStops` (same points).
  Map<String, dynamic> _estimateBody({required bool roundTrip}) => {
        'pickupLat': _fromLat, 'pickupLng': _fromLng,
        'dropLat': _toLat, 'dropLng': _toLng,
        'service': 'outstation', 'tripType': roundTrip ? 'round_trip' : 'one_way',
        'weightKg': 0, 'totalHours': 0,
        if (_stops.isNotEmpty) 'stops': [for (final s in _stops) {'lat': s['lat'], 'lng': s['lng']}],
        // A round trip is priced on its days (minimum km per day): the same
        // dates are booked, and the server checks they give the same days.
        if (roundTrip && _departureDateTime != null && _returnDateTime != null) ...{
          'departureAt': _departureDateTime!.toUtc().toIso8601String(),
          'returnAt': _returnDateTime!.toUtc().toIso8601String(),
        },
      };

  /// Books the outstation trip and returns the server's answer; [bookAndTrack]
  /// reports a failure and opens the live ride screen on success.
  Future<Map<String, dynamic>> _bookOutstationRide(String clientRequestId, bool freshQuote) async {
    if (_fromLat == null || _toLat == null || _selectedVehicle == null) {
      return {'error': 'Choose where from, where to and a vehicle first'.tr};
    }
    final isRoundTrip = _tripType == 'Round Trip';
    final selVehicle = _vehicles.firstWhere((v) => v['name'] == _selectedVehicle);
    if (freshQuote) {
      final q = await freshQuoteFor(_estimateBody(roundTrip: isRoundTrip), _selectedVehicle);
      if (q != null) {
        selVehicle[isRoundTrip ? 'rtQuoteToken' : 'owQuoteToken'] = q['quoteToken'];
        if (q['fare'] != null) selVehicle[isRoundTrip ? 'roundTripFare' : 'oneWayFare'] = q['fare'];
        if (q['breakdown'] is Map) selVehicle['breakdown'] = q['breakdown'];
      }
    }
    // The quoted fare in full: the server validates the coupon (only its code
    // is sent) and takes the discount off.
    final fare = (isRoundTrip ? selVehicle['roundTripFare'] : selVehicle['oneWayFare']) as num? ?? 0;

    return ApiService.bookRide({
        'clientRequestId': clientRequestId,
        'pickupAddress': _fromController.text,
        'dropAddress': _toController.text,
        'pickupLat': _fromLat, 'pickupLng': _fromLng,
        'dropLat': _toLat, 'dropLng': _toLng,
        'service': 'outstation',
        'tripType': isRoundTrip ? 'round_trip' : 'one_way',
        'vehicleType': _selectedVehicle,
        'fare': fare,
        'quoteToken': isRoundTrip ? selVehicle['rtQuoteToken'] : selVehicle['owQuoteToken'],
        'distance': _distanceKm,
        'duration': _durationMin,
        // The towns, not the addresses: these label the trip "Gurugram → Jaipur"
        // on the ride screens, the driver's request and the admin list.
        'cityFrom': cityOf(_fromController.text),
        'cityTo': cityOf(_toController.text),
        'departureAt': _departureDateTime?.toUtc().toIso8601String(),
        'returnAt': isRoundTrip ? _returnDateTime?.toUtc().toIso8601String() : null,
        'numPassengers': _numPassengers,
        'multiStops': _stops,
        'nightHaltCharge': (selVehicle['breakdown'] as Map?)?['nightHalt'] ?? 0,
        'emptyReturnCharge': (selVehicle['breakdown'] as Map?)?['emptyReturn'] ?? 0,
        'paymentMode': _paymentMode,
        if (_couponCode.isNotEmpty) 'couponCode': _couponCode,
        ..._bookingFor.toBody(),
        if (_selectedPrefs.isNotEmpty)
          'preferences': _ridePrefs.map((p) => p.key).where(_selectedPrefs.contains).toList(),
        if (_prepaidProof != null) 'prepaid': _prepaidProof,
      });
  }

  @override
  Widget build(BuildContext context) {
    // Use the clean full-screen From/To picker (same as taxi) before confirmation —
    // avoids the buggy in-place panel + Stack layout that was causing hit-test errors.
    if (_showMapPicker) return _buildOutstationMapPicker();
    if (!_locationConfirmed) return _buildOutstationLocationScreen();
    final dur = _durationMin >= 60 ? '{h}h {m}m'.trf({'h': _durationMin ~/ 60, 'm': (_durationMin % 60).toString().padLeft(2, '0')}) : '{n} min'.trf({'n': _durationMin});
    return Scaffold(
      resizeToAvoidBottomInset: true,
      backgroundColor: RideUi.surface(context),
      body: Column(
        children: [
          Expanded(
            child: LayoutBuilder(builder: (context, box) => Stack(
              children: [
                PlaceGlyphs(builder: (context, glyphs) => GoogleMap(style: mapStyleFor(context), 
                  initialCameraPosition: CameraPosition(target: MapStart.point, zoom: MapStart.zoom(11)),
                  onMapCreated: (c) {
                    _mapController = c;
                    _fitMapToRoute();
                  },
                  myLocationEnabled: true,
                  myLocationButtonEnabled: false,
                  zoomControlsEnabled: false,
                  mapToolbarEnabled: false,
                  // The route fit lands in the band the sheet leaves visible.
                  // Without this the bounds were fitted to the WHOLE map, most of
                  // it under the sheet, and the strip still showing was the
                  // country north of the route (Sirohi / Mount Abu for a
                  // Rajkot → Ahmedabad trip).
                  padding: EdgeInsets.only(
                    top: MediaQuery.of(context).padding.top,
                    bottom: box.maxHeight * _sheetRestFraction,
                  ),
                  markers: {
                    if (_fromLat != null && _fromLng != null)
                      Marker(
                        markerId: const MarkerId('from'),
                        position: LatLng(_fromLat!, _fromLng!),
                        anchor: glyphs.pickupAnchor,
                        icon: glyphs.pickup,
                        infoWindow: InfoWindow(title: 'From'.tr, snippet: _fromController.text),
                      ),
                    if (_toLat != null && _toLng != null)
                      Marker(
                        markerId: const MarkerId('to'),
                        position: LatLng(_toLat!, _toLng!),
                        anchor: glyphs.dropAnchor,
                        icon: glyphs.drop,
                        infoWindow: InfoWindow(title: 'To'.tr, snippet: _toController.text),
                      ),
                  },
                  polylines: {
                    if (_routePoints.isNotEmpty)
                      Polyline(
                        polylineId: const PolylineId('route'),
                        points: _routePoints,
                        color: const Color(0xFF0A3CC8),
                        width: 5,
                      ),
                  },
                )),
                Positioned(
                  top: MediaQuery.of(context).padding.top + 10,
                  left: 12,
                  child: MapCircleButton(icon: Icons.arrow_back, tooltip: 'Back'.tr, onTap: () => Navigator.maybePop(context)),
                ),
                DraggableScrollableSheet(
                  // Key forces the sheet to recreate when confirmed state flips,
                  // so initialChildSize is re-applied and the panel auto-expands
                  key: ValueKey('outstation-sheet-${_locationConfirmed ? 'confirmed' : 'pick'}'),
                  initialChildSize: _sheetRestFraction,
                  minChildSize: _sheetRestFraction,
                  maxChildSize: _locationConfirmed ? 0.85 : 0.15,
                  builder: (context, scrollController) {
                    return RideSheetContainer(
                      child: Column(
                        children: [
                          const Padding(padding: EdgeInsets.only(top: 10), child: SheetHandle(bottom: 10)),
                          Expanded(
                            child: ListView(
                              controller: scrollController,
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                              children: [
                                // Route at the top: from → (stops) → to, distance, add a stop
                                RouteInputBlock(
                                  rows: [
                                    RouteFieldRow(
                                      marker: RouteMarkerKind.pickup,
                                      child: Text(_fromController.text.isEmpty ? 'Pickup'.tr : _fromController.text,
                                          maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.body(context, size: 14, weight: FontWeight.w600)),
                                    ),
                                    // Multi-city stops (fare sums the legs pickup → stops → drop)
                                    ..._stops.asMap().entries.map((e) => RouteFieldRow(
                                      marker: RouteMarkerKind.stop,
                                      trailing: IconButton(
                                        tooltip: 'Remove stop'.tr,
                                        onPressed: () { setState(() => _stops.removeAt(e.key)); _loadOutstationFares(); },
                                        icon: Icon(Icons.close, size: 18, color: RideUi.muted(context)),
                                      ),
                                      child: Text(e.value['address'] as String? ?? 'Stop'.tr,
                                          maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.body(context, size: 14, weight: FontWeight.w600)),
                                    )),
                                    RouteFieldRow(
                                      marker: RouteMarkerKind.drop,
                                      child: Text(_toController.text.isEmpty ? 'Destination'.tr : _toController.text,
                                          maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.body(context, size: 14, weight: FontWeight.w600)),
                                    ),
                                  ],
                                  footer: Padding(
                                    padding: const EdgeInsets.only(right: 4),
                                    child: Row(children: [
                                      Icon(Icons.route, size: 16, color: RideUi.ink(context)),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          _loadingFares
                                              ? 'Calculating distance & duration...'.tr
                                              : _distanceKm > 0 ? '{km} km · {dur}'.trf({'km': _distanceKm.toStringAsFixed(0), 'dur': dur}) : 'Estimated distance: —'.tr,
                                          maxLines: 1, overflow: TextOverflow.ellipsis,
                                          style: RideUi.body(context, size: 13, weight: FontWeight.w700),
                                        ),
                                      ),
                                      Flexible(child: TextButton.icon(
                                        onPressed: _addStopCity,
                                        icon: const Icon(Icons.add, size: 18),
                                        label: Text('Add city / stop'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
                                        style: TextButton.styleFrom(
                                          foregroundColor: RideUi.accent(context),
                                          visualDensity: VisualDensity.compact,
                                          textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                                        ),
                                      )),
                                    ]),
                                  ),
                                ),
                                const SizedBox(height: 12),
                                // Trip type
                                ChoiceSegment<String>(
                                  options: [
                                    ChoiceOption('One Way', 'One-way'.tr, subtitle: 'Get dropped off'.tr),
                                    ChoiceOption('Round Trip', 'Round trip'.tr, subtitle: 'Keep the car till return'.tr),
                                  ],
                                  selected: _tripType,
                                  onChanged: _selectTripType,
                                ),
                                const SizedBox(height: 4),
                                _sectionHeader('Trip Details'.tr, _showTripDetails, () => setState(() => _showTripDetails = !_showTripDetails)),
                                // "Booking for … SELECT" — opens the schedule drawer (Ola-style)
                                if (_showTripDetails)
                                  PickerPill(
                                    icon: Icons.event_outlined,
                                    label: 'Booking for'.tr,
                                    value: _departureDateTime != null
                                        ? '${_fmtDateShort(_departureDateTime!)}${_tripType == 'Round Trip' && _returnDateTime != null ? '  —  ${_fmtDateShort(_returnDateTime!)}' : ''}'
                                        : 'now'.tr,
                                    trailingText: 'SELECT'.tr,
                                    onTap: _showScheduleDrawer,
                                  ),
                                if (_showTripDetails && _departureDateTime != null && _durationMin > 0)
                                  Padding(padding: const EdgeInsets.only(top: 10), child: NoticeRow(
                                    'Arriving by {time}'.trf({'time': _formatDateTime(_departureDateTime!.add(Duration(minutes: _durationMin)))}),
                                    icon: Icons.flag_outlined,
                                    tone: NoticeTone.success,
                                  )),
                                if (_showTripDetails)
                                  const SizedBox(height: 8),
                                _sectionHeader('Select Vehicle'.tr, _showVehicleSelection, () => setState(() => _showVehicleSelection = !_showVehicleSelection)),
                                // Ola-style horizontal category chips
                                if (_showVehicleSelection && _vehicles.isNotEmpty)
                                  SizedBox(
                                    height: 40,
                                    child: ListView(
                                      scrollDirection: Axis.horizontal,
                                      children: () {
                                        final cats = ['All', ...{for (final v in _vehicles) v['cat'] as String}];
                                        return cats.map((c) => Padding(
                                          padding: const EdgeInsets.only(right: 8),
                                          child: ServiceChip(label: c.tr, selected: _vehCategory == c, onTap: () => setState(() => _vehCategory = c)),
                                        )).toList();
                                      }(),
                                    ),
                                  ),
                                if (_showVehicleSelection && _vehicles.isNotEmpty)
                                  const SizedBox(height: 12),
                                if (_showVehicleSelection && _loadingFares && _vehicles.isEmpty)
                                  const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
                                if (_showVehicleSelection)
                                  Column(
                                    children: _vehicles
                                        .where((v) => _vehCategory == 'All' || v['cat'] == _vehCategory)
                                        .map((v) => _buildVehicleCard(v)).toList(),
                                  ),
                                if (_showVehicleSelection)
                                  const SizedBox(height: 12),
                                if (_showVehicleSelection)
                                  _buildTripConditions(context),
                                if (_ridePrefs.isNotEmpty) ...[
                                  const SizedBox(height: 16),
                                  RidePreferenceChips(
                                    preferences: _ridePrefs,
                                    selected: _selectedPrefs,
                                    onChanged: (s) => setState(() => _selectedPrefs = s),
                                  ),
                                ],
                                const SizedBox(height: 80),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                    },
                  ),
              ],
            )),
          ),
          if (_locationConfirmed)
            PrimaryCtaBar(
              label: _selectedVehicle == null ? 'Select a vehicle'.tr : 'Book Trip'.tr,
              onPressed: _selectedVehicle == null ? null : () {
                _showBookingConfirmationDialog();
              },
            ),
        ],
      ),
    );
  }

  /// A one-tap section header: the whole row is the target, not just the
  /// title text and the chevron.
  Widget _sectionHeader(String title, bool open, VoidCallback onTap) => GestureDetector(
    // Opaque: a tap on the empty middle of the row used to fall through
    // (deferToChild), so it took a second, better-aimed tap to open.
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        children: [
          Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.title(context, size: 18))),
          Icon(open ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down, color: RideUi.muted(context)),
        ],
      ),
    ),
  );

  void _selectTripType(String type) {
    setState(() {
      _tripType = type;
      if (type == 'One Way') {
        _returnDateController.clear();
        _returnTimeController.clear();
        _returnDateTime = null;
      }
      // Auto-expand vehicle selection after trip details are set
      if (!_showVehicleSelection && (_departureDateController.text.isNotEmpty || type == 'One Way')) {
        _showVehicleSelection = true;
      }
    });
    // Selecting a trip type opens the schedule drawer (Ola behaviour),
    // so the user picks Leave on / Return by right away.
    WidgetsBinding.instance.addPostFrameCallback((_) => _showScheduleDrawer());
  }

  Future<void> _confirmLocations() async {
    if (_fromController.text.trim().isEmpty || _toController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Enter both From and To cities'.tr)));
      return;
    }
    if (_fromLat == null && _fromSuggestions.isNotEmpty) await _selectSuggestion(_fromSuggestions.first, isFrom: true);
    if (_toLat == null && _toSuggestions.isNotEmpty) await _selectSuggestion(_toSuggestions.first, isFrom: false);
    if (_fromLat == null || _toLat == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Pick cities from the suggestions'.tr)));
      return;
    }
    if (!mounted) return;
    setState(() {
      _locationConfirmed = true;
      _showTripDetails = true;
    });
    _loadOutstationFares();
  }

  // Clean full-screen From/To picker — mirrors the taxi screen UX so behaviour is consistent
  Widget _buildOutstationLocationScreen() {
    // Whichever field is empty drives the suggestion list shown below
    final activeIsFrom = _fromController.text.trim().isEmpty || _toController.text.trim().isNotEmpty == false;
    final suggestions = activeIsFrom ? _fromSuggestions : _toSuggestions;
    return Scaffold(
      resizeToAvoidBottomInset: true,
      backgroundColor: RideUi.surface(context),
      body: Column(children: [
        ServiceHeader(title: 'Intercity'.tr, subtitle: 'Outstation trips — one way or round trip'.tr),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: RouteInputBlock(rows: [
            RouteFieldRow(
              marker: RouteMarkerKind.pickup,
              trailing: MapPickAction(tooltip: 'Pick From on map'.tr, onTap: () => _openMapPicker(forFrom: true)),
              child: _buildLocationInput(_fromController, 'From city'.tr),
            ),
            RouteFieldRow(
              marker: RouteMarkerKind.drop,
              trailing: MapPickAction(tooltip: 'Pick To on map'.tr, onTap: () => _openMapPicker(forFrom: false)),
              child: _buildLocationInput(_toController, 'To city'.tr),
            ),
          ]),
        ),
        const RideDivider(),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
            children: [
              // Always-visible quick action: use GPS to set From field
              if (activeIsFrom)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: Container(
                    width: 36, height: 36,
                    decoration: BoxDecoration(color: RideUi.tile(context), shape: BoxShape.circle),
                    child: Icon(Icons.my_location, color: RideUi.ink(context), size: 18),
                  ),
                  title: Text('Use my current location'.tr, style: RideUi.body(context, size: 14, weight: FontWeight.w700)),
                  subtitle: Text('Fetch GPS and fill From'.tr, style: RideUi.caption(context, size: 12)),
                  onTap: _initCurrentLocation,
                ),
              if (activeIsFrom) const RideDivider(indent: 56),
              if (suggestions.isEmpty && _searching)
                const SearchStatusLine(searching: true)
              else if (suggestions.isEmpty && (_searchProblem != null || _searchedQuery.isNotEmpty) &&
                  (activeIsFrom ? _fromController : _toController).text.trim().length >= 2)
                SearchStatusLine(message: _searchProblem ?? 'No places found for "{q}"'.trf({'q': _searchedQuery}))
              else if (suggestions.isNotEmpty) ...[
                ...suggestions.map((s) => PlaceSuggestionTile(
                  title: s['mainText']?.toString() ?? '',
                  subtitle: s['secondaryText']?.toString(),
                  onTap: () => _selectSuggestion(s, isFrom: activeIsFrom),
                )),
              ] else if (!activeIsFrom)
                Padding(
                  padding: const EdgeInsets.only(top: 40),
                  child: Column(children: [
                    Container(
                      width: 64, height: 64,
                      decoration: BoxDecoration(color: RideUi.tile(context), shape: BoxShape.circle),
                      child: Icon(Icons.search, size: 30, color: RideUi.muted(context)),
                    ),
                    const SizedBox(height: 12),
                    Text('Type a destination city'.tr, style: RideUi.caption(context, size: 14)),
                  ]),
                ),
            ],
          ),
        ),
        PrimaryCtaBar(label: 'Confirm Location'.tr, onPressed: _confirmLocations),
      ]),
    );
  }

  // Open the draggable-pin map for either From or To
  void _openMapPicker({required bool forFrom}) {
    final start = forFrom
        ? (_fromLat != null ? LatLng(_fromLat!, _fromLng!) : _pickerCenter)
        : (_toLat != null ? LatLng(_toLat!, _toLng!) : _pickerCenter);
    setState(() {
      _pickingFrom = forFrom;
      _pickerCenter = start;
      _pickerAddress = '';
      _showMapPicker = true;
    });
  }

  // Full-screen map with a fixed center pin; reverse-geocode on camera idle
  Widget _buildOutstationMapPicker() {
    return ServiceMapPicker(
      title: _pickingFrom ? 'Pick From location'.tr : 'Pick To location'.tr,
      forPickup: _pickingFrom,
      address: _pickerAddress,
      onBack: () => setState(() => _showMapPicker = false),
      onLocate: () async {
        final pos = await LocationService.getCurrentLocation();
        if (pos == null) return;
        final ll = LatLng(pos.latitude, pos.longitude);
        _pickerMapController?.animateCamera(CameraUpdate.newLatLngZoom(ll, 14));
      },
      map: ValueListenableBuilder<Set<Marker>>(
        // Only the map rebuilds as the vehicles glide.
        valueListenable: serviceFleetListenable,
        builder: (_, fleet, _) => GoogleMap(style: mapStyleFor(context), 
        initialCameraPosition: CameraPosition(target: _pickerCenter, zoom: MapStart.zoom(13)),
        onMapCreated: (c) => _pickerMapController = c,
        onCameraMove: (pos) => _pickerCenter = pos.target,
        markers: fleet,
        onCameraIdle: () async {
          unawaited(refreshServiceFleet());
          final addr = await ApiService.reverseGeocode(_pickerCenter.latitude, _pickerCenter.longitude);
          if (!mounted) return;
          setState(() => _pickerAddress = addr);
        },
        myLocationEnabled: true,
        myLocationButtonEnabled: false,
        zoomControlsEnabled: false,
        mapToolbarEnabled: false,
      )),
      onConfirm: _pickerAddress.isEmpty ? null : () {
        if (!mounted) return;
        setState(() {
          if (_pickingFrom) {
            _fromLat = _pickerCenter.latitude; _fromLng = _pickerCenter.longitude;
            _fromController.text = _pickerAddress;
            _fromSuggestions = [];
          } else {
            _toLat = _pickerCenter.latitude; _toLng = _pickerCenter.longitude;
            _toController.text = _pickerAddress;
            _toSuggestions = [];
          }
          _showMapPicker = false;
        });
      },
    );
  }

  Widget _buildLocationInput(TextEditingController controller, String hint) {
    final isFrom = identical(controller, _fromController);
    return TextField(
      controller: controller,
      onChanged: (q) => _searchPlaces(q, isFrom: isFrom),
      textAlignVertical: TextAlignVertical.center,
      decoration: RideUi.bareInput(context, hint, fontSize: 15),
      style: RideUi.body(context, size: 15, weight: FontWeight.w600),
    );
  }

  Widget _buildVehicleCard(Map<String, dynamic> v) {
    final isSelected = _selectedVehicle == v['name'];
    final currentPrice = _tripType == 'One Way' ? v['oneWayPrice'] : v['roundTripPrice'];
    // Pick the breakdown for the current trip type
    final Map bk = (_tripType == 'Round Trip' ? v['rtBreakdown'] : v['owBreakdown']) as Map? ?? {};
    final num perKm = (bk['perKm'] as num?) ?? 0;

    final img = (v['networkImage'] as String?) ?? '';
    final tagline = vehicleTagline(v['name'] as String? ?? '', v['tagline'] as String?);
    // Round trip → show the per-km rate; one-way → show the total fare (Ola behaviour)
    final priceLabel = _tripType == 'Round Trip' ? '₹${perKm.toStringAsFixed(0)}/km' : currentPrice.toString();

    return VehicleOptionRow(
      selected: isSelected,
      onTap: () => setState(() => _selectedVehicle = v['name']),
      leading: VehicleThumb(
        networkUrl: img.isNotEmpty ? img : null,
        asset: img.isNotEmpty ? null : (v['image'] as String? ?? 'assets/images/economy.png'),
        fallbackIcon: (v['icon'] as IconData?) ?? Icons.directions_car,
      ),
      name: v['name'] as String,
      seats: v['capacity'] != null ? '${v['capacity']}' : null,
      subtitle: tagline.tr,
      // ⓘ details (fleet, features, fare breakdown, inclusions)
      badge: InkWell(
        onTap: () => _showCabDetailSheet(v, bk),
        customBorder: const CircleBorder(),
        child: Padding(padding: const EdgeInsets.all(2), child: Icon(Icons.info_outline, size: 17, color: RideUi.muted(context))),
      ),
      price: priceLabel,
      surgeMultiplier: switch (v[_tripType == 'Round Trip' ? 'rtSurge' : 'owSurge']) { final num m => m, _ => null },
      surgeReason: v[_tripType == 'Round Trip' ? 'rtSurgeReason' : 'owSurgeReason'] as String?,
    );
  }

  /// Every component of the quote for the chosen trip type, summing to its fare.
  List<FareLine> _fareLines(Map<String, dynamic> v, Map bk) {
    final rt = _tripType == 'Round Trip';
    final total = ((rt ? v['roundTripFare'] : v['oneWayFare']) as num?) ?? 0;
    return outstationFareLines(bk, total,
        distanceKm: _distanceKm,
        emptyReturnPercent: ((rt ? v['rtEmptyReturnPct'] : v['owEmptyReturnPct']) as num?) ?? 0);
  }

  static String _money(num v) => v < 0 ? '−₹${(-v).toStringAsFixed(0)}' : '₹${v.toStringAsFixed(0)}';

  // Ola-style cab detail sheet — fleet, features, fare breakdown, inclusions
  void _showCabDetailSheet(Map<String, dynamic> v, Map bk) {
    final currentPrice = _tripType == 'One Way' ? v['oneWayPrice'] : v['roundTripPrice'];
    final img = (v['networkImage'] as String?) ?? '';
    final cap = int.tryParse('${v['capacity']}') ?? 4;
    final models = (v['models'] is List) ? (v['models'] as List).map((e) => '$e').where((e) => e.trim().isNotEmpty).toList() : const <String>[];
    final fleetModels = models.isNotEmpty
        ? models.join(', ')
        : cap >= 6 ? 'Ertiga, Innova, Marazzo' : (cap >= 4 ? 'Swift Dzire, Etios, Aura' : 'WagonR, Celerio');
    final fleet = '{models} or similar'.trf({'models': fleetModels});
    showModalBottomSheet(
      context: context, isScrollControlled: true, backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.7, minChildSize: 0.5, maxChildSize: 0.92, expand: false,
        builder: (ctx, sc) => ListView(controller: sc, padding: const EdgeInsets.fromLTRB(16, 10, 16, 20), children: [
          const SheetHandle(bottom: 14),
          SummaryVehicleTile(
            leading: VehicleThumb(
              networkUrl: img.isNotEmpty ? img : null,
              asset: img.isNotEmpty ? null : (v['image'] as String? ?? 'assets/images/economy.png'),
              fallbackIcon: (v['icon'] as IconData?) ?? Icons.directions_car,
              size: 56,
            ),
            name: v['name'] as String? ?? '',
            caption: '{n} seats • AC • Outstation'.trf({'n': cap}),
            price: currentPrice.toString(),
          ),
          const SizedBox(height: 16),
          // Feature icons row
          Row(children: [
            Expanded(child: _featBig(Icons.ac_unit, 'Comfy ride'.tr)),
            Expanded(child: _featBig(Icons.account_balance_wallet_outlined, 'Pocket-friendly'.tr)),
            Expanded(child: _featBig(Icons.verified_user_outlined, 'Verified driver'.tr)),
          ]),
          const SizedBox(height: 16),
          // Our fleet
          InfoLine(Icons.directions_car_outlined, 'Our fleet'.tr, subtitle: fleet),
          ServiceSection('Fare breakup'.tr, top: 12),
          ..._fareLines(v, bk).map((l) => _bkRow(context, l.label.tr, _money(l.amount))),
          const RideDivider(vertical: 6),
          _bkRow(context, 'Estimated total'.tr, currentPrice.toString(), bold: true),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(onPressed: () { Navigator.pop(ctx); _showInclusionsSheet(bk); },
              style: TextButton.styleFrom(foregroundColor: RideUi.accent(context)),
              icon: const Icon(Icons.info_outline, size: 16), label: Text('View inclusions & exclusions'.tr)),
          ),
          const SizedBox(height: 6),
          PrimaryRideButton(label: 'Done'.tr, onPressed: () => Navigator.pop(ctx)),
        ]),
      ),
    );
  }

  Widget _featBig(IconData ic, String label) => Column(children: [
    Container(width: 46, height: 46, decoration: BoxDecoration(color: RideUi.tile(context), shape: BoxShape.circle),
      child: Icon(ic, color: RideUi.ink(context), size: 22)),
    const SizedBox(height: 6),
    Text(label, maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis, style: RideUi.body(context, size: 11, weight: FontWeight.w700)),
  ]);

  // Ola-style inclusions & exclusions bottom sheet
  void _showInclusionsSheet(Map bk) {
    final num kmLimit = (bk['kmLimit'] as num?) ?? 0;
    final num extraKmRate = (bk['extraKmRate'] as num?) ?? 0;
    final num driverAllowance = (bk['driverAllowance'] as num?) ?? 0;
    final num gstPercent = (bk['gstPercent'] as num?) ?? 0;
    final num nightHalt = (bk['nightHalt'] as num?) ?? 0;
    // Toll per km set by the admin: already inside the fare.
    final num toll = (bk['toll'] as num?) ?? 0;
    final num tollPerKm = (bk['tollPerKm'] as num?) ?? 0;
    // Round trip minimum km per day (set by the admin, like Rapido).
    final num minKmPerDay = (bk['minKmPerDay'] as num?) ?? 0;
    final num chargeableKm = (bk['chargeableKm'] as num?) ?? 0;
    final num days = (bk['days'] as num?) ?? 1;
    showModalBottomSheet(
      context: context, isScrollControlled: true, backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(16, 10, 16, 16 + MediaQuery.of(ctx).viewPadding.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SheetHandle(bottom: 14),
          Text('Fare Inclusions'.tr, style: RideUi.title(ctx, size: 18)),
          const SizedBox(height: 8),
          _incRow(true, kmLimit > 0 ? '{km} km included in fare'.trf({'km': kmLimit.toStringAsFixed(0)}) : 'Distance-based fare'.tr),
          _incRow(true, 'Base fare + per-km + driving time'.tr),
          if (minKmPerDay > 0)
            _incRow(true, 'Charged for {km} km: minimum {m} km/day × {d} day(s)'.trf({
              'km': chargeableKm.toStringAsFixed(0), 'm': minKmPerDay.toStringAsFixed(0), 'd': days.toStringAsFixed(0)})),
          if (driverAllowance > 0) _incRow(true, 'Driver allowance (₹{n})'.trf({'n': driverAllowance.toStringAsFixed(0)})),
          if (nightHalt > 0) _incRow(true, 'Night halt charge included'.tr),
          if (toll > 0)
            _incRow(true, tollPerKm > 0
                ? 'Toll charges ₹{n} (₹{r}/km)'.trf({'n': toll.toStringAsFixed(0), 'r': tollPerKm.toString()})
                : 'Toll charges ₹{n}'.trf({'n': toll.toStringAsFixed(0)})),
          _incRow(true, 'Pickup & drop at your chosen points'.tr),
          const SizedBox(height: 16),
          Text('Exclusions (pay extra)'.tr, style: RideUi.title(ctx, size: 18)),
          const SizedBox(height: 8),
          if (extraKmRate > 0) _incRow(false, 'Extra distance beyond limit — ₹{n}/km'.trf({'n': extraKmRate.toStringAsFixed(0)})),
          _incRow(false, toll > 0 ? 'Parking & state permit charges'.tr : 'Toll, parking & state permit charges'.tr),
          if (gstPercent == 0) _incRow(false, 'GST as applicable'.tr),
          _incRow(false, 'Any waiting beyond free time'.tr),
          const SizedBox(height: 18),
          PrimaryRideButton(label: 'Got it'.tr, onPressed: () => Navigator.pop(ctx)),
        ]),
      ),
    );
  }

  Widget _incRow(bool included, String text) => InfoLine(
    included ? Icons.check : Icons.close,
    text,
    iconColor: included ? const Color(0xFF15803D) : const Color(0xFFB45309),
  );

  Widget _bkRow(BuildContext context, String l, String v, {bool bold = false, Color? color}) =>
      SummaryRow(l, v, bold: bold, valueColor: color);

  Widget _buildTripConditions(BuildContext context) {
    // The selected vehicle's own terms for this trip type, from the fare
    // estimate — they used to be fixed text ("250 km/day minimum, ₹250 driver
    // allowance, ₹250 night") whatever the admin had set. A term that is 0
    // (or no vehicle picked yet) is simply not listed.
    final sel = _selectedVehicle == null
        ? null
        : _vehicles.where((v) => v['name'] == _selectedVehicle).firstOrNull;
    final terms = (sel?[_tripType == 'Round Trip' ? 'rtTerms' : 'owTerms'] as TripTerms?) ?? TripTerms.none;
    String n(num v) => v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);
    return CollapsibleInfo(
      // Re-created per trip type so the list matches the chosen trip.
      key: ValueKey('conditions-$_tripType'),
      title: '{type} Trip Conditions'.trf({'type': _tripType.tr}),
      icon: Icons.info_outline,
      children: [
        InfoLine(Icons.toll, 'Tolls and state taxi extra pay'.tr),
        InfoLine(Icons.local_parking, 'Parking charges extra'.tr),
        if (_tripType != 'One Way') ...[
          if (terms.kmPerDay > 0)
            InfoLine(Icons.route, 'Minimum {km} km running per day'.trf({'km': n(terms.kmPerDay)})),
          if (terms.extraKmRate > 0)
            InfoLine(Icons.add_road, '₹{n}/km will be charged for extra km'.trf({'n': n(terms.extraKmRate)})),
          if (terms.driverAllowancePerDay > 0)
            InfoLine(Icons.person_outline,
                'Driver allowance per 24 hours - ₹{n}'.trf({'n': n(terms.driverAllowancePerDay)})),
          if (terms.nightHaltCharge > 0)
            InfoLine(Icons.nightlight_outlined,
                'Night time allowance (11:00 PM - 06:00 AM) - ₹{n}/night'.trf({'n': n(terms.nightHaltCharge)})),
        ],
        const SizedBox(height: 6),
        NoticeRow('Customer - pay the driver directly'.tr, icon: Icons.payments_outlined, tone: NoticeTone.warning),
      ],
    );
  }

  void _showBookingConfirmationDialog() {
    final selectedVehicleData = _vehicles.firstWhere((v) => v['name'] == _selectedVehicle);
    final currentPrice = _tripType == 'One Way' ? selectedVehicleData['oneWayPrice'] : selectedVehicleData['roundTripPrice'];
    // Fare breakdown for the chosen trip type → drives the Ola breakup + rules
    final Map cbk = (_tripType == 'Round Trip' ? selectedVehicleData['rtBreakdown'] : selectedVehicleData['owBreakdown']) as Map? ?? {};
    final num cPerHour = (cbk['perHour'] as num?) ?? 0;
    // Per day / per night, as the rules below word them (the breakdown holds
    // the trip's totals) — the same terms as the trip conditions.
    final cTerms = (selectedVehicleData[_tripType == 'Round Trip' ? 'rtTerms' : 'owTerms'] as TripTerms?) ?? TripTerms.none;
    final num cDriverAllow = cTerms.driverAllowancePerDay;
    final num cNightHalt = _tripType == 'Round Trip' ? cTerms.nightHaltCharge : 0;
    final num cExtraKm = (cbk['extraKmRate'] as num?) ?? 0;
    final String cityTo = cityOf(_toController.text);
    // Dynamic Rules & Restrictions (all values come from admin zone pricing)
    final List<String> rules = [
      'Excludes toll costs, parking, permits and state tax'.tr,
      if (cPerHour > 0) '₹{n}/hr will be charged for additional hours'.trf({'n': cPerHour.toStringAsFixed(0)}),
      if (cExtraKm > 0) '₹{n}/km will be charged for extra km'.trf({'n': cExtraKm.toStringAsFixed(0)}),
      if (cDriverAllow > 0) 'Driver allowance per 24 hours - ₹{n}'.trf({'n': cDriverAllow.toStringAsFixed(0)}),
      if (cNightHalt > 0) 'Night time allowance (11:00 PM - 06:00 AM) - ₹{n}/night'.trf({'n': cNightHalt.toStringAsFixed(0)}),
      "Extra fare may apply if you don't end trip at {city}".trf({'city': cityTo.isEmpty ? 'drop city'.tr : cityTo}),
    ];
    final img = (selectedVehicleData['networkImage'] as String?) ?? '';
    final dur = _durationMin >= 60 ? '{h}h {m}m'.trf({'h': _durationMin ~/ 60, 'm': (_durationMin % 60).toString().padLeft(2, '0')}) : '{n} min'.trf({'n': _durationMin});

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) {
        return RideSheetContainer(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.92),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 8, 0),
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    const SheetHandle(),
                    Row(children: [
                      Expanded(child: Text('{type} Trip'.trf({'type': _tripType.tr}), style: RideUi.title(context, size: 22))),
                      IconButton(
                        tooltip: 'Close'.tr,
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close, size: 22),
                      ),
                    ]),
                  ]),
                ),

                // Content
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Vehicle and price
                        SummaryVehicleTile(
                          leading: VehicleThumb(
                            networkUrl: img.isNotEmpty ? img : null,
                            asset: img.isNotEmpty ? null : (selectedVehicleData['image'] as String? ?? 'assets/images/economy.png'),
                            fallbackIcon: Icons.directions_car,
                            size: 48,
                          ),
                          name: _selectedVehicle!,
                          caption: '{type} • {n} seats'.trf({'type': (selectedVehicleData['type'] ?? '').toString().tr, 'n': selectedVehicleData['capacity']}),
                          price: currentPrice,
                        ),
                        const SizedBox(height: 16),
                        // Pickup and drop
                        TripRouteSummary(
                          pickup: _fromController.text.isEmpty ? 'Current Location'.tr : _fromController.text,
                          drop: _toController.text.isEmpty ? 'Select destination'.tr : _toController.text,
                          maxLines: 2,
                          fontSize: 14,
                        ),
                        const SizedBox(height: 14),
                        PickerPill(
                          icon: Icons.event_outlined,
                          label: 'Departure'.tr,
                          value: '${_departureDateController.text.isEmpty ? 'Today'.tr : _departureDateController.text} • ${_departureTimeController.text.isEmpty ? 'Now'.tr : _departureTimeController.text}',
                        ),
                        if (_tripType == 'Round Trip') ...[
                          const SizedBox(height: 8),
                          PickerPill(
                            icon: Icons.event_repeat,
                            label: 'Return'.tr,
                            value: '${_returnDateController.text.isEmpty ? 'Select date'.tr : _returnDateController.text} • ${_returnTimeController.text.isEmpty ? 'Select time'.tr : _returnTimeController.text}',
                          ),
                        ],
                        // Estimated arrival at destination
                        if (_departureDateTime != null && _durationMin > 0) ...[
                          const SizedBox(height: 8),
                          NoticeRow('Reach destination by ~{time}'.trf({'time': _fmtTime(_departureDateTime!.add(Duration(minutes: _durationMin)))}), icon: Icons.schedule),
                        ],

                        // Trip summary
                        ServiceSection('Trip Summary'.tr, top: 20),
                        SummaryRow('Trip Type'.tr, _tripType.tr),
                        SummaryRow('Estimated Distance'.tr, '{km} km'.trf({'km': _distanceKm.toStringAsFixed(0)})),
                        SummaryRow('Estimated Duration'.tr, dur),

                        // ── Estimated fare + breakup (Ola-style) ──
                        ServiceSection('Estimated fare'.tr,
                            subtitle: _durationMin >= 60
                                ? '{km} km, {h} hour'.trf({'km': _distanceKm.toStringAsFixed(0), 'h': _durationMin ~/ 60})
                                : '{km} km, {n} min'.trf({'km': _distanceKm.toStringAsFixed(0), 'n': _durationMin}),
                            top: 16),
                        RideTile(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          child: Column(children: [
                            ..._fareLines(selectedVehicleData, cbk).map((l) => _bkRow(context, l.label.tr, _money(l.amount))),
                            const RideDivider(vertical: 6),
                            _bkRow(context, 'Total Fare'.tr, currentPrice, bold: true),
                          ]),
                        ),

                        const SizedBox(height: 16),
                        // ── Rules & Restrictions (dynamic from admin) ──
                        CollapsibleInfo(
                          title: 'Rules & Restrictions'.tr,
                          icon: Icons.gavel_outlined,
                          initiallyExpanded: true,
                          children: rules.map((r) => InfoLine(Icons.chevron_right, r)).toList(),
                        ),
                        const SizedBox(height: 10),
                        // ── Terms and Conditions ──
                        CollapsibleInfo(
                          title: 'Terms and Conditions'.tr,
                          icon: Icons.description_outlined,
                          children: rules.map((r) => InfoLine(Icons.circle, r, iconColor: RideUi.muted(context))).toList(),
                        ),
                        const SizedBox(height: 16),
                        // Payment · Coupon · Who's travelling
                        StatefulBuilder(builder: (context, setSheet) {
                          final payLabel = _paymentMode == 'online' ? 'Online'.tr : (_paymentMode == 'wallet' ? 'Wallet'.tr : 'Cash'.tr);
                          final payIcon = _paymentMode == 'online' ? Icons.credit_card : (_paymentMode == 'wallet' ? Icons.account_balance_wallet_outlined : Icons.payments_outlined);
                          return Row(children: [
                            Expanded(child: RidePillChip(icon: payIcon, label: payLabel, onTap: () async {
                              final m = await _pickPayment();
                              if (m != null) setSheet(() => _paymentMode = m);
                            })),
                            const SizedBox(width: 8),
                            Expanded(child: RidePillChip(
                              icon: Icons.local_offer_outlined,
                              label: _couponDiscount > 0 ? '−₹$_couponDiscount' : 'Coupon'.tr,
                              labelColor: _couponDiscount > 0
                                  ? (Theme.of(context).brightness == Brightness.dark ? Colors.green[300] : Colors.green[700])
                                  : null,
                              onTap: () async {
                                await _pickCoupon(selectedVehicleData);
                                setSheet(() {});
                              },
                            )),
                            const SizedBox(width: 8),
                            Expanded(child: RidePillChip(icon: _bookingFor.isOther ? Icons.people_alt_outlined : Icons.person_outline,
                                label: _bookingFor.isOther ? 'For {name}'.trf({'name': _bookingFor.label}) : 'Myself'.tr, onTap: () async {
                              final who = await showBookingForSheet(context, current: _bookingFor,
                                  riderPhone: riderPhoneOf(context));
                              if (who != null) setSheet(() => _bookingFor = who);
                            })),
                          ]);
                        }),
                      ],
                    ),
                  ),
                ),

                // Book button
                PrimaryCtaBar(
                  label: 'Confirm Booking'.tr,
                  onPressed: () {
                    Navigator.pop(context);
                    _confirmOutstation();
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Charge, book once, then track the trip on the live ride screen.
  ///
  /// Outstation is paid before it is booked, as it always has been. What changes
  /// is the failure after payment: the booking error used to be swallowed, so a
  /// rider who had just paid was left on "Finding your driver" for a trip that
  /// did not exist, with nothing to tell support. They are now told plainly,
  /// told not to pay again, and stay on this screen.
  Future<void> _confirmOutstation() async {
    var paidUpfront = false;
    _prepaidProof = null;
    // Set when the booking answers 402 prepaymentRequired: the exact
    // amountDue (fare + tip − coupon) the server needs paid.
    Map<String, dynamic>? needPrepay;
    // Outstation is paid before it is booked: never take the money of a rider
    // the server will refuse to book. (The server checks again at booking.)
    Map<String, dynamic>? hold;
    try {
      hold = context.read<UserProvider>().hold;
    } catch (_) {/* no provider above this screen */}
    if (hold != null) {
      await showAccountHoldDialog(context, (hold['message'] ?? '').toString());
      return;
    }
    num? payable;
    if (_selectedVehicle != null) {
      final selV = _vehicles.firstWhere((v) => v['name'] == _selectedVehicle, orElse: () => <String, dynamic>{});
      final rawFare = ((_tripType == 'Round Trip' ? selV['roundTripFare'] : selV['oneWayFare']) as num?) ?? 0;
      payable = rawFare;
      if (_paymentMode != 'cash' && _couponCode.isNotEmpty) {
        // What is paid now must be exactly what the booking will require
        // (fare + tip − the SERVER's coupon), so ask the server first.
        final p = await _previewCoupon(_couponCode, rawFare);
        if (!mounted) return;
        if (p == null) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Could not check your coupon. Try again, or remove the coupon.'.tr)));
          return;
        }
        final serverPayable = (p['payable'] as num).round();
        final shown = (rawFare - _couponDiscount).clamp(0, rawFare).round();
        if (serverPayable != shown) {
          // The coupon's value changed since it was applied: show the server's
          // figure and let the rider confirm again — never charge a price
          // they did not see.
          setState(() {
            _couponDiscount = p['valid'] == true ? ((p['discount'] as num?) ?? 0).round() : 0;
            if (p['valid'] != true) _couponCode = '';
          });
          final why = (p['reason'] ?? '').toString();
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(p['valid'] == true
                ? 'Your coupon now takes ₹{d} off — you pay ₹{p}. Tap confirm again.'.trf({'d': _couponDiscount, 'p': serverPayable})
                : why.isNotEmpty
                    ? 'Coupon not applied: {why}. You pay ₹{p}. Tap confirm again.'.trf({'why': why, 'p': serverPayable})
                    : 'Coupon not applied. You pay ₹{p}. Tap confirm again.'.trf({'p': serverPayable})),
            duration: const Duration(seconds: 6),
          ));
          return;
        }
        payable = serverPayable;
      }
    }
    // At most one more try, at the server's exact amountDue.
    for (var attempt = 0; attempt < 2; attempt++) {
      if (payable != null) {
        // Wallet: debited now, no ride id (the booking links it). Online: a
        // Razorpay order with purpose 'outstation_prepay', whose proof goes
        // with the booking. The server checks it covers fare + tip − ITS
        // coupon, and answers 402 prepaymentRequired {amountDue} (refunding a
        // short payment) if not.
        final paid = await PaymentService.prepayOutstation(context, method: _paymentMode, amount: payable);
        if (!mounted || !paid.success) return;
        paidUpfront = _paymentMode != 'cash' && payable > 0;
        // Sent with the booking so the server can tie this payment to the ride
        // (and refund it if no driver is ever found). Wallet needs nothing: the
        // server finds the rider's own debit itself.
        _prepaidProof = paid.bookingProof;
      }
      needPrepay = null;
      final id = await bookAndTrack(
        context,
        book: _bookOutstationRide,
        // A trip paid before booking is not re-booked by "Try again" (that would
        // need a new payment); the money comes back when no driver is found.
        canRebook: !paidUpfront,
        failureMessage: paidUpfront
            ? (error) => 'Your payment went through, but the trip could not be booked ({error}). Please contact support with this message. Do not pay again.'.trf({'error': error})
            : null,
        onFailed: (res) {
          if (res['code'] == 'prepaymentRequired') needPrepay = res;
        },
      );
      if (id != null || !mounted) return;
      final due = needPrepay?['amountDue'];
      if (attempt > 0 || due is! num || due <= 0 || _paymentMode == 'cash') return;
      final again = await _askPayAmountDue(due, needPrepay?['refunded']);
      if (again != true || !mounted) return;
      payable = due.round();
      _prepaidProof = null;
      paidUpfront = false;
    }
  }

  /// The booking needs [due] paid upfront (402 prepaymentRequired): offer to
  /// pay exactly that. [refunded]: an earlier payment the server put back in
  /// the wallet.
  Future<bool?> _askPayAmountDue(num due, dynamic refunded) => showDialog<bool>(
    context: context,
    builder: (dctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text('Payment needed'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
      content: Text('${'This trip needs ₹{n} paid upfront (fare + tip − coupon).'.trf({'n': due.round()})}'
          '${refunded is num && refunded > 0 ? '\n\n${'Your earlier payment of ₹{n} is back in your Gora wallet.'.trf({'n': refunded.round()})}' : ''}'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dctx, false), child: Text('Not now'.tr)),
        ElevatedButton(
          key: const ValueKey('pay-amount-due'),
          onPressed: () => Navigator.pop(dctx, true),
          style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF0A3CC8), foregroundColor: Colors.white),
          child: Text('Pay ₹{n}'.trf({'n': due.round()})),
        ),
      ],
    ),
  );
}

/// The one-line description under a vehicle's name, from the vehicle type
/// itself — the same wording as the taxi list. It used to come from seat count
/// alone, so every 4-seater (Cab, Prime Sedan) read "Top sedans".
String vehicleTagline(String name, [String? fromAdmin]) {
  // The admin's own tagline for this tier (Vehicle Types page) wins.
  final own = fromAdmin?.trim() ?? '';
  if (own.isNotEmpty) return own;
  final n = name.toLowerCase();
  if (n.contains('bike')) return 'Quick rides';
  if (n.contains('auto')) return 'Affordable';
  if (n.contains('suv')) return 'Spacious';
  if (n.contains('prime') || n.contains('premium') || n.contains('luxury')) return 'Luxury sedan';
  if (n.contains('mini')) return 'Economical';
  return 'Comfortable';
}

/// A vehicle's intercity terms, as one fare estimate states them.
class TripTerms {
  final num kmPerDay;
  final num driverAllowancePerDay;
  final num nightHaltCharge;
  final num extraKmRate;
  const TripTerms({
    this.kmPerDay = 0,
    this.driverAllowancePerDay = 0,
    this.nightHaltCharge = 0,
    this.extraKmRate = 0,
  });
  static const none = TripTerms();
}

/// The terms of one estimate vehicle (POST /fare/estimate, service
/// 'outstation'): kmLimitPerDay, driverAllowance, nightHaltCharge (per night)
/// and extraKmRate (per km). The server sends kmLimitPerDay and
/// driverAllowance already multiplied by the trip's days (breakdown.days), so
/// they are divided back to a day's worth here. Missing, negative or
/// non-numeric values are 0, which hides that line.
TripTerms tripTermsOf(dynamic vehicle) {
  if (vehicle is! Map) return TripTerms.none;
  num v(dynamic x) => x is num && x.isFinite && x > 0 ? x : 0;
  final bk = vehicle['breakdown'];
  final d = bk is Map ? v(bk['days']) : 0;
  final days = d >= 1 ? d : 1;
  // A round trip's minimum km per day (breakdown.minKmPerDay) is the
  // "minimum running per day" when the admin set one.
  final minKm = bk is Map ? v(bk['minKmPerDay']) : 0;
  return TripTerms(
    kmPerDay: minKm > 0 ? minKm : v(vehicle['kmLimitPerDay']) / days,
    driverAllowancePerDay: v(vehicle['driverAllowance']) / days,
    nightHaltCharge: v(vehicle['nightHaltCharge']),
    extraKmRate: v(vehicle['extraKmRate']),
  );
}
