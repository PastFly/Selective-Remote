<p align="center"><img src="docs/favicon.svg" width="56" height="56" alt=""></p>

<h1 align="center">Selective Remote</h1>

<p align="center">SSH, RDP, SFTP, and tunnels in one app for Mac.</p>

<p align="center">
  <strong><a href="#installation">Download for Mac</a></strong> ·
  <a href="https://pastfly.github.io/Selective-Remote/">Website</a> ·
  <a href="https://cloud.pastfly.ru/">Cloud</a> ·
  <a href="README.md">Русский</a>
</p>

<p align="center"><sub>Community · Apple silicon · macOS 15+ · MIT license</sub></p>

![Demo hosts and SSH connection settings in Selective Remote](docs/images/demo-032-en-hosts-hero.webp)

*Selective Remote 0.32.0 (163) with demo data.*

## Connections and tools

- **Connections.** SSH, RDP, Telnet, and Serial. Profiles, groups, tags, and favorites help you find the right host.
- **Terminal and commands.** Tabs, split panes, and reusable Snippets for SSH and local terminal sessions.
- **Files and tunnels.** Dual-pane SFTP transfers between your Mac and a server or between two servers. Manage SSH tunnels and check connection diagnostics.
- **RDP across displays.** Choose and arrange your Mac displays for each remote desktop profile.

<details>
<summary>Terminal, SFTP, and RDP display settings</summary>

![Terminal tabs and the Snippets library](docs/images/demo-032-en-terminal.webp)

![Dual-pane SFTP workspace with demo files](docs/images/demo-032-en-sftp.webp)

![Two displays selected in an RDP profile](docs/images/demo-032-en-rdp-displays.webp)

</details>

[All features](docs/FEATURES-EN.md) · [Multi-monitor RDP](https://pastfly.github.io/Selective-Remote/guides/multi-monitor-rdp-macos.html) · [Server-to-server SFTP](https://pastfly.github.io/Selective-Remote/guides/server-to-server-sftp-macos.html)

## Cloud sync

**Personal Vault** syncs hosts, credentials, and Snippets across trusted Mac and browser devices. **Team Vaults** support shared data, invitations, and roles. Sync Center shows Vault status and helps you review conflicts and device access. Sync availability depends on your Cloud configuration and account permissions.

Vault data is encrypted on the device. Selective Remote uses macOS Keychain, verifies SSH host keys, and encrypts full local backups. You can work locally without a Cloud account.

[Open Cloud](https://cloud.pastfly.ru/) · [Cloud architecture](docs/cloud-v0.32-architecture.md) · [Security policy](SECURITY.md)

## Installation

**GitHub Latest · Community 0.32.20 (267) · December 31, 2026**

**Gatekeeper blocked the first launch of build 267.** In our macOS 26.6.2 test, Safari downloaded the DMG from a local server (127.0.0.1) and macOS applied quarantine automatically. This build has an ad hoc signature and no Apple notarization. Keep your working copy and leave macOS security protections in place.

1. Download the Apple silicon DMG from [0.32.20 (267)](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.20). Requires macOS 15 or later.
2. Check its SHA-256 digest against the checksum file next to the DMG.
3. Quit Selective Remote, open the DMG and drag **Selective Remote** into Applications.

In a separate test, we installed build 267 directly from the DMG into /Applications. With Local Network access enabled, we verified a local RDP connection on one virtual display, keyboard input, reconnection and session exit.

The signed Stable feed still points to [0.32.17 (213)](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.17). The app may also offer a manual download from GitHub.

Previous preview [0.32.20 (265)](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.20-preview.265). Live RDP was not tested on 265.

[Changelog](CHANGELOG_EN.md) · [Build from source](BUILD-RU.md) · [Telegram](https://t.me/SelectiveRemoteApp) · [Support the project](SUPPORT.md#english)
