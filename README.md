# NixMo

**Universal NixOS for Mobile Devices**

A Nix-based build system for running NixOS on Android phones. Phones boot
through the [NixMo loader](https://github.com/NixMoOrg/NixMo-Loader): a small
kernel and initramfs in the Android `boot` partition that offers the NixOS
generations in an ABL-style menu and kexecs into the chosen one. U-Boot is
still available as an alternative boot method.

## How a phone boots

```
ABL (the phone's bootloader)
 └─▶ boot partition: NixMo loader kernel + initramfs
      ├─ started by a charger? ─▶ charging screen (hold power to continue)
      ├─ menu of NixOS generations (systemd-boot entries in /boot/loader)
      │    Volume keys select, power boots, countdown to the default
      └─▶ kexec ─▶ the generation's kernel, initrd and device tree ─▶ NixOS
```

- **Generations**: every `nixos-rebuild switch`/`boot`, on the phone or in a
  freshly built image, writes systemd-boot-format entries
  (`/boot/loader/entries`, kernels in `/boot/EFI/nixos`). The loader reads
  them, so older generations stay one menu entry away.
- **Charging**: when ABL starts the phone because a charger was plugged in,
  the loader shows the battery level, charger power (`8.5W 8.8V 0.9A`),
  "Fast Charging" with USB-PD, and powers off again when the charger is
  removed.
- **Recovery**: the menu has "Restart bootloader"; ABL's own fastboot (hold
  Volume Down at power-on) can always reflash `boot`.

See the [NixMo-Loader README](https://github.com/NixMoOrg/NixMo-Loader) for
how the loader works.

## Overview

NixMo provides a minimal, modular framework for building bootable images for
Android devices. Device-specific configurations are maintained in separate
flakes that provide:

- Kernel source, configuration and patches
- A loader kernel config fragment: what the loader drives on the SoC
  (or a U-Boot configuration, with `bootMethod = "u-boot"`)
- The device tree name
- Boot image parameters (offsets, pagesize, etc.)
- Firmware, ALSA UCM and a device NixOS module
- A standard NixOS `configuration.nix`

This repository contains the core build tools and library functions. Device
support is implemented via external flakes that use this core library.

## Goals

1. **Build the boot image** - The NixMo loader's boot image (or U-Boot's), with
   device-specific offsets and parameters
2. **Build the NixOS system image** - A standard NixOS system with the device's
   kernel and configuration, including its first boot entry
3. **Provide sparse image output** - Convert raw images to Android sparse
   format for flashing
4. **Keep the device updatable on the device** - `nixos-rebuild` works on the
   phone without rebuilding the cross-compiled kernel
5. **Overlay support** - Provide additional packages and kernel modules not yet
   upstreamed to nixpkgs

## Project Structure

```
NixMo/
├── flake.nix               # Main flake (inputs: nixpkgs, nixmo-loader)
├── lib/                    # Core library functions
│   ├── mkMobileDevice.nix  # Device image combiner (entry point for device flakes)
│   ├── mkMobileKernel.nix  # Kernel builder
│   ├── mkMobileFirmware.nix# Device firmware packaging
│   ├── mkUbootBootimg.nix  # U-Boot bootimg builder (bootMethod = "u-boot")
│   ├── mkDiskImage.nix     # Raw ext4 rootfs builder (activates at build time)
│   ├── mkSparseImage.nix   # Android sparse image creator
│   ├── mkAlsaUcm.nix       # ALSA UCM2 packaging
│   ├── mkAlsaUcmConf.nix
│   └── README.md           # Library documentation
├── modules/                # Reusable NixOS modules
│   ├── mobile-defaults.nix # Universal mobile defaults (initrd, fs, ...)
│   ├── usb-gadget.nix      # Composite USB gadget (ACM console, ECM, RNDIS…)
│   └── phosh.nix           # Phosh phone shell via greetd
├── overlays/               # Nixpkgs overlays
└── templates/              # `nix flake init` template for new devices
```

The loader itself (its kernel builder, boot image builder and NixOS module)
comes from the `nixmo-loader` flake input.

Device support lives in separate flakes built from the `templates/default`
template. A reference device flake for the Nothing Phone (1) (Spacewar) will
be published separately.

## Quick Start

### A device flake

```nix
# flake.nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixmo.url = "github:NixMoOrg/NixMo";
  };

  outputs = { self, nixpkgs, nixmo }:
    let
      eval = nixmo.lib.mkMobileDevice { inherit self nixpkgs nixmo; } {
        device = import ./device.nix;
        configuration = ./configuration.nix;
      };
    in {
      inherit (eval) packages nixosConfigurations;
    };
}
```

```nix
# device.nix (excerpt)
{ pkgs, lib, nixmo, ... }:
{
  name = "my-device";
  deviceTree = "qcom/sm7325-nothing-spacewar";   # without .dtb

  kernel = {
    version = "7.2.9";
    src = pkgs.fetchFromGitHub { /* ... */ };
    config = "defconfig";
    fragments = [ ./kernel-config/kconfig.device ];
    patches = [ ];
  };

  # The loader's kernel is the kernel above, configured with only this:
  loader.kernelFragments = [ ./kernel-config/kconfig.loader ];

  bootimg = {
    headerVersion = 2;
    pagesize = 4096;
    base = "0x00000000";
    kernel_offset = "0x00008000";
    ramdisk_offset = "0x01000000";
    second_offset = "0x00000000";
    tags_offset = "0x00000100";
  };

  nixosModule = { ... }: { };
}
```

