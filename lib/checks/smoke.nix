# Exercises the CLI's bundled providers and preview browser, and the desktop
# app's own CLI.
{
  dejavu_fonts,
  expected,
  fontconfig,
  full,
  git,
  lib,
  makeFontsConf,
  nodejs,
  openssh,
  packages,
  pkgs,
  runCommand,
  writeClosure,
}:
let
  # Just the smoke script and its one helper, so changes elsewhere in scripts/
  # don't rerun the smoke tests.
  smokeScripts = runCommand "t3-smoke-scripts" { } ''
    mkdir -p $out/lib
    cp ${../../scripts/t3-smoke.ts} $out/t3-smoke.ts
    cp ${../../scripts/lib/proc.ts} $out/lib/proc.ts
  '';
  smoke =
    raw:
    if raw == null then
      null
    else
      let
        t3 = full raw;
      in
      runCommand "${t3.name}-smoke"
        {
          nativeBuildInputs = [
            nodejs
            git
            openssh
            fontconfig # fc-match, for `t3 browser setup`
            pkgs.util-linux # unshare: the smoke runs in a PID namespace of its own
          ];
          FONTCONFIG_FILE = makeFontsConf { fontDirectories = [ dejavu_fonts ]; };
        }
        ''
          node ${smokeScripts}/t3-smoke.ts ${t3}/bin/t3 ${expected t3} ${t3.previewBrowser.platform} ${t3.previewBrowser.version}
          touch $out
        '';
  # A desktop app's own CLI (mkDesktopCli, pkgs/t3code/wrap.nix), on a
  # channel's app and its bundled-Electron twin: the release's version, its
  # completions, the guard, and `t3 serve` answering, as the program and server
  # entry the doctor knows it by, with the app's resource monitor running, `t3
  # pair` working beside it and a clean stop.
  #
  # Not the forced nixpkgs variant, and a check per channel, both as
  # runtimeLibs in electron.nix (which says why): where auto picks nixpkgs'
  # Electron, the channel's app is that build.
  desktopCli =
    app:
    if app == null then
      null
    else
      let
        # Each build once: after a fallback, the app is its bundled twin.
        clis = lib.attrValues (
          lib.listToAttrs (
            map
              (
                a:
                lib.nameValuePair (builtins.unsafeDiscardStringContext a.drvPath) {
                  inherit (a.passthru.electron) choice;
                  cli = a.mkDesktopCli { };
                }
              )
              [
                app
                (app.override { electron = "bundled"; })
              ]
          )
        );
        check =
          { choice, cli }:
          ''
            echo "${cli.name} (${choice} Electron)"
            t3=${cli}/bin/t3
            fail() { echo "${cli.name} (${choice} Electron): $*"; [ ! -e $HOME/log ] || tail -c 4000 $HOME/log; exit 1; }
            export HOME=$(mktemp -d)
            cd $HOME
            got=$($t3 --version)
            [ "$got" = "t3 v${cli.version}" ] || fail "--version says $got"
            grep -q '^complete -F _t3 t3$' ${cli}/share/bash-completion/completions/t3 || fail "bash completion"
            head -1 ${cli}/share/zsh/site-functions/_t3 | grep -qx '#compdef t3' || fail "zsh completion"
            grep -q '^complete -c t3 ' ${cli}/share/fish/vendor_completions.d/t3.fish || fail "fish completion"
            ! $t3 update > refused 2>&1 || fail "t3 update wasn't refused"
            grep -q "installed by Nix" refused || fail "t3 update: $(cat refused)"
            if grep -E -- '-t3-unwrapped(-nightly)?-[0-9]' ${writeClosure [ cli ]}; then fail "the headless CLI is in its closure"; fi

            env -i HOME=$HOME PATH=${
              lib.makeBinPath [ pkgs.coreutils ]
            } T3CODE_PORT=${toString port} T3CODE_NO_BROWSER=1 \
              $t3 serve > log 2>&1 &
            server=$!
            for i in $(seq 120); do
              ! curl -sf --noproxy '*' --max-time 5 -o /dev/null http://127.0.0.1:${toString port}/ || break
              kill -0 $server 2>/dev/null || fail "t3 serve exited"
              [ $i != 120 ] || fail "no answer on ${toString port}"
              sleep 1
            done
            mapfile -d ''' -t args < /proc/$server/cmdline
            [ "''${args[*]}" = "${cli.electronExe} ${cli.serverEntry} serve" ] || fail "t3 serve runs as: ''${args[*]}"
            # Upstream starts it through a process of its own.
            for i in $(seq 60); do
              monitor=$(readlink /proc/[0-9]*/exe 2>/dev/null | grep -m1 '/t3-resource-monitor$' || true)
              [ -z "$monitor" ] || break
              sleep 1
            done
            case "$monitor" in ${cli.unwrapped}/*) ;; *) fail "the resource monitor running is ''${monitor:-none}" ;; esac
            timeout 60 $t3 pair --ttl 1m > pair 2>&1 || fail "t3 pair: $(cat pair)"
            grep -q '^Pairing URL: http' pair || fail "t3 pair gave no pairing URL"
            # Stopped as systemd stops it, with the unit's SuccessExitStatus.
            kill -TERM $server
            rc=0; timeout 60 tail --pid=$server -f /dev/null || fail "t3 serve didn't stop"
            wait $server || rc=$?
            [ "$rc" = 0 ] || [ "$rc" = 130 ] || fail "t3 serve exited with $rc"
          '';
        port = 23773;
      in
      runCommand "${app.name}-cli" { nativeBuildInputs = [ pkgs.curl ]; } ''
        ${lib.concatMapStrings check clis}
        touch $out
      '';
in
{
  t3-smoke = smoke packages.t3;
  t3-nightly-smoke = smoke (packages.t3-nightly or null);
  t3code-cli = desktopCli packages.t3code;
  t3code-nightly-cli = desktopCli (packages.t3code-nightly or null);
}
