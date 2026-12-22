#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
root="$(mktemp -d /private/tmp/sr-recovery.XXXXXXXX)"
trap 'rm -rf "$root"' EXIT
app="$root/Selective Remote.app"
work="$root/.selective-remote-update.test"
mkdir -p "$app/Contents/MacOS" "$work"
printf 'print("fixture")\n' > "$root/fixture.swift"
xcrun swiftc "$root/fixture.swift" -o "$app/Contents/MacOS/Fixture"
plutil -create xml1 "$app/Contents/Info.plist"
plutil -insert CFBundleExecutable -string Fixture "$app/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string local.test.RecoveryFixture "$app/Contents/Info.plist"
codesign --force -s - "$app"
hash="$(codesign -dvvv "$app" 2>&1 | sed -n 's/^CDHash=//p')"
test "${#hash}" = 40
ditto "$app" "$work/Previous.app"
# Only replace the CLI entry point. Use the production controller and signature checks.
sed '/^@main$/,$d' Native/CommunityUpdateHandoff.swift > "$root/Panel.swift"
cat scripts/tests/recovery-panel.swift >> "$root/Panel.swift"
xcrun swiftc -parse-as-library "$root/Panel.swift" Sources/SelectiveRemote/{CommunityUpdateDirectoryIdentity,NativeStorageLease}.swift -framework AppKit -o "$root/check"
"$root/check" "$root" "=cdhash H\"$hash\""
