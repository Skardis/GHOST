import 'package:flutter/material.dart';

/// Crisp monochrome GHOST geometric mark (ghost silhouette + keyhole cutout).
class GhostLogoMark extends StatelessWidget {
  const GhostLogoMark({
    super.key,
    this.size = 24,
    this.color = const Color(0xFFFAFAFA),
  });

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _GhostLogoPainter(color: color),
    );
  }
}

class _GhostLogoPainter extends CustomPainter {
  const _GhostLogoPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide / 512.0;
    canvas.save();
    canvas.scale(s, s);

    final body = Path()
      ..moveTo(256, 64)
      ..cubicTo(160, 64, 100, 128, 100, 224)
      ..lineTo(100, 412)
      ..cubicTo(100, 432, 122, 442, 138, 426)
      ..lineTo(176, 388)
      ..cubicTo(186, 378, 200, 378, 210, 388)
      ..lineTo(242, 420)
      ..cubicTo(250, 428, 262, 428, 270, 420)
      ..lineTo(302, 388)
      ..cubicTo(312, 378, 326, 378, 336, 388)
      ..lineTo(374, 426)
      ..cubicTo(390, 442, 412, 432, 412, 412)
      ..lineTo(412, 224)
      ..cubicTo(412, 128, 352, 64, 256, 64)
      ..close();

    final leftEye = RRect.fromLTRBR(184, 174, 222, 228, const Radius.circular(19));
    final rightEye = RRect.fromLTRBR(290, 174, 328, 228, const Radius.circular(19));
    final keyholeTop = Rect.fromCircle(center: const Offset(256, 286), radius: 24);
    final keyholeSlot = RRect.fromLTRBR(244, 296, 268, 346, const Radius.circular(6));

    final cutouts = Path()
      ..addRRect(leftEye)
      ..addRRect(rightEye)
      ..addOval(keyholeTop)
      ..addRRect(keyholeSlot);

    final finalPath = Path.combine(PathOperation.difference, body, cutouts);
    canvas.drawPath(finalPath, Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _GhostLogoPainter oldDelegate) =>
      oldDelegate.color != color;
}
