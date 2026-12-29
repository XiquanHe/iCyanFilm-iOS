// Brush deformations are combined before reading the photo. The lock plane
// is shared with automatic body correction.
static float falloff(const Settings::Brush& brush,float x,float y,int w,int h) {
    float r=max(.5f,brush.radius*min(w,h));
    float dx=x+.5f-brush.x*w,dy=y+.5f-brush.y*h;
    if(std::abs(dx)>=r || std::abs(dy)>=r)return 0;
    float t=unit((1-(dx*dx+dy*dy)/(r*r))/max(.01f,brush.soft));
    return t*t*(3-2*t)*brush.amount;
}
// Keep stroke order within a cell for local restore. Index the source plane
// so exporting a long retouch does not visit every brush for every pixel.
struct BrushGrid {
    static constexpr int size=32;
    using Cell=std::vector<const Settings::Brush*>;
    Cell warp[size*size],spots[size*size];
    float sx,sy;
    bool hasWarp=false,hasSpots=false;
    static int cell(float x) { return clamp(int(x),0,size-1); }
    BrushGrid(const Settings& s,int w,int h):sx(float(size)/w),sy(float(size)/h){
        for(const auto& b:s.brushes){
            float radius=max(1.f,b.radius*min(w,h))+.5f;
            int x1=cell(b.x*size-radius*sx),x2=cell(b.x*size+radius*sx);
            int y1=cell(b.y*size-radius*sy),y2=cell(b.y*size+radius*sy);
            bool spot=b.kind>=6;
            hasWarp|=!spot;hasSpots|=spot;
            auto& buckets=spot?spots:warp;
            for(int j=y1;j<=y2;j++)for(int i=x1;i<=x2;i++)
                buckets[i+j*size].push_back(&b);
        }
    }
    int at(float x,float y)const{return cell((x+.5f)*sx)+size*cell((y+.5f)*sy);}
};
static void manual(const Settings& s,const BrushGrid& grid,float& x,float& y,int w,int h){
    float dx=0,dy=0;
    for(auto ptr:grid.warp[grid.at(x,y)]){
        const auto& b=*ptr;
        float f=falloff(b,x,y,w,h);
        if(!f)continue;
        switch(int(b.kind)){
        case 0: {
            float vx=(b.endX-b.x)*w,vy=(b.endY-b.y)*h;
            float scale=min(1.f,.55f*b.radius*min(w,h)/max(.01f,std::hypot(vx,vy)));
            dx-=vx*scale*f;dy-=vy*scale*f;break;}
        case 1: case 2:{
            f*=b.kind==1?-.38f:.48f;
            dx+=f*(x+.5f-b.x*w);dy+=f*(y+.5f-b.y*h);break;}
        case 3:dx*=1-f;dy*=1-f;break;
        }
    }
    if(s.protect){
        float unlocked=1-s.protect[clamp(int(y*512/h),0,511)*512+clamp(int(x*512/w),0,511)]/255.f;
        dx*=unlocked;dy*=unlocked;
    }
    x+=dx;y+=dy;
}
static RGB heal(const BrushGrid& grid,const Frame& frame,RGB c,float x,float y){
    int w=frame.w,h=frame.h;
    auto get=[&](float u,float v){
        return read(frame.data[clamp(int(v+.5f),0,h-1)*w+clamp(int(u+.5f),0,w-1)]);
    };
    for(auto ptr:grid.spots[grid.at(x,y)]){
        const auto& b=*ptr;
        float f=falloff(b,x,y,w,h);
        if(!f)continue;
        if(b.kind==7) c=lerp(c,get(x+(b.endX-b.x)*w,y+(b.endY-b.y)*h),f);
        else{
            float r=max(1.f,b.radius*min(w,h)*1.12f);
            RGB sum{};float weights=0;
            for(int i=0;i<12;i++){
                float a=i*.52359878f;
                float u=b.x*w+std::cos(a)*r,v=b.y*h+std::sin(a)*r;
                float wt=1/(.12f+sq((x-u)/r)+sq((y-v)/r));
                sum=sum+get(u,v)*wt;weights+=wt;
            }
            c=lerp(c,sum*(1/weights),f);
        }
    }
    return c;
}
