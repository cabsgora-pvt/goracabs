import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:google_maps_flutter/google_maps_flutter.dart';
import '../theme/app_theme.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Vehicle map markers.
//
// The top-down vehicle art already shipped in assets/images/topview/ and the
// home screen already used it for the idle "vehicles nearby" layer — but the
// ASSIGNED driver, the one actually coming to collect the rider, was drawn as a
// generic blue pin on every tracking screen. This centralises the icon lookup
// so the car the rider watches approach is the car they were shown, and adds
// the motion that makes it read as a moving vehicle rather than a jumping dot.
//
// How they are drawn (Rapido / Uber style): each sprite is a 500 px square in
// which the vehicle takes up less than half the width, so it is cropped to the
// vehicle itself, centred (the marker turns about its own centre), given a soft
// all-round shadow (it lifts off the map whatever way it points) and rendered
// at 4x for a fixed LOGICAL size. The old marker was the raw square scaled to
// 96 physical pixels — a car about 14 x 26 pt on a 3x phone and twice that on
// a 1.5x one, mostly transparent padding, and blurry where the map scaled it.
// ─────────────────────────────────────────────────────────────────────────────

/// The broad kind of a vehicle type: what its map icon looks like, and how big
/// it is drawn (a bike is smaller on the map than a car).
enum VehicleKind { bike, auto, car, cargo }

class VehicleMarkers {
  VehicleMarkers._();

  static final Map<String, BitmapDescriptor> _cache = {};

  /// Logical size (points) of the square a vehicle is drawn in. A car's length
  /// takes ~90% of it, a bike's ~72% — about what Rapido and Uber show.
  static const double size = 38;

  /// Pixels drawn per logical point. Rendered at 4x and given the map at its
  /// logical [size], so it stays sharp on every phone up to a 4x screen.
  static const double supersample = 4;

  /// How much of the square the vehicle's long side takes, per kind.
  static const Map<VehicleKind, double> _fill = {
    VehicleKind.bike: 0.72,
    VehicleKind.auto: 0.80,
    VehicleKind.car: 0.90,
    VehicleKind.cargo: 0.94,
  };

  /// Maps a vehicle type name to its top-down sprite.
  /// Matching is loose on purpose — admin names the types freely
  /// ("Cab Economy", "Prime Sedan", "Auto", "Bike Lite"…).
  ///   Bike / Moto      → a bike with a Gora captain riding it
  ///   Mini Truck / Tempo / Loader / Cargo → a cargo tempo (parcels)
  ///   Auto / Rickshaw  → an auto rickshaw (EV auto when named so)
  ///   Cab / Sedan / SUV / Prime → the matching car
  static String assetFor(String vehicleType) {
    final t = vehicleType.toLowerCase();
    if (t.contains('truck') || t.contains('tempo') || t.contains('loader') || t.contains('cargo') ||
        t.contains('goods') || t.contains('pickup') || RegExp(r'\bace\b').hasMatch(t)) {
      return 'assets/images/topview/tempo-top.png';
    }
    if (t.contains('scooter') || t.contains('scooty')) return 'assets/images/topview/scooter-top.png';
    if (t.contains('bike') || t.contains('moto') || t.contains('two')) return 'assets/images/topview/bike-captain-top.png';
    if (t.contains('ev') && (t.contains('auto') || t.contains('rick'))) return 'assets/images/topview/ev-auto-top.png';
    if (t.contains('auto') || t.contains('rick')) return 'assets/images/topview/auto-top.png';
    if (t.contains('suv') || t.contains('xl') || t.contains('7')) return 'assets/images/topview/suv-top.png';
    if (t.contains('prime') || t.contains('premium') || t.contains('primium') || t.contains('luxury')) {
      return 'assets/images/topview/primium-top.png';
    }
    return 'assets/images/topview/economy-top.png';
  }

  /// The kind of vehicle a type name is — read from the same rules as
  /// [assetFor], so the icon and its kind can never disagree.
  static VehicleKind kindFor(String vehicleType) {
    final a = assetFor(vehicleType);
    if (a.contains('tempo')) return VehicleKind.cargo;
    if (a.contains('bike') || a.contains('scooter')) return VehicleKind.bike;
    if (a.contains('auto')) return VehicleKind.auto;
    return VehicleKind.car;
  }

