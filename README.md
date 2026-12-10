# Raemote Connector (iOS)

The iPhone/iPad client for [Raemote](https://github.com/raemote/raemote_cli).
It pairs with a Raemote server on your computer, lists the web apps that server
finds, and opens them over an end-to-end encrypted
[iroh](https://www.iroh.computer/) connection — from any network, with no port
forwarding and no account.

<a href="https://testflight.apple.com/join/3AQeWyUR"><img src="testflight_badge.svg" alt="Available on TestFlight" height="64"></a>

## Build

```sh
git clone https://github.com/raemote/raemote_connector_ios.git
cd raemote_connector_ios
cp Config/Local.xcconfig.example Config/Local.xcconfig   # your bundle id + Apple team
open "Raemote Connector.xcodeproj"
```

Xcode 27 or newer (deployment target iOS 18.6). The `iroh-ffi`, `libghostty-spm`
and `swift-nio-ssh` packages are fetched from GitHub on the first build, and
**no keys, tokens or certificates are needed** — [BUILDING.md](BUILDING.md)
covers the two values you supply, plus the command-line build and test.

## What it does

- Keeps a persistent device identity in the Keychain; pairs once, by QR code or
  link.
- Uses iroh's mDNS local-address records through the system Bonjour resolver,
  so a paired server on the same Wi-Fi gets a direct path immediately instead
  of waiting for relay/public-DNS discovery. iOS asks for Local Network
  permission on first use.
- Opens each app in `SFSafariViewController` through an in-app loopback proxy
  with a stable per-app origin, so logins and site data survive relaunches. An
  app lives only while its screen is open — Done (or Back) closes it, and the
  Recent tab is history, not live tabs.
- When the server enables sshd forwarding (`raemote config set sshd.enabled true`), a
  dedicated **SSH Shell** button opens a terminal over the same iroh tunnel.
  **SSH Public Key** (also in About) asks which kind of key to keep before it
  creates one: post-quantum ML-DSA-44 + Ed25519 is listed first and recommended,
  and ECDSA P-256 (Secure Enclave), Ed25519 or ECDSA P-384 can be picked
  instead — but a classic key is only created after a confirmation that a
  quantum computer could forge it. ML-DSA-44 cannot be created yet (the SSH
  client library has no `ssh-mldsa44-ed25519` support, apple/swift-nio-ssh#269),
  so the row says so instead of pretending; the default becomes post-quantum the
  day that lands. **Change Key…** rotates the key later. Export the public half
  as an `authorized_keys` line; the SSH sheet then prefers the key and still
  offers password login as a fallback. The terminal is Ghostty
  via libghostty-spm. A session keeps running while you switch tabs inside the
  app (its surface is hidden, not destroyed); leaving the app or killing it
  ends sessions. Its toolbar has an **Aa — Terminal Font** button: pick the
  family (only monospaced ones are offered) and a 8–32 pt size, with a live
  preview; the choice is remembered for every session and applies to the
  running shell in place — the grid is re-measured, nothing is reconnected.
  The number is a real iOS point size: the emulator counts CSS points (96 dpi),
  so it is converted on the way in, and a test measures the resulting cell box
  against the preview font's own metrics.
  Recent SSH destinations are listed on the Recent tab.
- Shows connection status, and can invite another
  device to the same server — choosing up front whether they get exactly
  this device's access or only the apps you pick.
- Checks at most once a day for a newer raemote **server** release and shows an
  update banner. Tapping it lists the outdated servers and gives the install
  command to copy (or run in the server's SSH Shell); `raemote update` works
  once the server is on a CLI version that has that subcommand.

It needs a server to be useful:
[raemote/raemote_cli](https://github.com/raemote/raemote_cli) installs with
one command.

## Troubleshooting

- **"Not Secure Connection Warning" page when opening an app** — Safari (which
  renders apps in-app) can show a full-page HTTP warning for the loopback
  origin. The connection itself is end-to-end encrypted by iroh; the warning is
  a Safari setting, not a problem with Raemote. Turn it off in
  *Settings → Apps → Safari → Privacy & Security → Not Secure Connection
  Warning*.
- **"Missing package product 'GhosttyTerminal' / 'NIOSSH' / 'NIOPosix'" after
  pulling new package references** — Xcode keeps an in-memory package graph.
  Quit Xcode (⌘Q) and reopen the project, or use
  *File → Packages → Resolve Package Versions*. Avoid *Reset Package Caches*
  unless necessary: the Ghostty XCFramework is a 77 MB download from GitHub and
  can time out on some networks. The command-line build resolves the same graph
  independently (`xcodebuild -resolvePackageDependencies`).

## Docs and license

[BUILDING.md](BUILDING.md) · [SECURITY.md](SECURITY.md) · [PRIVACY.md](PRIVACY.md)
· AGPL-3.0-or-later — see [LICENSE](LICENSE). Bundled third-party license texts
are listed in
[ThirdPartyLicenses/THIRD_PARTY_LICENSES.md](Raemote%20Connector/ThirdPartyLicenses/THIRD_PARTY_LICENSES.md)
and readable in the app under About → Third-party licenses.
