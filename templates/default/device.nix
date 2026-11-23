# device.nix
# Device-specific parameters for a NixMo mobile device.
{ pkgs, lib, nixmo, ... }:

{
  # Device metadata
  name = "my-device";
  codename = "my-device";
  manufacturer = "MyManufacturer";
  model = "My Model";

  # U-Boot build parameters (passed to mkUbootBootimg)
  uboot = {
    config = [ "qcom_defconfig" "qcom-phone.config" ];
    deviceTree = "qcom/smxxxx-my-device";
    extraPatches = [];
  };

  # Android boot image parameters
  bootimg = {
    headerVersion = 2;
    pagesize = 4096;
    base = "0x00000000";
    kernel_offset = "0x00008000";
    ramdisk_offset = "0x01000000";
    second_offset = "0x00000000";
    tags_offset = "0x00000100";
  };

  # Optional: device-specific kernel source and configuration
  # kernel = {
  #   version = "6.16.0";
  #   src = pkgs.fetchFromGitHub { ... };
  #   config = "defconfig";
  #   fragments = [];
  #   patches = [];
  # };

  # Optional: device-specific firmware (see examples/nothing-spacewar/firmware/)
  # firmware = nixmo.lib.mkMobileFirmware { inherit pkgs; } {
  #   src = pkgs.fetchFromGitHub { ... };
  #   name = "my-device-firmware";
  #   path = "lib/firmware";
  # };

  # Optional: device-specific ALSA UCM configuration source
  # (see examples/nothing-spacewar/device.nix)
  # alsa = {
  #   src = pkgs.fetchFromGitHub {
  #     owner = "sc7280-mainline";
  #     repo = "alsa-ucm-conf";
  #     rev = "...";
  #     hash = "...";
  #   };
  # };

  # Optional: stage-1 initrd kernel modules
  # `modules` are made available; `forceLoadModules` are also loaded unconditionally.
  # stage1 = {
  #   kernel = {
  #     modules = [ "fsa4480" "msm" ];
  #     forceLoadModules = [];
  #   };
  # };

  # Device-specific NixOS module (firmware, modules, etc.)
  nixosModule = { config, pkgs, lib, ... }: {
    # Add hardware-specific settings here.
  };
}
