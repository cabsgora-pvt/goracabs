import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import '../config/app_config.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import 'trip_detail_screen.dart';
import '../services/api_service.dart';
import '../utils/vehicle_art.dart';
import '../utils/fare_lines.dart';
import '../utils/map_markers.dart';
import '../utils/receipt.dart';
import '../utils/trip_map.dart';
import '../widgets/hire_extras.dart';
import '../widgets/premium.dart';
import '../widgets/ride_ui/ride_ui.dart';
import 'invoice_screen.dart';
import 'hire_driver_booking_details_screen.dart';
import 'rating_screen.dart';
import '../utils/map_styles.dart';

/// A finished hire's bill when it was charged anything beyond its fare
/// (extra hours, night, food, overnight — all inside hireFinalFare): the
/// base fare, those extras, waiting, tip and coupon, adding up to the trip's
/// total (the row's amount, [TripReceipt.total]). Anything the parts do not
/// explain is one "Other charges" / "Adjustment" line, never hidden. Empty
/// for a hire with no extras (or a cancelled one).
List<FareLine> hireChargeLines(Map<String, dynamic> ride) {
  int n(String k) => (ride[k] as num?)?.round() ?? 0;
  final r = TripReceipt.from(ride);
  final extras = [
    FareLine('Extra hours'.tr, n('hireExtraCharge')),
    FareLine('Night charge'.tr, n('hireNightCharge')),
    FareLine('Food allowance'.tr, n('hireFoodCharge')),
    FareLine('Overnight stay'.tr, n('hireOvernightCharge')),
  ].where((l) => l.amount > 0).toList();
  if (extras.isEmpty || r.isCancelled) return const [];
  final lines = [
    FareLine('Base fare'.tr, n('baseFare')),
    ...extras,
    if (r.waiting > 0) FareLine('Waiting charge'.tr, r.waiting),
    if (r.tip > 0) FareLine('Tip'.tr, r.tip),
    if (r.couponOff > 0) FareLine('Coupon'.tr, -r.couponOff),
  ];
  final rest = r.total - lines.fold<num>(0, (a, l) => a + l.amount);
  if (rest.abs() >= 1) lines.add(FareLine(rest > 0 ? 'Other charges'.tr : 'Adjustment'.tr, rest));
  return lines;
}

/// "Your trips": every booking the rider has made, newest first, across all
/// services (rides, parcels, rentals, intercity, hire a driver), in one list.
///
/// The old screen split them into collapsed per-service accordions and had no
/// section for parcels at all, so parcels, and anything in a closed section,
/// never showed.
class RideHistoryScreen extends StatefulWidget {
  const RideHistoryScreen({super.key});

  @override
  State<RideHistoryScreen> createState() => _RideHistoryScreenState();
}

/// Filter chips: label to service values (null = everything).
const _filters = <String, List<String>?>{
  'All': null,
  'Rides': ['taxi'],
  'Parcels': ['delivery'],
  'Rentals': ['rental'],
  'Intercity': ['outstation'],
  'Hire driver': ['hire_driver'],
};

/// How many trips one page of the history asks for.
const kHistoryPageSize = 20;

class _RideHistoryScreenState extends State<RideHistoryScreen> {
  List<Map<String, dynamic>> _myRides = [];
  bool _loadingRides = true;
  String _filter = 'All';
  // Paging (/rides/user?limit=20&page=N → hasMore): the next page loads as the
  // rider nears the end of the list, or from the "Load more" button.
  int _page = 0;
  bool _hasMore = false;
  bool _loadingMore = false;
  bool _moreFailed = false;

  @override
  void initState() {
    super.initState();
    _loadMyRides();
  }

  /// The first page again (open, pull to refresh).
  Future<void> _loadMyRides() => _loadPage(1);

  /// The page after the last one loaded, once at a time.
  Future<void> _loadMore() async {
    if (!_hasMore || _loadingMore || _loadingRides) return;
    await _loadPage(_page + 1);
  }

