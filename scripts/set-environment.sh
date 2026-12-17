#!/bin/sh
# Select the hosted push/entitlement services for Release archives by editing
# the gitignored Config/Local.xcconfig. Archive and distribute in Xcode after
# running this script.
#
#   scripts/set-environment.sh testflight   # Release -> sandbox pair
#   scripts/set-environment.sh production   # Release -> production pair
set -eu

REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
MODE=${1:-}
case "$MODE" in
  testflight)
    LABEL="TestFlight (sandbox services)"
    RELAY_URL="https://raemote-push-sandbox.pulsealkaid.com"
    ENTITLEMENT_URL="https://raemote-entitlement-sandbox.pulsealkaid.com"
    RELAY_CFG='https:/$()/raemote-push-sandbox.pulsealkaid.com'
    ENTITLEMENT_CFG='https:/$()/raemote-entitlement-sandbox.pulsealkaid.com'
    ;;
  production)
    LABEL="App Store (production services)"
    RELAY_URL="https://raemote-push.pulsealkaid.com"
    ENTITLEMENT_URL="https://raemote-entitlement.pulsealkaid.com"
    RELAY_CFG='https:/$()/raemote-push.pulsealkaid.com'
    ENTITLEMENT_CFG='https:/$()/raemote-entitlement.pulsealkaid.com'
    ;;
  *)
    echo "usage: $0 testflight|production" >&2
    exit 2
    ;;
esac

CONFIG="$REPO_DIR/Config/Local.xcconfig"
if [ ! -f "$CONFIG" ]; then
  echo "missing $CONFIG; copy Config/Local.xcconfig.example first" >&2
  exit 1
fi

python3 - "$CONFIG" "$RELAY_CFG" "$ENTITLEMENT_CFG" <<'PY'
import pathlib
import sys

config_path, relay, entitlement = sys.argv[1:]
path = pathlib.Path(config_path)
start = "// >>> raemote hosted services (managed by scripts/set-environment.sh)"
end = "// <<< raemote hosted services"

lines = path.read_text().splitlines()
kept = []
in_block = False
for line in lines:
    stripped = line.strip()
    if stripped == start:
        in_block = True
        continue
    if in_block:
        if stripped == end:
            in_block = False
        continue
    if stripped.startswith(
        ("RAEMOTE_PUSH_RELAY_URL[config=Release]", "RAEMOTE_ENTITLEMENT_URL[config=Release]")
    ):
        continue
    kept.append(line)

while kept and kept[-1] == "":
    kept.pop()
if kept:
    kept.append("")
kept.extend([
    start,
    f"RAEMOTE_PUSH_RELAY_URL[config=Release] = {relay}",
    f"RAEMOTE_ENTITLEMENT_URL[config=Release] = {entitlement}",
    end,
])
path.write_text("\n".join(kept) + "\n")
PY

echo "Release services: $LABEL"
echo "  Push relay : $RELAY_URL"
echo "  Entitlement: $ENTITLEMENT_URL"
echo "Updated $CONFIG"
echo "Next: in Xcode, select the Raemote Connector scheme and use Product > Archive,"
echo "then Distribute App (TestFlight or App Store Connect)."
