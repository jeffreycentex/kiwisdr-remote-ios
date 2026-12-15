#!/bin/bash
# App Store and README screenshots for KiwiSDR Remote.
#
# Builds the Debug app, then for each device: boots a simulator, sets a clean
# status bar (9:41, full battery, Wi-Fi), launches the app in screenshot mode
# (see KiwiRemote/Screenshots/ScreenshotMode.swift) connected to a live Kiwi,
# opens each screen in turn and saves a screenshot at the exact size App
# Store Connect accepts.
#
#   TOOLS/screenshots.sh                      # every device
#   TOOLS/screenshots.sh iphone ipad          # only some
#   KIWI=host:port TOOLS/screenshots.sh       # another receiver
#
# Devices (folder under docs/screenshots, App Store Connect slot, size):
#   iphone     iPhone 17                  "iPhone with Dynamic Island (medium)"  1206 x 2622  required
#   ipad       iPad Pro 13-inch           "iPad 13-inch"                         2064 x 2752  required for iPad apps
#   duo-inner  iPhone Duo, open           "iPhone Duo" (inner display)           2007 x 2853  required from April 2027
#   duo-outer  iPhone Duo, closed         "iPhone Duo" (outer display)           1398 x 2034  required from April 2027
# Mac ("Designed for iPad") uses the iPad screenshots; it has no slot of its own.
#
# The iPhone Duo can't be folded from the command line: the script pauses and
# asks you to open or close it in the Simulator window (Xcode 27: Device Hub).
#
# Environment:
#   KIWI        receiver (default 10.0.99.161:8073)
#   FREQ, MODE  tuning (default 7074 usb)
#   APPEARANCE  light or dark (default dark)
#   WAIT        seconds before the main screenshot (default 15, lets the waterfall fill)
#   RUNTIME     simulator runtime for new simulators, e.g. "iOS 27.3"
#               (default: simctl picks one per device type)
#   SKIP_BUILD  1 to reuse the last build

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

KIWI="${KIWI:-10.0.99.161:8073}"
FREQ="${FREQ:-7074}"
MODE="${MODE:-usb}"
APPEARANCE="${APPEARANCE:-dark}"
WAIT="${WAIT:-15}"
BUNDLE_ID="org.jeffreyrandow.KiwiRemote"
DERIVED="$ROOT/build/screenshots"
APP="$DERIVED/Build/Products/Debug-iphonesimulator/KiwiRemote.app"
OUT="$ROOT/docs/screenshots"

