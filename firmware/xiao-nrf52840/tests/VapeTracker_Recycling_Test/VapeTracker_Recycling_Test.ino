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

#include <stdio.h>
#include <stddef.h>

// Accelerated test, NOT production. Dedicated region 0x1E0000..0x1E4FFF.
// The previous storage test and QSPI signature are left untouched.
// Only recognized, ACKed data sectors or superseded ACK sectors are erased.
const uint32_t BASE = 0x1E0000, SECTOR = 4096;
const int DATA_N = 3, ACK_N = 2, EVENT_N = 3, ACK_SLOTS = 2;
const uint32_t HM = 0x32544856, EM = 0x32545645, AM = 0x324B4341;
const uint32_t COMMIT = 0xC0DECAFE;
enum { PERSONAL = 1, GUEST = 2 };

struct Totals {
    uint32_t last, personal, guest, personalMs, guestMs;
};
struct Header {
    uint32_t magic, generation;
    Totals before;
    uint32_t reserved[7], crc, commit;
};
struct Item {
    uint32_t magic, id, kind, value, startMs, reserved, crc, commit;
};
static_assert(sizeof(Header) == 64 && sizeof(Item) == 32, "layout");
struct DataState {
    Header h;
    uint32_t last;
    int used, partial;
    bool exists;
};
struct AckState {
    uint32_t maxAck;
    int used;
};
DataState data[DATA_N];
AckState journal[ACK_N];
Totals total;
uint32_t ackId;
int active, ackActive;
bool ready = false;

uint32_t addr(int i) { return BASE + i * SECTOR; }
uint32_t eventAddr(int i, int j) { return addr(i) + sizeof(Header) + j * sizeof(Item); }
uint32_t ackAddr(int i, int j) { return addr(DATA_N + i) + j * sizeof(Item); }

uint32_t crc32(const void *p, size_t n) {
    const uint8_t *b = (const uint8_t *)p;
    uint32_t crc = 0xFFFFFFFFUL;
    while (n--) {
        crc ^= *b++;
        for (int i = 0; i < 8; ++i)
            crc = (crc >> 1) ^ ((crc & 1) ? 0xEDB88320UL : 0);
    }
    return ~crc;
}

bool fail(const char *msg) {
    ready = false;
    Serial.print("ERROR: "); Serial.println(msg);
    Serial.println("Writes disabled; no automatic recovery erase.");
    return false;
}
bool blank(const void *p, size_t n) {
    const uint8_t *b = (const uint8_t *)p;
    while (n--) if (*b++ != 0xFF) return false;
    return true;
}
template<class T> bool readAt(uint32_t a, T &v) {
    return flash.readBuffer(a, (uint8_t *)&v, sizeof(v)) == sizeof(v);
}
bool emptyRange(uint32_t a, uint32_t bytes) {
    alignas(4) uint8_t buf[128];
    while (bytes) {
        uint32_t n = bytes > sizeof(buf) ? sizeof(buf) : bytes;
        if (flash.readBuffer(a, buf, n) != n || !blank(buf, n)) return false;
        a += n; bytes -= n;
    }
    return true;
}
// Write body then commit last word; verify both stages, only on erased slots.
template<class T> bool program(uint32_t a, T &v) {
    T r;
    if (!readAt(a,r) || !blank(&r,sizeof(r))) return fail("slot not erased");
    v.commit = 0xFFFFFFFF;
    v.crc = crc32(&v, sizeof(v) - 8);
    if (flash.writeBuffer(a,(uint8_t *)&v,sizeof(v)-4) != sizeof(v)-4 ||
        !readAt(a,r) || memcmp(&v,&r,sizeof(v)) != 0)
        return fail("body write");
    v.commit = COMMIT;
    if (flash.writeBuffer(a+sizeof(v)-4,(uint8_t *)&v.commit,4) != 4 ||
        !readAt(a,r) || memcmp(&v,&r,sizeof(v)) != 0)
        return fail("commit write");
    return true;
}
template<class T> bool valid(const T &r) {
    return r.commit == COMMIT && r.crc == crc32(&r,sizeof(r)-8);
}
bool addTotals(Totals &t, const Item &r) {
    if (t.last == UINT32_MAX || r.id != t.last + 1 ||
        (r.kind != PERSONAL && r.kind != GUEST) ||
        r.value == 0 || r.value > 60000) return false;
    uint32_t &count = r.kind == PERSONAL ? t.personal : t.guest;
    uint32_t &ms = r.kind == PERSONAL ? t.personalMs : t.guestMs;
    if (count == UINT32_MAX || UINT32_MAX - ms < r.value) return false;
    ++count; ms += r.value; t.last = r.id;
    return true;
}
bool itemValid(const Item &r) {
    return r.magic == EM && valid(r) && r.reserved == 0 &&
           (r.kind == PERSONAL || r.kind == GUEST) &&
           r.value > 0 && r.value <= 60000;
}

