# UI layout checks (headless Chromium)

Reproduces the real Antigravity hub frontend at an iPhone viewport with iOS safe-area insets,
so layout bugs can be checked without a device. Nothing from Google is stored here.

```bash
# 1. get the official agy ELF yourself (installer/manifest) and unpack the embedded hub UI
python3 extract-hub-ui.py /path/to/antigravity /tmp/hubui
# 2. serve it with a minimal signed-in mock backend
python3 mock-hub.py /tmp/hubui 4402 &
# 3. extract the script our app injects, wrap it (WKUserScript runs once <html> exists), shoot
python3 extract-chrome.py ../../App/Sources/WebViewChrome.swift /tmp/chrome.js        # add "debug" arg for the overlay
python3 wrap-inject.py /tmp/chrome.js /tmp/chrome-wrapped.js
python3 shoot.py http://localhost:4402/ out.png --inject /tmp/chrome-wrapped.js     # 393x852, insets 59/34
python3 shoot.py http://localhost:4402/ land.png --inject /tmp/chrome-wrapped.js --w 852 --h 393 --top 0 --bottom 21 --left 59 --right 59
```

`shoot.py` needs `websockets` and google-chrome; it uses `Emulation.setSafeAreaInsetsOverride`.
It prints geometry JSON (env probe, #root, mobile title bar, composer field).
Findings that drove the current design: the hub already applies `env(safe-area-inset-top/bottom)`
itself, so padding its root again doubled the top inset and shoved the composer off-screen.
