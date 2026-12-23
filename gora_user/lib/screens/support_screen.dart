import 'dart:typed_data';

import '../widgets/premium.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../config/app_config.dart';
import '../theme/app_theme.dart';
import '../services/api_service.dart';
import '../services/location_service.dart';
import 'package:url_launcher/url_launcher.dart';
import '../utils/app_contact.dart';
import '../utils/call_util.dart';
import '../l10n/l10n.dart';

class SupportScreen extends StatefulWidget {
  /// The ride this help is about, when opened from a trip (its Trip details,
  /// or the live ride's): a new ticket from here is tied to it, so support
  /// sees which ride it is (the server checks the ride is the rider's).
  final String? rideId;
  /// When that ride was (ISO), for "About your ride on 23 Dec".
  final String? rideAt;
  const SupportScreen({super.key, this.rideId, this.rideAt});

  @override
  State<SupportScreen> createState() => _SupportScreenState();
}

class _SupportScreenState extends State<SupportScreen> {
  Map<String, dynamic>? _cfg;
  // The helpline of the zone the rider is in, when its zone admin set one.
  String? _zonePhone, _zoneName;
  // FAQs the admin wrote (Support → FAQ in the panel), when there are any.
  List<Map<String, String>> _serverFaqs = const [];

  @override
  void initState() {
    super.initState();
    ApiService.getAppConfig().then((c) {
      if (mounted) setState(() => _cfg = c);
    });
    ApiService.getFaqs().then((f) {
      if (mounted && f.isNotEmpty) setState(() => _serverFaqs = f);
    });
    _loadZoneHelpline();
  }

  Future<void> _loadZoneHelpline() async {
    try {
      final pos = await LocationService.getCurrentLocation();
      if (pos == null) return;
      final r = await ApiService.get('/zones/support?lat=${pos.latitude}&lng=${pos.longitude}');
      final phone = _str(r['supportPhone']);
      if (phone != null && mounted) setState(() { _zonePhone = phone; _zoneName = _str(r['zone']); });
    } catch (_) {/* the app-wide number stays */}
  }

