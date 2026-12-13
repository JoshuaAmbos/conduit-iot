import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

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

String _pdfEscape(String input) {
  final StringBuffer out = StringBuffer();
  for (final int code in input.codeUnits) {
    if (code == 0x5C || code == 0x28 || code == 0x29) {
      out.write('\\');
      out.writeCharCode(code);
    } else if (code >= 0x20 && code <= 0x7E) {
      out.writeCharCode(code);
    } else {
      out.write('?');
    }
  }
  return out.toString();
}

String _formatLocalTimestamp(DateTime dt) {
  final DateTime local = dt.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
}

/// Generates a standards-compliant PDF 1.4 report of blockage/overflow incidents.
Uint8List buildIncidentsPdf(List<BlockageIncident> incidents) {
  const int rowsPerPage = 32;
  final List<List<BlockageIncident>> pages = [];
  if (incidents.isEmpty) {
    pages.add(const []);
  } else {
    for (int i = 0; i < incidents.length; i += rowsPerPage) {
      pages.add(
        incidents.sublist(i, math.min(i + rowsPerPage, incidents.length)),
      );
    }
  }

  final List<String> objects = List<String>.filled(4 + pages.length * 2, '');
  objects[0] = '<< /Type /Catalog /Pages 2 0 R >>';
  objects[2] = '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>';
  objects[3] = '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>';

  final List<int> pageObjIds = [];
  final String generatedAt = _formatLocalTimestamp(DateTime.now());

  for (int p = 0; p < pages.length; p++) {
    final int streamObjId = 5 + p * 2;
    final int pageObjId = 6 + p * 2;
    pageObjIds.add(pageObjId);

    final StringBuffer cs = StringBuffer();
    // Title & metadata
    cs.writeln('BT');
    cs.writeln('/F2 15 Tf');
    cs.writeln('48 744 Td');
    cs.writeln('(Conduit - Incident Log) Tj');
    cs.writeln('0 -18 Td');
    cs.writeln('/F1 9 Tf');
    cs.writeln(
      '(${_pdfEscape("Generated: $generatedAt   |   Total Incidents: ${incidents.length}   |   Page ${p + 1} of ${pages.length}")}) Tj',
    );
    cs.writeln('ET');

    // Divider line
    cs.writeln('0.8 w');
    cs.writeln('48 716 m 564 716 l S');

    // Table header
    cs.writeln('BT');
    cs.writeln('/F2 9.5 Tf');
    cs.writeln('48 698 Td (Timestamp) Tj');
    cs.writeln('135 0 Td (Status / Event) Tj');
    cs.writeln('195 0 Td (Peak Level) Tj');
    cs.writeln('95 0 Td (Flow Rate) Tj');
    cs.writeln('ET');

    cs.writeln('0.5 w');
    cs.writeln('48 690 m 564 690 l S');

    final List<BlockageIncident> pageRows = pages[p];
    if (pageRows.isEmpty) {
      cs.writeln('BT');
      cs.writeln('/F1 10 Tf');
      cs.writeln('48 670 Td');
      cs.writeln('(No incidents recorded.) Tj');
      cs.writeln('ET');
    } else {
      double y = 672;
      for (final BlockageIncident inc in pageRows) {
        final String ts = _pdfEscape(_formatLocalTimestamp(inc.startedAt));
        final String sev = _pdfEscape(inc.severity);
        final String depth =
            _pdfEscape('${inc.peakDepthCm.clamp(0.0, 10.0).toStringAsFixed(1)} cm');
        final String flow =
            _pdfEscape('${inc.minFlowLmin.toStringAsFixed(2)} L/min');
        final String yStr = y.toStringAsFixed(0);

        cs.writeln('BT');
        cs.writeln('/F1 9 Tf');
        cs.writeln('48 $yStr Td ($ts) Tj');
        cs.writeln('135 0 Td ($sev) Tj');
        cs.writeln('195 0 Td ($depth) Tj');
        cs.writeln('95 0 Td ($flow) Tj');
        cs.writeln('ET');
        y -= 18;
      }
    }

    final String streamStr = cs.toString();
    final int streamLen = ascii.encode(streamStr).length;
    objects[streamObjId - 1] =
        '<< /Length $streamLen >>\nstream\n${streamStr}endstream';
    objects[pageObjId - 1] =
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
        '/Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> '
        '/Contents $streamObjId 0 R >>';
  }

  final String kidsRefs = pageObjIds.map((id) => '$id 0 R').join(' ');
  objects[1] =
      '<< /Type /Pages /Kids [$kidsRefs] /Count ${pageObjIds.length} >>';

  final BytesBuilder builder = BytesBuilder();
  builder.add(ascii.encode('%PDF-1.4\n'));

  final List<int> offsets = [];
  for (int i = 0; i < objects.length; i++) {
    offsets.add(builder.length);
    builder.add(ascii.encode('${i + 1} 0 obj\n${objects[i]}\nendobj\n'));
  }

  final int xrefOffset = builder.length;
  builder.add(ascii.encode('xref\n'));
  builder.add(ascii.encode('0 ${objects.length + 1}\n'));
  builder.add(ascii.encode('0000000000 65535 f \n'));
  for (final int off in offsets) {
    builder.add(ascii.encode('${off.toString().padLeft(10, '0')} 00000 n \n'));
  }
  builder.add(
    ascii.encode(
      'trailer\n'
      '<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
      'startxref\n'
      '$xrefOffset\n'
      '%%EOF\n',
    ),
  );
  return builder.toBytes();
}
