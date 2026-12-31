# Checks how the wrapper exposes runtimes for ACP registry agents.
{
  lib,
  nodejs_26,
  packages,
  pkgs,
  runCommand,
  writeClosure,
}:
let
  # ACP registry runtimes (wrap.nix's acpRuntimes): what each value puts on
  # the wrapper's PATH, in which place, and that t3code then finds the
  # runner an npm or uv agent needs (scripts/acp-check.ts, against a seeded
  # registry cache: nothing is fetched).
  acpScripts = runCommand "acp-check-scripts" { } ''
    mkdir -p $out/lib
    cp ${../../scripts/acp-check.ts} $out/acp-check.ts
    cp ${../../scripts/lib/proc.ts} $out/lib/proc.ts
  '';
  acp-runtimes =
    let
      t3With =
        acpRuntimes:
        packages.t3.override {
          inherit acpRuntimes;
          providers = [ "codex" ];
          withPreviewBrowser = false;
        };
      none = t3With [ ];
      node = t3With [ "nodejs" ];
      uv = t3With [ "uv" ];
      both = t3With [
        "uv"
        "nodejs"
      ];
      withCli = packages.t3code.override { withCli = true; };
      bin = p: "${lib.getBin p}/bin";
      nodeBin = bin pkgs.nodejs;
      uvBins = "${bin pkgs.uv}:${bin pkgs.python3}";
      codexBin = bin packages.codex;
      xdgBin = lib.makeBinPath [ pkgs.xdg-utils ];
      defaults = writeClosure [
        packages.t3
        packages.t3code
      ];
    in
    runCommand "acp-runtimes"
      {
        nativeBuildInputs = [
          nodejs_26
          pkgs.uv
          pkgs.python3
        ];
      }
      ''
        export HOME=$TMPDIR
        fail() { echo "$*"; exit 1; }
        # The PATH a wrapper gives a program, run from PATH=/base.
        # (Each block from a PATH= line to its export: --suffix adds an if.)
        pathOf() { sed -n '/^PATH=/,/^export PATH$/p' "$1/bin/$2" > path.sh; (PATH=/base; . ./path.sh; echo "$PATH"); }

        # The default adds no ACP runtimes: none in the closures, none on PATH.
        for p in ${pkgs.nodejs} ${pkgs.uv}; do
          ! grep -qxF "$p" ${defaults} || fail "the default closure has $p"
        done
        for w in ${packages.t3} ${none}; do
          case "$(pathOf "$w" t3)" in *${nodeBin}*|*${bin pkgs.uv}*|*${bin pkgs.python3}*) fail "$w puts a runtime on PATH" ;; esac
        done

        # Every wrapper appends xdg-utils at the end of PATH (after /base),
        # so link opening works without shadowing the user's own PATH.
        for c in "${packages.t3} t3" "${packages.t3code} t3code" "${none} t3" "${withCli} t3code" "${withCli} t3"; do
          set -- $c
          path=$(pathOf "$1" "$2")
          case "$path" in
            *${xdgBin}*/base*) fail "$1/bin/$2: xdg-utils precedes /base in $path" ;;
            */base:${xdgBin}) ;;
            *) fail "$1/bin/$2: PATH is $path, expected .../base:${xdgBin}" ;;
          esac
        done

        # Each value: exactly its packages, after the providers and the
        # user's PATH, and before xdg-utils, so the user's own wins.
        for c in "${node} ${nodeBin}" "${uv} ${uvBins}" "${both} ${uvBins}:${nodeBin}"; do
          set -- $c
          path=$(pathOf "$1" t3)
          case "$path" in ${codexBin}:*/base:$2:${xdgBin}) ;; *) fail "$1: PATH is $path, expected the providers, /base, $2, then ${xdgBin}" ;; esac
        done

        # t3code finds the runner on the wrapper's PATH, and nowhere else.
        node ${acpScripts}/acp-check.ts ${none}/bin/t3 - - ${bin pkgs.coreutils}
        node ${acpScripts}/acp-check.ts ${both}/bin/t3 ${nodeBin}/npm ${bin pkgs.uv}/uv ${bin pkgs.coreutils}

        # uv uses the bundled python3, offline, rather than downloading one.
        # (only-system: uv's look for its own Pythons reads /bin/sh's ELF
        # interpreter to tell the libc, and the sandbox has no /bin/sh.)
        PATH=${uvBins} UV_PYTHON_DOWNLOADS=never UV_PYTHON_PREFERENCE=only-system uv venv --offline --no-cache -q venv
        py=$(readlink -f venv/bin/python)
        case "$py" in ${pkgs.python3}/*) ;; *) fail "uv's venv runs $py, not ${pkgs.python3}" ;; esac
        touch $out
      '';
in
{
  inherit acp-runtimes;
}
