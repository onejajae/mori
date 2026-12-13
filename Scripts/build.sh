#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/build-common.sh
case "${1:-}" in
    test)
        out=.build/test
        mkdir -p "$out"
        # Test products are never registered, launched as services or distributed.
        printf 'let signerHash = ""\n' > "$out/Signer.swift"
        ;;
    "")
        out=.build
        ;;
    *) echo "Usage: $0 [test [logic|live|render|fan|scroll]]" >&2; exit 2 ;;
esac
compile_scroll "$out/obj"
base=("${swiftflags[@]}" "${hardware_sources[@]}" "$out/Signer.swift")
ui=("${ui_flags[@]}" -import-objc-header Sources/Scroll/Bridge.h "${app_sources[@]}" "${scroll_objects[@]}")
compile_products() {
    xcrun swiftc "${base[@]}" -D FAN_SERVICE "${service_sources[@]}" Sources/FanService/main.swift -o "$1"
    xcrun swiftc "${base[@]}" "${ui[@]}" Sources/App/main.swift -o "$2"
}

if [[ "${1:-}" == test ]]; then
    suite="${2:-all}"
    case "$suite" in
        all|logic|live|render|fan|scroll) ;;
        *) echo "Unknown suite: $suite" >&2; exit 2 ;;
    esac
    if [[ "$suite" == all ]]; then
        compile_products "$out/FanService" "$out/Mori"
    fi
    failed=()
    run_suite() {
        local name="$1"
        shift
        if ! "$@"; then failed+=("$name"); fi
    }
    if [[ "$suite" != scroll && "$suite" != fan ]]; then
        xcrun swiftc "${base[@]}" "${ui[@]}" Tests/Support/*.swift Tests/*.swift -o "$out/Checks"
        for name in logic live render; do
            if [[ "$suite" == all || "$suite" == "$name" ]]; then
                run_suite "$name" "$out/Checks" "$name"
            fi
        done
    fi
    if [[ "$suite" == all || "$suite" == fan ]]; then
        xcrun swiftc "${base[@]}" "${service_sources[@]}" Tests/Support/*.swift Tests/Fan/*.swift -o "$out/FanChecks"
        run_suite fan "$out/FanChecks"
    fi
    if [[ "$suite" == all || "$suite" == scroll ]]; then
        run_suite scroll ./Scripts/test-scroll.sh
    fi
    if (( ${#failed[@]} )); then
        echo "Failed test suites: ${failed[*]}" >&2
        exit 1
    fi
    exit 0
fi

app="${MORI_OUTPUT_DIR:-dist}/Mori.app"
contents="$app/Contents"
helper=local.onejajae.Mori.Fan
mkdir -p "$contents"/{MacOS,Resources,Library/LaunchDaemons,Library/LaunchServices}
identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development:/{if (!id) id=$2} END {print id}')}"
if ! [[ "$identity" =~ ^[0-9a-fA-F]{40}$ ]]; then
    echo "Set SIGN_IDENTITY to your Apple Development certificate SHA-1." >&2
    exit 1
fi
printf 'let signerHash = "%s"\n' "$identity" > .build/Signer.swift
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
compile_products "$contents/Library/LaunchServices/$helper" "$contents/MacOS/Mori"
codesign --force -s "$identity" --identifier "$helper" --options runtime --timestamp=none "$contents/Library/LaunchServices/$helper"
codesign --force -s "$identity" --options runtime --timestamp=none "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
