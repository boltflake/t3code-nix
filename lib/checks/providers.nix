# Checks bundled provider selection, wrapper behavior and packaged contents.
{
  conditions,
  drivers,
  fails,
  fetchurl,
  full,
  git,
  lib,
  packages,
  pinOf,
  pkgs,
  present,
  runCommand,
  stdenv,
  target,
  versions,
}:
{
  # `providers` on the wrapped packages (pkgs/t3code/select-providers.nix).
  provider-selection =
    let
      pick = args: map lib.getName (packages.t3.override args).providers;
      t3Drivers = packages.t3.availableProviders;
      allNames = map lib.getName (builtins.attrValues t3Drivers);
      inherit
        (import ../../pkgs/t3code/select-providers.nix {
          inherit lib;
          available = drivers;
        })
        unknown
        unknownRuntime
        ;
      runtimes = acpRuntimes: (packages.t3.override { inherit acpRuntimes; }).passthru.acpRuntimes;
      check =
        tests: script:
        (conditions "provider-selection" tests script).overrideAttrs {
          nativeBuildInputs = [ pkgs.nix ];
        };
      script = ''
        # tryEval doesn't expose the exception text, so evaluate the real selection.
        export HOME=$(mktemp -d)
        export NIX_STATE_DIR=$HOME/nix-state
        if nix-instantiate --eval --strict --expr '
          let
            selector = import ${../../pkgs/t3code}/select-providers.nix {
              lib = import ${pkgs.path + "/lib"};
              available.codex = { name = "codex"; };
              gone.grok = "upstream removed Grok";
            };
          in selector.select { providers = [ "codex" "grok" ]; }
        ' > selection.log 2>&1; then
          echo "provider-selection: selecting removed Grok succeeded"
          exit 1
        fi
        grep -qF ${lib.escapeShellArg ''t3code: "grok" isn't a provider of this T3 Code release: upstream removed Grok. The providers are: codex. See the README, "Agent providers".''} selection.log \
          || { echo "provider-selection: the Grok selection error omitted its removal reason or the available providers"; cat selection.log; exit 1; }
      '';
    in
    check {
      "ACP runtimes by name, once each, in the order given" =
        runtimes [ ] == [ ]
        &&
          runtimes [
            "uv"
            "nodejs"
            "uv"
          ] == [
            "uv"
            "nodejs"
          ];
      "a misspelt ACP runtime, or a package, is an error" =
        fails (runtimes [ "nodej" ]) && fails (runtimes [ pkgs.nodejs ]);
      "the runtime error suggests the nearest name, and lists them" =
        lib.hasInfix ''unknown ACP runtime "nodej"; did you mean "nodejs"?'' (
          unknownRuntime "nodej" [
            "nodejs"
            "uv"
          ]
        )
        && lib.hasInfix "runtimes are: nodejs, uv." (
          unknownRuntime "pnpm" [
            "nodejs"
            "uv"
          ]
        )
        && !lib.hasInfix "did you mean" (
          unknownRuntime "pnpm" [
            "nodejs"
            "uv"
          ]
        );
      "no provider by default" = pick { } == [ ] && builtins.length (builtins.attrNames drivers) == 10;
      "by driver name, in the order given" =
        pick {
          providers = [
            "pi"
            "claudeAgent"
            "kiro"
          ];
        } == [
          "pi"
          "claude-code"
          "kiro-cli"
        ];
      "the README's example" =
        pick {
          providers = [
            "codex"
            "claude"
          ];
        } == [
          "codex"
          "claude-code"
        ];
      "every driver name and every package name is a provider" =
        pick { providers = builtins.attrNames t3Drivers; } == allNames
        && pick { providers = allNames; } == allNames;
      "packages still work, mixed with names" =
        pick {
          providers = [
            packages.codex
            "opencode"
            git
          ];
        } == [
          "codex"
          "opencode"
          "git"
        ];
      "a provider named twice is bundled once" =
        pick {
          providers = [
            "claude"
            "claudeAgent"
            packages.claude-code
          ];
        } == [ "claude-code" ];
      "a typo is an error" = fails (pick {
        providers = [ "codx" ];
      });
      # gone-providers.nix: a channel's packages from a driver's `since` on
      # leave it out (the stable set has no nightly packages).
      "a channel leaves out the drivers its t3code no longer has" =
        let
          gone = import ../../pkgs/t3code/gone-providers.nix;
          check =
            ch: p:
            let
              left = builtins.attrNames (
                lib.filterAttrs (_: e: builtins.compareVersions p.unwrapped.version e.since >= 0) gone.${ch}
              );
            in
            builtins.attrNames p.availableProviders == builtins.attrNames (builtins.removeAttrs drivers left)
            && map lib.getName (full p).providers == map lib.getName (builtins.attrValues p.availableProviders);
        in
        builtins.all (check "latest") [
          packages.t3
          packages.t3code
        ]
        && builtins.all (check "nightly") (
          builtins.filter (p: p != null) [
            (packages.t3-nightly or null)
            (packages.t3code-nightly or null)
          ]
        )
        && !(packages.t3code.availableProviders ? grok);
      "asking for a gone driver is an error that says why" =
        let
          helper = import ../../pkgs/t3code/select-providers.nix {
            inherit lib;
            available = builtins.removeAttrs drivers [ "grok" ];
            gone.grok = "the reason";
          };
          sel = providers: map lib.getName (helper.select { inherit providers; });
          all = builtins.attrNames (builtins.removeAttrs drivers [ "grok" ]);
        in
        fails (sel [ "grok" ])
        && fails (sel [
          "codex"
          "grok"
        ])
        &&
          helper.goneMessage "grok"
          == ''t3code: "grok" isn't a provider of this T3 Code release: the reason. The providers are: ${lib.concatStringsSep ", " all}. See the README, "Agent providers".'';
      "the error suggests the nearest name" =
        lib.hasInfix ''unknown provider "codx"; did you mean "codex"?'' (unknown "codx")
        && lib.hasInfix ''did you mean "claude"?'' (unknown "Claud")
        && lib.hasInfix ''did you mean "kiro-cli"?'' (unknown "kiro-cl");
      "nothing near means no suggestion, and the list" =
        !lib.hasInfix "did you mean" (unknown "gemini")
        && lib.hasInfix "antigravity, claudeAgent, codex" (unknown "gemini");
    } script;

  # What the provider wrappers do beyond their updater switches
  # (updater-switches) and guards (update-guards), from their text and by
  # running them: the tools each puts first on PATH (this set's), the name
  # each program sees itself run as, claude's certificate-store default,
  # opencode's libstdc++ (its file watcher's add-on is loaded from inside
  # the binary, where patching can't reach), cursor's `agent` keeping its
  # name, and every install check being versions.installCheck (tested on a
  # fake program).
  provider-wrappers =
    let
      has = pkg: bin: line: ''
        grep -qxF -- ${lib.escapeShellArg line} ${pkg}/bin/${bin} \
          || { echo ${lib.escapeShellArg "${bin}: its wrapper lacks the line: ${line}"}; exit 1; }
      '';
      onPath =
        pkg: bin: tool:
        has pkg bin "PATH='${tool}/bin'$PATH";
      execAs = pkg: bin: name: ''
        grep -qE '^exec -a "?${name}"? ' ${pkg}/bin/${bin} \
          || { echo "${bin}: doesn't run the program as ${name}"; exit 1; }
      '';
      c = packages.claude-code or null;
      g = packages.grok or null;
      a = packages.antigravity or null;
      o = packages.opencode or null;
      u = packages.cursor-agent or null;
      # Every provider, with exactly what its bin/ holds: the
      # checks below run on each (its bin/, meta, install check, and every
      # ELF file resolving). A new provider fails until it is added here.
      bins = {
        antigravity = [ "agy" ];
        claude-code = [ "claude" ];
        codex = [
          "codex"
          "codex-code-mode-host"
        ];
        cursor-agent = [
          "agent"
          "cursor-agent"
        ];
        fx = [ "fx" ];
        grok = [ "grok" ];
        kiro-cli = [ "kiro-cli" ];
        muse = [ "muse" ];
        opencode = [ "opencode" ];
        pi = [ "pi" ];
      };
      present' = lib.filterAttrs (n: _: packages ? ${n}) bins;
      providerNames = map lib.getName (
        builtins.attrValues (import ../../pkgs/t3code/providers.nix packages)
      );
      unfree = import ../../pkgs/unfree.nix;
      metaOk =
        n:
        let
          p = packages.${n};
        in
        usesInstallCheck n
        && lib.assertMsg (p.dontStrip or false
        ) "${n}: dontStrip must be true (stripping breaks its binaries or isn't wanted)"
        && lib.assertMsg (
          (p.meta.license.shortName == "unfree") == builtins.elem n unfree
        ) "${n}: its licence is unfree exactly when pkgs/unfree.nix lists it"
        && lib.assertMsg (
          p.meta.sourceProvenance == [ lib.sourceTypes.binaryNativeCode ]
        ) "${n}: sourceProvenance must be binaryNativeCode only"
        && lib.assertMsg (
          p.meta.platforms == builtins.attrNames (pinOf n).assets
        ) "${n}: meta.platforms must be its pin's systems"
        && lib.assertMsg (builtins.elem p.meta.mainProgram
          bins.${n}
        ) "${n}: meta.mainProgram must be one of its commands";
      # A package's install check is versions.installCheck, as given (one a
      # package overrode after it would fail here).
      usesInstallCheck =
        n:
        let
          p = packages.${n};
        in
        lib.assertMsg (p.doInstallCheck or false) "${n}: its install check (the version check) must run"
        && lib.assertMsg (builtins.any (d: lib.getName d == "version-check-hook") (
          p.drvAttrs.nativeBuildInputs or [ ]
        )) "${n}: its install check must use nixpkgs' versionCheckHook"
        && lib.assertMsg (
          (p.versionCheckProgramArg or null) == "--version"
        ) "${n}: its version check must run exactly --version"
        && lib.assertMsg (lib.hasPrefix versions.installCheckScript
          (p.postInstallCheck or "")
        ) "${n}: its install check must be versions.installCheck (which also requires --version to exit 0)";
      # The other packages with an install check use the same one.
      others = [
        "t3-unwrapped"
        "t3-unwrapped-nightly"
      ];
      # versions.checkPublishedSha512 on a small known file ("hello\n"): passes
      # with its real SHA-512, fails with a wrong one.
      fakePublished =
        publishedSha512:
        let
          fakePin = {
            name = "fake-published";
            version = "1.2.3";
            assets.${stdenv.hostPlatform.system} = {
              inherit publishedSha512;
            };
          };
        in
        stdenv.mkDerivation {
          pname = "fake-published";
          version = "1.2.3";
          src = pkgs.writeText "fake.deb" "hello\n";
          dontUnpack = true;
          installPhase = versions.checkPublishedSha512 fakePin stdenv.hostPlatform.system + ''
            touch $out
          '';
        };
      badHelloSha512 = "sha512-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==";
      goodHelloSha512 = builtins.convertHash {
        hash = builtins.hashString "sha512" "hello\n";
        hashAlgo = "sha512";
        toHashFormat = "sri";
      };
      # versions.installCheck itself, on a program that prints the version
      # and exits with `status`.
      fakeVersion =
        status:
        stdenv.mkDerivation (
          versions.installCheck { }
          // {
            pname = "fake-version";
            version = "1.2.3";
            dontUnpack = true;
            installPhase = ''
              mkdir -p $out/bin
              printf '#!${stdenv.shell}\necho fake 1.2.3\nexit ${toString status}\n' > $out/bin/fake
              chmod +x $out/bin/fake
            '';
            meta.mainProgram = "fake";
          }
        );
    in
    assert lib.assertMsg (builtins.all (n: bins ? ${n})
      providerNames
    ) "provider-wrappers: every provider in pkgs/t3code/providers.nix needs an entry in bins";
    assert builtins.all metaOk (builtins.attrNames present');
    # (A set without nightly packages, the stable set, lacks one of these.)
    assert builtins.all usesInstallCheck (builtins.filter (n: packages ? ${n}) others);
    runCommand "provider-wrappers"
      {
        nativeBuildInputs = [
          pkgs.patchelf
          pkgs.file
        ];
      }
      (
        # A command that prints the version but fails fails the build; one
        # that exits 0 passes.
        ''
          grep -q 'fake --version exited with status 1' ${pkgs.testers.testBuildFailure (fakeVersion 1)}/testBuildFailure.log \
            || { echo "versions.installCheck let a failing --version pass"; exit 1; }
          [ -x ${fakeVersion 0}/bin/fake ]
          grep -q 'publishedSha512 mismatch' ${pkgs.testers.testBuildFailure (fakePublished badHelloSha512)}/testBuildFailure.log \
            || { echo "versions.checkPublishedSha512 let a mismatched file pass"; exit 1; }
          [ -e ${fakePublished goodHelloSha512} ]
        ''
        + lib.concatStrings (
          lib.mapAttrsToList (n: want: ''
            [ "$(ls -A ${packages.${n}}/bin | sort | paste -sd ' ')" = ${lib.escapeShellArg (toString want)} ] \
              || { echo "${n}: bin holds $(ls -A ${packages.${n}}/bin | paste -sd ' '), not ${toString want}"; exit 1; }
          '') present'
        )
        + lib.optionalString (c != null) (
          onPath c "claude" pkgs.bubblewrap
          + onPath c "claude" pkgs.socat
          + has c "claude" "export CLAUDE_CODE_CERT_STORE=\${CLAUDE_CODE_CERT_STORE-'system'}"
          + execAs c "claude" "claude"
          # The second line behind the guard: with the wrapper's settings, claude
          # itself refuses its update commands and installs nothing.
          + ''
            (
              eval "$(grep -E "^export [A-Z_]+='[^']*'$" ${c}/bin/claude)"
              h=$(mktemp -d)
              out=$(cd $h && HOME=$h timeout 60 ${target c "claude"} update 2>&1 < /dev/null || true)
              case "$out" in *"Updates are disabled"*) ;; *) echo "claude: with its wrapper's settings, update isn't refused by claude itself: $out"; exit 1 ;; esac
              [ ! -e $h/.local ] || { echo "claude: update wrote ~/.local"; exit 1; }
            )
            # The doctor's question about claude's machine policy, against
            # the real claude: its doctor says this exactly when
            # DISABLE_UPDATES is set.
            (
              h=$(mktemp -d)
              out=$(cd $h && timeout 60 env -i HOME=$h DISABLE_UPDATES=1 ${target c "claude"} doctor 2>&1 < /dev/null || true)
              case "$out" in *"Auto-updates: disabled (set by env: DISABLE_UPDATES)"*) ;; *) echo "claude: its doctor no longer says 'Auto-updates: disabled (set by env: DISABLE_UPDATES)', which the t3code-nix doctor reads: $out"; exit 1 ;; esac
            )
          ''
        )
        # The real t3code-nix doctor, with no machine policy here but the
        # switch in the caller's environment and settings, must still warn:
        # it asks claude without them (when Claude is bundled).
        + lib.optionalString (c != null && packages ? doctor) ''
          (
            h=$(mktemp -d)
            mkdir -p $h/.claude
            echo '{"env":{"DISABLE_UPDATES":"1"}}' > $h/.claude/settings.json
            out=$(cd $h && HOME=$h DISABLE_UPDATES=1 timeout 120 ${
              packages.doctor.override {
                t3code = packages.t3code.override { providers = [ "claude" ]; };
              }
            }/bin/t3code-nix-doctor 2>&1 < /dev/null || true)
            case "$out" in *"WARN     claude-code: no machine policy turns its updates off"*) ;; *) echo "doctor: with no machine policy it didn't warn about claude's (the caller's DISABLE_UPDATES and settings must not count):"; echo "$out" | grep -i claude; exit 1 ;; esac
          )
        ''
        + lib.optionalString (g != null) (execAs g "grok" "grok")
        # Every dynamically linked ELF file in these outputs, as built:
        # this set's loader (when it names one) and every needed library
        # found; cursor's Linux add-ons also load in its bundled node.
        + lib.concatMapStrings (n: ''
          while IFS= read -r -d "" f; do
            file -b "$f" | grep -q '^ELF.*dynamically linked' || continue
            case "$(file -b "$f")" in *"${
              if stdenv.hostPlatform.isx86_64 then "x86-64" else "aarch64"
            }"*) ;; *) continue ;; esac
            if [ -e "$(dirname "$f")/.$(basename "$f").wrapbuddy" ]; then
              # wrap-buddy (pkgs/opencode/wrap-buddy.nix) turns the loader
              # header off, leaving the vendor's path in the file, and loads
              # this set's at start: ask the started program what it loaded.
              [ -x "$f" ] || { echo "${n}: ''${f#${packages.${n}}/} is patched by wrap-buddy but can't run"; exit 1; }
              libs=$(timeout -k 5 60 env LD_TRACE_LOADED_OBJECTS=1 "$f" 2>&1) \
                || { echo "${n}: ''${f#${packages.${n}}/} didn't start to list its libraries:"; echo "$libs"; exit 1; }
              case "$libs" in *"${stdenv.cc.bintools.dynamicLinker} "*) ;; *)
                echo "${n}: ''${f#${packages.${n}}/} doesn't start with this set's loader:"; echo "$libs"; exit 1 ;; esac
            else
              i=$(patchelf --print-interpreter "$f" 2>/dev/null || true)
              [ -z "$i" ] || [ "$i" = ${stdenv.cc.bintools.dynamicLinker} ] \
                || { echo "${n}: ''${f#${packages.${n}}/} asks for loader $i"; exit 1; }
              libs=$(${lib.getBin stdenv.cc.libc}/bin/ldd "$f" 2>&1 || true)
            fi
            case "$libs" in *"not found"*) echo "${n}: ''${f#${packages.${n}}/} has unresolved libraries:"; echo "$libs" | grep "not found"; exit 1 ;; esac
          done < <(find ${packages.${n}}/ -type f -print0)
        '') (builtins.attrNames present')
        + lib.optionalString (u != null) ''
          (
            export HOME=$(mktemp -d)
            cd $HOME
            for a in $(find ${u}/libexec/cursor-agent -name '*.node' -path '*linux*' -o -name '*.node' ! -path '*/prebuilds/*' | sort -u); do
              case "$(file -b "$a")" in *"${
                if stdenv.hostPlatform.isx86_64 then "x86-64" else "aarch64"
              }"*) ;; *) continue ;; esac
              ${u}/libexec/cursor-agent/node -e 'require(process.argv[1])' "$a" \
                || { echo "cursor-agent: ''${a#${u}/} doesn't load in its node"; exit 1; }
            done
          )
        ''
        # Both cursor commands put nixpkgs' coreutils on PATH.
        + lib.optionalString (u != null) (
          onPath u "cursor-agent" pkgs.coreutils + onPath u "agent" pkgs.coreutils
        )
        # Each start of cursor writes its opt-out marker for the "Grok agent
        # host" switch when missing (cursor's config folder: CURSOR_CONFIG_DIR,
        # XDG_CONFIG_HOME/cursor, ~/.cursor), keeps an existing one, and
        # starts anyway when it can't write.
        + lib.optionalString (u != null) ''
          (
            # marks BIN MARKERS WHAT [NAME=VALUE...]: BIN started in a fresh
            # home $h (working folder $h/w) with that environment (@ stands
            # for $h) leaves a marker in each folder MARKERS names under $h.
            marks() {
              local b=$1 m=$2 what=$3
              shift 3
              h=$(mktemp -d)
              mkdir $h/w
              (cd $h/w && env HOME=$h "''${@//@/$h}" timeout 60 ${u}/bin/$b --version > /dev/null 2>&1 < /dev/null || true)
              for x in $m; do
                [ -e "$h/$x/grok-switch-opt-out.json" ] || { echo "cursor-agent: $what: $x has no marker"; exit 1; }
              done
            }
            for b in agent cursor-agent; do
              marks $b .cursor "$b with only HOME"
              grep -q '"schema":1' $h/.cursor/grok-switch-opt-out.json \
                || { echo "cursor-agent: $b's marker isn't in cursor's format"; exit 1; }
            done
            marks cursor-agent c "CURSOR_CONFIG_DIR" CURSOR_CONFIG_DIR=@/c
            marks cursor-agent x/cursor "XDG_CONFIG_HOME" XDG_CONFIG_HOME=@/x
            marks cursor-agent "c x/cursor .cursor" "all three set" CURSOR_CONFIG_DIR=@/c XDG_CONFIG_HOME=@/x
            # Every folder cursor could use is marked, with no attempt to
            # repeat its trim(): a value cursor ignores (a lone U+00A0)
            # still leaves ~/.cursor, which cursor then uses, marked; a
            # relative name is marked as given, in the working folder, and
            # an empty HOME means .cursor there.
            marks agent .cursor "a Unicode-space CURSOR_CONFIG_DIR" CURSOR_CONFIG_DIR=$'\302\240'
            marks cursor-agent .cursor "a Unicode-space XDG_CONFIG_HOME" XDG_CONFIG_HOME=$'\302\240'
            marks agent w/$'\351\205\215\347\275\256' "a relative non-ASCII CURSOR_CONFIG_DIR" CURSOR_CONFIG_DIR=$'\351\205\215\347\275\256'
            marks cursor-agent w/rel-dir "a relative CURSOR_CONFIG_DIR" CURSOR_CONFIG_DIR=rel-dir
            marks cursor-agent w/.cursor "an empty HOME" HOME=
            # A folder that can't be written skips none of the others.
            h=$(mktemp -d)
            mkdir $h/ro && chmod 555 $h/ro
            HOME=$h CURSOR_CONFIG_DIR=$h/ro/c XDG_CONFIG_HOME=$h/x timeout 60 ${u}/bin/cursor-agent --version > /dev/null 2>&1 < /dev/null || true
            for m in x/cursor .cursor; do
              [ -e $h/$m/grok-switch-opt-out.json ] || { echo "cursor-agent: an unwritable CURSOR_CONFIG_DIR left $m without a marker"; exit 1; }
            done
            # An existing marker is kept; a read-only home doesn't stop cursor.
            h=$(mktemp -d)
            mkdir -p $h/.cursor && echo keep > $h/.cursor/grok-switch-opt-out.json
            HOME=$h timeout 60 ${u}/bin/cursor-agent --version > /dev/null 2>&1 < /dev/null || true
            [ "$(cat $h/.cursor/grok-switch-opt-out.json)" = keep ] || { echo "cursor-agent: an existing marker was changed"; exit 1; }
            h=$(mktemp -d)
            chmod 555 $h
            HOME=$h timeout 60 ${u}/bin/cursor-agent --version 2>&1 < /dev/null | grep -qF ${lib.escapeShellArg u.version} \
              || { echo "cursor-agent: with a read-only home it didn't start"; exit 1; }
          )
        ''
        # With the wrapper's settings, cursor's own `update` command fails at
        # its update check (exiting non-zero, not by the time limit) and
        # installs nothing: older releases can't fetch from the closed port;
        # newer ones refuse the URL (it must be https on cursor.com or
        # downloads.cursor.com) before fetching, and that refusal must be the
        # last thing they print (a warning followed by a try elsewhere would
        # fail offline here too, and mustn't pass). The menu's /update shares
        # that check (read in cursor's code; no test drives the TUI).
        + lib.optionalString (u != null) ''
          (
            eval "$(grep -E "^export [A-Z_]+='[^']*'$" ${u}/bin/cursor-agent)"
            export PATH=${pkgs.coreutils}/bin
            h=$(mktemp -d)
            status=0
            out=$(cd $h && HOME=$h timeout 60 ${u}/libexec/cursor-agent/cursor-agent update 2>&1 < /dev/null) || status=$?
            [ $status != 0 ] && [ $status != 124 ] || { echo "cursor-agent: its update command exited $status (0: it didn't fail; 124: it hung): $out"; exit 1; }
            last=''${out##*$'\n'}
            case "$out" in
              *"Failed to fetch update info from http://127.0.0.1:9/"*) ;;
              *) [ "$last" = "Error: Update failed: Refusing the update check URL: it has to be an https URL." ] \
                   || { echo "cursor-agent: with its wrapper's settings, its updater didn't stop at the update check: $out"; exit 1; } ;;
            esac
            [ ! -e $h/.local ] || { echo "cursor-agent: update wrote ~/.local"; exit 1; }
          )
        ''
        + lib.optionalString (a != null) (
          execAs a "agy" "agy"
          + ''
            export HOME=$(mktemp -d)
            (cd $HOME && ${a}/bin/agy --help 2>&1 || true) | grep -q '^Usage of agy:' \
              || { echo "agy: its help doesn't call it agy"; exit 1; }
          ''
        )
        + lib.optionalString (o != null) (
          onPath o "opencode" pkgs.fzf
          + onPath o "opencode" pkgs.ripgrep
          + ''
            t=${target o "opencode"}
            # wrap-buddy adds libstdc++ when it starts, not in the headers:
            # ask the started program.
            libs=$(timeout -k 5 60 env LD_TRACE_LOADED_OBJECTS=1 "$t" 2>&1) \
              || { echo "opencode: $t didn't start to list its libraries:"; echo "$libs"; exit 1; }
            case "$libs" in *"libstdc++.so.6 => /nix/store/"*) ;; *)
              echo "opencode: $t doesn't load libstdc++ from the store (its file watcher needs it):"; echo "$libs"; exit 1 ;; esac
          ''
        )
        + lib.optionalString (u != null) ''
          for b in agent cursor-agent; do
            t=${target u "$b"}
            [ "$(basename "$t")" = $b ] || { echo "$b: runs the launcher as $(basename "$t"), so it names itself that"; exit 1; }
            [ "$(readlink -f "$t")" = "$(readlink -f ${u}/libexec/cursor-agent/cursor-agent)" ] \
              || { echo "$b: doesn't run cursor's launcher"; exit 1; }
          done
        ''
        + "touch $out"
      );

  # Background updaters off, as docs/acceptance-matrix.md lists them: each
  # wrapper sets its provider's switch, and each environment switch is still
  # one the program it runs mentions (a release that renamed it would bring
  # its updater back unnoticed). cursor's program is a launcher for its
  # bundled JavaScript, so its whole libexec is searched.
  updater-switches = runCommand "updater-switches" { } (
    let
      # A wrapper sets NAME to exactly VALUE (`--set`), or passes a flag on
      # its exec line (`--add-flags`), before the user's arguments.
      sets = pkg: bin: name: value: {
        inherit pkg bin name;
        line = "export ${name}='${value}'";
        whole = true;
        program = ''"${target pkg bin}"'';
      };
      # The same, for cursor (see above).
      setsJs =
        pkg: bin: name: value:
        sets pkg bin name value // { program = "-r ${pkg}/libexec"; };
      flag = pkg: bin: f: {
        inherit pkg bin;
        line = " ${f} ";
        whole = false;
      };
    in
    lib.concatMapStrings
      (
        c:
        ''
          grep ${lib.optionalString c.whole "-x"} -F -- ${lib.escapeShellArg c.line} ${c.pkg}/bin/${c.bin} \
            | grep -q ${if c.whole then "." else "'\"\\$@\" *$'"} \
            || { echo ${lib.escapeShellArg "${c.bin}: its wrapper lacks: ${c.line}"}; exit 1; }
        ''
        + lib.optionalString c.whole ''
          grep -aqF ${c.name} ${c.program} \
            || { echo "${c.bin}: its program no longer mentions ${c.name}, the switch its wrapper sets"; exit 1; }
        ''
      )
      [
        # codex reads no environment switch for its updater (codex-layout
        # checks it still knows these config keys).
        (flag packages.codex "codex" "-c features.daemon_auto_start=false")
        (flag packages.codex "codex" "-c check_for_update_on_startup=false")
        (sets packages.claude-code "claude" "DISABLE_AUTOUPDATER" "1")
        (sets packages.claude-code "claude" "DISABLE_INSTALLATION_CHECKS" "1")
        (sets packages.claude-code "claude" "DISABLE_UPDATES" "1")
        (setsJs packages.cursor-agent "cursor-agent" "AGENT_CLI_UPDATE_CHECK_URL"
          "http://127.0.0.1:9/cursor-agent-is-installed-by-nix"
        )
        (setsJs packages.cursor-agent "agent" "AGENT_CLI_UPDATE_CHECK_URL"
          "http://127.0.0.1:9/cursor-agent-is-installed-by-nix"
        )
        (sets packages.grok "grok" "GROK_DISABLE_AUTOUPDATER" "1")
        (sets packages.kiro-cli "kiro-cli" "KIRO_NO_AUTO_UPDATE" "1")
        (flag packages.cursor-agent "cursor-agent" "--disable-auto-update")
        (flag packages.cursor-agent "agent" "--disable-auto-update")
        (sets packages.opencode "opencode" "OPENCODE_DISABLE_AUTOUPDATE" "true")
        (sets packages.fx "fx" "FX_AUTO_UPGRADE" "0")
        (sets packages.antigravity "agy" "AGY_CLI_DISABLE_AUTO_UPDATE" "true")
      ]
    + "touch $out"
  );

  # What the static providers and the whole-tree ones
  # install from their vendor's release is the vendor's, as shipped: a lone
  # static executable byte for byte; a whole tree (cursor, pi) with every
  # path present, the same execute bits, and every file byte for byte but
  # the dynamically linked ELF files autoPatchelf patches (and a script's
  # first line, whose shebang is patched). codex: codex-layout.
  as-shipped =
    let
      # The vendor's file FROM (or a path in the check) is OUT.
      file = n: from: out: ''
        [ -x ${out} ] || { echo "${n}: ${out} isn't executable"; exit 1; }
        cmp ${from} ${out} || { echo "${n}: ${out} isn't the vendor's, byte for byte"; exit 1; }
        echo "${n}: as shipped"
      '';
      # The archive's tree FROM (after unpacking) is OUT, by the shell tree().
      tree =
        n: from: out:
        "tree ${n} ${from} ${out}\n";
      unpack = n: "mkdir ${n} && tar -xzf ${packages.${n}.src} -C ${n}\n";
      each = {
        cursor-agent =
          p:
          unpack "cursor-agent"
          + tree "cursor-agent" "cursor-agent/dist-package" "${p}/libexec/cursor-agent"
          # Its static helpers (rg, crepectl, and cursorsandbox on x86_64)
          # are still in the archive, so the comparison covered them.
          + ''
            n=$(find cursor-agent/dist-package -type f -exec file -b {} + | grep -cE 'ELF.*(statically|static-pie) linked' || true)
            [ "$n" -ge ${
              if stdenv.hostPlatform.isx86_64 then "3" else "2"
            } ] || { echo "cursor-agent: found only $n static helpers in its archive"; exit 1; }
          '';
        fx = p: unpack "fx" + file "fx" "fx/fx" (target p "fx");
        grok = p: file "grok" p.src (target p "grok");
        muse = p: file "muse" p.src "${p}/bin/muse";
        pi = p: unpack "pi" + tree "pi" "pi/pi" "${p}/libexec/pi";
      };
    in
    runCommand "as-shipped" { nativeBuildInputs = [ pkgs.file ]; } (
      ''
        tree() {
          local n=$1 a=$2 o=$3 k=0 f rel x y
          while IFS= read -r -d "" f; do
            rel=''${f#"$a"}
            [ -e "$o$rel" ] || [ -L "$o$rel" ] || { echo "$n: its archive's ''${rel#/} is missing"; exit 1; }
            [ -f "$f" ] && [ ! -L "$f" ] || continue
            if [ -x "$f" ]; then x=1; else x=; fi
            if [ -x "$o$rel" ]; then y=1; else y=; fi
            [ "$x" = "$y" ] || { echo "$n: ''${rel#/} is''${x:+ not} executable, unlike its archive's"; exit 1; }
            ! file -b "$f" | grep -q '^ELF.*dynamically linked' || continue
            if head -c 2 "$f" | tr -d '\0' | grep -q '^#!'; then
              cmp <(tail -n +2 "$f") <(tail -n +2 "$o$rel") || { echo "$n: ''${rel#/} differs from its archive's (beyond the shebang)"; exit 1; }
            else
              cmp "$f" "$o$rel" || { echo "$n: ''${rel#/} differs from its archive's"; exit 1; }
            fi
            k=$((k + 1))
          done < <(find "$a" -mindepth 1 -print0)
          [ "$k" -gt 0 ] || { echo "$n: nothing in its archive was compared"; exit 1; }
          echo "$n: its archive's tree as shipped ($k files byte for byte)"
        }
      ''
      + lib.concatStrings (
        lib.mapAttrsToList (n: f: lib.optionalString (packages ? ${n}) (f packages.${n})) each
      )
      + "touch $out"
    );

  # Every provider installs its pin's licence files
  # (versions.installLicenses), byte for byte, in share/licenses/<pin name>
  # (a package may add more from its archive, as fx does).
  # A package whose pin lists none today is also built with a sample entry
  # added to its pin, so a release that starts shipping one gets it.
  licences =
    let
      names = builtins.filter (n: packages ? ${n}) [
        "antigravity"
        "claude-code"
        "codex"
        "cursor-agent"
        "fx"
        "grok"
        "kiro-cli"
        "muse"
        "opencode"
        "pi"
      ];
      base = versions;
      sample = (pinOf "opencode").licenses;
      withSample = base // {
        load = n: base.load n // { licenses = sample; };
      };
      expect =
        pkg: pin:
        lib.concatStrings (
          lib.mapAttrsToList (
            path: l:
            let
              file = fetchurl {
                inherit (l) url hash;
                name = "${pin.name}-${pin.version}-${baseNameOf path}";
              };
            in
            ''
              cmp ${file} ${pkg}/share/licenses/${pin.name}/${baseNameOf path} \
                || { echo "${pkg.name}: share/licenses/${pin.name}/${baseNameOf path} isn't the pin's licence"; exit 1; }
            ''
          ) (pin.licenses or { })
        )
        + ''
          echo "${pkg.name}: ${
            toString (builtins.length (builtins.attrNames (pin.licenses or { })))
          } pinned licence file(s) installed"
        '';
    in
    runCommand "licences" { } (
      lib.concatMapStrings (n: expect packages.${n} (pinOf n)) names
      + lib.concatMapStrings (
        n: expect (packages.${n}.override { versions = withSample; }) (pinOf n // { licenses = sample; })
      ) (builtins.filter (n: (pinOf n).licenses or { } == { }) names)
      + "touch $out"
    );

  # codex's package (pkgs/codex/package.nix) against the vendor's archive;
  # also the wrapper's PATH, the config keys codex must still know and its
  # two licence files by name. Each rule's fail message says what it checks.
  codex-layout =
    runCommand "codex-layout"
      {
        nativeBuildInputs = [
          pkgs.zstd
          pkgs.patchelf
          pkgs.glibc.bin
        ];
        bwrapLine = "PATH='${lib.getBin pkgs.bubblewrap}/bin'$PATH";
      }
      ''
        fail() { echo "codex-layout: $*"; exit 1; }
        pkg=${packages.codex}
        tree=$pkg/libexec/codex
        mkdir vendor && tar --zstd -xf ${packages.codex.src} -C vendor
        diff <(cd vendor && find . | sort) <(cd $tree && find . | sort) \
          || fail "libexec/codex doesn't hold the archive's paths (- archive, + package)"
        # The same files executable as in the archive (rg is a link to nixpkgs').
        diff <(cd vendor && find . -type f -perm /111 ! -path ./codex-path/rg | sort) \
          <(cd $tree && find . -type f -perm /111 | sort) \
          || fail "libexec/codex's executable files differ from the archive's (- archive, + package)"
        isElf() { [ "$(head -c 4 "$1" | od -An -c | tr -d ' ')" = '177ELF' ]; }
        loader=$(cat ${stdenv.cc}/nix-support/dynamic-linker)
        elves=0
        # Every archive path but rg: links keep their target; the voice
        # runtime's ELF files are patched (this set's loader, the same
        # libraries needed, every one found); everything else is byte for
        # byte, and no other ELF file asks for a loader (a vendor binary
        # turning dynamic would fail on NixOS).
        while IFS= read -r -d "" f; do
          v=vendor/$f p=$tree/$f
          if [ -L "$v" ]; then
            [ "$(readlink "$v")" = "$(readlink "$p")" ] || fail "$f: link target changed"
          elif [[ "$f" == ./codex-resources/voice/* ]] && isElf "$v"; then
            elves=$((elves + 1))
            [ "$(patchelf --print-needed "$v")" = "$(patchelf --print-needed "$p")" ] \
              || fail "$f needs other libraries than the archive's"
            if interp=$(patchelf --print-interpreter "$p" 2>/dev/null); then
              [ "$interp" = "$loader" ] || fail "$f: interpreter $interp, not $loader"
            fi
            libs=$(ldd "$p" 2>&1) || fail "$f: ldd failed: $libs"
            case "$libs" in *"not found"*) fail "$f: $(grep 'not found' <<< "$libs")" ;; esac
          else
            cmp -s "$v" "$p" || fail "$f differs from the archive"
            if isElf "$p" && interp=$(patchelf --print-interpreter "$p" 2>/dev/null); then
              fail "$f asks for the loader $interp: only the voice runtime is patched"
            fi
          fi
        done < <(cd vendor && find . \( -type f -o -type l \) ! -path ./codex-path/rg -print0)
        [ "$elves" -gt 0 ] || fail "no ELF files under codex-resources/voice"

        rg=$(readlink -f $tree/codex-path/rg)
        [ "$rg" = "$(readlink -f ${lib.getExe pkgs.ripgrep})" ] \
          || fail "codex-path/rg is $rg, not ${lib.getExe pkgs.ripgrep}"

        grep -qxF -- "$bwrapLine" $pkg/bin/codex || fail "bin/codex doesn't put $bwrapLine first"
        # codex never reads it, and every process codex starts would inherit it.
        ! grep -q DISABLE_AUTOUPDATER $pkg/bin/codex || fail "bin/codex sets DISABLE_AUTOUPDATER"
        for key in daemon_auto_start check_for_update_on_startup; do
          grep -aqF $key $tree/bin/codex || fail "libexec/codex/bin/codex no longer knows the config key $key"
        done
        # licences compares only what the pin lists: these two must stay in it.
        for f in share/licenses/codex/LICENSE share/licenses/codex/NOTICE; do
          [ -s $pkg/$f ] || fail "$f is missing or empty"
        done
        # Its completions and bin/ listing: completions and provider-wrappers.
        [ "$(readlink -f $pkg/bin/codex-code-mode-host)" = "$tree/bin/codex-code-mode-host" ] \
          || fail "bin/codex-code-mode-host isn't libexec/codex/bin/codex-code-mode-host"
        # Also catches the archive dropping one, which the diffs above can't see.
        for f in bin/codex bin/codex-code-mode-host libexec/codex/bin/codex-exec-server; do
          [ -x $pkg/$f ] || fail "$f isn't executable"
        done
        echo "codex-layout: archive tree intact, rg from nixpkgs, $elves voice ELF files resolve"
        touch $out
      '';

  # fx's updater stays off however its settings ask: the wrapper's
  # FX_AUTO_UPGRADE=0 outranks ~/.fx/settings.json's auto_upgrade (fx's
  # documented precedence), which `fx config set` writes. fx reports where
  # each value comes from (`config list --show-origin`, offline); the last
  # line for a key is the one it uses (`config get` doesn't count the
  # environment, so it can't show this). The whole listing goes to the log
  # first, so a renamed key or format still shows what fx said.
  fx-upgrade-off = runCommand "fx-upgrade-off" { } ''
    used() {
      home=$(mktemp -d) && mkdir -m 700 $home/.fx
      echo '{"auto_upgrade":true,"update_channel":"dev"}' > $home/.fx/settings.json
      HOME=$home timeout 30 "$1" config list --show-origin | tee /dev/stderr | grep -P '\tauto_upgrade=' | tail -n 1
    }
    # Unwrapped, the settings file wins, so the comparison means something.
    # Each in an assignment of its own: fx failing stops the build.
    control=$(used ${packages.fx}/libexec/fx/fx)
    [ "$control" = "$(printf 'file:~/.fx/settings.json\tauto_upgrade=true')" ] \
      || { echo "control: fx uses auto_upgrade from: $control"; exit 1; }
    got=$(used ${packages.fx}/bin/fx)
    [ "$got" = "$(printf 'env:FX_AUTO_UPGRADE\tauto_upgrade=false')" ] \
      || { echo "wrapped: fx uses auto_upgrade from: $got"; exit 1; }
    touch $out
  '';

  # Shell completions, where NixOS links them from: the CLI's
  # (pkgs/t3code/wrap.nix) in every CLI package, for the command `t3` (the
  # module's cli.enable installs one of these packages, module-eval), and
  # those of the providers that generate their own.
  completions = runCommand "completions" { } (
    lib.concatMapStrings
      (n: ''
        d=${packages.${n}}/share
        for f in bash-completion/completions/${n} zsh/site-functions/_${n} fish/vendor_completions.d/${n}.fish; do
          [ -s $d/$f ] || { echo "${n}: share/$f is missing or empty"; exit 1; }
        done
        grep -qE '^ *complete .*[ =]${n}$' $d/bash-completion/completions/${n} \
          || { echo "${n}: its bash completion doesn't complete ${n}"; exit 1; }
        head -1 $d/zsh/site-functions/_${n} | grep -qx '#compdef ${n}' \
          || { echo "${n}: its zsh completion doesn't start with #compdef ${n}"; exit 1; }
        grep -q '^complete -c ${n} ' $d/fish/vendor_completions.d/${n}.fish \
          || { echo "${n}: its fish completion doesn't complete ${n}"; exit 1; }
        echo "${n}: completions"
      '')
      (
        builtins.filter (n: packages ? ${n}) [
          "codex"
          "grok"
          "opencode"
        ]
      )
    +
      lib.concatMapStrings
        (t3: ''
          for f in share/bash-completion/completions/t3 share/zsh/site-functions/_t3 share/fish/vendor_completions.d/t3.fish; do
            [ -s ${t3}/$f ] || { echo "${t3.name}: $f is missing or empty"; exit 1; }
          done
          grep -q '^complete -F _t3 t3$' ${t3}/share/bash-completion/completions/t3
          head -1 ${t3}/share/zsh/site-functions/_t3 | grep -qx '#compdef t3'
          grep -q '^complete -c t3 ' ${t3}/share/fish/vendor_completions.d/t3.fish
          echo "${t3.name}: completions for t3"
        '')
        (present [
          packages.t3
          (packages.t3-nightly or null)
        ])
    + "touch $out"
  );
}
