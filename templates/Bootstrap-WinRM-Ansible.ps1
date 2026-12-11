<#
.SYNOPSIS
    Bootstraps WinRM over HTTPS (5986) and a dedicated local admin account for
    Ansible management on Windows 11 lab workstations.

.DESCRIPTION
    Designed to run on first boot via C:\Windows\Setup\Scripts\SetupComplete.cmd
    (injected by FOG postdownloadscripts) or manually elevated.
    - Flips any Public network profiles to Private so WinRM/firewall rules apply.
    - Creates or updates the local Ansible admin account.
    - Removes any stale policy-backed WinRM Basic-auth lock.
    - Always recreates the WinRM HTTPS listener and self-signed certificate so
      post-sysprep boots (where sysprep /generalize wipes the old cert private
      key) never reset TLS handshakes on port 5986.
    - Scopes the WinRM HTTPS firewall rule to the Ansible control node IP only.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$ControlNodeAddress,

    [string]$AnsibleUser = "ansible-ops",

    [System.Security.SecureString]$AnsiblePassword,

    [switch]$NoReboot
)

$ErrorActionPreference = 'Stop'

function Assert-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw "Not running elevated. Run this as Administrator."
    }
}

Assert-Admin

if (-not $AnsiblePassword) {
    $AnsiblePassword = Read-Host -Prompt "Password for local account '$AnsibleUser'" -AsSecureString
}

# 0. Force Public network profiles to Private before configuring WinRM
Get-NetConnectionProfile | Where-Object { $_.NetworkCategory -eq 'Public' } | ForEach-Object {
    Set-NetConnectionProfile -InterfaceIndex $_.InterfaceIndex -NetworkCategory Private
}

# 1. Local admin account for Ansible
if (Get-LocalUser -Name $AnsibleUser -ErrorAction SilentlyContinue) {
    Set-LocalUser -Name $AnsibleUser -Password $AnsiblePassword
} else {
    New-LocalUser -Name $AnsibleUser -Password $AnsiblePassword `
        -Description "Ansible control-node connection account" `
        -PasswordNeverExpires:$true
    Add-LocalGroupMember -Group "Administrators" -Member $AnsibleUser
}

# Remove any policy-backed WinRM Basic-auth lock
Remove-Item -Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WinRM" -Recurse -Force -ErrorAction SilentlyContinue

# 2. Enable PSRemoting
Enable-PSRemoting -Force -SkipNetworkProfileCheck

# 3. Always recreate the HTTPS listener + self-signed cert (post-sysprep safe)
Get-ChildItem WSMan:\localhost\Listener | Where-Object { $_.Keys -contains "Transport=HTTPS" } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
$cert = New-SelfSignedCertificate -DnsName $env:COMPUTERNAME -CertStoreLocation Cert:\LocalMachine\My -KeyExportPolicy Exportable
New-Item -Path WSMan:\localhost\Listener -Transport HTTPS -Address * -CertificateThumbPrint $cert.Thumbprint -Force | Out-Null

# 4. Scope WinRM HTTPS firewall rule to the control node
$ruleName = "WinRM-HTTPS-Ansible"
Remove-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue
New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Protocol TCP -LocalPort 5986 `
    -RemoteAddress $ControlNodeAddress -Action Allow | Out-Null

# 5. HTTPS + NTLM/Basic auth only; remove HTTP (5985) listener.
# Explicitly set LocalAccountTokenFilterPolicy = 1 so NTLM works for local
# admin accounts even when institutional Intune/GPO locks WinRM Basic auth off.
Set-Item -Path WSMan:\localhost\Service\Auth\Basic -Value $true
Set-Item -Path WSMan:\localhost\Service\Auth\Negotiate -Value $true
Set-Item -Path WSMan:\localhost\Service\AllowUnencrypted -Value $false
Disable-PSRemoting -Force 2>$null
Get-ChildItem WSMan:\localhost\Listener | Where-Object { $_.Keys -contains "Transport=HTTP" } | Remove-Item -Recurse -ErrorAction SilentlyContinue
Enable-PSRemoting -Force -SkipNetworkProfileCheck
Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" `
    -Name "LocalAccountTokenFilterPolicy" -Value 1 -Type DWord -Force

if (-not $NoReboot) {
    Start-Sleep -Seconds 10
    Restart-Computer
}
