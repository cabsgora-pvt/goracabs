import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../../../config/app_config.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/token_store.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../../l10n/l10n.dart';
import '../support_contact_card.dart';

// ── Status helpers ──────────────────────────────────────────
Color _statusColor(String status) {
  switch (status) {
    case 'open':
      return AppColors.orange;
    case 'in_progress':
      return Cap.accent;
    case 'resolved':
    case 'closed':
      return AppColors.green;
    default:
      return AppColors.textGrey;
  }
}

/// "Open", "In Progress", "Resolved", "Closed" — in the app's language.
String _statusLabel(String status) {
  switch (status) {
    case 'in_progress':
      return 'In Progress'.tr;
    case 'open':
      return 'Open'.tr;
    case 'resolved':
      return 'Resolved'.tr;
    case 'closed':
      return 'Closed'.tr;
    default:
      return status.isEmpty ? '' : '${status[0].toUpperCase()}${status.substring(1)}';
  }
}

String _fmtDate(String? iso) {
  if (iso == null || iso.isEmpty) return '';
  final dt = DateTime.tryParse(iso);
  if (dt == null) return '';
  final d = dt.toLocal();
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final hh = d.hour.toString().padLeft(2, '0');
  final mm = d.minute.toString().padLeft(2, '0');
  return '${d.day} ${months[d.month - 1].tr} ${d.year}, $hh:$mm';
}

class SupportPage extends StatefulWidget {
  static const route = '/support-tickets';
  const SupportPage({super.key});

  @override
  State<SupportPage> createState() => _SupportPageState();
}

class _SupportPageState extends State<SupportPage> {
  bool _loading = true;
  List<Map<String, dynamic>> _tickets = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted) setState(() => _loading = true);
    try {
      final res = await DriverApiService.getSupportTickets();
      final list = (res['tickets'] as List? ?? [])
          .map((t) => Map<String, dynamic>.from(t as Map))
          .toList();
      if (!mounted) return;
      setState(() {
        _tickets = list;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: blueAppBar('Support tickets'.tr, actions: [
        IconButton(icon: const Icon(Icons.add_rounded), tooltip: 'New ticket'.tr, onPressed: _newTicket),
      ]),
      backgroundColor: AppColors.cardBg,
      body: Column(children: [
        // Call / WhatsApp / email Gora — only what the admin has set.
        const Padding(padding: EdgeInsets.symmetric(horizontal: 16), child: SupportContactCard()),
        Expanded(
          child: _loading
              ? const AppLoader()
              : _tickets.isEmpty
                  ? EmptyState(message: 'No support tickets yet'.tr, icon: Icons.support_agent)
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: _tickets.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (_, i) => _ticketCard(_tickets[i]),
                      ),
                    ),
        ),
      ]),
    );
  }

  Widget _ticketCard(Map<String, dynamic> t) {
    final status = (t['status'] as String?) ?? 'open';
    final messages = (t['messages'] as List? ?? []);
    final lastMessage = messages.isNotEmpty
        ? (Map<String, dynamic>.from(messages.last as Map)['message'] as String? ?? '')
        : '';
    final date = _fmtDate((t['updatedAt'] ?? t['createdAt']) as String?);
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => _openTicket(t['_id'] as String),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.white,
          borderRadius: BorderRadius.circular(14),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 6)],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text(
                (t['subject'] as String?) ?? 'Ticket'.tr,
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: AppColors.textDark),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            _statusChip(status),
          ]),
          if (lastMessage.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(lastMessage, style: TextStyle(fontSize: 12, color: AppColors.textGrey), maxLines: 1, overflow: TextOverflow.ellipsis),
          ],
          const SizedBox(height: 6),
          Row(children: [
            Expanded(child: Text(date, style: TextStyle(fontSize: 11, color: AppColors.textGrey))),
            if (ticketAttachments(t).isNotEmpty) ...[
              Icon(Icons.attach_file_rounded, size: 14, color: AppColors.textGrey),
              Text('${ticketAttachments(t).length}',
                  key: ValueKey('ticket_shots_${t['_id']}'),
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.textGrey)),
            ],
          ]),
        ]),
      ),
    );
  }

  Widget _statusChip(String status) {
    final c = _statusColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
      child: Text(_statusLabel(status), style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: c)),
    );
  }

  Future<void> _openTicket(String id) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => SupportTicketDetailPage(ticketId: id)));
    if (mounted) _load();
  }

  void _newTicket() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => NewTicketSheet(onCreated: () async {
        await _load();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ticket created'.tr), backgroundColor: AppColors.green),
        );
      }),
    );
  }
}

