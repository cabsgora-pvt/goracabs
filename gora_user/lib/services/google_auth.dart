import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';

/// "Continue with Google" on the login screen: gets a Google ID token for the
/// server (POST /auth/user/google), which checks it and either signs the rider
/// in or asks for the phone OTP to link the Google account.
///
/// Android only: on iOS a Google button would require Sign in with Apple
/// beside it (App Store rule 4.8), so it stays hidden there until that exists.
class GoogleAuth {
  GoogleAuth._();

  /// The Web OAuth client of the Firebase project: the `aud` the server
  /// accepts (goraadmin lib/google-signin.ts GOOGLE_WEB_CLIENT_ID).
  static const serverClientId = '5281785999-ruop6m0aiq1olp99r043mfokqdobgf1v.apps.googleusercontent.com';

  /// Whether the button shows. Off under flutter_test.
  static bool available = !kIsWeb && Platform.isAndroid;

  static Future<void>? _init;

  /// Tests: stands in for the Google account picker.
  @visibleForTesting
  static Future<String?> Function()? debugIdToken;

  /// The ID token of the account the rider picks; null when they close the
  /// picker. Throws [GoogleAuthError] with a message to show otherwise.
  static Future<String?> idToken() async {
    final fake = debugIdToken;
    if (fake != null) return fake();
    final g = GoogleSignIn.instance;
    try {
      try {
        await (_init ??= g.initialize(serverClientId: serverClientId));
      } catch (_) {
        _init = null; // try again next tap
        rethrow;
      }
      // A fresh pick each time, so a rider can switch Google accounts.
      await g.signOut().catchError((_) {});
      final account = await g.authenticate();
      final token = account.authentication.idToken;
      if (token == null || token.isEmpty) throw const GoogleAuthError('Google did not return a sign-in token. Please try again.');
      return token;
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled || e.code == GoogleSignInExceptionCode.interrupted) return null;
      debugPrint('[google] ${e.code}: ${e.description}');
      throw const GoogleAuthError('Google sign-in is not available right now. Please use your phone number.');
    } on GoogleAuthError {
      rethrow;
    } catch (e) {
      debugPrint('[google] $e');
      throw const GoogleAuthError('Google sign-in is not available right now. Please use your phone number.');
    }
  }
}

class GoogleAuthError implements Exception {
  final String message;
  const GoogleAuthError(this.message);
  @override
  String toString() => message;
}
