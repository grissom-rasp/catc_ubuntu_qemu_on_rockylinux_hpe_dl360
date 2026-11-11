# Catalyst Center VA: Reboot and 15-Minute Resource Report

**Date:** 11 November 2026, Hong Kong time (UTC+08:00)  
**Host:** HPE ProLiant DL360 Gen10+, `rocky-dl360`, `192.168.0.186`, Rocky Linux 10.2  
**Guest:** `catc-va`, Catalyst Center 3.2.3 virtual appliance, `192.168.0.105`  
**Resource samples:** 17:21:34 to 17:36:59, 90 samples over 925 seconds  
**Purpose:** Test host reboot and guest autostart, then assess observed resource use.

## Executive Summary

**Autostart was initially disabled and has been fixed.** After the first host reboot,
`catc-va` remained shut off. Its libvirt autostart setting was disabled. After enabling
autostart, a second host reboot started both `catc-va` and the existing `ubuntu24` VM
automatically. The CatC setup page responded, and the CatC domain remained running in
all 90 resource samples.

**The observed workload was mostly light, with a brief disk-write burst; this is not
a production-readiness test.**
CatC is still at the Day-0 setup page. Host CPU averaged 0.34% busy, and the CatC QEMU
process averaged 0.086 CPU cores during the sampled window. Host available memory
averaged 55.02 GiB. These values describe the observed initial-setup workload, not
the requirements of a configured deployment managing network devices.

**The lab is below Cisco's published 3.2.3 requirements.** The guest has 40 GiB RAM
on a 62.32 GiB host, versus Cisco's 256 GiB dedicated and reserved memory requirement.
Its three disks total 3,000 GiB in virtual capacity but share a 200 GiB backing
filesystem; Cisco specifies 3 TB SSD. Cisco's KVM guide lists Ubuntu 22.04/24.04 as
the host platform, whereas this host runs Rocky Linux. CPU reservation and storage
performance requirements have not been verified. Treat this as an experimental lab,
not evidence of a supported or production-sized deployment.

## 1. Reboot Test and Remedy

| Step | Observation |
|---|---|
| Before first reboot | `catc-va` was running, but libvirt reported `Autostart: disable`. `ubuntu24` was running with autostart enabled. |
| First host reboot | A new Linux boot ID confirmed the reboot. `ubuntu24` restarted; `catc-va` was shut off with autostart disabled. |
| Root cause and fix | The CatC libvirt domain was not configured for autostart. `virsh -c qemu:///system autostart catc-va` enabled it persistently. |
| Second host reboot | New boot ID `104a2c3c-2103-4da2-b349-54bf8baa203a`; both guests started automatically. CatC remained configured for 40 vCPU and 40 GiB RAM. |
| Startup timing | The CatC store was active at 17:19:05; its QEMU process started at 17:19:14. By 17:21:15 the host could ping the guest and the setup service returned HTTP 302 to `/install`. |

At 17:19:13 the existing libvirt `prepare` hook detected a damaged disk head; at
17:19:14 it logged a successful restoration from the pristine image. An earlier
investigation attributed recurring head zeroing to the Day-0 wizard. This reboot
test verifies that the existing workaround ran, not that the underlying guest behavior
has been corrected. The hook checks for the GPT signature and logs errors while
allowing startup to continue; it is not a complete disk-integrity check. An in-guest
reboot and behavior after completing installation were not tested here.

Evidence: [startup state](startup_evidence.txt), [boot timing](boot_timing.txt),
[hook log](hook_evidence.txt), and [hook configuration](hook_configuration.txt).

## 2. Availability

- At the start and end of the resource capture, the setup URL returned HTTP 302 to
  `https://192.168.0.105:9004/install`. At the start, the page title was
  `Cisco Catalyst Center Virtual Appliance`, and TCP port 2222 was open.
- All 30 periodic checks from 17:23:54 to 17:38:26 found the domain running and the
  setup URL returning the expected redirect. Polling does not rule out interruptions
  between checks.
