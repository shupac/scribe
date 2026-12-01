.PHONY: all whisper project build test run clean

DERIVED := build/DerivedData
APP := $(DERIVED)/Build/Products/Debug/Scribe.app
XCODEBUILD := xcodebuild -project Scribe.xcodeproj -scheme Scribe -destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED)

all: build

# Builds Vendor/whisper.xcframework from the pinned whisper.cpp tag.
whisper: Vendor/whisper.xcframework
Vendor/whisper.xcframework:
	scripts/build-whisper.sh

# Regenerates Scribe.xcodeproj from project.yml.
project: whisper
	xcodegen generate --quiet

build: project
	$(XCODEBUILD) build -quiet

test: project
	$(XCODEBUILD) test -quiet

run: build
	open $(APP)

clean:
	rm -rf build Scribe.xcodeproj
