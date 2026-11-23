# lib/mkAlsaUcmConf.nix
# Package a forked alsa-ucm-conf source tree (e.g. sc7280-mainline/alsa-ucm-conf)
# for use as the base of mkAlsaUcm or as the system ALSA configuration.
#
# Usage:
#   nixmo.lib.mkAlsaUcmConf { inherit pkgs; } {
#     src = pkgs.fetchFromGitHub {
#       owner = "sc7280-mainline";
#       repo = "alsa-ucm-conf";
#       rev = "c6fdb24805b75b47a0dc415ba199563b20fad42d";
#       hash = "sha256-zsCRqgrzq3V+ICPrpMEthGhJecpGKoM6MD0hZmZqS6Q=";
#     };
#     name = "sc7280-alsa-ucm";
#   }
#
# Output: derivation exposing the source tree at $out/share/alsa.
{ pkgs }:
{ src
, name ? "alsa-ucm-conf-mobile"
}:

pkgs.runCommand name {
  inherit src;
} ''
  mkdir -p "$out/share"
  ln -s "${src}" "$out/share/alsa"
''
