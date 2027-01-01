# Sourced by the app, checks and benchmark builds from the project root.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export MACOSX_DEPLOYMENT_TARGET=26.0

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
ui_flags=(-ISources/Scroll -framework AppKit -framework IOKit -framework CoreGraphics)
