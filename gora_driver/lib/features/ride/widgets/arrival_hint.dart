import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';

/// How long a "You have reached …" notice stays up. Long enough to read at a
/// glance from a windscreen mount, short enough not to sit over the screen
/// for the whole wait at the pickup.
const arrivalNoticeFor = Duration(seconds: 5);

/// The arrivals already announced in this app run, one per ride and leg.
///
/// The map latches its own arrival, but the latch lived in the map's state:
/// every time the ride screen was opened again (the home banner, a resumed
/// app, the next service screen of the same job) it was a new map, so the
/// first GPS fix at the pickup said "You have reached …" all over again — the
/// banner, the spoken line and the "swipe Arrived" nudge, for an arrival the
/// driver had already seen, often already swiped.
class ArrivalNotices {
  ArrivalNotices._();
  static final Set<String> _seen = {};

  /// The key for arriving on the leg [legKey] (NavLeg.key) of [scope] (the
  /// ride id).
  static String keyOf(String scope, String legKey) => '$scope|$legKey';

  /// True the first time [key] is claimed; false every time after.
  static bool claim(String key) => _seen.add(key);

  /// Whether [key] was already announced.
  static bool seen(String key) => _seen.contains(key);

  @visibleForTesting
  static void resetForTest() => _seen.clear();
}

/// A "you have reached …" nudge that goes once the driver has done what it
/// asks, and on its own after [arrivalNoticeFor].
///
/// A snack bar's timer does not run under a dialog or a pushed page, so a nudge
/// already acted on was still showing afterwards: "swipe Arrived" as the trip
/// started, "collect the parcel" after collecting, "enter the OTP" on the fare
/// screen. Only a snack bar on screen can be closed; one still waiting its turn
/// is closed the moment it appears.
class ArrivalHint {
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _shown;
  bool _visible = false;
  bool _done = false;

  void show(BuildContext context, String text) {
    dismiss();
    _visible = false;
    _done = false;
    final messenger = ScaffoldMessenger.of(context);
    late final ScaffoldFeatureController<SnackBar, SnackBarClosedReason> hint;
    hint = messenger.showSnackBar(SnackBar(
      key: const ValueKey('arrival-notice'),
      content: Text(text),
      backgroundColor: AppColors.green,
      // Brief, and closable at once: it is a heads-up, not a task list.
      duration: arrivalNoticeFor,
      persist: false,
      showCloseIcon: true,
      closeIconColor: Colors.white,
      onVisible: () {
        if (!identical(_shown, hint)) return;
        _visible = true;
        // Acted on while it waited its turn: nothing left to say.
        if (_done) {
          _shown = null;
          hint.close();
        }
      },
    ));
    _shown = hint;
    hint.closed.then((_) { if (identical(_shown, hint)) _shown = null; });
  }

  /// The driver has done what it asked.
  void dismiss() {
    final hint = _shown;
    if (hint == null) return;
    if (_visible) {
      _shown = null;
      hint.close();
    } else {
      _done = true;
    }
  }
}
