.PHONY: setup-mac server server-lan test test-server test-core test-bin build-core install-wx converge reset-db mac-project mac mac-run mac-snapshot mac-check ios-project ios ios-snapshot ios-check

# All Swift goes through bin/swift, which uses Xcode's toolchain (xcrun swift).
SWIFT := bin/swift

# Per-machine choices, written by bin/setup-mac (not checked in).
-include .wx-local.mk

# Build logs and saved files, in this checkout (gitignored): two checkouts or
# worktrees building at once never share one, and nothing goes in the shared /tmp.
LOCAL := $(CURDIR)/.build
LOGS := $(LOCAL)/logs
$(shell mkdir -p $(LOGS))

# Your Apple team and bundle IDs: Signing.local.xcconfig (a worktree links to its
# main checkout's), else Signing.xcconfig's placeholders (no team).
$(shell bin/link-signing)
WX_TEAM := $(shell sed -nE 's/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*([A-Z0-9]+).*/\1/p' Signing.local.xcconfig 2>/dev/null | tail -1)

# SIGN=local: sign the Mac app ad hoc, for Macs without a certificate for your
# team (bin/setup-mac decides), and always when no team is set. It runs locally;
# Sign in with Apple, the widgets and the share extension need a team and don't work.
ifeq ($(WX_TEAM),)
SIGN := local
endif
ifeq ($(SIGN),local)
MAC_SIGNING := CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_ENTITLEMENTS= PROVISIONING_PROFILE_SPECIFIER=
else
MAC_SIGNING := -allowProvisioningUpdates
endif

# A fresh Mac with Homebrew: installs tools, sets up the database, builds the CLI.
setup-mac:
	bin/setup-mac

# Attached files need Garage (bin/storage); everything else works without it.
server:
	@bin/storage start || true
	cd server && mix phx.server

# Deploys, with the commit they're built from (/_health and Settings show it).
# A commit with uncommitted changes on top gets "-dirty".
GIT_SHA = $(shell git rev-parse --short HEAD)$(shell git diff --quiet HEAD || echo -dirty)

deploy-staging:
	fly deploy --app wx-staging --build-arg GIT_SHA=$(GIT_SHA)

deploy-production:
	fly deploy --config fly.production.toml --build-arg GIT_SHA=$(GIT_SHA)

# For phones over Tailscale: make server-lan HOST=your-mac.your-tailnet.ts.net
server-lan:
	@BIND=0.0.0.0 bin/storage start || true
	cd server && BIND=0.0.0.0 PUBLIC_URL=http://$(HOST):4000 S3_HOST=$(HOST) mix phx.server

test: test-server test-core test-bin

test-server:
	cd server && mix test

# Set WX_SERVER_URL=http://localhost:4000 (with `make server` running) to include the end-to-end tests.
test-core:
	$(SWIFT) test > $(LOGS)/swift-test.log 2>&1; status=$$?; tail -40 $(LOGS)/swift-test.log; exit $$status

# The checks' own scripts (simctl with time limits) against a stand-in xcrun, and
# bin/self-host against a stand-in docker.
test-bin:
	python3 bin/simctl_limits_test.py
	python3 bin/self_host_test.py
	python3 bin/files_backup_test.py
	python3 bin/security_review_test.py
	python3 bin/r2_upload_test.py
	python3 bin/ios_environment_test.py

build-core:
	$(SWIFT) build > $(LOGS)/swift-build.log 2>&1; status=$$?; tail -40 $(LOGS)/swift-build.log; exit $$status

# The wx command line, built for release, in ~/.local/bin (or PREFIX=/usr/local/bin).
# The old wx is removed first: copied over in place, macOS kills the new one (its signature
# no longer matches what the kernel cached for that file).
PREFIX ?= $(HOME)/.local/bin
install-wx:
	$(SWIFT) build -c release --product wx > $(LOGS)/swift-release.log 2>&1 || (grep -E "error:" $(LOGS)/swift-release.log | sort -u; exit 1)
	mkdir -p $(PREFIX) && rm -f $(PREFIX)/wx && cp core/.build/release/wx $(PREFIX)/wx
	@echo "Installed $(PREFIX)/wx"; command -v wx >/dev/null || echo "Add $(PREFIX) to your PATH."

