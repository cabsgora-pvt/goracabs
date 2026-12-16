import 'dart:math' as math;

import 'package:flutter/material.dart';

/// "Continue with Google": a white button with the four-colour G, the look
/// Google's sign-in branding asks for.
class GoogleSignInButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final bool loading;
  final String label;
  const GoogleSignInButton({super.key, required this.onPressed, required this.label, this.loading = false});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton(
        key: const ValueKey('google-sign-in'),
        onPressed: loading ? null : onPressed,
        style: OutlinedButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: const Color(0xFF1F1F1F),
          disabledForegroundColor: const Color(0xFF1F1F1F).withValues(alpha: 0.5),
          side: const BorderSide(color: Color(0xFF747775)),
          padding: const EdgeInsets.symmetric(vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        ),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          loading
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              : const SizedBox(width: 20, height: 20, child: CustomPaint(painter: _GoogleGPainter())),
          const SizedBox(width: 12),
          Flexible(child: Text(label, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
        ]),
      ),
    );
  }
}

class _GoogleGPainter extends CustomPainter {
  const _GoogleGPainter();

  static const _blue = Color(0xFF4285F4);
  static const _green = Color(0xFF34A853);
  static const _yellow = Color(0xFFFBBC05);
  static const _red = Color(0xFFEA4335);

  @override
  void paint(Canvas canvas, Size size) {
    final s = math.min(size.width, size.height);
    final stroke = s * 0.2;
    final c = Offset(size.width / 2, size.height / 2);
    final r = s / 2 - stroke / 2;
    final rect = Rect.fromCircle(center: c, radius: r);
    Paint p(Color col) => Paint()
      ..color = col
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.butt;
    double rad(double deg) => deg * math.pi / 180;
    // Angles clockwise from 3 o'clock; the opening is at the upper right.
    canvas.drawArc(rect, rad(0), rad(45), false, p(_blue));
    canvas.drawArc(rect, rad(45), rad(90), false, p(_green));
    canvas.drawArc(rect, rad(135), rad(75), false, p(_yellow));
    canvas.drawArc(rect, rad(210), rad(105), false, p(_red));
    // The bar of the G, from the centre to the right edge.
    canvas.drawRect(Rect.fromLTRB(c.dx, c.dy - stroke / 2, c.dx + s / 2, c.dy + stroke / 2), Paint()..color = _blue);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
