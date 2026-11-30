import 'dart:async';
import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/api_service.dart';
import '../widgets/premium.dart';
import '../widgets/ride_ui/ride_tokens.dart';

// In-ride chat between the rider and the assigned driver. Polls every 3s.
// Includes ready-made quick replies (like Ola/Rapido).
class RideChatScreen extends StatefulWidget {
  final String rideId;
  final String otherName; // driver's name
  const RideChatScreen({super.key, required this.rideId, this.otherName = 'Driver'});
  @override
  State<RideChatScreen> createState() => _RideChatScreenState();
}

class _RideChatScreenState extends State<RideChatScreen> with WidgetsBindingObserver {
  static const _brand = Color(0xFF0A3CC8);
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
  List<Map<String, dynamic>> _messages = [];
  Timer? _poll;
  bool _sending = false;
  // One read at a time: on a slow link the 3 s timer used to stack requests.
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    _startPoll();
  }

  void _startPoll() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _load());
  }

  /// True while the 3 s poll is stopped (app in the background).
  @visibleForTesting
  bool get pollPaused => _poll == null;

  // Nobody reads a chat in the background: stop, and catch up on return.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _poll?.cancel();
      _poll = null;
    } else if (state == AppLifecycleState.resumed && mounted && _poll == null) {
      _load();
      _startPoll();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final res = await ApiService.getRideMessages(widget.rideId);
      final list = ((res['messages'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      if (!mounted) return;
      final grew = list.length != _messages.length;
      setState(() => _messages = list);
      if (grew) _scrollToEnd();
    } catch (_) {
    } finally {
      _loading = false;
    }
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
    });
  }

  Future<void> _send(String text) async {
    final t = text.trim();
    if (t.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      // optimistic
      _messages = [..._messages, {'sender': 'user', 'text': t, 'createdAt': ''}];
    });
    _controller.clear();
    _scrollToEnd();
    try {
      final res = await ApiService.sendRideMessage(widget.rideId, t);
      final list = ((res['messages'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      if (mounted && list.isNotEmpty) setState(() => _messages = list);
      if (mounted && res['error'] != null) {
        // Not sent: take the optimistic bubble back and say why. Chat is open
        // only while the ride is live (409 CHAT_CLOSED otherwise).
        setState(() => _messages = _messages.where((m) => !(m['createdAt'] == '' && m['text'] == t)).toList());
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          res['code'] == 'CHAT_CLOSED'
              ? 'Chat is closed — it is open only while your ride is live.'.tr
              // 429: a burst of messages. Not a fault — wait and send again.
              : res['code'] == 'RATE_LIMITED' || res['httpStatus'] == 429
                  ? 'You are sending messages too fast. Please wait a moment and try again.'.tr
                  : 'Message not sent: {error}'.trf({'error': res['error']}))));
      }
    } catch (_) {}
    if (mounted) setState(() => _sending = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Premium.page(context),
      appBar: AppBar(
        backgroundColor: _brand,
        foregroundColor: Colors.white,
        // The default name is ours to translate; a real driver's name is not.
        title: Text(widget.otherName == 'Driver' ? 'Driver'.tr : widget.otherName, style: const TextStyle(fontWeight: FontWeight.w700)),
      ),
      body: Column(children: [
        Expanded(
          child: _messages.isEmpty
              ? Center(child: Text('Say hi to {name} 👋'.trf({'name': widget.otherName == 'Driver' ? 'Driver'.tr : widget.otherName}), style: TextStyle(color: RideUi.muted(context))))
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.all(12),
                  itemCount: _messages.length,
                  itemBuilder: (_, i) => _bubble(_messages[i]),
                ),
        ),
        // Quick replies
        SizedBox(
          height: 44,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            itemCount: _quickReplies.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            // The rider sends the reply as they read it (in their language),
            // the same as text they type themselves.
            itemBuilder: (_, i) => GestureDetector(
              onTap: () => _send(_quickReplies[i].tr),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: RideUi.surface(context),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: RideUi.accent(context).withOpacity(0.3)),
                ),
                child: Text(_quickReplies[i].tr, style: TextStyle(fontSize: 12.5, color: RideUi.accent(context), fontWeight: FontWeight.w600)),
              ),
            ),
          ),
        ),
        // Input
        Container(
          color: RideUi.surface(context),
          padding: EdgeInsets.fromLTRB(12, 8, 12, MediaQuery.of(context).padding.bottom + 8),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: _controller,
                textInputAction: TextInputAction.send,
                onSubmitted: _send,
                decoration: InputDecoration(
                  hintText: 'Type a message…'.tr,
                  filled: true,
                  fillColor: RideUi.tile(context),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
                ),
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: () => _send(_controller.text),
              child: CircleAvatar(radius: 22, backgroundColor: _brand, child: const Icon(Icons.send_rounded, color: Colors.white, size: 20)),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _bubble(Map<String, dynamic> m) {
    final mine = m['sender'] == 'user';
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.75),
        decoration: BoxDecoration(
          color: mine ? _brand : RideUi.surface(context),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(14),
            topRight: const Radius.circular(14),
            bottomLeft: Radius.circular(mine ? 14 : 2),
            bottomRight: Radius.circular(mine ? 2 : 14),
          ),
          boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.05), blurRadius: 4)],
        ),
        child: Text(m['text']?.toString() ?? '',
            style: TextStyle(color: mine ? Colors.white : RideUi.ink(context), fontSize: 14)),
      ),
    );
  }
}
