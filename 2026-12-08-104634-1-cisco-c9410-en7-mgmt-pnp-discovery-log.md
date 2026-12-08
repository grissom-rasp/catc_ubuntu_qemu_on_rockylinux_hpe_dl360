# WKCDA / Cisco C9410R — en7 (USB-Ethernet) to Management Port: PnP Discovery — Session Log

| Field | Value |
| --- | --- |
| Exported | 2026-12-08 10:46 HKT (Asia/Hong_Kong) |
| Host | grissom macOS workstation |
| Branch | `solarwind-nms-dcs` |
| Interface | `en7` — USB Ethernet ("USB 10/100/1G/2.5G LAN"), MAC `00:e0:4c:46:00:a0`, `192.168.1.10/24` |
| Target | Cisco Catalyst 9410R (C9410R) management port, expected at `192.168.1.1` |
| Trigger | User: "find the firmware 17.09.05 through the local USB-Ethernet port eth7 to the management port 192.168.1.1 of the Cisco C9410R CLI terminal" |
| Outcome | **Blocked** — no CLI reachable on this link; device is a factory-default Catalyst in PnP mode, not a configured switch at `192.168.1.1`. No switch configuration was changed. |

## 1. Objective

Use the local USB-Ethernet port (`en7`, user says `eth7`) to reach the Cisco C9410R
management port at `192.168.1.1`, log into its CLI, and locate / retrieve IOS-XE **17.09.05**;
ultimately to place it in both `cisco-firmware/iosxe-17.09.05/` (local) and the relay
`~/fw/iosxe-17.09.05/`.

## 2. Environment

- `en7`: `flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST>`, `inet 192.168.1.10 netmask 0xffffff00`,
  `inet6 fe80::91:b70a:1a17:9c28%en7`, `inet 169.254.29.75`, `media: autoselect (1000baseT <full-duplex>)`,
  `status: active`.
- Link is **point-to-point** to a single Cisco device (only one non-self MAC observed; no STP BPDUs,
  so no intermediate switch).
- `en7` also carried stale, non-functional routes to `192.168.20-27/30/100` via an unreachable
  gateway `192.168.250.1` (the gateway is off-link, so traffic leaked out the default route).

## 3. Evidence collected

### 3.1 Management address `192.168.1.1` — no device
- `ping -c 3 192.168.1.1` → `100.0% packet loss`, `sendto: No route to host`.
- `arp -an | grep en7` → `? (192.168.1.1) at (incomplete) on en7 ifscope [ethernet]`.
- Prior full-subnet sweep `nmap -sn -e en7 -PR 192.168.1.0/24` → 0 hosts up.
- Conclusion: nothing answers on `192.168.1.1`; the expected management address is not on this link.

### 3.2 The one device that IS on the link (IPv6 link-local)
- `ping6 fe80::a611:bbff:feb1:64e%en7` → 2/2 replies (~0.6–1.9 ms).
- `ndp -an` → `fe80::a611:bbff:feb1:64e%en7  a4:11:bb:b1:6:4e  en7`.
- MAC `a4:11:bb:b1:06:4e` → OUI `A411BB` = **Cisco Systems**.
- EUI-64 of the LL address matches the device MAC (`a6:11:bb…` from `a4:11:bb…`).

### 3.3 Device identity from an inline DHCP capture (`tcpdump -i en7 -vvv`)
The device broadcasts DHCP DISCOVER (`0.0.0.0:68 > 255.255.255.255:67`) and IPv6 Router Solicitations:

```
DHCP-Message (53): Discover
Client-ID (61), length 12: "FOX2646PNSK"        # Cisco serial number
Hostname (12), length 6: "Switch"              # factory-default hostname
Vendor-Class (60), length 8: "ciscopnp"        # Cisco PnP / zero-touch provisioning
Parameter-Request (55): Subnet-Mask(1), TFTP(66), Domain-Name-Server(6), Domain-Name(15),
                        Netbios-Name-Server(44), Default-Gateway(3), BF(67), Hostname(12),
                        Static-Route(33), TFTP-Server-Address(150), Vendor-Option(43), Unknown(125)
Unknown (124), length 12: 9,117850937,875638866
```

An IOS-XE switch that is **fully configured with a static management IP** does not DHCP-discover.
This capture proves the unit is **factory-default and in PnP mode**.

### 3.4 Service map on the link-local address
Per-port TCP probe (nmap IPv6 scanning against a scoped LL address fails; `nc -z` used instead):