  @override
  Widget build(BuildContext context) {
    final support = _cfg?['support'] as Map<String, dynamic>?;
    // No made-up fallback number: with none configured the Call row is hidden.
    final phone = _zonePhone ?? supportPhoneOf(_cfg);
    // The admin's address, else the default one.
    final email = supportEmailOf(_cfg);
    final whatsapp = _str(support?['whatsapp']);
    final address = _str(support?['address']);
    return Scaffold(
      backgroundColor: Premium.page(context),
      appBar: AppBar(
        title: Text('Help & Support'.tr, style: Premium.title(context, size: 20)),
        elevation: 0,
        centerTitle: false,
        backgroundColor: Premium.page(context),
        surfaceTintColor: Colors.transparent,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('WE ARE HERE TO HELP'.tr, style: Premium.overline(context)),
              const SizedBox(height: 4),
              Text('How can we help you today?'.tr, style: Premium.title(context, size: 22)),
            ]),
          ),
          _buildQuickActionCard(
            context,
            'Create Support Ticket'.tr,
            'Report an issue or complaint'.tr,
            Icons.support_agent,
            Colors.blue,
            () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => CreateTicketScreen(rideId: widget.rideId, rideAt: widget.rideAt))),
          ),
          const SizedBox(height: 12),
          _buildQuickActionCard(
            context,
            'My Tickets'.tr,
            'View your support requests'.tr,
            Icons.confirmation_number,
            Colors.orange,
            () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => MyTicketsScreen(rideId: widget.rideId, rideAt: widget.rideAt))),
          ),
          const SizedBox(height: 12),
          _buildQuickActionCard(
            context,
            'Any Enquiry'.tr,
            'Custom requests and queries'.tr,
            Icons.question_answer,
            Colors.green,
            () => Navigator.push(context, MaterialPageRoute(builder: (_) => const EnquiryScreen())),
          ),
          const SizedBox(height: 24),
          PremiumSection('Frequently Asked Questions'.tr, padding: const EdgeInsets.fromLTRB(4, 0, 4, 10)),
          PremiumCard(
            margin: EdgeInsets.zero,
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Theme(
              // No ExpansionTile borders inside the card.
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: Column(children: _buildFAQs()),
            ),
          ),
          const SizedBox(height: 24),
          PremiumSection('Contact Us'.tr, padding: const EdgeInsets.fromLTRB(4, 0, 4, 10)),
          // Every row used to be plain text: tapping Call / Email / WhatsApp
          // did nothing, and "Live Chat · Available 24/7" did not exist.
          if (phone != null) ...[
            _buildContactCard(
                context,
                Icons.phone,
                _zoneName != null ? 'Call {zone} helpline'.trf({'zone': _zoneName}) : 'Call Us'.tr,
                phone,
                id: _zoneName != null ? 'Call $_zoneName helpline' : 'Call Us',
                onTap: () => dialPhone(phone, context: context)),
          ],
          const SizedBox(height: 10),
          _buildContactCard(context, Icons.email, 'Email Us'.tr, email, id: 'Email Us',
              onTap: () => _open(mailtoUri(email, subject: 'Gora Cabs support'))),
          if (whatsapp != null) ...[
            const SizedBox(height: 10),
            _buildContactCard(context, Icons.chat, 'WhatsApp', whatsapp,
                onTap: () => _open(Uri.parse('https://wa.me/${whatsappDigits(whatsapp)}'))),
          ],
          if (address != null) ...[
            const SizedBox(height: 10),
            _buildContactCard(context, Icons.location_on, 'Visit Us'.tr, address, id: 'Visit Us',
                onTap: () => _open(Uri.parse('https://www.google.com/maps/search/?api=1&query=${Uri.encodeComponent(address)}'))),
          ],
          const SizedBox(height: 10),
          _buildContactCard(context, Icons.chat_bubble, 'Chat with support'.tr, 'Replies in My Tickets'.tr,
              id: 'Chat with support',
              onTap: () => Navigator.push(context, MaterialPageRoute(
                  builder: (_) => MyTicketsScreen(rideId: widget.rideId, rideAt: widget.rideAt)))),
        ],
      ),
    );
  }

  Widget _buildQuickActionCard(BuildContext context, String title, String subtitle, IconData icon, Color color, VoidCallback onTap) {
    return Container(
      decoration: Premium.cardBox(context, r: 18),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                PremiumIcon(icon, color: color, size: 48),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: Premium.body(context, size: 15.5, weight: FontWeight.w800)),
                      const SizedBox(height: 3),
                      Text(subtitle, style: Premium.label(context, size: 12.5)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, size: 24, color: Premium.muted(context)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String? _str(dynamic v) {
    if (v == null) return null;
    final s = v.toString().trim();
    return s.isEmpty ? null : s;
  }

  List<Widget> _buildFAQs() {
    const fallbackFaqs = [
      {'q': 'How do I cancel a ride?', 'a': 'You can cancel a ride from the trip tracking screen before the driver arrives.'},
      {'q': 'Is there a cancellation fee?', 'a': 'Cancelling before a driver accepts is free. Once a driver is on the way a fee may apply — the app shows the exact amount before you confirm the cancellation.'},
      {'q': 'How do I add money to wallet?', 'a': 'Go to Wallet section and tap on Add Money. Choose amount and payment method.'},
      {'q': 'How do I report a problem with a trip?', 'a': 'Open Help & Support → Create Support Ticket (or Trip Details → Get help). Our team replies in My Tickets.'},
    ];

    List<Map<String, String>> faqs = _serverFaqs;
    final cfgFaqs = _cfg?['faqs'];
    if (faqs.isEmpty && cfgFaqs is List && cfgFaqs.isNotEmpty) {
      faqs = cfgFaqs
          .whereType<Map>()
          .map((f) => {'q': _str(f['q']) ?? '', 'a': _str(f['a']) ?? ''})
          .where((f) => f['q']!.isNotEmpty)
          .toList();
    }
    if (faqs.isEmpty) faqs = fallbackFaqs;

    return faqs.map((faq) {
      return ExpansionTile(
        // The built-in FAQs have Hindi; the admin's own show as written.
        title: Text(faq['q']!.tr, style: Premium.body(context, size: 14.5, weight: FontWeight.w700)),
        iconColor: Premium.accent(context),
        collapsedIconColor: Premium.muted(context),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
            child: Text(faq['a']!.tr, style: Premium.label(context, size: 13.5)),
          ),
        ],
      );
    }).toList();
  }

  Future<void> _open(Uri uri) async {
    var ok = false;
    try { ok = await launchUrl(uri, mode: LaunchMode.externalApplication); } catch (_) {}
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No app found to open this'.tr)));
    }
  }

  /// [id] keeps the row's key in English whatever the language.
  Widget _buildContactCard(BuildContext context, IconData icon, String title, String value,
      {VoidCallback? onTap, String? id}) {
    return Container(
      decoration: Premium.cardBox(context, r: 16),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('contact-${id ?? title}'),
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                PremiumIcon(icon, size: 40),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: Premium.label(context, size: 12)),
                      const SizedBox(height: 2),
                      Text(value, style: Premium.body(context, size: 14.5, weight: FontWeight.w700)),
                    ],
                  ),
                ),
                if (onTap != null) Icon(Icons.chevron_right_rounded, color: Premium.muted(context)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class CreateTicketScreen extends StatefulWidget {
  /// The ride the problem is about, when opened from a trip.
  final String? rideId;
  /// When that ride was (ISO), shown as "About your ride on 23 Dec".
  final String? rideAt;
  const CreateTicketScreen({super.key, this.rideId, this.rideAt});

  @override
  State<CreateTicketScreen> createState() => _CreateTicketScreenState();
}

/// "23 Dec 2026" for a ride's ISO time, or null when it is not a time.
String? ticketRideDate(String? iso) {
  final d = DateTime.tryParse((iso ?? '').trim())?.toLocal();
  if (d == null) return null;
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day} ${m[d.month - 1].tr} ${d.year}';
}

