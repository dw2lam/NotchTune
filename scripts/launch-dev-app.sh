#!/bin/zsh

set -euo pipefail


skip_setup=false
for arg in "$@"; do
  case "$arg" in
    --skip-setup) skip_setup=true ;;
  esac
done

# The dev app shares the release's socket and hooks binary: binding the socket
# unlinks it from under a running NotchTune, and setup puts this debug build in
# place of its hooks binary, so agents stop reaching the app that's open.
if pgrep -x NotchTune >/dev/null && [[ "${NOTCHTUNE_DEV_TAKEOVER:-}" != "1" ]]; then
  echo "NotchTune is running. Quit it first, or set NOTCHTUNE_DEV_TAKEOVER=1 to let the dev app take over its bridge and hooks." >&2
  exit 1
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
brand_script="$repo_root/scripts/generate_brand_icons.py"
brand_icon="$repo_root/Assets/Brand/NotchTune.icns"
bundle_dir="$HOME/Applications/NotchTune Dev.app"
plist_path="$bundle_dir/Contents/Info.plist"
bundle_binary="$bundle_dir/Contents/MacOS/NotchTune Dev"

cd "$repo_root"

swift build -c debug --product NotchTuneApp
swift build -c debug --product NotchTuneHooks
swift build -c debug --product NotchTuneSetup

build_root="$(swift build -c debug --show-bin-path)"
app_binary="$build_root/NotchTuneApp"
hooks_binary="$build_root/NotchTuneHooks"
setup_binary="$build_root/NotchTuneSetup"

python3 "$brand_script"
if [ "$skip_setup" = false ]; then
  "$setup_binary" install --hooks-binary "$hooks_binary"
fi

mkdir -p "$bundle_dir/Contents/MacOS" "$bundle_dir/Contents/Helpers" "$bundle_dir/Contents/Resources" "$bundle_dir/Contents/Frameworks"

# Kill any running instance before copying so the binary isn't locked.
osascript -e 'tell application "NotchTune Dev" to quit' 2>/dev/null || true
osascript -e 'tell application "Notch Tune Dev" to quit' 2>/dev/null || true
osascript -e 'tell application "Open Island Dev" to quit' 2>/dev/null || true
pkill -9 -x "NotchTune Dev" 2>/dev/null || true
pkill -9 -x "Notch Tune Dev" 2>/dev/null || true
pkill -9 -x "Open Island Dev" 2>/dev/null || true
sleep 2

# Remove the pre-rename executable so stale copies don't linger in the bundle.
rm -f "$bundle_dir/Contents/MacOS/NotchTuneApp"
command cp "$app_binary" "$bundle_binary"
command cp "$hooks_binary" "$bundle_dir/Contents/Helpers/NotchTuneHooks"
command cp "$setup_binary" "$bundle_dir/Contents/Helpers/NotchTuneSetup"
command cp "$brand_icon" "$bundle_dir/Contents/Resources/NotchTune.icns"
sparkle_framework="$repo_root/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
if [ -d "$sparkle_framework" ]; then
    rm -rf "$bundle_dir/Contents/Frameworks/Sparkle.framework"
    command cp -R "$sparkle_framework" "$bundle_dir/Contents/Frameworks/"
fi
chmod +x "$bundle_binary" "$bundle_dir/Contents/Helpers/NotchTuneHooks" "$bundle_dir/Contents/Helpers/NotchTuneSetup"

# Add rpath so the binary can find Sparkle.framework in Contents/Frameworks/.
install_name_tool -add_rpath @loader_path/../Frameworks "$bundle_binary" 2>/dev/null || true

# Copy SPM resource bundle to .app root — SPM's generated Bundle.module accessor
# searches Bundle.main.bundleURL (the .app root), NOT Contents/Resources/.
resource_bundle="$build_root/NotchTune_NotchTuneApp.bundle"
if [ -d "$resource_bundle" ]; then
    rm -rf "$bundle_dir/NotchTune_NotchTuneApp.bundle"
    command cp -R "$resource_bundle" "$bundle_dir/"
