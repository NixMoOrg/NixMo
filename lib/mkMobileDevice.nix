# lib/mkMobileDevice.nix
# High-level function to build a complete mobile device NixOS system.
#
# Combines device-specific configuration with user configuration to produce
# NixOS configurations, U-Boot bootimgs, and sparse system images.
#
# Usage in device flake:
#   outputs = { self, nixpkgs, nixmo }:
#     nixmo.lib.mkMobileDevice { inherit self nixpkgs nixmo; } {
#       device = import ./device.nix;
#       configuration = ./configuration.nix;
#     };
{ self, nixpkgs, nixmo }:
{ device
, configuration
, system ? "aarch64-linux"
  # Build platform for the canonical nixosConfigurations output.
  #
  # This defaults to `system`, i.e. a native aarch64 build.  It used to default
  # to `builtins.currentSystem or system`, which made the flake evaluate to a
  # different configuration depending on whether it was evaluated purely -- in
  # pure eval `currentSystem` is absent and it silently fell back to `system`
  # anyway, so this is the same result without the impurity.
  #
  # Note that nixosConfigurations is therefore *not* cross-compiled: building it
  # on an x86_64 host emulates the entire build.  The cross-compiled outputs are
  # packages.x86_64-linux.*; pass buildSystem = "x86_64-linux" here if you want
  # a cross-compiled nixosConfigurations entry too.
, buildSystem ? system
}:

let
  lib = nixpkgs.lib;
  forAllBuildSystems = fn: lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (buildSystem: fn buildSystem);

  resolveDevice = buildSystem:
    let
      p = nixmo.lib.mkPkgsForTarget buildSystem system;
      raw = if builtins.isPath device then import device else device;
    in
    if builtins.isFunction raw then raw { pkgs = p; inherit lib nixmo; } else raw;

  # NixOS modules that depend on a resolved device attrset.
  deviceModules = cfg: pkgs: kernelPackagesCross:
    let
      alsaUcm =
        if cfg ? alsa && cfg.alsa ? src then
          nixmo.lib.mkAlsaUcmConf
            {
              inherit pkgs;
            }
            {
              src = cfg.alsa.src;
              name = cfg.alsa.name or "${cfg.name or "mobile"}-alsa-ucm";
            }
        else null;
    in
    [
      ({ ... }: {
        nixpkgs.hostPlatform = system;
        nixpkgs.overlays = [ nixmo.overlays.default ];
      })
      ({ ... }: {
        # Bake this device's own flake into the image so `nixos-rebuild
        # switch`/`boot` work on-device out of the box: nixos-rebuild
        # auto-detects /etc/nixos/flake.nix and, with no --flake given,
        # builds the nixosConfigurations attr matching the machine's
        # hostname (which is why device.name and networking.hostName
        # need to agree -- see the device's configuration.nix).
        #
        # flake.nix/flake.lock/device.nix (and anything else alongside
        # them) rarely change, so they're baked in read-only and always
        # track exactly what's running. configuration.nix is the file
        # people actually edit day to day, so instead it's copied once on
        # first boot as a real, writable file and never touched again --
        # on-device edits survive subsequent `nixos-rebuild switch` runs
        # instead of being clobbered back to the image-build-time version.
        #
        # These use `mode = "0444"` (copy real file content into /etc)
        # rather than environment.etc's default symlink mode. The default
        # would make /etc/nixos/flake.nix a symlink to
        # /etc/static/nixos/flake.nix, itself a symlink into the Nix
        # store -- a two-hop chain that `nix flake` commands fail to
        # resolve when treating /etc/nixos as a local path flake (nix
        # mishandles copying a directory containing symlinks that point
        # outside of it), breaking `nixos-rebuild switch`/`boot` and even
        # `nix flake metadata /etc/nixos` entirely. A real file has no
        # such chain.
        nix.settings.experimental-features = [ "nix-command" "flakes" ];

        environment.etc =
          let
            configName = baseNameOf (toString configuration);
          in
          lib.mapAttrs'
            (name: _: lib.nameValuePair "nixos/${name}" { source = self + "/${name}"; mode = "0444"; })
            (lib.filterAttrs (name: _: name != configName) (builtins.readDir self));

        system.activationScripts.nixmoSeedConfiguration =
          let
            configName = baseNameOf (toString configuration);
          in
          lib.stringAfter [ "etc" ] ''
            if [ ! -e /etc/nixos/${configName} ]; then
              install -Dm644 ${self}/${configName} /etc/nixos/${configName}
            fi
          '';
      })
      nixmo.nixosModules.default
      cfg.nixosModule
      configuration
    ]
    ++ lib.optional (kernelPackagesCross != null) (
      { ... }: {
        boot.kernelPackages = kernelPackagesCross;
      }
    )
    ++ lib.optional (cfg ? firmware && cfg.firmware ? kernel && cfg.firmware.kernel != null) (
      { ... }: {
        # Put device-specific firmware ahead of linux-firmware so the
        # vendor-provided files take precedence when paths collide.
        hardware.firmware = lib.mkBefore [ cfg.firmware.kernel ];
      }
    )
    ++ lib.optional (cfg ? firmware && cfg.firmware ? initrd && cfg.firmware.initrd != null) (
      { ... }: {
        # Copy the filtered initrd firmware tree directly into the initrd.
        # Using boot.initrd.extraFiles avoids import-from-derivation that
        # would happen if we enumerated individual paths at evaluation time.
        boot.initrd.extraFiles."/lib/firmware".source = "${cfg.firmware.initrd}/lib/firmware";
      }
    )
    ++ lib.optional (cfg ? firmware && cfg.firmware ? initrdPaths && cfg.firmware.initrdPaths != null && cfg.firmware.initrdPaths != [ ]) (
      { ... }: {
        # Legacy/manual initrd firmware path list still supported if a device
        # chooses to provide it explicitly.
        boot.initrd.extraFirmwarePaths = cfg.firmware.initrdPaths;
      }
    )
    ++ lib.optional (alsaUcm != null) (
      { config, ... }: {
        environment.etc."alsa/ucm2".source = "${alsaUcm}/share/alsa/ucm2";
        # Useful for manual debugging (alsaucm/aplay) from an interactive
        # shell, but this alone does NOT reach PipeWire/WirePlumber: it only
        # populates /etc/set-environment, which systemd units never source.
        environment.variables.ALSA_CONFIG_UCM2 = "${alsaUcm}/share/alsa/ucm2";

        # PipeWire/WirePlumber are what actually open the ALSA devices and
        # need this UCM tree, but pkgs.alsa-lib bakes in its own default
        # (a symlink to the *upstream* alsa-ucm-conf), so without the env
        # var reaching those processes they silently fall back to the
        # unforked profiles. services.pipewire.systemWide defaults to
        # false, so they normally run as systemd *user* units, which
        # environment.variables/systemd.globalEnvironment never reach either
        # -- set it directly on the units, matching how nixpkgs' own
        # pipewire/wireplumber modules inject plugin env vars.
        systemd.user.services.pipewire.environment = lib.mkIf (!config.services.pipewire.systemWide) {
          ALSA_CONFIG_UCM2 = "${alsaUcm}/share/alsa/ucm2";
        };
        systemd.user.services.wireplumber.environment = lib.mkIf (!config.services.pipewire.systemWide) {
          ALSA_CONFIG_UCM2 = "${alsaUcm}/share/alsa/ucm2";
        };
        systemd.services.pipewire.environment = lib.mkIf config.services.pipewire.systemWide {
          ALSA_CONFIG_UCM2 = "${alsaUcm}/share/alsa/ucm2";
        };
        systemd.services.wireplumber.environment = lib.mkIf config.services.pipewire.systemWide {
          ALSA_CONFIG_UCM2 = "${alsaUcm}/share/alsa/ucm2";
        };
      }
    )
    ++ lib.optional (cfg ? stage1 && cfg.stage1 ? kernel && cfg.stage1.kernel ? modules && cfg.stage1.kernel.modules != [ ]) (
      let
        stage1Modules = cfg.stage1.kernel.modules;
        stage1ForceLoad = cfg.stage1.kernel.forceLoadModules or [ ];
      in
      { ... }: {
        boot.initrd.availableKernelModules = stage1Modules ++ stage1ForceLoad;
        boot.initrd.kernelModules = stage1ForceLoad;
      }
    );

  # Build a NixOS system for a given build platform.  This is used both for the
  # cross-compiled package outputs and for the canonical nixosConfigurations.
  nixosSystemFor = buildSystem: kernelPackagesCross:
    let
      pkgs = nixmo.lib.mkPkgsForTarget buildSystem system;
      cfg = resolveDevice buildSystem;
    in
    nixpkgs.lib.nixosSystem {
      system = buildSystem;
      specialArgs = { inherit nixmo; };
      modules = deviceModules cfg pkgs kernelPackagesCross;
    };

