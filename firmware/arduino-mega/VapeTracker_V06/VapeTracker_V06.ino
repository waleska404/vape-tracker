#include <Arduino.h>
#include <EEPROM.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

// Vape Tracker V0.6 - Arduino Mega 2560
// Same pins, thresholds and behavior as V0.4/V0.5.
const int SENSOR_PIN = A0, BUTTON_PIN = 2;
const int RED_PIN = 9, GREEN_PIN = 10, BLUE_PIN = 11;
const int START_THRESHOLD = 150, END_THRESHOLD = 100;
const int AMBIENT_THRESHOLD = 550;
const unsigned long DEBOUNCE_MS = 50, CONFIRMATION_MS = 1000;
const unsigned long GUEST_INTERVAL_MS = 10000, GUEST_FLASH_MS = 100;

bool guestMode = false, eventGuestMode = false, active = false;
bool armed = false, confirmationActive = false, guestFlashActive = false;
bool lastReading = HIGH, buttonState = HIGH;
unsigned long lastDebounceTime = 0, startTime = 0;
unsigned long modeChangeTime = 0, lastGuestFlash = 0;

uint32_t personalPuffs = 0, guestPuffs = 0;
uint32_t personalDuration = 0, guestDuration = 0;

const uint32_t MAGIC_V5 = 0x56545035UL;
const uint32_t MAGIC_V6 = 0x56545036UL;
const uint8_t VALID_RECORD = 0xA5;
const uint8_t KIND_EVENT = 1, KIND_RESET = 2, KIND_MIGRATION = 3;

struct __attribute__((packed)) V5Record {
    uint32_t magic, sequence;
    uint32_t personalPuffs, guestPuffs;
    uint32_t personalDuration, guestDuration;
    uint16_t checksum;
    uint8_t valid;
};

struct __attribute__((packed)) StorageRecord {
    uint32_t magic, sequence, bootId;
    uint32_t personalPuffs, guestPuffs;
    uint32_t personalDuration, guestDuration;
    uint32_t eventStartMs, eventDurationMs;
    uint8_t kind, guest;
    uint16_t checksum;
    uint8_t valid;
};

static_assert(sizeof(V5Record) == 27, "Unexpected V0.5 record size");
static_assert(sizeof(StorageRecord) == 41, "Unexpected V0.6 record size");

int currentSlot = -1, legacySlot = -1;
uint32_t currentSequence = 0, bootId = 1;
char commandBuffer[24];
uint8_t commandLength = 0;
bool commandOverflow = false;

// Explicit prototypes for custom types (Arduino sketch preprocessing).
bool validV5(const V5Record &r);
bool validV6(const StorageRecord &r);
void readRecord(int slot, StorageRecord &r);
void restoreTotals(const StorageRecord &r);
bool appendRecord(uint8_t kind, uint32_t started, uint32_t duration, bool guest);

uint16_t crc16(const uint8_t *data, size_t length) {
    uint16_t crc = 0xFFFF;
    for (size_t i = 0; i < length; i++) {
        crc ^= (uint16_t)data[i] << 8;
        for (uint8_t bit = 0; bit < 8; bit++) {
            if (crc & 0x8000) crc = (crc << 1) ^ 0x1021;
            else crc <<= 1;
        }
    }
    return crc;
}

bool validV5(const V5Record &r) {
    return r.magic == MAGIC_V5 && r.valid == VALID_RECORD &&
           r.checksum == crc16((const uint8_t *)&r, offsetof(V5Record, checksum));
}

bool validV6(const StorageRecord &r) {
    return r.magic == MAGIC_V6 && r.valid == VALID_RECORD &&
           r.kind >= KIND_EVENT && r.kind <= KIND_MIGRATION && r.guest <= 1 &&
           r.checksum == crc16((const uint8_t *)&r, offsetof(StorageRecord, checksum));
}

bool newer(uint32_t a, uint32_t b) {
    return (int32_t)(a - b) > 0;
}

int slotCount() {
    return EEPROM.length() / sizeof(StorageRecord);
}

