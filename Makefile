# The commands you would otherwise retype. Not a build system: the Node half is
# pnpm from here, the Swift half is xcodebuild, and this only names them.
#
# Deliberately not a delegator like cadence-platform's — there is one Makefile
# here, not two, so there is nothing to forward to.

CONFIG  := Debug

# The embedded runtime. nodejs.org, not Homebrew: the official darwin builds are
# a single self-contained binary, Homebrew's needs libnode.dylib beside it.
# 24.20.0 is the same pin Bastion carries, and the newest 24.x LTS. Every
# tarball is checked against nodejs.org's SHASUMS256.txt before it is unpacked,
# the way Sparkle is checked below; see `node`.
NODE_VERSION ?= 24.20.0
# `arm64 x64` for a release; `arm64` alone builds far faster while iterating.
NODE_ARCHS   ?= arm64 x64
STAGED       := apps/apple/.build/staged
# The updater. Pinned exactly, and checksum-verified against the value in
# Sparkle's own Package.swift: the audit in scripts/audit-network.sh pardons a
# specific list of symbols in this framework, and a version that drifted under
# that allowance would be pardoned for something nobody measured.
SPARKLE_VERSION  ?= 2.9.6
SPARKLE_SHA256   := 8d5fb41d960b43f4a68aa14126bf62b098544ec8d191cdcc73eb14e63a8e7606
SPARKLE_VENDOR   := apps/apple/Vendor
SPARKLE_FRAMEWORK := $(SPARKLE_VENDOR)/Sparkle.framework
SPARKLE_TOOLS    := apps/apple/.build/sparkle-cache/bin
# The surfaces the app brokers. GENERATED from surfaces.json — run `make surfaces`
# after editing the manifest, never this line. `make surfaces-check` is what CI runs.
# <generated:surfaces> generated from surfaces.json by `make surfaces` — do not edit by hand
SURFACES     := mail notes reminders calendar contacts messages safari maps voice-memos screen sound desktop simulator shell
NODE_SURFACES := mail notes reminders calendar contacts messages safari maps voice-memos
SWIFT_SURFACES := screen sound desktop simulator shell
# </generated:surfaces>
# Extra build settings forwarded to xcodebuild. CI sets MARKETING_VERSION from
# the `app-v*` tag so the shipped version is the tag rather than the pbxproj
# default, which nothing bumps. Empty locally, where VERSION_ARGS stands in.
# Command-line variables propagate to the sub-makes `build-release` runs.
XCARGS       ?=
# What a local build calls itself, from the same two facts CI derives it from:
# the nearest `app-v*` tag and the commit count. Without this a `make install`
# app inherited the pbxproj default and sat in /Applications calling itself 1.0
# — two minors behind what shipped, which is confusing on its own, and below the
# appcast's build number, so Sparkle offered a developer their own build as an
# update and would have quietly replaced it with the release.
# Empty outside a git checkout, or in a clone fetched without tags, and there
# the pbxproj default stands — the same fallback GIT_COMMIT takes below, and for
# the same reason: a release tarball is still buildable.
APP_VERSION  := $(shell git describe --tags --match 'app-v*' --abbrev=0 2>/dev/null | sed 's/^app-v//')
APP_BUILD    := $(shell git rev-list --count HEAD 2>/dev/null)
# Emitted only when XCARGS does not already carry the setting. CI passes both
# from the tag and `bundle` forwards that string to this same xcodebuild, so
# emitting them unconditionally would put each setting on the command line twice
# and leave the shipped version to whichever duplicate xcodebuild honours — a
# coin flip that only ever lands on a tag push, where it is too late to notice.
# Standing aside keeps the release path byte-identical to what it was.
VERSION_ARGS := $(if $(findstring MARKETING_VERSION,$(XCARGS)),,$(if $(APP_VERSION),MARKETING_VERSION=$(APP_VERSION)))
VERSION_ARGS += $(if $(findstring CURRENT_PROJECT_VERSION,$(XCARGS)),,$(if $(APP_BUILD),CURRENT_PROJECT_VERSION=$(APP_BUILD)))
# The commit a build came from, for the About line. `--dirty` because a hash
# that does not describe the code that actually ran is worse than no hash: it
# points a bug report at a diff nobody can reproduce. Empty outside a git
# checkout rather than failing — a release tarball is still buildable.
# `diff --quiet HEAD`, not `diff --quiet`: the bare form compares the worktree to
# the index, so anything already `git add`-ed reads as clean and a staged-but-
# uncommitted build would claim a hash that does not describe it. Untracked files
# are deliberately not counted — marketing drafts and scratch files would mark
# every developer build dirty, and a marker that is always on says nothing.
GIT_COMMIT   := $(shell git rev-parse --short HEAD 2>/dev/null)$(shell git diff --quiet HEAD 2>/dev/null || echo -dirty)
APP     ?= apps/apple/.build/Build/Products/$(CONFIG)/Cupertino.app
INSTALLED := /Applications/Cupertino.app
BRIDGE  := $(APP)/Contents/Helpers/cupertino-bridge
# A Debug build carries its own bundle identifier so it can hold its own Full
# Disk Access grant — see BridgeProtocol.appIdentifier. Its socket and dev.json
# live beside it, so this must follow CONFIG.
BUNDLE_ID := io.mgcrea.cupertino$(if $(filter Debug,$(CONFIG)),.debug,)
SUPPORT := $(HOME)/Library/Application Support/$(BUNDLE_ID)

.DEFAULT_GOAL := help

help: ## Show this help
	@echo ""
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(firstword $(MAKEFILE_LIST)) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-21s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "  servers: pnpm -r build | test | typecheck, pnpm lint | format"
	@echo ""

build: ## Build both halves: the npm servers and the app (Debug)
	@pnpm -r build
	@$(MAKE) --no-print-directory app

# The `|| true` belongs to grep, not to the pipeline: grep exits 1 on a clean
# build with nothing to report, and swallowing that must not also swallow
# xcodebuild's own failure. Without pipefail plus the inner braces, a failed
# Release build reaches `bundle`, which then fails at `ditto` with a missing-path
# error that says nothing about what actually broke.
app: sparkle ## Build Cupertino.app (Debug; Release needs the bundled servers)
	@set -o pipefail; xcodebuild -project apps/apple/Cupertino.xcodeproj -scheme Cupertino \
		-configuration $(CONFIG) -derivedDataPath apps/apple/.build \
		CUPERTINO_GIT_COMMIT=$(GIT_COMMIT) $(VERSION_ARGS) $(XCARGS) build \
		| { grep -E 'error:|BUILD (SUCCEEDED|FAILED)' || true; }
	@# A Debug build ships no Safari extension, and that is the honest state
	@# rather than a shortcut. Safari refuses to list an extension whose container
	@# app is not notarized AND stapled — measured, silently, in docs/safari.md —
	@# so a Debug appex cannot be enabled the normal way. What it CAN do is
	@# register itself: LaunchServices picks it up, and a second "Cupertino"
	@# appears in Safari's Extensions pane beside the installed one with nothing
	@# to say which is live. Three of them turned up during development, and on
	@# 2026-10-27 Safari was found asking launchd once a second for the Debug
	@# extension's native service (`io.mgcrea.cupertino.debug.SafariExtension`),
	@# long after the bundle was gone: a Debug copy does end up loaded.
	@#
	@# Renaming it was tried first and cannot work here: Safari shows
	@# manifest.json's `name`, one file shared by both configurations, and a build
	@# phase cannot rewrite it because the Resources phase already produces that
	@# path ("Multiple commands produce"). Scoping ENABLE_USER_SCRIPT_SANDBOXING
	@# off to get around that would trade a project-wide hardening for a string.
	@#
	@# Removed from inside the app AND from beside it, where xcodebuild leaves the
	@# standalone product; then the trimmed app is registered again, because
	@# xcodebuild registered it while the appex was still inside and LaunchServices
	@# otherwise keeps listing the plugin for a bundle that no longer has one.
	@#
	@# Extension work therefore goes through `make build-release`, which is what
	@# Safari requires of it anyway.
	@if [ "$(CONFIG)" = "Debug" ]; then \
		rm -rf "$(APP)/Contents/PlugIns/CupertinoSafariExtension.appex"; \
		rmdir "$(APP)/Contents/PlugIns" 2>/dev/null || true; \
		rm -rf "$(dir $(APP))CupertinoSafariExtension.appex"; \
		/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
			-f "$(abspath $(APP))" 2>/dev/null || true; \
	fi

run: app dev-config ## Build, then (re)launch the menu bar app
	@pkill -f 'Cupertino.app/Contents/MacOS/Cupertino' 2>/dev/null || true
	@sleep 1 && open "$(APP)"
	@echo "Cupertino running — look for the tray icon in the menu bar."

# `dev-config` is a prerequisite, not a nicety. A Debug app has no staged
# servers, so it resolves them through dev.json — and dev.json holds an
# absolute path to this checkout. Moving or renaming the repo therefore breaks
# the copy in /Applications, which answers to a path that no longer exists:
# every new connection is refused with "no build at …" while sessions started
# before the move keep working, so it presents as a client that mysteriously
# stopped connecting. Rewriting it on every install keeps the two in step.
# A Release bundle does not have this problem; it carries its own servers.
install: app dev-config ## Install the Debug build to /Applications (development)
	@$(MAKE) --no-print-directory install-from SRC="$(APP)"

# The whole release path in one command. Written as sequential sub-makes rather
# than `build-release: bundle notarize`, because prerequisites may run in
# parallel under -j and notarizing a bundle that is still being signed would
# staple a ticket to a cdhash that is about to change.
build-release: ## Build, sign and notarize a shippable Cupertino.app
	@$(MAKE) --no-print-directory bundle
	@$(MAKE) --no-print-directory notarize

# Deliberately NOT `install-release: bundle`. `bundle` re-signs, and re-signing
# changes the cdhash the stapled notarization ticket is bound to — so depending
# on it silently un-notarizes the very thing being installed. The order is
# bundle -> notarize -> install, and this target is only the last step.
install-release: ## Install the notarized Release build (run build-release first)
	@xcrun stapler validate "$(RELEASE_APP)" >/dev/null 2>&1 \
		|| { echo "$(RELEASE_APP) is not stapled — run 'make build-release' first"; exit 1; }
	@$(MAKE) --no-print-directory install-from SRC="$(RELEASE_APP)"

# Not in help: an implementation detail of the two targets above.
# `install CONFIG=Release` used to look like it would do the right thing and
# quietly installed a Release app with no Resources/servers and no node, because
# staging happens in `bundle`, not in `app`.
install-from:
	@test -d "$(SRC)" || { echo "no app at $(SRC) — run 'make bundle' first"; exit 1; }
	@if [ -d "$(INSTALLED)" ]; then \
		id=$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$(INSTALLED)/Contents/Info.plist" 2>/dev/null); \
		case "$$id" in \
			io.mgcrea.cupertino|io.mgcrea.cupertino.debug) ;; \
			*) echo "refusing to replace $(INSTALLED): its identifier is '$$id', not io.mgcrea.cupertino or its .debug build"; exit 1 ;; \
		esac; \
	fi
	@pkill -f 'Cupertino.app/Contents/MacOS/Cupertino' 2>/dev/null || true
	@sleep 1
	@rm -rf "$(INSTALLED)"
	@ditto "$(SRC)" "$(INSTALLED)"
	@open "$(INSTALLED)"
	@echo "installed  $(INSTALLED)"
	@echo "bridge     $(INSTALLED)/Contents/Helpers/cupertino-bridge"
	@spctl -a -t exec "$(INSTALLED)" >/dev/null 2>&1 \
		&& echo "gatekeeper accepted (notarized)" \
		|| echo "NOT notarized — fine locally, but this copy will not run on another Mac"
	@echo ""
	@echo "Grant Full Disk Access to this copy if you have not already. The grant"
	@echo "follows the code signature rather than the path, so it survives moves and"
	@echo "reinstalls — what breaks on a move is the bridge path written into MCP"
	@echo "client configs, which is why /Applications is the right home."
	@echo ""
	@# Functional, not structural. Checking for Resources/servers would only catch
	@# the shapes of breakage anyone thought to look for; actually starting a
	@# server catches an install that cannot serve, whatever the reason.
	@# A surface switched off in the app is refused by the app, which says so,
	@# and proves nothing either way: Shell is off until someone turns it on, so
	@# failing on it failed every install (seen 2026-10-28).
	@sleep 2
	@for s in $(SURFACES); do \
		out=$$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"install","version":"0"}}}' \
			| "$(INSTALLED)/Contents/Helpers/cupertino-bridge" --server=$$s 2>&1); \
		case "$$out" in \
			*'"serverInfo"'*) echo "  serves $$s" ;; \
			*'is switched off in Cupertino'*) echo "  off    $$s — switched off in Cupertino, not started" ;; \
			*) echo "  FAILED to serve $$s — this install cannot run a server"; exit 1 ;; \
		esac; \
	done

uninstall: ## Remove the installed copy
	@pkill -f 'Cupertino.app/Contents/MacOS/Cupertino' 2>/dev/null || true
	@rm -rf "$(INSTALLED)"
	@echo "removed $(INSTALLED)"

