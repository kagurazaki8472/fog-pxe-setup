# fog-pxe-setup
AlmaLinux10 + Fog project Automator

An interactive bash utility for **AlmaLinux (9/10) + FOG Project** servers that automates hosting and PXE-booting **Garuda Linux**, **AlmaLinux 10**, and **Windows 10/11** without modifying `/etc/fstab`.



---



## Features



* **Fresh Server Bootstrap (`[i]`):** Automatically installs missing packages (`curl`, `cpio`, `gzip`, `file`, `samba`, `policycoreutils-python-utils`), configures Apache (`Alias /fog/os /images/os`), applies SELinux contexts, and opens `firewalld` ports (HTTP, HTTPS, Samba).

* **Garuda Linux (Arch / Dracut `miso`):** Extracts only `/boot` to save disk space and builds a custom `loop-iso.img` early-boot overlay that brings up the client NIC, downloads `garuda.iso` over HTTP, and attaches `/dev/loop0`.

* **AlmaLinux 10 (Zero Local Storage):** Generates iPXE parameters to stream `vmlinuz`, `initrd.img`, and `inst.repo` directly from the official AlmaLinux 10 mirror with zero local ISO storage required.

* **Windows 10 / 11 (`wimboot` + Samba):** Extracts the Windows ISO to `/images/os/win10`, configures a read-only guest Samba share (`[win10]`), and injects `winpeshl.ini` and `startnet.cmd` at boot time via `wimboot`—including automatic driver loading (`D:`–`G:`) for **Unraid VirtIO Drivers ISOs**.

* **Interactive Cleanup Menu (`[r]`):** Lists files and folders in `/images/os` with sizes and safety tags (`[REQUIRED]` vs. `[SAFE TO DELETE]`), and automatically cleans up `/etc/samba/smb.conf` if the Windows directory is deleted.



---



## Prerequisites & Fresh Server Setup



1. Install **AlmaLinux 9 or 10** and **FOG Project** (`https://fogproject.org`).

2. Copy `setup-fog-v3.sh` to your server and make it executable:

   ```bash

   chmod +x ~/setup-fog-v3.sh

   ```

3. Place any `.iso` files you want to configure into `/images/os/` (or your home directory `~/`).

4. Run the script:

   ```bash

   sudo ~/setup-fog-v3.sh

   ```

   *(On a brand-new server, press **`i`** first—or select any ISO—to automatically configure Apache, Samba, SELinux, and firewall rules.)*



---



## Usage



| Command | Description |

| :--- | :--- |

| `sudo ./setup-fog-v3.sh` | Launch the interactive ISO scanner & OS management menu |

| `sudo ./setup-fog-v3.sh /path/to/isos` | Scan a specific directory for `.iso` files |

| `sudo ./setup-fog-v3.sh status` | Show hosted files, disk usage, and Samba service status |

| `sudo ./setup-fog-v3.sh clean` | Jump directly to the interactive cleanup menu |



### Interactive Menu Shortcuts

* **`[1–N]`** — Configure the selected `.iso` file (auto-detects Garuda, Windows, or AlmaLinux).

* **`[a]`** — Display the **AlmaLinux 10** iPXE menu parameters.

* **`[g]`** — Display the **Garuda Linux** iPXE menu parameters (shown once configured).

* **`[w]`** — Display the **Windows 10 / 11** iPXE menu parameters (shown once configured).

* **`[i]`** — Initialize or repair clean AlmaLinux + FOG server dependencies, Apache alias, SELinux, and firewall rules.

* **`[s]`** — View `/images/os` disk usage and Samba service status.

* **`[r]`** — Open the interactive file cleanup menu (`b` returns to the main menu).

* **`[q]`** — Quit.



---



## Adding Entries to the FOG Web UI



1. Log into the FOG Web Management Portal.

2. Go to **FOG Configuration** (wrench icon) -> **iPXE New Menu Entry**.

3. Enter a **Menu Item** ID (e.g., `os.win10`, `os.garuda`, `os.alma10`) and a **Description**.

4. Paste the `imgfree` / `kernel` / `initrd` / `boot` block printed by the script into the **Parameters** field.

5. Set **Menu Show with** to **All Hosts** and click **Save Changes**.



---



## Notes & Troubleshooting



* **Unraid / KVM Virtual Machines (Windows):** Attach Unraid's **VirtIO Drivers ISO** to the VM before PXE booting. WinPE will automatically scan drives `D:` through `G:` and load `netkvm.inf` (network) and `viostor.inf` (storage) before connecting to the FOG Samba share.

* **Disk Space Cleanup:** After configuring Windows 10/11, the original `Win10.iso` is no longer needed because its contents are extracted into `/images/os/win10/`. Use option **`[r]`** to delete `Win10.iso` and reclaim ~4.5 GB. Keep `garuda.iso`, `garuda/`, `win10/`, and `wimboot` intact.

* **Windows First Reboot:** Once Windows Setup finishes copying files and reboots for the first time, ensure the client boots from its **local virtual/physical disk** rather than PXE-booting back into the installer.

