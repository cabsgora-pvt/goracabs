import 'package:flutter/material.dart';
import '../l10n/l10n.dart';
import '../services/api_service.dart';
import '../theme/app_theme.dart';
import '../widgets/ride_ui/ride_tokens.dart';

/// Rides where a friend split the fare with the rider and this account still
/// owes its share. Pull-based — the app has no push notifications yet, so a
/// friend who split a ride finds out here rather than being pinged instantly.
class SplitRequestsScreen extends StatefulWidget {
  const SplitRequestsScreen({super.key});
  @override
  State<SplitRequestsScreen> createState() => _SplitRequestsScreenState();
}

class _SplitRequestsScreenState extends State<SplitRequestsScreen> {
  List<Map<String, dynamic>> _requests = [];
  bool _loading = true;
  final Set<String> _paying = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final r = await ApiService.getSplitRequests();
      final list = ((r['requests'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      if (mounted) setState(() { _requests = list; _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pay(Map<String, dynamic> req) async {
    final rideId = req['rideId'].toString();
    setState(() => _paying.add(rideId));
    final res = await ApiService.paySplitShare(rideId);
    if (!mounted) return;
    setState(() => _paying.remove(rideId));
    if (res['success'] == true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Paid — thanks for splitting the fare!'.tr), backgroundColor: Colors.green),
      );
      _load();
    } else {
      final lowBalance = res['balance'] != null;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
        lowBalance
            ? 'Not enough wallet balance — add money to your wallet first.'.tr
            : (res['error'] ?? 'Payment failed'.tr).toString(),
      )));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Split Requests'.tr)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: _requests.isEmpty
                  ? ListView(children: [
                      SizedBox(height: MediaQuery.of(context).size.height * 0.28),
                      Icon(Icons.call_split, size: 72, color: RideUi.muted(context)),
                      const SizedBox(height: 12),
                      Center(child: Text('No pending split requests'.tr, style: TextStyle(color: RideUi.muted(context)))),
                    ])
                  : ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: _requests.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 12),
                      itemBuilder: (_, i) {
                        final r = _requests[i];
                        final rideId = r['rideId'].toString();
                        final busy = _paying.contains(rideId);
                        final share = (r['share'] as num?) ?? 0;
                        final riderName = '${r['riderName'] ?? 'A friend'.tr}';
                        final initial = riderName.trim().isNotEmpty ? riderName.trim()[0].toUpperCase() : '?';
                        return Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Theme.of(context).cardColor,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: RideUi.divider(context)),
                            boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.03), blurRadius: 8, offset: const Offset(0, 2))],
                          ),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              CircleAvatar(
                                radius: 18,
                                backgroundColor: AppTheme.primaryBlue.withOpacity(0.12),
                                child: Text(initial, style: TextStyle(color: RideUi.accent(context), fontWeight: FontWeight.w700)),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text('{name} split a ride with you'.trf({'name': riderName}),
                                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: RideUi.ink(context))),
                              ),
                            ]),
                            const SizedBox(height: 12),
                            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Icon(Icons.alt_route, size: 16, color: RideUi.muted(context)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text('${r['pickupAddress'] ?? ''} → ${r['dropAddress'] ?? ''}',
                                    style: TextStyle(fontSize: 12.5, color: RideUi.muted(context)), maxLines: 2, overflow: TextOverflow.ellipsis),
                              ),
                            ]),
                            const SizedBox(height: 6),
                            Row(children: [
                              Icon(Icons.local_taxi_outlined, size: 16, color: RideUi.muted(context)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text('{vehicle} • Driver: {driver}'.trf({'vehicle': r['vehicleType'] ?? '', 'driver': r['driverName'] ?? '—'}),
                                    style: TextStyle(fontSize: 12, color: RideUi.muted(context))),
                              ),
                            ]),
                            const SizedBox(height: 14),
                            Container(height: 1, color: RideUi.divider(context)),
                            const SizedBox(height: 12),
                            Row(children: [
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text('Your share'.tr, style: TextStyle(fontSize: 11.5, color: RideUi.muted(context))),
                                  Text('₹${share.toStringAsFixed(0)}',
                                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18, color: RideUi.accent(context))),
                                ]),
                              ),
                              // Flexible + scale-down: a longer label (Hindi) on a
                              // narrow phone shrinks instead of overflowing.
                              Flexible(
                                child: ElevatedButton(
                                  onPressed: busy ? null : () => _pay(r),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppTheme.primaryBlue,
                                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                  ),
                                  child: busy
                                      ? const SizedBox(width: 18, height: 18,
                                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                      : FittedBox(
                                          fit: BoxFit.scaleDown,
                                          child: Text('Pay from Wallet'.tr, maxLines: 1,
                                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                                        ),
                                ),
                              ),
                            ]),
                          ]),
                        );
                      },
                    ),
            ),
    );
  }
}
