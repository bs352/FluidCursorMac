#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <Foundation/Foundation.h>
#include <algorithm>
#include <cmath>
#include <cstring>

#include "renderer.h"
#include "shaders_msl.h"

namespace fc {

namespace {

struct alignas(16) FrameCBData {
    float viewportOriginSize[4]; // xy = monitor origin (px), zw = monitor size (px)
    float quadCorners01[4];      // xy = OBB/AABB corner 0 (local px), zw = corner 1
    float quadCorners23[4];      // xy = corner 2, zw = corner 3
    float trailBounds[4];        // xy = trail min local px, zw = trail max local px
    float headState[4];          // xy = head local px, z = morph, w = arrowAngle
    float geomParams[4];         // x = cursorSizePx, y = trailHeadRadiusPx, z = dpiScale, w = showCursor
    float clickState[4];         // x = clickScale, y = clickPulse, zw = clickPos local px
    float styleParams[4];        // x = trailPeakOpacity, y = glowBoost, z = trailCount, w = masterOpacity
    float shapeState[4];         // x = prevShape, y = currShape, z = shapeBlend, w = curveSpin
    float variantParams[4];      // x = cursorStyle, y = trailStyle, z = timeSec, w = speed heat
    float arrowFillColor[4];
    float arrowRimColor[4];
    float arrowShadowColor[4];
    float trailCoreColor[4];
    float trailEdgeColor[4];
    float slashParams[4];        // xy = unit tangent, z = blade intensity
    float trailNodes[MotionEngine::kMaxShaderTrailPoints][4];
    float sparkSegments[MotionEngine::kMaxSparks][4];
    float sparkStyles[MotionEngine::kMaxSparks][4];
};

// Transform for one surface: engine coords are "global Quartz points * engineScale"
// (dpi of the screen the cursor currently sits on). Convert to this surface's local px.
struct SurfaceXform {
    float originQx, originQy, scale; // Quartz points origin, backing scale
    float k;                         // screenScale / engineScale (lengths)
    float engineScale;

    float X(float ex) const { return (ex / engineScale) * scale - originQx * scale; }
    float Y(float ey) const { return (ey / engineScale) * scale - originQy * scale; }
    float L(float len) const { return len * k; }

