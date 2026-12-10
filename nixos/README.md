# NixOS modules

Declarative equivalents of the install scripts, for NixOS users.

## Which module do I need?

| Module | Hardware | Fixes |
|---|---|---|
| [`speaker-fix-940xfg.nix`](speaker-fix-940xfg.nix) | Galaxy Book3 Pro 14" (NP940XFG, ALC298, SSID `0x144dc882`) | Silent internal speakers |
| [`samsung-speaker-fix.nix`](samsung-speaker-fix.nix) | Galaxy Book4 Pro/Ultra, Book5 Pro (MAX98390 amps) | Silent internal speakers |
| [`webcam-fix-book5.nix`](webcam-fix-book5.nix) | Galaxy Book5 (IPU7, OV02C10/OV02E10) | Camera not detected, purple tint, upside-down image |
| [`ipu-bridge-fix.nix`](ipu-bridge-fix.nix) | Galaxy Book5 convertibles on a native in-tree IPU7 stack | Upside-down image, without the relay |
| [`ov02c10-26mhz-fix.nix`](ov02c10-26mhz-fix.nix) | Any Book3/Book4 whose OV02C10 rejects a 26 MHz clock | Sensor never probes at all |
| [`resume-pl1-fix.nix`](resume-pl1-fix.nix) | Galaxy Book5 (Lunar Lake) | ~400 MHz CPU PL1 throttle after long s2idle suspend |

Not sure which speaker fix applies? Run:

```bash
cat /sys/class/dmi/id/product_name          # board, e.g. 940XFG
ls -d /sys/bus/acpi/devices/MAX98390:* 2>/dev/null   # MAX98390 amps present?
```

If `MAX98390:*` ACPI devices exist, use `samsung-speaker-fix.nix`. If
`product_name` is `940XFG` and that second command prints nothing, use
`speaker-fix-940xfg.nix`.

There is no Nix module for the Book3/Book4 IPU6 webcam *stack*
([`../webcam-fix-libcamera/`](../webcam-fix-libcamera/)) or the mic fix
([`../mic-fix/`](../mic-fix/)) yet — use the install scripts for those. The
sensor-level `ov02c10-26mhz-fix.nix` below is separate from, and a prerequisite
for, any camera stack.

## Importing the modules

The modules are plain NixOS modules. All of them except
`samsung-speaker-fix.nix` are opt-in and do nothing until you set their
`enable` option, so importing one is always safe.

Each module reads files from its sibling directories in this repo
(`../speaker-fix-940xfg`, `../camera-relay`, ...), so import the module **from a
checkout of the whole repo** — copying a single `.nix` file out on its own will
not evaluate.

### Option A — classic `configuration.nix`

Clone the repo somewhere permanent (it must still exist at rebuild time):

```bash
sudo git clone https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes.git \
  /etc/nixos/samsung-galaxy-book-linux-fixes
```

Then in `/etc/nixos/configuration.nix`:

```nix
{ config, pkgs, ... }:
{
  imports = [
    ./hardware-configuration.nix
    ./samsung-galaxy-book-linux-fixes/nixos/speaker-fix-940xfg.nix
  ];

  hardware.samsungGalaxyBook.speakerFix940xfg.enable = true;
}
```

```bash
sudo nixos-rebuild switch
```

### Option B — flake

