# modules/usb-gadget.nix
# Composite USB gadget for NixMo mobile devices.
#
# This module creates the gadget once at boot -- in the initrd (stage-1) if
# possible, with a stage-2 fallback in case the UDC wasn't ready yet -- and
# does not touch it again afterwards. This deliberately matches
# mobile-nixos-spacewar's own generic USB gadget handling
# (modules/stage-1/tasks/usb-gadget-task.rb's Tasks::SetupGadgetMode, which
# runs once before switch-root and has no reactive/hotplug logic at all):
# the role is pinned to "device" once, the gadget is attached once, and any
# actual host-mode negotiation that happens later at the hardware level
# (Type-C/UCSI/PMIC deciding the port should be a host for a real OTG
# peripheral) is left entirely to the kernel. This project previously had a
# udev-triggered reactive attach/detach layer on top of this with a debounce
# against spurious role-change events; that added complexity without any
# upstream precedent to validate it against, so it was removed in favor of
# matching the simpler, proven mobile-nixos model. The tradeoff: if the
# controller does switch to host and back, the configfs gadget may need a
# manual `systemctl restart usb-gadget.service` (or a reboot) to reattach.
# The one exception is `reattachOnReplug`: when a cable is plugged in and
# the gadget stays unattached (a controller that missed the cable coming
# back), it rebinds the controller's driver once, checked from udev rather
# than by polling.
#
# Usage in a device.nix:
#
#   nixosModule = { config, pkgs, lib, ... }: {
#     imports = [ ../../modules/usb-gadget.nix ];
#     nixmo.usbGadget = {
#       enable = true;
#       product = "Nothing Phone 1 composite gadget";
#       consoleAutologin = true;
#       functions = [
#         { type = "acm"; instance = "usb0"; }
#         { type = "ecm"; instance = "usb0"; }
#       ];
#     };
#   };
#
{ config, lib, pkgs, ... }:

