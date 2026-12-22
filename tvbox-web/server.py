#!/usr/bin/env python3
"""
tvbox-web: serves the TV pages (photos, weather, casa, news), the photo list of a
Google Photos shared album, the Home Assistant devices, what the speakers are playing and news
headlines on 127.0.0.1:8090.
Photos are never stored here: the page loads them straight from Google. Only the list
of URLs is cached, so the TV keeps going through a Wi-Fi drop or an offline reboot.
"""
import email.utils
import html
import http.server
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.abspath(__file__))
ALBUM_FILE = os.path.expanduser("~/.config/tvbox/gphotos-album")
CACHE_FILE = os.path.expanduser("~/.cache/tvbox/photos.json")
PORT = 8090
TTL = 30 * 60  # refresh the album list every 30 min
RETRY = 5 * 60  # after a failed fetch, try again in 5 min
HA_URL = "http://127.0.0.1:8123"
HA_TOKEN_FILE = os.path.expanduser("~/.config/tvbox/ha-token")
# Speakers Home Assistant doesn't see, one per line: "Kenwood Stereo = http://musicbox.local:8098"
# (a ytm-cast-receiver: YouTube Music casts to it bypass Music Assistant). Read via <url>/api/now-playing.
SPEAKERS_FILE = os.path.expanduser("~/.config/tvbox/speakers")
DOOR_CLASSES = ("door", "window", "opening", "garage_door")
NEWS_FEEDS = (("ANSA", "https://www.ansa.it/sito/notizie/topnews/topnews_rss.xml"),
              ("Il Fatto Quotidiano", "https://www.ilfattoquotidiano.it/feed/"))
RSS_CONTENT = "{http://purl.org/rss/1.0/modules/content/}encoded"
WP_FOOTER = re.compile(r"^L.articolo .* proviene da ")  # WordPress "L'articolo X proviene da Il Fatto Quotidiano."
NEWS_TTL = 10 * 60

# shortcut: scrapes the public album page (undocumented format, Google may change it) and
# big albums may list only the first ~500 items. Upgrade path: Google Photos Picker API.
PHOTO_RE = re.compile(r'\["(https://lh3\.googleusercontent\.com/pw/[A-Za-z0-9_-]+)"')
# shortcut: videos are marked by the undocumented key "76647426" (duration, size, then the item's URL);
# if Google renames it, videos just show as their still frame.
VIDEO_RE = re.compile(r'"76647426":\[.{0,400}?\["(https://lh3\.googleusercontent\.com/pw/[A-Za-z0-9_-]+)"\]')

state = {"photos": [], "videos": [], "next": 0.0}
news_state = {"sources": {}, "next": 0.0}


def log(msg: str) -> None:
    print(msg, flush=True)


def extract(html: str) -> list[str]:
    return list(dict.fromkeys(PHOTO_RE.findall(html)))  # unique, album order


def extract_videos(html: str) -> list[str]:
    return list(dict.fromkeys(VIDEO_RE.findall(html)))


def fetch_album(url: str) -> tuple[list[str], list[str]]:
    req = urllib.request.Request(url, headers={
        "User-Agent": "Mozilla/5.0 (X11; Linux aarch64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130 Safari/537.36",
        "Accept-Language": "en",
        "Cookie": "SOCS=CAI; CONSENT=YES+",  # skip the EU consent interstitial
    })
    with urllib.request.urlopen(req, timeout=20) as r:
        page = r.read().decode("utf-8", "replace")
    return extract(page), extract_videos(page)


def load_cache() -> None:
    try:
        with open(CACHE_FILE) as f:
            cached = json.load(f)
        state["photos"], state["videos"] = cached["photos"], cached.get("videos", [])
        log(f"cache: {len(state['photos'])} photos")
    except (OSError, ValueError, KeyError):
        pass


