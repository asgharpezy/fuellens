#!/usr/bin/env python3
"""Publish the static website with its final base path before Blazor hashes the PWA assets."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
from urllib.parse import urlsplit

parser = argparse.ArgumentParser()
parser.add_argument("--base", default="/fuellens/")
parser.add_argument("--output", default="artifacts/pages")
parser.add_argument("--demo", action="store_true", help="Enable isolated sample data for local browser verification")
args = parser.parse_args()
if not re.fullmatch(r"/(?:[a-zA-Z0-9_-]+/)*", args.base):
    parser.error("Use an absolute URL path with a trailing slash.")

def integrity(data):
    return "sha256-" + base64.b64encode(hashlib.sha256(data).digest()).decode("ascii")


def finish_csp(site, html):
    # The SDK generates an inline import map after fingerprinting the runtime.
    import_map = re.search(rb'<script type="importmap"[^>]*>(.*?)</script>', html, re.DOTALL)
    if not import_map or not import_map.group(1).strip():
        raise RuntimeError("The published Blazor runtime import map is missing.")
    html = html.replace(b"sha256-FUELLENS-IMPORT-MAP", integrity(import_map.group(1)).encode("ascii"))
    (site / "index.html").write_bytes(html)
    filename = site / "service-worker-assets.js"
    source = filename.read_text().strip()
    assets = json.loads(source.removeprefix("self.assetsManifest = ").removesuffix(";"))
    next(asset for asset in assets["assets"] if asset["url"] == "index.html")["hash"] = integrity(html)
    assets["version"] = hashlib.sha256(json.dumps(assets["assets"], sort_keys=True).encode()).hexdigest()[:16]
    filename.write_text("self.assetsManifest = " + json.dumps(assets) + ";\n")
    for name in ("index.html", "service-worker-assets.js"):
        for encoding in (".br", ".gz"):
            (site / (name + encoding)).unlink(missing_ok=True)
    return html


root = Path(__file__).resolve().parents[1]
template = root / "wwwroot/index.html"
settings = root / "wwwroot/appsettings.json"
output = Path(args.output).resolve()
if output == root or output.is_relative_to(root / "wwwroot"):
    parser.error("Choose a dedicated output directory outside the source website.")
url = os.getenv("FUELLENS_SUPABASE_URL", "").rstrip("/")
key = os.getenv("FUELLENS_SUPABASE_PUBLISHABLE_KEY", "")
if not args.demo or url or key:
    parsed = urlsplit(url)
    if parsed.scheme != "https" or not re.fullmatch(r"[a-zA-Z0-9-]+[.]supabase[.]co", parsed.netloc) or parsed.path or parsed.query or parsed.fragment:
        parser.error("Set FUELLENS_SUPABASE_URL to the HTTPS URL of the Supabase project.")
    if not re.fullmatch(r"sb_publishable_[A-Za-z0-9_-]+", key):
        parser.error("Set FUELLENS_SUPABASE_PUBLISHABLE_KEY to a Supabase publishable key.")

original_html = template.read_bytes()
original_config = settings.read_bytes()
try:
    html = original_html.decode().replace('<base href="/">', f'<base href="{args.base}">')
    supabase = f" {url}" if url else ""
    csp = ("default-src 'self'; script-src 'self' 'wasm-unsafe-eval' 'sha256-FUELLENS-IMPORT-MAP'; "
           f"style-src 'self' 'unsafe-inline'; connect-src 'self'{supabase}; "
           f"img-src 'self' data: blob: https://*.googleusercontent.com{supabase}; "
           "worker-src 'self'; object-src 'none'; base-uri 'self'; form-action 'self'")
    html = html.replace('    <base href=', f'    <meta http-equiv="Content-Security-Policy" content="{csp}">\n    <base href=')
    template.write_text(html)
    settings.write_text(json.dumps({"Supabase": {"Url": url, "PublishableKey": key}, "DemoEnabled": args.demo}) + "\n")
    subprocess.run(["dotnet", "publish", "FuelLens.csproj", "-c", "Release", "--no-restore", "-o", str(output)], cwd=root, check=True)
    site = output / "wwwroot"
    built_html = (site / "index.html").read_bytes()
    built_html = finish_csp(site, built_html)
    for route in ("login", "register", "dashboard", "history", "oil-changes", "add-fuel", "odometer", "vehicles", "settings", "privacy", "terms", "install", "access-denied"):
        folder = site / route
        folder.mkdir(exist_ok=True)
        (folder / "index.html").write_bytes(built_html)
    (site / "404.html").write_bytes(built_html)
    (site / ".nojekyll").touch()
finally:
    template.write_bytes(original_html)
    settings.write_bytes(original_config)
