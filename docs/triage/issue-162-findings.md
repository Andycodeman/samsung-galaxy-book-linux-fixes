# Issue #162 — Book4 Pro 16" (960XGK) adaptive chromatic LSC prototype

Reporter: @szvince62 (same person as #160). Opened 2026-11-29. Status: OPEN, reply posted 2026-11-29
([7254866784](https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/issues/162#issuecomment-7254866784)).

## What it is

Not a bug report. Their existing ov02c10 + ipu-bridge DKMS fixes work. It is a
report of a private libcamera 0.7.0 prototype (installed in /opt, WirePlumber
override), and an offer to help make it generic. Changes in the prototype: OV02C10 helper, KBFC645
CCMs, CCT from the AWB neutral locus (record 15), black level in the GPU shader,
record-33 colour-only LSC resampled to 5x5, interpolated across the 5
illuminants. Questions are addressed to @4nrry.

## Findings

1. **960XGK uses KBFC645 too.** Their .aiqb reproduced the repo's five CCMs
   exactly, so `tuning/ov02c10-kbfc645.yaml` applies to that model. README
   note added (one owner, one report).
2. **They built on 0.7.0, the installer builds 0.7.2.** install.sh pins
   v0.7.2 because 0.7.0's SoftISP AGC truncates `gain(1.0)` (fixed upstream
   02277d4c, issue #71). A patch meant for this repo should be based on 0.7.2.
   Their earlier Snapshot black screen fits the #71 pattern (Snapshot using the
   distro 0.7.0). Not confirmed.
3. **Two of their items already ship.** install.sh already patches
   `CameraSensorHelperOv02c10` in, and both yaml files already set
   `BlackLevel: 4096`. Their shader black-level change may overlap the existing
   BlackLevel algorithm; worth asking what it adds.
4. **The tool already exports what they hand-built.**
   `webcam-fix-libcamera/tools/aiqb_to_libcamera.py --lsc-json out.json --lsc-ratio --lsc-size 5x5`
   writes record 33 resampled to 5x5 per illuminant, with CT attached and the
   file's own `grid_indices` (the per-file Bayer→channel map). That answers
   "generate locally from the user's own .aiqb" (yes, it already works that
   way) and gives a way to check their GRBG assumption against the file.
   Not run here: no .aiqb on this machine.
5. **The yaml header explains why this matters.** The opt-in CCMs are
   softened to 0.45 strength precisely because Simple IPA has no LSC and no
   neutral-locus AWB. With LSC + locus CCT in place, full-strength CCMs may
   become usable.
6. **Scope.** Shipping it means patching libcamera C++ + the GPU shader in the
   installer, on top of the helper patch: a much bigger surface than a yaml.
   The long-term home is upstream libcamera SoftISP (an LSC algorithm read from
   the tuning file). Good as an opt-in PR or upstream submission, not something
   to fold into install.sh by default yet.
7. **0.8.0 stutter / repeated sequence numbers** on IPU6 is a separate problem;
   0.8 work so far here was Book5 (#150/#152/#158/#159). Worth its own issue
   with logs if they want it looked at.

## Repo change

- webcam-fix-libcamera/README.md: KBFC645 section notes the 960XGK, linking #162.

## Reply (posted 2026-11-29, tool path written in full as
`webcam-fix-libcamera/tools/aiqb_to_libcamera.py`)

> Thanks @szvince62, this is a great write-up, and the results sound like a real step up.
>
> A few things from our side that might save you time:
>
> - **Base it on 0.7.2, not 0.7.0.** `webcam-fix-libcamera/install.sh` builds v0.7.2 on purpose. 0.7.0's SoftISP AGC computes `gain(1.0)` with an integer argument, so bright scenes can stay blown out (fixed upstream in 02277d4c, see #71). 0.7.2 keeps the same `libcamera.so.0.7` soname, so your patch should carry over with little or no change. That may also be the Snapshot black screen you saw before: Snapshot picking up the distro 0.7.0.
> - **Two of your items are already in the installer.** It already patches the `CameraSensorHelperOv02c10` helper in, and both tuning files set `BlackLevel: 4096` (64 in 10-bit, matching record 31). What does your shader black-level change add on top of the existing BlackLevel algorithm?
> - **Generating locally from the user's own .aiqb already works.** `tools/aiqb_to_libcamera.py --lsc-json lsc.json --lsc-ratio --lsc-size 5x5 <file.aiqb>` exports record 33 resampled to 5×5 for each illuminant, with its colour temperature. It also exports the file's own `grid_indices` (the 2×2 Bayer cell → channel map). That should let you check the GRBG assumption against the file instead of guessing. So yes: reading the user's own file is the approach that fits this repo, and it means we never ship Intel's tables.
> - **Good news for 960XGK owners:** your .aiqb reproducing the five CCMs exactly means `tuning/ov02c10-kbfc645.yaml` applies to your model as well. I've added that to the README.
>
> On making it reusable: the opt-in CCMs are softened to 0.45 strength precisely because Simple IPA has no LSC and no neutral-locus AWB (see the header of `tuning/ov02c10-kbfc645.yaml`). Your work addresses both, so it would be interesting to know whether full-strength matrices look right with your LSC enabled.
>
> If you'd like to contribute it, an opt-in PR would be welcome: the patch rebased on 0.7.2, with the tables read from the tuning YAML (generated by the tool) instead of compiled-in constants. libcamera upstream is the natural long-term home for a SoftISP LSC algorithm, and I'd encourage sending it there too. I'll leave the record 33 / locus questions to @4nrry, who knows that format best.
>
> The 0.8.0 stutter with repeated sequence numbers is worth its own issue if you want to chase it. Please include `LIBCAMERA_LOG_LEVELS=*:DEBUG` output from `cam -c1 --capture=60`.
