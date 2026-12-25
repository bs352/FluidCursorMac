#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#include <cmath>
#include <memory>
#include <string>
#include <vector>

#include "config.h"
#include "platform.h"

using namespace fc;

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

static NSString* FromWide(const wchar_t* ws) {
    if (!ws) return @"";
    size_t n = 0;
    while (ws[n]) ++n;
    // wchar_t is UTF-32 on macOS
    return [[NSString alloc] initWithBytes:ws length:n * sizeof(wchar_t) encoding:NSUTF32LittleEndianStringEncoding] ?: @"";
}

static std::wstring WideFromUtf8(const std::string& s) {
    std::wstring out;
    size_t i = 0;
    while (i < s.size()) {
        unsigned char c = static_cast<unsigned char>(s[i]);
        uint32_t cp = 0;
        size_t extra = 0;
        if (c < 0x80) { cp = c; }
        else if ((c & 0xE0) == 0xC0) { cp = c & 0x1F; extra = 1; }
        else if ((c & 0xF0) == 0xE0) { cp = c & 0x0F; extra = 2; }
        else if ((c & 0xF8) == 0xF0) { cp = c & 0x07; extra = 3; }
        else { ++i; continue; }
        ++i;
        for (size_t k = 0; k < extra && i < s.size(); ++k, ++i) {
            cp = (cp << 6) | (static_cast<unsigned char>(s[i]) & 0x3F);
        }
        out.push_back(static_cast<wchar_t>(cp));
    }
    return out;
}

static NSString* ConfigFilePath() {
    NSArray* dirs = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
    NSString* base = dirs.firstObject ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support"];
    NSString* dir = [base stringByAppendingPathComponent:@"FluidCursor"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:@"config.json"];
}

// Menu / settings command ids (same numbering as the Windows tray menu).
enum : NSInteger {
    kCmdOpenSettings       = 1000,
    kCmdToggleEnable       = 1001,

    kCmdPresetMist         = 1010,
    kCmdPresetSkydive      = 1011,
    kCmdPresetObsidian     = 1012,
    kCmdPresetPure         = 1013,
    kCmdPresetCustom       = 1014,
    kCmdPresetInvert       = 1015,

    kCmdStyleSkydive       = 1050,
    kCmdStyleClassic       = 1051,
    kCmdStyleOsu           = 1052,
    kCmdStyleDot           = 1053,
    kCmdStylePaperPlane    = 1054,

    kCmdTrailComet         = 1060,
    kCmdTrailNeon          = 1061,
    kCmdTrailBeads         = 1062,
    kCmdTrailMinimal       = 1063,
    kCmdTrailFluid         = 1064,

    kCmdAutoHideOff        = 1070,
    kCmdAutoHide2          = 1071,
    kCmdAutoHide5          = 1072,
    kCmdAutoHide10         = 1073,

    kCmdToggleClickPulse   = 1021,
    kCmdTogglePhysicsBlur  = 1025,
    kCmdToggleHideTray     = 1026,
    kCmdToggleShakeLocate  = 1027,
    kCmdToggleExcludeCap   = 1028,
    kCmdToggleHotkeys      = 1029,
    kCmdToggleSpeedColors  = 1080,
    kCmdToggleSlash        = 1081,
    kCmdToggleSparks       = 1082,
    kCmdToggleKeepArrow    = 1035,

    kCmdOpenConfig         = 1030,
    kCmdCheckUpdates       = 1033,
    kCmdAccessibility      = 1034,
    kCmdExit               = 1099
};

// ---------------------------------------------------------------------------
// Global hotkeys (Carbon RegisterEventHotKey — works without permissions)
// ---------------------------------------------------------------------------

static bool ParseHotkey(const std::string& spec, UInt32& outMods, UInt32& outKeyCode) {
    outMods = 0;
    outKeyCode = UINT32_MAX;
    auto toLower = [](std::string s) {
        for (char& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
        return s;
    };
    std::string s = spec;
    std::string token;
    std::vector<std::string> tokens;
    for (size_t i = 0; i <= s.size(); ++i) {
        if (i == s.size() || s[i] == '+') {
            tokens.push_back(toLower(token));
            token.clear();
        } else {
            token.push_back(s[i]);
        }
    }
    for (const auto& t : tokens) {
        if (t.empty()) continue;
        if (t == "ctrl" || t == "control") outMods |= controlKey;
        else if (t == "alt" || t == "option") outMods |= optionKey;
        else if (t == "shift") outMods |= shiftKey;
        else if (t == "win" || t == "meta" || t == "cmd" || t == "command" || t == "super") outMods |= cmdKey;
        else if (t.size() >= 2 && t[0] == 'f') {
            int n = 0;
            try { n = std::stoi(t.substr(1)); } catch (...) { n = 0; }
            static const UInt32 fkeys[20] = {
                kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
            };
            if (n >= 1 && n <= 20) outKeyCode = fkeys[n - 1];
        } else if (t.size() == 1) {
            char c = t[0];
            if (c >= '0' && c <= '9') {
                static const UInt32 digits[10] = {
                    kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
                    kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9
                };
                outKeyCode = digits[c - '0'];
            } else if (c >= 'a' && c <= 'z') {
                TISInputSourceRef src = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
                if (src) {
                    CFDataRef data = static_cast<CFDataRef>(TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData));
                    if (data) {
                        const UCKeyboardLayout* layout = reinterpret_cast<const UCKeyboardLayout*>(CFDataGetBytePtr(data));
                        UniChar want = static_cast<UniChar>(toupper(static_cast<unsigned char>(c)));
                        for (UInt32 kc = 0; kc < 128; ++kc) {
                            UInt32 dead = 0;
                            UniChar chars[4];
                            UniCharCount len = 0;
                            if (UCKeyTranslate(layout, static_cast<UInt16>(kc), kUCKeyActionDown, 0,
                                               static_cast<UInt32>(LMGetKbdType()), kUCKeyTranslateNoDeadKeysMask,
                                               &dead, 4, &len, chars) == noErr && len >= 1) {
                                if (toupper(chars[0]) == want) { outKeyCode = kc; break; }
                            }
                        }
                    }
                    CFRelease(src);
                }
            }
        }
    }
    return outMods != 0 && outKeyCode != UINT32_MAX;
}

