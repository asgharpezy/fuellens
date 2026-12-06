#!/usr/bin/env python3
"""Serve a published build at a repository path with GitHub Pages-style 404 routing."""
import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

parser = argparse.ArgumentParser()
parser.add_argument("site", type=Path)
parser.add_argument("--base", default="/fuellens/")
parser.add_argument("--port", type=int, default=4173)
args = parser.parse_args()


class PagesHandler(SimpleHTTPRequestHandler):
    def send_head(self):
        path = urlsplit(self.path)
        if not path.path.startswith(args.base):
            self.send_error(404)
            return None
        self.path = "/" + path.path[len(args.base):] + ("?" + path.query if path.query else "")
        target = Path(self.translate_path(self.path))
        if not target.exists() and "text/html" in self.headers.get("Accept", ""):
            fallback = args.site / "404.html"
            self.send_response(404)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(fallback.stat().st_size))
            self.end_headers()
            return fallback.open("rb")
        # GitHub Pages includes the base path when redirecting directory paths.
        if target.is_dir() and not urlsplit(self.path).path.endswith("/"):
            self.send_response(301)
            self.send_header("Location", path.path + "/" + ("?" + path.query if path.query else ""))
            self.send_header("Content-Length", "0")
            self.end_headers()
            return None
        return super().send_head()


with ThreadingHTTPServer(("127.0.0.1", args.port), partial(PagesHandler, directory=str(args.site))) as server:
    print(f"Serving http://127.0.0.1:{args.port}{args.base}", flush=True)
    server.serve_forever()