stop: ## Quit the app and remove its socket
	@pkill -f 'Cupertino.app/Contents/MacOS/Cupertino' 2>/dev/null || true
	@rm -f "$(SUPPORT)/cupertino.sock"

dev-config: ## Point the Debug app at packages/*/dist instead of bundled servers
	@mkdir -p "$(SUPPORT)"
	@printf '{ "node": "%s", "repo": "%s" }\n' "$$(command -v node)" "$(CURDIR)" \
		> "$(SUPPORT)/dev.json"

smoke-swift: ## Handshake only the app-served surfaces through the bridge
	@# The gate `scripts/verify-servers.sh` cannot be.
	@#
	@# That script proves a NODE server starts and answers by scanning its
	@# cli.js and spawning it under the runtime shipping beside it. A surface
	@# the app serves itself has neither, so it is invisible there — and
	@# `make bundle` runs only that script, which would let a broken
	@# in-process server reach a signature. Three releases already shipped
	@# servers that died on their first line with every gate green.
	@#
	@# Separate from `make smoke` because that one also handshakes the node
	@# surfaces, which need either a bundle or `make dev-config` to resolve.
	@# This needs neither: the app is the server.
	@#
	@# Every swift surface defaults OFF (`defaultEnabled: false` in
	@# surfaces.json), and a switched-off surface is refused by design, so on
	@# a Mac where nobody has moved those switches this FAILs and the app is
	@# fine. Turn Screen, Sound and Desktop on in the app, or pass
	@# `-surfaceEnabled.screen YES` when launching it.
	@for s in $(SWIFT_SURFACES); do \
		printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"make","version":"0"}}}' \
			| "$(BRIDGE)" --server=$$s 2>/dev/null | grep -q '"serverInfo"' \
			&& echo "  ok   $$s" || { echo "  FAIL $$s"; exit 1; }; \
	done