// ---------------------------------------------------------------------------
// Settings window
// ---------------------------------------------------------------------------

struct SliderDef {
    const char* title;
    float AppConfig::* field;
    int AppConfig::* ifield;
    float mn, mx;
    int dec;
};

static const SliderDef kSliders[] = {
    { "指针尺寸",        &AppConfig::arrowSize,        nullptr,              12.0f, 56.0f,   1 },
    { "拖尾宽度",        &AppConfig::trailWidth,       nullptr,              3.0f,  32.0f,   1 },
    { "拖尾时长 (ms)",   &AppConfig::trailDurationMs,  nullptr,              60.0f, 600.0f,  0 },
    { "拖尾不透明度",    &AppConfig::trailOpacity,     nullptr,              0.05f, 1.0f,    2 },
    { "指针不透明度",    &AppConfig::arrowOpacity,     nullptr,              0.2f,  1.0f,    2 },
    { "开始变形速度",    &AppConfig::morphStartSpeed,  nullptr,              40.0f, 1200.0f, 0 },
    { "完全变形速度",    &AppConfig::morphFullSpeed,   nullptr,              200.0f, 4000.0f, 0 },
    { "融入过渡 (ms)",   &AppConfig::morphInMs,        nullptr,              15.0f, 300.0f,  0 },
    { "恢复过渡 (ms)",   &AppConfig::morphOutMs,       nullptr,              30.0f, 500.0f,  0 },
    { "柔光强度",        &AppConfig::glowStrength,     nullptr,              0.0f,  1.0f,    2 },
    { "静止自动隐藏 (s)", &AppConfig::autoHideDelaySec, nullptr,             0.0f, 60.0f,   1 },
    { "轨迹节点上限",    nullptr,                      &AppConfig::maxTrailNodes,   12.0f, 128.0f, 0 },
};

static float SliderGet(const AppConfig& c, const SliderDef& d) {
    return d.field ? c.*(d.field) : static_cast<float>(c.*(d.ifield));
}

static void SliderSet(AppConfig& c, const SliderDef& d, float v) {
    if (d.field) c.*(d.field) = v;
    else c.*(d.ifield) = static_cast<int>(std::lround(v));
}

struct CheckDef {
    const char* title;
    bool AppConfig::* field;
};

static const CheckDef kChecks[] = {
    { "速度分级配色",            &AppConfig::speedColors },
    { "空间斩击",                &AppConfig::slashEffect },
    { "火花粒子",                &AppConfig::sparkParticles },
    { "点击反馈",                &AppConfig::clickPulse },
    { "晃动鼠标放大定位",        &AppConfig::shakeToLocate },
    { "变形时保持箭头朝向",      &AppConfig::keepArrowOrientation },
    { "物理运动模糊拖尾",        &AppConfig::physicsMotionBlur },
    { "截图与录屏中隐藏",        &AppConfig::excludeFromCapture },
    { "启用全局快捷键",          &AppConfig::enableHotkeys },
    { "隐藏菜单栏图标",          &AppConfig::hideTrayIcon },
};

@class AppDelegate;

@interface FCSettingsWindow : NSObject <NSWindowDelegate>
@property (nonatomic, weak) AppDelegate* delegate;
@property (nonatomic, strong) NSWindow* window;
- (void)showWithConfig:(const AppConfig&)cfg enabled:(bool)enabled;
- (void)syncWithConfig:(const AppConfig&)cfg enabled:(bool)enabled;
@end

// ---------------------------------------------------------------------------
// App delegate
// ---------------------------------------------------------------------------

@interface AppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
- (void)applyConfig:(AppConfig)cfg save:(BOOL)save;
- (void)setEnabled:(BOOL)enabled;
- (void)openSettings;
- (void)handleHotkeyId:(UInt32)hkId;
- (void)rebuildHotkeys;
- (void)runMenuCommand:(NSInteger)tag;
- (const AppConfig&)currentConfig;
- (bool)isEnabled;
- (NSWindow*)settingsWindow;
@end

@interface AppDelegate () {
    std::unique_ptr<ConfigManager> _configMgr;
    std::unique_ptr<MacPlatform> _platform;
    bool _enabled;
    bool _settingsOpen;
    UInt32 _hkToggleMods, _hkToggleKey, _hkSettingsMods, _hkSettingsKey;
    bool _hkToggleValid, _hkSettingsValid;
    EventHotKeyRef _hkToggleRef, _hkSettingsRef;
    std::string _regToggleSpec, _regSettingsSpec;
    bool _regEnabled;
    NSTimer* _reloadTimer;
}
@property (nonatomic, strong) NSStatusItem* statusItem;
@property (nonatomic, strong) NSMenu* statusMenu;
@property (nonatomic, strong) NSMenu* presetsMenu;
@property (nonatomic, strong) NSMenu* stylesMenu;
@property (nonatomic, strong) NSMenu* trailsMenu;
@property (nonatomic, strong) NSMenu* autoHideMenu;
@property (nonatomic, strong) NSMenu* effectsMenu;
@property (nonatomic, strong) FCSettingsWindow* settings;
@property (nonatomic, strong) id<NSObject> activityToken;
@end

static AppDelegate* gAppDelegate = nil;
static bool gOpenSettingsAtLaunch = false;

static OSStatus HotkeyEventHandler(EventHandlerCallRef, EventRef event, void*) {
    EventHotKeyID hk{};
    GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, nullptr, sizeof(hk), nullptr, &hk);
    AppDelegate* d = gAppDelegate;
    if (d) [d handleHotkeyId:hk.id];
    return noErr;
}

@implementation AppDelegate

- (const AppConfig&)currentConfig {
    return _configMgr->Get();
}

- (bool)isEnabled {
    return _enabled;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication*)sender {
    (void)sender;
    return NO;
}

