import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import '../widgets/premium.dart';
import '../theme/app_theme.dart';
import '../services/api_service.dart';
import '../utils/app_contact.dart';
import '../utils/pending_coupon.dart';
import '../utils/share_origin.dart';
import '../utils/store_links.dart';
import '../l10n/l10n.dart';

class OffersScreen extends StatefulWidget {
  const OffersScreen({super.key});

  @override
  State<OffersScreen> createState() => _OffersScreenState();
}

class _OffersScreenState extends State<OffersScreen> {
  Map<String, dynamic>? _cfg;
  // null while the admin's offers / coupons are loading; false when the
  // config could not be fetched (offline) - never a made-up list any more.
  bool? _cfgLoaded;
  Map<String, dynamic>? _referral;
  bool _referralFailed = false;
  bool _referralAsked = false;
  String? get _referralCode => _referral?['code'] as String?;

  /// Refer & Earn is shown only while the admin has it on — it used to
  /// promise "₹100 per referral" whether or not anything was ever paid. The
  /// rider's own answer can switch it off too (turned off since the config
  /// was read).
  bool get _referralOn => referralEnabledOf(_cfg) && _referral?['enabled'] != false;

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  Future<void> _loadConfig({bool force = false}) async {
    if (force) setState(() => _cfgLoaded = null);
    Map<String, dynamic> c;
    try {
      c = await ApiService.getAppConfig(force: force);
    } catch (_) {
      c = const {};
    }
    if (!mounted) return;
    // getAppConfig answers {} when the server could not be reached.
    setState(() {
      _cfg = c;
      _cfgLoaded = c.isNotEmpty;
    });
    if (referralEnabledOf(c)) _loadReferral();
  }

  void _loadReferral() {
    if (_referralAsked) return;
    _referralAsked = true;
    ApiService.getReferral().then((r) {
      if (!mounted) return;
      if (r['code'] == null && r['enabled'] != false) {
        setState(() => _referralFailed = true);
      } else {
        setState(() => _referral = r);
      }
    }).catchError((_) {
      if (mounted) setState(() => _referralFailed = true);
    });
  }

  /// What each referral pays: the rider's own answer, else the config.
  num get _rewardAmount {
    final mine = _referral?['rewardAmount'];
    if (mine is num) return mine;
    final cfg = (_cfg?['referral'] as Map?)?['rewardAmount'];
    return cfg is num ? cfg : 0;
  }

