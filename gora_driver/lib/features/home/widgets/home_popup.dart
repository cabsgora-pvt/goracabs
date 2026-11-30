import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../config/app_config.dart';
import '../../../l10n/l10n.dart';
import '../../../providers/driver_provider.dart';
import '../../../services/app_update.dart';
import '../../../services/driver_api_service.dart';
import '../../../services/token_store.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import '../../ride/logic/dismissed_requests.dart';
import '../../ride/pages/incoming_requests_page.dart';
import '../../ride/widgets/ride_shell.dart';
import '../bloc/home_bloc.dart';
import '../logic/home_popup.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The admin's app-open popup (an offer, an announcement): an image, an
// optional title and an optional link, shown over the home screen once the app
// has started.
//
// A driver about to get a ride is never interrupted by it:
//  * it is only shown while home is the top screen — not over a ride, the
//    request page, registration, or any other dialog or sheet;
//  * not to a driver with a ride on, nor to an online driver with a request
//    already waiting (it opens on the next poll), or when that cannot be
//    checked;
//  * when a request arrives (or a ride screen opens) while it is up, it closes.
// Anything that goes wrong — no popup, an error, a timeout, an image that does
// not load — shows nothing.
// ─────────────────────────────────────────────────────────────────────────────

/// Once home has drawn, asks [HomePopup] for this app start's popup. Zero
/// size; it sits on the home tab so the popup knows which screen is home.
class HomePopupHost extends StatefulWidget {
  const HomePopupHost({super.key});
  @override
  State<HomePopupHost> createState() => _HomePopupHostState();
}