- (void)applicationDidFinishLaunching:(NSNotification*)notification {
    (void)notification;
    gAppDelegate = self;

    // Single instance: a second launch asks the running instance to open its
    // settings window and exits (duplicate overlays would fight over window
    // ordering and cursor visibility).
    NSString* bundleID = [NSBundle mainBundle].bundleIdentifier ?: @"com.fluidcursor.mac";
    for (NSRunningApplication* other in [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleID]) {
        if (other.processIdentifier != getpid() && !other.terminated) {
            [[NSDistributedNotificationCenter defaultCenter]
                postNotificationName:@"com.fluidcursor.mac.openSettings" object:nil];
            [NSApp terminate:nil];
            return;
        }
    }
    [[NSDistributedNotificationCenter defaultCenter] addObserver:self
                                                      selector:@selector(remoteOpenSettings:)
                                                          name:@"com.fluidcursor.mac.openSettings"
                                                        object:nil];

    _enabled = true;
    _hkToggleRef = nullptr;
    _hkSettingsRef = nullptr;
    _hkToggleValid = _hkSettingsValid = false;
    _regEnabled = false;

    NSString* cfgPath = ConfigFilePath();
    _configMgr = std::make_unique<ConfigManager>(WideFromUtf8(cfgPath.UTF8String ?: ""));
    if (!_configMgr->Load()) {
        // File did not exist yet or was invalid: Load() writes defaults when missing.
    }

    _platform = std::make_unique<MacPlatform>();
    std::string err;
    if (!_platform->Init(&err)) {
        NSAlert* alert = [[NSAlert alloc] init];
        alert.messageText = @"FluidCursor 启动失败";
        alert.informativeText = [NSString stringWithUTF8String:err.c_str()];
        [alert addButtonWithTitle:@"退出"];
        [alert runModal];
        [NSApp terminate:nil];
        return;
    }
    _platform->SetConfig(_configMgr->Get());
    _platform->SetEnabled(_enabled);

    [self buildStatusItem];
    [self rebuildHotkeys];

    NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(screensDidChange:)
               name:NSApplicationDidChangeScreenParametersNotification object:nil];
    [nc addObserver:self selector:@selector(willTerminate:)
               name:NSApplicationWillTerminateNotification object:nil];

    // Space switches / app activations can demote the overlay behind other
    // windows on macOS; re-assert topmost order on those transitions.
    NSNotificationCenter* wsnc = [NSWorkspace sharedWorkspace].notificationCenter;
    [wsnc addObserver:self selector:@selector(reassertTopmost:) name:NSWorkspaceActiveSpaceDidChangeNotification object:nil];
    [wsnc addObserver:self selector:@selector(reassertTopmost:) name:NSWorkspaceDidActivateApplicationNotification object:nil];
    [wsnc addObserver:self selector:@selector(reassertTopmost:) name:NSWorkspaceDidWakeNotification object:nil];

    // This overlay is never the frontmost app; keep App Nap from throttling
    // its timers/rendering while it sits in the background.
    self.activityToken = [[NSProcessInfo processInfo] beginActivityWithOptions:(NSActivityUserInitiated | NSActivityLatencyCritical)
                                                                         reason:@"FluidCursor overlay rendering"];

    // Config hot reload (editing config.json by hand or via "打开配置文件").
    _reloadTimer = [NSTimer timerWithTimeInterval:0.8 target:self selector:@selector(pollReload:) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_reloadTimer forMode:NSRunLoopCommonModes];

    if (gOpenSettingsAtLaunch) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self openSettings]; });
    }
}

- (void)applicationWillTerminate:(NSNotification*)notification {
    (void)notification;
    if (_platform) _platform->Shutdown();
    if (self.activityToken) {
        [[NSProcessInfo processInfo] endActivity:self.activityToken];
        self.activityToken = nil;
    }
}

- (void)willTerminate:(NSNotification*)n {
    (void)n;
    if (_platform) _platform->Shutdown();
}

- (void)remoteOpenSettings:(NSNotification*)n {
    (void)n;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self openSettings];
    });
}

- (void)reassertTopmost:(NSNotification*)n {
    (void)n;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_platform) self->_platform->ReassertTopmost();
    });
    // The Space / Mission Control transition animates; raise again once it settles.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self->_platform) self->_platform->ReassertTopmost();
    });
}

- (void)screensDidChange:(NSNotification*)n {
    (void)n;
    // Deferred so AppKit finishes updating NSScreen state first.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_platform) self->_platform->ScreensDidChange();
    });
}

- (void)pollReload:(NSTimer*)t {
    (void)t;
    if (!_configMgr) return;
    if (_configMgr->PollHotReload()) {
        [self applyConfig:_configMgr->Get() save:NO];
        BOOL en = _enabled;
        AppConfig cfg = _configMgr->Get();
        if (_settingsOpen) [self.settings syncWithConfig:cfg enabled:en];
        [self syncMenuStates];
    }
}

// --- menu ------------------------------------------------------------------

