# modules/hexagonrpc.nix
# Qualcomm FastRPC / Hexagon DSP userspace daemon.
#
# The ADSP core on these SoCs hosts services (notably the sensor stack --
# accelerometer/orientation) that mainline has no dedicated kernel driver
# for. The kernel side just exposes /dev/fastrpc-* character devices
# (CONFIG_QCOM_FASTRPC); hexagonrpcd is the userspace daemon that answers
# FastRPC requests over those nodes using the DSP-side shared object
# firmware.
#
# Ported from kurtmorris/mobile-nixos-spacewar's
# modules/quirks/qualcomm/hexagonrpc.nix, adapted to NixMo's module
# namespace and the firmware outputs mkMobileFirmware already produces.
#
# Usage in a device.nix:
#
#   nixosModule = { config, pkgs, lib, ... }: {
#     imports = [ ../../modules/hexagonrpc.nix ];
#     nixmo.hexagonrpc = {
#       enable = true;
#       hexagonFirmware = firmware.hexagon;   # mkMobileFirmware's `hexagon` output
#     };
#   };
#
{ config, lib, pkgs, ... }:

let
  cfg = config.nixmo.hexagonrpc;

  hexagonrpcdService = name: args: {
    description = "Hexagonrpcd ${name}";
    wantedBy = [ "multi-user.target" ];
    before = [ "suspend.target" ];
    conflicts = [ "suspend.target" ];
    after = [ "network.target" ];

    unitConfig.ConditionPathExists = args.device;

    serviceConfig = {
      ExecStart = "${pkgs.writeShellScript "start-hexagonrpcd-${name}" ''
        exec ${lib.getExe' pkgs.hexagonrpc "hexagonrpcd"} \
          -f ${args.device} \
          -d ${args.dsp} \
          ${lib.optionalString args.pd "-s"} \
          -R "${cfg.hexagonFirmware}/share/hexagon/"
      ''}";
      Restart = "always";
      RestartSec = 3;
      User = "fastrpc";
      Group = "fastrpc";
    };
  };
in
{
  options.nixmo.hexagonrpc = {
    enable = lib.mkEnableOption "Qualcomm FastRPC/Hexagon DSP daemon (hexagonrpcd), needed for ADSP-hosted sensors";

    hexagonFirmware = lib.mkOption {
      type = lib.types.package;
      description = ''
        DSP-side shared object firmware tree (mkMobileFirmware's `hexagon`
        output, i.e. its `share/hexagon` layout). Passed to hexagonrpcd's
        -R flag.
      '';
    };

    enablePersist = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Mount the Android `persist` partition read-only and copy its
        `sensors` calibration data into a writable tmpfs at boot. Disable
        if the device has no `persist` partition by that partlabel.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    users.users.fastrpc = {
      isSystemUser = true;
      group = "fastrpc";
    };
    users.groups.fastrpc = { };

    services.udev.extraRules = ''
      SUBSYSTEM=="misc", KERNEL=="fastrpc-*", OWNER="fastrpc", GROUP="fastrpc", MODE="0600"
    '';

    systemd.services = {
      hexagonrpcd-adsp-rootpd = hexagonrpcdService "ADSP RootPD" {
        device = "/dev/fastrpc-adsp";
        dsp = "adsp";
        pd = false;
      };
      hexagonrpcd-adsp-sensorpd = hexagonrpcdService "ADSP SensorPD" {
        device = "/dev/fastrpc-adsp";
        dsp = "adsp";
        pd = true;
      };
      hexagonrpcd-sdsp = hexagonrpcdService "SDSP" {
        device = "/dev/fastrpc-sdsp";
        dsp = "sdsp";
        pd = true;
      };
    } // lib.optionalAttrs cfg.enablePersist {
      populate-persist-tmpfs = {
        description = "Populate writable /mnt/vendor/persist tmpfs from persist-ro";
        after = [
          "mnt-vendor-persist\\x2dro.mount"
          "mnt-vendor-persist.mount"
        ];
        wantedBy = [ "multi-user.target" ];

        unitConfig.ConditionPathExists = "/dev/disk/by-partlabel/persist";

        serviceConfig = {
          Type = "oneshot";
          ExecStart = pkgs.writeShellScript "populate-persist" ''
            set -e
            if [ -d /mnt/vendor/persist-ro/sensors ]; then
              cp -a /mnt/vendor/persist-ro/* /mnt/vendor/persist/
              chown -R fastrpc:fastrpc /mnt/vendor/persist/sensors || true
            fi
          '';
        };
      };
    };

    fileSystems = lib.mkIf cfg.enablePersist {
      "/mnt/vendor/persist-ro" = {
        device = "/dev/disk/by-partlabel/persist";
        fsType = "ext4";
        options = [
          "ro"
          "nosuid"
          "nodev"
        ];
      };

      "/mnt/vendor/persist" = {
        fsType = "tmpfs";
        options = [
          "nosuid"
          "nodev"
          "mode=0755"
        ];
      };
    };
  };
}