let
  cfg = config.nixmo.usbGadget;

  # Map gadget function types to the kernel modules that provide them.
  functionModules = {
    acm          = [ "usb_f_acm" ];
    serial       = [ "usb_f_serial" ];
    ecm          = [ "usb_f_ecm" ];
    eem          = [ "usb_f_eem" ];
    rndis        = [ "usb_f_rndis" ];
    ncm          = [ "usb_f_ncm" ];
    mass_storage = [ "usb_f_mass_storage" ];
    ffs          = [ "usb_f_fs" ];
    mtp          = [ "usb_f_mtp" ];
    uac1         = [ "usb_f_uac1" ];
    uac2         = [ "usb_f_uac2" ];
    uvc          = [ "usb_f_uvc" ];
  };

  enabledModules = lib.unique (
    lib.flatten (map (f: functionModules.${f.type} or [ ]) cfg.functions)
  );

  hasAcm = lib.any (f: f.type == "acm") cfg.functions;

  macFor = side: let
    # Generate a stable, locally-administered MAC from the serial number.
    # The kernel accepts exactly 12 hex digits for host_addr/dev_addr.
    hexChars = lib.stringToCharacters (lib.toLower (lib.replaceStrings [":" "-" " " ] ["" "" ""] cfg.serialNumber));
    pad = xs: xs ++ (lib.replicate (12 - lib.length xs) "0");
    valid = c: (c >= "0" && c <= "9") || (c >= "a" && c <= "f");
    digits = pad (lib.filter valid hexChars);
    bytes = lib.genList (i: lib.substring (i * 2) 2 (lib.concatStrings digits)) 6;
    # Force locally-administered bit on first byte, keep rest stable-ish.
    firstByte = lib.mod ((lib.fromHexString (lib.head bytes)) + (if side == "dev" then 0 else 2)) 256;
    first = lib.toHexString (lib.mod (firstByte + 2) 256);
    rest = lib.tail bytes;
    allBytes = [ first ] ++ rest;
  in lib.concatMapStringsSep ":" (b: lib.fixedWidthString 2 "0" b) allBytes;

  # Shell script that creates the configfs gadget.  It is used both in the
  # initrd (where the gadget is created once and survives switch-root) and as
  # the ExecStart of the stage-2 service (where it just verifies the gadget is
  # still attached after switch-root).
  gadgetScript = pkgs.writeShellScript "usb-gadget-create" (
    let
      setupFunction = f:
        if f.type == "ecm" || f.type == "eem" || f.type == "rndis" || f.type == "ncm" then ''
          # Linux requires stable locally-administered MACs for composite
          # Ethernet gadgets. Generate them from the serial number.
          echo "${macFor "dev"}" > "$G/functions/${f.type}.${f.instance}/dev_addr"
          echo "${macFor "host"}" > "$G/functions/${f.type}.${f.instance}/host_addr"

          ${lib.optionalString (f.type == "rndis") ''
            # Windows RNDIS hosts are picky about the vendor ID and the OS
            # string descriptor. Set both from the gadget configuration.
            echo "${cfg.vendorId}" > "$G/functions/${f.type}.${f.instance}/vendorID"
            echo "${cfg.manufacturer}" > "$G/functions/${f.type}.${f.instance}/manufacturer"
          ''}
        ''
        else if f.type == "mass_storage" then ''
          # No backing file by default; add via the function's lun.0/file
          # sysfs attribute at runtime.
          echo 1 > "$G/functions/${f.type}.${f.instance}/stall"
        ''
        else if f.type == "ffs" then ''
          # FunctionFS mount point must exist and be mounted before use.
          mkdir -p /dev/usb-ffs/${f.instance}
        ''
        else ''
          # No extra setup for ${f.type}.${f.instance}
        '';

      createFunction = f: ''
        mkdir -p "$G/functions/${f.type}.${f.instance}"
        ${setupFunction f}
        ln -s "$G/functions/${f.type}.${f.instance}" "$G/configs/c.1/"
      '';

      setDefaultRole =
        if cfg.role == "peripheral" then ''
          # Keep the controller in device/gadget mode so the host sees ttyACM0.
          # The modern /sys/class/usb_role/*/role class (confirmed live on
          # Spacewar, and independently by mobile-nixos-spacewar's own
          # per-device role-switch tasks for pine64-pinephonepro/asus-dumo)
          # uses "device", not "peripheral". Some older dual_role_usb nodes
          # do use "peripheral" wording, so still try it as a fallback.
          for role_path in /sys/class/usb_role/*/role /sys/class/dual_role_usb/*/role /sys/kernel/debug/usb/*-role/role; do
            if [ -w "$role_path" ]; then
              echo "Setting $role_path to device"
              echo "device" > "$role_path" 2>/dev/null || echo "peripheral" > "$role_path" 2>/dev/null || true
            fi
          done 2>/dev/null

          # On Qualcomm devices the role-switch node name can be predictable
          # from the DWC3 base address. Try the common Spacewar/sm7325 node
          # explicitly in case the glob above misses it.
          qcom_role=/sys/class/usb_role/a600000.usb-role-switch/role
          if [ -w "$qcom_role" ]; then
            echo "Setting $qcom_role to device"
            echo "device" > "$qcom_role" 2>/dev/null || true
          fi
        ''
        else if cfg.role == "host" then ''
          for role_path in /sys/class/usb_role/*/role /sys/class/dual_role_usb/*/role /sys/kernel/debug/usb/*-role/role; do
            if [ -w "$role_path" ]; then
              echo "Setting $role_path to host"
              echo "host" > "$role_path" 2>/dev/null || true
            fi
          done 2>/dev/null
        ''
        else ''
          # "auto": do not override what the Type-C/UCSI driver decides.
          true
        '';
    in ''
      set -e
      G="/sys/kernel/config/usb_gadget/${cfg.gadgetName}"

      # If the gadget already exists and is attached (e.g. from the initrd),
      # leave it alone so the serial console survives switch-root.
      if [ -d "$G" ] && [ -n "$(cat "$G/UDC" 2>/dev/null || true)" ]; then
        echo "USB gadget ${cfg.gadgetName} already attached; skipping creation."
        exit 0
      fi

      ${setDefaultRole}

      # On Qualcomm devices the DWC3 controller may not expose a UDC until
      # the OTG switch is enabled. Do this early and give the controller time
      # to enumerate the UDC.
      ${lib.optionalString cfg.otgSwitch ''
        if [ -e /sys/module/dwc3_msm/parameters/otg_switch ]; then
          echo "Enabling DWC3 OTG switch..."
          echo 1 > /sys/module/dwc3_msm/parameters/otg_switch
          sleep 0.5
        fi
      ''}

      # Ensure configfs is mounted (needed in the initrd where it may not be
      # mounted automatically).
      if ! mountpoint -q /sys/kernel/config 2>/dev/null; then
        mkdir -p /sys/kernel/config
        mount -t configfs configfs /sys/kernel/config || true
      fi

      # mobile-nixos-spacewar activates the IPA before attaching RNDIS on
      # Qualcomm devices.  Do the same when requested.
      ${lib.optionalString cfg.qualcommIpa ''
        if [ -e /dev/ipa ]; then
          echo "Activating Qualcomm IPA..."
          echo 1 > /dev/ipa || echo "IPA activation failed; continuing anyway"
        fi
      ''}

      # Wait for a UDC to appear. With modular/peripheral-mode DWC3 the UDC
      # can take a few seconds after the OTG switch is toggled.
      UDC=""
      for i in $(seq 1 30); do
        UDC=$(ls /sys/class/udc 2>/dev/null | head -n1)
        if [ -n "$UDC" ]; then
          break
        fi
        echo "Waiting for UDC (attempt $i)..." >&2
        sleep 0.5
      done

      if [ -z "$UDC" ]; then
        echo "No UDC available; cannot attach USB gadget." >&2
        echo "Available UDCs: $(ls /sys/class/udc 2>/dev/null | tr '\n' ' ' || true)" >&2
        # In the initrd the UDC may not be ready yet (the role-switch/mux driver
        # can take a few seconds after switch-root). Defer instead of failing
        # so boot can continue; the stage-2 fallback service will retry.
        if [ "''${U_NIXOS_USB_GADGET_DEFER:-0}" = "1" ]; then
          echo "Deferring USB gadget creation until UDC appears." >&2
          exit 0
        fi
        exit 1
      fi

      # If a previous run left the gadget partially set up, tear it down so
      # descriptor changes don't mismatch.
      if [ -d "$G" ]; then
        echo "Cleaning up stale gadget ${cfg.gadgetName}..."
        echo "" > "$G/UDC" 2>/dev/null || true
        sleep 0.2
        rm -rf "$G"
      fi

      echo "Creating USB composite gadget ${cfg.gadgetName}..."
      mkdir -p "$G"

      printf '%s' "0x${cfg.vendorId}"  > "$G/idVendor"
      printf '%s' "0x${cfg.productId}" > "$G/idProduct"
      printf '%s' "0x0100"             > "$G/bcdDevice"
      printf '%s' "0x0201"             > "$G/bcdUSB"

      # Composite gadgets with multiple interfaces must advertise the
      # Interface Association Descriptor (IAD) device class so hosts
      # correctly bind drivers (CDC/ACM, ECM, RNDIS, etc.). Without this,
      # the device enumerates but no /dev/ttyACM* or usbeth interface appears.
      printf '%s' "0xEF" > "$G/bDeviceClass"
      printf '%s' "0x02" > "$G/bDeviceSubClass"
      printf '%s' "0x01" > "$G/bDeviceProtocol"

      # Detach first in case a previous run left the UDC bound. This avoids
      # descriptor mismatch and endpoint stalls on re-attach.
      printf '%s' "" > "$G/UDC" 2>/dev/null || true

      mkdir -p "$G/strings/0x409"
      printf '%s' "${cfg.manufacturer}"  > "$G/strings/0x409/manufacturer"
      printf '%s' "${cfg.product}"       > "$G/strings/0x409/product"
      printf '%s' "${cfg.serialNumber}"  > "$G/strings/0x409/serialnumber"

      mkdir -p "$G/configs/c.1"
      mkdir -p "$G/configs/c.1/strings/0x409"
      printf '%s' "${cfg.configurationName}" > "$G/configs/c.1/strings/0x409/configuration"

      ${lib.concatMapStringsSep "\n" createFunction cfg.functions}

      printf '%s' "$UDC" > "$G/UDC"
      echo "Attached USB gadget ${cfg.gadgetName} to UDC $UDC with functions: ${lib.concatMapStringsSep ", " (f: "${f.type}.${f.instance}") cfg.functions}"
    ''
  );

  # Run (from udev) when a USB power supply comes online. Some controllers
  # don't notice the cable coming back after an unplug: on a Nothing Phone
  # (1) (dwc3-qcom, role pinned to device), the UDC stayed "not attached"
  # with VBUS present and logged nothing, until the controller's driver was
  # rebound; toggling the role or re-attaching the gadget was not enough.
  # Does nothing if the gadget attached by itself.
  reattachScript = pkgs.writeShellScript "usb-gadget-reattach" ''
    G="/sys/kernel/config/usb_gadget/${cfg.gadgetName}"
    UDC=$(cat "$G/UDC" 2>/dev/null)
    [ -n "$UDC" ] || UDC=$(ls /sys/class/udc | head -n 1)
    [ -n "$UDC" ] || exit 0
    sleep 5
    [ "$(cat "/sys/class/udc/$UDC/state" 2>/dev/null)" = "not attached" ] || exit 0
    # Only with a computer (SDP/CDP) on the other end: on a charger
    # "not attached" is correct, and rebinding there needlessly took the
    # role switch away from UCSI ("failed to set usb role"), so the next
    # plug into a computer didn't attach either.
    for psy in /sys/class/power_supply/*; do
      [ "$(cat "$psy/type")" = USB ] && [ "$(cat "$psy/online" 2>/dev/null)" = 1 ] &&
        grep -Eq '\[(SDP|CDP)\]' "$psy/usb_type" 2>/dev/null && host=1
    done
    [ -n "''${host:-}" ] || exit 0

    # The UDC's device and its driver: /sys/devices/.../<dev>/udc/<UDC>
    dev=$(dirname "$(dirname "$(readlink -f "/sys/class/udc/$UDC")")")
    driver=$(readlink -f "$dev/driver")
    echo "Connected to a computer but $UDC not attached; rebinding $(basename "$dev") to $(basename "$driver")"
    echo "" > "$G/UDC" 2>/dev/null
    echo "$(basename "$dev")" > "$driver/unbind"
    sleep 1
    echo "$(basename "$dev")" > "$driver/bind"
    for i in $(seq 50); do [ -e "/sys/class/udc/$UDC" ] && break; sleep 0.1; done
    ${lib.optionalString (cfg.role == "peripheral") ''
      for role in /sys/class/usb_role/*/role; do echo device > "$role"; done
    ''}
    echo "$UDC" > "$G/UDC"
  '';
