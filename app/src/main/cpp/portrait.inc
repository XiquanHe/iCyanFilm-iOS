// Included by process.cpp, in namespace luma. All geometry is in the source
// frame so quick, full-size, cropped and tiled renders share the same anchors.
namespace portrait {
enum PortraitParam {
    SKIN_MODE=127, EVEN, BLEMISH, WRINKLE, SHINE, REDNESS, YELLOW, BRIGHTEN,
    PORES, NECK_MATCH, FOLD, NECK_LINES, MOLES,
    SMALL_FACE=140, FACE_WIDTH, FACE_HEIGHT, CHEEKBONE, TEMPLE, FOREHEAD, CHIN_WIDTH,
    DOUBLE_CHIN, HAIRLINE, NOSTRIL, BRIDGE_WIDTH, NOSE_TIP, NOSE_LEN, TIP_POS,
    BRIDGE_LIGHT, MOUTH_SIZE, LIP_THICK, UPPER_LIP, LOWER_LIP, SMILE, PHILTRUM, LIP_POS,
    TEETH, SYMMETRY, EYE_WIDTH, EYE_HEIGHT, CANTHUS, TILT, TOP_LID, BOTTOM_LID,
    ASYMMETRY=170, IRIS_DETAIL, SCLERA, PUPIL, CIRCLES, PUFFINESS, UNDER_EYE, LASHES,
    GLINT_X, GLINT_Y, GLINT_SIZE, GLINT_SOFT, LEFT_GAIN, RIGHT_GAIN,
    LIGHT_KIND=184, LIGHT_AMOUNT, LIGHT_X, LIGHT_Y, LIGHT_SIZE, LIGHT_WARM, LIGHT_SOFT,
    LIGHT_SHADOW, VOLUME, FLYAWAY, FLUFF, DYE, GLOSS, GRAY_HAIR, STRANDS,
    LIP_COLOR=199, LIP_GLOSS, LIP_HUE, BLUSH, BROW, SHADOW, NOSE_SHADE, CONTOUR, HIGHLIGHT,
    NECK_LEN=208, NECK_WIDTH, SHOULDERS, SHOULDER_SLOPE, TRAPEZIUS, SHOULDER_TILT,
    BICEPS, FOREARM, BACK, POSTURE, TORSO, WAISTLINE, BELLY, PELVIS, HIPS,
    ANKLE=223, LEG_LEN, LEG_FORM, KNEE, LEFT_ARM, RIGHT_ARM, LEFT_THIGH, RIGHT_THIGH,
    LEFT_CALF, RIGHT_CALF, UNLOCK, STRETCH_FROM, STRETCH_TO, BROW_HUE, BLUSH_HUE, REACH,
    SHADOW_HUE
};
static_assert(int(SHADOW_HUE)+1==COUNT && Settings::markCount==224);
static_assert(int(CA_BLUE)<int(SMALL_HEAD) && int(SMALL_HEAD)<int(BODY_SKIN) && int(BODY_SKIN)<int(SKIN_MODE));

static float smooth(float t) { t=unit(t);return t*t*(3-2*t); }
static float oval(float x,float y,float rx,float ry) { return fade(sq(x/rx)+sq(y/ry)); }
static RGB grey(float y) { return {y,y,y}; }
static Point direction(Point from,Point to) {
    float n=max(.01f,length(from,to));
    return {(to.x-from.x)/n,(to.y-from.y)/n};
}
static float across(Point p,Point from,Point axis){
    return (p.x-from.x)*axis.y-(p.y-from.y)*axis.x;
}
static float along(Point p,Point from,Point axis){
    return (p.x-from.x)*axis.x+(p.y-from.y)*axis.y;
}
static Point moved(Point origin,Point axis,float dx,float dy){
    return {origin.x+dx*axis.y+dy*axis.x,origin.y-dx*axis.x+dy*axis.y};
}
static bool inside(const Point* ring,int n,Point at){
    bool hit=false;
    for(int i=0,j=n-1;i<n;j=i++){
        const Point p=ring[i],q=ring[j];
        if((p.y>at.y)!=(q.y>at.y) && at.x<(q.x-p.x)*(at.y-p.y)/(q.y-p.y)+p.x)hit=!hit;
    }
    return hit;
}
static float lineDistance2(Point p,Point from,Point to){
    float dx=to.x-from.x,dy=to.y-from.y;
    float f=unit(((p.x-from.x)*dx+(p.y-from.y)*dy)/max(.01f,sq(dx)+sq(dy)));
    return sq(p.x-from.x-f*dx)+sq(p.y-from.y-f*dy);
}

// A component-wise slope bound keeps the inverse map monotone even when
// several strong adjustments overlap or the person mask has a sharp edge.
// Upper and lower envelopes are separable. Taking the nearest value to zero
// preserves unmoved pixels, including every fully locked grid point.
struct WarpGrid {
    Point start{},scale{};
    int cols=0,rows=0;
    std::vector<Point> field;

