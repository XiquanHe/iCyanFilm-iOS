#include "FilmBridge.h"
#include "../../app/src/main/cpp/process.cpp"
#include <cstring>
#include <dispatch/dispatch.h>

namespace {
using namespace luma;
constexpr size_t gradeSize = COUNT + 1 + 5 * 257;
constexpr size_t headerSize = 17;
constexpr size_t maskSize = 512 * 512;
constexpr size_t lutSize = 6 * 48 * 48 * 48;
static_assert(COUNT == 240 && Settings::markCount == 224);

void readGrade(Grade &g, const float *&current) {
    std::copy_n(current, COUNT, g.a.begin());
    current += COUNT;
    g.weight = *current++;
    for (auto &channel : g.curves) {
        std::copy_n(current, channel.size(), channel.begin());
        current += channel.size();
    }
    g.prepare();
}

struct Job {
    const Render *render;
    int depth;
    uint8_t *output;
    static void rows(void *ctx, size_t group) {
        auto &job = *static_cast<const Job *>(ctx);
        const auto &op = *job.render;
        for (int y = int(group * 32); y < std::min(op.height, int(group * 32 + 32)); ++y) {
            if (job.depth == 16) {
                auto dst = reinterpret_cast<uint16_t *>(job.output) + size_t(y) * op.width * 4;
                for (int x = 0; x < op.width; ++x) {
                    auto pixel = op.sample(x,y);
                    *dst++ = pixel.r; *dst++ = pixel.g; *dst++ = pixel.b; *dst++ = 65535;
                }
            } else {
                auto dst = job.output + size_t(y) * op.width * 4;
                for (int x = 0; x < op.width; ++x) {
                    auto pixel = op.sample(x,y);
                    *dst++ = (pixel.r + 128)/257;
                    *dst++ = (pixel.g + 128)/257;
                    *dst++ = (pixel.b + 128)/257;
                    *dst++ = 255;
                }
            }
        }
    }
};
} // namespace

extern "C" void *cyanCreate(const uint16_t *pixels, int width, int height) {
    try {
        if (!pixels) return nullptr;
        auto frame = std::make_unique<luma::Frame>();
        frame->allocate(width, height);
        for (auto &pixel : frame->data) {
            pixel = {pixels[0], pixels[1], pixels[2]};
            pixels += 4;
        }
        return frame.release();
    } catch (...) {
        return nullptr;
    }
}

extern "C" void cyanRelease(void *handle) {
    delete static_cast<luma::Frame *>(handle);
}

// Parameters and byte spans are borrowed only for this synchronous call.
// Never expose C++ exceptions, vectors or structs to the Swift ABI.
extern "C" int cyanDraw(void *handle, const float *input, size_t length,
                        const uint8_t *lut, size_t lutLength,
                        const uint8_t *planes, size_t planesLength,
                        int depth, uint8_t *output, size_t outputLength) {
    try {
        if (!handle || !input || length < headerSize || !output ||
                (depth != 8 && depth != 16)) return 0;
        for (size_t i = 0; i < length; ++i)
            if (!std::isfinite(input[i]) || std::abs(input[i]) > 65535) return 0;
        luma::Settings s;
        std::copy_n(input, 10, s.matrix.begin());
        int layers = int(input[10]);
        s.enabled = int(input[11]);
        s.overlay = int(input[12]);
        int people = int(input[13]), brushes = int(input[14]);
        const int semantic = input[15] == 2 ? 9 : (input[15] ? 8 : 0);
        const int lock = input[16] ? 1 : 0;
        if (layers < 0 || layers > 12 || people < 0 || people > 5 || brushes < 0 ||
                brushes > 20000 || s.overlay < -1 || s.overlay >= layers || s.enabled < 0 ||
                s.enabled >= (1 << layers)) return 0;
        if (length != headerSize + (1 + layers) * gradeSize + people *
                (luma::COUNT + luma::Settings::markCount) + brushes * 8) return 0;
        if (planesLength != maskSize * (layers + semantic + lock) ||
                (planesLength > 0 && !planes)) return 0;
        if (semantic) s.semantic = planes;
        if (semantic == 9) s.smoothingMask = planes + 8*maskSize;
        if (lock) s.protect = planes + maskSize * semantic;
        if (layers) s.masks = planes + maskSize * (semantic + lock);
        if (lutLength) {
            if (!lut || lutLength != lutSize) return 0;
            s.lut.resize(lutLength / 2);
            std::memcpy(s.lut.data(), lut, lutLength);
        }
        const float *cursor = input + headerSize;
        readGrade(s, cursor);
        for (int i = 0; i < layers; ++i) readGrade(s.local[i], cursor);
        s.people.resize(people);
        for (auto &person : s.people) {
            std::copy_n(cursor, person.a.size(), person.a.begin());
            cursor += person.a.size();
            std::copy_n(cursor, person.marks.size(), person.marks.begin());
            cursor += person.marks.size();
        }
        if (people) s.marks = s.people.front().marks;
        s.brushes.reserve(brushes);
        for (int i = 0; i < brushes; ++i, cursor += 8) {
            s.brushes.push_back({cursor[0],cursor[1],cursor[2],cursor[3],
                                 cursor[4],cursor[5],cursor[6],cursor[7]});
        }
        const auto &source = *static_cast<luma::Frame *>(handle);
        luma::Render op(source, s);
        if (outputLength != size_t(op.width) * op.height * (depth / 2)) return 0;
        op.p3Output = s.a[luma::OUTPUT_P3] > 0;
        Job job{&op, depth, output};
        dispatch_apply_f((op.height + 31) / 32, DISPATCH_APPLY_AUTO, &job, Job::rows);
        return 1;
    } catch (...) {
        return 0;
    }
}

