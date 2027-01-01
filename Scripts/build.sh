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
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$resources"
cp "$bin/Tabfold" "$app/Contents/MacOS/Tabfold"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/Groups.schema.json "$resources/Groups.schema.json"
# SwiftPM puts dynamic frameworks next to the binary. Ship the complete signed
# framework, including its installer services, and resolve it inside the bundle.
/usr/bin/ditto "$bin/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp .build/artifacts/*/Sparkle/LICENSE "$resources/Sparkle-LICENSE.txt"
executable="$app/Contents/MacOS/Tabfold"
paths=()
while IFS= read -r runpath; do
    if [[ "$runpath" == @loader_path || "$runpath" == */PackageFrameworks ]]; then
        paths+=(-delete_rpath "$runpath")
    fi
done < <(otool -l "$executable" | awk '/LC_RPATH/ {nextPath = 1} nextPath && $1 == "path" {sub(/^ *path /, ""); sub(/ \(offset .*$/, ""); print; nextPath = 0}')
/usr/bin/install_name_tool "${paths[@]}" -add_rpath @executable_path/../Frameworks "$executable"
plist="$app/Contents/Info.plist"
key="$(<Resources/UpdatePublicKey.txt)"
[[ "$key" =~ '^[a-zA-Z0-9+/]{43}=$' ]] || { print -u2 "Invalid update public key."; exit 1; }
/usr/bin/plutil -insert SUPublicEDKey -string "$key" "$plist"
/usr/bin/plutil -insert SUFeedURL -string "https://github.com/NathanGlasby/Tabfold/releases/latest/download/appcast.xml" "$plist"
/usr/bin/plutil -insert SUEnableAutomaticChecks -bool false "$plist"
/usr/bin/plutil -insert SUAutomaticallyUpdate -bool false "$plist"
/usr/bin/plutil -insert SUScheduledCheckInterval -integer 86400 "$plist"
/usr/bin/plutil -insert SUVerifyUpdateBeforeExtraction -bool true "$plist"
/usr/bin/plutil -insert SURequireSignedFeed -bool true "$plist"
/usr/bin/plutil -insert SURequireFeedBundleIdentifier -bool true "$plist"
/usr/bin/plutil -insert SUAllowsKeyRotationBeforeExtraction -bool false "$plist"
# actool runs as a shared service, so it needs the full path to find this checkout's icon.
xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$resources" --platform macosx \
    --minimum-deployment-target 26.0 --target-device mac --app-icon AppIcon \
    --output-partial-info-plist "$PWD/.build/AppIcon.plist" --output-format human-readable-text --warnings --errors
/usr/libexec/PlistBuddy -c "Merge .build/AppIcon.plist" "$app/Contents/Info.plist"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - --timestamp=none "$app"
/usr/bin/codesign --verify --deep --strict "$app"
print "$app"