    template<class Function>
    void build(Point first,Point last,int maxSide,Function displacement) {
        float w=last.x-first.x,h=last.y-first.y;
        if(w<1 || h<1)return;
        float step=max(1.f,max(w,h)/maxSide);
        cols=1+int(std::ceil(w/step));
        rows=1+int(std::ceil(h/step));
        start=first;
        Point spacing={w/(cols-1),h/(rows-1)};
        scale={1/spacing.x,1/spacing.y};
        field.resize(size_t(cols)*rows);
        Point limitX={.55f*spacing.x,.32f*spacing.x};
        Point limitY={.32f*spacing.y,.55f*spacing.y};
        auto steep=[](Point a,Point b,Point limit){
            return std::abs(a.x-b.x)>limit.x || std::abs(a.y-b.y)>limit.y;
        };
        bool fold=false;
        for(int y=0;y<rows;++y)for(int x=0;x<cols;++x){
            int i=y*cols+x;
            Point d=displacement({first.x+x*spacing.x,first.y+y*spacing.y});
            field[i]=d;
            if(!fold)fold=(x && steep(d,field[i-1],limitX)) || (y && steep(d,field[i-cols],limitY));
        }
        if(!fold)return;
        auto high=field;
        auto update=[&](int i,int j,Point limit){
            field[i].x=min(field[i].x,field[j].x+limit.x);
            field[i].y=min(field[i].y,field[j].y+limit.y);
            high[i].x=max(high[i].x,high[j].x-limit.x);
            high[i].y=max(high[i].y,high[j].y-limit.y);
        };
        for(int y=0;y<rows;++y){
            int i=y*cols;
            for(int j=i+1;j<i+cols;++j)update(j,j-1,limitX);
            for(int j=i+cols-2;j>=i;--j)update(j,j+1,limitX);
        }
        int n=cols*rows;
        for(int i=cols;i<n;++i)update(i,i-cols,limitY);
        for(int i=n-cols-1;i>=0;--i)update(i,i+cols,limitY);
        for(int i=0;i<n;++i){
            field[i].x=clamp(0.f,field[i].x,high[i].x);
            field[i].y=clamp(0.f,field[i].y,high[i].y);
        }
    }
    Point sample(Point q)const {
        float x=(q.x-start.x)*scale.x,y=(q.y-start.y)*scale.y;
        if(x<0 || y<0 || x>cols-1 || y>rows-1)return {};
        int i=min(int(x),cols-2),j=min(int(y),rows-2);
        const Point* row=field.data()+j*cols+i;
        x-=i;y-=j;
        auto mix=[](Point a,Point b,float t){
            return Point{a.x+(b.x-a.x)*t,a.y+(b.y-a.y)*t};
        };
        return mix(mix(row[0],row[1],x),mix(row[cols],row[cols+1],x),y);
    }
};

struct Segment {
    Point from,to,axis;
    float span,reach,strength;
    int type;
};
struct Subject {
    const Frame& frame;
    const WarpGrid* grid=nullptr;
    const Settings& s;
    const std::array<float,COUNT>& a;
    Point p[112]{},axis{},mid{},shoulder{},hip{},torso{},iris[2]{};
    float fw=0,fh=0,sw=0,hw=0,bodyLength=0,rad[2]{},span[2]{},from=0,to=0;
    // Extents are measured from the eyes, in eye-to-chin units.
    float headExpansion=0,headLeft=0,headRight=0,crown=0,neckEnd=0;
    float guardLeft=0,guardRight=0;
    Point headPivot{};
    bool headMatte=false;
    bool faceWarp=false,bodyWarp=false,paint=false,skinOps=false,hairOps=false,eyeOps=false;
    bool active=false,fullSkin=false;
    Segment bones[8]{};
    int boneCount=0;
    RGB reference{};
    struct SkinTap { int dx,dy;float weight; };
    using Kernel=std::array<SkinTap,36>;
    Kernel skinTaps{},bodyTaps{};
    std::vector<uint8_t> bodyMatte;
    float skinFallback=0;
    void prepareSkin(Kernel& kernel,float scale);
    void prepareBodySkin();
    template<bool body=false> RGB smoothSkin(RGB c,Point q)const;
    bool known(int i)const{return p[i].x!=0 || p[i].y!=0;}
    bool any(int lo,int hi)const{
        for(int i=lo;i<=hi;++i)if(a[i])return true;
        return false;
    }
    RGB at(int x,int y)const{
        return read(frame.data[clamp(y,0,frame.h-1)*frame.w+clamp(x,0,frame.w-1)]);
    }
    float mask(Point q,int k)const{
        return sampleMask(q,k<0?s.protect:s.semantic+k*512*512);
    }
    float sampleMask(Point q,const uint8_t* plane)const{
        float x=clamp(q.x*(512.f/frame.w)-.5f,0.f,511.f);
        float y=clamp(q.y*(512.f/frame.h)-.5f,0.f,511.f);
        int i=min(int(x),510),j=min(int(y),510);
        plane+=512*j+i;x-=i;y-=j;
        return ((plane[0]*(1-x)+plane[1]*x)*(1-y)+(plane[512]*(1-x)+plane[513]*x)*y)/255.f;
    }
    Subject(const Frame& source,const Settings& settings,const std::array<float,COUNT>& levels,
            const std::array<float,Settings::markCount>& marks):frame(source),s(settings),a(levels) {
        for(int i=0;i<112;i++)p[i]={marks[i*2]*source.w,marks[i*2+1]*source.h};
        mid=midpoint(p[0],p[1]);
        fw=length(p[2],p[3]);fh=length(mid,p[4]);
        if(fw<8 || fh<5 || !known(0) || !known(1) || !known(4))fw=0;
        else {
            axis=direction(mid,p[4]);
            for(int k=0;k<2;++k){
                int i=10+21*k;
                const Point* lid=p+i+5;
                span[k]=length(lid[0],lid[8]);
                float r=(length(p[i+1],p[i+3])+length(p[i+2],p[i+4]))*.25f;
                if(!known(i) || span[k]<=1 || r<=0 || length(lid[4],lid[12])<.14f*span[k])continue;
                r=clamp(r,.11f*span[k],.27f*span[k]);
                const int offset=IRIS_X+3*k;
                iris[k]={p[i].x+a[offset]*r,p[i].y+a[offset+1]*r};
                rad[k]=r*(1+.55f*a[offset+2]);
            }
            if(a[SKIN]>0){
                prepareSkin(skinTaps,fw);
                // A face detected in a crop may be absent in the low-resolution
                // segmentation of the entire frame.
                if(s.semantic){
                    float confidence=0;
                    for(int side:{-1,1})for(float x:{.15f,.25f})for(float y:{.23f,.39f})
                        confidence+=mask(moved(mid,axis,side*x*fw,y*fh),0);
                    skinFallback=1-smooth((confidence/8-.10f)/.32f);
                }
            }
            if(a[EVEN] || a[NECK_MATCH] || a[SHINE]){
                // Estimate chromaticity and luminance on both cheeks, weighting
                // open skin more strongly than specular or occluded patches.
                float weight=0;
                for(int side:{-1,1})for(int j=0;j<5;++j)for(int i=0;i<5;++i){
                    Point q=moved(mid,axis,side*(.16f+.028f*i)*fw,(.19f+.04f*j)*fh);
                    RGB color=at(int(q.x),int(q.y));
                    float w=.001f+4*color.y()*(1-color.y())*(s.semantic?mask(q,0):1.f);
                    reference=reference+color*w;weight+=w;
                }
                reference=reference*(1.f/weight);
            }
        }
        if(known(6) && known(7)){
            shoulder=midpoint(p[6],p[7]);sw=length(p[6],p[7]);
            Point left=p[6].x<p[7].x?p[6]:p[7],right=p[6].x<p[7].x?p[7]:p[6];
            torso={left.y-right.y,right.x-left.x};
            if(sw>0)torso={torso.x/sw,torso.y/sw};
        }
        if(known(8) && known(9)){
            hip=midpoint(p[8],p[9]);hw=length(p[8],p[9]);
            if(sw>5 && hw>5 && length(shoulder,hip)>10){
                bodyLength=length(shoulder,hip);
                torso=direction(shoulder,hip);
            }
        }
        auto segment=[&](int i,int j,float amount,float reach,int kind){
            if(!known(i) || !known(j))return;
            float n=length(p[i],p[j]);
            if(n<4)return;
            float width=clamp(reach,n*.26f,n*.64f)*(1+.45f*a[REACH]);
            bones[boneCount++]={p[i],p[j],direction(p[i],p[j]),n,width,clamp(amount,-.38f,.48f),kind};
        };
        for(int i=0;i<2;++i){
            int arm=p[6+i].x>p[7-i].x,leg=p[8+i].x>p[9-i].x;
            float arms=a[ARM]+a[LEFT_ARM+arm];
            segment(6+i,52+i,.33f*(arms+a[BICEPS]),sw*.34f,0);
            segment(52+i,54+i,.26f*(arms+a[FOREARM]),sw*.255f,1);
            segment(8+i,56+i,.33f*(a[THIGH]+a[LEFT_THIGH+leg]),hw*.61f,2);
            segment(56+i,58+i,.31f*(a[CALF]+a[LEFT_CALF+leg]),hw*.43f,3);
            if(known(8+i) && known(56+i) && known(58+i)){
                float upper=p[8+i].y,lower=p[58+i].y;
                if(!to){from=upper;to=lower;}
            }
        }
        if(a[STRETCH_FROM])from=a[STRETCH_FROM]*frame.h;
        if(a[STRETCH_TO])to=a[STRETCH_TO]*frame.h;
        if(fw && known(2) && known(3) && a[SMALL_HEAD]>0)prepareHead();
        faceWarp=fw && (a[FACE]||any(EYE_SIZE,NOSE)||any(SMALL_FACE,TIP_POS)||any(MOUTH_SIZE,LIP_POS)
                ||any(SYMMETRY,ASYMMETRY)||a[PUPIL]||a[VOLUME]||a[FLUFF]);
        bodyWarp=(sw || boneCount) && (a[BODY]||any(WAIST,CALF)||any(NECK_LEN,RIGHT_CALF));
        eyeOps=fw && (a[EYES]||(a[GLINT]&&a[SPARK])||(a[LENS]&&a[IRIS])||
            any(IRIS_DETAIL,SCLERA)||any(CIRCLES,LASHES));
        if(a[BODY_SKIN]>0 && s.semantic && (fw || sw || boneCount))prepareBodySkin();
        fullSkin=a[EVEN]||a[REDNESS]||a[YELLOW]||a[BRIGHTEN];
        skinOps=fw && any(EVEN,NECK_LINES);
        hairOps=fw && (a[FLYAWAY]||any(DYE,STRANDS));
        paint=(fw && a[SKIN]>0)||!bodyMatte.empty()||skinOps||hairOps||eyeOps||fullSkin||
            (fw && (a[TEETH]||a[BRIDGE_LIGHT]||a[LIGHT_AMOUNT]||any(LIP_COLOR,LIP_GLOSS)||any(BLUSH,HIGHLIGHT)));
        active=warpsHead()||bodyWarp||paint;
    }
    // Include unedited people in the ownership test. Two neighbours must not
    // both pull or paint the same pixel in a group photo.
    float distance(Point q,bool includeShoulders)const{
        float d=1000;
        if(fw)d=sq((q.x-mid.x)/fw)+sq((q.y-mid.y)/(fh*1.55f));
        if(bodyLength)d=min(d,lineDistance2(q,shoulder,hip)/sq(max(sw,hw)));
        else if(includeShoulders && sw>5)d=min(d,lineDistance2(q,p[6],p[7])/sq(.64f*sw));
        for(int i=0;i<boneCount;i++){
            const auto& b=bones[i];
            // Ownership must not move when the brush influence width changes.
            float reach=b.reach/(1+.45f*a[REACH]);
            d=min(d,lineDistance2(q,b.from,b.to)/sq(reach*1.35f));
        }
        return d;
    }
    bool warpsHead()const{return faceWarp || headExpansion>0;}
    void prepareHead();
    float headCoverage(Point q)const{
        float person=mask(q,4);
        return person>=.95f?person:max(person,mask(q,7));
    }
    Point warpBody(Point q)const;
    Point warpHead(Point q)const;
    Point warpFace(Point q)const;
    RGB skin(RGB c,Point q,float x,float y,float alpha,float neck)const;
    RGB eyes(RGB c,Point q,int k)const;
    RGB light(RGB c,float x,float y,float alpha)const;
    RGB finish(RGB c,Point q)const;
    Point displacement(Point q)const {
        Point r=bodyWarp?warpBody(q):q;
        const auto beforeHead=r;
        if(headExpansion>0)r=warpHead(r);
        const bool movingHead=r.x!=beforeHead.x || r.y!=beforeHead.y;
        if(faceWarp)r=warpFace(r);
        float dx=r.x-q.x,dy=r.y-q.y;
        if(!dx && !dy)return {};
        float amount=s.protect?1-mask(q,-1):1;
        if(!a[UNLOCK] && s.semantic && (!movingHead || headMatte)){
            // Keep a narrow transition strip at the silhouette. The slope
            // bound above prevents the strip from repeating a background edge.
            auto coverage=[&](Point pt){return movingHead?headCoverage(pt):mask(pt,4);};
            float person=coverage(q);
            if(person<.95f){
                person=max(person,coverage(r));
                person=max(person,coverage({q.x-dx,q.y-dy}));
                person=max(person,.72f*coverage({q.x-2*dx,q.y-2*dy}));
            }
            amount*=smooth(person*1.35f);
        }
        return {dx*amount,dy*amount};
    }
    void warp(float& u,float& v)const {
        if(!grid || (!warpsHead() && !bodyWarp))return;
        Point q{u+.5f,v+.5f};
        Point d=grid->sample(q);
        if(s.protect && mask(q,-1)>.999f)return;
        u+=d.x;v+=d.y;
    }
};

Point Subject::warpBody(Point q)const {
    const float reach=1+.45f*a[REACH];
    Point r=q;
    if(a[LEG_LEN] && to>from+6){
        // Stretch between two movable guides. Translate the rigid ends
        // instead of stretching shoes or the torso, then taper at the edges.
        float cx=hw?hip.x:shoulder.x;
        float half=max({1.45f*hw,sw,(to-from)*.42f})*reach;
        float t=unit((q.y-from)/(to-from));
        float band=smooth((q.y-from+.36f*(to-from))/(.36f*(to-from)))*
                   smooth((to+.32f*(to-from)-q.y)/(.32f*(to-from)));
        float edge=smooth(min(q.y,frame.h-q.y)/(.10f*(to-from)));
        r.y+=(.5f-t)*(to-from)*.105f*band*edge*a[LEG_LEN]*smooth((1-std::abs(q.x-cx)/half)*2.6f);
    }
    // Keep the arm/leg field perpendicular to each bone. The nearest limb
    // owns overlaps, even if the other side has a stronger adjustment.
    float best=1,next=1,dx=0,dy=0;
    for(int i=0;i<boneCount;++i){
        const auto& b=bones[i];
        float t=along(q,b.from,b.axis)/b.span;
        if(t<=0 || t>=1)continue;
        float x=across(q,b.from,b.axis),d=sq(x/b.reach);
        if(d>=best){next=min(next,d);continue;}
        next=best;best=d;
        float strength=b.strength*fade(sq(2*t-1));
        if(b.type==3){
            strength+=.32f*a[ANKLE]*fade(sq((t-.865f)/.17f));
            strength+=.31f*a[LEG_FORM]*(fade(sq((t-.35f)/.35f))-.46f*fade(sq((t-.74f)/.26f)));
        }
        float delta=x*fade(d)*strength;
        dx=delta*b.axis.y;dy=-delta*b.axis.x;
    }
    float separation=smooth((next-best-.025f)*4);
    r.x+=dx*separation;r.y+=dy*separation;
    if(a[KNEE])for(int i=0;i<2;++i){
        if(!known(8+i)||!known(56+i)||!known(58+i))continue;
        Point axisLeg=direction(p[8+i],p[58+i]);
        float n=min(length(p[8+i],p[56+i]),length(p[56+i],p[58+i]));
        if(n<4)continue;
        float t=oval(across(q,p[56+i],axisLeg),along(q,p[56+i],axisLeg),n*.46f*reach,n*.68f);
        r=moved(r,axisLeg,0,.116f*n*a[KNEE]*t);
    }
    if(sw>5 && (any(SHOULDERS,SHOULDER_TILT)||a[POSTURE])){
        float x=(q.x-shoulder.x)/sw,y=(q.y-shoulder.y)/sw;
        float ends=oval((std::abs(x)-.49f),y,.54f*reach,.46f);
        r.x-=a[SHOULDERS]*sw*.12f*x*ends;
        r.y-=sw*(a[SHOULDER_SLOPE]*.063f*ends+a[SHOULDER_TILT]*.145f*x*ends);
        float trap=oval(std::abs(x)-.30f,y+.114f,.27f*reach,.22f);
        r.y-=sw*a[TRAPEZIUS]*.055f*trap;
    }
    if(fw && sw>5 && (a[NECK_LEN]||a[NECK_WIDTH])){
        Point n=direction(p[4],shoulder),start=midpoint(p[4],shoulder);
        float x=across(q,start,n),y=along(q,start,n);
        float size=max(fh*.48f,length(p[4],shoulder)*.95f);
        r=moved(r,n,x*.29f*a[NECK_WIDTH]*oval(x,y,.47f*fw*reach,size),
            -a[NECK_LEN]*y*.32f*oval(x,y,.73f*fw*reach,size*1.5f));
    }
    if(bodyLength && (a[BODY]||a[WAIST]||any(BACK,HIPS))){
        float x=across(q,shoulder,torso),t=along(q,shoulder,torso)/bodyLength;
        float width=max(.85f*sw,hw*1.05f)*reach;
        float k=x*fade(sq(x/width))*(.235f*a[BODY]*fade(sq((t-.72f)/.72f))+
                          .335f*a[WAIST]*fade(sq((t-.66f)/.34f))+
                          .24f*a[BACK]*fade(sq((t-.235f)/.31f))+
                          .32f*a[BELLY]*fade(sq((t-.80f)/.25f))-
                          .27f*a[PELVIS]*fade(sq((t-1.01f)/.27f)));
        k+=a[POSTURE]*sw*.088f*oval(x,t-.08f,width*1.3f,.86f);
        float z=.068f*a[WAISTLINE]*oval(x,t-.63f,width,.41f)+
                .074f*a[HIPS]*oval(x,t-1.135f,width,.31f)-
                .18f*a[TORSO]*(t-.52f)*oval(x,t-.52f,width*1.5f,.93f);
        r=moved(r,torso,k,z*bodyLength);
    }
    return r;
}

void Subject::prepareHead(){
    const float shrink=.12f*unit(a[SMALL_HEAD]);
    headExpansion=shrink/(1-shrink);
    neckEnd=sw>5?clamp(along(shoulder,mid,axis)/fh,1.18f,1.44f):1.35f;

    // In profile the eyes and nose move towards the front of the skull,
    // while the projected cheek span collapses. Estimate the missing depth
    // from the opposite offsets of the cheek midpoint and nose (slot 60).
    const float cheeks=across(midpoint(p[2],p[3]),mid,axis)/fh;
    const float nose=known(60)?across(p[60],mid,axis)/fh:0;
    const float headRear=clamp(1.65f*cheeks-.65f*nose,-.80f,.80f);
    const float radius=max(.96f,.66f*fw/fh);
    headLeft=radius+max(-headRear,-.42f*headRear);
    headRight=radius+max(headRear,.42f*headRear);
    const float forehead=known(111)?-along(p[111],mid,axis)/fh:.64f;
    crown=clamp(forehead+.54f,1.08f,1.32f);

    if(s.semantic){
        // Trace connected runs outwards, once per render. The second longest
        // of five parallel rays ignores a single stray strand or raised hand.
        // Stop at gaps and reject runs that never meet a real boundary.
        auto extent=[&](float dx,float dy,float cx){
            std::array<float,5> ends{};
            for(int i=0;i<5;++i){
                float x=cx+(i-2)*.19f*dy,y=dx?-.16f+(i-2)*.19f:0;
                int gap=0;
                for(int j=0;j<75;++j){
                    float t=j*.04f;
                    Point q=moved(mid,axis,(x+t*dx)*fh,(y+t*dy)*fh);
                    if(q.x<0 || q.y<0 || q.x>=frame.w || q.y>=frame.h)break;
                    // Avoid tracing along an arm touching the temple. Skin
                    // labels are less reliable behind the ear in profile.
                    if(dx && dx*headRear<.30f && t>.80f && mask(q,6)>.65f)break;
                    if(headCoverage(q)>.42f){
                        ends[i]=t;
                        gap=0;
                    }else if(++gap==3)break;
                }
                if(ends[i]>=2.92f)ends[i]=0;
            }
            std::sort(ends.begin(),ends.end());
            return ends[3];
        };
        const float left=extent(-1,0,0),right=extent(1,0,0);
        const float top=extent(0,-1,clamp((right-left)*.5f,-1.f,1.f));
        // A missing segmentation can leave just a synthetic face ellipse.
        // Clipping to it would freeze the entire back of the head again.
        headMatte=top>.78f || left+right>1.08f*fw/fh;
        if(headMatte){
            headLeft=max(headLeft,min(left+.10f,2.50f));
            headRight=max(headRight,min(right+.10f,2.50f));
            crown=max(crown,min(top+.10f,1.90f));
            // A second patch of body skin beside the face is commonly a
            // hand. Use a single soft guard per side, never a per-pixel skin
            // cutout: a patchy skin estimate would leave dents in the hair.
            auto hand=[&](float side){
                if(a[UNLOCK] || side*headRear>=.30f)return 0.f;
                float skin=0;
                for(int i=-2;i<=2;++i)for(int j=0;j<3;++j){
                    Point q=moved(mid,axis,side*(radius+.10f*j)*fh,i*.17f*fh);
                    if(q.x>=0 && q.y>=0 && q.x<frame.w && q.y<frame.h)skin+=mask(q,6);
                }
                return smooth((skin-2)/5)*(1-smooth((side*headRear-.12f)/.18f));
            };
            guardLeft=hand(-1);
            guardRight=hand(1);
        }
    }
    // A raised hand or asymmetrical hair must not move a frontal face sideways.
    const float center=clamp((headRight-headLeft)*.5f,min(0.f,headRear),max(0.f,headRear));
    headPivot=moved(mid,axis,center*.80f*fh,.80f*fh);
}

// Scale the whole skull about a point above the neck before adjusting the
// individual features. Start feathering outside the hair, not at the cheeks.
Point Subject::warpHead(Point q)const {
    const float y=along(q,mid,axis)/fh;
    if(y<=-crown-.72f || y>=neckEnd)return q;
    const float x=across(q,mid,axis)/fh;
    const float side=x<0?headLeft:headRight;
    const float width=side*(1-.36f*smooth((y-.44f)/.66f));
    if(std::abs(x)>=width+.66f)return q;
    float weight=smooth((width+.66f-std::abs(x))/.66f)*smooth((y+crown+.72f)/.72f)*
                 smooth((neckEnd-y)/(neckEnd-.91f));
    const float guard=x<0?guardLeft:guardRight;
    if(guard>0){
        const float outer=smooth((std::abs(x)-max(.58f,.47f*fw/fh))/.38f);
        weight*=1-guard*outer*smooth((y+.80f)/.58f);
    }
    const float dx=(q.x-headPivot.x)*headExpansion*weight;
    const float dy=(q.y-headPivot.y)*headExpansion*weight;
    // A cropped crown or ear has no source outside the frame. Dissolve the
    // pull near that edge before clamping can smear the outer row of pixels.
    auto edge=[](float pos,float delta,int size){
        float room=delta<0?pos-.5f:size-.5f-pos;
        return smooth(room/max(.01f,3*std::abs(delta)));
    };
    const float f=min(edge(q.x,dx,frame.w),edge(q.y,dy,frame.h));
    return {q.x+dx*f,q.y+dy*f};
}

Point Subject::warpFace(Point q)const {
    const float x=across(q,mid,axis)/fw,y=along(q,mid,axis)/fh;
    if(std::abs(x)>1.3f || y<-1.74f || y>1.5f)return q;
    float ax=std::abs(x);
    float dx=x*(.17f*a[FACE]*fade(sq(x/.91f))*fade(sq((y-.51f)/.65f))+
                .225f*a[JAW]*fade(sq(x/.75f))*fade(sq((y-.73f)/.35f))+
                (.105f*a[SMALL_FACE]-.144f*a[FACE_WIDTH])*oval(x,y-.18f,1.f,1.23f)-
                .186f*a[CHEEKBONE]*oval(ax-.42f,y-.23f,.36f,.38f)-
                .14f*a[TEMPLE]*oval(ax-.41f,y+.19f,.32f,.41f)-
                .27f*a[CHIN_WIDTH]*oval(x,y-.88f,.48f,.32f));
    float dy=-.098f*a[CHIN]*oval(x,y-.94f,.42f,.42f)+
        (y-.18f)*(.09f*a[SMALL_FACE]-.126f*a[FACE_HEIGHT])*oval(x,y-.18f,.89f,1.32f)+
        .094f*a[FOREHEAD]*oval(x,y+.54f,.68f,.49f)+
        .088f*a[DOUBLE_CHIN]*oval(x,y-1.08f,.60f,.29f);
    if(a[HAIRLINE]||a[VOLUME]||a[FLUFF]){
        float hairTop=known(111)?along(p[111],mid,axis)/fh:-.61f;
        dy+=a[HAIRLINE]*.084f*oval(x,y-hairTop,.64f,.35f);
        dy+=a[VOLUME]*.099f*oval(x,y-hairTop+.21f,.94f,.77f);
        dx-=x*.128f*a[FLUFF]*oval(ax-.56f,y+.22f,.55f,1.23f);
    }
    if(a[SYMMETRY]){
        // Only move misaligned features, never replace either side with a mirror.
        float tilt=along(p[0],p[1],axis)/fh;
        dy-=a[SYMMETRY]*clamp(tilt,-.09f,.09f)*x*2.1f*oval(x,y,.72f,.50f);
        dx+=a[SYMMETRY]*clamp(across(p[60],mid,axis)/fw,-.045f,.045f)*oval(x,y-.39f,.42f,.45f);
        dx+=a[SYMMETRY]*clamp(across(p[5],mid,axis)/fw,-.04f,.04f)*oval(x,y-.62f,.43f,.24f);
    }
    if((a[NOSE] || any(NOSTRIL,TIP_POS)) && known(60)){
        float u=across(q,p[60],axis)/fw,v=along(q,p[60],axis)/fw;
        float tip=oval(u,v,.13f,.115f);
        dx+=u*(.29f*a[NOSE]*oval(u,v,.185f,.22f)-.32f*a[NOSTRIL]*oval(u,v-.029f,.206f,.108f)
            -.30f*a[BRIDGE_WIDTH]*oval(u,v+.118f,.134f,.216f)-.26f*a[NOSE_TIP]*tip);
        dy-=((.26f*a[NOSE_TIP]*v+.023f*a[TIP_POS])*tip+
              .042f*a[NOSE_LEN]*oval(u,v,.207f,.30f))*fw/fh;
    }
    if(any(MOUTH_SIZE,LIP_POS) && known(5)){
        float u=across(q,p[5],axis)/fw,v=along(q,p[5],axis)/fw;
        float edge=known(61)?clamp(length(p[61],p[71])/(2*fw),.064f,.27f):.16f;
        float lips=oval(u,v,edge*2.22f,.147f);
        dx-=u*.245f*a[MOUTH_SIZE]*lips;
        float z=-v*(.25f*a[MOUTH_SIZE]+.34f*a[LIP_THICK])*lips-
            .017f*a[LOWER_LIP]*oval(u,v-.043f,edge*1.18f,.067f)+
            .017f*a[UPPER_LIP]*oval(u,v+.036f,edge*1.18f,.060f)+
            .030f*a[SMILE]*oval(std::abs(u)-edge,v,.139f,.113f)-
            .037f*a[PHILTRUM]*oval(u,v+.046f,.179f,.166f)-
            .035f*a[LIP_POS]*oval(u,v,.33f,.182f);
        dy+=z*fw/fh;
    }
    Point r=moved(q,axis,fw*clamp(dx,-.115f,.115f),fh*clamp(dy,-.14f,.14f));
    if(a[EYE_SIZE] || a[EYE_GAP] || any(EYE_WIDTH,ASYMMETRY) || a[PUPIL]){
        for(int k=0;k<2;++k){
            if(rad[k]<=0 || a[LEFT_GAIN+k]<=-1)continue;
            float u=across(r,p[k],axis)/fw,v=along(r,p[k],axis)/fw;
            float side=k?1.f:-1.f;
            float weight=oval(u,v,.23f,.185f);
            if(!weight)continue;
            float size=.30f*a[EYE_SIZE]+side*.145f*a[ASYMMETRY];
            float move=(rad[0] && rad[1])?-side*a[EYE_GAP]*.041f:0.f;
            float corner=side*span[k]*.47f/fw;
            float ox=(move-u*(size+.28f*a[EYE_WIDTH]))*weight-
                .021f*side*a[CANTHUS]*oval(u-corner,v,.11f,.083f);
            float oy=-v*(size+.32f*a[EYE_HEIGHT])*weight+
                .024f*a[TILT]*oval(u-corner,v,.111f,.105f)+
                .011f*a[TOP_LID]*oval(u,v+.029f,.137f,.059f)-
                .010f*a[BOTTOM_LID]*oval(u,v-.029f,.137f,.056f);
            float gain=1+a[LEFT_GAIN+k];
            r=moved(r,axis,fw*clamp(ox*gain,-.062f,.062f),fw*clamp(oy*gain,-.04f,.04f));
            if(a[PUPIL]){
                float scale=a[PUPIL]*.35f*gain*oval(r.x-iris[k].x,r.y-iris[k].y,rad[k],rad[k]);
                r.x-=(r.x-iris[k].x)*scale;r.y-=(r.y-iris[k].y)*scale;
            }
        }
    }
    return r;
}

void Subject::prepareSkin(Kernel& kernel,float scale){
    const int mode=clamp(int(a[SKIN_MODE]*100+.5f),0,2);
    // Sample in subject units. The same physical scale must cover uneven skin in
    // the 560 px quick preview, the regular preview and the original image.
    const float radius=max(2.5f,scale*(mode==1?.073f:mode==2?.035f:.052f));
    int n=0;
    auto ring=[&](int count,float scale,float phase,float weight){
        for(int i=0;i<count;++i){
            float angle=(i+phase)*6.2831853f/count;
            kernel[n++]={int(std::round(radius*scale*std::cos(angle))),
                           int(std::round(radius*scale*std::sin(angle))),weight};
        }
    };
    ring(8,.24f,0,1);
    ring(12,.57f,.5f,.84f);
    ring(16,1,.25f,.55f);
}

void Subject::prepareBodySkin(){
    // Build a per-person selection once at the segmentation resolution.
    // Channel 6 is shared by every person, so require nearby landmarks as
    // well. Arm and leg pairs still work when the hips or face are missing.
    float scale=max(sw*.48f,hw*.62f);
    if(scale<5){
        scale=fw;
        for(int j=0;j<boneCount;j++)scale=max(scale,bones[j].span*.72f);
    }
    prepareSkin(bodyTaps,scale);
    constexpr int n=512*512;
    bodyMatte.resize(n);
    for(int i=0;i<n;i++){
        const uint8_t* m=s.semantic+i;
        int skin=s.smoothingMask?s.smoothingMask[i]:m[6*n];
        if(skin<=48)continue;
        int protect=max({m[0],m[5*n],m[7*n]}); // face, background, hair
        float visible=smooth((min(skin,255-protect)-48)/142.f);
        if(!visible)continue;
        Point q{(i%512+.5f)*(frame.w/512.f),(i/512+.5f)*(frame.h/512.f)};
        float affinity=0;
        if(fw){
            float x=across(q,mid,axis)/fw,y=along(q,mid,axis)/fh;
            visible*=smooth((sq(x/.51f)+sq((y-.185f)/.86f)-.98f)*5);
            affinity=smooth((1-sq(x/.42f)-sq((y-1.32f)/.64f))*2.5f);
            // A close crop may contain only one face and its raised arms,
            // without the shoulder joints. Never infer arms this way in a group.
            if(!sw && !boneCount && s.people.size()<=1)
                affinity=max(affinity,.74f*smooth((1-sq(x/1.95f)-sq((y-1.25f)/2.15f))*2.5f));
        }
        if(sw>5){
            float d=lineDistance2(q,p[6],p[7])/sq(.44f*sw);
            affinity=max(affinity,smooth((1-d)*2.5f));
        }
        if(bodyLength){
            float d=lineDistance2(q,shoulder,hip)/sq(.71f*max(sw,hw));
            affinity=max(affinity,smooth((1-d)*2.5f));
        }
        for(int j=0;j<boneCount && affinity<1;j++){
            const auto& b=bones[j];
            float reach=b.reach/(1+.45f*a[REACH]);
            float d=lineDistance2(q,b.from,b.to)/sq(1.05f*reach);
            affinity=max(affinity,smooth((1-d)*2.5f));
        }
        bodyMatte[i]=uint8_t(visible*affinity*255+.5f);
    }
}

template<bool body> RGB Subject::smoothSkin(RGB c,Point q)const {
    const int mode=clamp(int(a[SKIN_MODE]*100+.5f),0,2);
    const int ix=int(q.x),iy=int(q.y);
    const float range=mode==1?13.f:mode==2?38.f:22.f;
    RGB sum{};
    float weights=0;
    for(auto tap:(body?bodyTaps:skinTaps)){
        int x=ix+tap.dx,y=iy+tap.dy;
        if constexpr(body){
            // Exclude nearby fabric even if it has the same colour as skin.
            int mx=clamp(int((x+.5f)*(512.f/frame.w)),0,511);
            int my=clamp(int((y+.5f)*(512.f/frame.h)),0,511);
            if(bodyMatte[my*512+mx]<64)continue;
        }
        RGB b=at(x,y);
        RGB d=c-b;
        // Reject strong colour transitions (lashes, nostrils, contours)
        // while allowing faint mottling to average over a wider support.
        float w=tap.weight/(1+sq(range*(sq(d.r)+sq(d.g)+sq(d.b))));
        sum=sum+b*w;
        weights+=w;
    }
    if(weights<=0)return c;
    RGB base=sum*(1/weights);
    float red=(c.r-c.g)-(base.r-base.g);
    float protect=1-a[MOLES]*smooth((base.y()-c.y()-.025f)*15)*smooth((.11f-red)*13);
    RGB fine=c-(at(ix-1,iy)+at(ix+1,iy)+at(ix,iy-1)+at(ix,iy+1))*.25f;
    float preserve=mode==1?0:mode==2?.28f:.09f;
    float t=unit(a[body?BODY_SKIN:SKIN]);
    float gain=t*(1.5f-.5f*t)*(mode==1?.99f:.94f);
    // A few isolated skin-coloured taps in a high-contrast fabric pattern
    // are not enough to smooth the fabric. Ease in over coherent patches.
    float support=body?smooth((weights-7.5f)/9.f):smooth(weights*.25f);
    return lerp(c,base+fine*preserve,gain*protect*support);
}

// Frequency separation uses an edge-aware base, a small high-frequency
// residual and an independent colour estimate. Preserve eyelashes, lip edges,
// and natural darker marks when their protection control is enabled.
RGB Subject::skin(RGB c,Point q,float x,float y,float alpha,float neck)const {
    if(alpha<=0 && neck<=0)return c;
    float amount=max(alpha,neck);
    float l=unit(c.y());
    float face=alpha/amount;
    if((alpha>0 && (a[PORES]||a[BLEMISH]||a[WRINKLE]||a[FOLD])) ||
            (neck>0 && a[NECK_LINES])){
        int mode=clamp(int(a[SKIN_MODE]*100+.5f),0,2);
        int step=max(1,int(fw*(mode==1?.010f:.0068f)+.5f));
        int ix=int(q.x),iy=int(q.y);
        RGB sum{},ring{};
        float weights=0,outer=0;
        // Avoid letting the central pixel dominate the estimate on a spot.
        for(int j=-2;j<=2;++j)for(int i=-2;i<=2;++i){
            if(!i && !j)continue;
            RGB b=at(ix+step*i,iy+step*j);
            RGB d=c-b;
            float q2=sq(d.r)+sq(d.g)+sq(d.b);
            float f=(1.f-.064f*(i*i+j*j))/(1+(mode==1?25.f:64.f)*q2);
            sum=sum+b*f;weights+=f;
            if(std::abs(i)==2 || std::abs(j)==2){
                float w=1/(1+7*q2);
                ring=ring+b*w;outer+=w;
            }
        }
        RGB base=sum*(1/weights);
        ring=ring*(1/outer);
        int small=max(1,step/2);
        RGB fine=c-(at(ix-small,iy)+at(ix+small,iy)+at(ix,iy-small)+at(ix,iy+small))*.25f;
        float dark=ring.y()-l;
        float red=(c.r-c.g)-(ring.r-ring.g);
        float protect=1-a[MOLES]*smooth((dark-.025f)*15)*smooth((.11f-red)*13);
        float spot=smooth((red-.016f)*15)+.72f*smooth((dark-.033f)*14);
        float blemish=face*a[BLEMISH]*unit(spot)*smooth((.35f-std::abs(dark))*8);
        float wrinkle=face*a[WRINKLE]*smooth((base.y()-l+.001f)*27);
        float fold=face*a[FOLD]*oval(std::abs(x)-.105f-.36f*(y-.38f),y-.54f,.09f,.295f);
        float neckline=(1-face)*a[NECK_LINES]*smooth((base.y()-l+.006f)*21);
        float blur=unit(wrinkle*.78f+neckline*.94f+fold*.62f);
        RGB smoothColor=lerp(c,base,blur);
        float preserve=(mode==2?.62f:mode==0?.18f:0)*blur+face*a[PORES]*.86f;
        smoothColor=lerp(smoothColor+fine*preserve,ring,blemish*.91f);
        smoothColor=smoothColor+grey(fold*(.035f+.35f*max(0.f,dark))+.018f*neckline);
        c=lerp(c,smoothColor,protect);
    }
    if(a[EVEN] && fw){
        RGB chroma=reference-grey(reference.y());
        RGB target=grey(c.y()+clamp(reference.y()-l,-.13f,.13f)*.25f)+chroma;
        c=lerp(c,target,.53f*a[EVEN]);
    }
    if(a[NECK_MATCH] && neck && fw){
        float d=clamp(reference.y()-l,-.18f,.18f);
        RGB target=reference+grey(l-reference.y()+d*.68f);
        c=lerp(c,target,.72f*a[NECK_MATCH]*neck/amount);
    }
    if(a[SHINE] && face){
        float hot=smooth((l-reference.y()-.035f)*4.2f);
        c=lerp(c,reference+grey((l-reference.y())*.35f),face*a[SHINE]*hot*.77f);
    }
    return c;
}

RGB Subject::eyes(RGB c,Point q,int k)const {
    const float gain=1+a[LEFT_GAIN+k];
    const float radius=rad[k];
    if(radius<=.3f || gain<=0)return c;
    float u=across(q,p[k],axis)/span[k],v=along(q,p[k],axis)/span[k];
    if(std::abs(u)>.99f || v<-.65f || v>.86f)return c;
    const Point* lid=p+15+21*k;
    const bool open=inside(lid,16,q);
    if(!open){
        if(a[LASHES]){
            float d=1.e10f;
            for(int i=0;i<8;i++)d=min(d,lineDistance2(q,lid[i],lid[i+1]));
            c=c*(1-.50f*unit(gain*a[LASHES])*fade(d/sq(.060f*span[k])));
        }
        if(v>0){
            float h=along(lid[12],p[k],axis)/span[k];
            float below=v-h;
            float dark=oval(u,below-.27f,.87f,.43f)*smooth(below*15);
            float bag=oval(u,below-.205f,.67f,.16f);
            float ridge=oval(u,below-.105f,.55f,.11f);
            float strength=unit(a[CIRCLES]*gain)*dark;
            c=c+(RGB{.15f,.122f,.092f}*(1-unit(c.y())))*strength;
            if(a[PUFFINESS] && bag>0){
                int dy=max(1,int(.13f*span[k]));
                RGB avg=(at(int(q.x),int(q.y)-dy)+at(int(q.x),int(q.y)+dy))*.5f;
                c=lerp(c,avg+grey(.018f),.63f*bag*unit(a[PUFFINESS]*gain));
            }
            c=c+grey((ridge*.081f-bag*.042f)*unit(a[UNDER_EYE]*gain));
        }
        return c;
    }
    float dx=(q.x-iris[k].x)/radius,dy=(q.y-iris[k].y)/radius;
    float d=dx*dx+dy*dy;
    if(a[EYES]){
        float w=unit(a[EYES]*gain)*oval(u,v,.84f,.47f)*(.38f+.62f*fade(d*.6f));
        c=c+(c*.39f+RGB{.035f,.04f,.055f})*w;
    }
    if(a[SCLERA]){
        float w=unit(a[SCLERA]*gain)*smooth((d-.94f)*2.4f)*smooth((c.y()-.12f)*4);
        c=lerp(c,grey(c.y()+.125f*(1-c.y()))+RGB{-.008f,0,.01f},.80f*w);
    }
    if(d>=1.06f)return c;
    float edge=unit((1.04f-d)*7);
    if(a[IRIS_DETAIL]){
        int ix=int(q.x),iy=int(q.y),step=max(1,int(radius*.18f));
        RGB low=(at(ix-step,iy)+at(ix+step,iy)+at(ix,iy-step)+at(ix,iy+step))*.25f;
        c=c+((c-low)*1.25f+grey(.079f*unit((d-.10f)*5)-.023f))*unit(a[IRIS_DETAIL]*gain)*edge;
    }
    if(a[LENS] && a[IRIS]){
        constexpr RGB shades[]={{0,0,0},{.72f,.45f,.22f},{.43f,.58f,.65f},{.37f,.55f,.42f},{.56f,.52f,.60f},{.42f,.28f,.2f}};
        float w=unit((d-.1f)*6)*edge*unit(a[IRIS]*gain);
        RGB tint=shades[clamp(int(a[LENS]),1,5)];
        float texture=.28f+1.25f*c.y()+.10f*std::sin(47*std::atan2(dy,dx)+3*d);
        c=lerp(c,tint*texture,w*.8f);
    }
    if(a[GLINT] && a[SPARK]){
        float x=dx-.74f*a[GLINT_X],y=dy-.74f*a[GLINT_Y];
        float size=1+.72f*a[GLINT_SIZE],soft=a[GLINT_SOFT];
        float i=(x+.27f)/size,j=(y+.32f)/size,g=0;
        switch(int(a[GLINT])){
            case 1:g=fade((i*i+j*j)/.084f)+.63f*fade((sq(i-.57f)+sq(j-.34f))/.025f);break;
            case 2:g=unit((.32f-std::abs(i))*15)*unit((.29f-std::abs(j))*15)*
                     (.25f+.75f*unit((min(std::abs(i),std::abs(j))-.02f)*25));break;
            case 3:g=fade(sq((std::sqrt(sq(x)+sq(y))/size-.57f)/.14f))*.86f;break;
            case 4:g=fade(sq(i/.11f)+sq(j/.44f))+fade(sq(i/.42f)+sq(j/.11f))+.6f*fade((i*i+j*j)/.044f);break;
        }
        float haze=int(a[GLINT])==3?fade(sq((std::sqrt(sq(x)+sq(y))/size-.57f)/.32f)):oval(i,j,.55f,.55f);
        g=g*(1-.77f*soft)+.52f*haze*soft;
        c=lerp(c,{1.f,.99f,.96f},unit(g)*unit(a[SPARK]*gain)*edge);
    }
    return c;
}

RGB Subject::light(RGB c,float x,float y,float alpha)const {
    if(!a[LIGHT_AMOUNT] || !alpha)return c;
    // Approximate the face as a rounded surface, preserving local contrast and
    // suppressing highlights on the nose. This is directional 2-D relighting.
    int mode=clamp(int(a[LIGHT_KIND]*100+.5f),0,6);
    float size=1+.57f*a[LIGHT_SIZE],soft=a[LIGHT_SOFT];
    float u=x/.55f,v=(y-.18f)/.92f;
    float z=std::sqrt(unit(1-sq(u)-sq(v)));
    float dx=a[LIGHT_X],dy=a[LIGHT_Y],warm=a[LIGHT_WARM];
    if(mode==1)dx-=.80f;
    if(mode==2)dy-=.85f;
    if(mode==3){dx-=1;dy-=.48f;}
    if(mode==6){dx+=.65f;dy-=.54f;warm+=.7f;}
    float beam=unit((z+dx*u+dy*v)/std::sqrt(1+sq(dx)+sq(dy)));
    float fall=oval(u-dx*.47f,v-dy*.47f,1.58f*size,1.79f*size);
    float amount=.42f*beam+.58f*fall;
    float shadow=0;
    switch(mode){
        case 1:amount=.78f*beam+.48f*fall;shadow=.12f*(1-beam);break;
        case 2:amount=.9f*beam+.43f*fall;shadow=.31f*oval(x,y-.47f,.105f,.089f);break;
        case 3:{
            float triangle=oval(x+dx*.205f,y-.19f,.155f,.215f);
            amount=.94f*beam+.48f*triangle;shadow=.36f*unit(1-1.6f*beam-triangle);break;
        }
        case 4:amount=smooth((1-z)*1.5f)*unit(.70f+dx*u+dy*v)*(.58f+fall);break;
        case 5:amount=1.55f*fall+.31f*beam;break;
        case 6:amount=.91f*beam+.53f*fall;break;
        default:break;
    }
    amount=amount*(1-.42f*soft)+.40f*soft;
    shadow=shadow*(1-.90f*soft)+a[LIGHT_SHADOW]*(1-beam)*.43f;
    float l=unit(c.y()),gain=a[LIGHT_AMOUNT]*alpha;
    float lift=.42f*amount*gain*(1-l)*(.45f+.55f*l)*(1-.48f*oval(x,y-.29f,.085f,.23f));
    return c*(1-shadow*.62f*gain)+RGB{1+.26f*warm,1+.018f*warm,1-.31f*warm}*lift;
}

static RGB tint(RGB c,float strength,float hueAt,float saturation,float lift){
    if(strength<=0)return c;
    RGB ink=hue(hueAt);
    RGB target=grey(c.y()+lift)+(ink-grey(ink.y()))*(saturation*(.5f+unit(c.y())));
    return lerp(c,target,unit(strength));
}
RGB Subject::finish(RGB c,Point q)const {
    if(!paint)return c;
    const float x=fw?across(q,mid,axis)/fw:10;
    const float y=fw?along(q,mid,axis)/fh:10;
    bool near=std::abs(x)<1.2f && y>-1.6f && y<2.1f;
    if(!bodyMatte.empty()){
        float coverage=sampleMask(q,bodyMatte.data());
        if(coverage>0){
            // Feather inward. Bilinear upsampling alone can put a half-strength
            // contribution on the fabric/background side of a hard boundary.
            int mx=clamp(int(q.x*(512.f/frame.w)),0,511);
            int my=clamp(int(q.y*(512.f/frame.h)),0,511);
            coverage*=smooth(bodyMatte[my*512+mx]/120.f);
            if(coverage>0)c=lerp(c,smoothSkin<true>(c,q),coverage);
        }
    }
    if(!near && !fullSkin)return c;
    float ax=std::abs(x);
    float l=unit(c.y());
    float face=near?unit((1.f-sq(x/.51f)-sq((y-.185f)/.86f))*3.4f):0;
    float neck=0,body=0,area=0;
    if(near && (a[NECK_LINES] || a[NECK_MATCH])){
        neck=oval(x,y-1.29f,.44f,.69f)*smooth((y-.92f)*7);
        if(s.semantic)neck*=mask(q,6);
    }
    if(face>0){
        float eyesOut=1;
        for(int i=0;i<2;++i){
            float ex=across(q,p[i],axis)/fw,ey=along(q,p[i],axis)/fw;
            eyesOut=min(eyesOut,smooth((sq(ex/.135f)+sq((ey+.018f)/.081f)-1)*1.25f));
        }
        float mouthOut=smooth((sq(across(q,p[5],axis)/(.21f*fw))+sq(along(q,p[5],axis)/(.091f*fw))-1)*1.6f);
        area=face*eyesOut*mouthOut;
        float coverage=s.semantic?mask(q,0):1;
        if(a[SKIN]>0 && area>0){
            float skin=coverage;
            if(skinFallback>0){
                // Limit fallback to the inner face, preserving explicit hair
                // and body skin, the eye and lip guards and subject ownership.
                float inner=smooth((1-sq(x/.445f)-sq((y-.18f)/.70f))*3.5f);
                skin=max(skin,skinFallback*inner*(1-max(mask(q,7),mask(q,6))));
            }
            // The face mask also includes the brows and nose. Preserve
            // their definition even when the smoothest mode is at 100%.
            if(y<.04f && known(101)){
                float distance=sq(fw);
                for(int start:{101,106})for(int i=start;i<start+4;++i)
                    if(known(i) && known(i+1))
                        distance=min(distance,lineDistance2(q,p[i],p[i+1]));
                skin*=smooth((distance/sq(.030f*fw)-.5f)*.65f);
            }
            if(known(60)){
                float nx=across(q,p[60],axis)/fw,ny=along(q,p[60],axis)/fw;
                skin*=smooth((sq(nx/.105f)+sq(ny/.06f)-.48f)*.71f);
            }
            if(skin>0)c=lerp(c,smoothSkin(c,q),area*skin);
        }
        area*=coverage;
    }
    if(fullSkin && s.semantic){
        // The segmentation plane contains the skin of *all* people. Without a
        // matched torso only the selected face and its neck can be attributed
        // reliably. With a torso, require proximity to that person's skeleton.
        float visible=mask(q,6);
        if(visible>0){
            float affinity=near?oval(x,y-1.20f,.39f,.54f)*smooth((y-.89f)*9):0;
            if(bodyLength){
                float d=lineDistance2(q,shoulder,hip)/sq(.71f*max(sw,hw));
                affinity=max(affinity,smooth((1-d)*2.5f));
                for(int i=0;i<boneCount;++i){
                    const auto& b=bones[i];
                    float reach=b.reach/(1+.45f*a[REACH]);
                    float distance2=lineDistance2(q,b.from,b.to)/sq(.88f*reach);
                    affinity=max(affinity,smooth((1-distance2)*2.4f));
                }
            }
            body=visible*affinity;
        }
    }
    if(skinOps && (area>0 || neck>0))
        c=lerp(c,skin(c,q,x,y,area,neck),max(area,neck));
    if(fullSkin && max(area,body)>0){
        float w=max(area,body);
        if(body>0 && a[EVEN]){
            // Use a separate local low-frequency colour for body-only portraits.
            RGB average=reference;
            int r=max(1,int(sw*.023f)),ix=int(q.x),iy=int(q.y);
            if(!fw)average=(at(ix+r,iy)+at(ix-r,iy)+at(ix,iy+r)+at(ix,iy-r))*.25f;
            c=lerp(c,average+grey((c.y()-average.y())*.83f),.44f*body*a[EVEN]);
        }
        float red=max(0.f,c.r-c.g-.035f)*a[REDNESS]*w;
        float yellow=max(0.f,(c.g+c.r)*.5f-c.b-.025f)*a[YELLOW]*w;
        c=c+RGB{-.46f*red-.10f*yellow,.125f*red-.055f*yellow,.056f*red+.55f*yellow};
        c=c+RGB{.128f,.145f,.161f}*(a[BRIGHTEN]*w*(1-l)*(.56f+l));
    }
    if(!near)return c;
    if(hairOps){
        float hair=s.semantic?mask(q,7):smooth((.41f-l)*4)*unit(1-face);
        hair*=smooth((1.2f-ax)*4)*smooth((1.98f-y)*2)*smooth((1.57f+y)*3);
        if(hair>.001f){
            RGB color=c;
            if(a[FLYAWAY] || a[STRANDS] || a[GRAY_HAIR]){
                int r=max(1,int(.008f*fw)),ix=int(q.x),iy=int(q.y);
                RGB base=(at(ix-r,iy)+at(ix+r,iy)+at(ix,iy-r)+at(ix,iy+r))*.25f;
                float edge=unit(1-sq(2*hair-1));
                float greyHair=smooth((l-base.y())*9)*smooth((.29f-std::abs(c.r-c.b))*5);
                color=lerp(color,base,.63f*a[FLYAWAY]*(.25f+.75f*edge));
                color=lerp(color,base*.77f,greyHair*a[GRAY_HAIR]);
                color=color+(c-base)*(.90f*a[STRANDS]);
            }
            float gain=a[DYE];
            color=tint(color,std::abs(gain)*.79f,gain>0?.063f:.624f,.22f,.037f);
            color=color+grey(a[GLOSS]*(.15f*smooth((l-.08f)*2)-.018f));
            c=lerp(c,color,hair);
        }
    }
    if(face>0 && a[LIGHT_AMOUNT])c=light(c,x,y,face*(s.semantic?mask(q,4):1));
    if(eyeOps)for(int i=0;i<2;++i)c=eyes(c,q,i);
    if(face<=0)return c;
    if(a[TEETH] || a[LIP_COLOR] || a[LIP_GLOSS]){
        float mx=across(q,p[5],axis)/fw,my=along(q,p[5],axis)/fw;
        if(std::abs(mx)<.32f && std::abs(my)<.17f && known(61) && inside(p+61,20,q)){
            if(inside(p+81,20,q)){
                if(a[TEETH]){
                    // Keep dark mouth cavity and strongly red tongue out.
                    float t=smooth((l-.31f)*4.5f)*smooth((.21f-c.r+c.g)*9);
                    c=lerp(c,grey(l+.23f*(1-l))+RGB{0,0,.012f},.78f*t*a[TEETH]);
                }
            } else {
                float phase=.981f+.122f*a[LIP_HUE];
                c=tint(c,.85f*a[LIP_COLOR],phase,.40f,-.028f);
                float spec=oval(mx,my-.035f,.13f,.027f)+.56f*oval(mx,my+.033f,.082f,.029f);
                c=c+grey(a[LIP_GLOSS]*spec*(.085f+.21f*l));
            }
        }
    }
    if(a[BROW] && known(101)){
        float d=1.e10f;
        for(int i:{101,106})for(int j=i;j<i+4;++j)d=min(d,lineDistance2(q,p[j],p[j+1]));
        c=tint(c,a[BROW]*fade(d/sq(.037f*fw)),.069f+.25f*a[BROW_HUE],.115f,-.135f);
    }
    if(a[SHADOW])for(int i=0;i<2;i++){
        if(!rad[i])continue;
        float u=across(q,p[i],axis)/fw,v=along(q,p[i],axis)/fw;
        float weight=oval(u,v+.059f,.157f,.073f);
        if(weight>0 && !inside(p+15+21*i,16,q))
            c=tint(c,a[SHADOW]*weight,.022f+.264f*a[SHADOW_HUE],.214f,-.055f);
    }
    if(area>0){
        float cheek=oval(ax-.272f,y-.304f,.209f,.242f);
        c=tint(c,a[BLUSH]*cheek*area,.006f+.153f*a[BLUSH_HUE],.236f,.008f);
        float u=across(q,p[60],axis)/fw,v=along(q,p[60],axis)/fw;
        float bridge=oval(u,v+.09f,.046f,.161f);
        float side=oval(std::abs(u)-.077f,v+.069f,.075f,.199f);
        float contour=oval(ax-.344f,y-.554f,.189f,.363f);
        float lift=.09f*a[BRIDGE_LIGHT]*(bridge-.62f*side)-.108f*a[NOSE_SHADE]*side-
            .113f*a[CONTOUR]*contour+.087f*a[HIGHLIGHT]*(bridge+cheek+oval(x,y+.257f,.24f,.267f));
        c=c+grey(area*lift);
    }
    return c;
}
} // namespace portrait

