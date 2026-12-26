#include <Arduino.h>
#include <EEPROM.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

// Vape Tracker V0.8 - Arduino Mega 2560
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
const uint8_t KIND_TIME_SYNC = 4, KIND_TIMED_EVENT = 5;
uint32_t sessionGapMs = 300000UL;
const uint32_t DURATION_MASK = 0x003FFFFFUL;
const uint32_t MIN_EPOCH = 1577836800UL; // 2020-01-01 UTC
const uint32_t MAX_EPOCH = 4102444799UL; // 2099-12-31 UTC
bool clockSynced = false, eventHasTime = false;
uint32_t lastTick = 0;
uint64_t runningMs = 0, syncRunningMs = 0, syncEpochMs = 0;
uint64_t eventEpochMs = 0;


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
char commandBuffer[80];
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
           r.kind >= KIND_EVENT && r.kind <= KIND_TIMED_EVENT && r.guest <= 1 &&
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
        Serial.println(F("Saved V0.6/V0.7/V0.8 statistics loaded"));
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

// All records keep the V0.6 size and layout. Timed event records
// encode Unix seconds in eventStartMs and millisecond fraction in the
// upper 10 bits of eventDurationMs. Lower 22 bits store duration.
// TIME_SYNC records map boot-relative milliseconds to Unix seconds.
struct EventView {
    uint32_t id, boot, uptime, duration;
    uint64_t epochMs;
    uint8_t quality; // 0 unknown, 1 recorded, 2 reconstructed
    bool guest, hasUptime;
};

struct SessionState {
    bool havePrevious;
    EventView previous;
    uint32_t session;
};

void decodeEvent(const StorageRecord &r, EventView &e);
void printUnixMs(uint64_t ms);
void processSession(SessionState &state, const EventView &e, bool &hasGap, uint64_t &gap);
void printDate(uint32_t day);
void printHistory(bool csv);
void printDaily();

void updateClock() {
    uint32_t now = millis();
    runningMs += (uint32_t)(now - lastTick);
    lastTick = now;
}

uint64_t currentEpochMs() {
    return syncEpochMs + runningMs - syncRunningMs;
}

bool parseEpoch(const char *text, uint32_t &value) {
    value = 0;
    uint8_t n = 0;
    while (*text) {
        if (*text < '0' || *text > '9' || n >= 10) return false;
        uint8_t digit = *text++ - '0';
        if (value > (UINT32_MAX - digit) / 10UL) return false;
        value = value * 10UL + digit;
        n++;
    }
    return n == 10 && value >= MIN_EPOCH && value <= MAX_EPOCH;
}

uint8_t setClock(uint32_t epoch) {
    if (active) return 1;
    updateClock();
    uint32_t anchorUptime = lastTick;
    uint64_t anchorRunning = runningMs;
    if (!appendRecord(KIND_TIME_SYNC, anchorUptime, epoch, false)) return 2;
    syncRunningMs = anchorRunning;
    syncEpochMs = (uint64_t)epoch * 1000ULL;
    clockSynced = true;
    return 0;
}
void syncClock(uint32_t epoch) {
    uint8_t result=setClock(epoch);
    if(result==1)Serial.println(F("Wait until event finishes"));
    else if(result==2)Serial.println(F("ERROR: Time sync not saved"));
    else{
        Serial.print(F("Clock synchronized (UTC Unix): "));
        Serial.println(epoch);
    }
}

void printUnixMs(uint64_t ms) {
    Serial.print((uint32_t)(ms / 1000ULL));
    Serial.print('.');
    uint16_t fraction = ms % 1000ULL;
    if (fraction < 100) Serial.print('0');
    if (fraction < 10) Serial.print('0');
    Serial.print(fraction);
}

void printClock() {
    updateClock();
    if (!clockSynced) Serial.println(F("Clock unsynchronized; send SYNC <Unix seconds>"));
    else {
        Serial.print(F("UTC Unix: "));
        printUnixMs(currentEpochMs());
        Serial.println(F(""));
    }
}

bool isEvent(uint8_t kind) {
    return kind == KIND_EVENT || kind == KIND_TIMED_EVENT;
}

