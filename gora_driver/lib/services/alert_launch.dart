import 'package:flutter/foundation.dart';
import 'device_channel.dart';

/// The app was opened — or brought back — from the "New ride request" alert.
///
/// A driver who tapped the alert waited through the 2 s splash pause and then
/// up to the home poller's first read (4 s later) before the request showed:
/// often most of the offer window. Now the splash goes straight on, and the
/// home screen reads the request feed at once.
class AlertLaunch {
  static bool _pending = false;

  /// Bumped each time the alert is tapped while the app is running; the home
  /// screen polls the feed on each bump.
  static final ValueNotifier<int> taps = ValueNotifier(0);

  /// Reads (once) whether this launch came from the alert, and listens for
  /// taps on it from now on.
  static Future<void> init() async {
    DeviceChannel.onAlertTapped = noteTap;
    DeviceChannel.listen();
    if (await DeviceChannel.takeAlertLaunch()) _pending = true;
  }

  /// The alert was tapped (the activity said so).
  static void noteTap() {
    _pending = true;
    taps.value++;
  }

  /// Whether a launch from the alert is still to be acted on.
  static bool get pending => _pending;

  /// True once per launch from the alert: the caller acts on it.
  static bool take() {
    final p = _pending;
    _pending = false;
    return p;
  }

  @visibleForTesting
  static void reset() {
    _pending = false;
    taps.value = 0;
  }
}