fi


cat > "$plist_path" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>NotchTune Dev</string>
    <key>CFBundleIdentifier</key>
    <string>app.notchtune.dev</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleIconFile</key>
    <string>NotchTune</string>
    <key>CFBundleName</key>
    <string>NotchTune Dev</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.6.10</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>NotchTune uses automation to jump back to your agents' terminals and editors, to send them keystrokes through System Events, to show and control what's playing in Spotify and Music, and to run Quick Toggles you click, like dark mode or emptying the Trash. Nothing is sent anywhere.</string>
    <key>NSCameraUsageDescription</key>
    <string>NotchTune's Mirror tab shows your camera while it is open. Nothing is recorded or sent anywhere.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>NotchTune reads your calendars on this Mac to give you a heads-up before meetings. Nothing is sent anywhere.</string>
    <key>NSCalendarsUsageDescription</key>
    <string>NotchTune reads your calendars on this Mac to give you a heads-up before meetings. Nothing is sent anywhere.</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>NotchTune's Audio tab shows your Bluetooth devices' batteries and your AirPods' noise control while it is open. Nothing is sent anywhere.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Instant Mic keeps your AirPods mic ready with a silent, empty audio stream so it starts right away. Screen recordings can include your voice when you turn that on. Nothing is sent anywhere.</string>
    <key>NSAudioCaptureUsageDescription</key>
    <string>NotchTune reads apps' audio to set each app's volume and output, draw the live equalizer, and add sound to screen recordings you start. Nothing is sent anywhere.</string>
    <key>NSMotionUsageDescription</key>
    <string>NotchTune turns the 3D AirPods in the Audio tab with your head, using your AirPods' motion sensors, while the tab is open. Nothing is recorded or sent anywhere.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

# Dev builds on macOS 26+: the SPM resource bundle at the .app root
# causes "unsealed contents" codesign failure. Move it into
# Contents/Resources/ so signing succeeds. On the developer machine
# Bundle.module falls back to the hardcoded .build/ path, so
# localization still works. (Release builds use package-app.sh which
# has its own resource bundle handling.)
resource_bundle_name="NotchTune_NotchTuneApp.bundle"
root_bundle="$bundle_dir/$resource_bundle_name"
resources_bundle="$bundle_dir/Contents/Resources/$resource_bundle_name"
if [ -d "$root_bundle" ] && [ ! -L "$root_bundle" ]; then
    rm -rf "$resources_bundle"
    mv "$root_bundle" "$resources_bundle"
fi
# Remove stale symlinks from previous runs.
[ -L "$root_bundle" ] && rm -f "$root_bundle"

# Detect a local stable signing identity so the dev bundle's cdhash
# stays stable across rebuilds and macOS TCC grants (Accessibility,
# Automation) persist. Without it we fall back to ad-hoc signing, which
# changes the cdhash every build and silently invalidates any TCC
# grants the developer had approved — extremely disruptive when
# iterating on features that need AX permission. See
# scripts/setup-dev-signing.sh for a one-time setup that creates this
# identity locally with zero Apple Developer Program involvement.
sign_identity="-"
local_identity_sha=$(security find-identity -p codesigning -v "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null \
       | grep '"Open Island Dev Local"' | head -n 1 | awk '{print $2}' || true)
if [[ -n "$local_identity_sha" ]]; then
    sign_identity="$local_identity_sha"
else
    echo
    echo "⚠ Using ad-hoc signing. macOS TCC grants (Accessibility, Automation)"
    echo "  will be invalidated on every rebuild. Run once to fix:"
    echo "    zsh scripts/setup-dev-signing.sh"
    echo
fi

entitlements_file="$repo_root/config/packaging/NotchTuneApp.entitlements"
if [ -f "$entitlements_file" ]; then
    codesign --force --deep --sign "$sign_identity" --entitlements "$entitlements_file" "$bundle_dir"
else
    codesign --force --deep --sign "$sign_identity" "$bundle_dir"
fi

open -na "$bundle_dir"