void readRecord(int slot, StorageRecord &r) {
    EEPROM.get(slot * sizeof(StorageRecord), r);
}

void restoreTotals(const StorageRecord &r) {
    personalPuffs = r.personalPuffs;
    guestPuffs = r.guestPuffs;
    personalDuration = r.personalDuration;
    guestDuration = r.guestDuration;
}

// One atomic record contains both the event and the new totals.
// The valid marker is written last. Previous records remain available.
bool appendRecord(uint8_t kind, uint32_t started, uint32_t duration, bool guest) {
    int count = slotCount();
    if (count < 2) return false;
    int nextSlot = (currentSlot + 1) % count;

    // First V0.6 save must not overwrite the newest V0.5 backup.
    if (currentSlot < 0 && legacySlot >= 0) {
        int oldStart = legacySlot * sizeof(V5Record);
        int oldEnd = oldStart + sizeof(V5Record);
        for (int i = 0; i < count; i++) {
            int begin = nextSlot * sizeof(StorageRecord);
            int end = begin + sizeof(StorageRecord);
            if (end <= oldStart || begin >= oldEnd) break;
            nextSlot = (nextSlot + 1) % count;
        }
    }

    int address = nextSlot * sizeof(StorageRecord);
    StorageRecord r = {};
    r.magic = MAGIC_V6;
    r.sequence = currentSequence + 1;
    r.bootId = bootId;
    r.personalPuffs = personalPuffs;
    r.guestPuffs = guestPuffs;
    r.personalDuration = personalDuration;
    r.guestDuration = guestDuration;
    r.eventStartMs = started;
    r.eventDurationMs = duration;
    r.kind = kind;
    r.guest = guest ? 1 : 0;
    r.checksum = crc16((const uint8_t *)&r, offsetof(StorageRecord, checksum));

    EEPROM.update(address + offsetof(StorageRecord, valid), 0);
    const uint8_t *data = (const uint8_t *)&r;
    for (size_t i = 0; i < offsetof(StorageRecord, valid); i++) {
        EEPROM.update(address + i, data[i]);
    }
    EEPROM.update(address + offsetof(StorageRecord, valid), VALID_RECORD);

    StorageRecord check;
    readRecord(nextSlot, check);
    if (!validV6(check) || check.sequence != r.sequence) return false;

    currentSlot = nextSlot;
    currentSequence = r.sequence;
    legacySlot = -1;
    return true;
}

void loadStorage() {
    StorageRecord latest = {};
    for (int i = 0; i < slotCount(); i++) {
        StorageRecord r;
        readRecord(i, r);
        if (validV6(r) && (currentSlot < 0 || newer(r.sequence, latest.sequence))) {
            latest = r;
            currentSlot = i;
        }
    }
    if (currentSlot >= 0) {
        restoreTotals(latest);
        currentSequence = latest.sequence;
        // A boot containing no saved events does not consume an ID.
        bootId = latest.bootId + 1;
        Serial.println(F("Saved V0.6 statistics loaded"));
        return;
    }

    V5Record previous = {};
    int oldSlots = EEPROM.length() / sizeof(V5Record);
    for (int i = 0; i < oldSlots; i++) {
        V5Record r;
        EEPROM.get(i * sizeof(V5Record), r);
        if (validV5(r) && (legacySlot < 0 || newer(r.sequence, previous.sequence))) {
            previous = r;
            legacySlot = i;
        }
    }
    if (legacySlot >= 0) {
        personalPuffs = previous.personalPuffs;
        guestPuffs = previous.guestPuffs;
        personalDuration = previous.personalDuration;
        guestDuration = previous.guestDuration;
        if (appendRecord(KIND_MIGRATION, 0, 0, false))
            Serial.println(F("V0.5 statistics migrated; history starts now"));
        else
            Serial.println(F("ERROR: Migration save failed; V0.5 backup retained"));
    } else {
        Serial.println(F("No saved statistics found"));
    }
}

