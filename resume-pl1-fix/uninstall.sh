#!/bin/bash
set -e

echo "=== Lunar Lake Resume PL1 Fix Uninstaller ==="
echo ""

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Run with sudo" >&2
    exit 1
fi

# Put the original PL1 time window back in case a pulse is still pending
if [ -x /usr/local/sbin/rapl-tau-pulse.sh ]; then
    /usr/local/sbin/rapl-tau-pulse.sh restore || true
fi

echo "Removing installed files..."
rm -f /usr/local/sbin/rapl-tau-pulse.sh
rm -f /lib/systemd/system-sleep/rapl-tau-pulse
rm -f /run/rapl-tau-pulse.orig

echo ""
echo "=== Uninstall complete ==="
echo ""
echo "The PL1 time window is no longer touched around suspend. It is reset to"
echo "the firmware value on the next reboot anyway."
