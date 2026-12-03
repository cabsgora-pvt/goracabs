import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../services/driver_api_service.dart';

/// One place that hears about every wallet balance the server has just
/// confirmed, so every screen showing the balance moves at once.
///
/// Before this, a top-up only reloaded the wallet page's own bloc: the home
/// island, the low-balance banner and the Account page kept the old figure
/// (they read [DriverProvider]) until the next full profile load. And when
/// Razorpay said "paid" but the server's check did not confirm it at once
/// (its verify call timed out, or the capture lagged and the webhook added
/// the money seconds later), the sheet just showed an error: nothing read the
/// wallet again, so the money "never came" until the driver pulled to refresh.
///
/// Who publishes: the add-balance sheet (server-confirmed top-up), the wallet
/// page after each load, a withdrawal request, a pass paid from the wallet.
/// Who listens: [DriverProvider] (home island, banners, Account page) and
/// every open wallet page ([WalletBloc]).
class WalletSync {
  WalletSync._();

  static StreamController<double> _changes = StreamController<double>.broadcast();
  static double? _last;

  /// Balances the server has just confirmed.
  static Stream<double> get changes => _changes.stream;

  /// The last balance published (null before any).
  static double? get lastConfirmed => _last;

  /// A balance read elsewhere (home's own refresh): remembered as the figure a
  /// pending top-up must beat, without telling anyone.
  static void known(num balance) => _last = balance.toDouble();

  /// The server confirmed [balance]: tell every listener.
  static void confirmed(num balance) {
    final b = balance.toDouble();
    _last = b;
    if (!_changes.isClosed) _changes.add(b);
  }

  static Timer? _watch;

  /// Whether a paid-but-unconfirmed top-up is still being looked for.
  static bool get watching => _watch != null;

  /// How often, and how many times, [watchForCredit] reads the wallet.
  static Duration watchEvery = const Duration(seconds: 4);
  static int watchTries = 15;

  /// Paid at Razorpay, but the server has not confirmed the credit yet. Reads
  /// the wallet every [watchEvery] (up to [watchTries] times, about a minute)
  /// until the balance is above [before], then publishes it. With no
  /// [before] every read is published. [onCredited] gets the new balance.
  static void watchForCredit({double? before, void Function(double balance)? onCredited}) {
    _watch?.cancel();
    var left = watchTries;
    final base = before ?? _last;
    _watch = Timer.periodic(watchEvery, (t) async {
      left--;
      if (left <= 0) {
        t.cancel();
        if (identical(_watch, t)) _watch = null;
      }
      try {
        final w = await DriverApiService.getWallet();
        final bal = w['balance'];
        if (w['error'] != null || bal is! num) return;
        final b = bal.toDouble();
        if (base == null || b > base + 0.001) {
          confirmed(b);
          if (base != null) {
            t.cancel();
            if (identical(_watch, t)) _watch = null;
            onCredited?.call(b);
          }
        }
      } catch (_) {/* try again on the next tick */}
    });
  }

  /// Stops looking for a credit (sign-out).
  static void stopWatching() {
    _watch?.cancel();
    _watch = null;
  }

  @visibleForTesting
  static void resetForTest() {
    stopWatching();
    _last = null;
    watchEvery = const Duration(seconds: 4);
    watchTries = 15;
    if (!_changes.hasListener) return;
    // Listeners from an earlier test (a provider never disposed) are dropped.
    _changes.close();
    _changes = StreamController<double>.broadcast();
  }
}
