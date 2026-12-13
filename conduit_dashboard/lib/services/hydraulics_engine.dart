import 'dart:math' as math;

import '../models/telemetry.dart';

/// Local catch-basin hydraulic simulator matching conduit/src/main.cpp.
class LocalHydraulicsSimulator {
  int _blockageSeconds = 0;
  final List<BlockageIncident> _incidents = [];
  int _incidentCounter = 0;
  int _tick = 0;
  double? _smoothedDist;

  void resetDebounce() {
    _blockageSeconds = 0;
  }

  void resetFilter() {
    _smoothedDist = null;
  }

  void clearIncidents() {
    _incidents.clear();
  }

  TelemetrySnapshot nextSimulatedSnapshot({
    required DemoPreset preset,
    required CalibrationConfig config,
  }) {
    _tick++;
    final DateTime now = DateTime.now();

    final double mountH =
        config.containerHeightCm > 0 ? config.containerHeightCm : 20.0;
    final double maxWater =
        config.maxWaterLevelCm > 0 ? config.maxWaterLevelCm : 10.0;

    final bool isCalibrated = preset != DemoPreset.uncalibrated;
    double targetDepth;
    double targetFlow;

    switch (preset) {
      case DemoPreset.uncalibrated:
        targetDepth = 0.0;
        targetFlow = 0.00;
      case DemoPreset.dryIdle:
        targetDepth = 0.0;
        targetFlow = 0.00;
      case DemoPreset.activeRunoff:
        targetDepth = math.min(maxWater, 2.8 + 0.7 * math.sin(_tick * 0.35));
        targetFlow = 2.60 + 0.60 * math.sin(_tick * 0.35);
      case DemoPreset.blockageWarning:
        targetDepth = math.min(maxWater, 5.6 + 0.4 * math.sin(_tick * 0.3));
        targetFlow = 0.13;
      case DemoPreset.nearOverflow:
        targetDepth = math.min(maxWater, 8.6 + 0.35 * math.sin(_tick * 0.3));
        targetFlow = 0.00;
      case DemoPreset.overflow:
        targetDepth = maxWater + 1.4 + 0.3 * math.sin(_tick * 0.3);
        targetFlow = 0.00;
    }

    final double targetAirGap = math.max(2.0, mountH - targetDepth);
    _smoothedDist ??= targetAirGap;
    final double nextSmoothed = (config.emaAlpha * targetAirGap) +
        ((1.0 - config.emaAlpha) * _smoothedDist!);
    if ((nextSmoothed - _smoothedDist!).abs() >= config.jitterDeadbandCm ||
        preset == DemoPreset.dryIdle) {
      _smoothedDist = nextSmoothed;
    }
    final double filteredDist =
        double.parse(math.max(0.0, _smoothedDist!).toStringAsFixed(1));

    double rawDepth = math.max(0.0, mountH - filteredDist);
    if (rawDepth <= config.jitterDeadbandCm) {
      rawDepth = 0.0;
    }
    rawDepth = double.parse(rawDepth.toStringAsFixed(1));

    final double clampedDepth =
        double.parse(rawDepth.clamp(0.0, maxWater).toStringAsFixed(1));
    final double headroom = double.parse(
      (maxWater - clampedDepth).clamp(0.0, maxWater).toStringAsFixed(1),
    );
    final double fillPct =
        double.parse(((clampedDepth / maxWater) * 100.0).toStringAsFixed(1));

    final int pulses =
        (targetFlow * config.flowCalibrationFactor).round().clamp(0, 9999);
    final double freqHz = pulses.toDouble();
    final double roundedFlow = double.parse(
      (freqHz / config.flowCalibrationFactor).toStringAsFixed(2),
    );

    final bool pingTimeout = (_tick % 13 == 0);
    double? rawPingCm;
    int rawEchoUs;
    String rawUsStr;
    if (pingTimeout) {
      rawPingCm = null;
      rawEchoUs = 0;
      rawUsStr = 'TIMEOUT (0 us)';
    } else {
      final double jitter = 0.45 * math.sin(_tick * 1.9);
      rawPingCm = double.parse(
        math.max(2.0, filteredDist + jitter).toStringAsFixed(1),
      );
      rawEchoUs = ((rawPingCm * 2.0) / 0.0343).round();
      rawUsStr = '${rawPingCm.toStringAsFixed(1)} cm ($rawEchoUs us)';
    }

    final bool blindZone = filteredDist < config.minValidDistCm ||
        filteredDist > config.maxValidDistCm;

    HydraulicState state;
    bool nearOverflow = false;
    bool overflow = false;

    if (!isCalibrated) {
      _blockageSeconds = 0;
      _closeActiveIncident(now);
      state = HydraulicState.uncalibrated;
    } else if (rawDepth > maxWater) {
      _blockageSeconds = config.blockageDebounceSec;
      nearOverflow = true;
      overflow = true;
      state = HydraulicState.criticalOverflow;
      _upsertActiveIncident(
        now: now,
        depthCm: rawDepth,
        flowLmin: roundedFlow,
        severity: 'CRITICAL: OVERFLOW (> 10 CM)',
        nearOverflow: true,
        overflow: true,
      );
    } else if (clampedDepth > config.blockageDepthCm &&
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
          depthCm: rawDepth,
          flowLmin: roundedFlow,
          severity: nearOverflow
              ? 'CRITICAL: NEAR OVERFLOW'
              : 'BLOCKAGE WARNING',
          nearOverflow: nearOverflow,
          overflow: false,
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
      HydraulicState.uncalibrated => 'UNCALIBRATED (PRESS RST)',
      HydraulicState.dryIdle => 'DRY / IDLE',
      HydraulicState.activeRunoff => 'ACTIVE RUNOFF',
      HydraulicState.checkingSurcharge => 'CHECKING SURCHARGE',
      HydraulicState.blockageWarning => 'BLOCKAGE WARNING',
      HydraulicState.criticalNearOverflow => 'CRITICAL: NEAR OVERFLOW',
      HydraulicState.criticalOverflow => 'CRITICAL: OVERFLOW (> 10 CM)',
    };

    final String rawLine =
        '[RAW] US: $rawUsStr | '
        'Flow: $pulses pulses (${freqHz.toStringAsFixed(1)} Hz)  ||  '
        '[CALC] AirGap: ${filteredDist.toStringAsFixed(1)} / '
        '${mountH.toStringAsFixed(1)} cm | '
        'Depth: ${rawDepth.toStringAsFixed(1)} / '
        '${maxWater.toStringAsFixed(0)} cm (${fillPct.toStringAsFixed(0)}%) | '
        'Flow: ${roundedFlow.toStringAsFixed(2)} L/min | '
        'Status: $statusLabel';

    return TelemetrySnapshot(
      timestamp: now,
      state: state,
      nearOverflow: nearOverflow,
      overflow: overflow,
      blockageSeconds: _blockageSeconds,
      blockageDebounceSec: config.blockageDebounceSec,
      node: NodeTelemetry(
        port: 'SIM-USB0',
        connected: true,
        isCalibrated: isCalibrated,
        calibratedMountHeightCm: mountH,
        calibrationMessage: isCalibrated
            ? 'SUCCESS! Calibrated Mount Height: ${mountH.toStringAsFixed(1)} cm '
                '(${maxWater.toStringAsFixed(1)} cm overflow triggers when air gap < '
                '${config.overflowAirGapCm.toStringAsFixed(1)} cm)'
            : 'ERROR: Calibration failed! Mount HC-SR04 >= ${config.minRequiredMountCm.toStringAsFixed(1)} cm above empty floor and press RST.',
        rawPingCm: rawPingCm,
        rawEchoUs: rawEchoUs,
        pingTimeout: pingTimeout,
        distanceCm: filteredDist,
        pulses: pulses,
        frequencyHz: freqHz,
        rawWaterDepthCm: rawDepth,
        waterDepthCm: clampedDepth,
        containerHeightCm: mountH,
        maxWaterLevelCm: maxWater,
        overflowAirGapCm: config.overflowAirGapCm,
        headroomCm: headroom,
        fillPercent: fillPct,
        flowLmin: roundedFlow,
        reportedStatus: statusLabel,
        rawLine: rawLine,
        blindZoneWarning: blindZone,
        overflowActive: overflow,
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
    required bool overflow,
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
        overflow: current.overflow || overflow,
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
        overflow: overflow,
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
      overflow: current.overflow,
      active: false,
    );
  }
}

String buildIncidentsCsv(List<BlockageIncident> incidents) {
  final StringBuffer buffer = StringBuffer();
  buffer.writeln(
    'incident_id,started_at,ended_at,severity,peak_depth_cm,min_flow_lmin,duration_seconds,near_overflow,overflow,status',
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
      '${inc.overflow ? 'YES' : 'NO'},'
      '${inc.active ? 'ACTIVE' : 'RESOLVED'}',
    );
  }
  return buffer.toString();
}
