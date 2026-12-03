//
// il2cpp_dump.mm — 注入式 IL2CPP 运行时 dump 模块
//
// v2：可观测性增强版
//   - 轮询等 il2cpp 就绪（不再死等固定秒数）
//   - 每一步都 NSLog + fprintf(stderr) 双写
//   - 完成/失败都弹 UIAlert，界面上直接看到结果和路径
//   - 同时写 Documents / tmp / Library/Caches 三个位置
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <unistd.h>
#include <string.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>

typedef struct Il2CppDomain   Il2CppDomain;
typedef struct Il2CppAssembly Il2CppAssembly;
typedef struct Il2CppImage    Il2CppImage;
typedef struct Il2CppClass    Il2CppClass;
typedef struct Il2CppMethod   MethodInfo;

static Il2CppDomain   *(*p_domain_get)(void);
static size_t          (*p_domain_get_assemblies)(Il2CppDomain *, size_t *);
static Il2CppImage    *(*p_assembly_get_image)(Il2CppAssembly *);
static const char     *(*p_image_get_name)(Il2CppImage *);
static size_t          (*p_image_get_class_count)(Il2CppImage *);
static Il2CppClass    *(*p_image_get_class)(Il2CppImage *, size_t);
static const char     *(*p_class_get_name)(Il2CppClass *);
static const char     *(*p_class_get_namespace)(Il2CppClass *);
static const void     *(*p_class_get_methods)(Il2CppClass *, void **);
static const char     *(*p_method_get_name)(MethodInfo *);
static uint32_t        (*p_method_get_param_count)(MethodInfo *);
static int32_t         (*p_thread_attach)(Il2CppDomain *);

static const char *kTargetImage = "UnityFramework";
static uintptr_t g_base = 0;
static int g_ptrOff = -1;

// 日志：NSLog + stderr 双写
#define LOG(fmt, ...) do { \
    NSLog(@"[dump] " fmt, ##__VA_ARGS__); \
    fprintf(stderr, "[dump] " fmt "\n", ##__VA_ARGS__); \
    fflush(stderr); \
} while (0)

static uintptr_t FindBase(void) {
    if (g_base) return g_base;
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, kTargetImage)) {
            g_base = (uintptr_t)_dyld_get_image_header(i);
            LOG("image found: %s base=0x%lx", name, (unsigned long)g_base);
            return g_base;
        }
    }
    return 0;
}

static void *Sym(const char *name) {
    void *p = dlsym(RTLD_DEFAULT, name);
    if (p) return p;
    if (g_base) p = dlsym((void *)g_base, name);
    return p;
}

static bool ResolveAll(void) {
    dlopen("@rpath/UnityFramework.framework/UnityFramework", RTLD_LAZY);
    dlopen("UnityFramework", RTLD_LAZY);

#define R(v, n) do { \
    *(void **)(&v) = Sym(n); \
    if (!v) { LOG("missing symbol: %s", n); return false; } \
} while (0)
    R(p_domain_get,             "il2cpp_domain_get");
    R(p_domain_get_assemblies,  "il2cpp_domain_get_assemblies");
    R(p_assembly_get_image,     "il2cpp_assembly_get_image");
    R(p_image_get_name,         "il2cpp_image_get_name");
    R(p_image_get_class_count,  "il2cpp_image_get_class_count");
    R(p_image_get_class,        "il2cpp_image_get_class");
    R(p_class_get_name,         "il2cpp_class_get_name");
    R(p_class_get_namespace,    "il2cpp_class_get_namespace");
    R(p_class_get_methods,      "il2cpp_class_get_methods");
    R(p_method_get_name,        "il2cpp_method_get_name");
    R(p_method_get_param_count, "il2cpp_method_get_param_count");
#undef R
    *(void **)(&p_thread_attach) = Sym("il2cpp_thread_attach");
    LOG("symbols resolved ok (thread_attach=%s)", p_thread_attach ? "yes" : "no");
    return true;
}

static uintptr_t GuessMethodPointer(MethodInfo *m) {
    if (g_ptrOff >= 0) return *(uintptr_t *)((uint8_t *)m + g_ptrOff);
    for (int off = 0; off <= 0x40; off += 8) {
        uintptr_t v = *(uintptr_t *)((uint8_t *)m + off);
        if (v < 0x1000) continue;
        if (g_base && v >= g_base && v < g_base + 0x20000000ULL) {
            g_ptrOff = off;
            LOG("methodPointer offset = 0x%x", off);
            return v;
        }
    }
    return 0;
}

static void ShowAlert(NSString *title, NSString *msg) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *w = nil;
        for (UIWindow *x in UIApplication.sharedApplication.windows) {
            if (x.isKeyWindow) { w = x; break; }
        }
        if (!w) w = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
        UIViewController *vc = w.rootViewController;
        if (!vc) { vc = [UIViewController new]; w.rootViewController = vc; [w makeKeyAndVisible]; }

        UIAlertController *a = [UIAlertController alertControllerWithTitle:title
                                                                  message:msg
                                                           preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [vc presentViewController:a animated:YES completion:nil];
    });
}

