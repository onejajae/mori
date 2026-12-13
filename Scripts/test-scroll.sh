#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
source Scripts/build-common.sh
mkdir -p .build
xcrun clang -O2 -mmacosx-version-min="$MACOSX_DEPLOYMENT_TARGET" -fobjc-arc -fmodules -IVendor/Scroll -include Sources/Scroll/Bridge.h Tests/Scroll.m Vendor/Scroll/ScrollSource.m -framework AppKit -framework IOKit -framework CoreGraphics -framework Foundation -o .build/ScrollChecks
.build/ScrollChecks