void decodeEvent(const StorageRecord &r, EventView &e) {
    e = {};
    e.id = r.sequence;
    e.boot = r.bootId;
    e.guest = r.guest != 0;
    if (r.kind == KIND_TIMED_EVENT) {
        e.epochMs = (uint64_t)r.eventStartMs * 1000ULL + (r.eventDurationMs >> 22);
        e.duration = r.eventDurationMs & DURATION_MASK;
        e.quality = 1;
    } else {
        e.uptime = r.eventStartMs;
        e.hasUptime = true;
        e.duration = r.eventDurationMs;
    }

    // Only use the first later sync from the same boot for unknown time.
    // For timed events, the preceding anchor optionally restores uptime.
    // Scan oldest to newest, including anchors before a logical RESET.
    int count = slotCount();
    StorageRecord anchor = {};
    bool found = false;
    for (int offset = 1; offset <= count; offset++) {
        StorageRecord a;
        readRecord((currentSlot + offset) % count, a);
        if (!validV6(a) || a.kind != KIND_TIME_SYNC || a.bootId != r.bootId) continue;
        if (r.kind == KIND_EVENT) {
            if (newer(a.sequence, r.sequence)) { anchor = a; found = true; break; }
        } else if (newer(r.sequence, a.sequence)) {
            anchor = a; found = true;
        }
    }
    if (!found) return;
    uint64_t anchorEpoch = (uint64_t)anchor.eventDurationMs * 1000ULL;
    if (r.kind == KIND_EVENT) {
        uint32_t before = anchor.eventStartMs - e.uptime;
        // Ambiguous wrap/very long gap: remain unknown rather than invent time.
        if (before <= 0x7FFFFFFFUL && anchorEpoch >= before) {
            e.epochMs = anchorEpoch - before;
            e.quality = 2;
        }
    } else if (e.epochMs >= anchorEpoch && e.epochMs - anchorEpoch <= UINT32_MAX) {
        e.uptime = anchor.eventStartMs + (uint32_t)(e.epochMs - anchorEpoch);
        e.hasUptime = true;
    }
}

void processSession(SessionState &state, const EventView &e, bool &hasGap, uint64_t &gap) {
    hasGap = false;
    gap = 0;
    if (state.havePrevious && state.previous.boot == e.boot) {
        const EventView &prev = state.previous;
        if (e.hasUptime && prev.hasUptime) {
            uint32_t elapsed = e.uptime - (prev.uptime + prev.duration);
            if (elapsed <= 0x7FFFFFFFUL) { gap = elapsed; hasGap = true; }
        } else if (e.quality && prev.quality && e.epochMs >= prev.epochMs + prev.duration) {
            gap = e.epochMs - prev.epochMs - prev.duration;
            hasGap = true;
        }
    }
    if (!state.havePrevious || !hasGap || gap >= sessionGapMs ||
        state.previous.guest != e.guest) {
        state.session = e.id;
    }
    state.previous = e;
    state.havePrevious = true;
}

void printQuality(uint8_t quality) {
    if (quality == 1) Serial.print(F("SYNCED"));
    else if (quality == 2) Serial.print(F("BACKFILLED"));
    else Serial.print(F("UNKNOWN"));
}

void printHistory(bool csv) {
    if (active) {
        Serial.println(F("Wait until event finishes"));
        return;
    }
    if (csv) {
        Serial.println(F("id,boot_id,start_ms,unix_utc,duration_ms,user,time_quality,session_id,gap_ms"));
    } else {
        Serial.println(F("--- HISTORY (oldest first) ---"));
    }
    int events = 0;
    SessionState session = {};
    if (currentSlot >= 0) {
        int count = slotCount();
        int from = historyStartOffset();
        for (int offset = from; offset <= count; offset++) {
            StorageRecord r;
            readRecord((currentSlot + offset) % count, r);
            if (!validV6(r) || !isEvent(r.kind)) continue;
            EventView e;
            decodeEvent(r, e);
            bool hasGap;
            uint64_t gap;
            processSession(session, e, hasGap, gap);
            events++;
            if (csv) {
                Serial.print(e.id); Serial.print(',');
                Serial.print(e.boot); Serial.print(',');
                if (e.hasUptime) Serial.print(e.uptime);
                Serial.print(',');
                if (e.quality) printUnixMs(e.epochMs);
                Serial.print(',');
                Serial.print(e.duration); Serial.print(',');
                Serial.print(e.guest ? F("GUEST") : F("PERSONAL"));
                Serial.print(','); printQuality(e.quality);
                Serial.print(','); Serial.print(session.session);
                Serial.print(',');
                if (hasGap && gap <= UINT32_MAX) Serial.print((uint32_t)gap);
                Serial.println(F(""));
            } else {
                Serial.print(F("ID: ")); Serial.print(e.id);
                Serial.print(F(" | Boot: ")); Serial.print(e.boot);
                Serial.print(F(" | Unix UTC: "));
                if (e.quality) printUnixMs(e.epochMs);
                else Serial.print(F("UNKNOWN"));
                Serial.print(F(" | ")); printQuality(e.quality);
                Serial.print(F(" | Duration: ")); Serial.print(e.duration);
                Serial.print(F(" ms | ")); Serial.print(e.guest ? F("GUEST") : F("PERSONAL"));
                Serial.print(F(" | Session: ")); Serial.print(session.session);
                Serial.print(F(" | Gap ms: "));
                if (hasGap && gap <= UINT32_MAX) Serial.println((uint32_t)gap);
                else Serial.println(F("N/A"));
            }
        }
    }
    if (!csv) {
        Serial.print(F("Events retained: ")); Serial.println(events);
        Serial.println(F("--- END HISTORY ---"));
    }
}