smoke: ## Handshake both servers through the bridge, as CI does directly
	@for s in $(SURFACES); do \
		printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"make","version":"0"}}}' \
			| "$(BRIDGE)" --server=$$s 2>/dev/null | grep -q '"serverInfo"' \
			&& echo "  ok   $$s" || { echo "  FAIL $$s"; exit 1; }; \
	done
	@# The npm surfaces also answer `server/discover` (the 2026-07-28 opening). The
	@# sleep holds stdin open: the server drops a request still in flight when its
	@# input closes, and the instance behind a discover is built on demand.
	@for s in $(NODE_SURFACES); do \
		{ printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientInfo":{"name":"make","version":"0"},"io.modelcontextprotocol/clientCapabilities":{}}}}'; sleep 1; } \
			| "$(BRIDGE)" --server=$$s 2>/dev/null | grep -q '"supportedVersions"' \
			&& echo "  ok   $$s (discover)" || { echo "  FAIL $$s (discover)"; exit 1; }; \
	done

screen-check: ## Assert the in-process screen server speaks MCP, with no app
	@# The gate scripts/verify-servers.sh cannot be: it scans a cli.js and
	@# spawns it, and a surface the app serves itself has neither. `make bundle`
	@# runs only that script, so without this a broken in-process server would
	@# reach a signature.
	@#
	@# Drives ScreenServer.handle directly rather than handshaking through the
	@# bridge, because the socket is claimed by BUNDLE IDENTIFIER: on a machine
	@# with Cupertino installed a bridge handshake tests the installed copy and
	@# passes while the artifact is broken. `make smoke-swift` is that handshake,
	@# for when you know what is running.
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/screen-check \
		apps/apple/Cupertino/InProcessRPC.swift \
		apps/apple/Cupertino/ScreenServer.swift \
		apps/apple/Cupertino/ScreenCapture.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/AppInfo.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/InstallLocation.swift \
		apps/apple/Cupertino/BridgeProtocol.swift scripts/screen-check.swift
	@apps/apple/.build/screen-check

desktop-check: ## Assert the in-process desktop server speaks MCP and cannot drive with writes off
	@# The same gate scripts/verify-servers.sh cannot be, for the reason
	@# screen-check gives. This is the check with the most to be careful about,
	@# because the surface it pins can click: every tools/call below is either a
	@# refusal path that returns before AccessibilityDriver is reached, or a read
	@# of the running-application list. Nothing is pressed and no synthetic event
	@# is posted.
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/desktop-check \
		apps/apple/Cupertino/InProcessRPC.swift \
		apps/apple/Cupertino/InProcessCalls.swift \
		apps/apple/Cupertino/DesktopServer.swift \
		apps/apple/Cupertino/AppChannel.swift \
		apps/apple/Cupertino/MailComposerText.swift \
		apps/apple/Cupertino/MailComposer.swift \
		apps/apple/Cupertino/AccessibilityDriver.swift \
		apps/apple/Cupertino/ShellInput.swift \
		apps/apple/Cupertino/DriveActivity.swift \
		apps/apple/Cupertino/DrivingPolicy.swift \
		apps/apple/Cupertino/BackgroundTyping.swift \
		apps/apple/Cupertino/NoticeStyle.swift \
		apps/apple/Cupertino/NoticeSounds.swift \
		apps/apple/Cupertino/DrivingSession.swift \
		apps/apple/Cupertino/VisibleTools.swift \
		apps/apple/Cupertino/DrivingOverlay.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/AppInfo.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/InstallLocation.swift \
		apps/apple/Cupertino/BridgeProtocol.swift scripts/desktop-check.swift
	@apps/apple/.build/desktop-check

background-type-live: ## Type into a TextEdit started behind, through this checkout's desktop server (posts input; by hand)
	@# Not a gate: it posts real keys, to TextEdit's pid only, so it is safe
	@# while someone works and needs the shell's Accessibility grant. It
	@# refuses to start while TextEdit is running.
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/background-type-live \
		apps/apple/Cupertino/InProcessRPC.swift \
		apps/apple/Cupertino/InProcessCalls.swift \
		apps/apple/Cupertino/DesktopServer.swift \
		apps/apple/Cupertino/AppChannel.swift \
		apps/apple/Cupertino/MailComposerText.swift \
		apps/apple/Cupertino/MailComposer.swift \
		apps/apple/Cupertino/AccessibilityDriver.swift \
		apps/apple/Cupertino/ShellInput.swift \
		apps/apple/Cupertino/DriveActivity.swift \
		apps/apple/Cupertino/DrivingPolicy.swift \
		apps/apple/Cupertino/BackgroundTyping.swift \
		apps/apple/Cupertino/NoticeStyle.swift \
		apps/apple/Cupertino/NoticeSounds.swift \
		apps/apple/Cupertino/DrivingSession.swift \
		apps/apple/Cupertino/VisibleTools.swift \
		apps/apple/Cupertino/DrivingOverlay.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/AppInfo.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/InstallLocation.swift \
		apps/apple/Cupertino/BridgeProtocol.swift scripts/background-type-live.swift
	@apps/apple/.build/background-type-live

# swift-support-kit's checkout, for its SupportKitDriving sources. Cupertino itself never links that
# product; only the fixture below does.
SUPPORT_KIT ?= $(HOME)/Projects/swift-support-kit
CHANNEL_FIXTURE := apps/apple/.build/channel-fixture/CupertinoChannelFixture.app
CHANNEL_FIXTURE_PLAIN := apps/apple/.build/channel-fixture/plain/CupertinoChannelFixture.app
# Since swift-support-kit 1.25.1 the channel imports SupportKitDrivingCatch, an
# Objective-C target that stops an NSException raised by a command. SwiftPM
# builds it; here it is one object per fixture, DEBUG for the one with a
# channel, and a module map for its header. Absent before 1.25.1.
CHANNEL_CATCH := $(SUPPORT_KIT)/Sources/SupportKitDrivingCatch
CHANNEL_CATCH_BUILD := apps/apple/.build/channel-fixture/catch
CHANNEL_CATCH_FLAGS = $(if $(wildcard $(CHANNEL_CATCH)),-I $(CHANNEL_CATCH_BUILD) $(CHANNEL_CATCH_BUILD)/$(1).o)

channel-check: ## Drive a Debug fixture through its SupportKitDriving channel; it never comes forward (by hand)
	@# Not a gate: CI has no swift-support-kit checkout. It posts nothing to the
	@# session, so it is safe while someone works. The fixture is registered
	@# with Launch Services so apple_desktop_launch can start it by bundle id.
	@if [ ! -d "$(SUPPORT_KIT)/Sources/SupportKitDriving" ]; then \
		echo "channel-check: $(SUPPORT_KIT)/Sources/SupportKitDriving is missing; set SUPPORT_KIT to a swift-support-kit checkout"; \
		exit 1; \
	fi
	@mkdir -p $(CHANNEL_FIXTURE)/Contents/MacOS
	@if [ -d "$(CHANNEL_CATCH)" ]; then \
		mkdir -p $(CHANNEL_CATCH_BUILD) && \
		printf 'module SupportKitDrivingCatch {\n  header "%s/include/SupportKitDrivingCatch.h"\n  export *\n}\n' \
			"$(CHANNEL_CATCH)" > $(CHANNEL_CATCH_BUILD)/module.modulemap && \
		clang -c -O -fobjc-arc -DDEBUG=1 -I "$(CHANNEL_CATCH)/include" \
			-o $(CHANNEL_CATCH_BUILD)/debug.o "$(CHANNEL_CATCH)/SupportKitDrivingCatch.m" && \
		clang -c -O -fobjc-arc -I "$(CHANNEL_CATCH)/include" \
			-o $(CHANNEL_CATCH_BUILD)/plain.o "$(CHANNEL_CATCH)/SupportKitDrivingCatch.m"; \
	fi
	@swiftc -O -DDEBUG -swift-version 6 -parse-as-library $(call CHANNEL_CATCH_FLAGS,debug) \
		-o $(CHANNEL_FIXTURE)/Contents/MacOS/CupertinoChannelFixture \
		$(SUPPORT_KIT)/Sources/SupportKitDriving/*.swift scripts/channel-fixture.swift
	@printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
		'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
		'<plist version="1.0"><dict>' \
		'<key>CFBundleIdentifier</key><string>io.mgcrea.channel-fixture</string>' \
		'<key>CFBundleExecutable</key><string>CupertinoChannelFixture</string>' \
		'<key>CFBundleName</key><string>Channel Fixture</string>' \
		'<key>CFBundlePackageType</key><string>APPL</string>' \
		'</dict></plist>' > $(CHANNEL_FIXTURE)/Contents/Info.plist
	@codesign --force --sign - $(CHANNEL_FIXTURE) 2>/dev/null
	@/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f $(CHANNEL_FIXTURE)
	@# The same app built without DEBUG, so it opens no channel: what a launch
	@# beside a running copy with channel: true must not leave running.
	@mkdir -p $(CHANNEL_FIXTURE_PLAIN)/Contents/MacOS
	@swiftc -O -swift-version 6 -parse-as-library $(call CHANNEL_CATCH_FLAGS,plain) \
		-o $(CHANNEL_FIXTURE_PLAIN)/Contents/MacOS/CupertinoChannelFixture \
		$(SUPPORT_KIT)/Sources/SupportKitDriving/*.swift scripts/channel-fixture.swift
	@cp $(CHANNEL_FIXTURE)/Contents/Info.plist $(CHANNEL_FIXTURE_PLAIN)/Contents/Info.plist
	@codesign --force --sign - $(CHANNEL_FIXTURE_PLAIN) 2>/dev/null
	@swiftc -O -o apps/apple/.build/channel-check \
		apps/apple/Cupertino/InProcessRPC.swift \
		apps/apple/Cupertino/InProcessCalls.swift \
		apps/apple/Cupertino/DesktopServer.swift \
		apps/apple/Cupertino/ScreenServer.swift \
		apps/apple/Cupertino/ScreenCapture.swift \
		apps/apple/Cupertino/AppChannel.swift \
		apps/apple/Cupertino/MailComposerText.swift \
		apps/apple/Cupertino/MailComposer.swift \
		apps/apple/Cupertino/AccessibilityDriver.swift \
		apps/apple/Cupertino/ShellInput.swift \
		apps/apple/Cupertino/DriveActivity.swift \
		apps/apple/Cupertino/DrivingPolicy.swift \
		apps/apple/Cupertino/BackgroundTyping.swift \
		apps/apple/Cupertino/NoticeStyle.swift \
		apps/apple/Cupertino/NoticeSounds.swift \
		apps/apple/Cupertino/DrivingSession.swift \
		apps/apple/Cupertino/VisibleTools.swift \
		apps/apple/Cupertino/DrivingOverlay.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/AppInfo.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/InstallLocation.swift \
		apps/apple/Cupertino/BridgeProtocol.swift scripts/channel-check.swift
	@apps/apple/.build/channel-check

mail-composer-check: ## Assert the Mail composer's text matching, handle registry and Mail-only verbs
	@# Its FakeScreen checks count reads against timeouts of 0.3 to 0.4 s, and on CI's
	@# macOS runner one of them fails at random: a different one each time on 2026-11-10,
	@# 11-11, 11-12 and 11-16. The 11-16 one passed 440/440 three times locally and on a
	@# re-run of the job. Re-run the failed job once before suspecting the change.
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/mail-composer-check \
		apps/apple/Cupertino/MailComposerText.swift \
		apps/apple/Cupertino/MailComposer.swift \
		apps/apple/Cupertino/InProcessRPC.swift \
		apps/apple/Cupertino/InProcessCalls.swift \
		apps/apple/Cupertino/DesktopServer.swift \
		apps/apple/Cupertino/AppChannel.swift \
		apps/apple/Cupertino/AccessibilityDriver.swift \
		apps/apple/Cupertino/ShellInput.swift \
		apps/apple/Cupertino/DriveActivity.swift \
		apps/apple/Cupertino/DrivingPolicy.swift \
		apps/apple/Cupertino/BackgroundTyping.swift \
		apps/apple/Cupertino/NoticeStyle.swift \
		apps/apple/Cupertino/NoticeSounds.swift \
		apps/apple/Cupertino/DrivingSession.swift \
		apps/apple/Cupertino/VisibleTools.swift \
		apps/apple/Cupertino/DrivingOverlay.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/AppInfo.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/InstallLocation.swift \
		apps/apple/Cupertino/BridgeProtocol.swift scripts/mail-composer-check.swift
	@apps/apple/.build/mail-composer-check

simulator-check: ## Assert the in-process simulator server speaks MCP, answers in iOS points, and cannot drive with writes off
	@# The same gate scripts/verify-servers.sh cannot be, for the reason
	@# screen-check gives. Stricter than desktop-check about what it may touch:
	@# on a developer's Mac the terminal running this may hold Accessibility by
	@# inheritance AND a device may be booted, so a driving verb with writes on
	@# would tap a real screen. Every driving call below runs with writes OFF,
	@# and the geometry is pinned on numbers rather than on a window.
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/simulator-check \
		apps/apple/Cupertino/InProcessRPC.swift \
		apps/apple/Cupertino/InProcessCalls.swift \
		apps/apple/Cupertino/DesktopServer.swift \
		apps/apple/Cupertino/AppChannel.swift \
		apps/apple/Cupertino/MailComposerText.swift \
		apps/apple/Cupertino/MailComposer.swift \
		apps/apple/Cupertino/SimulatorServer.swift \
		apps/apple/Cupertino/SimulatorGeometry.swift \
		apps/apple/Cupertino/AccessibilityDriver.swift \
		apps/apple/Cupertino/ShellInput.swift \
		apps/apple/Cupertino/DriveActivity.swift \
		apps/apple/Cupertino/DrivingPolicy.swift \
		apps/apple/Cupertino/BackgroundTyping.swift \
		apps/apple/Cupertino/NoticeStyle.swift \
		apps/apple/Cupertino/NoticeSounds.swift \
		apps/apple/Cupertino/DrivingSession.swift \
		apps/apple/Cupertino/VisibleTools.swift \
		apps/apple/Cupertino/DrivingOverlay.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/AppInfo.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/InstallLocation.swift \
		apps/apple/Cupertino/BridgeProtocol.swift scripts/simulator-check.swift
	@apps/apple/.build/simulator-check

simulator-spike: ## Drive a booted Simulator through the Accessibility lane, by hand, with flags
	@# Not a gate. It clicks, drags and types into whatever device is booted,
	@# from a terminal that holds Accessibility by inheritance — see the file's
	@# header for what each flag does and what the run measured.
	@#   make simulator-spike SPIKE_ARGS="--tap --activate"
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/simulator-spike \
		apps/apple/Cupertino/AccessibilityDriver.swift \
		apps/apple/Cupertino/AppChannel.swift \
		apps/apple/Cupertino/ShellInput.swift \
		apps/apple/Cupertino/DriveActivity.swift \
		apps/apple/Cupertino/DrivingPolicy.swift \
		apps/apple/Cupertino/BackgroundTyping.swift \
		apps/apple/Cupertino/NoticeStyle.swift \
		apps/apple/Cupertino/NoticeSounds.swift \
		apps/apple/Cupertino/DrivingSession.swift \
		apps/apple/Cupertino/VisibleTools.swift \
		apps/apple/Cupertino/DrivingOverlay.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/InstallLocation.swift \
		apps/apple/Cupertino/BridgeProtocol.swift scripts/spike-simulator-drive.swift
	@apps/apple/.build/simulator-spike $(SPIKE_ARGS)

sound-check: ## Assert the in-process sound server speaks MCP and its gates are independent
	@# The same gate scripts/verify-servers.sh cannot be, for the reason
	@# screen-check gives: a surface the app serves itself has no cli.js to
	@# scan and no runtime to spawn it under.
	@#
	@# Runs with NO microphone permission, deliberately. The ungated half of
	@# this surface needs no grant at all and has to answer anyway, and the
	@# gated half has to be invisible rather than loud.
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/sound-check \
		apps/apple/Cupertino/InProcessRPC.swift \
		apps/apple/Cupertino/SoundServer.swift \
		apps/apple/Cupertino/SoundCapture.swift \
		apps/apple/Cupertino/SoundDevices.swift \
		apps/apple/Cupertino/Permissions.swift \
		apps/apple/Cupertino/SafariCaptures.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/AppInfo.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/InstallLocation.swift \
		apps/apple/Cupertino/BridgeProtocol.swift scripts/sound-check.swift
	@apps/apple/.build/sound-check

shell-check: ## Assert the shell surface's runner, seal, run record and server, with no app
	@# Spawns real processes, unlike the checks above: what it pins is how a
	@# script starts and stops, and above all that a timeout or a cancel takes
	@# the whole process group with it. Interpreters the machine lacks are
	@# skipped and say so. Needs no app, no socket and no grant.
	@# The run record writes only to a scratch folder, never the app's shell-runs.
	@# The server is driven with a fake window, a scratch defaults suite and a
	@# seal key held in memory, never the app's own defaults or the Keychain.
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/shell-check \
		apps/apple/Cupertino/ShellServer.swift \
		apps/apple/Cupertino/ShellInput.swift \
		apps/apple/Cupertino/ShellPromptQueue.swift \
		apps/apple/Cupertino/InProcessRPC.swift \
		apps/apple/Cupertino/InProcessCalls.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/AppInfo.swift \
		apps/apple/Cupertino/InstallLocation.swift \
		apps/apple/Cupertino/CallCapture.swift \
		apps/apple/Cupertino/ShellRunner.swift \
		apps/apple/Cupertino/ShellSeal.swift \
		apps/apple/Cupertino/ShellPane.swift \
		apps/apple/Cupertino/ShellPolicy.swift \
		apps/apple/Cupertino/ShellRecord.swift \
		apps/apple/Cupertino/AuditChain.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/BridgeProtocol.swift \
		apps/apple/Cupertino/ChildTermination.swift scripts/shell-check.swift
	@apps/apple/.build/shell-check

shell-window-check: ## Assert only a person's click presses the Shell window's run buttons
	@# AppKit, so apart from shell-check, which must stay free of it. Posts no
	@# event, shows no window, launches nothing: the buttons sit in views never
	@# put on screen, and each press calls what an Accessibility client or
	@# performClick reaches. It also has the window find no screen, and asserts
	@# the queue answers rather than wedges.
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/shell-window-check \
		apps/apple/Cupertino/ShellConsent.swift \
		apps/apple/Cupertino/NoticeStyle.swift \
		apps/apple/Cupertino/ShellServer.swift \
		apps/apple/Cupertino/ShellInput.swift \
		apps/apple/Cupertino/ShellPromptQueue.swift \
		apps/apple/Cupertino/InProcessRPC.swift \
		apps/apple/Cupertino/InProcessCalls.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/AppInfo.swift \
		apps/apple/Cupertino/InstallLocation.swift \
		apps/apple/Cupertino/CallCapture.swift \
		apps/apple/Cupertino/ShellRunner.swift \
		apps/apple/Cupertino/ShellSeal.swift \
		apps/apple/Cupertino/ShellPane.swift \
		apps/apple/Cupertino/ShellPolicy.swift \
		apps/apple/Cupertino/ShellRecord.swift \
		apps/apple/Cupertino/AuditChain.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/BridgeProtocol.swift \
		apps/apple/Cupertino/ChildTermination.swift scripts/shell-window-check.swift
	@apps/apple/.build/shell-window-check

dispatch-check: ## Assert each in-process surface is served by ITS OWN server
	@# The gate neither screen-check nor sound-check can be: both drive one
	@# server directly, and this bug lives in the code that CHOOSES the server.
	@# It shipped — SurfaceCatalog handed every swift-runtime surface to
	@# ScreenServer, so the Sound pane's Capabilities card listed
	@# apple_screen_list_targets and the screen resources, while both server
	@# checks went on passing because both servers were fine.
	@#
	@# Drives InProcessServers.handle, now the only copy of that choice, with
	@# the write flag and the gates as VALUES — so every combination is pinned
	@# without touching a preference, exactly as sound-check does.
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/dispatch-check \
		apps/apple/Cupertino/InProcessRPC.swift \
		apps/apple/Cupertino/InProcessServers.swift \
		apps/apple/Cupertino/InProcessCalls.swift \
		apps/apple/Cupertino/ScreenServer.swift \
		apps/apple/Cupertino/ScreenCapture.swift \
		apps/apple/Cupertino/ShellServer.swift \
		apps/apple/Cupertino/ShellRunner.swift \
		apps/apple/Cupertino/ShellSeal.swift \
		apps/apple/Cupertino/ShellPolicy.swift \
		apps/apple/Cupertino/ShellRecord.swift \
		apps/apple/Cupertino/AuditChain.swift \
		apps/apple/Cupertino/SoundServer.swift \
		apps/apple/Cupertino/SoundCapture.swift \
		apps/apple/Cupertino/SoundDevices.swift \
		apps/apple/Cupertino/DesktopServer.swift \
		apps/apple/Cupertino/AppChannel.swift \
		apps/apple/Cupertino/MailComposerText.swift \
		apps/apple/Cupertino/MailComposer.swift \
		apps/apple/Cupertino/SimulatorServer.swift \
		apps/apple/Cupertino/SimulatorGeometry.swift \
		apps/apple/Cupertino/AccessibilityDriver.swift \
		apps/apple/Cupertino/ShellInput.swift \
		apps/apple/Cupertino/DriveActivity.swift \
		apps/apple/Cupertino/DrivingPolicy.swift \
		apps/apple/Cupertino/BackgroundTyping.swift \
		apps/apple/Cupertino/NoticeStyle.swift \
		apps/apple/Cupertino/NoticeSounds.swift \
		apps/apple/Cupertino/DrivingSession.swift \
		apps/apple/Cupertino/VisibleTools.swift \
		apps/apple/Cupertino/DrivingOverlay.swift \
		apps/apple/Cupertino/Permissions.swift \
		apps/apple/Cupertino/SafariCaptures.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/AppInfo.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/InstallLocation.swift \
		apps/apple/Cupertino/BridgeProtocol.swift scripts/dispatch-check.swift
	@apps/apple/.build/dispatch-check

unit: ## Assert what a recorded call carries and that the audit chain holds, with no app
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/unit-check \
		apps/apple/Cupertino/CallCapture.swift \
		apps/apple/Cupertino/AuditChain.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/BridgeProtocol.swift \
		apps/apple/Cupertino/SafariCaptures.swift \
		apps/apple/Cupertino/VisibleTools.swift \
		apps/apple/Cupertino/DrivingPolicy.swift \
		apps/apple/Cupertino/BackgroundTyping.swift \
		apps/apple/Cupertino/ShellPolicy.swift \
		apps/apple/Cupertino/NoticeStyle.swift \
		apps/apple/Cupertino/ServerResolution.swift \
		apps/apple/Cupertino/ServerLocator.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/ClientFacade.swift \
		apps/apple/Cupertino/McpFrame.swift \
		apps/apple/Cupertino/DeferredSpawn.swift \
		apps/apple/Cupertino/HandshakeCache.swift \
		apps/apple/Cupertino/HTTPGate.swift \
		apps/apple/Cupertino/HTTPWire.swift \
		apps/apple/Cupertino/HTTPSessionRouter.swift \
		apps/apple/Cupertino/HTTPTokens.swift \
		apps/apple/Cupertino/ChildTermination.swift scripts/unit-check.swift
	@apps/apple/.build/unit-check

store-lane-check: ## Assert the store lane's Core Data opener refuses a mismatched store and writes history, with no app
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/store-lane-check \
		apps/apple/Cupertino/StoreLane/*.swift scripts/store-lane-check.swift \
		scripts/store-lane-check-maps.swift
	@apps/apple/.build/store-lane-check

chat-check: ## Assert the chat pane's tool budget and schema subset, with no app and no model
	@# The one file with no dependencies is the one holding every decision the
	@# Chat pane makes before it can talk to anything: what fits in the context
	@# window, in what order, and which schemas can be expressed at all. All of
	@# it is arithmetic and all of it is silent when wrong.
	@#
	@# It runs on a machine with no Apple Intelligence, which is every CI
	@# machine — which is why the half that needs FoundationModels lives in
	@# ChatModelTool.swift and deliberately makes no decisions.
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/chat-check \
		apps/apple/Cupertino/ChatTools.swift scripts/chat-check.swift
	@apps/apple/.build/chat-check

chat-check-real: servers chat-check ## Prove every SHIPPED tool schema converts, and print what fits
	@# The drift gate. chat-check asserts the rule against schemas written by
	@# hand; this is the half that notices when somebody adds a zod construct
	@# nobody has seen. It is what would have caught contacts' .nullable() —
	@# anyOf: [T, null] — the day it landed rather than in the pane.
	@#
	@# It also prints the fit table, because a new tool or a longer description
	@# silently pushes another tool out of the budget and that belongs in CI
	@# output rather than in a bug report.
	@apps/apple/.build/chat-check $(wildcard packages/*/dist/cli.js)

