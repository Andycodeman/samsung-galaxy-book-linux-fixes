#!/bin/bash
# build-patched-libcamera.sh — Build and install patched libcamera with
# unconditional bayer order fix for OV02E10 purple tint.
#
# This script:
#   1. Detects the installed libcamera version
#   2. Installs build dependencies for your distro
#   3. Clones matching libcamera source from git
#   4. Applies the bayer order fix patch
#   5. Builds libcamera
#   6. Installs the patched library (with backup of originals)
#
# The fix makes the Simple pipeline handler ALWAYS recalculate the bayer
# pattern order when sensor transforms (hflip/vflip) are applied, instead
# of only doing so when the sensor reports a changed media bus format code.
# This fixes OV02E10 (and any sensor with the same MODIFY_LAYOUT bug).
#
# Usage: sudo ./build-patched-libcamera.sh
#
# To uninstall: sudo ./build-patched-libcamera.sh --uninstall

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="/tmp/libcamera-bayer-fix-build"
BACKUP_DIR="/var/lib/libcamera-bayer-fix-backup"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

info()  { echo -e "${CYAN}[INFO]${NC} $*"; }
ok()    { echo -e "${GREEN}[OK]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*"; }
die()   { error "$*"; exit 1; }

# ─── Root check ───────────────────────────────────────────────────────
if [[ $EUID -ne 0 ]]; then
    die "This script must be run as root (sudo)."
fi

REAL_USER="${SUDO_USER:-$USER}"

# ─── Installed libcamera version ─────────────────────────────────────
# Keep these two helpers byte-identical with webcam-fix-book5/install.sh
# (camera-relay/tests/test-libcamera-version-detect.sh checks it).
#
# Prints the installed libcamera version as x.y.z: the newer of pkg-config
# and the package manager, or nothing if neither knows one. pkg-config alone
# loses to a stale dev package (Debian stable's libcamera-dev 0.4.0 next to a
# 0.7.1 backport, issue #119); the package manager alone misses /usr/local
# builds and the .pc our own full install writes.
libcamera_installed_version() {
    local pc="" pkg=""
    if command -v pkg-config &>/dev/null; then
        pc=$(pkg-config --modversion libcamera 2>/dev/null || true)
    fi
    if command -v dpkg &>/dev/null; then
        pkg=$(dpkg -l 'libcamera*' 2>/dev/null | awk '/^ii.*libcamera0/ {print $3}' | sort -V | tail -1 || true)
    fi
    if [[ -z "$pkg" ]] && command -v rpm &>/dev/null; then
        pkg=$(rpm -q --qf '%{VERSION}' libcamera 2>/dev/null || true)
        [[ "$pkg" == *"not installed"* ]] && pkg=""
    fi
    if [[ -z "$pkg" ]] && command -v pacman &>/dev/null; then
        pkg=$(pacman -Q libcamera 2>/dev/null | awk '{print $2}' || true)
    fi
    # Strip an epoch ("1:") and anything after x.y.z ("-1~bpo13+1", "+53-f4f8b487")
    pc=$(echo "$pc" | grep -oP '^(\d+:)?\K\d+\.\d+\.\d+' || true)
    pkg=$(echo "$pkg" | grep -oP '^(\d+:)?\K\d+\.\d+\.\d+' || true)
    printf '%s\n' "$pc" "$pkg" | sort -V | tail -1
}

# Prints the version we actually build for distro version $1: 0.7.0 becomes
# 0.7.2 (its SoftISP auto-exposure bug, issue #71), anything else is unchanged.
floor_libcamera_version() {
    if [[ "${1:-}" == "0.7.0" ]]; then
        echo "0.7.2"
    else
        echo "${1:-}"
    fi
}

# ─── Uninstall helpers ───────────────────────────────────────────────
# True if a distro package owns PATH.
pkg_owns() {
    local f="$1"
    if command -v dpkg-query &>/dev/null && dpkg-query -S "$f" &>/dev/null; then return 0; fi
    if command -v rpm &>/dev/null && rpm -qf "$f" &>/dev/null; then return 0; fi
    if command -v pacman &>/dev/null && pacman -Qqo "$f" &>/dev/null; then return 0; fi
    return 1
}

# True if the backed-up libcamera came from the package manager (not a
# source build in /usr/local), judged by its libraries.
libcamera_pkg_managed() {
    local f
    while IFS= read -r f; do
        pkg_owns "${f#"$BACKUP_DIR"}" && return 0
    done < <(find "$BACKUP_DIR" -name 'libcamera*.so*' \( -type f -o -type l \) 2>/dev/null)
    return 1
}

# Remove files the full install added that weren't there before and that no
# package owns. When the build is a different version from the distro's (e.g.
# 0.7.0 built as v0.7.2, issue #71), the new libcamera*.so.X.Y.Z sit next to
# the distro's and ldconfig keeps picking them, so restoring the backup alone
# leaves the patched library loaded against the stock IPA.
remove_unowned_installed_files() {
    local list="$BACKUP_DIR/install-log.txt" f d n=0
    local -a files=() dirs=()
    if [[ -f "$list" ]]; then
        mapfile -t files < <(grep -v '^#' "$list")
    else
        # Backups made before the install log was kept: catch the libraries.
        mapfile -t dirs < <(find "$BACKUP_DIR" -name 'libcamera*.so*' -printf '%h\n' 2>/dev/null | sort -u)
        for d in "${dirs[@]}"; do
            files+=("${d#"$BACKUP_DIR"}"/libcamera*.so*)
        done
    fi
    for f in "${files[@]}"; do
        [[ -n "$f" ]] || continue
        [[ -e "$f" || -L "$f" ]] || continue
        [[ -d "$f" && ! -L "$f" ]] && continue
        [[ -e "$BACKUP_DIR$f" || -L "$BACKUP_DIR$f" ]] && continue   # existed before: restored below
        pkg_owns "$f" && continue
        rm -f "$f" && info "  Removed: $f" && n=$((n + 1))
    done
    # Drop libcamera directories the install created and left empty
    while IFS= read -r d; do
        while [[ "$d" == *libcamera* && -d "$d" ]] && rmdir "$d" 2>/dev/null; do
            d="$(dirname "$d")"
        done
    done < <(printf '%s\n' "${files[@]}" | xargs -r -n1 dirname | sort -ru)
    info "Removed $n file(s) added by the patched build."
}

