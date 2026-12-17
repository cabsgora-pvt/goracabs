// All smaller pages in one file. The rate card and Captain Pass have their
// own files; exported from here so existing imports keep working.
export 'captain_pass_page.dart';
export 'rate_card_page.dart';

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../../config/app_config.dart';
import '../../../services/driver_api_service.dart';
import '../../../l10n/l10n.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../../providers/driver_provider.dart';
import '../../ride/pages/collect_fare_page.dart' show UpiIdDialog, upiIdOf, upiOpenPayUri;

// ── QR Code Page (driver's own payment/UPI QR — riders scan to pay) ──
// "My QR" (client ask, Dec 2026): with a UPI ID on the account the QR is made
// from it — a pay-me link with no amount, the rider types the fare — so no
// photo is needed; the UPI ID is set / changed right here (the same dialog
// as the Payments page at the end of a cash ride). A driver with no UPI ID
// still sees an uploaded QR photo, if they have one. Money goes straight to
// the driver's own UPI account: Gora takes no part in it.
class QrCodePage extends StatefulWidget {
  static const route = '/qr-code';
  const QrCodePage({super.key});
  @override
  State<QrCodePage> createState() => _QrCodePageState();
}

class _QrCodePageState extends State<QrCodePage> {
  String _qrUrl = '';
  String _upiId = '';
  String _name = '';
  bool _loading = true, _busy = false;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    DriverProvider? dp;
    try { dp = context.read<DriverProvider>(); } catch (_) {}
    _name = dp?.name ?? '';
    _upiId = upiIdOf(dp?.data);
    try {
      final r = await DriverApiService.getProfile();
      final d = r['driver'] as Map?;
      if (d != null) {
        _qrUrl = (d['paymentQrUrl'] ?? '').toString();
        _upiId = upiIdOf(Map<String, dynamic>.from(d));
        final n = (d['name'] ?? '').toString().trim();
        if (n.isNotEmpty) _name = n;
      }
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _setUpi() async {
    final saved = await showDialog<String>(context: context, builder: (_) => UpiIdDialog(initial: _upiId));
    if (saved == null || !mounted) return;
    setState(() => _upiId = saved);
    try {
      final dp = context.read<DriverProvider>();
      dp.setData({...?dp.data, 'upiId': saved});
    } catch (_) {}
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
    final hasUpi = _upiId.isNotEmpty;
    final Widget qr = hasUpi
        ? QrImageView(key: const ValueKey('my_upi_qr'), data: upiOpenPayUri(_upiId, _name.isEmpty ? 'Gora Captain' : _name),
            size: 212, version: QrVersions.auto, backgroundColor: Colors.white)
        : full.isNotEmpty
            ? ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.network(full, fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => Icon(Icons.broken_image, size: 60, color: AppColors.textGrey)))
            : Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                const Icon(Icons.qr_code_2, size: 90, color: Colors.black26),
                const SizedBox(height: 8),
                Text('Set your UPI ID'.tr, key: const ValueKey('my_qr_missing'),
                    style: const TextStyle(color: Colors.black54, fontSize: 13, fontWeight: FontWeight.w700)),
              ]);
    return Scaffold(
      appBar: blueAppBar('My QR Code'.tr),
      backgroundColor: AppColors.cardBg,
      body: _loading
          ? const AppLoader()
          : ListView(padding: const EdgeInsets.fromLTRB(20, 24, 20, 24), children: [
              Container(
                padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
                decoration: BoxDecoration(color: const Color(0xFF111111), borderRadius: BorderRadius.circular(22)),
                child: Column(children: [
                  Text('Scan & pay'.tr, style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 4),
                  Text(_name.isEmpty ? 'Gora Captain' : _name, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70, fontSize: 14.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 16),
                  Container(
                    width: 240, height: 240, padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                    child: Center(child: qr),
                  ),
                  const SizedBox(height: 14),
                  if (hasUpi)
                    Text(_upiId, key: const ValueKey('my_upi_id'), style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Text(
                    hasUpi
                        ? 'Riders scan with any UPI app (GPay / PhonePe / Paytm) and pay straight to your account.'.tr
                        : 'Add your UPI ID and your QR is ready — no photo needed.'.tr,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 12.5, height: 1.35)),
                ]),
              ),
              const SizedBox(height: 18),
              PrimaryButton(
                label: hasUpi ? 'Change UPI ID'.tr : 'Set UPI ID'.tr,
                onTap: _busy ? null : _setUpi,
              ),
              if (!hasUpi) ...[
                const SizedBox(height: 10),
                Center(
                  child: TextButton.icon(
                    key: const ValueKey('my_qr_upload'),
                    onPressed: _busy ? null : _upload,
                    icon: _busy
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.upload_rounded, size: 18),
                    label: Text(_qrUrl.isEmpty ? 'Or upload a QR photo'.tr : 'Change QR photo'.tr),
                  ),
                ),
              ],
            ]),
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
              // Paid by the server when Gora approves the referred driver — not on sign-up.
              Text('3. When Gora approves their account, the reward is added to both wallets'.tr, style: TextStyle(fontSize: 12.5, color: AppColors.textGrey)),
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