// Vision supplies people, poses and landmark contours. The Apple backend
// estimates sky, ground, water, vegetation and facades from local colour,
// upper-edge connectivity, horizon position and runs of straight edges.
// These selections are starting points for the user's add/erase brush.
extern "C" void cyanClassify(const uint8_t *rgba, uint8_t *planes) {
    if (!rgba || !planes) return;
    constexpr int side = 512, n = side*side;
    auto mask = [&](int k) { return planes + k*n; };
    auto *face=mask(0), *body=mask(1), *sky=mask(2), *ground=mask(3), *person=mask(4);
    auto *background=mask(5), *skin=mask(6), *hair=mask(7), *clothes=mask(8);
    auto *eyes=mask(9), *lip=mask(10), *teeth=mask(11), *tree=mask(12);
    auto *building=mask(13), *water=mask(14);
    auto ramp=[](int x, int low, int high) { return std::clamp((x-low)*255/(high-low),0,255); };
    auto signal=[rgba](int i) { return (rgba[4*i]+2*rgba[4*i+1]+rgba[4*i+2])/4; };
    try {
        std::vector<int> queue;
        std::vector<uint8_t> candidate(n), vertical(n);
        queue.reserve(n);
        for (int i=0; i<n; ++i) {
            int x = i%side, y = i/side;
            int r=rgba[4*i], g=rgba[4*i+1], b=rgba[4*i+2], light=signal(i);
            int hi=std::max({r,g,b}), lo=std::min({r,g,b});
            int complexion = std::min({ramp(r-b,0,20), ramp(r-g,-6,10), ramp(g-b,-12,7),
                                       ramp(light,20,58), 255-ramp(hi-lo,105,153)});
            person[i] = std::max(person[i],face[i]);
            background[i]=255-person[i];
            hair[i] = std::min(hair[i],person[i]) * (255-complexion/2) / 255;
            hair[i] = hair[i] * (255-face[i])/255;
            body[i] = person[i] * (255-std::max(face[i],hair[i]))/255;
            skin[i] = body[i]*complexion/255;
            clothes[i] = body[i]-skin[i];
            int mouth = teeth[i];
            lip[i] = lip[i]*(255-mouth)/255;
            teeth[i] = mouth*ramp(light,83,180)/255*(255-ramp(r-g,18,59))/255;
            face[i] = face[i]*(255-std::max({int(lip[i]),mouth,int(eyes[i])}))/255;
            if (background[i] < 10) continue;
            int green = std::min(ramp(g-b,5,25),ramp(g-r,-6,18));
            tree[i] = background[i]*green/255;
            int cool = std::min(ramp(b-r,4,30),ramp(b-g,-6,19));
            int cloud = std::min(ramp(light,148,206),255-ramp(hi-lo,18,44));
            int blue = std::max(cool, cloud);
            int dusk = std::min({ramp(g,112,180),ramp(r-b,15,50),ramp(g-b,5,37)});
            int possible = std::max(dusk, blue);
            if (y<350 && possible>0) {
                candidate[i]=possible*(255-green)/255*background[i]/255;
                if (y<=2 && candidate[i]>90) {
                    sky[i]=candidate[i];
                    queue.push_back(i);
                }
            }
            if (x>0 && x<side-1) {
                int edge=std::abs(signal(i+1)-signal(i-1));
                int prev=y ? vertical[i-side] : 0;
                vertical[i]=edge>=24 ? std::min(255,prev+1):0;
            }
        }
        for (size_t pos=0; pos<queue.size(); ++pos) {
            int i=queue[pos];
            for (int j : {i-side,i-1,i+1,i+side}) {
                if (j<0 || j>=n || sky[j] || !candidate[j] || std::abs(i%side-j%side)>1) continue;
                if (std::abs(signal(i)-signal(j))>27) continue;
                sky[j]=candidate[j]; queue.push_back(j);
            }
        }
        // The longest vertical edges vote on nearby areas in the same row.
        // Sky, vegetation and foreground people always take precedence.
        for (int y=0;y<side;++y) {
            int last=-1000;
            for (int x=0;x<side;++x) {
                int i=y*side+x;
                if (vertical[i]>=9) last=x;
                int free=std::max(0,background[i]-std::max(sky[i],tree[i]));
                int r=rgba[4*i],g=rgba[4*i+1],b=rgba[4*i+2];
                int wet=std::min({ramp(b-r,6,39),ramp(g-r,1,20),ramp(y,170,256)});
                water[i]=free*wet/255;
                building[i]=255-ramp(x-last,1,62);
            }
            last=1000;
            for (int x=side-1;x>=0;--x) {
                int i=y*side+x;
                if (vertical[i]>=9) last=x;
                int free=std::max(0,background[i]-std::max({sky[i],tree[i],water[i]}));
                int walls=std::max(int(building[i]),255-ramp(last-x,1,62));
                building[i] = free*walls/255*(255-ramp(y,274,392))/255;
                ground[i] = (free-building[i])*ramp(y,199,311)/255;
            }
        }
    } catch (...) {
        // If scratch memory is unavailable, preserve the Vision mattes.
    }
}

