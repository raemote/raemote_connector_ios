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
| `RAEMOTE_PUSH_RELAY_URL` / `RAEMOTE_ENTITLEMENT_URL` | Optional overrides for self-hosted or loopback Workers. `Shared.xcconfig` already selects the hosted pair: Debug → `raemote-push-sandbox` + `raemote-entitlement-sandbox`; Release → `raemote-push` + `raemote-entitlement`. Plain HTTP is accepted only for exact loopback hosts. |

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

## Contributor notes

- `scripts/vendor-deps.lock.json` pins all Swift packages and binary
  XCFrameworks; `Vendor/` is gitignored and re-created by
  `scripts/vendor-deps.py`. The project uses `XCLocalSwiftPackageReference`
  entries pointing at `Vendor/...` (not remote package references).
- Bundle id comes from `Config/Shared.xcconfig` plus the local override; derive
  the Keychain service from `Bundle.main.bundleIdentifier` at runtime.
- For a TestFlight validation build, temporarily override both
  `RAEMOTE_PUSH_RELAY_URL` and `RAEMOTE_ENTITLEMENT_URL` in `Local.xcconfig` to
  the sandbox pair, then archive. Before archiving the App Store Release build,
  remove those overrides so `Shared.xcconfig` selects production. The sandbox
  push relay accepts both development and production APNs tokens, so TestFlight
  push works even though TestFlight builds use production APNs.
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
