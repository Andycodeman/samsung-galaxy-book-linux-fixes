<a href="https://octoally.com"><img src="docs/octoally-logo.png" width="90" align="left" alt="OctoAlly logo"></a>

<h3>This repo is built and managed with OctoAlly Pro</h3>

<a href="https://octoally.com/download"><img src="https://img.shields.io/badge/%E2%AC%87%20Download_OctoAlly_Pro-C62828?style=for-the-badge" alt="Download OctoAlly Pro"></a>&nbsp;&nbsp;<a href="https://octoally.com"><img src="https://img.shields.io/badge/Visit_octoally.com-30363D?style=for-the-badge" alt="Visit octoally.com"></a>

<br clear="left">

# Samsung Galaxy Book 3/4/5 Linux Fixes

Fixes for hardware that doesn't work out of the box on Linux on Samsung Galaxy Book 3, 4, and 5 laptops. Confirmed working on **Galaxy Book4 Ultra** (Ubuntu, Fedora), **Book4 Pro 360** (Ubuntu), **Book5 Pro 940XHA** (Fedora), **Book5 Pro 960XHA** (Ubuntu), and **Book5 Pro 360 960QHA** (Arch) — should also work on other models with the same hardware.

> **Distro support:** The **speaker fix** works on Ubuntu, Fedora, and Arch-based distros (CachyOS, Manjaro, etc. — `dkms` and `linux-headers` must be installed first, see [speaker-fix README](speaker-fix/)). The **webcam fix** supports **Ubuntu, Fedora, and Arch-based distros** — see [webcam-fix-libcamera](webcam-fix-libcamera/) for Book3/Book4 (Meteor Lake / Raptor Lake) and [webcam-fix-book5](webcam-fix-book5/) for Book5 (Lunar Lake). Both use open-source libcamera + PipeWire with an on-demand camera relay for non-PipeWire apps.

> **Disclaimer:** These fixes involve loading kernel modules and running scripts with root privileges. While they are designed to be safe and reversible (both include uninstall steps), they are provided **as-is with no warranty**. Modifying kernel modules carries inherent risk — in rare cases, incompatible drivers could cause boot issues or system instability. **Use at your own risk.** It is recommended to have a recent backup and know how to access recovery mode before proceeding.

## Quick Install

Each fix can be downloaded and installed in a single command — no git required.

### Speaker Fix (no sound from built-in speakers)

