# App Store listing copy

Source of truth for the App Store Connect listing, kept in step with the
website and the CLI README. Paste the fields into App Store Connect (English
primary, Simplified Chinese localization); character limits are checked below.
The app name matches the current bundle display name; adjust only if the App
Store Connect product name is changed deliberately.

## English (primary)

- **Name** (≤30): `Raemote Connector`
- **Subtitle** (≤30): `Your dashboards, from anywhere`
- **Promotional text** (≤170): `Your self-hosted dashboards, admin panels, and dev servers — on your phone from anywhere. No account, no VPN, no port forwarding.`
- **Keywords** (≤100): `homelab,dashboard,admin panel,dev server,self-hosted,ssh,remote,localhost,no vpn,grafana,portainer`
- **Support URL**: <https://raemote.github.io/>
- **Marketing URL**: <https://raemote.github.io/>
- **Privacy Policy URL**: <https://github.com/raemote/raemote_connector_ios/blob/main/PRIVACY.md>

### Description

```text
Your self-hosted dashboards, admin panels, and dev servers — on your iPhone or
iPad, from anywhere.

A lot of what you run on your own computer only has a web UI: Grafana, Portainer,
a dev server, a database admin, something you built with an AI agent this
afternoon. Raemote finds the web apps already running on your computer and lists
them in the app. Tap one and it opens in Safari, logged in exactly as it is at
home. Apps that already have native clients — Jellyfin, Home Assistant, Immich —
work too.

HOW IT WORKS
1. Install the Raemote server on the Mac or Linux machine that runs your apps
   (one command; the server is free and open source).
2. Scan the server's pairing QR code with this app.
3. Your apps appear in a list. Tap one to open it.

No account. No VPN. No port forwarding. Nothing is published to the public
internet: only devices you explicitly pair can connect, and you can revoke any
device at any time.

BUILT FOR THE LONG TAIL
- Dashboards and status pages
- Admin panels and container/hypervisor UIs
- Dev servers, previews, notebooks and database admins
- Self-hosted everyday tools without a phone app of their own
- Also works with apps that have native clients, like Jellyfin, Home Assistant
  and Immich

REAL APPS IN REAL SAFARI
Each app opens on its own stable, publicly trusted HTTPS origin, so logins,
Secure cookies, Passkeys and service workers survive relaunches. Closing an app
tears down its tunnel; there are no hidden background tabs. The Recent tab is
history, not a live tab.

PRIVATE BY DEFAULT
The connection is end-to-end encrypted and goes directly between your phone and
your computer when the network allows it; otherwise a public relay forwards
traffic it cannot read. Pairing uses a short-lived token, and failed attempts
lock it out. On the same Wi-Fi, Bonjour gives the app a direct path from the
first dial.

OPTIONAL SSH
Turn on SSH forwarding on the server and open a real terminal over the same
encrypted tunnel, with your own sshd handling keys and passwords. SSH is a
separate per-device grant, off by default.

OPTIONAL NOTIFICATIONS
Opt in per server to receive encrypted notifications when a server event
happens — disk space, deadlines, a new server release — or when a local webhook
is called. A dedicated Notifications tab keeps recent history and today's
quota. Notifications are opt-in and need a relay; self-hosters can run their
own.

REQUIREMENTS
- A Mac (Apple Silicon or Intel) or Linux machine (x86_64 or arm64) running the
  Raemote server. Setup instructions: https://raemote.github.io/
- iOS or iPadOS 18.6 or later.
- Local Network permission is used only to find a paired server on the same LAN.
```

## Simplified Chinese (zh-Hans)

- **Name** (≤30): `Raemote Connector`
- **Subtitle** (≤30): `仪表盘、管理面板，随处可用`
- **Promotional text** (≤170): `你自托管的仪表盘、管理面板和开发服务器——在手机上随处打开。无需账号，无需 VPN，无需端口转发。`
- **Keywords** (≤100): `homelab,仪表盘,管理面板,开发服务器,自托管,SSH,远程访问,localhost,无需VPN,Grafana,Portainer`

### 描述

```text
你的仪表盘、管理面板、开发服务器——在 iPhone 或 iPad 上随处可用。

你自己电脑上跑的很多东西只有网页界面：Grafana、Portainer、一个开发服务器、
数据库后台，或者你今天下午刚用 AI 搭出来的小工具。Raemote 会找到电脑上已经在
运行的网页应用，列在 App 里。点开就在 Safari 中打开，登录状态和家里一模一样。
已经有原生客户端的应用——Jellyfin、Home Assistant、Immich——也一样能用。

怎么用
1. 在跑应用的 Mac 或 Linux 机器上安装 Raemote 服务端（一条命令；服务端免费开源）。
2. 用这个 App 扫描服务端的配对二维码。
3. 应用出现在列表里，点开就能用。

无需账号。无需 VPN。无需端口转发。不会把任何东西发布到公网：只有你明确配对过的
设备才能连接，而且随时可以撤销任何一台设备。

为长尾应用而做
- 仪表盘和状态页
- 管理面板、容器与虚拟化管理界面
- 开发服务器、预览、Notebook 和数据库后台
- 没有自己手机 App 的自托管日常工具
- 也能打开已有原生客户端的应用，比如 Jellyfin、Home Assistant、Immich

在真正的 Safari 里打开真正的应用
每个应用都有自己的、稳定且受公开信任的 HTTPS 源，登录状态、Secure Cookie、
Passkey 和 Service Worker 在重新打开后都能保留。关掉应用就会断开它的隧道，
不会在后台留下隐藏标签页。最近列表只是历史记录，不是活动标签页。

默认私有
连接端到端加密：网络允许时手机和电脑直连；无法直连时，公开中继只转发它读不懂的
流量。配对使用短期 token，失败次数过多会自动锁定。在同一个 Wi-Fi 下，
Bonjour 让 App 第一次连接就能走局域网直连。

可选 SSH
在服务端开启 SSH 转发后，可以在同一条加密隧道上打开真正的终端，密钥和密码由
你自己的 sshd 管理。SSH 是按设备单独授予的权限，默认关闭。

可选通知
按服务器开启后，可以用加密通知接收服务器事件——磁盘空间、到期日、新版本发布——
或本机 webhook 调用。独立的通知页保留最近历史和今天的配额。通知默认关闭且需要
中继；自托管者也可以自己部署中继。

系统要求
- 运行 Raemote 服务端的 Mac（Apple Silicon 或 Intel）或 Linux 机器（x86_64 或
  arm64）。安装说明：https://raemote.github.io/
- iOS 或 iPadOS 18.6 或更高版本。
- 「本地网络」权限只用于发现同一局域网内已配对的服务器。
```
