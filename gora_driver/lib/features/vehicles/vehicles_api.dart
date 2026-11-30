import '../../services/driver_api_service.dart';

/// My vehicles — the server's /api/auth/driver/vehicles (goraadmin
/// lib/driver-vehicles.ts). No admin approval: a vehicle that passes the
/// tier's rules and is on no other account can be made active at once.
class VehiclesApi {
  VehiclesApi._();

  /// {vehicles: [...], activeVehicleId, alerts: [...], onRide, maxVehicles}
  static Future<Map<String, dynamic>> list() => DriverApiService.get('/auth/driver/vehicles');

  /// 201 {vehicle, ...list} · 400 VEHICLE_NOT_ELIGIBLE {problems} / BAD_PLATE /
  /// BAD_MODEL / BAD_YEAR / BAD_TYPE · 409 VEHICLE_ON_OTHER_ACCOUNT /
  /// VEHICLE_ALREADY_ADDED / VEHICLE_LIMIT / NOT_APPROVED.
  static Future<Map<String, dynamic>> add({
    required String vehicleTypeId,
    required String model,
    required int? year,
    required String registrationNumber,
  }) =>
      DriverApiService.post('/auth/driver/vehicles', {
        'vehicleTypeId': vehicleTypeId,
        'model': model,
        'year': year,
        'registrationNumber': registrationNumber,
      }, auth: true);

  /// {driver: {the dispatch fields}, ...list} · 409 ON_RIDE / TYPE_UNAVAILABLE.
  static Future<Map<String, dynamic>> activate(String id) =>
      DriverApiService.post('/auth/driver/vehicles/$id/activate', {}, auth: true);

  /// {...list} · 409 LAST_VEHICLE / ON_RIDE.
  static Future<Map<String, dynamic>> remove(String id) => DriverApiService.delete('/auth/driver/vehicles/$id');

  /// The "someone tried to add your vehicle" alerts were seen.
  static Future<Map<String, dynamic>> dismissAlerts() =>
      DriverApiService.post('/auth/driver/vehicles/alerts/seen', {}, auth: true);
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
  });

  factory MyVehicle.fromJson(Map m) {
    final y = m['year'];
    final vt = m['vehicleType'];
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
    );
  }

  /// What VehicleTypeImage needs: the type, or at least its name.
  Map<String, dynamic> get typeForImage => vehicleType ?? {'name': vehicleTypeName};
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
