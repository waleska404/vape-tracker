// Pins
const int SENSOR_PIN = A0;
const int BUTTON_PIN = 2;

const int RED_PIN = 9;
const int GREEN_PIN = 10;
const int BLUE_PIN = 11;

// Provisional thresholds
const int START_THRESHOLD = 150;
const int END_THRESHOLD = 100;
const int AMBIENT_THRESHOLD = 550;

// Timings
const unsigned long DEBOUNCE_MS = 50;
const unsigned long CONFIRMATION_MS = 1000;
const unsigned long GUEST_INTERVAL_MS = 10000;
const unsigned long GUEST_FLASH_MS = 100;

// States
bool guestMode = false;
bool eventGuestMode = false;
bool active = false;
bool armed = false;
bool confirmationActive = false;
bool guestFlashActive = false;

// Button
bool lastReading = HIGH;
bool buttonState = HIGH;
unsigned long lastDebounceTime = 0;

// Timers
unsigned long startTime = 0;
unsigned long modeChangeTime = 0;
unsigned long lastGuestFlash = 0;

// Statistics
unsigned long personalPuffs = 0;
unsigned long guestPuffs = 0;
unsigned long personalDuration = 0;
unsigned long guestDuration = 0;


void setup() {
    Serial.begin(9600);

    pinMode(BUTTON_PIN, INPUT_PULLUP);

    pinMode(RED_PIN, OUTPUT);
    pinMode(GREEN_PIN, OUTPUT);
    pinMode(BLUE_PIN, OUTPUT);

    setColor(0, 0, 0);

    Serial.println("Vape Tracker V0.4");
    Serial.println("Mode: PERSONAL");
}


void loop() {
    handleButton();
    handleSensor();
    updateStatusLED();
}


// BUTTON

void handleButton() {
    bool reading = digitalRead(BUTTON_PIN);

    if (reading != lastReading) {
        lastDebounceTime = millis();
    }

    if (millis() - lastDebounceTime >= DEBOUNCE_MS) {
        if (reading != buttonState) {
            buttonState = reading;

            if (buttonState == LOW) {
                guestMode = !guestMode;

                modeChangeTime = millis();
                lastGuestFlash = millis();
                confirmationActive = true;
                guestFlashActive = false;

                Serial.print("Mode: ");
                Serial.println(
                    guestMode ? "GUEST" : "PERSONAL"
                );
            }
        }
    }

    lastReading = reading;
}


// OPTICAL SENSOR

void handleSensor() {
    int light = analogRead(SENSOR_PIN);

    if (light >= AMBIENT_THRESHOLD) {
        if (active) {
            Serial.println("Event discarded");
        }

        active = false;
        armed = false;
        return;
    }

    if (light <= END_THRESHOLD && !active) {
        armed = true;
    }

    if (armed && !active && light >= START_THRESHOLD) {
        active = true;
        startTime = millis();
        eventGuestMode = guestMode;

        Serial.println("Puff started");
    }

    if (active && light <= END_THRESHOLD) {
        active = false;

        unsigned long duration = millis() - startTime;

        if (eventGuestMode) {
            guestPuffs++;
            guestDuration += duration;
        } else {
            personalPuffs++;
            personalDuration += duration;
        }

        printStats(duration);
    }
}


// RGB LED

void setColor(int red, int green, int blue) {
    analogWrite(RED_PIN, red);
    analogWrite(GREEN_PIN, green);
    analogWrite(BLUE_PIN, blue);
}

void updateStatusLED() {
    unsigned long now = millis();

    // Mode change confirmation
    if (confirmationActive) {
        if (now - modeChangeTime < CONFIRMATION_MS) {
            if (guestMode) {
                setColor(100, 0, 150);
            } else {
                setColor(0, 120, 0);
            }

            return;
        }

        confirmationActive = false;
    }

    // Personal mode: LED off
    if (!guestMode) {
        setColor(0, 0, 0);
        return;
    }

    // Guest mode: periodic flash
    if (now - lastGuestFlash >= GUEST_INTERVAL_MS) {
        lastGuestFlash = now;
        guestFlashActive = true;
    }

    if (guestFlashActive) {
        if (now - lastGuestFlash < GUEST_FLASH_MS) {
            setColor(100, 0, 150);
            return;
        }

        guestFlashActive = false;
    }

    setColor(0, 0, 0);
}


// STATISTICS

void printStats(unsigned long duration) {
    Serial.println("----------------");

    Serial.print("User: ");
    Serial.println(
        eventGuestMode ? "GUEST" : "PERSONAL"
    );

    Serial.print("Duration: ");
    Serial.print(duration);
    Serial.println(" ms");

    Serial.print("Personal puffs: ");
    Serial.println(personalPuffs);

    Serial.print("Guest puffs: ");
    Serial.println(guestPuffs);

    Serial.print("Personal duration: ");
    Serial.println(personalDuration);

    Serial.print("Guest duration: ");
    Serial.println(guestDuration);

    Serial.println("----------------");
}
