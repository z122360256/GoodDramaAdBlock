TARGET = iphone:clang:latest:15.0
ARCHS = arm64
FINALPACKAGE = 1
include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = GoodDramaAdBlock
GoodDramaAdBlock_FILES = GoodDramaAdBlock.m
GoodDramaAdBlock_FRAMEWORKS = Foundation UIKit
GoodDramaAdBlock_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
GoodDramaAdBlock_INSTALL = 0

include $(THEOS_MAKE_PATH)/library.mk
