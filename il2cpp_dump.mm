//
// il2cpp_dump.mm — 注入式 IL2CPP 运行时 dump 模块
//
// 形态：裸 dylib，丢进 LiveContainer 的 Tweaks 目录
// 作用：游戏跑起来后，直接调 il2cpp 导出 API 遍历域/程序集/类/方法，
//       输出 dump.cs 风格的文本 + RVA 表，写到 App 的 Documents 目录
//
// 关键：不需要解密后的二进制，不需要 global-metadata.dat。
//       运行时内存里的 il2cpp 元数据本来就是解密状态。
//

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <unistd.h>
#include <string.h>
#include <stdint.h>
#include <stdlib.h>

// ─────────────────────────────────────────────────────────────
// il2cpp 导出函数签名（只声明用到的）
// ─────────────────────────────────────────────────────────────
typedef struct Il2CppDomain   Il2CppDomain;
typedef struct Il2CppAssembly Il2CppAssembly;
typedef struct Il2CppImage    Il2CppImage;
typedef struct Il2CppClass    Il2CppClass;
typedef struct Il2CppMethod   MethodInfo;
typedef struct Il2CppType     Il2CppType;

typedef struct { void *klass; void *monitor; } Il2CppObject;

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
static const Il2CppType *(*p_method_get_return_type)(MethodInfo *);
static const Il2CppType *(*p_method_get_param)(MethodInfo *, uint32_t);
static char*           (*p_type_get_name)(const Il2CppType *);
static void            (*p_free)(void *);
static int32_t         (*p_thread_attach)(Il2CppDomain *);

static const char *kTargetImage = "UnityFramework";
static uintptr_t g_base = 0;
static void *g_il2cpp = NULL;

// ─────────────────────────────────────────────────────────────
static uintptr_t FindBase(void) {
    if (g_base) return g_base;
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, kTargetImage)) {
            g_base = (uintptr_t)_dyld_get_image_header(i);
            return g_base;
        }
    }
    return 0;
}

// il2cpp 的符号在 UnityFramework 里，用 RTLD_DEFAULT 全局查找
static void *Sym(const char *name) {
    void *p = dlsym(RTLD_DEFAULT, name);
    if (p) return p;
    if (g_base) p = dlsym((void *)g_base, name);
    return p;
}

static bool ResolveAll(void) {
    g_il2cpp = dlopen("@rpath/UnityFramework.framework/UnityFramework", RTLD_LAZY);
    if (!g_il2cpp) g_il2cpp = dlopen("UnityFramework", RTLD_LAZY);

#define R(v, n) do { *(void **)(&v) = Sym(n); if (!v) { NSLog(@"[dump] missing %s", n); return false; } } while (0)
    R(p_domain_get,                "il2cpp_domain_get");
    R(p_domain_get_assemblies,     "il2cpp_domain_get_assemblies");
    R(p_assembly_get_image,        "il2cpp_assembly_get_image");
    R(p_image_get_name,            "il2cpp_image_get_name");
    R(p_image_get_class_count,     "il2cpp_image_get_class_count");
    R(p_image_get_class,           "il2cpp_image_get_class");
    R(p_class_get_name,            "il2cpp_class_get_name");
    R(p_class_get_namespace,       "il2cpp_class_get_namespace");
    R(p_class_get_methods,         "il2cpp_class_get_methods");
    R(p_method_get_name,           "il2cpp_method_get_name");
    R(p_method_get_param_count,    "il2cpp_method_get_param_count");
    R(p_method_get_return_type,    "il2cpp_method_get_return_type");
    R(p_method_get_param,          "il2cpp_method_get_param");
#undef R

    // 这几个是可选，老版本可能没有
    *(void **)(&p_type_get_name) = Sym("il2cpp_type_get_name");
    *(void **)(&p_free)          = Sym("il2cpp_free");
    *(void **)(&p_thread_attach) = Sym("il2cpp_thread_attach");
    return true;
}

// ─────────────────────────────────────────────────────────────
// MethodInfo 的 methodPointer 偏移随 il2cpp 版本变，用启发式探测
// ─────────────────────────────────────────────────────────────
static int g_ptrOff = -1;

