# Shared helpers for ./tvbox: settings from .env and running commands on the Pi over SSH.

[ -f "$ROOT/.env" ] && { set -a; . "$ROOT/.env"; set +a; }
: "${RASP_HOST:?set RASP_HOST in .env}" "${RASP_USER:?set RASP_USER in .env}" "${RASP_PASS:?set RASP_PASS in .env}"
command -v sshpass >/dev/null || { echo "sshpass is missing (macOS: brew install hudochenkov/sshpass/sshpass)"; exit 1; }
export SSHPASS="$RASP_PASS" # read by sshpass -e, never put on a command line

SSH_CTL="${TMPDIR:-/tmp}/tvbox-ssh-%r@%h"
SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 -o LogLevel=ERROR
  -o ControlMaster=auto -o "ControlPath=$SSH_CTL" -o ControlPersist=60)
# Wayland session of the Pi user, for wlrctl / wtype / grim
WL='export XDG_RUNTIME_DIR=/run/user/$(id -u) WAYLAND_DISPLAY=wayland-0;'
CFG='~/.config/tvbox/channel-config'

# Run a command on the Pi. shortcut: the Pi sometimes rejects the right password on a fresh login
# (sshpass exit 5, ssh 255); retry, later calls reuse the open connection. SSH keys would avoid it.
pi() {
  local rc
  for _ in 1 2 3; do
    sshpass -e ssh "${SSH_OPTS[@]}" "$RASP_USER@$RASP_HOST" "$@" && return 0
    rc=$?; [ $rc -eq 5 ] || [ $rc -eq 255 ] || return $rc
    sleep 3
  done
  echo "tvbox: cannot log in to $RASP_USER@$RASP_HOST" >&2; return $rc
}

# Interactive (needs a terminal: ssh shell, logs -f)
pi_tty() { pi -t "$@"; }

# Copy a file from the Pi: pi_get REMOTE LOCAL
pi_get() { sshpass -e scp -q "${SSH_OPTS[@]}" "$RASP_USER@$RASP_HOST:$1" "$2"; }
