# Building Raemote Connector

```sh
git clone https://github.com/raemote/raemote_connector_ios.git
cd raemote_connector_ios
cp Config/Local.xcconfig.example Config/Local.xcconfig
python3 scripts/vendor-deps.py
open "Raemote Connector.xcodeproj"
```

Edit `Config/Local.xcconfig` with your bundle id and, for device builds, Apple
team id; then select the **Raemote Connector** scheme and run.

## Prerequisites

- macOS with Xcode 27 or newer and an iOS 27 simulator.
- Network access for `python3 scripts/vendor-deps.py` on first setup (or
  after changing `scripts/vendor-deps.lock.json`). Pass `--proxy URL` or use
  `HTTPS_PROXY` if GitHub needs a proxy. After that, builds use the local
  packages in `Vendor/` with no network fetch.
- An Apple ID for device builds (a free account works).

## Local settings

`Config/Local.xcconfig` is gitignored:

| Setting | Value |
| --- | --- |
| `RAEMOTE_BUNDLE_ID` | Unique reverse-DNS bundle id, e.g. `com.yourname.raemote`. Leave the placeholder for simulator builds. |
| `RAEMOTE_DEVELOPMENT_TEAM` | Apple Developer team id for device builds; empty for simulator only. |
| `RAEMOTE_APP_GROUP` / `RAEMOTE_KEYCHAIN_GROUP` | App Group for the Notification Service Extension and a shared Keychain access group for push keys. Create both for your bundle id in the developer portal. |
| `RAEMOTE_PUSH_RELAY_URL` / `RAEMOTE_ENTITLEMENT_URL` | Optional overrides for self-hosted or loopback Workers. `Shared.xcconfig` already selects the hosted pair: Debug and TestFlight → `raemote-push-sandbox` + `raemote-entitlement-sandbox`; App Store Release → `raemote-push` + `raemote-entitlement`. Plain HTTP is accepted only for exact loopback hosts. |
| `RAEMOTE_PRO_ENABLED` | Build-time switch for the subscription UI. `Shared.xcconfig` defaults it to `NO` before launch: the subscription screen, menu entries, and plan-tier wording are hidden, with only the current notification quota shown. Set `YES` (in `Shared.xcconfig` or a `Local.xcconfig` override) to offer the subscription. |

The device's iroh identity is generated on first run and stored in the Keychain
under that bundle id. Changing the bundle id later makes the app look like a
new device to already-paired servers. No API keys, tokens, certificates, or
provisioning profiles are needed; pairing tokens come from your own server at
runtime.

## Command line

```sh
xcodebuild -project "Raemote Connector.xcodeproj" -scheme "Raemote Connector" \
  -destination 'generic/platform=iOS Simulator' build

xcodebuild -project "Raemote Connector.xcodeproj" -scheme "Raemote Connector" \
  -destination 'platform=iOS Simulator,name=iPhone 17' test
```

## Archiving for TestFlight / App Store

Set the Release service pair with the helper, then archive in Xcode:

```sh
scripts/set-environment.sh testflight   # TestFlight validation (sandbox pair)
scripts/set-environment.sh production   # App Store Release (production pair)
```

The script updates a managed block in the gitignored `Config/Local.xcconfig`
with `RAEMOTE_PUSH_RELAY_URL[config=Release]` and
`RAEMOTE_ENTITLEMENT_URL[config=Release]`. Debug keeps using the sandbox pair
from `Shared.xcconfig`. In Xcode select the **Raemote Connector** scheme and use
**Product > Archive**, then **Distribute App**.

`testflight` sets the sandbox relay + sandbox entitlement URLs, so TestFlight
purchases stay in the sandbox database and never touch production quota state.
TestFlight builds still use production APNs (`aps-environment=production`),
which the sandbox relay accepts and routes to the production APNs endpoint.

Before submitting the App Store release, run
`scripts/set-environment.sh production` so the archive points at the
production pair. Switch back to `testflight` for any later TestFlight build.

App Review tests the `production` archive with Sandbox StoreKit. Before
submitting, temporarily set production entitlement `APPLE_ENVIRONMENT=both` for
the review window and restore `production` after approval; see
`raemote_entitlement/README.md`.

## Contributor notes

- `scripts/vendor-deps.lock.json` pins all Swift packages and binary
  XCFrameworks; `Vendor/` is gitignored and re-created by
  `scripts/vendor-deps.py`. The project uses `XCLocalSwiftPackageReference`
  entries pointing at `Vendor/...` (not remote package references).
- Bundle id comes from `Config/Shared.xcconfig` plus the local override; derive
  the Keychain service from `Bundle.main.bundleIdentifier` at runtime.
- Run `scripts/set-environment.sh testflight` before a TestFlight archive
  and `scripts/set-environment.sh production` before the App Store archive,
  then use Product > Archive in Xcode. App Review requires a temporary
  `APPLE_ENVIRONMENT=both` window on production entitlement; keep it as short
  as possible and restore `production` after approval.
- App Group and shared Keychain group identifiers are compile-time settings
  (build settings expand into the Info.plist); the installed app's build must
  match what the Notification Service Extension expects.

## Troubleshooting

- **`xcodebuild` cannot find `IrohLib` / `GhosttyTerminal` / `NIOSSH`** —
  run `python3 scripts/vendor-deps.py` (with `--proxy` or `HTTPS_PROXY` if
  needed), then reopen the project.
- **Device build asks for a team** — set `RAEMOTE_DEVELOPMENT_TEAM` and select
  the same team in the target's Signing settings.
- **App connects but shows no apps** — the paired server has no discovered
  apps; run `raemote discover --verbose` on the server.
