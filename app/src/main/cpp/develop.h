#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <vector>

namespace luma {
// Stable indices shared with the Kotlin project file. Values are divided by
// 100 in the bridge, including the discrete profile selector.
enum DevelopParam {
    DEV_PROFILE=77, DEV_RECOVER, DEV_TEMP, DEV_TINT, DEV_EV,
    NR_LUMA=82, NR_CHROMA, NR_PROTECT, SHARP_RADIUS, SHARP_MASK,
    GRAIN_SIZE=87, GRAIN_ROUGH, GRAIN_COLOR,
    VIG_MID=90, VIG_ROUND, VIG_FEATHER, VIG_X, VIG_Y, VIG_PROTECT,
    TONE_BLEND=96, TONE_BALANCE, DISTORTION, DEFRINGE, LENS_SHADE, OUTPUT_P3,
    PICK_HUE=102, PICK_WIDTH, PICK_S_MIN, PICK_S_MAX, PICK_L_MIN, PICK_L_MAX,
    PICK_DH=108, PICK_DS, PICK_DL, PICK_SHOW,
    DEV_RED=112, DEV_GREEN, DEV_BLUE, CA_RED, CA_BLUE
};

// The legacy master is the exact 16-bit LibRaw camera-white-balanced image.
// Keep only additional linear light above LibRaw's automatic white point.
// Each group costs eight bytes per 32 pixels plus three bytes per highlight.
// The square-root encoding gives finer steps near the clipping point.
class RawHeadroom {
    struct Group { uint32_t mask=0, offset=0; };
    std::vector<Group> groups;
    std::vector<std::array<uint8_t,3>> highlights;
public:
    using Light=std::array<float,3>;
    bool empty() const {return highlights.empty();}
    void reset(){groups.clear();highlights.clear();}
    // Called once per contributing pixel in raster order.
    void add(size_t index,Light value) {
        if(value[0]<=0 && value[1]<=0 && value[2]<=0)return;
        auto encode=[](float v){
            return uint8_t(std::sqrt(std::min(1.f,std::max(0.f,v/15.f)))*255.f+.5f);
        };
        const std::array<uint8_t,3> rgb={encode(value[0]),encode(value[1]),encode(value[2])};
        if(!(rgb[0]|rgb[1]|rgb[2]))return;
        size_t block=index/32;
        if(block>=groups.size())groups.resize(block+1);
        auto& g=groups[block];
        if(!g.mask)g.offset=uint32_t(highlights.size());
        g.mask|=1u<<(index%32);
        highlights.push_back(rgb);
    }
    Light at(size_t index) const {
        size_t block=index/32;
        if(block>=groups.size())return {};
        const auto& g=groups[block];
        uint32_t bit=1u<<(index%32);
        if(!(g.mask&bit))return {};
        const auto& p=highlights[g.offset+__builtin_popcount(g.mask&(bit-1))];
        constexpr float scale=15.f/(255*255);
        return {p[0]*p[0]*scale,p[1]*p[1]*scale,p[2]*p[2]*scale};
    }
};
}
