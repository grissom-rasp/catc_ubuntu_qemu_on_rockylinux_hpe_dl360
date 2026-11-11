# Cisco Catalyst Center VA — 15-Minute Resource Monitor Summary

**Run ID:** `20261111-143355`
**Capture window:** 2026-11-11 14:33:55 → 14:48:45 (+08:00), 890 s (~15 min)
**Sampling interval:** ~10 s · **Samples:** 87
**Guest domain:** `catc-va` (Cisco Catalyst Center 3.2.3 VA, Ubuntu-based, 192.168.0.105)
**Host:** `rocky-dl360` (192.168.0.186) — Rocky Linux 10.2, 48 logical CPUs, 63.8 GiB RAM
**Backing store:** `loop0` → `/home/catc/catc_va_store.img`
**Raw log:** [catc_va_monitor.xml](file:///Users/grissom/Documents/mylps/elv_wkcda_opennms_ansible/solarwind_nms/catc_VA_deployment/rockylinux_remote/monitor_reports/monitor_20261111-143355/catc_va_monitor.xml) · [catc_va_monitor.tsv](file:///Users/grissom/Documents/mylps/elv_wkcda_opennms_ansible/solarwind_nms/catc_VA_deployment/rockylinux_remote/monitor_reports/monitor_20261111-143355/catc_va_monitor.tsv)

---

## 1. Overall assessment

**Verdict: the CatC VA is running in a very low / idle-resource workload on the host.**

- The guest consumed **~0.05 CPU cores busy** across the window — **~0.17 % of its allocated vCPU** (32 vCPU at capture time).
- Host **CPU busy averaged 0.74 %** of its 48 logical CPUs; host load average was ~0.49 (peak 5.12, a brief transient).
- Guest memory **RSS ~3.56 GiB** against a **16 GiB** balloon — the VA is nowhere near its memory ceiling.
- Disk and network activity is light and periodic (background services / telemetry), with no sustained I/O.
- The host sat **~56–57 °C** package temperature — steady, no thermal pressure.

The appliance is essentially idle: it has booted and is running its background services, but is **not** yet under any real management workload (no devices onboarded, no users active). These figures therefore represent a **floor**, not a sizing ceiling.

> **Note on allocation:** this capture was taken while the domain was configured at **32 vCPU / 16 GiB**. It has since been re-sized to **40 vCPU / 16 GiB** (persistent config updated and the domain gracefully restarted). The per-core figures above are unaffected; the "% of allocated" ratio would scale slightly with the new vCPU count.

---

## 2. Host (`rocky-dl360`)

| Metric | Min | Avg | Max | P95 |
|---|---:|---:|---:|---:|
| CPU busy (%) | 0.65 | **0.74** | 1.00 | 0.90 |
| Load average (1 min) | 0.01 | 0.49 | 5.12 | 3.10 |
| Memory used (%) | 16.82 | **16.87** | 16.97 | 16.96 |
| Package temperature (°C) | 56 | 56.2 | 57 | 57 |
| Hottest core (°C) | 56 | 56.3 | 57 | 57 |

- **Memory:** total 63.8 GiB, ~**54.3 GiB available**, ~10.5 GiB used. Nothing near pressure.
- **Temperature:** steady at 56–57 °C throughout — no thermal throttling risk at this load.

### Host disk I/O

| Device | Read B/s | Read max | Write B/s | Write max | IOPS avg | IO-ms/interval |
|---|---:|---:|---:|---:|---:|---:|
| `sda` (SAS) | 0.1 | 4.4 | 2.1 | 8.3 | 71.79 | 1.16 |
| `loop0` (VA store) | 0.0 | 0.5 | 1.5 | 5.5 | 68.32 | 0.0 |

Both devices are **write-active / read-idle**: the pattern of the guest's runtime writes landing in the loop-backed store, with negligible read traffic. Throughput is a few bytes-to-kB per second — trivial for the SAS device.

### Host network I/O

| Interface | RX B/s | RX max | TX B/s | TX max | RX pkt/s | TX pkt/s |
|---|---:|---:|---:|---:|---:|---:|
| `ens1f2` (physical) | 8538.1 | 22610 | 2405.8 | 12909 | 61.89 | 22.29 |
| `br0` (bridge) | 2049.7 | 7105 | 563.1 | 11235 | 21.85 | 3.78 |
| `vnet4` (tap → guest) | 1314.3 | 2367 | 3347.9 | 6465 | 15.05 | 37.48 |

`ens1f2`/`br0`/`vnet4` form the physical→bridge→tap path for the guest. Traffic is light (single-digit kB/s) and consists of background chatter — the guest's `vnet4` RX/TX is the mirror image of what the host sees on the tap.

---

## 3. Guest (`catc-va`)

| Metric | Min | Avg | Max | P95 |
|---|---:|---:|---:|---:|
| CPU busy (cores) | 0.0418 | **0.0531** | 0.0847 | 0.0799 |
| CPU busy (% of allocated vCPU) | 0.131 | **0.166** | 0.265 | 0.250 |
| Memory RSS (KiB) | 3,729,272 | 3,730,343 | 3,734,104 | 3,732,056 |
| Balloon current (KiB) | 16,777,216 | 16,777,216 | 16,777,216 | 16,777,216 |

- **CPU:** ~0.05 cores busy = **~0.17 % of the 32 vCPU then allocated**. The guest is effectively idle.
- **Memory:** RSS ~**3.56 GiB** within a 16 GiB balloon; the balloon held steady at 16 GiB for the whole window (no reclaim activity).

### Guest disk I/O

| Device | Read B/s | Read max | Write B/s | Write max | IOPS avg |
|---|---:|---:|---:|---:|---:|
| `vda` (boot) | 5649.7 | 131072 | 0.0 | 0.0 | 0.06 |
| `vdb` (data) | 0.0 | 0.0 | 394863.8 | 1451008 | 66.92 |
| `vdc` (ndp) | 0.0 | 0.0 | 0.0 | 0.0 | 0.0 |

- `vdb` is the only active disk — **~386 KiB/s written** (peak ~1.38 MiB/s), ~67 IOPS: normal runtime/telemetry writes.
- `vda` is essentially read-idle; `vdc` is completely idle.

### Guest network I/O

| Interface | RX B/s | RX max | TX B/s | TX max | RX pkt/s | TX pkt/s |
|---|---:|---:|---:|---:|---:|---:|
| `vnet4` | 3347.9 | 6111 | 1314.3 | 2367 | 37.48 | 15.05 |

Light, steady traffic consistent with appliance background services and the periodic status poll (the `:9004` web service responds, but no user session was driving load during the window).

---

## 4. Method & limitations

- **Read-only sampling** from raw kernel sources on the host: `/proc/stat`, `/proc/loadavg`, `/proc/meminfo`, `/proc/diskstats`, `/sys/class/net/*/statistics/*`, `/sys/class/hwmon/coretemp/*`; plus `virsh -c qemu:///system domstats | domblkstat | domifstat`.
- The host has **no `lm_sensors`, no `ipmitool`, no `sysstat`** installed — temperatures come from the `coretemp` hwmon sensors only (CPU package/cores, not chassis or DIMM sensors). There is no IPMI/BMC temperature channel in this data.
- Counters are cumulative; all throughput/utilisation values above are **per-interval deltas** over the ~10 s sampling interval, then aggregated (min/avg/max/p95).
- One intermittent gap in the sample series explains the ~10.35 s average interval (versus the 10 s target).
- **This is an idle baseline.** It demonstrates the appliance's overhead at rest, not its behaviour under a full device-management load.

---

## 5. Provenance

| Artifact | Where |
|---|---|
| Raw 71-column TSV (87 samples) | [catc_va_monitor.tsv](file:///Users/grissom/Documents/mylps/elv_wkcda_opennms_ansible/solarwind_nms/catc_VA_deployment/rockylinux_remote/monitor_reports/monitor_20261111-143355/catc_va_monitor.tsv) |
| Structured XML log + derived summary | [catc_va_monitor.xml](file:///Users/grissom/Documents/mylps/elv_wkcda_opennms_ansible/solarwind_nms/catc_VA_deployment/rockylinux_remote/monitor_reports/monitor_20261111-143355/catc_va_monitor.xml) |
| Capture script | `scripts/monitor_catc_va.sh` |
| TSV → XML converter | `scripts/tsv_to_monitor_xml.py` |
