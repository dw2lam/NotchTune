#!/bin/zsh

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "NotchTune packaging runs only on macOS." >&2
    exit 1
fi

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
app_name="${NOTCHTUNE_APP_NAME:-NotchTune}"
bundle_identifier="${NOTCHTUNE_BUNDLE_ID:-app.notchtune.dev}"
version="${NOTCHTUNE_VERSION:-${OPEN_ISLAND_VERSION:-2.6.10}}"
build_number="${NOTCHTUNE_BUILD_NUMBER:-$(git -C "$repo_root" rev-list --count HEAD 2>/dev/null || echo 1)}"
package_root="${NOTCHTUNE_PACKAGE_ROOT:-$repo_root/output/package}"
bundle_dir="${NOTCHTUNE_BUNDLE_DIR:-$package_root/$app_name.app}"
zip_path="${NOTCHTUNE_ZIP_PATH:-$package_root/$app_name.zip}"
dmg_path="${NOTCHTUNE_DMG_PATH:-$package_root/$app_name.dmg}"
signing_identity="${NOTCHTUNE_SIGN_IDENTITY:-}"
# Until there is a Developer ID, releases are signed with a stable local
# identity. An ad-hoc signature's designated requirement is the build's own
# cdhash, so macOS treats every build as a new app and drops its Camera,
# Calendar and Accessibility grants on each update; a certificate-based
# requirement stays the same from build to build. See setup-dev-signing.sh.
stable_identity="${NOTCHTUNE_STABLE_SIGN_IDENTITY:-}"
if [[ -z "$signing_identity" && -z "$stable_identity" ]]; then
    stable_identity="$(security find-identity -p codesigning -v "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null \
        | grep '"Open Island Dev Local"' | head -n 1 | awk '{print $2}' || true)"
fi
# Set this for a release: it must never ship an ad-hoc build.
if [[ "${NOTCHTUNE_REQUIRE_STABLE_SIGNING:-}" == "1" && -z "$signing_identity" && -z "$stable_identity" ]]; then
    echo "No signing identity: an ad-hoc release would drop users' permissions on update." >&2
    exit 1
fi
notary_profile="${NOTCHTUNE_NOTARY_PROFILE:-}"
sparkle_public_key="${NOTCHTUNE_EDDSA_PUBLIC_KEY:-}"

if [[ -z "$sparkle_public_key" ]]; then
    echo "ERROR: NOTCHTUNE_EDDSA_PUBLIC_KEY is required for Sparkle-enabled packages." >&2
    echo "Run Sparkle's generate_keys --account NotchTune, then pass the printed public key." >&2
    exit 1
fi

brand_script="$repo_root/scripts/generate_brand_icons.py"
dmg_bg_script="$repo_root/scripts/generate_dmg_background.py"
entitlements_path="$repo_root/config/packaging/NotchTuneApp.entitlements"

cd "$repo_root"

arch_flags=()
if [[ "${NOTCHTUNE_UNIVERSAL:-false}" == "true" ]]; then
    arch_flags=(--arch arm64 --arch x86_64)
fi

swift build -c release "${arch_flags[@]}" --product NotchTuneApp
swift build -c release "${arch_flags[@]}" --product NotchTuneHooks
swift build -c release "${arch_flags[@]}" --product NotchTuneSetup
swift build -c release "${arch_flags[@]}" --product NotchTuneFanHelper

build_bin_dir="$(swift build -c release "${arch_flags[@]}" --show-bin-path)"
app_binary="$build_bin_dir/NotchTuneApp"
hooks_binary="$build_bin_dir/NotchTuneHooks"
setup_binary="$build_bin_dir/NotchTuneSetup"
fan_helper_binary="$build_bin_dir/NotchTuneFanHelper"
# The fan helper's launchd label and code-signing identifier; the app pins
# the helper to it (see FanHelperConstants.label).
fan_helper_identifier="$bundle_identifier.FanHelper"
brand_icon="$repo_root/Assets/Brand/NotchTune.icns"

python3 "$brand_script"
python3 "$dmg_bg_script"

rm -rf "$bundle_dir" "$zip_path" "$dmg_path"
mkdir -p "$bundle_dir/Contents/MacOS" "$bundle_dir/Contents/Helpers" "$bundle_dir/Contents/Resources" "$bundle_dir/Contents/Frameworks" \
    "$bundle_dir/Contents/Library/LaunchServices"

