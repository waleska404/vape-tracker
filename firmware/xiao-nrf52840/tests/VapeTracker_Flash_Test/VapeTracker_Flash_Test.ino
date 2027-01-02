#include <Adafruit_TinyUSB.h>
#include <Adafruit_LittleFS.h>
#include <InternalFileSystem.h>

using namespace Adafruit_LittleFS_Namespace;

const char* FILE_PATH = "/vapetest.bin";

void setup() {
    Serial.begin(115200);

    while (!Serial) delay(10);

    InternalFS.begin();

    Serial.println("VapeTracker Flash Test");
    Serial.println("A - Add test event");
    Serial.println("R - Read saved events");

    readEvents();
}

void loop() {
    if (Serial.available()) {
        char command = Serial.read();

        if (command == 'A') {
            saveEvent();
        }

        if (command == 'R') {
            readEvents();
        }
    }

    delay(10);
}

void saveEvent() {
    File file(InternalFS);

    if (!file.open(FILE_PATH, FILE_O_WRITE)) {
        Serial.println("ERROR: Cannot open file");
        return;
    }

    file.seek(file.size());

    size_t written = file.write((uint8_t)1);

    file.close();

    if (written == 1) {
        Serial.println("Event saved");
        readEvents();
    } else {
        Serial.println("ERROR: Write failed");
    }
}

void readEvents() {
    File file(InternalFS);

    if (!file.open(FILE_PATH, FILE_O_READ)) {
        Serial.println("No saved events or read error");
        return;
    }

    Serial.print("Stored events: ");
    Serial.println(file.size());

    file.close();
}