struct PortraitSet {
    std::vector<portrait::Subject> list;
    static std::shared_ptr<const PortraitSet> make(const Frame& frame,const Settings& settings){
        auto requested=[](const auto& levels){
            if(levels[SMALL_HEAD]>0 || levels[BODY_SKIN]>0)return true;
            for(int k=SKIN;k<=BODY;++k)if(levels[k])return true;
            for(int k=GLINT;k<=IRIS;++k)if(levels[k])return true;
            for(int k=EYE_SIZE;k<=IRIS2_SIZE;++k)if(levels[k])return true;
            for(int k=portrait::SKIN_MODE;k<COUNT;++k)if(levels[k])return true;
            return false;
        };
        if(settings.people.empty()){
            if(!requested(settings.a))return {};
        } else if(std::none_of(settings.people.begin(),settings.people.end(),
            [&](const auto& person){return requested(person.a);}))return {};
        auto set=std::make_shared<PortraitSet>();
        set->list.reserve(max(size_t(1),settings.people.size()));
        if(settings.people.empty())set->list.emplace_back(frame,settings,settings.a,settings.marks);
        else for(const auto& person:settings.people)
            set->list.emplace_back(frame,settings,person.a,person.marks);
        if(std::none_of(set->list.begin(),set->list.end(),[](const auto& p){return p.active;}))return {};
        set->prepare(frame);
        return set;
    }
    // An owner lookup avoids repeating every point-to-limb distance on
    // every full-resolution pixel during a group portrait export.
    static constexpr int side=192;
    std::vector<uint8_t> owners;
    Point scale;
    portrait::WarpGrid grid;
    void prepare(const Frame& frame){
        if(list.size()>1){
            scale={float(side)/frame.w,float(side)/frame.h};
            owners.resize(side*side);
            bool includeShoulders=std::any_of(list.begin(),list.end(),[](const auto& p){return !p.bodyMatte.empty();});
            for(int y=0;y<side;++y)for(int x=0;x<side;++x){
                Point q{(x+.5f)/scale.x,(y+.5f)/scale.y};
                float best=1000,second=1000;
                for(size_t i=0;i<list.size();++i){
                    float d=list[i].distance(q,includeShoulders);
                    if(d<best){
                        second=best;
                        best=d;
                        owners[y*side+x]=list[i].active?uint8_t(i+1):0;
                    }else second=min(second,d);
                }
                // Leave a neutral strip where neighbouring hands or shoulders
                // are equally plausible owners instead of guessing a person.
                if(second-best<.18f*max(best,.02f))owners[y*side+x]=0;
            }
        }
        bool faces=false,bodies=false;
        for(auto& person:list){
            faces|=person.warpsHead();
            bodies|=person.bodyWarp;
            person.grid=&grid;
        }
        if(!faces && !bodies)return;
        Point first{.5f,.5f},last{frame.w-.5f,frame.h-.5f};
        if(!bodies && list.size()==1){
            // For a headshot compute only the area around the facial mesh.
            const auto& p=list[0];
            float extent=2.2f*max(p.fw,p.fh);
            if(p.headExpansion>0){
                const float x=max(p.headLeft,p.headRight)+.66f,y=p.crown+.72f;
                extent=max(extent,p.fh*std::hypot(x,y));
            }
            extent=std::ceil(extent);
            first={max(first.x,std::floor(p.mid.x)-extent+.5f),max(first.y,std::floor(p.mid.y)-extent+.5f)};
            last={min(last.x,std::ceil(p.mid.x)+extent+.5f),min(last.y,std::ceil(p.mid.y)+extent+.5f)};
        }
        grid.build(first,last,faces?768:384,[&](Point q){
            const auto* person=nearest(q);
            return person?person->displacement(q):Point{};
        });
    }
    const portrait::Subject* nearest(Point q)const{
        if(list.size()==1)return &list.front();
        int x=clamp(int(q.x*scale.x),0,side-1),y=clamp(int(q.y*scale.y),0,side-1);
        int owner=owners[y*side+x];
        return owner?&list[owner-1]:nullptr;
    }
};