`nix flake init -t github:NixMoOrg/NixMo` creates a device flake with these
files and a commented loader fragment to start from.

### Building a Device

Run these from a device flake:

```bash
# Cross-compile from an x86_64 build host (recommended: everything but the
# activation helpers is compiled natively for the build machine)
nix build .#packages.x86_64-linux.bundle        # boot.img + userdata.img
nix build .#packages.x86_64-linux.boot-image    # boot.img only
nix build .#packages.x86_64-linux.system-image  # userdata.img only

ls -la result/
```

`packages.aarch64-linux.*` builds the same outputs natively on an aarch64 host.

`nixosConfigurations.<device>` follows the image the phone is running: each
image records its build platform in `/etc/nixos/nixmo-build-system`, so
`nixos-rebuild` on the phone arrives at the same (cross-compiled) kernel
instead of compiling one. Evaluated from a checkout, without that file, it is
a native aarch64 system. Pass `buildSystem` to `mkMobileDevice` to choose
explicitly.

### Flashing

```bash
# Enter fastboot mode (or hold Volume Down at power-on)
adb reboot bootloader

# The NixMo loader to the boot partition
fastboot flash boot ./result/boot.img

# The NixOS system to the userdata partition (erases it)
fastboot flash userdata ./result/userdata.img

fastboot reboot
```

The phone boots into the loader, which counts down
(`boot.loader.timeout`, 5 s by default) and boots the image's generation.

### Updating on the phone

```bash
sudo nixos-rebuild switch    # /etc/nixos holds the device flake
```

Each switch adds a generation and rewrites the loader's entries; pick an
older one in the loader's menu if a new one doesn't boot.

## Boot methods

| `bootMethod` in device.nix | `boot.img` | Generations from | Needs |
|---|---|---|---|
| `"nixmo-loader"` (default) | the NixMo loader | systemd-boot entries | `loader.kernelFragments`, `kernel`, `deviceTree` |
| `"u-boot"` | U-Boot | `/boot/extlinux/extlinux.conf` | `uboot` |

With U-Boot, flash `result/boot.img` the same way (it is `u-boot.img`).

> **U-Boot environment reset:** U-Boot stores its environment on the userdata
> partition. After flashing a new U-Boot, the saved `bootcmd` may still be the
> old value. If you see repeated `Loading Boot000N 'scsi N' failed` messages,
> drop to the U-Boot shell (hold **Volume Down** during boot, then **Drop to
> shell**) and run `env default -a; saveenv; reset`.

## Library Functions

### `mkMobileDevice`

The entry point for device flakes: builds the NixOS configuration, the
boot image (loader or U-Boot), the system image with its first boot entry,
and the flashing bundle. Outputs `boot-image`, `system-image`, `bundle`,
`loader-bootimg`, `uboot-bootimg` and `nixosConfigurations.<device>`.

### `mkMobileKernel`, `mkUbootBootimg`, `mkDiskImage`, `mkSparseImage`, ...

The building blocks `mkMobileDevice` uses. The loader's own kernel and boot
image builders are `nixmo-loader.lib.mkLoaderKernel` and
`nixmo-loader.lib.mkLoaderBootimg`.

See `lib/README.md` for full documentation.

## Device Porting

To port a new device:

1. **Find your SoC** - Identify the SoC (e.g., SM7325 for Nothing Phone 1)
2. **Kernel** - Find or build a mainline-based kernel for it, with a device tree
3. **Loader fragment** - List what the loader has to drive on that SoC
   (clocks and power domains, storage, PMIC keys, the bootloader
   framebuffer's clocks, the USB controller); the build fails if anything
   requested doesn't survive Kconfig. NixMo-Spacewar's
   `kernel-config/kconfig.loader` is a complete SM7325 example.
4. **Gather parameters** - Boot image offsets from similar devices or stock images
5. **Create device flake** - Run `nix flake init -t github:NixMoOrg/NixMo`
6. **Build and test** - `nix build .#bundle`, flash, iterate. The loader has a
   USB serial console on the usual ttyACM (log, screen, and key presses as
   commands), and logs to pstore, so most failures can be seen without
   watching the screen.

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

- [nixpkgs](https://github.com/NixOS/nixpkgs), with `android-tools` for
  `mkbootimg` and the standard cross-compilation toolchain
- [NixMo-Loader](https://github.com/NixMoOrg/NixMo-Loader), for the default
  boot method

## References

This project draws inspiration from:

- [mNixOS](https://github.com/mobile-nixos/mobile-nixos) - Mobile NixOS distribution
- [postmarketOS](https://postmarketos.org/) - Linux distribution for phones
- [sc7280-mainline](https://github.com/sc7280-mainline/linux) - Qualcomm SC7280 mainline kernel

## License

LGPL-2.1. See [LICENSE](LICENSE).
