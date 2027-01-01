#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/build-common.sh
mkdir -p .build
xcrun swiftc "${swiftflags[@]}" "${ui_flags[@]}" -import-objc-header Tests/Scroll/Fixtures.h \
    Sources/Scroll/*.swift Tests/Support/Checks.swift Tests/Scroll/*.swift -o .build/ScrollChecks
.build/ScrollChecks
