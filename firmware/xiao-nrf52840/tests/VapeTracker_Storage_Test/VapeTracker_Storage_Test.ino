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

// Append-only prototype. No erasing, no formatting, no automatic overwrite.
// Dedicated 16 KiB test area; separate from QSPI Test V2 at 0x1FF000.
// Use only on the unused prototype flash, not a mounted filesystem.
#include <stdio.h>

const uint32_t BASE = 0x1F0000;
const uint32_t BYTES = 4 * 4096;
const uint32_t MAGIC = 0x31545645;
const uint32_t COMMIT = 0xC0DECAFE;
enum { PERSONAL = 1, GUEST = 2, ACK_RECORD = 3 };

struct Record {
    uint32_t magic, id, kind, value, startMs, reserved, crc, commit;
};
static_assert(sizeof(Record) == 32, "Record must be 32 bytes");
const uint32_t SLOTS = BYTES / sizeof(Record);

uint32_t nextSlot, lastId, lastEvent, ackId, invalidSlots;
uint32_t personal, guest, personalMs, guestMs;
bool ready = false;
uint8_t accepted[SLOTS / 8] = {};

bool isAccepted(uint32_t i) { return accepted[i / 8] & (1U << (i % 8)); }

uint32_t crc32(const void *p, size_t n) {
    const uint8_t *b = (const uint8_t *)p;
    uint32_t crc = 0xFFFFFFFF;
    while (n--) {
        crc ^= *b++;
        for (int i = 0; i < 8; ++i)
            crc = (crc >> 1) ^ ((crc & 1) ? 0xEDB88320UL : 0);
    }
    return ~crc;
}

uint32_t address(uint32_t slot) { return BASE + slot * sizeof(Record); }

bool readRecord(uint32_t slot, Record &r) {
    return flash.readBuffer(address(slot), (uint8_t *)&r, sizeof(r)) == sizeof(r);
}

bool blank(const Record &r) {
    const uint8_t *p = (const uint8_t *)&r;
    for (size_t i = 0; i < sizeof(r); ++i)
        if (p[i] != 0xFF) return false;
    return true;
}

bool valid(const Record &r) {
    return r.magic == MAGIC && r.commit == COMMIT && r.id > 0 &&
           r.reserved == 0 &&
           (r.kind == PERSONAL || r.kind == GUEST || r.kind == ACK_RECORD) &&
           r.crc == crc32(&r, 24) &&
           (r.kind == ACK_RECORD || (r.value > 0 && r.value <= 60000));
}

// Rebuild totals and ACK only from committed, verified records.
bool scan() {
    nextSlot = lastId = lastEvent = ackId = invalidSlots = 0;
    personal = guest = personalMs = guestMs = 0;
    memset(accepted, 0, sizeof(accepted));
    for (uint32_t i = 0; i < SLOTS; ++i) {
        Record r;
        if (!readRecord(i, r)) return false;
        if (blank(r)) continue;
        nextSlot = i + 1;
        if (!valid(r) || r.id <= lastId ||
            (r.kind == ACK_RECORD &&
             (r.value <= ackId || r.value > lastEvent))) {
            ++invalidSlots;
            continue;
        }
        accepted[i / 8] |= (1U << (i % 8));
        lastId = r.id;
        if (r.kind == ACK_RECORD) { ackId = r.value; continue; }
        lastEvent = r.id;
        if (r.kind == PERSONAL) { ++personal; personalMs += r.value; }
        else { ++guest; guestMs += r.value; }
    }
    return true;
}

void stats() {
    Serial.print("Personal puffs: "); Serial.println(personal);
    Serial.print("Guest puffs: "); Serial.println(guest);
    Serial.print("Personal ms: "); Serial.println(personalMs);
    Serial.print("Guest ms: "); Serial.println(guestMs);
    Serial.print("Last event ID: "); Serial.println(lastEvent);
    Serial.print("Persistent ACK: "); Serial.println(ackId);
    Serial.print("Invalid/partial slots: "); Serial.println(invalidSlots);
    Serial.print("Free slots: "); Serial.println(SLOTS - nextSlot);
}

bool failStorage() {
    ready = false;
    Serial.println("ERROR: storage I/O; restart to rescan. Writes disabled.");
    return false;
}

