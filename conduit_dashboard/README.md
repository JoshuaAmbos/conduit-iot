# Conduit — Catch Basin Telemetry Bridge & Dashboard

Serial-to-WebSocket/HTTP telemetry bridge (`bridge.py`) and Flutter real-time dashboard (`lib/`) tailored to the ESP32 catch basin firmware in [`../conduit/src/main.cpp`](../conduit/src/main.cpp).

## Architecture

- **`bridge.py`**: Single-node USB Serial reader (`115200 baud`, 1 Hz `[RAW] ... || [CALC] ...` telemetry & boot calibration messages) + hydraulic state machine + WebSocket (`ws://0.0.0.0:8765`) & HTTP (`http://0.0.0.0:5000`) server.
- **`lib/`**: Flutter Web/Desktop dashboard with:
  - Live WebSocket streaming (`ws://localhost:8765`) with automatic HTTP polling fallback (`http://localhost:5000/data`).
  - Built-in **Demo Mode** with presets for all `main.cpp` states: *Dry / Idle*, *Active Runoff*, *Blockage Warning*, *Near Overflow*, *Overflow (> 10 cm)*, and *Uncalibrated*.
  - Animated **Catch Basin Cross-Section** showing auto-calibrated mount height, 2 cm HC-SR04 blind zone, blockage (`4.0 cm`), surcharge (`80% / 8.0 cm`), and overflow (`> 10.0 cm`) thresholds.
  - Synchronized `fl_chart` trend charts: **Water Depth**, **Flow Rate**, and **Stabilized AirGap vs. Raw Ping**.
  - Timestamped **Incident Log** with one-click **Export CSV**.
  - **Calibration & DSP** drawer synced with `conduit/src/main.cpp` (`CALIBRATED_MOUNT_CM`, `MAX_WATER_LEVEL_CM`, `BLOCKAGE_DEPTH_CM`, `SURCHARGE_FILL_PCT`, `MIN_FLOW_LMIN`, `BLOCKAGE_DEBOUNCE_SEC`, and read-only DSP parameters: 7 pings @ 50 ms, middle-3 trimmed mean, EMA α=0.35, ±0.30 cm deadband).

## 1. Running the Serial & WebSocket Bridge

Install `pyserial` (only required when reading a physical ESP32 board):

```bash
pip install -r requirements.txt
```

### With Physical ESP32 Hardware

```bash
# Auto-detect connected ESP32 USB serial port (e.g., /dev/ttyUSB1)
python3 bridge.py

# Or specify a port explicitly
python3 bridge.py --port /dev/ttyUSB1 --baud 115200
```

### Without Hardware (Bridge Simulator)

```bash
python3 bridge.py --simulate cycle --debounce 3
```

Available `--simulate` modes: `dry`, `runoff`, `blockage`, `near_overflow`, `overflow`, `uncalibrated`, `cycle`.

## 2. Running the Flutter Dashboard

```bash
flutter pub get
flutter run -d chrome
```

You can also toggle **Demo** directly in the dashboard's top bar to test all states without running `bridge.py`.

## 3. Running Tests

### Python Bridge Unit Tests

```bash
python3 -m unittest discover -s tests -v
```

### Flutter Analysis & Widget Tests

```bash
flutter analyze
flutter test
```
