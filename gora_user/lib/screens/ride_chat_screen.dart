import 'dart:async';
import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/api_service.dart';
import '../services/live_location_share.dart';
import '../utils/call_util.dart';
import '../utils/chat_block.dart';
import '../widgets/premium.dart';
import '../widgets/ride_ui/chat_location.dart';
import '../widgets/ride_ui/chat_ui.dart';
import '../widgets/ride_ui/ride_tokens.dart';

// In-ride chat between the rider and the assigned driver. Polls every 3 s.
//
//   ← Ramesh                                   (📞)
//   ……messages……
//                          ┌ ⚡ Quick chat    ⌄ ┐
//                          │ I'm at the pickup ➤│
//                          └────────────────────┘
//   ● Sharing live location with Ramesh       Stop   (while sharing)
//   ( Type a message…     📍 )  (➤)  (🎤)
//
// Text, ready-made quick replies, voice messages (tap the mic, speak, send:
// at most 60 s; the driver plays it in their chat), and the rider's live
// location (the 📍: the driver sees it on a map until pickup, so a driver at
// the wrong place can find them — services/live_location_share.dart).
//
// The ⋮ menu: "Report" (a reason and an optional note to Gora: POST
// /rides/{id}/report-issue, kind chat_report — it never cancels the ride) and
// "Block messages" (this phone only, this ride only: the driver's messages
// are hidden and no longer counted on the ride screen's chat badge, with a
// banner to unblock — utils/chat_block.dart).
class RideChatScreen extends StatefulWidget {
  final String rideId;
  final String otherName; // driver's name
  /// The driver's phone for the call button in the bar; none, no button.
  final String phone;
  const RideChatScreen({super.key, required this.rideId, this.otherName = 'Driver', this.phone = ''});

  /// The rides whose chat is on screen now: a driver's message pushed while
  /// it is needs no banner (PushService.showForeground).
  static final Set<String> open = {};

  @override
  State<RideChatScreen> createState() => _RideChatScreenState();
}

class _RideChatScreenState extends State<RideChatScreen> with WidgetsBindingObserver {
  static const _quickReplies = [
    "I'm at the pickup point",
    "Please wait 2 minutes",
    "Where are you?",
    "Coming in a moment",
    "Please call me",
    "Okay, thank you",
  ];

  final _controller = TextEditingController();
  final _scroll = ScrollController();
  late final _audio = ChatAudioController(fetch: ApiService.rideVoiceBytes);
  List<Map<String, dynamic>> _messages = [];
  Timer? _poll;
  bool _sending = false;
  bool _locBusy = false;
  // One read at a time: on a slow link the 3 s timer used to stack requests.
  bool _loading = false;
  // The quick-chat card: open while the chat is empty, folded once there are
  // messages, unless the rider opened or closed it themselves.
  bool? _quickOpen;
  // The rider blocked the driver's messages for this ride (on this phone).
  bool _blocked = false;
  bool _reporting = false;

  // Recording a voice message.
  ChatRecorder? _recorder;
  bool _recording = false;
  DateTime _recordStart = DateTime.now();
  Timer? _recordTick;

  Duration get _recordElapsed => ChatVoiceKit.now().difference(_recordStart);

