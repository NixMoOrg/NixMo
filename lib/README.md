NixMo/lib/README.md
```

```markdown
# NixMo Library Functions

This directory contains Nix functions used by device-specific flakes to build mobile device images.

## Available Functions

### `mkPkgs`

Returns a nixpkgs instance with automatic cross-compilation setup when the build system doesn't match the target.

**File:** Re-exported from flake.nix

**Usage:**
```nix
let
  system = "aarch64-linux";
  pkgs = nixmo.lib.mkPkgs system;
in
  # pkgs now has cross-compilation toolchain if building on x86_64
  nixmo.lib.mkUbootBootimg {
    inherit pkgs;
    # ... other params
  }
```

**Behavior:**
- If `builtins.currentSystem` matches target: returns native nixpkgs (fast)
- If build differs from target: returns cross-compiling nixpkgs with proper toolchain

**Supported Targets:** `aarch64-linux`, `x86_64-linux`

### `mkPkgsForTarget`

Explicitly specify both build and target systems for cross-compilation.

**Usage:**
```nix
pkgs = nixmo.lib.mkPkgsForTarget "x86_64-linux" "aarch64-linux";
```

Useful when building from a specific build platform or in CI.


### `mkUbootBootimg`

Builds a U-Boot Android bootimg that can be flashed to Android devices using fastboot.

**File:** `mkUbootBootimg.nix`

**Usage:**
```nix
nixmo.lib.mkUbootBootimg { inherit pkgs lib; } {
  version = "2024.10";  # U-Boot version string
  config = [ "qcom_defconfig" ];  # List of defconfig fragments to apply
  deviceTree = "qcom/sm7325-nothing-spacewar";  # Device tree name (without .dtb)
  bootimg = {
    headerVersion = 2;      # Boot image header version (1, 2, 3, 4)
    pagesize = 4096;        # Page size for the boot image
    base = "0x00000000";    # Base address
    kernel_offset = "0x00008000";    # Kernel load offset
    ramdisk_offset = "0x01000000";   # Ramdisk load offset
    second_offset = "0x00000000";    # Second bootloader offset
    tags_offset = "0x00000100";      # Tags offset
    cmdlineExtra = "console=ttyMSM0,115200n8";  # Additional kernel cmdline
  };
}
```

Note: This is a curried function. Pass `{ inherit pkgs lib; }` as the first argument, and the configuration as the second argument. U-Boot source is hardcoded in the library (upstream mainline); devices only specify defconfig, device tree, and boot image parameters.

Global patches/files applied to all builds:
- Regulator fixes for Qualcomm UFS/SCSI (upstream-bound)
- A custom `board/qualcomm/qcom-phone-nixmo.env` default environment is installed and selected via the `nixmo-env.config` fragment. It changes `bootcmd` to use `sysboot` to read `/boot/extlinux/extlinux.conf` from the `userdata` partition (`scsi 0:a` because partition numbers are parsed as hex; partition 10 is `:a`) before falling back to the EFI boot manager. The config fragment also enables `saveenv` and stores the U-Boot environment as `/uboot.env` on that same ext4 partition.

  After upgrading from an older build, reset the saved U-Boot environment so the new `bootcmd` is used:

  ```
  env default -a
  saveenv
  reset
  ```

**Parameters:**

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `pkgs` | attrset | Yes | Nixpkgs instance |
| `lib` | attrset | Yes | Nixpkgs lib |
| `version` | string | No | Version string (default: "unknown") |
| `config` | list of strings | Yes | Defconfig fragments to apply |
| `deviceTree` | string | No | Device tree name (e.g., "qcom/sm7325-nothing-spacewar") |
| `bootimg` | attrset | No | Boot image parameters |
| `extraPatches` | list of paths | No | Additional U-Boot patches on top of global upstream patches |

**Boot Image Parameters (`bootimg`):**

| Parameter | Default | Description |
|-----------|---------|-------------|
| `headerVersion` | 2 | Android boot image header version |
| `pagesize` | 4096 | Page size in bytes |
| `base` | "0x00000000" | Base address for image |
| `kernel_offset` | "0x00008000" | Kernel load offset |
| `ramdisk_offset` | "0x01000000" | Ramdisk load offset |
| `second_offset` | "0x00000000" | Second bootloader offset |
| `tags_offset` | "0x00000100" | ATAGs offset |
| `cmdline` | "" | Kernel command line |
| `cmdlineExtra` | "" | Additional command line parameters |

