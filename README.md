# Conduit

Real-time IoT urban drainage and catch basin monitoring system built with **ESP32** firmware, a **Python** serial-to-WebSocket/HTTP telemetry bridge, and a **Flutter** real-time dashboard.

## Project Structure

- **[`conduit/`](conduit/)** — PlatformIO ESP32 (`nodemcu-32s`, Arduino framework) firmware (`src/main.cpp`) that auto-calibrates HC-SR04 mounting height on boot, applies 7-ping trimmed mean + EMA (`α=0.35`) + `±0.30 cm` deadband filtering, reads YF-S201 pulse flow (`7.5 Hz / L·min`), and streams `[RAW] ... || [CALC] ...` telemetry and 7-state blockage/overflow status at 1 Hz over USB Serial (`115200` baud).
- **[`conduit_dashboard/`](conduit_dashboard/)** — Flutter Web/Desktop dashboard (`lib/`) and telemetry bridge (`conduit_dashboard/bridge.py`) with:
  - Live WebSocket (`ws://0.0.0.0:8765`) and HTTP (`http://0.0.0.0:5000`) streaming, plus built-in simulation (`--simulate`).
  - Animated catch basin cross-section, `fl_chart` trend charts (Depth, Flow, and Stabilized AirGap vs. Raw US Ping), incident log with CSV export, and calibration drawer.
  - Python unit tests (`conduit_dashboard/tests/`) and Flutter widget tests (`conduit_dashboard/test/`).

## Getting Started

### 1. ESP32 Firmware (`conduit/`)

Built with [PlatformIO](https://platformio.org/) for `nodemcu-32s`:

```bash
cd conduit
pio run --target upload
pio device monitor -b 115200
```

Pin configuration in `conduit/src/main.cpp` (see `conduit/connections.md`):
- Ultrasonic Trigger: GPIO `26`
- Ultrasonic Echo: GPIO `25`
- Flow Sensor: GPIO `27`

### 2. Telemetry Bridge (`conduit_dashboard/`)

Install Python dependencies (only `pyserial` is needed for physical ESP32 hardware):

```bash
cd conduit_dashboard
pip install -r requirements.txt
```

Run with physical ESP32 hardware or in simulation mode:

```bash
# Physical ESP32 (auto-detects USB serial port, or pass --port /dev/ttyUSB1)
python3 bridge.py

# Simulation mode (dry, runoff, blockage, near_overflow, overflow, uncalibrated, cycle)
python3 bridge.py --simulate cycle --debounce 3
```

### 3. Flutter Dashboard (`conduit_dashboard/`)

```bash
cd conduit_dashboard
flutter pub get
flutter run -d chrome
```

## Running Tests

From `conduit_dashboard/`:

```bash
# Python bridge unit tests
python3 -m unittest discover -s tests -v

# Flutter static analysis and widget tests
flutter analyze
flutter test
```
