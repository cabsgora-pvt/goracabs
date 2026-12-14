import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The SOS siren's sound: assets/sounds/siren.wav — an original, synthesized
// wail (500 → 1500 → 500 Hz in 3 s, made by a script, no recording) that
// loops without a click — played on repeat at full volume while the siren
// screen is open. It used to be SystemSound.play(alert), which is silent on
// Android and nearly so on iOS.
//
// On Android it plays on the alarm stream (heard when media volume is down,
// and through Do Not Disturb's alarm exception); on iOS the default playback
// session already sounds with the ring / silent switch on silent.
// ─────────────────────────────────────────────────────────────────────────────

/// Plays the siren on a loop.
abstract class SirenSound {
  /// Starts (or restarts) the loop.
  Future<void> start();

  /// Silences it.
  Future<void> stop();

  Future<void> dispose();
}

class _AudioSiren implements SirenSound {
  final _p = AudioPlayer();

  @override
  Future<void> start() async {
    await _p.setReleaseMode(ReleaseMode.loop);
    await _p.play(
      AssetSource(SirenKit.asset),
      volume: 1.0,
      // Android only: iOS has one audio session for the whole app.
      ctx: defaultTargetPlatform == TargetPlatform.android
          ? AudioContext(
              android: const AudioContextAndroid(
                usageType: AndroidUsageType.alarm,
                contentType: AndroidContentType.sonification,
                audioFocus: AndroidAudioFocus.gainTransient,
                stayAwake: true,
              ),
            )
          : null,
    );
  }

  @override
  Future<void> stop() => _p.stop();

  @override
  Future<void> dispose() => _p.dispose();
}

/// Where the siren's sound comes from. Tests replace it.
class SirenKit {
  SirenKit._();

  /// The loop, under assets/ (AssetSource adds that prefix).
  static const asset = 'sounds/siren.wav';

  static SirenSound Function() create = _AudioSiren.new;

  static void reset() => create = _AudioSiren.new;
}
