# Resume PL1 Fix — Lunar Lake stuck at 400 MHz after suspend

After a long suspend (lid closed for several hours or overnight), Galaxy Book5 (Lunar Lake) laptops can be very sluggish for about **30 seconds** after resume: animations stutter, opening a terminal takes seconds, every command is slow. It then recovers on its own.

During that time **all CPU cores are pinned at ~400 MHz** and the GPU reports throttle reason **`pl1`**, even though the package only draws a few watts. There are no errors in `dmesg` and nothing looks wrong in `top`/`btop`, so the cause is easy to miss.

This fix installs a `system-sleep` hook that briefly shortens the PL1 time window right after resume, so the limiter releases immediately instead of after a full window.

> **This is a workaround, not a root-cause fix.** The underlying bug is in how the CPU's power limiter handles a long s2idle suspend (firmware and/or resume path). It is not Samsung-specific: the same symptom is reported on a ThinkPad X1 Carbon Gen 13 with the same CPU (see [Upstream status](#upstream-status)).

## Do I have this bug?

Right after resuming from a long suspend, while the system is still slow, run:

```bash
cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq
cat /sys/class/drm/card*/device/tile0/gt0/freq0/throttle/reasons
```

If every core reads around `400000` and the throttle reason is `pl1`, you have it. Short suspends (under ~1 h) usually do not trigger it.

## Install

```bash
cd resume-pl1-fix
sudo ./install.sh
```

The installer refuses to run on non-Samsung machines or on CPUs that are not Lunar Lake (family 6, model 189). Use `--force` to override.

What gets installed:

| File | Purpose |
|---|---|
| `/usr/local/sbin/rapl-tau-pulse.sh` | Saves, pulses and restores the PL1 time window |
| `/lib/systemd/system-sleep/rapl-tau-pulse` | Calls it before suspend and after resume |

## Uninstall

```bash
sudo ./uninstall.sh
```

## How it works

The CPU enforces PL1 (long-term power limit) as an average over a time window, **Tau**. On the Galaxy Book5 Pro 16" the firmware's DTT `PPCC` table allows Tau between 23 and 32 s, and the MMIO RAPL window is set to 32 s (`31981568` µs after hardware rounding).

After a long suspend the limiter behaves as if the package had been over budget, and keeps all cores at the lowest frequency for roughly one Tau. Shortening Tau makes it re-evaluate almost immediately.

The hook does three things:

1. **Before suspend** (`pre`): reads the current Tau from `/sys/class/powercap/intel-rapl-mmio:0/constraint_0_time_window_us` and saves it to `/run/rapl-tau-pulse.orig`. Values below 1 s are treated as bogus and never saved.
2. **After resume** (`post`): writes `125000` µs (0.125 s) to the window.
3. **5 seconds later**: writes the saved value back. The restore is scheduled with `systemd-run`, because a background job started from a `system-sleep` hook is killed when the hook exits, which would leave the short window in place.

Nothing is hardcoded: Tau is read from each machine just before every suspend, so each model keeps its own firmware value, and a reboot always returns to the firmware/thermald value.

Every step is logged:

```bash
journalctl -t rapl-tau-pulse
```

```
rapl-tau-pulse: post: window 31981568 us, pulsing to 125000 us for 5 s
rapl-tau-pulse: restore: window back to 31981568 us
```

## Measurements

Samsung Galaxy Book5 Pro 16" (NP960XHA), Intel Core Ultra 7 256V, BIOS `P11AMA.220.260526.02`, Ubuntu 24.04.5, kernel 7.0.0-42-generic, `thermald --adaptive`, on battery. Sampled every ~2 s after resume.

| | Without fix (14 h 36 min suspend) | With fix (13 h 55 min suspend) |
|---|---|---|
| First sample after resume | ~400 MHz on all 8 cores, `pl1` | ~400 MHz on all 8 cores, `pl1` (bug triggered) |
| After the pulse | still ~400 MHz, `pl1` for ~30 s | 1000–2100 MHz, `none`, 2 s after resume |
| Felt lag | ~30 s, terminal slow to open | none |

The 30 s episode matches the 32 s Tau, which is consistent with the limiter staying engaged for one window.

## Side effects

- For 5 seconds after resume, PL1 is averaged over 0.125 s instead of 32 s, so short turbo bursts above PL1 are limited during that time. Nothing else changes.
- Power limits themselves (PL1/PL2 values, platform profiles) are not touched.

## Upstream status

- Reported on the `platform-driver-x86` / `linux-pm` mailing lists for a ThinkPad X1 Carbon Gen 13 (Lunar Lake): [[BUG] Lunar Lake: 400 MHz after s2idle; PL1 Tau affects reproduction and recovery](https://ratatoskr.run/platform-driver-x86/2026/09/17526315). The Tau pulse idea comes from that report.
- Same symptom on a ThinkPad X9-15: [intel/linux-intel-lts#84](https://github.com/intel/linux-intel-lts/issues/84).
- No kernel patch or BIOS update is known to fix it yet. If one lands, uninstall this fix.

## Tested on

- **Samsung Galaxy Book5 Pro 16" (NP960XHA)** — Ubuntu 24.04.5, kernel 7.0.0-42-generic, BIOS P11AMA.220.260526.02
- **Samsung Galaxy Book5 Pro 14" (NP940XHA)** — Fedora 45 (KDE Plasma), kernel 7.3.7-300.fc45.x86_64, BIOS P10VAJ.390.260522.02 (no more ~30 s of sluggishness after a long lid-closed suspend on battery, [#177](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/177))