  /// Cached marker bitmap for a vehicle type, [size] points square. Never
  /// throws — falls back to a drawn glyph of the same kind, then to the
  /// default pin, so a missing asset cannot blank the driver off the map.
  static Future<BitmapDescriptor> descriptorFor(String vehicleType, {double size = VehicleMarkers.size}) async {
    final asset = assetFor(vehicleType);
    final kind = kindFor(vehicleType);
    final key = '$asset@$size';
    final cached = _cache[key];
    if (cached != null) return cached;
    try {
      final d = await _fromAsset(asset, kind, size);
      _cache[key] = d;
      return d;
    } catch (_) {
      try {
        final d = await _fromIcon(kind, size);
        _cache[key] = d;
        return d;
      } catch (_) {
        return BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure);
      }
    }
  }

  /// The sprite as drawn for the map: PNG bytes, [size] x [supersample] pixels
  /// square. Exposed for tests.
  @visibleForTesting
  static Future<Uint8List> renderSprite(String vehicleType, {double size = VehicleMarkers.size}) async {
    final data = await rootBundle.load(assetFor(vehicleType));
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
    final src = (await codec.getNextFrame()).image;
    return _compose(src, await _opaqueBounds(src), kindFor(vehicleType), size);
  }

  static Future<BitmapDescriptor> _fromAsset(String path, VehicleKind kind, double size) async {
    final data = await rootBundle.load(path);
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
    final src = (await codec.getNextFrame()).image;
    final png = await _compose(src, await _opaqueBounds(src), kind, size);
    return BitmapDescriptor.bytes(png, width: size);
  }

  /// The part of [img] that is not transparent (the vehicle), or the whole
  /// image when it has no transparent margin to crop.
  static Future<Rect> _opaqueBounds(ui.Image img) async {
    final full = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) return full;
    final w = img.width, h = img.height;
    var minX = w, minY = h, maxX = -1, maxY = -1;
    for (var y = 0; y < h; y++) {
      final row = y * w * 4;
      for (var x = 0; x < w; x++) {
        // Alpha above ~10%: anti-aliased fringe and haze do not count.
        if (data.getUint8(row + x * 4 + 3) > 24) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    if (maxX < minX || maxY < minY) return full;
    return Rect.fromLTRB(minX.toDouble(), minY.toDouble(), maxX + 1.0, maxY + 1.0);
  }

  /// The vehicle cropped to [box], centred and scaled for its [kind], over a
  /// soft shadow, on a transparent square of [size] x [supersample] pixels.
  static Future<Uint8List> _compose(ui.Image src, Rect box, VehicleKind kind, double size) async {
    final px = (size * supersample).round();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final long = math.max(box.width, box.height);
    final k = px * _fill[kind]! / long;
    final dst = Rect.fromCenter(center: Offset(px / 2, px / 2), width: box.width * k, height: box.height * k);
    // The shadow goes all round rather than to one side: the marker turns with
    // the vehicle's heading, and an offset shadow would turn with it.
    final sigma = px * 0.025;
    canvas.saveLayer(null, Paint()
      ..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma)
      ..colorFilter = const ColorFilter.mode(Color(0x66000000), BlendMode.srcIn));
    canvas.drawImageRect(src, box, dst, Paint()..filterQuality = FilterQuality.medium);
    canvas.restore();
    canvas.drawImageRect(src, box, dst, Paint()
      ..filterQuality = FilterQuality.high
      ..isAntiAlias = true);
    final img = await recorder.endRecording().toImage(px, px);
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    return bytes!.buffer.asUint8List();
  }

  /// A white disc with the kind's icon — only when the sprite cannot be read.
  static Future<BitmapDescriptor> _fromIcon(VehicleKind kind, double size) async {
    final icon = switch (kind) {
      VehicleKind.bike => Icons.two_wheeler,
      VehicleKind.auto => Icons.electric_rickshaw,
      VehicleKind.cargo => Icons.local_shipping,
      VehicleKind.car => Icons.local_taxi,
    };
    final px = size * supersample;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final r = px / 2;
    canvas.drawCircle(Offset(r, r), r * 0.92, Paint()..color = Colors.white);
    canvas.drawCircle(
      Offset(r, r),
      r * 0.92,
      Paint()
        ..color = AppTheme.primaryBlue.withValues(alpha: 0.25)
        ..style = PaintingStyle.stroke
        ..strokeWidth = px * 0.04,
    );
    final tp = TextPainter(textDirection: TextDirection.ltr);
    tp.text = TextSpan(
      text: String.fromCharCode(icon.codePoint),
      style: TextStyle(
        fontSize: px * 0.58,
        fontFamily: icon.fontFamily,
        package: icon.fontPackage,
        color: AppTheme.primaryBlue,
      ),
    );
    tp.layout();
    tp.paint(canvas, Offset((px - tp.width) / 2, (px - tp.height) / 2));
    final img = await recorder.endRecording().toImage(px.round(), px.round());
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    return BitmapDescriptor.bytes(bytes!.buffer.asUint8List(), width: size);
  }
}

