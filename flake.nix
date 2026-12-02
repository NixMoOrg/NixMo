{
  description = "NixMo - Universal NixOS for Mobile Devices";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # The default boot method: a kexec boot loader in the Android `boot`
    # partition (see lib/mkMobileDevice.nix).
    nixmo-loader.url = "github:NixMoOrg/NixMo-Loader";
    nixmo-loader.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, ... }:
    let
      supportedSystems = [ "aarch64-linux" "x86_64-linux" ];
      forAllSystems = fn: nixpkgs.lib.genAttrs supportedSystems (system: fn system);
      pkgsFor = system: import nixpkgs { inherit system; };

      # Cross-compilation helper: returns pkgs configured for target system
      # Automatically detects if cross-compilation is needed (build != target)
      mkPkgsForTarget = buildSystem: targetSystem:
        if buildSystem == targetSystem then
          import nixpkgs { system = buildSystem; }
        else
          import nixpkgs {
            system = buildSystem;
            crossSystem = {
              config =
                if targetSystem == "aarch64-linux" then "aarch64-unknown-linux-gnu"
                else if targetSystem == "x86_64-linux" then "x86_64-unknown-linux-gnu"
                else throw "Unsupported target system: ${targetSystem}";
              system = targetSystem;
            };
          };

    in {
      # Library functions exposed for device-specific flakes
      lib = {
        mkMobileKernel = import ./lib/mkMobileKernel.nix;
        mkUbootBootimg = import ./lib/mkUbootBootimg.nix;
        mkSparseImage = import ./lib/mkSparseImage.nix;
        mkDiskImage = import ./lib/mkDiskImage.nix;
        mkMobileDevice = import ./lib/mkMobileDevice.nix;
        mkMobileFirmware = import ./lib/mkMobileFirmware.nix;
        mkAlsaUcm = import ./lib/mkAlsaUcm.nix;
        mkAlsaUcmConf = import ./lib/mkAlsaUcmConf.nix;

        # Cross-compilation helpers
        inherit mkPkgsForTarget;

        # Convenience: get pkgs for a target, auto-detecting build system from current
        mkPkgs = targetSystem: mkPkgsForTarget (if builtins ? currentSystem then builtins.currentSystem else targetSystem) targetSystem;
      };

      # Nixpkgs overlays for mobile-specific packages
      overlays = {
        default = import ./overlays/default.nix;
      };

      # Reusable NixOS modules
      nixosModules = {
        default = import ./modules/default.nix;
      };

      # Templates for device-specific flakes
      templates = {
        default = {
          path = ./templates/default;
          description = "Default template for mobile device flakes";
        };
      };

      # Export packages for convenience
      # packages = forAllSystems (system:
      #   let
      #     pkgs = pkgsFor system;
      #   in
      #   {
      #     inherit (pkgs) mkbootimg img2simg simg2img;
      #   }
      # );

      # Export formatter
      formatter = forAllSystems (system: (pkgsFor system).nixpkgs-fmt);
    };
}
