# Issue #179 — reply (posted 2026-12-08, comment 7523315081)

Thanks David, this is a really useful report, and thanks for building and testing the series on your 940XHA.

I've checked it against the posted series (the 4-patch mbox from patchwork) and agree on both points:

- All three checks in `max98390-hda-check-upstream.sh` match it: `"MAX98390"` in `smi_acpi_ids` (2/4), `snd-hda-scodec-max98390` + `-i2c` (3/4), and `alc298-samsung-max98390-4-amps` contains the `alc298-samsung-max98390` string we grep for (4/4).
- 4/4 only adds `SND_PCI_QUIRK(0x144d, 0xc892, ...)`, so on every other model the auto-remover would take the fix away from a kernel that can't drive the speakers.

The series hasn't been applied anywhere yet, so nobody on a distro kernel is affected today, but this has to be fixed before it reaches a released kernel.

One small correction: `check-upstream.sh` doesn't delete `/lib/firmware/max98390-galaxybook.bin` (only `uninstall.sh` does). It removes the DKMS driver that reads it, so the file is left behind unused. For `--windows` users the result is the same, though: their tuning stops being applied.

**Yes please to a PR for 1 and 2.** A few things I'd like it to handle:

1. **A fixed SSID list doesn't know which kernel it's running on.** Once, say, `ca07` is added upstream in a later kernel, a `ca07` owner running a kernel that has the series but not yet that quirk line would still be removed. So either tie each SSID to the kernel that first carries its quirk, or (better, if it exists) find a runtime signal that this kernel's `snd-hda-codec-alc269` actually has a quirk for this machine, so there's no list to maintain. Your patched 7.3.8 with the local `ca08` line is the right place to look for one. I'm not sure what's observable while our DKMS modules are still loaded.
2. **Upstream tuning filenames** are `maxim/max98390-hda-%08x-%d.bin` from `codec->core.subsystem_id`, so lowercase hex with no `0x` (e.g. `maxim/max98390-hda-144dc892-0.bin`). Many distros ship linux-firmware compressed, so accept `.bin.zst` / `.bin.xz` as well as `.bin`.
3. **Fail safe:** if the codec SSID can't be read, or anything is ambiguous, keep the fix and log why.
4. Keep the `--windows` notice to one log line per boot, and point it at `uninstall.sh` as the way to switch over by hand.

I've updated the README upstream status (your point 3) on our side: it now links the posted series, says only `144d:c892` is covered so far, and tells anyone running a kernel with the series on another model to disable the check service until the fix is in.

Thanks again for testing the series on real hardware and writing up the comparison with `--windows`.
