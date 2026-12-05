# nixmo-modem-time: set the clock and time zone from the cellular network.
#
# Environment (set by modules/modem-time.nix):
#   ZONE_TABLE    "<mcc> <zone>..." lines, each country's zones most
#                 populous first
#   TZDIR         tzdata's zoneinfo
#   QMI_DEVICE    QMI device to ask when ModemManager has no modem (it
#                 drops one without a SIM); empty for none
#   MIN_YEAR      the clock is trusted for zone choices from this year on
#   INTERVAL      seconds between checks without a ModemManager signal
#   SET_CLOCK     1: set the clock while NTP hasn't synchronized it
#   SET_TIMEZONE  1: switch the time zone to one that matches the network

: "${INTERVAL:=3600}" "${SET_CLOCK:=1}" "${SET_TIMEZONE:=1}"
: "${QMI_DEVICE:=}" "${MIN_YEAR:=2026}"

# Log a message once, not again until a different one was logged.
last_message=""
log_once() {
  if [ "$*" != "$last_message" ]; then
    echo "$*"
    last_message="$*"
  fi
}

# Minutes east of UTC that zone $1 is at epoch $2.
zone_offset() {
  local z minutes
  z=$(TZ="$1" date -d "@$2" +%z) || return 1
  minutes=$((10#${z:1:2} * 60 + 10#${z:3:2}))
  if [ "${z:0:1}" = - ]; then
    minutes=$((-minutes))
  fi
  echo "$minutes"
}

# 1 if zone $1 is on daylight saving time at epoch $2, else 0: its offset
# is above the one it has half a year before or after.
zone_dst() {
  local now before after
  now=$(zone_offset "$1" "$2")
  before=$(zone_offset "$1" $(($2 - 15778800)))
  after=$(zone_offset "$1" $(($2 + 15778800)))
  if ((now > before || now > after)); then echo 1; else echo 0; fi
}

# Whether zone $1 has the network's UTC offset $3 at epoch $2 and, when $4
# is set, the network's DST state $4.
zone_fits() {
  [ "$(zone_offset "$1" "$2")" = "$3" ] \
    && { [ -z "$4" ] || [ "$(zone_dst "$1" "$2")" = "$4" ]; }
}

# The zone for UTC offset $2 (minutes, including DST) and DST state $4
# (1, 0 or empty if the network didn't say) at epoch $1 in the country of
# MCC $3: the current zone when it fits (so a zone the user picked within
# the same offset stays), otherwise the most populous zone of that country
# that fits (America/Vancouver, not Cambridge_Bay, for UTC-7 in Canada).
# Zones matching the DST state too win (Los_Angeles over Phoenix for UTC-7
# in a US summer); if none does, the offset alone decides, since tzdata
# and the network can disagree on whether a permanent change is DST.
# Without a country, a fixed-offset Etc/GMT zone.
choose_zone() {
  local epoch=$1 offset=$2 mcc=$3 dst=$4 current zones zone hours strict
  current=$(timedatectl show -p Timezone --value)
  zones=$(awk -v m="$mcc" '$1 == m { for (i = 2; i <= NF; i++) print $i; exit }' "$ZONE_TABLE")
  if [ -n "$zones" ]; then
    for strict in "$dst" ""; do
      if grep -qxF "$current" <<<"$zones" \
        && zone_fits "$current" "$epoch" "$offset" "$strict"; then
        echo "$current"
        return
      fi
      for zone in $zones; do
        if zone_fits "$zone" "$epoch" "$offset" "$strict"; then
          echo "$zone"
          return
        fi
      done
    done
  fi
  if [ -n "$current" ] && zone_fits "$current" "$epoch" "$offset" ""; then
    echo "$current"
  elif ((offset % 60 == 0 && offset >= -720 && offset <= 840)); then
    # Etc/GMT's sign is inverted: Etc/GMT+7 is UTC-7.
    hours=$((-offset / 60))
    if ((hours == 0)); then
      echo UTC
    elif ((hours < 0)); then
      echo "Etc/GMT$hours"
    else
      echo "Etc/GMT+$hours"
    fi
  fi
}

# With only the country of MCC $2 known (no network time: limited service
# without a SIM or roaming agreement, or a network that doesn't send it):
# the current zone if it is one of the country's, otherwise the country's
# main zone if all its zones have the same UTC offset and DST state at
# epoch $1 (the UK, Japan). Nothing for a country whose zones differ: a
# guess like America/New_York for someone in Seattle is worse than the
# zone they had.
country_zone() {
  local now=$1 mcc=$2 current zones zone kind first=""
  current=$(timedatectl show -p Timezone --value)
  zones=$(awk -v m="$mcc" '$1 == m { for (i = 2; i <= NF; i++) print $i; exit }' "$ZONE_TABLE")
  [ -n "$zones" ] || return 0
  if grep -qxF "$current" <<<"$zones"; then
    echo "$current"
    return
  fi
  for zone in $zones; do
    kind="$(zone_offset "$zone" "$now") $(zone_dst "$zone" "$now")"
    if [ -z "$first" ]; then
      first=$kind
    elif [ "$kind" != "$first" ]; then
      return 0
    fi
  done
  head -n 1 <<<"$zones"
}

# Read what the network tells: its time into $epoch, its UTC offset
# (minutes, including DST) into $offset and whether that includes DST into
# $dst (1/0), all empty without network time; the MCC of the serving
# network, or in limited service of the network the modem camps on, into
# $mcc. Uses ModemManager's Time interface where the modem has one;
# ModemManager implements it only over AT commands, so for QMI modems
# without an AT port (Qualcomm SoC modems over QRTR) it asks the modem's
# NAS service directly, through the QMI port ModemManager uses, or
# $QMI_DEVICE when ModemManager has no modem.
read_network() {
  local modem info time_json operator current port device="" qmi date clock
  local mm_time=0
  epoch="" offset="" dst="" mcc=""
  modem=$(mmcli -L -J 2>/dev/null | jq -r '."modem-list"[0] // empty')
  if [ -n "$modem" ] && info=$(mmcli -m "$modem" -J 2>/dev/null); then
    if time_json=$(mmcli -m "$modem" --time -J 2>/dev/null); then
      mm_time=1
      operator=$(jq -r '.modem."3gpp"."operator-code" // empty' <<<"$info")
      mcc=${operator:0:3}
      current=$(jq -r '.modem.time.current // empty' <<<"$time_json")
      if [ -n "$current" ] && [ "$current" != -- ]; then
        epoch=$(date -d "$current" +%s) || epoch=""
      fi
      offset=$(jq -r '.modem.timezone.current // empty' <<<"$time_json")
      dst=$(jq -r '.modem.time."dst-offset" // empty' <<<"$time_json")
    else
      port=$(jq -r '.modem.generic.ports[]' <<<"$info" | awk '$2 == "(qmi)" { print $1; exit }')
      case $port in
        "") ;;
        qrtr*) device="qrtr://${port#qrtr}" ;;
        *) device="/dev/$port" ;;
      esac
    fi
  fi

  if [ "$mm_time" = 0 ]; then
    device=${device:-$QMI_DEVICE}
    if [ -z "$device" ]; then
      log_once "no modem"
      return 1
    fi
    if ! qmi=$(qmicli --device-open-proxy --device="$device" --nas-get-serving-system 2>&1); then
      log_once "QMI serving system from $device failed: $qmi"
      return 1
    fi
    mcc=$(awk '/Current PLMN:/ { plmn = 1; next }
      plmn && /MCC:/ { gsub(/[^0-9]/, "", $2); print $2; exit }' <<<"$qmi")
    if qmi=$(qmicli --device-open-proxy --device="$device" --nas-get-network-time 2>/dev/null); then
      date=$(sed -n "s/^[[:space:]]*3GPP Date:[[:space:]]*'\(.*\)'/\1/p" <<<"$qmi")
      clock=$(sed -n "s/^[[:space:]]*3GPP Time:[[:space:]]*'\(.*\)'/\1/p" <<<"$qmi")
      offset=$(sed -n "s/^[[:space:]]*3GPP Timezone Offset:[[:space:]]*'\(.*\)' minutes/\1/p" <<<"$qmi")
      dst=$(sed -n "s/^[[:space:]]*3GPP Daylight Saving Time Adjustment:[[:space:]]*'\(.*\)' hours/\1/p" <<<"$qmi")
      if [ -n "$date" ] && [ -n "$clock" ]; then
        epoch=$(date -u -d "$date $clock" +%s) || epoch=""
      fi
    fi
  fi

  if [ -z "$epoch" ] || ! [[ $offset =~ ^-?[0-9]+$ ]]; then
    offset=""
  fi
  case $dst in
    0) ;;
    [1-9]*) dst=1 ;;
    *) dst="" ;;
  esac
  if ! [[ $mcc =~ ^[0-9]{3}$ ]]; then
    mcc=""
  fi
  if [ -z "$epoch" ] && [ -z "$mcc" ]; then
    log_once "no network in range"
    return 1
  fi
}

