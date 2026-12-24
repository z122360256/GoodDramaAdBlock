TARGET = iphone:clang:latest:15.0
ARCHS = arm64
FINALPACKAGE = 1
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = GoodDramaAdBlock
GoodDramaAdBlock_FILES = GoodDramaAdBlock.xm
GoodDramaAdBlock_FRAMEWORKS = Foundation UIKit
GoodDramaAdBlock_CFLAGS = -fobjc-arc -Wno-deprecated-declarations

include $(THEOS_MAKE_PATH)/tweak.mk
