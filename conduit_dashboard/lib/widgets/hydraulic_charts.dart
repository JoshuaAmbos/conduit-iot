import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../models/telemetry.dart';

class TelemetryChartsRow extends StatelessWidget {
  final List<HydraulicHistoryPoint> history;
  final Color levelColor;

  const TelemetryChartsRow({
    super.key,
    required this.history,
    required this.levelColor,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final Widget levelChart = _WaterLevelChartCard(
          history: history,
          lineColor: levelColor,
        );
        final Widget flowChart = _WaterFlowChartCard(history: history);

        if (constraints.maxWidth >= 760) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: levelChart),
              const SizedBox(width: 16),
              Expanded(child: flowChart),
            ],
          );
        }

        return Column(
          children: [
            levelChart,
            const SizedBox(height: 16),
            flowChart,
          ],
        );
      },
    );
  }
}

class _WaterLevelChartCard extends StatelessWidget {
  final List<HydraulicHistoryPoint> history;
  final Color lineColor;

  const _WaterLevelChartCard({
    required this.history,
    required this.lineColor,
  });

  @override
  Widget build(BuildContext context) {
    final List<FlSpot> spots = history
        .map(
          (p) => FlSpot(
            p.index.toDouble(),
            p.clampedDepthCm.clamp(0.0, 10.0),
          ),
        )
        .toList();

    final double minX = history.isEmpty ? 0 : history.first.index.toDouble();
    final double maxX = history.isEmpty
        ? 30
        : math.max(minX + 10, history.last.index.toDouble());
    final double? latest =
        history.isNotEmpty ? history.last.clampedDepthCm.clamp(0.0, 10.0) : null;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Water Level (cm)',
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
                  latest != null ? '${latest.toStringAsFixed(1)} cm' : '--.- cm',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFFE2E8F0),
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 168,
              child: history.isEmpty
                  ? _emptyState('No data')
                  : LineChart(
                      LineChartData(
                        minX: minX,
                        maxX: maxX,
                        minY: 0,
                        maxY: 10,
                        gridData: const FlGridData(show: false),
                        borderData: FlBorderData(
                          show: true,
                          border: const Border(
                            left: BorderSide(color: Color(0xFF263040)),
                            bottom: BorderSide(color: Color(0xFF263040)),
                          ),
                        ),
                        titlesData: FlTitlesData(
                          topTitles: const AxisTitles(
                            sideTitles: SideTitles(showTitles: false),
                          ),
                          rightTitles: const AxisTitles(
                            sideTitles: SideTitles(showTitles: false),
                          ),
                          bottomTitles: const AxisTitles(
                            sideTitles: SideTitles(showTitles: false),
                          ),
                          leftTitles: AxisTitles(
                            sideTitles: SideTitles(
                              showTitles: true,
                              reservedSize: 28,
                              interval: 2,
                              getTitlesWidget: (v, _) => Text(
                                '${v.toInt()}',
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  color: Color(0xFF64748B),
                                ),
                              ),
                            ),
                          ),
                        ),
                        lineTouchData: LineTouchData(
                          touchTooltipData: LineTouchTooltipData(
                            getTooltipColor: (_) => const Color(0xFF1E293B),
                            getTooltipItems: (items) => items
                                .map(
                                  (s) => LineTooltipItem(
                                    '${s.y.toStringAsFixed(1)} cm',
                                    const TextStyle(
                                      color: Color(0xFFE2E8F0),
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                )
                                .toList(),
                          ),
                        ),
                        lineBarsData: [
                          LineChartBarData(
                            spots: spots,
                            isCurved: true,
                            curveSmoothness: 0.2,
                            color: lineColor,
                            barWidth: 2,
                            dotData: const FlDotData(show: false),
                            belowBarData: BarAreaData(show: false),
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WaterFlowChartCard extends StatelessWidget {
  final List<HydraulicHistoryPoint> history;

  const _WaterFlowChartCard({required this.history});

  @override
  Widget build(BuildContext context) {
    final List<FlSpot> spots = history
        .map((p) => FlSpot(p.index.toDouble(), math.max(0.0, p.flowLmin)))
        .toList();

    final double minX = history.isEmpty ? 0 : history.first.index.toDouble();
    final double maxX = history.isEmpty
        ? 30
        : math.max(minX + 10, history.last.index.toDouble());
    final double maxFlow = history.fold<double>(
      4.0,
      (acc, p) => math.max(acc, p.flowLmin + 0.5),
    );
    final double? latest = history.isNotEmpty ? history.last.flowLmin : null;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Water Flow (L/min)',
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
                  latest != null
                      ? '${latest.toStringAsFixed(2)} L/min'
                      : '--.-- L/min',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFFE2E8F0),
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 168,
              child: history.isEmpty
                  ? _emptyState('No data')
                  : LineChart(
                      LineChartData(
                        minX: minX,
                        maxX: maxX,
                        minY: 0,
                        maxY: maxFlow,
                        gridData: const FlGridData(show: false),
                        borderData: FlBorderData(
                          show: true,
                          border: const Border(
                            left: BorderSide(color: Color(0xFF263040)),
                            bottom: BorderSide(color: Color(0xFF263040)),
                          ),
                        ),
                        titlesData: FlTitlesData(
                          topTitles: const AxisTitles(
                            sideTitles: SideTitles(showTitles: false),
                          ),
                          rightTitles: const AxisTitles(
                            sideTitles: SideTitles(showTitles: false),
                          ),
                          bottomTitles: const AxisTitles(
                            sideTitles: SideTitles(showTitles: false),
                          ),
                          leftTitles: AxisTitles(
                            sideTitles: SideTitles(
                              showTitles: true,
                              reservedSize: 32,
                              getTitlesWidget: (v, _) => Text(
                                v.toStringAsFixed(1),
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  color: Color(0xFF64748B),
                                ),
                              ),
                            ),
                          ),
                        ),
                        lineTouchData: LineTouchData(
                          touchTooltipData: LineTouchTooltipData(
                            getTooltipColor: (_) => const Color(0xFF1E293B),
                            getTooltipItems: (items) => items
                                .map(
                                  (s) => LineTooltipItem(
                                    '${s.y.toStringAsFixed(2)} L/min',
                                    const TextStyle(
                                      color: Color(0xFFE2E8F0),
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                )
                                .toList(),
                          ),
                        ),
                        lineBarsData: [
                          LineChartBarData(
                            spots: spots,
                            isCurved: true,
                            curveSmoothness: 0.2,
                            color: const Color(0xFF94A3B8),
                            barWidth: 2,
                            dotData: const FlDotData(show: false),
                            belowBarData: BarAreaData(show: false),
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

Widget _emptyState(String label) {
  return Center(
    child: Text(
      label,
      style: const TextStyle(
        fontSize: 12,
        color: Color(0xFF64748B),
      ),
    ),
  );
}