  Future<void> _loadPage(int page) async {
    if (page > 1) setState(() { _loadingMore = true; _moreFailed = false; });
    try {
      final res = await ApiService.getMyRides(limit: kHistoryPageSize, page: page);
      final list = res['rides'];
      if (!mounted) return;
      if (list is! List) {
        // An error answer: keep what is listed; a later page can be retried.
        setState(() { _loadingRides = false; _loadingMore = false; _moreFailed = page > 1; });
        return;
      }
      final parsed = _parseRides(list);
      setState(() {
        if (page == 1) {
          _myRides = parsed;
        } else {
          // A ride booked meanwhile shifts the pages by one; never list it twice.
          final ids = {for (final r in _myRides) r['id']};
          _myRides = [..._myRides, ...parsed.where((r) => !ids.contains(r['id']))];
        }
        _page = page;
        _hasMore = res['hasMore'] == true;
        _loadingRides = false;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() { _loadingRides = false; _loadingMore = false; _moreFailed = page > 1; });
    }
  }

  List<Map<String, dynamic>> _parseRides(List list) {
        // Parsed ride by ride: one record with an unexpected field must not
        // take every other trip off the screen with it.
        return list.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).map<Map<String, dynamic>?>((r) {
          try {
          final svc = _strOf(r['service']) ?? 'taxi';
          final num fare = (r['fare'] is num) ? r['fare'] as num : (num.tryParse('${r['fare'] ?? ''}') ?? 0);
          final num tip = (r['tip'] is num) ? r['tip'] as num : 0;
          final num total = (r['totalFare'] is num) ? r['totalFare'] as num : (fare + tip);
          final status = (r['status'] ?? '').toString();
          final dr = r['driver'] is Map ? Map<String, dynamic>.from(r['driver'] as Map) : null;
          final driverPic = (dr?['profilePicUrl'] ?? '').toString();
          final row = <String, dynamic>{
            'id': r['_id']?.toString() ?? '',
            'date': r['createdAt'] != null
                ? _formatDate(r['createdAt'].toString())
                : '',
            'from': (r['pickupAddress'] ?? '').toString(),
            'to': (r['dropAddress'] ?? '').toString(),
            'riderName': (r['riderName'] ?? '').toString(),
            'driver': (dr?['name'] ?? r['driverName'] ?? '—').toString(),
            'driverPic': driverPic.isEmpty ? '' : AppConfig.imageUrl(driverPic),
            'driverVehicleModel': (dr?['vehicleModel'] ?? '').toString(),
            'driverVehicleNumber': (dr?['vehicleNumber'] ?? '').toString(),
            'driverRatingVal': _numOf(dr?['rating'])?.toDouble() ?? 0,
            // The whole driver object, for the full card in Trip details.
            'driverInfo': dr,
            'fare': '₹$total',
            'baseFare': fare,
            'tip': tip,
            'total': total,
            'status': status == 'completed'
                ? 'Completed'
                : status == 'cancelled'
                    ? 'Cancelled'
                    : status,
            'rating': _numOf(r['driverRating'])?.toDouble() ?? 0,
            'createdAt': (r['createdAt'] ?? '').toString(),
            // When the ride ended ("Lost an item?" is offered for 7 days).
            'completedAt': (r['completedAt'] ?? '').toString(),
            'vehicle': (r['vehicleType'] ?? '').toString(),
            // null when the record has no point (a hire with no drop, an old
            // record): the maps leave it out instead of pinning 0,0 off Africa.
            'pickupLat': _coord(r['pickupLat']),
            'pickupLng': _coord(r['pickupLng']),
            'dropLat': _coord(r['dropLat']),
            'dropLng': _coord(r['dropLng']),
            // Receipt fields (utils/receipt.dart reads them).
            'rawStatus': status,
            'paymentStatus': (r['paymentStatus'] ?? '').toString(),
            'couponCode': (r['couponCode'] ?? '').toString(),
            'couponDiscount': _numOf(r['couponDiscount'])?.toInt() ?? 0,
            'waitingChargeTotal': _numOf(r['waitingChargeTotal'])?.toInt() ?? 0,
            'cancellationFee': _numOf(r['cancellationFee'])?.toInt() ?? 0,
            'cancellationReason': (r['cancellationReason'] ?? '').toString(),
            'cancelledBy': (r['cancelledBy'] ?? '').toString(),
            'stops': TripReceipt.stopsOf(r),
            'amountDue': _numOf(r['amountDue']),
            'hireFinalFare': _numOf(r['hireFinalFare'])?.toInt() ?? 0,
            'deliveryFinalFare': _numOf(r['deliveryFinalFare'])?.toInt() ?? 0,
            'routePolyline': _strOf(r['routePolyline']) ?? '',
            'service': svc,
            'tripType': _strOf(r['tripType']) ?? 'one_way',
            'numPassengers': _numOf(r['numPassengers'])?.toInt() ?? 0,
            'duration': _numOf(r['duration'])?.toInt() ?? 0,
            'distance': _numOf(r['distance'])?.toDouble() ?? 0,
            'paymentMode': (r['paymentMode'] ?? 'cash').toString(),
            'vehicleImageUrl': _strOf(r['vehicleImageUrl']) ?? '',
            // Rental extras
            'packageHours': _numOf(r['packageHours'])?.toInt() ?? 0,
            'packageKm': _numOf(r['packageKm'])?.toInt() ?? 0,
            'actualHours': _numOf(r['actualHours'])?.toDouble() ?? 0,
            'actualKm': _numOf(r['actualKm'])?.toDouble() ?? 0,
            'extraHoursCharge': _numOf(r['extraHoursCharge'])?.toInt() ?? 0,
            'extraKmCharge': _numOf(r['extraKmCharge'])?.toInt() ?? 0,
            'nightChargeRental': _numOf(r['nightChargeRental'])?.toInt() ?? 0,
            'finalFare': _numOf(r['finalFare'])?.toInt() ?? 0,
            // Outstation extras
            'nightHaltCharge': _numOf(r['nightHaltCharge'])?.toInt() ?? 0,
            'emptyReturnCharge': _numOf(r['emptyReturnCharge'])?.toInt() ?? 0,
            'tollCharge': _numOf(r['tollCharge'])?.toInt() ?? 0,
            // A round trip's km above what its fare covered, billed at the end
            // (server lib/round-trip): inside totalFare, its own "Extra km"
            // line in Trip details and its shared text (utils/receipt.dart).
            'rtExtraKmCharge': _numOf(r['rtExtraKmCharge'])?.round() ?? 0,
            'rtExtraKm': _numOf(r['rtExtraKm'])?.round() ?? 0,
            'rtExtraKmRate': _numOf(r['rtExtraKmRate']) ?? 0,
            'rtIncludedKm': _numOf(r['rtIncludedKm'])?.round() ?? 0,
            // Admin's toll per km and airport / station parking: inside the
            // total, each its own line on the bill (utils/receipt.dart).
            'autoToll': _numOf(r['autoToll'])?.toInt() ?? 0,
            'parkingCharge': _numOf(r['parkingCharge'])?.toInt() ?? 0,
            'parkingLines': (r['parkingLines'] is List ? r['parkingLines'] as List : null) ?? const [],
            'tolls': (r['tolls'] is List ? r['tolls'] as List : null) ?? const [],
            // Hire extras
            'hireTotalHours': _numOf(r['hireTotalHours'])?.toInt() ?? 0,
            'hirePerHour': _numOf(r['hirePerHour'])?.toInt() ?? 0,
            'transmission': (r['transmission'] ?? '').toString(),
            'hireStartAt': (r['hireStartAt'] ?? '').toString(),
            'hireEndAt': (r['hireEndAt'] ?? '').toString(),
            // What the hire was billed beyond its fare (all inside
            // hireFinalFare), and the zone's rates at booking (older rides:
            // none).
            'hireExtraHours': _numOf(r['hireExtraHours'])?.toInt() ?? 0,
            'hireExtraCharge': _numOf(r['hireExtraCharge'])?.round() ?? 0,
            'hireNightCharge': _numOf(r['hireNightCharge'])?.round() ?? 0,
            'hireFoodCharge': _numOf(r['hireFoodCharge'])?.round() ?? 0,
            'hireOvernightCharge': _numOf(r['hireOvernightCharge'])?.round() ?? 0,
            'hireRates': r['hireRates'] is Map ? Map<String, dynamic>.from(r['hireRates'] as Map) : null,
            // Delivery extras
            'senderName': (r['senderName'] ?? '').toString(),
            'receiverName': (r['receiverName'] ?? '').toString(),
            'itemType': (r['itemType'] ?? '').toString(),
            'weightKg': _numOf(r['weightKg'])?.toDouble() ?? 0,
            'packageSize': (r['packageSize'] ?? '').toString(),
            'isFragile': r['isFragile'] == true,
            'codAmount': _numOf(r['codAmount'])?.toInt() ?? 0,
            'parcelPhotos': (r['parcelPhotos'] is List ? r['parcelPhotos'] as List : null) ?? [],
            'deliveryProofPhoto': (r['deliveryProofPhoto'] ?? '').toString(),
          };
          // The row's amount: after the coupon (and tolls); a cancelled trip
          // keeps its struck-through fare, or shows its fee when it had one.
          final receipt = TripReceipt.from(row);
          if (!receipt.isCancelled) {
            row['fare'] = '₹${receipt.total}';
          } else if (receipt.cancellationFee > 0) {
            row['fare'] = '₹${receipt.cancellationFee}';
          }
          return row;
          } catch (e) {
            debugPrint('ride history: skipped a ride that did not parse: $e');
            return null;
          }
        }).whereType<Map<String, dynamic>>().toList();
  }

