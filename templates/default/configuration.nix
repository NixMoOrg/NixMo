# configuration.nix
# Standard NixOS configuration for this device.
{ config, pkgs, lib, ... }:

{
  networking.hostName = "my-device";

  # Harden this before deploying to a real device!
  services.openssh.enable = lib.mkDefault false;

  users.users.root.initialPassword = lib.mkDefault "nixos";

  environment.systemPackages = with pkgs; [
    vim
  ];

  system.stateVersion = "24.11";
}
