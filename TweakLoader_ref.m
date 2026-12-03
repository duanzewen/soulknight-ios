// LiveContainer TweakLoader.m 关键逻辑摘录（原仓库 TweakLoader/TweakLoader.m）
// 用途：参考加载顺序与目录约定，不要直接编译这份。

// 1) 入口
__attribute__((constructor))
static void TweakLoaderConstructor() {
    const char *tweakFolderC = getenv("LC_GLOBAL_TWEAKS_FOLDER");
    NSString *globalTweakFolder = @(tweakFolderC);
    unsetenv("LC_GLOBAL_TWEAKS_FOLDER");

    // 2) 先 dlopen CydiaSubstrate（意味着 MSHookFunction 可用）
    char substratePath[PATH_MAX];
    snprintf(substratePath, sizeof(substratePath),
             "%s/Frameworks/CydiaSubstrate.framework/CydiaSubstrate", lcMainBundlePath);
    dlopen(substratePath, RTLD_LAZY | RTLD_GLOBAL);

    // 3) 再加载全局目录（只遍历一层，非递归）
    for (NSURL *fileURL in globalTweaks) {
        if ([name isEqualToString:@"TweakLoader.dylib"]) continue;   // 跳过自己
        if ([name hasSuffix:@".disabled"]) continue;
        loadTweakAtURL(fileURL);      // dlopen(path, RTLD_LAZY | RTLD_GLOBAL)
    }

    // 4) 最后加载 app 专属目录（递归）
    if (tweakFolderName.length > 0) {
        NSString *tweakFolder = [globalTweakFolder stringByAppendingPathComponent:tweakFolderName];
        loadTweaksRecursively([NSURL fileURLWithPath:tweakFolder], errors);
    }
}
