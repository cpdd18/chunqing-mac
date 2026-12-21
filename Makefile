SHELL := /bin/bash

BUILD_DIR := build
SDK := $(shell xcrun --sdk macosx --show-sdk-path)
CXX := xcrun clang++
CC := xcrun clang
ARCH_FLAGS := -arch arm64
COMMON_FLAGS := $(ARCH_FLAGS) -mmacosx-version-min=12.0 -isysroot "$(SDK)" -Wall -Wextra
OBJC_FLAGS := $(COMMON_FLAGS) -fobjc-arc -fblocks -std=gnu++20 -O2

PLUGIN_SOURCES := Sources/CQPlugin.mm Sources/CQPatchProfiles.mm \
	Sources/CQRecallTip.mm Sources/CQCodePatch.mm Sources/CQProcess.mm Sources/CQOriginalID.mm \
	Sources/CQVoiceForward.mm Sources/CQVoiceAutoText.mm Sources/CQAvatarRound.mm \
	Sources/CQMessageRepeat.mm Sources/CQCommentRepeat.mm \
	Sources/CQMessageBlock.mm Sources/CQMessageBlockPicker.mm \
	Sources/CQMessageCapture.mm Sources/CQGroupLeaveMonitor.mm Sources/CQAutoReceive.mm \
	Sources/CQFloatingID.mm Sources/CQScreenCapture.mm \
	Sources/CQAutoUpdate.mm \
	Sources/CQContactName.mm \
	Sources/CQMigration.mm Sources/CQConfigStore.mm Sources/CQContactPicker.mm \
	Sources/CQSessionSelect.mm Sources/CQRecallNotify.mm \
	Sources/CQMultiSelectLimit.mm Sources/CQForwardLimit.mm Sources/CQAutoMerge.mm Sources/CQMessageFold.mm Sources/CQOtherApps.mm \
	Sources/CQGroupName.mm Sources/CQIDSearch.mm Sources/CQMessageDecrypt.mm Sources/CQEmoticonSave.mm
PLUGIN_SOURCES += Sources/CQArm64Hook.mm \
	Sources/CQFavoriteVoice.mm Sources/CQTemporaryFavorites.mm \
	Sources/CQRules.mm Sources/CQAutoReply.mm Sources/CQRuleWindow.mm Sources/CQInterface.mm Sources/CQGroupRole.mm Sources/CQRevokedStore.mm Sources/CQPayAlert.mm \
	Sources/CQLinkOpen.mm Sources/CQAccountProfile.mm Sources/CQSessionPicker.mm Sources/CQPanel.mm
CLI_SOURCES := Tools/chunqing-check.m Sources/CQPatchProfiles.mm Sources/CQCodePatch.mm Sources/CQProcess.mm
APP_SOURCES := Sources/CQManagerApp.mm Sources/CQInstaller.mm \
	Sources/CQLeftover.mm Sources/CQMigration.mm \
	Sources/CQMachOInjector.mm Sources/CQPatchProfiles.mm Sources/CQCodePatch.mm Sources/CQProcess.mm
APP_BUNDLE := $(BUILD_DIR)/Chunqing.app
APP_BINARY := $(APP_BUNDLE)/Contents/MacOS/Chunqing
APP_ICON := Resources/Chunqing.icns
APP_SIGNATURE := $(BUILD_DIR)/.Chunqing.signed
VERSION := $(shell /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist 2>/dev/null)
DIST_NAME := Chunqing-$(VERSION)
DIST_APP := dist/$(DIST_NAME)-macos-arm64.zip
DIST_SOURCE := dist/$(DIST_NAME)-source.tar.gz

SHARE_APP := $(BUILD_DIR)/ChunqingShare.app
SHARE_SIGNATURE := $(BUILD_DIR)/.ChunqingShare.signed
SHARE_TEMPLATE := $(BUILD_DIR)/share-template/ChunqingShare.appex
SHARE_BINARIES := Contents/MacOS/ChunqingShare Contents/Helpers/ChunqingShareHost \
	Contents/Helpers/ChunqingShare.appex/Contents/MacOS/ChunqingShare
BUNDLE_BINARIES := Contents/MacOS/Chunqing Contents/Resources/Chunqing.dylib \
	$(addprefix Contents/Resources/ChunqingShare.app/,$(SHARE_BINARIES))