# Reinstall the libcamera packages that are installed, to put back files the
# backup doesn't cover (e.g. the GStreamer plugin).
reinstall_distro_libcamera() {
    local -a pkgs=()
    if command -v dnf &>/dev/null; then
        mapfile -t pkgs < <(rpm -qa --qf '%{NAME}\n' 'libcamera*' | sort -u)
        [[ ${#pkgs[@]} -gt 0 ]] && { dnf reinstall -y "${pkgs[@]}" || warn "dnf reinstall failed — run: sudo dnf reinstall ${pkgs[*]}"; }
    elif command -v pacman &>/dev/null; then
        mapfile -t pkgs < <(pacman -Qq | grep -E '^(libcamera|gst-plugin-libcamera)' || true)
        [[ ${#pkgs[@]} -gt 0 ]] && { pacman -S --noconfirm "${pkgs[@]}" || warn "pacman reinstall failed — run: sudo pacman -S ${pkgs[*]}"; }
    elif command -v apt-get &>/dev/null; then
        mapfile -t pkgs < <(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 2>/dev/null | awk '$1 == "ii" && $2 ~ /libcamera/ {print $2}')
        [[ ${#pkgs[@]} -gt 0 ]] && { apt-get install --reinstall -y "${pkgs[@]}" || warn "apt reinstall failed — run: sudo apt install --reinstall ${pkgs[*]}"; }
    fi
    return 0
}

# Stock libcamera ignores exposureTarget, so ov02e10-0.7.2.yaml left in place
# after restoring it gives a green tint (issue #142). Swap our 0.7.2 file (our
# header line + exposureTarget) for the standard ov02e10.yaml; leave anything
# else, including no file (uninstall.sh removes it before calling us).
restore_stock_tuning_file() {
    local dir dst src
    src="$(dirname "$SCRIPT_DIR")/ov02e10.yaml"
    for dir in /usr/local/share/libcamera/ipa/simple /usr/share/libcamera/ipa/simple; do
        dst="$dir/ov02e10.yaml"
        if grep -qs '^# Tuning file for OmniVision OV02E10' "$dst" && grep -qs 'exposureTarget' "$dst"; then
            if [[ -f "$src" ]]; then
                install -m 644 "$src" "$dst"
                ok "Replaced the 0.7.2 tuning file with the standard ov02e10.yaml: $dst"
            else
                warn "$dst is the 0.7.2 tuning file, which needs the patched libcamera,"
                warn "  and ov02e10.yaml isn't next to this script to replace it. Re-run ../install.sh."
            fi
        fi
    done
}

# ─── Uninstall mode ──────────────────────────────────────────────────
if [[ "${1:-}" == "--uninstall" ]]; then
    echo ""
    echo "=============================================="
    echo "  Uninstall Patched libcamera"
    echo "=============================================="
    echo ""

    if [[ ! -d "$BACKUP_DIR" ]]; then
        die "No backup found at $BACKUP_DIR — nothing to restore."
    fi

    # Check if the system libcamera version has changed since backup
    # (e.g., distro upgrade). Restoring stale backup files over a newer
    # version would break ABI compatibility and potentially brick camera.
    # The backup records the version that was built (0.7.0 floored to 0.7.2),
    # so floor the current one too rather than relying on the patched .pc.
    BACKUP_VERSION=$(cat "$BACKUP_DIR/version" 2>/dev/null || echo "")
    CURRENT_VERSION=$(floor_libcamera_version "$(libcamera_installed_version)")

    STALE_BACKUP=false
    if [[ -n "$BACKUP_VERSION" && -n "$CURRENT_VERSION" ]]; then
        # Extract just major.minor.patch for comparison. Backups made before
        # the #71 floor recorded 0.7.0 for what is now built as 0.7.2.
        BACKUP_VER_CLEAN=$(echo "$BACKUP_VERSION" | grep -oP '^\d+\.\d+\.\d+' || echo "$BACKUP_VERSION")
        BACKUP_VER_CLEAN=$(floor_libcamera_version "$BACKUP_VER_CLEAN")
        CURRENT_VER_CLEAN=$(echo "$CURRENT_VERSION" | grep -oP '^\d+\.\d+\.\d+' || echo "$CURRENT_VERSION")
        if [[ "$BACKUP_VER_CLEAN" != "$CURRENT_VER_CLEAN" ]]; then
            STALE_BACKUP=true
        fi
    elif [[ -z "$BACKUP_VERSION" ]]; then
        # No version file — backup predates this check. Warn but proceed.
        warn "Backup has no version marker (created before v0.3.25)."
        warn "Cannot verify version match — proceeding with restore."
        warn "If this breaks, reinstall libcamera from your package manager."
    fi

    if $STALE_BACKUP; then
        warn "libcamera version changed since backup ($BACKUP_VER_CLEAN → $CURRENT_VER_CLEAN)"
        warn "Restoring stale backup would break the system — skipping restore."
        info "Removing stale backup and reinstalling from package manager..."
        if libcamera_pkg_managed; then
            remove_unowned_installed_files
        fi
        rm -rf "$BACKUP_DIR"

        # Reinstall from distro package manager
        reinstall_distro_libcamera

        ldconfig 2>/dev/null || true
        rm -f /etc/profile.d/libcamera-ipa-path.sh
        restore_stock_tuning_file
        ok "Stale backup removed. libcamera reinstalled from package manager."
        echo ""
        exit 0
    fi

    PKG_MANAGED=false
    libcamera_pkg_managed && PKG_MANAGED=true
    if $PKG_MANAGED; then
        info "Removing files added by the patched build..."
        remove_unowned_installed_files
    fi

    info "Restoring original libcamera files (version: ${BACKUP_VERSION:-unknown})..."
    while IFS= read -r backup_file; do
        rel_path="${backup_file#$BACKUP_DIR}"
        # Skip the version marker and the install log
        [[ "$backup_file" == "$BACKUP_DIR/version" ]] && continue
        [[ "$backup_file" == "$BACKUP_DIR/install-log.txt" ]] && continue
        if [[ -L "$backup_file" ]]; then
            # Symlinks too: e.g. libcamera.so.0.7 -> libcamera.so.0.7.0
            ln -sfn "$(readlink "$backup_file")" "$rel_path"
            echo "'$backup_file' -> '$rel_path' (symlink)"
        elif [[ -f "$backup_file" ]]; then
            cp -v "$backup_file" "$rel_path"
        fi
    done < <(find "$BACKUP_DIR" \( -type f -o -type l \))

    if $PKG_MANAGED; then
        info "Reinstalling distro libcamera packages (restores files not in the backup)..."
        reinstall_distro_libcamera
    fi

    ldconfig 2>/dev/null || true
    rm -rf "$BACKUP_DIR"
    # Clean up IPA path env file
    rm -f /etc/profile.d/libcamera-ipa-path.sh
    restore_stock_tuning_file
    ok "Original libcamera restored."
    echo ""
    exit 0
fi

# ─── Detect distro ───────────────────────────────────────────────────
detect_distro() {
    if [[ -f /etc/os-release ]]; then
        . /etc/os-release
        case "$ID" in
            ubuntu|debian|linuxmint|pop|zorin)
                DISTRO="debian"
                DISTRO_NAME="$PRETTY_NAME"
                ;;
            fedora)
                DISTRO="fedora"
                DISTRO_NAME="$PRETTY_NAME"
                ;;
            arch|manjaro|endeavouros|cachyos)
                DISTRO="arch"
                DISTRO_NAME="$PRETTY_NAME"
                ;;
            opensuse*|suse*)
                DISTRO="suse"
                DISTRO_NAME="$PRETTY_NAME"
                ;;
            *)
                DISTRO="unknown"
                DISTRO_NAME="$PRETTY_NAME"
                ;;
        esac
    else
        DISTRO="unknown"
        DISTRO_NAME="Unknown"
    fi
}

# ─── Detect installed libcamera version ──────────────────────────────
detect_libcamera_version() {
    LIBCAMERA_VERSION=""
    LIBCAMERA_GIT_TAG=""

    LIBCAMERA_VERSION=$(libcamera_installed_version)

    if [[ -z "$LIBCAMERA_VERSION" ]]; then
        die "libcamera is not installed. Run install.sh (it installs libcamera first), or install libcamera from your package manager, then re-run this script."
    fi

    # Extract version number (e.g., "0.6.0" from "0.6.0+53-f4f8b487-dirty" or "0.6.0-1.fc43")
    local ver_clean
    ver_clean=$(echo "$LIBCAMERA_VERSION" | grep -oP '^\d+\.\d+\.\d+' || true)

    if [[ -z "$ver_clean" ]]; then
        # Try alternate format (e.g., "0.6.0")
        ver_clean=$(echo "$LIBCAMERA_VERSION" | grep -oP '\d+\.\d+\.\d+' | head -1 || true)
    fi

    if [[ -z "$ver_clean" ]]; then
        warn "Could not parse version from: $LIBCAMERA_VERSION"
        warn "Will try to build from latest source."
        LIBCAMERA_GIT_TAG="master"
        return
    fi

    LIBCAMERA_VERSION_CLEAN="$ver_clean"

    # Map to git tag
    LIBCAMERA_GIT_TAG="v${ver_clean}"

    # Floor 0.7.0 to 0.7.2. libcamera 0.7.0's SoftISP AGC breaks auto-exposure
    # (again10 = gain(1.0) truncates the float to the integer code 1 -> ~0.0625x,
    # so the "too bright" branch never lowers exposure and bright scenes blow out
    # to white). Fixed in 0.7.1 (commit 02277d4c). 0.7.2 shares the 0.7 soname, so
    # building it in place of 0.7.0 is safe and also wins the ldconfig tie for
    # direct-libcamera apps. (issue #71)
    if [[ "$ver_clean" == "0.7.0" ]]; then
        info "Distro libcamera is 0.7.0, which has the SoftISP auto-exposure bug — building 0.7.2 instead (issue #71)."
        LIBCAMERA_GIT_TAG="v0.7.2"
        LIBCAMERA_VERSION_CLEAN="0.7.2"
    fi
}

# ─── Install build dependencies ──────────────────────────────────────
install_deps_debian() {
    info "Installing build dependencies (Debian/Ubuntu)..."
    apt-get update -qq
    apt-get install -y --no-install-recommends \
        git \
        meson \
        ninja-build \
        pkg-config \
        python3-yaml \
        python3-ply \
        python3-jinja2 \
        libgnutls28-dev \
        libudev-dev \
        libyaml-dev \
        libevent-dev \
        libgstreamer1.0-dev \
        libgstreamer-plugins-base1.0-dev \
        libdrm-dev \
        libjpeg-dev \
        libsdl2-dev \
        libtiff-dev \
        openssl \
        libssl-dev \
        libdw-dev \
        libunwind-dev \
        cmake
}

install_deps_fedora() {
    info "Installing build dependencies (Fedora)..."
    dnf install -y \
        git \
        meson \
        ninja-build \
        gcc \
        gcc-c++ \
        pkgconfig \
        python3-pyyaml \
        python3-ply \
        python3-jinja2 \
        gnutls-devel \
        systemd-devel \
        libyaml-devel \
        libevent-devel \
        gstreamer1-devel \
        gstreamer1-plugins-base-devel \
        libdrm-devel \
        libjpeg-turbo-devel \
        SDL2-devel \
        libtiff-devel \
        openssl-devel \
        elfutils-devel \
        libunwind-devel \
        cmake \
        rpm-build \
        dnf-plugins-core

    # Install build dependencies from the libcamera spec file
    info "Installing libcamera build dependencies from spec..."
    dnf builddep -y libcamera 2>&1 || warn "dnf builddep failed — may need manual deps"
}

install_deps_arch() {
    info "Installing build dependencies (Arch)..."
    pacman -S --noconfirm --needed \
        git \
        meson \
        ninja \
        pkgconf \
        python-yaml \
        python-ply \
        python-jinja \
        gnutls \
        systemd-libs \
        libyaml \
        libevent \
        gstreamer \
        gst-plugins-base \
        libdrm \
        libjpeg-turbo \
        sdl2 \
        libtiff \
        openssl \
        elfutils \
        libunwind \
        cmake
}

install_deps() {
    case "$DISTRO" in
        debian) install_deps_debian ;;
        fedora) install_deps_fedora ;;
        arch)   install_deps_arch ;;
        *)
            warn "Unknown distro '$DISTRO_NAME'. Skipping dependency installation."
            warn "You may need to install build dependencies manually."
            warn "Required: git meson ninja pkg-config python3-yaml python3-ply python3-jinja2"
            warn "          gnutls-dev libudev-dev libyaml-dev libevent-dev gstreamer-dev"
            ;;
    esac
}

