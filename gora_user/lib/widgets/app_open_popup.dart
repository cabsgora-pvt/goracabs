import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/app_config.dart';
import '../l10n/l10n.dart';
import '../services/api_service.dart';
import 'ride_ui/ride_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The app-open popup: an image the admin puts up (Admin → Banners, placement
// "App-open popup"), shown over the home screen when the app opens.
//
// GET /api/banners/popup?app=user → {popup: {id, title, imageUrl, linkUrl,
// buttonText, showEvery} | null}. Home asks once per app start, after its
// first active-ride answer; the popup is shown only if its image loads and
// home is still what the rider sees (no ride, booking page or dialog over it).
// How often is the admin's showEvery, kept per popup id in SharedPreferences
// (popup_seen_<id>): 'open' every start, 'day' once a calendar day, 'once'
// once ever. Seen is recorded the moment it is shown.
// ─────────────────────────────────────────────────────────────────────────────

/// How often an app-open popup may be shown (the admin's "Show every").
enum PopupFrequency {
  /// Every time the app starts (once per process).
  open,

  /// At most once per calendar day (the phone's date).
  day,

  /// Only once, ever, on this phone.
  once;

  /// The server's value; anything else is 'day', the server's own default.
  static PopupFrequency parse(Object? v) => switch ('${v ?? ''}'.trim().toLowerCase()) {
        'open' => open,
        'once' => once,
        _ => day,
      };
}

/// One popup as the server sent it, cleaned: an absolute image URL, a link
/// only when it is a web (http / https) one.
class AppOpenPopup {
  final String id;
  final String title;
  final String imageUrl;
  final Uri? link;
  final String buttonText;
  final PopupFrequency showEvery;

  const AppOpenPopup({
    required this.id,
    required this.imageUrl,
    this.title = '',
    this.link,
    this.buttonText = '',
    this.showEvery = PopupFrequency.day,
  });

  /// Null for anything that is not a popup with an id and an image.
  static AppOpenPopup? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = _text(j['id']);
    final image = imageUrlFrom(_text(j['imageUrl']));
    if (id.isEmpty || image.isEmpty) return null;
    return AppOpenPopup(
      id: id,
      title: _text(j['title']),
      imageUrl: image,
      link: linkFrom(j['linkUrl']),
      buttonText: _text(j['buttonText']),
      showEvery: PopupFrequency.parse(j['showEvery']),
    );
  }

  static String _text(Object? v) => v == null ? '' : '$v'.trim();

  /// The image made absolute the way home's ads do it: "/uploads/…" (or
  /// "uploads/…") on the server, an http(s) link as it is.
  static String imageUrlFrom(String raw) {
    final v = raw.trim();
    if (v.isEmpty) return '';
    return AppConfig.imageUrl(v.startsWith('http') || v.startsWith('/') ? v : '/$v');
  }

  /// A web link (http / https with a host), else null — an app path like
  /// "/offers" or any other scheme opens nothing.
  static Uri? linkFrom(Object? raw) {
    final v = _text(raw);
    if (v.isEmpty) return null;
    final u = Uri.tryParse(v);
    if (u == null || u.host.isEmpty) return null;
    final scheme = u.scheme.toLowerCase();
    return scheme == 'http' || scheme == 'https' ? u : null;
  }

  /// The button's label: the admin's text as typed, else "Know more".
  String get buttonLabel => buttonText.isNotEmpty ? buttonText : 'Know more'.tr;
}

/// When the popup is asked for and shown, and how often (see the top of the
/// file).
class AppOpenPopups {
  AppOpenPopups._();

  /// How long the server and then the image may take before the popup is
  /// dropped for this start.
  static const fetchTimeout = Duration(seconds: 10);
  static const imageTimeout = Duration(seconds: 10);

  /// The SharedPreferences key that remembers [id] was shown: the day it was
  /// last shown ('2026-11-30'), or 'once'.
  static String prefsKey(String id) => 'popup_seen_$id';

