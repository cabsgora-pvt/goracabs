import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import '../config/app_config.dart';
import '../providers/user_provider.dart';
import '../services/api_service.dart';
import '../utils/net_errors.dart';
import '../utils/phone.dart';
import '../utils/vehicle_marker.dart';
import '../utils/map_markers.dart';
import '../utils/service_fleet.dart';
import '../services/location_service.dart';
import '../utils/ride_booking.dart';
import '../widgets/payment_coupon_bar.dart';
import '../widgets/ride_ui/ride_ui.dart';
import '../l10n/l10n.dart';
import 'active_ride_screen.dart';
import '../utils/map_start.dart';
import '../utils/map_styles.dart';

// Parcel / Delivery — sender books a driver to carry a package to a receiver.
// Two OTPs: pickup OTP (sender → driver to collect) + drop OTP (receiver → driver to hand over).
class ParcelBookingScreen extends StatefulWidget {
  /// The pickup the rider pinned on the home map (address may be empty: it is
  /// then looked up). Given, it is the pickup — GPS does not replace it.
  final String? initialPickupAddress;
  final double? initialPickupLat, initialPickupLng;
  const ParcelBookingScreen({super.key, this.initialPickupAddress, this.initialPickupLat, this.initialPickupLng});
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
  final _senderName = TextEditingController(), _senderPhone = TextEditingController();
  final _receiverName = TextEditingController(), _receiverPhone = TextEditingController();
  double? _pLat, _pLng, _dLat, _dLng;
  /// What is being sent — one tap, required before booking.
  String? _itemType;
  /// Set once the rider opens the sender sheet: from then on their own text
  /// wins over the profile prefill.
  bool _senderTouched = false;
  String _packageSize = 'S';
  bool _isFragile = false;
  bool _cod = false;
  String _paymentMode = 'cash';
  String _couponCode = '';
  DateTime? _scheduledAt;   // null = deliver now
  final _itemValue = TextEditingController();
  // What exactly is inside ("laptop charger", "house keys"). Sent with the
  // category as "Electronics: laptop charger", so the driver app and admin
  // show it without any change on their side.
  final _itemDetails = TextEditingController();
  final _codAmount = TextEditingController();
  final List<String> _photoUrls = [];   // relative urls of uploaded parcel photos
  bool _uploading = false;
  final _imgPicker = ImagePicker();
  String? _selectedVehicle;
  List<Map<String, dynamic>> _vehicles = [];
  bool _loading = false;
  String? _error;
  bool _errorOffline = false;
  int _faresSeq = 0;
  // Search: one Places session per search, _searchSeq drops stale answers.
  final PlacesSession _places = PlacesSession();
  int _searchSeq = 0;
  bool _searching = false, _searchingPickup = true;
  String? _searchProblem;
  String _searched = '';

  final _itemTypes = ['Documents', 'Electronics', 'Clothing', 'Food', 'Fragile', 'Other'];
  static const _itemIcons = <String, IconData>{
    'Documents': Icons.description_outlined, 'Electronics': Icons.devices_other_outlined,
    'Clothing': Icons.checkroom_outlined, 'Food': Icons.restaurant_outlined,
    'Fragile': Icons.wine_bar_outlined, 'Other': Icons.category_outlined,
  };

  List<Map<String, dynamic>> _pickSug = [], _dropSug = [];
  Timer? _debounce;
  bool _showMap = false, _pickingPickup = true;
  LatLng _center = MapStart.point;
  GoogleMapController? _mapCtrl;
  String _mapAddr = '';

  // A parcel booked here is tracked on ActiveRideScreen (see _confirmParcel),
  // so this screen holds no live ride state.

  // Send / Receive tabs
  String _tab = 'Send';
  List<Map<String, dynamic>> _myParcels = [];
  bool _loadingParcels = false;

  @override
  void initState() {
    super.initState();
    _initLocation();
    startServiceFleet();
  }

