import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../../l10n/l10n.dart';
import 'ride_tokens.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Pieces of the in-ride chat (screens/ride_chat_screen.dart): the "Quick chat"
// card of ready messages, the voice-message bubble, and the recorder / player
// behind the mic. The device parts sit behind [ChatVoiceKit] so tests can
// stand in for the microphone, the speaker and the disk.
// ─────────────────────────────────────────────────────────────────────────────

/// The longest voice message (the server refuses longer ones).
const kVoiceMax = Duration(seconds: 60);

/// Shorter than this is a slip of the finger, not a message.
const kVoiceMin = Duration(seconds: 1);

/// "0:07", "1:00".
String chatClock(Duration d) {
  final s = d.inSeconds < 0 ? 0 : d.inSeconds;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

/// Is [m] (a chat message from the server) a voice message we can play?
bool isVoiceMessage(Map m) => m['kind'] == 'voice' && (m['audio'] is String || m['sending'] == true);

/// Records a voice message to a file.
abstract class ChatRecorder {
  Future<bool> hasPermission();
  Future<void> start(String path);
  /// Stops and returns the file, or null.
  Future<String?> stop();
  /// Stops and throws the recording away.
  Future<void> cancel();
  Future<void> dispose();
}

/// Plays one file at a time.
abstract class ChatPlayer {
  Stream<Duration> get onPosition;
  Stream<void> get onComplete;
  Future<void> playFile(String path);
  Future<void> pause();
  Future<void> resume();
  Future<void> stop();
  Future<void> dispose();
}

class _RecordChatRecorder implements ChatRecorder {
  final _r = AudioRecorder();
  @override
  Future<bool> hasPermission() => _r.hasPermission();
  // AAC in an .m4a — what the server accepts. Mono at 64 kbps: a minute is
  // about half a megabyte.
  @override
  Future<void> start(String path) => _r.start(
      const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 44100, numChannels: 1),
      path: path);
  @override
  Future<String?> stop() => _r.stop();
  @override
  Future<void> cancel() => _r.cancel();
  @override
  Future<void> dispose() => _r.dispose();
}

class _AudioChatPlayer implements ChatPlayer {
  final _p = AudioPlayer();
  @override
  Stream<Duration> get onPosition => _p.onPositionChanged;
  @override
  Stream<void> get onComplete => _p.onPlayerComplete;
  @override
  Future<void> playFile(String path) => _p.play(DeviceFileSource(path));
  @override
  Future<void> pause() => _p.pause();
  @override
  Future<void> resume() => _p.resume();
  @override
  Future<void> stop() => _p.stop();
  @override
  Future<void> dispose() => _p.dispose();
}

/// Where the chat's device parts come from. Tests replace them.
class ChatVoiceKit {
  /// The clock a recording is timed by.
  static DateTime Function() now = DateTime.now;
  static ChatRecorder Function() recorder = _RecordChatRecorder.new;
  static ChatPlayer Function() player = _AudioChatPlayer.new;
  /// A new file path for a recording.
  static Future<String> Function() newRecordingPath = () async =>
      '${(await getTemporaryDirectory()).path}/chat_${DateTime.now().millisecondsSinceEpoch}.m4a';
  static Future<List<int>> Function(String path) readFile = (p) => File(p).readAsBytes();
  /// Opens this app's page in the phone's Settings, where a microphone
  /// permission denied for good can be turned back on.
  static Future<bool> Function() openSettings = Geolocator.openAppSettings;
  static Future<void> Function(String path) deleteFile = (p) async {
    try {
      await File(p).delete();
    } catch (_) {}
  };
  /// Keeps a downloaded voice message on the phone while the chat is open;
  /// returns its path.
  static Future<String> Function(String name, List<int> bytes) keepDownload = (name, bytes) async {
    final f = File('${(await getTemporaryDirectory()).path}/voice_$name');
    await f.writeAsBytes(bytes, flush: true);
    return f.path;
  };

  static void reset() {
    now = DateTime.now;
    recorder = _RecordChatRecorder.new;
    player = _AudioChatPlayer.new;
    openSettings = Geolocator.openAppSettings;
  }
}

enum VoiceState { idle, loading, playing, paused, failed }

