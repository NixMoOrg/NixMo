# lib/mkDiskImage.nix
# Build a raw ext4 filesystem image directly, without GPT partitioning,
# systemd-repart, or VMs. Suitable for flashing as an Android userdata
# partition.
#
# Stages a root directory inside the sandbox and invokes mkfs.ext4 -d,
# which requires no namespaces, no root, and no mount. This works cleanly
# in restricted Nix sandboxes where user namespaces are disabled.
#
# The staged root is fully activated at build time: the image ships with
# /etc materialised, users and groups created, and /run/current-system
# pointing at the generation, so nothing has to be set up on first boot.
#
# Activation runs the target's own aarch64 binaries (bash, perl, coreutils,
# shadow) under QEMU user-mode emulation via `proot -q`. Only those few
# activation helpers are emulated -- the system closure itself is still
# natively cross-compiled -- and because the emulator is passed explicitly
# the build does not depend on the host having binfmt_misc registered.
#
# File ownership is carried from activation to mkfs.ext4 through a fakeroot
# state file, so the image is owned by root even though the build is not.
#
# extraRootPaths are copied into the store and registered alongside the
# system closure without being part of it (see mkMobileDevice.nix: the
# un-rewritten system when replaceDependencies is in use).
#
# loaderInstall, when given, is a command (the build host's
# `nixmo-loader install` and its arguments) that writes the NixMo loader's
# systemd-boot entries into the staged root; it replaces the hand-written
# extlinux.conf U-Boot uses.
{ pkgs, lib, config, extraRootPaths ? [ ], loaderInstall ? null }:

let
  nativePkgs = pkgs.buildPackages;
  toplevel = config.system.build.toplevel;
  activationScript = config.system.build.imageActivationScript;

  # Mirrors extlinux-conf-builder.nix's own FDT/FDTDIR logic (see
  # nixos/modules/system/boot/loader/generic-extlinux-compatible). Without
  # this, U-Boot's `sysboot` has no FDT/FDTDIR directive to go on and falls
  # back to whatever devicetree it already has loaded -- its own, built from
  # a completely separate upstream U-Boot source tree (see mkUbootBootimg.nix)
  # -- rather than the kernel's own dtb built from the device's kernel spec.
  hasDtbs = config.hardware.deviceTree.package != null
    && config.boot.loader.generic-extlinux-compatible.useGenerationDeviceTree;
  dtbName = config.hardware.deviceTree.name;

  # NixOS already emits its own root= parameter (root=fstab). Ours goes on the
  # extlinux APPEND line first, so leaving theirs in would override it -- the
  # kernel takes the last root= it sees.
  kernelParams = lib.concatStringsSep " "
    (lib.filter (p: !(lib.hasPrefix "root=" p)) config.boot.kernelParams);
  rootDevice = config.fileSystems."/".device;

  # When cross-compiling, the staged rootfs is a foreign architecture, so
  # activation has to run under an emulator. `emulator` resolves to the right
  # qemu-user binary for the target; `-q` makes proot invoke it explicitly
  # rather than relying on the build host's binfmt_misc registration.
  isCross = pkgs.stdenv.buildPlatform.system != pkgs.stdenv.hostPlatform.system;
  emulator = pkgs.stdenv.hostPlatform.emulator nativePkgs;
  prootEmulation = lib.optionalString isCross "-q ${emulator}";
