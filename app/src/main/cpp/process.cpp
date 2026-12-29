#include "engine.h"
#include <algorithm>
#include <cmath>
#include <stdexcept>
#include <thread>

namespace luma {
using std::min;
using std::max;
using std::clamp;
static inline float unit(float x) { return clamp(x,0.f,1.f); }
static inline float sq(float x) { return x*x; }
static inline float fade(float d2) { return sq(unit(1.f-d2)); }
static inline float length(Point p,Point q) { return std::hypot(p.x-q.x,p.y-q.y); }
static inline Point midpoint(Point a,Point b) { return {(a.x+b.x)*.5f,(a.y+b.y)*.5f}; }
static inline uint16_t quant(float x) { return uint16_t(unit(x)*65535.f+.5f); }
struct RGB {
    float r,g,b;
    RGB operator+(RGB q) const { return {r+q.r,g+q.g,b+q.b}; }
    RGB operator-(RGB q) const { return {r-q.r,g-q.g,b-q.b}; }
    RGB operator*(float k) const { return {r*k,g*k,b*k}; }
    float y() const {return r*.2126f+g*.7152f+b*.0722f;}
};
static inline RGB read(Pixel p) {return RGB{float(p.r),float(p.g),float(p.b)}*(1.f/65535);}
static inline RGB lerp(RGB a,RGB b,float t) {return a+(b-a)*t;}
void Frame::allocate(int width,int height) {
    if(width<=0 || height<=0 || width>65535 || height>65535 || int64_t(width)*height>68000000)
        throw std::invalid_argument("图像过大或尺寸无效，最多支持 6800 万像素");
    w=width; h=height;
    data.resize(size_t(w)*h);
    headroom.reset();
}
void Frame::shrink(const Frame& src,int edge) {
    float f=std::min(1.f,float(edge)/max(src.w,src.h));
    allocate(max(1,int(src.w*f+.5f)),max(1,int(src.h*f+.5f)));
    // Box resampling avoids aliasing on fabric, brick and hair.
    for(int y=0;y<h;y++) for(int x=0;x<w;x++) {
        uint64_t r=0,g=0,b=0;
        RawHeadroom::Light excess{};
        int x0=int64_t(x)*src.w/w,x1=int64_t(x+1)*src.w/w;
        int y0=int64_t(y)*src.h/h,y1=int64_t(y+1)*src.h/h;
        for(int yy=y0;yy<y1;yy++) for(int xx=x0;xx<x1;xx++) {
            size_t index=size_t(yy)*src.w+xx;
            Pixel p=src.data[index]; r+=p.r; g+=p.g; b+=p.b;
            if(!src.headroom.empty()){
                auto value=src.headroom.at(index);
                for(int i=0;i<3;i++)excess[i]+=value[i];
            }
        }
        int n=(x1-x0)*(y1-y0);
        data[y*w+x]={uint16_t(r/n),uint16_t(g/n),uint16_t(b/n)};
        if(!src.headroom.empty())headroom.add(y*w+x,{excess[0]/n,excess[1]/n,excess[2]/n});
    }
}
void Photo::prepare() {
    preview.shrink(master,1500);
    quick.shrink(preview,560);
    thumb.shrink(preview,230);
}
static inline RGB lookup(const uint16_t* cube,RGB c) {
    constexpr int n=Settings::grid;
    float x=unit(c.r)*(n-1),y=unit(c.g)*(n-1),z=unit(c.b)*(n-1);
    int i=min(int(x),n-2),j=min(int(y),n-2),k=min(int(z),n-2);
    x-=i; y-=j; z-=k;
    cube+=3*(i+n*(j+n*k));
    auto at=[cube](int p) { auto a=cube+3*p; return read({a[0],a[1],a[2]}); };
    auto layer=[&](int p) {
        return lerp(lerp(at(p),at(p+1),x),lerp(at(p+n),at(p+n+1),x),y);
    };
    return lerp(layer(0),layer(n*n),z);
}
#include "grade.inc"
#include "manual.inc"
#include "portrait.inc"
Render::Render(const Frame& input,const Settings& settings):frame(input),s(settings) {
    width=s.matrix[0]>0?int(s.matrix[0]):input.w;
    height=s.matrix[1]>0?int(s.matrix[1]):input.h;
    outputW=width;outputH=height;
    transform=width!=input.w || height!=input.h || (s.matrix[0]>0 &&
        (s.matrix[4]!=.5f || s.matrix[7]!=.5f || s.matrix[8] || s.matrix[9]));
    detail=needsDetail(s);
    for(int i=0;i<12;i++)if(s.enabled&(1<<i))detail|=needsDetail(s.local[i]);
    if(!s.brushes.empty())brushes=std::make_shared<BrushGrid>(s,frame.w,frame.h);
    portraits=PortraitSet::make(input,s);
}
Pixel Render::sample(int x,int y) const {
    int w=frame.w,h=frame.h;
    float u=float(x),v=float(y);
    auto& m=s.matrix;
    if(transform){
        float i=(2*x+1-width)/float(width),j=(2*y+1-height)/float(height);
        float z=1.f+m[8]*i+m[9]*j;
        u=(m[2]+(m[4]*i+m[5]*j)/z)*w-.5f;
        v=(m[3]+(m[6]*i+m[7]*j)/z)*h-.5f;
    }
    optics(s,u,v,w,h);
    if(brushes && brushes->hasWarp)manual(s,*brushes,u,v,w,h);
    const auto* subject=portraits?portraits->nearest({u+.5f,v+.5f}):nullptr;
    if(subject)subject->warp(u,v);
    u=clamp(u,0.f,float(w-1)); v=clamp(v,0.f,float(h-1));
    int ix=int(u),iy=int(v);
    auto get=[&](int xx,int yy){return read(frame.data[yy*w+xx]);};
    RGB c=get(ix,iy);
    if(u!=ix || v!=iy) {
        int x1=min(ix+1,w-1),y1=min(iy+1,h-1);
        c=lerp(lerp(c,get(x1,iy),u-ix),lerp(get(ix,y1),get(x1,y1),u-ix),v-iy);
    }
    const RGB source=c;
    if(s.a[PICK_SHOW]){
        uint16_t gray=quant(selectColor(s,source));
        return {gray,gray,gray};
    }
    if(brushes && brushes->hasSpots)c=heal(*brushes,frame,c,u,v);
    if(subject)c=subject->finish(c,{u+.5f,v+.5f});
    Detail delta{frame,ix,iy,x,y,width,height,u,v,source};
    if(detail){
        float l=c.y();
        delta.dark=min({c.r,c.g,c.b});
        auto surround=[&](int r){
            float sum=0;
            for(int j=-1;j<=1;j++)for(int i=-1;i<=1;i++)if(i||j){
                RGB q=get(clamp(ix+r*i,0,w-1),clamp(iy+r*j,0,h-1));
                delta.dark=min({delta.dark,q.r,q.g,q.b});
                sum+=q.y();
            }
            return sum*.125f;
        };
        float inner=surround(1),middle=surround(max(2,max(w,h)/480)),outer=surround(max(5,max(w,h)/90));
        delta.edge=clamp(l-inner,-.13f,.13f);
        delta.fine=clamp((l+inner)*.5f-middle,-.12f,.12f);
        delta.local=clamp((l+inner+middle)*.333333f-outer,-.16f,.16f);
    }
    float r2=sq((2*x+1-width)/float(width))+sq((2*y+1-height)/float(height));
    float noise=grainHash(x,y);
    c=grade(c,s,delta,r2,noise,s.lut.empty()?nullptr:s.lut.data(),true);
    if(s.enabled || s.overlay>=0){
        float mx=(u+.5f)/w,my=(v+.5f)/h;
        for(int k=0;k<12;k++)if(s.enabled&(1<<k)){
            const auto& g=s.local[k];
            float alpha=coverage(s,k,mx,my)*g.weight;
            if(g.a[PICK_SHOW]){
                uint16_t gray=quant(alpha*selectColor(g,source));
                return {gray,gray,gray};
            }
            if(alpha>.0001f)c=lerp(c,grade(c,g,delta,r2,noise,nullptr,false),alpha);
        }
        if(s.overlay>=0)c=lerp(c,{1,.10f,.26f},.60f*coverage(s,s.overlay,mx,my));
    }
    return toPixel(p3Output?displayP3(c):c);
}
void Render::setStrip(int x,int y,int w,int h) {
    if(x<0 || y<0 || w<=0 || h<=0 || x>frame.w-w || y>frame.h-h)
        throw std::invalid_argument("分图范围无效");
    stripX=x;stripY=y;
    outputW=w;outputH=h;
}
Pixel Render::composite(int x,int y) const {
    if(stripX>=0){
        Pixel p=frame.data[size_t(y+stripY)*frame.w+stripX+x];
        return p3Output?toPixel(displayP3(read(p))):p;
    }
    if(!overlay)return sample(x,y);
    int i=x-left,j=y-top;
    auto channel=[&](int shift){return uint16_t(257*((background>>shift)&255));};
    bool inside=i>=0 && j>=0 && i<width && j<height;
    Pixel p=inside?sample(i,j):Pixel{channel(16),channel(8),channel(0)};
    if(p3Output && !inside)p=toPixel(displayP3(read(p)));
    float tx=clamp((x+.5f)*ow/outputW-.5f,0.f,float(ow-1)),ty=clamp((y+.5f)*oh/outputH-.5f,0.f,float(oh-1));
    int bx=int(tx),by=int(ty);
    const auto *a=overlay+by*stride+4*bx;
    int nx=bx+1<ow?4:0,ny=by+1<oh?stride:0;
    if(!(a[3]|a[3+nx]|a[3+ny]|a[3+nx+ny]))return p;
    float u=tx-bx,v=ty-by;
    auto component=[&](int k){
        return ((1-u)*a[k]+u*a[k+nx])*(1-v)+((1-u)*a[k+ny]+u*a[k+ny+nx])*v;
    };
    // AndroidBitmap pixels are premultiplied sRGB. Retain 16-bit colour below the overlay.
    float keep=1-component(3)/255;
    if(p3Output){
        float alpha=component(3);
        if(alpha<=0)return p;
        RGB ink={component(0)/alpha,component(1)/alpha,component(2)/alpha};
        return toPixel(lerp(read(p),displayP3(ink),1-keep));
    }
    auto blend=[&](int k,uint16_t ch){return uint16_t(clamp(keep*ch+257*component(k)+.5f,0.f,65535.f));};
    return {blend(0,p.r),blend(1,p.g),blend(2,p.b)};
}
void Render::rgba(uint8_t* pixels,int stride) const {
    auto draw=[&](int start,int end){
        for(int y=start;y<end;y++) {
            uint8_t* out=pixels+size_t(y)*stride;
            for(int x=0;x<width;x++) {
                auto p=sample(x,y);
                *out++=(p.r+128)/257; *out++=(p.g+128)/257; *out++=(p.b+128)/257; *out++=255;
            }
        }
    };
    if(height<300) { draw(0,height); return; }
    std::thread worker(draw,0,height/2);
    draw(height/2,height);
    worker.join();
}
}
