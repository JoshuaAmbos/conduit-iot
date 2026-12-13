import 'dart:async';

import 'package:flutter/material.dart';

import 'csv_download_stub.dart'
    if (dart.library.html) 'csv_download_web.dart';
import 'models/telemetry.dart';
import 'services/hydraulics_engine.dart';
import 'services/telemetry_client.dart';
import 'widgets/hydraulic_charts.dart';
import 'widgets/segment_diagram.dart';

void main() {
  runApp(const ConduitApp());
}

class ConduitApp extends StatelessWidget {
  const ConduitApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Conduit',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF94A3B8),
          brightness: Brightness.dark,
          surface: const Color(0xFF161D27),
        ),
        scaffoldBackgroundColor: const Color(0xFF0F141C),
        cardTheme: CardThemeData(
          color: const Color(0xFF161D27),
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: const BorderSide(color: Color(0xFF263040)),
          ),
        ),
        dividerTheme: const DividerThemeData(
          color: Color(0xFF263040),
          thickness: 1,
        ),
      ),
      home: const ConduitDashboardPage(),
    );
  }
}

class ConduitDashboardPage extends StatefulWidget {
  const ConduitDashboardPage({super.key});

  @override
  State<ConduitDashboardPage> createState() => _ConduitDashboardPageState();
}

class _ConduitDashboardPageState extends State<ConduitDashboardPage> {
  static const int _maxHistoryPoints = 40;
  static const CalibrationConfig _defaultConfig = CalibrationConfig();

  final TelemetryBridgeClient _bridgeClient = TelemetryBridgeClient();
  final LocalHydraulicsSimulator _simulator = LocalHydraulicsSimulator();

  Timer? _tickTimer;
  bool _simulationMode = false;
  bool _bridgeConnected = false;
  DemoPreset _simPreset = DemoPreset.dryIdle;

  TelemetrySnapshot? _snapshot;
  final List<HydraulicHistoryPoint> _history = [];
  final Set<String> _dismissedIncidentKeys = {};
  int _sampleIndex = 0;

  @override
  void initState() {
    super.initState();
    _startTelemetry();
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _bridgeClient.disconnectWebSocket();
    super.dispose();
  }

