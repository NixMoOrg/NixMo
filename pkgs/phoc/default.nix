{
  lib,
  stdenv,
  stdenvNoCC,
  fetchFromGitLab,
  meson,
  ninja,
  pkg-config,
  python3,
  wayland-scanner,
  wrapGAppsHook3,
  libinput,
  gobject-introspection,
  mutter,
  gnome-desktop,
  glib,
  gtk3,
  json-glib,
  wayland,
  wayland-protocols,
  libdrm,
  udev,
  pixman,
  libxkbcommon,
  wlroots_0_20,
  libxcb-wm,
  gmobile,
}:

# NixMo-maintained phoc build. nixpkgs is pinned to phoc 0.54.0 / wlroots
# 0.19 (still true as of nixos-unstable HEAD); phoc crashes reliably a few
# seconds into every phrog session on this hardware (SIGBUS/SIGSEGV in
# phoc_cairo_texture_finalize), but not under phosh's own GTK4 client, and
# postmarketOS ships phrog+phoc successfully on the same class of hardware
# using phoc 0.56.0 / wlroots 0.20.1 (see their phoc APKBUILD). This bumps
# just phoc and wlroots to match, reusing nixpkgs' own `wlroots_0_20`
# (0.20.2) rather than vendoring wlroots ourselves.
#
# Structure mirrors nixpkgs' own phoc package.nix as closely as possible;
# see https://github.com/NixOS/nixpkgs/blob/nixos-unstable/pkgs/by-name/ph/phoc/package.nix

let
  # Derived from subprojects/gvdb.wrap -- same revision nixpkgs' phoc uses,
  # gvdb is always a meson subproject (no system-dependency fallback).
  gvdb = fetchFromGitLab {
    domain = "gitlab.gnome.org";
    owner = "GNOME";
    repo = "gvdb";
    rev = "4758f6fb7f889e074e13df3f914328f3eecb1fd3";
    hash = "sha256-4mqoHPlrMPenoGPwDqbtv4/rJ/uq9Skcm82pRvOxNIk=";
    forceFetchGit = true;
  };
in
stdenv.mkDerivation (finalAttrs: {
  pname = "phoc";
  version = "0.56.0";

  src = fetchFromGitLab {
    domain = "gitlab.gnome.org";
    group = "World";
    owner = "Phosh";
    repo = "phoc";
    tag = "v${finalAttrs.version}";
    hash = "sha256-Xzb7C8ZadjS+fPPYlxoEMGcGkcs5yYzhGZs4Mk2lA70=";
    forceFetchGit = true;
  };

  nativeBuildInputs = [
    gobject-introspection
    meson
    ninja
    pkg-config
    python3
    wayland-scanner
    wrapGAppsHook3
  ];

  buildInputs = [
    libdrm
    udev
    pixman
    libxkbcommon
    libinput
    glib
    gtk3
    gnome-desktop
    # For keybindings settings schemas
    mutter
    json-glib
    wayland
    wayland-protocols
    # Same wlroots patch phoc's own subprojects/packagefiles carries, applied
    # to nixpkgs' external wlroots_0_20 instead of an embedded subproject
    # (matching how nixpkgs already builds phoc with `-Dembed-wlroots=disabled`).
    finalAttrs.wlroots
    libxcb-wm
    gmobile
  ];

  postPatch = ''
    ln -s ${gvdb} subprojects/gvdb
  '';

  mesonFlags = [ "-Dembed-wlroots=disabled" ];

  # Patch wlroots to remove a check which crashes Phosh-family compositors
  # (layer-shell surface with 0 dimensions and no anchor). The patch is
  # carried in phoc's own source tree; extract it from our own src so it
  # always matches this exact phoc version, same as nixpkgs does for 0.54.0.
  wlroots = wlroots_0_20.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      (stdenvNoCC.mkDerivation {
        name = "0001-Revert-layer-shell-error-on-0-dimension-without-anch.patch";
        inherit (finalAttrs) src;
        preferLocalBuild = true;
        allowSubstitutes = false;
        installPhase = "cp subprojects/packagefiles/wlroots/$name $out";
      })
    ];
  });

  meta = {
    description = "Wayland compositor for mobile phones like the Librem 5 (NixMo-maintained, phoc 0.56.0 / wlroots 0.20)";
    mainProgram = "phoc";
    homepage = "https://gitlab.gnome.org/World/Phosh/phoc";
    license = lib.licenses.gpl3Plus;
    platforms = lib.platforms.linux;
  };
})
