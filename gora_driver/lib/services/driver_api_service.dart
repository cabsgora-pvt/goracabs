import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart' show IOClient;
import 'package:image_picker/image_picker.dart';
import '../config/app_config.dart';
import 'token_store.dart';
import 'app_links.dart' show platformName;
import '../l10n/l10n.dart';
import 'location_guard.dart' show MockLocation;
import 'net_status.dart';

const sessionExpiredText = 'Your session has expired. Please log in again.';

/// Whether a reply ends the session, and the line to show the driver.
///
/// Only the server saying the SESSION or the ACCOUNT is gone signs the driver
/// out: any 401, and a 403 whose code is ACCOUNT_BLOCKED / ACCOUNT_DELETED.
/// Every other 403 is about the request — NOT_PARTICIPANT, OUT_OF_RANGE,
/// driverMustEnd, notApproved, accountHold, ZONE_AUTO_ADMIN_ONLY … — and the
/// screen that asked shows it; signing out on those would throw an online
/// driver out of the app over one refused action.
String? sessionEndReason(int status, Map<String, dynamic>? body) {
  final code = (body?['code'] ?? '').toString();
  if (status == 401) {
    if (code == 'ACCOUNT_DELETED' || body?['accountDeleted'] == true) return accountDeletedText;
    // One phone per account: signing in on another phone (or "Log out from
    // all devices") ends this session.
    if (code == 'SESSION_REVOKED') return sessionRevokedText;
    return sessionExpiredText;
  }
  if (status == 403) {
    if (code == 'ACCOUNT_BLOCKED') return accountBlockedText;
    if (code == 'ACCOUNT_DELETED') return accountDeletedText;
  }
  return null;
}

const sessionRevokedText = 'You signed in on another phone. Please sign in again.';
const accountBlockedText = 'Your account is blocked. Please contact support.';
const accountDeletedText = 'This account has been deleted.';

class DriverApiService {
  static String get baseUrl => AppConfig.apiBaseUrl;

  /// The session token (secure storage; see TokenStore).
  static Future<String?> getToken() => TokenStore.read();

  /// A new session (login) — or the same session's refreshed token.
  static Future<void> saveToken(String token) async {
    await TokenStore.write(token);
    // A new session: the next expired-session reply may sign out again.
    _unauthorizedFired = false;
  }

  /// Called once when a request made WITH the current session token is
  /// answered 401 — the session expired or was signed out elsewhere. The app
  /// wires this to sign out (stop the online service, clear the session, go to
  /// login); the background ride-alert isolate wires its own.
  ///
  /// Before this every screen treated a 401 as just another error: the home
  /// poller saw "no rides" for ever and the driver sat online receiving nothing.
  static FutureOr<void> Function()? onUnauthorized;
  static bool _unauthorizedFired = false;

  /// Why the session ended, for the login screen: set just before
  /// [onUnauthorized] is called.
  static String signOutReason = sessionExpiredText;

  /// Re-arms the one-shot 401 handler (a new login, or a test).
  static void resetUnauthorized() => _unauthorizedFired = false;

  static Future<void> _checkUnauthorized(int status, String? sentToken, [Map<String, dynamic>? body]) async {
    final reason = sessionEndReason(status, body);
    if (reason == null || sentToken == null || _unauthorizedFired) return;
    // Only the token that is still the session counts: a late reply to a
    // request made before a re-login must not sign the new session out.
    if (await getToken() != sentToken) return;
    if (_unauthorizedFired) return;
    _unauthorizedFired = true;
    signOutReason = reason;
    final cb = onUnauthorized;
    if (cb != null) {
      try { await cb(); } catch (_) {}
    }
  }

  static Future<void> clearToken() => TokenStore.clear();

  /// Decodes an API response without ever throwing.
  ///
  /// Every call site used to do a bare `jsonDecode(res.body) as Map`, which
  /// throws whenever the body is not a JSON object — and in the real world that
  /// is common: an nginx 502 returns HTML, a 204 returns nothing, and hotel or
  /// airport wifi captive portals return a login page for every request. The
  /// FormatException then propagated out of whatever screen made the call.
  ///
  /// Callers already check `res['error']`, so failures are reported that way
  /// instead of thrown.
  ///
  /// A non-2xx reply also carries its HTTP code as `_status`, so callers can
  /// tell a refusal (409 RIDE_TAKEN, 423 OTP_LOCKED …) from a network failure.
  static Map<String, dynamic> _decode(http.Response res, {String? sentToken}) {
    final ok = res.statusCode >= 200 && res.statusCode < 300;
    Map<String, dynamic> out;
    final body = res.body;
    if (body.trim().isEmpty) {
      out = {'error': 'No response from server (HTTP {code})'.trf({'code': res.statusCode})};
    } else {
      try {
        final v = jsonDecode(body);
        out = v is Map<String, dynamic> ? v : {'error': 'Unexpected response from server'.tr};
      } catch (_) {
        out = {
          'error': res.statusCode >= 500
              ? 'Server error ({code}). Please try again.'.trf({'code': res.statusCode})
              : 'Could not read the server response. Check your connection.'.tr,
        };
      }
    }
    if (!ok) out['_status'] = res.statusCode;
    // C7: a position refused as fake raises the "turn off fake GPS" banner,
    // whichever call it came on (a ping, arrive, start, complete).
    MockLocation.onReply(out);
    noteServerDate(res.headers['date']);
    unawaited(_checkUnauthorized(res.statusCode, sentToken, out));
    return out;
  }

  /// How far the server's clock is ahead of this phone's (negative: behind).
  ///
  /// Offer countdowns run to the server's `offerExpiresAt`. A phone whose
  /// clock is a minute slow showed a full ring on an offer the server had
  /// already taken back (and a fast one timed requests out early), so every
  /// reply's HTTP `Date` header is used to measure the difference.
  static Duration serverClockOffset = Duration.zero;

  /// Differences this small are the header's one-second resolution and the
  /// network trip, not a wrong clock: they are ignored.
  static const clockSkewIgnored = Duration(seconds: 2);

  /// The server's time now, as best this phone knows it.
  static DateTime serverNow() => DateTime.now().add(serverClockOffset);

  /// Records the clock difference from a reply's `Date` header (RFC 1123,
  /// whole seconds). A missing or unreadable header changes nothing.
  static void noteServerDate(String? date, {DateTime? receivedAt}) {
    if (date == null || date.isEmpty) return;
    DateTime server;
    try {
      server = HttpDate.parse(date);
    } catch (_) {
      return;
    }
    // The header is truncated to the second: the reply was sent somewhere in
    // that second, on average half way through.
    final diff = server.add(const Duration(milliseconds: 500)).difference(receivedAt ?? DateTime.now());
    serverClockOffset = diff.abs() <= clockSkewIgnored ? Duration.zero : diff;
  }

