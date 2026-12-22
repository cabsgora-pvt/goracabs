import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:provider/provider.dart';
import '../core/theme/app_theme.dart';
import '../features/auth/bloc/auth_bloc.dart';
import '../features/splash/splash_page.dart';
import '../providers/driver_provider.dart';
import '../providers/theme_provider.dart';
import '../services/lock_screen_guard.dart';
import '../services/session.dart';
import '../widgets/update_gate.dart';
import 'app_routes.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import '../l10n/l10n.dart';

/// One for the app's life (MaterialApp is rebuilt on a theme / language change).
final _lockScreenGuard = LockScreenGuard();

class GoraDriverApp extends StatelessWidget {
  const GoraDriverApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => DriverProvider()),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: BlocProvider(
        create: (_) => AuthBloc(),
        child: Consumer<ThemeProvider>(
          // Rebuilds on a language change too (Settings → Language).
          builder: (context, themeProv, _) => ListenableBuilder(
          listenable: L10n.instance,
          builder: (context, _) => MaterialApp(
          title: 'Gora Captain',
          locale: L10n.materialLocale,
          supportedLocales: L10n.materialLocales,
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          navigatorKey: Session.navigatorKey,
          // Nothing but the ride-request flow over the lock screen.
          navigatorObservers: [_lockScreenGuard],
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: themeProv.mode,
          initialRoute: SplashPage.route,
          // Exactly one splash at the bottom. A '/splash' initial route is a
          // deep link, so Flutter would first push its parent '/', which falls
          // back to a second SplashPage below Home — and every
          // popUntil(isFirst) (cancel a ride, back from an inner screen) then
          // landed on that dead splash, stuck on its spinner. Nothing may be
          // pushed over the splash either (it replaces the TOP route with
          // home): a tapped push waits for home (services/push_open.dart).
          onGenerateInitialRoutes: (_) => [
            MaterialPageRoute(builder: (_) => const SplashPage(), settings: const RouteSettings(name: SplashPage.route)),
          ],
          routes: AppRoutes.routes,
          onGenerateRoute: (settings) {
            final builder = AppRoutes.routes[settings.name];
            if (builder != null) {
              return MaterialPageRoute(builder: builder, settings: settings);
            }
            return MaterialPageRoute(builder: (_) => const SplashPage());
          },
          // Global back handler: any back press from an inner screen
          // pops the stack all the way to home. From home → exits app.
          builder: (context, child) {
            return Builder(builder: (ctx) {
              return PopScope(
                canPop: false,
                onPopInvokedWithResult: (didPop, _) {
                  if (didPop) return;
                  final nav = Navigator.of(ctx);
                  if (nav.canPop()) {
                    nav.popUntil((route) => route.isFirst);
                  } else {
                    SystemNavigator.pop();
                  }
                },
                // Force update: blocks every screen below minVersion; offers a
                // dismissible banner when a newer version is out.
                child: UpdateGate(child: child!),
              );
            });
          },
          ),
          ),
        ),
      ),
    );
  }
}