/// Ticket category shown to the rider → the key the server stores.
const Map<String, String> kTicketCategories = {
  'Ride Issue': 'ride',
  'Payment Issue': 'payment',
  'Driver Complaint': 'driver',
  'Safety': 'safety',
  'App Issue': 'app',
  'Account': 'account',
  'Other': 'general',
};

/// The most screenshots one ticket can carry (the server refuses more).
const kMaxTicketShots = 3;

/// One screenshot on a new ticket: picked, then uploading, uploaded ([url])
/// or failed ([error], in the server's words when it said why).
class TicketShot {
  final Uint8List bytes;
  final String name;
  String? url;
  String? error;
  bool uploading = false;
  TicketShot(this.bytes, this.name);
}

/// Where ticket screenshots come from.
class TicketScreenshots {
  TicketScreenshots._();

  /// Picks up to [limit] images. Gallery screenshots, re-encoded and capped
  /// like the app's other photo uploads (quality 85, as the profile photo),
  /// and no wider or taller than 1920 px. Swapped out in tests.
  static Future<List<XFile>> Function(int limit) pick = _fromGallery;

  static Future<List<XFile>> _fromGallery(int limit) async {
    final picker = ImagePicker();
    // No photo metadata is needed (and the server strips GPS anyway), so no
    // photo-library permission is asked for on iOS. pickMultiImage refuses a
    // limit below 2.
    if (limit <= 1) {
      final x = await picker.pickImage(
          source: ImageSource.gallery, imageQuality: 85, maxWidth: 1920, maxHeight: 1920, requestFullMetadata: false);
      return x == null ? const [] : [x];
    }
    return picker.pickMultiImage(
        imageQuality: 85, maxWidth: 1920, maxHeight: 1920, limit: limit, requestFullMetadata: false);
  }
}

/// A ticket's screenshot urls (`attachments`); none on an older ticket.
List<String> ticketAttachments(Map t) {
  final a = t['attachments'];
  if (a is! List) return const [];
  return [for (final u in a) if (u is String && u.trim().isNotEmpty) u.trim()];
}

/// The headers that load a ticket screenshot. Private files open only with
/// the rider's Bearer token, and it is sent to Gora's own server only.
Map<String, String> ticketImageHeaders(String fullUrl, String? token) =>
    token != null && token.isNotEmpty && fullUrl.startsWith('${AppConfig.serverBaseUrl}/')
        ? {'Authorization': 'Bearer $token'}
        : const {};

class _CreateTicketScreenState extends State<CreateTicketScreen> {
  String? _selectedCategory;
  final _subjectController = TextEditingController();
  final _descriptionController = TextEditingController();
  bool _sending = false;
  final List<TicketShot> _shots = [];
  bool _picking = false;

  @override
  void dispose() {
    _subjectController.dispose();
    _descriptionController.dispose();
    super.dispose();
  }

  bool get _uploading => _shots.any((s) => s.uploading);

