import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Keeps the screen on while the driver is online or on a ride, with the app
/// in front; lets it sleep again when they go offline, the ride ends or the
/// app goes to the background.
class ScreenAwake {
  ScreenAwake._();

  /// What turns the wake lock on/off. Tests replace it.
  @visibleForTesting
  static Future<void> Function(bool on) setImpl = (on) => WakelockPlus.toggle(enable: on);

  static bool? _applied;

  /// The state last asked of the phone (null: never).
  static bool? get applied => _applied;

  /// Whether the screen should stay on.
  static bool wanted({required bool online, required bool onRide, AppLifecycleState? lifecycle}) {
    final front = lifecycle == null || lifecycle == AppLifecycleState.resumed || lifecycle == AppLifecycleState.inactive;
    return front && (online || onRide);
  }

  /// Applies [wanted]; only talks to the phone when the answer changes.
  static void update({required bool online, required bool onRide, AppLifecycleState? lifecycle}) =>
      set(wanted(online: online, onRide: onRide, lifecycle: lifecycle));

  static void set(bool on) {
    if (_applied == on) return;
    _applied = on;
    try {
      unawaited(setImpl(on).catchError((_) {}));
    } catch (_) {}
  }

  /// Forget the last state (a test, or a new home screen after sign-out).
  static void reset() => _applied = null;
}
