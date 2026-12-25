#pragma once

#include "config.h"

#include <string>

namespace fc {

// macOS runtime: overlay windows (one per display), Metal rendering loop,
// global pointer polling, system-cursor hiding and best-effort shape detection.
// All methods must be called on the main thread.
class MacPlatform {
public:
    MacPlatform();
    ~MacPlatform();

    bool Init(std::string* err);
    void Shutdown();

    void SetConfig(const AppConfig& cfg);
    const AppConfig& Config() const;

    void SetEnabled(bool enabled);
    bool Enabled() const;

    // Advance one frame. Returns true while the engine still needs high-rate
    // (display-synced) frames; false once fully settled so the driver can idle.
    bool Tick(double nowSec);

    void ScreensDidChange();

    // Re-assert overlay windows above all other windows (space/app switches).
    void ReassertTopmost();

    // Ask macOS for Accessibility permission (enables I-beam / hand detection).
    void RequestAccessibility();

    struct Impl;

private:
    Impl* impl_ = nullptr;
};

} // namespace fc
