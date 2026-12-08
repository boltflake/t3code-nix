# Slimmed nixpkgs Electron runtime for the T3 Code desktop app (desktop.nix).
#
# Built as a separate, channel- and release-independent derivation so T3 Code
# updates that keep the same Electron version reuse this store path (and its
# Cachix entry) instead of re-downloading ~283 MiB unpacked (~112 MiB .nar.zst)
# on every bump. Both `t3code` and `t3code-nightly` share it whenever they pick
# the same nixpkgs Electron.
#
# Imported directly by desktop.nix (not callPackage, which would fill `electron`
# with nixpkgs' own top-level attribute).
{
  lib,
  stdenv,
  autoPatchelfHook,
  patchelf,
  electron,
  buildInputs,
  runtimeLibs,
}:
stdenv.mkDerivation {
  pname = "t3code-electron";
  inherit (electron) version;

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;

  nativeBuildInputs = [
    autoPatchelfHook
    patchelf
  ];
  inherit buildInputs;
  # Put in front of the RUNPATH of the runtime's executables (t3code,
  # chrome_crashpad_handler), matching desktop.nix's bundled build.
  runtimeDependencies = map lib.getLib runtimeLibs;

  # The copy must not keep electron_N-bin alive (its RPATH named it).
  disallowedRequisites = [ electron ];

  installPhase = ''
    runHook preInstall
    mkdir -p $out/libexec/electron
    cp -r ${electron}/libexec/electron/. $out/libexec/electron/
    chmod -R u+w $out/libexec/electron
    rm -rf $out/libexec/electron/resources
    mv $out/libexec/electron/electron $out/libexec/electron/t3code
    # Linked like the bundled app: nixpkgs builds electron_N-bin's RPATH
    # for every optional feature (GTK 4, GStreamer, speech…), which the app
    # doesn't use and which would add ~200 MB to its closure. Cleared here;
    # autoPatchelf then links each file against this package's own
    # libraries, as it does upstream's Electron.
    for f in $out/libexec/electron/*; do
      [ -f "$f" ] && [ ! -L "$f" ] && patchelf --print-rpath "$f" >/dev/null 2>&1 || continue
      patchelf --set-rpath '$ORIGIN' "$f"
    done
    if grep -rlF ${electron} $out/libexec/electron; then
      echo "these files still refer to ${electron}"
      exit 1
    fi
    # Tiny packaged-mode bootstrapper: reads T3CODE_NIX_RESOURCES from the
    # wrapper and boots the app's own resources/app.asar with app.isPackaged
    # true and process.resourcesPath pointed at the app's resources/.
    mkdir -p $out/libexec/electron/resources
    cp -r --no-preserve=mode ${./electron-app} $out/libexec/electron/resources/app
    runHook postInstall
  '';

  meta = {
    description = "Slimmed Electron runtime for T3 Code";
    homepage = electron.meta.homepage or "https://www.electronjs.org/";
    license = electron.meta.license or lib.licenses.mit;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = electron.meta.platforms or lib.platforms.linux;
    mainProgram = "t3code";
  };
}
