#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Unified Interactive FOG PXE OS Builder (Garuda + AlmaLinux + Windows 10/11)
# Includes interactive file/OS cleanup menu.
# Usage:
#   sudo ./setup-fog.sh                  (Interactive ISO scanner & menu)
#   sudo ./setup-fog.sh /folder/to/scan  (Scan a specific folder for ISOs)
#   sudo ./setup-fog.sh status           (Show current hosted OS status)
#   sudo ./setup-fog.sh clean            (Interactive file cleanup menu)
# ==============================================================================

if [[ $EUID -ne 0 ]]; then
    echo "Error: Please run this script with sudo or as root." >&2
    exit 1
fi

OS_BASE="/images/os"
WEB_LINK="/var/www/html/fog/os"

bootstrap_system() {

    echo "=== Configuring Clean AlmaLinux + FOG Environment ==="



    if [[ ! -d "/var/www/html/fog" ]]; then

        echo "Warning: /var/www/html/fog not found. Make sure FOG Project is installed first!" >&2

    fi



    local PKGS=()

    command -v curl >/dev/null 2>&1 || PKGS+=(curl)

    command -v cpio >/dev/null 2>&1 || PKGS+=(cpio)

    command -v gzip >/dev/null 2>&1 || PKGS+=(gzip)

    command -v file >/dev/null 2>&1 || PKGS+=(file)

    command -v smbd >/dev/null 2>&1 || PKGS+=(samba samba-client)

    command -v semanage >/dev/null 2>&1 || PKGS+=(policycoreutils-python-utils)



    if [[ ${#PKGS[@]} -gt 0 ]]; then

        echo "Installing missing packages: ${PKGS[*]}..."

        dnf install -y "${PKGS[@]}"

    fi



    mkdir -p "$OS_BASE"

    chmod 755 "$OS_BASE"

    if [[ -d "/var/www/html/fog" && ! -e "$WEB_LINK" ]]; then

        ln -s "$OS_BASE" "$WEB_LINK"

    fi



    local APACHE_CONF="/etc/httpd/conf.d/fog-os.conf"

    if [[ -d "/etc/httpd/conf.d" && ! -f "$APACHE_CONF" ]]; then

        cat << EOF > "$APACHE_CONF"

Alias /fog/os /images/os

<Directory "/images/os">

    Options +Indexes +FollowSymLinks

    AllowOverride None

    Require all granted

</Directory>

EOF

        systemctl reload httpd 2>/dev/null || true

    fi



    if command -v semanage >/dev/null 2>&1; then

        semanage fcontext -a -t httpd_sys_content_t "${OS_BASE}(/.*)?" 2>/dev/null || \

        semanage fcontext -m -t httpd_sys_content_t "${OS_BASE}(/.*)?" 2>/dev/null || true

    fi

    if command -v restorecon >/dev/null 2>&1; then

        restorecon -Rv "$OS_BASE" >/dev/null 2>&1 || true

    fi

    if command -v setsebool >/dev/null 2>&1; then

        setsebool -P samba_export_all_ro on 2>/dev/null || true

    fi



    if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then

        firewall-cmd --permanent --add-service=http >/dev/null 2>&1 || true

        firewall-cmd --permanent --add-service=https >/dev/null 2>&1 || true

        firewall-cmd --permanent --add-service=samba >/dev/null 2>&1 || true

        firewall-cmd --reload >/dev/null 2>&1 || true

    fi



    echo "=== Server Environment Ready ==="

}



ensure_base_env() {

    if [[ ! -f "/etc/httpd/conf.d/fog-os.conf" ]] || ! command -v smbd >/dev/null 2>&1 || ! command -v cpio >/dev/null 2>&1; then

        bootstrap_system

    else

        mkdir -p "$OS_BASE"

        chmod 755 "$OS_BASE"

        if [[ -d "/var/www/html/fog" && ! -e "$WEB_LINK" ]]; then

            ln -s "$OS_BASE" "$WEB_LINK"

        fi

    fi

}



setup_garuda() {
    local ISO_SRC="$1"
    local SUBNET_CIDR="${2:-24}"
    local GARUDA_DIR="${OS_BASE}/garuda"
    local ISO_DEST="${OS_BASE}/garuda.iso"
    local WORK_DIR
    WORK_DIR=$(mktemp -d /tmp/garuda-fog.XXXXXX)
    local ISO_MNT="${WORK_DIR}/iso_mnt"
    local SFS_MNT="${WORK_DIR}/sfs_mnt"
    local NETBOOT_DIR="${WORK_DIR}/netboot"

    trap 'umount "${SFS_MNT:-}" 2>/dev/null || true; umount "${ISO_MNT:-}" 2>/dev/null || true; rm -rf "${WORK_DIR:-}"' RETURN

    echo "[1/6] Preparing directories and placing ISO at ${ISO_DEST}..."
    mkdir -p "${GARUDA_DIR}/boot" "$ISO_MNT" "$SFS_MNT"
    if [[ "$(realpath "$ISO_SRC")" != "$(realpath "$ISO_DEST")" ]]; then
        cp -f "$ISO_SRC" "$ISO_DEST"
    fi
    chmod 644 "$ISO_DEST"

    echo "[2/6] Extracting ONLY /boot from ISO to ${GARUDA_DIR}/boot..."
    mount -o loop,ro "$ISO_DEST" "$ISO_MNT"
    rm -rf "${GARUDA_DIR:?}/"*
    mkdir -p "${GARUDA_DIR}/boot"
    cp -a "${ISO_MNT}/boot/." "${GARUDA_DIR}/boot/"

    echo "[3/6] Configuring permissions and SELinux contexts..."
    chmod -R 755 "$GARUDA_DIR"
    if command -v restorecon >/dev/null 2>&1; then
        restorecon -Rv "$OS_BASE" >/dev/null
    fi

    echo "[4/6] Mounting rootfs.sfs directly from ISO to extract netboot tools..."
    local SFS_FILE
    SFS_FILE=$(find "$ISO_MNT" -name "rootfs.sfs" | head -n 1)
    if [[ -z "$SFS_FILE" ]]; then
        echo "Error: Could not find rootfs.sfs inside the Garuda ISO." >&2
        exit 1
    fi

    mount -o loop,ro "$SFS_FILE" "$SFS_MNT"

    mkdir -p "${NETBOOT_DIR}/usr/bin" \
             "${NETBOOT_DIR}/usr/lib" \
             "${NETBOOT_DIR}/usr/lib/systemd/system/initrd.target.wants"

    cp "${SFS_MNT}/usr/bin/curl" "${NETBOOT_DIR}/usr/bin/"
    cp "${SFS_MNT}/usr/bin/ip" "${NETBOOT_DIR}/usr/bin/"

    for bin in /usr/bin/curl /usr/bin/ip; do
        chroot "$SFS_MNT" ldd "$bin" | awk '{for(i=1;i<=NF;i++) if($i ~ /^\//) print $i}' | while read -r lib; do
            cp -L "${SFS_MNT}${lib}" "${NETBOOT_DIR}/usr/lib/" 2>/dev/null || true
        done
    done
    cp -L "${SFS_MNT}/usr/lib/libnss_files"* "${NETBOOT_DIR}/usr/lib/" 2>/dev/null || true

    local KVER
    KVER=$(ls "${SFS_MNT}/usr/lib/modules" | head -n 1)
    mkdir -p "${NETBOOT_DIR}/usr/lib/modules/${KVER}/kernel/drivers/net"
    cp -r "${SFS_MNT}/usr/lib/modules/${KVER}/kernel/drivers/net/"* "${NETBOOT_DIR}/usr/lib/modules/${KVER}/kernel/drivers/net/"
    cp -r "${SFS_MNT}/usr/lib/modules/${KVER}/kernel/net" "${NETBOOT_DIR}/usr/lib/modules/${KVER}/kernel/" 2>/dev/null || true
    cp -r "${SFS_MNT}/usr/lib/modules/${KVER}/kernel/lib" "${NETBOOT_DIR}/usr/lib/modules/${KVER}/kernel/" 2>/dev/null || true
    cp -r "${SFS_MNT}/usr/lib/modules/${KVER}/kernel/drivers/hid" "${NETBOOT_DIR}/usr/lib/modules/${KVER}/kernel/drivers/" 2>/dev/null || true
    cp "${SFS_MNT}/usr/lib/modules/${KVER}/modules."* "${NETBOOT_DIR}/usr/lib/modules/${KVER}/"

    umount "$SFS_MNT"
    umount "$ISO_MNT"

    echo "[5/6] Building early-boot systemd service and network fetch script..."
    cat << EOF > "${NETBOOT_DIR}/usr/bin/garuda-netboot.sh"
#!/bin/bash
exec > /dev/console 2>&1
echo "=== GARUDA NETBOOT STARTING ==="
modprobe loop
modprobe usbhid 2>/dev/null

for mod in \$(find /usr/lib/modules/*/kernel/drivers/net/phy /usr/lib/modules/*/kernel/drivers/net/ethernet -name "*.ko*" 2>/dev/null); do
    name="\${mod##*/}"
    name="\${name%%.ko*}"
    modprobe "\$name" 2>/dev/null
done
sleep 3

IFACE=""
for p in /sys/class/net/*; do
    dev="\${p##*/}"
    if [ "\$dev" != "lo" ] && [ -e "\$p" ]; then
        IFACE="\$dev"
        break
    fi
done

echo "=== DETECTED NIC: '\${IFACE}' ==="
if [ -n "\$IFACE" ]; then
    ip link set "\$IFACE" up
    sleep 3

    CLIENT_IP=\$(sed -n 's/.*client_ip=\([^ ]*\).*/\1/p' /proc/cmdline)
    FOG_IP=\$(sed -n 's/.*fog_ip=\([^ ]*\).*/\1/p' /proc/cmdline)

    echo "=== ASSIGNING IP \${CLIENT_IP}/${SUBNET_CIDR} TO \${IFACE} ==="
    ip addr add "\${CLIENT_IP}/${SUBNET_CIDR}" dev "\$IFACE"
    ip -4 addr show "\$IFACE"

    echo "=== DOWNLOADING http://\${FOG_IP}/fog/os/garuda.iso ==="
    curl -fL --progress-bar "http://\${FOG_IP}/fog/os/garuda.iso" -o /garuda.iso
    if [ -f /garuda.iso ]; then
        echo "=== ATTACHING /dev/loop0 ==="
        losetup /dev/loop0 /garuda.iso
    else
        echo "=== ERROR: CURL DOWNLOAD FAILED ==="
        exit 1
    fi
else
    echo "=== ERROR: NO ETHERNET INTERFACE FOUND ==="
    exit 1
fi
EOF
    chmod +x "${NETBOOT_DIR}/usr/bin/garuda-netboot.sh"

    cat << 'EOF' > "${NETBOOT_DIR}/usr/lib/systemd/system/garuda-netboot.service"
[Unit]
Description=Fetch Garuda ISO and attach loop0
DefaultDependencies=no
After=systemd-udev-settle.service
Before=dracut-initqueue.service dracut-pre-mount.service sysroot.mount

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/bin/garuda-netboot.sh
StandardOutput=tty
StandardError=tty
TTYPath=/dev/console

[Install]
WantedBy=initrd.target
EOF

    ln -s ../garuda-netboot.service "${NETBOOT_DIR}/usr/lib/systemd/system/initrd.target.wants/garuda-netboot.service"

    echo "[6/6] Packaging ${GARUDA_DIR}/boot/loop-iso.img..."
    (
        cd "$NETBOOT_DIR"
        find . | cpio -o -H newc --quiet | gzip > "${GARUDA_DIR}/boot/loop-iso.img"
    )
    chmod 644 "${GARUDA_DIR}/boot/loop-iso.img"
    if command -v restorecon >/dev/null 2>&1; then
        restorecon -v "${GARUDA_DIR}/boot/loop-iso.img" >/dev/null
    fi

    echo ""
    echo "=============================================================================="
    echo "SUCCESS! Garuda PXE boot files are ready."
    echo "FOG iPXE Menu Parameters:"
    echo "=============================================================================="
    cat << 'EOF'
imgfree
kernel http://${fog-ip}/fog/os/garuda/boot/vmlinuz-x86_64
initrd http://${fog-ip}/fog/os/garuda/boot/initramfs-x86_64.img
initrd http://${fog-ip}/fog/os/garuda/boot/loop-iso.img
imgargs vmlinuz-x86_64 initrd=initramfs-x86_64.img initrd=loop-iso.img client_ip=${net0/ip} fog_ip=${fog-ip} misobasedir=garuda root=miso:/dev/loop0 driver=free nouveau.modeset=1 i915.modeset=1 radeon.modeset=1 systemd.show_status=1
boot || goto MENU
EOF
    echo "=============================================================================="
}
print_garuda_ipxe() {

    echo "=============================================================================="

    echo "FOG iPXE Menu Parameters for Garuda Linux:"

    echo "=============================================================================="

    cat << 'EOF'

imgfree

kernel http://${fog-ip}/fog/os/garuda/boot/vmlinuz-x86_64

initrd http://${fog-ip}/fog/os/garuda/boot/initramfs-x86_64.img

initrd http://${fog-ip}/fog/os/garuda/boot/loop-iso.img

imgargs vmlinuz-x86_64 initrd=initramfs-x86_64.img initrd=loop-iso.img client_ip=${net0/ip} fog_ip=${fog-ip} misobasedir=garuda root=miso:/dev/loop0 driver=free nouveau.modeset=1 i915.modeset=1 radeon.modeset=1 systemd.show_status=1

boot || goto MENU

EOF

    echo "=============================================================================="

}



print_windows_ipxe() {

    echo "=============================================================================="

    echo "FOG iPXE Menu Parameters for Windows 10 / 11:"

    echo "=============================================================================="

    cat << 'EOF'

imgfree

kernel http://${fog-ip}/fog/os/wimboot

initrd http://${fog-ip}/fog/os/win10/winpeshl.ini winpeshl.ini

initrd http://${fog-ip}/fog/os/win10/startnet.cmd startnet.cmd

initrd http://${fog-ip}/fog/os/win10/boot/bcd BCD

initrd http://${fog-ip}/fog/os/win10/boot/boot.sdi boot.sdi

initrd http://${fog-ip}/fog/os/win10/sources/boot.wim boot.wim

boot || goto MENU

EOF

    echo "=============================================================================="

}



setup_almalinux() {
    local MIRROR="https://almalinux.org""/almalinux/10/BaseOS/x86_64/os/"
    echo "AlmaLinux 10 streams directly from the official online mirror (zero local files needed)."
    echo ""
    echo "=============================================================================="
    echo "FOG iPXE Menu Parameters for AlmaLinux 10:"
    echo "=============================================================================="
    cat << EOF
imgfree
kernel ${MIRROR}images/pxeboot/vmlinuz
initrd ${MIRROR}images/pxeboot/initrd.img
imgargs vmlinuz initrd=initrd.img ip=dhcp inst.repo=${MIRROR}
boot || goto MENU
EOF
    echo "=============================================================================="
}

setup_windows() {
    local ISO_SRC="$1"
    local WIN_DIR="${OS_BASE}/win10"
    local WORK_DIR
    WORK_DIR=$(mktemp -d /tmp/win10-fog.XXXXXX)
    local ISO_MNT="${WORK_DIR}/iso_mnt"

    trap 'umount "${ISO_MNT:-}" 2>/dev/null || true; rm -rf "${WORK_DIR:-}"' RETURN

    if ! command -v smbd >/dev/null 2>&1; then
        echo "Installing Samba..."
        dnf install -y samba samba-client
    fi

    echo "[1/5] Preparing ${WIN_DIR} and ensuring wimboot is present..."
    mkdir -p "$WIN_DIR" "$ISO_MNT"
    if [[ ! -f "${OS_BASE}/wimboot" ]] || ! file "${OS_BASE}/wimboot" | grep -qiE "executable|bzImage|PE32"; then
        curl -fL "https://github.com""/ipxe/wimboot/""releases/latest/download/wimboot" -o "${OS_BASE}/wimboot"
        chmod 644 "${OS_BASE}/wimboot"
    fi

    echo "[2/5] Extracting Windows ISO to ${WIN_DIR}..."
    mount -o loop,ro "$ISO_SRC" "$ISO_MNT"
    rm -rf "${WIN_DIR:?}/"*
    cp -a "${ISO_MNT}/." "${WIN_DIR}/"
    umount "$ISO_MNT"

    find "$WIN_DIR" -maxdepth 3 -iname "bcd" -exec cp -f {} "${WIN_DIR}/boot/bcd" \; 2>/dev/null || true
    find "$WIN_DIR" -maxdepth 3 -iname "boot.sdi" -exec cp -f {} "${WIN_DIR}/boot/boot.sdi" \; 2>/dev/null || true

    if [[ ! -f "${WIN_DIR}/sources/boot.wim" ]]; then
        echo "Error: Could not find sources/boot.wim in the ISO." >&2
        exit 1
    fi

    echo "[3/5] Creating winpeshl.ini and startnet.cmd (with Unraid VirtIO D-G auto-load)..."
    local FOG_IP
    FOG_IP=$(hostname -I | awk '{print $1}')

    printf '[LaunchApps]\r\n%%SYSTEMDRIVE%%\\Windows\\System32\\wpeinit.exe\r\n%%SYSTEMDRIVE%%\\Windows\\System32\\startnet.cmd\r\n' > "${WIN_DIR}/winpeshl.ini"

    printf '@echo off\r\necho Checking for attached VirtIO Drivers ISO...\r\nfor %%%%d in (D E F G) do (\r\n    if exist %%%%d:\\netkvm\\w10\\amd64\\netkvm.inf (\r\n        drvload %%%%d:\\netkvm\\w10\\amd64\\netkvm.inf >nul 2>&1\r\n        drvload %%%%d:\\viostor\\w10\\amd64\\viostor.inf >nul 2>&1\r\n    )\r\n)\r\nwpeinit\r\necho Waiting for network and FOG share (\\\\%s\\win10)...\r\nfor /L %%%%i in (1,1,15) do (\r\n    net use Z: \\\\%s\\win10 /user:guest "" >nul 2>&1 && goto :found\r\n    ping -n 3 127.0.0.1 >nul\r\n)\r\necho Failed to map \\\\%s\\win10. Dropping to command prompt...\r\ncmd.exe\r\nexit /b\r\n:found\r\necho Connected! Launching Windows Setup...\r\nZ:\\setup.exe\r\n' "$FOG_IP" "$FOG_IP" "$FOG_IP" > "${WIN_DIR}/startnet.cmd"

    echo "[4/5] Configuring read-only guest Samba share [win10]..."
    if ! grep -q "^\[win10\]" /etc/samba/smb.conf; then
        cat << EOF >> /etc/samba/smb.conf

[win10]
   path = ${WIN_DIR}
   browsable = yes
   read only = yes
   guest ok = yes
EOF
    fi

    if ! grep -q "map to guest" /etc/samba/smb.conf; then
        sed -i '/^\[global\]/a \   map to guest = Bad User' /etc/samba/smb.conf
    fi

    systemctl enable --now smb
    systemctl restart smb

    if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
        firewall-cmd --permanent --add-service=samba >/dev/null
        firewall-cmd --reload >/dev/null
    fi

    echo "[5/5] Setting permissions and SELinux contexts..."
    chmod -R 755 "$OS_BASE"
    if command -v restorecon >/dev/null 2>&1; then
        restorecon -Rv "$OS_BASE" >/dev/null
    fi
    if command -v setsebool >/dev/null 2>&1; then
        setsebool -P samba_export_all_ro on 2>/dev/null || true
    fi

    echo ""
    echo "=============================================================================="
    echo "SUCCESS! Windows PXE boot files and SMB share are ready."
    echo "FOG iPXE Menu Parameters:"
    echo "=============================================================================="
    cat << 'EOF'
imgfree
kernel http://${fog-ip}/fog/os/wimboot
initrd http://${fog-ip}/fog/os/win10/winpeshl.ini winpeshl.ini
initrd http://${fog-ip}/fog/os/win10/startnet.cmd startnet.cmd
initrd http://${fog-ip}/fog/os/win10/boot/bcd BCD
initrd http://${fog-ip}/fog/os/win10/boot/boot.sdi boot.sdi
initrd http://${fog-ip}/fog/os/win10/sources/boot.wim boot.wim
boot || goto MENU
EOF
    echo "=============================================================================="
}
show_status() {
    echo "=== Hosted OS Files in ${OS_BASE} ==="
    ls -lh "$OS_BASE" 2>/dev/null || echo "Directory ${OS_BASE} not found."
    echo ""
    echo "=== Extracted Boot Directories ==="
    du -sh "${OS_BASE}"/*/ 2>/dev/null || echo "No extracted directories found."
    echo ""
    echo "=== Samba Status ==="
    systemctl is-active smb 2>/dev/null || echo "Samba not installed/active."
}

cleanup_files() {
    while true; do
        mapfile -t ITEMS < <(find "$OS_BASE" -mindepth 1 -maxdepth 1 2>/dev/null | sort)
        if [[ ${#ITEMS[@]} -eq 0 ]]; then
            echo "Nothing left in ${OS_BASE} to remove."
            break
        fi

        echo ""
        echo "=============================================================================="
        echo "Cleanup Menu — Files & Folders in ${OS_BASE} (Free space: $(df -h "$OS_BASE" | awk 'NR==2 {print $4}'))"
        echo "=============================================================================="
        for i in "${!ITEMS[@]}"; do
            local ITEM="${ITEMS[$i]}"
            local SIZE
            SIZE=$(du -sh "$ITEM" | cut -f1)
            local NOTE=""
            case "$(basename "$ITEM")" in
                garuda.iso) NOTE=" [REQUIRED for Garuda boot]" ;;
                garuda)     NOTE=" [REQUIRED for Garuda boot]" ;;
                win10)      NOTE=" [REQUIRED for Windows boot + SMB]" ;;
                wimboot)    NOTE=" [REQUIRED for Windows boot]" ;;
                Win10.iso|Windows*.iso|AlmaLinux*.iso|almalinux.iso|almalinux)
                            NOTE=" [SAFE TO DELETE - no longer needed]" ;;
            esac
            printf "  [%d] %-45s (%s)%s\n" "$((i+1))" "$(basename "$ITEM")" "$SIZE" "$NOTE"
        done
        echo "  [b] Back to main menu"
        echo "=============================================================================="
        read -rp "Select item number to delete [1-${#ITEMS[@]}, q]: " DEL_CHOICE

        [[ "${DEL_CHOICE,,}" =~ ^(b|q)$ ]] && break

        if ! [[ "$DEL_CHOICE" =~ ^[0-9]+$ ]] || (( DEL_CHOICE < 1 || DEL_CHOICE > ${#ITEMS[@]} )); then
            echo "Invalid selection."
            continue
        fi

        local TARGET="${ITEMS[$((DEL_CHOICE-1))]}"
        read -rp "Are you sure you want to permanently delete '${TARGET}'? [y/N]: " CONFIRM
        if [[ "${CONFIRM,,}" == "y" ]]; then
            if mountpoint -q "$TARGET" 2>/dev/null; then
                umount "$TARGET"
            fi
            rm -rf "$TARGET"
            echo "Deleted: ${TARGET}"

            if [[ "$(basename "$TARGET")" == "win10" ]] && [[ -f /etc/samba/smb.conf ]]; then
                sed -i '/^\[win10\]/,/^$/d' /etc/samba/smb.conf
                systemctl restart smb 2>/dev/null || true
                echo "Removed [win10] share from /etc/samba/smb.conf."
            fi
        else
            echo "Cancelled."
        fi
    done
}

interactive_select() {

    local SCAN_DIR="${1:-$OS_BASE}"

    local SEARCH_DIRS=("$SCAN_DIR")



    if [[ $# -eq 0 ]]; then

        [[ "$PWD" != "$OS_BASE" ]] && SEARCH_DIRS+=("$PWD")

        if [[ -n "${SUDO_USER:-}" ]]; then

            local USER_HOME

            USER_HOME=$(getent passwd "$SUDO_USER" | cut -d: -f6)

            [[ -d "$USER_HOME" && "$USER_HOME" != "$PWD" && "$USER_HOME" != "$OS_BASE" ]] && SEARCH_DIRS+=("$USER_HOME")

        fi

    fi



    while true; do

        mapfile -t ISOS < <(find "${SEARCH_DIRS[@]}" -maxdepth 2 -type f -iname "*.iso" 2>/dev/null | sort -u)



        echo ""

        echo "=============================================================================="

        echo "FOG PXE OS Manager"

        echo "=============================================================================="

        for i in "${!ISOS[@]}"; do

            printf "  [%d] %s (%s)\n" "$((i+1))" "${ISOS[$i]}" "$(du -h "${ISOS[$i]}" | cut -f1)"

        done

        echo "  [a] Show AlmaLinux 10 iPXE entry"

        [[ -d "${OS_BASE}/garuda" ]] && echo "  [g] Show Garuda Linux iPXE entry (configured)"

        [[ -d "${OS_BASE}/win10" ]] && echo "  [w] Show Windows 10 iPXE entry (configured)"

        echo "  [i] Initialize / repair clean AlmaLinux + FOG server config"
        echo "  [s] Show current FOG OS & Samba status"

        echo "  [r] Remove / clean up unneeded files in ${OS_BASE}"

        echo "  [q] Quit"

        echo "=============================================================================="

        read -rp "Select an option: " CHOICE



        case "${CHOICE,,}" in

            q) exit 0 ;;

            i) bootstrap_system; continue ;;
            s) show_status; continue ;;

            r) cleanup_files; continue ;;

            a) setup_almalinux; continue ;;

            g) print_garuda_ipxe; continue ;;

            w) print_windows_ipxe; continue ;;

            *) break ;;

        esac

    done



    if ! [[ "$CHOICE" =~ ^[0-9]+$ ]] || (( CHOICE < 1 || CHOICE > ${#ISOS[@]} )); then

        echo "Invalid selection." >&2

        exit 1

    fi



    local SELECTED_ISO="${ISOS[$((CHOICE-1))]}"

    local FILENAME_LOWER

    FILENAME_LOWER=$(basename "$SELECTED_ISO" | tr "[:upper:]" "[:lower:]")

    local DISTRO=""



    if [[ "$FILENAME_LOWER" == *"garuda"* ]]; then

        DISTRO="garuda"

    elif [[ "$FILENAME_LOWER" == *"win"* ]]; then

        DISTRO="windows"

    elif [[ "$FILENAME_LOWER" == *"alma"* || "$FILENAME_LOWER" == *"rocky"* || "$FILENAME_LOWER" == *"rhel"* ]]; then

        DISTRO="almalinux"

    else

        echo "Could not auto-detect OS type from '$(basename "$SELECTED_ISO")'."

        echo "  [1] Garuda Linux (Arch/Dracut miso)"

        echo "  [2] Windows 10 / 11 (wimboot + Samba)"

        echo "  [3] AlmaLinux 10 (Online Mirror)"

        read -rp "Select OS type [1-3]: " OS_CHOICE

        case "$OS_CHOICE" in

            1) DISTRO="garuda" ;;

            2) DISTRO="windows" ;;

            3) DISTRO="almalinux" ;;

            *) echo "Invalid choice." >&2; exit 1 ;;

        esac

    fi



    ensure_base_env

    case "$DISTRO" in

        garuda)

            read -rp "Enter subnet CIDR for Garuda netboot [default: 24]: " CIDR_INPUT

            setup_garuda "$SELECTED_ISO" "${CIDR_INPUT:-24}"

            ;;

        windows)

            setup_windows "$SELECTED_ISO"

            ;;

        almalinux)

            setup_almalinux

            ;;

    esac

}



# --- Main Entrypoint ---
if [[ $# -eq 0 ]]; then
    interactive_select
elif [[ "${1,,}" == "status" ]]; then
    show_status
elif [[ "${1,,}" == "clean" ]]; then
    cleanup_files
elif [[ -d "$1" ]]; then
    interactive_select "$1"
else
    echo "Usage:"
    echo "  sudo $0                  (Interactive ISO scanner & menu)"
    echo "  sudo $0 /folder/to/scan  (Scan a custom folder for ISOs)"
    echo "  sudo $0 status           (Check hosted files & Samba status)"
    echo "  sudo $0 clean            (Interactive cleanup menu)"
    exit 1
fi
