#!/usr/bin/env bash
set -euo pipefail
MODE="${1:-run}"
JOURNEY_BUILD_CONFIGURATION=debug
case "$MODE" in
    --release|--release-verify|--stage-release|--stage-tested-release) JOURNEY_BUILD_CONFIGURATION=release ;;
    run|--verify|--debug|--logs|--telemetry|--stage-debug|--check-light|--check-dark|--check-wide-light|--check-wide-dark) ;;
    *) echo "usage: $0 [run|--release|--verify|--release-verify|--debug|--logs|--telemetry|--stage-debug|--stage-release]" >&2
       echo "       (the remaining modes in this script are used by automated checks)" >&2; exit 2 ;;
esac
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
APP_NAME="Trailback"
BUNDLE_ID="com.trailback.app"
# The SwiftPM product keeps its internal name; the bundle and its executable are called Trailback.
PRODUCT_NAME="Journey"
APP_BUNDLE="$ROOT_DIR/dist/$APP_NAME.app"
export CLANG_MODULE_CACHE_PATH="$ROOT_DIR/.build/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$ROOT_DIR/.build/swift-module"

swift_options=(--configuration "$JOURNEY_BUILD_CONFIGURATION" --disable-sandbox
    --cache-path .build/cache --config-path .build/config --security-path .build/security)
if [[ "$MODE" == --stage-tested-release ]]; then
    # Package the products of this test run itself. A second build can relink the
    # app and change its binary UUID, so the bundle would no longer be the one tested.
    swift test "${swift_options[@]}"
else
    swift build "${swift_options[@]}"
fi
BUILD_DIR="$(swift build "${swift_options[@]}" --show-bin-path)"
if [[ "$MODE" == --stage-tested-release && ! -x "$BUILD_DIR/JourneyTool" ]]; then
    echo "Test build did not produce JourneyTool." >&2
    exit 1
fi
stage="$(mktemp -d "$ROOT_DIR/.build/journey-stage.XXXXXX")"
payload="$stage/ready"
mkdir -p "$payload/Contents/MacOS"
# A stage is independently writable for signing. On APFS, share unchanged
# blocks with the build products instead of duplicating them for every rollback.
/bin/cp -c "$BUILD_DIR/$PRODUCT_NAME" "$payload/Contents/MacOS/$APP_NAME"
cp "$ROOT_DIR/script/Info.plist" "$payload/Contents/Info.plist"
# SwiftPM's generated Bundle.module searches the app's resource URL on macOS.
mkdir -p "$payload/Contents/Resources"
cp "$ROOT_DIR/script/AppIcon.icns" "$payload/Contents/Resources/AppIcon.icns"
if [[ -d "$BUILD_DIR/Journey_Journey.bundle" ]]; then
    /bin/cp -cpR "$BUILD_DIR/Journey_Journey.bundle" "$payload/Contents/Resources/Journey_Journey.bundle"
    # The app's text tables: Korean is written in the code, English comes from en.lproj.
    for lproj in "$BUILD_DIR/Journey_Journey.bundle/"{,Contents/Resources/}Localization/*.lproj; do
        [[ -d "$lproj" ]] && /bin/cp -cpR "$lproj" "$payload/Contents/Resources/"
    done
fi
# An ad-hoc signature's default requirement is the build's cdhash, which changes on
# every install, so macOS asks again for access to files on removable volumes (for
# example an offline road or place store). A fixed identifier requirement keeps the
# one-time grant valid across installs.
codesign --force --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$payload"
codesign --verify --strict "$payload"
if [[ "$MODE" == --stage-debug || "$MODE" == --stage-release || "$MODE" == --stage-tested-release ]]; then
    printf 'Verified bundle staged at %s\n' "$payload"
    exit 0
fi
# The app installed before the rename (dist/Journey.app, process Journey) may have the same library open.
for running in "$APP_NAME" "$PRODUCT_NAME"; do
    if pgrep -x "$running" >/dev/null; then
        echo "Quit $running normally before updating. The verified bundle is staged at $payload." >&2
        exit 1
    else
        result=$?
        if [[ "$result" -ne 1 ]]; then
            echo "Could not verify that $running is closed. The verified bundle is staged at $payload." >&2
            exit 1
        fi
    fi
done
mkdir -p "$ROOT_DIR/dist"
if [[ -e "$APP_BUNDLE" ]]; then
    existing_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_BUNDLE/Contents/Info.plist")"
    [[ "$existing_id" == "$BUNDLE_ID" ]] || { echo "Refusing to replace an unrelated bundle." >&2; exit 1; }
    mv "$APP_BUNDLE" "$stage/previous"
fi
if ! mv "$payload" "$APP_BUNDLE"; then
    if [[ -d "$stage/previous" ]]; then mv "$stage/previous" "$APP_BUNDLE"; fi
    exit 1
fi
# Bound the disk used by prior installs. A busy or unverifiable copy is retained.
if ! python3 "$ROOT_DIR/script/prune_stage_rollbacks.py" --apply; then
    echo "Skipped rollback cleanup; the installed app is unchanged." >&2
fi
case "$MODE" in
    run|--release) /usr/bin/open "$APP_BUNDLE" ;;
    --verify|--release-verify) /usr/bin/open "$APP_BUNDLE"; sleep 1; pgrep -f "^$APP_BUNDLE/Contents/MacOS/$APP_NAME([[:space:]]|$)" >/dev/null ;;
    --check-light) /usr/bin/open "$APP_BUNDLE" --args --validation-light ;;
    --check-dark) /usr/bin/open "$APP_BUNDLE" --args --validation-dark ;;
    --check-wide-light) /usr/bin/open "$APP_BUNDLE" --args --validation-light --validation-wide ;;
    --check-wide-dark) /usr/bin/open "$APP_BUNDLE" --args --validation-dark --validation-wide ;;
    --debug) lldb -- "$APP_BUNDLE/Contents/MacOS/$APP_NAME" ;;
    --logs) /usr/bin/open "$APP_BUNDLE"; /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\"" ;;
    --telemetry) /usr/bin/open "$APP_BUNDLE"; /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\"" ;;
esac
