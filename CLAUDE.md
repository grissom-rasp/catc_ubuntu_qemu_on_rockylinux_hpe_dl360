# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this directory is

This directory is its own git repo of notes, scripts, and logs for remotely administering a bare-metal **HPE ProLiant DL360 Gen10+**, hostname of record `rocky-dl360`. The parent `elv_wkcda_opennms_ansible` tree records this directory as a gitlink. Remote is `github.com/grissom-rasp/catc_ubuntu_qemu_on_rockylinux_hpe_dl360`.

- Session normally runs on an **Ubuntu** laptop (`hp840g8.local`, **192.168.0.100** — verified 2026-10-30; the older `.151` was stale); every real target is reached **remotely over SSH** from here. From the Mac, the same LAN host is SSH alias `np104-tplink`. Off the LAN use `np104-tplink-ts` (`100.84.30.41`, user `grissom`, key `~/.ssh/id_ed25519`). Leave the LAN alias pointed at `192.168.0.100`.
- Target host: `catc@192.168.0.186`, **Rocky Linux 10.2** (kernel 6.12), verified 2026-11-11. The older `.188` address is historical. On 2026-11-23 key login from this Mac worked with `ProxyJump np104-tplink-ts`.
- SSH alias `rocky-dl360` is configured on the Ubuntu laptop and, since 2026-11-26, also in
  this Mac's `~/.ssh/config` (`catc@192.168.0.186`); the project scripts call that alias.
  Check its destination before using it. Off the `192.168.0.0/24` LAN, use a ProxyJump via
  `np104-tplink-ts`.
- `rocky-dl360`'s **sudo password equals its SSH password**, but sudo over SSH gets it via **stdin**, not env: see the pattern below.

## Credentials handling

- SSH/sudo password lives in `~/rockylinux_remote/.ssh-env` (`SSHPASS=...`, chmod 600) — `set -a && . .ssh-env && set +a` before use.
- **Never** write credentials into markdown logs, CLAUDE.md, commit messages, or command output that gets logged.

## Remote-command patterns (critical)

Bash expands inside the quoting you choose — two traps:

```bash
# WRONG: $SSHPASS expands on the REMOTE side (unset there) → empty sudo password
ssh catc@192.168.0.186 'echo "$SSHPASS" | sudo -S true'

# CORRECT: pipe stdin locally; sudo -S consumes the first line, the rest goes to `bash -s`
( echo "$SSHPASS"; cat batch.sh ) | ssh -T -o BatchMode=yes catc@192.168.0.186 'sudo -S -p "" bash -s'
```

- Prefer `ssh -T -o BatchMode=yes catc@192.168.0.186 '<script>'`; batch remote work into one script per call.
- Long remote ops (dnf, image downloads): `run_in_background: true`, then read the task output file.

## Common commands

```sh
# Credentials (must be sourced locally first; never printed)
set -a && . ./.ssh-env && set +a

# Render cloud-init user-data + build NoCloud seed ISO (remote secrets)
./scripts/build-seed.sh

# 15-minute steady-state sample of host + guest (guest IP is DHCP; update if it moved)
./scripts/monitor.sh 192.168.0.172 15

# Inventory guest + host + benchmarks (installs/removes iperf3; runs from laptop)
./scripts/collect-ubuntu24-info.sh

# NUMA benchmark suite (run INSIDE guest as root): ./numa-bench.sh <label> <outdir>

# Mac-side tunnel to Cockpit and the CatC installer (no password in the script)
./scripts/mac-tunnel-cockpit-catc.sh start    # stop | status
```

