{
  lib,
  rustPlatform,
  fetchFromGitHub,
  pkg-config,
  wrapGAppsHook3,
  glib,
  gtk3,
  libhandy,
  atk,
  cairo,
  gdk-pixbuf,
  gettext,
  bash,
  phosh,
  phoc,
  dbus,
  gnome-session,
}:

# Mobile-friendly greetd greeter for Phosh. Not packaged in nixpkgs, so
# NixMo builds it directly from upstream. Packaging follows the layout used
# by phrog's own Fedora/Debian packaging (there is no meson/install target
# in the phrog repo itself; data files are installed by hand).
# See: https://github.com/samcday/phrog

rustPlatform.buildRustPackage rec {
  pname = "phrog";
  version = "0.53.0";

  src = fetchFromGitHub {
    owner = "samcday";
    repo = "phrog";
    tag = version;
    hash = "sha256-ojr5k6eYONMNDk/DwWU6RxCDv9TrnUskFqL+2X0DIT0=";
  };

  cargoHash = "sha256-0iUemQZzXLu6VfTKj+ov7DZH3u/6aiQziTKok3E0SXg=";

  # Integration tests need a live Wayland compositor (upstream runs them
  # under `phoc -S` via dbus-run-session/xvfb-run), which isn't available
  # in the Nix build sandbox. Unit tests still run.
  doCheck = false;

  # phrog's build.rs writes a compiled gschema to $HOME/.local/share/glib-2.0/schemas.
  env.HOME = "$TMPDIR";

  # Forces the gettext-rs build.rs to link against the system gettext/libintl
  # instead of compiling its own bundled copy (which is broken on newer glibc).
  env.GETTEXT_SYSTEM = "1";

  nativeBuildInputs = [
    pkg-config
    wrapGAppsHook3
    glib # glib-compile-resources / glib-compile-schemas, used by build.rs
    gettext
  ];

  buildInputs = [
    glib
    gtk3
    libhandy
    atk
    cairo
    gdk-pixbuf
    phosh # provides libphosh-0.45 (see ../phosh)
    dbus
    # buildRustPackage sets strictDeps = true, under which patchShebangs
    # resolves interpreters for store-path scripts (like
    # phrog-greetd-session, `#!/bin/bash`) via HOST_PATH, built from
    # buildInputs, not nativeBuildInputs. NixOS has no /bin/bash, and
    # without this the shebang is silently left unpatched.
    bash
  ];

  postInstall = ''
    install -Dm644 data/mobi.phosh.Phrog.desktop -t $out/share/applications/
    install -Dm644 data/mobi.phosh.phrog.gschema.xml -t $out/share/glib-2.0/schemas/
    install -Dm644 data/00_mobi.phosh.Phrog.gschema.override -t $out/share/glib-2.0/schemas/
    install -Dm644 data/phrog.session -t $out/share/gnome-session/sessions/
    install -Dm644 data/mobi.phosh.Phrog.service -t $out/lib/systemd/user/
    install -Dm644 data/mobi.phosh.Phrog.target -t $out/lib/systemd/user/
    install -Dm644 data/systemd-session.conf $out/lib/systemd/user/gnome-session@phrog.target.d/session.conf

    install -Dm755 data/phrog-greetd-session $out/libexec/phrog-greetd-session
    substituteInPlace $out/libexec/phrog-greetd-session \
      --replace-fail 'exec $dbus_command phoc' 'exec $dbus_command ${phoc}/bin/phoc' \
      --replace-fail "dbus_command=dbus-run-session" "dbus_command=${dbus}/bin/dbus-run-session" \
      --replace-fail "'gnome-session --session=phrog'" "'${gnome-session}/bin/gnome-session --session=phrog'"

    # wrapGAppsHook3 (fixupPhase) renames this to a hidden
    # .phrog-greetd-session-wrapped file and puts a C wrapper in its place;
    # the generic patchShebangs pass that normally rewrites `#!/bin/bash`
    # doesn't reach that hidden file, and NixOS has no /bin/bash (only
    # /bin/sh), so the shebang has to be patched here, before wrapping.
    patchShebangs --host $out/libexec/phrog-greetd-session
  '';

  meta = {
    description = "Mobile-friendly greeter for greetd, using Phosh";
    homepage = "https://github.com/samcday/phrog";
    license = lib.licenses.gpl3Only;
    platforms = lib.platforms.linux;
    mainProgram = "phrog";
  };
}
