import 'package:flutter/material.dart';
import '../config/app_version.dart';
import 'legal_screens.dart';
import 'package:provider/provider.dart';
import '../theme/app_theme.dart';
import '../providers/theme_provider.dart';
import '../services/api_service.dart';
import '../utils/emergency_contacts_store.dart';
import '../utils/phone_input_formatter.dart';
import '../utils/store_links.dart';
import 'delete_account_screen.dart';
import '../widgets/premium.dart';
import '../widgets/ride_safety.dart' show autoShareModes, autoShareModeLabel, showAutoShareSheet;
import '../l10n/l10n.dart';
import 'language_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  // The admin's config: this platform's store page ("Rate us" only with one).
  Map<String, dynamic>? _cfg = ApiService.cachedAppConfig;

  // "Share my rides automatically" (widgets/ride_safety.dart): the rider's
  // choice, whether Gora texts the contacts itself, and how many there are.
  String _autoShare = 'off';
  bool _smsReady = false;
  int _contacts = 0;

  @override
  void initState() {
    super.initState();
    ApiService.getAppConfig().then((c) {
      if (mounted && c.isNotEmpty) setState(() => _cfg = c);
    }).catchError((_) {});
    _loadAutoShare();
  }

  void _applyAutoShare(Map<String, dynamic> r) {
    if (!mounted || r['error'] != null) return;
    setState(() {
      final m = (r['mode'] ?? 'off').toString();
      _autoShare = autoShareModes.contains(m) ? m : 'off';
      _smsReady = r['smsReady'] == true;
      final n = r['contacts'];
      _contacts = n is num ? n.toInt() : 0;
    });
  }

  Future<void> _loadAutoShare() async {
    try {
      _applyAutoShare(await ApiService.getAutoShare());
    } catch (_) {}
  }

  void _openContacts() => Navigator.push(context, MaterialPageRoute(builder: (_) => const EmergencyContactsScreen()))
      .then((_) => _loadAutoShare());

  Future<void> _pickAutoShare() async {
    final m = await showAutoShareSheet(context,
        current: _autoShare, smsReady: _smsReady, contacts: _contacts, onAddContacts: _openContacts);
    if (m == null || m == _autoShare || !mounted) return;
    final prev = _autoShare;
    setState(() => _autoShare = m);
    Map<String, dynamic> res;
    try {
      res = await ApiService.setAutoShare(m);
    } catch (_) {
      res = {'error': 'offline'};
    }
    if (!mounted) return;
    if (res['error'] != null) {
      setState(() => _autoShare = prev);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Could not save. Please try again.'.tr)));
    } else {
      _applyAutoShare(res);
    }
  }

  @override
  Widget build(BuildContext context) {
    final themeProv = context.watch<ThemeProvider>();
    final storeUrl = riderStoreUrl(_cfg);
    return Scaffold(
      backgroundColor: Premium.page(context),
      appBar: AppBar(
        title: Text('Settings'.tr, style: Premium.title(context, size: 20)),
        elevation: 0,
        centerTitle: false,
        backgroundColor: Premium.page(context),
        surfaceTintColor: Colors.transparent,
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          PremiumSection('App Preferences'.tr, padding: const EdgeInsets.fromLTRB(20, 8, 20, 10)),
          _group([
            _buildSettingTile(
              Icons.translate_rounded,
              'Language'.tr,
              L10n.supported[L10n.code] ?? 'English',
              () => Navigator.push(context, MaterialPageRoute(builder: (_) => const LanguageScreen())),
            ),
            // Light / Dark / same as the phone.
            _buildSettingTile(
              themeProv.mode == ThemeMode.dark
                  ? Icons.dark_mode_rounded
                  : themeProv.mode == ThemeMode.system ? Icons.brightness_auto_rounded : Icons.light_mode_rounded,
              'Appearance'.tr,
              _modeLabel(themeProv.mode),
              () => _pickAppearance(themeProv.mode),
            ),
            _buildSettingTile(
              Icons.contacts_rounded,
              'Emergency Contacts'.tr,
              'Manage SOS contacts'.tr,
              _openContacts,
            ),
            _buildSettingTile(
              Icons.share_location_rounded,
              'Share my rides automatically'.tr,
              autoShareModeLabel(_autoShare).tr,
              _pickAutoShare,
              key: const ValueKey('settings-auto-share'),
            ),
          ]),
          PremiumSection('Legal'.tr),
          _group([
            _buildSettingTile(
              Icons.shield_rounded,
              'Privacy Policy'.tr,
              'Read our privacy policy'.tr,
              () => openPrivacyPolicy(context),
            ),
            _buildSettingTile(
              Icons.description_rounded,
              'Terms & Conditions'.tr,
              'Read terms of service'.tr,
              () => openTerms(context),
            ),
          ]),
          PremiumSection('About'.tr),
          _group([
            _buildSettingTile(
              Icons.info_rounded,
              'About Gora Cabs'.tr,
              'Version {v}'.trf({'v': kAppVersion}),
              () => showAboutGora(context),
            ),
            // Only with a store page for this platform (never Google Play on
            // an iPhone).
            if (storeUrl.isNotEmpty)
              _buildSettingTile(
                Icons.star_rounded,
                'Rate Us'.tr,
                StoreLinks.platform == StorePlatform.ios ? 'Rate us on the App Store'.tr : 'Rate us on Play Store'.tr,
                () => openRiderStorePage(context),
                key: const ValueKey('settings-rate-us'),
              ),
            _buildSettingTile(
              Icons.ios_share_rounded,
              'Share App'.tr,
              'Invite friends to Gora Cabs'.tr,
              () => shareRiderApp(context),
              key: const ValueKey('settings-share-app'),
            ),
          ]),
          const SizedBox(height: 12),
          _group([
            _buildSettingTile(
              Icons.delete_outline_rounded,
              'Delete Account'.tr,
              'Ask us to close your account'.tr,
              () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DeleteAccountScreen())),
              color: Colors.red,
            ),
          ]),
          const SizedBox(height: 16),
          Center(child: Text('Gora Cabs · v$kAppVersion', style: Premium.label(context, size: 11.5))),
        ],
      ),
    );
  }

  static String _modeLabel(ThemeMode m) =>
      m == ThemeMode.dark ? 'Dark'.tr : m == ThemeMode.system ? 'Same as phone'.tr : 'Light'.tr;

  /// Appearance sheet: Light, Dark, or follow the phone's setting.
  void _pickAppearance(ThemeMode current) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Premium.page(context),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) {
        Widget opt(ThemeMode m, IconData icon) {
          final sel = m == current;
          return ListTile(
            key: ValueKey('appearance-${m.name}'),
            leading: PremiumIcon(icon, size: 40),
            title: Text(_modeLabel(m), style: Premium.body(ctx, size: 15.5, weight: FontWeight.w700)),
            trailing: Icon(sel ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                color: sel ? Premium.accent(ctx) : Premium.muted(ctx)),
            onTap: () {
              Navigator.pop(ctx);
              context.read<ThemeProvider>().setMode(m);
            },
          );
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 16, 4, 12),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text('Appearance'.tr, style: Premium.title(ctx, size: 20)),
              ),
              opt(ThemeMode.light, Icons.light_mode_rounded),
              opt(ThemeMode.dark, Icons.dark_mode_rounded),
              opt(ThemeMode.system, Icons.brightness_auto_rounded),
            ]),
          ),
        );
      },
    );
  }

  /// One rounded card holding a group of rows, with hairlines between them.
  Widget _group(List<Widget> rows) => PremiumCard(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 1, indent: 70, endIndent: 16, color: Premium.hairline(context)),
            rows[i],
          ],
        ]),
      );

  Widget _buildSettingTile(IconData icon, String title, String subtitle, VoidCallback onTap, {Color? color, Key? key}) {
    return ListTile(
      key: key,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      leading: PremiumIcon(icon, color: color, size: 40),
      title: Text(title, style: Premium.body(context, size: 15, weight: FontWeight.w700, color: color)),
      subtitle: Text(subtitle, style: Premium.label(context, size: 12)),
      trailing: Icon(Icons.chevron_right_rounded, size: 22, color: Premium.muted(context)),
      onTap: onTap,
    );
  }

}

