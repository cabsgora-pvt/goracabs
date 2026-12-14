import 'package:flutter/material.dart';
import '../services/api_service.dart';
import '../l10n/l10n.dart';
import '../widgets/ride_ui/ride_ui.dart';

const _red = Color(0xFFD32F2F);

/// Asks Gora to delete the rider's account. Nothing is deleted here: the
/// request goes to the server. Once approved, the next profile call answers
/// {accountDeleted: true} and the app signs the rider out.
///
/// A newer server also sends `deletion: {processInDays, walletBalance,
/// needsWalletAck, blockedReason, duesAmount?}`: the screen then says the
/// account is deleted within N days, and a rider with wallet money must tick
/// "my wallet balance of ₹X will be lost" before the button works. An older
/// server sends no `deletion` and the screen reads as before (admin review).
class DeleteAccountScreen extends StatefulWidget {
  const DeleteAccountScreen({super.key});
  @override
  State<DeleteAccountScreen> createState() => _DeleteAccountScreenState();
}

class _DeleteAccountScreenState extends State<DeleteAccountScreen> {
  bool _loading = true;
  bool _busy = false;
  String? _loadError;
  List<String> _reasons = const [];
  List<Map<String, dynamic>> _requests = const [];
  String? _reason;
  final _note = TextEditingController();

  /// The server's `deletion` block, null on an older server.
  Map<String, dynamic>? _deletion;

