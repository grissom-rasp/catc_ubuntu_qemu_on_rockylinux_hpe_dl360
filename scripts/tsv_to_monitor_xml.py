#!/usr/bin/env python3
"""Convert a monitor_catc_va.sh TSV capture into a structured XML evidence file.

Reads the raw TSV produced on the Rocky Linux host, derives per-interval
throughput/utilisation from the cumulative counters, and emits XML that holds the
full collected log (metadata + every sample + derived summary).

Usage:
    tsv_to_monitor_xml.py <in.tsv> <out.xml> [--run-id ID] [--host HOST] [--source-host HOST]
"""

import argparse
import datetime as dt
import statistics as st
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

SECTOR = 512
NS = 1_000_000_000


# --------------------------------------------------------------------------- #
# parsing
# --------------------------------------------------------------------------- #
def read_tsv(path):
    lines = Path(path).read_text().splitlines()
    start_line = next(l for l in lines if l.startswith("MONITOR_START"))
    done_line = next((l for l in lines if l.startswith("MONITOR_DONE")), "")
    idx_hdr = lines.index(start_line) + 1
    header = lines[idx_hdr].split("\t")
    rows = []
    for l in lines[idx_hdr + 1:]:
        if not l or not l[0].isdigit():
            continue
        rows.append(dict(zip(header, l.split("\t"))))
    return header, rows, start_line, done_line


def num(d, k):
    try:
        return int(d.get(k, ""))
    except (TypeError, ValueError):
        try:
            return float(d.get(k, ""))
        except (TypeError, ValueError):
            return 0


def iso(epoch):
    return dt.datetime.fromtimestamp(int(epoch)).astimezone().isoformat(timespec="seconds")


# --------------------------------------------------------------------------- #
# derived series
# --------------------------------------------------------------------------- #
def interval_series(rows, key):
    """Per-interval delta of a cumulative counter (first sample = 0)."""
    out = [0]
    for a, b in zip(rows, rows[1:]):
        out.append(max(0, num(b, key) - num(a, key)))
    return out


def rate_series(rows, key, divisor=1.0):
    """Per-second rate from a cumulative counter."""
    d = interval_series(rows, key)
    return [x / divisor for x in d]


def stats(vals):
    vals = [v for v in vals if v is not None]
    if not vals:
        return {"min": 0, "avg": 0, "max": 0, "p95": 0}
    s = sorted(vals)
    p95 = s[min(len(s) - 1, int(round(0.95 * (len(s) - 1))))]
    return {"min": min(vals), "avg": sum(vals) / len(vals), "max": max(vals), "p95": p95}


def r(v, n=3):
    return round(v, n)