/// Bearing in degrees from [a] to [b] — used when the server sends no heading,
/// so the vehicle still points the way it is travelling.
double bearingBetween(LatLng a, LatLng b) {
  final lat1 = a.latitude * math.pi / 180;
  final lat2 = b.latitude * math.pi / 180;
  final dLng = (b.longitude - a.longitude) * math.pi / 180;
  final y = math.sin(dLng) * math.cos(lat2);
  final x = math.cos(lat1) * math.sin(lat2) - math.sin(lat1) * math.cos(lat2) * math.cos(dLng);
  final deg = math.atan2(y, x) * 180 / math.pi;
  return (deg + 360) % 360;
}

/// Shortest-path angle lerp, so 350° → 10° turns +20° rather than -340°.
double _lerpBearing(double from, double to, double t) {
  var diff = (to - from + 540) % 360 - 180;
  return (from + diff * t + 360) % 360;
}

/// A finite number from a JSON value (a number or a numeric string), else null.
double? _num(dynamic v) {
  final d = v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
  return d != null && d.isFinite ? d : null;
}

/// A heading the server actually measured: 0 < h <= 360. Many phones report 0
/// when they do not know (standing still), so 0 counts as "no heading".
double? _heading(dynamic v) {
  final h = _num(v);
  return h != null && h > 0 && h <= 360 ? h % 360 : null;
}

/// Rough metres between two points (equirectangular — plenty for "did it move").
double _metres(LatLng a, LatLng b) {
  final x = (b.longitude - a.longitude) * math.cos((a.latitude + b.latitude) * math.pi / 360);
  final y = b.latitude - a.latitude;
  return math.sqrt(x * x + y * y) * 111320;
}

/// Glides a vehicle marker between server updates.
///
/// The driver's position arrives every ~5 s. Snapping the marker to each fix
/// makes the vehicle teleport; interpolating over the gap makes it drive. Also
/// eases the bearing so the icon banks into turns instead of snapping around.
///
/// Every animation frame bumps [revision]. Listen to it with a
/// ValueListenableBuilder around just the GoogleMap: calling the screen's
/// setState from [onUpdate] rebuilt the whole ride screen 60 times a second
/// while the car moved. [onUpdate] stays for callers that need a hook.
class SmoothVehicleMarker {
  SmoothVehicleMarker({required TickerProvider vsync, this.onUpdate})
      : _ctrl = AnimationController(
          vsync: vsync,
          duration: const Duration(milliseconds: 1400),
        ) {
    _ctrl.addListener(_tick);
  }

  final AnimationController _ctrl;
  final VoidCallback? onUpdate;

  /// Bumped on every position / bearing change (each animation frame).
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  LatLng? _from;
  LatLng? _to;
  double _fromBearing = 0;
  double _toBearing = 0;

  LatLng? position;
  double bearing = 0;

  bool get hasPosition => position != null;

