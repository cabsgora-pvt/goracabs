import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../../core/constants/app_colors.dart';
import '../../registration/widgets/reg_motion.dart';
import '../../../l10n/l10n.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Login / OTP artwork, drawn in code in the Gora colours (royal blue, orange,
// deep navy) — no artwork files, nothing licensed. Drawn for the dark-blue
// registration hero (RegHeroBackground), so it reads the same in light and
// dark mode.
// ─────────────────────────────────────────────────────────────────────────────

/// A stylised Gora cab driving along a road in front of a city skyline at
/// dusk. The cab rolls in once when the screen opens (not with reduced
/// motion).
class CaptainHeroArt extends StatelessWidget {
  final double height;
  const CaptainHeroArt({super.key, this.height = 150});

  @override
  Widget build(BuildContext context) {
    final reduce = regReduceMotion(context);
    return Semantics(
      image: true,
      label: 'A Gora cab on a city road'.tr,
      child: ExcludeSemantics(
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: reduce ? 1 : 0, end: 1),
          duration: reduce ? Duration.zero : const Duration(milliseconds: 1100),
          curve: Curves.easeOutCubic,
          builder: (context, t, _) => SizedBox(
            key: const ValueKey('captain_hero_art'),
            height: height,
            width: double.infinity,
            child: CustomPaint(painter: CaptainHeroPainter(drive: t)),
          ),
        ),
      ),
    );
  }
}

/// Paints [CaptainHeroArt]. [drive] 0 → 1 rolls the cab in from the left.
class CaptainHeroPainter extends CustomPainter {
  final double drive;
  const CaptainHeroPainter({this.drive = 1});

  static const _navy = Color(0xFF050E3A);
  static const _cabWhite = Color(0xFFF7F9FF);
  static const _glass = Color(0xFF16307F);
  static const _amber = Color(0xFFFFC46B);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    if (w <= 0 || h <= 0) return;
    final roadTop = h * 0.70;

    // Evening glow behind the city.
    final sun = Offset(w * 0.80, h * 0.30);
    canvas.drawCircle(sun, h * 0.30, Paint()
      ..shader = RadialGradient(colors: [
        AppColors.accent.withValues(alpha: 0.45),
        AppColors.accent.withValues(alpha: 0.0),
      ]).createShader(Rect.fromCircle(center: sun, radius: h * 0.30)));
    canvas.drawCircle(sun, h * 0.11, Paint()..color = const Color(0xFFFFA24D));

    // A few stars.
    final star = Paint()..color = Colors.white.withValues(alpha: 0.55);
    for (final (fx, fy, r) in const [(0.08, 0.10, 1.4), (0.22, 0.24, 1.0), (0.36, 0.06, 1.2), (0.55, 0.16, 1.0), (0.64, 0.05, 1.4)]) {
      canvas.drawCircle(Offset(w * fx, h * fy), r, star);
    }

    // Far skyline: soft, light.
    _skyline(canvas, w, roadTop, h,
        const [0.10, 0.18, 0.13, 0.26, 0.16, 0.22, 0.12, 0.30, 0.17, 0.21, 0.14, 0.24],
        Colors.white.withValues(alpha: 0.10), null);
    // Near skyline: deep navy with lit windows.
    _skyline(canvas, w, roadTop, h,
        const [0.20, 0.34, 0.26, 0.44, 0.30, 0.22, 0.38, 0.28, 0.40, 0.24],
        _navy.withValues(alpha: 0.72), _amber.withValues(alpha: 0.55), offset: 0.04);

    // The road, with its kerb line and lane dashes.
    final road = Rect.fromLTWH(0, roadTop, w, h - roadTop);
    canvas.drawRect(road, Paint()..color = _navy);
    canvas.drawRect(Rect.fromLTWH(0, roadTop, w, 2.5), Paint()..color = Colors.white.withValues(alpha: 0.35));
    final dash = Paint()
      ..color = Colors.white.withValues(alpha: 0.70)
      ..strokeWidth = math.max(2.0, h * 0.018)
      ..strokeCap = StrokeCap.round;
    final laneY = roadTop + (h - roadTop) * 0.62;
    final step = math.max(28.0, w / 9);
    for (var x = -step * (1 - drive); x < w; x += step) {
      canvas.drawLine(Offset(x, laneY), Offset(x + step * 0.45, laneY), dash);
    }