# Returns 0 after using the network's time, 2 with only its country, 1
# without either.
sync_once() {
  local epoch offset dst mcc now zone current reason
  read_network || return 1

  if [ -n "$epoch" ] && [ "$SET_CLOCK" = 1 ] \
    && [ "$(timedatectl show -p NTPSynchronized --value)" != yes ]; then
    now=$(date +%s)
    if ((epoch - now > 2 || now - epoch > 2)); then
      if date -u -s "@$epoch" >/dev/null; then
        echo "clock set from the network: $(date -u '+%F %T') UTC (was $((now - epoch)) s off)"
      fi
    fi
  fi

  zone=""
  if [ "$SET_TIMEZONE" = 1 ]; then
    if [ -n "$offset" ]; then
      zone=$(choose_zone "$epoch" "$offset" "$mcc" "$dst")
      reason="network UTC offset $offset min, MCC ${mcc:-unknown}"
    elif [ -n "$mcc" ] && (($(date +%Y) >= MIN_YEAR)); then
      zone=$(country_zone "$(date +%s)" "$mcc")
      reason="no network time, country of MCC $mcc"
    fi
    current=$(timedatectl show -p Timezone --value)
    if [ -n "$zone" ] && [ "$zone" != "$current" ]; then
      if timedatectl set-timezone "$zone"; then
        echo "time zone $zone (was ${current:-unset}; $reason)"
      fi
    fi
  fi

  if [ -n "$epoch" ]; then
    log_once "in sync with the network"
  else
    log_once "no network time; country from MCC $mcc only"
    return 2
  fi
}

