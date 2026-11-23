# lib/mkMobileFirmware.nix
# Package device-specific firmware files for the kernel and for userspace
# Qualcomm Hexagon helpers.
#
# Usage:
#   nixmo.lib.mkMobileFirmware { inherit pkgs; } {
#     src = pkgs.fetchFromGitHub { ... };   # firmware source tree
#     name = "nothing-spacewar-firmware";
#     path = "lib/firmware";                  # kernel firmware subpath
#     hexagonPath = "usr/share/qcom/...";     # optional userspace hexagon firmware
#
#     # Optional initrd firmware selection.
#     # If set, an `initrd` package is built and `initrdPaths` is auto-generated
#     # from its contents so NixOS copies those files into the standard initrd.
#     initrd = {
#       exclude = [ "modem.mbn" ];            # paths/globs to drop from device firmware
#       extraPaths = [                          # paths/dirs to copy from pkgs.linux-firmware
#         "qcom/a660_sqe.fw"
#         "qcom/a660_gmu.bin"
#         "ath11k"
#         "qca"
#       ];
#     };
#
#     # Optional runtime-only firmware files to copy from pkgs.linux-firmware.
#     # These are overlaid on top of the device-specific kernel firmware tree.
#     # Use this for generic firmware (e.g. Adreno A660 core files) that is not
#     # device-specific and is maintained in upstream linux-firmware rather
#     # than a per-device repository.
#     extraLinuxFirmwarePaths = [
#       "qcom/a660_sqe.fw"
#       "qcom/a660_gmu.bin"
#     ];
#   }
#
# Output:
#   {
#     kernel      = <derivation at $out/lib/firmware>;
#     hexagon     = <derivation at $out/share/hexagon> or null;
#     initrd      = <filtered derivation at $out/lib/firmware> or null;
#     initrdPaths = list of firmware paths to force into the initrd;
#   }
{ pkgs }:
{ src
, name ? "mobile-firmware"
, path ? "lib/firmware"
, hexagonPath ? null
, hexagonName ? "${name}-hexagon"
, initrdPaths ? null
, initrd ? null
, extraLinuxFirmwarePaths ? [ ]
}:

let
  inherit (pkgs) lib;
  hasKernelFirmware = path != null;
  hasHexagonFirmware = hexagonPath != null;
  hasInitrdConfig = initrd != null;
  hasExtraLinuxFirmware = extraLinuxFirmwarePaths != [ ];

  # Helper to copy a path (file or directory) from pkgs.linux-firmware into
  # a destination tree. Missing paths are warned about but not fatal, so
  # device configs remain valid across linux-firmware updates.
  copyLinuxFirmwarePath = dstRoot: rel: ''
    srcPath="${pkgs.linux-firmware}/lib/firmware/${rel}"
    dstPath="${dstRoot}/${rel}"
    if [ -d "$srcPath" ]; then
      mkdir -p "$(dirname "$dstPath")"
      cp -r "$srcPath" "$dstPath"
    elif [ -f "$srcPath" ]; then
      mkdir -p "$(dirname "$dstPath")"
      cp -f "$srcPath" "$dstPath"
    else
      echo "warning: firmware path not found in linux-firmware: ${rel}" >&2
    fi
  '';

  # Default initrd configuration mirrors the mobile-nixos-spacewar
  # initrd-firmware approach: keep device firmware except the huge modem blob,
  # and pull selected linux-firmware trees that may be needed before stage-2.
  initrdCfg = {
    exclude = [ ];
    extraPaths = [ ];
  } // (if initrd != null then initrd else { });

  initrdFirmwarePackage =
    if hasKernelFirmware && hasInitrdConfig then
      pkgs.buildPackages.runCommand "${name}-initrd" {
        inherit src;
        linuxFirmware = pkgs.linux-firmware;
        nativeBuildInputs = [ pkgs.buildPackages.findutils ];
        meta.license = lib.licenses.unfreeRedistributableFirmware;
      } ''
        mkdir -p "$out/lib/firmware"

        # Start from the device firmware tree.
        cp -r "${src}/${path}"/* "$out/lib/firmware/"
        chmod -R u+w "$out"

        # Drop explicitly excluded paths (basenames, e.g. "modem.mbn").
        for pattern in ${lib.escapeShellArgs initrdCfg.exclude}; do
          find "$out/lib/firmware" -type f -name "$pattern" -delete
        done

        # Add selected files/directories from linux-firmware.
        for rel in ${lib.escapeShellArgs initrdCfg.extraPaths}; do
          srcPath="$linuxFirmware/lib/firmware/$rel"
          dstPath="$out/lib/firmware/$rel"
          if [ -d "$srcPath" ]; then
            mkdir -p "$(dirname "$dstPath")"
            cp -r "$srcPath" "$dstPath"
          elif [ -f "$srcPath" ]; then
            mkdir -p "$(dirname "$dstPath")"
            cp "$srcPath" "$dstPath"
          else
            echo "warning: initrd firmware path not found in linux-firmware: $rel" >&2
          fi
        done

        chmod -R u+w "$out"
      ''
    else null;

  # Runtime kernel firmware package. Device-specific files are copied first;
  # then any declared extraLinuxFirmwarePaths are overlaid from pkgs.linux-firmware.
  kernelFirmwarePackage =
    if hasKernelFirmware then
      pkgs.buildPackages.runCommand "${name}-kernel" {
        inherit src;
        nativeBuildInputs = [ pkgs.buildPackages.findutils ];
        meta.license = lib.licenses.unfreeRedistributableFirmware;
      } ''
        mkdir -p "$out/lib/firmware"

        # Start from the device firmware tree.
        cp -r "${src}/${path}"/* "$out/lib/firmware/"
        chmod -R u+w "$out"

        # Overlay generic firmware from pkgs.linux-firmware.
        ${lib.concatMapStringsSep "\n" (copyLinuxFirmwarePath "$out/lib/firmware") extraLinuxFirmwarePaths}

        chmod -R u+w "$out"
      ''
    else null;

  # Auto-generated initrd path list is intentionally no longer provided by
  # default.  Enumerating the contents of the filtered initrd package at
  # evaluation time required import-from-derivation, which broke native
  # aarch64 evaluation.  Callers can still copy the whole firmware tree into
  # the initrd with boot.initrd.extraFiles.  A manually-provided initrdPaths
  # list is still honoured when passed explicitly.
in
{
  kernel = kernelFirmwarePackage;

  hexagon =
    if hasHexagonFirmware then
      pkgs.buildPackages.runCommand hexagonName {
        inherit src;
        meta.license = lib.licenses.unfreeRedistributableFirmware;
      } ''
        mkdir -p "$out/share/hexagon"
        cp -r "${src}/${hexagonPath}"/* "$out/share/hexagon/"
        chmod -R u+w "$out"
      ''
    else null;

  initrd = initrdFirmwarePackage;

  inherit initrdPaths;
}
