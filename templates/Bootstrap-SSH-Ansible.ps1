<#
.SYNOPSIS
    Passwordless Ansible bootstrap for Windows 11 using built-in OpenSSH Server
    and Ed25519 public-key authentication (no shared passwords, no WinRM).

.DESCRIPTION
    - Installs Windows built-in OpenSSH Server and sets PowerShell as DefaultShell.
    - Creates local admin account 'ansible-ops' with a random throwaway 32-char
      password (SSH PasswordAuthentication is disabled; only key auth is allowed).
    - Installs the control node's SSH public key into
      C:\ProgramData\ssh\administrators_authorized_keys with strict SYSTEM/Admins ACL.
    - Scopes Windows Firewall TCP 22 to ControlNodeAddress only (all profiles).

.EXAMPLE
    .\Bootstrap-SSH-Ansible.ps1 -ControlNodeAddress 10.10.0.100 -PublicKey "ssh-ed25519 AAAA... ansible-control-node"
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ControlNodeAddress,

    [Parameter(Mandatory)]
    [string]$PublicKey,

    [string]$AnsibleUser = "ansible-ops"
)

$ErrorActionPreference = 'Stop'

# Verify elevation
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Not running elevated. Run as Administrator."
}

# 1. Create local admin account with a random throwaway password (never used for SSH)
Write-Host "Ensuring local admin account '$AnsibleUser'..." -ForegroundColor Cyan
$bytes = New-Object byte[] 24
[System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
$randPw = ConvertTo-SecureString ([Convert]::ToBase64String($bytes) + "!aA1") -AsPlainText -Force
if (-not (Get-LocalUser -Name $AnsibleUser -ErrorAction SilentlyContinue)) {
    New-LocalUser -Name $AnsibleUser -Password $randPw `
        -Description "Ansible SSH key-only account" `
        -PasswordNeverExpires:$true | Out-Null
}
Add-LocalGroupMember -Group "Administrators" -Member $AnsibleUser -ErrorAction SilentlyContinue

# 2. Install & start Windows built-in OpenSSH Server
Write-Host "Installing OpenSSH Server..." -ForegroundColor Cyan
$cap = Get-WindowsCapability -Online -Name "OpenSSH.Server~~~~0.0.1.0"
if ($cap.State -ne 'Installed') {
    Add-WindowsCapability -Online -Name "OpenSSH.Server~~~~0.0.1.0" | Out-Null
}
Set-Service -Name sshd -StartupType Automatic
Start-Service -Name sshd

# 3. Set PowerShell as default OpenSSH shell (required for Ansible)
New-Item -Path "HKLM:\SOFTWARE\OpenSSH" -Force | Out-Null
New-ItemProperty -Path "HKLM:\SOFTWARE\OpenSSH" -Name DefaultShell `
    -Value "C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe" `
    -PropertyType String -Force | Out-Null

# 4. Configure key-only authentication in sshd_config
Write-Host "Hardening sshd_config (key-only auth)..." -ForegroundColor Cyan
$cfgPath = "C:\ProgramData\ssh\sshd_config"
$cfg = Get-Content $cfgPath -Raw
$cfg = $cfg -replace '(?m)^#?\s*PubkeyAuthentication\s+.*$', 'PubkeyAuthentication yes'
$cfg = $cfg -replace '(?m)^#?\s*PasswordAuthentication\s+.*$', 'PasswordAuthentication no'
Set-Content -Path $cfgPath -Value $cfg -Encoding ASCII

# 5. Install control node public key into administrators_authorized_keys with strict ACL
Write-Host "Installing authorized_keys..." -ForegroundColor Cyan
$authKeys = "C:\ProgramData\ssh\administrators_authorized_keys"
if (-not (Test-Path $authKeys) -or -not ((Get-Content $authKeys -Raw) -match [regex]::Escape($PublicKey.Trim()))) {
    Add-Content -Path $authKeys -Value $PublicKey.Trim() -Encoding ASCII
}
icacls.exe $authKeys /inheritance:r /grant "Administrators:F" /grant "SYSTEM:F" | Out-Null

# 6. Scope Windows Firewall TCP 22 to ControlNodeAddress only (all profiles)
Write-Host "Scoping Windows Firewall TCP 22 to $ControlNodeAddress..." -ForegroundColor Cyan
Disable-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue
Remove-NetFirewallRule -DisplayName "SSH-Ansible-ControlNode" -ErrorAction SilentlyContinue
New-NetFirewallRule -DisplayName "SSH-Ansible-ControlNode" -Direction Inbound `
    -Protocol TCP -LocalPort 22 -RemoteAddress $ControlNodeAddress `
    -Profile Any -Action Allow | Out-Null

Restart-Service -Name sshd
Write-Host "`nDone! Key-only SSH is ready for '$AnsibleUser' from $ControlNodeAddress (no reboot needed)." -ForegroundColor Green
