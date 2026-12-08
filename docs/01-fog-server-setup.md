# 01 — FOG Server & Network Setup

This guide covers standing up a dedicated **FOG Project 1.6** VM on Proxmox with **`dnsmasq` proxyDHCP** and a **per-VLAN Autopilot DNS sinkhole** on a UniFi network.

---

## 1. Why a Dedicated VM (Not a Shared Docker Host)

- **L2 broadcast adjacency:** `dnsmasq` proxyDHCP must sit directly on the imaging VLAN's broadcast domain.
- **Storage footprint:** Each sysprepped Windows 11 image is ~25–45 GB compressed; plan for at least **250–500 GB** thin-provisioned.
- **Native services:** FOG relies on TFTP, NFS, Apache/PHP-FPM, MariaDB, and UDPCast (multicast), which run cleanly and predictably on native Debian 12.
- **Bonus WOL relay:** Because the VM sits directly on the imaging VLAN, installing `wakeonlan` lets it send L2 magic packets directly to powered-off benches without cross-VLAN directed broadcast routing.

### Recommended VM Specs (Proxmox)
- **OS:** Debian 12 (Bookworm) netinst — minimal install (`SSH server` + `standard system utilities` only; no desktop environment, no `web server` task)
- **vCPU / RAM:** 2 vCPU, 4 GB RAM
- **Disk:** 250–500 GB thin-provisioned (use **All files in one partition** so `/images` gets the full disk, not a tiny `/` while `/home` takes the rest)
- **NIC:** VirtIO on a VLAN-aware trunk bridge (e.g. `vmbr2`) with **VLAN Tag = `<IMAGING_VLAN>`** (e.g. `21`)
- **QEMU Guest Agent:** Enabled on the VM + `apt install -y qemu-guest-agent` inside Debian

---

## 2. Network & UniFi Configuration

### Create the Isolated Imaging VLAN
Create a dedicated corporate VLAN for the imaging lab (leaving existing lab VLANs untouched):
- **Name:** `Lab-Imaging` (example)
- **VLAN ID:** `21`
- **Gateway / Subnet:** `10.21.0.1/24`
- **DHCP Range:** `10.21.0.50` – `10.21.0.250` *(reserves `.2`–`.49` for the FOG server and static bench reservations)*
- **IGMP Snooping:** Enabled *(required for FOG multicast)*
- **DHCP DNS Server:** Leave default during initial Debian/FOG install, then switch to **`10.21.0.5`** (the FOG server) once `dnsmasq` is running.

### Static IP & DNS
1. Reserve `10.21.0.5` for the FOG VM's MAC in UniFi and configure static addressing in `/etc/network/interfaces` on the FOG VM (`address 10.21.0.5/24`, `gateway 10.21.0.1`).
2. Keep `/etc/resolv.conf` on the FOG VM itself pointed at upstream DNS (`10.21.0.1` / `1.1.1.1`) so the FOG server never depends on its own `dnsmasq`.
3. Create a static DNS A record (e.g. `fog.lab.example` → `10.21.0.5`) in both UniFi DNS and `dnsmasq`.

### Firewall Rules (Zone-Based Firewall)
If your imaging VLAN is placed in an isolated firewall zone (where inter-VLAN traffic is blocked by default), add targeted allow rules for TCP `22, 80, 443` to `10.21.0.5` from:
- Your **Ansible control node** (for FOG REST API calls)
- Your **instructor workstation / admin subnet** (for the FOG Web UI and SSH)
- Your **VPN zone** (if administering remotely)

Also ensure your Ansible control node can reach TCP `5986` (WinRM HTTPS) into the imaging VLAN.

---

## 3. Unattended FOG 1.6 Installation

Clone FOG `stable` and install with **DHCP disabled** (`dodhcp='N'`, `bldhcp='0'`):

```bash
sudo apt-get update && sudo apt-get install -y git curl wakeonlan
sudo git clone --depth 1 -b stable https://github.com/FOGProject/fogproject.git /opt/fogproject
cd /opt/fogproject/bin
sudo ./installfog.sh
```

> **Note on FOG 1.6 `.fogsettings`:** FOG 1.6 uses `DB_host`, `DB_user`, and `DB_password` in `/opt/fog/.fogsettings` (replacing legacy `snmysql*` keys). If automating with `-y`, make sure `DB_host='localhost'` and `DB_user='fogmaster'` are populated and granted privileges on the `fog` database before schema deployment.

### Secure Boot Netboot Chain in FOG 1.6
FOG 1.6 automatically mints a local PKI CA and stages a signed UEFI boot chain under `/tftpboot/secureboot/`:
- **BIOS / Legacy:** `undionly.kkpxe`
- **32-bit UEFI:** `i386-efi/snponly.efi`
- **64-bit UEFI:** `secureboot/snponly-shimx64.efi` *(boots cleanly whether Secure Boot is enabled or disabled)*
- **ARM64 UEFI:** `secureboot/arm64-efi/snponly-shimaa64.efi`

### Post-Install Web UI Steps
1. Open `https://<fog-ip>/fog/management` (default credentials: `fog` / `password`) and **change the password immediately**.
2. Enable the REST API:
   - **FOG Configuration → FOG Settings → API Settings:** enable `FOG_API_ENABLED` and copy the **System API Token**.
   - **Users → `fog` → API Settings:** generate/copy the **User API Token**.
3. Test the API from your control node:
   ```bash
   curl -sk \
     -H "fog-api-token: $FOG_API_TOKEN" \
     -H "fog-user-token: $FOG_USER_TOKEN" \
     https://fog.lab.example/fog/system/info
   ```

---

## 4. `dnsmasq` proxyDHCP + Per-VLAN Autopilot DNS Block

Install `dnsmasq` and `dnsutils` on the FOG VM and deploy [`templates/dnsmasq-fog.conf.example`](../templates/dnsmasq-fog.conf.example) to `/etc/dnsmasq.d/fog-lab.conf`:

```bash
sudo apt-get install -y dnsmasq dnsutils
sudo dnsmasq --test
sudo systemctl enable --now dnsmasq
```

### Verify Before Pointing VLAN DHCP DNS to FOG
```bash
# Should return 0.0.0.0:
dig +short @10.21.0.5 ztd.dds.microsoft.com
dig +short @10.21.0.5 cs.dds.microsoft.com

# Should resolve normally:
dig +short @10.21.0.5 microsoft.com
```

Once verified, update the imaging VLAN's DHCP settings in UniFi to hand out **`10.21.0.5`** as its DNS server. Only clients on that VLAN receive the Autopilot sinkhole; all other VLANs remain unaffected.
