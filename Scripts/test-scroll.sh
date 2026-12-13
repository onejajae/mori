#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
xcrun clang -O2 -mmacosx-version-min=14.0 -fobjc-arc -fmodules -IVendor/Scroll -include Sources/Scroll/Bridge.h Tests/Scroll.m Vendor/Scroll/ScrollSource.m -framework AppKit -framework IOKit -framework CoreGraphics -framework Foundation -o .build/ScrollChecks
.build/ScrollChecks
