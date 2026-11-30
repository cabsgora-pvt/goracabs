import 'package:flutter/material.dart';
import '../../l10n/l10n.dart';
import '../../services/support_contact.dart';
import '../../utils/call_util.dart';
import '../../widgets/captain_ui/captain_ui.dart';

/// Call / WhatsApp / Email rows for Gora's support, from the admin's App
/// Config → Support. Only what is set is shown; with nothing set the card is
/// not there at all (no made-up number or address).
class SupportContactCard extends StatefulWidget {
  final String? title;

  /// Already read (the sheet of [showSupportContact]); otherwise the card
  /// reads it itself.
  final SupportContact? contact;
  const SupportContactCard({super.key, this.title, this.contact});

  @override
  State<SupportContactCard> createState() => _SupportContactCardState();
}

class _SupportContactCardState extends State<SupportContactCard> {
  SupportContact? _c;

  @override
  void initState() {
    super.initState();
    _c = widget.contact;
    if (_c != null) return;
    SupportContact.load().then((c) {
      if (mounted) setState(() => _c = c);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (c == null || c.isEmpty) return const SizedBox.shrink();
    final wa = c.whatsapp.isEmpty ? null : whatsAppUri(c.whatsapp);
    final rows = <Widget>[
      if (c.phone.isNotEmpty)
        CapMenuRow(
          key: const ValueKey('support-call'),
          icon: Icons.call_outlined,
          label: 'Call support'.tr,
          sub: c.phone,
          onTap: () => dialPhone(c.phone, context: context),
        ),
      if (wa != null)
        CapMenuRow(
          key: const ValueKey('support-whatsapp'),
          icon: Icons.chat_outlined,
          label: 'WhatsApp support'.tr,
          sub: c.whatsapp,
          onTap: () => openContact(wa, c.whatsapp, context: context),
        ),
      if (c.email.isNotEmpty)
        CapMenuRow(
          key: const ValueKey('support-email'),
          icon: Icons.mail_outline_rounded,
          label: 'Email support'.tr,
          sub: c.email,
          onTap: () => openContact(Uri(scheme: 'mailto', path: c.email), c.email, context: context),
        ),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    return CapMenuGroup(title: widget.title ?? 'Contact Gora'.tr, children: rows);
  }
}

/// Where the registration and review screens' "Contact support" pointed
/// before there was an App Config → Support (and still does without one).
const fallbackSupportEmail = 'support@goracabs.com';

/// "Contact support" on screens with no support page of their own (an
/// application under review or rejected): the admin's call / WhatsApp / email
/// rows in a sheet, or the support email when none is set. Waits at most a
/// few seconds for the server, then uses what this app run last read.
Future<void> showSupportContact(BuildContext context) async {
  final c = await SupportContact.load()
      .timeout(const Duration(seconds: 4), onTimeout: () => SupportContact.last ?? const SupportContact());
  if (!context.mounted) return;
  final wa = c.whatsapp.isEmpty ? null : whatsAppUri(c.whatsapp);
  if (c.phone.isEmpty && c.email.isEmpty && wa == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Support: {email}'.trf({'email': fallbackSupportEmail}))),
    );
    return;
  }
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: Cap.tile,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    builder: (_) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: SupportContactCard(key: const ValueKey('support-sheet'), contact: c),
      ),
    ),
  );
}
