import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/widgets/app_widgets.dart';
import '../../../l10n/l10n.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/location_service.dart';
import '../../../utils/call_util.dart';
import '../../ride/widgets/chat_location.dart';

// Batch D15: Captain Help Center. A captain stuck on the road (puncture,
// battery, fuel…) asks; online captains nearby get a push and see the request
// here. One accepts, drives over, helps; the asker taps "I got help". The fee
// per problem is set by the admin (default free) and moves from the asker's
// wallet to the helper's only at that tap.

/// Help types in the app's language (the server sends English labels).
String helpTypeLabel(String key, [String fallback = '']) {
  switch (key) {
    case 'puncture': return 'Flat tyre / puncture'.tr;
    case 'battery': return 'Battery down (jump start)'.tr;
    case 'fuel': return 'Out of fuel / CNG'.tr;
    case 'breakdown': return 'Vehicle breakdown'.tr;
    case 'accident': return 'Minor accident'.tr;
    case 'other': return 'Something else'.tr;
  }
  return fallback.isNotEmpty ? fallback : key;
}

IconData helpTypeIcon(String key) {
  switch (key) {
    case 'puncture': return Icons.tire_repair_rounded;
    case 'battery': return Icons.battery_alert_rounded;
    case 'fuel': return Icons.local_gas_station_rounded;
    case 'breakdown': return Icons.car_repair_rounded;
    case 'accident': return Icons.car_crash_rounded;
  }
  return Icons.help_outline_rounded;
}

/// "Free" or "₹50".
String helpFeeText(num fee) => fee > 0 ? '₹${fee % 1 == 0 ? fee.toInt() : fee}' : 'Free'.tr;

/// A refusal from the server in the app's language (by its code), else its text.
String helpErrorText(Map<String, dynamic> res) {
  switch ((res['code'] ?? '').toString()) {
    case 'BAD_TYPE': return 'Choose what the problem is'.tr;
    case 'NO_LOCATION': return 'Your location is needed so nearby captains can find you. Turn on location and try again.'.tr;
    case 'HELP_OFF': return 'The Help Center is turned off right now.'.tr;
    case 'NOT_APPROVED': return 'Your account is not approved yet'.tr;
    case 'HELP_ACTIVE': return 'You already have a help request. Cancel it to ask again.'.tr;
    case 'LOW_WALLET':
      return 'This help costs {fee} from your wallet. Add money to your wallet first.'
          .trf({'fee': helpFeeText(num.tryParse('${res['fee']}') ?? 0)});
    case 'OWN_REQUEST': return 'This is your own request'.tr;
    case 'ALREADY_HELPING': return 'You are already helping a captain. Finish that first.'.tr;
    case 'TOO_FAR': return 'You are too far from this captain to help.'.tr;
    case 'HELP_TAKEN': return 'Another captain is already helping, or the request was closed.'.tr;
    case 'NOT_HELPER': return 'You are not helping on this request'.tr;
    case 'HELP_CLOSED': return 'This request is already closed'.tr;
    case 'NOT_ACCEPTED': return 'No captain has accepted this request yet'.tr;
  }
  final e = (res['error'] ?? '').toString();
  return e.isNotEmpty ? e : 'Something went wrong. Please try again.'.tr;
}

class HelpCenterPage extends StatefulWidget {
  static const route = '/help-center';
  const HelpCenterPage({super.key});

  /// Where the phone is. Tests replace it.
  @visibleForTesting
  static Future<({double lat, double lng})?> Function() locate = _locate;

  /// How often the page refreshes while open.
  @visibleForTesting
  static Duration every = const Duration(seconds: 10);

  @override
  State<HelpCenterPage> createState() => _HelpCenterPageState();
}

Future<({double lat, double lng})?> _locate() async {
  try {
    final p = await LocationService.getCurrentLocation().timeout(const Duration(seconds: 10));
    return p == null ? null : (lat: p.latitude, lng: p.longitude);
  } catch (_) {
    return null;
  }
}

