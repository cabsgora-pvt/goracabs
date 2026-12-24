import 'package:flutter/foundation.dart';

import '../../services/driver_api_service.dart';

/// My vehicles — the server's /api/auth/driver/vehicles (goraadmin
/// lib/driver-vehicles.ts).
///
/// Admin approval (1.7.9): a vehicle added here is 'pending' until a Gora
/// admin has checked its documents; only an approved one can be made active.
/// A rejected one says why ([MyVehicle.reviewNote]) and its documents can be
/// sent again ([updateDocs]), which makes it pending again. A server from
/// before approval sends no reviewStatus: every vehicle is approved there.
class VehiclesApi {
  VehiclesApi._();

  /// Bumped when the vehicle list changed on the server — a 'vehicle_review'
  /// push (approved / not approved) tapped or received while My vehicles is
  /// open: the page loads the list again.
  static final reloads = ValueNotifier<int>(0);

  /// {vehicles: [...], activeVehicleId, alerts: [...], onRide, maxVehicles}
  static Future<Map<String, dynamic>> list() => DriverApiService.get('/auth/driver/vehicles');

  /// 201 {vehicle (reviewStatus 'pending'), message, ...list} · 400
  /// VEHICLE_NOT_ELIGIBLE {problems} / BAD_PLATE /
  /// BAD_MODEL / BAD_YEAR / BAD_TYPE · 400 DOCS_REQUIRED {missing: [{type,
  /// name}]} · 409 VEHICLE_ON_OTHER_ACCOUNT / VEHICLE_ALREADY_ADDED /
  /// VEHICLE_LIMIT / NOT_APPROVED.
  ///
  /// [documents]: the vehicle's documents, [{type, frontUrl, backUrl?,
  /// number?, expiry?}] (see vehicleDocsBody). A car another driver shared
  /// with this one needs none: the server skips the check (owned: false).
  static Future<Map<String, dynamic>> add({
    required String vehicleTypeId,
    required String model,
    required int? year,
    required String registrationNumber,
    List<Map<String, dynamic>> documents = const [],
  }) =>
      DriverApiService.post('/auth/driver/vehicles', {
        'vehicleTypeId': vehicleTypeId,
        'model': model,
        'year': year,
        'registrationNumber': registrationNumber,
        // None filled in (a shared car, or left for the server to ask): not sent.
        if (documents.isNotEmpty) 'documents': documents,
      }, auth: true);

  /// {driver: {the dispatch fields}, ...list} · 409 ON_RIDE / TYPE_UNAVAILABLE
  /// / VEHICLE_NOT_APPROVED {reviewStatus: 'pending' | 'rejected'}.
  static Future<Map<String, dynamic>> activate(String id) =>
      DriverApiService.post('/auth/driver/vehicles/$id/activate', {}, auth: true);

  /// A pending or rejected vehicle's documents sent again (same shape as
  /// [add]'s, see vehicleDocsBody): it is pending again. 200 {...list} ·
  /// 400 DOCS_REQUIRED {missing} · 409 VEHICLE_ALREADY_APPROVED.
  static Future<Map<String, dynamic>> updateDocs(String id, List<Map<String, dynamic>> documents) =>
      DriverApiService.put('/auth/driver/vehicles/$id', {'documents': documents});

  /// {...list} · 409 LAST_VEHICLE / ON_RIDE.
  static Future<Map<String, dynamic>> remove(String id) => DriverApiService.delete('/auth/driver/vehicles/$id');

  /// The "someone tried to add your vehicle" alerts were seen.
  static Future<Map<String, dynamic>> dismissAlerts() =>
      DriverApiService.post('/auth/driver/vehicles/alerts/seen', {}, auth: true);

  /// Shift taxis: share an OWN vehicle with another Gora Captain (by their
  /// mobile number), who can then add the plate in their own list. Only one
  /// of them can be online with it at a time.
  /// {...list} · 404 DRIVER_NOT_FOUND · 400 SELF / BAD_PHONE · 409 NOT_OWNER /
  /// SHARE_LIMIT ([maxCoDrivers]) / ALREADY_SHARED · 429 RATE_LIMITED.
  static Future<Map<String, dynamic>> share(String id, String phone) =>
      DriverApiService.post('/auth/driver/vehicles/$id/share', {'phone': phone}, auth: true);

