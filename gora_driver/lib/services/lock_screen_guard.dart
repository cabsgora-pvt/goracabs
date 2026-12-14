import 'dart:async';
import 'package:flutter/widgets.dart';
import 'device_channel.dart';

/// Keeps the app from being used over the lock screen.
///
/// A tap on (or the full-screen launch of) the "New ride request" alert shows
/// the app over the keyguard so a request can be taken on a locked phone
/// (MainActivity.kt). Only the request flow may stay there: the moment any
/// other screen opens — the wallet, bank details, withdraw, account, settings
/// — the activity stops showing over the lock screen, so the phone asks for
/// its PIN / fingerprint first. The request screen releases it too when it
/// closes, the home poller when the feed is empty, and MainActivity in onStop.
///
/// Dialogs and sheets (popup routes) over the request screen do not count.
class LockScreenGuard extends NavigatorObserver {
  LockScreenGuard({Future<void> Function()? release}) : _release = release ?? DeviceChannel.releaseLockScreen;

  final Future<void> Function() _release;

  /// The screens a ride alert may show over the lock screen: the splash and
  /// home it opens through, and the request screen itself.
  static const allowedRoutes = {'/splash', '/home', '/incoming-requests'};

  /// Whether [route] may stay over the lock screen.
  static bool allows(Route<dynamic>? route) {
    if (route == null || route is PopupRoute) return true;
    final name = route.settings.name;
    return name != null && allowedRoutes.contains(name);
  }

  void _check(Route<dynamic>? shown) {
    if (!allows(shown)) unawaited(_release());
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _check(route);

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _check(newRoute);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _check(previousRoute);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _check(previousRoute);
}
