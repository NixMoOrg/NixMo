# device.nix
# Device-specific parameters for a NixMo mobile device.
{ pkgs, lib, nixmo, ... }:

{
  # Device metadata
  name = "my-device";
  codename = "my-device";
  manufacturer = "MyManufacturer";
  model = "My Model";

  # Device tree to boot (relative to the kernel's dtbs, without .dtb).
  deviceTree = "qcom/smxxxx-my-device";

  # Boot method. The default, the NixMo loader (github:NixMoOrg/NixMo-Loader),
  # goes in the Android `boot` partition: a small kernel + initramfs showing
  # the generations, which kexecs into the chosen one. Its kernel is the
  # `kernel` below, configured with only what the loader drives: list the
  # SoC's clocks, power domains, storage, PMIC keys, framebuffer clocks and
  # USB controller in a fragment (see NixMo-Spacewar's
  # kernel-config/kconfig.loader for an SM7325 example).
  loader = {
    kernelFragments = [ ./kernel-config/kconfig.loader ];
    # cmdline = "";  # extra loader kernel command line
  };
  # bootMethod = "u-boot";  # to boot through U-Boot and extlinux instead

  # U-Boot build parameters (passed to mkUbootBootimg), for bootMethod = "u-boot"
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
