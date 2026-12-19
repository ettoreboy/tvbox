#!/usr/bin/env bash
# Install Home Assistant (Container: no OS, no Supervisor/add-ons) on the Raspberry Pi,
# plus the SonoffLAN integration so eWeLink / Sonoff Zigbee Bridge devices show up.
# Web UI: http://<RASP_HOST>:8123. SD-card friendly: 3 days of history, writes every 30 s.
# Run from your computer. Requires: sshpass (or use SSH keys and adapt). Idempotent.
set -e

show_help() {
  cat << 'HELP'
Usage:
  ./scripts/install-homeassistant.sh [OPTIONS] [HOST] [USER] [PASSWORD]
  Or use env: RASP_HOST, RASP_USER, RASP_PASS (or .env in the repo root)

Options:
  -h, --help    Show this help

After install: open http://<RASP_HOST>:8123, create your account, then
Settings > Devices & services > Add integration > "Sonoff" and log in with your eWeLink account.
HELP
}

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) show_help; exit 0 ;;
    *) break ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
[[ -f "$REPO_ROOT/.env" ]] && source "$REPO_ROOT/.env"

RASP_HOST="${RASP_HOST:-${1}}"
RASP_USER="${RASP_USER:-${2}}"
RASP_PASS="${RASP_PASS:-${3}}"
HA_DIR="/home/${RASP_USER}/homeassistant"
HA_IMAGE="ghcr.io/home-assistant/home-assistant:stable"

if [ -z "$RASP_HOST" ] || [ -z "$RASP_USER" ] || [ -z "$RASP_PASS" ]; then
  echo "Error: need HOST, USER, and PASSWORD (env or positional args)."
  echo ""; show_help; exit 1
fi

echo "=== Home Assistant install → ${RASP_USER}@${RASP_HOST} ==="

SSH_CTL="/tmp/ssh-tvbox-ha-${RASP_USER}@${RASP_HOST}-$$"
cleanup_ssh() { ssh -O exit -o ControlPath="$SSH_CTL" "${RASP_USER}@${RASP_HOST}" 2>/dev/null || true; }
trap cleanup_ssh EXIT
run_remote() {
  sshpass -p "$RASP_PASS" ssh -T -o StrictHostKeyChecking=accept-new -o ConnectTimeout=60 \
    -o ControlMaster=auto -o ControlPath="$SSH_CTL" -o ControlPersist=120 "${RASP_USER}@${RASP_HOST}" "$@"
}

echo ""
echo "1. Installing Docker..."
run_remote 'command -v docker >/dev/null || (sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker.io >/dev/null); sudo systemctl enable --now docker >/dev/null 2>&1; docker --version 2>/dev/null || sudo docker --version'

echo ""
echo "2. Config in ${HA_DIR} (kept if it already exists)..."
run_remote "mkdir -p ${HA_DIR}/custom_components && test -f ${HA_DIR}/configuration.yaml || cat > ${HA_DIR}/configuration.yaml << 'CFGEOF'
default_config:

homeassistant:
  name: Casa
  language: it
  country: IT
  time_zone: Europe/Rome
  unit_system: metric
  latitude: 46.61
  longitude: 11.16
  elevation: 316

# SD card: keep little history and batch writes (the Pi has had power cuts)
recorder:
  purge_keep_days: 3
  commit_interval: 30

logger:
  default: warning
CFGEOF"

echo ""
echo "3. SonoffLAN integration (eWeLink / Sonoff Zigbee Bridge), latest release..."
TAG=$(curl -fsSL https://api.github.com/repos/AlexxIT/SonoffLAN/releases/latest | sed -nE 's/.*"tag_name": *"([^"]+)".*/\1/p' | head -1)
[ -n "$TAG" ] || { echo "   Could not read SonoffLAN release from GitHub."; exit 1; }
run_remote "set -e; cd /tmp && rm -rf SonoffLAN-* sonoff.tgz && curl -fsSL -o sonoff.tgz https://github.com/AlexxIT/SonoffLAN/archive/refs/tags/${TAG}.tar.gz && tar xzf sonoff.tgz && rm -rf ${HA_DIR}/custom_components/sonoff && mv SonoffLAN-*/custom_components/sonoff ${HA_DIR}/custom_components/ && rm -rf SonoffLAN-* sonoff.tgz && echo '   SonoffLAN ${TAG}'"
# shortcut: SonoffLAN doesn't know the TP-WGZBA Zigbee wall thermostat (uiid 7050); it speaks the TRVZB
# params, so map it to that climate class. Drop once SonoffLAN supports 7050 upstream.
run_remote "grep -q 'DEVICES\\[7050\\]' ${HA_DIR}/custom_components/sonoff/core/devices.py || echo 'DEVICES[7050] = [XThermostatTRVZB, ZRSSI]  # tvbox: TP-WGZBA wall thermostat' >> ${HA_DIR}/custom_components/sonoff/core/devices.py"

echo ""
echo "4. Pulling and (re)starting the Home Assistant container..."
run_remote "set -e; sudo docker pull -q ${HA_IMAGE} >/dev/null; sudo docker rm -f homeassistant >/dev/null 2>&1 || true
sudo docker run -d --name homeassistant --restart=unless-stopped --network=host \
  -e TZ=Europe/Rome -v ${HA_DIR}:/config -v /run/dbus:/run/dbus:ro ${HA_IMAGE} >/dev/null
for i in \$(seq 1 60); do curl -fs -o /dev/null http://127.0.0.1:8123/manifest.json && break; sleep 5; done
curl -fs -o /dev/null http://127.0.0.1:8123/manifest.json && echo '   Home Assistant is up.' || { echo '   Not up yet; check: sudo docker logs homeassistant'; exit 1; }"

echo ""
echo "=== Done. Open http://${RASP_HOST}:8123 ==="
echo "    1. Create your account."
echo "    2. Settings > Devices & services > Add integration > Sonoff > log in with your eWeLink account."
echo "    3. For the TV weather page: Profile > Security > Long-lived access tokens > create one, then:"
echo "       ./scripts/install-tvbox.sh --ha-token <token>"
