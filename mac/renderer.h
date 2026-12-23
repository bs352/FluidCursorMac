#pragma once

#include "config.h"
#include "motion_engine.h"

#include <vector>

namespace fc {

// One overlay surface (an NSWindow backing layer) owned by the platform layer.
struct RenderSurface {
    void* layer = nullptr;     // CAMetalLayer*
    float originQx = 0.0f;     // Quartz global points origin (top-left of primary display)
    float originQy = 0.0f;
    float widthQ = 0.0f;       // Size in points
    float heightQ = 0.0f;
    float scale = 1.0f;        // Backing scale factor (drawable px = points * scale)
    bool hasDrawnContent = false;
};

class MetalRenderer {
public:
    MetalRenderer();
    ~MetalRenderer();

    bool Initialize();
    void Shutdown();

    // Draw one frame across all surfaces that overlap the snapshot bounds.
    bool RenderFrame(const std::vector<RenderSurface*>& surfaces,
                     const MotionSnapshot& snap,
                     const AppConfig& cfg,
                     bool showArrow,
                     bool visible,
                     bool forceSubmit);

private:
    struct Impl;
    Impl* impl_ = nullptr;
};

} // namespace fc