def save_cache(photos: list[str], videos: list[str]) -> None:
    os.makedirs(os.path.dirname(CACHE_FILE), exist_ok=True)
    tmp = CACHE_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump({"photos": photos, "videos": videos, "updated": int(time.time())}, f)
    os.replace(tmp, CACHE_FILE)


def photos() -> list[str]:
    if time.time() < state["next"]:
        return state["photos"]
    try:
        with open(ALBUM_FILE) as f:
            found, videos = fetch_album(f.read().strip())
        if found:
            if (found, videos) != (state["photos"], state["videos"]):
                save_cache(found, videos)
                log(f"album: {len(found)} items, {len(videos)} videos")
            state["photos"], state["videos"] = found, videos
            state["next"] = time.time() + TTL
            return found
        log("album: 0 photos found (page changed or album empty); keeping last list")
    except Exception as e:  # network down, bad URL, missing config
        log(f"album: fetch failed ({e}); keeping last list")
    state["next"] = time.time() + RETRY
    return state["photos"]  # never swap a good list for an empty one


KIND_ORDER = ("media", "thermostat", "door", "sensor", "binary", "switch")
ACTIVE = ("playing", "paused")


def pick_home(states: list[dict], labelled: set[str] | None = None) -> list[dict]:
    """Devices for the TV, in the small shape the pages need.
    Without a 'tvbox' label in Home Assistant: thermostats, door/window and temperature/humidity sensors.
    With it: exactly the labelled entities (thermostats, doors, sensors, lights/switches)."""
    items = []
    for s in states:
        eid = s["entity_id"]
        if labelled and eid not in labelled:
            continue
        domain, a, state = eid.split(".")[0], s.get("attributes", {}), s.get("state")
        base = {"name": a.get("friendly_name", eid), "down": state in ("unavailable", "unknown")}
        if domain == "climate":
            items.append(base | {"kind": "thermostat", "temp": a.get("current_temperature"), "target": a.get("temperature"),
                                 "heating": a.get("hvac_action") == "heating", "off": state == "off"})
        elif domain == "binary_sensor" and a.get("device_class") in DOOR_CLASSES:
            items.append(base | {"kind": "door", "open": state == "on"})
        elif domain == "media_player":
            if not labelled and state == "unavailable":
                continue  # auto mode: every speaker that is there, playing or not
            picture = a.get("entity_picture")  # HA's proxy path, or a remote URL
            items.append(base | {"kind": "media", "state": state, "title": tidy(a.get("media_title")),
                                 "artist": tidy(a.get("media_artist") or a.get("media_album_artist") or a.get("app_name")),
                                 "picture": f"{HA_URL}{picture}" if picture and picture.startswith("/") else picture})
        elif not labelled and not (domain == "sensor" and a.get("device_class") in ("temperature", "humidity")):
            continue  # auto mode: thermostats, doors, temperature/humidity only
        elif domain == "sensor":
            items.append(base | {"kind": "sensor", "value": state, "unit": a.get("unit_of_measurement", ""),
                                 "class": a.get("device_class")})
        elif domain == "binary_sensor":
            items.append(base | {"kind": "binary", "on": state == "on", "class": a.get("device_class")})
        elif domain in ("light", "switch", "fan", "input_boolean"):
            items.append(base | {"kind": "switch", "on": state == "on"})
    return sorted(items, key=lambda i: (KIND_ORDER.index(i["kind"]), i["name"]))


def tidy(text: str | None) -> str | None:
    """Radio stream titles can reach Home Assistant URL-encoded ("Alle%20Kleine%20Dingen")."""
    return urllib.parse.unquote(text) if text and re.search(r"%[0-9A-Fa-f]{2}", text) else text


def receiver_item(name: str, now: dict) -> dict | None:
    """A ytm-cast-receiver's /api/now-playing as a media item, or None when it's idle."""
    if now.get("state") not in ACTIVE:
        return None
    t = now.get("track") or {}
    return {"name": name, "down": False, "kind": "media", "state": now["state"], "title": t.get("title"),
            "artist": t.get("artist"), "picture": t.get("thumbnail")}