**Output:**

The derivation produces:
- `$out/u-boot.img` - The final boot image for fastboot flash
- `$out/u-boot-nodtb.bin` - U-Boot binary without device tree
- `$out/*.dtb` - Device tree blob used

**Example:**

See `examples/nothing-spacewar/flake.nix` for a complete device example.

### `mkMobileKernel`

Build a mobile-optimized kernel with device-specific configuration, producing a
`boot.kernelPackages`-compatible set suitable for NixOS.

**File:** `mkMobileKernel.nix`

**Usage:**
```nix
nixmo.lib.mkMobileKernel { inherit pkgs lib nixpkgs; } {
  version = "6.16.0";
  src = pkgs.fetchFromGitHub { ... };
  config = "defconfig";               # String = defconfig target; path = full .config
  fragments = [ ./my-fragment.config ];
  patches = [ ./0001-fix.patch ];
  extraConfig = "CONFIG_FOO=y\n";
  withModules = true;                 # Set to match CONFIG_MODULES in final config
  withRust = false;                   # Set to match CONFIG_RUST in final config
}
```

**Parameters:**

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `pkgs` | attrset | Yes | Nixpkgs instance (target architecture) |
| `lib` | attrset | Yes | Nixpkgs lib |
| `src` | derivation/path | Yes | Kernel source tree |
| `version` | string | Yes | Kernel version string |
| `config` | string or path | No | Defconfig name (e.g. `"defconfig"`) or path to a `.config` file |
| `fragments` | list of paths | No | Kconfig fragments appended after defconfig |
| `patches` | list of paths | No | Patches applied before building |
| `extraConfig` | string | No | Inline Kconfig options appended after fragments |
| `structuredConfig` | attrset | No | Nix-idiomatic kernel config using `lib.kernel` helpers (see below) |
| `nixosCompat` | bool | No | Append required NixOS systemd options and validate them (default: `true`) |
| `withModules` | bool | No | Whether the final config enables `CONFIG_MODULES` (default: `true`) |
| `withRust` | bool | No | Whether the final config enables `CONFIG_RUST` (default: `false`) |

**IFD-free evaluation:**
The generated `.config` is produced by a sandboxed derivation and used as a build input to the kernel derivation.  `mkMobileKernel` does **not** use import-from-derivation to parse the generated config at evaluation time.  Instead it passes a small metadata attrset (`CONFIG_MODULES`, `CONFIG_FW_LOADER`, `CONFIG_RUST`) to `linuxManualConfig` and exposes a `features` passthru so NixOS skips evaluation-time config assertions.  Required NixOS options are still validated at build time by the config-generation derivation when `nixosCompat = true`.

**How `config` works:**
- **String** (e.g. `"defconfig"`, `"qcom_defconfig"`): Runs `make <name>` inside the source tree, then applies fragments/extraConfig and runs `make olddefconfig` to expand.
- **Path** (e.g. `./my.config`): Passed directly as a complete `.config` file. Fragments and `extraConfig` are still appended and expanded.

**`structuredConfig` — Nix-idiomatic kernel options:**
Instead of maintaining separate `.config` fragment files, you can declare options directly in Nix using `lib.kernel` helpers. These overlay on top of the defconfig exactly like fragments:

```nix
structuredConfig = with lib.kernel; {
  # Boolean / tristate options
  IKCONFIG = yes;
  IKCONFIG_PROC = yes;
  STRICT_DEVMEM = no;
  BLK_DEV_NVME = module;

  # Free-form string / integer values
  DEFAULT_HOSTNAME = freeform "my-mobile-device";
  LOG_BUF_SHIFT = freeform "18";
};
```

Supported helpers:
| Helper | Produces |
|--------|----------|
| `lib.kernel.yes` | `CONFIG_NAME=y` |
| `lib.kernel.no` | `# CONFIG_NAME is not set` |
| `lib.kernel.module` | `CONFIG_NAME=m` |
| `lib.kernel.unset` | `# CONFIG_NAME is not set` |
| `lib.kernel.freeform "val"` | `CONFIG_NAME="val"` |
| `lib.kernel.option x` | Marks option as optional (non-fatal if unused) |