  /// The sender is almost always the rider: prefill from their profile (and
  /// again when the profile finishes loading) unless they have edited it.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final u = Provider.of<UserProvider>(context);
    if (_senderTouched) return;
    if (_senderName.text.isEmpty && u.name.isNotEmpty) _senderName.text = u.name;
    if (_senderPhone.text.isEmpty && u.phone.isNotEmpty) _senderPhone.text = u.phone;
  }

  @override
  void dispose() { _debounce?.cancel(); disposeServiceFleet();
    for (final c in [_pickupCtrl, _dropCtrl, _senderName, _senderPhone, _receiverName, _receiverPhone, _itemValue, _codAmount, _itemDetails]) { c.dispose(); }
    super.dispose(); }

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

  Future<void> _loadFares() async {
    // Reached after awaits (location, geocode, place details): the rider may
    // already have left the screen, and setState on it then throws.
    if (_pLat == null || !mounted) return;
    final seq = ++_faresSeq;
    setState(() { _loading = true; _error = null; _errorOffline = false; });
    try {
      final res = await ApiService.post('/fare/estimate', _estimateBody());
      // A newer pickup / drop's estimate owns the list now.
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
        _vehicles = (res['vehicles'] as List).map((v) => {...Map<String, dynamic>.from(v as Map), 'surgeReason': reason}).toList();
        _loading = false;
        _error = _vehicles.isEmpty ? 'No delivery pricing configured for this zone'.tr : null;
      });
    } catch (e) {
      if (!mounted || seq != _faresSeq) return;
      final f = classifyFailure(e);
      setState(() { _loading = false; _errorOffline = f == LoadFailure.offline; _error = loadFailureMessage(f, what: 'delivery prices'); });
    }
  }

  /// Ola / Rapido style: no weight selection and no per-kg charge — the parcel
  /// limits line covers weight, so the server's perKg term adds 0. Estimate
  /// and booking send the same weight (the quote is signed over it).
  static const double _weightKg = 0;

  /// What /fare/estimate is asked: the same drop, weight and (no) stops the
  /// parcel is booked with, so the signed quote matches the booking.
  Map<String, dynamic> _estimateBody() => {
        'pickupLat': _pLat, 'pickupLng': _pLng,
        'dropLat': _dLat ?? _pLat, 'dropLng': _dLng ?? _pLng,
        'service': 'delivery', 'weightKg': _weightKg,
        'totalHours': 0, 'tripType': 'one_way',
      };

  /// Books the parcel and returns the server's answer; [bookAndTrack] reports a
  /// failure and opens the live ride screen on success.
  Future<Map<String, dynamic>> _book(String clientRequestId, bool freshQuote) async {
    final v = _vehicles.firstWhere((x) => x['name'] == _selectedVehicle, orElse: () => {});
    if (freshQuote) {
      final q = await freshQuoteFor(_estimateBody(), _selectedVehicle);
      if (q != null) v.addAll(q);
    }
    final num fare = (v['fare'] as num?) ?? 0;
    return ApiService.bookRide({
        'clientRequestId': clientRequestId,
        'pickupAddress': _pickupCtrl.text, 'dropAddress': _dropCtrl.text,
        'pickupLat': _pLat, 'pickupLng': _pLng, 'dropLat': _dLat ?? _pLat, 'dropLng': _dLng ?? _pLng,
        // The quoted fare in full; the server applies the coupon.
        'service': 'delivery', 'vehicleType': _selectedVehicle, 'fare': fare,
        'quoteToken': v['quoteToken'],
        'senderName': _senderName.text,
        'senderPhone': indianMobile(_senderPhone.text) ?? _senderPhone.text.trim(),
        // Checked by _formValid; sent as the 10 digits the server matches on
        // (the receiver sees the parcel under "incoming" by this number).
        'receiverName': _receiverName.text,
        'receiverPhone': indianMobile(_receiverPhone.text) ?? _receiverPhone.text.trim(),
        'itemType': _itemLabel, 'weightKg': _weightKg,
        'packageSize': _packageSize, 'isFragile': _isFragile,
        'itemValue': double.tryParse(_itemValue.text) ?? 0,
        'codAmount': _cod ? (double.tryParse(_codAmount.text) ?? 0) : 0,
        'parcelPhotos': _photoUrls,
        'scheduledAt': _scheduledAt?.toUtc().toIso8601String(),
        // 'cash', not 'cod'. The server only accepts cash / wallet / online, so
        // every parcel booked with COD on failed validation — and the failure was
        // swallowed, leaving the sender on "Finding your driver" for a parcel
        // that was never booked. With COD on, the fare has always been charged
        // as cash; the booking now says the same thing.
        'paymentMode': _cod ? 'cash' : _paymentMode,
        if (_couponCode.isNotEmpty) 'couponCode': _couponCode,
      });
  }

  /// Book once, from the button — never from a sheet builder — then track the
  /// parcel on the live ride screen. The server validates the coupon and keeps
  /// its discount on the ride.
  Future<void> _confirmParcel() => bookAndTrack(
    context,
    book: _book,
  );

  /// A parcel the rider sent opens on the live ride screen, like any ride.
  void _openSentParcel(Map<String, dynamic> p) {
    final id = (p['_id'] ?? p['id'] ?? '').toString();
    if (id.isEmpty) return;
    Navigator.push(context, MaterialPageRoute(builder: (_) => ActiveRideScreen(rideId: id)))
        .then((_) { if (mounted) _loadMyParcels(); });
  }

  Future<void> _addPhoto() async {
    final x = await _imgPicker.pickImage(source: ImageSource.camera, imageQuality: 60);
    if (x == null) return;
    setState(() => _uploading = true);
    final url = await ApiService.uploadImage(x);
    if (!mounted) return;
    setState(() { if (url != null) _photoUrls.add(url); _uploading = false; });
  }

  /// The category, plus what is inside when the sender said.
  String? get _itemLabel {
    final d = _itemDetails.text.trim();
    if (_itemType == null) return null;
    return d.isEmpty ? _itemType : '$_itemType: $d';
  }

  /// [_itemLabel] as shown: the category in the app's language, the rider's
  /// own words after it unchanged. The booking still sends the English one.
  static String _itemShown(String? label) {
    if (label == null || label.isEmpty) return '';
    final i = label.indexOf(': ');
    if (i < 0) return label.tr;
    return '${label.substring(0, i).tr}: ${label.substring(i + 2)}';
  }

  bool get _formValid => _pLat != null && _dLat != null && _selectedVehicle != null && _itemType != null
      && _senderName.text.isNotEmpty && _senderPhone.text.isNotEmpty
      && _receiverName.text.isNotEmpty && indianMobile(_receiverPhone.text) != null;

  @override
  Widget build(BuildContext context) {
    if (_showMap) return _buildMapPicker();
    return Scaffold(
      backgroundColor: RideUi.surface(context),
      body: Column(children: [
        const ServiceBackBar(),
        Expanded(child: _tab == 'Send' ? _buildSend() : _buildReceive()),
      ]),
    );
  }

  /// Title and the Send / Receive choice — the first thing in either tab's list.
  Widget _top() {
    final send = _tab == 'Send';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      ServiceTitle(
        title: send ? 'Send a parcel'.tr : 'Receive a parcel'.tr,
        subtitle: send ? 'Door-to-door delivery within the city'.tr : 'Parcels you sent and parcels coming to you'.tr,
      ),
      ChoiceSegment<String>(
        options: [
          ChoiceOption('Send', 'Send Parcel'.tr, subtitle: 'Send within city limit'.tr, icon: Icons.north_east),
          ChoiceOption('Receive', 'Receive Parcel'.tr, subtitle: 'Get parcel within city limit'.tr, icon: Icons.south_west),
        ],
        selected: _tab,
        onChanged: (tab) { setState(() => _tab = tab); if (tab == 'Receive') _loadMyParcels(); },
      ),
      const SizedBox(height: 16),
    ]);
  }

  List<Map<String, dynamic>> _incoming = [];
  Future<void> _loadMyParcels() async {
    setState(() => _loadingParcels = true);
    try {
      // The newest 50 of the rider's own rides (the history is paged now) and
      // the parcels addressed to them; the two calls go out together.
      final both = await Future.wait([ApiService.getMyRides(limit: 50), ApiService.getIncomingParcels()]);
      final sent = both[0], inc = both[1];
      if (!mounted) return;
      setState(() {
        _myParcels = ((sent['rides'] as List?) ?? []).where((r) => (r['service'] ?? '') == 'delivery').map<Map<String, dynamic>>((r) => Map<String, dynamic>.from(r as Map)).toList();
        _incoming = ((inc['rides'] as List?) ?? []).map<Map<String, dynamic>>((r) => Map<String, dynamic>.from(r as Map)).toList();
        _loadingParcels = false;
      });
    } catch (_) { setState(() => _loadingParcels = false); }
  }

  Widget _buildReceive() {
    const pad = EdgeInsets.fromLTRB(16, 4, 16, 16);
    if (_loadingParcels) return ListView(padding: pad, children: [_top(), const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))]);
    if (_myParcels.isEmpty && _incoming.isEmpty) return ListView(padding: pad, children: [_top(), const SizedBox(height: 40), Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      Container(width: 72, height: 72, decoration: BoxDecoration(color: RideUi.tile(context), shape: BoxShape.circle),
        child: Icon(Icons.local_shipping_outlined, size: 34, color: RideUi.muted(context))),
      const SizedBox(height: 14),
      Text('No parcels yet'.tr, style: RideUi.title(context, size: 17)),
      const SizedBox(height: 4), Text('Sent & incoming parcels appear here'.tr, style: RideUi.caption(context, size: 13)),
    ])]);
    return ListView(padding: pad, children: [
      _top(),
      if (_incoming.isNotEmpty) ...[
        ServiceSection('Incoming to you'.tr, top: 8),
        ..._incoming.map((p) => _parcelTile(p, incoming: true)),
        const SizedBox(height: 16),
      ],
      if (_myParcels.isNotEmpty)
        ServiceSection('Sent by you'.tr, top: 8),
      ..._myParcels.map((p) => _parcelTile(p, incoming: false)),
    ]);
  }

  Widget _parcelTile(Map<String, dynamic> p, {required bool incoming}) {
      final status = (p['status'] ?? '').toString();
      final phase = (p['deliveryPhase'] ?? '').toString();
      // A returned parcel is finished, but it is NOT delivered. Both used to
      // fall under `done`, so a parcel that came back to the sender showed them
      // a green DELIVERED badge — the one thing they most need to not be told.
      final returned = phase == 'returned' || phase == 'failed';
      final delivered = !returned && (phase == 'delivered' || status == 'completed');
      final done = delivered || returned;
      final active = !done && (status == 'accepted' || status == 'arrived' || status == 'ongoing');
      final failReason = (p['failReason'] ?? '').toString();
      final dark = Theme.of(context).brightness == Brightness.dark;
      final badge = returned ? Colors.orange : (delivered ? Colors.green : RideUi.accent(context));
      final warn = dark ? Colors.orange[200]! : Colors.orange[900]!;
      final item = _itemShown((p['itemType'] ?? '').toString());
      return GestureDetector(
        // The receiver is not the ride's rider: they get the view-only tracker,
        // without cancel or payment. The sender gets the full ride screen.
        onTap: active ? () => incoming ? _trackLive(p) : _openSentParcel(p) : null,
        child: Container(margin: const EdgeInsets.only(bottom: 12), padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: RideUi.tile(context), borderRadius: BorderRadius.circular(RideUi.radius)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: badge.withValues(alpha: dark ? 0.2 : 0.1),
                borderRadius: BorderRadius.circular(6)),
              child: Text(
                returned ? 'RETURNED'.tr : (delivered ? 'DELIVERED'.tr : (phase.isNotEmpty ? phase.toUpperCase() : status.toUpperCase()).tr),
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800,
                  color: returned ? (dark ? Colors.orange[300] : Colors.orange[800]) : (delivered ? (dark ? Colors.green[300] : Colors.green) : RideUi.accent(context))))),
            const Spacer(),
            // A receiver is not sent the fare (the sender's business), only any
            // cash to hand over on delivery.
            if (!incoming)
              Text('₹${p['totalFare'] ?? p['fare'] ?? 0}', style: TextStyle(fontWeight: FontWeight.bold, color: RideUi.accent(context)))
            else if (p['codAmount'] is num && (p['codAmount'] as num) > 0)
              Flexible(child: Text('Pay ₹{n} on delivery'.trf({'n': p['codAmount']}), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.bold, color: RideUi.accent(context)))),
          ]),
          const SizedBox(height: 8),
          Text(incoming
              ? 'From {name} · {item}'.trf({'name': p['senderName'] ?? 'Sender'.tr, 'item': item.isEmpty ? 'Parcel'.tr : item})
              : '${item.isEmpty ? 'Parcel'.tr : item} → ${p['receiverName'] ?? ''}', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: RideUi.ink(context))),
          Text('${p['pickupAddress'] ?? ''} → ${p['dropAddress'] ?? ''}', style: TextStyle(fontSize: 11, color: RideUi.muted(context)), maxLines: 2, overflow: TextOverflow.ellipsis),
          if (p['driverName'] != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text('Driver: {name}'.trf({'name': p['driverName']}), style: TextStyle(fontSize: 11, color: RideUi.muted(context)))),
          if (incoming && !done && p['dropOtpLocked'] == true)
            Padding(padding: const EdgeInsets.only(top: 8),
              child: Text('Too many wrong codes — contact support'.tr, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: dark ? Colors.red[300] : Colors.red[700]))),
          // Receiver's delivery OTP — show it so they can hand it to the driver
          if (incoming && !done && p['dropOtpLocked'] != true && (p['dropOtp'] ?? '').toString().isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8),
            child: Container(padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: RideUi.accent(context).withValues(alpha: dark ? 0.14 : 0.06), borderRadius: BorderRadius.circular(10), border: Border.all(color: RideUi.accent(context).withValues(alpha: 0.3))),
              child: Row(children: [Icon(Icons.lock_outline, size: 18, color: RideUi.accent(context)), const SizedBox(width: 8),
                Expanded(child: Text('Show this OTP to the driver to receive'.tr, style: TextStyle(fontSize: 11, color: RideUi.muted(context)))),
                Container(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  decoration: BoxDecoration(color: RideUi.surface(context), borderRadius: BorderRadius.circular(8), border: Border.all(color: RideUi.accent(context))),
                  child: Text((p['dropOtp'] ?? '----').toString(), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, letterSpacing: 3, color: RideUi.accent(context))))]))),
          if (active) Padding(padding: const EdgeInsets.only(top: 6), child: Row(children: [Icon(Icons.my_location, size: 13, color: RideUi.accent(context)), const SizedBox(width: 4),
            Flexible(child: Text('Tap to track live'.tr, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: RideUi.accent(context), fontWeight: FontWeight.w600)))])),
          // A RETURNED badge on its own tells the sender their parcel came back
          // but not why, so say it plainly, and note that no COD was taken.
          if (returned) Padding(padding: const EdgeInsets.only(top: 8),
            child: Container(padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: Colors.orange.withValues(alpha: dark ? 0.16 : 0.08), borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.orange.withValues(alpha: 0.4))),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.assignment_return, size: 18, color: dark ? Colors.orange[300] : Colors.orange[800]),
                const SizedBox(width: 8),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(incoming ? 'Returned to sender'.tr : 'Returned to you'.tr,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: warn)),
                  if (failReason.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2),
                    child: Text(failReason, style: TextStyle(fontSize: 11, color: RideUi.muted(context)))),
                  if (((p['codAmount'] as num?) ?? 0) > 0) Padding(padding: const EdgeInsets.only(top: 2),
                    child: Text('No COD was collected — the receiver did not accept the parcel.'.tr,
                      style: TextStyle(fontSize: 11, color: warn))),
                ])),
              ]))),
          if (done && !incoming) Align(alignment: Alignment.centerRight, child: TextButton.icon(
            onPressed: () => _reportIssue(p), icon: const Icon(Icons.report_problem, size: 14, color: Colors.orange),
            label: Text('Report Issue'.tr, style: const TextStyle(fontSize: 12, color: Colors.orange)))),
        ])));
  }

  // Live tracking sheet for a parcel coming TO the rider. The receiver is not
  // the ride's rider, but /rides/{id}/driver-location answers them too (a
  // rider whose phone is the parcel's receiver phone), for the same window as
  // the sender: accepted / arrived / ongoing.
  void _trackLive(Map<String, dynamic> p) {
    final id = (p['_id'] ?? p['id'] ?? '').toString();
    if (id.isEmpty) return;
    final pLat = (p['pickupLat'] as num?)?.toDouble() ?? 0, pLng = (p['pickupLng'] as num?)?.toDouble() ?? 0;
    final dLat = (p['dropLat'] as num?)?.toDouble() ?? 0, dLng = (p['dropLng'] as num?)?.toDouble() ?? 0;
    LatLng? drv; double hd = 0; int? eta;
    Timer? lt;
    // The parcel's own vehicle sprite. This borrowed the sender's booking-flow
    // icon, which was only ever loaded if they had just booked in this session.
    BitmapDescriptor? vehIcon;
    VehicleMarkers.descriptorFor((p['vehicleType'] ?? '').toString()).then((ic) => vehIcon = ic);
    showModalBottomSheet(context: context, isScrollControlled: true, backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        Future<void> fix() async {
          try {
            final res = await ApiService.getDriverLocation(id);
            final dd = res['driver'];
            if (dd is! Map) return;
            final la = ApiService.toDoubleOrNull(dd['lat']), ln = ApiService.toDoubleOrNull(dd['lng']);
            if (la == null || ln == null) return;
            // Collected and on its way to the receiver, as the ride screen reads it.
            final ph = (p['deliveryPhase'] ?? '').toString();
            final toDrop = ph == 'in_transit' || ph == 'collected';
            final dir = await ApiService.getDirections(originLat: la, originLng: ln, destLat: toDrop ? dLat : pLat, destLng: toDrop ? dLng : pLng);
            drv = LatLng(la, ln); hd = (dd['heading'] as num?)?.toDouble() ?? 0; eta = (dir['durationMin'] as num?)?.toInt();
            if (ctx.mounted) setS(() {});
          } catch (_) {}
        }
        if (lt == null) {
          // The first fix now, not 5 s after the sheet opens.
          fix();
          lt = Timer.periodic(const Duration(seconds: 5), (_) => fix());
        }
        return Padding(padding: EdgeInsets.only(left: 16, right: 16, top: 16, bottom: 16 + MediaQuery.of(ctx).viewPadding.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [Expanded(child: Text('Live Tracking'.tr, style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: RideUi.ink(ctx)))),
              IconButton(tooltip: 'Close'.tr, onPressed: () { lt?.cancel(); Navigator.pop(ctx); }, icon: const Icon(Icons.close))]),
            ClipRRect(borderRadius: BorderRadius.circular(12), child: SizedBox(height: 220, child: PlaceGlyphs(builder: (context, glyphs) => GoogleMap(style: mapStyleFor(context), 
              initialCameraPosition: CameraPosition(target: drv ?? LatLng(pLat, pLng), zoom: 13),
              markers: {
                Marker(markerId: const MarkerId('p'), position: LatLng(pLat, pLng), anchor: glyphs.pickupAnchor, icon: glyphs.pickup),
                Marker(markerId: const MarkerId('d'), position: LatLng(dLat, dLng), anchor: glyphs.dropAnchor, icon: glyphs.drop),
                if (drv != null) Marker(markerId: const MarkerId('drv'), position: drv!, rotation: hd, flat: true, anchor: const Offset(0.5, 0.5), icon: (vehIcon ?? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure))),
              },
              zoomControlsEnabled: false, myLocationButtonEnabled: false)))),
            const SizedBox(height: 10),
            if (eta != null) Text('Arriving in {n} min'.trf({'n': eta}), style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: RideUi.accent(ctx)))
            else Text('Locating driver...'.tr, style: TextStyle(fontSize: 13, color: RideUi.muted(ctx))),
            const SizedBox(height: 8),
            if (p['driverName'] != null) Text('Driver: {name}'.trf({'name': '${p['driverName']} ${p['driverPhone'] != null ? '· ${p['driverPhone']}' : ''}'}), style: TextStyle(fontSize: 12, color: RideUi.muted(ctx))),
          ]));
      })).whenComplete(() => lt?.cancel());
  }

  // Insurance / damage claim → opens a prefilled support enquiry
  void _reportIssue(Map<String, dynamic> p) {
    showDialog(context: context, builder: (dctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text('Report a Delivery Issue'.tr, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
      content: Text('${'Parcel "{item}" worth ₹{value}.'.trf({'item': _itemShown((p['itemType'] ?? 'Parcel').toString()), 'value': p['itemValue'] ?? 0})}\n\n${'Our support team will contact you for damage/loss claims and insurance.'.tr}'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dctx), child: Text('Cancel'.tr)),
        ElevatedButton(onPressed: () { Navigator.pop(dctx); ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Claim raised — support will contact you'.tr), backgroundColor: Colors.green)); },
          child: Text('Raise Claim'.tr)),
      ]));
  }

  /// One screen, Rapido-style: route → contacts → what → weight, the rest under
  /// "More options", and the vehicles with their prices once the drop is set.
  Widget _buildSend() {
    final selFare = _vehicles.firstWhere((x) => x['name'] == _selectedVehicle, orElse: () => {})['fare'];
    // The button says what is still missing, in the order the form asks for
    // it, so a disabled button is never a mystery. The checks are exactly
    // _formValid's; this only names the first one that fails.
    final String cta;
    if (_pLat == null) {
      cta = 'Add pickup location'.tr;
    } else if (_dLat == null) {
      cta = 'Add drop location'.tr;
    } else if (_senderName.text.isEmpty || _senderPhone.text.isEmpty) {
      cta = 'Add sender details'.tr;
    } else if (_receiverName.text.isEmpty || _receiverPhone.text.isEmpty) {
      cta = 'Add receiver details'.tr;
    } else if (indianMobile(_receiverPhone.text) == null) {
      cta = 'Enter a valid receiver mobile number'.tr;
    } else if (_itemType == null) {
      cta = "Select what you're sending".tr;
    } else if (_selectedVehicle == null || selFare == null) {
      cta = 'Choose a vehicle'.tr;
    } else {
      cta = 'Book {vehicle} · ₹{fare}'.trf({'vehicle': _selectedVehicle, 'fare': selFare});
    }
    return Column(children: [
        Expanded(child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
          _top(),
          RouteInputBlock(rows: [
            RouteFieldRow(
              marker: RouteMarkerKind.pickup,
              trailing: MapPickAction(tooltip: 'Pick pickup on map'.tr, onTap: () => _openMap(pickup: true)),
              child: _locField('Collect from'.tr, _pickupCtrl, 'Add sender address'.tr, pickup: true),
            ),
            RouteFieldRow(
              marker: RouteMarkerKind.drop,
              trailing: MapPickAction(tooltip: 'Pick drop on map'.tr, onTap: () => _openMap(pickup: false)),
              child: _locField('Deliver to'.tr, _dropCtrl, 'Add recipient address'.tr, pickup: false),
            ),
          ]),
          ..._pickSug.map((s) => _sugTile(s, pickup: true)),
          ..._dropSug.map((s) => _sugTile(s, pickup: false)),
          _searchStatus(),
          // Who hands it over and who receives it — one compact row per stop.
          if (_pLat != null) ...[const SizedBox(height: 10), _contactRow(sender: true)],
          if (_dLat != null) ...[const SizedBox(height: 8), _contactRow(sender: false)],

          ServiceSection('What are you sending?'.tr),
          Wrap(spacing: 8, runSpacing: 8, children: _itemTypes.map(_chip).toList()),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: RideUi.fieldBox(context),
            child: Row(children: [
              Icon(Icons.inventory_2_outlined, size: 20, color: RideUi.muted(context)),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _itemDetails,
                  maxLength: 60,
                  textCapitalization: TextCapitalization.sentences,
                  onChanged: (_) => setState(() {}),
                  decoration: RideUi.bareInput(context, 'What is inside? e.g. laptop charger, keys'.tr)
                      .copyWith(counterText: ''),
                ),
              ),
            ]),
          ),

          const SizedBox(height: 10),
          Text('Max 20 kg · must fit in a backpack · no illegal, alcohol or restricted items'.tr,
            style: RideUi.caption(context, size: 12)),
          const SizedBox(height: 16),

          // Everything optional, closed by default.
          CollapsibleInfo(
            title: _moreTitle(),
            icon: Icons.tune,
            children: [
              const SizedBox(height: 4),
              FieldLabel('Package size'.tr),
              ChoiceSegment<String>(
                options: const [ChoiceOption('S', 'S'), ChoiceOption('M', 'M'), ChoiceOption('L', 'L')],
                selected: _packageSize,
                onChanged: (s) => setState(() => _packageSize = s),
              ),
              const SizedBox(height: 12),
              _toggleTile('Fragile'.tr, 'Handle with extra care'.tr, Icons.warning_amber, _isFragile, (v) => setState(() => _isFragile = v)),
              const SizedBox(height: 8),
              _toggleTile('COD'.tr, 'Receiver pays the amount below on delivery'.tr, Icons.payments_outlined, _cod, (v) => setState(() => _cod = v)),
              if (_cod) ...[const SizedBox(height: 12), _field('COD amount ₹ (receiver pays)'.tr, 'COD amount in ₹'.tr, _codAmount, Icons.account_balance_wallet_outlined, num: true)],
              const SizedBox(height: 12),
              _field('Item value ₹ (for insurance)'.tr, 'Item value in ₹'.tr, _itemValue, Icons.shield_outlined, num: true),
              const SizedBox(height: 4),
              Text('Avoid sending high value & fragile items'.tr, style: RideUi.caption(context, size: 12)),

              ServiceSection('Parcel photos (proof)'.tr, subtitle: 'Photograph the parcel before handing it over'.tr),
              SizedBox(height: 84, child: ListView(scrollDirection: Axis.horizontal, children: [
                ..._photoUrls.map((u) => Container(width: 84, height: 84, margin: const EdgeInsets.only(right: 8),
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), image: DecorationImage(image: NetworkImage(AppConfig.imageUrl(u)), fit: BoxFit.cover)))),
                SizedBox(width: 84, height: 84, child: RideTile(
                  onTap: _uploading ? null : _addPhoto,
                  padding: EdgeInsets.zero,
                  child: Center(child: _uploading
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.add_a_photo_outlined, color: RideUi.ink(context), size: 24),
                        const SizedBox(height: 4),
                        Text('Add photo'.tr, style: RideUi.caption(context, size: 11)),
                      ])),
                )),
              ])),

              ServiceSection('Pickup time'.tr),
              PickerPill(
                icon: Icons.schedule,
                label: _scheduledAt == null ? 'Deliver now'.tr : 'Scheduled'.tr,
                value: _scheduledAt == null ? 'Tap to schedule for later'.tr : serviceDateTime(_scheduledAt!),
                placeholder: _scheduledAt == null,
                trailingText: _scheduledAt == null ? 'Schedule'.tr : null,
                onClear: _scheduledAt != null ? () => setState(() => _scheduledAt = null) : null,
                onTap: () async {
                  final d = await showDatePicker(context: context, initialDate: _scheduledAt ?? DateTime.now(), firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 30)));
                  if (d == null || !mounted) return;
                  final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_scheduledAt ?? DateTime.now()));
                  if (t == null) return;
                  setState(() => _scheduledAt = DateTime(d.year, d.month, d.day, t.hour, t.minute));
                },
              ),
            ],
          ),

          // Vehicles and their real prices, once there is a route to price.
          if (_dLat == null)
            Padding(padding: const EdgeInsets.only(top: 20),
              child: Text('Add a drop location to see vehicles and prices'.tr, style: RideUi.caption(context, size: 13)))
          else ...[
            ServiceSection('Choose vehicle'.tr),
            if (_loading) const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator()))
            else if (_error != null) NoticeRow(_error!, tone: NoticeTone.warning,
                icon: _errorOffline ? Icons.wifi_off_rounded : Icons.info_outline, onRetry: _loadFares)
            else if (_vehicles.isEmpty) _info('No delivery vehicles available here'.tr)
            else ..._vehicles.map(_vehicleCard),
          ],
        ])),
        PrimaryCtaBar(
          top: PaymentCouponBar(
            baseFare: (selFare as num?) ?? 0,
            // The discount shown is the server's preview (/promos/preview) for
            // this trip; the booking applies the same rules.
            service: 'delivery',
            pickupLat: _pLat, pickupLng: _pLng,
            onChanged: (pm, cc, _) => setState(() { _paymentMode = pm; _couponCode = cc; }),
          ),
          label: cta,
          onPressed: _formValid ? _showConfirm : null,
        ),
      ]);
  }

  /// "More options", plus what is switched on inside it — so a COD or a
  /// schedule set there is never hidden behind a closed row.
  String _moreTitle() {
    final on = <String>[
      if (_cod) 'COD'.tr,
      if (_isFragile) 'Fragile'.tr,
      if (_scheduledAt != null) 'Scheduled'.tr,
      if (_photoUrls.isNotEmpty) _photoUrls.length == 1 ? '1 photo'.tr : '{n} photos'.trf({'n': _photoUrls.length}),
    ];
    return on.isEmpty ? 'More options'.tr : 'More options · {list}'.trf({'list': on.join(', ')});
  }

  static String _kg(double kg) => kg == kg.roundToDouble() ? kg.toInt().toString() : kg.toString();

  /// Sender / receiver under the route: name · phone, or a prompt to add them.
  Widget _contactRow({required bool sender}) {
    final name = (sender ? _senderName : _receiverName).text.trim();
    final phone = (sender ? _senderPhone : _receiverPhone).text.trim();
    final badPhone = !sender && phone.isNotEmpty && indianMobile(phone) == null;
    final complete = name.isNotEmpty && phone.isNotEmpty && !badPhone;
    final shown = [name, phone].where((s) => s.isNotEmpty).join(' · ');
    return RideTile(
      onTap: () => _editContact(sender: sender),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(children: [
        Icon(sender ? Icons.person_outline : Icons.person_pin_circle_outlined, size: 20, color: RideUi.ink(context)),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(sender ? 'Sender'.tr : (badPhone ? 'Receiver · check the mobile number'.tr : complete ? 'Receiver'.tr : 'Receiver · required'.tr),
            maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 12)),
          Text(shown.isNotEmpty ? shown : (sender ? 'Add sender contact'.tr : 'Add receiver contact'.tr),
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: shown.isNotEmpty
              ? RideUi.body(context, size: 14, weight: FontWeight.w700)
              : RideUi.body(context, size: 14, weight: FontWeight.w600).copyWith(color: RideUi.muted(context))),
        ])),
        const SizedBox(width: 8),
        Text(complete ? 'Edit'.tr : 'Add'.tr, style: RideUi.body(context, size: 12.5, weight: FontWeight.w800).copyWith(color: RideUi.accent(context))),
      ]),
    );
  }

  /// Name + phone in a small sheet, edited in place.
  Future<void> _editContact({required bool sender}) async {
    if (sender) _senderTouched = true;
    final name = sender ? _senderName : _receiverName;
    final phone = sender ? _senderPhone : _receiverPhone;
    await showModalBottomSheet<void>(context: context, isScrollControlled: true, useSafeArea: true,
      backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => ParcelContactSheet(
        sender: sender, name: name, phone: phone,
        onChanged: () { if (mounted) setState(() {}); },
      ));
    if (mounted) setState(() {});
  }

  // Opens on the point being edited, else the pickup. It used to open on a
  // hard-coded Ahmedabad point wherever the rider was.
  void _openMap({required bool pickup}) => setState(() {
    final lat = pickup ? _pLat : (_dLat ?? _pLat), lng = pickup ? _pLng : (_dLng ?? _pLng);
    if (lat != null && lng != null) _center = LatLng(lat, lng);
    _pickingPickup = pickup; _mapAddr = ''; _showMap = true;
  });

  void _showConfirm() {
    final v = _vehicles.firstWhere((x) => x['name'] == _selectedVehicle, orElse: () => {});
    final raw = (v['imageUrl'] as String?) ?? '';
    final pay = _cod ? 'Cash'.tr : (_paymentMode == 'online' ? 'Online'.tr : (_paymentMode == 'wallet' ? 'Wallet'.tr : 'Cash'.tr));
    final codAmt = double.tryParse(_codAmount.text) ?? 0;
    showModalBottomSheet(context: context, isScrollControlled: true, backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SingleChildScrollView(
        padding: EdgeInsets.only(left: 16, right: 16, top: 10, bottom: 16 + MediaQuery.of(ctx).viewPadding.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SheetHandle(bottom: 14),
          Text('Confirm parcel'.tr, style: RideUi.title(ctx, size: 22)),
          const SizedBox(height: 14),
          SummaryVehicleTile(
            leading: VehicleThumb(networkUrl: raw.isEmpty ? '' : AppConfig.imageUrl(raw), fallbackIcon: Icons.local_shipping, size: 48),
            name: _selectedVehicle ?? '',
            caption: _itemShown(_itemLabel),
            price: '₹${v['fare'] ?? 0}',
          ),
          const SizedBox(height: 14),
          TripRouteSummary(pickup: _pickupCtrl.text, drop: _dropCtrl.text, fontSize: 13.5),
          const RideDivider(vertical: 12),
          SummaryRow('From'.tr, '${_senderName.text} · ${_senderPhone.text}'),
          SummaryRow('To'.tr, '${_receiverName.text} · ${_receiverPhone.text}'),
          SummaryRow('Item'.tr, _itemShown(_itemLabel)),
          if (_cod) SummaryRow('COD (receiver pays)'.tr, '₹${_kg(codAmt)}'),
          if (_scheduledAt != null) SummaryRow('Pickup'.tr, serviceDateTime(_scheduledAt!)),
          SummaryRow('Payment'.tr, pay),
          const RideDivider(vertical: 6),
          SummaryRow('Total'.tr, '₹${v['fare'] ?? 0}', bold: true),
          const SizedBox(height: 16),
          PrimaryRideButton(
            label: 'Confirm & Find Driver'.tr,
            onPressed: () { Navigator.pop(ctx); _confirmParcel(); },
          ),
        ])));
  }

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
  Widget _info(String t) => NoticeRow(t, tone: NoticeTone.warning);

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

  Widget _chip(String t) => ServiceChip(label: t.tr, icon: _itemIcons[t], selected: _itemType == t, onTap: () => setState(() => _itemType = t));

  Widget _field(String label, String hint, TextEditingController ctrl, IconData icon, {bool num = false, bool phone = false, VoidCallback? onChange}) => LabeledField(
    label: label, hint: hint, controller: ctrl, icon: icon,
    keyboardType: num ? TextInputType.number : phone ? TextInputType.phone : TextInputType.text,
    onChanged: (_) { setState(() {}); onChange?.call(); });

  Widget _vehicleCard(Map<String, dynamic> v) {
    final sel = _selectedVehicle == v['name'];
    final raw = (v['imageUrl'] as String?) ?? '';
    final img = raw.isEmpty ? '' : AppConfig.imageUrl(raw);
    return VehicleOptionRow(
      selected: sel,
      onTap: () => setState(() => _selectedVehicle = v['name'] as String?),
      leading: VehicleThumb(networkUrl: img, fallbackIcon: Icons.local_shipping),
      name: v['name']?.toString() ?? '',
      subtitle: v['etaMin'] != null ? 'Pickup in ~{n} min'.trf({'n': v['etaMin']}) : null,
      price: '₹${v['fare'] ?? 0}',
      surgeMultiplier: v['surgeMultiplier'] is num ? v['surgeMultiplier'] as num : null,
      surgeReason: v['surgeReason'] as String?,
    );
  }

  Widget _toggleTile(String label, String caption, IconData icon, bool val, ValueChanged<bool> onChanged) => RideTile(
    onTap: () => onChanged(!val),
    padding: const EdgeInsets.only(left: 14, right: 6, top: 6, bottom: 6),
    child: Row(children: [
      Icon(icon, size: 20, color: RideUi.ink(context)),
      const SizedBox(width: 12),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(label, style: RideUi.body(context, size: 14.5, weight: FontWeight.w700)),
        Text(caption, maxLines: 2, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 12)),
      ])),
      Switch(value: val, onChanged: onChanged, activeTrackColor: RideUi.navy),
    ]));
}

