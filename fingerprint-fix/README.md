# Fingerprint Fix — Egis match-on-chip reader (`1c7a:05a1`) forgets every enrolled finger

The fingerprint reader in some Galaxy Books is an **Egis Technology (LighTuning) match-on-chip** sensor, USB ID **`1c7a:05a1`**. libfprint drives it with its `egismoc` driver, and enrolling seems to work: you touch the reader the requested number of times and `fprintd-enroll` reports success. But the first `fprintd-verify` fails, and fprintd then removes the finger again.

Newer firmware on this reader only **stores** an enrolled finger when the computer talks to it over **SDCP** (Secure Device Connection Protocol). Released libfprint has no SDCP support yet, so the print is never kept.

This fix builds libfprint from upstream [merge request !547](https://gitlab.freedesktop.org/libfprint/libfprint/-/merge_requests/547) ("Implement SDCP v2"), with three small fixes on top, and installs it as the package `libfprint-sdcp` in place of `libfprint`. fprintd works with it unchanged.

> **Arch-based distros only for now** (Arch, CachyOS, EndeavourOS, Manjaro…): the package is built with `makepkg`. The same source and patches work elsewhere, but there is no installer for other distros yet.

> [!WARNING]
> **This replaces your fingerprint library with code that upstream has not accepted yet.** libfprint is what fprintd, and so your login screen and `sudo` once you enable fingerprint in PAM, rely on to decide whether a finger matches. This fix installs it from the branch of a merge request that is still under review, pinned to one commit, plus three local patches.
>
> - The SDCP code has not been reviewed or released by the libfprint maintainers, and the branch predates libfprint 1.94.100.
> - `libfprint-sdcp` gets **no updates** from your distro: normal system updates leave it in place. Re-run this installer when the fix is updated here, and switch back with `uninstall.sh` once a libfprint release includes SDCP.
> - Keep your password as a fallback (the PAM line below uses `sufficient`, so a failed or unavailable fingerprint falls back to the password).
>
> Only install it if you want the fingerprint reader working before upstream support lands.

## Which laptops this is for

**Not every Galaxy Book.** Only laptops with the Egis reader `1c7a:05a1`:

| Reader / laptop | Status |
|---|---|
| Galaxy Book3 Pro 360 (NP960QFG), `1c7a:05a1` | Confirmed |
| Galaxy Book4 Pro (940XGK), `1c7a:05a1` | Confirmed by the recipe's author |
| Other Galaxy Books with `1c7a:05a1` | Expected to work (the problem is in the reader), untested |
| Other Egis readers (`1c7a:0582`–`0588`, `05a5`) | Not covered: unknown whether they need SDCP. The installer refuses them unless `--force` is given |
| Other vendors (Goodix, Synaptics, ELAN, FocalTech…) | Not affected; the installer stops |

## Do I have this bug?

```bash
lsusb | grep -i 1c7a
```

shows `1c7a:05a1 LighTuning Technology Inc.`, and after enrolling:

```bash
fprintd-verify
```

fails with `Print was not found on the devices storage`, and `fprintd-list "$USER"` no longer lists the finger.

## Install

```bash
curl -sL https://github.com/Andycodeman/samsung-galaxy-book-linux-fixes/archive/refs/heads/main.tar.gz | tar xz && cd samsung-galaxy-book-linux-fixes-main/fingerprint-fix && sudo ./install.sh
```

Run it with `sudo` from your normal account: the package is built as that user, because `makepkg` refuses to run as root. The build takes a few minutes. When pacman asks whether to remove `libfprint`, answer **y**: `libfprint-sdcp` replaces it.

The installer:

1. Checks for the `1c7a:05a1` reader and a Samsung machine (`--force` skips both).
2. Installs the build dependencies with `pacman -S --needed` (no system upgrade).
3. Builds the package from [`arch/PKGBUILD`](arch/PKGBUILD) in a temporary folder and runs libfprint's tests (`--nocheck` skips them).
4. Installs it with `pacman -U`, installs `fprintd` if missing, and stops `fprintd` so the next client loads the new library.

Then enroll and check a finger **as your user** (not with sudo):

```bash
fprintd-delete "$USER"   # only if you enrolled fingers before the fix
fprintd-enroll
fprintd-verify
fprintd-list "$USER"     # the finger must still be listed
```

## Using it to log in or for sudo

Enabling the reader for authentication is up to you and depends on your login manager. For `sudo`, put this line **at the top** of `/etc/pam.d/sudo`:

```
auth		sufficient	pam_fprintd.so max-tries=3 timeout=15
```

Keep a root shell open while you edit PAM files, so a mistake can't lock you out. A fingerprint login cannot unlock the GNOME keyring / KWallet, which still expect your password.

## Uninstall

```bash
sudo ./uninstall.sh
```

This puts the distro's `libfprint` back (answer **y** to removing `libfprint-sdcp`). Without SDCP the reader can't keep new fingers, so only do this once a libfprint release includes SDCP support. Fingers enrolled with the fix stay on the reader until you remove them with `fprintd-delete`.

## How it works

The package is built from MR !547's branch, pinned to the commit its author tested (`2d7c5277`, 2026-04-07), using a PKGBUILD based on Arch's own `libfprint` package. It `provides` and `conflicts` with `libfprint`, so normal system updates leave it in place.

Three local patches are applied on top (all in [`arch/`](arch/)):

| Patch | What it fixes |
|---|---|
| `fix-too-hot-error-message.patch` | In the MR branch, the new "untrusted device" error took over the "too hot" case's `break`, so overheating errors said "Could not verify integrity of the device, it cannot be trusted!" |
| `egismoc-longer-thermal-limit.patch` | libfprint stops using a reader after ~3 minutes of continuous use to prevent overheating, and waiting for a finger counts as use. A lock screen that keeps listening hits that limit. For `egismoc` this allows 10 minutes, cooling with a 15-minute setting (usable again after about 6 minutes of rest). |
| `sdcp-host-key-fixes.patch` | Every open creates a new SDCP key pair, and about 1 in 256 private keys was rejected for being shorter than 32 bytes. That left the open hanging and fprintd holding the reader ("Device was already claimed") until it restarted. The patch pads the key, makes a missing key fail the open instead, and logs OpenSSL errors as warnings. Root cause found in [drphilth/honor-fmbp-libfprint-sdcp#1](https://github.com/drphilth/honor-fmbp-libfprint-sdcp/issues/1). |

`check()` skips libfprint's `metainfo-validate` test, which downloads a GitLab URL that now returns 404 to anonymous clients.

## Upstream status

SDCP support is in review as [libfprint MR !547](https://gitlab.freedesktop.org/libfprint/libfprint/-/merge_requests/547). Once a libfprint release includes it, switch back with `sudo ./uninstall.sh` (or `sudo pacman -S libfprint`). The MR branch predates libfprint 1.94.100, so it lacks some of that release's later `egismoc` changes.

## Tested on

- **Samsung Galaxy Book3 Pro 360 (NP960QFG)** — Arch Linux, kernel 7.3.5, fprintd 1.94.5: enroll, verify, `sudo` and SDDM login with the fingerprint
- **Samsung Galaxy Book4 Pro (940XGK)** — the machine the recipe was written for, per [its author](https://github.com/madeitdisfar/libfprint-sdcp)

## Credits

- **Joshua Grisham and Benjamin Berg** — SDCP support in [libfprint MR !547](https://gitlab.freedesktop.org/libfprint/libfprint/-/merge_requests/547)
- **[madeitdisfar/libfprint-sdcp](https://github.com/madeitdisfar/libfprint-sdcp)** (Minjun Kim) — the Arch package recipe and the three patches, included here under the MIT license ([`arch/LICENSE.recipe`](arch/LICENSE.recipe))
- **[libfprint](https://gitlab.freedesktop.org/libfprint/libfprint)** developers; Arch Linux's `libfprint` packaging, which the PKGBUILD is based on

libfprint itself, which the PKGBUILD downloads at build time, is LGPL-2.1-or-later.
