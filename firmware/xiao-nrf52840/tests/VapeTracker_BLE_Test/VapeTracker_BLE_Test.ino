#include <Adafruit_TinyUSB.h>
#include <bluefruit.h>

BLEUart bleuart;

String command = "";
unsigned long lastByteTime = 0;

void setup() {
    Serial.begin(115200);

    Bluefruit.begin();
    Bluefruit.setName("VapeTracker");
    Bluefruit.autoConnLed(true);

    Bluefruit.Periph.setConnectCallback(connectCallback);
    Bluefruit.Periph.setDisconnectCallback(disconnectCallback);

    bleuart.begin();

    Bluefruit.Advertising.addFlags(
        BLE_GAP_ADV_FLAGS_LE_ONLY_GENERAL_DISC_MODE
    );

    Bluefruit.Advertising.addTxPower();
    Bluefruit.Advertising.addService(bleuart);
    Bluefruit.ScanResponse.addName();

    Bluefruit.Advertising.restartOnDisconnect(true);
    Bluefruit.Advertising.setInterval(32, 244);
    Bluefruit.Advertising.start(0);

    Serial.println("VapeTracker BLE Test");
    Serial.println("Waiting for Bluetooth connection...");
}

void loop() {
    while (bleuart.available()) {
        char c = (char)bleuart.read();

        if (c == '\n' || c == '\r') {
            processCommand();
        } else {
            if (command.length() < 128) {
                command += c;
            }
            lastByteTime = millis();
        }
    }

    if (command.length() > 0 &&
        millis() - lastByteTime >= 200) {
        processCommand();
    }

    delay(5);
}

void processCommand() {
    command.trim();

    if (command.length() == 0) {
        return;
    }

    Serial.print("BLE received: ");
    Serial.println(command);

    if (command == "PING") {
        bleuart.println("PONG");
    } else if (command == "INFO") {
        bleuart.println("Device: VapeTracker");
        bleuart.println("Board: XIAO nRF52840");
        bleuart.println("Bluetooth: OK");
    } else {
        bleuart.println("Unknown command");
    }

    command = "";
}

void connectCallback(uint16_t connHandle) {
    Serial.println("Bluetooth connected");
}

void disconnectCallback(uint16_t connHandle, uint8_t reason) {
    command = "";
    Serial.println("Bluetooth disconnected");
}
