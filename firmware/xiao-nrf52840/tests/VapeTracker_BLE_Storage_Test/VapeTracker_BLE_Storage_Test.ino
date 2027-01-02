#include <Arduino.h>
#include <bluefruit.h>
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

// Accelerated test, NOT production. Dedicated region 0x1D0000..0x1D4FFF.
// The previous storage test and QSPI signature are left untouched.
// Only recognized, ACKed data sectors or superseded ACK sectors are erased.
const uint32_t BASE = 0x1D0000, SECTOR = 4096;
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

// Lab-only Nordic UART transport. Not paired/encrypted; never use real data.
// Commands and JSON responses framed by LF, independent of BLE packet boundaries.
BLEUart bleuart;
struct InputLine { char buf[96]; size_t len; bool overflow; };
void feed(InputLine &in,char c,bool ble);
InputLine usbInput={}, bleInput={};
volatile bool resetBleInput=false;
bool sendFailed=false;
bool useBle=false;

const char *jb(bool v) { return v ? "true" : "false"; }
void idString(uint32_t id, char *out) {
    if (id) snprintf(out,12,"%lu",(unsigned long)id);
    else strcpy(out,"null");
}
void sendLine(const char *line) {
    Serial.println(line);
    if (!useBle || sendFailed) return;
    if (!bleuart.notifyEnabled()) {sendFailed=true;return;}
    // 20-byte chunks fit even the default ATT MTU. Never retransmit a partly
    // sent page automatically; the central must retry its durable cursor.
    const uint8_t *p=(const uint8_t *)line;
    size_t left=strlen(line);
    while (left) {
        size_t n=left>20?20:left;
        if (!bleuart.notifyEnabled() || bleuart.write(p,n)!=n) {
            sendFailed=true;break;
        }
        p+=n;left-=n;
        delay(3);
    }
    const uint8_t nl='\n';
    if (!sendFailed && bleuart.write(&nl,1)!=1) sendFailed=true;
    if (sendFailed) Serial.println("BLE TX incomplete: reconnect and retry cursor");
}
void apiError(const char *code) {
    char out[96];
    snprintf(out,sizeof(out),"{\"type\":\"error\",\"code\":\"%s\"}",code);
    sendLine(out);
}
bool parseU32(const char *&p,uint32_t &v) {
    while(*p==' ') ++p;
    if (*p<'0'||*p>'9') return false;
    v=0;
    do {
        uint8_t n=*p++-'0';
        if(v>(UINT32_MAX-n)/10UL) return false;
        v=v*10UL+n;
    } while (*p>='0'&&*p<='9');
    return *p==' '||*p==0;
}
bool atEnd(const char *p) {while(*p==' ')++p;return *p==0;}
struct Bounds {uint32_t oldest,newest,count;};
bool bounds(Bounds &b);
bool bounds(Bounds &b) {
    b={};
    for(int k=0;k<DATA_N;++k) {
        int i=active<0?k:(active+1+k)%DATA_N;
        if(!data[i].exists) continue;
        for(int j=0;j<data[i].used;++j) {
            Item r;
            if(!readAt(eventAddr(i,j),r)) return fail("event read");
            if(!itemValid(r)) continue;
            if(!b.count) b.oldest=r.id;
            b.newest=r.id;++b.count;
        }
    }
    return true;
}
void info() {
    Bounds b;
    if(!bounds(b)) {apiError("STORAGE_ERROR");return;}
    char old[12],newest[12],out[420];
    idString(b.oldest,old);idString(b.newest,newest);
    snprintf(out,sizeof(out),
        "{\"type\":\"info\",\"protocol\":1,\"firmware\":\"0.3-test\","
        "\"device_id\":null,\"board\":\"XIAO_NRF52840\",\"boot_id\":0,"
        "\"clock_synced\":false,\"record_slots\":%d,\"events_retained\":%lu,"
        "\"oldest_id\":%s,\"newest_id\":%s,\"reset_id\":null,"
        "\"last_record_id\":%lu,\"max_page\":5,\"test_mode\":true}",
        DATA_N*EVENT_N,(unsigned long)b.count,old,newest,(unsigned long)total.last);
    sendLine(out);
}
void apiStats() {
    char out[320];
    snprintf(out,sizeof(out),
        "{\"type\":\"stats\",\"personal_puffs\":%lu,\"guest_puffs\":%lu,"
        "\"personal_duration_ms\":%lu,\"guest_duration_ms\":%lu,"
        "\"guest_mode\":false,\"acknowledged_after\":%lu,\"pending_events\":%lu}",
        (unsigned long)total.personal,(unsigned long)total.guest,
        (unsigned long)total.personalMs,(unsigned long)total.guestMs,
        (unsigned long)ackId,(unsigned long)(total.last-ackId));
    sendLine(out);
}
void apiEvents(uint32_t after,uint32_t limit) {
    if(after>total.last) {apiError("CURSOR_AHEAD");return;}
    Bounds b;
    if(!bounds(b)) {apiError("STORAGE_ERROR");return;}
    uint32_t cursor=after,count=0;
    bool more=false;
    char out[320],old[12],newest[12];
    idString(b.oldest,old);idString(b.newest,newest);
    for(int k=0;k<DATA_N && !sendFailed;++k) {
        int i=active<0?k:(active+1+k)%DATA_N;
        if(!data[i].exists) continue;
        for(int j=0;j<data[i].used && !sendFailed;++j) {
            Item r;
            if(!readAt(eventAddr(i,j),r)) {fail("event read");apiError("STORAGE_ERROR");return;}
            if(!itemValid(r)||r.id<=after) continue;
            if(count>=limit) {more=true;continue;}
            // No persistent boot ID/UTC yet: explicitly mark timestamps unknown.
            snprintf(out,sizeof(out),
                "{\"type\":\"event\",\"id\":%lu,\"boot_id\":0,\"start_ms\":null,"
                "\"unix_utc\":null,\"time_quality\":\"UNKNOWN\",\"duration_ms\":%lu,\"user\":\"%s\"}",
                (unsigned long)r.id,(unsigned long)r.value,r.kind==PERSONAL?"PERSONAL":"GUEST");
            sendLine(out);++count;cursor=r.id;
        }
    }
    if(sendFailed) return; // incomplete page has no successful end marker
    snprintf(out,sizeof(out),
        "{\"type\":\"events_end\",\"returned\":%lu,\"next_after\":%lu,\"has_more\":%s,"
        "\"oldest_id\":%s,\"newest_id\":%s,\"reset_id\":null,\"cursor_before_retained\":%s}",
        (unsigned long)count,(unsigned long)cursor,jb(more),old,newest,
        jb(b.oldest && after<b.oldest-1));
    sendLine(out);
}
void command(const char *s) {
    if(!strcmp(s,"PING")) {sendLine("{\"type\":\"pong\"}");return;}
    if(!ready) {apiError("STORAGE_ERROR");return;}
    if(!strcmp(s,"API INFO")) {info();return;}
    if(!strcmp(s,"API STATS")) {apiStats();return;}
    if(!strcmp(s,"API CLOCK")) {
        sendLine("{\"type\":\"clock\",\"synced\":false,\"unix_utc\":null}");return;
    }
    if(!strncmp(s,"API EVENTS ",11)) {
        const char *p=s+11;uint32_t after,limit;
        if(!parseU32(p,after)||!parseU32(p,limit)||!atEnd(p)||limit<1||limit>5)
            apiError("INVALID_ARGUMENT");
        else apiEvents(after,limit);
        return;
    }
    if(!strncmp(s,"API ACK ",8)) {
        const char *p=s+8;uint32_t v;
        if(!parseU32(p,v)||!atEnd(p)||v>total.last) {apiError("INVALID_CURSOR");return;}
        // Old/repeated cursors are harmless; never move persistent ACK backward.
        if(v>ackId && !saveAck(v)) {apiError("STORAGE_ERROR");return;}
        char out[160];
        snprintf(out,sizeof(out),
            "{\"type\":\"ack\",\"received_after\":%lu,\"acknowledged_after\":%lu,\"persistent\":true}",
            (unsigned long)v,(unsigned long)ackId);
        sendLine(out);return;
    }
    if(!strncmp(s,"TEST ADD ",9)) {
        const char *p=s+9;char u=*p;
        if(u!='P'&&u!='G') {apiError("INVALID_ARGUMENT");return;}
        ++p;
        uint32_t ms;
        if(*p!=' '||!parseU32(p,ms)||!atEnd(p)||!ms||ms>60000) {
            apiError("INVALID_ARGUMENT");return;
        }
        if(!addEvent(u=='P'?PERSONAL:GUEST,ms)) {
            apiError(ready?"STORAGE_FULL":"STORAGE_ERROR");return;
        }
        char out[96];
        snprintf(out,sizeof(out),"{\"type\":\"test_saved\",\"id\":%lu}",(unsigned long)total.last);
        sendLine(out);return;
    }
    apiError("UNKNOWN_COMMAND");
}
void feed(InputLine &in,char c,bool ble) {
    if(c=='\r'||c=='\n') {
        if(!in.len&&!in.overflow) return;
        useBle=ble;sendFailed=false;
        if(!ble||bleuart.notifyEnabled()) {
            if(in.overflow) apiError("COMMAND_TOO_LONG");
            else {in.buf[in.len]=0;command(in.buf);}
        }
        in.len=0;in.overflow=false;
        useBle=false;
    } else if(!in.overflow && in.len<sizeof(in.buf)-1) {
        if(c<32 || c>126) in.overflow=true;
        else in.buf[in.len++]=c;
    } else in.overflow=true;
}
void connectCB(uint16_t conn) { (void)conn; resetBleInput=true; }
void disconnectCB(uint16_t conn,uint8_t reason) {
    (void)conn;(void)reason;resetBleInput=true;
}
void setup() {
    Serial.begin(115200);
    uint32_t start=millis();
    while(!Serial && millis()-start<2000) delay(10);
    Serial.println("VapeTracker BLE Storage Test 0.3");
    ready=flash.begin(devices,1)&&flash.size()==2097152UL&&scan();
    if(!ready) Serial.println("Storage not ready; PING still works");
    Bluefruit.begin();
    Bluefruit.setName("VapeTracker-Test");
    Bluefruit.autoConnLed(true);
    Bluefruit.Periph.setConnectCallback(connectCB);
    Bluefruit.Periph.setDisconnectCallback(disconnectCB);
    bleuart.begin();
    Bluefruit.Advertising.addFlags(BLE_GAP_ADV_FLAGS_LE_ONLY_GENERAL_DISC_MODE);
    Bluefruit.Advertising.addTxPower();
    Bluefruit.Advertising.addService(bleuart);
    Bluefruit.ScanResponse.addName();
    Bluefruit.Advertising.restartOnDisconnect(true);
    Bluefruit.Advertising.setInterval(32,244);
    Bluefruit.Advertising.start(0);
    Serial.println("BLE ready. Send LF-terminated commands.");
}
void loop() {
    if(resetBleInput) {
        resetBleInput=false;
        bleInput.len=0;bleInput.overflow=false;
    }
    while(Serial.available()) feed(usbInput,(char)Serial.read(),false);
    while(bleuart.available()&&!resetBleInput) feed(bleInput,(char)bleuart.read(),true);
    delay(5);
}
