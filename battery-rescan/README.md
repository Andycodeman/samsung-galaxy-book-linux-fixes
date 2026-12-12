# Battery Rescan Fix — Missing `BAT1` / `ADP1` on Unplugged Cold Boot

> **Stopgap workaround:** This DKMS module is a stopgap until the mainline `samsung-galaxybook` driver rescans unenumerated `ACPI0003`/`PNP0C0A` devices after its `CSFI`/`CSXI` (`MBFD(1)`) probe call. Once that lands upstream, this module becomes a harmless no-op and can be removed with `sudo ./uninstall.sh`.

## Symptom

On affected Samsung Galaxy Book models (such as the Galaxy Book4 Ultra `960XGL`), powering on the laptop **without the charger plugged in** (when battery charge is ≥ ~30%) leaves the battery (`BAT1`) and AC adapter (`ADP1`) missing from `/sys/class/power_supply/` (only `ucsi-source-psy-*` entries appear). Desktop environments show no battery icon, percentage, or power profile switching.

Cold-booting **with the charger plugged in** works normally.

## Firmware Cause (DSDT)

Verified in the Galaxy Book4 Ultra (`NP960XGL-XG1BR`, BIOS `P11ALX.490.260826.06`) DSDT:

1. During early boot, `\_SB.PC00.LPCB.H_EC._REG(3, 1)` checks `LINX != 1 && ACEX == 0 && B1EX == 1 && (B1RR >> 8) >= 0x1E` and temporarily sets `PWRS = 1` and `WDC0 = 0x81`.
2. While `WDC0 == 0x81 && ACEX != PWRS`, both `\_SB.ADP1._STA` and `\_SB.PC00.LPCB.H_EC.BAT1._STA` return `0`, so Linux's initial ACPI bus scan skips them (`acpi_device_enumerated(adev) == false`) and never binds `acpi-ac` or `acpi-battery`.
3. Shortly afterward, `samsung-galaxybook` probes `SAM0430` and calls `CSFI`/`CSXI` (or EC query `_Q74` fires), which evaluates `H_EC.MBFD(1)`. `MBFD` clears `WDC0`, restores `PWRS`, and emits `Notify(\_SB, 0)`, `Notify(ADP1, 1)`, and `Notify(BAT1, 1)`. Linux ignores `Device Check` notifications on devices without hotplug scan handlers until an explicit `acpi_bus_scan()` runs.
4. Writing `EC.LINX = 1` (offset `0x75`) is **not** used because `H_EC.DNTF` returns early when `LINX == 1`, suppressing NVIDIA dGPU power-limit D-notifies (`0xD1`–`0xD5`).

## How This Fix Works

The `battery_rescan` DKMS module:

1. Only activates on Samsung Electronics laptops with a Galaxy Book ACPI platform device (`SAM0427`–`SAM0430` / `SAMB430`).
2. Walks the ACPI namespace (`acpi_walk_namespace` + `acpi_get_object_info`, so hidden `_STA == 0` devices are not skipped) to locate standard `ACPI0003` (AC) and `PNP0C0A` (battery) handles and checks them under `acpi_scan_lock`. If they are already enumerated (plugged-in boot or unaffected model), it exits as a zero-cost no-op.
3. If either device was skipped at boot, hooks `ACPI_SYSTEM_NOTIFY` (`Device Check` / `Bus Check`) plus a bounded startup check and calls `acpi_bus_scan(handle)` under `acpi_scan_lock` once `_STA` reports present (with a one-time `\_SB.PC00.LPCB.H_EC.MBFD(1)` fallback after ~3 s on `SAM0430` if `samsung-galaxybook` has not cleared `WDC0`).

Compatible with Secure Boot / kernel lockdown once signed via DKMS MOK, and builds on both GCC and Clang/LTO kernels.

## Install

```bash
cd battery-rescan
sudo ./install.sh
```

Supports Ubuntu/Debian (`apt`), Fedora (`dnf`), and Arch-based distros (`pacman`).

## Verify

Shut down completely, unplug the charger (with battery ≥ 30%), and power on. Then run:

```bash
ls /sys/class/power_supply/
sudo dmesg | grep battery_rescan
```

You should see `ADP1` and `BAT1` in `/sys/class/power_supply/`, and kernel log lines like:

```text
battery_rescan: ACPI0003 was not enumerated at boot, hooking rescan
battery_rescan: PNP0C0A was not enumerated at boot, hooking rescan
battery_rescan: rescanned ACPI0003 (_STA=0x1f, ret=0)
battery_rescan: rescanned PNP0C0A (_STA=0x1f, ret=0)
```

## Uninstall

```bash
cd battery-rescan
sudo ./uninstall.sh
```

## Tested On

- **Samsung Galaxy Book4 Ultra (`NP960XGL-XG1BR`, BIOS `P11ALX.490.260826.06`)** — Ubuntu 26.10 (Kubuntu, KDE Plasma 6.7.5), kernel `7.3.0-15-generic` (see [#134](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/134))
