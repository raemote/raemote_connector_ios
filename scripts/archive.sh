#!/bin/sh
# Archive a Release build with explicit hosted-service URLs.
#
#   scripts/archive.sh production [archive-path]   # App Store Release
#   scripts/archive.sh testflight [archive-path]   # TestFlight validation
#
# Build-setting overrides take precedence over Local.xcconfig, so the archive
# cannot accidentally pick the wrong environment. After archiving, the script
# verifies the built Info.plist and signed APNs entitlement.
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
mkdir -p "$(dirname "$ARCHIVE_PATH")"

cd "$REPO_DIR"
xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE_PATH" \
  -allowProvisioningUpdates \
  CODE_SIGN_STYLE=Automatic \
  CODE_SIGN_IDENTITY="Apple Distribution" \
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

python3 - "$APP_PATH" "$INFO_PLIST" "$RELAY_URL" "$ENTITLEMENT_URL" "$APS_ENVIRONMENT" <<'PY'
import plistlib
import subprocess
import sys

app_path, info_path, relay_url, entitlement_url, aps_environment = sys.argv[1:]

with open(info_path, "rb") as handle:
    info = plistlib.load(handle)

def fail(message):
    print(f"archive verification failed: {message}", file=sys.stderr)
    sys.exit(1)

if info.get("RaemotePushRelayURL") != relay_url:
    fail(f"RaemotePushRelayURL is {info.get('RaemotePushRelayURL')!r}, expected {relay_url!r}")
if info.get("RaemoteEntitlementURL") != entitlement_url:
    fail(f"RaemoteEntitlementURL is {info.get('RaemoteEntitlementURL')!r}, expected {entitlement_url!r}")
if info.get("RaemoteAPSEnvironment") != aps_environment:
    fail(f"RaemoteAPSEnvironment is {info.get('RaemoteAPSEnvironment')!r}, expected {aps_environment!r}")

try:
    output = subprocess.check_output(
        ["codesign", "-d", "--entitlements", ":-", app_path],
        stderr=subprocess.DEVNULL,
    )
    entitlements = plistlib.loads(output)
    if entitlements.get("aps-environment") != aps_environment:
        fail(
            f"signed aps-environment is {entitlements.get('aps-environment')!r}, "
            f"expected {aps_environment!r}"
        )
except (OSError, subprocess.CalledProcessError, plistlib.InvalidFileException, ValueError) as error:
    fail(f"could not read signed entitlements: {error}")

print("Verified archived Info.plist and signed aps-environment.")
PY

echo
echo "Archive ready: $ARCHIVE_PATH"
echo "Open it with: open \"$ARCHIVE_PATH\""
echo "Then distribute through Xcode Organizer (TestFlight or App Store)."
