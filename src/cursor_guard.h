#pragma once

#include "cursor_types.h"

#if defined(_WIN32)

#include <Windows.h>
#include <array>
#include <string>
#include <vector>

namespace fc {

class CursorGuard {
public:
    CursorGuard();
    ~CursorGuard();

    bool Initialize();
    void Shutdown();

    // Emergency restore safe to call from crash/exit/guardian handlers
    static void EmergencyRestoreSystemCursors();

    // Returns true if current process is running with genuine Windows UIAccess (ZBID_UIACCESS)
    static bool IsCurrentProcessUIAccess();

    // Update hiding state and detect exact active cursor shape.
    // desktopAccessible is false when UAC Secure Desktop or Lock Screen is active.
    CursorGuardState Update(
        bool userEnabled,
        bool wantHideSystemCursors,
        bool pauseInFullscreen,
        bool desktopAccessible,
        POINT cursorPt,
        const std::vector<HWND>& overlayWindows,
        const std::vector<std::string>& disabledProcesses = {});

    bool AreSystemCursorsHidden() const { return cursorsHidden_; }

private:
    static constexpr size_t kSlotCount = static_cast<size_t>(CursorShape::Grab);

    bool CreateTransparentCursorSlots();
    void SetCursorsHidden(bool hide);
    bool DetectShapeFromHandle(HCURSOR hCur, CursorShape& outShape) const;
    bool MatchTransparentSlotClone(HCURSOR hCur, ULONGLONG now, CursorShape& outShape);
    bool TryGrab(HCURSOR cursor, ULONGLONG now, CursorShape& shape);
    bool IsFullscreenAppActive(HWND fg) const;
    bool IsDisabledProcessForeground(HWND fg, const std::vector<std::string>& disabledProcesses) const;
    bool IsStrictlyUnliftableWindow(HWND hitHwnd, HWND rootHwnd, DWORD selfBand) const;
    bool IsPointOccludedAboveOverlays(POINT pt, const std::vector<HWND>& overlayWindows, bool& outRequestTopmost);

    using GetWindowBandFn = BOOL(WINAPI*)(HWND, PDWORD);

    std::array<HCURSOR, kSlotCount> transparentCursors_{};
    std::array<HCURSOR, kSlotCount> savedCursors_{};
    std::array<HCURSOR, kSlotCount> sharedHandles_{};

    GetWindowBandFn getWindowBand_ = nullptr;
    DWORD selfOverlayBand_ = 1; // ZBID_DESKTOP by default; queried live from overlay HWND
    bool selfBandQueried_ = false;

    bool initialized_ = false;
    bool selfElevated_ = false;
    bool selfUIAccess_ = false;
    bool cursorsHidden_ = false;
    bool magInitialized_ = false;
    ULONGLONG retryMagAfter_ = 0;
    HCURSOR grabCursor_ = nullptr;
    CursorShape cachedGrab_ = CursorShape::Count;
    ULONGLONG grabCacheUntil_ = 0;
    HCURSOR blankCheckCursor_ = nullptr;
    CursorShape cachedBlankSlot_ = CursorShape::Count;
    ULONGLONG blankCheckUntil_ = 0;
    bool occludedState_ = false;
    bool cachedZOrderOccluded_ = false;
    HWND cachedHit_ = nullptr;
    HWND cachedHitRoot_ = nullptr;
    HWND lastLiftAttemptHwnd_ = nullptr;
    int liftAttemptsForHwnd_ = 0;
    bool cachedHitUnliftable_ = false;
    ULONGLONG lastZOrderPollMs_ = 0;
    ULONGLONG lastOcclusionChangeMs_ = 0;
    ULONGLONG lastFullscreenCheckMs_ = 0;
    HWND lastForeground_ = nullptr;
    ULONGLONG lastEmergencyRestoreMs_ = 0;
    ULONGLONG lastRestoreAttemptMs_ = 0;
    ULONGLONG lastLiftAttemptMs_ = 0;
    bool cachedFullscreen_ = false;
};

} // namespace fc

#endif // _WIN32
