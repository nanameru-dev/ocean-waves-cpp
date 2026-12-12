APP := build/Ocean.app
BIN := $(APP)/Contents/MacOS/Ocean
RES := $(APP)/Contents/Resources
SDK := $(shell xcrun --sdk macosx --show-sdk-path)
MIN_OS := $(shell plutil -extract LSMinimumSystemVersion raw src/Info.plist)
FLAGS := -std=c++17 -O3 -fobjc-arc -Wall -Wextra -isysroot $(SDK) -mmacosx-version-min=$(MIN_OS)
LIBS := -framework AppKit -framework Metal -framework MetalKit -framework QuartzCore \
        -framework AVFoundation -framework CoreMedia -framework CoreVideo

.PHONY: all run
all: $(BIN) $(APP)/Contents/Info.plist $(RES)/icon.icns $(RES)/Ocean.metal $(RES)/Waves.metal
	@codesign --verify --strict "$(APP)" 2>/dev/null || codesign --force --sign - "$(APP)"
	@codesign --verify --strict "$(APP)"

$(BIN): src/Ocean.mm src/Camera.hpp src/Capture.hpp src/Renderer.hpp src/Take21.hpp \
        shots/Reference21.inc shots/Sea21.inc src/Info.plist Makefile
	@mkdir -p "$(@D)"
	xcrun clang++ $(FLAGS) src/Ocean.mm $(LIBS) -o "$@"

$(APP)/Contents/Info.plist: src/Info.plist
	@mkdir -p "$(@D)"
	cp "$<" "$@"

$(RES)/%.metal: shaders/%.metal
	@mkdir -p "$(@D)"
	cp "$<" "$@"

$(RES)/icon.icns: assets/icon.icns
	@mkdir -p "$(@D)"
	cp "$<" "$@"

assets/icon.icns: assets/icon.svg assets/generate-icon.sh
	sh assets/generate-icon.sh "$(dir $(APP))icon-build" "$@"

run: all
	@test -f $(RES)/Waves.metal && test -f $(RES)/Ocean.metal
	open -n "$(APP)"
