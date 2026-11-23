# NixMo

**Universal NixOS for Mobile Devices**

A Nix-based build system for running NixOS on Android phones using U-Boot as the bootloader.

## Overview

NixMo provides a minimal, modular framework for building bootable images for Android devices. Device-specific configurations are maintained in separate flakes that provide:

- Kernel source and configuration
- U-Boot source and configuration
- Device tree information
- Boot image parameters (offsets, pagesize, etc.)
- Standard NixOS `configuration.nix`

This repository contains the core build tools and library functions. Device support is implemented via external flakes that use this core library.

## Goals

1. **Build U-Boot bootimg** - Create Android boot images using U-Boot as the bootloader, with device-specific offsets and parameters
2. **Build NixOS system image** - Use standard NixOS builder with device-specific kernel and configuration
3. **Provide sparse image output** - Convert raw images to Android sparse format for flashing
4. **Overlay support** - Provide additional packages and kernel modules not yet upstreamed to nixpkgs

## Project Structure

```
NixMo/
├── flake.nix               # Main flake exposing library functions
├── lib/                    # Core library functions
│   ├── mkMobileDevice.nix  # Device image combiner (entry point for device flakes)
│   ├── mkMobileKernel.nix  # Kernel builder
│   ├── mkMobileFirmware.nix# Device firmware packaging
│   ├── mkUbootBootimg.nix  # U-Boot bootimg builder
│   ├── mkDiskImage.nix     # Raw ext4 rootfs builder (activates at build time)
│   ├── mkSparseImage.nix   # Android sparse image creator
│   ├── mkAlsaUcm.nix       # ALSA UCM2 packaging
│   ├── mkAlsaUcmConf.nix
│   └── README.md           # Library documentation
├── modules/                # Reusable NixOS modules
│   ├── mobile-defaults.nix # Universal mobile defaults (bootloader, initrd, fs)
│   ├── usb-gadget.nix      # Composite USB gadget (ACM console, ECM, RNDIS…)
│   └── phosh.nix           # Phosh phone shell via greetd
├── overlays/               # Nixpkgs overlays
└── templates/              # `nix flake init` template for new devices
```

Device support lives in separate flakes built from the `templates/default`
template. A reference device flake for the Nothing Phone (1) (Spacewar) will
be published separately.

## Quick Start

### Using the Library

Device flakes use NixMo library functions to build images:

```nix
{
  inputs.nixmo.url = "github:NixMoOrg/NixMo";

  outputs = { self, nixpkgs, nixmo }:
    let
      pkgs = nixpkgs.legacyPackages.aarch64-linux;
    in {
      packages.aarch64-linux.uboot = nixmo.lib.mkUbootBootimg {
        inherit pkgs;
        src = ./u-boot-source;
        version = "2024.10";
        config = [ "qcom_defconfig" ];
        deviceTree = "qcom/sm7325-nothing-spacewar";
        bootimg = {
          headerVersion = 2;
          pagesize = 4096;
          base = "0x00000000";
          kernel_offset = "0x00008000";
          ramdisk_offset = "0x01000000";
          tags_offset = "0x00000100";
        };
      };
    };
}
```

### Building a Device

Run these from a device flake (e.g. one created from the template):

```bash
# Cross-compile from an x86_64 build host (recommended: everything but the
# activation helpers is compiled natively for the build machine)
nix build .#packages.x86_64-linux.uboot-bootimg
nix build .#packages.x86_64-linux.system-image
nix build .#packages.x86_64-linux.bundle     # both, in one result

# Result will be in ./result/
ls -la result/
```

`packages.aarch64-linux.*` builds the same outputs natively on an aarch64 host.
Note that `nixosConfigurations.<device>` is a *native aarch64* system: building
it on x86_64 emulates the whole build. Use the `packages.x86_64-linux.*` outputs
for cross-compilation, or pass `buildSystem = "x86_64-linux"` to
`mkMobileDevice` if you want a cross-compiled `nixosConfigurations` entry.

### Flashing

```bash
# Enter fastboot mode on device
adb reboot bootloader

# Flash U-Boot to the boot partition
fastboot flash boot ./result/u-boot.img

# Flash the NixOS rootfs to the userdata partition
fastboot flash userdata ./result/userdata.img

# Reboot
fastboot reboot
```

> **Environment reset:** U-Boot stores its environment in a dedicated partition. When you flash a new `u-boot.img`, the saved `bootcmd` may still be the old value (`bootefi bootmgr`). If you see repeated `Loading Boot000N 'scsi N' failed` messages, the environment is stale. Rebuild and re-flash `u-boot.img` (which now uses `bootflow scan -b` first), then drop to the U-Boot shell and run `env default -a; saveenv; reset` to clear it. You can reach the shell from the boot menu by holding **Volume Down** during boot and selecting **Drop to shell**.

## Library Functions

### `mkUbootBootimg`

Builds a U-Boot Android bootimg from source.

**Inputs:**
- `src` - U-Boot source (fetchFromGitHub, fetchurl, or path)
- `config` - List of defconfig fragments (e.g., `["qcom_defconfig"]`)
- `deviceTree` - Device tree name (e.g., `"qcom/sm7325-nothing-spacewar"`)
- `bootimg` - Boot image parameters (offsets, pagesize, etc.)

**Output:** Boot image at `$out/u-boot.img`

See `lib/README.md` for full documentation.

## Device Porting

To port a new device:

1. **Find your SoC** - Identify the SoC (e.g., SM7325 for Nothing Phone 1)
2. **Locate U-Boot support** - Find the appropriate defconfig in U-Boot
3. **Gather parameters** - Get boot image offsets from similar devices or stock images
4. **Create device flake** - Run `nix flake init -t github:NixMoOrg/NixMo`
5. **Build and test** - Iterate until booting

### Finding Boot Parameters

Boot parameters are device-specific and must be gathered from:

- Similar devices already supported in other projects (mNixOS, postmarketOS, etc.)
- Stock boot.img analysis using `mkbootimg --unpack`
- Device tree source from kernel repositories

Common offsets for Qualcomm devices:
- `kernel_offset`: `0x00008000`
- `ramdisk_offset`: `0x01000000`
- `tags_offset`: `0x00000100`
- `pagesize`: `4096` (most ARM64 devices)

## Dependencies

NixMo uses only standard nixpkgs:

- `android-tools` - For `mkbootimg` (boot image creation)
- Standard cross-compilation toolchain

## References

This project draws inspiration from:

- [mNixOS](https://github.com/mobile-nixos/mobile-nixos) - Mobile NixOS distribution
- [postmarketOS](https://postmarketos.org/) - Linux distribution for phones
- [sc7280-mainline](https://github.com/sc7280-mainline/linux) - Qualcomm SC7280 mainline kernel

## License

LGPL-2.1. See [LICENSE](LICENSE).
