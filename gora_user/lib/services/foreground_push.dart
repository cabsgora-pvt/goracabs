import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../widgets/ride_ui/ride_ui.dart';
import 'session_guard.dart';

/// A push that arrived while the app is open, shown as a banner at the top.
///
/// Android shows a notification message itself only when the app is in the
/// background; in the foreground FCM hands it to the app, which showed nothing
/// at all — "your driver has arrived" or a support reply simply vanished. Now
/// it slides in at the top of whatever screen is open. Tapping it runs
/// `onTap` — PushService passes the same handler a tap on the system
/// notification runs; swiping it up or the ✕ dismisses it; it leaves by
/// itself after [visibleFor]. One at a time: a newer push replaces the one on
/// screen.
class ForegroundPush {
  ForegroundPush._();

  static const visibleFor = Duration(seconds: 6);

  static OverlayEntry? _entry;
  static Timer? _timer;

  /// The banner on screen now, for tests.
  static bool get showing => _entry != null;

  /// Shows [title] / [body]. Nothing for a push with no text (data only) or
  /// with no screen to show it on.
  static void show({required String title, required String body, required VoidCallback onTap}) {
    if (title.trim().isEmpty && body.trim().isEmpty) return;
    final overlay = SessionGuard.navigatorKey.currentState?.overlay;
    if (overlay == null) return;
    dismiss();
    final entry = OverlayEntry(
      builder: (context) => _PushBanner(
        title: title.trim(),
        body: body.trim(),
        onTap: () {
          dismiss();
          onTap();
        },
        onClose: dismiss,
      ),
    );
    _entry = entry;
    overlay.insert(entry);
    _timer = Timer(visibleFor, dismiss);
  }

  /// Takes the banner off the screen.
  static void dismiss() {
    _timer?.cancel();
    _timer = null;
    final e = _entry;
    _entry = null;
    if (e != null && e.mounted) e.remove();
  }

  @visibleForTesting
  static void reset() => dismiss();
}

class _PushBanner extends StatelessWidget {
  final String title;
  final String body;
  final VoidCallback onTap;
  final VoidCallback onClose;
  const _PushBanner({required this.title, required this.body, required this.onTap, required this.onClose});

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Positioned(
      left: 10,
      right: 10,
      top: top + 8,
      child: Dismissible(
        key: const ValueKey('foreground-push'),
        direction: DismissDirection.up,
        onDismissed: (_) => onClose(),
        child: Material(
          color: Theme.of(context).cardColor,
          elevation: 8,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            key: const ValueKey('foreground-push-tap'),
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(Icons.notifications_active_rounded, size: 22, color: RideUi.accent(context)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    if (title.isNotEmpty)
                      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: RideUi.body(context, size: 14.5, weight: FontWeight.w800)),
                    if (body.isNotEmpty)
                      Text(body, maxLines: 3, overflow: TextOverflow.ellipsis, style: RideUi.caption(context, size: 13)),
                  ]),
                ),
                IconButton(
                  key: const ValueKey('foreground-push-close'),
                  tooltip: 'Close'.tr,
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.close_rounded, size: 18, color: RideUi.muted(context)),
                  onPressed: onClose,
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
