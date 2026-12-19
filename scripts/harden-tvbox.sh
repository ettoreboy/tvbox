#!/usr/bin/env bash
# Harden TV Box Raspberry Pi for unattended operation.
# Idempotent: safe to re-run.
#
# Applies:
#   - Persistent journal (30 days / 200 MB cap)
#   - Disable Wi-Fi power save (brcmfmac drop-fix)
#   - Optional band lock on Wi-Fi profile (default: no lock; -b bg = 2.4GHz only)
#   - Disable IPv6 on wlan0 (skip DHCPv6 timeouts)
#   - NetworkManager auto-restart drop-in
#   - Network watchdog (auto reconnect / reboot if dead)
#   - fake-hwclock (saner clock at boot, no RTC)
#   - Diag tools: iw, rfkill, wireless-tools, wtmpdb
#   - Wi-Fi country (regulatory domain)
#   - FileBrowser: update to latest + lock all users' scope to /Pictures
set -e

show_help() {
  cat << 'HELP'
Usage:
  ./scripts/harden-tvbox.sh [OPTIONS] [HOST] [USER] [PASSWORD]
  Or use env: RASP_HOST, RASP_USER, RASP_PASS

Options:
  -h, --help                Show this help
  -c, --country CODE        Wi-Fi regulatory country (default: IT)
  -p, --profile NAME        NetworkManager Wi-Fi profile to harden (default: auto-detect active wifi)
  -b, --band BAND           Wi-Fi band lock: bg = 2.4GHz, a = 5GHz, "" = no lock (default: "" no lock)
      --no-ipv6-off         Keep IPv6 enabled on wlan0
      --no-watchdog         Skip installing network watchdog
      --reboot-after-min N  Watchdog reboots if net dead this many minutes (default: 30, 0 disables)
      --no-fb               Skip FileBrowser update + scope lock
      --fb-scope PATH       FileBrowser scope, relative to fb root (default: /Pictures)

Examples:
  ./scripts/harden-tvbox.sh
  ./scripts/harden-tvbox.sh -c DE -b "" --reboot-after-min 60
HELP
}

WIFI_COUNTRY="IT"
WIFI_PROFILE=""
WIFI_BAND=""
DISABLE_IPV6=1
INSTALL_WATCHDOG=1
REBOOT_AFTER_MIN=30
UPDATE_FB=1
FB_SCOPE="/Pictures"

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) show_help; exit 0 ;;
    -c|--country) WIFI_COUNTRY="$2"; shift 2 ;;
    -p|--profile) WIFI_PROFILE="$2"; shift 2 ;;
    -b|--band) WIFI_BAND="$2"; shift 2 ;;
    --no-ipv6-off) DISABLE_IPV6=0; shift ;;
    --no-watchdog) INSTALL_WATCHDOG=0; shift ;;
    --reboot-after-min) REBOOT_AFTER_MIN="$2"; shift 2 ;;
    --no-fb) UPDATE_FB=0; shift ;;
    --fb-scope) FB_SCOPE="$2"; shift 2 ;;
    *) break ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
[[ -f "$REPO_ROOT/.env" ]] && source "$REPO_ROOT/.env"

RASP_HOST="${RASP_HOST:-${1}}"
RASP_USER="${RASP_USER:-${2}}"
RASP_PASS="${RASP_PASS:-${3}}"

if [ -z "$RASP_HOST" ] || [ -z "$RASP_USER" ] || [ -z "$RASP_PASS" ]; then
  echo "Error: need HOST, USER, and PASSWORD (env or positional args)."
  echo ""; show_help; exit 1
fi

echo "=== Hardening tvbox → ${RASP_USER}@${RASP_HOST} ==="
echo "  country=${WIFI_COUNTRY}  band=${WIFI_BAND:-none}  ipv6_off=${DISABLE_IPV6}  watchdog=${INSTALL_WATCHDOG}  reboot_after_min=${REBOOT_AFTER_MIN}  fb=${UPDATE_FB} fb_scope=${FB_SCOPE}"

SSH_CTL="/tmp/ssh-harden-${RASP_USER}@${RASP_HOST}-$$"
cleanup_ssh() { ssh -O exit -o ControlPath="$SSH_CTL" "${RASP_USER}@${RASP_HOST}" 2>/dev/null || true; }
trap cleanup_ssh EXIT

run_remote() {
  sshpass -p "$RASP_PASS" ssh -T -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 \
    -o ControlMaster=auto -o ControlPath="$SSH_CTL" -o ControlPersist=120 \
    "${RASP_USER}@${RASP_HOST}" "$@"
}

