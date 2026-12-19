#!/usr/bin/env python3
"""
CEC channel switcher daemon: listen to TV remote (cec-client), switch Wayland
focus to the configured channel (app_id) via wlrctl. Runs in the user session.
"""
import os
import re
import shutil
import subprocess
import sys
import threading
import time

CONFIG_DIR = os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config")) + "/tvbox"
CONFIG_FILE = f"{CONFIG_DIR}/channel-config"
CEC_PARSER_VERSION = "2025-03-python"


def log(msg: str) -> None:
    print(msg, flush=True)


CONTEXT_KEYS = ("left", "right", "up", "down", "select", "back")
ROTATE_PAUSE = 5 * 60  # after a remote key, the TV stays on its channel this long before rotating again


def load_config() -> tuple[dict, dict, dict, int, int]:
    """Load channel-config. Returns (channel_app, channel_start, channel_keys, max_channel, rotate);
    channel_keys[N][key] = command for N_left/N_right/N_up/N_down/N_select/N_back;
    rotate = seconds per channel when nobody uses the remote (rotate=N, 0 = off)."""
    channel_app = {}
    channel_start = {}
    channel_keys = {}
    max_channel = 0
    rotate = 0

    if not os.path.isfile(CONFIG_FILE):
        return channel_app, channel_start, channel_keys, max_channel, rotate

    with open(CONFIG_FILE) as f:
        for raw in f:
            line = raw.split("#")[0].strip()
            if not line or "=" not in line:
                continue
            key, _, val = line.partition("=")
            key = key.strip()
            val = val.strip()

            if re.match(r"^\d+$", key):
                n = int(key)
                channel_app[key] = val
                max_channel = max(max_channel, n)
            elif m := re.match(r"^(\d+)_start$", key):
                channel_start[m.group(1)] = val
            elif m := re.match(rf"^(\d+)_({'|'.join(CONTEXT_KEYS)})$", key):
                channel_keys.setdefault(m.group(1), {})[m.group(2)] = val
            elif key == "rotate" and val.isdigit():
                rotate = int(val)

    if max_channel == 0 and "1" in channel_app:
        max_channel = 1

    return channel_app, channel_start, channel_keys, max_channel, rotate


def focus_channel(
    num: str,
    channel_app: dict,
    channel_start: dict,
) -> bool:
    app_id = channel_app.get(num)
    if not app_id:
        return False

    start_cmd = channel_start.get(num)

    if shutil.which("wlrctl"):
        # Chromium --app windows: app_id is generated, the page <title> is the stable id
        selectors = [f"app_id:{app_id}", f"title:{app_id}"]
        for selector in selectors:
            r = subprocess.run(["wlrctl", "window", "focus", selector], capture_output=True, timeout=2)
            if r.returncode == 0:
                log(f"channel {num}: {app_id} (ok)")
                return True
        log(f"channel {num}: {app_id} (no window)")
    else:
        log(f"channel {num}: {app_id} (wlrctl not found)")

    if start_cmd:

        def run_start():
            subprocess.Popen(start_cmd, shell=True)
            time.sleep(2)
            if shutil.which("wlrctl"):
                for selector in (f"app_id:{app_id}", f"title:{app_id}"):
                    r = subprocess.run(["wlrctl", "window", "focus", selector], capture_output=True, timeout=2)
                    if r.returncode == 0:
                        break

        log(f"channel {num}: starting {start_cmd}")
        threading.Thread(target=run_start, daemon=True).start()

    return False


def parse_key_line(line: str) -> str | None:
    """Parse cec-client output. Returns key string or None."""
    line = line.replace("\r", "")
    if "key pressed:" not in line:
        return None

    # Directional / special keys
    if "key pressed: channel up" in line:
        return "channelup"
    if "key pressed: channel down" in line:
        return "channeldown"
    if "key pressed: left" in line:
        return "left"
    if "key pressed: right" in line:
        return "right"
    if "key pressed: up" in line:
        return "up"
    if "key pressed: down" in line:
        return "down"
    if "key pressed: select" in line:
        return "select"
    if "key pressed: exit" in line or "key pressed: backward" in line or "key pressed: return" in line:  # Samsung: "return (Samsung)"
        return "back"

    # Digits 0-9 (cec-client format: "key pressed: 2 (22, 0)" or "key pressed: 1 (21)")
    for n in "1", "2", "3", "4", "5", "6", "7", "8", "9", "0":
        if f"key pressed: {n} " in line or f"key pressed: {n}(" in line or f"key pressed: {n} (" in line:
            return n

    return None


