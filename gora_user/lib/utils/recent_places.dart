import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'geo.dart';

// ─────────────────────────────────────────────────────────────────────────────
// "Recent" drop-offs on the rider home (client ask: "remove location in same
// location"): the same place never shows twice, the rider can remove one
// (kept hidden on this phone), and the list fills up again from the next
// rides. A place where the rider is standing is not offered either — there is
// no ride to take to it.
//
// A recent place is a map: {name, address, fullAddress, lat, lng} — "Clock
// Tower" / "Sardar Market, Jodhpur" from "Clock Tower, Sardar Market, Jodhpur".
// ─────────────────────────────────────────────────────────────────────────────

/// Two points this close are one place (a pin dropped at the gate one day and
/// at the door the next).
const double kSamePlaceMeters = 150;

/// The same name this close is one place ("Clock Tower, Sardar Market" and
/// "Clock Tower, Jodhpur"); two "Unnamed Road"s across town are not.
const double kSameNameMeters = 2000;

/// How many recent places home shows.
const int kRecentShown = 3;

/// The prefs key for the places the rider removed.
const String kHiddenRecentsKey = 'home_hidden_recents';

String _norm(String s) => s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

double? _d(Object? v) => v is num ? v.toDouble() : null;

/// Whether [a] and [b] are the same place: the same address, the same name
/// (within [kSameNameMeters]), or pins within [kSamePlaceMeters].
bool isSameRecentPlace(Map<String, dynamic> a, Map<String, dynamic> b) {
  final aLat = _d(a['lat']), aLng = _d(a['lng']), bLat = _d(b['lat']), bLng = _d(b['lng']);
  final dist = aLat == null || aLng == null || bLat == null || bLng == null
      ? null
      : haversineMeters(aLat, aLng, bLat, bLng);
  final aFull = _norm((a['fullAddress'] ?? '').toString()), bFull = _norm((b['fullAddress'] ?? '').toString());
  if (aFull.isNotEmpty && aFull == bFull) return true;
  if (dist != null && dist <= kSamePlaceMeters) return true;
  final aName = _norm((a['name'] ?? '').toString()), bName = _norm((b['name'] ?? '').toString());
  return aName.isNotEmpty && aName == bName && (dist == null || dist <= kSameNameMeters);
}

/// Every recent drop-off from the ride history (GET /rides/user, newest
/// first), each place once: completed taxi rides with a real drop pin. Taxi
/// only — the tile books a taxi to it, and a rental / hire "drop" is just the
/// pickup again.
List<Map<String, dynamic>> recentPlacesFrom(List rides) {
  final out = <Map<String, dynamic>>[];
  for (final r in rides) {
    if (r is! Map) continue;
    if ((r['status'] ?? '').toString() != 'completed') continue;
    if ((r['service'] ?? 'taxi').toString() != 'taxi') continue;
    final addr = (r['dropAddress'] ?? '').toString().trim();
    final lat = _d(r['dropLat']), lng = _d(r['dropLng']);
    if (addr.isEmpty || lat == null || lng == null) continue;
    // "Phoenix Marketcity, Viman Nagar, Pune" → title "Phoenix Marketcity",
    // subtitle the rest; a single-part address is shown as the title only.
    final comma = addr.indexOf(',');
    final place = <String, dynamic>{
      'name': comma > 0 ? addr.substring(0, comma).trim() : addr,
      'address': comma > 0 ? addr.substring(comma + 1).trim() : '',
      'fullAddress': addr,
      'lat': lat,
      'lng': lng,
    };
    // Newest first: an older visit to the same place adds nothing.
    if (out.any((p) => isSameRecentPlace(p, place))) continue;
    out.add(place);
  }
  return out;
}

/// The recent places home shows: [all] without the ones the rider removed
/// ([hidden]) and without the place they are at ([here], the pickup), the
/// first [max] of what is left — so removing one brings up the next.
List<Map<String, dynamic>> visibleRecentPlaces(
  List<Map<String, dynamic>> all, {
  List<Map<String, dynamic>> hidden = const [],
  ({double lat, double lng})? here,
  int max = kRecentShown,
}) {
  final out = <Map<String, dynamic>>[];
  for (final p in all) {
    if (hidden.any((h) => isSameRecentPlace(h, p))) continue;
    if (here != null &&
        haversineMeters(here.lat, here.lng, (p['lat'] as num).toDouble(), (p['lng'] as num).toDouble()) <=
            kSamePlaceMeters) {
      continue;
    }
    out.add(p);
    if (out.length == max) break;
  }
  return out;
}

/// The recent places the rider removed, kept on this phone (newest last, at
/// most 50).
class HiddenRecents {
  HiddenRecents._();

  static const int _max = 50;

  static Future<List<Map<String, dynamic>>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kHiddenRecentsKey);
      if (raw == null || raw.isEmpty) return [];
      final list = jsonDecode(raw);
      if (list is! List) return [];
      return [for (final e in list.whereType<Map>()) e.cast<String, dynamic>()];
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<Map<String, dynamic>> hidden) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final keep = hidden.length > _max ? hidden.sublist(hidden.length - _max) : hidden;
      await prefs.setString(kHiddenRecentsKey, jsonEncode([
        for (final h in keep)
          {'name': h['name'], 'fullAddress': h['fullAddress'], 'lat': h['lat'], 'lng': h['lng']},
      ]));
    } catch (_) {}
  }
}
