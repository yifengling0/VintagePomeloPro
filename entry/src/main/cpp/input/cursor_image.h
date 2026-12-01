#pragma once

#include "compositor/frame/direct_viewport.h"
#include <memory>
#include <vector>

struct CursorImage {
    int width = 0, height = 0;
    int surfaceWidth = 0, surfaceHeight = 0;
    DirectImageSampling sampling;
    std::shared_ptr<const std::vector<uint8_t>> pixels;
};

struct CursorOverlay {
    CursorImage image;
    uint32_t owner = 0;
    uint64_t revision = 0;
    int x = 0, y = 0;
    int hotspotX = 0, hotspotY = 0;
    explicit operator bool() const { return owner && image.pixels; }
};