bool scan() {
    memset(data,0,sizeof(data)); memset(journal,0,sizeof(journal));
    memset(&total,0,sizeof(total)); ackId = 0; active = ackActive = -1;
    int order[DATA_N], n = 0;
    for (int i=0;i<DATA_N;++i) {
        Header &h = data[i].h;
        if (!readAt(addr(i),h)) return fail("header read");
        if (blank(&h,sizeof(h))) {
            if (!emptyRange(addr(i),SECTOR)) return fail("unknown data sector");
            continue;
        }
        // Uncertain header, e.g. interrupted erase: fail closed.
        if (h.magic != HM || !valid(h) || h.generation == 0)
            return fail("invalid data header");
        for (int j=0;j<7;++j) if (h.reserved[j] != 0) return fail("header format");
        if (!emptyRange(eventAddr(i,EVENT_N), SECTOR-sizeof(Header)-EVENT_N*sizeof(Item)))
            return fail("unexpected data sector tail");
        data[i].exists = true;
        int j=n++;
        while (j>0 && data[order[j-1]].h.generation>h.generation) {
            order[j]=order[j-1]; --j;
        }
        order[j]=i;
    }
    for (int k=0;k<n;++k) {
        int i=order[k]; DataState &s=data[i];
        if (k==0) total=s.h.before;
        else if (s.h.generation != data[order[k-1]].h.generation+1 ||
                 memcmp(&total,&s.h.before,sizeof(total)) != 0)
            return fail("checkpoint mismatch");
        s.last=total.last;
        for (int j=0;j<EVENT_N;++j) {
            Item r;
            if (!readAt(eventAddr(i,j),r)) return fail("event read");
            if (blank(&r,sizeof(r))) continue;
            s.used=j+1;
            if (r.magic != EM) return fail("unknown event slot");
            if (r.commit != COMMIT) { ++s.partial; continue; }
            if (!itemValid(r) || !addTotals(total,r)) return fail("committed event invalid");
            s.last=total.last;
        }
        active=i;
    }
    for (int i=0;i<ACK_N;++i) {
        if (!emptyRange(ackAddr(i,ACK_SLOTS),SECTOR-ACK_SLOTS*sizeof(Item)))
            return fail("unexpected ACK sector tail");
        for (int j=0;j<ACK_SLOTS;++j) {
            Item r;
            if (!readAt(ackAddr(i,j),r)) return fail("ACK read");
            if (blank(&r,sizeof(r))) continue;
            journal[i].used=j+1;
            if (r.magic != AM) return fail("unknown ACK slot");
            if (r.commit != COMMIT) continue;
            if (!valid(r) || r.id == 0 || r.id <= journal[i].maxAck ||
                r.id > total.last || r.kind || r.value || r.startMs || r.reserved)
                return fail("committed ACK invalid");
            journal[i].maxAck=r.id;
            if (r.id>ackId) { ackId=r.id; ackActive=i; }
        }
    }
    // A reclaimed prefix must have been durably acknowledged.
    if (n && data[order[0]].h.before.last > ackId)
        return fail("missing ACK for reclaimed prefix");
    return true;
}

// Erase by sector NUMBER (not byte address). Verify the whole sector.
bool eraseTestSector(int i) {
    if (i<0 || i>=DATA_N+ACK_N) return fail("erase bounds");
    if (!flash.eraseSector(addr(i)/SECTOR) || !emptyRange(addr(i),SECTOR))
        return fail("erase failed");
    Serial.print("ERASED test sector: "); Serial.println(i);
    return true;
}
bool rotate() {
    int target=-1;
    // Prefer a blank sector in physical cyclic order.
    for (int k=1;k<=DATA_N;++k) {
        int i=(active+k)%DATA_N;
        if (!data[i].exists) {target=i; break;}
    }
    if (target<0) {
        for (int i=0;i<DATA_N;++i)
            if (i!=active && (target<0 || data[i].h.generation<data[target].h.generation))
                target=i;
        if (target<0 || data[target].last>ackId) {
            Serial.println("FULL: oldest sector has unacknowledged events");
            return false;
        }
        if (!eraseTestSector(target)) return false;
    }
    if (!emptyRange(addr(target),SECTOR)) return fail("target not empty");
    Header h={};
    h.magic=HM; h.generation=active<0 ? 1 : data[active].h.generation+1;
    if (!h.generation) return fail("generation exhausted");
    h.before=total;
    if (!program(addr(target),h)) return false;
    // The previous active checkpoint remains intact until the new one commits.
    if (!scan()) return false;
    Serial.print("ACTIVE sector: "); Serial.println(active);
    return true;
}
bool addEvent(uint32_t kind, uint32_t ms) {
    if (!ready) return false;
    if (total.last==UINT32_MAX) return fail("ID exhausted");
    Item r={}; r.magic=EM; r.id=total.last+1; r.kind=kind; r.value=ms; r.startMs=millis();
    Totals check=total;
    if (!addTotals(check,r)) return fail("invalid event or counter overflow");
    if ((active<0 || data[active].used>=EVENT_N) && !rotate()) return false;
    if (!program(eventAddr(active,data[active].used),r) || !scan()) return false;
    Serial.print("SAVED event ID: "); Serial.println(r.id);
    return true;
}
bool saveAck(uint32_t cursor) {
    if (cursor==ackId) { Serial.println("ACK already saved"); return true; }
    if (cursor<ackId || cursor>total.last) { Serial.println("ACK refused"); return false; }
    // All committed IDs are consecutive, so <= last is a real event.
    int i=ackActive;
    if (i<0) {
        i=journal[0].used<ACK_SLOTS ? 0 : 1;
        if (journal[i].used>=ACK_SLOTS) return fail("no safe ACK slot");
    } else if (journal[i].used>=ACK_SLOTS) {
        i=1-i;
        // Never erase the sector holding the latest durable ACK.
        if (journal[i].used && !eraseTestSector(DATA_N+i)) return false;
        if (!scan()) return false;
    }
    Item r={}; r.magic=AM; r.id=cursor;
    if (!program(ackAddr(i,journal[i].used),r) || !scan()) return false;
    Serial.print("Persistent ACK: "); Serial.println(ackId);
    return true;
}

