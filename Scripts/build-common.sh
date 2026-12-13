# Sourced by the app, checks and benchmark builds from the project root.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export MACOSX_DEPLOYMENT_TARGET=14.4

swiftflags=(-target "arm64-apple-macos$MACOSX_DEPLOYMENT_TARGET" -O -whole-module-optimization -swift-version 6)
hardware_sources=(Vendor/Stats/smc.swift Sources/Hardware/*.swift)
app_sources=(Sources/Scroll/*.swift)
service_sources=()
for source in Sources/App/*.swift; do
    [[ "$source" == */main.swift ]] || app_sources+=("$source")
done
for source in Sources/FanService/*.swift; do
    [[ "$source" == */main.swift ]] || service_sources+=("$source")
done
ui_flags=(-IVendor/Scroll -ISources/Scroll -framework AppKit -framework IOKit -framework CoreGraphics)

# Link only objects from this invocation, even after a file is removed or renamed.
compile_scroll() {
    local out="$1" file object
    mkdir -p "$out"
    scroll_objects=()
    for file in Vendor/Scroll/*.m; do
        object="$out/$(basename "$file" .m).o"
        xcrun clang -arch arm64 -O2 -fobjc-arc -fmodules -IVendor/Scroll \
            -include Sources/Scroll/Bridge.h -c "$file" -o "$object"
        scroll_objects+=("$object")
    done
}
