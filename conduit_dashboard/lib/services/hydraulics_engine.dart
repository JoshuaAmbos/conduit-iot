import 'dart:math' as math;

import '../models/telemetry.dart';

/// Local catch-basin hydraulic simulator matching hello_iot/src/main.cpp.
class LocalHydraulicsSimulator {
  int _blockageSeconds = 0;
  final List<BlockageIncident> _incidents = [];
  int _incidentCounter = 0;
  int _tick = 0;

  void resetDebounce() {
    _blockageSeconds = 0;
  }

  TelemetrySnapshot nextSimulatedSnapshot({
    required DemoPreset preset,
    required CalibrationConfig config,
  }) {
    _tick++;
    final DateTime now = DateTime.now();

    final double containerH =
        config.containerHeightCm > 0 ? config.containerHeightCm : 20.0;
    final double maxWater =
        config.maxWaterLevelCm > 0 ? config.maxWaterLevelCm : 10.0;

    double depth;
    double targetFlow;

    switch (preset) {
      case DemoPreset.dryIdle:
        depth = math.max(0.0, 0.4 + 0.3 * math.sin(_tick * 0.4));
        targetFlow = 0.00;
      case DemoPreset.activeRunoff:
        depth = math.min(maxWater, 2.8 + 0.8 * math.sin(_tick * 0.35));
        targetFlow = 2.80 + 0.65 * math.sin(_tick * 0.35);
      case DemoPreset.blockageWarning:
        depth = math.min(maxWater, 5.6 + 0.5 * math.sin(_tick * 0.3));
        targetFlow = 0.13;
      case DemoPreset.nearOverflow:
        depth = math.min(maxWater, 8.4 + 0.4 * math.sin(_tick * 0.3));
        targetFlow = 0.00;
    }

    final double roundedDepth =
        double.parse(depth.clamp(0.0, maxWater).toStringAsFixed(1));
    final double headroom = double.parse(
      (maxWater - roundedDepth).clamp(0.0, maxWater).toStringAsFixed(1),
    );
    final double fillPct =
        double.parse(((roundedDepth / maxWater) * 100.0).toStringAsFixed(1));
    final double filteredDist = double.parse(
      (containerH - roundedDepth).clamp(0.0, containerH).toStringAsFixed(1),
    );

    final int pulses =
        (targetFlow * config.flowCalibrationFactor).round().clamp(0, 9999);
    final double freqHz = pulses.toDouble();
    final double roundedFlow = double.parse(
      (freqHz / config.flowCalibrationFactor).toStringAsFixed(2),
    );

    final bool blindZone = filteredDist < config.minValidDistCm ||
        filteredDist > config.maxValidDistCm;

    HydraulicState state;
    bool nearOverflow = false;

    if (roundedDepth > config.blockageDepthCm &&
        roundedFlow < config.minFlowLmin) {
      _blockageSeconds++;
      if (_blockageSeconds >= config.blockageDebounceSec) {
        if (fillPct >= config.surchargeFillPct) {
          state = HydraulicState.criticalNearOverflow;
          nearOverflow = true;
        } else {
          state = HydraulicState.blockageWarning;
        }
        _upsertActiveIncident(
          now: now,
          depthCm: roundedDepth,
          flowLmin: roundedFlow,
          severity: nearOverflow
              ? 'CRITICAL: NEAR OVERFLOW'
              : 'BLOCKAGE WARNING',
          nearOverflow: nearOverflow,
        );
      } else {
        state = HydraulicState.checkingSurcharge;
        nearOverflow = fillPct >= config.surchargeFillPct;
      }
    } else if (roundedFlow >= config.minFlowLmin) {
      _blockageSeconds = 0;
      _closeActiveIncident(now);
      state = HydraulicState.activeRunoff;
    } else {
      _blockageSeconds = 0;
      _closeActiveIncident(now);
      state = HydraulicState.dryIdle;
    }

    final String statusLabel = switch (state) {
      HydraulicState.dryIdle => 'DRY / IDLE',
      HydraulicState.activeRunoff => 'ACTIVE RUNOFF',
      HydraulicState.checkingSurcharge => 'CHECKING SURCHARGE',
      HydraulicState.blockageWarning => 'BLOCKAGE WARNING',
      HydraulicState.criticalNearOverflow => 'CRITICAL: NEAR OVERFLOW',
    };

    final String rawLine =
        'Dist: ${filteredDist.toStringAsFixed(1)} / '
        '${containerH.toStringAsFixed(1)} cm | '
        'Depth: ${roundedDepth.toStringAsFixed(1)} cm (${fillPct.toStringAsFixed(0)}%) | '
        'Flow: ${roundedFlow.toStringAsFixed(2)} L/min ($pulses pulses) | '
        'Status: $statusLabel';

    return TelemetrySnapshot(
      timestamp: now,
      state: state,
      nearOverflow: nearOverflow,
      blockageSeconds: _blockageSeconds,
      blockageDebounceSec: config.blockageDebounceSec,
      node: NodeTelemetry(
        port: 'SIM-USB0',
        connected: true,
        rawPingCm: null,
        pingTimeout: false,
        distanceCm: filteredDist,
        pulses: pulses,
        frequencyHz: freqHz,
        waterDepthCm: roundedDepth,
        containerHeightCm: containerH,
        maxWaterLevelCm: maxWater,
        headroomCm: headroom,
        fillPercent: fillPct,
        flowLmin: roundedFlow,
        reportedStatus: statusLabel,
        rawLine: rawLine,
        blindZoneWarning: blindZone,
        sensorType: 'HC-SR04',
      ),
      incidents: List.unmodifiable(_incidents),
    );
  }