void stats() {
    Serial.print("Personal puffs: "); Serial.println(total.personal);
    Serial.print("Guest puffs: "); Serial.println(total.guest);
    Serial.print("Personal ms: "); Serial.println(total.personalMs);
    Serial.print("Guest ms: "); Serial.println(total.guestMs);
    Serial.print("Last event ID: "); Serial.println(total.last);
    Serial.print("Persistent ACK: "); Serial.println(ackId);
    Serial.print("Pending events: "); Serial.println(total.last-ackId);
    Serial.print("Active sector: "); Serial.println(active);
    for (int i=0;i<DATA_N;++i) {
        Serial.print("Sector "); Serial.print(i);
        if (!data[i].exists) {Serial.println(": EMPTY");continue;}
        Serial.print(": generation "); Serial.print(data[i].h.generation);
        Serial.print(" | used "); Serial.print(data[i].used);
        Serial.print(" | last ID "); Serial.println(data[i].last);
    }
}
void events(uint32_t after) {
    uint32_t cursor=after, oldest=0, count=0;
    bool more=false;
    for (int k=0;k<DATA_N;++k) {
        int i=active<0 ? k : (active+1+k)%DATA_N;
        if (!data[i].exists) continue;
        for (int j=0;j<data[i].used;++j) {
            Item r;
            if (!readAt(eventAddr(i,j),r)) {fail("event read");return;}
            if (!itemValid(r)) continue;
            if (!oldest) oldest=r.id;
            if (r.id<=after) continue;
            if (count==5) {more=true;continue;}
            Serial.print("ID: "); Serial.print(r.id);
            Serial.print(" | "); Serial.print(r.kind==PERSONAL ? "PERSONAL" : "GUEST");
            Serial.print(" | Duration ms: "); Serial.println(r.value);
            ++count;cursor=r.id;
        }
    }
    Serial.print("oldest_id: "); Serial.println(oldest);
    Serial.print("cursor_before_retained: "); Serial.println(oldest && after<oldest-1 ? "true":"false");
    Serial.print("next_after: "); Serial.println(cursor);
    Serial.print("has_more: "); Serial.println(more?"true":"false");
}
void help() {
    Serial.println("ADD P 1000 | ADD G 2000 | BATCH P 1000 9");
    Serial.println("ACK 3 | EVENTS 0 | STATS | HELP");
}
void command(char *s) {
    char u,x; unsigned long ms,n;
    if (!strcmp(s,"HELP")) {help();return;}
    if (!ready) {Serial.println("Storage not ready");return;}
    if (!strcmp(s,"STATS")) {stats();return;}
    if (sscanf(s,"ADD %c %lu %c",&u,&ms,&x)==2 &&
        (u=='P'||u=='G') && ms>0 && ms<=60000) {addEvent(u=='P'?PERSONAL:GUEST,ms);return;}
    if (sscanf(s,"BATCH %c %lu %lu %c",&u,&ms,&n,&x)==3 &&
        (u=='P'||u=='G') && ms>0 && ms<=60000 && n>0 && n<=20) {
        for (unsigned long j=0;j<n;++j) if (!addEvent(u=='P'?PERSONAL:GUEST,ms)) break;
        stats();return;
    }
    if (sscanf(s,"ACK %lu %c",&n,&x)==1) {saveAck(n);return;}
    if (sscanf(s,"EVENTS %lu %c",&n,&x)==1) {events(n);return;}
    Serial.println("Invalid command. HELP");
}
void setup() {
    Serial.begin(115200); while (!Serial) delay(10);
    Serial.println("VapeTracker Recycling Test 0.2");
    if (!flash.begin(devices,1) || flash.size()!=2097152UL) {fail("QSPI init");return;}
    ready=scan();
    if (ready) {Serial.println("Storage recovered");stats();help();}
}
void loop() {
    static char line[80]; static size_t len=0; static bool overflow=false;
    while (Serial.available()) {
        char c=Serial.read();
        if (c=='\r'||c=='\n') {
            if (overflow) Serial.println("Command too long");
            else if (len) {line[len]=0;command(line);}
            len=0;overflow=false;
        } else if (!overflow && len<sizeof(line)-1) line[len++]=c;
        else overflow=true;
    }
}
