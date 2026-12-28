#!/usr/bin/env bash
# Build → archive → export → upload the app to TestFlight in one shot.
# Bumps CURRENT_PROJECT_VERSION automatically (App Store requires every upload
# to have a higher build number than the last).
set -euo pipefail

cd "$(dirname "$0")/.."

KEY_ID="P8Y337A8RC"
ISSUER_ID="141a8ead-b829-4e58-b9ff-b8c95f8c4ed9"
KEY_PATH="$HOME/.appstoreconnect/private_keys/AuthKey_${KEY_ID}.p8"
# Signing is cloud-managed (no Apple Distribution cert in the local keychain), so
# xcodebuild must authenticate to Apple's provisioning service itself. Without these
# it uses the Xcode account session, which expires and then the export fails with
# 'No signing certificate "iOS Distribution" found'.
PROVISIONING_AUTH=(
    -allowProvisioningUpdates
    -authenticationKeyPath "$KEY_PATH"
    -authenticationKeyID "$KEY_ID"
    -authenticationKeyIssuerID "$ISSUER_ID"
)
ARCHIVE_PATH="/tmp/Menu.xcarchive"
EXPORT_PATH="/tmp/Menu-export"
EXPORT_OPTIONS="/tmp/Menu-ExportOptions.plist"

# --- bump build number in project.yml ---
current=$(awk '/^[[:space:]]+CURRENT_PROJECT_VERSION:/ {gsub(/"/,"",$2); print $2; exit}' project.yml)
next=$((current + 1))
echo "▸ bumping CURRENT_PROJECT_VERSION: $current → $next"
# replace ALL CURRENT_PROJECT_VERSION lines (one per target — must stay in lockstep)
sed -i '' "s/CURRENT_PROJECT_VERSION: \"$current\"/CURRENT_PROJECT_VERSION: \"$next\"/g" project.yml

# --- bundle the current data (what a fresh install shows before its first fetch) ---
echo "▸ seeding data"
./scripts/seed.sh

# --- regenerate project + archive ---
echo "▸ xcodegen"
# Export signs with the team distribution key, which only signing.keychain lets codesign use unprompted.
"$HOME/repos/claude-config/mac/bin/signing-keychain"
xcodegen generate >/dev/null

echo "▸ archiving (Release)"
rm -rf "$ARCHIVE_PATH"
xcodebuild -project Menu.xcodeproj -scheme Menu \
    -destination "generic/platform=iOS" -configuration Release \
    -archivePath "$ARCHIVE_PATH" archive \
    "${PROVISIONING_AUTH[@]}" \
    -quiet

# --- what reads a crash of this build back to its line, kept for good; without it nothing is uploaded ---
echo "▸ keeping the crash symbols"
"$HOME/repos/health/responder/bin/keep-symbols" "$ARCHIVE_PATH"

# --- export ---
cat > "$EXPORT_OPTIONS" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>app-store-connect</string>
    <key>destination</key><string>export</string>
    <key>teamID</key><string>XMH4AVFC78</string>
    <key>signingStyle</key><string>automatic</string>
    <key>uploadSymbols</key><true/>
    <key>uploadBitcode</key><false/>
</dict>
</plist>
PLIST

echo "▸ exporting IPA"
rm -rf "$EXPORT_PATH"
xcodebuild -exportArchive \
    -archivePath "$ARCHIVE_PATH" \
    -exportPath "$EXPORT_PATH" \
    -exportOptionsPlist "$EXPORT_OPTIONS" \
    "${PROVISIONING_AUTH[@]}" \
    -quiet

# --- upload ---
echo "▸ uploading to App Store Connect"
xcrun altool --upload-app \
    -f "$EXPORT_PATH/Menu.ipa" \
    -t ios \
    --apiKey "$KEY_ID" \
    --apiIssuer "$ISSUER_ID"

# --- public-link testers: external groups never pick up a build on their own ---
echo "▸ adding build $next to capExt (waits for processing)"
./scripts/testflight_public.py "$next"

echo "✓ done — build $next is on TestFlight for the internal group and the public link."
