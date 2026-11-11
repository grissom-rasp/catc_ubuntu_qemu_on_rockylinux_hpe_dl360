#!/usr/bin/env bash
# CatC VA (Cisco Catalyst Center) + Rocky Linux host resource sampler.
# Read-only. Samples host /proc counters, coretemp hwmon and libvirt domain stats.
# Usage: monitor_catc_va.sh <out.tsv> [duration_s] [interval_s]
set -u

OUT="${1:?usage: monitor_catc_va.sh <out.tsv> [duration_s] [interval_s]}"
DUR="${2:-900}"
INT="${3:-10}"

VM="catc-va"
V="virsh -c qemu:///system"
BRIDGE="br0"
PHYSIF="ens1f2"
STORE="/home/catc/catc_va_store.img"

mkdir -p "$(dirname "$OUT")"

# --- discovery ---------------------------------------------------------------
LOOP=$(losetup -j "$STORE" 2>/dev/null | awk -F: 'NR==1{print $1}')
LOOP=${LOOP#/dev/}
[ -z "$LOOP" ] && LOOP="loop0"
VNET=$($V domiflist "$VM" 2>/dev/null | awk 'NR>2 && $2=="bridge"{print $1; exit}')
[ -z "$VNET" ] && VNET="vnet0"
CORETEMPS=$(for h in /sys/class/hwmon/hwmon*; do [ "$(cat "$h/name" 2>/dev/null)" = coretemp ] && echo "$h"; done)

sd(){ cat "/sys/class/net/$1/statistics/$2" 2>/dev/null || echo 0; }

# --- header (column order is fixed; the sample row is assembled to match) -----
hdr="ts_epoch	ts_iso	host_cpu_busy_jf	host_cpu_total_jf	host_user_jf	host_system_jf	host_iowait_jf	host_load1	host_load5	host_load15	host_running	host_mem_total_kb	host_mem_avail_kb	host_mem_free_kb	host_mem_cached_kb	host_swap_total_kb	host_swap_free_kb	host_br0_rx_bytes	host_br0_tx_bytes	host_br0_rx_pkts	host_br0_tx_pkts	host_br0_rx_drop	host_br0_tx_drop	host_phys_rx_bytes	host_phys_tx_bytes	host_phys_rx_pkts	host_phys_tx_pkts	host_vnet_rx_bytes	host_vnet_tx_bytes	host_vnet_rx_pkts	host_vnet_tx_pkts	host_vnet_rx_drop	host_vnet_tx_drop	host_sda_rd_sect	host_sda_wr_sect	host_sda_rd_ios	host_sda_wr_ios	host_sda_io_ms	host_loop_rd_sect	host_loop_wr_sect	host_loop_rd_ios	host_loop_wr_ios	host_temp_pkg_c	host_temp_max_c	vm_state	vm_cpu_time_ns	vm_vcpu_current	vm_balloon_current_kb	vm_balloon_unused_kb	vm_balloon_rss_kb	vm_balloon_available_kb	vm_vda_rd_bytes	vm_vda_rd_req	vm_vda_wr_bytes	vm_vda_wr_req	vm_vdb_rd_bytes	vm_vdb_rd_req	vm_vdb_wr_bytes	vm_vdb_wr_req	vm_vdc_rd_bytes	vm_vdc_rd_req	vm_vdc_wr_bytes	vm_vdc_wr_req	vm_net_rx_bytes	vm_net_tx_bytes	vm_net_rx_pkts	vm_net_tx_pkts	vm_net_rx_errs	vm_net_rx_drop	vm_net_tx_errs	vm_net_tx_drop"

: > "$OUT"
{
  echo "MONITOR_START $(date -Is) vm=$VM dur=${DUR}s int=${INT}s loop=$LOOP vnet=$VNET"
  printf '%s\n' "$hdr"
} >> "$OUT"

row(){ ( IFS=$'\t'; printf '%s\n' "$*" ); }

end=$(( $(date +%s) + DUR ))
while [ "$(date +%s)" -lt "$end" ]; do
  ts=$(date +%s); iso=$(date -Is)

  # host CPU jiffies
  read -r _ u n s id io irq si st _ < /proc/stat
  busy=$((u+n+s+irq+si+st)); total=$((busy+id+io))
  # load
  read -r l1 l5 l15 rest < /proc/loadavg
  run=${rest%%/*}
  # memory
  eval "$(awk '/^MemTotal:/{t=$2}/^MemAvailable:/{a=$2}/^MemFree:/{f=$2}/^Cached:/{c=$2}/^SwapTotal:/{st=$2}/^SwapFree:/{sf=$2}END{printf "MT=%s MA=%s MF=%s MC=%s ST=%s SF=%s", t,a,f,c,st,sf}' /proc/meminfo)"
  # host disk (sda + loop backing the store)
  read -r sda_rs sda_ws sda_ri sda_wi sda_io < <(awk '$3=="sda"{print $6,$10,$4,$8,$13; exit}' /proc/diskstats)
  read -r lp_rs lp_ws lp_ri lp_wi < <(awk -v d="$LOOP" '$3==d{print $6,$10,$4,$8; exit}' /proc/diskstats)
  : "${sda_rs:=0}"; : "${sda_ws:=0}"; : "${sda_ri:=0}"; : "${sda_wi:=0}"; : "${sda_io:=0}"
  : "${lp_rs:=0}"; : "${lp_ws:=0}"; : "${lp_ri:=0}"; : "${lp_wi:=0}"
  # host temperature (coretemp)
  tmax=0; tpkg=0
  for h in $CORETEMPS; do
    for f in "$h"/temp*_input; do
      v=$(cat "$f" 2>/dev/null) || continue
      c=$((v/1000)); [ "$c" -gt "$tmax" ] && tmax=$c
      lb="${f%_input}_label"
      [ "$(cat "$lb" 2>/dev/null)" = "Package id 0" ] && [ "$c" -gt "$tpkg" ] && tpkg=$c
    done
  done

  # libvirt domain stats
  ds=$($V domstats "$VM" --state --cpu-total --balloon --vcpu 2>/dev/null)
  gv(){ printf '%s\n' "$ds" | awk -F= -v k="$1" '{a=$1; gsub(/^ +| +$/,"",a); if(a==k){b=$2; gsub(/^ +| +$/,"",b); print b; exit}}'; }
  vst=$(gv state.state)
  vcpu=$(gv cpu.time)
  vnc=$(gv vcpu.current)
  bc=$(gv balloon.current); bu=$(gv balloon.unused); br=$(gv balloon.rss); ba=$(gv balloon.available)
  : "${vst:=0}"; : "${vcpu:=0}"; : "${vnc:=0}"; : "${bc:=0}"; : "${bu:=0}"; : "${br:=0}"; : "${ba:=0}"

  # domblkstat: run once per disk, select "$1 <metric> <value>" rows -> value is $3
  blk_dump(){ $V domblkstat "$VM" "$1" 2>/dev/null; }
  D1=$(blk_dump vda); D2=$(blk_dump vdb); D3=$(blk_dump vdc)
  bm(){ printf '%s\n' "$1" | awk -v m="$2" '$2==m{print $3; exit}'; }
  v1r=$(bm "$D1" rd_bytes);  v1rr=$(bm "$D1" rd_req); v1w=$(bm "$D1" wr_bytes); v1wr=$(bm "$D1" wr_req)
  v2r=$(bm "$D2" rd_bytes);  v2rr=$(bm "$D2" rd_req); v2w=$(bm "$D2" wr_bytes); v2wr=$(bm "$D2" wr_req)
  v3r=$(bm "$D3" rd_bytes);  v3rr=$(bm "$D3" rd_req); v3w=$(bm "$D3" wr_bytes); v3wr=$(bm "$D3" wr_req)
  for x in v1r v1rr v1w v1wr v2r v2rr v2w v2wr v3r v3rr v3w v3wr; do
    [ -z "${!x}" ] && eval "$x=0"
  done

  # domifstat: "vnet4 <metric> <value>" -> value is $3
  ifs=$($V domifstat "$VM" "$VNET" 2>/dev/null)
  ig(){ printf '%s\n' "$ifs" | awk -v k="$1" '$2==k{print $3; exit}'; }
  nrx=$(ig rx_bytes); ntx=$(ig tx_bytes); nrp=$(ig rx_packets); ntp=$(ig tx_packets)
  nre=$(ig rx_errs); nrd=$(ig rx_drop); nte=$(ig tx_errs); ntd=$(ig tx_drop)
  for x in nrx ntx nrp ntp nre nrd nte ntd; do [ -z "${!x}" ] && eval "$x=0"; done

  row "$ts" "$iso" "$busy" "$total" "$u" "$s" "$io" "$l1" "$l5" "$l15" "$run" "$MT" "$MA" "$MF" "$MC" "$ST" "$SF" \
    "$(sd "$BRIDGE" rx_bytes)" "$(sd "$BRIDGE" tx_bytes)" "$(sd "$BRIDGE" rx_packets)" "$(sd "$BRIDGE" tx_packets)" "$(sd "$BRIDGE" rx_dropped)" "$(sd "$BRIDGE" tx_dropped)" \
    "$(sd "$PHYSIF" rx_bytes)" "$(sd "$PHYSIF" tx_bytes)" "$(sd "$PHYSIF" rx_packets)" "$(sd "$PHYSIF" tx_packets)" \
    "$(sd "$VNET" rx_bytes)" "$(sd "$VNET" tx_bytes)" "$(sd "$VNET" rx_packets)" "$(sd "$VNET" tx_packets)" "$(sd "$VNET" rx_dropped)" "$(sd "$VNET" tx_dropped)" \
    "$sda_rs" "$sda_ws" "$sda_ri" "$sda_wi" "$sda_io" "$lp_rs" "$lp_ws" "$lp_ri" "$lp_wi" "$tpkg" "$tmax" \
    "$vst" "$vcpu" "$vnc" "$bc" "$bu" "$br" "$ba" \
    "$v1r" "$v1rr" "$v1w" "$v1wr" "$v2r" "$v2rr" "$v2w" "$v2wr" "$v3r" "$v3rr" "$v3w" "$v3wr" \
    "$nrx" "$ntx" "$nrp" "$ntp" "$nre" "$nrd" "$nte" "$ntd" >> "$OUT"

  sleep "$INT"
done

echo "MONITOR_DONE $(date -Is) samples=$(( $(grep -c '^[0-9]' "$OUT") ))" >> "$OUT"