in
nativePkgs.runCommand "nixos-disk-image" {
  nativeBuildInputs = [
    nativePkgs.e2fsprogs
    nativePkgs.util-linux
    nativePkgs.coreutils
    nativePkgs.gnused
    nativePkgs.gnugrep
    nativePkgs.proot
    nativePkgs.fakeroot
    nativePkgs.nix
    nativePkgs.sqlite
  ];
  inherit toplevel kernelParams rootDevice;
  closureInfo = nativePkgs.closureInfo { rootPaths = [ toplevel ] ++ extraRootPaths; };
} ''
  mkdir -p root

  # 1. Populate /nix/store closure
  mkdir -p root/nix/store
  while IFS= read -r path; do
    cp -a "$path" "root/nix/store/$(basename "$path")"
  done < "$closureInfo/store-paths"

  # 2. Nix state: register the closure in the image's Nix database and make the
  # flashed system generation 1 of the system profile.
  #
  # Both are required for `nixos-rebuild` to work on the device. Without the
  # database Nix considers every path in the image unregistered, so a rebuild
  # re-fetches the entire closure and `nix-collect-garbage` would happily delete
  # the running system. Without a `system-1-link` the flashed system is not a
  # generation at all: `nixos-rebuild list-generations` would not show it, the
  # first on-device switch would take the number 1, and the extlinux menu (which
  # enumerates /nix/var/nix/profiles/system-*-link) would lose it as a fallback
  # entry.
  #
  # NIX_STATE_DIR points these commands at the staged tree instead of the build
  # host's own state. The paths already exist in the host store, so this is pure
  # metadata: nothing is fetched or built.
  mkdir -p root/nix/var/nix
  (
    export NIX_STATE_DIR="$PWD/root/nix/var/nix"
    export NIX_STORE_DIR=/nix/store
    nix-store --load-db < "$closureInfo/registration"
    nix-env --profile "$NIX_STATE_DIR/profiles/system" --set "${toplevel}"
  )

  # Make the system profile a GC root, as nixos-install does; otherwise a
  # garbage collection on the device has nothing anchoring the running system.
  mkdir -p root/nix/var/nix/gcroots
  [ -e root/nix/var/nix/gcroots/profiles ] || \
    ln -s /nix/var/nix/profiles root/nix/var/nix/gcroots/profiles

  # Fold the write-ahead log back into the database so the image ships a single
  # self-contained db.sqlite rather than a db + WAL that must be replayed.
  sqlite3 root/nix/var/nix/db/db.sqlite "PRAGMA wal_checkpoint(TRUNCATE);" > /dev/null
  rm -f root/nix/var/nix/db/db.sqlite-wal root/nix/var/nix/db/db.sqlite-shm

  # 3. run/current-system symlink
  mkdir -p root/run
  ln -s ../nix/var/nix/profiles/system root/run/current-system

  # 4. Run NixOS activation inside the staged root.
  #
  # /etc is deliberately left empty here.  Seeding it from the etc derivation
  # first makes setup-etc.pl find real directories where it wants to place
  # symlinks; it then refuses to replace them ("directory contains user files")
  # and the image ends up with a flattened /etc that has no /etc/static
  # indirection.  Letting activation build /etc from scratch produces the same
  # layout the device would have after a normal boot.
  #
  # We bind-mount host /sys, /proc and /dev only if they are available (the Nix
  # sandbox may not provide /sys), and always pre-create the mountpoints in the
  # staged root so the activation script's helpers have valid targets.  We also
  # bind-mount /nix/store and tell activation not to install a bootloader.
  mkdir -p root/etc root/var/lib/systemd
  mkdir -p root/{proc,sys,dev,run}
  touch root/etc/NIXOS
  export NIXOS_INSTALL_BOOTLOADER=0

  # Nix sandbox builds run unprivileged, but activation needs to own files:
  # update-users-groups.pl chowns /etc/shadow to root:shadow, setup-etc.pl
  # chowns every file it copies into /etc, and home directories are created
  # owned by their user.  So activation runs under the *target's* fakeroot,
  # inside the emulation, and records what it did to $fakerootState.
  #
  # proot's own -0 flag is not enough here: its fake_id0 extension only lets
  # chown succeed when the target is 0:0, so chown(0, shadow) fails and
  # update-users-groups.pl dies.
  #
  # Force the C locale so perl does not emit a wall of locale warnings about
  # the build host's LANG, which does not exist inside the staged root.
  export LANG=C LC_ALL=C

  fakerootState="$PWD/fakeroot.state"

  proot_binds=""
  for mp in /sys /proc /dev; do
    [ -e "$mp" ] && proot_binds="$proot_binds -b $mp"
  done
  ${nativePkgs.proot}/bin/proot -w / \
    ${prootEmulation} \
    $proot_binds \
    -b /nix/store \
    -b "$PWD:/fakeroot-state" \
    -r root \
    ${pkgs.fakeroot}/bin/fakeroot -s /fakeroot-state/fakeroot.state -- \
    "${activationScript}" "${toplevel}" || {
      echo "NixOS activation failed (exit $?)" >&2
      exit 1
    }

  # 5. Generate a fresh /etc/machine-id for this image.  systemd expects
  # exactly 32 lowercase hex characters, not a dashed UUID.
  #
  # Delete the dashes *before* case-folding: `tr 'A-Z-' 'a-z'` looks like it
  # does both at once, but SET1 is 27 characters against a 26-character SET2,
  # so tr pads SET2 with its last character and rewrites every '-' to 'z'.
  # That produced a 36-character id which systemd rejects and regenerates.
  ${nativePkgs.util-linux}/bin/uuidgen | tr -d '-' | tr 'A-Z' 'a-z' > root/etc/machine-id

  # 6. Essential mountpoints and directories
  mkdir -p root/{boot,dev,proc,sys,tmp,usr,var}

  # 6a. Firmware fallback: built-in drivers (and the firmware loader before
  # activation has set /sys/module/firmware_class/parameters/path) look in
  # /lib/firmware. Point it at the current-system firmware tree so early
  # boot drivers can find the device firmware packed into the image.
  mkdir -p root/lib
  ln -s /run/current-system/firmware root/lib/firmware

  ${if loaderInstall != null then ''
  # 7. Boot entries for the NixMo loader: the same files nixos-rebuild
  # writes on the device (EFI/nixos copies, loader/entries, loader.conf),
  # here against the staged root, generation 1 as the default.
  ${loaderInstall} --root root "${toplevel}"
  '' else ''
  # 7. Populate /boot/extlinux configuration manually
  # (extlinux-conf-builder.sh requires /nix/var/nix/profiles which is
  #  blocked in the sandbox. We replicate its single-generation output,
  #  including the FDT/FDTDIR directive it would normally emit.)
  mkdir -p root/boot/extlinux root/boot/nixos
  cp -L "${toplevel}/kernel" root/boot/nixos/kernel
  cp -L "${toplevel}/initrd" root/boot/nixos/initrd
  ${lib.optionalString hasDtbs ''
    cp -Lr "${toplevel}/dtbs" root/boot/nixos/dtbs
  ''}
  cat > root/boot/extlinux/extlinux.conf <<EOF
DEFAULT nixos
TIMEOUT 10

LABEL nixos
  MENU LABEL NixOS
  LINUX /boot/nixos/kernel
  INITRD /boot/nixos/initrd
${lib.optionalString hasDtbs (
    if dtbName != null then
      "  FDT ../nixos/dtbs/${dtbName}\n"
    else
      "  FDTDIR ../nixos/dtbs\n"
  )}  APPEND init=${toplevel}/init root=${rootDevice} ${kernelParams}
EOF
  ''}

  # 8. Remove activation helper state and ephemeral mounts that should not be
  # baked into the image, then recreate the empty mountpoints.
  rm -rf root/proc/* root/dev/* root/tmp/* root/run/*
  mkdir -p root/{proc,dev,tmp,run}

  # 9. Estimate the 4 KiB blocks required by the staged tree.
  # du(1) measures the sandbox filesystem, whose block size may not
  # match the 4 KiB ext4 blocks, so we count per-file blocks ourselves.
  # The result is an upper bound: every regular file rounded up to one
  # block, every directory at least one block, plus ext4 metadata.
  data_blocks=$(find root -type f -printf '%s\n' | awk '{b += int(($1 + 4095) / 4096)} END {print b + 0}')
  dir_blocks=$(find root -type d | wc -l)
  # Symlinks longer than 60 bytes need an extra block; most Nix store
  # symlinks are tiny, so this is usually zero.
  symlink_blocks=$(find root -type l -printf '%l\n' | awk '{if (length($0) > 60) s++} END {print s + 0}')

  # Reserve one inode per staged path plus a small margin.
  inode_count=$(($(find root | wc -l) + 4096))
  inode_table_blocks=$(((inode_count * 256 + 4095) / 4096))

  # Fixed-size 32 MiB journal keeps the image compact and predictable.
  journal_blocks=8192

  # Metadata margin covers block group descriptors, superblock backups,
  # extents, xattrs, and directory growth.
  # Start with a rough total, then add one block per block group.
  total_blocks=$((data_blocks + dir_blocks + symlink_blocks + inode_table_blocks + journal_blocks + 32768))
  groups=$(((total_blocks + 32767) / 32768))
  total_blocks=$((total_blocks + groups))

  # Add a 5% headroom margin to cover estimation slop.
  total_blocks=$((total_blocks * 21 / 20))

  total_mb=$(((total_blocks * 4096 + 1048575) / 1048576))

  # 10. Allocate sparse image file
  truncate -s "''${total_mb}M" "$out"

  # 11. Build and populate ext4 filesystem.
  #
  # Nix sandbox builds run as uid 1000 / gid 100, and mkfs.ext4 -d copies the
  # staged tree's ownership straight into the image.  Without fakeroot every
  # file -- /etc/shadow, the SSH host keys, the whole /nix/store -- would be
  # owned by uid 1000, which on a phone whose normal user is also uid 1000
  # hands that user the entire root filesystem.
  #
  # Loading the state activation just wrote (-i) replays the ownership it set,
  # so /etc/shadow lands as root:shadow and home directories as their user;
  # everything fakeroot has no record of defaults to 0:0, matching what
  # nixos/lib/make-ext4-fs.nix does upstream.
  fakeroot -i "$fakerootState" \
    mkfs.ext4 -d root -L userdata -m 0 -N "$inode_count" -J size=32 "$out"
''
