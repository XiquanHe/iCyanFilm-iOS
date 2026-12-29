// Nikon Wi-Fi access point client. Wire formats: CIPA DC-005 (PTP/IP),
// ISO 15740 (PTP); vendor operation numbers listed in tests/nikon/README.md.
#include "nikon_wifi.h"
#include "../../../../third_party/camera/json.hpp"
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>
#ifdef __ANDROID__
#include <android/multinetwork.h>
#endif
#include <algorithm>
#include <array>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <optional>
#include <stdexcept>
#include <string>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

namespace {
using Bytes = std::vector<uint8_t>;
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;
using std::string;
constexpr uint16_t OK=0x2001, Unsupported=0x2005, Busy=0x2019, NotLive=0xA00B;
constexpr uint32_t All=0xffffffffu;
constexpr size_t MiB=1024*1024, MaxPhoto=512*MiB;
struct Broken : std::runtime_error { using std::runtime_error::runtime_error; };
void check(bool valid, const char *what="相机数据不完整，请重新连接") {
    if (!valid) throw Broken(what);
}
void require(bool valid, const char *what) {
    if (!valid) throw std::runtime_error(what);
}
void success(uint16_t code) {
    if (code == OK) return;
    const char *why;
    switch(code) {
        case Unsupported: why="此相机或当前连接模式未开放该功能"; break;
        case 0x2008: case 0x2013: case 0xA021: why="存储卡不可用，请检查机身卡槽"; break;
        case 0x2009: why="照片已变动，请刷新相机相册"; break;
        case 0x200A: case 0xA005: why="机身当前未开放该参数"; break;
        case 0x201B: case 0x201C: why="参数档位已变化，请刷新后重新选择"; break;
        case 0xA00A: why="当前模式下无法调节光圈"; break;
        case 0x200C: why="机身存储卡已满"; break;
        case 0x200D: why="这张照片受机身保护，不能删除"; break;
        case 0x2012: why="删除未完全成功，请检查相机相册"; break;
        case 0x200E: why="请检查机身存储卡写保护"; break;
        case 0x200F: why="机身未授权，请在相机选择「连接至智能设备」的 Wi-Fi AP 模式并确认连接"; break;
        case 0x2010: why="相机没有提供缩略图"; break;
        case Busy: case 0x201E: why="相机忙，请退出 SnapBridge 等连接后重试"; break;
        case 0xA002: why="无法合焦，请在机身调整对焦"; break;
        case 0xA004: case 0xA008: why="请将机身切到照片模式，退出回放和菜单"; break;
        case NotLive: why="相机已退出实时取景，请重新开启"; break;
        default: why="相机未完成操作，请查看机身提示";
    }
    char detail[16];
    std::snprintf(detail,sizeof(detail)," (0x%04X)",unsigned(code));
    throw std::runtime_error(string(why)+detail);
}
uint16_t u16(const uint8_t *b) { return uint16_t(b[0] | (b[1]<<8)); }
uint32_t u32(const uint8_t *b) { return u16(b) | (uint32_t(u16(b+2))<<16); }
void put16(Bytes &v, uint16_t n) { v.push_back(n&255); v.push_back(n>>8); }
void put32(Bytes &v, uint32_t n) { put16(v,n&65535); put16(v,n>>16); }

// Length-prefixed PTP arrays and UTF-16LE strings. File names are display
// metadata only and never determine the download path.
struct Cursor {
    const Bytes &data;
    size_t offset=0;
    const uint8_t *take(size_t n) {
        check(n<=data.size()-offset);
        offset+=n;
        return data.data()+offset-n;
    }
    uint32_t number() { return u32(take(4)); }
    std::vector<uint32_t> ids(size_t max) {
        const size_t n=number();
        check(n<=max && n<=(data.size()-offset)/4);
        std::vector<uint32_t> out;
        out.reserve(n);
        for (size_t i=0;i<n;++i) out.push_back(number());
        return out;
    }
    void codes(std::unordered_set<uint16_t> *out=nullptr) {
        const auto n=number();
        check(n<=(data.size()-offset)/2);
        const auto *b=take(n*2);
        if (out) for (size_t i=0;i<n;++i) out->insert(u16(b+2*i));
    }
    string name() {
        int length=*take(1);
        string out;
        while (length-- > 0) {
            uint32_t c=u16(take(2));
            if (c==0) continue;
            if (c<32 || c=='/' || c=='\\' || c=='"' || (c>=0xD800 && c<=0xDFFF)) c='_';
            if (c<128) out+=char(c);
            else {
                if (c>=2048) {
                    out+=char(0xE0 | (c>>12));
                    out+=char(0x80 | ((c>>6)&63));
                } else out+=char(0xC0 | (c>>6));
                out+=char(0x80 | (c&63));
            }
        }
        return out;
    }
};
string upper(string s) {
    for (char &c:s) if(c>='a' && c<='z') c-=32;
    return s;
}

class Output {
    int fd=-1;
    string path,partial;
    std::array<uint8_t,8> prefix{};
public:
    size_t written=0;
    explicit Output(const char *file) {
        require(file && *file,"未指定照片保存位置");
        path=file;
        partial=path+".XXXXXX";
        fd=mkstemp(partial.data());
        require(fd>=0,"本机无法新建照片，请检查剩余空间");
    }
    ~Output() {
        if (fd>=0) close(fd);
        if (!partial.empty()) unlink(partial.c_str());
    }
    void writeAll(const uint8_t *p,size_t n) {
        if (written<prefix.size())
            std::copy_n(p,std::min(n,prefix.size()-written),prefix.begin()+written);
        while (n) {
            ssize_t k=write(fd,p,n);
            if (k<0 && errno==EINTR) continue;
            check(k>0,"本机无法写入照片，请检查剩余空间后重新连接");
            written+=size_t(k); n-=size_t(k); p+=k;
        }
    }
    bool photoHeader() const {
        if (written<=prefix.size()) return false;
        return (prefix[0]==255 && prefix[1]==216) ||
               (prefix[0]=='I' && prefix[1]=='I') || (prefix[0]=='M' && prefix[1]=='M') ||
               std::memcmp(prefix.data()+4,"ftyp",4)==0;
    }
    void publish() {
        require(written>0,"相机未传送图像");
        const int rc=close(fd);
        fd=-1;
        require(rc==0 && rename(partial.c_str(),path.c_str())==0,"无法保存照片，请检查剩余空间");
        partial.clear();
    }
};

struct Packet { uint32_t type, length; };
struct Socket {
    std::atomic<bool> &cancelled;
    int fd=-1;
    explicit Socket(std::atomic<bool> &c):cancelled(c){}
    ~Socket() { reset(); }
    void reset() { if (fd>=0) {close(fd);fd=-1;} }
    void wait(short events, Clock::time_point until) const {
        pollfd p{fd,events,0};
        for (;;) {
            check(!cancelled,"已取消相机连接");
            auto left=std::chrono::duration_cast<std::chrono::milliseconds>(until-Clock::now()).count();
            check(left>0,"相机响应超时，请确认仍连接相机 Wi-Fi");
            int n=poll(&p,1,int(std::min<int64_t>(100,left)));
            if (n==0 || (n<0 && errno==EINTR)) continue;
            check(n>0 && (p.revents & events),"尼康连接已关闭，请确认相机电源和 Wi-Fi");
            return;
        }
    }
    void dial(const sockaddr_in &address,uint64_t network) {
        fd=socket(AF_INET,SOCK_STREAM,0);
        check(fd>=0 && fcntl(fd,F_SETFL,O_NONBLOCK)==0,"无法打开本地相机连接");
#ifdef __ANDROID__
        if (network) check(android_setsocknetwork(network,fd)==0,"相机 Wi-Fi 已断开，请重新连接");
#else
        (void)network;
#endif
        int one=1;
#ifdef SO_NOSIGPIPE
        check(setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,sizeof(one))==0);
#endif
        setsockopt(fd,IPPROTO_TCP,TCP_NODELAY,&one,sizeof(one));
        const char *failure="无法连接尼康，请确认已连接机身 Wi-Fi 并允许本地网络访问";
        if (connect(fd,reinterpret_cast<const sockaddr*>(&address),sizeof(address))) {
            check(errno==EINPROGRESS,failure);
            wait(POLLOUT,Clock::now()+7s);
            int status=0;
            socklen_t size=sizeof(status);
            check(getsockopt(fd,SOL_SOCKET,SO_ERROR,&status,&size)==0 && !status,failure);
        }
    }
    void transfer(uint8_t *b,size_t n,bool sending,Clock::time_point until) const {
        while (n) {
            wait(sending ? POLLOUT:POLLIN,std::min(until,Clock::now()+12s));
#ifdef MSG_NOSIGNAL
            constexpr int flags=MSG_NOSIGNAL;
#else
            constexpr int flags=0;
#endif
            ssize_t k=sending ? send(fd,b,n,flags):recv(fd,b,n,0);
            if (k<0 && (errno==EINTR || errno==EAGAIN || errno==EWOULDBLOCK)) continue;
            check(k>0,"尼康连接中断，请重新连接相机 Wi-Fi");
            n-=size_t(k); b+=k;
        }
    }
    void sendPacket(uint32_t type,const Bytes &body,Clock::time_point until) const {
        Bytes buf;
        put32(buf,uint32_t(body.size()+8)); put32(buf,type);
        buf.insert(buf.end(),body.begin(),body.end());
        transfer(buf.data(),buf.size(),true,until);
    }
    Bytes read(size_t n,Clock::time_point until) const {
        Bytes b(n);
        transfer(b.data(),n,false,until);
        return b;
    }
    Packet header(Clock::time_point until,bool allowIdle=false) const {
        for (;;) {
            uint8_t b[8];
            transfer(b,8,false,until);
            uint32_t n=u32(b),type=u32(b+4);
            check(n>=8);
            if (type!=13 && type!=14) return {type,n-8};
            check(n==8);
            if (type==13) sendPacket(14,{},until);
            if (allowIdle) return {type,0};
        }
    }
    Bytes init(uint32_t type, const Bytes &body) const {
        auto until=Clock::now()+12s;
        sendPacket(type,body,until);
        auto p=header(until);
        check(p.length<=4096);
        auto data=read(p.length,until);
        if (p.type==5) {
            if (data.size()>=4 && u32(data.data())==2) success(Busy);
            success(0x200F);
        }
        check(p.type==type+1,"该地址没有响应尼康 PTP/IP 连接");
        return data;
    }
};