static uintptr_t GuessMethodPointer(MethodInfo *m) {
    // MethodInfo 开头固定是 Il2CppMethodPointer methodPointer（8 字节对齐）
    // 老版本直接在 offset 0；新版本可能前面有 virtualMethod 等
    if (g_ptrOff >= 0) return *(uintptr_t *)((uint8_t *)m + g_ptrOff);

    for (int off = 0; off <= 0x20; off += 8) {
        uintptr_t v = *(uintptr_t *)((uint8_t *)m + off);
        if (v < 0x1000) continue;
        // 落在 UnityFramework 的 __TEXT 范围内就算命中
        if (g_base && v >= g_base && v < g_base + 0x14000000ULL) {
            g_ptrOff = off;
            return v;
        }
    }
    return 0;
}

// ─────────────────────────────────────────────────────────────
// dump 主逻辑
// ─────────────────────────────────────────────────────────────
static void DumpTo(NSString *outPath) {
    NSMutableString *sb = [NSMutableString stringWithCapacity:1 << 22];
    [sb appendFormat:@"// il2cpp runtime dump\n// image base: 0x%lx\n\n", (unsigned long)g_base];

    Il2CppDomain *domain = p_domain_get();
    if (!domain) { NSLog(@"[dump] domain null"); return; }
    if (p_thread_attach) p_thread_attach(domain);

    size_t asmCount = 0;
    Il2CppAssembly **asms = (Il2CppAssembly **)p_domain_get_assemblies(domain, &asmCount);
    NSLog(@"[dump] assemblies: %zu", asmCount);

    NSUInteger totalClass = 0, totalMethod = 0;

    for (size_t a = 0; a < asmCount; a++) {
        Il2CppImage *img = p_assembly_get_image(asms[a]);
        if (!img) continue;
        const char *imgName = p_image_get_name(img);
        size_t clsCount = p_image_get_class_count(img);

        [sb appendFormat:@"// ===== image: %s  (%zu classes) =====\n\n",
            imgName ? imgName : "?", clsCount];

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
                uint32_t pc = p_method_get_param_count(mi);
                [sb appendFormat:@"    // RVA: 0x%llX\n    void %s(%u params) { }\n",
                    (unsigned long long)rva, mn, pc];
                totalMethod++;
            }

            [sb appendString:@"  }\n"];
            if (ns && ns[0]) [sb appendString:@"}\n"];
            [sb appendString:@"\n"];
        }
    }

    [sb appendFormat:@"\n// total: %lu classes, %lu methods\n",
        (unsigned long)totalClass, (unsigned long)totalMethod];

    NSError *err = nil;
    [sb writeToFile:outPath atomically:YES encoding:NSUTF8StringEncoding error:&err];
    if (err) NSLog(@"[dump] write failed: %@", err);
    else NSLog(@"[dump] wrote %@ (%lu classes, %lu methods)", outPath,
               (unsigned long)totalClass, (unsigned long)totalMethod);
}

static void *DumpThread(void *) {
    for (int i = 0; i < 600; i++) {
        if (FindBase() && Sym("il2cpp_domain_get")) break;
        usleep(100 * 1000);
    }
    if (!FindBase()) { NSLog(@"[dump] UnityFramework never loaded"); return NULL; }
    if (!ResolveAll()) { NSLog(@"[dump] resolve failed"); return NULL; }

    // 等 Unity 完成初始化，元数据这时候才齐
    sleep(8);

    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString *out = [dir stringByAppendingPathComponent:@"il2cpp_dump.cs"];
    DumpTo(out);

    // 再存一份到 tmp，方便用 Filza / 文件 App 取
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"il2cpp_dump.cs"];
    [[NSFileManager defaultManager] copyItemAtPath:out toPath:tmp error:nil];
    return NULL;
}

__attribute__((constructor))
static void Il2CppDumpInit(void) {
    pthread_t t;
    pthread_create(&t, NULL, DumpThread, NULL);
    pthread_detach(t);
}