bool isLeap(uint16_t year) {
    return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
}

void printDate(uint32_t day) {
    uint16_t year = 1970;
    while (day >= (isLeap(year) ? 366UL : 365UL)) {
        day -= isLeap(year) ? 366UL : 365UL;
        year++;
    }
    const uint8_t lengths[] = {31,28,31,30,31,30,31,31,30,31,30,31};
    uint8_t month = 0;
    while (month < 11) {
        uint8_t length = lengths[month] + (month == 1 && isLeap(year));
        if (day < length) break;
        day -= length; month++;
    }
    Serial.print(year); Serial.print('-');
    if (month + 1 < 10) Serial.print('0');
    Serial.print(month + 1); Serial.print('-');
    if (day + 1 < 10) Serial.print('0');
    Serial.print(day + 1);
}

struct DayStats {
    uint32_t day, personalMs, guestMs;
    uint16_t personal, guest;
};

void printDaily() {
    if (active) { Serial.println(F("Wait until event finishes")); return; }
    // Maximum retained slots on the Mega; ~1.6 KB RAM, only during this command.
    DayStats days[99] = {};
    uint8_t used = 0;
    uint16_t unknown = 0;
    if (currentSlot >= 0) {
        int count = slotCount();
        for (int i = historyStartOffset(); i <= count; i++) {
            StorageRecord r;
            readRecord((currentSlot+i)%count,r);
            if (!validV6(r) || !isEvent(r.kind)) continue;
            EventView e;
            decodeEvent(r,e);
            if (!e.quality) { unknown++; continue; }
            uint32_t day = e.epochMs / 86400000ULL;
            uint8_t j = 0;
            while (j < used && days[j].day != day) j++;
            if (j == used) {
                if (used >= 99) continue;
                days[used++].day = day;
            }
            if (e.guest) { days[j].guest++; days[j].guestMs += e.duration; }
            else { days[j].personal++; days[j].personalMs += e.duration; }
        }
    }
    // Sort UTC days, even after clock correction.
    for (uint8_t i=0; i<used; i++) {
        for (uint8_t j=i+1; j<used; j++) {
            if (days[j].day < days[i].day) {
                DayStats d=days[i]; days[i]=days[j]; days[j]=d;
            }
        }
    }
    Serial.println(F("date_utc,personal_puffs,guest_puffs,personal_ms,guest_ms"));
    for (uint8_t i=0;i<used;i++) {
        printDate(days[i].day); Serial.print(',');
        Serial.print(days[i].personal); Serial.print(',');
        Serial.print(days[i].guest); Serial.print(',');
        Serial.print(days[i].personalMs); Serial.print(',');
        Serial.println(days[i].guestMs);
    }
    Serial.print(F("Unknown time events: ")); Serial.println(unknown);
    Serial.println(F("Daily totals cover retained history only; dates are UTC."));
}

