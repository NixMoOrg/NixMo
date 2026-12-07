# overlays/default.nix
# Default NixMo overlay applied automatically to every device NixOS system.
#
# Add mobile-specific packages here when they are not available in upstream
# nixpkgs. Devices can then reference them as `pkgs.<name>` in their
# configuration.

final: prev: {
  # Example:
  # mobile-tool = prev.callPackage ../pkgs/mobile-tool { };

  # NixMo-maintained phoc build, pinned ahead of nixpkgs (still on 0.54.0 /
  # wlroots 0.19) to phoc 0.56.0 / wlroots 0.20.1 -- the versions
  # postmarketOS ships. Originally bumped chasing a phoc crash that only
  # reproduced under phrog (see phrog comment below); kept since it's a
  # strict version upgrade, but not otherwise required for the phosh-only
  # setup this module currently uses.
  phoc = final.callPackage ../pkgs/phoc { };

  # NixMo-maintained Phosh build, pinned independently of nixpkgs so we
  # control the version.
  phosh = final.callPackage ../pkgs/phosh { callaudiod = prev.callaudiod; };

  # callaudiod 0.1.99, the final release: it stops doing routing itself when
  # WirePlumber is in charge of it (WirePlumber >= 0.5.12 switches to the
  # "Voice Call" card profile on its own via its ModemManager module), so the
  # two don't race. nixpkgs is still on 0.1.10. callaudiod is deprecated
  # upstream; it remains only because GNOME Calls' speaker/mute buttons still
  # go through libcallaudio.
  callaudiod = prev.callaudiod.overrideAttrs (old: rec {
    version = "0.1.99";
    # 0.1.99 added a libappstream dependency (for detecting WirePlumber)
    buildInputs = (old.buildInputs or [ ]) ++ [ final.appstream ];
    # It decides whether WirePlumber is in charge of routing by dlopen()ing
    # libwireplumber-0.5.so.0 and checking it is newer than 0.5.10. That
    # library is not in its library path on NixOS, so without this it would
    # conclude WirePlumber is absent and keep routing calls itself.
    nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ final.patchelf ];
    postFixup = (old.postFixup or "") + ''
      patchelf --add-rpath ${final.wireplumber}/lib $out/bin/callaudiod
    '';
    src = final.fetchFromGitLab {
      owner = "mobian1";
      repo = "callaudiod";
      tag = version;
      hash = "sha256-uHE9rctUcFBA3+lpd56wkEjs25Ob0FBZGQ3wyczdFcI=";
    };
  });

  # GNOME Calls only needs libcallaudio, a D-Bus client library whose protocol
  # is unchanged since 0.1.10; keep it on the stock cached build. Rebuilding it
  # against the bumped callaudiod runs its test suite, which needs bwrap/user
  # namespaces and fails inside the (emulated) build sandbox.
  calls = prev.calls.override { callaudiod = prev.callaudiod; };

  # greetd greeter for Phosh; not packaged in nixpkgs. Builds and runs, but
  # not currently wired into modules/phosh.nix: under greetd (unlike GDM)
  # its gnome-session integration hits a kernel-generated SIGHUP on the
  # greeter's VT a couple seconds into every session (traced to
  # gnome-session's leader-systemd.c FIFO handshake reacting to the VT
  # hangup, not a phrog or packaging bug -- see project memory). Kept
  # available for whoever picks this back up.
  phrog = final.callPackage ../pkgs/phrog { };

  # FastRPC daemon for ADSP-hosted services (sensors, etc). Not packaged in
  # nixpkgs. See modules/hexagonrpc.nix for how it's run.
  hexagonrpc = final.callPackage ../pkgs/hexagonrpc { };

  # Qualcomm modem stack (qrtr transport + PD mapper + EFS/firmware
  # servers). None of these are packaged in nixpkgs. See
  # modules/qualcomm-modem.nix for how they're wired together.
  qrtr = final.callPackage ../pkgs/qrtr { };
  qmic = final.callPackage ../pkgs/qmic { };
  pd-mapper = final.callPackage ../pkgs/pd-mapper { };
  rmtfs = final.callPackage ../pkgs/rmtfs { };
  tqftpserv = final.callPackage ../pkgs/tqftpserv { };

  # IMS Data service for VoLTE on Qualcomm SoC modems (QRTR); not in nixpkgs.
  "81voltd" = final.callPackage ../pkgs/81voltd { };

  # Isar's native core, which nixpkgs' Flutter apps only get prebuilt for
  # x86_64. See pkgs/libisar.
  libisar = final.callPackage ../pkgs/libisar { };

  # Finamp (Jellyfin music player) on aarch64. nixpkgs' Flutter can't
  # cross-compile Linux apps, so it's built natively for the device, from
  # the same nixpkgs: the GPU driver gets loaded into the app, and needs a
  # glibc no older than the system's.
  finamp =
    let
      native = import final.path { localSystem = final.stdenv.hostPlatform.system; };
    in
    native.callPackage ../pkgs/finamp {
      libisar = native.callPackage ../pkgs/libisar { };
    };
}
