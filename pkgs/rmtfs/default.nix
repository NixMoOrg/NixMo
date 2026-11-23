{ stdenv, lib, fetchFromGitHub, udev, qrtr, qmic }:

# Qualcomm Remote Filesystem Service. Serves the modem's EFS/NV calibration
# partitions (IMEI, radio calibration) to the mpss remoteproc over qrtr.
stdenv.mkDerivation {
  pname = "rmtfs";
  version = "1.3";

  buildInputs = [ udev qrtr qmic ];

  src = fetchFromGitHub {
    owner = "linux-msm";
    repo = "rmtfs";
    rev = "v1.3";
    hash = "sha256-j92qz4x5KTYXjcvFGPp4YbmcM0pz2pUlV2tCsT8FV0I=";
  };

  installFlags = [ "prefix=$(out)" ];

  meta = with lib; {
    description = "Qualcomm Remote Filesystem Service";
    homepage = "https://github.com/linux-msm/rmtfs";
    license = licenses.bsd3;
    platforms = platforms.aarch64;
  };
}