# ─── Find libcamera .so files ────────────────────────────────────────
find_libcamera_libs() {
    LIBCAMERA_LIB_DIR=""

    # First, try to detect which libcamera is ACTUALLY loaded at runtime
    # (handles cases where /usr/local overrides /usr/lib)
    if command -v qcam &>/dev/null; then
        LIBCAMERA_LIB_DIR=$(ldd "$(which qcam)" 2>/dev/null | grep 'libcamera.so' | head -1 | sed 's|.*=> \(.*\)/libcamera.so.*|\1|' || true)
        if [[ -n "$LIBCAMERA_LIB_DIR" ]]; then
            info "Detected runtime library: $LIBCAMERA_LIB_DIR (from qcam)"
        fi
    fi

    # If runtime detection failed, check common locations
    # IMPORTANT: /usr/local FIRST — it takes priority in linker search order
    if [[ -z "$LIBCAMERA_LIB_DIR" ]]; then
        for dir in /usr/local/lib64 /usr/local/lib/x86_64-linux-gnu /usr/local/lib \
                   /usr/lib64 /usr/lib/x86_64-linux-gnu /usr/lib; do
            if [[ -f "$dir/libcamera.so" ]] || ls "$dir"/libcamera.so.* &>/dev/null 2>&1; then
                LIBCAMERA_LIB_DIR="$dir"
                break
            fi
        done
    fi

    if [[ -z "$LIBCAMERA_LIB_DIR" ]]; then
        # Try ldconfig
        LIBCAMERA_LIB_DIR=$(ldconfig -p 2>/dev/null | grep 'libcamera.so ' | head -1 | sed 's|.*=> \(.*\)/libcamera.so.*|\1|' || true)
    fi

    if [[ -z "$LIBCAMERA_LIB_DIR" ]]; then
        die "Cannot find libcamera.so. Run install.sh (it installs libcamera first), or install libcamera from your package manager, then re-run this script."
    fi

    # Find IPA module directory (match the lib directory we found)
    LIBCAMERA_IPA_DIR=""
    # First try under the same prefix as the library
    local lib_prefix="${LIBCAMERA_LIB_DIR%%/lib*}"
    for dir in "${lib_prefix}/lib64/libcamera" \
               "${lib_prefix}/lib/x86_64-linux-gnu/libcamera" \
               "${lib_prefix}/lib/libcamera" \
               /usr/local/lib64/libcamera /usr/local/lib/x86_64-linux-gnu/libcamera \
               /usr/local/lib/libcamera /usr/lib64/libcamera \
               /usr/lib/x86_64-linux-gnu/libcamera /usr/lib/libcamera; do
        if [[ -d "$dir" ]]; then
            LIBCAMERA_IPA_DIR="$dir"
            break
        fi
    done
}

