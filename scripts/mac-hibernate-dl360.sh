#!/usr/bin/env bash
# Hibernate rocky-dl360 from this Mac, or wake it with a magic packet.
# The hop is Tailscale np104-tplink-ts, then the 192.168.0.0/24 LAN.
# No password is stored in this file. sudo on the DL360 uses SSHPASS from
# ../.ssh-env when that file exists; otherwise the enable command prompts.
#
# The host stays hibernated until stop sends a magic packet to ens1f2, or
# until its own 08:30 HKT clock alarm. Both are re-armed on the way down.
#
# Usage: mac-hibernate-dl360.sh {enable|stop|status}
set -euo pipefail

JUMP="${JUMP:-np104-tplink-ts}"
DL360="${DL360:-192.168.0.186}"
DL360_USER="${DL360_USER:-catc}"
MAC="${MAC:-8c:84:74:0d:de:2a}"
WOL_IF="${WOL_IF:-enp4s0}"

load_sudo_password() {
  if [[ -n "${SSHPASS:-}" ]]; then
    return 0
  fi
  local env_file
  env_file="${ENV_FILE:-$(cd "$(dirname "$0")/.." && pwd)/.ssh-env}"
  if [[ -f "$env_file" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "$env_file"
    set +a
  fi
}

ssh_jump() {
  ssh -T -o BatchMode=yes -o ConnectTimeout=12 "$JUMP" "$@"
}

host_answers() {
  ssh_jump "ping -c 1 -W 2 ${DL360} >/dev/null 2>&1"
}

status_cmd() {
  if host_answers; then
    echo "awake ${DL360_USER}@${DL360}"
    return 0
  fi
  echo "not answering ${DL360} (hibernated or unreachable from ${JUMP})"
  return 1
}

dl360_sudo() {
  local script="$1"
  load_sudo_password
  if [[ -n "${SSHPASS:-}" ]]; then
    {
      printf '%s\n' "$SSHPASS"
      printf '%s\n' "$script"
    } | ssh -T -o BatchMode=yes -o ConnectTimeout=20 -o ProxyJump="$JUMP" \
      "${DL360_USER}@${DL360}" 'sudo -S -p "" bash -s'
    return
  fi
  printf '%s\n' "$script" | ssh -tt -o ConnectTimeout=20 -o ProxyJump="$JUMP" \
    "${DL360_USER}@${DL360}" 'sudo bash -s'
}

enable_cmd() {
  if ! host_answers; then
    echo "not answering ${DL360}; hibernate was not started" >&2
    echo "wake it with: $0 stop" >&2
    return 1
  fi
  dl360_sudo "$(cat <<'EOS'
set -euo pipefail
mem_used_kb=$(awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} END {print t-a}' /proc/meminfo)
swap_free_kb=$(awk '/^SwapFree:/ {print $2}' /proc/meminfo)
echo "mem_used_mib=$((mem_used_kb / 1024)) swap_free_mib=$((swap_free_kb / 1024))"
if (( swap_free_kb < mem_used_kb )); then
  echo "hibernate refused: free swap is smaller than used memory" >&2
  exit 1
fi
systemctl reset-failed dl360-hibernate.service 2>/dev/null || true
systemctl stop dl360-hibernate.timer 2>/dev/null || true
systemd-run --on-active=5s --unit=dl360-hibernate /usr/bin/systemctl hibernate --ignore-inhibitors
echo "hibernate scheduled in 5s"
EOS
)"
  cat <<EOF
${DL360} leaves the LAN in about 5 seconds.
It stays hibernated until a magic packet to ${MAC}, or the 08:30 HKT alarm.
The image restore takes a few minutes. Wake it with: $0 stop
EOF
}

stop_cmd() {
  ssh -T -o BatchMode=yes -o ConnectTimeout=12 "$JUMP" \
    bash -s -- "$MAC" "$WOL_IF" <<'EOS'
set -euo pipefail
mac="$1"
iface="$2"
wakeonlan -i 192.168.0.255 "$mac"
wakeonlan -i 255.255.255.255 "$mac"
if sudo -n python3 - "$mac" "$iface" <<'PY'
import fcntl, socket, struct, sys, time
mac = bytes.fromhex(sys.argv[1].replace(":", ""))
iface = sys.argv[2]
magic = b"\xff" * 6 + mac * 16
info = fcntl.ioctl(
    socket.socket(socket.AF_INET, socket.SOCK_DGRAM).fileno(),
    0x8927,
    struct.pack("256s", iface.encode()),
)
src = info[18:24]
raw = socket.socket(socket.AF_PACKET, socket.SOCK_RAW)
raw.bind((iface, 0))
eth = struct.pack("!H", 0x0842)
for _ in range(3):
    for dst in (b"\xff" * 6, mac):
        raw.send(dst + src + eth + magic)
    time.sleep(0.2)
print("raw_sent", iface)
PY
then
  :
else
  echo "raw Ethernet frame skipped; UDP magic packet was sent" >&2
fi
EOS
  echo "magic packet sent to ${MAC} via ${JUMP}"
  echo "after hibernate, the host answers again once the image is restored"
}

usage() {
  echo "usage: $0 {enable|stop|status}" >&2
  return 2
}

case "${1:-}" in
  enable|hibernate) enable_cmd ;;
  stop|wake) stop_cmd ;;
  status) status_cmd ;;
  *) usage ;;
esac