// ── Screenshots on a ticket ─────────────────────────────────

/// The most screenshots one ticket can carry (the server refuses more).
const kMaxTicketShots = 3;

/// One screenshot on a new ticket: picked, then uploading, uploaded ([url],
/// the server's /api/files/<name>) or failed ([error], in the server's words
/// when it said why).
class TicketShot {
  final Uint8List bytes;
  final String name;
  String? url;
  String? error;
  bool uploading = false;
  TicketShot(this.bytes, this.name);
}

/// Where ticket screenshots come from: the gallery (up to [limit] at once)
/// or the camera (one), re-encoded and capped like the app's other photo
/// uploads. Swapped out in tests.
class TicketScreenshots {
  TicketScreenshots._();

  static Future<List<XFile>> Function(ImageSource source, int limit) pick = _pick;

  static Future<List<XFile>> _pick(ImageSource source, int limit) async {
    final picker = ImagePicker();
    const side = DriverApiService.maxImageSide;
    // pickMultiImage refuses a limit below 2.
    if (source == ImageSource.camera || limit <= 1) {
      final x = await picker.pickImage(
          source: source, imageQuality: 85, maxWidth: side, maxHeight: side, requestFullMetadata: false);
      return x == null ? const [] : [x];
    }
    return picker.pickMultiImage(imageQuality: 85, maxWidth: side, maxHeight: side, limit: limit, requestFullMetadata: false);
  }
}

/// A ticket's screenshot links (`attachments`); none on an older ticket.
List<String> ticketAttachments(Map t) {
  final a = t['attachments'];
  if (a is! List) return const [];
  return [for (final u in a) if (u is String && u.trim().isNotEmpty) u.trim()];
}

/// The headers that load a ticket screenshot ([fullUrl]): private files open
/// only with the driver's Bearer token, which is sent to Gora's own server
/// only — never to another host.
Map<String, String>? ticketImageHeaders(String fullUrl) {
  final t = TokenStore.lastKnown;
  if (t == null || t.isEmpty || !fullUrl.startsWith('${AppConfig.serverBaseUrl}/')) return null;
  return {'Authorization': 'Bearer $t'};
}

/// "New Support Ticket": subject, message and up to 3 screenshots from the
/// gallery or the camera — each uploaded as soon as it is picked (a spinner
/// on it, a tick when done, the reason with Retry / Remove when it failed).
/// Submit waits for the uploads and sends the links as `attachments`.
class NewTicketSheet extends StatefulWidget {
  /// After the server created the ticket (the sheet has closed).
  final Future<void> Function()? onCreated;
  const NewTicketSheet({super.key, this.onCreated});

  @override
  State<NewTicketSheet> createState() => _NewTicketSheetState();
}

class _NewTicketSheetState extends State<NewTicketSheet> {
  final _subject = TextEditingController();
  final _message = TextEditingController();
  final List<TicketShot> _shots = [];
  bool _submitting = false, _picking = false;

  @override
  void dispose() {
    _subject.dispose();
    _message.dispose();
    super.dispose();
  }

  bool get _uploading => _shots.any((s) => s.uploading);

  void _snack(String text, {Color? color}) => ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(SnackBar(content: Text(text), backgroundColor: color));