    static SurfaceXform Make(const RenderSurface& s, float engineScale) {
        SurfaceXform t{};
        t.originQx = s.originQx;
        t.originQy = s.originQy;
        t.scale = s.scale;
        t.engineScale = engineScale > 0.5f ? engineScale : 1.0f;
        t.k = s.scale / t.engineScale;
        return t;
    }
};

void FillConstantBuffer(FrameCBData& cb,
                        const SurfaceXform& T,
                        const MotionSnapshot& snap,
                        const AppConfig& cfg,
                        bool showArrow) {
    std::memset(&cb, 0, sizeof(cb));
    ThemeColors theme = cfg.ResolveTheme();

    cb.viewportOriginSize[0] = T.originQx * T.scale;
    cb.viewportOriginSize[1] = T.originQy * T.scale;
    cb.viewportOriginSize[2] = 0.0f; // filled by caller (drawable width)
    cb.viewportOriginSize[3] = 0.0f; // filled by caller (drawable height)

    bool hasCustomCorners = (std::abs(snap.quadCorners[1][0] - snap.quadCorners[0][0]) > 0.5f ||
                             std::abs(snap.quadCorners[2][1] - snap.quadCorners[0][1]) > 0.5f ||
                             std::abs(snap.quadCorners[1][1] - snap.quadCorners[0][1]) > 0.5f);
    if (hasCustomCorners) {
        cb.quadCorners01[0] = T.X(snap.quadCorners[0][0]);
        cb.quadCorners01[1] = T.Y(snap.quadCorners[0][1]);
        cb.quadCorners01[2] = T.X(snap.quadCorners[1][0]);
        cb.quadCorners01[3] = T.Y(snap.quadCorners[1][1]);
        cb.quadCorners23[0] = T.X(snap.quadCorners[2][0]);
        cb.quadCorners23[1] = T.Y(snap.quadCorners[2][1]);
        cb.quadCorners23[2] = T.X(snap.quadCorners[3][0]);
        cb.quadCorners23[3] = T.Y(snap.quadCorners[3][1]);
    } else {
        // AABB path: caller passes clamped local bounds via snap bounds below.
        // (Squares are recomputed by renderer in local px.)
    }

    if (snap.trailMaxX > snap.trailMinX && snap.trailMaxY > snap.trailMinY) {
        cb.trailBounds[0] = T.X(snap.trailMinX);
        cb.trailBounds[1] = T.Y(snap.trailMinY);
        cb.trailBounds[2] = T.X(snap.trailMaxX);
        cb.trailBounds[3] = T.Y(snap.trailMaxY);
    } else {
        cb.trailBounds[0] = 0.0f;
        cb.trailBounds[1] = 0.0f;
        cb.trailBounds[2] = 1e6f;
        cb.trailBounds[3] = 1e6f;
    }

    cb.headState[0] = T.X(snap.headX);
    cb.headState[1] = T.Y(snap.headY);
    cb.headState[2] = snap.morph;
    cb.headState[3] = snap.arrowAngle;

    float widthMult = 1.0f;
    if (cfg.trailStyle == TrailStyle::Minimal) widthMult = 0.62f;
    else if (cfg.trailStyle == TrailStyle::Neon) widthMult = 1.08f;
    else if (cfg.trailStyle == TrailStyle::Beads) widthMult = 0.92f;
    else if (cfg.trailStyle == TrailStyle::Fluid) widthMult = 1.12f;

    // In local surface px: engine lengths are in engineScale px per point.
    cb.geomParams[0] = cfg.arrowSize * T.scale;
    cb.geomParams[1] = (cfg.trailWidth * 0.5f * widthMult) * T.scale;
    cb.geomParams[2] = T.scale;
    cb.geomParams[3] = showArrow ? 1.0f : 0.0f;

    cb.clickState[0] = snap.clickScale;
    cb.clickState[1] = snap.clickPulse;
    cb.clickState[2] = T.X(snap.clickX);
    cb.clickState[3] = T.Y(snap.clickY);

    const float peakOpacity = std::clamp(cfg.trailOpacity * theme.trailAlphaScale, 0.04f, 0.98f);
    cb.styleParams[0] = peakOpacity;
    cb.styleParams[1] = theme.glowBoost;
    const size_t nodeCount = std::min(snap.trail.size(), MotionEngine::kMaxShaderTrailPoints);
    cb.styleParams[2] = static_cast<float>(nodeCount);
    cb.styleParams[3] = std::clamp(snap.masterOpacity, 0.0f, 1.0f);

    cb.shapeState[0] = static_cast<float>(snap.prevShape);
    cb.shapeState[1] = static_cast<float>(snap.currShape);
    cb.shapeState[2] = snap.shapeBlend;
    cb.shapeState[3] = snap.curveSpin;

    cb.variantParams[0] = static_cast<float>(static_cast<int>(cfg.cursorStyle));
    cb.variantParams[1] = static_cast<float>(static_cast<int>(cfg.trailStyle));
    cb.variantParams[2] = snap.timeSec;
    const float range = std::max(1.0f, cfg.morphFullSpeed - cfg.morphStartSpeed);
    const float t = std::clamp((snap.speedDip - cfg.morphStartSpeed) / (2.0f * range), 0.0f, 1.0f);
    cb.variantParams[3] = cfg.speedColors ? t * t * (3.0f - 2.0f * t) : 0.0f;

    cb.arrowFillColor[0] = theme.arrowFill.r;
    cb.arrowFillColor[1] = theme.arrowFill.g;
    cb.arrowFillColor[2] = theme.arrowFill.b;
    cb.arrowFillColor[3] = theme.arrowFill.a;

    cb.arrowRimColor[0] = theme.arrowRim.r;
    cb.arrowRimColor[1] = theme.arrowRim.g;
    cb.arrowRimColor[2] = theme.arrowRim.b;
    cb.arrowRimColor[3] = theme.arrowRim.a;

    cb.arrowShadowColor[0] = theme.arrowShadow.r;
    cb.arrowShadowColor[1] = theme.arrowShadow.g;
    cb.arrowShadowColor[2] = theme.arrowShadow.b;
    cb.arrowShadowColor[3] = theme.arrowShadow.a;

    cb.trailCoreColor[0] = theme.trailCore.r;
    cb.trailCoreColor[1] = theme.trailCore.g;
    cb.trailCoreColor[2] = theme.trailCore.b;
    cb.trailCoreColor[3] = theme.trailCore.a;

    cb.trailEdgeColor[0] = theme.trailEdge.r;
    cb.trailEdgeColor[1] = theme.trailEdge.g;
    cb.trailEdgeColor[2] = theme.trailEdge.b;
    cb.trailEdgeColor[3] = theme.trailEdge.a;

    if (cfg.slashEffect && snap.slash > 0.0f && nodeCount >= 2) {
        const float dx = snap.trail[0].x - snap.trail[1].x;
        const float dy = snap.trail[0].y - snap.trail[1].y;
        const float len = std::hypot(dx, dy);
        if (len > 0.001f) {
            cb.slashParams[0] = dx / len;
            cb.slashParams[1] = dy / len;
            cb.slashParams[2] = snap.slash;
        }
    }

    for (size_t i = 0; i < nodeCount; ++i) {
        cb.trailNodes[i][0] = T.X(snap.trail[i].x);
        cb.trailNodes[i][1] = T.Y(snap.trail[i].y);
        cb.trailNodes[i][2] = T.L(snap.trail[i].radius);
        cb.trailNodes[i][3] = snap.trail[i].alpha;
    }
    for (size_t i = 0; i < snap.sparks.size() && i < MotionEngine::kMaxSparks; ++i) {
        const auto& spark = snap.sparks[i];
        cb.sparkSegments[i][0] = T.X(spark.x);
        cb.sparkSegments[i][1] = T.Y(spark.y);
        cb.sparkSegments[i][2] = T.L(spark.dx);
        cb.sparkSegments[i][3] = T.L(spark.dy);
        cb.sparkStyles[i][0] = T.L(spark.radius);
        cb.sparkStyles[i][1] = spark.alpha;
    }
}

} // namespace

struct MetalRenderer::Impl {
    id<MTLDevice> device = nil;
    id<MTLCommandQueue> queue = nil;
    id<MTLRenderPipelineState> pipeline = nil;
    id<MTLBuffer> cbBuffer = nil;
    bool ready = false;
};

MetalRenderer::MetalRenderer() = default;
MetalRenderer::~MetalRenderer() { Shutdown(); }

bool MetalRenderer::Initialize() {
    Shutdown();
    impl_ = new Impl();
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) {
            NSLog(@"FluidCursor: no Metal device available");
            return false;
        }
        impl_->device = dev;
        impl_->queue = [dev newCommandQueue];
        impl_->cbBuffer = [dev newBufferWithLength:sizeof(FrameCBData)
                                           options:MTLResourceStorageModeShared];

