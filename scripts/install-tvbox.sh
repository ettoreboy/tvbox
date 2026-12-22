#!/usr/bin/env bash
# Install the TV side of the box: labwc kiosk session with LightDM autologin, nightly apt
# updates, and two full-screen Chromium channels served by tvbox-web (127.0.0.1:8090):
#   channel 1 = Google Photos shared album slideshow (streamed, nothing stored on the Pi)
#   channel 2 = weather (Open-Meteo, no API key)
#   channel 3 = Casa: Home Assistant devices (thermostats, doors; or whatever has the label "tvbox")
#   channel 4 = Notizie: headlines from ANSA and Il Fatto Quotidiano (RSS)
# Run from your computer. Requires: sshpass (or use SSH keys and adapt). Idempotent.
set -e

show_help() {
  cat << 'HELP'
Usage:
  ./scripts/install-tvbox.sh [OPTIONS] [HOST] [USER] [PASSWORD]
  Or use env: RASP_HOST, RASP_USER, RASP_PASS (or .env in the repo root)

Options:
  -a, --album URL   Google Photos shared album link (Share > Create link). Kept if omitted.
      --lat N       Weather latitude  (default: 46.61, Lana)
      --lon N       Weather longitude (default: 11.16)
      --place NAME  Place name shown on the weather page (default: "Lana, Alto Adige")
      --ha-token T  Home Assistant long-lived token: thermostats and door on the weather page
      --speaker NAME=URL  A speaker Home Assistant doesn't see, for the Casa now-playing card
                    (anything serving /api/now-playing, e.g. "Kenwood Stereo=http://musicbox.local:8096").
                    Repeatable; replaces the saved list. Kept if omitted.
  -h, --help        Show this help

Examples:
  ./scripts/install-tvbox.sh -a https://photos.app.goo.gl/XXXXXXXX
  ./scripts/install-tvbox.sh --lat 45.46 --lon 9.19 --place Milano
HELP
}

ALBUM_URL=""
HA_TOKEN=""
SPEAKERS=()
LAT="46.61"
LON="11.16"
PLACE="Lana, Alto Adige"

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) show_help; exit 0 ;;
    -a|--album) ALBUM_URL="$2"; shift 2 ;;
    --lat) LAT="$2"; shift 2 ;;
    --lon) LON="$2"; shift 2 ;;
    --place) PLACE="$2"; shift 2 ;;
    --ha-token) HA_TOKEN="$2"; shift 2 ;;
    --speaker) SPEAKERS+=("$2"); shift 2 ;;
    *) break ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
[[ -f "$REPO_ROOT/.env" ]] && source "$REPO_ROOT/.env"

RASP_HOST="${RASP_HOST:-${1}}"
RASP_USER="${RASP_USER:-${2}}"
RASP_PASS="${RASP_PASS:-${3}}"
HOME_PI="/home/${RASP_USER}"
WEB_SRC="$REPO_ROOT/tvbox-web"
WEB_DIR="${HOME_PI}/.local/share/tvbox-web"
CFG="${HOME_PI}/.config/tvbox/channel-config"

if [ -z "$RASP_HOST" ] || [ -z "$RASP_USER" ] || [ -z "$RASP_PASS" ]; then
  echo "Error: need HOST, USER, and PASSWORD (env or positional args)."
  echo ""; show_help; exit 1
fi
case "$ALBUM_URL" in
  ""|https://photos.app.goo.gl/*|https://photos.google.com/share/*) ;;
  *) echo "Error: --album must be a Google Photos share link (https://photos.app.goo.gl/... or https://photos.google.com/share/...)."; exit 1 ;;
esac

echo "=== tvbox install → ${RASP_USER}@${RASP_HOST} (weather: ${PLACE}) ==="

SSH_CTL="/tmp/ssh-tvbox-${RASP_USER}@${RASP_HOST}-$$"
cleanup_ssh() { ssh -O exit -o ControlPath="$SSH_CTL" "${RASP_USER}@${RASP_HOST}" 2>/dev/null || true; }
trap cleanup_ssh EXIT
SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=60 -o ControlMaster=auto -o ControlPath="$SSH_CTL" -o ControlPersist=120)
run_remote() { sshpass -p "$RASP_PASS" ssh -T "${SSH_OPTS[@]}" "${RASP_USER}@${RASP_HOST}" "$@"; }
run_scp() { sshpass -p "$RASP_PASS" scp "${SSH_OPTS[@]}" "$@"; }