cp "$app_binary" "$bundle_dir/Contents/MacOS/$app_name"
cp "$hooks_binary" "$bundle_dir/Contents/Helpers/NotchTuneHooks"
cp "$setup_binary" "$bundle_dir/Contents/Helpers/NotchTuneSetup"
# Installed once to /Library/PrivilegedHelperTools by the app (Settings → Fans).
cp "$fan_helper_binary" "$bundle_dir/Contents/Library/LaunchServices/NotchTuneFanHelper"
cp "$brand_icon" "$bundle_dir/Contents/Resources/NotchTune.icns"

# Copy Sparkle.framework for auto-update support.
sparkle_framework="$repo_root/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
if [[ -d "$sparkle_framework" ]]; then
    cp -R "$sparkle_framework" "$bundle_dir/Contents/Frameworks/"
else
    echo "WARNING: Sparkle.framework not found at $sparkle_framework — run 'swift package resolve' first." >&2
fi

# Copy SPM resource bundle into Contents/Resources/ so the .app root stays
# clean for code signing (no unsealed contents). Our custom
# resource_bundle_accessor.swift searches Bundle.main.resourceURL first.
spm_resource_bundle="$build_bin_dir/NotchTune_NotchTuneApp.bundle"
if [[ -d "$spm_resource_bundle" ]]; then
    cp -R "$spm_resource_bundle" "$bundle_dir/Contents/Resources/"
else
    echo "WARNING: SPM resource bundle not found at $spm_resource_bundle — app may crash on launch." >&2
fi

chmod +x \
    "$bundle_dir/Contents/MacOS/$app_name" \
    "$bundle_dir/Contents/Helpers/NotchTuneHooks" \
    "$bundle_dir/Contents/Helpers/NotchTuneSetup" \
    "$bundle_dir/Contents/Library/LaunchServices/NotchTuneFanHelper"

# Add rpath so the binary can find Sparkle.framework in Contents/Frameworks/.
install_name_tool -add_rpath @loader_path/../Frameworks "$bundle_dir/Contents/MacOS/$app_name" 2>/dev/null || true

cat > "$bundle_dir/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>$app_name</string>
    <key>CFBundleExecutable</key>
    <string>$app_name</string>
    <key>CFBundleIconFile</key>
    <string>NotchTune</string>
    <key>CFBundleIdentifier</key>
    <string>$bundle_identifier</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$app_name</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$version</string>
    <key>CFBundleVersion</key>
    <string>$build_number</string>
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
    <key>SUFeedURL</key>
    <string>https://github.com/dw2lam/NotchTune/releases/latest/download/appcast.xml</string>
    <key>SUPublicEDKey</key>
    <string>$sparkle_public_key</string>
</dict>
</plist>
EOF

plutil -lint "$bundle_dir/Contents/Info.plist" >/dev/null

# --- Verify bundle structure matches what the app expects at runtime ---
verify_errors=0
for required in \
    "Contents/MacOS/$app_name" \
    "Contents/Helpers/NotchTuneHooks" \
    "Contents/Helpers/NotchTuneSetup" \
    "Contents/Library/LaunchServices/NotchTuneFanHelper" \
    "Contents/Resources/NotchTune.icns" \
    "Contents/Resources/NotchTune_NotchTuneApp.bundle" \
; do
    if [[ ! -e "$bundle_dir/$required" ]]; then
        echo "ERROR: missing required file: $required" >&2
        verify_errors=$((verify_errors + 1))
    fi
done

if [[ $verify_errors -gt 0 ]]; then
    echo "Bundle verification failed with $verify_errors error(s)." >&2
    exit 1
fi
echo "Bundle structure verified."