  @override
  void initState() {
    super.initState();
    RideChatScreen.open.add(widget.rideId);
    WidgetsBinding.instance.addObserver(this);
    _controller.addListener(_onText);
    ChatBlockStore.isBlocked(widget.rideId).then((b) {
      if (mounted && b != _blocked) setState(() => _blocked = b);
    });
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
    RideChatScreen.open.remove(widget.rideId);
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
      final res = await ApiService.getRideMessages(widget.rideId);
      final list = _listOf(res);
      if (!mounted) return;
      // A message still on its way stays on screen until the server has it,
      // and so does one that did not go.
      final pending = _stillUnsent(list);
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

  /// Why a message did not go, in the rider's words.
  String _sendError(Map<String, dynamic> res) {
    final code = res['code'];
    if (code == 'CHAT_CLOSED') return 'Chat is closed — it is open only while your ride is live.'.tr;
    // 429: a burst of messages. Not a fault — wait and send again.
    if (code == 'RATE_LIMITED' || res['httpStatus'] == 429) {
      return 'You are sending messages too fast. Please wait a moment and try again.'.tr;
    }
    if (code == 'LOCATION_CLOSED') return 'Live location is for the pickup only — your ride has started.'.tr;
    if (code == 'VOICE_TOO_SHORT') return 'Voice message too short'.tr;
    if (code == 'VOICE_TOO_LONG' || code == 'VOICE_TOO_LARGE') return 'Voice message is too long (60 seconds at most)'.tr;
    if (res['offline'] == true) return 'No connection — message not sent.'.tr;
    return 'Message not sent: {error}'.trf({'error': res['error']});
  }

  /// The rider's own messages with text [t] the server already has.
  static int _serverCopies(List<Map<String, dynamic>> list, Object? t) =>
      list.where((m) => m['sender'] == 'user' && m['text'] == t && m['createdAt'] != '').length;

  /// The bubbles of ours the server does not have yet: on their way, or not
  /// sent. A "not sent" one that turns up in [server] after all (the answer
  /// was lost, not the message) is dropped, so it does not show twice.
  List<Map<String, dynamic>> _stillUnsent(List<Map<String, dynamic>> server) => _messages.where((m) {
        if (m['createdAt'] != '') return false;
        if (m['failed'] != true) return true;
        return _serverCopies(server, m['text']) <= ((m['copiesBefore'] as int?) ?? 0);
      }).toList();

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  /// Sends [text]. [again]: the "not sent" bubble being retried, replaced by
  /// this attempt's.
  Future<void> _send(String text, {Map<String, dynamic>? again}) async {
    final t = text.trim();
    if (t.isEmpty || _sending) return;
    // optimistic — with how many copies of this text the server had before,
    // so a lost answer can be told from a lost message later.
    final bubble = <String, dynamic>{
      'sender': 'user', 'text': t, 'createdAt': '', 'copiesBefore': _serverCopies(_messages, t),
    };
    setState(() {
      _sending = true;
      _messages = [..._messages.where((m) => !identical(m, again)), bubble];
    });
    if (again == null) _controller.clear();
    _scrollToEnd();
    try {
      final res = await ApiService.sendRideMessage(widget.rideId, t);
      final list = _listOf(res);
      if (mounted && list.isNotEmpty) {
        setState(() => _messages = [...list, ..._stillUnsent(list).where((m) => m['failed'] == true)]);
      }
      if (mounted && res['error'] != null) {
        // Not sent: take the optimistic bubble back and say why. Chat is open
        // only while the ride is live (409 CHAT_CLOSED otherwise).
        setState(() => _messages = _messages.where((m) => !identical(m, bubble)).toList());
        _say(_sendError(res));
      }
    } catch (_) {
      // No answer (offline, timed out). The bubble used to sit there as if
      // on its way, forever. It stays, marked "Not sent · Tap to retry".
      if (mounted) setState(() => bubble['failed'] = true);
    }
    if (mounted) setState(() => _sending = false);
  }

  // ── Live location ──

  String get _driverName => widget.otherName == 'Driver' ? 'Driver'.tr : widget.otherName;

  /// The 📍: share, or (while sharing) stop.
  Future<void> _onLocation() async {
    FocusScope.of(context).unfocus();
    final s = LiveLocationShare.current.value;
    final go = await showShareLocationSheet(
      context,
      driverName: _driverName,
      sharing: s != null && s.rideId == widget.rideId ? s : null,
    );
    if (!mounted || go == null) return;
    go ? await _shareLocation() : await _stopLocation();
  }

  Future<void> _shareLocation() async {
    if (_locBusy) return;
    setState(() => _locBusy = true);
    final res = await LiveLocationShare.start(widget.rideId);
    if (!mounted) return;
    setState(() => _locBusy = false);
    if (res['noFix'] == true) return _say('Turn on location to share where you are.'.tr);
    if (res['error'] != null) return _say(_sendError(res));
    final list = _listOf(res);
    if (list.isNotEmpty) setState(() => _messages = list);
    _scrollToEnd();
  }

  Future<void> _stopLocation() async {
    final res = await LiveLocationShare.stop();
    if (!mounted) return;
    final list = _listOf(res);
    if (res['error'] == null && list.isNotEmpty) {
      setState(() => _messages = list);
    } else {
      _load();
    }
  }

  // ── Voice ──

  Future<void> _startVoice() async {
    if (_recording) return;
    final rec = _recorder ??= ChatVoiceKit.recorder();
    try {
      if (!await rec.hasPermission()) {
        // Refused for good, Android asks no more: the snack bar alone left
        // the rider no way to turn it back on. Settings is one tap away.
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
            key: const ValueKey('mic-denied'),
            content: Text('Allow the microphone to send a voice message.'.tr),
            duration: const Duration(seconds: 8),
            persist: false,
            action: SnackBarAction(
              label: 'Open settings'.tr,
              onPressed: () => ChatVoiceKit.openSettings(),
            ),
          ));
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
      'sender': 'user', 'kind': 'voice', 'sending': true, 'durationMs': length.inMilliseconds, 'createdAt': '',
    };
    if (!mounted) return;
    setState(() => _messages = [..._messages, pending]);
    _scrollToEnd();
    final res = await ApiService.sendRideVoice(widget.rideId, bytes, length.inMilliseconds);
    ChatVoiceKit.deleteFile(path);
    if (!mounted) return;
    final list = _listOf(res);
    setState(() {
      _messages = res['error'] == null && list.isNotEmpty ? list : _messages.where((m) => !identical(m, pending)).toList();
    });
    if (res['error'] != null) _say(_sendError(res));
  }

