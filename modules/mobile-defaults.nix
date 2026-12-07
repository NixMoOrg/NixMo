# modules/mobile-defaults.nix
# Universal defaults enforced across all NixMo mobile devices.
# This module is automatically imported by mkMobileDevice.

{ config, lib, pkgs, ... }:

let
  # Activation snippets that cannot run inside the image builder.  `specialfs`
  # mounts /proc, /sys, /dev and /run; `modprobe` writes to
  # /proc/sys/kernel/modprobe.  Both need a real kernel and real privileges, so
  # they always fail under proot and abort the build.  Neither does anything
  # useful for a staged rootfs — stage-2 runs the full activation script on the
  # device at every boot, which is where those snippets belong.
  sandboxUnsafeSnippets = [ "specialfs" "modprobe" ];

  # The image activation script below is rebuilt from these snippets, mirroring
  # nixos/modules/system/activation/activation-script.nix.
  #
  # `script` is injected by that option's `apply` and holds the whole assembled
  # script rather than a snippet, so it has to go first. Remaining entries may
  # still be bare strings rather than { deps, text } attrsets, exactly as
  # upstream's systemActivationScript has to handle.
  normalizedSnippets = lib.mapAttrs
    (_: v: if lib.isString v then lib.noDepEntry v else v)
    (removeAttrs config.system.activationScripts [ "script" ]);

  # Excluded snippets stay in the map with empty text rather than being removed
  # outright: other snippets may list them in `deps`, and textClosureList needs
  # every named dependency to resolve. Emptying them contributes nothing to the
  # output while keeping the graph intact.
  imageSnippets = lib.mapAttrs
    (name: v:
      if lib.elem name sandboxUnsafeSnippets || v.text == "" then
        v // { text = ""; }
      else
        v // {
          text = ''
            #### Activation script snippet ${name}:
            _localstatus=0
            ${v.text}
            if (( _localstatus > 0 )); then
              printf "Activation script snippet '%s' failed (%s)\n" "${name}" "$_localstatus"
            fi
          '';
        })
    normalizedSnippets;

  # Only non-empty, non-excluded snippets seed the closure.
  imageSnippetRoots = lib.attrNames (lib.filterAttrs
    (name: v: v.text != "" && !(lib.elem name sandboxUnsafeSnippets))
    normalizedSnippets);

  # Same PATH the real activation script builds, from the target package set:
  # these run under QEMU user-mode emulation inside the staged root.
  activationPath = map lib.getBin (with pkgs; [
    coreutils
    gnugrep
    findutils
    getent
    stdenv.cc.libc # nscd, used by update-users-groups.pl
    shadow
    util-linux
  ]);