| Port | State | Notes |
| --- | --- | --- |
| 22 (SSH) | closed | no CLI |
| 23 (Telnet) | closed | |
| 80 (HTTP) | **open** | `Server: openresty`; `GET /` → 200 with JS redirect to `/webui/` |
| 443 (HTTPS) | **open but broken** | TLS handshake fails (see below) |
| 830 (NETCONF) | closed | |
| 8080 / 8443 / 1025 | closed | |

### 3.5 HTTP behaviour (port 80)
- `GET /` → `HTTP/1.1 200 OK`, `Server: openresty`, body:
  `<script>window.onload=function(){ url ='/webui/';window.location.href=url;}</script>`.
- `GET /webui/` → `HTTP/1.1 302 Moved Temporarily`,
  `Location: https://[fe80::a611:bbff:feb1:64e]:443/webui/`, with CSP/HSTS headers
  (`connect-src 'self' ws://[…] ws://[…]:80 wss://[…] https://api.cisco.com`).
- `HEAD /` → `HTTP/1.1 401 Unauthorized`, realm `level_15_access`.
- `GET /restconf/...` → `HTTP/1.1 404 Not Found` (RESTCONF not served over HTTP).
- The WebUI force-redirects every path to HTTPS, so it is unusable unless TLS works.

### 3.6 TLS on port 443 — broken
```
openssl s_client -connect [fe80::a611:bbff:feb1:64e%en7]:443 -tls1_2  → tlsv1 alert internal error (alert 80)
openssl s_client -connect [fe80::a611:bbff:feb1:64e%en7]:443 -tls1_3  → tlsv1 alert internal error (alert 80)
```
Both handshakes abort with a **server-sent alert 80**, the peer offers **no certificate**, and no
cipher is negotiated. This is consistent with a factory-default device whose PKI / `ip http
secure-server` trustpoint has not yet been provisioned.

## 4. Findings

1. The management address `192.168.1.1` has **no device** behind `en7`.
2. The unit on the link is a **factory-default Cisco Catalyst in PnP mode** — serial `FOX2646PNSK`,
   default hostname `Switch`, vendor-class `ciscopnp`.
3. It has **no IPv4 address** (it is the DHCP-DISCOVERing client), only the IPv6 link-local
   `fe80::a611:bbff:feb1:64e%en7`.
4. Its only services are an **IOS-XE WebUI on HTTP/80** (redirects to HTTPS) and an **HTTPS listener
   whose TLS is broken**. SSH / NETCONF / Telnet are closed.
5. Therefore **no CLI or web management surface is reachable**, and the firmware cannot be pulled
   from this unit over this link.
6. This matches the still-pending **Task B** of the prior session
   ([2026-12-08-013719-1-cisco-c9410-iosxe-179-download-mgmt-downgrade.txt](2026-12-08-013719-1-cisco-c9410-iosxe-179-download-mgmt-downgrade.txt))
   — "Set the management port to 192.168.1.1" was never executed, so the unit is still at defaults.

## 5. Conclusion

The requested path (en7 → C9410R management port `192.168.1.1`) is not available as-is. The device
present is unconfigured and exposes no login surface. A **console configuration** of the management
port is required before any SSH/web access (and any firmware retrieval) is possible.

## 6. Decision / next steps

- User selected: **Console-config the mgmt port** — set `GigabitEthernet0/0` to `192.168.1.1/24`,
  create a local user, enable SSH (and generate the RSA key, which also repairs the HTTPS listener)
  at the console.
- After the config is saved: retry over `en7` (`ping 192.168.1.1` → `ssh admin@192.168.1.1`), then
  run `show version` and `dir bootflash: | include 17.09.05` to confirm the image and hardware state.
- See the companion guide:
  [2026-12-08-104634-2-cisco-c9410-mgmt-port-userguide.md](2026-12-08-104634-2-cisco-c9410-mgmt-port-userguide.md).

## 7. Constraints honoured

- **No switch configuration was changed** by this session.
- Credentials were used only at use-time and are **not recorded** in this file or the guide.
- No third-party / unverified firmware mirror was contacted; nothing was downloaded or fabricated.

## 8. References

- Prior session export:
  [2026-12-08-013719-1-cisco-c9410-iosxe-179-download-mgmt-downgrade.txt](2026-12-08-013719-1-cisco-c9410-iosxe-179-download-mgmt-downgrade.txt)
- Local firmware staging (17.09.05 image not yet present):
  `cisco-firmware/iosxe-17.09.05/README.txt`
- Relay/VLAN-40 addressing rules:
  `kali_remote_relay_server/CLAUDE.md`
