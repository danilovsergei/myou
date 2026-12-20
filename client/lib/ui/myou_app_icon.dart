import 'package:flutter/material.dart';

/// Vector-painted Myou clapper player icon (#28 Red Clapper Player) used inside the app UI.
class MyouAppIcon extends StatelessWidget {
  final double size;
  final double? borderRadius;

  const MyouAppIcon({
    super.key,
    this.size = 30,
    this.borderRadius,
  });

  @override
  Widget build(BuildContext context) {
    final radius = borderRadius ?? (size * (7.0 / 30.0));
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: CustomPaint(
          painter: _MyouClapperIconPainter(),
        ),
      ),
    );
  }
}

class _MyouClapperIconPainter extends CustomPainter {
  static const List<List<Offset>> _stripes = [
    [Offset(132, 106), Offset(176, 106), Offset(144, 178), Offset(100, 178)],
    [Offset(224, 106), Offset(268, 106), Offset(236, 178), Offset(192, 178)],
    [Offset(316, 106), Offset(360, 106), Offset(328, 178), Offset(284, 178)],
  ];

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 512.0, size.height / 512.0);

    // Background square
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 512, 512),
      Paint()..color = const Color(0xFF140C0F),
    );

    final cardRRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(76, 106, 360, 300),
      const Radius.circular(40),
    );

    canvas.save();
    canvas.clipRRect(cardRRect);

    // Card interior, clapper header bar, and diagonal stripes
    canvas.drawRect(
      const Rect.fromLTWH(76, 106, 360, 300),
      Paint()..color = const Color(0xFF22181C),
    );
    canvas.drawRect(
      const Rect.fromLTWH(76, 106, 360, 72),
      Paint()..color = const Color(0xFFD90429),
    );

    final stripePaint = Paint()..color = const Color(0xFFFFD6DE);
    for (final pts in _stripes) {
      final path = Path()..addPolygon(pts, true);
      canvas.drawPath(path, stripePaint);
    }

    // Centered rounded play glyph (SVG: M214 224 c0-13 15-21 26-14 l90 58 c10 6 10 22 0 28 l-90 58 c-11 7-26-1-26-14 V224 z)
    final playPath = Path()
      ..moveTo(214, 224)
      ..relativeCubicTo(0, -13, 15, -21, 26, -14)
      ..relativeLineTo(90, 58)
      ..relativeCubicTo(10, 6, 10, 22, 0, 28)
      ..relativeLineTo(-90, 58)
      ..relativeCubicTo(-11, 7, -26, -1, -26, -14)
      ..close();
    canvas.drawPath(playPath, Paint()..color = const Color(0xFFF8FAFC));

    canvas.restore();

    // Outer crimson frame drawn last cleanly on top
    canvas.drawRRect(
      cardRRect,
      Paint()
        ..color = const Color(0xFFFF2A4B)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 10,
    );

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MyouClapperIconPainter oldDelegate) => false;
}
