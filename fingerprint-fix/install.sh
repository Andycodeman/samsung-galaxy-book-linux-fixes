#!/bin/bash
set -euo pipefail

#
# install.sh — Egis match-on-chip fingerprint reader fix (SDCP).
#
# Newer Egis firmware (LighTuning 1c7a:05a1) only keeps an enrolled finger
# when the host talks to it over SDCP. Released libfprint has no SDCP yet, so
# enrolling looks fine but the print is thrown away and every verify fails
# with "Print was not found on the devices storage". This builds libfprint
# from upstream MR !547 (SDCP v2) with three small fixes, as the package
# 'libfprint-sdcp', which replaces 'libfprint'. See README.md.
#
# Arch-based distros only for now (the package is built with makepkg).
#

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
USB_VENDOR="1c7a"
USB_PRODUCTS="05a1"

FORCE=false
NOCHECK=false
while [ $# -gt 0 ]; do
    case "$1" in
        --force) FORCE=true ;;
        --nocheck) NOCHECK=true ;;
        -h|--help)
            echo "Usage: sudo ./install.sh [--force] [--nocheck]"
            echo "  --force    install without the reader / Samsung checks, or rebuild"
            echo "             when libfprint-sdcp is already installed"
            echo "  --nocheck  skip libfprint's test suite during the build"
            exit 0 ;;
        *) echo "ERROR: unknown option: $1 (see --help)" >&2; exit 1 ;;
    esac
    shift
done

echo "=== Egis Fingerprint Reader (SDCP) Fix Installer ==="
echo ""

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Run with sudo" >&2
    exit 1
fi

# makepkg refuses to run as root, so the package is built as the user who
# ran sudo
BUILD_USER="${SUDO_USER:-}"
if [ -z "$BUILD_USER" ] || [ "$BUILD_USER" = "root" ]; then
    echo "ERROR: run this with sudo from your normal user account, not as root." >&2
    echo "       The package is built as that user (makepkg cannot run as root)." >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Distro check: Arch-based only
# ---------------------------------------------------------------------------
DISTRO_ID=""
DISTRO_LIKE=""
if [ -r /etc/os-release ]; then
    # shellcheck source=/dev/null
    . /etc/os-release
    DISTRO_ID="${ID:-}"
    DISTRO_LIKE="${ID_LIKE:-}"
fi

if ! { [[ "$DISTRO_ID" == "arch" || "$DISTRO_LIKE" == *arch* ]] \
        && command -v pacman >/dev/null 2>&1 && command -v makepkg >/dev/null 2>&1; }; then
    echo "ERROR: this fix currently supports Arch-based distros only" >&2
    echo "       (found: ${PRETTY_NAME:-unknown})." >&2
    echo "       On other distros, build libfprint from MR !547 (commit" >&2
    echo "       $(sed -n 's/^_commit=\([0-9a-f]*\).*/\1/p' "$SCRIPT_DIR/arch/PKGBUILD")) with the" >&2
    echo "       patches in arch/ applied; see README.md." >&2
    exit 1
fi