        NSError* err = nil;
        NSString* src = [NSString stringWithUTF8String:kFluidCursorMSL];
        id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
        if (!lib) {
            NSLog(@"FluidCursor: shader compile failed: %@", err);
            return false;
        }
        id<MTLFunction> vs = [lib newFunctionWithName:@"vsmain"];
        id<MTLFunction> fs = [lib newFunctionWithName:@"psmain"];
        if (!vs || !fs) {
            NSLog(@"FluidCursor: missing shader entry points");
            return false;
        }

        MTLRenderPipelineDescriptor* pd = [[MTLRenderPipelineDescriptor alloc] init];
        pd.vertexFunction = vs;
        pd.fragmentFunction = fs;
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        pd.colorAttachments[0].blendingEnabled = YES;
        pd.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorOne;
        pd.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        pd.colorAttachments[0].rgbBlendOperation = MTLBlendOperationAdd;
        pd.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
        pd.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        pd.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;

        NSError* perr = nil;
        impl_->pipeline = [dev newRenderPipelineStateWithDescriptor:pd error:&perr];
        if (!impl_->pipeline) {
            NSLog(@"FluidCursor: pipeline creation failed: %@", perr);
            return false;
        }
        impl_->ready = true;
    }
    return true;
}

void MetalRenderer::Shutdown() {
    if (!impl_) return;
    @autoreleasepool {
        impl_->pipeline = nil;
        impl_->cbBuffer = nil;
        impl_->queue = nil;
        impl_->device = nil;
    }
    delete impl_;
    impl_ = nullptr;
}

