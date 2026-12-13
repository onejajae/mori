#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export MACOSX_DEPLOYMENT_TARGET=14.0
src=Tests/Performance
out=.build/bench
mkdir -p "$out"
swiftflags=(-target arm64-apple-macos14.0 -O -whole-module-optimization -swift-version 5)
xcrun clang -arch arm64 -O3 -Wall -Wextra -std=c17 -c "$src/Kernel.c" -o "$out/c.o"
xcrun clang++ -arch arm64 -O3 -Wall -Wextra -x c++ -std=c++17 -c "$src/Kernel.c" -o "$out/cpp.o"
objects=("$out/c.o" "$out/cpp.o")
if command -v "${RUSTC:-rustc}" >/dev/null; then
    "${RUSTC:-rustc}" --target aarch64-apple-darwin --edition=2021 --crate-name menu_bench \
        --crate-type lib --emit=obj -C opt-level=3 -C panic=abort "$src/Kernel.rs" -o "$out/rust.o"
    objects+=("$out/rust.o")
    swiftflags+=(-D HAVE_RUST)
fi
for file in Vendor/Scroll/*.m; do
    xcrun clang -arch arm64 -O2 -fobjc-arc -fmodules -IVendor/Scroll -include Sources/Scroll/Bridge.h \
        -c "$file" -o "$out/$(basename "$file" .m).o"
done
printf '#include "Bridge.h"\n#include "Kernel.h"\n' > "$out/BridgeBench.h"
printf 'let signerHash = ""\n' > "$out/Signer.swift"
xcrun swiftc "${swiftflags[@]}" -IVendor/Scroll -ISources/Scroll -I"$src" -import-objc-header "$out/BridgeBench.h" \
    Vendor/Stats/smc.swift Sources/Hardware/*.swift "$out/Signer.swift" Sources/Scroll/*.swift \
    Sources/App/{Monitor,Controls,Dashboard,FanClient,StatusArt,Popup}.swift \
    "$src/CoreTicks.swift" "$src/main.swift" "$out"/{MouseTap,ScrollSource}.o "${objects[@]}" \
    -framework AppKit -framework IOKit -framework CoreGraphics -o "$out/Bench"
"$out/Bench" "$@"
