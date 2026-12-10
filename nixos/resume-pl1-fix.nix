# Work around Lunar Lake CPUs stuck at ~400 MHz after a long s2idle suspend.
#
# After a long suspend, Intel MMIO RAPL can keep package PL1 engaged for one
# PL1 time window (Tau, ~32 s on Galaxy Book5 Pro) even at a few watts. Briefly
# shortening constraint_0_time_window_us after resume makes the limiter
# re-evaluate and release right away, then restores the saved window 5 s later.
#
# Usage:
#   imports = [ .../nixos/resume-pl1-fix.nix ];
#   hardware.samsungGalaxyBook.resumePl1Fix.enable = true;
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hardware.samsungGalaxyBook.resumePl1Fix;

  raplTauPulse = pkgs.stdenvNoCC.mkDerivation {
    pname = "rapl-tau-pulse";
    version = "1.0";

    src = ../resume-pl1-fix;

    nativeBuildInputs = [pkgs.makeWrapper];

    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;

    installPhase = ''
      install -Dm755 rapl-tau-pulse.sh $out/bin/rapl-tau-pulse
      substituteInPlace $out/bin/rapl-tau-pulse \
        --replace-fail '"$0" restore' "\"$out/bin/rapl-tau-pulse\" restore"
      wrapProgram $out/bin/rapl-tau-pulse \
        --prefix PATH : ${
        lib.makeBinPath [
          pkgs.coreutils
          pkgs.systemd
          pkgs.util-linux
        ]
      }
    '';

    meta = with lib; {
      description = "Lunar Lake post-suspend 400 MHz RAPL PL1 throttle workaround";
      license = licenses.gpl2Only;
      platforms = platforms.linux;
    };
  };
in {
  options.hardware.samsungGalaxyBook.resumePl1Fix = {
    enable = lib.mkEnableOption "Lunar Lake post-suspend 400 MHz RAPL PL1 throttle workaround";
  };

  config = lib.mkIf cfg.enable {
    powerManagement.powerDownCommands = ''
      ${raplTauPulse}/bin/rapl-tau-pulse pre || true
    '';

    powerManagement.resumeCommands = ''
      ${raplTauPulse}/bin/rapl-tau-pulse post || true
    '';
  };
}