  void _snack(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _addShots() async {
    final room = kMaxTicketShots - _shots.length;
    if (room <= 0 || _picking) return;
    _picking = true;
    List<XFile> picked;
    try {
      picked = await TicketScreenshots.pick(room);
    } catch (_) {
      // No permission, or the picker could not open.
      picked = const [];
      if (mounted) _snack('Could not open your gallery'.tr);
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
    final res = await ApiService.uploadSupportScreenshot(s.bytes, filename: s.name);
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

  void _removeShot(TicketShot s) => setState(() => _shots.remove(s));

  // Used to only show "created successfully" — nothing reached the server.
  Future<void> _submit() async {
    final subject = _subjectController.text.trim();
    final message = _descriptionController.text.trim();
    if (subject.isEmpty || message.isEmpty) {
      _snack('Please add a subject and describe the problem'.tr);
      return;
    }
    if (_uploading) {
      _snack('Please wait for the screenshots to upload'.tr);
      return;
    }
    if (_shots.any((s) => s.url == null)) {
      _snack('A screenshot did not upload. Retry it or remove it.'.tr);
      return;
    }
    if (_sending) return;
    setState(() => _sending = true);
    // No answer (offline, a timeout) throws in post(): caught here, so the
    // Submit button comes back instead of spinning for good.
    final res = await ApiService.orOffline(() => ApiService.createSupportTicket(
      subject: subject,
      message: message,
      category: kTicketCategories[_selectedCategory] ?? 'general',
      rideId: widget.rideId,
      attachments: [for (final s in _shots) s.url!],
    ));
    if (!mounted) return;
    setState(() => _sending = false);
    if (res['success'] == true) {
      final messenger = ScaffoldMessenger.of(context);
      Navigator.pop(context, true);
      messenger.showSnackBar(SnackBar(content: Text('Ticket sent. Our team will reply in My Tickets.'.tr)));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const ValueKey('ticket-send-failed'),
        content: Text(res['offline'] == true
            ? ApiService.offlineMessage.tr
            : (res['error'] ?? 'Could not send the ticket. Please try again.'.tr).toString()),
        action: SnackBarAction(label: 'Retry'.tr, onPressed: _submit),
        persist: false,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    InputDecoration box(String? hint) => InputDecoration(
          fillColor: Theme.of(context).cardColor,
          filled: true,
          hintText: hint,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        );
    return Scaffold(
      appBar: AppBar(title: Text('Create Support Ticket'.tr), elevation: 0, centerTitle: false),
      // The form scrolls; Submit stays in reach under it, however tall the
      // form gets with screenshots (and above the keyboard).
      body: Column(children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_rideLine() case final line?) ...[
                  Container(
                    key: const ValueKey('ticket-ride'),
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: Premium.tint(context, AppTheme.primaryBlue),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(children: [
                      Icon(Icons.local_taxi_rounded, size: 18, color: Premium.accent(context)),
                      const SizedBox(width: 8),
                      Expanded(child: Text(line, style: Premium.body(context, size: 13.5, weight: FontWeight.w700))),
                    ]),
                  ),
                  const SizedBox(height: 16),
                ],
                Text('Category'.tr, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  decoration: box(null),
                  initialValue: _selectedCategory,
                  // Full width, so a long (Hindi) category ellipsises instead
                  // of pushing the arrow out on a narrow phone.
                  isExpanded: true,
                  hint: Text('Select category'.tr, maxLines: 1, overflow: TextOverflow.ellipsis),
                  items: kTicketCategories.keys
                      .map((cat) => DropdownMenuItem(
                          value: cat, child: Text(cat.tr, maxLines: 1, overflow: TextOverflow.ellipsis)))
                      .toList(),
                  onChanged: (val) => setState(() => _selectedCategory = val),
                ),
                const SizedBox(height: 20),
                Text('Subject'.tr, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('ticket-subject'),
                  controller: _subjectController,
                  maxLength: 140,
                  decoration: box('Brief description of the issue'.tr),
                ),
                const SizedBox(height: 12),
                Text('Description'.tr, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('ticket-message'),
                  controller: _descriptionController,
                  maxLines: 5,
                  maxLength: 2000,
                  decoration: box('Provide detailed information'.tr),
                ),
                const SizedBox(height: 12),
                _screenshots(),
              ],
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
            child: ElevatedButton(
              key: const ValueKey('ticket-submit'),
              onPressed: _sending || _uploading ? null : _submit,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primaryBlue,
                disabledBackgroundColor: AppTheme.primaryBlue.withValues(alpha: 0.45),
                minimumSize: const Size(double.infinity, 50),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: _sending
                  ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                  : Text(_uploading ? 'Uploading screenshots…'.tr : 'Submit Ticket'.tr,
                      textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, color: Colors.white)),
            ),
          ),
        ),
      ]),
    );
  }

  /// "About your ride on 23 Dec 2026" when the ticket is tied to a ride.
  String? _rideLine() {
    if ((widget.rideId ?? '').trim().isEmpty) return null;
    final date = ticketRideDate(widget.rideAt);
    return date == null ? 'About your ride'.tr : 'About your ride on {date}'.trf({'date': date});
  }

  /// "Screenshots (optional)": up to 3 thumbnails, each with ×, an upload
  /// spinner, and — when its upload failed — the reason with Retry.
  Widget _screenshots() {
    final failed = [for (final s in _shots) if (s.error != null) s];
    return Column(key: const ValueKey('ticket-screenshots'), crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(
          child: Text('Screenshots (optional)'.tr, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        ),
        Text('${_shots.length}/$kMaxTicketShots',
            key: const ValueKey('ticket-shot-count'),
            style: TextStyle(fontSize: 12.5, color: Premium.muted(context), fontWeight: FontWeight.w600)),
      ]),
      const SizedBox(height: 2),
      Text('Add up to 3 screenshots of the problem'.tr, style: Premium.label(context, size: 12.5)),
      const SizedBox(height: 10),
      Wrap(spacing: 10, runSpacing: 10, children: [
        for (var i = 0; i < _shots.length; i++) _shotThumb(i, _shots[i]),
        if (_shots.length < kMaxTicketShots) _addShotTile(),
      ]),
      for (final s in failed) ...[
        const SizedBox(height: 8),
        Container(
          key: ValueKey('shot-error-${_shots.indexOf(s)}'),
          padding: const EdgeInsets.fromLTRB(10, 8, 6, 2),
          decoration: BoxDecoration(color: Premium.tint(context, Colors.red), borderRadius: BorderRadius.circular(10)),
          // The reason above, Retry / Remove under it: a long (Hindi) label
          // never squeezes the reason on a narrow phone.
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Padding(
                padding: EdgeInsets.only(top: 1),
                child: Icon(Icons.error_outline_rounded, color: Colors.red, size: 18),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text('Screenshot {n}: {error}'.trf({'n': _shots.indexOf(s) + 1, 'error': s.error}),
                    style: Premium.body(context, size: 12.5, weight: FontWeight.w500)),
              ),
            ]),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Wrap(alignment: WrapAlignment.end, children: [
                TextButton(
                  key: ValueKey('shot-retry-${_shots.indexOf(s)}'),
                  onPressed: () => _upload(s),
                  child: Text('Retry'.tr),
                ),
                TextButton(
                  key: ValueKey('shot-error-remove-${_shots.indexOf(s)}'),
                  onPressed: () => _removeShot(s),
                  child: Text('Remove'.tr),
                ),
              ]),
            ),
          ]),
        ),
      ],
    ]);
  }

  Widget _shotThumb(int i, TicketShot s) {
    final failed = s.error != null;
    return SizedBox(
      key: ValueKey('shot-$i'),
      width: 88,
      height: 88,
      child: Stack(children: [
        Positioned.fill(
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: failed ? Colors.red : Premium.hairline(context), width: failed ? 2 : 1),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: Image.memory(s.bytes, fit: BoxFit.cover, cacheWidth: 264, gaplessPlayback: true,
                  errorBuilder: (_, _, _) => Center(child: Icon(Icons.image_not_supported_outlined, color: Premium.muted(context)))),
            ),
          ),
        ),
        if (s.uploading)
          Positioned.fill(
            child: Container(
              key: ValueKey('shot-uploading-$i'),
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
              key: ValueKey('shot-done-$i'),
              padding: const EdgeInsets.all(2),
              decoration: const BoxDecoration(color: Color(0xFF16A34A), shape: BoxShape.circle),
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
              key: ValueKey('shot-remove-$i'),
              customBorder: const CircleBorder(),
              onTap: () => _removeShot(s),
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

  Widget _addShotTile() {
    final accent = Premium.accent(context);
    return SizedBox(
      width: 88,
      height: 88,
      child: Material(
        color: Premium.tint(context, accent),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: accent.withValues(alpha: 0.5)),
        ),
        child: InkWell(
          key: const ValueKey('ticket-add-screenshot'),
          borderRadius: BorderRadius.circular(12),
          onTap: _sending ? null : _addShots,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(Icons.add_photo_alternate_outlined, color: accent, size: 26),
              const SizedBox(height: 4),
              Text('Add screenshot'.tr,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, height: 1.15, fontWeight: FontWeight.w700, color: accent)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A ticket's screenshots as thumbnails; a tap opens them full screen.
/// Private files load with the rider's Bearer token ([token]); until it is
/// known the tiles wait instead of asking without it.
class TicketAttachmentStrip extends StatelessWidget {
  final List<String> urls;
  final String? token;
  final bool tokenReady;
  const TicketAttachmentStrip({super.key, required this.urls, required this.token, this.tokenReady = true});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('ticket-attachments'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: Premium.cardBox(context, r: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.attach_file_rounded, size: 18, color: Premium.muted(context)),
          const SizedBox(width: 6),
          Expanded(
            child: Text('Your screenshots ({n})'.trf({'n': urls.length}),
                style: Premium.body(context, size: 13.5, weight: FontWeight.w700)),
          ),
        ]),
        const SizedBox(height: 10),
        Wrap(spacing: 10, runSpacing: 10, children: [
          for (var i = 0; i < urls.length; i++)
            InkWell(
              key: ValueKey('ticket-attachment-$i'),
              borderRadius: BorderRadius.circular(10),
              onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => TicketAttachmentViewer(urls: urls, initialIndex: i, token: token))),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 76,
                  height: 76,
                  child: tokenReady
                      ? _ticketImage(context, urls[i], token, BoxFit.cover, cacheWidth: 228)
                      : ColoredBox(color: Premium.hairline(context)),
                ),
              ),
            ),
        ]),
      ]),
    );
  }
}

