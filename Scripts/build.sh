#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export MACOSX_DEPLOYMENT_TARGET=14.0
mkdir -p .build/obj dist
app="dist/Mori.app"
contents="$app/Contents"
helper=local.onejajae.Mori.Fan
mkdir -p "$contents"/{MacOS,Resources,Library/LaunchDaemons,Library/LaunchServices}
identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development:/{if (!id) id=$2} END {print id}')}"
if ! [[ "$identity" =~ ^[0-9a-fA-F]{40}$ ]]; then
    echo "Set SIGN_IDENTITY to your Apple Development certificate SHA-1." >&2
    exit 1
fi
printf 'let signerHash = "%s"\n' "$identity" > .build/Signer.swift
if [[ "${1:-}" != test ]]; then
cat > "$contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>ko</string>
<key>CFBundleIdentifier</key><string>local.onejajae.Mori</string>
<key>CFBundleName</key><string>Mori</string>
<key>CFBundleIconFile</key><string>Mori.icns</string>
<key>CFBundleExecutable</key><string>Mori</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
cat > "$contents/Library/LaunchDaemons/$helper.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$helper</string>
<key>BundleProgram</key><string>Contents/Library/LaunchServices/$helper</string>
<key>MachServices</key><dict><key>$helper</key><true/></dict>
<key>AssociatedBundleIdentifiers</key><array><string>local.onejajae.Mori</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
</dict></plist>
PLIST
{
  echo "Stats v3.1.3 • https://github.com/exelban/stats"
  cat Vendor/Stats/LICENSE
  echo
  echo "Scroll Reverser v2.1.1 • https://github.com/pilotmoon/Scroll-Reverser"
  cat Vendor/Scroll/NOTICE Vendor/Scroll/LICENSE
} > "$contents/Resources/Licenses.txt"
xcrun swift Scripts/Icon.swift
iconutil -c icns .build/Mori.iconset -o "$contents/Resources/Mori.icns"
fi
for src in Vendor/Scroll/*.m; do
    xcrun clang -O2 -fobjc-arc -fmodules -IVendor/Scroll -include Sources/Scroll/Bridge.h -c "$src" -o ".build/obj/$(basename "$src" .m).o"
done
base=(-target arm64-apple-macos14.0 -O -whole-module-optimization -swift-version 5 Vendor/Stats/smc.swift Sources/Hardware/*.swift .build/Signer.swift)
ui=(-IVendor/Scroll -import-objc-header Sources/Scroll/Bridge.h Sources/Scroll/*.swift .build/obj/{MouseTap,ScrollSource}.o -framework AppKit -framework IOKit -framework CoreGraphics)
if [[ "${1:-}" = test ]]; then
    xcrun swiftc "${base[@]}" "${ui[@]}" Sources/App/{Monitor,Controls,Dashboard,FanClient,StatusArt,Popup}.swift Tests/main.swift -o .build/Checks
    .build/Checks
    xcrun swiftc -swift-version 5 .build/Signer.swift Sources/Hardware/FanContract.swift Sources/FanService/Controller.swift Tests/Fan/main.swift -o .build/FanChecks
    .build/FanChecks
    ./Scripts/test-scroll.sh
    exit
fi
xcrun swiftc "${base[@]}" -D FAN_SERVICE Sources/FanService/*.swift -o "$contents/Library/LaunchServices/$helper"
xcrun swiftc "${base[@]}" "${ui[@]}" Sources/App/*.swift -o "$contents/MacOS/Mori"
codesign --force -s "$identity" --identifier "$helper" --options runtime --timestamp=none "$contents/Library/LaunchServices/$helper"
codesign --force -s "$identity" --options runtime --timestamp=none "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