struct Reply {
    uint16_t code=0;
    Bytes data;
    uint32_t param=0;
};
struct Jpeg {
    const uint8_t *bytes=nullptr;
    size_t length=0;
    void save(const char *file) const {
        require(length,"机身没有返回完整的 JPEG 画面");
        Output out(file);
        out.writeAll(bytes,length);
        out.publish();
    }
};
// Nikon's variable-size metadata stays in the receive buffer. Both APIs
// consume the exact same slice without copying the payload or its padding.
Jpeg jpeg(const Bytes &data) {
    size_t first=0,last=data.size();
    while(first+2<last && !(data[first]==255 && data[first+1]==216 && data[first+2]==255)) ++first;
    while(last>first+3 && !(data[last-2]==255 && data[last-1]==217)) --last;
    if (last<=first+3) return {};
    return {data.data()+first,last-first};
}
bool fileHandle(uint32_t id) {return id && id<0xffff0000u;}
struct Photo {
    string name;
    uint32_t size=0;
    uint32_t card=0;
    uint16_t format=0,protection=0;
    Bytes identity;
    string kind() const {
        auto i=name.find_last_of('.');
        if (name.empty()) return {};
        auto suffix=i==string::npos || !i ? string{} : upper(name.substr(i+1));
        static const std::unordered_set<string> movie{
            "MOV","MP4","M4V","AVI","MPG","MPEG","MTS","M2TS","MKV","MXF","WMV","ASF","3GP","NEV"};
        if ((format>=0x300A && format<=0x300C) || (format>=0xB980 && format<=0xB984)
                || movie.count(suffix)) return "video";
        if (suffix=="NEF" || suffix=="NRW" || suffix=="DNG") return "raw";
        if (suffix=="JPG" || suffix=="JPEG") return "jpg";
        if (suffix=="HIF" || suffix=="HEIF" || suffix=="HEIC") return "other";
        return {};
    }
    bool supported() const {
        auto k=kind();
        return !k.empty() && k!="video";
    }
    bool canErase() const {
        return supported() && !protection && size && size!=All && card!=All && (card&0xffff)
            && !identity.empty() && (format==0x3000 || (format&0xff00)==0x3800 || format==0xB101);
    }
};

// PTP scalar formats accepted by the stills controls. Never derive a writable
// property code, data type or byte count from a UI string.
enum class Scalar : uint16_t { U8=2,I16=3,U16=4,U32=6 };
struct Field { uint16_t code; Scalar type; };
struct Setting {
    const char *key;
    const char *label;
    Field main,alternate{};
};
constexpr Field modeField{0x500E,Scalar::U16}, batteryField{0x5001,Scalar::U8},
                framesField{0xD1F1,Scalar::U32}, previewField{0xD1AC,Scalar::U8};
