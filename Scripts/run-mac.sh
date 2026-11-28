#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

echo "Building Intellect for Mac…"
xcodebuild -quiet -project Intellect.xcodeproj -scheme Intellect \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath .build/mac build

app="$PWD/.build/mac/Build/Products/Debug/Intellect.app"
bundle_id=$(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")

# Request a normal quit so Intellect can save its active reading session.
xcrun --sdk macosx swift -module-cache-path .build/mac/ModuleCache.noindex - "$bundle_id" <<'SWIFT'
import AppKit

let bundleID = CommandLine.arguments[1]
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
for app in apps where !app.terminate() && !app.isTerminated {
    fputs("Intellect declined to quit. The build is ready.\n", stderr)
    exit(1)
}

let deadline = Date().addingTimeInterval(12)
while apps.contains(where: { !$0.isTerminated }) {
    guard Date() < deadline else {
        apps.first(where: { !$0.isTerminated })?.activate()
        fputs("Intellect is still open. Save or close any open dialog, then run the refresh again.\n", stderr)
        exit(1)
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
SWIFT

open -a "$app"
echo "Opened the updated Intellect app."
