import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../l10n/l10n.dart';
import '../../widgets/captain_ui/captain_ui.dart';
import 'onboarding_page.dart';

/// Whether the first-run language step was done on this install.
///
/// Fresh install: nothing saved → the splash opens [LanguagePickPage] before
/// onboarding/login. Picking a language (there, or later in Settings →
/// Language) marks it done, so it is never asked again — until the app is
/// reinstalled and its storage is gone.
class FirstRunLanguage {
  FirstRunLanguage._();
  static const key = 'driver_lang_chosen';

  static Future<bool> needed() async {
    try {
      final p = await SharedPreferences.getInstance();
      return p.getBool(key) != true;
    } catch (_) {
      return false; // storage unreadable: don't block the way in
    }
  }

  static Future<void> markDone() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(key, true);
    } catch (_) {}
  }
}

/// Re-reads every visible string after a language change.
///
/// MaterialApp rebuilds on L10n (lib/app/app.dart), but screens already on the
/// navigator stack only rebuild when something they depend on changes — and
/// `'…'.tr` is a plain lookup. Marking every element dirty once redraws the
/// whole stack in the new language without losing any screen's state.
void rebuildAllForLanguage() {
  final root = WidgetsBinding.instance.rootElement;
  if (root == null) return;
  void visit(Element e) {
    e.markNeedsBuild();
    e.visitChildren(visit);
  }
  root.visitChildren(visit);
}

/// Saves [code] as the app language, marks the first-run step done and
/// redraws every screen.
Future<void> chooseLanguage(String code) async {
  await L10n.instance.set(code);
  await FirstRunLanguage.markDone();
  rebuildAllForLanguage();
}

/// English / हिंदी as two big cards.
///
/// [firstRun] (from the splash on a fresh install): no back button; a tap
/// switches the page to that language at once and "Continue" goes on to
/// onboarding. From Settings: a tap saves it and returns.
class LanguagePickPage extends StatefulWidget {
  static const route = '/language';
  final bool firstRun;
  const LanguagePickPage({super.key, this.firstRun = false});

  @override
  State<LanguagePickPage> createState() => _LanguagePickPageState();
}

class _LanguagePickPageState extends State<LanguagePickPage> {
  bool _busy = false;

  Future<void> _pick(String code) async {
    if (_busy) return;
    if (!widget.firstRun) {
      final nav = Navigator.of(context);
      final messenger = ScaffoldMessenger.maybeOf(context);
      final changed = code != L10n.code;
      setState(() => _busy = true);
      await chooseLanguage(code);
      if (!mounted) return;
      nav.maybePop();
      if (changed) messenger?.showSnackBar(SnackBar(content: Text('Language changed'.tr)));
      return;
    }
    await chooseLanguage(code);
    if (mounted) setState(() {});
  }

  Future<void> _continue() async {
    if (_busy) return;
    setState(() => _busy = true);
    // Continue without a tap keeps English — still a choice made.
    await FirstRunLanguage.markDone();
    if (!mounted) return;
    Navigator.pushReplacementNamed(context, OnboardingPage.route);
  }

  @override
  Widget build(BuildContext context) {
    final body = ListView(
      padding: EdgeInsets.fromLTRB(20, widget.firstRun ? 28 : 8, 20, 24),
      children: [
        if (widget.firstRun) ...[
          Row(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.asset('assets/images/logo.png', width: 44, height: 44, fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const SizedBox(width: 44, height: 44)),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text('Gora Captain', maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: Cap.body(size: 15, weight: FontWeight.w800)),
            ),
          ]),
          const SizedBox(height: 28),
        ],
        // Both languages on the heading, so it reads for either driver.
        Text('Choose your language'.tr, style: Cap.title(size: 26)),
        if (L10n.isHindi) ...[
          const SizedBox(height: 2),
          Text('Choose your language', style: Cap.caption(size: 13)),
        ] else ...[
          const SizedBox(height: 2),
          Text('अपनी भाषा चुनें', style: Cap.caption(size: 13)),
        ],
        const SizedBox(height: 8),
        Text('The app will show text in the language you pick.'.tr, style: Cap.caption(size: 13.5)),
        const SizedBox(height: 22),
        _LanguageCard(code: 'en', name: 'English', hint: 'English', glyph: 'A', selected: L10n.code == 'en', onTap: () => _pick('en')),
        _LanguageCard(code: 'hi', name: 'हिंदी', hint: 'Hindi', glyph: 'अ', selected: L10n.code == 'hi', onTap: () => _pick('hi')),
        const SizedBox(height: 6),
        Text('You can change this later in Settings.'.tr, style: Cap.caption(size: 12.5)),
      ],
    );

    if (!widget.firstRun) {
      return Scaffold(
        backgroundColor: Cap.bg,
        appBar: capAppBar('Language'.tr),
        body: body,
      );
    }
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: Cap.surface,
        body: SafeArea(child: body),
        bottomNavigationBar: CapBottomBar(
          child: CapButton(
            key: const ValueKey('lang-continue'),
            label: 'Continue'.tr,
            icon: Icons.arrow_forward_rounded,
            loading: _busy,
            onPressed: _continue,
          ),
        ),
      ),
    );
  }
}

class _LanguageCard extends StatelessWidget {
  final String code, name, hint, glyph;
  final bool selected;
  final VoidCallback onTap;
  const _LanguageCard({required this.code, required this.name, required this.hint, required this.glyph, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(20);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Semantics(
        button: true,
        selected: selected,
        label: '$name, $hint',
        child: Material(
          color: selected ? Cap.accent.withValues(alpha: 0.07) : Cap.surface,
          borderRadius: radius,
          child: InkWell(
            key: ValueKey('lang-$code'),
            borderRadius: radius,
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
              decoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(color: selected ? Cap.accent : Cap.divider, width: selected ? 2 : 1.2),
              ),
              child: Row(children: [
                Container(
                  width: 56,
                  height: 56,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: selected ? Cap.accent.withValues(alpha: 0.14) : Cap.tile,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(glyph, style: Cap.title(size: 26).copyWith(color: selected ? Cap.accent : Cap.ink)),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(name, style: Cap.title(size: 21)),
                    const SizedBox(height: 2),
                    Text(hint, style: Cap.caption(size: 13)),
                  ]),
                ),
                Icon(selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                    color: selected ? Cap.accent : Cap.muted, size: 28),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