.PHONY: all app clean check dist help share

all: $(BUILD_DIR)/Chunqing.dylib $(BUILD_DIR)/chunqing-check app share

$(BUILD_DIR)/Chunqing.dylib: Sources/CQAutoReceive.h Sources/CQArm64Hook.h \
	Sources/CQFavoriteVoice.h Sources/CQSilkVoice.h Sources/CQTemporaryFavorites.h \
	Sources/CQRules.h Sources/CQAutoReply.h Sources/CQRuleWindow.h Sources/CQInterface.h Sources/CQGroupRole.h Sources/CQRevokedStore.h \
	Sources/CQLinkOpen.h Sources/CQAccountProfile.h Sources/CQSessionPicker.h Sources/CQPanel.h Sources/CQMigration.h

app: $(APP_SIGNATURE)

$(BUILD_DIR)/Chunqing.dylib $(BUILD_DIR)/chunqing-check $(APP_BINARY) \
	$(BUILD_DIR)/ChunqingShareHost $(SHARE_TEMPLATE)/Contents/MacOS/ChunqingShare \
	$(SHARE_APP)/Contents/MacOS/ChunqingShare: Makefile

PET_JS := Resources/kimi-pet/pet.js
PET_STAGE := $(BUILD_DIR)/kimi-pet

$(PET_STAGE)/pet.js: $(PET_JS) Resources/kimi-pet/index.html
	@mkdir -p $(PET_STAGE)
	cp Resources/kimi-pet/index.html $(PET_STAGE)/index.html
	cp "$(PET_JS)" $(PET_STAGE)/pet.js

$(BUILD_DIR)/Chunqing.dylib: $(PLUGIN_SOURCES) Sources/CQPatchProfiles.h Sources/CQLibcppString.h Sources/CQRecallTip.h Sources/CQCodePatch.h Sources/CQOriginalID.h Sources/CQVoiceForward.h Sources/CQVoiceAutoText.h Sources/CQAvatarRound.h Sources/CQMessageRepeat.h Sources/CQMessageDecrypt.h Sources/CQEmoticonSave.h Sources/CQCommentRepeat.h Sources/CQMessageBlock.h Sources/CQMessageCapture.h Sources/CQGroupLeaveMonitor.h Sources/CQFloatingID.h Sources/CQScreenCapture.h Sources/CQAutoUpdate.h Sources/CQContactName.h Sources/CQConfigStore.h Sources/CQContactPicker.h Sources/CQSessionSelect.h Sources/CQRecallNotify.h Sources/CQMultiSelectLimit.h Sources/CQForwardLimit.h Sources/CQAutoMerge.h Sources/CQMessageFold.h Sources/CQGroupName.h Sources/CQOtherApps.h Sources/CQIDSearch.h Sources/CQPayAlert.h $(PET_STAGE)/pet.js
	@mkdir -p $(BUILD_DIR)
	$(CXX) $(OBJC_FLAGS) -dynamiclib \
		-install_name @rpath/Chunqing.dylib \
		-framework Cocoa -framework Foundation -framework WebKit -framework AVFoundation -framework AVKit -framework UniformTypeIdentifiers -framework UserNotifications \
		-o $@ $(PLUGIN_SOURCES)
	codesign --force --sign - --timestamp=none $@

$(BUILD_DIR)/chunqing-check: $(CLI_SOURCES) Sources/CQPatchProfiles.h
	@mkdir -p $(BUILD_DIR)
	$(CXX) $(OBJC_FLAGS) -x objective-c++ -framework Foundation -o $@ $(CLI_SOURCES)

$(APP_BINARY): $(APP_SOURCES) Sources/CQInstaller.h Sources/CQLeftover.h \
		Sources/CQMachOInjector.h \
		Sources/CQPatchProfiles.h Sources/CQCodePatch.h Resources/Info.plist
	@mkdir -p $(APP_BUNDLE)/Contents/MacOS $(APP_BUNDLE)/Contents/Resources
	$(CXX) $(OBJC_FLAGS) -framework Cocoa -framework Foundation \
		-o $@ $(APP_SOURCES)

