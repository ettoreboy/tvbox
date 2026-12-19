# ./tvbox commands. Each cmd_<name> is one subcommand; help text lives in cmd_help.

cmd_help() {
  cat <<'EOF'
Usage: ./tvbox <command> [args]

  status               Pi health, services, Wi-Fi and open channels
  screen [FILE]        Screenshot of the TV (default: tvbox-screen.png)
  channel N            Show channel N (1 foto, 2 meteo, 3 casa, 4 notizie)
  key KEY              Press a remote key on the TV: left right up down ok back
  reload               Reload the page on screen
  logs [web|cec|ha|session] [-f]
                       Last log lines (default web); -f follows
  restart web|cec|ha|tv
                       Restart the page server, the remote listener, Home Assistant,
                       or the whole TV session (back to channel 1)
  reboot               Reboot the Pi
  deploy               Install the current repo on the Pi (install-tvbox + install-cec-channel)
  splash [IMAGE]       Set the boot splash (default: splash/splash.png), then reboot to see it
  ssh                  Shell on the Pi

Settings come from .env: RASP_HOST, RASP_USER, RASP_PASS.
EOF
}

cmd_status() {
  pi "$WL"'
echo "$(tr -d "\0" < /proc/device-tree/model) · up $(uptime -p | sed "s/^up //") · $(vcgencmd measure_temp | cut -d= -f2) · throttled $(vcgencmd get_throttled | cut -d= -f2)"
free -h | awk "/^Mem/ {print \"memory: \" \$7 \" free of \" \$2}"
df -h / | awk "NR==2 {print \"disk: \" \$4 \" free of \" \$2}"
echo "wifi: $(nmcli -t -f NAME,TYPE con show --active | sed -n "s/:802-11-wireless$//p") ($(awk "NR==3 {print int(\$4)}" /proc/net/wireless) dBm) · $(hostname -I | cut -d" " -f1)"
for s in lightdm cec-channel docker; do printf "%-14s %s\n" "$s" "$(systemctl is-active $s)"; done
printf "%-14s %s\n" tvbox-web "$(systemctl --user is-active tvbox-web)"
printf "%-14s %s\n" homeassistant "$(sudo docker inspect -f "{{.State.Status}}" homeassistant 2>/dev/null || echo none)"
echo "channels open: $(wlrctl toplevel list 2>/dev/null | sed "s/.*: //" | tr "\n" " ")"
f=$(systemctl --failed --no-legend --plain | cut -d" " -f1 | tr "\n" " "); echo "failed units: ${f:-none}"'
}

cmd_screen() {
  local out="${1:-tvbox-screen.png}"
  pi "$WL grim /tmp/tvbox-screen.png" && pi_get /tmp/tvbox-screen.png "$out" && echo "$out"
}

cmd_channel() {
  local n="${1:?usage: ./tvbox channel N}"
  [[ "$n" =~ ^[0-9]$ ]] || { echo "channel must be a digit"; return 1; }
  # Same as the remote's digit key: focus the window, or start it from channel-config.
  # shortcut: the remote listener still thinks the old channel is on, so its arrows go there until a channel key.
  pi "$WL"' id=$(sed -n "s/^'"$n"'=//p" '"$CFG"'); [ -n "$id" ] || { echo "no channel '"$n"'"; exit 1; }
wlrctl window focus "title:$id" 2>/dev/null && exit 0
start=$(sed -n "s/^'"$n"'_start=//p" '"$CFG"'); [ -n "$start" ] && setsid -f sh -c "$start" >/dev/null 2>&1 && echo "starting $id"'
}

cmd_key() {
  local k
  case "${1:-}" in
    left) k=Left ;; right) k=Right ;; up) k=Up ;; down) k=Down ;; ok) k=Return ;; back) k=Escape ;;
    *) echo "usage: ./tvbox key left|right|up|down|ok|back"; return 1 ;;
  esac
  pi "$WL wtype -k $k"
}

cmd_reload() { pi "$WL wtype -k F5"; }

cmd_logs() {
  local what=web follow="" n="-n 40" a
  for a in "$@"; do if [ "$a" = -f ]; then follow=-f; else what=$a; fi; done
  case "$what" in
    web) pi_tty "journalctl --user -u tvbox-web $n $follow --no-pager" ;;
    cec) pi_tty "journalctl -u cec-channel $n $follow --no-pager" ;;
    ha) pi_tty "sudo docker logs --tail 40 $follow homeassistant" ;;
    session) pi_tty "tail -n 40 $follow ~/.xsession-errors" ;;
    *) echo "usage: ./tvbox logs [web|cec|ha|session] [-f]"; return 1 ;;
  esac
}

cmd_restart() {
  case "${1:-}" in
    web) pi "systemctl --user restart tvbox-web && systemctl --user is-active tvbox-web" ;;
    cec) pi "sudo systemctl restart cec-channel && systemctl is-active cec-channel" ;;
    ha) pi "sudo docker restart homeassistant >/dev/null && echo restarted" ;;
    tv) pi "sudo systemctl restart lightdm && echo 'TV session restarting (channel 1)'" ;;
    *) echo "usage: ./tvbox restart web|cec|ha|tv"; return 1 ;;
  esac
}

cmd_reboot() { pi "sudo systemctl reboot" || true; echo "rebooting; back in about a minute (longer if the Wi-Fi is slow)"; }

cmd_deploy() { "$ROOT/scripts/install-tvbox.sh" && "$ROOT/scripts/install-cec-channel.sh"; }

cmd_splash() { "$ROOT/scripts/change-splash.sh" "$@"; }

cmd_ssh() { pi_tty; }
