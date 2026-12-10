import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import '../../../l10n/l10n.dart';
import '../../../services/device_channel.dart';

/// GO was refused because the app's notifications are blocked: why, and a
/// button to the phone's notification settings for the app.
Future<void> showNotificationsOffDialog(BuildContext context, String message) async {
  final open = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      key: const ValueKey('notifications-off-dialog'),
      title: Text('Turn on notifications'.tr),
      content: Text(message.tr),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: Text('Not now'.tr)),
        FilledButton(
          key: const ValueKey('notifications-open-settings'),
          onPressed: () => Navigator.pop(d, true),
          child: Text('Open settings'.tr),
        ),
      ],
    ),
  );
  if (open == true) await DeviceChannel.openNotificationSettings();
}

/// Asked at most once per app run.
bool _fullScreenAsked = false;

/// Whether the phone can switch full-screen alerts off per app — Android
/// (14+; older versions answer "allowed"). A test replaces it: elsewhere the
/// platform call would never answer.
bool Function() fullScreenAlertsApply = () => Platform.isAndroid;

@visibleForTesting
void resetFullScreenAsk() => _fullScreenAsked = false;

/// Online on a phone (Android 14+) where full-screen alerts are switched off
/// for the app: a request then shows only as a small banner on a locked
/// phone, easy to miss. Says so, once per run, with the way to turn them on.
Future<void> maybeAskFullScreenAlerts(BuildContext context) async {
  if (_fullScreenAsked || !fullScreenAlertsApply()) return;
  if (await DeviceChannel.canUseFullScreenAlerts()) return;
  if (_fullScreenAsked || !context.mounted) return;
  _fullScreenAsked = true;
  final open = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      key: const ValueKey('fullscreen-alerts-dialog'),
      title: Text('Show ride requests on a locked phone'.tr),
      content: Text(fullScreenAlertsOffText.tr),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: Text('Not now'.tr)),
        FilledButton(
          key: const ValueKey('fullscreen-open-settings'),
          onPressed: () => Navigator.pop(d, true),
          child: Text('Open settings'.tr),
        ),
      ],
    ),
  );
  if (open == true) await DeviceChannel.openFullScreenAlertSettings();
}

const fullScreenAlertsOffText =
    'Full-screen alerts are off for Gora Captain, so a new ride request shows only as a small banner while your phone is locked. Turn on "Full-screen notifications" for Gora Captain.';
