#!/usr/bin/env python3
"""Conduit Catch Basin Serial, WebSocket & HTTP Telemetry Bridge.

Reads 1 Hz serial telemetry lines at 115200 baud from the ESP32 catch basin
node (matching conduit/src/main.cpp):
    [RAW] US: 19.8 cm (1154 us) | Flow: 15 pulses (15.0 Hz)  ||  [CALC] AirGap: 20.0 / 20.0 cm | Depth: 0.0 / 10 cm (0%) | Flow: 0.00 L/min | Status: DRY / IDLE
    [RAW] US: TIMEOUT (0 us) | Flow: 0 pulses (0.0 Hz)  ||  [CALC] AirGap: 20.0 / 20.0 cm | Depth: 0.0 / 10 cm (0%) | Flow: 0.00 L/min | Status: DRY / IDLE

Also parses boot auto-calibration output from calibrateMountedHeight():
    --- Calibrating HC-SR04 mounting height (keep basin empty) ---
    SUCCESS! Calibrated Mount Height: 20.0 cm (10.0 cm overflow triggers when air gap < 10.0 cm)
    ERROR: Calibration failed! Mount HC-SR04 >= 12.0 cm above empty floor and press RST.

Tracks blockage debounce, overflow (> 10.0 cm) detection, and incident history,
and broadcasts unified JSON state packets over WebSocket (ws://0.0.0.0:8765)
and HTTP (http://0.0.0.0:5000).
"""

from __future__ import annotations

import argparse
import asyncio
import base64
import dataclasses
import datetime as dt
import hashlib
import json
import logging
import math
import re
import struct
import threading
import time
from typing import Any, Dict, List, Optional, Set

try:
    import serial  # type: ignore
    from serial.tools import list_ports  # type: ignore
except ImportError:
    serial = None  # Allows --simulate and unit tests without pyserial installed.
    list_ports = None

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(message)s",
)
logger = logging.getLogger("conduit.bridge")

WS_MAGIC_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

# Exact 1 Hz serial format emitted by conduit/src/main.cpp
MAIN_CPP_SERIAL_RE = re.compile(
    r"\[RAW\]\s*US:\s*(?P<raw_us>TIMEOUT\s*\(\d+\s*us\)|[-+]?\d+(?:\.\d+)?\s*cm\s*\(\d+\s*us\))\s*\|\s*"
    r"Flow:\s*(?P<pulses>\d+)\s*pulses\s*\((?P<freq>[-+]?\d+(?:\.\d+)?)\s*Hz\)\s*\|\|\s*"
    r"\[CALC\]\s*AirGap:\s*(?P<air_gap>[-+]?\d+(?:\.\d+)?)\s*/\s*"
    r"(?P<mount_height>[-+]?\d+(?:\.\d+)?)\s*cm\s*\|\s*"
    r"Depth:\s*(?P<depth>[-+]?\d+(?:\.\d+)?)\s*/\s*"
    r"(?P<max_water>[-+]?\d+(?:\.\d+)?)\s*cm\s*"
    r"\((?P<fill_pct>[-+]?\d+(?:\.\d+)?)%\)\s*\|\s*"
    r"Flow:\s*(?P<flow>[-+]?\d+(?:\.\d+)?)\s*L/min\s*\|\s*"
    r"Status:\s*(?P<status>.+?)\s*$",
    re.IGNORECASE,
)

RAW_US_VALUE_RE = re.compile(
    r"(?P<dist>[-+]?\d+(?:\.\d+)?)\s*cm\s*\((?P<echo_us>\d+)\s*us\)",
    re.IGNORECASE,
)
RAW_US_TIMEOUT_RE = re.compile(
    r"TIMEOUT\s*\((?P<echo_us>\d+)\s*us\)",
    re.IGNORECASE,
)

# Boot calibration messages from conduit/src/main.cpp calibrateMountedHeight()
CALIBRATING_START_RE = re.compile(
    r"---\s*Calibrating HC-SR04 mounting height",
    re.IGNORECASE,
)
CALIBRATION_SUCCESS_RE = re.compile(
    r"SUCCESS!\s*Calibrated Mount Height:\s*(?P<mount_height>[-+]?\d+(?:\.\d+)?)\s*cm",
    re.IGNORECASE,
)
CALIBRATION_ERROR_RE = re.compile(
    r"ERROR:\s*Calibration failed!.*",
    re.IGNORECASE,
)

# Legacy fallback format (older firmware revisions)
LEGACY_DIST_SERIAL_RE = re.compile(
    r"Dist:\s*(?P<dist>[-+]?\d+(?:\.\d+)?)\s*/\s*"
    r"(?P<container_height>[-+]?\d+(?:\.\d+)?)\s*cm\s*\|\s*"
    r"Depth:\s*(?P<depth>[-+]?\d+(?:\.\d+)?)\s*cm\s*"
    r"\((?P<fill_pct>[-+]?\d+(?:\.\d+)?)%\)\s*\|\s*"
    r"Flow:\s*(?P<flow>[-+]?\d+(?:\.\d+)?)\s*L/min\s*"
    r"\((?P<pulses>\d+)\s*pulses\)\s*\|\s*"
    r"Status:\s*(?P<status>.+?)\s*$",
    re.IGNORECASE,
)


