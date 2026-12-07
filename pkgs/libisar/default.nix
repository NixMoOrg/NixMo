{ lib, stdenv, rustPlatform, fetchFromGitHub, git }:

# Isar's native core (libisar.so), built from source.
#
# Flutter apps using Isar 3 (Finamp) get it from isar_flutter_libs, which
# ships a prebuilt Linux library for x86_64 only. The Dart side of this Isar
# fork loads libisar.so on linux-arm64 too, so building the core is all an
# aarch64 phone needs. The version must match the Dart package's
# Isar.version exactly, or it refuses to load the library.

let
  # The commit Finamp's pubspec.lock pins for package:isar.
  rev = "a602cd8999048faba043f7e1ce7ba92f4d812762";

  # libmdbx's amalgamated sources (mdbx.c, mdbx.h). mdbx_sys's build.rs
  # clones libmdbx and runs `make release-assets` itself, which needs the
  # network. The Makefile only needs `git describe` to find the release tag.
  libmdbxDist = stdenv.mkDerivation {
    pname = "libmdbx-dist";
    version = "0.12.4";
    src = fetchFromGitHub {
      owner = "isar";
      repo = "libmdbx";
      rev = "v0.12.4";
      hash = "sha256-af7ZchmAo3mPoJwFs5znoYJIRkGPTYHuhiRJyO9Jk+I=";
    };
    nativeBuildInputs = [ git ];
    buildPhase = ''
      runHook preBuild
      git init -q
      git -c user.name=nix -c user.email=nix@localhost add -A
      git -c user.name=nix -c user.email=nix@localhost commit -q -m v0.12.4 \
        --date=2023-03-03T23:23:08+03:00
      git tag v0.12.4
      # Only the amalgamated sources: the dist-checked.tag target also
      # compiles them with -Werror, which newer GCCs reject.
      make dist/mdbx.c dist/mdbx.h
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      cp -r dist $out
      runHook postInstall
    '';
  };
in
rustPlatform.buildRustPackage {
  pname = "libisar";
  version = "3.1.0+1";

  src = fetchFromGitHub {
    owner = "Komodo5197";
    repo = "isar-community";
    inherit rev;
    hash = "sha256-Wg1m/HM7UnK+aC1DOyY41Bo4HuLrEaAxCtQw12ZrnN0=";
  };

  # The repository has no Cargo.lock; this one was generated from its
  # manifests.
  cargoLock.lockFile = ./Cargo.lock;

  postPatch = ''
    cp ${./Cargo.lock} Cargo.lock
    mkdir -p packages/mdbx_sys/libmdbx
    cp -r ${libmdbxDist} packages/mdbx_sys/libmdbx/dist
    chmod -R u+w packages/mdbx_sys/libmdbx
    substituteInPlace packages/mdbx_sys/build.rs \
      --replace-fail 'let _ = fs::remove_dir_all("libmdbx");' "" \
      --replace-fail 'Command::new("git")' 'Command::new("true")' \
      --replace-fail 'Command::new("make")' 'Command::new("true")'
  '';

  nativeBuildInputs = [ rustPlatform.bindgenHook ];

  buildAndTestSubdir = "packages/isar_core_ffi";

  env = {
    # Reported by isar_version(); package:isar compares it to Isar.version.
    ISAR_VERSION = "3.1.0+1";
    # libmdbx 0.12.4 puts [[maybe_unused]] after other attributes, which C23
    # (GCC 15's default) rejects.
    CFLAGS = "-std=gnu17";
  };

  doCheck = false;

  installPhase = ''
    runHook preInstall
    install -Dm755 target/${stdenv.hostPlatform.rust.rustcTarget}/release/libisar.so $out/lib/libisar.so
    runHook postInstall
  '';

  passthru = { inherit rev libmdbxDist; };

  meta = {
    description = "Native core of the Isar database, for Flutter apps on Linux";
    homepage = "https://github.com/Komodo5197/isar-community";
    license = lib.licenses.asl20;
    platforms = lib.platforms.linux;
  };
}
