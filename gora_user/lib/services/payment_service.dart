import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';
import '../l10n/l10n.dart';
import 'api_service.dart';
import 'session_guard.dart';

/// Razorpay success proofs not yet confirmed by Gora.
///
/// Razorpay has taken the money the moment its checkout reports success; only
/// the verify call then tells Gora. When that call never arrived — no signal,
/// the app killed in between, a 502 — the money was in limbo until support
/// found it. Each proof ({orderId, paymentId, signature, purpose, rideId}) is
/// now written to secure storage BEFORE verify is called, removed once verify
/// settles it, and verified again at the next app start / resume until it does
/// ([PaymentService.retryPendingProofs]).
class PendingPaymentProofs {
  PendingPaymentProofs._();

  static const _key = 'pending_payment_proofs';
  static const FlutterSecureStorage _store = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  /// Proofs older than this are dropped: by then the Razorpay webhook (or
  /// support) has long settled the payment, and a dead proof is not retried forever.
  static const maxAge = Duration(days: 7);

  static Future<List<Map<String, dynamic>>> load() async {
    try {
      final raw = await _store.read(key: _key);
      if (raw == null || raw.isEmpty) return [];
      final v = jsonDecode(raw);
      if (v is! List) return [];
      return [for (final e in v) if (e is Map) Map<String, dynamic>.from(e)];
    } catch (_) {
      return [];
    }
  }

  static Future<void> _save(List<Map<String, dynamic>> list) async {
    try {
      if (list.isEmpty) {
        await _store.delete(key: _key);
      } else {
        await _store.write(key: _key, value: jsonEncode(list));
      }
    } catch (_) {}
  }

  /// Keeps [proof] (one per paymentId).
  static Future<void> add(Map<String, dynamic> proof) async {
    final id = '${proof['paymentId'] ?? ''}';
    if (id.isEmpty) return;
    final list = (await load()).where((p) => p['paymentId'] != id).toList()
      ..add({...proof, 'savedAt': DateTime.now().toUtc().toIso8601String()});
    await _save(list);
  }

  static Future<void> remove(String paymentId) async {
    final list = await load();
    final kept = list.where((p) => p['paymentId'] != paymentId).toList();
    if (kept.length != list.length) await _save(kept);
  }

  /// Forgets every proof (log out: they belong to this rider's session; the
  /// Razorpay webhook settles any the app could not).
  static Future<void> clear() => _save(const []);
}

class PaymentResult {
  final bool success;
  final String? error;
  final num? balance; // wallet balance after top-up (for wallet purpose)
  final String? paymentId;
  // Razorpay order + signature for a verified payment. The server re-checks
  // both when a booking that was paid upfront is tied to its ride, so the
  // payment can be refunded if no driver is ever found.
  final String? orderId;
  final String? signature;
  /// Why the checkout ended without a payment, when it did.
  final CheckoutFailure? failure;
  /// Razorpay may have the money and Gora has not confirmed it yet: verify
  /// got no final answer (the proof is kept and sent again), or the checkout
  /// closed without its answer (one that still comes is verified —
  /// [PaymentService.lateCheckoutSuccess]). Not a failure to pay again over.
  final bool confirming;
  const PaymentResult(this.success,
      {this.error, this.balance, this.paymentId, this.orderId, this.signature, this.failure, this.confirming = false});

  /// What /rides/book needs to tie an upfront online payment to the ride.
  Map<String, String>? get bookingProof => (paymentId ?? '').isNotEmpty && (orderId ?? '').isNotEmpty && (signature ?? '').isNotEmpty
      ? {'orderId': orderId!, 'paymentId': paymentId!, 'signature': signature!}
      : null;
}

/// Why a payment did not go through, as the rider is told.
enum CheckoutFailure {
  /// The rider closed the checkout.
  cancelled,

  /// The connection failed: the checkout, or Gora before it.
  network,

  /// Refused (the bank, the card, Razorpay) — the reason is said.
  failed,

  /// The checkout closed without telling how it ended (its answer was lost).
  unknown,
}

/// What came back from the Razorpay checkout sheet itself.
class CheckoutOutcome {
  final bool success;
  final String? paymentId;
  final String? orderId;
  final String? signature;
  /// Razorpay's reason, when it gave one.
  final String? error;
  final CheckoutFailure? failure;
  const CheckoutOutcome.paid({required this.paymentId, required this.orderId, required this.signature})
      : success = true, error = null, failure = null;
  const CheckoutOutcome.failed(this.error, {this.failure = CheckoutFailure.failed})
      : success = false, paymentId = null, orderId = null, signature = null;

  /// What the rider reads: never empty, and says whether it was cancelled, the
  /// connection, or a refusal (with its reason).
  String get message => checkoutFailureMessage(failure ?? CheckoutFailure.failed, error);
}