constexpr Setting settings[]={
    {"iso","ISO",{0x500F,Scalar::U16},{0xD0B4,Scalar::U32}},
    {"wb","白平衡",{0x5005,Scalar::U16}},
    {"ev","曝光补偿",{0x5010,Scalar::I16}},
    {"av","光圈",{0x5007,Scalar::U16}},
    {"tv","快门",{0xD100,Scalar::U32},{0x500D,Scalar::U32}}
};
struct Description {
    Field field;
    int64_t value;
    std::vector<int64_t> choices;
};
using Property=std::optional<Description>;
int64_t scalar(Cursor &c,Scalar type) {
    switch (type) {
        case Scalar::U8: return *c.take(1);
        case Scalar::U16: return u16(c.take(2));
        case Scalar::U32: return c.number();
        case Scalar::I16: {
            const int v=u16(c.take(2));
            return v>=32768 ? v-65536:v;
        }
    }
    throw Broken("相机参数类型无效");
}
Property parseDescription(Field f,const Bytes &data,bool canSet) {
    try {
        Cursor c{data};
        if (u16(c.take(2))!=f.code || u16(c.take(2))!=uint16_t(f.type)) return {};
        const bool writable=*c.take(1)==1 && canSet;
        scalar(c,f.type); // Factory default.
        Description d{f,scalar(c,f.type),{}};
        if (!writable) return d;
        const uint8_t form=*c.take(1);
        if (form==2) {
            auto n=u16(c.take(2));
            if (n>512) return d;
            for (int i=0;i<n;++i) d.choices.push_back(scalar(c,f.type));
        } else if (form==1) {
            const auto lo=scalar(c,f.type),hi=scalar(c,f.type),step=scalar(c,f.type);
            if (step<=0 || hi<lo || (hi-lo)%step || (hi-lo)/step>=512) return d;
            for (auto value=lo;value<=hi;value+=step) d.choices.push_back(value);
        }
        // A malformed descriptor cannot authorize a write.
        if (c.offset!=data.size()) d.choices.clear();
        return d;
    } catch (const Broken &) {
        // The transaction itself is complete. Skip only this property.
        return {};
    }
}
string number(int64_t value,int64_t scale) {
    string out=value<0 ? "-":"";
    value=std::abs(value);
    out+=std::to_string(value/scale);
    if (value%scale) {
        out+="."+std::to_string(scale+value%scale).substr(1);
        while (out.back()=='0') out.pop_back();
    }
    return out;
}
string modeName(int mode) {
    switch (mode) {
        case 1:return "M"; case 2:return "P"; case 3:return "A"; case 4:return "S";
        case 0x8010:return "AUTO";
        case 0x8050:return "U1"; case 0x8051:return "U2"; case 0x8052:return "U3";
        default:return "";
    }
}
string title(Field f,int64_t v) {
    switch (f.code) {
        case 0x5005:
            switch (v) {
                case 1:return "手动"; case 2:return "自动"; case 3:return "一键自动";
                case 4:return "晴天"; case 5:return "荧光灯"; case 6:return "白炽灯";
                case 7:return "闪光灯"; case 0x8010:return "阴天"; case 0x8011:return "阴影";
                case 0x8012:return "色温"; case 0x8013:return "预设手动"; case 0x8014:return "关闭";
                case 0x8015:return "闪光灯模式"; case 0x8016:return "自然光自动";
                default:return "WB "+std::to_string(v);
            }
        case 0x5010:return (v>0 ? "+":"")+number(v,1000)+" EV";
        case 0x5007:return v>0 && v<65535 ? "f/"+number(v,100):"—";
        case 0x500F:case 0xD0B4:
            if ((f.code==0x500F && v==65535) || v==All) return "自动";
            return v>0 ? std::to_string(v):"—";
        case 0xD100:case 0x500D:
            if (v==All) return "B 门";
            if (v==All-2) return "T 门";
            if (v==All-1) return "X 同步";
            if (v==0) return "—";
            if (f.code==0xD100) {
                const auto top=v>>16,bot=v&65535;
                if (!top || !bot) return "—";
                if (bot==1) return std::to_string(top)+" s";
                return std::to_string(top)+"/"+std::to_string(bot);
            }
            if (v<10000 && 10000%v==0) return "1/"+std::to_string(10000/v);
            return number(v,10000)+" s";
        default:return std::to_string(v);
    }
}

class Session {
    std::atomic<bool> cancelled{false},stopEvents{false},captured{false};
    std::thread events;
    Socket command{cancelled},event{cancelled};
    std::array<uint8_t,16> uuid{};
    std::unordered_set<uint16_t> operations,properties;
    std::vector<uint32_t> handles;
    std::unordered_map<uint32_t,Photo> displayed;
    string albumFilter;
    std::atomic<uint64_t> cardChanges{0};
    std::atomic<uint32_t> latestAdded{0};
    Bytes frameBuffer,coverBuffer;
    bool triedInitialCover=false;
    uint64_t pageVersion=0;
    uint32_t seq=0;
    bool open=false,remote=false,resumeAfterCapture=false;
    bool vendorFieldsRead=false;
    // Only manage changes belonging to this PTP session. Once the body or
    // another client has selected a different size, leave that choice alone.
    int initialSize=0,expectedSize=0;
    bool sizeOverridden=false;
    bool supports(uint16_t op) const {return operations.count(op)!=0;}
    void pump() noexcept {
        // Event notifications and keepalives must be drained even while
        // command processing is idle or transferring a large original.
        try {
            while(!stopEvents) {
                event.wait(POLLIN,Clock::now()+std::chrono::hours(24));
                auto until=Clock::now()+12s;
                auto p=event.header(until,true);
                check(p.length<=4096);
                auto data=event.read(p.length,until);
                if (p.type==8 && data.size()>=6) {
                    auto kind=u16(data.data());
                    if (kind==0x4002 && data.size()>=10) {
                        const auto id=u32(data.data()+6);
                        latestAdded=fileHandle(id) ? id:0;
                    } else if ((kind>=0x4003 && kind<=0x4005) || kind==0x400B) {
                        latestAdded=0;
                    }
                    if (kind==0x4002 || kind==0x400D) captured=true;
                    if ((kind>=0x4002 && kind<=0x4005) || kind==0x4007 || kind==0x400B || kind==0x400C)
                        ++cardChanges;
                }
            }
        } catch (...) { ++cardChanges; }
    }
    // Serialize command transactions. A malformed packet or partial write
    // invalidates the whole channel. A camera status code does not.
    Reply call(uint16_t op,std::initializer_list<uint32_t> args={}, size_t bound=0,
               Output *to=nullptr,std::chrono::seconds timeout=12s,const Bytes *outgoing=nullptr) {
        check(command.fd>=0,"请重新连接相机");
        const uint32_t tx=seq++;
        auto until=Clock::now()+timeout;
        Bytes request;
        put32(request,outgoing ? 2:bound ? 3:1);
        put16(request,op);
        put32(request,tx);
        for (auto p:args) put32(request,p);
        command.sendPacket(6,request,until);
        if (outgoing) {
            Bytes start,end;
            put32(start,tx); put32(start,uint32_t(outgoing->size())); put32(start,0);
            command.sendPacket(9,start,until);
            put32(end,tx);
            end.insert(end.end(),outgoing->begin(),outgoing->end());
            command.sendPacket(12,end,until);
        }
        Reply answer;
        const bool frameRequest=op==0x9428 || op==0x9203;
        if (frameRequest) {
            answer.data.swap(frameBuffer);
            answer.data.clear();
        }
        bool started=false,ended=false;
        size_t received=0;
        uint64_t declared=0;
        for (;;) {
            auto h=command.header(until);
            if (h.type==7) {
                check(h.length>=6 && h.length<=26);
                const auto control=command.read(h.length,until);
                check(u32(control.data()+2)==tx);
                answer.code=u16(control.data());
                if (h.length>=10) answer.param=u32(control.data()+6);
                if (answer.code==OK && started)
                    check((declared==UINT64_MAX && ended) || received==declared);
                return answer;
            }
            if (h.type==9) {
                check(bound && !started && h.length==12);
                auto start=command.read(12,until);
                check(u32(start.data())==tx);
                declared=u32(start.data()+4) | uint64_t(u32(start.data()+8))<<32;
                check(declared<=bound || declared==UINT64_MAX,"相机返回的文件过大");
                if (frameRequest && declared!=UINT64_MAX) answer.data.reserve(size_t(declared));
                started=true;
                continue;
            }
            check((h.type==10 || h.type==12) && started && !ended && h.length>=4);
            check(u32(command.read(4,until).data())==tx);
            size_t remaining=h.length-4;
            check(remaining<=bound-received && received+remaining<=declared);
            received+=remaining;
            if (to) {
                std::array<uint8_t,65536> buf;
                while (remaining) {
                    const size_t n=std::min(remaining,buf.size());
                    command.transfer(buf.data(),n,false,until);
                    to->writeAll(buf.data(),n);
                    downloaded=to->written;
                    remaining-=n;
                }
            } else {
                answer.data.resize(received);
                if (remaining) command.transfer(answer.data.data()+received-remaining,remaining,false,until);
            }
            ended=h.type==12;
        }
    }
    Reply readOp(uint16_t op,std::initializer_list<uint32_t> args={},size_t limit=MiB) {
        for (int i=0;;++i) {
            auto r=call(op,args,limit);
            if(r.code!=Busy || i>=8) return r;
            std::this_thread::sleep_for(100ms);
        }
    }
    void ready(int polls) {
        if (!supports(0x90C8)) return;
        for (int i=0;i<polls;++i) {
            auto r=call(0x90C8);
            if (r.code==Unsupported) {operations.erase(0x90C8);return;}
            if (r.code!=Busy) {success(r.code);return;}
            std::this_thread::sleep_for(80ms);
        }
        success(Busy);
    }