  /// Gallery or camera, then the picked ones are added and uploaded.
  Future<void> _addShots() async {
    final room = kMaxTicketShots - _shots.length;
    if (room <= 0 || _picking || _submitting) return;
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: AppColors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SizedBox(height: 8),
          ListTile(
            key: const ValueKey('shot_from_gallery'),
            leading: Icon(Icons.photo_library_outlined, color: Cap.accent),
            title: Text('Choose from gallery'.tr, style: Cap.body(size: 14.5)),
            onTap: () => Navigator.pop(ctx, ImageSource.gallery),
          ),
          ListTile(
            key: const ValueKey('shot_from_camera'),
            leading: Icon(Icons.photo_camera_outlined, color: Cap.accent),
            title: Text('Take a photo'.tr, style: Cap.body(size: 14.5)),
            onTap: () => Navigator.pop(ctx, ImageSource.camera),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (source == null || !mounted) return;
    _picking = true;
    List<XFile> picked;
    try {
      picked = await TicketScreenshots.pick(source, room);
    } catch (_) {
      // No permission, or the picker could not open.
      picked = const [];
      if (mounted) _snack('Could not open the camera or gallery. Allow access in Settings and try again.'.tr);
    } finally {
      _picking = false;
    }
    if (!mounted || picked.isEmpty) return;
    // A gallery that ignores the limit: keep the first ones that fit.
    if (picked.length > room) _snack('You can attach up to 3 screenshots'.tr);
    for (final x in picked.take(room)) {
      Uint8List bytes;
      try {
        bytes = await x.readAsBytes();
      } catch (_) {
        continue;
      }
      if (!mounted) return;
      final shot = TicketShot(bytes, x.name.isNotEmpty ? x.name : 'screenshot.jpg');
      setState(() => _shots.add(shot));
      _upload(shot);
    }
  }

  Future<void> _upload(TicketShot s) async {
    setState(() {
      s.uploading = true;
      s.error = null;
    });
    final res = await DriverApiService.uploadSupportScreenshot(s.bytes, filename: s.name);
    // Removed while it was uploading: nothing to show.
    if (!mounted || !_shots.contains(s)) return;
    setState(() {
      s.uploading = false;
      final url = res['url'];
      if (url is String && url.isNotEmpty) {
        s.url = url;
      } else if (res['offline'] == true) {
        s.error = 'Could not reach Gora. Check your connection.'.tr;
      } else {
        final why = (res['error'] ?? '').toString().trim();
        s.error = why.isNotEmpty ? why : 'Could not upload the screenshot'.tr;
      }
    });
  }

  void _remove(TicketShot s) => setState(() => _shots.remove(s));

  Future<void> _submit() async {
    final subject = _subject.text.trim();
    final message = _message.text.trim();
    if (subject.isEmpty || message.isEmpty) {
      _snack('Please enter a subject and a message'.tr, color: AppColors.red);
      return;
    }
    if (_uploading) {
      _snack('Please wait for the screenshots to upload'.tr);
      return;
    }
    if (_shots.any((s) => s.url == null)) {
      _snack('A screenshot did not upload. Retry it or remove it.'.tr, color: AppColors.red);
      return;
    }
    setState(() => _submitting = true);
    try {
      final res = await DriverApiService.createSupportTicket(subject, message,
          attachments: [for (final s in _shots) s.url!]);
      if (!mounted) return;
      if (res['success'] == true || res['ticket'] != null) {
        Navigator.pop(context);
        await widget.onCreated?.call();
        return;
      }
      setState(() => _submitting = false);
      _snack((res['error'] ?? res['message'] ?? 'Failed to create ticket'.tr).toString(), color: AppColors.red);
    } catch (_) {
      if (!mounted) return;
      setState(() => _submitting = false);
      _snack('Something went wrong. Please try again.'.tr, color: AppColors.red);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: mq.viewInsets.bottom),
      child: ConstrainedBox(
        // Never taller than the screen (with the keyboard up): the form scrolls.
        constraints: BoxConstraints(maxHeight: mq.size.height * 0.92),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('New Support Ticket'.tr, style: Cap.title(size: 18)),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('ticket_subject'),
              controller: _subject,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(labelText: 'Subject'.tr, hintText: 'Brief summary of the issue'.tr),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('ticket_message'),
              controller: _message,
              maxLines: 4,
              decoration: InputDecoration(labelText: 'Message'.tr, hintText: 'Describe your issue...'.tr, alignLabelWithHint: true),
            ),
            const SizedBox(height: 14),
            _screenshots(),
            const SizedBox(height: 16),
            PrimaryButton(
              key: const ValueKey('ticket_submit'),
              label: _uploading ? 'Uploading screenshots…'.tr : 'Submit Ticket'.tr,
              loading: _submitting,
              onTap: _submitting || _uploading ? null : _submit,
            ),
          ]),
        ),
      ),
    );
  }

  /// "Screenshots (optional)": up to 3 thumbnails, each with ×, an upload
  /// spinner, and — when its upload failed — the reason with Retry / Remove.
  Widget _screenshots() {
    final failed = [for (final s in _shots) if (s.error != null) s];
    return Column(key: const ValueKey('ticket_screenshots'), crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text('Screenshots (optional)'.tr, style: Cap.body(size: 14, weight: FontWeight.w700))),
        Text('${_shots.length}/$kMaxTicketShots', key: const ValueKey('ticket_shot_count'), style: Cap.caption(size: 12.5)),
      ]),
      const SizedBox(height: 2),
      Text('Add up to 3 screenshots of the problem'.tr, style: Cap.caption(size: 12.5)),
      const SizedBox(height: 10),
      Wrap(spacing: 10, runSpacing: 10, children: [
        for (var i = 0; i < _shots.length; i++) _thumb(i, _shots[i]),
        if (_shots.length < kMaxTicketShots) _addTile(),
      ]),
      for (final s in failed) ...[
        const SizedBox(height: 8),
        Container(
          key: ValueKey('shot_error_${_shots.indexOf(s)}'),
          padding: const EdgeInsets.fromLTRB(10, 8, 6, 2),
          decoration: BoxDecoration(color: AppColors.red.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(10)),
          // The reason above, Retry / Remove under it: a long (Hindi) label
          // never squeezes the reason on a narrow phone.
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Padding(padding: EdgeInsets.only(top: 1), child: Icon(Icons.error_outline_rounded, color: AppColors.red, size: 18)),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Screenshot {n}: {error}'.trf({'n': _shots.indexOf(s) + 1, 'error': s.error}),
                    style: Cap.body(size: 12.5, weight: FontWeight.w500)),
              ),
            ]),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Wrap(alignment: WrapAlignment.end, children: [
                TextButton(key: ValueKey('shot_retry_${_shots.indexOf(s)}'), onPressed: () => _upload(s), child: Text('Retry'.tr)),
                TextButton(key: ValueKey('shot_error_remove_${_shots.indexOf(s)}'), onPressed: () => _remove(s), child: Text('Remove'.tr)),
              ]),
            ),
          ]),
        ),
      ],
    ]);
  }

  Widget _thumb(int i, TicketShot s) {
    final failed = s.error != null;
    return SizedBox(
      key: ValueKey('shot_$i'),
      width: 84,
      height: 84,
      child: Stack(children: [
        Positioned.fill(
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: failed ? AppColors.red : Cap.divider, width: failed ? 2 : 1),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: Image.memory(s.bytes, fit: BoxFit.cover, cacheWidth: 252, gaplessPlayback: true,
                  errorBuilder: (_, __, ___) => Center(child: Icon(Icons.image_not_supported_outlined, color: Cap.muted))),
            ),
          ),
        ),
        if (s.uploading)
          Positioned.fill(
            child: Container(
              key: ValueKey('shot_uploading_$i'),
              decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(12)),
              child: const Center(
                child: SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2.6, color: Colors.white)),
              ),
            ),
          ),
        if (s.url != null)
          Positioned(
            left: 6,
            bottom: 6,
            child: Container(
              key: ValueKey('shot_done_$i'),
              padding: const EdgeInsets.all(2),
              decoration: const BoxDecoration(color: AppColors.green, shape: BoxShape.circle),
              child: const Icon(Icons.check_rounded, size: 14, color: Colors.white),
            ),
          ),
        Positioned(
          right: 2,
          top: 2,
          child: Material(
            color: Colors.black.withValues(alpha: 0.6),
            shape: const CircleBorder(),
            child: InkWell(
              key: ValueKey('shot_remove_$i'),
              customBorder: const CircleBorder(),
              onTap: () => _remove(s),
              child: Tooltip(
                message: 'Remove screenshot'.tr,
                child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.close_rounded, size: 16, color: Colors.white)),
              ),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _addTile() {
    final accent = Cap.accent;
    return SizedBox(
      width: 84,
      height: 84,
      child: Material(
        color: accent.withValues(alpha: 0.08),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(color: accent.withValues(alpha: 0.5))),
        child: InkWell(
          key: const ValueKey('ticket_add_screenshot'),
          borderRadius: BorderRadius.circular(12),
          onTap: _submitting ? null : _addShots,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(Icons.add_photo_alternate_outlined, color: accent, size: 24),
              const SizedBox(height: 4),
              Text('Add screenshot'.tr,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, height: 1.15, fontWeight: FontWeight.w700, color: accent)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A ticket's screenshots as thumbnails; a tap opens them full screen.
/// Private files load with the driver's Bearer token (Gora's server only).
class TicketAttachmentStrip extends StatelessWidget {
  final List<String> urls;
  const TicketAttachmentStrip({super.key, required this.urls});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('ticket_attachments'),
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: AppColors.white, borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.attach_file_rounded, size: 18, color: Cap.muted),
          const SizedBox(width: 6),
          Expanded(child: Text('Your screenshots ({n})'.trf({'n': urls.length}), style: Cap.body(size: 13.5, weight: FontWeight.w700))),
        ]),
        const SizedBox(height: 10),
        Wrap(spacing: 10, runSpacing: 10, children: [
          for (var i = 0; i < urls.length; i++)
            InkWell(
              key: ValueKey('ticket_attachment_$i'),
              borderRadius: BorderRadius.circular(10),
              onTap: () => Navigator.push(context,
                  MaterialPageRoute(builder: (_) => TicketAttachmentViewer(urls: urls, initialIndex: i))),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(width: 72, height: 72, child: _ticketImage(urls[i], BoxFit.cover, cacheWidth: 216)),
              ),
            ),
        ]),
      ]),
    );
  }
}