class _HomePopupHostState extends State<HomePopupHost> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(HomePopup.maybeShow(context));
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class HomePopup {
  HomePopup._();

  static const routeName = '/home-popup';

  /// Shown no sooner than this after the popup and its image are ready, so
  /// home has drawn and settled (a ride being resumed, going back online).
  static Duration settle = const Duration(milliseconds: 1500);
  static const fetchTimeout = Duration(seconds: 10);
  static const imageTimeout = Duration(seconds: 15);

  /// The image for a URL. Tests replace it.
  @visibleForTesting
  static ImageProvider Function(String url) imageFor = _networkImage;

  /// Opens a link outside the app; false when it could not. Tests replace it.
  @visibleForTesting
  static Future<bool> Function(Uri uri) openLink = _launchExternal;

  /// Today, for "once a day". Tests replace it.
  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  static bool _tried = false;
  static DialogRoute<void>? _route;

  /// Whether the popup is on screen now.
  static bool get showing => _route != null;

  /// Tests: a fresh app start.
  @visibleForTesting
  static void resetForTest() {
    _unlisten();
    _route = null;
    _tried = false;
    settle = const Duration(milliseconds: 1500);
    imageFor = _networkImage;
    openLink = _launchExternal;
    now = DateTime.now;
  }

  static ImageProvider _networkImage(String url) =>
      // The session token only ever goes to Gora's own server.
      NetworkImage(url, headers: url.startsWith(AppConfig.serverBaseUrl) ? imageHeadersFor(url) : null);

  static Future<bool> _launchExternal(Uri uri) async {
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }

  /// Fetches this app start's popup and shows it over home ([context] is on
  /// the home screen) when it is due and nothing more important is on screen.
  /// One try per app start, whatever happens; never throws.
  static Future<void> maybeShow(BuildContext context) async {
    if (_tried) return;
    _tried = true;
    try {
      if (await DriverApiService.getToken() == null) return;
      final ad = HomePopupAd.fromResponse(await DriverApiService.getHomePopup().timeout(fetchTimeout));
      if (ad == null) return;
      final prefs = await SharedPreferences.getInstance();
      if (!PopupSeen.isDue(ad, prefs, now())) return;
      final image = imageFor(ad.imageUrl);
      final aspect = await loadPopupImage(image, timeout: imageTimeout);
      if (aspect == null) return;
      await Future<void>.delayed(settle);
      if (!context.mounted || !_canShow(context)) return;
      // A ride on (being resumed) gets the screen; so does a reply that
      // cannot tell.
      final active = await DriverApiService.getActiveRide().timeout(fetchTimeout);
      if (active['error'] != null || active['ride'] != null) return;
      if (!context.mounted || !_canShow(context)) return;
      // Online (opened from a ride-request alert, say): a request already
      // waiting opens on the next poll, and gets the screen instead.
      if (_isOnline(context)) {
        final feed = await DriverApiService.getPendingRequests().timeout(fetchTimeout);
        if (feed['error'] != null || _requestWaiting(feed)) return;
        if (!context.mounted || !_canShow(context)) return;
      }
      _show(context, ad, image, aspect);
      await PopupSeen.mark(ad, prefs, now());
    } catch (_) {}
  }

  /// Home is the top screen of a signed-in, approved driver in the
  /// foreground, with no ride, request, update wall, dialog or sheet up.
  static bool _canShow(BuildContext context) {
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return false;
    if (RideShell.tripOpen || IncomingRequestsPage.isOpen) return false;
    if (AppUpdate.notice.value.level == UpdateLevel.required) return false;
    final life = WidgetsBinding.instance.lifecycleState;
    if (life == AppLifecycleState.paused || life == AppLifecycleState.hidden || life == AppLifecycleState.detached) {
      return false;
    }
    final status = Provider.of<DriverProvider?>(context, listen: false)?.data?['status'];
    if (status != null && status != 'approved') return false;
    return true;
  }

  static bool _isOnline(BuildContext context) => Provider.of<HomeBloc?>(context, listen: false)?.isOnline ?? false;

  /// A request in the feed the home poller would open (lapsed ones it skips
  /// do not count).
  static bool _requestWaiting(Map<String, dynamic> feed) =>
      ((feed['rides'] as List?) ?? const []).any((r) => r is Map && !DismissedRequests.isSuppressedJson(r));

  static void _show(BuildContext context, HomePopupAd ad, ImageProvider image, double aspect) {
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final route = DialogRoute<void>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: nav.context),
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black.withValues(alpha: 0.6),
      settings: const RouteSettings(name: routeName),
      builder: (_) => HomePopupDialog(
        ad: ad,
        image: image,
        aspect: aspect,
        onClose: close,
        onOpen: ad.hasLink ? () => _openLink(ad, messenger) : null,
      ),
    );
    _route = route;
    RideShell.openNotifier.addListener(_onCovered);
    IncomingRequestsPage.openNotifier.addListener(_onCovered);
    nav.push(route).whenComplete(() {
      if (identical(_route, route)) {
        _route = null;
        _unlisten();
      }
    });
  }

  static void _unlisten() {
    RideShell.openNotifier.removeListener(_onCovered);
    IncomingRequestsPage.openNotifier.removeListener(_onCovered);
  }

  /// A ride screen or the request page opened: the popup goes (after the
  /// frame that is building that page).
  static void _onCovered() {
    if (RideShell.tripOpen || IncomingRequestsPage.isOpen) scheduleMicrotask(close);
  }

  /// Closes the popup if it is up; nothing otherwise.
  static void close() {
    final route = _route;
    _route = null;
    _unlisten();
    if (route == null || !route.isActive) return;
    final nav = route.navigator;
    if (nav == null) return;
    if (route.isCurrent) {
      nav.pop();
    } else {
      // Something was pushed over it: removed where it is.
      nav.removeRoute(route);
    }
  }

  static Future<void> _openLink(HomePopupAd ad, ScaffoldMessengerState? messenger) async {
    close();
    final uri = Uri.tryParse(ad.linkUrl);
    var opened = false;
    if (uri != null) {
      try {
        opened = await openLink(uri);
      } catch (_) {}
    }
    if (!opened && messenger != null && messenger.mounted) {
      messenger.showSnackBar(SnackBar(
        key: const ValueKey('home_popup_link_failed'),
        content: Text('Could not open the link'.tr),
      ));
    }
  }
}

/// Loads [image] into the image cache. Its width ÷ height, or null when it
/// fails or takes longer than [timeout].
Future<double?> loadPopupImage(ImageProvider image, {Duration timeout = HomePopup.imageTimeout}) {
  final done = Completer<double?>();
  final stream = image.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      final w = info.image.width, h = info.image.height;
      info.dispose();
      if (!done.isCompleted) done.complete(w > 0 && h > 0 ? w / h : null);
      // As precacheImage: kept until the frame ends, so the dialog's image
      // can take it over from the cache.
      SchedulerBinding.instance.addPostFrameCallback((_) => stream.removeListener(listener));
    },
    onError: (_, __) {
      if (!done.isCompleted) done.complete(null);
      stream.removeListener(listener);
    },
  );
  stream.addListener(listener);
  return done.future.timeout(timeout, onTimeout: () {
    stream.removeListener(listener);
    return null;
  });
}

