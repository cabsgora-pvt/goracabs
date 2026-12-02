import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../l10n/l10n.dart';
import '../services/api_service.dart';
import 'ride_ui/ride_ui.dart';

/// One popular place from GET /api/places/popular.
class PopularPlace {
  final String id, name, category, type, address;
  final double lat, lng;
  final double? rating, distanceKm;
  final String? photoUrl;
  const PopularPlace({
    required this.id, required this.name, required this.category, required this.type,
    required this.address, required this.lat, required this.lng,
    this.rating, this.distanceKm, this.photoUrl,
  });

  // A number the server may send as a number or as text ("26.29").
  static double? _num(Object? v) => v is num ? v.toDouble() : (v is String ? double.tryParse(v.trim()) : null);

  /// The place, or null when it has no name or no usable coordinates — a
  /// place the app cannot book a ride to is not shown at all.
  static PopularPlace? fromJson(Map<String, dynamic> j) {
    final lat = _num(j['lat']), lng = _num(j['lng']);
    final name = (j['name'] ?? '').toString().trim();
    if (lat == null || lng == null || name.isEmpty) return null;
    if (!lat.isFinite || !lng.isFinite || lat.abs() > 90 || lng.abs() > 180 || (lat == 0 && lng == 0)) return null;
    final photo = (j['photoUrl'] ?? '').toString();
    return PopularPlace(
      id: (j['id'] ?? name).toString(),
      name: name,
      category: (j['category'] ?? '').toString(),
      type: (j['type'] ?? '').toString(),
      address: (j['address'] ?? '').toString().trim(),
      lat: lat,
      lng: lng,
      rating: _num(j['rating']),
      distanceKm: _num(j['distanceKm']),
      photoUrl: photo.startsWith('https://') ? photo : null,
    );
  }

  /// The drop text booking shows for this place: its name ("Mehrangarh
  /// Fort"), exactly as the card shows it — not the street address, and not
  /// a reverse-geocoded name for its pin. The pin itself goes with it.
  String get dropLabel => name;

  /// The address under the name, when it adds something to it.
  String get subtitle => address.trim().toLowerCase() == name.toLowerCase() ? '' : address.trim();
}

IconData iconForPlaceType(String type) => switch (type) {
      'train_station' => Icons.train_rounded,
      'airport' => Icons.flight_rounded,
      'bus_station' => Icons.directions_bus_rounded,
      _ => Icons.account_balance_rounded,
    };

// "Phoenix Marketcity", "City Mall", "XYZ Shopping Centre" — but not "Mall
// Road" (a promenade in hill towns) or "Mallikarjuna Temple".
final RegExp _mallName = RegExp(
  r"\bmall\b(?!\s*road)|\bshopping\s*(?:centre|center|complex|plaza|arcade)\b|\bmarket\s*city\b|\bhypermarket\b",
  caseSensitive: false,
);

/// A shopping mall / centre — never shown as a popular place. The server
/// drops them already; this is the safety net for an older server or cache.
bool isMallPlace(PopularPlace p) =>
    p.type == 'shopping_mall' || p.type == 'department_store' ||
    p.category.trim().toLowerCase() == 'mall' || _mallName.hasMatch(p.name);

/// "Popular places near you" — stations, airport, bus stand, tourist spots,
/// temples, parks … around the rider (no malls), three to a row with the
/// photo on top and the name (and address) under it; tapping one books a ride
/// there. Home shows two rows; "View more" opens every place on its own page.
/// Hidden when there is nothing to show (no location yet, no places, offline).
class PopularPlacesSection extends StatefulWidget {
  final LatLng? at;
  final void Function(PopularPlace place) onTap;
  const PopularPlacesSection({super.key, required this.at, required this.onTap});

  /// Places to a row.
  static const int perRow = 3;

  /// Two rows of three on home; the rest are behind "View more".
  static const int maxShown = perRow * 2;

  @override
  State<PopularPlacesSection> createState() => _PopularPlacesSectionState();
}

class _PopularPlacesSectionState extends State<PopularPlacesSection> {
  List<PopularPlace> _places = const [];
  bool _loading = false;
  LatLng? _loadedFor;

  @override
  void initState() {
    super.initState();
    _maybeLoad();
  }

  @override
  void didUpdateWidget(covariant PopularPlacesSection old) {
    super.didUpdateWidget(old);
    _maybeLoad();
  }

  // Reload only when the rider has moved more than 5 km (new city / area).
  void _maybeLoad() {
    final at = widget.at;
    if (at == null || _loading) return;
    final prev = _loadedFor;
    if (prev != null && Geolocator.distanceBetween(prev.latitude, prev.longitude, at.latitude, at.longitude) < 5000) return;
    _load(at);
  }

