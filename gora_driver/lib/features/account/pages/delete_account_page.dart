import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../services/driver_api_service.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import 'zone_page.dart' show shortDate;
import '../../../l10n/l10n.dart';

/// The server's deletion terms (C5, GET account-request → `deletion`). Null
/// from servers before C5: the page then reads as before (the admin decides).
class DeletionInfo {
  final int processInDays;
  final num walletBalance;
  final bool needsWalletAck;
  /// null | 'ACTIVE_RIDE' | 'DRIVER_DUES'
  final String? blockedReason;
  final num duesAmount;
  final String declineReason;
  const DeletionInfo({
    this.processInDays = 7,
    this.walletBalance = 0,
    this.needsWalletAck = false,
    this.blockedReason,
    this.duesAmount = 0,
    this.declineReason = '',
  });

  static DeletionInfo? fromJson(Object? v) {
    if (v is! Map) return null;
    num n(Object? x) => x is num ? x : num.tryParse('${x ?? ''}') ?? 0;
    final days = n(v['processInDays']).toInt();
    final blocked = (v['blockedReason'] ?? '').toString();
    return DeletionInfo(
      processInDays: days > 0 ? days : 7,
      walletBalance: n(v['walletBalance']),
      needsWalletAck: v['needsWalletAck'] == true,
      blockedReason: blocked.isEmpty ? null : blocked,
      duesAmount: n(v['duesAmount']),
      declineReason: (v['declineReason'] ?? '').toString().trim(),
    );
  }
}

String _rupees(num v) => '₹${v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2)}';

/// Why the last delete request was declined (C5: shown to the driver):
/// `deletion.declineReason`, else the newest delete request when it was
/// rejected (its `declineReason`, or the admin's note on older servers).
String declineReasonOf(Map<String, dynamic> res) {
  final info = res['deletion'];
  if (info is Map) {
    final r = (info['declineReason'] ?? '').toString().trim();
    if (r.isNotEmpty) return r;
  }
  final deletes = ((res['requests'] as List?) ?? const [])
      .whereType<Map>()
      .where((r) => r['kind'] == 'delete')
      .toList()
    ..sort((a, b) => (b['createdAt'] ?? '').toString().compareTo((a['createdAt'] ?? '').toString()));
  if (deletes.isEmpty || deletes.first['status'] != 'rejected') return '';
  final last = deletes.first;
  return (last['declineReason'] ?? last['adminNote'] ?? '').toString().trim();
}

// Asks for this account to be deleted, with a reason. With a C5 server: it is
// deleted within N days unless withdrawn (a wallet balance is lost — the
// driver must tick that they understand; dues must be cleared first). With an
// older server: the admin reviews the request. It can be withdrawn until then.
class DeleteAccountPage extends StatefulWidget {
  static const route = '/delete-account';
  const DeleteAccountPage({super.key});
  @override
  State<DeleteAccountPage> createState() => _DeleteAccountPageState();
}

class _DeleteAccountPageState extends State<DeleteAccountPage> {
  // Used when the server sends no list.
  static const _fallbackReasons = ['I no longer need the app', 'Other'];

  List<String> _reasons = const [];
  Map<String, dynamic>? _pending; // open delete request, if any
  String? _reason, _error;
  final _note = TextEditingController();
  bool _loading = true, _busy = false;
  DeletionInfo? _info;
  String _declined = '';
  // "I understand my wallet balance of ₹X will be lost".
  bool _walletAck = false;

  bool get _canSubmit => _reason != null && !(_info?.needsWalletAck == true && !_walletAck);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() { _note.dispose(); super.dispose(); }