/// The popup card: the image (tap: the link), the X, the title and the link
/// button.
class HomePopupDialog extends StatelessWidget {
  final HomePopupAd ad;
  final ImageProvider image;

  /// The image's width ÷ height.
  final double aspect;
  final VoidCallback onClose;

  /// Opens the link; null when the popup has none.
  final VoidCallback? onOpen;

  const HomePopupDialog({
    super.key,
    required this.ad,
    required this.image,
    required this.aspect,
    required this.onClose,
    this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    final screenH = MediaQuery.sizeOf(context).height;
    final label = ad.title.isNotEmpty ? ad.title : 'Announcement'.tr;
    return Dialog(
      key: const ValueKey('home_popup'),
      backgroundColor: Cap.surface,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Flexible(
              child: LayoutBuilder(builder: (context, box) {
                // As wide as the card, at most 70% of the screen's height (and
                // never more than is left beside the title and the button).
                final maxH = math.min(screenH * 0.7, box.maxHeight);
                var w = box.maxWidth;
                var h = w / aspect;
                if (h > maxH) {
                  h = maxH;
                  w = h * aspect;
                }
                return Center(
                  heightFactor: 1,
                  child: SizedBox(
                    key: const ValueKey('home_popup_image_box'),
                    width: w,
                    height: h,
                    child: Stack(fit: StackFit.expand, children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(16),
                        child: Semantics(
                          image: true,
                          button: onOpen != null,
                          label: label,
                          child: GestureDetector(
                            key: const ValueKey('home_popup_image'),
                            onTap: onOpen,
                            child: Image(
                              image: image,
                              fit: BoxFit.cover,
                              excludeFromSemantics: true,
                              frameBuilder: (context, child, frame, sync) =>
                                  sync || frame != null ? child : const _ImagePlaceholder(),
                              errorBuilder: (context, _, __) {
                                // Broken after all: no empty card left up.
                                WidgetsBinding.instance.addPostFrameCallback((_) => onClose());
                                return const _ImagePlaceholder(loading: false);
                              },
                            ),
                          ),
                        ),
                      ),
                      Positioned(top: 6, right: 6, child: _CloseButton(onTap: onClose)),
                    ]),
                  ),
                );
              }),
            ),
            if (ad.title.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                ad.title,
                key: const ValueKey('home_popup_title'),
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Cap.title(size: 18),
              ),
            ],
            if (onOpen != null) ...[
              const SizedBox(height: 14),
              CapButton(
                key: const ValueKey('home_popup_button'),
                label: ad.buttonText.isNotEmpty ? ad.buttonText : 'Know more'.tr,
                icon: Icons.open_in_new_rounded,
                height: 48,
                onPressed: onOpen,
              ),
            ] else if (ad.title.isNotEmpty)
              const SizedBox(height: 4),
          ]),
        ),
      ),
    );
  }
}

class _ImagePlaceholder extends StatelessWidget {
  final bool loading;
  const _ImagePlaceholder({this.loading = true});
  @override
  Widget build(BuildContext context) => ColoredBox(
        key: const ValueKey('home_popup_placeholder'),
        color: Cap.tile,
        child: loading
            ? Center(
                child: SizedBox(
                  width: 26,
                  height: 26,
                  child: CircularProgressIndicator(strokeWidth: 2.4, color: Cap.accent),
                ),
              )
            : const SizedBox.expand(),
      );
}

/// The X: white on a dark disc, readable on any image.
class _CloseButton extends StatelessWidget {
  final VoidCallback onTap;
  const _CloseButton({required this.onTap});
  @override
  Widget build(BuildContext context) => Tooltip(
        message: 'Close'.tr,
        child: Material(
          color: Colors.black.withValues(alpha: 0.55),
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: const ValueKey('home_popup_close'),
            onTap: onTap,
            child: const SizedBox(
              width: 40,
              height: 40,
              child: Icon(Icons.close_rounded, color: Colors.white, size: 22),
            ),
          ),
        ),
      );
}
