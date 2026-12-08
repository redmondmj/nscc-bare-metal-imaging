# 02 — Windows 11 Capture & Sysprep

Capturing a clean, generalizable Windows 11 24H2 image from live lab hardware has several real-world gotchas. Every step below was verified on Dell OptiPlex benches with dual NVMe drives.

---

## 1. Pre-Capture Checklist on the Reference Bench

Before running `sysprep`, place the reference bench on the **isolated imaging VLAN** (so Autopilot endpoints resolve to `0.0.0.0`) and verify:

### A. Decrypt BitLocker on the OS Volume
FOG's `Single Disk - Resizable` image type cannot shrink or cleanly capture a BitLocker-encrypted NTFS volume.

```powershell
# Check encryption state
manage-bde -status C:

# If BitLocker complains about stored auto-unlock keys for a secondary data volume:
manage-bde -autounlock -ClearAllKeys C:

# Start decryption (runs in background; ~5-10 min on NVMe)
manage-bde -off C:
```
Wait until `manage-bde -status C:` reports **`Conversion Status: Fully Decrypted`** (`0.0%`).

> **Dual-NVMe Note:** If the hardware has two physical NVMe drives (e.g., 1 TB OS drive + 256 GB secondary data drive), FOG's `Single Disk - Resizable` only captures the primary disk (`Disk 0`). You do not need to decrypt a secondary physical disk unless you plan to capture it as well.

### B. Disconnect from Entra ID / Intune
If the reference machine was joined to an Entra ID tenant, detach it before generalizing so stale tenant device identity is not baked into the image:

```powershell
dsregcmd /leave
```

> **Firewall note:** After `dsregcmd /leave` and a reboot on a new VLAN, Windows may classify the network profile as **Public**, blocking WinRM/ICMP. Flip it back with:
> ```powershell
> Get-NetConnectionProfile | Set-NetConnectionProfile -NetworkCategory Private
> ```

### C. Create the Image & Register the Host in FOG
You can register hosts and images directly via the FOG REST API (no desk visit required):

```bash
# Create a resizable Windows 10/11 image definition (osID=9, imageTypeID=1)
curl -sk -X POST \
  -H "fog-api-token: $FOG_API_TOKEN" \
  -H "fog-user-token: $FOG_USER_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"name":"win11-base","path":"win11-base","osID":9,"imageTypeID":1,"imagePartitionTypeID":1,"compress":6,"isEnabled":1,"toReplicate":1,"storagegroups":[1]}' \
  "https://fog.lab.example/fog/image"

# Register host and link to imageID=1
curl -sk -X POST \
  -H "fog-api-token: $FOG_API_TOKEN" \
  -H "fog-user-token: $FOG_USER_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"name":"BENCH-01","macs":["aa:bb:cc:dd:ee:ff"],"imageID":1}' \
  "https://fog.lab.example/fog/host"
```

---

## 2. Stage `unattend.xml`

Copy [`templates/unattend.xml.example`](../templates/unattend.xml.example) to `C:\Windows\Panther\unattend.xml` (setting your timezone, locale, and local admin credentials). This ensures first boot skips all interactive OOBE screens and never pauses on network/account prompts.

> **Important:** You do **not** need to bake `SetupComplete.cmd` or `Bootstrap-WinRM-Ansible.ps1` into the captured image — inject those dynamically at deploy time using FOG `postdownloadscripts` (see [03 — FOG Postdownload Scripts](03-postdownloadscripts.md)).

---

## 3. Common Windows 11 24H2 Sysprep Blockers (and Fixes)

Always run `sysprep` with **`/quiet`** when automating remotely so a validation error exits cleanly instead of hanging on a hidden GUI dialog, and inspect `C:\Windows\System32\Sysprep\Panther\setuperr.log`.

### Blocker 1: Pending Windows Update Reboot (`0x8007139f`)
`Sysprep_Clean_Validate_Opk: There are one or more Windows updates that require a reboot.`
- **Fix:** Reboot Windows cleanly (without a FOG capture task queued!) so pending updates finish installing, then retry sysprep.

### Blocker 2: Reserved Storage In Use (`0x800F0975`)
`Audit mode cannot be turned on if reserved storage is in use.`
- **Fix:** Stop Windows Update services and clear the stale `ReserveManager` active scenario flag if `TiWorker` is idle:
  ```powershell
  Stop-Service wuauserv, UsoSvc, BITS -Force -ErrorAction SilentlyContinue
  Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\ReserveManager" -Name "ShippedWithReserves" -Value 0 -Type DWord -Force
  Remove-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\ReserveManager" -Name "ActiveScenario" -Force -ErrorAction SilentlyContinue
  ```

### Blocker 3: Per-User AppX Packages (`0x80073cf2`)
`Package <PackageFullName> was installed for a user, but not provisioned for all users.`
- **Fix:** Run an automated strip-and-retry loop until sysprep passes validation and shuts down:
  ```powershell
  for ($i = 1; $i -le 15; $i++) {
      Remove-Item "C:\Windows\System32\Sysprep\Panther\setuperr.log" -Force -ErrorAction SilentlyContinue
      Start-Process -FilePath "C:\Windows\System32\Sysprep\sysprep.exe" `
          -ArgumentList "/generalize /oobe /shutdown /quiet /unattend:C:\Windows\Panther\unattend.xml" -Wait
      Start-Sleep -Seconds 2
      $err = Get-Content "C:\Windows\System32\Sysprep\Panther\setuperr.log" -Raw -ErrorAction SilentlyContinue
      if (-not $err) { break }
      if ($err -match "Package (\S+) was installed for a user") {
          $pkg = $Matches[1]
          Write-Host "Removing blocking AppX package: $pkg"
          Remove-AppxPackage -AllUsers -Package $pkg -ErrorAction SilentlyContinue
          Get-AppxProvisionedPackage -Online | Where-Object { $_.PackageName -eq $pkg } |
              Remove-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue
      } else {
          Write-Error $err
          break
      }
  }
  ```

---

## 4. Queue Capture *After* Sysprep Shuts Down

> **Lesson learned:** Never queue the FOG Capture task *before* `sysprep` succeeds. If Windows Update triggers an unexpected reboot before sysprep runs, the bench will PXE-boot and capture a pre-sysprep disk.

1. Wait until `sysprep /generalize /oobe /shutdown /quiet` powers the bench off cleanly.
2. Queue the FOG **Capture** task (`taskTypeID: 2`) via the Web UI or API:
   ```bash
   curl -sk -X POST \
     -H "fog-api-token: $FOG_API_TOKEN" \
     -H "fog-user-token: $FOG_USER_TOKEN" \
     -H "Content-Type: application/json" \
     -d '{"taskTypeID":2,"shutdown":false,"wol":true}' \
     "https://fog.lab.example/fog/host/1/task"
   ```
3. Wake the bench (via WOL or power button). With UEFI PXE first in boot order, it boots into FOS, mounts NFS, captures the compressed resizable image (~40 GB in ~8 minutes over 1 Gbps), and reboots.
4. Expect the **first boot after `sysprep /generalize`** to take **5–7 minutes** at the OEM logo while `specialize`, `oobeSystem`, and `SetupComplete.cmd` run.
