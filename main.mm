//
// SoulKnight iOS - LiveContainer dylib 入口
//
// 编译产物：libSoulKnightMenu.dylib (arm64, 不签名)
// 部署：丢进 LiveContainer 的 Tweaks 目录，启动游戏时 TweakLoader 自动加载
//
// 依赖（自己放 libs/ 目录）：
//   - imgui/           官方 imgui 源码，含 backends/imgui_impl_metal.mm
//   - libdobby.a       Dobby arm64 静态库
//   - il2cpp.h         IL2CppDumper 从 global-metadata.dat 导出的头
//

#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#import <MetalKit/MetalKit.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <unistd.h>

#include "imgui/imgui.h"
#include "imgui/imgui_impl_metal.h"
#include "dobby.h"

// ─────────────────────────────────────────────────────────────
// 目标模块
// ─────────────────────────────────────────────────────────────
// iOS 版 Unity 的 IL2CPP 代码在 UnityFramework.framework 里，
// 不是主二进制（主二进制 SoulKnight 只有 90KB，是个壳）。
static const char *kTargetImage = "UnityFramework";

// ─────────────────────────────────────────────────────────────
// 取模块基址 + 按 RVA 算实际地址
// ─────────────────────────────────────────────────────────────
static uintptr_t g_imageBase = 0;

static uintptr_t ImageBase(void) {
    if (g_imageBase) return g_imageBase;
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        if (strstr(name, kTargetImage)) {
            g_imageBase = (uintptr_t)_dyld_get_image_header(i);
            return g_imageBase;
        }
    }
    return 0;
}

// RVA 来自 IL2CppDumper 输出的 dump.cs：methodPointer - imageBase
static inline void *RealOffset(uint64_t rva) {
    uintptr_t base = ImageBase();
    if (!base) return nullptr;
    return (void *)(base + rva);
}

#define HOOK(rva, replace, orig) \
    DobbyHook(RealOffset(rva), (void *)(replace), (void **)(orig))

// ─────────────────────────────────────────────────────────────
// ImGui overlay
// ─────────────────────────────────────────────────────────────
@interface SKMenuView : MTKView <MTKViewDelegate>
@property (nonatomic, strong) id<MTLDevice> device;
@property (nonatomic, strong) id<MTLCommandQueue> queue;
@property (nonatomic, assign) BOOL visible;
@end

static SKMenuView *g_menuView = nil;
static BOOL g_menuVisible = YES;
static int  g_hookCount = 0;

@implementation SKMenuView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _device = MTLCreateSystemDefaultDevice();
    _queue = [_device newCommandQueue];
    if (!_device) return nil;

    self.device = _device;
    self.delegate = self;
    self.clearColor = MTLClearColorMake(0, 0, 0, 0);
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.clipsToBounds = YES;

    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    ImGuiIO &io = ImGui::GetIO();
    io.IniFilename = nullptr;           // 不写 imgui.ini，沙箱里没权限
    io.LogFilename = nullptr;

    ImGui::StyleColorsDark();
    ImGuiStyle &s = ImGui::GetStyle();
    s.WindowRounding = 10.0f;
    s.FrameRounding  = 8.0f;
    s.GrabRounding   = 8.0f;

    ImGui_ImplMetal_Init(_device);
    return self;
}

- (void)updateTouch:(UIEvent *)event {
    UITouch *t = event.allTouches.anyObject;
    if (!t) return;
    CGPoint p = [t locationInView:self];
    ImGuiIO &io = ImGui::GetIO();
    io.MousePos = ImVec2(p.x, p.y);
    BOOL down = NO;
    for (UITouch *x in event.allTouches) {
        if (x.phase != UITouchPhaseEnded && x.phase != UITouchPhaseCancelled) { down = YES; break; }
    }
    io.MouseDown[0] = down;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self updateTouch:event]; }
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self updateTouch:event]; }
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self updateTouch:event]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self updateTouch:event]; }

- (void)drawInMTKView:(MTKView *)view {
    ImGuiIO &io = ImGui::GetIO();
    io.DisplaySize = ImVec2(view.bounds.size.width, view.bounds.size.height);
    CGFloat scale = view.window.screen.scale ?: UIScreen.mainScreen.scale;
    io.DisplayFramebufferScale = ImVec2(scale, scale);
    io.DeltaTime = 1.0f / 60.0f;

    self.userInteractionEnabled = g_menuVisible;

    id<MTLCommandBuffer> cb = [self.queue commandBuffer];
    MTLRenderPassDescriptor *rp = view.currentRenderPassDescriptor;
    if (!rp) { [cb commit]; return; }

    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];

    ImGui_ImplMetal_NewFrame(rp);
    ImGui::NewFrame();

    if (g_menuVisible) {
        ImGui::SetNextWindowPos(ImVec2(40, 80), ImGuiCond_FirstUseEver);
        ImGui::SetNextWindowSize(ImVec2(420, 480), ImGuiCond_FirstUseEver);
        ImGui::Begin("Soul Knight");

        if (ImGui::BeginTabBar("tabs")) {
            if (ImGui::BeginTabItem("Main")) {
                ImGui::Text("module base: 0x%lx", (unsigned long)ImageBase());
                // 这里挂你自己的开关
                ImGui::EndTabItem();
            }
            if (ImGui::BeginTabItem("Debug")) {
                ImGui::Text("hooks: %d", g_hookCount);
                ImGui::EndTabItem();
            }
            ImGui::EndTabBar();
        }
        ImGui::End();
    }

    ImGui::Render();
    ImGui_ImplMetal_RenderDrawData(ImGui::GetDrawData(), cb, enc);

    [enc endEncoding];
    [cb presentDrawable:view.currentDrawable];
    [cb commit];
}

- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size {}

@end

// ─────────────────────────────────────────────────────────────
// 把 overlay 挂到 key window 上
// ─────────────────────────────────────────────────────────────
static UIWindow *KeyWindow(void) {
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        if (w.isKeyWindow) return w;
    }
    return UIApplication.sharedApplication.windows.firstObject;
}

static void AttachOverlay(void) {
    if (g_menuView) return;
    UIWindow *win = KeyWindow();
    if (!win) return;

    CGRect f = win.bounds;
    g_menuView = [[SKMenuView alloc] initWithFrame:f];
    if (!g_menuView) return;
    g_menuView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [win addSubview:g_menuView];
    [win bringSubviewToFront:g_menuView];
}

// ─────────────────────────────────────────────────────────────
// 等 UnityFramework 加载完再挂
// ─────────────────────────────────────────────────────────────
static void *WaitThread(void *) {
    // 最多等 60 秒
    for (int i = 0; i < 600; i++) {
        if (ImageBase()) break;
        usleep(100 * 1000);
    }
    if (!ImageBase()) return nullptr;

    // 再等 Unity 把 window 建出来
    for (int i = 0; i < 300; i++) {
        if (KeyWindow()) break;
        usleep(100 * 1000);
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        AttachOverlay();
    });
    return nullptr;
}

// ─────────────────────────────────────────────────────────────
// 入口
// ─────────────────────────────────────────────────────────────
__attribute__((constructor))
static void SKInit(void) {
    pthread_t t;
    pthread_create(&t, nullptr, WaitThread, nullptr);
    pthread_detach(t);
}
