# LiveContainer dylib 构建
#
# 用法（macOS 上，装好 Theos）：
#   make            产出 .build/libSoulKnightMenu.dylib
#   make install    不需要，LiveContainer 不用 deb
#
# 产物直接拷到 LiveContainer 的 Tweaks 目录即可。
# LiveContainer 会自己 ldid 签名，不要提前签。

TARGET := iphone:clang:16.5:15.0
ARCHS  := arm64
DEBUG  := 0

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = SoulKnightMenu

SoulKnightMenu_FILES = main.mm
SoulKnightMenu_CFLAGS = -fobjc-arc -std=c++17 -fno-rtti -fno-exceptions \
                        -Wno-deprecated-declarations -Wno-unused-variable
SoulKnightMenu_FRAMEWORKS = UIKit Foundation Metal MetalKit QuartzCore CoreGraphics
SoulKnightMenu_LDFLAGS = -Llibs -ldobby -lstdc++
SoulKnightMenu_INSTALL_PATH = /usr/lib

include $(THEOS_MAKE_PATH)/library.mk
