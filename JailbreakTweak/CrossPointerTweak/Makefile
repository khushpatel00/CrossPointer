#
# CrossPointer Jailbreak Tweak Makefile
# Build with: make package
#

ARCHS = arm64
TARGET = iphone:clang:15.0:15.0
THEOS_DEVICE_IP = localhost
THEOS_DEVICE_PORT = 2222

INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = CrossPointerTweak

CrossPointerTweak_FILES = Tweak.xm IOHIDEventInjection.m CrossPointerServer.m
CrossPointerTweak_CFLAGS = -fobjc-arc -Wall -Wextra -Wno-unused-parameter
CrossPointerTweak_LDFLAGS = -framework IOKit -framework Foundation -framework UIKit
CrossPointerTweak_FRAMEWORKS = IOKit Foundation UIKit

# For development, also build as a library
LIBRARY_NAME = CrossPointerTweak

include $(THEOS_MAKE_PATH)/tweak.mk

after-install::
	install.exec "killall -9 SpringBoard"
