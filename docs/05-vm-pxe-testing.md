# 05 — VM PXE Testing (Proxmox, Hyper-V, VirtualBox)

You don't need to risk a physical classroom bench to test FOG images, `postdownloadscripts`, or `unattend.xml` changes. Virtual machines can PXE-boot directly off the FOG server on the imaging VLAN.

---

## 1. Proxmox VE Guest VMs (Recommended)

Because the Proxmox host's trunk bridge (e.g. `vmbr2`) carries the imaging VLAN natively, PXE testing is zero-friction:

1. Create a VM with **VirtIO** NIC attached to `vmbr2`, **VLAN Tag = `21`** (your imaging VLAN).
2. In **Options → Boot Order**, move **`net0`** to the top. When no FOG task is queued, FOG's iPXE menu times out and chainloads straight to the virtual disk.
3. **BIOS / UEFI:**
   - **OVMF (UEFI):** Uncheck *Pre-Enroll keys* (or disable Secure Boot in OVMF setup) unless you've enrolled FOG's MOK.
   - **SeaBIOS (Legacy):** Also works out of the box via `undionly.kkpxe`.
4. Boot the VM, pick **Perform Full Host Registration and Inventory** from the FOG menu (or register its MAC via the FOG API), and deploy/capture freely.

---

## 2. Nested Hyper-V VMs on a Lab PC

- **If the host PC is already on the Imaging VLAN (untagged):** Attach the VM to an **External vSwitch** with **no VLAN ID** set. The VM lands directly on the imaging VLAN and PXE-boots off FOG.
- **If the host PC is on another VLAN (e.g. VLAN 20 untagged) and the switch port permits tagged VLAN 21 (`tagged_vlan_mgmt: auto`):**
  1. Attach the VM to an **External vSwitch**.
  2. Enable VLAN ID **`21`** on the VM's network adapter (`Settings → Network Adapter → Enable virtual LAN identification → 21`, or `Set-VMNetworkAdapterVlan -VMName <vm> -Access -VlanId 21`).
  3. Confirm the host's physical NIC driver has **Priority & VLAN** enabled so Windows does not strip 802.1Q tags.
  4. For **Gen 2** VMs, disable Secure Boot (or select the **Microsoft UEFI Certificate Authority** template to match FOG 1.6's signed `shim`).

---

## 3. VirtualBox VMs

- **If the host PC is already on the Imaging VLAN (untagged):** Set the VM adapter to **Bridged Adapter** and enable network boot — works directly with FOG.
- **If the host PC is on a different VLAN:** VirtualBox has no built-in per-VM 802.1Q VLAN tag option in its NIC settings. Tagging inside the guest OS does not apply during PXE boot, so you would need to create a host-side VLAN subinterface first and bridge to it. For tagged PXE testing on Windows, **Hyper-V** is significantly simpler.
