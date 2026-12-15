#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
swift build --configuration release
bin_dir="$(swift build --configuration release --show-bin-path)"
app="$bin_dir/Harf.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin_dir/Harf" "$app/Contents/MacOS/Harf"
install -m 644 Info.plist "$app/Contents/Info.plist"
install -m 644 Assets/Harf.icns "$app/Contents/Resources/Harf.icns"
install -m 644 LICENSE "$app/Contents/Resources/Harf-LICENSE.txt"
install -m 644 .build/checkouts/SwiftTerm/LICENSE "$app/Contents/Resources/SwiftTerm-LICENSE.txt"
install -m 644 .build/checkouts/TOMLDecoder/LICENSE.md "$app/Contents/Resources/TOMLDecoder-LICENSE.md"
ditto Scripts/ShellIntegration "$app/Contents/Resources/ShellIntegration"
codesign --force --sign - "$app"
printf '%s\n' "$app"
