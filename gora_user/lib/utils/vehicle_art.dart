/// Gora's own vehicle pictures, bundled with the app in
/// assets/images/vehicles/: a side view of each kind of vehicle, an
/// "Our fleet" picture of three, and the backdrop of the picture tile on a
/// service sheet. All original art.
///
/// A vehicle type is matched by its name (the admin names the types: "Bike",
/// "Auto", "Cab Ride", "Prime Sedan", "Prime SUV", "Mini Truck"). Where the
/// admin uploaded a picture for the type (imageUrl), that still comes first;
/// these are what shows without one, or when it does not load.
library;

enum VehicleArt { bike, scooter, auto, cab, sedan, suv, truck }

const _dir = 'assets/images/vehicles';

final _word = RegExp(r'[a-z0-9]+');

/// The kind of vehicle a type's name describes, or null when it names none
/// we have a picture of. A truck is checked before "mini", an SUV before
/// "prime" ("Prime SUV"), a scooter before a bike.
VehicleArt? vehicleArtFor(String? name) {
  final n = (name ?? '').toLowerCase();
  if (n.trim().isEmpty) return null;
  final words = _word.allMatches(n).map((m) => m.group(0)!).toSet();
  bool any(List<String> parts) => parts.any(n.contains);
  bool word(List<String> ws) => ws.any(words.contains);
  if (any(['truck', 'tempo', 'loader', 'pickup', 'pick-up', 'tata ace', 'chhota hathi'])) return VehicleArt.truck;
  if (any(['scooter', 'scooty'])) return VehicleArt.scooter;
  if (any(['bike', 'motorcycle', 'two wheeler', 'two-wheeler', '2 wheeler'])) return VehicleArt.bike;
  if (any(['auto', 'rickshaw', 'toto'])) return VehicleArt.auto;
  if (any(['suv', 'innova', 'ertiga', 'marazzo', '6 seater', '7 seater', '6-seater', '7-seater']) || word(['xl', 'muv'])) {
    return VehicleArt.suv;
  }
  if (any(['sedan', 'prime', 'premium', 'luxury', 'dzire'])) return VehicleArt.sedan;
  if (any(['cab', 'hatch', 'economy', 'taxi']) || word(['car', 'mini'])) return VehicleArt.cab;
  return null;
}

/// The bundled side view for a type's name ("Prime Sedan" →
/// assets/images/vehicles/sedan.webp), or null.
String? vehicleArtAsset(String? name) {
  final a = vehicleArtFor(name);
  return a == null ? null : '$_dir/${a.name}.webp';
}

/// The bundled "Our fleet" picture (three of the kind) for a type's name, or
/// null. Scooters are in the bikes' picture.
String? vehicleFleetAsset(String? name) {
  final a = vehicleArtFor(name);
  if (a == null) return null;
  return '$_dir/fleet_${a == VehicleArt.scooter ? 'bike' : a.name}.webp';
}

/// The backdrop of a service sheet's picture tile (a few buildings).
String vehicleBackdropAsset({bool dark = false}) => '$_dir/backdrop${dark ? '_dark' : ''}.webp';
