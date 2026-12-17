import 'package:flutter/material.dart';

import '../screens/active_ride_screen.dart';
import '../screens/support_screen.dart';
import 'session_guard.dart';

/// What a tapped push opens: a ride's screen or a support ticket.
class PushTarget {
  final String kind; // 'ride' | 'ticket'
  final String id;
  const PushTarget(this.kind, this.id);

  @override
  bool operator ==(Object other) => other is PushTarget && other.kind == kind && other.id == id;
  @override
  int get hashCode => Object.hash(kind, id);
  @override
  String toString() => 'PushTarget($kind, $id)';
}

/// The screen a push's data asks for (goraadmin lib/ride-reminders and
/// lib/lost-item), or null to just open the app:
///   • ride_reminder {rideId} — "Your ride is at 7:30 PM": the ride's screen
///     (the same one the home's "Upcoming trip" card opens);
///   • lost_item {ticketId} — the captain answered a lost-item report: the
///     ticket.
PushTarget? pushTargetFor(Map<String, dynamic> data) {
  final type = '${data['type'] ?? ''}';
  if (type == 'ride_reminder') {
    final id = '${data['rideId'] ?? ''}'.trim();
    return id.isEmpty ? null : PushTarget('ride', id);
  }
  if (type == 'lost_item') {
    final id = '${data['ticketId'] ?? ''}'.trim();
    return id.isEmpty ? null : PushTarget('ticket', id);
  }
  return null;
}

/// Opens tapped pushes. A tap that started the app waits until home is on
/// screen ([homeReady]); otherwise the splash / sign-in that follows would
/// replace the screen it opened.
class PushOpen {
  PushOpen._();

  static PushTarget? _pending;
  /// The home screens on the stack now. A set, not a flag: when home is
  /// replaced by a new home, the old one's dispose comes after the new one's
  /// first frame.
  static final Set<Object> _homes = {};
  static bool get _homeUp => _homes.isNotEmpty;

  /// The target waiting for home, if any (tests).
  static PushTarget? get pending => _pending;

  /// A push was tapped.
  static void open(Map<String, dynamic> data) {
    final t = pushTargetFor(data);
    if (t == null) return;
    if (_homeUp) {
      _go(t);
    } else {
      _pending = t;
    }
  }

  /// Home ([owner], its State) is on screen after its first frame: opens a
  /// waiting tap.
  static void homeReady([Object owner = PushOpen]) {
    _homes.add(owner);
    final t = _pending;
    _pending = null;
    if (t != null) _go(t);
  }

  /// Home [owner] left the stack (sign-out): with no home left, taps wait again.
  static void homeGone([Object owner = PushOpen]) => _homes.remove(owner);

  static void reset() {
    _pending = null;
    _homes.clear();
  }

  static void _go(PushTarget t) {
    final nav = SessionGuard.navigatorKey.currentState;
    if (nav == null) return;
    if (t.kind == 'ride') {
      // Already showing that ride: nothing to open.
      if (ActiveRideScreen.open.contains(t.id)) return;
      nav.push(MaterialPageRoute(builder: (_) => ActiveRideScreen(rideId: t.id)));
    } else {
      nav.push(MaterialPageRoute(builder: (_) => TicketDetailScreen(ticketId: t.id)));
    }
  }
}