Widget _ticketImage(BuildContext context, String url, String? token, BoxFit fit, {int? cacheWidth, bool onDark = false}) {
  final full = AppConfig.imageUrl(url);
  final muted = onDark ? Colors.white60 : Premium.muted(context);
  return Image.network(
    full,
    key: ValueKey('ticket-image-$url'),
    headers: ticketImageHeaders(full, token),
    fit: fit,
    cacheWidth: cacheWidth,
    loadingBuilder: (_, child, progress) => progress == null
        ? child
        : Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: muted))),
    errorBuilder: (_, _, _) => Center(child: Icon(Icons.broken_image_outlined, color: muted)),
  );
}

/// Full-screen screenshots: swipe between them, pinch to zoom.
class TicketAttachmentViewer extends StatefulWidget {
  final List<String> urls;
  final int initialIndex;
  final String? token;
  const TicketAttachmentViewer({super.key, required this.urls, this.initialIndex = 0, this.token});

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
      key: const ValueKey('ticket-attachment-viewer'),
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          tooltip: 'Close'.tr,
          icon: const Icon(Icons.close_rounded),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text('Screenshot {n} of {total}'.trf({'n': _index + 1, 'total': widget.urls.length}),
            style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600)),
      ),
      body: PageView.builder(
        controller: _pages,
        itemCount: widget.urls.length,
        onPageChanged: (i) => setState(() => _index = i),
        itemBuilder: (context, i) => InteractiveViewer(
          maxScale: 4,
          child: Center(child: _ticketImage(context, widget.urls[i], widget.token, BoxFit.contain, onDark: true)),
        ),
      ),
    );
  }
}

