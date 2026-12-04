#!/usr/bin/env python3
"""Extract the injected JS from App/Sources/WebViewChrome.swift (for headless checks).
usage: extract-chrome.py WebViewChrome.swift out.js [debug]"""
import re, sys
src = open(sys.argv[1]).read()
m = re.search(r'static func source\(localeJSON: String(?:, debug: Bool)?\) -> String \{.*?"""\n(.*?)\n\s*"""\n', src, re.S)
js = m.group(1).replace('\\(localeJSON)', '{"languages":["en"],"preference":null}')
js = js.replace('\\(debug ? "true" : "false")', 'true' if len(sys.argv) > 3 else 'false')
js = js.replace('\\\\', '\\')  # Swift "\\\\" -> JS "\\"
open(sys.argv[2], 'w').write(js)
