# modules/modem-time.nix
# Clock and time zone from the cellular network (NITZ), the way Android
# does it: a phone with a SIM then has the right time and zone at boot
# before any NTP server is reachable, and follows the zone while travelling.
#
# The network sends UTC time and the local UTC offset (with DST), not a
# zone name. The zone is picked from the offset and the country of the
# serving network (the MCC of its operator code): the current zone if it
# fits, otherwise the most populous zone of that country (Android's order)
# with that offset right now. See modem-time.sh.
#
# Without a SIM, or on towers of a network that won't register the phone
# (limited service), there is no network time; the country of the network
# the modem camps on still sets the zone if the country has only one.
#
# The clock is only set while NTP (systemd-timesyncd) hasn't synchronized
# it; NTP is more precise once there is a data connection.
{ config, lib, pkgs, ... }:

let
  cfg = config.nixmo.modemTime;

  # Android's country -> zones table, most populous zone first (Apache-2.0).
  # Only its order is used: its tzdata (2025a) predates e.g. Canada's 2026
  # changes, so offsets and the zone list come from pkgs.tzdata.
  androidTzlookup = pkgs.fetchurl {
    name = "android-tzlookup.xml.b64";
    url = "https://android.googlesource.com/platform/system/timezone/+/0470df3d38d8e08932ebbe08b3d8ec9bbdcd403f/output_data/android/tzlookup.xml?format=TEXT";
    hash = "sha256-p037qyZ5cB9vu3PeYRjMdgbO5Hx8djJziZgkc/BlhLU=";
  };

  # "<mcc> <zone> <zone>...": the zones of each MCC's country, in Android's
  # population order, then any zone only tzdata's zone.tab has. Countries
  # from the provider database NetworkManager and ModemManager already use;
  # an MCC listed under several countries goes to the one with most
  # networks (234: gb, not the Channel Islands).
  zoneTable = pkgs.runCommand "nixmo-mcc-zones"
    {
      nativeBuildInputs = [ pkgs.buildPackages.python3 ];
      providers = "${pkgs.mobile-broadband-provider-info}/share/mobile-broadband-provider-info/serviceproviders.xml";
      zonetab = "${pkgs.tzdata}/share/zoneinfo/zone.tab";
    } ''
    base64 -d ${androidTzlookup} > tzlookup.xml
    python3 - "$providers" tzlookup.xml "$zonetab" > $out <<'EOF'
    import collections, sys, xml.etree.ElementTree as ET
    providers, tzlookup, zonetab = sys.argv[1:]

    countries = collections.defaultdict(collections.Counter)
    for country in ET.parse(providers).getroot().iter("country"):
        for network in country.iter("network-id"):
            countries[network.get("mcc")][country.get("code").lower()] += 1

    tzdata = collections.defaultdict(list)
    for line in open(zonetab):
        if not line.startswith("#"):
            code, _, zone = line.split("\t")[:3]
            tzdata[code.lower()].append(zone.strip())

    android = collections.defaultdict(list)
    for country in ET.parse(tzlookup).getroot().iter("country"):
        android[country.get("code").lower()] = [i.text for i in country.iter("id")]

    for mcc in sorted(countries):
        code = countries[mcc].most_common(1)[0][0]
        known = tzdata[code]
        ordered = [z for z in android[code] if z in known]
        ordered += [z for z in known if z not in ordered]
        if ordered:
            print(mcc, *ordered)
    EOF
  '';

  script = pkgs.writeShellApplication {
    name = "nixmo-modem-time";
    runtimeInputs = with pkgs; [
      modemmanager
      libqmi
      jq
      glib # gdbus
      coreutils
      gawk
      gnugrep
      gnused
      config.systemd.package
    ];
    text = builtins.readFile ./modem-time.sh;
  };
in
{
  options.nixmo.modemTime = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.networking.modemmanager.enable;
      defaultText = lib.literalExpression "config.networking.modemmanager.enable";
      description = "Set the clock and time zone from the cellular network.";
    };

    setClock = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Set the clock from the network's time while NTP hasn't
        synchronized it.
      '';
    };

    setTimeZone = lib.mkOption {
      type = lib.types.bool;
      default = config.time.timeZone == null;
      defaultText = lib.literalExpression "config.time.timeZone == null";
      description = ''
        Switch the time zone (timedatectl set-timezone) to one matching the
        network's UTC offset in the serving network's country. Needs
        `time.timeZone = null`, which leaves /etc/localtime to timedated.
      '';
    };

    qmiDevice = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "qrtr://0";
      description = ''
        QMI device to ask when ModemManager has no modem, which is the case
        without a SIM. In limited service (towers of a network that won't
        register the phone) there is no network time, but the country of
        the network is known, enough for the time zone of a country with
        only one. Set by `nixmo.qualcommModem`.
      '';
    };

    interval = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3600;
      description = ''
        Seconds between checks without a ModemManager signal. Changes of
        modem, registration or operator trigger a check right away; this
        catches a zone border crossed on the same operator, which changes
        none of them.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = cfg.setTimeZone -> config.time.timeZone == null;
      message = ''
        nixmo.modemTime.setTimeZone needs time.timeZone = null: with a
        fixed time.timeZone, /etc/localtime is managed by NixOS.
      '';
    }];

    systemd.services.nixmo-modem-time = {
      description = "Clock and time zone from the cellular network";
      wantedBy = [ "multi-user.target" ];
      wants = [ "ModemManager.service" ];
      after = [ "ModemManager.service" "systemd-timedated.service" ];
      environment = {
        ZONE_TABLE = zoneTable;
        TZDIR = "${pkgs.tzdata}/share/zoneinfo";
        QMI_DEVICE = lib.optionalString (cfg.qmiDevice != null) cfg.qmiDevice;
        # A clock before tzdata's release year is unset, not a time to
        # choose a zone by.
        MIN_YEAR = lib.substring 0 4 pkgs.tzdata.version;
        INTERVAL = toString cfg.interval;
        SET_CLOCK = if cfg.setClock then "1" else "0";
        SET_TIMEZONE = if cfg.setTimeZone then "1" else "0";
      };
      serviceConfig = {
        ExecStart = lib.getExe script;
        Restart = "always";
        RestartSec = 30;
        # Root: setting the clock, and qmi-proxy only accepts root.
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectHome = true;
      };
    };
  };
}
