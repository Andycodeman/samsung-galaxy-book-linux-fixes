#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# rapl-tau-pulse.sh — work around Lunar Lake CPUs stuck at ~400 MHz after a
# long s2idle suspend.
#
# After a long suspend, the package PL1 limiter can stay engaged for roughly
# one PL1 time window (Tau, ~32 s on the Galaxy Book5 Pro) even though the
# package draws only a few watts. All cores sit at ~400 MHz and the GPU
# reports throttle reason "pl1" until the window elapses.
#
# Briefly shortening the MMIO PL1 time window right after resume makes the
# limiter re-evaluate and release almost immediately. The original window is
# restored a few seconds later.
#
# The original window is read from sysfs just before each suspend (it comes
# from the firmware's DTT PPCC table, written by the BIOS or thermald), so
# nothing is hardcoded and every model keeps its own value.
#
# Usage: rapl-tau-pulse.sh pre|post|restore
#   pre      save the current PL1 time window (called before suspend)
#   post     pulse the window short and schedule the restore (after resume)
#   restore  write the saved window back

TAG="rapl-tau-pulse"
RAPL_DIR="/sys/class/powercap/intel-rapl-mmio:0"
TAU="${RAPL_DIR}/constraint_0_time_window_us"
STATE="/run/rapl-tau-pulse.orig"

# Short window written right after resume, and how long to keep it
PULSE_US=125000
HOLD_S=5

# A saved window below this is treated as bogus (e.g. a pulse that never got
# restored) and is never saved or restored
MIN_SANE_US=1000000

log() {
    logger -t "$TAG" "$*"
}

# Bail out quietly on hardware without MMIO RAPL or with an unexpected layout
[ -w "$TAU" ] || exit 0
[ "$(cat "${RAPL_DIR}/constraint_0_name" 2>/dev/null)" = "long_term" ] || exit 0

case "$1" in
    pre)
        cur=$(cat "$TAU")
        if [ "$cur" -ge "$MIN_SANE_US" ]; then
            echo "$cur" > "$STATE"
        else
            log "pre: current window ${cur} us looks wrong, keeping previous saved value"
        fi
        ;;
    post)
        if [ ! -r "$STATE" ]; then
            log "post: no saved window (first suspend since install?), skipping pulse"
            exit 0
        fi
        orig=$(cat "$STATE")
        log "post: window ${orig} us, pulsing to ${PULSE_US} us for ${HOLD_S} s"
        echo "$PULSE_US" > "$TAU"
        # A plain background job would be killed when systemd-sleep finishes,
        # leaving the short window in place, so hand the restore to systemd.
        # The transient timer and service are unloaded once they have run.
        if ! systemd-run --no-block --quiet --collect \
            --on-active="$HOLD_S" --timer-property=RemainAfterElapse=no \
            --unit="rapl-tau-restore-$(date +%s%N)" "$0" restore; then
            log "post: systemd-run failed, restoring immediately"
            "$0" restore
        fi
        ;;
    restore)
        orig=$(cat "$STATE" 2>/dev/null)
        if [ -n "$orig" ] && [ "$orig" -ge "$MIN_SANE_US" ]; then
            echo "$orig" > "$TAU"
            log "restore: window back to $(cat "$TAU") us"
        else
            log "restore: no valid saved window, leaving $(cat "$TAU") us"
        fi
        ;;
    *)
        echo "Usage: $0 pre|post|restore" >&2
        exit 1
        ;;
esac
