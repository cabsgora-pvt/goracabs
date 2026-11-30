// All smaller pages in one file. The rate card and Captain Pass have their
// own files; exported from here so existing imports keep working.
export 'captain_pass_page.dart';
export 'rate_card_page.dart';

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:image_picker/image_picker.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../../config/app_config.dart';
import '../../../providers/driver_provider.dart';
import '../../../services/driver_api_service.dart';
import '../../../l10n/l10n.dart';

// ── QR Code Page (driver's own payment/UPI QR — riders scan to pay) ──
class QrCodePage extends StatefulWidget {
  static const route = '/qr-code';
  const QrCodePage({super.key});
  @override
  State<QrCodePage> createState() => _QrCodePageState();
}

class _QrCodePageState extends State<QrCodePage> {
  String _qrUrl = '';
  bool _loading = true, _busy = false;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final r = await DriverApiService.getProfile();
      final d = r['driver'] as Map?;
      if (d != null) _qrUrl = (d['paymentQrUrl'] ?? '').toString();
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _upload() async {
    final x = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 90,
        maxWidth: DriverApiService.maxImageSide, maxHeight: DriverApiService.maxImageSide);
    if (x == null) return;
    await uploadQr(x);
  }

  /// Uploads [x] as the payment QR. The spinner always stops: the upload has a
  /// timeout and every failure is reported.
  @visibleForTesting
  Future<void> uploadQr(XFile x) async {
    setState(() => _busy = true);
    final url = await DriverApiService.uploadFile(x);
    if (!mounted) return;
    Map<String, dynamic> saved = const {};
    if (url != null) {
      try {
        saved = await DriverApiService.savePaymentQr(url);
      } catch (_) {
        saved = {'error': 'Could not save the QR — check your connection'.tr};
      }
    }
    if (!mounted) return;
    final error = url == null
        ? (DriverApiService.lastUploadError ?? 'Upload failed'.tr)
        : saved['error']?.toString();
    setState(() { if (error == null) _qrUrl = url!; _busy = false; });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(error ?? 'Payment QR updated'.tr),
      backgroundColor: error == null ? AppColors.green : AppColors.red));
  }

  @override
  Widget build(BuildContext context) {
    final full = _qrUrl.isEmpty ? '' : AppConfig.imageUrl(_qrUrl);
    return Scaffold(
      appBar: blueAppBar('My QR Code'.tr),
      backgroundColor: AppColors.cardBg,
      body: _loading
          ? const AppLoader()
          : Center(child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Container(
                width: 240, height: 240, padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: AppColors.white, borderRadius: BorderRadius.circular(20), boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.1), blurRadius: 20)]),
                child: full.isEmpty
                    ? Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Icon(Icons.qr_code_2, size: 90, color: AppColors.textGrey.withValues(alpha: 0.6)),
                        const SizedBox(height: 8),
                        Text('No payment QR yet'.tr, style: TextStyle(color: AppColors.textGrey, fontSize: 12)),
                      ])
                    : ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.network(full, fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => Icon(Icons.broken_image, size: 60, color: AppColors.textGrey))),
              ),
              const SizedBox(height: 20),
              Text('Your Payment QR'.tr, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.textDark)),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 4),
                child: Text('Riders can scan this to pay you directly (UPI / GPay / PhonePe).'.tr, textAlign: TextAlign.center, style: TextStyle(color: AppColors.textGrey, fontSize: 12.5))),
              const SizedBox(height: 24),
              PrimaryButton(label: _qrUrl.isEmpty ? 'Upload QR Code'.tr : 'Change QR Code'.tr, width: 220, loading: _busy, onTap: _upload),
            ])),
    );
  }
}

// Rate card: rate_card_page.dart (exported below).

// ── Referral Page (real: admin-set rewards, code, stats) ──
class ReferralPage extends StatefulWidget {
  static const route = '/referral';
  const ReferralPage({super.key});
  @override
  State<ReferralPage> createState() => _ReferralPageState();
}

