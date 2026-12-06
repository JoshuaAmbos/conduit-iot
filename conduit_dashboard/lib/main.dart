import 'dart:async';

import 'package:flutter/material.dart';

import 'csv_download_stub.dart'
    if (dart.library.html) 'csv_download_web.dart';
import 'models/telemetry.dart';
import 'services/hydraulics_engine.dart';
import 'services/telemetry_client.dart';
import 'widgets/calibration_drawer.dart';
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
      title: 'Conduit — Catch Basin Monitor',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF38BDF8),
          brightness: Brightness.dark,
          surface: const Color(0xFF111827),
        ),
        scaffoldBackgroundColor: const Color(0xFF090D16),
        cardTheme: CardThemeData(
          color: const Color(0xFF111827),
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.07)),
          ),
        ),
        dividerTheme: DividerThemeData(
          color: Colors.white.withValues(alpha: 0.07),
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

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final TelemetryBridgeClient _bridgeClient = TelemetryBridgeClient();
  final LocalHydraulicsSimulator _simulator = LocalHydraulicsSimulator();

  Timer? _tickTimer;
  bool _demoMode = false;
  DemoPreset _demoPreset = DemoPreset.dryIdle;
  bool _bridgeConnected = false;
  String _connectionLabel = 'CONNECTING';

  CalibrationConfig _config = const CalibrationConfig();
  TelemetrySnapshot? _snapshot;
  final List<HydraulicHistoryPoint> _history = [];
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
    if (!_demoMode) {
      _bridgeClient.connectWebSocket(
        onSnapshot: _applySnapshot,
        onConnectionChanged: (bool connected) {
          if (!mounted || _demoMode) return;
          setState(() {
            _bridgeConnected = connected;
            _connectionLabel = connected ? 'WS LIVE' : 'HTTP POLL';
          });
        },
      );
    }

    _pollOrSimulate();
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _pollOrSimulate();
    });
  }

  Future<void> _pollOrSimulate() async {
    if (_demoMode) {
      final TelemetrySnapshot sim = _simulator.nextSimulatedSnapshot(
        preset: _demoPreset,
        config: _config,
      );
      _applySnapshot(sim, isSimulated: true);
      return;
    }

    if (_bridgeClient.isWebSocketConnected) return;

    final TelemetrySnapshot? fetched = await _bridgeClient.fetchSnapshotHttp();
    if (!mounted || _demoMode) return;

    if (fetched != null) {
      _applySnapshot(fetched);
    } else {
      setState(() {
        _bridgeConnected = false;
        _connectionLabel = 'OFFLINE';
      });
    }
  }

  void _applySnapshot(TelemetrySnapshot snap, {bool isSimulated = false}) {
    if (!mounted) return;
    setState(() {
      _snapshot = snap;
      _bridgeConnected = isSimulated || snap.node.connected;
      _connectionLabel = isSimulated
          ? 'SIMULATED'
          : (_bridgeClient.isWebSocketConnected ? 'WS LIVE' : 'HTTP LIVE');

      _sampleIndex++;
      _history.add(
        HydraulicHistoryPoint(
          index: _sampleIndex,
          time: snap.timestamp,
          depthCm: snap.node.waterDepthCm,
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

  void _toggleDemoMode(bool enabled) {
    setState(() {
      _demoMode = enabled;
      if (enabled) {
        _bridgeClient.disconnectWebSocket();
        _connectionLabel = 'SIMULATED';
      } else {
        _simulator.resetDebounce();
        _connectionLabel = 'CONNECTING';
      }
    });
    _startTelemetry();
  }

  void _selectDemoPreset(DemoPreset preset) {
    setState(() {
      _demoPreset = preset;
      if (preset != DemoPreset.blockageWarning &&
          preset != DemoPreset.nearOverflow) {
        _simulator.resetDebounce();
      }
    });
    if (_demoMode) {
      _pollOrSimulate();
    }
  }

  void _updateConfig(CalibrationConfig updated) {
    setState(() => _config = updated);
    if (!_demoMode) {
      _bridgeClient.pushConfig(updated);
    }
  }

  void _exportCsv() {
    final List<BlockageIncident> incidents = _snapshot?.incidents ?? const [];
    final String csv = buildIncidentsCsv(incidents);
    final String ts = DateTime.now().toIso8601String().replaceAll(':', '-');
    downloadCsvFile('conduit_blockage_incidents_$ts.csv', csv);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(
          incidents.isEmpty
              ? 'Exported empty CSV header (no incidents logged yet).'
              : 'Exported ${incidents.length} blockage incident(s) to CSV.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final TelemetrySnapshot? snap = _snapshot;
    final HydraulicState state = snap?.state ?? HydraulicState.dryIdle;
    final bool nearOverflow = snap?.nearOverflow ?? false;
    final NodeTelemetry node = snap?.node ?? NodeTelemetry.empty();
    final bool hasData = snap != null;

    return Scaffold(
      key: _scaffoldKey,
      endDrawer: CalibrationDrawer(
        config: _config,
        onApply: _updateConfig,
      ),
      appBar: _buildAppBar(context),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1320),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_demoMode) ...[
                  _DemoPresetBar(
                    selected: _demoPreset,
                    debounceSeconds: _config.blockageDebounceSec,
                    onSelected: _selectDemoPreset,
                  ),
                  const SizedBox(height: 14),
                ],
                _StatusBanner(
                  state: state,
                  nearOverflow: nearOverflow,
                  blockageSeconds: snap?.blockageSeconds ?? 0,
                  debounceSeconds:
                      snap?.blockageDebounceSec ?? _config.blockageDebounceSec,
                  node: node,
                  config: _config,
                  hasData: hasData,
                  demoMode: _demoMode,
                  onEnableDemo: () => _toggleDemoMode(true),
                ),
                const SizedBox(height: 14),
                _buildMetricsRow(snap, node, hasData),
                const SizedBox(height: 14),
                _buildVisualAndTrendsRow(state, node),
                const SizedBox(height: 14),
                _SerialFeedCard(node: node, hasData: hasData),
                const SizedBox(height: 14),
                _AlertLogCard(
                  incidents: snap?.incidents ?? const [],
                  onExportCsv: _exportCsv,
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar(BuildContext context) {
    final bool compact = MediaQuery.of(context).size.width < 760;

    return AppBar(
      toolbarHeight: 60,
      backgroundColor: const Color(0xFF0D131F),
      surfaceTintColor: Colors.transparent,
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Container(
          height: 1,
          color: Colors.white.withValues(alpha: 0.07),
        ),
      ),
      title: Row(
        children: [
          const Icon(Icons.water_rounded, color: Color(0xFF38BDF8), size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Row(
              children: [
                const Text(
                  'Conduit',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                  ),
                ),
                if (!compact) ...[
                  Text(
                    '  ·  Catch Basin Monitor',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w400,
                      color: Colors.white.withValues(alpha: 0.5),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
      actions: [
        _ConnectionBadge(
          label: _connectionLabel,
          connected: _bridgeConnected,
          simulated: _demoMode,
        ),
        const SizedBox(width: 10),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!compact)
              Text(
                'Demo',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: _demoMode
                      ? const Color(0xFFC4B5FD)
                      : Colors.white.withValues(alpha: 0.65),
                ),
              ),
            const SizedBox(width: 4),
            SizedBox(
              height: 28,
              child: Switch(
                value: _demoMode,
                onChanged: _toggleDemoMode,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ],
        ),
        const SizedBox(width: 8),
        Padding(
          padding: const EdgeInsets.only(right: 16),
          child: OutlinedButton.icon(
            onPressed: () => _scaffoldKey.currentState?.openEndDrawer(),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 10 : 14,
                vertical: 8,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9),
              ),
            ),
            icon: const Icon(Icons.tune_rounded, size: 16),
            label: const Text('Calibration', style: TextStyle(fontSize: 12.5)),
          ),
        ),
      ],
    );
  }

  Widget _buildMetricsRow(
    TelemetrySnapshot? snap,
    NodeTelemetry node,
    bool hasData,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final List<Widget> cards = [
          _WaterDepthCard(node: node, config: _config, hasData: hasData),
          _FlowRateCard(node: node, config: _config, hasData: hasData),
          _UltrasonicSensorCard(node: node, config: _config, hasData: hasData),
          _DecisionLogicCard(
            snap: snap,
            node: node,
            config: _config,
            hasData: hasData,
          ),
        ];

        if (constraints.maxWidth >= 1080) {
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: cards[0]),
                const SizedBox(width: 12),
                Expanded(child: cards[1]),
                const SizedBox(width: 12),
                Expanded(child: cards[2]),
                const SizedBox(width: 12),
                Expanded(child: cards[3]),
              ],
            ),
          );
        }

        if (constraints.maxWidth >= 660) {
          return Column(
            children: [
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: cards[0]),
                    const SizedBox(width: 12),
                    Expanded(child: cards[1]),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: cards[2]),
                    const SizedBox(width: 12),
                    Expanded(child: cards[3]),
                  ],
                ),
              ),
            ],
          );
        }

        return Column(
          children: [
            cards[0],
            const SizedBox(height: 10),
            cards[1],
            const SizedBox(height: 10),
            cards[2],
            const SizedBox(height: 10),
            cards[3],
          ],
        );
      },
    );
  }

  Widget _buildVisualAndTrendsRow(HydraulicState state, NodeTelemetry node) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final bool wide = constraints.maxWidth >= 1020;
        final Widget diagram = CatchBasinDiagramCard(
          state: state,
          waterDepthCm: node.waterDepthCm,
          distanceCm: node.distanceCm,
          flowLmin: node.flowLmin,
          config: _config,
          blindZone: node.blindZoneWarning,
        );
        final Widget charts = HydraulicChartsCard(
          history: _history,
          config: _config,
        );

        if (wide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 5, child: diagram),
              const SizedBox(width: 14),
              Expanded(flex: 7, child: charts),
            ],
          );
        }

        return Column(
          children: [
            diagram,
            const SizedBox(height: 14),
            charts,
          ],
        );
      },
    );
  }
}