$(APP_SIGNATURE): $(APP_BINARY) $(BUILD_DIR)/Chunqing.dylib $(PET_STAGE)/pet.js Resources/Info.plist $(APP_ICON) $(SHARE_SIGNATURE)
	cp Resources/Info.plist $(APP_BUNDLE)/Contents/Info.plist
	cp $(BUILD_DIR)/Chunqing.dylib $(APP_BUNDLE)/Contents/Resources/Chunqing.dylib
	cp $(APP_ICON) $(APP_BUNDLE)/Contents/Resources/Chunqing.icns
	rm -rf $(APP_BUNDLE)/Contents/Resources/ChunqingShare.app
	ditto $(SHARE_APP) $(APP_BUNDLE)/Contents/Resources/ChunqingShare.app
	rm -rf $(APP_BUNDLE)/Contents/Resources/chunqing-pet \
		$(APP_BUNDLE)/Contents/Resources/kimi-pet
	cp -R $(PET_STAGE) $(APP_BUNDLE)/Contents/Resources/kimi-pet
	codesign --force --sign - --timestamp=none \
		$(APP_BUNDLE)/Contents/Resources/Chunqing.dylib
	codesign --force --sign - --timestamp=none $(APP_BUNDLE)
	codesign --verify --deep --strict $(APP_BUNDLE)
	# Finder 按 .app 目录的修改时间缓存图标。只替换包内文件不会改这个时间。
	touch $(APP_BUNDLE)
	@touch $@

check: all
	$(BUILD_DIR)/chunqing-check --app /Applications/WeChat.app

dist: all
	@mkdir -p dist
	COPYFILE_DISABLE=1 tar -czf "$(DIST_SOURCE)" \
		--exclude='./build' --exclude='./private' --exclude='./dist' --exclude='./.git' \
		--exclude='./.workbuddy-ai' --exclude='.DS_Store' --exclude='__pycache__' --exclude='*.pyc' .
	ditto -c -k --norsrc --noextattr --keepParent $(APP_BUNDLE) "$(DIST_APP)"
	@tmp=$$(mktemp -d "$(TMPDIR)/chunqing-dist.XXXXXX") || exit 1; \
		trap 'rm -rf "$$tmp"' EXIT; \
		unzip -q "$(DIST_APP)" -d "$$tmp" && \
		cmp -s "$(APP_ICON)" "$$tmp/Chunqing.app/Contents/Resources/Chunqing.icns" && \
		test "$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$$tmp/Chunqing.app/Contents/Info.plist")" = "Chunqing.icns" && \
		for binary in $(BUNDLE_BINARIES); do \
			path="$$tmp/Chunqing.app/$$binary"; \
			test -x "$$path" || exit 1; \
			lipo "$$path" -verify_arch arm64 || exit 1; \
		done && codesign --verify --deep --strict "$$tmp/Chunqing.app"
	cd dist && shasum -a 256 "$(notdir $(DIST_SOURCE))" "$(notdir $(DIST_APP))" \
		> "$(DIST_NAME)-sha256.txt"
	@printf 'source archive: %s\napp archive: %s\nchecksums: %s\n' \
		"$(CURDIR)/$(DIST_SOURCE)" "$(CURDIR)/$(DIST_APP)" \
		"$(CURDIR)/dist/$(DIST_NAME)-sha256.txt"

share: $(SHARE_SIGNATURE)

$(BUILD_DIR)/ChunqingShareHost: Share/CQShareHostStub.m
	@mkdir -p $(BUILD_DIR)
	$(CC) $(COMMON_FLAGS) -O2 -o $@ Share/CQShareHostStub.m

$(SHARE_TEMPLATE)/Contents/MacOS/ChunqingShare: Share/CQShareViewController.mm
	@mkdir -p $(SHARE_TEMPLATE)/Contents/MacOS
	$(CXX) $(OBJC_FLAGS) -e _NSExtensionMain \
		-framework Foundation -framework AppKit \
		-o $@ Share/CQShareViewController.mm
	codesign --force --sign - --timestamp=none $@

$(SHARE_APP)/Contents/MacOS/ChunqingShare: Share/CQShareHost.mm Sources/CQOtherApps.mm Sources/CQOtherApps.h
	@mkdir -p $(SHARE_APP)/Contents/MacOS
	$(CXX) $(OBJC_FLAGS) -framework Cocoa -framework Foundation -framework ApplicationServices \
		-o $@ Share/CQShareHost.mm Sources/CQOtherApps.mm