  /// "Apply": keeps [code] for the next booking. That booking's coupon pill
  /// (PaymentCouponBar) checks it against the trip with the server and shows
  /// the real discount - or why it does not apply.
  Future<void> _applyForNextRide(String code, {String service = ''}) async {
    final c = code.trim().toUpperCase();
    if (c.isEmpty) return;
    await PendingCoupon.save(c, service: service);
    await Clipboard.setData(ClipboardData(text: c));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('{code} will be applied to your next booking - the discount is confirmed on the fare screen.'.trf({'code': c})),
    ));
  }

  /// Spinner, or the "couldn't load" / "nothing here" line, or null when
  /// there is a list to show.
  Widget? _stateFor(bool empty, {required String emptyTitle, required String emptySub}) {
    if (_cfgLoaded == null) {
      return const Center(key: ValueKey('offers-loading'), child: CircularProgressIndicator());
    }
    if (_cfgLoaded == false) {
      return _message(Icons.cloud_off_rounded, "Couldn't load offers".tr,
          'Check your internet connection and try again.'.tr, retry: true);
    }
    if (empty) return _message(Icons.local_offer_outlined, emptyTitle, emptySub);
    return null;
  }

  Widget _message(IconData icon, String title, String sub, {bool retry = false}) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 56, color: Premium.muted(context)),
            const SizedBox(height: 12),
            Text(title, textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Text(sub, textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: Premium.muted(context))),
            if (retry) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(
                key: const ValueKey('offers-retry'),
                onPressed: () => _loadConfig(force: true),
                icon: const Icon(Icons.refresh),
                label: Text('Retry'.tr),
              ),
            ],
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final referral = _referralOn;
    return Scaffold(
      backgroundColor: Premium.page(context),
      appBar: AppBar(
        title: Text('Offers & Promos'.tr, style: Premium.title(context, size: 20)),
        elevation: 0,
        centerTitle: false,
        backgroundColor: Premium.page(context),
        surfaceTintColor: Colors.transparent,
      ),
      // Keyed on the tab count: the Referral tab comes and goes with the
      // admin's switch.
      body: DefaultTabController(
        key: ValueKey('offers-tabs-${referral ? 3 : 2}'),
        length: referral ? 3 : 2,
        child: Column(
          children: [
            Container(
              margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              padding: const EdgeInsets.all(4),
              decoration: Premium.cardBox(context, r: 16),
              child: TabBar(
                labelColor: Colors.white,
                unselectedLabelColor: Premium.muted(context),
                labelStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                indicatorSize: TabBarIndicatorSize.tab,
                dividerColor: Colors.transparent,
                indicator: BoxDecoration(
                  gradient: Premium.headerGradient,
                  borderRadius: BorderRadius.circular(12),
                ),
                tabs: [
                  Tab(text: 'Active Offers'.tr),
                  Tab(text: 'Promo Codes'.tr),
                  if (referral) Tab(text: 'Referral'.tr),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _buildActiveOffers(context),
                  _buildPromoCodes(context),
                  if (referral) _buildReferral(context),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActiveOffers(BuildContext context) {
    // Only what the admin configured. A hard-coded list of codes (FIRST50,
    // WALLET100 ... "valid till 2024") used to show whenever there was none -
    // expired codes the server would refuse. An offer past its validTill is
    // left out too.
    const palette = [
      '0xFF0052CC',
      '0xFFE65100',
      '0xFF2E7D32',
      '0xFF6A1B9A',
      '0xFFD84315',
    ];
    final offers = <Map<String, dynamic>>[
      for (final (i, o) in activeOffers(_cfg?['offers']).indexed)
        {...o, 'color': palette[i % palette.length], 'icon': Icons.local_offer},
    ];
    final state = _stateFor(offers.isEmpty,
        emptyTitle: 'No offers right now'.tr,
        emptySub: 'New offers from Gora will show up here.'.tr);
    if (state != null) return state;

    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: offers.length,
      separatorBuilder: (_, _) => const SizedBox(height: 16),
      itemBuilder: (_, i) {
        final offer = offers[i];
        final color = offerColor(offer['color']);
        final code = (offer['code'] as String?) ?? '';
        final till = offer['validTill'] as DateTime?;
        final validity = till != null
            ? 'Valid till {date}'.trf({'date': offerDate(till)})
            : (offer['validity'] as String?) ?? '';
        final imageUrl = (offer['imageUrl'] as String?) ?? '';
        return Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [color, color.withAlpha(180)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(22),
            boxShadow: [
              BoxShadow(color: color.withAlpha(70), blurRadius: 18, offset: const Offset(0, 8)),
            ],
          ),
          child: Stack(
            children: [
              Positioned(
                right: -20,
                top: -20,
                child: Icon(offer['icon'] as IconData, size: 120, color: Colors.white.withAlpha(20)),
              ),
              Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white.withAlpha(40),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(offer['icon'] as IconData, color: Colors.white, size: 28),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            offer['title'] as String,
                            style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w900, letterSpacing: -0.3),
                          ),
                        ),
                      ],
                    ),
                    if (imageUrl.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.network(
                          imageUrl,
                          height: 120,
                          width: double.infinity,
                          fit: BoxFit.cover,
                          errorBuilder: (ctx, err, stack) => const SizedBox.shrink(),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Text(
                      offer['desc'] as String,
                      style: TextStyle(color: Colors.white.withAlpha(230), fontSize: 14),
                    ),
                    if (code.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      // The code chip (code + Copy) has the row to itself and
                      // ellipsises a long code; the validity goes below it — side
                      // by side they overflowed a 320 px phone.
                      Row(
                        children: [
                          Flexible(
                            child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                  code,
                                  maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 14),
                                ),
                                ),
                                const SizedBox(width: 8),
                                InkWell(
                                  key: ValueKey('offer-copy-$code'),
                                  borderRadius: BorderRadius.circular(6),
                                  onTap: () {
                                    Clipboard.setData(ClipboardData(text: code));
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text('Code {code} copied!'.trf({'code': code}))),
                                    );
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
                                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                                      Icon(Icons.copy, size: 15, color: color),
                                      const SizedBox(width: 3),
                                      Text('Copy'.tr, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12.5)),
                                    ]),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          ),
                        ],
                      ),
                    ],
                    if (validity.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(validity,
                          maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.white.withAlpha(200), fontSize: 11.5)),
                    ],
                    // An offer with a code is applied to the next booking (and
                    // checked there by the server, through the same pending
                    // coupon as Promo Codes' "Apply"); one without a code is
                    // just news - no button pretending to apply it.
                    if (code.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      ElevatedButton(
                        key: ValueKey('offer-apply-$code'),
                        onPressed: () => _applyForNextRide(code,
                            service: (offer['service'] as String?) ?? ''),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: color,
                          minimumSize: const Size(double.infinity, 44),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        child: Text('Apply to next ride'.tr, style: const TextStyle(fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPromoCodes(BuildContext context) {
    final promoCodes = activeCoupons(_cfg?['coupons']);
    final state = _stateFor(promoCodes.isEmpty,
        emptyTitle: 'No promo codes right now'.tr,
        emptySub: 'Codes from Gora will show up here.'.tr);
    if (state != null) return state;

    return Column(
      children: [
        Container(
          margin: const EdgeInsets.all(16),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Premium.tint(context, Premium.accent(context)),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Premium.accent(context).withValues(alpha: 0.3)),
          ),
          child: Row(
            children: [
              Icon(Icons.info_outline, color: Premium.accent(context)),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Tap Apply and the code is used on your next booking - the discount is confirmed on the fare screen.'.tr,
                  style: const TextStyle(fontSize: 13),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            itemCount: promoCodes.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (_, i) {
              final promo = promoCodes[i];
              return Container(
                padding: const EdgeInsets.all(16),
                decoration: Premium.cardBox(context, r: 18),
                child: Row(
                  children: [
                    const PremiumIcon(Icons.local_offer_rounded, size: 48),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // A Wrap, not a Row: a long code or a long (Hindi)
                          // service label moves the label to the next line
                          // instead of overflowing on a narrow phone.
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                promo['code']!,
                                maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16.5, letterSpacing: 0.8, color: Premium.accent(context)),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Premium.tint(context, Colors.green),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  promo['type']!.tr,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 11.5,
                                      color: Theme.of(context).brightness == Brightness.dark
                                          ? Colors.green.shade300
                                          : Colors.green.shade800,
                                      fontWeight: FontWeight.bold),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(promo['desc']!, style: Premium.label(context, size: 13)),
                        ],
                      ),
                    ),
                    TextButton(
                      key: ValueKey('apply-${promo['code']}'),
                      onPressed: () => _applyForNextRide(promo['code']!, service: promo['service'] ?? ''),
                      child: Text('Apply'.tr, style: TextStyle(color: Premium.accent(context), fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildReferral(BuildContext context) {
    final referral = (_cfg?['referral'] as Map?) ?? const {};
    final rewardText = rupees(_rewardAmount);
    // The admin's own line (if any), then exactly how the reward is earned:
    // the server pays both sides once the friend's first ride is completed.
    final tagline = (referral['message'] ?? '').toString().trim();
    final howItPays = 'When a friend signs up with your code and completes their first ride, you both get {amount} in your Gora wallet.'
        .trf({'amount': rewardText});
    final earnings = _referral?['referralEarnings'];
    return SingleChildScrollView(
      key: const ValueKey('referral-tab'),
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [AppTheme.primaryBlue, AppTheme.primaryBlue.withAlpha(200)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              children: [
                const Icon(Icons.card_giftcard, color: Colors.white, size: 60),
                const SizedBox(height: 16),
                Text(
                  'Refer & Earn'.tr,
                  style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.bold),
                ),
                if (tagline.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    tagline,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w700),
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  howItPays,
                  key: const ValueKey('referral-how-it-pays'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white.withAlpha(230), fontSize: 14),
                ),
                const SizedBox(height: 24),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Theme.of(context).cardColor,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    children: [
                      Text('Your Referral Code'.tr, style: TextStyle(fontSize: 12, color: Premium.muted(context))),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          // Shrinks a long code to fit a narrow phone.
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                _referralCode ?? (_referralFailed ? '—' : '…'),
                                style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: Premium.accent(context), letterSpacing: 2),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          IconButton(
                            onPressed: _referralCode == null ? null : () {
                              Clipboard.setData(ClipboardData(text: _referralCode!));
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Referral code copied!'.tr)),
                              );
                            },
                            icon: Icon(Icons.copy, color: Premium.accent(context)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  onPressed: _referralCode == null ? null : () {
                    // This platform's store page (the admin's), else the website.
                    Share.share(
                      'Ride with Gora Cabs! Sign up with my code {code} and after your first ride we both get {reward} in our Gora wallets. Download: {url}'
                          .trf({'code': _referralCode, 'reward': rewardText, 'url': StoreLinks.shareUrlOf(_cfg)}),
                      subject: 'Join me on Gora Cabs'.tr,
                      sharePositionOrigin: shareOriginOf(context),
                    );
                  },
                  icon: const Icon(Icons.share),
                  label: Text('Share with Friends'.tr),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: AppTheme.primaryBlue,
                    minimumSize: const Size(double.infinity, 50),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Theme.of(context).cardColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Premium.hairline(context)),
            ),
            child: Column(
              children: [
                Text('Your Referral Stats'.tr, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    // Equal thirds, so long labels wrap instead of overflowing.
                    Expanded(child: _buildStatColumn('Total Referrals'.tr, '${_referral?['referredCount'] ?? (_referralFailed ? '—' : '…')}', Icons.people)),
                    Container(width: 1, height: 50, color: Premium.hairline(context)),
                    Expanded(child: _buildStatColumn('Earnings'.tr,
                        _referral != null ? rupees(earnings is num ? earnings : 0) : (_referralFailed ? '—' : '…'),
                        Icons.currency_rupee)),
                    Container(width: 1, height: 50, color: Premium.hairline(context)),
                    Expanded(child: _buildStatColumn('Per Referral'.tr, rewardText, Icons.redeem)),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          Text('How it Works'.tr, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 16),
          _buildHowItWorksStep('1', 'Share your referral code'.tr, 'Send your unique code to friends'.tr),
          const SizedBox(height: 12),
          _buildHowItWorksStep('2', 'Friend signs up'.tr, 'They register using your code'.tr),
          const SizedBox(height: 12),
          _buildHowItWorksStep('3', 'Friend completes ride'.tr, 'They take their first ride'.tr),
          const SizedBox(height: 12),
          _buildHowItWorksStep('4', 'You both earn'.tr, 'Get {reward} in your wallet'.trf({'reward': rewardText})),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Widget _buildStatColumn(String label, String value, IconData icon) {
    return Column(
      children: [
        Icon(icon, color: Premium.accent(context), size: 28),
        const SizedBox(height: 8),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(value, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        ),
        const SizedBox(height: 4),
        Text(label, textAlign: TextAlign.center, style: TextStyle(fontSize: 11.5, color: Premium.muted(context))),
      ],
    );
  }

  Widget _buildHowItWorksStep(String number, String title, String desc) {
    return Row(
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: AppTheme.primaryBlue,
            shape: BoxShape.circle,
          ),
          child: Center(
            child: Text(number, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
              const SizedBox(height: 2),
              Text(desc, style: TextStyle(fontSize: 12, color: Premium.muted(context))),
            ],
          ),
        ),
      ],
    );
  }
}

/// The admin's active, unexpired coupons as rows for the Promo Codes tab:
/// {code, desc, type (label), service (as the booking screens name it)}.
/// Codes without text and ones past their `expiry` are left out.
List<Map<String, String>> activeCoupons(dynamic raw, {DateTime? now}) {
  if (raw is! List) return const [];
  final at = now ?? DateTime.now();
  final out = <Map<String, String>>[];
  for (final c in raw) {
    if (c is! Map || c['isActive'] == false) continue;
    final code = (c['code'] ?? '').toString().trim();
    if (code.isEmpty) continue;
    final exp = DateTime.tryParse((c['expiry'] ?? '').toString());
    if (exp != null && exp.isBefore(at)) continue;
    final svc = (c['service'] ?? '').toString();
    final norm = PendingCoupon.normalizeService(svc);
    out.add({
      'code': code.toUpperCase(),
      'desc': (c['desc'] ?? '').toString(),
      'type': _serviceLabel(norm),
      'service': norm,
    });
  }
  return out;
}

/// The admin's active offers (config.offers) as cards: {title, desc, imageUrl,
/// code, service, validity, validTill}. Inactive ones and ones whose
/// `validTill` is already past are left out. The offer's coupon is
/// `couponCode` (an older config named it `code`), upper-cased as the server
/// keeps codes.
List<Map<String, dynamic>> activeOffers(dynamic raw, {DateTime? now}) {
  if (raw is! List) return const [];
  final at = now ?? DateTime.now();
  final out = <Map<String, dynamic>>[];
  for (final o in raw) {
    if (o is! Map || o['isActive'] == false) continue;
    final rawTill = (o['validTill'] ?? '').toString().trim();
    final till = DateTime.tryParse(rawTill);
    // A bare date ("2026-12-31") is valid through that whole day.
    final endsAt = till != null && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(rawTill)
        ? till.add(const Duration(days: 1))
        : till;
    if (endsAt != null && !endsAt.isAfter(at)) continue;
    out.add({
      'title': (o['title'] ?? '').toString(),
      'desc': (o['desc'] ?? '').toString(),
      'imageUrl': (o['imageUrl'] ?? '').toString(),
      'code': (o['couponCode'] ?? o['code'] ?? '').toString().trim().toUpperCase(),
      'service': (o['service'] ?? '').toString(),
      'validity': (o['validity'] ?? '').toString(),
      'validTill': till?.toLocal(),
    });
  }
  return out;
}

/// "31 Dec 2026", the month in the app's language.
String offerDate(DateTime d) {
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day} ${months[d.month - 1].tr} ${d.year}';
}

String _serviceLabel(String service) => switch (service) {
      'taxi' => 'Ride',
      'delivery' => 'Parcel',
      'rental' => 'Rental',
      'outstation' => 'Outstation',
      'hire_driver' => 'Hire driver',
      _ => 'All rides',
    };

/// An offer's colour from admin data: "0xFF0A3CC8", "#0A3CC8", "0A3CC8" or an
/// int. Anything else — a typo, null, a name — falls back to the brand blue
/// instead of crashing the offers list (it used a bare int.parse).
Color offerColor(dynamic raw, {Color fallback = const Color(0xFF0A3CC8)}) {
  if (raw is int) return Color(raw);
  var s = (raw ?? '').toString().trim();
  if (s.isEmpty) return fallback;
  if (s.startsWith('#')) s = s.substring(1);
  if (s.toLowerCase().startsWith('0x')) s = s.substring(2);
  if (!RegExp(r'^[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$').hasMatch(s)) return fallback;
  final v = int.tryParse(s, radix: 16);
  if (v == null) return fallback;
  return Color(s.length == 6 ? 0xFF000000 | v : v);
}
