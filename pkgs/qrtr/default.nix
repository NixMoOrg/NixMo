{
  stdenv,
  lib,
  fetchFromGitHub,
  meson,
  ninja,
  pkg-config,
  systemd,
}:

# qrtr-ns: Qualcomm IPC Router name service. Provides the AF_QIPCRTR
# transport that pd-mapper/rmtfs/tqftpserv (and ModemManager, via QMI over
# qrtr) use to talk to services hosted on the modem/ADSP remoteprocs.
stdenv.mkDerivation {
  pname = "qrtr";
  version = "1.2";

  src = fetchFromGitHub {
    owner = "linux-msm";
    repo = "qrtr";
    rev = "v1.2";
    hash = "sha256-plVPR3BKtMLSVgTK8TPFbt5vuo9ZovEGz6qJzUZ33G4=";
  };

  nativeBuildInputs = [
    meson
    ninja
    pkg-config
  ];

  buildInputs = [ systemd ];

  meta = with lib; {
    description = "Qualcomm IPC Router userspace daemon and tools";
    homepage = "https://github.com/linux-msm/qrtr";
    license = licenses.bsd3;
    platforms = platforms.aarch64;
  };
}