void printTotals() {
    Serial.println(F("----------------"));
    Serial.print(F("Personal puffs: ")); Serial.println(personalPuffs);
    Serial.print(F("Guest puffs: ")); Serial.println(guestPuffs);
    Serial.print(F("Personal duration: ")); Serial.println(personalDuration);
    Serial.print(F("Guest duration: ")); Serial.println(guestDuration);
    Serial.print(F("Total puffs: ")); Serial.println(personalPuffs + guestPuffs);
    Serial.print(F("Total duration: ")); Serial.print(personalDuration + guestDuration);
    Serial.println(F(" ms"));
    Serial.println(F("----------------"));
}

void printStats(unsigned long duration) {
    Serial.println(F("----------------"));
    Serial.print(F("User: "));
    Serial.println(eventGuestMode ? F("GUEST") : F("PERSONAL"));
    Serial.print(F("Duration: ")); Serial.print(duration); Serial.println(F(" ms"));
    printTotals();
}

void resetStats() {
    uint32_t p = personalPuffs, g = guestPuffs;
    uint32_t pd = personalDuration, gd = guestDuration;
    personalPuffs = guestPuffs = personalDuration = guestDuration = 0;
    if (appendRecord(KIND_RESET, 0, 0, false)) {
        Serial.println(F("Statistics and visible history reset"));
    } else {
        personalPuffs = p; guestPuffs = g;
        personalDuration = pd; guestDuration = gd;
        Serial.println(F("ERROR: Reset failed"));
    }
    printTotals();
}

// Return the number of records after the latest reset in the physical ring.
// Walk oldest-to-newest. Invalid records and old V0.5 bytes are ignored.
int historyStartOffset() {
    int count = slotCount(), start = 1;
    for (int offset = 1; offset <= count; offset++) {
        StorageRecord r;
        readRecord((currentSlot + offset) % count, r);
        if (validV6(r) && r.kind == KIND_RESET) start = offset + 1;
    }
    return start;
}

void printHistory(bool csv) {
    if (active) {
        Serial.println(F("Wait until event finishes"));
        return;
    }
    if (csv) {
        Serial.println(F("id,boot_id,start_ms,duration_ms,user"));
    } else {
        Serial.println(F("--- HISTORY (oldest first) ---"));
    }
    int events = 0;
    if (currentSlot >= 0) {
        int count = slotCount();
        int from = historyStartOffset();
        for (int offset = from; offset <= count; offset++) {
            StorageRecord r;
            readRecord((currentSlot + offset) % count, r);
            if (!validV6(r) || r.kind != KIND_EVENT) continue;
            events++;
            if (csv) {
                Serial.print(r.sequence); Serial.print(',');
                Serial.print(r.bootId); Serial.print(',');
                Serial.print(r.eventStartMs); Serial.print(',');
                Serial.print(r.eventDurationMs); Serial.print(',');
                Serial.println(r.guest ? F("GUEST") : F("PERSONAL"));
            } else {
                Serial.print(F("ID: ")); Serial.print(r.sequence);
                Serial.print(F(" | Boot: ")); Serial.print(r.bootId);
                Serial.print(F(" | Start: ")); Serial.print(r.eventStartMs);
                Serial.print(F(" ms | Duration: ")); Serial.print(r.eventDurationMs);
                Serial.print(F(" ms | "));
                Serial.println(r.guest ? F("GUEST") : F("PERSONAL"));
            }
        }
    }
    if (!csv) {
        Serial.print(F("Events retained: ")); Serial.println(events);
        Serial.println(F("--- END HISTORY ---"));
    }
}

