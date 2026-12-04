#!/usr/bin/env python3
"""Wrap an injected script so it runs as soon as <html> exists (WKUserScript atDocumentStart
runs with documentElement present; Chromium's new-document hook runs a bit earlier)."""
import sys
src = open(sys.argv[1]).read()
open(sys.argv[2], 'w').write(
 "(function(){function go(){try{\n" + src + "\n}catch(e){window.__injErr=e&&e.stack||String(e)}}\n"
 "if(document.documentElement){go();return}\n"
 "var mo=new MutationObserver(function(){if(document.documentElement){mo.disconnect();go()}});\n"
 "mo.observe(document,{childList:true});})();\n")