@dataclasses.dataclass
class CalibrationConfig:
    """Configuration constants matching conduit/src/main.cpp."""

    container_height_cm: float = 20.0
    max_water_level_cm: float = 10.0
    blockage_fill_pct: float = 40.0  # 40% of 10.0 cm = 4.0 cm (BLOCKAGE_DEPTH_CM)
    surcharge_fill_pct: float = 80.0  # 80% of 10.0 cm = 8.0 cm (SURCHARGE_FILL_PCT)
    min_flow_lmin: float = 0.50
    blockage_debounce_sec: int = 3
    min_valid_dist_cm: float = 2.0
    max_valid_dist_cm: float = 400.0
    num_samples: int = 7
    sample_interval_ms: int = 50
    ema_alpha: float = 0.35
    jitter_deadband_cm: float = 0.30
    flow_calibration_factor: float = 7.5
    publish_interval_ms: int = 1000
    echo_timeout_us: int = 30000

    @property
    def min_required_mount_cm(self) -> float:
        return self.min_valid_dist_cm + self.max_water_level_cm

    @property
    def overflow_air_gap_cm(self) -> float:
        return max(0.0, self.container_height_cm - self.max_water_level_cm)

    @property
    def blockage_depth_cm(self) -> float:
        return self.max_water_level_cm * (self.blockage_fill_pct / 100.0)

    @property
    def surcharge_depth_cm(self) -> float:
        return self.max_water_level_cm * (self.surcharge_fill_pct / 100.0)

    def to_dict(self) -> Dict[str, Any]:
        data = dataclasses.asdict(self)
        data["min_required_mount_cm"] = round(self.min_required_mount_cm, 1)
        data["overflow_air_gap_cm"] = round(self.overflow_air_gap_cm, 1)
        data["blockage_depth_cm"] = round(self.blockage_depth_cm, 2)
        data["surcharge_depth_cm"] = round(self.surcharge_depth_cm, 2)
        return data

    def update_from_dict(self, payload: Dict[str, Any]) -> None:
        float_fields = (
            "container_height_cm",
            "max_water_level_cm",
            "blockage_fill_pct",
            "surcharge_fill_pct",
            "min_flow_lmin",
            "min_valid_dist_cm",
            "max_valid_dist_cm",
            "ema_alpha",
            "jitter_deadband_cm",
            "flow_calibration_factor",
        )
        for field_name in float_fields:
            if field_name in payload and payload[field_name] is not None:
                val = float(payload[field_name])
                if math.isfinite(val) and val >= 0:
                    setattr(self, field_name, val)

        # Support direct blockage_depth_cm updates by syncing blockage_fill_pct
        if "blockage_depth_cm" in payload and payload["blockage_depth_cm"] is not None:
            b_depth = float(payload["blockage_depth_cm"])
            if math.isfinite(b_depth) and b_depth >= 0 and self.max_water_level_cm > 0:
                self.blockage_fill_pct = max(
                    0.0, min(100.0, (b_depth / self.max_water_level_cm) * 100.0)
                )

        if "blockage_debounce_sec" in payload and payload["blockage_debounce_sec"] is not None:
            sec = int(payload["blockage_debounce_sec"])
            if sec >= 1:
                self.blockage_debounce_sec = sec


@dataclasses.dataclass
class NodeState:
    port: Optional[str] = None
    connected: bool = False
    is_calibrated: bool = True
    calibrated_mount_height_cm: float = 20.0
    calibration_message: Optional[str] = None
    raw_ping_cm: Optional[float] = None
    raw_echo_us: Optional[int] = None
    ping_timeout: bool = False
    distance_cm: Optional[float] = None
    pulses: int = 0
    frequency_hz: float = 0.0
    raw_water_depth_cm: float = 0.0
    water_depth_cm: float = 0.0
    container_height_cm: float = 20.0
    max_water_level_cm: float = 10.0
    overflow_air_gap_cm: float = 10.0
    headroom_cm: float = 10.0
    fill_percent: float = 0.0
    flow_lmin: float = 0.0
    reported_status: Optional[str] = None
    raw_line: Optional[str] = None
    blind_zone_warning: bool = False
    overflow_active: bool = False
    error: Optional[str] = None
    last_updated_epoch: Optional[float] = None

    def to_dict(self) -> Dict[str, Any]:
        return {
            "port": self.port,
            "connected": self.connected,
            "is_calibrated": self.is_calibrated,
            "calibrated_mount_height_cm": round(self.calibrated_mount_height_cm, 1),
            "calibration_message": self.calibration_message,
            "raw_ping_cm": round(self.raw_ping_cm, 1) if self.raw_ping_cm is not None else None,
            "raw_echo_us": self.raw_echo_us,
            "ping_timeout": self.ping_timeout,
            "distance_cm": round(self.distance_cm, 1) if self.distance_cm is not None else None,
            "pulses": self.pulses,
            "frequency_hz": round(self.frequency_hz, 1),
            "raw_water_depth_cm": round(self.raw_water_depth_cm, 1),
            "water_depth_cm": round(self.water_depth_cm, 1),
            "container_height_cm": round(self.container_height_cm, 1),
            "max_water_level_cm": round(self.max_water_level_cm, 1),
            "overflow_air_gap_cm": round(self.overflow_air_gap_cm, 1),
            "headroom_cm": round(self.headroom_cm, 1),
            "fill_percent": round(self.fill_percent, 1),
            "flow_lmin": round(self.flow_lmin, 2),
            "reported_status": self.reported_status,
            "raw_line": self.raw_line,
            "blind_zone_warning": self.blind_zone_warning,
            "overflow_active": self.overflow_active,
            "sensor_type": "HC-SR04",
            "pins": {"trig": 26, "echo": 25, "flow": 27},
            "dsp": {
                "num_samples": 7,
                "sample_interval_ms": 50,
                "ema_alpha": 0.35,
                "jitter_deadband_cm": 0.30,
            },
            "error": self.error,
        }


@dataclasses.dataclass
class BlockageIncident:
    id: str
    started_at_iso: str
    started_at_epoch: float
    ended_at_iso: Optional[str] = None
    peak_depth_cm: float = 0.0
    min_flow_lmin: float = 0.0
    duration_seconds: float = 0.0
    severity: str = "BLOCKAGE WARNING"
    near_overflow: bool = False
    overflow: bool = False
    active: bool = True

    def to_dict(self) -> Dict[str, Any]:
        return {
            "id": self.id,
            "started_at": self.started_at_iso,
            "ended_at": self.ended_at_iso,
            "peak_depth_cm": round(self.peak_depth_cm, 1),
            "min_flow_lmin": round(self.min_flow_lmin, 2),
            "duration_seconds": round(self.duration_seconds, 1),
            "severity": self.severity,
            "near_overflow": self.near_overflow,
            "overflow": self.overflow,
            "active": self.active,
        }


