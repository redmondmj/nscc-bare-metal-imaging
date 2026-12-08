#!/bin/bash
# /images/postdownloadscripts/fog.lab-bootstrap
# Source this from /images/postdownloadscripts/fog.postdownload:
#   . ${postdownpath}fog.lab-bootstrap
#
# Injects Bootstrap-WinRM-Ansible.ps1 + SetupComplete.cmd into
# C:\Windows\Setup\Scripts\ immediately after FOG deploys win11-base,
# so script fixes or credential rotations never require re-capturing the image.

if [[ "$img" != "win11-base" ]]; then
    return 0
fi

echo " * [Lab] Injecting WinRM bootstrap scripts into $img..."
mkdir -p /ntfs 2>/dev/null

getPartitions "$hd"
for part in $parts; do
    fstype=$(fsTypeSetting "$part")
    if [[ "$fstype" != "ntfs" ]]; then
        continue
    fi
    ntfs-3g -o remove_hiberfile,rw "$part" /ntfs 2>/dev/null || continue
    if [[ -d /ntfs/Windows/System32 ]]; then
        mkdir -p /ntfs/Windows/Setup/Scripts
        cp -f "${postdownpath}files/Bootstrap-WinRM-Ansible.ps1" /ntfs/Windows/Setup/Scripts/Bootstrap-WinRM-Ansible.ps1
        cp -f "${postdownpath}files/SetupComplete.cmd" /ntfs/Windows/Setup/Scripts/SetupComplete.cmd
        sync
        echo " * [Lab] Injected WinRM bootstrap onto $part."
        umount /ntfs
        return 0
    fi
    umount /ntfs 2>/dev/null
done

echo " * [Lab] WARNING: Windows NTFS partition not found on $hd."