class _ReferralPageState extends State<ReferralPage> {
  bool _loading = true;
  String _code = '';
  num _referrerReward = 0, _refereeReward = 0, _referredCount = 0, _referralEarnings = 0;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final r = await DriverApiService.getReferral();
      _code = (r['code'] ?? '').toString();
      _referrerReward = (r['referrerReward'] as num?) ?? 0;
      _refereeReward = (r['refereeReward'] as num?) ?? 0;
      _referredCount = (r['referredCount'] as num?) ?? 0;
      _referralEarnings = (r['referralEarnings'] as num?) ?? 0;
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: _code));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Code copied!'.tr)));
  }

  void _share() {
    Clipboard.setData(ClipboardData(
      text: 'Join Gora Cabs as a driver! Use my referral code {code} while signing up and we both earn rewards.'.trf({'code': _code})));
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Invite text copied — paste in WhatsApp / SMS'.tr)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: blueAppBar('Refer & Earn'.tr),
      backgroundColor: AppColors.cardBg,
      body: _loading ? const AppLoader() : SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(children: [
          Container(
            padding: const EdgeInsets.all(20), width: double.infinity,
            decoration: BoxDecoration(color: AppColors.primary, borderRadius: BorderRadius.circular(20)),
            child: Column(children: [
              const Icon(Icons.card_giftcard, color: Colors.white, size: 40),
              const SizedBox(height: 10),
              Text('Invite Drivers, Earn ₹{n}!'.trf({'n': _referrerReward.toStringAsFixed(0)}), textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Colors.white)),
              const SizedBox(height: 4),
              Text('Your friend also gets ₹{n} on joining'.trf({'n': _refereeReward.toStringAsFixed(0)}), style: TextStyle(color: Colors.white.withOpacity(0.85), fontSize: 13), textAlign: TextAlign.center),
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(_code.isEmpty ? '—' : _code, maxLines: 1,
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.primary, letterSpacing: 2)),
                    ),
                  ),
                  IconButton(icon: const Icon(Icons.copy, color: AppColors.primary), onPressed: _copy),
                ]),
              ),
            ]),
          ),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(child: _statBox('Referrals'.tr, _referredCount.toStringAsFixed(0), Icons.group)),
            const SizedBox(width: 12),
            Expanded(child: _statBox('Earned'.tr, '₹ ${_referralEarnings.toStringAsFixed(0)}', Icons.account_balance_wallet)),
          ]),
          const SizedBox(height: 20),
          PrimaryButton(label: 'Share Invite'.tr, onTap: _share),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(14), width: double.infinity,
            decoration: BoxDecoration(color: AppColors.white, borderRadius: BorderRadius.circular(14)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('How it works'.tr, style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.textDark)),
              const SizedBox(height: 8),
              Text('1. Share your code with a driver friend'.tr, style: TextStyle(fontSize: 12.5, color: AppColors.textGrey)),
              Text('2. They enter it while creating their profile'.tr, style: TextStyle(fontSize: 12.5, color: AppColors.textGrey)),
              Text('3. Reward is added to both wallets instantly'.tr, style: TextStyle(fontSize: 12.5, color: AppColors.textGrey)),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _statBox(String label, String value, IconData icon) => Container(
    padding: const EdgeInsets.symmetric(vertical: 14),
    decoration: BoxDecoration(color: AppColors.white, borderRadius: BorderRadius.circular(14)),
    child: Column(children: [
      Icon(icon, color: Cap.accent, size: 22),
      const SizedBox(height: 6),
      Text(value, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: AppColors.textDark)),
      Text(label, style: TextStyle(fontSize: 11, color: AppColors.textGrey)),
    ]),
  );
}

// ── Driver Levels Page ─────────────────────────────────
class DriverLevelsPage extends StatelessWidget {
  static const route = '/driver-levels';
  const DriverLevelsPage({super.key});
  // (name, min rides, max rides or null, colour, icon)
  // Platinum's blue follows the theme: the brand navy cannot be read on dark.
  static List<_Level> get _levels => [
    const _Level('Bronze', 0, 100, AppColors.orange, Icons.military_tech),
    const _Level('Silver', 101, 300, Color(0xFF9E9E9E), Icons.military_tech),
    const _Level('Gold', 301, 600, Color(0xFFFFB300), Icons.emoji_events),
    _Level('Platinum', 601, null, AppColors.primaryInk, Icons.workspace_premium),
  ];
  @override
  Widget build(BuildContext context) {
    final dp = context.watch<DriverProvider>();
    // Only mark a level once the real ride count is known.
    final rides = dp.data == null ? null : int.tryParse(dp.totalRides);
    return Scaffold(
      appBar: blueAppBar('Driver Levels'.tr),
      backgroundColor: AppColors.cardBg,
      body: ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: _levels.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (_, i) {
          final l = _levels[i];
          final current = rides != null && rides >= l.min && (l.max == null || rides <= l.max!);
          return Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: current ? l.color.withOpacity(0.08) : AppColors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: current ? l.color : AppColors.divider, width: current ? 1.5 : 1),
            ),
            child: Row(children: [
              Icon(l.icon, color: l.color, size: 34),
              const SizedBox(width: 14),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(l.name.tr, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: current ? l.color : AppColors.textDark)),
                Text(l.max == null ? '{n}+ rides'.trf({'n': l.min}) : '{a} – {b} rides'.trf({'a': l.min, 'b': l.max}), style: TextStyle(color: AppColors.textGrey, fontSize: 12)),
              ])),
              if (current)
                Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(color: l.color.withOpacity(0.15), borderRadius: BorderRadius.circular(8)),
                  child: Text('CURRENT'.tr, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: l.color))),
            ]),
          );
        },
      ),
    );
  }
}