class HydraulicsEngine:
    """Single-node catch basin state machine matching conduit/src/main.cpp."""

    STATE_UNCALIBRATED = "UNCALIBRATED (PRESS RST)"
    STATE_DRY_IDLE = "DRY / IDLE"
    STATE_ACTIVE_RUNOFF = "ACTIVE RUNOFF"
    STATE_CHECKING_SURCHARGE = "CHECKING SURCHARGE"
    STATE_BLOCKAGE_WARNING = "BLOCKAGE WARNING"
    STATE_CRITICAL_NEAR_OVERFLOW = "CRITICAL: NEAR OVERFLOW"
    STATE_CRITICAL_OVERFLOW = "CRITICAL: OVERFLOW (> 10 CM)"

    KNOWN_STATES = {
        STATE_UNCALIBRATED,
        STATE_DRY_IDLE,
        STATE_ACTIVE_RUNOFF,
        STATE_CHECKING_SURCHARGE,
        STATE_BLOCKAGE_WARNING,
        STATE_CRITICAL_NEAR_OVERFLOW,
        STATE_CRITICAL_OVERFLOW,
    }

    def __init__(self, config: Optional[CalibrationConfig] = None) -> None:
        self.config = config or CalibrationConfig()
        self.node = NodeState(
            calibrated_mount_height_cm=self.config.container_height_cm,
            container_height_cm=self.config.container_height_cm,
            max_water_level_cm=self.config.max_water_level_cm,
            overflow_air_gap_cm=self.config.overflow_air_gap_cm,
            headroom_cm=self.config.max_water_level_cm,
        )
        self.state: str = self.STATE_DRY_IDLE
        self.near_overflow: bool = False
        self.overflow: bool = False
        self.blockage_seconds: int = 0
        self.incidents: List[BlockageIncident] = []
        self._active_incident: Optional[BlockageIncident] = None
        self._incident_counter: int = 0
        self._lock = threading.Lock()

    @staticmethod
    def _finite_float(value: Any) -> Optional[float]:
        if value is None or isinstance(value, bool):
            return None
        try:
            num = float(value)
            return num if math.isfinite(num) else None
        except (TypeError, ValueError):
            return None

    @classmethod
    def parse_serial_line(cls, text: str) -> Dict[str, Any]:
        """Parse conduit/src/main.cpp 1 Hz serial line, calibration line, or JSON."""
        stripped = text.strip()
        if not stripped:
            raise ValueError("Empty serial line")

        main_match = MAIN_CPP_SERIAL_RE.match(stripped)
        if main_match:
            raw_us_token = main_match.group("raw_us").strip()
            raw_ping_cm: Optional[float] = None
            raw_echo_us: Optional[int] = None
            ping_timeout = False

            timeout_m = RAW_US_TIMEOUT_RE.match(raw_us_token)
            if timeout_m:
                ping_timeout = True
                raw_echo_us = int(timeout_m.group("echo_us"))
            else:
                val_m = RAW_US_VALUE_RE.match(raw_us_token)
                if val_m:
                    raw_ping_cm = float(val_m.group("dist"))
                    raw_echo_us = int(val_m.group("echo_us"))

            status_str = main_match.group("status").strip()
            is_calibrated = not status_str.upper().startswith("UNCALIBRATED")

            return {
                "kind": "telemetry",
                "is_calibrated": is_calibrated,
                "raw_ping_cm": raw_ping_cm,
                "raw_echo_us": raw_echo_us,
                "ping_timeout": ping_timeout,
                "pulses": int(main_match.group("pulses")),
                "frequency_hz": float(main_match.group("freq")),
                "distance_cm": float(main_match.group("air_gap")),
                "container_height_cm": float(main_match.group("mount_height")),
                "raw_water_depth_cm": float(main_match.group("depth")),
                "max_water_level_cm": float(main_match.group("max_water")),
                "fill_percent": float(main_match.group("fill_pct")),
                "flow_lmin": float(main_match.group("flow")),
                "status": status_str,
                "raw_line": stripped,
            }

        if CALIBRATING_START_RE.search(stripped):
            return {
                "kind": "calibration_event",
                "calibration_message": stripped,
                "raw_line": stripped,
            }

        cal_ok = CALIBRATION_SUCCESS_RE.search(stripped)
        if cal_ok:
            mount_h = float(cal_ok.group("mount_height"))
            return {
                "kind": "calibration_event",
                "is_calibrated": True,
                "container_height_cm": mount_h,
                "calibrated_mount_height_cm": mount_h,
                "calibration_message": stripped,
                "raw_line": stripped,
            }

        if CALIBRATION_ERROR_RE.search(stripped):
            return {
                "kind": "calibration_event",
                "is_calibrated": False,
                "calibration_message": stripped,
                "status": cls.STATE_UNCALIBRATED,
                "raw_line": stripped,
            }

        legacy_match = LEGACY_DIST_SERIAL_RE.match(stripped)
        if legacy_match:
            return {
                "kind": "telemetry",
                "distance_cm": float(legacy_match.group("dist")),
                "container_height_cm": float(legacy_match.group("container_height")),
                "raw_water_depth_cm": float(legacy_match.group("depth")),
                "fill_percent": float(legacy_match.group("fill_pct")),
                "flow_lmin": float(legacy_match.group("flow")),
                "pulses": int(legacy_match.group("pulses")),
                "status": legacy_match.group("status").strip(),
                "raw_line": stripped,
            }

        if stripped.startswith("{"):
            data = json.loads(stripped)
            if isinstance(data, dict):
                data.setdefault("raw_line", stripped)
                return data

        raise ValueError(f"Unrecognized serial format: {stripped}")

    def process_payload(
        self,
        raw_payload: Any,
        *,
        port: Optional[str] = None,
        now_epoch: Optional[float] = None,
    ) -> NodeState:
        """Process a serial line string or dict payload and update catch basin state."""
        now = now_epoch if now_epoch is not None else time.time()
        if isinstance(raw_payload, (bytes, bytearray)):
            raw_payload = raw_payload.decode("utf-8", errors="replace")

        if isinstance(raw_payload, str):
            data = self.parse_serial_line(raw_payload)
        elif isinstance(raw_payload, dict):
            data = dict(raw_payload)
        else:
            raise ValueError(f"Unsupported payload type: {type(raw_payload)}")

        with self._lock:
            self.node.connected = True
            if port is not None:
                self.node.port = port
            self.node.last_updated_epoch = now

            raw_line = data.get("raw_line")
            if raw_line:
                self.node.raw_line = str(raw_line)

            cal_msg = data.get("calibration_message")
            if cal_msg is not None:
                self.node.calibration_message = str(cal_msg)

            # Handle boot calibration log events without clobbering telemetry fields
            if data.get("kind") == "calibration_event":
                if "is_calibrated" in data:
                    self.node.is_calibrated = bool(data["is_calibrated"])
                mount_h = self._finite_float(
                    data.get("calibrated_mount_height_cm") or data.get("container_height_cm")
                )
                if mount_h is not None and mount_h > 0:
                    self.config.container_height_cm = mount_h
                    self.node.calibrated_mount_height_cm = mount_h
                    self.node.container_height_cm = mount_h
                    self.node.overflow_air_gap_cm = self.config.overflow_air_gap_cm
                    self.node.distance_cm = mount_h
                if "status" in data and data["status"] is not None:
                    self.node.reported_status = str(data["status"]).strip()
                self._evaluate_state_locked(now)
                return dataclasses.replace(self.node)

            raw_ping_cm = self._finite_float(data.get("raw_ping_cm"))
            ping_timeout = bool(data.get("ping_timeout", False))
            if "raw_ping_cm" in data and raw_ping_cm is None:
                ping_timeout = True

            raw_echo_us_val = data.get("raw_echo_us")
            if raw_echo_us_val is not None and not isinstance(raw_echo_us_val, bool):
                try:
                    self.node.raw_echo_us = max(0, int(raw_echo_us_val))
                except (TypeError, ValueError):
                    self.node.raw_echo_us = None
            elif ping_timeout:
                self.node.raw_echo_us = 0
            elif raw_ping_cm is not None:
                self.node.raw_echo_us = int(round((raw_ping_cm * 2.0) / 0.0343))
            else:
                self.node.raw_echo_us = None

            distance_cm = self._finite_float(data.get("distance_cm"))
            reported_pulses = data.get("pulses")
            reported_freq = self._finite_float(data.get("frequency_hz"))
            reported_raw_depth = self._finite_float(
                data.get("raw_water_depth_cm")
                if "raw_water_depth_cm" in data
                else data.get("water_depth_cm")
            )
            reported_container_h = self._finite_float(
                data.get("calibrated_mount_height_cm")
                if "calibrated_mount_height_cm" in data
                else data.get("container_height_cm")
            )
            reported_max_water = self._finite_float(data.get("max_water_level_cm"))
            reported_fill_pct = self._finite_float(data.get("fill_percent"))
            flow_lmin = self._finite_float(
                data.get("flow_lmin")
                if "flow_lmin" in data
                else data.get("flow_rate_lmin")
            )
            reported_status = data.get("status")
            error = data.get("error")

            self.node.raw_ping_cm = raw_ping_cm
            self.node.ping_timeout = ping_timeout
            self.node.reported_status = str(reported_status).strip() if reported_status else None
            self.node.error = str(error) if error is not None else None

            if "is_calibrated" in data and data["is_calibrated"] is not None:
                self.node.is_calibrated = bool(data["is_calibrated"])
            elif self.node.reported_status and self.node.reported_status.upper().startswith("UNCALIBRATED"):
                self.node.is_calibrated = False
            else:
                self.node.is_calibrated = True

            if reported_container_h is not None and reported_container_h > 0:
                self.config.container_height_cm = reported_container_h
            if reported_max_water is not None and reported_max_water > 0:
                self.config.max_water_level_cm = reported_max_water

            self.node.calibrated_mount_height_cm = self.config.container_height_cm
            self.node.container_height_cm = self.config.container_height_cm
            max_water = self.config.max_water_level_cm
            self.node.max_water_level_cm = max_water
            self.node.overflow_air_gap_cm = self.config.overflow_air_gap_cm

            pulses_valid = False
            if reported_pulses is not None and not isinstance(reported_pulses, bool):
                try:
                    self.node.pulses = max(0, int(reported_pulses))
                    pulses_valid = True
                except (TypeError, ValueError):
                    pass

            if flow_lmin is not None:
                self.node.flow_lmin = max(0.0, flow_lmin)

            if reported_freq is not None:
                self.node.frequency_hz = max(0.0, reported_freq)
            elif pulses_valid and self.config.publish_interval_ms > 0:
                self.node.frequency_hz = max(
                    0.0, self.node.pulses * (1000.0 / float(self.config.publish_interval_ms))
                )
            elif flow_lmin is not None:
                self.node.frequency_hz = max(
                    0.0, self.node.flow_lmin * self.config.flow_calibration_factor
                )

            if reported_raw_depth is not None:
                raw_depth = max(0.0, reported_raw_depth)
            elif distance_cm is not None:
                raw_depth = max(0.0, self.config.container_height_cm - distance_cm)
                if raw_depth <= self.config.jitter_deadband_cm:
                    raw_depth = 0.0
            else:
                raw_depth = self.node.raw_water_depth_cm

            self.node.raw_water_depth_cm = raw_depth
            self.node.water_depth_cm = max(0.0, min(raw_depth, max_water))
            self.node.overflow_active = self.node.is_calibrated and (raw_depth > max_water)
            self.node.headroom_cm = max(0.0, max_water - self.node.water_depth_cm)

            if distance_cm is not None:
                self.node.distance_cm = distance_cm
                self.node.blind_zone_warning = not (
                    self.config.min_valid_dist_cm <= distance_cm <= self.config.max_valid_dist_cm
                )
            else:
                estimated_dist = max(0.0, self.config.container_height_cm - raw_depth)
                self.node.distance_cm = estimated_dist
                self.node.blind_zone_warning = not (
                    self.config.min_valid_dist_cm <= estimated_dist <= self.config.max_valid_dist_cm
                )

            if reported_fill_pct is not None:
                self.node.fill_percent = max(0.0, min(100.0, reported_fill_pct))
            elif max_water > 0:
                self.node.fill_percent = max(
                    0.0,
                    min(100.0, (self.node.water_depth_cm / max_water) * 100.0),
                )
            else:
                self.node.fill_percent = 0.0

            self._evaluate_state_locked(now)
            return dataclasses.replace(self.node)

    def mark_disconnected(self) -> None:
        with self._lock:
            self.node.connected = False

    def update_config(self, payload: Dict[str, Any], now_epoch: Optional[float] = None) -> Dict[str, Any]:
        now = now_epoch if now_epoch is not None else time.time()
        with self._lock:
            self.config.update_from_dict(payload)
            self.node.calibrated_mount_height_cm = self.config.container_height_cm
            self.node.container_height_cm = self.config.container_height_cm
            max_water = self.config.max_water_level_cm
            self.node.max_water_level_cm = max_water
            self.node.overflow_air_gap_cm = self.config.overflow_air_gap_cm
            self.node.water_depth_cm = max(
                0.0, min(self.node.raw_water_depth_cm, max_water)
            )
            self.node.overflow_active = self.node.is_calibrated and (
                self.node.raw_water_depth_cm > max_water
            )
            self.node.headroom_cm = max(
                0.0, max_water - self.node.water_depth_cm
            )
            if max_water > 0:
                self.node.fill_percent = max(
                    0.0,
                    min(100.0, (self.node.water_depth_cm / max_water) * 100.0),
                )
            if self.node.distance_cm is not None:
                self.node.blind_zone_warning = not (
                    self.config.min_valid_dist_cm
                    <= self.node.distance_cm
                    <= self.config.max_valid_dist_cm
                )
            self._evaluate_state_locked(now)
            return self.config.to_dict()

    def _evaluate_state_locked(self, now: float) -> None:
        raw_depth = self.node.raw_water_depth_cm
        depth = self.node.water_depth_cm
        fill_pct = self.node.fill_percent
        flow = self.node.flow_lmin
        max_water = self.config.max_water_level_cm

        # Exact state machine matching conduit/src/main.cpp lines 198-218
        if not self.node.is_calibrated:
            self.blockage_seconds = 0
            self.near_overflow = False
            self.overflow = False
            self.node.overflow_active = False
            self.state = self.STATE_UNCALIBRATED
            self._close_incident_locked(now)
        elif raw_depth > max_water:
            self.blockage_seconds = self.config.blockage_debounce_sec
            self.near_overflow = True
            self.overflow = True
            self.node.overflow_active = True
            self.state = self.STATE_CRITICAL_OVERFLOW
            self._upsert_incident_locked(now, raw_depth, flow)
        elif depth > self.config.blockage_depth_cm and flow < self.config.min_flow_lmin:
            self.overflow = False
            self.node.overflow_active = False
            self.blockage_seconds += 1
            if self.blockage_seconds >= self.config.blockage_debounce_sec:
                if fill_pct >= self.config.surcharge_fill_pct:
                    self.state = self.STATE_CRITICAL_NEAR_OVERFLOW
                    self.near_overflow = True
                else:
                    self.state = self.STATE_BLOCKAGE_WARNING
                    self.near_overflow = False
                self._upsert_incident_locked(now, raw_depth, flow)
            else:
                self.state = self.STATE_CHECKING_SURCHARGE
                self.near_overflow = fill_pct >= self.config.surcharge_fill_pct
        elif flow >= self.config.min_flow_lmin:
            self.blockage_seconds = 0
            self.near_overflow = False
            self.overflow = False
            self.node.overflow_active = False
            self.state = self.STATE_ACTIVE_RUNOFF
            self._close_incident_locked(now)
        else:
            self.blockage_seconds = 0
            self.near_overflow = False
            self.overflow = False
            self.node.overflow_active = False
            self.state = self.STATE_DRY_IDLE
            self._close_incident_locked(now)

    def _upsert_incident_locked(self, now: float, depth: float, flow: float) -> None:
        if self._active_incident is None:
            self._incident_counter += 1
            iso_now = dt.datetime.fromtimestamp(now, tz=dt.timezone.utc).isoformat()
            incident = BlockageIncident(
                id=f"INC-{self._incident_counter:04d}",
                started_at_iso=iso_now,
                started_at_epoch=now,
                peak_depth_cm=depth,
                min_flow_lmin=flow,
                duration_seconds=float(self.blockage_seconds),
                severity=self.state,
                near_overflow=self.near_overflow,
                overflow=self.overflow,
                active=True,
            )
            self._active_incident = incident
            self.incidents.insert(0, incident)
        else:
            self._active_incident.peak_depth_cm = max(
                self._active_incident.peak_depth_cm, depth
            )
            self._active_incident.min_flow_lmin = min(
                self._active_incident.min_flow_lmin, flow
            )
            self._active_incident.duration_seconds = max(
                float(self.blockage_seconds),
                now - self._active_incident.started_at_epoch,
            )
            self._active_incident.severity = self.state
            if self.near_overflow:
                self._active_incident.near_overflow = True
            if self.overflow:
                self._active_incident.overflow = True

    def _close_incident_locked(self, now: float) -> None:
        if self._active_incident is not None:
            self._active_incident.active = False
            self._active_incident.ended_at_iso = dt.datetime.fromtimestamp(
                now, tz=dt.timezone.utc
            ).isoformat()
            self._active_incident.duration_seconds = max(
                0.0, now - self._active_incident.started_at_epoch
            )
            self._active_incident = None

    def snapshot(self) -> Dict[str, Any]:
        with self._lock:
            now_iso = dt.datetime.now(tz=dt.timezone.utc).isoformat()
            return {
                "timestamp": now_iso,
                "state": self.state,
                "near_overflow": self.near_overflow,
                "overflow": self.overflow,
                "blockage_seconds": self.blockage_seconds,
                "blockage_debounce_sec": self.config.blockage_debounce_sec,
                "node": self.node.to_dict(),
                "config": self.config.to_dict(),
                "incidents": [inc.to_dict() for inc in self.incidents[:50]],
            }