  /// [t]'s calendar day as stored under [prefsKey].
  static String dayStamp(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  // Asked for already in this process / ids shown in this process.
  static bool _asked = false;
  static final Set<String> _shownThisRun = {};

  /// The clock (tests move it across midnight).
  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  /// The image for a URL (tests give one that loads without a network).
  @visibleForTesting
  static ImageProvider Function(String url) imageFor = _networkImage;

  static ImageProvider _networkImage(String url) => NetworkImage(url);

  /// Everything back to a fresh install's first start (runs before each test).
  @visibleForTesting
  static void reset() {
    newAppStart();
    now = DateTime.now;
    imageFor = _networkImage;
  }

  /// A new process: asks again, the 'open' popups are due again; what is in
  /// SharedPreferences stays.
  @visibleForTesting
  static void newAppStart() {
    _asked = false;
    _shownThisRun.clear();
  }

  /// Whether [p] may be shown now: never twice in one process, and then by
  /// its showEvery against what [prefs] remembers.
  static bool isDue(AppOpenPopup p, SharedPreferences prefs) {
    if (_shownThisRun.contains(p.id)) return false;
    final seen = prefs.getString(prefsKey(p.id));
    return switch (p.showEvery) {
      PopupFrequency.open => true,
      PopupFrequency.day => seen != dayStamp(now()),
      PopupFrequency.once => seen == null,
    };
  }

  /// Records that [p] is being shown: in memory for this process, and the
  /// day (or 'once') in [prefs] — so a popup switched from "every open" to
  /// "once" later counts as seen.
  static Future<void> markSeen(AppOpenPopup p, SharedPreferences prefs) async {
    _shownThisRun.add(p.id);
    try {
      await prefs.setString(
          prefsKey(p.id), p.showEvery == PopupFrequency.once ? 'once' : dayStamp(now()));
    } catch (_) {}
  }

  /// Once per app start, from the home screen: asks the server, checks how
  /// often, loads the image, and — if [canShow] still says home is what the
  /// rider sees — records it as seen and shows it. Every failure (no
  /// popup, an error, a timeout, an image that does not load) shows nothing.
  static Future<void> maybeShow(BuildContext context, {required bool Function() canShow}) async {
    if (_asked) return;
    _asked = true;
    try {
      final token = await ApiService.getToken();
      if (token == null || token.isEmpty) return;
      final popup = AppOpenPopup.fromJson(await ApiService.getAppOpenPopup().timeout(fetchTimeout));
      if (popup == null) return;
      final prefs = await SharedPreferences.getInstance();
      if (!isDue(popup, prefs) || !context.mounted) return;
      final image = imageFor(popup.imageUrl);
      final aspect = await preload(image, createLocalImageConfiguration(context));
      if (aspect == null || !context.mounted || !canShow()) return;
      final closed = showAppOpenPopup(context, popup, image: image, aspectRatio: aspect);
      await markSeen(popup, prefs);
      await closed;
    } catch (_) {}
  }

  /// Loads [image] into the image cache: its width / height once loaded,
  /// null when it fails or takes longer than [timeout].
  @visibleForTesting
  static Future<double?> preload(ImageProvider image, ImageConfiguration config,
      {Duration timeout = imageTimeout}) {
    final done = Completer<double?>();
    final stream = image.resolve(config);
    Timer? timer;
    late final ImageStreamListener listener;
    void finish(double? aspect) {
      if (done.isCompleted) return;
      timer?.cancel();
      stream.removeListener(listener);
      done.complete(aspect);
    }

    listener = ImageStreamListener(
      (info, _) {
        final w = info.image.width, h = info.image.height;
        info.dispose();
        finish(w > 0 && h > 0 ? w / h : null);
      },
      onError: (_, _) => finish(null),
    );
    stream.addListener(listener);
    if (!done.isCompleted) timer = Timer(timeout, () => finish(null));
    return done.future;
  }

  /// Opens [url] outside the app (the browser, or the app that owns it).
  static Future<bool> openLink(Uri url) async {
    try {
      return await launchUrl(url, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }
}

/// Shows [popup] as a dialog; completes when it is closed.
Future<void> showAppOpenPopup(BuildContext context, AppOpenPopup popup,
    {required ImageProvider image, double? aspectRatio}) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    routeSettings: const RouteSettings(name: 'app-open-popup'),
    builder: (_) => AppOpenPopupDialog(popup: popup, image: image, aspectRatio: aspectRatio),
  );
}

/// The popup: the admin's image (rounded, whole, at most 70% of the screen's
/// height) with a close button on it, the title under it, and — when the
/// popup has a link — a button (and the image itself) that opens it.
class AppOpenPopupDialog extends StatefulWidget {
  final AppOpenPopup popup;
  final ImageProvider image;

