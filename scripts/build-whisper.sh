#!/bin/bash
# Builds whisper.cpp as a static, macOS-only XCFramework at
# Vendor/whisper.xcframework (Apple Silicon, Metal + Accelerate).
#
# Upstream only publishes XCFrameworks with CI pre-releases, and those carry
# iOS/visionOS/tvOS slices too, so we build the pinned tag ourselves.
#
# Usage: scripts/build-whisper.sh        (rebuilds from scratch)

set -euo pipefail

WHISPER_TAG="v1.9.6"
MACOS_MIN="14.2" # Core Audio process taps need 14.2; keep in sync with project.yml

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/Vendor"
SRC="$VENDOR/whisper.cpp"
BUILD="$VENDOR/build-whisper"
OUT="$VENDOR/whisper.xcframework"

for tool in cmake git libtool xcodebuild; do
    command -v "$tool" >/dev/null || { echo "error: $tool is required" >&2; exit 1; }
done

if [[ ! -d "$SRC" ]]; then
    git clone --depth 1 --branch "$WHISPER_TAG" https://github.com/ggml-org/whisper.cpp.git "$SRC"
fi
actual_tag="$(git -C "$SRC" describe --tags --exact-match 2>/dev/null || echo unknown)"
if [[ "$actual_tag" != "$WHISPER_TAG" ]]; then
    echo "error: $SRC is at '$actual_tag', expected $WHISPER_TAG. Delete it and rerun." >&2
    exit 1
fi

rm -rf "$BUILD" "$OUT"

cmake -S "$SRC" -B "$BUILD" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOS_MIN" \
    -DBUILD_SHARED_LIBS=OFF \
    -DWHISPER_BUILD_EXAMPLES=OFF \
    -DWHISPER_BUILD_TESTS=OFF \
    -DWHISPER_BUILD_SERVER=OFF \
    -DGGML_METAL=ON \
    -DGGML_METAL_EMBED_LIBRARY=ON \
    -DGGML_BLAS_DEFAULT=ON \
    -DGGML_METAL_USE_BF16=ON \
    -DGGML_NATIVE=OFF \
    -DGGML_OPENMP=OFF

cmake --build "$BUILD" --config Release -j "$(sysctl -n hw.ncpu)"

# Merge every static library the build produced into one.
libs=()
while IFS= read -r lib; do libs+=("$lib"); done < <(find "$BUILD" -name '*.a' | sort)
echo "Combining: ${libs[*]#$BUILD/}"
libtool -static -o "$BUILD/libwhisper-all.a" "${libs[@]}"

# Public headers plus a module map so Swift can `import whisper`.
headers="$BUILD/headers"
mkdir -p "$headers"
cp "$SRC/include/whisper.h" \
   "$SRC/ggml/include/ggml.h" \
   "$SRC/ggml/include/ggml-alloc.h" \
   "$SRC/ggml/include/ggml-backend.h" \
   "$SRC/ggml/include/ggml-cpu.h" \
   "$headers/"
cat > "$headers/module.modulemap" <<'EOF'
module whisper {
    header "whisper.h"
    link "c++"
    link framework "Accelerate"
    link framework "Metal"
    link framework "MetalKit"
    link framework "Foundation"
    export *
}
EOF

xcodebuild -create-xcframework \
    -library "$BUILD/libwhisper-all.a" \
    -headers "$headers" \
    -output "$OUT"

echo "Built $OUT (whisper.cpp $WHISPER_TAG)"
