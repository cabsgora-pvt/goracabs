import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../models/models.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/session.dart';
import '../../../l10n/l10n.dart';

// Events
//
// Login/OTP themselves are NOT handled here — login_page.dart and
// driver_otp_page.dart call DriverApiService and DriverProvider directly.
// This bloc only covers the app-restart session check and logout.
abstract class AuthEvent extends Equatable {
  @override List<Object?> get props => [];
}
class CheckAuthEvent extends AuthEvent {}
class LogoutEvent extends AuthEvent {}

// States
abstract class AuthState extends Equatable {
  @override List<Object?> get props => [];
}
class AuthInitial extends AuthState {}
class AuthenticatedState extends AuthState {
  final DriverModel driver;
  AuthenticatedState(this.driver);
  @override List<Object?> get props => [driver];
}
class UnauthenticatedState extends AuthState {}
/// Signed in, but the server could not be reached to load the session. Not a
/// reason to log out: the splash offers a retry instead of sending the driver
/// to onboarding and a fresh (paid) OTP.
class AuthOfflineState extends AuthState {
  // A retry that fails again must still reach the splash.
  final int _nonce = DateTime.now().microsecondsSinceEpoch;
  AuthOfflineState();
  @override List<Object?> get props => [_nonce];
}
class RegistrationSubmittedState extends AuthState {}
/// Registration started but not submitted yet.
class RegistrationResumeState extends AuthState {
  final ResumeStep step;
  final Map<String, dynamic> driver;
  RegistrationResumeState(this.step, this.driver);
  @override List<Object?> get props => [step];
}

/// Where an unfinished registration picks up again. [submit] is a driver whose
/// documents an older app build saved (server step 'bank'): bank details are
/// no longer asked for, so the app only submits the application
/// (POST /register/submit) — it never opens a bank form.
enum ResumeStep { personal, face, vehicle, documents, submit }

/// The registration page to resume at for [driver], from the server's own
/// registrationStep — the only steps it writes are 'otp' (account created),
/// 'vehicle' (personal details saved), 'documents' (vehicle saved), 'bank'
/// (documents saved) and 'submitted'. The selfie writes no step of its own,
/// only faceSignatureSavedAt, so 'vehicle' without it means the selfie is
/// still to do. 'bank' resumes at [ResumeStep.submit]. Null for 'submitted'
/// and any value not listed here.
ResumeStep? resumeStepFor(Map<String, dynamic>? driver) {
  if (driver == null) return null;
  final step = (driver['registrationStep'] ?? '').toString();
  final faceDone = driver['faceSignatureSavedAt'] != null;
  switch (step) {
    case '':
    case 'otp':
    case 'personal':
      return ResumeStep.personal;
    case 'face':
      return ResumeStep.face;
    case 'vehicle':
      return faceDone ? ResumeStep.vehicle : ResumeStep.face;
    case 'documents':
      return ResumeStep.documents;
    case 'bank':
      return ResumeStep.submit;
    default:
      return null;
  }
}

/// an3-1223 item 6: where a REJECTED captain who has started resubmitting
/// picks up again — null while they have not (the Rejection page then).
///
/// A rejection leaves registrationStep at 'submitted' (goraadmin
/// drivers/[id]/reject sets only status). "Fix and resubmit" starts at
/// personal details, whose save moves the step to 'vehicle'; the vehicle
/// moves it to 'documents', the documents to 'bank' — while status stays
/// 'rejected' until the application is submitted again (status 'pending').
/// So a rejected captain at 'vehicle' / 'documents' / 'bank' is part-way
/// through resubmitting and resumes at that step, instead of landing on the
/// Rejection page (and starting over) each time the app opens.
ResumeStep? rejectedResumeStepFor(Map<String, dynamic>? driver) {
  if (driver == null || (driver['status'] ?? '').toString() != 'rejected') return null;
  const resubmitting = {'face', 'vehicle', 'documents', 'bank'};
  if (!resubmitting.contains((driver['registrationStep'] ?? '').toString())) return null;
  return resumeStepFor(driver);
}

class RejectionState extends AuthState {
  final String reason;
  final Map<String, dynamic>? driver;
  RejectionState(this.reason, {this.driver});
  @override List<Object?> get props => [reason];
}

// BLoC
class AuthBloc extends Bloc<AuthEvent, AuthState> {
  AuthBloc() : super(AuthInitial()) {
    on<CheckAuthEvent>(_onCheck);
    on<LogoutEvent>(_onLogout);
  }

  Future<void> _onCheck(CheckAuthEvent e, Emitter emit) async {
    // Try real API token first
    final token = await DriverApiService.getToken();
    if (token != null) {
      try {
        final res = await DriverApiService.getProfile();
        final driverData = res['driver'] as Map<String, dynamic>?;
        // Only the server saying the session is gone ends it. Anything else —
        // a 5xx, a proxy's HTML page, a captive portal — is a network problem.
        final error = res['error']?.toString();
        // A 401 (SESSION_REVOKED — signed in on another phone — among them)
        // or a blocked / deleted account is not "offline": the session is
        // over, and the API's session hook takes the driver to login.
        final status = res['_status'];
        final ended = status is int && sessionEndReason(status, res) != null;
        if (driverData == null && error != null && !ended &&
            error != 'Unauthorized' && error != 'Driver not found') {
          emit(AuthOfflineState());
          return;
        }
        if (driverData != null) {
          final status = driverData['status'] as String?;
          final regStep = driverData['registrationStep'] as String?;
          final resubmit = rejectedResumeStepFor(driverData);
          if (status == 'approved') {
            emit(AuthenticatedState(DriverModel.fromApi(driverData)));
            return;
          } else if (resubmit != null) {
            // Rejected, and part-way through resubmitting: that step.
            emit(RegistrationResumeState(resubmit, driverData));
            return;
          } else if (status == 'rejected') {
            emit(RejectionState(
              driverData['rejectionReason'] as String? ?? 'Application rejected.'.tr,
              driver: driverData,
            ));
            return;
          } else if (regStep == 'submitted') {
            emit(RegistrationSubmittedState());
            return;
          }
          // Closed part-way through (after the selfie, after the vehicle,
          // documents saved by an older build but not submitted…):
          // resume at that step instead of sending a signed-in driver back to
          // onboarding and login.
          final resume = resumeStepFor(driverData);
          if (resume != null) {
            emit(RegistrationResumeState(resume, driverData));
            return;
          }
        }
      } catch (_) {
        // Token exists but the network failed or timed out: offer a retry.
        emit(AuthOfflineState());
        return;
      }
    }

    emit(UnauthenticatedState());
  }

  Future<void> _onLogout(LogoutEvent e, Emitter emit) async {
    // Same clean-up as the account screen's Logout: offline on the server
    // (while the token still works), service stopped, session data cleared.
    try { await DriverApiService.setOnline(false).timeout(const Duration(seconds: 6)); } catch (_) {}
    await Session.clearSession();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('logged_in', false);
    await DriverApiService.clearToken();
    emit(UnauthenticatedState());
  }
}
