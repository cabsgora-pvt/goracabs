import 'package:flutter/foundation.dart';
import '../../l10n/l10n.dart';
import '../../services/driver_api_service.dart';

// Go Home / destination mode (server: lib/go-home, GET/POST/DELETE/PUT
// /auth/driver/go-home). The driver picks a place — their saved Home, a
// searched place or a pin on the map — and while the mode is on they get only
// instant Taxi / Parcel rides whose drop takes them closer to it. The server
// decides everything (uses per day, time limit, when it ends); the app shows
// it and sends the driver's choice.

/// A place the mode can head to.
class GoHomePlace {
  final double lat, lng;
  final String address;
  const GoHomePlace({required this.lat, required this.lng, this.address = ''});

  static GoHomePlace? fromJson(Object? j) {
    if (j is! Map) return null;
    final lat = _d(j['lat']), lng = _d(j['lng']);
    if (lat == null || lng == null) return null;
    return GoHomePlace(lat: lat, lng: lng, address: (j['address'] ?? '').toString());
  }

  Map<String, dynamic> toJson() => {'lat': lat, 'lng': lng, 'address': address};

  /// The address, or "Pinned place" when the server has none.
  String get label => address.trim().isNotEmpty && address != 'Pinned location' ? address.trim() : 'Pinned place'.tr;
}

