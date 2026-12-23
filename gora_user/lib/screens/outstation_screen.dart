import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import '../config/app_config.dart';
import '../services/api_service.dart';
import '../widgets/booking_for.dart';
import '../widgets/outstation_confirm.dart';
import '../widgets/ride_ui/ride_ui.dart';
import '../l10n/l10n.dart';
import '../services/location_service.dart';
import '../utils/map_markers.dart';
import '../utils/place_names.dart';
import '../services/payment_service.dart';
import '../utils/polyline_utils.dart';
import '../utils/fare_lines.dart';
import '../utils/outstation_prepay.dart';
import '../utils/parking_areas.dart';
import '../utils/ride_booking.dart';
import '../utils/service_fleet.dart';
import '../utils/vehicle_art.dart';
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

  /// Picks a date and then a time, on or after [first]; null when either
  /// picker is closed. Replaceable in tests.
  static Future<DateTime?> Function(BuildContext context, DateTime? initial, DateTime first) pickDateTime =
      _pickDateTime;

  static Future<DateTime?> _pickDateTime(BuildContext context, DateTime? initial, DateTime first) async {
    final firstDay = DateUtils.dateOnly(first);
    final start = initial != null && !initial.isBefore(firstDay) ? initial : first;
    final date = await showDatePicker(context: context, initialDate: start,
        firstDate: firstDay, lastDate: DateTime.now().add(const Duration(days: 365)));
    if (date == null || !context.mounted) return null;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(start));
    if (time == null) return null;
    return DateTime(date.year, date.month, date.day, time.hour, time.minute);
  }

  @override
  State<OutstationScreen> createState() => _OutstationScreenState();
}