  void _startTelemetry() {
    _tickTimer?.cancel();
    if (!_simulationMode) {
      _bridgeClient.connectWebSocket(
        onSnapshot: _applySnapshot,
        onConnectionChanged: (bool connected) {
          if (!mounted || _simulationMode) return;
          setState(() => _bridgeConnected = connected);
        },
      );
    }

    _pollOrSimulate();
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _pollOrSimulate();
    });
  }

  Future<void> _pollOrSimulate() async {
    if (_simulationMode) {
      final TelemetrySnapshot sim = _simulator.nextSimulatedSnapshot(
        preset: _simPreset,
        config: _defaultConfig,
      );
      _applySnapshot(sim);
      return;
    }

    if (_bridgeClient.isWebSocketConnected) return;

    final TelemetrySnapshot? fetched = await _bridgeClient.fetchSnapshotHttp();
    if (!mounted || _simulationMode) return;

    if (fetched != null) {
      _applySnapshot(fetched);
    } else {
      setState(() => _bridgeConnected = false);
    }
  }

  void _applySnapshot(TelemetrySnapshot snap) {
    if (!mounted) return;
    setState(() {
      _snapshot = snap;
      if (!_simulationMode) {
        _bridgeConnected = true;
      }
      _sampleIndex++;
      _history.add(
        HydraulicHistoryPoint(
          index: _sampleIndex,
          time: snap.timestamp,
          depthCm: snap.node.rawWaterDepthCm,
          clampedDepthCm: snap.node.waterDepthCm.clamp(0.0, 10.0),
          fillPercent: snap.node.fillPercent,
          flowLmin: snap.node.flowLmin,
          frequencyHz: snap.node.frequencyHz,
          distanceCm: snap.node.distanceCm,
          rawPingCm: snap.node.rawPingCm,
        ),
      );
      if (_history.length > _maxHistoryPoints) {
        _history.removeAt(0);
      }
    });
  }

  void _toggleSimulation(bool enabled) {
    setState(() {
      _simulationMode = enabled;
      if (enabled) {
        _bridgeClient.disconnectWebSocket();
        _bridgeConnected = false;
      } else {
        _simulator.resetDebounce();
      }
    });
    _startTelemetry();
  }

  void _selectPreset(DemoPreset preset) {
    setState(() {
      _simPreset = preset;
      _simulator.resetFilter();
      if (preset != DemoPreset.blockageWarning &&
          preset != DemoPreset.nearOverflow &&
          preset != DemoPreset.overflow) {
        _simulator.resetDebounce();
      }
    });
    if (_simulationMode) {
      _pollOrSimulate();
    }
  }

  String _incidentKey(BlockageIncident inc) =>
      '${inc.id}|${inc.startedAt.toIso8601String()}';

  bool _isAlertIncident(BlockageIncident inc) {
    final String s = inc.severity.toUpperCase();
    return inc.overflow ||
        inc.nearOverflow ||
        s.contains('BLOCKAGE') ||
        s.contains('OVERFLOW');
  }

  List<BlockageIncident> get _visibleIncidents {
    final List<BlockageIncident> all = _snapshot?.incidents ?? const [];
    return all
        .where(
          (inc) =>
              _isAlertIncident(inc) &&
              !_dismissedIncidentKeys.contains(_incidentKey(inc)),
        )
        .toList();
  }

  void _clearIncidents() {
    setState(() {
      for (final BlockageIncident inc in _visibleIncidents) {
        _dismissedIncidentKeys.add(_incidentKey(inc));
      }
      if (_simulationMode) {
        _simulator.clearIncidents();
      }
    });
  }

  void _exportCsv() {
    final List<BlockageIncident> incidents = _visibleIncidents;
    final String csv = buildIncidentsCsv(incidents);
    final String ts = DateTime.now().toIso8601String().replaceAll(':', '-');
    downloadCsvFile('conduit_incidents_$ts.csv', csv);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(
          incidents.isEmpty
              ? 'Exported empty CSV.'
              : 'Exported ${incidents.length} incident(s) to CSV.',
        ),
      ),
    );
  }

  void _exportPdf() {
    final List<BlockageIncident> incidents = _visibleIncidents;
    final List<int> pdfBytes = buildIncidentsPdf(incidents);
    final String ts = DateTime.now().toIso8601String().replaceAll(':', '-');
    downloadPdfFile('conduit_incidents_$ts.pdf', pdfBytes);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(
          incidents.isEmpty
              ? 'Exported empty PDF.'
              : 'Exported ${incidents.length} incident(s) to PDF.',
        ),
      ),
    );
  }

  static Color _statusColor(HydraulicState state) {
    return switch (state) {
      HydraulicState.dryIdle => const Color(0xFF34D399),
      HydraulicState.activeRunoff => const Color(0xFFFBBF24),
      HydraulicState.checkingSurcharge => const Color(0xFFFBBF24),
      HydraulicState.uncalibrated => const Color(0xFFFBBF24),
      HydraulicState.blockageWarning => const Color(0xFFF87171),
      HydraulicState.criticalNearOverflow => const Color(0xFFF87171),
      HydraulicState.criticalOverflow => const Color(0xFFF87171),
    };
  }

  static String _statusLabel(HydraulicState state) {
    return switch (state) {
      HydraulicState.uncalibrated => 'UNCALIBRATED (PRESS RST)',
      HydraulicState.dryIdle => 'DRY / IDLE',
      HydraulicState.activeRunoff => 'ACTIVE RUNOFF',
      HydraulicState.checkingSurcharge => 'CHECKING SURCHARGE',
      HydraulicState.blockageWarning => 'BLOCKAGE WARNING',
      HydraulicState.criticalNearOverflow => 'CRITICAL: NEAR OVERFLOW',
      HydraulicState.criticalOverflow => 'CRITICAL: OVERFLOW (> 10 CM)',
    };
  }

  @override
  Widget build(BuildContext context) {
    final TelemetrySnapshot? snap = _snapshot;
    final HydraulicState state = snap?.state ?? HydraulicState.dryIdle;
    final NodeTelemetry node = snap?.node ?? NodeTelemetry.empty();
    final bool hasData = snap != null;
    final Color statusColor = _statusColor(state);
    final List<BlockageIncident> incidents = _visibleIncidents;
    final bool isSystemConnected = !_simulationMode &&
        (_bridgeConnected || _bridgeClient.isWebSocketConnected) &&
        node.connected;
    final bool isBridgeOnly = !_simulationMode &&
        (_bridgeConnected || _bridgeClient.isWebSocketConnected) &&
        !node.connected;

    final (String connLabel, Color connColor) = _simulationMode
        ? ('Simulated', const Color(0xFF94A3B8))
        : (isSystemConnected
            ? ('Connected', const Color(0xFF34D399))
            : (isBridgeOnly
                ? ('Waiting Node', const Color(0xFFFBBF24))
                : ('Disconnected', const Color(0xFFF87171))));

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 58,
        backgroundColor: const Color(0xFF161D27),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1),
        ),
        title: const Text(
          'Conduit',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: Color(0xFFE2E8F0),
            letterSpacing: -0.3,
          ),
        ),
        actions: [
          _ConnectionSignifier(label: connLabel, color: connColor),
          const SizedBox(width: 12),
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _simulationMode ? 'Simulation' : 'Live',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: Color(0xFF94A3B8),
                  ),
                ),
                const SizedBox(width: 8),
                Switch(
                  value: _simulationMode,
                  onChanged: _toggleSimulation,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ],
            ),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_simulationMode) ...[
                  _SimulationPresetBar(
                    selected: _simPreset,
                    onSelected: _selectPreset,
                  ),
                  const SizedBox(height: 16),
                ],
                // 1. System Status Banner
                _StatusBanner(
                  label: _statusLabel(state),
                  color: statusColor,
                ),
                const SizedBox(height: 16),
                // 2. Water Level Card & 10 cm Basin Visual + 3. Water Flow Card
                _buildMetricsRow(state, node, statusColor, hasData),
                const SizedBox(height: 16),
                // 4. Respective Trend Charts (2 Clean Charts)
                TelemetryChartsRow(
                  history: _history,
                  levelColor: statusColor,
                ),
                const SizedBox(height: 16),
                // 5. Incident Log
                _IncidentLogCard(
                  incidents: incidents,
                  onClear: _clearIncidents,
                  onExportCsv: _exportCsv,
                  onExportPdf: _exportPdf,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMetricsRow(
    HydraulicState state,
    NodeTelemetry node,
    Color statusColor,
    bool hasData,
  ) {
    final bool isObstructed = state == HydraulicState.blockageWarning ||
        state == HydraulicState.criticalNearOverflow ||
        state == HydraulicState.criticalOverflow;
    final bool isDraining =
        node.flowLmin >= _defaultConfig.minFlowLmin && !isObstructed;

    final Widget levelCard = WaterLevelBasinCard(
      waterLevelCm: node.waterDepthCm,
      fillPercent: node.fillPercent,
      statusColor: statusColor,
      isDraining: isDraining,
      isObstructed: isObstructed,
      hasData: hasData,
    );
    final Widget flowCard = _WaterFlowCard(
      flowLmin: node.flowLmin,
      hasData: hasData,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 760) {
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(flex: 3, child: levelCard),
                const SizedBox(width: 16),
                Expanded(flex: 2, child: flowCard),
              ],
            ),
          );
        }

        return Column(
          children: [
            levelCard,
            const SizedBox(height: 16),
            flowCard,
          ],
        );
      },
    );
  }
}

