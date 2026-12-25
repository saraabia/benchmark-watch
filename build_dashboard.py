"""Inject out/findings.json into dashboard/template.html.

docs/index.html  public copy, served by GitHub Pages
"""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
data = json.load(open(os.path.join(HERE, "out", "findings.json")))
tpl = open(os.path.join(HERE, "dashboard", "template.html")).read()
blob = json.dumps(data, separators=(",", ":")).replace("</", "<\\/")
assert "/*__DATA__*/null" in tpl
page = tpl.replace("/*__DATA__*/null", blob)
os.makedirs(os.path.join(HERE, "docs"), exist_ok=True)
out = os.path.join(HERE, "docs", "index.html")
open(out, "w").write(page)
print(out, os.path.getsize(out), "bytes")