  void _tick() {
    final a = _from, b = _to;
    if (a == null || b == null) return;
    final t = Curves.easeOutCubic.transform(_ctrl.value);
    position = LatLng(
      a.latitude + (b.latitude - a.latitude) * t,
      a.longitude + (b.longitude - a.longitude) * t,
    );
    bearing = _lerpBearing(_fromBearing, _toBearing, t);
    _changed();
  }

  void _changed() {
    revision.value++;
    onUpdate?.call();
  }

  /// Feeds a new server fix. [heading] is used when supplied and non-zero,
  /// otherwise the bearing is derived from the movement itself.
  void moveTo(LatLng target, {double? heading}) {
    final current = position;
    if (current == null) {
      position = target;
      bearing = heading ?? 0;
      _changed();
      return;
    }
    // Ignore jitter — re-animating over a metre of GPS noise looks like a twitch.
    final moved = (target.latitude - current.latitude).abs() > 1e-6 ||
        (target.longitude - current.longitude).abs() > 1e-6;
    if (!moved) return;

    _from = current;
    _to = target;
    _fromBearing = bearing;
    _toBearing = (heading != null && heading > 0) ? heading : bearingBetween(current, target);
    _ctrl
      ..reset()
      ..forward();
  }

  /// Forgets the vehicle (e.g. the ride was cancelled), so the next one starts
  /// where the server first reports it instead of gliding in from the last.
  void clear() {
    _ctrl.stop();
    _from = null;
    _to = null;
    position = null;
    bearing = 0;
    revision.value++;
  }

  void dispose() {
    _ctrl.removeListener(_tick);
    _ctrl.dispose();
    revision.dispose();
  }
}

/// One ambient vehicle on the idle map.
class _AmbientVeh {
  _AmbientVeh({
    required this.from,
    required this.to,
    required this.fromBearing,
    required this.toBearing,
    required this.icon,
    required this.type,
  });

  LatLng from;
  LatLng to;
  double fromBearing;
  double toBearing;
  BitmapDescriptor icon;
  /// The driver's vehicle type, as the server sent it ('' when it did not).
  final String type;

  LatLng positionAt(double t) => LatLng(
        from.latitude + (to.latitude - from.latitude) * t,
        from.longitude + (to.longitude - from.longitude) * t,
      );

  double bearingAt(double t) => _lerpBearing(fromBearing, toBearing, t);
}

/// Drifts the "vehicles nearby" layer on the idle home map.
///
/// Deliberately NOT one SmoothVehicleMarker per driver: that would mean up to
/// 40 AnimationControllers, each with its own ticker. This keeps a SINGLE
/// controller and diffs the set by driver id, so a vehicle that persists
/// between polls glides from where it currently appears to its new fix, one
/// that is new snaps in, and one that dropped out disappears.
///
/// The glide is linear and lasts about one poll, so a moving vehicle keeps a
/// steady pace across polls instead of stopping and starting at each one (the
/// ease-in-out it used made every car pause every few seconds).
///
/// [onlyType] narrows what is drawn to one vehicle type (the one the rider
/// picked) at once, without waiting for the next poll.
///
/// The current markers are published on [listenable] every frame; wrap only
/// the GoogleMap in a ValueListenableBuilder on it. [onUpdate] (optional) is
/// still called for callers that want a hook, but must not setState the whole
/// screen - that rebuilt it every frame for four seconds after each poll.
class AmbientVehicleFleet {
  AmbientVehicleFleet({
    required TickerProvider vsync,
    this.onUpdate,
    Duration duration = const Duration(seconds: 4),
  }) : _ctrl = AnimationController(vsync: vsync, duration: duration) {
    _ctrl.addListener(_publish);
  }

  /// A jump longer than this between two polls is not driven across the map
  /// (a GPS glitch, or a driver id reused): the vehicle is placed there.
  static const double kTeleportMetres = 1000;

  /// Moves shorter than this keep the vehicle's bearing when the server sends
  /// no heading: GPS drift on a parked car must not spin it round.
  static const double kMinTurnMetres = 3;

  final AnimationController _ctrl;
  final VoidCallback? onUpdate;
  final Map<String, _AmbientVeh> _fleet = {};

  /// The markers as of the last frame.
  final ValueNotifier<Set<Marker>> listenable = ValueNotifier<Set<Marker>>(const <Marker>{});

