#!/usr/bin/env python3
"""Headless-Chromium layout check for the AGY hub frontend.

usage: shoot.py <url> <out.png> [--inject file.js] [--w 393 --h 852 --top 59 --bottom 34]
Emulates an iPhone (UA, touch, mobile viewport) and the iOS safe-area insets via
Emulation.setSafeAreaInsetsOverride, optionally injects a script before page load,
prints geometry as JSON and saves a screenshot.
"""
import argparse, asyncio, json, subprocess, time, urllib.request, base64, os, sys
import websockets

UA = ("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 "
      "(KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1")

async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("url"); ap.add_argument("out")
    ap.add_argument("--inject", action="append", default=[])
    ap.add_argument("--w", type=int, default=393); ap.add_argument("--h", type=int, default=852)
    ap.add_argument("--top", type=int, default=59); ap.add_argument("--bottom", type=int, default=34)
    ap.add_argument("--left", type=int, default=0); ap.add_argument("--right", type=int, default=0)
    ap.add_argument("--wait", type=float, default=6)
    ap.add_argument("--eval", default=None, help="JS to evaluate before screenshot")
    ap.add_argument("--port", type=int, default=9340)
    ap.add_argument("--webview-frame", action="store_true",
                    help="size the viewport to the safe area (native pin) and drop the insets")
    a = ap.parse_args()
    prof = f"/tmp/chrome-prof-{a.port}"
    p = subprocess.Popen(["google-chrome", "--headless=new", "--no-sandbox", "--disable-gpu",
        f"--remote-debugging-port={a.port}", f"--user-data-dir={prof}", "about:blank"],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(50):
            try:
                tabs = json.load(urllib.request.urlopen(f"http://127.0.0.1:{a.port}/json"))
                tab = [t for t in tabs if t["type"] == "page"][0]; break
            except Exception: time.sleep(0.2)
        async with websockets.connect(tab["webSocketDebuggerUrl"], max_size=2**28) as ws:
            n = 0
            async def call(m, **kw):
                nonlocal n; n += 1; i = n
                await ws.send(json.dumps({"id": i, "method": m, "params": kw}))
                while True:
                    r = json.loads(await ws.recv())
                    if r.get("id") == i: return r
            h, top, bot = a.h, a.top, a.bottom
            if a.webview_frame: h = a.h - a.top - a.bottom; top = bot = 0
            await call("Page.enable"); await call("Runtime.enable")
            await call("Network.setUserAgentOverride", userAgent=UA, platform="iPhone")
            await call("Emulation.setDeviceMetricsOverride", width=a.w, height=h, deviceScaleFactor=2, mobile=True)
            await call("Emulation.setTouchEmulationEnabled", enabled=True, maxTouchPoints=5)
            r = await call("Emulation.setSafeAreaInsetsOverride", insets={"top": top, "bottom": bot, "left": a.left, "right": a.right})
            if "error" in r: print("safe-area override error", r, file=sys.stderr)
            for f in a.inject:
                await call("Page.addScriptToEvaluateOnNewDocument", source=open(f).read())
            await call("Page.navigate", url=a.url)
            await asyncio.sleep(a.wait)
            if a.eval:
                er = await call("Runtime.evaluate", expression=a.eval, awaitPromise=True, returnByValue=True)
                print("eval:", json.dumps(er.get("result", er).get("result", er)))
            js = r"""(()=>{const r=e=>{if(!e)return null;const b=e.getBoundingClientRect();return {top:b.top,bottom:b.bottom,left:b.left,right:b.right,h:b.height}};
              const t=document.querySelector('[data-testid=mobile-title-bar]');
              const ta=[...document.querySelectorAll('textarea,[contenteditable=true]')].map(e=>r(e)).filter(Boolean);
              const probe=document.createElement('div');probe.style.cssText='position:fixed;top:env(safe-area-inset-top);bottom:env(safe-area-inset-bottom);left:0;width:1px;visibility:hidden';document.body.appendChild(probe);const pb=r(probe);probe.remove();
              return JSON.stringify({innerH:innerHeight,innerW:innerWidth,vvH:visualViewport.height,vvTop:visualViewport.offsetTop,
               envProbe:pb,root:r(document.getElementById('root')),titlebar:r(t),inputs:ta,
               scrollH:document.documentElement.scrollHeight,bodyScrollH:document.body.scrollHeight})})()"""
            res = await call("Runtime.evaluate", expression=js)
            print(res["result"]["result"].get("value"))
            shot = await call("Page.captureScreenshot", format="png")
            open(a.out, "wb").write(base64.b64decode(shot["result"]["data"]))
    finally:
        p.terminate()
asyncio.run(main())