in
{
  config = {
    # Activation script used by mkDiskImage to pre-activate the staged rootfs at
    # build time.  Takes the system toplevel as its single argument, the same way
    # the generated `activate` script uses its @out@ substitution.
    system.build.imageActivationScript = pkgs.writeShellScript "image-activate" ''
      warn() {
          printf "\033[1;35mwarning:\033[0m %s\n" "$*" >&2
      }

      systemConfig="$1"

      export PATH=/empty
      for i in ${toString activationPath}; do
          PATH=$PATH:$i/bin:$i/sbin
      done

      _status=0
      trap '_status=1 _localstatus=$?' ERR

      # Ensure a consistent umask.
      umask 0022

      ${lib.concatStringsSep "\n" (lib.filter (v: v != "") (lib.textClosureList imageSnippets imageSnippetRoots))}

      ln -sfn "$(readlink -f "$systemConfig")" /run/current-system

      exit $_status
    '';

    # Disable standard PC bootloaders
    boot.loader.grub.enable = lib.mkDefault false;
    boot.loader.systemd-boot.enable = lib.mkDefault false;

    # Use extlinux-compatible bootloader (U-Boot can read this)
    boot.loader.generic-extlinux-compatible.enable = lib.mkDefault true;
    boot.loader.generic-extlinux-compatible.configurationLimit = lib.mkDefault 5;
    boot.loader.generic-extlinux-compatible.useGenerationDeviceTree = lib.mkDefault true;

    # Boot-time parameters for block-device waiting and read-write root mount.
    # Also add a virtual-console device so the DRM framebuffer console is used
    # on devices with a panel.
    #
    # Set the firmware_class path on the kernel command line so the loader can
    # find firmware before stage-2 activation scripts run (important for
    # modules that request firmware early, such as Qualcomm remoteproc).
    #
    # Do not wrap these in lib.mkDefault.  boot.kernelParams is a list option,
    # so lib.filterOverrides keeps only the highest-priority definitions: a
    # mkDefault (priority 1000) definition is discarded outright as soon as any
    # normal-priority definition exists, which the mkAfter entries below and
    # every device module already provide.  That silently dropped "rootwait"
    # and "rw" from the command line.
    boot.kernelParams = lib.mkMerge [
      [ "rootwait" "rw" ]
      (lib.mkAfter [ "console=tty0" ])
      (lib.mkAfter [ "firmware_class.path=${config.hardware.firmware}/lib/firmware" ])
    ];

    # Pull in the upstream redistributable firmware set (linux-firmware).
    # Mobile SoCs need many proprietary blobs that are not shipped with the
    # kernel; enabling this lets NixOS include them in the system firmware
    # tree and, via the initrd modules closure, makes them available to
    # stage-1 drivers (e.g. ath11k Wi-Fi, qca Bluetooth, Adreno GPU).
    hardware.enableRedistributableFirmware = lib.mkDefault true;

    # Mobile kernels are often built without CONFIG_FW_LOADER_COMPRESS.
    # NixOS would otherwise default to zstd (for kernels >= 5.19), which
    # produces firmware files the kernel cannot load. Keep firmware
    # uncompressed so the firmware loader can find the exact filenames
    # drivers request.
    hardware.firmwareCompression = lib.mkDefault "none";

    # Mobile kernels often differ in which modules they ship. Be lenient if a
    # device lists a stage-1 module that is absent from the current kernel
    # config, matching mobile-nixos' allowMissingModules default.
    boot.initrd.allowMissingModules = lib.mkDefault true;

    # Root filesystem: flashed to the Android "userdata" partition as a raw
    # ext4 image. U-Boot standard boot discovers it via extlinux.
    #
    # autoResize = true causes NixOS to grow the filesystem on first boot
    # to fill the entire system partition (useful when the partition is
    # larger than the sparse image).
    fileSystems."/" = {
      device = lib.mkDefault "/dev/disk/by-partlabel/userdata";
      fsType = lib.mkDefault "ext4";
      autoResize = lib.mkDefault true;
    };

    # Initrd: NixOS includes a large set of x86-centric default modules (SATA,
    # IDE, USB host controllers) that don't exist in ARM64 mobile kernels.
    # Disable the default set and specify only modules relevant to mobile UFS/eMMC
    # and the ext4 root filesystem.
    boot.initrd.includeDefaultModules = lib.mkDefault false;

    # Kernel modules that may be needed in the initrd to see UFS/eMMC
    # storage before the root filesystem can be mounted.
    # Device-specific flakes should extend this list based on their SoC.
    #
    # On Qualcomm UFS devices the controller is often built-in, so the
    # initrd mainly needs the filesystem module and common block-layer
    # helpers. If your SoC requires modular storage drivers (e.g. ufs_hc),
    # add them to boot.initrd.kernelModules in the device nixosModule.
    boot.initrd.availableKernelModules = lib.mkDefault [
      "ext4"
      "crc32c-generic"
      "crc32c-arm64"
      "mbcache"
      "jbd2"
    ];

    # Disable TPM2 support in the systemd initrd — the sc7280-mainline kernel
    # (and many other mobile kernels) don't build the tpm-crb module, which
    # systemd's initrd unconditionally includes on aarch64. Without this, the
    # initrd modules-shrunk derivation fails.
    boot.initrd.systemd.tpm2.enable = lib.mkDefault false;

    # system.switch.enable is deliberately left at its upstream default (true)
    # so the flashed image can be reconfigured in place with `nixos-rebuild`.
    # mkDiskImage ships the Nix database and a real generation-1 system profile
    # to make that work; see lib/mkDiskImage.nix.

    # Deliberately *not* using services.userborn.  Enabling it empties the
    # `users` activation snippet and moves user/group creation into a systemd
    # service that only runs on the device, so a build-time activation pass
    # cannot produce /etc/passwd, /etc/shadow or /etc/group at all.  The classic
    # update-users-groups.pl snippet runs correctly under QEMU user-mode
    # emulation in the image builder, so the flashed image already has its
    # users.
    services.userborn.enable = lib.mkDefault false;

    # Deploying from another machine (`nixos-rebuild --target-host`, or
    # `nix copy --to ssh-ng://`) copies unsigned store paths built there,
    # which Nix accepts only from trusted users. Users in wheel can already
    # become root with sudo, so trusting them adds no privilege, and saves
    # deploys from going through a root login or a signing key.
    nix.settings.trusted-users = [ "@wheel" ];

    # Nothing else cleans the store on a device that rebuilds itself.
    # Weekly (caught up after the phone was off or asleep), keeping two
    # weeks of generations to fall back to. The originals of packages
    # rewritten by system.replaceDependencies stay: lib/mkMobileDevice.nix
    # makes them a dependency of every system.
    nix.gc = {
      automatic = lib.mkDefault true;
      dates = lib.mkDefault "weekly";
      options = lib.mkDefault "--delete-older-than 14d";
    };

    # Flutter's Linux engine doesn't use fontconfig: it only scans
    # /usr/share/fonts, which NixOS doesn't have, so Flutter apps showed
    # no text at all (only icons, from fonts they bundle). Point it at a
    # directory with all the system's fonts.
    fonts.fontDir.enable = lib.mkDefault true;
    systemd.tmpfiles.rules = lib.mkIf config.fonts.fontDir.enable [
      "L+ /usr/share/fonts - - - - /run/current-system/sw/share/X11/fonts"
    ];

    # Find the phone on the local network by name (<hostName>.local), for
    # SSH and deploys: phones move between networks and DHCP leases.
    services.avahi = {
      enable = lib.mkDefault true;
      nssmdns4 = lib.mkDefault true;
      publish = {
        enable = lib.mkDefault true;
        addresses = lib.mkDefault true;
      };
    };
  };
}
