import 'dart:async';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import '../config/app_config.dart';
import '../services/api_service.dart';
import '../utils/vehicle_art.dart';
import '../utils/net_errors.dart';
import '../services/location_service.dart';
import '../utils/ride_booking.dart';
import '../utils/service_fleet.dart';
import '../widgets/booking_for.dart';
import '../widgets/payment_coupon_bar.dart';
import '../widgets/ride_preferences.dart';
import '../widgets/ride_ui/ride_ui.dart';
import '../l10n/l10n.dart';
import '../utils/map_start.dart';
import '../utils/map_styles.dart';

/// A scheduled rental must start at least this far ahead. The server treats a
/// booking under 10 minutes ahead as "now" (it then blocks / is blocked by a
/// live ride); the extra minutes cover the time spent on the confirm sheet.
/// Sooner than this, the rider books "Now".
const kRentalScheduleLead = Duration(minutes: 15);

/// Why a scheduled start cannot be booked, or null when it can.
/// [date] / [time] are what the rider picked; [now] is the phone's clock.
String? rentalScheduleProblem(DateTime? date, TimeOfDay? time, DateTime now) {
  if (date == null && time == null) return 'Choose a date and a time for your rental, or pick Now to start right away.'.tr;
  if (date == null) return 'Choose a date for your rental.'.tr;
  if (time == null) return 'Choose a time for your rental.'.tr;
  final at = DateTime(date.year, date.month, date.day, time.hour, time.minute);
  if (!at.isAfter(now)) return 'That time has already passed. Pick a later time, or choose Now to start right away.'.tr;
  if (at.isBefore(now.add(kRentalScheduleLead))) {
    return 'Schedule at least {n} minutes ahead, or choose Now to start right away.'.trf({'n': kRentalScheduleLead.inMinutes});
  }
  return null;
}

class RentalScreen extends StatefulWidget {
  /// The pickup the rider pinned on the home map (address may be empty: it is
  /// then looked up). Given, it is the pickup — GPS does not replace it, and
  /// the packages and the booking are for that point. Without it the pickup is
  /// the phone's GPS position, as before.
  final String? initialPickupAddress;
  final double? initialPickupLat, initialPickupLng;
  const RentalScreen({super.key, this.initialPickupAddress, this.initialPickupLat, this.initialPickupLng});

  @override
  State<RentalScreen> createState() => _RentalScreenState();
}

