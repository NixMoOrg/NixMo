{ lib, stdenv, finamp, flutter347, libisar }:

# nixpkgs' Finamp (Jellyfin music player), made to work on aarch64.
#
# nixpkgs marks it broken off x86_64: its isar_flutter_libs ships an x86_64
# libisar.so only. This swaps in libisar built from source and otherwise
# keeps nixpkgs' package, so version bumps come with nixpkgs.
#
# Must be called from a native (not cross) package set of the same nixpkgs
# as the system; see overlays/default.nix.

let
  # nixpkgs' pubspec.lock for Finamp, to check which Isar it expects.
  pubspecLock = lib.importJSON (
    dirOf (lib.head (lib.splitString ":" finamp.meta.position)) + "/pubspec.lock.json"
  );
  isarRef = pubspecLock.packages.isar.description.ref or null;
in
assert lib.assertMsg (isarRef == libisar.rev) ''
  finamp: nixpkgs' Finamp now uses package:isar ${toString isarRef}, but
  pkgs/libisar is built from ${libisar.rev}. Update pkgs/libisar to match.
'';

(finamp.override {
  flutter347 = flutter347 // {
    buildFlutterApplication = args: flutter347.buildFlutterApplication (args // {
      # Phosh shows every window maximized and has its own controls; GTK's
      # client-side title bar (phoc doesn't draw decorations) only takes
      # up space there.
      postPatch = (args.postPatch or "") + ''
        substituteInPlace linux/finamp_application.cc \
          --replace-fail '  gtk_window_set_default_size(window, 1280, 720);' \
            '  const gchar* desktop = g_getenv("XDG_CURRENT_DESKTOP");
  if (desktop != nullptr && g_strstr_len(desktop, -1, "Phosh") != nullptr)
    gtk_window_set_decorated(window, FALSE);
  gtk_window_set_default_size(window, 1280, 720);'
      '';

      # Phosh's app grid only lists apps marked as working on phones.
      postFixup = (args.postFixup or "") + ''
        echo 'X-Purism-FormFactor=Workstation;Mobile;' \
          >> $out/share/applications/com.unicornsonlsd.finamp.desktop
      '';

      customSourceBuilders = (args.customSourceBuilders or { }) // {
        isar_flutter_libs = { version, src, ... }: stdenv.mkDerivation {
          pname = "isar_flutter_libs";
          inherit version src;
          inherit (src) passthru;
          installPhase = ''
            runHook preInstall
            cp -r . $out
            chmod u+w $out/linux
            install -m755 ${libisar}/lib/libisar.so $out/linux/libisar.so
            runHook postInstall
          '';
        };
      };
    });
  };
}).overrideAttrs (old: {
  meta = old.meta // { broken = false; };
})
