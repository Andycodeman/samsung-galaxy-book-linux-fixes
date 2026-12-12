#!/bin/bash
set -euo pipefail

DKMS_NAME="battery-rescan"
DKMS_VER="1.0"
MOD_NAME="battery_rescan"
SRC_DIR="/usr/src/${DKMS_NAME}-${DKMS_VER}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

FORCE=false
while [ $# -gt 0 ]; do
    case "$1" in
        --force) FORCE=true ;;
        *) echo "ERROR: unknown option: $1 (use --force)" >&2; exit 1 ;;
    esac
    shift
done

echo "=== Galaxy Book Battery Rescan Fix Installer ==="
echo ""

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Run with sudo" >&2
    exit 1
fi

# Detect distro / package manager from /etc/os-release with CLI fallback
DISTRO_ID=""
DISTRO_LIKE=""
if [ -r /etc/os-release ]; then
    # shellcheck source=/dev/null
    . /etc/os-release
    DISTRO_ID="${ID:-}"
    DISTRO_LIKE="${ID_LIKE:-}"
fi

if [[ "$DISTRO_ID" == "fedora" || "$DISTRO_LIKE" == *fedora* || "$DISTRO_LIKE" == *rhel* ]] && command -v dnf >/dev/null 2>&1; then
    PKG_MGR="dnf"
    PKG_INSTALL="dnf install -y"
elif [[ "$DISTRO_ID" == "arch" || "$DISTRO_ID" == "cachyos" || "$DISTRO_ID" == "manjaro" || "$DISTRO_LIKE" == *arch* ]] && command -v pacman >/dev/null 2>&1; then
    PKG_MGR="pacman"
    PKG_INSTALL="pacman -S --noconfirm"
elif command -v apt-get >/dev/null 2>&1; then
    PKG_MGR="apt"
    PKG_INSTALL="apt-get install -y"
elif command -v dnf >/dev/null 2>&1; then
    PKG_MGR="dnf"
    PKG_INSTALL="dnf install -y"
elif command -v pacman >/dev/null 2>&1; then
    PKG_MGR="pacman"
    PKG_INSTALL="pacman -S --noconfirm"
else
    PKG_MGR="unknown"
    PKG_INSTALL=""
fi

# Check prerequisites
if ! command -v dkms >/dev/null 2>&1; then
    if [ "$PKG_MGR" = "dnf" ]; then
        echo "ERROR: dkms not installed. Run: sudo dnf install dkms kernel-devel" >&2
    elif [ "$PKG_MGR" = "pacman" ]; then
        kpkg=$(pacman -Qqo "/usr/lib/modules/$(uname -r)/vmlinuz" 2>/dev/null || true)
        echo "ERROR: dkms not installed. Run: sudo pacman -S dkms ${kpkg:-linux}-headers" >&2
    else
        echo "ERROR: dkms not installed. Run: sudo apt install dkms build-essential linux-headers-$(uname -r)" >&2
    fi
    exit 1
fi

KVER="$(uname -r)"
if [ ! -d "/lib/modules/${KVER}/build" ]; then
    echo "ERROR: kernel headers for ${KVER} not found at /lib/modules/${KVER}/build." >&2
    exit 1
fi

# Hardware check: Samsung Galaxy Book
SYS_VENDOR="$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null || true)"
HAS_SAM_ACPI=false
for hid in SAM0427 SAM0428 SAM0429 SAM0430 SAMB430; do
    if compgen -G "/sys/bus/acpi/devices/${hid}:*" >/dev/null; then
        HAS_SAM_ACPI=true
        break
    fi
done

if [[ "$SYS_VENDOR" != "SAMSUNG ELECTRONICS CO., LTD."* ]] || ! $HAS_SAM_ACPI; then
    if $FORCE; then
        echo "WARNING: Samsung Galaxy Book ACPI device not detected (vendor='${SYS_VENDOR}') — installing anyway (--force)"
    else
        echo "ERROR: This system does not look like a Samsung Galaxy Book (vendor='${SYS_VENDOR}')." >&2
        echo "Use --force to install anyway." >&2
        exit 1
    fi
fi

# Remove old version if present (works on both DKMS 2.x and 3.x)
if dkms status -m "${DKMS_NAME}" -v "${DKMS_VER}" 2>/dev/null | grep "${DKMS_NAME}" >/dev/null || [ -d "/var/lib/dkms/${DKMS_NAME}/${DKMS_VER}" ]; then
    echo "Removing existing DKMS module..."
    dkms remove -m "${DKMS_NAME}" -v "${DKMS_VER}" --all 2>/dev/null || true
fi

