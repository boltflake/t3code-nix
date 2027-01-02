# Exercises the NixOS module's server unit in the Nix sandbox.
{
  lib,
  packages,
  path,
  pkgs,
  runCommand,
  self,
}:
{
  # The module's server unit, as far as the sandbox can run it: the
  # database copy before a new version starts, and `t3 serve` answering from
  # the unit's environment alone. lib/vm-test.nix runs the unit itself.
  server-unit =
    let
      port = 37731;
      unit =
        (import (path + "/nixos/lib/eval-config.nix") {
          system = null;
          modules = [
            self.nixosModules.default
            {
              nixpkgs.pkgs = pkgs;
              programs.t3code.server = {
                enable = true;
                inherit port;
              };
            }
          ];
        }).config.systemd.user.services.t3code-server;
      env = removeAttrs unit.environment [ "PATH" ];
      version = lib.getVersion packages.t3;
    in
    runCommand "server-unit"
      {
        nativeBuildInputs = [
          pkgs.sqlite
          pkgs.curl
          pkgs.shellcheck
        ];
      }
      ''
        [ ${lib.escapeShellArg unit.serviceConfig.WorkingDirectory} = '%h' ] \
          || { echo "server WorkingDirectory must resolve relative state under the user's home"; exit 1; }
        [ ${lib.escapeShellArg (toString unit.serviceConfig.TimeoutStartSec)} = infinity ] \
          || { echo "server TimeoutStartSec must allow a long database backup"; exit 1; }
        [ ${lib.escapeShellArg unit.serviceConfig.Restart} = always ] \
          || { echo "server Restart must cover clean exits"; exit 1; }
        [ ${lib.escapeShellArg unit.serviceConfig.KillMode} = mixed ] \
          || { echo "server KillMode must let the main process shut down its clients"; exit 1; }
        backup=${lib.escapeShellArg unit.serviceConfig.ExecStartPre}
        case "$backup" in
          /*) ;;
          *) echo "server ExecStartPre must run the backup without an ignore-failure prefix: $backup"; exit 1 ;;
        esac
        shellcheck "$backup"
        export HOME=$(mktemp -d)
        db=$HOME/.t3/userdata/statev2.sqlite
        dir=$HOME/.t3/t3code-nix-backups
        # The build shell has nullglob: a glob that matches nothing is no
        # arguments.
        count() { set -- $dir/statev2-*.sqlite; echo $#; }
        one() { [ $# = 1 ] && [ -f "$1" ] || { echo "expected one file, got: $*"; exit 1; }; }

        # No database yet: nothing to copy; the version is recorded.
        $backup
        [ "$(cat $dir/last-version)" = ${version} ] \
          || { echo "backup did not record the initial version before the database existed"; exit 1; }
        [ "$(count)" = 0 ] || { echo "backup created a copy before the database existed"; exit 1; }

        # The same version again: no copy.
        mkdir -p $(dirname $db)
        sqlite3 $db "pragma journal_mode=wal; create table t(x); insert into t values (42);"
        $backup
        [ "$(count)" = 0 ] || { echo "copied without a version change"; exit 1; }

        # A new version: a consistent copy named after the one before.
        echo 0.0.1 > $dir/last-version
        $backup
        one $dir/statev2-0.0.1-*.sqlite
        [ "$(sqlite3 $dir/statev2-0.0.1-*.sqlite 'select x from t')" = 42 ]
        [ "$(cat $dir/last-version)" = ${version} ]
        [ "$(stat -c %a $dir)" = 700 ]

        # Only the newest three are kept.
        for v in 0.0.2 0.0.3 0.0.4; do echo $v > $dir/last-version; $backup; done
        [ "$(count)" = 3 ] || { echo "kept $(count) copies"; ls $dir; exit 1; }
        set -- $dir/statev2-0.0.1-*; [ $# = 0 ] || { echo "the oldest copy is kept"; exit 1; }
        one $dir/statev2-0.0.4-*.sqlite

        # Committed data still in the WAL, with another connection open (the
        # desktop app, say), is in the copy.
        { echo "pragma wal_autocheckpoint=0; insert into t values (43);"; sleep 10; } | sqlite3 $db &
        holder=$!
        for i in $(seq 50); do [ "$(sqlite3 $db 'select count(*) from t')" = 2 ] && break; sleep 0.2; done
        [ -s $db-wal ]
        echo 0.0.9 > $dir/last-version
        $backup
        one $dir/statev2-0.0.9-*.sqlite
        [ "$(sqlite3 $dir/statev2-0.0.9-*.sqlite 'select group_concat(x) from t')" = 42,43 ]
        kill $holder 2>/dev/null || true; wait $holder 2>/dev/null || true

        # A relative T3CODE_HOME is under the working directory, %h, and
        # `~` and `~/` resolve against the home folder.
        mkdir -p $HOME/rel/userdata && cp $db $HOME/rel/userdata/statev2.sqlite
        (cd $HOME && T3CODE_HOME=rel $backup)
        one $HOME/rel/t3code-nix-backups/statev2-unknown-*.sqlite
        mkdir -p $HOME/userdata $TMPDIR/backup-cwd
        cp $db $HOME/userdata/statev2.sqlite
        (cd $TMPDIR/backup-cwd && T3CODE_HOME='~' $backup)
        set -- $HOME/t3code-nix-backups/statev2-unknown-*.sqlite
        [ "$#" = 1 ] && [ -f "$1" ] \
          || { echo "T3CODE_HOME=~ did not create a backup under HOME"; exit 1; }
        [ "$(sqlite3 "$1" 'select x from t where x = 42')" = 42 ] \
          || { echo "T3CODE_HOME=~ did not back up the live database row"; exit 1; }
        mkdir -p $HOME/tilde/userdata && cp $db $HOME/tilde/userdata/statev2.sqlite
        (cd / && T3CODE_HOME='~/tilde' $backup)
        one $HOME/tilde/t3code-nix-backups/statev2-unknown-*.sqlite
        rm -r $HOME/tilde/t3code-nix-backups
        (cd / && T3CODE_HOME='~\tilde' $backup)
        one $HOME/tilde/t3code-nix-backups/statev2-unknown-*.sqlite

        # An absolute one, as an environmentFile sets it (the unit's own
        # T3CODE_HOME, from `home`, comes first and is replaced).
        mkdir -p $HOME/abs/userdata && cp $db $HOME/abs/userdata/statev2.sqlite
        (cd / && T3CODE_HOME=$HOME/abs $backup)
        one $HOME/abs/t3code-nix-backups/statev2-unknown-*.sqlite

        # Trimmed, as t3 does; blank is ~/.t3.
        rm -r $HOME/tilde/t3code-nix-backups
        (cd / && T3CODE_HOME=' ~/tilde
        ' $backup)
        one $HOME/tilde/t3code-nix-backups/statev2-unknown-*.sqlite
        echo 0.0.7 > $dir/last-version
        (cd / && T3CODE_HOME='   ' $backup)
        one $dir/statev2-0.0.7-*.sqlite

        # A copy cut short is removed before the next.
        touch $dir/statev2-0.0.8-x.sqlite.part
        echo 0.0.8 > $dir/last-version
        $backup
        set -- $dir/*.part; [ $# = 0 ] || { echo "a .part copy is left"; exit 1; }

        # A failed copy leaves the version unrecorded, so the next start
        # tries again, and the unit doesn't start.
        echo 0.0.5 > $dir/last-version
        chmod 500 $dir
        if $backup 2>/dev/null; then echo "a failed copy succeeded"; exit 1; fi
        chmod 700 $dir
        [ "$(cat $dir/last-version)" = 0.0.5 ]

        # The server, configured by the unit's environment only.
        ${lib.concatStrings (lib.mapAttrsToList (n: v: "export ${n}=${lib.escapeShellArg v}
") env)}
        ${unit.serviceConfig.ExecStart} > $HOME/server.log 2>&1 &
        pid=$!
        deadline=$((SECONDS + 120))
        while (( SECONDS < deadline )); do
          curl -sf --max-time 30 -o /dev/null http://127.0.0.1:${toString port}/ && break
          kill -0 $pid 2>/dev/null || { echo "t3 serve exited"; cat $HOME/server.log; exit 1; }
          sleep 1
        done
        curl -sf --max-time 30 -o /dev/null http://127.0.0.1:${toString port}/ || { echo "no answer on ${toString port}"; cat $HOME/server.log; exit 1; }
        kill $pid; wait $pid || true
        touch $out
      '';
}
