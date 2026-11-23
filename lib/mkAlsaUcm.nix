# lib/mkAlsaUcm.nix
# Merge device-specific ALSA Use Case Manager (UCM) overrides on top of a
# base ALSA configuration tree (e.g. upstream alsa-ucm-conf or a forked repo
# packaged with mkAlsaUcmConf).
#
# Usage:
#   nixmo.lib.mkAlsaUcm { inherit pkgs; } {
#     base = pkgs.alsa-ucm-conf;          # optional, defaults to pkgs.alsa-ucm-conf
#     overlays = ./ucm2;                  # directory containing ucm2/... tree
#     name = "nothing-spacewar-ucm";
#   }
#
# Output: derivation with merged ALSA tree at $out/share/alsa.
{ pkgs }:
{ base ? pkgs.alsa-ucm-conf
, overlays
, name ? "mobile-alsa-ucm"
}:

pkgs.runCommand name {
  inherit base overlays;
} ''
  mkdir -p "$out/share"
  cp -r "${base}/share/alsa" "$out/share/alsa"
  chmod -R u+w "$out/share/alsa"

  # Overlay device-specific files on top of the base tree. Files in the
  # overlay tree keep their relative paths below the share/alsa root.
  find "${overlays}" -type f | while IFS= read -r file; do
    rel="''${file#"${overlays}/"}"
    target="$out/share/alsa/$rel"
    mkdir -p "$(dirname "$target")"
    cp -v "$file" "$target"
  done
''