# --------------------------------------------------------------------------- #
# xml helpers
# --------------------------------------------------------------------------- #
def sub(parent, tag, text=None, **attrs):
    e = ET.SubElement(parent, tag)
    for k, v in attrs.items():
        e.set(k.replace("_", "-"), str(v))
    if text is not None:
        e.text = str(text)
    return e


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("tsv")
    ap.add_argument("xml")
    ap.add_argument("--run-id", default="")
    ap.add_argument("--host", default="rocky-dl360")
    ap.add_argument("--source-host", default="192.168.0.186")
    ap.add_argument("--guest", default="catc-va")
    ap.add_argument("--host-os", default="Rocky Linux 10.2")
    ap.add_argument("--guest-os", default="Cisco Catalyst Center 3.2.3 VA (Ubuntu-based)")
    args = ap.parse_args()

    header, rows, start_line, done_line = read_tsv(args.tsv)
    if not rows:
        sys.exit("no sample rows found in %s" % args.tsv)

    n = len(rows)
    t0, t1 = num(rows[0], "ts_epoch"), num(rows[-1], "ts_epoch")
    span = max(1, t1 - t0)
    nominal_int = round(span / max(1, n - 1)) if n > 1 else 0

    # ---- derived series ---------------------------------------------------- #
    cpu_busy_pct = []
    for a, b in zip(rows, rows[1:]):
        db = num(b, "host_cpu_busy_jf") - num(a, "host_cpu_busy_jf")
        dtot = num(b, "host_cpu_total_jf") - num(a, "host_cpu_total_jf")
        cpu_busy_pct.append(100.0 * db / dtot if dtot > 0 else 0.0)
    cpu_busy_pct = [cpu_busy_pct[0] if cpu_busy_pct else 0.0] + cpu_busy_pct

    vcpu = num(rows[0], "vm_vcpu_current") or 1
    gcpu_pct, gcpu_cores = [], []
    for a, b in zip(rows, rows[1:]):
        dns = num(b, "vm_cpu_time_ns") - num(a, "vm_cpu_time_ns")
        di = max(1, num(b, "ts_epoch") - num(a, "ts_epoch"))
        cores = dns / NS / di
        gcpu_cores.append(cores)
        gcpu_pct.append(100.0 * cores / vcpu)
    gcpu_pct = [gcpu_pct[0] if gcpu_pct else 0.0] + gcpu_pct
    gcpu_cores = [gcpu_cores[0] if gcpu_cores else 0.0] + gcpu_cores

    host_disk = {
        "sda": (rate_series(rows, "host_sda_rd_sect", SECTOR),
                rate_series(rows, "host_sda_wr_sect", SECTOR),
                interval_series(rows, "host_sda_rd_ios"),
                interval_series(rows, "host_sda_wr_ios"),
                interval_series(rows, "host_sda_io_ms")),
        "loop0": (rate_series(rows, "host_loop_rd_sect", SECTOR),
                  rate_series(rows, "host_loop_wr_sect", SECTOR),
                  interval_series(rows, "host_loop_rd_ios"),
                  interval_series(rows, "host_loop_wr_ios"),
                  [0] * n),
    }
    host_net = {}
    for iface, pfx in (("br0", "host_br0"), ("ens1f2", "host_phys"), ("vnet4", "host_vnet")):
        host_net[iface] = (rate_series(rows, pfx + "_rx_bytes"),
                           rate_series(rows, pfx + "_tx_bytes"),
                           interval_series(rows, pfx + "_rx_pkts"),
                           interval_series(rows, pfx + "_tx_pkts"))

    guest_disk, guest_net = {}, {}
    for d in ("vda", "vdb", "vdc"):
        guest_disk[d] = (rate_series(rows, "vm_" + d + "_rd_bytes"),
                         rate_series(rows, "vm_" + d + "_wr_bytes"),
                         interval_series(rows, "vm_" + d + "_rd_req"),
                         interval_series(rows, "vm_" + d + "_wr_req"))
    guest_net["vnet4"] = (rate_series(rows, "vm_net_rx_bytes"),
                          rate_series(rows, "vm_net_tx_bytes"),
                          interval_series(rows, "vm_net_rx_pkts"),
                          interval_series(rows, "vm_net_tx_pkts"))

    # ---- xml --------------------------------------------------------------- #
    root = ET.Element("catc-va-resource-monitor", {"version": "1.0"})

    meta = sub(root, "metadata")
    sub(meta, "run-id", args.run_id or Path(args.tsv).parent.name)
    sub(meta, "capture-script", "monitor_catc_va.sh")
    sub(meta, "host", f"{args.host} ({args.source_host})")
    sub(meta, "host-os", args.host_os)
    sub(meta, "guest-domain", args.guest)
    sub(meta, "guest-os", args.guest_os)
    sub(meta, "guest-ip", "192.168.0.105")
    sub(meta, "guest-state", "running")
    sub(meta, "guest-vcpus", vcpu)
    sub(meta, "start-local", iso(t0))
    sub(meta, "end-local", iso(t1))
    sub(meta, "duration-seconds", span)
    sub(meta, "interval-seconds", nominal_int)
    sub(meta, "sample-count", n)
    sub(meta, "backing-store", "loop0 -> /home/catc/catc_va_store.img")
    sub(meta, "host-cpu-logical", 48)
    sub(meta, "host-mem-total-kb", num(rows[0], "host_mem_total_kb"))
    sub(meta, "method",
        "Read-only sampling: /proc/stat, /proc/loadavg, /proc/meminfo, /proc/diskstats, "
        "/sys/class/net/*/statistics, /sys/class/hwmon/coretemp, "
        "virsh -c qemu:///system domstats|domblkstat|domifstat. "
        "No lm_sensors/sysstat/ipmitool installed on the host; raw kernel sources used. "
        "Counters are cumulative; throughput/utilisation values are per-interval deltas.")

    # ---- host -------------------------------------------------------------- #
    host = sub(root, "host", {"hostname": args.host, "address": args.source_host,
                              "os": args.host_os, "cpu-logical": 48})
    hs = sub(host, "samples", count=n)
    for i, row in enumerate(rows):
        s = ET.SubElement(hs, "sample", {"index": str(i), "ts": str(num(row, "ts_epoch")),
                                         "iso": row["ts_iso"]})
        sub(s, "cpu",
            busy_jiffies=num(row, "host_cpu_busy_jf"),
            total_jiffies=num(row, "host_cpu_total_jf"),
            user_jiffies=num(row, "host_user_jf"),
            system_jiffies=num(row, "host_system_jf"),
            iowait_jiffies=num(row, "host_iowait_jf"),
            busy_percent_interval=r(cpu_busy_pct[i]))
        sub(s, "load", avg1=r(num(row, "host_load1"), 2),
            avg5=r(num(row, "host_load5"), 2), avg15=r(num(row, "host_load15"), 2),
            running=num(row, "host_running"))
        mt = num(row, "host_mem_total_kb")
        ma = num(row, "host_mem_avail_kb")
        sub(s, "memory", total_kb=mt, available_kb=ma,
            used_kb=max(0, mt - ma),
            used_percent_interval=r(100.0 * max(0, mt - ma) / mt if mt else 0, 2),
            free_kb=num(row, "host_mem_free_kb"), cached_kb=num(row, "host_mem_cached_kb"),
            swap_total_kb=num(row, "host_swap_total_kb"),
            swap_free_kb=num(row, "host_swap_free_kb"))
        sub(s, "temperature", package_c=num(row, "host_temp_pkg_c"),
            max_core_c=num(row, "host_temp_max_c"), source="coretemp hwmon")
        dk = sub(s, "disk")
        for dev, (rd, wr, ri, wi, io) in host_disk.items():
            sub(dk, "device", name=dev,
                read_bytes_interval=rd[i], write_bytes_interval=wr[i],
                read_iops_interval=ri[i], write_iops_interval=wi[i],
                io_ms_interval=io[i])
        nw = sub(s, "network")
        for iface, (rx, tx, rp, tp) in host_net.items():
            sub(nw, "interface", name=iface,
                rx_bytes_interval=rx[i], tx_bytes_interval=tx[i],
                rx_pkts_interval=rp[i], tx_pkts_interval=tp[i])

    # ---- guest ------------------------------------------------------------- #
    g = sub(root, "guest", {"domain": args.guest, "guest-os": args.guest_os,
                            "ip": "192.168.0.105", "vcpus": vcpu, "state": "running"})
    gs = sub(g, "samples", count=n)
    for i, row in enumerate(rows):
        s = ET.SubElement(gs, "sample", {"index": str(i), "ts": str(num(row, "ts_epoch")),
                                         "iso": row["ts_iso"]})
        sub(s, "cpu", vcpus=num(row, "vm_vcpu_current"),
            time_ns=num(row, "vm_cpu_time_ns"),
            cores_busy_interval=r(gcpu_cores[i]),
            percent_of_allocated_interval=r(gcpu_pct[i]))
        sub(s, "memory", balloon_current_kb=num(row, "vm_balloon_current_kb"),
            balloon_unused_kb=num(row, "vm_balloon_unused_kb"),
            balloon_rss_kb=num(row, "vm_balloon_rss_kb"),
            balloon_available_kb=num(row, "vm_balloon_available_kb"))
        dk = sub(s, "disk")
        for dev, (rd, wr, rr, wrq) in guest_disk.items():
            sub(dk, "device", name=dev,
                read_bytes_interval=rd[i], write_bytes_interval=wr[i],
                read_req_interval=rr[i], write_req_interval=wrq[i])
        nw = sub(s, "network")
        for iface, (rx, tx, rp, tp) in guest_net.items():
            sub(nw, "interface", name=iface,
                rx_bytes_interval=rx[i], tx_bytes_interval=tx[i],
                rx_pkts_interval=rp[i], tx_pkts_interval=tp[i])

    # ---- summary ----------------------------------------------------------- #
    summ = sub(root, "summary", {"derived-from": "per-interval deltas"})
    h = sub(summ, "host")
    sub(h, "cpu_busy_percent", **{k: r(v, 2) for k, v in stats(cpu_busy_pct).items()})
    sub(h, "load1", **{k: r(v, 2) for k, v in stats([num(x, "host_load1") for x in rows]).items()})
    sub(h, "mem_used_percent", **{k: r(v, 2) for k, v in stats(
        [100.0 * (num(x, "host_mem_total_kb") - num(x, "host_mem_avail_kb")) / num(x, "host_mem_total_kb") for x in rows]).items()})
    sub(h, "temperature_package_c", **{k: r(v, 1) for k, v in stats(
        [num(x, "host_temp_pkg_c") for x in rows]).items()})
    sub(h, "temperature_max_core_c", **{k: r(v, 1) for k, v in stats(
        [num(x, "host_temp_max_c") for x in rows]).items()})
    for dev, (rd, wr, ri, wi, io) in host_disk.items():
        sub(h, "disk", device=dev,
            read_bytes_per_s=r(stats(rd)["avg"], 1), read_bytes_per_s_max=r(stats(rd)["max"], 1),
            write_bytes_per_s=r(stats(wr)["avg"], 1), write_bytes_per_s_max=r(stats(wr)["max"], 1),
            iops=r(stats([a + b for a, b in zip(ri, wi)])["avg"], 2),
            io_ms_per_interval=r(stats(io)["avg"], 2))
    for iface in host_net:
        rx, tx, rp, tp = host_net[iface]
        sub(h, "net", iface=iface,
            rx_bytes_per_s=r(stats(rx)["avg"], 1), rx_bytes_per_s_max=r(stats(rx)["max"], 1),
            tx_bytes_per_s=r(stats(tx)["avg"], 1), tx_bytes_per_s_max=r(stats(tx)["max"], 1),
            rx_pkts_per_s=r(stats(rp)["avg"], 2), tx_pkts_per_s=r(stats(tp)["avg"], 2))

    gg = sub(summ, "guest")
    sub(gg, "cpu_cores_busy", **{k: r(v, 4) for k, v in stats(gcpu_cores).items()})
    sub(gg, "cpu_percent_of_allocated", vcpus=vcpu,
        **{k: r(v, 4) for k, v in stats(gcpu_pct).items()})
    sub(gg, "mem_rss_kb", **{k: r(v, 1) for k, v in stats(
        [num(x, "vm_balloon_rss_kb") for x in rows]).items()})
    sub(gg, "mem_balloon_current_kb", **{k: r(v, 1) for k, v in stats(
        [num(x, "vm_balloon_current_kb") for x in rows]).items()})
    for dev, (rd, wr, rr, wrq) in guest_disk.items():
        sub(gg, "disk", device=dev,
            read_bytes_per_s=r(stats(rd)["avg"], 1), read_bytes_per_s_max=r(stats(rd)["max"], 1),
            write_bytes_per_s=r(stats(wr)["avg"], 1), write_bytes_per_s_max=r(stats(wr)["max"], 1),
            iops=r(stats([a + b for a, b in zip(rr, wrq)])["avg"], 2))
    rx, tx, rp, tp = guest_net["vnet4"]
    sub(gg, "net", iface="vnet4",
        rx_bytes_per_s=r(stats(rx)["avg"], 1), rx_bytes_per_s_max=r(stats(rx)["max"], 1),
        tx_bytes_per_s=r(stats(tx)["avg"], 1), tx_bytes_per_s_max=r(stats(tx)["max"], 1),
        rx_pkts_per_s=r(stats(rp)["avg"], 2), tx_pkts_per_s=r(stats(tp)["avg"], 2))

    ET.indent(root, space="  ")
    tree = ET.ElementTree(root)
    tree.write(args.xml, encoding="utf-8", xml_declaration=True)
    print(f"wrote {args.xml}: {n} samples over {span} s (interval ~{nominal_int} s)")


if __name__ == "__main__":
    main()
