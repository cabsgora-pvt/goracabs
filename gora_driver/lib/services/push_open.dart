import 'package:flutter/material.dart';

import '../features/history/lost_item.dart';
import '../features/ride/pages/incoming_requests_page.dart';
import '../features/ride/pages/invoice_page.dart';
import '../features/ride/pages/on_ride_page.dart';
import '../features/ride/pages/review_page.dart';
import '../features/ride/widgets/ride_shell.dart';
import '../models/models.dart';
import 'driver_api_service.dart';
import 'push_service.dart' show routeForPush;
import 'session.dart';

/// What a tapped push opens.
class PushTarget {
  /// 'route' (a named screen), 'lost_item' (a ride's lost item report) or
  /// 'ride' (an accepted ride's screen).
  final String kind;
  final String id;
  const PushTarget(this.kind, this.id);

  @override
  bool operator ==(Object other) => other is PushTarget && other.kind == kind && other.id == id;
  @override
  int get hashCode => Object.hash(kind, id);
  @override
  String toString() => 'PushTarget($kind, $id)';
}

/// The screen a push's data opens, or null (just the app).
PushTarget? pushTargetFor(Map<String, dynamic> data) {
  final type = (data['type'] ?? '').toString();
  final rideId = (data['rideId'] ?? '').toString();
  // A rider says they left something in the vehicle (goraadmin lib/lost-item.ts).
  if (type == 'lost_item' && rideId.isNotEmpty) return PushTarget('lost_item', rideId);
  // ~30 minutes before a booked ride's pickup (goraadmin lib/ride-reminders.ts).
  if (type == 'ride_reminder' && rideId.isNotEmpty) return PushTarget('ride', rideId);
  final route = routeForPush(data);
  return route == null ? null : PushTarget('route', route);
}

/// Opens what a tapped push is about.
///
/// The lost item page waits for home: at a cold start the push is read while
/// the splash is up, and the splash replaces itself with home. A ride
/// reminder opened at a cold start needs nothing — home opens a ride due
/// within the hour by itself — so it is only acted on while the app runs.
class PushOpen {
  PushOpen._();

  static PushTarget? _pending;
  /// The home screens on the stack now. A set, not a flag: when home is
  /// replaced by a new home, the old one's dispose comes after the new one's
  /// first frame.
  static final Set<Object> _homes = {};
  static bool get _homeUp => _homes.isNotEmpty;

  @visibleForTesting
  static PushTarget? get pending => _pending;

  @visibleForTesting
  static void reset() {
    _pending = null;
    _homes.clear();
  }

  /// Home ([owner], its State) is on screen (its first frame).
  static void homeReady([Object owner = PushOpen]) {
    _homes.add(owner);
    final p = _pending;
    _pending = null;
    if (p != null) _go(p);
  }

  /// Home [owner] left (signed out): with no home left, taps wait again.
  static void homeGone([Object owner = PushOpen]) => _homes.remove(owner);

  static void open(Map<String, dynamic> data) {
    final t = pushTargetFor(data);
    if (t == null) return;
    if (t.kind == 'route') {
      _go(t); // as before: the named screen at once
    } else if (_homeUp) {
      _go(t);
    } else if (t.kind == 'lost_item') {
      _pending = t;
    }
  }

  static Future<void> _go(PushTarget t) async {
    final nav = Session.navigatorKey.currentState;
    if (nav == null) return;
    switch (t.kind) {
      case 'route':
        // Already there: its own refresh picks the change up.
        var here = false;
        nav.popUntil((r) { here = r.settings.name == t.id; return true; });
        if (!here) nav.pushNamed(t.id);
      case 'lost_item':
        var here = false;
        nav.popUntil((r) {
          here = r.settings.name == LostItemPage.routeName && r.settings.arguments == t.id;
          return true;
        });
        if (!here) nav.push(LostItemPage.route(t.id));
      case 'ride':
        await openRideFromPush(nav, t.id);
    }
  }

  /// Screens a ride screen is never pushed over: the end of another ride
  /// (fare, invoice, review) and a ride offer. Unnamed routes (the fare
  /// collection, a ride's details) are left alone too.
  static final _busyRoutes = {InvoicePage.route, ReviewPage.route, IncomingRequestsPage.route};

  /// Opens the ride screen for [rideId] when it is this driver's active ride
  /// and no ride screen is up. Otherwise nothing: home's banner shows it.
  @visibleForTesting
  static Future<void> openRideFromPush(NavigatorState nav, String rideId) async {
    if (RideShell.tripOpen) return;
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.getActiveRide();
    } catch (_) {
      return;
    }
    final ride = res['ride'];
    if (ride is! Map || (ride['id'] ?? '').toString() != rideId) return;
    final status = (ride['status'] ?? '').toString();
    if (status != 'accepted' && status != 'arrived') return;
    // Home may be opening the same ride on this resume: let its frame build.
    await WidgetsBinding.instance.endOfFrame;
    if (RideShell.tripOpen || !nav.mounted) return;
    String? top;
    nav.popUntil((r) { top = r.settings.name; return true; });
    if (top == null || _busyRoutes.contains(top)) return;
    nav.pushNamed(OnRidePage.route, arguments: RideRequestModel.fromJson(Map<String, dynamic>.from(ride)));
  }
}