String ticketStatusLabel(String s) => switch (s) {
      'in_progress' => 'In Progress'.tr,
      'resolved' => 'Resolved'.tr,
      'closed' => 'Closed'.tr,
      _ => 'Open'.tr,
    };

Color _ticketStatusColor(String s) => switch (s) {
      'resolved' || 'closed' => Colors.green,
      'in_progress' => Colors.orange,
      _ => AppTheme.primaryBlue,
    };

String _ticketDate(dynamic v) {
  final d = DateTime.tryParse((v ?? '').toString())?.toLocal();
  if (d == null) return '';
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '${d.day} ${m[d.month - 1]}, $h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'AM' : 'PM'}';
}

/// The rider's own tickets from the server. Used to show three hard-coded
/// sample tickets ("#TKT1234 Driver was rude" …) to every rider.
class MyTicketsScreen extends StatefulWidget {
  /// Opened from a trip's help: a new ticket from here is tied to that ride.
  final String? rideId;
  final String? rideAt;
  const MyTicketsScreen({super.key, this.rideId, this.rideAt});

  @override
  State<MyTicketsScreen> createState() => _MyTicketsScreenState();
}

class _MyTicketsScreenState extends State<MyTicketsScreen> {
  List<Map<String, dynamic>> _tickets = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    final res = await ApiService.orOffline(ApiService.getSupportTickets);
    if (!mounted) return;
    final list = res['tickets'];
    setState(() {
      _loading = false;
      if (list is List) {
        _tickets = list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      } else {
        _error = res['offline'] == true
            ? ApiService.offlineMessage.tr
            : (res['error'] ?? 'Could not load your tickets'.tr).toString();
      }
    });
  }

  Future<void> _newTicket() async {
    final sent = await Navigator.push<bool>(context, MaterialPageRoute(
        builder: (_) => CreateTicketScreen(rideId: widget.rideId, rideAt: widget.rideAt)));
    if (sent == true) _load();
  }

  Widget _card(Map<String, dynamic> t) {
    final status = (t['status'] ?? 'open').toString();
    final color = _ticketStatusColor(status);
    final msgs = (t['messages'] as List?) ?? const [];
    final adminReplied = msgs.any((m) => m is Map && m['sender'] != 'user');
    // A lost-item report: the last answer may be the ride's captain's.
    final lastOther = msgs.lastWhere((m) => m is Map && m['sender'] != 'user', orElse: () => null);
    final captainReplied = lastOther is Map && lastOther['sender'] == 'driver';
    return InkWell(
      key: ValueKey('ticket-${t['id']}'),
      borderRadius: BorderRadius.circular(12),
      onTap: () async {
        await Navigator.push(context, MaterialPageRoute(builder: (_) => TicketDetailScreen(ticketId: t['id'].toString())));
        if (mounted) _load();
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: Premium.cardBox(context, r: 18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            PremiumIcon(Icons.confirmation_number_rounded, color: color, size: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Text((t['subject'] ?? '').toString(),
                  style: Premium.body(context, size: 15.5, weight: FontWeight.w800), maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
              child: Text(ticketStatusLabel(status),
                  style: TextStyle(
                      // The logo blue is too dark to read on the dark theme.
                      color: color == AppTheme.primaryBlue ? Premium.accent(context) : color,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.2)),
            ),
          ]),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(left: 52),
            child: Row(children: [
              Flexible(child: Text(_ticketDate(t['updatedAt'] ?? t['createdAt']), style: Premium.label(context, size: 12))),
              if (ticketAttachments(t).isNotEmpty) ...[
                const SizedBox(width: 10),
                Icon(Icons.attach_file_rounded, size: 14, color: Premium.muted(context)),
                Text('${ticketAttachments(t).length}', style: Premium.label(context, size: 12)),
              ],
            ]),
          ),
          if (adminReplied) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 52),
              child: Text(captainReplied ? 'Your captain replied — tap to read'.tr : 'Support replied — tap to read'.tr,
                  style: TextStyle(fontSize: 12.5, color: Premium.accent(context), fontWeight: FontWeight.w700)),
            ),
          ],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget body;
    if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (_error != null) {
      body = Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: _load, child: Text('Retry'.tr)),
        ]),
      );
    } else if (_tickets.isEmpty) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const PremiumIcon(Icons.support_agent_rounded, size: 64),
            const SizedBox(height: 14),
            Text('No tickets yet'.tr, style: Premium.title(context, size: 18)),
            const SizedBox(height: 6),
            Text('Raise a ticket and our team will reply here.'.tr,
                style: TextStyle(color: Premium.muted(context)), textAlign: TextAlign.center),
            const SizedBox(height: 16),
            ElevatedButton(onPressed: _newTicket, child: Text('Create ticket'.tr)),
          ]),
        ),
      );
    } else {
      body = RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.all(16), children: [for (final t in _tickets) _card(t)]),
      );
    }
    return Scaffold(
      backgroundColor: Premium.page(context),
      appBar: AppBar(
        title: Text('My Tickets'.tr, style: Premium.title(context, size: 20)),
        elevation: 0,
        backgroundColor: Premium.page(context),
        surfaceTintColor: Colors.transparent,
        actions: [IconButton(icon: const Icon(Icons.add), tooltip: 'New ticket'.tr, onPressed: _newTicket)],
      ),
      body: body,
    );
  }
}