class _OutstationScreenState extends State<OutstationScreen>
    with TickerProviderStateMixin, ServiceFleetMixin, WidgetsBindingObserver {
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
  // The airport / station parking areas the trip starts or ends in, outlined
  // on the route map (the fare's inclusions name the charge).
  List<ParkingArea> _parkingAreas = const [];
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
    WidgetsBinding.instance.addObserver(this);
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
          // Shown in the rider's language; sent in English (fromForServer, in the booking).
          setState(() => _fromController.text = addr.isNotEmpty ? addr : 'Pinned location'.tr);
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
    WidgetsBinding.instance.removeObserver(this);
    _searchDebounce?.cancel();
    disposeServiceFleet();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshStalePrices();
  }

  /// Back in the app after a while: a price list older than [kQuoteMaxAge] is
  /// asked for again. Not while a sheet or dialog is open over the list (Confirm
  /// checks the price that sheet shows), nor while a booking is under way.
  void _refreshStalePrices() {
    if (!mounted || !_locationConfirmed || _confirming || _loadingFares) return;
    if (_vehicles.isEmpty || !quoteIsStale(_faresAskedAt)) return;
    if (ModalRoute.of(context)?.isCurrent == false) return;
    _loadOutstationFares();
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
            // The server's own verdict on this code for this trip — the rules
            // /rides/book applies, on the fare it books (the quote less its
            // toll per km and parking). The app no longer works a discount out.
            final booking = _bookingOf(selectedVehicleData);
            final p = await _previewCoupon(code, booking.fare);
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
              // The preview's `payable` leaves out the toll and parking in the
              // quote: what the rider pays is the booking's own figure.
              msg = 'Coupon applied: −₹{d} · you pay ₹{p}'.trf({'d': _couponDiscount, 'p': booking.prepay(couponDiscount: _couponDiscount)});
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
  /// asked. Nothing is redeemed. [fare] is the fare /rides/book checks the
  /// coupon on ([OutstationBooking.fare]), so `payable` holds no toll per km
  /// or parking: [OutstationBooking.prepay] adds them back.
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

  /// The chosen trip type's quote on [v] as /rides/book books it: the fare
  /// the coupon is checked on, and the toll per km and parking kept apart.
  OutstationBooking _bookingOf(Map v) {
    final rt = _tripType == 'Round Trip';
    final quoted = ((rt ? v['roundTripFare'] : v['oneWayFare']) as num?) ?? 0;
    return OutstationBooking.of(quoted,
        toll: ((rt ? v['rtToll'] : v['owToll']) as num?) ?? 0,
        parking: ((rt ? v['rtParking'] : v['owParking']) as num?) ?? 0);
  }

  String _fmtDateShort(DateTime d) {
    const m = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${d.day} ${m[d.month - 1].tr}, ${_fmtTime(d)}';
  }

  // Ola-style "Schedule trip" drawer (separate sheet) — Leave on / Return by.
  //
  // The sheet edits COPIES of the dates. Only Confirm makes them the trip's
  // dates, and prices the trip on them; swiped away (or Back), nothing
  // changes. A pick used to land on the trip at once while the prices stayed
  // those of the old dates: swiped down, a 3-day round trip went on to be
  // booked on a 1-day quote, and the other days' km were billed as extra km.
  Future<void> _showScheduleDrawer() async {
    final isRT = _tripType == 'Round Trip';
    DateTime? dep = _departureDateTime;
    DateTime? ret = isRT ? _returnDateTime : null;
    String? problem;
    final confirmed = await showModalBottomSheet<bool>(
      context: context, isScrollControlled: true, backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        Widget pickRow(String label, DateTime? dt, bool isReturn) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: PickerPill(
            key: ValueKey(isReturn ? 'schedule-return' : 'schedule-leave'),
            icon: isReturn ? Icons.event_repeat : Icons.event_outlined,
            label: label,
            value: dt != null ? _fmtDateShort(dt) : 'Select date & time'.tr,
            placeholder: dt == null,
            onTap: () async {
              // A return is never before the day the trip leaves.
              final first = isReturn ? (dep ?? DateTime.now()) : DateTime.now();
              final picked = await OutstationScreen.pickDateTime(ctx, dt, first);
              if (picked == null || !ctx.mounted) return;
              setSheet(() {
                if (isReturn) {
                  ret = picked;
                } else {
                  dep = picked;
                }
                problem = null;
              });
            },
          ),
        );
        final days = isRT ? roundTripDaysOf(dep, ret) : null;
        return Padding(
          padding: EdgeInsets.only(left: 16, right: 16, top: 10, bottom: MediaQuery.of(ctx).viewInsets.bottom + 16 + MediaQuery.of(ctx).viewPadding.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SheetHandle(bottom: 14),
            Text(isRT ? 'Schedule round trip'.tr : 'Schedule trip'.tr, style: RideUi.title(ctx, size: 22)),
            const SizedBox(height: 16),
            pickRow('Leave on'.tr, dep, false),
            if (isRT) pickRow('Return by'.tr, ret, true),
            // How many days the round trip is priced for, before it is confirmed.
            if (days != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: NoticeRow(roundTripDaysLine(days), key: const ValueKey('schedule-days'),
                    icon: Icons.date_range_outlined),
              ),
            if (problem != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: NoticeRow(problem!, key: const ValueKey('schedule-problem'),
                    icon: Icons.error_outline, tone: NoticeTone.warning),
              ),
            const SizedBox(height: 6),
            PrimaryRideButton(
              key: const ValueKey('schedule-confirm'),
              label: 'Confirm'.tr,
              onPressed: () {
                final p = scheduleProblem(dep, ret, roundTrip: isRT);
                if (p != null) {
                  setSheet(() => problem = p);
                  return;
                }
                Navigator.pop(ctx, true);
              },
            ),
          ]),
        );
      }),
    );
    if (confirmed != true || !mounted) return;
    _applySchedule(dep, isRT ? ret : _returnDateTime);
  }

  /// The dates the rider confirmed become the trip's, and it is priced on them.
  void _applySchedule(DateTime? dep, DateTime? ret) {
    String date(DateTime d) => '${d.day}/${d.month}/${d.year}';
    String time(DateTime d) => TimeOfDay.fromDateTime(d).format(context);
    setState(() {
      _departureDateTime = dep;
      _departureDateController.text = dep == null ? '' : date(dep);
      _departureTimeController.text = dep == null ? '' : time(dep);
      _returnDateTime = ret;
      _returnDateController.text = ret == null ? '' : date(ret);
      _returnTimeController.text = ret == null ? '' : time(ret);
    });
    if (_fromLat != null && _toLat != null) _loadOutstationFares();
  }

  /// The "Booking for" row: when the trip leaves, and a round trip's return
  /// with its days ("12 Dec, 9:00 AM — 14 Dec, 6:00 PM · 3 days").
  String _scheduleSummary() {
    final dep = _departureDateTime;
    if (dep == null) return 'now'.tr;
    final ret = _tripType == 'Round Trip' ? _returnDateTime : null;
    if (ret == null) return _fmtDateShort(dep);
    final days = roundTripDaysOf(dep, ret);
    final n = days == null ? '' : ' · ${days == 1 ? '1 day'.tr : '{n} days'.trf({'n': days})}';
    return '${_fmtDateShort(dep)}  —  ${_fmtDateShort(ret)}$n';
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
  // Which fare load is the latest: an older answer (dates changed meanwhile)
  // never replaces a newer one.
  int _fareSeq = 0;

  /// The schedule as one comparable string. Each round-trip price keeps the
  /// one it was quoted on (`rtSchedule`): a round trip is priced on its days,
  /// and the dates booked must be the dates quoted.
  String get _scheduleKey =>
      '${_departureDateTime?.toIso8601String() ?? ''}|${_returnDateTime?.toIso8601String() ?? ''}';

  /// When the price list on show was asked for (see [kQuoteMaxAge]).
  DateTime? _faresAskedAt;

  /// The chosen vehicle, while the list still offers it with a fare for the
  /// trip type on show; null otherwise (nothing to book: Book Trip is off).
  Map<String, dynamic>? get _selectedVehicleData {
    final sel = _selectedVehicle;
    if (sel == null) return null;
    return _vehicles.where((v) => v['name'] == sel && _hasFare(v)).firstOrNull;
  }

  bool _hasFare(Map v) {
    final fare = _tripType == 'Round Trip' ? v['roundTripFare'] : v['oneWayFare'];
    return fare is num && fare > 0;
  }

  /// After the list or the trip type changes: the pick stays only while it is
  /// still offered with a fare (a reload can drop it — "not available", a zone
  /// that does not price it, a fare of 0); otherwise the rider picks again.
  void _keepSelectionValid() {
    if (_selectedVehicle != null && _selectedVehicleData == null) _selectedVehicle = null;
  }

  Future<void> _loadOutstationFares() async {
    if (_fromLat == null || _fromLng == null || _toLat == null || _toLng == null) return;
    final seq = ++_fareSeq;
    final schedule = _scheduleKey;
    setState(() => _loadingFares = true);

    // Fetch both one-way and round-trip in parallel so user can switch trip type freely
    // (timed from the ask: the server's 20 minutes start when it signs them).
    final askedAt = quoteNow();
    final oneWayF = ApiService.fareEstimate(_estimateBody(roundTrip: false));
    final roundF = ApiService.fareEstimate(_estimateBody(roundTrip: true));

    try {
      // Together, so a failed one-way never leaves the round-trip error unhandled.
      final both = await Future.wait([oneWayF, roundF]);
      if (seq != _fareSeq) return;
      final oneWay = both[0], round = both[1];
      if (oneWay['available'] == false) {
        if (!mounted) return;
        setState(() { _vehicles = []; _loadingFares = false; _keepSelectionValid(); });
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
      if (!mounted || seq != _fareSeq) return;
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

        // The same pickup and drop for both trip types: one-way's areas.
        _parkingAreas = ParkingArea.fromEstimate(oneWay);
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
            // Gora's own picture of the kind: shown with no admin picture, or
            // when it does not load.
            'image': vehicleArtAsset(name) ?? vehicleArtAsset('cab'),
            'networkImage': raw.isEmpty ? '' : AppConfig.imageUrl(raw),
            'breakdown': bk ?? {},
            'owBreakdown': ow['breakdown'] ?? {},
            'rtBreakdown': rt?['breakdown'] ?? {},
            // The airport / station parking areas charged on each trip type
            // ({name, side, fee}), named in "Things to keep in mind".
            'owParkingLines': ow['parkingLines'],
            'rtParkingLines': rt?['parkingLines'],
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
            // When each was asked for: older than kQuoteMaxAge, it is asked
            // again before anything is paid or booked with it.
            'owQuotedAt': askedAt,
            'rtQuotedAt': askedAt,
            // The dates the round-trip quote was priced on (see _scheduleKey).
            'rtSchedule': schedule,
            // The toll per km and parking inside each quote: booking takes
            // them out of the fare before the coupon (see _bookingOf).
            'owToll': quoteTollOf(ow),
            'rtToll': quoteTollOf(rt ?? ow),
            'owParking': quoteParkingOf(ow),
            'rtParking': quoteParkingOf(rt ?? ow),
          };
        }).toList();
        _faresAskedAt = askedAt;
        _keepSelectionValid();
        _loadingFares = false;
      });
      _fitMapToRoute();
    } catch (_) {
      if (!mounted || seq != _fareSeq) return;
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

  /// A payment taken for this trip that no booking has used yet: the booking
  /// got no answer (the rider tapped Cancel on "Could not confirm your
  /// booking"), or was refused without the money being given back. The next
  /// Confirm books with it — same proof, same clientRequestId, so a booking
  /// that did reach the server comes back as that ride — instead of taking a
  /// second payment. Dropped once a booking succeeds, or the server says the
  /// money went back to the wallet (refunded) or asks for a new payment (402).
  KeptPrepayment? _keptPrepay;

  /// The kept payment, for tests.
  @visibleForTesting
  KeptPrepayment? get keptPrepayment => _keptPrepay;

  /// The vehicle picked on the list, for tests.
  @visibleForTesting
  String? get selectedVehicle => _selectedVehicle;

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

  /// Asks /fare/estimate again for [v] on the trip type ([isRoundTrip]) with
  /// exactly what is booked, and puts the answer on it: fare, price, signed
  /// token, breakdown, toll, parking, when it was asked (and a round trip's
  /// dates). Returns the new fare, or null when there is none (no connection,
  /// or the vehicle is no longer offered) — [v] is then left as it was.
  Future<num?> _requote(Map<String, dynamic> v, bool isRoundTrip) async {
    final schedule = _scheduleKey;
    final askedAt = quoteNow();
    final q = await freshQuoteFor(_estimateBody(roundTrip: isRoundTrip), v['name'] as String?);
    final fare = q?['fare'];
    if (q == null || fare is! num || fare <= 0) return null;
    v[isRoundTrip ? 'rtQuoteToken' : 'owQuoteToken'] = q['quoteToken'];
    v[isRoundTrip ? 'roundTripFare' : 'oneWayFare'] = fare;
    v[isRoundTrip ? 'roundTripPrice' : 'oneWayPrice'] = '₹$fare';
    if (q['breakdown'] is Map) {
      v['breakdown'] = q['breakdown'];
      v[isRoundTrip ? 'rtBreakdown' : 'owBreakdown'] = q['breakdown'];
    }
    v[isRoundTrip ? 'rtToll' : 'owToll'] = quoteTollOf(q);
    v[isRoundTrip ? 'rtParking' : 'owParking'] = quoteParkingOf(q);
    v[isRoundTrip ? 'rtQuotedAt' : 'owQuotedAt'] = askedAt;
    if (isRoundTrip) v['rtSchedule'] = schedule;
    // The list and the booking sheet show the new figure (not after the
    // screen is gone: "Try again" books from the live ride screen).
    if (mounted) setState(() {});
    return fare;
  }

  /// Books the outstation trip and returns the server's answer; [bookAndTrack]
  /// reports a failure and opens the live ride screen on success.
  Future<Map<String, dynamic>> _bookOutstationRide(String clientRequestId, bool freshQuote) async {
    final selVehicle = _selectedVehicleData;
    if (_fromLat == null || _toLat == null || selVehicle == null) {
      return {'error': 'Choose where from, where to and a vehicle first'.tr};
    }
    final isRoundTrip = _tripType == 'Round Trip';
    if (isRoundTrip) {
      final problem = scheduleProblem(_departureDateTime, _returnDateTime, roundTrip: true);
      if (problem != null) return {'error': problem};
    }
    // A round trip is priced on its dates: booked on other dates than its
    // quote's (or a "Try again", or a quote older than kQuoteMaxAge, which the
    // server may refuse as expired), it is quoted again first — and a price
    // that is not the one shown is put to the rider ("₹X → ₹Y"), never booked
    // silently.
    final datesMoved = isRoundTrip && selVehicle['rtSchedule'] != _scheduleKey;
    final stale = quoteIsStale(selVehicle[isRoundTrip ? 'rtQuotedAt' : 'owQuotedAt'] as DateTime?);
    if (freshQuote || datesMoved || stale) {
      final shown = (isRoundTrip ? selVehicle['roundTripFare'] : selVehicle['oneWayFare']) as num?;
      final fresh = await _requote(selVehicle, isRoundTrip);
      if (fresh == null) {
        if (datesMoved) return {'error': 'Could not get the fare for your dates. Check your connection and try again.'.tr};
        if (stale) return {'error': 'Could not get the latest fare. Check your connection and try again.'.tr};
      } else if (shown != null && shown > 0 && shown != fresh) {
        return fareChangedAnswer(from: shown, to: fresh);
      }
    }
    // The quoted fare in full: the server validates the coupon (only its code
    // is sent) and takes the discount off.
    num fareNow() => (isRoundTrip ? selVehicle['roundTripFare'] : selVehicle['oneWayFare']) as num? ?? 0;
    // An unnamed home pin: the English placeholder to the server, never its
    // translation (as the rental screen does); the pin is in pickupLat/Lng.
    String fromForServer() => _fromController.text == 'Pinned location'.tr ? 'Pinned location' : _fromController.text;
    Map<String, dynamic> body() => {
        'clientRequestId': clientRequestId,
        'pickupAddress': fromForServer(),
        'dropAddress': _toController.text,
        'pickupLat': _fromLat, 'pickupLng': _fromLng,
        'dropLat': _toLat, 'dropLng': _toLng,
        'service': 'outstation',
        'tripType': isRoundTrip ? 'round_trip' : 'one_way',
        'vehicleType': _selectedVehicle,
        'fare': fareNow(),
        'quoteToken': isRoundTrip ? selVehicle['rtQuoteToken'] : selVehicle['owQuoteToken'],
        'distance': _distanceKm,
        'duration': _durationMin,
        // The towns, not the addresses: these label the trip "Gurugram → Jaipur"
        // on the ride screens, the driver's request and the admin list.
        'cityFrom': cityOf(fromForServer()),
        'cityTo': cityOf(_toController.text),
        'departureAt': _departureDateTime?.toUtc().toIso8601String(),
        'returnAt': isRoundTrip ? _returnDateTime?.toUtc().toIso8601String() : null,
        'numPassengers': _numPassengers,
        'multiStops': _stops,
        'nightHaltCharge': (selVehicle['breakdown'] as Map?)?['nightHalt'] ?? 0,
        'emptyReturnCharge': (selVehicle['breakdown'] as Map?)?['emptyReturn'] ?? 0,
        // A kept payment was made by its own method (wallet / online), whatever
        // the picker shows now: that is the money the booking uses.
        'paymentMode': _keptPrepay?.method ?? _paymentMode,
        if (_couponCode.isNotEmpty) 'couponCode': _couponCode,
        ..._bookingFor.toBody(),
        if (_selectedPrefs.isNotEmpty)
          'preferences': _ridePrefs.map((p) => p.key).where(_selectedPrefs.contains).toList(),
        if (_prepaidProof != null) 'prepaid': _prepaidProof,
      };

    final res = await ApiService.bookRide(body());
    // Refused because its quote expired, with nothing paid for it (a paid
    // trip is refunded by the server and confirmed again from the start):
    // priced again and booked at once when the price is the one shown,
    // otherwise "₹X → ₹Y" first — never a dead "Please refresh" error.
    if (!isQuoteExpiredAnswer(res) || _keptPrepay != null || _prepaidProof != null) return res;
    final shown = fareNow();
    final fresh = await _requote(selVehicle, isRoundTrip);
    if (fresh == null) return {...res, 'error': 'Could not get the latest fare. Check your connection and try again.'.tr};
    if (shown > 0 && shown != fresh) return fareChangedAnswer(from: shown, to: fresh);
    return ApiService.bookRide(body());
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
                  polygons: parkingPolygons(_parkingAreas),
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
                                // Rapido-style: no collapsible "Trip Details" — the one
                                // "Booking for … SELECT" row (opens the schedule drawer),
                                // and the vehicles right under it (2026-12).
                                const SizedBox(height: 10),
                                PickerPill(
                                    key: const ValueKey('booking-for-row'),
                                    icon: Icons.event_outlined,
                                    label: 'Booking for'.tr,
                                    value: _scheduleSummary(),
                                    trailingText: 'SELECT'.tr,
                                    onTap: _showScheduleDrawer,
                                  ),
                                if (_departureDateTime != null && _durationMin > 0)
                                  Padding(padding: const EdgeInsets.only(top: 10), child: NoticeRow(
                                    'Arriving by {time}'.trf({'time': _formatDateTime(_departureDateTime!.add(Duration(minutes: _durationMin)))}),
                                    icon: Icons.flag_outlined,
                                    tone: NoticeTone.success,
                                  )),
                                const SizedBox(height: 4),
                                // A plain heading: the list is always open, and every
                                // vehicle shows (no All / Mini / Sedan / SUV filter, 2026-12).
                                Padding(
                                  key: const ValueKey('select-vehicle-heading'),
                                  padding: const EdgeInsets.only(top: 14, bottom: 12),
                                  child: Text('Select Vehicle'.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: RideUi.title(context, size: 18)),
                                ),
                                if (_showVehicleSelection && _loadingFares && _vehicles.isEmpty)
                                  const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
                                if (_showVehicleSelection)
                                  Column(
                                    children: _vehicles.map((v) => _buildVehicleCard(v)).toList(),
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
              // Only a vehicle the list still offers with a fare can be booked.
              label: _selectedVehicleData == null ? 'Select a vehicle'.tr : 'Book Trip'.tr,
              onPressed: _selectedVehicleData == null ? null : () {
                _showBookingConfirmationDialog();
              },
            ),
        ],
      ),
    );
  }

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
      _keepSelectionValid();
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
    // Round trip: the day's km limit and the extra-km rate under the name
    // (Rapido-style "300 km/day included · extra ₹10/km"), else the tagline.
    final rtLimit = _tripType == 'Round Trip'
        ? roundTripLimitLine(bk['kmLimit'] as num?, bk['days'] as num?, bk['extraKmRate'] as num?)
        : null;
    // Round trip → show the per-km rate; one-way → show the total fare (Ola behaviour)
    final priceLabel = _tripType == 'Round Trip' ? '₹${perKm.toStringAsFixed(0)}/km' : currentPrice.toString();

    return VehicleOptionRow(
      selected: isSelected,
      onTap: () => setState(() => _selectedVehicle = v['name']),
      leading: VehicleThumb(
        networkUrl: img.isNotEmpty ? img : null,
        asset: v['image'] as String?,
        fallbackIcon: (v['icon'] as IconData?) ?? Icons.directions_car,
      ),
      name: v['name'] as String,
      seats: v['capacity'] != null ? '${v['capacity']}' : null,
      subtitle: rtLimit ?? tagline.tr,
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

  /// The fine print under the estimated fare (Ola's outstation sheet has a
  /// list like it): what the fare leaves out, then the trip's own terms — the
  /// same terms as the booking sheet's "Things to keep in mind".
  List<String> _finePrint(Map<String, dynamic> v, Map bk) {
    final rt = _tripType == 'Round Trip';
    final terms = (v[rt ? 'rtTerms' : 'owTerms'] as TripTerms?) ?? TripTerms.none;
    return [
      outstationExclusionsLine(bk),
      for (final t in outstationTermNotes(
        perHour: (bk['perHour'] as num?) ?? 0,
        extraKmRate: (bk['extraKmRate'] as num?) ?? 0,
        driverAllowancePerDay: terms.driverAllowancePerDay,
        nightHaltPerNight: rt ? terms.nightHaltCharge : 0,
        dropCity: cityOf(_toController.text),
      ))
        t.title,
    ];
  }

  // A tap on ⓘ: the vehicle's details, laid out like Ola's outstation sheet —
  // the vehicle and what it is with its picture, three features, "Our fleet",
  // the estimated fare (km and time, what it is made of, the fine print) and
  // Done. Display only.
  void _showCabDetailSheet(Map<String, dynamic> v, Map bk) {
    final rt = _tripType == 'Round Trip';
    final currentPrice = rt ? v['roundTripPrice'] : v['oneWayPrice'];
    final img = (v['networkImage'] as String?) ?? '';
    final name = v['name'] as String? ?? '';
    final cap = int.tryParse('${v['capacity']}') ?? 4;
    final models = FleetCard.modelsOf(v['models']);
    final fleetModels = models.isNotEmpty
        ? models
        : cap >= 6
            ? const ['Ertiga', 'Innova', 'Marazzo']
            : (cap >= 4 ? const ['Swift Dzire', 'Etios', 'Aura'] : const ['WagonR', 'Celerio']);
    // How far and how long: the route one way; a round trip's whole distance
    // as its fare counts it.
    final num totalKm = (bk['totalKm'] as num?) ?? 0;
    final dur = _durationMin >= 60
        ? '{h}h {m}m'.trf({'h': _durationMin ~/ 60, 'm': (_durationMin % 60).toString().padLeft(2, '0')})
        : '{n} min'.trf({'n': _durationMin});
    final String trip = rt
        ? (totalKm > 0 ? '{km} km'.trf({'km': totalKm.toStringAsFixed(0)}) : '')
        : (_distanceKm > 0 ? '{km} km · {dur}'.trf({'km': _distanceKm.toStringAsFixed(0), 'dur': dur}) : '');
    final fine = _finePrint(v, bk);
    showModalBottomSheet(
      context: context, isScrollControlled: true, backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) {
        final dark = Theme.of(ctx).brightness == Brightness.dark;
        Widget line(String label, String value) => Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: Text(label, style: RideUi.caption(ctx, size: 13.5))),
                const SizedBox(width: 8),
                Text(value, style: RideUi.body(ctx, size: 13.5, weight: FontWeight.w600)),
              ]),
            );
        return DraggableScrollableSheet(
          initialChildSize: 0.85, minChildSize: 0.5, maxChildSize: 0.92, expand: false,
          builder: (ctx, sc) => ListView(
            controller: sc,
            padding: EdgeInsets.fromLTRB(20, 10, 20, 20 + MediaQuery.paddingOf(ctx).bottom),
            children: [
              const SheetHandle(bottom: 14),
              // The vehicle and what it is, its picture on the right.
              Row(key: const ValueKey('os-sheet-header'), crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.title(ctx, size: 26)),
                    const SizedBox(height: 4),
                    Text(vehicleTagline(name, v['tagline'] as String?).tr, maxLines: 3, overflow: TextOverflow.ellipsis,
                        style: RideUi.caption(ctx, size: 14).copyWith(height: 1.35)),
                    const SizedBox(height: 2),
                    Text('{n} seats • AC • Outstation'.trf({'n': cap}), maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: RideUi.caption(ctx, size: 13)),
                  ]),
                ),
                const SizedBox(width: 12),
                VehicleHeroTile(
                  networkUrl: img.isNotEmpty ? img : null,
                  asset: v['image'] as String?,
                  fallbackIcon: (v['icon'] as IconData?) ?? Icons.directions_car,
                ),
              ]),
              const SizedBox(height: 18),
              PerkRow(key: const ValueKey('os-perks'), perks: [
                PerkItem(Icons.ac_unit, 'Comfy ride'.tr),
                PerkItem(Icons.account_balance_wallet_outlined, 'Pocket-friendly'.tr),
                PerkItem(Icons.verified_user_outlined, 'Verified driver'.tr),
              ]),
              const SizedBox(height: 20),
              FleetCard(
                tileKey: const ValueKey('os-fleet'),
                name: name,
                networkUrl: img.isNotEmpty ? img : null,
                asset: v['image'] as String?,
                fallbackIcon: (v['icon'] as IconData?) ?? Icons.directions_car,
                models: fleetModels,
              ),
              const SizedBox(height: 20),
              // The estimated fare, what it is made of and its fine print.
              Container(
                key: const ValueKey('os-fare-card'),
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                decoration: BoxDecoration(
                  color: RideUi.surface(ctx),
                  borderRadius: BorderRadius.circular(RideUi.radius),
                  border: Border.all(color: RideUi.divider(ctx)),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    Expanded(child: Text('Estimated fare'.tr, style: RideUi.body(ctx, size: 16, weight: FontWeight.w800))),
                    const SizedBox(width: 8),
                    Text(currentPrice.toString(), key: const ValueKey('os-fare-total'), style: RideUi.title(ctx, size: 18)),
                  ]),
                  if (trip.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(trip, key: const ValueKey('os-fare-trip'), style: RideUi.caption(ctx, size: 13.5)),
                  ],
                  const SizedBox(height: 6),
                  for (final l in _fareLines(v, bk)) line(l.label.tr, _money(l.amount)),
                  const SizedBox(height: 12),
                  Container(height: 1, color: RideUi.divider(ctx)),
                  const SizedBox(height: 8),
                  Column(
                    key: const ValueKey('os-fine-print'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < fine.length; i++)
                        Padding(
                          key: ValueKey('os-fine-$i'),
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(fine[i], style: RideUi.caption(ctx, size: 12.5).copyWith(height: 1.35)),
                        ),
                    ],
                  ),
                ]),
              ),
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const ValueKey('os-inclusions'),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _showInclusionsSheet(bk);
                  },
                  style: TextButton.styleFrom(foregroundColor: RideUi.accent(ctx)),
                  icon: const Icon(Icons.info_outline, size: 16),
                  label: Text('View inclusions & exclusions'.tr),
                ),
              ),
              const SizedBox(height: 6),
              PrimaryRideButton(
                key: const ValueKey('os-sheet-done'),
                label: 'Done'.tr,
                onPressed: () => Navigator.pop(ctx),
                // Ola's black button on light; dark keeps the brand orange.
                color: dark ? null : kBlackCta,
              ),
            ],
          ),
        );
      },
    );
  }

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
    // Airport / station parking set by the admin: inside the fare too.
    final num parking = (bk['parking'] as num?) ?? 0;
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
          if (parking > 0) _incRow(true, 'Airport / station parking ₹{n}'.trf({'n': parking.toStringAsFixed(0)})),
          _incRow(true, 'Pickup & drop at your chosen points'.tr),
          const SizedBox(height: 16),
          Text('Exclusions (pay extra)'.tr, style: RideUi.title(ctx, size: 18)),
          const SizedBox(height: 8),
          if (extraKmRate > 0) _incRow(false, 'Extra distance beyond limit — ₹{n}/km'.trf({'n': extraKmRate.toStringAsFixed(0)})),
          _incRow(false, switch ((toll > 0, parking > 0)) {
            (true, true) => 'Other parking & state permit charges'.tr,
            (true, false) => 'Parking & state permit charges'.tr,
            (false, true) => 'Toll, other parking & state permit charges'.tr,
            (false, false) => 'Toll, parking & state permit charges'.tr,
          }),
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
    final rt = _tripType == 'Round Trip';
    // Tolls, state charges and parking: the same words as the booking sheet's
    // "Things to keep in mind", for the vehicle picked (toll per km and
    // airport / station parking are in its fare).
    final charges = outstationChargeNotes(
      bk: (sel?[rt ? 'rtBreakdown' : 'owBreakdown'] as Map?) ?? const {},
      parkingLines: sel?[rt ? 'rtParkingLines' : 'owParkingLines'],
    );
    String n(num v) => v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);
    return CollapsibleInfo(
      // Re-created per trip type so the list matches the chosen trip.
      key: ValueKey('conditions-$_tripType'),
      title: '{type} conditions'.trf({'type': _tripType.tr}),
      icon: Icons.info_outline,
      children: [
        for (final c in charges) InfoLine(c.icon, c.title, subtitle: c.subtitle),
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

  /// The booking sheet, laid out like Uber's intercity confirm screen: the
  /// vehicle, when the trip leaves (and returns), pick-up → drop-off, the
  /// price breakdown (with "Your charges explained" → inclusions & exclusions
  /// and the coupon taken off), "Things to keep in mind", then payment, coupon,
  /// who is travelling and the button. Display only: what is booked and paid
  /// is unchanged (_confirmOutstation).
  void _showBookingConfirmationDialog() {
    final selectedVehicleData = _selectedVehicleData;
    if (selectedVehicleData == null) {
      // No longer offered (the list reloaded): the rider picks again.
      setState(() => _selectedVehicle = null);
      return;
    }
    final currentPrice = _tripType == 'One Way' ? selectedVehicleData['oneWayPrice'] : selectedVehicleData['roundTripPrice'];
    final rt = _tripType == 'Round Trip';
    // Fare breakdown for the chosen trip type → drives the breakdown + notes
    final Map cbk = (rt ? selectedVehicleData['rtBreakdown'] : selectedVehicleData['owBreakdown']) as Map? ?? {};
    final num cPerHour = (cbk['perHour'] as num?) ?? 0;
    // Per day / per night, as the notes word them (the breakdown holds the
    // trip's totals) — the same terms as the trip conditions.
    final cTerms = (selectedVehicleData[rt ? 'rtTerms' : 'owTerms'] as TripTerms?) ?? TripTerms.none;
    final num cDriverAllow = cTerms.driverAllowancePerDay;
    final num cNightHalt = rt ? cTerms.nightHaltCharge : 0;
    final num cExtraKm = (cbk['extraKmRate'] as num?) ?? 0;
    final String cityTo = cityOf(_toController.text);
    // Things to keep in mind: what the fare leaves out (or already has), then
    // the trip's own terms (all values come from admin zone pricing).
    final notes = [
      ...outstationChargeNotes(bk: cbk, parkingLines: selectedVehicleData[rt ? 'rtParkingLines' : 'owParkingLines']),
      ...outstationTermNotes(
        perHour: cPerHour,
        extraKmRate: cExtraKm,
        driverAllowancePerDay: cDriverAllow,
        nightHaltPerNight: cNightHalt,
        dropCity: cityTo,
      ),
    ];
    final img = (selectedVehicleData['networkImage'] as String?) ?? '';
    final dur = _durationMin >= 60 ? '{h}h {m}m'.trf({'h': _durationMin ~/ 60, 'm': (_durationMin % 60).toString().padLeft(2, '0')}) : '{n} min'.trf({'n': _durationMin});

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) {
        final dark = Theme.of(context).brightness == Brightness.dark;
        return RideSheetContainer(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.92),
            // Rebuilt when the payment, coupon or rider changes: the price
            // breakdown shows the coupon taken off.
            child: StatefulBuilder(builder: (context, setSheet) {
              // What the rider pays: the booking's own figure (the coupon off
              // the fare without its toll and parking), as _confirmOutstation
              // works it out.
              final total = _bookingOf(selectedVehicleData).prepay(couponDiscount: _couponDiscount);
              final payLabel = _paymentMode == 'online' ? 'Online'.tr : (_paymentMode == 'wallet' ? 'Wallet'.tr : 'Cash'.tr);
              final payIcon = _paymentMode == 'online' ? Icons.credit_card : (_paymentMode == 'wallet' ? Icons.account_balance_wallet_outlined : Icons.payments_outlined);
              final green = dark ? Colors.green[300] : Colors.green[700];
              return Column(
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
                              asset: selectedVehicleData['image'] as String?,
                              fallbackIcon: Icons.directions_car,
                              size: 48,
                            ),
                            name: _selectedVehicle!,
                            caption: '{type} • {n} seats'.trf({'type': (selectedVehicleData['type'] ?? '').toString().tr, 'n': selectedVehicleData['capacity']}),
                            price: currentPrice,
                          ),
                          const SizedBox(height: 6),
                          // When: leave now or at the chosen time; a round trip's return.
                          ScheduleLine(
                            key: const ValueKey('os-leave'),
                            Icons.event_outlined,
                            _departureDateTime == null
                                ? 'Leave now'.tr
                                : 'Leave {when}'.trf({'when': _fmtDateShort(_departureDateTime!)}),
                            subtitle: _departureDateTime != null && _durationMin > 0
                                ? 'Reach destination by ~{time}'.trf({'time': _fmtTime(_departureDateTime!.add(Duration(minutes: _durationMin)))})
                                : '',
                          ),
                          if (rt)
                            ScheduleLine(
                              key: const ValueKey('os-return'),
                              Icons.event_repeat,
                              _returnDateTime == null
                                  ? '${'Return'.tr} · ${'Select date'.tr}'
                                  : 'Return {when}'.trf({'when': _fmtDateShort(_returnDateTime!)}),
                              // The days the round trip is priced and booked for.
                              subtitle: switch (roundTripDaysOf(_departureDateTime, _returnDateTime)) {
                                final int d => roundTripDaysLine(d),
                                null => '',
                              },
                            ),
                          const RideDivider(vertical: 6),
                          const SizedBox(height: 8),
                          // Pick-up → (stops) → drop-off
                          LabeledRoute(
                            pickup: _fromController.text.isEmpty ? 'Current Location'.tr : _fromController.text,
                            stops: [for (final s in _stops) (s['address'] as String?) ?? 'Stop'.tr],
                            drop: _toController.text.isEmpty ? 'Select destination'.tr : _toController.text,
                          ),
                          const SizedBox(height: 10),
                          Row(children: [
                            Icon(Icons.route, size: 16, color: RideUi.muted(context)),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text('{km} km · {dur}'.trf({'km': _distanceKm.toStringAsFixed(0), 'dur': dur}),
                                  key: const ValueKey('os-distance'), style: RideUi.caption(context, size: 13)),
                            ),
                          ]),

                          // ── Price breakdown ──
                          const SizedBox(height: 22),
                          Text('Price breakdown'.tr, style: RideUi.title(context, size: 20)),
                          const SizedBox(height: 4),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: InkWell(
                              key: const ValueKey('charges-explained'),
                              onTap: () => _showInclusionsSheet(cbk),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 6),
                                child: Row(mainAxisSize: MainAxisSize.min, children: [
                                  Flexible(
                                    child: Text('Your charges explained'.tr,
                                        style: RideUi.body(context, size: 14, weight: FontWeight.w600)
                                            .copyWith(decoration: TextDecoration.underline)),
                                  ),
                                  const SizedBox(width: 4),
                                  Icon(Icons.info, size: 16, color: RideUi.ink(context)),
                                ]),
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          ..._fareLines(selectedVehicleData, cbk).map((l) => _bkRow(context, l.label.tr, _money(l.amount))),
                          if (_couponDiscount > 0)
                            SummaryRow('Coupon'.tr, _money(-_couponDiscount), key: const ValueKey('price-coupon'), valueColor: green),
                          const RideDivider(vertical: 6),
                          SummaryRow('Total price'.tr, _money(total), key: const ValueKey('price-total'), bold: true),

                          // ── Things to keep in mind ──
                          const SizedBox(height: 22),
                          ThingsToKeepInMind(key: const ValueKey('keep-in-mind'), items: notes),
                          const SizedBox(height: 12),
                          // Payment · Coupon · Who's travelling
                          Row(children: [
                            Expanded(child: RidePillChip(icon: payIcon, label: payLabel, onTap: () async {
                              final m = await _pickPayment();
                              if (m != null) setSheet(() => _paymentMode = m);
                            })),
                            const SizedBox(width: 8),
                            Expanded(child: RidePillChip(
                              icon: Icons.local_offer_outlined,
                              label: _couponDiscount > 0 ? '−₹$_couponDiscount' : 'Coupon'.tr,
                              labelColor: _couponDiscount > 0 ? green : null,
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
                          ]),
                        ],
                      ),
                    ),
                  ),

                  // Book button: Uber's black on light; dark keeps the brand orange.
                  PrimaryCtaBar(
                    key: const ValueKey('os-book'),
                    label: 'Confirm Booking'.tr,
                    color: dark ? null : kBlackCta,
                    onPressed: () {
                      // The price on this sheet is the one the rider confirms:
                      // nothing is paid or booked at another without asking.
                      final shown = (rt ? selectedVehicleData['roundTripFare'] : selectedVehicleData['oneWayFare']) as num?;
                      Navigator.pop(context);
                      _confirmOutstation(shownFare: shown);
                    },
                  ),
                ],
              );
            }),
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
  // Confirm is running (coupon check, payment, booking): a second tap is
  // ignored. A wallet payment can take up to 20 s on a slow link, and each
  // tap used to start another one.
  bool _confirming = false;

  /// [shownFare]: the fare on the booking sheet the rider confirmed.
  Future<void> _confirmOutstation({num? shownFare}) async {
    if (_confirming) return;
    _confirming = true;
    try {
      await _confirmOutstationOnce(shownFare);
    } finally {
      _confirming = false;
    }
  }

  /// Before anything is paid or booked — a kept payment used again too: the
  /// chosen vehicle's quote is asked for again when it is older than
  /// [kQuoteMaxAge] (the server refuses it at 20 minutes, after the money has
  /// been taken), and a fare that is not [shownFare] (the price the rider
  /// confirmed) is put to them as "₹X → ₹Y" first. False: nothing may be paid
  /// or booked now (the rider has been told why).
  Future<bool> _quoteReadyToBook(num? shownFare) async {
    final v = _selectedVehicleData;
    if (v == null) {
      setState(() => _selectedVehicle = null);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Choose where from, where to and a vehicle first'.tr)));
      return false;
    }
    final rt = _tripType == 'Round Trip';
    var fare = (rt ? v['roundTripFare'] : v['oneWayFare']) as num?;
    if (quoteIsStale(v[rt ? 'rtQuotedAt' : 'owQuotedAt'] as DateTime?)) {
      final fresh = await underBookingSpinner(context, () => _requote(v, rt));
      if (!mounted) return false;
      if (fresh == null) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          key: const ValueKey('os-quote-refresh-failed'),
          content: Text('Could not get the latest fare. Check your connection and try again.'.tr),
          duration: const Duration(seconds: 6),
        ));
        return false;
      }
      fare = fresh;
    }
    final shown = shownFare ?? fare;
    if (fare != null && shown != null && shown > 0 && fare != shown) {
      final go = await confirmFareChange(context, from: shown, to: fare);
      return go && mounted;
    }
    return true;
  }

  /// Runs [pay] under a "Paying from your Gora wallet…" spinner the rider
  /// cannot dismiss — for the wallet, which has no checkout screen of its own.
  Future<PaymentResult> _payWithSpinner(Future<PaymentResult> Function() pay) async {
    if (_paymentMode != 'wallet') return pay();
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (dctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          key: const ValueKey('os-paying'),
          content: Row(children: [
            const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5)),
            const SizedBox(width: 16),
            Expanded(child: Text('Paying from your Gora wallet…'.tr)),
          ]),
        ),
      ),
    );
    final nav = Navigator.of(context);
    nav.push(route);
    try {
      return await pay();
    } finally {
      if (route.isActive) nav.removeRoute(route);
    }
  }

  Future<void> _confirmOutstationOnce(num? shownFare) async {
    var paidUpfront = false;
    // A payment already taken for this trip (see [_keptPrepay]) is used again:
    // never a second charge for one trip.
    var kept = _keptPrepay;
    _prepaidProof = kept?.proof;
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
    // A round trip is paid and booked on the dates its price was quoted on.
    // Dates not valid, or changed since the price (a trip-type switch clears
    // the return): nothing is paid or booked — priced again, then the rider
    // confirms the new figure.
    if (kept == null && _tripType == 'Round Trip' && _selectedVehicle != null) {
      final problem = scheduleProblem(_departureDateTime, _returnDateTime, roundTrip: true);
      final selV = _vehicles.firstWhere((v) => v['name'] == _selectedVehicle, orElse: () => <String, dynamic>{});
      if (problem != null || selV['rtSchedule'] != _scheduleKey) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          key: const ValueKey('os-dates-repriced'),
          content: Text(problem ?? 'Prices updated for your dates. Check the fare and confirm again.'.tr),
          duration: const Duration(seconds: 6),
        ));
        if (problem == null) await _loadOutstationFares();
        return;
      }
    }
    if (!mounted || !await _quoteReadyToBook(shownFare) || !mounted) return;
    num? payable;
    if (kept == null && _selectedVehicle != null) {
      final selV = _vehicles.firstWhere((v) => v['name'] == _selectedVehicle, orElse: () => <String, dynamic>{});
      // What is paid now must be exactly what the booking will require
      // (utils/outstation_prepay.dart: the quote less its toll per km and
      // parking is the fare; fare + tip − the SERVER's coupon on that fare,
      // with the toll and parking added back).
      final booking = _bookingOf(selV);
      payable = booking.prepay();
      if (_paymentMode != 'cash' && _couponCode.isNotEmpty) {
        // The coupon is the server's, on the fare it books: ask it first.
        final p = await _previewCoupon(_couponCode, booking.fare);
        if (!mounted) return;
        if (p == null) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Could not check your coupon. Try again, or remove the coupon.'.tr)));
          return;
        }
        final serverPayable = booking.prepay(
            couponDiscount: p['valid'] == true ? ((p['discount'] as num?) ?? 0).round() : 0);
        final shown = booking.prepay(couponDiscount: _couponDiscount);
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
      if (kept != null) {
        paidUpfront = true;
      } else if (payable != null) {
        // Wallet: debited now, no ride id (the booking links it). Online: a
        // Razorpay order with purpose 'outstation_prepay', whose proof goes
        // with the booking. The server checks it covers fare + tip − ITS
        // coupon, and answers 402 prepaymentRequired {amountDue} (refunding a
        // short payment) if not.
        final amount = payable;
        final paid = await _payWithSpinner(
            () => PaymentService.prepayOutstation(context, method: _paymentMode, amount: amount));
        if (!mounted || !paid.success) return;
        paidUpfront = _paymentMode != 'cash' && payable > 0;
        // Sent with the booking so the server can tie this payment to the ride
        // (and refund it if no driver is ever found). Wallet needs nothing: the
        // server finds the rider's own debit itself.
        _prepaidProof = paid.bookingProof;
        if (paidUpfront) {
          kept = _keptPrepay = KeptPrepayment(
            method: _paymentMode,
            amount: payable,
            proof: paid.bookingProof,
            clientRequestId: newClientRequestId(),
          );
        }
      }
      needPrepay = null;
      var refunded = false;
      final id = await bookAndTrack(
        context,
        book: _bookOutstationRide,
        // The kept payment's own id: a booking that reached the server last
        // time comes back as that ride (duplicate), never as a second one.
        clientRequestId: kept?.clientRequestId,
        // A trip paid before booking is not re-booked by "Try again" (that would
        // need a new payment); the money comes back when no driver is found.
        canRebook: !paidUpfront,
        failureMessage: paidUpfront
            ? (error) => 'Your payment went through, but the trip could not be booked ({error}). Do not pay again: tap Confirm to book with the same payment, or contact support.'.trf({'error': error})
            : null,
        onFailed: (res) {
          if (res['code'] == 'prepaymentRequired') needPrepay = res;
          final r = res['refunded'];
          if (r is num && r > 0) refunded = true;
          // Dropped at once (before any dialog the refusal opens): that
          // payment is back in the wallet, or a new one is needed.
          if (refunded || needPrepay != null) _keptPrepay = null;
        },
      );
      if (id != null) {
        // Booked (or an existing ride opened): the payment is the ride's now.
        _keptPrepay = null;
        _prepaidProof = null;
        return;
      }
      // The server gave the money back to the wallet, or wants a new payment:
      // nothing is left to book with.
      if (refunded || needPrepay != null) {
        _keptPrepay = null;
        kept = null;
      }
      if (!mounted) return;
      final due = needPrepay?['amountDue'];
      if (attempt > 0 || due is! num || due <= 0 || _paymentMode == 'cash') return;
      final again = await _askPayAmountDue(due, needPrepay?['refunded']);
      if (again != true || !mounted) return;
      payable = due.round();
      _prepaidProof = null;
      paidUpfront = false;
      _keptPrepay = null;
      kept = null;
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

/// A payment taken before booking an outstation trip, kept until a booking
/// uses it (see the outstation screen's Confirm).
class KeptPrepayment {
  /// 'wallet' or 'online': how it was paid, and so the booking's paymentMode.
  final String method;

  /// What was paid (the server checks it covers the booking).
  final num amount;

  /// The Razorpay proof sent as `prepaid` (online); null for the wallet, whose
  /// debit the server finds itself.
  final Map<String, String>? proof;

  /// The booking id sent with every booking that uses this payment.
  final String clientRequestId;

  const KeptPrepayment({required this.method, required this.amount, required this.proof, required this.clientRequestId});
}

/// A round trip's included km per day and the extra-km rate, from the quote's
/// breakdown: [kmLimit] is the whole trip's limit (km per day × [days]).
/// "300 km/day included · extra ₹10/km"; null when the zone sets no limit.
String? roundTripLimitLine(num? kmLimit, num? days, num? extraKmRate) {
  final limit = kmLimit ?? 0;
  if (limit <= 0) return null;
  final d = (days ?? 1) > 0 ? days! : 1;
  final perDay = (limit / d).round();
  final extra = extraKmRate ?? 0;
  return extra > 0
      ? '{km} km/day included · extra ₹{n}/km'.trf({'km': perDay, 'n': extra.toStringAsFixed(0)})
      : '{km} km/day included'.trf({'km': perDay});
}

/// The most days a round trip is priced for (goraadmin lib/round-trip MAX_RT_DAYS).
const int kMaxRoundTripDays = 30;

/// A round trip's days, counted as the server counts them
/// (goraadmin lib/round-trip roundTripDays): the calendar days in India from
/// the day it leaves to the day it returns, both included, at most
/// [kMaxRoundTripDays]. Null without both dates or with a return that is not
/// after the departure.
int? roundTripDaysOf(DateTime? departure, DateTime? ret) {
  if (departure == null || ret == null || !ret.isAfter(departure)) return null;
  const ist = Duration(minutes: 330);
  int day(DateTime d) => d.toUtc().add(ist).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
  final n = day(ret) - day(departure) + 1;
  return n < 1 ? 1 : (n > kMaxRoundTripDays ? kMaxRoundTripDays : n);
}

/// "Round trip of 3 days" — how the schedule and the trip summary say it.
String roundTripDaysLine(int days) =>
    days == 1 ? 'Round trip of 1 day'.tr : 'Round trip of {n} days'.trf({'n': days});

/// Why the schedule cannot be confirmed as it is, or null. A round trip's
/// days come from both dates, so a return needs a departure (the quote and
/// the booking are then priced on the same days), after it, within
/// [kMaxRoundTripDays].
String? scheduleProblem(DateTime? departure, DateTime? ret, {required bool roundTrip}) {
  if (!roundTrip || ret == null) return null;
  if (departure == null) return 'Choose when you leave as well'.tr;
  if (!ret.isAfter(departure)) return 'The return must be after you leave'.tr;
  const ist = Duration(minutes: 330);
  int day(DateTime d) => d.toUtc().add(ist).millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
  if (day(ret) - day(departure) + 1 > kMaxRoundTripDays) {
    return 'A round trip can be at most {n} days'.trf({'n': kMaxRoundTripDays});
  }
  return null;
}