def receivers() -> list[dict]:
    items = []
    try:
        with open(SPEAKERS_FILE) as f:
            lines = [l.split("#")[0] for l in f]
    except OSError:
        return items
    for line in lines:
        name, _, url = (part.strip() for part in line.partition("="))
        if not (name and url):
            continue
        try:
            with urllib.request.urlopen(f"{url.rstrip('/')}/api/now-playing", timeout=2) as r:
                if item := receiver_item(name, json.load(r)):
                    items.append(item)
        except Exception:  # speaker off or restarting: just no card
            pass
    return items


def merge_media(items: list[dict]) -> list[dict]:
    """One card per speaker name (HA's Cast and Music Assistant entities, and a receiver, can all name
    the same box): the one that is playing wins, then paused, then the rest. Kind order kept."""
    rank = {"playing": 0, "paused": 1, "off": 3, "unavailable": 4}  # idle / on / standby: 2
    best: dict[str, dict] = {}
    for i in (i for i in items if i["kind"] == "media"):
        if i["name"] not in best or rank.get(i["state"], 2) < rank.get(best[i["name"]]["state"], 2):
            best[i["name"]] = i
    rest = [i for i in items if i["kind"] != "media"]
    return sorted(list(best.values()) + rest, key=lambda i: (KIND_ORDER.index(i["kind"]), i["name"]))


def ha(path: str, token: str, body: dict | None = None):
    req = urllib.request.Request(f"{HA_URL}{path}", headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
                                 data=json.dumps(body).encode() if body else None)
    with urllib.request.urlopen(req, timeout=5) as r:
        return json.load(r)


def home() -> dict:
    """Read Home Assistant locally (the token never leaves the Pi), plus the speakers it doesn't see."""
    extra = receivers()
    try:
        with open(HA_TOKEN_FILE) as f:
            token = f.read().strip()
    except OSError:
        return {"items": merge_media(extra), "error": "no Home Assistant token"}
    try:
        labelled = set(ha("/api/template", token, {"template": "{{ label_entities('tvbox') | list | tojson }}"}))
    except Exception:  # no such label yet, or older HA: fall back to auto mode
        labelled = set()
    try:
        return {"items": merge_media(pick_home(ha("/api/states", token), labelled) + extra)}
    except Exception as e:  # HA restarting, token revoked
        return {"items": merge_media(extra), "error": str(e)}


def plain_text(fragment: str) -> str:
    """HTML fragment from a feed -> plain paragraphs (one per line), for the expanded headline."""
    t = html.unescape(re.sub(r"<[^>]+>", "", re.sub(r"(?i)</p>|<br\s*/?>", "\n", fragment)))
    paras = (" ".join(p.split()) for p in t.split("\n"))
    return "\n".join(p for p in paras if p and not WP_FOOTER.match(p))[:4000]


def parse_feed(xml: bytes) -> list[dict]:
    """RSS items as {"title", "time" (unix seconds or None), "text"}, feed order (newest first)."""
    items = []
    for it in ET.fromstring(xml).iter("item"):
        title = html.unescape((it.findtext("title") or "").strip())  # WordPress feeds double-encode quotes
        if not title:
            continue
        try:
            ts = int(email.utils.parsedate_to_datetime(it.findtext("pubDate")).timestamp())
        except (TypeError, ValueError):
            ts = None
        items.append({"title": title, "time": ts, "text": plain_text(it.findtext(RSS_CONTENT) or it.findtext("description") or "")})
    return items


def merge_headlines(old: list[dict], new: list[dict], now: float) -> list[dict]:
    """What the feed holds now (early in the morning that's still yesterday's) plus what we saw earlier
    today, newest first: feeds hold only the latest few.
    shortcut: kept in memory only, a restart forgets headlines already gone from the feed."""
    today, seen, out = time.localtime(now)[:3], set(), []
    earlier_today = [i for i in old if i["time"] and time.localtime(i["time"])[:3] == today]
    for i in sorted(new + earlier_today, key=lambda i: -(i["time"] or 0)):
        if i["time"] and i["title"] not in seen:
            seen.add(i["title"])
            out.append(i)
    return out[:100]


