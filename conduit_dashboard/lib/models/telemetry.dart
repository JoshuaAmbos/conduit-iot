enum HydraulicState {
  uncalibrated,
  dryIdle,
  activeRunoff,
  checkingSurcharge,
  blockageWarning,
  criticalNearOverflow,
  criticalOverflow,
}

enum DemoPreset {
  dryIdle,
  activeRunoff,
  blockageWarning,
  nearOverflow,
  overflow,
  uncalibrated,
}

class CalibrationConfig {
  final double containerHeightCm;
  final double maxWaterLevelCm;
  final double blockageFillPct;
  final double surchargeFillPct;
  final double minFlowLmin;
  final int blockageDebounceSec;
  final double minValidDistCm;
  final double maxValidDistCm;
  final int numSamples;
  final int sampleIntervalMs;
  final double emaAlpha;
  final double jitterDeadbandCm;
  final double flowCalibrationFactor;
  final int echoTimeoutUs;

  const CalibrationConfig({
    this.containerHeightCm = 20.0,
    this.maxWaterLevelCm = 10.0,
    this.blockageFillPct = 40.0,
    this.surchargeFillPct = 80.0,
    this.minFlowLmin = 0.50,
    this.blockageDebounceSec = 3,
    this.minValidDistCm = 2.0,
    this.maxValidDistCm = 400.0,
    this.numSamples = 7,
    this.sampleIntervalMs = 50,
    this.emaAlpha = 0.35,
    this.jitterDeadbandCm = 0.30,
    this.flowCalibrationFactor = 7.5,
    this.echoTimeoutUs = 30000,
  });

  double get minRequiredMountCm => minValidDistCm + maxWaterLevelCm;
  double get overflowAirGapCm =>
      (containerHeightCm - maxWaterLevelCm).clamp(0.0, double.infinity);
  double get blockageDepthCm => maxWaterLevelCm * (blockageFillPct / 100.0);
  double get surchargeDepthCm => maxWaterLevelCm * (surchargeFillPct / 100.0);

  CalibrationConfig copyWith({
    double? containerHeightCm,
    double? maxWaterLevelCm,
    double? blockageFillPct,
    double? surchargeFillPct,
    double? minFlowLmin,
    int? blockageDebounceSec,
  }) {
    return CalibrationConfig(
      containerHeightCm: containerHeightCm ?? this.containerHeightCm,
      maxWaterLevelCm: maxWaterLevelCm ?? this.maxWaterLevelCm,
      blockageFillPct: blockageFillPct ?? this.blockageFillPct,
      surchargeFillPct: surchargeFillPct ?? this.surchargeFillPct,
      minFlowLmin: minFlowLmin ?? this.minFlowLmin,
      blockageDebounceSec: blockageDebounceSec ?? this.blockageDebounceSec,
      minValidDistCm: minValidDistCm,
      maxValidDistCm: maxValidDistCm,
      numSamples: numSamples,
      sampleIntervalMs: sampleIntervalMs,
      emaAlpha: emaAlpha,
      jitterDeadbandCm: jitterDeadbandCm,
      flowCalibrationFactor: flowCalibrationFactor,
      echoTimeoutUs: echoTimeoutUs,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'container_height_cm': containerHeightCm,
      'max_water_level_cm': maxWaterLevelCm,
      'blockage_fill_pct': blockageFillPct,
      'surcharge_fill_pct': surchargeFillPct,
      'min_flow_lmin': minFlowLmin,
      'blockage_debounce_sec': blockageDebounceSec,
    };
  }

  factory CalibrationConfig.fromJson(Map<String, dynamic> json) {
    return CalibrationConfig(
      containerHeightCm: _toDouble(json['container_height_cm'], 20.0),
      maxWaterLevelCm: _toDouble(json['max_water_level_cm'], 10.0),
      blockageFillPct: _toDouble(json['blockage_fill_pct'], 40.0),
      surchargeFillPct: _toDouble(json['surcharge_fill_pct'], 80.0),
      minFlowLmin: _toDouble(json['min_flow_lmin'], 0.50),
      blockageDebounceSec:
          (json['blockage_debounce_sec'] as num?)?.toInt() ?? 3,
      minValidDistCm: _toDouble(json['min_valid_dist_cm'], 2.0),
      maxValidDistCm: _toDouble(json['max_valid_dist_cm'], 400.0),
      numSamples: (json['num_samples'] as num?)?.toInt() ?? 7,
      sampleIntervalMs: (json['sample_interval_ms'] as num?)?.toInt() ?? 50,
      emaAlpha: _toDouble(json['ema_alpha'], 0.35),
      jitterDeadbandCm: _toDouble(json['jitter_deadband_cm'], 0.30),
      flowCalibrationFactor: _toDouble(json['flow_calibration_factor'], 7.5),
      echoTimeoutUs: (json['echo_timeout_us'] as num?)?.toInt() ?? 30000,
    );
  }
}