def main() -> None:
    log(f"started (parser {CEC_PARSER_VERSION})")

    channel_app, channel_start, channel_keys, max_channel, rotate = load_config()
    if max_channel == 0:
        print(f"error: no channels in {CONFIG_FILE}", file=sys.stderr)
        sys.exit(1)

    state = {"channel": "1", "last_key": 0.0}  # shared with the rotation thread
    osd_name = os.environ.get("CEC_OSD_NAME") or (os.uname().nodename if hasattr(os, "uname") else "tvbox")
    osd_name = (osd_name or "tvbox")[:14]

    log(f"listening (channels 1-{max_channel}, OSD: {osd_name})")
    if os.environ.get("CEC_DEBUG"):
        log(f"debug mode on (CEC_DEBUG={os.environ.get('CEC_DEBUG')}): unparsed key lines will be logged")

    # Boot: this service starts before the TV session (LightDM waits for it); labwc's autostart opens channel 1.
    if not shutil.which("cec-client"):
        print("error: cec-client not found", file=sys.stderr)
        sys.exit(1)

    if rotate and max_channel > 1:
        log(f"rotating channels every {rotate}s (paused {ROTATE_PAUSE // 60} min after a remote key)")
        threading.Thread(target=rotate_channels, args=(rotate, state, max_channel, channel_app, channel_start), daemon=True).start()

    last_key = None

    while True:
        proc = None
        try:
            proc = subprocess.Popen(
                ["cec-client", "-o", osd_name],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                bufsize=1,
            )
            # Keep stdin open (never close) so cec-client doesn't exit on EOF
            assert proc.stdin is not None

            for line in proc.stdout or []:
                line = line.rstrip("\n").replace("\r", "")
                if "physical address" in line and "invalid" in line:
                    log("cec: physical address invalid (TV may not send keys)")

                key = parse_key_line(line)
                if key:
                    now = time.time()
                    if key == last_key and (now - state["last_key"]) < 0.5:
                        continue  # debounce duplicate key presses

                    last_key = key
                    state["last_key"] = now
                    log(f"key: {key}")
                    state["channel"] = on_key(
                        key,
                        state["channel"],
                        max_channel,
                        channel_app,
                        channel_start,
                        channel_keys,
                    )
                elif os.environ.get("CEC_DEBUG") and "key" in line and "press" in line:
                    log(f"unparsed: {line[:100]}")

        except Exception as e:
            log(f"cec-client error: {e}")
        finally:
            if proc:
                try:
                    proc.terminate()
                    proc.wait(timeout=5)
                except Exception:
                    pass

        log("cec-client exited, retry in 15s")
        time.sleep(15)


def rotate_channels(every: int, state: dict, max_channel: int, channel_app: dict, channel_start: dict) -> None:
    """Show the next channel every `every` seconds, unless the remote was used in the last ROTATE_PAUSE."""
    while True:
        time.sleep(every)
        if time.time() - state["last_key"] < ROTATE_PAUSE:
            continue
        nxt = str(int(state["channel"]) % max_channel + 1)
        focus_channel(nxt, channel_app, channel_start)
        state["channel"] = nxt


def on_key(
    key: str,
    current_channel: str,
    max_channel: int,
    channel_app: dict,
    channel_start: dict,
    channel_keys: dict,
) -> str:
    """Handle key. Returns new current_channel."""
    cmd = channel_keys.get(current_channel, {}).get(key)
    if cmd:  # the channel handles this key itself (e.g. photos: left/right; news: up/down/select/back)
        log(f"channel {current_channel}: {key} -> {cmd}")
        subprocess.Popen(cmd, shell=True)
        return current_channel
    if key in "123456789":
        focus_channel(key, channel_app, channel_start)
        return key
    if key == "0":
        focus_channel("1", channel_app, channel_start)
        return "1"
    if key in ("channelup", "chup"):  # arrows are for the pages (N_up/N_down), not channel switching
        n = int(current_channel)
        next_n = (n % max_channel) + 1
        focus_channel(str(next_n), channel_app, channel_start)
        return str(next_n)
    if key in ("channeldown", "chdown"):
        n = int(current_channel)
        next_n = max_channel if n <= 1 else n - 1
        focus_channel(str(next_n), channel_app, channel_start)
        return str(next_n)
    return current_channel


def selftest() -> None:
    import tempfile
    global CONFIG_FILE
    assert parse_key_line("TRAFFIC: [ 1] key pressed: select (0) current(ff)") == "select"
    assert parse_key_line("key pressed: exit (d) current(ff)") == "back"
    assert parse_key_line("DEBUG: [ 1] key pressed: return (Samsung) (91) current(ff) duration(500)") == "back"
    assert parse_key_line("key pressed: channel up (30)") == "channelup"
    assert parse_key_line("key pressed: 4 (24)") == "4"
    with tempfile.NamedTemporaryFile("w", suffix=".cfg", delete=False) as f:
        f.write("1=tvphotos\n1_left=wtype -k Left\n4=tvnews\n4_up=wtype -k Up\n4_select=wtype -k Return\n4_bogus=x\nrotate=60\n")
    CONFIG_FILE = f.name
    app, start, keys, top, rotate = load_config()
    os.unlink(f.name)
    assert rotate == 60
    assert top == 4 and keys == {"1": {"left": "wtype -k Left"}, "4": {"up": "wtype -k Up", "select": "wtype -k Return"}}, keys
    print("selftest ok")


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        selftest()
        sys.exit(0)
    main()
