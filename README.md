# TV Box – Raspberry Pi photo frame + weather

Simple setup to turn a **Raspberry Pi** (connected to a TV) into:

- **Channel 1: Google Photos slideshow** – streams a shared album; nothing is stored on the Pi, add photos from your phone
- **Channel 2: weather** – a clean full-screen page (Open-Meteo, no account, no ads, no cookie prompts), plus a *Casa* panel with thermostats and room temperatures from Home Assistant
- **Home Assistant** (optional, light Container install) – reads your eWeLink / Sonoff Zigbee devices; add future devices from its web UI
- **Channel 3: Casa** – thermostats, door and other Home Assistant devices you pick with the label `tvbox`, plus what your speakers are playing
- **Channel 4: Notizie** – today's headlines from ANSA and Il Fatto Quotidiano in one list, split into morning, afternoon and evening; ▲ ▼ and OK on the remote open a headline
- **TV remote control** (HDMI CEC) – keys 1–4, channel up/down, ◀ ▶ for previous/next photo
- **LightDM autologin** and **nightly apt updates** (3:00 AM)

<img width="1920" height="1080" alt="image" src="https://github.com/user-attachments/assets/d4b5a55a-e511-41d4-ba2c-474fd319a52e" />


Scripts run from your machine (Mac/Linux) via SSH. Credentials via env vars or arguments.

## Requirements

- Raspberry Pi 4 (or compatible) with **Debian / Raspberry Pi OS**, connected to the same network
- SSH access to the Pi (user + password or key)
- On your computer: **sshpass** (for password-based SSH from scripts), or use SSH keys and adapt the scripts

```bash
# macOS
brew install sshpass
```

## Configuration

Use **environment variables** or **script arguments** for the Pi's host, user, and password.

```bash
export RASP_HOST=192.168.178.33    # or your Pi IP / hostname (e.g. tvbox.local)
export RASP_USER=admin             # SSH user on the Pi
export RASP_PASS=your_password     # SSH password (or use SSH keys and remove sshpass)
```

Or pass them when running a script:

```bash
./scripts/setup-raspberry.sh [OPTIONS] [HOST] [USER] [PASSWORD]
./scripts/install-tvbox.sh [OPTIONS] [HOST] [USER] [PASSWORD]
./scripts/install-cec-channel.sh [OPTIONS] [HOST] [USER] [PASSWORD]
./scripts/harden-tvbox.sh [OPTIONS] [HOST] [USER] [PASSWORD]
./scripts/change-splash.sh [IMAGE_PATH] [HOST] [USER] [PASSWORD]
```

All scripts support `-h` or `--help`. Setup supports `-l` / `--language CODE` (e.g. `it`, `en`, `de`, `fr`, `es`, `pt`, `nl`; default `en`).

Scripts exit with usage if host, user, or password are missing.

## Usage

**1. Initial Pi setup (optional)**  
Update Debian, fix locale warnings, set system language (default: English):

```bash
./scripts/setup-raspberry.sh
# With language: ./scripts/setup-raspberry.sh -l it 192.168.1.10 pi mypassword
```

**2. Create the photo album**  
In Google Photos make an album (e.g. "TV Box"), add photos, then **Share → Create link**. Optional: make it a *live album* (people & pets) so it fills itself.

**3. Install the TV channels (photos + weather + autologin + nightly updates)**

```bash
./scripts/install-tvbox.sh -a https://photos.app.goo.gl/XXXXXXXX
# weather elsewhere: --lat 45.46 --lon 9.19 --place Milano  (default: Lana)
```

**4. (Optional) Install the CEC channel switcher** to use the TV remote. See [docs/cec-channel-switcher.md](docs/cec-channel-switcher.md).

```bash
./scripts/install-cec-channel.sh
```

**5. Reboot the Pi.** Channel 1 (photos) starts on its own.

**6. (Optional) Custom boot splash**  
Put a PNG in `splash/splash.png` (e.g. 1920×1080), then run `./scripts/change-splash.sh`. Reboot the Pi to see it. It shows from power-on until the first photo.

