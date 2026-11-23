{
  description = "NixMo device configuration template";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixmo = {
      url = "github:NixMoOrg/NixMo";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, nixmo }:
    nixmo.lib.mkMobileDevice { inherit self nixpkgs nixmo; } {
      device = import ./device.nix;
      configuration = ./configuration.nix;
    };
}
