// Camera-only transport shared by the two apps. No DNS, discovery scan, redirect,
// or cloud fallback. Calls run on the caller's serial queue.
#include "camera_wifi.h"
#include "nikon_wifi.h"
#include "../../../../third_party/camera/httplib.h"
#include "../../../../third_party/camera/json.hpp"
#include <arpa/inet.h>
#include <sys/stat.h>
#include <unistd.h>
#include <condition_variable>
#include <thread>
#include <fcntl.h>
#ifdef __ANDROID__
#include <android/multinetwork.h>
#endif

namespace {
using namespace std;
using J = nlohmann::json;
constexpr size_t MB=1024*1024, maxFile=512*MB;
constexpr int pageSize=36;
struct Failure { string text; };
[[noreturn]] void fail(const string &reason) { throw Failure{reason}; }
string field(const J &obj,const char *key){
    auto v=obj.find(key);
    return v!=obj.end() && v->is_string() ? v->get<string>() : "";
}
int number(const string &s){
    if(s.empty() || s.size()>5 || s.find_first_not_of("0123456789")!=string::npos)fail("请核对相机端口");
    int p=stoi(s);
    if(!p || p>65535)fail("请核对相机端口");
    return p;
}
bool localAddress(const string &s){
#ifdef ICYAN_CAMERA_TEST
    if(s=="127.0.0.1")return true;
#endif
    in_addr ip{};
    if(s.find('\0')!=string::npos || inet_pton(AF_INET,s.c_str(),&ip)!=1)return false;
    uint32_t a=ntohl(ip.s_addr);
    return ((a>>24)==10 || (a>>16)==0xc0a8 || (a>>20)==0xac1 || (a>>16)==0xa9fe)
            && (a&255)!=255 && (a&255)!=0;
}
bool safeName(const string &s){
    return !s.empty() && s.size()<128 && s[0]!='.' &&
        s.find_first_not_of("0123456789_.-ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")==string::npos;
}
string mediaKind(const string &s){
    if(!safeName(s))return "";
    auto p=s.rfind('.');
    if(p==string::npos)return "";
    string ext=s.substr(p+1);
    for(auto &c:ext)c=toupper((unsigned char)c);
    static const set<string> raw={"DNG","NEF","NRW","ARW","SRF","SR2","CRW","CR2","CR3","RAF","ORF","PEF","RW2","RWL","IIQ","RAW","3FR","FFF","X3F","SRW"};
    static const set<string> video={"MP4","MOV","M4V","MTS","M2TS","M2T","AVCHD","MXF","AVI","MPG","MPEG","MPE","MOD","TOD","TS","M2V","MKV","WEBM","3GP","3G2","WMV","ASF","VOB","CRM","R3D","BRAW","NRAW","NEV","INSV","LRV","MPG4","MPEG4","QT","FLV","360"};
    static const set<string> stills={"HEIF","HEIC","HIF","PNG","TIF","TIFF"};
    if(ext=="JPG" || ext=="JPEG" || ext=="JPE")return "jpg";
    if(raw.count(ext))return "raw";
    if(video.count(ext))return "video";
    return stills.count(ext)?"other":"";
}
bool isProtected(const J &obj){
    for(auto key:{"protected","isProtected","protect","readOnly"}){
        auto i=obj.find(key);
        if(i!=obj.end() && !i->is_null() && *i!=false && *i!=0 && *i!="false" &&
           *i!="" && *i!="off" && *i!="0")return true;
    }
    return false;
}
bool still(const string &s) {
    return s.size()>8 && ((s[0]==char(0xff) && s[1]==char(0xd8)) ||
        s.compare(0,2,"II")==0 || s.compare(0,2,"MM")==0 ||
        s.compare(4,4,"ftyp")==0 || s.compare(1,3,"PNG")==0);
}
struct Resource {
    string path;
    int port=0;
};
struct Photo {
    string name;
    Resource source,thumbnail;
    int64_t size;
    string kind,uri;
    bool deletable;
    int position;
};
struct TempOutput {
    string part,finalName;
    FILE *fp=nullptr;
    explicit TempOutput(const string &p):part(p+".part"),finalName(p){
        if(p.empty() || access(p.c_str(),F_OK)==0)fail("下载目标不可用");
        int fd=open(part.c_str(),O_WRONLY|O_CREAT|O_EXCL,0600);
        if(fd>=0){
            fp=fdopen(fd,"wb");
            if(!fp){::close(fd);unlink(part.c_str());}
        }
        if(!fp)fail("无法创建本地文件，请检查存储空间");
    }
    void put(const char* data,size_t n){
        if(fwrite(data,1,n,fp)!=n)fail("写入失败，请检查本机剩余空间");
    }
    void commit(){
        int rc=fclose(fp);fp=nullptr;
        if(rc || rename(part.c_str(),finalName.c_str())!=0)fail("保存原片失败，请检查本机剩余空间");
        part.clear();
    }
    ~TempOutput(){if(fp)fclose(fp);if(!part.empty())unlink(part.c_str());}
};

struct Camera {
    string brand,addr,client,host,result;
    int port=0;
    uint64_t network;
    void *nk=nullptr;
    atomic<bool> cancelled{false},stopping{false};
    atomic<int64_t> received{0};
    mutex ioLock,frameLock;
    shared_ptr<httplib::Client> active,stream;
    thread reader;
    condition_variable cv;
    string latest,streamFailure;
    bool ready=false,live=false;
    vector<Photo> shots;
    string mediaFilter="all";
    bool canonDelete=false;
    map<int64_t,string> deleteCandidates;
    int64_t baseId=0;
    bool hasListed=false;
    vector<Resource> folders;
    size_t folderIndex=0;
    map<string,string> api;
    set<string> canonWritable;
    int rpcId=1,sonyOffset=0;
    string sonySource;
    bool moreSony=false;
    Camera(string b,string address,string uuid,uint64_t net):
        brand(std::move(b)),addr(std::move(address)),client(std::move(uuid)),network(net){
        if(brand=="nikon")nk=nk_create();
    }
    ~Camera(){
        try{if(live && !cancelled)stopLive();}catch(...){}
        haltReader();
        if(nk)nk_destroy(nk);
    }
    void check(){if(cancelled)fail("连接已取消");}
    void cancel(){
        if(cancelled.exchange(true))return;
        if(nk)nk_cancel(nk);
        cv.notify_all();
        lock_guard<mutex> guard(ioLock);
        // A TCP connect can still own the socket lock. Don't block the UI
        // waiting for that lock, and don't capture the Camera's lifetime.
        if(active || stream){
            try{
                thread([a=active,s=stream]{
                    if(a)a->stop();
                    if(s)s->stop();
                }).detach();
            }catch(...){/* Finite socket timeouts still apply. */}
        }
    }
    void haltReader(){
        stopping=true;
        { lock_guard<mutex> g(ioLock);if(stream)stream->stop(); }
        cv.notify_all();
        if(reader.joinable())reader.join();
        latest.clear();streamFailure.clear();
    }
    Resource path(const string &url)const{
        string p=url;
        int dest=port;
        if(p.rfind("http://",0)==0){
            auto slash=p.find('/',7);
            if(slash==string::npos)fail("相机返回的地址无效");
            auto authority=p.substr(7,slash-7);
            auto sep=authority.find(':');
            if(authority.substr(0,sep)!=host)fail("已拦截相机以外的下载地址");
            dest=sep==string::npos?80:number(authority.substr(sep+1));
            p=p.substr(slash);
        }
        if(p.size()<2 || p.size()>4096 || p.front()!='/' || p[1]=='/' || p.find("..")!=string::npos ||
           any_of(p.begin(),p.end(),[](unsigned char ch){return ch<33 || ch>126 || ch=='\\';}))
            fail("相机路径无效");
        return {p,dest};
    }
    using Sink=function<void(const char*,size_t)>;
    void http(const string &method,const Resource &r,const string &body,
              const Sink &sink,size_t maxBytes,bool feed=false){
        check();
        if(r.path.empty() || !r.port)fail("该机身未提供此文件");
        auto c=make_shared<httplib::Client>(host,r.port);
        c->set_connection_timeout(4,0);
        c->set_read_timeout(8,0);
        c->set_write_timeout(5,0);
        if(!feed)c->set_max_timeout(maxBytes>=maxFile ? 300000 : 20000);
        c->set_path_encode(false);
        c->set_follow_location(false);
        c->set_keep_alive(false);
        c->set_decompress(false);
        c->set_socket_options([&](int fd){
#ifdef SO_NOSIGPIPE
            int yes=1;
            setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof(yes));
#endif
#ifdef __ANDROID__
            if(network && android_setsocknetwork(network,fd)!=0){
                // Never fall back to a different network after Wi-Fi goes away.
                ::close(fd);
                fail("相机 Wi-Fi 已断开，请重新连接");
            }
#endif
            (void)fd;
        });
        httplib::Request req;req.path=r.path;req.method=method;req.body=body;
        if(method=="POST" || method=="PUT"){
            req.headers.emplace("Content-Type",brand=="ricoh"?"application/x-www-form-urlencoded":"application/json");
        }
        size_t n=0;int code=0;
        string reason;
        req.response_handler=[&](const httplib::Response &res){
            code=res.status;
            return code>=200 && code<300 && !cancelled && (!feed || !stopping);
        };
        req.content_receiver=[&](const char *buf,size_t count,size_t,size_t){
            if(cancelled || (feed && stopping))return false;
            if(count>maxBytes-n){reason="相机响应超过允许大小";return false;}
            n+=count;
            try { sink(buf,count); }
            catch(const Failure &e){reason=e.text;return false;}
            catch(...){reason="无法读取相机数据";return false;}
            return true;
        };
        {
            lock_guard<mutex> guard(ioLock);
            check();if(feed && stopping)return;
            (feed?stream:active)=c;
        }
        auto response=c->send(req);
        {lock_guard<mutex> guard(ioLock);(feed?stream:active).reset();}
        check();if(feed && stopping)return;
        if(!reason.empty())fail(reason);
        if(response)code=response->status;
        if(code==401 || code==403)fail("相机要求授权，请检查机身配对或访问设置");
        if(code==409 || code==503)fail("相机正忙，请退出其他遥控应用再试");
        if(code && (code<200 || code>=300))fail("相机未接受请求（HTTP "+to_string(code)+"），请核对机型和连接模式");
        if(!response)fail("无法读取相机响应，请检查相机 Wi-Fi、地址和本地网络权限");
    }
    J request(const string &url,const string &method="GET",const string &body=""){
        string s;
        http(method,path(url),body,[&](const char *b,size_t n){s.append(b,n);},16*MB);
        if(s.empty() && method!="GET")return J::object();
        auto j=J::parse(s,[](int depth,J::parse_event_t,J&){if(depth>20)fail("相机目录结构过深");return true;},false);
        if(!j.is_object() && !j.is_array())fail("机身返回的内容无法识别，请确认相机已开启对应接口");
        if(brand=="ricoh" && j.contains("errCode") && j["errCode"]!=200 && j["errCode"]!=0)
            fail("理光相机拒绝请求（"+j["errCode"].dump().substr(0,12)+"），请检查机身状态");
        return j;
    }
    void add(const string &name,Resource full,Resource preview,int64_t size,bool deletable,
             const string &uri="",int position=-1,bool movie=false){
        auto kind=movie && safeName(name)?"video":mediaKind(name);
        if(kind.empty() || (mediaFilter!="all" && mediaFilter!=kind))return;
        if(shots.size()>=100000)fail("照片过多，请更换或整理存储卡");
        shots.push_back({name,std::move(full),std::move(preview),size,kind,uri,deletable && kind!="video",position});
    }
    void grList(){
        auto index=request("/v1/photos");
        if(!index["dirs"].is_array())fail("无法读取理光相机目录，请检查存储卡");
        for(auto &dir:index["dirs"]){
            auto d=field(dir,"name");
            if(!safeName(d) || !dir["files"].is_array())continue;
            for(auto &f:dir["files"]){
                string name=f.is_string()?f.get<string>():field(f,"name");
                if(mediaKind(name).empty())continue;
                auto url="/v1/photos/"+d+"/"+name;
                add(name,path(url),path(url+"?size=thumb"),f.is_object()?f.value("size",0LL):0,!isProtected(f));
            }
        }
        sort(shots.begin(),shots.end(),[](const Photo&a,const Photo&b){return a.source.path>b.source.path;});
    }