- (void)buildStatusItem {
    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    NSStatusBarButton* button = self.statusItem.button;
    if (@available(macOS 11.0, *)) {
        NSImage* img = [NSImage imageWithSystemSymbolName:@"cursorarrow.rays" accessibilityDescription:@"FluidCursor"];
        if (!img) img = [NSImage imageWithSystemSymbolName:@"cursorarrow" accessibilityDescription:@"FluidCursor"];
        [img setTemplate:YES];
        button.image = img;
    } else {
        button.title = @"FC";
    }
    button.toolTip = @"FluidCursor";

    NSMenu* menu = [[NSMenu alloc] initWithTitle:@"FluidCursor"];
    menu.delegate = self;
    [self addItemToMenu:menu title:@"启用动态指针特效" tag:kCmdToggleEnable key:@""];
    [self addItemToMenu:menu title:@"打开设置…" tag:kCmdOpenSettings key:@","];
    [menu addItem:[NSMenuItem separatorItem]];

    NSMenu* presets = [self submenuInMenu:menu title:@"颜色主题"];
    self.presetsMenu = presets;
    [self addItemToMenu:presets title:@"极简雾白" tag:kCmdPresetMist key:@""];
    [self addItemToMenu:presets title:@"Skydive 冰蓝清透" tag:kCmdPresetSkydive key:@""];
    [self addItemToMenu:presets title:@"墨曜暗灰" tag:kCmdPresetObsidian key:@""];
    [self addItemToMenu:presets title:@"极轻幽影" tag:kCmdPresetPure key:@""];
    [self addItemToMenu:presets title:@"黑白反差" tag:kCmdPresetInvert key:@""];
    [self addItemToMenu:presets title:@"自定义配色 (HEX)" tag:kCmdPresetCustom key:@""];

    NSMenu* styles = [self submenuInMenu:menu title:@"指针样式"];
    self.stylesMenu = styles;
    [self addItemToMenu:styles title:@"Skydive 圆角无柄" tag:kCmdStyleSkydive key:@""];
    [self addItemToMenu:styles title:@"经典带柄锐角" tag:kCmdStyleClassic key:@""];
    [self addItemToMenu:styles title:@"osu! 圆环准星" tag:kCmdStyleOsu key:@""];
    [self addItemToMenu:styles title:@"极简悬浮光点" tag:kCmdStyleDot key:@""];
    [self addItemToMenu:styles title:@"极简纸飞机" tag:kCmdStylePaperPlane key:@""];

    NSMenu* trails = [self submenuInMenu:menu title:@"拖尾风格"];
    self.trailsMenu = trails;
    [self addItemToMenu:trails title:@"液态彗星流光" tag:kCmdTrailComet key:@""];
    [self addItemToMenu:trails title:@"霓虹辉光丝带" tag:kCmdTrailNeon key:@""];
    [self addItemToMenu:trails title:@"osu! 光点尾迹" tag:kCmdTrailBeads key:@""];
    [self addItemToMenu:trails title:@"极细轻盈丝线" tag:kCmdTrailMinimal key:@""];
    [self addItemToMenu:trails title:@"流体虹彩涡流" tag:kCmdTrailFluid key:@""];

    NSMenu* autoHide = [self submenuInMenu:menu title:@"静止自动隐藏"];
    self.autoHideMenu = autoHide;
    [self addItemToMenu:autoHide title:@"关闭" tag:kCmdAutoHideOff key:@""];
    [self addItemToMenu:autoHide title:@"2 秒" tag:kCmdAutoHide2 key:@""];
    [self addItemToMenu:autoHide title:@"5 秒" tag:kCmdAutoHide5 key:@""];
    [self addItemToMenu:autoHide title:@"10 秒" tag:kCmdAutoHide10 key:@""];

    NSMenu* effects = [self submenuInMenu:menu title:@"高速特效与行为"];
    self.effectsMenu = effects;
    [self addItemToMenu:effects title:@"速度分级配色" tag:kCmdToggleSpeedColors key:@""];
    [self addItemToMenu:effects title:@"空间斩击" tag:kCmdToggleSlash key:@""];
    [self addItemToMenu:effects title:@"火花粒子" tag:kCmdToggleSparks key:@""];
    [self addItemToMenu:effects title:@"点击反馈" tag:kCmdToggleClickPulse key:@""];
    [self addItemToMenu:effects title:@"物理运动模糊拖尾" tag:kCmdTogglePhysicsBlur key:@""];
    [self addItemToMenu:effects title:@"晃动鼠标放大定位" tag:kCmdToggleShakeLocate key:@""];
    [self addItemToMenu:effects title:@"变形时保持箭头朝向" tag:kCmdToggleKeepArrow key:@""];
    [effects addItem:[NSMenuItem separatorItem]];
    [self addItemToMenu:effects title:@"截图与录屏中隐藏" tag:kCmdToggleExcludeCap key:@""];
    [self addItemToMenu:effects title:@"启用全局快捷键" tag:kCmdToggleHotkeys key:@""];
    [self addItemToMenu:effects title:@"隐藏菜单栏图标" tag:kCmdToggleHideTray key:@""];

    [menu addItem:[NSMenuItem separatorItem]];
    [self addItemToMenu:menu title:@"打开配置文件" tag:kCmdOpenConfig key:@""];
    [self addItemToMenu:menu title:@"辅助功能权限（文字/手型识别）…" tag:kCmdAccessibility key:@""];
    [self addItemToMenu:menu title:@"前往 GitHub Releases" tag:kCmdCheckUpdates key:@""];
    [menu addItem:[NSMenuItem separatorItem]];
    [self addItemToMenu:menu title:@"退出 FluidCursor" tag:kCmdExit key:@""];

    self.statusMenu = menu;
    self.statusItem.menu = menu;
    self.statusItem.visible = !_configMgr->Get().hideTrayIcon;
    [self syncMenuStates];
}

- (void)addItemToMenu:(NSMenu*)menu title:(NSString*)title tag:(NSInteger)tag key:(NSString*)key {
    NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:title action:@selector(menuItemClicked:) keyEquivalent:key];
    item.target = self;
    item.tag = tag;
    [menu addItem:item];
}

- (NSMenu*)submenuInMenu:(NSMenu*)parent title:(NSString*)title {
    NSMenuItem* holder = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    NSMenu* sub = [[NSMenu alloc] initWithTitle:title];
    holder.submenu = sub;
    [parent addItem:holder];
    return sub;
}

- (void)setCheck:(NSInteger)tag in:(NSMenu*)menu on:(BOOL)on {
    NSMenuItem* item = [menu itemWithTag:tag];
    item.state = on ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)menuWillOpen:(NSMenu*)menu {
    [self syncMenuStates];
}

