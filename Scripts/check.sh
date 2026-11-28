#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

mkdir -p .build/tests
xcrun --sdk macosx swiftc -swift-version 5 -warnings-as-errors \
    -module-cache-path .build/tests/Modules \
    Intellect/Core/*.swift Intellect/Views/ReaderWeb.swift Tests/IntellectChecks.swift \
    -o .build/tests/intellect-checks
.build/tests/intellect-checks

if [[ "${1:-}" != "--core-only" ]]; then
    xcodebuild -project Intellect.xcodeproj -scheme Intellect \
        -destination 'platform=macOS' -derivedDataPath .build/mac build
    xcodebuild -project Intellect.xcodeproj -scheme Intellect \
        -destination 'generic/platform=iOS' -derivedDataPath .build/ios CODE_SIGNING_ALLOWED=NO build
fi
