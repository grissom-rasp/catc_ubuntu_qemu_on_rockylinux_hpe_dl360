#!/usr/bin/env bash
# Open local HTTPS forwards on this Mac to the DL360 Cockpit UI and the
# Catalyst Center guest, hopping Tailscale to np104-tplink (same LAN as the
# DL360). No passwords live in this file.
#
#   https://127.0.0.1:19090/   Cockpit on rocky-dl360 (192.168.0.186:9090)
#   https://127.0.0.1:19004/   CatC installer (guest :9004)
#   https://127.0.0.1:1443/    CatC UI (guest :443)
#
# CATC_IP overrides the guest address. Last address that answered was
# 192.168.0.105 (2026-11-11). On 2026-11-23 the catc-va domain was running
# but its NIC had not yet obtained a lease; .105 is the forward target
# until a new address is known.
#
# Usage: mac-tunnel-cockpit-catc.sh {start|stop|status}
set -euo pipefail

JUMP="${JUMP:-np104-tplink-ts}"
DL360="${DL360:-192.168.0.186}"
DL360_USER="${DL360_USER:-catc}"
CATC_IP="${CATC_IP:-192.168.0.105}"
PIDFILE="${PIDFILE:-/tmp/mac-tunnel-cockpit-catc.pid}"
LOGFILE="${LOGFILE:-/tmp/mac-tunnel-cockpit-catc.log}"

LOCAL_COCKPIT=19090
LOCAL_INSTALL=19004
LOCAL_UI=1443

ssh_common=(
  -N
  -o ExitOnForwardFailure=yes
  -o ServerAliveInterval=60
  -o ServerAliveCountMax=3
  -o ControlMaster=no
  -o ControlPath=none
)

print_urls() {
  cat <<EOF
Cockpit:       https://127.0.0.1:${LOCAL_COCKPIT}/
CatC installer: https://127.0.0.1:${LOCAL_INSTALL}/install
CatC UI:       https://127.0.0.1:${LOCAL_UI}/
Guest address: ${CATC_IP}
EOF
}

tunnel_pid() {
  if [[ -f "$PIDFILE" ]]; then
    local pid
    pid="$(cat "$PIDFILE" 2>/dev/null || true)"
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      echo "$pid"
      return 0
    fi
  fi
  return 1
}

status_cmd() {
  local pid
  if pid="$(tunnel_pid)"; then
    echo "running pid ${pid}"
    print_urls
    return 0
  fi
  echo "stopped"
  return 1
}

forward_marker() {
  if [[ "$1" == "lan" ]]; then
    echo "127.0.0.1:${LOCAL_COCKPIT}:${DL360}:9090"
  else
    echo "127.0.0.1:${LOCAL_COCKPIT}:127.0.0.1:9090"
  fi
}

start_ssh() {
  local mode="$1"
  # -f daemonizes after the forwards are up, so the pid outlives this script.
  if [[ "$mode" == "lan" ]]; then
    # np104 is on 192.168.0.0/24 and originates the LAN connections.
    ssh -f "${ssh_common[@]}" \
      -L "127.0.0.1:${LOCAL_COCKPIT}:${DL360}:9090" \
      -L "127.0.0.1:${LOCAL_INSTALL}:${CATC_IP}:9004" \
      -L "127.0.0.1:${LOCAL_UI}:${CATC_IP}:443" \
      "$JUMP" >>"$LOGFILE" 2>&1
  else
    # Land on the DL360. Cockpit is local there; the guest is reached from br0.
    ssh -f "${ssh_common[@]}" \
      -o ProxyJump="$JUMP" \
      -L "127.0.0.1:${LOCAL_COCKPIT}:127.0.0.1:9090" \
      -L "127.0.0.1:${LOCAL_INSTALL}:${CATC_IP}:9004" \
      -L "127.0.0.1:${LOCAL_UI}:${CATC_IP}:443" \
      "${DL360_USER}@${DL360}" >>"$LOGFILE" 2>&1
  fi
}

record_pid() {
  local pid="$1"
  echo "$pid" >"$PIDFILE"
  echo "started pid ${pid} (${2})"
  print_urls
}

start_cmd() {
  local pid
  if pid="$(tunnel_pid)"; then
    echo "already running pid ${pid}"
    print_urls
    return 0
  fi
  rm -f "$PIDFILE"
  : >"$LOGFILE"

  if start_ssh lan; then
    sleep 0.4
    pid="$(pgrep -nf "$(forward_marker lan)" || true)"
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      record_pid "$pid" "via ${JUMP}"
      return 0
    fi
  fi

  echo "LAN forwards via ${JUMP} did not stay up; trying ProxyJump to ${DL360_USER}@${DL360}" >&2
  if start_ssh dl360; then
    sleep 0.4
    pid="$(pgrep -nf "$(forward_marker dl360)" || true)"
    if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
      record_pid "$pid" "ProxyJump ${JUMP} to ${DL360}"
      return 0
    fi
  fi

  echo "tunnel failed; see ${LOGFILE}" >&2
  return 1
}

stop_cmd() {
  local pid
  if pid="$(tunnel_pid)"; then
    kill "$pid"
    rm -f "$PIDFILE"
    echo "stopped pid ${pid}"
    return 0
  fi
  rm -f "$PIDFILE"
  echo "stopped"
}

usage() {
  echo "usage: $0 {start|stop|status}" >&2
  return 2
}

case "${1:-}" in
  start) start_cmd ;;
  stop) stop_cmd ;;
  status) status_cmd ;;
  *) usage ;;
esac
