import 'package:flutter/foundation.dart';

/// an3-1223 item 1: rides being settled right now — /complete, then the cash
/// to collect or the rider's online payment to wait for (settleForInvoice,
/// features/ride/logic/job_settlement.dart).
///
/// A required update waits for these as it waits for an open ride screen:
/// the settlement can outlive the ride screen (bug 6 of the 2026-12-22
/// review: the cash screen still opens after the ride screen closed), and a
/// wall over the cash screen would leave the rider's money uncollected.
class Settling {
  Settling._();

  /// How many settlements are on their way.
  static final count = ValueNotifier<int>(0);

  static bool get active => count.value > 0;

  /// Runs [work] counted as a settlement, whatever it ends with.
  static Future<T> during<T>(Future<T> Function() work) async {
    count.value++;
    try {
      return await work();
    } finally {
      count.value = count.value > 0 ? count.value - 1 : 0;
    }
  }

  @visibleForTesting
  static void resetForTest() => count.value = 0;
}
