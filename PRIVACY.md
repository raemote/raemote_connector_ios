# Privacy Policy

This policy covers the Raemote Connector app.

## The short version

- The core app has no account and no sign-in.
- No advertising, analytics, or tracking.
- The app talks to the servers you pair with, plus the optional services
  described below for push notifications, subscriptions, and update checks.

## Stored on your phone

In the app's container and Keychain:

- the device's iroh private key in the Keychain, marked
  `AfterFirstUnlockThisDeviceOnly` — not synced to iCloud and not restored onto
  another device from a backup;
- paired servers (node ids, names, cached app lists);
- per-app state: local proxy port, optional launch path, cached icon, and recent
  app history;
- the device's display name;
- optional SSH keys in the Keychain, recent SSH destinations (no passwords),
  and terminal font preference;
- optional push settings and per-server notification encryption keys;
- if you use push or a subscription, an anonymous account id and verifier in the
  Keychain. This item is synchronizable through iCloud Keychain so devices
  signed into the same Apple ID share the account and its plan; if iCloud
  Keychain is unavailable it is stored device-only.

Website data (cookies, local storage) for apps you open is kept by Safari/WebKit
on the device for that app's loopback origin, so logins survive. You can clear
it in iOS Safari's website-data settings.

## Your servers

When you pair and open apps, your server stores this device's identity and
display name. If you enable push, the server stores one push credential per
Raemote account that enables it and the
settings needed to send notifications.

## Optional push notifications

Push is off by default. When enabled:

- The app registers an APNs device token with the configured push relay; the
  hosted relay stores it encrypted at rest.
- Your server sends encrypted notification payloads through that relay to APNs
  and the phone. The relay and APNs see routing metadata (device/message ids,
  timestamps, sizes), not the title, body, or tap target.
- The hosted relay stores an anonymous account id, plan snapshot, server
  credential hash, and device registration to enforce quotas.
- A self-hosted relay is operated by you under your own policy.

## Purchases

App Store purchases are processed by Apple. To verify a subscription and
activate a plan, the app creates an anonymous account id on the device and sends
it with the App Store signed transaction to Raemote's subscription service. It
does not receive your Apple ID or payment details. The resulting plan is shared
with the push relay. The App Store subscription itself is managed in your Apple
ID settings.

## Network traffic

- App traffic travels over an end-to-end encrypted
  [iroh](https://www.iroh.computer/) connection. iroh's relay and discovery
  infrastructure can see connection metadata (endpoints, timing, size), not
  contents.
- On a LAN, the app reads the paired server's Bonjour `_irohv1._udp` record to
  find its local address. iOS asks for Local Network permission before browsing.
- The app checks for a newer server release on GitHub or Gitee at most once a
  day.
- Push notifications use the configured push relay and Apple's APNs.

## Choices

- Remove a server in the app to forget it; revoke devices on the server with
  `raemote devices revoke <node-id>`.
- **Delete Raemote Account** in notification settings deletes the invisible
  account, server credentials, device bindings, and notification keys held by
  Raemote. It does not cancel an App Store subscription.
- Deleting the app removes its Keychain entries and local data. Safari website
  data is cleared separately in iOS settings.

## Third parties

- **iroh** — relay and discovery infrastructure run by
  [n0](https://www.iroh.computer/), subject to their terms.
- **Apple** — APNs, StoreKit, the Keychain, and Safari/WebKit.
- **GitHub / Gitee** — server update checks and release downloads.

## Contact

Questions or concerns: **cool@lyuhj.top**. The server's policy is
[`PRIVACY.md`](https://github.com/raemote/raemote_cli/blob/main/PRIVACY.md).