Add the repo as a flake input and import the module from it:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    samsung-fixes = {
      url = "github:Andycodeman/samsung-galaxy-book-linux-fixes";
      flake = false;          # this repo is not a flake, just a source tree
    };
  };

  outputs = { self, nixpkgs, samsung-fixes, ... }: {
    nixosConfigurations.my-book = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./configuration.nix
        "${samsung-fixes}/nixos/speaker-fix-940xfg.nix"
        { hardware.samsungGalaxyBook.speakerFix940xfg.enable = true; }
      ];
    };
  };
}
```

```bash
sudo nixos-rebuild switch --flake .#my-book
```

To pick up later fixes from this repo: `nix flake update samsung-fixes`.

## `speaker-fix-940xfg.nix`

Galaxy Book3 Pro 14" only. Mainline has no `SND_PCI_QUIRK` for SSID
`0x144dc882`, so the ALC298's four internal class-D amps (NIDs `0x38`, `0x39`,
`0x3C`, `0x3D`) are never initialized and the speakers stay silent. This module
replays the Windows COEF init sequence with `hda-verb` — no kernel module, no
DKMS, nothing that a kernel update can break.

```nix
hardware.samsungGalaxyBook.speakerFix940xfg.enable = true;
```

What it does:

- Packages [`../speaker-fix-940xfg/alc298-amp-init.sh`](../speaker-fix-940xfg/alc298-amp-init.sh)
  with `alsa-tools` (for `hda-verb`) on its `PATH`.
- Adds a udev rule that starts `alc298-amp-init.service` when the sound card
  registers (`controlC*`). The unit deliberately has no `wantedBy` — starting it
  from the boot transaction races the codec.
- Re-runs the init on resume via `powerManagement.resumeCommands`, because
  suspend power-cycles the codec and the COEF writes are lost.

The script matches the codec's `vendor_id`/`subsystem_id` itself and exits 0 on
anything else, so it is harmless on other hardware — but do **not** enable it on
a MAX98390 machine; use `samsung-speaker-fix.nix` there.

Check it worked:

```bash
systemctl status alc298-amp-init.service
sudo alc298-amp-init          # re-run by hand; it is idempotent
```

## `samsung-speaker-fix.nix`

Book4 Pro/Ultra and Book5 Pro (MAX98390 amps). Builds the out-of-tree
`snd-hda-scodec-max98390` modules, loads them at boot, and creates the I2C
devices for the extra amplifiers via a systemd service.

This module has **no `enable` option** — importing it turns it on:

```nix
imports = [ ./samsung-galaxy-book-linux-fixes/nixos/samsung-speaker-fix.nix ];
```

By default it builds from a pinned GitHub tag. To build from your local
checkout instead:

```nix
hardware.samsungGalaxyBook.speakerFix.source = "local";
```

## `ov02c10-26mhz-fix.nix`

**Check this before blaming any camera software.** Some Book3/Book4 boards clock
the OV02C10 at 26 MHz while the in-tree driver only accepts 19.2 MHz:

```bash
dmesg | grep -i 'external clock'
# ov02c10 i2c-OVTI02C1:00: error -EINVAL: external clock 26000000 is not supported
# ov02c10 i2c-OVTI02C1:00: probe with driver ov02c10 failed with error -22
```

If you see that, the sensor never probes and **no camera stack can work** —
not libcamera, not `hardware.ipu6`. You will get IPU6 video nodes that produce
nothing, which looks like broken camera software but isn't.

```nix
hardware.samsungGalaxyBook.ov02c10ClockFix.enable = true;
```

The 26 MHz clock is a **per-board** property. Two machines with the same model
number can disagree, so decide by the dmesg line, never by model — that is why
this is opt-in rather than auto-detected.

After a rebuild and reboot, confirm the *patched* driver is the one that loaded:

```bash
modinfo ov02c10 | grep -E 'filename|description'
# filename:    /run/current-system/kernel-modules/lib/modules/<ver>/updates/ov02c10.ko.xz
# description: OmniVision OV02C10 sensor driver (patched: 26 MHz clock support)
```

If `description` lacks "patched", the in-tree driver loaded instead — report
that, it would mean something is overriding the normal module search order.
(NixOS merges the kernel and every `boot.extraModulePackages` into one tree and
re-runs `depmod`; `updates/` takes precedence over the in-tree `kernel/` tree,
so the patched copy is the one that should load.)

## `webcam-fix-book5.nix`

Book5 (IPU7, OV02C10/OV02E10):

```nix
hardware.samsungGalaxyBook.webcamFixBook5 = {
  enable = true;
};
```

Set `videoFlip = true;` if the image is upside-down on a Galaxy Book 360 /
convertible (NP960QHA, NP960QFG, NP960QGK, ...).

The patched libcamera is a separate package used only by the camera relay, so
the system `libcamera` stays stock and nothing else is rebuilt. Two things
follow from that:

- PipeWire's libcamera monitor is disabled. Applications see the camera only
  through the relay's V4L2 loopback node ("Built-in Front Camera"), not as a
  PipeWire libcamera source.
- The patches apply to libcamera 0.8.0 only. On any other version the module
  fails evaluation with a message saying so instead of failing the build.

`nixpkgsUnpatched` is gone along with the overlay it worked around. Remove it
from your configuration.

Other options:

| Option | Default | Purpose |
|---|---|---|
| `loopbackVideoNr` | `null` | Pin the relay loopback to `/dev/videoN`. Unset, it takes whichever number is free at module load, which races the IPU7 nodes. |
| `relayColorFilter` | `""` | GStreamer filter stages applied to the relay output, e.g. `videobalance saturation=0.95`. |
| `relativeLuminanceTarget` | `0.12` | Mean-luminance AGC target for OV02E10 on libcamera 0.8+ (`0.01`–`0.99`; replaces deprecated 0.7.2 `exposureTarget`). |
| `systray.enable` | `false` | Start the Camera Relay StatusNotifierItem tray indicator with the graphical session. |
| `lowNoise.enable` | `false` | OV02E10 driver that caps analog gain and makes up brightness with sensor digital gain. Reduces column noise and green shadows in dim rooms. |
| `lowNoise.maxAnalogueGain` | `64` | Analog gain ceiling in sensor units (16 = 1x). |
| `lowNoise.digitalGain` | `1020` | Fixed sensor digital gain (256 = 1x). |

The OV02E10 tuning used here is [`../webcam-fix-book5/ov02e10-0.8.yaml`](../webcam-fix-book5/ov02e10-0.8.yaml)
(installed into `share/libcamera/ipa/softisp/ov02e10.yaml`), with
`relativeLuminanceTarget` substituted at build time.

## `ipu-bridge-fix.nix`

Only the out-of-tree `ipu-bridge` override, with no relay and no patched
libcamera. Use it on a native in-tree IPU7 stack where stock libcamera works
but the image is upside-down, so the sensor rotation reaches every consumer.

```nix
hardware.samsungGalaxyBook.ipuBridgeFix.enable = true;
```

Do not combine it with `webcamFixBook5`, which already ships the same module.

## `resume-pl1-fix.nix`

Work around Lunar Lake CPUs staying pinned at ~400 MHz for ~30 s after a long
`s2idle` suspend (`pl1` throttle). Packages
[`../resume-pl1-fix/rapl-tau-pulse.sh`](../resume-pl1-fix/rapl-tau-pulse.sh)
and hooks it into `powerManagement.powerDownCommands` (`pre`, saving each
machine's firmware PL1 time window) and `powerManagement.resumeCommands`
(`post`, briefly pulsing the window so the limiter releases right away before
restoring the saved value 5 s later).

```nix
hardware.samsungGalaxyBook.resumePl1Fix.enable = true;
```

## Credits

- [@pagliarinilucas](https://github.com/pagliarinilucas) — `samsung-speaker-fix.nix`
- [@ang3lo-azevedo](https://github.com/ang3lo-azevedo) — `webcam-fix-book5.nix`, `resume-pl1-fix.nix`
