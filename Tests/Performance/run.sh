#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
source Scripts/build-common.sh
src=Tests/Performance
out=.build/bench
mkdir -p "$out"
xcrun clang -arch arm64 -O3 -Wall -Wextra -std=c17 -c "$src/Kernel.c" -o "$out/c.o"
xcrun clang++ -arch arm64 -O3 -Wall -Wextra -x c++ -std=c++17 -c "$src/Kernel.c" -o "$out/cpp.o"
objects=("$out/c.o" "$out/cpp.o")
if command -v "${RUSTC:-rustc}" >/dev/null; then
    "${RUSTC:-rustc}" --target aarch64-apple-darwin --edition=2021 --crate-name menu_bench \
        --crate-type lib --emit=obj -C opt-level=3 -C panic=abort "$src/Kernel.rs" -o "$out/rust.o"
    objects+=("$out/rust.o")
    swiftflags+=(-D HAVE_RUST)
fi
compile_scroll "$out"
printf '#include "Bridge.h"\n#include "Kernel.h"\n' > "$out/BridgeBench.h"
printf 'let signerHash = ""\n' > "$out/Signer.swift"
xcrun swiftc "${swiftflags[@]}" "${ui_flags[@]}" -I"$src" -import-objc-header "$out/BridgeBench.h" \
    "${hardware_sources[@]}" "$out/Signer.swift" "${app_sources[@]}" "${scroll_objects[@]}" \
    "$src"/*.swift "${objects[@]}" -o "$out/Bench"
"$out/Bench" "$@"