  // ── Report / block ──

  Future<void> _setBlocked(bool block) async {
    if (block) {
      await ChatBlockStore.block(widget.rideId);
    } else {
      await ChatBlockStore.unblock(widget.rideId);
    }
    if (!mounted) return;
    setState(() => _blocked = block);
    _say(block ? 'Messages from {name} are hidden for this trip.'.trf({'name': _driverName}) : 'Messages unblocked'.tr);
  }

  /// Report: a reason and an optional note, sent to Gora for review. Once
  /// it went, the rider is offered to block the driver's messages too.
  Future<void> _report() async {
    if (_reporting) return;
    FocusScope.of(context).unfocus();
    final r = await showChatReportSheet(context);
    if (r == null || !mounted) return;
    setState(() => _reporting = true);
    Map<String, dynamic> res;
    try {
      res = await ApiService.reportChat(widget.rideId, note: chatReportNote(r.reason, r.note));
    } catch (_) {
      res = {'offline': true};
    }
    if (!mounted) return;
    setState(() => _reporting = false);
    if (res['success'] == true) {
      if (_blocked) return _say('Thanks. Gora will review this chat.'.tr);
      final block = await showDialog<bool>(
        context: context,
        builder: (dctx) => AlertDialog(
          title: Text('Thanks. Gora will review this chat.'.tr),
          content: Text('Also block messages from {name} for this trip?'.trf({'name': _driverName})),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dctx, false), child: Text('Not now'.tr)),
            TextButton(
              key: const ValueKey('chat-report-block'),
              onPressed: () => Navigator.pop(dctx, true),
              child: Text('Block'.tr),
            ),
          ],
        ),
      );
      if (block == true && mounted) await _setBlocked(true);
      return;
    }
    if (res['code'] == 'REPORT_LIMIT') {
      return _say('You have already reported this chat. Gora will review it.'.tr);
    }
    if (res['httpStatus'] == 429) return _say('Too many reports. Please try again later.'.tr);
    if (res['offline'] == true) return _say('No connection — report not sent.'.tr);
    _say('Could not send the report. Please try again.'.tr);
  }

  void _onMenu(String v) {
    if (v == 'report') {
      _report();
    } else if (v == 'block') {
      _setBlocked(true);
    } else if (v == 'unblock') {
      _setBlocked(false);
    }
  }

  /// "You blocked messages from this driver for this trip" · Unblock.
  Widget _blockedBanner() => Container(
        key: const ValueKey('chat-blocked-banner'),
        width: double.infinity,
        color: RideUi.tile(context),
        padding: const EdgeInsets.fromLTRB(16, 6, 6, 6),
        child: Row(children: [
          Icon(Icons.block_rounded, size: 18, color: RideUi.muted(context)),
          const SizedBox(width: 10),
          Expanded(
            child: Text('You blocked messages from this driver for this trip'.tr,
                style: RideUi.body(context, size: 13, weight: FontWeight.w600)),
          ),
          TextButton(
            key: const ValueKey('chat-unblock'),
            onPressed: () => _setBlocked(false),
            child: Text('Unblock'.tr),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final name = _driverName;
    // A blocked chat hides the driver's messages; the rider's own stay.
    final shown = _blocked ? _messages.where((m) => m['sender'] != 'driver').toList() : _messages;
    final quickOpen = _quickOpen ?? shown.isEmpty;
    // Newest first: the list runs from the bottom up.
    final items = shown.reversed.toList();
    return Scaffold(
      backgroundColor: Premium.page(context),
      appBar: AppBar(
        backgroundColor: RideUi.surface(context),
        foregroundColor: RideUi.ink(context),
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 0,
        bottom: PreferredSize(preferredSize: const Size.fromHeight(1), child: Container(height: 1, color: RideUi.divider(context))),
        // The default name is ours to translate; a real driver's name is not.
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.body(context, size: 17, weight: FontWeight.w600)),
        actions: [
          if (widget.phone.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: ChatRoundButton(
                key: const ValueKey('chat-call'),
                icon: Icons.call_rounded,
                color: RideUi.tile(context),
                iconColor: RideUi.ink(context),
                side: BorderSide(color: RideUi.divider(context)),
                size: 42,
                tooltip: 'Call {name}'.trf({'name': name}),
                onTap: () => dialPhone(widget.phone, context: context),
              ),
            ),
          PopupMenuButton<String>(
            key: const ValueKey('chat-menu'),
            tooltip: 'More options'.tr,
            icon: Icon(Icons.more_vert_rounded, color: RideUi.ink(context)),
            enabled: !_reporting,
            onSelected: _onMenu,
            itemBuilder: (_) => [
              PopupMenuItem(
                key: const ValueKey('chat-menu-report'),
                value: 'report',
                child: Text('Report'.tr),
              ),
              PopupMenuItem(
                key: ValueKey(_blocked ? 'chat-menu-unblock' : 'chat-menu-block'),
                value: _blocked ? 'unblock' : 'block',
                child: Text(_blocked ? 'Unblock messages'.tr : 'Block messages'.tr),
              ),
            ],
          ),
        ],
      ),
      body: Column(children: [
        if (_blocked) _blockedBanner(),
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            reverse: true,
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            itemCount: items.length + 1,
            itemBuilder: (_, i) => i == 0
                ? QuickChatCard(
                    replies: _quickReplies,
                    open: quickOpen,
                    onToggle: () => setState(() => _quickOpen = !quickOpen),
                    onSend: _send,
                  )
                : _bubble(items[i - 1]),
          ),
        ),
        if (!_recording)
          ValueListenableBuilder<LiveShare?>(
            valueListenable: LiveLocationShare.current,
            builder: (_, s, _) => s != null && s.rideId == widget.rideId
                ? LiveShareBar(share: s, driverName: _driverName, onStop: _stopLocation)
                : const SizedBox.shrink(),
          ),
        _recording ? _recordBar() : _inputBar(),
      ]),
    );
  }

  Widget _inputBar() {
    final accent = RideUi.accent(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final canSend = _controller.text.trim().isNotEmpty && !_sending;
    return Container(
      color: RideUi.surface(context),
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
              hintStyle: TextStyle(color: RideUi.muted(context)),
              isDense: true,
              contentPadding: const EdgeInsets.fromLTRB(18, 14, 4, 14),
              suffixIcon: IconButton(
                key: const ValueKey('chat-location'),
                tooltip: 'Share live location'.tr,
                icon: _locBusy
                    ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: accent))
                    : Icon(Icons.location_on_outlined, color: dark ? Colors.white70 : accent),
                onPressed: _locBusy ? null : _onLocation,
              ),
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
    final accent = RideUi.accent(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final elapsed = _recordElapsed;
    final blink = elapsed.inMilliseconds ~/ 500 % 2 == 0;
    return Container(
      key: const ValueKey('voice-recording'),
      color: RideUi.surface(context),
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
              Text(chatClock(elapsed), style: RideUi.body(context, size: 15, weight: FontWeight.w700)),
              const SizedBox(width: 10),
              Expanded(
                child: Text('Recording…'.tr,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 13.5)),
              ),
              Text(chatClock(kVoiceMax), style: RideUi.caption(context, size: 12)),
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
    final bubble = _bubbleBody(m);
    if (m['failed'] != true) return bubble;
    // Did not go: tap to send it again.
    return GestureDetector(
      key: const ValueKey('msg-not-sent'),
      behavior: HitTestBehavior.opaque,
      onTap: () => _send((m['text'] ?? '').toString(), again: m),
      child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Opacity(opacity: 0.6, child: bubble),
        Padding(
          padding: const EdgeInsets.only(bottom: 4, right: 2),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline_rounded, size: 14, color: Color(0xFFDC2626)),
            const SizedBox(width: 4),
            Text('Not sent · Tap to retry'.tr,
                style: const TextStyle(color: Color(0xFFDC2626), fontSize: 12, fontWeight: FontWeight.w600)),
          ]),
        ),
      ]),
    );
  }

  Widget _bubbleBody(Map<String, dynamic> m) {
    final mine = m['sender'] == 'user';
    final accent = RideUi.accent(context);
    final voice = isVoiceMessage(m);
    final place = isLocationMessage(m);
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: EdgeInsets.symmetric(horizontal: voice || place ? 10 : 14, vertical: 10),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.75),
        decoration: BoxDecoration(
          color: mine ? accent : RideUi.surface(context),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: Radius.circular(mine ? 16 : 4),
            bottomRight: Radius.circular(mine ? 4 : 16),
          ),
          border: mine ? null : Border.all(color: RideUi.divider(context)),
        ),
        child: place
            // Its own time: "Live · updated …".
            ? LocationBubble(message: m, mine: mine)
            : _timed(
                m,
                mine,
                voice
                    ? VoiceBubble(message: m, mine: mine, audio: _audio)
                    : Text(m['text']?.toString() ?? '',
                        style: TextStyle(color: mine ? Colors.white : RideUi.ink(context), fontSize: 14.5, height: 1.3)),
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
            style: TextStyle(color: mine ? Colors.white70 : RideUi.muted(context), fontSize: 11, fontWeight: FontWeight.w500)),
      ],
    );
  }
}

