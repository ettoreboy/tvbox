#!/usr/bin/env python3
"""
tvbox-web: serves the TV pages (photos.html, weather.html), the photo list of a
Google Photos shared album and the Home Assistant thermostats/doors on 127.0.0.1:8090.
Photos are never stored here: the page loads them straight from Google. Only the list
of URLs is cached, so the TV keeps going through a Wi-Fi drop or an offline reboot.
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
HA_URL = "http://127.0.0.1:8123"
HA_TOKEN_FILE = os.path.expanduser("~/.config/tvbox/ha-token")
DOOR_CLASSES = ("door", "window", "opening", "garage_door")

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


KIND_ORDER = ("thermostat", "door", "sensor", "binary", "switch")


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


def ha(path: str, token: str, body: dict | None = None):
    req = urllib.request.Request(f"{HA_URL}{path}", headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
                                 data=json.dumps(body).encode() if body else None)
    with urllib.request.urlopen(req, timeout=5) as r:
        return json.load(r)


def home() -> dict:
    """Read Home Assistant locally; the token never leaves the Pi."""
    try:
        with open(HA_TOKEN_FILE) as f:
            token = f.read().strip()
    except OSError:
        return {"items": [], "error": "no Home Assistant token"}
    try:
        labelled = set(ha("/api/template", token, {"template": "{{ label_entities('tvbox') | list | tojson }}"}))
    except Exception:  # no such label yet, or older HA: fall back to auto mode
        labelled = set()
    try:
        return {"items": pick_home(ha("/api/states", token), labelled)}
    except Exception as e:  # HA restarting, token revoked
        return {"items": [], "error": str(e)}


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=ROOT, **kwargs)

    def do_GET(self):
        route = self.path.split("?")[0]
        if route == "/api/photos":
            data = {"photos": photos()}
        elif route == "/api/home":
            data = home()
        else:
            return super().do_GET()
        body = json.dumps(data).encode()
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
    print("selftest ok")


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        selftest()
        sys.exit(0)
    load_cache()
    log(f"listening on 127.0.0.1:{PORT}")
    http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