- (void)syncMenuStates {
    if (!self.statusMenu) return;
    const AppConfig& cfg = _configMgr->Get();
    NSMenu* m = self.statusMenu;
    [[m itemWithTag:kCmdToggleEnable] setState:_enabled ? NSControlStateValueOn : NSControlStateValueOff];

    // NSMenu's itemWithTag: does not search submenus, so use the stored refs.
    NSMenu* presets = self.presetsMenu;
    for (NSInteger t = kCmdPresetMist; t <= kCmdPresetInvert; ++t) {
        NSMenuItem* it = [presets itemWithTag:t];
        ThemePreset p = ThemePreset::Mist;
        switch (t) {
            case kCmdPresetSkydive: p = ThemePreset::Skydive; break;
            case kCmdPresetObsidian: p = ThemePreset::Obsidian; break;
            case kCmdPresetPure: p = ThemePreset::Pure; break;
            case kCmdPresetCustom: p = ThemePreset::Custom; break;
            case kCmdPresetInvert: p = ThemePreset::Invert; break;
            default: p = ThemePreset::Mist; break;
        }
        it.state = (cfg.preset == p) ? NSControlStateValueOn : NSControlStateValueOff;
    }
    NSMenu* styles = self.stylesMenu;
    for (NSInteger t = kCmdStyleSkydive; t <= kCmdStylePaperPlane; ++t) {
        [styles itemWithTag:t].state = (static_cast<int>(cfg.cursorStyle) == (t - kCmdStyleSkydive)) ? NSControlStateValueOn : NSControlStateValueOff;
    }
    NSMenu* trails = self.trailsMenu;
    for (NSInteger t = kCmdTrailComet; t <= kCmdTrailFluid; ++t) {
        [trails itemWithTag:t].state = (static_cast<int>(cfg.trailStyle) == (t - kCmdTrailComet)) ? NSControlStateValueOn : NSControlStateValueOff;
    }
    NSMenu* autoHide = self.autoHideMenu;
    [self setCheck:kCmdAutoHideOff in:autoHide on:cfg.autoHideDelaySec < 0.05f];
    [self setCheck:kCmdAutoHide2 in:autoHide on:std::abs(cfg.autoHideDelaySec - 2.0f) < 0.05f];
    [self setCheck:kCmdAutoHide5 in:autoHide on:std::abs(cfg.autoHideDelaySec - 5.0f) < 0.05f];
    [self setCheck:kCmdAutoHide10 in:autoHide on:std::abs(cfg.autoHideDelaySec - 10.0f) < 0.05f];

    NSMenu* effects = self.effectsMenu;
    [self setCheck:kCmdToggleSpeedColors in:effects on:cfg.speedColors];
    [self setCheck:kCmdToggleSlash in:effects on:cfg.slashEffect];
    [self setCheck:kCmdToggleSparks in:effects on:cfg.sparkParticles];
    [self setCheck:kCmdToggleClickPulse in:effects on:cfg.clickPulse];
    [self setCheck:kCmdTogglePhysicsBlur in:effects on:cfg.physicsMotionBlur];
    [self setCheck:kCmdToggleShakeLocate in:effects on:cfg.shakeToLocate];
    [self setCheck:kCmdToggleKeepArrow in:effects on:cfg.keepArrowOrientation];
    [self setCheck:kCmdToggleExcludeCap in:effects on:cfg.excludeFromCapture];
    [self setCheck:kCmdToggleHotkeys in:effects on:cfg.enableHotkeys];
    [self setCheck:kCmdToggleHideTray in:effects on:cfg.hideTrayIcon];
}

- (void)menuItemClicked:(NSMenuItem*)item {
    [self runMenuCommand:item.tag];
}