bool MetalRenderer::RenderFrame(const std::vector<RenderSurface*>& surfaces,
                                const MotionSnapshot& snap,
                                const AppConfig& cfg,
                                bool showArrow,
                                bool visible,
                                bool forceSubmit) {
    (void)forceSubmit;
    if (!impl_ || !impl_->ready) return true;

    const bool hasAnything = visible &&
                             (snap.masterOpacity > 0.002f) &&
                             (showArrow || !snap.trail.empty() || !snap.sparks.empty() || snap.clickPulse > 0.001f);
    const float engineScale = snap.dpiScale > 0.5f ? snap.dpiScale : 1.0f;

    for (RenderSurface* s : surfaces) {
        if (!s || !s->layer) continue;
        const float eMinX = s->originQx * engineScale;
        const float eMinY = s->originQy * engineScale;
        const float eMaxX = (s->originQx + s->widthQ) * engineScale;
        const float eMaxY = (s->originQy + s->heightQ) * engineScale;
        const bool overlaps = hasAnything &&
            (snap.maxX > eMinX) && (snap.minX < eMaxX) &&
            (snap.maxY > eMinY) && (snap.minY < eMaxY);

        if (!overlaps && !s->hasDrawnContent) {
            continue;
        }

        @autoreleasepool {
            CAMetalLayer* layer = (__bridge CAMetalLayer*)s->layer;
            if (!layer.device) layer.device = impl_->device;
            if (layer.maximumDrawableCount < 3) layer.maximumDrawableCount = 3;
            id<CAMetalDrawable> drawable = [layer nextDrawable];
            if (!drawable) continue;

            const float drawableW = static_cast<float>(drawable.texture.width);
            const float drawableH = static_cast<float>(drawable.texture.height);

            MTLRenderPassDescriptor* rpd = [MTLRenderPassDescriptor renderPassDescriptor];
            rpd.colorAttachments[0].texture = drawable.texture;
            rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
            rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
            rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 0.0);

            id<MTLCommandBuffer> cmd = [impl_->queue commandBuffer];
            id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rpd];

            if (overlaps) {
                FrameCBData cb{};
                SurfaceXform T = SurfaceXform::Make(*s, engineScale);
                FillConstantBuffer(cb, T, snap, cfg, showArrow);
                cb.viewportOriginSize[2] = drawableW;
                cb.viewportOriginSize[3] = drawableH;

                if (!(std::abs(snap.quadCorners[1][0] - snap.quadCorners[0][0]) > 0.5f ||
                      std::abs(snap.quadCorners[2][1] - snap.quadCorners[0][1]) > 0.5f ||
                      std::abs(snap.quadCorners[1][1] - snap.quadCorners[0][1]) > 0.5f)) {
                    float x0 = std::clamp(T.X(snap.minX), 0.0f, drawableW);
                    float y0 = std::clamp(T.Y(snap.minY), 0.0f, drawableH);
                    float x1 = std::clamp(T.X(snap.maxX), 0.0f, drawableW);
                    float y1 = std::clamp(T.Y(snap.maxY), 0.0f, drawableH);
                    cb.quadCorners01[0] = x0; cb.quadCorners01[1] = y0;
                    cb.quadCorners01[2] = x1; cb.quadCorners01[3] = y0;
                    cb.quadCorners23[0] = x0; cb.quadCorners23[1] = y1;
                    cb.quadCorners23[2] = x1; cb.quadCorners23[3] = y1;
                }
                // Clamp trailBounds into the drawable as well.
                cb.trailBounds[0] = std::clamp(cb.trailBounds[0], 0.0f, drawableW);
                cb.trailBounds[1] = std::clamp(cb.trailBounds[1], 0.0f, drawableH);
                cb.trailBounds[2] = std::clamp(cb.trailBounds[2], 0.0f, drawableW);
                cb.trailBounds[3] = std::clamp(cb.trailBounds[3], 0.0f, drawableH);

                std::memcpy(impl_->cbBuffer.contents, &cb, sizeof(cb));

                [enc setRenderPipelineState:impl_->pipeline];
                [enc setVertexBuffer:impl_->cbBuffer offset:0 atIndex:0];
                [enc setFragmentBuffer:impl_->cbBuffer offset:0 atIndex:0];
                const NSUInteger instances = 1 + std::min(snap.sparks.size(), MotionEngine::kMaxSparks);
                [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip
                        vertexStart:0
                        vertexCount:4
                      instanceCount:instances];
            }

            [enc endEncoding];
            [cmd presentDrawable:drawable];
            [cmd commit];
            s->hasDrawnContent = overlaps;
        }
    }
    return true;
}

} // namespace fc
