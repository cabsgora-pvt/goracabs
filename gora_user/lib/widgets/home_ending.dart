import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import 'ride_ui/ride_ui.dart';

// ─────────────────────────────────────────────────────────────────────────────
// The end of the home sheet (client ask: "last me ads section" and "last me
// #go gora made for india crafted in rajasthan" — and it should look finished,
// like Rapido's home ending): the admin's ads as designed cards, then a bold
// two-tone #GoGora sign-off over a Rajasthan skyline drawn in code.
// ─────────────────────────────────────────────────────────────────────────────

/// "#RRGGBB" (or "0xFFRRGGBB") → a colour; null when it is not one.
Color? parseAdColor(String? hex) {
  if (hex == null) return null;
  var h = hex.trim();
  if (h.startsWith('#')) h = h.substring(1);
  if (h.startsWith('0x') || h.startsWith('0X')) h = h.substring(2);
  if (h.length == 6) h = 'FF$h';
  if (!RegExp(r'^[0-9a-fA-F]{8}$').hasMatch(h)) return null;
  return Color(int.parse(h, radix: 16));
}

/// The gradient a text-only ad is drawn on: the admin's colour (darker at the
/// top left, lighter at the bottom right) when the ad has one, else the
/// brand's — blue and orange taking turns, like the logo's two loops.
LinearGradient adGradient(String? color, int index) {
  final c = parseAdColor(color);
  if (c != null) {
    final hsl = HSLColor.fromColor(c.withValues(alpha: 1));
    Color l(double d) => hsl.withLightness((hsl.lightness + d).clamp(0.08, 0.62)).toColor();
    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [l(-0.16), l(0), l(0.10)],
      stops: const [0, 0.55, 1],
    );
  }
  return index.isEven
      ? const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF071C66), AppTheme.primaryBlue, Color(0xFF3B6BF0)],
          stops: [0, 0.55, 1],
        )
      : const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF9A3412), Color(0xFFE25A00), Color(0xFFFF8A2B)],
          stops: [0, 0.55, 1],
        );
}

/// The picture on a text-only ad, picked from its words: a tag for an offer,
/// a car for a ride, a wallet for cashback, a gift for a referral, a
/// megaphone for anything else.
IconData adIcon(String title, String sub) {
  final t = '$title $sub'.toLowerCase();
  bool has(List<String> w) => w.any(t.contains);
  if (has(['%', 'off', 'discount', 'offer', 'coupon', 'promo', 'save', 'छूट', 'ऑफ़र'])) return Icons.local_offer_rounded;
  if (has(['wallet', 'cashback', 'cash back', 'वॉलेट'])) return Icons.account_balance_wallet_rounded;
  if (has(['refer', 'invite', 'friend', 'gift'])) return Icons.card_giftcard_rounded;
  if (has(['parcel', 'deliver', 'courier'])) return Icons.inventory_2_rounded;
  if (has(['outstation', 'trip', 'tour', 'travel'])) return Icons.luggage_rounded;
  if (has(['ride', 'cab', 'taxi', 'auto', 'bike', 'राइड'])) return Icons.local_taxi_rounded;
  return Icons.campaign_rounded;
}

/// One ad of the home carousel.
///
/// With an image: the image full-bleed, its title over a fade at the bottom.
/// Without one (a text-only banner — "hello" on live): a designed card — the
/// ad's colour (or the brand's) as a gradient, soft rings, the title big and
/// bold, the subtitle under it, and an illustration-style badge on the right.
class HomeAdCard extends StatelessWidget {
  final String title, sub, color, imageUrl;
  final int index;
  const HomeAdCard({
    super.key,
    required this.title,
    this.sub = '',
    this.color = '',
    this.imageUrl = '',
    this.index = 0,
  });

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(RideUi.radius + 2);
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (title.isNotEmpty)
          Text(title, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: AppTheme.display(const TextStyle(
                  color: Colors.white, fontWeight: FontWeight.w800, fontSize: 19, height: 1.15, letterSpacing: -0.2))),
        if (sub.isNotEmpty) ...[
          const SizedBox(height: 5),
          Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Colors.white.withValues(alpha: 0.9), fontSize: 12.5, height: 1.3, fontWeight: FontWeight.w500)),
        ],
      ],
    );
    if (imageUrl.isNotEmpty) {
      return ClipRRect(
        borderRadius: r,
        child: Stack(fit: StackFit.expand, children: [
          Image.network(imageUrl, fit: BoxFit.cover,
              errorBuilder: (_, _, _) => DecoratedBox(decoration: BoxDecoration(gradient: adGradient(color, index)))),
          if (title.isNotEmpty || sub.isNotEmpty) ...[
            DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(
              begin: Alignment.topCenter, end: Alignment.bottomCenter,
              colors: [Colors.transparent, Colors.black.withValues(alpha: 0.65)],
            ))),
            Padding(padding: const EdgeInsets.all(16), child: Align(alignment: Alignment.bottomLeft, child: text)),
          ],
        ]),
      );
    }
    return ClipRRect(
      borderRadius: r,
      child: DecoratedBox(
        key: const ValueKey('home-ad-styled'),
        decoration: BoxDecoration(gradient: adGradient(color, index)),
        child: LayoutBuilder(builder: (context, box) {
          final badge = math.min(box.maxHeight * 0.52, 84.0);
          return Stack(children: [
            // Soft rings and a dot pattern — the "illustration" behind the badge.
            Positioned.fill(child: CustomPaint(painter: _AdBackdropPainter())),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 14, 14),
              child: Row(children: [
                Expanded(child: text),
                const SizedBox(width: 10),
                Container(
                  width: badge,
                  height: badge,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.16),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.35), width: 1.5),
                  ),
                  child: Icon(adIcon(title, sub), color: Colors.white, size: badge * 0.5),
                ),
              ]),
            ),
          ]);
        }),
      ),
    );
  }
}