host-check: ## Drive the host's socket, handshake and teardown, with no app
	@# The gate `ServerHost` never had. It binds a real socket under /tmp, drives
	@# the handshake's refusals on real session threads, removes the socket to
	@# make the eviction watchdog fire, and times `stop()`.
	@#
	@# BridgeProtocol.swift is compiled from a COPY whose one home-directory
	@# lookup reads HostCheckHome.url instead: the real one ignores $$HOME, so
	@# the shipped file would bind the installed Cupertino's socket and lock.
	@# The check refuses to start if the path it got is not the scratch one.
	@#
	@# ScreenServer.swift and ScreenCapture.swift are left out on purpose: the
	@# check defines a stand-in ScreenServer with a call slow enough to cancel,
	@# so the shared in-process loop can be driven without a hook in the app.
	@# screen-check and dispatch-check compile the real one.
	@#
	@# The HTTP listener is driven too, on scratch ports the system hands out
	@# (bound to 0 and read back, so two worktrees can run this at once; the
	@# check refuses 8830 and 8831) with its tokens held
	@# in memory, so it never meets an installed copy's port or the Keychain.
	@# HOST_CHECK_SOURCES is where its one-listener source check reads.
	@mkdir -p apps/apple/.build
	@sed 's/FileManager\.default\.homeDirectoryForCurrentUser/HostCheckHome.url/' \
		apps/apple/Cupertino/BridgeProtocol.swift > apps/apple/.build/host-check-BridgeProtocol.swift
	@swiftc -O -o apps/apple/.build/host-check \
		apps/apple/Cupertino/ServerHost.swift \
		apps/apple/Cupertino/ChildTermination.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/Sessions.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/AppInfo.swift \
		apps/apple/Cupertino/InstallLocation.swift \
		apps/apple/Cupertino/Trial.swift \
		apps/apple/Cupertino/License.swift \
		apps/apple/Cupertino/LicenseStore.swift \
		apps/apple/Cupertino/Revocations.swift \
		apps/apple/Cupertino/RequestObserver.swift \
		apps/apple/Cupertino/McpFrame.swift \
		apps/apple/Cupertino/DeferredSpawn.swift \
		apps/apple/Cupertino/HandshakeCache.swift \
		apps/apple/Cupertino/HTTPGate.swift \
		apps/apple/Cupertino/HTTPWire.swift \
		apps/apple/Cupertino/HTTPListener.swift \
		apps/apple/Cupertino/HTTPPort.swift \
		apps/apple/Cupertino/HTTPSessionRouter.swift \
		apps/apple/Cupertino/HTTPTokens.swift \
		apps/apple/Cupertino/CallCapture.swift \
		apps/apple/Cupertino/SafariCaptures.swift \
		apps/apple/Cupertino/InProcessRPC.swift \
		apps/apple/Cupertino/InProcessServers.swift \
		apps/apple/Cupertino/InProcessCalls.swift \
		apps/apple/Cupertino/SoundServer.swift \
		apps/apple/Cupertino/SoundCapture.swift \
		apps/apple/Cupertino/SoundDevices.swift \
		apps/apple/Cupertino/DesktopServer.swift \
		apps/apple/Cupertino/AppChannel.swift \
		apps/apple/Cupertino/MailComposerText.swift \
		apps/apple/Cupertino/MailComposer.swift \
		apps/apple/Cupertino/SimulatorServer.swift \
		apps/apple/Cupertino/SimulatorGeometry.swift \
		apps/apple/Cupertino/AccessibilityDriver.swift \
		apps/apple/Cupertino/ShellInput.swift \
		apps/apple/Cupertino/DriveActivity.swift \
		apps/apple/Cupertino/DrivingPolicy.swift \
		apps/apple/Cupertino/BackgroundTyping.swift \
		apps/apple/Cupertino/NoticeStyle.swift \
		apps/apple/Cupertino/NoticeSounds.swift \
		apps/apple/Cupertino/DrivingSession.swift \
		apps/apple/Cupertino/VisibleTools.swift \
		apps/apple/Cupertino/DrivingOverlay.swift \
		apps/apple/Cupertino/Permissions.swift \
		apps/apple/Cupertino/ServerLocator.swift \
		apps/apple/Cupertino/ServerResolution.swift \
		apps/apple/Cupertino/ShellServer.swift \
		apps/apple/Cupertino/ShellRunner.swift \
		apps/apple/Cupertino/ShellSeal.swift \
		apps/apple/Cupertino/ShellPolicy.swift \
		apps/apple/Cupertino/ShellRecord.swift \
		apps/apple/Cupertino/AuditChain.swift \
		apps/apple/Cupertino/ClientFacade.swift \
		apps/apple/Cupertino/StoreLane/*.swift \
		apps/apple/.build/host-check-BridgeProtocol.swift scripts/host-check.swift
	@# The deferred-spawn cases start a stub MCP server under node, so node is a
	@# requirement here rather than a skip: a check that quietly passed without
	@# it would pass on exactly the machines that never ran it.
	@command -v node >/dev/null 2>&1 || { echo "  FAIL host-check needs node on PATH, for scripts/fixtures/stub-mcp-server.mjs" >&2; exit 1; }
	@HOST_CHECK_NODE="$$(command -v node)" HOST_CHECK_STUB="$(CURDIR)/scripts/fixtures/stub-mcp-server.mjs" \
		HOST_CHECK_SOURCES="$(CURDIR)/apps/apple/Cupertino" \
		apps/apple/.build/host-check

handshake-check: ## Prove cached handshake answers do not depend on what the cache key leaves out
	@# Spawns the nine real node servers (packages/*/dist/cli.js) under the
	@# app's default environment, in variants that differ only in what
	@# HandshakeCache's key leaves out (ids, call order, progress tokens, key
	@# order), and fails on any answer that differs. Build them first, as
	@# `smoke` needs them: this target does not build, so a stale dist/ is
	@# exactly what it would check. HANDSHAKE_SERVERS_DIR=$(STAGED)/servers
	@# checks the bundled servers `make servers` stages instead.
	@if [ -z "$$HANDSHAKE_SERVERS_DIR" ] && [ ! -f packages/mail/dist/cli.js ]; then \
		echo "  FAIL handshake-check: packages/mail/dist/cli.js is missing (run pnpm -r build first)" >&2; \
		exit 1; \
	fi
	@command -v node >/dev/null 2>&1 || { echo "  FAIL handshake-check needs node on PATH" >&2; exit 1; }
	@node scripts/handshake-equivalence.mjs

audit-log-check: ## Assert a write the audit log cannot make leaves the chain intact, not broken
	@# `BridgeProtocol` is STUBBED by the check rather than compiled in, and that
	@# is what keeps this off the real log: every path the audit log uses is
	@# derived from `homeDirectoryForCurrentUser`, which ignores $$HOME, so
	@# setting HOME here looked isolated and wrote to — and cleared — the log of
	@# whoever ran it.
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/audit-log-check \
		apps/apple/Cupertino/AuditLog.swift \
		apps/apple/Cupertino/AuditChain.swift \
		apps/apple/Cupertino/AuditSigning.swift \
		apps/apple/Cupertino/CallCapture.swift \
		apps/apple/Cupertino/LogStore.swift \
		apps/apple/Cupertino/AppInfo.swift \
		apps/apple/Cupertino/InstallLocation.swift \
		apps/apple/Cupertino/SafariCaptures.swift scripts/audit-log-check.swift
	@apps/apple/.build/audit-log-check

bridge-protocol-check: ## Fail if the two hand-copied BridgeProtocol.swift files have drifted
	@# The file's own header says it is copied rather than shared and that a
	@# change must land in both places. Nothing asserted that, and the two had
	@# drifted: the app's copy gained `nonisolated` markers the bridge's lacked.
	@cmp -s apps/apple/Cupertino/BridgeProtocol.swift apps/apple/CupertinoBridge/BridgeProtocol.swift \
		&& echo "  ok    BridgeProtocol.swift is identical in the app and the bridge" \
		|| { echo "  FAIL  apps/apple/Cupertino/BridgeProtocol.swift and apps/apple/CupertinoBridge/BridgeProtocol.swift differ" >&2; \
		     diff apps/apple/Cupertino/BridgeProtocol.swift apps/apple/CupertinoBridge/BridgeProtocol.swift >&2 || true; exit 1; }

audit-check: ## Prove an export signature survives a round trip, with no app and no Keychain
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/audit-check \
		apps/apple/Cupertino/AuditSigning.swift \
		scripts/audit-check.swift
	@apps/apple/.build/audit-check

license-check: ## Assert the app's licence check reads a key however it was pasted
	@mkdir -p apps/apple/.build
	@swiftc -O -o apps/apple/.build/license-check \
		apps/apple/Cupertino/License.swift \
		apps/apple/Cupertino/Revocations.swift \
		scripts/license-check.swift
	@apps/apple/.build/license-check

# swift-mcp-kit's MCPKitWiring, at the version Package.resolved pins, for the checks that
# compile app files with swiftc: the file I/O, its modes and the Codex TOML splice are the
# kit's, and Cupertino's merge rules sit on top of them. Built with testing enabled, so a check
# can read the splice's spans and hook the swap (`@testable import`). Resolved into .build,
# where `make app` resolves too, so the path is known and CI fetches the pinned version.
KIT_RESOLVED = apps/apple/Cupertino.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
KIT_PACKAGES = apps/apple/.build/SourcePackages
# One folder per compiler: a module built by one Swift cannot be imported by another, so an
# Xcode update builds a fresh one rather than failing until somebody cleans.
KIT_SWIFT := $(shell xcrun swiftc --version 2>&1 | head -1 | tr -dc 'a-zA-Z0-9.')
KIT_MODULE = apps/apple/.build/kit-module/$(KIT_SWIFT)
KIT_LIBRARY = $(KIT_MODULE)/libMCPKitWiring.a