/// One ticket's conversation with Gora Support, with a reply box.
class TicketDetailScreen extends StatefulWidget {
  final String ticketId;
  const TicketDetailScreen({super.key, required this.ticketId});

  @override
  State<TicketDetailScreen> createState() => _TicketDetailScreenState();
}

class _TicketDetailScreenState extends State<TicketDetailScreen> {
  Map<String, dynamic>? _ticket;
  String? _error;
  bool _sending = false;
  final _reply = TextEditingController();
  // The rider's token, for the private screenshot files.
  String? _token;
  bool _tokenReady = false;

  @override
  void initState() {
    super.initState();
    _load();
    ApiService.getToken().then((t) {
      if (mounted) setState(() { _token = t; _tokenReady = true; });
    }, onError: (_) {
      if (mounted) setState(() => _tokenReady = true);
    });
  }

  @override
  void dispose() {
    _reply.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    // Back to the spinner while a Retry is out.
    if (_error != null) setState(() => _error = null);
    // A request with no answer threw here and left the spinner up for good —
    // the Retry below never showed.
    final res = await ApiService.orOffline(() => ApiService.getSupportTicket(widget.ticketId));
    if (!mounted) return;
    setState(() {
      if (res['ticket'] is Map) {
        _ticket = Map<String, dynamic>.from(res['ticket'] as Map);
        _error = null;
      } else {
        _error = res['offline'] == true
            ? ApiService.offlineMessage.tr
            : (res['error'] ?? 'Could not load this ticket'.tr).toString();
      }
    });
  }

