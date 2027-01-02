# Exercises the doctor's diagnostics against simulated systems.
{
  lib,
  packages,
  pkgs,
  runCommand,
  stdenv,
}:
{
  # `t3code-nix doctor` (pkgs/doctor) against fake systems: a good one and
  # many broken ones. Fake nix and systemctl answer from the scenario and
  # log their calls; the home folder is read-only and must stay unchanged.
  # (Not named `doctor`, which would hide the package from the checks.)
  doctor-scenarios =
    let
      fake =
        name: bins:
        runCommand name { } (
          "mkdir -p $out/bin\n"
          + lib.concatMapStrings (b: "printf '#!/bin/sh\\n' > $out/bin/${b}; chmod +x $out/bin/${b}\n") bins
        );
      # Like a wrapped t3: a script that runs a t3-unwrapped build.
      fakeCli =
        name:
        runCommand name { } ''
          mkdir -p $out/bin
          printf '#!/bin/sh\nexec /nix/store/00000000000000000000000000000000-t3-unwrapped-0.1.9/bin/t3 "$@"\n' > $out/bin/t3
          chmod +x $out/bin/t3
        '';
      # Like a desktop app's own CLI (mkDesktopCli, withCli): a script that runs
      # an Electron on the server entry in the app's app.asar.
      fakeDesktopCli =
        name: app:
        runCommand name { } ''
          mkdir -p $out/bin
          printf '#!/bin/sh\nexec "/nix/store/00000000000000000000000000000000-t3code-electron-44.13.3/libexec/electron/t3code" /nix/store/00000000000000000000000000000000-${app}/libexec/t3code/resources/app.asar/apps/server/dist/bin.mjs "$@"\n' > $out/bin/t3
          chmod +x $out/bin/t3
        '';
      desktopCli = fakeDesktopCli "t3-0.1.9" "t3code-unwrapped-0.1.9";
      appWithDesktopCli = fakeDesktopCli "t3code-0.1.9" "t3code-unwrapped-0.1.9";
      # Another packager's Electron app with a t3.
      foreignDesktopCli = fakeDesktopCli "t3code-0.1.8" "t3code-0.1.8";
      cli = fakeCli "t3-0.1.9";
      otherCli = fakeCli "t3-0.1.10";
      foreignCli = fake "t3code-0.1.8" [ "t3" ];
      # A desktop app with its own t3 (withCli): named like the app, its t3
      # runs a t3-unwrapped build.
      appWithCli = fakeCli "t3code-0.1.9";
      # The doctor of a configuration that installs its CLI, or doesn't.
      appCliWith = installed: (doctorWith [ codex ] "on").override { cliInstalled = installed; };
      codex = fake "codex-1.0" [ "codex" ];
      # Executables that only wait: codex stands in for codex's daemon update
      # loop, which the doctor knows by its exe and arguments; helper doesn't.
      waitingCodex = pkgs.runCommandCC "waiting-codex" { } ''
        mkdir -p $out/bin
        printf '#include <unistd.h>\nint main(void) { for (;;) pause(); }\n' > main.c
        $CC -o $out/bin/codex main.c
        cp $out/bin/codex $out/bin/helper
      '';
      # Its `doctor` prints what the scenario puts in its root's claude-doctor
      # file, and exits with claude-doctor-rc (the doctor asks claude about
      # its machine policy).
      claude = runCommand "claude-code-2.0" { } ''
        mkdir -p $out/bin
        cat > $out/bin/claude <<'EOF'
        #!/bin/sh
        [ "''${1-}" = doctor ] || exit 0
        # Shell builtins only: the doctor may run it with a minimal PATH.
        while IFS= read -r l; do echo "$l"; done < "$T3CODE_DOCTOR_ROOT/claude-doctor"
        rc=0; [ ! -e "$T3CODE_DOCTOR_ROOT/claude-doctor-rc" ] || read -r rc < "$T3CODE_DOCTOR_ROOT/claude-doctor-rc"
        exit "$rc"
        EOF
        chmod +x $out/bin/claude
      '';
      # As the wrapper's shim: agy_acp_server.par is a link to agy.
      agy = runCommand "antigravity-3.0" { } ''
        mkdir -p $out/bin
        printf '#!/bin/sh\n' > $out/bin/agy
        chmod +x $out/bin/agy
        ln -s agy $out/bin/agy_acp_server.par
      '';
      cursor = fake "cursor-agent-4.0" [ "agent" ];
      # Bundled, but not in the store (as with `nix run …#doctor`).
      pi = {
        name = "pi-9.0";
        outPath = "/nix/store/00000000000000000000000000000000-pi-9.0";
      };
      cacheUrl = "https://example.cachix.org";
      cacheKey = "example.cachix.org-1:AAAA";
      doctorWith =
        bundled: server:
        packages.doctor.override {
          t3code = {
            name = "t3code-0.1.9";
            passthru.providers = bundled;
          };
          t3 = cli;
          availableProviders = {
            inherit codex pi cursor;
            claudeAgent = claude;
            antigravity = agy;
          };
          cache = {
            url = cacheUrl;
            publicKey = cacheKey;
          };
          inherit server;
        };
      doctor = doctorWith [
        codex
        claude
        agy
        cursor
      ] "on";
      # Claude and antigravity not bundled; pi bundled but missing; codex
      # bundled from another build than the default one.
      otherCodex = fake "codex-1.1" [ "codex" ];
      fewer = doctorWith [
        otherCodex
        pi
      ] "on";
      serverOff = doctorWith [ codex ] "off";
      # Home Manager's doctor (home-manager/module.nix): standalone, as a
      # NixOS module, and with this flake's NixOS module there too; and the
      # NixOS module's.
      hmWith =
        server: args:
        (doctorWith [
          codex
          claude
        ] server).override
          ({ module = "home-manager"; } // args);
      hmOn = hmWith "on" { };
      hmOff = hmWith "off" { };
      hmAsModule = hmWith "on" { asNixosModule = true; };
      # With Home Manager's unit folder elsewhere (its xdg.configHome).
      hmUnitsAt = dir: hmWith "on" { userUnits = "~/${dir}/systemd/user"; };
      hmWithNixos = hmWith "on" {
        asNixosModule = true;
        nixosModule = true;
      };
      nixosOn = (doctorWith [ codex ] "on").override { module = "nixos"; };
      nixosOff = (doctorWith [ codex ] "off").override { module = "nixos"; };
      # Home Manager's nixGL wrapper around an app with its own t3: its bin/t3
      # runs the app's.
      glApp = runCommand "t3code-0.1.9" { } ''
        mkdir -p $out/bin
        printf '#!/bin/sh\nexec %s "$@"\n' ${appWithCli}/bin/t3 > $out/bin/t3
        chmod +x $out/bin/t3
      '';
      glDesktopApp = runCommand "t3code-0.1.9" { } ''
        mkdir -p $out/bin
        printf '#!/bin/sh\nexec %s "$@"\n' ${appWithDesktopCli}/bin/t3 > $out/bin/t3
        chmod +x $out/bin/t3
      '';
      # claude bundled but not on this machine (another build's doctor).
      goneClaude = doctorWith [
        codex
        {
          name = "claude-code-2.0";
          outPath = "/nix/store/00000000000000000000000000000000-claude-code-2.0";
        }
      ] "on";
      withServerHome =
        home:
        (doctorWith [
          codex
          agy
        ] "on").override
          { serverHome = home; };
      serverHome = withServerHome "%h/.t3-server";
      serverHomeSlash = withServerHome "%h/";
      # Relative: under the home folder, where the server runs.
      serverHomeRelative = withServerHome ".t3-server";
      serverUnknown = doctorWith [ codex ] "unknown";
      withServerUsers = users: (doctorWith [ codex ] "on").override { serverUsers = users; };
      serverForBob = withServerUsers [
        "bob"
        "carol"
      ];
      serverForAlice = withServerUsers [
        "alice"
        "bob"
      ];
      serverForRoot = withServerUsers [ "root" ];
      sameVersionClaude = fake "claude-code-2.0" [
        "claude"
        "x"
      ];
      olderCodex = fake "codex-0.9" [ "codex" ];
      # The NixOS-stable set's doctor: the cache doesn't hold it.
      onStable = (doctorWith [ codex ] "on").override { nixpkgs = "stable"; };
      # The desktop app's Electron line, for each kind of choice.
      withElectron =
        electron:
        (doctorWith [ codex ] "on").override {
          t3code = {
            name = "t3code-0.1.9";
            passthru = {
              providers = [ codex ];
              inherit electron;
            };
          };
        };
      electronNixpkgs = withElectron {
        choice = "nixpkgs";
        name = "electron_44-bin";
        version = "44.10.2";
        bundled = "44.10.1";
        reason = "auto: nixpkgs 44.10.2 >= bundled 44.10.1";
      };
      electronFallback = withElectron {
        choice = "bundled";
        name = null;
        version = "44.10.1";
        bundled = "44.10.1";
        reason = "auto: this release's nixpkgs Electron failed t3code-nix's tests on one or both systems (fallback)";
      };
      electronPackage = withElectron {
        choice = "package";
        name = "electron";
        version = "44.9.3";
        bundled = "44.10.1";
        reason = "set to a package (44.9.3, older than bundled 44.10.1)";
      };
      # Usage data: this build's setting for the app and the CLI.
      telemetryWith =
        module: app: cli:
        (doctorWith [ codex ] "on").override {
          inherit module;
          appTelemetry = app;
          cliTelemetry = cli;
          # The CLI's unwrapped package, as a running server's path shows it.
          cliUnwrapped = "/nix/store/00000000000000000000000000000000-t3-unwrapped-0.1.13";
        };
      # With a desktop app's CLI: on an Electron of its own store path, and on
      # the one in the app.
      desktopApp = "/nix/store/00000000000000000000000000000000-t3code-unwrapped-0.1.13";
      desktopEntry = "${desktopApp}/libexec/t3code/resources/app.asar/apps/server/dist/bin.mjs";
      swappedElectron = "/nix/store/00000000000000000000000000000000-t3code-electron-44.13.3/libexec/electron/t3code";
      bundledElectron = "${desktopApp}/libexec/t3code/t3code";
      desktopServerWith =
        electron: telemetry:
        (telemetryWith "nixos" telemetry telemetry).override {
          cliUnwrapped = desktopApp;
          cliElectronExe = electron;
          cliServerEntry = desktopEntry;
        };
      desktopSwapped = desktopServerWith swappedElectron true;
      desktopSwappedOff = desktopServerWith swappedElectron false;
      desktopBundled = desktopServerWith bundledElectron true;
      telemetryOn = telemetryWith "nixos" true true;
      telemetryOnHm = telemetryWith "home-manager" true true;
      # The app given as a store path string.
      appStringDoctor = (doctorWith [ codex ] "on").override {
        t3code = "${pkgs.hello}";
        # And a wrapper's inner app, as a string too.
        appInner = "${pkgs.cowsay}";
      };
      telemetryOff = telemetryWith "nixos" false false;
      telemetryOffHm = telemetryWith "home-manager" false false;
      telemetryMixed = telemetryWith "nixos" false true;
      telemetryServerOnly = (telemetryWith "nixos" "none" false).override { appBrowser = "none"; };
      telemetryStandalone = telemetryWith null false false;
      telemetryStandaloneOn = telemetryWith null true true;
      telemetryUnknown = telemetryWith "nixos" null null;
      # Preview browser: this build's setting for the app and the CLI.
      browserWith =
        module: app: cli:
        (doctorWith [ codex ] "on").override {
          inherit module;
          appBrowser = app;
          cliBrowser = cli;
        };
      browserBundled = browserWith "nixos" true true;
      browserMissing = browserWith "nixos" false false;
      browserMissingHm = browserWith "home-manager" false false;
      browserServerOnly = (browserWith "nixos" "none" false).override { appTelemetry = "none"; };
      browserAppOnly = (browserWith "nixos" false false).override { cliInstalled = false; };
      browserStandalone = browserWith null false false;
      browserUnknown = browserWith "nixos" null null;
      # No providers bundled at all.
      noProvidersNixos = (doctorWith [ ] "on").override { module = "nixos"; };
      noProvidersHm = (doctorWith [ ] "on").override { module = "home-manager"; };
      noProvidersStandalone = doctorWith [ ] "on";
      telemetryServerOff = (telemetryWith "nixos" false false).override { server = "off"; };
      telemetryServerExcluded = (telemetryWith "nixos" false false).override { serverUsers = [ "bob" ]; };
      telemetryAppOnly = (telemetryWith "nixos" false false).override { cliInstalled = false; };
      # Off, installing a CLI, with another app's (or its own app's) t3 first.
      telemetryCliAt = app: (telemetryAppAt app).override { cliInstalled = true; };
      telemetryCliShadowed = telemetryCliAt otherCli;
      telemetryCliOwnApp = telemetryCliAt appWithCli;
      # Under nixGL: installed as a wrapper, its app inside.
      telemetryCliInner = (telemetryCliAt glApp).override { appInner = appWithCli; };
      # An off configuration's app at a known path, with no CLI of its own.
      telemetryAppAt =
        app:
        (telemetryWith "nixos" false false).override {
          cliInstalled = false;
          t3code = {
            name = "t3code-0.1.9";
            outPath = toString app;
            passthru.providers = [ codex ];
          };
        };
      drivers = builtins.attrNames (import ../../pkgs/t3code/providers.nix packages);
    in
    assert lib.assertMsg (
      builtins.attrNames packages.doctor.commands == drivers
    ) "pkgs/doctor: every driver in providers.nix needs its command";
    runCommand "doctor-scenarios"
      {
        nativeBuildInputs = [ pkgs.jq ];
        # Installed, as the app's providers are.
        providers = [
          codex
          claude
          agy
          cursor
          otherCodex
        ];
      }
      ''
        set -u
        work=$(mktemp -d)
        mkdir -p $work/bin
        # Untrusted users' own settings (NIX_USER_CONF_FILES) must not count:
        # this nix answers from the system's files when they're switched off.
        cat > $work/bin/nix <<SH
        #!${stdenv.shell}
        echo "nix \$*" >> $work/calls
        [ ! -e $work/scenario/nix-fails ] || exit 1
        conf=$work/scenario/user
        [ "\''${NIX_USER_CONF_FILES:-}" != /dev/null ] || conf=$work/scenario/system
        case "\$*" in
          *"config show substituters") cat \$conf-substituters ;;
          *"config show trusted-public-keys") cat \$conf-keys ;;
          *"config show trusted-substituters") cat $work/scenario/system-trusted-substituters ;;
          *"store info --json") [ ! -e $work/scenario/info-fails ] || exit 1; cat $work/scenario/storeinfo ;;
          *) exit 1 ;;
        esac
        SH
        # t3code-server's state from the scenario's unit file; t3code.service's
        # from its upstream-unit file, or no answer (as without a user bus).
        cat > $work/bin/systemctl <<SH
        #!${stdenv.shell}
        echo "systemctl \$*" >> $work/calls
        case "\$*" in
          # The server's PID; with mainpid-next, a new one from the next call on.
          *MainPID*)
            cat $work/scenario/mainpid 2>/dev/null || true
            [ ! -e $work/scenario/mainpid-next ] || mv $work/scenario/mainpid-next $work/scenario/mainpid ;;
          *" t3code.service "*) cat $work/scenario/upstream-unit 2>/dev/null || true ;;
          # The manager's unit search path, or a failed call (no user bus).
          *UnitPath*) cat $work/scenario/unitpath 2>/dev/null || exit 1 ;;
          *) cat $work/scenario/unit ;;
        esac
        SH
        chmod +x $work/bin/*

        run() { # doctor, name, expected exit status
          local doc=$1 name=$2 want=$3
          chmod -R u+w $work/home 2>/dev/null || true
          rm -rf "''${work:?}"/home && mkdir -p $work/home && cp -r $work/scenario/home/. $work/home/
          chmod -R a-w $work/home
          before=$(cd $work/home && find . -exec stat -c '%n %s %Y' {} + | sort)
          # The doctor's own tools come from its package: with minimal-path,
          # only the scenario's fakes are on PATH.
          p=$work/scenario/path:$work/bin
          [ -e $work/scenario/minimal-path ] || p=$p:$PATH
          set +e
          if [ -e $work/scenario/no-home ]; then
            env -u HOME -u XDG_CONFIG_HOME T3CODE_DOCTOR_ROOT=$work/scenario/root PATH="$p" \
              $doc/bin/t3code-nix doctor > $work/out 2>&1
          else
            T3CODE_DOCTOR_USER=$(cat $work/scenario/user 2>/dev/null || echo alice) T3CODE_DOCTOR_UID=$(cat $work/scenario/uid 2>/dev/null || echo 1000) \
              T3CODE_HOME=$(cat $work/scenario/t3home 2>/dev/null) HOME=$work/home T3CODE_DOCTOR_ROOT=$work/scenario/root \
              PATH="$p" $doc/bin/t3code-nix doctor > $work/out 2>&1
          fi
          got=$?
          set -e
          echo "== $name (exit $got)"; cat $work/out
          [ "$got" = "$want" ] || { echo "$name: exit $got, expected $want"; exit 1; }
          after=$(cd $work/home && find . -exec stat -c '%n %s %Y' {} + | sort)
          [ "$before" = "$after" ] || { echo "$name: the home folder changed"; exit 1; }
        }
        has() { grep -qF -- "$1" $work/out || { echo "missing: $1"; exit 1; }; }
        hasnt() { if grep -qF -- "$1" $work/out; then echo "unexpected: $1"; exit 1; fi; }
        cmd() { printf '#!/bin/sh\n' > $work/scenario/path/$1; chmod +x $work/scenario/path/$1; }
        nixld() { for ld in lib64/ld-linux-x86-64.so.2 lib/ld-linux-aarch64.so.1; do ln -sfn "$1" $work/scenario/root/$ld; done; }
        noloader() { rm -f "''${work:?}"/scenario/root/lib64/* "''${work:?}"/scenario/root/lib/*; }

        scenario() { # reset the fake system to a good NixOS one
          chmod -R u+w $work/scenario 2>/dev/null || true
          rm -rf "''${work:?}"/scenario "''${work:?}"/calls
          mkdir -p $work/scenario/path $work/scenario/home $work/scenario/root/lib64 $work/scenario/root/lib $work/scenario/root/etc
          touch $work/scenario/root/etc/NIXOS
          # claude reports the module's machine policy (claudeCodePolicy).
          echo 'Auto-updates: disabled (set by env: DISABLE_UPDATES)' > $work/scenario/root/claude-doctor
          for f in system user; do
            echo "${cacheUrl} https://cache.nixos.org/" > $work/scenario/$f-substituters
            echo "cache.nixos.org-1:x ${cacheKey}" > $work/scenario/$f-keys
          done
          : > $work/scenario/system-trusted-substituters
          echo '{"trusted":false,"url":"daemon"}' > $work/scenario/storeinfo
          printf 'loaded\nactive\n' > $work/scenario/unit
          ln -s ${cli}/bin/t3 $work/scenario/path/t3
          nixld /nix/store/x-nix-ld-2.0/libexec/nix-ld
        }
        # A stand-in for upstream's service, running its own download: a unit
        # systemd loads (an empty file would be a mask).
        upunit() { printf '[Service]\nExecStart=%%h/.t3/runtime/t3 serve\n' > "$1"; }
        upstream() { mkdir -p $work/scenario/home/.config/systemd/user; upunit $work/scenario/home/.config/systemd/user/t3code.service; }
        # Antigravity's own download in the T3 home $1, for both systems.
        agydl() { for a in x64 arm64; do mkdir -p "$1/tools/antigravity-acp/linux-$a"; touch "$1/tools/antigravity-acp/linux-$a/active.json"; done; }
        # The doctor run from $work/cwd with PATH=$1: warnings only (exit 0).
        frompath() {
          local got=0
          (cd $work/cwd && HOME=$work/home T3CODE_DOCTOR_ROOT=$work/scenario/root PATH="$1" \
            ${doctor}/bin/t3code-nix doctor > $work/out 2>&1) || got=$?
          [ "$got" = 0 ] || { cat $work/out; echo "PATH=$1: exit $got, expected 0"; exit 1; }
        }
        # The doctor $1 with HOME=$work/h&me: warnings only (exit 0).
        inhome() {
          local got=0
          HOME="$work/h&me" T3CODE_DOCTOR_ROOT=$work/scenario/root PATH="$work/scenario/path:$work/bin:$PATH" \
            $1/bin/t3code-nix doctor > $work/out 2>&1 || got=$?
          [ "$got" = 0 ] || { cat $work/out; echo "h&me: exit $got, expected 0"; exit 1; }
        }

        # Everything right.
        scenario
        run ${doctor} good 0
        has "OK       codex 1.0 (bundled)"
        has "OK       claude-code 2.0 (bundled)"
        has "OK       antigravity 3.0 (bundled)"
        has "OK       cursor-agent: built into T3 Code (its SDK)"
        has "OK       pi: not bundled in this build, and no pi on PATH (T3 Code lists it as not installed)"
        has "OK       binary cache: ${cacheUrl} is set up"
        has "OK       upstream's own service: not installed"
        has "OK       runtimeCompat (nix-ld): on"
        has "OK       server: t3code-server is running"
        has "OK       t3: this build's"
        has "No problems found."
        hasnt "WARN"
        hasnt "PROBLEM"

        # Several things wrong at once, on NixOS without nix-ld.
        scenario
        cmd claude
        cmd agy # not what T3 Code looks for
        cmd agent # cursor's CLI: T3 Code doesn't look for it
        echo "https://cache.nixos.org/" > $work/scenario/system-substituters
        upstream
        noloader
        printf 'loaded\nfailed\n' > $work/scenario/unit
        rm -f "''${work:?}"/scenario/path/t3; cmd t3
        run ${doctor} broken 1
        has "WARN     claude-code: T3 Code uses your claude, installed outside Nix ($work/scenario/path/claude; version not checked), not the bundled 2.0"
        has "OK       antigravity 3.0 (bundled)"
        has "OK       cursor-agent: built into T3 Code"
        has "PROBLEM  binary cache: not set up for the system, and you aren't a trusted user"
        has "PROBLEM  upstream's service is installed"
        has "without nix-ld its downloaded T3 Code can't start"
        has "systemctl --user disable --now t3code.service"
        # Judged by its unit file: check before removing.
        has "check what it runs first (\`systemctl --user cat t3code.service\`; this goes by its unit file, not drop-ins);"
        has "runtimeCompat (nix-ld): off"
        has "PROBLEM  server: t3code-server has failed"
        has "WARN     t3: $work/scenario/path/t3 isn't from Nix"
        has "3 problem(s) found."
        [ "$(grep -c '^  *→ ' $work/out)" = 5 ]

        # The desktop app's Electron, under the header: which and why.
        scenario
        run ${electronNixpkgs} electron-nixpkgs 0
        has "Electron 44.10.2 from nixpkgs (bundled: 44.10.1; auto: nixpkgs 44.10.2 >= bundled 44.10.1)"
        run ${electronFallback} electron-fallback 0
        has "Electron 44.10.1, bundled (auto: this release's nixpkgs Electron failed t3code-nix's tests on one or both systems (fallback))"
        run ${electronPackage} electron-package 0
        has "Electron 44.9.3 from electron (bundled: 44.10.1; set to a package (44.9.3, older than bundled 44.10.1))"
        run ${doctor} electron-none 0
        hasnt "Electron "

        # NixOS stable: named in the header, and the cache line is only
        # information, whatever the cache settings (nix isn't even asked).
        scenario
        echo "https://cache.nixos.org/" > $work/scenario/system-substituters
        run ${onStable} nixos-stable 0
        has "t3code-nix doctor (T3 Code 0.1.9, latest channel, on NixOS stable)"
        has "OK       binary cache: NixOS stable isn't in it, so it's built locally (nothing to do)"
        hasnt "binary cache: not set up"
        [ ! -e $work/calls ] || ! grep -q "^nix " $work/calls
        run ${doctor} not-stable 1
        has "t3code-nix doctor (T3 Code 0.1.9, latest channel)"
        hasnt "on NixOS stable"

        # The cache only in the user's own nix.conf: fine when trusted, not
        # otherwise; a trailing slash is the same URL; trust unknown.
        scenario
        echo "https://cache.nixos.org/" > $work/scenario/system-substituters
        run ${doctor} user-conf-untrusted 1
        has "PROBLEM  binary cache: not set up for the system"
        echo '{"trusted":true,"url":"daemon"}' > $work/scenario/storeinfo
        run ${doctor} user-conf-trusted 0
        has "OK       binary cache: ${cacheUrl} is set up"
        scenario
        echo "${cacheUrl}/ https://cache.nixos.org/" > $work/scenario/system-substituters
        run ${doctor} trailing-slash 0
        has "OK       binary cache: ${cacheUrl} is set up"
        echo "${cacheUrl}?priority=10 https://cache.nixos.org/" > $work/scenario/system-substituters
        run ${doctor} with-query 0
        has "OK       binary cache: ${cacheUrl} is set up"
        # Untrusted, but the system allows the user's own substituter.
        scenario
        echo "https://cache.nixos.org/" > $work/scenario/system-substituters
        echo "${cacheUrl}" > $work/scenario/system-trusted-substituters
        run ${doctor} trusted-substituters 0
        has "OK       binary cache: ${cacheUrl} is set up"
        echo "https://cache.nixos.org/" > $work/scenario/user-substituters
        run ${doctor} trusted-substituters-unused 0
        has "WARN     binary cache: the system allows ${cacheUrl} (trusted-substituters) and has its key, but you don't use it"
        echo "cache.nixos.org-1:x" > $work/scenario/system-keys
        run ${doctor} trusted-substituters-no-key 1
        has "PROBLEM  binary cache: not set up for the system"
        scenario
        echo "${cacheUrl} https://cache.nixos.org/" > $work/scenario/system-substituters
        echo "cache.nixos.org-1:x" > $work/scenario/system-keys
        run ${doctor} system-substituter-no-key 1
        has "PROBLEM  binary cache: not set up for the system"
        scenario
        echo "https://cache.nixos.org/" > $work/scenario/system-substituters
        touch $work/scenario/info-fails
        run ${doctor} info-fails 0
        has "WARN     binary cache: not set up for the system, and the Nix daemon couldn't be asked"

        # Warnings only: a trusted user without the cache, a server
        # restarting, another t3code-nix build's t3, a Nix-packaged
        # provider (and another build of the same version), the command
        # antigravity's shim provides.
        scenario
        for f in system user; do echo "https://cache.nixos.org/" > $work/scenario/$f-substituters; done
        echo '{"trusted":true,"url":"daemon"}' > $work/scenario/storeinfo
        printf 'loaded\nactivating\n' > $work/scenario/unit
        ln -sf ${otherCli}/bin/t3 $work/scenario/path/t3
        ln -s ${olderCodex}/bin/codex $work/scenario/path/codex
        ln -s ${sameVersionClaude}/bin/claude $work/scenario/path/claude
        # A link whose real file has no harness beside it is skipped, even
        # with one beside the link (T3 Code looks beside the real file).
        mkdir -p $work/scenario/real
        printf '#!/bin/sh\n' > $work/scenario/real/agy_acp_server.par; chmod +x $work/scenario/real/agy_acp_server.par
        ln -s $work/scenario/real/agy_acp_server.par $work/scenario/path/agy_acp_server.par
        cmd localharness_external
        run ${doctor} warnings 0
        has "OK       antigravity 3.0 (bundled)"
        cp $work/scenario/path/localharness_external $work/scenario/real/
        run ${doctor} warnings-agy 0
        has "WARN     binary cache: not set up; you're a trusted user"
        has "WARN     server: t3code-server is starting or restarting"
        has "WARN     t3: $work/scenario/path/t3 is t3code-nix's, but another build (t3-0.1.10)"
        has "WARN     codex: T3 Code uses your codex, from another Nix package (codex-0.9"
        has "WARN     claude-code: T3 Code uses your claude, from another build of the same version"
        has "WARN     antigravity: T3 Code uses your agy_acp_server.par, installed outside Nix"
        rm -f "''${work:?}"/scenario/path/localharness_external "''${work:?}"/scenario/real/localharness_external
        # The CLI's name in another case still counts (isAntigravityCli).
        printf '#!/bin/sh\n' > $work/scenario/real/AGY; chmod +x $work/scenario/real/AGY
        ln -sf $work/scenario/real/AGY $work/scenario/path/agy_acp_server.par
        run ${doctor} agy-upper 0
        has "WARN     antigravity: T3 Code uses your agy_acp_server.par, installed outside Nix"

        # Antigravity's own download comes first; upstream's service on a
        # system with nix-ld is only a warning; t3 from another package.
        scenario
        agydl $work/scenario/home/.t3
        upstream
        ln -sf ${foreignCli}/bin/t3 $work/scenario/path/t3
        run ${doctor} antigravity-upstream 0
        has "WARN     antigravity: the app's, CLI's and server's T3 Code uses the runtime it downloaded"
        has "WARN     upstream's service is installed"
        has "fine if you set it up on purpose (cli.allowUpstreamService)"
        has "WARN     t3: $work/scenario/path/t3 comes from another Nix package (t3code-0.1.8)"
        # T3CODE_HOME as T3 Code reads it: `~/…`, `~\…`, padded, or blank.
        for h in '~/.t3' '~\.t3' '  ~/.t3  ' '   '; do
          printf '%s' "$h" > $work/scenario/t3home
          run ${doctor} "t3home '$h'" 0
          has "WARN     antigravity: the app's, CLI's and server's T3 Code uses the runtime it downloaded into $work/home/.t3/tools"
        done
        # A bare `~` is the home folder itself.
        agydl $work/scenario/home
        printf '%s' '~' > $work/scenario/t3home
        run ${doctor} "t3home '~'" 0
        has "WARN     antigravity: the app and CLI's T3 Code uses the runtime it downloaded into $work/home/tools"
        has "WARN     antigravity: the server's T3 Code uses the runtime it downloaded into $work/home/.t3/tools"
        rm -f "''${work:?}"/scenario/t3home

        # Not NixOS: a real loader, no runtimeCompat needed, upstream's
        # service can start; t3 not on PATH.
        scenario
        rm -f "''${work:?}"/scenario/root/etc/NIXOS "''${work:?}"/scenario/path/t3
        noloader
        touch $work/scenario/root/lib64/ld-linux-x86-64.so.2 $work/scenario/root/lib/ld-linux-aarch64.so.1
        upstream
        run ${doctor} not-nixos 0
        has "OK       runtimeCompat: not needed (not NixOS"
        has "WARN     upstream's service is installed"
        has "OK       t3: not on PATH"

        # claude's machine policy, as claude's own doctor reports it.
        has "OK       claude-code: its machine policy keeps its updates off"
        # The same with nothing but the scenario's fakes on PATH: the doctor
        # brings its own tools (without awk, the policy check was once
        # skipped and the doctor said no problems).
        scenario
        touch $work/scenario/minimal-path
        run ${doctor} minimal-path 0
        has "OK       claude-code: its machine policy keeps its updates off"
        hasnt "command not found"
        scenario
        echo 'Auto-updates: enabled' > $work/scenario/root/claude-doctor
        run ${doctor} claude-no-policy 0
        has "WARN     claude-code: no machine policy turns its updates off"
        scenario
        echo 'Auto-updates: disabled (set by env: DISABLE_AUTOUPDATER)' > $work/scenario/root/claude-doctor
        run ${doctor} claude-autoupdater-only 0
        has "WARN     claude-code: no machine policy turns its updates off"
        scenario
        echo '/etc/claude-code/managed-settings.d/20.json: Managed settings document could not be parsed as a JSON object' > $work/scenario/root/claude-doctor
        echo 1 > $work/scenario/root/claude-doctor-rc
        run ${doctor} claude-policy-malformed 1
        has "PROBLEM  claude-code: claude rejects its machine policy: /etc/claude-code/managed-settings.d/20.json: Managed settings document could not be parsed"
        # A claude that couldn't answer (crashed, printed nothing) is a
        # warning, not a problem; so is one with no temporary folder.
        scenario
        : > $work/scenario/root/claude-doctor
        echo 1 > $work/scenario/root/claude-doctor-rc
        run ${doctor} claude-no-answer 0
        has "WARN     claude-code: couldn't ask claude whether a machine policy keeps its updates off"
        scenario
        run ${goneClaude} claude-not-here 0
        has "WARN     claude-code: couldn't ask claude whether a machine policy keeps its updates off: this doctor's claude (/nix/store/00000000000000000000000000000000-claude-code-2.0/bin/claude) isn't on this machine"
        scenario
        TMPDIR=$work/nowhere run ${doctor} claude-no-tmp 0
        has "WARN     claude-code: couldn't ask claude whether a machine policy keeps its updates off: no temporary folder"

        # A codex daemon package left in ~/.codex (the /daemon menu can update
        # it outside Nix) is a warning, not a problem.
        scenario
        mkdir -p $work/scenario/home/.codex/packages/app-server-daemon/releases
        run ${doctor} codex-daemon-package 0
        has "WARN     codex: $work/home/.codex/packages/app-server-daemon is a Codex daemon package folder made outside this flake's wrapper"
        hasnt "update loop from outside Nix"
        # CODEX_HOME moves it: that folder counts, ~/.codex's doesn't.
        mkdir -p $work/scenario/home/alt/packages/app-server-daemon
        CODEX_HOME=$work/home/alt run ${doctor} codex-home-package 0
        has "WARN     codex: $work/home/alt/packages/app-server-daemon is a Codex daemon package folder"
        hasnt "$work/home/.codex/packages"
        rm -r $work/scenario/home/alt/packages
        CODEX_HOME=$work/home/alt run ${doctor} codex-home-elsewhere 0
        hasnt "app-server-daemon"
        # The processes such a package runs, recorded in app-server-daemon/:
        # its daemon (daemon.pid) and its update loop (daemon-updater.pid),
        # which `daemon stop` leaves running. A live one, from a codex outside
        # the store, is named with its PID; anything else isn't.
        state=$work/scenario/home/.codex/app-server-daemon
        mkdir -p $state $work/outside
        cp ${waitingCodex}/bin/codex ${waitingCodex}/bin/helper $work/outside/
        chmod u+w $work/outside/*
        # A record as codex writes one: its PID and identity (this boot's ID,
        # the start time in ticks); $identity can spoil it.
        identity=real
        start() { # pid file, command…: start it, record it
          local file=$1 boot ticks st deadline args
          shift
          "$@" &
          started=$!
          # Wait for exec before recording the PID or letting the caller unlink
          # the executable. Check the first argument too: a decoy runs Bash.
          deadline=$((SECONDS + 10))
          until { mapfile -d "" -n 2 -t args < /proc/$started/cmdline; } 2>/dev/null &&
            [[ ''${args[0]-} == "$1" && ''${args[1]-} == "''${2-}" ]]; do
            kill -0 $started 2>/dev/null || { echo "$1 exited before its PID could be recorded" >&2; exit 1; }
            (( SECONDS < deadline )) || { echo "timed out waiting for $1 to exec" >&2; exit 1; }
            sleep 0.05
          done
          boot=$(< /proc/sys/kernel/random/boot_id)
          { st=$(< /proc/$started/stat) && [ -n "$st" ]; } 2>/dev/null ||
            { echo "$1 exited before its PID could be recorded" >&2; exit 1; }
          read -ra fields <<< "''${st##*) }"
          ticks=''${fields[19]}
          case $identity in
            reused) ticks=$((ticks + 1)) ;;
            otherboot) boot=00000000-0000-0000-0000-000000000000 ;;
          esac
          if [ "$identity" = badtime ]; then
            echo "{\"pid\":$started,\"processStartTime\":\"x\"}" > $state/$file
          elif [ "$identity" = legacy ]; then
            # codex before 0.156: the start time as `ps -o lstart=` prints it
            read -r st < <(${pkgs.procps}/bin/ps -p $started -o lstart=)
            echo "{\"pid\":$started,\"processStartTime\":\"$st\"}" > $state/$file
          else
            echo "{\"pid\":$started,\"processStartTime\":\"x\",\"processIdentity\":{\"bootId\":\"$boot\",\"startTicks\":$ticks}}" > $state/$file
          fi
        }
        stop() { kill $started; wait $started 2>/dev/null || true; }
        start daemon-updater.pid $work/outside/codex app-server daemon pid-update-loop --restore-release x
        run ${doctor} codex-update-loop 0
        has "WARN     codex: a Codex update loop from outside Nix is running (PID $started"
        has "it keeps updating the copy in $work/home/.codex/packages/app-server-daemon"
        has "kill $started"
        stop
        run ${doctor} codex-update-loop-dead 0
        hasnt "update loop from outside Nix"
        hasnt "No such file"
        start daemon.pid $work/outside/codex app-server --listen unix:// --analytics-default-enabled --managed-daemon
        run ${doctor} codex-server 0
        has "WARN     codex: Codex's background server from outside Nix is running (PID $started"
        has "codex app-server daemon stop"
        stop
        rm $state/daemon.pid
        # With the package folder already deleted, its executable too: both
        # are still named, and the loop no longer "keeps updating" anything.
        rm -r $work/scenario/home/.codex/packages
        mkdir -p $work/outside/del && cp $work/outside/codex $work/outside/del/codex
        start daemon-updater.pid $work/outside/del/codex app-server daemon pid-update-loop
        rm $work/outside/del/codex
        run ${doctor} codex-update-loop-deleted 0
        has "WARN     codex: a Codex update loop from outside Nix is running (PID $started"
        hasnt "it keeps updating"
        hasnt "daemon package folder"
        stop
        # Not them: a live process that only mentions it in later arguments;
        # a codex running something else (another command, or the server
        # recorded as the loop); another program with the right
        # arguments; the store's own codex.
        decoy() {
          local name=$1; shift
          start "$@"
          run ${doctor} "$name" 0
          hasnt "from outside Nix is running"
          stop
        }
        decoy codex-loop-args daemon-updater.pid bash -c 'while :; do sleep 1; done' x codex app-server daemon pid-update-loop
        decoy codex-loop-other-codex daemon-updater.pid $work/outside/codex exec app-server daemon pid-update-loop
        decoy codex-loop-server daemon-updater.pid $work/outside/codex app-server --managed-daemon
        decoy codex-loop-not-codex daemon-updater.pid $work/outside/helper app-server daemon pid-update-loop
        decoy codex-loop-store daemon-updater.pid ${waitingCodex}/bin/codex app-server daemon pid-update-loop
        decoy codex-server-other-codex daemon.pid $work/outside/codex exec app-server --managed-daemon
        decoy codex-server-unmanaged daemon.pid $work/outside/codex app-server --listen unix://
        decoy codex-server-store daemon.pid ${waitingCodex}/bin/codex app-server --managed-daemon
        # A record from codex before 0.156 (no processIdentity) whose start
        # time matches is still named.
        identity=legacy
        start daemon.pid $work/outside/codex app-server --listen unix:// --managed-daemon
        run ${doctor} codex-server-legacy 0
        has "WARN     codex: Codex's background server from outside Nix is running (PID $started"
        stop
        start daemon-updater.pid $work/outside/codex app-server daemon pid-update-loop
        run ${doctor} codex-loop-legacy 0
        has "WARN     codex: a Codex update loop from outside Nix is running (PID $started"
        stop
        rm $state/daemon.pid
        # The right codex process, but not the one recorded: a reused PID
        # (another start time), a record from another boot or machine, and
        # a pre-0.156 record whose start time doesn't match.
        for identity in reused otherboot badtime; do
          decoy codex-server-$identity daemon.pid $work/outside/codex app-server --listen unix:// --managed-daemon
          decoy codex-loop-$identity daemon-updater.pid $work/outside/codex app-server daemon pid-update-loop
        done
        identity=real
        rm $state/daemon.pid
        # Another live PID, with no identity at all.
        echo "{\"pid\":$$}" > $state/daemon-updater.pid
        run ${doctor} codex-update-loop-other 0
        hasnt "from outside Nix is running"

        # The server's own home (programs.t3code.server.home) is checked too,
        # and T3 Code's own Codex download is mentioned.
        scenario
        agydl $work/scenario/home/.t3-server
        mkdir -p $work/scenario/home/.t3/tools/codex
        touch $work/scenario/home/.t3/tools/codex/active.json
        run ${serverHome} server-home 0
        has "WARN     antigravity: the server's T3 Code uses the runtime it downloaded into $work/home/.t3-server/tools"
        # Only the server's home has one: the app's PATH check still runs.
        has "OK       antigravity 3.0 (bundled)"
        has "(T3 Code also has its own Codex download in $work/home/.t3/tools/codex"
        hasnt "app-server-daemon"
        mkdir -p $work/elsewhere
        (cd $work/elsewhere && run ${serverHomeRelative} server-home-relative 0)
        has "WARN     antigravity: the server's T3 Code uses the runtime it downloaded into $work/home/.t3-server/tools"
        # A home folder with & in it; server.home = "%h/" is the home itself.
        agydl "$work/h&me/.t3-server"
        agydl "$work/h&me"
        inhome ${serverHome}
        has "the server's T3 Code uses the runtime it downloaded into $work/h&me/.t3-server/tools"
        inhome ${serverHomeSlash}
        has "the server's T3 Code uses the runtime it downloaded into $work/h&me/tools/antigravity-acp"

        # Fewer providers bundled: yours are still found; a bundled one that
        # isn't installed is said; one bundled from another build is that
        # build; an unbundled provider at the default build's path is yours.
        scenario
        cmd claude
        run ${fewer} fewer 0
        has "OK       claude-code: your own claude, installed outside Nix"
        has "OK       antigravity: not bundled in this build, and no agy_acp_server.par on PATH"
        has "WARN     pi 9.0 is bundled, but isn't installed here"
        has "OK       codex 1.1 (bundled)"
        ln -s ${otherCodex}/bin/codex $work/scenario/path/codex
        ln -s ${agy}/bin/agy_acp_server.par $work/scenario/path/agy_acp_server.par
        run ${fewer} fewer-on-path 0
        has "OK       codex 1.1 (bundled)"
        has "OK       antigravity: your own agy_acp_server.par, from another Nix package (antigravity-3.0"

        # PATH as T3 Code reads it: an empty entry is skipped (not the
        # current folder), and an entry is trimmed and unquoted.
        scenario
        mkdir -p $work/cwd "$work/my bin"
        sys=$work/scenario/path:$work/bin:$PATH
        printf '#!/bin/sh\n' > $work/cwd/claude; chmod +x $work/cwd/claude
        frompath "$sys:"
        has "OK       claude-code 2.0 (bundled)"
        printf '#!/bin/sh\n' > "$work/my bin/claude"; chmod +x "$work/my bin/claude"
        frompath " \"$work/my bin\" :$sys"
        has "WARN     claude-code: T3 Code uses your claude, installed outside Nix ($work/my bin/claude; version not checked)"
        frompath "$work/my bin/:$sys"
        has "WARN     claude-code: T3 Code uses your claude, installed outside Nix ($work/my bin/claude; version not checked)"
        # ".." is taken back by text, as path.join does, not through a link.
        mkdir -p $work/elsewhere/sub "$work/elsewhere/my bin"
        ln -s $work/elsewhere/sub $work/link
        printf '#!/bin/sh\n' > "$work/elsewhere/my bin/claude"; chmod +x "$work/elsewhere/my bin/claude"
        frompath "$work/link/../my bin:$sys"
        has "WARN     claude-code: T3 Code uses your claude, installed outside Nix ($work/my bin/claude; version not checked)"
        # A relative entry starting with "-" is a path, not an option.
        mkdir -p $work/cwd/-tools
        ln -s ${sameVersionClaude}/bin/claude $work/cwd/-tools/claude
        frompath "./-tools:$sys"
        has "WARN     claude-code: T3 Code uses your claude, from another build of the same version"
        if grep -q "invalid option" $work/out; then echo "readlink took a path as options"; exit 1; fi
        # Only double quotes are dropped, any number at either end.
        frompath "\"\"$work/my bin:$sys"
        has "WARN     claude-code: T3 Code uses your claude, installed outside Nix ($work/my bin/claude; version not checked)"
        frompath "'$work/my bin':$sys"
        has "OK       claude-code 2.0 (bundled)"

        # The server: not enabled; no unit from this doctor's configuration;
        # enabled but not loaded (systemctl's real answer).
        scenario
        printf 'not-found\ninactive\n' > $work/scenario/unit
        run ${serverOff} server-off 0
        has "OK       server (programs.t3code.server): not enabled"
        run ${serverUnknown} server-unknown 0
        has "OK       server: there's no t3code-server unit"
        run ${doctor} server-not-loaded 0
        has "WARN     server: enabled, but its unit isn't loaded for you"
        # server.users names others (the unit is loaded, and skipped, for
        # everyone): it says whom it runs for; naming this user, the usual
        # answer (after a rebuild that added them, the unit just isn't
        # started yet).
        printf 'loaded\ninactive\n' > $work/scenario/unit
        run ${serverForBob} server-not-for-you 0
        has "OK       server: t3code-server runs for bob carol (programs.t3code.server.users), not for you (alice)"
        hasnt "isn't running"
        run ${serverForAlice} server-for-you 0
        has "WARN     server: t3code-server isn't running"
        # None named: every user but a system one (root here), unless named.
        echo root > $work/scenario/user
        echo 0 > $work/scenario/uid
        run ${doctor} server-system-user 0
        has "OK       server: t3code-server runs for every user that isn't a system user"
        hasnt "isn't running"
        run ${serverForRoot} server-system-user-named 0
        has "WARN     server: t3code-server isn't running"
        # Taken out of server.users while it runs (a rebuild doesn't stop it):
        # still running for this user; failed: reported as failed.
        echo alice > $work/scenario/user
        echo 1000 > $work/scenario/uid
        printf 'loaded\nactive\n' > $work/scenario/unit
        run ${serverForBob} server-left-running 0
        has "WARN     server: t3code-server is still running for you (alice), from before"
        printf 'loaded\nfailed\n' > $work/scenario/unit
        run ${serverForBob} server-left-failed 1
        has "PROBLEM  server: t3code-server has failed"
        # Turned off while it runs: still running, from before.
        printf 'not-found\nactive\n' > $work/scenario/unit
        run ${serverOff} server-off-running 0
        has "WARN     server: programs.t3code.server is off, but t3code-server is still running from before"
        # Masked: say so (running or not); a unit that couldn't be loaded.
        printf 'masked\ninactive\n' > $work/scenario/unit
        run ${serverForAlice} server-masked 0
        has "WARN     server: t3code-server is masked, so it can't start"
        printf 'masked\nactive\n' > $work/scenario/unit
        run ${serverForAlice} server-masked-running 0
        has "WARN     server: t3code-server is masked, but still running"
        # Masked in your own config folder (a link to /dev/null, systemd's
        # FragmentPath) over the NixOS module's: the mask, not another
        # owner's unit, nor a second unit.
        mkdir -p $work/scenario/root/etc/systemd/user $work/scenario/home/.config/systemd/user
        echo ${lib.escapeShellArg "Description=${packages.doctor.unitDescription}"} > $work/scenario/root/etc/systemd/user/t3code-server.service
        ln -s /dev/null $work/scenario/home/.config/systemd/user/t3code-server.service
        printf 'masked\ninactive\n%s\n' $work/home/.config/systemd/user/t3code-server.service > $work/scenario/unit
        run ${nixosOn} server-masked-own 0
        has "WARN     server: t3code-server is masked, so it can't start"
        has "systemctl --user unmask t3code-server"
        hasnt "systemd loaded"
        hasnt "there are two t3code-server units"
        # Masked for every user in /etc (NixOS's enable = false): the system
        # config, not a user unmask.
        rm $work/scenario/home/.config/systemd/user/t3code-server.service
        rm $work/scenario/root/etc/systemd/user/t3code-server.service
        ln -s /dev/null $work/scenario/root/etc/systemd/user/t3code-server.service
        printf 'masked\ninactive\n/etc/systemd/user/t3code-server.service\n' > $work/scenario/unit
        run ${nixosOn} server-masked-system 0
        has "it's masked for every user (/etc/systemd/user/t3code-server.service), from the NixOS config (systemd.user.services.t3code-server.enable = false writes that mask, or an environment.etc entry can): undo it there and rebuild, then \`systemctl --user daemon-reload\`"
        hasnt "systemctl --user unmask t3code-server"
        hasnt "sudo systemctl --global unmask"
        # Not on NixOS: one made by hand, a global unmask.
        rm $work/scenario/root/etc/NIXOS
        run ${nixosOn} server-masked-system-not-nixos 0
        has "it's masked for every user (/etc/systemd/user/t3code-server.service): \`sudo systemctl --global unmask t3code-server\`, then \`systemctl --user daemon-reload\`"
        # A Home Manager unit folder that is /etc's: still the global unmask.
        run ${hmWith "on" { userUnits = "/etc/systemd/user"; }} server-masked-system-hm-units 0
        has "it's masked for every user (/etc/systemd/user/t3code-server.service): \`sudo systemctl --global unmask t3code-server\`"
        hasnt "systemctl --user unmask t3code-server"
        touch $work/scenario/root/etc/NIXOS
        # The same mask, for a user server.users leaves out: still the mask.
        run ${withServerUsers [ "bob" ]} server-masked-system-excluded 0
        has "it's masked for every user (/etc/systemd/user/t3code-server.service)"
        hasnt "name yourself in programs.t3code.server.users"
        # Even with XDG_CONFIG_HOME at /etc: a global mask, not the user's own.
        XDG_CONFIG_HOME=/etc run ${withServerUsers [ "bob" ]} server-masked-system-excluded-xdg 0
        has "it's masked for every user (/etc/systemd/user/t3code-server.service)"
        hasnt "name yourself in programs.t3code.server.users"
        # A runtime mask that wins on its own (nothing in your folder or /etc,
        # which systemd reads first), for you or for every user, and one in a
        # folder unmask doesn't touch.
        rm $work/scenario/root/etc/systemd/user/t3code-server.service
        printf 'masked\ninactive\n/run/user/1000/systemd/user/t3code-server.service\n' > $work/scenario/unit
        run ${nixosOn} server-masked-runtime 0
        has "it's a runtime mask (/run/user/1000/systemd/user/t3code-server.service): unmask it with \`systemctl --user unmask --runtime t3code-server\`"
        printf 'masked\ninactive\n/run/systemd/user/t3code-server.service\n' > $work/scenario/unit
        run ${nixosOn} server-masked-runtime-global 0
        has "it's a runtime mask for every user (/run/systemd/user/t3code-server.service): \`sudo systemctl --global unmask --runtime t3code-server\`, then \`systemctl --user daemon-reload\`"
        # For a user server.users leaves out, even with XDG_CONFIG_HOME at /run:
        # a global mask, not the user's own.
        XDG_CONFIG_HOME=/run run ${withServerUsers [ "bob" ]} server-masked-runtime-global-excluded 0
        has "it's a runtime mask for every user (/run/systemd/user/t3code-server.service)"
        hasnt "name yourself in programs.t3code.server.users"
        printf 'masked\ninactive\n/run/user/1000/systemd/generator.early/t3code-server.service\n' > $work/scenario/unit
        run ${nixosOn} server-masked-generator 0
        has "it's masked by /run/user/1000/systemd/generator.early/t3code-server.service, a folder none of systemctl's unmask commands works on"
        # Masked in your data folder: plain unmask doesn't work there.
        printf 'masked\ninactive\n%s\n' $work/home/.local/share/systemd/user/t3code-server.service > $work/scenario/unit
        run ${nixosOn} server-masked-data 0
        has "it's masked by $work/home/.local/share/systemd/user/t3code-server.service, a folder none of systemctl's unmask commands works on"
        echo ${lib.escapeShellArg "Description=${packages.doctor.unitDescription}"} > $work/scenario/root/etc/systemd/user/t3code-server.service
        ln -s /dev/null $work/scenario/home/.config/systemd/user/t3code-server.service
        printf 'masked\ninactive\n%s\n' $work/home/.config/systemd/user/t3code-server.service > $work/scenario/unit
        # Your own mask, for a user server.users leaves out: it stops only
        # yours, which doesn't run for you anyway.
        run ${withServerUsers [ "bob" ]} server-masked-own-excluded 0
        has "runs for bob (programs.t3code.server.users), not for you (alice)"
        hasnt "is masked"
        # The same for your runtime or data folder's mask: yours alone.
        printf 'masked\ninactive\n/run/user/1000/systemd/user/t3code-server.service\n' > $work/scenario/unit
        run ${withServerUsers [ "bob" ]} server-masked-runtime-excluded 0
        has "runs for bob (programs.t3code.server.users), not for you (alice)"
        hasnt "is masked"
        printf 'masked\ninactive\n%s\n' $work/home/.local/share/systemd/user/t3code-server.service > $work/scenario/unit
        run ${withServerUsers [ "bob" ]} server-masked-data-excluded 0
        has "runs for bob (programs.t3code.server.users), not for you (alice)"
        printf 'masked\ninactive\n%s\n' $work/home/.config/systemd/user/t3code-server.service > $work/scenario/unit
        # An empty file is a mask too.
        rm $work/scenario/home/.config/systemd/user/t3code-server.service
        : > $work/scenario/home/.config/systemd/user/t3code-server.service
        run ${nixosOn} server-masked-own-empty 0
        has "WARN     server: t3code-server is masked, so it can't start"
        hasnt "there are two t3code-server units"
        rm $work/scenario/home/.config/systemd/user/t3code-server.service $work/scenario/root/etc/systemd/user/t3code-server.service
        for state in bad-setting error; do
          printf '%s\ninactive\n' "$state" > $work/scenario/unit
          run ${serverForAlice} "server-load-state-$state" 1
          has "PROBLEM  server: t3code-server's unit couldn't be loaded"
        done
        rm $work/scenario/user $work/scenario/uid

        # No nix; a nix that fails; no HOME at all.
        scenario
        mv $work/bin/nix $work/bin/nix.off
        run ${doctor} no-nix 0
        has "WARN     binary cache: can't check, nix isn't on PATH"
        mv $work/bin/nix.off $work/bin/nix
        scenario
        touch $work/scenario/nix-fails
        run ${doctor} nix-fails 0
        has "WARN     binary cache: can't check (\`nix config show\` failed)"
        hasnt "trusted user"
        scenario
        touch $work/scenario/no-home
        run ${doctor} no-home 0
        has "No problems found."

        # The app's own t3 (withCli): fine when the configuration installs no
        # CLI; shadowing the configuration's when it does.
        scenario
        ln -sf ${appWithCli}/bin/t3 $work/scenario/path/t3
        run ${appCliWith false} app-own-t3 0
        has "OK       t3: the app's own ($work/scenario/path/t3, withCli)"
        # The flake's own doctor (nix run .#doctor) doesn't know; no warning.
        run ${doctor} app-own-t3-standalone 0
        has "OK       t3: the app's own ($work/scenario/path/t3, withCli)"
        run ${appCliWith true} app-t3-shadows 0
        has "WARN     t3: $work/scenario/path/t3 is the app's own t3 (withCli, t3code-0.1.9), ahead of the t3 this configuration installs"
        has "put the profile with programs.t3code's t3 first on PATH, or remove the app with withCli from the other profile"
        # With usage data off: another app's t3 may not have the setting.
        run ${telemetryCliShadowed} app-t3-shadows-telemetry 0
        has "ahead of the t3 this configuration installs; this build's telemetry setting may not apply to it"
        run ${telemetryCliInner} app-inner-t3-shadows-telemetry 0
        has "ahead of the t3 this configuration installs"
        hasnt "may not apply to it"
        run ${telemetryCliOwnApp} app-own-t3-shadows-telemetry 0
        has "ahead of the t3 this configuration installs"
        hasnt "may not apply to it"
        has "→ put the profile with programs.t3code's t3 first on PATH"
        hasnt "or remove the app with withCli"

        # An app's own t3 behind Home Manager's nixGL wrapper is still the
        # app's own.
        scenario
        ln -sf ${glApp}/bin/t3 $work/scenario/path/t3
        run ${appCliWith false} app-own-t3-nixgl 0
        has "OK       t3: the app's own ($work/scenario/path/t3, withCli)"

        # The same of a t3 that runs on the app's Electron: the app's own,
        # behind nixGL too; the module's, this build's or another; and
        # another packager's, which isn't ours.
        for app in ${appWithDesktopCli} ${glDesktopApp}; do
          scenario
          ln -sf $app/bin/t3 $work/scenario/path/t3
          run ${appCliWith false} app-own-desktop-t3 0
          has "OK       t3: the app's own ($work/scenario/path/t3, withCli)"
          run ${appCliWith true} app-desktop-t3-shadows 0
          has "WARN     t3: $work/scenario/path/t3 is the app's own t3 (withCli, t3code-0.1.9), ahead of the t3 this configuration installs"
        done
        scenario
        ln -sf ${desktopCli}/bin/t3 $work/scenario/path/t3
        run ${(appCliWith true).override { t3 = desktopCli; }} desktop-t3 0
        has "OK       t3: this build's ($work/scenario/path/t3)"
        run ${appCliWith true} desktop-t3-other-build 0
        has "WARN     t3: $work/scenario/path/t3 is t3code-nix's, but another build (t3-0.1.9)"
        ln -sf ${foreignDesktopCli}/bin/t3 $work/scenario/path/t3
        run ${appCliWith true} foreign-desktop-t3 0
        has "WARN     t3: $work/scenario/path/t3 comes from another Nix package (t3code-0.1.8), not t3code-nix"

        # Home Manager's doctor: its options' names, lingering, and no
        # ConditionUser (a UID below 1000 runs it too).
        scenario
        printf 'not-found\ninactive\n' > $work/scenario/unit
        run ${hmOff} hm-server-off 0
        has "OK       server (programs.t3code-nix.server): not enabled"
        printf 'loaded\ninactive\n' > $work/scenario/unit
        echo root > $work/scenario/user
        echo 0 > $work/scenario/uid
        run ${hmOn} hm-server-stopped 0
        has "WARN     server: t3code-server isn't running"
        has "at boot it needs lingering: \`loginctl enable-linger\` (on NixOS, users.users.<you>.linger = true)"
        hasnt "every user that isn't a system user"
        rm $work/scenario/user $work/scenario/uid
        printf 'not-found\nactive\n' > $work/scenario/unit
        run ${hmOff} hm-server-off-running 0
        has "WARN     server: programs.t3code-nix.server is off, but t3code-server is still running from before (a switch didn't stop it)"
        printf 'not-found\ninactive\n' > $work/scenario/unit
        run ${hmOn} hm-server-not-loaded 0
        has "check that you switched with Home Manager's systemd integration on"

        # The machine settings' fixes, by where Home Manager runs.
        machine() { # doctor, name, expected fix
          echo "https://cache.nixos.org/" > $work/scenario/system-substituters
          echo 'Auto-updates: enabled' > $work/scenario/root/claude-doctor
          run $1 $2 1
          has "PROBLEM  binary cache: not set up for the system"
          has "WARN     claude-code: no machine policy turns its updates off"
          [ "$(grep -cF -- "$3" $work/out)" = 2 ] || { echo "$2: not twice: $3"; exit 1; }
        }
        scenario
        machine ${hmWithNixos} hm-fix-nixos-module "this flake's NixOS module does it for you: programs.t3code."
        has "programs.t3code.binaryCache = true (the default) in the NixOS config"
        has "programs.t3code.claudeCodePolicy = true (the default) in the NixOS config"
        machine ${hmAsModule} hm-fix-as-module "Home Manager can't: import this flake's NixOS module in the NixOS config"
        machine ${hmOn} hm-fix-standalone-nixos "the NixOS module can't see a standalone Home Manager: add the README's lines"
        rm $work/scenario/root/etc/NIXOS
        # A single-user Nix (no daemon): no restart.
        machine ${hmOn} hm-fix-elsewhere "Home Manager can't (it's a machine setting): "
        has "add ${cacheUrl} and its key to /etc/nix/nix.conf (extra-substituters, extra-trusted-public-keys)"
        hasnt "restart the Nix daemon"
        # A multi-user one: restart its daemon after.
        # A plain file there isn't a daemon's socket.
        mkdir -p $work/scenario/root/nix/var/nix/daemon-socket
        touch $work/scenario/root/nix/var/nix/daemon-socket/socket
        machine ${hmOn} hm-fix-elsewhere-file "Home Manager can't (it's a machine setting): "
        hasnt "restart the Nix daemon"
        rm $work/scenario/root/nix/var/nix/daemon-socket/socket
        ${pkgs.python3}/bin/python3 -I -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' $work/scenario/root/nix/var/nix/daemon-socket/socket
        machine ${hmOn} hm-fix-elsewhere-daemon "Home Manager can't (it's a machine setting): "
        has "add ${cacheUrl} and its key to /etc/nix/nix.conf (extra-substituters, extra-trusted-public-keys), then restart the Nix daemon (\`sudo systemctl restart nix-daemon\`)"
        has "in /etc/claude-code/managed-settings.d/10-t3code-nix.json"

        # This flake's units carry its Description; others in the same
        # places are someone else's.
        ourunit() { mkdir -p "$(dirname "$1")"; echo ${lib.escapeShellArg "Description=${packages.doctor.unitDescription}"} > "$1"; }
        otherunit() { mkdir -p "$(dirname "$1")"; echo 'Description=Something else' > "$1"; }
        sysu=$work/scenario/root/etc/systemd/user/t3code-server.service
        ownu=$work/scenario/home/.config/systemd/user/t3code-server.service

        # Both modules' units, and which one systemd loaded as it reports it
        # (unknown, then each case).
        scenario
        ourunit $sysu; ourunit $ownu
        run ${hmOn} two-units 0
        has "WARN     server: there are two t3code-server units, the NixOS module's ($sysu) and your own, from Home Manager ($work/home/.config/systemd/user/t3code-server.service)"
        has "turn one of them off: programs.t3code.server in the NixOS config, or programs.t3code-nix.server in Home Manager's"
        # No FragmentPath: unknown.
        has "which one systemd uses couldn't be read"
        printf 'loaded\ninactive\n%s\n' $work/home/.config/systemd/user/t3code-server.service > $work/scenario/unit
        run ${hmOn} two-units-own-loaded 0
        has "and your own, from Home Manager ($work/home/.config/systemd/user/t3code-server.service); yours shadows the system one for you"
        printf 'loaded\ninactive\n/etc/systemd/user/t3code-server.service\n' > $work/scenario/unit
        run ${hmOn} two-units-system-loaded 0
        has "; systemd loaded the system one, so yours isn't used"
        printf 'loaded\ninactive\n%s\n' $work/home/.config/systemd/user/other/t3code-server.service > $work/scenario/unit
        run ${hmOn} two-units-third-loaded 0
        has "; systemd loaded neither, but $work/home/.config/systemd/user/other/t3code-server.service"
        # Yours a link to the system one, which systemd reports loading. This
        # pins the outcome only: under the fake root the unrooted
        # FragmentPath doesn't exist, so it can't tell the order of the exact
        # and -ef comparisons apart (that needs an empty root).
        rm $ownu; ln -s $sysu $ownu
        printf 'loaded\ninactive\n/etc/systemd/user/t3code-server.service\n' > $work/scenario/unit
        run ${hmOn} two-units-linked 0
        has "; systemd loaded the system one, so yours isn't used"
        rm $ownu; ourunit $ownu
        printf 'not-found\ninactive\n\n' > $work/scenario/unit
        run ${hmOn} two-units-none-loaded 0
        has "; systemd has loaded neither yet"
        # Masked elsewhere (--runtime) over two real units: still two units,
        # and the mask. (systemd reads ~/.config and /etc first, so this is a
        # load from before they were there: no daemon-reload since.)
        mkdir -p $work/scenario/root/run/user/1000/systemd/user
        ln -s /dev/null $work/scenario/root/run/user/1000/systemd/user/t3code-server.service
        printf 'masked\ninactive\n/run/user/1000/systemd/user/t3code-server.service\n' > $work/scenario/unit
        run ${hmOn} two-units-runtime-mask 0
        has "there are two t3code-server units"
        has "systemd loaded a mask over both (/run/user/1000/systemd/user/t3code-server.service;"
        has "t3code-server is masked, so it can't start"
        # A runtime mask: plain unmask wouldn't remove it.
        has "it's a runtime mask (/run/user/1000/systemd/user/t3code-server.service): unmask it with \`systemctl --user unmask --runtime t3code-server\`"
        rm -r $work/scenario/root/run/user/1000/systemd
        # From what systemd reports, not the file: masked with none there.
        run ${hmOn} two-units-runtime-mask-reported 0
        has "systemd loaded a mask over both (/run/user/1000/systemd/user/t3code-server.service;"
        # Your mask replaced by a unit before a daemon-reload: still the mask.
        printf 'masked\ninactive\n%s\n' $work/home/.config/systemd/user/t3code-server.service > $work/scenario/unit
        run ${hmOn} two-units-mask-replaced 0
        has "systemd loaded a mask over both ($work/home/.config/systemd/user/t3code-server.service;"
        hasnt "yours shadows the system one"
        # Back to the scenario's own answer (loaded, running) for what follows.
        printf 'loaded\nactive\n' > $work/scenario/unit
        # An app given as a store path string: the doctor still knows its path.
        data=$(sed -n 's|^\. \(/nix/store/[^ ]*-t3code-nix-doctor-data\)$|\1|p' ${appStringDoctor}/bin/t3code-nix-doctor)
        grep -qE "^APP='?${builtins.unsafeDiscardStringContext "${pkgs.hello}"}'?$" "$data" \
          || { echo "the doctor's data has no APP for an app given as a string"; exit 1; }
        grep -qE "^APP_INNER='?${builtins.unsafeDiscardStringContext "${pkgs.cowsay}"}'?$" "$data" \
          || { echo "the doctor's data has no APP_INNER for an inner app given as a string"; exit 1; }
        # Someone else's in /etc (on NixOS, from the NixOS config), and in
        # your folder: named as such, with fixes that apply to them.
        otherunit $sysu; otherunit $ownu
        run ${nixosOn} two-units-others 0
        has "there are two t3code-server units, a system-wide one, not t3code-nix's ($sysu) and your own, not t3code-nix's ($work/home/.config/systemd/user/t3code-server.service)"
        has "turn one of them off: whatever in the NixOS config writes it, or remove $work/home/.config/systemd/user/t3code-server.service"
        hasnt "programs.t3code.server in the NixOS config"

        # Not on NixOS, someone else's unit in /etc.
        scenario
        rm $work/scenario/root/etc/NIXOS
        otherunit $sysu; ourunit $ownu
        printf 'loaded\nactive\n/etc/systemd/user/t3code-server.service\n' > $work/scenario/unit
        run ${hmOn} system-unit-elsewhere 0
        has "a system-wide one, not t3code-nix's ($sysu)"
        has "remove $sysu"
        has "systemd loaded a system-wide (not t3code-nix's) t3code-server unit"
        hasnt "the NixOS module's"

        # The unit systemd loaded is the other module's: said so, and none of
        # this configuration's claims about it.
        scenario
        ourunit $sysu
        printf 'loaded\nactive\n/etc/systemd/user/t3code-server.service\n' > $work/scenario/unit
        run ${hmOn} loaded-nixos-hm-on 0
        has "WARN     server: systemd loaded the NixOS module's t3code-server unit (/etc/systemd/user/t3code-server.service, active), not this configuration's"
        run ${hmOff} loaded-nixos-hm-off 0
        has "OK       server: systemd loaded the NixOS module's t3code-server unit (/etc/systemd/user/t3code-server.service, active); programs.t3code-nix.server is off"
        hasnt "still running from before"
        # A description that only starts like ours belongs to a foreign unit.
        echo ${lib.escapeShellArg "Description=${packages.doctor.unitDescription} custom"} > $sysu
        run ${nixosOn} loaded-system-description-prefix 0
        has "WARN     server: systemd loaded a system-wide (not t3code-nix's) t3code-server unit"
        hasnt "OK       server: t3code-server is running"
        # The NixOS doctor with its server off and someone else's unit in /etc.
        otherunit $sysu
        run ${nixosOff} loaded-system-nixos-off 0
        has "OK       server: systemd loaded a system-wide (not t3code-nix's) t3code-server unit (/etc/systemd/user/t3code-server.service, active); programs.t3code.server is off"
        scenario
        ourunit $ownu
        printf 'loaded\nactive\n%s\n' $work/home/.config/systemd/user/t3code-server.service > $work/scenario/unit
        run ${nixosOff} loaded-hm-nixos-off 0
        has "OK       server: systemd loaded Home Manager's t3code-server unit ($work/home/.config/systemd/user/t3code-server.service, active); programs.t3code.server is off"
        run ${nixosOn} loaded-hm-nixos-on 0
        has "WARN     server: systemd loaded Home Manager's t3code-server unit"
        # Its own: the usual checks.
        run ${hmOn} loaded-own 0
        has "OK       server: t3code-server is running"
        # A unit of your own there that isn't this flake's.
        otherunit $ownu
        run ${nixosOn} loaded-user-nixos-on 0
        has "WARN     server: systemd loaded your own (not t3code-nix's) t3code-server unit"
        # Someone else's from anywhere else (~/.local/share/systemd/user).
        otheru=$work/home/.local/share/systemd/user/t3code-server.service
        mkdir -p $work/scenario/home/.local/share/systemd/user
        echo 'Description=Something else' > $work/scenario/home/.local/share/systemd/user/t3code-server.service
        printf 'loaded\nactive\n%s\n' $otheru > $work/scenario/unit
        run ${hmOff} loaded-foreign-hm-off 0
        has "OK       server: systemd loaded another (not t3code-nix's) t3code-server unit ($otheru, active); programs.t3code-nix.server is off"
        hasnt "still running from before"
        # Home Manager's own t3code.service, in Home Manager's folder.
        scenario
        mkdir -p $work/scenario/home/hm-config/systemd/user
        echo 'ExecStart=/nix/store/00000000000000000000000000000000-t3code-0.1.8/bin/t3 serve' > $work/scenario/home/hm-config/systemd/user/t3code.service
        run ${hmUnitsAt "hm-config"} nix-unit-hm-folder 0
        has "runs a T3 Code from Nix (Home Manager's own programs.t3code.server, likely), beside t3code-server"

        # A running unit whose file is gone (removed with no switch to stop
        # it): whose is unknown, so the usual warning, still running.
        scenario
        printf 'loaded\nactive\n%s\n' $work/home/.config/systemd/user/t3code-server.service > $work/scenario/unit
        run ${hmOff} unit-file-gone 0
        has "WARN     server: programs.t3code-nix.server is off, but t3code-server is still running from before"
        # t3code.service in both folders: each is checked.
        scenario
        upstream
        mkdir -p $work/scenario/home/hm-config/systemd/user
        echo 'ExecStart=/nix/store/00000000000000000000000000000000-t3code-0.1.8/bin/t3 serve' > $work/scenario/home/hm-config/systemd/user/t3code.service
        run ${hmUnitsAt "hm-config"} t3code-service-both 0
        has "upstream's service is installed ($work/home/.config/systemd/user/t3code.service)"
        has "t3code.service ($work/home/hm-config/systemd/user/t3code.service) runs a T3 Code from Nix"
        # systemd's answer decides: the unit it loaded, not a copy elsewhere;
        # a mask isn't a service; one it has none of isn't loaded.
        scenario
        upstream
        mkdir -p $work/scenario/home/hm-config/systemd/user
        echo 'ExecStart=/nix/store/00000000000000000000000000000000-t3code-0.1.8/bin/t3 serve' > $work/scenario/home/hm-config/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/home/.config/systemd/user/t3code.service > $work/scenario/upstream-unit
        run ${hmUnitsAt "hm-config"} t3code-service-loaded 0
        has "upstream's service is installed ($work/home/.config/systemd/user/t3code.service)"
        hasnt "hm-config/systemd/user/t3code.service"
        printf 'masked\ninactive\n/dev/null\n' > $work/scenario/upstream-unit
        noloader
        run ${hmUnitsAt "hm-config"} t3code-service-masked 0
        has "OK       t3code.service is masked (not in use)"
        hasnt "upstream's service is installed"
        printf 'masked\nactive\n/dev/null\n' > $work/scenario/upstream-unit
        run ${hmUnitsAt "hm-config"} t3code-service-masked-running 0
        has "WARN     t3code.service is masked, but still running"
        # systemd has none: neither copy is loaded, upstream's (no nix-ld
        # here) nor the Nix one.
        printf 'not-found\ninactive\n\n' > $work/scenario/upstream-unit
        run ${hmUnitsAt "hm-config"} t3code-service-not-loaded 0
        has "OK       t3code.service ($work/home/.config/systemd/user/t3code.service) is there, but systemd hasn't loaded it"
        has "OK       t3code.service ($work/home/hm-config/systemd/user/t3code.service) is there, but systemd hasn't loaded it"
        hasnt "can't start"

        # Loaded from a file removed since, still running; and one installed
        # for every user in /etc (no per-user uninstall advice).
        scenario
        printf 'loaded\nactive\n%s\n' $work/home/.config/systemd/user/t3code.service > $work/scenario/upstream-unit
        run ${hmOn} t3code-service-file-gone 0
        has "WARN     t3code.service is still running, from a unit file that's gone ($work/home/.config/systemd/user/t3code.service)"
        hasnt "upstream's own service: not installed"
        scenario
        mkdir -p $work/scenario/root/etc/systemd/user
        upunit $work/scenario/root/etc/systemd/user/t3code.service
        printf 'loaded\ninactive\n/etc/systemd/user/t3code.service\n' > $work/scenario/upstream-unit
        run ${hmOn} t3code-service-system 0
        has "it's installed for every user ($work/scenario/root/etc/systemd/user/t3code.service): have it removed from the system's configuration"
        hasnt "t3 service uninstall"

        # Deleted and reloaded while it runs: systemd has none, and it runs.
        scenario
        printf 'not-found\nactive\n\n' > $work/scenario/upstream-unit
        run ${hmOn} t3code-service-gone-reloaded 0
        has "WARN     t3code.service is still running, though its unit file is gone"
        hasnt "upstream's own service: not installed"
        # Your config folder outside your home folder (XDG_CONFIG_HOME): yours.
        scenario
        mkdir -p $work/xdg/systemd/user
        upunit $work/xdg/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/xdg/systemd/user/t3code.service > $work/scenario/upstream-unit
        XDG_CONFIG_HOME=$work/xdg run ${hmOn} t3code-service-xdg 0
        has "t3 service uninstall"
        hasnt "installed for every user"
        rm -r $work/xdg
        # Even as an XDG_CONFIG_HOME, a system folder's unit is everyone's.
        scenario
        mkdir -p $work/scenario/root/etc/systemd/user
        upunit $work/scenario/root/etc/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/scenario/root/etc/systemd/user/t3code.service > $work/scenario/upstream-unit
        XDG_CONFIG_HOME=$work/scenario/root/etc run ${hmOn} t3code-service-xdg-system 0
        has "it's installed for every user ($work/scenario/root/etc/systemd/user/t3code.service)"
        hasnt "t3 service uninstall"
        # A distribution's package, outside /etc: installed for every user.
        scenario
        mkdir -p $work/scenario/root/usr/lib/systemd/user
        upunit $work/scenario/root/usr/lib/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/scenario/root/usr/lib/systemd/user/t3code.service > $work/scenario/upstream-unit
        run ${hmOn} t3code-service-package 0
        has "it's installed for every user ($work/scenario/root/usr/lib/systemd/user/t3code.service)"
        hasnt "t3 service uninstall"
        # Your data folder outside your home folder (XDG_DATA_HOME): yours.
        scenario
        mkdir -p $work/xdgdata/systemd/user
        upunit $work/xdgdata/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/xdgdata/systemd/user/t3code.service > $work/scenario/upstream-unit
        XDG_DATA_HOME=$work/xdgdata run ${hmOn} t3code-service-xdg-data 0
        has "systemctl --user disable --now t3code.service\` and delete"
        hasnt "installed for every user"
        # Anywhere else: not claimed as everyone's.
        XDG_DATA_HOME=$work/elsewhere run ${hmOn} t3code-service-unknown-place 0
        has "it's not in one of your folders or systemd's own for every user ($work/xdgdata/systemd/user/t3code.service), so whose it is isn't known here"
        hasnt "installed for every user"
        rm -r $work/xdgdata
        # Your data folder under /run (removable media) or your runtime
        # folder: still yours, not everyone's or a runtime unit.
        scenario
        mkdir -p $work/scenario/root/run/media/alice/data/systemd/user
        upunit $work/scenario/root/run/media/alice/data/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/scenario/root/run/media/alice/data/systemd/user/t3code.service > $work/scenario/upstream-unit
        XDG_DATA_HOME=$work/scenario/root/run/media/alice/data run ${hmOn} t3code-service-xdg-data-media 0
        has "systemctl --user disable --now t3code.service\` and delete"
        hasnt "installed for every user"
        scenario
        mkdir -p $work/scenario/rt/data/systemd/user
        upunit $work/scenario/rt/data/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/scenario/rt/data/systemd/user/t3code.service > $work/scenario/upstream-unit
        XDG_RUNTIME_DIR=$work/scenario/rt XDG_DATA_HOME=$work/scenario/rt/data run ${hmOn} t3code-service-xdg-data-runtime 0
        has "systemctl --user disable --now t3code.service\` and delete"
        hasnt "runtime unit of yours"
        # XDG_DATA_HOME with a trailing slash: still yours.
        XDG_RUNTIME_DIR=$work/scenario/rt XDG_DATA_HOME=$work/scenario/rt/data/ run ${hmOn} t3code-service-xdg-data-slash 0
        has "systemctl --user disable --now t3code.service\` and delete"
        # A generator's, in your runtime folder: it comes back from the
        # generator.
        scenario
        mkdir -p $work/scenario/rt/systemd/generator.late
        upunit $work/scenario/rt/systemd/generator.late/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/scenario/rt/systemd/generator.late/t3code.service > $work/scenario/upstream-unit
        XDG_RUNTIME_DIR=$work/scenario/rt run ${hmOn} t3code-service-generator 0
        has "a generator writes it into your runtime folder ($work/scenario/rt/systemd/generator.late/t3code.service)"
        hasnt "installed for every user"
        # XDG_DATA_HOME pointing at a system folder: still everyone's.
        scenario
        mkdir -p $work/scenario/root/usr/share/systemd/user
        upunit $work/scenario/root/usr/share/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/scenario/root/usr/share/systemd/user/t3code.service > $work/scenario/upstream-unit
        XDG_DATA_HOME=$work/scenario/root/usr/share run ${hmOn} t3code-service-xdg-data-system 0
        has "it's installed for every user ($work/scenario/root/usr/share/systemd/user/t3code.service)"
        hasnt "t3 service uninstall"
        # The user manager's unit search path, where it answers: its own
        # folders (from its .control entries and its layout), not this
        # shell's. Your config folder elsewhere: yours, upstream's installer's.
        scenario
        mkdir -p $work/mcfg/systemd/user
        upunit $work/mcfg/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/mcfg/systemd/user/t3code.service > $work/scenario/upstream-unit
        echo "$work/mcfg/systemd/user.control /run/user/1000/systemd/user.control /run/user/1000/systemd/transient /run/user/1000/systemd/generator.early $work/mcfg/systemd/user /etc/xdg/systemd/user /etc/systemd/user /run/user/1000/systemd/user /run/systemd/user /run/user/1000/systemd/generator $work/mdata/systemd/user /usr/share/systemd/user /usr/lib/systemd/user /run/user/1000/systemd/generator.late" > $work/scenario/unitpath
        run ${hmOn} t3code-service-manager-config 0
        has "t3 service uninstall"
        hasnt "whose it is isn't known"
        # Without that answer, the same folder is of no known kind.
        rm $work/scenario/unitpath
        run ${hmOn} t3code-service-manager-config-unasked 0
        has "whose it is isn't known"
        # Its data folder (the entry after its runtime generator one): yours,
        # disable and delete.
        mkdir -p $work/scenario/home/mdata/systemd/user
        upunit $work/scenario/home/mdata/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/home/mdata/systemd/user/t3code.service > $work/scenario/upstream-unit
        echo "$work/mcfg/systemd/user.control /run/user/1000/systemd/user.control /run/user/1000/systemd/transient /run/user/1000/systemd/generator.early $work/mcfg/systemd/user /etc/systemd/user /run/user/1000/systemd/user /run/systemd/user /run/user/1000/systemd/generator $work/home/mdata/systemd/user /usr/lib/systemd/user /run/user/1000/systemd/generator.late" > $work/scenario/unitpath
        run ${hmOn} t3code-service-manager-data 0
        has "systemctl --user disable --now t3code.service\` and delete $work/home/mdata/systemd/user/t3code.service"
        # Attached (a portable service): portablectl detach.
        mkdir -p $work/mcfg/systemd/user.attached
        upunit $work/mcfg/systemd/user.attached/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/mcfg/systemd/user.attached/t3code.service > $work/scenario/upstream-unit
        run ${hmOn} t3code-service-attached 0
        has "it's attached as a portable service of yours ($work/mcfg/systemd/user.attached/t3code.service): \`portablectl --user detach --now\` its image (stopping it first)"
        # The runtime folder's: until logout, detached with --runtime.
        mkdir -p $work/mrt/systemd/user.attached
        upunit $work/mrt/systemd/user.attached/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/mrt/systemd/user.attached/t3code.service > $work/scenario/upstream-unit
        echo "$work/mcfg/systemd/user.control $work/mrt/systemd/user.control $work/mrt/systemd/transient $work/mcfg/systemd/user $work/mrt/systemd/user $work/mrt/systemd/user.attached $work/mrt/systemd/generator $work/mdata/systemd/user" > $work/scenario/unitpath
        run ${hmOn} t3code-service-attached-runtime 0
        has "\`portablectl --user detach --runtime --now\` its image (stopping it first)"
        # Your config folder's control one (systemctl set-property): yours.
        mkdir -p $work/mcfg/systemd/user.control
        upunit $work/mcfg/systemd/user.control/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/mcfg/systemd/user.control/t3code.service > $work/scenario/upstream-unit
        run ${hmOn} t3code-service-control 0
        has "systemctl --user disable --now t3code.service\` and delete $work/mcfg/systemd/user.control/t3code.service"
        # An answer of another shape (SYSTEMD_UNIT_PATH, or a quoted entry):
        # this shell's folders stand in, so the manager's config folder is of
        # no known kind again.
        printf 'loaded\ninactive\n%s\n' $work/mcfg/systemd/user/t3code.service > $work/scenario/upstream-unit
        echo "/srv/units $work/mcfg/systemd/user" > $work/scenario/unitpath
        run ${hmOn} t3code-service-unitpath-other-shape 0
        has "whose it is isn't known"
        echo "$work/mcfg/systemd/user.control /run/user/1000/systemd/user.control /run/user/1000/systemd/transient '/mnt/My Data/systemd/user' $work/mcfg/systemd/user" > $work/scenario/unitpath
        run ${hmOn} t3code-service-unitpath-quoted 0
        has "whose it is isn't known"
        rm -r $work/mcfg $work/mrt
        # The manager answers, systemd has no t3code.service, and a file sits
        # in this shell's config folder: still looked at.
        scenario
        mkdir -p $work/scenario/home/.config/systemd/user
        upunit $work/scenario/home/.config/systemd/user/t3code.service
        printf 'not-found\ninactive\n\n' > $work/scenario/upstream-unit
        echo "$work/elsewhere/systemd/user.control /run/user/1000/systemd/user.control /run/user/1000/systemd/transient $work/elsewhere/systemd/user /etc/systemd/user /run/user/1000/systemd/generator $work/home/.local/share/systemd/user" > $work/scenario/unitpath
        run ${hmOn} t3code-service-shell-folder 0
        has "t3code.service ($work/home/.config/systemd/user/t3code.service) is there, but systemd hasn't loaded it"
        # The manager's own config folder at /etc: every user's folders first.
        scenario
        mkdir -p $work/scenario/root/etc/systemd/user
        upunit $work/scenario/root/etc/systemd/user/t3code.service
        printf 'loaded\ninactive\n/etc/systemd/user/t3code.service\n' > $work/scenario/upstream-unit
        echo "/etc/systemd/user.control /run/user/1000/systemd/user.control /run/user/1000/systemd/transient /etc/systemd/user /run/user/1000/systemd/generator $work/home/.local/share/systemd/user" > $work/scenario/unitpath
        run ${hmOn} t3code-service-manager-config-etc 0
        has "it's installed for every user ($work/scenario/root/etc/systemd/user/t3code.service)"
        # A profile's folder where the data home would be (no data home in
        # the list): not taken for it.
        scenario
        mkdir -p $work/scenario/home/.nix-profile/share/systemd/user
        upunit $work/scenario/home/.nix-profile/share/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/home/.nix-profile/share/systemd/user/t3code.service > $work/scenario/upstream-unit
        echo "$work/home/.config/systemd/user.control /run/user/1000/systemd/user.control /run/user/1000/systemd/transient $work/home/.config/systemd/user /run/user/1000/systemd/generator $work/home/.nix-profile/share/systemd/user" > $work/scenario/unitpath
        run ${hmOn} t3code-service-no-data-home 0
        has "it comes from a package in your own Nix profile"
        # A package's, by where it is, whatever XDG list holds it: your own
        # Nix profile, the system's, your NixOS per-user profile's (etc/xdg).
        scenario
        mkdir -p $work/scenario/home/.nix-profile/share/systemd/user
        upunit $work/scenario/home/.nix-profile/share/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/home/.nix-profile/share/systemd/user/t3code.service > $work/scenario/upstream-unit
        run ${hmOn} t3code-service-own-profile 0
        has "it comes from a package in your own Nix profile ($work/home/.nix-profile/share/systemd/user/t3code.service)"
        mkdir -p $work/scenario/root/run/current-system/sw/share/systemd/user
        upunit $work/scenario/root/run/current-system/sw/share/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/scenario/root/run/current-system/sw/share/systemd/user/t3code.service > $work/scenario/upstream-unit
        run ${hmOn} t3code-service-system-profile 0
        has "it's installed for every user ($work/scenario/root/run/current-system/sw/share/systemd/user/t3code.service)"
        mkdir -p $work/scenario/root/etc/profiles/per-user/alice/etc/xdg/systemd/user
        upunit $work/scenario/root/etc/profiles/per-user/alice/etc/xdg/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/scenario/root/etc/profiles/per-user/alice/etc/xdg/systemd/user/t3code.service > $work/scenario/upstream-unit
        run ${hmOn} t3code-service-per-user-xdg 0
        has "it comes from a package in your NixOS per-user profile"
        # Your other profiles, and the system's default profile and store.
        mkdir -p $work/scenario/home/.local/state/nix/profile/share/systemd/user
        upunit $work/scenario/home/.local/state/nix/profile/share/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/home/.local/state/nix/profile/share/systemd/user/t3code.service > $work/scenario/upstream-unit
        run ${hmOn} t3code-service-profile-state 0
        has "it comes from a package in your own Nix profile"
        for sysprof in nix/var/nix/profiles/default/share/systemd/user nix/store/00000000000000000000000000000000-systemd/example/systemd/user; do
          mkdir -p $work/scenario/root/$sysprof
          upunit $work/scenario/root/$sysprof/t3code.service
          printf 'loaded\ninactive\n%s\n' $work/scenario/root/$sysprof/t3code.service > $work/scenario/upstream-unit
          run ${hmOn} t3code-service-system-$(echo $sysprof | cut -d/ -f2-4 | tr / -) 0
          has "it's installed for every user ($work/scenario/root/$sysprof/t3code.service)"
        done
        # An XDG_DATA_DIRS entry of no known kind outside your home folder:
        # not claimed as anyone's.
        mkdir -p $work/srvshare/systemd/user
        upunit $work/srvshare/systemd/user/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/srvshare/systemd/user/t3code.service > $work/scenario/upstream-unit
        run ${hmOn} t3code-service-xdg-dirs-entry 0
        has "whose it is isn't known"
        rm -r $work/srvshare
        # A mask in the manager's runtime folder (its second .control entry),
        # which this shell's differs from; for a user server.users leaves out,
        # their own; and one in a search-path folder of no known kind.
        scenario
        printf 'masked\ninactive\n/run/user/2000/systemd/user/t3code-server.service\n' > $work/scenario/unit
        echo "$work/home/.config/systemd/user.control /run/user/2000/systemd/user.control /run/user/2000/systemd/transient $work/home/.config/systemd/user /etc/systemd/user /run/user/2000/systemd/user /run/systemd/user /run/user/2000/systemd/generator $work/home/.local/share/systemd/user /usr/lib/systemd/user /srv/units" > $work/scenario/unitpath
        run ${nixosOn} server-masked-manager-runtime 0
        has "it's a runtime mask (/run/user/2000/systemd/user/t3code-server.service): unmask it with \`systemctl --user unmask --runtime t3code-server\`"
        run ${withServerUsers [ "bob" ]} server-masked-manager-runtime-excluded 0
        has "runs for bob (programs.t3code.server.users), not for you (alice)"
        rm $work/scenario/unitpath
        run ${nixosOn} server-masked-manager-runtime-unasked 0
        has "it's masked by /run/user/2000/systemd/user/t3code-server.service, a folder none of systemctl's unmask commands works on"
        # Someone else's t3code-server in the manager's config folder (from its
        # search path, not this shell's): your own, not another place's.
        mkdir -p $work/mcfg2/systemd/user
        echo 'Description=Something else' > $work/mcfg2/systemd/user/t3code-server.service
        printf 'loaded\ninactive\n%s\n' $work/mcfg2/systemd/user/t3code-server.service > $work/scenario/unit
        echo "$work/mcfg2/systemd/user.control /run/user/1000/systemd/user.control /run/user/1000/systemd/transient $work/mcfg2/systemd/user /etc/systemd/user /run/user/1000/systemd/user /run/user/1000/systemd/generator $work/home/.local/share/systemd/user" > $work/scenario/unitpath
        run ${hmOn} server-other-manager-config 0
        has "systemd loaded your own (not t3code-nix's) t3code-server unit"
        rm $work/scenario/unitpath
        run ${hmOn} server-other-manager-config-unasked 0
        has "systemd loaded another (not t3code-nix's) t3code-server unit"
        rm -r $work/mcfg2
        echo "$work/home/.config/systemd/user.control /run/user/2000/systemd/user.control /run/user/2000/systemd/transient /srv/units" > $work/scenario/unitpath
        # A mask in Home Manager's unit folder, when it isn't systemd's config
        # folder: not a plain unmask target.
        mkdir -p $work/scenario/home/hm-config/systemd/user
        printf 'masked\ninactive\n%s\n' $work/home/hm-config/systemd/user/t3code-server.service > $work/scenario/unit
        run ${hmUnitsAt "hm-config"} server-masked-hm-folder 0
        has "a folder none of systemctl's unmask commands works on"
        echo "$work/home/.config/systemd/user.control /run/user/2000/systemd/user.control /run/user/2000/systemd/transient /srv/units" > $work/scenario/unitpath
        printf 'masked\ninactive\n/srv/units/t3code-server.service\n' > $work/scenario/unit
        run ${nixosOn} server-masked-in-path 0
        has "it's masked by /srv/units/t3code-server.service, a folder none of systemctl's unmask commands works on"
        # A shared folder right after the runtime generator one (the data home
        # left out of the list): not taken for yours, so for a user
        # server.users leaves out, a mask there is still reported.
        printf 'masked\ninactive\n/srv/team/share/systemd/user/t3code-server.service\n' > $work/scenario/unit
        echo "$work/home/.config/systemd/user.control /run/user/1000/systemd/user.control /run/user/1000/systemd/transient $work/home/.config/systemd/user /etc/systemd/user /run/user/1000/systemd/user /run/user/1000/systemd/generator /srv/team/share/systemd/user" > $work/scenario/unitpath
        run ${withServerUsers [ "bob" ]} server-masked-shared-data 0
        has "t3code-server is masked, so it can't start"
        hasnt "runs for bob"
        # Nor when this shell's XDG_DATA_HOME names that shared folder: with
        # the manager answering, your data folder comes from its list only.
        XDG_DATA_HOME=/srv/team/share run ${withServerUsers [ "bob" ]} server-masked-shared-data-shell 0
        has "t3code-server is masked, so it can't start"
        hasnt "runs for bob"
        # A SYSTEMD_UNIT_PATH that imitates the layout but lacks the runtime
        # transient entry: not taken for systemd's own.
        printf 'masked\ninactive\n/srv/one/systemd/user/t3code-server.service\n' > $work/scenario/unit
        echo "/srv/one/systemd/user.control /srv/two/systemd/user.control /srv/one/systemd/user" > $work/scenario/unitpath
        run ${nixosOn} server-masked-unit-path-override 0
        has "a folder none of systemctl's unmask commands works on"
        hasnt "unmask it with \`systemctl --user unmask t3code-server\`"
        # HOME with a trailing slash, or empty: your folders still found, and
        # no folder taken for yours by an empty one.
        printf 'masked\ninactive\n/srv/team/share/systemd/user/t3code-server.service\n' > $work/scenario/unit
        echo "$work/home/.config/systemd/user.control /run/user/1000/systemd/user.control /run/user/1000/systemd/transient $work/home/.config/systemd/user /run/user/1000/systemd/generator $work/home/.local/share/systemd/user" > $work/scenario/unitpath
        for h in "$work/home/" ""; do
          T3CODE_DOCTOR_USER=alice T3CODE_DOCTOR_UID=1000 HOME="$h" T3CODE_DOCTOR_ROOT=$work/scenario/root \
            PATH="$work/scenario/path:$work/bin:$PATH" ${withServerUsers [ "bob" ]}/bin/t3code-nix doctor > $work/out 2>&1 && got=0 || got=$?
          grep -q "t3code-server is masked, so it can't start" $work/out \
            || { echo "HOME='$h': a shared folder's mask for a left-out user wasn't reported"; cat $work/out; exit 1; }
          [ "$got" = 0 ] || { echo "HOME='$h': exit $got, expected 0"; cat $work/out; exit 1; }
        done
        printf 'masked\ninactive\n%s\n' $work/home/.local/share/systemd/user/t3code-server.service > $work/scenario/unit
        T3CODE_DOCTOR_USER=alice T3CODE_DOCTOR_UID=1000 HOME="$work/home/" T3CODE_DOCTOR_ROOT=$work/scenario/root \
          PATH="$work/scenario/path:$work/bin:$PATH" ${withServerUsers [ "bob" ]}/bin/t3code-nix doctor > $work/out 2>&1 && got=0 || got=$?
        grep -q "runs for bob (programs.t3code.server.users), not for you (alice)" $work/out \
          || { echo "HOME with a trailing slash: your data folder's mask wasn't your own"; cat $work/out; exit 1; }
        [ "$got" = 0 ] || { echo "HOME with a trailing slash (data folder): exit $got, expected 0"; cat $work/out; exit 1; }
        # And Home Manager's unit folder given as ~/ (USER_UNITS): someone
        # else's t3code-server there is still in your own folder.
        mkdir -p $work/scenario/home/hm-config/systemd/user
        echo 'Description=Something else' > $work/scenario/home/hm-config/systemd/user/t3code-server.service
        printf 'loaded\ninactive\n%s\n' $work/home/hm-config/systemd/user/t3code-server.service > $work/scenario/unit
        chmod -R u+w $work/home; rm -rf "''${work:?}"/home && mkdir -p $work/home && cp -r $work/scenario/home/. $work/home/
        T3CODE_DOCTOR_USER=alice T3CODE_DOCTOR_UID=1000 HOME="$work/home/" T3CODE_DOCTOR_ROOT=$work/scenario/root \
          PATH="$work/scenario/path:$work/bin:$PATH" ${hmUnitsAt "hm-config"}/bin/t3code-nix doctor > $work/out 2>&1 && got=0 || got=$?
        grep -q "systemd loaded your own (not t3code-nix's) t3code-server unit" $work/out \
          || { echo "HOME with a trailing slash: Home Manager's ~/ unit folder wasn't yours"; cat $work/out; exit 1; }
        [ "$got" = 0 ] || { echo "HOME with a trailing slash (Home Manager's folder): exit $got, expected 0"; cat $work/out; exit 1; }
        rm -r $work/scenario/home/hm-config

        # From your own NixOS per-user profile: a package in your configs.
        scenario
        mkdir -p $work/scenario/root/etc/profiles/per-user/alice/share/systemd/user
        upunit $work/scenario/root/etc/profiles/per-user/alice/share/systemd/user/t3code.service
        printf 'loaded\ninactive\n/etc/profiles/per-user/alice/share/systemd/user/t3code.service\n' > $work/scenario/upstream-unit
        run ${hmOn} t3code-service-own-profile-xdg 0
        has "it comes from a package in your NixOS per-user profile ($work/scenario/root/etc/profiles/per-user/alice/share/systemd/user/t3code.service): remove that package"
        has "users.users.<you>.packages in the NixOS config, or Home Manager's home.packages with useUserPackages; then rebuild"

        # A runtime unit of yours (systemd-run --user, edit --runtime):
        # disable and delete it, nothing to remove from any configuration.
        scenario
        mkdir -p $work/scenario/rt/systemd/transient
        upunit $work/scenario/rt/systemd/transient/t3code.service
        printf 'loaded\ninactive\n%s\n' $work/scenario/rt/systemd/transient/t3code.service > $work/scenario/upstream-unit
        XDG_RUNTIME_DIR=$work/scenario/rt run ${hmOn} t3code-service-runtime 0
        has "it's a runtime unit of yours ($work/scenario/rt/systemd/transient/t3code.service): \`systemctl --user disable --runtime --now t3code.service\`"
        hasnt "installed for every user"

        # The same folder spelt another way (here a link): reported once.
        scenario
        upstream
        ln -s .config $work/scenario/home/cfg-link
        run ${hmUnitsAt "cfg-link"} t3code-service-once 0
        [ "$(grep -c "upstream's service is installed" $work/out)" = 1 ] || { echo "reported more than once"; exit 1; }

        # The flake's doctor doesn't know a module: the usual checks.
        scenario
        ourunit $sysu
        printf 'loaded\nactive\n/etc/systemd/user/t3code-server.service\n' > $work/scenario/unit
        run ${doctor} loaded-unknown 0
        has "OK       server: t3code-server is running"

        # A t3code.service that runs from the store isn't upstream's (Home
        # Manager's own module's, likely): no uninstall advice; a warning
        # only beside our server.
        scenario
        mkdir -p $work/scenario/home/.config/systemd/user
        echo 'ExecStart=/nix/store/00000000000000000000000000000000-t3code-0.1.8/bin/t3 serve' > $work/scenario/home/.config/systemd/user/t3code.service
        run ${doctor} nix-unit-beside-ours 0
        has "WARN     t3code.service ($work/home/.config/systemd/user/t3code.service) runs a T3 Code from Nix"
        hasnt "t3 service uninstall"
        printf 'not-found\ninactive\n' > $work/scenario/unit
        run ${serverOff} nix-unit-alone 0
        has "OK       t3code.service ($work/home/.config/systemd/user/t3code.service) runs a T3 Code from Nix"
        echo 'ExecStart=-"/nix/store/00000000000000000000000000000000-t3code-0.1.8/bin/t3" serve' > $work/scenario/home/.config/systemd/user/t3code.service
        run ${serverOff} nix-unit-quoted 0
        has "OK       t3code.service ($work/home/.config/systemd/user/t3code.service) runs a T3 Code from Nix"
        echo "ExecStart = '/nix/store/00000000000000000000000000000000-t3code-0.1.8/bin/t3' serve" > $work/scenario/home/.config/systemd/user/t3code.service
        run ${serverOff} nix-unit-spaced 0
        has "OK       t3code.service ($work/home/.config/systemd/user/t3code.service) runs a T3 Code from Nix"

        # Usage data: this build's setting, app and CLI apart.
        scenario
        run ${telemetryOn} telemetry-on 0
        has "OK       the app: on (this build's telemetry setting)"
        has "→ to turn it off, set programs.t3code.telemetry.enable = false"
        has "OK       t3 (the CLI and server): on (this build's telemetry setting)"
        run ${telemetryOff} telemetry-off 0
        has "OK       the app: off (this build's telemetry setting)"
        has "OK       t3 (the CLI and server): off (this build's telemetry setting)"
        hasnt "WARN"
        run ${telemetryServerOnly} telemetry-server-only 0
        hasnt "the app:"
        has "OK       t3 (the CLI and server): off"
        # An app-only install has no CLI of its own to judge.
        run ${telemetryAppOnly} telemetry-app-only 0
        has "OK       the app: off"
        hasnt "t3 (the CLI and server)"
        # A t3 from outside Nix (upstream's, or the desktop app's launcher).
        echo '#!/bin/sh' > $work/scenario/home/t3; chmod +x $work/scenario/home/t3
        ln -sfn $work/home/t3 $work/scenario/path/t3
        run ${telemetryOff} telemetry-t3-outside 0
        has "isn't this flake's wrapper (no bundled providers; upstream's updates itself); this build's telemetry setting may not apply to it"
        # Another t3code-nix app's own t3 (withCli) first on PATH, and this
        # configuration's.
        ln -sfn ${appWithCli}/bin/t3 $work/scenario/path/t3
        run ${telemetryAppAt otherCli} telemetry-other-app-t3 0
        has "is another t3code-nix app's own t3 (withCli, t3code-0.1.9), not this configuration's app; this build's telemetry setting may not apply to it"
        run ${telemetryAppAt appWithCli} telemetry-own-app-t3 0
        has "OK       t3: the app's own ($work/scenario/path/t3, withCli)"
        # Another Nix package's t3 first on PATH.
        ln -sfn ${foreignCli}/bin/t3 $work/scenario/path/t3
        run ${telemetryOff} telemetry-t3-other-package 0
        has "not t3code-nix; this build's telemetry setting may not apply to it"
        run ${telemetryOn} telemetry-t3-other-package-on 0
        hasnt "may not apply to it"
        scenario
        run ${telemetryStandalone} telemetry-standalone-off 0
        has "OK       the app: off (this build's telemetry setting); this doctor knows this flake's default packages, not one you overrode"
        has "OK       t3 (the CLI and server): off (this build's telemetry setting); this doctor knows this flake's default packages, not one you overrode"
        run ${telemetryStandaloneOn} telemetry-standalone-on 0
        has "OK       the app: on (this build's telemetry setting)"
        has "→ to turn it off, drop telemetry = true from the package's .override, or set T3CODE_TELEMETRY_ENABLED=false"

        # Preview browser: bundled, not bundled, unknown, server only, app only, standalone.
        scenario
        run ${browserBundled} browser-bundled 0
        has "Preview browser (HTML previews, screenshots and recordings):"
        has "OK       the app: bundled"
        has "OK       t3 (the CLI and server): bundled"
        hasnt "WARN"
        run ${browserMissing} browser-missing 0
        has "OK       the app: not bundled; T3 Code downloads its own on first use, which can't start on NixOS without nix-ld"
        has "→ to bundle it (recommended), set programs.t3code.previewBrowser.enable = true"
        has "OK       t3 (the CLI and server): not bundled; T3 Code downloads its own on first use, which can't start on NixOS without nix-ld"
        hasnt "WARN"
        run ${browserMissingHm} browser-missing-hm 0
        has "→ to bundle it (recommended), set programs.t3code-nix.previewBrowser.enable = true"
        run ${browserServerOnly} browser-server-only 0
        hasnt "the app:"
        has "OK       t3 (the CLI and server): not bundled; T3 Code downloads its own on first use, which can't start on NixOS without nix-ld"
        run ${browserAppOnly} browser-app-only 0
        has "OK       the app: not bundled; T3 Code downloads its own on first use, which can't start on NixOS without nix-ld"
        hasnt "t3 (the CLI and server)"
        run ${browserStandalone} browser-standalone 0
        has "OK       the app: not bundled; T3 Code downloads its own on first use, which can't start on NixOS without nix-ld; this doctor knows this flake's default packages, not one you overrode"
        has "→ to bundle it (recommended), use the package with .override { withPreviewBrowser = true; }"
        run ${browserUnknown} browser-unknown 0
        has "OK       the app: unknown (a package without t3code-nix's preview browser setting)"
        has "OK       t3 (the CLI and server): unknown (a package without t3code-nix's preview browser setting)"

        # No providers bundled: one OK line after the list, with the module's or standalone fix.
        scenario
        run ${noProvidersNixos} no-providers-nixos 0
        has "OK       no providers are bundled in this build; T3 Code uses the ones on your PATH"
        has '→ to bundle some, set programs.t3code.providers = [ "codex" "claude" ]'
        hasnt "WARN"
        run ${noProvidersHm} no-providers-hm 0
        has "OK       no providers are bundled in this build; T3 Code uses the ones on your PATH"
        has '→ to bundle some, set programs.t3code-nix.providers = [ "codex" "claude" ]'
        run ${noProvidersStandalone} no-providers-standalone 0
        has "OK       no providers are bundled in this build; T3 Code uses the ones on your PATH; this doctor knows this flake's default packages, not one you overrode"
        has '→ to bundle some, '
        has '.override { providers = [ "codex" "claude" ]; }'
        run ${doctor} has-providers 0
        hasnt "no providers are bundled in this build"
        run ${
          doctor.override {
            t3code = packages.t3code.override {
              providers = [ (runCommand "codex-custom-1.0" { } "mkdir -p $out/bin") ];
            };
          }
        } has-custom-provider 0
        hasnt "no providers are bundled in this build"
        # This shell's environment, judged per program.
        export T3CODE_TELEMETRY_ENABLED=true
        run ${telemetryOff} telemetry-env-on 0
        has "WARN     this shell sets T3CODE_TELEMETRY_ENABLED to true: the app and t3 started from here can send usage data, though this build turns it off"
        export DO_NOT_TRACK=' YES '
        run ${telemetryOff} telemetry-env-on-dnt 0
        hasnt "WARN"
        has "OK       this shell: T3CODE_TELEMETRY_ENABLED true, DO_NOT_TRACK set (asks programs started from here to send no usage data, which T3 Code 0.1.12 and later honour)"
        # Trimmed at its ends only, as T3 Code reads it.
        export DO_NOT_TRACK='Y ES'
        run ${telemetryOff} telemetry-env-on-dnt-inner 0
        has "DO_NOT_TRACK set, but not to an opt-out"
        has "can send usage data"
        unset DO_NOT_TRACK
        run ${telemetryUnknown} telemetry-env-on-unknown 0
        hasnt "WARN"
        has "OK       the app: unknown (a package without t3code-nix's telemetry setting)"
        run ${telemetryOn} telemetry-env-on-build-on 0
        hasnt "WARN"
        for v in maybe FALSE; do
          export T3CODE_TELEMETRY_ENABLED=$v
          run ${telemetryOff} "telemetry-env-$v" 0
          has "WARN     this shell's T3CODE_TELEMETRY_ENABLED is a value T3 Code rejects (rejected): the app and t3 started from here won't start its server"
        done
        export T3CODE_TELEMETRY_ENABLED='  '
        run ${telemetryOff} telemetry-env-blank-off 0
        hasnt "WARN"
        run ${telemetryOn} telemetry-env-blank-on 0
        has "WARN     this shell's T3CODE_TELEMETRY_ENABLED is a value T3 Code rejects (blank): the app and t3 started"
        run ${telemetryMixed} telemetry-env-blank-mixed 0
        has "rejects (blank): t3 started from here"
        hasnt "the app and t3"
        export T3CODE_TELEMETRY_ENABLED=
        run ${telemetryOn} telemetry-env-empty-on 0
        hasnt "WARN"
        has "OK       this shell: T3CODE_TELEMETRY_ENABLED unset, DO_NOT_TRACK unset"
        export T3CODE_TELEMETRY_ENABLED=$'x\nWARN forged'
        run ${telemetryOff} telemetry-env-control 0
        hasnt "forged"
        unset T3CODE_TELEMETRY_ENABLED
        # The running server: its starting environment, this flake's unit.
        scenario
        ourunit $sysu
        printf 'loaded\nactive\n/etc/systemd/user/t3code-server.service\n' > $work/scenario/unit
        echo 4242 > $work/scenario/mainpid
        mkdir -p $work/scenario/root/proc/4242
        senv() { printf '%b' "$1" > $work/scenario/root/proc/4242/environ; }
        senv 'A=1\0T3CODE_TELEMETRY_ENABLED=false\0'
        run ${telemetryOff} telemetry-server-match 0
        has "OK       server: started with T3CODE_TELEMETRY_ENABLED false, DO_NOT_TRACK unset"
        senv 'A=1\0'
        run ${telemetryOff} telemetry-server-stale 0
        has "WARN     server: started with T3CODE_TELEMETRY_ENABLED absent, DO_NOT_TRACK unset, but this build turns usage data off: it started from an older build"
        has "systemctl --user daemon-reload"
        # Running though this configuration's server is off: only the stop
        # advice, no restart.
        run ${telemetryServerOff} telemetry-server-stale-off 0
        has "still running from before"
        has "OK       server: started with T3CODE_TELEMETRY_ENABLED absent"
        hasnt "older build"
        # The same for a user server.users leaves out (alice isn't bob).
        run ${telemetryServerExcluded} telemetry-server-stale-excluded 0
        has "still running for you (alice), from before"
        has "OK       server: started with T3CODE_TELEMETRY_ENABLED absent"
        hasnt "older build"
        senv 'T3CODE_TELEMETRY_ENABLED=\0'
        run ${telemetryOff} telemetry-server-empty 0
        has "it started from an older build"
        senv 'T3CODE_TELEMETRY_ENABLED=  \0'
        run ${telemetryOff} telemetry-server-blank 0
        has "T3CODE_TELEMETRY_ENABLED blank, DO_NOT_TRACK unset, but this build turns usage data off: it started from an older build"
        senv 'T3CODE_TELEMETRY_ENABLED=true\0'
        run ${telemetryOff} telemetry-server-explicit 0
        has "but this build turns usage data off: the server's environment sets it"
        has "or from the unit or a drop-in for it (\`systemctl --user cat t3code-server\` shows both; after changing one, \`systemctl --user daemon-reload\`)"
        # DO_NOT_TRACK keeps it off for a server of this build, which honours
        # it, not for another (T3 Code before 0.1.12 ignored it). The doctor
        # is given the CLI's unwrapped path it compares with.
        data=$(sed -n 's|^\. \(/nix/store/[^ ]*-t3code-nix-doctor-data\)$|\1|p' ${telemetryOff}/bin/t3code-nix-doctor)
        grep -qxF "CLI_UNWRAPPED=${telemetryOff.cliUnwrappedPath}" "$data" \
          || grep -qxF "CLI_UNWRAPPED='${telemetryOff.cliUnwrappedPath}'" "$data" \
          || { echo "the doctor's data has no CLI_UNWRAPPED for ${telemetryOff.cliUnwrappedPath}"; exit 1; }
        senv 'T3CODE_TELEMETRY_ENABLED=true\0DO_NOT_TRACK=1\0'
        printf '%s/libexec/t3/t3\0serve\0' ${telemetryOff.cliUnwrappedPath} > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOff} telemetry-server-dnt 0
        has "OK       server: started with T3CODE_TELEMETRY_ENABLED true, DO_NOT_TRACK set"
        senv 'DO_NOT_TRACK=1\0'
        printf '/nix/store/00000000000000000000000000000000-t3-unwrapped-0.1.11/libexec/t3/t3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOff} telemetry-server-dnt-older 0
        has "WARN     server: started with T3CODE_TELEMETRY_ENABLED absent, DO_NOT_TRACK set, but this build turns usage data off: it started from an older build"
        rm $work/scenario/root/proc/4242/cmdline
        # Traced (bash -x), the doctor shows nothing of the server's
        # environment, not even the two values it reads.
        senv 'API_KEY=sentinel-secret\0DO_NOT_TRACK=sentinel-dnt\0T3CODE_TELEMETRY_ENABLED=sentinel-tel\0'
        run ${telemetryOff} telemetry-server-traced 0
        # Untraced: it read the server's values (as states: a value T3 Code
        # rejects, a DO_NOT_TRACK that isn't an opt-out), and printed none.
        has "server: started with T3CODE_TELEMETRY_ENABLED rejected"
        has "DO_NOT_TRACK set, but not to an opt-out"
        hasnt "sentinel"
        # Traced, the shell's own two values too: the run gets as far as the
        # server, succeeds, and neither stream holds a value.
        rc=0
        T3CODE_DOCTOR_USER=alice T3CODE_DOCTOR_UID=1000 HOME=$work/home T3CODE_DOCTOR_ROOT=$work/scenario/root \
          T3CODE_TELEMETRY_ENABLED=sentinel-shell-tel DO_NOT_TRACK=sentinel-shell-dnt \
          PATH="$work/scenario/path:$work/bin:$PATH" bash -x ${telemetryOff}/bin/t3code-nix-doctor > $work/traced-out 2> $work/trace || rc=$?
        [ "$rc" = 0 ] || { echo "telemetry-server-traced: the traced run exited $rc"; tail -5 $work/trace; exit 1; }
        grep -q 'set +x' $work/trace || { echo "telemetry-server-traced: no trace"; exit 1; }
        grep -q "server: started with T3CODE_TELEMETRY_ENABLED rejected, DO_NOT_TRACK set, but not to an opt-out" $work/traced-out \
          || { echo "telemetry-server-traced: the traced run didn't reach the server"; exit 1; }
        ! grep -q sentinel $work/trace $work/traced-out || { echo "telemetry-server-traced: a value reached the output or the trace"; grep sentinel $work/trace $work/traced-out | head -3; exit 1; }
        senv 'T3CODE_TELEMETRY_ENABLED=false\0'
        run ${telemetryOn} telemetry-server-own-off 0
        has "OK       server: started with T3CODE_TELEMETRY_ENABLED false"
        hasnt "WARN"
        # A standalone doctor, and the other module's, report it only.
        senv 'A=1\0'
        run ${telemetryStandalone} telemetry-server-standalone 0
        has "OK       server: started with T3CODE_TELEMETRY_ENABLED absent"
        run ${telemetryOffHm} telemetry-server-other-module 0
        has "OK       server: started with T3CODE_TELEMETRY_ENABLED absent"
        hasnt "older build"
        # Unreadable, and a process that changed while it was read.
        rm $work/scenario/root/proc/4242/environ
        run ${telemetryOff} telemetry-server-unreadable 0
        has "OK       server: its usage data setting is unknown"
        senv 'A=1\0'
        echo 4343 > $work/scenario/mainpid-next
        run ${telemetryOff} telemetry-server-pid-changed 0
        has "OK       server: its usage data setting is unknown"
        # There, but the read fails; and still the wrapper's shell.
        rm -f $work/scenario/mainpid-next; echo 4242 > $work/scenario/mainpid
        chmod 000 $work/scenario/root/proc/4242/environ
        run ${telemetryOff} telemetry-server-read-fails 0
        has "OK       server: its usage data setting is unknown"
        chmod 644 $work/scenario/root/proc/4242/environ
        printf '/nix/store/00000000000000000000000000000000-bash-5.3/bin/bash\0/nix/store/x-t3/bin/t3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOff} telemetry-server-before-exec 0
        has "OK       server: its usage data setting is unknown"
        printf '/nix/store/00000000000000000000000000000000-t3-unwrapped-0.1.9/bin/t3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOff} telemetry-server-after-exec 0
        has "it started from an older build"
        # Another t3code.service isn't configured by the switch.
        scenario
        upstream
        run ${telemetryOff} telemetry-upstream 0
        has "programs.t3code.telemetry.enable doesn't configure that service, so it may send usage data"
        run ${telemetryOn} telemetry-upstream-on 0
        hasnt "doesn't configure that service"
        # Home Manager's own store-backed one, and one whose file is gone.
        echo 'ExecStart=/nix/store/00000000000000000000000000000000-t3code-0.1.8/bin/t3 serve' > $work/scenario/home/.config/systemd/user/t3code.service
        run ${telemetryOff} telemetry-nix-unit 0
        has "runs a T3 Code from Nix (Home Manager's own programs.t3code.server, likely), beside t3code-server: on the same port or T3 home, the two contend; programs.t3code.telemetry.enable doesn't configure that service"
        has "or give them different ports and T3 homes"
        # Home Manager's module allows only one of them, whatever the ports;
        # a standalone doctor can't tell whose t3code-server it is.
        run ${telemetryOffHm} telemetry-nix-unit-hm 0
        has "turn one of them off"
        hasnt "different ports"
        run ${telemetryStandalone} telemetry-nix-unit-standalone 0
        has "turn one of them off"
        hasnt "different ports"
        scenario
        printf 'not-found\nactive\n' > $work/scenario/upstream-unit
        run ${telemetryOff} telemetry-unit-gone 0
        has "t3code.service is still running, though its unit file is gone; programs.t3code.telemetry.enable doesn't configure that service"

        # Only reads: nothing but `config show`, `store info` and `show`, with
        # this flake's unit running (so the server's environment is read).
        scenario
        ourunit $sysu
        printf 'loaded\nactive\n/etc/systemd/user/t3code-server.service\n' > $work/scenario/unit
        echo 4242 > $work/scenario/mainpid
        mkdir -p $work/scenario/root/proc/4242
        printf 'A=1\0' > $work/scenario/root/proc/4242/environ
        run ${doctor} calls 0
        has "server: started with T3CODE_TELEMETRY_ENABLED absent"
        if grep -v "^nix --extra-experimental-features nix-command config show \|^nix --extra-experimental-features nix-command store info --json$\|^systemctl --user show t3code-server.service \|^systemctl --user show -p MainPID --value t3code-server.service$\|^systemctl --user show t3code.service \|^systemctl --user show -p UnitPath --value$" $work/calls; then
          echo "a call that isn't a read"; exit 1
        fi

        # --json output mode, CLI flags, escaping, and secret safety.
        run_json() { # doctor, name, expected exit status, [args...]
          local doc=$1 name=$2 want=$3
          shift 3
          chmod -R u+w $work/home 2>/dev/null || true
          rm -rf "''${work:?}"/home && mkdir -p $work/home && cp -r $work/scenario/home/. $work/home/
          chmod -R a-w $work/home
          before=$(cd $work/home && find . -exec stat -c '%n %s %Y' {} + | sort)
          p=$work/scenario/path:$work/bin
          [ -e $work/scenario/minimal-path ] || p=$p:$PATH
          set +e
          if [ -e $work/scenario/no-home ]; then
            env -u HOME -u XDG_CONFIG_HOME T3CODE_DOCTOR_ROOT=$work/scenario/root PATH="$p" \
              $doc/bin/t3code-nix doctor "$@" > $work/out 2> $work/err
          else
            T3CODE_DOCTOR_USER=$(cat $work/scenario/user 2>/dev/null || echo alice) T3CODE_DOCTOR_UID=$(cat $work/scenario/uid 2>/dev/null || echo 1000) \
              T3CODE_HOME=$(cat $work/scenario/t3home 2>/dev/null) HOME=$work/home T3CODE_DOCTOR_ROOT=$work/scenario/root \
              PATH="$p" $doc/bin/t3code-nix doctor "$@" > $work/out 2> $work/err
          fi
          got=$?
          set -e
          echo "== $name (exit $got)"
          [ "$got" = "$want" ] || { cat $work/out; cat $work/err >&2; echo "$name: exit $got, expected $want"; exit 1; }
          after=$(cd $work/home && find . -exec stat -c '%n %s %Y' {} + | sort)
          [ "$before" = "$after" ] || { echo "$name: the home folder changed"; exit 1; }
        }
        jcheck() { # jq filter that must evaluate truthy on $work/out
          jq -e "$1" < $work/out > /dev/null || { echo "jq failed: $1"; cat $work/out; exit 1; }
        }

        # Clean NixOS system via `t3code-nix doctor --json`.
        scenario
        run_json ${doctor} json-good 0 --json
        [ ! -s $work/err ] || { echo "json-good: unexpected stderr:"; cat $work/err; exit 1; }
        jcheck '
          (keys | sort) == ["channel","checks","electron","module","nixpkgs","notes","ok","schemaVersion","summary","version"]
          and .schemaVersion == 1
          and .version == "0.1.9"
          and .channel == "latest"
          and .nixpkgs == "unstable"
          and .module == null
          and .electron == null
          and .ok == true
          and .summary.problem == 0
          and .summary.warn == 0
          and .summary.ok == (.checks | length)
          and (.checks | all(
            (keys | sort) == ["fix","message","section","status"]
            and (.section | IN("providers","system","usage_data","preview_browser"))
            and .status == "OK"
            and (.message | type == "string")
            and (.fix == null or (.fix | type == "string"))
          ))
          and ([.checks[].section] | unique | sort) == ["preview_browser","providers","system","usage_data"]
          and (.checks | any(.section == "providers" and .message == "codex 1.0 (bundled)" and .fix == null))
          and (.checks | any(.section == "system" and .message == "binary cache: ${cacheUrl} is set up"))
          and (.checks | any(.section == "system" and .message == "server: t3code-server is running"))
          and (.notes | length == 1)
          and (.notes[0].section == "providers")
          and (.notes[0].message | contains("binary path set in T3 Code"))
        '
        # Read-only calls check under --json too.
        if grep -v "^nix --extra-experimental-features nix-command config show \|^nix --extra-experimental-features nix-command store info --json$\|^systemctl --user show t3code-server.service \|^systemctl --user show -p MainPID --value t3code-server.service$\|^systemctl --user show t3code.service \|^systemctl --user show -p UnitPath --value$" $work/calls; then
          echo "json-good: a call that isn't a read"; exit 1
        fi

        # Repeated --json is idempotent, and direct `t3code-nix-doctor --json` matches.
        run_json ${doctor} json-good-repeat 0 --json --json
        [ ! -s $work/err ] || { echo "json-good-repeat: unexpected stderr"; cat $work/err; exit 1; }
        cp $work/out $work/out-via-wrapper
        got=0
        T3CODE_DOCTOR_USER=alice T3CODE_DOCTOR_UID=1000 HOME=$work/home T3CODE_DOCTOR_ROOT=$work/scenario/root \
          PATH="$work/scenario/path:$work/bin:$PATH" ${doctor}/bin/t3code-nix-doctor --json > $work/out-direct 2> $work/err || got=$?
        [ "$got" = 0 ] || { echo "json-direct: exit $got"; exit 1; }
        [ ! -s $work/err ] || { echo "json-direct: unexpected stderr"; cat $work/err; exit 1; }
        diff -u $work/out-via-wrapper $work/out-direct

        # Module, electron, nixpkgs=stable, and Codex download note fields.
        scenario
        mkdir -p $work/scenario/home/.t3/tools/codex
        touch $work/scenario/home/.t3/tools/codex/active.json
        run_json ${nixosOn} json-nixos-notes 0 --json
        jcheck '
          .module == "nixos"
          and (.notes | length == 2)
          and (.notes | any(.section == "providers" and (.message | contains("/tools/codex"))))
        '
        run_json ${hmOn} json-hm 0 --json
        jcheck '.module == "home-manager"'
        run_json ${electronNixpkgs} json-electron 0 --json
        jcheck '.electron == "Electron 44.10.2 from nixpkgs (bundled: 44.10.1; auto: nixpkgs 44.10.2 >= bundled 44.10.1)"'
        run_json ${onStable} json-stable 0 --json
        jcheck '.nixpkgs == "stable" and .ok == true'

        # Broken system: PROBLEM + WARN + OK, exit 1, ok=false, fix populated.
        scenario
        cmd claude
        echo "https://cache.nixos.org/" > $work/scenario/system-substituters
        upstream
        noloader
        printf 'loaded\nfailed\n' > $work/scenario/unit
        run_json ${doctor} json-broken 1 --json
        [ ! -s $work/err ] || { echo "json-broken: unexpected stderr"; cat $work/err; exit 1; }
        jcheck '
          .ok == false
          and .summary.problem == ([.checks[] | select(.status == "PROBLEM")] | length)
          and .summary.warn == ([.checks[] | select(.status == "WARN")] | length)
          and .summary.ok == ([.checks[] | select(.status == "OK")] | length)
          and .summary.problem == 3
          and .summary.warn >= 1
          and (.checks | any(.section == "system" and .status == "PROBLEM" and (.message | contains("binary cache: not set up")) and (.fix | type == "string" and length > 0)))
          and (.checks | any(.section == "system" and .status == "PROBLEM" and (.message | contains("t3code-server has failed")) and (.fix | type == "string" and length > 0)))
          and (.checks | any(.section == "providers" and .status == "WARN" and (.message | contains("claude-code: T3 Code uses your claude")) and (.fix | type == "string" and length > 0)))
          and (.checks | any(.status == "OK" and .fix == null))
        '

        # Escaping edge cases: quotes, backslashes, &, ANSI escape codes, tabs, invalid UTF-8, newlines in env.
        scenario
        mkdir -p "$work/weird\"dir\\path&1/tools/codex"
        touch "$work/weird\"dir\\path&1/tools/codex/active.json"
        printf '%s' "$work/weird\"dir\\path&1" > $work/scenario/t3home
        printf '\033[31mError: /etc/claude-code "bad\\policy"\t\xffline\033[0m\n' > $work/scenario/root/claude-doctor
        echo 1 > $work/scenario/root/claude-doctor-rc
        export T3CODE_TELEMETRY_ENABLED=$'x\nWARN forged'
        run_json ${doctor} json-escaping 1 --json
        unset T3CODE_TELEMETRY_ENABLED
        [ ! -s $work/err ] || { echo "json-escaping: unexpected stderr"; cat $work/err; exit 1; }
        jcheck '
          .ok == false
          and .summary.problem == 1
          and (.checks | any(.section == "providers" and .status == "PROBLEM" and (.message | contains("/etc/claude-code")) and (.message | contains("\"bad\\policy\""))))
          and (.checks | any(.section == "usage_data" and .status == "WARN" and (.message | contains("rejected"))))
          and (.notes | any(.message | contains("weird\"dir\\path&1/tools/codex")))
        '
        ! grep -qF "forged" $work/out || { echo "json-escaping: raw telemetry value leaked"; cat $work/out; exit 1; }
        rm -rf "$work/weird\"dir\\path&1"

        # PTY stdout stays pure monochrome JSON (no ANSI color escapes from jq).
        scenario
        ${pkgs.python3}/bin/python3 -I -c '
        import json, os, pty, select, subprocess, sys
        master, slave = pty.openpty()
        env = dict(os.environ)
        env["T3CODE_DOCTOR_USER"] = "alice"
        env["T3CODE_DOCTOR_UID"] = "1000"
        env["HOME"] = sys.argv[2]
        env["T3CODE_DOCTOR_ROOT"] = sys.argv[3]
        env["PATH"] = sys.argv[4]
        p = subprocess.Popen([sys.argv[1], "doctor", "--json"], stdout=slave, stderr=subprocess.PIPE, env=env, close_fds=True)
        os.close(slave)
        chunks = []
        while True:
            r, _, _ = select.select([master], [], [], 10)
            if not r:
                break
            try:
                data = os.read(master, 65536)
            except OSError:
                break
            if not data:
                break
            chunks.append(data)
        os.close(master)
        _, err = p.communicate(timeout=10)
        raw = b"".join(chunks)
        assert p.returncode == 0, f"pty exit {p.returncode}: {err!r}"
        assert err == b"", f"pty stderr: {err!r}"
        assert b"\x1b" not in raw, f"ANSI escape in PTY JSON output: {raw[:120]!r}"
        doc = json.loads(raw.decode("utf-8"))
        assert doc["schemaVersion"] == 1 and doc["ok"] is True
        ' "${doctor}/bin/t3code-nix" "$work/scenario/home" "$work/scenario/root" "$work/scenario/path:$work/bin:$PATH"

        # no-home and minimal-path under --json.
        scenario
        touch $work/scenario/no-home
        run_json ${doctor} json-no-home 0 --json
        [ ! -s $work/err ] || { echo "json-no-home: unexpected stderr"; cat $work/err; exit 1; }
        jcheck '.schemaVersion == 1 and .ok == true'
        scenario
        touch $work/scenario/minimal-path
        run_json ${doctor} json-minimal-path 0 --json
        [ ! -s $work/err ] || { echo "json-minimal-path: unexpected stderr"; cat $work/err; exit 1; }
        jcheck '.schemaVersion == 1 and .ok == true'

        # Secret safety under `bash -x ... --json`: stdout is valid JSON, neither stream leaks sentinels.
        scenario
        ourunit $sysu
        printf 'loaded\nactive\n/etc/systemd/user/t3code-server.service\n' > $work/scenario/unit
        echo 4242 > $work/scenario/mainpid
        mkdir -p $work/scenario/root/proc/4242
        printf 'API_KEY=sentinel-secret\0DO_NOT_TRACK=sentinel-dnt\0T3CODE_TELEMETRY_ENABLED=sentinel-tel\0' > $work/scenario/root/proc/4242/environ
        rc=0
        T3CODE_DOCTOR_USER=alice T3CODE_DOCTOR_UID=1000 HOME=$work/home T3CODE_DOCTOR_ROOT=$work/scenario/root \
          T3CODE_TELEMETRY_ENABLED=sentinel-shell-tel DO_NOT_TRACK=sentinel-shell-dnt \
          PATH="$work/scenario/path:$work/bin:$PATH" bash -x ${telemetryOff}/bin/t3code-nix-doctor --json > $work/traced-json 2> $work/trace-json || rc=$?
        [ "$rc" = 0 ] || { echo "json-traced: exit $rc"; tail -5 $work/trace-json; exit 1; }
        jq -e '
          .schemaVersion == 1
          and .ok == true
          and (.checks | any(.section == "usage_data" and (.message | contains("server: started with T3CODE_TELEMETRY_ENABLED rejected, DO_NOT_TRACK set, but not to an opt-out"))))
          and (.checks | any(.section == "usage_data" and (.message | contains("this shell: T3CODE_TELEMETRY_ENABLED rejected, DO_NOT_TRACK set, but not to an opt-out"))))
        ' < $work/traced-json > /dev/null || { echo "json-traced: invalid JSON or missing checks"; cat $work/traced-json; exit 1; }
        ! grep -q sentinel $work/trace-json $work/traced-json || { echo "json-traced: secret leaked"; grep sentinel $work/trace-json $work/traced-json | head -3; exit 1; }

        # Help and unknown flag handling (both entrypoints, zero side-effect calls).
        scenario
        for flag in -h --help; do
          rm -f $work/calls
          run_json ${doctor} "help-$flag" 0 "$flag"
          grep -qF "usage: t3code-nix doctor [--json]" $work/out || { echo "help-$flag: missing usage"; cat $work/out; exit 1; }
          [ ! -s $work/err ] || { echo "help-$flag: unexpected stderr"; cat $work/err; exit 1; }
          [ ! -e $work/calls ] || { echo "help-$flag: made probe calls"; cat $work/calls; exit 1; }
        done
        rm -f $work/calls
        run_json ${doctor} help-with-json 0 --json --help
        grep -qF "usage: t3code-nix doctor [--json]" $work/out || { echo "help-with-json: missing usage"; exit 1; }
        [ ! -s $work/err ] || { echo "help-with-json: unexpected stderr"; exit 1; }
        [ ! -e $work/calls ] || { echo "help-with-json: made probe calls"; exit 1; }

        for bad in --bogus -j extra -- --help:--bogus; do
          rm -f $work/calls
          IFS=: read -ra badargs <<< "$bad"
          run_json ${doctor} "bad-$bad" 2 "''${badargs[@]}"
          [ ! -s $work/out ] || { echo "bad-$bad: unexpected stdout"; cat $work/out; exit 1; }
          grep -qF "unknown argument" $work/err || { echo "bad-$bad: missing error on stderr"; cat $work/err; exit 1; }
          grep -qF "usage: t3code-nix doctor [--json]" $work/err || { echo "bad-$bad: missing usage on stderr"; cat $work/err; exit 1; }
          [ ! -e $work/calls ] || { echo "bad-$bad: made probe calls"; cat $work/calls; exit 1; }
        done
        # Direct wrapper `t3code-nix` help, no args, extra args, and bad subcommand.
        got=0
        ${doctor}/bin/t3code-nix --help > $work/out 2> $work/err || got=$?
        [ "$got" = 0 ] && grep -qF "usage: t3code-nix doctor [--json]" $work/out && [ ! -s $work/err ] \
          || { echo "t3code-nix --help failed ($got)"; exit 1; }
        got=0
        ${doctor}/bin/t3code-nix > $work/out 2> $work/err || got=$?
        [ "$got" = 2 ] && [ ! -s $work/out ] && grep -qF "usage: t3code-nix doctor [--json]" $work/err \
          || { echo "t3code-nix no-args failed ($got)"; exit 1; }
        got=0
        ${doctor}/bin/t3code-nix --help extra > $work/out 2> $work/err || got=$?
        [ "$got" = 2 ] && [ ! -s $work/out ] && grep -qF "usage: t3code-nix doctor [--json]" $work/err \
          || { echo "t3code-nix --help extra failed ($got)"; exit 1; }
        got=0
        ${doctor}/bin/t3code-nix bogus > $work/out 2> $work/err || got=$?
        [ "$got" = 2 ] && [ ! -s $work/out ] && grep -qF "usage: t3code-nix doctor [--json]" $work/err \
          || { echo "t3code-nix bogus failed ($got)"; exit 1; }
        got=0
        ${doctor}/bin/t3code-nix-doctor --bogus > $work/out 2> $work/err || got=$?
        [ "$got" = 2 ] && [ ! -s $work/out ] && grep -qF "unknown argument" $work/err \
          || { echo "t3code-nix-doctor --bogus failed ($got)"; exit 1; }

        # Stale running t3code-server detection (human and --json).
        scenario
        ourunit $sysu
        printf 'loaded\nactive\n/etc/systemd/user/t3code-server.service\n' > $work/scenario/unit
        echo 4242 > $work/scenario/mainpid
        mkdir -p $work/scenario/root/proc/4242
        printf 'T3CODE_TELEMETRY_ENABLED=false\0' > $work/scenario/root/proc/4242/environ
        # Same build -> OK, no warnings.
        printf '%s/libexec/t3/t3\0serve\0' ${telemetryOn.cliUnwrappedPath} > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOn} stale-server-current 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        run_json ${telemetryOn} json-stale-server-current 0 --json
        [ ! -s $work/err ] || { echo "json-stale-server-current: unexpected stderr"; cat $work/err; exit 1; }
        jcheck '
          .schemaVersion == 1
          and .ok == true
          and .summary.problem == 0
          and .summary.warn == 0
          and (.checks | any(.section == "system" and .status == "OK" and .message == "server: t3code-server is running" and .fix == null))
        '
        # Older / different version on NixOS -> WARN, exit 0, human + --json.
        printf '/nix/store/00000000000000000000000000000000-t3-unwrapped-0.1.11/libexec/t3/t3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOn} stale-server-nixos 0
        has "WARN     server: t3code-server is running t3-unwrapped-0.1.11, not this build's t3-unwrapped-0.1.13 (a rebuild doesn't restart it)"
        has '→ `systemctl --user daemon-reload`, then `systemctl --user restart t3code-server`'
        hasnt "PROBLEM"
        hasnt "OK       server: t3code-server is running"
        rm -f $work/calls
        run_json ${telemetryOn} json-stale-server-nixos 0 --json
        [ ! -s $work/err ] || { echo "json-stale-server-nixos: unexpected stderr"; cat $work/err; exit 1; }
        jcheck '
          .schemaVersion == 1
          and .ok == true
          and .summary.problem == 0
          and .summary.warn == 1
          and (.checks | any(
            .section == "system"
            and .status == "WARN"
            and .message == "server: t3code-server is running t3-unwrapped-0.1.11, not this build\u0027s t3-unwrapped-0.1.13 (a rebuild doesn\u0027t restart it)"
            and .fix == "`systemctl --user daemon-reload`, then `systemctl --user restart t3code-server`"
          ))
        '
        if grep -v "^nix --extra-experimental-features nix-command config show \|^nix --extra-experimental-features nix-command store info --json$\|^systemctl --user show t3code-server.service \|^systemctl --user show -p MainPID --value t3code-server.service$\|^systemctl --user show t3code.service \|^systemctl --user show -p UnitPath --value$" $work/calls; then
          echo "json-stale-server-nixos: a call that isn't a read"; exit 1
        fi
        # Same version, different store hash -> WARN naming "another build of ...".
        printf '/nix/store/11111111111111111111111111111111-t3-unwrapped-0.1.13/libexec/t3/t3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOn} stale-server-same-version 0
        has "WARN     server: t3code-server is running another build of t3-unwrapped-0.1.13 (a rebuild doesn't restart it)"
        has '→ `systemctl --user daemon-reload`, then `systemctl --user restart t3code-server`'
        # Nightly vs latest channel switch -> WARN naming both store names.
        printf '/nix/store/00000000000000000000000000000000-t3-unwrapped-nightly-0.1.14-nightly.1/libexec/t3/t3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOn} stale-server-channel 0
        has "WARN     server: t3code-server is running t3-unwrapped-nightly-0.1.14-nightly.1, not this build's t3-unwrapped-0.1.13 (a rebuild doesn't restart it)"
        # A mutable symlink outside /nix/store in arg0 is never dereferenced
        # (so retargeting it can't disguise an older server as current for DO_NOT_TRACK).
        ln -sfn ${telemetryOff.cliUnwrappedPath}/libexec/t3/t3 $work/stale-link
        printf '%s\0serve\0' $work/stale-link > $work/scenario/root/proc/4242/cmdline
        printf 'DO_NOT_TRACK=1\0' > $work/scenario/root/proc/4242/environ
        run ${telemetryOff} stale-server-mutable-symlink-dnt 0
        has "OK       server: t3code-server is running"
        has "WARN     server: started with T3CODE_TELEMETRY_ENABLED absent, DO_NOT_TRACK set, but this build turns usage data off: it started from an older build"
        rm -f $work/stale-link
        printf 'T3CODE_TELEMETRY_ENABLED=false\0' > $work/scenario/root/proc/4242/environ
        # cmdline readable (stale) while environ is missing or unreadable: stale WARN still fires.
        printf '/nix/store/00000000000000000000000000000000-t3-unwrapped-0.1.11/libexec/t3/t3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        rm -f $work/scenario/root/proc/4242/environ
        run ${telemetryOn} stale-server-no-environ 0
        has "WARN     server: t3code-server is running t3-unwrapped-0.1.11, not this build's t3-unwrapped-0.1.13"
        has "OK       server: its usage data setting is unknown"
        printf 'A=1\0' > $work/scenario/root/proc/4242/environ
        chmod 000 $work/scenario/root/proc/4242/environ
        run ${telemetryOn} stale-server-unreadable-environ 0
        has "WARN     server: t3code-server is running t3-unwrapped-0.1.11, not this build's t3-unwrapped-0.1.13"
        has "OK       server: its usage data setting is unknown"
        chmod 644 $work/scenario/root/proc/4242/environ
        # Secret safety under `bash -x ... --json` with stale cmdline AND secret environ.
        printf 'API_KEY=sentinel-secret\0DO_NOT_TRACK=sentinel-dnt\0T3CODE_TELEMETRY_ENABLED=sentinel-tel\0' > $work/scenario/root/proc/4242/environ
        rc=0
        T3CODE_DOCTOR_USER=alice T3CODE_DOCTOR_UID=1000 HOME=$work/home T3CODE_DOCTOR_ROOT=$work/scenario/root \
          PATH="$work/scenario/path:$work/bin:$PATH" bash -x ${telemetryOff}/bin/t3code-nix-doctor --json > $work/traced-stale-json 2> $work/trace-stale-json || rc=$?
        [ "$rc" = 0 ] || { echo "json-stale-traced: exit $rc"; tail -5 $work/trace-stale-json; exit 1; }
        jq -e '
          .schemaVersion == 1
          and .ok == true
          and (.checks | any(.section == "system" and .status == "WARN" and (.message | contains("t3-unwrapped-0.1.11"))))
          and (.checks | any(.section == "usage_data" and (.message | contains("server: started with T3CODE_TELEMETRY_ENABLED rejected"))))
        ' < $work/traced-stale-json > /dev/null || { echo "json-stale-traced: missing checks"; cat $work/traced-stale-json; exit 1; }
        ! grep -q sentinel $work/trace-stale-json $work/traced-stale-json || { echo "json-stale-traced: secret leaked"; exit 1; }
        printf 'T3CODE_TELEMETRY_ENABLED=false\0' > $work/scenario/root/proc/4242/environ
        # Scoping: standalone doctor, other module, server off, excluded user, empty CLI_UNWRAPPED.
        run ${telemetryStandalone} stale-server-standalone 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        run ${telemetryOnHm} stale-server-other-module 0
        has "WARN     server: systemd loaded the NixOS module's t3code-server unit"
        hasnt "not this build's"
        run ${telemetryServerOff} stale-server-off 0
        has "WARN     server: programs.t3code.server is off, but t3code-server is still running from before"
        hasnt "not this build's"
        run ${telemetryServerExcluded} stale-server-excluded 0
        has "WARN     server: t3code-server is still running for you (alice), from before"
        hasnt "not this build's"
        run ${telemetryOn.override { cliUnwrapped = null; }} stale-server-no-cli-unwrapped 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        # Edge cases that must not false-warn: wrapper bash/sh, unreadable/empty/missing cmdline,
        # MainPID=0, PID changed mid-probe, non-store arg0, control chars in store name.
        printf '/nix/store/00000000000000000000000000000000-bash-5.3/bin/bash\0/nix/store/x-t3/bin/t3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOn} stale-server-wrapper-bash 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        printf '/bin/sh\0/nix/store/x-t3/bin/t3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOn} stale-server-wrapper-sh 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        printf '/nix/store/00000000000000000000000000000000-t3-unwrapped-0.1.11/libexec/t3/t3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        chmod 000 $work/scenario/root/proc/4242/cmdline
        run ${telemetryOn} stale-server-unreadable-cmdline 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        chmod 644 $work/scenario/root/proc/4242/cmdline
        : > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOn} stale-server-empty-cmdline 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        rm -f $work/scenario/root/proc/4242/cmdline
        run ${telemetryOn} stale-server-missing-cmdline 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        printf 't3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOn} stale-server-non-store 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        printf '/nix/store/00000000000000000000000000000000-t3\nforged/libexec/t3/t3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOn} stale-server-cntrl 0
        has "OK       server: t3code-server is running"
        hasnt "forged"
        hasnt "WARN"
        printf '/nix/store/00000000000000000000000000000000-t3-unwrapped-0.1.11/libexec/t3/t3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        echo 0 > $work/scenario/mainpid
        run ${telemetryOn} stale-server-pid-zero 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        echo 4242 > $work/scenario/mainpid
        echo 4343 > $work/scenario/mainpid-next
        run ${telemetryOn} stale-server-pid-changed 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        rm -f $work/scenario/mainpid-next
        # A desktop app's server: an Electron and the server entry it runs,
        # each a store path that can be another build's.
        echo 4242 > $work/scenario/mainpid
        runs() { printf '%s\0' "$@" > $work/scenario/root/proc/4242/cmdline; }
        restart='→ `systemctl --user daemon-reload`, then `systemctl --user restart t3code-server`'
        swapped=${swappedElectron}
        entry=${desktopEntry}
        older=''${entry/unwrapped-0.1.13/unwrapped-0.1.11}
        other=''${entry/00000000000000000000000000000000/11111111111111111111111111111111}
        for field in "CLI_ELECTRON=$swapped" "CLI_ENTRY=$entry"; do
          data=$(sed -n 's|^\. \(/nix/store/[^ ]*-t3code-nix-doctor-data\)$|\1|p' ${desktopSwapped}/bin/t3code-nix-doctor)
          grep -qxF "$field" "$data" || { echo "the doctor's data has no $field"; exit 1; }
        done
        runs $swapped $entry serve
        run ${desktopSwapped} stale-desktop-current 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        runs ${bundledElectron} $entry serve
        run ${desktopBundled} stale-desktop-current-bundled 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        # Another T3 Code on the same Electron: older, and another build.
        runs $swapped $older serve
        run ${desktopSwapped} stale-desktop-entry 0
        has "WARN     server: t3code-server is running t3code-unwrapped-0.1.11, not this build's t3code-unwrapped-0.1.13 (a rebuild doesn't restart it)"
        has "$restart"
        hasnt "OK       server: t3code-server is running"
        runs $swapped $other serve
        run ${desktopSwapped} stale-desktop-entry-same-version 0
        has "WARN     server: t3code-server is running another build of t3code-unwrapped-0.1.13 (a rebuild doesn't restart it)"
        # The same T3 Code on another Electron: older, another build, and
        # from one kind to the other.
        runs ''${swapped/44.13.3/44.13.2} $entry serve
        run ${desktopSwapped} stale-desktop-electron 0
        has "WARN     server: t3code-server is running t3code-unwrapped-0.1.13 on t3code-electron-44.13.2, not this build's t3code-electron-44.13.3 (a rebuild doesn't restart it)"
        has "$restart"
        run_json ${desktopSwapped} json-stale-desktop-electron 0 --json
        jcheck '
          .summary.warn == 1
          and (.checks | any(.section == "system" and .status == "WARN" and (.message | contains("on t3code-electron-44.13.2, not this build"))))
        '
        runs ''${swapped/00000000000000000000000000000000/11111111111111111111111111111111} $entry serve
        run ${desktopSwapped} stale-desktop-electron-same-version 0
        has "WARN     server: t3code-server is running t3code-unwrapped-0.1.13 on another build of t3code-electron-44.13.3 (a rebuild doesn't restart it)"
        runs $swapped $entry serve
        run ${desktopBundled} stale-desktop-to-bundled 0
        has "WARN     server: t3code-server is running t3code-unwrapped-0.1.13 on t3code-electron-44.13.3, not this build's t3code-unwrapped-0.1.13 (a rebuild doesn't restart it)"
        # Between the headless CLI's server and the app's.
        runs ${telemetryOn.cliUnwrappedPath}/libexec/t3/t3 serve
        run ${desktopSwapped} stale-desktop-from-headless 0
        has "WARN     server: t3code-server is running t3-unwrapped-0.1.13, not this build's t3code-unwrapped-0.1.13 (a rebuild doesn't restart it)"
        runs $swapped $entry serve
        run ${telemetryOn} stale-desktop-to-headless 0
        has "WARN     server: t3code-server is running t3code-unwrapped-0.1.13, not this build's t3-unwrapped-0.1.13 (a rebuild doesn't restart it)"
        # Not known, so no warning: an Electron with something else (never
        # printed) or nothing after it, including an unrelated store-shaped
        # path with the same ASAR suffix, and a server that went meanwhile.
        for second in \
          "" \
          --token=sentinel-argument \
          $work/app.asar/apps/server/dist/bin.mjs \
          /nix/store/xx-sentinel-argument/libexec/other/resources/app.asar/apps/server/dist/bin.mjs \
          /nix/store/00000000000000000000000000000000-sentinel-argument/libexec/other/resources/app.asar/apps/server/dist/bin.mjs \
          '/nix/store/00000000000000000000000000000000-t3code-unwrapped-bad?token=sentinel-argument/libexec/t3code/resources/app.asar/apps/server/dist/bin.mjs' \
          '/nix/store/00000000000000000000000000000000-t3code-unwrapped-0.1.18?token=sentinel-argument/libexec/t3code/resources/app.asar/apps/server/dist/bin.mjs'; do
          runs $swapped "$second" sentinel-argument
          run ${desktopSwapped} stale-desktop-no-entry 0
          has "OK       server: t3code-server is running"
          hasnt "WARN"
          hasnt "sentinel"
        done
        printf '%s\0' $swapped > $work/scenario/root/proc/4242/cmdline
        run ${desktopSwapped} stale-desktop-electron-alone 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        runs $swapped $older serve
        chmod 000 $work/scenario/root/proc/4242/cmdline
        run ${desktopSwapped} stale-desktop-unreadable 0
        hasnt "WARN"
        chmod 644 $work/scenario/root/proc/4242/cmdline
        echo 4343 > $work/scenario/mainpid-next
        run ${desktopSwapped} stale-desktop-pid-changed 0
        has "OK       server: t3code-server is running"
        hasnt "WARN"
        rm -f $work/scenario/mainpid-next; echo 4242 > $work/scenario/mainpid
        # DO_NOT_TRACK keeps a server of this build's off, not another's.
        printf 'DO_NOT_TRACK=1\0' > $work/scenario/root/proc/4242/environ
        run ${desktopSwappedOff} stale-desktop-dnt-older 0
        has "but this build turns usage data off: it started from an older build"
        runs $swapped $entry serve
        run ${desktopSwappedOff} stale-desktop-dnt 0
        has "OK       server: started with T3CODE_TELEMETRY_ENABLED absent, DO_NOT_TRACK set"
        hasnt "WARN"
        # Traced, none of its arguments past the two it knows is shown,
        # including an unrelated store-shaped path with the matching ASAR suffix.
        for second in \
          --token=sentinel-argument \
          /nix/store/xx-sentinel-argument/libexec/other/resources/app.asar/apps/server/dist/bin.mjs \
          '/nix/store/00000000000000000000000000000000-t3code-unwrapped-bad?token=sentinel-argument/libexec/t3code/resources/app.asar/apps/server/dist/bin.mjs'; do
          runs $swapped "$second" sentinel-argument
          rc=0
          T3CODE_DOCTOR_USER=alice T3CODE_DOCTOR_UID=1000 HOME=$work/home T3CODE_DOCTOR_ROOT=$work/scenario/root \
            PATH="$work/scenario/path:$work/bin:$PATH" bash -x ${desktopSwapped}/bin/t3code-nix-doctor > $work/traced-out 2> $work/trace || rc=$?
          [ "$rc" = 0 ] || { echo "stale-desktop-traced: exit $rc"; tail -5 $work/trace; exit 1; }
          grep -q "server: t3code-server is running" $work/traced-out || { echo "stale-desktop-traced: didn't reach the server"; exit 1; }
          ! grep -q sentinel $work/trace $work/traced-out || { echo "stale-desktop-traced: an argument leaked"; exit 1; }
        done
        # Home Manager stale server: switch wording in both human and --json.
        scenario
        ourunit $ownu
        printf 'loaded\nactive\n%s\n' $work/home/.config/systemd/user/t3code-server.service > $work/scenario/unit
        echo 4242 > $work/scenario/mainpid
        mkdir -p $work/scenario/root/proc/4242
        printf 'T3CODE_TELEMETRY_ENABLED=false\0' > $work/scenario/root/proc/4242/environ
        printf '/nix/store/00000000000000000000000000000000-t3-unwrapped-0.1.11/libexec/t3/t3\0serve\0' > $work/scenario/root/proc/4242/cmdline
        run ${telemetryOnHm} stale-server-hm 0
        has "WARN     server: t3code-server is running t3-unwrapped-0.1.11, not this build's t3-unwrapped-0.1.13 (a switch doesn't restart it)"
        has '→ `systemctl --user daemon-reload`, then `systemctl --user restart t3code-server`'
        run_json ${telemetryOnHm} json-stale-server-hm 0 --json
        [ ! -s $work/err ] || { echo "json-stale-server-hm: unexpected stderr"; cat $work/err; exit 1; }
        jcheck '
          .schemaVersion == 1
          and .module == "home-manager"
          and .ok == true
          and .summary.warn == 1
          and (.checks | any(.section == "system" and .status == "WARN" and (.message | contains("(a switch doesn\u0027t restart it)"))))
        '

        touch $out
      '';
}
