# Conduit — Real-Time Urban Drainage Surcharge & Segmented Blockage Alert System

Dual-node ESP32 telemetry bridge (`bridge.py`) and Flutter real-time dashboard (`lib/`) for monitoring upstream (**Node A**) and downstream (**Node B**) drainage depth, flow rate, hydraulic differential ($\Delta h = h_A - h_B$), blockage persistence, and 90% critical surcharge conditions.

## Architecture

- **`bridge.py`**: Dual-port USB Serial reader (`115200 baud`, newline-delimited JSON every `1000 ms`) + hydraulic correlation engine + WebSocket (`ws://0.0.0.0:8765`) & HTTP (`http://0.0.0.0:5000`) server.
- **`lib/`**: Flutter Web/Desktop dashboard with:
  - Live WebSocket streaming (with automatic HTTP polling fallback).
  - Built-in **Demo / Simulation Mode** with presets for *Dry / Idle*, *Active Runoff*, and *Segment A -> B Blockage*.
  - Animated **Segment A -> B** pipe profile diagram.
  - Synchronized `fl_chart` trend charts (Water Depth $h_A, h_B$ vs. Flow Rate $Q_A, Q_B$).
  - Timestamped **Blockage Alert Incident Log** with one-click **Export CSV**.
  - **Calibration Settings** drawer for `MOUNT_HEIGHT_A_CM`, `MOUNT_HEIGHT_B_CM`, `PIPE_CAPACITY_DEPTH_CM`, `DELTA_H_THRESHOLD_CM`, `MIN_FLOW_THRESHOLD_LMIN`, and `10s Demo` / `180s Standard` persistence timer.

## 1. Running the Serial & WebSocket Bridge

Install `pyserial` (only required when reading physical ESP32 boards):

```bash
pip install -r requirements.txt
```

### With Physical ESP32 Nodes (Node A & Node B)

```bash
python3 bridge.py --port-a /dev/ttyUSB0 --port-b /dev/ttyUSB1 --baud 115200
```

For live defense testing with a 10-second blockage persistence timer:

```bash
python3 bridge.py --port-a /dev/ttyUSB0 --port-b /dev/ttyUSB1 --persistence 10
```

### Without Hardware (Bridge Simulator)

```bash
python3 bridge.py --simulate cycle --persistence 10
```

Available `--simulate` modes: `dry`, `runoff`, `blockage`, `cycle`.

## 2. Running the Flutter Dashboard

```bash
flutter pub get
flutter run -d chrome
```

You can also toggle **Demo Mode** directly in the dashboard's top bar to test *Dry / Idle*, *Active Runoff*, and *Segment A -> B Blockage* without running `bridge.py`.

## 3. Running Tests

### Python Bridge Unit Tests

```bash
python3 -m unittest discover -s tests -v
```

### Flutter Widget Tests

```bash
flutter test
```
