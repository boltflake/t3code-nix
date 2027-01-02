# Checks repository tests, lint, type checking and cache invariants.
{
  cache,
  conditions,
  fetchurl,
  git,
  lib,
  nodejs,
  pkgs,
  runCommand,
  typescript,
}:
let
  # The TypeScript sources as Node runs them (no build step).
  sources = runCommand "t3code-nix-sources" { } ''
    mkdir -p $out
    cp -r ${../../shared} $out/shared
    cp -r ${../../scripts} $out/scripts
    cp -r ${../../tests} $out/tests
    cp -r ${../../watcher} $out/watcher
    cp -r ${../../ci} $out/ci
    mkdir $out/pkgs && cp ${../../pkgs/unfree.nix} $out/pkgs/unfree.nix
    # The split Electron runtime's bootstrapper (electron-boot.test.ts loads
    # it) and the bundled providers' names (status.ts reads them).
    mkdir $out/pkgs/t3code
    cp -r ${../../pkgs/t3code/electron-app} $out/pkgs/t3code/electron-app
    cp ${../../pkgs/t3code/provider-names.json} $out/pkgs/t3code/provider-names.json
    # The status page's package list is checked against these, and the
    # workflows' and actions' wiring that tests read.
    cp ${../../README.md} $out/README.md
    # status.ts copies the link preview's image into the site.
    mkdir $out/docs && cp ${../../docs/social-card.png} $out/docs/social-card.png
    # Not the snapshot: only the stable checks read it, so moving it changes
    # no other check (the equivalence step relies on that).
    cp -r ${
      builtins.path {
        name = "versions";
        path = ../../versions;
        filter = path: _: baseNameOf path != "stable";
      }
    } $out/versions
    mkdir $out/.github && cp -r ${../../.github/workflows} $out/.github/workflows
    cp -r ${../../.github/actions} $out/.github/actions
    cp ${../../.github/zizmor.yml} $out/.github/zizmor.yml
    cp ${../../.github/actionlint.yaml} $out/.github/actionlint.yaml
    cp ${../../.github/dependabot.yml} $out/.github/dependabot.yml
    # test.ts's branch-only check names are checked against it.
    mkdir $out/lib && cp -r ${./.} $out/lib/checks
    cp ${../../package.json} $out/package.json
    cp ${../../tsconfig.json} $out/tsconfig.json
  '';

  # The channel rules, the updater and the workflow's job scripts, against
  # recorded and faked responses and real git repositories; then the
  # linters: actionlint on the workflows for mistakes (with shellcheck on the
  # run: scripts; it doesn't read composite actions), zizmor on the workflows
  # and composite actions for security problems, offline (the sandbox has no
  # GitHub API) and failing on a file it can't read; zizmor also on the
  # Dependabot config (its cooldown audit wants 7 days); and
  # shellcheck on scripts/**/*.sh, which actionlint doesn't see. The
  # copy has no .git, so the files are found and named. Findings we accept are
  # ignored where they occur, with the reason next to them (.github/zizmor.yml
  # has the settings).
  unit =
    runCommand "unit"
      {
        nativeBuildInputs = [
          nodejs
          git
          pkgs.actionlint
          pkgs.zizmor
          pkgs.util-linux # unshare, for tests/smoke.test.ts
          pkgs.jq # ci.yml's `tested` script, run by tests/ci-workflows.test.ts
          pkgs.yq-go # the workflows as parsed YAML, for tests/ci-workflows.test.ts
          pkgs.shellcheck # scripts/**/*.sh (actionlint checks only run: steps)
        ];
      }
      ''
        cp -r ${sources}/. . && chmod -R u+w .
        export HOME=$(mktemp -d)
        node --test --test-timeout=120000 tests/*.test.ts
        zizmor() {
          command zizmor --offline --strict-collection --no-progress \
            --config .github/zizmor.yml "$@"
        }
        # A plain assignment, so a failing find stops the check.
        found=$(find .github/workflows -name '*.yml' -o -name '*.yaml')
        [ -n "$found" ] || { echo "no workflows found"; exit 1; }
        mapfile -t workflows <<< "$found"
        found=$(find .github/actions -name action.yml -o -name action.yaml)
        [ -n "$found" ] || { echo "no composite actions found"; exit 1; }
        mapfile -t actions <<< "$found"
        # Its config names the runner labels it doesn't know yet.
        actionlint -config-file .github/actionlint.yaml "''${workflows[@]}"
        zizmor "''${workflows[@]}" "''${actions[@]}" .github/dependabot.yml
        found=$(find scripts -name '*.sh')
        [ -n "$found" ] || { echo "no scripts/**/*.sh found"; exit 1; }
        mapfile -t shells <<< "$found"
        shellcheck "''${shells[@]}"
        # The linters still catch something with these settings: a broken
        # expression (actionlint's exit code 1: problems found), and a run:
        # script that expands an issue's title (zizmor's 14: a high finding).
        bad=$(mktemp -d)
        printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo "''${{ github.nope( }}"\n' \
          > $bad/expr.yml
        printf 'on: issues\npermissions: {}\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo "''${{ github.event.issue.title }}"\n' \
          > $bad/title.yml
        code=0 && actionlint $bad/expr.yml > $bad/expr.out || code=$?
        [ $code = 1 ] || { echo "actionlint: exit $code, not 1, on a broken expression"; exit 1; }
        grep -qF '[expression]' $bad/expr.out || { echo "actionlint didn't report the expression:"; cat $bad/expr.out; exit 1; }
        code=0 && zizmor $bad/title.yml || code=$?
        [ $code = 14 ] || { echo "zizmor: exit $code, not 14, on a template injection"; exit 1; }
        touch $out
      '';

  # Node's type definitions, for the type check only (pinned npm tarballs;
  # nothing from npm runs).
  typesNode = fetchurl {
    url = "https://registry.npmjs.org/@types/node/-/node-26.6.6.tgz";
    hash = "sha512-MzQj+8Kx3XI40OmUAE6Qoh58ZMNstNNMwn2nfd3qWsfe7nDNSqJNzes4njhz6AHwrSHOffSLwXU6yb474Q4aog==";
  };
  undiciTypes = fetchurl {
    url = "https://registry.npmjs.org/undici-types/-/undici-types-8.9.0.tgz";
    hash = "sha512-KTDyRTYX8sWmKXAikPHHSyc63CRPETMctyjKFupcC6OBLXT3xsN0e9aF7m+mIXutFWpUXuedtowG7iLOzp0kQg==";
  };
  typecheck = runCommand "typecheck" { nativeBuildInputs = [ typescript ]; } ''
    cp -r ${sources}/. . && chmod -R u+w .
    mkdir -p node_modules/@types/node node_modules/undici-types
    tar -xzf ${typesNode} -C node_modules/@types/node --strip-components=1
    tar -xzf ${undiciTypes} -C node_modules/undici-types --strip-components=1
    tsc -p .
    touch $out
  '';
  # Every .nix file is as `nix fmt` leaves it (run that to fix one). Branch
  # CI only (scripts/ci/test.ts BRANCH_ONLY): a nixpkgs bump with a newer
  # nixfmt never fails on it.
  nix-format =
    runCommand "nix-format"
      {
        nativeBuildInputs = [ pkgs.nixfmt ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.fileFilter (f: f.hasExt "nix") ../../.;
        };
      }
      ''
        find $src -name '*.nix' -print0 | xargs -0 nixfmt --check \
          || { echo "run \`nix fmt\` and commit the result"; exit 1; }
        touch $out
      '';
  # statix (anti-patterns; its settings are statix.toml) and deadnix (unused
  # bindings and arguments) find nothing in any .nix file, hidden folders'
  # included. Branch CI only, like nix-format: a nixpkgs bump with stricter
  # linters never fails on it.
  nix-lint =
    runCommand "nix-lint"
      {
        nativeBuildInputs = [
          pkgs.statix
          pkgs.deadnix
        ];
        src = lib.fileset.toSource {
          root = ../../.;
          fileset = lib.fileset.unions [
            ../../statix.toml
            (lib.fileset.fileFilter (f: f.hasExt "nix") ../../.)
          ];
        };
      }
      ''
        cd $src
        statix check --config statix.toml . \
          || { echo "fix these (\`statix fix\` does most)"; exit 1; }
        deadnix --fail --hidden . || { echo "remove the unused bindings (\`deadnix --edit\`)"; exit 1; }
        touch $out
      '';
  # No package depends on which commit it was built from (self.rev and the
  # like), so the paths the tests built are the published commit's paths and
  # the cache job's manifest holds. Packages get only nixpkgs (pkgs/default.nix
  # never sees `self`); this keeps it so.
  no-self-rev = runCommand "no-self-rev" { } ''
    # The flake's own revision only (a fetcher's `rev = …` is fine).
    if grep -rnE '\b(self|sourceInfo)\.(rev|shortRev|dirtyRev|dirtyShortRev|lastModified|lastModifiedDate|narHash)\b|\bsourceInfo\b' \
        ${../../flake.nix} ${../../default.nix} ${../../pkgs} ${../../nixos} ${../../home-manager} \
        $(find ${../.} -path '${../.}/checks' -prune -o -name '*.nix' -print); then
      echo "the Nix code above refers to the flake's revision"; exit 1
    fi
    touch $out
  '';

  # lib/cache.nix is the one definition of the binary cache; flake.nix's
  # nixConfig (which Nix can't evaluate), the templates, the README and
  # docs/home-manager.md have to repeat it.
  cache-settings =
    let
      nixConfig = (import ../../flake.nix).nixConfig or null;
      # The templates give the same lines to new users' flakes.
      templateConfig = (import ../../templates/default/flake.nix).nixConfig or null;
      hmTemplateConfig = (import ../../templates/home-manager/flake.nix).nixConfig or null;
      readme = builtins.readFile ../../README.md;
      hmDoc = builtins.readFile ../../docs/home-manager.md;
    in
    conditions "cache-settings" (
      if cache.publicKey == null then
        {
          "no cache (lib/cache.nix has no key), so flake.nix must have no nixConfig" = nixConfig == null;
          "no cache, so the templates must have no nixConfig either" =
            templateConfig == null && hmTemplateConfig == null;
          "no cache, so the README must not give a key" = !lib.hasInfix ".cachix.org-1:" readme;
          "no cache, so docs/home-manager.md must not give a key" = !lib.hasInfix ".cachix.org-1:" hmDoc;
        }
      else
        {
          "the templates' nixConfig must be exactly lib/cache.nix's substituter and key" =
            builtins.all
              (
                c:
                c == {
                  extra-substituters = [ cache.url ];
                  extra-trusted-public-keys = [ cache.publicKey ];
                }
              )
              [
                templateConfig
                hmTemplateConfig
              ];
          "flake.nix's nixConfig must be exactly lib/cache.nix's substituter and key" =
            nixConfig == {
              extra-substituters = [ cache.url ];
              extra-trusted-public-keys = [ cache.publicKey ];
            };
          "the README must give lib/cache.nix's substituter and key" =
            lib.hasInfix cache.url readme && lib.hasInfix cache.publicKey readme;
          "docs/home-manager.md must give lib/cache.nix's substituter and key" =
            lib.hasInfix cache.url hmDoc && lib.hasInfix cache.publicKey hmDoc;
        }
    ) "";
in
{
  inherit
    unit
    typecheck
    nix-format
    nix-lint
    no-self-rev
    cache-settings
    ;
}
