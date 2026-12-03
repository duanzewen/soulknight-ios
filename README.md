# 元气骑士 iOS (LiveContainer) — 状态与流程

## 一、你手上这个包的真实状态（先看这个）

包路径：`C:\Users\yang\Downloads\com.ChillyRoom.DungeonShooter-1531`

```
Payload/SoulKnight.app/SoulKnight                          90,192 字节      ← 壳，不是代码
Payload/SoulKnight.app/Frameworks/UnityFramework.framework/UnityFramework
                                                         325,036,672 字节  ← 真正的 IL2CPP 代码
Payload/SoulKnight.app/Data/Managed/Metadata/global-metadata.dat
                                                          57,870,020 字节  ← 类/方法元数据
Payload/SoulKnight.app/SC_Info/*                          FairPlay 加密凭据
```

Mach-O 头实测：

```
magic = 0xFEEDFACF
LC_ENCRYPTION_INFO_64: cryptoff=0x4000  cryptsize=0x10C28000  cryptid=1
```

**`cryptid=1` 就是加密。** `cryptsize=0x10C28000` ≈ 281 MB，整个 `__TEXT` 代码段是 FairPlay 密文。

### 这意味着什么

你现在 IDA 里跑的那个 `UnityFramework.id0 / .id1`（今天 06:13 生成，1.2GB）**分析的是密文**。IDA 不会自动解密 App Store 加密的段，反编译出来的函数体全是无效指令。继续跑下去也不会出正确结果，可以先停掉。

### 好消息

`global-metadata.dat` 是**明文**，版本号 `31`（Unity 2022+ / 2023）。这个文件不加密，直接喂 IL2CppDumper 就能拿到全部类名、方法名、字段、以及每个方法的 RVA。

所以分工是：

| 要做的事 | 需不需要脱壳 |
|---|---|
| 拿类/方法/RVA（dump.cs） | 不需要，元数据是明文 |
| 看方法体逻辑、确认 hook 点 | 需要，代码段是密文 |

### 脱壳

越狱设备上二选一：

```bash
# 方案 1：bagbak（推荐，支持 iOS 15+）
bagbak com.ChillyRoom.DungeonShooter -o ./decrypted

# 方案 2：frida-ios-dump
python3 dump.py com.ChillyRoom.DungeonShooter
```

dump 出来的二进制 `cryptid=0`，再丢 IDA。这一步不做，后面全是白工。

---

## 二、IL2CppDumper 先跑起来

你本地没有 Il2CppDumper，需要下一个 v6.7.40 以上版本（v31 元数据要求）：

```bash
# 参数：二进制 + 元数据目录 + 输出目录
Il2CppDumper.exe UnityFramework \
                Data/Managed/Metadata \
                ./il2cpp_out
```

注意：**未脱壳也能跑**，因为它主要读 `global-metadata.dat` 和 Mach-O 的段表。输出的 `dump.cs` 里每个方法后面带 RVA，例如：

```csharp
// RVA: 0x1A2B3C4 Offset: 0x1A2B3C4 VA: 0x1A2B3C4
public int get_Health() { }
```

这个 RVA 就是 `main.mm` 里 `HOOK()` 第一个参数要填的值。

---

## 三、LiveContainer 的注入机制

LiveContainer 不走 Theos tweak + 重签名 IPA 那条路，它是这么干的：

1. 导入 IPA 时**修改目标 App 的主二进制**：
   - `__PAGEZERO` 段 `vmaddr` 改成 `0xFFFFC000`、`vmsize` 改成 `0x4000`
   - `MH_EXECUTE` 改成 `MH_DYLIB`
2. 往主二进制里**插一条 load command**，加载 `@loader_path/../../Tweaks/TweakLoader.dylib`
3. `TweakLoader.dylib` **递归加载** `Tweaks/` 目录下的所有 dylib
4. 内置 tweak manager 在导入时自动 `ldid` 签名

对你来说的操作含义：

- **产物必须是裸 dylib**，arm64，不要签名（LiveContainer 自己签）
- 放 `LiveContainer/Tweaks/`（全局）或 app-specific tweaks 目录（只对这个游戏生效，推荐）
- 因为递归加载，`libdobby.dylib` 可以一起丢进去，保证比你的菜单 dylib 先加载
- **不要依赖 CydiaSubstrate**。LiveContainer 没有 substrate 运行时，`MSHookFunction` 会直接崩。用 Dobby 的 `DobbyHook`

---

## 四、本目录的工程骨架

```
soulknight-ios/
├── Makefile         Theos library.mk，产出裸 dylib（不是 deb）
├── main.mm          入口 + ImGui Metal overlay + Dobby hook 宏
└── README.md
```

`main.mm` 已经处理掉的几件事：

- `ImageBase()`：遍历 `_dyld_get_image_name` 找 `UnityFramework` 的基址。**不是主二进制**，主二进制只有 90KB
- `RealOffset(rva)`：基址 + RVA
- `HOOK(rva, replace, orig)`：Dobby inline hook 宏
- ImGui 用 **Metal** 后端（`imgui_impl_metal`），不是 OpenGL。iOS 上 Unity 走 Metal
- overlay 用透明 `MTKView`（`clearColor` alpha=0），叠在 key window 上
- 触摸直接走 `UIView` 的 `touchesBegan/Moved/Ended`，不需要 hook 输入队列
- `io.IniFilename = nullptr`，避免往沙箱里写 imgui.ini 失败

### 还缺的东西（自己补）

```
libs/libdobby.a           Dobby arm64 静态库
imgui/                    官方 imgui 源码（要 backends/imgui_impl_metal.mm）
imgui/backends/           同上
```

imgui 从 `https://github.com/ocornut/imgui` 拉，Dobby 从 `https://github.com/jmpews/Dobby` 编 arm64。

---

## 五、模板参考

GitHub 上现成的 iOS ImGui 注入模板（本机代理拉不下来，你换网络自己 clone）：

```
https://github.com/igamegod/IMGUI-Mod-Menu-iOS-Template
```

它的技术选型和你要的完全一致：

- `Makefile`：`ARCHS = arm64 arm64e`，`THEOS_PACKAGE_SCHEME = rootless`
- 用 `libdobby.a`，substrate 那行是注释掉的
- `Example.plist`：`Filter / Bundles` 填 bundle id
- `ImGuiDrawView.mm`：`MTKView` + `imgui_impl_metal` + Dobby
- 关键宏和本目录 `main.mm` 里的 `HOOK()` 等价

区别只有一点：那个模板出 `.deb`（越狱装），你要出裸 `.dylib`（LiveContainer 装）。所以 Makefile 我改成了 `library.mk`。

---

## 六、执行顺序

1. **停掉 IDA 当前的 325MB 分析**（密文，无意义）
2. 跑 IL2CppDumper 出 `dump.cs`，确认能读到类名
3. 越狱设备脱壳，拿到 `cryptid=0` 的 UnityFramework
4. 脱壳后的二进制丢 IDA，找你要 hook 的方法，记 RVA
5. 补齐 `libs/libdobby.a` 和 `imgui/`
6. `make` 出 `libSoulKnightMenu.dylib`
7. 丢进 LiveContainer 的 app-specific tweaks 目录
8. 启动游戏，看 `module base: 0x...` 有没有打出来

第 8 步打出来了，说明注入链通了，剩下就是往菜单里加功能。
