import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'app/app.dart';
import 'core/theme/app_theme.dart';
import 'features/ride/widgets/ride_shell.dart' show RideShell;
import 'l10n/l10n.dart';
import 'services/alert_launch.dart';
import 'services/app_update.dart';
import 'services/location_service.dart';
import 'services/map_start.dart';
import 'services/push_service.dart';
import 'services/ride_alert_service.dart';
import 'services/session.dart';
import 'widgets/location_settings_dialog.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The saved language (English / Hindi) before the first frame.
  await L10n.instance.load();
  // The rider app's fonts — Baloo 2 headings, Poppins text (AppTheme.useAppFonts).
  AppTheme.useAppFonts = true;
  // Where the maps open before GPS answers: the last fix this phone had.
  await LastFix.load();
  // Firebase for push (Android); never throws.
  await PushService.init();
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
  // Requests timed out / declined on screen and ride screens opening or
  // closing reach the background task too (it must not ring a dismissed
  // request, and sends the position every tick during a ride).
  RideAlertService.wireApp(tripOpen: RideShell.openNotifier);
  // A required update waits for the ride screens (and a settlement) to close
  // before it covers the app (an3-1223 item 1).
  AppUpdate.wireRides(RideShell.openNotifier);
  // The phone's location settings open only after the driver is told why.
  LocationService.explainSettings = explainLocationSettings;
  // …and Android's own location prompt only after what it is used for.
  LocationService.explainBeforeAsk = explainForegroundLocation;
  // Opened from the "New ride request" alert: straight to the request, no
  // splash pause (see AlertLaunch).
  await AlertLaunch.init();
  runApp(const GoraDriverApp());
}
