#
# CrossPointer Input Daemon Makefile (Rootless / Dopamine)
# Produces: com.crosspointer.input (crosspointer-input.deb)
#

THEOS_PACKAGE_SCHEME = rootless
ARCHS = arm64
TARGET = iphone:clang:16.5:15.0

include $(THEOS)/makefiles/common.mk

TOOL_NAME = crosspointerd

crosspointerd_FILES = main.m CrossPointerDaemon.m VirtualHIDDevice.m
crosspointerd_CFLAGS = -fobjc-arc -Wall -Wextra -Wno-unused-parameter -Wno-unused-function
crosspointerd_FRAMEWORKS = IOKit Foundation CoreGraphics Network Security
crosspointerd_LDFLAGS = -ldl
crosspointerd_INSTALL_PATH = /usr/libexec
crosspointerd_CODESIGN_FLAGS = -Sentitlements.plist

include $(THEOS_MAKE_PATH)/tool.mk