# ─── Apply patch using sed (more robust than patch files) ────────────
apply_patch_sed() {
    local simple_cpp="$BUILD_DIR/libcamera/src/libcamera/pipeline/simple/simple.cpp"

    if [[ ! -f "$simple_cpp" ]]; then
        die "Cannot find simple.cpp at expected path: $simple_cpp"
    fi

    info "Applying bayer order fix..."

    # v0.7 approach (issue #62): keep videoFormat matching the sensor's media bus
    # code — newer IPU7 kernels enforce V4L2 link validation and reject a mismatch
    # with EPIPE / "Broken pipe" — and feed the SoftISP a separately-computed
    # ispFormat carrying the true flipped Bayer order instead. This mirrors
    # bayer-fix-v0.7.patch (the NixOS overlay patch for the same issue); keep the
    # two in sync.
    #
    # Primary target is the v0.6+ source shape, which already has the
    #   if (format.code == pipeConfig->code) { ... } else { ... }
    # bayer block that v0.7 builds on. Very old libcamera (v0.5:
    #   inputCfg.pixelFormat = pipeConfig->captureFormat;   directly, no
    # videoFormat/link-validation split) predates the link validation this fix
    # targets, so it keeps the older heuristic (inputCfg-only override) as a
    # legacy path.

    python3 - "$simple_cpp" << 'PYEOF'
import sys, re

filepath = sys.argv[1]
with open(filepath, 'r') as f:
    content = f.read()

# The replacement code: compute corrected bayer order for SoftISP debayer
replacement_block = r'''{
\t\t/*
\t\t * Override the bayer order for the SoftISP debayer based on the
\t\t * actual sensor transform. Some sensors (e.g. OV02E10) set
\t\t * V4L2_CTRL_FLAG_MODIFY_LAYOUT on flip controls but never update
\t\t * the media bus format code. The V4L2 capture format stays as the
\t\t * native bayer order, but the physical pixel data has shifted.
\t\t * We leave the V4L2 format unchanged (driver rejects changes) and
\t\t * only tell the SoftISP debayer the correct pattern.
\t\t */
\t\tBayerFormat inputBayer = BayerFormat::fromPixelFormat(ORIGINAL_EXPR);
\t\tif (inputBayer.isValid()) {
\t\t\tinputBayer.order = data->sensor_->bayerOrder(config->combinedTransform());
\t\t\tinputCfg.pixelFormat = inputBayer.toPixelFormat();
\t\t} else {
\t\t\tinputCfg.pixelFormat = ORIGINAL_EXPR;
\t\t}
\t}'''

patched = False

# Try v0.7 structure first (v0.6+ source shape). Split videoFormat
# (kernel-facing, must match the sensor's media bus code or newer IPU7 kernels
# reject the link with EPIPE / "Broken pipe") from ispFormat (SoftISP-facing,
# carries the corrected flipped Bayer order). This mirrors bayer-fix-v0.7.patch,
# the NixOS overlay patch for the same issue — keep both in sync (issue #62).
#
# The OV02E10 primary path (format.code == pipeConfig->code) is behaviourally
# identical to the older v0.6 patch: videoFormat stays the bus code, and the
# SoftISP gets (bus order ^ HFlip). The change is that the *else* branch (sensor
# actually changed its bus code) now mirrors the already-corrected videoFormat
# instead of XOR-ing HFlip a second time on top of it.
decl_pattern = (
    r'(V4L2PixelFormat\s+videoFormat;\s*\n)'
    r'(\s*)if\s*\(format\.code == pipeConfig->code\)\s*\{\s*\n'
    r'(\s*)videoFormat = video->toV4L2PixelFormat\(pipeConfig->captureFormat\);\s*\n'
    r'(\s*)\}\s*else\s*\{'
)
m = re.search(decl_pattern, content)
if m:
    outer_indent = m.group(2)
    inner_indent = m.group(3)
    close_indent = m.group(4)

    if_isp_block = (
        f'{inner_indent}/*\n'
        f'{inner_indent} * The sensor may have flipped its physical Bayer readout without\n'
        f'{inner_indent} * updating the media bus code. Keep videoFormat matching the bus\n'
        f'{inner_indent} * code so kernel link validation passes (newer IPU7 kernels reject\n'
        f'{inner_indent} * a mismatch with EPIPE / "Broken pipe"), and feed the SoftISP a\n'
        f'{inner_indent} * separate ispFormat carrying the true flipped order.\n'
        f'{inner_indent} *\n'
        f'{inner_indent} * OV02E10 shifts its Bayer pattern for HFlip only, not VFlip\n'
        f'{inner_indent} * (confirmed on 940XHA/960XHA). bayerOrder() XORs both flip bits,\n'
        f'{inner_indent} * which is wrong once VFlip is in the composed transform (e.g.\n'
        f'{inner_indent} * a Rot180 mounting correction) — XOR only the HFlip bit there.\n'
        f'{inner_indent} * A driver fixed to keep the Bayer order constant under flips\n'
        f'{inner_indent} * drops V4L2_CTRL_FLAG_MODIFY_LAYOUT; bayerOrder() then ignores\n'
        f'{inner_indent} * the transform, and the order is left alone.\n'
        f'{inner_indent} * Set LIBCAMERA_BAYER_ORDER=0..3 to force BGGR/GBRG/GRBG/RGGB.\n'
        f'{inner_indent} */\n'
        f'{inner_indent}BayerFormat cfgBayer = BayerFormat::fromPixelFormat(pipeConfig->captureFormat);\n'
        f'{inner_indent}if (cfgBayer.isValid()) {{\n'
        f'{inner_indent}\tBayerFormat::Order origOrder = cfgBayer.order;\n'
        f'{inner_indent}\tbool flipsMoveBayer =\n'
        f'{inner_indent}\t\tdata->sensor_->bayerOrder(Transform::HFlip) !=\n'
        f'{inner_indent}\t\tdata->sensor_->bayerOrder(Transform::Identity);\n'
        f'{inner_indent}\tconst char *bayerEnv = std::getenv("LIBCAMERA_BAYER_ORDER");\n'
        f'{inner_indent}\tif (bayerEnv) {{\n'
        f'{inner_indent}\t\tint bo = std::atoi(bayerEnv);\n'
        f'{inner_indent}\t\tif (bo >= 0 && bo <= 3)\n'
        f'{inner_indent}\t\t\tcfgBayer.order = static_cast<BayerFormat::Order>(bo);\n'
        f'{inner_indent}\t}} else if (data->sensor_->model() == "ov02e10") {{\n'
        f'{inner_indent}\t\tif (flipsMoveBayer)\n'
        f'{inner_indent}\t\t\tcfgBayer.order = static_cast<BayerFormat::Order>(\n'
        f'{inner_indent}\t\t\t\tstatic_cast<int>(origOrder) ^\n'
        f'{inner_indent}\t\t\t\t(static_cast<int>(config->combinedTransform()) & 1));\n'
        f'{inner_indent}\t}} else {{\n'
        f'{inner_indent}\t\tcfgBayer.order = data->sensor_->bayerOrder(config->combinedTransform());\n'
        f'{inner_indent}\t}}\n'
        f'{inner_indent}\tispFormat = cfgBayer.toV4L2PixelFormat();\n'
        f'{inner_indent}\tLOG(SimplePipeline, Warning)\n'
        f'{inner_indent}\t\t<< "[BAYER-FIX] transform="\n'
        f'{inner_indent}\t\t<< static_cast<int>(config->combinedTransform())\n'
        f'{inner_indent}\t\t<< " origOrder=" << static_cast<int>(origOrder)\n'
        f'{inner_indent}\t\t<< " newOrder=" << static_cast<int>(cfgBayer.order)\n'
        f'{inner_indent}\t\t<< " model=" << data->sensor_->model()\n'
        f'{inner_indent}\t\t<< " override=" << (bayerEnv ? bayerEnv : "auto")\n'
        f'{inner_indent}\t\t<< " modifyLayout=" << flipsMoveBayer;\n'
        f'{inner_indent}}} else {{\n'
        f'{inner_indent}\tispFormat = videoFormat;\n'
        f'{inner_indent}}}\n'
    )

    new_block = (
        f'{m.group(1)}{outer_indent}V4L2PixelFormat ispFormat;\n'
        f'{outer_indent}if (format.code == pipeConfig->code) {{\n'
        f'{inner_indent}videoFormat = video->toV4L2PixelFormat(pipeConfig->captureFormat);\n'
        f'{if_isp_block}'
        f'{close_indent}}} else {{'
    )
    content = content[:m.start()] + new_block + content[m.end():]

    # else branch (sensor changed its bus code): videoFormat already carries the
    # corrected order — mirror it into ispFormat rather than recomputing.
    else_pattern = r'videoFormat = cfgBayer\.toV4L2PixelFormat\(\);\s*\n(\s*)\}'
    em = re.search(else_pattern, content[m.start():])
    if em:
        abs_start = m.start() + em.start()
        abs_end = m.start() + em.end()
        line_start = content.rfind('\n', 0, abs_start) + 1
        stmt_indent = re.match(r'^(\s*)', content[line_start:]).group(1)
        content = content[:abs_start] + (
            f'videoFormat = cfgBayer.toV4L2PixelFormat();\n'
            f'{stmt_indent}ispFormat = videoFormat;\n'
            f'{em.group(1)}}}'
        ) + content[abs_end:]
    else:
        print("WARNING: could not mirror else-branch videoFormat into ispFormat", file=sys.stderr)

    # Feed the SoftISP the corrected ispFormat instead of the raw videoFormat.
    content, n = re.subn(
        r'inputCfg\.pixelFormat\s*=\s*videoFormat\.toPixelFormat\(\)\s*;',
        'inputCfg.pixelFormat = ispFormat.toPixelFormat();', content, count=1)
    if n == 0:
        print("ERROR: could not redirect inputCfg.pixelFormat to ispFormat", file=sys.stderr)
        sys.exit(1)

    result = content
    patched = True
    print("Patched v0.7-style: videoFormat stays bus-code-matched, ispFormat feeds the SoftISP")

# Try v0.5 pattern: inputCfg.pixelFormat = pipeConfig->captureFormat;
if not patched:
    v05_pattern = r'inputCfg\.pixelFormat\s*=\s*pipeConfig->captureFormat\s*;'
    m = re.search(v05_pattern, content)
    if m:
        line_start = content.rfind('\n', 0, m.start()) + 1
        indent = re.match(r'^(\s*)', content[line_start:]).group(1)

        new_code = (
            f'/*\n'
            f'{indent} * Override bayer order for SoftISP based on actual sensor transform.\n'
            f'{indent} * OV02E10 sets MODIFY_LAYOUT but never updates format code.\n'
            f'{indent} * bayerOrder() uses standard CFA XOR (HFlip=bit0, VFlip=bit1) but\n'
            f'{indent} * OV02E10 only shifts the bayer pattern for HFlip, not VFlip.\n'
            f'{indent} * We XOR the native order with just the HFlip component (bit 0).\n'
            f'{indent} * A driver fixed to keep the Bayer order constant under flips\n'
            f'{indent} * drops MODIFY_LAYOUT (bayerOrder() then ignores the transform),\n'
            f'{indent} * and the order is left alone.\n'
            f'{indent} * Set LIBCAMERA_BAYER_ORDER=0..3 to manually override (BGGR/GBRG/GRBG/RGGB).\n'
            f'{indent} */\n'
            f'{indent}BayerFormat inputBayer = BayerFormat::fromPixelFormat(pipeConfig->captureFormat);\n'
            f'{indent}if (inputBayer.isValid()) {{\n'
            f'{indent}\tBayerFormat::Order origOrder = inputBayer.order;\n'
            f'{indent}\tbool flipsMoveBayer =\n'
            f'{indent}\t\tdata->sensor_->bayerOrder(Transform::HFlip) !=\n'
            f'{indent}\t\tdata->sensor_->bayerOrder(Transform::Identity);\n'
            f'{indent}\tconst char *bayerEnv = std::getenv("LIBCAMERA_BAYER_ORDER");\n'
            f'{indent}\tif (bayerEnv) {{\n'
            f'{indent}\t\tint bo = std::atoi(bayerEnv);\n'
            f'{indent}\t\tif (bo >= 0 && bo <= 3)\n'
            f'{indent}\t\t\tinputBayer.order = static_cast<BayerFormat::Order>(bo);\n'
            f'{indent}\t}} else if (flipsMoveBayer) {{\n'
            f'{indent}\t\t/* OV02E10: HFlip shifts bayer by 1 in X, VFlip does not\n'
            f'{indent}\t\t * shift (even readout window height). Only XOR with bit 0\n'
            f'{indent}\t\t * of the transform (HFlip component). */\n'
            f'{indent}\t\tint t = static_cast<int>(config->combinedTransform()) & 1;\n'
            f'{indent}\t\tinputBayer.order = static_cast<BayerFormat::Order>(\n'
            f'{indent}\t\t\tstatic_cast<int>(origOrder) ^ t);\n'
            f'{indent}\t}}\n'
            f'{indent}\tLOG(SimplePipeline, Warning)\n'
            f'{indent}\t\t<< "[BAYER-FIX] transform="\n'
            f'{indent}\t\t<< static_cast<int>(config->combinedTransform())\n'
            f'{indent}\t\t<< " origOrder=" << static_cast<int>(origOrder)\n'
            f'{indent}\t\t<< " newOrder=" << static_cast<int>(inputBayer.order)\n'
            f'{indent}\t\t<< " origFmt=" << pipeConfig->captureFormat\n'
            f'{indent}\t\t<< " newFmt=" << inputBayer.toPixelFormat()\n'
            f'{indent}\t\t<< " override=" << (bayerEnv ? bayerEnv : "auto")\n'
            f'{indent}\t\t<< " modifyLayout=" << flipsMoveBayer;\n'
            f'{indent}\tinputCfg.pixelFormat = inputBayer.toPixelFormat();\n'
            f'{indent}}} else {{\n'
            f'{indent}\tinputCfg.pixelFormat = pipeConfig->captureFormat;\n'
            f'{indent}}}'
        )

        result = content[:m.start()] + new_code + content[m.end():]
        patched = True
        print("Patched v0.5 inputCfg.pixelFormat with bayer order override")

if not patched:
    # Check if already patched (v0.7 ispFormat split, or the older inputBayer form)
    if 'ispFormat' in content or ('inputBayer.order' in content and 'bayerOrder' in content):
        print("Source appears already patched (ispFormat or inputBayer.order found)")
        result = content
    else:
        print("ERROR: Could not find inputCfg.pixelFormat assignment to patch", file=sys.stderr)
        print("Searched for the v0.7 videoFormat/ispFormat split and the legacy v0.5 pattern.", file=sys.stderr)
        sys.exit(1)

# ── Second patch: Add diagnostic LOG at converter_/swIsp_ dispatch ──
# This tells us which code path actually receives the inputCfg.
# Pattern: "if (data->converter_) {"
dispatch_pattern = r'if\s*\(data->converter_\)\s*\{'
dm = re.search(dispatch_pattern, result)
if dm:
    line_start = result.rfind('\n', 0, dm.start()) + 1
    indent = re.match(r'^(\s*)', result[line_start:]).group(1)

    diag_log = (
        f'LOG(SimplePipeline, Warning)\n'
        f'{indent}\t<< "[BAYER-FIX] dispatch: converter_="\n'
        f'{indent}\t<< (data->converter_ ? "YES" : "no")\n'
        f'{indent}\t<< " swIsp_=" << (data->swIsp_ ? "YES" : "no")\n'
        f'{indent}\t<< " inputCfg.pixelFormat=" << inputCfg.pixelFormat;\n'
        f'{indent}'
    )
    result = result[:dm.start()] + diag_log + result[dm.start():]
    print("Added dispatch diagnostic LOG before converter_/swIsp_ branch")
else:
    print("WARNING: Could not find converter_ dispatch to add diagnostic", file=sys.stderr)

# ── Third patch: Add #include <cstdlib> for std::getenv ──
if '#include <cstdlib>' not in result:
    # Insert after the first #include line
    first_include = re.search(r'^#include\s+[<"].*[>"]', result, re.MULTILINE)
    if first_include:
        insert_pos = result.find('\n', first_include.start()) + 1
        result = result[:insert_pos] + '#include <cstdlib>\n' + result[insert_pos:]
        print("Added #include <cstdlib> for std::getenv/std::atoi")

with open(filepath, 'w') as f:
    f.write(result)
PYEOF

    if [[ $? -ne 0 ]]; then
        die "Failed to apply patch. The libcamera source may have an unexpected structure."
    fi

    ok "Patch applied successfully."
}

# ─── Detect meson build options from installed libcamera ─────────────
detect_build_options() {
    MESON_OPTIONS=(
        -Dgstreamer=enabled
        -Dv4l2=true
        -Dqcam=disabled
        -Dcam=disabled
        -Dlc-compliance=disabled
        -Dtest=false
        -Ddocumentation=disabled
    )

    # Match the prefix and libdir of the detected library location
    local prefix="${LIBCAMERA_LIB_DIR%%/lib*}"
    [[ -z "$prefix" ]] && prefix="/usr"

    if [[ "$LIBCAMERA_LIB_DIR" == */lib64* ]]; then
        MESON_OPTIONS+=(-Dprefix="$prefix" -Dlibdir=lib64)
    elif [[ "$LIBCAMERA_LIB_DIR" == */x86_64-linux-gnu* ]]; then
        MESON_OPTIONS+=(-Dprefix="$prefix" -Dlibdir=lib/x86_64-linux-gnu)
    else
        MESON_OPTIONS+=(-Dprefix="$prefix")
    fi

    info "Build prefix: $prefix (library target: $LIBCAMERA_LIB_DIR)"
}

