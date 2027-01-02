// Functional reconstruction: button from D2 to GND, internal pull-up.
const int BUTTON_PIN = 2;
const unsigned long DEBOUNCE_MS = 50;
bool guest = false;
bool lastReading = HIGH;
bool stableState = HIGH;
unsigned long changedAt = 0;

void setup() {
    Serial.begin(9600);
    pinMode(BUTTON_PIN, INPUT_PULLUP);
    Serial.println("Mode: PERSONAL");
}
void loop() {
    bool reading = digitalRead(BUTTON_PIN);
    if (reading != lastReading) changedAt = millis();
    if (millis() - changedAt >= DEBOUNCE_MS && reading != stableState) {
        stableState = reading;
        if (stableState == LOW) {
            guest = !guest;
            Serial.println(guest ? "Mode: GUEST" : "Mode: PERSONAL");
        }
    }
    lastReading = reading;
}