# The library is the target because it is written last: an interrupted build leaves no target
# behind to look current, and a failed one removes what it wrote.
$(KIT_LIBRARY): $(KIT_RESOLVED)
	@rm -rf $(KIT_MODULE) && mkdir -p $(KIT_MODULE)
	@xcodebuild -resolvePackageDependencies -project apps/apple/Cupertino.xcodeproj \
		-scheme Cupertino -clonedSourcePackagesDirPath $(KIT_PACKAGES) \
		> $(KIT_MODULE)/resolve.log 2>&1 || { cat $(KIT_MODULE)/resolve.log; rm -rf $(KIT_MODULE); exit 1; }
	@swiftc -O -enable-testing -swift-version 6 -parse-as-library -module-name MCPKitWiring \
		-emit-module -emit-module-path $(KIT_MODULE)/MCPKitWiring.swiftmodule \
		-emit-library -static -o $(KIT_LIBRARY) \
		$(KIT_PACKAGES)/checkouts/swift-mcp-kit/Sources/MCPKitWiring/*.swift \
		|| { rm -rf $(KIT_MODULE); exit 1; }

kit-wiring-module: $(KIT_LIBRARY) ## Build the pinned kit's MCPKitWiring for the swiftc checks

wiring-check: $(KIT_LIBRARY) ## Assert the config merge leaves other people's files alone
	@# ClientWiring.swift is compiled too, against the stand-ins in
	@# wiring-check-app.swift: its client paths hang off a scratch home and its
	@# tokens are held in memory, so the check never meets a real client config,
	@# a preference, a login item or the Keychain.
	@mkdir -p apps/apple/.build
	@swiftc -O -I $(KIT_MODULE) -L $(KIT_MODULE) -lMCPKitWiring -o apps/apple/.build/wiring-check \
		apps/apple/Cupertino/ClientWiringMerge.swift \
		apps/apple/Cupertino/ClientAllowlist.swift \
		apps/apple/Cupertino/ClientWiring.swift \
		apps/apple/Cupertino/Surfaces.swift \
		apps/apple/Cupertino/HTTPTokens.swift \
		apps/apple/Cupertino/HTTPPort.swift \
		scripts/wiring-check-app.swift \
		scripts/wiring-check-http.swift \
		scripts/wiring-check.swift
	@apps/apple/.build/wiring-check

wiring-check-real: wiring-check ## Prove the merge against the real client configs (read-only)
	@apps/apple/.build/wiring-check \
		"$(HOME)/.claude.json" \
		"$(HOME)/Library/Application Support/Claude/claude_desktop_config.json" \
		"$(HOME)/.cursor/mcp.json" \
		"$(HOME)/.lmstudio/mcp.json" \
		"$(HOME)/.codeium/windsurf/mcp_config.json" \
		"$(HOME)/Library/Application Support/Code/User/mcp.json" \
		"$(HOME)/.codex/config.toml" \
		"$(HOME)/.gemini/config/mcp_config.json"

audit: app ## Assert the built app cannot reach the network
	@scripts/audit-network.sh "$(APP)"

# Run this after a refund, then commit the diff. It is a source change like any
# other, deliberately: the app cannot consult a list at run time — it makes no
# network connections at all — so revocation is something a BUILD carries. A
# refunded key keeps working until the next release and then stops, which is
# what EULA §4(a) tells the buyer.
revocations: ## Rewrite the baked-in revocation list from D1
	@node scripts/generate-revocations.mjs

# The workspace packages the server bundles inline. NOT an optimisation, and not
# something a previous command can be assumed to have done: `@mgcrea/mcp-apple-core`
# resolves through its package.json `exports` to `./dist/index.js`, so an unbuilt
# core is not a missing file to rolldown — it is an unresolvable specifier, which
# rolldown externalises with a warning and a zero exit. The bare import then lands
# in a bundle that has no node_modules to satisfy it.
#
# That is exactly how 1.0.0, 1.1.0 and 1.2.0 all shipped seven servers that died
# on their first line: the release job installs and goes straight to the app,
# never building the workspace, so core's `dist/` was never there. It passed
# locally only because a previous `make build` had left one behind.
#
# `./packages/**` rather than `-r`: the website is a workspace member too, and
# building it here would drag in LFS-tracked images for no reason.
server-deps: ## Build the workspace packages the server bundles inline
	@pnpm --filter "./packages/**" build

servers: server-deps ## Bundle the MCP servers self-contained (no node_modules at runtime)
	@pnpm exec tsdown --config apps/apple/tsdown.servers.config.ts -l warn
	@for s in $(NODE_SURFACES); do \
		python3 -c "import json;src=json.load(open('packages/$$s/package.json'));json.dump({'name':src['name'],'version':src['version'],'type':'module','private':True},open('$(STAGED)/servers/$$s/package.json','w'),indent=2)"; \
	done
	@echo "  staged $$(find $(STAGED)/servers -name '*.js' | wc -l | tr -d ' ') server files"
	@# Static half only: `make servers` has no reason to depend on `make node`,
	@# and the import check is what would have caught all three broken releases.
	@# The smoke test runs in `bundle`, against the artifact that actually ships.
	@scripts/verify-servers.sh $(STAGED) --static-only

verify-extension: ## Assert the built artifact's Safari extension is shippable
	@scripts/verify-extension.sh "$(or $(APP_PATH),$(RELEASE_APP))"

verify-servers: ## Assert a built artifact's servers resolve and start
	@scripts/verify-servers.sh $(or $(APP_PATH),$(RELEASE_APP))

# Vendored rather than resolved through SPM. Sparkle ships its SPM product as a
# binaryTarget that points at this same zip, so the bytes are identical either
# way — but a plain `xcodebuild` can consume a framework on disk without a
# package graph, which keeps `make app` working the way `make node` already does
# and leaves one pinned-and-checksummed download rather than two mechanisms.
sparkle: ## Download and stage the pinned Sparkle.framework
	@mkdir -p apps/apple/.build/sparkle-cache $(SPARKLE_VENDOR)
	@zip="apps/apple/.build/sparkle-cache/Sparkle-$(SPARKLE_VERSION).zip"; \
	[ -f "$$zip" ] || curl -fsSL -o "$$zip" \
		"https://github.com/sparkle-project/Sparkle/releases/download/$(SPARKLE_VERSION)/Sparkle-for-Swift-Package-Manager.zip"; \
	echo "$(SPARKLE_SHA256)  $$zip" | shasum -a 256 -c - >/dev/null \
		|| { echo "  Sparkle checksum mismatch — refusing to build against it"; rm -f "$$zip"; exit 1; }; \
	rm -rf apps/apple/.build/sparkle-cache/unpacked; \
	unzip -qo "$$zip" -d apps/apple/.build/sparkle-cache/unpacked
	@rm -rf $(SPARKLE_FRAMEWORK)
	@ditto apps/apple/.build/sparkle-cache/unpacked/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework \
		$(SPARKLE_FRAMEWORK)
	@mkdir -p $(SPARKLE_TOOLS)
	@ditto apps/apple/.build/sparkle-cache/unpacked/bin $(SPARKLE_TOOLS)
	@# Sandbox-only, and this app is not sandboxed. Stripped here rather than at
	@# bundle time so a Debug build audits identically to a Release one — each is
	@# another Mach-O that scripts/audit-network.sh would otherwise have to pardon.
	@rm -rf $(SPARKLE_FRAMEWORK)/Versions/B/XPCServices
	@echo "  Sparkle $(SPARKLE_VERSION) staged: $(SPARKLE_FRAMEWORK)"

# The runtime ends up holding Full Disk Access, so it is not built from whatever
# a cache or a mirror happened to return. The sums file is fetched over https
# from the same host as the tarballs, so on its own it defends against a
# truncated or substituted download and a stale cache, not a compromised
# nodejs.org. A tarball that fails is deleted together with the sums file, so
# the next run fetches both again rather than failing forever on the same bytes
# — an interrupted curl can leave a TRUNCATED sums file that `[ -f ]` accepts,
# and `shasum -c` then reads no line for the tarball and correctly fails closed.
NODE_SUMS := apps/apple/.build/node-cache/SHASUMS256-v$(NODE_VERSION).txt

# NODE_PINS is the half that does: the digest of each tarball, committed here the
# way SPARKLE_SHA256 is, so a nodejs.org serving a different tarball AND a
# matching sums file still fails. One entry per `<version>-<arch>`; bumping
# NODE_VERSION means adding its lines (the digests are in that release's
# SHASUMS256.txt), and a version or arch with no line fails rather than going
# unpinned. A tarball that fails its pin is deleted, the sums file kept.
NODE_PINS ?= \
	24.20.0-arm64:40e5607e5ecb3db9192723776da2d75d966260fc74a7a9e731c1bd67dda96bc8 \
	24.20.0-x64:9e5b2644cf107befb6aefca676b96d3296bc10138096f022ed378d6233ed81f4

node: ## Download, verify and lipo the embedded node runtime
	@mkdir -p $(STAGED) apps/apple/.build/node-cache
	@[ -f "$(NODE_SUMS)" ] || curl -fsSL -o "$(NODE_SUMS)" \
		"https://nodejs.org/dist/v$(NODE_VERSION)/SHASUMS256.txt"
	@for arch in $(NODE_ARCHS); do \
		name="node-v$(NODE_VERSION)-darwin-$$arch.tar.gz"; \
		tar="apps/apple/.build/node-cache/$$name"; \
		[ -f "$$tar" ] || curl -fsSL -o "$$tar" "https://nodejs.org/dist/v$(NODE_VERSION)/$$name"; \
		grep " $$name$$" "$(NODE_SUMS)" | sed "s|  .*|  $$tar|" | shasum -a 256 -c - >/dev/null \
			|| { echo "  !! $$name does not match SHASUMS256.txt for v$(NODE_VERSION); deleted both, run 'make node' again" >&2; \
			     rm -f "$$tar" "$(NODE_SUMS)"; exit 1; }; \
		pin=$$(printf '%s\n' $(NODE_PINS) | sed -n "s/^$(NODE_VERSION)-$$arch://p"); \
		[ -n "$$pin" ] \
			|| { echo "  !! no pinned digest for node v$(NODE_VERSION) $$arch; add it to NODE_PINS" >&2; exit 1; }; \
		[ "$$(shasum -a 256 "$$tar" | cut -d' ' -f1)" = "$$pin" ] \
			|| { echo "  !! $$name does not match its pinned digest; deleted it, run 'make node' again" >&2; \
			     rm -f "$$tar"; exit 1; }; \
		echo "  $$name verified"; \
		tar -xzf "$$tar" -C apps/apple/.build/node-cache \
			"node-v$(NODE_VERSION)-darwin-$$arch/bin/node"; \
	done
	@slices=""; for arch in $(NODE_ARCHS); do \
		slices="$$slices apps/apple/.build/node-cache/node-v$(NODE_VERSION)-darwin-$$arch/bin/node"; done; \
		lipo -create $$slices -output $(STAGED)/node
	@lipo -info $(STAGED)/node | sed 's/^/  /'

RELEASE_APP := apps/apple/.build/Build/Products/Release/Cupertino.app
RELEASE_SPARKLE := $(RELEASE_APP)/Contents/Frameworks/Sparkle.framework
# Signed at the .appex, never at its inner Mach-O — the same rule as the
# framework above. `bundle` builds with CODE_SIGNING_ALLOWED=NO, so Xcode's
# CodeSignOnCopy never fires in the release path and this line is the only thing
# that signs it. Without it the appex ships unsigned, `codesign --verify --deep`
# fails, and notarization refuses the archive.
RELEASE_EXTENSION := $(RELEASE_APP)/Contents/PlugIns/CupertinoSafariExtension.appex
TEAM_ID     := 75QE9PRT3V

# The Developer ID provisioning profile `sign` embeds, which authorises the
# keychain access group Shell's seal key lives in. Required: see
# scripts/release-entitlements.sh for why, and docs/distribution.md for where
# it comes from. CI decodes it from DEVELOPER_ID_PROVISIONING_PROFILE_BASE64.
PROVISIONING_PROFILE ?=
RELEASE_BUNDLE_ID    := io.mgcrea.cupertino
RELEASE_ENTITLEMENTS := apps/apple/.build/Cupertino-release.entitlements

# `sign` below is what gives the Release bundle its Developer ID signature, so
# letting xcodebuild sign first is redundant — and on a CI runner it is fatal:
# automatic signing demands a "Mac Development" certificate for the team, which
# a release machine has no reason to hold. It passes on a developer Mac only
# because an Apple Development certificate happens to be in the keychain, so the
# break shows up for the first time in CI. Debug keeps automatic signing, which
# the TCC identity of a locally installed build depends on.
bundle: servers node ## Build, stage and sign a Release Cupertino.app
	@# The profile first, so a release without one fails now rather than after
	@# the build. `sign` checks it again against the identity it signs with.
	@scripts/release-entitlements.sh "$(PROVISIONING_PROFILE)" $(TEAM_ID) $(RELEASE_BUNDLE_ID) \
		apps/apple/Cupertino.entitlements $(RELEASE_ENTITLEMENTS)
	@$(MAKE) --no-print-directory app CONFIG=Release \
		XCARGS="$(XCARGS) CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO"
	@rm -rf "$(RELEASE_APP)/Contents/Resources/servers" "$(RELEASE_APP)/Contents/Resources/node"
	@ditto "$(STAGED)/servers" "$(RELEASE_APP)/Contents/Resources/servers"
	@ditto "$(STAGED)/node" "$(RELEASE_APP)/Contents/Resources/node"
	@install -m 644 apps/apple/EULA "$(RELEASE_APP)/Contents/Resources/EULA.txt"
	@# Before signing, not after: a signature over a bundle whose servers cannot
	@# start is precisely what shipped three times, and it is worth nothing. The
	@# smoke test runs here because this is the first point at which the servers
	@# and the runtime they will actually be spawned under sit side by side.
	@scripts/verify-servers.sh "$(RELEASE_APP)"
	@$(MAKE) --no-print-directory sign
	@scripts/verify-extension.sh "$(RELEASE_APP)"
	@# Unregister the build product from LaunchServices.
	@#
	@# It carries the same extension identifier as the installed copy, and Safari
	@# lists extensions per INSTALLATION rather than per identifier — so a local
	@# release build puts a second, identical "Cupertino" in Settings > Extensions
	@# with no way to tell which is live. `pluginkit` does dedupe by identifier,
	@# which is why it reports one while Safari shows two; that disagreement cost
	@# an hour of looking at the wrong tool.
	@#
	@# The installed copy is the one that should be discoverable. This is a build
	@# artifact, and nothing launches it from here.
	@/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
		-u "$(abspath $(RELEASE_APP))" 2>/dev/null || true

# Inner-out, and never in the other order: signing the bundle first and then
# touching anything inside it invalidates the outer signature.
#
# Sparkle needs the same treatment one level down: `Updater.app` and `Autoupdate`
# are separate signable units that codesign does not reach by being pointed at
# the framework, and sealing the framework before them invalidates that seal the
# moment they are touched. Signed at `Sparkle.framework`, never at `Versions/B` —
# codesign understands versioned bundles, and signing the version directory
# leaves the outer symlink structure unsealed.
#
# --deep is not an option here and never was: it re-signs nested code with the
# OUTER identity and options and drops nested designated requirements, which is
# precisely what this enumeration exists to avoid. Apple documents it as
# unsuitable for signing. `codesign --verify --deep` below is a different verb.
sign: ## Sign the Release bundle (Developer ID if present, else Apple Development)
	@# `set -e`: the codesign calls below are one shell line joined by `;`, so
	@# without it a failed signature on Sparkle, node, the bridge or the
	@# extension was hidden whenever the app's own, the last command, succeeded.
	@#
	@# The profile is checked after the identity is known and before anything is
	@# signed: a profile that does not name that certificate is a bundle AMFI
	@# kills at launch, and a missing one is a release that can never seal.
	@set -e; \
	id=$$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $$2; exit}'); \
	if [ -z "$$id" ]; then \
		id=$$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $$2; exit}'); \
		echo "  !! no Developer ID Application certificate — signing with Apple Development."; \
		echo "     This build will NOT notarize and will not run on another Mac."; \
	fi; \
	scripts/release-entitlements.sh "$(PROVISIONING_PROFILE)" $(TEAM_ID) $(RELEASE_BUNDLE_ID) \
		apps/apple/Cupertino.entitlements $(RELEASE_ENTITLEMENTS) "$$id"; \
	codesign --force --options runtime --timestamp --sign "$$id" \
		"$(RELEASE_SPARKLE)/Versions/B/Updater.app"; \
	codesign --force --options runtime --timestamp --sign "$$id" \
		"$(RELEASE_SPARKLE)/Versions/B/Autoupdate"; \
	codesign --force --options runtime --timestamp --sign "$$id" \
		"$(RELEASE_SPARKLE)"; \
	codesign --force --options runtime --timestamp --sign "$$id" \
		--entitlements apps/apple/node.entitlements "$(RELEASE_APP)/Contents/Resources/node"; \
	codesign --force --options runtime --timestamp --sign "$$id" \
		"$(RELEASE_APP)/Contents/Helpers/cupertino-bridge"; \
	codesign --force --options runtime --timestamp --sign "$$id" \
		--entitlements apps/apple/SafariExtension.entitlements "$(RELEASE_EXTENSION)"; \
	cp "$(PROVISIONING_PROFILE)" "$(RELEASE_APP)/Contents/embedded.provisionprofile"; \
	codesign --force --options runtime --timestamp --sign "$$id" \
		--entitlements $(RELEASE_ENTITLEMENTS) "$(RELEASE_APP)"
	@# Captured rather than piped: through `| sed` the line's status was sed's,
	@# and a bundle that failed verification passed this target.
	@out=$$(codesign --verify --deep --strict --verbose=1 "$(RELEASE_APP)" 2>&1); status=$$?; \
	printf '%s\n' "$$out" | sed 's/^/  /'; exit $$status
	@# The hardened runtime is on and nothing disables library validation, so a
	@# Sparkle signed by another team fails at dlopen — at launch, on a user's
	@# Mac, long after this. Assert the team here, where the message is readable.
	@codesign -dv --verbose=2 "$(RELEASE_SPARKLE)" 2>&1 | grep -q 'TeamIdentifier=$(TEAM_ID)' \
		|| { echo "  Sparkle is not signed by $(TEAM_ID) — library validation will reject it"; exit 1; }
	@# What the seal key needs, read back from the signature rather than trusted
	@# from the file it was signed with.
	@group=$$(/usr/libexec/PlistBuddy -c 'Print :keychain-access-groups:0' $(RELEASE_ENTITLEMENTS)); \
	codesign -d --entitlements - --xml "$(RELEASE_APP)" 2>/dev/null | grep -q "<string>$$group</string>" \
		&& test -f "$(RELEASE_APP)/Contents/embedded.provisionprofile" \
		|| { echo "  the signed app does not carry keychain access group $$group and its profile"; exit 1; }
	@echo "  size: $$(du -sh "$(RELEASE_APP)" | cut -f1)"

# Run once, ever. The private key goes into the login keychain and the public
# key into apps/apple/Cupertino-Info.plist, where it is committed.
#
# That private key is the most dangerous secret this project has: together with
# the Developer ID certificate it is enough to hand every user a new version of
# an app that holds Full Disk Access, with one click and no further question.
# It belongs in the keychain and in one repository secret, never in an org-wide
# one and never anywhere a pull_request workflow can read it. See
# docs/succession.md.
sparkle-keys: sparkle ## Generate the EdDSA update-signing keypair (once, ever)
	@$(SPARKLE_TOOLS)/generate_keys
	@echo ""
	@echo "  Then run 'make sparkle-key-shred' — an exported key left in the working"
	@echo "  tree is one 'git add -A' from being committed."
	@echo ""
	@echo "  Put the public key above into apps/apple/Cupertino-Info.plist (SUPublicEDKey),"
	@echo "  and export the private key for CI with:"
	@echo ""
	@echo "    $(SPARKLE_TOOLS)/generate_keys -x sparkle_key.pem   # -x EXPORTS; without it you get a NEW key"
	@echo "    gh secret set SPARKLE_ED_PRIVATE_KEY < sparkle_key.pem"
	@echo ""

# Not `rm -P`: that flag is BSD-only, and a Mac with Homebrew's coreutils ahead
# of /bin on PATH gets GNU rm, which errors on it. Chained after `gh secret set`
# with &&, that error leaves the private key sitting in the working tree — the
# one command whose whole job was to remove it, failing silently enough that the
# file is still there afterwards. Overwrite first, then unlink by absolute path.
sparkle-key-shred: ## Overwrite and remove an exported sparkle_key.pem
	@# One shell, not four: each @-line is its own process, so an early `exit 0`
	@# in the guard would still be followed by a `wc` against a file that is not
	@# there — the target failing precisely when it had nothing to do.
	@if [ ! -f sparkle_key.pem ]; then \
		echo "  no sparkle_key.pem here — nothing to shred"; \
	else \
		dd if=/dev/urandom of=sparkle_key.pem bs=$$(wc -c < sparkle_key.pem) count=1 \
			conv=notrunc 2>/dev/null; \
		/bin/rm -f sparkle_key.pem; \
		echo "  sparkle_key.pem overwritten and removed — the keychain copy is untouched"; \
	fi

# Signed against the STAPLED zip, which is why this is not folded into
# `notarize`: that target re-creates Cupertino.zip after stapling, so a signature
# made any earlier would be a valid EdDSA signature over an artifact that has no
# ticket — and every first launch would hit Gatekeeper with the signature saying
# nothing is wrong. Run after `notarize`, so the published .sha256 and the
# edSignature describe the same bytes.
appcast: ## Sign the release zip and write a one-item appcast
	@test -f apps/apple/.build/Cupertino.zip \
		|| { echo "no apps/apple/.build/Cupertino.zip — run 'make notarize' first" >&2; exit 1; }
	@test -x $(SPARKLE_TOOLS)/sign_update || $(MAKE) --no-print-directory sparkle
	@set -e; \
	: "# The key file is removed on EVERY exit path, not just the happy one."; \
	: "# With `set -e` above, a sign_update that fails aborts the recipe before"; \
	: "# any inline `rm -f` further down can run — which left the Ed25519 PRIVATE"; \
	: "# key sitting in .build/sparkle.key, 0600 but still on disk, for anything"; \
	: "# later in the job to pick up or archive. Found by testing the failure."; \
	trap 'rm -f apps/apple/.build/sparkle.key' EXIT INT TERM; \
	if [ -n "$$SPARKLE_ED_PRIVATE_KEY" ]; then \
		: "# CI. The key reaches sign_update through a file, never argv: a private"; \
		: "# key on a command line is readable by every process via ps."; \
		umask 077; printf '%s' "$$SPARKLE_ED_PRIVATE_KEY" > apps/apple/.build/sparkle.key; \
		sig=$$($(SPARKLE_TOOLS)/sign_update --ed-key-file apps/apple/.build/sparkle.key \
			apps/apple/.build/Cupertino.zip); \
		rm -f apps/apple/.build/sparkle.key; \
	else \
		: "# A developer's Mac, where generate_keys put the key in the keychain."; \
		: "# Same signature either way, so the feed can be produced and read"; \
		: "# locally without exporting the private key to do it."; \
		sig=$$($(SPARKLE_TOOLS)/sign_update apps/apple/.build/Cupertino.zip); \
	fi; \
	: "# sign_update printing nothing leaves the enclosure with no edSignature"; \
	: "# AND no length, in a feed that is still well-formed XML — which xmllint"; \
	: "# accepts and every installed updater then refuses. That failure appears"; \
	: "# nowhere in this pipeline; it appears on every installed copy, forever."; \
	: "# So the value must be exactly ONE base64 ed25519 signature. The test"; \
	: "# this replaces only asked that sed changed something, and sed works a"; \
	: "# line at a time: a stray second line passed through untouched and the"; \
	: "# whole multi-line string passed with it. sed -n with p prints matches"; \
	: "# only, the pattern pins the shape, and the line count refuses two."; \
	: "# The enclosure is then written from the validated value alone, never"; \
	: "# from the raw output, with the length measured off the zip itself."; \
	signature=$$(printf '%s\n' "$$sig" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p'); \
	printf '%s\n' "$$signature" | grep -Eq '^[A-Za-z0-9+/]{86}==$$' \
		&& [ "$$(printf '%s\n' "$$signature" | wc -l | tr -d ' ')" = 1 ] \
		|| { echo "  !! sign_update produced no single well-formed edSignature; not shipping a feed" >&2; exit 1; }; \
	length=$$(wc -c < apps/apple/.build/Cupertino.zip | tr -d ' '); \
	: "# Well-formed is not the same as right. A signature made with any other"; \
	: "# keypair passes every test above and is refused by every installed copy,"; \
	: "# so check it against the key the app will check it with: SUPublicEDKey,"; \
	: "# read out of the built app. See scripts/lib/update-signature.mjs."; \
	edkey=$$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' \
		"$(RELEASE_APP)/Contents/Info.plist"); \
	node scripts/verify-update-signature.mjs apps/apple/.build/Cupertino.zip "$$signature" "$$edkey"; \
	version=$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
		"$(RELEASE_APP)/Contents/Info.plist"); \
	build=$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' \
		"$(RELEASE_APP)/Contents/Info.plist"); \
	: "# Sparkle renders the description as HTML, so the section is RENDERED"; \
	: "# rather than sliced: handed raw markdown it showed every reader literal"; \
	: "# '###' headings and '- ' bullets in the update dialog."; \
	: "# The script carries the empty-section guard with the slicing it guards —"; \
	: "# an empty description is not cosmetic, it is the release notes a user"; \
	: "# reads before agreeing to replace an app that holds Full Disk Access, and"; \
	: "# a heading that did not match ('## [1.1]' against '## [1.1.0]') is exactly"; \
	: "# the quiet pass the audit script's own counters exist to stop. There is no"; \
	: "# fallback here on purpose: the failure has to stop the release."; \
	notes=$$(node scripts/changelog-notes.mjs "$$version" CHANGELOG.md) \
		|| { rm -f apps/apple/.build/sparkle.key; exit 1; }; \
	printf '%s\n' \
	'<?xml version="1.0" encoding="utf-8"?>' \
	'<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">' \
	'  <channel>' \
	'    <title>Cupertino</title>' \
	'    <link>https://cupertino.mgcrea.io/appcast.xml</link>' \
	'    <item>' \
	"      <title>Cupertino $$version</title>" \
	"      <pubDate>$$(date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>" \
	"      <sparkle:version>$$build</sparkle:version>" \
	"      <sparkle:shortVersionString>$$version</sparkle:shortVersionString>" \
	'      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>' \
	"      <description><![CDATA[$$notes]]></description>" \
	"      <enclosure url=\"https://github.com/mgcrea/cupertino/releases/download/app-v$$version/Cupertino.zip\"" \
	"        type=\"application/octet-stream\" sparkle:edSignature=\"$$signature\" length=\"$$length\"/>" \
	'    </item>' \
	'  </channel>' \
	'</rss>' \
	> apps/apple/.build/appcast.xml
	@xmllint --noout apps/apple/.build/appcast.xml \
		|| { echo "  !! appcast.xml is not well-formed; not shipping it" >&2; \
		     rm -f apps/apple/.build/appcast.xml; exit 1; }
	@echo "  appcast: apps/apple/.build/appcast.xml"

notarize: ## Submit the signed bundle to Apple and staple the ticket
	@test -n "$$AC_KEY_ID" || { echo "set AC_KEY_ID, AC_ISSUER_ID and AC_KEY_PATH first" >&2; exit 1; }
	@ditto -c -k --keepParent "$(RELEASE_APP)" apps/apple/.build/Cupertino.zip
	@xcrun notarytool submit apps/apple/.build/Cupertino.zip --wait \
		--key "$$AC_KEY_PATH" --key-id "$$AC_KEY_ID" --issuer "$$AC_ISSUER_ID"
	@xcrun stapler staple "$(RELEASE_APP)"
	@ditto -c -k --keepParent "$(RELEASE_APP)" apps/apple/.build/Cupertino.zip
	@echo "  stapled: apps/apple/.build/Cupertino.zip"

# The icon is generated, never hand-drawn: one mark, three renderings. The plate
# lives in the flags rather than the artwork so the .icon layers stay separable.
ICON_MARK   := design/cupertino-mark.svg
# '#' opens a comment in a Makefile, so the hexes are spelled through a variable.
HASH        := \#
ICON_SKY     = $(HASH)FFD08A,$(HASH)F2895C
ICON_RADIUS := 230
ICON_MENUBAR := design/cupertino-menubar.svg
ICON_MENUBAR_ACTIVE := design/cupertino-menubar-active.svg

surfaces: ## Regenerate every copy of the surface list from surfaces.json
	@node scripts/generate-surfaces.mjs

surfaces-check: ## Fail if any generated copy has drifted from surfaces.json
	@node scripts/generate-surfaces.mjs --check

# The app's What's New pane, from the same CHANGELOG.md the appcast is cut from.
# Release-day order matters: this runs AFTER the new section is written and
# dated, and the result is committed with it — otherwise the release build fails
# changelog-check on a file the release commit forgot.
#
# It also renders the website's per-release social cards. Those are baked on a
# Mac for the font, the same reason og-image.png is, so the check only proves
# each card was rendered from the SVG its release would compose today — which
# needs no font, and so runs on Linux CI too.
changelog: ## Regenerate the app's release notes and the site's release cards from CHANGELOG.md
	@node scripts/generate-changelog.mjs
	@pnpm -s -C apps/website cards

changelog-check: ## Fail if the app's release notes or release cards have drifted from CHANGELOG.md
	@node scripts/generate-changelog.mjs --check
	@pnpm -s -C apps/website cards --check

readme-check: ## Fail if README's Surfaces table has drifted from the tree
	@node scripts/readme-surfaces-check.mjs

demo-gif: ## Encode a screen recording into a README-sized GIF (REC=path/to.mov)
	@scripts/demo-gif.sh "$(REC)" $(if $(OUT),"$(OUT)",)

version: ## Propagate the root package.json version into every copy of it
	@node scripts/generate-version.mjs

version-check: ## Fail if any copy of the version has drifted from package.json
	@node scripts/generate-version.mjs --check

# ─── formatting ──────────────────────────────────────────────────────────────

# The Swift half. The JavaScript half stays where it already lives, in
# `pnpm format` / `pnpm format:check` -- this Makefile is the app's, and there is
# no combined target to hang these off.
#
# `xcrun swift-format`, not Homebrew's SwiftFormat: it ships inside the toolchain,
# so every machine that can build the app already has it. Config is the committed
# `.swift-format`, which swift-format finds by walking up from each file, so no
# `--configuration` belongs here or in CI.
#
# The paths are spelled out rather than pointing `-r` at `apps/apple`, and that is
# not tidiness: `.build/` lives under there and swift-format has no ignore file --
# only `// swift-format-ignore-file` comments in source -- so a recursive walk
# from the parent reformats build products. CupertinoBridge and scripts are easy
# to leave off this list, and leaving them off means they silently stop being
# formatted -- the Safari extension is one file and was missed on the first pass.
SWIFT_SRC := apps/apple/Cupertino apps/apple/CupertinoBridge apps/apple/CupertinoSafariExtension scripts

# swift-format's behaviour follows whichever Xcode is selected, so a toolchain
# bump can reformat the whole tree with no change to `.swift-format` and turn the
# gate red on code nobody edited. Assert it, so that day arrives as a sentence
# rather than a mystery diff.
#
# Asserted against `swift --version`, NOT `swift-format --version`. Xcode 27
# ships the formatter reporting its version as the literal string `main`, which
# no pin can ever match — measured on Xcode 27.0 (27A266a), Swift 6.4, a RELEASE
# build and not a beta, which is what this guard used to blame. The compiler
# reports properly, and it is the toolchain the formatter shipped inside that
# decides how it formats.
#
# A LIST, because CI and a developer's Mac are legitimately on different Xcodes:
# the macos-latest runner is Swift 6.3 while Xcode 27 is 6.4. Both format this
# tree identically — it was formatted under 6.3 and lints clean under 6.4 with
# --strict — so both are accepted, and a third, unverified toolchain still fires.
SWIFT_FORMAT_VERSIONS := 6.3 6.4

# The assertion is fatal in CI and before anything is rewritten. A local lint
# under an unlisted toolchain only warns: it changes no file, and CI still lints
# under a listed one. $(1) is `fail` or `warn`.
# A macro each recipe calls rather than a shared prerequisite, which make would
# run once per invocation with whichever mode reached it first.
swift_format_guard = v="$$(xcrun swift --version 2>/dev/null \
	| sed -n 's/.*Apple Swift version \([0-9][0-9.]*\).*/\1/p' | head -1)"; \
	ok=""; for w in $(SWIFT_FORMAT_VERSIONS); do \
	  case "$$v" in $$w|$$w.*) ok=1;; esac; \
	done; \
	if [ -z "$$ok" ]; then \
	  echo "Swift toolchain $${v:-unknown}, expected one of: $(SWIFT_FORMAT_VERSIONS) — the toolchain moved."; \
	  if [ -n "$$CI" ] || [ "$(1)" != warn ]; then \
	    echo "Reformat deliberately and add it to SWIFT_FORMAT_VERSIONS, or select a matching Xcode."; \
	    exit 1; \
	  fi; \
	  echo "Linting anyway. CI lints under $(SWIFT_FORMAT_VERSIONS) and may disagree."; \
	fi

