APP := 轻录.app
DEST := $(APP)/Contents
FFMPEG := $(firstword $(wildcard /opt/homebrew/opt/ffmpeg /usr/local/opt/ffmpeg))
SWIFT := swiftc -swift-version 5 -O -module-cache-path .build/cache -import-objc-header Sources/Encoder.h
LIBS := -L$(FFMPEG)/lib -lavcodec -lavformat -lavutil -framework CoreVideo
export MACOSX_DEPLOYMENT_TARGET := 14.0

.PHONY: all run test
all: $(DEST)/MacOS/Recorder

.build/Encoder.o: Sources/Encoder.c Sources/Encoder.h Makefile
	@test -d "$(FFMPEG)/include/libavcodec" || (echo "请安装 brew install ffmpeg"; exit 1)
	mkdir -p .build
	clang -O2 -Wall -Wextra -I$(FFMPEG)/include -c $< -o $@

.build/Recorder.icns: Tools/Icon.swift
	mkdir -p .build/Recorder.iconset
	swift -module-cache-path .build/cache $<
	iconutil -c icns .build/Recorder.iconset -o $@

$(DEST)/MacOS/Recorder: $(wildcard Sources/*.swift) .build/Encoder.o Info.plist .build/Recorder.icns
	mkdir -p $(DEST)/MacOS $(DEST)/Resources
	cp .build/Recorder.icns $(DEST)/Resources/
	cp Info.plist $(DEST)/
	$(SWIFT) $(filter %.swift %.o,$^) $(LIBS) -o $@
	codesign --force --sign - $(APP)

run: all
	open $(APP)

.build/integration: Sources/Recording.swift Tests/Integration.swift .build/Encoder.o
	$(SWIFT) $^ $(LIBS) -o $@

test: .build/integration
	bash Tests/check.sh