  @visibleForTesting
  static void resetServerClock() => serverClockOffset = Duration.zero;

  /// The one connection pool every API call shares, so a request reuses the
  /// open (keep-alive) connection instead of a fresh DNS + TCP + TLS
  /// handshake each time — on a weak 4G link that handshake was most of the
  /// time an "Accept" took. Each isolate (the app, the background ride
  /// alert) has its own.
  static http.Client? _shared;

  /// Builds the shared client (a test seam).
  @visibleForTesting
  static http.Client Function() sharedClientFactory = () => IOClient();

  /// Runs [call] on the shared client. Inside `http.runWithClient` (tests,
  /// or any caller that supplies its own client) that client is used instead,
  /// once, and closed after.
  static Future<T> _withClient<T>(Future<T> Function(http.Client c) call) async {
    final probe = http.Client();
    if (probe is IOClient) {
      // No client supplied: the default one, which would open its own
      // connections. Use the shared pool instead.
      probe.close();
      return _noted(() => call(_shared ??= sharedClientFactory()));
    }
    try {
      return await _noted(() => call(probe));
    } finally {
      probe.close();
    }
  }

  /// Runs one request and tells [NetStatus] whether any reply came back: a
  /// throw here is no connection, a timeout or a reset — never a refusal,
  /// which comes back as a reply.
  static Future<T> _noted<T>(Future<T> Function() call) async {
    try {
      final r = await call();
      NetStatus.reached();
      return r;
    } catch (_) {
      NetStatus.failed();
      rethrow;
    }
  }

  /// Drops the shared connection pool (sign-out, or a test).
  static void closeSharedClient() {
    _shared?.close();
    _shared = null;
  }

  static Future<Map<String, String>> _headers({bool auth = true}) async {
    final headers = <String, String>{'Content-Type': 'application/json'};
    if (auth) {
      final token = await getToken();
      if (token != null) headers['Authorization'] = 'Bearer $token';
    }
    return headers;
  }

  static String? _tokenOf(Map<String, String> h) {
    return h['Authorization']?.substring('Bearer '.length);
  }

  /// How long one API call may take. Without it a request on a lossy network
  /// could hang for minutes — the splash once sat on its spinner for 8 minutes
  /// waiting on the profile call. A timeout throws a TimeoutException, which
  /// every caller already handles the same way as a dropped connection.
  static const requestTimeout = Duration(seconds: 20);

  /// [endsSession] false: a 401/403 here is only this call's refusal, never a
  /// sign-out (see [reportChat]).
  static Future<Map<String, dynamic>> post(String path, Map<String, dynamic> body,
      {bool auth = false, bool endsSession = true}) async {
    final headers = await _headers(auth: auth);
    final res = await _withClient((c) => c.post(
      Uri.parse('$baseUrl$path'),
      headers: headers,
      body: jsonEncode(body),
    ).timeout(requestTimeout));
    return _decode(res, sentToken: endsSession ? _tokenOf(headers) : null);
  }

  static Future<Map<String, dynamic>> delete(String path) async {
    final headers = await _headers();
    final res = await _withClient((c) => c.delete(Uri.parse('$baseUrl$path'), headers: headers).timeout(requestTimeout));
    return _decode(res, sentToken: _tokenOf(headers));
  }

  static Future<Map<String, dynamic>> put(String path, Map<String, dynamic> body) async {
    final headers = await _headers();
    final res = await _withClient((c) => c.put(Uri.parse('$baseUrl$path'), headers: headers, body: jsonEncode(body)).timeout(requestTimeout));
    return _decode(res, sentToken: _tokenOf(headers));
  }

  static Future<Map<String, dynamic>> get(String path) async {
    final headers = await _headers();
    final res = await _withClient((c) => c.get(Uri.parse('$baseUrl$path'), headers: headers).timeout(requestTimeout));
    return _decode(res, sentToken: _tokenOf(headers));
  }

  /// How long one upload may take. Uploads had no limit at all, so on a weak
  /// network the proof-of-delivery and payment-QR spinners turned for ever.
  static const uploadTimeout = Duration(seconds: 45);

  /// The longest side a picked photo is uploaded at — pass to
  /// `pickImage(maxWidth:, maxHeight:)`. A 12 MP camera shot is several MB.
  static const maxImageSide = 1600.0;

  /// Why the last [uploadFile] / [uploadBytes] returned null, for the screen
  /// to show. Null after a successful upload.
  static String? lastUploadError;

