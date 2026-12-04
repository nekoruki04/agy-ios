#!/usr/bin/env python3
"""Unpack the hub web UI that the official `agy` binary embeds as a zip (analysis only).

usage: extract-hub-ui.py <path-to-extracted-antigravity-ELF> <out-dir>

Get the ELF yourself from Google's official installer/manifest (never commit the output: it is
Google's code). Only index.html, main.js, css, i18n and workers are written. The binary is never run.
"""
import os, re, struct, sys, zlib
d = open(sys.argv[1], 'rb').read()
out = sys.argv[2]
WANT = {'index.html', 'main.js', 'jetbox.css', 'compiled_tailwind.css', 'audio_processor.js', 'diff_worker.js'}
for m in re.finditer(b'PK\x03\x04', d):
    o = m.start()
    try:
        _, _, _, meth, _, _, _, csz, _, fn, ex = struct.unpack_from('<IHHHHHIIIHH', d, o)
        name = d[o + 30:o + 30 + fn].decode()
    except Exception:
        continue
    if not fn or fn > 200 or name.endswith('/') or not re.match(r'^[\w./\-@ +]+$', name):
        continue
    if name in WANT or name.startswith(('i18n/', 'workers/')):
        raw = d[o + 30 + fn + ex:o + 30 + fn + ex + csz]
        data = zlib.decompress(raw, -15) if meth == 8 else raw
        dest = os.path.join(out, name)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        open(dest, 'wb').write(data)
        print(name, len(data))