# --- Smoke-test the app outside the repo to catch Bundle.module fallback hacks ---
# SPM's generated resource accessor has a hardcoded fallback to the local .build/
# directory. Running from /tmp ensures the app works without that crutch.
#
# This is the real binary, often on a Mac running the real app, so it gets
# nothing of the user's to touch:
#   - A harness scenario skips hook installs and session discovery (so the
#     managed hooks binary and agent configs stay as they are), keeps every
#     window off screen, and keeps Sparkle from starting.
#   - The bridge stays off, and its socket path points here in any case.
#   - HOME moves Application Support and the agent configs aside.
#   - Its own bundle ID keeps it out of the real defaults: cfprefsd ignores
#     HOME and CFFIXED_USER_HOME.
smoke_root="$(mktemp -d)"
smoke_bundle_id="app.notchtune.smoke"
smoke_dir="$smoke_root/smoke-test"
mkdir -p "$smoke_dir" "$smoke_root/home"
cp -R "$bundle_dir" "$smoke_dir/"
smoke_app="$smoke_dir/$(basename "$bundle_dir")"
smoke_binary="$smoke_app/Contents/MacOS/$app_name"
smoke_cleanup() {
    defaults delete "$smoke_bundle_id" 2>/dev/null || true
    rm -rf "$smoke_root"
}
if [[ -x "$smoke_binary" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $smoke_bundle_id" "$smoke_app/Contents/Info.plist"
    # Launch and give it a few seconds — if it crashes, the pid disappears.
    env \
        HOME="$smoke_root/home" \
        CFFIXED_USER_HOME="$smoke_root/home" \
        NOTCHTUNE_SOCKET_PATH="$smoke_root/bridge.sock" \
        NOTCHTUNE_HARNESS_SCENARIO=closed \
        NOTCHTUNE_HARNESS_START_BRIDGE=0 \
        NOTCHTUNE_HARNESS_BOOT_ANIMATION=0 \
        "$smoke_binary" &
    smoke_pid=$!
    sleep 3
    if kill -0 "$smoke_pid" 2>/dev/null; then
        kill "$smoke_pid" 2>/dev/null || true
        wait "$smoke_pid" 2>/dev/null || true
        echo "Smoke test passed — app launched successfully outside repo."
    else
        wait "$smoke_pid" 2>/dev/null || true
        echo "ERROR: app crashed when launched outside the repo directory." >&2
        echo "       This likely means Bundle.module cannot find its resource bundle." >&2
        smoke_cleanup
        exit 1
    fi
    smoke_cleanup
else
    echo "WARNING: smoke test skipped — binary not found at $smoke_binary" >&2
fi

sparkle_fw="$bundle_dir/Contents/Frameworks/Sparkle.framework"

code_identity="${signing_identity:-$stable_identity}"
if [[ -n "$code_identity" ]]; then
    # The hardened runtime is for Developer ID only: under a self-signed
    # certificate its library validation would refuse Sparkle.framework,
    # which has no team ID to match.
    code_flags=()
    if [[ -n "$signing_identity" ]]; then
        code_flags=(--options runtime --timestamp)
    fi

    # Sign nested code objects inside-out: Sparkle internals → helpers → app.
    if [[ -d "$sparkle_fw" ]]; then
        for xpc in "$sparkle_fw"/Versions/B/XPCServices/*.xpc; do
            [[ -d "$xpc" ]] && codesign --force "${code_flags[@]}" --sign "$code_identity" "$xpc"
        done
        [[ -f "$sparkle_fw/Versions/B/Autoupdate" ]] && \
            codesign --force "${code_flags[@]}" --sign "$code_identity" "$sparkle_fw/Versions/B/Autoupdate"
        [[ -d "$sparkle_fw/Versions/B/Updater.app" ]] && \
            codesign --force "${code_flags[@]}" --sign "$code_identity" "$sparkle_fw/Versions/B/Updater.app"
        codesign --force "${code_flags[@]}" --sign "$code_identity" "$sparkle_fw"
    fi

    codesign --force "${code_flags[@]}" --sign "$code_identity" "$bundle_dir/Contents/Helpers/NotchTuneHooks"
    codesign --force "${code_flags[@]}" --sign "$code_identity" "$bundle_dir/Contents/Helpers/NotchTuneSetup"
    # The fan helper runs as root: always under the hardened runtime (it loads
    # only system libraries, so library validation costs nothing), with the
    # identifier the app pins it to. It pins its clients to this same
    # certificate, read from its own signature at launch.
    fan_helper_flags=(--options runtime)
    if [[ -n "$signing_identity" ]]; then
        fan_helper_flags+=(--timestamp)
    fi
    codesign --force "${fan_helper_flags[@]}" --identifier "$fan_helper_identifier" \
        --sign "$code_identity" "$bundle_dir/Contents/Library/LaunchServices/NotchTuneFanHelper"
    codesign --force "${code_flags[@]}" --entitlements "$entitlements_path" --sign "$code_identity" "$bundle_dir"

    codesign --verify --deep --strict --verbose=2 "$bundle_dir"
else
    echo "WARNING: ad-hoc signing. Users will lose Camera, Calendar and Accessibility" >&2
    echo "  access on every update. Run: zsh scripts/setup-dev-signing.sh" >&2
    # Ad-hoc sign so macOS accepts the embedded Sparkle.framework.
    if [[ -d "$sparkle_fw" ]]; then
        for xpc in "$sparkle_fw"/Versions/B/XPCServices/*.xpc; do
            [[ -d "$xpc" ]] && codesign --force --sign - "$xpc" 2>/dev/null || true
        done
        codesign --force --sign - "$sparkle_fw" 2>/dev/null || true
    fi
    codesign --force --sign - "$bundle_dir/Contents/Helpers/NotchTuneHooks" 2>/dev/null || true
    codesign --force --sign - "$bundle_dir/Contents/Helpers/NotchTuneSetup" 2>/dev/null || true
    # An ad-hoc helper has no certificate to pin clients to, so it refuses to
    # serve: fan control needs a certificate-signed build.
    codesign --force --options runtime --identifier "$fan_helper_identifier" --sign - \
        "$bundle_dir/Contents/Library/LaunchServices/NotchTuneFanHelper" 2>/dev/null || true
    codesign --force --sign - "$bundle_dir" 2>/dev/null || true
fi

ditto -c -k --keepParent "$bundle_dir" "$zip_path"

# --- Notarize app bundle (before DMG so the stapled bundle goes into the DMG) ---
if [[ -n "$signing_identity" && -n "$notary_profile" ]]; then
    xcrun notarytool submit "$zip_path" --keychain-profile "$notary_profile" --wait
    xcrun stapler staple -v "$bundle_dir"
    rm -f "$zip_path"
    ditto -c -k --keepParent "$bundle_dir" "$zip_path"
fi

# --- Styled DMG creation ---
dmg_bg="$repo_root/Assets/Brand/dmg-background@2x.png"

if ! create-dmg \
    --volname "$app_name" \
    --background "$dmg_bg" \
    --window-pos 200 120 \
    --window-size 660 400 \
    --icon-size 96 \
    --text-size 13 \
    --icon "$app_name.app" 180 210 \
    --hide-extension "$app_name.app" \
    --app-drop-link 480 210 \
    --no-internet-enable \
    "$dmg_path" \
    "$bundle_dir"; then
    echo "Styled DMG creation failed; falling back to a standard disk image." >&2
    rm -f "$dmg_path" "$package_root"/rw.*."$app_name".dmg(N)
    fallback_dir="$(mktemp -d)"
    ditto "$bundle_dir" "$fallback_dir/$app_name.app"
    ln -s /Applications "$fallback_dir/Applications"
    hdiutil create \
        -volname "$app_name" \
        -srcfolder "$fallback_dir" \
        -ov \
        -format UDZO \
        "$dmg_path"
    rm -rf "$fallback_dir"
fi

# Sign the DMG itself (required before notarization)
if [[ -n "$signing_identity" ]]; then
    codesign \
        --force \
        --sign "$signing_identity" \
        --timestamp \
        "$dmg_path"
fi

# Notarize and staple the DMG
if [[ -n "$signing_identity" && -n "$notary_profile" ]]; then
    xcrun notarytool submit "$dmg_path" --keychain-profile "$notary_profile" --wait
    xcrun stapler staple -v "$dmg_path"
fi

echo "Bundle: $bundle_dir"
echo "Archive: $zip_path"
echo "DMG: $dmg_path"
if [[ -n "$signing_identity" ]]; then
    echo "Signed with identity: $signing_identity"
elif [[ -n "$stable_identity" ]]; then
    echo "Signed with stable local identity: $stable_identity (not notarized)"
else
    echo "No signing identity configured; produced an ad-hoc local bundle."
fi

if [[ -n "$notary_profile" ]]; then
    echo "Notary profile: $notary_profile"
fi
