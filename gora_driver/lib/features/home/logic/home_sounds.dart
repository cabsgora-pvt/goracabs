import 'dart:async';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

/// The short chimes for going online and offline (assets/sounds/).
///
/// Played once the change actually happened (the server put the driver
/// online / took them offline), from wherever on home it was done. Ducks
/// other audio (music, navigation voice) instead of stopping it.
class HomeSounds {
  HomeSounds._();

  static const online = 'sounds/go_online.wav';
  static const offline = 'sounds/go_offline.wav';

  /// What [play] runs. Tests replace it — the real one talks to the phone's
  /// audio player.
  @visibleForTesting
  static Future<void> Function(String asset) playImpl = _play;

  static AudioPlayer? _player;

  /// Plays [asset]; never throws, and a phone without audio just stays quiet.
  static Future<void> play(String asset) async {
    try {
      await playImpl(asset);
    } catch (_) {}
  }

  static Future<void> playOnline() => play(online);
  static Future<void> playOffline() => play(offline);

  static Future<void> _play(String asset) {
    final done = Completer<void>();
    void finish() {
      if (!done.isCompleted) done.complete();
    }
    // The player reports some failures (no audio plugin, a busy device) on
    // its own futures, not on play(); this zone keeps them from surfacing as
    // uncaught errors.
    runZonedGuarded(() async {
      final p = _player ??= AudioPlayer()..setReleaseMode(ReleaseMode.stop);
      await p.stop();
      await p.play(
        AssetSource(asset),
        ctx: AudioContextConfig(focus: AudioContextConfigFocus.duckOthers).build(),
      );
      finish();
    }, (_, __) => finish());
    return done.future;
  }
}
