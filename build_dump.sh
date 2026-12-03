#!/bin/bash
# 单独编译 il2cpp dump dylib（不依赖 Theos，纯 clang）
#
# macOS 上需要 Xcode 命令行工具：
#   xcode-select --install
#
# 产物：libIl2CppDump.dylib  (arm64)
# 部署：丢进 LiveContainer 的 Tweaks 目录，启动游戏等 8 秒，
#       去 App 的 Documents 或 tmp 里取 il2cpp_dump.cs

set -e

OUT="${1:-libIl2CppDump.dylib}"

SDK=$(xcrun --sdk iphoneos --show-sdk-path)
CC=$(xcrun --sdk iphoneos -f clang++)

"$CC" \
  -isysroot "$SDK" \
  -target arm64-apple-ios15.0 \
  -std=c++17 -O2 -fobjc-arc \
  -fno-rtti -fno-exceptions \
  -dynamiclib \
  -install_name @rpath/libIl2CppDump.dylib \
  -framework Foundation \
  -framework UIKit \
  -o "$OUT" \
  il2cpp_dump.mm

echo "built: $OUT"
ls -lh "$OUT"
file "$OUT"