- (void)runMenuCommand:(NSInteger)tag {
    AppConfig cfg = _configMgr->Get();
    switch (tag) {
        case kCmdOpenSettings:
            [self openSettings];
            return;
        case kCmdToggleEnable:
            [self setEnabled:!_enabled];
            [self syncMenuStates];
            return;
        case kCmdPresetMist:     cfg.preset = ThemePreset::Mist; break;
        case kCmdPresetSkydive:  cfg.preset = ThemePreset::Skydive; break;
        case kCmdPresetObsidian: cfg.preset = ThemePreset::Obsidian; break;
        case kCmdPresetPure:     cfg.preset = ThemePreset::Pure; break;
        case kCmdPresetCustom:   cfg.preset = ThemePreset::Custom; break;
        case kCmdPresetInvert:   cfg.preset = ThemePreset::Invert; break;
        case kCmdStyleSkydive:   cfg.cursorStyle = CursorStyle::Skydive; break;
        case kCmdStyleClassic:   cfg.cursorStyle = CursorStyle::Classic; break;
        case kCmdStyleOsu:       cfg.cursorStyle = CursorStyle::Osu; break;
        case kCmdStyleDot:       cfg.cursorStyle = CursorStyle::Dot; break;
        case kCmdStylePaperPlane: cfg.cursorStyle = CursorStyle::PaperPlane; break;
        case kCmdTrailComet:     cfg.trailStyle = TrailStyle::Comet; break;
        case kCmdTrailNeon:      cfg.trailStyle = TrailStyle::Neon; break;
        case kCmdTrailBeads:     cfg.trailStyle = TrailStyle::Beads; break;
        case kCmdTrailMinimal:   cfg.trailStyle = TrailStyle::Minimal; break;
        case kCmdTrailFluid:     cfg.trailStyle = TrailStyle::Fluid; break;
        case kCmdAutoHideOff:    cfg.autoHideDelaySec = 0.0f; break;
        case kCmdAutoHide2:      cfg.autoHideDelaySec = 2.0f; break;
        case kCmdAutoHide5:      cfg.autoHideDelaySec = 5.0f; break;
        case kCmdAutoHide10:     cfg.autoHideDelaySec = 10.0f; break;
        case kCmdToggleSpeedColors:  cfg.speedColors = !cfg.speedColors; break;
        case kCmdToggleSlash:        cfg.slashEffect = !cfg.slashEffect; break;
        case kCmdToggleSparks:       cfg.sparkParticles = !cfg.sparkParticles; break;
        case kCmdToggleClickPulse:   cfg.clickPulse = !cfg.clickPulse; break;
        case kCmdTogglePhysicsBlur:  cfg.physicsMotionBlur = !cfg.physicsMotionBlur; break;
        case kCmdToggleShakeLocate:  cfg.shakeToLocate = !cfg.shakeToLocate; break;
        case kCmdToggleKeepArrow:    cfg.keepArrowOrientation = !cfg.keepArrowOrientation; break;
        case kCmdToggleExcludeCap:   cfg.excludeFromCapture = !cfg.excludeFromCapture; break;
        case kCmdToggleHotkeys:      cfg.enableHotkeys = !cfg.enableHotkeys; break;
        case kCmdToggleHideTray:     cfg.hideTrayIcon = !cfg.hideTrayIcon; break;
        case kCmdOpenConfig: {
            NSString* path = ConfigFilePath();
            NSTask* task = [[NSTask alloc] init];
            task.launchPath = @"/usr/bin/open";
            task.arguments = @[@"-e", path];
            @try { [task launch]; } @catch (NSException* e) { (void)e; }
            return;
        }
        case kCmdAccessibility:
            if (_platform) _platform->RequestAccessibility();
            return;
        case kCmdCheckUpdates: {
            [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://github.com/bs352/FluidCursorMac/releases/latest"]];
            return;
        }
        case kCmdExit:
            [NSApp terminate:nil];
            return;
        default:
            return;
    }
    [self applyConfig:cfg save:YES];
}

- (void)applyConfig:(AppConfig)cfg save:(BOOL)save {
    _configMgr->UpdateConfig(cfg, save == YES);
    AppConfig now = _configMgr->Get();
    if (_platform) _platform->SetConfig(now);
    self.statusItem.visible = !now.hideTrayIcon;
    [self rebuildHotkeys];
    if (_settingsOpen) [self.settings syncWithConfig:now enabled:_enabled];
    [self syncMenuStates];
}

- (void)setEnabled:(BOOL)enabled {
    _enabled = enabled == YES;
    if (_platform) _platform->SetEnabled(_enabled);
}

// --- hotkeys ---------------------------------------------------------------

- (void)rebuildHotkeys {
    const AppConfig& cur = _configMgr->Get();
    if (cur.enableHotkeys == _regEnabled &&
        cur.toggleHotkey == _regToggleSpec && cur.settingsHotkey == _regSettingsSpec) {
        return;
    }
    _regEnabled = cur.enableHotkeys;
    _regToggleSpec = cur.toggleHotkey;
    _regSettingsSpec = cur.settingsHotkey;
    EventHotKeyRef* refs[2] = { &_hkToggleRef, &_hkSettingsRef };
    for (EventHotKeyRef* r : refs) {
        if (*r) { UnregisterEventHotKey(*r); *r = nullptr; }
    }
    _hkToggleValid = _hkSettingsValid = false;
    const AppConfig& cfg = _configMgr->Get();
    if (!cfg.enableHotkeys) return;

    static bool installed = false;
    if (!installed) {
        EventTypeSpec spec{ kEventClassKeyboard, kEventHotKeyPressed };
        InstallEventHandler(GetApplicationEventTarget(), HotkeyEventHandler, 1, &spec, nullptr, nullptr);
        installed = true;
    }
    _hkToggleValid = ParseHotkey(cfg.toggleHotkey, _hkToggleMods, _hkToggleKey);
    if (_hkToggleValid) {
        EventHotKeyID id{ 'FCht', 1 };
        RegisterEventHotKey(_hkToggleKey, _hkToggleMods, id, GetApplicationEventTarget(), 0, &_hkToggleRef);
    }
    _hkSettingsValid = ParseHotkey(cfg.settingsHotkey, _hkSettingsMods, _hkSettingsKey);
    if (_hkSettingsValid) {
        EventHotKeyID id{ 'FCht', 2 };
        RegisterEventHotKey(_hkSettingsKey, _hkSettingsMods, id, GetApplicationEventTarget(), 0, &_hkSettingsRef);
    }
}

- (void)handleHotkeyId:(UInt32)hkId {
    if (hkId == 1) {
        [self setEnabled:!_enabled];
        [self syncMenuStates];
    } else if (hkId == 2) {
        [self openSettings];
    }
}

// --- settings --------------------------------------------------------------

- (NSWindow*)settingsWindow {
    return _settingsOpen ? self.settings.window : nil;
}

- (void)openSettings {
    if (!self.settings) {
        self.settings = [[FCSettingsWindow alloc] init];
        self.settings.delegate = self;
    }
    _settingsOpen = true;
    [self.settings showWithConfig:_configMgr->Get() enabled:_enabled];
    [NSApp activateIgnoringOtherApps:YES];
}

@end

// ---------------------------------------------------------------------------
// Settings window implementation
// ---------------------------------------------------------------------------

@interface FCFlippedView : NSView
@end
@implementation FCFlippedView
- (BOOL)isFlipped { return YES; }
@end

@interface FCSettingsWindow () {
    AppConfig _cfg;
    bool _enabled;
    bool _suppress;
}
@property (nonatomic, strong) NSButton* chkEnabled;
@property (nonatomic, strong) NSPopUpButton* popPreset;
@property (nonatomic, strong) NSPopUpButton* popStyle;
@property (nonatomic, strong) NSPopUpButton* popTrail;
@property (nonatomic, strong) NSMutableArray<NSSlider*>* sliders;
@property (nonatomic, strong) NSMutableArray<NSTextField*>* sliderValues;
@property (nonatomic, strong) NSMutableArray<NSButton*>* checks;
@property (nonatomic, strong) NSTextField* tfColor;
@property (nonatomic, strong) NSTextField* tfAccent;
@property (nonatomic, strong) NSTextField* tfTrailColor;
@property (nonatomic, strong) NSTextField* tfToggleHotkey;
@property (nonatomic, strong) NSTextField* tfSettingsHotkey;
@end

@implementation FCSettingsWindow

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    _sliders = [NSMutableArray array];
    _sliderValues = [NSMutableArray array];
    _checks = [NSMutableArray array];
    [self buildWindow];
    return self;
}

- (NSTextField*)label:(NSString*)text bold:(BOOL)bold {
    NSTextField* l = [NSTextField labelWithString:text];
    l.font = bold ? [NSFont boldSystemFontOfSize:13] : [NSFont systemFontOfSize:13];
    l.translatesAutoresizingMaskIntoConstraints = NO;
    return l;
}

