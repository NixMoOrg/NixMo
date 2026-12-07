# modules/qualcomm-modem.nix
# Qualcomm modem stack: qrtr transport, PD mapper, EFS/firmware servers,
# and ModemManager/QMI SIM selection.
#
# The modem runs as a separate remoteproc (mpss) that mainline loads and
# authenticates the same way as ADSP/CDSP (CONFIG_QCOM_Q6V5_PAS -- no
# separate MSS driver needed on this SoC generation). Once running, it talks
# to userspace over AF_QIPCRTR (qrtr) rather than FastRPC, for QMI control
# (ModemManager) and to fetch its EFS/NV calibration data and firmware
# update files.
#
# Ported from kurtmorris/mobile-nixos-spacewar's
# modules/quirks/qualcomm/sdm845-modem.nix (which, despite the name, also
# covers SM7325 via mobile.quirks.qualcomm.sm7325-modem -- that's the
# variant this module follows: rmtfs reads raw EFS partitions directly and
# pd-mapper is required). Adapted to NixMo's module namespace, and to use
# the upstream-maintained systemd units (qrtr/pd-mapper/rmtfs/tqftpserv all
# build and install their own .service files when built against systemd via
# pkg-config) instead of reimplementing ExecStart lines by hand.
#
# Usage in a device.nix:
#
#   nixosModule = { config, pkgs, lib, ... }: {
#     imports = [ ../../modules/qualcomm-modem.nix ];
#     nixmo.qualcommModem.enable = true;
#   };
#
{ config, lib, pkgs, ... }:

let
  cfg = config.nixmo.qualcommModem;

  # pd-mapper/tqftpserv expect device firmware at a stable, non-store path
  # (their FIRMWARE_BASE is a compile-time #define -- see
  # pkgs/pd-mapper/pd-mapper-firmware-path.diff and
  # pkgs/tqftpserv/tqftpserv-firmware-path.diff). mobile-nixos rebuilds an
  # uncompressed copy of hardware.firmware here because it compresses
  # firmware by default; NixMo already forces
  # hardware.firmwareCompression = "none" (modules/mobile-defaults.nix), so
  # config.hardware.firmware is already uncompressed and this just needs to
  # publish it at a stable path.
  uncompressedFirmwareShare = pkgs.runCommand "qcom-modem-uncompressed-firmware-share" { } ''
    mkdir -p "$out/share"
    ln -s "${config.hardware.firmware}/lib/firmware" "$out/share/uncompressed-firmware"
  '';