# Seconds since boot, including suspend; unlike the clock it doesn't jump
# when the clock is set.
uptime_s() {
  local up
  read -r up _ </proc/uptime
  echo "${up%.*}"
}

# ModemManager's signals that can change the network time or zone: a modem
# appearing or going, its state or registration, the operator (a border
# crossing usually changes it) and ModemManager's own Time interface.
# Signal quality and the like, which change all the time, are not.
relevant='InterfacesAdded|InterfacesRemoved|OperatorCode|RegistrationState|NetworkTime|[{ ]'"'"'State'"'"':'

# Sync at start and whenever ModemManager signals one of those, a few
# seconds later so a burst of signals gives one sync. Without the network
# time yet (it arrives just after registration), retry with backoff from 10
# seconds up to 5 minutes. Otherwise check every $INTERVAL seconds anyway:
# crossing into another zone on the same operator changes no signal.
coproc MONITOR { exec gdbus monitor --system --dest org.freedesktop.ModemManager1; }
retry=10
due=$(uptime_s)
while :; do
  now=$(uptime_s)
  if ((now >= due)); then
    if sync_once; then
      retry=10
      due=$((now + INTERVAL))
    else
      due=$((now + retry))
      retry=$((retry * 2 > 300 ? 300 : retry * 2))
    fi
    continue
  fi
  if read -r -t "$((due - now))" line <&"${MONITOR[0]}"; then
    if [[ $line =~ $relevant ]] && ((due > now + 3)); then
      due=$((now + 3))
      retry=10
    fi
  elif (($? <= 128)); then
    echo "gdbus monitor ended" >&2
    exit 1
  fi
done