swift-format-version:
	@$(call swift_format_guard,fail)

format-swift: ## swift-format the Swift half
	@$(call swift_format_guard,fail)
	@xcrun swift-format format --in-place --recursive --parallel $(SWIFT_SRC)

# `--strict` is what makes this a gate: without it lint prints its findings and
# still exits 0, so CI would pass while reporting every violation it found.
format-swift-check: ## Fail on unformatted Swift
	@$(call swift_format_guard,warn)
	@xcrun swift-format lint --recursive --parallel --strict $(SWIFT_SRC)

# `git blame` walks straight into the reformat commit unless it is told not to,
# and the file that says so is per-clone config the repo cannot set for you.
# GitHub honours .git-blame-ignore-revs on its own; your terminal does not.
blame-setup: ## Teach git blame to skip the formatting-only commits
	@git config blame.ignoreRevsFile .git-blame-ignore-revs
	@echo "git blame will skip the commits in .git-blame-ignore-revs"

icon: ## Regenerate Cupertino.icon and the web SVG from design/cupertino-mark.svg
	@appshot icon build --from $(ICON_MARK) \
		--plate-gradient '$(ICON_SKY)' --plate-angle 90 --mark-fraction 1.0 \
		--out apps/apple/Cupertino/Cupertino.icon
	@appshot icon build --from $(ICON_MARK) \
		--plate-gradient '$(ICON_SKY)' --plate-angle 90 --mark-fraction 1.0 \
		--corner-radius $(ICON_RADIUS) --label 'Cupertino' \
		--out design/cupertino-icon.svg
	@# The mark bleeds past the plate's corner radius by design, and nothing masks
	@# an SVG on a web page — so the vector needs the clip the OS applies for free.
	@# perl, not `sed -i`: the flag's in-place syntax differs between BSD and GNU sed
	@# and Homebrew's gnu-sed shadows the system one on some of these machines.
	@perl -pi \
		-e 's|</defs>|<clipPath id="c"><rect width="1024" height="1024" rx="$(ICON_RADIUS)"/></clipPath></defs>|;' \
		-e 's|<g transform=|<g clip-path="url($(HASH)c)" transform=|;' \
		design/cupertino-icon.svg
	@# The README banner is composed from the icon above, never drawn beside it.
	@# The lockup that lived in the design canvas was hand-drawn, and its hills
	@# stopped matching the mark two revisions before anyone noticed.
	@node scripts/generate-lockup.mjs
	@appshot icon check --out apps/apple/Cupertino/Cupertino.icon
	@# The menu bar glyph is authored, not composed — but the imageset needs the
	@# file *inside* it, so design/ stays the one copy anyone edits. Both states
	@# are copied: the connected glyph is the idle one plus a halo, and it was
	@# hand-copied for a while after it was added, which is exactly how the two
	@# drift into a mark that twitches when a client connects.
	@cp $(ICON_MENUBAR) apps/apple/Cupertino/Assets.xcassets/MenuBarIcon.imageset/
	@cp $(ICON_MENUBAR_ACTIVE) apps/apple/Cupertino/Assets.xcassets/MenuBarIconActive.imageset/
	@echo "  copied $(notdir $(ICON_MENUBAR)) into MenuBarIcon.imageset"
	@echo "  copied $(notdir $(ICON_MENUBAR_ACTIVE)) into MenuBarIconActive.imageset"
	@# The Safari extension shows an icon in Safari's Extensions pane, in the
	@# toolbar and in every per-site permission prompt — so it is the mark a user
	@# is asked to trust with a page's contents, and it must be the app's rather
	@# than Xcode's placeholder. Rendered from the same mark and the same plate
	@# as the icon above, never copied from a derived file: web extensions want
	@# plain PNGs, and .appiconset is the one format appshot emits them in.
	@$(MAKE) --no-print-directory extension-icons

