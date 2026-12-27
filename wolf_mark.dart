import 'package:flutter/material.dart';

import 'theme.dart';

/// Голова волка. [awake]: 0 — глаза закрыты, 1 — открыты и светятся.
class WolfMark extends StatelessWidget {
  const WolfMark({super.key, required this.awake, this.size = 220});

  final double awake;
  final double size;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _WolfPainter(awake),
    );
  }
}

class _WolfPainter extends CustomPainter {
  _WolfPainter(this.awake);

  final double awake;

  Path _poly(List<Offset> pts) {
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (final p in pts.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    return path..close();
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 512);

    final left = _poly(const [
      Offset(150, 110), Offset(215, 205), Offset(256, 205),
      Offset(256, 430), Offset(192, 390), Offset(112, 270),
    ]);
    final right = _poly(const [
      Offset(362, 110), Offset(297, 205), Offset(256, 205),
      Offset(256, 430), Offset(320, 390), Offset(400, 270),
    ]);

    canvas.drawPath(left, Paint()..color = VolkovColors.frost);
    canvas.drawPath(
      right,
      Paint()..color = Color.lerp(VolkovColors.frost, VolkovColors.ash, 0.45)!,
    );

    // Свечение глаз.
    if (awake > 0) {
      final glow = Paint()
        ..color = VolkovColors.amber.withAlpha((110 * awake).round())
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18);
      canvas.drawCircle(const Offset(214, 280), 34, glow);
      canvas.drawCircle(const Offset(298, 280), 34, glow);
    }

    // Глаза: щель -> открытый взгляд.
    final eyeColor = Color.lerp(VolkovColors.moss, VolkovColors.amber, awake)!;
    final open = 2 + 24 * awake;
    canvas.drawPath(
      _poly([const Offset(188, 266), const Offset(238, 284), Offset(196, 268 + open)]),
      Paint()..color = eyeColor,
    );
    canvas.drawPath(
      _poly([const Offset(324, 266), const Offset(274, 284), Offset(316, 268 + open)]),
      Paint()..color = eyeColor,
    );

    // Нос.
    canvas.drawPath(
      _poly(const [Offset(236, 395), Offset(276, 395), Offset(256, 420)]),
      Paint()..color = VolkovColors.spruce,
    );
  }

  @override
  bool shouldRepaint(covariant _WolfPainter old) => old.awake != awake;
}