class EmergencyContactsScreen extends StatefulWidget {
  const EmergencyContactsScreen({super.key});

  @override
  State<EmergencyContactsScreen> createState() => _EmergencyContactsScreenState();
}

/// The rider's emergency contacts, kept on the server (and cached on the
/// phone for SOS when offline) — see EmergencyContactsStore.
class _EmergencyContactsScreenState extends State<EmergencyContactsScreen> {
  List<Map<String, String>> _contacts = [];
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // The cached list at once, then the server's.
    EmergencyContactsStore.load().then((c) {
      if (mounted && _loading) setState(() => _contacts = c);
    });
    _sync();
  }

  Future<void> _sync() async {
    final c = await EmergencyContactsStore.sync();
    if (mounted) setState(() { _contacts = c; _loading = false; });
  }

  void _say(String msg) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  Future<void> _remove(Map<String, String> contact) async {
    if (_busy) return;
    setState(() => _busy = true);
    final err = await EmergencyContactsStore.remove(contact);
    final list = await EmergencyContactsStore.load();
    if (!mounted) return;
    setState(() { _busy = false; _contacts = list; });
    if (err != null) _say(err.tr);
  }

  @override
  Widget build(BuildContext context) {
    final full = _contacts.length >= EmergencyContactsStore.maxContacts;
    return Scaffold(
      appBar: AppBar(
        title: Text('Emergency Contacts'.tr),
        backgroundColor: AppTheme.primaryBlue,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Add contact'.tr,
            onPressed: full || _busy ? null : _showAddContactDialog,
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: _loading && _contacts.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _contacts.isEmpty
          ? Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.contacts_outlined, size: 80, color: Premium.muted(context).withValues(alpha: 0.5)),
                  const SizedBox(height: 16),
                  Text('No emergency contacts added'.tr, style: TextStyle(fontSize: 16, color: Premium.muted(context))),
                  const SizedBox(height: 20),
                  ElevatedButton.icon(
                    onPressed: _showAddContactDialog,
                    icon: const Icon(Icons.add),
                    label: Text('Add Contact'.tr),
                    style: ElevatedButton.styleFrom(backgroundColor: AppTheme.primaryBlue),
                  ),
                ],
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: _contacts.length + 1,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (_, i) {
                if (i == _contacts.length) {
                  return Text(
                    full
                        ? 'You can keep up to {n} contacts.'.trf({'n': EmergencyContactsStore.maxContacts})
                        : 'Saved to your Gora account, so they move with you to a new phone.'.tr,
                    style: TextStyle(fontSize: 12, color: Premium.muted(context)),
                  );
                }
                final contact = _contacts[i];
                final synced = (contact['id'] ?? '').isNotEmpty;
                return Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Theme.of(context).cardColor,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Theme.of(context).dividerColor),
                  ),
                  child: Row(
                    children: [
                      CircleAvatar(
                        radius: 28,
                        backgroundColor: AppTheme.primaryBlue.withAlpha(30),
                        child: Icon(Icons.person, color: Premium.accent(context), size: 28),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(contact['name'] ?? '', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                            const SizedBox(height: 4),
                            Text(contact['phone'] ?? '', style: TextStyle(fontSize: 13, color: Premium.muted(context))),
                            if ((contact['relation'] ?? '').isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(contact['relation']!.tr, style: TextStyle(fontSize: 12, color: Premium.muted(context))),
                            ],
                            if (!synced)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text('Saved on this phone — syncs when online'.tr,
                                    style: TextStyle(fontSize: 11.5, color: Premium.muted(context))),
                              ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Remove'.tr,
                        onPressed: _busy ? null : () => _remove(contact),
                        icon: const Icon(Icons.delete_outline, color: Colors.red),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }

  void _showAddContactDialog() {
    final nameController = TextEditingController();
    final phoneController = TextEditingController();
    final relationController = TextEditingController();
    String? error;
    bool saving = false;

    showDialog(
      context: context,
      builder: (dctx) => StatefulBuilder(builder: (dctx, setD) => AlertDialog(
        title: Text('Add Emergency Contact'.tr),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                textCapitalization: TextCapitalization.words,
                decoration: InputDecoration(
                  labelText: 'Name'.tr,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('sos-contact-phone'),
                controller: phoneController,
                keyboardType: TextInputType.phone,
                inputFormatters: const [IndianPhoneInputFormatter()],
                decoration: InputDecoration(
                  labelText: 'Mobile number'.tr,
                  prefixText: '+91 ',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: relationController,
                decoration: InputDecoration(
                  labelText: 'Relation'.tr,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
              if (error != null) ...[
                const SizedBox(height: 10),
                Text(error!.tr, style: const TextStyle(color: Colors.red, fontSize: 12.5)),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx), child: Text('Cancel'.tr)),
          ElevatedButton(
            key: const ValueKey('sos-contact-add'),
            onPressed: saving ? null : () async {
              setD(() { saving = true; error = null; });
              final err = await EmergencyContactsStore.add(
                nameController.text, phoneController.text,
                relation: relationController.text.trim().isEmpty ? 'Other' : relationController.text.trim(),
              );
              if (err != null) {
                if (dctx.mounted) setD(() { saving = false; error = err; });
                return;
              }
              if (dctx.mounted) Navigator.pop(dctx);
              final list = await EmergencyContactsStore.load();
              if (mounted) setState(() => _contacts = list);
            },
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.primaryBlue),
            child: Text('Add'.tr, style: const TextStyle(color: Colors.white)),
          ),
        ],
      )),
    );
  }
}
