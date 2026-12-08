import 'dart:async';
import 'package:flutter/material.dart';
import '../../../l10n/l10n.dart';
import '../../../core/constants/app_colors.dart';
import '../../../services/driver_api_service.dart';
import '../../../utils/call_util.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../widgets/chat_location.dart';
import '../widgets/chat_ui.dart';

// In-ride chat between the driver and the rider. Polls every 3 s.
//
//   ← Manjeet                                  (📞)
//   ……messages……
//                          ┌ ⚡ Quick chat    ⌄ ┐
//                          │ On my way, ple… ➤ │
//                          └────────────────────┘
//   ( Type a message…        )  (➤)  (🎤)
//
// Text, ready-made quick replies, voice messages (tap the mic, speak, send:
// at most 60 s; the rider plays it in their chat), and the rider's live
// location: a map card with when it last moved and Navigate
// (widgets/chat_location.dart).
class RideChatPage extends StatefulWidget {
  final String rideId;
  final String otherName; // rider's name
  /// The rider's phone for the call button in the bar; none, no button.
  final String phone;
  const RideChatPage({super.key, required this.rideId, this.otherName = 'Rider', this.phone = ''});
  @override
  State<RideChatPage> createState() => _RideChatPageState();
}

class _RideChatPageState extends State<RideChatPage> with WidgetsBindingObserver {
  // Sent as shown: in the driver's language.
  static const quickReplies = [
    'Is your pickup as per the map?',
    "On my way, please don't cancel",
    "I'll be there soon, please wait",
    'Heavy traffic on my way 🚦',
    'Running a bit late, please wait ⏳',
    'I have arrived',
  ];

  final _controller = TextEditingController();
  final _scroll = ScrollController();
  late final _audio = ChatAudioController(fetch: DriverApiService.rideVoiceBytes);
  List<Map<String, dynamic>> _messages = [];
  Timer? _poll;
  bool _sending = false;
  // One read at a time: on a slow link the 3 s timer used to stack requests.
  bool _loading = false;
  // The quick-chat card: open while the chat is empty, folded once there are
  // messages, unless the driver opened or closed it themselves.
  bool? _quickOpen;

  // Recording a voice message.
  ChatRecorder? _recorder;
  bool _recording = false;
  DateTime _recordStart = DateTime.now();
  Timer? _recordTick;

