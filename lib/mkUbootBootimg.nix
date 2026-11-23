# lib/mkUbootBootimg.nix
# Build a U-Boot Android bootimg for mobile devices
#
# This function takes U-Boot source from a device-specific flake
# and produces a bootimg that can be flashed to Android devices.
#
# Example usage in device flake:
#   uboot = nixmo.lib.mkUbootBootimg { inherit pkgs lib; } {
#     version = "2024.10";
#     config = [ "qcom_defconfig" "qcom-phone.config" ];
# deviceTree = "qcom/sm7325-nothing-spacewar";
#     bootimg = {
#       headerVersion = 2;
#       pagesize = 4096;
#       base = "0x00000000";
#       kernel_offset = "0x00008000";
#       ramdisk_offset = "0x01000000";
#       second_offset = "0x00000000";
#       tags_offset = "0x00000100";
#       cmdline = "console=ttyMSM0,115200n8";
#     };
#   };
{ pkgs, lib }:
{ version ? "unknown"
, config # List of defconfig fragments (e.g., ["qcom_defconfig" "qcom-phone.config"])
, deviceTree ? null # Device tree name (e.g., "qcom/sm7325-nothing-spacewar.dtb")
, bootimg ? {} # Boot image parameters from device config
, extraPatches ? [] # Additional device-specific U-Boot patches
}:

let
  inherit (pkgs) stdenv;

  # Upstream U-Boot source (hardcoded — all devices share the same mainline tree)
  src = pkgs.fetchFromGitLab {
    domain = "git.u-boot-project.org";
    owner = "u-boot";
    repo = "u-boot";
    rev = "1296a428c67cf103eca482d4a63349661c1b799f";
    hash = "sha256-BDzQ08eXJ32kVF/tskuxd6zpLvtV5F9bEVrmW/PC1C4=";
  };

  # Boot image parameters with defaults
  headerVersion = bootimg.headerVersion or 2;
  pagesize = bootimg.pagesize or 4096;
  base = bootimg.base or "0x00000000";
  kernelOffset = bootimg.kernel_offset or "0x00008000";
  ramdiskOffset = bootimg.ramdisk_offset or "0x01000000";
  secondOffset = bootimg.second_offset or "0x00000000";
  tagsOffset = bootimg.tags_offset or "0x00000100";
  cmdline = bootimg.cmdline or "";
  cmdlineExtra = bootimg.cmdlineExtra or "";

  # Combine cmdlines if both provided
  fullCmdline = if cmdline != "" && cmdlineExtra != ""
    then "${cmdline} ${cmdlineExtra}"
    else if cmdline != ""
    then cmdline
    else cmdlineExtra;

  # Config string for make; always append our env-override fragment last
  configArg = lib.concatStringsSep " " (config ++ [ "nixmo-env.config" ]);

in stdenv.mkDerivation {
  pname = "u-boot-bootimg";
  inherit version src;

  depsBuildBuild = [
    pkgs.buildPackages.stdenv.cc
    pkgs.buildPackages.android-tools
    pkgs.buildPackages.bison
    pkgs.buildPackages.flex
    pkgs.buildPackages.tinyxxd
    pkgs.buildPackages.openssl
    pkgs.buildPackages.gnutls
    pkgs.buildPackages.coreutils
  ];

  patches = [
    ./001-regulator-mode-mismatch.patch
    ./002-host-regulator-support.patch
  ] ++ extraPatches;

  postPatch = ''
    # Patch shebangs in scripts that use /usr/bin/env
    patchShebangs scripts/
    patchShebangs tools/

    # Install the NixMo Qualcomm phone environment as a separate file
    # and a config fragment that selects it instead of upstream's env.
    mkdir -p board/qualcomm configs
    cp ${./qcom-phone-nixmo.env} board/qualcomm/qcom-phone-nixmo.env
    cp ${./nixmo-env.config} configs/nixmo-env.config
  '';

  makeFlags = [
    "CROSS_COMPILE=${pkgs.stdenv.cc.targetPrefix}"
    "O=build"
  ];

  configurePhase = ''
    runHook preConfigure

    # Apply defconfig(s)
    make ''${makeFlags[@]} ${configArg}

    runHook postConfigure
  '';

  buildPhase = ''
    runHook preBuild

    ${lib.optionalString (deviceTree != null) ''
      export DEVICE_TREE=${deviceTree}
    ''}

    make ''${makeFlags[@]} -j$NIX_BUILD_CORES \
      ${lib.optionalString (deviceTree != null) "DEVICE_TREE=${deviceTree}"}

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p $out

    # U-Boot binary without device tree
    local UBOOT_BIN="build/u-boot-nodtb.bin"
    local UBOOT_DTB="build/dts/upstream/src/arm64/${deviceTree}.dtb"

    # Check files exist
    if [ ! -f "$UBOOT_BIN" ]; then
      echo "Error: u-boot-nodtb.bin not found at $UBOOT_BIN"
      ls -la build/
      exit 1
    fi

    if [ ! -f "$UBOOT_DTB" ]; then
      echo "Error: Device tree not found at $UBOOT_DTB"
      echo "Available DTBs:"
      find build/dts -name "*.dtb" 2>/dev/null || echo "No DTBs found"
      exit 1
    fi

    # Create bootimg using mkbootimg (build-host tool)
    ${pkgs.buildPackages.android-tools}/bin/mkbootimg \
      --kernel "$UBOOT_BIN" \
      --dtb "$UBOOT_DTB" \
      --base ${base} \
      --kernel_offset ${kernelOffset} \
      --ramdisk_offset ${ramdiskOffset} \
      --second_offset ${secondOffset} \
      --tags_offset ${tagsOffset} \
      --pagesize ${toString pagesize} \
      --header_version ${toString headerVersion} \
      ${lib.optionalString (fullCmdline != "") "--cmdline \"${fullCmdline}\""} \
      -o $out/u-boot.img

    echo "Created bootimg: $out/u-boot.img"

    # Also copy individual components for debugging
    cp "$UBOOT_BIN" $out/
    cp "$UBOOT_DTB" $out/

    runHook postInstall
  '';

  meta = with lib; {
    description = "U-Boot Android bootimg for mobile devices";
    license = licenses.gpl2;
    platforms = platforms.linux;
  };
}
