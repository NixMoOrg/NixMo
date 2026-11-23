# lib/mkSparseImage.nix
# Convert a raw disk image to Android sparse image format (img2simg).
#
# Usage:
#   nixmo.lib.mkSparseImage { inherit pkgs lib; } {
#     image = rawImage;  # Raw disk image derivation/path
#     name = "system";     # Base name for output file (default: "system")
#   }
{ pkgs, lib }:
{ image
, name ? "system"
}:

let
  # img2simg is a build-host tool that converts the image file format.
  # We use buildPackages so it always runs on the build machine.
  nativePkgs = pkgs.buildPackages;
in
nativePkgs.runCommand "${name}-sparse" {
  nativeBuildInputs = [ nativePkgs.android-tools ];
  inherit image;
} ''
  mkdir -p $out
  img2simg "${image}" "$out/${name}.img"
  echo "Created sparse image: $out/${name}.img"
''
