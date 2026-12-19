# How the TV Box works (English)

## What you see on the TV

Three full-screen "channels", switched with the TV remote (HDMI CEC, see [cec-channel-switcher.md](cec-channel-switcher.md)):

1. **Photos:** a slideshow of a Google Photos shared album. Each photo is loaded straight from Google at the TV's size; nothing is stored on the box.
2. **Weather:** current conditions, the next 12 hours and 5 days, from [Open-Meteo](https://open-meteo.com) (no account, no ads, no cookie prompts).
3. **Casa:** thermostats and door sensors from Home Assistant. Give any entity the label `tvbox` in Home Assistant to show exactly the labelled ones (sensors, lights and switches too).

## What runs on the Raspberry Pi

| Piece | What it does |
|-------|--------------|
| **labwc + LightDM autologin** | Starts the screen session on boot, no login prompt. |
| **tvbox-web** (`127.0.0.1:8090`, only reachable from the Pi itself) | Serves the photos and weather pages, and reads the album's photo list every 30 minutes. It keeps the last good list, so a Wi-Fi drop or a reboot without internet doesn't blank the TV. |
| **Chromium** (kiosk windows) | Shows the pages full screen. Channel 1 starts on boot, channels 2 and 3 on the first press of their key. |
| **Home Assistant** (optional, `:8123`) | Reads the thermostats and door sensor from the Sonoff Zigbee Bridge (eWeLink account). The weather page shows them in the *Casa* panel. New devices are added in its web UI. |
| **cec-channel** | Listens to the TV remote and brings the right window to the front. |
| **Nightly updates** (3:00 AM) | `apt` update and upgrade. |

## Where the photos live

In Google Photos only. The album link is stored on the Pi in `~/.config/tvbox/gphotos-album`; to change album, run `./scripts/install-tvbox.sh -a <new link>`.

How to add photos: [Adding photos](adding-photos.md) · [Come aggiungere foto](come-aggiungere-foto.md).
