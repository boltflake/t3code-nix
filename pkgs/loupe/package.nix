# Loupe, an unofficial live terminal dashboard for T3 Code agents and
# subagents: upstream's prebuilt Linux release, patched for NixOS with
# autoPatchelfHook against nixpkgs' glibc and libgcc_s.so.1.
#
# Changes for NixOS:
# - `loupe-term` is installed in `$out/libexec/loupe/loupe-term` as shipped
#   (not stripped); `$out/bin/loupe` is a launcher modelled on upstream's
#   installer wrapper that implements `--window`, defaults
#   `LOUPE_INSTALL_NAME=loupe`, and appends `xdg-utils` to `PATH` so `Enter`
#   can open `t3code://` links while a user's own `xdg-open` still wins.
# - `loupe.svg` and a matching `.desktop` entry (`Exec=$out/bin/loupe --window`,
#   `StartupWMClass=TUI.loupe`) are installed under `$out/share/`. The absolute
#   path keeps the launcher working even if GNOME's `loupe` image viewer is on
#   `PATH`.
# - `install.sh`, `README` and `BUILD-INFO` are not installed; `LICENSE` and
#   `THIRD-PARTY-NOTICES.md` go under `$out/share/licenses/loupe/`.
# - Loupe has no self-update, so no update guard is needed.
{
  lib,
  stdenv,
  fetchurl,
  versions,
  autoPatchelfHook,
  copyDesktopItems,
  makeDesktopItem,
  xdg-utils,
}:
let
  pin = versions.load "loupe";
in
stdenv.mkDerivation (
  versions.installCheck { }
  // {
    pname = "loupe";
    inherit (pin) version;

    src = fetchurl (versions.asset pin stdenv.hostPlatform.system);

    nativeBuildInputs = [
      autoPatchelfHook
      copyDesktopItems
    ];
    buildInputs = [ stdenv.cc.cc.lib ];

    desktopItems = [
      (makeDesktopItem {
        name = "loupe";
        desktopName = "Loupe";
        comment = "Unofficial live dashboard for T3 Code agents, context and limits";
        exec = "loupe --window";
        icon = "loupe";
        terminal = false;
        categories = [ "Development" ];
        startupWMClass = "TUI.loupe";
      })
    ];

    dontConfigure = true;
    dontBuild = true;
    dontStrip = true;

    installPhase = ''
      runHook preInstall
      install -Dm755 loupe-term $out/libexec/loupe/loupe-term
      mkdir -p $out/bin
      substitute ${./loupe.sh} $out/bin/loupe \
        --replace-fail "@program@" "$out/libexec/loupe/loupe-term" \
        --replace-fail "@xdgUtils@" "${xdg-utils}"
      chmod 755 $out/bin/loupe
      install -Dm644 loupe.svg $out/share/icons/hicolor/scalable/apps/loupe.svg
      install -Dm644 -t $out/share/licenses/loupe THIRD-PARTY-NOTICES.md
      ${versions.installLicenses pin}
      runHook postInstall
    '';

    preFixup = ''
      substituteInPlace $out/share/applications/loupe.desktop \
        --replace-fail 'Exec=loupe --window' "Exec=$out/bin/loupe --window"
    '';

    meta = {
      description = "Live terminal dashboard for T3 Code agents and subagents";
      homepage = "https://github.com/0xBreadguy/loupe";
      license = lib.licenses.mit;
      sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
      platforms = versions.platforms pin;
      mainProgram = "loupe";
    };
  }
)
