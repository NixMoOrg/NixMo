{ stdenv, lib, fetchFromGitLab, meson, ninja, pkg-config, modemmanager, libqmi, qrtr, glib }:

# IMS Data service (QMI service 770) over QRTR, for VoLTE on Qualcomm SoC
# modems. The modem asks the application processor to bring up its IMS
# PDN; 81voltd answers by creating and connecting a bearer through
# ModemManager, and reports the address back to the modem.
stdenv.mkDerivation (finalAttrs: {
  pname = "81voltd";
  version = "1.2.0";

  src = fetchFromGitLab {
    domain = "gitlab.nura.eco";
    owner = "modem";
    repo = "81voltd";
    rev = "v${finalAttrs.version}";
    hash = "sha256-4Pezn0nuaN5HRyh9WrazS6lKpX3SyAfZcPdck21st7I=";
  };

  # Without qmic in nativeBuildInputs the build uses the qmi_imsd.c/.h
  # generated upstream from imsd.qmi.
  nativeBuildInputs = [
    meson
    ninja
    pkg-config
  ];

  buildInputs = [ modemmanager libqmi qrtr glib ];

  # The OpenRC script is of no use on NixOS; the systemd unit is replaced
  # by modules/qualcomm-modem.nix.
  postInstall = ''
    rm -r $out/etc
  '';

  meta = with lib; {
    description = "IMS Data service on QMI/QRTR, for VoLTE on Qualcomm SoC modems";
    homepage = "https://gitlab.nura.eco/modem/81voltd";
    license = licenses.gpl2Plus;
    mainProgram = "81voltd";
    platforms = platforms.linux;
  };
})