Widget _ticketImage(String url, BoxFit fit, {int? cacheWidth, bool onDark = false}) {
  final full = AppConfig.imageUrl(url);
  final muted = onDark ? Colors.white60 : Cap.muted;
  return Image.network(
    full,
    key: ValueKey('ticket_image_$url'),
    headers: ticketImageHeaders(full),
    fit: fit,
    cacheWidth: cacheWidth,
    loadingBuilder: (_, child, progress) => progress == null
        ? child
        : Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: muted))),
    errorBuilder: (_, __, ___) => Center(child: Icon(Icons.broken_image_outlined, color: muted)),
  );
}

/// Full-screen screenshots: swipe between them, pinch to zoom.
class TicketAttachmentViewer extends StatefulWidget {
  final List<String> urls;
  final int initialIndex;
  const TicketAttachmentViewer({super.key, required this.urls, this.initialIndex = 0});

  @override
  State<TicketAttachmentViewer> createState() => _TicketAttachmentViewerState();
}

class _TicketAttachmentViewerState extends State<TicketAttachmentViewer> {
  late final PageController _pages = PageController(initialPage: widget.initialIndex);
  late int _index = widget.initialIndex;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey('ticket_attachment_viewer'),
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(tooltip: 'Close'.tr, icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.pop(context)),
        title: Text('Screenshot {n} of {total}'.trf({'n': _index + 1, 'total': widget.urls.length}),
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600)),
      ),
      body: PageView.builder(
        controller: _pages,
        itemCount: widget.urls.length,
        onPageChanged: (i) => setState(() => _index = i),
        itemBuilder: (_, i) => InteractiveViewer(
          maxScale: 4,
          child: Center(child: _ticketImage(widget.urls[i], BoxFit.contain, onDark: true)),
        ),
      ),
    );
  }
}