- (NSView*)sliderRowIndex:(NSUInteger)idx cfg:(const AppConfig&)cfg {
    const SliderDef& d = kSliders[idx];
    NSTextField* title = [self label:[NSString stringWithUTF8String:d.title] bold:NO];
    [title.widthAnchor constraintEqualToConstant:132].active = YES;

    const float curVal = SliderGet(cfg, d);
    NSSlider* slider = [NSSlider sliderWithValue:curVal minValue:d.mn maxValue:d.mx target:self action:@selector(sliderChanged:)];
    slider.continuous = YES;
    slider.tag = static_cast<NSInteger>(idx);
    slider.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField* val = [NSTextField labelWithString:@""];
    val.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    val.alignment = NSTextAlignmentRight;
    val.translatesAutoresizingMaskIntoConstraints = NO;
    [val.widthAnchor constraintEqualToConstant:56].active = YES;
    [self updateValueLabel:val def:d v:curVal];

    NSStackView* row = [NSStackView stackViewWithViews:@[title, slider, val]];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.spacing = 8;
    row.alignment = NSLayoutAttributeCenterY;
    [slider.widthAnchor constraintGreaterThanOrEqualToConstant:200].active = YES;
    [_sliders addObject:slider];
    [_sliderValues addObject:val];
    return row;
}

- (void)updateValueLabel:(NSTextField*)l def:(const SliderDef&)d v:(float)v {
    l.stringValue = [NSString stringWithFormat:[NSString stringWithFormat:@"%%.%df", d.dec], v];
}

- (NSPopUpButton*)popupWithItems:(NSArray<NSString*>*)items action:(SEL)sel {
    NSPopUpButton* p = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    [p addItemsWithTitles:items];
    p.target = self;
    p.action = sel;
    p.translatesAutoresizingMaskIntoConstraints = NO;
    [p.widthAnchor constraintEqualToConstant:240].active = YES;
    return p;
}

- (void)buildWindow {
    NSWindow* win = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 520, 720)
                                                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.title = @"FluidCursor 设置";
    win.releasedWhenClosed = NO;
    [win center];
    self.window = win;
    win.delegate = self;

    NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:win.contentView.bounds];
    scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    scroll.hasVerticalScroller = YES;
    scroll.drawsBackground = NO;
    scroll.borderType = NSNoBorder;

    FCFlippedView* doc = [[FCFlippedView alloc] initWithFrame:NSMakeRect(0, 0, 520, 720)];
    doc.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.documentView = doc;

    NSStackView* stack = [[NSStackView alloc] init];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 8;
    stack.edgeInsets = NSEdgeInsetsMake(16, 18, 16, 18);
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [doc addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:doc.topAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:doc.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:doc.trailingAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:doc.bottomAnchor],
        [doc.widthAnchor constraintEqualToConstant:500],
    ]];

    // General
    [stack addArrangedSubview:[self label:@"常规" bold:YES]];
    self.chkEnabled = [NSButton checkboxWithTitle:@"启用动态指针特效" target:self action:@selector(checkChanged:)];
    self.chkEnabled.tag = -1;
    [stack addArrangedSubview:self.chkEnabled];

    NSArray<NSString*>* presetNames = @[@"极简雾白 (视频风格)", @"Skydive 冰蓝清透", @"墨曜暗灰 (高对比)", @"极轻幽影 (深色专注)", @"自定义配色 (HEX)", @"黑白反差 (全背景自适应)"];
    NSArray<NSString*>* styleNames = @[@"Skydive 圆角无柄", @"经典带柄锐角", @"osu! 圆环准星", @"极简悬浮光点", @"极简纸飞机"];
    NSArray<NSString*>* trailNames = @[@"液态彗星流光", @"霓虹辉光丝带", @"osu! 光点尾迹", @"极细轻盈丝线", @"流体虹彩涡流"];
    self.popPreset = [self popupWithItems:presetNames action:@selector(presetChanged:)];
    self.popStyle = [self popupWithItems:styleNames action:@selector(styleChanged:)];
    self.popTrail = [self popupWithItems:trailNames action:@selector(trailChanged:)];
    [stack addArrangedSubview:[self rowWithTitle:@"颜色主题" control:self.popPreset]];
    [stack addArrangedSubview:[self rowWithTitle:@"指针样式" control:self.popStyle]];
    [stack addArrangedSubview:[self rowWithTitle:@"拖尾风格" control:self.popTrail]];

    // Appearance sliders
    [stack addArrangedSubview:[self label:@"外观与拖尾" bold:YES]];
    AppConfig def;
    for (NSUInteger i = 0; i < sizeof(kSliders) / sizeof(kSliders[0]); ++i) {
        [stack addArrangedSubview:[self sliderRowIndex:i cfg:def]];
    }

    // Effects
    [stack addArrangedSubview:[self label:@"特效与行为" bold:YES]];
    for (size_t i = 0; i < sizeof(kChecks) / sizeof(kChecks[0]); ++i) {
        NSButton* c = [NSButton checkboxWithTitle:[NSString stringWithUTF8String:kChecks[i].title]
                                           target:self
                                           action:@selector(checkChanged:)];
        c.tag = static_cast<NSInteger>(i);
        [_checks addObject:c];
        [stack addArrangedSubview:c];
    }

    // Custom colors
    [stack addArrangedSubview:[self label:@"自定义配色 (HEX)" bold:YES]];
    self.tfColor = [self textFieldWithAction:@selector(colorChanged:)];
    self.tfAccent = [self textFieldWithAction:@selector(colorChanged:)];
    self.tfTrailColor = [self textFieldWithAction:@selector(colorChanged:)];
    [stack addArrangedSubview:[self rowWithTitle:@"指针主体色" control:self.tfColor]];
    [stack addArrangedSubview:[self rowWithTitle:@"描边强调色" control:self.tfAccent]];
    [stack addArrangedSubview:[self rowWithTitle:@"拖尾核心色 (可空)" control:self.tfTrailColor]];

    // Hotkeys
    [stack addArrangedSubview:[self label:@"全局快捷键" bold:YES]];
    self.tfToggleHotkey = [self textFieldWithAction:@selector(hotkeyChanged:)];
    self.tfSettingsHotkey = [self textFieldWithAction:@selector(hotkeyChanged:)];
    [stack addArrangedSubview:[self rowWithTitle:@"暂停 / 恢复" control:self.tfToggleHotkey]];
    [stack addArrangedSubview:[self rowWithTitle:@"打开设置" control:self.tfSettingsHotkey]];

    // Buttons
    NSButton* btnReset = [NSButton buttonWithTitle:@"恢复默认" target:self action:@selector(resetDefaults:)];
    NSButton* btnConfig = [NSButton buttonWithTitle:@"打开配置文件" target:self action:@selector(openConfig:)];
    NSButton* btnQuit = [NSButton buttonWithTitle:@"退出 FluidCursor" target:self action:@selector(quitApp:)];
    NSStackView* btnRow = [NSStackView stackViewWithViews:@[btnReset, btnConfig, btnQuit]];
    btnRow.spacing = 8;
    [stack addArrangedSubview:btnRow];

    scroll.documentView = doc;
    win.contentView = scroll;
    [win layoutIfNeeded];
}