/// Plays the chat's voice messages, one at a time: downloads a message the
/// first time (with [fetch]), then plays it from the phone.
class ChatAudioController extends ChangeNotifier {
  ChatAudioController({required this.fetch});
  final Future<List<int>?> Function(String audio) fetch;

  ChatPlayer? _player;
  StreamSubscription<Duration>? _pos;
  StreamSubscription<void>? _done;
  final _local = <String, String>{};
  final _failed = <String>{};
  String? _current;
  VoiceState _state = VoiceState.idle;
  Duration position = Duration.zero;
  bool _disposed = false;

  VoiceState stateOf(String audio) =>
      audio == _current ? _state : (_failed.contains(audio) ? VoiceState.failed : VoiceState.idle);

  void _set(VoiceState s) {
    _state = s;
    if (!_disposed) notifyListeners();
  }

  ChatPlayer _ensure() {
    final p = _player ??= ChatVoiceKit.player();
    _pos ??= p.onPosition.listen((d) {
      position = d;
      if (!_disposed) notifyListeners();
    });
    _done ??= p.onComplete.listen((_) {
      position = Duration.zero;
      _current = null;
      _set(VoiceState.idle);
    });
    return p;
  }

  /// Play [audio]; pause it when it is playing; resume it when paused.
  Future<void> toggle(String audio) async {
    final p = _ensure();
    if (audio == _current) {
      if (_state == VoiceState.playing) {
        await p.pause();
        _set(VoiceState.paused);
        return;
      }
      if (_state == VoiceState.paused) {
        await p.resume();
        _set(VoiceState.playing);
        return;
      }
      if (_state == VoiceState.loading) return;
    }
    if (_current != null) await p.stop();
    _current = audio;
    position = Duration.zero;
    _failed.remove(audio);
    _set(VoiceState.loading);
    var path = _local[audio];
    if (path == null) {
      final bytes = await fetch(audio);
      if (_disposed || _current != audio) return;
      if (bytes == null) {
        _failed.add(audio);
        _current = null;
        _set(VoiceState.idle);
        return;
      }
      path = await ChatVoiceKit.keepDownload(audio.split('/').last, bytes);
      _local[audio] = path;
    }
    if (_disposed || _current != audio) return;
    try {
      await p.playFile(path);
      _set(VoiceState.playing);
    } catch (_) {
      _failed.add(audio);
      _current = null;
      _set(VoiceState.idle);
    }
  }

  /// Stops whatever plays (the screen is going away, or a recording starts).
  Future<void> stopAll() async {
    if (_current == null) return;
    _current = null;
    position = Duration.zero;
    await _player?.stop();
    _set(VoiceState.idle);
  }

  @override
  void dispose() {
    _disposed = true;
    _pos?.cancel();
    _done?.cancel();
    _player?.dispose();
    for (final p in _local.values) {
      ChatVoiceKit.deleteFile(p);
    }
    super.dispose();
  }
}

/// The "Quick chat" card: ready messages, each sent with one tap. The header
/// opens and closes it.
class QuickChatCard extends StatelessWidget {
  final List<String> replies;
  final bool open;
  final VoidCallback onToggle;
  final ValueChanged<String> onSend;
  const QuickChatCard({super.key, required this.replies, required this.open, required this.onToggle, required this.onSend});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final accent = RideUi.accent(context);
    final border = dark ? Colors.white24 : const Color(0xFFCBD2DA);
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: (MediaQuery.of(context).size.width * 0.8).clamp(240, 360)),
        child: Container(
          key: const ValueKey('quick-chat'),
          margin: const EdgeInsets.only(top: 8, bottom: 4),
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
          decoration: BoxDecoration(color: RideUi.tile(context), borderRadius: BorderRadius.circular(22)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            InkWell(
              key: const ValueKey('quick-chat-toggle'),
              borderRadius: BorderRadius.circular(12),
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [
                  Container(
                    width: 26,
                    height: 26,
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                          colors: [Color(0xFFFFB524), Color(0xFFF07F00)], begin: Alignment.topLeft, end: Alignment.bottomRight),
                      borderRadius: BorderRadius.only(
                          topLeft: Radius.circular(8), topRight: Radius.circular(8), bottomRight: Radius.circular(8), bottomLeft: Radius.circular(2)),
                    ),
                    child: const Icon(Icons.bolt_rounded, size: 18, color: Colors.white),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text('Quick chat'.tr, style: RideUi.body(context, size: 15, weight: FontWeight.w700))),
                  Icon(open ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded, color: RideUi.muted(context)),
                ]),
              ),
            ),
            if (open)
              for (final (i, r) in replies.indexed)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Material(
                    color: RideUi.surface(context),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: border)),
                    child: InkWell(
                      key: ValueKey('quick-$i'),
                      borderRadius: BorderRadius.circular(12),
                      // Sent as read: in the app's language.
                      onTap: () => onSend(r.tr),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
                        child: Row(children: [
                          Expanded(child: Text(r.tr, style: RideUi.body(context, size: 14, weight: FontWeight.w500))),
                          const SizedBox(width: 8),
                          Icon(Icons.send_rounded, size: 22, color: accent),
                        ]),
                      ),
                    ),
                  ),
                ),
          ]),
        ),
      ),
    );
  }
}

