import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' hide Cap;
import 'package:url_launcher/url_launcher.dart';

import '../../../core/constants/app_colors.dart';
import '../../../l10n/l10n.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import 'map_styles.dart' show kMapStyleNight;

// ─────────────────────────────────────────────────────────────────────────────
// The rider's live location in the ride chat (driver side): a small map with
// the rider's pin, whether it is still live, when it last moved (the
// timestamp), and Navigate — Google Maps directions to that spot. The rider
// shares it from their chat until pickup (server: /rides/:id/messages/
// location); every 3 s poll of the chat brings the newest place.
// ─────────────────────────────────────────────────────────────────────────────

const _liveRed = Color(0xFFDC2626);

/// Is [m] (a chat message from the server) a location share with a place?
bool isLocationMessage(Map m) => m['kind'] == 'location' && _num(m['lat']) != null && _num(m['lng']) != null;

double? _num(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}');

/// "10:43 AM" on this phone's clock; '' when [t] is not a time.
String chatTime(Object? t) {
  final d = (t is DateTime ? t : DateTime.tryParse('${t ?? ''}'))?.toLocal();
  if (d == null) return '';
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
}

/// Opens directions to a place (Google Maps app, else maps in the browser).
class ChatDirections {
  ChatDirections._();

  /// Opens [uri]; true when something opened. Tests replace it.
  static Future<bool> Function(Uri uri, {bool external}) open = _open;

  static Future<bool> _open(Uri uri, {bool external = false}) =>
      launchUrl(uri, mode: external ? LaunchMode.externalApplication : LaunchMode.platformDefault);

  static Future<bool> to(double lat, double lng) async {
    try {
      if (await open(Uri.parse('google.navigation:q=$lat,$lng&mode=d'))) return true;
    } catch (_) {}
    try {
      return await open(
        Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$lat,$lng&travelmode=driving'),
        external: true,
      );
    } catch (_) {
      return false;
    }
  }

  @visibleForTesting
  static void reset() => open = _open;
}

/// [v] to 4 decimals (about 11 m): the chat's map picture changes only
/// when the place really moved.
double chatMapRound(double v) => double.parse(v.toStringAsFixed(4));

/// The key of the chat's lite map for a place: a new key, a new picture.
String chatMapKey(double lat, double lng) => 'chat-map-${lat.toStringAsFixed(4)},${lng.toStringAsFixed(4)}';

/// The rider's location in the chat: map, Live / Ended, "updated" time, Navigate.
class LocationBubble extends StatelessWidget {
  final Map message;
  /// The rider's name, for the title.
  final String riderName;
  const LocationBubble({super.key, required this.message, required this.riderName});

  @override
  Widget build(BuildContext context) {
    final lat = _num(message['lat'])!, lng = _num(message['lng'])!;
    final live = message['live'] == true;
    final at = chatTime(message['locAt'] ?? message['createdAt']);
    // The picture is of the place to about 11 m (4 decimals). Keyed to 5, a
    // rider's live share moving a metre or two rebuilt the lite map — a new
    // map picture — every few seconds while the chat was open. Navigate
    // still goes to the exact point.
    final place = LatLng(chatMapRound(lat), chatMapRound(lng));
    final acc = _num(message['accuracy']);
    return SizedBox(
      width: 252,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            height: 140,
            child: Stack(children: [
              // A picture of the map (lite mode): taps open directions.
              AbsorbPointer(
                child: GoogleMap(
                  // A new place: a new picture.
                  key: ValueKey(chatMapKey(lat, lng)),
                  liteModeEnabled: true,
                  initialCameraPosition: CameraPosition(target: place, zoom: 16),
                  style: AppColors.dark ? kMapStyleNight : null,
                  markers: {Marker(markerId: const MarkerId('rider'), position: place)},
                  zoomControlsEnabled: false,
                  myLocationButtonEnabled: false,
                  mapToolbarEnabled: false,
                  compassEnabled: false,
                ),
              ),
              Positioned.fill(
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(key: const ValueKey('chat-map-tap'), onTap: () => ChatDirections.to(lat, lng)),
                ),
              ),
              if (live)
                Positioned(
                  left: 8,
                  top: 8,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(color: _liveRed, borderRadius: BorderRadius.circular(20)),
                    child: Text('LIVE'.tr,
                        style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.6)),
                  ),
                ),
            ]),
          ),
        ),
        const SizedBox(height: 10),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text("{name}'s live location".trf({'name': riderName}),
                maxLines: 2, overflow: TextOverflow.ellipsis, style: Cap.body(size: 14.5, weight: FontWeight.w700)),
            const SizedBox(height: 3),
            Row(children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: live ? _liveRed : Cap.muted, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  (live ? 'Live · updated {time}' : 'Ended · last updated {time}').trf({'time': at}),
                  key: const ValueKey('location-status'),
                  style: Cap.caption(size: 12.5),
                ),
              ),
            ]),
            if (acc != null && acc > 50) ...[
              const SizedBox(height: 3),
              Text('Accurate to about {m} m'.trf({'m': '${acc.round()}'}), style: Cap.caption(size: 12)),
            ],
          ]),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 42,
          child: FilledButton.icon(
            key: const ValueKey('chat-navigate'),
            style: FilledButton.styleFrom(
              backgroundColor: Cap.accent,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () => ChatDirections.to(lat, lng),
            icon: const Icon(Icons.navigation_rounded, size: 18),
            label: Text('Navigate'.tr, style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ),
      ]),
    );
  }
}
