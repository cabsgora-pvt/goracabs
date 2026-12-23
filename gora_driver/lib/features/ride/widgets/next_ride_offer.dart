import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import '../../../core/constants/app_colors.dart';
import '../../../l10n/l10n.dart';
import '../../../models/models.dart' show RideRequestModel, requestMoneyOf;
import '../../../services/app_update.dart';
import '../../../services/driver_api_service.dart';
import '../../../widgets/captain_ui/cap_tokens.dart';
import '../logic/dismissed_requests.dart';
import '../logic/ride_actions.dart' show rideActionError;

// Batch D11: back-to-back rides. Near the end of a taxi trip (admin switch
// dispatch.backToBack) the server lists the next taxi request near the drop
// in the feed, marked afterCurrentTrip. This card shows it on the trip screen
// — Accept queues it, Decline hides it — and once one is queued says so. The
// queued ride opens by itself when this trip ends (home's ride resumer).

/// The next-ride requests in a feed reply (afterCurrentTrip rows only),
/// without ones declined / timed out on this phone or already lapsed.
List<Map<String, dynamic>> nextRideRequestsOf(Map<String, dynamic> res, {DateTime? now}) {
  final t = now ?? DriverApiService.serverNow();
  final out = <Map<String, dynamic>>[];
  for (final r in (res['rides'] as List?) ?? const []) {
    if (r is! Map || r['afterCurrentTrip'] != true) continue;
    final m = Map<String, dynamic>.from(r);
    if ((m['id'] ?? '').toString().isEmpty) continue;
    if (DismissedRequests.isSuppressedJson(m)) continue;
    final exp = DateTime.tryParse((m['offerExpiresAt'] ?? '').toString());
    if (m['offeredToMe'] == true && exp != null && !exp.isAfter(t)) continue;
    out.add(m);
  }
  return out;
}

/// "₹180" — what the captain keeps (or the fare), as on the request cards.
String nextRideMoney(Map<String, dynamic> r) {
  try {
    final m = requestMoneyOf(RideRequestModel.fromJson(r));
    return '₹${m.headline.round()}';
  } catch (_) {
    return '₹${r['fare'] ?? r['totalFare'] ?? ''}';
  }
}

class NextRideOffer extends StatefulWidget {
  /// The trip under way (its own id is never offered as "next").
  final String rideId;
  /// True while the trip is under way (started); the card polls only then.
  final bool active;
  /// How often the feed is read while active.
  final Duration every;
  const NextRideOffer({super.key, required this.rideId, required this.active, this.every = const Duration(seconds: 5)});

  @override
  State<NextRideOffer> createState() => _NextRideOfferState();
}

