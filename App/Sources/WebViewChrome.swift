import UIKit
import WebKit

/// Shared WKWebView setup so the Antigravity hub UI (and the terminal) feel like a native app:
/// edge-to-edge, viewport-fit=cover, no bounce/zoom, theme-colored chrome.
///
/// The hub frontend already insets itself with `env(safe-area-inset-*)` (mobile title bar,
/// composer, bottom sheets) and sizes itself from `visualViewport` when the keyboard is up, so
/// we add NO safe-area padding or height rules of our own. An earlier build padded the hub root
/// by the same insets, which counted the top inset twice (empty band under the status bar) and
/// pushed the composer under the home indicator. `html`/`body` are also never position:fixed or
/// transformed (that made position:fixed popovers jump to the corners in DSH).
enum WebViewChrome {
    /// Fallback canvas while the hub paints (light / a near-black used by the desktop app).
    static let lightBackground = UIColor.white
    static let darkBackground = UIColor(red: 21 / 255, green: 21 / 255, blue: 23 / 255, alpha: 1) // #151517

    static func canvasColor(dark: Bool) -> UIColor {
        dark ? darkBackground : lightBackground
    }

    static func canvasColor(for traits: UITraitCollection) -> UIColor {
        canvasColor(dark: traits.userInterfaceStyle == .dark)
    }

    static func applyAppearance(_ webView: WKWebView, dark: Bool? = nil) {
        let color = canvasColor(dark: dark ?? (webView.traitCollection.userInterfaceStyle == .dark))
        webView.isOpaque = true
        webView.backgroundColor = color
        webView.underPageBackgroundColor = color
        webView.scrollView.backgroundColor = color
        webView.scrollView.indicatorStyle = (dark ?? (webView.traitCollection.userInterfaceStyle == .dark)) ? .white : .default
        webView.window?.backgroundColor = color
        webView.superview?.backgroundColor = color
    }

    static func configure(_ webView: WKWebView, zoomLock: ZoomLockDelegate) {
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }

