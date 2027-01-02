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

// Independent 16 KiB append-only clock test. Never erases sectors.
// Region 0x1C0000..0x1C3FFF is separate from previous tests.
const uint32_t BASE=0x1C0000, SIZE=16384, MAGIC=0x34435456, COMMIT=0xC0DECAFE;
enum {BOOT=1,SYNC=2,PERSONAL=3,GUEST=4};
struct Record {
    uint32_t magic,id,kind,boot,lo,hi,value,reserved[7],crc,commit;
};
static_assert(sizeof(Record)==64,"Record layout");
const uint32_t SLOTS=SIZE/sizeof(Record);
struct Line {char buf[96];size_t len;bool overflow;};
struct Stamp {uint64_t ms;const char *quality;};
// Explicit declarations avoid Arduino automatic-prototype issues.
bool readRec(uint32_t slot,Record &r);
bool validRec(const Record &r);
uint64_t uptimeOf(const Record &r);
Stamp stampOf(const Record &r);
void feed(Line &in,char c,bool ble);
bool sendLine(const char *line);
BLEUart bleuart;
Line usb={}, radio={};
volatile bool clearRadio=false;
bool ready=false,useBle=false,txFailed=false;
uint32_t slotNext=0,lastId=0,bootId=0,prev32=0;
uint64_t elapsed=0,anchorUp=0,anchorMs=0;
bool synced=false;
Record logRecords[SLOTS]; // 16 KiB RAM; only committed records are cached.
uint32_t count=0;

