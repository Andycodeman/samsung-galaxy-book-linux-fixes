#!/bin/bash
# Check if the running kernel drives this laptop's MAX98390 amps natively.
# When it does, the stock kernel modules handle everything — this script
# auto-removes the DKMS workaround.
#
# Having the upstream modules is not enough (issue #179): the kernel only
# binds the amps on models its snd-hda-codec-alc269 has a quirk for, and that
# list grows from one kernel to the next. So after the module checks, it asks
# the running kernel: our driver's read-only bound_amps parameter counts the
# amps an in-kernel alc269 fixup has bound. Zero means this kernel can't drive
# this laptop's speakers yet, and the fix stays.
#
# If the Windows amp tables (install.sh --windows) are installed, the fix also
# stays until the kernel has per-amp tuning files for this laptop's codec;
# otherwise the native driver would play with its untuned default.
#
# Anything unexpected keeps the fix. Run with --dry-run to see the decision
# without changing anything.
#
# On the boot where native support is first detected:
#   - Speakers already work (our modules loaded earlier in boot)
#   - This script removes DKMS, services, autoload config
#   - Next reboot uses the native kernel driver instead

DKMS_NAME="max98390-hda"
DKMS_VER="1.0"
UPSTREAM_READY=true
DRY_RUN=false
[ "${1:-}" = "--dry-run" ] && DRY_RUN=true

BOUND_PARAM="/sys/module/snd_hda_scodec_max98390/parameters/bound_amps"
WINDOWS_FW="/lib/firmware/max98390-galaxybook.bin"
# Seconds to wait for the Realtek codec to appear, then for the amps to bind
CODEC_WAIT=60
BIND_WAIT=10

log() { echo "max98390-hda-check: $*"; }

# Print a kernel module's contents, whatever its compression
module_text() {
    case "$1" in
        *.zst) zstdcat "$1" ;;
        *.xz)  xzcat "$1" ;;
        *.gz)  zcat "$1" ;;
        *)     cat "$1" ;;
    esac 2>/dev/null
}

# Print the Realtek codec's Subsystem Id as 8 lowercase hex digits (the form
# the kernel uses in tuning file names, e.g. 144dca08). Fails if there is no
# Realtek codec, or more than one distinct ID.
codec_ssid() {
    local f vendor sub ids=""
    for f in /proc/asound/card*/codec#*; do
        [ -r "$f" ] || continue
        vendor=$(sed -n 's/^Vendor Id: *0x\([0-9a-fA-F]*\).*/\1/p' "$f" | head -1)
        case "${vendor,,}" in 10ec*) ;; *) continue ;; esac
        sub=$(sed -n 's/^Subsystem Id: *0x\([0-9a-fA-F]\{8\}\).*/\1/p' "$f" | head -1)
        [ -n "$sub" ] || continue
        sub="${sub,,}"
        case " $ids " in *" $sub "*) ;; *) ids="$ids $sub" ;; esac
    done
    # shellcheck disable=SC2086  # word-split on purpose: hex IDs only
    set -- $ids
    [ $# -eq 1 ] || return 1
    echo "$1"
}

# Is firmware file $1 where the kernel's loader looks, plain or compressed?
firmware_present() {
    local name="$1" dir ext custom
    custom=$(cat /sys/module/firmware_class/parameters/path 2>/dev/null)
    for dir in ${custom:+"$custom"} "/lib/firmware/updates/$(uname -r)" \
               /lib/firmware/updates "/lib/firmware/$(uname -r)" /lib/firmware; do
        for ext in "" .zst .xz; do
            [ -f "$dir/$name$ext" ] && return 0
        done
    done
    return 1
}

if ! dkms status "${DKMS_NAME}/${DKMS_VER}" 2>/dev/null | grep -q "${DKMS_NAME}"; then
    log "${DKMS_NAME}/${DKMS_VER} not installed via DKMS — nothing to check"
    exit 0
fi

# Check 1: Does serial-multi-instantiate know about MAX98390?
SMI_MODULE=$(find "/lib/modules/$(uname -r)/kernel/drivers/platform/x86" -name "serial-multi-instantiate*" 2>/dev/null | head -1)
if [ -n "$SMI_MODULE" ]; then
    if ! modinfo "$SMI_MODULE" 2>/dev/null | grep -q "alias.*MAX98390"; then
        UPSTREAM_READY=false
        log "serial-multi-instantiate: missing MAX98390 support"
    fi
else
    UPSTREAM_READY=false
    log "serial-multi-instantiate: module not found"
fi

# Check 2: Does snd_hda_codec_alc269 have the max98390 fixup?
ALC_MODULE=$(find "/lib/modules/$(uname -r)/kernel/sound" -name "snd-hda-codec-alc269*" 2>/dev/null | head -1)
if [ -n "$ALC_MODULE" ]; then
    if ! module_text "$ALC_MODULE" | strings | grep -q "alc298-samsung-max98390"; then
        UPSTREAM_READY=false
        log "snd_hda_codec_alc269: missing MAX98390 quirk entries"
    fi
else
    UPSTREAM_READY=false
    log "snd_hda_codec_alc269: module not found"
fi

