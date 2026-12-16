import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../providers/user_provider.dart';
import '../screens/home_screen.dart';
import '../screens/signup_screen.dart';
import '../utils/rider_local_data.dart';
import 'api_service.dart';
import 'push_service.dart';

/// The end of every sign-in — the phone OTP and "Continue with Google" — given
/// the server's answer with a token: keep the session, register this phone for
/// push, and open Home, or the sign-up form for an account with no name yet.
/// [googleName] prefills that form after a Google sign-in.
Future<void> completeRiderSignIn(
  BuildContext context,
  Map<String, dynamic> res, {
  required String phone,
  String? googleName,
}) async {
  await ApiService.saveToken(res['token']);
  // Another account's emergency contacts, places and lists stay out of this
  // one (see RiderLocalData).
  await RiderLocalData.signedIn(RiderLocalData.idOf(res['user']));
  // A rider who left the sign-up form last time has an account with no name:
  // show the form again instead of the home screen.
  final user = res['user'];
  final isNewUser = res['isNewUser'] == true || (user is Map && UserProvider.nameMissing(user));
  if (!context.mounted) return;
  if (!isNewUser && user is Map<String, dynamic>) {
    context.read<UserProvider>().setUser(user);
  }
  // Ride updates for this account reach the phone even when the app is closed.
  PushService.register(ask: true);

  final google = res['google'];
  if (google == 'linked' || google == 'taken') {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(google == 'linked'
          ? 'Google account linked. Next time just tap Continue with Google.'.tr
          : 'That Google account is already linked to another mobile number.'.tr),
    ));
  }
  final email = user is Map ? (user['email'] ?? '').toString() : '';
  Navigator.pushAndRemoveUntil(
    context,
    MaterialPageRoute(
      builder: (_) => isNewUser
          ? SignupScreen(phone: phone, initialName: googleName, initialEmail: email.isEmpty ? null : email)
          : const HomeScreen(),
    ),
    (route) => false,
  );
}