        let scroll = webView.scrollView
        if zoomLock.original == nil, let existing = scroll.delegate, existing !== zoomLock {
            zoomLock.original = existing
        }
        scroll.delegate = zoomLock
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.automaticallyAdjustsScrollIndicatorInsets = false
        scroll.contentInset = .zero
        scroll.scrollIndicatorInsets = .zero
        scroll.bounces = false
        scroll.alwaysBounceVertical = false
        scroll.alwaysBounceHorizontal = false
        // The document itself must not scroll; chat/file lists use overflow inside the page.
        scroll.isScrollEnabled = false
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 1
        scroll.zoomScale = 1
        scroll.pinchGestureRecognizer?.isEnabled = false
        scroll.keyboardDismissMode = .interactive
        disableDoubleTapZoom(on: scroll)
        applyAppearance(webView)
    }

    static func disableDoubleTapZoom(on scroll: UIScrollView) {
        scroll.pinchGestureRecognizer?.isEnabled = false
        for recognizer in scroll.gestureRecognizers ?? [] {
            if let tap = recognizer as? UITapGestureRecognizer, tap.numberOfTapsRequired == 2 {
                tap.isEnabled = false
            }
        }
    }

    /// UserDefaults key for the Settings toggle that shows the layout debug overlay.
    static let debugOverlayKey = "debugOverlay"

    static var debugOverlayEnabled: Bool {
        UserDefaults.standard.bool(forKey: debugOverlayKey)
    }

    static func userScript(localeJSON: String, debug: Bool = debugOverlayEnabled) -> WKUserScript {
        WKUserScript(source: source(localeJSON: localeJSON, debug: debug), injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    /// JavaScript injected before any page script. `localeJSON` is a JSON object
    /// `{ "languages": [...], "preference": "vi"|null }` for the official `__DSH_LOCALE__` bridge.
    /// `debug` turns the layout overlay on at load; Settings can flip it later through
    /// `window.__agyDebug(true|false)`.
    static func source(localeJSON: String, debug: Bool) -> String {
        // localeJSON is produced with JSONSerialization (safe to embed in a <script>).
        """
        (function () {
          var localeBootstrap = \(localeJSON);
          window.__DSH_IOS_LOCALE__ = localeBootstrap;
          window.__DSH_LOCALE__ = {
            read: function () { return Promise.resolve(window.__DSH_IOS_LOCALE__); },
            onChange: function (locale) {
              try {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dshChrome) {
                  window.webkit.messageHandlers.dshChrome.postMessage({ type: 'locale', locale: String(locale || '') });
                }
              } catch (e) {}
            }
          };

          // Compatibility marker (WebPopupController looks for this id to avoid double injection).
          var AGY_STYLE_ID = 'agy-ios-chrome';

          function ensureViewport() {
            // Same content the hub ships (viewport-fit=cover is what makes env(safe-area-inset-*)
            // non-zero) plus no user scaling.
            var content = 'width=device-width, initial-scale=1, maximum-scale=1, minimum-scale=1, user-scalable=no, viewport-fit=cover, interactive-widget=resizes-content';
            var metas = document.querySelectorAll('meta[name="viewport"]');
            if (metas.length === 0) {
              var meta = document.createElement('meta');
              meta.name = 'viewport';
              meta.content = content;
              (document.head || document.documentElement).appendChild(meta);
            } else {
              metas.forEach(function (m) { m.setAttribute('content', content); });
            }
          }

          // Deliberately NO safe-area padding and NO height/position rules here: the hub already
          // handles the status bar/home indicator (env(safe-area-inset-top/bottom)) and the keyboard
          // (visualViewport). Anything we add on top is counted twice. (Landscape: the hub ignores the
          // left/right insets and its desktop layout has a minimum width, so padding it there would
          // overflow; we leave it exactly as the hub lays itself out.)
          function ensureStyle() {
            var style = document.getElementById(AGY_STYLE_ID);
            if (!style) {
              style = document.createElement('style');
              style.id = AGY_STYLE_ID;
              (document.head || document.documentElement).appendChild(style);
            }
            style.textContent = `
              html, body {
                overscroll-behavior: none;
                -webkit-text-size-adjust: 100%;
                -webkit-tap-highlight-color: transparent;
                touch-action: manipulation;
              }
              input, textarea, select, [contenteditable], [contenteditable="true"],
              pre, code, kbd, samp, .monaco-editor, .cm-editor, [class*="cm-"], [data-language] {
                -webkit-user-select: text;
                user-select: text;
                -webkit-touch-callout: default;
              }
              input, textarea, select {
                font-size: max(16px, 1em);
              }
            `;
          }

          // The page itself never scrolls (the scroll view is disabled natively); if WebKit scrolls
          // the layout viewport to reveal a focused field, snap it back.
          function resetScroll() {
            if ((window.scrollX || window.scrollY) && typeof window.scrollTo === 'function') window.scrollTo(0, 0);
          }

          function reportTheme() {
            try {
              var body = document.body;
              if (!body) return;
              var cs = window.getComputedStyle(body);
              var rootEl = document.documentElement;
              var dark = body.hasAttribute('data-ds-dark-theme')
                || body.classList.contains('dark')
                || rootEl.classList.contains('dark')
                || (cs.colorScheme && cs.colorScheme.indexOf('dark') !== -1)
                || rootEl.getAttribute('data-ds-theme-source') === 'dark'
                || rootEl.getAttribute('data-theme') === 'dark'
                || body.getAttribute('data-theme') === 'dark';
              if (!dark && !cs.colorScheme && !body.classList.contains('light') && !rootEl.classList.contains('light')) {
                dark = !!(window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches);
              }
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dshChrome) {
                window.webkit.messageHandlers.dshChrome.postMessage({
                  type: 'theme',
                  dark: !!dark,
                  background: cs.backgroundColor || ''
                });
              }
            } catch (e) {}
          }

          function blockZoomGesture(event) {
            event.preventDefault();
          }

          function installZoomBlock() {
            ['gesturestart', 'gesturechange', 'gestureend'].forEach(function (type) {
              document.addEventListener(type, blockZoomGesture, { capture: true, passive: false });
            });
          }

          // ---- Layout debug overlay (Settings > "Layout debug overlay") -------------------
          var dbg = { on: false, box: null, topLine: null, bottomLine: null, probe: null, timer: 0 };

          function rectText(label, el) {
            if (!el) return label + ': -';
            var r = el.getBoundingClientRect();
            return label + ': y ' + Math.round(r.top) + '..' + Math.round(r.bottom) + '  h ' + Math.round(r.height);
          }

          function dbgRefresh() {
            if (!dbg.on || !dbg.box) return;
            var vv = window.visualViewport;
            var cs = dbg.probe ? getComputedStyle(dbg.probe) : null;
            var env = cs ? [cs.paddingTop, cs.paddingRight, cs.paddingBottom, cs.paddingLeft].map(function (v) { return parseFloat(v) || 0; }) : [0, 0, 0, 0];
            var dvh = dbg.probe ? dbg.probe.offsetHeight : 0; // probe is height:100dvh, border-box
            var root = document.getElementById('root') || document.body;
            var bar = document.querySelector('[data-testid="mobile-title-bar"]');
            var fields = document.querySelectorAll('textarea, [contenteditable="true"]');
            var field = fields.length ? fields[fields.length - 1] : null;
            var lines = [
              'AGY layout debug',
              'inner ' + window.innerWidth + 'x' + window.innerHeight + '  dpr ' + window.devicePixelRatio,
              'visualViewport ' + (vv ? Math.round(vv.width * 10) / 10 + 'x' + Math.round(vv.height * 10) / 10 + '  top ' + Math.round(vv.offsetTop) + '  scale ' + vv.scale : 'n/a'),
              'docEl client ' + document.documentElement.clientWidth + 'x' + document.documentElement.clientHeight,
              'screen ' + screen.width + 'x' + screen.height,
              'env top ' + env[0] + '  right ' + env[1] + '  bottom ' + env[2] + '  left ' + env[3],
              '100dvh ' + dvh + '   scroll ' + window.scrollX + ',' + window.scrollY,
              rectText('#root', root),
              rectText('title bar', bar),
              rectText('composer', field),
              'keyboard ' + (vv ? Math.max(0, Math.round(window.innerHeight - vv.height - vv.offsetTop)) : 0)
            ];
            dbg.box.textContent = lines.join('\\n');
            dbg.topLine.style.top = env[0] + 'px';
            dbg.bottomLine.style.bottom = env[2] + 'px';
          }

          function dbgCreate() {
            if (dbg.box || !document.documentElement) return;
            var host = document.createElement('div');
            host.id = 'agy-ios-debug';
            host.style.cssText = 'position:fixed;inset:0;z-index:2147483647;pointer-events:none;';
            dbg.probe = document.createElement('div');
            dbg.probe.style.cssText = 'position:fixed;left:0;top:0;width:1px;height:100dvh;visibility:hidden;pointer-events:none;'
              + 'box-sizing:border-box;padding:env(safe-area-inset-top,0px) env(safe-area-inset-right,0px) env(safe-area-inset-bottom,0px) env(safe-area-inset-left,0px);';
            dbg.topLine = document.createElement('div');
            dbg.topLine.style.cssText = 'position:fixed;left:0;right:0;height:0;border-top:1px dashed #ff3b30;';
            dbg.bottomLine = document.createElement('div');
            dbg.bottomLine.style.cssText = 'position:fixed;left:0;right:0;height:0;border-top:1px dashed #ff3b30;';
            dbg.box = document.createElement('pre');
            dbg.box.style.cssText = 'position:fixed;left:6px;top:50%;transform:translateY(-50%);margin:0;padding:8px 10px;'
              + 'background:rgba(0,0,0,.78);color:#7CFC7C;font:11px/1.35 ui-monospace,Menlo,monospace;border-radius:8px;'
              + 'border:1px solid rgba(255,255,255,.25);white-space:pre;max-width:96vw;';
            host.appendChild(dbg.probe);
            host.appendChild(dbg.topLine);
            host.appendChild(dbg.bottomLine);
            host.appendChild(dbg.box);
            document.documentElement.appendChild(host);
          }

          function dbgSet(on) {
            dbg.on = !!on;
            var host = document.getElementById('agy-ios-debug');
            if (dbg.on) {
              dbgCreate();
              if (host) host.style.display = 'block';
              if (!dbg.timer) dbg.timer = setInterval(dbgRefresh, 400);
              dbgRefresh();
            } else {
              if (host) host.style.display = 'none';
              if (dbg.timer) { clearInterval(dbg.timer); dbg.timer = 0; }
            }
          }
          window.__agyDebug = dbgSet;

          // Hub "Download File" uses window.downloadBlobOverride when set (else <a download> + blob:,
          // which WKWebView ignores). Also intercept leftover download / blob / data clicks.
          function postChrome(payload) {
            try {
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dshChrome) {
                window.webkit.messageHandlers.dshChrome.postMessage(payload);
              }
            } catch (e) {}
          }
          function blobToDataURL(blob) {
            return new Promise(function (resolve, reject) {
              var reader = new FileReader();
              reader.onloadend = function () {
                typeof reader.result === 'string' ? resolve(reader.result) : reject(new Error('FileReader'));
              };
              reader.onerror = function () { reject(reader.error || new Error('FileReader')); };
              reader.readAsDataURL(blob);
            });
          }
          function sendBlobToNative(blob, filename) {
            var id = 'd' + Date.now() + '-' + Math.random().toString(16).slice(2);
            var mime = (blob && blob.type) || 'application/octet-stream';
            var total = (blob && blob.size) || 0;
            var chunk = 256 * 1024;
            postChrome({ type: 'downloadStart', id: id, filename: String(filename || 'download'), mime: mime, size: total });
            var offset = 0;
            function next() {
              if (offset >= total) {
                postChrome({ type: 'downloadEnd', id: id });
                return Promise.resolve();
              }
              var slice = blob.slice(offset, offset + chunk);
              offset += chunk;
              return blobToDataURL(slice).then(function (dataUrl) {
                var b64 = String(dataUrl).split(',')[1] || '';
                postChrome({ type: 'downloadChunk', id: id, data: b64 });
                return next();
              });
            }
            if (total === 0) {
              postChrome({ type: 'downloadEnd', id: id });
              return Promise.resolve();
            }
            return next();
          }
          window.downloadBlobOverride = function (blob, filename) {
            return sendBlobToNative(blob, filename);
          };
          function interceptDownloadClick(event) {
            var node = event.target;
            var a = null;
            while (node && node !== document) {
              if (node.tagName && node.tagName.toLowerCase() === 'a') { a = node; break; }
              node = node.parentNode;
            }
            if (!a) return;
            var href = a.getAttribute('href') || a.href || '';
            var hasDownload = a.hasAttribute('download');
            var isBlob = href.indexOf('blob:') === 0 || href.indexOf('data:') === 0;
            if (!hasDownload && !isBlob) return;
            event.preventDefault();
            event.stopPropagation();
            var name = a.getAttribute('download') || '';
            if (href.indexOf('data:') === 0) {
              postChrome({ type: 'download', filename: name || 'download', data: href });
              return;
            }
            fetch(href).then(function (res) { return res.blob(); }).then(function (blob) {
              return sendBlobToNative(blob, name || 'download');
            }).catch(function () {});
          }
          function installDownloadHook() {
            if (window.__agyDownloadHook) return;
            window.__agyDownloadHook = true;
            document.addEventListener('click', interceptDownloadClick, true);
          }

          ensureViewport();
          ensureStyle();
          installZoomBlock();
          installDownloadHook();

          document.addEventListener('DOMContentLoaded', function () {
            ensureViewport();
            ensureStyle();
            installDownloadHook();
            reportTheme();
            if (dbg.on) dbgSet(true);
          });
          window.addEventListener('load', function () {
            resetScroll();
            reportTheme();
          });
          window.addEventListener('resize', function () { resetScroll(); dbgRefresh(); });
          window.addEventListener('orientationchange', function () {
            setTimeout(function () { resetScroll(); dbgRefresh(); }, 50);
            setTimeout(function () { resetScroll(); dbgRefresh(); }, 300);
          });
          if (window.visualViewport) {
            window.visualViewport.addEventListener('resize', function () { resetScroll(); dbgRefresh(); });
            window.visualViewport.addEventListener('scroll', function () { resetScroll(); dbgRefresh(); });
          }
          if (window.matchMedia) {
            try { window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', reportTheme); } catch (e) {}
          }
          var themeObserver = new MutationObserver(reportTheme);
          function watchTheme() {
            if (document.body) {
              themeObserver.observe(document.body, { attributes: true, childList: true, subtree: false, attributeFilter: ['data-ds-dark-theme', 'style', 'class', 'data-theme'] });
              themeObserver.observe(document.documentElement, { attributes: true, attributeFilter: ['data-ds-theme-source', 'style', 'class', 'data-theme'] });
              reportTheme();
              if (\(debug ? "true" : "false")) dbgSet(true);
            } else {
              setTimeout(watchTheme, 50);
            }
          }
          watchTheme();
        })();
        """
    }
}

/// Forwards WKWebView's original scroll-view delegate but refuses all zooming.
final class ZoomLockDelegate: NSObject, UIScrollViewDelegate {
    weak var original: UIScrollViewDelegate?

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        nil
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        if scrollView.zoomScale != 1 {
            scrollView.setZoomScale(1, animated: false)
        }
        original?.scrollViewDidZoom?(scrollView)
    }

    override func responds(to aSelector: Selector) -> Bool {
        if aSelector == #selector(UIScrollViewDelegate.viewForZooming(in:)) { return true }
        if aSelector == #selector(UIScrollViewDelegate.scrollViewDidZoom(_:)) { return true }
        if let original, (original as AnyObject).responds(to: aSelector) { return true }
        return super.responds(to: aSelector)
    }

    override func forwardingTarget(for aSelector: Selector) -> Any? {
        original
    }
}
