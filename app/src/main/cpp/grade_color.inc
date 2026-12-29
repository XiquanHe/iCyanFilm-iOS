// Shared by RAW development and the export colour transform. Signed extended
// sRGB is kept until output quantization so P3 can retain saturated edits.
struct TransferTables {
    static constexpr int steps=16384;
    std::array<float,steps+1> linear{},encoded{};
    static float decode(float v) {
        return v<=.04045f?v/12.92f:std::pow((v+.055f)/1.055f,2.4f);
    }
    static float encode(float v) {
        return v<=.0031308f?12.92f*v:1.055f*std::pow(v,1.f/2.4f)-.055f;
    }
    TransferTables(){
        for(int i=0;i<=steps;i++){
            float v=float(i)/steps;
            linear[i]=decode(v);encoded[i]=encode(v);
        }
    }
    static float sample(const std::array<float,steps+1>& table,float v){
        float t=v*steps;
        int i=min(steps-1,int(t));
        return table[i]+(t-i)*(table[i+1]-table[i]);
    }
    float toLight(float v) const {
        float x=std::abs(v);
        return std::copysign(x<=1 ? sample(linear,x) : decode(x),v);
    }
    float toSignal(float v) const {
        float x=std::abs(v);
        return std::copysign(x<=1 ? sample(encoded,x) : encode(x),v);
    }
};
static const TransferTables transfers;

static RGB displayP3(RGB c) {
    const float r=transfers.toLight(c.r),g=transfers.toLight(c.g),b=transfers.toLight(c.b);
    // Both colour spaces use a D65 white point and the same transfer curve.
    return {transfers.toSignal(unit(.82246197f*r+.17753803f*g)),
            transfers.toSignal(unit(.03319420f*r+.96680580f*g)),
            transfers.toSignal(unit(.01708263f*r+.07239744f*g+.91051993f*b))};
}
static Pixel toPixel(RGB c){return {quant(c.r),quant(c.g),quant(c.b)};}

static void prepareDevelop(Grade& g) {
    const auto& a=g.a;
    g.profile=clamp(int(a[DEV_PROFILE]*100+.5f),0,5);
    g.develop=g.profile || a[DEV_EV] || a[DEV_TINT] || a[DEV_TEMP] || a[DEV_RECOVER];
    if(!g.develop)return;
    // Temperature is a relative mired offset from the as-shot white balance.
    // 5500 K represents zero offset, not a measured camera illuminant.
    float mired=1e6f/5500-1e6f/(5500+3500*clamp(a[DEV_TEMP],-1.f,1.f));
    float exposure=std::exp2(4*a[DEV_EV]);
    float tint=clamp(a[DEV_TINT],-1.f,1.f);
    g.gainR=exposure*std::exp2(.0060f*mired+.24f*tint);
    g.gainG=exposure*std::exp2(-.47f*tint);
    g.gainB=exposure*std::exp2(-.0085f*mired+.24f*tint);
    if(g.profile==5){
        g.gainR*=std::exp2(a[DEV_RED]);
        g.gainG*=std::exp2(a[DEV_GREEN]);
        g.gainB*=std::exp2(a[DEV_BLUE]);
    }
    constexpr float rolloff[]={0,.15f,.42f,.23f,.14f,0};
    g.shoulder=1-(1-rolloff[g.profile])*(1-.86f*unit(a[DEV_RECOVER]));
}
static RGB rawExtra(const Frame& f,float u,float v) {
    if(f.headroom.empty())return {};
    int x=int(u),y=int(v);
    auto get=[&](int i,int j){
        auto q=f.headroom.at(size_t(j)*f.w+i);
        return RGB{q[0],q[1],q[2]};
    };
    if(x==u && y==v)return get(x,y);
    int x1=min(x+1,f.w-1),y1=min(y+1,f.h-1);
    return lerp(lerp(get(x,y),get(x1,y),u-x),lerp(get(x,y1),get(x1,y1),u-x),v-y);
}
static RGB developColor(RGB c,const Grade& g,RGB excess) {
    RGB l={(transfers.toLight(c.r)+excess.r)*g.gainR,
           (transfers.toLight(c.g)+excess.g)*g.gainG,
           (transfers.toLight(c.b)+excess.b)*g.gainB};
    // A common soft shoulder on all channels preserves highlight hue. The
    // extra light only exists above LibRaw's auto-white cut; sensor clipping
    // and clipped JPEG channels are intentionally not reconstructed.
    float peak=max({l.r,l.g,l.b});
    float knee=1-g.shoulder;
    if(g.shoulder && peak>knee){
        float d=peak-knee;
        float mapped=knee+g.shoulder*d/(d+g.shoulder);
        l=l*(mapped/peak);
    }
    c={transfers.toSignal(l.r),transfers.toSignal(l.g),transfers.toSignal(l.b)};
    if(g.profile>0 && g.profile<5){
        constexpr float contrast[]={0,.045f,-.12f,-.045f,.145f};
        constexpr float saturation[]={0,.03f,-.085f,-.035f,.20f};
        float y=unit(c.y()),mid=y*(1-y)*4;
        float adjustment=(y-.5f)*mid*contrast[g.profile];
        if(g.profile==3){
            adjustment+=.041f*mid;
            c=c+RGB{.014f,.002f,-.008f}*mid;
        }
        c=c+(c-RGB{y,y,y})*saturation[g.profile]+RGB{adjustment,adjustment,adjustment};
    }
    return c;
}
static inline float gradeRamp(float v) {
    float t=unit(v);
    return t*t*(3-2*t);
}
static inline float gradeWindow(float v,float low,float high) {
    if(high==0)high=1;
    if(low>high)std::swap(low,high);
    float feather=min(.075f,max(.015f,(high-low)*.24f));
    float in=low<=0 ? 1.f : gradeRamp((v-low)/feather+.5f);
    float out=high>=1 ? 1.f : gradeRamp((high-v)/feather+.5f);
    return in*out;
}
// The eyedropper samples the unedited source. Keep the selection anchored
// there so changing white balance or a preceding mask cannot move it.
static float selectColor(const Grade& g,RGB source) {
    const auto& a=g.a;
    float lo=min({source.r,source.g,source.b}),hi=max({source.r,source.g,source.b});
    float chroma=hi-lo;
    if(chroma<.00001f)return 0;
    float h=hi==source.r?(source.g-source.b)/chroma:
            hi==source.g?2+(source.b-source.r)/chroma:4+(source.r-source.g)/chroma;
    if(h<0)h+=6;
    h/=6;
    float l=(hi+lo)*.5f;
    float s=unit(chroma/max(.00001f,1-std::abs(2*l-1)));
    float distance=std::abs(h-a[PICK_HUE]);
    distance=min(distance,1-distance);
    float width=a[PICK_WIDTH]>0 ? a[PICK_WIDTH]*.5f : 1.f/12;
    float hueWeight=width>=.5f ? 1.f : gradeRamp((1-distance/width)*2);
    return hueWeight*gradeWindow(s,a[PICK_S_MIN],a[PICK_S_MAX])*
           gradeWindow(l,a[PICK_L_MIN],a[PICK_L_MAX])*unit(chroma*40);
}