# Copy source to DKMS tree
echo "Installing source to ${SRC_DIR}..."
rm -rf "${SRC_DIR}"
mkdir -p "${SRC_DIR}/src"
cp -a "${SCRIPT_DIR}/src/battery_rescan.c" "${SRC_DIR}/src/"
cp -a "${SCRIPT_DIR}/src/Makefile" "${SRC_DIR}/src/"
cp -a "${SCRIPT_DIR}/dkms.conf" "${SRC_DIR}/"
chown -R root:root "${SRC_DIR}"
chmod -R go-w "${SRC_DIR}"

# Configure DKMS to sign modules with a MOK key when Secure Boot is enabled
MOK_CERT=""
MOK_KEY=""

if [ "$PKG_MGR" = "dnf" ] && mokutil --sb-state 2>/dev/null | grep "SecureBoot enabled" >/dev/null; then
    MOK_KEY="/etc/pki/akmods/private/private_key.priv"
    MOK_CERT="/etc/pki/akmods/certs/public_key.der"

    if [ ! -f "$MOK_KEY" ] || [ ! -f "$MOK_CERT" ]; then
        echo "Generating MOK key for Secure Boot module signing..."
        $PKG_INSTALL kmodtool akmods mokutil openssl >/dev/null 2>&1 || true
        kmodgenca -a 2>/dev/null || true
    fi

    if [ -f "$MOK_KEY" ] && [ -f "$MOK_CERT" ]; then
        echo "Configuring DKMS to sign modules with Fedora akmods MOK key..."
        mkdir -p /etc/dkms/framework.conf.d
        cat > /etc/dkms/framework.conf.d/battery-rescan-mok-keys.conf << SIGNEOF
# Fedora akmods MOK key for Secure Boot module signing (set up by battery-rescan install.sh)
mok_signing_key=${MOK_KEY}
mok_certificate=${MOK_CERT}
SIGNEOF
    else
        MOK_KEY=""; MOK_CERT=""
    fi
fi

if [ "$PKG_MGR" = "apt" ] && mokutil --sb-state 2>/dev/null | grep "SecureBoot enabled" >/dev/null; then
    if [ -f /var/lib/dkms/mok.key ] && [ -f /var/lib/dkms/mok.pub ]; then
        MOK_KEY="/var/lib/dkms/mok.key"
        MOK_CERT="/var/lib/dkms/mok.pub"
    elif [ -f /var/lib/shim-signed/mok/MOK.priv ] && [ -f /var/lib/shim-signed/mok/MOK.der ]; then
        MOK_KEY="/var/lib/shim-signed/mok/MOK.priv"
        MOK_CERT="/var/lib/shim-signed/mok/MOK.der"
    else
        echo "No MOK signing key found. Trying to set one up..."
        if ! command -v update-secureboot-policy >/dev/null 2>&1 && [ -n "$PKG_INSTALL" ]; then
            $PKG_INSTALL shim-signed >/dev/null 2>&1 || true
        fi
        if command -v update-secureboot-policy >/dev/null 2>&1; then
            update-secureboot-policy --new-key 2>/dev/null || true
        fi
        if [ -f /var/lib/shim-signed/mok/MOK.priv ] && [ -f /var/lib/shim-signed/mok/MOK.der ]; then
            MOK_KEY="/var/lib/shim-signed/mok/MOK.priv"
            MOK_CERT="/var/lib/shim-signed/mok/MOK.der"
        elif [ -f /var/lib/dkms/mok.key ] && [ -f /var/lib/dkms/mok.pub ]; then
            MOK_KEY="/var/lib/dkms/mok.key"
            MOK_CERT="/var/lib/dkms/mok.pub"
        fi
    fi

    if [ -n "$MOK_KEY" ] && [ -n "$MOK_CERT" ]; then
        echo "Configuring DKMS to sign modules with MOK key: $MOK_CERT"
        mkdir -p /etc/dkms/framework.conf.d
        cat > /etc/dkms/framework.conf.d/battery-rescan-mok-keys.conf << SIGNEOF
# MOK key for Secure Boot module signing (set up by battery-rescan install.sh)
mok_signing_key=${MOK_KEY}
mok_certificate=${MOK_CERT}
SIGNEOF
    else
        echo ""
        echo "WARNING: Could not locate or generate a MOK signing key on this system."
        echo "         The module will build unsigned and will not load under Secure Boot."
        echo ""
    fi
fi

dkms_other_kernels() {
    local kdir k
    [ "$PKG_MGR" = "pacman" ] || return 0
    for kdir in /lib/modules/*/build; do
        [ -e "$kdir" ] || continue
        k="${kdir%/build}"; k="${k##*/}"
        [ "$k" = "${KVER}" ] && continue
        [ -e "/lib/modules/$k/vmlinuz" ] || continue
        if dkms install "${DKMS_NAME}/${DKMS_VER}" -k "$k" >/dev/null 2>&1; then
            echo "Also installed for kernel $k"
        else
            echo "WARNING: Not installed for kernel $k (DKMS could not build it there)"
        fi
    done
}