class _ConnectionSignifier extends StatelessWidget {
  final String label;
  final Color color;

  const _ConnectionSignifier({
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xFF111720),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _SimulationPresetBar extends StatelessWidget {
  final DemoPreset selected;
  final ValueChanged<DemoPreset> onSelected;

  const _SimulationPresetBar({
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    const List<(String, DemoPreset)> presets = [
      ('Dry / Idle', DemoPreset.dryIdle),
      ('Active Runoff', DemoPreset.activeRunoff),
      ('Blockage Warning', DemoPreset.blockageWarning),
      ('Near Overflow', DemoPreset.nearOverflow),
      ('Overflow (> 10 cm)', DemoPreset.overflow),
    ];

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: presets.map((entry) {
        final bool isSelected = selected == entry.$2;
        return ChoiceChip(
          label: Text(entry.$1),
          selected: isSelected,
          showCheckmark: false,
          backgroundColor: const Color(0xFF161D27),
          selectedColor: const Color(0xFF263040),
          side: BorderSide(
            color: isSelected
                ? const Color(0xFF475569)
                : const Color(0xFF263040),
          ),
          labelStyle: TextStyle(
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
            color: isSelected
                ? const Color(0xFFE2E8F0)
                : const Color(0xFF94A3B8),
          ),
          onSelected: (_) => onSelected(entry.$2),
        );
      }).toList(),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  final String label;
  final Color color;

  const _StatusBanner({
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 15,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WaterFlowCard extends StatelessWidget {
  final double flowLmin;
  final bool hasData;

  const _WaterFlowCard({
    required this.flowLmin,
    required this.hasData,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Water Flow',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFF94A3B8),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              hasData ? '${flowLmin.toStringAsFixed(2)} L/min' : '--.-- L/min',
              style: const TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w700,
                color: Color(0xFFE2E8F0),
                letterSpacing: -0.5,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _IncidentLogCard extends StatelessWidget {
  final List<BlockageIncident> incidents;
  final VoidCallback onClear;
  final VoidCallback onExportCsv;
  final VoidCallback onExportPdf;

  const _IncidentLogCard({
    required this.incidents,
    required this.onClear,
    required this.onExportCsv,
    required this.onExportPdf,
  });

  String _formatTimestamp(DateTime dt) {
    final DateTime local = dt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }

  @override
  Widget build(BuildContext context) {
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
                    'Incident Log',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFE2E8F0),
                    ),
                  ),
                ),
                OutlinedButton(
                  onPressed: incidents.isEmpty ? null : onClear,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF94A3B8),
                    side: const BorderSide(color: Color(0xFF263040)),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text('Clear', style: TextStyle(fontSize: 12)),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: onExportCsv,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFE2E8F0),
                    side: const BorderSide(color: Color(0xFF263040)),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child:
                      const Text('Export CSV', style: TextStyle(fontSize: 12)),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: onExportPdf,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFE2E8F0),
                    side: const BorderSide(color: Color(0xFF263040)),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child:
                      const Text('Export PDF', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (incidents.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  'No incidents recorded.',
                  style: TextStyle(
                    fontSize: 13,
                    color: Color(0xFF64748B),
                  ),
                ),
              )
            else
              LayoutBuilder(
                builder: (context, constraints) {
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minWidth: constraints.maxWidth,
                      ),
                      child: DataTable(
                        headingRowHeight: 40,
                        dataRowMinHeight: 42,
                        dataRowMaxHeight: 46,
                        horizontalMargin: 12,
                        columnSpacing: 24,
                        headingTextStyle: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF94A3B8),
                        ),
                        dataTextStyle: const TextStyle(
                          fontSize: 13,
                          color: Color(0xFFE2E8F0),
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                        columns: const [
                          DataColumn(label: Text('Timestamp')),
                          DataColumn(label: Text('Status / Event')),
                          DataColumn(label: Text('Peak Water Level (cm)')),
                          DataColumn(label: Text('Flow Rate (L/min)')),
                        ],
                        rows: incidents.map((inc) {
                          return DataRow(
                            cells: [
                              DataCell(Text(_formatTimestamp(inc.startedAt))),
                              DataCell(
                                Text(
                                  inc.severity,
                                  style: const TextStyle(
                                    color: Color(0xFFF87171),
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              DataCell(
                                Text(
                                  '${inc.peakDepthCm.clamp(0.0, 10.0).toStringAsFixed(1)} cm',
                                ),
                              ),
                              DataCell(
                                Text(
                                  '${inc.minFlowLmin.toStringAsFixed(2)} L/min',
                                ),
                              ),
                            ],
                          );
                        }).toList(),
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