class _NextRideOfferState extends State<NextRideOffer> with WidgetsBindingObserver {
  Timer? _t;
  Timer? _tick;
  bool _polling = false;
  bool _busy = false;
  Map<String, dynamic>? _offer;
  /// The ride accepted to drive next (pickup shown on the chip).
  Map<String, dynamic>? _queued;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sync();
  }

  /// an3-1223 item 11d: the app is in the background (the online service
  /// polls the feed there itself). This card's own poll — every 5 s, on top
  /// of the service's — pauses until the app is back in front.
  static bool get _away {
    final s = WidgetsBinding.instance.lifecycleState;
    return s == AppLifecycleState.paused || s == AppLifecycleState.hidden || s == AppLifecycleState.detached;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _sync();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _t?.cancel();
      _t = null;
    }
  }

  @override
  void didUpdateWidget(covariant NextRideOffer old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active) _sync();
  }

  void _sync() {
    _t?.cancel();
    _t = null;
    if (!widget.active || _queued != null || _away) return;
    unawaited(_poll());
    _t = Timer.periodic(widget.every, (_) => _poll());
  }

  Future<void> _poll() async {
    if (_polling || _busy || _queued != null || !mounted || _away) return;
    // an3-1223 item 1: a required update waits for this trip to end — no
    // next ride is offered on top of it.
    if (AppUpdate.notice.value.level == UpdateLevel.required) return;
    _polling = true;
    try {
      final res = await DriverApiService.getPendingRequests();
      if (!mounted || res['error'] != null) return;
      final list = nextRideRequestsOf(res).where((r) => r['id'].toString() != widget.rideId).toList();
      final next = list.isEmpty ? null : list.first;
      if (next?['id'] != _offer?['id']) {
        if (next != null) unawaited(HapticFeedback.heavyImpact());
        setState(() => _offer = next);
        _startTick();
      }
    } catch (_) {
      // A missed poll: the next one tries again.
    } finally {
      _polling = false;
    }
  }

  void _startTick() {
    _tick?.cancel();
    if (_offer == null) return;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final left = _secondsLeft();
      if (left != null && left <= 0) {
        _dismiss(timedOut: true);
      } else {
        setState(() {});
      }
    });
  }

  int? _secondsLeft() {
    final o = _offer;
    if (o == null || o['offeredToMe'] != true) return null;
    final exp = DateTime.tryParse((o['offerExpiresAt'] ?? '').toString());
    if (exp == null) return null;
    return exp.difference(DriverApiService.serverNow()).inSeconds;
  }

  void _dismiss({bool timedOut = false}) {
    final o = _offer;
    if (o == null) return;
    DismissedRequests.dismiss(o['id'].toString(),
        offerExpiresAt: DateTime.tryParse((o['offerExpiresAt'] ?? '').toString()));
    _tick?.cancel();
    if (mounted) setState(() => _offer = null);
  }

  Future<void> _decline() async {
    final o = _offer;
    if (o == null) return;
    _dismiss();
    try { await DriverApiService.rejectRide(o['id'].toString()); } catch (_) {}
  }

  Future<void> _accept() async {
    final o = _offer;
    if (o == null || _busy) return;
    setState(() => _busy = true);
    _tick?.cancel();
    Map<String, dynamic> res;
    try {
      res = await DriverApiService.acceptRide(o['id'].toString());
    } catch (_) {
      res = {'error': 'Could not reach the server — the ride was not accepted. Try again.'.tr};
    }
    if (!mounted) return;
    if (res['error'] == null) {
      _t?.cancel();
      setState(() {
        _busy = false;
        _queued = o;
        _offer = null;
      });
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    _dismiss();
    setState(() => _busy = false);
    messenger?.showSnackBar(SnackBar(
      key: const ValueKey('next_ride_failed'),
      content: Text('Could not accept the next ride: {error}'.trf({'error': rideActionError(res)})),
      backgroundColor: AppColors.red,
    ));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _t?.cancel();
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _queued;
    if (q != null) {
      return Container(
        key: const ValueKey('next_ride_queued'),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: Cap.accent.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Cap.accent.withValues(alpha: 0.35)),
        ),
        child: Row(children: [
          Icon(Icons.queue_rounded, size: 18, color: Cap.accent),
          const SizedBox(width: 8),
          Expanded(child: Text(
            'Next ride booked: {pickup}. It opens when this ride ends.'.trf({'pickup': (q['pickupAddress'] ?? '').toString()}),
            maxLines: 2, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.textDark),
          )),
        ]),
      );
    }
    final o = _offer;
    if (o == null) return const SizedBox.shrink();
    final left = _secondsLeft();
    final km = o['pickupDistance'];
    return Container(
      key: const ValueKey('next_ride_offer'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: Cap.navy,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          const Icon(Icons.bolt_rounded, size: 18, color: Colors.amber),
          const SizedBox(width: 6),
          Expanded(child: Text('Next ride request'.tr, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 14))),
          Text(nextRideMoney(o), key: const ValueKey('next_ride_money'),
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w900, fontSize: 16)),
          if (left != null) ...[
            const SizedBox(width: 8),
            Text('${left.clamp(0, 999)}s', key: const ValueKey('next_ride_countdown'),
                style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.w800, fontSize: 13)),
          ],
        ]),
        const SizedBox(height: 4),
        Text((o['pickupAddress'] ?? '').toString(), maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
        Text(
          [
            if (km is num) '{n} km away'.trf({'n': km.toStringAsFixed(1)}),
            'after this ride'.tr,
          ].join(' · '),
          maxLines: 1, overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white54, fontSize: 11.5),
        ),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: OutlinedButton(
            key: const ValueKey('next_ride_decline'),
            onPressed: _busy ? null : _decline,
            style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white38),
                padding: const EdgeInsets.symmetric(vertical: 8)),
            child: Text('Decline'.tr),
          )),
          const SizedBox(width: 10),
          Expanded(child: FilledButton(
            key: const ValueKey('next_ride_accept'),
            onPressed: _busy ? null : _accept,
            style: FilledButton.styleFrom(backgroundColor: AppColors.green, foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 8)),
            child: _busy
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : Text('Accept'.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
          )),
        ]),
      ]),
    );
  }
}