Keys may be specified bare (`IKCONFIG`) or with `CONFIG_` prefix (`CONFIG_IKCONFIG`).

**Output:** Returns a `linuxPackages` set compatible with `boot.kernelPackages`.

**Wiring in `mkMobileDevice`:**
If the device attrset contains a `kernel` field, `mkMobileDevice` automatically wires the resulting `linuxPackages` into the NixOS system's `boot.kernelPackages`. No manual configuration needed.

**Example device kernel spec:**
```nix
kernel = {
  version = "6.16.0";
  src = pkgs.fetchFromGitHub {
    owner = "sc7280-mainline";
    repo = "linux";
    rev = "6cfded7852edc676a16fd61eae38ae030ae9b8f6";
    hash = "sha256-FRMPG/DgvgVhe9CT9GUqC2MnOTSZQbq6FzwWjpjaFs8=";
  };
  config = "defconfig";
  fragments = [ ./spacewar.config ];
  patches = [ ./0001-usb-fix.patch ];
  # Optional: Nix-idiomatic config overlay
  # structuredConfig = with lib.kernel; {
  #   IKCONFIG = yes;
  #   IKCONFIG_PROC = yes;
  # };
};
```

### `mkSparseImage`

Convert a raw disk image to Android sparse format using `img2simg`.

**File:** `mkSparseImage.nix`

**Usage:**
```nix
nixmo.lib.mkSparseImage { inherit pkgs lib; } {
  image = rawImage;  # Raw disk image derivation/path
  name = "system";     # Base name for output file (default: "system")
}
```

**Parameters:**

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `pkgs` | attrset | Yes | Nixpkgs instance |
| `lib` | attrset | Yes | Nixpkgs lib |
| `image` | derivation/path | Yes | Raw image to convert |
| `name` | string | No | Output filename base (default: "system") |

**Output:** `$out/${name}.img` — sparse image suitable for `fastboot flash`.

### `mkMobileDevice`

High-level function that combines a `device.nix`, `configuration.nix`, and the
universal mobile defaults into a full set of flake outputs (`nixosConfigurations`
and `packages`).

**File:** `mkMobileDevice.nix`

**Usage:**
```nix
nixmo.lib.mkMobileDevice { inherit nixpkgs nixmo; } {
  device = import ./device.nix;
  configuration = ./configuration.nix;
  system = "aarch64-linux";
}
```

**Parameters (first argument):**

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `nixpkgs` | flake input | Yes | The nixpkgs flake input |
| `nixmo` | flake input | Yes | The NixMo flake input |

**Parameters (second argument):**

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `device` | function/path/attrset | Yes | Device parameters. Functions are called with `{ pkgs, lib, nixmo }`. Must return an attrset containing at least `.bootimg` and `.nixosModule`, and optionally `.name`, `.deviceTree`, `.bootMethod`, `.loader`, `.uboot`, `.kernel`, `.firmware`, `.alsa`, and `.stage1`. `.bootMethod` is `"nixmo-loader"` (the default; needs `.loader.kernelFragments` and `.kernel`) or `"u-boot"` (needs `.uboot`). `.deviceTree` (without `.dtb`; defaults to `.uboot.deviceTree`) becomes `hardware.deviceTree.name`. `.kernel` is wired into `boot.kernelPackages`; `.firmware.kernel` is added to `hardware.firmware`; `.alsa.src` is packaged as the system ALSA UCM2 tree; `.stage1.kernel.modules` are made available in the initrd, and `.stage1.kernel.forceLoadModules` are both made available and force-loaded in stage-1. |
| `configuration` | path/function | Yes | Standard NixOS module (path or function) with user-specific settings |
| `system` | string | No | Target system (default: `"aarch64-linux"`) |

**Outputs:**

