// VapeTracker - QSPI persistence test (XIAO nRF52840, Seeed nRF52 non-mbed).
// No erase or format commands. Writes a 16-byte test signature only on W,
// and only if the entire last 4 KiB sector reads as erased (0xFF).
// Use on the prototype's unused QSPI, not on a mounted filesystem.
// This is a hardware test, not the production event storage implementation.
#include <Arduino.h>
#include <Adafruit_TinyUSB.h>
#include <Adafruit_SPIFlash.h>
#include <flash_devices.h>
#include <string.h>

// Pin mapping already validated by the QSPI diagnostic.
Adafruit_FlashTransport_QSPI transport(
    PIN_QSPI_SCK, PIN_QSPI_CS,
    PIN_QSPI_IO0, PIN_QSPI_IO1,
    PIN_QSPI_IO2, PIN_QSPI_IO3
);

// Explicit descriptor, compatible with the older Seeed nRF52 core.
// Values from Adafruit_SPIFlash flash_devices.h (P25Q16H).
static const SPIFlash_Device_t devices[] = {{
    .total_size = (1UL << 21),
    .start_up_time_us = 5000,
    .manufacturer_id = 0x85,
    .memory_type = 0x60,
    .capacity = 0x15,
    .max_clock_speed_mhz = 104,
    .quad_enable_bit_mask = 0x02,
    .has_sector_protection = false,
    .supports_fast_read = true,
    .supports_qspi = true,
    .supports_qspi_writes = true,
    .write_status_register_split = false,
    .single_status_byte = false,
    .is_fram = false
}};
Adafruit_SPIFlash flash(&transport);

const uint32_t EXPECTED_SIZE = 2UL * 1024UL * 1024UL;
const uint32_t SECTOR_SIZE = 4096;
const uint32_t TEST_ADDR = EXPECTED_SIZE - SECTOR_SIZE;
alignas(4) static const uint8_t signature[16] = {
    'V','A','P','E','Q','S','P','I','-','T','E','S','T','-','0','1'
};
// QSPI EasyDMA needs word-aligned RAM buffers.
alignas(4) static uint8_t buffer[256];
alignas(4) static uint8_t writeData[16];
bool ready = false;

void readTest() {
    memset(buffer, 0, sizeof(buffer));
    if (flash.readBuffer(TEST_ADDR, buffer, sizeof(signature)) != sizeof(signature)) {
        Serial.println("ERROR: QSPI read failed");
        return;
    }
    if (memcmp(buffer, signature, sizeof(signature)) == 0) {
        Serial.println("QSPI DATA: VT signature verified");
        Serial.println("PASS: stored test data matches");
        return;
    }
    bool erased = true;
    for (size_t i = 0; i < sizeof(signature); ++i) {
        if (buffer[i] != 0xFF) erased = false;
    }
    Serial.println(erased ? "QSPI DATA: empty" : "QSPI DATA: unknown content");
}

void writeTest() {
    // Refuse to modify any sector with existing data.
    for (uint32_t off = 0; off < SECTOR_SIZE; off += sizeof(buffer)) {
        memset(buffer, 0, sizeof(buffer));
        if (flash.readBuffer(TEST_ADDR + off, buffer, sizeof(buffer)) != sizeof(buffer)) {
            Serial.println("ERROR: QSPI read failed; no write");
            return;
        }
        for (size_t i = 0; i < sizeof(buffer); ++i) {
            if (buffer[i] != 0xFF) {
                Serial.println("WRITE REFUSED: sector is not empty");
                readTest();
                return;
            }
        }
    }

    memcpy(writeData, signature, sizeof(signature));
    if (flash.writeBuffer(TEST_ADDR, writeData, sizeof(writeData)) != sizeof(writeData)) {
        Serial.println("ERROR: QSPI write failed");
        return;
    }
    // Raw writeBuffer bypasses the filesystem block cache.
    delay(100);
    Serial.println("QSPI write sent; verifying...");
    readTest();
}

void setup() {
    Serial.begin(115200);
    while (!Serial) delay(10);

    Serial.println("VapeTracker QSPI Test V2");

#if defined(P25Q16H)
    Serial.println("Built-in P25Q16H macro: present");
#else
    Serial.println("Built-in P25Q16H macro: absent");
#endif
    ready = flash.begin(devices, 1);
    if (!ready) {
        Serial.println("ERROR: QSPI initialization failed");
        return;
    }

    Serial.print("JEDEC ID: 0x");
    Serial.println(flash.getJEDECID(), HEX);
    Serial.print("Capacity bytes: ");
    Serial.println(flash.size());
    if (flash.size() != EXPECTED_SIZE) {
        Serial.println("ERROR: unexpected capacity; test disabled");
        ready = false;
        return;
    }
    Serial.println("QSPI initialized");
    Serial.print("Test address: 0x");
    Serial.println(TEST_ADDR, HEX);
    Serial.println("W - Write once if last sector empty");
    Serial.println("R - Read and verify saved test");
    readTest();
}

void loop() {
    if (ready && Serial.available()) {
        char c = Serial.read();
        if (c == 'W' || c == 'w') writeTest();
        if (c == 'R' || c == 'r') readTest();
    }
    delay(10);
}
