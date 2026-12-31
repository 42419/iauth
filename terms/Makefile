TARGET := iphone:clang:latest:15.0
ARCHS  := arm64 arm64e
THEOS_PACKAGE_SCHEME ?= roothide

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = AATerms
AATerms_FILES = Tweak.x
AATerms_CFLAGS = -fobjc-arc
AATerms_FRAMEWORKS = UIKit
AATerms_LIBRARIES = roothide

include $(THEOS_MAKE_PATH)/tweak.mk