# ---------------------------------------------------------------------------
# Hardware check: Egis match-on-chip reader
# ---------------------------------------------------------------------------
READER=""
for dev in /sys/bus/usb/devices/*; do
    [ -r "$dev/idVendor" ] || continue
    [ "$(cat "$dev/idVendor")" = "$USB_VENDOR" ] || continue
    pid="$(cat "$dev/idProduct")"
    for want in $USB_PRODUCTS; do
        [ "$pid" = "$want" ] && READER="$USB_VENDOR:$pid"
    done
done

VENDOR="$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null || echo unknown)"
PRODUCT="$(cat /sys/class/dmi/id/product_name 2>/dev/null || echo unknown)"

if [ -z "$READER" ]; then
    if $FORCE; then
        echo "WARNING: no supported Egis reader found, continuing under --force"
    else
        echo "ERROR: no Egis fingerprint reader with ID ${USB_VENDOR}:${USB_PRODUCTS} found." >&2
        echo "       Check with: lsusb | grep -i ${USB_VENDOR}" >&2
        echo "       Use --force to install anyway." >&2
        exit 1
    fi
fi
if [ "$VENDOR" != "SAMSUNG ELECTRONICS CO., LTD." ]; then
    if $FORCE; then
        echo "WARNING: not a Samsung machine (vendor=$VENDOR), continuing under --force"
    else
        echo "ERROR: this fix is for Samsung Galaxy Book laptops (DMI vendor: $VENDOR)." >&2
        echo "       Use --force to install anyway." >&2
        exit 1
    fi
fi
echo "Hardware check passed: $VENDOR $PRODUCT, reader ${READER:-none}"

PKGVER="$(sed -n 's/^pkgver=//p' "$SCRIPT_DIR/arch/PKGBUILD")-$(sed -n 's/^pkgrel=//p' "$SCRIPT_DIR/arch/PKGBUILD")"
INSTALLED="$(pacman -Q libfprint-sdcp 2>/dev/null | awk '{print $2}' || true)"
if [ "$INSTALLED" = "$PKGVER" ] && ! $FORCE; then
    echo ""
    echo "libfprint-sdcp $INSTALLED is already installed. Use --force to rebuild it."
    exit 0
fi
echo ""

# ---------------------------------------------------------------------------
# Build dependencies
# ---------------------------------------------------------------------------
echo "Installing build dependencies..."
DEPS=(base-devel git glib2-devel gobject-introspection meson python-cairo
      python-gobject systemd libgudev libgusb openssl pixman)
$NOCHECK || DEPS+=(cairo umockdev)
pacman -S --needed --noconfirm "${DEPS[@]}"
echo ""

# ---------------------------------------------------------------------------
# Build the package as the invoking user
# ---------------------------------------------------------------------------
BUILD_DIR="$(mktemp -d /tmp/libfprint-sdcp.XXXXXX)"
trap 'rm -rf "$BUILD_DIR"' EXIT
cp "$SCRIPT_DIR"/arch/PKGBUILD "$SCRIPT_DIR"/arch/*.patch "$BUILD_DIR"/
chown -R "$BUILD_USER": "$BUILD_DIR"

echo "Building libfprint-sdcp $PKGVER as $BUILD_USER (a few minutes)..."
MAKEPKG_ARGS=(--cleanbuild --noconfirm)
$NOCHECK && MAKEPKG_ARGS+=(--nocheck)
if ! (cd "$BUILD_DIR" && sudo -u "$BUILD_USER" makepkg "${MAKEPKG_ARGS[@]}"); then
    echo "" >&2
    echo "ERROR: the build failed; nothing was installed." >&2
    echo "       If only the tests failed, retry with --nocheck." >&2
    exit 1
fi
PKG="$(find "$BUILD_DIR" -maxdepth 1 -name "libfprint-sdcp-${PKGVER}-*.pkg.tar.zst" | head -n1)"
[ -n "$PKG" ] || { echo "ERROR: built package not found" >&2; exit 1; }
echo ""

# ---------------------------------------------------------------------------
# Install (replaces libfprint; pacman asks before removing it)
# ---------------------------------------------------------------------------
echo "Installing $(basename "$PKG")..."
if pacman -Q libfprint >/dev/null 2>&1 && ! pacman -Q libfprint-sdcp >/dev/null 2>&1; then
    echo "pacman will ask to remove 'libfprint': answer y, libfprint-sdcp replaces it."
fi
pacman -U "$PKG"
pacman -S --needed --noconfirm fprintd

# fprintd is D-Bus activated: stop it so the next client loads the new library
systemctl stop fprintd.service 2>/dev/null || true
echo ""

echo "=== Installation complete ==="
echo ""
# Only on the first install: with libfprint-sdcp already in place, the
# enrolled fingers are real
if [ -z "$INSTALLED" ] && command -v fprintd-list >/dev/null 2>&1 \
        && sudo -u "$BUILD_USER" fprintd-list "$BUILD_USER" 2>/dev/null | grep -q ' - #'; then
    echo "Fingers enrolled before this fix were never stored on the reader."
    echo "Remove them first:   fprintd-delete $BUILD_USER"
    echo ""
fi
echo "Enroll and test a finger (as your user, not with sudo):"
echo "    fprintd-enroll"
echo "    fprintd-verify"
echo "    fprintd-list $BUILD_USER     # the finger must still be listed"
echo ""
echo "To log in or use sudo with it, see README.md (PAM)."
echo "To remove it:  sudo ./uninstall.sh"
