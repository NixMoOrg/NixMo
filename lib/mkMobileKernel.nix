# lib/mkMobileKernel.nix
# Build a mobile-optimized kernel with device-specific configuration.
#
# Uses NixOS standard tools (linuxManualConfig + linuxPackagesFor) to produce
# a boot.kernelPackages-compatible kernel set from a device-provided source tree,
# defconfig, configuration fragments, and patches.
#
# Example kernel spec from device.nix:
#   kernel = {
#     version = "6.16.0";
#     src = pkgs.fetchFromGitHub { ... };
#     config = "defconfig";               # Name of defconfig target (string)
#     fragments = [ ./my-fragment.config ];
#     patches = [ ./0001-fix.patch ];
#     extraConfig = "CONFIG_FOO=y\n";
#     structuredConfig = with lib.kernel; {
#       IKCONFIG = yes;
#       IKCONFIG_PROC = yes;
#       LOG_BUF_SHIFT = freeform "18";
#     };
#   };
{ pkgs, lib, nixpkgs }:
{ src
, version
, config ? "defconfig"
, fragments ? []
, patches ? []
, extraConfig ? ""
, structuredConfig ? {}
, nixosCompat ? true
, withModules ? true
, withRust ? false
}:

let
  # If `config` is a string, treat it as a defconfig name (e.g. "defconfig",
  # "qcom_defconfig"). If it is a path, use it directly as a .config file.
  isDefconfig = builtins.isString config;

  # Helper mimicking lib.kernel.whenAtLeast, which is not present in all
  # nixpkgs versions. Returns the value when the kernel version is at least
  # the requested one, otherwise lib.kernel.unset.
  whenAtLeast = minVersion: value:
    if lib.versionAtLeast version minVersion then value else lib.kernel.unset;

  # Unwrap lib.mkDefault / lib.mkOverride / lib.mkForce priority wrappers
  # so lib.kernel values can be serialized normally.
  normalizeKernelValue = value:
    if builtins.isAttrs value && value._type or null == "override" then
      normalizeKernelValue value.content
    else
      value;

  # Serialize a lib.kernel-style attrset into .config format lines.
  # Supports: lib.kernel.yes / no / module / unset / freeform, bare strings,
  # and values wrapped with lib.mkDefault / lib.mkOverride.
  serializeStructuredConfig =
    cfg:
    let
      mkLine = name: value:
        let
          normalized = normalizeKernelValue value;
          # Accept both "CONFIG_FOO" and "FOO" as keys
          fullName = if lib.hasPrefix "CONFIG_" name then name else "CONFIG_${name}";
        in
          if builtins.isString normalized then
            if normalized == "n" then "# ${fullName} is not set"
            else "${fullName}=${normalized}"
          else if normalized ? tristate then
            if normalized.tristate == null || normalized.tristate == "n" then "# ${fullName} is not set"
            else "${fullName}=${normalized.tristate}"
          else if normalized ? freeform then ''${fullName}="${normalized.freeform}"''
          else throw "Unsupported kernel config value for ${name}: ${builtins.toJSON value}";
    in
      lib.concatStringsSep "\n" (lib.mapAttrsToList mkLine cfg);

  # Required kernel config options for NixOS systemd, expressed with
  # lib.kernel helpers so make olddefconfig can resolve dependencies.
  nixosCompatConfig = lib.optionalAttrs nixosCompat (with lib.kernel; {
    LOCALVERSION = lib.mkDefault (freeform ''""'');
    LOCALVERSION_AUTO = no;
    # POSIX_ACL and XATTR are generally needed.
    TMPFS = yes;
    TMPFS_POSIX_ACL = yes;
    TMPFS_XATTR = yes;

    RD_GZIP = yes;
    RD_XZ = yes;

    # Firmware loader: NixOS compresses firmware with zstd by default on
    # kernels >= 5.19, so the kernel must be able to transparently decompress it.
    FW_LOADER = yes;
    FW_LOADER_COMPRESS = yes;
    FW_LOADER_COMPRESS_ZSTD = whenAtLeast "5.19" yes;
    ZSTD_DECOMPRESS = whenAtLeast "4.11" yes;

    # Executive decision that EXT4 is required.
    EXT4_FS = yes;
    EXT4_FS_POSIX_ACL = yes;

    # Required config for Nix
    MULTIUSER = whenAtLeast "4.1" yes;
    NAMESPACES = yes;
    USER_NS = yes;
    PID_NS = yes;

    # Additional options
    SYSVIPC = yes;
    TTY = whenAtLeast "3.9" yes;
    VT = yes;

    # Support for initramfs
    BLK_DEV_INITRD = yes;

    # Options from Android kernels that break stuff
    # While not *universally available*, it's universally required to
    # be turned off.
    ANDROID_PARANOID_NETWORK = no;

    #
    # Needed for systemd
    #
    DEVTMPFS = yes;
    CGROUPS = yes;
    INOTIFY_USER = yes;
    SIGNALFD = yes;
    TIMERFD = yes;
    EPOLL = yes;
    NET = yes;
    SYSFS = yes;
    PROC_FS = yes;
    FHANDLE = yes;
    CRYPTO_USER_API_HASH = yes;
    CRYPTO_HMAC = yes;
    CRYPTO_SHA256 = yes;
    DMIID = yes;
    AUTOFS_FS = yes;
    SECCOMP = yes;
    EFI_PARTITION = yes;

    # netfilter/nftables, required by the default NixOS firewall service
    # (networking.firewall.enable is on by default). The `iptables` binary
    # NixOS ships is the nftables-backed iptables-nft, so this is needed
    # regardless of whether networking.nftables.enable is set. Device
    # defconfigs (e.g. minimal phone/SBC configs) frequently omit netfilter
    # entirely, which makes firewall.service fail at boot with
    # "iptables: Failed to initialize nft: Protocol not supported".
    NETFILTER = yes;
    NETFILTER_ADVANCED = yes;
    NETFILTER_NETLINK = yes;
    NF_CONNTRACK = yes;
    NF_TABLES = yes;
    NF_TABLES_INET = yes;
    NFT_COMPAT = yes;
    NETFILTER_XTABLES = yes;
    NETFILTER_XT_MATCH_CONNTRACK = yes;
    IP_NF_IPTABLES = yes;
    IP_NF_FILTER = yes;
    IP_NF_MATCH_RPFILTER = yes;
    # Used unconditionally by the default NixOS firewall's
    # nixos-fw-log-refuse chain (pkttype match on broadcast/multicast/
    # unicast, and LOG rules translated through nft's native log
    # expression). Without these, firewall-start fails with
    # "Extension pkttype revision 0 not supported" and/or
    # "RULE_APPEND failed (No such file or directory)".
    NETFILTER_XT_MATCH_PKTTYPE = yes;
    NFT_LOG = yes;
    # These depend on IPV6, which several device kernels build as a module
    # rather than built-in. A tristate can't be forced above its dependency's
    # level, so request "module" here rather than "yes" -- olddefconfig would
    # silently clamp a "yes" back down to "m" (or drop it) anyway.
    IP6_NF_IPTABLES = module;
    IP6_NF_FILTER = module;
    IP6_NF_MATCH_RPFILTER = module;
    NF_NAT = yes;
    # Not exercised by the stock firewall config (rejectPackets defaults to
    # false, so DROP is used instead of REJECT), but added preemptively:
    # rejectPackets = true and USB-tethering NAT/masquerade are both
    # near-certain needs on a phone, and they fail the same silent way as
    # the rest of this block if left out of the device defconfig.
    IP_NF_TARGET_REJECT = yes;
    IP6_NF_TARGET_REJECT = module; # depends on IPV6, see note above
    # NFT_REJECT's own Kconfig depends on "!NF_TABLES_INET || (IPV6!=m || m)".
    # NF_TABLES_INET=y here, so that reduces to "(IPV6!=m || m)" -- the same
    # IPV6-module clamp as the IP6_NF_* options above, just spelled
    # differently. NFT_REJECT_INET has no such clause of its own, but its
    # code depends on NFT_REJECT's, so forcing it to "y" while NFT_REJECT is
    # capped at "m" would be a real link failure Kconfig doesn't catch --
    # keep both at the same level.
    NFT_REJECT = module;
    NFT_REJECT_INET = module;
    NFT_MASQ = yes; # depends on NF_CONNTRACK/NF_NAT only, no IPV6 clause

    # WireGuard. Not part of any arch's base defconfig upstream -- distro
    # kernels (including NixOS's own default kernel) enable it as a matter
    # of house style, but a from-scratch device kernel built straight from
    # defconfig + a device fragment doesn't inherit that, so it has to be
    # requested explicitly here. Only depends on NET/INET (already required
    # for networking generally) and a tautological IPV6 clause, so unlike
    # the netfilter IPv6 options above this doesn't need the yes/module
    # clamping dance. Without this, Tailscale/wg-quick fall back to
    # userspace networking, which works but costs more CPU.
    WIREGUARD = module;
  });

  # Mobile framebuffer console defaults. These are applied to every NixMo
  # kernel so devices with a panel get a /dev/fb0 text console once the DRM
  # pipeline loads.
  #
  # Deferred takeover keeps fbcon passive until nothing else ever claims the
  # framebuffer (e.g. a boot failure before the compositor starts). Without
  # it, fbcon binds to the panel immediately and keeps repainting kernel log
  # lines on top of whatever a running Wayland compositor (Phoc) is
  # rendering, producing a black screen with intermittent log text.
  mobileCompatConfig = with lib.kernel; {
    LOGO = yes;
    FRAMEBUFFER_CONSOLE = yes;
    FRAMEBUFFER_CONSOLE_DEFERRED_TAKEOVER = whenAtLeast "4.19" yes;
  };

  nixosCompatText = serializeStructuredConfig nixosCompatConfig;
  mobileCompatText = serializeStructuredConfig mobileCompatConfig;

  # Use a genuinely native nixpkgs import for the build machine.  In some
  # versions of nixpkgs pkgs.buildPackages.stdenv.cc can still resolve to the
  # cross compiler, so we bypass it and import nixpkgs directly for the
  # build platform.
  nativePkgs = import nixpkgs { system = pkgs.stdenv.buildPlatform.system; };

  # Apply device-specific patches to the source tree
  patchedSrc =
    if patches == [ ] then
      src
    else
      nativePkgs.applyPatches {
        name = "linux-patched-src";
        inherit src;
        patches = map (p:
          if builtins.isPath p || builtins.isString p then p
          else pkgs.fetchpatch p
        ) patches;
      };

  # Pre-write extraConfig and structuredConfig to store files to avoid shell escaping issues
  extraConfigFile = nativePkgs.writeText "kernel-extra-config" extraConfig;
  structuredConfigFile = nativePkgs.writeText "kernel-structured-config"
    (lib.optionalString (structuredConfig != {}) (serializeStructuredConfig structuredConfig));

  nixosCompatFile = nativePkgs.writeText "nixos-compat" nixosCompatText;
  mobileCompatFile = nativePkgs.writeText "mobile-compat" mobileCompatText;

  # Derivation that expands a defconfig (+ fragments + extraConfig) into a full
  # .config file suitable for linuxManualConfig.
  generatedConfig =
    if !isDefconfig then
      null
    else
      nativePkgs.runCommand "kernel-generated-config" {
        nativeBuildInputs = [
          nativePkgs.stdenv.cc
          nativePkgs.bc
          nativePkgs.bison
          nativePkgs.flex
          nativePkgs.openssl
          nativePkgs.perl
        ];
      } ''
        mkdir -p $out
        cp -r ${patchedSrc} $TMPDIR/src
        chmod -R u+w $TMPDIR/src
        cd $TMPDIR/src

        export ARCH=arm64
        export HOSTCC="${nativePkgs.stdenv.cc}/bin/cc"
        export HOSTCXX="${nativePkgs.stdenv.cc}/bin/c++"
        export HOSTLD="${nativePkgs.stdenv.cc.bintools}/bin/ld"
        export CC="${pkgs.stdenv.cc}/bin/cc"
        export CROSS_COMPILE="${pkgs.stdenv.cc.targetPrefix}"

        # Ensure both the host compiler/linker (for Kconfig tools) and the cross
        # compiler (for target code) are available on PATH.
        export PATH="${nativePkgs.stdenv.cc}/bin:${nativePkgs.stdenv.cc.bintools}/bin:${pkgs.stdenv.cc}/bin:$PATH"

        # The kernel Kconfig Makefile unconditionally sets HOSTCC=gcc,
        # so a plain environment variable is ignored. Pass HOSTCC/HOSTCXX/HOSTLD
        # on the make command line so the kconfig helper binaries are built
        # for the build machine, not the target.
        make ${config} \
          HOSTCC="${nativePkgs.stdenv.cc}/bin/cc" \
          HOSTCXX="${nativePkgs.stdenv.cc}/bin/c++" \
          HOSTLD="${nativePkgs.stdenv.cc.bintools}/bin/ld"

        # Append configuration fragments
        ${lib.concatMapStrings (frag: ''
          echo "" >> .config
          echo "# === Fragment: ${frag} ===" >> .config
          cat ${frag} >> .config
        '') fragments}

        # Append extra inline configuration
        ${lib.optionalString (extraConfig != "") ''
          echo "" >> .config
          echo "# === Extra config ===" >> .config
          cat ${extraConfigFile} >> .config
        ''}

        # Append structured Nix kernel config
        ${lib.optionalString (structuredConfig != {}) ''
          echo "" >> .config
          echo "# === Structured config ===" >> .config
          cat ${structuredConfigFile} >> .config
        ''}

        # Append NixOS systemd compatibility options
        ${lib.optionalString nixosCompat ''
          echo "" >> .config
          echo "# === NixOS compat ===" >> .config
          cat ${nixosCompatFile} >> .config
        ''}

        # Append NixMo mobile framebuffer-console defaults
        echo "" >> .config
        echo "# === NixMo mobile compat ===" >> .config
        cat ${mobileCompatFile} >> .config

        # Expand shorthand Kconfig symbols to full config
        make olddefconfig \
          HOSTCC="${nativePkgs.stdenv.cc}/bin/cc" \
          HOSTCXX="${nativePkgs.stdenv.cc}/bin/c++" \
          HOSTLD="${nativePkgs.stdenv.cc.bintools}/bin/ld"

        # Validate that required NixOS options survived olddefconfig
        ${lib.optionalString nixosCompat ''
          for opt in DEVTMPFS CGROUPS INOTIFY_USER SIGNALFD TIMERFD EPOLL NET SYSFS PROC_FS FHANDLE CRYPTO_USER_API_HASH CRYPTO_HMAC CRYPTO_SHA256 DMIID AUTOFS_FS TMPFS_POSIX_ACL TMPFS_XATTR SECCOMP EFI_PARTITION NETFILTER NF_TABLES NF_TABLES_INET NFT_COMPAT IP_NF_IPTABLES NETFILTER_XT_MATCH_PKTTYPE NFT_LOG IP_NF_TARGET_REJECT NFT_MASQ; do
            if ! grep -q "^CONFIG_$opt=y$" .config; then
              echo "ERROR: Required NixOS kernel option CONFIG_$opt=y is missing or not enabled after olddefconfig."
              echo "Check Kconfig dependencies and the device defconfig above."
              exit 1
            fi
          done

          # These netfilter options depend on IPV6, which some device kernels
          # build as a module. Accept either built-in or module here, since
          # olddefconfig clamps a requested "y" down to whatever level the
          # IPV6 dependency actually supports.
          for opt in IP6_NF_IPTABLES IP6_NF_TARGET_REJECT NFT_REJECT NFT_REJECT_INET; do
            if ! grep -qE "^CONFIG_$opt=(y|m)$" .config; then
              echo "ERROR: Required NixOS kernel option CONFIG_$opt is missing or not enabled (y or m) after olddefconfig."
              echo "Check Kconfig dependencies and the device defconfig above."
              exit 1
            fi
          done

          for opt in WIREGUARD; do
            if ! grep -qE "^CONFIG_$opt=(y|m)$" .config; then
              echo "ERROR: Required NixOS kernel option CONFIG_$opt is missing or not enabled (y or m) after olddefconfig."
              echo "Check Kconfig dependencies and the device defconfig above."
              exit 1
            fi
          done
        ''}

        cp .config $out/.config
      '';

  # Path to the final .config file
  configfile =
    if isDefconfig then "${generatedConfig}/.config" else config;

  # `linuxManualConfig` needs to know a few config values at evaluation time
  # (MODULES, RUST) so it can decide on outputs and dependencies.  The
  # standard nixpkgs `buildLinux` derives these from the declared
  # structured config; we do the same by passing an explicit `config`
  # attrset.  This avoids import-from-derivation, which would otherwise be
  # required to parse the generated `.config` file during evaluation.
  kernelConfigMeta = {
    CONFIG_MODULES = if withModules then "y" else "n";
    CONFIG_FW_LOADER = "y";
    CONFIG_RUST = if withRust then "y" else "n";
  };

  # NixOS normally asserts that required kernel options are enabled by
  # inspecting `kernel.config`.  Because we no longer parse the full
  # generated `.config` at evaluation time, those assertions would fail.
  # Declaring `features` tells NixOS to trust that this kernel provides the
  # required capabilities.  The generated config already validates the
  # required NixOS options at build time (see the grep check above).
  kernelFeatures = {
    efiBootStub = true;
    netfilterRPFilter = true;
    ia32Emulation = true;
  };

  # Build the kernel from the native package set so that all build-time
  # tools (bison, flex, openssl, pahole, etc.) run on the build machine.
  # The cross stdenv is still used to compile the target code.
  #
  # We also override HOSTCC/HOSTCXX/HOSTLD to the native compiler so the
  # kernel's own kconfig/helper binaries (scripts/kconfig/*) are built for
  # the build machine, not the target. Without this they become aarch64
  # executables and run under QEMU/binfmt during configurePhase.
  kernel = (nativePkgs.linuxManualConfig {
    stdenv = pkgs.stdenv;
    src = patchedSrc;
    inherit version configfile;
    config = kernelConfigMeta;
  }).overrideAttrs (old: {
    makeFlags = (old.makeFlags or []) ++ [
      "HOSTCC=${nativePkgs.stdenv.cc}/bin/cc"
      "HOSTCXX=${nativePkgs.stdenv.cc}/bin/c++"
      "HOSTLD=${nativePkgs.stdenv.cc.bintools}/bin/ld"
    ];

    # Expose `features` so NixOS skips evaluation-time config assertions.
    passthru = (old.passthru or {}) // {
      features = kernelFeatures;
    };
  });

in nativePkgs.linuxPackagesFor kernel
