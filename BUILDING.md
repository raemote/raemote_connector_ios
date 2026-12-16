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

## Troubleshooting

- **`xcodebuild` cannot find `IrohLib` / `GhosttyTerminal` / `NIOSSH`** —
  run `python3 scripts/vendor-deps.py` (with `--proxy` or `HTTPS_PROXY` if
  needed), then reopen the project.
- **Device build asks for a team** — set `RAEMOTE_DEVELOPMENT_TEAM` and select
  the same team in the target's Signing settings.
- **App connects but shows no apps** — the paired server has no discovered
  apps; run `raemote discover --verbose` on the server.