  Future<void> _send() async {
    final text = _reply.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    final res = await ApiService.orOffline(() => ApiService.replySupportTicket(widget.ticketId, text));
    if (!mounted) return;
    setState(() => _sending = false);
    if (res['ticket'] is Map) {
      _reply.clear();
      setState(() => _ticket = Map<String, dynamic>.from(res['ticket'] as Map));
    } else {
      // The reply stays in the box, ready to send again.
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const ValueKey('reply-failed'),
        content: Text(res['offline'] == true ? ApiService.offlineMessage.tr : (res['error'] ?? 'Could not send'.tr).toString()),
        action: SnackBarAction(label: 'Retry'.tr, onPressed: _send),
        persist: false,
      ));
    }
  }

  Widget _bubble(Map m) {
    final mine = m['sender'] == 'user';
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 320),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: mine ? Premium.tint(context, Premium.accent(context)) : Colors.grey.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // 'driver': the ride's captain answering a lost-item report.
          Text(mine ? 'You'.tr : m['sender'] == 'driver' ? 'Your captain'.tr : 'Gora Support'.tr,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text((m['message'] ?? '').toString(), style: const TextStyle(fontSize: 14.5)),
          const SizedBox(height: 4),
          Text(_ticketDate(m['sentAt']), style: TextStyle(fontSize: 11.5, color: Premium.muted(context))),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = _ticket;
    if (t == null) {
      return Scaffold(
        appBar: AppBar(title: Text('Ticket'.tr), elevation: 0),
        body: Center(
          child: _error == null
              ? const CircularProgressIndicator()
              : Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(_error!),
                  const SizedBox(height: 12),
                  OutlinedButton(onPressed: _load, child: Text('Retry'.tr)),
                ]),
        ),
      );
    }
    final status = (t['status'] ?? '').toString();
    final shots = ticketAttachments(t);
    return Scaffold(
      appBar: AppBar(title: Text((t['subject'] ?? 'Ticket'.tr).toString()), elevation: 0),
      body: Column(children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          color: _ticketStatusColor(status).withValues(alpha: 0.08),
          child: Text('Status: {status}'.trf({'status': ticketStatusLabel(status)}), style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (shots.isNotEmpty) TicketAttachmentStrip(urls: shots, token: _token, tokenReady: _tokenReady),
                for (final m in ((t['messages'] as List?) ?? const []).whereType<Map>()) _bubble(m),
              ],
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 8, 8),
            child: Row(children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('ticket-reply'),
                  controller: _reply,
                  minLines: 1,
                  maxLines: 4,
                  decoration: InputDecoration(hintText: 'Write a reply'.tr, border: const OutlineInputBorder()),
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                icon: _sending
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.send),
                tooltip: 'Send'.tr,
                onPressed: _sending ? null : _send,
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

class EnquiryScreen extends StatefulWidget {
  const EnquiryScreen({super.key});

  @override
  State<EnquiryScreen> createState() => _EnquiryScreenState();
}

class _EnquiryScreenState extends State<EnquiryScreen> {
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _phoneController = TextEditingController();
  final _messageController = TextEditingController();
  bool _sending = false;

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _phoneController.dispose();
    _messageController.dispose();
    super.dispose();
  }

  // Used to only show "submitted successfully" — nothing was sent. It now
  // reaches the admin as a support ticket.
  Future<void> _sendEnquiry() async {
    final msg = _messageController.text.trim();
    if (msg.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Please write your message'.tr)));
      return;
    }
    final contact = [
      if (_nameController.text.trim().isNotEmpty) 'Name: ${_nameController.text.trim()}',
      if (_phoneController.text.trim().isNotEmpty) 'Phone: ${_phoneController.text.trim()}',
      if (_emailController.text.trim().isNotEmpty) 'Email: ${_emailController.text.trim()}',
    ].join('\n');
    if (_sending) return;
    setState(() => _sending = true);
    final res = await ApiService.orOffline(() => ApiService.createSupportTicket(
      subject: 'Enquiry',
      message: contact.isEmpty ? msg : '$msg\n\n$contact',
      category: 'general',
    ));
    if (!mounted) return;
    setState(() => _sending = false);
    if (res['success'] == true) {
      final messenger = ScaffoldMessenger.of(context);
      Navigator.pop(context);
      messenger.showSnackBar(SnackBar(content: Text('Enquiry sent. We will reply in My Tickets.'.tr)));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const ValueKey('enquiry-failed'),
        content: Text(res['offline'] == true
            ? ApiService.offlineMessage.tr
            : (res['error'] ?? 'Could not send. Please try again.'.tr).toString()),
        action: SnackBarAction(label: 'Retry'.tr, onPressed: _sendEnquiry),
        persist: false,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Any Enquiry'.tr),
        elevation: 0,
        centerTitle: false,
      ),
      body: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Premium.tint(context, Premium.accent(context)),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, color: Premium.accent(context)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Have a custom request? Fill out the form below and our team will get back to you.'.tr,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              TextField(
                controller: _nameController,
                decoration: InputDecoration(
                  labelText: 'Full Name'.tr,
                  fillColor: Theme.of(context).cardColor,
                  filled: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  prefixIcon: const Icon(Icons.person_outline),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _emailController,
                keyboardType: TextInputType.emailAddress,
                decoration: InputDecoration(
                  labelText: 'Email Address'.tr,
                  fillColor: Theme.of(context).cardColor,
                  filled: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  prefixIcon: const Icon(Icons.email_outlined),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _phoneController,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(
                  labelText: 'Phone Number'.tr,
                  fillColor: Theme.of(context).cardColor,
                  filled: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  prefixIcon: const Icon(Icons.phone_outlined),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _messageController,
                maxLines: 5,
                decoration: InputDecoration(
                  labelText: 'Your Message'.tr,
                  fillColor: Theme.of(context).cardColor,
                  filled: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 24),
              ElevatedButton(
                onPressed: _sending ? null : _sendEnquiry,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primaryBlue,
                  minimumSize: const Size(double.infinity, 50),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: Text('Submit Enquiry'.tr, style: const TextStyle(fontSize: 16, color: Colors.white)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// WhatsApp wants the number in international form, digits only: an Indian
/// 10-digit number gets 91 in front.
String whatsappDigits(String raw) {
  final d = raw.replaceAll(RegExp(r'[^0-9]'), '');
  return d.length == 10 ? '91$d' : d;
}
