// Functional reconstruction with the provisional V0.4 thresholds.
// Not a literal copy of the first detector.
const int SENSOR_PIN = A0;
const int START_THRESHOLD = 150;
const int END_THRESHOLD = 100;
const int AMBIENT_THRESHOLD = 550;
bool active = false;
bool armed = false;
unsigned long startTime = 0;
unsigned long totalPuffs = 0;

void setup() {
    Serial.begin(9600);
}
void loop() {
    int light = analogRead(SENSOR_PIN);
    if (light >= AMBIENT_THRESHOLD) {
        if (active) Serial.println("Event discarded");
        active = false;
        armed = false;
        return;
    }
    if (!active && light <= END_THRESHOLD) armed = true;
    if (armed && !active && light >= START_THRESHOLD) {
        active = true;
        startTime = millis();
        Serial.println("Puff started");
    }
    if (active && light <= END_THRESHOLD) {
        active = false;
        unsigned long duration = millis() - startTime;
        totalPuffs++;
        Serial.print("Duration: ");
        Serial.print(duration);
        Serial.println(" ms");
        Serial.print("Total puffs: ");
        Serial.println(totalPuffs);
        Serial.println("----------------");
    }
}
