import 'package:flutter/material.dart';
import '../features/splash/splash_page.dart';
import '../features/onboarding/onboarding_page.dart';
import '../features/auth/pages/login_page.dart';
import '../features/auth/pages/driver_otp_page.dart';
import '../features/home/pages/home_page.dart';
import '../features/home/pages/account_host_page.dart';
import '../features/registration/personal_details_page.dart';
import '../features/registration/face_capture_page.dart';
import '../features/registration/vehicle_selection_page.dart';
import '../features/registration/vehicle_details_page.dart';
import '../features/registration/document_upload_page.dart';
import '../features/registration/submit_application_page.dart';
import '../features/registration/kyc_success_page.dart';
import '../features/registration/kyc_pending_page.dart';
import '../features/registration/rejection_page.dart';
import '../features/ride/pages/incoming_requests_page.dart';
import '../features/ride/pages/on_ride_page.dart';
import '../features/ride/pages/invoice_page.dart';
import '../features/ride/pages/review_page.dart';
import '../features/earnings/pages/earnings_page.dart';
import '../features/history/pages/history_page.dart';
import '../features/wallet/pages/wallet_page.dart';
import '../features/notifications/pages/notification_page.dart';
import '../features/account/pages/profile_page.dart';
import '../features/account/pages/leaderboard_page.dart';
import '../features/account/pages/incentive_page.dart';
import '../features/account/pages/sos_page.dart';
import '../features/account/pages/help_center_page.dart';
import '../features/account/pages/training_videos_page.dart';
import '../features/account/pages/documents_page.dart';
import '../features/account/pages/settings_page.dart';
import '../features/account/pages/support_page.dart';
import '../features/account/pages/faq_page.dart';
import '../features/account/pages/preferences_page.dart';
import '../features/account/pages/misc_pages.dart';
import '../features/account/pages/id_card_page.dart';
import '../features/account/pages/legal_pages.dart';
import '../features/account/pages/zone_page.dart';
import '../features/account/pages/delete_account_page.dart';
import '../features/onboarding/language_pick_page.dart';
import '../features/vehicles/my_vehicles_page.dart';

class AppRoutes {
  static Map<String, WidgetBuilder> get routes => {
    SplashPage.route:              (_) => const SplashPage(),
    OnboardingPage.route:          (_) => const OnboardingPage(),
    LoginPage.route:               (_) => const LoginPage(),
    DriverOtpPage.route:           (_) => const DriverOtpPage(),
    HomePage.route:                (_) => const HomePage(),
    AccountHostPage.route:         (_) => const AccountHostPage(),
    PersonalDetailsPage.route:     (_) => const PersonalDetailsPage(),
    FaceCapturePage.route:         (_) => const FaceCapturePage(),
    VehicleSelectionPage.route:    (_) => const VehicleSelectionPage(),
    VehicleDetailsPage.route:      (_) => const VehicleDetailsPage(),
    DocumentUploadPage.route:      (_) => const DocumentUploadPage(),
    SubmitApplicationPage.route:   (_) => const SubmitApplicationPage(),
    KycSuccessPage.route:          (_) => const KycSuccessPage(),
    KycPendingPage.route:          (_) => const KycPendingPage(),
    RejectionPage.route:           (_) => const RejectionPage(),
    IncomingRequestsPage.route: (_) => const IncomingRequestsPage(),
    OnRidePage.route:         (_) => const OnRidePage(),
    InvoicePage.route:        (_) => const InvoicePage(),
    ReviewPage.route:         (_) => const ReviewPage(),
    EarningsPage.route:       (_) => const EarningsPage(),
    HistoryPage.route:        (_) => const HistoryPage(),
    WalletPage.route:         (_) => const WalletPage(),
    NotificationPage.route:   (_) => const NotificationPage(),
    ProfilePage.route:        (_) => const ProfilePage(),
    LeaderboardPage.route:    (_) => const LeaderboardPage(),
    IncentivePage.route:      (_) => const IncentivePage(),
    SosPage.route:            (_) => const SosPage(),
    HelpCenterPage.route:     (_) => const HelpCenterPage(),
    TrainingVideosPage.route: (_) => const TrainingVideosPage(),
    DocumentsPage.route:      (_) => const DocumentsPage(),
    SettingsPage.route:       (_) => const SettingsPage(),
    SupportPage.route:        (_) => const SupportPage(),
    FaqPage.route:            (_) => const FaqPage(),
    PreferencesPage.route:    (_) => const PreferencesPage(),
    QrCodePage.route:         (_) => const QrCodePage(),
    RateCardPage.route:       (_) => const RateCardPage(),
    ReferralPage.route:       (_) => const ReferralPage(),
    ReportsPage.route:        (_) => const ReportsPage(),
    AdminChatPage.route:      (_) => const AdminChatPage(),
    SubscriptionPage.route:   (_) => const SubscriptionPage(),
    IdCardPage.route:         (_) => const IdCardPage(),
    PrivacyPolicyPage.route:  (_) => const PrivacyPolicyPage(),
    TermsPage.route:          (_) => const TermsPage(),
    ZonePage.route:           (_) => const ZonePage(),
    DeleteAccountPage.route:  (_) => const DeleteAccountPage(),
    LanguagePickPage.route:   (_) => const LanguagePickPage(),
    MyVehiclesPage.route:     (_) => const MyVehiclesPage(),
  };
}