// ── Ticket detail (conversation thread) ─────────────────────
class SupportTicketDetailPage extends StatefulWidget {
  final String ticketId;
  const SupportTicketDetailPage({super.key, required this.ticketId});

  @override
  State<SupportTicketDetailPage> createState() => _SupportTicketDetailPageState();
}

class _SupportTicketDetailPageState extends State<SupportTicketDetailPage> {
  bool _loading = true;
  bool _sending = false;
  Map<String, dynamic>? _ticket;
  final _replyCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
    _poll = Timer.periodic(const Duration(seconds: 5), (_) => _load(silent: true));
  }

  @override
  void dispose() {
    _poll?.cancel();
    _replyCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent && mounted) setState(() => _loading = true);
    try {
      final res = await DriverApiService.getSupportTicket(widget.ticketId);
      final ticket = res['ticket'] == null ? null : Map<String, dynamic>.from(res['ticket'] as Map);
      if (!mounted) return;
      setState(() {
        _ticket = ticket;
        _loading = false;
      });
      _scrollToBottom();
    } catch (_) {
      if (!mounted) return;
      if (!silent) setState(() => _loading = false);
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
      }
    });
  }

  Future<void> _reply() async {
    final message = _replyCtrl.text.trim();
    if (message.isEmpty) return;
    setState(() => _sending = true);
    try {
      final res = await DriverApiService.replySupportTicket(widget.ticketId, message);
      if (!mounted) return;
      if (res['success'] == true || res['ticket'] != null) {
        _replyCtrl.clear();
      }
      await _load(silent: true);
    } catch (_) {
      // ignore; user can retry
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = (_ticket?['status'] as String?) ?? 'open';
    final messages = (_ticket?['messages'] as List? ?? [])
        .map((m) => Map<String, dynamic>.from(m as Map))
        .toList();
    return Scaffold(
      appBar: blueAppBar(
        (_ticket?['subject'] as String?) ?? 'Ticket'.tr,
        actions: _ticket == null ? null : [Padding(padding: const EdgeInsets.only(right: 12), child: Center(child: _statusPill(status)))],
      ),
      backgroundColor: AppColors.cardBg,
      body: _loading
          ? const AppLoader()
          : Column(children: [
              if (_ticket != null && ticketAttachments(_ticket!).isNotEmpty)
                TicketAttachmentStrip(urls: ticketAttachments(_ticket!)),
              Expanded(
                child: messages.isEmpty
                    ? EmptyState(message: 'No messages yet'.tr, icon: Icons.chat_bubble_outline)
                    : ListView.builder(
                        controller: _scrollCtrl,
                        padding: const EdgeInsets.all(16),
                        itemCount: messages.length,
                        itemBuilder: (_, i) => _bubble(messages[i]),
                      ),
              ),
              _replyBar(status),
            ]),
    );
  }

  // On the plain (white / dark-navy) app bar: the status colour, not white.
  Widget _statusPill(String status) {
    final c = _statusColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
      child: Text(_statusLabel(status), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: c)),
    );
  }

  Widget _bubble(Map<String, dynamic> m) {
    final isMe = (m['sender'] as String?) == 'driver';
    final text = (m['message'] as String?) ?? '';
    final time = _fmtDate(m['sentAt'] as String?);
    return Align(
      alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.75),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: isMe ? AppColors.primary : AppColors.white,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(14),
            topRight: const Radius.circular(14),
            bottomLeft: Radius.circular(isMe ? 14 : 2),
            bottomRight: Radius.circular(isMe ? 2 : 14),
          ),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 4)],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(text, style: TextStyle(fontSize: 13.5, color: isMe ? Colors.white : AppColors.textDark)),
          if (time.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(time, style: TextStyle(fontSize: 10, color: isMe ? Colors.white70 : AppColors.textGrey)),
          ],
        ]),
      ),
    );
  }

  Widget _replyBar(String status) {
    final closed = status == 'closed' || status == 'resolved';
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          color: AppColors.white,
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.06), blurRadius: 6)],
        ),
        child: closed
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text(
                  status == 'closed' ? 'This ticket is closed.'.tr : 'This ticket is resolved.'.tr,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: AppColors.textGrey),
                ),
              )
            : Row(children: [
                Expanded(
                  child: TextField(
                    controller: _replyCtrl,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.newline,
                    decoration: InputDecoration(
                      hintText: 'Type a reply...'.tr,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      filled: true,
                      fillColor: AppColors.cardBg,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _sending
                    ? SizedBox(width: 44, height: 44, child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Cap.accent))))
                    : Material(
                        color: AppColors.primary,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: _reply,
                          child: const SizedBox(width: 44, height: 44, child: Icon(Icons.send, color: Colors.white, size: 20)),
                        ),
                      ),
              ]),
      ),
    );
  }
}