echo ""
echo "1. Checking Pi is online..."
if ! run_remote 'true' 2>/dev/null; then
  echo "Error: Pi unreachable at ${RASP_USER}@${RASP_HOST}."
  exit 1
fi
echo "   Pi reachable."

echo ""
echo "2. Installing diag tools and fake-hwclock..."
run_remote 'sudo DEBIAN_FRONTEND=noninteractive apt-get update -y && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y iw rfkill wireless-tools wtmpdb fake-hwclock' || true
run_remote 'if command -v fake-hwclock >/dev/null 2>&1; then sudo fake-hwclock save && echo "   fake-hwclock saved: $(cat /etc/fake-hwclock.data)"; else echo "   fake-hwclock not installed; skipped."; fi'

echo ""
echo "3. Setting Wi-Fi country (${WIFI_COUNTRY})..."
run_remote "sudo raspi-config nonint do_wifi_country ${WIFI_COUNTRY} 2>/dev/null && echo '   country set to ${WIFI_COUNTRY}.' || echo '   raspi-config nonint not available; skipping.'"

echo ""
echo "4. Enabling persistent journal (30 days / 200 MB cap)..."
run_remote 'sudo mkdir -p /var/log/journal && sudo systemd-tmpfiles --create --prefix /var/log/journal'
run_remote 'sudo install -d -m 0755 /etc/systemd/journald.conf.d'
run_remote 'sudo tee /etc/systemd/journald.conf.d/tvbox-persistent.conf > /dev/null << EOF
[Journal]
Storage=persistent
SystemMaxUse=200M
MaxRetentionSec=30day
ForwardToSyslog=no
EOF'
run_remote 'sudo systemctl restart systemd-journald && echo "   journal storage=persistent, retention 30d."'

echo ""
echo "5. Detecting active Wi-Fi profile..."
if [ -z "$WIFI_PROFILE" ]; then
  WIFI_PROFILE="$(run_remote "nmcli -t -f NAME,TYPE con show --active | awk -F: '\$2==\"802-11-wireless\"{print \$1; exit}'" | tr -d '\r\n')"
fi
if [ -z "$WIFI_PROFILE" ]; then
  echo "   No active Wi-Fi profile found; skipping Wi-Fi profile mods."
else
  echo "   Profile: ${WIFI_PROFILE}"
  echo ""
  echo "6. Disabling Wi-Fi power save on profile '${WIFI_PROFILE}' (2 = disable)..."
  run_remote "sudo nmcli con mod '${WIFI_PROFILE}' 802-11-wireless.powersave 2 && echo '   powersave=disable set on profile.'"

  if [ -n "$WIFI_BAND" ]; then
    echo ""
    echo "7. Locking profile '${WIFI_PROFILE}' to band '${WIFI_BAND}' (bg=2.4GHz, a=5GHz)..."
    run_remote "sudo nmcli con mod '${WIFI_PROFILE}' 802-11-wireless.band ${WIFI_BAND} && echo '   band locked to ${WIFI_BAND}.'"
  else
    echo ""
    echo "7. Skipping band lock (none requested)."
    run_remote "sudo nmcli con mod '${WIFI_PROFILE}' 802-11-wireless.band '' 2>/dev/null || true"
  fi

  if [ "$DISABLE_IPV6" = "1" ]; then
    echo ""
    echo "8. Disabling IPv6 on profile '${WIFI_PROFILE}' (skip DHCPv6 stalls)..."
    run_remote "sudo nmcli con mod '${WIFI_PROFILE}' ipv6.method disabled && echo '   ipv6 disabled on profile.'"
  else
    echo ""
    echo "8. Skipping IPv6 disable (flag set)."
  fi

  echo ""
  echo "   Re-activating profile to apply changes..."
  run_remote "sudo nmcli con down '${WIFI_PROFILE}' 2>/dev/null; sleep 1; sudo nmcli con up '${WIFI_PROFILE}' 2>&1 | tail -1"
fi

echo ""
echo "9. Belt-and-braces: kernel-level power-save off via udev (in case NM ignores)..."
run_remote 'sudo install -d -m 0755 /etc/udev/rules.d && sudo tee /etc/udev/rules.d/70-wifi-powersave-off.rules > /dev/null << EOF
ACTION=="add", SUBSYSTEM=="net", KERNEL=="wlan*", RUN+="/usr/sbin/iw dev %k set power_save off"
EOF
sudo udevadm control --reload-rules && sudo iw dev wlan0 set power_save off 2>/dev/null || true
echo "   udev rule installed; live state: $(iw wlan0 get power_save 2>/dev/null || echo iw_missing)"'