    // Canon CCAPI advertises different versions for different resources.
    string canon(const string &suffix){
        auto it=api.find(suffix);
        return it==api.end()?"/ccapi/ver100"+suffix:it->second;
    }
    void discoverCanon(const J &obj,const string &version=""){
        if(obj.is_array() || obj.is_object()){
            auto v=field(obj,"path");if(v.empty())v=field(obj,"url");
            if(!v.empty()){
                if(!version.empty() && v.front()=='/' && v.rfind("/ccapi/",0)!=0)
                    v="/ccapi/"+version+v;
                string p=path(v).path;
                auto i=p.find('/',10);
                if(p.rfind("/ccapi/ver",0)==0 && i!=string::npos){
                    auto key=p.substr(i);
                    if(!api.count(key) || api[key]>p){
                        api[key]=p;
                        if(key=="/contents")canonDelete=obj.contains("delete") && obj.at("delete")==true;
                        if(obj.contains("put") && obj.at("put")==true)canonWritable.insert(key);
                        else canonWritable.erase(key);
                    }
                }
            }
            for(auto &entry:obj.items()){
                auto &k=entry.key();
                bool ver=k.size()==6 && k.rfind("ver",0)==0 && k.find_first_not_of("0123456789",3)==string::npos;
                discoverCanon(entry.value(),ver?k:version);
            }
        }
    }
    vector<Resource> canonChildren(const Resource &parent){
        auto data=request(parent.path);
        vector<Resource> urls;
        for(auto key:{"path","url","contents","directories"}){
            if(!data.contains(key) || !data[key].is_array())continue;
            for(auto &entry:data[key]){
                auto url=entry.is_string()?entry.get<string>():field(entry,"path");
                if(url.empty())url=field(entry,"url");
                if(url.empty())continue;
                auto r=path(url);
                while(!r.path.empty() && r.path.back()=='/')r.path.pop_back();
                if(r.port==port && r.path.rfind(parent.path+"/",0)==0)urls.push_back(r);
            }
            break;
        }
        sort(urls.begin(),urls.end(),[](const auto &a,const auto &b){return a.path>b.path;});
        return urls;
    }
    void canonList(bool reset,size_t upto){
        if(reset){
            folders.clear();folderIndex=0;
            for(auto &card:canonChildren(path(canon("/contents")))){
                if(folders.size()>5000)break;
                for(auto &dir:canonChildren(card))folders.push_back(dir);
            }
        }
        while(folderIndex<folders.size() && shots.size()<upto){
            check();
            auto entries=canonChildren(folders[folderIndex]);
            for(auto &file:entries){
                auto name=file.path.substr(file.path.rfind('/')+1);
                if(!mediaKind(name).empty())add(name,file,path(file.path+"?kind=thumbnail"),0,canonDelete);
            }
            folderIndex++;
        }
    }
    J rpc(const string &name,J args=J::array(),string service="camera",string version="1.0",bool optional=false){
        J body={{"method",name},{"params",std::move(args)},{"version",version},{"id",rpcId++}};
        auto r=request("/sony/"+service,"POST",body.dump());
        if(!r.contains("result") || !r["result"].is_array()){
            if(optional)return J::array();
            fail("该机型或当前模式不支持索尼 "+name+"，请确认已开启智能遥控或影像传输");
        }
        return r["result"];
    }
    void sonyList(bool reset,size_t upto){
        if(reset){
            rpc("setCameraFunction",J::array({"Contents Transfer"}),"camera","1.0",true);
            sonySource="storage:memoryCard1";
            for(int i=0;i<5;i++){
                auto sources=rpc("getSourceList",J::array({{{"scheme","storage"}}}),"avContent","1.0",true);
                if(!sources.empty() && sources[0].is_array() && !sources[0].empty()){
                    auto name=field(sources[0][0],"source");
                    if(name.rfind("storage:",0)==0)sonySource=name;
                    break;
                }
                check();this_thread::sleep_for(chrono::milliseconds(240));
            }
            sonyOffset=0;moreSony=true;
        }
        while(shots.size()<upto && moreSony){
            check();
            if(sonyOffset>=100000)fail("相机文件过多，请缩小存储范围");
            J query={{"uri",sonySource},{"stIdx",sonyOffset},{"cnt",50},{"view","flat"},{"sort","descending"}};
            auto data=rpc("getContentList",J::array({query}),"avContent","1.3");
            if(data.empty() || !data[0].is_array())fail("此相机不支持浏览存储卡，可尝试实时取景");
            int position=sonyOffset;
            for(auto &entry:data[0]){
                int index=position++;
                if(!entry["content"].is_object())continue;
                auto &content=entry["content"];
                string uri=field(entry,"uri");
                bool video=field(entry,"contentKind").rfind("movie",0)==0 || uri.rfind("video:",0)==0;
                bool remove=!video && uri.rfind("image:content?contentId=",0)==0 && uri.size()>24 &&
                    uri.size()<512 && !isProtected(entry) && content["original"].is_array() &&
                    content["original"].size()==1;
                auto small=field(content,"thumbnailUrl");
                if(small.empty())small=field(content,"smallUrl");
                for(auto &orig:content["original"]){
                    auto name=field(orig,"fileName"),url=field(orig,"url");
                    if(safeName(name) && (video || !mediaKind(name).empty()) && !url.empty())
                        add(name,path(url),small.empty()?Resource{}:path(small),0,remove,uri,index,video);
                }
            }
            sonyOffset+=int(data[0].size());moreSony=data[0].size()>=50;
        }
    }
    void list(int64_t offset,const string &filter){
        if(offset<0 || uint64_t(offset)>shots.size())fail("请刷新相册");
        if(!offset){
            if(hasListed)baseId+=100001;
            shots.clear();hasListed=true;mediaFilter=filter;
        }else if(filter!=mediaFilter)fail("请重新选择筛选类型");
        size_t end=offset+pageSize;
        if(brand=="ricoh" && offset==0)grList();
        if(brand=="canon")canonList(!offset,end);
        if(brand=="sony")sonyList(!offset,end);
        J rows=J::array();
        end=min(end,shots.size());
        for(size_t i=offset;i<end;i++){
            const auto &p=shots[i];
            auto id=baseId+int64_t(i)+1;
            if(p.deletable)deleteCandidates[id]=p.name;
            rows.push_back({{"name",p.name},{"size",p.size},{"id",id},{"kind",p.kind},{"deletable",p.deletable}});
        }
        bool more=end<shots.size() || folderIndex<folders.size() || moreSony;
        result=J{{"items",rows},{"next",more ? int(end):-1}}.dump();
    }
    void readFile(int64_t id,const string &file,bool thumb){
        if(id<=baseId)fail("请重新选择照片");
        id-=baseId;
        if(id<1 || uint64_t(id)>shots.size())fail("请重新选择照片");
        const auto &item=shots[id-1];
        if(!thumb && item.kind=="video")fail("视频仅支持浏览");
        TempOutput out(file);
        string header;
        size_t length=0;
        if(!thumb)received=0;
        http("GET",thumb?item.thumbnail:item.source,"",[&](const char *buf,size_t n){
            if(header.size()<16)header.append(buf,min(n,16-header.size()));
            out.put(buf,n);length+=n;if(!thumb)received=length;
        },thumb?6*MB:maxFile);
        if(!still(header) || (!thumb && item.size>0 && int64_t(length)!=item.size))
            fail("照片不完整或格式无效，请重新下载");
        check();out.commit();
    }
    // Keep one MJPEG connection. Drop superseded frames so a busy UI never
    // queues a backlog of stale images. Sony's binary stream also wraps JPEGs.
    void beginReader(const Resource &resource){
        haltReader();stopping=false;
        reader=thread([this,resource]{
            string error,pending;
            try{
                http("GET",resource,"",[&](const char* bytes,size_t n){
                    pending.append(bytes,n);
                    for(;;){
                        auto a=pending.find("\xff\xd8");
                        if(a==string::npos){if(!pending.empty())pending.erase(0,pending.size()-1);break;}
                        if(a)pending.erase(0,a);
                        auto z=pending.find("\xff\xd9",2);
                        if(z==string::npos)break;
                        {lock_guard<mutex> guard(frameLock);latest=pending.substr(0,z+2);}
                        cv.notify_one();pending.erase(0,z+2);
                    }
                    if(pending.size()>6*MB)fail("取景帧过大，请调低相机预览画质");
                },numeric_limits<size_t>::max(),true);
                error="取景流已结束，请重新开启";
            } catch(const Failure &f){error=f.text;}catch(...){error="无法读取实时取景";}
            {lock_guard<mutex> guard(frameLock);streamFailure=error;}
            cv.notify_all();
        });
    }
    void startLive(){
        if(live)return;
        if(brand=="canon"){
            request(canon("/shooting/liveview"),"POST",R"({"cameradisplay":"on","liveviewsize":"medium"})");
        }else if(brand=="ricoh"){
            beginReader(path("/v1/liveview"));
        }else{
            rpc("setCameraFunction",J::array({"Remote Shooting"}),"camera","1.0",true);
            rpc("startRecMode",J::array(),"camera","1.0",true);
            J data;
            for(int n=0;n<5;n++){
                data=rpc("startLiveview",J::array(),"camera","1.0",true);
                if(!data.empty())break;
                check();this_thread::sleep_for(chrono::milliseconds(300));
            }
            if(data.empty() || !data[0].is_string())fail("索尼相机未返回取景地址，请切换至智能遥控");
            beginReader(path(data[0].get<string>()));
        }
        live=true;
    }
    void stopLive(){
        if(!live)return;
        live=false;
        haltReader();
        if(brand=="canon")request(canon("/shooting/liveview"),"DELETE");
        if(brand=="sony")rpc("stopLiveview",J::array(),"camera","1.0",true);
    }
    void frame(const string &file){
        if(!live)fail("请先开启取景");
        string data;
        if(brand=="canon"){
            http("GET",path(canon("/shooting/liveview/flip")),"",
                [&](const char *buf,size_t n){data.append(buf,n);},6*MB);
            if(!still(data))fail("相机未提供 JPEG 取景画面");
        }else{
            unique_lock<mutex> lock(frameLock);
            cv.wait_for(lock,chrono::seconds(8),[&]{return cancelled || !latest.empty() || !streamFailure.empty();});
            check();
            if(latest.empty())fail(streamFailure.empty()?"未收到实时取景画面":streamFailure);
            data.swap(latest);
        }
        TempOutput out(file);out.put(data.data(),data.size());out.commit();
    }
#include "camera_controls.inc"
#include "camera_delete.inc"
#include "canon_controls.inc"
#include "sony_controls.inc"
    void shoot(){
        // No automatic retry: losing an acknowledgement must never double-fire.
        if(brand=="ricoh"){
            if(remaining(request("/v1/props"))==0)fail("相机存储空间不足，请更换有空间的存储卡");
            auto d=request("/v1/camera/shoot","POST");
            if(d.contains("captured") && d["captured"]==false)fail("相机未完成拍摄，请检查对焦和机身状态");
        }else if(brand=="canon"){
            request(canon("/shooting/control/shutterbutton"),"POST",R"({"af":true})");
        }else rpc("actTakePicture");
    }
    void openCamera(){
        auto sep=addr.find(':');
        host=addr.substr(0,sep);
        if(!localAddress(host))fail("请填写相机的局域网 IPv4 地址");
        port=sep!=string::npos ? number(addr.substr(sep+1)) :
             brand=="nikon"?15740:brand=="ricoh"?80:brand=="sony"?10000:8080;
        if(brand=="nikon"){
            if(!nk)fail("尼康连接初始化失败");
            if(nk_set_id(nk,client.c_str()) || nk_connect(nk,host.c_str(),uint16_t(port),network))fail(nk_error(nk));
            result=nk_result(nk);
        }else if(brand=="ricoh"){
            auto p=request("/v1/props");
            result=field(p,"model");
            string model=result;
            for(char &c:model)c=toupper((unsigned char)c);
            if(model.rfind("RICOH GR",0)!=0 && model.rfind("GR III",0)!=0 && model.rfind("GR IV",0)!=0)
                fail("没有识别到理光 GR，请检查当前 Wi-Fi");
        }else if(brand=="canon"){
            auto data=request("/ccapi");discoverCanon(data);
            if(!api.count("/contents") && !api.count("/deviceinformation") && !api.count("/shooting/liveview"))
                fail("未识别到佳能 CCAPI，请检查机身是否开放 HTTP");
            result="Canon · CCAPI";
        }else if(brand=="sony"){
            auto app=rpc("getApplicationInfo");
            if(app.size()<2 || !app[0].is_string() || !app[1].is_string() ||
               app[0].get<string>().empty() || app[1].get<string>().empty())fail("未找到索尼智能遥控接口");
            result="Sony · Camera Remote";
        }else fail("不支持的相机");
        ready=true;
    }
    void run(int op,int64_t item,const string &file){
        check();result.clear();
        if(op==CW_CONNECT){openCamera();return;}
        if(!ready)fail("请先连接相机");
        if(op==CW_CONTROLS || op==CW_ADJUST){controlCommand(op,file);return;}
        if(op==CW_FOCUS){focusAt(item);return;}
        if(op==CW_DELETE){erasePhoto(item,file);return;}
        string filter;
        if(op==CW_LIST){
            deleteCandidates.clear();
            filter=file.empty()?"all":file;
            if(item<0 || item>100000 || (filter!="all" && filter!="jpg" && filter!="raw" && filter!="video"))
                fail("请重新选择筛选类型");
        }
        if(op==CW_START || op==CW_SHOOT)deleteCandidates.clear();
        if(nk){
            int status;
            switch(op){
                case CW_LIST:status=nk_list_filtered(nk,int(item),pageSize,filter.c_str());break;
                case CW_THUMB:status=nk_thumb(nk,uint32_t(item),file.c_str());break;
                case CW_DOWNLOAD:status=nk_download(nk,uint32_t(item),file.c_str());break;
                case CW_START:case CW_STOP:status=nk_live(nk,op==CW_START);break;
                case CW_FRAME:status=nk_frame(nk,file.c_str());break;
                case CW_SHOOT:status=nk_capture(nk);break;
                default:fail("未知相机操作");
            }
            if(status)fail(nk_error(nk));
            if(op==CW_LIST){
                result=nk_result(nk);
                auto data=J::parse(result);
                for(auto &row:data["items"])if(row.value("deletable",false))
                    deleteCandidates[row.at("id").get<int64_t>()]=field(row,"name");
            }
            return;
        }
        switch(op){
            case CW_LIST:list(item,filter);break;
            case CW_THUMB:case CW_DOWNLOAD:readFile(item,file,op==CW_THUMB);break;
            case CW_START:startLive();break;
            case CW_FRAME:frame(file);break;
            case CW_STOP:stopLive();break;
            case CW_SHOOT:shoot();break;
            default:fail("未知相机操作");
        }
    }
};
} // namespace

