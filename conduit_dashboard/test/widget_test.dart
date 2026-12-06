import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:conduit_dashboard/main.dart';

void main() {
  testWidgets('Conduit dashboard renders catch basin monitoring overview',
      (WidgetTester tester) async {
    await tester.pumpWidget(const ConduitApp());

    expect(find.text('Conduit'), findsOneWidget);
    expect(find.text('DRY / IDLE'), findsOneWidget);
    expect(find.text('Water Depth'), findsWidgets);
    expect(find.text('Flow Rate'), findsWidgets);
    expect(find.text('HC-SR04 Distance'), findsOneWidget);
    expect(find.text('State Logic'), findsOneWidget);
    expect(find.text('Catch Basin Cross-Section'), findsOneWidget);
    expect(find.text('Telemetry Trends'), findsOneWidget);
    expect(find.text('Export CSV'), findsOneWidget);
  });

  testWidgets('Demo Mode enables presets and simulates catch basin telemetry',
      (WidgetTester tester) async {
    await tester.pumpWidget(const ConduitApp());

    expect(find.text('--.- cm'), findsWidgets);
    expect(find.text('--.-- L/min'), findsWidgets);

    await tester.tap(find.byType(Switch));
    await tester.pump();

    expect(find.text('SIMULATED'), findsOneWidget);
    expect(find.text('Dry / Idle'), findsOneWidget);
    expect(find.text('Active Runoff'), findsOneWidget);
    expect(find.text('Blockage Warning'), findsOneWidget);
    expect(find.text('Critical: Near Overflow'), findsOneWidget);
    expect(find.text('--.- cm'), findsNothing);
    expect(find.text('--.-- L/min'), findsNothing);
  });

  testWidgets('Calibration drawer opens and exposes main.cpp thresholds',
      (WidgetTester tester) async {
    await tester.pumpWidget(const ConduitApp());

    await tester.tap(find.text('Calibration'));
    await tester.pumpAndSettle();

    expect(find.text('Calibration'), findsWidgets);
    expect(find.text('SENSOR_HEIGHT_CM'), findsOneWidget);
    expect(find.text('BLOCKAGE_DEPTH_CM'), findsOneWidget);

    final Finder drawerScrollable = find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('SURCHARGE_FILL_PCT'),
      200.0,
      scrollable: drawerScrollable,
    );
    expect(find.text('SURCHARGE_FILL_PCT'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('MIN_FLOW_LMIN'),
      200.0,
      scrollable: drawerScrollable,
    );
    expect(find.text('MIN_FLOW_LMIN'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('3s (main.cpp)'),
      200.0,
      scrollable: drawerScrollable,
    );
    expect(find.text('3s (main.cpp)'), findsOneWidget);
    expect(find.text('10s Extended'), findsOneWidget);
  });
}