class _AdBackdropPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..color = Colors.white.withValues(alpha: 0.12);
    final fill = Paint()..color = Colors.white.withValues(alpha: 0.07);
    final c = Offset(size.width * 0.86, size.height * 0.5);
    canvas.drawCircle(c, size.height * 0.62, fill);
    canvas.drawCircle(c, size.height * 0.80, ring);
    canvas.drawCircle(Offset(size.width * 0.06, size.height * 1.05), size.height * 0.38, fill);
    final dot = Paint()..color = Colors.white.withValues(alpha: 0.18);
    for (var i = 0; i < 4; i++) {
      for (var j = 0; j < 3; j++) {
        canvas.drawCircle(Offset(size.width * 0.52 + i * 9.0, 12.0 + j * 9.0), 1.4, dot);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _AdBackdropPainter old) => false;
}

/// Page dots under the carousel: the current one a pill in the brand colour.
class AdPageDots extends StatelessWidget {
  final int count, page;
  const AdPageDots({super.key, required this.count, required this.page});

  @override
  Widget build(BuildContext context) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < count; i++)
            AnimatedContainer(
              duration: const Duration(milliseconds: 250),
              width: i == page ? 18 : 6,
              height: 6,
              margin: const EdgeInsets.symmetric(horizontal: 3),
              decoration: BoxDecoration(
                color: i == page ? RideUi.accent(context) : RideUi.divider(context),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
        ],
      );
}

/// The sign-off at the very end of the home sheet: "#GoGora" big and bold in
/// the logo's blue and orange, "Made for India ❤ Crafted in Rajasthan" under
/// it, and a Rajasthan skyline — a hill fort, a domed palace, chhatris under
/// the sun — drawn in code. Nothing to tap.
class HomeFooter extends StatelessWidget {
  const HomeFooter({super.key});

  /// The logo blue for this theme (lifted on dark so it reads on navy).
  static Color blue(BuildContext c) =>
      Theme.of(c).brightness == Brightness.dark ? AppTheme.darkPrimary : AppTheme.primaryBlue;

  /// The logo orange.
  static const Color orange = AppTheme.brandOrange;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    const tag = TextStyle(fontSize: 54, fontWeight: FontWeight.w900, height: 1.0, letterSpacing: -1.6);
    final line = RideUi.body(context, size: 13.5, weight: FontWeight.w700)
        .copyWith(color: dark ? Colors.white.withValues(alpha: 0.82) : const Color(0xFF374151));
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 40, 4, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text.rich(
            TextSpan(children: [
              TextSpan(text: '#Go', style: TextStyle(color: blue(context))),
              const TextSpan(text: 'Gora', style: TextStyle(color: orange)),
            ]),
            key: const ValueKey('home-footer-tag'),
            style: AppTheme.display(tag),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 6, runSpacing: 4, children: [
          Text('Made for India'.tr, style: line),
          const Icon(Icons.favorite_rounded, size: 15, color: Color(0xFFE5484D)),
          Text('Crafted in Rajasthan'.tr, style: line),
        ]),
        const SizedBox(height: 18),
        SizedBox(
          width: double.infinity,
          height: 96,
          child: CustomPaint(
            key: const ValueKey('home-footer-skyline'),
            painter: RajasthanSkylinePainter(
              ink: blue(context).withValues(alpha: dark ? 0.34 : 0.22),
              sun: orange.withValues(alpha: dark ? 0.40 : 0.30),
              cutout: RideUi.surface(context),
            ),
          ),
        ),
      ]),
    );
  }
}

/// A simple Rajasthan skyline in one flat colour: a fort with crenellated
/// walls and domed bastions on a hill (left), a palace with a big central dome
/// (middle) and three chhatris on a platform (right), under a setting sun, on
/// a ground line. Arched windows are punched out in [cutout] (the surface
/// colour). Drawn from fractions of the size, so it fits any width.
class RajasthanSkylinePainter extends CustomPainter {
  final Color ink, sun, cutout;
  const RajasthanSkylinePainter({required this.ink, required this.sun, required this.cutout});

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    if (w <= 0 || h <= 0) return;
    // Opaque (the tint laid over the surface), so the sun sets BEHIND the
    // buildings instead of showing through them.
    final fill = Paint()..color = Color.alphaBlend(ink, cutout);
    final hole = Paint()..color = cutout;
    double x(double f) => w * f;
    double y(double f) => h * f;