echo ""
echo "10. NetworkManager auto-restart drop-in (Restart=always)..."
run_remote 'sudo install -d -m 0755 /etc/systemd/system/NetworkManager.service.d && sudo tee /etc/systemd/system/NetworkManager.service.d/restart.conf > /dev/null << EOF
[Service]
Restart=always
RestartSec=5s
EOF
sudo systemctl daemon-reload
echo "   drop-in installed."'

if [ "$INSTALL_WATCHDOG" = "1" ]; then
  echo ""
  echo "11. Installing network watchdog (auto-reconnect, last-resort reboot)..."
  run_remote 'sudo tee /usr/local/sbin/tvbox-netwatchdog.sh > /dev/null << '"'"'WATCHDOG'"'"'
#!/usr/bin/env bash
# tvbox network watchdog. Pings gateway, escalates on persistent failure.
set -u
CONF=/etc/default/tvbox-netwatchdog
[ -r "$CONF" ] && . "$CONF"
PING_INTERVAL_SEC="${PING_INTERVAL_SEC:-30}"
RECONNECT_AFTER_FAILS="${RECONNECT_AFTER_FAILS:-3}"
RESTART_NM_AFTER_FAILS="${RESTART_NM_AFTER_FAILS:-10}"
REBOOT_AFTER_FAILS="${REBOOT_AFTER_FAILS:-60}"
STARTUP_GRACE_SEC="${STARTUP_GRACE_SEC:-120}"
log() { echo "$(date -Iseconds) $*"; }
gateway() { ip route show default 2>/dev/null | awk "/^default/ {print \$3; exit}"; }
active_wifi() { nmcli -t -f NAME,TYPE con show --active 2>/dev/null | awk -F: "\$2==\"802-11-wireless\"{print \$1; exit}"; }
log "watchdog start (interval=${PING_INTERVAL_SEC}s reconnect=${RECONNECT_AFTER_FAILS} restartNM=${RESTART_NM_AFTER_FAILS} reboot=${REBOOT_AFTER_FAILS})"
sleep "$STARTUP_GRACE_SEC"
fails=0
while :; do
  gw="$(gateway)"
  if [ -n "$gw" ] && ping -c 1 -W 2 -n "$gw" >/dev/null 2>&1; then
    if [ "$fails" -gt 0 ]; then log "recovered after $fails failures (gw=$gw)"; fi
    fails=0
  else
    fails=$((fails + 1))
    log "ping fail #$fails (gw=${gw:-none})"
    if [ "$fails" -eq "$RECONNECT_AFTER_FAILS" ]; then
      prof="$(active_wifi)"
      if [ -z "$prof" ]; then prof="$(nmcli -t -f NAME,TYPE con show 2>/dev/null | awk -F: "\$2==\"802-11-wireless\"{print \$1; exit}")"; fi
      if [ -n "$prof" ]; then
        log "escalation: nmcli con down/up $prof"
        nmcli con down "$prof" >/dev/null 2>&1 || true
        sleep 2
        nmcli con up "$prof" >/dev/null 2>&1 || true
      fi
    elif [ "$fails" -eq "$RESTART_NM_AFTER_FAILS" ]; then
      log "escalation: systemctl restart NetworkManager"
      systemctl restart NetworkManager || true
    elif [ "$REBOOT_AFTER_FAILS" -gt 0 ] && [ "$fails" -ge "$REBOOT_AFTER_FAILS" ]; then
      log "escalation: rebooting after $fails consecutive failures"
      /sbin/reboot
      exit 0
    fi
  fi
  sleep "$PING_INTERVAL_SEC"
done
WATCHDOG
sudo chmod +x /usr/local/sbin/tvbox-netwatchdog.sh'

  # Default config (only write if missing — preserve user edits on re-runs)
  REBOOT_FAILS=$(( REBOOT_AFTER_MIN * 60 / 30 ))   # 30s interval
  run_remote "[ -f /etc/default/tvbox-netwatchdog ] || sudo tee /etc/default/tvbox-netwatchdog > /dev/null << EOF
# tvbox network watchdog tuning. Reload with: sudo systemctl restart tvbox-netwatchdog
PING_INTERVAL_SEC=30
RECONNECT_AFTER_FAILS=3
RESTART_NM_AFTER_FAILS=10
# 0 = never reboot. Default ${REBOOT_AFTER_MIN} min == ${REBOOT_FAILS} failures at 30s interval.
REBOOT_AFTER_FAILS=${REBOOT_FAILS}
STARTUP_GRACE_SEC=120
EOF"

  run_remote 'sudo tee /etc/systemd/system/tvbox-netwatchdog.service > /dev/null << EOF
