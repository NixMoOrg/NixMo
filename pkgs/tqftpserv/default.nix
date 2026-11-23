{ stdenv, lib, fetchFromGitHub, qrtr, zstd, meson, ninja, pkg-config, systemd }:

# Trivial file transfer server over AF_QIPCRTR. Serves firmware update files
# (e.g. modem calibration/NV updates) requested by the mpss remoteproc.
stdenv.mkDerivation {
  pname = "tqftpserv";
  version = "1.2";

  src = fetchFromGitHub {
    owner = "linux-msm";
    repo = "tqftpserv";
    rev = "v1.2";
    hash = "sha256-tXxiunBMbmHcko4tqgMXvOEZrMeqk4quybV1PukW0U0=";
  };

  nativeBuildInputs = [
    meson
    ninja
    pkg-config
  ];

  buildInputs = [ qrtr zstd systemd ];

  # Override the compiled-in firmware search path. Matched by literal text
  # rather than a line-numbered patch so it keeps applying as upstream
  # shuffles the surrounding code between releases.
  postPatch = ''
    substituteInPlace translate.c \
      --replace-fail '#define FIRMWARE_BASE	"/lib/firmware/"' \
        '#define FIRMWARE_BASE	"/run/current-system/sw/share/uncompressed-firmware/"'
  '';

  meta = with lib; {
    description = "Trivial File Transfer Protocol server over AF_QIPCRTR";
    homepage = "https://github.com/linux-msm/tqftpserv";
    license = licenses.bsd3;
    platforms = platforms.aarch64;
  };
}