  /// The balance from a 400 WALLET_ACK_REQUIRED answer: the server needs the
  /// tick even though the GET did not say so (balance changed meanwhile).
  num? _ackBalance;
  bool _walletAck = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    Map<String, dynamic> res;
    try {
      res = await ApiService.getAccountRequests();
    } catch (_) {
      res = {'error': 'Could not reach Gora. Check your connection and try again.'.tr};
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res['reasons'] is List || res['requests'] is List) {
        _loadError = null;
        _reasons = ((res['reasons'] as List?) ?? const []).map((e) => e.toString()).toList();
        _requests = ((res['requests'] as List?) ?? const [])
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .where((r) => r['kind'] == 'delete')
            .toList();
        if (_reason != null && !_reasons.contains(_reason)) _reason = null;
        _deletion = res['deletion'] is Map ? Map<String, dynamic>.from(res['deletion'] as Map) : null;
        _ackBalance = null;
      } else {
        _loadError = (res['error'] ?? 'Could not load this page'.tr).toString();
      }
    });
  }

  /// Days until a request is processed, when the server says.
  int? get _days {
    final v = _deletion?['processInDays'];
    if (v is num && v > 0) return v.ceil();
    return null;
  }

  /// "Your account will be deleted within N days…", or null (older server).
  String? get _daysText {
    final d = _days;
    if (d == null) return null;
    return d == 1
        ? 'Your account will be deleted within 1 day. You can cancel before then.'.tr
        : 'Your account will be deleted within {n} days. You can cancel before then.'.trf({'n': '$d'});
  }

  num get _walletBalance {
    final v = _ackBalance ?? _deletion?['walletBalance'];
    return v is num ? v : 0;
  }

  /// The wallet tick is needed: the server said so, or refused without it.
  bool get _needsWalletAck => _ackBalance != null || _deletion?['needsWalletAck'] == true;

  bool get _activeRide => _deletion?['blockedReason'] == 'ACTIVE_RIDE';

  static String _rupees(num v) {
    final r = (v * 100).round() / 100;
    return r == r.truncateToDouble() ? r.toInt().toString() : r.toStringAsFixed(2);
  }

  Map<String, dynamic>? get _pending {
    for (final r in _requests) {
      if (r['status'] == 'pending') return r;
    }
    return null;
  }

  /// The latest decided request, shown when it was declined so the rider
  /// knows what happened to it.
  Map<String, dynamic>? get _lastRejected {
    if (_requests.isEmpty) return null;
    final r = _requests.first; // newest first
    return r['status'] == 'rejected' ? r : null;
  }

  static String _date(Object? iso) {
    final t = iso == null ? null : DateTime.tryParse(iso.toString())?.toLocal();
    if (t == null) return '';
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${t.day} ${months[t.month - 1]} ${t.year}';
  }

  void _snack(String msg, {required bool ok}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: ok ? Colors.green.shade700 : Colors.red.shade700,
      behavior: SnackBarBehavior.floating,
    ));
  }

  Future<void> _submit() async {
    final reason = _reason;
    if (reason == null || _busy) return;
    FocusScope.of(context).unfocus();
    final yes = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text('Delete your account?'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
        content: Text(
          _daysText != null
              ? '${_daysText!}\n\n${'Your ride and payment history is kept for our records.'.tr}'
              : 'Your request goes to our team for review. Once it is approved your account is closed and you are signed out of the app.\n\nYour ride and payment history is kept for our records.'
                  .tr,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx, false), child: Text('Cancel'.tr)),
          ElevatedButton(
            onPressed: () => Navigator.pop(dctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: _red, foregroundColor: Colors.white),
            child: Text('Yes, request deletion'.tr),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    setState(() => _busy = true);
    Map<String, dynamic> res;
    try {
      res = await ApiService.requestAccountDeletion(reason, _note.text.trim(),
          walletAck: _needsWalletAck && _walletAck);
    } catch (_) {
      res = {'error': 'Could not reach Gora. Check your connection and try again.'.tr};
    }
    if (!mounted) return;
    if (res['success'] == true && res['request'] is Map) {
      final req = Map<String, dynamic>.from(res['request'] as Map);
      setState(() {
        _busy = false;
        _requests = [req, ..._requests.where((r) => r['id'] != req['id'])];
        _note.clear();
        _reason = null;
        _walletAck = false;
      });
      _snack('Deletion request sent'.tr, ok: true);
    } else if (res['code'] == 'WALLET_ACK_REQUIRED') {
      // The balance changed since the page loaded: show the tick box with
      // the server's figure and let the rider decide.
      final bal = res['walletBalance'];
      setState(() {
        _busy = false;
        _walletAck = false;
        _ackBalance = bal is num ? bal : _walletBalance;
      });
      _snack('Please confirm that your wallet balance will be lost.'.tr, ok: false);
    } else {
      setState(() => _busy = false);
      // The server's own words ("Please choose a reason" …), in Hindi when known.
      _snack((res['error'] ?? 'Could not send the request. Please try again.').toString().tr, ok: false);
    }
  }

  Future<void> _withdraw(String id) async {
    if (_busy) return;
    setState(() => _busy = true);
    Map<String, dynamic> res;
    try {
      res = await ApiService.withdrawAccountRequest(id);
    } catch (_) {
      res = {'error': 'Could not reach Gora. Check your connection and try again.'.tr};
    }
    if (!mounted) return;
    if (res['success'] == true) {
      setState(() {
        _busy = false;
        _requests = _requests.map((r) => r['id'] == id ? {...r, 'status': 'cancelled'} : r).toList();
      });
      _snack('Request withdrawn. Your account stays active.'.tr, ok: true);
    } else {
      setState(() => _busy = false);
      _snack((res['error'] ?? 'Could not withdraw the request. Please try again.'.tr).toString(), ok: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pending;
    final canSubmit = !_loading && _loadError == null && pending == null;
    return Scaffold(
      backgroundColor: RideUi.surface(context),
      appBar: AppBar(
        elevation: 0,
        backgroundColor: RideUi.surface(context),
        title: Text('Delete account'.tr, style: RideUi.title(context, size: 18)),
        centerTitle: false,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(RideUi.gutter, 4, RideUi.gutter, 24),
                children: [
                  if (_loadError != null)
                    NoticeRow(_loadError!, tone: NoticeTone.warning, onRetry: () {
                      setState(() => _loading = true);
                      _load();
                    })
                  else if (pending != null)
                    ..._pendingView(pending)
                  else
                    ..._formView(),
                ],
              ),
            ),
      bottomNavigationBar: canSubmit
          ? Padding(
              // Above the keyboard while typing the note.
              padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
              child: _ctaBar(),
            )
          : null,
    );
  }

  // ── A request is waiting for the admin ──────────────────────────────────
  List<Widget> _pendingView(Map<String, dynamic> r) {
    final on = _date(r['createdAt']);
    final reason = (r['reason'] ?? '').toString();
    return [
      Container(
        key: const ValueKey('delete-pending'),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xFFB45309).withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFB45309).withValues(alpha: 0.35)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.hourglass_top_rounded, color: Color(0xFFB45309), size: 22),
            const SizedBox(width: 8),
            Expanded(child: Text('Deletion requested'.tr, style: RideUi.title(context, size: 16))),
          ]),
          const SizedBox(height: 8),
          Text(
            on.isNotEmpty
                ? 'Deletion requested on {date} — our team will review it'.trf({'date': on})
                : 'Deletion requested — our team will review it'.tr,
            style: RideUi.body(context, size: 14, weight: FontWeight.w600).copyWith(height: 1.35),
          ),
          if (reason.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text('Reason: {reason}'.trf({'reason': reason.tr}), style: RideUi.caption(context, size: 13)),
          ],
          const SizedBox(height: 10),
          if (_daysText != null)
            Text(
              _daysText!,
              key: const ValueKey('delete-days'),
              style: RideUi.caption(context, size: 12.5).copyWith(height: 1.35),
            )
          else
            Text(
              'You can keep using Gora until then. Changed your mind? Withdraw the request and your account stays as it is.'.tr,
              style: RideUi.caption(context, size: 12.5).copyWith(height: 1.35),
            ),
        ]),
      ),
      if (_activeRide) ...[
        const SizedBox(height: 12),
        _activeRideNotice(),
      ],
      const SizedBox(height: 16),
      SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: _busy ? null : () => _withdraw((r['id'] ?? '').toString()),
          icon: _busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.undo_rounded, size: 18),
          label: Text('Withdraw request'.tr),
          style: OutlinedButton.styleFrom(
            foregroundColor: RideUi.accent(context),
            padding: const EdgeInsets.symmetric(vertical: 13),
            side: BorderSide(color: RideUi.accent(context).withValues(alpha: 0.5)),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
          ),
        ),
      ),
      const SizedBox(height: 20),
      _whatHappens(),
    ];
  }

  // ── Choose a reason and send the request ────────────────────────────────
  List<Widget> _formView() {
    final rejected = _lastRejected;
    return [
      Text('We are sorry to see you go'.tr, style: RideUi.title(context, size: 20)),
      const SizedBox(height: 6),
      Text(
          _daysText != null
              ? 'Tell us why you want to delete your account.'.tr
              : 'Tell us why you want to delete your account. Our team reviews every request.'.tr,
          style: RideUi.caption(context, size: 13.5).copyWith(height: 1.35)),
      if (_daysText != null) ...[
        const SizedBox(height: 14),
        NoticeRow(_daysText!, key: const ValueKey('delete-days'), icon: Icons.schedule_rounded),
      ],
      if (_activeRide) ...[
        const SizedBox(height: 12),
        _activeRideNotice(),
      ],
      if (rejected != null) ...[
        const SizedBox(height: 14),
        Builder(builder: (_) {
          final why = (rejected['declineReason'] ?? rejected['adminNote'] ?? '').toString().trim();
          return NoticeRow(
            why.isNotEmpty
                ? 'Your request of {date} was declined: {note}'.trf({'date': _date(rejected['createdAt']), 'note': why})
                : 'Your request of {date} was declined.'.trf({'date': _date(rejected['createdAt'])}),
            key: const ValueKey('delete-declined'),
            tone: NoticeTone.warning,
          );
        }),
      ],
      const SizedBox(height: 20),
      RideSectionTitle('Why are you leaving?'.tr, size: 16),
      const SizedBox(height: 10),
      RideTile(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Column(children: [
          for (var i = 0; i < _reasons.length; i++) ...[
            if (i > 0) const RideDivider(indent: 48),
            _reasonRow(_reasons[i]),
          ],
        ]),
      ),
      const SizedBox(height: 18),
      Text('Anything else? (optional)'.tr, style: RideUi.caption(context, size: 12.5)),
      const SizedBox(height: 6),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        decoration: RideUi.fieldBox(context),
        child: TextField(
          controller: _note,
          enabled: !_busy,
          minLines: 3,
          maxLines: 5,
          maxLength: 500,
          textCapitalization: TextCapitalization.sentences,
          decoration: RideUi.bareInput(context, 'Tell us more so we can improve'.tr, vertical: 10)
              .copyWith(counterText: ''),
          style: RideUi.body(context, size: 14.5, weight: FontWeight.w500),
        ),
      ),
      const SizedBox(height: 20),
      _whatHappens(),
    ];
  }

  Widget _reasonRow(String reason) {
    final selected = _reason == reason;
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _busy ? null : () => setState(() => _reason = reason),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 13),
          child: Row(children: [
            Icon(selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                size: 22, color: selected ? RideUi.accent(context) : RideUi.muted(context)),
            const SizedBox(width: 14),
            Expanded(
              // The server's reasons are English; shown in Hindi when known,
              // and sent back unchanged.
              child: Text(reason.tr,
                  style: RideUi.body(context, size: 14.5, weight: selected ? FontWeight.w800 : FontWeight.w600)),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _activeRideNotice() => NoticeRow(
        'You have a ride in progress. Your request will be processed after it ends.'.tr,
        key: const ValueKey('delete-active-ride'),
        tone: NoticeTone.warning,
      );

  // On the plain surface: InfoLine's grey icon circles vanish on a grey tile.
  Widget _whatHappens() {
    final days = _days;
    return Padding(
      padding: const EdgeInsets.only(left: 2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('What happens next'.tr, style: RideUi.body(context, size: 15, weight: FontWeight.w800)),
        const SizedBox(height: 6),
        if (days == null) ...[
          InfoLine(Icons.fact_check_outlined, 'Our team reviews your request'.tr),
          InfoLine(Icons.logout_rounded, 'Once approved, your account is closed and you are signed out'.tr),
        ] else
          InfoLine(Icons.logout_rounded,
              'Your account is closed and you are signed out after {n} days'.trf({'n': '$days'})),
        InfoLine(Icons.receipt_long_outlined, 'Your ride and payment history is kept for our records'.tr),
        InfoLine(
            Icons.undo_rounded,
            days == null
                ? 'You can withdraw the request while it is under review'.tr
                : 'You can cancel the request before then'.tr),
      ]),
    );
  }

  /// "I understand my wallet balance of ₹X will be lost" — the only money
  /// effect of deleting, so the button stays off until it is ticked.
  Widget _walletAckRow() => Semantics(
        checked: _walletAck,
        child: InkWell(
          key: const ValueKey('delete-wallet-ack'),
          borderRadius: BorderRadius.circular(10),
          onTap: _busy ? null : () => setState(() => _walletAck = !_walletAck),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(_walletAck ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                  size: 22, color: _walletAck ? _red : RideUi.muted(context)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'I understand my wallet balance of ₹{amount} will be lost'.trf({'amount': _rupees(_walletBalance)}),
                  style: RideUi.body(context, size: 13.5, weight: FontWeight.w700).copyWith(height: 1.3),
                ),
              ),
            ]),
          ),
        ),
      );

  Widget _ctaBar() => Container(
        decoration: BoxDecoration(
          color: RideUi.surface(context),
          border: Border(top: BorderSide(color: RideUi.divider(context))),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (_needsWalletAck) ...[
                _walletAckRow(),
                const SizedBox(height: 6),
              ],
              PrimaryRideButton(
                key: const ValueKey('delete-submit'),
                label: _busy
                    ? 'Sending…'.tr
                    : (_reason == null ? 'Choose a reason'.tr : 'Request account deletion'.tr),
                icon: Icons.delete_outline_rounded,
                color: _red,
                onPressed: _busy || _reason == null || (_needsWalletAck && !_walletAck) ? null : _submit,
              ),
            ]),
          ),
        ),
      );
}
