#pragma once
#include <array>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>
#include "develop.h"

namespace luma {
struct Pixel { uint16_t r, g, b; };
static_assert(sizeof(Pixel)==6);
struct Frame {
    int w=0,h=0;
    std::vector<Pixel> data;
    RawHeadroom headroom;
    void allocate(int width,int height);
    void shrink(const Frame& source,int edge);
};
struct Photo {
    Frame master, preview, quick, thumb;
    std::string camera;
    std::vector<uint8_t> masks,semantic,protect;
    void raw(const char *path);
    void prepare();
};
// Parameters use normalized amounts except exposure (stops).
enum Param { MIX, EV, CONTRAST, LIGHTS, DARKS, SAT, TEMP, TINT, GRAIN, VIGNETTE, FADE,
             SKIN, FACE, EYES, BODY, FLASH, GLOW, MOOD, HAZE, CLARITY, TEXTURE, SHARP, VIBRANCE,
             TONES, HSL=32, GLINT=56, SPARK, LENS, IRIS, WHITES, BLACKS,
             EYE_SIZE, EYE_GAP, JAW, CHIN, NOSE, WAIST, ARM, THIGH, CALF,
             IRIS_X, IRIS_Y, IRIS_SIZE, IRIS2_X, IRIS2_Y, IRIS2_SIZE,
             SMALL_HEAD=117, BODY_SKIN=118, COUNT=240 };
struct Grade {
    std::array<float, COUNT> a{};
    float weight=1;
    std::array<std::array<float,257>,5> curves{};
    bool hsl=false,tones=false,curve=false;
    float red=1,green=1,blue=1;
    int profile=0;
    bool develop=false,target=false,shapedVignette=false;
    float gainR=1,gainG=1,gainB=1,shoulder=0;
    void prepare();
};
struct Settings:Grade {
    std::array<float,10> matrix{};
    std::array<Grade,12> local{};
    const uint8_t* masks=nullptr;
    int overlay=-1,enabled=0;
    std::vector<uint16_t> lut;
    // left and right eyes, left and right cheeks, chin, mouth, shoulders, hips
    static constexpr int markCount=224;
    struct Subject { std::array<float,COUNT> a{}; std::array<float,markCount> marks{}; };
    std::vector<Subject> people;
    const uint8_t *semantic=nullptr,*protect=nullptr;
    // Optional refined 512x512 body-skin plane for smoothing only.
    const uint8_t *smoothingMask=nullptr;
    struct Brush { float kind,x,y,endX,endY,radius,amount,soft; };
    std::vector<Brush> brushes;
    std::array<float,markCount> marks{};
    static constexpr int grid=48;
};
struct Point { float x=0,y=0; };
struct Render {
    const Frame& frame;
    const Settings& s;
    int width,height;
    int outputW,outputH,left=0,top=0;
    int stripX=-1,stripY=0;
    bool p3Output=false;
    void setStrip(int x,int y,int w,int h);
    uint32_t background=0;
    const uint8_t* overlay=nullptr;
    int ow=0,oh=0,stride=0;
    Pixel composite(int x,int y) const;
    bool detail=false,transform=false;
    std::shared_ptr<const struct BrushGrid> brushes;
    std::shared_ptr<const struct PortraitSet> portraits;
    Render(const Frame& input,const Settings& settings);
    Pixel sample(int x,int y) const;
    void rgba(uint8_t* pixels,int stride) const;
    void save(const char *path,int format,int quality) const;
};
}