- A separate three-minute host-to-guest ICMP test received **180/180 replies**:
  0% loss, with 0.175 / 0.330 / 0.763 ms minimum / average / maximum round-trip
  time. This is a local host-to-VM path, not a test to managed switches.
- At 17:38 the host had no failed systemd units, both VMs were running, and the
  setup endpoint still returned the expected redirect.

The web response demonstrates availability of the setup interface only. Installation,
device onboarding, application services, production alerting, and end-to-end network
management were not validated.

Evidence: [service checks](service_health.tsv), [initial web check](health_start.txt),
[final state](health_end.txt), and [ping results](guest_ping.txt).

## 3. Hardware and Allocation

| Resource | Observed configuration |
|---|---|
| Host CPU | Two Intel Xeon Silver 4310 processors, 12 cores per socket, two threads per core: 48 logical CPUs; four NUMA nodes. |
| Host memory | 62.32 GiB usable RAM; approximately 31.35 GiB configured swap. |
| CatC VM | 40 vCPU and 40 GiB configured memory. |
| Other running VM | `ubuntu24`, 40 vCPU and 48 GiB configured memory, also set to autostart. |
| Guest disks | `vda` 100 GiB, `vdb` 550 GiB, `vdc` 2,350 GiB virtual capacity. |
| Actual CatC store | 200 GiB XFS loop-backed filesystem on `/home`; at the end, `df -h` showed 53 GiB used and 147 GiB available. |
| Host disk | `sda` is a 1.7 TiB logical disk presented by an HPE MR416i-a controller. Its physical media type was not established. |

The two configured VMs total **80 vCPU and 88 GiB RAM** against 48 host logical CPUs
and 62.32 GiB RAM. This is CPU and memory overcommitment, not proof of immediate
contention: memory allocations do not necessarily equal resident use. It does mean
that simultaneous growth in both guests can exceed physical capacity and cause
contention, swapping or failure. The separate `ubuntu24` sample covered approximately
9.5 minutes, during which its QEMU RSS was approximately 2.04 GiB; its guest
unused-memory reading did not visibly change and should not be assumed fresh.

Evidence: [hardware snapshot](hardware_evidence.txt), [disk capacities](storage_evidence.txt),
and [co-hosted VM samples](cohosted_vm.tsv).

## 4. Resource Measurements

The following averages are arithmetic means of valid sample intervals or gauge
readings. Peaks for rate metrics are approximately 10- or 11-second interval
averages, not instantaneous peaks.

| Metric | Average | Range or peak | Interpretation |
|---|---:|---:|---|
| Host CPU busy | 0.34% | 0.21-1.93% | Low observed CPU demand across 48 logical CPUs. |
| Host CPU I/O wait | 0.008% | 0-0.345% | Low in this window; does not establish storage latency capacity. |
| CatC CPU use | 0.086 cores | 0.046-0.905 cores | About 0.214% of its 40 allocated vCPU on average. |
| Host memory available | 55.02 GiB | 54.88-55.49 GiB | Substantial available memory under this light workload. |
| CatC QEMU RSS | 3.40 GiB | 2.80-3.46 GiB | Host-side resident size; not the configured 40 GiB or a complete application memory assessment. |
| Host swap in use | 0 GiB | 0 GiB throughout | No occupied host swap in the samples; this alone does not prove future memory headroom. |
| CPU package 0 temperature | 56.9 C | 54-59 C | Host `coretemp` reading. |
| Highest sampled CPU temperature sensor | 57.0 C | 54-62 C | CPU sensors only; no chassis or drive temperature was measured. |

### Disk Activity

| Counter | Average rate | Highest sampled interval |
|---|---:|---:|
| CatC `vda` writes | 1.65 MiB/s | 139.64 MiB/s |
| CatC `vdb` writes | 43.0 KiB/s | 201.5 KiB/s |
| CatC `vdc` writes | 0 B/s | 0 B/s |
| Host `sda` writes, all host activity | 2.00 MiB/s | 112.54 MiB/s |

