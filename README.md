# Conduit

Real-time IoT urban drainage and catch basin monitoring system built with **ESP32** firmware, a **Python** serial-to-WebSocket/HTTP telemetry bridge, and a **Flutter** real-time dashboard.

## Project Structure

- **[`conduit/`](conduit/)** — PlatformIO ESP32 (`nodemcu-32s`, Arduino framework) firmware (`src/main.cpp`) that reads an HC-SR04 ultrasonic distance sensor and a pulse-based water flow sensor, computes median-filtered water depth and fill percentage, and evaluates edge-correlation blockage/surcharge states at 1 Hz over USB Serial (`115200` baud).
- **[`conduit_dashboard/`](conduit_dashboard/)** — Flutter Web/Desktop dashboard (`lib/`) and full telemetry bridge (`conduit_dashboard/bridge.py`) with:
  - Live WebSocket (`ws://0.0.0.0:8765`) and HTTP (`http://0.0.0.0:5000`) streaming, plus built-in simulation (`--simulate`).
  - Animated pipe/basin profile, `fl_chart` depth & flow trend charts, blockage incident log with CSV export, and calibration settings.
  - Python unit tests (`conduit_dashboard/tests/`) and Flutter widget tests (`conduit_dashboard/test/`).

## Getting Started

### 1. ESP32 Firmware (`conduit/`)

Built with [PlatformIO](https://platformio.org/) for `nodemcu-32s`:

```bash
cd conduit
pio run --target upload
pio device monitor -b 115200
```

Default pin configuration in `conduit/src/main.cpp`:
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
# Physical ESP32
python3 bridge.py --port-a /dev/ttyUSB0 --baud 115200

# Simulation mode (dry, runoff, blockage, cycle)
python3 bridge.py --simulate cycle --persistence 10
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

# Flutter widget tests
flutter test
```