/// The rider's sentence for a payment that did not go through.
String checkoutFailureMessage(CheckoutFailure failure, [String? reason]) {
  switch (failure) {
    case CheckoutFailure.cancelled:
      return 'Payment cancelled. You can try again when you are ready.'.tr;
    case CheckoutFailure.network:
      return 'Payment interrupted: the connection is weak. If money was deducted, Gora will confirm it automatically. Check your connection and try again.'.tr;
    case CheckoutFailure.unknown:
      return "We couldn't confirm the payment. If money was deducted, Gora will confirm it automatically — please check before paying again.".tr;
    case CheckoutFailure.failed:
      final r = (reason ?? '').trim();
      return r.isEmpty
          ? 'Payment failed. Please try again or choose another way to pay.'.tr
          : 'Payment failed: {reason}'.trf({'reason': r});
  }
}

/// Razorpay's error ([code], [message]) as an outcome the rider can read.
///
/// The message is often Razorpay's JSON
/// (`{"error":{"description":"…","reason":"payment_cancelled"}}`) or empty:
/// shown as it was, it read as gibberish — or as an empty bar, a silent close.
CheckoutOutcome checkoutFailureOf(int? code, String? message) {
  String? description;
  String? reason;
  final raw = (message ?? '').trim();
  if (raw.startsWith('{')) {
    try {
      final j = jsonDecode(raw);
      final e = j is Map && j['error'] is Map ? j['error'] as Map : (j is Map ? j : const {});
      description = e['description']?.toString();
      reason = e['reason']?.toString();
    } catch (_) {}
  }
  var text = (description ?? (raw.startsWith('{') ? '' : raw)).trim();
  if (const {'undefined', 'null', 'NA'}.contains(text)) text = '';
  final lower = '$text ${reason ?? ''}'.toLowerCase();
  if (code == Razorpay.NETWORK_ERROR || code == Razorpay.TLS_ERROR || lower.contains('network') ||
      lower.contains('internet') || lower.contains('timed out') || lower.contains('timeout')) {
    return CheckoutOutcome.failed(text.isEmpty ? null : text, failure: CheckoutFailure.network);
  }
  if (code == Razorpay.PAYMENT_CANCELLED || lower.contains('cancel')) {
    return CheckoutOutcome.failed(text.isEmpty ? null : text, failure: CheckoutFailure.cancelled);
  }
  return CheckoutOutcome.failed(text.isEmpty ? null : text, failure: CheckoutFailure.failed);
}

/// Watches for the checkout to close without an answer.
///
/// Razorpay's checkout is its own screen: Gora's goes to the background while
/// it is open and comes back when it closes, its answer arriving with it. When
/// the phone dropped the checkout (low memory while in a UPI app, a weak
/// network killing its page), the answer can be lost, and the payment just
/// never ended — a spinner or a dead "Pay" button. After the app is back for
/// [resyncAfter], the plugin is asked for a lost answer ([resync]); after
/// [giveUpAfter] with none, the payment ends as [CheckoutFailure.unknown]
/// ([giveUp]) so the rider can see what happened and try again.
///
/// Only where the checkout is its own screen (Android): on iOS it runs inside
/// Gora's ([checkoutRunsInApp]), so "back" says nothing about it — no
/// watchdog is armed there.
class CheckoutWatchdog with WidgetsBindingObserver {
  final VoidCallback resync;
  final VoidCallback giveUp;
  final Duration resyncAfter;
  final Duration giveUpAfter;
  CheckoutWatchdog({
    required this.resync,
    required this.giveUp,
    this.resyncAfter = const Duration(seconds: 3),
    this.giveUpAfter = const Duration(seconds: 15),
  });

  bool _left = false;
  Timer? _resyncTimer, _giveUpTimer;

  void start() => WidgetsBinding.instance.addObserver(this);

  void stop() {
    WidgetsBinding.instance.removeObserver(this);
    _cancel();
  }

  void _cancel() {
    _resyncTimer?.cancel();
    _giveUpTimer?.cancel();
    _resyncTimer = _giveUpTimer = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Back only counts once the app had left for the checkout.
      if (!_left) return;
      _cancel();
      _resyncTimer = Timer(resyncAfter, resync);
      _giveUpTimer = Timer(giveUpAfter, giveUp);
    } else {
      // Out again (the checkout, a UPI app): its answer is not due yet.
      _left = true;
      _cancel();
    }
  }
}

/// Whether the Razorpay checkout runs inside Gora's own screen on [platform].
///
/// iOS: the checkout is a view shown over Gora's, so Gora never leaves for it
/// — and when the rider switches to a UPI app and back, or pulls down the
/// notification shade for a card OTP, Gora counts as resumed while the
/// checkout is still open and verifying. A resume watchdog there gave up
/// after 15 s and dropped the real success that came after it: never
/// verified, the trip not booked, the rider likely to pay again. Its answer
/// always comes back with the checkout itself (the plugin's open call), so
/// none is armed on iOS.
///
/// Android: the checkout is its own activity; Gora resumes once it has closed.
bool checkoutRunsInApp(TargetPlatform platform) => platform == TargetPlatform.iOS;

