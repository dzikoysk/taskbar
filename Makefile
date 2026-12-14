.PHONY: build dev test

build:
	swift build --arch arm64

dev:
	bash Scripts/build-app.sh --dev

test:
	bash Scripts/check.sh
