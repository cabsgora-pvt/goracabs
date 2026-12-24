import 'package:flutter/material.dart';

import '../features/history/lost_item.dart';
import '../features/ride/pages/incoming_requests_page.dart';
import '../features/ride/pages/invoice_page.dart';
import '../features/ride/pages/on_ride_page.dart';
import '../features/ride/pages/review_page.dart';
import '../features/ride/widgets/ride_shell.dart';
import '../features/vehicles/vehicles_api.dart';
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
/// Every screen waits for home (a named screen — Documents, Help Center — and
/// a lost item report alike): at a cold start the push is read while the
/// splash is up, and the splash then replaces the TOP route with home. A
/// screen pushed over the splash was itself replaced — the captain landed on
/// home, with the splash left under it, and every "back to the first screen"
/// (Back, a cancelled ride, a booking accepted for later) then ended on that
/// splash, stuck on its spinner. Waiting, it opens on top of home. With home
/// up (the app in the background, or in front) a tap opens at once.
///
/// Never over onboarding, registration or KYC pending: those are not home.
/// Signing out forgets a tap still waiting ([drop]).
///
/// A ride reminder opened at a cold start needs nothing — home opens a ride
/// due within the hour by itself — so it is only acted on while home is up.
class PushOpen {
  PushOpen._();

  /// MyVehiclesPage.route (not imported: that page imports half the app).
  static const _vehiclesRoute = '/vehicles';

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
  /// Nothing is waiting while a home is up — a tap then opens at once — so
  /// there is nothing to forget here; signing out forgets one ([drop]).
  static void homeGone([Object owner = PushOpen]) => _homes.remove(owner);

  /// Signed out (Session.clearSession, every sign-out's clean-up): a tap
  /// still waiting for home is forgotten — the session that ends before home
  /// (expired at the splash or on KYC pending) never opens it, nor does the
  /// next sign-in's home.
  static void drop() => _pending = null;

  static void open(Map<String, dynamic> data) {
    final t = pushTargetFor(data);
    if (t == null) return;
    if (_homeUp) {
      _go(t);
    } else if (t.kind == 'route' || t.kind == 'lost_item') {
      _pending = t; // opened on top of home by homeReady
    }
  }

  static Future<void> _go(PushTarget t) async {
    final nav = Session.navigatorKey.currentState;
    if (nav == null) return;
    switch (t.kind) {
      case 'route':
        // Already there: its own refresh picks the change up — My vehicles
        // is told to load its list again (a vehicle approved / not approved).
        var here = false;
        nav.popUntil((r) { here = r.settings.name == t.id; return true; });
        if (!here) {
          nav.pushNamed(t.id);
        } else if (t.id == _vehiclesRoute) {
          VehiclesApi.reloads.value++;
        }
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