// Configuration in the unused EEPROM tail: two CRC-protected 15-byte slots.
struct __attribute__((packed)) ConfigRecord {
    uint32_t magic, sequence, gapMs;
    uint16_t checksum;
    uint8_t valid;
};
static_assert(sizeof(ConfigRecord)==15,"Config layout");
const uint32_t CONFIG_MAGIC=0x56544338UL;
int configSlot=-1;
uint32_t configSequence=0;
uint32_t acknowledgedCursor=0;
const uint8_t API_MAX_PAGE=5;
bool validConfig(const ConfigRecord &r);
bool validConfig(const ConfigRecord &r) {
    return r.magic==CONFIG_MAGIC && r.valid==VALID_RECORD &&
           r.gapMs>=30000UL && r.gapMs<=3600000UL &&
           r.checksum==crc16((const uint8_t*)&r,offsetof(ConfigRecord,checksum));
}
int configBase(){return slotCount()*sizeof(StorageRecord);}
void loadConfig(){
    configSlot=-1;configSequence=0;sessionGapMs=300000UL;
    if(EEPROM.length()-configBase()<30)return;
    for(int i=0;i<2;i++){
        ConfigRecord r;EEPROM.get(configBase()+i*sizeof(r),r);
        if(validConfig(r)&&(configSlot<0||newer(r.sequence,configSequence))){
            configSlot=i;configSequence=r.sequence;sessionGapMs=r.gapMs;
        }
    }
}
bool saveConfig(uint32_t gap){
    if(gap<30000UL||gap>3600000UL||EEPROM.length()-configBase()<30||
       (legacySlot>=0&&currentSlot<0))return false;
    if(gap==sessionGapMs)return true;
    int slot=(configSlot+1)%2, address=configBase()+slot*sizeof(ConfigRecord);
    ConfigRecord r={};
    r.magic=CONFIG_MAGIC;r.sequence=configSequence+1;r.gapMs=gap;
    r.checksum=crc16((const uint8_t*)&r,offsetof(ConfigRecord,checksum));
    EEPROM.update(address+offsetof(ConfigRecord,valid),0);
    for(size_t i=0;i<offsetof(ConfigRecord,valid);i++)EEPROM.update(address+i,((const uint8_t*)&r)[i]);
    EEPROM.update(address+offsetof(ConfigRecord,valid),VALID_RECORD);
    ConfigRecord verify;EEPROM.get(address,verify);
    if(!validConfig(verify)||verify.sequence!=r.sequence)return false;
    configSlot=slot;configSequence=r.sequence;sessionGapMs=gap;
    return true;
}
void apiError(const __FlashStringHelper *code){
    Serial.print(F("{\"type\":\"error\",\"code\":\""));Serial.print(code);Serial.println(F("\"}"));
}
void jsonBool(bool v){Serial.print(v?F("true"):F("false"));}
void jsonId(uint32_t id){if(id)Serial.print(id);else Serial.print(F("null"));}
bool parseToken(const char *&p,uint32_t &v){
    while(*p==' ')p++;
    if(*p<'0'||*p>'9')return false;
    v=0;
    do{
        uint8_t n=*p++-'0';
        if(v>(UINT32_MAX-n)/10UL)return false;
        v=v*10UL+n;
    }while(*p>='0'&&*p<='9');
    return *p==' '||*p==0;
}
bool atEnd(const char *p){while(*p==' ')p++;return *p==0;}
struct HistoryBounds{uint32_t oldest,newest,resetId;uint16_t count;};
void getBounds(HistoryBounds &b);
void getBounds(HistoryBounds &b){
    b={};
    if(currentSlot<0)return;
    int count=slotCount();
    for(int i=1;i<=count;i++){
        StorageRecord r;readRecord((currentSlot+i)%count,r);
        if(!validV6(r))continue;
        if(r.kind==KIND_RESET){b.oldest=b.newest=0;b.count=0;b.resetId=r.sequence;}
        else if(isEvent(r.kind)){if(!b.count)b.oldest=r.sequence;b.newest=r.sequence;b.count++;}
    }
}
void apiInfo(){
    HistoryBounds b;getBounds(b);
    Serial.print(F("{\"type\":\"info\",\"protocol\":1,\"firmware\":\"0.8\",\"device_id\":null,\"board\":\"ARDUINO_MEGA_2560\",\"boot_id\":"));Serial.print(bootId);
    Serial.print(F(",\"clock_synced\":"));jsonBool(clockSynced);
    Serial.print(F(",\"record_slots\":"));Serial.print(slotCount());
    Serial.print(F(",\"events_retained\":"));Serial.print(b.count);
    Serial.print(F(",\"oldest_id\":"));jsonId(b.oldest);
    Serial.print(F(",\"newest_id\":"));jsonId(b.newest);
    Serial.print(F(",\"reset_id\":"));jsonId(b.resetId);
    Serial.print(F(",\"last_record_id\":"));Serial.print(currentSequence);
    Serial.print(F(",\"max_page\":"));Serial.print(API_MAX_PAGE);Serial.println(F("}"));
}
void apiStats(){
    Serial.print(F("{\"type\":\"stats\",\"personal_puffs\":"));Serial.print(personalPuffs);
    Serial.print(F(",\"guest_puffs\":"));Serial.print(guestPuffs);
    Serial.print(F(",\"personal_duration_ms\":"));Serial.print(personalDuration);
    Serial.print(F(",\"guest_duration_ms\":"));Serial.print(guestDuration);
    Serial.print(F(",\"guest_mode\":"));jsonBool(guestMode);Serial.println(F("}"));
}
void apiConfig(){
    Serial.print(F("{\"type\":\"config\",\"session_gap_ms\":"));Serial.print(sessionGapMs);
    Serial.println(F(",\"min_session_gap_ms\":30000,\"max_session_gap_ms\":3600000}"));
}
void apiClock(){
    updateClock();
    Serial.print(F("{\"type\":\"clock\",\"synced\":"));jsonBool(clockSynced);
    Serial.print(F(",\"unix_utc\":"));if(clockSynced)printUnixMs(currentEpochMs());else Serial.print(F("null"));
    Serial.println(F("}"));
}
void apiEventRow(const EventView &e);
void apiEventRow(const EventView &e){
    Serial.print(F("{\"type\":\"event\",\"id\":"));Serial.print(e.id);
    Serial.print(F(",\"boot_id\":"));Serial.print(e.boot);
    Serial.print(F(",\"start_ms\":"));if(e.hasUptime)Serial.print(e.uptime);else Serial.print(F("null"));
    Serial.print(F(",\"unix_utc\":"));if(e.quality)printUnixMs(e.epochMs);else Serial.print(F("null"));
    Serial.print(F(",\"time_quality\":\""));printQuality(e.quality);
    Serial.print(F("\",\"duration_ms\":"));Serial.print(e.duration);
    Serial.print(F(",\"user\":\""));Serial.print(e.guest?F("GUEST"):F("PERSONAL"));Serial.println(F("\"}"));
}
void apiEvents(uint32_t after,uint8_t limit){
    if(after>currentSequence){apiError(F("CURSOR_AHEAD"));return;}
    HistoryBounds b;getBounds(b);
    uint8_t returned=0;uint32_t next=after;bool more=false;
    if(currentSlot>=0){
        int count=slotCount();
        for(int i=historyStartOffset();i<=count;i++){
            StorageRecord r;readRecord((currentSlot+i)%count,r);
            if(!validV6(r)||!isEvent(r.kind)||r.sequence<=after)continue;
            if(returned>=limit){more=true;break;}
            EventView e;decodeEvent(r,e);apiEventRow(e);returned++;next=r.sequence;
        }
    }
    Serial.print(F("{\"type\":\"events_end\",\"returned\":"));Serial.print(returned);
    Serial.print(F(",\"next_after\":"));Serial.print(next);
    Serial.print(F(",\"has_more\":"));jsonBool(more);
    Serial.print(F(",\"oldest_id\":"));jsonId(b.oldest);
    Serial.print(F(",\"newest_id\":"));jsonId(b.newest);
    Serial.print(F(",\"reset_id\":"));jsonId(b.resetId);
    Serial.print(F(",\"cursor_before_retained\":"));jsonBool(after>0&&b.count>0&&after<b.oldest);
    Serial.println(F("}"));
}
void executeApi(const char *command){
    if(active){apiError(F("BUSY"));return;}
    if(!strcmp(command,"INFO"))apiInfo();
    else if(!strcmp(command,"STATS"))apiStats();
    else if(!strcmp(command,"CLOCK"))apiClock();
    else if(!strcmp(command,"CONFIG"))apiConfig();
    else if(!strncmp(command,"EVENTS ",7)){
        const char *p=command+7;uint32_t after,limit;
        if(!parseToken(p,after)||!parseToken(p,limit)||!atEnd(p)||limit<1||limit>API_MAX_PAGE){apiError(F("INVALID_ARGUMENT"));return;}
        apiEvents(after,(uint8_t)limit);
    }else if(!strncmp(command,"ACK ",4)){
        const char *p=command+4;uint32_t cursor;
        if(!parseToken(p,cursor)||!atEnd(p)||cursor>currentSequence){apiError(F("INVALID_CURSOR"));return;}
        // Receipt only: the client persists the cursor; never delete records.
        if(cursor>acknowledgedCursor)acknowledgedCursor=cursor;
        Serial.print(F("{\"type\":\"ack\",\"received_after\":"));Serial.print(cursor);
        Serial.print(F(",\"acknowledged_after\":"));Serial.print(acknowledgedCursor);
        Serial.println(F(",\"persistent\":false}"));
    }else if(!strncmp(command,"SYNC ",5)){
        uint32_t epoch;
        if(!parseEpoch(command+5,epoch)){apiError(F("INVALID_EPOCH"));return;}
        if(setClock(epoch)!=0){apiError(F("STORAGE_ERROR"));return;}
        Serial.print(F("{\"type\":\"sync\",\"ok\":true,\"unix_utc\":"));Serial.print(epoch);
        Serial.println(F(",\"refresh_history\":true}"));
    }else if(!strncmp(command,"SET SESSION_GAP_MS ",19)){
        const char *p=command+19;uint32_t gap;
        if(!parseToken(p,gap)||!atEnd(p)||gap<30000UL||gap>3600000UL){apiError(F("INVALID_ARGUMENT"));return;}
        if(!saveConfig(gap)){apiError(F("STORAGE_ERROR"));return;}
        apiConfig();
    }else apiError(F("UNKNOWN_COMMAND"));
}