  Future<void> _load() async {
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.getAccountRequests();
    } catch (_) {
      res = {'error': 'Could not reach the server. Check your connection.'.tr};
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = res['error']?.toString();
      if (_error != null) return;
      final reasons = ((res['reasons'] as List?) ?? const []).map((r) => r.toString()).where((r) => r.isNotEmpty).toList();
      _reasons = reasons.isNotEmpty ? reasons : _fallbackReasons;
      _pending = ((res['requests'] as List?) ?? const [])
          .whereType<Map>()
          .map((r) => Map<String, dynamic>.from(r))
          .where((r) => r['kind'] == 'delete' && r['status'] == 'pending')
          .firstOrNull;
      final info = DeletionInfo.fromJson(res['deletion']);
      // A different balance than the one ticked: tick again.
      if (info?.walletBalance != _info?.walletBalance) _walletAck = false;
      _info = info;
      _declined = declineReasonOf(res);
    });
  }

  void _snack(String text, {Color? color}) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), backgroundColor: color));

  Future<void> _submit() async {
    final reason = _reason;
    if (reason == null) return;
    final info = _info;
    if (info?.needsWalletAck == true && !_walletAck) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('delete-confirm-dialog'),
        title: Text('Delete your account?'.tr),
        content: Text(info != null
            ? 'Your account will be deleted within {n} days. You can cancel before then.'.trf({'n': info.processInDays})
            : 'We will send your request to the admin. Your account is deleted only after '
                'they review and approve it. You can withdraw the request until then.'.tr),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel'.tr)),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Yes, request deletion'.tr, style: const TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.createAccountRequest({
        'kind': 'delete',
        'reason': reason,
        'note': _note.text.trim(),
        // C5: sent once the server told us the terms (a C5 server). A balance
        // is forfeited only with this explicit true.
        if (info != null) 'walletAck': info.needsWalletAck && _walletAck,
      });
    } catch (_) {
      res = {'error': 'Could not reach the server'.tr};
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (res['code'] == 'WALLET_ACK_REQUIRED') {
      // The balance changed (or was not known): show it and the checkbox.
      _snack('Your wallet has a balance. Tick the box to confirm it will be lost.'.tr, color: AppColors.red);
      setState(() => _walletAck = false);
      _load();
      return;
    }
    if (res['error'] != null) {
      _snack(res['error'].toString(), color: AppColors.red);
      return;
    }
    _snack(info != null
        ? 'Deletion requested. You can withdraw it until your account is deleted.'.tr
        : 'Deletion requested. The admin will review it.'.tr, color: AppColors.green);
    if (res['request'] is Map) {
      setState(() => _pending = Map<String, dynamic>.from(res['request'] as Map));
    } else {
      _load();
    }
  }

  Future<void> _withdraw() async {
    final id = (_pending?['id'] ?? '').toString();
    setState(() => _busy = true);
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.withdrawAccountRequest(id);
    } catch (_) {
      res = {'error': 'Could not reach the server'.tr};
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (res['error'] != null) {
      _snack(res['error'].toString(), color: AppColors.red);
      return;
    }
    _snack('Request withdrawn. Your account stays active.'.tr, color: AppColors.green);
    setState(() { _pending = null; _reason = null; _note.clear(); });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: blueAppBar('Delete account'.tr),
      backgroundColor: Cap.tile,
      body: _loading
          ? const AppLoader()
          : _error != null
              ? CapEmpty(
                  icon: Icons.cloud_off_rounded,
                  title: 'Could not load'.tr,
                  message: _error,
                  action: SizedBox(
                    width: 180,
                    child: CapButton(label: 'Try again'.tr, height: 46, onPressed: () {
                      setState(() { _loading = true; _error = null; });
                      _load();
                    }),
                  ),
                )
              : _pending != null
                  ? _pendingView()
                  : _formView(),
    );
  }

  /// Dues / a ride in progress: the request waits for them (C5).
  List<Widget> _blockedNotes() {
    final info = _info;
    if (info == null) return const [];
    return [
      if (info.blockedReason == 'DRIVER_DUES')
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: CapBanner(
            key: const ValueKey('delete-dues'),
            icon: Icons.account_balance_wallet_outlined,
            tone: CapTone.danger,
            text: 'Clear your dues of {amount} first; your request will be processed after that.'
                .trf({'amount': _rupees(info.duesAmount > 0 ? info.duesAmount : -info.walletBalance)}),
          ),
        ),
      if (info.blockedReason == 'ACTIVE_RIDE')
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: CapBanner(
            key: const ValueKey('delete-active-ride'),
            icon: Icons.directions_car_outlined,
            tone: CapTone.warning,
            text: 'You have a ride in progress. Your request will be processed after it ends.'.tr,
          ),
        ),
    ];
  }

  Widget _pendingView() {
    final date = shortDate(_pending!['createdAt']);
    final info = _info;
    return ListView(padding: const EdgeInsets.all(16), children: [
      if (info != null)
        CapBanner(
          key: const ValueKey('delete-pending-days'),
          icon: Icons.hourglass_top_rounded,
          tone: CapTone.warning,
          title: date.isNotEmpty
              ? 'Deletion requested on {date}'.trf({'date': date})
              : 'Deletion requested'.tr,
          text: 'Your account will be deleted within {n} days. You can cancel before then.'.trf({'n': info.processInDays}),
        )
      else
        CapBanner(
          icon: Icons.hourglass_top_rounded,
          tone: CapTone.warning,
          title: date.isNotEmpty
              ? 'Deletion requested on {date} — waiting for admin'.trf({'date': date})
              : 'Deletion requested — waiting for admin'.tr,
          text: 'The admin reviews your request before the account is deleted. '
              'Changed your mind? Withdraw the request and your account stays as it is.'.tr,
        ),
      ..._blockedNotes(),
      if ((_pending!['reason'] ?? '').toString().isNotEmpty) ...[
        const SizedBox(height: 12),
        CapCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Reason'.tr, style: Cap.caption(size: 12)),
            const SizedBox(height: 2),
            Text(_pending!['reason'].toString().tr, style: Cap.body(size: 14.5, weight: FontWeight.w700)),
          ]),
        ),
      ],
      const SizedBox(height: 20),
      CapButton(
        label: 'Withdraw request'.tr,
        icon: Icons.undo_rounded,
        tone: CapButtonTone.outline,
        loading: _busy,
        onPressed: _withdraw,
      ),
    ]);
  }

  Widget _formView() {
    return Column(children: [
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 16), children: [
          if (_declined.isNotEmpty) ...[
            CapBanner(
              key: const ValueKey('delete-declined'),
              icon: Icons.report_gmailerrorred_rounded,
              tone: CapTone.danger,
              title: 'Your last deletion request was declined'.tr,
              text: _declined,
            ),
            const SizedBox(height: 12),
          ],
          if (_info != null)
            CapBanner(
              key: const ValueKey('delete-days'),
              icon: Icons.info_outline_rounded,
              title: 'Your account will be deleted within {n} days. You can cancel before then.'.trf({'n': _info!.processInDays}),
              text: 'Until then you can withdraw the request from this screen. Records of your rides and payments are kept as the law requires.'.tr,
            )
          else
            CapBanner(
              icon: Icons.info_outline_rounded,
              title: 'The admin reviews this request'.tr,
              text: 'Your account is not deleted straight away. Our team checks your request first, '
                  'and you can withdraw it until then.'.tr,
            ),
          ..._blockedNotes(),
          CapSectionTitle('Why are you leaving?'.tr),
          Container(
            decoration: BoxDecoration(
              color: Cap.surface,
              borderRadius: BorderRadius.circular(Cap.radius),
              border: Border.all(color: Cap.divider),
            ),
            child: RadioGroup<String>(
              groupValue: _reason,
              onChanged: (v) => setState(() => _reason = v),
              child: Column(children: [
                for (final r in _reasons)
                  RadioListTile<String>(
                    value: r,
                    activeColor: Cap.accent,
                    // The English reason is what is sent; only its label is translated.
                    title: Text(r.tr, style: Cap.body(size: 14.5)),
                  ),
              ]),
            ),
          ),
          const SizedBox(height: 16),
          CapLabel('Anything else? (optional)'.tr),
          TextField(
            controller: _note,
            maxLength: 500,
            maxLines: 3,
            decoration: Cap.input(hint: 'Tell us more'.tr),
          ),
          if (_info?.needsWalletAck == true)
            Container(
              margin: const EdgeInsets.only(top: 4),
              decoration: BoxDecoration(
                color: Cap.surface,
                borderRadius: BorderRadius.circular(Cap.radius),
                border: Border.all(color: AppColors.red.withValues(alpha: 0.5)),
              ),
              child: CheckboxListTile(
                key: const ValueKey('delete-wallet-ack'),
                value: _walletAck,
                activeColor: AppColors.red,
                controlAffinity: ListTileControlAffinity.leading,
                onChanged: (v) => setState(() => _walletAck = v == true),
                title: Text('I understand my wallet balance of {amount} will be lost'
                    .trf({'amount': _rupees(_info!.walletBalance)}), style: Cap.body(size: 14.5, weight: FontWeight.w600)),
              ),
            ),
        ]),
      ),
      CapBottomBar(
        child: CapButton(
          key: const ValueKey('delete-submit'),
          label: 'Request account deletion'.tr,
          tone: CapButtonTone.danger,
          loading: _busy,
          onPressed: _canSubmit ? _submit : null,
        ),
      ),
    ]);
  }
}
