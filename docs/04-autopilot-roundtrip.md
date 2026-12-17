# 04 — Autopilot Round-Trip & Fleet Automation

When teaching-lab machines remain registered in an institution's Windows Autopilot tenant, you can use a **two-VLAN switch** to move benches cleanly between institutional management and your isolated lab tenant — completely hands-free.

---

## Verified Round-Trip Flow

### Direction 1: Lab → Institution (Autopilot Return)
1. **Trigger wipe:** Send an Intune wipe from your lab tenant — **or trigger a remote reset directly over WinRM** (even on an unenrolled Windows 11 machine!) by invoking `MDM_RemoteWipe.doWipeMethod` as `NT AUTHORITY\SYSTEM` via CIM (`root\cimv2\mdm\dmmap`, `ParentID='./Vendor/MSFT'`, `InstanceID='RemoteWipe'`, `param=''`). If the disk has Linux or a broken OS, deploy an untouched `win11-plain` image via FOG instead.
2. **Move switch port to the Return VLAN** (where `ztd.dds.microsoft.com` and `cs.dds.microsoft.com` are **reachable**).
3. **Self-deploying Autopilot:** On reboot, Windows OOBE reaches Microsoft's Autopilot service, downloads the institution's profile, completes TPM attestation (`Device preparation`), installs institutional policies/certs/apps (`Device setup`), applies the institutional hostname, and lands on the sign-in screen with **zero clicks**.
   - *Note:* If PXE is first in the bench's boot order, each reboot on the Return VLAN (which has no proxyDHCP) simply times out PXE after ~20–30s and falls through to local disk automatically.
   - *Fleet-scale OOBE/ESP observations (23 simultaneous resets):*
     - Roughly ~40% of benches paused on the OOBE **Network Connection** screen (showing *Connected*) waiting for a single **Continue** click — a quick 2-minute walk-through ~20 minutes after triggering the wipe clears them.
     - A small handful (~10–15%) hit the **Enrollment Status Page (ESP) timeout** during *Device setup* under concurrent app-download load; clicking **Continue anyway** sends them straight to the sign-in screen while Intune finishes remaining apps/policies in the background. Staggering wipes in batches of 8–10 benches reduces ESP contention.
   - *Defender note:* A fresh local-reinstall Autopilot reset may initially report `AntivirusSignatureAge = 4294967295` (`0xFFFFFFFF`, no signatures loaded) and `RealTimeProtectionEnabled = False` until Defender pulls its first signature update (`Update-MpSignature` + `Set-MpPreference -DisableRealtimeMonitoring $false`) and Intune syncs.
4. **Cleanup:** Once the institution confirms device check-in and compliance, delete the stale device record from your lab Entra ID / Intune tenant.

### Direction 2: Institution → Lab (FOG Re-Image)
1. **Queue FOG Deploy** (`win11-base`) for the bench via the FOG REST API (`taskTypeID: 1`).
2. **Move switch port to the Imaging VLAN** (where FOG `dnsmasq` answers proxyDHCP and sinkholes Autopilot DNS to `0.0.0.0`).
3. **Reboot or Wake-on-LAN:** The bench PXE-boots into FOG **with Secure Boot enabled** (via FOG 1.6's enrolled MOK), Partclone wipes Disk 0 and writes `win11-base` (~10 min), and `fog.lab-bootstrap` injects the WinRM bootstrap scripts.
4. **First boot (~5–7 min):** `unattend.xml` skips OOBE, `SetupComplete.cmd` opens WinRM HTTPS (with a fresh self-signed cert + `LocalAccountTokenFilterPolicy = 1`) and flips the network profile to Private.
5. **Ansible onboarding:** Run your `entra-join.yml` (using a fresh `<30-day` Windows Configuration Designer bulk-enrollment `.ppkg`) and `baseline.yml` playbooks.

---

## Secure Boot & FOG 1.6 MOK Enrollment (Required for Intune Compliance)

While Windows 11 and Self-Deploying Autopilot TPM attestation (`Securing your hardware`) will complete with Secure Boot disabled, **standard institutional Intune Compliance Policies require Secure Boot ON** — and **Intune silent BitLocker encryption (PCR7)** will also fail compliance until Secure Boot is enabled.

**Proven solution — keep Secure Boot permanently ON using FOG 1.6's MOK enrollment:**
1. **With Secure Boot temporarily OFF**, queue FOG 1.6's built-in **`Enroll Secure Boot`** task (`taskTypeID: 25`) for the bench.
   - *Fleet tip:* Temporarily set `sbmokpw=<8-char-pin>` in FOG's global kernel arguments (`FOG_KERNEL_ARGS`) so every bench uses the same confirmation PIN instead of unique per-machine passwords. Clear `sbmokpw` once enrollment is complete.
2. **Reboot into PXE:** FOG stages the MOK enrollment request in UEFI NVRAM (`sbenrollvia: mok-pending`) and reboots.
3. **Confirm at the blue MOK Manager screen:** Right after PXE loads `secureboot/snponly-shimx64.efi`, press any key during the 10-second `Press any key to perform MOK management` prompt → **Enroll MOK → Continue → Yes** → enter the PIN → **Reboot**.
   - *Gotcha:* If you miss the 10-second countdown, `shim` clears the pending request (leaving only *Enroll key from disk* on subsequent boots) — simply re-queue Task `25` in FOG and reboot.
4. **Turn Secure Boot permanently ON** (in BIOS or remotely via `DellBIOSProvider`).
5. **Result:** Because `dnsmasq` serves FOG 1.6's signed `secureboot/snponly-shimx64.efi` chain, **both FOG PXE/FOS imaging and institutional Intune compliance (Secure Boot + BitLocker) work 100% hands-free with Secure Boot permanently enabled.**

---

## Making Wake-on-LAN Reliable on Dell Hardware

On Dell Precision / OptiPlex workstations, **BIOS Deep Sleep Control (`S4AndS5`)** cuts power to the NIC in S5 even when Wake-on-LAN is enabled, and Windows **Fast Startup (hiberboot)** can also prevent clean S5 WOL.

Using Dell's official **`DellBIOSProvider`** PowerShell module (from PSGallery, zero separate MSI needed) over Ansible with your vaulted UEFI password:

```powershell
Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force | Out-Null
Install-Module -Name DellBIOSProvider -Force -AllowClobber
Import-Module DellBIOSProvider

# 1. Disable Deep Sleep FIRST (Dell BIOS rejects enabling WakeOnLan while DeepSleepCtrl is active)
Set-Item -Path DellSmbios:\PowerManagement\DeepSleepCtrl -Value Disabled -Password $uefiPw
Start-Sleep -Seconds 2
Set-Item -Path DellSmbios:\PowerManagement\WakeOnLan -Value LanOnly -Password $uefiPw

# 2. Disable Windows Fast Startup and enable NIC magic-packet wake
powercfg /h off
Get-NetAdapter | Where-Object { $_.Status -eq 'Up' } |
    Set-NetAdapterPowerManagement -WakeOnMagicPacket Enabled -ErrorAction SilentlyContinue
```

> **Two Dell quirks verified in testing:**
> 1. `DeepSleepCtrl` must be set to `Disabled` before `WakeOnLan` will accept `LanOnly` (a brief pause or second pass handles this cleanly).
> 2. Dell's embedded controller does not activate the new `DeepSleepCtrl` / `WakeOnLan` NVRAM settings until the **next BIOS POST** — reboot once after applying before testing S5 WOL.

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