# Check 3: Is there a native snd-hda-scodec-max98390 in the kernel tree?
NATIVE_MODULE=$(find "/lib/modules/$(uname -r)/kernel/sound" -name "snd-hda-scodec-max98390*" 2>/dev/null | head -1)
# DKMS moves an in-tree module with the same name as ours into its
# original_module folder while ours is installed, and puts it back on
# "dkms remove" (seen with dkms 3.4.4 on Fedora; issue #179)
if [ -z "$NATIVE_MODULE" ]; then
    NATIVE_MODULE=$(find "/var/lib/dkms/${DKMS_NAME}/original_module/$(uname -r)" \
        -name "snd-hda-scodec-max98390.ko*" 2>/dev/null | head -1)
fi
if [ -z "$NATIVE_MODULE" ]; then
    UPSTREAM_READY=false
    log "snd-hda-scodec-max98390: not in kernel tree"
fi

if ! $UPSTREAM_READY; then
    log "upstream not available yet in $(uname -r) — DKMS workaround still needed"
    exit 0
fi

# Check 4: has this kernel's alc269 fixup bound this laptop's amps?
# Wait for the Realtek codec to probe, then give the amps a moment to bind.
waited=0
until SSID=$(codec_ssid) || [ "$waited" -ge "$CODEC_WAIT" ]; do
    sleep 1; waited=$((waited + 1))
done
BOUND=0
for _ in $(seq "$BIND_WAIT"); do
    BOUND=$(cat "$BOUND_PARAM" 2>/dev/null || echo "")
    case "$BOUND" in ''|*[!0-9]*) BOUND="" ;; esac
    [ -n "$BOUND" ] && [ "$BOUND" -gt 0 ] && break
    sleep 1
done
if [ -z "$BOUND" ]; then
    log "can't read $BOUND_PARAM (our driver isn't loaded, or is too old) — keeping DKMS workaround"
    exit 0
fi
if [ "$BOUND" -eq 0 ]; then
    log "$(uname -r) has the MAX98390 modules but no fixup for this laptop" \
        "(codec ${SSID:-unknown}) — DKMS workaround still needed"
    exit 0
fi
if [ -z "$SSID" ]; then
    log "amps are bound, but can't read a single Realtek codec Subsystem Id in /proc/asound — keeping DKMS workaround"
    exit 0
fi

# Check 5: Windows amp tables installed? Then keep them until the kernel has
# its own tuning for this codec, or the speakers would lose their tuning.
if [ -f "$WINDOWS_FW" ]; then
    MISSING=""
    for i in $(seq 0 $((BOUND - 1))); do
        firmware_present "maxim/max98390-hda-${SSID}-${i}.bin" || MISSING="$MISSING $i"
    done
    if [ -n "$MISSING" ]; then
        log "native driver is ready in $(uname -r), but it has no tuning files for codec $SSID" \
            "(maxim/max98390-hda-${SSID}-N.bin), so keeping the Windows amp tables;" \
            "to switch to the native driver anyway, run speaker-fix/uninstall.sh and reboot"
        exit 0
    fi
fi

if $DRY_RUN; then
    log "dry run: native support detected in $(uname -r) ($BOUND amps bound, codec $SSID) — would remove the DKMS workaround"
    exit 0
fi

# --- All checks passed: native support is in this kernel ---
log "=== NATIVE SUPPORT DETECTED in $(uname -r): $BOUND amps bound, codec $SSID ==="
log "Auto-removing DKMS workaround..."

# Stop the I2C device setup service (speakers stay working this session
# because modules are already loaded in memory)
systemctl stop max98390-hda-i2c-setup.service 2>/dev/null || true
systemctl disable max98390-hda-i2c-setup.service 2>/dev/null || true

# Disable this check service too (remove ourselves)
systemctl disable max98390-hda-check-upstream.service 2>/dev/null || true

# Remove DKMS module
if dkms status "${DKMS_NAME}/${DKMS_VER}" 2>/dev/null | grep -q "${DKMS_NAME}"; then
    log "Removing DKMS module..."
    dkms remove "${DKMS_NAME}/${DKMS_VER}" --all 2>/dev/null || true
fi

# The kernel's own driver must be back for the next boot (DKMS restores it)
if ! find "/lib/modules/$(uname -r)" -name "snd-hda-scodec-max98390.ko*" 2>/dev/null | grep -q .; then
    log "WARNING: the kernel's own snd-hda-scodec-max98390 is missing from /lib/modules/$(uname -r)" \
        "after removing DKMS — reinstall this kernel's modules package before rebooting," \
        "or the speakers will be silent"
fi

# Remove installed files
rm -f /etc/systemd/system/max98390-hda-i2c-setup.service
rm -f /etc/systemd/system/max98390-hda-check-upstream.service
rm -f /etc/modules-load.d/max98390-hda.conf
rm -f /etc/dracut.conf.d/90-max98390-hda.conf
# Opt-in strict mode (README): only our driver has this option
rm -f /etc/modprobe.d/max98390-strict.conf
rm -f /usr/local/sbin/max98390-hda-i2c-setup.sh
rm -f /usr/local/sbin/max98390-hda-check-upstream.sh
rm -rf "/usr/src/${DKMS_NAME}-${DKMS_VER}"

systemctl daemon-reload

log "Done. Native kernel driver will take over on next reboot."
log "Speakers continue working this session via already-loaded modules."