extension-icons: ## Render the Safari extension's round PNGs from design/cupertino-mark.svg
	@# Rasterises design/cupertino-icon.svg, which already carries the bleed
	@# clip. An .appiconset does not: the mark bleeds past the plate by design and
	@# macOS masks an app icon for free, but these PNGs are drawn in browser
	@# chrome that masks nothing, so the hills spilled out of the corners.
	@# These are discs, not the app's squircle — one of the two places they are
	@# drawn is Safari's toolbar, a row of monochrome SF Symbols where a plate
	@# with corners reads as a pasted-on sticker. The script derives the disc's
	@# diameter from the squircle's area so the weight does not change with it.
	@node scripts/generate-extension-icons.mjs

# ── App screenshots ───────────────────────────────────────────────────────────
#
# One tool, `appshot` — never a pile of per-project scripts. Install it with
# `cd ~/Projects/appshot && make install`.
#
# Cupertino does not ship on the App Store (docs/distribution.md settles that),
# so the framed set is not a store upload: it is what the README, a Product Hunt
# gallery and a social card want, and it costs nothing extra once the captures
# exist. The website set is the half with a live consumer today.
#
# PATHS ARE REPO-ROOT RELATIVE, unlike the canonical template's app-relative
# ones. `appshot` has no notion of a project root — every path resolves against
# the process working directory — so the rule that matters is that they all
# agree with wherever make runs. There is one Makefile here, at the root, by the
# deliberate decision recorded at the top of this file; adding a sub-Makefile at
# apps/apple just to make the paths shorter would be the delegator that decision
# rejected. The hazard to know: `capture --out` and `compose --out` CREATE their
# directories, so running these from anywhere but the repo root writes a
# complete, correct-looking set into a directory nobody reads, while the real
# one keeps last week's images.

SHOT_SCREENS := surface prompt activity connections settings writes chat shell shell-prompt \
                voice-memos voice-memos-chat

# Every flag the screens depend on, passed explicitly. Anything omitted falls
# back to whatever is persisted in the capturing Mac's UserDefaults — which is
# how a screenshot ends up describing one laptop rather than the product.
#
# The second and third lines are not app-specific and are the ones people leave
# out. macOS renders the app against the capturing Mac's System Settings, and
# none of that lives in this repo:
#
#   -allowWrites.<surface>  The per-surface write gate, read straight out of
#       UserDefaults by `WritesToggle`'s @AppStorage. Unpinned it is whatever the
#       capturing Mac has opted into, so the same commit photographs Mail with
#       writes on here and off on a clean machine — and the checkbox is the one
#       control in these screens that makes a safety claim. Mail on, the rest
#       off, which is the story the log fixture tells too: opt in per surface,
#       and watch the refusal when you have not. Needs no app code; launch
#       arguments land in NSArgumentDomain, which @AppStorage already reads.
#   -AppleHighlightColor  The text-selection background, which is still System
#       Settings' to choose. Nothing is selected in these screens, so this is
#       insurance for the log pane's `.textSelection(.enabled)` rather than a
#       dependency — but it is ambient, and ambient is what this list is for.
#
#       `-AppleAccentColor` used to be here too, pinned to 4 (blue), because
#       AccentColor.colorset declared no colour and the app therefore followed
#       System Settings — the tint reaching the sidebar selection and every
#       `.accentColor` log line, i.e. all three screens. That was a finding, not
#       a solution: it made the captures deterministic while every real user
#       still saw their own accent. The colorset now carries Cupertino's own
#       ramp (#F2895C on dark, #B0532F on light), which makes the flag a no-op,
#       and a flag that does nothing is the next person's dead flag.
#   -AppleLocale / -AppleLanguages  Locale.current drives every formatter.
#   -AppleShowScrollBars  `Always` bakes a scrollbar into the log pane.
#
# Quoting: the whole value already sits inside --extra-args="…", so a nested `"`
# would end the string at the shell. Inner values use single quotes; appshot's
# own splitting is quote-aware.
# The write toggles the screenshots are taken with: Mail on so the write tools
# appear, everything else off. Its own variable because a comment cannot sit
# inside a backslash continuation — putting the generated region in the middle of
# SHOT_ARGS is a `missing separator` error, which is how this was found.
# <generated:surfaces-shot> generated from surfaces.json by `make surfaces` — do not edit by hand
SHOT_WRITES  := -allowWrites.mail YES -allowWrites.notes NO -allowWrites.reminders NO -allowWrites.calendar NO -allowWrites.contacts NO -allowWrites.messages NO -allowWrites.safari NO -allowWrites.maps NO -allowWrites.voice-memos NO -allowWrites.sound NO -allowWrites.desktop NO -allowWrites.simulator NO
SHOT_ENABLED := -surfaceEnabled.mail YES -surfaceEnabled.notes YES -surfaceEnabled.reminders YES -surfaceEnabled.calendar YES -surfaceEnabled.contacts YES -surfaceEnabled.messages YES -surfaceEnabled.safari NO -surfaceEnabled.maps YES -surfaceEnabled.voice-memos YES -surfaceEnabled.screen YES -surfaceEnabled.sound YES -surfaceEnabled.desktop YES -surfaceEnabled.simulator YES -surfaceEnabled.shell YES
# </generated:surfaces-shot>

