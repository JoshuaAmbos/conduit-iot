import 'package:flutter/material.dart';

class WaterLevelBasinCard extends StatelessWidget {
  final double waterLevelCm;
  final double fillPercent;
  final Color statusColor;
  final bool isDraining;
  final bool isObstructed;
  final bool hasData;

  const WaterLevelBasinCard({
    super.key,
    required this.waterLevelCm,
    required this.fillPercent,
    required this.statusColor,
    required this.isDraining,
    required this.isObstructed,
    required this.hasData,
  });

  @override
  Widget build(BuildContext context) {
    final double clampedCm = hasData ? waterLevelCm.clamp(0.0, 10.0) : 0.0;
    final double pct =
        hasData ? ((clampedCm / 10.0) * 100.0).clamp(0.0, 100.0) : 0.0;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                const Expanded(
                  child: Text(
                    'Water Level',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF94A3B8),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  hasData ? '${pct.toStringAsFixed(0)}%' : '--%',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: hasData ? statusColor : const Color(0xFF64748B),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              hasData ? '${clampedCm.toStringAsFixed(1)} cm' : '--.- cm',
              style: const TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w700,
                color: Color(0xFFE2E8F0),
                letterSpacing: -0.5,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              height: 180,
              width: double.infinity,
              child: CustomPaint(
                painter: _BasinLevelPainter(
                  fillRatio: (clampedCm / 10.0).clamp(0.0, 1.0),
                  fillColor: hasData ? statusColor : const Color(0xFF475569),
                  isDraining: hasData && isDraining,
                  isObstructed: hasData && isObstructed,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BasinLevelPainter extends CustomPainter {
  final double fillRatio;
  final Color fillColor;
  final bool isDraining;
  final bool isObstructed;

  const _BasinLevelPainter({
    required this.fillRatio,
    required this.fillColor,
    required this.isDraining,
    required this.isObstructed,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const double leftTickPad = 48;
    const double pipeWidth = 54;
    const double topPad = 8;
    const double bottomPad = 8;

    const double tankLeft = leftTickPad;
    final double tankRight = size.width - pipeWidth;
    const double tankTop = topPad;
    final double tankBottom = size.height - bottomPad;
    final double tankHeight = tankBottom - tankTop;

    final double pipeBottom = tankBottom - tankHeight * 0.12;
    final double pipeTop = tankBottom - tankHeight * 0.34;
    final double pipeEnd = size.width - 4;

    // Flat basin & output pipe interior
    final Rect tankRect = Rect.fromLTRB(tankLeft, tankTop, tankRight, tankBottom);
    canvas.drawRect(
      tankRect,
      Paint()..color = const Color(0xFF111720),
    );
    canvas.drawRect(
      Rect.fromLTRB(tankRight, pipeTop, pipeEnd, pipeBottom),
      Paint()..color = const Color(0xFF111720),
    );

    // Threshold tick lines (4 cm = 0.4, 8 cm = 0.8) inside tank behind water
    for (final double ratio in const [0.4, 0.8]) {
      final double y = tankBottom - tankHeight * ratio;
      _drawDashedLine(
        canvas,
        tankLeft + 1,
        tankRight - 1,
        y,
        const Color(0xFF263040),
      );
    }

    // Flat water fill (0 to 10 cm)
    if (fillRatio > 0.005) {
      final double waterTop = tankBottom - tankHeight * fillRatio;
      final Rect waterRect = Rect.fromLTRB(
        tankLeft + 1,
        waterTop,
        tankRight - 1,
        tankBottom - 1,
      );
      canvas.drawRect(
        waterRect,
        Paint()..color = fillColor.withValues(alpha: 0.2),
      );
      canvas.drawLine(
        Offset(tankLeft + 1, waterTop),
        Offset(tankRight - 1, waterTop),
        Paint()
          ..color = fillColor
          ..strokeWidth = 2.0,
      );
    }

    // Open-top 10 cm basin walls + output pipe on the right
    final Paint wallPaint = Paint()
      ..color = const Color(0xFF475569)
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.square
      ..strokeJoin = StrokeJoin.miter
      ..style = PaintingStyle.stroke;

    final Path leftBottomPipe = Path()
      ..moveTo(tankLeft, tankTop)
      ..lineTo(tankLeft, tankBottom)
      ..lineTo(tankRight, tankBottom)
      ..lineTo(tankRight, pipeBottom)
      ..lineTo(pipeEnd, pipeBottom);
    canvas.drawPath(leftBottomPipe, wallPaint);

    final Path rightUpperPipe = Path()
      ..moveTo(tankRight, tankTop)
      ..lineTo(tankRight, pipeTop)
      ..lineTo(pipeEnd, pipeTop);
    canvas.drawPath(rightUpperPipe, wallPaint);

    // Output pipe state cue (obstruction block or draining flow arrows)
    if (isObstructed) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(
            tankRight + 10,
            pipeTop + 4,
            tankRight + 22,
            pipeBottom - 4,
          ),
          const Radius.circular(2),
        ),
        Paint()..color = fillColor,
      );
    } else if (isDraining) {
      final double midY = (pipeTop + pipeBottom) / 2;
      final Paint arrowPaint = Paint()
        ..color = fillColor
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      for (final double x in [tankRight + 15, tankRight + 32]) {
        final Path arrow = Path()
          ..moveTo(x - 5, midY)
          ..lineTo(x + 4, midY)
          ..moveTo(x, midY - 4)
          ..lineTo(x + 4, midY)
          ..lineTo(x, midY + 4);
        canvas.drawPath(arrow, arrowPaint);
      }
    }

    // Clean tick marks & labels at 0, 4, 8, 10 cm on the left
    const List<(double, String)> ticks = [
      (1.0, '10 cm'),
      (0.8, '8 cm'),
      (0.4, '4 cm'),
      (0.0, '0 cm'),
    ];

    final Paint tickPaint = Paint()
      ..color = const Color(0xFF475569)
      ..strokeWidth = 1.2;

    for (final (double ratio, String label) in ticks) {
      final double y = tankBottom - tankHeight * ratio;
      canvas.drawLine(
        Offset(tankLeft - 6, y),
        Offset(tankLeft, y),
        tickPaint,
      );
      final TextPainter tp = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w500,
            color: Color(0xFF94A3B8),
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(tankLeft - 10 - tp.width, y - tp.height / 2));
    }
  }

  void _drawDashedLine(
    Canvas canvas,
    double startX,
    double endX,
    double y,
    Color color,
  ) {
    final Paint p = Paint()
      ..color = color
      ..strokeWidth = 1.0;
    for (double x = startX; x < endX; x += 8) {
      final double segEnd = (x + 4 < endX) ? x + 4 : endX;
      canvas.drawLine(Offset(x, y), Offset(segEnd, y), p);
    }
  }

  @override
  bool shouldRepaint(covariant _BasinLevelPainter oldDelegate) {
    return oldDelegate.fillRatio != fillRatio ||
        oldDelegate.fillColor != fillColor ||
        oldDelegate.isDraining != isDraining ||
        oldDelegate.isObstructed != isObstructed;
  }
}
