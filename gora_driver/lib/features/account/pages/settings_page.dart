import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../config/app_version.dart';
import '../../../l10n/l10n.dart';
import '../../../providers/theme_provider.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../onboarding/language_pick_page.dart';
import '../../vehicles/my_vehicles_page.dart';
import 'legal_pages.dart';
import '../../ride/widgets/voice_settings_card.dart';

class SettingsPage extends StatelessWidget {
  static const route = '/settings';
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeProvider>();
    // Rebuilt on a language change made from here.
    return ListenableBuilder(
      listenable: L10n.instance,
      builder: (context, _) => Scaffold(
        appBar: capAppBar('Settings'.tr),
        backgroundColor: Cap.tile,
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
          children: [
            CapMenuGroup(title: 'Language'.tr, children: [
              CapMenuRow(
                key: const ValueKey('settings-language'),
                icon: Icons.translate_rounded,
                label: 'App language'.tr,
                sub: L10n.supported[L10n.code],
                onTap: () => Navigator.push(context, MaterialPageRoute(
                  settings: const RouteSettings(name: LanguagePickPage.route),
                  builder: (_) => const LanguagePickPage(),
                )),
              ),
            ]),

            CapMenuGroup(title: 'Appearance'.tr, children: [
              _ThemeRow(mode: ThemeMode.light, icon: Icons.light_mode_outlined, label: 'Light'.tr, current: theme.choice),
              _ThemeRow(mode: ThemeMode.dark, icon: Icons.dark_mode_outlined, label: 'Dark'.tr, current: theme.choice),
              _ThemeRow(
                mode: ThemeMode.system,
                icon: Icons.brightness_auto_outlined,
                label: 'Same as phone'.tr,
                sub: "Follows your phone's light or dark setting".tr,
                current: theme.choice,
              ),
            ]),

            CapMenuGroup(title: 'Vehicle'.tr, children: [
              CapMenuRow(
                key: const ValueKey('settings-vehicles'),
                icon: Icons.directions_car_outlined,
                label: 'My vehicles'.tr,
                sub: 'Add a vehicle or choose the one you drive'.tr,
                onTap: () => Navigator.pushNamed(context, MyVehiclesPage.route),
              ),
            ]),

            CapSectionTitle('Navigation'.tr, padding: const EdgeInsets.fromLTRB(4, 18, 4, 8)),
            const VoiceSettingsCard(),

            CapMenuGroup(title: 'Legal'.tr, children: [
              CapMenuRow(icon: Icons.help_outline_rounded, label: 'FAQ'.tr, onTap: () => Navigator.pushNamed(context, '/faq')),
              CapMenuRow(icon: Icons.privacy_tip_outlined, label: 'Privacy Policy'.tr, onTap: () => Navigator.pushNamed(context, PrivacyPolicyPage.route)),
              CapMenuRow(icon: Icons.description_outlined, label: 'Terms of Service'.tr, onTap: () => Navigator.pushNamed(context, TermsPage.route)),
            ]),

            CapMenuGroup(title: 'Account'.tr, children: [
              CapMenuRow(
                icon: Icons.person_remove_outlined,
                label: 'Delete account'.tr,
                sub: 'Ask the admin to delete your account'.tr,
                onTap: () => Navigator.pushNamed(context, '/delete-account'),
              ),
            ]),

            CapMenuGroup(title: 'About'.tr, children: [
              // Showed a hard-coded "1.0.0" and both rows did nothing.
              CapMenuRow(icon: Icons.info_outline_rounded, label: 'App version {v}'.trf({'v': appVersion}), onTap: () => openStorePage(context)),
              CapMenuRow(icon: Icons.star_outline_rounded, label: 'Rate the app'.tr, onTap: () => openStorePage(context)),
            ]),
          ],
        ),
      ),
    );
  }
}

/// One Appearance choice: Light, Dark or Same as phone, with a radio mark.
class _ThemeRow extends StatelessWidget {
  final ThemeMode mode;
  final IconData icon;
  final String label;
  final String? sub;
  final ThemeMode current;
  const _ThemeRow({required this.mode, required this.icon, required this.label, this.sub, required this.current});

  @override
  Widget build(BuildContext context) {
    final on = mode == current;
    return Semantics(
      selected: on,
      child: CapMenuRow(
        key: ValueKey('theme-${mode.name}'),
        icon: icon,
        label: label,
        sub: sub,
        trailing: Icon(on ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
            color: on ? Cap.accent : Cap.muted, size: 22),
        onTap: on ? null : () => context.read<ThemeProvider>().setChoice(mode),
      ),
    );
  }
}

/// Gora Captain's Play Store page (the Play Store app, else the browser).
const kPlayStoreId = 'com.gora.gora_driver';

Future<void> openStorePage(BuildContext context) async {
  final market = Uri.parse('market://details?id=$kPlayStoreId');
  final web = Uri.parse('https://play.google.com/store/apps/details?id=$kPlayStoreId');
  try {
    if (await launchUrl(market, mode: LaunchMode.externalApplication)) return;
  } catch (_) {}
  try {
    if (await launchUrl(web, mode: LaunchMode.externalApplication)) return;
  } catch (_) {}
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open the Play Store'.tr)));
  }
}
