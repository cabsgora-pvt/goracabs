import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import '../config/app_config.dart';
import '../l10n/l10n.dart';
import '../services/api_service.dart';
import '../services/location_service.dart';
import '../utils/net_errors.dart';
import '../utils/ride_booking.dart';
import '../widgets/booking_for.dart';
import '../widgets/hire_extras.dart';
import '../widgets/payment_coupon_bar.dart';
import '../widgets/ride_ui/ride_ui.dart';
import '../utils/map_start.dart';
import '../utils/map_styles.dart';

// Hire a Driver — customer's own car, priced by hours (pickup time → drop time).
class HireDriverScreen extends StatefulWidget {
  /// Start and end of the hire, when already known (a repeat booking, a test).
  final DateTime? initialStartAt;
  final DateTime? initialEndAt;
  /// The pickup the rider pinned on the home map (address may be empty: it is
  /// then looked up). Given, it is the pickup — GPS does not replace it.
  final String? initialPickupAddress;
  final double? initialPickupLat, initialPickupLng;
  const HireDriverScreen({super.key, this.initialStartAt, this.initialEndAt,
      this.initialPickupAddress, this.initialPickupLat, this.initialPickupLng});
  @override
  State<HireDriverScreen> createState() => _HireDriverScreenState();
}

class _HireDriverScreenState extends State<HireDriverScreen> with WidgetsBindingObserver {
  final _pickupCtrl = TextEditingController();
  final _dropCtrl = TextEditingController();
  double? _pickupLat, _pickupLng, _dropLat, _dropLng;
  DateTime? _startAt, _endAt;
  String _transmission = 'manual';
  String _tripType = 'one_way';   // one_way | round_trip
  String _paymentMode = 'cash';
  // Who the driver is hired for (the "Booking for" chip).
  BookingFor _bookingFor = const BookingFor.self();
  String _couponCode = '';
  String? _selectedVehicle;
  List<Map<String, dynamic>> _vehicles = [];
  bool _loading = false;
  String? _error;
  bool _errorOffline = false; // the fare load never reached the server
  bool _errorRetry = false;   // the error is a failed load (show Retry), not "not offered here"
  int _faresSeq = 0;
  /// When the prices on show were asked for (see [kQuoteMaxAge]).
  DateTime? _faresAskedAt;
  /// The fare on the confirm sheet the rider tapped "Confirm & Find Driver"
  /// on: the hire is never booked at another without asking ("₹X → ₹Y").
  num? _shownFare;

  // Autocomplete: one Places session per search, _searchSeq drops stale answers.
  List<Map<String, dynamic>> _pickSug = [], _dropSug = [];
  Timer? _debounce;
  final PlacesSession _places = PlacesSession();
  int _searchSeq = 0;
  bool _searching = false, _searchingPickup = true;
  String? _searchProblem;
  String _searched = '';
  // Map picker
  bool _showMap = false, _pickingPickup = true;
  LatLng _center = MapStart.point;
  GoogleMapController? _mapCtrl;
  String _mapAddr = '';
  // The booked hire is tracked on ActiveRideScreen (see _confirmHire), so this
  // screen holds no live ride state.

  /// What the pickup field shows for a pin home had no name for, when the
  /// address lookup finds none either (in the rider's language on screen).
  static const kPinnedLabel = 'Pinned location';

  /// The pickup text as sent to the server: the address, or for an unnamed
  /// pin the English placeholder, never its translation — as the rental
  /// screen does. There is no shared "coordinates as text" helper; the
  /// server has the pin itself in pickupLat / pickupLng, which is what the
  /// captain navigates to.
  String get _pickupForServer =>
      _pickupCtrl.text == kPinnedLabel.tr ? kPinnedLabel : _pickupCtrl.text;

  int get _totalHours {
    if (_startAt == null || _endAt == null) return 0;
    final h = _endAt!.difference(_startAt!).inMinutes / 60;
    return h <= 0 ? 0 : h.ceil();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startAt = widget.initialStartAt;
    _endAt = widget.initialEndAt;
    _initLocation();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel(); _pickupCtrl.dispose(); _dropCtrl.dispose(); super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshStalePrices();
  }

  /// Back in the app after a while: prices older than [kQuoteMaxAge] are asked
  /// for again. Not while the confirm sheet (or anything) is open over the
  /// screen — Confirm checks the price it shows — or a load is under way.
  void _refreshStalePrices() {
    if (!mounted || _loading || _showMap || _vehicles.isEmpty || _totalHours <= 0) return;
    if (!quoteIsStale(_faresAskedAt) || ModalRoute.of(context)?.isCurrent == false) return;
    _loadFares();
  }

