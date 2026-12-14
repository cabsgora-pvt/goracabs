import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../config/app_version.dart';
import '../../../core/constants/app_colors.dart';
import '../../../l10n/l10n.dart';
import '../../../providers/driver_provider.dart';
import '../../../providers/theme_provider.dart';
import '../../../services/driver_api_service.dart' show sessionEndReason;
import '../../../services/session.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../onboarding/language_pick_page.dart';
import '../../vehicles/my_vehicles_page.dart';
import '../../../services/app_links.dart';
import '../../ride/widgets/voice_settings_card.dart';

class SettingsPage extends StatelessWidget {
  static const route = '/settings';
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = context.watch<ThemeProvider>();
    // Hire a Driver: no vehicle of their own, so no "My vehicles".
    var driverOnly = false;
    try {
      driverOnly = context.watch<DriverProvider>().driverOnly;
    } catch (_) {} // no profile provider above (a test)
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

            if (driverOnly)
              CapMenuGroup(title: 'Your service'.tr, children: [
                CapMenuRow(
                  key: const ValueKey('settings-driver-only'),
                  icon: Icons.person_pin_rounded,
                  label: 'Hire a Driver'.tr,
                  sub: "You drive customers' own cars".tr,
                ),
              ])
            else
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
              // The published pages (C1 links), not a copy kept in the app.
              CapMenuRow(key: const ValueKey('settings-privacy'), icon: Icons.privacy_tip_outlined, label: 'Privacy Policy'.tr,
                  trailing: const Icon(Icons.open_in_new_rounded, size: 18), onTap: () => AppLinks.openPrivacy(context)),
              CapMenuRow(key: const ValueKey('settings-terms'), icon: Icons.description_outlined, label: 'Terms of Service'.tr,
                  trailing: const Icon(Icons.open_in_new_rounded, size: 18), onTap: () => AppLinks.openTerms(context)),
            ]),

            CapMenuGroup(title: 'Account'.tr, children: [
              const LogoutAllDevicesRow(),
              CapMenuRow(
                icon: Icons.person_remove_outlined,
                label: 'Delete account'.tr,
                sub: 'Ask the admin to delete your account'.tr,
                onTap: () => Navigator.pushNamed(context, '/delete-account'),
              ),
            ]),

            CapMenuGroup(title: 'About'.tr, children: [
              // Showed a hard-coded "1.0.0" and both rows did nothing.
              // No store link for this platform (C1): no store rows to tap.
              CapMenuRow(key: const ValueKey('settings-version'), icon: Icons.info_outline_rounded,
                  label: 'App version {v}'.trf({'v': appVersion}),
                  onTap: AppLinks.current.storeUrl.isEmpty ? null : () => openStorePage(context)),
              if (AppLinks.current.storeUrl.isNotEmpty)
                CapMenuRow(key: const ValueKey('settings-rate'), icon: Icons.star_outline_rounded, label: 'Rate the app'.tr,
                    onTap: () => openStorePage(context)),
            ]),
          ],
        ),
      ),
    );
  }
}

/// "Log out from all devices": one account signs in on one phone at a time,
/// and this ends every session — the other phones' and this one's. It
/// confirms first; on the server's {success: true} this phone signs out like
/// Logout (online service stopped, session cleared, login screen). A refusal
/// or no connection leaves the driver signed in, with the reason.
class LogoutAllDevicesRow extends StatefulWidget {
  const LogoutAllDevicesRow({super.key});

  @override
  State<LogoutAllDevicesRow> createState() => _LogoutAllDevicesRowState();
}

class _LogoutAllDevicesRowState extends State<LogoutAllDevicesRow> {
  bool _busy = false;

  Future<void> _run() async {
    if (_busy) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('logout-all-dialog'),
        icon: const Icon(Icons.devices_other_rounded, color: AppColors.red, size: 32),
        title: Text('Log out from all devices?'.tr),
        content: Text(
            'You will be signed out on every phone, this one too. You can sign in again with your mobile number.'.tr),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel'.tr)),
          TextButton(
            key: const ValueKey('logout-all-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.red),
            child: Text('Log out'.tr),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    String? error;
    try {
      final res = await Session.logoutAll(context: context);
      final status = res['_status'];
      // This session had already ended (signed in on another phone): the
      // phone is being signed out with that reason — no second message.
      final ended = status is int && sessionEndReason(status, res) != null;
      if (!ended && res['success'] != true) {
        final e = (res['error'] ?? '').toString().trim();
        error = e.isNotEmpty ? e : 'Could not log out from all devices. Please try again.'.tr;
      }
    } catch (_) {
      error = 'Could not log out from all devices. Check your internet and try again.'.tr;
    }
    if (mounted) setState(() => _busy = false);
    if (error != null) {
      messenger.showSnackBar(SnackBar(content: Text(error), backgroundColor: AppColors.red));
    }
  }

  @override
  Widget build(BuildContext context) => CapMenuRow(
        key: const ValueKey('settings-logout-all'),
        icon: Icons.devices_other_rounded,
        label: 'Log out from all devices'.tr,
        sub: 'Sign out on every phone, this one too'.tr,
        trailing: _busy
            ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Cap.accent))
            : null,
        onTap: _busy ? null : _run,
      );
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

/// This platform's store page (C1, [AppLinks.storeUrl]): on Android the Play
/// Store app first when the link is the Play listing, else the link itself.
Future<void> openStorePage(BuildContext context) async {
  final url = AppLinks.current.storeUrl;
  if (url.isEmpty) return;
  final uris = [
    if (platformName() == 'android' && url.contains('play.google.com')) Uri.parse('market://details?id=$kPlayStoreId'),
    Uri.parse(url),
  ];
  for (final u in uris) {
    try {
      if (await openStoreImpl(u)) return;
    } catch (_) {}
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open the store'.tr)));
  }
}

/// Opens a store link outside the app. A seam for tests.
@visibleForTesting
Future<bool> Function(Uri uri) openStoreImpl = (u) => launchUrl(u, mode: LaunchMode.externalApplication);