# ─── Main ─────────────────────────────────────────────────────────────

echo ""
echo "=============================================="
echo "  libcamera Bayer Order Fix Builder"
echo "  (OV02E10 purple tint fix)"
echo "=============================================="
echo ""

# Step 1: Detect environment
info "Detecting environment..."
detect_distro
ok "Distro: $DISTRO_NAME ($DISTRO)"

detect_libcamera_version
ok "libcamera version: $LIBCAMERA_VERSION (tag: $LIBCAMERA_GIT_TAG)"

find_libcamera_libs
ok "Library dir: $LIBCAMERA_LIB_DIR"
[[ -n "${LIBCAMERA_IPA_DIR:-}" ]] && ok "IPA dir: $LIBCAMERA_IPA_DIR"

echo ""

# Step 2: Install build dependencies
info "Installing build dependencies..."
install_deps
ok "Build dependencies installed."
echo ""

# Step 3: Get source
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

USE_SRPM=false

# Fedora must build from the distro source RPM. Never fall
# back to a git clone here: with libcamera in /usr/lib64 a clone build takes
# the libraries-only install in step 8, which leaves the build runpath in
# libcamera.so. libcamera then thinks it is not installed, looks for the IPA
# proxy worker in a build tree that no longer exists, and the soft ISP fails
# (RAW only, no usable webcam). If the source RPM can't be prepared, stop now:
# nothing has been backed up or replaced yet, so the stock libcamera keeps
# working (with the purple tint) and install.sh can retry later.
prepare_srpm_source() {
    SRPM_DIR="$BUILD_DIR/srpmbuild"
    RPM_BUILD="$BUILD_DIR/rpmbuild"
    mkdir -p "$SRPM_DIR" "$RPM_BUILD"/{SOURCES,SPECS}

    # The exact package that is installed, so the build matches the
    # libcamera-ipa and rpm database version (and install.sh's version check).
    local pkg_nvr srpm_name pkg_ver pkg_rel
    pkg_nvr=$(rpm -q --qf '%{NAME}-%{VERSION}-%{RELEASE}\n' libcamera 2>/dev/null | head -1 || true)
    srpm_name=$(rpm -q --qf '%{SOURCERPM}\n' libcamera 2>/dev/null | head -1 || true)
    pkg_ver=$(rpm -q --qf '%{VERSION}\n' libcamera 2>/dev/null | head -1 || true)
    pkg_rel=$(rpm -q --qf '%{RELEASE}\n' libcamera 2>/dev/null | head -1 || true)
    if [[ -z "$pkg_nvr" || "$pkg_nvr" == *"not installed"* || "$srpm_name" != *.src.rpm ]]; then
        error "The libcamera package is not installed from an RPM."
        return 1
    fi
    info "Installed package: $pkg_nvr (source: $srpm_name)"

    # 1. dnf from the distro's source repos. dnf5 (Fedora 41+) uses --srpm,
    #    dnf4 uses --source; try both rather than guess the dnf version.
    if dnf download --srpm "$pkg_nvr" --destdir "$SRPM_DIR" 2>&1 \
       || dnf download --source "$pkg_nvr" --destdir "$SRPM_DIR" 2>&1; then
        :
    else
        warn "dnf could not download $srpm_name."
    fi

    # 2. Fedora's build system keeps every build's source RPM, including
    #    ones the mirrors have dropped. Only works for Fedora's own builds.
    if [[ ! -f "$SRPM_DIR/$srpm_name" ]]; then
        local koji_url="https://kojipkgs.fedoraproject.org/packages/libcamera/$pkg_ver/$pkg_rel/src/$srpm_name"
        info "Trying Fedora Koji: $koji_url"
        curl -fsSL --connect-timeout 20 --retry 3 -o "$SRPM_DIR/$srpm_name" "$koji_url" 2>&1 \
            || { rm -f "$SRPM_DIR/$srpm_name"; warn "Koji download failed."; }
    fi

    # Only the exact source RPM of the installed package is accepted, never
    # a different version that happened to be downloaded.
    local srpm_file="$SRPM_DIR/$srpm_name"
    if [[ ! -f "$srpm_file" ]]; then
        error "Could not download the libcamera source RPM ($srpm_name). Check your network."
        return 1
    fi
    ok "Downloaded: $(basename "$srpm_file")"

    if ! rpm -i --define "_topdir $RPM_BUILD" "$srpm_file" 2>&1; then
        error "Could not unpack $(basename "$srpm_file")."
        return 1
    fi

    local spec_file
    spec_file=$(ls "$RPM_BUILD/SPECS/"*.spec 2>/dev/null | head -1 || true)
    if [[ -z "$spec_file" ]]; then
        error "No spec file in $(basename "$srpm_file")."
        return 1
    fi

    # Prep only (extract + apply distro patches). --nodeps: %prep doesn't need
    # the BuildRequires; a missing one shows up clearly at meson setup instead.
    info "Preparing source with Fedora patches..."
    local prep_log="$BUILD_DIR/rpmbuild-prep.log"
    if ! rpmbuild -bp --nodeps --define "_topdir $RPM_BUILD" "$spec_file" >"$prep_log" 2>&1; then
        tail -20 "$prep_log"
        error "rpmbuild -bp failed (log: $prep_log)."
        return 1
    fi

    # Find the prepared tree: the meson.build that declares project('libcamera').
    # rpm 4.20+ (Fedora 41+) nests it as BUILD/<name>-build/<name>-<ver>.
    local prepped_src="" meson_file
    while IFS= read -r meson_file; do
        if grep -q "project.*libcamera" "$meson_file" 2>/dev/null; then
            prepped_src="$(dirname "$meson_file")"
            break
        fi
    done < <(find "$RPM_BUILD/BUILD" -maxdepth 3 -name "meson.build" 2>/dev/null)

    if [[ -z "$prepped_src" || ! -d "$prepped_src" ]]; then
        error "Could not find the prepared libcamera source. Contents of BUILD dir:"
        ls -la "$RPM_BUILD/BUILD/" 2>/dev/null || true
        return 1
    fi

    info "Found source at: $prepped_src"
    if ! mv "$prepped_src" "$BUILD_DIR/libcamera"; then
        error "Could not move the prepared source to $BUILD_DIR/libcamera."
        return 1
    fi
    return 0
}

if [[ "$DISTRO" == "fedora" ]]; then
    info "Fedora detected — using the source RPM for the installed libcamera..."
    if ! prepare_srpm_source; then
        rm -rf "$BUILD_DIR"
        die "Could not prepare the Fedora libcamera source RPM (see the error above). Nothing was changed."
    fi
    USE_SRPM=true
    ok "Source prepared with Fedora patches."
fi

# Non-Fedora distros: build from the upstream git tag
if [[ "$USE_SRPM" != "true" ]]; then
    info "Cloning libcamera source (${LIBCAMERA_GIT_TAG})..."

    if ! git clone --depth 1 --branch "$LIBCAMERA_GIT_TAG" \
        https://git.libcamera.org/libcamera/libcamera.git \
        "$BUILD_DIR/libcamera" 2>&1; then

        warn "Could not clone tag $LIBCAMERA_GIT_TAG — trying master..."
        git clone --depth 1 \
            https://git.libcamera.org/libcamera/libcamera.git \
            "$BUILD_DIR/libcamera" 2>&1
        LIBCAMERA_GIT_TAG="master"

        # Re-detect version from source
        if [[ -f "$BUILD_DIR/libcamera/meson.build" ]]; then
            SRC_VER=$(grep "version :" "$BUILD_DIR/libcamera/meson.build" | head -1 | grep -oP "'[\d.]+'") || true
            [[ -n "$SRC_VER" ]] && info "Source version: $SRC_VER"
        fi
    fi

    ok "Source cloned."
fi
echo ""

# Step 4: Apply patch
apply_patch_sed
echo ""

# Step 4b: OV02E10 sensor helper and static sensor properties
# The helper (IPA module) gives AGC the sensor's gain model, black level and
# exposure margin; the properties (libcamera.so) give its pixel size and the
# sensor delays. Without the delays libcamera assumes exposure 2 / gain 1 /
# vblank 2 frames, and the AGC can oscillate or end up saturated; with the
# measured ones it settled in every test run. All values were measured on a
# 960XHA (black level from minimum-exposure frames, gain linear in code/16 up
# to 15.5x, frame = max(height + vblank, exposure + 5) lines, a new exposure
# and a gain written during a frame both complete in the next one).
# Each insertion is checked afterwards (issue #72): a silent no-op dies here
# instead of reporting success.
info "Adding OV02E10 sensor helper and sensor properties..."
SRC="$BUILD_DIR/libcamera"
HELPER_FILE=""
for candidate in "$SRC/src/ipa/libipa/camera_sensor_helper.cpp" \
                 "$SRC/src/libcamera/sensor/camera_sensor_helper.cpp"; do
    [[ -f "$candidate" ]] && { HELPER_FILE="$candidate"; break; }
done
PROPS_FILE="$SRC/src/libcamera/sensor/camera_sensor_properties.cpp"
[[ -f "$PROPS_FILE" ]] || PROPS_FILE="$SRC/src/libcamera/camera_sensor_properties.cpp"
[[ -n "$HELPER_FILE" ]] || die "Could not find camera_sensor_helper.cpp in the libcamera source."

if ! python3 - "$HELPER_FILE" "$PROPS_FILE" "$SRC" << 'PYEOF'
import os, re, sys

helper_cpp, props_cpp, root = sys.argv[1], sys.argv[2], sys.argv[3]
helper_h = os.path.splitext(helper_cpp)[0] + ".h"

# Sensor helper
src = open(helper_cpp).read()
if "CameraSensorHelperOv02e10" in src:
    print("helper: already present")