void executeCommand(const char *command) {
    if (strncmp(command, "API ", 4) == 0) executeApi(command+4);
    else if (strcmp(command, "STATS") == 0) printTotals();
    else if (strcmp(command, "HISTORY") == 0) printHistory(false);
    else if (strcmp(command, "EXPORT") == 0) printHistory(true);
    else if (strcmp(command, "CLOCK") == 0) printClock();
    else if (strcmp(command, "DAILY") == 0) printDaily();
    else if (strncmp(command, "SYNC ", 5) == 0) {
        uint32_t epoch;
        if (parseEpoch(command+5,epoch)) syncClock(epoch);
        else Serial.println(F("Invalid Unix seconds (2020-2099)"));
    }
    else if (strcmp(command, "RESET") == 0) Serial.println(F("Type RESET YES to confirm"));
    else if (strcmp(command, "RESET YES") == 0) {
        if (active) Serial.println(F("Wait until event finishes"));
        else resetStats();
    } else if (strcmp(command, "HELP") == 0) {
        Serial.println(F("STATS - Show totals"));
        Serial.println(F("HISTORY - Show retained events"));
        Serial.println(F("EXPORT - Export retained events as CSV"));
        Serial.println(F("SYNC <Unix seconds> - Set UTC clock"));
        Serial.println(F("CLOCK - Show current clock"));
        Serial.println(F("DAILY - UTC daily totals from retained history"));
        Serial.println(F("RESET - Reset instructions"));
        Serial.println(F("RESET YES - Reset totals and visible history"));
        Serial.println(F("HELP - Show commands"));
        Serial.println(F("API INFO | STATS | CLOCK | CONFIG"));
        Serial.println(F("API EVENTS <after_id> <limit 1-5>"));
        Serial.println(F("API ACK <after_id>"));
        Serial.println(F("API SYNC <Unix seconds>"));
        Serial.println(F("API SET SESSION_GAP_MS <30000-3600000>"));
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
        updateClock();
        eventHasTime = clockSynced;
        if (eventHasTime) eventEpochMs = currentEpochMs();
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
        bool saved;
        if (eventHasTime && duration <= DURATION_MASK &&
            eventEpochMs / 1000ULL <= UINT32_MAX) {
            uint32_t seconds = eventEpochMs / 1000ULL;
            uint32_t fraction = eventEpochMs % 1000ULL;
            saved = appendRecord(KIND_TIMED_EVENT, seconds,
                                 ((uint32_t)duration) | (fraction << 22), eventGuestMode);
        } else {
            saved = appendRecord(KIND_EVENT, startTime, duration, eventGuestMode);
        }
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

    lastTick = millis();
    Serial.println(F("Vape Tracker V0.8"));
    Serial.println(F("Mode: PERSONAL"));
    loadStorage();
    loadConfig();
    Serial.print(F("Boot ID: ")); Serial.println(bootId);
    Serial.print(F("EEPROM record slots: ")); Serial.println(slotCount());
    printTotals();
    Serial.println(F("Clock unsynchronized; send SYNC <Unix seconds>"));
    Serial.println(F("Type HELP for commands"));
}

void loop() {
    updateClock();
    handleButton();
    handleSensor();
    updateStatusLED();
    handleSerial();
}
