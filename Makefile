.PHONY: build dev test preview-setup

build:
	swift build --arch arm64

dev:
	bash Scripts/build-app.sh --dev

test:
	bash Scripts/check.sh

preview-setup: .build/TaskbarSetupPreview
	./.build/TaskbarSetupPreview

.build/TaskbarSetupPreview: $(wildcard Sources/Taskbar/*.swift) Scripts/SetupPreview.swift Makefile
	mkdir -p .build
	swiftc -swift-version 6 -D TASKBAR_SETUP_PREVIEW -target arm64-apple-macosx26.0 \
		-module-cache-path .build/setup-preview-cache $(filter %.swift,$^) -o $@