class NodeTelemetry {
  final String? port;
  final bool connected;
  final bool isCalibrated;
  final double calibratedMountHeightCm;
  final String? calibrationMessage;
  final double? rawPingCm;
  final int? rawEchoUs;
  final bool pingTimeout;
  final double? distanceCm;
  final int pulses;
  final double frequencyHz;
  final double rawWaterDepthCm;
  final double waterDepthCm;
  final double containerHeightCm;
  final double maxWaterLevelCm;
  final double overflowAirGapCm;
  final double headroomCm;
  final double fillPercent;
  final double flowLmin;
  final String? reportedStatus;
  final String? rawLine;
  final bool blindZoneWarning;
  final bool overflowActive;
  final String sensorType;
  final String? error;

  const NodeTelemetry({
    this.port,
    required this.connected,
    this.isCalibrated = true,
    this.calibratedMountHeightCm = 20.0,
    this.calibrationMessage,
    this.rawPingCm,
    this.rawEchoUs,
    this.pingTimeout = false,
    this.distanceCm,
    this.pulses = 0,
    this.frequencyHz = 0.0,
    this.rawWaterDepthCm = 0.0,
    required this.waterDepthCm,
    this.containerHeightCm = 20.0,
    this.maxWaterLevelCm = 10.0,
    this.overflowAirGapCm = 10.0,
    this.headroomCm = 10.0,
    this.fillPercent = 0.0,
    required this.flowLmin,
    this.reportedStatus,
    this.rawLine,
    required this.blindZoneWarning,
    this.overflowActive = false,
    this.sensorType = 'HC-SR04',
    this.error,
  });

  factory NodeTelemetry.empty() {
    return const NodeTelemetry(
      connected: false,
      isCalibrated: true,
      calibratedMountHeightCm: 20.0,
      rawPingCm: null,
      rawEchoUs: null,
      pingTimeout: false,
      distanceCm: null,
      pulses: 0,
      frequencyHz: 0.0,
      rawWaterDepthCm: 0.0,
      waterDepthCm: 0.0,
      containerHeightCm: 20.0,
      maxWaterLevelCm: 10.0,
      overflowAirGapCm: 10.0,
      headroomCm: 10.0,
      fillPercent: 0.0,
      flowLmin: 0.0,
      blindZoneWarning: false,
      overflowActive: false,
      sensorType: 'HC-SR04',
    );
  }

  factory NodeTelemetry.fromJson(Map<String, dynamic> json) {
    final double depth = _toDouble(json['water_depth_cm'], 0.0);
    final double rawDepth = _toDouble(json['raw_water_depth_cm'], depth);
    final double containerH = _toDouble(json['container_height_cm'], 20.0);
    final double mountH =
        _toDouble(json['calibrated_mount_height_cm'], containerH);
    final double maxWater = _toDouble(json['max_water_level_cm'], 10.0);
    final double fallbackPct =
        maxWater > 0 ? (depth / maxWater * 100.0).clamp(0.0, 100.0) : 0.0;
    final double fallbackHeadroom =
        (maxWater - depth).clamp(0.0, maxWater);
    final double fallbackOverflowAirGap =
        (mountH - maxWater).clamp(0.0, double.infinity);

    return NodeTelemetry(
      port: json['port'] as String?,
      connected: json['connected'] == true,
      isCalibrated: json['is_calibrated'] != false,
      calibratedMountHeightCm: mountH,
      calibrationMessage: json['calibration_message'] as String?,
      rawPingCm: _toNullableDouble(json['raw_ping_cm']),
      rawEchoUs: (json['raw_echo_us'] as num?)?.toInt(),
      pingTimeout: json['ping_timeout'] == true,
      distanceCm: _toNullableDouble(json['distance_cm']),
      pulses: (json['pulses'] as num?)?.toInt() ?? 0,
      frequencyHz: _toDouble(json['frequency_hz'], 0.0),
      rawWaterDepthCm: rawDepth,
      waterDepthCm: depth,
      containerHeightCm: containerH,
      maxWaterLevelCm: maxWater,
      overflowAirGapCm:
          _toDouble(json['overflow_air_gap_cm'], fallbackOverflowAirGap),
      headroomCm: _toDouble(json['headroom_cm'], fallbackHeadroom),
      fillPercent: _toDouble(json['fill_percent'], fallbackPct),
      flowLmin: _toDouble(json['flow_lmin'], 0.0),
      reportedStatus: json['reported_status'] as String?,
      rawLine: json['raw_line'] as String?,
      blindZoneWarning: json['blind_zone_warning'] == true,
      overflowActive: json['overflow_active'] == true,
      sensorType: (json['sensor_type'] as String?) ?? 'HC-SR04',
      error: json['error'] as String?,
    );
  }
}

