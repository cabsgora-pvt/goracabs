import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'providers/user_provider.dart';
import 'providers/theme_provider.dart';
import 'screens/splash_screen.dart';
import 'services/app_foreground.dart';
import 'services/push_service.dart';
import 'services/route_observer.dart';
import 'services/session_guard.dart';
import 'services/update_gate.dart';
import 'theme/app_theme.dart';
import 'l10n/l10n.dart';
import 'utils/map_start.dart';
import 'widgets/app_text_scale.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Portrait only, like the iOS Info.plist and the Android manifest: the
  // screens are laid out for a phone held upright.
  await SystemChrome.setPreferredOrientations(kRiderOrientations);
  // Headings in the display font (see AppTheme.useDisplayFont).
  AppTheme.useDisplayFont = true;
  // The saved language (English / Hindi) before the first frame.
  await L10n.instance.load();
  // The last GPS fix, so maps open where the rider is (lib/utils/map_start).
  await MapStart.load();
  // Firebase for push (Android); never throws.
  await PushService.init();
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: const GoraCabsApp(),
    ),
  );
}

/// The only orientation the rider app runs in.
const kRiderOrientations = [DeviceOrientation.portraitUp];

class GoraCabsApp extends StatefulWidget {
  const GoraCabsApp({super.key});

  @override
  State<GoraCabsApp> createState() => _GoraCabsAppState();
}

class _GoraCabsAppState extends State<GoraCabsApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // At start: the update check, a due session refresh, and any payment
    // whose confirmation never reached Gora (see AppForeground).
    WidgetsBinding.instance.addPostFrameCallback((_) => AppForeground.run());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // And again every time the rider comes back to the app.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) AppForeground.run();
  }

  @override
  Widget build(BuildContext context) {
    final themeMode = context.watch<ThemeProvider>().mode;
    // Rebuild on a language change (listens to L10n directly, so a test or
    // preview that pumps the app without the provider still works).
    return ListenableBuilder(
      listenable: L10n.instance,
      builder: (context, _) => _app(themeMode),
    );
  }

  Widget _app(ThemeMode themeMode) {
    return MaterialApp(
      // Lets a rejected token (401) sign the rider out from wherever they are.
      navigatorKey: SessionGuard.navigatorKey,
      // Polling screens pause while another screen covers them (RouteAware).
      navigatorObservers: [appRouteObserver],
      title: 'Gora Cabs',
      debugShowCheckedModeBanner: false,
      // English or Hindi (Settings → Language): app texts come from L10n;
      // these make the Material ones (date / time pickers, OK/Cancel) match.
      locale: Locale(L10n.code),
      supportedLocales: const [Locale('en'), Locale('hi')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      // Large system fonts are clamped to 1.0–1.3× (AppTextScale), so
      // fixed-height boxes (the 56 px OTP boxes, buttons, the home sheet) do
      // not overflow. A required update covers every screen; an optional one
      // shows a banner (UpdateGate).
      //
      // There was a PopScope here as a "global back handler". Above the
      // Navigator it belongs to no route, so it never ran: back has always
      // been each screen's own (the system pops a route, or leaves the app
      // from the first one).
      builder: (context, child) => AppTextScale(child: UpdateOverlay(child: child!)),
      home: const SplashScreen(),
    );
  }
}