  /// Takes a co-driver's access to an own vehicle away. {...list}
  static Future<Map<String, dynamic>> unshare(String id, String driverId) =>
      DriverApiService.delete('/auth/driver/vehicles/$id/share/$driverId');

  /// The most co-drivers one vehicle can be shared with (the server's MAX_CO_DRIVERS).
  static const maxCoDrivers = 3;
}

/// A co-driver an own vehicle is shared with.
class CoDriver {
  final String id;
  final String name;
  /// "98•••••12" — the server never sends the full number back.
  final String phoneMasked;
  const CoDriver({required this.id, required this.name, this.phoneMasked = ''});

  factory CoDriver.fromJson(Map m) => CoDriver(
        id: (m['id'] ?? m['_id'] ?? '').toString(),
        name: (m['name'] ?? '').toString().trim(),
        phoneMasked: (m['phoneMasked'] ?? '').toString().trim(),
      );
}

/// A vehicle's admin review ([MyVehicle.reviewStatus]).
class VehicleReview {
  VehicleReview._();
  static const approved = 'approved';
  static const pending = 'pending';
  static const rejected = 'rejected';

  /// The server's value: 'pending' and 'rejected' as sent; anything else —
  /// missing (a server from before approval), null, unknown — is approved.
  static String parse(Object? v) {
    final s = (v ?? '').toString().trim().toLowerCase();
    return s == pending || s == rejected ? s : approved;
  }
}

/// One vehicle of the driver's list.
class MyVehicle {
  final String id;
  final String vehicleTypeId;
  final String vehicleTypeName;
  final String model;
  final int? year;
  final String registrationNumber;
  final bool active;
  final String source;
  final DateTime? addedAt;
  /// The vehicle type ({_id, name, imageUrl, category …}) for its photo, or null.
  final Map<String, dynamic>? vehicleType;
  /// False: another driver (the owner, [sharedFromName]) shared it with this
  /// one. A reply from before sharing existed has no `owned`: the driver's own.
  final bool owned;
  /// Own vehicle: the co-drivers it is shared with (up to [VehiclesApi.maxCoDrivers]).
  final List<CoDriver> sharedWith;
  /// Borrowed vehicle: the owner.
  final String sharedFromId;
  final String sharedFromName;
  /// Borrowed vehicle: false once the owner removed this driver's access —
  /// it can no longer be driven (nor made active), only deleted.
  final bool shareActive;
  /// [VehicleReview.approved] / pending / rejected. Only an approved vehicle
  /// can be made active.
  final String reviewStatus;
  /// Rejected: the admin's reason ('' when none).
  final String reviewNote;
  final DateTime? reviewedAt;
  /// The documents stored for it ({type, name, frontUrl, backUrl?, number?,
  /// expiry?}) — filled in again when they are sent again.
  final List<Map<String, dynamic>> documents;

  const MyVehicle({
    required this.id,
    required this.vehicleTypeId,
    required this.vehicleTypeName,
    required this.model,
    required this.year,
    required this.registrationNumber,
    required this.active,
    this.source = 'app',
    this.addedAt,
    this.vehicleType,
    this.owned = true,
    this.sharedWith = const [],
    this.sharedFromId = '',
    this.sharedFromName = '',
    this.shareActive = true,
    this.reviewStatus = VehicleReview.approved,
    this.reviewNote = '',
    this.reviewedAt,
    this.documents = const [],
  });