// The original body-skin layer also drives existing masks and skin tone
// controls. Keep this softer estimate separate for body smoothing only.
// Ratios preserve warm, sunlit skin that an absolute chroma cutoff rejects.
// Local support suppresses isolated red or orange patterns on clothing.
extern "C" void cyanSmoothingMask(const uint8_t *rgba, const uint8_t *planes, uint8_t *output) {
    if (!rgba || !planes || !output) return;
    constexpr int side = 512, n = side * side;
    const auto *body = planes + n;
    const auto ramp = [](int value, int low, int high) {
        return std::clamp((value-low)*255/(high-low),0,255);
    };
    try {
        std::vector<uint8_t> warm(n);
        for (int i=0; i<n; ++i) {
            if (!body[i]) continue;
            int r=rgba[4*i], g=rgba[4*i+1], b=rgba[4*i+2];
            int chroma=r-b;
            if (chroma < 2) continue;
            int hue=(g-b+4)*100/(chroma+8);
            int brightness=(r+2*g+b)/4;
            int skin=std::min({ramp(chroma,2,20),ramp(r-g,-6,10),ramp(brightness,15,52),
                               ramp((g+b)*100/(r+1),69,91),ramp(hue,17,39),255-ramp(hue,70,88)});
            warm[i]=uint8_t(skin*body[i]/255);
        }
        for (int i=0; i<n; ++i) {
            if (!warm[i]) {output[i]=0; continue;}
            int support=0, x=i%side, y=i/side;
            for (int dy:{-2,0,2}) for (int dx:{-2,0,2}) {
                int j=std::clamp(y+dy,0,side-1)*side + std::clamp(x+dx,0,side-1);
                support+=warm[j];
            }
            output[i]=uint8_t(warm[i]*ramp(support/9,40,171)/255);
        }
    } catch (...) {
        std::copy_n(planes+6*n,n,output);
    }
}
