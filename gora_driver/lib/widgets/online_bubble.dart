import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart' show FlutterForegroundTask;
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../l10n/l10n.dart';
import 'captain_ui/captain_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The Rapido-style floating bubble: while the driver is ONLINE and the app is
// in the background, a small Gora Captain bubble floats over other apps
// (maps, music, calls). It can be dragged to either edge; a tap brings Gora
// Captain back to the front. It goes away when the app is in front again or
// the driver goes offline.
//
// The bubble runs in its own Flutter engine (flutter_overlay_window), started
// from main.dart's overlayMain → runOnlineBubble.
// ─────────────────────────────────────────────────────────────────────────────

/// Entry point of the bubble's engine.
Future<void> runOnlineBubble() async {
  WidgetsFlutterBinding.ensureInitialized();
  // The app's language, for the bubble's spoken label.
  try {
    await L10n.instance.load();
  } catch (_) {}
  runApp(const OnlineBubbleApp());
}

/// The bubble's whole app: one round button, nothing else.
class OnlineBubbleApp extends StatelessWidget {
  const OnlineBubbleApp({super.key});
  @override
  Widget build(BuildContext context) => const MaterialApp(
        debugShowCheckedModeBanner: false,
        color: Colors.transparent,
        home: Material(type: MaterialType.transparency, child: Center(child: OnlineBubble(onTap: OnlineBubbleController.openApp))),
      );
}

/// The round Gora Captain bubble with a green "online" dot.
class OnlineBubble extends StatelessWidget {
  final VoidCallback onTap;
  final double size;
  const OnlineBubble({super.key, required this.onTap, this.size = 60});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: 'Open Gora Captain'.tr,
        excludeSemantics: true,
        child: GestureDetector(
          key: const ValueKey('online_bubble'),
          onTap: onTap,
          child: SizedBox(
            width: size + 8,
            height: size + 8,
            child: Stack(alignment: Alignment.center, children: [
              Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white,
                  border: Border.all(color: Cap.orange, width: 3),
                  boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 10, offset: Offset(0, 3))],
                ),
                padding: const EdgeInsets.all(6),
                child: ClipOval(child: Image.asset('assets/images/logo.png', fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => const Icon(Icons.local_taxi_rounded, color: Cap.orange, size: 28))),
              ),
              Positioned(
                right: 4,
                bottom: 4,
                child: Container(
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(
                    color: Cap.green,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2.5),
                  ),
                ),
              ),
            ]),
          ),
        ),
      );
}

/// Shows / hides the bubble with the app's state, and asks once for
/// Android's "Display over other apps" permission.
class OnlineBubbleController {
  OnlineBubbleController._();

  static const askedKey = 'online_bubble_asked';

  // Test seams — the real ones talk to the overlay plugin.
  @visibleForTesting
  static bool Function() supported = () => Platform.isAndroid;
  @visibleForTesting
  static Future<bool> Function() isGranted = FlutterOverlayWindow.isPermissionGranted;
  @visibleForTesting
  static Future<bool?> Function() requestPermission = FlutterOverlayWindow.requestPermission;
  @visibleForTesting
  static Future<void> Function() showImpl = _show;
  @visibleForTesting
  static Future<void> Function() closeImpl = _close;

  static bool _shown = false;
  /// Whether the bubble was last asked to show.
  static bool get shown => _shown;

  /// Whether the bubble should float: online with the app not in front.
  static bool wanted({required bool online, AppLifecycleState? lifecycle}) =>
      online && (lifecycle == AppLifecycleState.paused || lifecycle == AppLifecycleState.hidden);

  /// Shows or hides the bubble for this state. Never throws; without the
  /// permission (or on a phone without the feature) nothing shows.
  static Future<void> update({required bool online, AppLifecycleState? lifecycle}) async {
    final want = wanted(online: online, lifecycle: lifecycle);
    if (want == _shown) return;
    _shown = want;
    if (!supported()) return;
    try {
      if (want) {
        if (!await isGranted()) {
          _shown = false;
          return;
        }
        await showImpl();
      } else {
        await closeImpl();
      }
    } catch (_) {
      if (want) _shown = false;
    }
  }

  /// Takes the bubble down (going offline, signing out).
  static Future<void> hide() async {
    if (!_shown) return;
    _shown = false;
    if (!supported()) return;
    try {
      await closeImpl();
    } catch (_) {}
  }

  /// Takes down a bubble left from before this screen started (the activity
  /// was closed while the app's process — and its bubble — lived on).
  static Future<void> clearStale() async {
    _shown = false;
    if (!supported()) return;
    try {
      await closeImpl();
    } catch (_) {}
  }

  @visibleForTesting
  static void reset() => _shown = false;

  /// The overlay window's size in PHYSICAL pixels (the plugin takes pixels,
  /// not dp): 76 dp fits the 68 dp bubble with its shadow. A bare `76` gave a
  /// ~29 dp window on a 2.6x phone, so the bubble showed tiny and clipped.
  @visibleForTesting
  static int windowPx([double? dpr]) {
    final ratio = dpr ?? WidgetsBinding.instance.platformDispatcher.views.first.devicePixelRatio;
    return (76 * (ratio <= 0 ? 1 : ratio)).round();
  }

  static Future<void> _show() => FlutterOverlayWindow.showOverlay(
        height: windowPx(),
        width: windowPx(),
        alignment: OverlayAlignment.centerRight,
        flag: OverlayFlag.defaultFlag,
        enableDrag: true,
        positionGravity: PositionGravity.auto,
        overlayTitle: 'Gora Captain bubble'.tr,
        overlayContent: 'Tap the bubble to open Gora Captain'.tr,
        visibility: NotificationVisibility.visibilityPublic,
      );

  static Future<void> _close() async {
    if (await FlutterOverlayWindow.isActive()) await FlutterOverlayWindow.closeOverlay();
  }

  /// The bubble was tapped (runs in the bubble's engine): bring the app back.
  static void openApp() {
    try {
      FlutterForegroundTask.launchApp();
    } catch (_) {}
  }

  /// The first time the driver goes online: say what the bubble is, then
  /// open Android's "Display over other apps" screen. Asked once per phone;
  /// "Not now" or a refusal just means no bubble.
  static Future<void> askOnce(BuildContext context) async {
    if (!supported()) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(askedKey) == true) return;
      if (await isGranted()) {
        await prefs.setBool(askedKey, true);
        return;
      }
      if (!context.mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          key: const ValueKey('bubble_explainer'),
          icon: const Icon(Icons.bubble_chart_rounded, color: Cap.orange, size: 30),
          title: Text('Show the Gora Captain bubble?'.tr),
          content: Text(
            'While you are online and using another app — maps, music, a call — a small Gora Captain bubble '
                    'stays on the screen. Tap it to come back and take ride requests.\n\n'
                    'Android will ask you to allow "Display over other apps" for Gora Captain.'
                .tr,
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text('Not now'.tr)),
            ElevatedButton(onPressed: () => Navigator.pop(c, true), child: Text('Allow'.tr)),
          ],
        ),
      );
      await prefs.setBool(askedKey, true);
      if (ok == true) await requestPermission();
    } catch (_) {}
  }
}