    // The pickup pin, ahead on the right.
    _pin(canvas, Offset(w * 0.90, roadTop - h * 0.02), h * 0.16);

    // The cab.
    final cw = (w * 0.44).clamp(110.0, 230.0);
    final ch = cw * 0.36;
    final finalX = (w - cw) * 0.38;
    final x = -cw + (finalX + cw) * drive;
    final y = roadTop + (h - roadTop) * 0.62 - ch * 0.88;
    _speedLines(canvas, x, y, cw, ch);
    _cab(canvas, Offset(x, y), cw, ch);
  }

  void _skyline(Canvas canvas, double w, double base, double h, List<double> heights, Color fill, Color? windows,
      {double offset = 0}) {
    final n = heights.length;
    final bw = w / n;
    final body = Paint()..color = fill;
    final lit = windows == null ? null : (Paint()..color = windows);
    for (var i = 0; i < n; i++) {
      final bh = h * heights[i] * 1.25;
      final left = i * bw + bw * offset;
      final r = Rect.fromLTWH(left + bw * 0.06, base - bh, bw * 0.88, bh);
      canvas.drawRRect(RRect.fromRectAndCorners(r, topLeft: const Radius.circular(2), topRight: const Radius.circular(2)), body);
      if (lit == null) continue;
      // A grid of windows, every other one lit (deterministic).
      final ww = math.max(2.0, bw * 0.14), wh = math.max(2.0, h * 0.022);
      var k = i;
      for (var wy = r.top + wh * 1.6; wy < base - wh * 2; wy += wh * 2.6) {
        for (var wx = r.left + ww; wx < r.right - ww * 1.5; wx += ww * 2.2) {
          if ((k++ % 3) != 0) canvas.drawRect(Rect.fromLTWH(wx, wy, ww, wh), lit);
        }
      }
    }
  }

  void _pin(Canvas canvas, Offset tip, double s) {
    final head = Offset(tip.dx, tip.dy - s * 0.72);
    canvas.drawOval(Rect.fromCenter(center: tip, width: s * 0.55, height: s * 0.14),
        Paint()..color = Colors.black.withValues(alpha: 0.25));
    final p = Path()
      ..moveTo(tip.dx, tip.dy)
      ..quadraticBezierTo(head.dx - s * 0.42, head.dy + s * 0.12, head.dx - s * 0.32, head.dy - s * 0.02)
      ..arcToPoint(Offset(head.dx + s * 0.32, head.dy - s * 0.02), radius: Radius.circular(s * 0.33))
      ..quadraticBezierTo(head.dx + s * 0.42, head.dy + s * 0.12, tip.dx, tip.dy)
      ..close();
    canvas.drawPath(p, Paint()..color = AppColors.accent);
    canvas.drawCircle(Offset(head.dx, head.dy - s * 0.03), s * 0.13, Paint()..color = Colors.white);
  }

  void _speedLines(Canvas canvas, double x, double y, double cw, double ch) {
    final p = Paint()
      ..color = Colors.white.withValues(alpha: 0.28 * drive)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (final (dy, len) in [(0.35, 0.30), (0.55, 0.45), (0.72, 0.22)]) {
      final yy = y + ch * dy;
      canvas.drawLine(Offset(x - cw * (len + 0.06), yy), Offset(x - cw * 0.06, yy), p);
    }
  }

  void _cab(Canvas canvas, Offset o, double cw, double ch) {
    final x = o.dx, y = o.dy;
    // Ground shadow.
    canvas.drawOval(Rect.fromLTWH(x + cw * 0.04, y + ch * 0.86, cw * 0.92, ch * 0.16),
        Paint()..color = Colors.black.withValues(alpha: 0.35));

    // Headlight beam, ahead of the cab.
    final beam = Path()
      ..moveTo(x + cw * 0.97, y + ch * 0.50)
      ..lineTo(x + cw * 1.45, y + ch * 0.36)
      ..lineTo(x + cw * 1.45, y + ch * 0.82)
      ..close();
    canvas.drawPath(beam, Paint()
      ..shader = LinearGradient(colors: [_amber.withValues(alpha: 0.55), _amber.withValues(alpha: 0.0)])
          .createShader(Rect.fromLTWH(x + cw * 0.97, y + ch * 0.36, cw * 0.48, ch * 0.46)));

    // Cabin (roof and pillars).
    final cabin = Path()
      ..moveTo(x + cw * 0.18, y + ch * 0.44)
      ..lineTo(x + cw * 0.31, y + ch * 0.10)
      ..quadraticBezierTo(x + cw * 0.33, y + ch * 0.04, x + cw * 0.40, y + ch * 0.04)
      ..lineTo(x + cw * 0.64, y + ch * 0.04)
      ..quadraticBezierTo(x + cw * 0.70, y + ch * 0.04, x + cw * 0.74, y + ch * 0.12)
      ..lineTo(x + cw * 0.86, y + ch * 0.44)
      ..close();
    canvas.drawPath(cabin, Paint()..color = _cabWhite);

    // Windows.
    final glass = Paint()
      ..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [
        const Color(0xFF3B63E0), _glass,
      ]).createShader(Rect.fromLTWH(x, y, cw, ch * 0.44));
    canvas.drawPath(Path()
      ..moveTo(x + cw * 0.25, y + ch * 0.42)
      ..lineTo(x + cw * 0.34, y + ch * 0.14)
      ..lineTo(x + cw * 0.505, y + ch * 0.14)
      ..lineTo(x + cw * 0.505, y + ch * 0.42)
      ..close(), glass);
    canvas.drawPath(Path()
      ..moveTo(x + cw * 0.535, y + ch * 0.42)
      ..lineTo(x + cw * 0.535, y + ch * 0.14)
      ..lineTo(x + cw * 0.68, y + ch * 0.14)
      ..lineTo(x + cw * 0.78, y + ch * 0.42)
      ..close(), glass);

    // Roof sign (the taxi light).
    canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x + cw * 0.44, y - ch * 0.08, cw * 0.14, ch * 0.12), Radius.circular(ch * 0.04)),
        Paint()..color = AppColors.accent);

    // Body.
    final body = RRect.fromRectAndCorners(
      Rect.fromLTWH(x, y + ch * 0.40, cw, ch * 0.40),
      topLeft: Radius.circular(ch * 0.16),
      topRight: Radius.circular(ch * 0.22),
      bottomLeft: Radius.circular(ch * 0.10),
      bottomRight: Radius.circular(ch * 0.10),
    );
    canvas.drawRRect(body, Paint()..color = _cabWhite);
    // Brand stripe along the side.
    canvas.save();
    canvas.clipRRect(body);
    canvas.drawRect(Rect.fromLTWH(x, y + ch * 0.56, cw, ch * 0.08), Paint()..color = AppColors.accent);
    canvas.drawRect(Rect.fromLTWH(x, y + ch * 0.64, cw, ch * 0.03), Paint()..color = AppColors.primary);
    canvas.restore();
    // Door line and handle.
    final line = Paint()
      ..color = const Color(0xFFB9C3DA)
      ..strokeWidth = 1.2;
    canvas.drawLine(Offset(x + cw * 0.52, y + ch * 0.42), Offset(x + cw * 0.52, y + ch * 0.76), line);
    canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x + cw * 0.56, y + ch * 0.47, cw * 0.06, ch * 0.03), const Radius.circular(2)),
        Paint()..color = const Color(0xFF9AA6C0));
    // Headlight and tail light.
    canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x + cw * 0.93, y + ch * 0.47, cw * 0.06, ch * 0.08), Radius.circular(ch * 0.03)),
        Paint()..color = _amber);
    canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x + cw * 0.005, y + ch * 0.46, cw * 0.035, ch * 0.09), Radius.circular(ch * 0.02)),
        Paint()..color = const Color(0xFFE53935));

    // Wheels.
    for (final fx in const [0.23, 0.77]) {
      final c = Offset(x + cw * fx, y + ch * 0.80);
      canvas.drawCircle(c, ch * 0.18, Paint()..color = const Color(0xFF0B1020));
      canvas.drawCircle(c, ch * 0.09, Paint()..color = const Color(0xFFCBD3E4));
      canvas.drawCircle(c, ch * 0.035, Paint()..color = const Color(0xFF4B5563));
    }
  }

  @override
  bool shouldRepaint(CaptainHeroPainter old) => old.drive != drive;
}