  String? _onlyType;

  /// Draw only vehicles of this type (case and spacing aside); null draws all.
  /// A vehicle the server sent without a type is kept: the server was asked
  /// for this type.
  String? get onlyType => _onlyType;
  set onlyType(String? type) {
    final t = (type ?? '').trim();
    final next = t.isEmpty ? null : t;
    if (next == _onlyType) return;
    _onlyType = next;
    listenable.value = markers;
    onUpdate?.call();
  }

  bool _shows(_AmbientVeh v) {
    final only = _onlyType;
    if (only == null || v.type.isEmpty) return true;
    return v.type.trim().toLowerCase() == only.toLowerCase();
  }

  void _publish() {
    // An empty fleet that is already published empty: nothing to redraw.
    if (_fleet.isEmpty && listenable.value.isEmpty) return;
    listenable.value = markers;
    onUpdate?.call();
  }

  bool get isEmpty => _fleet.isEmpty;

  /// Feeds a fresh batch from /rides/nearby-drivers.
  Future<void> update(List<Map<String, dynamic>> drivers) async {
    // Icons first: decoding one takes a moment, and the glide must start from
    // where each vehicle is drawn when the new set takes over, not from where
    // it was before the wait.
    final icons = <String, BitmapDescriptor>{};
    for (final d in drivers) {
      final id = _idOf(d);
      if (id == null) continue;
      final prev = _fleet[id];
      icons[id] = prev?.icon ?? await VehicleMarkers.descriptorFor((d['vehicleType'] ?? '').toString());
    }

    final t = _ctrl.value;
    final next = <String, _AmbientVeh>{};

    for (final d in drivers) {
      final id = _idOf(d);
      final icon = id == null ? null : icons[id];
      if (id == null || icon == null) continue;
      final target = LatLng(_num(d['lat'])!, _num(d['lng'])!);
      final heading = _heading(d['heading']);
      final type = (d['vehicleType'] ?? '').toString().trim();

      final prev = _fleet[id];
      final currentPos = prev?.positionAt(t);
      if (prev == null || currentPos == null || _metres(currentPos, target) > kTeleportMetres) {
        // New vehicle (or one that jumped across town) — snap it in rather
        // than flying it across the map.
        final b = heading ?? prev?.bearingAt(t) ?? 0;
        next[id] = _AmbientVeh(from: target, to: target, fromBearing: b, toBearing: b, icon: icon, type: type);
      } else {
        final nowBearing = prev.bearingAt(t);
        final toBearing = heading ??
            (_metres(currentPos, target) >= kMinTurnMetres ? bearingBetween(currentPos, target) : nowBearing);
        next[id] = _AmbientVeh(
          from: currentPos,
          to: target,
          fromBearing: nowBearing,
          toBearing: toBearing,
          icon: icon,
          type: type,
        );
      }
    }

    _fleet
      ..clear()
      ..addAll(next);
    _ctrl
      ..reset()
      ..forward();
    _publish();
  }

  /// The driver's id, or null for an entry without a usable position.
  static String? _idOf(Map<String, dynamic> d) {
    final lat = _num(d['lat']), lng = _num(d['lng']);
    if (lat == null || lng == null || lat.abs() > 90 || lng.abs() > 180) return null;
    return (d['id'] ?? '$lat,$lng').toString();
  }

  void clear() {
    if (_fleet.isEmpty) return;
    _fleet.clear();
    _publish();
  }

  Set<Marker> get markers {
    final t = _ctrl.value;
    return _fleet.entries.where((e) => _shows(e.value)).map((e) {
      final v = e.value;
      return Marker(
        markerId: MarkerId('veh_${e.key}'),
        position: v.positionAt(t),
        icon: v.icon,
        anchor: const Offset(0.5, 0.5),
        rotation: v.bearingAt(t),
        flat: true,
        // A tap on a passing car must not swing the camera over to it.
        consumeTapEvents: true,
      );
    }).toSet();
  }

  void dispose() {
    _ctrl.removeListener(_publish);
    _ctrl.dispose();
    listenable.dispose();
  }
}
