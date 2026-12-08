import 'dart:async';
import 'package:razorpay_flutter/razorpay_flutter.dart';
import 'driver_api_service.dart';
import '../l10n/l10n.dart';

/// Razorpay checkout for driver subscription purchases and wallet top-ups.
class DriverPaymentService {
  /// Adds [amount] rupees to the driver's wallet through Razorpay checkout.
  /// Returns `{success:true, walletBalance, amount}` or `{error: ...}`.
  ///
  /// Paid at Razorpay but not confirmed by the server (its check timed out or
  /// refused for now — the Razorpay webhook still credits it moments later):
  /// `{error, paidPending: true}`. The sheet then closes (no second payment)
  /// and the wallet is read again until the money shows.
  static Future<Map<String, dynamic>> rechargeWallet({required int amount, String? contact}) async {
    final order = await DriverApiService.createRechargeOrder(amount);
    if (order['orderId'] == null) {
      return {'error': order['error']?.toString() ?? 'Could not start payment'.tr};
    }
    final key = (order['keyId'] ?? '').toString();
    if (key.isEmpty) {
      return {'error': 'Payment not configured. Please contact support to add balance.'.tr};
    }

    final completer = Completer<Map<String, dynamic>>();
    final rzp = Razorpay();
    rzp.on(Razorpay.EVENT_PAYMENT_SUCCESS, (PaymentSuccessResponse r) async {
      Map<String, dynamic> res;
      try {
        res = await DriverApiService.verifyRecharge(
          orderId: r.orderId ?? order['orderId'].toString(),
          paymentId: r.paymentId ?? '',
          signature: r.signature ?? '',
        );
      } catch (_) {
        res = {'error': 'Payment received but not confirmed yet. It will show in your wallet shortly.'.tr};
      }
      if (res['success'] != true) res = {...res, 'paidPending': true};
      rzp.clear();
      if (!completer.isCompleted) completer.complete(res);
    });
    rzp.on(Razorpay.EVENT_PAYMENT_ERROR, (PaymentFailureResponse r) {
      rzp.clear();
      if (!completer.isCompleted) completer.complete({'error': r.message ?? 'Payment cancelled'.tr});
    });
    rzp.on(Razorpay.EVENT_EXTERNAL_WALLET, (ExternalWalletResponse r) {});

    try {
      rzp.open({
        'key': key,
        'amount': order['amount'],
        'order_id': order['orderId'],
        'currency': order['currency'] ?? 'INR',
        'name': 'Gora Cabs',
        'description': 'Wallet recharge',
        if (contact != null && contact.isNotEmpty) 'prefill': {'contact': contact},
        'theme': {'color': '#0A3CC8'},
      });
    } catch (_) {
      rzp.clear();
      if (!completer.isCompleted) completer.complete({'error': 'Could not open payment. Please try again.'.tr});
    }
    return completer.future;
  }

  /// Runs Razorpay checkout for a plan, then activates it on the server.
  /// Returns the buy() response map (`{success:true,...}`) or `{error: ...}`.
  static Future<Map<String, dynamic>> paySubscription({
    required String planId,
    String? contact,
    num? expectedTotal,
  }) async {
    final order = await DriverApiService.createSubscriptionOrder(planId, expectedTotal: expectedTotal);
    if (order['orderId'] == null) {
      // Surfaces "Unauthorized" (session expired) or "Razorpay is not enabled" etc.
      // The code too: 409 PASS_OFF (Captain Pass switched off by Gora).
      return {
        'error': order['error']?.toString() ?? 'Could not start payment'.tr,
        if (order['code'] != null) 'code': order['code'],
        if (order['_status'] != null) '_status': order['_status'],
      };
    }

    // An empty key_id is the #1 cause of Razorpay "Authentication failed".
    final key = (order['keyId'] ?? '').toString();
    if (key.isEmpty) {
      return {'error': 'Payment is not set up yet. Please contact support.'.tr};
    }

    final completer = Completer<Map<String, dynamic>>();
    final rzp = Razorpay();

    rzp.on(Razorpay.EVENT_PAYMENT_SUCCESS, (PaymentSuccessResponse r) async {
      Map<String, dynamic> res;
      try {
        // The order came from /subscription/order, which stamps it for this
        // driver and plan — the only kind of order /subscription/buy accepts
        // (a generic /payment/razorpay/order is refused).
        res = await DriverApiService.buySubscription(
          planId,
          orderId: r.orderId ?? order['orderId'].toString(),
          paymentId: r.paymentId ?? '',
          signature: r.signature ?? '',
        );
      } catch (_) {
        res = {'error': 'Payment received but not confirmed yet. Pull down to refresh in a moment.'.tr};
      }
      // Already activated by this same payment: a success.
      if (res['alreadyApplied'] == true) res = {...res, 'success': true};
      rzp.clear();
      if (!completer.isCompleted) completer.complete(res);
    });
    rzp.on(Razorpay.EVENT_PAYMENT_ERROR, (PaymentFailureResponse r) {
      rzp.clear();
      if (!completer.isCompleted) completer.complete({'error': r.message ?? 'Payment cancelled'.tr});
    });
    rzp.on(Razorpay.EVENT_EXTERNAL_WALLET, (ExternalWalletResponse r) {});

    try {
      rzp.open({
        'key': key,
        'amount': order['amount'],
        'order_id': order['orderId'],
        'currency': order['currency'] ?? 'INR',
        'name': 'Gora Cabs',
        'description': 'Captain Pass',
        if (contact != null && contact.isNotEmpty) 'prefill': {'contact': contact},
        'theme': {'color': '#0A3CC8'},
      });
    } catch (_) {
      rzp.clear();
      if (!completer.isCompleted) completer.complete({'error': 'Could not open payment. Please try again.'.tr});
    }

    return completer.future;
  }
}
