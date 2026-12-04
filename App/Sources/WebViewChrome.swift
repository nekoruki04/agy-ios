import UIKit
import WebKit

/// Shared WKWebView setup so the Antigravity hub UI (and the terminal) feel like a native app:
/// edge-to-edge, viewport-fit=cover, no bounce/zoom, theme-colored chrome.
/// Safe-area padding is applied to the hub's root container, never to `body`, and
/// `html`/`body` are never position:fixed or transformed (that made position:fixed
/// popovers jump to the corners in DSH).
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

    static func userScript(localeJSON: String) -> WKUserScript {
        WKUserScript(source: source(localeJSON: localeJSON), injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    /// JavaScript and CSS injected before any page script. `localeJSON` is a JSON object
    /// `{ "languages": [...], "preference": "vi"|null }` for the official `__DSH_LOCALE__` bridge.
    static func source(localeJSON: String) -> String {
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

          function ensureViewport() {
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

          function findAppRoot() {
            var marked = document.querySelector('[data-agy-ios-root]');
            if (marked) return marked;
            var ids = ['root', 'app', '__next', '__nuxt', 'hub', 'hub-root', 'workspace', 'workbench', 'main'];
            for (var i = 0; i < ids.length; i++) {
              var el = document.getElementById(ids[i]);
              if (el && el.parentElement === document.body) return el;
            }
            if (!document.body) return null;
            var best = null, bestArea = 0;
            var kids = document.body.children;
            for (var i = 0; i < kids.length; i++) {
              var node = kids[i];
              var tag = node.tagName;
              if (!tag) continue;
              if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'LINK' || tag === 'META' || tag === 'NOSCRIPT' || tag === 'TEMPLATE') continue;
              if (node.id === 'agy-ios-chrome') continue;
              var vis = window.getComputedStyle(node);
              if (vis.display === 'none' || vis.visibility === 'hidden') continue;
              var r = node.getBoundingClientRect();
              var w = r.width || node.offsetWidth || 0;
              var h = r.height || node.offsetHeight || 0;
              var area = w * h;
              if (area < 1) continue;
              if (area > bestArea) { bestArea = area; best = node; }
            }
            return best;
          }

          function markAppRoot() {
            var el = findAppRoot();
            if (!el) return;
            if (!el.hasAttribute('data-agy-ios-root')) el.setAttribute('data-agy-ios-root', '');
          }

          function ensureStyle() {
            var style = document.getElementById('agy-ios-chrome');
            if (!style) {
              style = document.createElement('style');
              style.id = 'agy-ios-chrome';
              (document.head || document.documentElement).appendChild(style);
            }
            style.textContent = `
              html, body {
                margin: 0 !important;
                width: 100% !important;
                min-width: 100% !important;
                height: 100% !important;
                min-height: 100dvh !important;
                overflow: hidden !important;
                overscroll-behavior: none !important;
                -webkit-text-size-adjust: 100%;
                -webkit-tap-highlight-color: transparent;
                touch-action: manipulation;
                position: static !important;
                transform: none !important;
                filter: none !important;
                contain: none !important;
              }
              html {
                background-color: var(--agy-boot-bg, Canvas);
              }
              /* Pad the app shell, not body. In-flow headers/toolbars/inputs
                 clear the notch and home indicator. Never create a containing
                 block on html/body: menus and dialogs use position:fixed
                 against the layout viewport. */
              [data-agy-ios-root] {
                box-sizing: border-box !important;
                height: 100% !important;
                max-height: 100% !important;
                min-height: 100% !important;
                overflow: hidden !important;
                padding-top: env(safe-area-inset-top, 0px) !important;
                padding-right: env(safe-area-inset-right, 0px) !important;
                padding-bottom: calc(env(safe-area-inset-bottom, 0px) + var(--agy-ios-keyboard-inset, 0px)) !important;
                padding-left: env(safe-area-inset-left, 0px) !important;
              }
              input, textarea, select, [contenteditable], [contenteditable="true"],
              pre, code, kbd, samp, .monaco-editor, .cm-editor, [class*="cm-"], [data-language] {
                -webkit-user-select: text !important;
                user-select: text !important;
                -webkit-touch-callout: default;
              }
              input, textarea, select {
                font-size: max(16px, 1em) !important;
              }
            `;
          }

          function applyVisualViewport() {
            var vv = window.visualViewport;
            var height = vv ? vv.height : window.innerHeight;
            var offsetTop = vv ? vv.offsetTop : 0;
            var keyboard = Math.max(0, (window.innerHeight || height) - height - offsetTop);
            var root = document.documentElement;
            // Only publish metrics. Never position/transform/resize html or body:
            // menus and dialogs use position:fixed (and CSS anchor()) against
            // the layout viewport, which breaks if the document element is fixed.
            root.style.setProperty('--agy-ios-vh', height + 'px');
            root.style.setProperty('--agy-ios-keyboard-inset', keyboard + 'px');
            root.style.removeProperty('position');
            root.style.removeProperty('top');
            root.style.removeProperty('left');
            root.style.removeProperty('right');
            root.style.removeProperty('width');
            root.style.removeProperty('height');
            root.style.removeProperty('transform');
            if (document.body) {
              document.body.style.removeProperty('position');
              document.body.style.removeProperty('height');
              document.body.style.removeProperty('max-height');
              document.body.style.removeProperty('transform');
            }
            markAppRoot();
            if (typeof window.scrollTo === 'function') window.scrollTo(0, 0);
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
            if (event.touches && event.touches.length > 1) {
              // Allow 2/3 finger shortcuts used by the native shell; only pinch/gesture events are cancelled here.
            }
            event.preventDefault();
          }

          function installZoomBlock() {
            ['gesturestart', 'gesturechange', 'gestureend'].forEach(function (type) {
              document.addEventListener(type, blockZoomGesture, { capture: true, passive: false });
            });
          }

          ensureViewport();
          ensureStyle();
          markAppRoot();
          applyVisualViewport();
          installZoomBlock();

          document.addEventListener('DOMContentLoaded', function () {
            ensureViewport();
            ensureStyle();
            markAppRoot();
            applyVisualViewport();
            reportTheme();
          });
          window.addEventListener('load', function () {
            applyVisualViewport();
            reportTheme();
          });
          window.addEventListener('resize', applyVisualViewport);
          window.addEventListener('orientationchange', function () {
            setTimeout(applyVisualViewport, 50);
            setTimeout(applyVisualViewport, 300);
          });
          if (window.visualViewport) {
            window.visualViewport.addEventListener('resize', applyVisualViewport);
            window.visualViewport.addEventListener('scroll', applyVisualViewport);
          }
          if (window.matchMedia) {
            try { window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', reportTheme); } catch (e) {}
          }
          var themeObserver = new MutationObserver(function () {
            markAppRoot();
            reportTheme();
          });
          function watchTheme() {
            if (document.body) {
              themeObserver.observe(document.body, { attributes: true, childList: true, subtree: false, attributeFilter: ['data-ds-dark-theme', 'style', 'class', 'data-theme'] });
              themeObserver.observe(document.documentElement, { attributes: true, attributeFilter: ['data-ds-theme-source', 'style', 'class', 'data-theme'] });
              markAppRoot();
              reportTheme();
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
