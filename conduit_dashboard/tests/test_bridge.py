import types
import unittest

from bridge import CalibrationConfig, HydraulicsEngine, detect_serial_port


class HydraulicsEngineTest(unittest.TestCase):
    def setUp(self) -> None:
        self.engine = HydraulicsEngine(CalibrationConfig())

    def test_dry_idle_main_cpp_serial_line(self) -> None:
        self.engine.process_payload(
            "[RAW] US: 20.1 cm (1172 us) | Flow: 0 pulses (0.0 Hz)  ||  "
            "[CALC] AirGap: 20.0 / 20.0 cm | Depth: 0.0 / 10 cm (0%) | Flow: 0.00 L/min | Status: DRY / IDLE",
            port="/dev/ttyUSB0",
            now_epoch=100.0,
        )
        snap = self.engine.snapshot()
        self.assertEqual(snap["state"], HydraulicsEngine.STATE_DRY_IDLE)
        self.assertFalse(snap["near_overflow"])
        self.assertFalse(snap["overflow"])
        self.assertTrue(snap["node"]["is_calibrated"])
        self.assertAlmostEqual(snap["node"]["calibrated_mount_height_cm"], 20.0)
        self.assertAlmostEqual(snap["node"]["overflow_air_gap_cm"], 10.0)
        self.assertAlmostEqual(snap["node"]["raw_ping_cm"], 20.1)
        self.assertEqual(snap["node"]["raw_echo_us"], 1172)
        self.assertFalse(snap["node"]["ping_timeout"])
        self.assertAlmostEqual(snap["node"]["distance_cm"], 20.0)
        self.assertAlmostEqual(snap["node"]["raw_water_depth_cm"], 0.0)
        self.assertAlmostEqual(snap["node"]["water_depth_cm"], 0.0)
        self.assertAlmostEqual(snap["node"]["container_height_cm"], 20.0)
        self.assertAlmostEqual(snap["node"]["headroom_cm"], 10.0)
        self.assertAlmostEqual(snap["node"]["fill_percent"], 0.0)
        self.assertEqual(snap["node"]["pulses"], 0)
        self.assertAlmostEqual(snap["node"]["frequency_hz"], 0.0)
        self.assertAlmostEqual(snap["node"]["flow_lmin"], 0.0)
        self.assertFalse(snap["node"]["blind_zone_warning"])
        self.assertEqual(snap["node"]["sensor_type"], "HC-SR04")
        self.assertEqual(snap["node"]["pins"], {"trig": 26, "echo": 25, "flow": 27})

    def test_raw_ping_timeout_with_valid_stabilized_air_gap(self) -> None:
        self.engine.process_payload(
            "[RAW] US: TIMEOUT (0 us) | Flow: 0 pulses (0.0 Hz)  ||  "
            "[CALC] AirGap: 19.5 / 20.0 cm | Depth: 0.5 / 10 cm (5%) | Flow: 0.00 L/min | Status: DRY / IDLE",
            now_epoch=100.0,
        )
        snap = self.engine.snapshot()
        self.assertIsNone(snap["node"]["raw_ping_cm"])
        self.assertEqual(snap["node"]["raw_echo_us"], 0)
        self.assertTrue(snap["node"]["ping_timeout"])
        self.assertAlmostEqual(snap["node"]["distance_cm"], 19.5)
        self.assertAlmostEqual(snap["node"]["water_depth_cm"], 0.5)
        self.assertFalse(snap["node"]["blind_zone_warning"])

    def test_boot_calibration_success_and_failure_messages(self) -> None:
        self.engine.process_payload(
            "--- Calibrating HC-SR04 mounting height (keep basin empty) ---",
            port="/dev/ttyUSB0",
            now_epoch=90.0,
        )
        self.engine.process_payload(
            "SUCCESS! Calibrated Mount Height: 24.5 cm (10.0 cm overflow triggers when air gap < 14.5 cm)",
            port="/dev/ttyUSB0",
            now_epoch=91.0,
        )
        snap = self.engine.snapshot()
        self.assertTrue(snap["node"]["is_calibrated"])
        self.assertAlmostEqual(snap["node"]["calibrated_mount_height_cm"], 24.5)
        self.assertAlmostEqual(snap["node"]["overflow_air_gap_cm"], 14.5)
        self.assertAlmostEqual(snap["config"]["container_height_cm"], 24.5)

        self.engine.process_payload(
            "ERROR: Calibration failed! Mount HC-SR04 >= 12.0 cm above empty floor and press RST.",
            port="/dev/ttyUSB0",
            now_epoch=92.0,
        )
        snap_fail = self.engine.snapshot()
        self.assertFalse(snap_fail["node"]["is_calibrated"])
        self.assertEqual(snap_fail["state"], HydraulicsEngine.STATE_UNCALIBRATED)

    def test_active_runoff_with_depth_and_rapid_drain(self) -> None:
        self.engine.process_payload(
            "[RAW] US: 16.8 cm (980 us) | Flow: 15 pulses (15.0 Hz)  ||  "
            "[CALC] AirGap: 17.0 / 20.0 cm | Depth: 3.0 / 10 cm (30%) | Flow: 2.00 L/min | Status: ACTIVE RUNOFF",
            now_epoch=100.0,
        )
        snap = self.engine.snapshot()
        self.assertEqual(snap["state"], HydraulicsEngine.STATE_ACTIVE_RUNOFF)
        self.assertAlmostEqual(snap["node"]["water_depth_cm"], 3.0)
        self.assertAlmostEqual(snap["node"]["headroom_cm"], 7.0)
        self.assertAlmostEqual(snap["node"]["fill_percent"], 30.0)
        self.assertEqual(snap["node"]["pulses"], 15)
        self.assertAlmostEqual(snap["node"]["frequency_hz"], 15.0)
        self.assertAlmostEqual(snap["node"]["flow_lmin"], 2.0)

        # Rapid draining: low depth with flow >= 0.50 L/min -> still ACTIVE RUNOFF
        self.engine.process_payload(
            "[RAW] US: 19.3 cm (1125 us) | Flow: 10 pulses (10.0 Hz)  ||  "
            "[CALC] AirGap: 19.2 / 20.0 cm | Depth: 0.8 / 10 cm (8%) | Flow: 1.33 L/min | Status: ACTIVE RUNOFF",
            now_epoch=101.0,
        )
        snap = self.engine.snapshot()
        self.assertEqual(snap["state"], HydraulicsEngine.STATE_ACTIVE_RUNOFF)

    def test_checking_surcharge_debounce_escalation_and_overflow(self) -> None:
        # 4.0 cm is NOT > 4.0 cm -> stays DRY / IDLE
        self.engine.process_payload(
            "[RAW] US: 16.0 cm (933 us) | Flow: 0 pulses (0.0 Hz)  ||  "
            "[CALC] AirGap: 16.0 / 20.0 cm | Depth: 4.0 / 10 cm (40%) | Flow: 0.00 L/min | Status: DRY / IDLE",
            now_epoch=99.0,
        )
        self.assertEqual(self.engine.snapshot()["state"], HydraulicsEngine.STATE_DRY_IDLE)

        # 1st & 2nd second > 4.0 cm and low flow -> CHECKING SURCHARGE
        for t in (100.0, 101.0):
            self.engine.process_payload(
                "[RAW] US: 15.6 cm (910 us) | Flow: 0 pulses (0.0 Hz)  ||  "
                "[CALC] AirGap: 15.5 / 20.0 cm | Depth: 4.5 / 10 cm (45%) | Flow: 0.00 L/min | Status: CHECKING SURCHARGE",
                now_epoch=t,
            )
            snap = self.engine.snapshot()
            self.assertEqual(snap["state"], HydraulicsEngine.STATE_CHECKING_SURCHARGE)
            self.assertEqual(len(snap["incidents"]), 0)

        # 3rd second -> BLOCKAGE WARNING + incident created
        self.engine.process_payload(
            "[RAW] US: 15.4 cm (898 us) | Flow: 0 pulses (0.0 Hz)  ||  "
            "[CALC] AirGap: 15.5 / 20.0 cm | Depth: 4.5 / 10 cm (45%) | Flow: 0.00 L/min | Status: BLOCKAGE WARNING",
            now_epoch=102.0,
        )
        snap_warn = self.engine.snapshot()
        self.assertEqual(snap_warn["state"], HydraulicsEngine.STATE_BLOCKAGE_WARNING)
        self.assertFalse(snap_warn["near_overflow"])
        self.assertFalse(snap_warn["overflow"])
        self.assertEqual(len(snap_warn["incidents"]), 1)
        self.assertTrue(snap_warn["incidents"][0]["active"])

        # 4th second, fill >= 80% (8.2 cm) -> CRITICAL: NEAR OVERFLOW
        self.engine.process_payload(
            "[RAW] US: 11.7 cm (682 us) | Flow: 0 pulses (0.0 Hz)  ||  "
            "[CALC] AirGap: 11.8 / 20.0 cm | Depth: 8.2 / 10 cm (82%) | Flow: 0.00 L/min | Status: CRITICAL: NEAR OVERFLOW",
            now_epoch=103.0,
        )
        snap_crit = self.engine.snapshot()
        self.assertEqual(snap_crit["state"], HydraulicsEngine.STATE_CRITICAL_NEAR_OVERFLOW)
        self.assertTrue(snap_crit["near_overflow"])
        self.assertFalse(snap_crit["overflow"])
        self.assertFalse(snap_crit["node"]["blind_zone_warning"])
        self.assertTrue(snap_crit["incidents"][0]["near_overflow"])
        self.assertAlmostEqual(snap_crit["incidents"][0]["peak_depth_cm"], 8.2)

        # 5th second, raw depth > 10.0 cm -> CRITICAL: OVERFLOW (> 10 CM)
        self.engine.process_payload(
            "[RAW] US: 8.4 cm (490 us) | Flow: 0 pulses (0.0 Hz)  ||  "
            "[CALC] AirGap: 8.6 / 20.0 cm | Depth: 11.4 / 10 cm (100%) | Flow: 0.00 L/min | Status: CRITICAL: OVERFLOW (> 10 CM)",
            now_epoch=104.0,
        )
        snap_over = self.engine.snapshot()
        self.assertEqual(snap_over["state"], HydraulicsEngine.STATE_CRITICAL_OVERFLOW)
        self.assertTrue(snap_over["overflow"])
        self.assertTrue(snap_over["node"]["overflow_active"])
        self.assertAlmostEqual(snap_over["node"]["raw_water_depth_cm"], 11.4)
        self.assertAlmostEqual(snap_over["node"]["water_depth_cm"], 10.0)
        self.assertAlmostEqual(snap_over["incidents"][0]["peak_depth_cm"], 11.4)
        self.assertTrue(snap_over["incidents"][0]["overflow"])

        # Drain clears blockage -> DRY / IDLE and incident resolved
        self.engine.process_payload(
            "[RAW] US: 19.8 cm (1154 us) | Flow: 0 pulses (0.0 Hz)  ||  "
            "[CALC] AirGap: 19.9 / 20.0 cm | Depth: 0.0 / 10 cm (0%) | Flow: 0.00 L/min | Status: DRY / IDLE",
            now_epoch=106.0,
        )
        snap_clear = self.engine.snapshot()
        self.assertEqual(snap_clear["state"], HydraulicsEngine.STATE_DRY_IDLE)
        self.assertFalse(snap_clear["overflow"])
        self.assertFalse(snap_clear["incidents"][0]["active"])

    def test_sensor_mount_height_independent_of_max_water_level(self) -> None:
        self.engine.process_payload(
            {
                "distance_cm": 19.0,
                "container_height_cm": 25.0,
                "flow_lmin": 0.0,
            },
            now_epoch=200.0,
        )
        snap = self.engine.snapshot()
        self.assertAlmostEqual(snap["node"]["container_height_cm"], 25.0)
        self.assertAlmostEqual(snap["node"]["calibrated_mount_height_cm"], 25.0)
        self.assertAlmostEqual(snap["node"]["overflow_air_gap_cm"], 15.0)
        self.assertAlmostEqual(snap["node"]["max_water_level_cm"], 10.0)
        self.assertAlmostEqual(snap["node"]["raw_water_depth_cm"], 6.0)
        self.assertAlmostEqual(snap["node"]["water_depth_cm"], 6.0)
        self.assertAlmostEqual(snap["node"]["fill_percent"], 60.0)
        self.assertAlmostEqual(snap["node"]["headroom_cm"], 4.0)
        self.assertAlmostEqual(snap["config"]["blockage_depth_cm"], 4.0)
        self.assertAlmostEqual(snap["config"]["surcharge_depth_cm"], 8.0)

    def test_detect_serial_port_prefers_cp2102_over_ttys(self) -> None:
        fake_ports = [
            types.SimpleNamespace(device="/dev/ttyS0", description="n/a", hwid="n/a"),
            types.SimpleNamespace(
                device="/dev/ttyUSB1",
                description="CP2102 USB to UART Bridge Controller",
                hwid="USB VID:PID=10C4:EA60 SER=0001 LOCATION=1-2",
            ),
        ]
        self.assertEqual(detect_serial_port(fake_ports), "/dev/ttyUSB1")
        self.assertIsNone(
            detect_serial_port([
                types.SimpleNamespace(device="/dev/ttyS0", description="n/a", hwid="n/a"),
            ])
        )


if __name__ == "__main__":
    unittest.main()
