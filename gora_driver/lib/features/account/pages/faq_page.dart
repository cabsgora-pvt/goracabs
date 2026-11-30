import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../services/driver_api_service.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../../l10n/l10n.dart';
import '../support_contact_card.dart';

/// One question and its answer. [local] ones are the app's own (English keys,
/// shown through `.tr`); the admin's come from the server as written.
class FaqItem {
  final String q, a, category;
  final bool local;
  const FaqItem(this.q, this.a, {this.category = '', this.local = false});

  String get question => local ? q.tr : q;
  String get answer => local ? a.tr : a;
}

/// Shown when the admin has written no FAQs, or they cannot be loaded. Only
/// what the app really does: no "auto-credited" fee, no promised payout or
/// reply times, no fixed list of documents.
const localFaqs = [
  FaqItem('How do I go online to receive rides?', 'Tap GO on the home screen. Once you are online, you\'ll start receiving ride requests near your location.', local: true),
  FaqItem('How is my fare calculated?', 'Fare = Base Fare + (Distance × Per km Rate) + (Time × Per min Rate). You can view exact rates on the Rate Card page under your account.', local: true),
  FaqItem('When will I receive my earnings?', 'Cash payments are received directly from riders. For wallet and online payments, your earning is added to your in-app wallet once the rider has paid.', local: true),
  FaqItem('How do I withdraw my wallet balance?', 'Go to Account → Wallet → Withdraw. Enter the amount and confirm. Withdrawals are paid to your bank account by Gora\'s team after review.', local: true),
  FaqItem('What should I do if a rider cancels?', 'If the rider cancels after you\'ve arrived at pickup, you may be eligible for a cancellation fee. If you have a question about it, raise a support ticket.', local: true),
  FaqItem('How do I raise a complaint about a rider?', 'Go to Account → Support Tickets → New Ticket. Describe your issue. Our team will reply in the ticket.', local: true),
  FaqItem('How is my rating calculated?', 'Your rating is the average of all rider reviews. Completing rides without cancellations and maintaining professionalism helps keep your rating high.', local: true),
  FaqItem('What documents do I need to drive?', 'The ones the app asks for during registration — they depend on your vehicle. You can see yours under Account → Documents.', local: true),
  FaqItem('How does the referral program work?', 'Share your referral code with other drivers from Account → Refer & earn. When they join with your code and Gora approves their account, you both get the reward shown on that page in your wallets.', local: true),
  FaqItem('What is the SOS feature?', 'SOS lets you instantly alert your emergency contacts and our support team in case of danger. Go to Account → SOS Contacts to set up your contacts.', local: true),
];

/// The admin's FAQs from a GET /faqs reply; empty when there are none.
List<FaqItem> faqsFrom(Object? reply) {
  final raw = reply is Map ? reply['faqs'] : null;
  if (raw is! List) return const [];
  return [
    for (final e in raw)
      if (e is Map && (e['q'] ?? e['question'] ?? '').toString().trim().isNotEmpty)
        FaqItem(
          (e['q'] ?? e['question']).toString().trim(),
          (e['a'] ?? e['answer'] ?? '').toString().trim(),
          category: (e['category'] ?? '').toString().trim(),
        ),
  ];
}

/// A heading for a server FAQ category, in the app's language.
String faqCategoryLabel(String c) {
  switch (c) {
    case 'driver':
      return 'Driving with Gora'.tr;
    case 'general':
      return 'General'.tr;
    case 'payment':
      return 'Payments'.tr;
    case 'rider':
      return 'Riders'.tr;
    default:
      return c.isEmpty ? 'Other'.tr : '${c[0].toUpperCase()}${c.substring(1)}';
  }
}

class FaqPage extends StatefulWidget {
  static const route = '/faq';
  const FaqPage({super.key});
  @override State<FaqPage> createState() => _FaqPageState();
}

class _FaqPageState extends State<FaqPage> {
  List<FaqItem> _faqs = localFaqs;
  bool _loading = true;
  final Set<FaqItem> _expanded = {};
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  // The admin's FAQs when there are any; the app's own otherwise (none
  // written yet, an older server, or no connection).
  Future<void> _load() async {
    var items = const <FaqItem>[];
    try {
      final res = await DriverApiService.getFaqs();
      if (res['error'] == null) items = faqsFrom(res);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _faqs = items.isNotEmpty ? items : localFaqs;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    // Questions and answers in the app's language; the search matches them.
    final q = _query.trim().toLowerCase();
    final faqs = [
      for (final f in _faqs)
        if (q.isEmpty || f.question.toLowerCase().contains(q) || f.answer.toLowerCase().contains(q)) f,
    ];
    // Headings only when the admin's FAQs come in more than one category.
    final groups = <String, List<FaqItem>>{};
    for (final f in faqs) {
      (groups[f.category] ??= []).add(f);
    }
    final headed = groups.length > 1;
    return Scaffold(
      appBar: blueAppBar('FAQ'.tr),
      backgroundColor: AppColors.cardBg,
      body: _loading
          ? const AppLoader()
          : Column(children: [
              // Search bar
              Padding(
                padding: const EdgeInsets.all(16),
                child: TextField(
                  onChanged: (v) => setState(() { _query = v; _expanded.clear(); }),
                  decoration: InputDecoration(
                    hintText: 'Search FAQs...'.tr,
                    prefixIcon: Icon(Icons.search, color: Cap.accent),
                    filled: true,
                    fillColor: AppColors.white,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                  ),
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  children: [
                    if (faqs.isEmpty && q.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Text('No questions match your search'.tr,
                            textAlign: TextAlign.center, style: TextStyle(color: AppColors.textGrey, fontSize: 13)),
                      ),
                    for (final g in groups.entries) ...[
                      if (headed)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
                          child: Text(faqCategoryLabel(g.key).toUpperCase(), style: Cap.overline(size: 11.5)),
                        ),
                      for (final f in g.value) Padding(padding: const EdgeInsets.only(bottom: 8), child: _card(f)),
                    ],
                    SupportContactCard(title: 'Still need help?'.tr),
                  ],
                ),
              ),
            ]),
    );
  }

  Widget _card(FaqItem f) {
    final open = _expanded.contains(f);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(14),
        border: open ? Border.all(color: Cap.accent.withValues(alpha: 0.3)) : null,
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 6)],
      ),
      child: InkWell(
        onTap: () => setState(() => open ? _expanded.remove(f) : _expanded.add(f)),
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text(f.question,
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: open ? Cap.accent : AppColors.textDark)),
              ),
              Icon(open ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                color: open ? Cap.accent : AppColors.textGrey),
            ]),
            if (open && f.answer.isNotEmpty) ...[
              const SizedBox(height: 10),
              Divider(color: AppColors.divider, height: 1),
              const SizedBox(height: 10),
              Text(f.answer, style: TextStyle(fontSize: 13, color: AppColors.textGrey, height: 1.5)),
            ],
          ]),
        ),
      ),
    );
  }
}