- `nixosConfigurations.${device.name}` — Fully-evaluated NixOS system. The kernel can be accessed here as `config.boot.kernelPackages.kernel`.
- `packages.<buildSystem>.boot-image` — `boot.img` for the `boot` partition: the NixMo loader's, or U-Boot's with `bootMethod = "u-boot"`
- `packages.<buildSystem>.loader-bootimg` — The NixMo loader's boot image, kernel, initramfs and DTB (loader devices)
- `packages.<buildSystem>.uboot-bootimg` — U-Boot Android bootimg (all build systems)
- `packages.<buildSystem>.system-image` — Sparse ext4 rootfs image (all build systems; requires aarch64 builder on x86_64 hosts). With the loader it already holds the first systemd-boot entry (written at build time by `nixmo-loader install --root`); with U-Boot an `extlinux.conf`.
- `packages.<buildSystem>.bundle` — `boot.img` and `userdata.img` together (all build systems)
- `packages.<buildSystem>.default` — `system-image` on native build, `boot-image` on cross-build

**Boot method:** with the NixMo loader (the default), the system enables `boot.loader.nixmo-kexec` from NixMo-Loader's NixOS module: every `nixos-rebuild switch`/`boot` writes systemd-boot-format entries (`/boot/loader/entries`, `/boot/EFI/nixos`) that the loader lists and kexecs into, and extlinux is turned off. The loader kernel is built by NixMo-Loader's `lib.mkLoaderKernel` from the device's `kernel` source and patches, configured from allnoconfig + NixMo-Loader's base fragment + `loader.kernelFragments`.

**Cross-build note:** `system-image` uses `mkfs.ext4 -d` to build a raw ext4 image directly in the Nix sandbox (no VM, no user namespaces, no GPT). The image derivation is still a target-architecture (aarch64) derivation, so the build host needs either an aarch64 remote builder or `binfmt_misc` to execute it. The resulting raw image is then converted to Android sparse format with `img2simg`.

> **Kernel output removed:** earlier versions exposed `packages.<buildSystem>.kernel`, but that forced IFD during `nix flake check` and duplicated the kernel derivation that already lives inside `nixosConfigurations`. If you need the kernel derivation, build it from the NixOS configuration: `nix build .#nixosConfigurations.<device>.config.boot.kernelPackages.kernel`.

**Example device flake after refactoring:**
```nix
{
  inputs.nixmo.url = "github:NixMoOrg/NixMo";

  outputs = { self, nixpkgs, nixmo }:
    nixmo.lib.mkMobileDevice { inherit nixpkgs nixmo; } {
      device = import ./device.nix;
      configuration = ./configuration.nix;
    };
}
```

See `examples/nothing-spacewar/` for a complete working example.

### `mkMobileFirmware`

Package device-specific firmware files from a source tree. Produces both a
kernel firmware package (suitable for `hardware.firmware`) and an optional
Qualcomm Hexagon userspace firmware package.

**File:** `mkMobileFirmware.nix`

**Usage:**
```nix
nixmo.lib.mkMobileFirmware { inherit pkgs; } {
  src = pkgs.fetchFromGitHub { ... };
  name = "nothing-spacewar-firmware";
  path = "lib/firmware";                                # kernel firmware subpath
  hexagonPath = "usr/share/qcom/sm7325/nothing/spacewar"; # optional userspace hexagon
}
```

**Parameters:**

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `pkgs` | attrset | Yes | Nixpkgs instance |
| `src` | derivation/path | Yes | Firmware source tree |
| `name` | string | No | Base name for output derivations (default: `"mobile-firmware"`) |
| `path` | string or null | No | Subpath in `src` containing kernel firmware (default: `"lib/firmware"`; set `null` to skip) |
| `hexagonPath` | string or null | No | Subpath in `src` containing Hexagon firmware (default: `null`) |
| `hexagonName` | string | No | Name for the Hexagon derivation (default: `"${name}-hexagon"`) |

**Output:**

```nix
{
  kernel = <derivation with $out/lib/firmware>;
  hexagon = <derivation with $out/share/hexagon> or null;
}
```

The kernel firmware is wired into the NixOS system automatically when the
device attrset contains `firmware.kernel`.

### `mkAlsaUcm`

Merge device-specific ALSA Use Case Manager (UCM) overrides on top of a base
ALSA configuration tree. The base can be the upstream `alsa-ucm-conf` package
or a forked repo packaged with `mkAlsaUcmConf`.

**File:** `mkAlsaUcm.nix`

