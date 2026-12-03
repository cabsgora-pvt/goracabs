import 'dart:async';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' hide Cap;
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm show Cap;
import 'package:provider/provider.dart';
import '../../../core/constants/app_colors.dart';
import '../../../l10n/l10n.dart';
import '../../../providers/driver_provider.dart';
import '../../../services/location_service.dart';
import '../../../services/map_start.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../ride/widgets/map_styles.dart' show kMapStyleNight;
import '../../ride/widgets/nav_puck.dart';
import '../logic/home_map_feed.dart';
import '../logic/peak_areas.dart';
import '../logic/zone_map.dart';

/// Whether the home map follows the driver's position.
///
/// It does until the driver touches the map; then it waits until they have
/// left it alone for [idle] (~8 s) and centres on them again — or at once
/// when they tap the re-centre button.
class MapFollow extends ChangeNotifier {
  MapFollow({this.idle = const Duration(seconds: 8)});
  final Duration idle;

  bool _following = true;
  bool get following => _following;
  int _recenters = 0;
  /// Bumped on each re-centre request (the map animates to the driver).
  int get recenters => _recenters;
  Timer? _timer;
  int _touches = 0;

  /// A finger went down on the map: stop following.
  void touchStart() {
    _touches++;
    _timer?.cancel();
    if (_following) {
      _following = false;
      notifyListeners();
    }
  }

  /// A finger came up: start the idle wait once no finger is left.
  void touchEnd() {
    if (_touches > 0) _touches--;
    if (_touches > 0 || _following) return;
    _timer?.cancel();
    _timer = Timer(idle, recenter);
  }