/// What the rider reads when a payment that had ended as "not confirmed"
/// went through after all and Gora has it.
const kLatePaymentConfirmed = 'Your payment went through after all and has been confirmed. Please do not pay again.';

/// The same for a trip paid before booking (outstation): nothing was booked,
/// and the payment goes back to the wallet by itself (goraadmin lib/prepay:
/// a prepayment no booking claims in 30 minutes is refunded to the wallet).
const kLatePrepayRefund = 'Your payment went through after all, but the trip was not booked. '
    'The money will be returned to your Gora wallet within about 30 minutes.';

/// What to tell the rider about a late checkout success for [purpose], once
/// verify answered [v].
String lateSuccessMessage(String purpose, String? rideId, Map<String, dynamic> v) {
  final accepted = v['success'] == true || v['alreadyCredited'] == true || v['alreadyProcessed'] == true;
  final refused = !accepted && PaymentService.verifyIsFinal(v);
  if (refused) return (v['error']?.toString() ?? 'Payment could not be confirmed').tr;
  // A prepayment (no ride yet): recorded by verify — or by a later retry of
  // the saved proof — and then refunded unless a booking claims it.
  if (purpose == 'outstation_prepay' || (purpose == 'ride' && (rideId ?? '').isEmpty)) return kLatePrepayRefund.tr;
  return accepted ? kLatePaymentConfirmed.tr : PaymentService.confirmingLater.tr;
}

/// A wallet top-up Razorpay may have taken that Gora has not confirmed yet
/// ([PaymentResult.confirming]). While it is set, Add Money stays off — in the
/// sheet that started it and in any sheet opened after it — so the rider is
/// not led into paying twice. [paymentId] is null while the checkout's own
/// answer is still outstanding (it closed as "unknown").
class WalletTopUpWait {
  final String orderId;
  String? paymentId;
  final num amount;
  final DateTime since;
  WalletTopUpWait({required this.orderId, this.paymentId, required this.amount, required this.since});
}

/// How a [WalletTopUpWait] stands after [PaymentService.checkWalletTopUp].
enum WalletTopUpCheck {
  /// Nothing is being waited for.
  none,

  /// Still not known: Add stays off.
  waiting,

  /// The wallet has the money (verify accepted it, or the wallet shows the
  /// credit for this payment).
  credited,

  /// Gora settled it without a credit (verify refused it for good), or there
  /// is nothing left to confirm: Add comes back.
  failed,

  /// [PaymentService.walletConfirmTimeout] passed with no answer: Add comes
  /// back, with "check before paying again".
  timedOut,
}

/// The outcome of paying an online ride (POST /payment/razorpay/verify with
/// purpose 'ride' and the ride id).
class RidePaymentResult {
  /// Razorpay took the money and the server accepted it for this ride.
  final bool success;
  /// The server's view after this payment: 'paid', or 'pending' when the ride
  /// is still under way and will settle when the driver ends it.
  final String? paymentStatus;
  final num? amountPaid;
  final num? amountDue;
  /// 'amountShort' (402), 'notAwaitingPayment' (409), 'confirmingLater' (Razorpay
  /// took it, Gora has not confirmed it yet: retried automatically), or
  /// another server code.
  final String? code;
  /// Money the server put back in the rider's Gora wallet (short / not due).
  final num refundedToWallet;
  /// The checkout was closed or failed before any money moved.
  final bool cancelled;
  /// How the checkout ended without a payment ([cancelled] is true then).
  final CheckoutFailure? failure;
  final String? error;
  const RidePaymentResult({
    required this.success,
    this.paymentStatus,
    this.amountPaid,
    this.amountDue,
    this.code,
    this.refundedToWallet = 0,
    this.cancelled = false,
    this.failure,
    this.error,
  });

  bool get paid => success && paymentStatus == 'paid';
}

/// Central helper for all Razorpay payments (wallet top-up, outstation
/// prepayment, paying an online ride) and for prepaying an outstation booking
/// by the chosen method.
///
/// Rides are never charged here at completion: the server debits a wallet ride
/// itself when the driver ends it, and an online ride is paid by the rider with
/// [payRide], against the server's own amountDue.
class PaymentService {
  /// Opens the Razorpay checkout with [options]. Replaceable in tests, where
  /// the native plugin does not exist.
  static Future<CheckoutOutcome> Function(Map<String, dynamic> options) openCheckout = _razorpayCheckout;

  /// Replaces the phone's own platform in tests; null = the real one
  /// ([checkoutRunsInApp]).
  static TargetPlatform? debugPlatform;
  static TargetPlatform get _platform => debugPlatform ?? defaultTargetPlatform;

  /// Tells the rider about a payment that went through late
  /// ([lateCheckoutSuccess]). Replaceable in tests.
  static void Function(String message) tellRider = _snack;

