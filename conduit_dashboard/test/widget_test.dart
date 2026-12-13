import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:conduit_dashboard/main.dart';
import 'package:conduit_dashboard/models/telemetry.dart';
import 'package:conduit_dashboard/services/hydraulics_engine.dart';

void main() {
  testWidgets('Conduit minimalist dashboard renders only the 5 core components',
      (WidgetTester tester) async {
    await tester.pumpWidget(const ConduitApp());

    expect(find.text('Conduit'), findsOneWidget);
    expect(find.text('Disconnected'), findsOneWidget);
    expect(find.text('DRY / IDLE'), findsOneWidget);
    expect(find.text('Water Level'), findsOneWidget);
    expect(find.text('Water Flow'), findsOneWidget);
    expect(find.text('Water Level (cm)'), findsOneWidget);
    expect(find.text('Water Flow (L/min)'), findsOneWidget);
    expect(find.text('Incident Log'), findsOneWidget);
    expect(find.text('Clear'), findsOneWidget);
    expect(find.text('Export CSV'), findsOneWidget);
    expect(find.text('Export PDF'), findsOneWidget);

    // Stripped clutter should not be present
    expect(find.text('Calibration'), findsNothing);
    expect(find.text('HC-SR04 AirGap'), findsNothing);
    expect(find.text('State Logic'), findsNothing);
  });

  testWidgets('Simulation mode toggles states and logs/clears blockage incidents',
      (WidgetTester tester) async {
    await tester.pumpWidget(const ConduitApp());

    expect(find.text('--.- cm'), findsWidgets);
    expect(find.text('--.-- L/min'), findsWidgets);

    await tester.tap(find.byType(Switch));
    await tester.pump();

    expect(find.text('Simulation'), findsOneWidget);
    expect(find.text('Simulated'), findsOneWidget);
    expect(find.text('Dry / Idle'), findsOneWidget);
    expect(find.text('Active Runoff'), findsOneWidget);
    expect(find.text('Blockage Warning'), findsOneWidget);
    expect(find.text('Near Overflow'), findsOneWidget);
    expect(find.text('Overflow (> 10 cm)'), findsOneWidget);

    await tester.tap(find.text('Overflow (> 10 cm)'));
    await tester.pump();

    expect(find.text('CRITICAL: OVERFLOW (> 10 CM)'), findsWidgets);
    expect(find.text('10.0 cm'), findsWidgets);

    await tester.ensureVisible(find.text('Clear'));
    await tester.tap(find.text('Clear'));
    await tester.pump();

    expect(find.text('No incidents recorded.'), findsOneWidget);
  });

  test('buildIncidentsPdf generates valid PDF 1.4 bytes with incident data', () {
    final List<int> bytes = buildIncidentsPdf([
      BlockageIncident(
        id: 'INC-0001',
        startedAt: DateTime.utc(2026, 12, 13, 12, 0, 0),
        peakDepthCm: 8.5,
        minFlowLmin: 0.12,
        durationSeconds: 10.0,
        severity: 'CRITICAL: NEAR OVERFLOW',
        nearOverflow: true,
        active: true,
      ),
    ]);
    final String pdfText = ascii.decode(bytes);
    expect(pdfText.startsWith('%PDF-1.4\n'), isTrue);
    expect(pdfText.contains('Conduit - Incident Log'), isTrue);
    expect(pdfText.contains('CRITICAL: NEAR OVERFLOW'), isTrue);
    expect(pdfText.contains('8.5 cm'), isTrue);
    expect(pdfText.contains('0.12 L/min'), isTrue);
    expect(pdfText.contains('xref\n'), isTrue);
    expect(pdfText.endsWith('%%EOF\n'), isTrue);
  });
}