static id RunDump(void) {
    NSMutableString *sb = [NSMutableString stringWithCapacity:1 << 22];
    [sb appendFormat:@"// il2cpp runtime dump\n// base: 0x%lx\n\n", (unsigned long)g_base];

    Il2CppDomain *domain = p_domain_get();
    if (!domain) return @"ERR: il2cpp_domain_get() 返回 NULL";
    if (p_thread_attach) p_thread_attach(domain);

    size_t asmCount = 0;
    Il2CppAssembly **asms = (Il2CppAssembly **)p_domain_get_assemblies(domain, &asmCount);
    LOG("assemblies: %zu", asmCount);
    if (!asms || asmCount == 0) return @"ERR: assemblies 为 0";

    NSUInteger totalClass = 0, totalMethod = 0;

    for (size_t a = 0; a < asmCount; a++) {
        Il2CppImage *img = p_assembly_get_image(asms[a]);
        if (!img) continue;
        const char *imgName = p_image_get_name(img);
        size_t clsCount = p_image_get_class_count(img);
        [sb appendFormat:@"// ===== %s (%zu) =====\n\n", imgName ? imgName : "?", clsCount];

        for (size_t c = 0; c < clsCount; c++) {
            Il2CppClass *k = p_image_get_class(img, c);
            if (!k) continue;
            const char *ns = p_class_get_namespace(k);
            const char *nm = p_class_get_name(k);
            if (!nm) continue;

            if (ns && ns[0]) [sb appendFormat:@"namespace %s {\n", ns];
            [sb appendFormat:@"  class %s {\n", nm];
            totalClass++;

            void *iter = NULL;
            const void *m;
            while ((m = p_class_get_methods(k, &iter))) {
                MethodInfo *mi = (MethodInfo *)m;
                const char *mn = p_method_get_name(mi);
                if (!mn) continue;
                uintptr_t ptr = GuessMethodPointer(mi);
                uint64_t rva = (g_base && ptr) ? (uint64_t)(ptr - g_base) : 0;
                [sb appendFormat:@"    // RVA: 0x%llX\n    void %s(%u) { }\n",
                    (unsigned long long)rva, mn, p_method_get_param_count(mi)];
                totalMethod++;
            }
            [sb appendString:@"  }\n"];
            if (ns && ns[0]) [sb appendString:@"}\n"];
            [sb appendString:@"\n"];
        }
    }

    [sb appendFormat:@"\n// total: %lu classes, %lu methods\n",
        (unsigned long)totalClass, (unsigned long)totalMethod];
    LOG("dump done: %lu classes, %lu methods, ptrOff=%d",
        (unsigned long)totalClass, (unsigned long)totalMethod, g_ptrOff);
    return sb;
}

static void *DumpThread(void *) {
    LOG("=== il2cpp_dump v2 start ===");

    for (int i = 0; i < 600; i++) {
        if (FindBase()) break;
        usleep(100 * 1000);
    }
    if (!FindBase()) {
        LOG("UnityFramework never loaded");
        ShowAlert(@"il2cpp_dump", @"失败：UnityFramework 未加载");
        return NULL;
    }
    if (!ResolveAll()) {
        ShowAlert(@"il2cpp_dump", @"失败：il2cpp 符号解析失败，看日志");
        return NULL;
    }

    // 轮询等 il2cpp 初始化，最多 120 秒
    Il2CppDomain *d = NULL;
    size_t n = 0;
    for (int i = 0; i < 120; i++) {
        d = p_domain_get();
        if (d) {
            Il2CppAssembly **a = (Il2CppAssembly **)p_domain_get_assemblies(d, &n);
            if (a && n > 0) { LOG("ready after %d s, assemblies=%zu", i, n); break; }
        }
        sleep(1);
    }
    if (!d || n == 0) {
        LOG("il2cpp never ready (domain=%p, asm=%zu)", d, n);
        ShowAlert(@"il2cpp_dump", [NSString stringWithFormat:@"失败：等 120 秒 il2cpp 仍未就绪\ndomain=%p asm=%zu", d, n]);
        return NULL;
    }

    id res = RunDump();
    if ([res isKindOfClass:[NSString class]]) {
        LOG("abort: %@", res);
        ShowAlert(@"il2cpp_dump", res);
        return NULL;
    }

    NSData *data = [(NSString *)res dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableArray *written = [NSMutableArray array];

    NSArray *dirs = @[
        [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject] ?: @"/tmp",
        NSTemporaryDirectory() ?: @"/tmp",
        [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject] ?: @"/tmp",
    ];
    for (NSString *d2 in dirs) {
        NSString *p = [d2 stringByAppendingPathComponent:@"il2cpp_dump.cs"];
        NSError *e = nil;
        if ([data writeToFile:p options:NSDataWritingAtomic error:&e]) {
            [written addObject:p];
            LOG("wrote %@ (%lu bytes)", p, (unsigned long)data.length);
        } else {
            LOG("write failed %@ : %@", p, e.localizedDescription);
        }
    }

    if (written.count == 0) {
        ShowAlert(@"il2cpp_dump", @"dump 成功但写文件全部失败，看日志");
    } else {
        ShowAlert(@"il2cpp_dump 完成",
                  [NSString stringWithFormat:@"%lu 字节\n\n%@",
                   (unsigned long)data.length,
                   [written componentsJoinedByString:@"\n"]]);
    }
    return NULL;
}

__attribute__((constructor))
static void Il2CppDumpInit(void) {
    LOG("constructor called");
    // 立刻弹一个「已加载」的框：用来确认 dylib 到底有没有被注入。
    // 看到这个框 = 注入链通了；看不到 = LiveContainer 没加载它，跟 dump 逻辑无关。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ShowAlert(@"dylib 已加载", @"il2cpp_dump v2 已注入，开始等 Unity 初始化…");
    });
    pthread_t t;
    pthread_create(&t, NULL, DumpThread, NULL);
    pthread_detach(t);
}