in
{
  packages = forAllBuildSystems (buildSystem:
    let
      pkgs = nixmo.lib.mkPkgsForTarget buildSystem system;
      nativePkgs = pkgs.buildPackages;

      cfg = resolveDevice buildSystem;
      hasKernel = cfg ? kernel && cfg.kernel != null;

      kernelPackagesCross =
        if hasKernel then
          nixmo.lib.mkMobileKernel
            {
              inherit pkgs lib nixpkgs;
            }
            cfg.kernel
        else null;

      nixosSystem = nixosSystemFor buildSystem kernelPackagesCross;

      uboot-bootimg = nixmo.lib.mkUbootBootimg { inherit pkgs lib; } {
        inherit (cfg.uboot) config deviceTree;
        bootimg = cfg.bootimg or { };
        extraPatches = cfg.uboot.extraPatches or [ ];
      };

      diskImage = nixmo.lib.mkDiskImage {
        inherit pkgs lib;
        config = nixosSystem.config;
      };

      system-image = nixmo.lib.mkSparseImage { inherit pkgs lib; } {
        image = diskImage;
        name = "userdata";
      };

    in
    {
      inherit uboot-bootimg system-image;

      bundle = pkgs.symlinkJoin {
        name = "mobile-bundle";
        paths = [ uboot-bootimg system-image ];
      };

      default = if buildSystem == system then system-image else uboot-bootimg;
    }
  );

  nixosConfigurations = let
    cfg = resolveDevice buildSystem;
    hasKernel = cfg ? kernel && cfg.kernel != null;
    pkgs = nixmo.lib.mkPkgsForTarget buildSystem system;
    kernelPackagesCross =
      if hasKernel then
        nixmo.lib.mkMobileKernel { inherit pkgs lib nixpkgs; } cfg.kernel
      else null;
  in {
    ${cfg.name or "default"} = nixosSystemFor buildSystem kernelPackagesCross;
  };
}
