# The NixOS module with programs.t3code.nixpkgs = "stable", against the set
# it's given: the snapshot's (stable-module-eval) or the stable-next one
# (stable-next-module-eval). Its own file, so both twins are built by one
# recipe and have the same derivation when they pass.
{
  lib,
  runCommand,
  path,
  pkgs,
  self,
  cache,
  # The NixOS-stable set to check.
  set,
}:
let
  inherit (pkgs.stdenv.hostPlatform) system;
  module = import ../nixos/module.nix {
    core = import ./module-core.nix {
      inherit (self) packages;
      stable.${system} = set;
      serverBackup.${system}.stable = import ./server-backup.nix { inherit pkgs; };
    };
    inherit cache;
  };
  eval =
    settings:
    (import (path + "/nixos/lib/eval-config.nix") {
      system = null;
      modules = [
        module
        {
          nixpkgs.pkgs = pkgs;
          programs.t3code = settings;
        }
      ];
    }).config;
  installed = c: name: builtins.filter (p: lib.getName p == name) c.environment.systemPackages;
  drvs = map (p: p.drvPath);
  failedAssertion =
    c: builtins.any (a: !a.assertion && lib.hasPrefix "programs.t3code:" a.message) c.assertions;
  unstable = self.packages.${system};

  onStable = eval {
    enable = true;
    nixpkgs = "stable";
  };
  noCli = eval {
    enable = true;
    nixpkgs = "stable";
    cli.enable = false;
  };
  shared = eval {
    enable = true;
    nixpkgs = "stable";
    server.enable = true;
  };
  server = eval {
    nixpkgs = "stable";
    server.enable = true;
  };
  serverBackupOff = eval {
    nixpkgs = "stable";
    server = {
      enable = true;
      backup.enable = false;
    };
  };
  serverBackupKeep = eval {
    nixpkgs = "stable";
    server = {
      enable = true;
      backup.keep = 5;
    };
  };
  explicit = eval {
    enable = true;
    nixpkgs = "stable";
    package = unstable.t3code.override { providers = [ "codex" ]; };
  };
  compat = eval {
    nixpkgs = "stable";
    runtimeCompat = true;
  };
  telemetryOff = eval {
    enable = true;
    nixpkgs = "stable";
    telemetry.enable = false;
  };
  telemetryOn = eval {
    enable = true;
    nixpkgs = "stable";
    telemetry.enable = true;
  };
  firewall = eval {
    enable = true;
    nixpkgs = "stable";
    openFirewall = true;
  };
  withNightly = eval {
    enable = true;
    nixpkgs = "stable";
    channel = "nightly";
  };
  # The module's default CLI with the app: the app's own.
  stableCli = set.t3code.mkDesktopCli { };
  # And a server's without the app: set.t3's own, unless the two stable pins
  # differ in a driver gone-providers.nix lists (matching latestCli in
  # lib/checks/module-eval.nix).
  serverCli = set.t3.override { inherit (set.t3code) providers; };
  tests = {
    "nixpkgs = stable installs the stable set's app and CLI" =
      drvs (installed onStable "t3code") == [ set.t3code.drvPath ]
      && drvs (installed onStable "t3") == [ stableCli.drvPath ]
      && installed noCli "t3" == [ ]
      && !failedAssertion onStable;
    "the stable set's providers go on PATH" =
      let
        names = map lib.getName set.t3code.providers;
      in
      lib.sort lib.lessThan (
        drvs (builtins.filter (p: builtins.elem (lib.getName p) names) onStable.environment.systemPackages)
      ) == lib.sort lib.lessThan (drvs set.t3code.providers);
    "telemetry.enable = false gives the stable set's app and CLI, off" =
      drvs (installed telemetryOff "t3code") == [ (set.t3code.override { telemetry = false; }).drvPath ]
      &&
        drvs (installed telemetryOff "t3") == [
          ((set.t3code.override { telemetry = false; }).mkDesktopCli { }).drvPath
        ]
      && !failedAssertion telemetryOff;
    "telemetry.enable = true gives the stable set's app and CLI, on" =
      drvs (installed telemetryOn "t3code") == [ (set.t3code.override { telemetry = true; }).drvPath ]
      &&
        drvs (installed telemetryOn "t3") == [
          ((set.t3code.override { telemetry = true; }).mkDesktopCli { }).drvPath
        ]
      && !failedAssertion telemetryOn;
    "openFirewall pins the stable set's app and opens its port" =
      drvs (installed firewall "t3code") == [ (set.t3code.override { port = 3773; }).drvPath ]
      && drvs (installed firewall "t3") == [ stableCli.drvPath ]
      && firewall.networking.firewall.allowedTCPPorts == [ 3773 ]
      && !failedAssertion firewall;
    "the server runs the stable set's t3, with the app the app's own" =
      lib.hasPrefix "${serverCli}/bin/" server.systemd.user.services.t3code-server.serviceConfig.ExecStart
      && drvs (installed server "t3") == [ serverCli.drvPath ]
      && lib.hasPrefix "${stableCli}/bin/" shared.systemd.user.services.t3code-server.serviceConfig.ExecStart
      && drvs (installed shared "t3") == [ stableCli.drvPath ];
    "server.backup can be disabled or have its retention changed on stable" =
      !(serverBackupOff.systemd.user.services.t3code-server.serviceConfig ? ExecStartPre)
      && !(serverBackupOff.systemd.user.services.t3code-server.serviceConfig ? TimeoutStartSec)
      &&
        serverBackupKeep.systemd.user.services.t3code-server.serviceConfig.ExecStartPre
        != server.systemd.user.services.t3code-server.serviceConfig.ExecStartPre;
    "an explicit package wins, with its own CLI and providers" =
      drvs (installed explicit "t3code") == [ explicit.programs.t3code.package.drvPath ]
      && drvs (installed explicit "t3") == [ (explicit.programs.t3code.package.mkDesktopCli { }).drvPath ]
      && map (p: map lib.getName p.providers) (installed explicit "t3") == [ [ "codex" ] ];
    "the doctor comes from the stable set" =
      map (p: p.passthru.t3code.drvPath) (installed onStable "t3code-nix-doctor") == [
        set.t3code.drvPath
      ];
    "runtimeCompat alone turns on nix-ld with every library the stable t3 links against, installing nothing else" =
      compat.programs.nix-ld.enable
      &&
        lib.subtractLists (map lib.getName compat.programs.nix-ld.libraries) (
          map lib.getName set.t3-unwrapped.buildInputs
        ) == [ ]
      && installed compat "t3code" == [ ]
      && installed compat "t3" == [ ]
      && installed compat "t3code-nix-doctor" == [ ];
    "stable with the nightly channel fails its assertion, which names the latest channel" =
      builtins.any
        (
          a:
          !a.assertion
          &&
            a.message
            == ''programs.t3code: NixOS stable (nixpkgs = "stable") has T3 Code's latest channel only; set channel = "latest", or nixpkgs = "unstable" for nightly.''
        )
        withNightly.assertions;
  };
  failed = builtins.attrNames (lib.filterAttrs (_: ok: !ok) tests);
in
runCommand "module-eval" { } (
  if failed == [ ] then
    "touch $out"
  else
    "echo ${lib.escapeShellArg "module-eval on NixOS stable: not true: ${lib.concatStringsSep "; " failed}"}; exit 1"
)
