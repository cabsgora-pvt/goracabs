import 'package:flutter/material.dart';

import '../screens/active_ride_screen.dart';
import '../screens/ride_chat_screen.dart';
import '../screens/support_screen.dart';
import 'session_guard.dart';

/// What a tapped push opens: a ride's screen, its RideCheck question, its
/// chat, or a support ticket.
class PushTarget {
  final String kind; // 'ride' | 'ride_check' | 'chat' | 'ticket'
  final String id;
  const PushTarget(this.kind, this.id);

  @override
  bool operator ==(Object other) => other is PushTarget && other.kind == kind && other.id == id;
  @override
  int get hashCode => Object.hash(kind, id);
  @override
  String toString() => 'PushTarget($kind, $id)';
}

/// The pushes about a ride the rider is on (or has booked), each `{rideId}`,
/// that open the ride's screen: ride_reminder (goraadmin lib/ride-reminders —
/// "Your ride is at 7:30 PM", the same screen home's "Upcoming trip" card
/// opens) and the ride's progress (app/api/rides/[id]: accept, arrived, start,
/// request-payment, toll; lib/redispatch: a new captain is being found).
///
/// ride_completed (app/api/rides/[id]/complete: "Trip completed — Tap to see
/// your bill") opens the ride's screen too: that is the app's bill flow. An
/// online ride still to pay shows its payment panel with "Pay"; a settled one
/// closes into its bill (rental / hire / outstation, a parcel's) and the
/// rating screen with what was paid. It used to open nothing.
const kRidePushTypes = {
  'ride_reminder',
  'ride_accepted',
  'driver_arrived',
  'ride_started',
  'ride_reassigned',
  'payment_requested',
  'toll_added',
  'ride_completed',
};

/// The screen a push's data asks for, or null to just open the app:
///   • a ride push ([kRidePushTypes]) {rideId} — the ride's screen;
///   • ride_check {rideId, checkId, kind} — RideCheck's "Is everything OK?
///     Tap to tell us you are OK" (goraadmin lib/ride-check riderCheckPush):
///     the ride's screen, brought to the front, where the question is
///     answered (RideCheckCard);
///   • ride_message {rideId, sender: 'driver'} — a message from the driver
///     (lib/ride-chat notifyChat): that ride's chat;
///   • lost_item {ticketId} (lib/lost-item) and support_reply {ticketId}
///     (app/api/support/tickets/[id]) — the ticket.
/// Anything else (a broadcast, a ride that was cancelled, a wallet refund)
/// opens nothing more than the app.
PushTarget? pushTargetFor(Map<String, dynamic> data) {
  final type = '${data['type'] ?? ''}';
  PushTarget? to(String kind, String key) {
    final id = '${data[key] ?? ''}'.trim();
    return id.isEmpty ? null : PushTarget(kind, id);
  }

  if (kRidePushTypes.contains(type)) return to('ride', 'rideId');
  if (type == 'ride_check') return to('ride_check', 'rideId');
  if (type == 'ride_message') return to('chat', 'rideId');
  if (type == 'lost_item' || type == 'support_reply') return to('ticket', 'ticketId');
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
    switch (t.kind) {
      case 'ride':
        // Already showing that ride: nothing to open.
        if (ActiveRideScreen.open.contains(t.id)) return;
        nav.push(MaterialPageRoute(builder: (_) => ActiveRideScreen(rideId: t.id)));
      case 'ride_check':
        // The ride's screen open: to the front, the ride read at once — the
        // question is on it. Otherwise opened; its first read shows it.
        if (ActiveRideScreen.showFromPush(t.id)) return;
        nav.push(MaterialPageRoute(builder: (_) => ActiveRideScreen(rideId: t.id)));
      case 'chat':
        // The chat already on screen: nothing to open.
        if (RideChatScreen.open.contains(t.id)) return;
        // The ride's screen opens the chat — with the driver's name and call
        // button — and back from the chat is the ride.
        if (ActiveRideScreen.showFromPush(t.id, chat: true)) return;
        nav.push(MaterialPageRoute(builder: (_) => ActiveRideScreen(rideId: t.id, openChat: true)));
      case 'ticket':
        nav.push(MaterialPageRoute(builder: (_) => TicketDetailScreen(ticketId: t.id)));
    }
  }
}
