# modules/default.nix
# Combined NixMo shared modules imported automatically by all device flakes.
#
# Device-specific flakes do not need to import these individually; mkMobileDevice
# adds this module to every NixOS system it builds.

{ config, pkgs, lib, ... }:

{
  imports = [
    ./mobile-defaults.nix
    ./usb-gadget.nix
    ./phosh.nix
    ./hexagonrpc.nix
    ./qualcomm-modem.nix
    ./modem-time.nix
    ./android-ab-boot.nix
  ];
}
