import '../providers/user_provider.dart';
import '../utils/pending_coupon.dart';
import '../utils/recent_places.dart';
import 'api_service.dart';
import 'live_location_share.dart';
import 'payment_service.dart';
import 'push_service.dart';
import 'session_refresh.dart';
import 'update_gate.dart';

/// What signing out forgets on this phone — one list for both ways out:
/// the rider's own Log out (home) and a sign-out the server forced (401,
/// SESSION_REVOKED, ACCOUNT_BLOCKED / DELETED → [SessionGuard]).
///
/// A forced sign-out used to clear only the token, leaving the coupon picked on
/// Offers, the cached app / payment configs, the session-refresh hint and the
/// signed-in profile (UserProvider) behind for whoever signed in next.
class SignOutCleanup {
  SignOutCleanup._();

  /// Clears the rider's session state. [users]: the app's UserProvider (null
  /// where there is none, as in some tests). [clearPaymentProofs]: forget the
  /// Razorpay proofs still waiting for Gora. The manual logout sends them first
  /// and then forgets them; a forced sign-out keeps them, because the token is
  /// already refused and they can still be confirmed when the rider signs in
  /// again (the Razorpay webhook settles any the app never does).
  static Future<void> run({UserProvider? users, bool clearPaymentProofs = true}) async {
    // A live location share in the ride chat stops here (the server ends it
    // with the ride; a refused token could not tell it anyway).
    LiveLocationShare.stopLocally();
    // This phone stops getting the old account's ride updates and chat.
    await PushService.unregister();
    await ApiService.clearToken();
    if (clearPaymentProofs) await PendingPaymentProofs.clear();
    // A top-up being confirmed belongs to the account signing out.
    PaymentService.walletTopUpWait = null;
    await PendingCoupon.clear();
    await HiddenRecents.save(const []);
    ApiService.resetConfigCaches();
    SessionRefresher.reset();
    UpdateGate.setRideLive('home', false);
    users?.clear();
  }
}
