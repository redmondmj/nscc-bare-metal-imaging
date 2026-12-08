# 04 — Autopilot Round-Trip & Fleet Automation

When teaching-lab machines remain registered in an institution's Windows Autopilot tenant, you can use a **two-VLAN switch** to move benches cleanly between institutional management and your isolated lab tenant — completely hands-free.

---

## Verified Round-Trip Flow

### Direction 1: Lab → Institution (Autopilot Return)
1. **Trigger wipe:** Send an Intune wipe from your lab tenant (or deploy an untouched `win11-plain` image via FOG if the disk has Linux or a broken OS).
2. **Move switch port to the Return VLAN** (where `ztd.dds.microsoft.com` and `cs.dds.microsoft.com` are **reachable**).
3. **Self-deploying Autopilot:** On reboot, Windows OOBE reaches Microsoft's Autopilot service, downloads the institution's profile, completes TPM attestation (`Device preparation`), installs institutional policies/certs/apps (`Device setup`), and lands on the institutional sign-in screen with **zero clicks**.
   - *Note:* If PXE is first in the bench's boot order, each reboot on the Return VLAN (which has no proxyDHCP) simply times out PXE after ~20–30s and falls through to local disk automatically.
4. **Cleanup:** Once the institution confirms device check-in, delete the stale device record from your lab Entra ID / Intune tenant.

### Direction 2: Institution → Lab (FOG Re-Image)
1. **Queue FOG Deploy** (`win11-base`) for the bench via the FOG REST API (`taskTypeID: 1`).
2. **Move switch port to the Imaging VLAN** (where FOG `dnsmasq` answers proxyDHCP and sinkholes Autopilot DNS to `0.0.0.0`).
3. **Reboot or Wake-on-LAN:** The bench PXE-boots into FOG, Partclone wipes Disk 0 and writes `win11-base` (~10 min), and `fog.lab-bootstrap` injects the WinRM bootstrap scripts.
4. **First boot (~5–7 min):** `unattend.xml` skips OOBE, `SetupComplete.cmd` opens WinRM HTTPS (with a fresh self-signed cert) and flips the network profile to Private.
5. **Ansible onboarding:** Run your `entra-join.yml` (using a fresh `<30-day` Windows Configuration Designer bulk-enrollment `.ppkg`) and `baseline.yml` playbooks.

---

## Secure Boot Considerations

- **With Secure Boot OFF:** Windows 11 only requires that Secure Boot be *supported* in firmware, not enabled. In our testing, institutional Self-Deploying Autopilot TPM attestation (`Securing your hardware`) **succeeded with Secure Boot disabled** — meaning you never need to toggle Secure Boot between tenants.
- **If Secure Boot ON is ever required:** FOG 1.6 includes a built-in **`Enroll Secure Boot`** host task. Run it once per bench while Secure Boot is off to enroll your FOG server's MOK signing certificate alongside Microsoft's certificates, then re-enable Secure Boot. Because `dnsmasq` already serves `secureboot/snponly-shimx64.efi`, FOG PXE/FOS continues working hands-free with Secure Boot permanently enabled.

---

## Making Wake-on-LAN Reliable on Dell Hardware

On Dell OptiPlex workstations, **BIOS Deep Sleep Control** cuts power to the NIC in S5 (powered off) even when Wake-on-LAN is enabled — causing WOL magic packets to fail.

If you have the UEFI admin password, push **Dell Command | Configure (`cctk.exe`)** via Ansible across the entire room in one shot (zero desk visits):

```powershell
# Example Dell Command | Configure flags
cctk.exe --ValSetupPwd="<UEFI_PASSWORD>" --deepsleepctrl=disable
cctk.exe --ValSetupPwd="<UEFI_PASSWORD>" --wakeonlan=lanonly
cctk.exe --ValSetupPwd="<UEFI_PASSWORD>" --secureboot=disable
```

Pair this with running `wakeonlan` directly from the FOG VM on the imaging VLAN so magic packets stay Layer 2 local (no cross-VLAN directed broadcast required).

---

## FOG Client + Snapins vs. Ansible

If you also install the **FOG Client** on lab Windows benches, divide responsibilities cleanly so tools don't conflict:

| Responsibility | Best Owner | Why |
|---|---|---|
| Auto-reboot running Windows into FOG Capture/Deploy/Wipe tasks | **FOG Client** | Polls FOG every ~60s and reboots straight to PXE even if WinRM is unreachable |
| Automatic hostname assignment (`LAB-XX`) & nightly shutdowns | **FOG Client** | Built-in Hostname Changer & Power Management |
| Break-glass WinRM repair | **FOG Snapin** | Push a one-off script from FOG UI if WinRM ever breaks |
| OS baseline, drift snapshots, software manifest, Entra join | **Ansible** | Git-tracked, idempotent, SHA-256 verified |

> **Sysprep warning:** If you ever install the FOG Client *inside* a golden image before `sysprep`, disable `FOGService` first and re-enable it in `SetupComplete.cmd` — otherwise FOG Client may reboot the machine mid-OOBE. Installing the FOG Client from `SetupComplete.cmd` (or Ansible) after OOBE avoids this entirely.
