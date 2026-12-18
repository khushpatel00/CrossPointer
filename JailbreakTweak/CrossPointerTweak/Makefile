#
# CrossPointer Jailbreak Tweak Makefile (Rootless / Dopamine)
# Build with: make package
#

THEOS_PACKAGE_SCHEME = rootless
ARCHS = arm64
TARGET = iphone:clang:16.5:15.0

INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = CrossPointerTweak

CrossPointerTweak_FILES = Tweak.xm IOHIDEventInjection.m CrossPointerServer.m
CrossPointerTweak_CFLAGS = -fobjc-arc -Wall -Wno-unused-parameter -Wno-unused-function
CrossPointerTweak_FRAMEWORKS = IOKit Foundation UIKit CoreGraphics
CrossPointerTweak_LDFLAGS = -ldl

include $(THEOS_MAKE_PATH)/tweak.mk