DEVICES=("$@")
if [ ${#DEVICES[@]} -eq 0 ]; then
    DEVICES=(iphone ipad duo-inner duo-outer)
fi

say() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# --- Build ---------------------------------------------------------------

if [ "${SKIP_BUILD:-0}" != "1" ]; then
    command -v xcodegen >/dev/null || die "xcodegen not found (brew install xcodegen)"
    say "Generating the project"
    xcodegen generate --quiet
    say "Building (Debug, simulator)"
    xcodebuild -project KiwiRemote.xcodeproj -scheme KiwiRemote \
        -configuration Debug -sdk iphonesimulator \
        -destination 'generic/platform=iOS Simulator' \
        -derivedDataPath "$DERIVED" \
        CODE_SIGNING_ALLOWED=NO -quiet build
fi
[ -d "$APP" ] || die "app not found at $APP"

# --- Simulator helpers -----------------------------------------------------

# By default simctl picks the runtime for each device type itself. That
# matters for the iPhone Duo: some Xcode releases ship it on its own runtime
# (e.g. iOS-27-2-iPhone19-4) that other devices can't use, and the general
# runtime refuses a Duo.
RUNTIME_ID=""
if [ -n "${RUNTIME:-}" ]; then
    RUNTIME_ID="$(xcrun simctl list runtimes | grep -F "$RUNTIME " | grep -v unavailable | head -1 | sed -E 's/.* - ([^ ]+)$/\1/')"
    [ -n "$RUNTIME_ID" ] || die "runtime '$RUNTIME' not found (xcrun simctl list runtimes)"
    echo "Runtime: $RUNTIME_ID"
fi

# Device type identifier for an exact name, e.g. "iPhone 17" (not "iPhone 17 Pro").
device_type() {
    xcrun simctl list devicetypes | awk -v n="$1 (" 'index($0, n) == 1' | head -1 \
        | sed -E 's/.*\((com\.apple[^)]+)\)$/\1/'
}

# Find or create a simulator named "KiwiShots <name>"; prints its UDID.
simulator() {
    local name="KiwiShots $1" type="$2"
    local udid
    udid="$(xcrun simctl list devices | grep -F "$name (" | grep -v unavailable | head -1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')"
    if [ -z "$udid" ]; then
        if [ -n "$RUNTIME_ID" ]; then
            udid="$(xcrun simctl create "$name" "$type" "$RUNTIME_ID")"
        else
            udid="$(xcrun simctl create "$name" "$type")"
        fi
    fi
    echo "$udid"
}

# Show the device window. Only needed to fold the iPhone Duo: screenshots
# are taken with simctl and work without it. Xcode 27 shows simulators in
# its Device Hub; older Xcode has Simulator.app.
show_device() {
    local udid="$1" developer
    developer="$(xcode-select -p 2>/dev/null || true)"
    if [ -d "$developer/Applications/Simulator.app" ]; then
        open "$developer/Applications/Simulator.app" --args -CurrentDeviceUDID "$udid" 2>/dev/null && return
    fi
    open -a Simulator --args -CurrentDeviceUDID "$udid" 2>/dev/null && return
    open -a "Device Hub" 2>/dev/null && return
    echo "   (No Simulator app to open; continuing. For the iPhone Duo, open the"
    echo "    device in Xcode's Device Hub when asked.)"
}

prepare() {
    local udid="$1"
    xcrun simctl boot "$udid" 2>/dev/null || true
    xcrun simctl bootstatus "$udid" -b >/dev/null
    show_device "$udid"
    xcrun simctl ui "$udid" appearance "$APPEARANCE"
    xcrun simctl status_bar "$udid" override --time "9:41" \
        --dataNetwork wifi --wifiMode active --wifiBars 3 \
        --cellularMode active --cellularBars 4 --operatorName "" \
        --batteryState charged --batteryLevel 100
    # Fresh install: screenshot settings and sample recordings every run.
    xcrun simctl uninstall "$udid" "$BUNDLE_ID" 2>/dev/null || true
    xcrun simctl install "$udid" "$APP"
}

# "WIDTHxHEIGHT" of an image, or nothing if it isn't one.
size_of() {
    local w h
    w="$(sips -g pixelWidth "$1" 2>/dev/null | awk '/pixelWidth/ {print $2}')"
    h="$(sips -g pixelHeight "$1" 2>/dev/null | awk '/pixelHeight/ {print $2}')"
    [ -n "$w" ] && [ -n "$h" ] && echo "${w}x${h}"
}

# Succeeds when "WxH" has the shape of want_w x want_h (within 0.5 %).
shape_matches() {
    local size="$1" want_w="$2" want_h="$3"
    [ -n "$size" ] || return 1
    awk -v s="$size" -v c="$want_w" -v d="$want_h" \
        'BEGIN { split(s, p, "x"); if (p[2] == 0) exit 1; r = (p[1] / p[2]) / (c / d); exit !(r > 0.995 && r < 1.005) }'
}

# Run a command, but give up after $1 seconds (macOS has no `timeout`).
with_timeout() {
    local seconds="$1"
    shift
    perl -e 'alarm shift; exec @ARGV' "$seconds" "$@"
}

# Take a screenshot of one display ("" = default) into $file.try.png and keep
# it as $file if it has the expected shape in portrait or landscape. The
# capture follows the device's orientation (an open iPhone Duo is often in
# landscape), and App Store Connect accepts both, so it is never rotated.
try_display() {
    local udid="$1" file="$2" want_w="$3" want_h="$4" display="$5" size
    local args=(screenshot --type=png)
    [ -n "$display" ] && args+=(--display="$display")
    rm -f "$file.try.png"
    if ! with_timeout 20 xcrun simctl io "$udid" "${args[@]}" "$file.try.png" >/dev/null 2>&1; then
        echo "   display '${display:-default}': no capture"
        return 1
    fi
    size="$(size_of "$file.try.png" || true)"
    if shape_matches "$size" "$want_w" "$want_h"; then
        mv "$file.try.png" "$file"
        [ -z "$display" ] || echo "   display '$display': $size"
        return 0
    fi
    if shape_matches "$size" "$want_h" "$want_w"; then
        mv "$file.try.png" "$file"
        echo "   display '${display:-default}': $size (landscape)"
        return 0
    fi
    echo "   display '${display:-default}': $size (not ${want_w}x${want_h})"
    rm -f "$file.try.png"
    return 1
}

# Screen IDs whose pixel size is WxH (either way round), from
# `simctl io enumerate`. On the iPhone Duo: screen 1 "primary" is the outer
# display (1398x2034), screen 3 "primary-1" the inner one (2007x2853).
matching_screens() {
    local udid="$1" want_w="$2" want_h="$3"
    with_timeout 20 xcrun simctl io "$udid" enumerate 2>/dev/null | awk -v a="$want_w" -v b="$want_h" '
        /Screen ID:/ { id = $3 }
        /Pixel Size:/ {
            gsub(/[{},]/, " ")
            w = $3; h = $4
            if ((w == a && h == b) || (w == b && h == a)) print id
        }'
}

# Screenshot of the display with the expected shape. On the iPhone Duo the
# default capture can be the wrong display (the inner one, black, when the
# phone is closed), so the others are tried too.
screenshot() {
    local udid="$1" file="$2" want_w="$3" want_h="$4" display
    rm -f "$file"
    for display in $(matching_screens "$udid" "$want_w" "$want_h") "" external internal 1 0 2 3; do
        try_display "$udid" "$file" "$want_w" "$want_h" "$display" && return 0
    done
    echo "   WARNING: no display gave a ${want_w}x${want_h} picture for $(basename "$file")"
    return 1
}

# Make the PNG opaque and exactly WxH (App Store Connect rejects alpha and
# any other size). Resizes only when the aspect ratio already matches.
normalize() {
    local file="$1" want_w="$2" want_h="$3" size
    [ -f "$file" ] || return 0
    size="$(size_of "$file" || true)"
    # Landscape capture: target the landscape size.
    if shape_matches "$size" "$want_h" "$want_w"; then
        local t="$want_w"
        want_w="$want_h"
        want_h="$t"
    fi
    if [ "$size" != "${want_w}x${want_h}" ]; then
        if shape_matches "$size" "$want_w" "$want_h"; then
            sips -z "$want_h" "$want_w" "$file" >/dev/null
            echo "   scaled $size -> ${want_w}x${want_h}"
        else
            echo "   WARNING: $(basename "$file") is $size, expected ${want_w}x${want_h}"
            return 0
        fi
    fi
    if sips -g hasAlpha "$file" | grep -q "hasAlpha: yes"; then
        sips -s format jpeg -s formatOptions 100 "$file" --out "$file.jpg" >/dev/null
        sips -s format png "$file.jpg" --out "$file" >/dev/null
        rm -f "$file.jpg"
    fi
}

# capture <udid> <folder> <index> <screen> <seconds> <width> <height> [extra args...]
capture() {
    local udid="$1" folder="$2" index="$3" screen="$4" wait="$5" w="$6" h="$7"
    shift 7
    local file="$OUT/$folder/$index-$screen.png"
    xcrun simctl terminate "$udid" "$BUNDLE_ID" 2>/dev/null || true
    xcrun simctl launch "$udid" "$BUNDLE_ID" \
        -KiwiScreenshots YES \
        -KiwiScreenshotAddress "$KIWI" \
        -KiwiScreenshotFrequency "$FREQ" \
        -KiwiScreenshotMode "$MODE" \
        -KiwiScreenshotScreen "$screen" \
        ${@+"$@"} >/dev/null
    sleep "$wait"
    if screenshot "$udid" "$file" "$w" "$h"; then
        normalize "$file" "$w" "$h"
        echo "   $file"
    fi
}

# Every screen, in App Store order. The first one waits for the waterfall.
capture_all() {
    local udid="$1" folder="$2" w="$3" h="$4"
    shift 4
    mkdir -p "$OUT/$folder"
    rm -f "$OUT/$folder"/*.png
    capture "$udid" "$folder" 1 listen "$WAIT" "$w" "$h" ${@+"$@"}
    capture "$udid" "$folder" 2 finder 10 "$w" "$h" ${@+"$@"}
    capture "$udid" "$folder" 3 dsp 6 "$w" "$h" ${@+"$@"}
    capture "$udid" "$folder" 4 quicktune 6 "$w" "$h" ${@+"$@"}
    capture "$udid" "$folder" 5 recordings 6 "$w" "$h" ${@+"$@"}
}

pause_for() {
    printf '\n   %s\n   Press Return when ready... ' "$1"
    read -r _
}

# --- Devices -------------------------------------------------------------

DUO_UDID=""
duo() {
    if [ -z "$DUO_UDID" ]; then
        local type
        type="$(device_type "iPhone Duo")"
        [ -n "$type" ] || die "no iPhone Duo simulator type (Xcode 27.1 or later)"
        DUO_UDID="$(simulator "iPhone Duo" "$type")"
        prepare "$DUO_UDID"
    fi
}

for device in "${DEVICES[@]}"; do
    case "$device" in
    iphone)
        say "iPhone 17"
        type="$(device_type "iPhone 17")"
        [ -n "$type" ] || die "no iPhone 17 simulator type"
        udid="$(simulator "iPhone 17" "$type")"
        prepare "$udid"
        # Waterfall shown at the bottom of the single column, if it fits.
        capture_all "$udid" iphone 1206 2622 -KiwiScreenshotWaterfall YES
        xcrun simctl shutdown "$udid"
        ;;
    ipad)
        say "iPad Pro 13-inch"
        type="$(device_type "iPad Pro 13-inch (M5)")"
        [ -n "$type" ] || type="$(device_type "iPad Pro 13-inch (M4)")"
        [ -n "$type" ] || die "no iPad Pro 13-inch simulator type"
        udid="$(simulator "iPad Pro 13-inch" "$type")"
        prepare "$udid"
        capture_all "$udid" ipad 2064 2752
        xcrun simctl shutdown "$udid"
        ;;
    duo-inner)
        say "iPhone Duo, inner display"
        duo
        pause_for "In Device Hub, OPEN the iPhone Duo (flat; portrait or landscape, keep it the same for all five)."
        capture_all "$DUO_UDID" duo-inner 2007 2853
        ;;
    duo-outer)
        say "iPhone Duo, outer display"
        duo
        pause_for "In Device Hub, CLOSE the iPhone Duo (cover screen)."
        capture_all "$DUO_UDID" duo-outer 1398 2034 -KiwiScreenshotWaterfall YES
        ;;
    *)
        die "unknown device '$device' (iphone, ipad, duo-inner, duo-outer)"
        ;;
    esac
done

if [ -n "$DUO_UDID" ]; then
    xcrun simctl shutdown "$DUO_UDID" 2>/dev/null || true
fi

say "Done. Screenshots are in docs/screenshots/:"
find "$OUT" -name '*.png' | sort | sed "s|$ROOT/||"