class _Level {
  final String name; final int min; final int? max; final Color color; final IconData icon;
  const _Level(this.name, this.min, this.max, this.color, this.icon);
}

// ── Rewards Page ─────────────────────────────────────
class RewardsPage extends StatelessWidget {
  static const route = '/rewards';
  const RewardsPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: blueAppBar('My Rewards'.tr),
    body: CapEmpty(
      icon: Icons.card_giftcard_rounded,
      title: 'No reward points yet'.tr,
      message: 'Reward points will show here once they are available for your account.'.tr,
    ),
  );
}

// ── Reports Page ─────────────────────────────────────
class ReportsPage extends StatefulWidget {
  static const route = '/reports';
  const ReportsPage({super.key});
  @override
  State<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends State<ReportsPage> {
  bool _loading = true;
  num _today = 0, _week = 0, _totalRides = 0, _totalEarnings = 0, _todayDistance = 0;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final r = await DriverApiService.getEarningsSummary();
      _today = (r['today'] as num?) ?? 0;
      _week = (r['week'] as num?) ?? 0;
      _totalRides = (r['totalRides'] as num?) ?? 0;
      _totalEarnings = (r['totalEarnings'] as num?) ?? 0;
      _todayDistance = (r['todayDistance'] as num?) ?? 0;
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: blueAppBar('My Reports'.tr),
      backgroundColor: AppColors.cardBg,
      body: _loading
          ? const AppLoader()
          : ListView(padding: const EdgeInsets.all(16), children: [
              Container(
                width: double.infinity, padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(color: AppColors.primary, borderRadius: BorderRadius.circular(20)),
                child: Column(children: [
                  Text('Total Earnings'.tr, style: const TextStyle(color: Colors.white70, fontSize: 13)),
                  const SizedBox(height: 6),
                  Text('₹ ${_totalEarnings.toStringAsFixed(0)}', style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 4),
                  Text('{n} total rides'.trf({'n': _totalRides.toStringAsFixed(0)}), style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ]),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: AppColors.white, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.divider)),
                child: Row(children: [
                  Expanded(child: _stat('Today'.tr, '₹${_today.toStringAsFixed(0)}', Icons.today)),
                  Expanded(child: _stat('This week'.tr, '₹${_week.toStringAsFixed(0)}', Icons.calendar_today)),
                  Expanded(child: _stat('Total rides'.tr, _totalRides.toStringAsFixed(0), Icons.directions_car)),
                  Expanded(child: _stat("Today's km".tr, _todayDistance.toStringAsFixed(0), Icons.route)),
                ]),
              ),
            ]),
    );
  }

  Widget _stat(String l, String v, IconData icon) => Column(children: [
        Icon(icon, color: Cap.accent, size: 16),
        const SizedBox(height: 4),
        Text(v, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: AppColors.textDark), textAlign: TextAlign.center),
        Text(l, textAlign: TextAlign.center, style: TextStyle(fontSize: 10, color: AppColors.textGrey)),
      ]);
}

// ── Admin Chat Page ─────────────────────────────────────
class AdminChatPage extends StatefulWidget {
  static const route = '/admin-chat';
  const AdminChatPage({super.key});
  @override State<AdminChatPage> createState() => _AdminChatPageState();
}

