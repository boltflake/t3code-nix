# Reads a package's pin from versions/<name>.json. The updater is the only
# writer of those files. Each pin holds the version and, per system, the
# versioned download URL, its SRI hash, and the upstream asset identity.
# pinsDir: where the pins are read from: versions/ for the flake's own
# outputs, versions/stable/ (the snapshot) for the NixOS-stable set.
{
  lib,
  fetchurl,
  versionCheckHook,
  pinsDir ? ../versions,
}:
let
  load = name: lib.importJSON (pinsDir + "/${name}.json");
  # The start of every package's postInstallCheck (installCheck), which the
  # provider-wrappers check looks for.
  installCheckScript = ''
    checkEnv() { env --chdir=/ --ignore-environment HOME="$HOME" TMPDIR="$TMPDIR" "$@"; }
    reportsVersion() {
      local status=0 output
      output=$(checkEnv "$out/bin/$1" --version 2>&1) || status=$?
      if [ "$status" -ne 0 ]; then
        echo "$1 --version exited with status $status: $output" >&2
        exit 1
      fi
      if [[ "$output" != *"$version"* ]]; then
        echo "$1 --version doesn't report $version: $output" >&2
        exit 1
      fi
      echo "$1 --version exited with status 0 and reports $version"
    }
    reportsVersion "$NIX_MAIN_PROGRAM"
  '';
in
{
  inherit load installCheckScript;
  # Whether this pins folder has the pin (a package without its pins isn't
  # in the set built from it).
  has = name: builtins.pathExists (pinsDir + "/${name}.json");

  # The fetchurl arguments for one system, or a clear error if the vendor
  # ships nothing for it.
  asset =
    pin: system:
    let
      a =
        pin.assets.${system}
          or (throw "${pin.name} ${pin.version} has no release for ${system} (see docs/acceptance-matrix.md)");
    in
    {
      inherit (a) url hash;
    };

  # T3 Code's release channel, checked: `name` ("latest" or "nightly") and
  # `suffix` ("" or "-nightly", for pin, package and command names);
  # anything else fails to evaluate, naming `what`.
  channel =
    what: channel:
    if
      builtins.elem channel [
        "latest"
        "nightly"
      ]
    then
      {
        name = channel;
        suffix = lib.optionalString (channel == "nightly") "-nightly";
      }
    else
      throw ''${what}: channel is "latest" or "nightly", not ${builtins.toJSON channel}'';

  # The systems a pin has assets for, for meta.platforms.
  platforms = pin: builtins.attrNames pin.assets;

  # The install check every package with one uses (spread into its mkDerivation
  # arguments): nixpkgs' versionCheckHook runs exactly `<mainProgram>
  # --version` (with no argument it would also accept a version found in
  # --help), with only a fresh HOME and TMPDIR. As the hook accepts a
  # command that fails after printing the version, each command then must
  # also exit 0 and report the version in that same environment: the main
  # program, then `also` (more commands in bin/). `extra`: shell lines run
  # after these; `checkEnv COMMAND...` runs a command in that environment,
  # from / and with no PATH (so COMMAND is an absolute path).
  installCheck =
    {
      also ? [ ],
      extra ? "",
    }:
    {
      doInstallCheck = true;
      nativeInstallCheckInputs = [ versionCheckHook ];
      versionCheckProgramArg = "--version";
      versionCheckKeepEnvironment = [
        "HOME"
        "TMPDIR"
      ];
      preInstallCheck = ''
        export HOME=$(mktemp -d) TMPDIR=$(mktemp -d)
      '';
      postInstallCheck =
        installCheckScript
        + lib.concatMapStrings (b: "reportsVersion ${lib.escapeShellArg b}\n") also
        + extra;
    };

  # Shell lines removing the musl builds of native add-ons under DIR: they
  # are never loaded on glibc, and nixpkgs has no musl libc to link them
  # against. (A musl file left elsewhere is ignored by autoPatchelf through
  # autoPatchelfIgnoreMissingDeps = [ "libc.musl-*.so.1" ].)
  dropMusl = dir: ''
    find ${dir} -type d \( -name '*-musl*' -o -name 'musl_*' \) -prune -exec rm -rf {} +
  '';

  # Shell lines checking `$src` against the pin's `publishedSha512` (from an
  # upstream update feed, cross-checking the SHA-256 digest already verified by
  # fetchurl). Empty when absent, so older snapshots keep identical derivations.
  checkPublishedSha512 =
    pin: system:
    let
      sri = pin.assets.${system}.publishedSha512 or null;
    in
    lib.optionalString (sri != null) (
      let
        m = builtins.match "sha512-([A-Za-z0-9+/]{86}==)" sri;
        b64 =
          if m != null then
            builtins.head m
          else
            throw "${pin.name} ${pin.version} (${system}): invalid publishedSha512 ${builtins.toJSON sri}";
      in
      ''
        want=$(printf '%s' ${lib.escapeShellArg b64} | base64 -d | od -An -vtx1 | tr -d ' \n')
        got=$(sha512sum "$src" | cut -d' ' -f1)
        [ "$got" = "$want" ] || {
          echo "${pin.name} ${pin.version}: publishedSha512 mismatch for $(basename "$src") (want $want, got $got)" >&2
          exit 1
        }
      ''
    );

  # Shell lines installing the vendor's license files, pinned from the same
  # release, into $out/share/licenses/<name>/.
  installLicenses =
    pin:
    lib.concatStrings (
      lib.mapAttrsToList (
        path: l:
        let
          file = fetchurl {
            inherit (l) url hash;
            name = "${pin.name}-${pin.version}-${baseNameOf path}";
          };
        in
        "install -Dm644 ${file} $out/share/licenses/${pin.name}/${baseNameOf path}\n"
      ) (pin.licenses or { })
    );
}
