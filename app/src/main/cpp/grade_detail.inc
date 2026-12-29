// All spatial corrections read the original frame, never another mask's
// partially written output. No frame-sized intermediate or cache is needed.
static inline void optics(const Settings& s,float& u,float& v,int w,int h){
    float k=.20f*s.a[DISTORTION];
    if(k==0)return;
    float cx=(w-1)*.5f,cy=(h-1)*.5f;
    float dx=u-cx,dy=v-cy;
    float r2=4*(dx*dx+dy*dy)/(sq(float(w))+sq(float(h)));
    float factor=(1+k*r2)/(1+max(0.f,k));
    u=cx+dx*factor;v=cy+dy*factor;
}

struct Detail {
    const Frame& frame;
    int ix,iy,x,y,width,height;
    float u,v;
    RGB source;
    float edge=0,fine=0,local=0,dark=0;
    RGB offset(int dx,int dy) const {
        int xx=clamp(ix+dx,0,frame.w-1),yy=clamp(iy+dy,0,frame.h-1);
        return read(frame.data[yy*frame.w+xx]);
    }
    RGB resample(float dx,float dy) const {
        float i=clamp(u+dx,0.f,float(frame.w-1)),j=clamp(v+dy,0.f,float(frame.h-1));
        int x0=int(i),y0=int(j),x1=min(x0+1,frame.w-1),y1=min(y0+1,frame.h-1);
        auto get=[&](int x,int y){return read(frame.data[y*frame.w+x]);};
        return lerp(lerp(get(x0,y0),get(x1,y0),i-x0),
                    lerp(get(x0,y1),get(x1,y1),i-x0),j-y0);
    }
};
static RGB lensCorrection(RGB c,const Grade& g,const Detail& d){
    const auto& a=g.a;
    float dx=d.u-(d.frame.w-1)*.5f,dy=d.v-(d.frame.h-1)*.5f;
    if(a[CA_RED] || a[CA_BLUE]){
        // Lateral chromatic aberration increases with distance to the centre.
        auto shift=[&](float k){return d.resample(.003f*k*dx,.003f*k*dy);};
        if(a[CA_RED])c.r+=shift(a[CA_RED]).r-d.source.r;
        if(a[CA_BLUE])c.b+=shift(a[CA_BLUE]).b-d.source.b;
    }
    if(a[DEFRINGE]){
        // Require a nearby strong light/dark transition as well as a purple
        // cast, otherwise a purple garment would become a gray one.
        float purple=min(c.r,c.b)-c.g;
        if(purple>.014f){
            float lo=c.y(),hi=lo;
            for(int j=-1;j<=1;j++)for(int i=-1;i<=1;i++)if(i||j){
                float t=d.offset(i,j).y();
                lo=min(lo,t);hi=max(hi,t);
            }
            float weight=gradeRamp((hi-lo-.08f)*3.f)*gradeRamp((purple-.014f)*8.f);
            float y=c.y();
            c=lerp(c,{y,y,y},a[DEFRINGE]*weight);
        }
    }
    if(a[LENS_SHADE]){
        float r2=4*(dx*dx+dy*dy)/(sq(float(d.frame.w))+sq(float(d.frame.h)));
        c=c*std::exp2(.84f*a[LENS_SHADE]*r2);
    }
    return c;
}
static RGB denoise(RGB c,const Grade& g,const Detail& d){
    // Split detail into luma and zero-luma colour residuals. A narrower
    // bilateral range preserves more texture without leaking colour at edges.
    const auto& a=g.a;
    float y=d.source.y();
    float threshold=(.035f+.115f*max(a[NR_LUMA],a[NR_CHROMA]))*(1-.78f*a[NR_PROTECT]);
    float gain=1.f/max(.004f,threshold);
    float sumY=0,weightY=1,weightC=1;
    RGB sumC{};
    for(int j=-2;j<=2;j++)for(int i=-2;i<=2;i++){
        int dist=i*i+j*j;
        if(!dist || dist>5)continue;
        RGB diff=d.offset(i,j)-d.source;
        float dy=diff.y();
        RGB chroma=diff-RGB{dy,dy,dy};
        float spatial=1.f/(1.f+.36f*dist);
        float edge=sq(dy*gain);
        float wy=spatial/sq(1+edge);
        sumY+=dy*wy;weightY+=wy;
        float colourEdge=(sq(chroma.r)+sq(chroma.g)+sq(chroma.b))*(5.f+48.f*a[NR_PROTECT]);
        float wc=spatial/sq(1+.27f*edge+colourEdge);
        sumC=sumC+chroma*wc;weightC+=wc;
    }
    float dy=a[NR_LUMA]*sumY/weightY;
    // d.source carries the untouched centre even for a local grade.
    float protect=unit(1.f-a[NR_PROTECT]*std::abs(y-.5f)*.2f);
    return c+(RGB{dy,dy,dy}+sumC*(a[NR_CHROMA]/weightC))*protect;
}
static float sharpen(const Grade& g,const Detail& d) {
    const auto& a=g.a;
    float edge=d.edge;
    if(a[SHARP_RADIUS]){
        // Interpolate the two surrounding integer radii for smooth scrubbing.
        float radius=1+3*unit(a[SHARP_RADIUS]);
        auto ring=[&](int r){
            if(r==1)return d.edge;
            float sum=0;
            for(int j=-1;j<=1;j++)for(int i=-1;i<=1;i++)if(i||j)
                sum+=d.offset(i*r,j*r).y();
            return clamp(d.source.y()-sum*.125f,-.13f,.13f);
        };
        int i=int(radius);
        float left=ring(i);
        edge=radius==i ? left : left+(ring(i+1)-left)*(radius-i);
    }
    if(a[SHARP_MASK]){
        float threshold=.092f*unit(a[SHARP_MASK]);
        float strength=std::abs(edge)+.45f*std::abs(d.fine);
        edge*=gradeRamp(strength/max(.001f,threshold)-.35f);
    }
    return edge;
}
static inline float grainHash(int x,int y,uint32_t salt=0){
    uint32_t seed=uint32_t(x)*0x78d33adu+uint32_t(y)*0xaf6d73u+salt;
    seed^=seed>>16;seed*=0x7feb352du;seed^=seed>>15;
    return (int(seed&255)+int((seed>>8)&255)-255)*(.115f/255);
}
static RGB grain(const Grade& g,const Detail& d,float noise) {
    const auto& a=g.a;
    if(!(a[GRAIN_SIZE]||a[GRAIN_ROUGH]||a[GRAIN_COLOR]))return {noise,noise,noise};
    float scale=1.f/(1+5*unit(a[GRAIN_SIZE]));
    float x=d.x*scale,y=d.y*scale;
    int i=int(x),j=int(y);
    float u=gradeRamp(x-i),v=gradeRamp(y-j);
    auto field=[&](uint32_t seed){
        float top=(1-u)*grainHash(i,j,seed)+u*grainHash(i+1,j,seed);
        float bottom=(1-u)*grainHash(i,j+1,seed)+u*grainHash(i+1,j+1,seed);
        return ((1-v)*top+v*bottom)*(1+.4f*unit(4*a[GRAIN_SIZE]));
    };
    float rough=a[GRAIN_ROUGH];
    float base=field(0)*(1-.25f*rough)+rough*grainHash(d.x,d.y,0xa7dd12fu);
    RGB c={base,base,base};
    if(a[GRAIN_COLOR])
        c=lerp(c,{field(0x8ab4u),field(0xc341u),field(0x32e7u)},a[GRAIN_COLOR]*.85f);
    return c;
}
static float vignette(const Grade& g,const Detail& d,float y){
    const auto& a=g.a;
    float x0=(2*d.x+1-d.width)/float(d.width)-a[VIG_X];
    float y0=(2*d.y+1-d.height)/float(d.height)-a[VIG_Y];
    float r2=sq(x0)+sq(y0);
    if(a[VIG_ROUND]>0){
        float aspect=float(d.width)/d.height;
        float circle=sq(x0)*aspect+sq(y0)/aspect;
        r2+=(circle-r2)*a[VIG_ROUND];
    }else if(a[VIG_ROUND]<0){
        float squircle=std::sqrt(sq(sq(x0))+sq(sq(y0)));
        r2+=(r2-squircle)*a[VIG_ROUND];
    }
    r2*=std::exp2(-1.5f*a[VIG_MID]);
    float weight=min(2.f,r2);
    float soft=a[VIG_FEATHER];
    if(soft>0)weight+=(std::sqrt(2*weight)-weight)*soft;
    else if(soft<0)weight+=(weight-2*gradeRamp((r2-.78f)*3.5f))*soft;
    return weight*(1-a[VIG_PROTECT]*gradeRamp((y-.48f)*2));
}