  /// The image's width / height, known once it has loaded; a 4:5 box until
  /// then.
  final double? aspectRatio;

  const AppOpenPopupDialog({super.key, required this.popup, required this.image, this.aspectRatio});

  /// The image's largest share of the screen height.
  static const maxImageShare = 0.7;

  @override
  State<AppOpenPopupDialog> createState() => _AppOpenPopupDialogState();
}

class _AppOpenPopupDialogState extends State<AppOpenPopupDialog> {
  bool _closed = false;

  void _close() {
    if (_closed || !mounted) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  Future<void> _openLink() async {
    final link = widget.popup.link;
    if (link == null || _closed) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    _close();
    if (!await AppOpenPopups.openLink(link)) {
      messenger?.showSnackBar(SnackBar(content: Text('Could not open the page'.tr)));
    }
  }

  // The image could not be drawn after all (it was loaded before the popup
  // opened, so this is rare): close rather than show an empty card.
  void _imageFailed() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _close());
  }

  Widget _placeholder() => Container(
        key: const ValueKey('app-popup-placeholder'),
        color: RideUi.tile(context),
        alignment: Alignment.center,
        child: SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(strokeWidth: 2.4, color: RideUi.accent(context)),
        ),
      );

  Widget _image() {
    final title = widget.popup.title;
    final img = Image(
      key: const ValueKey('app-popup-image'),
      image: widget.image,
      fit: BoxFit.contain,
      semanticLabel: title.isNotEmpty ? title : null,
      frameBuilder: (_, child, frame, sync) => sync || frame != null ? child : _placeholder(),
      errorBuilder: (_, _, _) {
        _imageFailed();
        return _placeholder();
      },
    );
    if (widget.popup.link == null) return img;
    return GestureDetector(
      key: const ValueKey('app-popup-image-tap'),
      behavior: HitTestBehavior.opaque,
      onTap: _openLink,
      child: img,
    );
  }

  Widget _closeButton() => Material(
        color: Colors.black.withValues(alpha: 0.55),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: IconButton(
          key: const ValueKey('app-popup-close'),
          tooltip: 'Close'.tr,
          onPressed: _close,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(width: 40, height: 40),
          icon: const Icon(Icons.close_rounded, color: Colors.white, size: 22),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final popup = widget.popup;
    final screenH = MediaQuery.sizeOf(context).height;
    return Dialog(
      key: const ValueKey('app-open-popup'),
      backgroundColor: RideUi.surface(context),
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The image gets what the title and the button leave, up to 70%
              // of the screen, at its own aspect ratio.
              Flexible(
                child: LayoutBuilder(builder: (context, box) {
                  final maxH = math.min(screenH * AppOpenPopupDialog.maxImageShare, box.maxHeight);
                  final ar = widget.aspectRatio ?? 0.8;
                  var w = box.maxWidth;
                  var h = w / ar;
                  if (h > maxH) {
                    h = maxH;
                    w = h * ar;
                  }
                  // Room for the close button on a very narrow image.
                  w = math.max(w, math.min(box.maxWidth, 120.0));
                  // heightFactor 1: as tall as the image, not all the room
                  // the screen offers (the card hugs it, no empty bands).
                  return Center(
                    heightFactor: 1,
                    child: SizedBox(
                      key: const ValueKey('app-popup-image-box'),
                      width: w,
                      height: h,
                      child: Stack(fit: StackFit.expand, children: [
                        ClipRRect(borderRadius: BorderRadius.circular(14), child: _image()),
                        Positioned(top: 6, right: 6, child: _closeButton()),
                      ]),
                    ),
                  );
                }),
              ),
              if (popup.title.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 12, 6, 0),
                  child: Text(
                    popup.title,
                    key: const ValueKey('app-popup-title'),
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: RideUi.title(context, size: 17),
                  ),
                ),
              if (popup.link != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
                  child: PrimaryRideButton(
                    key: const ValueKey('app-popup-button'),
                    label: popup.buttonLabel,
                    height: 48,
                    onPressed: _openLink,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
