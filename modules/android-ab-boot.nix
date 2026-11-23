# modules/android-ab-boot.nix
# Mark the active Android A/B boot slot as successfully booted.
#
# On Qualcomm A/B devices the bootloader (ABL) keeps per-slot state in the
# GPT attribute flags of the boot_a / boot_b partitions. Each boot of a slot
# that is not marked successful costs one "try"; at zero tries the slot is
# marked unbootable and the device refuses to boot until the boot partition
# is reflashed. Android marks the slot successful after every good boot
# (boot_control HAL, markBootSuccessful); this does the same.
#
# Byte 6 of the 64-bit attribute flags (bits 48-55), most significant bit
# first:
#
#   bit 55  unbootable
#   bit 54  successful
#   bits 51-53  tries remaining
#   bit 50  active
#
# References: LineageOS hardware/qcom/bootctrl boot_control.cpp and
# gpt-utils.h; mobile-nixos' boot-control script, which this follows.
#
# mobile-nixos picks the slot from androidboot.slot_suffix on the kernel
# command line. When ABL boots U-Boot (as NixMo does), that parameter
# reaches U-Boot but not Linux, so the active slot is read from the GPT:
# the boot_<slot> partition with the active bit set.
#
# Usage in a device.nix:
#
#   nixosModule = { ... }: {
#     nixmo.androidAbBoot.enable = true;
#   };
#
{ config, lib, pkgs, ... }:

let
  cfg = config.nixmo.androidAbBoot;

  markSuccessful = pkgs.writeShellScript "android-ab-mark-successful" ''
    set -eu
    PATH=${lib.makeBinPath [ pkgs.gptfdisk pkgs.coreutils pkgs.gnugrep pkgs.gnused ]}

    # Prints "<disk> <partition number> <flags byte>" for a partlabel.
    slot_info() {
      dev=$(readlink -f "/dev/disk/by-partlabel/$1") || return 1
      sys=/sys/class/block/$(basename "$dev")
      num=$(cat "$sys/partition")
      disk=/dev/$(basename "$(dirname "$(readlink -f "$sys")")")
      flags=$(sgdisk --info="$num" "$disk" | sed -n 's/^Attribute flags: //p')
      # Byte 6 of the 16 hex digit (big-endian) flags value.
      echo "$disk $num $((16#''${flags:2:2}))"
    }

    active=""
    for slot in ${lib.concatStringsSep " " cfg.slots}; do
      [ -e "/dev/disk/by-partlabel/boot$slot" ] || continue
      read -r disk num byte < <(slot_info "boot$slot")
      echo "boot$slot ($disk partition $num):" \
        "unbootable=$(( (byte >> 7) & 1 )) successful=$(( (byte >> 6) & 1 ))" \
        "tries=$(( (byte >> 3) & 7 )) active=$(( (byte >> 2) & 1 ))"
      if [ $(( (byte >> 2) & 1 )) -eq 1 ]; then
        if [ -n "$active" ]; then
          echo "More than one slot is marked active, not touching the GPT"
          exit 0
        fi
        active="$slot $disk $num $byte"
      fi
    done

    if [ -z "$active" ]; then
      echo "No active A/B boot slot found, nothing to do"
      exit 0
    fi

    read -r slot disk num byte <<< "$active"
    if [ $(( (byte >> 6) & 1 )) -eq 1 ]; then
      echo "Slot $slot is already marked successful"
      exit 0
    fi

    echo "Marking slot $slot successful"
    sgdisk --attributes="$num:set:54" "$disk"
  '';
in
{
  options.nixmo.androidAbBoot = {
    enable = lib.mkEnableOption "marking the active Android A/B boot slot as successful after boot";

    slots = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "_a" "_b" ];
      description = "Slot suffixes of the boot partitions to inspect.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.android-ab-mark-successful = {
      description = "Mark the active Android A/B boot slot successful";
      # Run once the system is far enough up to allow logins. Not after
      # multi-user.target itself: that target is implicitly ordered after
      # the units it wants, so it would be an ordering cycle.
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-user-sessions.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = markSuccessful;
      };
    };
  };
}
