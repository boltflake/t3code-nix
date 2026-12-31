# Exercises update guards against provider commands and exported environments.
{
  guard,
  lib,
  packages,
  pkgs,
  presentRows,
  runCommand,
}:
let
  # Each provider with a reviewed command list (lib/guard.nix): its package,
  # command and refused commands. update-guards tests each refused command
  # refused, and with --help or -h help only, and each version form allowed;
  # the hand-written rows add each vendor's quirks.
  guardTables = lib.mapAttrsToList (n: commands: {
    pkg = packages.${n} or null;
    bin = if packages ? ${n} then packages.${n}.meta.mainProgram else n;
    inherit commands;
    version = guard.providerHelp.${n}.version or [ ];
  }) guard.providerRefused;

  refused = import ./refused.nix {
    inherit
      guardTables
      lib
      packages
      presentRows
      ;
  };
  allowed = import ./allowed.nix {
    inherit
      guardTables
      lib
      packages
      presentRows
      ;
  };

  # Every refused command with `--help` or `-h` right after it prints help.
  # Check the output too, since an update here could fail for want of a
  # network. codex's and t3's guards take help anywhere; a few forms.
  helpOnly =
    presentRows [
      [
        packages.grok
        "grok"
        "update -hh"
      ]
      [
        packages.grok
        "grok"
        "update -hV"
      ]
      [
        packages.antigravity
        "agy"
        "update -help"
      ]
      [
        packages.antigravity
        "agy"
        "install -help"
      ]
      [
        packages.claude-code
        "claude"
        "--model x update --help"
      ]
      [
        packages.opencode
        "opencode"
        "--log-level debug upgrade --help"
      ]
      [
        packages.opencode
        "opencode"
        "login update --standalone --help"
      ]
      [
        packages.pi
        "pi"
        "--agent-dir profile update --help"
      ]
      [
        packages.pi
        "pi"
        "update --agent-dir --force --help"
      ]
      [
        packages.codex
        "codex"
        "update --help"
      ]
      [
        packages.codex
        "codex"
        "update -h"
      ]
      [
        packages.codex
        "codex"
        "app-server daemon update --help"
      ]
      [
        packages.codex
        "codex"
        "app-server daemon start -h"
      ]
      [
        packages.codex
        "codex"
        "app-server daemon pid-update-loop --help"
      ]
      [
        packages.codex
        "codex"
        "remote-control start --help"
      ]
      [
        packages.codex
        "codex"
        "-c x=y app-server daemon -h bootstrap"
      ]
      [
        packages.codex
        "codex"
        "app-server daemon -hc x version"
      ]
      [
        packages.codex
        "codex"
        "app-server daemon update -yh"
      ]
      [
        packages.t3
        "t3"
        "update --help"
      ]
      [
        packages.t3
        "t3"
        "update -h"
      ]
      [
        packages.t3
        "t3"
        "up --help"
      ]
      [
        packages.t3
        "t3"
        "service install -h"
      ]
      [
        packages.t3
        "t3"
        "connect -h"
      ]
      [
        (packages.t3-nightly or null)
        "t3"
        "update --help false"
      ]
    ]
    ++
      lib.concatMap
        (
          c:
          lib.concatMap (cmd: [
            [
              c.pkg
              c.bin
              "${cmd} --help"
            ]
            [
              c.pkg
              c.bin
              "${cmd} -h"
            ]
          ]) c.commands
        )
        (
          builtins.filter (c: c.pkg != null) (
            guardTables
            ++ [
              {
                pkg = packages.pi or null;
                bin = "pi";
                commands = [ "update" ];
              }
            ]
          )
        );
  # codex commands that run, not refused, and must install nothing in a fresh
  # home. Plain `codex remote-control` starts the daemon (an install into
  # ~/.codex/packages) unless its auto-start is off, as the wrapper sets. The
  # TUI's /daemon menu runs the vendor binary itself (libexec/codex/bin/codex),
  # so no guard sees it (openai/codex#41188). Plain `update` requires a daemon
  # package already selected (the doctor warns about one); since 0.174.0
  # (openai/codex#65046) `update --from-cli --yes` no longer requires one, and
  # stops when copying the package tree because `codex-path/rg` links into the
  # Nix store outside the package root (leaving only the lock file and empty
  # directories). `says` shows each took the expected path rather than failing
  # offline.
  installsNothing = [
    { args = "remote-control"; }
    { args = "x remote-control"; }
    { args = "remote-control --json"; }
    {
      exe = "libexec/codex/bin/codex";
      args = "app-server daemon update";
      says = "requires a daemon package selected from its managed releases directory";
    }
    {
      exe = "libexec/codex/bin/codex";
      args = "app-server daemon update --from-cli --yes";
      says =
        if lib.versionAtLeast packages.codex.version "0.174.0" then
          "package link escapes its root"
        else
          "no daemon package is selected";
      allowLockOnly = lib.versionAtLeast packages.codex.version "0.174.0";
    }
  ];
  update-guards =
    let
      # EXE ARGS run in a fresh home ($home), the output in $home.out, the
      # exit status in $status. A refusal is immediate; a command that runs
      # instead (a session, a server) is stopped after 20 s, not waited for.
      run = exe: args: ''
        home=$(mktemp -d)
        status=0
        (cd $home && HOME=$home timeout 20 ${exe} ${args} </dev/null >$home.out 2>&1) || status=$?
      '';
      refusedText = "grep -q 'is installed by Nix (t3code-nix)' $home.out";
      # One script per [ pkg bin args ] row.
      rows =
        f: lib.concatMapStrings (c: f (builtins.elemAt c 0) (builtins.elemAt c 1) (builtins.elemAt c 2));
    in
    runCommand "update-guards" { } (
      rows (
        pkg: bin: args:
        run "${pkg}/bin/${bin}" args
        + ''
          [ "$status" != 0 ] && [ "$status" != 124 ] || { echo "${bin} ${args}: ran instead of being refused"; exit 1; }
          ${refusedText} || { echo "${bin} ${args}: no refusal message"; cat $home.out; exit 1; }
          [ -z "$(ls -A $home)" ] || { echo "${bin} ${args}: wrote files"; ls -A $home; exit 1; }
          echo "refused: ${bin} ${args}"
        ''
      ) refused
      + rows (
        pkg: bin: args:
        run "${pkg}/bin/${bin}" args
        + ''
          if ${refusedText}; then echo "${bin} ${args}: refused, but it isn't an update"; exit 1; fi
          echo "allowed: ${bin} ${args}"
        ''
      ) allowed
      + rows (
        pkg: bin: args:
        run "${pkg}/bin/${bin}" args
        + ''
          if ${refusedText}; then echo "${bin} ${args}: refused, but it only prints help"; exit 1; fi
          grep -qiE '^ *usage|^USAGE|^DESCRIPTION' $home.out || { echo "${bin} ${args}: printed no help"; cat $home.out; exit 1; }
          echo "help: ${bin} ${args}"
        ''
      ) helpOnly
      + lib.concatMapStrings (
        {
          exe ? "bin/codex",
          args,
          says ? null,
          allowLockOnly ? false,
        }:
        run "${packages.codex}/${exe}" args
        + ''
          if ${refusedText}; then echo "${exe} ${args}: refused"; exit 1; fi
          ${lib.optionalString (says != null) ''
            grep -qF ${lib.escapeShellArg says} $home.out \
              || { echo "${exe} ${args}: expected: ${says}"; cat $home.out; exit 1; }
          ''}
          ${
            if allowLockOnly then
              ''
                left=$(find "$home" \( -path "$home/.codex/packages" -o -path "$home/.codex/packages/*" \) ! -type d ! -path "$home/.codex/packages/app-server-daemon/install.lock")
                [ -z "$left" ] || { echo "${exe} ${args}: installed a package"; head <<< "$left"; exit 1; }
              ''
            else
              ''
                [ ! -e $home/.codex/packages ] || { echo "${exe} ${args}: installed a package"; find $home/.codex/packages | head; exit 1; }
              ''
          }
          echo "installs nothing: ${exe} ${args}"
        ''
      ) installsNothing
      + "touch $out"
    );
  # The guards' --run snippets leave the program's environment as the user
  # had it: each runs in a subshell, so a variable the user exported under
  # a name a guard uses internally reaches the program unchanged. Each
  # guard wraps `env` here and is run with those names exported.
  guard-environment =
    let
      names = [
        "arg"
        "args"
        "at"
        "c"
        "cmd"
        "dd"
        "dd2"
        "end"
        "fix"
        "help"
        "i"
        "last"
        "maybe"
        "multi"
        "n"
        "opt"
        "path"
        "pend"
        "prompt"
        "rest"
        "seen"
        "skip"
        "sub"
        "sub2"
        "target"
        "unsure"
        "value"
      ];
      guards = {
        t3 = guard.refuseT3;
        codex = guard.refuseCodex;
        pi = guard.refusePiSelfUpdate;
      }
      // lib.mapAttrs (
        name: _:
        guard.refuse {
          inherit name;
          commands = [ "update" ];
        }
      ) guard.providerHelp;
    in
    runCommand "guard-environment" { nativeBuildInputs = [ pkgs.makeWrapper ]; } (
      lib.concatStrings (
        lib.mapAttrsToList (n: g: ''
          makeWrapper ${pkgs.writeShellScript "print-environment" "exec ${pkgs.coreutils}/bin/env"} w-${n} ${g}
          env ${lib.concatMapStringsSep " " (v: "${v}=mine") names} ./w-${n} --zz x -dx -p hello > out-${n}
          for v in ${toString names}; do
            grep -qx "$v=mine" out-${n} || { echo "${n}'s guard changed \$$v: $(grep "^$v=" out-${n} || echo unset)"; exit 1; }
          done
        '') guards
      )
      + "touch $out"
    );
in
{
  inherit update-guards guard-environment;
}