  Future<void> _load(LatLng at) async {
    setState(() => _loading = true);
    var places = <PopularPlace>[];
    try {
      final list = await ApiService.getPopularPlaces(at.latitude, at.longitude);
      final seen = <String>{};
      places = list
          .map(PopularPlace.fromJson)
          .whereType<PopularPlace>()
          .where((p) => !isMallPlace(p))
          .where((p) => seen.add(p.id))
          .toList();
    } catch (_) {
      // A malformed answer hides the section rather than leaving it loading.
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _loadedFor = at;
      _places = places;
    });
    // The rider's position may have moved on while this was loading (the app
    // starts from the phone's last known fix — another city — and the real one
    // arrives a moment later). Check again, or the old city's places stay.
    _maybeLoad();
  }

  // Every place on its own page. A tap there closes it and books from here,
  // so back from booking lands on home, not on the list.
  Future<void> _openAll() async {
    final picked = await Navigator.push<PopularPlace>(
      context,
      MaterialPageRoute(builder: (_) => PopularPlacesPage(places: _places)),
    );
    if (picked != null && mounted) widget.onTap(picked);
  }

  @override
  Widget build(BuildContext context) {
    if (_places.isEmpty && !_loading) return const SizedBox.shrink();
    final shown = _places.take(PopularPlacesSection.maxShown).toList();
    final more = _places.length > shown.length;
    return Column(
      key: const ValueKey('popular-places'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 22),
        RideSectionTitle('Popular places near you'.tr),
        const SizedBox(height: 12),
        if (_places.isEmpty)
          PopularPlacesGrid.skeleton()
        else
          PopularPlacesGrid(places: shown, onTap: widget.onTap),
        if (more) ...[
          const SizedBox(height: 14),
          Center(
            child: OutlinedButton.icon(
              key: const ValueKey('popular-view-more'),
              onPressed: _openAll,
              iconAlignment: IconAlignment.end,
              icon: const Icon(Icons.chevron_right_rounded, size: 20),
              label: Text('View more'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
              style: OutlinedButton.styleFrom(
                foregroundColor: RideUi.accent(context),
                side: BorderSide(color: RideUi.divider(context)),
                padding: const EdgeInsets.fromLTRB(20, 10, 14, 10),
                shape: const StadiumBorder(),
                textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Every popular place, three to a row — the "View more" page. A tap closes
/// the page with the place picked (the home section then books it).
class PopularPlacesPage extends StatelessWidget {
  final List<PopularPlace> places;
  const PopularPlacesPage({super.key, required this.places});

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: RideUi.surface(context),
        appBar: AppBar(
          backgroundColor: RideUi.surface(context),
          foregroundColor: RideUi.ink(context),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          centerTitle: false,
          title: Text('Popular places near you'.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: RideUi.title(context, size: 19)),
        ),
        body: SingleChildScrollView(
          key: const ValueKey('popular-all'),
          padding: EdgeInsets.fromLTRB(16, 8, 16, 24 + MediaQuery.paddingOf(context).bottom),
          child: PopularPlacesGrid(
            places: places,
            keyPrefix: 'popular-all-',
            onTap: (p) => Navigator.pop(context, p),
          ),
        ),
      );
}

/// Places three to a row (the width follows the space, so it fits a 320 px
/// phone), or three grey placeholders while they load.
class PopularPlacesGrid extends StatelessWidget {
  final List<PopularPlace> places;
  final void Function(PopularPlace place)? onTap;
  final String keyPrefix;
  final bool _skeleton;
  const PopularPlacesGrid({super.key, required this.places, required this.onTap, this.keyPrefix = 'popular-'})
      : _skeleton = false;
  const PopularPlacesGrid.skeleton({super.key})
      : places = const [],
        onTap = null,
        keyPrefix = 'popular-',
        _skeleton = true;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        const gap = 10.0;
        const n = PopularPlacesSection.perRow;
        final w = ((box.maxWidth - gap * (n - 1)) / n).floorToDouble();
        final tiles = _skeleton
            ? [for (var i = 0; i < n; i++) _skeletonTile(context, w)]
            : [
                for (final p in places)
                  PopularPlaceTile(key: ValueKey('$keyPrefix${p.id}'), place: p, width: w, onTap: () => onTap?.call(p)),
              ];
        return Wrap(spacing: gap, runSpacing: 14, children: tiles);
      });

  Widget _skeletonTile(BuildContext context, double w) => SizedBox(
        width: w,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            height: w * 0.82,
            decoration: BoxDecoration(color: RideUi.tile(context), borderRadius: BorderRadius.circular(14)),
          ),
          const SizedBox(height: 8),
          Container(
            height: 12, width: w * 0.7,
            decoration: BoxDecoration(color: RideUi.tile(context), borderRadius: BorderRadius.circular(6)),
          ),
        ]),
      );
}

/// One place card: the photo (or a type icon) on top, the name in two lines
/// at most, the address under it in one.
class PopularPlaceTile extends StatelessWidget {
  final PopularPlace place;
  final double width;
  final VoidCallback onTap;
  const PopularPlaceTile({super.key, required this.place, required this.width, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = place, w = width;
    final fallback = Container(
      color: RideUi.tile(context),
      alignment: Alignment.center,
      child: Icon(iconForPlaceType(p.type), size: 30, color: RideUi.muted(context)),
    );
    final km = p.distanceKm == null
        ? ''
        : ', ${'{km} km away'.trf({'km': p.distanceKm! < 10 ? p.distanceKm!.toStringAsFixed(1) : p.distanceKm!.round()})}';
    final sub = p.subtitle;
    return Semantics(
      button: true,
      label: '${'Book a ride to {place}'.trf({'place': p.name})}${p.category.isEmpty ? '' : ', ${p.category}'}$km',
      excludeSemantics: true,
      child: SizedBox(
        width: w,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: onTap,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: SizedBox(
                width: w,
                height: w * 0.82,
                child: p.photoUrl == null
                    ? fallback
                    : Image.network(
                        p.photoUrl!,
                        fit: BoxFit.cover,
                        loadingBuilder: (c, child, prog) => prog == null ? child : fallback,
                        errorBuilder: (_, _, _) => fallback,
                      ),
              ),
            ),
            const SizedBox(height: 7),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Text(p.name, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: RideUi.body(context, size: 12.5, weight: FontWeight.w700).copyWith(height: 1.25)),
            ),
            if (sub.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 2, 2, 0),
                child: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: RideUi.caption(context, size: 11)),
              ),
          ]),
        ),
      ),
    );
  }
}