  static void _snack(String message) {
    final ctx = SessionGuard.navigatorKey.currentContext;
    final messenger = ctx == null ? null : ScaffoldMessenger.maybeOf(ctx);
    messenger?.showSnackBar(SnackBar(
      key: const ValueKey('late-payment'),
      content: Text(message),
      duration: const Duration(seconds: 10),
    ));
  }

  /// What each order whose checkout has not given its answer pays for, so a
  /// success that comes after the payment already ended as "unknown" is
  /// verified for the right thing ([lateCheckoutSuccess]).
  static final Map<String, ({String purpose, String? rideId})> _awaiting = {};

  /// Final verify answers for kept proofs, by payment id: accepted (true) or
  /// refused for good (false). Read by [checkWalletTopUp].
  static final Map<String, bool> _proofOutcomes = {};

  static void _noteOutcome(String paymentId, Map<String, dynamic> v) {
    if (paymentId.isEmpty || !verifyIsFinal(v)) return;
    _proofOutcomes[paymentId] = v['success'] == true || v['alreadyCredited'] == true || v['alreadyProcessed'] == true;
    if (_proofOutcomes.length > 20) _proofOutcomes.remove(_proofOutcomes.keys.first);
  }

  /// The wallet top-up being confirmed, if any ([WalletTopUpWait]).
  static WalletTopUpWait? walletTopUpWait;

  /// How long Add Money stays off for a top-up being confirmed. The kept
  /// proof is still sent again after that (next start / resume); the rider is
  /// told to check the wallet before paying again.
  static Duration walletConfirmTimeout = const Duration(minutes: 2);

  /// How often the sheet asks again while it waits ([checkWalletTopUp]).
  static const walletConfirmEvery = Duration(seconds: 10);

  /// Tests: no top-up being confirmed, no checkout answer outstanding and no
  /// verify outcome remembered from another test.
  @visibleForTesting
  static void debugReset() {
    walletTopUpWait = null;
    _awaiting.clear();
    _proofOutcomes.clear();
  }

  /// One step of waiting for [walletTopUpWait]: the kept proof is sent again
  /// (the confirm call), then the wallet is read for the credit of this
  /// payment (WalletTransaction.ref = the Razorpay payment id — what the
  /// Razorpay webhook credits too). Clears the wait once it is settled, or
  /// after [walletConfirmTimeout]. Never throws.
  static Future<WalletTopUpCheck> checkWalletTopUp({DateTime? now}) async {
    final w = walletTopUpWait;
    if (w == null) return WalletTopUpCheck.none;
    WalletTopUpCheck done(WalletTopUpCheck c) {
      if (identical(walletTopUpWait, w)) walletTopUpWait = null;
      return c;
    }

    try {
      await retryPendingProofs();
      final pid = w.paymentId;
      if (pid != null && pid.isNotEmpty) {
        final outcome = _proofOutcomes[pid];
        if (outcome != null) return done(outcome ? WalletTopUpCheck.credited : WalletTopUpCheck.failed);
        final wallet = await ApiService.getWallet();
        final txns = wallet['transactions'];
        if (txns is List && txns.any((t) => t is Map && '${t['ref'] ?? ''}' == pid)) {
          return done(WalletTopUpCheck.credited);
        }
      }
      // Nothing left to confirm: no checkout answer outstanding and no proof
      // kept for it (dropped as too old, or removed by another device's run).
      if (!await _walletStillPending(w)) return done(WalletTopUpCheck.failed);
    } catch (_) {
      // Asked again on the next tick.
    }
    if ((now ?? DateTime.now()).difference(w.since) >= walletConfirmTimeout) return done(WalletTopUpCheck.timedOut);
    return WalletTopUpCheck.waiting;
  }

  static Future<bool> _walletStillPending(WalletTopUpWait w) async {
    if (_awaiting[w.orderId]?.purpose == 'wallet') return true;
    final proofs = await PendingPaymentProofs.load();
    return proofs.any((p) =>
        '${p['purpose'] ?? 'wallet'}' == 'wallet' &&
        ((w.paymentId != null && '${p['paymentId'] ?? ''}' == w.paymentId) || '${p['orderId'] ?? ''}' == w.orderId));
  }

