# Raemote Connector (iOS)

The iPhone/iPad client for [Raemote](https://github.com/raemote/raemote_cli).
It pairs with a Raemote server on your computer, lists the web apps that server
finds, and opens them over an end-to-end encrypted
[iroh](https://www.iroh.computer/) connection — with no port forwarding and no
account.

<a href="https://testflight.apple.com/join/3AQeWyUR"><img src="testflight_badge.svg" alt="Available on TestFlight" height="64"></a>

## Build

```sh
git clone https://github.com/raemote/raemote_connector_ios.git
cd raemote_connector_ios
cp Config/Local.xcconfig.example Config/Local.xcconfig   # bundle id + Apple team
python3 scripts/vendor-deps.py                           # populate local Swift packages
open "Raemote Connector.xcodeproj"
```

Swift packages (`iroh-ffi`, `libghostty-spm`, `swift-nio-ssh`, and their
transitive dependencies) are vendored under `Vendor/` (gitignored) and the
Xcode project references those local packages, so builds do not fetch from
GitHub. `scripts/vendor-deps.lock.json` pins versions and artifact checksums;
use `python3 scripts/vendor-deps.py --proxy http://127.0.0.1:10808` (or
`HTTPS_PROXY`) to download/update through a proxy. See
[BUILDING.md](BUILDING.md) for local settings (including self-hosted push URLs)
and command-line builds.

## Features

- **Pairing and servers** — persistent Keychain identity, QR or link pairing,
  per-server aliases, connection status with narrated progress, and live
  connection logs. A paired device can invite another device with the same
  access or a narrowed app allowlist.
- **Web apps** — each app opens in `SFSafariViewController` through a stable
  per-app, publicly trusted HTTPS origin
  (`https://<app-slug>-<node8>.r.pulsealkaid.com:<port>`, backed by a shared
  loopback wildcard certificate), so logins, Secure cookies, Passkeys, service
  workers and site data survive relaunches and Safari shows no “Not Secure”
  warning. An app exists only while its screen is open; Recent is history, not
  live tabs.
- **Local network** — discovers a paired server's iroh endpoint through Bonjour
  (`_irohv1._udp`) for an immediate direct path on the same LAN.
- **SSH (opt-in)** — when the server enables `sshd.enabled`, opens a Ghostty
  terminal over iroh with recent SSH destinations. Choose the SSH key type on
  the **SSH Public Key** screen: ML-DSA-44 + Ed25519 is listed first and
  recommended (not creatable until the SSH library supports it), followed by
  ECDSA P-256, Ed25519, and ECDSA P-384; a classic key requires explicit
  confirmation, and **Change Key…** rotates it later. The terminal has a live
  font picker (monospaced families, 8–32 pt). Going back hides a shell without
  disconnecting it, and several servers can keep shells connected at once;
  backgrounding the app or pressing Disconnect ends them. The login sheet can
  also open **tmux control mode** (`tmux -u -CC new-session -A -s <name>`):
  each tmux window is a native tab, each pane is a natively laid-out split
  with its own Ghostty emulator (cursor and terminal modes are restored with
  the snapshot when a pane’s surface is rebuilt), and the tmux window is
  resized to the device’s grid so the layout adapts to phone and iPad screens.
  Drag the divider between adjacent panes to resize them, and use the tmux
  menu to zoom or unzoom the focused pane. Typing is forwarded with `send-keys`;
  tmux prefix key bindings are not forwarded (use the in-app New Window /
  Split / Close actions). The tmux session keeps
  running on the server when the app disconnects or backgrounds.
- **Push notifications (opt-in)** — per-server toggle, test notification, and
  end-to-end encrypted content. The official build uses the hosted Raemote push
  relay and entitlement service: enabling a server creates an invisible account
  (synced across the same Apple ID's devices via iCloud Keychain when available,
  so iPhone and iPad share one plan while family members keep their own accounts),
  asks the server for an enrollment proof, exchanges it for a server credential,
  installs it into `raemoted` over iroh, and registers the phone's APNs token.
  A dedicated **Notifications** tab keeps the newest 100 notifications (updated
  live as they arrive, deduplicated by message id), shows today's account-wide
  quota through any push-enabled server, and only links to Raemote Pro when
  `RAEMOTE_PRO_ENABLED` is `YES` (the pre-launch default is `NO`, which hides
  the Pro page/entries and all Free/Pro plan wording). `Shared.xcconfig`
  chooses the hosted pair by build configuration: Debug and TestFlight builds
  use the sandbox entitlement + push relay (`raemote-entitlement-sandbox`,
  `raemote-push-sandbox`; the sandbox relay accepts TestFlight's production APNs
  tokens), while the App Store Release build uses the production pair
  (`raemote-entitlement`, `raemote-push`). Run
  `scripts/set-environment.sh testflight` or `production` to set the Release
  URLs in `Config/Local.xcconfig`, then archive in Xcode; App Review uses the
  production build with a temporary server-side Sandbox window. Self-hosted or
  loopback Workers override the URLs in `Config/Local.xcconfig` (see
  BUILDING.md).
- **Raemote Pro** — an optional auto-renewable subscription for higher daily
  notification quota and more devices/servers (limits come from the relay's
  plan policy via `GET /v1/plans`, so they are configuration, not an app
  release). The subscription screen supports Restore Purchases and Manage
  Subscription; **Delete Raemote Account** removes relay-side account data
  without cancelling the App Store subscription. The whole Pro surface is
  gated by the build-time `RAEMOTE_PRO_ENABLED` switch (default `NO` until
  launch); when off, the app mentions only the current notification quota.
- **Server updates** — checks at most once a day for a newer server release and
  shows the install command when a paired server is behind.

A server is required:
[raemote/raemote_cli](https://github.com/raemote/raemote_cli) installs with one
command.

## Troubleshooting

- **“Couldn't download the secure-origin certificate”** — the app fetches the
  shared loopback certificate bundle (`https://raemote.github.io/origins/r.pulsealkaid.com/identity.p12`)
  once and caches it in Application Support. Check the device's network
  connection and tap Try Again; a previously cached bundle is reused offline.
- **Missing `GhosttyTerminal` / `NIOSSH` products after pulling changes** —
  run `python3 scripts/vendor-deps.py` (pass `--proxy` or set `HTTPS_PROXY` if
  needed) to populate `Vendor/`, then quit Xcode and reopen the project.
- **Notifications don't arrive** — confirm the server toggle is on and shows
  **Registered**, send a test from the app, then check `raemote status` on the
  server for push plan/relay errors. Multiple accounts can enable the same server;
  `raemoted` keeps a separate credential per account and routes each phone's
  registration and pushes through its own account. Debug builds register development APNs
  tokens with the sandbox relay; Release builds register production tokens with
  the production relay, so a mismatch between build configuration and relay
  environment is rejected at registration.

## Docs and license

[BUILDING.md](BUILDING.md) · [APP_STORE.md](APP_STORE.md) · [SECURITY.md](SECURITY.md)
· [PRIVACY.md](PRIVACY.md) · AGPL-3.0-or-later — see [LICENSE](LICENSE). Third-party license texts are
listed in
[ThirdPartyLicenses/THIRD_PARTY_LICENSES.md](Raemote%20Connector/ThirdPartyLicenses/THIRD_PARTY_LICENSES.md)
and in the app under About → Third-party licenses.