**7. (Optional) Home Assistant: thermostats and door on the weather page**  
Installs Home Assistant Container (Docker) with the SonoffLAN integration, tuned for the SD card (3 days of history):

```bash
./scripts/install-homeassistant.sh
```

Then open `http://<RASP_HOST>:8123`, create your account, add the **Sonoff** integration and log in with your eWeLink account. Create a long-lived access token (Profile → Security) and hand it to the weather page:

```bash
./scripts/install-tvbox.sh --ha-token <token>
```

Thermostats and temperature sensors appear automatically on the weather page; channel 3 (*Casa*) also shows door/window and humidity sensors. To choose exactly what channel 3 shows, give entities the label `tvbox` in Home Assistant (sensors, lights and switches work too).

**Now playing on Casa.** Channel 3 shows a card per speaker at the top: while it plays, a wide one with artwork, title and artist; otherwise a small "niente in riproduzione". Speakers come from Home Assistant (Google / Nest speakers through the *Google Cast* integration, Music Assistant players through *Music Assistant*), one card per speaker name, the playing source winning. What Home Assistant doesn't see is added with `--speaker`: anything serving `/api/now-playing` in the [ytm-cast-receiver](https://github.com/ffindog/ytm-cast-receiver) shape (`{"state", "track": {"title", "artist", "thumbnail"}}`), such as the music box's Bluetooth status:

```bash
./scripts/install-tvbox.sh --speaker "Kenwood Stereo=http://musicbox.local:8096"
```

**8. (Optional) Harden for unattended use**  
Persistent journal, Wi-Fi power-save off, network watchdog, fake-hwclock. Idempotent; see `--help` for flags:

```bash
./scripts/harden-tvbox.sh
```

## After installation

| What | Where |
|------|-------|
| **Photos** | The shared Google Photos album; changes reach the TV within ~30 min |
| **Album link on the Pi** | `~/.config/tvbox/gphotos-album` (change with `install-tvbox.sh -a <link>`) |
| **Pages** | `tvbox-web` on `127.0.0.1:8090` (Pi only, not exposed on the network) |
| **Home Assistant** | `http://<RASP_HOST>:8123` (config in `~/homeassistant`) |

## Everyday commands

`./tvbox` runs the common jobs from your computer (settings from `.env`):

```bash
./tvbox status            # health, services, Wi-Fi, open channels
./tvbox screen            # screenshot of the TV -> tvbox-screen.png
./tvbox channel 2         # show a channel; ./tvbox key ok|back|up|down|left|right
./tvbox logs cec -f       # logs: web, cec, ha, session
./tvbox restart tv        # or web, cec, ha; ./tvbox reboot
./tvbox deploy            # install the current repo on the Pi
./tvbox help
```

**Docs for end users:**
- **Adding photos:** [English](docs/adding-photos.md) · [Italiano](docs/come-aggiungere-foto.md)
- **How it works:** [English](docs/how-it-works.md) · [Italiano](docs/come-funziona.md)

## Credits and thanks

This setup uses and builds on the following projects:

- **[Open-Meteo](https://open-meteo.com/)** – free weather API (CC BY 4.0 data), no key needed.
- **[Home Assistant](https://www.home-assistant.io/)** and **[SonoffLAN](https://github.com/AlexxIT/SonoffLAN)** by AlexxIT – smart home hub and the eWeLink/Sonoff integration.
- **[ANSA](https://www.ansa.it/)**, **[Il Fatto Quotidiano](https://www.ilfattoquotidiano.it/)** – headlines from their public RSS feeds (titles only).
- **[labwc](https://labwc.github.io/)** – Wayland compositor used on the Pi for the kiosk session.
- **[TheDigitalPictureFrame.com](https://www.thedigitalpictureframe.com/)** – Guides and community around Pi-based digital picture frames.

Contributing: see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

This repository is licensed under the [MIT License](LICENSE). Third-party software and services (Chromium, labwc, Open-Meteo, etc.) is subject to their respective licenses.