  /// A success the checkout reported after the payment had already ended as
  /// [CheckoutFailure.unknown] (the watchdog gave up while the checkout was
  /// still open). Razorpay has the money: the proof is kept and verified like
  /// any other — and again at the next start / resume until Gora settles it —
  /// and the rider is told. Returns what they were told; never throws.
  @visibleForTesting
  static Future<String> lateCheckoutSuccess(CheckoutOutcome out, Map<String, dynamic> options) async {
    var message = confirmingLater.tr;
    try {
      final orderId = (out.orderId ?? options['order_id'] ?? '').toString();
      final what = _awaiting.remove(orderId);
      final purpose = what?.purpose ?? 'wallet';
      final proof = <String, dynamic>{
        'orderId': orderId,
        'paymentId': out.paymentId ?? '',
        'signature': out.signature ?? '',
        'purpose': purpose,
        'rideId': ?what?.rideId,
      };
      // A top-up being waited for has its payment now.
      final w = walletTopUpWait;
      if (w != null && w.orderId == orderId) w.paymentId = out.paymentId;
      await PendingPaymentProofs.add(proof);
      final v = await _verify(proof);
      _noteOutcome('${proof['paymentId']}', v);
      if (verifyIsFinal(v)) await PendingPaymentProofs.remove('${proof['paymentId']}');
      message = lateSuccessMessage(purpose, what?.rideId, v);
    } catch (_) {}
    try {
      tellRider(message);
    } catch (_) {}
    return message;
  }

  /// Whether a verify answer is final for its proof: the payment was accepted
  /// (success / alreadyCredited / alreadyProcessed), or refused in a way a
  /// retry cannot change (a bad signature, an order that is not this rider's or
  /// this ride's, a payment that could not pay the ride and was credited to the
  /// wallet). Not final: no answer at all, a 5xx / 502, 401 / 403 / 408 / 429,
  /// and "Payment not completed yet" — those are worth asking again.
  static bool verifyIsFinal(Map<String, dynamic> v) {
    if (v['success'] == true || v['alreadyCredited'] == true || v['alreadyProcessed'] == true) return true;
    final status = v['httpStatus'];
    if (status is! int) return false;
    if (status >= 500 || status == 401 || status == 403 || status == 408 || status == 429) return false;
    if ('${v['error'] ?? ''}'.toLowerCase().contains('not completed')) return false;
    return status >= 400;
  }

  /// Sends a proof to verify, never throwing: a dropped connection answers
  /// {error} without an httpStatus, which [verifyIsFinal] keeps for a retry.
  static Future<Map<String, dynamic>> _verify(Map<String, dynamic> proof) async {
    try {
      return await ApiService.verifyRazorpayPayment(
        orderId: '${proof['orderId'] ?? ''}',
        paymentId: '${proof['paymentId'] ?? ''}',
        signature: '${proof['signature'] ?? ''}',
        purpose: '${proof['purpose'] ?? 'wallet'}',
        rideId: (proof['rideId'] ?? '').toString().isEmpty ? null : proof['rideId'].toString(),
      );
    } catch (_) {
      return {'error': 'Could not reach Gora to confirm the payment.', 'unreachable': true};
    }
  }

  static Future<int>? _retrying;

  /// Verifies every saved proof again (app start / resume), dropping each one
  /// the server settles and any older than [PendingPaymentProofs.maxAge].
  /// Returns how many were settled. One run at a time; never throws.
  static Future<int> retryPendingProofs() => _retrying ??= _retryAll().whenComplete(() => _retrying = null);

  static Future<int> _retryAll() async {
    var settled = 0;
    try {
      final list = await PendingPaymentProofs.load();
      final now = DateTime.now().toUtc();
      for (final p in list) {
        final id = '${p['paymentId'] ?? ''}';
        final saved = DateTime.tryParse('${p['savedAt'] ?? ''}');
        if (id.isEmpty || (saved != null && now.difference(saved) > PendingPaymentProofs.maxAge)) {
          await PendingPaymentProofs.remove(id);
          continue;
        }
        final v = await _verify(p);
        _noteOutcome(id, v);
        if (verifyIsFinal(v)) {
          await PendingPaymentProofs.remove(id);
          if (v['success'] == true || v['alreadyCredited'] == true || v['alreadyProcessed'] == true) settled++;
        }
      }
    } catch (_) {}
    return settled;
  }

