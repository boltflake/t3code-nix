# Checks Electron selection, the release records and the desktop runtime.
{
  conditions,
  fails,
  lib,
  noFallback,
  packages,
  pinOf,
  pkgs,
  runCommand,
  stdenv,
  target,
}:
let
  # The desktop app's Electron (lib/electron.nix): the choice as a pure
  # function, the fallback file, and the forced variants that branch and update
  # CI build and smoke beside what `auto` picks.
  electronLib = import ../electron.nix { inherit lib; };
  electron-choice =
    let
      fake =
        version: extra:
        {
          type = "derivation";
          name = "electron-${version}";
          inherit version;
          drvPath = "/nix/store/00000000000000000000000000000000-electron-${version}.drv";
          outPath = "/nix/store/00000000000000000000000000000000-electron-${version}";
          meta = { };
          inherit (pkgs) stdenv;
        }
        // extra;
      nixpkgsWith = attrs: { inherit (pkgs) stdenv; } // attrs;
      choose =
        setting: bundled: nix: fallback:
        electronLib.choose {
          inherit setting bundled fallback;
          pkgs = nix;
        };
      at = v: nixpkgsWith { electron_44-bin = fake v { }; };
      auto = bundled: nix: choose "auto" bundled nix false;
      newer = at "44.10.2";
      removed = nixpkgsWith { electron_44-bin = throw "electron_44-bin has been removed"; };
      insecure = nixpkgsWith {
        electron_44-bin = fake "44.10.2" {
          drvPath = throw "marked as insecure";
          meta.knownVulnerabilities = [ "end of life" ];
        };
      };
      otherPlatform = nixpkgsWith {
        electron_44-bin = fake "44.10.2" { meta.platforms = [ "riscv64-linux" ]; };
      };
      entry = {
        version = "0.1.10";
        assets = {
          aarch64-linux = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
          x86_64-linux = "sha256-BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=";
        };
        nixpkgs = lib.fixedWidthString 40 "a" "";
      };
      pin = {
        version = "0.1.10";
        assets = {
          aarch64-linux.hash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
          x86_64-linux.hash = "sha256-BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=";
        };
      };
      active =
        e: p: rev:
        electronLib.activeFor {
          entries = {
            t3code = e;
          };
          pinName = "t3code";
          pin = p;
          inherit rev;
        };
    in
    conditions "electron-choice" {
      "auto: a newer nixpkgs patch of the bundled major" =
        (auto "44.10.1" newer).choice == "nixpkgs"
        && (auto "44.10.1" newer).reason == "auto: nixpkgs 44.10.2 >= bundled 44.10.1";
      "auto: the same version" = (auto "44.10.2" newer).choice == "nixpkgs";
      "auto: an older nixpkgs patch" =
        (auto "44.10.3" newer).choice == "bundled"
        && (auto "44.10.3" newer).reason == "auto: nixpkgs' 44.10.2 is older than bundled 44.10.3";
      "auto: no such major" =
        (auto "45.0.1" newer).choice == "bundled"
        && (auto "45.0.1" newer).reason == "auto: this nixpkgs has no electron_45-bin";
      "auto: a removed major (a throwing alias)" =
        (auto "44.10.1" removed).choice == "bundled"
        && lib.hasInfix "removed" (auto "44.10.1" removed).reason;
      "auto: a major marked insecure" =
        (auto "44.10.1" insecure).reason == "auto: this nixpkgs' electron_44-bin is marked insecure";
      "auto: not available on this platform" = (auto "44.10.1" otherPlatform).choice == "bundled";
      "auto and nixpkgs: an attribute whose package is another major" =
        (auto "44.10.1" (at "45.0.0")).reason
        == "auto: this nixpkgs' electron_44-bin is 45.0.0, not major 44"
        && (choose "nixpkgs" "44.10.1" (at "45.0.0") false) ? error;
      "auto: an unknown bundled version" =
        (auto null newer).choice == "bundled"
        && (auto null newer).reason == "auto: the bundled version isn't known"
        && (auto null newer).bundled == "unknown";
      "auto: an active fallback picks bundled" =
        (choose "auto" "44.10.1" newer true).choice == "bundled"
        && lib.hasInfix "(fallback)" (choose "auto" "44.10.1" newer true).reason;
      "bundled" = (choose "bundled" "44.10.1" newer false).reason == "set to bundled";
      "nixpkgs: works when auto would" = (choose "nixpkgs" "44.10.1" newer false).choice == "nixpkgs";
      "nixpkgs: an error saying what to do when it can't" =
        lib.hasInfix "use electron = \"auto\" or \"bundled\"" (choose "nixpkgs" "45.0.1" newer false).error
        && lib.hasInfix "older than the bundled" (choose "nixpkgs" "44.10.3" newer false).error
        && lib.hasInfix "doesn't record" (choose "nixpkgs" null newer false).error;
      "nixpkgs: a warning under an active fallback" = (choose "nixpkgs" "44.10.1" newer true) ? warning;
      "a package of the bundled major, older allowed" =
        (choose (fake "44.9.3" { }) "44.10.1" newer false).choice == "package"
        &&
          (choose (fake "44.9.3" { }) "44.10.1" newer false).reason
          == "set to a package (44.9.3, older than bundled 44.10.1)";
      "a package of another major is an error" =
        (choose (fake "43.8.7" { }) "44.10.1" newer false) ? error;
      "a package from another nixpkgs warns" =
        (choose (fake "44.10.2" { stdenv.drvPath = "/nix/store/other.drv"; }) "44.10.1" newer false)
          ? warning;
      "a package from another nixpkgs under an active fallback warns twice" =
        let
          w =
            (choose (fake "44.10.2" { stdenv.drvPath = "/nix/store/other.drv"; }) "44.10.1" newer true).warning;
        in
        lib.hasInfix "its stdenv differs" w && lib.hasInfix "your Electron package" w;
      "an entry is active only for its version, files and revision" =
        active entry pin entry.nixpkgs
        && !active entry (pin // { version = "0.1.11"; }) entry.nixpkgs
        && !active entry (
          pin
          // {
            assets = pin.assets // {
              x86_64-linux.hash = "sha256-CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC=";
            };
          }
        ) entry.nixpkgs
        && !active entry pin (lib.fixedWidthString 40 "b" "");
      "the schema" =
        electronLib.valid { t3code = entry; }
        && !electronLib.valid { }
        && !electronLib.valid { t3 = entry; }
        && !electronLib.valid {
          t3code = entry // {
            extra = 1;
          };
        }
        && !electronLib.valid {
          t3code = entry // {
            assets = { inherit (entry.assets) x86_64-linux; };
          };
        }
        && !electronLib.valid {
          t3code = entry // {
            nixpkgs = "abc";
          };
        };
      "the record: the schema" =
        let
          ok = {
            choice = "nixpkgs";
            version = "44.10.2";
            bundled = "44.10.1";
            rev = lib.fixedWidthString 40 "a" "";
          };
          recordOf = e: {
            t3code = {
              aarch64-linux = ok;
              x86_64-linux = e;
            };
          };
        in
        electronLib.runtimeValid (recordOf ok)
        && electronLib.runtimeValid (recordOf {
          choice = "bundled";
          version = null;
          bundled = null;
          inherit (ok) rev;
        })
        && !electronLib.runtimeValid { }
        && !electronLib.runtimeValid { t3 = (recordOf ok).t3code; }
        && !electronLib.runtimeValid {
          t3code = {
            x86_64-linux = ok;
          };
        }
        && !electronLib.runtimeValid (recordOf (ok // { extra = 1; }))
        && !electronLib.runtimeValid (recordOf (ok // { choice = "package"; }))
        && !electronLib.runtimeValid (recordOf (ok // { version = null; }))
        && !electronLib.runtimeValid (recordOf (ok // { choice = "bundled"; }))
        && !electronLib.runtimeValid (recordOf (ok // { rev = "abc"; }))
        && !electronLib.runtimeValid (recordOf (ok // { bundled = "unknown"; }));
      "the record: only an entry that describes its tree and disagrees is wrong" =
        let
          rev = lib.fixedWidthString 40 "a" "";
          entry = choice: version: bundled: {
            inherit
              choice
              version
              bundled
              rev
              ;
          };
          recordOf = e: {
            t3code = {
              aarch64-linux = e;
              x86_64-linux = e;
            };
          };
          problems =
            record: pin: got:
            electronLib.runtimeProblems {
              inherit record rev;
              present = record != "absent";
              system = "x86_64-linux";
              pins = {
                t3code = pin;
              };
              evaluated = {
                t3code = got;
              };
            };
          pin = {
            electron = "44.10.1";
          };
          nixpkgs = {
            choice = "nixpkgs";
            version = "44.10.2";
          };
          good = recordOf (entry "nixpkgs" "44.10.2" "44.10.1");
        in
        problems good pin nixpkgs == [ ]
        # A wrong choice, or the right choice with a wrong version.
        && problems (recordOf (entry "bundled" "44.10.1" "44.10.1")) pin nixpkgs != [ ]
        && problems (recordOf (entry "nixpkgs" "44.10.3" "44.10.1")) pin nixpkgs != [ ]
        # Another tree's entries: another bundled version, another revision.
        && problems (recordOf (entry "bundled" "44.10.0" "44.10.0")) pin nixpkgs == [ ]
        &&
          problems (recordOf (
            entry "bundled" "44.10.1" "44.10.1" // { rev = lib.fixedWidthString 40 "b" ""; }
          )) pin nixpkgs == [ ]
        # No file passes; a malformed one doesn't, a file that says null
        # included.
        && problems "absent" pin nixpkgs == [ ]
        && problems null pin nixpkgs != [ ]
        && problems { t3code = { }; } pin nixpkgs != [ ]
        # An unknown bundled version is null all the way, though the package
        # says the pin's own word for it.
        &&
          problems (recordOf (entry "bundled" null null)) { electron = "unknown"; } {
            choice = "bundled";
            version = "unknown";
          } == [ ]
        &&
          problems (recordOf (entry "bundled" null null)) { electron = null; } {
            choice = "bundled";
            version = null;
          } == [ ]
        # A recorded pin whose package is gone.
        && problems good pin null != [ ];
      "the packages: passthru matches the choice, and nixpkgs throws when it can't" =
        let
          app = packages.t3code-unwrapped or null;
        in
        app == null
        || (
          app.passthru.electron.bundled == (
            let
              v = (pinOf "t3code").electron or null;
            in
            if builtins.isString v && builtins.match "[0-9]+\\.[0-9]+\\.[0-9]+" v != null then v else "unknown"
          )
          && fails (app.override { electron = pkgs.electron_43-bin or (fake "43.8.7" { }); }).drvPath
        );
    } "";
  # ci/electron-fallback.json, when present: the schema and canonical form
  # (sorted keys, two-space JSON, newline-terminated). JSON that doesn't parse
  # fails every evaluation already.
  electron-fallback =
    let
      file = ../../ci/electron-fallback.json;
      present = builtins.pathExists file;
      ok = !present || electronLib.valid (lib.importJSON file);
    in
    runCommand "electron-fallback" { nativeBuildInputs = [ pkgs.jq ]; } (
      if !ok then
        "echo 'ci/electron-fallback.json is malformed (see lib/electron.nix)'; exit 1"
      else if present then
        ''
          jq -S --indent 2 . ${file} | cmp - ${file} || { echo "ci/electron-fallback.json isn't in canonical form"; exit 1; }
          touch $out
        ''
      else
        "touch $out"
    );
  # ci/electron-runtime.json, when present (scripts/lib/electron-fallback.ts):
  # well-formed and canonical, and on this system every entry that describes
  # main's tree (its pin's bundled version, flake.lock's nixpkgs revision) is
  # what the package itself picks (auto, without the fallback). Entries for
  # another tree are stale, never shown, and pass.
  electron-runtime =
    let
      file = ../../ci/electron-runtime.json;
      present = builtins.pathExists file;
      # The record is about main's pins (versions/), whatever pinsDir is.
      pin =
        n:
        if builtins.pathExists (../../versions + "/${n}.json") then
          lib.importJSON (../../versions + "/${n}.json")
        else
          null;
      apps = {
        t3code = "t3code-unwrapped";
        t3code-nightly = "t3code-unwrapped-nightly";
      };
      problems = electronLib.runtimeProblems {
        inherit present;
        record = if present then lib.importJSON file else null;
        system = pkgs.stdenv.hostPlatform.system;
        pins = lib.mapAttrs (n: _: pin n) apps;
        rev = (lib.importJSON ../../flake.lock).nodes.nixpkgs.locked.rev;
        evaluated = lib.mapAttrs (
          _: a:
          if noFallback ? ${a} then
            {
              inherit (noFallback.${a}.passthru.electron) choice version;
            }
          else
            null
        ) apps;
      };
    in
    runCommand "electron-runtime" { nativeBuildInputs = [ pkgs.jq ]; } (
      if problems != [ ] then
        ''
          echo ${lib.escapeShellArg (lib.concatStringsSep "\n" problems)}
          echo "To write it again: node scripts/ci/electron-runtime.ts write"
          exit 1
        ''
      else if present then
        ''
          jq -S --indent 2 . ${file} | cmp - ${file} || { echo "ci/electron-runtime.json isn't in canonical form"; exit 1; }
          touch $out
        ''
      else
        "touch $out"
    );
  # The forced variants per channel: bundled, and nixpkgs (ignoring the
  # fallback file), or a "not applicable" marker when nixpkgs has no usable
  # Electron of the bundled major at least as new, or the bundled version
  # isn't known. They always exist, so the check names stay fixed.
  electronVariants =
    app: unwrapped: pinName:
    if app == null then
      {
        bundled = null;
        nixpkgs = null;
      }
    else
      {
        bundled = app.override { electron = "bundled"; };
        nixpkgs =
          if
            electronLib.nixpkgsApplicable {
              bundled = (pinOf pinName).electron or null;
              inherit pkgs;
            }
          then
            app.override {
              unwrapped = unwrapped.override {
                electron = "nixpkgs";
                electronFallback = false;
              };
            }
          else
            runCommand "${pinName}-electron-nixpkgs-not-applicable" {
              passthru.electronNotApplicable = true;
            } "echo 'no usable nixpkgs Electron of the bundled major' > $out";
      };
  # The swapped app and its split Electron runtime against the bundled app
  # (the latest channel): the same app.asar (upstream's, with the desktop
  # build's one sentence) and non-native files, only resources/ in the app
  # folder, the tiny bootstrapper in the runtime's resources/app/ (no
  # default_app.asar), the program linked against the same libraries as
  # upstream's Electron, every top-level file upstream ships, the wrapper
  # pointing at the runtime with T3CODE_NIX_RESOURCES, upstream's main still
  # CJS, and nightly sharing the same runtime derivation when on the same
  # nixpkgs Electron.
  electron-swap =
    let
      swapped = packages.t3code-unwrapped or null;
      applicable = swapped != null && swapped.passthru.electron.choice == "nixpkgs";
      bundled = swapped.override { electron = "bundled"; };
      runtime = swapped.passthru.electronRuntime;
      nixElectron = pkgs.${swapped.passthru.electron.name};
      nightly = packages.t3code-unwrapped-nightly or null;
      sameNightly =
        nightly != null
        && nightly.passthru.electron.choice == "nixpkgs"
        && nightly.passthru.electron.name == swapped.passthru.electron.name
        && nightly.passthru.electron.version == swapped.passthru.electron.version;
    in
    runCommand "electron-swap"
      {
        nativeBuildInputs = [
          pkgs.patchelf
          pkgs.asar
          pkgs.jq
        ];
      }
      (
        if !applicable then
          "touch $out"
        else
          ''
            s=${swapped}/libexec/t3code b=${bundled}/libexec/t3code r=${runtime}/libexec/electron e=${nixElectron}/libexec/electron
            [ "$(ls -A $s)" = "resources" ] || { echo "swapped app folder holds more than resources/: $(ls -A $s)"; exit 1; }
            cmp $s/resources/app.asar $b/resources/app.asar
            [ ! -e $s/resources/default_app.asar ]
            [ ! -e $r/resources/default_app.asar ]
            # The runtime's resources/ holds only the packaged-mode bootstrapper.
            got=$(cd $r/resources && find . -mindepth 1 | sort)
            want=$(printf './app\n./app/main.cjs\n./app/package.json')
            [ "$got" = "$want" ] || { echo "unexpected runtime resources/: $got"; exit 1; }
            cmp $r/resources/app/main.cjs ${../../pkgs/t3code/electron-app/main.cjs}
            cmp $r/resources/app/package.json ${../../pkgs/t3code/electron-app/package.json}
            # Every non-ELF file of resources/ is the bundled app's.
            (cd $b/resources && find . -type f) | while read -r f; do
              head -c4 "$b/resources/$f" | grep -q ELF && continue
              cmp "$s/resources/$f" "$b/resources/$f"
            done
            # Wrapper hands resources/ to the split runtime via T3CODE_NIX_RESOURCES;
            # the bundled twin has no separate runtime and doesn't set it.
            grep -qF "export T3CODE_NIX_RESOURCES='$s/resources'" ${swapped}/bin/t3code \
              || { echo "swapped wrapper doesn't export T3CODE_NIX_RESOURCES"; exit 1; }
            [ "${target swapped "t3code"}" = "$r/t3code" ] \
              || { echo "swapped wrapper doesn't exec the split runtime"; exit 1; }
            ${lib.optionalString (bundled.passthru.electronRuntime != null) ''
              echo "bundled app unexpectedly has passthru.electronRuntime"
              exit 1
            ''}
            ! grep -qF T3CODE_NIX_RESOURCES ${bundled}/bin/t3code \
              || { echo "bundled wrapper unexpectedly mentions T3CODE_NIX_RESOURCES"; exit 1; }
            # Nightly shares the exact same Electron runtime derivation when on the
            # same nixpkgs Electron.
            ${lib.optionalString sameNightly (
              if nightly.passthru.electronRuntime.drvPath == runtime.drvPath then
                ""
              else
                ''
                  echo "nightly runtime ${nightly.passthru.electronRuntime.drvPath} != latest ${runtime.drvPath}"
                  exit 1
                ''
            )}
            # Linked like upstream's Electron: the bundled app's RPATH (only
            # this package's libraries), not nixpkgs' every-feature one.
            rpath() { patchelf --print-rpath "$1/t3code" | tr : '\n' | sed "s|^$1\$|SELF|" | grep -v '^\$ORIGIN$' | sort; }
            [ "$(rpath $r)" = "$(rpath $b)" ] \
              || { echo "t3code's RPATH isn't the bundled app's"; exit 1; }
            cmp $r/resources.pak $e/resources.pak
            # Nothing upstream ships beside Electron's own files is lost (only
            # resources/ comes from the .deb): every top-level entry of the
            # bundled folder is in the runtime, but for Electron's license,
            # which nixpkgs names LICENSE.
            for f in $(cd $b && ls -A); do
              [ "$f" = LICENSE.electron.txt ] && f=LICENSE
              [ -e "$r/$f" ] || { echo "the swapped runtime lacks $f, which upstream's has"; exit 1; }
            done
            # Upstream's entrypoint must stay CJS so the bootstrapper loads it
            # synchronously before Electron's ready event.
            mkdir pkg && (cd pkg && asar extract-file "$s/resources/app.asar" package.json)
            jq -e '((.main // "index.js") | test("\\.mjs$"; "i") | not) and ((.type // "commonjs") != "module" or ((.main // "index.js") | test("\\.cjs$"; "i")))' pkg/package.json > /dev/null \
              || { echo "upstream app.asar switched to an ESM entrypoint:"; cat pkg/package.json; exit 1; }
            touch $out
          ''
      );
  latestChannelElectron = electronVariants (packages.t3code or null) (packages.t3code-unwrapped
    or null
  ) "t3code";
  nightlyElectron = electronVariants (packages.t3code-nightly or null
  ) (packages.t3code-unwrapped-nightly or null) "t3code-nightly";

  # The desktop app finds the libraries Electron opens at run time through
  # its program's RUNPATH (desktop.nix's runtimeLibs), with no LD_LIBRARY_PATH
  # for everything it starts to inherit. For a channel's app and its
  # bundled-Electron twin, through the wrapper: the program in Node mode sees
  # no LD_LIBRARY_PATH and opens each of those libraries by name; the runtime
  # folder's libvulkan.so.1 is nixpkgs' loader, and each transcription add-on
  # found links it; and no unexpected library sits beside the program, since
  # runtimeDependencies reach executables only (Electron 44 links ANGLE in;
  # a libEGL.so or libGLESv2.so there again could open libGL by itself and,
  # unless its own RUNPATH finds it, fall back to software rendering without
  # a word).
  #
  # Not the forced nixpkgs variants: they ignore ci/electron-fallback.json,
  # so a failure of theirs here could never be confirmed on bundled Electron
  # (scripts/ci/test.ts) and would block a fallback. Where auto picks
  # nixpkgs' Electron, the channel's app is that build. One check per
  # channel, so a failure falls back only the channel it is about.
  runtimeLibs =
    app: twin:
    let
      # Each build once: after a fallback, the app is its bundled twin.
      apps = lib.attrValues (
        lib.listToAttrs (
          map (a: lib.nameValuePair (builtins.unsafeDiscardStringContext a.drvPath) a) [
            app
            twin
          ]
        )
      );
      probe = builtins.toFile "t3code-runtime-libs-probe.js" ''
        if ("LD_LIBRARY_PATH" in process.env) {
          console.error("LD_LIBRARY_PATH is set: " + process.env.LD_LIBRARY_PATH);
          process.exit(1);
        }
        let failed = false;
        for (const name of process.argv.slice(2)) {
          try {
            process.dlopen({ exports: {} }, name);
          } catch (e) {
            // Loaded, but not a Node add-on: what a found library gives.
            if (/did not self-register/.test(e.message)) continue;
            console.error(name + ": " + e.message);
            failed = true;
          }
        }
        process.exit(failed ? 1 : 0);
      '';
      # One soname per library of runtimeLibs (and the other names Electron
      # opens of them). libudev, libxkbcommon, Wayland and libvulkan are also
      # found without runtimeDependencies (a dependency's or the app folder's
      # RUNPATH); the others only through it.
      sonames = lib.concatStringsSep " " [
        "libGL.so.1"
        "libEGL.so.1"
        "libGLESv2.so.2"
        "libvulkan.so.1"
        "libudev.so.1"
        "libwayland-client.so.0"
        "libwayland-egl.so.1"
        "libxkbcommon.so.0"
        "libnotify.so.4"
        "libsecret-1.so.0"
        "libpulse.so.0"
        "libpipewire-0.3.so.0"
      ];
      loader = "${lib.getLib pkgs.vulkan-loader}/lib/libvulkan.so.1";
      check =
        app:
        let
          unwrapped = app.passthru.unwrapped;
          resDir = "${unwrapped}/libexec/${unwrapped.meta.mainProgram}";
          rt = unwrapped.passthru.electronRuntime or null;
          binDir = if rt != null then "${rt}/libexec/electron" else resDir;
        in
        ''
          echo "${app.name} (${app.passthru.electron.choice} Electron)"
          env -u LD_LIBRARY_PATH ELECTRON_RUN_AS_NODE=1 ${lib.getExe app} ${probe} ${sonames}
          [ "$(readlink -f ${binDir}/libvulkan.so.1)" = "$(readlink -f ${loader})" ] \
            || { echo "${binDir}/libvulkan.so.1 isn't nixpkgs' Vulkan loader"; exit 1; }
          for name in libggml-vulkan.so koffi.node; do
            found=0
            while read -r f; do
              found=$((found + 1))
              deps=$(${lib.getBin stdenv.cc.libc}/bin/ldd "$f") || { echo "$f: $deps"; exit 1; }
              got=$(awk '$1 == "libvulkan.so.1"' <<< "$deps")
              got=''${got:-no libvulkan.so.1}
              [ "$(awk '{ print $3 }' <<< "$got" | xargs -r readlink -f)" = "$(readlink -f ${loader})" ] \
                || { echo "$f: $got, not nixpkgs' Vulkan loader"; exit 1; }
            done < <(find ${resDir} -name "$name" -type f)
            [ "$found" -ge 1 ] || { echo "${resDir}: no $name"; exit 1; }
          done
          for f in ${binDir}/*.so*; do
            case "''${f##*/}" in
              libffmpeg.so | libvk_swiftshader.so | libvulkan.so.1) ;;
              *)
                echo "$f: a new library beside the program; if it opens one of desktop.nix's runtimeLibs, its RUNPATH needs them too"
                exit 1
                ;;
            esac
          done
        '';
    in
    if app == null then
      null
    else
      runCommand "${app.name}-runtime-libs" { } ''
        export HOME=$TMPDIR
        ${lib.concatMapStrings check apps}
        touch $out
      '';
in
{
  inherit
    electron-choice
    electron-fallback
    electron-runtime
    electron-swap
    ;
  t3code-runtime-libs = runtimeLibs packages.t3code latestChannelElectron.bundled;
  t3code-nightly-runtime-libs = runtimeLibs (packages.t3code-nightly or null) nightlyElectron.bundled;
  t3code-electron-bundled = latestChannelElectron.bundled;
  t3code-electron-nixpkgs = latestChannelElectron.nixpkgs;
  t3code-nightly-electron-bundled = nightlyElectron.bundled;
  t3code-nightly-electron-nixpkgs = nightlyElectron.nixpkgs;
}