  /// Follow (and centre on) the driver again.
  void recenter() {
    _timer?.cancel();
    _touches = 0;
    _following = true;
    _recenters++;
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// The zone border's colours: the driver's own zone in the brand blue (the
/// lighter brand blue on the night map), nearby zones in a soft slate — never
/// a hard black line.
({Color own, Color other}) zoneColors({required bool dark}) => dark
    ? (own: AppColors.primaryLight, other: const Color(0xFFCBD5E1))
    : (own: AppColors.primary, other: const Color(0xFF64748B));

/// The driver's zone border (a smooth brand-blue line over a barely-there
/// tint), the nearby active zones (thinner and lighter).
Set<Polygon> zonePolygons(ZoneMapData? map, {required Color own, required Color other}) {
  if (map == null) return const {};
  return {
    for (final z in map.neighbours)
      Polygon(
        polygonId: PolygonId('zone_${z.id}'),
        points: z.polygon,
        strokeColor: other.withValues(alpha: 0.40),
        strokeWidth: 2,
        fillColor: other.withValues(alpha: 0.03),
        zIndex: 1,
      ),
    if (map.zone != null)
      Polygon(
        polygonId: const PolygonId('zone_own'),
        points: map.zone!.polygon,
        strokeColor: own.withValues(alpha: 0.9),
        strokeWidth: 3,
        fillColor: own.withValues(alpha: 0.06),
        zIndex: 2,
      ),
  };
}

/// A soft glow round the driver's own zone: two wider, see-through lines
/// under its border (outer haze, inner halo), with round joints so the
/// corners stay smooth. A polygon's own stroke cannot round its corners or
/// fade, so the glow is drawn as closed polylines.
Set<Polyline> zoneGlow(ZoneMapData? map, {required Color own}) {
  final pts = map?.zone?.polygon ?? const <LatLng>[];
  if (pts.length < 3) return const {};
  final ring = [...pts, if (pts.first != pts.last) pts.first];
  Polyline line(String id, int width, double alpha) => Polyline(
        polylineId: PolylineId(id),
        points: ring,
        color: own.withValues(alpha: alpha),
        width: width,
        jointType: JointType.round,
        startCap: gm.Cap.roundCap,
        endCap: gm.Cap.roundCap,
        zIndex: 1,
      );
  return {line('zone_own_glow_outer', 14, 0.08), line('zone_own_glow', 8, 0.16)};
}

/// Peak areas as orange, glossy, see-through discs: three nested circles per
/// cell (outer halo → bright core) so each reads as a soft radial glow, all
/// stronger where more bookings came from.
Set<Circle> peakCircles(PeakAreas peaks, {Color color = Cap.orange}) {
  final out = <Circle>{};
  for (var i = 0; i < peaks.cells.length; i++) {
    final c = peaks.cells[i];
    final k = c.intensity.clamp(0.0, 1.0);
    out
      ..add(Circle(
        circleId: CircleId('peak_${i}_halo'),
        center: c.center,
        radius: c.radiusM,
        fillColor: color.withValues(alpha: 0.08 + 0.14 * k),
        strokeColor: color.withValues(alpha: 0.25 + 0.4 * k),
        strokeWidth: 1,
        zIndex: 3,
      ))
      ..add(Circle(
        circleId: CircleId('peak_${i}_mid'),
        center: c.center,
        radius: c.radiusM * 0.62,
        fillColor: color.withValues(alpha: 0.10 + 0.16 * k),
        strokeWidth: 0,
        zIndex: 4,
      ))
      ..add(Circle(
        circleId: CircleId('peak_${i}_core'),
        center: c.center,
        radius: c.radiusM * 0.28,
        fillColor: color.withValues(alpha: 0.16 + 0.24 * k),
        strokeWidth: 0,
        zIndex: 5,
      ));
  }
  return out;
}

// ─── HOME MAP — live driver location ──────────────────────────
class MapPlaceholder extends StatefulWidget {
  /// Keeps Google's own controls (my-location) inside the part of the map not
  /// covered by the home screen's floating top bar and bottom sheet.
  final EdgeInsets padding;
  /// Zone borders + peak areas, and where the driver's fixes go.
  final HomeMapFeed? feed;
  /// Follow-the-driver state (shared with the home screen's re-centre button).
  final MapFollow? follow;
  const MapPlaceholder({super.key, this.padding = EdgeInsets.zero, this.feed, this.follow});
  @override
  State<MapPlaceholder> createState() => _MapPlaceholderState();
}

class _MapPlaceholderState extends State<MapPlaceholder> {
  GoogleMapController? _ctrl;
  /// The driver's position; null until GPS answers. Before that the camera
  /// sits on [_startCamera] and no vehicle is drawn (it used to stand in
  /// Ahmedabad, wherever the driver was).
  LatLng? _pos;
  /// The camera was put on the zone's centre (no fix, none stored).
  bool _onZone = false;
  double _heading = 0;
  StreamSubscription<Position>? _sub;
  late MapFollow _follow;
  bool _ownFollow = false;
  int _seenRecenters = 0;

  // The driver's own vehicle, as the rider will see it on their map. This was a
  // generic blue pin — the one place in the app a driver saw themselves as
  // something other than their vehicle.
  BitmapDescriptor? _vehicleIcon;
  String? _vehicleType;

  @override
  void initState() {
    super.initState();
    _attachFollow();
    widget.feed?.addListener(_onFeed);
    // Started before the stored fix was read (main() reads it first): move
    // there once it is, unless GPS answered meanwhile.
    if (LastFix.current == null) {
      LastFix.load().then((p) {
        if (p == null || !mounted || _pos != null) return;
        setState(() {});
        _ctrl?.moveCamera(CameraUpdate.newCameraPosition(_startCamera));
      });
    }
    _initLocation();
    // Foreground only: while waiting for requests the marker should follow the
    // driver, but a background stream here would hold a location notification
    // up whenever the app is open. Navigation has its own background stream.
    _sub = LocationService.liveLocation(distanceFilter: 15).listen(_onPosition, onError: (_) {});
  }

  void _attachFollow() {
    _ownFollow = widget.follow == null;
    _follow = widget.follow ?? MapFollow();
    _seenRecenters = _follow.recenters;
    _follow.addListener(_onFollow);
  }

  @override
  void didUpdateWidget(covariant MapPlaceholder old) {
    super.didUpdateWidget(old);
    if (old.follow != widget.follow) {
      _follow.removeListener(_onFollow);
      if (_ownFollow) _follow.dispose();
      _attachFollow();
    }
    if (old.feed != widget.feed) {
      old.feed?.removeListener(_onFeed);
      widget.feed?.addListener(_onFeed);
    }
  }

  void _onFeed() {
    if (!mounted) return;
    setState(() {});
    // No fix yet and none stored: the driver's zone, once its border is in.
    if (_pos == null && !_onZone && LastFix.current == null && widget.feed?.zoneMap?.zone != null) {
      _onZone = true;
      _ctrl?.moveCamera(CameraUpdate.newCameraPosition(_startCamera));
    }
  }

  /// Where the camera is before the first fix: the last fix this phone had,
  /// else the driver's zone, else all of India (see MapStart).
  CameraPosition get _startCamera => MapStart.initial(zone: widget.feed?.zoneMap?.zone?.polygon);

  void _onFollow() {
    if (!mounted) return;
    if (_follow.recenters != _seenRecenters) {
      _seenRecenters = _follow.recenters;
      final p = _pos;
      if (p != null) _ctrl?.animateCamera(CameraUpdate.newLatLng(p));
    }
    setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    var type = '';
    try {
      // Provider.of, not context.watch: watch asserts it is called during build,
      // and on first mount didChangeDependencies runs before build.
      type = Provider.of<DriverProvider>(context).vehicleType;
    } catch (_) {/* no provider (a bare test harness): default sprite */}
    if (type == _vehicleType) return;
    _vehicleType = type;
    NavPuck.vehicle(type).then((ic) { if (mounted) setState(() => _vehicleIcon = ic); });
  }

  Future<void> _initLocation() async {
    final p = await LocationService.getCurrentLocation();
    if (p != null && mounted) _onPosition(p);
  }

  void _onPosition(Position p) {
    if (!mounted) return;
    final first = _pos == null;
    final here = LatLng(p.latitude, p.longitude);
    setState(() {
      _pos = here;
      // A heading of 0 from a stationary fix is noise, not north.
      if (p.heading > 0 && p.speed > 1) _heading = p.heading;
    });
    widget.feed?.setPosition(here);
    // Follow the puck unless the driver is looking around the map. The first
    // fix also zooms in: the camera may have started on the zone or India.
    if (_follow.following) {
      _ctrl?.animateCamera(first ? CameraUpdate.newLatLngZoom(here, MapStart.fixZoom) : CameraUpdate.newLatLng(here));
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    widget.feed?.removeListener(_onFeed);
    _follow.removeListener(_onFollow);
    if (_ownFollow) _follow.dispose();
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final feed = widget.feed;
    final pos = _pos;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final zone = zoneColors(dark: dark);
    return Listener(
      // Any finger on the map means the driver is looking around: stop
      // following until they leave it alone.
      onPointerDown: (_) => _follow.touchStart(),
      onPointerUp: (_) => _follow.touchEnd(),
      onPointerCancel: (_) => _follow.touchEnd(),
      child: GoogleMap(
        initialCameraPosition: pos != null ? CameraPosition(target: pos, zoom: MapStart.fixZoom) : _startCamera,
        onMapCreated: (c) {
          _ctrl = c;
          c.moveCamera(CameraUpdate.newCameraPosition(
              _pos != null ? CameraPosition(target: _pos!, zoom: MapStart.fixZoom) : _startCamera));
        },
        padding: widget.padding,
        // Dark mode gets the night basemap (a white map under a dark sheet
        // glared, and hid the white status-bar icons); light keeps Google's.
        style: dark ? kMapStyleNight : null,
        myLocationEnabled: true,
        // The home screen's own re-centre button replaces Google's.
        myLocationButtonEnabled: false,
        zoomControlsEnabled: false,
        mapToolbarEnabled: false,
        polygons: zonePolygons(feed?.zoneMap, own: zone.own, other: zone.other),
        polylines: zoneGlow(feed?.zoneMap, own: zone.own),
        circles: feed == null ? const {} : peakCircles(feed.peaks),
        markers: {
          if (pos != null)
            Marker(
              markerId: const MarkerId('driver'),
              position: pos,
              rotation: _heading,
              flat: true,
              anchor: const Offset(0.5, 0.5),
              icon: _vehicleIcon ?? BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure),
              infoWindow: InfoWindow(title: 'You are here'.tr),
            ),
        },
      ),
    );
  }
}

/// The re-centre button: shown while the map is not following the driver.
class RecenterButton extends StatelessWidget {
  final MapFollow follow;
  const RecenterButton({super.key, required this.follow});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: follow,
        builder: (context, _) => AnimatedScale(
          scale: follow.following ? 0 : 1,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutBack,
          child: IgnorePointer(
            ignoring: follow.following,
            child: MapCircleButton(
              key: const ValueKey('map_recenter'),
              icon: Icons.my_location_rounded,
              tooltip: 'Re-centre'.tr,
              foreground: Cap.accent,
              onTap: follow.recenter,
            ),
          ),
        ),
      );
}


// NOTE: the old `RideMap` lived here. It drew a straight line between pickup
// and drop, never plotted the driver, and never showed an ETA. It is replaced
// by features/ride/widgets/nav_map.dart (NavMapPanel), which renders the real
// Directions polyline for the current leg. Do not reintroduce it.