  static Future<CheckoutOutcome> _razorpayCheckout(Map<String, dynamic> options) {
    final completer = Completer<CheckoutOutcome>();
    final rzp = Razorpay();
    CheckoutWatchdog? watchdog;
    // The checkout's own answer: it has ended. Before the watchdog gave up it
    // is the payment's outcome; after, a success is still the rider's money
    // and is never dropped (lateCheckoutSuccess).
    void finish(CheckoutOutcome o) {
      watchdog?.stop();
      rzp.clear();
      if (!completer.isCompleted) {
        completer.complete(o);
      } else if (o.success) {
        unawaited(lateCheckoutSuccess(o, options));
      }
    }

    rzp.on(Razorpay.EVENT_PAYMENT_SUCCESS, (PaymentSuccessResponse r) {
      finish(CheckoutOutcome.paid(
          paymentId: r.paymentId, orderId: r.orderId ?? options['order_id']?.toString(), signature: r.signature));
    });
    // Cancelled, the connection, or refused — said as such (checkoutFailureOf).
    rzp.on(Razorpay.EVENT_PAYMENT_ERROR, (PaymentFailureResponse r) => finish(checkoutFailureOf(r.code, r.message)));
    rzp.on(Razorpay.EVENT_EXTERNAL_WALLET, (ExternalWalletResponse r) {});
    // iOS: the checkout is inside Gora, its answer always comes with it — no
    // watchdog (checkoutRunsInApp).
    if (!checkoutRunsInApp(_platform)) {
      watchdog = CheckoutWatchdog(
        // Registering a listener makes the plugin hand over an answer it kept.
        resync: () => rzp.on(Razorpay.EVENT_EXTERNAL_WALLET, (ExternalWalletResponse r) {}),
        // Ends the wait, not the checkout: the listeners stay, so an answer
        // that still comes is handled (finish).
        giveUp: () {
          watchdog?.stop();
          if (!completer.isCompleted) {
            completer.complete(const CheckoutOutcome.failed(null, failure: CheckoutFailure.unknown));
          }
        },
      )..start();
    }
    // open() is async but returns void: a failure inside it (the plugin's
    // channel) escaped the try and the payment never ended. Caught here too.
    runZonedGuarded(() {
      try {
        rzp.open(options);
      } catch (e) {
        finish(CheckoutOutcome.failed('Could not open payment: {error}'.trf({'error': '$e'})));
      }
    }, (e, _) => finish(CheckoutOutcome.failed('Could not open payment: {error}'.trf({'error': '$e'}))));
    return completer.future;
  }

  /// Razorpay checkout methods the rider can ask to see first.
  static const checkoutMethods = {'upi', 'card', 'netbanking', 'wallet'};

  /// The Razorpay checkout options for [order] (from POST /payment/razorpay/order).
  ///
  /// [method] ('upi' | 'card' | 'netbanking' | 'wallet') is the rider's
  /// preferred way to pay: it is put first as its own block
  /// (`config.display`, the other methods stay available below it), and
  /// pre-selected with `prefill.method`, which Razorpay honours only when the
  /// contact and email are prefilled too. Only how the sheet opens changes:
  /// the amount and order are the server's, and the server verifies the
  /// payment as before.
  static Map<String, dynamic> checkoutOptions(
    Map<String, dynamic> order, {
    String? contact,
    String? email,
    String description = 'Gora Cabs',
    String? method,
  }) {
    final m = method != null && checkoutMethods.contains(method) ? method : null;
    final hasContact = contact != null && contact.isNotEmpty;
    final hasEmail = email != null && email.isNotEmpty;
    return {
      'key': order['keyId'],
      'amount': order['amount'], // paise (from server)
      'order_id': order['orderId'],
      'currency': order['currency'] ?? 'INR',
      'name': 'Gora Cabs',
      'description': description,
      if (hasContact)
        'prefill': {
          'contact': contact,
          if (hasEmail) 'email': email,
          if (m != null && hasEmail) 'method': m,
        },
      if (m != null)
        'config': {
          'display': {
            'blocks': {
              'gora_preferred': {
                'name': switch (m) {
                  'upi' => 'Pay using UPI',
                  'card' => 'Pay using a card',
                  'netbanking' => 'Pay using net banking',
                  _ => 'Pay using a wallet',
                },
                'instruments': [
                  {'method': m},
                ],
              },
            },
            'sequence': ['block.gora_preferred'],
            'preferences': {'show_default_blocks': true},
          },
        },
      'theme': {'color': '#0A3CC8'},
    };
  }

  /// Creates an order, runs the checkout, and verifies it with the server.
  /// Returns the order error, the checkout outcome, and the verify answer.
  static Future<({String? orderError, CheckoutOutcome? checkout, Map<String, dynamic>? verify, String? orderId})> _pay({
    required num amount,
    required String purpose,
    String? rideId,
    String? contact,
    String? email,
    String description = 'Gora Cabs',
    String? method,
  }) async {
    Map<String, dynamic> order;
    try {
      order = await ApiService.createRazorpayOrder(amount: amount, purpose: purpose, rideId: rideId);
    } catch (_) {
      // No answer (a weak network): no order, so no money moved. Said, never
      // thrown — a throw here ended the outstation payment with no word.
      return (orderError: kPaymentStartUnreachable.tr, checkout: null, verify: null, orderId: null);
    }
    if (order['orderId'] == null) {
      return (orderError: order['error']?.toString() ?? 'Could not start payment'.tr, checkout: null, verify: null, orderId: null);
    }
    final orderId = order['orderId'].toString();
    // Until the checkout answers: what this order pays for, should its success
    // come only after the payment ended as "unknown" (lateCheckoutSuccess).
    _awaiting[orderId] = (purpose: purpose, rideId: rideId);
    final out = await openCheckout(checkoutOptions(order,
        contact: contact, email: email, description: description, method: method));
    if (out.failure != CheckoutFailure.unknown) _awaiting.remove(orderId);
    if (!out.success) return (orderError: null, checkout: out, verify: null, orderId: orderId);
    // Razorpay has the money now. Kept before verify is even sent, so a
    // verify lost on the way is sent again at the next start / resume.
    final proof = <String, dynamic>{
      'orderId': out.orderId ?? order['orderId'].toString(),
      'paymentId': out.paymentId ?? '',
      'signature': out.signature ?? '',
      'purpose': purpose,
      'rideId': ?rideId,
    };
    await PendingPaymentProofs.add(proof);
    final verify = await _verify(proof);
    if (verifyIsFinal(verify)) await PendingPaymentProofs.remove('${proof['paymentId']}');
    return (orderError: null, checkout: out, verify: verify, orderId: orderId);
  }

