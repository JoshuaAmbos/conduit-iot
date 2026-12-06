#!/usr/bin/env python3
"""Conduit Catch Basin Serial, WebSocket & HTTP Telemetry Bridge.

Reads 1 Hz serial telemetry lines at 115200 baud from the ESP32 catch basin
node (matching hello_iot/src/main.cpp):
    Dist: 17.0 / 20.0 cm | Depth: 3.0 cm (30%) | Flow: 1.60 L/min (12 pulses) | Status: ACTIVE RUNOFF
    Dist: 20.0 / 20.0 cm | Depth: 0.0 cm (0%) | Flow: 0.00 L/min (0 pulses) | Status: DRY / IDLE

Also accepts newline-delimited JSON payloads for flexibility, tracks blockage
debounce and incident history, and broadcasts unified state packets over
WebSocket (ws://0.0.0.0:8765) and HTTP (http://0.0.0.0:5000).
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
except ImportError:
    serial = None  # Allows --simulate and unit tests without pyserial installed.

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(message)s",
)
logger = logging.getLogger("conduit.bridge")

WS_MAGIC_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

# Exact 1 Hz serial format emitted by hello_iot/src/main.cpp
MAIN_CPP_SERIAL_RE = re.compile(
    r"Dist:\s*(?P<dist>[-+]?\d+(?:\.\d+)?)\s*/\s*"
    r"(?P<container_height>[-+]?\d+(?:\.\d+)?)\s*cm\s*\|\s*"
    r"Depth:\s*(?P<depth>[-+]?\d+(?:\.\d+)?)\s*cm\s*"
    r"\((?P<fill_pct>[-+]?\d+(?:\.\d+)?)%\)\s*\|\s*"
    r"Flow:\s*(?P<flow>[-+]?\d+(?:\.\d+)?)\s*L/min\s*"
    r"\((?P<pulses>\d+)\s*pulses\)\s*\|\s*"
    r"Status:\s*(?P<status>.+?)\s*$",
    re.IGNORECASE,
)

# Legacy fallback formats
LEGACY_RAW_PING_RE = re.compile(
    r"\[RAW\]\s*Ping:\s*(?P<raw_ping>TIMEOUT|[-+]?\d+(?:\.\d+)?\s*cm)\s*\|\s*"
    r"Pulses:\s*(?P<pulses>\d+)\s*\|\|\s*"
    r"(?:\[CALIBRATED\]\s*)?FilteredDist:\s*(?P<dist>[-+]?\d+(?:\.\d+)?)\s*/\s*"
    r"(?P<container_height>[-+]?\d+(?:\.\d+)?)\s*cm\s*\|\s*"
    r"Depth:\s*(?P<depth>[-+]?\d+(?:\.\d+)?)\s*cm\s*"
    r"\((?P<fill_pct>[-+]?\d+(?:\.\d+)?)%\)\s*\|\s*"
    r"Flow:\s*(?P<flow>[-+]?\d+(?:\.\d+)?)\s*L/min\s*\|\s*"
    r"Status:\s*(?P<status>.+?)\s*$",
    re.IGNORECASE,
)

# Legacy fallback formats
RAW_CALC_SERIAL_RE = re.compile(
    r"\[RAW\]\s*Dist:\s*(?P<dist>[-+]?\d+(?:\.\d+)?)\s*cm\s*"
    r"\(Base:\s*(?P<base>[-+]?\d+(?:\.\d+)?)\s*cm\)\s*\|\s*"
    r"Pulses:\s*(?P<pulses>\d+)\s*\((?P<freq>[-+]?\d+(?:\.\d+)?)\s*Hz\)\s*\|\|\s*"
    r"\[CALC\]\s*Depth:\s*(?P<depth>[-+]?\d+(?:\.\d+)?)\s*/\s*"
    r"(?P<container_height>[-+]?\d+(?:\.\d+)?)\s*cm\s*"
    r"\((?P<fill_pct>[-+]?\d+(?:\.\d+)?)%\)\s*\|\s*"
    r"Flow:\s*(?P<flow>[-+]?\d+(?:\.\d+)?)\s*L/min\s*\|\s*"
    r"Status:\s*(?P<status>.+?)\s*$",
    re.IGNORECASE,
)

SERIAL_LINE_RE = re.compile(
    r"Depth:\s*(?P<depth>[-+]?\d+(?:\.\d+)?)\s*/\s*"
    r"(?P<container_height>[-+]?\d+(?:\.\d+)?)\s*cm\s*"
    r"\((?P<fill_pct>[-+]?\d+(?:\.\d+)?)%\)\s*\|\s*"
    r"Flow:\s*(?P<flow>[-+]?\d+(?:\.\d+)?)\s*L/min\s*\|\s*"
    r"Status:\s*(?P<status>.+?)\s*$",
    re.IGNORECASE,
)


@dataclasses.dataclass
class CalibrationConfig:
    """Configuration constants matching hello_iot/src/main.cpp."""

    container_height_cm: float = 20.0
    max_water_level_cm: float = 10.0
    dry_fill_pct: float = 15.0
    blockage_fill_pct: float = 40.0
    surcharge_fill_pct: float = 80.0
    min_flow_lmin: float = 0.50
    blockage_debounce_sec: int = 3
    min_valid_dist_cm: float = 2.0
    max_valid_dist_cm: float = 400.0
    flow_calibration_factor: float = 7.5
    publish_interval_ms: int = 1000

    @property
    def dry_threshold_cm(self) -> float:
        return self.max_water_level_cm * (self.dry_fill_pct / 100.0)

    @property
    def blockage_depth_cm(self) -> float:
        return self.max_water_level_cm * (self.blockage_fill_pct / 100.0)

    @property
    def surcharge_depth_cm(self) -> float:
        return self.max_water_level_cm * (self.surcharge_fill_pct / 100.0)

    def to_dict(self) -> Dict[str, Any]:
        data = dataclasses.asdict(self)
        data["dry_threshold_cm"] = round(self.dry_threshold_cm, 2)
        data["blockage_depth_cm"] = round(self.blockage_depth_cm, 2)
        data["surcharge_depth_cm"] = round(self.surcharge_depth_cm, 2)
        return data

    def update_from_dict(self, payload: Dict[str, Any]) -> None:
        float_fields = (
            "container_height_cm",
            "max_water_level_cm",
            "dry_fill_pct",
            "blockage_fill_pct",
            "surcharge_fill_pct",
            "min_flow_lmin",
            "min_valid_dist_cm",
            "max_valid_dist_cm",
            "flow_calibration_factor",
        )
        for field_name in float_fields:
            if field_name in payload and payload[field_name] is not None:
                val = float(payload[field_name])
                if math.isfinite(val) and val >= 0:
                    setattr(self, field_name, val)

        if "blockage_debounce_sec" in payload and payload["blockage_debounce_sec"] is not None:
            sec = int(payload["blockage_debounce_sec"])
            if sec >= 1:
                self.blockage_debounce_sec = sec


@dataclasses.dataclass
class NodeState:
    port: Optional[str] = None
    connected: bool = False
    raw_ping_cm: Optional[float] = None
    ping_timeout: bool = False
    distance_cm: Optional[float] = None
    pulses: int = 0
    frequency_hz: float = 0.0
    water_depth_cm: float = 0.0
    container_height_cm: float = 20.0
    max_water_level_cm: float = 10.0
    headroom_cm: float = 10.0
    fill_percent: float = 0.0
    flow_lmin: float = 0.0
    reported_status: Optional[str] = None
    raw_line: Optional[str] = None
    blind_zone_warning: bool = False
    error: Optional[str] = None
    last_updated_epoch: Optional[float] = None

    def to_dict(self) -> Dict[str, Any]:
        return {
            "port": self.port,
            "connected": self.connected,
            "raw_ping_cm": round(self.raw_ping_cm, 1) if self.raw_ping_cm is not None else None,
            "ping_timeout": self.ping_timeout,
            "distance_cm": round(self.distance_cm, 1) if self.distance_cm is not None else None,
            "pulses": self.pulses,
            "frequency_hz": round(self.frequency_hz, 1),
            "water_depth_cm": round(self.water_depth_cm, 1),
            "container_height_cm": round(self.container_height_cm, 1),
            "max_water_level_cm": round(self.max_water_level_cm, 1),
            "headroom_cm": round(self.headroom_cm, 1),
            "fill_percent": round(self.fill_percent, 1),
            "flow_lmin": round(self.flow_lmin, 2),
            "reported_status": self.reported_status,
            "raw_line": self.raw_line,
            "blind_zone_warning": self.blind_zone_warning,
            "sensor_type": "HC-SR04",
            "pins": {"trig": 26, "echo": 25, "flow": 27},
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
            "active": self.active,
        }


class HydraulicsEngine:
    """Single-node catch basin state machine matching hello_iot/src/main.cpp."""

    STATE_DRY_IDLE = "DRY / IDLE"
    STATE_ACTIVE_RUNOFF = "ACTIVE RUNOFF"
    STATE_CHECKING_SURCHARGE = "CHECKING SURCHARGE"
    STATE_BLOCKAGE_WARNING = "BLOCKAGE WARNING"
    STATE_CRITICAL_NEAR_OVERFLOW = "CRITICAL: NEAR OVERFLOW"

    KNOWN_STATES = {
        STATE_DRY_IDLE,
        STATE_ACTIVE_RUNOFF,
        STATE_CHECKING_SURCHARGE,
        STATE_BLOCKAGE_WARNING,
        STATE_CRITICAL_NEAR_OVERFLOW,
    }

    def __init__(self, config: Optional[CalibrationConfig] = None) -> None:
        self.config = config or CalibrationConfig()
        self.node = NodeState(
            container_height_cm=self.config.container_height_cm,
            max_water_level_cm=self.config.max_water_level_cm,
            headroom_cm=self.config.max_water_level_cm,
        )
        self.state: str = self.STATE_DRY_IDLE
        self.near_overflow: bool = False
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
        """Parse hello_iot/src/main.cpp's 1 Hz serial line or JSON payload."""
        stripped = text.strip()
        if not stripped:
            raise ValueError("Empty serial line")

        main_match = MAIN_CPP_SERIAL_RE.match(stripped)
        if main_match:
            return {
                "distance_cm": float(main_match.group("dist")),
                "container_height_cm": float(main_match.group("container_height")),
                "water_depth_cm": float(main_match.group("depth")),
                "fill_percent": float(main_match.group("fill_pct")),
                "flow_lmin": float(main_match.group("flow")),
                "pulses": int(main_match.group("pulses")),
                "status": main_match.group("status").strip(),
                "raw_line": stripped,
            }

        legacy_match = LEGACY_RAW_PING_RE.match(stripped)
        if legacy_match:
            raw_ping_str = legacy_match.group("raw_ping").strip()
            ping_timeout = raw_ping_str.upper() == "TIMEOUT"
            raw_ping_cm: Optional[float] = None
            if not ping_timeout:
                raw_ping_cm = float(raw_ping_str.lower().replace("cm", "").strip())
            return {
                "raw_ping_cm": raw_ping_cm,
                "ping_timeout": ping_timeout,
                "distance_cm": float(legacy_match.group("dist")),
                "container_height_cm": float(legacy_match.group("container_height")),
                "pulses": int(legacy_match.group("pulses")),
                "water_depth_cm": float(legacy_match.group("depth")),
                "fill_percent": float(legacy_match.group("fill_pct")),
                "flow_lmin": float(legacy_match.group("flow")),
                "status": legacy_match.group("status").strip(),
                "raw_line": stripped,
            }

        raw_calc_match = RAW_CALC_SERIAL_RE.match(stripped)
        if raw_calc_match:
            return {
                "distance_cm": float(raw_calc_match.group("dist")),
                "pulses": int(raw_calc_match.group("pulses")),
                "frequency_hz": float(raw_calc_match.group("freq")),
                "water_depth_cm": float(raw_calc_match.group("depth")),
                "container_height_cm": float(raw_calc_match.group("container_height")),
                "fill_percent": float(raw_calc_match.group("fill_pct")),
                "flow_lmin": float(raw_calc_match.group("flow")),
                "status": raw_calc_match.group("status").strip(),
                "raw_line": stripped,
            }

        match = SERIAL_LINE_RE.match(stripped)
        if match:
            return {
                "water_depth_cm": float(match.group("depth")),
                "container_height_cm": float(match.group("container_height")),
                "fill_percent": float(match.group("fill_pct")),
                "flow_lmin": float(match.group("flow")),
                "status": match.group("status").strip(),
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

            raw_ping_cm = self._finite_float(data.get("raw_ping_cm"))
            ping_timeout = bool(data.get("ping_timeout", False))
            if "raw_ping_cm" in data and raw_ping_cm is None:
                ping_timeout = True
            distance_cm = self._finite_float(data.get("distance_cm"))
            reported_pulses = data.get("pulses")
            reported_freq = self._finite_float(data.get("frequency_hz"))
            reported_depth = self._finite_float(data.get("water_depth_cm"))
            reported_container_h = self._finite_float(data.get("container_height_cm"))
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

            if reported_container_h is not None and reported_container_h > 0:
                self.config.container_height_cm = reported_container_h
            self.node.container_height_cm = self.config.container_height_cm
            max_water = self.config.max_water_level_cm
            self.node.max_water_level_cm = max_water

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

            if reported_depth is not None:
                self.node.water_depth_cm = max(
                    0.0, min(reported_depth, max_water)
                )
            elif distance_cm is not None:
                self.node.water_depth_cm = max(
                    0.0,
                    min(
                        self.config.container_height_cm - distance_cm,
                        max_water,
                    ),
                )

            self.node.headroom_cm = max(
                0.0, max_water - self.node.water_depth_cm
            )

            if distance_cm is not None:
                self.node.distance_cm = distance_cm
                self.node.blind_zone_warning = not (
                    self.config.min_valid_dist_cm <= distance_cm <= self.config.max_valid_dist_cm
                )
            else:
                estimated_dist = max(
                    0.0, self.config.container_height_cm - self.node.water_depth_cm
                )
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
            self.node.container_height_cm = self.config.container_height_cm
            max_water = self.config.max_water_level_cm
            self.node.max_water_level_cm = max_water
            self.node.water_depth_cm = max(
                0.0, min(self.node.water_depth_cm, max_water)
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
        depth = self.node.water_depth_cm
        fill_pct = self.node.fill_percent
        flow = self.node.flow_lmin

        # Exact three-state edge-correlation logic from hello_iot/src/main.cpp (water level > 4 cm & low/no flow)
        if depth > self.config.blockage_depth_cm and flow < self.config.min_flow_lmin:
            self.blockage_seconds += 1
            if self.blockage_seconds >= self.config.blockage_debounce_sec:
                if fill_pct >= self.config.surcharge_fill_pct:
                    self.state = self.STATE_CRITICAL_NEAR_OVERFLOW
                    self.near_overflow = True
                else:
                    self.state = self.STATE_BLOCKAGE_WARNING
                    self.near_overflow = False
                self._upsert_incident_locked(now, depth, flow)
            else:
                self.state = self.STATE_CHECKING_SURCHARGE
                self.near_overflow = fill_pct >= self.config.surcharge_fill_pct
        elif flow >= self.config.min_flow_lmin:
            self.blockage_seconds = 0
            self.near_overflow = False
            self.state = self.STATE_ACTIVE_RUNOFF
            self._close_incident_locked(now)
        else:
            self.blockage_seconds = 0
            self.near_overflow = False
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
                "blockage_seconds": self.blockage_seconds,
                "blockage_debounce_sec": self.config.blockage_debounce_sec,
                "node": self.node.to_dict(),
                "config": self.config.to_dict(),
                "incidents": [inc.to_dict() for inc in self.incidents[:50]],
            }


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

    def run(self) -> None:
        if serial is None:
            logger.error("pyserial is not installed; cannot open %s", self.port)
            return

        while not self.stop_event.is_set():
            ser = None
            try:
                logger.info("Connecting ESP32 node on %s @ %d baud...", self.port, self.baud)
                ser = serial.Serial(self.port, self.baud, timeout=1.5)
                ser.reset_input_buffer()
                last_warn_text: Optional[str] = None
                last_warn_time = 0.0
                suppressed_warns = 0
                while not self.stop_event.is_set():
                    raw_line = ser.readline()
                    if not raw_line:
                        continue
                    text = raw_line.decode("utf-8", errors="replace").strip()
                    if not text:
                        continue
                    try:
                        self.engine.process_payload(text, port=self.port)
                        suppressed_warns = 0
                        last_warn_text = None
                    except (json.JSONDecodeError, ValueError) as exc:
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
                logger.warning("Serial error on %s: %s", self.port, exc)
                self.engine.mark_disconnected()
                self.stop_event.wait(2.0)
            finally:
                if ser is not None:
                    try:
                        ser.close()
                    except Exception:
                        pass


class SimulationFeed(threading.Thread):
    """Generates realistic catch basin telemetry matching hello_iot/src/main.cpp."""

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

    def run(self) -> None:
        while not self.stop_event.is_set():
            self._tick += 1
            mode = self.mode
            if mode == "cycle":
                phase = (self._tick // 12) % 4
                mode = ("dry", "runoff", "blockage", "overflow")[phase]

            container_h = self.engine.config.container_height_cm
            max_water = self.engine.config.max_water_level_cm

            if mode == "dry":
                depth = max(0.0, 0.4 + 0.3 * math.sin(self._tick * 0.4))
                flow = 0.00
                status = "DRY / IDLE"
            elif mode == "runoff":
                depth = min(max_water, 2.8 + 0.8 * math.sin(self._tick * 0.35))
                flow = 2.80 + 0.65 * math.sin(self._tick * 0.35)
                status = "ACTIVE RUNOFF"
            elif mode == "blockage":
                depth = min(max_water, 5.6 + 0.5 * math.sin(self._tick * 0.3))
                flow = 0.13
                status = "BLOCKAGE WARNING"
            else:  # overflow
                depth = min(max_water, 8.4 + 0.4 * math.sin(self._tick * 0.3))
                flow = 0.00
                status = "CRITICAL: NEAR OVERFLOW"

            fill_pct = (depth / max_water) * 100.0 if max_water > 0 else 0.0
            filtered_dist = max(0.0, container_h - depth)
            freq_hz = flow * self.engine.config.flow_calibration_factor
            pulses = int(round(freq_hz))
            actual_flow = pulses / self.engine.config.flow_calibration_factor

            line = (
                f"Dist: {filtered_dist:.1f} / {container_h:.1f} cm | "
                f"Depth: {depth:.1f} cm ({fill_pct:.0f}%) | "
                f"Flow: {actual_flow:.2f} L/min ({pulses} pulses) | "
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
    def _encode_ws_frame(payload_text: str) -> bytes:
        data = payload_text.encode("utf-8")
        length = len(data)
        header = bytearray([0x81])  # FIN + text frame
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
    async def _read_ws_frame(reader: asyncio.StreamReader) -> Optional[str]:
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

        if opcode == 0x1:
            return payload.decode("utf-8", errors="replace")
        return ""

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
                msg = await self._read_ws_frame(reader)
                if msg is None:
                    break
                if not msg:
                    continue
                try:
                    cmd = json.loads(msg)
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
        default="/dev/ttyUSB0",
        help="Serial port for ESP32 catch basin node (default: /dev/ttyUSB0)",
    )
    parser.add_argument("--baud", type=int, default=115200, help="Serial baud rate (default: 115200)")
    parser.add_argument("--ws-port", type=int, default=8765, help="WebSocket port (default: 8765)")
    parser.add_argument("--http-port", type=int, default=5000, help="HTTP port (default: 5000)")
    parser.add_argument(
        "--simulate",
        choices=("dry", "runoff", "blockage", "overflow", "cycle"),
        default=None,
        help="Run built-in catch basin simulator instead of physical serial port",
    )
    parser.add_argument(
        "--debounce",
        type=int,
        default=3,
        help="Blockage debounce window in seconds (default: 3, matching main.cpp)",
    )
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    engine = HydraulicsEngine(CalibrationConfig(blockage_debounce_sec=args.debounce))
    stop_event = threading.Event()

    if args.simulate:
        logger.info("Starting bridge in SIMULATION mode (%s)", args.simulate)
        sim = SimulationFeed(engine, args.simulate, stop_event)
        sim.start()
    else:
        reader = SerialNodeReader(args.port, args.baud, engine, stop_event)
        reader.start()

    server = ConduitBridgeServer(engine, ws_port=args.ws_port, http_port=args.http_port)
    try:
        asyncio.run(server.run())
    except KeyboardInterrupt:
        logger.info("Shutting down Conduit bridge...")
    finally:
        stop_event.set()


if __name__ == "__main__":
    main()