    // The sun, setting behind the palace and the chhatris.
    canvas.drawCircle(Offset(x(0.745), y(0.46)), h * 0.30, Paint()..color = Color.alphaBlend(sun, cutout));

    final p = Path();
    // Ground.
    p.addRect(Rect.fromLTRB(0, y(0.93), w, h));

    // ── Hill fort (left) ──
    // The hill.
    p.moveTo(0, h);
    p.lineTo(0, y(0.78));
    p.quadraticBezierTo(x(0.04), y(0.66), x(0.10), y(0.66));
    p.lineTo(x(0.38), y(0.66));
    p.quadraticBezierTo(x(0.45), y(0.70), x(0.50), h);
    p.close();
    // Curtain wall with merlons along its top.
    p.addRect(Rect.fromLTRB(x(0.07), y(0.42), x(0.39), y(0.67)));
    const merlons = 11;
    final mw = (x(0.39) - x(0.07)) / (merlons * 2 - 1);
    for (var i = 0; i < merlons; i++) {
      final l = x(0.07) + i * 2 * mw;
      p.addRect(Rect.fromLTRB(l, y(0.36), l + mw, y(0.43)));
    }
    // Two bastions with domed pavilions.
    for (final cx in [0.09, 0.37]) {
      p.addRect(Rect.fromLTRB(x(cx - 0.03), y(0.30), x(cx + 0.03), y(0.67)));
      p.addOval(Rect.fromCenter(center: Offset(x(cx), y(0.30)), width: x(0.05), height: y(0.16)));
      p.addRect(Rect.fromLTRB(x(cx) - 0.8, y(0.14), x(cx) + 0.8, y(0.24)));
    }
    // The keep, taller, in the middle of the fort.
    p.addRect(Rect.fromLTRB(x(0.19), y(0.24), x(0.27), y(0.45)));
    p.addOval(Rect.fromCenter(center: Offset(x(0.23), y(0.24)), width: x(0.07), height: y(0.18)));
    p.addRect(Rect.fromLTRB(x(0.23) - 0.8, y(0.06), x(0.23) + 0.8, y(0.16)));

    // ── Palace with a big dome (middle) ──
    p.addRect(Rect.fromLTRB(x(0.50), y(0.60), x(0.72), y(0.94)));
    p.addRect(Rect.fromLTRB(x(0.565), y(0.42), x(0.655), y(0.62)));
    p.addOval(Rect.fromCenter(center: Offset(x(0.61), y(0.42)), width: x(0.10), height: y(0.34)));
    p.addRect(Rect.fromLTRB(x(0.61) - 0.9, y(0.12), x(0.61) + 0.9, y(0.27)));
    for (final cx in [0.525, 0.695]) {
      p.addRect(Rect.fromLTRB(x(cx - 0.018), y(0.50), x(cx + 0.018), y(0.62)));
      p.addOval(Rect.fromCenter(center: Offset(x(cx), y(0.50)), width: x(0.036), height: y(0.12)));
    }

    // ── Chhatris on a platform (right) ──
    p.addRect(Rect.fromLTRB(x(0.77), y(0.80), x(0.99), y(0.94)));
    for (final (cx, s) in [(0.80, 0.8), (0.88, 1.0), (0.96, 0.8)]) {
      final top = y(0.80 - 0.26 * s);
      // Pillars.
      for (final dx in [-0.022, 0.018]) {
        p.addRect(Rect.fromLTRB(x(cx + dx * s), top, x(cx + dx * s) + math.max(1.5, x(0.004)), y(0.80)));
      }
      // Canopy, dome, finial.
      p.addRect(Rect.fromLTRB(x(cx - 0.03 * s), top - y(0.04), x(cx + 0.03 * s), top));
      p.addOval(Rect.fromCenter(center: Offset(x(cx), top - y(0.04)), width: x(0.045 * s), height: y(0.16 * s)));
      p.addRect(Rect.fromLTRB(x(cx) - 0.7, top - y(0.04 + 0.14 * s), x(cx) + 0.7, top - y(0.08 * s)));
    }

    canvas.drawPath(p, fill);

    // Arched windows punched into the fort wall and the palace front.
    void arch(double cx, double top, double bottom, double width) {
      final r = Rect.fromLTRB(x(cx) - width / 2, top, x(cx) + width / 2, bottom);
      canvas.drawRRect(
        RRect.fromRectAndCorners(r, topLeft: Radius.circular(width / 2), topRight: Radius.circular(width / 2)),
        hole,
      );
    }
    final aw = math.max(3.0, w * 0.012);
    for (final cx in [0.13, 0.16, 0.30, 0.33]) {
      arch(cx, y(0.50), y(0.60), aw);
    }
    for (final cx in [0.53, 0.58, 0.64, 0.69]) {
      arch(cx, y(0.70), y(0.84), aw);
    }
    arch(0.61, y(0.70), y(0.94), aw * 1.6);
  }

  @override
  bool shouldRepaint(covariant RajasthanSkylinePainter old) =>
      old.ink != ink || old.sun != sun || old.cutout != cutout;
}