    void deviceInfo() {
        auto r=readOp(0x1001);
        success(r.code);
        Cursor c{r.data};
        c.take(2);
        const auto vendor=c.number();
        c.take(2); c.name(); c.take(2);
        c.codes(&operations); c.codes(); c.codes(&properties); c.codes(); c.codes();
        const auto maker=upper(c.name());
        auto model=c.name();
        check(vendor==10 || maker.find("NIKON")!=string::npos || upper(model).find("NIKON")!=string::npos,
              "连接的设备不是尼康相机，请检查 Wi-Fi");
        result=model.empty() ? "Nikon":model;
    }
    void refresh() {
        handles.clear();
        std::vector<uint32_t> cards;
        if (supports(0x9209) || supports(0x1004)) {
            auto r=readOp(supports(0x9209) ? 0x9209:0x1004);
            if (r.code==Unsupported && supports(0x1004)) r=readOp(0x1004);
            if (r.code==OK) cards=Cursor{r.data}.ids(128);
            else if (r.code!=Unsupported) success(r.code);
        }
        // Some bodies return slot placeholders in GetStorageIDs.
        cards.erase(std::remove_if(cards.begin(),cards.end(),[](uint32_t id){
            return (id&65535u)==0;
        }),cards.end());
        if (cards.empty()) cards.push_back(All);
        auto fetch=[this](uint32_t card) {
            auto r=readOp(0x1007,{card,0,0},8*MiB);
            if (r.code==0x2008 || r.code==0x2013 || r.code==0x201D) return false;
            success(r.code);
            constexpr size_t max=1000000;
            auto ids=Cursor{r.data}.ids(max-handles.size());
            handles.insert(handles.end(),ids.begin(),ids.end());
            return true;
        };
        bool found=false;
        for (auto id:cards) if (fetch(id)) found=true;
        if (!found && cards.front()!=All) found=fetch(All);
        require(found,"未找到可读取的存储卡，请检查相机双卡槽");
        // Nikon DCF handles typically increase per card. New photos enter
        // on refresh; opaque page offsets remain stable until then.
        std::sort(handles.begin(),handles.end(),std::greater<uint32_t>());
        handles.erase(std::unique(handles.begin(),handles.end()),handles.end());
    }
    Photo info(uint32_t id,bool skipMissing=false,bool once=false) {
        require(fileHandle(id),"相机文件编号无效");
        auto r=once ? call(0x1008,{id},MiB):readOp(0x1008,{id});
        if (skipMissing && (r.code==0x2009 || r.code==0x2015)) return {};
        success(r.code);
        return decodeInfo(std::move(r.data));
    }
    static Photo decodeInfo(Bytes data) {
        Cursor c{data};
        const auto *header=c.take(52);
        if (u16(header+4)==0x3001 || u16(header+42)!=0) return {};
        Photo media{c.name(),u32(header+8),u32(header),u16(header+4),u16(header+6),{}};
        if (data.size()<=8192) media.identity=std::move(data);
        return media;
    }
    bool cardAllowsErase(uint32_t card) {
        if (!supports(0x1005)) return true;
        auto r=call(0x1005,{card},MiB);
        if (r.code!=OK || r.data.size()<6) return false;
        auto access=u16(r.data.data()+4);
        return access==0 || access==2;
    }
    void requireSession() {
        require(open,"请先连接尼康相机");
    }
    void discoverProperties() {
        if (vendorFieldsRead || !supports(0x9439)) return;
        auto r=readOp(0x9439,{0x0D});
        if (r.code==OK && r.data.size()>=4) {
            // Nikon vendor list entries are 32 bits. Extended 0x0001xxxx
            // properties use other operations and must never be truncated.
            Cursor c{r.data};
            auto n=c.number();
            if (n<=65536 && size_t(n)*4+4==r.data.size()) {
                while (n--) {
                    auto prop=c.number();
                    if (prop<=0xffff) properties.insert(uint16_t(prop));
                }
            }
        }
        vendorFieldsRead=r.code!=Busy;
    }
    Property readField(Field field,bool allowWrite=false) {
        if (!field.code || !properties.count(field.code)) return {};
        if (supports(0x1014)) {
            auto r=readOp(0x1014,{field.code});
            if (r.code==OK) {
                auto desc=parseDescription(field,r.data,allowWrite && supports(0x1016));
                if (desc) return desc;
            }
        }
        if (supports(0x1015)) {
            auto r=readOp(0x1015,{field.code});
            const size_t width=field.type==Scalar::U8 ? 1:field.type==Scalar::U32 ? 4:2;
            if (r.code==OK && r.data.size()==width) {
                Cursor c{r.data};
                return Description{field,scalar(c,field.type),{}};
            }
        }
        return {};
    }
    int shootingMode() {
        auto mode=readField(modeField);
        return mode ? int(mode->value):-1;
    }
    Property control(const Setting &setting,int mode) {
        // In P/A/S the camera determines one or both exposure variables,
        // even on firmware that advertises a writable descriptor throughout.
        const bool standard=(mode>=1 && mode<=4) || mode==0x8010;
        bool writable=true;
        if (standard && setting.main.code==0x5007) writable=mode==1 || mode==3;
        if (standard && setting.main.code==0xD100) writable=mode==1 || mode==4;
        auto d=readField(setting.main,writable);
        if ((!d || d->choices.empty()) && setting.alternate.code) {
            auto other=readField(setting.alternate,writable);
            if (other && (!d || !other->choices.empty())) d=std::move(other);
        }
        if (d) {
            // Time and Bulb require separate release protocols. Never offer
            // them on a single-shot shutter, even if present in the enum.
            auto &choices=d->choices;
            choices.erase(std::remove_if(choices.begin(),choices.end(),[&](int64_t v){
                return (setting.main.code==0xD100 && v>=All-2) || title(d->field,v)=="—";
            }),choices.end());
            if (choices.size()==1 && choices.front()==d->value) choices.clear();
        }
        return d;
    }
    void checkLiveView() {
        if (!properties.count(0xD1A4) || !supports(0x1015)) return;
        for (int i=0;i<20;++i) {
            auto r=readOp(0x1015,{0xD1A4});
            if (r.code!=OK || r.data.size()<4) return;
            const auto reason=u32(r.data.data());
            if (!reason) return;
            if (reason==(1u<<15)) {std::this_thread::sleep_for(100ms);continue;}
            require(!(reason&(1u<<8)),"相机电量过低，无法开启取景");
            require(!(reason&(1u<<17)),"相机温度过高，无法开启取景");
            require(!(reason&(1u<<24)),"请先伸展镜头");
            require(!(reason&0x1C4000u),"请检查相机存储卡");
            throw std::runtime_error("机身当前禁止取景，请检查拍摄模式及机身提示");
        }
        success(Busy);
    }
    static void checkSessionStatus(uint16_t code) {
        check(code!=0x2003 && code!=0x2004,"尼康会话已失效，请重新连接");
    }
    Reply readPreview(uint16_t op) {
        // Only read operations can be retried here. After stopping live view
        // or applying a size, the body may briefly report DeviceBusy.
        for (int attempt=0;;++attempt) {
            auto r=call(op,{previewField.code},MiB,nullptr,3s);
            checkSessionStatus(r.code);
            if (r.code!=Busy || attempt>=2) return r;
            std::this_thread::sleep_for(attempt ? 40ms:20ms);
        }
    }
    Property previewDescriptor() {
        if (!supports(0x1014)) return {};
        auto r=readPreview(0x1014);
        if (r.code!=OK) return {};
        // A UINT8 descriptor has form flag at byte 7. A range alone cannot
        // authorize a preview mode. Require the body's explicit enumeration.
        const bool enumerated=r.data.size()>=10 && r.data[7]==2;
        return parseDescription(previewField,r.data,enumerated && supports(0x1016));
    }
    int readPreviewSize() {
        if (supports(0x1015)) {
            auto r=readPreview(0x1015);
            if (r.code==OK && r.data.size()==1) return r.data.front();
        }
        auto d=previewDescriptor();
        return d ? int(d->value):0;
    }
    bool observeSize(int current) {
        if (current<1 || current>3) return false;
        if (!initialSize) initialSize=expectedSize=current;
        if (current!=expectedSize) sizeOverridden=true;
        return true;
    }
    bool maySetSize(const Description &d,int target) {
        if (!observeSize(int(d.value)) || sizeOverridden) return false;
        auto allowed=[&](int value) {
            return std::find(d.choices.begin(),d.choices.end(),value)!=d.choices.end();
        };
        return allowed(expectedSize) && allowed(target) && allowed(initialSize);
    }
    int writePreviewSize(int target) {
        const Bytes data{uint8_t(target)};
        auto r=call(0x1016,{previewField.code},0,nullptr,3s,&data);
        checkSessionStatus(r.code);
        if (r.code!=OK) return 0;
        const int actual=readPreviewSize();
        if (actual!=target) {
            observeSize(actual);
            return 0;
        }
        expectedSize=actual;
        return actual;
    }
    bool stopPreview(std::chrono::seconds timeout) {
        const auto code=call(0x9202,{},0,nullptr,timeout).code;
        checkSessionStatus(code);
        if (code!=OK && code!=NotLive) return false;
        streaming=false;
        return true;
    }
    void restorePreview() {
        if (sizeOverridden || initialSize==expectedSize) return;
        auto d=previewDescriptor();
        if (d && maySetSize(*d,initialSize)) writePreviewSize(initialSize);
    }
public:
    string error,result;
    std::atomic<int64_t> downloaded{0};
    bool streaming=false;