uint64_t nowUp() {
    uint32_t n=millis();
    elapsed+=(uint32_t)(n-prev32);
    prev32=n;
    return elapsed;
}
uint64_t uptimeOf(const Record &r) {
    return ((uint64_t)r.hi<<32)|r.lo;
}
uint32_t crc32(const void *p,size_t n) {
    const uint8_t *b=(const uint8_t*)p;uint32_t crc=0xFFFFFFFFUL;
    while(n--) {
        crc^=*b++;
        for(int i=0;i<8;++i) crc=(crc>>1)^((crc&1)?0xEDB88320UL:0);
    }
    return ~crc;
}
bool blank(const void *p,size_t n) {
    const uint8_t *b=(const uint8_t*)p;
    while(n--) if(*b++!=0xFF)return false;
    return true;
}
bool readRec(uint32_t slot,Record &r) {
    return flash.readBuffer(BASE+slot*sizeof(r),(uint8_t*)&r,sizeof(r))==sizeof(r);
}
bool validRec(const Record &r) {
    return r.magic==MAGIC&&r.id&&r.boot&&r.commit==COMMIT&&
        r.kind>=BOOT&&r.kind<=GUEST&&r.crc==crc32(&r,sizeof(r)-8);
}
bool fail(const char *s) {
    ready=false;Serial.print("ERROR: ");Serial.println(s);return false;
}
bool scan() {
    uint32_t current=0;uint64_t prevUp=0;
    count=slotNext=lastId=bootId=0;
    for(uint32_t i=0;i<SLOTS;++i) {
        Record r;
        if(!readRec(i,r))return fail("read");
        if(blank(&r,sizeof(r)))continue;
        slotNext=i+1;
        if(r.magic!=MAGIC)return fail("unknown content");
        if(r.commit!=COMMIT)continue; // partial writes never reused
        if(!validRec(r)||r.id!=lastId+1)return fail("invalid committed record");
        for(int j=0;j<7;++j)if(r.reserved[j])return fail("record format");
        if(r.kind==BOOT) {
            if(r.boot!=current+1||r.value!=0)return fail("boot sequence");
            current=r.boot;
            prevUp=0;
        } else if(!current||r.boot!=current)return fail("boot mismatch");
        if(uptimeOf(r)<prevUp)return fail("uptime order");
        if(r.kind==SYNC&&(r.value<1704067200UL||r.value>4102444800UL))
            return fail("epoch range");
        if((r.kind==PERSONAL||r.kind==GUEST)&&(!r.value||r.value>60000))
            return fail("duration range");
        prevUp=uptimeOf(r);
        logRecords[count++]=r;lastId=r.id;bootId=current;
    }
    return true;
}
bool append(uint32_t kind,uint32_t value,uint64_t t) {
    if(!ready||slotNext>=SLOTS||lastId==UINT32_MAX)return false;
    Record r={},old;
    r.magic=MAGIC;r.id=lastId+1;r.kind=kind;r.boot=bootId;
    r.lo=(uint32_t)t;r.hi=(uint32_t)(t>>32);r.value=value;
    r.crc=crc32(&r,sizeof(r)-8);r.commit=0xFFFFFFFFUL;
    uint32_t a=BASE+slotNext*sizeof(r);
    if(!readRec(slotNext,old)||!blank(&old,sizeof(old)))return fail("slot not blank");
    if(flash.writeBuffer(a,(uint8_t*)&r,sizeof(r)-4)!=sizeof(r)-4||
       !readRec(slotNext,old)||memcmp(&r,&old,sizeof(r)))return fail("body write");
    r.commit=COMMIT;
    if(flash.writeBuffer(a+sizeof(r)-4,(uint8_t*)&r.commit,4)!=4||
       !readRec(slotNext,old)||memcmp(&r,&old,sizeof(r)))return fail("commit write");
    logRecords[count++]=r;++slotNext;lastId=r.id;
    return true;
}
Stamp stampOf(const Record &r) {
    const Record *a=nullptr;
    bool later=false;
    for(uint32_t i=0;i<count;++i) {
        const Record &z=logRecords[i];
        if(z.kind!=SYNC||z.boot!=r.boot)continue;
        if(z.id<r.id) a=&z;
        else {if(!a){a=&z;later=true;}break;}
    }
    if(!a)return {0,"UNKNOWN"};
    uint64_t e=(uint64_t)a->value*1000ULL, u=uptimeOf(r), v=uptimeOf(*a);
    if(u>=v) {
        if(UINT64_MAX-e<u-v)return {0,"UNKNOWN"};
        e+=u-v;
    } else {
        if(v-u>e)return {0,"UNKNOWN"};
        e-=v-u;
    }
    return {e,later?"BACKFILLED":"SYNCED"};
}
bool sendLine(const char *line) {
    Serial.println(line);
    if(!useBle)return true;
    if(txFailed||!bleuart.notifyEnabled())return false;
    const uint8_t *p=(const uint8_t*)line;size_t left=strlen(line);
    while(left) {
        size_t n=left>20?20:left;
        if(!bleuart.notifyEnabled()||bleuart.write(p,n)!=n) {
            txFailed=true;return false;
        }
        p+=n;left-=n;delay(3);
    }
    const uint8_t lf='\n';
    if(bleuart.write(&lf,1)!=1){txFailed=true;return false;}
    return true;
}
void error(const char *s) {
    char out[96];snprintf(out,sizeof(out),"{\"type\":\"error\",\"code\":\"%s\"}",s);
    sendLine(out);
}
// Avoid relying on 64-bit printf support in embedded newlib.
void uint64Text(uint64_t v,char *out) {
    char reverse[21];int n=0;
    do {reverse[n++]='0'+v%10;v/=10;}while(v);
    for(int i=0;i<n;++i)out[i]=reverse[n-1-i];
    out[n]=0;
}
void epochText(uint64_t ms,char *out) {
    if(!ms){strcpy(out,"null");return;}
    uint64Text(ms/1000,out);
    size_t n=strlen(out);uint32_t fraction=ms%1000;
    out[n++]='.';
    out[n++]='0'+fraction/100;
    out[n++]='0'+(fraction/10)%10;
    out[n++]='0'+fraction%10;
    out[n]=0;
}
void clockReply() {
    char ep[32],up[24],out[180];
    uint64_t u=nowUp();
    uint64Text(u,up);
    epochText(synced?anchorMs+(u-anchorUp):0,ep);
    snprintf(out,sizeof(out),"{\"type\":\"clock\",\"synced\":%s,\"boot_id\":%lu,"
             "\"uptime_ms\":%s,\"unix_utc\":%s}",synced?"true":"false",
             (unsigned long)bootId,up,ep);
    sendLine(out);
}
bool integer(const char *&p,uint32_t &v) {
    while(*p==' ')++p;
    if(*p<'0'||*p>'9')return false;
    v=0;
    do{
        uint8_t d=*p++-'0';
        if(v>(UINT32_MAX-d)/10UL)return false;
        v=v*10+d;
    }while(*p>='0'&&*p<='9');
    return *p==' '||!*p;
}
bool end(const char *p){while(*p==' ')++p;return !*p;}
void events(uint32_t after,uint32_t limit) {
    if(after>lastId){error("CURSOR_AHEAD");return;}
    uint32_t n=0,cursor=after,oldest=0,newest=0;
    bool more=false;
    for(uint32_t i=0;i<count;++i){
        Record &r=logRecords[i];
        if(r.kind!=PERSONAL&&r.kind!=GUEST)continue;
        if(!oldest)oldest=r.id;newest=r.id;
        if(r.id<=after)continue;
        if(n==limit){more=true;continue;}
        Stamp t=stampOf(r);char ep[32],up[24],out[256];epochText(t.ms,ep);uint64Text(uptimeOf(r),up);
        snprintf(out,sizeof(out),"{\"type\":\"event\",\"id\":%lu,\"boot_id\":%lu,"
            "\"start_ms\":%s,\"unix_utc\":%s,\"time_quality\":\"%s\","
            "\"duration_ms\":%lu,\"user\":\"%s\"}",
            (unsigned long)r.id,(unsigned long)r.boot,up,
            ep,t.quality,(unsigned long)r.value,r.kind==PERSONAL?"PERSONAL":"GUEST");
        if(!sendLine(out))return;
        cursor=r.id;++n;
    }
    char o[12]="null",ne[12]="null",out[240];
    if(oldest)snprintf(o,sizeof(o),"%lu",(unsigned long)oldest);
    if(newest)snprintf(ne,sizeof(ne),"%lu",(unsigned long)newest);
    snprintf(out,sizeof(out),"{\"type\":\"events_end\",\"returned\":%lu,"
        "\"next_after\":%lu,\"has_more\":%s,\"oldest_id\":%s,\"newest_id\":%s,"
        "\"reset_id\":null,\"cursor_before_retained\":false}",
        (unsigned long)n,(unsigned long)cursor,more?"true":"false",o,ne);
    sendLine(out);
}
void command(const char *s) {
    if(!strcmp(s,"PING")){sendLine("{\"type\":\"pong\"}");return;}
    if(!ready){error("STORAGE_ERROR");return;}
    if(!strcmp(s,"API CLOCK")){clockReply();return;}
    if(!strncmp(s,"API SYNC ",9)){
        const char*p=s+9;uint32_t sec;
        if(!integer(p,sec)||!end(p)||sec<1704067200UL||sec>4102444800UL){
            error("INVALID_EPOCH");return;
        }
        uint64_t u=nowUp();
        if(!append(SYNC,sec,u)){error(ready?"STORAGE_FULL":"STORAGE_ERROR");return;}
        anchorUp=u;anchorMs=(uint64_t)sec*1000ULL;synced=true;
        char out[180];
        snprintf(out,sizeof(out),"{\"type\":\"sync\",\"ok\":true,\"unix_utc\":%lu,"
            "\"boot_id\":%lu,\"refresh_history\":true}",(unsigned long)sec,(unsigned long)bootId);
        sendLine(out);return;
    }
    if(!strncmp(s,"API EVENTS ",11)){
        const char*p=s+11;uint32_t a,l;
        if(!integer(p,a)||!integer(p,l)||!end(p)||!l||l>5)error("INVALID_ARGUMENT");
        else events(a,l);
        return;
    }
    if(!strncmp(s,"TEST ADD ",9)){
        const char*p=s+9;char u=*p;uint32_t ms;
        if(u!='P'&&u!='G'){error("INVALID_ARGUMENT");return;}
        ++p;
        if(*p!=' '||!integer(p,ms)||!end(p)||!ms||ms>60000){
            error("INVALID_ARGUMENT");return;
        }
        // Synthetic events use command arrival as their start timestamp.
        if(!append(u=='P'?PERSONAL:GUEST,ms,nowUp())){
            error(ready?"STORAGE_FULL":"STORAGE_ERROR");return;
        }
        char out[96];
        snprintf(out,sizeof(out),"{\"type\":\"test_saved\",\"id\":%lu,\"boot_id\":%lu}",
             (unsigned long)lastId,(unsigned long)bootId);
        sendLine(out);return;
    }
    error("UNKNOWN_COMMAND");
}
void feed(Line &in,char c,bool ble) {
    if(c=='\r'||c=='\n'){
        if(!in.len&&!in.overflow)return;
        useBle=ble;txFailed=false;
        if(!ble||bleuart.notifyEnabled()){
            if(in.overflow)error("COMMAND_TOO_LONG");
            else{in.buf[in.len]=0;command(in.buf);}
        }
        in.len=0;in.overflow=false;useBle=false;
    }else if(!in.overflow&&in.len<sizeof(in.buf)-1){
        if(c<32||c>126)in.overflow=true;else in.buf[in.len++]=c;
    }else in.overflow=true;
}
void onConnect(uint16_t h){(void)h;clearRadio=true;}
void onDisconnect(uint16_t h,uint8_t r){(void)h;(void)r;clearRadio=true;}
void setup(){
    prev32=millis();elapsed=0;synced=false;anchorUp=anchorMs=0;
    Serial.begin(115200);
    uint32_t t=millis();while(!Serial&&millis()-t<2000)delay(10);
    Serial.println("VapeTracker Clock Test 0.4");
    ready=flash.begin(devices,1)&&flash.size()==2097152UL&&scan();
    if(ready){
        if(bootId==UINT32_MAX||slotNext==SLOTS)fail("no boot record space");
        else{++bootId;if(!append(BOOT,0,nowUp()))fail("boot record");}
    }
    if(ready)clockReply();
    else Serial.println("Storage not ready; PING still works");
    Bluefruit.begin();Bluefruit.setName("VapeTracker-Clock");
    Bluefruit.autoConnLed(true);
    Bluefruit.Periph.setConnectCallback(onConnect);
    Bluefruit.Periph.setDisconnectCallback(onDisconnect);
    bleuart.begin();
    Bluefruit.Advertising.addFlags(BLE_GAP_ADV_FLAGS_LE_ONLY_GENERAL_DISC_MODE);
    Bluefruit.Advertising.addTxPower();Bluefruit.Advertising.addService(bleuart);
    Bluefruit.ScanResponse.addName();Bluefruit.Advertising.restartOnDisconnect(true);
    Bluefruit.Advertising.setInterval(32,244);Bluefruit.Advertising.start(0);
    Serial.println("BLE ready. Send LF-terminated commands.");
}
void loop(){
    nowUp(); // extend 32-bit millis across wrap, while powered
    if(clearRadio){clearRadio=false;radio.len=0;radio.overflow=false;}
    while(Serial.available())feed(usb,(char)Serial.read(),false);
    while(bleuart.available()&&!clearRadio)feed(radio,(char)bleuart.read(),true);
    delay(5);
}
