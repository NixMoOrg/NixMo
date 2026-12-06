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
  # By default this follows the image the device is running: every system
  # built here records its build platform in /etc/nixos/nixmo-build-system
  # (see buildSystemFile below), next to the baked-in flake. When
  # `nixos-rebuild` evaluates that flake on the device, it picks the file up
  # and arrives at the same kernel derivation the image was built with, so
  # an image cross-compiled on x86_64 doesn't make the device compile a
  # native kernel, and a natively built one keeps building natively.
  #
  # Where the file doesn't exist (a checkout of the device flake, not the
  # copy in /etc/nixos), it falls back to `system`, a native build. It
  # deliberately doesn't use `builtins.currentSystem`, which pure evaluation
  # doesn't have. Passing buildSystem explicitly overrides both.
  #
  # A change that needs a new kernel still has to be built on the recorded
  # build platform: with "x86_64-linux", on an x86_64 machine.
, buildSystem ? null
}:

let
  lib = nixpkgs.lib;

  # Name of the file, in /etc/nixos and so in the device flake there, that
  # records the build platform of the running system.
  buildSystemFile = "nixmo-build-system";

  canonicalBuildSystem =
    let
      recorded = self + "/${buildSystemFile}";
      fromFile = lib.trim (builtins.readFile recorded);
    in
    if buildSystem != null then buildSystem
    else if builtins.pathExists recorded then
      (if builtins.elem fromFile [ "x86_64-linux" "aarch64-linux" ] then fromFile
       else throw "${toString recorded}: unsupported build platform '${fromFile}'")
    else system;

  forAllBuildSystems = fn: lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (buildSystem: fn buildSystem);

  # The NixMo loader (github:NixMoOrg/NixMo-Loader), NixMo's default boot
  # method: a small kernel + initramfs in the Android `boot` partition that
  # shows the generations (systemd-boot entries) and kexecs into one. A
  # device opts out with `bootMethod = "u-boot";`.
  loaderFlake = nixmo.inputs.nixmo-loader;
  bootMethodOf = cfg: cfg.bootMethod or "nixmo-loader";
  usesLoader = cfg:
    let m = bootMethodOf cfg; in
    if m == "nixmo-loader" then true
    else if m == "u-boot" then false
    else throw "device.nix: bootMethod must be \"nixmo-loader\" or \"u-boot\", not \"${m}\"";

  # The device tree to boot, relative to the kernel's dtbs and without
  # `.dtb` (e.g. "qcom/sm7325-nothing-spacewar"); U-Boot's is the default.
  deviceTreeOf = cfg: cfg.deviceTree or (cfg.uboot.deviceTree or null);

  resolveDevice = buildSystem:
    let
      p = nixmo.lib.mkPkgsForTarget buildSystem system;
      raw = if builtins.isPath device then import device else device;
    in
    if builtins.isFunction raw then raw { pkgs = p; inherit lib nixmo; } else raw;

  # NixOS modules that depend on a resolved device attrset.
  deviceModules = buildSystem: cfg: pkgs: kernelPackagesCross:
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

        # A copied (non-symlink) environment.etc entry must be a file:
        # a directory given a mode comes out as an empty file, which left
        # firmware/, kernel-patches/ etc. empty and the flake unbuildable.
        # So every file is listed individually, subdirectories included.
        environment.etc =
          let
            configName = baseNameOf (toString configuration);
            root = self.outPath;
            files = lib.filter
              (rel: rel != configName && rel != buildSystemFile)
              (map (f: builtins.unsafeDiscardStringContext (lib.removePrefix "${root}/" (toString f)))
                (lib.filesystem.listFilesRecursive root));
          in
          lib.listToAttrs (map
            (rel: lib.nameValuePair "nixos/${rel}" { source = "${root}/${rel}"; mode = "0444"; })
            files)
          // {
            # How this system was built; see buildSystem above.
            "nixos/${buildSystemFile}" = { text = "${buildSystem}\n"; mode = "0444"; };
          };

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

      # With system.replaceDependencies, the running system holds rewritten
      # copies of the affected packages, which don't refer to the originals
      # they were made from. A rebuild on the device makes the copies again
      # and needs those originals, and the ones NixMo or the device overlays
      # (phosh, phoc, ...) are in no binary cache, so a garbage collection
      # that dropped them would leave the next rebuild compiling them.
      # Keep the un-rewritten system as a GC root, written at activation.
      #
      # Not system.extraDependencies: replaceDependencies rewrites the whole
      # closure, that included, so it would keep rewritten copies again.
      # The path's string context is dropped for the same reason; a system
      # deployed from another machine therefore doesn't carry the originals
      # with it, and the root stays dangling until they're there.
      ({ config, lib, extendModules, ... }: {
        system.activationScripts.nixmoUnreplacedSystemRoot =
          let
            root = "/nix/var/nix/gcroots/nixmo-unreplaced-system";
            unreplaced = (extendModules {
              modules = [{ system.replaceDependencies.replacements = lib.mkForce [ ]; }];
            }).config.system.build.toplevel;
            path = builtins.unsafeDiscardStringContext unreplaced.outPath;
          in
          if config.system.replaceDependencies.replacements == [ ] then
            "rm -f ${root}"
          else ''
            mkdir -p ${dirOf root}
            ln -sfn ${path} ${root}
          '';
      })
    ]
    ++ lib.optional (kernelPackagesCross != null) (
      { ... }: {
        boot.kernelPackages = kernelPackagesCross;
      }
    )
    ++ lib.optional (deviceTreeOf cfg != null) (
      { lib, ... }: {
        # Named exactly (not FDTDIR), so boot entries carry one DTB.
        hardware.deviceTree.name = lib.mkDefault "${deviceTreeOf cfg}.dtb";
      }
    )
    ++ lib.optionals (usesLoader cfg) [
      loaderFlake.nixosModules.default
      ({ lib, ... }: {
        # systemd-boot-format entries on every switch, for the loader.
        boot.loader.nixmo-kexec.enable = lib.mkDefault true;
        # The static aarch64 build: the plain package would compile Rust
        # (under emulation, for images built on x86_64).
        boot.loader.nixmo-kexec.package = lib.mkDefault loaderFlake.packages.${buildSystem}.nixmo-loader-static;
        # Nothing reads extlinux.conf without U-Boot.
        boot.loader.generic-extlinux-compatible.enable = lib.mkOverride 900 false;
      })
    ]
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
      modules = deviceModules buildSystem cfg pkgs kernelPackagesCross;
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

      # The loader's boot.img: this device's kernel source and patches (so
      # the device tree matches), configured with only what the loader
      # drives: NixMo-Loader's base fragment plus the device's
      # `loader.kernelFragments` (SoC clocks, storage, keys, USB, ...).
      loader-bootimg =
        let
          loaderCfg = cfg.loader or { };
          fragments = loaderCfg.kernelFragments or
            (throw ''
              ${cfg.name or "device"}: the NixMo loader (the default boot method) needs
              a loader kernel config fragment: set loader.kernelFragments in
              device.nix, or bootMethod = "u-boot" to keep U-Boot.'');
          dt = deviceTreeOf cfg;
          kernel = loaderFlake.lib.mkLoaderKernel { inherit pkgs; } {
            inherit (cfg.kernel) src version;
            patches = cfg.kernel.patches or [ ];
            inherit fragments;
          };
        in
        loaderFlake.lib.mkLoaderBootimg { inherit pkgs; } ((cfg.bootimg or { }) // {
          inherit kernel;
          deviceTree = if dt != null then "${dt}.dtb"
            else throw "${cfg.name or "device"}: set deviceTree in device.nix for the NixMo loader";
          cmdline = loaderCfg.cmdline or "";
        });

      # What goes in the `boot` partition, as boot.img.
      boot-image =
        let img = if usesLoader cfg then "${loader-bootimg}/loader-boot.img" else "${uboot-bootimg}/u-boot.img";
        in pkgs.buildPackages.runCommand "boot-image" { } ''
          mkdir -p $out
          ln -s ${img} $out/boot.img
        '';

      # With system.replaceDependencies (Spacewar's pinned libcamera, for
      # one) the image holds only the rewritten packages. A rebuild on the
      # phone redoes the rewrite, which needs the originals first; nixpkgs'
      # come from the binary cache, but anything overlaid by NixMo or the
      # device (phosh, phoc, ...) is in no cache and would be compiled on
      # the phone. So the un-rewritten system's closure ships in the store
      # too; activation then keeps it as a GC root (see deviceModules).
      baseToplevel =
        (nixosSystem.extendModules {
          modules = [{ system.replaceDependencies.replacements = lib.mkForce [ ]; }];
        }).config.system.build.toplevel;

      diskImage = nixmo.lib.mkDiskImage {
        inherit pkgs lib;
        config = nixosSystem.config;
        extraRootPaths = lib.optional
          (nixosSystem.config.system.replaceDependencies.replacements != [ ])
          baseToplevel;
        # The first boot entry, written by the build host's nixmo-loader with
        # the arguments the device itself uses on every switch.
        loaderInstall = if usesLoader cfg then
          "${loaderFlake.packages.${buildSystem}.default}/bin/nixmo-loader install ${nixosSystem.config.boot.loader.nixmo-kexec.installArgs}"
        else null;
      };

      system-image = nixmo.lib.mkSparseImage { inherit pkgs lib; } {
        image = diskImage;
        name = "userdata";
      };

    in
    {
      inherit uboot-bootimg system-image boot-image;
      ${if usesLoader cfg then "loader-bootimg" else null} = loader-bootimg;

      # Flash with `fastboot flash boot boot.img` and
      # `fastboot flash userdata userdata.img`.
      bundle = pkgs.symlinkJoin {
        name = "mobile-bundle";
        paths = [ boot-image system-image ];
      };

      default = if buildSystem == system then system-image else boot-image;
    }
  );

  nixosConfigurations = let
    buildSystem = canonicalBuildSystem;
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