double? _d(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
int _i(Object? v) => _d(v)?.round() ?? 0;
DateTime? _t(Object? v) => v == null ? null : DateTime.tryParse('$v')?.toLocal();

/// The mode as the server has it.
class GoHomeState {
  /// The admin has the feature on (and allows at least one use a day).
  final bool enabled;
  final int usesPerDay, usesLeft;
  final double maxHours;
  final bool active;
  final GoHomePlace? destination;
  final DateTime? expiresAt;
  /// How the last use ended ('arrived', 'completed_near', 'expired',
  /// 'disabled', 'driver'); '' when it is on or never was.
  final String lastEnd;
  final GoHomePlace? home;
  const GoHomeState({
    this.enabled = false,
    this.usesPerDay = 0,
    this.usesLeft = 0,
    this.maxHours = 2,
    this.active = false,
    this.destination,
    this.expiresAt,
    this.lastEnd = '',
    this.home,
  });

  factory GoHomeState.fromJson(Map<String, dynamic> j) => GoHomeState(
        enabled: j['enabled'] == true,
        usesPerDay: _i(j['usesPerDay']),
        usesLeft: _i(j['usesLeft']),
        maxHours: _d(j['maxHours']) ?? 2,
        active: j['active'] == true,
        destination: GoHomePlace.fromJson(j['destination']),
        expiresAt: _t(j['expiresAt']),
        lastEnd: j['lastEnd'] is Map ? '${(j['lastEnd'] as Map)['reason'] ?? ''}' : '',
        home: GoHomePlace.fromJson(j['home']),
      );
}

/// "2 uses left today" / "1 use left today" / "No uses left today".
String goHomeUsesText(int n) => n <= 0
    ? 'No uses left today'.tr
    : n == 1
        ? '1 use left today'.tr
        : '{n} uses left today'.trf({'n': n});

/// "Up to 2 hours" / "Up to 1.5 hours" (how long one use lasts).
String goHomeHoursText(double h) => h == 1
    ? 'Lasts up to 1 hour'.tr
    : 'Lasts up to {h} hours'.trf({'h': h == h.roundToDouble() ? h.toStringAsFixed(0) : h.toString()});

/// Why the mode went off by itself — shown once (null: say nothing).
String? goHomeEndText(String reason) => switch (reason) {
      'arrived' => 'You reached your destination. Go Home is off.'.tr,
      'completed_near' => 'Your ride dropped you near your destination. Go Home is off.'.tr,
      'expired' => 'Go Home time is over. It is off now.'.tr,
      'disabled' => 'Go Home was turned off by Gora.'.tr,
      _ => null,
    };

/// A refusal from the server as the driver should read it.
String goHomeErrorText(Map<String, dynamic> res) => switch ('${res['code'] ?? ''}') {
      'GO_HOME_OFF' => 'Go Home is not available right now.'.tr,
      'OFFLINE' => 'Go online to use Go Home.'.tr,
      'GO_HOME_SERVICE' => 'Go Home works with Taxi and Parcel rides. Turn one of them on in Ride preferences.'.tr,
      'GO_HOME_LIMIT' => 'You have used Go Home as many times as allowed today. Try again tomorrow.'.tr,
      'GO_HOME_ACTIVE' => 'Go Home is already on.'.tr,
      'GO_HOME_NEAR' => 'You are already near this place.'.tr,
      'NO_HOME' => 'Save your home first.'.tr,
      'BAD_PLACE' => 'Pick a place from the search or the map.'.tr,
      _ => '${res['error'] ?? ''}'.trim().isNotEmpty ? '${res['error']}' : 'Could not reach Gora. Please try again.'.tr,
    };

/// The mode, kept for the home screen. One per app: the home tile and the
/// sheet share it.
class GoHomeController extends ChangeNotifier {
  GoHomeController._();
  static GoHomeController instance = GoHomeController._();

  /// A fresh controller (tests).
  @visibleForTesting
  static void debugReset() => instance = GoHomeController._();

  GoHomeState? _state;
  GoHomeState? get state => _state;
  bool _busy = false;
  bool get busy => _busy;

  /// Set when the mode went off by itself since the app last saw it on;
  /// [takeEndNotice] reads it once.
  String? _endNotice;
  String? takeEndNotice() {
    final n = _endNotice;
    _endNotice = null;
    return n;
  }

  void _apply(Map<String, dynamic> res) {
    final next = GoHomeState.fromJson(res);
    if (_state?.active == true && !next.active) _endNotice = goHomeEndText(next.lastEnd);
    _state = next;
    notifyListeners();
  }

  /// Reads the mode. Returns an error text, or null.
  Future<String?> load() async {
    try {
      final res = await DriverApiService.get('/auth/driver/go-home');
      if (res['error'] != null) return goHomeErrorText(res);
      _apply(res);
      return null;
    } catch (_) {
      return 'Could not reach Gora. Please try again.'.tr;
    }
  }

  Future<String?> _write(Future<Map<String, dynamic>> Function() call) async {
    if (_busy) return null;
    _busy = true;
    notifyListeners();
    try {
      final res = await call();
      // A refusal still carries the mode as it is (uses left …).
      if (res.containsKey('enabled')) _apply(res);
      return res['error'] != null ? goHomeErrorText(res) : null;
    } catch (_) {
      return 'Could not reach Gora. Please try again.'.tr;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Turns the mode on towards [place] (optionally saving it as Home).
  Future<String?> start(GoHomePlace place, {bool saveAsHome = false}) => _write(() => DriverApiService.post(
      '/auth/driver/go-home', {...place.toJson(), if (saveAsHome) 'saveAsHome': true},
      auth: true));

  /// Turns the mode on towards the saved Home.
  Future<String?> startHome() =>
      _write(() => DriverApiService.post('/auth/driver/go-home', {'useHome': true}, auth: true));

  /// Turns the mode off.
  Future<String?> stop() => _write(() => DriverApiService.delete('/auth/driver/go-home'));

  /// Saves [place] as Home (null clears it).
  Future<String?> saveHome(GoHomePlace? place) =>
      _write(() => DriverApiService.put('/auth/driver/go-home', {'home': place?.toJson()}));
}

/// One place suggestion from the search (GET /places/autocomplete).
class PlaceSuggestion {
  final String placeId, title, subtitle;
  const PlaceSuggestion(this.placeId, this.title, this.subtitle);
}

/// Place search for Go Home: the server's Google Places proxy, one billing
/// session per search.
class GoHomePlaces {
  static Future<List<PlaceSuggestion>> search(String q, {double? lat, double? lng, String session = ''}) async {
    final query = q.trim();
    if (query.length < 2) return const [];
    final params = <String, String>{
      'q': query,
      if (lat != null && lng != null) ...{'lat': '$lat', 'lng': '$lng'},
      if (session.isNotEmpty) 'sessiontoken': session,
    };
    final res = await DriverApiService.get('/places/autocomplete?${Uri(queryParameters: params).query}');
    final list = res['predictions'];
    if (list is! List) return const [];
    return [
      for (final p in list.whereType<Map>())
        if ('${p['placeId'] ?? ''}'.isNotEmpty)
          PlaceSuggestion('${p['placeId']}', '${p['mainText'] ?? p['description'] ?? ''}', '${p['secondaryText'] ?? ''}'),
    ];
  }

  static Future<GoHomePlace?> details(PlaceSuggestion s, {String session = ''}) async {
    final params = {'placeId': s.placeId, if (session.isNotEmpty) 'sessiontoken': session};
    final res = await DriverApiService.get('/places/details?${Uri(queryParameters: params).query}');
    final p = GoHomePlace.fromJson(res);
    if (p == null) return null;
    final addr = p.address.trim().isNotEmpty ? p.address : [s.title, s.subtitle].where((x) => x.isNotEmpty).join(', ');
    return GoHomePlace(lat: p.lat, lng: p.lng, address: addr);
  }

  /// The address of a map pin ('' when none could be found).
  static Future<String> addressAt(double lat, double lng) async {
    try {
      final res = await DriverApiService.get('/places/reverse?lat=$lat&lng=$lng');
      return '${res['address'] ?? ''}'.trim();
    } catch (_) {
      return '';
    }
  }
}