    Session() {
        arc4random_buf(uuid.data(),uuid.size());
        uuid[6]=(uuid[6]&15)|0x40; uuid[8]=(uuid[8]&63)|0x80;
    }
    void identify(const char *id) {
        require(!open && id,"请在连接前指定客户端 UUID");
        int n=0;
        std::array<uint8_t,16> value{};
        for (;*id;++id) {
            char c=*id;
            if(c=='-') continue;
            if(c>='A' && c<='F') c+=32;
            int digit=(c>='0' && c<='9') ? c-'0':(c>='a' && c<='f' ? c-'a'+10:-1);
            require(digit>=0 && n<32,"客户端 UUID 格式错误");
            value[n/2]=uint8_t(value[n/2]*16+digit);
            ++n;
        }
        require(n==32,"客户端 UUID 长度错误");
        uuid=value;
    }
    void connectTo(const char *host,uint16_t port,uint64_t network) {
        require(command.fd<0,"已有相机连接");
        sockaddr_in address{};
        address.sin_family=AF_INET;
        address.sin_port=htons(port);
        require(host && port && inet_pton(AF_INET,host,&address.sin_addr)==1,"请输入相机的局域网 IPv4 地址");
        uint32_t ip=ntohl(address.sin_addr.s_addr);
        bool local=ip>>24==10 || ip>>16==0xc0a8 || ip>>20==0xac1 || ip>>16==0xa9fe;
#ifdef ICYAN_CAMERA_TEST
        local=local || ip==0x7f000001;
#endif
        require(local && (ip&255)!=255 && (ip&255)!=0,"请使用相机的本地网络地址");
        try {
            command.dial(address,network);
            Bytes hello(uuid.begin(),uuid.end());
            for (char c:"iCyan Film") put16(hello,uint16_t(c));
            put32(hello,0x10000);
            auto init=command.init(1,hello);
            check(init.size()>=4);
            event.dial(address,network);
            event.init(3,Bytes(init.begin(),init.begin()+4));
            stopEvents=false;
            events=std::thread([this]{pump();});
            seq=0;
            success(call(0x1002,{1}).code);
            open=true;
            deviceInfo();
            if (supports(0x9435)) {
                auto r=call(0x9435,{1});
                if (r.code==OK) {
                    remote=true;
                    deviceInfo();
                } else if (r.code!=Unsupported) success(r.code);
            }
            if (supports(0x9439)) {
                auto vendor=readOp(0x9439,{9});
                if (vendor.code==OK && vendor.data.size()>=4) {
                    for (auto op:Cursor{vendor.data}.ids(65536))
                        if (op>=0x9000 && op<=0x9fff) operations.insert(uint16_t(op));
                }
            }
        } catch (...) {
            disconnect(false);
            throw;
        }
    }
    void list(int offset,int limit,const char *filter) {
        requireSession();
        displayed.clear();
        const string type=filter ? filter:"";
        require(type=="all" || type=="jpg" || type=="raw" || type=="video","不支持该照片筛选类型");
        require(offset>=0 && limit>0 && limit<=256,"无效的分页范围");
        pageVersion=cardChanges.load();
        if (!offset) {
            albumFilter.clear();
            refresh();
            albumFilter=type;
        }
        size_t i=size_t(offset);
        require(type==albumFilter && i<=handles.size(),"请刷新相机相册");
        decltype(displayed) page;
        std::unordered_map<uint32_t,bool> writable;
        auto items=nlohmann::json::array();
        while (i<handles.size()) {
            auto id=handles[i++];
            if (!fileHandle(id)) continue;
            auto photo=info(id,true);
            auto kind=photo.kind();
            if (kind.empty() || (type!="all" && type!=kind)) continue;
            if (!limit) { --i; break; }
            bool can=supports(0x100B) && !streaming && photo.canErase();
            if (can) {
                if (!writable.count(photo.card)) writable.emplace(photo.card,cardAllowsErase(photo.card));
                can=writable.at(photo.card);
            }
            items.push_back({{"id",id},{"name",photo.name},{"size",photo.size},{"kind",kind},{"deletable",can}});
            if (can) page.emplace(id,std::move(photo));
            --limit;
        }
        result=nlohmann::json{{"next",i<handles.size() ? int(i):-1},{"items",std::move(items)}}.dump();
        displayed.swap(page);
    }
    void deletePhoto(uint32_t id) {
        requireSession();
        require(fileHandle(id),"禁止删除特殊文件编号");
        require(supports(0x100B),"机身未开放删除功能");
        require(!streaming,"请先退出实时取景");
        auto entry=displayed.find(id);
        require(entry!=displayed.end(),"只能删除当前页未受保护、可写的静态照片，请刷新相册");
        auto prior=std::move(entry->second);
        displayed.clear();
        albumFilter.clear();
        require(pageVersion==cardChanges.load(),"存储卡内容已变动，请刷新相册");
        require(cardAllowsErase(prior.card),"存储卡不可写，无法删除");
        auto current=info(id,false,true);
        require(current.canErase() && prior.identity==current.identity && pageVersion==cardChanges.load(),
                "照片或保护状态已变化，已取消删除，请刷新相册");
        // A timed-out deletion may have succeeded. Never use readOp here.
        try {
            const auto code=call(0x100B,{id,0}).code;
            require(code!=0x200F,"机身拒绝删除，请检查相机权限和保护设置");
            success(code);
        } catch (const Broken &) {
            throw Broken("未收到完整删除回执，请先检查机身并刷新相册，勿重复删除");
        }
        // Confirm on the object's card, not in our stale album cache. Inspect
        // the packed handles in place, without a second index or per-file RPCs.
        constexpr auto unknown="删除结果未确认，请先在机身核对并刷新相册，勿重复删除";
        try {
            auto r=call(0x1007,{prior.card,0,0},8*MiB,nullptr,30s);
            require(r.code==OK && r.data.size()>=4,unknown);
            const uint32_t count=u32(r.data.data());
            require(r.data.size()==4+uint64_t(count)*4,unknown);
            for (size_t i=4;i<r.data.size();i+=4)
                require(u32(r.data.data()+i)!=id,unknown);
        } catch (const Broken &) {
            throw Broken(unknown);
        }
    }
    void controls(const Setting *verify=nullptr,int64_t target=0) {
        requireSession();
        discoverProperties();
        const auto mode=shootingMode();
        const auto power=readField(batteryField);
        const auto left=readField(framesField);
        bool confirmed=!verify;
        using Json=nlohmann::json;
        Json fields=Json::array();
        for (const auto &setting:settings) {
            auto d=control(setting,mode);
            if (!d) continue;
            if (&setting==verify && d->value==target) confirmed=true;
            Json choices=Json::array();
            for (auto value:d->choices)
                choices.push_back({{"id",std::to_string(value)},{"title",title(d->field,value)}});
            fields.push_back({{"key",setting.key},{"label",setting.label},
                {"value",std::to_string(d->value)},{"title",title(d->field,d->value)},{"choices",std::move(choices)}});
        }
        require(confirmed,"机身未确认所选档位，请刷新参数并检查拍摄模式");
        result=Json{{"mode",modeName(mode)},
                    {"battery",power && power->value<=100 ? std::to_string(power->value)+"%":""},
                    {"remaining",left && left->value!=All ? left->value:-1},
                    {"focus",false},{"controls",std::move(fields)}}.dump();
    }
    void setControl(const char *key,const char *value) {
        requireSession();
        require(key && value && *value,"请选择要调节的相机参数");
        const auto setting=std::find_if(std::begin(settings),std::end(settings),[&](const Setting &s){
            return !std::strcmp(key,s.key);
        });
        require(setting!=std::end(settings),"不支持此尼康参数");
        discoverProperties();
        // Re-read after any physical mode dial or lens change. The supplied
        // string is only an identifier; the payload comes from the body.
        auto d=control(*setting,shootingMode());
        require(d && !d->choices.empty(),"当前拍摄模式下此参数只读，请检查机身模式和镜头");
        const auto match=std::find_if(d->choices.begin(),d->choices.end(),[&](int64_t v){
            return std::to_string(v)==value;
        });
        require(match!=d->choices.end(),"机身未提供该档位，请刷新参数");
        if (*match!=d->value) {
            Bytes payload;
            if (d->field.type==Scalar::U32) put32(payload,uint32_t(*match));
            else put16(payload,uint16_t(*match));
            success(call(0x1016,{d->field.code},0,nullptr,12s,&payload).code);
            ready(15);
        }
        controls(setting,*match);
    }
    void thumb(uint32_t id,const char *file) {
        requireSession();
        auto r=readOp(0x100A,{id},8*MiB);
        if ((r.code==Unsupported || r.code==0x2010) && supports(0x90C4))
            r=readOp(0x90C4,{id},8*MiB);
        success(r.code);
        jpeg(r.data).save(file);
    }
    Jpeg latestThumb() {
        requireSession();
        if (!supports(0x100A) && !supports(0x90C4)) return {};
        // Keep this optional preview off the album machinery: no sort, no
        // page mutation, no storage checks, no retries on a busy camera.
        const auto budget=Clock::now()+250ms;
        uint32_t id=latestAdded.load();
        if (!id) {
            if (triedInitialCover || !supports(0x1007) || !supports(0x1008)) return {};
            triedInitialCover=true;
            // All storage slots in one request. Some bodies reject this
            // variation; leave the placeholder instead of probing each card.
            auto r=call(0x1007,{All,0,0},8*MiB,nullptr,3s);
            if (r.code!=OK || r.data.size()<4 || Clock::now()>=budget) return {};
            const auto count=u32(r.data.data());
            if (count>1000000 || r.data.size()!=4+uint64_t(count)*4) return {};
            std::array<uint32_t,2> candidates{};
            for (size_t i=4;i<r.data.size();i+=4) {
                auto handle=u32(r.data.data()+i);
                if (!fileHandle(handle)) continue;
                if (handle>candidates[0]) candidates={handle,candidates[0]};
                else if (handle<candidates[0] && handle>candidates[1]) candidates[1]=handle;
            }
            for (auto candidate:candidates) {
                if (!candidate || Clock::now()>=budget) break;
                auto media=call(0x1008,{candidate},MiB,nullptr,3s);
                if (media.code==Busy) return {};
                if (media.code==OK && decodeInfo(std::move(media.data)).supported()) {
                    id=candidate;
                    break;
                }
            }
            if (auto added=latestAdded.load()) id=added;
        }
        if (!fileHandle(id) || Clock::now()>=budget) return {};
        Reply r;
        if (supports(0x100A)) r=call(0x100A,{id},8*MiB,nullptr,3s);
        if ((!supports(0x100A) || r.code==Unsupported || r.code==0x2010) &&
                supports(0x90C4) && Clock::now()<budget)
            r=call(0x90C4,{id},8*MiB,nullptr,3s);
        if (r.code!=OK) return {};
        coverBuffer=std::move(r.data);
        return jpeg(coverBuffer);
    }
    void download(uint32_t id,const char *file) {
        requireSession();
        downloaded=0;
        const Photo media=info(id);
        require(media.supported(),"仅可下载相机照片");
        require(media.size<=MaxPhoto,"原片超过 512 MB");
        Output out(file);
        // Bounded partial reads give the body a transaction boundary every MiB.
        bool parts=media.size && supports(0x101B);
        while (parts && out.written<media.size) {
            auto offset=uint32_t(out.written);
            uint32_t want=std::min<uint32_t>(MiB,media.size-offset);
            auto r=call(0x101B,{id,offset,want},want,&out,30s);
            if (!out.written && (r.code==Unsupported || r.code==0x2006 || r.code==0x201D)) {
                parts=false;
                break;
            }
            success(r.code);
            require(out.written>offset && (!r.param || r.param==out.written-offset),
                    "原片分段传输不完整，请重试");
        }
        if (!parts) success(call(0x1009,{id},media.size ? media.size:MaxPhoto,&out,600s).code);
        require(!media.size || media.size==out.written,"原片传输不完整，请重试");
        require(out.photoHeader(),"相机返回的原片格式无效");
        check(!cancelled,"已取消下载");
        out.publish();
    }
    void keepalive() {
        requireSession();
        // Battery reads are session-bound, tiny and independent of card
        // contents. Busy still proves that this transaction was answered.
        if (supports(0x1015) && properties.count(batteryField.code)) {
            auto r=call(0x1015,{batteryField.code},MiB,nullptr,3s);
            checkSessionStatus(r.code);
            if (r.code==OK || r.code==Busy) return;
        }
        if (supports(0x90C8)) {
            const auto code=call(0x90C8,{},0,nullptr,3s).code;
            checkSessionStatus(code);
            if (code==OK || code==Busy) return;
        }
        // Legacy bodies can omit both operations. Don't rebuild capabilities.
        const auto r=call(0x1001,{},MiB,nullptr,3s);
        check(r.code==Busy || (r.code==OK && r.data.size()>=8),"相机会话没有响应，请重新连接");
    }
    int previewSize(int wanted) {
        requireSession();
        if (wanted<0 || wanted>4) return 0;
        discoverProperties();
        if (!properties.count(previewField.code)) return 0;
        if (!wanted) {
            const auto current=readPreviewSize();
            return observeSize(current) ? current:0;
        }
        if (sizeOverridden || !supports(0x1016)) return 0;
        auto d=previewDescriptor();
        if (!d || !observeSize(int(d->value))) return 0;
        const int target=wanted==4 ? initialSize:wanted;
        if (!maySetSize(*d,target)) return 0;
        if (target==expectedSize) return target;
        if (!streaming) return writePreviewSize(target);
        // Some bodies latch the setting at StartLiveView. Never call the
        // public stop operation here: it would prematurely restore the size.
        if (resumeAfterCapture || !stopPreview(3s)) return 0;
        d=previewDescriptor();
        const int size=d && maySetSize(*d,target) ? writePreviewSize(target):0;
        live(true);
        return size;
    }
    void live(bool start) {
        requireSession();
        if (start && streaming) return;
        resumeAfterCapture=false;
        if (!start) {
            if (streaming) {
                displayed.clear();
                require(stopPreview(12s),"机身暂时无法停止取景");
            }
            restorePreview();
            return;
        }
        displayed.clear();
        require(supports(0x9201) && supports(0x9202) && (supports(0x9203) || supports(0x9428)),
                "此连接未提供实时取景，请检查相机 Wi-Fi 模式");
        checkLiveView();
        success(call(0x9201).code);
        streaming=true;
        ready(30);
    }
    Jpeg frame() {
        requireSession();
        require(streaming,"请先开启实时取景");
        // A transient busy reply often clears within one sensor interval.
        // Bound requests while retaining the previous ~1.4 s busy allowance.
        constexpr std::array<std::chrono::milliseconds,4> initial{12ms,20ms,35ms,55ms};
        for (int attempt=0;attempt<22;++attempt) {
            uint16_t op=supports(0x9428) ? 0x9428:0x9203;
            auto r=call(op,{},16*MiB);
            frameBuffer.swap(r.data);
            if (r.code==Unsupported && op==0x9428 && supports(0x9203)) {
                operations.erase(op);
                continue;
            }
            if (r.code==Busy || (r.code==NotLive && attempt<5)) {
                auto delay=r.code==Busy && size_t(attempt)<initial.size() ? initial[attempt]:70ms;
                std::this_thread::sleep_for(delay);
                continue;
            }
            if (r.code==NotLive) {
                streaming=false;
                if (resumeAfterCapture) {
                    // Some bodies exit live view after a still. Restart the
                    // viewfinder once, never the shutter.
                    live(true);
                    continue;
                }
            }
            success(r.code);
            resumeAfterCapture=false;
            auto image=jpeg(frameBuffer);
            require(image.length,"机身没有返回完整的 JPEG 画面");
            return image;
        }
        success(Busy);
        return {};
    }
    void capture() {
        requireSession();
        displayed.clear();
        require(supports(0x9207)||supports(0x100E),"相机未开放遥控拍摄");
        ready(20);
        captured=false;
        // One shutter command per user gesture, never retry when outcome is unknown.
        // Destination 0 = card; AF before release. No persistent camera setting changes.
        try {
            const auto r=supports(0x9207) ? call(0x9207,{0xfffffffe,0}):call(0x100E,{0,0});
            success(r.code);
        } catch (const Broken &) {
            throw Broken("未收到完整的快门响应，请先在机身确认拍摄结果，再重新连接");
        }
        resumeAfterCapture=streaming;
        try {
            std::this_thread::sleep_for(150ms);
            ready(80);
            for (int i=0;!captured && i<10;++i) {
                check(!cancelled,"已取消");
                std::this_thread::sleep_for(50ms);
            }
        } catch (const Broken &) {throw;}
          catch (const std::runtime_error &) {
            throw std::runtime_error("快门已触发，请在机身确认写卡后刷新相册");
        }
    }
    void cancel() {cancelled=true;}
    void disconnect(bool graceful) noexcept {
        if (open && graceful && !cancelled) {
            try {
                if (streaming) stopPreview(1s);
                if (!streaming) restorePreview();
                if (remote) call(0x9435,{0},0,nullptr,1s);
                call(0x1003,{},0,nullptr,1s);
            } catch (...) {}
        }
        stopEvents=true;
        if(event.fd>=0) shutdown(event.fd,SHUT_RDWR);
        if(events.joinable()) events.join();
        command.reset();event.reset();
        open=streaming=remote=resumeAfterCapture=false;
        initialSize=expectedSize=0;sizeOverridden=false;
        vendorFieldsRead=false;
        operations.clear();properties.clear();handles.clear();
        displayed.clear();albumFilter.clear();
        latestAdded=0;triedInitialCover=false;frameBuffer.clear();coverBuffer.clear();
    }
    ~Session() {disconnect(true);}
};

