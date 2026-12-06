import 'package:flutter/material.dart';

import '../models/telemetry.dart';

class CatchBasinDiagramCard extends StatefulWidget {
  final HydraulicState state;
  final double waterDepthCm;
  final double? distanceCm;
  final double flowLmin;
  final CalibrationConfig config;
  final bool blindZone;

  const CatchBasinDiagramCard({
    super.key,
    required this.state,
    required this.waterDepthCm,
    required this.distanceCm,
    required this.flowLmin,
    required this.config,
    required this.blindZone,
  });

  @override
  State<CatchBasinDiagramCard> createState() => _CatchBasinDiagramCardState();
}

class _CatchBasinDiagramCardState extends State<CatchBasinDiagramCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    );
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant CatchBasinDiagramCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    final bool isAlert = widget.state == HydraulicState.checkingSurcharge ||
        widget.state == HydraulicState.blockageWarning ||
        widget.state == HydraulicState.criticalNearOverflow;
    if (isAlert) {
      if (!_pulseController.isAnimating) {
        _pulseController.repeat(reverse: true);
      }
    } else {
      _pulseController.stop();
      _pulseController.value = 1.0;
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  Color _stateColor() {
    return switch (widget.state) {
      HydraulicState.dryIdle => const Color(0xFF10B981),
      HydraulicState.activeRunoff => const Color(0xFF38BDF8),
      HydraulicState.checkingSurcharge => const Color(0xFFF59E0B),
      HydraulicState.blockageWarning => const Color(0xFFF97316),
      HydraulicState.criticalNearOverflow => const Color(0xFFEF4444),
    };
  }

  String _stateBadge() {
    return switch (widget.state) {
      HydraulicState.dryIdle => 'CLEAR',
      HydraulicState.activeRunoff => 'DRAINING',
      HydraulicState.checkingSurcharge => 'CHECKING',
      HydraulicState.blockageWarning => 'OBSTRUCTED',
      HydraulicState.criticalNearOverflow => 'NEAR OVERFLOW',
    };
  }

  @override
  Widget build(BuildContext context) {
    final bool isAlert = widget.state == HydraulicState.checkingSurcharge ||
        widget.state == HydraulicState.blockageWarning ||
        widget.state == HydraulicState.criticalNearOverflow;
    final Color baseColor = _stateColor();
    final double maxWater =
        widget.config.maxWaterLevelCm > 0 ? widget.config.maxWaterLevelCm : 10.0;
    final double sensorHeight = widget.config.containerHeightCm > 0
        ? widget.config.containerHeightCm
        : 20.0;
    final double fillRatio = (widget.waterDepthCm / maxWater).clamp(0.0, 1.0);
    final double headroomCm =
        (maxWater - widget.waterDepthCm).clamp(0.0, maxWater);
    final bool isDraining = widget.flowLmin >= widget.config.minFlowLmin &&
        widget.state != HydraulicState.blockageWarning &&
        widget.state != HydraulicState.criticalNearOverflow;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Catch Basin Cross-Section',
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: baseColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: baseColor.withValues(alpha: 0.35)),
                  ),
                  child: Text(
                    _stateBadge(),
                    style: TextStyle(
                      color: baseColor,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF0A0F1A),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
              ),
              child: AnimatedBuilder(
                animation: _pulseController,
                builder: (context, _) {
                  final double pulse = isAlert
                      ? (0.55 + 0.45 * _pulseController.value)
                      : 1.0;
                  return SizedBox(
                    height: 255,
                    width: double.infinity,
                    child: CustomPaint(
                      painter: _CatchBasinPainter(
                        waterColor: baseColor.withValues(alpha: pulse),
                        fillRatio: fillRatio,
                        blockageRatio:
                            (widget.config.blockageDepthCm / maxWater)
                                .clamp(0.0, 1.0),
                        surchargeRatio:
                            (widget.config.surchargeDepthCm / maxWater)
                                .clamp(0.0, 1.0),
                        blindZoneRatio:
                            (widget.config.minValidDistCm / maxWater)
                                .clamp(0.0, 0.5),
                        isObstructed: widget.state ==
                                HydraulicState.blockageWarning ||
                            widget.state == HydraulicState.criticalNearOverflow,
                        isDraining: isDraining,
                        blindZone: widget.blindZone,
                        distanceLabel: widget.distanceCm != null
                            ? '${widget.distanceCm!.toStringAsFixed(1)} cm'
                            : null,
                        depthLabel:
                            '${widget.waterDepthCm.toStringAsFixed(1)} cm',
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _MiniStat(
                    label: 'Sensor Mount',
                    value: '${sensorHeight.toStringAsFixed(1)} cm',
                    color: Colors.white70,
                  ),
                ),
                Expanded(
                  child: _MiniStat(
                    label: 'Filtered Dist',
                    value: widget.distanceCm != null
                        ? '${widget.distanceCm!.toStringAsFixed(1)} cm'
                        : '--.- cm',
                    color: widget.blindZone
                        ? const Color(0xFFF59E0B)
                        : const Color(0xFF38BDF8),
                  ),
                ),
                Expanded(
                  child: _MiniStat(
                    label: 'Headroom',
                    value: '${headroomCm.toStringAsFixed(1)} cm',
                    color: headroomCm <= (maxWater * 0.2)
                        ? const Color(0xFFEF4444)
                        : const Color(0xFF10B981),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _MiniStat({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            color: Colors.white.withValues(alpha: 0.45),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: color,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _CatchBasinPainter extends CustomPainter {
  final Color waterColor;
  final double fillRatio;
  final double blockageRatio;
  final double surchargeRatio;
  final double blindZoneRatio;
  final bool isObstructed;
  final bool isDraining;
  final bool blindZone;
  final String? distanceLabel;
  final String depthLabel;

  const _CatchBasinPainter({
    required this.waterColor,
    required this.fillRatio,
    required this.blockageRatio,
    required this.surchargeRatio,
    required this.blindZoneRatio,
    required this.isObstructed,
    required this.isDraining,
    required this.blindZone,
    required this.distanceLabel,
    required this.depthLabel,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const double sensorY = 20;
    const double basinLeft = 40;
    final double basinRight = size.width - 76;
    const double basinTop = 44;
    final double basinBottom = size.height - 14;
    final double basinHeight = basinBottom - basinTop;
    final double sensorCenterX = (basinLeft + basinRight) / 2;

    final Rect basinBg = Rect.fromLTRB(
      basinLeft,
      basinTop,
      basinRight,
      basinBottom,
    );
    canvas.drawRect(
      basinBg,
      Paint()..color = Colors.white.withValues(alpha: 0.02),
    );

    if (blindZoneRatio > 0) {
      final double blindBottom = basinTop + basinHeight * blindZoneRatio;
      canvas.drawRect(
        Rect.fromLTRB(basinLeft, basinTop, basinRight, blindBottom),
        Paint()..color = const Color(0xFFF59E0B).withValues(alpha: 0.07),
      );
    }

    final Color sensorColor =
        blindZone ? const Color(0xFFF59E0B) : const Color(0xFF38BDF8);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(sensorCenterX, sensorY),
          width: 54,
          height: 16,
        ),
        const Radius.circular(4),
      ),
      Paint()..color = sensorColor,
    );
    canvas.drawCircle(
      Offset(sensorCenterX - 12, sensorY + 4),
      4,
      Paint()..color = const Color(0xFF0A0F1A),
    );
    canvas.drawCircle(
      Offset(sensorCenterX + 12, sensorY + 4),
      4,
      Paint()..color = const Color(0xFF0A0F1A),
    );

    final double waterTop = basinBottom - basinHeight * fillRatio;
    if (fillRatio > 0.005) {
      final Rect waterRect = Rect.fromLTRB(
        basinLeft + 2,
        waterTop,
        basinRight - 2,
        basinBottom - 2,
      );
      canvas.drawRect(
        waterRect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              waterColor.withValues(alpha: 0.4),
              waterColor.withValues(alpha: 0.14),
            ],
          ).createShader(waterRect),
      );
      canvas.drawLine(
        Offset(basinLeft + 2, waterTop),
        Offset(basinRight - 2, waterTop),
        Paint()
          ..color = waterColor
          ..strokeWidth = 2.0,
      );
    }

    final Paint pingPaint = Paint()
      ..color = sensorColor.withValues(alpha: 0.5)
      ..strokeWidth = 1.4;
    for (double y = sensorY + 12; y < waterTop - 4; y += 8) {
      canvas.drawLine(
        Offset(sensorCenterX, y),
        Offset(sensorCenterX, y + 4),
        pingPaint,
      );
    }

    if (distanceLabel != null && waterTop - basinTop > 22) {
      final TextPainter distTp = TextPainter(
        text: TextSpan(
          text: distanceLabel,
          style: TextStyle(
            color: sensorColor.withValues(alpha: 0.85),
            fontSize: 10,
            fontWeight: FontWeight.w600,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      distTp.paint(
        canvas,
        Offset(sensorCenterX + 8, (basinTop + waterTop) / 2 - distTp.height / 2),
      );
    }

    if (basinBottom - waterTop > 22) {
      final TextPainter depthTp = TextPainter(
        text: TextSpan(
          text: depthLabel,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      depthTp.paint(
        canvas,
        Offset(
          sensorCenterX - depthTp.width / 2,
          (waterTop + basinBottom) / 2 - depthTp.height / 2,
        ),
      );
    }

    _drawThresholdLine(
      canvas,
      basinLeft,
      basinRight,
      basinBottom - basinHeight * surchargeRatio,
      const Color(0xFFEF4444),
      'SUR',
    );
    _drawThresholdLine(
      canvas,
      basinLeft,
      basinRight,
      basinBottom - basinHeight * blockageRatio,
      const Color(0xFFF97316),
      'BLK',
    );

    final double pipeTop = basinBottom - 50;
    final double pipeBottom = basinBottom - 22;
    final double pipeEnd = size.width - 8;

    canvas.drawRect(
      Rect.fromLTRB(basinRight, pipeTop, pipeEnd, pipeBottom),
      Paint()..color = Colors.white.withValues(alpha: 0.02),
    );

    final Paint wallPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.4)
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final Path walls = Path()
      ..moveTo(basinLeft, basinTop)
      ..lineTo(basinLeft, basinBottom)
      ..lineTo(basinRight, basinBottom)
      ..lineTo(basinRight, pipeBottom);
    canvas.drawPath(walls, wallPaint);
    canvas.drawLine(
      Offset(basinRight, basinTop),
      Offset(basinRight, pipeTop),
      wallPaint,
    );
    canvas.drawLine(
      Offset(basinRight, pipeTop),
      Offset(pipeEnd, pipeTop),
      wallPaint,
    );
    canvas.drawLine(
      Offset(basinRight, pipeBottom),
      Offset(pipeEnd, pipeBottom),
      wallPaint,
    );

    if (isObstructed) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(
            basinRight + 10,
            pipeTop + 3,
            basinRight + 24,
            pipeBottom - 3,
          ),
          const Radius.circular(3),
        ),
        Paint()..color = const Color(0xFFEF4444),
      );
    } else if (isDraining) {
      final double midY = (pipeTop + pipeBottom) / 2;
      final Paint arrowPaint = Paint()
        ..color = const Color(0xFF38BDF8)
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      for (final double x in [basinRight + 16, basinRight + 34]) {
        final Path arrow = Path()
          ..moveTo(x - 5, midY)
          ..lineTo(x + 4, midY)
          ..moveTo(x, midY - 4)
          ..lineTo(x + 4, midY)
          ..lineTo(x, midY + 4);
        canvas.drawPath(arrow, arrowPaint);
      }
    }
  }

  void _drawThresholdLine(
    Canvas canvas,
    double left,
    double right,
    double y,
    Color color,
    String tag,
  ) {
    final Paint p = Paint()
      ..color = color.withValues(alpha: 0.55)
      ..strokeWidth = 1.0;
    for (double x = left + 4; x < right - 4; x += 8) {
      canvas.drawLine(Offset(x, y), Offset(x + 4, y), p);
    }

    final TextPainter tp = TextPainter(
      text: TextSpan(
        text: tag,
        style: TextStyle(
          color: color.withValues(alpha: 0.8),
          fontSize: 9,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(left - tp.width - 6, y - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _CatchBasinPainter oldDelegate) {
    return oldDelegate.waterColor != waterColor ||
        oldDelegate.fillRatio != fillRatio ||
        oldDelegate.isObstructed != isObstructed ||
        oldDelegate.isDraining != isDraining ||
        oldDelegate.blindZone != blindZone ||
        oldDelegate.distanceLabel != distanceLabel ||
        oldDelegate.depthLabel != depthLabel;
  }
}