class HydraulicHistoryPoint {
  final int index;
  final DateTime time;
  final double depthCm;
  final double clampedDepthCm;
  final double fillPercent;
  final double flowLmin;
  final double frequencyHz;
  final double? distanceCm;
  final double? rawPingCm;

  const HydraulicHistoryPoint({
    required this.index,
    required this.time,
    required this.depthCm,
    required this.clampedDepthCm,
    required this.fillPercent,
    required this.flowLmin,
    required this.frequencyHz,
    this.distanceCm,
    this.rawPingCm,
  });
}

class BlockageIncident {
  final String id;
  final DateTime startedAt;
  final DateTime? endedAt;
  final double peakDepthCm;
  final double minFlowLmin;
  final double durationSeconds;
  final String severity;
  final bool nearOverflow;
  final bool overflow;
  final bool active;

  const BlockageIncident({
    required this.id,
    required this.startedAt,
    this.endedAt,
    required this.peakDepthCm,
    required this.minFlowLmin,
    required this.durationSeconds,
    required this.severity,
    required this.nearOverflow,
    this.overflow = false,
    required this.active,
  });

  factory BlockageIncident.fromJson(Map<String, dynamic> json) {
    return BlockageIncident(
      id: (json['id'] as String?) ?? 'INC-0000',
      startedAt: DateTime.tryParse((json['started_at'] as String?) ?? '') ??
          DateTime.now(),
      endedAt: json['ended_at'] != null
          ? DateTime.tryParse(json['ended_at'] as String)
          : null,
      peakDepthCm: _toDouble(json['peak_depth_cm'], 0.0),
      minFlowLmin: _toDouble(json['min_flow_lmin'], 0.0),
      durationSeconds: _toDouble(json['duration_seconds'], 0.0),
      severity: (json['severity'] as String?) ?? 'BLOCKAGE WARNING',
      nearOverflow: json['near_overflow'] == true,
      overflow: json['overflow'] == true,
      active: json['active'] == true,
    );
  }
}

class TelemetrySnapshot {
  final DateTime timestamp;
  final HydraulicState state;
  final bool nearOverflow;
  final bool overflow;
  final int blockageSeconds;
  final int blockageDebounceSec;
  final NodeTelemetry node;
  final CalibrationConfig? config;
  final List<BlockageIncident> incidents;

  const TelemetrySnapshot({
    required this.timestamp,
    required this.state,
    required this.nearOverflow,
    required this.overflow,
    required this.blockageSeconds,
    required this.blockageDebounceSec,
    required this.node,
    this.config,
    required this.incidents,
  });

  factory TelemetrySnapshot.fromJson(Map<String, dynamic> json) {
    final String rawState = (json['state'] as String?) ?? 'DRY / IDLE';
    final HydraulicState parsedState = switch (rawState) {
      'UNCALIBRATED (PRESS RST)' => HydraulicState.uncalibrated,
      'ACTIVE RUNOFF' => HydraulicState.activeRunoff,
      'CHECKING SURCHARGE' => HydraulicState.checkingSurcharge,
      'BLOCKAGE WARNING' => HydraulicState.blockageWarning,
      'CRITICAL: NEAR OVERFLOW' => HydraulicState.criticalNearOverflow,
      'CRITICAL: OVERFLOW (> 10 CM)' => HydraulicState.criticalOverflow,
      _ => HydraulicState.dryIdle,
    };

    final List<dynamic> rawIncidents =
        (json['incidents'] as List<dynamic>?) ?? const [];

    return TelemetrySnapshot(
      timestamp: DateTime.tryParse((json['timestamp'] as String?) ?? '') ??
          DateTime.now(),
      state: parsedState,
      nearOverflow: json['near_overflow'] == true,
      overflow: json['overflow'] == true,
      blockageSeconds: (json['blockage_seconds'] as num?)?.toInt() ?? 0,
      blockageDebounceSec:
          (json['blockage_debounce_sec'] as num?)?.toInt() ?? 3,
      node: NodeTelemetry.fromJson(
        (json['node'] as Map<String, dynamic>?) ?? const {},
      ),
      config: json['config'] is Map<String, dynamic>
          ? CalibrationConfig.fromJson(json['config'] as Map<String, dynamic>)
          : null,
      incidents: rawIncidents
          .whereType<Map<String, dynamic>>()
          .map(BlockageIncident.fromJson)
          .toList(),
    );
  }
}

double _toDouble(dynamic value, double fallback) {
  if (value is num && value.isFinite) {
    return value.toDouble();
  }
  return fallback;
}

double? _toNullableDouble(dynamic value) {
  if (value is num && value.isFinite) {
    return value.toDouble();
  }
  return null;
}
