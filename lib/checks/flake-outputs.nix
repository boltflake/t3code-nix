# Checks package, overlay and legacy entry points across supported systems.
{
  conditions,
  fails,
  freeSet,
  lib,
  noFallback,
  overlayAllowed,
  overlayPkgs,
  packages,
  path,
  pinOf,
  pkgs,
  present,
  runCommand,
  self,
  stdenv,
  writeClosure,
}:
{
  # The overlay never puts one of ours over a different nixpkgs program of
  # the same name (lib/overlay.nix). `pkgs` is the same nixpkgs without the
  # overlay; "ours" means the top-level name is our package's very
  # derivation (both with the unfree packages the flake allows).
  overlay =
    let
      names = import ../overlay.nix;
      ours = builtins.attrNames (removeAttrs packages [ "default" ]);
      o = overlayAllowed;
      # Names first: nixpkgs' unfree packages under these names (the
      # Antigravity IDE) aren't allowed here, so their drvPath can't be read.
      # tryEval: nixpkgs may turn a name into a throwing alias.
      # "Ours": the overlay's own package under that name (pkgs.t3code-nix);
      # the top-level t3code is that app with its CLI (withCli).
      ourTop =
        n: if n == "t3code" then o.t3code-nix.t3code.override { withCli = true; } else o.t3code-nix.${n};
      isOurs =
        n:
        o ? ${n}
        && (builtins.tryEval o.${n}.name).success
        && o.${n}.name == (ourTop n).name
        && o.${n}.drvPath == (ourTop n).drvPath;
      # A user's nixpkgs whose Electron of the bundled major is older than
      # the bundled one (evaluation only): the overlay's auto picks bundled.
      bundledElectron = (pinOf "t3code").electron or null;
      electronAttr = "electron_${lib.head (lib.splitString "." bundledElectron)}-bin";
      # A usable stand-in (any real derivation), whatever nixpkgs' own
      # electron_N-bin is (it may be insecure or removed by then).
      olderElectron = o.appendOverlays [
        (_: prev: {
          ${electronAttr} = prev.hello // {
            version = "${lib.head (lib.splitString "." bundledElectron)}.0.0";
            meta = { };
          };
        })
      ];
    in
    conditions "overlay" {
      "every package is under pkgs.t3code-nix, as the flake builds it" =
        builtins.attrNames o.t3code-nix == ours
        && builtins.all (n: o.t3code-nix.${n}.drvPath == noFallback.${n}.drvPath) ours;
      # (A bundled N.0.0 has no older patch of its major to stand in.)
      "with an older nixpkgs Electron, the overlay's auto picks bundled" =
        bundledElectron == null
        || bundledElectron == "${lib.head (lib.splitString "." bundledElectron)}.0.0"
        ||
          olderElectron.t3code-nix.t3code-unwrapped.passthru.electron.reason
          == "auto: nixpkgs' ${lib.head (lib.splitString "." bundledElectron)}.0.0 is older than bundled ${bundledElectron}";
      "no top-level name replaces a different nixpkgs program" = builtins.all (
        n: !(pkgs ? ${n}) || !(isOurs n) || builtins.elem n names.sameAsNixpkgs
      ) ours;
      # Real packages in nixpkgs (its `antigravity` is only a deprecated
      # alias, covered by the condition above while it exists).
      "fx, muse and t3 stay nixpkgs' programs" =
        builtins.all (n: pkgs ? ${n} && !(isOurs n) && o.${n}.name == pkgs.${n}.name)
          [
            "fx"
            "muse"
            "t3"
          ];
      "the app and the same-program providers are ours" = builtins.all isOurs names.sameAsNixpkgs;
      # nixpkgs' t3code has `t3` and `t3code-desktop`; the overlay's does too.
      "the top-level t3code carries its CLI, pkgs.t3code-nix.t3code doesn't" =
        o.t3code.withCli && !o.t3code-nix.t3code.withCli;
      "providers nixpkgs lacks are added" = builtins.all isOurs [
        "cursor-agent"
        "grok"
        "pi"
      ];
      "candidates are packages of ours" = lib.subtractLists ours names.candidates == [ ];
      "every package is either a candidate or listed as notTopLevel, not both" =
        lib.sort lib.lessThan (names.candidates ++ names.notTopLevel) == ours;
      "nothing but candidates at the top level" = builtins.all (
        n: builtins.elem n names.candidates || !(isOurs n)
      ) ours;
    } "";

  # The default wrappers bundle no providers and no preview browser, and
  # leave usage data off: free packages only, all the way down, so the
  # binary cache may hold t3code and t3.
  default-free =
    let
      wrappers = present [
        packages.t3code
        packages.t3
        (packages.t3code-nightly or null)
        (packages.t3-nightly or null)
      ];
      unfree = import ../../pkgs/unfree.nix;
      freeTarget = if freeSet == null then overlayPkgs.t3code-nix else freeSet;
      closure = writeClosure [
        packages.t3
        packages.t3code
      ];
    in
    conditions "default-free"
      {
        "no providers, no preview browser, telemetry off, substitutable, and free licence by default" =
          builtins.all
            (
              p:
              p.providers == [ ]
              && p.previewBrowser == null
              && p.passthru.telemetry == false
              && p.allowSubstitutes
              && p.meta.license.free
            )
            wrappers;
        # Evaluating them without allowUnfree proves nothing unfree is anywhere
        # in their build graph (cache.ts checks the closure again before each
        # push).
        "an overlay user without allowUnfree gets the same derivations" =
          if freeSet == null then
            overlayPkgs.t3code-nix.t3.drvPath == packages.t3.drvPath
            && overlayPkgs.t3code-nix.t3code.drvPath == noFallback.t3code.drvPath
            && !fails overlayPkgs.t3code.drvPath
          else
            freeSet.t3.drvPath == packages.t3.drvPath && freeSet.t3code.drvPath == packages.t3code.drvPath;
        "an unfree provider or the preview browser is still refused without allowUnfree" =
          fails (freeTarget.t3.override { providers = [ "claude" ]; }).drvPath
          && fails (freeTarget.t3.override { withPreviewBrowser = true; }).drvPath;
      }
      ''
        for name in ${lib.escapeShellArgs unfree}; do
          if grep -qE -- "^/nix/store/[0-9a-z]+-$name(-|\$)" ${closure}; then
            echo "default closure contains unfree package $name:"
            grep -E -- "^/nix/store/[0-9a-z]+-$name(-|\$)" ${closure}
            exit 1
          fi
        done
      '';

  # The desktop app with its own CLI (withCli, as the overlay's top-level
  # t3code; the flake's own app here, whose Electron fallback counts) and that
  # CLI on its own (mkDesktopCli): nixpkgs' layout, the CLI wrapped as the CLI
  # and run on the app's own runtime, each with its own preview browser (two
  # stand-ins, as the real pin names one for both).
  t3code-with-cli =
    let
      standInBrowser =
        name: platform: version:
        runCommand name { } "mkdir -p $out/libexec && touch $out/libexec/chrome-headless-shell"
        // {
          inherit platform version;
        };
      appBrowser = standInBrowser "stand-in-app-browser" "pa" "1";
      cliBrowser = standInBrowser "stand-in-cli-browser" "pc" "2";
      w = packages.t3code.override {
        withCli = true;
        providers = [
          "codex"
          "opencode"
        ];
        withPreviewBrowser = true;
        previewBrowser = appBrowser;
        cliPreviewBrowser = cliBrowser;
      };
      allowed = w.override { allowUpstreamService = true; };
      nightly = packages.t3code-nightly.override { withCli = true; };
      names = p: map lib.getName p.providers;
      chained =
        (w.override {
          providers = [
            "pi"
            "codex"
          ];
        }).override
          { providers = [ "pi" ]; };
      noBrowser = w.override { withPreviewBrowser = false; };
      bare = packages.t3code.override { withCli = true; };
      # The CLI alone, from the same app.
      cli = w.mkDesktopCli { };
      nightlyCli = nightly.mkDesktopCli { };
      # A standalone CLI asked for instead of the app's own.
      legacy = packages.t3code.override {
        withCli = true;
        cliUnwrapped = packages.t3-unwrapped;
      };
      legacyCli = legacy.mkDesktopCli { };
      # Apps with their CLI and CLIs alone, on the channel's Electron and on
      # the bundled one.
      onAppRuntime =
        lib.concatMap
          (p: [
            (p.override { withCli = true; })
            (p.mkDesktopCli { })
          ])
          [
            packages.t3code
            (packages.t3code.override { electron = "bundled"; })
            packages.t3code-nightly
            (packages.t3code-nightly.override { electron = "bundled"; })
          ];
      # A standalone t3 with a different wrapper than w's bin/t3, combined in
      # both orders to test priority resolution without a profile collision.
      standaloneT3 = packages.t3.override { providers = [ "codex" ]; };
      envWithCliFirst = pkgs.buildEnv {
        name = "t3code-with-cli-env-first";
        paths = [
          w
          standaloneT3
        ];
      };
      envStandaloneFirst = pkgs.buildEnv {
        name = "t3code-with-cli-env-second";
        paths = [
          standaloneT3
          w
        ];
      };
      forced = x: (builtins.tryEval (builtins.deepSeq x x)).success;
    in
    conditions "t3code-with-cli"
      {
        "overrides keep withCli and the app's providers" = chained.withCli && names chained == [ "pi" ];
        "withPreviewBrowser = false drops both browsers" =
          noBrowser.previewBrowser == null && noBrowser.cliPreviewBrowser == null;
        "the CLI's preview browser is the app's, or the one given" =
          let
            p = packages.t3code.override {
              withCli = true;
              withPreviewBrowser = true;
            };
          in
          packages.t3code.cliPreviewBrowser == null
          && p.cliPreviewBrowser.drvPath == p.previewBrowser.drvPath
          && (p.mkDesktopCli { }).previewBrowser.drvPath == p.previewBrowser.drvPath
          && w.cliPreviewBrowser.name == cliBrowser.name
          && cli.previewBrowser.name == cliBrowser.name
          && (noBrowser.mkDesktopCli { }).previewBrowser == null;
        "the CLI alone is named and versioned as the app's release, without a priority of its own" =
          cli.name == "t3-${lib.getVersion packages.t3code}"
          && lib.getName cli == "t3"
          && lib.getVersion cli == lib.getVersion packages.t3code
          && lib.getName nightlyCli == "t3-nightly"
          && lib.getVersion nightlyCli == lib.getVersion packages.t3code-nightly
          && cli.meta.mainProgram == "t3"
          && !(cli.meta ? priority)
          && cli.allowSubstitutes
          && !cli.preferLocalBuild;
        "the CLI alone has the app's providers, settings and unwrapped app" =
          names cli == names w
          && cli.telemetry == w.telemetry
          && (w.override { telemetry = true; }).mkDesktopCli { } != cli
          && ((w.override { telemetry = true; }).mkDesktopCli { }).telemetry
          && ((w.override { acpRuntimes = [ "uv" ]; }).mkDesktopCli { }).acpRuntimes == [ "uv" ]
          && cli.unwrapped.drvPath == packages.t3code.unwrapped.drvPath
          && cli.availableProviders == w.availableProviders;
        "the CLI follows the app's electron, and isn't given its port" =
          let
            bundled = packages.t3code.override { electron = "bundled"; };
          in
          lib.hasPrefix "${bundled.unwrapped}/" (bundled.mkDesktopCli { }).electronExe
          && ((w.override { port = 3780; }).mkDesktopCli { }).drvPath == cli.drvPath;
        "allowUpstreamService follows the app's, unless given" =
          (allowed.mkDesktopCli { }).drvPath == (w.mkDesktopCli { allowUpstreamService = true; }).drvPath
          && (allowed.mkDesktopCli { allowUpstreamService = false; }).drvPath == cli.drvPath
          && (allowed.mkDesktopCli { }).drvPath != cli.drvPath;
        "cliUnwrapped is the CLI's, in the app and alone" =
          legacyCli.unwrapped.drvPath == packages.t3-unwrapped.drvPath
          && legacyCli.electronExe == null
          && lib.getVersion legacyCli == packages.t3-unwrapped.version;
        "only the desktop app gives a CLI" =
          !(packages.t3.passthru ? mkDesktopCli) && !(packages.t3-nightly.passthru ? mkDesktopCli);
        "nixpkgs-style arguments fail, and the message names providers and the README" =
          !forced (packages.t3code.override { enableClaude = true; }).drvPath
          && !forced (packages.t3.override { enableCodex = true; }).drvPath
          && !forced (packages.t3code.override { provders = [ ]; }).drvPath
          && !forced (packages.t3code.override { updateCheck = false; }).drvPath
          && !forced (packages.t3code.override { excludeProviders = [ ]; }).drvPath
          && !forced (packages.t3.override { excludeProviders = [ "codex" ]; }).drvPath
          && lib.hasInfix "providers = [" (packages.t3code.unknownArgMessage "t3code" [ "enableClaude" ])
          && lib.hasInfix "README, \"Agent providers\"" (
            packages.t3code.unknownArgMessage "t3code" [ "enableClaude" ]
          )
          && lib.hasInfix "update notice was removed" (
            packages.t3code.unknownArgMessage "t3code" [ "updateCheck" ]
          )
          && lib.hasInfix "excludeProviders: removed" (
            packages.t3code.unknownArgMessage "t3code" [ "excludeProviders" ]
          );
        "withCli is the desktop app's only" = !forced (packages.t3.override { withCli = true; }).drvPath;
        "withCli needs nothing else" = forced bare.drvPath && bare.cliPreviewBrowser == null;
        "withCli sets meta.priority = 6, leaving the default app's meta untouched" =
          w.meta.priority == 6
          && !(packages.t3code.meta ? priority)
          && chained.meta.priority == 6
          && nightly.meta.priority == 6;
      }
      ''
        set -u
        for b in t3 t3code t3code-desktop; do [ -x ${w}/bin/$b ] || { echo "no bin/$b"; exit 1; }; done
        [ "$(readlink ${w}/bin/t3code-desktop)" = t3code ] || { echo "t3code-desktop isn't the app"; exit 1; }
        [ ! -e ${nightly}/bin/t3code-desktop ] && [ -x ${nightly}/bin/t3code-nightly ] && [ -x ${nightly}/bin/t3 ] \
          || { echo "the nightly app with its CLI: wrong programs"; exit 1; }
        export HOME=$TMPDIR/home
        mkdir -p $HOME
        for p in ${w} ${cli} ${nightlyCli} ${legacy} ${legacyCli}; do
          $p/bin/t3 --version | grep -q '^t3 v' || { echo "$p: t3 --version"; exit 1; }
          for f in share/bash-completion/completions/t3 share/zsh/site-functions/_t3 share/fish/vendor_completions.d/t3.fish; do
            [ -s $p/$f ] || { echo "$p: no $f"; exit 1; }
          done
        done
        # The CLI alone is the app's bin/t3, and nothing of the app's.
        cmp ${w}/bin/t3 ${cli}/bin/t3 || { echo "the CLI alone isn't the app's t3"; exit 1; }
        [ "$(ls ${cli}/bin)" = t3 ] && [ "$(ls ${cli}/share)" = "$(printf 'bash-completion\nfish\nzsh')" ] \
          || { echo "the CLI alone holds more than t3 and its completions"; exit 1; }
        # No second runtime: the headless CLI is in no closure, unless asked for.
        unwrappedCli='^/nix/store/[0-9a-z]+-t3-unwrapped(-nightly)?-[0-9]'
        if grep -E "$unwrappedCli" ${writeClosure onAppRuntime}; then
          echo "the app's own CLI pulls in the headless one"; exit 1
        fi
        for closure in ${writeClosure [ legacy ]} ${writeClosure [ legacyCli ]}; do
          grep -qE "$unwrappedCli" $closure || { echo "cliUnwrapped isn't used"; exit 1; }
        done
        # Each program's own browser, and its own mode.
        grep -q "t3codeLinkPreviewBrowser 1 ${cliBrowser}/" ${w}/bin/t3 && ! grep -q "${appBrowser}" ${w}/bin/t3 \
          || { echo "bin/t3 doesn't use the CLI's browser in CLI mode"; exit 1; }
        grep -q "t3codeLinkPreviewBrowser 0 ${appBrowser}/" ${w}/bin/t3code && ! grep -q "${cliBrowser}" ${w}/bin/t3code \
          || { echo "bin/t3code doesn't use the app's browser in app mode"; exit 1; }
        # A chained override reaches the CLI inside: no codex there.
        ! grep -q "${packages.codex}/bin" ${chained}/bin/t3 || { echo "a provider a later override dropped is still on bin/t3's PATH"; exit 1; }
        grep -q "${packages.pi}/bin" ${chained}/bin/t3 || { echo "bin/t3 lacks the chosen provider"; exit 1; }
        # The bundled providers, on the CLI's PATH too.
        for p in ${lib.concatMapStringsSep " " toString w.providers}; do
          grep -q "$p/bin" ${w}/bin/t3 || { echo "bin/t3 lacks $p"; exit 1; }
        done
        # The guard is the CLI's only, and allowUpstreamService lifts it.
        ${w}/bin/t3 update > out 2>&1 && { echo "t3 update wasn't refused"; exit 1; }
        grep -q "installed by Nix" out || { cat out; exit 1; }
        ! grep -q "installed by Nix" ${w}/bin/t3code || { echo "the app has the CLI's guard"; exit 1; }
        ! grep -q "installed by Nix" ${allowed}/bin/t3 || { echo "allowUpstreamService didn't reach the CLI"; exit 1; }
        # The real wrapper, in CLI mode: --base-dir decides where the link goes.
        # A host that restricts user namespaces skips the link on purpose.
        ${w}/bin/t3 --base-dir $TMPDIR/b --version > /dev/null
        if [ "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null)" = 1 ]; then
          [ ! -e $TMPDIR/b/tools ] || { echo "linked on a host that restricts user namespaces"; exit 1; }
        else
          [ "$(readlink $TMPDIR/b/tools/chrome-headless-shell/pc/2)" = ${cliBrowser}/libexec/chrome-headless-shell ] \
            || { echo "bin/t3 didn't link its browser under --base-dir"; exit 1; }
        fi
        # Standalone t3 (default priority 5) wins bin/t3 over withCli (priority 6)
        # in both list orders without colliding, while bin/t3code comes from the app.
        ! cmp -s ${w}/bin/t3 ${standaloneT3}/bin/t3 \
          || { echo "withCli and standalone bin/t3 unexpectedly match"; exit 1; }
        for env in ${envWithCliFirst} ${envStandaloneFirst}; do
          [ "$(readlink "$env/bin/t3")" = ${standaloneT3}/bin/t3 ] \
            || { echo "$env/bin/t3 didn't resolve to standalone t3"; exit 1; }
          [ "$(readlink "$env/bin/t3code")" = ${w}/bin/t3code ] \
            || { echo "$env/bin/t3code didn't resolve to withCli app"; exit 1; }
        done
      '';

  # default.nix, as `nix-env -f`, `import (fetchTarball …)` and a
  # channel-based NixOS configuration use it: the same packages, module and
  # overlay as the flake's.
  default-nix =
    let
      system = stdenv.hostPlatform.system;
      plain = import ../../default.nix { inherit system; };
      nixos =
        (import (path + "/nixos/lib/eval-config.nix") {
          system = null;
          modules = [
            plain.nixosModules.default
            {
              nixpkgs.pkgs = pkgs;
              programs.t3code.enable = true;
            }
          ];
        }).config;
      overlaid = import path {
        inherit system;
        overlays = [ plain.overlays.default ];
      };
      drv = p: p.drvPath;
    in
    conditions "default-nix" {
      "this system's packages are the flake's, at the top level" =
        builtins.all (n: drv plain.${n} == drv packages.${n})
          [
            "t3code"
            "t3"
            "codex"
            "doctor"
          ];
      "every flake output is there; `default` (the app again) isn't at the top level" =
        plain.flake.packages.${system}.t3.drvPath == packages.t3.drvPath
        && plain.flake ? nixosModules
        # Evaluated in a Home Manager config by hm-module-eval.
        && plain ? homeModules.default
        && plain.flake ? overlays
        && !(plain ? default);
      "its NixOS module installs T3 Code" = builtins.elem packages.t3code.drvPath (
        map drv nixos.environment.systemPackages
      );
      "its overlay works" = overlaid.t3code-nix.t3.drvPath == packages.t3.drvPath;
      # NixOS stable through default.nix: the flake's stable package names
      # (listed from the snapshot's pin files alone, never importing its
      # nixpkgs), and nothing on a system without packages.
      "default.nix's stable set has the flake's stable names, and none elsewhere" =
        builtins.attrNames plain.stable == builtins.attrNames self.legacyPackages.${system}.stable
        && (import ../../default.nix { system = "x86_64-darwin"; }).stable == { };
    } "";

  # macOS has a default package that only says it isn't supported
  # (lib/unsupported.nix), and nothing else.
  unsupported-systems =
    let
      other = lib.subtractLists [ "x86_64-linux" "aarch64-linux" ] (builtins.attrNames self.packages);
      stub = self.packages.aarch64-darwin.default;
    in
    conditions "unsupported-systems"
      {
        "other systems have only a default package" = builtins.all (
          s: builtins.attrNames self.packages.${s} == [ "default" ]
        ) other;
      }
      ''
        # What building it does, with this system's shell.
        if ${stdenv.shell} ${lib.escapeShellArgs stub.args} 2>err; then
          echo "the stub succeeded"; exit 1
        fi
        grep -qxF 't3code-nix supports Linux only (x86_64-linux, aarch64-linux)' err
      '';
}
