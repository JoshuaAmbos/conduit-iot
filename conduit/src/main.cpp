#include <Arduino.h>

const int TRIG_PIN = 26;
const int ECHO_PIN = 25;
const int FLOW_PIN = 27;

// Sensor mounting height above basin floor (cm) - adjust if mounted higher
const float SENSOR_HEIGHT_CM          = 20.0f;
// Max water level (100% fill) regardless of HC-SR04 mounting height
const float MAX_WATER_LEVEL_CM        = 10.0f;

// State thresholds
const float BLOCKAGE_DEPTH_CM         = 4.0f;   // > 4.0 cm + low flow = BLOCKAGE WARNING
const float SURCHARGE_FILL_PCT        = 80.0f;  // >= 80% (8.0 cm) + low flow = CRITICAL: NEAR OVERFLOW
const float MIN_FLOW_LMIN             = 0.50f;  // Minimum flow indicating active drainage

// HC-SR04 valid sensing window (2 cm blind zone to 400 cm)
const float MIN_VALID_DIST_CM         = 2.0f;
const float MAX_VALID_DIST_CM         = 400.0f;

const float FLOW_CALIBRATION_FACTOR   = 7.5f;
const unsigned long PUBLISH_INTERVAL_MS = 1000;
const unsigned long ECHO_TIMEOUT_US   = 30000;  // 30 ms timeout for HC-SR04
const int BLOCKAGE_DEBOUNCE_SEC       = 3;

volatile unsigned long pulseCount     = 0;
unsigned long lastPublishMs           = 0;
int blockageSeconds                   = 0;

float lastValidDistanceCm             = SENSOR_HEIGHT_CM;

void IRAM_ATTR pulseCounter() {
  pulseCount++;
}

// Single raw ping for HC-SR04 (returns -1.0 on timeout)
float rawPingUnfilteredCm() {
  digitalWrite(TRIG_PIN, LOW);
  delayMicroseconds(2);
  digitalWrite(TRIG_PIN, HIGH);
  delayMicroseconds(10);
  digitalWrite(TRIG_PIN, LOW);

  unsigned long duration = pulseIn(ECHO_PIN, HIGH, ECHO_TIMEOUT_US);
  if (duration == 0) return -1.0f;
  return (duration * 0.0343f) / 2.0f;
}

// Takes 5 pings, discards blind-zone/glitches, and returns the median
float readFilteredDistanceCm() {
  float samples[5];
  int validCount = 0;

  for (int i = 0; i < 5; i++) {
    float d = rawPingUnfilteredCm();
    if (d >= MIN_VALID_DIST_CM && d <= MAX_VALID_DIST_CM) {
      samples[validCount++] = d;
    }
    if (i < 4) {
      delay(30);
    }
  }

  if (validCount == 0) {
    return lastValidDistanceCm;
  }

  for (int i = 0; i < validCount - 1; i++) {
    for (int j = i + 1; j < validCount; j++) {
      if (samples[j] < samples[i]) {
        float tmp = samples[i];
        samples[i] = samples[j];
        samples[j] = tmp;
      }
    }
  }

  lastValidDistanceCm = samples[validCount / 2];
  return lastValidDistanceCm;
}

void setup() {
  Serial.begin(115200);
  pinMode(TRIG_PIN, OUTPUT);
  pinMode(ECHO_PIN, INPUT);
  digitalWrite(TRIG_PIN, LOW);

  pinMode(FLOW_PIN, INPUT_PULLUP);
  attachInterrupt(digitalPinToInterrupt(FLOW_PIN), pulseCounter, RISING);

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

  // 2. Median-filtered HC-SR04 distance & depth calculation
  float filteredDistCm = readFilteredDistanceCm();
  float waterDepthCm = constrain(SENSOR_HEIGHT_CM - filteredDistCm, 0.0f, MAX_WATER_LEVEL_CM);
  float fillPercent = (waterDepthCm / MAX_WATER_LEVEL_CM) * 100.0f;

  // 3. Three-State Edge-Correlation Logic
  String status = "DRY / IDLE";

  if (waterDepthCm > BLOCKAGE_DEPTH_CM && flowRateLmin < MIN_FLOW_LMIN) {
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
  Serial.print("Dist: ");
  Serial.print(filteredDistCm, 1);
  Serial.print(" / ");
  Serial.print(SENSOR_HEIGHT_CM, 1);
  Serial.print(" cm | Depth: ");
  Serial.print(waterDepthCm, 1);
  Serial.print(" cm (");
  Serial.print(fillPercent, 0);
  Serial.print("%) | Flow: ");
  Serial.print(flowRateLmin, 2);
  Serial.print(" L/min (");
  Serial.print(pulses);
  Serial.print(" pulses) | Status: ");
  Serial.println(status);
}