in
{
  options.nixmo.qualcommModem = {
    enable = lib.mkEnableOption "Qualcomm modem stack (qrtr, pd-mapper, rmtfs, tqftpserv, ModemManager)";

    pdMapper = lib.mkOption {
      type = lib.types.enum [ "kernel" "userspace" ];
      default = "kernel";
      description = ''
        Which Protection Domain mapper answers the remote processors'
        service-locator lookups. "kernel" uses the in-kernel qcom_pd_mapper
        (CONFIG_QCOM_PD_MAPPER, Linux 6.12+), which has built-in domain
        tables per SoC and is started by the remoteproc driver before each
        DSP boots. "userspace" runs the pd-mapper daemon instead, for kernels
        without it or SoCs missing from its table. Never run both: two
        locators registered at once left the ADSP occasionally stalled before
        it joined QRTR on a Nothing Phone (1), taking audio and the battery
        (charger PD) down with it until the ADSP was restarted.
      '';
    };

    volte.enable = lib.mkEnableOption ''
      81voltd, the IMS Data service the modem uses to have its IMS (VoLTE)
      PDN brought up through ModemManager. Whether calls then go over VoLTE
      also depends on the modem's carrier configuration (MBN)'';
  };

  config = lib.mkIf cfg.enable {
    networking.modemmanager.enable = lib.mkDefault true;

    # Two fixes from ModemManager main, not yet in a release:
    #
    # - 1.24.2 calls a freed transaction's completion function when a
    #   netlink reply arrives (src/mm-netlink.c), which it uses to set up
    #   and tear down the QMAP links of SoC modems. It crashed in
    #   netlink_messages_cb on connects and disconnects, every couple of
    #   hours on a Nothing Phone (1).
    # - Stopping it with more than one multiplexed bearer connected (data
    #   and the IMS PDN, with VoLTE) failed an assertion in
    #   mm_iface_modem_count_bearers.
    #
    # Only the daemon is replaced: everything else keeps linking nixpkgs'
    # libmm-glib, which neither fix touches.
    networking.modemmanager.package = lib.mkDefault (pkgs.modemmanager.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [
        (pkgs.fetchpatch {
          name = "netlink-fix-use-after-free-calling-completion_fn.patch";
          url = "https://gitlab.freedesktop.org/mobile-broadband/ModemManager/-/commit/9317cbc4702c7d6283e42a498cd9812e19eeccf3.patch";
          hash = "sha256-xAFZX9LjkKpqDnIxssMkUSKzA02rlufwzNIgHrkt2Aw=";
        })
        (pkgs.fetchpatch {
          name = "base-manager-fix-cleanup-of-multiplexed-bearers.patch";
          url = "https://gitlab.freedesktop.org/mobile-broadband/ModemManager/-/commit/0edcb916ad2b7267caf73bbd9a31e46da0727a00.patch";
          hash = "sha256-77CkwOWXsiB+1VVID6c0/CSel9IA9UDHarJzhfMygJI=";
        })
      ];
    }));

    # The modem asks the application processor for its IMS connection over
    # QMI service 770 on QRTR; 81voltd answers through ModemManager.
    # Upstream's unit orders itself after a non-existent
    # ModemManager.target and doesn't restart, so it's defined here.
    systemd.services."81voltd" = lib.mkIf cfg.volte.enable {
      description = "IMS Data service on QMI/QRTR (VoLTE)";
      wants = [ "ModemManager.service" ];
      after = [ "ModemManager.service" "qrtr-ns.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        ExecStart = lib.getExe pkgs."81voltd";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

    # ModemManager's unit has Requires=polkit.service, so whenever a
    # `nixos-rebuild switch` restarts polkit (most do), systemd stops
    # ModemManager too, and only polkit gets started again: no calls,
    # texts or mobile data until something else starts ModemManager (seen
    # for two hours on a Nothing Phone (1)). Have polkit bring it back.
    systemd.services.polkit.upholds = lib.mkIf config.networking.modemmanager.enable [
      "ModemManager.service"
    ];

    # By default ModemManager removes every modem when the system suspends
    # and probes again on resume. The SoC modem over QRTR is not found
    # again ("qcom-soc: not supported by any plugin"), so after the first
    # suspend there were no calls or texts until ModemManager restarted.
    # Quick mode keeps the modem: on suspend it only switches it to terse
    # mode (only call and SMS indications wake the phone), on resume it
    # re-syncs its state. The modem keeps running across suspend anyway.
    systemd.services.ModemManager.serviceConfig.ExecStart = [
      ""
      "${config.networking.modemmanager.package}/sbin/ModemManager --test-quick-suspend-resume"
    ];

    # ModemManager drops the modem without a SIM; modem-time.nix then still
    # reads the camped network's country over QMI.
    nixmo.modemTime.qmiDevice = lib.mkDefault "qrtr://0";

    environment.systemPackages = [ uncompressedFirmwareShare ];

    # qrtr, pd-mapper, rmtfs and tqftpserv all build and install their own
    # systemd units (see the packages' meson.build/Makefile `install`
    # targets), but systemd.packages only makes those unit files
    # available -- it does NOT enable them. NixOS ships a global systemd
    # preset policy of disable-all (unlike upstream systemd, which
    # presets enable-by-default from each unit's own [Install] section),
    # so a package's bundled `WantedBy=` is inert here unless something
    # explicitly pulls the unit in. Confirmed on-device: `systemctl
    # is-enabled` reported all four as "linked" (present, not enabled),
    # and pd-mapper/tqftpserv/qrtr-ns all sat inactive at boot -- silently
    # breaking modem bring-up (ModemManager stuck unable to leave QMI
    # operating mode 'offline', 'DeviceNotReady' on every attempt to go
    # online, most likely from the modem's sub-services never completing
    # Protection Domain registration with pd-mapper). rmtfs was the only
    # one that actually ran, and only incidentally, because
    # msm-modem-uim-selection below directly `requires` it.
    systemd.packages = with pkgs; [
      qrtr
      rmtfs
      tqftpserv
    ] ++ lib.optional (cfg.pdMapper == "userspace") pd-mapper;

    systemd.services.qrtr-ns.wantedBy = [ "multi-user.target" ];
    systemd.services.pd-mapper = lib.mkIf (cfg.pdMapper == "userspace") {
      wantedBy = [ "multi-user.target" ];
    };
    systemd.services.tqftpserv.wantedBy = [ "multi-user.target" ];
    systemd.services.rmtfs.wantedBy = [ "multi-user.target" ];

    # rmtfs ships two alternative units: rmtfs.service (-P, reads the raw
    # EFS partitions directly -- what we want) and rmtfs-dir.service (-o
    # /var/lib/rmtfs, a directory that doesn't exist on this system). Both
    # have [Install] sections and systemd.packages would enable both,
    # which would race for the same qrtr service/shared memory.
    systemd.services.rmtfs-dir.enable = false;

    # Every QMI call here can fail with a transient "Transaction timed out"
    # if issued before the modem remoteproc/UIM stack has actually finished
    # coming up -- and how long that takes is not fixed (observed anywhere
    # from well under a minute to well over two, boot to boot -- cold vs.
    # warm firmware state, among other things, changes bring-up time
    # unpredictably). The retry loop is therefore the permanent mechanism
    # here, not a stopgap to be replaced by a fixed `sleep` once bring-up
    # time "settles" -- there's no single boot-to-boot-stable number to
    # sleep for. It still logs how many retries (i.e. how many seconds)
    # each stage took, so real bring-up numbers accumulate in the journal
    # across boots -- see journalctl -u msm-modem-uim-selection for the
    # "ready after N retries" lines this logs; that data could motivate a
    # short static delay *before* the first attempt (to cut down on
    # retry-loop noise on the common case) without removing the retry loop
    # itself, which still needs to cover the slow-boot tail.
    systemd.services.msm-modem-uim-selection = {
      description = "Select UIM/SIM provisioning session for the modem";
      requires = [ "rmtfs.service" "qrtr-ns.service" ]
        ++ lib.optional (cfg.pdMapper == "userspace") "pd-mapper.service";
      after = [ "rmtfs.service" "qrtr-ns.service" ]
        ++ lib.optional (cfg.pdMapper == "userspace") "pd-mapper.service";
      before = [ "ModemManager.service" ];
      wantedBy = [ "ModemManager.service" ];
      path = with pkgs; [ libqmi gawk gnugrep coreutils ];
      script = ''
        QMICLI_MODEM="qmicli --silent -pd qrtr://0"
        MAX_RETRIES=150

        log() {
          echo "msm-modem-uim-selection: $*"
        }

        # Retries $@ (silencing its own stdout/stderr per attempt) up to
        # MAX_RETRIES times, one second apart, logging how many retries it
        # took. Used for calls whose output we don't need to parse.
        retry() {
          local desc="$1"; shift
          local count=0
          until "$@" > /dev/null 2>&1; do
            count=$((count+1))
            if [ "$count" -ge "$MAX_RETRIES" ]; then
              log "$desc: giving up after $count retries"
              return 1
            fi
            sleep 1
          done
          log "$desc: ready after $count retries"
          return 0
        }

        retry "uim-noop (modem QMI reachable)" $QMICLI_MODEM --uim-noop || exit 2

        count=0
        while :; do
          QMI_CARDS=$($QMICLI_MODEM --uim-get-card-status 2>/dev/null)
          if printf "%s" "$QMI_CARDS" | grep -Fq "Card state: 'present'"; then
            log "uim-get-card-status (SIM present): ready after $count retries"
            break
          fi
          count=$((count+1))
          if [ "$count" -ge "$MAX_RETRIES" ]; then
            log "uim-get-card-status (SIM present): giving up after $count retries"
            exit 3
          fi
          sleep 1
        done

        # Deliberately not deactivating an existing primary-gw session
        # first. That used to run unconditionally whenever any session
        # already existed (as a defensive reset-before-reconfigure), but
        # on this modem it hangs and times out every single retry,
        # regardless of whether the existing session is already correct --
        # confirmed live via qmicli: with a session already correctly on
        # slot 1, `--uim-change-provisioning-session=activate=no,...` failed
        # 150/150 retries with "Transaction timed out", while going
        # straight to `activate=yes` for the present slot succeeded
        # immediately ("Successfully changed provisioning session"), no
        # prior deactivation needed.
        FIRST_PRESENT_SLOT=$(printf "%s" "$QMI_CARDS" | grep "Card state: 'present'" -m1 -B1 | head -n1 | cut -c7-7)
        FIRST_PRESENT_AID=$(printf "%s" "$QMI_CARDS" | grep "usim (2)" -m1 -A3 | tail -n1 | awk '{print $1}')

        retry "uim-change-provisioning-session (activate slot=$FIRST_PRESENT_SLOT)" \
          $QMICLI_MODEM --uim-change-provisioning-session="slot=$FIRST_PRESENT_SLOT,activate=yes,session-type=primary-gw-provisioning,aid=$FIRST_PRESENT_AID" \
          || exit 4
      '';
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # The retry loop above (MAX_RETRIES per stage) is the intended
        # single source of truth for how long to wait before giving up.
        # Without this, NixOS's systemd default TimeoutStartSec (90s)
        # would SIGTERM the service well before that budget is exhausted,
        # silently truncating retries and the bring-up data they log.
        TimeoutStartSec = "infinity";
      };
    };
  };
}