# shortcut: sshpass's first password login sometimes fails (server logs "Failed password" for the right one);
# retry it, later calls reuse this connection. Use SSH keys if it keeps failing.
for _ in 1 2 3; do PI_UID=$(run_remote "id -u" | tr -d '\r\n'); [ -n "$PI_UID" ] && break; sleep 3; done
[ -n "$PI_UID" ] || { echo "Error: SSH login to ${RASP_USER}@${RASP_HOST} failed. Check RASP_PASS and re-run."; exit 1; }
USER_ENV="export XDG_RUNTIME_DIR=/run/user/${PI_UID} WAYLAND_DISPLAY=wayland-0"

# Both channels: separate Chromium instances (own profile) so each has its own window.
# The page <title> (tvphotos / tvweather) is what the CEC switcher focuses.
# --force-dark-mode: a new window is dark grey, not white, until its page paints (the pages set their own colors).
CHROME="chromium --lang=it --ozone-platform=wayland --kiosk --no-first-run --noerrdialogs --disable-notifications --disable-features=Translate --password-store=basic --force-dark-mode --check-for-update-interval=31536000"
PLACE_Q=$(python3 -c 'import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1]))' "$PLACE")
CH1_CMD="${CHROME} --user-data-dir=${HOME_PI}/.config/tvbox/chromium-photos --app=http://127.0.0.1:8090/photos.html"
CH3_CMD="${CHROME} --user-data-dir=${HOME_PI}/.config/tvbox/chromium-casa --app=http://127.0.0.1:8090/casa.html"
CH4_CMD="${CHROME} --user-data-dir=${HOME_PI}/.config/tvbox/chromium-news --app=http://127.0.0.1:8090/news.html"
CH2_CMD="${CHROME} --user-data-dir=${HOME_PI}/.config/tvbox/chromium-weather \"--app=http://127.0.0.1:8090/weather.html?lat=${LAT}&lon=${LON}&place=${PLACE_Q}\""

echo ""
echo "1. Console autologin + user linger..."
run_remote 'sudo mkdir -p /etc/systemd/system/getty@tty1.service.d && echo "[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin '"${RASP_USER}"' --noclear %I 38400 linux" | sudo tee /etc/systemd/system/getty@tty1.service.d/autologin.conf >/dev/null && sudo systemctl enable getty@tty1 2>/dev/null; sudo loginctl enable-linger '"${RASP_USER}"

echo ""
echo "2. Installing packages (labwc, LightDM, Chromium, emoji font)..."
run_remote 'sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq xwayland labwc lightdm wlr-randr swaybg wtype chromium fonts-noto-color-emoji >/dev/null && echo "   ok"'

echo ""
echo "3. Nightly apt auto-updates (3:00 AM)..."
run_remote 'echo "# Nightly apt update and upgrade at 3:00 AM
SHELL=/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
# Empty package lists (power cut mid-update) make apt see no updates forever: drop them first.
0 3 * * * root find /var/lib/apt/lists -maxdepth 1 -name \"*_Packages\" -size 0 -delete; env DEBIAN_FRONTEND=noninteractive apt-get -qq update && DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::=--force-confold upgrade >> /var/log/apt-nightly.log 2>&1" | sudo tee /etc/cron.d/apt-nightly-upgrade > /dev/null && sudo chmod 644 /etc/cron.d/apt-nightly-upgrade'

echo ""
echo "4. Installing tvbox-web (photos + weather pages)..."
run_remote "mkdir -p ${WEB_DIR} ${HOME_PI}/.config/systemd/user ${HOME_PI}/.config/tvbox ${HOME_PI}/.config/labwc"
run_scp "$WEB_SRC/server.py" "$WEB_SRC/photos.html" "$WEB_SRC/weather.html" "$WEB_SRC/casa.html" "$WEB_SRC/news.html" "${RASP_USER}@${RASP_HOST}:${WEB_DIR}/"
run_scp "$WEB_SRC/tvbox-web.service" "${RASP_USER}@${RASP_HOST}:${HOME_PI}/.config/systemd/user/"
# The photos page shows the boot splash until its first photo (change-splash.sh updates the same file).
run_remote "ln -sf /usr/share/plymouth/themes/pix/splash.png ${WEB_DIR}/splash.png"
if [ -n "$ALBUM_URL" ]; then
  printf '%s\n' "$ALBUM_URL" | run_remote "cat > ${HOME_PI}/.config/tvbox/gphotos-album"
  echo "   Album link saved."
elif ! run_remote "test -s ${HOME_PI}/.config/tvbox/gphotos-album"; then
  echo "   WARNING: no album link yet. Re-run with -a <Google Photos share link>."
fi
if [ -n "$HA_TOKEN" ]; then
  printf '%s\n' "$HA_TOKEN" | run_remote "umask 077; cat > ${HOME_PI}/.config/tvbox/ha-token"
  echo "   Home Assistant token saved."
