# DSH for iOS (DeepSeek Harness trên iPhone/iPad)

Unofficial port of [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) to iOS.
Everything runs **on the device**, with no remote desktop. A real ARM64 Linux VM
([SwiptermKit](https://github.com/swipt-automation/SwiptermKit)) runs `dsh web`, and the app shows the
**same web UI the desktop app (Electron) renders**, plus a native root terminal.

> ⚠️ Early milestone (M1). Builds come from CI and **have not been tested on a real device yet**.

## How it works / Cách hoạt động

```
iOS app (SwiftUI)
 ├─ WKWebView  →  http://127.0.0.1:3080/?token=…   (dsh web UI, unmodified)
 ├─ Terminal (xterm.js)  →  root shell in the VM
 └─ SwiptermKit VM: Linux 6.12 arm64 + Debian trixie + Node.js 24 + @deepseek-ai/dsh
        └─ /usr/local/bin/dsh-ios-start → dsh web --no-open --host 127.0.0.1 --port 3080
```

1. On first launch the app downloads the Linux image (`dsh-rootfs-arm64.tar.gz`, built by the
   `Linux image` workflow and published in the `rootfs-latest` release). It then builds an ext4 disk.
2. It boots the VM with SwiptermKit's built-in kernel, starts `dsh web` and reads the tokenized URL.
3. SwiptermKit mirrors guest `127.0.0.1:3080` to the device's loopback, and the WebView opens it.
4. The ⋯ menu gives you: Terminal, logs, Restart dsh, Settings (image URL, reinstall).

## Downloads / Tải về

The [Nightly release](../../releases/tag/nightly) has these files:

| File | For |
|---|---|
| `DSH.ipa` | Non-jailbreak: install with SideStore / AltStore / Sideloadly (free Apple ID, re-sign every 7 days) |
| `DSH.tipa` | TrollStore (entitlements: no-sandbox, platform-application, get-task-allow → JIT on iOS < 26) |
| `DSH-rootless-iphoneos-arm64.deb` | Jailbreak rootless (Dopamine 2/3), experimental |
| `DSH-roothide-iphoneos-arm64e.deb` | Jailbreak roothide, experimental |

The Linux image (~450 MB download, ~1.8 GB installed) lives in the [rootfs-latest release](../../releases/tag/rootfs-latest).

## Build

No Mac needed: everything builds on GitHub Actions.

- `.github/workflows/ios.yml`: `macos-26` runner, XcodeGen, unsigned `xcodebuild archive`, then ad-hoc
  signing into `.ipa` / `.tipa`, plus a Linux job that produces `.deb` files.
- `.github/workflows/rootfs.yml`: `ubuntu-24.04-arm` runner, `rootfs/build.sh` (Debian + Node + dsh,
  smoke-tests `dsh web`), published to `rootfs-latest`.

Local (macOS): `brew install xcodegen && xcodegen generate && open DSH.xcodeproj`.

## Limits / Giới hạn

- iOS without JIT: the VM runs in SwiptermKit's interpreter, so it's slow (first `dsh web` start can take minutes).
- iOS freezes the VM when the app goes to the background.
- RAM: VM + Node needs a lot of memory. A free Apple ID may strip `increased-memory-limit`.
- The web UI is designed for desktop screens; iPad works better than iPhone.

## License

GPLv3-or-later, see [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md) (DeepSeek Harness MIT, SwiptermKit GPLv3, xterm.js MIT).
