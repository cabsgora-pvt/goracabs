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

  static PopularPlace? fromJson(Map<String, dynamic> j) {
    final lat = (j['lat'] as num?)?.toDouble(), lng = (j['lng'] as num?)?.toDouble();
    final name = (j['name'] ?? '').toString().trim();
    if (lat == null || lng == null || name.isEmpty) return null;
    final photo = (j['photoUrl'] ?? '').toString();
    return PopularPlace(
      id: (j['id'] ?? name).toString(),
      name: name,
      category: (j['category'] ?? '').toString(),
      type: (j['type'] ?? '').toString(),
      address: (j['address'] ?? '').toString(),
      lat: lat,
      lng: lng,
      rating: (j['rating'] as num?)?.toDouble(),
      distanceKm: (j['distanceKm'] as num?)?.toDouble(),
      photoUrl: photo.startsWith('https://') ? photo : null,
    );
  }

  /// The drop label booking shows: "Mehrangarh Fort, Fort Road, Jodhpur".
  String get dropLabel => address.isEmpty ? name : '$name, $address';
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
/// photo on top and the name under it; tapping one books a ride there.
/// Hidden when there is nothing to show (no location yet, no places, offline).
class PopularPlacesSection extends StatefulWidget {
  final LatLng? at;
  final void Function(PopularPlace place) onTap;
  const PopularPlacesSection({super.key, required this.at, required this.onTap});

  /// Three rows of three at most.
  static const int maxShown = 9;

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
    final list = await ApiService.getPopularPlaces(at.latitude, at.longitude);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _loadedFor = at;
      _places = list
          .map(PopularPlace.fromJson)
          .whereType<PopularPlace>()
          .where((p) => !isMallPlace(p))
          .take(PopularPlacesSection.maxShown)
          .toList();
    });
    // The rider's position may have moved on while this was loading (the app
    // starts from the phone's last known fix — another city — and the real one
    // arrives a moment later). Check again, or the old city's places stay.
    _maybeLoad();
  }

  @override
  Widget build(BuildContext context) {
    if (_places.isEmpty && !_loading) return const SizedBox.shrink();
    return Column(
      key: const ValueKey('popular-places'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 22),
        RideSectionTitle('Popular places near you'.tr),
        const SizedBox(height: 12),
        LayoutBuilder(builder: (context, box) {
          const gap = 10.0;
          final w = ((box.maxWidth - gap * 2) / 3).floorToDouble();
          final tiles = _places.isEmpty
              ? [for (var i = 0; i < 3; i++) _skeleton(w)]
              : [for (final p in _places) _tile(p, w)];
          return Wrap(spacing: gap, runSpacing: 14, children: tiles);
        }),
      ],
    );
  }

  Widget _skeleton(double w) => SizedBox(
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

  Widget _tile(PopularPlace p, double w) {
    final fallback = Container(
      color: RideUi.tile(context),
      alignment: Alignment.center,
      child: Icon(iconForPlaceType(p.type), size: 30, color: RideUi.muted(context)),
    );
    final km = p.distanceKm == null
        ? ''
        : ', ${'{km} km away'.trf({'km': p.distanceKm! < 10 ? p.distanceKm!.toStringAsFixed(1) : p.distanceKm!.round()})}';
    return Semantics(
      button: true,
      label: '${'Book a ride to {place}'.trf({'place': p.name})}${p.category.isEmpty ? '' : ', ${p.category}'}$km',
      excludeSemantics: true,
      child: SizedBox(
        width: w,
        child: InkWell(
          key: ValueKey('popular-${p.id}'),
          borderRadius: BorderRadius.circular(14),
          onTap: () => widget.onTap(p),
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
          ]),
        ),
      ),
    );
  }
}