class _RentalScreenState extends State<RentalScreen>
    with TickerProviderStateMixin, ServiceFleetMixin {
  // The pickup map shows rental vehicles only.
  @override
  String get fleetService => 'rental';
  @override
  LatLng? serviceFleetCenter() => _showMapPicker ? _pickerCenter : null;

  int _selectedHours = 4;
  String? _selectedVehicle;
  final _pickupController = TextEditingController();
  final _dropController = TextEditingController();
  // "Now" (the default) books for the current time and sends no departureAt;
  // "Schedule" needs both a date and a time, far enough ahead.
  bool _scheduled = false;
  DateTime? _selectedDate;
  TimeOfDay? _selectedTime;
  // Shown under the pickers once the rider tried to book with a bad schedule.
  String? _scheduleError;

  // ── Backend-wired state ──
  double? _pickupLat, _pickupLng;
  double? _dropLat, _dropLng;
  bool _loadingPackages = true;
  String? _packagesError;
  // Places autocomplete
  List<Map<String, dynamic>> _pickupSuggestions = [];
  List<Map<String, dynamic>> _dropSuggestions = [];
  Timer? _searchDebounce;
  // One Places session per search (renewed after a pick); _searchSeq drops an
  // older, slower answer; the rest is what the empty list says.
  final PlacesSession _places = PlacesSession();
  int _searchSeq = 0;
  bool _searching = false;
  bool _searchingPickup = true;
  String? _searchProblem;
  String _searchedQuery = '';
  int _packagesSeq = 0;
  bool _packagesOffline = false;
  // Map picker
  bool _showMapPicker = false;
  bool _pickingPickup = true;
  LatLng _pickerCenter = MapStart.point;
  GoogleMapController? _pickerMapController;
  String _pickerAddress = '';
  // Packages grouped by vehicle name → list of {hours, km, basePrice, extraHourRate, extraKmRate, commissionPercent, etaMin}
  Map<String, List<Map<String, dynamic>>> _packagesByVehicle = {};
  Map<String, dynamic>? _selectedPackage; // the chosen package map

  // ── Payment + coupon (UI-only) ──
  String _paymentMode = 'cash';
  String _couponCode = '';
  // Admin-defined ride preferences for rentals, and the keys the rider picked.
  List<RidePreference> _ridePrefs = const [];
  Set<String> _selectedPrefs = {};
  // Who the rental is for (the "Booking for" chip by the book button).
  BookingFor _bookingFor = const BookingFor.self();

  // The booked rental is tracked on ActiveRideScreen (see _confirmRental), so
  // this screen holds no live ride state.

  /// Pickup label shown when a pinned point has no address yet (and the
  /// lookup failed). Sent to the server in English (see [_pickupForServer]).
  static const _kPinnedLabel = 'Pinned location';

  bool get _pinned => widget.initialPickupLat != null && widget.initialPickupLng != null &&
      !(widget.initialPickupLat == 0 && widget.initialPickupLng == 0);

  /// The pickup text as sent to the server: an address, or the English
  /// placeholder (never its translation).
  String get _pickupForServer =>
      _pickupController.text == _kPinnedLabel.tr ? _kPinnedLabel : _pickupController.text;

  @override
  void initState() {
    super.initState();
    if (_pinned) {
      // The home pin is the pickup from the first frame.
      _pickupLat = widget.initialPickupLat;
      _pickupLng = widget.initialPickupLng;
      _pickupController.text = (widget.initialPickupAddress ?? '').trim();
    }
    _initLocationAndPackages();
    startServiceFleet();
    loadRidePreferences('rental').then((p) {
      if (mounted) setState(() => _ridePrefs = p);
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    disposeServiceFleet();
    _pickupController.dispose();
    _dropController.dispose();
    super.dispose();
  }

  Future<void> _initLocationAndPackages() async {
    if (_pinned) {
      // No GPS read: the packages are for the pinned point. Only its name may
      // still be needed (the pin moved faster than home's lookup).
      await Future<void>.value(); // off initState: the loads below set state
      if (!mounted) return;
      final lat = widget.initialPickupLat!, lng = widget.initialPickupLng!;
      final packages = _loadPackages();
      if (_pickupController.text.isEmpty) {
        final addr = await ApiService.reverseGeocode(lat, lng);
        if (mounted && _pickupLat == lat && _pickupLng == lng && _pickupController.text.isEmpty) {
          setState(() => _pickupController.text = addr.isNotEmpty ? addr : _kPinnedLabel.tr);
        }
      }
      await packages;
      return;
    }
    final pos = await LocationService.getCurrentLocation();
    if (pos != null) {
      _pickupLat = pos.latitude; _pickupLng = pos.longitude;
      final addr = await ApiService.reverseGeocode(pos.latitude, pos.longitude);
      if (mounted && addr.isNotEmpty) _pickupController.text = addr;
    }
    await _loadPackages();
  }

  Future<void> _loadPackages() async {
    if (!mounted) return;
    final seq = ++_packagesSeq;
    if (_pickupLat == null || _pickupLng == null) {
      setState(() { _loadingPackages = false; _packagesOffline = false; _packagesError = 'Location needed to load packages'.tr; });
      return;
    }
    // A reload (Retry, or a new pickup) shows the spinner again.
    setState(() { _loadingPackages = true; _packagesError = null; _packagesOffline = false; });
    try {
      final res = await ApiService.getRentalPackages(pickupLat: _pickupLat!, pickupLng: _pickupLng!);
      // A newer pickup's request owns the list now.
      if (!mounted || seq != _packagesSeq) return;
      if (res['error'] != null && res['available'] == null) {
        final f = classifyResponse(res);
        setState(() {
          _loadingPackages = false;
          _packagesOffline = f == LoadFailure.offline;
          _packagesError = loadFailureMessage(f, what: 'rental packages');
        });
        return;
      }
      if (res['available'] != true) {
        // The server's own message (translated when the app knows it).
        setState(() { _loadingPackages = false; _packagesError = (res['message'] ?? 'No packages available').toString().tr; });
        return;
      }
      final pkgs = (res['packages'] as List?) ?? [];
      final grouped = <String, List<Map<String, dynamic>>>{};
      for (final p in pkgs) {
        final m = Map<String, dynamic>.from(p as Map);
        final name = (m['vehicleTypeName'] as String?) ?? 'Vehicle';
        (grouped[name] ??= []).add(m);
      }
      setState(() {
        _packagesByVehicle = grouped;
        _loadingPackages = false;
        _packagesError = grouped.isEmpty ? 'No rental packages configured'.tr : null;
      });
    } catch (e) {
      if (!mounted || seq != _packagesSeq) return;
      final f = classifyFailure(e);
      setState(() {
        _loadingPackages = false;
        _packagesOffline = f == LoadFailure.offline;
        _packagesError = loadFailureMessage(f, what: 'rental packages');
      });
    }
  }

  // Debounced places autocomplete
  void _searchPlaces(String q, {required bool isPickup}) {
    _searchDebounce?.cancel();
    final seq = ++_searchSeq;
    if (q.trim().length < 2) {
      setState(() {
        if (isPickup) { _pickupSuggestions = []; } else { _dropSuggestions = []; }
        _searching = false; _searchProblem = null; _searchedQuery = '';
      });
      return;
    }
    setState(() {
      _searching = true; _searchingPickup = isPickup; _searchProblem = null;
      // Only one field's list shows at a time: typing in the other clears it.
      if (isPickup) { _dropSuggestions = []; } else { _pickupSuggestions = []; }
    });
    _searchDebounce = Timer(const Duration(milliseconds: 350), () async {
      // Bias towards the pickup (or the GPS fix it started from).
      final r = await ApiService.placesSearch(q, lat: _pickupLat, lng: _pickupLng, sessionToken: _places.token);
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        if (isPickup) { _pickupSuggestions = r.predictions; } else { _dropSuggestions = r.predictions; }
        _searching = false;
        _searchProblem = r.problem;
        _searchedQuery = q.trim();
      });
    });
  }

  /// The status line under the address fields while the active list is empty.
  Widget _searchStatus() {
    final list = _searchingPickup ? _pickupSuggestions : _dropSuggestions;
    if (list.isNotEmpty) return const SizedBox.shrink();
    if (_searching) return const SearchStatusLine(searching: true);
    if (_searchProblem != null) return SearchStatusLine(message: _searchProblem!.tr);
    final text = (_searchingPickup ? _pickupController : _dropController).text.trim();
    if (_searchedQuery.isNotEmpty && text.length >= 2) {
      return SearchStatusLine(message: 'No places found for "{q}"'.trf({'q': _searchedQuery}));
    }
    return const SizedBox.shrink();
  }

  Future<void> _selectSuggestion(Map<String, dynamic> s, {required bool isPickup}) async {
    final details = await ApiService.placeDetails(s['placeId'] as String? ?? '', sessionToken: _places.token);
    _places.renew(); // the pick ends this search session
    if (details == null || !mounted) return;
    // placeDetails returns numeric lat/lng or null, never an error map.
    final lat = ApiService.toDoubleOrNull(details['lat']), lng = ApiService.toDoubleOrNull(details['lng']);
    if (lat == null || lng == null) return;
    final a = '${details['address'] ?? ''}';
    final addr = a.isNotEmpty ? a : (s['description'] ?? '').toString();
    setState(() {
      if (isPickup) {
        _pickupLat = lat; _pickupLng = lng; _pickupController.text = addr; _pickupSuggestions = [];
      } else {
        _dropLat = lat; _dropLng = lng; _dropController.text = addr; _dropSuggestions = [];
      }
      _searchedQuery = ''; _searchProblem = null;
    });
    if (isPickup) _loadPackages(); // pickup changed → refresh packages for new zone
  }

  void _openMapPicker({required bool forPickup}) {
    final start = forPickup
        ? (_pickupLat != null ? LatLng(_pickupLat!, _pickupLng!) : _pickerCenter)
        : (_dropLat != null ? LatLng(_dropLat!, _dropLng!) : (_pickupLat != null ? LatLng(_pickupLat!, _pickupLng!) : _pickerCenter));
    setState(() { _pickingPickup = forPickup; _pickerCenter = start; _pickerAddress = ''; _showMapPicker = true; });
  }

  /// Books the rental and returns the server's answer; [bookAndTrack] reports a
  /// failure and opens the live ride screen on success.
  Future<Map<String, dynamic>> _bookRental(String clientRequestId, bool freshQuote) async {
    if (_pickupLat == null || _selectedPackage == null || _selectedVehicle == null) {
      return {'error': 'Choose a pickup point and a package first'.tr};
    }
    final p = _selectedPackage!;
    // Now: no departureAt at all — the server prices and dispatches it for the
    // current time. Schedule: the picked local time, checked again here.
    DateTime? startAt;
    if (_scheduled) {
      final problem = rentalScheduleProblem(_selectedDate, _selectedTime, DateTime.now());
      if (problem != null) return {'error': problem};
      startAt = DateTime(_selectedDate!.year, _selectedDate!.month, _selectedDate!.day,
          _selectedTime!.hour, _selectedTime!.minute);
    }
    final fare = _scaledPrice(p);         // hours × per-hour rate
    // A rental is priced by the server from the zone's packages (no quote), so
    // a fresh attempt needs nothing re-quoted.
    return ApiService.bookRide({
        'clientRequestId': clientRequestId,
        'pickupAddress': _pickupForServer,
        // A rental has no destination: no drop address, and the pickup point
        // as the drop coordinates (the server then skips the route lookup).
        'dropAddress': '',
        'pickupLat': _pickupLat, 'pickupLng': _pickupLng,
        'dropLat': _pickupLat, 'dropLng': _pickupLng,
        'service': 'rental',
        'vehicleType': _selectedVehicle,
        'fare': fare, // display only: the server prices the package and applies the coupon
        'packageHours': _selectedHours,     // the hours the user actually picked
        'packageKm': _scaledKm(p),          // scaled included km
        'extraHourRate': p['extraHourRate'] ?? _hourlyRate(p),
        'extraKmRate': p['extraKmRate'] ?? 0,
        'departureAt': ?startAt?.toUtc().toIso8601String(),
        'paymentMode': _paymentMode,
        if (_couponCode.isNotEmpty) 'couponCode': _couponCode,
        ..._bookingFor.toBody(),
        if (_selectedPrefs.isNotEmpty)
          'preferences': _ridePrefs.map((p) => p.key).where(_selectedPrefs.contains).toList(),
      });
  }

  /// Book once, from the button — never from a sheet builder — then track the
  /// rental on the live ride screen.
  ///
  /// A rental's coupon is applied by the server at booking, so its fare
  /// already includes the discount.
  /// bookAndTrack says whether the server applied the coupon, and if not, why —
  /// instead of quietly charging full price.
  Future<void> _confirmRental() => bookAndTrack(
    context,
    book: _bookRental,
  );

  // Picks the package for the selected vehicle whose hours best matches _selectedHours
  void _pickPackageForVehicle(String vehicle) {
    final list = _packagesByVehicle[vehicle] ?? [];
    if (list.isEmpty) { _selectedPackage = null; return; }
    // Exact hours match, else closest
    Map<String, dynamic> best = list.first;
    int bestDiff = (best['hours'] as num? ?? 0).toInt() - _selectedHours;
    bestDiff = bestDiff.abs();
    for (final p in list) {
      final diff = ((p['hours'] as num? ?? 0).toInt() - _selectedHours).abs();
      if (diff < bestDiff) { best = p; bestDiff = diff; }
    }
    _selectedPackage = best;
  }

  // Per-hour rate derived from the package (basePrice / package hours)
  int _hourlyRate(Map<String, dynamic> p) {
    final h = (p['hours'] as num? ?? 1).toInt();
    final base = (p['basePrice'] as num? ?? 0).toInt();
    return h > 0 ? (base / h).round() : base;
  }
  int _kmPerHour(Map<String, dynamic> p) {
    final h = (p['hours'] as num? ?? 1).toInt();
    final km = (p['km'] as num? ?? 0).toInt();
    return h > 0 ? (km / h).round() : km;
  }
  // Total price for the currently selected hours, scaled from the package rate
  int _scaledPrice(Map<String, dynamic> p) => _hourlyRate(p) * _selectedHours;
  int _scaledKm(Map<String, dynamic> p) => _kmPerHour(p) * _selectedHours;

  Map<String, dynamic> _getPackageData() {
    final p = _selectedPackage;
    // Display only: the booking sends the numbers, not these labels.
    if (p != null) {
      return {
        'duration': '{n} Hours'.trf({'n': _selectedHours}),
        'distance': '{km} km'.trf({'km': _scaledKm(p)}),
        'price': '₹${_scaledPrice(p)}',
        'icon': Icons.schedule,
        'color': const Color(0xFF0A3CC8),
      };
    }
    return {
      'duration': '{n} Hours'.trf({'n': _selectedHours}),
      'distance': '{km} km'.trf({'km': _selectedHours * 10}),
      'price': '₹—',
      'icon': Icons.schedule,
      'color': const Color(0xFF0A3CC8),
    };
  }

  @override
  Widget build(BuildContext context) {
    if (_showMapPicker) return _buildMapPicker();
    final selPrice = _selectedPackage != null ? _scaledPrice(_selectedPackage!) : null;
    return Scaffold(
      backgroundColor: RideUi.surface(context),
      body: Column(
        children: [
          const ServiceBackBar(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              children: [
                ServiceTitle(title: 'Rent by the hour'.tr, subtitle: 'One car and driver for as long as you need'.tr),
                RouteInputBlock(rows: [
                  RouteFieldRow(
                    marker: RouteMarkerKind.pickup,
                    trailing: MapPickAction(onTap: () => _openMapPicker(forPickup: true)),
                    // No fixed height: a fixed box clipped the text's descenders,
                    // and bareInput keeps the theme's outline out of the tile.
                    child: TextField(
                      controller: _pickupController,
                      onChanged: (q) => _searchPlaces(q, isPickup: true),
                      textAlignVertical: TextAlignVertical.center,
                      decoration: RideUi.bareInput(context, 'Enter pickup location'.tr),
                      style: RideUi.body(context, size: 14.5, weight: FontWeight.w600),
                    ),
                  ),
                  // No drop field: a rental has no fixed destination — the
                  // rider tells the driver where to go as the day goes on
                  // (and can add destinations on the live ride screen).
                ]),
                ..._pickupSuggestions.map((s) => _suggestionTile(s, isPickup: true)),
                _searchStatus(),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(children: [
                    Icon(Icons.alt_route_rounded, size: 16, color: RideUi.muted(context)),
                    const SizedBox(width: 6),
                    Expanded(child: Text('No destination needed — go anywhere within your package'.tr,
                        style: RideUi.caption(context, size: 12.5))),
                  ]),
                ),

                ServiceSection('Pickup time'.tr),
                ChoiceSegment<bool>(
                  options: [
                    ChoiceOption(false, 'Now'.tr, subtitle: 'Driver comes right away'.tr, icon: Icons.flash_on_rounded),
                    ChoiceOption(true, 'Schedule'.tr, subtitle: 'Pick a date & time'.tr, icon: Icons.event_outlined),
                  ],
                  selected: _scheduled,
                  onChanged: (v) => setState(() { _scheduled = v; _scheduleError = null; }),
                ),
                if (_scheduled) ...[
                  const SizedBox(height: 10),
                  LayoutBuilder(builder: (context, box) {
                    final date = PickerPill(
                      key: const ValueKey('rental-date'),
                      icon: Icons.calendar_today_outlined,
                      label: 'Date'.tr,
                      value: _selectedDate == null ? 'Select Date'.tr : serviceDate(_selectedDate!),
                      placeholder: _selectedDate == null,
                      chevron: false,
                      onTap: () async {
                        final now = DateTime.now();
                        final date = await showDatePicker(
                          context: context,
                          initialDate: _selectedDate ?? now,
                          firstDate: DateTime(now.year, now.month, now.day),
                          lastDate: now.add(const Duration(days: 365)),
                        );
                        if (date != null) {
                          setState(() { _selectedDate = date; _scheduleError = null; });
                        }
                      },
                    );
                    final time = PickerPill(
                      key: const ValueKey('rental-time'),
                      icon: Icons.access_time,
                      label: 'Time'.tr,
                      value: _selectedTime == null ? 'Select Time'.tr : _selectedTime!.format(context),
                      placeholder: _selectedTime == null,
                      chevron: false,
                      onTap: () async {
                        final time = await showTimePicker(
                          context: context,
                          initialTime: _selectedTime ??
                              TimeOfDay.fromDateTime(DateTime.now().add(kRentalScheduleLead + const Duration(minutes: 15))),
                        );
                        if (time != null) {
                          setState(() { _selectedTime = time; _scheduleError = null; });
                        }
                      },
                    );
                    // Side by side where there is room; stacked on the narrowest
                    // phones so neither value is cut to an ellipsis.
                    if (box.maxWidth < 330) {
                      return Column(children: [date, const SizedBox(height: 10), time]);
                    }
                    return Row(children: [
                      Expanded(child: date),
                      const SizedBox(width: 10),
                      Expanded(child: time),
                    ]);
                  }),
                  Padding(
                    padding: const EdgeInsets.only(top: 6, left: 4),
                    child: _scheduleError != null
                        ? Text(_scheduleError!, key: const ValueKey('rental-schedule-error'),
                            style: RideUi.caption(context, size: 12.5).copyWith(
                                color: Theme.of(context).colorScheme.error, fontWeight: FontWeight.w700))
                        : Text('At least {n} minutes from now'.trf({'n': kRentalScheduleLead.inMinutes}),
                            style: RideUi.caption(context, size: 12)),
                  ),
                ],

                ServiceSection('Select Package'.tr),
                StepperPill(
                  label: 'Select Hours'.tr,
                  caption: _selectedPackage != null
                      ? '{km} km included'.trf({'km': _scaledKm(_selectedPackage!)})
                      : 'Package duration'.tr,
                  value: '$_selectedHours',
                  onMinus: _selectedHours > 1
                      ? () {
                          setState(() => _selectedHours--);
                          if (_selectedVehicle != null) setState(() => _pickPackageForVehicle(_selectedVehicle!));
                        }
                      : null,
                  onPlus: _selectedHours < 12
                      ? () {
                          setState(() => _selectedHours++);
                          if (_selectedVehicle != null) setState(() => _pickPackageForVehicle(_selectedVehicle!));
                        }
                      : null,
                ),

                ServiceSection('Select Vehicle'.tr),
                if (_loadingPackages)
                  const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
                else if (_packagesError != null)
                  NoticeRow(_packagesError!,
                      tone: NoticeTone.warning,
                      icon: _packagesOffline ? Icons.wifi_off_rounded : Icons.info_outline,
                      onRetry: _loadPackages)
                else
                  // Rows straight from the backend package vehicle names (no hardcoded list)
                  ..._packagesByVehicle.keys.map(_buildVehicleCard),
                if (_ridePrefs.isNotEmpty) ...[
                  ServiceSection('Ride preferences'.tr, subtitle: 'Tell your driver what you need'.tr),
                  RidePreferenceChips(
                    preferences: _ridePrefs,
                    selected: _selectedPrefs,
                    showTitle: false,
                    onChanged: (s) => setState(() => _selectedPrefs = s),
                  ),
                ],
                const SizedBox(height: 12),
                CollapsibleInfo(
                  title: 'Package Benefits'.tr,
                  icon: Icons.verified_outlined,
                  children: [
                    InfoLine(Icons.alt_route, 'Unlimited stops within package'.tr),
                    InfoLine(Icons.lock_clock_outlined, 'Fixed pricing, no surge'.tr),
                    InfoLine(Icons.add_road, 'Extra km charges apply beyond limit'.tr),
                    InfoLine(Icons.more_time, 'Extra hour charges apply beyond limit'.tr),
                  ],
                ),
              ],
            ),
          ),
          PrimaryCtaBar(
            top: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              BookingForChip(value: _bookingFor, onChanged: (v) => setState(() => _bookingFor = v)),
              const SizedBox(height: 10),
              PaymentCouponBar(
              baseFare: selPrice ?? 0,
              // The discount shown is the server's preview (/promos/preview)
              // for this trip; the booking applies the same rules.
              service: 'rental',
              pickupLat: _pickupLat, pickupLng: _pickupLng,
              onChanged: (pm, cc, _) => setState(() {
                _paymentMode = pm;
                _couponCode = cc;
              }),
            ),
            ]),
            label: _selectedVehicle == null
                ? 'Select Vehicle'.tr
                : (selPrice != null ? 'Book Package · ₹{n}'.trf({'n': selPrice}) : 'Book Package'.tr),
            onPressed: _selectedVehicle == null ? null : () {
              if (!_scheduleOk()) return;
              _showBookingConfirmationDialog();
            },
          ),
        ],
      ),
    );
  }

  Widget _suggestionTile(Map<String, dynamic> s, {required bool isPickup}) {
    return PlaceSuggestionTile(
      title: s['mainText']?.toString() ?? '',
      subtitle: s['secondaryText']?.toString(),
      onTap: () => _selectSuggestion(s, isPickup: isPickup),
    );
  }

  // Full-screen draggable-pin map picker for pickup/drop
  Widget _buildMapPicker() {
    return ServiceMapPicker(
      title: _pickingPickup ? 'Pick pickup location'.tr : 'Pick drop location'.tr,
      forPickup: _pickingPickup,
      address: _pickerAddress,
      onBack: () => setState(() => _showMapPicker = false),
      onLocate: () async {
        final pos = await LocationService.getCurrentLocation();
        if (pos == null) return;
        _pickerMapController?.animateCamera(CameraUpdate.newLatLngZoom(LatLng(pos.latitude, pos.longitude), 15));
      },
      map: ValueListenableBuilder<Set<Marker>>(
        // Only the map rebuilds as the vehicles glide.
        valueListenable: serviceFleetListenable,
        builder: (_, fleet, _) => GoogleMap(style: mapStyleFor(context), 
        initialCameraPosition: CameraPosition(target: _pickerCenter, zoom: MapStart.zoom(14)),
        onMapCreated: (c) => _pickerMapController = c,
        onCameraMove: (pos) => _pickerCenter = pos.target,
        markers: fleet,
        onCameraIdle: () async {
          unawaited(refreshServiceFleet());
          final addr = await ApiService.reverseGeocode(_pickerCenter.latitude, _pickerCenter.longitude);
          if (!mounted) return;
          setState(() => _pickerAddress = addr);
        },
        myLocationEnabled: true, myLocationButtonEnabled: false, zoomControlsEnabled: false, mapToolbarEnabled: false,
      )),
      onConfirm: _pickerAddress.isEmpty ? null : () {
        setState(() {
          if (_pickingPickup) {
            _pickupLat = _pickerCenter.latitude; _pickupLng = _pickerCenter.longitude; _pickupController.text = _pickerAddress; _pickupSuggestions = [];
          } else {
            _dropLat = _pickerCenter.latitude; _dropLng = _pickerCenter.longitude; _dropController.text = _pickerAddress; _dropSuggestions = [];
          }
          _showMapPicker = false;
        });
        if (_pickingPickup) _loadPackages();
      },
    );
  }

  Widget _buildVehicleCard(String vehicleName) {
    final isSelected = _selectedVehicle == vehicleName;
    // Real backend packages for this vehicle, nearest to selected hours
    final pkgList = _packagesByVehicle[vehicleName] ?? [];
    if (pkgList.isEmpty) return const SizedBox.shrink();
    Map<String, dynamic> matchPkg = pkgList.first;
    int bd = ((matchPkg['hours'] as num? ?? 0).toInt() - _selectedHours).abs();
    for (final p in pkgList) {
      final d = ((p['hours'] as num? ?? 0).toInt() - _selectedHours).abs();
      if (d < bd) { matchPkg = p; bd = d; }
    }
    final totalPrice = _scaledPrice(matchPkg);   // hours × per-hour rate
    final totalDistance = _scaledKm(matchPkg);   // hours × per-hour km
    final pkgHours = _selectedHours;
    final cap = matchPkg['capacity'] ?? 4;
    final raw = (matchPkg['imageUrl'] as String?) ?? '';
    final imgUrl = raw.isEmpty ? '' : AppConfig.imageUrl(raw);
    return VehicleOptionRow(
      selected: isSelected,
      onTap: () => setState(() { _selectedVehicle = vehicleName; _pickPackageForVehicle(vehicleName); }),
      leading: VehicleThumb(networkUrl: imgUrl, asset: vehicleArtAsset(vehicleName), fallbackIcon: Icons.directions_car),
      name: vehicleName.tr,
      seats: '$cap',
      subtitle: '{h} hr / {km} km'.trf({'h': pkgHours, 'km': totalDistance}),
      tagline: pkgList.length == 1 ? '1 package'.tr : '{n} packages'.trf({'n': pkgList.length}),
      price: '₹$totalPrice',
    );
  }

  /// When the rental starts, exactly as [_bookRental] sends it: Now, or the
  /// scheduled date and time.
  String _startLabel(BuildContext context) {
    final d = _selectedDate, t = _selectedTime;
    if (!_scheduled || d == null || t == null) return 'Starting now'.tr;
    return '${serviceDate(d)} · ${t.format(context)}';
  }

  /// With Schedule on: both picked and far enough ahead. Otherwise the reason
  /// is shown under the pickers and in a snackbar, and false is returned.
  bool _scheduleOk() {
    if (!_scheduled) return true;
    final problem = rentalScheduleProblem(_selectedDate, _selectedTime, DateTime.now());
    setState(() => _scheduleError = problem);
    if (problem == null) return true;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(problem)));
    return false;
  }

  void _showBookingConfirmationDialog() {
    final packageData = _getPackageData();
    final p = _selectedPackage;
    final cap = p?['capacity'];
    final raw = (p?['imageUrl'] as String?) ?? '';

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (BuildContext context) {
        return RideSheetContainer(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.9),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 8, 0),
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    const SheetHandle(),
                    Row(children: [
                      Expanded(child: Text('Confirm your rental'.tr, style: RideUi.title(context, size: 22))),
                      IconButton(
                        tooltip: 'Close'.tr,
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close, size: 22),
                      ),
                    ]),
                  ]),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SummaryVehicleTile(
                          leading: VehicleThumb(networkUrl: raw.isEmpty ? '' : AppConfig.imageUrl(raw), asset: vehicleArtAsset(_selectedVehicle), fallbackIcon: Icons.directions_car, size: 48),
                          name: (_selectedVehicle ?? '').tr,
                          caption: [
                            if (cap != null) '{n} seats'.trf({'n': cap}),
                            '${packageData['duration']} · ${packageData['distance']}',
                          ].join(' · '),
                          price: packageData['price'] as String,
                        ),
                        const SizedBox(height: 16),
                        TripRouteSummary(
                          pickup: _pickupController.text.isEmpty ? 'Current Location'.tr : _pickupController.text,
                          drop: 'No fixed destination · tell your driver as you go'.tr,
                          maxLines: 2,
                          fontSize: 14,
                        ),
                        const SizedBox(height: 14),
                        PickerPill(
                          icon: Icons.event_outlined,
                          label: 'Pickup Date & Time'.tr,
                          value: _startLabel(context),
                        ),

                        ServiceSection('Package Details'.tr, top: 20),
                        SummaryRow('Duration'.tr, packageData['duration'] as String),
                        SummaryRow('Distance Included'.tr, packageData['distance'] as String),
                        SummaryRow('Extra hour rate'.tr, '₹{n}/hr'.trf({'n': _selectedPackage?['extraHourRate'] ?? 0})),
                        SummaryRow('Extra km rate'.tr, '₹{n}/km'.trf({'n': _selectedPackage?['extraKmRate'] ?? 0})),
                        const RideDivider(vertical: 8),
                        SummaryRow('Total Package Price'.tr, packageData['price'] as String, bold: true),

                        const SizedBox(height: 16),
                        CollapsibleInfo(
                          title: "What's Included".tr,
                          icon: Icons.check_circle_outline,
                          children: [
                            InfoLine(Icons.alt_route, 'Unlimited stops within package'.tr, subtitle: 'Make as many stops as you need'.tr),
                            InfoLine(Icons.lock_clock_outlined, 'Fixed pricing, no surge'.tr, subtitle: 'Price locked at booking time'.tr),
                            InfoLine(Icons.verified_user_outlined, 'Professional driver'.tr, subtitle: 'Verified and experienced pilot'.tr),
                            InfoLine(Icons.ac_unit, 'AC vehicle'.tr, subtitle: 'Comfortable air-conditioned ride'.tr),
                          ],
                        ),
                        const SizedBox(height: 10),
                        // The package's own rates — the same figures listed above.
                        CollapsibleInfo(
                          title: 'Additional Charges'.tr,
                          icon: Icons.receipt_long_outlined,
                          children: [
                            InfoLine(Icons.add_road, 'Extra km charges'.tr,
                                subtitle: 'Beyond {limit}: ₹{rate}/km'.trf({
                                  'limit': packageData['distance'], 'rate': _selectedPackage?['extraKmRate'] ?? 0})),
                            InfoLine(Icons.schedule, 'Extra time charges'.tr,
                                subtitle: 'Beyond {limit}: ₹{rate}/hr'.trf({
                                  'limit': packageData['duration'], 'rate': _selectedPackage?['extraHourRate'] ?? 0})),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                PrimaryCtaBar(
                  label: 'Confirm Booking'.tr,
                  onPressed: () {
                    Navigator.pop(context);
                    // The scheduled time may have come too close while the
                    // sheet was open.
                    if (!_scheduleOk()) return;
                    _confirmRental();
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