ESP32_ROM_BOOT_PREFIXES = (
    "ets ",
    "rst:",
    "boot:",
    "configsip:",
    "clk_drv:",
    "mode:",
    "load:",
    "entry ",
    "spi_flash",
)

ESP32_USB_VIDS = ("10C4", "1A86", "0403", "303A", "1366", "2341")


def detect_serial_port(ports: Optional[List[Any]] = None) -> Optional[str]:
    """Auto-detect a connected ESP32 USB-to-Serial port, ignoring legacy ttyS* ports."""
    if ports is None:
        if list_ports is None:
            return None
        ports = list(list_ports.comports())

    candidates: List[tuple[int, str]] = []
    for p in ports:
        device = getattr(p, "device", "") or ""
        desc = (getattr(p, "description", "") or "").upper()
        hwid = (getattr(p, "hwid", "") or "").upper()
        if not device:
            continue
        # Skip motherboard legacy serial ports unless explicitly requested
        if device.startswith("/dev/ttyS") and "USB" not in hwid:
            continue

        score = 0
        if any(f"VID:PID={vid}" in hwid or vid in hwid for vid in ESP32_USB_VIDS):
            score += 50
        if any(tok in desc for tok in ("CP210", "CH340", "CH910", "FTDI", "UART", "ESP32", "JTAG")):
            score += 30
        if "USB" in hwid or "TTYUSB" in device.upper() or "TTYACM" in device.upper() or "CU.USB" in device.upper():
            score += 20

        if score > 0:
            candidates.append((score, device))

    if not candidates:
        return None
    candidates.sort(key=lambda item: (-item[0], item[1]))
    return candidates[0][1]


