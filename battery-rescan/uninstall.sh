#!/bin/bash
set -euo pipefail

DKMS_NAME="battery-rescan"
DKMS_VER="1.0"
MOD_NAME="battery_rescan"
SRC_DIR="/usr/src/${DKMS_NAME}-${DKMS_VER}"

echo "=== Galaxy Book Battery Rescan Fix Uninstaller ==="
echo ""

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Run with sudo" >&2
    exit 1
fi

echo "Unloading module..."
modprobe -r "${MOD_NAME}" 2>/dev/null || true

echo "Removing DKMS module..."
if dkms status -m "${DKMS_NAME}" -v "${DKMS_VER}" 2>/dev/null | grep "${DKMS_NAME}" >/dev/null || [ -d "/var/lib/dkms/${DKMS_NAME}/${DKMS_VER}" ]; then
    dkms remove -m "${DKMS_NAME}" -v "${DKMS_VER}" --all || true
fi

echo "Removing installed files..."
rm -f /etc/modules-load.d/battery-rescan.conf
rm -f /etc/dkms/framework.conf.d/battery-rescan-mok-keys.conf
rm -rf "${SRC_DIR}"
depmod -a "$(uname -r)"

echo ""
echo "=== Uninstall complete ==="
