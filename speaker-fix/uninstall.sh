#!/bin/bash
set -e

DKMS_NAME="max98390-hda"
DKMS_VER="1.0"
SRC_DIR="/usr/src/${DKMS_NAME}-${DKMS_VER}"

echo "=== MAX98390 HDA Speaker Driver Uninstaller ==="
echo ""

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Run with sudo" >&2
    exit 1
fi

# Stop and disable systemd services
echo "Stopping services..."
systemctl stop max98390-hda-i2c-setup.service 2>/dev/null || true
systemctl disable max98390-hda-i2c-setup.service 2>/dev/null || true
systemctl stop max98390-hda-check-upstream.service 2>/dev/null || true
systemctl disable max98390-hda-check-upstream.service 2>/dev/null || true

# Unload modules
echo "Unloading modules..."
rmmod snd_hda_scodec_max98390_i2c 2>/dev/null || true
rmmod snd_hda_scodec_max98390 2>/dev/null || true

# Remove DKMS module
echo "Removing DKMS module..."
if dkms status "${DKMS_NAME}/${DKMS_VER}" 2>/dev/null | grep -q "${DKMS_NAME}"; then
    dkms remove "${DKMS_NAME}/${DKMS_VER}" --all
fi

# Remove installed files
echo "Removing installed files..."
rm -f /etc/systemd/system/max98390-hda-i2c-setup.service
rm -f /etc/systemd/system/max98390-hda-check-upstream.service
rm -f /etc/modules-load.d/max98390-hda.conf
rm -f /etc/dracut.conf.d/90-max98390-hda.conf
rm -f /etc/modprobe.d/max98390-strict.conf
rm -f /usr/local/sbin/max98390-hda-i2c-setup.sh
rm -f /usr/local/sbin/max98390-hda-check-upstream.sh
# Windows amp tables, from install.sh --windows or built by hand (README,
# "Native per-amp tables"). Only this driver reads it.
rm -f /lib/firmware/max98390-galaxybook.bin
rm -rf "${SRC_DIR}"

systemctl daemon-reload

echo ""
echo "=== Uninstall complete ==="
echo "Reboot to fully restore the original audio state."