fi
if [ ${#SPEAKERS[@]} -gt 0 ]; then
  printf '%s\n' "${SPEAKERS[@]}" | run_remote "cat > ${HOME_PI}/.config/tvbox/speakers"
  echo "   Speakers saved: ${SPEAKERS[*]}"
fi
run_remote "${USER_ENV}; systemctl --user daemon-reload && systemctl --user enable tvbox-web.service >/dev/null 2>&1 && systemctl --user restart tvbox-web.service && sleep 1 && systemctl --user is-active tvbox-web.service"

echo ""
echo "5. Channels 1 (photos), 2 (weather), 3 (casa) and 4 (news) in ${CFG}..."
run_remote "touch ${CFG} && sed -i -E '/^([1234](_[a-z]+)?|rotate)=/d' ${CFG}"
# Start only if not already running: a key pressed while the window is still loading must not open a second one.
running() { echo "pgrep -f '^/usr/lib/chromium/chromium .*chromium-$1' >/dev/null ||"; }
printf '%s\n' "1=tvphotos" "1_start=$(running photos) ${CH1_CMD}" "1_left=wtype -k Left" "1_right=wtype -k Right" \
  "2=tvweather" "2_start=$(running weather) ${CH2_CMD}" \
  "3=tvcasa" "3_start=$(running casa) ${CH3_CMD}" \
  "4=tvnews" "4_start=$(running news) ${CH4_CMD}" \
  "4_up=wtype -k Up" "4_down=wtype -k Down" "4_select=wtype -k Return" "4_back=wtype -k Escape" \
  "rotate=60" | run_remote "cat >> ${CFG}"  # next channel every 60 s; a remote key pauses it for 5 min

echo ""
echo "6. labwc session: window rules + autostart (splash image, then channel 1)..."
# The boot splash image stays as the background until Chromium paints, so the stock desktop never shows.
# wtype presses the HideCursor keybind below: no mouse on a TV box, so labwc's pointer never comes back.
printf '%s\n' "wtype -M logo -M alt -k h -m alt -m logo &" "swaybg -i /usr/share/plymouth/themes/pix/splash.png -m center -c 000000 &" "${CH1_CMD} &" | run_remote "cat > ${HOME_PI}/.config/labwc/autostart"
# Raspberry Pi OS's labwc-pi wrapper sets this; plain labwc (step 7) needs it from the environment file.
run_remote "grep -qs '^WLR_DRM_FORCE_LIBLIFTOFF=' ${HOME_PI}/.config/labwc/environment || echo 'WLR_DRM_FORCE_LIBLIFTOFF=1' >> ${HOME_PI}/.config/labwc/environment"
run_remote "cat > ${HOME_PI}/.config/labwc/rc.xml << 'RCEOF'
<labwc_config>
<keyboard>
    <keybind key=\"W-A-h\"><action name=\"HideCursor\"/></keybind>
</keyboard>
<windowRules>
    <windowRule identifier=\"*\" serverDecoration=\"no\" />
    <windowRule identifier=\"*\">
      <action name=\"Maximize\" direction=\"both\"/>
    </windowRule>
</windowRules>
</labwc_config>
RCEOF"

echo ""
echo "7. LightDM autologin into plain labwc, after the network is online..."
# Plain labwc (not the desktop's labwc -m) runs only our autostart: no desktop, panel or keyring.
# lightdm.conf (raspi-config) overrides conf.d, so set the session there too.
run_remote 'sudo mkdir -p /etc/lightdm/lightdm.conf.d && echo "[Seat:*]
autologin-user='"${RASP_USER}"'
autologin-session=labwc" | sudo tee /etc/lightdm/lightdm.conf.d/90-autologin.conf > /dev/null && sudo sed -i -E "s/^(autologin-session|user-session)=.*/\1=labwc/" /etc/lightdm/lightdm.conf'
# Boot order: the splash stays until LightDM starts, so it covers the Wi-Fi wait (nm-online gives up after 60 s).
run_remote 'sudo mkdir -p /etc/systemd/system/lightdm.service.d && printf "[Unit]\nWants=network-online.target\nAfter=network-online.target\n" | sudo tee /etc/systemd/system/lightdm.service.d/tvbox-boot-order.conf > /dev/null && sudo systemctl daemon-reload'

echo ""
echo "8. Restarting CEC switcher (if installed)..."
run_remote "sudo systemctl restart cec-channel.service 2>/dev/null && echo '   restarted.' || echo '   not installed (optional: ./scripts/install-cec-channel.sh)'"

echo ""
echo "=== Done. Reboot the Pi (sudo reboot) to start channel 1. ==="
echo "    Add photos: Google Photos album shared via the link above. Remote: 1 = photos, 2 = weather, 3 = casa, 4 = news."
