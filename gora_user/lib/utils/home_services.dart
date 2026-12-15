import 'package:flutter/material.dart';

import '../config/app_config.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The service tiles on the rider home ("Bike", "Auto", "Cab" …).
//
// The admin manages them in app config: GET /api/app-config?app=user →
// config.services = [{ key, label?, imageUrl?, bgColor?, active? }]. A tile
// takes the admin's label, image and background ("#RRGGBB") when set and is
// hidden when active is false; the admin's order is the order shown. Without
// that field (an older server) the tiles are exactly the built-in ones below,
// in this order. Every tile sits on the same soft blue unless the admin gave
// it a background (light theme; the dark theme keeps a dark tile).
// ─────────────────────────────────────────────────────────────────────────────

/// The built-in tiles. 'key' picks the booking flow; 'short' is the caption
/// (English: the home screen shows it in the app's language, `.tr`); 'tile'
/// is the bundled artwork (also the placeholder and fallback for an admin
/// image); 'tileIcon' stands in where there is no artwork.
const List<Map<String, dynamic>> kHomeServices = [
  {'key': 'bike', 'icon': 'assets/images/bike-bluebg.webp', 'tile': 'assets/images/services/bike.png', 'short': 'Bike', 'label': 'Bike ride'},
  {'key': 'auto', 'icon': 'assets/images/auto-bluebg.webp', 'tile': 'assets/images/services/auto.png', 'short': 'Auto', 'label': 'Auto ride'},
  {'key': 'cab', 'icon': 'assets/images/texi2-bluebg.webp', 'tile': 'assets/images/services/cab.png', 'short': 'Cab', 'label': 'Cab ride'},
  {'key': 'rental', 'icon': 'assets/images/rental-bluebg.webp', 'tile': 'assets/images/services/rental.png', 'short': 'Rental', 'label': 'Rentals'},
  {'key': 'outstation', 'icon': 'assets/images/out-station-bluebg.webp', 'tile': 'assets/images/services/outstation.png', 'short': 'Outstation', 'label': 'Outstation'},
  {'key': 'parcel', 'icon': 'assets/images/parcel-bluebg.webp', 'tile': 'assets/images/services/parcel.png', 'short': 'Parcel', 'label': 'Parcel'},
  {'key': 'hire_driver', 'icon': 'assets/images/hiredriver-bluebg.webp', 'tile': 'assets/images/services/hire_driver.png', 'short': 'Hire driver', 'label': 'Hire driver'},
  {'key': 'inquiry', 'icon': 'assets/images/query-bluebg.webp', 'tile': 'assets/images/services/inquiry.png', 'short': 'Inquiry', 'label': 'Any inquiry'},
];

/// The admin's tile background (`config.services[].bgColor`, "#RRGGBB"; a
/// leading "#" is optional) as an opaque colour; null for anything else
/// (empty, a name like "blue", a bad hex), so the tile keeps the default.
Color? serviceTileColor(Object? raw) {
  if (raw is! String) return null;
  var h = raw.trim();
  if (h.startsWith('#')) h = h.substring(1);
  if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(h)) return null;
  return Color(0xFF000000 | int.parse(h, radix: 16));
}

/// The tiles to show for the admin's `config.services` ([cfg]).
///
/// Each entry the admin lists, in the admin's order: its 'short' caption
/// replaced by `label` and an 'imageUrl' (absolute, via AppConfig.imageUrl)
/// added when those are set; `active: false` hides it. Keys the app has no
/// booking flow for are skipped, a repeated key counts once, and built-in
/// tiles the list does not mention keep their place after the listed ones.
/// Anything but a non-empty list (an older server) gives the built-in tiles.
List<Map<String, dynamic>> homeServicesFrom(Object? cfg) {
  if (cfg is! List || cfg.isEmpty) return kHomeServices;
  final byKey = {for (final d in kHomeServices) d['key'] as String: d};
  final seen = <String>{};
  final out = <Map<String, dynamic>>[];
  for (final e in cfg.whereType<Map>()) {
    final key = (e['key'] ?? '').toString().trim();
    final base = byKey[key];
    if (base == null || !seen.add(key)) continue;
    if (e['active'] == false) continue;
    final label = (e['label'] ?? '').toString().trim();
    var image = (e['imageUrl'] ?? '').toString().trim();
    if (image.isNotEmpty && !image.startsWith('http') && !image.startsWith('/')) image = '/$image';
    final bg = serviceTileColor(e['bgColor']);
    out.add({
      ...base,
      if (label.isNotEmpty) 'short': label,
      if (image.isNotEmpty) 'imageUrl': AppConfig.imageUrl(image),
      'bgColor': ?bg,
    });
  }
  for (final d in kHomeServices) {
    if (!seen.contains(d['key'])) out.add(d);
  }
  return out;
}