/// The OTP screen's artwork: a phone with a message bubble of six dots and a
/// green check — "the code is on its way".
class OtpHeroArt extends StatelessWidget {
  final double size;
  const OtpHeroArt({super.key, this.size = 92});

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: SizedBox(
          key: const ValueKey('otp_hero_art'),
          width: size,
          height: size,
          child: const CustomPaint(painter: OtpHeroPainter()),
        ),
      );
}

class OtpHeroPainter extends CustomPainter {
  const OtpHeroPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final s = math.min(size.width, size.height);
    if (s <= 0) return;
    // Soft halo.
    final c = Offset(size.width / 2, size.height / 2);
    canvas.drawCircle(c, s * 0.48, Paint()..color = Colors.white.withValues(alpha: 0.08));

    // The phone.
    final phone = RRect.fromRectAndRadius(
        Rect.fromCenter(center: c.translate(-s * 0.08, s * 0.02), width: s * 0.44, height: s * 0.74), Radius.circular(s * 0.08));
    canvas.drawRRect(phone, Paint()..color = const Color(0xFF050E3A));
    canvas.drawRRect(phone.deflate(s * 0.03), Paint()..color = Colors.white.withValues(alpha: 0.92));
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromCenter(center: Offset(phone.center.dx, phone.top + s * 0.06), width: s * 0.12, height: s * 0.025),
            const Radius.circular(4)),
        Paint()..color = const Color(0xFF050E3A));

    // The message bubble with six dots.
    final bubble = RRect.fromRectAndRadius(
        Rect.fromLTWH(c.dx - s * 0.12, c.dy - s * 0.20, s * 0.56, s * 0.24), Radius.circular(s * 0.07));
    canvas.drawRRect(bubble.shift(Offset(0, s * 0.02)), Paint()..color = Colors.black.withValues(alpha: 0.18));
    canvas.drawRRect(bubble, Paint()..color = AppColors.accent);
    final tail = Path()
      ..moveTo(bubble.left + s * 0.08, bubble.bottom - 1)
      ..lineTo(bubble.left + s * 0.04, bubble.bottom + s * 0.07)
      ..lineTo(bubble.left + s * 0.16, bubble.bottom - 1)
      ..close();
    canvas.drawPath(tail, Paint()..color = AppColors.accent);
    final dot = Paint()..color = Colors.white;
    for (var i = 0; i < 6; i++) {
      canvas.drawCircle(Offset(bubble.left + s * 0.075 + i * s * 0.082, bubble.center.dy), s * 0.024, dot);
    }

    // The check badge.
    final b = Offset(c.dx + s * 0.22, c.dy + s * 0.26);
    canvas.drawCircle(b, s * 0.13, Paint()..color = Colors.white);
    canvas.drawCircle(b, s * 0.105, Paint()..color = const Color(0xFF16A34A));
    final tick = Path()
      ..moveTo(b.dx - s * 0.05, b.dy)
      ..lineTo(b.dx - s * 0.012, b.dy + s * 0.04)
      ..lineTo(b.dx + s * 0.055, b.dy - s * 0.04);
    canvas.drawPath(tick, Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.03
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round);
  }

  @override
  bool shouldRepaint(OtpHeroPainter old) => false;
}

/// One of the login screen's promises — an icon in a tinted disc and a short
/// line — on the dark hero.
class AuthTrustPill extends StatelessWidget {
  final IconData icon;
  final String label;
  const AuthTrustPill({super.key, required this.icon, required this.label});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.fromLTRB(6, 5, 11, 5),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(shape: BoxShape.circle, color: AppColors.accent.withValues(alpha: 0.95)),
            child: Icon(icon, size: 13, color: Colors.white),
          ),
          const SizedBox(width: 7),
          Flexible(
            child: Text(label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w700, height: 1.2)),
          ),
        ]),
      );
}