> **Two variants — pick the one that matches your model:**
>
> - **Book4 / Book5 Pro & Ultra (MAX98390 amps)** — use [`speaker-fix/`](speaker-fix/) (DKMS). This also covers the **Book2 Pro SE (NP950XGK, Meteor Lake)**: despite the Book2 name it is wired like a Book4, not a Book3 ([#137](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/137))
> - **Book3 Pro 14" (NP940XFG, ALC298 only, no I2C amp chip)** — use [`speaker-fix-940xfg/`](speaker-fix-940xfg/) (userspace, no DKMS)
>
> The two are not interchangeable. Each installer hardware-checks before running.

> **Microphone note (Book4 models):** On Galaxy Book4 (Meteor Lake), the built-in DMIC does not work with or without this fix — no mic functionality is lost. On **Galaxy Book5** (Lunar Lake), the speaker fix works and the **built-in mic continues to work** after installation. See [Microphone Status](#microphone-status) for details.

**Book4 / Book5 (MAX98390 DKMS):**

```bash
curl -sL https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/archive/refs/heads/main.tar.gz | tar xz && cd samsung-galaxy-book-linux-fixes-main/speaker-fix && sudo ./install.sh && sudo reboot
```

To uninstall: `sudo ./uninstall.sh && sudo reboot`

**Book3 Pro 14" (NP940XFG, SSID `0x144dc882` only):**

```bash
curl -sL https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/archive/refs/heads/main.tar.gz | tar xz && cd samsung-galaxy-book-linux-fixes-main/speaker-fix-940xfg && sudo ./install.sh
```

No reboot required — the installer activates the speakers immediately. To uninstall: `sudo ./uninstall.sh`. See [`speaker-fix-940xfg/`](speaker-fix-940xfg/) for details on why this model needs a different fix.

### Mic Fix (internal microphone not working) — Galaxy Book4 / Book5

> Updates SOF (Sound Open Firmware) and sets `dsp_driver=3` to enable the internal DMIC. The stock `linux-firmware` on Ubuntu 24.04 ships SOF v2023.12.1 which is too old for Meteor Lake DMIC support. This pulls v2025.12.1+ from the upstream linux-firmware repo. **Note:** Fedora may already ship new enough firmware — check first with `sudo dmesg | grep "Booted firmware version"`.

```bash
curl -sL https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/archive/refs/heads/main.tar.gz | tar xz && cd samsung-galaxy-book-linux-fixes-main/mic-fix && sudo ./install.sh && sudo reboot
```

To uninstall: `sudo ./uninstall.sh && sudo reboot`

### Fingerprint Fix (enrolled finger is forgotten) — Egis reader `1c7a:05a1`, Arch-based distros

> Builds libfprint with SDCP support (upstream MR !547) as `libfprint-sdcp`, so the Egis match-on-chip reader keeps enrolled fingers. Run with `sudo` from your normal account; answer **y** when pacman asks to replace `libfprint`. **Note:** this replaces your fingerprint library with an upstream branch that is still under review and gets no distro updates; read the warning at the top of [its README](fingerprint-fix/) first.

```bash
curl -sL https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/archive/refs/heads/main.tar.gz | tar xz && cd samsung-galaxy-book-linux-fixes-main/fingerprint-fix && sudo ./install.sh
```

To uninstall: `sudo ./uninstall.sh`

### Webcam Fix (built-in camera not detected) — Galaxy Book3 / Book4 (Meteor Lake / Raptor Lake)

> **Recommended:** Uses the open-source libcamera stack with PipeWire. Supports **Ubuntu, Fedora, and Arch-based distros**. Includes an on-demand camera relay for apps that don't support PipeWire (Zoom, OBS, VLC) — near-zero CPU when idle, camera activates only when an app opens the device.

> **Galaxy Book5 (Lunar Lake):** Use [webcam-fix-book5](webcam-fix-book5/) instead — the installer will detect Lunar Lake and direct you there.

```bash
curl -sL https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/archive/refs/heads/main.tar.gz | tar xz && cd samsung-galaxy-book-linux-fixes-main/webcam-fix-libcamera && ./install.sh && sudo reboot
```

To uninstall: `./uninstall.sh && sudo reboot`

The webcam works with **Firefox, Chromium, Zoom, Teams, OBS, mpv, VLC**, and most other apps. Chromium-based browsers (Chrome, Brave) cannot see the camera relay over V4L2 and need the PipeWire camera flag; the installer sets it for you when the browser is closed during install and libcamera is 0.7+.

### Webcam Fix (built-in camera not detected) — Lunar Lake / Galaxy Book5 / Arch, Fedora & Ubuntu

> Confirmed working on Samsung Galaxy Book5 Pro 940XHA (Fedora 43), 960XHA (Ubuntu 24.04), Dell XPS 13 9350 (Arch), and Lenovo X1 Carbon Gen13 (Fedora). See the [full README](webcam-fix-book5/) for details, known issues, and tested hardware.

> **Requires kernel 6.18+** and **Arch, Fedora, or Ubuntu** (Ubuntu requires libcamera 0.5.2+ and kernel 6.18+ built from source). Includes an on-demand camera relay for non-PipeWire apps (Zoom, OBS, VLC) with near-zero idle CPU usage. Chromium-based browsers (Chrome, Brave) cannot see that relay over V4L2 and need the PipeWire camera flag; the installer sets it for you when the browser is closed during install and libcamera is 0.7+.

> **OV02E10 purple tint fix:** Samsung Book5 models with the OV02E10 sensor mounted upside-down get purple/magenta tint due to a bayer pattern mismatch after the rotation flip. A patched libcamera build fixes this — see [OV02E10 bayer fix](webcam-fix-book5/libcamera-bayer-fix/) and the [webcam-fix-book5 README](webcam-fix-book5/) for details.

```bash
curl -sL https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/archive/refs/heads/main.tar.gz | tar xz && cd samsung-galaxy-book-linux-fixes-main/webcam-fix-book5 && ./install.sh && sudo reboot
```

To uninstall: `./uninstall.sh && sudo reboot`

### Webcam — Galaxy Book6 (Panther Lake): community drivers, not this repo

The Galaxy Book6 (Panther Lake IPU7, `8086:b05d`) camera is a **SmartSens SC200PC** (ACPI `SSLC2000`). Mainline Linux has no driver for it, and nothing in this repo supports it. These community projects do. Pick **one** of them, because they install the same kernel modules:

- [MarcoGlauser/galaxybook6-ultra-camera](https://github.com/MarcoGlauser/galaxybook6-ultra-camera): uses the IPU7 hardware image processor with Samsung's tuning, for the cleanest picture. It is the only one tested on a Book6 **Ultra**. It currently targets Ubuntu 26.04 and its stock 7.0 kernel. It downloads Intel's camera software and Samsung's Windows driver files, and it has no uninstall script yet.
- [z4ziggy/galaxybook6-camera](https://github.com/z4ziggy/galaxybook6-camera): open-source software processing (libcamera), lighter on CPU, any distro with DKMS (`sudo make install`, installs its dependencies on Debian/Ubuntu and Fedora). Tested on a Book6 Pro.
- [Jabbslad/sc200pc-linux](https://github.com/Jabbslad/sc200pc-linux): the original driver, Arch/AUR packaging. Tested on a Book6 Pro.
- [@OlleHall's Ubuntu 26.04 packages](http://olle.bz.nu/galaxybook6pro/): `.deb` builds based on Jabbslad's driver, plus keyboard backlight and fingerprint fixes. Tested on a Book6 Pro.

Check your sensor first: `cat /sys/bus/acpi/devices/SSLC2000:00/status` should print `15`. **Don't run `webcam-fix-book5/` on a Book6.** The installer refuses Panther Lake, even with `--force`. If you installed it earlier, run `webcam-fix-book5/uninstall.sh` and reboot before trying one of the drivers above. Ours and theirs each install an `ipu-bridge.ko`, and ours lacks the `SSLC2000` entry. Background in [#57](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/57) and [#68](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/68).

---

## What's Included

### [Speaker Fix](speaker-fix/) — MAX98390 HDA Driver (DKMS) — Output Only

The internal speakers use 4x Maxim MAX98390 I2C amplifiers that have no kernel driver yet. This DKMS package provides the missing driver, based on [thesofproject/linux PR #5616](https://github.com/thesofproject/linux/pull/5616). **Note:** This fix addresses speaker output only — it does not enable the built-in microphones (see [Microphone Status](#microphone-status) below).

- Builds two kernel modules via DKMS (auto-rebuilds on kernel updates)
- Creates I2C devices for the amplifiers on boot
- Loads DSM firmware with separate woofer/tweeter configurations
- Auto-detects and removes itself when native kernel support lands

> **Sound Quality:** Audio will sound thinner and have less bass than Windows. This is because Windows uses Samsung's DSP audio processing (Dolby Atmos, bass enhancement, EQ) which Linux doesn't have. See [Sound Quality & EQ](speaker-fix/README.md#sound-quality--eq) for details, and [`speaker-fix/easyeffects-presets/`](speaker-fix/easyeffects-presets/) for ready-made EasyEffects presets that bring it closer to Windows. If the woofers produce **no** bass at all and an EQ makes no difference, that's a separate problem — see [Troubleshooting](speaker-fix/README.md#troubleshooting).

> **Battery Impact:** The speaker amps are enabled when the driver probes and stay on — they are **not** powered down when idle. The driver implements an HDA playback hook for on-demand power, but it never fires: it needs an in-kernel alc269 quirk that doesn't exist for these boards, so the HDA component never binds. Enabling the amps at probe is what makes the speakers work at all. See [`speaker-fix/README.md`](speaker-fix/README.md#power-management) for the full explanation.

> **Secure Boot:** Most laptops have Secure Boot enabled. If you've never installed a DKMS/out-of-tree kernel module before, you'll need to do a **one-time MOK key enrollment** (reboot + blue screen + password) before the modules will load. See the [full walkthrough](speaker-fix/README.md#secure-boot-setup).

> **Fedora / DNF-based distros:** The install script auto-detects Fedora and configures DKMS module signing using the akmods MOK key (`/etc/pki/akmods/`). If no key exists, it generates one with `kmodgenca` and prompts for enrollment. If modules still won't load after enrollment, check the [Secure Boot signing troubleshooting](speaker-fix/README.md#troubleshooting). Confirmed working on Fedora 43, kernel 6.18.9 (Galaxy Book4 Ultra).

### [Speaker Fix — Book3 Pro 14"](speaker-fix-940xfg/) — ALC298 Codec-Internal Amps (Userspace)

The **Samsung Galaxy Book3 Pro 14"** (NP940XFG-KC1*, DMI `940XFG`, ALC298 subsystem `0x144dc882`) is a different hardware design from the Book4/Book5 — there is **no MAX98390** and no I2C smart amp at all. The four speakers are driven directly from the ALC298 codec's built-in class-D amplifiers, controlled via Realtek COEF registers. The fix above (DKMS MAX98390 driver) doesn't apply and won't install on this board.

This fix initializes the four codec-internal amps (NIDs `0x38`, `0x39`, `0x3C`, `0x3D`) using the same V2_4 layout the 16" sibling (NP964XFG) uses upstream. (Earlier versions also wrote `{0x239e, 0x0004}` as a "SKU-specific" enable step; a full Windows driver trace showed Windows only reads that register, so the write was removed.)

- **Pure userspace** — uses `hda-verb` (from `alsa-tools`), no kernel module, no DKMS, no kernel rebuild
- Survives every kernel update with zero impact
- One systemd unit at boot + one `system-sleep` hook for resume from suspend
- DMI guard refuses to run on anything other than DMI `940XFG` + codec SSID `0x144dc882`
- Installer activates speakers immediately — no reboot required

> **Tradeoff:** This fix keeps the codec-internal amps continuously enabled rather than toggling them on PCM open/close (which would require a kernel fixup). Continuous power impact is roughly 40–100 mW — measurable but small, a few percent of battery per day at idle. An upstream patch is planned for submission to alsa-devel; users on a kernel that includes it can uninstall this workaround and get proper on-demand power management.

> **Crackle or distortion?** [@maticomba](https://github.com/maticomba)'s [linux-galaxy-book3-pro-speakers](https://github.com/maticomba/linux-galaxy-book3-pro-speakers) replays the full Windows amp init for the 940XFG, including the crossover/EQ filters and speaker protection this fix doesn't load. Separate project, tested on one machine so far; uninstall this fix first. Details in [`speaker-fix-940xfg/README.md`](speaker-fix-940xfg/README.md#what-this-fixes).

> See issue [#44](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/44) for the full diagnostic trail (V2_2/V2_4 testing, RtHDDump captures, COEF sequence derivation). Same fix should drop in for [`joshuagrisham/samsung-galaxybook-extras#97`](https://github.com/joshuagrisham/samsung-galaxybook-extras/issues/97) (parallel report, identical SSID).

### [Mic Fix](mic-fix/) — SOF Firmware Update (Internal Microphone)

The internal DMIC requires SOF (Sound Open Firmware) with a recent enough firmware version. Ubuntu 24.04's `linux-firmware` package ships SOF v2023.12.1, which doesn't support DMIC on Meteor Lake. This fix updates SOF firmware to v2025.12.1+ from the upstream linux-firmware repository and configures `dsp_driver=3`.

- Downloads latest SOF firmware via sparse git checkout (no full repo clone)
- Backs up existing firmware (reversible with `uninstall.sh`)
- Sets `dsp_driver=3` in modprobe config for SOF driver selection
- Rebuilds initramfs to include updated firmware
- Supports Ubuntu, Fedora, and Arch

> **Independent of speaker fix:** The mic fix (SOF firmware + DSP driver) and the speaker fix (MAX98390 amplifier driver) are separate layers. You likely need **both** for full audio on Galaxy Book4 Ultra.

### [Webcam Fix — Book3 / Book4](webcam-fix-libcamera/) — IPU6 + libcamera (Recommended)

The built-in webcam uses Intel IPU6 (Meteor Lake or Raptor Lake) with an OmniVision OV02C10 sensor. This fix uses the open-source libcamera Simple pipeline handler with Software ISP, accessed through PipeWire. Includes IVSC module loading, initramfs configuration (eliminating the boot race condition), sensor tuning, WirePlumber rules to hide raw IPU6 nodes, and an on-demand camera relay for non-PipeWire apps (Zoom, OBS, VLC). The installer also auto-detects the [26 MHz clock issue](ov02c10-26mhz-fix/) — which affects individual boards on both Raptor Lake and Meteor Lake, so it is detected from the dmesg error rather than from the platform — and offers to install the DKMS fix.

- PipeWire-native apps (Firefox, Chromium) access the camera directly — no relay needed
- Non-PipeWire apps use the on-demand V4L2 relay: near-zero CPU when idle, camera activates only when an app opens the device
- Chromium-family browsers are filtered out of the relay's V4L2 node by their own capability check, so the installer enables the PipeWire camera flag for them (browser must be closed; libcamera 0.7+)

> **Multi-distro:** Supports **Ubuntu, Fedora, and Arch-based distros**. The install script auto-detects your distro. Galaxy Book5 (Lunar Lake / IPU7) is not supported (different driver stack) — see [webcam-fix-book5](webcam-fix-book5/).

### [Webcam Fix — Book5 / Lunar Lake](webcam-fix-book5/) — IPU7 + libcamera

For Galaxy Book5 (Lunar Lake / IPU7) on Arch, Fedora, and Ubuntu (source build). Installs Intel's `intel_cvs` kernel module via DKMS and configures the libcamera + PipeWire pipeline. Requires kernel 6.18+. Confirmed working on Galaxy Book5 Pro 940XHA (Fedora), 960XHA (Ubuntu), Dell XPS 13 9350 (Arch), and Lenovo X1 Carbon Gen13 (Fedora).

- PipeWire-native apps (Firefox, Chromium) access the camera directly
- Non-PipeWire apps (Zoom, OBS, VLC) use the on-demand V4L2 relay: near-zero CPU when idle, camera activates only when an app opens the device
- Chromium-family browsers are filtered out of the relay's V4L2 node by their own capability check, so the installer enables the PipeWire camera flag for them (browser must be closed; libcamera 0.7+)

For Samsung Book5 models with the OV02E10 sensor, an additional [patched libcamera build](webcam-fix-book5/libcamera-bayer-fix/) is needed to fix the purple/magenta tint caused by bayer pattern mismatch after rotation flip. See the [webcam-fix-book5 README](webcam-fix-book5/) for details.

### [Webcam Fix — Legacy](webcam-fix/) — Intel IPU6 / icamerasrc (Not Recommended)

> **Not recommended.** This is the older proprietary stack using Intel's camera HAL (`icamerasrc`) and `v4l2-relayd`. Use [webcam-fix-libcamera](webcam-fix-libcamera/) instead — it's open-source, supports more distros, and includes on-demand activation. This legacy fix is kept for users who already have it installed or as a fallback if the libcamera stack doesn't work on their hardware.

### [Resume PL1 Fix](resume-pl1-fix/) — Book5 (Lunar Lake) stuck at 400 MHz after suspend

After a long suspend, Lunar Lake CPUs can stay pinned at ~400 MHz for ~30 s after resume (GPU throttle reason `pl1`), making the desktop sluggish. A `system-sleep` hook briefly shortens the MMIO PL1 time window after resume so the limiter releases immediately, then restores the firmware value.

- Workaround only; the same bug is reported on non-Samsung Lunar Lake laptops
- Reads each machine's own PL1 time window before every suspend, nothing hardcoded

### [Battery Rescan Fix](battery-rescan/) — Missing `BAT1` / `ADP1` on unplugged cold boot (DKMS)

On affected Galaxy Book4 models (confirmed on Galaxy Book4 Ultra `960XGL`), powering on without the charger plugged in hides `BAT1` and `ADP1` from `/sys/class/power_supply/` because `H_EC._REG` sets `WDC0 = 0x81`, causing `ADP1._STA` and `BAT1._STA` to return `0` during the initial ACPI scan. This stopgap DKMS module rescans unenumerated `ACPI0003`/`PNP0C0A` handles under `acpi_scan_lock` once `_STA` becomes present, without touching `EC.LINX` (preserving NVIDIA dGPU power notifications) — safe to remove once upstream `samsung-galaxybook` handles the rescan itself ([#134](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/134)).

### [Fingerprint Fix](fingerprint-fix/) — Egis match-on-chip reader (`1c7a:05a1`) via SDCP

On Galaxy Books with the Egis (LighTuning) `1c7a:05a1` reader, enrolling a finger seems to succeed but verifying fails with "Print was not found on the devices storage": newer reader firmware only stores fingers over SDCP, which released libfprint lacks. This builds libfprint from upstream [MR !547](https://gitlab.freedesktop.org/libfprint/libfprint/-/merge_requests/547) (SDCP v2) plus three small fixes, packaged from [madeitdisfar/libfprint-sdcp](https://github.com/madeitdisfar/libfprint-sdcp).

- Arch-based distros only for now (built with `makepkg`, installed as `libfprint-sdcp` in place of `libfprint`)
- Switch back with `uninstall.sh` once a libfprint release includes SDCP

### [Performance Modes & Power Limits](docs/performance-modes.md) — CPU PL1/PL2, DTT, and NVIDIA Dynamic Boost

Hardware architecture documentation and diagnostics for Samsung platform profiles (`performance`, `balanced`, `quiet` / `power-saver`), thermald MMIO power limits, and enabling `nvidia-powerd` to unlock up to 80 W Dynamic Boost on discrete NVIDIA models (Galaxy Book4 Ultra).

- Explains the DTT DataVault (GDDV) and why `thermald` enforces limits via MMIO RAPL rather than MSR
- Covers the `nvidia-powerd` requirement that prevents discrete GPUs from remaining locked to their 55 W base TGP
- Includes a read-only diagnostic script: [`docs/check-performance.sh`](docs/check-performance.sh)

### [OLED Screen Modes & ICC Profiles](docs/screen-modes.md) — Vivid, Natural (sRGB), DCI-P3, and AdobeRGB

Generates standard ICCv4 display profiles reproducing Samsung's Windows `ColorEngine` screen modes (**AMOLED Native / Vivid**, **Natural / sRGB**, **DCI-P3**, and **AdobeRGB**) on Linux Wayland compositors (tested on KDE Plasma 6 / KWin).

- Pure userspace ICC generator ([`docs/gen_icc.py`](docs/gen_icc.py)) using `liblcms2` via Python `ctypes` — no proprietary vendor files or third-party Python packages required
- Includes factory D65 characterization for the Galaxy Book4 Ultra 16" 2880×1800 OLED panel (`SDC4188` / `ATNA60CL07-0`), plus `--edid [PATH]` / `--edid-d65` support to generate matching screen-mode profiles for other Galaxy Book panels and external wide-gamut monitors directly from `/sys/class/drm/card*-*/edid`

## Microphone Status

The Galaxy Book4/5 laptops have built-in dual array digital microphones (DMIC). Whether they work on Linux **depends on your model and audio driver**:

| Model | Platform | Default Driver | Mic (default) | Mic (with mic fix) |
|-------|----------|---------------|--------------|-------------------|
| Book4 Ultra | Meteor Lake | Legacy HDA | No | **Yes** (SOF firmware + dsp_driver=3) |
| Book4 Pro / Pro 360 | Meteor Lake | Legacy HDA | No | **Yes** (expected — same hardware) |
| Book5 Pro | Lunar Lake | SOF | **Yes** | **Yes** (already works) |
| Book5 Pro 360 | Lunar Lake | SOF | **Yes** | **Yes** (already works) |

**Good news for Book5 owners:** The speaker fix has been confirmed working on Galaxy Book5 Pro models, and the built-in microphone **continues to work** after installing the speaker fix. On Lunar Lake, the SOF driver coexists with the legacy HDA driver, so both speakers and DMIC work together.

> **Arch-based distros (CachyOS, Manjaro, etc.):** The DMIC on Book5 models requires SOF firmware, which is **not installed by default** on Arch. If your mic doesn't work after installing the speaker fix, install the firmware: `sudo pacman -S sof-firmware` and reboot. This is not caused by the speaker fix — the mic may not have worked before either without this package.

**For Book4 models:** The built-in DMIC does not work on Meteor Lake with the legacy HDA driver (`dsp_driver=1`). The fix is to update SOF firmware and set `dsp_driver=3` — see the **[Mic Fix](mic-fix/)** installer which automates this. After installing, `arecord -l` should show a DMIC device.

**When will this be automatic?** Native speaker support was developed in [thesofproject/linux PR #5616](https://github.com/thesofproject/linux/pull/5616). Stephan Lensky posted a reworked series to the `linux-sound` list on 2026-12-01 and a 5-patch v2 on 2026-12-09 (["ALSA: hda: Add MAX98390 side codec support for Samsung Galaxy Book4 Pro 360"](https://lore.kernel.org/all/20261209225539.41646-1-linux@slensky.com/)). It is under review and not yet in any kernel, so there is still **no confirmed timeline**. v2 enables the Galaxy Book4 Pro 360 (`144d:c892`) and the Galaxy Book5 Pro 14" (`144d:ca08`); other models are to be added once owners have tested them. Since v0.3.126 the speaker fix only removes itself once the running kernel has actually bound your laptop's amps, so it stays installed on models the upstream driver doesn't cover yet. If you installed the Windows amp tables (`--windows`), it also stays until the kernel has tuning files for your model, which the series doesn't include (see [#179](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/179)). If you installed it earlier, re-run `speaker-fix/install.sh` before moving to a kernel that includes the series. The series does not touch the microphones.

**Alternative workarounds (if you don't want to change SOF firmware):**
- Use a **USB headset or microphone** — works immediately, no configuration needed
- Use the **3.5mm headphone/mic combo jack** — the external mic input (ALC298 Node 0x18) is functional

## Tested On

- **Samsung Galaxy Book4 Ultra** — Ubuntu 24.04 LTS, kernel 6.17.0-14-generic (HWE)
- **Samsung Galaxy Book4 Ultra** — Fedora 43, kernel 6.18.9 (community-confirmed)
- **Samsung Galaxy Book4 Ultra (NP960XGL-XG1BR)** — Kubuntu 26.04, kernel 7.0.0-28-generic, speaker + webcam fix and camera relay confirmed under **Secure Boot** (all DKMS modules MOK-signed). Meteor Lake IPU6, but this board still needed the [26 MHz clock fix](ov02c10-26mhz-fix/) — note the SKU: another 960XGL on the same platform does not. The internal mic worked without the [mic fix](mic-fix/) — kernel 7.0 already selects the SOF driver and exposes the DMIC
- **Samsung Galaxy Book4 Pro** — Ubuntu 25.10, kernel 6.18.7, speaker fix confirmed (community-confirmed)
- **Samsung Galaxy Book5 Pro** — Speaker fix confirmed working, mic continues to work (community-confirmed)
- **Samsung Galaxy Book5 Pro (940XHA)** — Fedora 43, webcam fix confirmed (correct colors + orientation with bayer fix)
- **Samsung Galaxy Book5 Pro 16" (960XHA)** — Ubuntu 24.04, kernel 6.19.2, webcam fix confirmed (correct colors + orientation with bayer fix)
- **Samsung Galaxy Book5 Pro 16" (960XHA)** — Ubuntu 24.04.5, kernel 7.0.0-42-generic, [`resume-pl1-fix/`](resume-pl1-fix/) confirmed (no more 400 MHz `pl1` throttle after long suspends)
- **Samsung Galaxy Book5 Pro 14" (940XHA)** — Fedora 45 (KDE Plasma), kernel 7.3.7, [`resume-pl1-fix/`](resume-pl1-fix/) confirmed (no more ~30 s of sluggishness after long suspends)
- **Samsung Galaxy Book5 Pro 16" (960XHA)** — NixOS (unstable), kernel 7.3.7-cachyos-lto, speaker fix + webcam fix (correct colors + orientation with libcamera 0.8.0 SoftISP patches, low-noise OV02E10, systray) + [`resume-pl1-fix/`](resume-pl1-fix/) confirmed
- **Samsung Galaxy Book4 Pro 360 (960QGK)** — Ubuntu 24.04.2, kernel 6.17.0-19-generic, webcam fix confirmed (community-confirmed, [#18](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/18))
- **Samsung Galaxy Book5 Pro 360 (960QHA)** — Arch Linux, kernel 6.19.9, webcam fix confirmed (community-confirmed, [#22](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/22))
- **Samsung Galaxy Book3 Pro 360 (960QFG)** — Ubuntu 24.04, webcam rotation fix confirmed (community-confirmed, [#17](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/17))
- **Samsung Galaxy Book3 Pro 360 (NP960QFG)** — Arch Linux, kernel 7.3.5, [`fingerprint-fix/`](fingerprint-fix/) confirmed: Egis `1c7a:05a1` keeps enrolled fingers, verify, `sudo` and login work
- **Samsung Galaxy Book3 Pro 14" (NP940XFG-KC1US)** — Ubuntu 26.04, kernel 7.0.0-14-generic, [`speaker-fix-940xfg/`](speaker-fix-940xfg/) confirmed full stereo from internal speakers (community-confirmed, [#44](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/44))
- **Samsung Galaxy Book4 Pro (NP940XGK, subsystem 0x144dca07)** — Zorin OS 18.1, kernel 6.17.0-23-generic, speaker fix confirmed (community-confirmed, [#53](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/53)); also Ubuntu 26.04.1 LTS, kernel 7.0.0-38-generic, all four amps (community-confirmed, [reported on PR #5616](https://github.com/thesofproject/linux/pull/5616#issuecomment-6096889167))
- **Samsung Galaxy Book2 Pro SE (NP950XGK-KA2FR, subsystem 0x144dc896)** — Ubuntu 26.04, kernel 7.0.0-42-generic, speaker fix confirmed, internal mic still works on the default SOF path (community-confirmed, [#137](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/137)). OLED brightness control needs `i915.enable_dpcd_backlight=3` on the kernel command line (`=1` is not enough)
- **Samsung Galaxy Book4 Pro 16" (NP960XGK-KG1FR, subsystem 0x144dc890)** — Ubuntu 26.10, kernel 7.3.0-11-generic, Secure Boot, speaker fix with its own [Windows amp tables](speaker-fix/#optional-native-per-amp-tables-galaxy-book4-ultra-144dc1d8-book4-pro-16-144dc890-book5-pro-16-144dc1dd-book5-pro-14-144dca08) and strict mode confirmed on all four amps, including suspend/resume (community-confirmed, [#160](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/160))
- **Samsung Galaxy Book5 Pro 16" (NP960XHA-KG2IT, subsystem 0x144dc1dd)** — Ubuntu 26.04.1, kernel 7.0.0-44-generic, Secure Boot, speaker fix with its own [Windows amp tables](speaker-fix/#optional-native-per-amp-tables-galaxy-book4-ultra-144dc1d8-book4-pro-16-144dc890-book5-pro-16-144dc1dd-book5-pro-14-144dca08) from `ADIAmpDriver.sys` 1.0.0.92 on all four amps (community-confirmed)
- **Samsung Galaxy Book5 Pro 14" (NP940XHA, subsystem 0x144dca08)** — Fedora 45 (kernel 7.3.6-300.fc45), Debian 13 (kernel 7.3.4+deb13-amd64), Ubuntu 26.04.1 LTS (kernel 7.0.0-43-generic), Linux Mint 27 beta (kernel 7.0.0-44-generic) and CachyOS (kernel 7.4.0-rc4-1-cachyos-rc), all with Secure Boot, speaker fix with its own [Windows amp tables](speaker-fix/#optional-native-per-amp-tables-galaxy-book4-ultra-144dc1d8-book4-pro-16-144dc890-book5-pro-16-144dc1dd-book5-pro-14-144dca08) from `ADIAmpDriver.sys` 1.0.0.92 on all four amps (community-confirmed)

The upstream speaker PR (#5616) was also confirmed working on Galaxy Book4 Pro, Pro 360, Book4 Pro 16-inch and Book5 Pro 360 (`144d:c1da`, [kernel 7.3.5](https://github.com/thesofproject/linux/pull/5616#issuecomment-7109996465)) by other users, so this fix should work on those models too. If you try it on another model or distro, please report back.

**Note:** The Book3/Book4 webcam fix ([webcam-fix-libcamera](webcam-fix-libcamera/)) is for **Meteor Lake / Raptor Lake (IPU6)** and supports Ubuntu, Fedora, and Arch. Galaxy Book5 (Lunar Lake / IPU7) has a **[separate webcam fix](webcam-fix-book5/)** for Arch, Fedora, and Ubuntu. Both include an on-demand camera relay for non-PipeWire apps.

## Hardware

**Galaxy Book3 / Book4 (Meteor Lake / Raptor Lake)**

| Component | Details |
|---|---|
| Audio Codec | Realtek ALC298 (subsystem `0x144dc1d8`) |
| Speaker Amps | 4x MAX98390 on I2C (`0x38`, `0x39`, `0x3c`, `0x3d`) |
| Camera ISP | Intel IPU6 Meteor Lake (`8086:7d19`) |
| Camera Sensor | OmniVision OV02C10 (`OVTI02C1`) |
| Microphones | Dual array DMIC (digital — status varies by model, see [Microphone Status](#microphone-status)) |

**Galaxy Book3 Pro 14" (NP940XFG, Raptor Lake)** — different audio architecture from the rest of the lineup

| Component | Details |
|---|---|
| Audio Codec | Realtek ALC298 (subsystem `0x144dc882`) |
| Speaker Amps | **Codec-internal class-D** at NIDs `0x38`/`0x39`/`0x3C`/`0x3D` — no MAX98390, no I2C amp chip |
| Speakers | 4 transducers (2 woofers + 2 tweeters), driven via Realtek COEF init |
| Camera ISP | Intel IPU6 Meteor Lake (`8086:7d19`) — same as Book3/Book4 |
| Camera Sensor | OmniVision OV02C10 (`OVTI02C1`) |
| Speaker fix to use | [`speaker-fix-940xfg/`](speaker-fix-940xfg/) (NOT the MAX98390 DKMS) |

**Galaxy Book5 (Lunar Lake)**

| Component | Details |
|---|---|
| Audio Codec | Realtek ALC298 (same as Book4) |
| Speaker Amps | 4x MAX98390 on I2C (same as Book4) |
| Camera ISP | Intel IPU7 Lunar Lake (`8086:645d`) |
| Camera Sensor | OmniVision OV02E10 (`OVTI02E1`) |
| Camera Subsystem | Intel CVS (Computer Vision Subsystem) via LJCA |
| Microphones | Dual array DMIC (works out of the box with SOF on Lunar Lake) |

## Community

Thanks to the following users for their contributions and testing:

- **[@jn-simonnet](https://github.com/jn-simonnet)** and **[@david-bartlett](https://github.com/david-bartlett)** — Extensive testing across multiple Galaxy Book models, kernels, and distros that helped identify and resolve numerous issues
- **[@MatiDegli](https://github.com/MatiDegli)** — Created [speaker-on/off/status helper scripts](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/discussions/4) for manually toggling the speaker fix on and off. These are genuinely useful for battery: the driver enables the amps at probe and never powers them down (the HDA playback hook can't fire without the missing alc269 quirk), so unloading the modules is currently the only way to switch the amps off. Community-contributed and not officially tested — use at your own discretion.
- **[@pagliarinilucas](https://github.com/pagliarinilucas)** — NixOS module for the speaker fix (declarative kernel module build + I2C device setup). See [`nixos/`](nixos/).
- **[@derwismtz](https://github.com/derwismtz)** — Tireless testing and Windows trace work that made the Book3 Pro 14" (NP940XFG) speaker fix possible. See [`speaker-fix-940xfg/`](speaker-fix-940xfg/) and [#44](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/44).
- **[@ang3lo-azevedo](https://github.com/ang3lo-azevedo)** — Created the NixOS modules for the Book5 webcam fix (including libcamera 0.8.0 SoftISP support) and resume PL1 fix, fixed out-of-tree kernel module builds for Clang/CachyOS and signed modules (`kernelModuleMakeFlags`, `modules_install`), and tested/verified the fixes on NixOS.

## Credits

- **[Andycodeman](https://github.com/Andycodeman)** — Webcam fix (research, script, documentation), speaker fix DKMS packaging, out-of-tree build workarounds, I2C device setup, automatic upstream detection, install/uninstall scripts, and all documentation in this repo
- **[Kevin Cuperus](https://github.com/thesofproject/linux/pull/5616)** — Original MAX98390 HDA side-codec driver code (upstream PR #5616)
- **DSM firmware blobs** — Extracted from Google Redrix (Chromebook with same MAX98390 amps)

## Related

- [thesofproject/linux PR #5616](https://github.com/thesofproject/linux/pull/5616) — Upstream speaker driver (development); the reworked series [posted to `linux-sound` on 2026-12-01](https://lore.kernel.org/all/20261202031233.171555-1-linux@slensky.com/) is under review
- [Samsung Galaxy Book Extras](https://github.com/joshuagrisham/samsung-galaxybook-extras) — Platform driver for Samsung-specific features
- [Ubuntu Intel MIPI Camera Wiki](https://wiki.ubuntu.com/IntelMIPICamera) — IPU6 camera documentation

## NixOS

NixOS users can use the declarative Nix modules in [`nixos/`](nixos/) instead of the install scripts. See [`nixos/README.md`](nixos/README.md) for import instructions (both `configuration.nix` and flakes) and for how to tell which module matches your board.

| Module | Hardware |
|---|---|
| `nixos/speaker-fix-940xfg.nix` | Book3 Pro 14" (NP940XFG, ALC298) — silent internal speakers |
| `nixos/samsung-speaker-fix.nix` | Book4 Pro/Ultra, Book5 Pro (MAX98390 amps) — silent internal speakers |
| `nixos/webcam-fix-book5.nix` | Book5 (IPU7, OV02C10/OV02E10) — camera (libcamera 0.8.0 + relay + optional systray) |
| `nixos/ipu-bridge-fix.nix` | Book5 convertibles on a native in-tree IPU7 stack — upside-down image without the relay |
| `nixos/ov02c10-26mhz-fix.nix` | Book3 / Book4 whose OV02C10 rejects a 26 MHz clock — sensor never probes |
| `nixos/resume-pl1-fix.nix` | Book5 (Lunar Lake) — ~400 MHz CPU PL1 throttle after long suspend |

The MAX98390 speaker module builds the kernel modules from source, loads them at boot, and sets up I2C amplifier detection via systemd. The 940XFG module is userspace-only (`hda-verb` COEF init via udev + a resume hook). The Book5 webcam module loads the camera stack early, installs the relay and IPU7 module configuration, hides raw V4L2 nodes in WirePlumber, and starts the camera services. The resume PL1 module runs `rapl-tau-pulse` on suspend/resume to clear post-suspend 400 MHz throttling on Lunar Lake. There is no Nix module for the Book3/Book4 IPU6 webcam *stack* ([`webcam-fix-libcamera/`](webcam-fix-libcamera/)) or the [`mic-fix/`](mic-fix/) yet — use the install scripts for those (the standalone `ov02c10-26mhz-fix.nix` module handles the 26 MHz sensor clock prerequisite). Contributed by [@pagliarinilucas](https://github.com/pagliarinilucas) (speaker) and [@ang3lo-azevedo](https://github.com/ang3lo-azevedo) (Book5 webcam and resume PL1 fix).

If your camera image comes out upside-down on a Galaxy Book 360 / convertible (e.g. NP960QHA, NP960QFG, NP960QGK) — i.e. the bundled `ipu-bridge` kernel module override didn't engage — set `hardware.samsungGalaxyBook.webcamFixBook5.videoFlip = true;` in your NixOS configuration to flip the camera-relay output in userspace.

## License

[GPL-2.0](LICENSE) — Free to use, modify, and redistribute. Derivative works must use the same license.

## Reporting Issues

If you run into problems, please [open an issue](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues) with your distro, kernel version (`uname -r`), and laptop model. Logs from `dmesg` or `journalctl` are helpful for debugging.

---

*Last updated: 2026-12-10*