class _AdminChatPageState extends State<AdminChatPage> {
  final _ctrl = TextEditingController();
  List<Map<String, dynamic>> _messages = [];
  bool _loading = true;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _fetch();
    _pollTimer = Timer.periodic(const Duration(seconds: 4), (_) => _fetch());
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    try {
      final r = await DriverApiService.getSupportChat();
      if (!mounted) return;
      setState(() {
        _messages = List<Map<String, dynamic>>.from(
          (r['messages'] as List? ?? const []).map((e) => Map<String, dynamic>.from(e as Map)),
        );
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _send() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty) return;
    _ctrl.clear();
    try {
      final r = await DriverApiService.sendSupportChat(text);
      if (!mounted) return;
      if (r['error'] != null) {
        // Not sent: give the text back and say why (429 = too fast).
        _ctrl.text = text;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(r['_status'] == 429
              ? 'You are sending messages too fast. Wait a moment and try again.'.tr
              : r['error'].toString()),
          backgroundColor: AppColors.red,
        ));
        return;
      }
      final msgs = r['messages'] as List?;
      if (msgs != null) {
        setState(() {
          _messages = List<Map<String, dynamic>>.from(
            msgs.map((e) => Map<String, dynamic>.from(e as Map)),
          );
        });
      } else {
        await _fetch();
      }
    } catch (_) {
      if (mounted) await _fetch();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: blueAppBar('Support Chat'.tr, actions: [Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14), child: CircleAvatar(radius: 14, backgroundColor: AppColors.cardBg, child: Icon(Icons.support_agent, color: AppColors.textDark, size: 16)))]),
    body: Column(children: [
      Expanded(
        child: _loading
            ? const AppLoader()
            : _messages.isEmpty
                ? Center(child: Text('Start a conversation with support'.tr, style: TextStyle(color: AppColors.textGrey, fontSize: 13)))
                : ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: _messages.length,
                    itemBuilder: (_, i) {
                      final m = _messages[i];
                      final isMe = m['sender'] == 'driver';
                      return Align(
                        alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.72),
                          decoration: BoxDecoration(
                            color: isMe ? AppColors.primary : AppColors.cardBg,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Text('${m['message'] ?? ''}', style: TextStyle(color: isMe ? Colors.white : AppColors.textDark, fontSize: 13)),
                        ),
                      );
                    },
                  ),
      ),
      SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.only(left: 16, right: 8, bottom: 8, top: 8),
          decoration: BoxDecoration(color: AppColors.white, border: Border(top: BorderSide(color: AppColors.divider))),
          child: Row(children: [
            Expanded(child: TextField(controller: _ctrl, decoration: InputDecoration(hintText: 'Type message...'.tr), onSubmitted: (_) => _send())),
            IconButton(icon: Icon(Icons.send_rounded, color: Cap.accent), onPressed: _send),
          ]),
        ),
      ),
    ]),
  );
}

// Captain Pass (subscription): captain_pass_page.dart (exported below).

// ── Vehicle Info Page ─────────────────────────────────
class VehicleInfoPage extends StatelessWidget {
  static const route = '/vehicle-info';
  const VehicleInfoPage({super.key});

  @override
  Widget build(BuildContext context) {
    final dp = context.watch<DriverProvider>();
    return Scaffold(
      appBar: blueAppBar('Vehicle Info'.tr),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(children: [
          Container(
            width: double.infinity, padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: AppColors.primary,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(children: [
              const Icon(Icons.directions_car, color: Colors.white, size: 48),
              const SizedBox(height: 8),
              Text(
                dp.vehicleModel.isNotEmpty ? dp.vehicleModel : 'Vehicle'.tr,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: Colors.white),
              ),
              Text(
                dp.vehicleNumber.isNotEmpty ? dp.vehicleNumber : '—',
                style: const TextStyle(color: Colors.white70, fontSize: 16, letterSpacing: 2),
              ),
            ]),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(color: AppColors.white, borderRadius: BorderRadius.circular(16),
              boxShadow: [BoxShadow(color: Colors.black.withAlpha(10), blurRadius: 8)]),
            child: Column(children: [
              _row('Vehicle model'.tr, dp.vehicleModel.isNotEmpty ? dp.vehicleModel : '—'),
              Divider(color: AppColors.divider, height: 20),
              _row('Registration number'.tr, dp.vehicleNumber.isNotEmpty ? dp.vehicleNumber : '—'),
              Divider(color: AppColors.divider, height: 20),
              _row('Vehicle type'.tr, dp.vehicleType.isNotEmpty ? dp.vehicleType : '—'),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _row(String label, String value) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Text(label, style: TextStyle(color: AppColors.textGrey, fontSize: 13)),
      Text(value, style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.textDark, fontSize: 13)),
    ],
  );
}