SHOT_ARGS := -ScreenshotMode YES \
             $(SHOT_WRITES) \
             $(SHOT_ENABLED) \
             -AppleLocale en_US -AppleLanguages '(en)' \
             -AppleHighlightColor '0.698039 0.843137 1.000000 Blue' \
             -AppleShowScrollBars WhenScrolling

# A floor, not the whole wait: appshot then polls frames and shoots once the
# window stops changing. It can stay at the default because the app does not
# guess here at all — DemoSeed.signalReady touches --ready-file's path once
# MainView's body has run with the model populated, which is a fact rather than
# a duration. A padded number here would be that guess coming back.
SHOT_SETTLE := 0.3

# Only `screenshots-capture` needs this, and the asymmetry is not a mistake.
# `appshot run` reads the appearances out of the config's "appearances" key;
# `appshot capture` does not — it has its own --appearances flag defaulting to
# `dark, light`. So the standalone capture target has to say `dark` out loud or
# it produces a light set that nothing downstream expects: six files where the
# gate's expected set is three. Keep this equal to the config's key.
SHOT_APPEARANCES := dark

SHOT_DIR      := apps/apple/Screenshots
SHOT_SOURCE   := $(SHOT_DIR)/source
SHOT_GOLDEN   := $(SHOT_DIR)/golden
SHOT_APPSTORE := $(SHOT_DIR)/appstore
SHOT_CONFIG   := $(SHOT_DIR)/screenshots.config.json

# Pipeline-owned: `compose website` DELETES every .png in this directory before
# writing, so nothing hand-made may be parked in it. That is why it is a
# dedicated `shots/` directory and not the site's asset root.
#
# src/assets, not public/, so astro:assets processes them — these are 2240px
# PNGs and the landing page would otherwise ship ~860 KB of unoptimised image.
# It also buys the better failure: a capture that is missing breaks `astro
# build` outright, where a public/ reference would build clean and 404 in
# production.
#
# Absolute, because this is the one path that leaves the app's own tree.
# $(abspath) is purely lexical and never stats, so a typo here yields a
# plausible wrong path that `compose website` will happily create.
SHOT_WEBSITE := $(abspath apps/website/src/assets/shots)

.PHONY: screenshots screenshots-capture screenshots-check screenshots-update \
        screenshots-seal screenshots-selftest screenshots-appstore \
        screenshots-website screenshots-compose screenshots-doctor screenshots-clean \
        site-video

## A capture run takes over the pointer and the active app at the moment of each
## shot — don't use the machine while it runs, and a stray click can land in an
## image. It needs Screen Recording permission for the TERMINAL running it;
## nothing is granted to Cupertino itself. `--wait` queues behind another
## project's run on this Mac instead of failing.

screenshots: app ## Capture, gate against the goldens, and compose both sets
	appshot run \
		--app "$(APP)" \
		--config "$(SHOT_CONFIG)" \
		--source "$(SHOT_SOURCE)" \
		--golden "$(SHOT_GOLDEN)" \
		--appstore-out "$(SHOT_APPSTORE)" \
		--website-out "$(SHOT_WEBSITE)" \
		--screens $(SHOT_SCREENS) \
		--extra-args="$(SHOT_ARGS)" \
		--settle $(SHOT_SETTLE) \
		--ready-file \
		--wait

screenshots-capture: app ## Capture only (no gate, no compose)
	@# --config checks $(SHOT_SCREENS) against the config's screens[].id BEFORE
	@# launching anything, so a typo staging the wrong screen under the right
	@# filename fails now rather than ninety seconds later.
	@# --extra-args needs the `=`: the value starts with `-`, and without it
	@# ArgumentParser reads it as appshot's own flags.
	appshot capture \
		--app "$(APP)" \
		--out "$(SHOT_SOURCE)" \
		--config "$(SHOT_CONFIG)" \
		--screens $(SHOT_SCREENS) \
		--appearances $(SHOT_APPEARANCES) \
		--extra-args="$(SHOT_ARGS)" \
		--settle $(SHOT_SETTLE) \
		--ready-file \
		--wait

screenshots-check: ## Fail if the captures drifted from the goldens
	@# --config checks the exact expected SET, and it is the only thing that can
	@# see two captures that are the same image — the tell that a
	@# -ScreenshotStage value did nothing and one screen was photographed twice
	@# under two names. Count and file validity say nothing about that, and each
	@# would match its golden, because the golden came from the same broken run.
	@# --require-manifest refuses a baseline nothing can vouch for: `accept`
	@# seals the goldens (sha256 per file, plus who accepted them and with what
	@# arguments) and this verifies the seal before comparing anything.
	appshot check --source "$(SHOT_SOURCE)" --golden "$(SHOT_GOLDEN)" \
		--config "$(SHOT_CONFIG)" --require-manifest

screenshots-update: ## Accept the captures as the new goldens (review the diffs first)
	appshot accept --source "$(SHOT_SOURCE)" --golden "$(SHOT_GOLDEN)"
	@$(MAKE) --no-print-directory screenshots-compose

screenshots-seal: ## Adopt the goldens on disk as the sealed baseline (one-time)
	appshot seal --golden "$(SHOT_GOLDEN)"

screenshots-selftest: ## Prove the golden gate actually fails when it should
	appshot selftest --golden "$(SHOT_GOLDEN)"

screenshots-appstore: ## Compose the framed, captioned visuals
	appshot compose appstore \
		--config "$(SHOT_CONFIG)" --source "$(SHOT_SOURCE)" --out "$(SHOT_APPSTORE)"

screenshots-website: ## Emit bare app captures into apps/website/src/assets/shots
	appshot compose website \
		--config "$(SHOT_CONFIG)" --source "$(SHOT_SOURCE)" --out "$(SHOT_WEBSITE)"

screenshots-compose: screenshots-appstore screenshots-website ## Recompose both sets (no re-capture)

## The website's tour loop: the `tour` entry in videos[], rendered from the same
## captures as the plates, so it goes stale exactly when they do and is rebuilt
## by the same hand. No re-capture and no app launch. appshot writes ~10 Mbps
## with a silent stereo track because App Store previews want both; a muted
## autoplay loop wants neither, so ffmpeg takes it down to a size a page can
## carry and drops the audio. +faststart puts the index first so it starts
## playing before the download ends. The poster is the frame at `poster`.
SHOT_VIDEOS := $(SHOT_DIR)/videos
SITE_VIDEO  := $(abspath apps/website/public/video)

site-video: ## Render the website's tour loop into apps/website/public/video
	appshot compose video --config "$(SHOT_CONFIG)" --from-stills "$(SHOT_SOURCE)" \
		--out "$(SHOT_VIDEOS)" --videos tour --appearances $(SHOT_APPEARANCES)
	@mkdir -p "$(SITE_VIDEO)"
	ffmpeg -loglevel error -y -i "$(SHOT_VIDEOS)/promo/tour~dark~1920x1080.mp4" -an \
		-c:v libx264 -preset slow -crf 26 -pix_fmt yuv420p -movflags +faststart \
		"$(SITE_VIDEO)/tour.mp4"
	ffmpeg -loglevel error -y -ss 1.5 -i "$(SHOT_VIDEOS)/promo/tour~dark~1920x1080.mp4" \
		-frames:v 1 -q:v 3 "$(SITE_VIDEO)/tour.jpg"
	@ls -l "$(SITE_VIDEO)"

screenshots-doctor: ## Check what fails silently: font, Screen Recording, config
	appshot doctor --config "$(SHOT_CONFIG)"

screenshots-clean: ## Remove generated captures and composites (keeps the goldens)
	@# Deliberately not $(SHOT_WEBSITE): a clean target must not delete another
	@# half of the repo's assets, and only a full capture run regenerates them.
	@rm -rf $(SHOT_SOURCE) $(SHOT_APPSTORE) $(SHOT_DIR)/diff
	@echo "Removed generated screenshots. Goldens in $(SHOT_GOLDEN) kept."

clean: ## Remove the app build output
	@rm -rf apps/apple/.build

.PHONY: help build app run install build-release install-release install-from uninstall stop \
	dev-config smoke kit-wiring-module wiring-check screen-check sound-check shell-check shell-window-check desktop-check background-type-live channel-check mail-composer-check simulator-check \
	simulator-spike dispatch-check unit store-lane-check chat-check chat-check-real audit-check license-check audit \
	revocations servers node bundle sign notarize surfaces surfaces-check changelog \
	changelog-check version version-check format-swift format-swift-check swift-format-version \
	blame-setup icon clean smoke-swift audit-log-check host-check handshake-check bridge-protocol-check \
	wiring-check-real server-deps verify-servers verify-extension sparkle sparkle-keys \
	sparkle-key-shred appcast readme-check demo-gif extension-icons

# ─── deploy ──────────────────────────────────────────────────────────────────
# The same two words in every repo: `make deploy`. WHAT it deploys differs — a
# site here, a Worker there, both in bastion and cupertino — and that is the
# point. The command does not change when the repo does, so an urgent push
# never starts with remembering which half this one has.
#
# `pnpm -C apps/website release`, never `pnpm --filter <name> release`: the
# filter name differs in all twelve repos (@balise/website, swift-d1-website,
# dev-pulse-website ...) and is not derivable from the path, so the filter form
# cannot be the shared line. CI runs these very commands — see the deploy stage
# in .gitlab-ci.yml — so what ships by hand and what ships on a push to main are
# the same thing built the same way.
#
# And never a bare `pnpm deploy`: `deploy` is a pnpm builtin that ships nothing
# and exits 0.

API_URL := https://api.cupertino.mgcrea.io/health

# Wrangler's d1 subcommands do not take `account_id` from wrangler.jsonc the
# way `deploy` does, and this token can reach three accounts — so without an
# explicit one they stop to ask, which inside a recipe is just a failure. Same
# value as wrangler.jsonc, which already documents it as public.
CF_ACCOUNT_ID := 0121e8859874c6fc0d674676e17d9f18

api-deploy: ## Build and publish the API Worker to Cloudflare
	@# Code expecting a table the database has not got deploys green and then
	@# fails on the first webhook. bastion-api spent 2026-09-07 to 09-11 doing
	@# exactly that — migration committed, deploy shipped, `pnpm migrate` never
	@# run, and a /health GET that touches none of it answering 200 throughout.
	@#
	@# This refuses; it does not apply. `pnpm -C apps/api migrate` stays a
	@# separate and deliberate command, and all this does is make forgetting it
	@# loud instead of silent.
	@CLOUDFLARE_ACCOUNT_ID=$(CF_ACCOUNT_ID) pnpm -C apps/api exec wrangler d1 migrations list cupertino-licenses --remote 2>&1 \
		| grep -q 'No migrations to apply' \
		|| { echo 'refusing to deploy: unapplied migrations in apps/api - run: pnpm -C apps/api migrate'; exit 1; }
	pnpm -C apps/api release
	@# A green `wrangler deploy` does not prove the Worker answers. This does.
	@curl -fsS --max-time 20 -o /dev/null $(API_URL)
	@echo "deployed $(API_URL)"

SITE_URL := https://cupertino.mgcrea.io/

site-deploy: ## Build and publish the website to Cloudflare
	pnpm -C apps/website release
	@# `wrangler deploy` exiting 0 is not proof the site moved. This is.
	@curl -fsS --max-time 20 -o /dev/null $(SITE_URL)
	@echo "deployed $(SITE_URL)"

# Sequential sub-makes rather than `deploy: api-deploy site-deploy`.
# Prerequisites may run in parallel under -j, and the Worker the site talks to
# has to be live before the site that talks to it.
deploy: ## Deploy both halves: the API Worker, then the website
	@$(MAKE) --no-print-directory api-deploy
	@$(MAKE) --no-print-directory site-deploy

.PHONY: deploy site-deploy api-deploy

# ─── directory goals ─────────────────────────────────────────────────────────
# A goal naming an existing directory is a target make considers already built, so
# `make docs` printed "Nothing to be done" and exited 0 — the silent success a mistyped
# goal must never have. Every root directory gets a rule that fails instead: phony, or
# make would still call it up to date, and read from the tree, so a directory added
# later is covered without editing this file.
ROOT_DIRS := $(filter-out $(APPLE_TARGETS),$(patsubst %/,%,$(wildcard */)))
$(ROOT_DIRS):
	@echo "make: '$@' is a directory, not a target. Try 'make help'." >&2; exit 2

.PHONY: $(ROOT_DIRS)
