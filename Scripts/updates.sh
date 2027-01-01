#!/bin/zsh
# Local release preparation only. Nothing here uploads or publishes a release.
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
    tools|generate-key|sign) ;;
    *) print -u2 "Usage: Scripts/updates.sh tools | generate-key | sign"; exit 64 ;;
esac

version=2.11.2
digest=5bf1bedbee125ed4de7fa2499969976ba5bd8e2a5bd0c2e3a6ad8757178ac528
account=app.tabfold.macos
key=Resources/UpdatePublicKey.txt
mkdir -p .build
tools="$(mktemp -d "$PWD/.build/update-tools.XXXXXXXX")"
archive="$tools/Sparkle.tar.xz"
/usr/bin/curl -fsSL --proto '=https' --proto-redir '=https' \
    "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$archive"
[[ "$(/usr/bin/shasum -a 256 "$archive" | /usr/bin/cut -d ' ' -f1)" == "$digest" ]] || {
    print -u2 "Sparkle download failed verification."; exit 1
}
/usr/bin/tar -xJf "$archive" -C "$tools" bin
if [[ "$1" == tools ]]; then
    print "$tools/bin"
    exit 0
fi

if [[ "$1" == generate-key && ! -e "$key" ]]; then
    # The private key stays in the login Keychain. Reuse an existing key for this account.
    "$tools/bin/generate_keys" --account "$account"
fi
publicKey="$("$tools/bin/generate_keys" --account "$account" -p)"
[[ "$publicKey" =~ '^[a-zA-Z0-9+/]{43}=$' ]] || { print -u2 "No Tabfold update signing key found."; exit 1; }
if [[ "$1" == generate-key && ! -e "$key" ]]; then
    setopt noclobber
    print -r -- "$publicKey" > "$key"
fi
[[ -f "$key" && "$(<"$key")" == "$publicKey" ]] || {
    print -u2 "The Tabfold signing key in Keychain must match $key."; exit 1
}
if [[ "$1" == generate-key ]]; then
    print "Public key saved in $key. Keep the private key in Keychain."
    exit 0
fi

Scripts/build.sh release
app="$PWD/dist/Tabfold.app"
plist="$app/Contents/Info.plist"
release="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$plist")"
[[ "$(/usr/bin/plutil -extract SUPublicEDKey raw "$plist")" == "$publicKey" ]]
[[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$plist")" == "$account" ]]
[[ "$release" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]
out="$(mktemp -d "$PWD/dist/release-$release.XXXXXXXX")"
name="Tabfold-$release-macOS-arm64.zip"
/usr/bin/ditto -c -k --keepParent --sequesterRsrc "$app" "$out/$name"
prefix="https://github.com/NathanGlasby/Tabfold/releases/download/v$release/"
"$tools/bin/generate_appcast" --account "$account" --maximum-deltas 0 \
    --download-url-prefix "$prefix" "$out"
/usr/bin/grep -Fq "$prefix$name" "$out/appcast.xml"
/usr/bin/grep -Fq 'sparkle:edSignature=' "$out/appcast.xml"
/usr/bin/grep -Fq "<sparkle:bundleIdentifier>$account</sparkle:bundleIdentifier>" "$out/appcast.xml"
"$tools/bin/sign_update" --account "$account" --verify "$out/appcast.xml"
signature="$(/usr/bin/xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' "$out/appcast.xml")"
[[ -n "$signature" ]]
"$tools/bin/sign_update" --account "$account" --verify "$out/$name" "$signature"
(cd "$out"; /usr/bin/shasum -a 256 "$name" > "$name.sha256")
print "Ready in $out"
print "Attach $name, $name.sha256 and appcast.xml to the v$release release before marking it Latest."