class _ConnectionBadge extends StatelessWidget {
  final String label;
  final bool connected;
  final bool simulated;

  const _ConnectionBadge({
    required this.label,
    required this.connected,
    required this.simulated,
  });

  @override
  Widget build(BuildContext context) {
    final Color color = simulated
        ? const Color(0xFFA78BFA)
        : (connected ? const Color(0xFF10B981) : const Color(0xFFEF4444));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
            ),
          ),
        ],
      ),
    );
  }
}

class _DemoPresetBar extends StatelessWidget {
  final DemoPreset selected;
  final int debounceSeconds;
  final ValueChanged<DemoPreset> onSelected;

  const _DemoPresetBar({
    required this.selected,
    required this.debounceSeconds,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF111827),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: const Color(0xFFA78BFA).withValues(alpha: 0.3),
        ),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'SIMULATION',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
              color: const Color(0xFFC4B5FD).withValues(alpha: 0.9),
            ),
          ),
          _presetChip('Dry / Idle', DemoPreset.dryIdle, const Color(0xFF10B981)),
          _presetChip(
              'Active Runoff', DemoPreset.activeRunoff, const Color(0xFF38BDF8)),
          _presetChip('Blockage Warning', DemoPreset.blockageWarning,
              const Color(0xFFF97316)),
          _presetChip('Critical: Near Overflow', DemoPreset.nearOverflow,
              const Color(0xFFEF4444)),
          Text(
            'Debounce: ${debounceSeconds}s',
            style: TextStyle(
              fontSize: 11,
              color: Colors.white.withValues(alpha: 0.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _presetChip(String label, DemoPreset preset, Color color) {
    final bool isSelected = selected == preset;
    return ChoiceChip(
      label: Text(label),
      selected: isSelected,
      selectedColor: color.withValues(alpha: 0.18),
      backgroundColor: Colors.white.withValues(alpha: 0.03),
      side: BorderSide(
        color: isSelected
            ? color.withValues(alpha: 0.6)
            : Colors.white.withValues(alpha: 0.1),
      ),
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
        color: isSelected ? Colors.white : Colors.white70,
      ),
      showCheckmark: false,
      onSelected: (_) => onSelected(preset),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  final HydraulicState state;
  final bool nearOverflow;
  final int blockageSeconds;
  final int debounceSeconds;
  final NodeTelemetry node;
  final CalibrationConfig config;
  final bool hasData;
  final bool demoMode;
  final VoidCallback onEnableDemo;

  const _StatusBanner({
    required this.state,
    required this.nearOverflow,
    required this.blockageSeconds,
    required this.debounceSeconds,
    required this.node,
    required this.config,
    required this.hasData,
    required this.demoMode,
    required this.onEnableDemo,
  });

  @override
  Widget build(BuildContext context) {
    final (String title, String subtitle, Color color, IconData icon) =
        switch (state) {
      HydraulicState.dryIdle => (
          'DRY / IDLE',
          hasData
              ? 'Depth ${node.waterDepthCm.toStringAsFixed(1)} cm (${node.fillPercent.toStringAsFixed(0)}%) · Flow ${node.flowLmin.toStringAsFixed(2)} L/min — basin clear.'
              : 'Awaiting ESP32 telemetry from bridge.py or enable Demo Mode.',
          const Color(0xFF10B981),
          Icons.check_circle_outline_rounded,
        ),
      HydraulicState.activeRunoff => (
          'ACTIVE RUNOFF',
          'Draining normally at ${node.flowLmin.toStringAsFixed(2)} L/min (>= ${config.minFlowLmin.toStringAsFixed(2)} L/min).',
          const Color(0xFF38BDF8),
          Icons.water_drop_outlined,
        ),
      HydraulicState.checkingSurcharge => (
          'CHECKING SURCHARGE',
          'Depth ${node.waterDepthCm.toStringAsFixed(1)} cm (> ${config.blockageDepthCm.toStringAsFixed(1)} cm) with low flow — confirming ($blockageSeconds / ${debounceSeconds}s)...',
          const Color(0xFFF59E0B),
          Icons.hourglass_bottom_rounded,
        ),
      HydraulicState.blockageWarning => (
          'BLOCKAGE WARNING',
          'Obstruction confirmed: depth ${node.waterDepthCm.toStringAsFixed(1)} cm with flow ${node.flowLmin.toStringAsFixed(2)} L/min.',
          const Color(0xFFF97316),
          Icons.warning_amber_rounded,
        ),
      HydraulicState.criticalNearOverflow => (
          'CRITICAL: NEAR OVERFLOW',
          'Fill ${node.fillPercent.toStringAsFixed(0)}% (>= ${config.surchargeFillPct.toStringAsFixed(0)}%) with blocked outlet (${node.headroomCm.toStringAsFixed(1)} cm headroom left).',
          const Color(0xFFEF4444),
          Icons.crisis_alert_rounded,
        ),
    };

    final double progress = debounceSeconds > 0
        ? (blockageSeconds / debounceSeconds).clamp(0.0, 1.0)
        : 1.0;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: color, size: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            color: color,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.3,
                          ),
                        ),
                        if (nearOverflow) ...[
                          const SizedBox(width: 8),
                          const _MiniPill(
                            label: 'NEAR OVERFLOW',
                            color: Color(0xFFEF4444),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.white.withValues(alpha: 0.78),
                      ),
                    ),
                  ],
                ),
              ),
              if (!hasData && !demoMode) ...[
                const SizedBox(width: 12),
                FilledButton.icon(
                  onPressed: onEnableDemo,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF38BDF8),
                    foregroundColor: const Color(0xFF090D16),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9),
                    ),
                  ),
                  icon: const Icon(Icons.play_arrow_rounded, size: 17),
                  label: const Text(
                    'Demo Mode',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
                  ),
                ),
              ],
            ],
          ),
          if (state == HydraulicState.checkingSurcharge) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 5,
                backgroundColor: Colors.white.withValues(alpha: 0.1),
                valueColor: AlwaysStoppedAnimation<Color>(color),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _WaterDepthCard extends StatelessWidget {
  final NodeTelemetry node;
  final CalibrationConfig config;
  final bool hasData;

  const _WaterDepthCard({
    required this.node,
    required this.config,
    required this.hasData,
  });

  @override
  Widget build(BuildContext context) {
    final double maxWater =
        config.maxWaterLevelCm > 0 ? config.maxWaterLevelCm : 10.0;
    final double pct = hasData ? node.fillPercent.clamp(0.0, 100.0) : 0.0;
    final Color accent = pct >= config.surchargeFillPct
        ? const Color(0xFFEF4444)
        : (pct >= config.blockageFillPct
            ? const Color(0xFFF97316)
            : const Color(0xFF38BDF8));

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Water Depth',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white.withValues(alpha: 0.7),
                  ),
                ),
                const Spacer(),
                if (hasData)
                  _MiniPill(
                    label: '${pct.toStringAsFixed(0)}%',
                    color: accent,
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              hasData
                  ? '${node.waterDepthCm.toStringAsFixed(1)} / ${maxWater.toStringAsFixed(1)} cm'
                  : '--.- cm',
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w700,
                color: accent,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: hasData ? (pct / 100.0) : 0.0,
                minHeight: 4,
                backgroundColor: Colors.white.withValues(alpha: 0.07),
                valueColor: AlwaysStoppedAnimation<Color>(accent),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              hasData
                  ? 'Headroom: ${node.headroomCm.toStringAsFixed(1)} cm'
                  : 'Max level: ${maxWater.toStringAsFixed(1)} cm',
              style: TextStyle(
                fontSize: 11.5,
                color: Colors.white.withValues(alpha: 0.5),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FlowRateCard extends StatelessWidget {
  final NodeTelemetry node;
  final CalibrationConfig config;
  final bool hasData;

  const _FlowRateCard({
    required this.node,
    required this.config,
    required this.hasData,
  });

  @override
  Widget build(BuildContext context) {
    final bool draining = hasData && node.flowLmin >= config.minFlowLmin;
    final Color accent =
        draining ? const Color(0xFF2DD4BF) : const Color(0xFFA78BFA);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Flow Rate',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white.withValues(alpha: 0.7),
                  ),
                ),
                const Spacer(),
                if (hasData)
                  _MiniPill(
                    label: draining ? 'DRAINING' : 'STAGNANT',
                    color: draining
                        ? const Color(0xFF10B981)
                        : const Color(0xFFA78BFA),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              hasData ? '${node.flowLmin.toStringAsFixed(2)} L/min' : '--.-- L/min',
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w700,
                color: accent,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 10),
            Text(
              hasData
                  ? '${node.pulses} pulses · ${node.frequencyHz.toStringAsFixed(1)} Hz'
                  : 'Threshold: ${config.minFlowLmin.toStringAsFixed(2)} L/min',
              style: TextStyle(
                fontSize: 11.5,
                color: Colors.white.withValues(alpha: 0.65),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'FLOW_PIN GPIO 27 · 7.5 Hz/L·min',
              style: TextStyle(
                fontSize: 11,
                color: Colors.white.withValues(alpha: 0.45),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UltrasonicSensorCard extends StatelessWidget {
  final NodeTelemetry node;
  final CalibrationConfig config;
  final bool hasData;

  const _UltrasonicSensorCard({
    required this.node,
    required this.config,
    required this.hasData,
  });

  @override
  Widget build(BuildContext context) {
    final String distLabel = hasData && node.distanceCm != null
        ? '${node.distanceCm!.toStringAsFixed(1)} / ${node.containerHeightCm.toStringAsFixed(1)} cm'
        : '--.- cm';

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'HC-SR04 Distance',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white.withValues(alpha: 0.7),
                  ),
                ),
                const Spacer(),
                if (node.blindZoneWarning)
                  const _MiniPill(
                    label: 'BLIND ZONE',
                    color: Color(0xFFF59E0B),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              distLabel,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w700,
                color: node.blindZoneWarning
                    ? const Color(0xFFF59E0B)
                    : const Color(0xFF2DD4BF),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '5-ping median · ${config.minValidDistCm.toStringAsFixed(0)}–${config.maxValidDistCm.toStringAsFixed(0)} cm window',
              style: TextStyle(
                fontSize: 11.5,
                color: Colors.white.withValues(alpha: 0.65),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'TRIG GPIO 26 · ECHO GPIO 25',
              style: TextStyle(
                fontSize: 11,
                color: Colors.white.withValues(alpha: 0.45),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DecisionLogicCard extends StatelessWidget {
  final TelemetrySnapshot? snap;
  final NodeTelemetry node;
  final CalibrationConfig config;
  final bool hasData;

  const _DecisionLogicCard({
    required this.snap,
    required this.node,
    required this.config,
    required this.hasData,
  });

  @override
  Widget build(BuildContext context) {
    final bool highFill = hasData && node.waterDepthCm > config.blockageDepthCm;
    final bool lowFlow = hasData && node.flowLmin < config.minFlowLmin;
    final int blockageSec = snap?.blockageSeconds ?? 0;
    final int debounceSec =
        snap?.blockageDebounceSec ?? config.blockageDebounceSec;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'State Logic',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white.withValues(alpha: 0.7),
                  ),
                ),
                const Spacer(),
                _MiniPill(
                  label: '$blockageSec / ${debounceSec}s',
                  color: blockageSec > 0
                      ? const Color(0xFFF97316)
                      : const Color(0xFF10B981),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _RuleRow(
              label:
                  'Depth > ${config.blockageDepthCm.toStringAsFixed(1)} cm',
              active: highFill,
              activeColor: const Color(0xFFF97316),
              hasData: hasData,
            ),
            const SizedBox(height: 7),
            _RuleRow(
              label: 'Flow < ${config.minFlowLmin.toStringAsFixed(2)} L/min',
              active: lowFlow,
              activeColor: const Color(0xFFA78BFA),
              hasData: hasData,
            ),
            const SizedBox(height: 7),
            _RuleRow(
              label:
                  'Overflow >= ${config.surchargeFillPct.toStringAsFixed(0)}%',
              active: hasData && node.fillPercent >= config.surchargeFillPct,
              activeColor: const Color(0xFFEF4444),
              hasData: hasData,
            ),
          ],
        ),
      ),
    );
  }
}

class _RuleRow extends StatelessWidget {
  final String label;
  final bool active;
  final Color activeColor;
  final bool hasData;

  const _RuleRow({
    required this.label,
    required this.active,
    required this.activeColor,
    required this.hasData,
  });

  @override
  Widget build(BuildContext context) {
    final Color c = !hasData
        ? Colors.white38
        : (active ? activeColor : const Color(0xFF10B981));
    return Row(
      children: [
        Container(
          width: 6,
          height: 6,
          decoration: BoxDecoration(color: c, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              color: Colors.white.withValues(alpha: active ? 0.92 : 0.6),
            ),
          ),
        ),
        Text(
          !hasData ? '--' : (active ? 'YES' : 'NO'),
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            color: c,
          ),
        ),
      ],
    );
  }
}

class _SerialFeedCard extends StatelessWidget {
  final NodeTelemetry node;
  final bool hasData;

  const _SerialFeedCard({required this.node, required this.hasData});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            _MiniPill(
              label: node.port ?? 'NO PORT',
              color: hasData ? const Color(0xFF38BDF8) : Colors.white54,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                node.rawLine ??
                    'Waiting for 115200 baud serial line from hello_iot/src/main.cpp...',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11.5,
                  color: Colors.white.withValues(alpha: 0.78),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniPill extends StatelessWidget {
  final String label;
  final Color color;

  const _MiniPill({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}

class _AlertLogCard extends StatelessWidget {
  final List<BlockageIncident> incidents;
  final VoidCallback onExportCsv;

  const _AlertLogCard({
    required this.incidents,
    required this.onExportCsv,
  });

  @override
  Widget build(BuildContext context) {
    final int activeCount = incidents.where((i) => i.active).length;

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
                    'Incident Log',
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                  ),
                ),
                if (incidents.isNotEmpty) ...[
                  _MiniPill(
                    label: activeCount > 0
                        ? '$activeCount ACTIVE'
                        : '${incidents.length} RESOLVED',
                    color: activeCount > 0
                        ? const Color(0xFFEF4444)
                        : const Color(0xFF10B981),
                  ),
                  const SizedBox(width: 10),
                ],
                OutlinedButton.icon(
                  onPressed: onExportCsv,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9),
                    ),
                  ),
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label:
                      const Text('Export CSV', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (incidents.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Text(
                  'No blockage incidents recorded in this session.',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Colors.white.withValues(alpha: 0.5),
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
                        headingRowColor: WidgetStateProperty.all(
                          Colors.white.withValues(alpha: 0.03),
                        ),
                        columns: const [
                          DataColumn(label: Text('ID')),
                          DataColumn(label: Text('Started')),
                          DataColumn(label: Text('Severity')),
                          DataColumn(label: Text('Peak Depth')),
                          DataColumn(label: Text('Min Flow')),
                          DataColumn(label: Text('Duration')),
                          DataColumn(label: Text('Status')),
                        ],
                        rows: incidents.map((inc) {
                          final Color statusColor = inc.active
                              ? const Color(0xFFEF4444)
                              : const Color(0xFF10B981);
                          return DataRow(
                            cells: [
                              DataCell(
                                Text(
                                  inc.id,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600),
                                ),
                              ),
                              DataCell(
                                Text(inc.startedAt
                                    .toLocal()
                                    .toString()
                                    .split('.')
                                    .first),
                              ),
                              DataCell(Text(inc.severity)),
                              DataCell(
                                  Text('${inc.peakDepthCm.toStringAsFixed(1)} cm')),
                              DataCell(
                                Text(
                                    '${inc.minFlowLmin.toStringAsFixed(2)} L/min'),
                              ),
                              DataCell(
                                Text(
                                    '${inc.durationSeconds.toStringAsFixed(0)} s'),
                              ),
                              DataCell(
                                _MiniPill(
                                  label: inc.active
                                      ? (inc.nearOverflow
                                          ? 'ACTIVE (NEAR OVERFLOW)'
                                          : 'ACTIVE')
                                      : 'RESOLVED',
                                  color: statusColor,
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
