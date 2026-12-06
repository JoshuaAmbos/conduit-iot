import unittest

from bridge import CalibrationConfig, HydraulicsEngine


class HydraulicsEngineTest(unittest.TestCase):
    def setUp(self) -> None:
        self.engine = HydraulicsEngine(CalibrationConfig())

    def test_dry_idle_main_cpp_serial_line(self) -> None:
        self.engine.process_payload(
            "Dist: 20.0 / 20.0 cm | Depth: 0.0 cm (0%) | Flow: 0.00 L/min (0 pulses) | Status: DRY / IDLE",
            port="/dev/ttyUSB0",
            now_epoch=100.0,
        )
        snap = self.engine.snapshot()
        self.assertEqual(snap["state"], HydraulicsEngine.STATE_DRY_IDLE)
        self.assertFalse(snap["near_overflow"])
        self.assertIsNone(snap["node"]["raw_ping_cm"])
        self.assertFalse(snap["node"]["ping_timeout"])
        self.assertAlmostEqual(snap["node"]["distance_cm"], 20.0)
        self.assertAlmostEqual(snap["node"]["water_depth_cm"], 0.0)
        self.assertAlmostEqual(snap["node"]["container_height_cm"], 20.0)
        self.assertAlmostEqual(snap["node"]["headroom_cm"], 10.0)
        self.assertAlmostEqual(snap["node"]["fill_percent"], 0.0)
        self.assertEqual(snap["node"]["pulses"], 0)
        self.assertAlmostEqual(snap["node"]["frequency_hz"], 0.0)
        self.assertAlmostEqual(snap["node"]["flow_lmin"], 0.0)
        self.assertFalse(snap["node"]["blind_zone_warning"])
        self.assertEqual(snap["node"]["sensor_type"], "HC-SR04")

    def test_raw_ping_timeout_with_valid_filtered_distance(self) -> None:
        self.engine.process_payload(
            "[RAW] Ping: TIMEOUT | Pulses: 0  ||  "
            "FilteredDist: 9.5 / 10.0 cm | Depth: 0.5 cm (5%) | Flow: 0.00 L/min | Status: DRY / IDLE",
            now_epoch=100.0,
        )
        snap = self.engine.snapshot()
        self.assertIsNone(snap["node"]["raw_ping_cm"])
        self.assertTrue(snap["node"]["ping_timeout"])
        self.assertAlmostEqual(snap["node"]["distance_cm"], 9.5)
        self.assertAlmostEqual(snap["node"]["water_depth_cm"], 0.5)
        self.assertFalse(snap["node"]["blind_zone_warning"])

    def test_active_runoff_with_depth_and_rapid_drain(self) -> None:
        self.engine.process_payload(
            "Dist: 17.0 / 20.0 cm | Depth: 3.0 cm (30%) | Flow: 2.00 L/min (15 pulses) | Status: ACTIVE RUNOFF",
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

        # Rapid draining: fill < 15% but flow >= 0.50 L/min -> still ACTIVE RUNOFF
        self.engine.process_payload(
            "Dist: 19.2 / 20.0 cm | Depth: 0.8 cm (8%) | Flow: 1.33 L/min (10 pulses) | Status: ACTIVE RUNOFF",
            now_epoch=101.0,
        )
        snap = self.engine.snapshot()
        self.assertEqual(snap["state"], HydraulicsEngine.STATE_ACTIVE_RUNOFF)

    def test_checking_surcharge_debounce_and_escalation(self) -> None:
        # 4.0 cm is NOT > 4.0 cm -> stays DRY / IDLE
        self.engine.process_payload(
            "Dist: 16.0 / 20.0 cm | Depth: 4.0 cm (40%) | Flow: 0.00 L/min (0 pulses) | Status: DRY / IDLE",
            now_epoch=99.0,
        )
        self.assertEqual(self.engine.snapshot()["state"], HydraulicsEngine.STATE_DRY_IDLE)

        # 1st & 2nd second > 4.0 cm and no flow -> CHECKING SURCHARGE
        for t in (100.0, 101.0):
            self.engine.process_payload(
                "Dist: 15.5 / 20.0 cm | Depth: 4.5 cm (45%) | Flow: 0.00 L/min (0 pulses) | Status: CHECKING SURCHARGE",
                now_epoch=t,
            )
            snap = self.engine.snapshot()
            self.assertEqual(snap["state"], HydraulicsEngine.STATE_CHECKING_SURCHARGE)
            self.assertEqual(len(snap["incidents"]), 0)

        # 3rd second -> BLOCKAGE WARNING + incident created
        self.engine.process_payload(
            "Dist: 15.5 / 20.0 cm | Depth: 4.5 cm (45%) | Flow: 0.00 L/min (0 pulses) | Status: BLOCKAGE WARNING",
            now_epoch=102.0,
        )
        snap_warn = self.engine.snapshot()
        self.assertEqual(snap_warn["state"], HydraulicsEngine.STATE_BLOCKAGE_WARNING)
        self.assertFalse(snap_warn["near_overflow"])
        self.assertEqual(len(snap_warn["incidents"]), 1)
        self.assertTrue(snap_warn["incidents"][0]["active"])

        # 4th second, fill >= 80% (8.0 cm) -> CRITICAL: NEAR OVERFLOW
        self.engine.process_payload(
            "Dist: 11.8 / 20.0 cm | Depth: 8.2 cm (82%) | Flow: 0.00 L/min (0 pulses) | Status: CRITICAL: NEAR OVERFLOW",
            now_epoch=103.0,
        )
        snap_crit = self.engine.snapshot()
        self.assertEqual(snap_crit["state"], HydraulicsEngine.STATE_CRITICAL_NEAR_OVERFLOW)
        self.assertTrue(snap_crit["near_overflow"])
        self.assertFalse(snap_crit["node"]["blind_zone_warning"])  # 11.8 cm is within 2-400 cm
        self.assertTrue(snap_crit["incidents"][0]["near_overflow"])
        self.assertAlmostEqual(snap_crit["incidents"][0]["peak_depth_cm"], 8.2)

        # Drain clears blockage -> DRY / IDLE and incident resolved
        self.engine.process_payload(
            "Dist: 19.4 / 20.0 cm | Depth: 0.6 cm (6%) | Flow: 0.00 L/min (0 pulses) | Status: DRY / IDLE",
            now_epoch=105.0,
        )
        snap_clear = self.engine.snapshot()
        self.assertEqual(snap_clear["state"], HydraulicsEngine.STATE_DRY_IDLE)
        self.assertFalse(snap_clear["incidents"][0]["active"])

    def test_sensor_mount_height_independent_of_max_water_level(self) -> None:
        # Sensor mounted 25.0 cm above basin floor, while max water level remains 10.0 cm.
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
        self.assertAlmostEqual(snap["node"]["max_water_level_cm"], 10.0)
        self.assertAlmostEqual(snap["node"]["water_depth_cm"], 6.0)
        self.assertAlmostEqual(snap["node"]["fill_percent"], 60.0)
        self.assertAlmostEqual(snap["node"]["headroom_cm"], 4.0)
        self.assertAlmostEqual(snap["config"]["blockage_depth_cm"], 4.0)
        self.assertAlmostEqual(snap["config"]["surcharge_depth_cm"], 8.0)


if __name__ == "__main__":
    unittest.main()
