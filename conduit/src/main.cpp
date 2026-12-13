#include <Arduino.h>

const int TRIG_PIN = 26;
const int ECHO_PIN = 25;
const int FLOW_PIN = 27;

// Max water level (100% fill); anything > 10.0 cm is OVERFLOW
const float MAX_WATER_LEVEL_CM        = 10.0f;

// State thresholds
const float BLOCKAGE_DEPTH_CM         = 4.0f;   // > 4.0 cm + low flow = BLOCKAGE WARNING
const float SURCHARGE_FILL_PCT        = 80.0f;  // >= 80% (8.0 cm) + low flow = CRITICAL: NEAR OVERFLOW
const float MIN_FLOW_LMIN             = 0.50f;  // Minimum flow indicating active drainage

// HC-SR04 valid sensing window (2 cm blind zone to 400 cm)
const float MIN_VALID_DIST_CM         = 2.0f;
const float MAX_VALID_DIST_CM         = 400.0f;

// Anti-jitter & acoustic settling parameters
const int   NUM_SAMPLES               = 7;      // 7 pings per cycle for trimmed mean
const unsigned long SAMPLE_INTERVAL_MS = 50;    // 50 ms pause lets container echoes die out
const float EMA_ALPHA                 = 0.35f;  // Smoothing factor (0.0 - 1.0; lower = smoother)
const float JITTER_DEADBAND_CM        = 0.30f;  // Ignore stationary noise smaller than ±0.30 cm

const float FLOW_CALIBRATION_FACTOR   = 7.5f;
const unsigned long PUBLISH_INTERVAL_MS = 1000;
const unsigned long ECHO_TIMEOUT_US   = 30000;
const int BLOCKAGE_DEBOUNCE_SEC       = 3;

volatile unsigned long pulseCount     = 0;
unsigned long lastPublishMs           = 0;
int blockageSeconds                   = 0;

bool isCalibrated                     = false;
float calibratedMountHeightCm         = 20.0f;
float smoothedDistanceCm              = 20.0f;
unsigned long lastRawEchoUs           = 0;

void IRAM_ATTR pulseCounter() {
  pulseCount = pulseCount + 1;
}

// Single raw ping for HC-SR04 (stores raw echo µs and returns -1.0 on timeout)
float rawPingUnfilteredCm() {
  digitalWrite(TRIG_PIN, LOW);
  delayMicroseconds(2);
  digitalWrite(TRIG_PIN, HIGH);
  delayMicroseconds(10);
  digitalWrite(TRIG_PIN, LOW);

  unsigned long duration = pulseIn(ECHO_PIN, HIGH, ECHO_TIMEOUT_US);
  lastRawEchoUs = duration;
  if (duration == 0) return -1.0f;
  return (duration * 0.0343f) / 2.0f;
}

// Takes 7 pings, discards outliers, averages middle 3, and applies EMA + deadband
float readStabilizedDistanceCm() {
  float samples[NUM_SAMPLES];
  int validCount = 0;

  for (int i = 0; i < NUM_SAMPLES; i++) {
    float d = rawPingUnfilteredCm();
    if (d >= MIN_VALID_DIST_CM && d <= MAX_VALID_DIST_CM) {
      samples[validCount++] = d;
    }
    if (i < NUM_SAMPLES - 1) {
      delay(SAMPLE_INTERVAL_MS);
    }
  }

  if (validCount < 3) {
    return smoothedDistanceCm;
  }

  // Sort valid samples ascending
  for (int i = 0; i < validCount - 1; i++) {
    for (int j = i + 1; j < validCount; j++) {
      if (samples[j] < samples[i]) {
        float tmp = samples[i];
        samples[i] = samples[j];
        samples[j] = tmp;
      }
    }
  }

  // Trimmed mean: average the middle samples (strips high/low edge reflections)
  float cycleDistCm;
  if (validCount >= 5) {
    int mid = validCount / 2;
    cycleDistCm = (samples[mid - 1] + samples[mid] + samples[mid + 1]) / 3.0f;
  } else {
    cycleDistCm = samples[validCount / 2];
  }

  // Exponential Moving Average (EMA)
  float nextSmoothed = (EMA_ALPHA * cycleDistCm) + ((1.0f - EMA_ALPHA) * smoothedDistanceCm);

  // Deadband: hold steady if change is within stationary sensor noise (±0.30 cm)
  if (fabs(nextSmoothed - smoothedDistanceCm) >= JITTER_DEADBAND_CM) {
    smoothedDistanceCm = nextSmoothed;
  }

  return smoothedDistanceCm;
}

