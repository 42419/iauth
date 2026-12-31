TARGET := iphone:clang:latest:15.0
ARCHS  := arm64e
THEOS_PACKAGE_SCHEME ?= roothide

include $(THEOS)/makefiles/common.mk

TOOL_NAME = termsprobe
termsprobe_FILES = main.m
termsprobe_CFLAGS = -fobjc-arc
termsprobe_CODESIGN_FLAGS = -Sent.plist

include $(THEOS_MAKE_PATH)/tool.mk
