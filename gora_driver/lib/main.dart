import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'app/app.dart';
import 'core/theme/app_theme.dart';
import 'l10n/l10n.dart';
import 'services/alert_launch.dart';
import 'services/location_service.dart';
import 'services/map_start.dart';
import 'services/ride_alert_service.dart';
import 'services/session.dart';
import 'widgets/location_settings_dialog.dart';
import 'widgets/online_bubble.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The saved language (English / Hindi) before the first frame.
  await L10n.instance.load();
  // The rider app's fonts — Baloo 2 headings, Poppins text (AppTheme.useAppFonts).
  AppTheme.useAppFonts = true;
  // Where the maps open before GPS answers: the last fix this phone had.
  await LastFix.load();
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
  ));
  // Foreground-service setup so ride requests keep coming while minimized.
  FlutterForegroundTask.initCommunicationPort();
  RideAlertService.init();
  // A 401 (or a blocked / deleted account) anywhere — here or in the
  // background service — ends the session.
  Session.install();
  FlutterForegroundTask.addTaskDataCallback(Session.onTaskData);
  // The phone's location settings open only after the driver is told why.
  LocationService.explainSettings = explainLocationSettings;
  // Opened from the "New ride request" alert: straight to the request, no
  // splash pause (see AlertLaunch).
  await AlertLaunch.init();
  runApp(const GoraDriverApp());
}

/// The floating "Gora Captain" bubble shown over other apps while the driver is
/// online with the app in the background. flutter_overlay_window runs it in a
/// separate engine by this exact name (see widgets/online_bubble.dart).
@pragma('vm:entry-point')
void overlayMain() => runOnlineBubble();