CatC `vda` recorded 1.568 GiB of writes over the window. Most appeared in an
11-second interval ending at 17:22:58. The timing and volume are consistent with
the previously observed Day-0 disk-head activity, but these counters do not identify
the writing process or establish what data was written. Virtual-disk, loop-device
and host-disk counters are measured at different layers and should not be added
together. The observed burst is not a storage capacity benchmark.

### Network Activity and Drops

The CatC libvirt interface counters averaged about 444 B/s RX and 256 B/s TX. The
guest interface error and drop counters did not increase in the capture.

The host bridge `br0` **RX dropped counter increased by 185**, while its RX packet
counter increased by 3,209. The bridge and VM interface count different traffic;
the cause and impact of these bridge drops are not established. The local ping
test had no observed loss, but that does not prove all network traffic was unaffected.
Inspect bridge filtering, multicast and interface statistics before relying on this
network under real device traffic.

Evidence: [raw samples](catc_va_monitor.tsv), [interval rates](interval_rates.csv),
[derived statistics](summary_metrics.json), and [interface counters](network_evidence.txt).

## 5. Cisco Requirements and Gaps

Cisco's [Catalyst Center 3.2.3 on Ubuntu KVM deployment requirements](https://www.cisco.com/c/en/us/td/docs/cloud-systems-management/network-automation-and-management/catalyst-center/catalyst-center-va/kvm/ubuntu/deploy-guide/3-2-x/cisco-catalyst-center-on-ubuntu-kvm-deployment-guide/get-started-with-catalyst-center-on-ubuntu-kvm/deployment-requirements.html)
specify Ubuntu 22.04/24.04 KVM, 32 dedicated vCPU with 64 GHz reserved, 256 GiB
dedicated and reserved RAM, 3 TB SSD, 180 MB/s I/O bandwidth, and 2,000-2,500 IOPS
with less than 5 ms I/O completion latency.

The configured 40 vCPU exceeds the numeric vCPU count, but a 64 GHz dedicated
reservation was not demonstrated. Memory and usable storage are below the stated
requirements, and the host OS differs from Cisco's listed platform. SSD type,
sustained bandwidth, IOPS and completion latency were not validated. Brief idle
counter peaks do not prove those requirements are met.

## 6. Recommendations

1. Retain CatC autostart and the pristine repair image for this lab. Monitor
   `/var/log/libvirt/hooks-catc-va.log`; a successful test once does not guarantee
   future recovery. The XFS mount uses `nofail`, so a missing or late store mount
   also needs operational attention.
2. Investigate the recurring disk-head destruction and bridge RX drops with Cisco
   or the responsible platform team. The current hook is a workaround and may
   overwrite guest changes within the first 512 MiB when it restores the factory head.
3. Before any production use, deploy on a Cisco-supported host and provision the
   specified dedicated memory, CPU reservation and storage. Review the co-hosted
   VM's resource demands and avoid relying on the current overcommitted lab sizing.
4. Once setup is complete, repeat a longer measurement with representative devices,
   polling, users and configuration tasks. Perform storage bandwidth, IOPS and
   latency testing separately during an approved maintenance window.

## 7. Method and Limitations

The existing `monitor_catc_va.sh` sampled host `/proc` CPU, memory and disk counters,
network interface counters and `coretemp` sensors, plus libvirt domain, balloon,
disk and interface counters. The elapsed-time deltas were divided by each actual
sample interval; Linux disk sectors were converted using 512 bytes per sector.
The capture used `loop0` and dynamically discovered `vnet1`. No benchmark workload
was run; the periodic HTTP checks and ping test contributed a small amount of traffic.

The older `tsv_to_monitor_xml.py` was **not used** for this analysis: its rate
calculations do not divide by elapsed time, its sector conversion divides instead
of multiplying, and its interface name is hard-coded. Consequently, older reported
disk and network rates should not be compared without recalculation from raw data.
CPU, memory and interface samples are observations, not proof of sustained capacity,
disk latency, physical media type or production application health.
