import 'package:flutter/material.dart';
import '../../../config/app_config.dart';
import '../../../l10n/l10n.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../services/app_links.dart';

/// A page on the live site (goraadmin app/privacy, app/terms) — the public
/// link the Play Store listing uses too.
String legalWebUrl(String path) => '${AppConfig.serverBaseUrl}$path';

/// The Privacy Policy and Terms are the published pages (C1 `links`, opened
/// by [AppLinks.openPrivacy] / [AppLinks.openTerms]); the app no longer keeps
/// its own, older copy of the text. These routes stay for anything that still
/// opens '/privacy' or '/terms': a short page with the link.
class PrivacyPolicyPage extends StatelessWidget {
  static const route = '/privacy';
  const PrivacyPolicyPage({super.key});
  @override
  Widget build(BuildContext context) => _LegalLinkPage(
        title: 'Privacy Policy',
        url: () => AppLinks.current.privacyUrl,
      );
}

class TermsPage extends StatelessWidget {
  static const route = '/terms';
  const TermsPage({super.key});
  @override
  Widget build(BuildContext context) => _LegalLinkPage(
        title: 'Terms of Service',
        url: () => AppLinks.current.termsUrl,
      );
}

class _LegalLinkPage extends StatelessWidget {
  final String title;
  final String Function() url;
  const _LegalLinkPage({required this.title, required this.url});
  @override
  Widget build(BuildContext context) {
    final link = url();
    return Scaffold(
      appBar: blueAppBar(title.tr),
      body: ListView(padding: const EdgeInsets.all(24), children: [
        Text('The latest version is published on our website.'.tr, style: const TextStyle(fontSize: 14.5, height: 1.45)),
        const SizedBox(height: 8),
        SelectableText(link, key: const ValueKey('legal_url'), style: TextStyle(color: Theme.of(context).hintColor, fontSize: 13)),
        const SizedBox(height: 20),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.icon(
            key: const ValueKey('legal_read_online'),
            onPressed: () => AppLinks.open(context, link),
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: Text('Open {title}'.trf({'title': title.tr})),
          ),
        ),
      ]),
    );
  }
}