class _HelpCenterPageState extends State<HelpCenterPage> {
  Map<String, dynamic>? _data;
  bool _loading = true;
  String? _error;
  String? _busy; // the action in flight ('ask', 'accept:<id>', …)
  String? _type;
  final _note = TextEditingController();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(HelpCenterPage.every, (_) => _load(quiet: true));
  }

  @override
  void dispose() {
    _timer?.cancel();
    _note.dispose();
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) setState(() { _loading = _data == null; _error = null; });
    try {
      final res = await DriverApiService.getHelp();
      if (!mounted) return;
      if (res['_status'] != null || res['types'] is! List) {
        if (_data == null) setState(() { _loading = false; _error = helpErrorText(res); });
        return;
      }
      setState(() { _data = res; _loading = false; _error = null; });
    } catch (_) {
      if (!mounted) return;
      if (_data == null) setState(() { _loading = false; _error = 'Could not load the Help Center'.tr; });
    }
  }

  void _snack(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)..hideCurrentSnackBar()..showSnackBar(SnackBar(
      key: const ValueKey('help_snack'),
      content: Text(text),
      backgroundColor: error ? AppColors.red : null,
    ));
  }

  Future<void> _ask() async {
    final type = _type;
    if (type == null) { _snack('Choose what the problem is'.tr, error: true); return; }
    setState(() => _busy = 'ask');
    try {
      final at = await HelpCenterPage.locate();
      if (at == null) {
        _snack('Your location is needed so nearby captains can find you. Turn on location and try again.'.tr, error: true);
        return;
      }
      final res = await DriverApiService.askHelp({
        'type': type, 'note': _note.text.trim(), 'lat': at.lat, 'lng': at.lng,
      });
      if (res['success'] != true) { _snack(helpErrorText(res), error: true); return; }
      final n = num.tryParse('${res['notified']}') ?? 0;
      _note.clear();
      _type = null;
      _snack(n > 0
          ? 'Sent to {n} captains near you'.trf({'n': '$n'})
          : 'Request sent. No captain is online near you right now — we will keep it open for 45 minutes.'.tr);
      await _load(quiet: true);
    } catch (_) {
      _snack('Could not send. Check your connection.'.tr, error: true);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _act(String id, String action, {String? confirm, String? done}) async {
    if (confirm != null) {
      final ok = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
        content: Text(confirm),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: Text('No'.tr)),
          ElevatedButton(key: const ValueKey('help_confirm_yes'), onPressed: () => Navigator.pop(d, true), child: Text('Yes'.tr)),
        ],
      ));
      if (ok != true) return;
    }
    setState(() => _busy = '$action:$id');
    try {
      final res = await DriverApiService.helpAction(id, action);
      if (res['success'] != true) {
        _snack(helpErrorText(res), error: true);
      } else if (done != null) {
        _snack(done);
      }
      await _load(quiet: true);
    } catch (_) {
      _snack('Could not send. Check your connection.'.tr, error: true);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: blueAppBar('Captain Help Center'.tr),
      backgroundColor: AppColors.cardBg,
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final d = _data;
    if (d == null) {
      return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(_error ?? 'Could not load the Help Center'.tr, style: TextStyle(color: AppColors.textGrey)),
        const SizedBox(height: 10),
        OutlinedButton(key: const ValueKey('help_retry'), onPressed: _load, child: Text('Retry'.tr)),
      ]));
    }
    final enabled = d['enabled'] == true;
    final mine = d['mine'] is Map ? Map<String, dynamic>.from(d['mine'] as Map) : null;
    final helping = d['helping'] is Map ? Map<String, dynamic>.from(d['helping'] as Map) : null;
    final nearby = ((d['nearby'] as List?) ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    final canAsk = enabled && (mine == null || mine['status'] == 'done');
    return RefreshIndicator(
      onRefresh: () => _load(quiet: true),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          if (!enabled)
            _info(key: 'help_off', icon: Icons.info_outline_rounded,
                text: 'The Help Center is turned off right now.'.tr),
          if (mine != null) _mineCard(mine),
          if (helping != null) _helpingCard(helping),
          // Someone near needs help: that comes before asking for my own.
          if (nearby.isNotEmpty) ...[
            _sectionTitle('Captains near you who need help'.tr),
            for (final r in nearby) _nearbyCard(r, canHelp: helping == null),
            const SizedBox(height: 8),
          ],
          if (canAsk) _askCard(d),
          if (nearby.isEmpty)
            Padding(
              key: const ValueKey('help_nearby_empty'),
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text('No captain near you needs help right now.'.tr,
                  textAlign: TextAlign.center, style: TextStyle(color: AppColors.textGrey)),
            ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
        child: Text(t, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.textDark)),
      );

  Widget _info({required String key, required IconData icon, required String text}) => Container(
        key: ValueKey(key),
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: AppColors.white, borderRadius: BorderRadius.circular(14)),
        child: Row(children: [
          Icon(icon, color: AppColors.textGrey),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(color: AppColors.textDark))),
        ]),
      );

  Widget _card({required String key, required List<Widget> children, Color? border}) => Container(
        key: ValueKey(key),
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.white,
          borderRadius: BorderRadius.circular(16),
          border: border == null ? null : Border.all(color: border, width: 1.5),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      );

  Widget _problemRow(Map<String, dynamic> r, {String? trailing}) {
    final type = (r['type'] ?? '').toString();
    return Row(children: [
      CircleAvatar(
        radius: 20,
        backgroundColor: AppColors.blueSoft,
        child: Icon(helpTypeIcon(type), color: AppColors.primary, size: 22),
      ),
      const SizedBox(width: 12),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(helpTypeLabel(type, (r['label'] ?? '').toString()),
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppColors.textDark)),
        if ((r['note'] ?? '').toString().isNotEmpty)
          Text(r['note'].toString(), style: TextStyle(color: AppColors.textGrey, fontSize: 13)),
      ])),
      if (trailing != null)
        Text(trailing, style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.textDark)),
    ]);
  }

  ButtonStyle get _blackBtn => ElevatedButton.styleFrom(
        backgroundColor: Colors.black, foregroundColor: Colors.white,
        minimumSize: const Size(0, 46),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      );

  ButtonStyle get _outlineBtn => OutlinedButton.styleFrom(
        foregroundColor: AppColors.textDark,
        minimumSize: const Size(0, 46),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      );

  Widget _spinner() => const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white));

  // My own request: waiting / helper coming / done.
  Widget _mineCard(Map<String, dynamic> m) {
    final id = (m['id'] ?? '').toString();
    final status = (m['status'] ?? '').toString();
    final fee = num.tryParse('${m['fee']}') ?? 0;
    final helper = (m['helperName'] ?? '').toString();
    final phone = (m['helperPhone'] ?? '').toString();
    final km = num.tryParse('${m['helperKm']}');
    final String headline;
    final Color color;
    if (status == 'open') {
      headline = 'Asking captains near you…'.tr;
      color = AppColors.orange;
    } else if (status == 'accepted') {
      headline = '{name} is coming to help'.trf({'name': helper.isNotEmpty ? helper : 'A captain'.tr});
      color = AppColors.primary;
    } else {
      headline = status == 'done' ? 'You got help'.tr : status;
      color = AppColors.green;
    }
    return _card(key: 'help_mine', border: color, children: [
      Text('Your help request'.tr, style: TextStyle(fontSize: 12, color: AppColors.textGrey, fontWeight: FontWeight.w600)),
      const SizedBox(height: 4),
      Text(headline, key: const ValueKey('help_mine_status'),
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: color)),
      const SizedBox(height: 12),
      _problemRow(m, trailing: helpFeeText(fee)),
      if (status == 'accepted' && km != null) ...[
        const SizedBox(height: 10),
        Text('{km} km away'.trf({'km': km.toStringAsFixed(1)}), key: const ValueKey('help_helper_km'),
            style: TextStyle(color: AppColors.textGrey)),
      ],
      if (status == 'done' && fee > 0) ...[
        const SizedBox(height: 10),
        Text('{fee} paid to {name} from your wallet'.trf({'fee': helpFeeText(fee), 'name': helper}),
            style: TextStyle(color: AppColors.textGrey)),
      ],
      if (status == 'open' || status == 'accepted') ...[
        const SizedBox(height: 14),
        if (status == 'accepted')
          Row(children: [
            if (phone.isNotEmpty) ...[
              Expanded(child: OutlinedButton.icon(
                key: const ValueKey('help_call_helper'),
                style: _outlineBtn,
                icon: const Icon(Icons.call_rounded, size: 18),
                label: Text('Call'.tr),
                onPressed: () => dialPhone(phone, context: context),
              )),
              const SizedBox(width: 10),
            ],
            Expanded(flex: 2, child: ElevatedButton(
              key: const ValueKey('help_done'),
              style: _blackBtn,
              onPressed: _busy != null ? null : () => _act(id, 'done',
                  confirm: fee > 0
                      ? 'Confirm you got help? {fee} will go from your wallet to {name}.'.trf({'fee': helpFeeText(fee), 'name': helper})
                      : 'Confirm you got help?'.tr,
                  done: 'Thanks! Help marked as done.'.tr),
              child: _busy == 'done:$id' ? _spinner() : Text('I got help'.tr),
            )),
          ]),
        const SizedBox(height: 8),
        SizedBox(width: double.infinity, child: TextButton(
          key: const ValueKey('help_cancel'),
          onPressed: _busy != null ? null : () => _act(id, 'cancel',
              confirm: 'Cancel your help request?'.tr, done: 'Help request cancelled'.tr),
          child: Text('Cancel request'.tr, style: const TextStyle(color: AppColors.red)),
        )),
      ],
    ]);
  }

  // The request I accepted: call, navigate, or say I can't come.
  Widget _helpingCard(Map<String, dynamic> h) {
    final id = (h['id'] ?? '').toString();
    final name = (h['askerName'] ?? '').toString();
    final phone = (h['askerPhone'] ?? '').toString();
    final fee = num.tryParse('${h['fee']}') ?? 0;
    final km = num.tryParse('${h['km']}');
    final lat = num.tryParse('${h['lat']}'), lng = num.tryParse('${h['lng']}');
    return _card(key: 'help_helping', border: AppColors.primary, children: [
      Text('You are helping'.tr, style: TextStyle(fontSize: 12, color: AppColors.textGrey, fontWeight: FontWeight.w600)),
      const SizedBox(height: 4),
      Text(name.isNotEmpty ? name : 'A captain'.tr,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppColors.primary)),
      const SizedBox(height: 12),
      _problemRow(h, trailing: fee > 0 ? 'Earn {fee}'.trf({'fee': helpFeeText(fee)}) : helpFeeText(fee)),
      if (km != null) ...[
        const SizedBox(height: 8),
        Text('{km} km away'.trf({'km': km.toStringAsFixed(1)}), style: TextStyle(color: AppColors.textGrey)),
      ],
      const SizedBox(height: 14),
      Row(children: [
        if (phone.isNotEmpty) ...[
          Expanded(child: OutlinedButton.icon(
            key: const ValueKey('help_call_asker'),
            style: _outlineBtn,
            icon: const Icon(Icons.call_rounded, size: 18),
            label: Text('Call'.tr),
            onPressed: () => dialPhone(phone, context: context),
          )),
          const SizedBox(width: 10),
        ],
        if (lat != null && lng != null)
          Expanded(child: ElevatedButton.icon(
            key: const ValueKey('help_navigate'),
            style: _blackBtn,
            icon: const Icon(Icons.navigation_rounded, size: 18),
            label: Text('Navigate'.tr),
            onPressed: () async {
              if (!await ChatDirections.to(lat.toDouble(), lng.toDouble())) {
                _snack('Could not open maps'.tr, error: true);
              }
            },
          )),
      ]),
      const SizedBox(height: 8),
      Text(fee > 0
          ? 'When {name} taps "I got help", {fee} comes to your wallet.'.trf({'name': name.isNotEmpty ? name : 'the captain'.tr, 'fee': helpFeeText(fee)})
          : 'Thank you for helping a fellow captain.'.tr,
          style: TextStyle(fontSize: 12, color: AppColors.textGrey)),
      SizedBox(width: double.infinity, child: TextButton(
        key: const ValueKey('help_withdraw'),
        onPressed: _busy != null ? null : () => _act(id, 'withdraw',
            confirm: "Can't go? We will ask other captains near them.".tr, done: 'Okay — other captains are being asked.'.tr),
        child: Text("I can't help now".tr, style: const TextStyle(color: AppColors.red)),
      )),
    ]);
  }

  Widget _askCard(Map<String, dynamic> d) {
    final types = ((d['types'] as List?) ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    final wallet = num.tryParse('${d['walletBalance']}') ?? 0;
    final anyFee = types.any((t) => (num.tryParse('${t['fee']}') ?? 0) > 0);
    return _card(key: 'help_ask', children: [
      Text('Need help on the road?'.tr, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppColors.textDark)),
      const SizedBox(height: 4),
      Text('Captains near you get your request and one comes to help.'.tr,
          style: TextStyle(fontSize: 13, color: AppColors.textGrey)),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final t in types)
          ChoiceChip(
            key: ValueKey('help_type_${t['key']}'),
            avatar: Icon(helpTypeIcon('${t['key']}'), size: 18,
                color: _type == '${t['key']}' ? Colors.white : AppColors.textDark),
            label: Text('${helpTypeLabel('${t['key']}', '${t['label'] ?? ''}')} · ${helpFeeText(num.tryParse('${t['fee']}') ?? 0)}'),
            selected: _type == '${t['key']}',
            selectedColor: Colors.black,
            labelStyle: TextStyle(color: _type == '${t['key']}' ? Colors.white : AppColors.textDark, fontSize: 13),
            showCheckmark: false,
            onSelected: (_) => setState(() => _type = '${t['key']}'),
          ),
      ]),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('help_note'),
        controller: _note,
        maxLength: 300,
        maxLines: 2,
        minLines: 1,
        decoration: InputDecoration(
          hintText: 'Add a note (landmark, what you need)'.tr,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          isDense: true,
        ),
      ),
      if (anyFee)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text('Wallet balance: {b}. The fee is paid only after you get help.'.trf({'b': '₹${wallet.toStringAsFixed(0)}'}),
              key: const ValueKey('help_wallet'), style: TextStyle(fontSize: 12, color: AppColors.textGrey)),
        ),
      SizedBox(width: double.infinity, child: ElevatedButton.icon(
        key: const ValueKey('help_send'),
        style: _blackBtn,
        icon: _busy == 'ask' ? _spinner() : const Icon(Icons.campaign_rounded, size: 20),
        label: Text('Ask captains nearby'.tr, style: const TextStyle(fontWeight: FontWeight.w700)),
        onPressed: _busy != null ? null : _ask,
      )),
    ]);
  }

  Widget _nearbyCard(Map<String, dynamic> r, {required bool canHelp}) {
    final id = (r['id'] ?? '').toString();
    final fee = num.tryParse('${r['fee']}') ?? 0;
    final km = num.tryParse('${r['km']}');
    final name = (r['askerName'] ?? '').toString();
    return _card(key: 'help_req_$id', children: [
      _problemRow(r, trailing: fee > 0 ? 'Earn {fee}'.trf({'fee': helpFeeText(fee)}) : helpFeeText(fee)),
      const SizedBox(height: 8),
      Text([
        if (name.isNotEmpty) name,
        if (km != null) '{km} km away'.trf({'km': km.toStringAsFixed(1)}),
      ].join(' · '), style: TextStyle(color: AppColors.textGrey, fontSize: 13)),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(child: OutlinedButton(
          key: ValueKey('help_decline_$id'),
          style: _outlineBtn,
          onPressed: _busy != null ? null : () => _act(id, 'decline'),
          child: Text('Not now'.tr),
        )),
        const SizedBox(width: 10),
        Expanded(flex: 2, child: ElevatedButton(
          key: ValueKey('help_accept_$id'),
          style: _blackBtn,
          onPressed: _busy != null || !canHelp ? null : () => _act(id, 'accept', done: 'You are helping — call them and go.'.tr),
          child: _busy == 'accept:$id' ? _spinner() : Text("I'll help".tr, style: const TextStyle(fontWeight: FontWeight.w700)),
        )),
      ]),
    ]);
  }
}