[Unit]
Description=tvbox network watchdog
After=NetworkManager.service
Wants=NetworkManager.service

[Service]
Type=simple
ExecStart=/usr/local/sbin/tvbox-netwatchdog.sh
Restart=always
RestartSec=10
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload && sudo systemctl enable --now tvbox-netwatchdog.service
sudo systemctl is-active tvbox-netwatchdog.service && echo "   watchdog active." || echo "   watchdog NOT active; check: journalctl -u tvbox-netwatchdog -n 30"'
else
  echo ""
  echo "11. Skipping network watchdog (flag set)."
fi

if [ "$UPDATE_FB" = "1" ]; then
  echo ""
  echo "12. FileBrowser: update to latest + lock scope to '${FB_SCOPE}'..."
  HOME_PI="/home/${RASP_USER}"
  FB_DB="${HOME_PI}/.config/filebrowser/filebrowser.db"
  run_remote "
    set -e
    if ! command -v filebrowser >/dev/null 2>&1; then
      echo '   filebrowser not installed; skipping (run install-filebrowser.sh first).'
      exit 0
    fi
    before=\$(filebrowser version 2>/dev/null | awk '{print \$3}' | cut -d/ -f1)
    latest=\$(curl -fsSL https://api.github.com/repos/filebrowser/filebrowser/releases/latest 2>/dev/null | grep -m1 tag_name | sed -E 's/.*\"(v[0-9.]+)\".*/\1/')
    echo \"   current=\${before:-unknown}  latest=\${latest:-?}\"
    # stop fb (user systemd unit if present; ignore if not)
    if systemctl --user is-active filebrowser >/dev/null 2>&1; then
      systemctl --user stop filebrowser
      stopped=user
    elif sudo systemctl is-active filebrowser >/dev/null 2>&1; then
      sudo systemctl stop filebrowser
      stopped=system
    else
      stopped=none
    fi
    if [ -n \"\$latest\" ] && [ \"v\${before#v}\" != \"\$latest\" ]; then
      echo '   updating binary...'
      curl -fsSL https://raw.githubusercontent.com/filebrowser/get/master/get.sh | sudo bash
    else
      echo '   binary up to date.'
    fi
    # lock all users' scope (DB must be unlocked = service stopped)
    if [ -f \"$FB_DB\" ]; then
      for uid in \$(filebrowser users ls -d \"$FB_DB\" 2>/dev/null | tail -n +2 | awk '{print \$1}'); do
        echo \"   scope user id=\$uid -> ${FB_SCOPE}\"
        filebrowser users update \"\$uid\" --scope '${FB_SCOPE}' -d \"$FB_DB\" >/dev/null
      done
    else
      echo \"   FB DB not found at $FB_DB; skipping scope lock.\"
    fi
    # restart whichever unit was running
    case \"\$stopped\" in
      user)   systemctl --user start filebrowser ;;
      system) sudo systemctl start filebrowser ;;
      none)   echo '   no fb service unit; start manually.' ;;
    esac
    sleep 2
    after=\$(filebrowser version 2>/dev/null | awk '{print \$3}')
    echo \"   now: \$after\"
  "
else
  echo ""
  echo "12. Skipping FileBrowser update (flag set)."
fi

echo ""
echo "13. Verifying..."
run_remote 'echo "--- journal storage ---"; journalctl --disk-usage; echo
echo "--- NM profile state ---"; nmcli -f NAME,DEVICE,STATE,TYPE con show --active
echo "--- powersave ---"; /usr/sbin/iw wlan0 get power_save 2>&1
echo "--- wifi country ---"; sudo iw reg get | head -2
echo "--- watchdog ---"; systemctl is-active tvbox-netwatchdog.service 2>&1; systemctl is-active NetworkManager.service'

echo ""
echo "=== Done. ==="
echo "Logs:  ssh ${RASP_USER}@${RASP_HOST} 'journalctl -u tvbox-netwatchdog -f'"
echo "Tune:  ssh ${RASP_USER}@${RASP_HOST} 'sudo nano /etc/default/tvbox-netwatchdog'"
echo "Reboot recommended once to confirm wifi profile applies cleanly:  ssh ${RASP_USER}@${RASP_HOST} 'sudo reboot'"