void executeCommand(const char *command) {
    if (strcmp(command, "STATS") == 0) printTotals();
    else if (strcmp(command, "HISTORY") == 0) printHistory(false);
    else if (strcmp(command, "EXPORT") == 0) printHistory(true);
    else if (strcmp(command, "RESET") == 0) Serial.println(F("Type RESET YES to confirm"));
    else if (strcmp(command, "RESET YES") == 0) {
        if (active) Serial.println(F("Wait until event finishes"));
        else resetStats();
    } else if (strcmp(command, "HELP") == 0) {
        Serial.println(F("STATS - Show totals"));
        Serial.println(F("HISTORY - Show retained events"));
        Serial.println(F("EXPORT - Export retained events as CSV"));
        Serial.println(F("RESET - Reset instructions"));
        Serial.println(F("RESET YES - Reset totals and visible history"));
        Serial.println(F("HELP - Show commands"));
    } else Serial.println(F("Unknown command. Type HELP"));
}

void handleSerial() {
    while (Serial.available() > 0) {
        char c = Serial.read();
        if (c == '\n' || c == '\r') {
            if (commandOverflow) Serial.println(F("Command too long"));
            else if (commandLength > 0) {
                commandBuffer[commandLength] = '\0';
                executeCommand(commandBuffer);
            }
            commandLength = 0;
            commandOverflow = false;
        } else if (!commandOverflow) {
            if (commandLength < sizeof(commandBuffer) - 1)
                commandBuffer[commandLength++] = c;
            else commandOverflow = true;
        }
    }
}

// BUTTON: no functional changes.
void handleButton() {
    bool reading = digitalRead(BUTTON_PIN);
    if (reading != lastReading) lastDebounceTime = millis();
    if (millis() - lastDebounceTime >= DEBOUNCE_MS) {
        if (reading != buttonState) {
            buttonState = reading;
            if (buttonState == LOW) {
                guestMode = !guestMode;
                modeChangeTime = millis();
                lastGuestFlash = millis();
                confirmationActive = true;
                guestFlashActive = false;
                Serial.print(F("Mode: "));
                Serial.println(guestMode ? F("GUEST") : F("PERSONAL"));
            }
        }
    }
    lastReading = reading;
}

// SENSOR: same thresholds and states. Only the storage changes.
void handleSensor() {
    int light = analogRead(SENSOR_PIN);
    if (light >= AMBIENT_THRESHOLD) {
        if (active) Serial.println(F("Event discarded"));
        active = false;
        armed = false;
        return;
    }
    if (light <= END_THRESHOLD && !active) armed = true;
    if (armed && !active && light >= START_THRESHOLD) {
        active = true;
        startTime = millis();
        eventGuestMode = guestMode;
        Serial.println(F("Puff started"));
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
        bool saved = appendRecord(KIND_EVENT, startTime, duration, eventGuestMode);
        printStats(duration);
        if (saved) {
            Serial.print(F("Event saved. ID: "));
            Serial.println(currentSequence);
        } else {
            Serial.println(F("ERROR: Event not saved; totals retained in RAM"));
        }
    }
}

// RGB LED: no functional changes.
void setColor(int red, int green, int blue) {
    analogWrite(RED_PIN, red);
    analogWrite(GREEN_PIN, green);
    analogWrite(BLUE_PIN, blue);
}

void updateStatusLED() {
    unsigned long now = millis();
    if (confirmationActive) {
        if (now - modeChangeTime < CONFIRMATION_MS) {
            if (guestMode) setColor(100, 0, 150);
            else setColor(0, 120, 0);
            return;
        }
        confirmationActive = false;
    }
    if (!guestMode) {
        setColor(0, 0, 0);
        return;
    }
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

void setup() {
    Serial.begin(9600);
    pinMode(BUTTON_PIN, INPUT_PULLUP);
    pinMode(RED_PIN, OUTPUT);
    pinMode(GREEN_PIN, OUTPUT);
    pinMode(BLUE_PIN, OUTPUT);
    setColor(0, 0, 0);

    Serial.println(F("Vape Tracker V0.6"));
    Serial.println(F("Mode: PERSONAL"));
    loadStorage();
    Serial.print(F("Boot ID: ")); Serial.println(bootId);
    Serial.print(F("EEPROM record slots: ")); Serial.println(slotCount());
    printTotals();
    Serial.println(F("Type HELP for commands"));
}

void loop() {
    handleButton();
    handleSensor();
    updateStatusLED();
    handleSerial();
}