# Needs the test server (bin/test-server start). Pass ARGS="--seed 1234 --runs 50".
converge:
	WX_SERVER_URL=$${WX_SERVER_URL:-$$(bin/test-server url 2>/dev/null || echo http://localhost:4000)} $(SWIFT) run -c release converge $(ARGS)

reset-db:
	cd server && mix ecto.reset

# The Mac app. The Xcode project is generated from mac/project.yml (brew install xcodegen).
# Build output goes to .build/logs/mac-build.log.
MAC_APP := mac/.build/Build/Products/Debug/Wxnderlist.app

mac-project:
	cd mac && xcodegen generate

mac: mac-project
	@# Xcode adds the app's own packages (Sparkle) to the Swift package's lock file; put it back, even when the build fails.
	@cp core/Package.resolved $(LOCAL)/mac-Package.resolved
	cd mac && xcodebuild -project Wxnderlist.xcodeproj -scheme Wxnderlist -configuration Debug -derivedDataPath .build $(MAC_SIGNING) build > $(LOGS)/mac-build.log 2>&1; status=$$?; \
	cp $(LOCAL)/mac-Package.resolved $(CURDIR)/core/Package.resolved; \
	if [ $$status -ne 0 ]; then grep -E "error:" $(LOGS)/mac-build.log | sort -u; exit 1; fi
	@# Finder and the Dock cache the icon by the bundle's date, which a rebuild doesn't change.
	@touch $(MAC_APP)

# The Mac app's unit tests (mac/WxnderlistTests: TextKit layout and the like, in seconds).
# Output in .build/logs/mac-test.log.
mac-test: mac-project
	@cp core/Package.resolved $(LOCAL)/mac-Package.resolved
	cd mac && xcodebuild -project Wxnderlist.xcodeproj -scheme Wxnderlist -configuration Debug -derivedDataPath .build $(MAC_SIGNING) test > $(LOGS)/mac-test.log 2>&1; status=$$?; \
	cp $(LOCAL)/mac-Package.resolved $(CURDIR)/core/Package.resolved; \
	if [ $$status -ne 0 ]; then grep -E "error:|failed|Failing tests" $(LOGS)/mac-test.log | sort -u; exit 1; fi

# A running copy is quit first (it syncs on its way out): `open` alone would
# bring the old one to the front instead of starting the new build.
mac-run: mac
	@id=$$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$(MAC_APP)/Contents/Info.plist"); \
	if pgrep -fq "$$(basename "$(MAC_APP)" .app).app/Contents/MacOS/"; then \
		echo "Quitting the running app first"; \
		osascript -e "tell application id \"$$id\" to quit" >/dev/null 2>&1 || true; \
		for i in $$(seq 1 30); do pgrep -fq "$$(basename "$(MAC_APP)" .app).app/Contents/MacOS/" || break; sleep 0.5; done; \
	fi
	open $(MAC_APP)

# Renders the window to a PNG and quits: make mac-snapshot OUT=/tmp/wx.png SELECT=today
mac-snapshot:
	WX_SNAPSHOT=$(OUT) WX_SNAPSHOT_SELECT=$(SELECT) WX_SNAPSHOT_TASK=$(TASK) $(MAC_APP)/Contents/MacOS/Wxnderlist

# Scenarios in the Mac app, checking what its views show (needs bin/test-server start): make mac-check [ARGS=reopen]
mac-check: mac
	bin/mac-check $(ARGS)

# The iPhone app (SwiftUI). Compiles for the simulator SDK; output in .build/logs/ios-build.log.
ios-project:
	cd ios && xcodegen generate

ios: ios-project
	@# Xcode drops the Mac app's own packages (Sparkle) from the Swift package's lock file; put it back, even when the build fails.
	@cp core/Package.resolved $(LOCAL)/ios-Package.resolved
	cd ios && xcodebuild -project WxnderlistiOS.xcodeproj -scheme Wxnderlist -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath .build CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- $(if $(WX_SERVER_URL),WX_SERVER_URL=$(WX_SERVER_URL)) build > $(LOGS)/ios-build.log 2>&1; status=$$?; \
	cp $(LOCAL)/ios-Package.resolved $(CURDIR)/core/Package.resolved; \
	if [ $$status -ne 0 ]; then grep -E "error:" $(LOGS)/ios-build.log | sort -u; exit 1; fi

# For a real iPhone, signed with the personal team (registers the App IDs, the
# app group and the device as needed). DEVICE= is a name or id from
# `xcrun devicectl list devices`; without it, it only builds.
# FREE_TEAM=1: for a free Apple ID (a "Personal Team"), which Apple doesn't let
# sign Sign in with Apple or push notifications. The build leaves those two
# entitlements out (widgets, share sheet and app group still work), then
# xcodegen writes the file back.
# Put FREE_TEAM=1 and DEVICE=... in .wx-local.mk to make it the default here.
# It starts on production (a phone has no server at localhost, the Debug preset for
# the simulator); WX_SERVER_URL=https://... picks another.
IOS_DEVICE_APP = ios/.build/Build/Products/Debug-iphoneos/Wxnderlist.app

ios-device: ios-project
	$(if $(FREE_TEAM),for key in com.apple.developer.applesignin aps-environment; do /usr/libexec/PlistBuddy -c "Delete :$$key" ios/Wxnderlist/Wxnderlist.entitlements 2>/dev/null || true; done)
	@# The lock file, as in `ios`.
	@cp core/Package.resolved $(LOCAL)/ios-Package.resolved
	cd ios && xcodebuild -project WxnderlistiOS.xcodeproj -scheme Wxnderlist -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath .build -allowProvisioningUpdates WX_SERVER_URL=$(WX_SERVER_URL) build > $(LOGS)/ios-device-build.log 2>&1; status=$$?; \
	cp $(LOCAL)/ios-Package.resolved $(CURDIR)/core/Package.resolved; \
	$(if $(FREE_TEAM),xcodegen generate > /dev/null;) \
	if [ $$status -ne 0 ]; then grep -E "error:" $(LOGS)/ios-device-build.log | sort -u; exit 1; fi
	$(if $(DEVICE),xcrun devicectl device install app --device "$(DEVICE)" $(IOS_DEVICE_APP))

# Screenshot the iPhone app after scripted actions: make ios-snapshot OUT=/tmp/ios.png ROUTE=list:Trip ACTIONS="add:milk"
ios-snapshot:
	bin/ios-snapshot $(OUT) "$(ROUTE)" "$(ACTIONS)" $(or $(WAIT),4)

# Automated runs of the iPhone app (needs bin/test-server start, make ios, the wx CLI): make ios-check [ONLY=notes]
ios-check:
	bin/ios-check $(ONLY)
