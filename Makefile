THEOS_PACKAGE_SCHEME ?= rootless
TARGET := iphone:clang:latest:15.0
INSTALL_TARGET_PROCESSES = SpringBoard
ARCHS ?= arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = PomodoroRing

PomodoroRing_FILES = \
	src/Tweak.xm \
	src/PRGoodNotesHook.xm \
	src/PRModels.m \
	src/PRRingView.m \
	src/PRSettingsView.m \
	src/PRPDFBridge.m \
	src/PRPDFCopyView.m \
	src/PRManager.m

PomodoroRing_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore AudioToolbox
PomodoroRing_LIBRARIES = sqlite3
PomodoroRing_CFLAGS = -fobjc-arc -Wall -Wextra -Wno-unused-parameter -Isrc
PomodoroRing_LDFLAGS = -weak_framework PDFKit -weak_framework Vision

include $(THEOS_MAKE_PATH)/tweak.mk
SUBPROJECTS += prefs
include $(THEOS_MAKE_PATH)/aggregate.mk
