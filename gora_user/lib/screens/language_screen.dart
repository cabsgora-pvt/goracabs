import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../widgets/premium.dart';
import '../widgets/ride_ui/ride_ui.dart';
import 'home_screen.dart';

/// Settings → Language: every language in L10n.supported. Picking one saves it and reopens
/// the home screen so every screen is read again in the new language.
class LanguageScreen extends StatelessWidget {
  const LanguageScreen({super.key});

  Future<void> _pick(BuildContext context, String code) async {
    if (code == L10n.code) {
      Navigator.pop(context);
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    await L10n.instance.set(code);
    nav.pushAndRemoveUntil(MaterialPageRoute(builder: (_) => const HomeScreen()), (_) => false);
    messenger.showSnackBar(SnackBar(content: Text('Language changed'.tr)));
  }

  @override
  Widget build(BuildContext context) {
    Widget option(String code, String name, String hint) {
      final sel = L10n.code == code;
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Material(
          color: RideUi.surface(context),
          borderRadius: BorderRadius.circular(18),
          child: InkWell(
            key: ValueKey('lang-$code'),
            borderRadius: BorderRadius.circular(18),
            onTap: () => _pick(context, code),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: sel ? RideUi.accent(context) : RideUi.divider(context), width: sel ? 2 : 1),
              ),
              child: Row(children: [
                Container(
                  width: 48,
                  height: 48,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: RideUi.tile(context), borderRadius: BorderRadius.circular(14)),
                  child: Text(L10n.glyphs[code] ?? 'A', style: RideUi.title(context, size: 22)),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(name, style: RideUi.title(context, size: 19)),
                    Text(hint, style: RideUi.caption(context, size: 12.5)),
                  ]),
                ),
                Icon(sel ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                    color: sel ? RideUi.accent(context) : RideUi.muted(context), size: 26),
              ]),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Premium.page(context),
      appBar: AppBar(
        title: Text('Language'.tr, style: Premium.title(context, size: 20)),
        elevation: 0,
        centerTitle: false,
        backgroundColor: Premium.page(context),
        surfaceTintColor: Colors.transparent,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Text('Choose your language'.tr, style: RideUi.title(context, size: 24)),
          const SizedBox(height: 4),
          Text('The app will show text in the language you pick.'.tr, style: RideUi.caption(context, size: 13)),
          const SizedBox(height: 18),
          for (final e in L10n.supported.entries) option(e.key, e.value, L10n.englishNames[e.key] ?? e.value),
        ],
      ),
    );
  }
}