  /// Uploads a picked photo; the full url, or null with [lastUploadError] set.
  /// Never throws and never hangs.
  ///
  /// [private] stores it outside the public folder (KYC documents, face
  /// photos): the url is then /api/files/<name>, shown only with the session
  /// token (see imageHeadersFor). [purpose] tags it for the admin (kyc, face …).
  static Future<String?> uploadFile(XFile file, {bool private = false, String? purpose}) async {
    Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } catch (_) {
      lastUploadError = 'Could not read the photo. Please try again.'.tr;
      return null;
    }
    return uploadBytes(bytes, file.name.isNotEmpty ? file.name : 'doc.jpg', private: private, purpose: purpose);
  }

  /// The upload endpoint, with ?private=1&purpose=… for a private file.
  static Uri uploadUri({bool private = false, String? purpose}) {
    final q = <String, String>{
      if (private) 'private': '1',
      if (purpose != null && purpose.isNotEmpty) 'purpose': purpose,
    };
    final u = Uri.parse('$baseUrl/upload');
    return q.isEmpty ? u : u.replace(queryParameters: q);
  }

  /// Uploads raw bytes (signature PNG, photos) → the full url, or null with
  /// [lastUploadError] set. Limited by [uploadTimeout]; never throws.
  static Future<String?> uploadBytes(Uint8List bytes, String filename, {bool private = false, String? purpose}) async {
    lastUploadError = null;
    try {
      final request = http.MultipartRequest('POST', uploadUri(private: private, purpose: purpose));
      // /api/upload requires a signed-in caller.
      final token = await getToken();
      if (token != null) request.headers['Authorization'] = 'Bearer $token';
      request.files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
      final res = await http.Response.fromStream(await request.send().timeout(uploadTimeout))
          .timeout(uploadTimeout);
      final data = _decode(res, sentToken: token);
      final url = data['url'];
      if (url is String && url.isNotEmpty) return AppConfig.imageUrl(url);
      lastUploadError = res.statusCode == 429
          ? (data['error'] ?? 'Too many uploads. Please try again in a while.'.tr).toString()
          : (data['error'] ?? 'Upload failed'.tr).toString();
      return null;
    } on TimeoutException {
      lastUploadError = 'Upload timed out — check your connection and try again.'.tr;
      return null;
    } catch (_) {
      lastUploadError = 'Upload failed — check your connection and try again.'.tr;
      return null;
    }
  }

  // Auth
  static Future<Map<String, dynamic>> sendOtp(String phone) =>
      post('/auth/driver/send-otp', {'phone': phone});

  // C6: [consent] = {terms, privacy} — the legal versions the login screen
  // agreed to (AppLinks.consent), sent only when app-config named both.
  // [googleTicket]: from [googleSignIn] when that Google account was not
  // linked yet — this OTP links it to the number's account (the answer says
  // google: 'linked', or 'taken' when another number has it).
  static Future<Map<String, dynamic>> verifyOtp(String phone, String otp, {Map<String, String>? consent, String? googleTicket}) =>
      post('/auth/driver/verify-otp', {
        'phone': phone,
        'otp': otp,
        if (consent != null) 'consent': consent,
        if (googleTicket != null) 'googleTicket': googleTicket,
      });

  /// "Continue with Google": a linked Google account answers like verifyOtp
  /// (token, driver, step); one not linked yet answers {needPhone,
  /// googleTicket, email?, name?} and the driver finishes with the OTP.
  static Future<Map<String, dynamic>> googleSignIn(String idToken, {Map<String, String>? consent}) =>
      post('/auth/driver/google', {'idToken': idToken, if (consent != null) 'consent': consent});

  /// {driver, refreshAfter}. refreshAfter (ISO) is when the token may be
  /// exchanged for a fresh one; [onProfile] passes it to the session.
  static Future<Map<String, dynamic>> getProfile() async {
    final res = await get('/auth/driver/profile');
    final cb = onProfile;
    if (cb != null && res['error'] == null) {
      try { cb(res); } catch (_) {}
    }
    return res;
  }

  /// Called with every successful profile reply (Session: sliding refresh).
  static void Function(Map<String, dynamic> profile)? onProfile;

  /// POST /auth/refresh (Bearer): 200 {token, expiresIn, refreshAfter},
  /// 409 {code:'TOO_EARLY', refreshAfter}, 401/403 {code} as any request.
  static Future<Map<String, dynamic>> refreshToken() => post('/auth/refresh', {}, auth: true);

  /// Force-update settings: {config: {version: {latestVersion, minVersion,
  /// forceUpdate, message, storeUrl}, …}}. Public.
  // C1: the platform picks `versions[platform]` (old servers ignore it).
  static Future<Map<String, dynamic>> getAppConfig() => get('/app-config?app=driver&platform=${platformName()}');

  /// The admin's FAQs for drivers (Support → FAQ): {faqs: [{q, a, category}]},
  /// possibly empty. Public.
  static Future<Map<String, dynamic>> getFaqs() => get('/faqs?for=driver');

  /// The admin's app-open popup for drivers (Admin → Banners, "App-open
  /// popup"): {popup: {id, title, imageUrl, linkUrl, buttonText, showEvery}
  /// | null}. Public.
  static Future<Map<String, dynamic>> getHomePopup() => get('/banners/popup?app=driver');

  // Real notification feed for this driver (broadcasts + anything addressed to
  // them). The notifications screen used to be served by MockNotificationService.
  static Future<Map<String, dynamic>> getNotifications() =>
      get('/auth/driver/notifications');

  // Registration steps
  static Future<Map<String, dynamic>> savePersonal(Map<String, dynamic> data) =>
      post('/auth/driver/register/personal', data, auth: true);

  static Future<Map<String, dynamic>> saveVehicle(Map<String, dynamic> data) =>
      post('/auth/driver/register/vehicle', data, auth: true);

  /// Registration's vehicle step for a driver WITHOUT a vehicle (Hire a
  /// Driver — they drive customers' own cars): {driverOnly: true}. Answered
  /// like the vehicle step (registrationStep 'documents').
  static Future<Map<String, dynamic>> saveDriverOnly() =>
      post('/auth/driver/register/vehicle', {'driverOnly': true}, auth: true);

  /// "Log out from all devices": ends every session of this driver, this one
  /// included. 200 {success: true}.
  static Future<Map<String, dynamic>> logoutAll() => post('/auth/driver/logout-all', {}, auth: true);

  /// With [finish] (registration's last step) the server also checks the
  /// required documents and submits the application: registrationStep
  /// 'submitted', status 'pending'. A missing one is a 400
  /// {error: 'Please upload: …', missing: [...]}.
  static Future<Map<String, dynamic>> saveDocuments(List<Map<String, dynamic>> docs, {bool finish = false}) =>
      post('/auth/driver/register/documents', {'documents': docs, if (finish) 'finish': true}, auth: true);

  /// Submits the application of a driver whose documents were saved by an
  /// older app build that still had a bank step (server registrationStep
  /// 'bank'). The server re-checks the saved documents and replies
  /// {success: true, registrationStep: 'submitted'} or 400 {error}.
  /// The reply carries the HTTP code as 'statusCode', so the caller can tell
  /// "documents incomplete" (4xx) from a server or network problem.
  static Future<Map<String, dynamic>> submitRegistration() async {
    final token = await getToken();
    final res = await http.post(
      Uri.parse('$baseUrl/auth/driver/register/submit'),
      headers: {
        'Content-Type': 'application/json',
        if (token != null) 'Authorization': 'Bearer $token',
      },
      body: jsonEncode(<String, dynamic>{}),
    ).timeout(requestTimeout);
    return {..._decode(res, sentToken: token), 'statusCode': res.statusCode};
  }

  // This phone's FCM push token (PushService): chat, cancellations, document
  // and support news reach the driver with the app closed. Item 23: with the
  // app's language (en, hi, gu, mr, pa, bn, raj), so what the server sends can
  // be in it; an older server ignores it.
  static Future<Map<String, dynamic>> saveFcmToken(String token, {String? language}) =>
      post('/auth/driver/fcm-token', {'token': token, 'language': language ?? L10n.code}, auth: true);

  /// Item 23: the app's language alone, after the captain changed it (same
  /// endpoint as the token). An older server refuses it without a token —
  /// the caller says nothing either way.
  static Future<Map<String, dynamic>> saveLanguage(String language) =>
      post('/auth/driver/fcm-token', {'language': language}, auth: true);

  // Update driver preferences (currently: acceptsOutstation). Uses POST since CORS
  // allow-methods always includes POST. Returns the saved values.
  static Future<Map<String, dynamic>> updatePreferences(Map<String, dynamic> prefs) =>
      post('/auth/driver/preferences', prefs, auth: true);

  // Admin-defined registration documents: { documents: [{key,name,category,description,needsNumber,numberLabel,
  // frontLabel,backLabel,needsBack,needsExpiry,required,vehicleTypes,...}] }. With [vehicleType] the server
  // returns only the documents for that vehicle type.
  // With [driverOnly] (Hire a Driver: no vehicle of their own) only the
  // driver's own documents: GET /document-types?driverOnly=1.
  static Future<Map<String, dynamic>> getDocumentTypes({String? vehicleType, bool driverOnly = false}) {
    if (driverOnly) return get('/document-types?driverOnly=1');
    final t = (vehicleType ?? '').trim();
    return get(t.isEmpty ? '/document-types' : '/document-types?vehicleType=${Uri.encodeQueryComponent(t)}');
  }

  // ── R2: renewing an expired / expiring document ──
  /// The documents to renew: every required document with an expiry that is
  /// over or ≤ 30 days away, plus any with a renewal sent.
  /// {docs: [{type, name, expiry (yyyy-MM-dd | null), state 'expired' |
  /// 'expiring', daysLeft (negative once expired), needsBack, needsNumber,
  /// renewal: null | {status 'pending' | 'rejected', expiryDate, uploadedAt,
  /// reason}}]}. A captain blocked by DOCS_EXPIRED may still call it.
  static Future<Map<String, dynamic>> getDocumentRenewals() => get('/auth/driver/documents/renewals');

  /// Sends a renewed copy of document [type] for Gora to check: [frontUrl] /
  /// [backUrl] from [uploadFile] (private, purpose kyc), [expiryDate]
  /// yyyy-MM-dd. → {success, renewal: {status: 'pending', expiryDate,
  /// uploadedAt}}. Refusals carry a code: 409 RENEWAL_NOT_ALLOWED, 400
  /// BAD_EXPIRY / BACK_REQUIRED; 403 when a photo is not this captain's own
  /// upload (renewalErrorText words them).
  static Future<Map<String, dynamic>> submitDocumentRenewal({
    required String type,
    required String frontUrl,
    String? backUrl,
    String? number,
    required String expiryDate,
  }) =>
      post('/auth/driver/documents/renewals', {
        'type': type,
        'frontUrl': frontUrl,
        if (backUrl != null && backUrl.isNotEmpty) 'backUrl': backUrl,
        if (number != null && number.trim().isNotEmpty) 'number': number.trim(),
        'expiryDate': expiryDate,
      }, auth: true);

  // Admin-defined ride preferences (pet friendly …): { preferences: [{key,name,description,icon,services}] }
  static Future<Map<String, dynamic>> getRidePreferences() => get('/ride-preferences');

  // ── My zone ──
  // { zoneId, zoneName, zoneAuto, zones, pendingRequest, history }
  static Future<Map<String, dynamic>> getMyZone() => get('/auth/driver/zone');

  static Future<Map<String, dynamic>> setZoneAuto(bool on) => put('/auth/driver/zone', {'zoneAuto': on});

  /// Changes the driver's city at once (servers that send `selfSwitch: true`
  /// with the zone). An active Captain Pass ends — no refund. [via] 'popup'
  /// when the driver said Yes to "You are now in X Zone".
  /// { success, zoneId, zoneName, passEnded: {planName, daysLeft}|null, wentOffline }
  static Future<Map<String, dynamic>> switchZone(String toZoneId, {String via = 'manual'}) =>
      post('/auth/driver/zone/switch', {'toZoneId': toZoneId, 'via': via}, auth: true);

  /// "No" to "You are now in X Zone. Switch?" — not asked again for that zone
  /// until the driver leaves it.
  static Future<Map<String, dynamic>> declineZoneAsk(String zoneId) =>
      post('/auth/driver/zone/ask', {'zoneId': zoneId, 'answer': 'no'}, auth: true);

  // ── Account requests (delete account / zone change) — the admin reviews them ──
  // { reasons, requests: [{id,kind,status,reason,note,toZoneName,createdAt,...}] }
  static Future<Map<String, dynamic>> getAccountRequests() => get('/auth/driver/account-request');

  static Future<Map<String, dynamic>> createAccountRequest(Map<String, dynamic> body) =>
      post('/auth/driver/account-request', body, auth: true);

  static Future<Map<String, dynamic>> withdrawAccountRequest(String id) =>
      delete('/auth/driver/account-request?id=${Uri.encodeQueryComponent(id)}');

  // Zones
  static Future<List<Map<String, dynamic>>> getZones() async {
    final res = await get('/zones');
    final zones = res['zones'] as List? ?? [];
    return zones.map((z) => Map<String, dynamic>.from(z as Map)).toList();
  }

  // Vehicle types
  /// [strict]: a refused / failed reply (a 5xx, a proxy page) throws instead
  /// of reading as "no types" — for a screen that offers Retry.
  static Future<List<Map<String, dynamic>>> getVehicleTypes({bool strict = false}) async {
    final res = await get('/vehicles/types');
    if (strict && res['error'] != null) throw StateError(res['error'].toString());
    final types = res['types'] as List? ?? [];
    return types.map((t) => Map<String, dynamic>.from(t as Map)).toList();
  }

  // ── Online + location ─────────────────────────────────────
  /// A fix's accuracy (metres) as sent with a location ping, or null when it
  /// is unknown: missing, not finite, or 0 / negative (geolocator reports 0
  /// when the phone gives no accuracy — sending it would claim a perfect fix).
  static double? pingAccuracy(double? metres) =>
      metres != null && metres.isFinite && metres > 0 ? metres : null;

  /// [lat]/[lng] only when there is a real fix: the server keeps the last
  /// known position otherwise. With a fix, [mocked] says whether it came
  /// from a fake-GPS app (C7).
  ///
  /// Refusals carry `code`: going online — DOCS_EXPIRED {docs} (C8),
  /// LOW_WALLET / PASS_REQUIRED, VEHICLE_IN_USE …; going offline — 409
  /// ACTIVE_RIDE {rideId} while a ride is in progress (C6).
  static Future<Map<String, dynamic>> setOnline(bool isOnline, [double? lat, double? lng, bool mocked = false]) =>
      post('/auth/driver/online', {
        'isOnline': isOnline,
        if (lat != null && lng != null) ...{'lat': lat, 'lng': lng, 'mocked': mocked},
      }, auth: true);

  /// A 400 INVALID_LOCATION / 422 LOCATION_JUMP reply only means this one
  /// point was not stored; callers keep pinging.
  /// {throttled: true} (a ping inside the server's store interval) is a
  /// success too: acknowledged, just not stored.
  /// [mocked]: the fix came from a fake-GPS app (Position.isMocked, C7) — the
  /// server then answers 403 {code: 'MOCK_LOCATION'} and stores nothing.
  /// [accuracy]: the fix's accuracy in metres (Position.accuracy); the server
  /// leaves poor fixes out of a round trip's extra km. Sent only when known
  /// (see [pingAccuracy]).
  static Future<Map<String, dynamic>> updateLocation(double lat, double lng, {bool mocked = false, double? accuracy}) async {
    final acc = pingAccuracy(accuracy);
    final res = await post('/auth/driver/location', {
      'lat': lat, 'lng': lng, 'mocked': mocked,
      if (acc != null) 'accuracy': acc,
    }, auth: true);
    MockLocation.onPingReply(res, sentMocked: mocked);
    return res;
  }

  // Road route + traffic-aware ETA for the current navigation leg.
  // Returns { polyline, distanceKm, durationMin } (durationMin uses
  // duration_in_traffic when Google provides it).
  // `steps: true` also returns turn-by-turn manoeuvres, which power the in-app
  // navigation banner. `waypoints` lets one call cover a multi-stop chain.
  static Future<Map<String, dynamic>> getDirections({
    required double originLat, required double originLng,
    required double destLat, required double destLng,
    bool steps = false,
    List<List<double>>? waypoints,
    /// Language of the step instructions ('en' | 'hi'); null leaves Google's default.
    String? language,
  }) {
    final wp = (waypoints == null || waypoints.isEmpty)
        ? ''
        : '&waypoints=${Uri.encodeComponent(waypoints.map((p) => '${p[0]},${p[1]}').join('|'))}';
    return get('/directions?originLat=$originLat&originLng=$originLng'
        '&destLat=$destLat&destLng=$destLng${steps ? '&steps=1' : ''}$wp'
        '${language != null ? '&language=$language' : ''}');
  }

  // ── Ride flow ─────────────────────────────────────────────
  static Future<Map<String, dynamic>> getPendingRequests() =>
      get('/rides/driver/pending');

  /// The parsed body; a refusal also carries '_status' (403 / 409) and the
  /// server's `code` (RIDE_TAKEN, DRIVER_BUSY, WALLET_BLOCKED …). A repeat
  /// accept of a ride already ours answers {success, ride, repeated: true}.
  /// Throws on timeout / no connection — the caller then asks
  /// [getActiveRide] whether the accept went through anyway.
  static Future<Map<String, dynamic>> acceptRide(String id) => post('/rides/$id/accept', {}, auth: true);

  static Future<Map<String, dynamic>> rejectRide(String id) =>
      post('/rides/$id/reject', {}, auth: true);

  static Future<Map<String, dynamic>> arrivedRide(String id) =>
      post('/rides/$id/arrived', {}, auth: true);

  /// Starts the ride with the rider's [otp]. `faceFlow: 'pickup'` says this
  /// app checks the driver's face at the pickup first (C1): the server then
  /// requires that check, else 409 {code: 'FACE_CHECK_REQUIRED'}. Other
  /// refusals: 409 NOT_AT_PICKUP {distanceM} (started from 'accepted' far
  /// from the pickup, C3), 403 MOCK_LOCATION (C7), the OTP codes.
  static Future<Map<String, dynamic>> startRide(String id, String otp) =>
      post('/rides/$id/start', {'otp': otp, 'faceFlow': 'pickup', 'mocked': MockLocation.lastMocked}, auth: true);

  /// Ends the trip and settles it: {success, paymentStatus, paymentMode,
  /// amountDue, awaitingPayment, paymentSwitchedToCash?, cashToCollect?, fare,
  /// commissionPercent, adminProfit, driverEarning, driverWalletBalance}. An
  /// online ride stays paymentStatus 'pending' until the rider pays.
  /// `mocked`: whether the newest fix came from a fake-GPS app (C7).
  static Future<Map<String, dynamic>> completeRide(String id) =>
      post('/rides/$id/complete', {'mocked': MockLocation.lastMocked}, auth: true);

  /// C9: the rider of this completed cash ride did not pay. Opens a support
  /// ticket (no money moves): {ok: true, ticketId}, or {ok: true, already:
  /// true} when it was reported before.
  static Future<Map<String, dynamic>> reportCashNotPaid(String id) =>
      post('/rides/$id/cash-not-paid', {}, auth: true);

  /// The rider's lost item report on one of this driver's rides:
  /// {lostItem: {ticketId, rideId, status reported|found|not_found, open,
  /// description, riderName, reportedAt, answer, note, answeredAt} | null}.
  static Future<Map<String, dynamic>> getLostItem(String rideId) => get('/rides/$rideId/lost-item');

  /// The driver's answer: [answer] 'found' | 'not_found', [note] optional
  /// (≤ 300). → {success, changed, lostItem}; refusals carry a `code`
  /// (LOST_NOT_FOUND, LOST_REPORT_CLOSED, LOST_NOTE_TOO_LONG, RATE_LIMITED).
  static Future<Map<String, dynamic>> answerLostItem(String rideId, String answer, String note) =>
      post('/rides/$rideId/lost-item/answer', {'answer': answer, if (note.isNotEmpty) 'note': note}, auth: true);

  /// Online ride: prompts the rider to pay → {success, awaitingPayment, amountDue}.
  static Future<Map<String, dynamic>> requestPayment(String id) =>
      post('/rides/$id/request-payment', {}, auth: true);

  /// The rider of a completed, unpaid online ride paid in cash instead:
  /// {success, paymentMode:'cash', paymentStatus:'paid', cashToCollect,
  /// commission, driverWalletBalance}; 409 paidOnline / 400 alreadyPaid.
  static Future<Map<String, dynamic>> collectCash(String id) =>
      post('/rides/$id/collect-cash', {}, auth: true);

  // The driver's current in-progress ride (to resume the ride screen on reopen).
  static Future<Map<String, dynamic>> getActiveRide() => get('/rides/driver/active');

  // Incentives with this driver's real progress (server-computed from rides).
  static Future<Map<String, dynamic>> getIncentives() =>
      get('/auth/driver/incentives');

  // Batch D7: the live ride's public tracking token (/track/<token>), so the
  // captain can share their live location. {shareToken, path}.
  static Future<Map<String, dynamic>> getRideShareToken(String rideId) =>
      get('/rides/$rideId/share-token');

  // Batch D15: Captain Help Center — ask captains nearby for help on the road.
  // GET → {enabled, radiusKm, walletBalance, types, mine, helping, nearby}.
  static Future<Map<String, dynamic>> getHelp() => get('/auth/driver/help');

  // {type, note, lat, lng} → {success, request, notified}
  static Future<Map<String, dynamic>> askHelp(Map<String, dynamic> body) =>
      post('/auth/driver/help', body, auth: true);

  // action: accept | decline | withdraw | cancel | done
  static Future<Map<String, dynamic>> helpAction(String id, String action) =>
      post('/auth/driver/help/${Uri.encodeComponent(id)}', {'action': action}, auth: true);

  // Batch D16: admin's "how to use the app" videos, in order.
  // {videos: [{id, title, description, url, youtubeId, thumbnail}]}
  static Future<Map<String, dynamic>> getTrainingVideos() => get('/auth/driver/training-videos');

  // Emergency contacts: admin-provided control-room numbers + the driver's own.
  static Future<Map<String, dynamic>> getSosContacts() =>
      get('/auth/driver/sos-contacts');

  static Future<Map<String, dynamic>> addSosContact(Map<String, dynamic> body) =>
      post('/auth/driver/sos-contacts', body, auth: true);

  static Future<Map<String, dynamic>> deleteSosContact(String id) =>
      delete('/auth/driver/sos-contacts/$id');

  // SOS alert (raised when the driver taps SOS)
  static Future<Map<String, dynamic>> sendSosAlert(Map<String, dynamic> body) =>
      post('/support/sos-alert', body, auth: true);

  // In-ride chat (driver ↔ rider)
  static Future<Map<String, dynamic>> getRideMessages(String rideId) =>
      get('/rides/$rideId/messages');
  static Future<Map<String, dynamic>> sendRideMessage(String rideId, String text) =>
      // The server takes the sender from the token; 409 CHAT_CLOSED once the trip is over.
      post('/rides/$rideId/messages', {'text': text}, auth: true);

  /// Reports the rider's chat to Gora's team (C3): POST
  /// /rides/{id}/report-issue {kind: 'chat_report', note?, messageId?} →
  /// {success, reported}; 429 {code: 'REPORT_LIMIT'} after 5 on one ride.
  ///
  /// Servers before C3 take reports from riders only and answer a driver's
  /// token with 401 — which elsewhere means "signed out". Here it must not
  /// end the session, so this call never does ([endsSession] false); the
  /// screen shows it as "could not send".
  static Future<Map<String, dynamic>> reportChat(String rideId, {String note = '', String? messageId}) {
    final n = note.trim();
    return post('/rides/$rideId/report-issue', {
      'kind': 'chat_report',
      if (n.isNotEmpty) 'note': n.length > 500 ? n.substring(0, 500) : n,
      if (messageId != null && messageId.isNotEmpty) 'messageId': messageId,
    }, auth: true, endsSession: false);
  }

  /// Sends a recorded voice message (.m4a, at most 60 s) to the ride's chat:
  /// {success, messages} like a text message; else {error, code, _status}
  /// (409 CHAT_CLOSED, 429 RATE_LIMITED, 400 VOICE_TOO_SHORT / _TOO_LONG,
  /// 413 VOICE_TOO_LARGE), or {offline: true} when there was no answer.
  static Future<Map<String, dynamic>> sendRideVoice(String rideId, List<int> bytes, int durationMs) async {
    final client = http.Client();
    try {
      final request = http.MultipartRequest('POST', Uri.parse('$baseUrl/rides/$rideId/messages/voice'));
      final token = await getToken();
      if (token != null) request.headers['Authorization'] = 'Bearer $token';
      request.fields['durationMs'] = '$durationMs';
      request.files.add(http.MultipartFile.fromBytes('file', bytes, filename: 'voice.m4a'));
      final res = await http.Response.fromStream(await client.send(request).timeout(uploadTimeout)).timeout(uploadTimeout);
      return _decode(res, sentToken: token);
    } catch (_) {
      return {'offline': true, 'error': 'No connection'};
    } finally {
      client.close();
    }
  }

  /// The bytes of a chat voice message — a private file the server gives
  /// only to this ride's rider and driver — or null. Only our own
  /// /api/files/ paths are fetched, so the token never goes anywhere else.
  static Future<List<int>?> rideVoiceBytes(String audio) async {
    if (!RegExp(r'^/api/files/[A-Za-z0-9._-]+$').hasMatch(audio)) return null;
    final client = http.Client();
    try {
      final token = await getToken();
      final res = await client.get(Uri.parse('${AppConfig.serverBaseUrl}$audio'),
          headers: {if (token != null) 'Authorization': 'Bearer $token'}).timeout(requestTimeout);
      return res.statusCode == 200 && res.bodyBytes.isNotEmpty ? res.bodyBytes : null;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  static Future<Map<String, dynamic>> getRide(String id) => get('/rides/$id');

  /// The ride without its chat (?lite=1) — the open trip screen's 5 s status
  /// check: {status, cancelledBy, cancellationDriverCredit, paymentMode, …}.
  static Future<Map<String, dynamic>> getRideLite(String id) => get('/rides/$id?lite=1');

  /// The driver's answer to the ride's safety check ("Are you OK?"):
  /// answer 'ok' | 'help'. 404 CHECK_NOT_FOUND once it is gone.
  static Future<Map<String, dynamic>> answerRideCheck(String rideId, String checkId, String answer) =>
      post('/rides/$rideId/ride-check', {'checkId': checkId, 'answer': answer}, auth: true);

  static Future<Map<String, dynamic>> rateRide(String id, int rating, String review) =>
      // Who rates is taken from the token. Completed rides only, once
      // (409 ALREADY_RATED / NOT_COMPLETED).
      post('/rides/$id/rate', {'rating': rating, 'review': review}, auth: true);

  /// Largest page the history endpoint serves.
  static const historyPageSize = 50;

  /// One page of completed/cancelled trips, newest first:
  /// {rides, page, limit, hasMore}.
  static Future<Map<String, dynamic>> getTripHistory({int page = 1, int limit = historyPageSize}) =>
      get('/rides/driver/history?page=$page&limit=${limit.clamp(1, historyPageSize)}');

  // Today/week earnings summary for the home dashboard
  static Future<Map<String, dynamic>> getEarningsSummary() =>
      get('/rides/driver/summary');

  // Earnings page: 7-day daily breakdown ending at [date] (default today) + summary
  static Future<Map<String, dynamic>> getEarnings({DateTime? date}) {
    var path = '/rides/driver/earnings';
    if (date != null) {
      final d = '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
      path += '?date=$d';
    }
    return get(path);
  }

  // ── Subscription (membership) ─────────────────────────────
  // { current, history, plans, walletBalance }
  static Future<Map<String, dynamic>> getSubscription() =>
      get('/auth/driver/subscription');

  // Public payment config (razorpay enabled + keyId + mode)
  static Future<Map<String, dynamic>> getPaymentConfig() => get('/payment/config');

  // Public driver-app config (per-service ringtones + wallet rules)
  static Future<Map<String, dynamic>> getDriverConfig() => get('/driver-config');

  // Driver wallet: { balance, transactions }
  static Future<Map<String, dynamic>> getWallet() => get('/auth/driver/wallet');

  // Referral: { code, referrerReward, refereeReward, referredCount, referralEarnings }
  static Future<Map<String, dynamic>> getReferral() => get('/auth/driver/referral');

  // Save the driver's payment QR image url
  static Future<Map<String, dynamic>> savePaymentQr(String qrUrl) =>
      post('/auth/driver/qr', {'qrUrl': qrUrl}, auth: true);

  // Zone leaderboard: { zone, entries: [{rank,name,rides,earnings,isMe}] }
  static Future<Map<String, dynamic>> getLeaderboard() => get('/rides/driver/leaderboard');

  // Rate card for the driver's zone: { zone, cards: [{vehicleType,baseFare,perKm,perMin,minFare}] }
  static Future<Map<String, dynamic>> getRateCard() => get('/auth/driver/ratecard');

  // ── Support tickets ───────────────────────────────────────
  static Future<Map<String, dynamic>> getSupportTickets() => get('/auth/driver/support/tickets');
  // [attachments]: up to 3 screenshot links from [uploadSupportScreenshot]
  // (/api/files/<name>, as the upload answered); a ticket and its detail
  // carry them back as `attachments: [url]` (none on an older ticket).
  static Future<Map<String, dynamic>> createSupportTicket(String subject, String message,
          {String category = 'general', List<String> attachments = const []}) =>
      post('/auth/driver/support/tickets', {
        'subject': subject, 'message': message, 'category': category,
        if (attachments.isNotEmpty) 'attachments': attachments.take(3).toList(),
      }, auth: true);

  /// Uploads a support-ticket screenshot as a PRIVATE file (only this driver
  /// and Gora's admins can open it, with the Bearer token): POST /upload,
  /// multipart `file` + `private`=1 + `purpose`=support. `{url}` — the
  /// server's own link (/api/files/<name>), which is what a ticket's
  /// `attachments` takes — on success; else {error, httpStatus} in the
  /// server's words (413 too large, 429 too many uploads …), or
  /// {offline: true} when no answer came. Never throws.
  static Future<Map<String, dynamic>> uploadSupportScreenshot(List<int> bytes, {String filename = 'screenshot.jpg'}) async {
    try {
      final request = http.MultipartRequest('POST', Uri.parse('$baseUrl/upload'));
      final token = await getToken();
      if (token != null) request.headers['Authorization'] = 'Bearer $token';
      request.fields['private'] = '1';
      request.fields['purpose'] = 'support';
      request.files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
      final res = await http.Response.fromStream(await request.send().timeout(uploadTimeout)).timeout(uploadTimeout);
      final out = _decode(res, sentToken: token);
      final url = out['url'];
      if (res.statusCode < 400 && url is String && url.isNotEmpty) return {'url': url};
      return {'error': out['error'], 'httpStatus': res.statusCode};
    } catch (_) {
      return {'offline': true};
    }
  }
  static Future<Map<String, dynamic>> getSupportTicket(String id) => get('/auth/driver/support/tickets/$id');
  static Future<Map<String, dynamic>> replySupportTicket(String id, String message) =>
      post('/auth/driver/support/tickets/$id', {'message': message}, auth: true);

  // ── Support chat (driver ↔ admin) ─────────────────────────
  static Future<Map<String, dynamic>> getSupportChat() => get('/auth/driver/support/chat');
  static Future<Map<String, dynamic>> sendSupportChat(String message) =>
      post('/auth/driver/support/chat', {'message': message}, auth: true);

  // ── ID card + profile picture ─────────────────────────────
  static Future<Map<String, dynamic>> getIdCard() => get('/auth/driver/idcard');
  static Future<Map<String, dynamic>> saveProfilePic(String url) =>
      post('/auth/driver/profile-pic', {'url': url}, auth: true);

  // ── Bank accounts + withdrawals ───────────────────────────
  // { driverName, banks: [{accountHolderName,bankName,accountNumber,ifscCode}] }
  static Future<Map<String, dynamic>> getBanks() => get('/auth/driver/banks');

  static Future<Map<String, dynamic>> addBank(Map<String, dynamic> bank) =>
      post('/auth/driver/banks', bank, auth: true);

  /// Saves the driver's UPI ID (the cash-ride QR): {success, upiId}, or
  /// 400 {code: INVALID_UPI}. '' clears it.
  static Future<Map<String, dynamic>> saveUpiId(String upiId) =>
      put('/auth/driver/banks', {'upiId': upiId});

  /// Saves the UPI QR withdrawals can be paid to (the server's own url from
  /// [uploadUpiQr]); '' removes it. GET /auth/driver/banks then returns it as
  /// `upiQrUrl` (absent on older servers).
  static Future<Map<String, dynamic>> saveUpiQr(String url) =>
      put('/auth/driver/banks', {'upiQrUrl': url});

  /// Uploads a UPI QR photo as a PRIVATE file (multipart `file` with the
  /// fields private='1', purpose='upi_qr') → the server's url as it gave it
  /// (/api/files/…), or null with [lastUploadError] set. Never throws.
  static Future<String?> uploadUpiQr(Uint8List bytes, String filename) async {
    lastUploadError = null;
    try {
      final request = http.MultipartRequest('POST', Uri.parse('$baseUrl/upload'));
      final token = await getToken();
      if (token != null) request.headers['Authorization'] = 'Bearer $token';
      request.fields['private'] = '1';
      request.fields['purpose'] = 'upi_qr';
      request.files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
      final res = await http.Response.fromStream(await request.send().timeout(uploadTimeout)).timeout(uploadTimeout);
      final data = _decode(res, sentToken: token);
      final url = data['url'];
      if (url is String && url.isNotEmpty) return url;
      lastUploadError = (data['error'] ?? 'Upload failed'.tr).toString();
      return null;
    } on TimeoutException {
      lastUploadError = 'Upload timed out — check your connection and try again.'.tr;
      return null;
    } catch (_) {
      lastUploadError = 'Upload failed — check your connection and try again.'.tr;
      return null;
    }
  }

  /// {amount, accountId?}: the payout account is one of the driver's saved
  /// accounts (the server never takes bank details from here). 400
  /// bankAccountRequired / bankAccountNotFound, 403 notApproved / accountHold,
  /// 409 one already pending. {amount, method: 'upi_qr'}: paid to the saved
  /// UPI QR (400 upiQrRequired when none is saved).
  static Future<Map<String, dynamic>> requestWithdrawal(Map<String, dynamic> data) =>
      post('/auth/driver/withdraw', data, auth: true);

  static Future<Map<String, dynamic>> getWithdrawals() => get('/auth/driver/withdraw');

  // ── Wallet recharge (Add balance) ──
  // { enabled, min, max, presets } — whether online recharge is open right now.
  static Future<Map<String, dynamic>> getRechargeConfig() => get('/auth/driver/wallet/recharge');

  static Future<Map<String, dynamic>> createRechargeOrder(int amount) =>
      post('/auth/driver/wallet/recharge', {'amount': amount}, auth: true);

  // The server credits what Razorpay says was paid, never an amount from here.
  static Future<Map<String, dynamic>> verifyRecharge({
    required String orderId,
    required String paymentId,
    required String signature,
  }) =>
      post('/auth/driver/wallet/recharge',
          {'orderId': orderId, 'paymentId': paymentId, 'signature': signature}, auth: true);

  // Create a Razorpay order for a subscription plan
  // [expectedTotal]: what the pay sheet showed (price + GST); with GST on the
  // server takes nothing unless it matches (PASS_PRICE_CHANGED).
  static Future<Map<String, dynamic>> createSubscriptionOrder(String planId, {num? expectedTotal}) =>
      post('/auth/driver/subscription/order', {'planId': planId, if (expectedTotal != null) 'expectedTotal': expectedTotal}, auth: true);

  // Activate a plan. Pass Razorpay fields when paid via gateway; omit for wallet payment.
  static Future<Map<String, dynamic>> buySubscription(String planId,
      {String? orderId, String? paymentId, String? signature, num? expectedTotal}) =>
      post('/auth/driver/subscription/buy', {
        'planId': planId,
        if (expectedTotal != null) 'expectedTotal': expectedTotal,
        if (orderId != null) 'orderId': orderId,
        if (paymentId != null) 'paymentId': paymentId,
        if (signature != null) 'signature': signature,
      }, auth: true);

  // Outstation phase / distance / night-halt update
  static Future<Map<String, dynamic>> updatePhase(String rideId, Map<String, dynamic> body) =>
      post('/rides/$rideId/phase', body, auth: true);

  // Rental actions: start / ping / wait / addStop / extend / end
  static Future<Map<String, dynamic>> rentalAction(String rideId, Map<String, dynamic> body) =>
      post('/rides/$rideId/rental', body, auth: true);

  // Hire-a-driver actions: start / ping / extend / end
  static Future<Map<String, dynamic>> hireAction(String rideId, Map<String, dynamic> body) =>
      post('/rides/$rideId/hire', body, auth: true);

  // Delivery actions: collected / deliver (with dropOtp)
  static Future<Map<String, dynamic>> deliveryAction(String rideId, Map<String, dynamic> body) =>
      post('/rides/$rideId/delivery', body, auth: true);

  // Outstation tolls: {action:'add', amount, clientRef, source?, lat?, lng?} / {action:'remove', tollId}
  static Future<Map<String, dynamic>> tollAction(String rideId, Map<String, dynamic> body) =>
      post('/rides/$rideId/toll', body, auth: true);

  // Multi-stop actions: reached / resume
  static Future<Map<String, dynamic>> stopAction(String rideId, Map<String, dynamic> body) =>
      post('/rides/$rideId/stop', body, auth: true);

  // ── Face verification ─────────────────────────────────────
  // Registration-time signature — the frontal capture also becomes profilePicUrl.
  // C6: faceConsent true = the driver ticked the face consent step first.
  static Future<Map<String, dynamic>> saveFaceSignature(List<double> embedding, String photoUrl, {bool faceConsent = false}) =>
      post('/auth/driver/face-signature',
          {'embedding': embedding, 'photoUrl': photoUrl, if (faceConsent) 'faceConsent': true}, auth: true);

  // { required, reason, hasSignature } — checked before letting the driver go online.
  static Future<Map<String, dynamic>> getFaceVerificationStatus() => get('/auth/driver/face-verification-status');

  // Standalone re-verify to clear a faceVerificationRequired lock:
  // {matched, cleared, adminHold?} — no score. photoUrl is required (a private
  // face upload); 429 RATE_LIMITED after 5 tries an hour.
  static Future<Map<String, dynamic>> reverifyFace(List<double> embedding, String photoUrl, {bool faceConsent = false}) =>
      post('/auth/driver/face-reverify',
          {'embedding': embedding, 'photoUrl': photoUrl, if (faceConsent) 'faceConsent': true}, auth: true);

  /// C1: the face check at the pickup, asked once the ride is 'arrived'
  /// (or 'accepted', before a start with the OTP) — never during the ride:
  /// {required: false, verified: true[, skipped: 'recent']} or {required:
  /// true, attemptId, deadlineSec}.
  static Future<Map<String, dynamic>> checkFaceVerificationDue(String rideId, {String stage = 'pickup'}) =>
      get('/rides/driver/face-check?rideId=${Uri.encodeQueryComponent(rideId)}&stage=$stage');

  /// The answer to a face check: {matched: true}; at the pickup a mismatch
  /// is {matched: false, reassigned: true} (the ride went to another
  /// captain) and a late answer {matched: false, late: true} (ask again).
  static Future<Map<String, dynamic>> respondFaceVerification(String attemptId, List<double> embedding, String photoUrl) =>
      post('/rides/driver/face-respond', {'attemptId': attemptId, 'embedding': embedding, 'photoUrl': photoUrl}, auth: true);
}