else:
    header = open(helper_h).read() if os.path.exists(helper_h) else ""
    if "gain_ = AnalogueGainLinear" in src:
        body = ["\t\t/* From dark frame measurement: 0x40 at 10bits. */",
                "\t\tblackLevel_ = 4096;" if "blackLevel_" in header else None,
                "\t\tgain_ = AnalogueGainLinear{ 1, 0, 0, 16 };",
                "\t\texposureMargin_ = 5;" if "exposureMargin_" in header else None]
    else:  # before libcamera 0.7
        body = ["\t\tgainType_ = AnalogueGainLinear;",
                "\t\tgainConstants_.linear = { 1, 0, 0, 16 };"]
    if re.search(r'^REGISTER_CAMERA_SENSOR_HELPER\(CameraSensorHelper\w+,', src, re.M):
        register = 'REGISTER_CAMERA_SENSOR_HELPER(CameraSensorHelperOv02e10, "ov02e10")'
    else:
        register = 'REGISTER_CAMERA_SENSOR_HELPER("ov02e10", CameraSensorHelperOv02e10)'
    block = ("class CameraSensorHelperOv02e10 : public CameraSensorHelper\n{\npublic:\n"
             "\tCameraSensorHelperOv02e10()\n\t{\n"
             + "".join(line + "\n" for line in body if line)
             + "\t}\n};\n" + register + "\n\n")
    anchor = re.search(r'^#endif.*__DOXYGEN__', src, re.M)
    if anchor:
        src = src[:anchor.start()] + block + src[anchor.start():]
    elif "namespace ipa" not in src:
        src += "\n" + block  # before libcamera 0.7 the helpers end the file
    else:
        sys.exit("helper: anchor '#endif ... __DOXYGEN__' not found")
    open(helper_cpp, "w").write(src)
    print("helper: added")

# Static sensor properties
if not os.path.exists(props_cpp):
    print("properties: no camera_sensor_properties.cpp in this libcamera, skipped")
    sys.exit(0)
src = open(props_cpp).read()
if '{ "ov02e10"' in src:
    print("properties: already present")
    sys.exit(0)
props_h = os.path.join(root, "include/libcamera/internal/camera_sensor_properties.h")
header = open(props_h).read() if os.path.exists(props_h) else ""
entry = ['\t\t{ "ov02e10", {',
         '\t\t\t.unitCellSize = { 1120, 1120 },',
         '\t\t\t.testPatternModes = {',
         '\t\t\t\t{ controls::draft::TestPatternModeOff, 0 },',
         '\t\t\t},']
if "sensorDelays" in header:
    entry += ['\t\t\t.sensorDelays = {',
              '\t\t\t\t.exposureDelay = 1,',
              '\t\t\t\t.gainDelay = 1,',
              '\t\t\t\t.vblankDelay = 1,',
              '\t\t\t\t.hblankDelay = 1',
              '\t\t\t},']
entry += ['\t\t} },']
anchor = re.search(r'sensorProps = \{\n', src)
if not anchor:
    sys.exit("properties: anchor 'sensorProps = {' not found")
src = src[:anchor.end()] + "\n".join(entry) + "\n" + src[anchor.end():]
open(props_cpp, "w").write(src)
print("properties: added" + (" (with sensor delays)" if "sensorDelays" in header else " (no sensor delays in this libcamera)"))
PYEOF
then
    die "Could not add the OV02E10 sensor helper or properties (see above)."
fi

grep -q 'class CameraSensorHelperOv02e10' "$HELPER_FILE" \
    && grep -qE 'REGISTER_CAMERA_SENSOR_HELPER\(.*"ov02e10"' "$HELPER_FILE" \
    || die "OV02E10 sensor helper is not in $HELPER_FILE after insertion."
ok "OV02E10 sensor helper in the source."
if [[ -f "$PROPS_FILE" ]]; then
    grep -q '{ "ov02e10"' "$PROPS_FILE" || die "OV02E10 sensor properties are not in $PROPS_FILE after insertion."
    ok "OV02E10 sensor properties in the source."
fi
echo ""

# Determine install strategy (used by step 4c and step 8):
# - SRPM build: full install (distro source, matching signatures)
# - /usr/local prefix: full install (built from source, no distro packages to preserve)
# - Distro package paths (/usr/lib*): .so-only install (preserve distro IPA signatures)
USE_FULL_INSTALL=false
INSTALL_MODE_MSG=""
if [[ "$USE_SRPM" == "true" ]]; then
    USE_FULL_INSTALL=true
    INSTALL_MODE_MSG="Full install: built from distro source RPM."
