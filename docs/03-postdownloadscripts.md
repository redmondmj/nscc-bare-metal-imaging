# 03 — FOG Postdownload Scripts

Instead of baking `SetupComplete.cmd`, `Bootstrap-WinRM-Ansible.ps1`, or credentials into a 40+ GB Windows golden image, use **FOG `postdownloadscripts`** to inject them dynamically during every deployment.

---

## Why Postdownload Scripts Beat Baking Into the Image

1. **Zero secrets inside the captured image:** The golden image stays clean; credentials only live on the secured FOG server in `/images/postdownloadscripts/files/` and are deleted by `SetupComplete.cmd` immediately after first boot.
2. **Instant updates without re-capturing:** Need to fix a line in `Bootstrap-WinRM-Ansible.ps1`, rotate the `ansible-ops` password, or adjust `unattend.xml`? Edit the file on the FOG server — never re-sysprep or re-capture 40 GB again.
3. **Scoped per image:** By checking `[[ "$img" != "win11-base" ]]`, the hook only touches your lab Windows image and leaves untouched images (such as `win11-plain` for Autopilot return, or Linux images) completely unmodified.

---

## How It Works

Immediately after Partclone finishes writing the disk and before FOS reboots into Windows, FOG executes `/images/postdownloadscripts/fog.postdownload`.

1. `/images/postdownloadscripts/fog.postdownload` sources our custom hook:
   ```bash
   . ${postdownpath}fog.lab-bootstrap
   ```
2. `fog.lab-bootstrap` (see [`templates/fog.lab-bootstrap.sh`](../templates/fog.lab-bootstrap.sh)):
   - Exits immediately if `$img != "win11-base"`.
   - Loops through partitions on the deployed disk (`getPartitions "$hd"`), mounts each NTFS partition via `ntfs-3g -o remove_hiberfile,rw`, and checks for `/ntfs/Windows/System32`.
   - Copies `Bootstrap-WinRM-Ansible.ps1` and `SetupComplete.cmd` into `/ntfs/Windows/Setup/Scripts/`.
   - Flushes (`sync`) and unmounts `/ntfs`.
3. On first boot, Windows automatically executes `C:\Windows\Setup\Scripts\SetupComplete.cmd` as `SYSTEM`, which:
   - Runs `Bootstrap-WinRM-Ansible.ps1 -ControlNodeAddress '<CONTROL_NODE_IP>' -AnsibleUser 'ansible-ops' -AnsiblePassword $pw -NoReboot`
   - Logs output to `C:\Windows\Temp\fog-setupcomplete.log`
   - Deletes `SetupComplete.cmd`, `Bootstrap-WinRM-Ansible.ps1`, and `C:\Windows\Panther\unattend.xml` so no plaintext password remains on disk.

---

## Critical Gotcha: Post-Sysprep WinRM HTTPS TLS Reset (`ConnectionResetError 104`)

When `sysprep /generalize` runs on a machine that previously had a WinRM HTTPS listener configured:
- `sysprep` wipes the old self-signed certificate's **private key**,
- **but leaves the WS-Man HTTPS listener object behind** pointing to the dead thumbprint.

If your bootstrap script checks `if (-not $existing)` before creating the HTTPS listener, it will skip creating a fresh certificate. Port `5986` will accept TCP connections, then immediately reset the TLS handshake (`ConnectionResetError(104, 'Connection reset by peer')`).

**Fix (included in [`templates/Bootstrap-WinRM-Ansible.ps1`](../templates/Bootstrap-WinRM-Ansible.ps1)):** Always remove any existing HTTPS listener and mint a fresh self-signed certificate on bootstrap:

```powershell
Get-ChildItem WSMan:\localhost\Listener |
    Where-Object { $_.Keys -contains "Transport=HTTPS" } |
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

$cert = New-SelfSignedCertificate -DnsName $env:COMPUTERNAME -CertStoreLocation Cert:\LocalMachine\My -KeyExportPolicy Exportable
New-Item -Path WSMan:\localhost\Listener -Transport HTTPS -Address * -CertificateThumbPrint $cert.Thumbprint -Force | Out-Null
```

---

## Optional Enhancements

- **Dynamic Hostname Injection:** Inside FOS, FOG exports `$hostname` (the host's name in FOG, e.g. `LAB-06`). You can use `sed` inside `fog.lab-bootstrap` to substitute `<ComputerName>` in `/ntfs/Windows/Panther/unattend.xml` so every deployed bench automatically gets its exact inventory hostname without needing the FOG Client.
- **Model-Specific Driver Injection:** Query `dmidecode -s system-product-name` inside FOS and copy matching `.inf` driver packs into `/ntfs/Drivers` before Windows `specialize` runs.