/// The reasons a rider can report the driver's chat for: the English word
/// that goes to Gora (in the note) and what the sheet shows.
const kChatReportReasons = <(String, String)>[
  ('Abusive', 'Abusive or offensive messages'),
  ('Harassment', 'Harassment'),
  ('Spam', 'Spam'),
  ('Other', 'Something else'),
];

/// The note sent with a chat report: the reason, then what the rider wrote
/// ("Harassment — keeps calling me"), at most 500 characters.
String chatReportNote(String reason, String note) {
  final n = note.trim();
  final s = n.isEmpty ? reason : '$reason — $n';
  return s.length > 500 ? s.substring(0, 500) : s;
}

/// The "Report" sheet: one reason (required) and an optional note. Null when
/// the rider backs out.
Future<({String reason, String note})?> showChatReportSheet(BuildContext context) {
  return showModalBottomSheet<({String reason, String note})>(
    context: context,
    isScrollControlled: true,
    backgroundColor: RideUi.surface(context),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (_) => const _ChatReportSheet(),
  );
}

class _ChatReportSheet extends StatefulWidget {
  const _ChatReportSheet();
  @override
  State<_ChatReportSheet> createState() => _ChatReportSheetState();
}

class _ChatReportSheetState extends State<_ChatReportSheet> {
  String? _reason;
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = RideUi.accent(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 12 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Report this chat'.tr, style: RideUi.title(context, size: 18)),
            const SizedBox(height: 4),
            Text('Gora\'s team will review the messages. Your ride is not cancelled.'.tr,
                style: RideUi.caption(context, size: 13)),
            const SizedBox(height: 8),
            for (final (key, label) in kChatReportReasons)
              InkWell(
                key: ValueKey('chat-report-$key'),
                borderRadius: BorderRadius.circular(10),
                onTap: () => setState(() => _reason = key),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 4),
                  child: Row(children: [
                    Icon(_reason == key ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                        size: 22, color: _reason == key ? accent : RideUi.muted(context)),
                    const SizedBox(width: 12),
                    Expanded(child: Text(label.tr, style: RideUi.body(context, size: 14.5, weight: FontWeight.w600))),
                  ]),
                ),
              ),
            const SizedBox(height: 6),
            TextField(
              key: const ValueKey('chat-report-note'),
              controller: _note,
              minLines: 2,
              maxLines: 4,
              maxLength: 400,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(hintText: 'Add details (optional)'.tr),
            ),
            const SizedBox(height: 8),
            ElevatedButton(
              key: const ValueKey('chat-report-send'),
              onPressed: _reason == null ? null : () => Navigator.pop(context, (reason: _reason!, note: _note.text)),
              style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
              child: Text('Send report'.tr),
            ),
          ]),
        ),
      ),
    );
  }
}
