#include <Arduino.h>
#include <Adafruit_TinyUSB.h>
#include <Adafruit_SPIFlash.h>

// Explicit board pin definitions, not the USB or header pins.
Adafruit_FlashTransport_QSPI transport(
    PIN_QSPI_SCK, PIN_QSPI_CS,
    PIN_QSPI_IO0, PIN_QSPI_IO1,
    PIN_QSPI_IO2, PIN_QSPI_IO3
);

void readID() {
    uint8_t id[3] = {0, 0, 0};
    bool ok = transport.readCommand(0x9F, id, sizeof(id));

    Serial.print("Read command: ");
    Serial.println(ok ? "OK" : "FAILED");

    Serial.print("JEDEC ID: ");
    for (int i = 0; i < 3; i++) {
        if (id[i] < 16) Serial.print('0');
        Serial.print(id[i], HEX);
        if (i < 2) Serial.print(' ');
    }
    Serial.println();
}

void setup() {
    Serial.begin(115200);
    while (!Serial) delay(10);

    Serial.println("VapeTracker QSPI Diagnostic");
    Serial.println("Starting QSPI transport...");
    transport.begin();
    Serial.println("Transport initialized");

    Serial.println("Before wake:");
    readID();

    Serial.println("Wake flash (0xAB):");
    bool wake = transport.runCommand(0xAB);
    Serial.println(wake ? "OK" : "FAILED");
    delay(10);

    Serial.println("After wake:");
    readID();

    transport.end();
    Serial.println("Diagnostic complete");
}

void loop() {
    delay(100);
}
