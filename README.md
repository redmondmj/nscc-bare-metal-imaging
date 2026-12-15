# Bare-Metal Lab Imaging with FOG 1.6 & Autopilot Round-Trip

An on-premises, hands-off bare-metal imaging architecture for teaching labs using **FOG Project 1.6**, **`dnsmasq` proxyDHCP**, **per-VLAN DNS Autopilot isolation**, **FOG `postdownloadscripts`**, and **Ansible**.

Designed for shared IT/Systems Administration hardware that must support:
- Frequent bare-metal OS installs, student deployment labs (WDS, ConfigMgr, Linux PXE), and rapid classroom resets.
- Clean **round-trip switching** between an isolated teaching lab tenant and an institution's Windows Autopilot / Intune management — without visiting desks or toggling Secure Boot.

---

## Architecture Overview

```
                         Institution / Internet Uplink
                                       │
                        ┌──────────────┴──────────────┐
                        │     Lab Gateway / UniFi     │
                        │    Zone-Based Firewall      │
                        └──────┬───────────────┬──────┘
                               │               │
         Return VLAN (e.g. VLAN 20)      Isolated Imaging VLAN (e.g. VLAN 21)
         Autopilot REACHABLE             Autopilot BLOCKED (via FOG dnsmasq DNS)
         Other labs & VMs unchanged      Only imaging-lab benches live here
                                               │
                                 ┌─────────────┴─────────────┐
                                 │  FOG 1.6 VM (Debian 12)   │
                                 │  • proxyDHCP (no leases)  │
                                 │  • DNS sinkhole (VLAN 21) │
                                 │  • Signed UEFI shim/iPXE  │
                                 │  • postdownloadscripts    │
                                 │  • WOL relay              │
                                 └───────────────────────────┘
```

### Key Design Decisions
1. **Isolated Imaging VLAN (`VLAN 21`) instead of modifying shared lab VLANs:** Only the bare-metal lab benches sit on the isolated VLAN. Other teaching labs and student VMs remain completely untouched with Autopilot reachable.
2. **Per-VLAN Autopilot DNS sinkhole via `dnsmasq`:** Because the lab hardware stays registered in the institution's Windows Autopilot tenant, any fresh Windows OOBE that reaches Microsoft's Autopilot endpoints (`ztd.dds.microsoft.com`, `cs.dds.microsoft.com`) will automatically re-enroll into the institution's tenant. Pointing only the imaging VLAN's DHCP DNS to the FOG VM's `dnsmasq` sinkholes those two domains to `0.0.0.0` on that VLAN alone.
3. **Two-network Autopilot switch:**
   - **To Institution:** Move the bench's switch port to the Return VLAN (Autopilot reachable) and trigger an Intune wipe (or deploy an untouched `win11-plain` image). Self-deploying Autopilot re-enrolls the bench hands-free.
   - **To Lab:** Move the bench's switch port to the Imaging VLAN (Autopilot blocked), queue a FOG Deploy of `win11-base`, and reboot/WOL. `unattend.xml` skips OOBE, `postdownloadscripts` injects the WinRM bootstrap, and Ansible rejoins the lab tenant and applies the baseline.
4. **No secrets baked into 40+ GB images:** FOG `postdownloadscripts` mounts the deployed NTFS partition in Linux (`ntfs-3g`) right after Partclone finishes and injects `Bootstrap-WinRM-Ansible.ps1` + `SetupComplete.cmd`. Updating scripts or rotating credentials takes seconds without ever re-capturing the golden image.
5. **FOG 1.6 Secure Boot MOK support:** Institutional Intune compliance (including silent BitLocker encryption) requires Secure Boot **ON**. FOG 1.6 stages a signed UEFI boot chain (`secureboot/snponly-shimx64.efi`) and a one-time `Enroll Secure Boot` MOK task so both FOG imaging and institutional compliance work 100% hands-free with Secure Boot permanently enabled.

---

## Documentation

| Guide | What it covers |
|---|---|
| [01 — FOG Server & Network Setup](docs/01-fog-server-setup.md) | Dedicated Debian 12 VM on Proxmox, unattended FOG 1.6 install, `dnsmasq` proxyDHCP + Autopilot DNS sinkhole, UniFi VLAN & firewall rules |
| [02 — Windows 11 Capture & Sysprep](docs/02-windows-capture-sysprep.md) | BitLocker decryption, dual-NVMe considerations, `dsregcmd /leave`, Win11 24H2 Reserved Storage (`0x800F0975`) & per-user AppX blockers, `unattend.xml` |
| [03 — FOG Postdownload Scripts](docs/03-postdownloadscripts.md) | Injecting WinRM bootstrap scripts via `ntfs-3g` at deploy time, scoping by image name, and fixing the post-sysprep WinRM HTTPS certificate TLS reset |
| [04 — Autopilot Round-Trip & Fleet Automation](docs/04-autopilot-roundtrip.md) | Verified self-deploying Autopilot return, Secure Boot MOK enrollment, Dell BIOS Deep Sleep / WOL (`DellBIOSProvider`), and FOG Client vs. Ansible |
| [05 — VM PXE Testing (Proxmox, Hyper-V, VirtualBox)](docs/05-vm-pxe-testing.md) | Testing FOG PXE deployments on Proxmox VMs and nested desktop hypervisors |

## Templates

Sanitized, ready-to-adapt configuration files live in [`templates/`](templates/):
- [`dnsmasq-fog.conf.example`](templates/dnsmasq-fog.conf.example) — proxyDHCP (BIOS + UEFI x64/ARM64/x86) + Autopilot DNS sinkhole
- [`fog.lab-bootstrap.sh`](templates/fog.lab-bootstrap.sh) — FOG `postdownloadscript` for NTFS script injection
- [`unattend.xml.example`](templates/unattend.xml.example) — Hands-free Windows 11 OOBE answer file
- [`SetupComplete.cmd.example`](templates/SetupComplete.cmd.example) — First-boot WinRM bootstrap runner (self-cleaning)
- [`Bootstrap-WinRM-Ansible.ps1`](templates/Bootstrap-WinRM-Ansible.ps1) — WinRM HTTPS + local service account bootstrap (with post-sysprep cert recreation & NTLM fixes)
- [`dell-bios-wol.yml`](templates/dell-bios-wol.yml) — Ansible playbook to disable Dell Deep Sleep, enable Wake-on-LAN, and turn off Fast Startup via `DellBIOSProvider`

## License

MIT — adapt freely for your own lab environment.
