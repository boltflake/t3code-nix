# Exercises the CLI's bundled providers and preview browser.
{
  dejavu_fonts,
  expected,
  fontconfig,
  full,
  git,
  makeFontsConf,
  nodejs_26,
  openssh,
  packages,
  pkgs,
  runCommand,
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
            nodejs_26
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
in
{
  t3-smoke = smoke packages.t3;
  t3-nightly-smoke = smoke (packages.t3-nightly or null);
}
