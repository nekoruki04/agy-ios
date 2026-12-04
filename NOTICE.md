# Notices / Ghi công

This project ("DSH for iOS", displayed as **DeepSeek Harness**) is an **unofficial** iOS port.
It is not affiliated with or endorsed by DeepSeek or by the Swipterm authors.

Copyright (C) 2026 nekoruki04. Licensed under the **GNU General Public License v3.0 or later** (see `LICENSE`).

## Third-party components

| Component | Use | License |
|---|---|---|
| [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) (`@deepseek-ai/dsh`) © 2026 DeepSeek | Agent harness + web UI, installed unmodified from npm into the Linux image; app icon derived from `apps/desktop/resources/icon.png` | MIT — `licenses/DeepSeek-Harness-MIT.txt` |
| [SwiptermKit](https://github.com/swipt-automation/SwiptermKit) © 2026 nekohasekai | Linux VM engine (Swift package, prebuilt xcframeworks) | GPLv3 + additional term: derivative works may not use the name "Swipterm" — `licenses/SwiptermKit-GPLv3-notice.txt` |
| [Swipterm](https://github.com/swipt-automation/Swipterm) © 2026 nekohasekai | Reference for boot flow, JIT helper (`JITSupport.swift`) and .deb/.tipa layout | GPLv3 (same additional term) |
| [xterm.js](https://github.com/xtermjs/xterm.js) 5.5.0 + addon-fit 0.10.0 | Native terminal renderer | MIT — `licenses/xterm.js-MIT.txt` |
| Debian GNU/Linux (linuxcontainers.org image), Node.js | Contents of the downloadable Linux image | Their respective licenses |

"DeepSeek" and "DeepSeek Harness" are trademarks of DeepSeek. Per the upstream
[brand guidelines](https://github.com/deepseek-ai/deepseek-harness/blob/main/BRAND_GUIDELINES.md),
the project name is "DSH for iOS"; the on-device display name mirrors the desktop app for personal use.
This app does not use the name "Swipterm".
