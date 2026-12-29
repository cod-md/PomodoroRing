THEOS_PACKAGE_SCHEME ?= rootless
TARGET := iphone:clang:latest:15.0
ARCHS ?= arm64 arm64e

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = PomodoroRingPrefs

PomodoroRingPrefs_FILES = PRRootListController.m
PomodoroRingPrefs_FRAMEWORKS = UIKit Foundation
PomodoroRingPrefs_PRIVATE_FRAMEWORKS = Preferences
PomodoroRingPrefs_CFLAGS = -fobjc-arc -Wall -Wextra -Wno-unused-parameter
PomodoroRingPrefs_INSTALL_PATH = /Library/PreferenceBundles

include $(THEOS_MAKE_PATH)/bundle.mk

internal-stage::
	$(ECHO_NOTHING)mkdir -p $(THEOS_STAGING_DIR)$(THEOS_PACKAGE_INSTALL_PREFIX)/Library/PreferenceLoader/Preferences$(ECHO_END)
	$(ECHO_NOTHING)cp entry.plist $(THEOS_STAGING_DIR)$(THEOS_PACKAGE_INSTALL_PREFIX)/Library/PreferenceLoader/Preferences/PomodoroRingPrefs.plist$(ECHO_END)
