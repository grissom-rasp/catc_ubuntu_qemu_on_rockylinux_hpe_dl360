# Cisco C9410R Management-Port Access — User Guide

How to bring up the management port of a Cisco Catalyst 9410R (C9410R), reach its CLI from this
macOS workstation over the local USB-Ethernet adapter, and locate / retrieve the IOS-XE image.

Companion session log:
[2026-12-08-104634-1-cisco-c9410-en7-mgmt-pnp-discovery-log.md](2026-12-08-104634-1-cisco-c9410-en7-mgmt-pnp-discovery-log.md).

## 0. Topology

```
macOS workstation                     Cisco C9410R (supervisor MGMT port)
  en7  192.168.1.10/24  <──cable──>  GigabitEthernet0/0  192.168.1.1/24
  USB Ethernet "USB 10/100/1G/2.5G LAN"   (dedicated MGMT RJ45)
```

Point-to-point link, no switch in between. The C9410R management port is `GigabitEthernet0/0`
(always check the exact name — see Step 1).

## 1. Pre-requisites

- Physical console access to the C9410R (RJ45/USB console, **9600 8N1**, no flow control) via a
  USB-serial adapter + `minicom`/`screen`. A **factory-default** unit cannot be reached any other way
  (its HTTPS WebUI has no certificate and SSH is off).
- A strong local password to create for CLI login.
- For firmware retrieval: a TFTP or SCP server reachable from the switch. Easiest is the Mac itself
  at `192.168.1.10` (see Step 5).

## 2. Step 1 — Identify the management interface and current state

At the console:

```
enable
show ip interface brief
```

Find the MGMT port (normally **`GigabitEthernet0/0`**). Record its state — a factory-default unit
usually shows `unassigned` or `ip address dhcp`. If it is in a VRF, `show ip int brief` will show
`Mgmt-vrf` instead of the global table.

## 3. Step 2 — Set the management port to 192.168.1.1 and enable SSH

```
configure terminal
hostname C9410-MGMT
ip domain-name wkcd.local
crypto key generate rsa modulus 2048
username admin privilege 15 secret <YOUR-STRONG-PASSWORD>
interface GigabitEthernet0/0
 ip address 192.168.1.1 255.255.255.0
 no shutdown
 exit
ip ssh version 2
line vty 0 4
 login local
 transport input ssh
 exit
ip http server
ip http authentication local
ip http secure-server
end
write memory
```

Notes:

- `crypto key generate rsa` **must follow** `ip domain-name`; without a domain the command fails.
  Generating the key pair also repairs the previously broken HTTPS listener.
- Add `vrf forwarding Mgmt-vrf` under the interface **only if** Step 1 showed it in `Mgmt-vrf`.
- `write memory` persists the config and exits PnP mode.
- The console is your only path for this step — there is no network login on a default unit.

## 4. Step 3 — Verify from the Mac

```
ifconfig en7 | grep 'inet '            # expect 192.168.1.10
ping -c 3 192.168.1.1                  # expect replies
ssh admin@192.168.1.1                  # login with the password from Step 2
```

Once logged in:

```
show version
show inventory                        # confirm model + serial (e.g. FOX2646PNSK)
```

## 5. Step 4 — Locate the firmware on the switch

```
dir bootflash: | include 17.09.05
dir bootflash: | include cat9k
show boot
```

Expected image names for 17.9.5: the monolithic `cat9k_iosxe.17.09.05.SPA.bin`, plus (optionally)
the `*.17.09.05.SPA.pkg` set and `packages.conf`. Confirm integrity on the switch:

```
verify /sha512 bootflash:cat9k_iosxe.17.09.05.SPA.bin
```

## 6. Step 5 — Copy the image off the switch

Pick the transport that fits the image (~1.2–1.4 GB — USB or SCP is far faster than TFTP).

**Over SCP to the Mac** (Mac must run sshd; enable "Remote Login"):

```
copy bootflash:cat9k_iosxe.17.09.05.SPA.bin scp://<mac-user>@192.168.1.10/
```

**Over TFTP** (a TFTP server serving `cisco-firmware/iosxe-17.09.05/` on `192.168.1.10`):

```
copy bootflash:cat9k_iosxe.17.09.05.SPA.bin tftp://192.168.1.10/
```

**Via a USB stick inserted in the switch**:

```
copy bootflash:cat9k_iosxe.17.09.05.SPA.bin usbflash0:
```

Then verify the retrieved file locally (size + `sha512`), and stage it in
`cisco-firmware/iosxe-17.09.05/`. If a relay copy is wanted, rsync it to `~/fw/iosxe-17.09.05/`
on the Kali relay (VLAN-40 addressing per `kali_remote_relay_server/CLAUDE.md`).

## 7. Troubleshooting

| Symptom | Cause | Action |
| --- | --- | --- |
| `ping 192.168.1.1` fails, ARP `(incomplete)` | mgmt port not configured / still PnP | Do Step 2 at the console |
| Device DHCP-DISCOVERs (vendor-class `ciscopnp`) | factory-default, in PnP mode | Configure at console; `write memory` exits PnP |
| HTTP `/webui/` redirects to HTTPS but HTTPS fails | no PKI cert | Generate RSA key (Step 2) repairs HTTPS |
| HTTPS: `tlsv1 alert internal error`, "no peer certificate" | trustpoint/cert not provisioned | Same — generate crypto keys |
| Port 22 closed after config | SSH or RSA key not enabled | Check `ip ssh version 2`, `transport input ssh`, `crypto key generate rsa` |
| `crypto key generate rsa` errors | `ip domain-name` not set | Set hostname + domain first |
| `en7` shows `192.168.1.10` but no link | cable/adapter | Confirm `status: active`, `media: 1000baseT` in `ifconfig en7` |

## 8. Safety

- Confirm the unit on the wire is genuinely the intended C9410R **before** `write memory` — a
  factory-default unit in PnP mode is easy to mis-identify.
- Never place real passwords on a command line or in a file; enter them at the switch prompt.
- Do not point `copy` at an unverified third-party mirror.
