"""
Fetch CMS Marketplace Public Use Files for the ACA individual market.

Sources (both are CMS/CCIIO publications of the same Exchange PUFs):
  data.healthcare.gov  - flat CSV per plan year
  download.cms.gov     - zipped CSV per plan year (fallback)

Every file is recorded in out/manifest.json with its URL, byte count, SHA-256
and fetch timestamp, so any number in the analysis can be traced back to the
exact file it came from.
"""
import hashlib
import io
import json
import os
import sys
import time
import zipfile
from urllib.request import urlopen, Request

DATA = os.path.join(os.path.dirname(os.path.abspath(__file__)), "data")
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "out")
os.makedirs(DATA, exist_ok=True)
os.makedirs(OUT, exist_ok=True)

# Each target lists candidate URLs in preference order.
TARGETS = {
    "plan_attributes_2026.csv": [
        "https://data.healthcare.gov/datafile/py2026/plan_attributes_PUF.csv",
        "https://data.healthcare.gov/datafile/py2026/Plan_Attributes_PUF.csv",
        "https://download.cms.gov/marketplace-puf/2026/plan-attributes-puf.zip",
    ],
    "rate_2026.csv": [
        "https://data.healthcare.gov/datafile/py2026/Rate_PUF.csv",
        "https://data.healthcare.gov/datafile/py2026/rate_PUF.csv",
        "https://download.cms.gov/marketplace-puf/2026/rate-puf.zip",
    ],
    "plan_attributes_2027.csv": [
        "https://data.healthcare.gov/datafile/py2027/plan_attributes_PUF.csv",
        "https://data.healthcare.gov/datafile/py2027/Plan_Attributes_PUF.csv",
        "https://download.cms.gov/marketplace-puf/2027/plan-attributes-puf.zip",
    ],
    "rate_2027.csv": [
        "https://data.healthcare.gov/datafile/py2027/Rate_PUF.csv",
        "https://data.healthcare.gov/datafile/py2027/rate_PUF.csv",
        "https://download.cms.gov/marketplace-puf/2027/rate-puf.zip",
    ],
}

UA = {"User-Agent": "Mozilla/5.0 (research; ACA marketplace analysis)"}


def _write_stream(resp, path):
    h = hashlib.sha256()
    n = 0
    with open(path, "wb") as f:
        while True:
            chunk = resp.read(1 << 20)
            if not chunk:
                break
            f.write(chunk)
            h.update(chunk)
            n += len(chunk)
    return n, h.hexdigest()


def _from_zip(raw_path, dest):
    """Extract the single CSV inside a PUF zip to dest."""
    with zipfile.ZipFile(raw_path) as z:
        names = [n for n in z.namelist() if n.lower().endswith(".csv")]
        if not names:
            raise RuntimeError(f"no CSV inside {raw_path}: {z.namelist()}")
        names.sort(key=lambda n: -z.getinfo(n).file_size)
        with z.open(names[0]) as src, open(dest, "wb") as out:
            h = hashlib.sha256()
            n = 0
            while True:
                chunk = src.read(1 << 20)
                if not chunk:
                    break
                out.write(chunk)
                h.update(chunk)
                n += len(chunk)
    return n, h.hexdigest(), names[0]


def fetch(name, urls):
    dest = os.path.join(DATA, name)
    if os.path.exists(dest) and os.path.getsize(dest) > 1_000_000:
        print(f"  have {name} ({os.path.getsize(dest):,} bytes)")
        return None
    last = None
    for url in urls:
        try:
            print(f"  trying {url}")
            req = Request(url, headers=UA)
            with urlopen(req, timeout=180) as resp:
                if url.endswith(".zip"):
                    tmp = dest + ".zip"
                    _write_stream(resp, tmp)
                    nbytes, digest, inner = _from_zip(tmp, dest)
                    os.remove(tmp)
                    note = f"extracted {inner}"
                else:
                    nbytes, digest = _write_stream(resp, dest)
                    note = "direct csv"
            print(f"  got {name}: {nbytes:,} bytes  sha256={digest[:16]}...  ({note})")
            return {
                "file": name,
                "url": url,
                "bytes": nbytes,
                "sha256": digest,
                "note": note,
                "fetched_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            }
        except Exception as e:
            last = e
            print(f"    failed: {type(e).__name__}: {e}")
            if os.path.exists(dest):
                os.remove(dest)
    raise RuntimeError(f"could not fetch {name}; last error: {last}")


def main():
    manifest_path = os.path.join(OUT, "manifest.json")
    manifest = []
    if os.path.exists(manifest_path):
        manifest = json.load(open(manifest_path))
    known = {m["file"] for m in manifest}
    for name, urls in TARGETS.items():
        print(f"{name}:")
        rec = fetch(name, urls)
        if rec and rec["file"] not in known:
            manifest.append(rec)
    json.dump(manifest, open(manifest_path, "w"), indent=2)
    print(f"\nmanifest -> {manifest_path} ({len(manifest)} files recorded)")


if __name__ == "__main__":
    main()
