#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-release}"
if [[ "$configuration" != "release" && "$configuration" != "debug" ]]; then
    print -u2 "Usage: Scripts/build.sh [release|debug]"
    exit 64
fi
swift build --configuration "$configuration" --product Tabfold
bin="$(swift build --configuration "$configuration" --show-bin-path)"
sdk="$(otool -l "$bin/Tabfold" | awk '/LC_BUILD_VERSION/ { found = 1 } found && $1 == "sdk" {print $2; exit}')"
if [[ -z "$sdk" || "${sdk%%.*}" -lt 26 ]]; then
    print -u2 "Tabfold needs the macOS 26 SDK or newer. This executable reports SDK $sdk."
    exit 1
fi
app="$PWD/dist/Tabfold.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources"
cp "$bin/Tabfold" "$app/Contents/MacOS/Tabfold"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/Groups.schema.json "$resources/Groups.schema.json"
# actool runs as a shared service, so it needs the full path to find this checkout's icon.
xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$resources" --platform macosx \
    --minimum-deployment-target 26.0 --target-device mac --app-icon AppIcon \
    --output-partial-info-plist "$PWD/.build/AppIcon.plist" --output-format human-readable-text --warnings --errors
/usr/libexec/PlistBuddy -c "Merge .build/AppIcon.plist" "$app/Contents/Info.plist"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --timestamp=none "$app"
/usr/bin/codesign --verify --deep --strict "$app"
print "$app"
