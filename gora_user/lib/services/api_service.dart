import 'dart:io' show HttpDate;
import 'dart:math';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/app_config.dart';
import '../config/app_version.dart';
import '../utils/parcel_sizes.dart' show kMaxParcelKg;
import '../utils/server_errors.dart';
import '../utils/store_links.dart';
import 'device_id.dart';
import 'session_guard.dart';

class ApiService {
  static String get baseUrl => AppConfig.apiBaseUrl;

  // ── Auth token ────────────────────────────────────────────
  // Kept in the platform keystore (flutter_secure_storage), not in
  // SharedPreferences, where it sat in a plain XML file that also went into
  // device backups. A token saved by an older build is moved over once, the
  // first time it is read. Where the keystore cannot be used at all, the token
  // stays in SharedPreferences, as before, rather than signing the rider out.
  static const _tokenKey = 'user_token';
  static const FlutterSecureStorage _secure = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  static Future<String?> _secureRead() async {
    try {
      return await _secure.read(key: _tokenKey);
    } catch (_) {
      return null;
    }
  }

  static Future<bool> _secureWrite(String token) async {
    try {
      await _secure.write(key: _tokenKey, value: token);
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> getToken() async {
    final s = await _secureRead();
    if (s != null && s.isNotEmpty) return s;
    // One-time migration from SharedPreferences.
    final prefs = await SharedPreferences.getInstance();
    final legacy = prefs.getString(_tokenKey);
    if (legacy == null || legacy.isEmpty) return null;
    if (await _secureWrite(legacy)) await prefs.remove(_tokenKey);
    return legacy;
  }

  static Future<void> saveToken(String token) async {
    SessionGuard.reset();
    final prefs = await SharedPreferences.getInstance();
    if (await _secureWrite(token)) {
      await prefs.remove(_tokenKey);
    } else {
      await prefs.setString(_tokenKey, token);
    }
  }

  static Future<void> clearToken() async {
    try {
      await _secure.delete(key: _tokenKey);
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
  }

  // Google Places autocomplete (via backend proxy)
  //
  // [lat]/[lng] bias the results towards the rider (the server passes a 50 km
  // location bias to Google, not strict bounds) and [sessionToken] groups the
  // keystrokes of one search with the place-details call that ends it (see
  // PlacesSession). Both are optional; the plain list form stays for callers
  // that do not care why a search came back empty.
  static Future<List<Map<String, dynamic>>> placesAutocomplete(String query,
      {double? lat, double? lng, String? sessionToken}) async {
    final r = await placesSearch(query, lat: lat, lng: lng, sessionToken: sessionToken);
    return r.predictions;
  }

  /// Autocomplete with the outcome: [PlacesResult.rateLimited] on a 429 (the
  /// per-IP cap), [PlacesResult.failed] when the request itself failed, so a
  /// screen can say "Too many searches" or "Couldn't search" instead of
  /// "No places found".
  static Future<PlacesResult> placesSearch(String query,
      {double? lat, double? lng, String? sessionToken}) async {
    if (query.trim().length < 2) return const PlacesResult([]);
    try {
      final res = await http.get(Uri.parse(placesAutocompleteUrl(query,
              lat: lat, lng: lng, sessionToken: sessionToken)), headers: await _tokenHeader())
          .timeout(requestTimeout);
      if (res.statusCode == 429) return const PlacesResult([], rateLimited: true);
      final data = jsonDecode(res.body);
      if (data is! Map) return const PlacesResult([], failed: true);
      if (res.statusCode >= 400) return const PlacesResult([], failed: true);
      final list = (data['predictions'] as List?) ?? const [];
      return PlacesResult(list.whereType<Map>().map((p) => Map<String, dynamic>.from(p)).toList());
    } catch (_) {
      return const PlacesResult([], failed: true);
    }
  }

  /// The autocomplete request URL. Coordinates are sent only when they are a
  /// real fix (finite, not 0,0).
  @visibleForTesting
  static String placesAutocompleteUrl(String query, {double? lat, double? lng, String? sessionToken}) {
    final b = StringBuffer('$baseUrl/places/autocomplete?q=${Uri.encodeQueryComponent(query)}');
    if (lat != null && lng != null && lat.isFinite && lng.isFinite && !(lat == 0 && lng == 0)) {
      b.write('&lat=${lat.toStringAsFixed(6)}&lng=${lng.toStringAsFixed(6)}');
    }
    if (sessionToken != null && sessionToken.isNotEmpty) {
      b.write('&sessiontoken=${Uri.encodeQueryComponent(sessionToken)}');
    }
    return b.toString();
  }

  // Reverse geocode: lat/lng → address string. Strips Plus Codes defensively
  // (in case backend hasn't been updated to filter them).
  static final RegExp _plusCodeRe = RegExp(r'^[A-Z0-9]{4,8}\+[A-Z0-9]{2,4}\b', caseSensitive: false);
  static Future<String> reverseGeocode(double lat, double lng) async {
    try {
      final res = await http.get(Uri.parse('$baseUrl/places/reverse?lat=$lat&lng=$lng'),
          headers: await _tokenHeader()).timeout(requestTimeout);
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      var addr = ((data['address'] as String?) ?? '').trim();
      if (addr.isEmpty) return '';
      // Strip leading Plus Code if present (e.g. "JJ4Q+39 Bopal" → "Bopal")
      if (_plusCodeRe.hasMatch(addr)) {
        addr = addr.replaceFirst(_plusCodeRe, '').replaceFirst(RegExp(r'^[\s,]+'), '').trim();
      }
      return addr;
    } catch (_) { return ''; }
  }

  /// A place's coordinates and address, or null.
  ///
  /// Always returns `lat` and `lng` as doubles and `address` as a String when
  /// it returns at all. The booking screens read them with `as num`, and an
  /// error answer ({error: ...}) or a coordinate sent as a string crashed them.
  /// [sessionToken]: the autocomplete session this pick ends (PlacesSession).
  static Future<Map<String, dynamic>?> placeDetails(String placeId, {String? sessionToken}) async {
    try {
      final st = (sessionToken != null && sessionToken.isNotEmpty)
          ? '&sessiontoken=${Uri.encodeQueryComponent(sessionToken)}' : '';
      final res = await http.get(Uri.parse('$baseUrl/places/details?placeId=${Uri.encodeQueryComponent(placeId)}$st'),
          headers: await _tokenHeader()).timeout(requestTimeout);
      final raw = jsonDecode(res.body);
      if (raw is! Map) return null;
      final data = Map<String, dynamic>.from(raw);
      final lat = toDoubleOrNull(data['lat']), lng = toDoubleOrNull(data['lng']);
      if (lat == null || lng == null) return null;
      data['lat'] = lat;
      data['lng'] = lng;
      // Strip Plus Code prefix from address if Google returned one
      var addr = (data['address'] is String ? data['address'] as String : '').trim();
      if (addr.isNotEmpty && _plusCodeRe.hasMatch(addr)) {
        addr = addr.replaceFirst(_plusCodeRe, '').replaceFirst(RegExp(r'^[\s,]+'), '').trim();
      }
      data['address'] = addr;
      return data;
    } catch (_) { return null; }
  }

  /// The rider's token as an Authorization header, or none when signed out.
  /// The server counts its rate limits per account when a token comes with
  /// the call (fare estimates, nearby drivers, places, directions), so riders
  /// behind one mobile network's shared IP no longer use up each other's.
  static Future<Map<String, String>> _tokenHeader() async {
    String? t;
    try {
      t = await getToken();
    } catch (_) {}
    return _headers(token: t == null || t.isEmpty ? null : t, json: false);
  }

  /// The headers of every call: JSON (unless [json] is false), the phone's id
  /// (`x-device-id`, contract C11: empty when the phone has none), this
  /// build's version (`x-app-version`, e.g. 1.8.3 — the server knows from it
  /// what this app can answer, such as RideCheck from 1.8.3) and, when given,
  /// the rider's [token].
  static Future<Map<String, String>> _headers({String? token, bool json = true}) async => {
        if (json) 'Content-Type': 'application/json',
        'x-device-id': await DeviceId.get(),
        'x-app-version': kAppVersion,
        if (token != null) 'Authorization': 'Bearer $token',
      };

  /// What a rider reads when a call got no answer at all (offline, timeout).
  static const offlineMessage = 'Could not reach Gora. Check your connection.';

  /// The answer of [call], or `{offline: true, error}` when it threw — no
  /// network, a timeout — instead of the exception. For callers that keep a
  /// busy flag or a spinner up while the call is out: it always comes back.
  static Future<Map<String, dynamic>> orOffline(Future<Map<String, dynamic>> Function() call) async {
    try {
      return await call();
    } catch (_) {
      return {'offline': true, 'error': offlineMessage};
    }
  }

  /// How far the phone's clock is from the server's, from the `Date` header
  /// of the last answer (null until one carried it). Lets a server time such
  /// as the driver's last location fix be aged without trusting the phone's
  /// clock, which is often minutes off.
  static Duration? serverClockOffset;

  /// The server's "now", as near as the phone can tell.
  static DateTime serverNow() => DateTime.now().add(serverClockOffset ?? Duration.zero);

  static void _noteServerDate(http.Response res) {
    final raw = res.headers['date'];
    if (raw == null || raw.isEmpty) return;
    try {
      serverClockOffset = HttpDate.parse(raw).difference(DateTime.now());
    } catch (_) {}
  }

  /// A finite double from a JSON value (number or numeric string), else null.
  static double? toDoubleOrNull(dynamic v) {
    final d = v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
    return d != null && d.isFinite ? d : null;
  }

  /// How long one API call may take. Without it a request lost on a lossy
  /// network hung for about two minutes, and the ride-status poll (which skips
  /// while one is in flight) went quiet with it: "No driver found" reached the
  /// rider ~110 s after the server had closed the ride. A timeout throws a
  /// TimeoutException, handled like any dropped connection.
  static const requestTimeout = Duration(seconds: 20);

  /// An upload sends a photo over what may be a slow mobile link, so it gets
  /// longer than a plain call — but it no longer waits forever on a dead one.
  static const uploadTimeout = Duration(seconds: 60);

  static Future<Map<String, dynamic>> post(String path, Map<String, dynamic> body, {bool auth = false}) async {
    final token = auth ? await getToken() : null;
    final headers = await _headers(token: token);
    final res = await http.post(
      Uri.parse('$baseUrl$path'),
      headers: headers,
      body: jsonEncode(body),
    ).timeout(requestTimeout);
    return _decode(res, sentToken: token != null);
  }

  /// Decodes an API response without ever throwing.
  ///
  /// The core post/get used a bare `jsonDecode(res.body) as Map`, which throws
  /// whenever the body is not a JSON object — common in the real world: an
  /// nginx 502 returns HTML, a 204 returns nothing, and captive-portal wifi
  /// returns a login page for every request. The FormatException then
  /// propagated out of whichever screen made the call.
  ///
  /// Callers already check `res['error']`, so failures are surfaced that way.
  /// An error answer (HTTP 400+) also carries its status as `httpStatus`, for
  /// callers that branch on a 402 or a 409 rather than on wording.
  ///
  /// A 401 to a request that carried the rider's token means the server no
  /// longer accepts it: [SessionGuard] signs the rider out, once, saying why
  /// when the server said (SESSION_REVOKED, ACCOUNT_DELETED). The account
  /// deletion answer of the profile call (401 {accountDeleted: true}) keeps its
  /// own flow.
  ///
  /// A 403 signs out only when the account itself is refused —
  /// {code: 'ACCOUNT_BLOCKED' | 'ACCOUNT_DELETED'}. Every other 403 (not this
  /// rider's ride, an account hold, the driver must end the trip, ...) answers
  /// that one request and leaves the rider signed in.
  static Map<String, dynamic> _decode(http.Response res, {bool sentToken = false}) {
    _noteServerDate(res);
    final out = _decodeBody(res);
    if (res.statusCode >= 400) out['httpStatus'] = res.statusCode;
    // A known refusal in the rider's language (Hindi): see server_errors.dart.
    localizeServerError(out);
    if (sentToken) {
      final reason = SessionGuard.signOutReasonFor(res.statusCode, out);
      if (reason != null) SessionGuard.onUnauthorized(reason: reason);
    }
    return out;
  }

  static Map<String, dynamic> _decodeBody(http.Response res) {
    final body = res.body;
    if (body.trim().isEmpty) {
      return {'error': 'No response from server (HTTP ${res.statusCode})'};
    }
    try {
      final v = jsonDecode(body);
      if (v is Map<String, dynamic>) return v;
      return {'error': 'Unexpected response from server'};
    } catch (_) {
      return {
        'error': res.statusCode >= 500
            ? 'Server error (${res.statusCode}). Please try again.'
            : 'Could not read the server response. Check your connection.',
      };
    }
  }

  static Future<Map<String, dynamic>> get(String path) async {
    final token = await getToken();
    final headers = await _headers(token: token);
    final res = await http.get(Uri.parse('$baseUrl$path'), headers: headers).timeout(requestTimeout);
    return _decode(res, sentToken: token != null);
  }

  static Future<Map<String, dynamic>> delete(String path) async {
    final token = await getToken();
    final headers = await _headers(token: token);
    final res = await http.delete(Uri.parse('$baseUrl$path'), headers: headers).timeout(requestTimeout);
    return _decode(res, sentToken: token != null);
  }

  /// A PATCH with the rider's token, decoded like [post].
  static Future<Map<String, dynamic>> patch(String path, Map<String, dynamic> body) async {
    final token = await getToken();
    final headers = await _headers(token: token);
    final res = await http.patch(Uri.parse('$baseUrl$path'), headers: headers, body: jsonEncode(body))
        .timeout(requestTimeout);
    return _decode(res, sentToken: token != null);
  }

  /// A PUT with the rider's token, decoded like [post].
  static Future<Map<String, dynamic>> put(String path, Map<String, dynamic> body) async {
    final token = await getToken();
    final headers = await _headers(token: token);
    final res = await http.put(Uri.parse('$baseUrl$path'), headers: headers, body: jsonEncode(body))
        .timeout(requestTimeout);
    return _decode(res, sentToken: token != null);
  }

  // ── Saved places (Home / Work, kept on the server) ────────
  // GET → {places: {home: {address, lat, lng} | null, work: ... | null}}.
  // PUT {home?, work?} (null clears) → the same shape. Office / Other stay on
  // the phone only.
  static Future<Map<String, dynamic>> getSavedPlaces() => get('/auth/user/saved-places');
  static Future<Map<String, dynamic>> putSavedPlaces(Map<String, dynamic> body) =>
      put('/auth/user/saved-places', body);

  // ── Account requests (delete my account) ─────────────────
  // GET → { reasons: [..], requests: [{id, kind, status, reason, note, createdAt, handledAt, adminNote}],
  //         deletion?: {processInDays, walletBalance, needsWalletAck, blockedReason, duesAmount?} }
  // (deletion: a newer server; see DeletionInfo in delete_account_screen.dart).
  // POST: [walletAck] — the rider ticked "my wallet balance of ₹X will be
  // lost" — is sent only when ticked; without it a server that needs it
  // answers 400 {code: 'WALLET_ACK_REQUIRED', walletBalance}.
  static Future<Map<String, dynamic>> getAccountRequests() => get('/auth/user/account-request');
  static Future<Map<String, dynamic>> requestAccountDeletion(String reason, String note, {bool walletAck = false}) =>
      post('/auth/user/account-request',
          {'kind': 'delete', 'reason': reason, 'note': note, if (walletAck) 'walletAck': true}, auth: true);
  static Future<Map<String, dynamic>> withdrawAccountRequest(String id) =>
      delete('/auth/user/account-request?id=${Uri.encodeQueryComponent(id)}');

  // ── Notifications feed ───────────────────────────────────
  // { notifications: [{id, title, body, imageUrl, sentAt, type}] }
  static Future<Map<String, dynamic>> getNotifications() => get('/auth/user/notifications');

  // ── Admin-defined ride preferences ("Pet friendly", ...) ──
  // { preferences: [{id, key, name, description, icon, services}] }
  static Future<Map<String, dynamic>> getRidePreferences() => get('/ride-preferences');

  // ── App config (admin-managed content) ───────────────────
  // Only a config the server actually sent is kept: a failed fetch (offline,
  // a 502) used to be cached as {} for the rest of the session, so banners,
  // coupons and the update check stayed empty until a restart.
  static Map<String, dynamic>? _appConfigCache;
  static Future<Map<String, dynamic>> getAppConfig({bool force = false}) async {
    if (_appConfigCache != null && !force) return _appConfigCache!;
    try {
      // platform: a newer server answers with this platform's versions too
      // (config.versions.{android,ios}); an older one ignores it.
      final res = await get('/app-config?app=user&platform=${StoreLinks.platformName}');
      final cfg = res['config'];
      if (cfg is Map && res['error'] == null) {
        return _appConfigCache = cfg.cast<String, dynamic>();
      }
    } catch (_) {}
    return _appConfigCache ?? {};
  }

  /// The app config already fetched this session, without asking again
  /// (null before the first successful fetch).
  static Map<String, dynamic>? get cachedAppConfig => _appConfigCache;

  // ── Nearby drivers (live vehicles on map) ────────────────
  // Returns a list of {id, lat, lng, heading, vehicleType} — no PII.
  static Future<List<Map<String, dynamic>>> getNearbyDrivers(
      double lat, double lng, {double radiusKm = 5, String? vehicleType, String? service}) async {
    try {
      final vt = (vehicleType != null && vehicleType.isNotEmpty)
          ? '&vehicleType=${Uri.encodeQueryComponent(vehicleType)}'
          : '';
      // service: only drivers who could take it (its vehicle types + opt-in).
      final sv = (service != null && service.isNotEmpty) ? '&service=${Uri.encodeQueryComponent(service)}' : '';
      final res = await get('/rides/nearby-drivers?lat=$lat&lng=$lng&radius=$radiusKm$vt$sv');
      final list = (res['drivers'] as List?) ?? const [];
      return list.map((e) => (e as Map).cast<String, dynamic>()).toList();
    } catch (_) {
      return const [];
    }
  }

  // ── Wallet ───────────────────────────────────────────────
  static Future<Map<String, dynamic>> getWallet() => get('/wallet');
  // Money is added only through a verified Razorpay payment
  // (PaymentService.topUpWallet); POST /wallet is gone (410).
  //
  // Pays an outstation trip from the wallet BEFORE it is booked: no ride exists
  // yet, and /rides/book links the debit to the ride it creates. A ride paid by
  // wallet is debited by the SERVER when it completes — the app never charges it.
  static Future<Map<String, dynamic>> walletPrepay({required num amount, String? note}) =>
      post('/wallet/pay', {'amount': amount, 'note': ?note}, auth: true);

  /// Pays a COMPLETED wallet ride from the wallet - what is still due on a
  /// prepaid trip (prepaidShortfall). The server debits its own amountDue; no
  /// amount is sent. 200 {success, amount?, balance, alreadyPaid?}; 402
  /// {balance, amountDue} when the wallet is short; 409 {code: 'notPayableYet'}
  /// while the trip has not ended.
  static Future<Map<String, dynamic>> walletPayRide(String rideId) =>
      post('/wallet/pay', {'rideId': rideId}, auth: true);

  // ── Payment (Razorpay) ────────────────────────────────────
  static Map<String, dynamic>? _paymentConfigCache;
  static const Map<String, dynamic> _paymentConfigFallback = {
    'razorpay': {'enabled': false}, 'cashEnabled': true, 'walletEnabled': true,
  };
  // { razorpay: {enabled, keyId, mode}, cashEnabled, walletEnabled }
  // Only a real answer is cached. A failure (offline, a timeout, a 502 page)
  // used to be cached too, turning online payment off for the rest of the
  // session; now this call gets the safe fallback and the next one asks again.
  static Future<Map<String, dynamic>> getPaymentConfig({bool force = false}) async {
    if (_paymentConfigCache != null && !force) return _paymentConfigCache!;
    try {
      final res = await get('/payment/config');
      if (res['error'] == null && res['razorpay'] is Map) return _paymentConfigCache = res;
    } catch (_) {}
    return _paymentConfigCache ?? Map<String, dynamic>.from(_paymentConfigFallback);
  }

  /// Forgets the cached payment and app configs and the server clock offset
  /// (sign-in change, tests).
  static void resetConfigCaches() {
    _paymentConfigCache = null;
    _appConfigCache = null;
    serverClockOffset = null;
  }

  // purpose: 'wallet' (top-up), 'outstation_prepay' (before booking, no ride),
  // or 'ride' + rideId (pay that ride; the server charges its own amountDue).
  static Future<Map<String, dynamic>> createRazorpayOrder({required num amount, String purpose = 'wallet', String? rideId}) =>
      post('/payment/razorpay/order', {'amount': amount, 'purpose': purpose, 'rideId': ?rideId}, auth: true);

  // The server credits or settles what Razorpay captured, never an amount the
  // app names, so none is sent.
  static Future<Map<String, dynamic>> verifyRazorpayPayment({
    required String orderId, required String paymentId, required String signature,
    String purpose = 'wallet', String? rideId,
  }) =>
      post('/payment/razorpay/verify', {
        'orderId': orderId, 'paymentId': paymentId, 'signature': signature, 'purpose': purpose,
        'rideId': ?rideId,
      }, auth: true);

  // ── Auth ──────────────────────────────────────────────────
  static Future<Map<String, dynamic>> sendOtp(String phone) =>
      post('/auth/user/send-otp', {'phone': phone});

  /// [consent]: the Terms / Privacy Policy versions the rider agreed to by
  /// continuing ({terms, privacy}, from config.legal); left out when the
  /// config did not name them — the server then records its current ones.
  /// [googleTicket]: from [googleSignIn] when that Google account was not
  /// linked yet — this OTP then links it to the phone's account (the answer
  /// says `google: 'linked'`, or `'taken'` when another number has it).
  static Future<Map<String, dynamic>> verifyOtp(String phone, String otp, {Map<String, String>? consent, String? googleTicket}) =>
      post('/auth/user/verify-otp', {'phone': phone, 'otp': otp, 'consent': ?consent, 'googleTicket': ?googleTicket});

  /// "Continue with Google": a linked Google account answers like verifyOtp
  /// ({token, user}); one not linked yet answers {needPhone, googleTicket,
  /// email?, name?} and the rider finishes with the phone OTP.
  static Future<Map<String, dynamic>> googleSignIn(String idToken, {Map<String, String>? consent}) =>
      post('/auth/user/google', {'idToken': idToken, 'consent': ?consent});

  /// This phone's push token, so ride updates reach a closed app, and
  /// [language]: the app's language ('en' | 'hi' | 'gu' | 'mr' | 'pa' | 'bn'
  /// | 'raj'), so the server sends pushes in it. An older server ignores the
  /// extra field.
  static Future<Map<String, dynamic>> saveFcmToken(String token, String platform, {String? language}) =>
      post('/auth/user/fcm-token', {
        'token': token,
        'platform': platform,
        if (language != null && language.isNotEmpty) 'language': language,
      }, auth: true);

  static Future<Map<String, dynamic>> register({
    required String name,
    required String city,
    required String email,
    // Sign-up asks for no ID any more; the profile still sends its own field.
    String? idNumber,
    String profilePicUrl = '',
    String? referralCode,
  }) =>
      post('/auth/user/register', {
        'name': name,
        'city': city,
        'email': email,
        'idNumber': ?idNumber,
        'profilePicUrl': profilePicUrl,
        // A friend's code, at sign-up only. The server ignores a code it does
        // not know; it never fails the sign-up over one.
        if (referralCode != null && referralCode.trim().isNotEmpty)
          'referralCode': referralCode.trim().toUpperCase(),
      }, auth: true);

  static Future<Map<String, dynamic>> getProfile() => get('/auth/user/profile');

  // Sliding session: a token at least a day old is swapped for a fresh 7-day
  // one. 200 {token, expiresIn, refreshAfter}; 409 {code: 'TOO_EARLY',
  // refreshAfter}; 401 / 403 {code} when the account is no longer accepted.
  static Future<Map<String, dynamic>> refreshSession() => post('/auth/refresh', {}, auth: true);

  // ── Referral (own code + live stats) ──────────────────────
  // {enabled, code, rewardAmount, referredCount, referralEarnings}. Only asked
  // for while the admin has Refer & Earn on (app config referral.enabled).
  static Future<Map<String, dynamic>> getReferral() => get('/auth/user/referral');

  // ── Split fare ─────────────────────────────────────────────
  static Future<Map<String, dynamic>> getSplit(String rideId) => get('/rides/$rideId/split');
  static Future<Map<String, dynamic>> createSplit(String rideId, List<Map<String, String>> contacts) =>
      post('/rides/$rideId/split', {'contacts': contacts}, auth: true);
  static Future<Map<String, dynamic>> getSplitRequests() => get('/rides/split-requests');
  static Future<Map<String, dynamic>> paySplitShare(String rideId) =>
      post('/rides/$rideId/split/pay', {}, auth: true);

  // What cancelling this ride right now would cost — the same rule the
  // server applies when the cancel actually goes through, checked upfront.
  // {fee, appliesNow, configured, chargedFrom: 'prepaid' | 'wallet' | 'none'}:
  // `fee` is what will actually be taken (0 when nothing is), `configured`
  // the admin's fee.
  static Future<Map<String, dynamic>> getCancelFee(String rideId) =>
      get('/rides/$rideId/cancel-fee');

  // Changes how a live ride (pending / accepted / arrived / ongoing) will be
  // paid: mode 'cash' | 'wallet' | 'online'. 200 {success, paymentMode};
  // 409 {code: 'PREPAID'} (paid at booking), {code: 'INSUFFICIENT_WALLET',
  // walletBalance, amountDue}, {code: 'PAYMENT_LOCKED'} (completed / payment
  // already requested); 400 for a mode it does not take.
  static Future<Map<String, dynamic>> changeRidePaymentMode(String rideId, String mode) =>
      post('/rides/$rideId/payment-mode', {'paymentMode': mode}, auth: true);

  // ── Rental packages (for pickup zone) ─────────────────────
  static Future<Map<String, dynamic>> getRentalPackages({
    required double pickupLat, required double pickupLng,
  }) => get('/rental/packages?pickupLat=$pickupLat&pickupLng=$pickupLng');

  // Rental actions the rider may take: addStop, and answering a driver's
  // extension request. addStop body: { action: 'addStop', address, lat, lng }.
  static Future<Map<String, dynamic>> rentalAction(String rideId, Map<String, dynamic> body) =>
      post('/rides/$rideId/rental', body, auth: true);

  // The driver asked to extend a rental or a hire (ride.pendingExtension) and
  // the rider answers; only the driver starts, ends or extends a trip. 409
  // NO_PENDING_EXTENSION when the request expired or was already answered.
  //
  // A confirm names the request the rider is looking at - its requestedAt and
  // amount, exactly as the ride's pendingExtension carried them - so a request
  // the driver swapped just before the tap is never the one applied: 409
  // EXTENSION_CHANGED {pendingExtension} (the current one, to confirm afresh),
  // 400 EXTENSION_DETAILS_REQUIRED when they are missing.
  static Future<Map<String, dynamic>> answerExtension(String rideId, String service,
          {required bool confirm, Map<String, dynamic>? extension}) =>
      post('/rides/$rideId/${service == 'hire_driver' ? 'hire' : 'rental'}', {
        'action': confirm ? 'confirm_extend' : 'decline_extend',
        if (confirm && extension != null) ...{
          'requestedAt': extension['requestedAt'],
          'amount': extension['amount'],
        },
      }, auth: true);

  // ── Ride engine ───────────────────────────────────────────
  // The quote is signed over its inputs, so each service must send here the
  // same inputs it books with: hire → totalHours + tripType; outstation →
  // tripType + stops (= multiStops); delivery → weightKg + stops; taxi → stops.
  static Future<Map<String, dynamic>> estimateFare({
    required double pickupLat, required double pickupLng,
    double? dropLat, double? dropLng, String service = 'taxi', double weightKg = 0,
    num totalHours = 0, String tripType = 'one_way', List<Map<String, dynamic>>? stops,
  }) => fareEstimate({
        'pickupLat': pickupLat, 'pickupLng': pickupLng,
        'dropLat': dropLat, 'dropLng': dropLng, 'service': service, 'weightKg': weightKg,
        'totalHours': totalHours, 'tripType': tripType,
        if (stops != null && stops.isNotEmpty) 'stops': stops,
      });

  /// POST /fare/estimate with [body], and the rider's token when signed in
  /// (the server's rate limit is then the rider's own, not the IP's).
  ///
  /// A parcel weight the server refuses (400) is never sent: not a number or
  /// below 0 (INVALID_WEIGHT), or above [kMaxParcelKg] (WEIGHT_TOO_HIGH). The
  /// answer is the server's own shape, in the app's words. Missing or 0 is
  /// "no weight given", which the server accepts.
  static Future<Map<String, dynamic>> fareEstimate(Map<String, dynamic> body) async {
    if (body['service'] == 'delivery') {
      final refused = parcelWeightProblem(body['weightKg']);
      if (refused != null) return refused;
    }
    return post('/fare/estimate', body, auth: true);
  }

  /// The server's answer to parcel weight [kg] when it refuses it, or null —
  /// on the server's own rule (a number, or a number in a string; none or
  /// '' is no weight): {error, code: INVALID_WEIGHT | WEIGHT_TOO_HIGH, maxKg,
  /// httpStatus: 400}.
  static Map<String, dynamic>? parcelWeightProblem(Object? kg) {
    if (kg == null || kg == '') return null;
    final n = kg is num ? kg : (kg is String && kg.trim().isNotEmpty ? num.tryParse(kg.trim()) : null);
    final String code;
    if (n == null || !n.isFinite || n < 0) {
      code = 'INVALID_WEIGHT';
    } else if (n > kMaxParcelKg) {
      code = 'WEIGHT_TOO_HIGH';
    } else {
      return null;
    }
    final res = <String, dynamic>{'code': code, 'maxKg': kMaxParcelKg, 'httpStatus': 400};
    res['error'] = serverErrorText(res);
    return res;
  }

  /// Ends this session on the server too (POST /auth/logout with the token),
  /// before the phone forgets the token. Best effort: never throws, never
  /// waits long, and a refusal (401, an older server that only signs admins
  /// out) changes nothing — it must not trigger the "session expired"
  /// sign-out, so the answer is not run through [_decode].
  static Future<bool> logout({Duration timeout = const Duration(seconds: 6)}) async {
    try {
      final token = await getToken();
      if (token == null || token.isEmpty) return false;
      final res = await http.post(
        Uri.parse('$baseUrl/auth/logout'),
        headers: await _headers(token: token),
        body: '{}',
      ).timeout(timeout);
      return res.statusCode < 400;
    } catch (_) {
      return false;
    }
  }

  /// Books a ride. [data] carries a `clientRequestId` — one per booking
  /// attempt, reused when a timed-out request is retried — so a retry gets the
  /// ride the first request made (`duplicate: true`) instead of a second one.
  static Future<Map<String, dynamic>> bookRide(Map<String, dynamic> data) =>
      post('/rides/book', data, auth: true);

  /// One ride. [lite] leaves out the chat (`messages`): the live ride screen
  /// polls every 3 s and never shows it - the chat screen reads its own
  /// endpoint (/rides/{id}/messages).
  static Future<Map<String, dynamic>> getRide(String id, {bool lite = false}) =>
      get('/rides/$id${lite ? '?lite=1' : ''}');

  /// The rider's one current ride, small: {ride: {...} | null, blocksBooking}.
  /// The newest pending / accepted / arrived / ongoing ride, or one still
  /// awaiting payment. Home polls this instead of the whole history.
  static Future<Map<String, dynamic>> getActiveRide() => get('/rides/active');

  /// The public live-tracking link's token, for sharing this ride:
  /// {shareToken, path: '/track/{token}'}. The tracker answers only to it.
  static Future<Map<String, dynamic>> getShareToken(String rideId) => get('/rides/$rideId/share-token');

  /// RideCheck: the rider's answer to "Is everything OK?" (the ride's
  /// `rideCheck` {id, kind, at} on GET /rides/{id}). [answer] 'ok' | 'help'.
  /// -> {success, check: {id, kind, answer}}; 404 CHECK_NOT_FOUND.
  static Future<Map<String, dynamic>> answerRideCheck(String rideId, String checkId, String answer) =>
      post('/rides/$rideId/ride-check', {'checkId': checkId, 'answer': answer}, auth: true);

  /// "Share my rides automatically": {mode: 'off'|'always'|'night', smsReady,
  /// contacts}. smsReady: Gora texts the contacts itself.
  static Future<Map<String, dynamic>> getAutoShare() => get('/user/auto-share');
  static Future<Map<String, dynamic>> setAutoShare(String mode) =>
      post('/user/auto-share', {'mode': mode}, auth: true);

  /// Tells Gora something is wrong with the driver of a live ride.
  /// kind: 'driver_unreachable' | 'driver_not_arrived' | 'other'.
  /// -> {success, needsReview, cancelled?, cancellationFee?, status}. A
  /// driver_unreachable report on an accepted / arrived ride cancels it with
  /// no fee when the driver is late or their location has gone stale; a
  /// driver who is moving or already at the pickup is not cancelled:
  /// {success, needsReview, cancelled: false, code: 'DRIVER_ON_THE_WAY' |
  /// 'DRIVER_AT_PICKUP', message, etaMin?}. (An older server cancelled every
  /// such report.) 429 RATE_LIMITED, 409 NOT_ACTIVE.
  static Future<Map<String, dynamic>> reportRideIssue(String rideId, String kind, {String note = ''}) =>
      post('/rides/$rideId/report-issue', {'kind': kind, if (note.trim().isNotEmpty) 'note': note.trim()}, auth: true);

  /// Reports the driver's messages in this ride's chat:
  /// {kind: 'chat_report', note (at most 500), messageId?} → 200 {success,
  /// reported}. It never cancels the ride; the ride goes to Gora's review
  /// list. 429 {code: 'REPORT_LIMIT'} after 5 reports on one ride.
  static Future<Map<String, dynamic>> reportChat(String rideId, {required String note, String? messageId}) {
    final n = note.trim();
    return post('/rides/$rideId/report-issue', {
      'kind': 'chat_report',
      if (n.isNotEmpty) 'note': n.length > 500 ? n.substring(0, 500) : n,
      if (messageId != null && messageId.isNotEmpty) 'messageId': messageId,
    }, auth: true);
  }

  /// What the server WILL take off for [code] on this trip - nothing redeemed.
  /// -> {valid, discount, reason?, code, fare, tip, payable}. For an outstation
  /// trip paid upfront, `payable` is exactly what the booking requires.
  static Future<Map<String, dynamic>> previewPromo({
    required String code, required String service, required num fare, num tip = 0,
    double? pickupLat, double? pickupLng,
  }) => post('/promos/preview', {
        'code': code, 'service': service, 'fare': fare, 'tip': tip,
        'pickupLat': ?pickupLat, 'pickupLng': ?pickupLng,
      }, auth: true);

  // Returns { polyline, distanceKm, durationMin } — used to draw route + show road ETA
  static Future<Map<String, dynamic>> getDirections({
    required double originLat, required double originLng,
    required double destLat, required double destLng,
  }) => get('/directions?originLat=$originLat&originLng=$originLng&destLat=$destLat&destLng=$destLng');

  // Polled by rider during accepted/arrived/ongoing ride to track driver
  // position. `driver` is null outside those statuses.
  static Future<Map<String, dynamic>> getDriverLocation(String rideId) =>
      get('/rides/$rideId/driver-location');

  // ── SOS alert (raised when the rider taps SOS) ────────────
  static Future<Map<String, dynamic>> sendSosAlert(Map<String, dynamic> body) =>
      post('/support/sos-alert', body, auth: true);

  // ── Rider's emergency contacts (kept on the server) ───────
  // GET → {contacts: [{id, name, phone, relation}], max}
  static Future<Map<String, dynamic>> getSosContacts() => get('/user/sos-contacts');
  // → 201 {contact} | 200 {contact, duplicate: true} | 400 {code: INVALID_PHONE | LIMIT_REACHED}
  static Future<Map<String, dynamic>> addSosContact(String name, String phone, {String relation = ''}) =>
      post('/user/sos-contacts', {'name': name, 'phone': phone, if (relation.isNotEmpty) 'relation': relation}, auth: true);
  static Future<Map<String, dynamic>> deleteSosContact(String id) =>
      delete('/user/sos-contacts/${Uri.encodeComponent(id)}');

  // ── FAQs the admin wrote (public) ─────────────────────────
  static Future<List<Map<String, String>>> getFaqs() async {
    try {
      final res = await get('/faqs?for=rider');
      final list = res['faqs'];
      if (list is! List) return const [];
      return list
          .whereType<Map>()
          .map((f) => {'q': (f['q'] ?? '').toString(), 'a': (f['a'] ?? '').toString()})
          .where((f) => f['q']!.trim().isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  // ── Home ads from the admin "Banners" page ────────────────
  // GET /banners/active → {banners:[{title, imageUrl, color, linkUrl}]} (active,
  // home screen, in the admin's order). Empty list on any error — an older
  // server without the route answers 404.
  static Future<List<Map<String, dynamic>>> getHomeBanners() async {
    try {
      final res = await get('/banners/active');
      final list = res['banners'];
      if (list is! List) return const [];
      return list.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    } catch (_) {
      return const [];
    }
  }

  // ── App-open popup (admin "Banners", placement "App-open popup") ──
  // GET /banners/popup?app=user → {popup: {id, title, imageUrl, linkUrl,
  // buttonText, showEvery} | null}. Null on any error answer (an older server
  // without the route answers 404; a 429 / 500 is not trusted even with a
  // popup in it) or when there is no popup; see widgets/app_open_popup.dart.
  static Future<Map<String, dynamic>?> getAppOpenPopup() async {
    try {
      final res = await get('/banners/popup?app=user');
      if (res['httpStatus'] != null || res['error'] != null) return null;
      final p = res['popup'];
      return p is Map ? p.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }

  // ── Popular places near the rider (home) ──────────────────
  // GET /places/popular?lat&lng → {places:[{id, name, category, type, address,
  // lat, lng, rating, ratings, photoUrl, distanceKm}]}. Empty list on any error.
  static Future<List<Map<String, dynamic>>> getPopularPlaces(double lat, double lng) async {
    try {
      final res = await get('/places/popular?lat=${lat.toStringAsFixed(5)}&lng=${lng.toStringAsFixed(5)}');
      final list = res['places'];
      if (list is! List) return const [];
      return list.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
    } catch (_) {
      return const [];
    }
  }

  // ── Support tickets (rider) ───────────────────────────────
  // GET → {tickets:[{id, subject, category, status, rideId, createdAt, updatedAt, messages}]}
  static Future<Map<String, dynamic>> getSupportTickets() => get('/user/support/tickets');
  // POST → 201 {success, ticket}; 429 RATE_LIMITED; 400 when subject/message empty.
  // [attachments]: up to 3 screenshot urls from [uploadSupportScreenshot]; a
  // ticket and its detail carry them back as `attachments: [url]`.
  static Future<Map<String, dynamic>> createSupportTicket(
          {required String subject, required String message, String category = 'general', String? rideId,
          List<String> attachments = const []}) =>
      post('/user/support/tickets', {
        'subject': subject,
        'message': message,
        'category': category,
        if (rideId != null && rideId.isNotEmpty) 'rideId': rideId,
        if (attachments.isNotEmpty) 'attachments': attachments.take(3).toList(),
      }, auth: true);

  /// Uploads a support-ticket screenshot as a PRIVATE file (only the rider
  /// and Gora's admins can open it, with a Bearer token):
  /// `{url: '/api/files/<name>'}` on success; else {error, httpStatus} with the
  /// server's own words (413 too large, 429 too many uploads, ...), or
  /// {offline: true} when the request never got an answer.
  static Future<Map<String, dynamic>> uploadSupportScreenshot(List<int> bytes, {String filename = 'screenshot.jpg'}) async {
    final client = http.Client();
    try {
      final request = http.MultipartRequest('POST', Uri.parse('$baseUrl/upload'));
      final token = await getToken();
      request.headers.addAll(await _headers(token: token, json: false));
      request.fields['private'] = '1';
      request.fields['purpose'] = 'support';
      request.files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
      final streamed = await client.send(request).timeout(uploadTimeout);
      final res = await http.Response.fromStream(streamed).timeout(uploadTimeout);
      final out = _decode(res, sentToken: token != null);
      final url = out['url'];
      if (res.statusCode < 400 && url is String && url.isNotEmpty) return {'url': url};
      return {'error': out['error'], 'httpStatus': res.statusCode};
    } catch (_) {
      return {'offline': true};
    } finally {
      client.close();
    }
  }
  /// "Lost an item?" on a completed ride: {canReport, code?, reason?,
  /// windowEndsAt, maxDescription, lostItem: null | {ticketId, status:
  /// reported|found|not_found, open, description, note, photo, ...}}.
  static Future<Map<String, dynamic>> getLostItem(String rideId) =>
      get('/rides/${Uri.encodeComponent(rideId)}/lost-item');

  /// Reports a lost item (description ≤ 300, optional photo uploaded with
  /// [uploadSupportScreenshot]) → {success, created, lostItem}. created=false:
  /// a report for this ride is already open (that one is returned).
  static Future<Map<String, dynamic>> reportLostItem(String rideId, String description, {String? photo}) =>
      post('/rides/${Uri.encodeComponent(rideId)}/lost-item', {
        'description': description,
        if (photo != null && photo.isNotEmpty) 'photo': photo,
      }, auth: true);

  static Future<Map<String, dynamic>> getSupportTicket(String id) =>
      get('/user/support/tickets/${Uri.encodeComponent(id)}');
  static Future<Map<String, dynamic>> replySupportTicket(String id, String message) =>
      post('/user/support/tickets/${Uri.encodeComponent(id)}', {'message': message}, auth: true);

  // ── In-ride chat (rider ↔ driver) ─────────────────────────
  static Future<Map<String, dynamic>> getRideMessages(String rideId) =>
      get('/rides/$rideId/messages');
  // The sender is whoever the token says. 409 CHAT_CLOSED outside a live ride.
  static Future<Map<String, dynamic>> sendRideMessage(String rideId, String text) =>
      post('/rides/$rideId/messages', {'text': text}, auth: true);

  /// Sends a recorded voice message (.m4a, at most 60 s) to the ride's chat:
  /// {success, messages} like a text message; else {error, code, httpStatus}
  /// (409 CHAT_CLOSED, 429 RATE_LIMITED, 400 VOICE_TOO_SHORT / _TOO_LONG,
  /// 413 VOICE_TOO_LARGE), or {offline: true} when there was no answer.
  static Future<Map<String, dynamic>> sendRideVoice(String rideId, List<int> bytes, int durationMs) async {
    final client = http.Client();
    try {
      final request = http.MultipartRequest('POST', Uri.parse('$baseUrl/rides/$rideId/messages/voice'));
      final token = await getToken();
      request.headers.addAll(await _headers(token: token, json: false));
      request.fields['durationMs'] = '$durationMs';
      request.files.add(http.MultipartFile.fromBytes('file', bytes, filename: 'voice.m4a'));
      final streamed = await client.send(request).timeout(uploadTimeout);
      final res = await http.Response.fromStream(streamed).timeout(uploadTimeout);
      return _decode(res, sentToken: token != null);
    } catch (_) {
      return {'offline': true, 'error': 'No connection'};
    } finally {
      client.close();
    }
  }

  // ── Live location in the ride chat (the rider's, for the pickup only) ──
  // POST {lat, lng, accuracy} → {success, messages, share: {id, liveUntil}};
  // PATCH {id, lat, lng, accuracy} → {success, live, locAt, liveUntil};
  // DELETE → {success, messages}. Refusals: 409 LOCATION_CLOSED (the ride has
  // started), LOCATION_ENDED (stopped, replaced or 30 min up), CHAT_CLOSED,
  // 429 RATE_LIMITED, 400 BAD_LOCATION. No answer: {offline: true}.
  static Map<String, dynamic> _loc(double lat, double lng, double? accuracy) =>
      {'lat': lat, 'lng': lng, if (accuracy != null && accuracy.isFinite) 'accuracy': accuracy};

  static Future<Map<String, dynamic>> _orOffline(Future<Map<String, dynamic>> Function() call) async {
    try {
      return await call();
    } catch (_) {
      return {'offline': true, 'error': 'No connection'};
    }
  }

  static Future<Map<String, dynamic>> shareRideLocation(String rideId, double lat, double lng, {double? accuracy}) =>
      _orOffline(() => post('/rides/$rideId/messages/location', _loc(lat, lng, accuracy), auth: true));
  static Future<Map<String, dynamic>> updateRideLocation(String rideId, String id, double lat, double lng, {double? accuracy}) =>
      _orOffline(() => patch('/rides/$rideId/messages/location', {'id': id, ..._loc(lat, lng, accuracy)}));
  static Future<Map<String, dynamic>> stopRideLocation(String rideId) =>
      _orOffline(() => delete('/rides/$rideId/messages/location'));

  /// The bytes of a chat voice message — a private file the server gives
  /// only to this ride's rider and driver — or null. Only our own
  /// /api/files/ paths are fetched, so the token never goes anywhere else.
  static Future<List<int>?> rideVoiceBytes(String audio) async {
    if (!RegExp(r'^/api/files/[A-Za-z0-9._-]+$').hasMatch(audio)) return null;
    final client = http.Client();
    try {
      final token = await getToken();
      final res = await client.get(Uri.parse('${AppConfig.serverBaseUrl}$audio'),
          headers: await _headers(token: token, json: false)).timeout(requestTimeout);
      return res.statusCode == 200 && res.bodyBytes.isNotEmpty ? res.bodyBytes : null;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  // Report a toll the driver entered on an outstation trip; opens a support ticket.
  // reason: 'no_toll' | 'wrong_amount' | 'other'
  static Future<Map<String, dynamic>> reportToll(String rideId, String tollId, String reason, String note) =>
      post('/rides/$rideId/toll', {'action': 'report', 'tollId': tollId, 'reason': reason, if (note.isNotEmpty) 'note': note}, auth: true);

  static Future<Map<String, dynamic>> cancelRide(String id, String reason) =>
      post('/rides/$id/cancel', {'cancelledBy': 'rider', 'reason': reason}, auth: true);

  // Who rates is taken from the token. Completed rides only, and once:
  // 409 ALREADY_RATED / NOT_COMPLETED. [tags]: the quick suggestions picked
  // with the stars, in English (at most 8), see utils/driver_rating.dart.
  static Future<Map<String, dynamic>> rateRide(String id, int rating, String review, {List<String> tags = const []}) =>
      post('/rides/$id/rate', {
        'rating': rating,
        'review': review,
        if (tags.isNotEmpty) 'tags': tags.take(8).toList(),
      }, auth: true);

  /// The rider's ride history, newest first, a page at a time:
  /// {rides, page, limit, hasMore}. (It used to send everything, chat and all.)
  static Future<Map<String, dynamic>> getMyRides({int limit = 20, int page = 1}) =>
      get('/rides/user?limit=$limit&page=$page');
  // Parcels addressed TO me (I'm the receiver) — matched by phone. Needs the
  // rider's token (sent by get) and returns only the fields a receiver needs.
  static Future<Map<String, dynamic>> getIncomingParcels() => get('/rides/delivery/incoming');

  // ── Upload profile picture ────────────────────────────────
  static Future<String?> uploadProfilePic(XFile xfile) async {
    try {
      final Uint8List bytes = await xfile.readAsBytes();
      final uri = Uri.parse('$baseUrl/upload');
      final request = http.MultipartRequest('POST', uri);
      // /api/upload now requires a signed-in caller.
      final token = await getToken();
      request.headers.addAll(await _headers(token: token, json: false));
      request.files.add(http.MultipartFile.fromBytes(
        'file', bytes,
        filename: xfile.name.isNotEmpty ? xfile.name : 'profile.jpg',
      ));
      final url = await _sendUpload(request);
      return url == null ? null : AppConfig.imageUrl(url);
    } catch (_) {
      return null;
    }
  }

  // Upload an image, returns the RELATIVE url (/uploads/..) for storing on a ride
  static Future<String?> uploadImage(XFile xfile) async {
    try {
      final Uint8List bytes = await xfile.readAsBytes();
      final request = http.MultipartRequest('POST', Uri.parse('$baseUrl/upload'));
      final token = await getToken();
      request.headers.addAll(await _headers(token: token, json: false));
      request.files.add(http.MultipartFile.fromBytes('file', bytes, filename: xfile.name.isNotEmpty ? xfile.name : 'parcel.jpg'));
      return await _sendUpload(request);
    } catch (_) { return null; }
  }

  /// Sends an upload with a timeout and returns the stored file's url, or null.
  /// Goes through the zone's http client (http.runWithClient), like every call.
  static Future<String?> _sendUpload(http.MultipartRequest request) async {
    final client = http.Client();
    try {
      final streamed = await client.send(request).timeout(uploadTimeout);
      final res = await http.Response.fromStream(streamed).timeout(uploadTimeout);
      final data = jsonDecode(res.body);
      final url = data is Map ? data['url'] : null;
      return url is String && url.isNotEmpty ? url : null;
    } finally {
      client.close();
    }
  }
}

/// One autocomplete answer: the predictions, and why there are none when the
/// list is empty for a reason other than "no such place".
class PlacesResult {
  final List<Map<String, dynamic>> predictions;
  final bool rateLimited;
  final bool failed;
  const PlacesResult(this.predictions, {this.rateLimited = false, this.failed = false});

  /// What a search screen should say for an empty list, or null when the
  /// empty list just means "nothing matched".
  String? get problem => rateLimited
      ? 'Too many searches, try again in a moment'
      : failed
          ? "Couldn't search right now. Check your connection."
          : null;
}

/// One Google Places autocomplete session: a random token reused for every
/// keystroke of one search and for the place-details call that ends it, then
/// renewed. Google bills such a session as one lookup.
class PlacesSession {
  static final Random _rng = Random.secure();
  String _token = _newToken();
  String get token => _token;

  /// Call after the rider picks a place (the details call used [token]).
  void renew() => _token = _newToken();

  static String _newToken() {
    const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    return List.generate(32, (_) => chars[_rng.nextInt(chars.length)]).join();
  }
}