Unattended root jobs on the DL360 (nohup/setsid don't survive SSH disconnect there) must be
launched with `systemd-run --unit=… --collect`, staging the script in `/usr/local/sbin`.

## Current guest NUMA configuration (Option B; re-applied 2026-11-02 on the rebuilt host)

The running `ubuntu24` domain uses **Option B** (Cisco-style pinning): 4 guest NUMA cells,
strict per-node memory, 40 `<vcpupin>` entries mapping vCPU 0-9→host node 0 CPUs, 10-19→node 1,
20-29→node 2, 30-39→node 3; `migratable='off'`. Guest sees `NUMA node(s): 4`. Do not revert
to Option A without re-running `scripts/numa-bench.sh` and checking the A/B reports in `docs/`.
The live XML is the source of truth: `virsh -c qemu:///system dumpxml ubuntu24 | grep ...`.

## KVM / Cockpit facts (built 2026-10-29; **host OS + guest fully rebuilt 2026-11-02** after the RAID6 re-install — see `ubuntu-vm-setup-20261102-*-rebuild-raid6.md`)

- Installed: qemu-kvm 10.1, libvirt 11.10 (**modular daemons** — manage `virtqemud`/`virtnetworkd`/`virtstoraged`, not monolithic `libvirtd`), virt-install 5.1, libguestfs-tools, cockpit 356 + cockpit-machines.
- Services: `virtqemud/virtnetworkd/virtstoraged` + `cockpit.socket` enabled; firewalld has the `cockpit` service.
- Desktop: the DL360 **does** have a monitor attached and runs GNOME on Wayland (GDM on tty2) — graphics via the integrated Matrox MGA G200eH3 (iLO/BMC video). Do not assume it is headless.
- `virt-manager` is **not installable on Rocky 10** (removed upstream in RHEL 10; absent from AppStream *and* EPEL 10 — dnf has no match). GUI = **Cockpit at https://192.168.0.186:9090** (Virtual Machines page), or `virt-manager` on a workstation with a configured SSH alias against `qemu+ssh://rocky-dl360/system`.
- The `ubuntu24` guest has **no Cockpit of its own** (fresh 2026-11-02 cloud-init installs only qemu-guest-agent + sshd).
- VM images live in `/var/lib/libvirt/images/` on the DL360.
- VT-x is enabled; VT-d/IOMMU is **not** (fine unless doing PCI passthrough).
- **Current guest (rebuilt 2026-11-02): `ubuntu24`** — Ubuntu 24.04 LTS headless cloud image, 40 vCPU
  (2×10×2), 48 GiB, 200 GiB thin qcow2, admin `catc_ubuntu_kvm` (sudo, key **and** password
  SSH, persists reboots), autostart enabled, serial console only; DHCP last seen `192.168.0.172`.
- **LAN networking is now bridged**: `br0` over `ens1f2`, host uses `192.168.0.186` via
  cloned MAC; the guest DHCPs from the router on 192.168.0.0/24 and is reachable from every
  LAN host *and* from Rocky. The NAT network `default`/`virbr0` still exists but is unused.
- `virsh net-dhcp-leases default` is **not** how to find the guest address any more — use
  `virsh -c qemu:///system domifaddr ubuntu24 --source agent` or `ip neigh … | grep 52:54:00:24:00:24`.
- The guest NIC MAC is fixed at `52:54:00:24:00:24` on purpose: a MAC baked into netplan went
  stale and silently killed DHCP on the previous guest.
- Host `sudo -n` does **not** work for `catc`; root actions need the stdin pattern below.
- `nohup`/`setsid` do not survive an SSH disconnect on this host — stage scripts in
  `/usr/local/sbin` and launch with `systemd-run --unit=… --collect`.

- `catc` is in the `libvirt` group, so plain `virsh ...` works over fresh SSH sessions.

## Catalyst Center guest and Mac tunnel (verified 2026-11-23)

- Domain `catc-va` was **running** (autostart enabled), MAC `52:54:00:ca:7c:01` on `br0`, address `192.168.0.105`. The QEMU guest agent was not connected, so `domifaddr --source agent` fails; use the bridge neighbour table. `ubuntu24` was also running.
- Installer **https://192.168.0.105:9004/install** returned the Day-0 page "Cisco Catalyst Center Virtual Appliance". Guest port **443 did not accept a connection**.
- From this Mac, off the TP-Link LAN, `scripts/mac-tunnel-cockpit-catc.sh` SSHes to `np104-tplink-ts` and binds only `127.0.0.1`:
  - `19090` → `192.168.0.186:9090` (Cockpit)
  - `19004` → `$CATC_IP:9004` (installer; default `192.168.0.105`)
  - `1443` → `$CATC_IP:443` (CatC UI)
- `CATC_IP` overrides the guest address. `start` / `stop` / `status` use `/tmp/mac-tunnel-cockpit-catc.pid`. If the LAN forwards from np104 do not stay up, the script retries with `ProxyJump` onto `catc@192.168.0.186` (`9090` via `127.0.0.1` on the DL360).
- Cockpit login user is `catc`. The password stays in `.ssh-env`. Do not put it in the script. On 2026-11-23 the session badge was "Limited access" and the Virtual Machines page still showed both guests Running.
- Screenshots: `monitor_reports/ui-20261123/cockpit-vms.png` and `catc-install.png`.

## Local backup to 600G SAS disk

- 600G SAS disk: `/dev/sda` (HPE EG000600JXLV), mounted at `/mnt/sas-share`
  (btrfs), owned by `grissom-sas:grissom-sas`.
- Project mirror on that disk: `/mnt/sas-share/rockylinux_remote`
  (created/maintained with `scripts/sync-to-sas.sh`). Localhost copy is canonical;
  sync **overwrites** the SAS copy (rsync `-aH --delete`).
- A Claude Code `PostToolUse` (Bash) hook in `.claude/settings.local.json` runs
  `scripts/run-on-git-sync.sh`, which only invokes `scripts/sync-to-sas.sh` when
  the Bash command contains `git sync`. Project-scoped only.

## Directory layout

- `vm-ubuntu26/` — retired guest's cloud-init and seed (kept for history).
- `cloud-init/` — live cloud-init `meta-data` and `user-data.template`; the rendered
  `user-data` and `seed-ubuntu24.iso` are git-ignored (they contain the password).
- `scripts/` — `build-seed.sh`, `br0-switch.sh`, `br0-rollback.sh`, `monitor.sh`,
  `monitor_kvm_vm.sh`, `collect-ubuntu24-info.sh`, `install_ubuntu_24_kvm.sh`,
  `numa-bench.sh`, `sync-to-sas.sh`, `run-on-git-sync.sh`,
  `mac-tunnel-cockpit-catc.sh` (run on the Mac, not on the DL360).
- `docs/` — installation guideline, verification matrix, monitoring analysis, legacy notes,
  NUMA A/B report and optimization guideline.
- `archive/` — XML/inventory of the removed `ubuntu26` domain and the A/B NUMA backups.
- `archive/` — XML/inventory of the removed `ubuntu26` domain.
- `ubuntu-vm-setup-YYYY-MM-DD.md` — step-by-step setup/ops logs for work done on the DL360. Append new work there (or a fresh dated log) rather than editing history.
- `.ssh-env` — credential env, chmod 600.

## Host-side gotchas

- `~/.bash_profile` on the laptop must not `exec zsh -l` unconditionally — non-interactive login bash must survive (Claude Code's Bash tool, `bash -lc`). The exec is guarded by `[[ $- == *i* ]] && [ -t 0 ]`; keep that guard.
