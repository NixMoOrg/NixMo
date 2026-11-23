{ stdenv, lib, fetchFromGitHub, qrtr, xz }:

# Qualcomm Protection Domain mapper. Resolves PD service names to their
# hosting remoteproc for services registered over qrtr (modem, ADSP).
stdenv.mkDerivation {
  pname = "pd-mapper";
  version = "1.1";

  buildInputs = [ qrtr xz ];

  src = fetchFromGitHub {
    owner = "linux-msm";
    repo = "pd-mapper";
    rev = "v1.1";
    hash = "sha256-I5/N24KONtNRSub00Mqh1GoMHO2qQKTj/ts2N6DQdPc=";
  };

  # Override the compiled-in firmware search path. Matched by literal text
  # rather than a line-numbered patch so it keeps applying as upstream
  # shuffles the surrounding code between releases.
  postPatch = ''
    substituteInPlace pd-mapper.c \
      --replace-fail '#define FIRMWARE_BASE	"/lib/firmware/"' \
        '#define FIRMWARE_BASE	"/run/current-system/sw/share/uncompressed-firmware/"'
  '';

  installFlags = [ "prefix=$(out)" ];

  meta = with lib; {
    description = "Qualcomm PD mapper";
    homepage = "https://github.com/linux-msm/pd-mapper";
    license = licenses.bsd3;
    platforms = platforms.aarch64;
  };
}