class SerialNodeReader(threading.Thread):
    """Reads 1 Hz serial telemetry lines from the ESP32 catch basin node."""

    def __init__(
        self,
        port: str,
        baud: int,
        engine: HydraulicsEngine,
        stop_event: threading.Event,
    ) -> None:
        super().__init__(daemon=True, name="SerialNodeReader")
        self.port = port
        self.baud = baud
        self.engine = engine
        self.stop_event = stop_event

    def _resolve_port(self) -> Optional[str]:
        if self.port and self.port.lower() != "auto":
            return self.port
        return detect_serial_port()

    def run(self) -> None:
        if serial is None:
            logger.error("pyserial is not installed; cannot open serial port")
            return

        last_status_msg: Optional[str] = None
        while not self.stop_event.is_set():
            target_port = self._resolve_port()
            if not target_port:
                msg = "Waiting for ESP32 USB serial device (pass --port to override)..."
                if last_status_msg != msg:
                    logger.warning(msg)
                    last_status_msg = msg
                self.engine.mark_disconnected()
                self.stop_event.wait(2.0)
                continue

            ser = None
            try:
                logger.info("Connecting ESP32 node on %s @ %d baud...", target_port, self.baud)
                ser = serial.Serial(target_port, self.baud, timeout=0.5)
                self.stop_event.wait(0.1)
                ser.reset_input_buffer()
                last_status_msg = None
                last_warn_text: Optional[str] = None
                last_warn_time = 0.0
                suppressed_warns = 0
                sync_discard_budget = 2
                while not self.stop_event.is_set():
                    raw_line = ser.readline()
                    if not raw_line:
                        continue
                    text = raw_line.decode("utf-8", errors="replace").strip()
                    if not text:
                        continue
                    if text.lower().startswith(ESP32_ROM_BOOT_PREFIXES):
                        logger.debug("Bootloader line: %s", text)
                        continue
                    try:
                        self.engine.process_payload(text, port=target_port)
                        sync_discard_budget = 0
                        suppressed_warns = 0
                        last_warn_text = None
                    except (json.JSONDecodeError, ValueError) as exc:
                        if sync_discard_budget > 0:
                            sync_discard_budget -= 1
                            continue
                        now = time.monotonic()
                        if text == last_warn_text and (now - last_warn_time) < 5.0:
                            suppressed_warns += 1
                            continue
                        if suppressed_warns > 0:
                            logger.warning(
                                "Suppressed %d repeated unrecognized serial line(s)",
                                suppressed_warns,
                            )
                            suppressed_warns = 0
                        logger.warning("Ignored serial line (%s): %s", exc, text)
                        last_warn_text = text
                        last_warn_time = now
            except Exception as exc:
                err_msg = f"Serial error on {target_port}: {exc}"
                if last_status_msg != err_msg:
                    logger.warning("%s (retrying...)", err_msg)
                    last_status_msg = err_msg
                self.engine.mark_disconnected()
                self.stop_event.wait(2.0)
            finally:
                if ser is not None:
                    try:
                        ser.close()
                    except Exception:
                        pass


