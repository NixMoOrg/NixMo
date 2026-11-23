{
  stdenv,
  lib,
  fetchFromGitHub,
  meson,
  ninja,
  pkg-config,
  systemd,
}:

# hexagonrpcd: userspace daemon that services FastRPC requests from the
# ADSP/SDSP over /dev/fastrpc-*. Needed for anything routed through the
# Hexagon DSP that mainline doesn't have a dedicated kernel driver for --
# notably the sensor stack (accelerometer/orientation) on this SoC family.
# See NixMo/modules/hexagonrpc.nix for the systemd services that run it.
stdenv.mkDerivation {
  pname = "hexagonrpc";
  version = "0.5.0";

  src = fetchFromGitHub {
    owner = "linux-msm";
    repo = "hexagonrpc";
    rev = "v0.5.0";
    hash = "sha256-njhDLpkEuA2PSPe9rpYvlDN4JLgkYCfgZ5oX/NFx2Ho=";
  };

  nativeBuildInputs = [
    meson
    ninja
    pkg-config
  ];

  buildInputs = [ systemd ];

  meta = with lib; {
    description = "Qualcomm FastRPC/HexagonFS daemon";
    homepage = "https://github.com/linux-msm/hexagonrpc";
    license = licenses.gpl3Plus;
    platforms = platforms.aarch64;
  };
}
