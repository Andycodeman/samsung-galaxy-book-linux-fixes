{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hardware.samsungGalaxyBook.webcamFixBook5;
  inherit (config.boot) kernelPackages;
  inherit (kernelPackages) kernel;
  kernelUsesClang = kernel.stdenv.cc.isClang or false;
  cc =
    if kernelUsesClang
    then pkgs.llvmPackages.clang-unwrapped
    else pkgs.gcc;
  # The kernel package set's own module make flags, as nixpkgs' modules use them:
  # absolute paths to the toolchain the kernel was built with (kernels that pin
  # their own nixpkgs, like CachyOS, use a different clang than the system, and
  # objtool rejects mismatched objects), including the objcopy that BTF generation
  # runs, and from nixpkgs 2026-10-13 on the kmodigest hook that signs modules.
  moduleMakeFlags = lib.escapeShellArgs kernelPackages.kernelModuleMakeFlags;
  # Through Kbuild's modules_install rather than copying the .ko: nixpkgs from
  # 2026-10-13 on has the kernel's make flags sign each module with kmodigest
  # there, and aggregateModules fails on a module without its .ko.cer
  # (NixOS/nixpkgs#575192). The flags are always passed, since that signing
  # hook is one of them. DEPMOD=true: NixOS runs depmod over the merged tree.
  installModules = ''
    make -C ${kernel.dev}/lib/modules/${kernel.modDirVersion}/build M=$PWD \
      ${moduleMakeFlags} \
      INSTALL_MOD_PATH=$out INSTALL_MOD_DIR=extra DEPMOD=true modules_install
  '';

  # The 0.8.0 SoftISP patches (frame-length, awb-fast-start, agc-hold-steady)
  # are cut against libcamera 0.8.0 (the version currently in nixpkgs).
  libcameraPatchedVersion = "0.8.0";

  # Scoped patched libcamera: same patches/yamls as upstream
  # webcam-fix-book5.nix, but as a side package instead of a global
  # nixpkgs.overlays override. System pkgs.libcamera (and therefore
  # pipewire -> sdl2-compat -> ffmpeg -> qtwebengine/electron) stays stock
  # and hits cache.nixos.org. Only the relay uses this build.
  libcamera-book5 = pkgs.libcamera.overrideAttrs (old: {
    patches =
      (old.patches or [])
      ++ [
        ../webcam-fix-book5/libcamera-bayer-fix/bayer-fix-v0.7.patch
        ../webcam-fix-book5/libcamera-bayer-fix/gpu-debayer-texel-centre.patch
        ../webcam-fix-book5/libcamera-bayer-fix/sensor-keep-flips.patch
        ../webcam-fix-book5/libcamera-bayer-fix/softisp-frame-length.patch
        ../webcam-fix-book5/libcamera-bayer-fix/awb-fast-start.patch
        ../webcam-fix-book5/libcamera-bayer-fix/agc-hold-steady.patch
      ];

    postPatch =
      (old.postPatch or "")
      + ''
        HELPER_FILE=""
        for candidate in src/ipa/libipa/camera_sensor_helper.cpp \
                         src/libcamera/sensor/camera_sensor_helper.cpp; do
          if [ -f "$candidate" ]; then
            HELPER_FILE="$candidate"
            break
          fi
        done
        if [ -n "$HELPER_FILE" ]; then
          if ! grep -q 'CameraSensorHelperOv02c10' "$HELPER_FILE"; then
            sed -i '/#endif.*__DOXYGEN__/i\
        class CameraSensorHelperOv02c10 : public CameraSensorHelper\
        {\
        public:\
        \tCameraSensorHelperOv02c10()\
        \t{\
        \t\tgain_ = AnalogueGainLinear{ 1, 0, 0, 16 };\
        \t}\
        };\
        REGISTER_CAMERA_SENSOR_HELPER("ov02c10", CameraSensorHelperOv02c10)\
        ' "$HELPER_FILE"
          fi
          if ! grep -q 'CameraSensorHelperOv02e10' "$HELPER_FILE"; then
            sed -i '/#endif.*__DOXYGEN__/i\
        class CameraSensorHelperOv02e10 : public CameraSensorHelper\
        {\
        public:\
        \tCameraSensorHelperOv02e10()\
        \t{\
        \t\tgain_ = AnalogueGainLinear{ 1, 0, 0, 16 };\
        \t}\
        };\
        REGISTER_CAMERA_SENSOR_HELPER("ov02e10", CameraSensorHelperOv02e10)\
        ' "$HELPER_FILE"
          fi
        fi
      '';
    # Libcamera 0.8 renamed the Software ISP IPA from "simple" to "softisp"
    # and reads tuning files from share/libcamera/ipa/softisp/.
    postInstall =
      (old.postInstall or "")
      + ''
        install -Dm644 ${../webcam-fix-book5/ov02c10.yaml} \
          $out/share/libcamera/ipa/softisp/ov02c10.yaml
        install -Dm644 ${../webcam-fix-book5/ov02e10-0.8.yaml} \
          $out/share/libcamera/ipa/softisp/ov02e10.yaml
        substituteInPlace $out/share/libcamera/ipa/softisp/ov02e10.yaml \
          --replace-fail "relativeLuminanceTarget: 0.12" "relativeLuminanceTarget: ${toString cfg.relativeLuminanceTarget}" \
          --replace-fail "yTarget: 0.12" "yTarget: ${toString cfg.relativeLuminanceTarget}"
      '';
  });

  visionDriversSrc = pkgs.fetchFromGitHub {
    owner = "intel";
    repo = "vision-drivers";
    rev = "a8d772f261bc90376944956b7bfd49b325ffa2f2";
    hash = "sha256-zOvCZKGwOGT9kcJiefzx/duHqR0V8PYhNbqsMHkH1r4=";
  };

  intelCvsModule = pkgs.stdenvNoCC.mkDerivation {
    pname = "vision-driver";
    version = "1.0.0-${kernelPackages.kernel.modDirVersion}";

    src = visionDriversSrc;

    nativeBuildInputs =
      [kernelPackages.kernel.dev cc pkgs.gnumake pkgs.perl pkgs.xz]
      # pahole and the rest of what BTF generation and module compression need
      ++ kernel.moduleBuildDependencies
      ++ lib.optionals kernelUsesClang [pkgs.llvmPackages.lld];

    buildPhase = ''
      make -C ${kernelPackages.kernel.dev}/lib/modules/${kernelPackages.kernel.modDirVersion}/build \
        M=$PWD modules ${moduleMakeFlags}
    '';

    installPhase = installModules;

    meta = with lib; {
      description = "Intel Vision Driver (intel_cvs) for Samsung Galaxy Book5 webcam support";
      license = licenses.gpl2Only;
      platforms = platforms.linux;
    };
  };

  ipuBridgeModule = pkgs.stdenvNoCC.mkDerivation {
    pname = "ipu-bridge-fix";
    version = "1.1-${kernelPackages.kernel.modDirVersion}";

    src = ../webcam-fix-book5/ipu-bridge-fix;

    nativeBuildInputs =
      [kernelPackages.kernel.dev cc pkgs.gnumake pkgs.perl pkgs.xz]
      # pahole and the rest of what BTF generation and module compression need
      ++ kernel.moduleBuildDependencies
      ++ lib.optionals kernelUsesClang [pkgs.llvmPackages.lld];

    buildPhase = ''
      make -C ${kernelPackages.kernel.dev}/lib/modules/${kernelPackages.kernel.modDirVersion}/build \
        M=$PWD modules ${moduleMakeFlags}
    '';

    installPhase = installModules;

    meta = with lib; {
      description = "Samsung ipu-bridge rotation fix for Galaxy Book5 cameras";
      license = licenses.gpl2Only;
      platforms = platforms.linux;
    };
  };

  ov02e10LowNoiseModule = pkgs.stdenvNoCC.mkDerivation {
    pname = "ov02e10-lownoise";
    version = "1.0-${kernelPackages.kernel.modDirVersion}";

    src = ../webcam-fix-book5/ov02e10-lownoise-fix;

    nativeBuildInputs =
      [kernelPackages.kernel.dev cc pkgs.gnumake pkgs.perl pkgs.xz]
      # pahole and the rest of what BTF generation and module compression need
      ++ kernel.moduleBuildDependencies
      ++ lib.optionals kernelUsesClang [pkgs.llvmPackages.lld];

    buildPhase = ''
      make -C ${kernelPackages.kernel.dev}/lib/modules/${kernelPackages.kernel.modDirVersion}/build \
        M=$PWD modules ${moduleMakeFlags}
    '';

    installPhase = installModules;

    meta = with lib; {
      description = "OV02E10 driver with analog gain cap and digital gain parameters";
      license = licenses.gpl2Only;
      platforms = platforms.linux;
    };
  };

  cameraRelayMonitor = pkgs.stdenvNoCC.mkDerivation {
    pname = "camera-relay-monitor";
    version = "1.0";

    src = ../camera-relay;

    nativeBuildInputs = [pkgs.gcc];

    dontConfigure = true;
    dontFixup = true;

    buildPhase = ''
      gcc -O2 -Wall -o camera-relay-monitor camera-relay-monitor.c
    '';

    installPhase = ''
      install -Dm755 camera-relay-monitor $out/bin/camera-relay-monitor
    '';
  };

  relayGstPlugins = [
    pkgs.gst_all_1.gstreamer
    pkgs.gst_all_1.gst-plugins-base
    pkgs.gst_all_1.gst-plugins-good
    pkgs.gst_all_1.gst-plugins-bad
    libcamera-book5
  ];

  # The launcher execs gst-launch with a fresh environment and only trusts
  # FHS paths, so point it at the store. It is not installed setgid here:
  # the ISYS nodes are not restricted to a camera-relay group on NixOS.
  cameraRelayGst = pkgs.stdenv.mkDerivation {
    pname = "camera-relay-gst";
    version = "1.0";

    src = ../camera-relay;

    dontConfigure = true;

    postPatch =
      ''
        substituteInPlace camera-relay-gst.c \
          --replace-fail '"/usr/bin/gst-launch-1.0", "/usr/local/bin/gst-launch-1.0"' \
                         '"${pkgs.gst_all_1.gstreamer.bin}/bin/gst-launch-1.0"' \
          --replace-fail '"/usr/local/bin/cam", "/usr/bin/cam"' \
                         '"${libcamera-book5}/bin/cam"' \
          --replace-fail '"/usr/lib/", "/usr/lib64/", "/usr/share/",' \
                         '"/nix/store/", "/usr/lib/", "/usr/lib64/", "/usr/share/",' \
          --replace-fail '"/etc/glvnd/egl_vendor.d/", "/usr/share/glvnd/egl_vendor.d/",' \
                         '"/run/opengl-driver/share/glvnd/egl_vendor.d/", "/etc/glvnd/egl_vendor.d/", "/usr/share/glvnd/egl_vendor.d/",'
      ''
      # The fresh environment would drop the rotation override, and without it
      # the bayer-fix patch decodes the grid wrong (purple/green tint).
      + lib.optionalString cfg.videoFlip ''
        substituteInPlace camera-relay-gst.c \
          --replace-fail 'env[n++] = "PATH=/usr/local/bin:/usr/bin:/bin";' \
                         'env[n++] = "PATH=/usr/local/bin:/usr/bin:/bin"; env[n++] = "LIBCAMERA_FORCE_OV02E10_ROTATION=180";'
      '';

    # Not setgid, so the launcher may keep its caches in the caller's
    # CACHE_DIRECTORY instead of the shared /var/cache/camera-relay.
    buildPhase = ''
      $CC -O2 -Wall -DCAMERA_RELAY_USER_CACHE -o camera-relay-gst camera-relay-gst.c
    '';

    installPhase = ''
      install -Dm755 camera-relay-gst $out/bin/camera-relay-gst
    '';
  };

  cameraRelay = pkgs.stdenvNoCC.mkDerivation {
    pname = "camera-relay";
    version = "1.0";

    src = ../camera-relay;

    nativeBuildInputs = [pkgs.makeWrapper];

    dontConfigure = true;
    dontFixup = true;

    installPhase = ''
      install -Dm755 camera-relay $out/share/camera-relay/camera-relay

      substituteInPlace $out/share/camera-relay/camera-relay \
        --replace "/usr/local/bin/camera-relay-monitor" "${cameraRelayMonitor}/bin/camera-relay-monitor" \
        --replace "/usr/local/bin/camera-relay-gst" "${cameraRelayGst}/bin/camera-relay-gst" \
        --replace "/usr/local/bin/camera-relay" "$out/bin/camera-relay"

      mkdir -p $out/bin
      makeWrapper $out/share/camera-relay/camera-relay $out/bin/camera-relay \
        --prefix PATH : ${lib.makeBinPath [
        pkgs.bash
        pkgs.coreutils
        pkgs.findutils
        pkgs.gawk
        pkgs.gnugrep
        pkgs.gnused
        pkgs.kmod
        pkgs.procps
        pkgs.systemd
        pkgs.util-linux
        # nudge-wireplumber: v4l2-ctl, pw-dump and python3
        pkgs.v4l-utils
        pkgs.pipewire
        pkgs.python3
        libcamera-book5
        pkgs.gst_all_1.gstreamer
        pkgs.gst_all_1.gst-plugins-base
        pkgs.gst_all_1.gst-plugins-good
        pkgs.gst_all_1.gst-plugins-bad
      ]} \
        --set LIBCAMERA_IPA_MODULE_PATH ${libcamera-book5}/lib/libcamera/ipa \
        ${lib.optionalString cfg.videoFlip "--set LIBCAMERA_FORCE_OV02E10_ROTATION 180"} \
        --prefix GST_PLUGIN_PATH : ${lib.makeSearchPath "lib/gstreamer-1.0" [libcamera-book5]} \
        --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath [libcamera-book5]}
    '';

    meta = with lib; {
      description = "On-demand libcamera to v4l2loopback relay for Samsung Galaxy Book5";
      license = licenses.gpl2Only;
      platforms = platforms.linux;
    };
  };

  # The tray runs RELAY_CMD for both status and the start and stop actions.
  # Status needs the service's RuntimeDirectory to read the right state file,
  # but start and stop must go through systemd: it owns that directory and the
  # on-demand service settings, and removes the directory when the service
  # stops. So wrap: systemctl for start and stop, the real binary with
  # RUNTIME_DIRECTORY set for everything else.
  relayTrayCmd = pkgs.writeShellScript "camera-relay-tray-cmd" ''
    case "$1" in
      start|stop) exec ${pkgs.systemd}/bin/systemctl --user "$1" camera-relay.service ;;
    esac
    export RUNTIME_DIRECTORY="$XDG_RUNTIME_DIR/camera-relay"
    exec ${cameraRelay}/bin/camera-relay "$@"
  '';

  cameraRelaySystray = pkgs.stdenvNoCC.mkDerivation {
    pname = "camera-relay-systray";
    version = "1.0";

    src = ../camera-relay;

    nativeBuildInputs = [pkgs.wrapGAppsHook3 pkgs.gobject-introspection];
    buildInputs = [
      pkgs.gtk3
      pkgs.libayatana-appindicator
      (pkgs.python3.withPackages (ps: [ps.pygobject3]))
    ];

    dontConfigure = true;
    dontBuild = true;

    # Persistence is the camera-relay user unit declared below. The tray's
    # persistent toggles would write a second unit to ~/.config/systemd/user
    # and cannot disable the NixOS one, so they are left out of the menu.
    postPatch = ''
      substituteInPlace camera-relay-systray.py \
        --replace-fail 'RELAY_CMD = "/usr/local/bin/camera-relay"' \
                       'RELAY_CMD = "${relayTrayCmd}"' \
        --replace-fail ${lib.escapeShellArg "        menu.append(self.item_persistent)\n\n        menu.append(Gtk.SeparatorMenuItem())\n"} "" \
        --replace-fail ${lib.escapeShellArg "        menu.append(item_disable_hide)\n"} ""
    '';

    installPhase = ''
      runHook preInstall
      install -Dm755 camera-relay-systray.py $out/bin/camera-relay-systray
      install -Dm644 -t $out/share/icons/hicolor/symbolic/apps yaru-icons/*.svg
      runHook postInstall
    '';

    meta = with lib; {
      description = "Tray indicator for the Samsung Galaxy Book5 camera relay";
      license = licenses.gpl2Only;
      platforms = platforms.linux;
      mainProgram = "camera-relay-systray";
    };
  };

  cameraRelayServiceEnvironment = {
    LIBCAMERA_IPA_MODULE_PATH = "${libcamera-book5}/lib/libcamera/ipa";
    GST_PLUGIN_SYSTEM_PATH_1_0 = lib.makeSearchPath "lib/gstreamer-1.0" (map lib.getLib [
      pkgs.gst_all_1.gstreamer
      pkgs.gst_all_1.gst-plugins-base
      pkgs.gst_all_1.gst-plugins-good
      pkgs.gst_all_1.gst-plugins-bad
    ]);
    # The launcher drops GST_PLUGIN_SYSTEM_PATH_1_0, so every plugin the
    # pipeline needs has to be on GST_PLUGIN_PATH.
    GST_PLUGIN_PATH = lib.makeSearchPath "lib/gstreamer-1.0" (map lib.getLib relayGstPlugins);
    LD_LIBRARY_PATH = lib.makeLibraryPath [libcamera-book5];
  };

  wireplumberLuaRule = ''
    -- Disable raw V4L2 IPU7 ISYS capture nodes in PipeWire.
    -- These are internal pipeline nodes from the IPU7 kernel driver that output
    -- raw bayer data unusable by applications. libcamera handles the actual camera
    -- pipeline and exposes a proper source. This rule only affects the V4L2 monitor.

    table.insert(v4l2_monitor.rules, {
      matches = {
        {
          { "api.v4l2.cap.card", "matches", "ipu7" },
        },
      },
      apply_properties = {
        ["device.disabled"] = true,
      },
    })
  '';

  wireplumberConfRule = ''
    # Disable raw V4L2 IPU7 ISYS capture nodes in PipeWire.
    # These are internal pipeline nodes from the IPU7 kernel driver that output
    # raw bayer data unusable by applications. libcamera handles the actual camera
    # pipeline and exposes a proper source. This rule only affects the V4L2 monitor.

    monitor.v4l2.rules = [
      {
        matches = [
          { api.v4l2.cap.card = "ipu7" }
        ]
        actions = {
          update-props = {
            device.disabled = true
            # api.v4l2.cap.card only reaches the node props, where
            # device.disabled is ignored.
            node.disabled = true
          }
        }
      }
    ]
  '';

  wireplumberUsesConf = lib.versionAtLeast (pkgs.wireplumber.version or "0.5") "0.5";
in {
  imports = [
    (lib.mkRemovedOptionModule ["hardware" "samsungGalaxyBook" "webcamFixBook5" "nixpkgsUnpatched"] ''
      The patched libcamera is now a package used only by the camera relay,
      so the system package set is no longer overlaid and there is nothing
      left to shield from rebuilds. Remove the option from your configuration.
    '')
  ];

  options.hardware.samsungGalaxyBook.webcamFixBook5 = {
    enable = lib.mkEnableOption "Samsung Galaxy Book 5 webcam fix (IPU7/OV02C10/OV02E10, relay-scoped libcamera, no system overlay)";

    videoFlip = lib.mkOption {
      type = lib.types.bool;
      default = false;
      example = true;
      description = ''
        Force the OV02E10 sensor to be treated as rotation=180 inside
        the patched relay libcamera. This corrects the Bayer grid decoding
        (fixing purple color tints) and provides rotation metadata.

        Enable this on Samsung Galaxy Book 360 / convertible models
        (NP960QHA, NP960QFG, NP960QGK, ...) where the OV02E10 sensor is
        physically mounted inverted.

        Strictly opt-in. The env var is only consumed by the libcamera
        bayer-fix patch when the sensor model is exactly `ov02e10`.
      '';
    };

    loopbackVideoNr = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.unsigned;
      default = null;
      example = 50;
      description = ''
        Fixed /dev/videoN number for the relay loopback. By default it takes
        whichever number is free when the module loads, which races the IPU7
        nodes. Pin it for consumers that need a stable path, such as face
        authentication daemons that open the node directly.
      '';
    };

    relayColorFilter = lib.mkOption {
      type = lib.types.str;
      default = "";
      example = "videoflip method=vertical-flip ! videobalance hue=0.05 saturation=0.95";
      description = ''
        Optional GStreamer elements to apply to the camera-relay output.
        Can be used to apply video flips or color balancing for V4L2 apps.
      '';
    };

    relativeLuminanceTarget = lib.mkOption {
      type = lib.types.numbers.between 0.01 0.99;
      default = 0.12;
      example = 0.14;
      description = ''
        Mean-luminance AGC target for OV02E10 on libcamera 0.8+ (0-1 scale;
        libipa's default is 0.16, ov02e10-0.8.yaml uses 0.12 with backlight
        constraints).
      '';
    };

    systray.enable = lib.mkEnableOption ''
      the Camera Relay tray indicator, started with the graphical session.
      It shows whether the relay is idle or streaming and can start or stop
      it. Needs a StatusNotifierItem tray (KDE, waybar, GNOME with the
      AppIndicator extension)
    '';

    lowNoise = {
      enable = lib.mkEnableOption ''
        the OV02E10 low-noise driver, which caps analog gain and makes up the
        brightness with sensor digital gain. At high analog gain the sensor's
        column noise and per-channel black offset grow, showing as vertical
        bands and green shadows in dim rooms. See
        webcam-fix-book5/ov02e10-lownoise-fix/README.md
      '';

      maxAnalogueGain = lib.mkOption {
        type = lib.types.ints.between 16 248;
        default = 64;
        description = "Analog gain ceiling in sensor units (16 = 1x, 64 = 4x, 248 = 15.5x).";
      };

      digitalGain = lib.mkOption {
        type = lib.types.ints.between 256 1020;
        default = 1020;
        description = "Fixed sensor digital gain (256 = 1x, 1020 = ~4x).";
      };
    };
  };

  config = lib.mkIf cfg.enable {
      # Intentionally no nixpkgs.overlays here. Upstream patches libcamera
      # globally, which cascades: libcamera -> pipewire -> sdl2-compat ->
      # ffmpeg -> qtwebengine/electron (hours of source builds, no binary
      # cache hit). libcamera-book5 above carries the same bayer-fix patch,
      # sensor helpers and tuning yamls but is referenced only by the relay,
      # so system pipewire/ffmpeg stay stock and cached.
      #
      # WirePlumber's libcamera monitor is disabled below so PipeWire
      # consumers (Chromium, Electron, Firefox PipeWire camera) only see the
      # relay node instead of a stock-libcamera one with the wrong bayer order.

      assertions = [
        {
          assertion = libcamera-book5.version == libcameraPatchedVersion;
          message = ''
            hardware.samsungGalaxyBook.webcamFixBook5: the libcamera patches only
            apply to ${libcameraPatchedVersion}, but libcamera-book5 provides
            ${libcamera-book5.version}. Pin libcamera-book5 to
            ${libcameraPatchedVersion} or update the patches in
            webcam-fix-book5/libcamera-bayer-fix.
          '';
        }
        {
          assertion = !(config.hardware.samsungGalaxyBook.ipuBridgeFix.enable or false);
          message = ''
            hardware.samsungGalaxyBook.webcamFixBook5 already ships the
            ipu-bridge override. Disable hardware.samsungGalaxyBook.ipuBridgeFix,
            both install extra/ipu-bridge.ko.
          '';
        }
      ];

      boot = {
        initrd.kernelModules = [
          "usb_ljca"
          "gpio_ljca"
          "intel_cvs"
          "ipu-bridge"
        ];

        kernelModules = [
          "usb_ljca"
          "gpio_ljca"
          "intel_cvs"
          "ipu-bridge"
          "v4l2loopback"
        ];

        extraModulePackages =
          [
            intelCvsModule
            ipuBridgeModule
            kernelPackages.v4l2loopback
          ]
          ++ lib.optional cfg.lowNoise.enable ov02e10LowNoiseModule;

        extraModprobeConfig = lib.mkIf cfg.lowNoise.enable ''
          options ov02e10 max_again=${toString cfg.lowNoise.maxAnalogueGain} dgain=${toString cfg.lowNoise.digitalGain}
        '';
      };

      environment = {
        # The tray host looks its icons up by name, so they have to be in
        # the system profile rather than only inside the tray's own wrapper.
        systemPackages = [cameraRelay] ++ lib.optional cfg.systray.enable cameraRelaySystray;

        # No LIBCAMERA_IPA_MODULE_PATH in the session: the patched IPA shares
        # a changed SwIspStats layout with its own libcamera.so, so a stock
        # libcamera program picking it up would read a mismatched struct.

        etc =
          {
            "modules-load.d/intel-ipu7-camera.conf".text = ''
              # IPU7 camera module chain for Lunar Lake
              # LJCA provides GPIO/USB control for the vision subsystem
              usb_ljca
              gpio_ljca
              # Intel Computer Vision Subsystem, powers the camera sensor
              intel_cvs
            '';

            "modprobe.d/intel-ipu7-camera.conf".text = ''
              # Ensure LJCA and intel_cvs are loaded before the camera sensor probes.
              # Without this, the sensor may fail to bind on boot.
              # LJCA (GPIO/USB) -> intel_cvs (CVS) -> sensor
              softdep intel_cvs pre: usb_ljca gpio_ljca
              softdep ov02c10 pre: intel_cvs usb_ljca gpio_ljca
              softdep ov02e10 pre: intel_cvs usb_ljca gpio_ljca
            '';

            "modprobe.d/99-camera-relay-loopback.conf".text = ''
              options v4l2loopback devices=1 exclusive_caps=0 card_label="Built-in Front Camera"${lib.optionalString (cfg.loopbackVideoNr != null) " video_nr=${toString cfg.loopbackVideoNr}"}
            '';
          }
          // lib.optionalAttrs wireplumberUsesConf {
            "wireplumber/wireplumber.conf.d/50-disable-ipu7-v4l2.conf".text = wireplumberConfRule;
          }
          // lib.optionalAttrs (!wireplumberUsesConf) {
            "wireplumber/main.lua.d/51-disable-ipu7-v4l2.lua".text = wireplumberLuaRule;
          };
      };

      # Also keeps PipeWire from holding the sensor the relay needs.
      services.pipewire.wireplumber.extraConfig."51-disable-libcamera-monitor" = {
        "wireplumber.profiles".main."monitor.libcamera" = "disabled";
      };

      systemd.user.services = {
        camera-relay = {
          description = "Camera Relay (on-demand libcamera to v4l2loopback)";
          after = ["pipewire.service" "wireplumber.service"];
          wantedBy = ["default.target"];
          serviceConfig = {
            Type = "simple";
            CacheDirectory = "camera-relay";
            RuntimeDirectory = "camera-relay";
            ExecStart = "${cameraRelay}/bin/camera-relay start --on-demand";
            # WirePlumber probes the loopback before the monitor pins YUYV and
            # caches the catch-all range, which WebRTC cannot use.
            ExecStartPost = "-${cameraRelay}/bin/camera-relay nudge-wireplumber";
            ExecStop = "${cameraRelay}/bin/camera-relay stop";
            Restart = "on-failure";
            RestartSec = 5;
          };
          environment =
            cameraRelayServiceEnvironment
            // lib.optionalAttrs cfg.videoFlip {
              LIBCAMERA_FORCE_OV02E10_ROTATION = "180";
            }
            // lib.optionalAttrs (cfg.relayColorFilter != "") {
              RELAY_COLOR_FILTER = cfg.relayColorFilter;
            };
        };

        camera-relay-systray = lib.mkIf cfg.systray.enable {
          description = "Camera Relay tray indicator";
          partOf = ["graphical-session.target"];
          after = ["graphical-session.target" "camera-relay.service"];
          wantedBy = ["graphical-session.target"];
          serviceConfig = {
            ExecStart = lib.getExe cameraRelaySystray;
            Restart = "on-failure";
            RestartSec = 5;
          };
        };
      };
  };
}
