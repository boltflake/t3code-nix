# What the `t3` of a desktop app runs (wrap.nix's `withCli` and
# `mkDesktopCli`): the server and CLI that the app carries in app.asar, on the
# app's own Electron as plain Node (ELECTRON_RUN_AS_NODE), so the closure
# needs no second runtime (t3-unwrapped). `app` is the unwrapped desktop app
# with the Electron it was given: nixpkgs' in a package of its own
# (electron.nix), or upstream's beside its resources/.
#
# With `cliUnwrapped`, that standalone CLI (cli.nix) instead.
{
  app,
  cliUnwrapped ? null,
}:
let
  binName = app.meta.mainProgram;
  resources = "${app}/libexec/${binName}/resources";
  runtime = app.passthru.electronRuntime or null;
  electronExe =
    if runtime != null then
      "${runtime}/libexec/electron/t3code"
    else
      "${app}/libexec/${binName}/t3code";
  serverEntry = "${resources}/app.asar/apps/server/dist/bin.mjs";
  monitor = "${resources}/resource-monitor/t3-resource-monitor";
in
if cliUnwrapped != null then
  {
    unwrapped = cliUnwrapped;
    program = "${cliUnwrapped}/bin/t3";
    command = "${cliUnwrapped}/bin/t3";
    flags = [ ];
    electronExe = null;
    serverEntry = null;
    resourceMonitorRun = null;
  }
else
  rec {
    unwrapped = app;
    # What makeWrapper wraps, and with which arguments of its own.
    program = electronExe;
    flags = [
      "--run"
      resourceMonitorRun
      "--set"
      "ELECTRON_RUN_AS_NODE"
      "1"
      "--add-flags"
      serverEntry
    ];
    # The same as a shell command, for the build (the completions).
    command = "ELECTRON_RUN_AS_NODE=1 T3CODE_RESOURCE_MONITOR_PATH=${monitor} ${electronExe} ${serverEntry}";
    # A running server's first two arguments (the doctor compares them).
    inherit electronExe serverEntry;
    # The app gives its own server this path; started on its own, a release
    # without pingdotgg/t3code#71230 doesn't look beside app.asar and runs
    # without resource usage. One the user set stays (empty or blank is
    # unset, as for T3CODE_CLOUDFLARED_PATH).
    resourceMonitorRun = ''case "''${T3CODE_RESOURCE_MONITOR_PATH-}" in *[![:space:]]*) ;; *) export T3CODE_RESOURCE_MONITOR_PATH=${monitor} ;; esac'';
  }