  /// What the rider reads when the payment could not even start: Gora did not
  /// answer the order request. No money moved.
  static const kPaymentStartUnreachable =
      'Could not reach Gora to start the payment. No money was taken. Check your connection and try again.';

  /// What the rider reads when Razorpay took the payment but Gora could not
  /// confirm it yet: the app confirms it by itself later.
  static const confirmingLater = 'Payment received. We could not confirm it with Gora yet — '
      'it will be confirmed automatically; please do not pay again.';

  /// Top up the wallet via Razorpay. Server credits the balance on success.
  /// [method]: the way the rider chose to pay ([checkoutOptions]).
  static Future<PaymentResult> topUpWallet({required num amount, String? contact, String? email, String? method}) async {
    final r = await _pay(amount: amount, purpose: 'wallet', contact: contact, email: email, description: 'Wallet top-up',
        method: method);
    if (r.orderError != null) return PaymentResult(false, error: r.orderError);
    final out = r.checkout!;
    if (!out.success) {
      // Closed without its answer: Razorpay may have the money, and an answer
      // that still comes is verified (lateCheckoutSuccess). Add waits.
      final unknown = out.failure == CheckoutFailure.unknown && (r.orderId ?? '').isNotEmpty;
      if (unknown) walletTopUpWait = WalletTopUpWait(orderId: r.orderId!, amount: amount, since: DateTime.now());
      return PaymentResult(false, error: out.message, failure: out.failure, confirming: unknown, orderId: r.orderId);
    }
    final v = r.verify!;
    if (v['success'] == true) {
      return PaymentResult(true, balance: v['balance'] as num?, paymentId: out.paymentId, orderId: out.orderId, signature: out.signature);
    }
    if (verifyIsFinal(v)) return PaymentResult(false, error: v['error']?.toString() ?? 'Verification failed'.tr);
    // Razorpay took it; Gora has not confirmed it yet. The proof is kept and
    // sent again — and Add waits for it (checkWalletTopUp).
    walletTopUpWait = WalletTopUpWait(
        orderId: out.orderId ?? r.orderId ?? '', paymentId: out.paymentId, amount: amount, since: DateTime.now());
    return PaymentResult(false, error: confirmingLater.tr, confirming: true, paymentId: out.paymentId, orderId: out.orderId ?? r.orderId);
  }

  /// Pays an online ride. The order names the ride and the server charges its
  /// own `amountDue` for it ([amountDue] is only what the rider was shown).
  /// The ride is never completed from here: the driver ends it.
  static Future<RidePaymentResult> payRide({
    required String rideId,
    required num amountDue,
    String? contact,
    String? email,
  }) async {
    try {
      final r = await _pay(amount: amountDue, purpose: 'ride', rideId: rideId,
          contact: contact, email: email, description: 'Ride payment');
      if (r.orderError != null) return RidePaymentResult(success: false, error: r.orderError);
      final out = r.checkout!;
      if (!out.success) {
        return RidePaymentResult(success: false, cancelled: true, failure: out.failure, error: out.message);
      }
      final v = r.verify!;
      num n(dynamic x) => x is num ? x : 0;
      return RidePaymentResult(
        success: v['success'] == true,
        paymentStatus: v['paymentStatus']?.toString(),
        amountPaid: v['amountPaid'] as num?,
        amountDue: v['amountDue'] as num?,
        code: v['code']?.toString() ??
            (v['alreadyProcessed'] == true ? 'alreadyProcessed' : (verifyIsFinal(v) ? null : 'confirmingLater')),
        refundedToWallet: n(v['refundedToWallet']),
        error: v['success'] == true
            ? null
            : (verifyIsFinal(v) ? (v['error']?.toString() ?? 'Payment could not be confirmed'.tr) : confirmingLater.tr),
      );
    } catch (_) {
      return RidePaymentResult(success: false, error: 'Could not reach Gora. Check your connection.'.tr);
    }
  }

