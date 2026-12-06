import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../models/telemetry.dart';

class HydraulicChartsCard extends StatelessWidget {
  final List<HydraulicHistoryPoint> history;
  final CalibrationConfig config;

  const HydraulicChartsCard({
    super.key,
    required this.history,
    required this.config,
  });

  @override
  Widget build(BuildContext context) {
    final List<FlSpot> depthSpots = history
        .map((p) => FlSpot(p.index.toDouble(), p.depthCm))
        .toList();
    final List<FlSpot> flowSpots = history
        .map((p) => FlSpot(p.index.toDouble(), p.flowLmin))
        .toList();
    final List<FlSpot> filteredDistSpots = history
        .where((p) => p.distanceCm != null)
        .map((p) => FlSpot(p.index.toDouble(), p.distanceCm!))
        .toList();

    final double minX = history.isEmpty ? 0 : history.first.index.toDouble();
    final double maxX = history.isEmpty
        ? 30
        : math.max(minX + 10, history.last.index.toDouble());

    final double maxDepthY = math.max(
      config.maxWaterLevelCm,
      history.fold<double>(
        config.surchargeDepthCm + 1.5,
        (acc, p) => math.max(acc, p.depthCm + 1.0),
      ),
    );
    final double maxFlowY = math.max(
      4.5,
      history.fold<double>(
        2.0,
        (acc, p) => math.max(acc, p.flowLmin + 0.8),
      ),
    );
    final double maxDistY = math.max(
      config.containerHeightCm + 2.0,
      history.fold<double>(
        config.containerHeightCm + 1.0,
        (acc, p) => math.max(acc, (p.distanceCm ?? 0.0) + 1.5),
      ),
    );

    final HydraulicHistoryPoint? latest =
        history.isNotEmpty ? history.last : null;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Expanded(
                  child: Text(
                    'Telemetry Trends',
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                  ),
                ),
                _ChartLegend(),
              ],
            ),
            const SizedBox(height: 14),
            _ChartSectionHeader(
              title: 'Water Depth',
              valueLabel: latest != null
                  ? '${latest.depthCm.toStringAsFixed(1)} cm (${latest.fillPercent.toStringAsFixed(0)}%)'
                  : '--.- cm',
              color: const Color(0xFF38BDF8),
            ),
            const SizedBox(height: 6),
            _ChartContainer(
              height: 120,
              child: history.isEmpty
                  ? _emptyPlaceholder('Waiting for depth samples...')
                  : LineChart(
                      LineChartData(
                        minX: minX,
                        maxX: maxX,
                        minY: 0,
                        maxY: maxDepthY,
                        lineTouchData: LineTouchData(
                          touchTooltipData: LineTouchTooltipData(
                            getTooltipColor: (_) => const Color(0xFF1E293B),
                            getTooltipItems: (spots) => spots.map((s) {
                              final double pct = config.maxWaterLevelCm > 0
                                  ? (s.y / config.maxWaterLevelCm * 100.0)
                                      .clamp(0.0, 100.0)
                                  : 0.0;
                              return LineTooltipItem(
                                '${s.y.toStringAsFixed(1)} cm (${pct.toStringAsFixed(0)}%)',
                                const TextStyle(
                                  color: Color(0xFF38BDF8),
                                  fontWeight: FontWeight.w600,
                                  fontSize: 11.5,
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                        gridData: _gridData(),
                        borderData: FlBorderData(show: false),
                        titlesData: _titlesData(
                          showBottom: false,
                          leftFormatter: (v) => '${v.toInt()}',
                        ),
                        extraLinesData: ExtraLinesData(
                          horizontalLines: [
                            HorizontalLine(
                              y: config.blockageDepthCm,
                              color: const Color(0xFFF97316)
                                  .withValues(alpha: 0.7),
                              strokeWidth: 1.1,
                              dashArray: [5, 4],
                              label: HorizontalLineLabel(
                                show: true,
                                alignment: Alignment.topRight,
                                style: const TextStyle(
                                  color: Color(0xFFF97316),
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w600,
                                ),
                                labelResolver: (_) =>
                                    'BLK ${config.blockageDepthCm.toStringAsFixed(1)} cm',
                              ),
                            ),
                            HorizontalLine(
                              y: config.surchargeDepthCm,
                              color: const Color(0xFFEF4444)
                                  .withValues(alpha: 0.75),
                              strokeWidth: 1.1,
                              dashArray: [4, 4],
                              label: HorizontalLineLabel(
                                show: true,
                                alignment: Alignment.topLeft,
                                style: const TextStyle(
                                  color: Color(0xFFEF4444),
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w600,
                                ),
                                labelResolver: (_) =>
                                    'SUR ${config.surchargeDepthCm.toStringAsFixed(1)} cm',
                              ),
                            ),
                          ],
                        ),
                        lineBarsData: [
                          _lineBar(depthSpots, const Color(0xFF38BDF8),
                              fill: true),
                        ],
                      ),
                    ),
            ),
            const SizedBox(height: 14),
            _ChartSectionHeader(
              title: 'Flow Rate',
              valueLabel: latest != null
                  ? '${latest.flowLmin.toStringAsFixed(2)} L/min (${latest.frequencyHz.toStringAsFixed(0)} Hz)'
                  : '--.-- L/min',
              color: const Color(0xFFA78BFA),
            ),
            const SizedBox(height: 6),
            _ChartContainer(
              height: 115,
              child: history.isEmpty
                  ? _emptyPlaceholder('Waiting for flow samples...')
                  : LineChart(
                      LineChartData(
                        minX: minX,
                        maxX: maxX,
                        minY: 0,
                        maxY: maxFlowY,
                        lineTouchData: LineTouchData(
                          touchTooltipData: LineTouchTooltipData(
                            getTooltipColor: (_) => const Color(0xFF1E293B),
                            getTooltipItems: (spots) => spots.map((s) {
                              return LineTooltipItem(
                                '${s.y.toStringAsFixed(2)} L/min',
                                const TextStyle(
                                  color: Color(0xFFA78BFA),
                                  fontWeight: FontWeight.w600,
                                  fontSize: 11.5,
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                        gridData: _gridData(),
                        borderData: FlBorderData(show: false),
                        titlesData: _titlesData(
                          showBottom: false,
                          leftFormatter: (v) => v.toStringAsFixed(1),
                        ),
                        extraLinesData: ExtraLinesData(
                          horizontalLines: [
                            HorizontalLine(
                              y: config.minFlowLmin,
                              color: const Color(0xFFEF4444)
                                  .withValues(alpha: 0.65),
                              strokeWidth: 1.1,
                              dashArray: [5, 5],
                              label: HorizontalLineLabel(
                                show: true,
                                alignment: Alignment.topRight,
                                style: const TextStyle(
                                  color: Color(0xFFEF4444),
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w600,
                                ),
                                labelResolver: (_) =>
                                    'Min ${config.minFlowLmin.toStringAsFixed(2)} L/m',
                              ),
                            ),
                          ],
                        ),
                        lineBarsData: [
                          _lineBar(flowSpots, const Color(0xFFA78BFA),
                              fill: true),
                        ],
                      ),
                    ),
            ),
            const SizedBox(height: 14),
            _ChartSectionHeader(
              title: 'HC-SR04 Filtered Distance',
              valueLabel: latest?.distanceCm != null
                  ? '${latest!.distanceCm!.toStringAsFixed(1)} / ${config.containerHeightCm.toStringAsFixed(1)} cm'
                  : '--.- cm',
              color: const Color(0xFF2DD4BF),
            ),
            const SizedBox(height: 6),
            _ChartContainer(
              height: 115,
              child: history.isEmpty
                  ? _emptyPlaceholder('Waiting for distance samples...')
                  : LineChart(
                      LineChartData(
                        minX: minX,
                        maxX: maxX,
                        minY: 0,
                        maxY: maxDistY,
                        lineTouchData: LineTouchData(
                          touchTooltipData: LineTouchTooltipData(
                            getTooltipColor: (_) => const Color(0xFF1E293B),
                            getTooltipItems: (spots) => spots.map((s) {
                              return LineTooltipItem(
                                '${s.y.toStringAsFixed(1)} cm',
                                const TextStyle(
                                  color: Color(0xFF2DD4BF),
                                  fontWeight: FontWeight.w600,
                                  fontSize: 11.5,
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                        gridData: _gridData(),
                        borderData: FlBorderData(show: false),
                        titlesData: _titlesData(
                          showBottom: true,
                          leftFormatter: (v) => '${v.toInt()}',
                        ),
                        extraLinesData: ExtraLinesData(
                          horizontalLines: [
                            HorizontalLine(
                              y: config.minValidDistCm,
                              color: const Color(0xFFF59E0B)
                                  .withValues(alpha: 0.6),
                              strokeWidth: 1.0,
                              dashArray: [4, 4],
                              label: HorizontalLineLabel(
                                show: true,
                                alignment: Alignment.bottomRight,
                                style: const TextStyle(
                                  color: Color(0xFFF59E0B),
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w600,
                                ),
                                labelResolver: (_) =>
                                    'Blind < ${config.minValidDistCm.toStringAsFixed(0)} cm',
                              ),
                            ),
                          ],
                        ),
                        lineBarsData: [
                          _lineBar(filteredDistSpots, const Color(0xFF2DD4BF)),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  FlGridData _gridData() {
    return FlGridData(
      show: true,
      drawVerticalLine: false,
      getDrawingHorizontalLine: (_) => FlLine(
        color: Colors.white.withValues(alpha: 0.05),
        strokeWidth: 1,
      ),
    );
  }

  FlTitlesData _titlesData({
    required bool showBottom,
    required String Function(double) leftFormatter,
  }) {
    return FlTitlesData(
      topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
      rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
      bottomTitles: AxisTitles(
        sideTitles: SideTitles(
          showTitles: showBottom,
          reservedSize: 20,
          getTitlesWidget: (val, _) => Text(
            '#${val.toInt()}',
            style: TextStyle(
              fontSize: 9.5,
              color: Colors.white.withValues(alpha: 0.4),
            ),
          ),
        ),
      ),
      leftTitles: AxisTitles(
        sideTitles: SideTitles(
          showTitles: true,
          reservedSize: 30,
          getTitlesWidget: (val, _) => Text(
            leftFormatter(val),
            style: TextStyle(
              fontSize: 9.5,
              color: Colors.white.withValues(alpha: 0.45),
            ),
          ),
        ),
      ),
    );
  }

  LineChartBarData _lineBar(
    List<FlSpot> spots,
    Color color, {
    bool fill = false,
  }) {
    return LineChartBarData(
      spots: spots,
      isCurved: true,
      curveSmoothness: 0.25,
      color: color,
      barWidth: 2.2,
      dotData: const FlDotData(show: false),
      belowBarData: BarAreaData(
        show: fill,
        gradient: fill
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  color.withValues(alpha: 0.2),
                  color.withValues(alpha: 0.0),
                ],
              )
            : null,
      ),
    );
  }

  Widget _emptyPlaceholder(String message) {
    return Center(
      child: Text(
        message,
        style: TextStyle(
          fontSize: 12,
          color: Colors.white.withValues(alpha: 0.45),
        ),
      ),
    );
  }
}

class _ChartContainer extends StatelessWidget {
  final double height;
  final Widget child;

  const _ChartContainer({required this.height, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      padding: const EdgeInsets.fromLTRB(6, 10, 12, 6),
      decoration: BoxDecoration(
        color: const Color(0xFF0A0F1A),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: child,
    );
  }
}

class _ChartSectionHeader extends StatelessWidget {
  final String title;
  final String valueLabel;
  final Color color;

  const _ChartSectionHeader({
    required this.title,
    required this.valueLabel,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.white.withValues(alpha: 0.8),
            ),
          ),
        ),
        Text(
          valueLabel,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: color,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _ChartLegend extends StatelessWidget {
  const _ChartLegend();

  @override
  Widget build(BuildContext context) {
    return const Wrap(
      spacing: 10,
      children: [
        _LegendDot(color: Color(0xFF38BDF8), label: 'Depth'),
        _LegendDot(color: Color(0xFFA78BFA), label: 'Flow'),
        _LegendDot(color: Color(0xFF2DD4BF), label: 'Dist'),
      ],
    );
  }
}

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;

  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: Colors.white.withValues(alpha: 0.65),
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}