class SimulationFeed(threading.Thread):
    """Generates realistic catch basin telemetry matching conduit/src/main.cpp."""

    def __init__(
        self,
        engine: HydraulicsEngine,
        mode: str,
        stop_event: threading.Event,
    ) -> None:
        super().__init__(daemon=True, name="SimulationFeed")
        self.engine = engine
        self.mode = mode
        self.stop_event = stop_event
        self._tick = 0
        self._smoothed_dist: Optional[float] = None
        self._sim_debounce = 0

    def run(self) -> None:
        while not self.stop_event.is_set():
            self._tick += 1
            mode = self.mode
            if mode == "cycle":
                phase = (self._tick // 10) % 5
                mode = ("dry", "runoff", "blockage", "near_overflow", "overflow")[phase]

            cfg = self.engine.config
            mount_h = cfg.container_height_cm
            max_water = cfg.max_water_level_cm

            is_calibrated = mode != "uncalibrated"
            if mode == "uncalibrated":
                raw_target_depth = 0.0
                flow = 0.00
            elif mode == "dry":
                raw_target_depth = 0.0
                flow = 0.00
            elif mode == "runoff":
                raw_target_depth = min(max_water, 2.8 + 0.7 * math.sin(self._tick * 0.35))
                flow = 2.60 + 0.60 * math.sin(self._tick * 0.35)
            elif mode == "blockage":
                raw_target_depth = min(max_water, 5.6 + 0.4 * math.sin(self._tick * 0.3))
                flow = 0.13
            elif mode == "near_overflow":
                raw_target_depth = min(max_water, 8.6 + 0.35 * math.sin(self._tick * 0.3))
                flow = 0.00
            else:  # overflow (> 10.0 cm)
                raw_target_depth = max_water + 1.4 + 0.3 * math.sin(self._tick * 0.3)
                flow = 0.00

            target_air_gap = max(2.0, mount_h - raw_target_depth)
            if self._smoothed_dist is None:
                self._smoothed_dist = target_air_gap
            next_smoothed = (cfg.ema_alpha * target_air_gap) + (
                (1.0 - cfg.ema_alpha) * self._smoothed_dist
            )
            if abs(next_smoothed - self._smoothed_dist) >= cfg.jitter_deadband_cm or mode == "dry":
                self._smoothed_dist = next_smoothed
            filtered_dist = max(0.0, self._smoothed_dist)

            raw_depth = max(0.0, mount_h - filtered_dist)
            if raw_depth <= cfg.jitter_deadband_cm:
                raw_depth = 0.0
            clamped_depth = min(raw_depth, max_water)
            fill_pct = (clamped_depth / max_water) * 100.0 if max_water > 0 else 0.0

            freq_hz = flow * cfg.flow_calibration_factor
            pulses = int(round(freq_hz))
            actual_flow = pulses / cfg.flow_calibration_factor

            # Simulate raw HC-SR04 ping jitter (occasional timeout every 13 ticks)
            raw_ping_timeout = (self._tick % 13 == 0)
            if raw_ping_timeout:
                raw_us_str = "TIMEOUT (0 us)"
            else:
                raw_jitter = 0.45 * math.sin(self._tick * 1.9)
                raw_ping_cm = max(2.0, filtered_dist + raw_jitter)
                raw_echo_us = int(round((raw_ping_cm * 2.0) / 0.0343))
                raw_us_str = f"{raw_ping_cm:.1f} cm ({raw_echo_us} us)"

            # Compute exact main.cpp status string
            if not is_calibrated:
                self._sim_debounce = 0
                status = HydraulicsEngine.STATE_UNCALIBRATED
            elif raw_depth > max_water:
                self._sim_debounce = cfg.blockage_debounce_sec
                status = HydraulicsEngine.STATE_CRITICAL_OVERFLOW
            elif clamped_depth > cfg.blockage_depth_cm and actual_flow < cfg.min_flow_lmin:
                self._sim_debounce += 1
                if self._sim_debounce >= cfg.blockage_debounce_sec:
                    status = (
                        HydraulicsEngine.STATE_CRITICAL_NEAR_OVERFLOW
                        if fill_pct >= cfg.surcharge_fill_pct
                        else HydraulicsEngine.STATE_BLOCKAGE_WARNING
                    )
                else:
                    status = HydraulicsEngine.STATE_CHECKING_SURCHARGE
            elif actual_flow >= cfg.min_flow_lmin:
                self._sim_debounce = 0
                status = HydraulicsEngine.STATE_ACTIVE_RUNOFF
            else:
                self._sim_debounce = 0
                status = HydraulicsEngine.STATE_DRY_IDLE

            line = (
                f"[RAW] US: {raw_us_str} | "
                f"Flow: {pulses} pulses ({float(pulses):.1f} Hz)  ||  "
                f"[CALC] AirGap: {filtered_dist:.1f} / {mount_h:.1f} cm | "
                f"Depth: {raw_depth:.1f} / {max_water:.0f} cm ({fill_pct:.0f}%) | "
                f"Flow: {actual_flow:.2f} L/min | "
                f"Status: {status}"
            )
            self.engine.process_payload(line, port="SIM-USB0")
            self.stop_event.wait(1.0)


class ConduitBridgeServer:
    """Asyncio WebSocket (RFC 6455) + HTTP server with zero external dependencies."""

    def __init__(self, engine: HydraulicsEngine, ws_port: int = 8765, http_port: int = 5000) -> None:
        self.engine = engine
        self.ws_port = ws_port
        self.http_port = http_port
        self.ws_clients: Set[asyncio.StreamWriter] = set()

    @staticmethod
    def _encode_ws_frame(payload_text: str, opcode: int = 0x1) -> bytes:
        data = payload_text.encode("utf-8")
        length = len(data)
        header = bytearray([0x80 | (opcode & 0x0F)])
        if length < 126:
            header.append(length)
        elif length < 65536:
            header.append(126)
            header.extend(struct.pack("!H", length))
        else:
            header.append(127)
            header.extend(struct.pack("!Q", length))
        return bytes(header) + data

    @staticmethod
    async def _read_ws_frame(reader: asyncio.StreamReader) -> Optional[tuple[int, bytes]]:
        try:
            b1, b2 = await reader.readexactly(2)
        except asyncio.IncompleteReadError:
            return None

        opcode = b1 & 0x0F
        if opcode == 0x8:  # Close frame
            return None

        masked = bool(b2 & 0x80)
        length = b2 & 0x7F
        if length == 126:
            length = struct.unpack("!H", await reader.readexactly(2))[0]
        elif length == 127:
            length = struct.unpack("!Q", await reader.readexactly(8))[0]

        mask_key = await reader.readexactly(4) if masked else b""
        payload = bytearray(await reader.readexactly(length))
        if masked:
            for i in range(length):
                payload[i] ^= mask_key[i % 4]

        return opcode, bytes(payload)

    async def handle_ws(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            raw_headers = await reader.readuntil(b"\r\n\r\n")
            header_lines = raw_headers.decode("utf-8", errors="replace").split("\r\n")
            headers: Dict[str, str] = {}
            for line in header_lines[1:]:
                if ":" in line:
                    k, v = line.split(":", 1)
                    headers[k.strip().lower()] = v.strip()

            key = headers.get("sec-websocket-key")
            if not key:
                writer.close()
                return

            accept = base64.b64encode(
                hashlib.sha1((key + WS_MAGIC_GUID).encode("utf-8")).digest()
            ).decode("ascii")

            response = (
                "HTTP/1.1 101 Switching Protocols\r\n"
                "Upgrade: websocket\r\n"
                "Connection: Upgrade\r\n"
                f"Sec-WebSocket-Accept: {accept}\r\n\r\n"
            )
            writer.write(response.encode("ascii"))
            await writer.drain()

            self.ws_clients.add(writer)
            writer.write(self._encode_ws_frame(json.dumps(self.engine.snapshot())))
            await writer.drain()

            while True:
                frame = await self._read_ws_frame(reader)
                if frame is None:
                    break
                opcode, payload_bytes = frame
                if opcode == 0x9:  # Ping -> Pong
                    writer.write(self._encode_ws_frame(payload_bytes.decode("utf-8", errors="ignore"), opcode=0xA))
                    await writer.drain()
                    continue
                if opcode != 0x1 or not payload_bytes:
                    continue
                try:
                    cmd = json.loads(payload_bytes.decode("utf-8", errors="replace"))
                    if isinstance(cmd, dict) and cmd.get("type") == "config":
                        cfg = cmd.get("config") or {}
                        self.engine.update_config(cfg)
                        await self.broadcast_snapshot()
                except json.JSONDecodeError:
                    pass
        except Exception:
            pass
        finally:
            self.ws_clients.discard(writer)
            try:
                writer.close()
            except Exception:
                pass

    async def broadcast_snapshot(self) -> None:
        if not self.ws_clients:
            return
        frame = self._encode_ws_frame(json.dumps(self.engine.snapshot()))
        dead: List[asyncio.StreamWriter] = []
        for client in list(self.ws_clients):
            try:
                client.write(frame)
                await client.drain()
            except Exception:
                dead.append(client)
        for client in dead:
            self.ws_clients.discard(client)

    async def broadcaster_loop(self) -> None:
        while True:
            await asyncio.sleep(1.0)
            await self.broadcast_snapshot()

    @staticmethod
    def _http_response(status: str, body: Any) -> bytes:
        payload = json.dumps(body).encode("utf-8")
        headers = (
            f"HTTP/1.1 {status}\r\n"
            "Content-Type: application/json\r\n"
            f"Content-Length: {len(payload)}\r\n"
            "Access-Control-Allow-Origin: *\r\n"
            "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
            "Access-Control-Allow-Headers: Content-Type\r\n"
            "Connection: close\r\n\r\n"
        ).encode("ascii")
        return headers + payload

    async def handle_http(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        try:
            raw_head = await reader.readuntil(b"\r\n\r\n")
            lines = raw_head.decode("utf-8", errors="replace").split("\r\n")
            request_line = lines[0].split(" ")
            method = request_line[0].upper() if len(request_line) >= 1 else "GET"
            path = request_line[1].split("?")[0] if len(request_line) >= 2 else "/"

            headers: Dict[str, str] = {}
            for line in lines[1:]:
                if ":" in line:
                    k, v = line.split(":", 1)
                    headers[k.strip().lower()] = v.strip()

            body_bytes = b""
            content_length = int(headers.get("content-length", "0") or "0")
            if content_length > 0:
                body_bytes = await reader.readexactly(content_length)

            if method == "OPTIONS":
                writer.write(self._http_response("204 No Content", {}))
            elif method == "GET" and path == "/data":
                writer.write(self._http_response("200 OK", self.engine.snapshot()))
            elif method == "GET" and path == "/config":
                writer.write(self._http_response("200 OK", self.engine.config.to_dict()))
            elif method == "POST" and path == "/config":
                payload = json.loads(body_bytes.decode("utf-8") or "{}")
                updated = self.engine.update_config(payload)
                await self.broadcast_snapshot()
                writer.write(self._http_response("200 OK", updated))
            elif method == "GET" and path == "/incidents":
                writer.write(self._http_response("200 OK", self.engine.snapshot()["incidents"]))
            elif method == "GET" and path == "/health":
                writer.write(self._http_response("200 OK", {"status": "ok"}))
            else:
                writer.write(self._http_response("404 Not Found", {"error": "not_found"}))
            await writer.drain()
        except Exception:
            pass
        finally:
            try:
                writer.close()
            except Exception:
                pass

    async def run(self) -> None:
        ws_server = await asyncio.start_server(self.handle_ws, "0.0.0.0", self.ws_port)
        http_server = await asyncio.start_server(self.handle_http, "0.0.0.0", self.http_port)
        logger.info("WebSocket server listening on ws://0.0.0.0:%d", self.ws_port)
        logger.info("HTTP bridge listening on http://0.0.0.0:%d/data", self.http_port)
        async with ws_server, http_server:
            await asyncio.gather(
                ws_server.serve_forever(),
                http_server.serve_forever(),
                self.broadcaster_loop(),
            )


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Conduit Catch Basin Telemetry Bridge")
    parser.add_argument(
        "--port",
        "--port-a",
        dest="port",
        default="auto",
        help="Serial port for ESP32 catch basin node, or 'auto' to detect USB serial (default: auto)",
    )
    parser.add_argument("--baud", type=int, default=115200, help="Serial baud rate (default: 115200)")
    parser.add_argument("--ws-port", type=int, default=8765, help="WebSocket port (default: 8765)")
    parser.add_argument("--http-port", type=int, default=5000, help="HTTP port (default: 5000)")
    parser.add_argument(
        "--simulate",
        choices=("dry", "runoff", "blockage", "near_overflow", "overflow", "uncalibrated", "cycle"),
        default=None,
        help="Run built-in catch basin simulator instead of physical serial port",
    )
    parser.add_argument(
        "--debounce",
        "--persistence",
        dest="debounce",
        type=int,
        default=3,
        help="Blockage debounce window in seconds (default: 3, matching conduit/src/main.cpp)",
    )
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    engine = HydraulicsEngine(CalibrationConfig(blockage_debounce_sec=args.debounce))
    stop_event = threading.Event()

    if args.simulate:
        logger.info("Starting bridge in SIMULATION mode (%s)", args.simulate)
        worker: threading.Thread = SimulationFeed(engine, args.simulate, stop_event)
    else:
        worker = SerialNodeReader(args.port, args.baud, engine, stop_event)
    worker.start()

    server = ConduitBridgeServer(engine, ws_port=args.ws_port, http_port=args.http_port)
    try:
        asyncio.run(server.run())
    except KeyboardInterrupt:
        logger.info("Shutting down Conduit bridge...")
    finally:
        stop_event.set()
        worker.join(timeout=2.0)


if __name__ == "__main__":
    main()
