#!/bin/bash
set -euo pipefail

echo "=== Egis Fingerprint Reader (SDCP) Fix Uninstaller ==="
echo ""

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Run with sudo" >&2
    exit 1
fi

if ! pacman -Q libfprint-sdcp >/dev/null 2>&1; then
    echo "libfprint-sdcp is not installed, nothing to do."
    exit 0
fi

echo "Fingers enrolled with the fix stay stored on the reader. To remove them,"
echo "answer n at pacman's prompt below and run 'fprintd-delete \$USER' as your"
echo "user first."
echo ""
echo "Replacing libfprint-sdcp with the distro's libfprint..."
echo "pacman will ask to remove 'libfprint-sdcp': answer y."
pacman -S libfprint

systemctl stop fprintd.service 2>/dev/null || true

echo ""
echo "=== Uninstall complete ==="
echo ""
echo "Without SDCP, this reader cannot keep newly enrolled fingers."
