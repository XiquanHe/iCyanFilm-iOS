// Included by process.cpp after its RGB primitives.
#include "grade_color.inc"
#include "grade_detail.inc"

void Grade::prepare() {
    prepareDevelop(*this);
    tones=hsl=curve=shapedVignette=false;
    target=a[PICK_DH] || a[PICK_DS] || a[PICK_DL] || a[PICK_SHOW];
    for(int i=VIG_MID;i<=VIG_PROTECT;i++)shapedVignette|=a[i]!=0;
    float exposure=std::exp2(a[EV]*.46f);
    red=exposure*(1.f+.19f*a[TEMP]+.065f*a[TINT]);
    green=exposure*(1.f-.12f*a[TINT]);
    blue=exposure*(1.f-.19f*a[TEMP]+.065f*a[TINT]);
    for(int i=TONES;i<HSL;i+=3) tones|=a[i+1]!=0 || a[i+2]!=0;
    for(int i=HSL;i<GLINT;i++) hsl|=a[i]!=0;
    for(auto& channel:curves)curve|=channel[0]!=0;
}
static RGB hue(float h){
    h-=std::floor(h);
    return {unit(std::abs(6*h-3)-1),unit(2-std::abs(6*h-2)),unit(2-std::abs(6*h-4))};
}
static RGB mixer(RGB c,const Grade& g,RGB source){
    float lo=min({c.r,c.g,c.b}),hi=max({c.r,c.g,c.b});
    float delta=hi-lo;
    if(delta<.00001f)return c;
    float h=hi==c.r?(c.g-c.b)/delta:hi==c.g?2+(c.b-c.r)/delta:4+(c.r-c.g)/delta;
    if(h<0)h+=6;
    constexpr float centers[]={0,.5f,1,2,3,4,4.6f,5.36f,6};
    int i=0;
    while(i<7 && h>centers[i+1])i++;
    float t=unit((h-centers[i])/(centers[i+1]-centers[i]));
    t=t*t*(3-2*t);
    auto blend=[&](int j) {return g.a[HSL+i*3+j]*(1-t)+g.a[HSL+((i+1)%8)*3+j]*t;};
    float dh=blend(0),ds=blend(1),dl=blend(2);
    if(!(g.target||dh||ds||dl))return c;
    float l=(hi+lo)*.5f;
    float s=delta/max(.00001f,1-std::abs(2*l-1));
    if(g.target){
        float weight=selectColor(g,source);
        dh+=g.a[PICK_DH]*weight;
        ds+=g.a[PICK_DS]*weight;
        dl+=g.a[PICK_DL]*weight;
        if(!(dh||ds||dl))return c;
    }
    float protect=unit(s*6)*unit(delta*38);
    l=unit(l+dl*.38f*protect);
    s=unit(s*(1+ds));
    float chroma=(1-std::abs(2*l-1))*s;
    float m=l-chroma*.5f;
    return hue(h/6+dh/8)*chroma+RGB{m,m,m};
}
static inline float curveAt(const Grade& g,int k,float v){
    auto& table=g.curves[k];
    if(!table[0])return v;
    float index=unit(v)*255;
    int j=min(254,int(index));
    return table[j+1]+(index-j)*(table[j+2]-table[j+1]);
}
static bool needsDetail(const Grade& g){
    return g.a[CLARITY]||g.a[SHARP]||g.a[TEXTURE]||g.a[MOOD]||g.a[HAZE];
}
static RGB grade(RGB c,const Grade& g,const Detail& detail,float r2,float noise,const uint16_t* lut,bool global){
    const auto& a=g.a;
    if(a[NR_LUMA] || a[NR_CHROMA])c=denoise(c,g,detail);
    if(a[DEFRINGE] || a[LENS_SHADE] || a[CA_RED] || a[CA_BLUE])c=lensCorrection(c,g,detail);
    if(g.develop){
        RGB excess=global?rawExtra(detail.frame,detail.u,detail.v):RGB{};
        c=developColor(c,g,excess);
    }
    c={c.r*g.red,c.g*g.green,c.b*g.blue};
    float l=unit(c.y());
    float mid=4*l*(1-l);
    float d=(l-.5f)*a[CONTRAST]*.78f+(.44f*a[DARKS]*(1-l)+.44f*a[LIGHTS]*l)*mid;
    d+=.23f*a[WHITES]*sq(l)*l+.18f*a[BLACKS]*sq(1-l)*(1-l);
    d+=a[GLOW]*mid*(.30f-.15f*l);
    d+=a[MOOD]*((.5f-l)*mid*.67f+.42f*detail.local);
    float edge=a[SHARP] && (a[SHARP_RADIUS] || a[SHARP_MASK])?sharpen(g,detail):detail.edge;
    d+=1.15f*a[SHARP]*edge+.95f*a[TEXTURE]*detail.fine+1.3f*a[CLARITY]*detail.local;
    float chroma=max({c.r,c.g,c.b})-min({c.r,c.g,c.b});
    float sat=a[SAT]+a[VIBRANCE]*sq(unit(1-chroma))*.95f+a[MOOD]*.26f;
    c=c+RGB{d,d,d}+(c-RGB{l,l,l})*sat;
    if(a[HAZE]){
        // Dark-channel estimate with bounded transmission and an atmospheric light term.
        float veil=a[HAZE]*(.09f+.44f*detail.dark);
        c=(c-RGB{.86f,.89f,.94f}*veil)*(1.f/(1.f-veil));
    }
    if(g.hsl || g.target)c=mixer(c,g,detail.source);
    if(g.curve)c={curveAt(g,1,curveAt(g,0,c.r)),curveAt(g,2,curveAt(g,0,c.g)),curveAt(g,3,curveAt(g,0,c.b))};
    if(g.curves[4][0]){
        // Shift only luma. Equal deltas leave both opponent colour channels intact.
        float y=c.y();
        float change=curveAt(g,4,y)-y;
        c=c+RGB{change,change,change};
    }
    if(g.tones){
        float y=unit(c.y());
        y=unit(y+.84f*a[TONE_BALANCE]*y*(1-y));
        float zone[]={sq(1-y),2*y*(1-y),sq(y)};
        if(a[TONE_BLEND]>0){
            for(float& z:zone)z+=(1.f/3-z)*(.88f*a[TONE_BLEND]);
        }else if(a[TONE_BLEND]<0){
            float total=sq(sq(zone[0]))+sq(sq(zone[1]))+sq(sq(zone[2]));
            for(float& z:zone)z+=(z-sq(sq(z))/total)*a[TONE_BLEND];
        }
        for(int i=0;i<3;i++){
            int k=TONES+i*3;
            RGB cast=hue(a[k]);
            float neutral=cast.y();
            float dl=a[k+2]*.26f;
            c=c+((cast-RGB{neutral,neutral,neutral})*(a[k+1]*.48f)+RGB{dl,dl,dl})*zone[i];
        }
    }
    if(lut && a[MIX]>0)c=lerp(c,lookup(lut,c),a[MIX]);
    if(a[FADE])c=lerp(c,c*.72f+RGB{.165f,.155f,.16f},a[FADE]);
    if(a[FLASH]){
        float fill=.42f*a[FLASH]*fade(r2*.77f);
        c=c*(1.f-.21f*a[FLASH]*unit(r2))+(RGB{1.f,1.02f,1.06f}-c)*fill*(.25f+unit(c.y()));
    }
    if(a[VIGNETTE]){
        float radius=g.shapedVignette?vignette(g,detail,c.y()):r2;
        c=c*(1.f-.32f*a[VIGNETTE]*radius);
    }
    if(a[GRAIN])c=c+grain(g,detail,noise)*a[GRAIN];
    return c;
}
static inline float coverage(const Settings& s,int k,float u,float v){
    float x=clamp(u*512-.5f,0.f,511.f),y=clamp(v*512-.5f,0.f,511.f);
    int i=min(int(x),510),j=min(int(y),510);
    auto p=s.masks+(k*512+j)*512+i;
    x-=i;y-=j;
    return ((p[0]*(1-x)+p[1]*x)*(1-y)+(p[512]*(1-x)+p[513]*x)*y)/255.f;
}
