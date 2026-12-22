// ─────────────────────────────────────────────────────────────────────────────
// Item 14 (review 2026-12-22): the captain's real online state, from the
// server, when the app starts or comes back to the front.
//
// A phone that kills apps in the background (MIUI and others) took the online
// service with it. The captain thought they were online; after 15 minutes
// without a location the server set them offline (goraadmin lib/dispatch
// sweepStaleOnlineDrivers: isOnline false, autoOfflineAt) — and the app, once
// reopened, either said nothing and quietly put them back online, or showed a
// short "You're offline — tap GO". Now home reads the server's state and says
// plainly what happened, with a Go online button.
// ─────────────────────────────────────────────────────────────────────────────

/// How long the app must have been away (paused) before coming back reads the
/// server's online state: the server only sets a silent captain offline after
/// 15 minutes, so a shorter absence cannot have done it (and the request feed,
/// read every few seconds on screen, catches anything else).
const serverCheckAfterAway = Duration(minutes: 5);

/// What the server says about this captain being online.
class ServerOnline {
  /// isOnline on the server.
  final bool online;

  /// Set offline for sending no location for a while — the app was closed or
  /// killed (autoOfflineAt).
  final bool auto;

  /// Set offline for reaching today's ride-cancel limit (cancelBlockedDay is
  /// today, IST).
  final bool cancelLimit;

  const ServerOnline({required this.online, this.auto = false, this.cancelLimit = false});

  /// From a GET /auth/driver/profile reply (`driver.isOnline`,
  /// `driver.autoOfflineAt`, `driver.cancelBlockedDay`). Null when the reply
  /// does not say — an error, or no isOnline in it.
  static ServerOnline? of(Map<String, dynamic>? profileReply, {DateTime? now}) {
    if (profileReply == null || profileReply['error'] != null) return null;
    final d = profileReply['driver'];
    if (d is! Map || d['isOnline'] is! bool) return null;
    final day = (d['cancelBlockedDay'] ?? '').toString();
    return ServerOnline(
      online: d['isOnline'] == true,
      auto: (d['autoOfflineAt'] ?? '').toString().trim().isNotEmpty,
      cancelLimit: day.isNotEmpty && day == istDay(now),
    );
  }
}

/// Today's date in India (yyyy-MM-dd) — the server's day (lib/cancel-limit istYmd).
String istDay([DateTime? now]) =>
    (now ?? DateTime.now()).toUtc().add(const Duration(hours: 5, minutes: 30)).toIso8601String().substring(0, 10);