void *cw_create(const char *brand,const char *host,const char *client,uint64_t network){
    try{return new Camera(brand,host,client,network);}catch(...){return nullptr;}
}
int cw_call(void *ctx,int op,int64_t item,const char *file){
    auto c=static_cast<Camera*>(ctx);
    if(!c)return -1;
    try{c->run(op,item,file?file:"");return 0;}
    catch(const Failure &f){c->result=f.text;}
    catch(...){c->result="相机数据异常，请确认连接模式和固件版本";}
    return -1;
}
int cw_nikon_preview(void *ctx,int op,const uint8_t **bytes,size_t *length){
    if(!ctx || !bytes || !length)return -1;
    *bytes=nullptr;
    *length=0;
    auto c=static_cast<Camera*>(ctx);
    try{
        c->check();
        if(!c->nk || !c->ready || (op!=CW_FRAME && op!=CW_THUMB))fail("请先连接尼康相机");
        int status=op==CW_FRAME ? nk_frame_bytes(c->nk,bytes,length):nk_latest_thumb(c->nk,bytes,length);
        if(status)fail(nk_error(c->nk));
        if(*length>16*MB || (*length && !*bytes))fail("取景画面大小无效");
        c->result.clear();
        return 0;
    }catch(const Failure &f){c->result=f.text;}
     catch(...){c->result="无法读取尼康预览";}
    return -1;
}
int cw_nikon_preview_size(void *ctx,int wanted){
    auto c=static_cast<Camera*>(ctx);
    if(!c)return -1;
    try{
        c->check();
        if(!c->ready)fail("请先连接相机");
        if(!c->nk)return 0;
        const int size=nk_preview_size(c->nk,wanted);
        c->result=nk_error(c->nk);
        return size;
    }catch(const Failure &f){c->result=f.text;}
     catch(...){c->result="无法调整取景尺寸";}
    return -1;
}
int cw_nikon_keepalive(void *ctx){
    auto c=static_cast<Camera*>(ctx);
    if(!c)return -1;
    try{
        c->check();
        if(!c->nk || !c->ready)fail("请先连接尼康相机");
        if(nk_keepalive(c->nk))fail(nk_error(c->nk));
        c->result.clear();
        return 0;
    }catch(const Failure &f){c->result=f.text;}
     catch(...){c->result="无法确认尼康连接状态";}
    return -1;
}
const char *cw_text(void *ctx){return ctx?static_cast<Camera*>(ctx)->result.c_str():"相机连接初始化失败";}
int64_t cw_received(void *ctx){
    auto c=static_cast<Camera*>(ctx);
    return !c?0:c->nk?nk_received(c->nk):c->received.load();
}
void cw_cancel(void *ctx){if(ctx)static_cast<Camera*>(ctx)->cancel();}
void cw_destroy(void *ctx){delete static_cast<Camera*>(ctx);}