$(SHARE_SIGNATURE): $(SHARE_APP)/Contents/MacOS/ChunqingShare $(SHARE_TEMPLATE)/Contents/MacOS/ChunqingShare \
		$(BUILD_DIR)/ChunqingShareHost Share/Info.plist Share/Share.entitlements
	mkdir -p $(SHARE_APP)/Contents/Resources $(SHARE_APP)/Contents/Helpers
	cp Share/Info.plist $(SHARE_APP)/Contents/Info.plist
	cp Share/Share.entitlements $(SHARE_APP)/Contents/Resources/Share.entitlements
	rm -rf $(SHARE_APP)/Contents/Helpers/ChunqingShare.appex
	mkdir -p $(SHARE_APP)/Contents/Helpers/ChunqingShare.appex/Contents/MacOS
	cp $(SHARE_TEMPLATE)/Contents/MacOS/ChunqingShare \
		$(SHARE_APP)/Contents/Helpers/ChunqingShare.appex/Contents/MacOS/ChunqingShare
	cp $(BUILD_DIR)/ChunqingShareHost $(SHARE_APP)/Contents/Helpers/ChunqingShareHost
	codesign --force --sign - --timestamp=none \
		$(SHARE_APP)/Contents/Helpers/ChunqingShare.appex/Contents/MacOS/ChunqingShare
	codesign --force --sign - --timestamp=none $(SHARE_APP)/Contents/Helpers/ChunqingShareHost
	codesign --force --sign - --timestamp=none $(SHARE_APP)
	codesign --verify --strict $(SHARE_APP)
	@touch $@

clean:
	rm -rf $(BUILD_DIR)

help:
	@printf '%s\n' \
		'  make all    构建 dylib、检查器、管理 App 与其他应用扩展' \
		'  make app    只构建管理 App' \
		'  make share  只构建其他应用扩展' \
		'  make check  检查 /Applications/WeChat.app' \
		'  make test   运行离线测试（不需要微信）' \
		'  make dist   生成带 SHA-256 的源码归档' \
		'  make clean  删除 build 目录'

TEST_FLAGS := -arch arm64 -std=gnu++20 -O2 -fobjc-arc -fblocks -Wall -Wextra -framework Cocoa \
	-Wl,-dead_strip -Wl,-undefined,dynamic_lookup

.PHONY: test test-favorites test-favorite-voice test-rules test-interface test-settings
test: test-favorites test-favorite-voice test-rules test-interface test-settings

test-settings:
	@mkdir -p $(BUILD_DIR)
	$(CXX) $(TEST_FLAGS) Tests/Settings.mm -o $(BUILD_DIR)/$@
	$(BUILD_DIR)/$@

test-interface:
	@mkdir -p $(BUILD_DIR)
	$(CXX) $(TEST_FLAGS) Tests/Interface.mm Sources/CQArm64Hook.mm Sources/CQCodePatch.mm Sources/CQProcess.mm \
		Sources/CQPatchProfiles.mm Sources/CQGroupRole.mm Sources/CQRevokedStore.mm -o $(BUILD_DIR)/$@
	$(BUILD_DIR)/$@

test-rules:
	@mkdir -p $(BUILD_DIR)
	$(CXX) $(TEST_FLAGS) Tests/Rules.mm Sources/CQRules.mm Sources/CQPayAlert.mm -o $(BUILD_DIR)/$@
	$(BUILD_DIR)/$@

test-favorites:
	@mkdir -p $(BUILD_DIR)
	$(CXX) $(TEST_FLAGS) Tests/Favorites.mm Sources/CQProcess.mm Sources/CQTemporaryFavorites.mm -o $(BUILD_DIR)/$@
	$(BUILD_DIR)/$@

test-favorite-voice:
	@mkdir -p $(BUILD_DIR)
	$(CXX) $(TEST_FLAGS) Tests/FavoriteVoice.mm Sources/CQArm64Hook.mm Sources/CQCodePatch.mm Sources/CQProcess.mm \
		Sources/CQPatchProfiles.mm -o $(BUILD_DIR)/$@
	$(BUILD_DIR)/$@