/// A voice message in the chat: play / pause, how far it has played, its length.
class VoiceBubble extends StatelessWidget {
  final Map<String, dynamic> message;
  final bool mine;
  final ChatAudioController audio;
  const VoiceBubble({super.key, required this.message, required this.mine, required this.audio});

  @override
  Widget build(BuildContext context) {
    final accent = RideUi.accent(context);
    final fg = mine ? Colors.white : RideUi.ink(context);
    final sending = message['sending'] == true;
    final url = (message['audio'] ?? '').toString();
    final length = Duration(milliseconds: (message['durationMs'] as num?)?.round() ?? 0);
    return ListenableBuilder(
      listenable: audio,
      builder: (context, _) {
        final state = url.isEmpty ? VoiceState.idle : audio.stateOf(url);
        final active = state == VoiceState.playing || state == VoiceState.paused;
        final progress = active && length.inMilliseconds > 0
            ? (audio.position.inMilliseconds / length.inMilliseconds).clamp(0.0, 1.0)
            : 0.0;
        final Widget button;
        if (sending || state == VoiceState.loading) {
          button = SizedBox(
            width: 34,
            height: 34,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: CircularProgressIndicator(strokeWidth: 2, color: mine ? Colors.white : accent),
            ),
          );
        } else {
          button = Material(
            color: mine ? Colors.white : accent,
            shape: const CircleBorder(),
            child: InkWell(
              key: ValueKey('voice-play-$url'),
              customBorder: const CircleBorder(),
              onTap: () => audio.toggle(url),
              child: SizedBox(
                width: 34,
                height: 34,
                child: Icon(state == VoiceState.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    size: 22, color: mine ? accent : Colors.white,
                    semanticLabel: state == VoiceState.playing ? 'Pause'.tr : 'Play'.tr),
              ),
            ),
          );
        }
        final caption = sending
            ? 'Sending…'.tr
            : state == VoiceState.failed
                ? "Can't play".tr
                : chatClock(active ? audio.position : length);
        return SizedBox(
          width: 210,
          child: Row(children: [
            button,
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 3,
                    color: mine ? Colors.white : accent,
                    backgroundColor: fg.withValues(alpha: 0.25),
                  ),
                ),
                const SizedBox(height: 6),
                Row(children: [
                  Icon(state == VoiceState.failed ? Icons.error_outline_rounded : Icons.mic_rounded,
                      size: 13, color: fg.withValues(alpha: 0.8)),
                  const SizedBox(width: 3),
                  Flexible(
                    child: Text(caption,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: fg.withValues(alpha: 0.85), fontWeight: FontWeight.w600)),
                  ),
                ]),
              ]),
            ),
          ]),
        );
      },
    );
  }
}

/// A round button of the chat's input row (send, mic, the call in the bar).
class ChatRoundButton extends StatelessWidget {
  final IconData icon;
  final Color color;
  final Color iconColor;
  final VoidCallback? onTap;
  final String tooltip;
  final double size;
  final BorderSide? side;
  const ChatRoundButton({
    super.key,
    required this.icon,
    required this.color,
    required this.iconColor,
    required this.onTap,
    required this.tooltip,
    this.size = 48,
    this.side,
  });

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tooltip,
        child: Material(
          color: color,
          shape: CircleBorder(side: side ?? BorderSide.none),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(width: size, height: size, child: Icon(icon, color: iconColor, size: size * 0.46)),
          ),
        ),
      );
}