  factory MyVehicle.fromJson(Map m) {
    final y = m['year'];
    final vt = m['vehicleType'];
    final from = m['sharedFrom'];
    final withList = m['sharedWith'];
    final docs = m['documents'];
    final owned = m['owned'] != false && from is! Map;
    return MyVehicle(
      id: (m['id'] ?? m['_id'] ?? '').toString(),
      vehicleTypeId: (m['vehicleTypeId'] ?? '').toString(),
      vehicleTypeName: (m['vehicleTypeName'] ?? '').toString(),
      model: (m['model'] ?? '').toString(),
      year: y is num ? y.toInt() : int.tryParse('${y ?? ''}'),
      registrationNumber: (m['registrationNumber'] ?? '').toString(),
      active: m['active'] == true,
      source: (m['source'] ?? 'app').toString(),
      addedAt: DateTime.tryParse('${m['addedAt'] ?? ''}'),
      vehicleType: vt is Map ? Map<String, dynamic>.from(vt) : null,
      owned: owned,
      sharedWith: owned && withList is List ? withList.whereType<Map>().map(CoDriver.fromJson).toList() : const [],
      sharedFromId: from is Map ? (from['id'] ?? from['_id'] ?? '').toString() : '',
      sharedFromName: from is Map ? (from['name'] ?? '').toString().trim() : '',
      shareActive: owned || m['shareActive'] != false,
      reviewStatus: VehicleReview.parse(m['reviewStatus']),
      reviewNote: (m['reviewNote'] ?? '').toString().trim(),
      reviewedAt: DateTime.tryParse('${m['reviewedAt'] ?? ''}'),
      documents: docs is List ? docs.whereType<Map>().map((d) => Map<String, dynamic>.from(d)).toList() : const [],
    );
  }

  bool get approved => reviewStatus == VehicleReview.approved;
  bool get reviewPending => reviewStatus == VehicleReview.pending;
  bool get rejected => reviewStatus == VehicleReview.rejected;

  /// "Set active" works: approved, and (borrowed) still shared.
  bool get canActivate => approved && !accessRemoved;

  /// What VehicleTypeImage needs: the type, or at least its name.
  Map<String, dynamic> get typeForImage => vehicleType ?? {'name': vehicleTypeName};

  /// A borrowed vehicle whose owner took the access back: delete only.
  bool get accessRemoved => !owned && !shareActive;

  /// Room for one more co-driver.
  bool get canShareMore => owned && sharedWith.length < VehiclesApi.maxCoDrivers;
}

/// "Someone tried to add your vehicle … to another account."
class VehicleAlert {
  final String type;
  final String registrationNumber;
  final DateTime? at;
  const VehicleAlert({required this.type, required this.registrationNumber, this.at});

  factory VehicleAlert.fromJson(Map m) => VehicleAlert(
        type: (m['type'] ?? '').toString(),
        registrationNumber: (m['registrationNumber'] ?? '').toString(),
        at: DateTime.tryParse('${m['at'] ?? ''}'),
      );
}

/// A GET /vehicles (or add / activate / delete) reply, parsed.
class VehicleList {
  final List<MyVehicle> vehicles;
  final List<VehicleAlert> alerts;
  final bool onRide;
  final int maxVehicles;
  const VehicleList({this.vehicles = const [], this.alerts = const [], this.onRide = false, this.maxVehicles = 10});

  factory VehicleList.fromJson(Map<String, dynamic> r) {
    final v = r['vehicles'], a = r['alerts'], max = r['maxVehicles'];
    final list = v is List ? v.whereType<Map>().map(MyVehicle.fromJson).toList() : <MyVehicle>[];
    // The active one first, the rest in the order they were added.
    list.sort((x, y) => x.active == y.active ? 0 : (x.active ? -1 : 1));
    return VehicleList(
      vehicles: list,
      alerts: a is List ? a.whereType<Map>().map(VehicleAlert.fromJson).toList() : const [],
      onRide: r['onRide'] == true,
      maxVehicles: max is num && max > 0 ? max.toInt() : 10,
    );
  }

  MyVehicle? get active {
    for (final v in vehicles) {
      if (v.active) return v;
    }
    return null;
  }
}

/// "RJ19AB1234" → "RJ 19 AB 1234" (the usual state · district · series ·
/// number layout); anything else (a BH-series plate …) is shown as stored.
String formatPlate(String plate) {
  final p = plate.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
  final m = RegExp(r'^([A-Z]{2})(\d{1,2})([A-Z]{0,3})(\d{1,4})$').firstMatch(p);
  if (m == null) return p;
  return [m.group(1), m.group(2), m.group(3), m.group(4)].where((s) => s != null && s.isNotEmpty).join(' ');
}