Session *session(void *ctx) {return static_cast<Session*>(ctx);}
template<typename Body> int run(void *ctx,Body body) noexcept {
    if (!ctx) return -1;
    Session &s=*session(ctx);
    s.error.clear();
    s.result.clear();
    try {body(s);return 0;}
    catch (const Broken &e) {s.disconnect(false);s.error=e.what();}
    catch (const std::exception &e) {s.error=e.what();}
    catch (...) {s.disconnect(false);s.error="相机操作失败，请重新连接";}
    return -1;
}
int borrow(void *ctx,const uint8_t **bytes,size_t *length,Jpeg (Session::*read)()) {
    if (bytes) *bytes=nullptr;
    if (length) *length=0;
    return run(ctx,[&](Session &s) {
        require(bytes && length,"未指定图像接收缓冲区");
        auto image=(s.*read)();
        *bytes=image.bytes;
        *length=image.length;
    });
}
} // namespace

extern "C" {
void *nk_create() {try {return new Session();} catch (...) {return nullptr;}}
void nk_destroy(void *ctx) {delete session(ctx);}
void nk_cancel(void *ctx) {if (ctx) session(ctx)->cancel();}
int nk_set_id(void *ctx,const char *id) {return run(ctx,[&](Session &s){s.identify(id);});}
int nk_connect(void *ctx,const char *ip,uint16_t port,uint64_t net) {
    return run(ctx,[&](Session &s){s.connectTo(ip,port,net);});
}
int nk_list(void *ctx,int offset,int limit) {return nk_list_filtered(ctx,offset,limit,"all");}
int nk_list_filtered(void *ctx,int offset,int limit,const char *filter) {
    return run(ctx,[&](Session &s){s.list(offset,limit,filter);});
}
int nk_delete(void *ctx,uint32_t id) {return run(ctx,[&](Session &s){s.deletePhoto(id);});}
const char *nk_error(void *ctx) {return ctx ? session(ctx)->error.c_str():"相机会话未创建";}
const char *nk_result(void *ctx) {return ctx ? session(ctx)->result.c_str():"";}
int nk_thumb(void *ctx,uint32_t id,const char *path) {return run(ctx,[&](Session &s){s.thumb(id,path);});}
int nk_download(void *ctx,uint32_t id,const char *path) {return run(ctx,[&](Session &s){s.download(id,path);});}
int64_t nk_received(void *ctx) {return ctx ? session(ctx)->downloaded.load():0;}
int nk_live(void *ctx,int start) {return run(ctx,[&](Session &s){s.live(start!=0);});}
int nk_streaming(void *ctx) {return ctx && session(ctx)->streaming;}
int nk_preview_size(void *ctx,int wanted) {
    int value=0;
    const int status=run(ctx,[&](Session &s){
        value=s.previewSize(wanted);
        if (!value) s.error="机身未确认取景尺寸，请以机身当前设置为准";
    });
    return status ? -1:value;
}
int nk_keepalive(void *ctx) {return run(ctx,[](Session &s){s.keepalive();});}
int nk_frame(void *ctx,const char *path) {return run(ctx,[&](Session &s){s.frame().save(path);});}
int nk_frame_bytes(void *ctx,const uint8_t **bytes,size_t *length) {
    return borrow(ctx,bytes,length,&Session::frame);
}
int nk_latest_thumb(void *ctx,const uint8_t **bytes,size_t *length) {
    return borrow(ctx,bytes,length,&Session::latestThumb);
}
int nk_capture(void *ctx) {return run(ctx,[](Session &s){s.capture();});}
int nk_controls(void *ctx) {return run(ctx,[](Session &s){s.controls();});}
int nk_set_control(void *ctx,const char *key,const char *value) {
    return run(ctx,[&](Session &s){s.setControl(key,value);});
}
}