/// Name + phone of the sender or receiver, in a keyboard-safe sheet.
///
/// The sheet rides on top of the keyboard as one block (the inset is padding
/// OUTSIDE the scroll view), and the keyboard opens with the sheet on the first
/// empty field, so the layout has settled before the rider taps anything; the
/// keyboard action moves name to phone instead of a second tap on a field that
/// is still moving.
class ParcelContactSheet extends StatefulWidget {
  final bool sender;
  final TextEditingController name;
  final TextEditingController phone;
  final VoidCallback onChanged;
  const ParcelContactSheet({super.key, required this.sender, required this.name, required this.phone, required this.onChanged});

  @override
  State<ParcelContactSheet> createState() => _ParcelContactSheetState();
}

class _ParcelContactSheetState extends State<ParcelContactSheet> {
  final _nameFocus = FocusNode();
  final _phoneFocus = FocusNode();

  @override
  void dispose() {
    _nameFocus.dispose();
    _phoneFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sender = widget.sender;
    final mq = MediaQuery.of(context);
    return AnimatedPadding(
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      padding: EdgeInsets.only(bottom: mq.viewInsets.bottom),
      child: SingleChildScrollView(
        padding: EdgeInsets.only(left: 16, right: 16, top: 10, bottom: 16 + mq.viewPadding.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SheetHandle(bottom: 14),
          Text(sender ? 'Sender contact'.tr : 'Receiver contact'.tr, style: RideUi.title(context, size: 20)),
          const SizedBox(height: 4),
          Text(sender ? 'The driver collects the parcel from this person'.tr : 'The driver hands the parcel to this person'.tr,
            style: RideUi.caption(context, size: 13)),
          const SizedBox(height: 16),
          LabeledField(label: 'Name'.tr, hint: sender ? 'Sender name'.tr : 'Receiver name'.tr, controller: widget.name,
            icon: Icons.person_outline, focusNode: _nameFocus, autofocus: widget.name.text.isEmpty,
            textInputAction: TextInputAction.next,
            onSubmitted: (_) => _phoneFocus.requestFocus(),
            onChanged: (_) => widget.onChanged()),
          const SizedBox(height: 12),
          LabeledField(label: 'Phone'.tr, hint: sender ? 'Sender phone'.tr : 'Receiver phone'.tr, controller: widget.phone,
            icon: Icons.phone_outlined, keyboardType: TextInputType.phone, focusNode: _phoneFocus,
            autofocus: widget.name.text.isNotEmpty && widget.phone.text.isEmpty,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => Navigator.pop(context),
            onChanged: (_) { setState(() {}); widget.onChanged(); }),
          // The receiver's number is how the parcel reaches them (OTP, the
          // "incoming parcels" list): it must be a real Indian mobile.
          if (!sender && widget.phone.text.trim().isNotEmpty && indianMobile(widget.phone.text) == null)
            Padding(
              padding: const EdgeInsets.only(top: 6, left: 4),
              child: Text('Enter a valid 10-digit mobile number'.tr,
                  key: const ValueKey('receiver-phone-error'),
                  style: RideUi.caption(context, size: 12.5).copyWith(color: Theme.of(context).colorScheme.error)),
            ),
          const SizedBox(height: 16),
          PrimaryRideButton(label: 'Done'.tr, onPressed: () => Navigator.pop(context)),
        ]),
      ),
    );
  }
}