  Future<void> _initLocation() async {
    final pinLat = widget.initialPickupLat, pinLng = widget.initialPickupLng;
    if (pinLat != null && pinLng != null) {
      _pickupLat = pinLat; _pickupLng = pinLng;
      _pickupCtrl.text = (widget.initialPickupAddress ?? '').trim();
      // Off initState: the fare load below sets state.
      await Future<void>.value();
      if (!mounted) return;
      if (_pickupCtrl.text.isEmpty) {
        final addr = await ApiService.reverseGeocode(pinLat, pinLng);
        if (!mounted) return;
        if (_pickupLat == pinLat && _pickupLng == pinLng && _pickupCtrl.text.isEmpty) {
          setState(() => _pickupCtrl.text = addr.isNotEmpty ? addr : kPinnedLabel.tr);
        }
      }
      if (mounted && _totalHours > 0) _loadFares();
      return;
    }
    final pos = await LocationService.getCurrentLocation();
    if (pos == null || !mounted) return;
    _pickupLat = pos.latitude; _pickupLng = pos.longitude;
    final addr = await ApiService.reverseGeocode(pos.latitude, pos.longitude);
    if (mounted && addr.isNotEmpty) setState(() => _pickupCtrl.text = addr);
    if (mounted && _totalHours > 0) _loadFares();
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
      final r = await ApiService.placesSearch(q, lat: _pickupLat, lng: _pickupLng, sessionToken: _places.token);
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

  Future<void> _pickSuggestion(Map<String, dynamic> s, {required bool pickup}) async {
    final d = await ApiService.placeDetails(s['placeId'] as String? ?? '', sessionToken: _places.token);
    _places.renew(); // the pick ends this search session
    if (d == null || !mounted) return;
    // placeDetails returns numeric lat/lng or null, never an error map.
    final lat = ApiService.toDoubleOrNull(d['lat']), lng = ApiService.toDoubleOrNull(d['lng']);
    if (lat == null || lng == null) return;
    setState(() {
      if (pickup) { _pickupLat = lat; _pickupLng = lng; _pickupCtrl.text = '${d['address'] ?? ''}'; _pickSug = []; }
      else { _dropLat = lat; _dropLng = lng; _dropCtrl.text = '${d['address'] ?? ''}'; _dropSug = []; }
      _searched = ''; _searchProblem = null;
    });
    // Hire pricing is per zone: a new pickup can change it.
    if (pickup && _totalHours > 0) _loadFares();
  }

  /// Hire prices for the pickup and hours. [_faresSeq] keeps an older,
  /// slower answer (the rider changed the time or trip type meanwhile) from
  /// replacing a newer one; every setState checks mounted.
  Future<void> _loadFares() async {
    if (!mounted) return;
    final seq = ++_faresSeq;
    if (_pickupLat == null || _totalHours <= 0) {
      setState(() { _vehicles = []; _loading = false; _error = null; _errorOffline = false; });
      return;
    }
    setState(() { _loading = true; _error = null; _errorOffline = false; });
    // Timed from the ask: the server's 20 minutes start when it signs them.
    final askedAt = quoteNow();
    try {
      final res = await ApiService.fareEstimate(_estimateBody());
      if (!mounted || seq != _faresSeq) return;
      if (res['available'] != true) {
        // An error answer (offline page, 5xx) is not "not available here".
        final failed = res['error'] != null && res['available'] == null;
        final f = classifyResponse(res);
        setState(() {
          _loading = false;
          _vehicles = [];
          _errorOffline = failed && f == LoadFailure.offline;
          _errorRetry = failed;
          _error = failed ? loadFailureMessage(f, what: 'hire prices') : (res['message'] ?? 'Not available'.tr).toString();
        });
        return;
      }
      setState(() {
        // The surge reason ("Rain") is the estimate's, shown with each surged vehicle's chip.
        final reason = surgeReasonOf(res);
        // Each quote keeps when it was asked for: older than kQuoteMaxAge, it
        // is asked again before the hire is booked with it.
        _vehicles = ((res['vehicles'] as List?) ?? [])
            .map((v) => {...Map<String, dynamic>.from(v as Map), 'surgeReason': reason, 'quotedAt': askedAt})
            .where((v) => v['fare'] is! num || (v['fare'] as num) > 0).toList();
        _faresAskedAt = askedAt;
        // A pick the new list no longer offers is not kept (nothing to book).
        if (!_vehicles.any((v) => v['name'] == _selectedVehicle)) _selectedVehicle = null;
        _loading = false;
        _errorRetry = false;
        _error = _vehicles.isEmpty ? 'No hire pricing configured for this zone'.tr : null;
      });
    } catch (e) {
      if (!mounted || seq != _faresSeq) return;
      final f = classifyFailure(e);
      setState(() {
        _loading = false;
        _vehicles = [];
        _errorOffline = f == LoadFailure.offline;
        _errorRetry = true;
        _error = loadFailureMessage(f, what: 'hire prices');
      });
    }
  }

  /// What /fare/estimate is asked. The quote is signed over its hours and
  /// trip type, so they are exactly what the hire is booked with
  /// (hireTotalHours, tripType).
  Map<String, dynamic> _estimateBody() => {
        'pickupLat': _pickupLat, 'pickupLng': _pickupLng, 'service': 'hire_driver',
        'totalHours': _totalHours, 'tripType': _tripType,
      };

  /// Books the hire and returns the server's answer; [bookAndTrack] reports a
  /// failure and opens the live ride screen on success. The quoted fare is sent
  /// in full and only the coupon code: the server applies the discount.
  Future<Map<String, dynamic>> _book(String clientRequestId, bool freshQuote) async {
    final v = _vehicles.firstWhere((x) => x['name'] == _selectedVehicle, orElse: () => <String, dynamic>{});
    if (v.isEmpty) return {'error': 'Select time & vehicle'.tr};

    // Asks for this hire's price again; the new quote is the one booked from
    // now on (and shown while the screen is open). False: none.
    Future<bool> requote() async {
      final askedAt = quoteNow();
      final q = await freshQuoteFor(_estimateBody(), _selectedVehicle);
      final fare = q?['fare'];
      if (q == null || fare is! num || fare <= 0) return false;
      v..addAll(q)..['quotedAt'] = askedAt;
      // Not after the screen is gone: "Try again" books from the live ride screen.
      if (mounted) setState(() {});
      return true;
    }

    // The fare about to be booked is not the one the rider was shown: put to
    // them first (and it is the one shown from now on).
    Map<String, dynamic>? fareChange() {
      final fare = (v['fare'] as num?) ?? 0;
      final from = _shownFare;
      _shownFare = fare;
      return from != null && from > 0 && fare > 0 && from != fare ? fareChangedAnswer(from: from, to: fare) : null;
    }

    // A "Try again" (its quote may have expired) or a quote older than
    // kQuoteMaxAge (the server refuses it at 20 minutes) is asked again first.
    final stale = quoteIsStale(v['quotedAt'] as DateTime?);
    if (freshQuote || stale) {
      final fresh = await requote();
      if (!fresh && stale) return {'error': 'Could not get the latest fare. Check your connection and try again.'.tr};
    }
    // Also when the list was priced again while the confirm sheet was open.
    final change = fareChange();
    if (change != null) return change;

    Map<String, dynamic> body() => {
        'clientRequestId': clientRequestId,
        'pickupAddress': _pickupForServer, 'dropAddress': _dropCtrl.text,
        'pickupLat': _pickupLat, 'pickupLng': _pickupLng,
        'dropLat': _dropLat ?? _pickupLat, 'dropLng': _dropLng ?? _pickupLng,
        'service': 'hire_driver', 'vehicleType': _selectedVehicle,
        'fare': (v['fare'] as num?) ?? 0, 'hirePerHour': v['perHour'] ?? 0,
        'quoteToken': v['quoteToken'],
        'hireTotalHours': _totalHours, 'transmission': _transmission,
        'tripType': _tripType,
        'hireStartAt': _startAt?.toUtc().toIso8601String(), 'hireEndAt': _endAt?.toUtc().toIso8601String(),
        'paymentMode': _paymentMode,
        if (_couponCode.isNotEmpty) 'couponCode': _couponCode,
        ..._bookingFor.toBody(),
      };
    final res = await ApiService.bookRide(body());
    // Refused because its quote expired: priced again and booked at once at
    // the same price, else "₹X → ₹Y" first — never a dead "Please refresh".
    if (!isQuoteExpiredAnswer(res)) return res;
    if (!await requote()) {
      return {...res, 'error': 'Could not get the latest fare. Check your connection and try again.'.tr};
    }
    return fareChange() ?? await ApiService.bookRide(body());
  }

  /// Book once, from the button — never from a route builder — then track the
  /// hire on the live ride screen. The server validates the coupon and keeps
  /// its discount on the ride. [shownFare]: the fare the rider confirmed.
  Future<void> _confirmHire({num? shownFare}) {
    _shownFare = shownFare;
    return bookAndTrack(
      context,
      book: _book,
    );
  }

  Future<void> _pickDateTime({required bool isStart}) async {
    final base = (isStart ? _startAt : _endAt) ?? DateTime.now();
    final d = await showDatePicker(context: context, initialDate: base, firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 60)));
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(base));
    if (t == null) return;
    final dt = DateTime(d.year, d.month, d.day, t.hour, t.minute);
    setState(() { if (isStart) { _startAt = dt; } else { _endAt = dt; } });
    if (_totalHours > 0) _loadFares();
  }

  @override
  Widget build(BuildContext context) {
    if (_showMap) return _buildMapPicker();
    return Scaffold(
      backgroundColor: RideUi.surface(context),
      body: Column(children: [
        const ServiceBackBar(),
        Expanded(child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
          ServiceTitle(title: 'Hire a driver'.tr, subtitle: 'A verified driver for your own car, paid by the hour'.tr),
          RouteInputBlock(rows: [
            RouteFieldRow(
              marker: RouteMarkerKind.pickup,
              trailing: MapPickAction(tooltip: 'Pick pickup on map'.tr, onTap: () => _openMap(pickup: true)),
              child: _locInput(_pickupCtrl, 'Pickup location'.tr, pickup: true),
            ),
            RouteFieldRow(
              marker: RouteMarkerKind.drop,
              trailing: MapPickAction(tooltip: 'Pick drop on map'.tr, onTap: () => _openMap(pickup: false)),
              child: _locInput(_dropCtrl, 'Drop location'.tr, pickup: false),
            ),
          ]),
          ..._pickSug.map((s) => _sugTile(s, pickup: true)),
          ..._dropSug.map((s) => _sugTile(s, pickup: false)),
          _searchStatus(),

          ServiceSection('When do you need the driver?'.tr, subtitle: 'The driver is paid from pickup time to drop time'.tr),
          PickerPill(
            icon: Icons.schedule,
            label: 'Pickup time'.tr,
            value: _startAt == null ? 'Select date & time'.tr : serviceDateTime(_startAt!),
            placeholder: _startAt == null,
            onTap: () => _pickDateTime(isStart: true),
          ),
          const SizedBox(height: 10),
          PickerPill(
            icon: Icons.flag_outlined,
            label: 'Drop time'.tr,
            value: _endAt == null ? 'Select date & time'.tr : serviceDateTime(_endAt!),
            placeholder: _endAt == null,
            onTap: () => _pickDateTime(isStart: false),
          ),
          if (_totalHours > 0) Padding(padding: const EdgeInsets.only(top: 10),
            child: NoticeRow(
              _totalHours > 1
                  ? 'Total: {n} hours — driver paid for this duration'.trf({'n': _totalHours})
                  : 'Total: {n} hour — driver paid for this duration'.trf({'n': _totalHours}),
              icon: Icons.timelapse)),

          ServiceSection('Trip type'.tr),
          ChoiceSegment<String>(
            options: [ChoiceOption('one_way', 'One Way'.tr), ChoiceOption('round_trip', 'Round Trip'.tr)],
            selected: _tripType,
            onChanged: (val) { setState(() => _tripType = val); if (_totalHours > 0) _loadFares(); },
          ),
          const SizedBox(height: 10),
          NoticeRow(
            _tripType == 'one_way'
              ? "One Way: you also pay the driver's return charge from the drop location.".tr
              : 'Round Trip: driver returns with you — no extra return charge.'.tr,
            icon: _tripType == 'one_way' ? Icons.info_outline : Icons.check_circle_outline,
            tone: _tripType == 'one_way' ? NoticeTone.warning : NoticeTone.success,
          ),

          ServiceSection('Car transmission'.tr),
          ChoiceSegment<String>(
            options: [
              ChoiceOption('manual', 'Manual'.tr, icon: Icons.settings_outlined),
              ChoiceOption('automatic', 'Automatic'.tr, icon: Icons.motion_photos_auto_outlined),
            ],
            selected: _transmission,
            onChanged: (val) => setState(() => _transmission = val),
          ),

          ServiceSection('Select vehicle type'.tr),
          if (_loading) const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator()))
          else if (_error != null && _errorRetry)
            NoticeRow(_error!,
                tone: NoticeTone.warning,
                icon: _errorOffline ? Icons.wifi_off_rounded : Icons.error_outline,
                onRetry: _loadFares)
          else if (_error != null) _info(_error!)
          else if (_vehicles.isEmpty) _info('Set pickup + times to see hire prices'.tr)
          else ..._vehicles.map(_vehicleCard),
        ])),
        _bottomBar(),
      ]),
    );
  }

  void _openMap({required bool pickup}) => setState(() { _pickingPickup = pickup; _mapAddr = ''; _showMap = true; });

  Widget _bottomBar() {
    final ready = _selectedVehicle != null && _totalHours > 0 && _pickupLat != null;
    final v = _vehicles.firstWhere((x) => x['name'] == _selectedVehicle, orElse: () => {});
    return PrimaryCtaBar(
      top: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Hiring a driver for someone else (a parent, say): the driver gets
        // their name and number.
        BookingForChip(value: _bookingFor, onChanged: (b) => setState(() => _bookingFor = b)),
        const SizedBox(height: 10),
        PaymentCouponBar(
          baseFare: (v['fare'] as num?) ?? 0,
          // The discount shown is the server's preview (/promos/preview) for
          // this trip; the booking applies the same rules.
          service: 'hire_driver',
          pickupLat: _pickupLat, pickupLng: _pickupLng,
          onChanged: (pm, cc, _) => setState(() { _paymentMode = pm; _couponCode = cc; }),
        ),
      ]),
      label: ready ? 'Book Driver · ₹{fare}'.trf({'fare': v['fare'] ?? ''}) : 'Select time & vehicle'.tr,
      onPressed: ready ? _showConfirm : null,
    );
  }

  void _showConfirm() {
    showModalBottomSheet(context: context, isScrollControlled: true, backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) {
        final v = _vehicles.firstWhere((x) => x['name'] == _selectedVehicle, orElse: () => {});
        final raw = (v['imageUrl'] as String?) ?? '';
        final rates = HireRates.from(v['extras']);
        return SingleChildScrollView(
          padding: EdgeInsets.only(left: 16, right: 16, top: 10, bottom: 16 + MediaQuery.of(ctx).viewPadding.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SheetHandle(bottom: 14),
            Text('Confirm Hire'.tr, style: RideUi.title(ctx, size: 22)),
            const SizedBox(height: 14),
            SummaryVehicleTile(
              leading: VehicleThumb(networkUrl: raw.isEmpty ? '' : AppConfig.imageUrl(raw), fallbackIcon: Icons.directions_car, size: 48),
              name: _selectedVehicle ?? '',
              caption: '{n} hr · {trip}'.trf({'n': _totalHours, 'trip': _tripType == 'one_way' ? 'One Way'.tr : 'Round Trip'.tr}),
              price: '₹${v['fare'] ?? 0}',
            ),
            if (_pickupCtrl.text.isNotEmpty) ...[
              const SizedBox(height: 14),
              TripRouteSummary(pickup: _pickupCtrl.text, drop: _dropCtrl.text, fontSize: 13.5),
            ],
            const RideDivider(vertical: 12),
            SummaryRow('Vehicle'.tr, _selectedVehicle ?? ''),
            SummaryRow('Transmission'.tr, _transmission == 'manual' ? 'Manual'.tr : 'Automatic'.tr),
            SummaryRow('Duration'.tr, '{n} hr'.trf({'n': _totalHours})),
            SummaryRow('Rate'.tr, '₹{rate}/hr'.trf({'rate': v['perHour'] ?? 0})),
            const RideDivider(vertical: 6),
            SummaryRow('Total'.tr, '₹${v['fare'] ?? 0}', bold: true),
            // The zone's extras (night, extra hours, food, overnight), so the
            // rider knows them before confirming; nothing when none are set.
            if (!rates.isEmpty) ...[
              const SizedBox(height: 10),
              HireExtrasBlock(rates),
            ],
            const SizedBox(height: 16),
            PrimaryRideButton(
              label: 'Confirm & Find Driver'.tr,
              onPressed: () { Navigator.pop(ctx); _confirmHire(shownFare: v['fare'] as num?); },
            ),
          ]));
      });
  }

  // ── Map picker ──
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
      map: GoogleMap(style: mapStyleFor(context), initialCameraPosition: CameraPosition(target: _center, zoom: MapStart.zoom(14)),
        onMapCreated: (c) => _mapCtrl = c, onCameraMove: (p) => _center = p.target,
        onCameraIdle: () async { final a = await ApiService.reverseGeocode(_center.latitude, _center.longitude); if (mounted) setState(() => _mapAddr = a); },
        myLocationEnabled: true, myLocationButtonEnabled: false, zoomControlsEnabled: false),
      onConfirm: _mapAddr.isEmpty ? null : () {
        setState(() {
          if (_pickingPickup) { _pickupLat = _center.latitude; _pickupLng = _center.longitude; _pickupCtrl.text = _mapAddr; }
          else { _dropLat = _center.latitude; _dropLng = _center.longitude; _dropCtrl.text = _mapAddr; }
          _showMap = false;
        });
        if (_pickingPickup && _totalHours > 0) _loadFares();
      },
    );
  }

  // ── Small builders ──
  Widget _info(String t) => NoticeRow(t, tone: NoticeTone.warning);

  Widget _locInput(TextEditingController ctrl, String hint, {required bool pickup}) => TextField(
    controller: ctrl, onChanged: (q) => _search(q, pickup: pickup),
    textAlignVertical: TextAlignVertical.center,
    decoration: RideUi.bareInput(context, hint), style: RideUi.body(context, size: 14.5, weight: FontWeight.w600));

  Widget _sugTile(Map<String, dynamic> s, {required bool pickup}) => PlaceSuggestionTile(
    title: s['mainText']?.toString() ?? '',
    subtitle: s['secondaryText']?.toString(),
    onTap: () => _pickSuggestion(s, pickup: pickup));

  Widget _vehicleCard(Map<String, dynamic> v) {
    final sel = _selectedVehicle == v['name'];
    final raw = (v['imageUrl'] as String?) ?? '';
    final img = raw.isEmpty ? '' : AppConfig.imageUrl(raw);
    final bk = v['breakdown'] as Map? ?? {};
    final num base = (bk['base'] as num?) ?? 0;
    final num hourCharge = (bk['hourCharge'] as num?) ?? 0;
    final num retCharge = (bk['returnCharge'] as num?) ?? 0;
    final hasBreakdown = base > 0 || hourCharge > 0;
    // The zone's extra charges, listed under the selected vehicle's fare.
    final rates = HireRates.from(v['extras']);
    return VehicleOptionRow(
      selected: sel,
      onTap: () => setState(() => _selectedVehicle = v['name'] as String?),
      leading: VehicleThumb(networkUrl: img, fallbackIcon: Icons.directions_car),
      name: v['name']?.toString() ?? '',
      // The base fee is part of the price; without it ₹120/hr × 3 hr read as ₹460.
      subtitle: base > 0
          ? '₹{rate}/hr × {n} hr + ₹{base} base'.trf({'rate': v['perHour'] ?? 0, 'n': _totalHours, 'base': base.round()})
          : '₹{rate}/hr × {n} hr'.trf({'rate': v['perHour'] ?? 0, 'n': _totalHours}),
      tagline: v['etaMin'] != null ? 'Driver ~{m} min away'.trf({'m': v['etaMin']}) : null,
      price: '₹${v['fare'] ?? 0}',
      surgeMultiplier: v['surgeMultiplier'] is num ? v['surgeMultiplier'] as num : null,
      surgeReason: v['surgeReason'] as String?,
      // The breakdown of the SELECTED vehicle only: on every card it turned the
      // list into a wall of near-identical numbers.
      footer: sel && (hasBreakdown || !rates.isEmpty)
          ? Padding(
              padding: const EdgeInsets.only(left: 4, right: 2),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const RideDivider(vertical: 8),
                if (hasBreakdown) ...[
                  _bk('Base fare'.tr, '₹${base.toStringAsFixed(0)}'),
                  _bk('Driver time ({n} hr × ₹{rate})'.trf({'n': _totalHours, 'rate': v['perHour'] ?? 0}), '₹${hourCharge.toStringAsFixed(0)}'),
                  if (retCharge > 0) _bk('Driver return (one-way)'.tr, '₹${retCharge.toStringAsFixed(0)}', color: Colors.orange),
                  const RideDivider(vertical: 6),
                  _bk('Total'.tr, '₹${v['fare'] ?? 0}', bold: true),
                ],
                if (!rates.isEmpty) ...[
                  if (hasBreakdown) const SizedBox(height: 8),
                  HireExtrasBlock(rates),
                  const SizedBox(height: 2),
                ],
              ]),
            )
          : null,
    );
  }

  Widget _bk(String l, String v, {bool bold = false, Color? color}) => SummaryRow(l, v, bold: bold, valueColor: color);
}