- (NSTextField*)textFieldWithAction:(SEL)sel {
    NSTextField* tf = [[NSTextField alloc] initWithFrame:NSZeroRect];
    tf.target = self;
    tf.action = sel;
    tf.translatesAutoresizingMaskIntoConstraints = NO;
    [tf.widthAnchor constraintEqualToConstant:160].active = YES;
    return tf;
}

- (NSView*)rowWithTitle:(NSString*)title control:(NSView*)control {
    NSTextField* l = [self label:title bold:NO];
    [l.widthAnchor constraintEqualToConstant:132].active = YES;
    NSStackView* row = [NSStackView stackViewWithViews:@[l, control]];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.spacing = 8;
    row.alignment = NSLayoutAttributeCenterY;
    return row;
}

- (void)showWithConfig:(const AppConfig&)cfg enabled:(bool)enabled {
    [self syncWithConfig:cfg enabled:enabled];
    [self.window makeKeyAndOrderFront:nil];
}

- (void)syncWithConfig:(const AppConfig&)cfg enabled:(bool)enabled {
    _suppress = true;
    _cfg = cfg;
    _enabled = enabled;
    self.chkEnabled.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
    [self.popPreset selectItemAtIndex:static_cast<NSInteger>(cfg.preset)];
    [self.popStyle selectItemAtIndex:static_cast<NSInteger>(cfg.cursorStyle)];
    [self.popTrail selectItemAtIndex:static_cast<NSInteger>(cfg.trailStyle)];
    for (NSUInteger i = 0; i < _sliders.count; ++i) {
        const SliderDef& d = kSliders[i];
        float v = SliderGet(cfg, d);
        _sliders[i].doubleValue = v;
        [self updateValueLabel:_sliderValues[i] def:d v:v];
    }
    for (size_t i = 0; i < sizeof(kChecks) / sizeof(kChecks[0]) && i < _checks.count; ++i) {
        _checks[i].state = (cfg.*(kChecks[i].field)) ? NSControlStateValueOn : NSControlStateValueOff;
    }
    self.tfColor.stringValue = [NSString stringWithUTF8String:cfg.customColorHex.c_str()];
    self.tfAccent.stringValue = [NSString stringWithUTF8String:cfg.customAccentHex.c_str()];
    self.tfTrailColor.stringValue = [NSString stringWithUTF8String:cfg.customTrailHex.c_str()];
    self.tfToggleHotkey.stringValue = [NSString stringWithUTF8String:cfg.toggleHotkey.c_str()];
    self.tfSettingsHotkey.stringValue = [NSString stringWithUTF8String:cfg.settingsHotkey.c_str()];
    _suppress = false;
}

- (void)push {
    if (_suppress) return;
    AppDelegate* d = self.delegate;
    if (!d) return;
    [d applyConfig:_cfg save:YES];
}

- (void)sliderChanged:(NSSlider*)s {
    const SliderDef& def = kSliders[s.tag];
    float v = static_cast<float>(s.doubleValue);
    if (def.ifield) v = std::round(v);
    SliderSet(_cfg, def, v);
    [self updateValueLabel:_sliderValues[s.tag] def:def v:v];
    [self push];
}

- (void)checkChanged:(NSButton*)b {
    if (b.tag == -1) {
        [self.delegate setEnabled:b.state == NSControlStateValueOn];
        return;
    }
    bool val = b.state == NSControlStateValueOn;
    _cfg.*(kChecks[b.tag].field) = val;
    [self push];
}

- (void)presetChanged:(NSPopUpButton*)p {
    _cfg.preset = static_cast<ThemePreset>(p.indexOfSelectedItem);
    [self push];
}

- (void)styleChanged:(NSPopUpButton*)p {
    _cfg.cursorStyle = static_cast<CursorStyle>(p.indexOfSelectedItem);
    [self push];
}

- (void)trailChanged:(NSPopUpButton*)p {
    _cfg.trailStyle = static_cast<TrailStyle>(p.indexOfSelectedItem);
    [self push];
}

- (void)colorChanged:(NSTextField*)tf {
    std::string v = tf.stringValue.UTF8String ?: "";
    if (tf == self.tfColor) _cfg.customColorHex = v;
    else if (tf == self.tfAccent) _cfg.customAccentHex = v;
    else if (tf == self.tfTrailColor) _cfg.customTrailHex = v;
    [self push];
}

- (void)hotkeyChanged:(NSTextField*)tf {
    std::string v = tf.stringValue.UTF8String ?: "";
    if (tf == self.tfToggleHotkey) _cfg.toggleHotkey = v;
    else _cfg.settingsHotkey = v;
    [self push];
}

- (void)resetDefaults:(id)sender {
    (void)sender;
    _cfg = AppConfig{};
    _cfg.hideSystemArrow = true;
    _cfg.directionalRecovery = true;
    [self push];
}

- (void)openConfig:(id)sender {
    (void)sender;
    NSString* path = ConfigFilePath();
    NSTask* task = [[NSTask alloc] init];
    task.launchPath = @"/usr/bin/open";
    task.arguments = @[@"-e", path];
    @try { [task launch]; } @catch (NSException* e) { (void)e; }
}

- (void)quitApp:(id)sender {
    (void)sender;
    [NSApp terminate:nil];
}

@end

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

int main(int argc, const char* argv[]) {
    for (int i = 1; i < argc; ++i) {
        if (std::string(argv[i]) == "--settings") gOpenSettingsAtLaunch = true;
    }
    @autoreleasepool {
        NSApplication* app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        AppDelegate* delegate = [[AppDelegate alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