elif [[ "$LIBCAMERA_LIB_DIR" == /usr/local/* ]]; then
    USE_FULL_INSTALL=true
    INSTALL_MODE_MSG="Full install: library is in /usr/local (built from source, not distro package)."
elif [[ "$DISTRO" == "arch" ]]; then
    # Arch: must use full install. The .so-only approach leaves build-tree
    # paths embedded in the library (IPA search path becomes //src/ipa)
    # because meson install is what rewrites the rpath. Arch's IPA signature
    # checking falls back to non-sandboxed mode when signatures don't match,
    # so this is safe.
    USE_FULL_INSTALL=true
    INSTALL_MODE_MSG="Full install: Arch Linux (so-only install breaks IPA path resolution)."
elif [[ "$DISTRO" == "debian" || "$DISTRO" == "ubuntu" ]]; then
    # Ubuntu/Debian: IPA modules must match the patched library's build hash.
    # The .so-only approach preserves distro IPA .sign files which were built
    # against the original library — causing signature mismatch and camera failure.
    USE_FULL_INSTALL=true
    INSTALL_MODE_MSG="Full install: Ubuntu/Debian (IPA modules must match patched library)."
fi

# Step 4g: any libcamera version — sensor-keep-flips.patch. CameraSensorLegacy
# clears HFLIP/VFLIP whenever a camera manager starts, also in a process that
# only lists cameras (WirePlumber restarting, which camera-relay triggers right
# after it starts). An app streaming at that moment gets an upside-down picture
# and, with the OV02E10's layout-modifying flips, a green tint. The patch only
# clears flips that modify the layout and restores them right away. It changes
# libcamera.so only, so libraries-only installs get it too.
LEGACY_CPP="$BUILD_DIR/libcamera/src/libcamera/sensor/camera_sensor_legacy.cpp"
if [[ -f "$LEGACY_CPP" && -f "$SCRIPT_DIR/sensor-keep-flips.patch" ]]; then
    if grep -q 'savedFlips' "$LEGACY_CPP"; then
        info "Sensor flips already preserved — skipping sensor-keep-flips.patch."
    elif (cd "$BUILD_DIR/libcamera" && git apply "$SCRIPT_DIR/sensor-keep-flips.patch"); then
        ok "sensor-keep-flips.patch applied."
    else
        warn "sensor-keep-flips.patch did not apply — building without it."
    fi
    echo ""
fi

# Step 4c: libcamera 0.7.2 only — SoftISP tuning patches from the NixOS module
# (PR #102). They are cut against 0.7.2 and do not apply to other versions.
# install.sh selects ov02e10-0.7.2.yaml only when they are in the installed IPA.
# Full installs only: awb-skip-saturated changes the SwIspStats layout shared by
# libcamera.so and the IPA, so a .so-only install (distro IPA kept) would pass
# the stock IPA statistics it misreads, breaking AGC, AWB and black level.
# Not on a master clone either: master's meson.build can still read 0.7.2, but
# the patches only apply to the v0.7.2 release.
SWISP_SRC_VER=$(grep -m1 -oP "^\s*version\s*:\s*'\K[0-9.]+" "$BUILD_DIR/libcamera/meson.build" || true)
SWISP_APPLIED=false
if [[ "$SWISP_SRC_VER" == "0.7.2" && "$USE_SRPM" != "true" && "$LIBCAMERA_GIT_TAG" == "master" ]]; then
    info "Building libcamera master, not the v0.7.2 release — skipping SoftISP tuning patches."
    echo ""
elif [[ -n "$SWISP_SRC_VER" ]] && [[ "$(printf '%s\n' 0.8 "$SWISP_SRC_VER" | sort -V | head -1)" == "0.8" ]]; then
    # 0.8 excludes saturated pixels from AWB itself and moved AGC to libipa
    # (exposure target is tuning data there), so none of the four is needed.
    info "libcamera $SWISP_SRC_VER — SoftISP tuning patches not needed (0.7.2 only)."
    echo ""
elif [[ "$SWISP_SRC_VER" == "0.7.2" && "$USE_FULL_INSTALL" != "true" ]]; then
    info "libcamera 0.7.2, but this is a libraries-only install (distro IPA kept)."
    info "Skipping SoftISP tuning patches: they must be in libcamera.so and the IPA together."
    echo ""
elif [[ "$SWISP_SRC_VER" == "0.7.2" ]]; then
    info "libcamera 0.7.2 — applying SoftISP tuning patches..."
    cp -a "$BUILD_DIR/libcamera" "$BUILD_DIR/libcamera.orig"
    # agc-min-gain-step keeps againMinStep at one gain code or more. Fedora's
    # 0.7.2-4+ source RPM already does that (0002-fix-ov01a10-flickering.patch:
    # againMinStep = one gain-code step), so that patch can't apply there and
    # isn't needed; skip it rather than dropping all four.
    SWISP_PATCHES=(blc-channel-levels agc-min-gain-step awb-skip-saturated agc-exposure-target)
    if grep -q 'camHelper_->gain(againMin + 1)' "$BUILD_DIR/libcamera/src/ipa/simple/soft_simple.cpp" 2>/dev/null; then
        info "  Source already sets the AGC gain step from the gain codes (distro patch) — skipping agc-min-gain-step."
        SWISP_PATCHES=(blc-channel-levels awb-skip-saturated agc-exposure-target)
    fi
    if (cd "$BUILD_DIR/libcamera" && for p in "${SWISP_PATCHES[@]}"; do
            git apply "$SCRIPT_DIR/$p.patch" || { echo "  $p.patch did not apply" >&2; exit 1; }; done); then
        ok "SoftISP tuning patches applied."
        SWISP_APPLIED=true
        rm -rf "$BUILD_DIR/libcamera.orig"
    else
        warn "SoftISP tuning patches did not apply — building with the bayer fix only."
        warn "Step 10 installs the standard ov02e10.yaml (the 0.7.2 tuning file needs these patches)."
        rm -rf "$BUILD_DIR/libcamera" && mv "$BUILD_DIR/libcamera.orig" "$BUILD_DIR/libcamera"
    fi
    echo ""
fi

# Step 4d: libcamera 0.8.0 only — let the SoftISP lengthen the sensor frame in
# low light (softisp-frame-length.patch). It does nothing unless the tuning file
# sets Agc maxFrameDuration. Cut against the v0.8.0 release, and it changes the
# IPA and the pipeline handler together, so full installs only.
FRAMELEN_APPLIED=false
if [[ "$SWISP_SRC_VER" == "0.8.0" && "$LIBCAMERA_GIT_TAG" != "master" && "$USE_FULL_INSTALL" == "true" \
      && -f "$SCRIPT_DIR/softisp-frame-length.patch" ]]; then
    info "libcamera 0.8.0 — applying SoftISP frame length patch..."
    if (cd "$BUILD_DIR/libcamera" && git apply "$SCRIPT_DIR/softisp-frame-length.patch"); then
        ok "SoftISP frame length patch applied."
        FRAMELEN_APPLIED=true
    else
        warn "SoftISP frame length patch did not apply — building without it."
    fi
    echo ""
fi

# Step 4e: libcamera 0.8.0 only — SoftISP start-up and steadiness fixes.
# awb-fast-start.patch: libipa's AWB eases every change in at 20% per update,
# so the picture starts with a colour cast that takes 2-3 seconds to clear;
# this lets it converge without smoothing for its first 3 updates.
# agc-hold-steady.patch: in a steady scene the AGC keeps making small
# corrections, which flicker across the top of the picture; this holds
# exposure and gain once settled. Needs softisp-frame-length.patch (4d).
# Cut against the v0.8.0 release; full installs only, like 4d.
if [[ "$SWISP_SRC_VER" == "0.8.0" && "$LIBCAMERA_GIT_TAG" != "master" && "$USE_FULL_INSTALL" == "true" ]]; then
    for softisp_patch in awb-fast-start.patch agc-hold-steady.patch; do
        [[ -f "$SCRIPT_DIR/$softisp_patch" ]] || continue
        info "libcamera 0.8.0 — applying $softisp_patch..."
        if (cd "$BUILD_DIR/libcamera" && git apply "$SCRIPT_DIR/$softisp_patch"); then
            ok "$softisp_patch applied."
        else
            warn "$softisp_patch did not apply — building without it."
        fi
    done
    echo ""
fi

# Step 4f: any libcamera with the GPU debayer (0.7+) — gpu-debayer-texel-centre.patch.
# When the output is smaller than the native size (1920x1080 from the OV02E10's
# 1928x1088) the unpacked-Bayer shader scales, and a few rows and columns come
# out as magenta or blue lines (rows 240 and 720, columns 720 and 1201). The
# shader is built into libcamera.so, so libraries-only installs get it too.
UNPACKED_FRAG="$BUILD_DIR/libcamera/src/libcamera/shaders/bayer_unpacked.frag"
if [[ -f "$UNPACKED_FRAG" && -f "$SCRIPT_DIR/gpu-debayer-texel-centre.patch" ]]; then
    if grep -q 'vec2 snap' "$UNPACKED_FRAG"; then
        info "GPU debayer already samples at texel centres — skipping gpu-debayer-texel-centre.patch."
    elif (cd "$BUILD_DIR/libcamera" && git apply "$SCRIPT_DIR/gpu-debayer-texel-centre.patch"); then
        ok "gpu-debayer-texel-centre.patch applied."
    else
        warn "gpu-debayer-texel-centre.patch did not apply — building without it."
    fi
    echo ""
fi

# Step 5: Verify patch
info "Verifying patch..."
if grep -qE 'ispFormat|inputBayer\.order' "$BUILD_DIR/libcamera/src/libcamera/pipeline/simple/simple.cpp"; then
    ok "Patch verified — bayer order override for SoftISP debayer present."
else
    die "Patch verification failed — neither ispFormat nor inputBayer.order found in patched source."
fi
echo ""

# Step 6: Configure and build
info "Configuring build with meson..."
detect_build_options

cd "$BUILD_DIR/libcamera"
meson setup builddir "${MESON_OPTIONS[@]}" 2>&1 | tail -20

info "Building (this may take 5-10 minutes)..."
ninja -C builddir 2>&1 | tail -5

ok "Build completed."

# Issue #72: the OV02E10 helper lives in the Software ISP IPA module, so check
# it reached the built module, not just the source. If the linker dropped its
# registration (seen on Arch, #50/#52), say so loudly but keep going: stopping
# here would also lose the bayer fix, which is in libcamera.so.
IPA_SO=$(find builddir/src/ipa -name 'ipa_soft_*.so' -print -quit 2>/dev/null || true)
if [[ -z "$IPA_SO" ]]; then
    warn "No Software ISP IPA module in the build — can't check the OV02E10 sensor helper."
elif ! grep -qa 'ov02e10' "$IPA_SO"; then
    warn "The OV02E10 sensor helper is in the source but not in $(basename "$IPA_SO"):"
    warn "  the linker dropped it. AGC will use raw gain codes and libcamera will log"
    warn "  'Failed to create camera sensor helper for ov02e10'. Please report this."
else
    ok "OV02E10 sensor helper is in $(basename "$IPA_SO")."
    if [[ "$USE_FULL_INSTALL" != "true" ]]; then
        warn "Libraries-only install: the distro IPA module is kept, so the OV02E10 sensor"
        warn "  helper won't be used. The sensor properties are in libcamera.so and will be."
    fi
fi
echo ""

# Step 7: Backup originals
# An existing backup is only valid while the patched library it belongs to is
# still installed. If a system update has put stock libcamera back (version
# change, same-version rebuild, or 0.7.0 -> 0.7.2), the backup is stale:
# merging the new stock files into it would leave two libcamera versions for
# --uninstall to restore. Judge by the [BAYER-FIX] marker in the installed
# library rather than version numbers, which miss same-version rebuilds.
#
# Check the library the newest soname link (e.g. libcamera.so.0.7) resolves to,
# i.e. the one apps actually load, not just any libcamera.so.X.Y.Z: a patched
# build of a different version from the distro's (0.7.0 built as 0.7.2, #71)
# stays on disk unowned after an update, still carrying the marker, while
# ldconfig moves the link to a newer stock library.
#
# When we can't tell (no soname link found, or this build doesn't carry the
# marker either), keep the backup: replacing it would back up the still-patched
# library as the "original".
SKIP_BACKUP=false
if [[ -d "$BACKUP_DIR" ]]; then
    OLD_BACKUP_VERSION=$(cat "$BACKUP_DIR/version" 2>/dev/null || echo "unknown")
    ACTIVE_SONAME_LINK=$(find -H "$LIBCAMERA_LIB_DIR" -maxdepth 1 -type l -regextype posix-extended \
        -regex '.*/libcamera\.so\.[0-9]+(\.[0-9]+)?' 2>/dev/null | sort -V | tail -1 || true)
    ACTIVE_LIB=""
    [[ -n "$ACTIVE_SONAME_LINK" ]] && ACTIVE_LIB=$(readlink -f "$ACTIVE_SONAME_LINK" 2>/dev/null || true)
    if [[ -n "$ACTIVE_LIB" ]] && grep -qs 'BAYER-FIX' "$ACTIVE_LIB"; then
        info "Patched libcamera still active ($ACTIVE_LIB) — keeping existing backup (version: $OLD_BACKUP_VERSION)."
        SKIP_BACKUP=true
    elif [[ -z "$ACTIVE_LIB" ]] || ! grep -qs 'BAYER-FIX' builddir/src/libcamera/libcamera.so.*; then
        warn "Can't tell whether the patched libcamera is still active (${ACTIVE_LIB:-no soname link found}) — keeping existing backup (version: $OLD_BACKUP_VERSION)."
        SKIP_BACKUP=true
    else
        warn "Stock libcamera is back (${ACTIVE_LIB:-no soname link found}; system update?) — replacing stale backup (version: $OLD_BACKUP_VERSION)."
        if libcamera_pkg_managed; then
            info "Removing files left over from the previous patched build..."
            remove_unowned_installed_files
        fi
        rm -rf "$BACKUP_DIR"
    fi
fi

if [[ "$SKIP_BACKUP" != "true" ]]; then
info "Backing up original libcamera files..."
mkdir -p "$BACKUP_DIR/$LIBCAMERA_LIB_DIR"

for f in "$LIBCAMERA_LIB_DIR"/libcamera*.so*; do
    if [[ -f "$f" ]]; then
        cp -a "$f" "$BACKUP_DIR/$LIBCAMERA_LIB_DIR/"
    fi
done

# Backup IPA modules too
if [[ -n "${LIBCAMERA_IPA_DIR:-}" && -d "$LIBCAMERA_IPA_DIR" ]]; then
    mkdir -p "$BACKUP_DIR/$LIBCAMERA_IPA_DIR"
    cp -a "$LIBCAMERA_IPA_DIR"/* "$BACKUP_DIR/$LIBCAMERA_IPA_DIR/" 2>/dev/null || true
fi

# Backup libexec (IPA proxy workers) for full install
LIB_PREFIX="${LIBCAMERA_LIB_DIR%%/lib*}"
LIBCAMERA_LIBEXEC_DIR=""
for dir in "${LIB_PREFIX}/libexec/libcamera" /usr/local/libexec/libcamera /usr/libexec/libcamera; do
    if [[ -d "$dir" ]]; then
        LIBCAMERA_LIBEXEC_DIR="$dir"
        mkdir -p "$BACKUP_DIR/$dir"
        cp -a "$dir"/* "$BACKUP_DIR/$dir/" 2>/dev/null || true
        break
    fi
done

# Record the libcamera version so uninstall can detect stale backups
# (e.g., after a distro upgrade changes the system libcamera version)
echo "${LIBCAMERA_VERSION_CLEAN:-$LIBCAMERA_VERSION}" > "$BACKUP_DIR/version"

ok "Originals backed up to $BACKUP_DIR (version: ${LIBCAMERA_VERSION_CLEAN:-$LIBCAMERA_VERSION})"
fi
echo ""

# Step 8: Install
cd "$BUILD_DIR/libcamera"
# Marker for step 9: installs keep the build's modification times, so check
# change times (which a copy can't keep) against this instead.
touch "$BUILD_DIR/.install-start"

# Install strategy (USE_FULL_INSTALL) was decided before step 4c.
[[ -n "$INSTALL_MODE_MSG" ]] && info "$INSTALL_MODE_MSG"

if [[ "$USE_FULL_INSTALL" == "true" ]]; then
    info "Installing patched libcamera (full install)..."
    ninja -C builddir install 2>&1 | tail -10
    # Keep meson's list of installed files so --uninstall can remove the ones
    # that weren't there before (see remove_unowned_installed_files).
    cp builddir/meson-logs/install-log.txt "$BACKUP_DIR/install-log.txt" 2>/dev/null || true
    ldconfig 2>/dev/null || true
    ok "Patched libcamera installed (full install)."
else
    # Distro package: ONLY replace .so files, NOT IPA modules.
    # IPA modules are signed at build time. Replacing them with our build's
    # modules would break IPA signature validation → "No camera detected".
    info "Installing patched libcamera (libraries only, preserving distro IPA modules)..."

    BUILD_LIB_DIR="builddir/src/libcamera"
    INSTALLED_COUNT=0

    for built_so in "$BUILD_LIB_DIR"/libcamera*.so*; do
        if [[ -f "$built_so" && ! -L "$built_so" ]]; then
            so_name=$(basename "$built_so")
            target="$LIBCAMERA_LIB_DIR/$so_name"
            if [[ -f "$target" ]]; then
                cp -a "$built_so" "$target"
                info "  Replaced: $target"
                INSTALLED_COUNT=$((INSTALLED_COUNT + 1))
            fi
        fi
    done

    # Also copy symlinks
    for built_so in "$BUILD_LIB_DIR"/libcamera*.so*; do
        if [[ -L "$built_so" ]]; then
            so_name=$(basename "$built_so")
            target="$LIBCAMERA_LIB_DIR/$so_name"
            cp -a "$built_so" "$target" 2>/dev/null || true
        fi
    done

    # Also replace libcamera-base .so
    for built_so in "$BUILD_LIB_DIR"/../libcamera-base*.so* \
                    "$BUILD_LIB_DIR"/../../libcamera-base*.so* \
                    "builddir/src/libcamera/base"/libcamera-base*.so*; do
        if [[ -f "$built_so" ]] || [[ -L "$built_so" ]]; then
            so_name=$(basename "$built_so")
            target="$LIBCAMERA_LIB_DIR/$so_name"
            if [[ -f "$target" ]] || [[ -L "$target" ]]; then
                cp -a "$built_so" "$target"
                [[ ! -L "$built_so" ]] && info "  Replaced: $target"
            fi
        fi
    done

    if [[ $INSTALLED_COUNT -eq 0 ]]; then
        warn "No .so files were replaced. Falling back to full install..."
        ninja -C builddir install 2>&1 | tail -10
        cp builddir/meson-logs/install-log.txt "$BACKUP_DIR/install-log.txt" 2>/dev/null || true
    fi

    ldconfig 2>/dev/null || true

    # Fix IPA module path: our built .so has compiled-in IPA paths that may
    # not match the distro's layout.
    if [[ -n "${LIBCAMERA_IPA_DIR:-}" && -d "$LIBCAMERA_IPA_DIR" ]]; then
        IPA_ENV_FILE="/etc/profile.d/libcamera-ipa-path.sh"
        echo "export LIBCAMERA_IPA_MODULE_PATH=$LIBCAMERA_IPA_DIR/ipa" > "$IPA_ENV_FILE"
        chmod 644 "$IPA_ENV_FILE"
        export LIBCAMERA_IPA_MODULE_PATH="$LIBCAMERA_IPA_DIR/ipa"
        ok "IPA module path configured: $LIBCAMERA_IPA_DIR/ipa"
        info "  Environment file: $IPA_ENV_FILE"
    fi

    ok "Patched libcamera installed ($INSTALLED_COUNT libraries replaced)."
    info "IPA modules were NOT replaced (preserving original signatures)."
fi
echo ""

# Step 9: Verify installation
info "Verifying installation..."
# -H: the library folder can be a symlink (/lib64 on Fedora). -type f: the
# library itself, not one of its symlinks.
INSTALLED_LIB=$(find -H "$LIBCAMERA_LIB_DIR" -name 'libcamera.so.*' -type f -cnewer "$BUILD_DIR/.install-start" -print -quit 2>/dev/null || true)
if [[ -n "$INSTALLED_LIB" ]]; then
    ok "Verified: $INSTALLED_LIB was installed by this run."
else
    warn "Could not verify installation timestamp. Library may need ldconfig."
fi

# Step 10: Install the OV02E10 tuning file that matches this build
# The tuning YAMLs are version-specific, and the wrong one can leave no working
# camera. install.sh installs it (step 12), but running this script on its own
# after a libcamera update used to keep the previous build's file (issue #142).
# Same choice as install.sh: 0.7.2 with the SoftISP tuning patches gets
# ov02e10-0.7.2.yaml, 0.8+ gets ov02e10-0.8.yaml, 0.5.x gets ov02e10-0.5.2.yaml
# (Lut), anything else ov02e10.yaml (Adjust). 0.8 renamed the Software ISP IPA
# to "softisp" and reads tuning files only from ipa/softisp/, so that is where
# its file goes. Only replace a file we shipped (every version carries our
# header line); a tune-ccm.sh preset or hand edit is kept, with a warning.
info "Checking the OV02E10 tuning file..."
TUNING_REPO_DIR="$(dirname "$SCRIPT_DIR")"
BUILT_VER="${SWISP_SRC_VER:-${LIBCAMERA_VERSION_CLEAN:-}}"
TUNING_SUBDIR="simple"
if [[ "$SWISP_APPLIED" == "true" ]]; then
    TUNING_SRC="ov02e10-0.7.2.yaml"
    TUNING_LABEL="v0.7.2 + SoftISP tuning patches"
elif [[ -n "$BUILT_VER" ]] && [[ "$(printf '%s\n' 0.8 "$BUILT_VER" | sort -V | head -1)" == "0.8" ]]; then
    TUNING_SRC="ov02e10-0.8.yaml"
    TUNING_LABEL="v0.8+ (softisp)"
    TUNING_SUBDIR="softisp"
elif [[ "$BUILT_VER" =~ ^0\.[0-5]\. ]]; then
    TUNING_SRC="ov02e10-0.5.2.yaml"
    TUNING_LABEL="v0.5.x (Lut)"
else
    TUNING_SRC="ov02e10.yaml"
    TUNING_LABEL="v0.6+ (Adjust)"
fi
TUNING_DIR=""
for dir in "/usr/local/share/libcamera/ipa/$TUNING_SUBDIR" "/usr/share/libcamera/ipa/$TUNING_SUBDIR"; do
    if [[ -d "$dir" ]]; then
        TUNING_DIR="$dir"
        break
    fi
done
TUNING_DST="${TUNING_DIR:+$TUNING_DIR/ov02e10.yaml}"
if [[ -z "$TUNING_DIR" ]]; then
    warn "No libcamera IPA data directory found — tuning file not installed (run ../install.sh)."
elif [[ ! -f "$TUNING_REPO_DIR/$TUNING_SRC" ]]; then
    warn "$TUNING_SRC not found in $TUNING_REPO_DIR — tuning file not updated (run ../install.sh)."
elif cmp -s "$TUNING_REPO_DIR/$TUNING_SRC" "$TUNING_DST"; then
    ok "Tuning file already matches this build: $TUNING_DST ($TUNING_LABEL)."
elif [[ -f "$TUNING_DST" ]] && ! grep -qs '^# Tuning file for OmniVision OV02E10' "$TUNING_DST"; then
    warn "$TUNING_DST looks customised (tune-ccm.sh or a hand edit) — leaving it alone."
    warn "  This build needs $TUNING_SRC ($TUNING_LABEL); a tuning file for another"
    warn "  libcamera version can leave no working camera. To switch to it:"
    warn "    sudo cp $TUNING_REPO_DIR/$TUNING_SRC $TUNING_DST"
else
    install -m 644 "$TUNING_REPO_DIR/$TUNING_SRC" "$TUNING_DST"
    ok "Installed $TUNING_SRC as $TUNING_DST ($TUNING_LABEL)."
fi
echo ""

# Cleanup build directory
rm -rf "$BUILD_DIR"

echo ""
echo "=============================================="
echo "  Installation Complete!"
echo "=============================================="
echo ""
echo "  The patched libcamera has been installed."
echo "  Original files backed up to: $BACKUP_DIR"
echo ""
echo "  IMPORTANT: Restart PipeWire so apps pick up the new library:"
echo "    systemctl --user restart pipewire wireplumber"
echo ""
echo "  If camera apps (Firefox, Chrome) still don't detect the camera,"
echo "  a full reboot may be needed."
echo ""
echo "  To test: Open a camera app (Firefox, Chrome, qcam)"
echo "           Colors should now be correct (no purple tint)."
echo ""
echo "  To uninstall and restore original:"
echo "    sudo $0 --uninstall"
echo ""
echo "  NOTE: System updates may overwrite the patched library."
echo "  If purple tint returns after an update, re-run this script."
echo ""
