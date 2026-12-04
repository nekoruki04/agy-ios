"""Tiny stand-in for `agy --hub` used only for layout checks.

Serves the hub frontend files you extracted yourself (see extract-hub-ui.py; nothing from Google is
stored in this repo) with a minimal __APP_CONFIG__ and a signed-in grpc-web+json mock, so the
real UI renders in headless Chromium.   usage: mock-hub.py <hubui-dir> [port]
"""
import http.server, json, os, sys, struct, time
ROOT = sys.argv[1]
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 4402
MSG = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'mock-msgs.json')))
CFG = '<script>window.__APP_CONFIG__ = {"productName":"Antigravity","csrfToken":"x","appVersion":"1.5.24","releaseChannel":"stable","allowedDomains":[],"isRemoteControl":false,"devMode":false};</script>'

def frame(flag,b): return bytes([flag])+struct.pack('>I',len(b))+b
class H(http.server.SimpleHTTPRequestHandler):
    def __init__(s,*a,**k): super().__init__(*a,directory=ROOT,**k)
    def do_GET(s):
        if s.path.split('?')[0] in ('/','/index.html') or '.' not in s.path.rsplit('/',1)[-1]: s.path='/index.html'
        if s.path.split('?')[0] == '/index.html':
            html = open(os.path.join(ROOT, 'index.html'), encoding='utf8').read().replace('<head>', '<head>' + CFG, 1).replace('/prism_bundle.js', '/prism_stub.js')
            b = html.encode(); s.send_response(200); s.send_header('content-type', 'text/html'); s.send_header('content-length', str(len(b))); s.end_headers(); s.wfile.write(b); return
        if s.path == '/prism_stub.js':
            s.send_response(200); s.send_header('content-type', 'text/javascript'); s.end_headers(); return
        super().do_GET()
    def do_POST(s):
        n=int(s.headers.get('content-length') or 0); s.rfile.read(n)
        m=s.path.rsplit('/',1)[-1]
        s.send_response(200); s.send_header('content-type','application/grpc-web+json'); s.end_headers()
        msgs=MSG.get(m,[{}])
        for x in msgs: s.wfile.write(frame(0,json.dumps(x).encode()))
        stream=m.startswith('JetboxSubscribe')
        if stream:
            s.wfile.flush()
            try: time.sleep(600)
            except: pass
        s.wfile.write(frame(0x80,b'grpc-status: 0\r\n'))
    def log_message(s,*a): pass
http.server.ThreadingHTTPServer(('127.0.0.1',PORT),H).serve_forever()