  /// Pays what is still due on a COMPLETED wallet ride from the wallet
  /// (/wallet/pay with the ride id; the server charges its own amountDue).
  /// Returns null on success, else what to tell the rider. 409 notPayableYet:
  /// the trip has not ended, so nothing is final to pay yet.
  static Future<String?> payRideFromWallet(String rideId) async {
    Map<String, dynamic> r;
    try {
      r = await ApiService.walletPayRide(rideId);
    } catch (_) {
      return 'Could not reach Gora. Check your connection.'.tr;
    }
    if (r['success'] == true) return null;
    if (r['code'] == 'notPayableYet') return 'Pay after the trip ends.'.tr;
    if (r['httpStatus'] == 402) {
      final rupee = String.fromCharCode(0x20B9);
      return r['balance'] is num
          ? 'Not enough money in your Gora wallet (balance {amount}). Add money and try again.'.trf(
              {'amount': '$rupee${(r['balance'] as num).round()}'})
          : 'Not enough money in your Gora wallet. Add money and try again.'.tr;
    }
    return r['error']?.toString() ?? 'Wallet payment failed'.tr;
  }

  /// Prepays an outstation trip, before it is booked, by [method]:
  ///   cash   → nothing to charge now (pay the driver), returns success.
  ///   wallet → debit the wallet (no ride id: /rides/book links the debit).
  ///   online → Razorpay, purpose 'outstation_prepay'; [PaymentResult.bookingProof]
  ///            goes with the booking as `prepaid`.
  /// Shows a snackbar on failure.
  /// After a wallet prepayment that got no answer: did the debit happen?
  /// True when the wallet shows a debit of [amount] for a trip that no ride
  /// has claimed yet (source 'ride', no ref), made since [since] (less two
  /// minutes of clock slack); false when the wallet shows none; null when the
  /// wallet could not be read either.
  static Future<bool?> walletPrepayLanded(num amount, {required DateTime since}) async {
    try {
      final w = await ApiService.getWallet();
      final list = w['transactions'];
      if (w['error'] != null || list is! List) return null;
      final from = since.subtract(const Duration(minutes: 2));
      for (final t in list) {
        if (t is! Map) continue;
        if (t['type'] != 'debit' || t['source'] != 'ride') continue;
        if ((t['ref'] ?? '').toString().isNotEmpty) continue;
        final a = t['amount'];
        if (a is! num || (a - amount).abs() > 0.01) continue;
        final at = DateTime.tryParse('${t['createdAt'] ?? ''}');
        if (at != null && !at.isBefore(from)) return true;
      }
      return false;
    } catch (_) {
      return null;
    }
  }

  static Future<PaymentResult> prepayOutstation(
    BuildContext context, {
    required String method,
    required num amount,
    String? contact,
    String? email,
  }) async {
    if (method == 'cash' || amount <= 0) return const PaymentResult(true);
    final messenger = ScaffoldMessenger.maybeOf(context);

    if (method == 'wallet') {
      final startedAt = ApiService.serverNow();
      Map<String, dynamic> r;
      try {
        r = await ApiService.walletPrepay(amount: amount, note: 'Outstation trip');
      } catch (_) {
        // No answer. The debit may have gone through all the same, and paying
        // again would take the money twice: the wallet is read first. A debit
        // found there is this payment — the booking links it to the trip.
        final landed = await walletPrepayLanded(amount, since: startedAt);
        if (landed == true) return const PaymentResult(true);
        final err = landed == false
            ? 'Could not reach Gora. No money was taken from your wallet. Please try again.'.tr
            : 'Could not confirm the wallet payment. Check your wallet before you try again: money not used for a trip comes back to it by itself after about 15 minutes.'.tr;
        messenger?.showSnackBar(SnackBar(content: Text(err)));
        return PaymentResult(false, error: err);
      }
      if (r['success'] == true) return PaymentResult(true, balance: r['balance'] as num?);
      final err = r['error']?.toString().tr ?? 'Wallet payment failed'.tr;
      messenger?.showSnackBar(SnackBar(content: Text(err)));
      return PaymentResult(false, error: err);
    }

    final r = await _pay(amount: amount, purpose: 'outstation_prepay', contact: contact, email: email,
        description: 'Outstation trip');
    String? err = r.orderError;
    PaymentResult? ok;
    if (err == null) {
      final out = r.checkout!;
      if (!out.success) {
        err = out.message;
      } else if (r.verify!['success'] == true || !verifyIsFinal(r.verify!)) {
        // Verified — or Razorpay has the money and only the verify call got no
        // answer. For a prepayment verify is a signature check and nothing
        // more: the booking checks the proof itself, with Razorpay, before it
        // ties the payment to the trip. So the booking goes on with the proof,
        // rather than telling the rider "not confirmed yet" and leaving them
        // to Confirm (and pay) again. The proof stays saved for a later verify.
        ok = PaymentResult(true, paymentId: out.paymentId, orderId: out.orderId, signature: out.signature);
      } else {
        err = verifyIsFinal(r.verify!) ? (r.verify!['error']?.toString() ?? 'Verification failed'.tr) : confirmingLater.tr;
      }
    }
    if (ok != null) return ok;
    messenger?.showSnackBar(SnackBar(content: Text(err ?? 'Payment failed'.tr)));
    return PaymentResult(false, error: err);
  }
}