def news() -> dict:
    if time.time() >= news_state["next"]:
        now = time.time()
        for name, url in NEWS_FEEDS:
            try:
                req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (tvbox)"})
                with urllib.request.urlopen(req, timeout=10) as r:
                    news_state["sources"][name] = merge_headlines(news_state["sources"].get(name, []), parse_feed(r.read(5_000_000)), now)
            except Exception as e:  # one site down or changed: keep its last headlines
                log(f"news: {name} failed ({e}); keeping last headlines")
        news_state["next"] = now + NEWS_TTL
    return {"sources": [{"name": n, "items": news_state["sources"].get(n, [])} for n, _ in NEWS_FEEDS]}


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=ROOT, **kwargs)

    def do_GET(self):
        route = self.path.split("?")[0]
        if route == "/api/photos":
            data = {"photos": photos(), "videos": state["videos"]}
        elif route == "/api/home":
            data = home()
        elif route == "/api/news":
            data = news()
        else:
            return super().do_GET()
        body = json.dumps(data).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body)

    def end_headers(self):
        # pages and the splash change on deploy/change-splash: revalidate every time (localhost, cheap)
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()

    def log_message(self, *args):
        pass  # keep the journal quiet; album changes are logged above


def selftest() -> None:
    a = "https://lh3.googleusercontent.com/pw/AP1GczA_b-1"
    b = "https://lh3.googleusercontent.com/pw/AP1GczB_c-2"
    html = (f'x[["{a}",4032,3024,null],["{b}",1080,1920],["{a}",1,1]]'
            '"https://lh3.googleusercontent.com/a/avatar"')
    assert extract(html) == [a, b], extract(html)
    assert extract("<html>consent page</html>") == []
    page = f'[["AF1Qip1",["{a}",1920,1080],1,{{"15":1,"76647426":[38761,null,1920,1080,[[1,null,1920,1080]],null,["{a}"]]}}],["AF1Qip2",["{b}",4032,3024]]]'
    assert extract(page) == [a, b] and extract_videos(page) == [a], extract_videos(page)
    states = [
        {"entity_id": "climate.soggiorno", "state": "heat",
         "attributes": {"friendly_name": "Soggiorno", "current_temperature": 20.5, "temperature": 21, "hvac_action": "heating"}},
        {"entity_id": "binary_sensor.porta", "state": "on", "attributes": {"friendly_name": "Porta", "device_class": "door"}},
        {"entity_id": "binary_sensor.motion", "state": "on", "attributes": {"device_class": "motion"}},
        {"entity_id": "climate.camera", "state": "unavailable", "attributes": {"friendly_name": "Camera"}},
    ]
    got = pick_home(states)
    assert [i["name"] for i in got] == ["Camera", "Soggiorno", "Porta"], got
    assert got[0]["down"] and got[1]["heating"] and got[1]["temp"] == 20.5 and got[2]["open"], got
    batt = {"entity_id": "sensor.batt", "state": "100", "attributes": {"device_class": "battery", "unit_of_measurement": "%"}}
    temp = {"entity_id": "sensor.t", "state": "21.0", "attributes": {"friendly_name": "Termometro", "device_class": "temperature", "unit_of_measurement": "°C"}}
    assert [i["name"] for i in pick_home([batt, temp])] == ["Termometro"]  # auto: temperature yes, battery no
    states += [{"entity_id": "sensor.umidita", "state": "55", "attributes": {"friendly_name": "Umidità", "unit_of_measurement": "%"}},
               {"entity_id": "light.salotto", "state": "on", "attributes": {"friendly_name": "Luce"}}]
    got = pick_home(states, {"climate.soggiorno", "sensor.umidita", "light.salotto", "binary_sensor.motion"})
    assert [i["kind"] for i in got] == ["thermostat", "sensor", "binary", "switch"], got
    assert got[1]["value"] == "55" and got[1]["unit"] == "%" and got[3]["on"], got
    cucina = {"entity_id": "media_player.cucina", "state": "playing", "attributes": {"friendly_name": "Cucina",
              "media_title": "Song", "media_artist": "Band", "entity_picture": "/api/media_player_proxy/media_player.cucina?token=t"}}
    idle = {"entity_id": "media_player.tv", "state": "idle", "attributes": {"friendly_name": "TV"}}
    ma_kenwood = {"entity_id": "media_player.kenwood", "state": "idle", "attributes": {"friendly_name": "Kenwood Stereo"}}
    gone = {"entity_id": "media_player.shield", "state": "unavailable", "attributes": {"friendly_name": "SHIELD"}}
    got = pick_home([cucina, idle, ma_kenwood, gone] + states)
    assert [i["name"] for i in got if i["kind"] == "media"] == ["Cucina", "Kenwood Stereo", "TV"], got  # auto: all but unavailable
    assert got[0]["kind"] == "media" and got[0]["picture"] == "http://127.0.0.1:8123/api/media_player_proxy/media_player.cucina?token=t"
    cast_off = {"entity_id": "media_player.cucina_cast", "state": "off", "attributes": {"friendly_name": "Cucina"}}
    assert [(i["name"], i["state"]) for i in merge_media(pick_home([cast_off, cucina]))] == [("Cucina", "playing")]
    yt = receiver_item("Kenwood Stereo", {"state": "playing", "track": {"title": "Brano", "artist": "Artista", "thumbnail": "https://i.ytimg.com/x.jpg"}})
    assert receiver_item("Kenwood Stereo", {"state": "idle", "track": None}) is None
    merged = merge_media(pick_home([cucina, ma_kenwood], {"media_player.cucina", "media_player.kenwood"}) + [yt])
    assert [(i["name"], i["state"]) for i in merged] == [("Cucina", "playing"), ("Kenwood Stereo", "playing")], merged
    assert merged[1]["title"] == "Brano" and merged[1]["picture"].startswith("https://"), merged
    assert tidy("Alle%20Kleine%20Dingen") == "Alle Kleine Dingen" and tidy("100% Pure Love") == "100% Pure Love"
    rss = (b'<?xml version="1.0"?><rss><channel><title>Feed</title>'
           b'<item><title><![CDATA[Uno &#8220;due&#8221;]]></title><pubDate>Sat, 19 Dec 2026 13:44:50 +0000</pubDate>'
           b'<description><![CDATA[<p>Primo <b>pezzo</b>&#8217;s</p><p>Secondo</p><p>L&#8217;articolo Uno proviene da Il Fatto Quotidiano.</p>]]></description></item>'
           b'<item><title>Tre &amp; quattro</title></item><item><title></title></item></channel></rss>')
    assert parse_feed(rss) == [{"title": "Uno \u201cdue\u201d", "time": 1797687890, "text": "Primo pezzo\u2019s\nSecondo"},
                               {"title": "Tre & quattro", "time": None, "text": ""}], parse_feed(rss)
    now = time.mktime((2026, 12, 19, 15, 0, 0, 0, 0, -1))
    old = [{"title": "Mattina", "time": int(now) - 6 * 3600}, {"title": "Ieri, uscito dal feed", "time": int(now) - 24 * 3600}]
    new = [{"title": "Ora", "time": int(now)}, {"title": "Mattina", "time": int(now) - 6 * 3600},
           {"title": "Ieri, ancora nel feed", "time": int(now) - 20 * 3600}, {"title": "Senza ora", "time": None}]
    assert [i["title"] for i in merge_headlines(old, new, now)] == ["Ora", "Mattina", "Ieri, ancora nel feed"]
    print("selftest ok")


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        selftest()
        sys.exit(0)
    load_cache()
    log(f"listening on 127.0.0.1:{PORT}")
    http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
