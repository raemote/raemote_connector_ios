# Security Policy

Raemote Connector holds device keys and can reach web apps and SSH on the
servers you pair with. We welcome security reports and prefer private
disclosure.

## Supported versions

The latest release and `main` receive fixes. Older builds are not patched.

## Reporting a vulnerability

**Please do not open a public issue for a security problem.**

Report privately to:

> **cool@lyuhj.top**

If that address is unavailable, open a minimal public issue that says only
"security contact requested" (no details) and we will reach out.

Please include, where possible:

- what you were doing and what you expected;
- the impact (what an attacker gains);
- steps to reproduce, or a proof of concept;
- the app version (About screen) and iOS version;
- any suggested fix.

## What to expect

- We acknowledge reports as soon as we can.
- We confirm the problem and its impact, and keep you posted while we work on a
  fix.
- With your permission, we credit you in the release notes.

## Scope

In scope:

- pairing and device identity: token handling, Keychain entries, and
  server-removal/device-revocation behavior;
- the loopback proxy and tunnel: request rewriting, isolation between servers
  and apps, and the per-launch secret gate (`ProxyAuth`);
- anything that lets one paired server or app read another's data or reach
  something outside its grant;
- deep links (`raemote://`), the QR scanner, and share paths;
- SSH keys, SSH terminal handling, and push notification encryption/relay
  communication;
- StoreKit purchase verification and the anonymous push account.

Out of scope:

- the security of apps you choose to expose or your own server host;
- iOS, WebKit, or iroh/QUIC vulnerabilities — report those upstream (we are
  interested if the app makes one reachable);
- an attacker who already controls your unlocked phone or a jailbroken device.

See the server repository's
[`docs/threat-model.md`](https://github.com/raemote/raemote_cli/blob/main/docs/threat-model.md)
and
[`SECURITY.md`](https://github.com/raemote/raemote_cli/blob/main/SECURITY.md)
for server-side considerations.
