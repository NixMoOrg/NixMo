{ config, lib, pkgs, ... }:

let
  cfg = config.nixmo.phosh;
in
{
  options.nixmo.phosh = {
    enable = lib.mkEnableOption "Phosh phone shell";

    user = lib.mkOption {
      type = lib.types.str;
      description = "User to run Phosh as.";
      example = "nixos";
    };
  };

  config = lib.mkIf cfg.enable {

    nixpkgs.config.permittedInsecurePackages = [
      "olm-3.2.16"
    ];

    # Phosh itself: greeter-free login on tty1 via a plain systemd service +
    # PAM "login" (a normal, unrestricted session -- no greetd session-class
    # complications), XDG_CURRENT_DESKTOP, portals, PAM, gnome.core-shell,
    # feedbackd, and (as of nixos-unstable 2026-08-11) ibus's Wayland
    # frontend for a working on-screen keyboard, are all handled by NixOS's
    # own upstream services.xserver.desktopManager.phosh module now. We used
    # to hand-roll all of this via greetd; that module is actively
    # maintained and already fixes bugs we hit ourselves, so defer to it.
    services.xserver.desktopManager.phosh = {
      enable = true;
      user = cfg.user;
      group = config.users.users.${cfg.user}.group;
      phocConfig.outputs."DSI-1".scale = 2;
    };

    # The phosh desktop-manager module ships its own phosh-portals.conf
    # (via xdg.portal.configPackages = [ pkgs.phosh ]), but that file only
    # lands in $XDG_DATA_DIRS (under /run/current-system/sw/share). The
    # gnome-session package -- pulled in by services.gnome.core-shell,
    # which the phosh module also enables -- bundles its OWN
    # gnome-portals.conf under its own share dir, which sorts earlier in
    # $XDG_DATA_DIRS than /run/current-system/sw/share. xdg-desktop-portal
    # merges every discovered *-portals.conf's "default" preference into a
    # single fallback chain in discovery order, so gnome-session's
    # default=gnome;gtk silently wins every interface phosh-portals.conf
    # only sets via "default" (FileChooser, Access, Screenshot, Usb, etc)
    # -- confirmed live via `xdg-desktop-portal -v` logs showing "Using
    # gnome.portal for org.freedesktop.impl.portal.FileChooser" despite
    # XDG_CURRENT_DESKTOP correctly listing Phosh first, and reproduced
    # end-to-end as "Dismissed by user" when importing a pass in Passes
    # (its GTK file-chooser portal call silently got routed to GNOME's
    # portal backend, which has no working delegate under Phosh and fails
    # immediately instead of showing a picker).
    #
    # xdg.portal.config writes to /etc/xdg/xdg-desktop-portal/, which is
    # searched well before $XDG_DATA_DIRS (see portals.conf(5)), so
    # restating phosh-portals.conf's own preferences here structurally
    # can't be shadowed by gnome-session's bundled file regardless of
    # store-path ordering.
    xdg.portal.config.phosh = {
      default = [ "phrosh" "phosh" "gtk" ];
      "org.freedesktop.impl.portal.Access" = [ "phosh-shell" ];
      "org.freedesktop.impl.portal.Background" = [ "none" ];
      "org.freedesktop.impl.portal.Clipboard" = [ "none" ];
      "org.freedesktop.impl.portal.GlobalShortcuts" = [ "none" ];
      "org.freedesktop.impl.portal.InputCapture" = [ "none" ];
      "org.freedesktop.impl.portal.RemoteDesktop" = [ "none" ];
      "org.freedesktop.impl.portal.ScreenCast" = [ "wlr" ];
      "org.freedesktop.impl.portal.Screenshot" = [ "gtk" "wlr" ];
      "org.freedesktop.impl.portal.Secret" = [ "gnome-keyring" ];
      "org.freedesktop.impl.portal.Usb" = [ "none" ];
    };

    # Separately: phosh runs on a bare getty (PAMName=login), not a
    # display manager, so nothing primes the systemd --user manager's
    # activation environment with XDG_CURRENT_DESKTOP before the session
    # starts (a display manager like GDM normally does this as part of
    # opening the PAM session). gnome-session (which phosh's session
    # actually runs under, via services.gnome.core-shell) does push
    # XDG_CURRENT_DESKTOP into systemd --user itself, but graphical-
    # session.target has no ordering dependency forcing it to wait for
    # that -- confirmed live: xdg-desktop-portal.service's own
    # /proc/PID/environ had no XDG_CURRENT_DESKTOP at all on a stock boot,
    # because it started before gnome-session finished its environment
    # push. gnome-session-initialized.target is gnome-session's own
    # "environment and pre-session setup is done" signal
    # (gnome-session-signal-init.service), so ordering after it closes the
    # race for every unit gated on graphical-session.target, not just the
    # portal.
    systemd.user.targets.graphical-session = {
      wants = [ "gnome-session-initialized.target" ];
      after = [ "gnome-session-initialized.target" ];
    };

    # Create ~/.config/user-dirs.dirs (XDG_PICTURES_DIR and friends) at
    # login. GNOME gets this from gnome-session's autostart, which this
    # session doesn't run; without it a fresh home has no special dirs and
    # Snapshot fails every capture with "Could not find XDG_PICTURES_DIR"
    # (seen on the Nothing Phone (1) after a reflash). The package's user
    # unit is WantedBy=graphical-session-pre.target, which phosh reaches.
    systemd.packages = [ pkgs.xdg-user-dirs ];
    systemd.user.services.xdg-user-dirs.wantedBy = [ "graphical-session-pre.target" ];

    # Enable Graphics
    hardware.graphics.enable = true;

    # Enable Audio
    services.pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true;
      pulse.enable = true;   # PulseAudio compatibility for most apps
      jack.enable = true;    # optional
    };

    security.rtkit.enable = true;

    # Enable NetworkManager
    networking.networkmanager = {
      enable = true;
      wifi.powersave = false;  # optional, often helps stability on phones
    };

    # Enable Bluetooth
    hardware.bluetooth = {
      enable = true;
      powerOnBoot = true;
    };

    # Extra mobile apps beyond what the phosh module itself installs
    # (phoc, phosh, stevia).
    environment.systemPackages = [
      pkgs.phosh-mobile-settings
    ];

    # Make sure the user can access feedbackd (enabled by the phosh module).
    users.users.${cfg.user}.extraGroups = lib.optional config.programs.feedbackd.enable "feedbackd";
  };
}
