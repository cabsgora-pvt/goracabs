import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../services/api_service.dart';

/// A saved place (Home / Work / Office / Other): the address and, when it was
/// saved by this build, its coordinates. Favourites saved by an older build
/// were the address alone; those are looked up the first time they are tapped.
class FavouritePlace {
  final String address;
  final double? lat;
  final double? lng;
  const FavouritePlace(this.address, {this.lat, this.lng});

  bool get hasCoords => lat != null && lng != null;

  Map<String, dynamic> toJson() => {'address': address, 'lat': lat, 'lng': lng};

  /// Reads both shapes: {address, lat, lng} and a legacy plain string.
  static FavouritePlace? fromJson(dynamic v) {
    if (v is String) return v.trim().isEmpty ? null : FavouritePlace(v.trim());
    if (v is Map) {
      final a = (v['address'] ?? '').toString().trim();
      if (a.isEmpty) return null;
      final lat = ApiService.toDoubleOrNull(v['lat']), lng = ApiService.toDoubleOrNull(v['lng']);
      final ok = lat != null && lng != null && !(lat == 0 && lng == 0);
      return FavouritePlace(a, lat: ok ? lat : null, lng: ok ? lng : null);
    }
    return null;
  }

  /// The stored favourites map (label → place); unreadable entries are skipped.
  static Map<String, FavouritePlace> decodeAll(String? raw) {
    if (raw == null || raw.isEmpty) return {};
    try {
      final m = jsonDecode(raw);
      if (m is! Map) return {};
      final out = <String, FavouritePlace>{};
      m.forEach((k, v) {
        final p = fromJson(v);
        if (p != null) out[k.toString()] = p;
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  static String encodeAll(Map<String, FavouritePlace> m) =>
      jsonEncode(m.map((k, v) => MapEntry(k, v.toJson())));
}

/// Home and Work kept on the server (GET / PUT /auth/user/saved-places), so
/// they follow the rider to a new phone. The phone keeps its own copy
/// ('fav_locations') and shows it at once; the server's answer then wins.
/// Office / Other stay on the phone only.
///
/// A change made here is marked "pending" until the server has it, so a save
/// made offline is sent the next time home opens instead of being overwritten
/// by the server's older copy. The first sync on a phone sends up the Home /
/// Work saved before the server kept them. A failure of any kind (offline, a
/// 502, an older server without the route) changes nothing on screen.
class SavedPlacesSync {
  SavedPlacesSync._();

  /// App label → the server's key.
  static const serverKeys = {'Home': 'home', 'Work': 'work'};

  static const _pendingKey = 'saved_places_pending_v1';
  static const _syncedKey = 'saved_places_synced_v1';

  /// The server's {address, lat, lng} for [p] (null clears it). An
  /// address-only legacy place has no coordinates to send: it goes up once
  /// it has them (the first tap looks them up).
  static Map<String, dynamic>? _body(FavouritePlace? p) =>
      p == null ? null : {'address': p.address, 'lat': p.lat, 'lng': p.lng};

  static Future<Set<String>> _pending(SharedPreferences prefs) async {
    try {
      final raw = prefs.getString(_pendingKey);
      final v = raw == null ? null : jsonDecode(raw);
      if (v is List) return v.map((e) => e.toString()).where(serverKeys.containsKey).toSet();
    } catch (_) {}
    return {};
  }

  static Future<void> _setPending(SharedPreferences prefs, Set<String> labels) async {
    if (labels.isEmpty) {
      await prefs.remove(_pendingKey);
    } else {
      await prefs.setString(_pendingKey, jsonEncode(labels.toList()..sort()));
    }
  }

  /// The places in a saved-places answer, label → place (null = none saved),
  /// for the labels the answer names; null when it is not such an answer.
  static Map<String, FavouritePlace?>? _placesIn(Map<String, dynamic> res) {
    final places = res['places'];
    if (res['error'] != null || places is! Map) return null;
    final out = <String, FavouritePlace?>{};
    serverKeys.forEach((label, key) {
      if (!places.containsKey(key)) return;
      final v = places[key];
      if (v == null) {
        out[label] = null;
      } else {
        final p = FavouritePlace.fromJson(v);
        // A malformed entry is not a "cleared" one: the phone's copy stays.
        if (p != null) out[label] = p;
      }
    });
    return out;
  }

  /// [local] with the server's Home / Work in place (a null one removed).
  static Map<String, FavouritePlace> apply(Map<String, FavouritePlace> local, Map<String, FavouritePlace?> server) {
    final out = Map<String, FavouritePlace>.of(local);
    server.forEach((label, p) {
      if (p == null) {
        out.remove(label);
      } else {
        out[label] = p;
      }
    });
    return out;
  }

  /// Brings the server and [local] (the phone's favourites) in line.
  ///
  /// Returns the server's Home / Work (label → place, null = none) for the
  /// caller to [apply], or null when the server could not be asked — then
  /// nothing changes.
  static Future<Map<String, FavouritePlace?>?> sync(Map<String, FavouritePlace> local) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final pending = await _pending(prefs);
      if (prefs.getBool(_syncedKey) != true) {
        // First sync on this phone: Home / Work saved here before go up.
        for (final l in serverKeys.keys) {
          if (local.containsKey(l)) pending.add(l);
        }
      }
      // What can be sent now: a clear, or a place with coordinates. An
      // address-only one stays pending (and the phone's copy is kept) until
      // its first tap looks the coordinates up.
      final send = {for (final l in pending) if (local[l] == null || local[l]!.hasCoords) l};
      var still = pending.difference(send);
      Map<String, dynamic> res;
      if (send.isNotEmpty) {
        res = await ApiService.putSavedPlaces({for (final l in send) serverKeys[l]!: _body(local[l])});
        final status = res['httpStatus'];
        if (res['error'] != null && status is int && status >= 400 && status < 500 &&
            status != 401 && status != 404 && status != 408 && status != 429) {
          // Refused outright (not a network problem): stop retrying it and
          // take what the server has.
          res = await ApiService.getSavedPlaces();
        }
      } else {
        res = await ApiService.getSavedPlaces();
      }
      final server = _placesIn(res);
      if (server == null) return null;
      // Added meanwhile by a save / clear on this phone: still to send.
      still = still.union((await _pending(prefs)).difference(pending));
      await prefs.setBool(_syncedKey, true);
      await _setPending(prefs, still);
      // The phone's unsent changes win over the server's copy.
      server.removeWhere((l, _) => still.contains(l));
      return server;
    } catch (_) {
      return null;
    }
  }

  /// Sends a saved (or, with null, cleared) [label] to the server. Only Home
  /// and Work are kept there. Never throws: a failed send stays pending and
  /// goes with the next [sync].
  static Future<bool> push(String label, FavouritePlace? place) async {
    final key = serverKeys[label];
    if (key == null) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final pending = await _pending(prefs)..add(label);
      await _setPending(prefs, pending);
      // An address-only place has no coordinates to send yet.
      if (place != null && !place.hasCoords) return false;
      final res = await ApiService.putSavedPlaces({key: _body(place)});
      if (_placesIn(res) == null) return false;
      final now = await _pending(prefs)..remove(label);
      await _setPending(prefs, now);
      return true;
    } catch (_) {
      return false;
    }
  }
}
