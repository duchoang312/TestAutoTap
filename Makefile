TARGET := iphone:clang:latest:14.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = AutoTap
AutoTap_FILES = Tweak.x
AutoTap_CFLAGS = -fobjc-arc -Wno-error -Wno-deprecated-declarations
AutoTap_FRAMEWORKS = UIKit Foundation CoreGraphics
# Không phụ thuộc CydiaSubstrate, tiêm được vào IPA trên máy không jailbreak
AutoTap_LOGOS_DEFAULT_GENERATOR = internal

include $(THEOS_MAKE_PATH)/tweak.mk