// Program body first, then commit marker in a separate write.
bool append(uint32_t kind, uint32_t value, bool simulateTorn = false) {
    if (!ready) return false;
    if (nextSlot >= SLOTS) {
        Serial.println("FULL: no overwrite or erase");
        return false;
    }
    Record old;
    if (!readRecord(nextSlot, old) || !blank(old)) return failStorage();

    Record r = {MAGIC, lastId + 1, kind, value, millis(), 0, 0, 0xFFFFFFFF};
    r.crc = crc32(&r, 24);
    uint32_t addr = address(nextSlot);
    if (flash.writeBuffer(addr, (uint8_t *)&r, 28) != 28) return failStorage();
    Record check;
    if (!readRecord(nextSlot, check) ||
        memcmp(&r, &check, 28) != 0 || check.commit != 0xFFFFFFFF)
        return failStorage();

    if (simulateTorn) {
        // Deliberately leave commit marker erased. Never reuse this slot.
        if (!scan()) return failStorage();
        Serial.println("TORN: uncommitted body saved; excluded from totals");
        return true;
    }

    r.commit = COMMIT;
    if (flash.writeBuffer(addr + 28, (uint8_t *)&r.commit, 4) != 4 ||
        !readRecord(nextSlot, check) ||
        memcmp(&r, &check, sizeof(r)) != 0 || !valid(check))
        return failStorage();

    if (!scan()) return failStorage();
    Serial.print("SAVED record ID: "); Serial.println(r.id);
    return true;
}

void events(uint32_t after) {
    uint32_t count = 0, cursor = after;
    bool more = false;
    for (uint32_t i = 0; i < nextSlot; ++i) {
        Record r;
        if (!readRecord(i, r)) { failStorage(); return; }
        if (!isAccepted(i) || !valid(r) || r.kind == ACK_RECORD || r.id <= cursor ||
            r.id > lastEvent) continue;
        if (count == 5) { more = true; break; }
        Serial.print("ID: "); Serial.print(r.id);
        Serial.print(" | "); Serial.print(r.kind == PERSONAL ? "PERSONAL" : "GUEST");
        Serial.print(" | Duration ms: "); Serial.println(r.value);
        cursor = r.id;
        ++count;
    }
    Serial.print("next_after: "); Serial.println(cursor);
    Serial.print("has_more: "); Serial.println(more ? "true" : "false");
}

// Accept only an actual retained event ID as an ACK.
bool hasEvent(uint32_t id) {
    for (uint32_t i = 0; i < nextSlot; ++i) {
        Record r;
        if (!readRecord(i, r)) return failStorage();
        if (isAccepted(i) && valid(r) && r.kind != ACK_RECORD && r.id == id) return true;
    }
    return false;
}

void help() {
    Serial.println("ADD P 1500 | ADD G 2000 - simulated event in ms");
    Serial.println("STATS | EVENTS 0 | ACK 2 | TORN | HELP");
    Serial.println("EVENTS uses cursor, max 5; ACK never deletes.");
}

void command(char *line) {
    unsigned long n = 0;
    char user, extra;
    if (!strcmp(line, "HELP")) { help(); return; }
    if (!ready) { Serial.println("Storage not ready"); return; }
    if (!strcmp(line, "STATS")) { stats(); return; }
    if (!strcmp(line, "TORN")) { append(PERSONAL, 999, true); return; }
    if (sscanf(line, "ADD %c %lu %c", &user, &n, &extra) == 2 &&
        (user == 'P' || user == 'G') && n > 0 && n <= 60000) {
        append(user == 'P' ? PERSONAL : GUEST, (uint32_t)n);
        return;
    }
    if (sscanf(line, "EVENTS %lu %c", &n, &extra) == 1) {
        events((uint32_t)n); return;
    }
    if (sscanf(line, "ACK %lu %c", &n, &extra) == 1) {
        if (n == ackId) { Serial.println("ACK already saved"); return; }
        if (n < ackId || !hasEvent((uint32_t)n)) {
            Serial.println("ACK refused: invalid/backward cursor"); return;
        }
        if (append(ACK_RECORD, (uint32_t)n)) {
            Serial.print("Persistent ACK: "); Serial.println(ackId);
        }
        return;
    }
    Serial.println("Invalid command. HELP");
}

void setup() {
    Serial.begin(115200);
    while (!Serial) delay(10);
    Serial.println("VapeTracker Storage Test 0.1");
    if (!flash.begin(devices, 1) || flash.size() != 2097152UL) {
        Serial.println("ERROR: QSPI initialization/capacity");
        return;
    }
    // Reject arbitrary existing content outside our recognizable record format.
    // Test only on an unused partition; a torn first word can conservatively
    // cause a refusal, rather than overwriting unknown data.
    for (uint32_t i = 0; i < SLOTS; ++i) {
        Record r;
        if (!readRecord(i, r)) { failStorage(); return; }
        if (!blank(r) && r.magic != MAGIC) {
            Serial.println("ERROR: unknown content in test area; no writes");
            return;
        }
    }
    ready = scan();
    if (!ready) { failStorage(); return; }
    Serial.println("Storage recovered");
    stats();
    help();
}

void loop() {
    static char line[80];
    static size_t len = 0;
    static bool overflow = false;
    while (Serial.available()) {
        char c = Serial.read();
        if (c == '\r' || c == '\n') {
            if (overflow) Serial.println("Command too long");
            else if (len) { line[len] = '\0'; command(line); }
            len = 0;
            overflow = false;
        } else if (len < sizeof(line) - 1 && !overflow) {
            line[len++] = c;
        } else overflow = true;
    }
}
