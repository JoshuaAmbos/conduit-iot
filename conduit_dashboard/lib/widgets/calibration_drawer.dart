import 'package:flutter/material.dart';

import '../models/telemetry.dart';

class CalibrationDrawer extends StatefulWidget {
  final CalibrationConfig config;
  final ValueChanged<CalibrationConfig> onApply;

  const CalibrationDrawer({
    super.key,
    required this.config,
    required this.onApply,
  });

  @override
  State<CalibrationDrawer> createState() => _CalibrationDrawerState();
}

class _CalibrationDrawerState extends State<CalibrationDrawer> {
  late double _sensorHeight;
  late double _blockageFillPct;
  late double _surchargeFillPct;
  late double _minFlow;
  late int _debounceSec;

  @override
  void initState() {
    super.initState();
    _syncFromWidget();
  }

  @override
  void didUpdateWidget(covariant CalibrationDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.config != widget.config) {
      _syncFromWidget();
    }
  }

  void _syncFromWidget() {
    _sensorHeight = widget.config.containerHeightCm;
    _blockageFillPct = widget.config.blockageFillPct;
    _surchargeFillPct = widget.config.surchargeFillPct;
    _minFlow = widget.config.minFlowLmin;
    _debounceSec = widget.config.blockageDebounceSec;
  }

  void _emit() {
    widget.onApply(
      widget.config.copyWith(
        containerHeightCm: double.parse(_sensorHeight.toStringAsFixed(1)),
        blockageFillPct: double.parse(_blockageFillPct.toStringAsFixed(0)),
        surchargeFillPct: double.parse(_surchargeFillPct.toStringAsFixed(0)),
        minFlowLmin: double.parse(_minFlow.toStringAsFixed(2)),
        blockageDebounceSec: _debounceSec,
      ),
    );
  }

  String _cmPreview(double pct) {
    final double cm = widget.config.maxWaterLevelCm * (pct / 100.0);
    return '${cm.toStringAsFixed(1)} cm';
  }

  @override
  Widget build(BuildContext context) {
    return Drawer(
      width: 360,
      backgroundColor: const Color(0xFF0D131F),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
              child: Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Calibration',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Synced with hello_iot/src/main.cpp',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.white54,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  const _SectionLabel('Geometry'),
                  const SizedBox(height: 8),
                  _SliderSetting(
                    label: 'SENSOR_HEIGHT_CM',
                    helper:
                        'Mount height above floor (max water ${widget.config.maxWaterLevelCm.toStringAsFixed(1)} cm)',
                    value: _sensorHeight,
                    min: 10,
                    max: 100,
                    divisions: 90,
                    unit: 'cm',
                    onChanged: (v) {
                      setState(() => _sensorHeight = v);
                      _emit();
                    },
                  ),
                  const SizedBox(height: 10),
                  const _SectionLabel('Thresholds'),
                  const SizedBox(height: 8),
                  _SliderSetting(
                    label: 'BLOCKAGE_DEPTH_CM',
                    helper: 'Triggers blockage check when flow is low',
                    value: _blockageFillPct,
                    min: 20,
                    max: 80,
                    divisions: 60,
                    decimals: 0,
                    unit: '%',
                    extraPreview: _cmPreview(_blockageFillPct),
                    accentColor: const Color(0xFFF97316),
                    onChanged: (v) {
                      setState(() => _blockageFillPct = v);
                      _emit();
                    },
                  ),
                  _SliderSetting(
                    label: 'SURCHARGE_FILL_PCT',
                    helper: 'Critical near-overflow fill threshold',
                    value: _surchargeFillPct,
                    min: 50,
                    max: 95,
                    divisions: 45,
                    decimals: 0,
                    unit: '%',
                    extraPreview: _cmPreview(_surchargeFillPct),
                    accentColor: const Color(0xFFEF4444),
                    onChanged: (v) {
                      setState(() => _surchargeFillPct = v);
                      _emit();
                    },
                  ),
                  _SliderSetting(
                    label: 'MIN_FLOW_LMIN',
                    helper: 'Minimum flow indicating active drainage',
                    value: _minFlow,
                    min: 0.1,
                    max: 3.0,
                    divisions: 58,
                    decimals: 2,
                    unit: 'L/min',
                    accentColor: const Color(0xFFA78BFA),
                    onChanged: (v) {
                      setState(() => _minFlow = v);
                      _emit();
                    },
                  ),
                  const SizedBox(height: 10),
                  const _SectionLabel('Debounce'),
                  const SizedBox(height: 8),
                  const Text(
                    'BLOCKAGE_DEBOUNCE_SEC',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<int>(
                    segments: const [
                      ButtonSegment<int>(
                        value: 3,
                        label: Text('3s (main.cpp)'),
                      ),
                      ButtonSegment<int>(
                        value: 10,
                        label: Text('10s Extended'),
                      ),
                    ],
                    selected: {_debounceSec == 10 ? 10 : 3},
                    onSelectionChanged: (Set<int> selection) {
                      setState(() => _debounceSec = selection.first);
                      _emit();
                    },
                  ),
                  const SizedBox(height: 20),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.025),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.07),
                      ),
                    ),
                    child: Text(
                      'HC-SR04 (TRIG 26 · ECHO 25 · 5-ping median)\n'
                      'YF-S201 (FLOW 27 · 7.5 Hz per L/min)\n'
                      '1000 ms interval · 115200 baud serial',
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.5,
                        color: Colors.white.withValues(alpha: 0.55),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  OutlinedButton(
                    onPressed: () {
                      setState(() {
                        _sensorHeight = 20.0;
                        _blockageFillPct = 40.0;
                        _surchargeFillPct = 80.0;
                        _minFlow = 0.50;
                        _debounceSec = 3;
                      });
                      _emit();
                    },
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      side: BorderSide(
                        color: Colors.white.withValues(alpha: 0.14),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const Text('Reset to main.cpp Defaults'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String title;

  const _SectionLabel(this.title);

  @override
  Widget build(BuildContext context) {
    return Text(
      title.toUpperCase(),
      style: TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.9,
        color: Colors.white.withValues(alpha: 0.45),
      ),
    );
  }
}

class _SliderSetting extends StatelessWidget {
  final String label;
  final String helper;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final int decimals;
  final String unit;
  final String? extraPreview;
  final Color accentColor;
  final ValueChanged<double> onChanged;

  const _SliderSetting({
    required this.label,
    required this.helper,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    this.decimals = 1,
    required this.unit,
    this.extraPreview,
    this.accentColor = const Color(0xFF38BDF8),
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.025),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                extraPreview != null
                    ? '${value.toStringAsFixed(decimals)}$unit ($extraPreview)'
                    : '${value.toStringAsFixed(decimals)} $unit',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: accentColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            helper,
            style: TextStyle(
              fontSize: 11,
              color: Colors.white.withValues(alpha: 0.5),
            ),
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              activeTrackColor: accentColor,
              thumbColor: accentColor,
              overlayColor: accentColor.withValues(alpha: 0.14),
              inactiveTrackColor: Colors.white.withValues(alpha: 0.1),
            ),
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions ?? (max - min).round(),
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}
