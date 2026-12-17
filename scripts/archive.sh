#!/bin/sh
# Archive a Release build with explicit hosted-service URLs, export a
# distribution-signed App Store Connect IPA, and verify both.
#
#   scripts/archive.sh testflight [archive-path]   # TestFlight validation
#   scripts/archive.sh production [archive-path]   # App Store Release
#
# Build-setting overrides take precedence over Local.xcconfig, so the archive
# cannot accidentally pick the wrong environment. With automatic signing,
# `xcodebuild archive` produces a development-signed archive; the distribution
# signing (and production `aps-environment`) is applied by -exportArchive.
set -eu

REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
MODE=${1:-production}
if [ "$MODE" != "production" ] && [ "$MODE" != "testflight" ]; then
  echo "usage: $0 [production|testflight] [archive-path]" >&2
  exit 2
fi
if [ "$MODE" = "production" ]; then
  RELAY_URL="https://raemote-push.pulsealkaid.com"
  ENTITLEMENT_URL="https://raemote-entitlement.pulsealkaid.com"
else
  RELAY_URL="https://raemote-push-sandbox.pulsealkaid.com"
  ENTITLEMENT_URL="https://raemote-entitlement-sandbox.pulsealkaid.com"
fi
APS_ENVIRONMENT="production"

if [ "${2:-}" != "" ]; then
  ARCHIVE_PATH=$2
else
  STAMP=$(date +%Y%m%d-%H%M%S)
  ARCHIVE_PATH="$REPO_DIR/build/Raemote Connector-$MODE-$STAMP.xcarchive"
fi
case "$ARCHIVE_PATH" in
  /*) ;;
  *) ARCHIVE_PATH="$REPO_DIR/$ARCHIVE_PATH" ;;
esac
EXPORT_DIR="${ARCHIVE_PATH%.xcarchive}-ipa"
if [ -e "$EXPORT_DIR" ]; then
  echo "export directory already exists: $EXPORT_DIR" >&2
  exit 1
fi

PROJECT="$REPO_DIR/Raemote Connector.xcodeproj"
SCHEME="Raemote Connector"

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "xcodebuild not found; run this on macOS with Xcode installed." >&2
  exit 1
fi

echo "Environment : $MODE"
echo "Push relay  : $RELAY_URL"
echo "Entitlement : $ENTITLEMENT_URL"
echo "APNs        : $APS_ENVIRONMENT"
echo "Archive     : $ARCHIVE_PATH"
echo "IPA         : $EXPORT_DIR"
mkdir -p "$(dirname "$ARCHIVE_PATH")"

cd "$REPO_DIR"
# Do not override CODE_SIGN_IDENTITY globally here: the override also reaches
# Swift package targets and conflicts with automatic signing. The archive is
# development-signed; -exportArchive below signs it for distribution.
xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" \
  -allowProvisioningUpdates \
  RAEMOTE_PUSH_RELAY_URL="$RELAY_URL" \
  RAEMOTE_ENTITLEMENT_URL="$ENTITLEMENT_URL" \
  RAEMOTE_APS_ENVIRONMENT="$APS_ENVIRONMENT" \
  archive

APP_PATH="$ARCHIVE_PATH/Products/Applications/Raemote Connector.app"
INFO_PLIST="$APP_PATH/Info.plist"
if [ ! -f "$INFO_PLIST" ]; then
  echo "archive finished but Info.plist was not found at $INFO_PLIST" >&2
  exit 1
fi

EXPORT_OPTIONS=$(mktemp "${TMPDIR:-/tmp}/raemote-export-options.XXXXXX")
EXTRACT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/raemote-ipa.XXXXXX")
cleanup() {
  rm -rf "$EXPORT_OPTIONS" "$EXTRACT_DIR"
}
trap cleanup 0 1 2 15

cat >"$EXPORT_OPTIONS" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>app-store-connect</string>
  <key>destination</key>
  <string>export</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>stripSwiftSymbols</key>
  <true/>
  <key>uploadSymbols</key>
  <true/>
</dict>
</plist>
PLIST

xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist "$EXPORT_OPTIONS" \
  -allowProvisioningUpdates

IPA_PATH=""
for candidate in "$EXPORT_DIR"/*.ipa; do
  if [ -f "$candidate" ]; then
    IPA_PATH=$candidate
    break
  fi
done
if [ "$IPA_PATH" = "" ]; then
  echo "export finished but no .ipa was found in $EXPORT_DIR" >&2
  exit 1
fi

ditto -x -k "$IPA_PATH" "$EXTRACT_DIR"
EXTRACTED_APP="$EXTRACT_DIR/Payload/Raemote Connector.app"

python3 - "$INFO_PLIST" "$EXTRACTED_APP/Info.plist" "$EXTRACTED_APP" \
  "$RELAY_URL" "$ENTITLEMENT_URL" "$APS_ENVIRONMENT" <<'PY'
import plistlib
import subprocess
import sys

archive_info_path, ipa_info_path, ipa_app_path, relay_url, entitlement_url, expected_aps = sys.argv[1:]

def fail(message):
    print(f"archive verification failed: {message}", file=sys.stderr)
    sys.exit(1)

def load_plist(path):
    try:
        with open(path, "rb") as handle:
            return plistlib.load(handle)
    except (OSError, plistlib.InvalidFileException, ValueError) as error:
        fail(f"could not read {path}: {error}")

def check_info(path):
    info = load_plist(path)
    if info.get("RaemotePushRelayURL") != relay_url:
        fail(f"RaemotePushRelayURL in {path} is {info.get('RaemotePushRelayURL')!r}, expected {relay_url!r}")
    if info.get("RaemoteEntitlementURL") != entitlement_url:
        fail(f"RaemoteEntitlementURL in {path} is {info.get('RaemoteEntitlementURL')!r}, expected {entitlement_url!r}")
    if info.get("RaemoteAPSEnvironment") != expected_aps:
        fail(f"RaemoteAPSEnvironment in {path} is {info.get('RaemoteAPSEnvironment')!r}, expected {expected_aps!r}")

check_info(archive_info_path)
check_info(ipa_info_path)

try:
    output = subprocess.check_output(
        ["codesign", "-d", "--entitlements", ":-", ipa_app_path],
        stderr=subprocess.DEVNULL,
    )
    entitlements = plistlib.loads(output)
except (OSError, subprocess.CalledProcessError, plistlib.InvalidFileException, ValueError) as error:
    fail(f"could not read exported IPA signed entitlements: {error}")

if entitlements.get("aps-environment") != expected_aps:
    fail(
        f"exported IPA signed aps-environment is {entitlements.get('aps-environment')!r}, "
        f"expected {expected_aps!r}"
    )

print("Verified archive and distribution-signed IPA (URLs and aps-environment=production).")
PY

echo
echo "Archive ready: $ARCHIVE_PATH"
echo "Distribution IPA: $IPA_PATH"
echo "Upload the IPA with Transporter, or distribute the archive from Xcode Organizer."