  Duration get _recordElapsed => ChatVoiceKit.now().difference(_recordStart);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller.addListener(_onText);
    _load();
    _startPoll();
  }

  void _onText() => setState(() {});

  void _startPoll() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _load());
  }

  /// True while the 3 s poll is stopped (app in the background).
  @visibleForTesting
  bool get pollPaused => _poll == null;

  // Nobody reads a chat in the background: stop, and catch up on return. A
  // recording in progress is thrown away (the microphone is not ours then).
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _poll?.cancel();
      _poll = null;
      if (_recording) _cancelVoice();
      _audio.stopAll();
    } else if (state == AppLifecycleState.resumed && mounted && _poll == null) {
      _load();
      _startPoll();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _recordTick?.cancel();
    if (_recording) _recorder?.cancel();
    _recorder?.dispose();
    _audio.dispose();
    _controller.removeListener(_onText);
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _listOf(Map<String, dynamic> res) =>
      ((res['messages'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final res = await DriverApiService.getRideMessages(widget.rideId);
      final list = _listOf(res);
      if (!mounted) return;
      // A message still on its way stays on screen until the server has it.
      final pending = _messages.where((m) => m['createdAt'] == '').toList();
      final grew = list.length != _messages.length - pending.length;
      if (res['error'] == null) setState(() => _messages = [...list, ...pending]);
      if (grew) _scrollToEnd();
    } catch (_) {
    } finally {
      _loading = false;
    }
  }

  // The list is upside down (newest at the bottom, next to the input), so
  // "the end" is offset 0.
  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    });
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), backgroundColor: AppColors.red));
  }

  Future<void> _send(String text) async {
    final t = text.trim();
    if (t.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      // optimistic
      _messages = [..._messages, {'sender': 'driver', 'text': t, 'createdAt': ''}];
    });
    _controller.clear();
    _scrollToEnd();
    try {
      final res = await DriverApiService.sendRideMessage(widget.rideId, t);
      final list = _listOf(res);
      if (mounted && list.isNotEmpty) setState(() => _messages = list);
      if (mounted && res['error'] != null) {
        // Not sent: take the optimistic bubble back and say why.
        setState(() => _messages = _messages.where((m) => !(m['createdAt'] == '' && m['text'] == t)).toList());
        _say(chatSendError(res));
      }
    } catch (_) {}
    if (mounted) setState(() => _sending = false);
  }

  // ── Voice ──

  Future<void> _startVoice() async {
    if (_recording) return;
    final rec = _recorder ??= ChatVoiceKit.recorder();
    try {
      if (!await rec.hasPermission()) {
        _say('Allow the microphone to send a voice message.'.tr);
        return;
      }
      await _audio.stopAll();
      await rec.start(await ChatVoiceKit.newRecordingPath());
    } catch (_) {
      _say('Could not record. Please try again.'.tr);
      return;
    }
    if (!mounted) {
      rec.cancel();
      return;
    }
    FocusScope.of(context).unfocus();
    _recordStart = ChatVoiceKit.now();
    setState(() => _recording = true);
    _recordTick = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted) return;
      // A minute at most: then it goes by itself.
      if (_recordElapsed >= kVoiceMax) {
        _sendVoice();
      } else {
        setState(() {});
      }
    });
  }

  void _stopClock() {
    _recordTick?.cancel();
    _recordTick = null;
  }

  Future<void> _cancelVoice() async {
    if (!_recording) return;
    _stopClock();
    setState(() => _recording = false);
    try {
      await _recorder?.cancel();
    } catch (_) {}
  }

  Future<void> _sendVoice() async {
    if (!_recording) return;
    _stopClock();
    final length = _recordElapsed > kVoiceMax ? kVoiceMax : _recordElapsed;
    setState(() => _recording = false);
    String? path;
    try {
      path = await _recorder?.stop();
    } catch (_) {}
    if (path == null) {
      _say('Could not record. Please try again.'.tr);
      return;
    }
    if (length < kVoiceMin) {
      ChatVoiceKit.deleteFile(path);
      _say('Voice message too short'.tr);
      return;
    }
    final List<int> bytes;
    try {
      bytes = await ChatVoiceKit.readFile(path);
    } catch (_) {
      _say('Could not record. Please try again.'.tr);
      return;
    }
    final pending = <String, dynamic>{
      'sender': 'driver', 'kind': 'voice', 'sending': true, 'durationMs': length.inMilliseconds, 'createdAt': '',
    };
    if (!mounted) return;
    setState(() => _messages = [..._messages, pending]);
    _scrollToEnd();
    final res = await DriverApiService.sendRideVoice(widget.rideId, bytes, length.inMilliseconds);
    ChatVoiceKit.deleteFile(path);
    if (!mounted) return;
    final list = _listOf(res);
    setState(() {
      _messages = res['error'] == null && list.isNotEmpty ? list : _messages.where((m) => !identical(m, pending)).toList();
    });
    if (res['error'] != null) _say(chatSendError(res));
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.otherName == 'Rider' ? 'Rider'.tr : widget.otherName;
    final quickOpen = _quickOpen ?? _messages.isEmpty;
    // Newest first: the list runs from the bottom up.
    final items = _messages.reversed.toList();
    return Scaffold(
      backgroundColor: Cap.bg,
      appBar: AppBar(
        backgroundColor: Cap.surface,
        foregroundColor: Cap.ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 0,
        bottom: PreferredSize(preferredSize: const Size.fromHeight(1), child: Container(height: 1, color: Cap.divider)),
        // The default name is ours to translate; a real rider's name is not.
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 17, weight: FontWeight.w600)),
        actions: [
          if (widget.phone.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: ChatRoundButton(
                key: const ValueKey('chat-call'),
                icon: Icons.call_rounded,
                color: Cap.tile,
                iconColor: Cap.ink,
                side: BorderSide(color: Cap.divider),
                size: 42,
                tooltip: 'Call {name}'.trf({'name': name}),
                onTap: () => dialPhone(widget.phone, context: context),
              ),
            ),
        ],
      ),
      body: Column(children: [
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            reverse: true,
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            itemCount: items.length + 1,
            itemBuilder: (_, i) => i == 0
                ? QuickChatCard(
                    replies: quickReplies,
                    open: quickOpen,
                    onToggle: () => setState(() => _quickOpen = !quickOpen),
                    onSend: _send,
                  )
                : _bubble(items[i - 1]),
          ),
        ),
        _recording ? _recordBar() : _inputBar(),
      ]),
    );
  }

  Widget _inputBar() {
    final accent = Cap.accent;
    final dark = AppColors.dark;
    final canSend = _controller.text.trim().isNotEmpty && !_sending;
    return Container(
      color: Cap.surface,
      padding: EdgeInsets.fromLTRB(12, 8, 12, MediaQuery.of(context).padding.bottom + 10),
      child: Row(children: [
        Expanded(
          child: TextField(
            key: const ValueKey('chat-input'),
            controller: _controller,
            textInputAction: TextInputAction.send,
            onSubmitted: _send,
            minLines: 1,
            maxLines: 4,
            decoration: InputDecoration(
              hintText: 'Type a message…'.tr,
              hintStyle: TextStyle(color: Cap.muted),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(28),
                  borderSide: BorderSide(color: dark ? Colors.white24 : const Color(0xFFCBD2DA))),
              focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide(color: accent, width: 1.5)),
            ),
          ),
        ),
        const SizedBox(width: 10),
        ChatRoundButton(
          key: const ValueKey('chat-send'),
          icon: Icons.send_rounded,
          color: canSend ? accent : (dark ? Colors.white24 : const Color(0xFFD1D5DB)),
          iconColor: Colors.white,
          tooltip: 'Send'.tr,
          onTap: canSend ? () => _send(_controller.text) : null,
        ),
        const SizedBox(width: 10),
        ChatRoundButton(
          key: const ValueKey('chat-mic'),
          icon: Icons.mic_rounded,
          color: accent.withValues(alpha: dark ? 0.22 : 0.10),
          iconColor: dark ? Colors.white : accent,
          tooltip: 'Record a voice message'.tr,
          onTap: _startVoice,
        ),
      ]),
    );
  }

  /// While recording: throw it away, how long so far, send.
  Widget _recordBar() {
    final accent = Cap.accent;
    final dark = AppColors.dark;
    final elapsed = _recordElapsed;
    final blink = elapsed.inMilliseconds ~/ 500 % 2 == 0;
    return Container(
      key: const ValueKey('voice-recording'),
      color: Cap.surface,
      padding: EdgeInsets.fromLTRB(12, 8, 12, MediaQuery.of(context).padding.bottom + 10),
      child: Row(children: [
        Expanded(
          child: Container(
            height: 50,
            padding: const EdgeInsets.only(left: 4, right: 16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: dark ? Colors.white24 : const Color(0xFFCBD2DA)),
            ),
            child: Row(children: [
              IconButton(
                key: const ValueKey('voice-cancel'),
                tooltip: 'Cancel recording'.tr,
                icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFFDC2626)),
                onPressed: _cancelVoice,
              ),
              AnimatedOpacity(
                opacity: blink ? 1 : 0.25,
                duration: const Duration(milliseconds: 200),
                child: Container(width: 10, height: 10, decoration: const BoxDecoration(color: Color(0xFFDC2626), shape: BoxShape.circle)),
              ),
              const SizedBox(width: 8),
              Text(chatClock(elapsed), style: Cap.body(size: 15, weight: FontWeight.w700)),
              const SizedBox(width: 10),
              Expanded(
                child: Text('Recording…'.tr,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.body(size: 13.5, weight: FontWeight.w500, color: Cap.muted)),
              ),
              Text(chatClock(kVoiceMax), style: Cap.body(size: 12, weight: FontWeight.w500, color: Cap.muted)),
            ]),
          ),
        ),
        const SizedBox(width: 10),
        ChatRoundButton(
          key: const ValueKey('voice-send'),
          icon: Icons.send_rounded,
          color: accent,
          iconColor: Colors.white,
          tooltip: 'Send voice message'.tr,
          onTap: _sendVoice,
        ),
      ]),
    );
  }

  Widget _bubble(Map<String, dynamic> m) {
    final mine = m['sender'] == 'driver';
    final accent = Cap.accent;
    final voice = isVoiceMessage(m);
    final place = isLocationMessage(m);
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: place ? const EdgeInsets.all(6) : EdgeInsets.symmetric(horizontal: voice ? 10 : 14, vertical: 10),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * (place ? 0.85 : 0.75)),
        decoration: BoxDecoration(
          color: mine ? accent : Cap.surface,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(mine ? 16 : 4),
            bottomRight: Radius.circular(mine ? 4 : 16),
          ),
          border: mine ? null : Border.all(color: Cap.divider),
        ),
        child: place
            // Its own time: "Live · updated …".
            ? LocationBubble(message: m, riderName: widget.otherName == 'Rider' ? 'Rider'.tr : widget.otherName)
            : _timed(
                m,
                mine,
                voice
                    ? VoiceBubble(message: m, mine: mine, audio: _audio)
                    : Text(m['text']?.toString() ?? '',
                        style: TextStyle(color: mine ? Colors.white : Cap.ink, fontSize: 14.5, height: 1.3)),
              ),
      ),
    );
  }

  /// [body] with the time it was sent under it ("10:42 AM"); none while it
  /// is still on its way.
  Widget _timed(Map<String, dynamic> m, bool mine, Widget body) {
    final at = chatTime(m['createdAt']);
    if (at.isEmpty) return body;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        body,
        const SizedBox(height: 3),
        Text(at,
            key: const ValueKey('msg-time'),
            style: TextStyle(color: mine ? Colors.white70 : Cap.muted, fontSize: 11, fontWeight: FontWeight.w500)),
      ],
    );
  }
}

/// Why a chat message was not sent. 429: the server allows 20 messages a
/// minute per sender.
String chatSendError(Map<String, dynamic> res) {
  final code = res['code'];
  if (code == 'CHAT_CLOSED') return 'Chat is closed for this ride.'.tr;
  if (res['_status'] == 429 || code == 'RATE_LIMITED') {
    return 'You are sending messages too fast. Wait a moment and try again.'.tr;
  }
  if (code == 'VOICE_TOO_SHORT') return 'Voice message too short'.tr;
  if (code == 'VOICE_TOO_LONG' || code == 'VOICE_TOO_LARGE') return 'Voice message is too long (60 seconds at most)'.tr;
  if (res['offline'] == true) return 'No connection — message not sent.'.tr;
  return (res['error'] ?? 'Message not sent'.tr).toString();
}
