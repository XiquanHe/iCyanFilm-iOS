// Build a small ICC v4 matrix profile from the Display P3 primaries, D65
// white and the sRGB transfer function. ICC uses D50 as the connection space.
// The same profile is embedded in each encoder, without an OS profile file.
static std::vector<uint8_t> buildP3Profile(){
    constexpr int tags=10;
    std::vector<uint8_t> out(132+12*tags);
    auto put=[&](size_t i,uint32_t v){
        out[i]=v>>24;out[i+1]=v>>16;out[i+2]=v>>8;out[i+3]=v;
    };
    auto append=[&](uint32_t n){size_t i=out.size();out.resize(i+4);put(i,n);};
    auto fixed=[](double v){return uint32_t(int32_t(std::lround(v*65536)));};
    auto code=[&](size_t pos,const char* text){std::memcpy(out.data()+pos,text,4);};
    put(8,0x04300000); code(12,"mntr");code(16,"RGB ");code(20,"XYZ ");
    put(24,(2026u<<16)|1u);put(28,1u<<16);
    code(36,"acsp");
    put(68,fixed(.9642));put(72,fixed(1));put(76,fixed(.8249));
    put(128,tags);
    size_t record=132;
    auto tag=[&](const char *name,const char *type,auto payload){
        size_t start=out.size();
        code(record,name);put(record+4,start);
        out.resize(start+8); code(start,type);
        payload();
        put(record+8,out.size()-start);
        record+=12;
        while(out.size()%4)out.push_back(0);
    };
    auto textTag=[&](const char* name,const char* text){
        tag(name,"mluc",[&]{
            append(1);append(12);append(0x656e5553); // en-US
            append(2*std::strlen(text));append(28);
            for(;*text;text++){out.push_back(0);out.push_back(*text);}
        });
    };
    auto xyz=[&](const char* name,double x,double y,double z){
        tag(name,"XYZ ",[&]{append(fixed(x));append(fixed(y));append(fixed(z));});
    };
    textTag("desc","iCyan Display P3");
    textTag("cprt","iCyan Film");
    xyz("wtpt",.9642,1,.8249);
    tag("chad","sf32",[&]{
        // Bradford D65 -> ICC D50.
        for(double v:{1.047886,.02291877,-.05021610,.02958178,.99048352,-.01707871,
                      -.00925188,.01507261,.75167813})append(fixed(v));
    });
    xyz("rXYZ",.51511870,.24118917,-.00105045);
    xyz("gXYZ",.29197783,.69224405,.04187912);
    xyz("bXYZ",.15710347,.06656678,.78407133);
    for(auto name:{"rTRC","gTRC","bTRC"}){
        tag(name,"para",[&]{
            append(3u<<16); // (aX+b)^g above d, cX otherwise
            for(double v:{2.4,1./1.055,.055/1.055,1./12.92,.04045})append(fixed(v));
        });
    }
    put(0,out.size());
    return out;
}
static const std::vector<uint8_t>& p3Profile(){
    static const auto data=buildP3Profile();
    return data;
}
static std::vector<uint8_t> jpegProfile(bool p3){
    if(!p3)return {};
    const auto& icc=p3Profile();
    constexpr char header[]="ICC_PROFILE\0\1\1";
    std::vector<uint8_t> packet(header,header+sizeof(header)-1);
    packet.insert(packet.end(),icc.begin(),icc.end());
    return packet;
}
static std::vector<uint8_t> pngProfile(){
    const auto& icc=p3Profile();
    constexpr char name[]="Display P3\0"; // NUL-terminated keyword, then compression method 0.
    uLongf n=compressBound(icc.size());
    std::vector<uint8_t> packet(sizeof(name)+n);
    std::memcpy(packet.data(),name,sizeof(name));
    if(compress2(packet.data()+sizeof(name),&n,icc.data(),icc.size(),6)!=Z_OK)
        throw runtime_error("无法写入 Display P3 色彩配置");
    packet.resize(sizeof(name)+n);
    return packet;
}
