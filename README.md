# Antigravity for iOS (unofficial)

**Không chính thức, không liên kết với Google.** For personal use the app is displayed as **Antigravity** and uses the official app icon. AGY runs the Antigravity CLI's own web UI
(`agy --hub`) **on the device**: a real ARM64 Linux VM ([SwiptermKit](https://github.com/swipt-automation/SwiptermKit))
runs `agy`, and the app shows the hub UI full-screen in a WKWebView, plus a native root terminal.
Forked from [DSH for iOS](https://github.com/nekoruki04/deepseek-harness-ios).

> ⚠️ Early nightly. Using the Antigravity CLI this way (a hub on a phone) is not an officially supported
> setup; you accept Google's [Antigravity terms](https://antigravity.google/terms) when the app installs `agy`.
> This project is unofficial and not affiliated with or endorsed by Google.

## Screenshots / Ảnh chụp màn hình

Tested on a real iPhone (Dynamic Island, portrait). The shots show the official Antigravity hub UI
running on-device for personal use — this app is unofficial and not affiliated with Google.
The agent can even install [Theos](https://theos.dev) inside the Linux VM and **build iOS `.deb` packages on the phone**.

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/screenshots/01-hub-home.png" alt="Hub home with Plugins, sessions, and the composer" />
      <br/><em>Màn hình chính — Plugins, danh sách phiên, ô chat<br/>Hub home — Plugins, sessions, and composer</em>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/screenshots/02-folder-picker.png" alt="Folder picker at /root/ showing the workspace directory" />
      <br/><em>Chọn thư mục <code>/root/</code>, có <code>workspace</code><br/>Folder picker at <code>/root/</code>, with <code>workspace</code></em>
    </td>
  </tr>
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/screenshots/03-general-settings.png" alt="General settings: layout, permissions, input box" />
      <br/><em>Cài đặt General<br/>General settings</em>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/screenshots/04-customizations.png" alt="Customizations marketplace with Firebase and Google Workspace" />
      <br/><em>Marketplace tùy biến — Firebase, Google Workspace<br/>Customizations marketplace — Firebase, Google Workspace</em>
    </td>
  </tr>
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/screenshots/05-installing-theos.png" alt="Agent installing Theos in the on-device Linux VM" />
      <br/><em>Agent đang cài Theos trong máy ảo Linux<br/>Agent installing Theos in the Linux VM</em>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/screenshots/06-building-deb.png" alt="Agent building an iOS .deb package with Theos on the device" />
      <br/><em>Agent dựng gói <code>.deb</code> iOS bằng Theos ngay trên máy<br/>Agent building an iOS <code>.deb</code> with Theos on-device</em>
    </td>
  </tr>
</table>

## No Google software in this repo / Không kèm phần mềm Google

The IPA/TIPA/.deb and the Linux image contain **no Google binaries**. On first launch the app runs
Google's official installer inside the VM:

```
curl -fsSL https://antigravity.google/cli/install.sh | bash      # → ~/.local/bin/agy (≈100 MB download)
```

## How it works / Cách hoạt động

```
iOS app (SwiftUI)
 ├─ WKWebView  →  http://127.0.0.1:4400/#t=…        (agy hub UI, unmodified)
 ├─ ASWebAuthenticationSession  →  Google sign-in    (never inside the WebView)
 ├─ Terminal (xterm.js)  →  root shell in the VM
 └─ SwiptermKit VM: Linux arm64 + Debian trixie (no Google binaries)
        └─ /usr/local/bin/agy-ios-start
              ├─ first run: Google's official installer → ~/.local/bin/agy
              └─ AGY_ENABLE_HUB=1 agy --hub --hub-port=4400
```

1. First launch: download the Linux image (`agy-rootfs-arm64.tar.gz` from the `rootfs-latest`
   release) and build an ext4 disk.
2. Boot the VM, run `agy-ios-start`: install `agy` if missing, then start the hub on port 4400.
3. The app reads the `http://127.0.0.1:4400/#t=<token>` line, SwiptermKit mirrors guest port 4400
   to the device loopback, and the WebView opens it.
4. **Sign-in.** Google blocks OAuth in embedded web views, and AGY does **not** fake the user agent.
   When agy wants a browser (`ANTIGRAVITY_OPEN_URL: …` on stdout, or `$BROWSER`/`xdg-open`, or a link to
   `accounts.google.com` in the UI), the app:
   - reads the `redirect_uri=http://localhost:<port>/…` port and forwards that port into the VM,
   - opens the URL in **ASWebAuthenticationSession** (Safari engine, app stays in the foreground so the VM keeps running),
   - Google redirects to `localhost:<port>` → reaches agy inside the VM.
   - Fallback: **Menu → Sign in with a code** (or Settings → *Use code sign-in*). This calls the hub's
     `SwitchLoginToAuthCode` RPC (the same one the official extension uses for remote sessions), Google
     shows a code, you paste it into the AGY UI.
5. **Gemini API key** (optional, Settings): stored in the iOS Keychain, passed as `GEMINI_API_KEY` and
   `modelProvider: "gemini"` in agy's settings. Third-party notes say `--hub` may ignore API-key mode — untested.
6. Menu: **three-finger swipe down** or **two-finger long-press** → Terminal, Linux/agy log,
   Open in Files, Import files…, Restart agy, Sign in with a code, Settings. The ⋯ button is optional.
7. **Files.** The Linux workspace (`/root/workspace`, also agy's working directory when the hub
   starts) is mounted from `Documents/workspace` via virtio-fs, so it appears in the iOS Files app
   as **On My iPhone → Antigravity → workspace**. You can view, copy, and edit files there; they
   survive reinstalling the Linux image. Other app data stays out of `Documents/`.

UI strings: English + Tiếng Việt (follows the device language or the Settings override).
The Antigravity hub UI itself is Google's and uses its own languages.

The hub is pinned edge-to-edge (`viewport-fit=cover`). The hub frontend already applies
`env(safe-area-inset-*)`; the app does not add a second layer of padding. `html`/`body` are never
`position: fixed` (that broke `position: fixed` popovers in DSH).

## Files / Tệp

After the VM is ready, AGY shares two guest folders with the Files app (SwiptermKit virtio-fs):

- **On My iPhone → Antigravity → workspace** ← `/root/workspace` (agy's working directory)
- **On My iPhone → Antigravity → scratch** ← `/root/.gemini/antigravity/scratch` (agent artifacts
  such as a generated `.ipa`). Only this scratch folder is shared — nothing else under `~/.gemini`
  (no tokens or credentials).

Open the workspace from the menu (**Open in Files** / **Mở trong Tệp**) or Settings.
**Import files…** / **Nhập tệp…** copies picked files and folders into the workspace.
On first launch after an upgrade, any workspace or scratch that already lived in the Linux image
is copied into the share (backups stay under `/root/.workspace-ext4-backup` and
`/root/.gemini/antigravity/.scratch-ext4-backup`).

**Download File** in the hub (and other downloads) saves a copy to
**On My iPhone → Antigravity → Downloads** and opens the iOS share sheet (Save to Files, AirDrop,
Open in…).

Jailbreak packages still run agy inside the Linux VM (agy is a Linux glibc binary, so there is
no native-on-iOS mode).

## Downloads / Tải về

[Nightly release](../../releases/tag/nightly):

| File | For |
|---|---|
| `AGY.ipa` | Non-jailbreak: SideStore / AltStore / Sideloadly (free Apple ID, re-sign every 7 days) |
| `AGY.tipa` | TrollStore (no-sandbox, platform-application, get-task-allow → JIT on iOS < 26) |
| `AGY-rootless-iphoneos-arm64.deb` | Jailbreak rootless, experimental |
| `AGY-roothide-iphoneos-arm64e.deb` | Jailbreak roothide, experimental |

The Linux image lives in the [rootfs-latest release](../../releases/tag/rootfs-latest).

## Build

Everything builds on GitHub Actions (no Mac needed):

- `.github/workflows/ios.yml`: `macos-26`, XcodeGen, unsigned archive, ad-hoc signing → `.ipa` / `.tipa`, `.deb`, nightly release.
- `.github/workflows/rootfs.yml`: `ubuntu-24.04-arm`, `rootfs/build.sh` (Debian + tools + launcher; fails if any Google binary is found), → `rootfs-latest`.

Local (macOS): `brew install xcodegen && xcodegen generate && open AGY.xcodeproj`.

## Limits / Giới hạn

- Without JIT (sideloaded IPA) the VM runs in SwiptermKit's interpreter: slow; agy is a ~270 MB native binary, so first start can take minutes.
- iOS freezes the VM in the background; long agent tasks pause when you leave the app.
- RAM: VM + agy needs a lot; a free Apple ID may strip `increased-memory-limit`. TrollStore is recommended.
- The hub UI is a desktop layout; it fills the screen but may be cramped on a small iPhone.
- `agy` auto-update is disabled inside the VM; use Settings → Reinstall / update agy.

## License

GPLv3-or-later — see [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md).