**Usage:**
```nix
nixmo.lib.mkAlsaUcm { inherit pkgs; } {
  base = pkgs.alsa-ucm-conf;   # optional, defaults to this
  overlays = ./ucm2;             # directory containing ucm2/... tree
  name = "nothing-spacewar-ucm";
}
```

**Parameters:**

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `pkgs` | attrset | Yes | Nixpkgs instance |
| `base` | derivation | No | Base ALSA configuration package (default: `pkgs.alsa-ucm-conf`) |
| `overlays` | path/derivation | Yes | Directory tree of UCM overrides, rooted at `ucm2/` |
| `name` | string | No | Derivation name (default: `"mobile-alsa-ucm"`) |

**Output:** Derivation with merged ALSA tree at `$out/share/alsa`. `mkMobileDevice`
packages a device's `.alsa.src` automatically; use `mkAlsaUcm` only when you need
to layer extra device-specific overrides on top.

### `mkAlsaUcmConf`

Package a forked `alsa-ucm-conf` source tree (for example,
`sc7280-mainline/alsa-ucm-conf`) so it can be used as the base for `mkAlsaUcm`
or directly as the system ALSA configuration.

**File:** `mkAlsaUcmConf.nix`

**Usage:**
```nix
nixmo.lib.mkAlsaUcmConf { inherit pkgs; } {
  src = pkgs.fetchFromGitHub {
    owner = "sc7280-mainline";
    repo = "alsa-ucm-conf";
    rev = "c6fdb24805b75b47a0dc415ba199563b20fad42d";
    hash = "sha256-zsCRqgrzq3V+ICPrpMEthGhJecpGKoM6MD0hZmZqS6Q=";
  };
  name = "sc7280-alsa-ucm";
}
```

**Parameters:**

| Parameter | Type | Required | Description |
|-----------|------|----------|-------------|
| `pkgs` | attrset | Yes | Nixpkgs instance |
| `src` | derivation | Yes | `alsa-ucm-conf` source tree |
| `name` | string | No | Derivation name (default: `"alsa-ucm-conf-mobile"`) |

**Output:** Derivation exposing the source tree at `$out/share/alsa`.

## Device Porting Guide

To port a new device:

1. Write a loader kernel fragment for your SoC (`loader.kernelFragments`): what the NixMo loader needs to drive (clocks and power domains, storage, PMIC keys, the bootloader framebuffer's clocks, USB). Or use U-Boot (`bootMethod = "u-boot"`) with the appropriate U-Boot defconfig
2. Gather boot image parameters (offsets, pagesize) from similar devices or stock boot.img
3. Find or build a device-specific kernel source, config, and fragments
4. Add device-specific firmware under `firmware/` using `nixmo.lib.mkMobileFirmware`
5. Add ALSA UCM configuration: set `alsa.src` in `device.nix` to a device-family `alsa-ucm-conf` repo (e.g. `sc7280-mainline/alsa-ucm-conf`); `mkMobileDevice` packages it automatically. Use `nixmo.lib.mkAlsaUcm` only if you need to merge additional device-specific overrides on top.
6. Create a device flake using the example in `examples/nothing-spacewar/`
7. Build and test:
   - Both images: `nix build .#bundle`
   - Boot image only: `nix build .#boot-image`
   - System image only: `nix build .#system-image`
8. Flash with: `fastboot flash boot result/boot.img` and `fastboot flash userdata result/userdata.img`

## Cross-Compilation

All library functions automatically use the correct cross-compilation toolchain when `pkgs` is obtained via `nixmo.lib.mkPkgs`. The `CROSS_COMPILE` prefix is automatically set in build recipes.

**Device Flake Template:**
```nix
{
  inputs.nixmo.url = "github:NixMoOrg/NixMo";
  
  outputs = { self, nixpkgs, nixmo }:
    let
      system = "aarch64-linux";  # Target architecture
      pkgs = nixmo.lib.mkPkgs system;  # Auto-detects cross need
    in {
      packages.${system}.default = nixmo.lib.mkUbootBootimg {
        inherit pkgs lib;  # Has cross toolchain if needed
        # ...
      };
    };
}
```

## Dependencies

All library functions use standard nixpkgs packages:
- `android-tools` - For `mkbootimg` (boot image creation)
- Standard cross-compilation toolchain for target architecture (via `mkPkgs`)