// Auto-calibrates sensor mounting height on boot (keep basin empty during boot)
void calibrateMountedHeight() {
  Serial.println("\n--- Calibrating HC-SR04 mounting height (keep basin empty) ---");
  float readings[25];
  int count = 0;

  const float minRequiredMountCm = MIN_VALID_DIST_CM + MAX_WATER_LEVEL_CM;

  for (int attempt = 0; attempt < 40 && count < 25; attempt++) {
    float d = rawPingUnfilteredCm();
    if (d >= minRequiredMountCm && d <= MAX_VALID_DIST_CM) {
      readings[count++] = d;
    }
    delay(SAMPLE_INTERVAL_MS);
  }

  if (count >= 10) {
    for (int i = 0; i < count - 1; i++) {
      for (int j = i + 1; j < count; j++) {
        if (readings[j] < readings[i]) {
          float tmp = readings[i];
          readings[i] = readings[j];
          readings[j] = tmp;
        }
      }
    }
    calibratedMountHeightCm = readings[count / 2];
    smoothedDistanceCm = calibratedMountHeightCm;
    isCalibrated = true;

    Serial.print("SUCCESS! Calibrated Mount Height: ");
    Serial.print(calibratedMountHeightCm, 1);
    Serial.print(" cm (10.0 cm overflow triggers when air gap < ");
    Serial.print(calibratedMountHeightCm - MAX_WATER_LEVEL_CM, 1);
    Serial.println(" cm)");
  } else {
    isCalibrated = false;
    Serial.println("ERROR: Calibration failed! Mount HC-SR04 >= 12.0 cm above empty floor and press RST.");
  }
}

void setup() {
  Serial.begin(115200);
  pinMode(TRIG_PIN, OUTPUT);
  pinMode(ECHO_PIN, INPUT);
  digitalWrite(TRIG_PIN, LOW);

  pinMode(FLOW_PIN, INPUT_PULLUP);
  attachInterrupt(digitalPinToInterrupt(FLOW_PIN), pulseCounter, RISING);

  delay(500);
  calibrateMountedHeight();
  lastPublishMs = millis();
}

void loop() {
  unsigned long now = millis();
  unsigned long elapsedMs = now - lastPublishMs;
  if (elapsedMs < PUBLISH_INTERVAL_MS) {
    return;
  }

  noInterrupts();
  unsigned long pulses = pulseCount;
  pulseCount = 0;
  interrupts();
  lastPublishMs = now;

  // 1. Flow metrics
  float frequencyHz = (pulses * 1000.0f) / (float)elapsedMs;
  float flowRateLmin = frequencyHz / FLOW_CALIBRATION_FACTOR;

  // 2. Raw unfiltered ping vs. stabilized distance & calibrated depth
  float rawPingCm = rawPingUnfilteredCm();
  unsigned long rawEchoUs = lastRawEchoUs;
  delay(SAMPLE_INTERVAL_MS);

  float filteredDistCm = readStabilizedDistanceCm();
  float rawWaterDepthCm = max(0.0f, calibratedMountHeightCm - filteredDistCm);

  // Zero-floor deadband: snap tiny <= 0.3 cm empty-basin drift cleanly to 0.0 cm
  if (rawWaterDepthCm <= JITTER_DEADBAND_CM) {
    rawWaterDepthCm = 0.0f;
  }

  float waterDepthCm = constrain(rawWaterDepthCm, 0.0f, MAX_WATER_LEVEL_CM);
  float fillPercent = (waterDepthCm / MAX_WATER_LEVEL_CM) * 100.0f;

  // 3. State Logic with > 10.0 cm Overflow Detection
  String status = "DRY / IDLE";

  if (!isCalibrated) {
    status = "UNCALIBRATED (PRESS RST)";
  } else if (rawWaterDepthCm > MAX_WATER_LEVEL_CM) {
    blockageSeconds = BLOCKAGE_DEBOUNCE_SEC;
    status = "CRITICAL: OVERFLOW (> 10 CM)";
  } else if (waterDepthCm > BLOCKAGE_DEPTH_CM && flowRateLmin < MIN_FLOW_LMIN) {
    blockageSeconds++;
    if (blockageSeconds >= BLOCKAGE_DEBOUNCE_SEC) {
      status = (fillPercent >= SURCHARGE_FILL_PCT)
                 ? "CRITICAL: NEAR OVERFLOW"
                 : "BLOCKAGE WARNING";
    } else {
      status = "CHECKING SURCHARGE";
    }
  } else if (flowRateLmin >= MIN_FLOW_LMIN) {
    blockageSeconds = 0;
    status = "ACTIVE RUNOFF";
  } else {
    blockageSeconds = 0;
    status = "DRY / IDLE";
  }

  // Serial output
  Serial.print("[RAW] US: ");
  if (rawPingCm < 0.0f) {
    Serial.print("TIMEOUT (0 us)");
  } else {
    Serial.print(rawPingCm, 1);
    Serial.print(" cm (");
    Serial.print(rawEchoUs);
    Serial.print(" us)");
  }
  Serial.print(" | Flow: ");
  Serial.print(pulses);
  Serial.print(" pulses (");
  Serial.print(frequencyHz, 1);
  Serial.print(" Hz)  ||  [CALC] AirGap: ");
  Serial.print(filteredDistCm, 1);
  Serial.print(" / ");
  Serial.print(calibratedMountHeightCm, 1);
  Serial.print(" cm | Depth: ");
  Serial.print(rawWaterDepthCm, 1);
  Serial.print(" / ");
  Serial.print(MAX_WATER_LEVEL_CM, 0);
  Serial.print(" cm (");
  Serial.print(fillPercent, 0);
  Serial.print("%) | Flow: ");
  Serial.print(flowRateLmin, 2);
  Serial.print(" L/min | Status: ");
  Serial.println(status);
}