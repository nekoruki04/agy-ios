# Notices / Ghi công

This project ("agy-ios", displayed as **AGY**) is an **unofficial** iOS launcher for the
Antigravity CLI hub (`agy --hub`). It is **not affiliated with, endorsed by, or sponsored by Google**,
and it is not affiliated with the Swipterm authors.

Copyright (C) 2026 nekoruki04. Licensed under the **GNU General Public License v3.0 or later** (see `LICENSE`).

## No Google software is distributed here

The IPA, TIPA, .deb files and the Linux image published by this repository contain **no Google
binaries or Google code**. On first launch, the app runs Google's official installer
(`https://antigravity.google/cli/install.sh`) inside the on-device Linux VM, which downloads the
Antigravity CLI directly from Google. Your use of the Antigravity CLI is governed by Google's terms
(https://antigravity.google/terms). "Google", "Gemini" and "Antigravity" are trademarks of Google LLC;
they are used here only to describe compatibility. The app icon is original and uses no Google logo.

This app does not read, copy or export agy's credentials or tokens, does not proxy agy's model
access for other clients, and does not change the WebView user agent. Google sign-in is opened in
Apple's ASWebAuthenticationSession (Safari engine), and the `http://localhost` callback is forwarded
into the VM, like the official remote-session flow.

## Third-party components

| Component | Use | License |
|---|---|---|
| [DSH for iOS](https://github.com/nekoruki04/deepseek-harness-ios) © 2026 nekoruki04 | App shell this project is forked from (WebView host, VM lifecycle, terminal, CI) | GPLv3 |
| [SwiptermKit](https://github.com/swipt-automation/SwiptermKit) © 2026 nekohasekai | Linux VM engine (Swift package, prebuilt xcframeworks) | GPLv3 + additional term: derivative works may not use the name "Swipterm" — `licenses/SwiptermKit-GPLv3-notice.txt` |
| [Swipterm](https://github.com/swipt-automation/Swipterm) © 2026 nekohasekai | Reference for boot flow, JIT helper (`JITSupport.swift`), .deb/.tipa layout and the agy install flow | GPLv3 (same additional term) |
| [xterm.js](https://github.com/xtermjs/xterm.js) 5.5.0 + addon-fit 0.10.0 | Native terminal renderer | MIT — `licenses/xterm.js-MIT.txt` |
| Debian GNU/Linux (linuxcontainers.org image) | Contents of the downloadable Linux image | Their respective licenses |

This app does not use the name "Swipterm".