  static num? _numOf(dynamic v) => v is num ? v : num.tryParse('${v ?? ''}');

  /// A real coordinate, or null (missing, non-finite, or the 0 placeholder).
  static double? _coord(dynamic v) {
    final d = _numOf(v)?.toDouble();
    return d == null || !d.isFinite || d == 0 ? null : d;
  }
  static String? _strOf(dynamic v) => v == null ? null : v.toString();

  String _formatDate(String iso) {
    try {
      final d = DateTime.parse(iso).toLocal();
      return '${d.day}/${d.month}/${d.year}, ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    } catch (_) {
      return iso;
    }
  }

  // Open a bottom sheet with a static map showing the saved trip polyline
  void _showRouteReplay(Map<String, dynamic> ride) {
    final m = TripMapPoints.of(ride);
    final center = m.center;
    if (center == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No route was recorded for this trip'.tr)));
      return;
    }
    final pickup = m.pickup, drop = m.drop, pts = m.route;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) {
        final size = MediaQuery.of(ctx).size;
        return SizedBox(
          height: size.height * 0.7,
          child: Column(
            children: [
              Center(
                child: Container(
                  width: 40, height: 4,
                  margin: const EdgeInsets.symmetric(vertical: 10),
                  decoration: BoxDecoration(color: RideUi.divider(context), borderRadius: BorderRadius.circular(2)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Row(children: [
                  Icon(Icons.route, color: RideUi.accent(context)),
                  const SizedBox(width: 8),
                  Expanded(child: Text('Trip Route'.tr, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
                  IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close)),
                ]),
              ),
              Expanded(
                child: PlaceGlyphs(builder: (context, glyphs) => GoogleMap(style: mapStyleFor(context), 
                  initialCameraPosition: CameraPosition(target: center, zoom: 13),
                  onMapCreated: (c) {
                    final b = m.bounds;
                    if (b != null) {
                      // Slight delay so the map is laid out before camera animates
                      Future.delayed(const Duration(milliseconds: 300), () {
                        c.animateCamera(CameraUpdate.newLatLngBounds(b, 60));
                      });
                    }
                  },
                  myLocationEnabled: false,
                  myLocationButtonEnabled: false,
                  zoomControlsEnabled: true,
                  markers: {
                    if (pickup != null)
                      Marker(markerId: const MarkerId('pickup'), position: pickup, anchor: glyphs.pickupAnchor, icon: glyphs.pickup, infoWindow: InfoWindow(title: 'Pickup'.tr, snippet: ride['from']?.toString())),
                    if (drop != null)
                      Marker(markerId: const MarkerId('drop'),   position: drop, anchor: glyphs.dropAnchor, icon: glyphs.drop,   infoWindow: InfoWindow(title: 'Drop'.tr,   snippet: ride['to']?.toString())),
                  },
                  polylines: {
                    if (pts.length >= 2)
                      Polyline(polylineId: const PolylineId('route'), points: pts, color: AppTheme.primaryBlue, width: 5),
                  },
                )),
              ),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: Theme.of(context).cardColor, border: Border(top: BorderSide(color: RideUi.divider(context)))),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [const Icon(Icons.radio_button_checked, size: 14, color: Colors.green), const SizedBox(width: 8), Expanded(child: Text(ride['from']?.toString() ?? '', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)))]),
                  const SizedBox(height: 6),
                  Row(children: [const Icon(Icons.location_on, size: 14, color: Colors.red), const SizedBox(width: 8), Expanded(child: Text(ride['to']?.toString() ?? '', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)))]),
                  const SizedBox(height: 8),
                  Row(children: [
                    Text(ride['date']?.toString() ?? '', style: TextStyle(fontSize: 11, color: RideUi.muted(context))),
                    const Spacer(),
                    Text(ride['fare']?.toString() ?? '', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: RideUi.accent(context))),
                  ]),
                ]),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final services = _filters[_filter];
    final rides = services == null ? _myRides : _myRides.where((r) => services.contains(r['service'])).toList();
    // Only the chips for services the rider has actually used.
    final used = _myRides.map((r) => r['service']).toSet();
    final chips = _filters.entries.where((e) => e.value == null || e.value!.any(used.contains)).map((e) => e.key).toList();
    // As a home tab there is nothing to go back to; as a pushed page there is.
    final canPop = Navigator.of(context).canPop();
    return Scaffold(
      backgroundColor: Premium.page(context),
      body: Column(children: [
        if (canPop) const ServiceBackBar() else const SafeArea(bottom: false, child: SizedBox(height: 12)),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _loadMyRides,
            // Near the end of the list: the next page.
            child: NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (n.metrics.axis == Axis.vertical && n.metrics.extentAfter < 400 && _hasMore && !_loadingMore) {
                  // After the frame: a notification can arrive mid-layout.
                  WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _loadMore(); });
                }
                return false;
              },
              child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                ServiceTitle(title: 'Your trips'.tr),
                if (!_loadingRides && _myRides.isNotEmpty) _summaryStrip(),
                if (!_loadingRides && chips.length > 2) ...[
                  SizedBox(
                    height: 40,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: chips.map((c) => Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ServiceChip(label: c.tr, selected: _filter == c, onTap: () => setState(() => _filter = c)),
                      )).toList(),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (_loadingRides)
                  const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
                else if (rides.isEmpty)
                  _empty()
                else
                  for (final r in rides)
                    PremiumCard(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                      child: _buildRideCard(r),
                    ),
                if (!_loadingRides && _hasMore) _moreFooter(),
              ],
            ),
            ),
          ),
        ),
      ]),
    );
  }

  /// "12 trips · 9 completed" over the loaded rides — a quiet overview.
  Widget _summaryStrip() {
    final done = _myRides.where((r) => (r['status'] ?? '').toString() == 'Completed').length;
    Widget stat(String value, String label) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(value, style: Premium.figure(context, size: 24)),
            const SizedBox(height: 2),
            Text(label.toUpperCase(), style: Premium.overline(context)),
          ]),
        );
    return PremiumCard(
      key: const ValueKey('history-summary'),
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
      child: Row(children: [
        stat('${_myRides.length}${_hasMore ? '+' : ''}', 'Trips'.tr),
        Container(width: 1, height: 34, color: Premium.hairline(context)),
        const SizedBox(width: 18),
        stat('$done', 'Completed'.tr),
      ]),
    );
  }

  /// The end of what is loaded: a spinner while the next page comes, else a
  /// button (also the retry after a failed page).
  Widget _moreFooter() => Padding(
    key: const ValueKey('history-more'),
    padding: const EdgeInsets.only(top: 12),
    child: Center(
      child: _loadingMore
          ? const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.4))
          : TextButton(
              onPressed: _loadMore,
              child: Text(_moreFailed ? 'Could not load more — try again'.tr : 'Load more trips'.tr,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
    ),
  );

  Widget _empty() => Padding(
    padding: const EdgeInsets.only(top: 48),
    child: Column(children: [
      Container(
        width: 72, height: 72,
        decoration: BoxDecoration(color: RideUi.tile(context), shape: BoxShape.circle),
        child: Icon(Icons.receipt_long_outlined, size: 32, color: RideUi.muted(context)),
      ),
      const SizedBox(height: 14),
      Text('No trips yet'.tr, style: RideUi.title(context, size: 17)),
      const SizedBox(height: 4),
      Text('Your rides, parcels and bookings will appear here'.tr, textAlign: TextAlign.center, style: RideUi.caption(context, size: 13)),
    ]),
  );

  // Build the hire-driver booking summary from a REAL ride record.
  Widget _hireSummary(Map<String, dynamic> ride) {
    final id = ride['id']?.toString() ?? '';
    return HireDriverBookingDetailsScreen(
      inquiryId: id.length >= 6 ? 'HRD${id.substring(id.length - 6).toUpperCase()}' : 'HRD',
      pickupLocation: ride['from']?.toString() ?? '',
      dropLocation: ride['to']?.toString() ?? '',
      carType: (ride['vehicle']?.toString().isNotEmpty ?? false) ? ride['vehicle'].toString() : 'Car'.tr,
      hireDuration: '{h} hr'.trf({'h': ride['hireTotalHours'] ?? 0}),
      package: _hireDays(ride) > 1 ? '{n} Days'.trf({'n': _hireDays(ride)}) : '{n} Day'.trf({'n': _hireDays(ride)}),
      price: ride['fare']?.toString() ?? '₹0',
      tripStartDate: _isoDmy(ride['hireStartAt']) ?? _dateOnly(ride['date']),
      tripTime: _isoTime(ride['hireStartAt']) ?? (_timeOnly(ride['date']) ?? ''),
      tripEndDate: _isoDmy(ride['hireEndAt']),
      noOfDays: '${_hireDays(ride)}',
      tripType: ride['tripType']?.toString() ?? 'one_way',
      gearType: _gearLabel(ride['transmission']),
      visitingLocation: ride['to']?.toString() ?? '',
      bookingDate: _dateOnly(ride['date']),
      bookingTime: _timeOnly(ride['date']),
      driverName: ride['driver']?.toString(),
      // No "Your Vehicle Details" here: a hire uses the rider's own car, which
      // the booking does not record — the driver's car is not theirs.
      rates: HireRates.from(ride['hireRates']),
      charges: hireChargeLines(ride),
    );
  }

  String _dateOnly(dynamic d) {
    final s = d?.toString() ?? '';
    return s.contains(',') ? s.split(',')[0].trim() : s;
  }

  String? _timeOnly(dynamic d) {
    final s = d?.toString() ?? '';
    if (!s.contains(',')) return null;
    final parts = s.split(',')[1].trim().split(':');
    if (parts.length < 2) return null;
    final h = int.tryParse(parts[0]) ?? 0;
    final ap = h >= 12 ? 'PM' : 'AM';
    final hh = h == 0 ? 12 : (h > 12 ? h - 12 : h);
    return '${hh.toString().padLeft(2, '0')}:${parts[1]} $ap';
  }

  String? _isoDmy(dynamic iso) {
    final d = DateTime.tryParse(iso?.toString() ?? '')?.toLocal();
    if (d == null) return null;
    return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
  }

  String? _isoTime(dynamic iso) {
    final d = DateTime.tryParse(iso?.toString() ?? '')?.toLocal();
    if (d == null) return null;
    final ap = d.hour >= 12 ? 'PM' : 'AM';
    final hh = d.hour == 0 ? 12 : (d.hour > 12 ? d.hour - 12 : d.hour);
    return '${hh.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')} $ap';
  }

  int _hireDays(Map<String, dynamic> ride) {
    final s = DateTime.tryParse(ride['hireStartAt']?.toString() ?? '');
    final e = DateTime.tryParse(ride['hireEndAt']?.toString() ?? '');
    if (s != null && e != null) {
      final d = e.difference(s).inDays;
      if (d > 0) return d;
    }
    final hrs = (ride['hireTotalHours'] as int?) ?? 0;
    return hrs > 0 ? ((hrs + 23) ~/ 24) : 1;
  }

  String _gearLabel(dynamic t) {
    final s = (t ?? '').toString().toLowerCase();
    if (s.contains('auto')) return 'Automatic';
    if (s.contains('man')) return 'Manual';
    return s.isEmpty ? 'Manual' : t.toString();
  }

  static const _serviceIcons = <String, IconData>{
    'taxi': Icons.directions_car,
    'delivery': Icons.local_shipping_outlined,
    'rental': Icons.timer_outlined,
    'outstation': Icons.route,
    'hire_driver': Icons.person_pin_outlined,
  };

  static String _serviceName(String s) => switch (s) {
    'delivery' => 'Parcel'.tr,
    'rental' => 'Rental'.tr,
    'outstation' => 'Intercity'.tr,
    'hire_driver' => 'Hire driver'.tr,
    _ => 'Ride'.tr,
  };

  /// "28 Oct · 3:59 PM" from the ride's own timestamp.
  static String _when(Map<String, dynamic> ride) {
    final d = DateTime.tryParse((ride['createdAt'] ?? '').toString())?.toLocal();
    if (d == null) return (ride['date'] ?? '').toString();
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final now = DateTime.now();
    final day = '${d.day} ${m[d.month - 1].tr}${d.year != now.year ? ' ${d.year}' : ''}';
    return '$day · ${RideUi.clock(d)}';
  }

  /// The row title: where the trip went.
  static String historyTitle(Map<String, dynamic> ride) {
    final to = (ride['to'] ?? '').toString().trim();
    final from = (ride['from'] ?? '').toString().trim();
    final short = (to.isNotEmpty ? to : from).split(',').first.trim();
    switch (ride['service']) {
      case 'delivery':
        final who = (ride['receiverName'] ?? '').toString().trim();
        return who.isNotEmpty ? 'Parcel to {name}'.trf({'name': who}) : (short.isNotEmpty ? 'Parcel to {name}'.trf({'name': short}) : 'Parcel'.tr);
      case 'rental':
        final h = ride['packageHours'];
        return h is num && h > 0 ? 'Rental · {h} hr'.trf({'h': h}) : 'Rental'.tr;
      case 'hire_driver':
        return short.isNotEmpty ? 'Driver hire · {place}'.trf({'place': short}) : 'Driver hire'.tr;
      case 'outstation':
        final f = from.split(',').first.trim();
        return f.isNotEmpty && short.isNotEmpty ? '$f → $short' : (short.isNotEmpty ? short : 'Intercity'.tr);
    }
    return short.isNotEmpty ? short : 'Ride'.tr;
  }

  Widget _statusChip(String status) {
    final s = status.toLowerCase();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final Color fg = s == 'completed'
        ? (dark ? const Color(0xFF4ADE80) : const Color(0xFF15803D))
        : s == 'cancelled' ? (dark ? const Color(0xFFF87171) : const Color(0xFFB91C1C)) : RideUi.ink(context);
    // 'Completed' / 'Cancelled' / a raw live status ('ongoing' → 'Ongoing'),
    // shown in the rider's language.
    final label = status.isEmpty ? '' : (status[0].toUpperCase() + status.substring(1)).tr;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(color: fg.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(8)),
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: fg)),
    );
  }

  void _openDetail(Map<String, dynamic> ride) => Navigator.push(context, MaterialPageRoute(builder: (_) =>
      ride['service'] == 'hire_driver' ? _hireSummary(ride) : TripDetailScreen(ride: ride)));

  Widget _buildRideCard(Map<String, dynamic> ride) {
    final status = (ride['status'] ?? '').toString();
    final isCancelled = status == 'Cancelled';
    final isCompleted = status == 'Completed';
    final service = (ride['service'] ?? 'taxi').toString();
    final img = (ride['vehicleImageUrl'] ?? '').toString();
    final vehicle = (ride['vehicle'] ?? '').toString();
    final icon = _serviceIcons[service] ?? Icons.directions_car;
    return InkWell(
      key: ValueKey('trip-${ride['id']}'),
      borderRadius: BorderRadius.circular(RideUi.radius),
      onTap: () => _openDetail(ride),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 56, height: 56,
            decoration: BoxDecoration(color: RideUi.tile(context), borderRadius: BorderRadius.circular(14)),
            child: img.isNotEmpty
                ? VehicleThumb(networkUrl: AppConfig.imageUrl(img), asset: vehicleArtAsset(vehicle), fallbackIcon: icon, size: 56)
                : Icon(icon, color: RideUi.ink(context), size: 26),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Text(historyTitle(ride), maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: RideUi.body(context, size: 15, weight: FontWeight.w700)),
                ),
                const SizedBox(width: 8),
                Text((ride['fare'] ?? '').toString(),
                    style: RideUi.body(context, size: 15, weight: FontWeight.w800)
                        // Struck through when nothing was owed; a fee shows plainly.
                        .copyWith(decoration: isCancelled && ((ride['cancellationFee'] as int?) ?? 0) <= 0
                            ? TextDecoration.lineThrough : null)),
              ]),
              const SizedBox(height: 3),
              Text(_when(ride), maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 12.5)),
              const SizedBox(height: 2),
              Row(children: [
                Expanded(
                  child: Text([_serviceName(service), if (vehicle.isNotEmpty && service != 'hire_driver') vehicle].join(' · '),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 12.5)),
                ),
                const SizedBox(width: 8),
                _statusChip(status),
              ]),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (!isCancelled) _action(Icons.receipt_long_outlined, 'Invoice'.tr, () {
                  // The invoice renders this real ride (and refreshes it from GET /rides/:id).
                  Navigator.push(context, MaterialPageRoute(builder: (context) => InvoiceScreen(ride: ride)));
                }),
                if (!isCancelled && service != 'hire_driver') _action(Icons.route, 'Route'.tr, () => _showRouteReplay(ride)),
                // Rate — only when the ride is completed AND not yet rated
                if (isCompleted && ((ride['rating'] as double?) ?? 0) <= 0)
                  _action(Icons.star_border_rounded, 'Rate'.tr, () => Navigator.push(context, MaterialPageRoute(builder: (_) => RatingScreen(
                    driverName: (ride['driver'] as String?) ?? 'Driver'.tr,
                    vehicleName: (ride['vehicle'] as String?) ?? '',
                    selectedTip: 0,
                    rideId: ride['id'] as String?,
                  )))),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _action(IconData icon, String label, VoidCallback onTap) => Material(
    color: RideUi.tile(context),
    borderRadius: BorderRadius.circular(16),
    child: InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 15, color: RideUi.ink(context)),
          const SizedBox(width: 4),
          Text(label, style: RideUi.body(context, size: 12, weight: FontWeight.w700)),
        ]),
      ),
    ),
  );
}