  void _upsertActiveIncident({
    required DateTime now,
    required double depthCm,
    required double flowLmin,
    required String severity,
    required bool nearOverflow,
  }) {
    if (_incidents.isNotEmpty && _incidents.first.active) {
      final BlockageIncident current = _incidents.first;
      _incidents[0] = BlockageIncident(
        id: current.id,
        startedAt: current.startedAt,
        endedAt: null,
        peakDepthCm: math.max(current.peakDepthCm, depthCm),
        minFlowLmin: math.min(current.minFlowLmin, flowLmin),
        durationSeconds:
            now.difference(current.startedAt).inMilliseconds / 1000.0,
        severity: severity,
        nearOverflow: current.nearOverflow || nearOverflow,
        active: true,
      );
      return;
    }

    _incidentCounter++;
    _incidents.insert(
      0,
      BlockageIncident(
        id: 'SIM-${_incidentCounter.toString().padLeft(4, '0')}',
        startedAt: now,
        peakDepthCm: depthCm,
        minFlowLmin: flowLmin,
        durationSeconds: _blockageSeconds.toDouble(),
        severity: severity,
        nearOverflow: nearOverflow,
        active: true,
      ),
    );
  }

  void _closeActiveIncident(DateTime now) {
    if (_incidents.isEmpty || !_incidents.first.active) return;
    final BlockageIncident current = _incidents.first;
    _incidents[0] = BlockageIncident(
      id: current.id,
      startedAt: current.startedAt,
      endedAt: now,
      peakDepthCm: current.peakDepthCm,
      minFlowLmin: current.minFlowLmin,
      durationSeconds:
          now.difference(current.startedAt).inMilliseconds / 1000.0,
      severity: current.severity,
      nearOverflow: current.nearOverflow,
      active: false,
    );
  }
}

String buildIncidentsCsv(List<BlockageIncident> incidents) {
  final StringBuffer buffer = StringBuffer();
  buffer.writeln(
    'incident_id,started_at,ended_at,severity,peak_depth_cm,min_flow_lmin,duration_seconds,near_overflow,status',
  );
  for (final BlockageIncident inc in incidents) {
    buffer.writeln(
      '${inc.id},'
      '${inc.startedAt.toIso8601String()},'
      '${inc.endedAt?.toIso8601String() ?? ''},'
      '"${inc.severity}",'
      '${inc.peakDepthCm.toStringAsFixed(1)},'
      '${inc.minFlowLmin.toStringAsFixed(2)},'
      '${inc.durationSeconds.toStringAsFixed(1)},'
      '${inc.nearOverflow ? 'YES' : 'NO'},'
      '${inc.active ? 'ACTIVE' : 'RESOLVED'}',
    );
  }
  return buffer.toString();
}
