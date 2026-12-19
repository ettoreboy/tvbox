#!/usr/bin/env python3
"""
tvbox-web: serves the TV pages (photos.html, weather.html) and the photo list of a
Google Photos shared album on 127.0.0.1:8090. Photos are never stored here: the page
loads them straight from Google. Only the list of URLs is cached, so the TV keeps
going through a Wi-Fi drop or an offline reboot.
"""
import http.server
import json
import os
import re
import sys
import time
import urllib.request

ROOT = os.path.dirname(os.path.abspath(__file__))
ALBUM_FILE = os.path.expanduser("~/.config/tvbox/gphotos-album")
CACHE_FILE = os.path.expanduser("~/.cache/tvbox/photos.json")
PORT = 8090
TTL = 30 * 60  # refresh the album list every 30 min
RETRY = 5 * 60  # after a failed fetch, try again in 5 min

# shortcut: scrapes the public album page (undocumented format, Google may change it) and
# big albums may list only the first ~500 items. Upgrade path: Google Photos Picker API.
PHOTO_RE = re.compile(r'\["(https://lh3\.googleusercontent\.com/pw/[A-Za-z0-9_-]+)"')

state = {"photos": [], "next": 0.0}


def log(msg: str) -> None:
    print(msg, flush=True)


def extract(html: str) -> list[str]:
    return list(dict.fromkeys(PHOTO_RE.findall(html)))  # unique, album order


def fetch_album(url: str) -> list[str]:
    req = urllib.request.Request(url, headers={
        "User-Agent": "Mozilla/5.0 (X11; Linux aarch64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130 Safari/537.36",
        "Accept-Language": "en",
        "Cookie": "SOCS=CAI; CONSENT=YES+",  # skip the EU consent interstitial
    })
    with urllib.request.urlopen(req, timeout=20) as r:
        return extract(r.read().decode("utf-8", "replace"))


def load_cache() -> None:
    try:
        with open(CACHE_FILE) as f:
            state["photos"] = json.load(f)["photos"]
        log(f"cache: {len(state['photos'])} photos")
    except (OSError, ValueError, KeyError):
        pass


def save_cache(photos: list[str]) -> None:
    os.makedirs(os.path.dirname(CACHE_FILE), exist_ok=True)
    tmp = CACHE_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump({"photos": photos, "updated": int(time.time())}, f)
    os.replace(tmp, CACHE_FILE)


def photos() -> list[str]:
    if time.time() < state["next"]:
        return state["photos"]
    try:
        with open(ALBUM_FILE) as f:
            found = fetch_album(f.read().strip())
        if found:
            if found != state["photos"]:
                save_cache(found)
                log(f"album: {len(found)} photos")
            state["photos"] = found
            state["next"] = time.time() + TTL
            return found
        log("album: 0 photos found (page changed or album empty); keeping last list")
    except Exception as e:  # network down, bad URL, missing config
        log(f"album: fetch failed ({e}); keeping last list")
    state["next"] = time.time() + RETRY
    return state["photos"]  # never swap a good list for an empty one


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=ROOT, **kwargs)

    def do_GET(self):
        if self.path.split("?")[0] != "/api/photos":
            return super().do_GET()
        body = json.dumps({"photos": photos()}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass  # keep the journal quiet; album changes are logged above


def selftest() -> None:
    a = "https://lh3.googleusercontent.com/pw/AP1GczA_b-1"
    b = "https://lh3.googleusercontent.com/pw/AP1GczB_c-2"
    html = (f'x[["{a}",4032,3024,null],["{b}",1080,1920],["{a}",1,1]]'
            '"https://lh3.googleusercontent.com/a/avatar"')
    assert extract(html) == [a, b], extract(html)
    assert extract("<html>consent page</html>") == []
    print("selftest ok")


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        selftest()
        sys.exit(0)
    load_cache()
    log(f"listening on 127.0.0.1:{PORT}")
    http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
