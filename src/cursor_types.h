#pragma once

// Platform-neutral cursor shape / control-mode enums shared by motion_engine
// and the per-platform cursor guards (Win32 CursorGuard, macOS MacCursorGuard).

namespace fc {

enum class CursorShape : int {
    Arrow       = 0,  // OCR_NORMAL      / IDC_ARROW
    Hand        = 1,  // OCR_HAND        / IDC_HAND
    IBeam       = 2,  // OCR_IBEAM       / IDC_IBEAM
    ResizeH     = 3,  // OCR_SIZEWE      / IDC_SIZEWE
    ResizeV     = 4,  // OCR_SIZENS      / IDC_SIZENS
    ResizeNWSE  = 5,  // OCR_SIZENWSE    / IDC_SIZENWSE
    ResizeNESW  = 6,  // OCR_SIZENESW    / IDC_SIZENESW
    Cross       = 7,  // OCR_CROSS       / IDC_CROSS
    MoveAll     = 8,  // OCR_SIZEALL     / IDC_SIZEALL
    AppStarting = 9,  // OCR_APPSTARTING / IDC_APPSTARTING (arrow + spinning liquid arc)
    Wait        = 10, // OCR_WAIT        / IDC_WAIT (luminous spinning liquid ring)
    Grab        = 11, // Application-owned hands have no Win32 system slots
    Grabbing    = 12,
    Count       = 13
};

inline bool IsAnimatedCursorShape(CursorShape s) {
    return s == CursorShape::AppStarting || s == CursorShape::Wait;
}

enum class CursorControlMode {
    CustomCursorAndTrail, // Recognized cursor hidden; render unified SDF shape + morph + trail
    TrailOnly,            // Custom app cursor (e.g. PS brush) or user chose not to hide system cursors
    Suspended             // Hidden by app/game, fullscreen game, unliftable higher-band/elevated window, or paused
};

struct CursorGuardState {
    CursorControlMode mode = CursorControlMode::Suspended;
    CursorShape shape = CursorShape::Arrow;
    bool requestTopmostRefresh = false;
};

} // namespace fc