in
{
  options.nixmo.usbGadget = {
    enable = lib.mkEnableOption "USB composite gadget (the phone appears as one or more USB devices on a host)";

    vendorId = lib.mkOption {
      type = lib.types.str;
      default = "18D1"; # Google
      description = "USB vendor ID (hex, without 0x prefix).";
    };

    productId = lib.mkOption {
      type = lib.types.str;
      default = "4A23"; # Generic Google serial-ish
      description = "USB product ID (hex, without 0x prefix).";
    };

    manufacturer = lib.mkOption {
      type = lib.types.str;
      default = "NixMo";
      description = "USB gadget manufacturer string.";
    };

    product = lib.mkOption {
      type = lib.types.str;
      default = "NixMo composite gadget";
      description = "USB gadget product string.";
    };

    serialNumber = lib.mkOption {
      type = lib.types.str;
      default = "0123456789";
      description = "USB gadget serial number string.";
    };

    gadgetName = lib.mkOption {
      type = lib.types.str;
      default = "g1";
      description = "Name of the configfs gadget directory.";
    };

    configurationName = lib.mkOption {
      type = lib.types.str;
      default = "NixMo composite configuration";
      description = "Composite configuration string presented to the host.";
    };

    otgSwitch = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Write 1 to /sys/module/dwc3_msm/parameters/otg_switch before attaching
        the gadget. Required on some older Qualcomm devices (dwc3-msm glue
        driver) for the UDC to appear. Not needed -- and the sysfs path won't
        even exist -- on newer devices using the mainline dwc3-qcom glue
        driver, where the UDC appears on its own.
      '';
    };

    dualRole = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Load the host-side USB stack (xHCI, usbcore, usbhid, usb_storage) in
        addition to the gadget drivers, so the kernel is able to drive real
        host mode if the Type-C/UCSI hardware negotiates it for an attached
        OTG peripheral. This module does not itself react to that happening
        -- see the module header comment -- it only makes sure the drivers
        are present.
      '';
    };

    role = lib.mkOption {
      type = lib.types.enum [ "peripheral" "host" "auto" ];
      default = "peripheral";
      description = ''
        USB role to set once at gadget-creation time.
          - peripheral: phone appears as a USB device to a host (default).
          - host: phone acts as USB host for keyboards/mice/Ethernet/etc.
          - auto: do not write a role at all; use whatever the Type-C/UCSI
            driver's own default is.

        This is only ever written once, at boot -- it is not re-applied if
        the hardware later changes role on its own.
      '';
    };

    functions = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule {
        options = {
          type = lib.mkOption {
            type = lib.types.enum (lib.attrNames functionModules);
            description = "Gadget function type (acm, ecm, rndis, mass_storage, ffs, ...).";
          };
          instance = lib.mkOption {
            type = lib.types.str;
            default = "usb0";
            description = "Function instance name. Must be unique per type.";
          };
        };
      });
      default = [ { type = "acm"; instance = "usb0"; } ];
      description = ''
        List of USB gadget functions to expose in the composite configuration.
        The default is a single CDC/ACM serial console on /dev/ttyGS0.
      '';
    };

    qualcommIpa = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Activate the Qualcomm IPA (IP Packet Accelerator) before attaching the
        gadget.  mobile-nixos-spacewar's stage-1 gadget task writes 1 to
        /dev/ipa when the rndis function is enabled; enabling this option
        reproduces the same quirk in the NixMo gadget setup.
      '';
    };

    consoleAutologin = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Start a getty on /dev/ttyGS0 and auto-login as the console user.
        Useful for headless recovery/development. Requires an acm function.
      '';
    };

    reattachOnReplug = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        When a computer (an SDP or CDP port) is plugged in and the gadget
        doesn't attach within five seconds, rebind the USB controller's
        driver and attach the gadget again. For controllers that miss the cable coming back after
        an unplug.
      '';
    };

    consoleUser = lib.mkOption {
      type = lib.types.str;
      default = "root";
      description = "User to auto-login on the gadget serial console.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.consoleUser != "";
        message = "nixmo.usbGadget.consoleUser must not be empty.";
      }
      {
        assertion = !cfg.consoleAutologin || hasAcm;
        message = "nixmo.usbGadget.consoleAutologin requires an acm function in functions.";
      }
    ];

    # boot.initrd.systemd.services.<name>.serviceConfig.ExecStart does NOT
    # get its referenced store path auto-included in the initrd -- that only
    # happens for the convenience `script` option. A raw ExecStart string
    # must be listed here explicitly, or the initrd's minimal root simply
    # won't have the file: systemd fails with "Unable to locate executable
    # ...: No such file or directory" (status=203/EXEC), silently, since
    # Type=oneshot + Restart=no means it never retries. storePaths copies
    # the full runtime closure, so this also pulls in bash and everything
    # the script itself references.
    boot.initrd.systemd.storePaths = [ gadgetScript ];

    # configfs mount required to create the gadget in userspace.
    # NixOS already mounts /sys/kernel/config in many configurations,
    # but be explicit so the gadget service can rely on it.
    boot.specialFileSystems."/sys/kernel/config" = lib.mkIf
      (config.fileSystems."/sys/kernel/config" or null == null)
      {
        device = "configfs";
        fsType = "configfs";
        options = [ "nosuid" "noexec" "nodev" ];
      };

    # Pull in the gadget core plus the function drivers actually used.
    # For dual-role controllers also load the host-side xHCI driver so
    # USB-C keyboards/mice/Ethernet/storage work when the hardware switches.
    boot.kernelModules = [ "libcomposite" ] ++ enabledModules ++ [ "dwc3" "dwc3_msm" "dwc3_qcom" ]
      ++ lib.optionals cfg.dualRole [ "xhci_hcd" "xhci_plat_hcd" "usbcore" "usbhid" "usb_storage" ];

    # Make sure the drivers are available in the initrd in case we want to
    # start the console very early (future extension).
    boot.initrd.availableKernelModules = [ "libcomposite" ] ++ enabledModules ++ [ "dwc3" "dwc3_msm" "dwc3_qcom" ]
      ++ lib.optionals cfg.dualRole [ "xhci_hcd" "xhci_plat_hcd" "usbhid" "usb_storage" ];

    # Force-load gadget function drivers and the DWC3 controller in the initrd
    # so the UDC appears before the gadget service runs.  libcomposite alone
    # is not enough; each function driver must be present when its configfs
    # directory is created, and dwc3_msm/dwc3_qcom are what expose the UDC on
    # Qualcomm devices (different kernel versions name the glue driver
    # differently).
    boot.initrd.kernelModules = [ "libcomposite" ] ++ enabledModules ++ [ "dwc3" "dwc3_msm" "dwc3_qcom" ]
      ++ lib.optionals cfg.dualRole [ "xhci_hcd" "xhci_plat_hcd" "usbhid" "usb_storage" ];

    # Create the gadget in the systemd-based initrd, before switch-root.
    # This matches mobile-nixos-spacewar's stage-1 Ruby gadget task running
    # before its SwitchRoot target.
    boot.initrd.systemd.services.usb-gadget-initrd = {
      description = "Create USB composite gadget in initrd";
      wantedBy = [ "initrd.target" ];
      after = [ "systemd-modules-load.service" "sys-kernel-config.mount" ];
      # Do not *require* the mount unit: in some initrds configfs is mounted by
      # the initrd setup scripts rather than as a systemd unit, and the gadget
      # script itself mounts it if needed.
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${gadgetScript}";
        Environment = [ "U_NIXOS_USB_GADGET_DEFER=1" ];
      };
    };

    # Stage-2 fallback: only needed if the initrd attempt deferred because
    # the UDC wasn't ready yet. The script is idempotent (exits immediately
    # if the gadget from the initrd is already attached), and this is a
    # one-shot boot-time service, not something re-triggered later.
    systemd.services.usb-gadget = {
      description = "Attach USB composite gadget";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-modules-load.service" "sys-kernel-config.mount" "usb-gadget-initrd.service" ];

      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${gadgetScript}";
      };
    };

    systemd.services.usb-gadget-reattach = lib.mkIf cfg.reattachOnReplug {
      description = "Re-attach the USB gadget after a cable is plugged in";
      after = [ "usb-gadget.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${reattachScript}";
      };
    };
    # A cable plugged in while suspended: its udev event can come and go
    # before the system is awake again, so check after every resume too.
    powerManagement.resumeCommands = lib.mkIf cfg.reattachOnReplug ''
      ${config.systemd.package}/bin/systemctl --no-block start usb-gadget-reattach.service
    '';
    services.udev.extraRules = lib.mkIf cfg.reattachOnReplug ''
      SUBSYSTEM=="power_supply", ATTR{type}=="USB", ATTR{online}=="1", TAG+="systemd", ENV{SYSTEMD_WANTS}+="usb-gadget-reattach.service"
    '';

    # Provide a login console on the gadget serial port.
    # Binds to the ttyGS0 device so the getty only starts once the ACM function
    # has been created, and stops/respawns when the gadget is detached.
    # We use a dedicated unit name rather than overriding serial-getty@ttyGS0 so
    # that NixOS's default serial getty template does not also claim the port.
    systemd.services."usb-gadget-console@ttyGS0" = lib.mkIf (cfg.consoleAutologin && hasAcm) {
      enable = true;
      wantedBy = [ "getty.target" ];
      bindsTo = [ "dev-ttyGS0.device" ];
      after = [ "dev-ttyGS0.device" "systemd-modules-load.service" "sys-kernel-config.mount" "usb-gadget.service" ];
      serviceConfig = {
        ExecStart = [
          ""
          "${pkgs.util-linux}/sbin/agetty --autologin ${cfg.consoleUser} --keep-baud 115200,38400,9600 ttyGS0 vt100"
        ];
        Restart = "always";
        # NixOS's getty template already configures TTYPath; set it explicitly
        # for our custom unit.
        TTYPath = "/dev/ttyGS0";
        TTYReset = true;
        TTYVHangup = true;
        KillMode = "process";
      };
    };

    # Disable the default NixOS serial getty on ttyGS0 when our gadget console is
    # managing it, so the two units do not fight over the same TTY.
    systemd.services."serial-getty@ttyGS0".enable = lib.mkIf (cfg.consoleAutologin && hasAcm) false;

    # NOTE: there used to be an environment.etc."securetty" entry here, meant to
    # let root log in on ttyGS0.  NixOS does not wire up pam_securetty in any
    # PAM stack, so nothing ever read that file.  Worse, it *replaced* the file
    # rather than appending, so had anything read it, root would have been
    # restricted to ttyGS0 and locked out of the device's own console.
  };
}
