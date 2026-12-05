#!/bin/bash
set -e

#
# install.sh — Lunar Lake post-suspend PL1 throttle workaround installer.
#
# After a long s2idle suspend, Galaxy Book5 (Lunar Lake) CPUs can stay stuck
# at ~400 MHz for ~30 s because the PL1 limiter stays engaged. This installs
# a system-sleep hook that briefly shortens the MMIO PL1 time window after
# resume so the limiter releases right away. See README.md.
#
# What gets installed:
#   /usr/local/sbin/rapl-tau-pulse.sh        (the pulse/restore script)
#   /lib/systemd/system-sleep/rapl-tau-pulse (calls it around suspend)
#

FORCE=false
[ "$1" = "--force" ] && FORCE=true

echo "=== Lunar Lake Resume PL1 Fix Installer ==="
echo ""

# Must be root
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Run with sudo" >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Hardware guard: Samsung + Intel Lunar Lake + MMIO RAPL
# ---------------------------------------------------------------------------
# The bug and the workaround have only been observed on Lunar Lake
# (family 6, model 189). Other generations use the same sysfs interface but
# there is no evidence they need this.

VENDOR="$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null || echo unknown)"
PRODUCT="$(cat /sys/class/dmi/id/product_name 2>/dev/null || echo unknown)"
CPU_VENDOR="$(awk -F': ' '/^vendor_id/ { print $2; exit }' /proc/cpuinfo)"
CPU_FAMILY="$(awk -F': ' '/^cpu family/ { print $2; exit }' /proc/cpuinfo)"
CPU_MODEL="$(awk -F': ' '/^model\t/ { print $2; exit }' /proc/cpuinfo)"
CPU_NAME="$(awk -F': ' '/^model name/ { print $2; exit }' /proc/cpuinfo)"
TAU="/sys/class/powercap/intel-rapl-mmio:0/constraint_0_time_window_us"

if [ "$VENDOR" != "SAMSUNG ELECTRONICS CO., LTD." ]; then
    if $FORCE; then
        echo "WARNING: not a Samsung machine (vendor=$VENDOR), continuing under --force"
    else
        echo "ERROR: this fix is for Samsung Galaxy Book laptops." >&2
        echo "       DMI vendor: $VENDOR (expected: SAMSUNG ELECTRONICS CO., LTD.)" >&2
        echo "       Use --force to install anyway." >&2
        exit 1
    fi
fi

if [ "$CPU_VENDOR" != "GenuineIntel" ] || [ "$CPU_FAMILY" != "6" ] || [ "$CPU_MODEL" != "189" ]; then
    if $FORCE; then
        echo "WARNING: CPU is not Lunar Lake ($CPU_NAME, family $CPU_FAMILY model $CPU_MODEL), continuing under --force"
    else
        echo "ERROR: CPU is not Intel Lunar Lake (family 6, model 189)." >&2
        echo "       Found: $CPU_NAME (family $CPU_FAMILY, model $CPU_MODEL)" >&2
        echo "       The post-suspend 400 MHz PL1 throttle has only been seen on Lunar Lake." >&2
        echo "       Use --force to install anyway." >&2
        exit 1
    fi
fi

if [ ! -w "$TAU" ]; then
    echo "ERROR: $TAU not found or not writable." >&2
    echo "       The MMIO RAPL driver (processor_thermal_rapl) is not loaded." >&2
    exit 1
fi

# The hook only touches constraint 0 when it is the long-term (PL1) limit and
# exits quietly otherwise, so refuse here instead of installing a no-op
CONSTRAINT_NAME="$(cat "$(dirname "$TAU")/constraint_0_name" 2>/dev/null || echo unknown)"
if [ "$CONSTRAINT_NAME" != "long_term" ]; then
    echo "ERROR: MMIO RAPL constraint 0 is '$CONSTRAINT_NAME', expected 'long_term'." >&2
    echo "       The hook would do nothing on this layout, so nothing was installed." >&2
    exit 1
fi

echo "Hardware check passed: $VENDOR $PRODUCT, $CPU_NAME"
echo "Current PL1 time window: $(cat "$TAU") us"
echo ""

# ---------------------------------------------------------------------------
# Install files
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echo "Installing pulse script..."
install -m 755 "${SCRIPT_DIR}/rapl-tau-pulse.sh" /usr/local/sbin/rapl-tau-pulse.sh

echo "Installing system-sleep hook..."
mkdir -p /lib/systemd/system-sleep
install -m 755 "${SCRIPT_DIR}/rapl-tau-pulse-sleep.sh" /lib/systemd/system-sleep/rapl-tau-pulse

# Save the current window now so the very first resume can be handled
/usr/local/sbin/rapl-tau-pulse.sh pre

echo ""
echo "=== Installation complete ==="
echo ""
echo "The hook runs automatically around every suspend. After the next long"
echo "suspend, check that it fired with:"
echo "    journalctl -t rapl-tau-pulse"
echo ""
echo "To remove it:  sudo bash ${SCRIPT_DIR}/uninstall.sh"