echo "Building DKMS module..."
dkms add "${DKMS_NAME}/${DKMS_VER}"
dkms build "${DKMS_NAME}/${DKMS_VER}"
dkms install "${DKMS_NAME}/${DKMS_VER}"
dkms_other_kernels

# Verify signing and MOK enrollment when Secure Boot is enabled
if mokutil --sb-state 2>/dev/null | grep "SecureBoot enabled" >/dev/null; then
    MOD_PATH=$(find "/lib/modules/${KVER}" -name "${MOD_NAME}.ko*" -print -quit 2>/dev/null || true)
    if [ -n "$MOD_PATH" ]; then
        if ! modinfo "$MOD_PATH" 2>/dev/null | grep -i "^sig" >/dev/null; then
            echo "WARNING: Secure Boot is enabled but the module is NOT signed. Rebuilding..."
            dkms remove -m "${DKMS_NAME}" -v "${DKMS_VER}" --all 2>/dev/null || true
            dkms add "${DKMS_NAME}/${DKMS_VER}"
            dkms build "${DKMS_NAME}/${DKMS_VER}"
            dkms install "${DKMS_NAME}/${DKMS_VER}"
            dkms_other_kernels
            MOD_PATH=$(find "/lib/modules/${KVER}" -name "${MOD_NAME}.ko*" -print -quit 2>/dev/null || true)
            if [ -n "$MOD_PATH" ] && modinfo "$MOD_PATH" 2>/dev/null | grep -i "^sig" >/dev/null; then
                echo "✓ Module is signed for Secure Boot"
            else
                echo "WARNING: Module is still unsigned and will not load under Secure Boot until a DKMS signing key is configured."
            fi
        else
            echo "✓ Module is signed for Secure Boot"
        fi
    fi

    MOK_ENROLL_PENDING=false
    LAST_CERT=""
    if [ -n "$MOK_CERT" ]; then
        CERT_CANDIDATES=("$MOK_CERT")
    else
        CERT_CANDIDATES=(
            /var/lib/dkms/mok.pub
            /var/lib/shim-signed/mok/MOK.der
            /etc/pki/akmods/certs/public_key.der
        )
    fi
    for CERT in "${CERT_CANDIDATES[@]}"; do
        [ -n "$CERT" ] && [ -f "$CERT" ] || continue
        if mokutil --test-key "$CERT" 2>/dev/null | grep "is already enrolled" >/dev/null; then
            echo "✓ MOK signing key is enrolled: $CERT"
            MOK_ENROLL_PENDING=false
            break
        fi
        FP=$(openssl x509 -in "$CERT" -inform DER -noout -fingerprint -sha1 2>/dev/null | sed 's/.*=//' || true)
        if [ -z "$FP" ]; then
            FP=$(openssl x509 -in "$CERT" -inform PEM -noout -fingerprint -sha1 2>/dev/null | sed 's/.*=//' || true)
        fi
        if [ -n "$FP" ] && mokutil --list-new 2>/dev/null | grep -i "$FP" >/dev/null; then
            echo "✓ MOK signing key import is queued (pending reboot): $CERT"
            MOK_ENROLL_PENDING=false
            break
        fi
        MOK_ENROLL_PENDING=true
        LAST_CERT="$CERT"
    done

    if $MOK_ENROLL_PENDING && [ -n "$LAST_CERT" ]; then
        echo ""
        echo "WARNING: MOK signing key is not enrolled in firmware (${LAST_CERT})."
        echo "         Queueing MOK enrollment now (enter a one-time password for the blue MOK screen):"
        mokutil --import "$LAST_CERT" || echo "         Run manually: sudo mokutil --import ${LAST_CERT}"
    fi
fi

# Load automatically on boot
mkdir -p /etc/modules-load.d
echo "${MOD_NAME}" > /etc/modules-load.d/battery-rescan.conf

depmod -a "${KVER}"

# Load immediately so an already-running unplugged boot recovers right away
echo "Loading ${MOD_NAME}..."
modprobe -r "${MOD_NAME}" 2>/dev/null || true
if modprobe "${MOD_NAME}"; then
    echo "✓ ${MOD_NAME} loaded"
else
    echo "WARNING: Could not load ${MOD_NAME} right now (reboot after MOK enrollment if Secure Boot is enabled)."
fi

echo ""
echo "=== Installation complete ==="
echo "Verify after an unplugged cold boot with:"
echo "  ls /sys/class/power_supply/"
echo "  sudo dmesg | grep battery_rescan"
echo ""
echo "To uninstall:"
echo "  sudo bash ${SCRIPT_DIR}/uninstall.sh"
