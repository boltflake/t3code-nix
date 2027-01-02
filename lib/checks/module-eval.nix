# Evaluates the NixOS module on a bare system with representative options.
{
  cache,
  conditions,
  drivers,
  fails,
  lib,
  overlayAllowed,
  packages,
  path,
  pinOf,
  pkgs,
  self,
}:
{
  # The NixOS module, evaluated on a bare system.
  module-eval =
    let
      system =
        module: settings:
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
      # The cache option is also checked with a made-up cache, so the check
      # doesn't depend on lib/cache.nix's values.
      example = {
        url = "https://example.cachix.org";
        publicKey = "example.cachix.org-1:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
      };
      withCache = import ../../nixos/module.nix {
        core = import ../module-core.nix {
          inherit (self) packages;
          serverBackup.${pkgs.stdenv.hostPlatform.system}.unstable = import ../server-backup.nix {
            inherit pkgs;
          };
        };
        cache = example;
      };
      aliasedSystem =
        settings:
        (import (path + "/nixos/lib/eval-config.nix") {
          system = null;
          modules = [
            self.nixosModules.default
            {
              nixpkgs.pkgs = pkgs;
              programs.t3code-nix = settings;
            }
          ];
        }).config;
      # A distinct, free explicit package of this flake.
      otherApp = packages.t3code.override { acpRuntimes = [ "uv" ]; };
      real = system self.nixosModules.default { enable = true; };
      realCli = system self.nixosModules.default {
        enable = true;
        cli.enable = true;
      };
      realNoCli = system self.nixosModules.default {
        enable = true;
        cli.enable = false;
      };
      withProviders = system self.nixosModules.default {
        enable = true;
        providers = [
          "codex"
          "claude"
        ];
      };
      on = system withCache { enable = true; };
      noCache = system withCache {
        enable = true;
        binaryCache = false;
        runtimeCompat = true;
        package = otherApp;
      };
      off = system withCache { };
      noPolicy = system self.nixosModules.default {
        enable = true;
        providers = [ "claude" ];
        claudeCodePolicy = false;
      };
      serverOnly = system self.nixosModules.default {
        providers = [
          "codex"
          "claude"
        ];
        server.enable = true;
        server.users = [ "u" ];
      };
      otherPackage = system self.nixosModules.default {
        package = pkgs.hello;
        server.enable = true;
        server.users = [ "u" ];
      };
      policy = c: c.environment.etc."claude-code/managed-settings.d/10-t3code-nix.json" or null;
      # The plain options.
      nightly = system self.nixosModules.default {
        enable = true;
        channel = "nightly";
      };
      # The CLI of a server without the app: the headless one, which bundles
      # the app's providers (t3's own, unless the two channel pins differ in a
      # driver gone-providers.nix lists).
      latestCli = packages.t3.override { inherit (packages.t3code) providers; };
      # The CLI with the app: the app's own.
      appCliOf = app: (app.mkDesktopCli { }).drvPath;
      cliDrvs = c: map (p: p.drvPath) (installed c "t3" ++ installed c "t3-nightly");
      # The app and the server, which share it.
      shared = system self.nixosModules.default {
        enable = true;
        server.enable = true;
        server.users = [ "u" ];
      };
      sharedNoCli = system self.nixosModules.default {
        enable = true;
        cli.enable = false;
        server.enable = true;
        server.users = [ "u" ];
      };
      sharedAllowed = system self.nixosModules.default {
        enable = true;
        cli.allowUpstreamService = true;
        server.enable = true;
        server.users = [ "u" ];
      };
      # A `t3` given as the package, on its own and with the server.
      cliPackage = system self.nixosModules.default {
        enable = true;
        package = packages.t3;
      };
      cliPackageNoCli = system self.nixosModules.default {
        enable = true;
        package = packages.t3;
        cli.enable = false;
      };
      cliPackageServer = system self.nixosModules.default {
        enable = true;
        package = packages.t3;
        providers = [ "codex" ];
        cli.allowUpstreamService = true;
        server.enable = true;
        server.users = [ "u" ];
      };
      cliPackageGuarded = system self.nixosModules.default {
        enable = true;
        package = packages.t3.override { allowUpstreamService = true; };
        server.enable = true;
        server.users = [ "u" ];
      };
      picked = system self.nixosModules.default {
        enable = true;
        providers = [ "codex" ];
        cli.enable = true;
      };
      explicitPicked = system self.nixosModules.default {
        enable = true;
        package = otherApp;
        providers = [ "codex" ];
      };
      explicitCli = system self.nixosModules.default {
        enable = true;
        package = otherApp;
        cli.enable = true;
      };
      customCli = system self.nixosModules.default {
        enable = true;
        package = packages.t3code.override { providers = [ "pi" ]; };
        cli.enable = true;
      };
      # A package of another kind: `override` without `passthru`.
      plain = {
        type = "derivation";
        name = "plain";
        outPath = "/plain";
        override = _: plain;
      };
      other = system self.nixosModules.default {
        enable = true;
        package = plain;
      };
      typo = system self.nixosModules.default {
        enable = true;
        providers = [ "codx" ];
      };
      unwrapped = system self.nixosModules.default {
        enable = true;
        package = packages.t3code-unwrapped;
        providers = [ "codex" ];
      };
      # acpRuntimes: set, kept from the package, cleared, on another package.
      acpSet = system self.nixosModules.default {
        enable = true;
        acpRuntimes = [ "nodejs" ];
        cli.enable = true;
      };
      acpKept = system self.nixosModules.default {
        enable = true;
        package = packages.t3code.override { acpRuntimes = [ "uv" ]; };
        cli.enable = true;
      };
      acpCleared = system self.nixosModules.default {
        enable = true;
        package = packages.t3code.override { acpRuntimes = [ "uv" ]; };
        acpRuntimes = [ ];
        cli.enable = true;
      };
      acpExplicit = system self.nixosModules.default {
        enable = true;
        package = otherApp;
        acpRuntimes = [ "nodejs" ];
      };
      acpServer = system self.nixosModules.default {
        server.enable = true;
        acpRuntimes = [ "nodejs" ];
      };
      acpOther = system self.nixosModules.default {
        enable = true;
        package = plain;
        acpRuntimes = [ "nodejs" ];
      };
      # electron: unset (the package's own, auto), set, on an explicit
      # package of this flake, and on a package that can't take it.
      electronUnset = system self.nixosModules.default { enable = true; };
      electronSet = system self.nixosModules.default {
        enable = true;
        electron = "bundled";
      };
      electronExplicit = system self.nixosModules.default {
        enable = true;
        package = otherApp;
        electron = "bundled";
      };
      electronCli = system self.nixosModules.default {
        enable = true;
        package = packages.t3;
        electron = "bundled";
      };
      # A wrapper from before acpRuntimes: providers, but no acpRuntimes.
      older = plain // {
        providers = [ ];
        passthru.providers = [ ];
        override = args: if args ? acpRuntimes then throw "unexpected argument acpRuntimes" else older;
      };
      acpOlder = system self.nixosModules.default {
        enable = true;
        package = older;
        acpRuntimes = [ "nodejs" ];
      };
      # The server (programs.t3code.server).
      server =
        settings:
        system self.nixosModules.default {
          server = {
            enable = true;
          }
          // settings;
        };
      srvDefault = server { };
      srvSet = server {
        users = [ "alice" ];
        home = "%h/.t3-server";
        port = 4000;
        lan = true;
        openFirewall = true;
        logLevel = "Debug";
        environmentFile = "/run/secrets/t3";
      };
      srvPicked = system self.nixosModules.default {
        channel = "nightly";
        providers = [ "codex" ];
        server.enable = true;
      };
      srvAllowed = system self.nixosModules.default {
        server.enable = true;
        cli.allowUpstreamService = true;
      };
      srvBackupOff = server { backup.enable = false; };
      srvBackupOffKeep = server {
        backup = {
          enable = false;
          keep = 5;
        };
      };
      srvBackupKeepDefault = server { backup.keep = 3; };
      srvBackupKeep1 = server { backup.keep = 1; };
      srvBackupKeep5 = server { backup.keep = 5; };
      srvBackupAliased = aliasedSystem {
        server = {
          enable = true;
          backup = {
            enable = lib.mkForce false;
            keep = lib.mkDefault 5;
          };
        };
      };
      cliAlone = system self.nixosModules.default { cli.enable = true; };
      compatAlone = system self.nixosModules.default { runtimeCompat = true; };
      unitOf = c: c.systemd.user.services.t3code-server;
      exec = c: (unitOf c).serviceConfig.ExecStart;
      envOf = c: removeAttrs (unitOf c).environment [ "PATH" ];
      # Ours among the installed packages, by name.
      installed = c: name: builtins.filter (p: lib.getName p == name) c.environment.systemPackages;
      providersOf = c: name: map (p: map lib.getName p.providers) (installed c name);
      acpOf = c: name: map (p: p.passthru.acpRuntimes) (installed c name);
      # Only the module's own: a bare system fails others (no boot loader).
      failedAssertion =
        c: builtins.any (a: !a.assertion && lib.hasPrefix "programs.t3code:" a.message) c.assertions;
      names = map lib.getName;
      # The providers among the installed packages, as sorted derivations, so
      # another build of the same name doesn't pass.
      allProviders = names (builtins.attrValues drivers);
      providersInstalled =
        c: builtins.filter (p: builtins.elem (lib.getName p) allProviders) c.environment.systemPackages;
      sortedDrvs = ps: lib.sort lib.lessThan (map (p: p.drvPath) ps);
      onPath = c: sortedDrvs (providersInstalled c);
      # The app as a store path given as a string (types.package keeps it).
      appString = system self.nixosModules.default {
        enable = true;
        package = "${pkgs.hello}";
      };
      # The app of another kind, with the CLI: the CLI's providers.
      otherCli = system self.nixosModules.default {
        enable = true;
        package = pkgs.hello;
        cli.enable = true;
      };
      offPath = system self.nixosModules.default {
        enable = true;
        providers = [
          "codex"
          "claude"
        ];
        providersOnPath = false;
      };
      cached = c: builtins.elem example.url c.nix.settings.substituters;
      keyed = c: builtins.elem example.publicKey c.nix.settings.trusted-public-keys;
      # The app with its own t3 (withCli, as the overlay's pkgs.t3code), with
      # the module's CLI or server, and its providers picked by the module.
      withCliApp = packages.t3code.override { withCli = true; };
      # The overlay's own pkgs.t3code here.
      appCli = system self.nixosModules.default {
        enable = true;
        package = overlayAllowed.t3code;
        cli.enable = true;
      };
      # The app's build is never forced on a server-only host: its output path
      # throws here.
      appServerOnly = system self.nixosModules.default {
        package = withCliApp // {
          outPath = throw "the app's output path was read on a server-only host";
          drvPath = throw "the app's drvPath was read on a server-only host";
        };
        server.enable = true;
      };
      appServer = system self.nixosModules.default {
        enable = true;
        package = overlayAllowed.t3code;
        providers = [ "codex" ];
        server.enable = true;
      };
      appAlone = system self.nixosModules.default {
        enable = true;
        package = withCliApp;
        cli.enable = false;
      };
      highPrio = p: (p.meta.priority or 5) < 5;
      doctorOf = c: builtins.head (installed c "t3code-nix-doctor");
      # Usage data (telemetry.enable) and preview browser (previewBrowser.enable).
      telemetryOf = c: name: map (p: p.passthru.telemetry) (installed c name);
      browserOf = c: name: map (p: (p.passthru.previewBrowser or null) != null) (installed c name);
      telOn = system self.nixosModules.default {
        enable = true;
        cli.enable = true;
        telemetry.enable = true;
      };
      telServerOn = system self.nixosModules.default {
        server.enable = true;
        server.users = [ "u" ];
        telemetry.enable = true;
      };
      telPickedOn = system self.nixosModules.default {
        enable = true;
        cli.enable = true;
        providers = [ "codex" ];
        acpRuntimes = [ "nodejs" ];
        telemetry.enable = true;
      };
      telKeptOn = system self.nixosModules.default {
        enable = true;
        cli.enable = true;
        package = packages.t3code.override { telemetry = true; };
      };
      telForcedOff = system self.nixosModules.default {
        enable = true;
        cli.enable = true;
        package = packages.t3code.override { telemetry = true; };
        telemetry.enable = false;
      };
      telOtherOn = system self.nixosModules.default {
        enable = true;
        cli.enable = true;
        package = pkgs.hello;
        telemetry.enable = true;
      };
      telOther = system self.nixosModules.default {
        enable = true;
        package = pkgs.hello;
        providers = [ "codex" ];
        acpRuntimes = [ "nodejs" ];
        telemetry.enable = false;
      };
      # A wrapper from before telemetry and previewBrowser: providers and
      # acpRuntimes, neither newer passthru.
      telOlderPkg = plain // {
        providers = [ ];
        passthru.providers = [ ];
        passthru.acpRuntimes = [ ];
        override =
          args:
          if args ? telemetry then
            throw "unexpected argument telemetry"
          else if args ? withPreviewBrowser then
            throw "unexpected argument withPreviewBrowser"
          else
            telOlderPkg;
      };
      telOlderOn = system self.nixosModules.default {
        enable = true;
        cli.enable = true;
        package = telOlderPkg;
        telemetry.enable = true;
      };
      telOlderUnset = system self.nixosModules.default {
        enable = true;
        cli.enable = true;
        package = telOlderPkg;
      };
      # The server without the app, whatever `package` is: its t3 takes it.
      telServerOther = system self.nixosModules.default {
        package = pkgs.hello;
        server.enable = true;
        server.users = [ "u" ];
        telemetry.enable = false;
      };
      telServerOlder = system self.nixosModules.default {
        package = telOlderPkg;
        server.enable = true;
        server.users = [ "u" ];
        telemetry.enable = false;
      };
      telOlder = system self.nixosModules.default {
        enable = true;
        package = telOlderPkg;
        providers = [ "codex" ];
        acpRuntimes = [ "nodejs" ];
        telemetry.enable = false;
      };
      telemetryFails =
        c:
        builtins.any (
          a:
          !a.assertion
          &&
            a.message
            == "programs.t3code: telemetry.enable = false needs a package from a t3code-nix that has it (t3code, t3code-nightly, t3 … or an .override of one), not ${
              c.programs.t3code.package.name or "this package"
            }; or set T3CODE_TELEMETRY_ENABLED=false in its environment yourself."
        ) c.assertions;
      browserOn = system self.nixosModules.default {
        enable = true;
        cli.enable = true;
        previewBrowser.enable = true;
      };
      browserServerOn = system self.nixosModules.default {
        server.enable = true;
        server.users = [ "u" ];
        previewBrowser.enable = true;
      };
      browserKeptOn = system self.nixosModules.default {
        enable = true;
        cli.enable = true;
        package = packages.t3code.override { withPreviewBrowser = true; };
      };
      browserForcedOff = system self.nixosModules.default {
        enable = true;
        cli.enable = true;
        package = packages.t3code.override { withPreviewBrowser = true; };
        previewBrowser.enable = false;
      };
      browserUnwrapped = system self.nixosModules.default {
        enable = true;
        package = packages.t3code-unwrapped;
        previewBrowser.enable = true;
      };
      browserOther = system self.nixosModules.default {
        enable = true;
        package = pkgs.hello;
        previewBrowser.enable = true;
      };
      browserOlder = system self.nixosModules.default {
        enable = true;
        package = telOlderPkg;
        previewBrowser.enable = true;
      };
      browserServerOtherOn = system self.nixosModules.default {
        package = pkgs.hello;
        server.enable = true;
        previewBrowser.enable = true;
      };
      browserServerOtherOff = system self.nixosModules.default {
        package = pkgs.hello;
        server.enable = true;
        previewBrowser.enable = false;
      };
      browserFails =
        c:
        builtins.any (
          a:
          !a.assertion
          &&
            a.message
            == "programs.t3code: previewBrowser.enable needs a package from this flake with providers (t3code, t3code-nightly, t3 … or an .override of one), not ${
              c.programs.t3code.package.name or "this package"
            }; or leave it unset and use .override { withPreviewBrowser = true; }."
        ) c.assertions;
      browserAliased = aliasedSystem {
        enable = true;
        cli.enable = true;
        previewBrowser.enable = true;
      };
      # Priority for telemetry.enable and previewBrowser.enable, through both
      # programs.t3code and the programs.t3code-nix alias: plain and mkDefault
      # count as set (turning an overridden-on package off), while
      # mkOptionDefault ties the declared default (1500) and leaves the package
      # alone.
      bothOnPkg = packages.t3code.override {
        telemetry = true;
        withPreviewBrowser = true;
      };
      prioWith =
        eval: val:
        eval {
          enable = true;
          cli.enable = true;
          package = bothOnPkg;
          telemetry.enable = val;
          previewBrowser.enable = val;
        };
      prioDirectPlain = prioWith (system self.nixosModules.default) false;
      prioDirectMkDefault = prioWith (system self.nixosModules.default) (lib.mkDefault false);
      prioDirectOptDefault = prioWith (system self.nixosModules.default) (lib.mkOptionDefault true);
      prioAliasPlain = prioWith aliasedSystem false;
      prioAliasMkDefault = prioWith aliasedSystem (lib.mkDefault false);
      prioAliasOptDefault = prioWith aliasedSystem (lib.mkOptionDefault true);
      prioOtherOptDefault = system self.nixosModules.default {
        enable = true;
        cli.enable = true;
        package = pkgs.hello;
        telemetry.enable = lib.mkOptionDefault true;
        previewBrowser.enable = lib.mkOptionDefault true;
      };
      # Removed options: updateCheck.enable and excludeProviders fail in both namespaces.
      updRemovedDirect = system self.nixosModules.default {
        enable = true;
        updateCheck.enable = false;
      };
      updRemovedAlias = aliasedSystem {
        enable = true;
        updateCheck.enable = false;
      };
      exclRemovedDirect = system self.nixosModules.default {
        enable = true;
        excludeProviders = [ "codex" ];
      };
      exclRemovedAlias = aliasedSystem {
        enable = true;
        excludeProviders = [ "codex" ];
      };
      # The desktop app's port (openFirewall, port).
      portOf = c: name: map (p: p.passthru.port) (installed c name);
      opened = c: c.networking.firewall.allowedTCPPorts;
      failed =
        c:
        map (a: a.message) (
          builtins.filter (a: !a.assertion && lib.hasPrefix "programs.t3code:" a.message) c.assertions
        );
      fwOn = system self.nixosModules.default {
        enable = true;
        cli.enable = true;
        openFirewall = true;
      };
      fwPicked = system self.nixosModules.default {
        enable = true;
        package = withCliApp;
        providers = [ "codex" ];
        electron = "bundled";
        telemetry.enable = false;
        openFirewall = true;
        port = 3780;
        server.enable = true;
        server.users = [ "u" ];
        server.openFirewall = true;
      };
      fwClash = system self.nixosModules.default {
        enable = true;
        openFirewall = true;
        server.enable = true;
      };
      # The package's own port, with the server on that one.
      fwPkgClash = system self.nixosModules.default {
        enable = true;
        package = packages.t3code.override { port = 3773; };
        server.enable = true;
        server.users = [ "u" ];
      };
      fwRepinned = system self.nixosModules.default {
        enable = true;
        package = packages.t3code.override { port = 3790; };
        openFirewall = true;
      };
      fwPortOnly = system self.nixosModules.default {
        enable = true;
        port = 3780;
      };
      clashMessage =
        fix:
        "programs.t3code: the desktop app's port and server.port are both 3773, and only one of the app and the server can listen on it; set ${fix} to another one.";
      fwOther = system self.nixosModules.default {
        enable = true;
        package = pkgs.hello;
        openFirewall = true;
      };
      fwCli = system self.nixosModules.default {
        enable = true;
        package = packages.t3;
        openFirewall = true;
      };
      # A desktop wrapper from before port: everything else, no port.
      fwOlderPkg = plain // {
        providers = [ ];
        passthru.providers = [ ];
        passthru.acpRuntimes = [ ];
        passthru.telemetry = true;
        passthru.electron = "electron";
        override = args: if args ? port then throw "unexpected argument port" else fwOlderPkg;
      };
      fwOlder = system self.nixosModules.default {
        enable = true;
        package = fwOlderPkg;
        openFirewall = true;
      };
      portFails =
        c:
        failed c == [
          "programs.t3code: openFirewall needs this flake's desktop app from a t3code-nix that has `port` (t3code, t3code-nightly or an .override of one), not ${c.programs.t3code.package.name}; or open the app's port with networking.firewall.allowedTCPPorts yourself."
        ];
      # Whether evaluating it (all of it) fails.
      throws = x: !(builtins.tryEval (builtins.deepSeq x x)).success;
      fwPort =
        port:
        system self.nixosModules.default {
          enable = true;
          openFirewall = true;
          inherit port;
        };
      fwNoApp = system self.nixosModules.default {
        openFirewall = true;
        server.enable = true;
        server.users = [ "u" ];
      };
    in
    conditions "module-eval" {
      "openFirewall pins the app's port and opens it; the CLI isn't pinned" =
        portOf fwOn "t3code" == [ 3773 ]
        && opened fwOn == [ 3773 ]
        && portOf fwOn "t3" == [ null ]
        && !failedAssertion fwOn;
      "openFirewall keeps the rest of the selection, beside the server's port" =
        portOf fwPicked "t3code" == [ 3780 ]
        && providersOf fwPicked "t3code" == [ [ "codex" ] ]
        && telemetryOf fwPicked "t3code" == [ false ]
        &&
          (builtins.head (installed fwPicked "t3code")).drvPath == (withCliApp.override {
            providers = [ "codex" ];
            electron = "bundled";
            port = 3780;
          }).drvPath
        &&
          lib.sort lib.lessThan (opened fwPicked) == [
            3773
            3780
          ]
        && (envOf fwPicked).T3CODE_PORT == "3773"
        && portOf fwPicked "t3" == [ null ]
        && !failedAssertion fwPicked;
      "off by default: the app as the package is, and no port opened" =
        (builtins.head (installed real "t3code")).drvPath == packages.t3code.drvPath
        && portOf real "t3code" == [ null ]
        && opened real == [ ];
      "the app's port on the server's fails with its own message, from openFirewall or the package" =
        failed fwClash == [ (clashMessage "programs.t3code.port") ]
        && failed fwPkgClash == [ (clashMessage "the package's port") ];
      "openFirewall over a package's own pin warns, and port wins" =
        portOf fwRepinned "t3code" == [ 3773 ]
        && opened fwRepinned == [ 3773 ]
        && builtins.elem ''
          programs.t3code.openFirewall pins the app to programs.t3code.port
          (3773) and opens that one, in place of the port
          its package is pinned to (3790);
          to keep that one, set programs.t3code.port = 3790.'' fwRepinned.warnings
        && !builtins.any (lib.hasInfix "its package is pinned to") (fwOn.warnings ++ fwPicked.warnings);
      "port without openFirewall warns and pins nothing; the default doesn't warn" =
        portOf fwPortOnly "t3code" == [ null ]
        && opened fwPortOnly == [ ]
        && builtins.any (lib.hasPrefix "programs.t3code.port applies with programs.t3code.openFirewall only") fwPortOnly.warnings
        && !builtins.any (lib.hasInfix "programs.t3code.port applies") (real.warnings ++ fwOn.warnings);
      "openFirewall with a package that can't take a port fails with its own message" = portFails fwOther;
      "so does the CLI, and a desktop wrapper from before port, rather than an evaluation error" =
        portFails fwCli
        && portFails fwOlder
        && !throws (map (p: p.drvPath) (installed fwCli "t3"))
        && !throws (map (p: p.outPath) (installed fwOlder "plain"));
      "port takes 1 to 65535, in the module and the wrapper; the CLI takes none" =
        portOf (fwPort 1) "t3code" == [ 1 ]
        && portOf (fwPort 65535) "t3code" == [ 65535 ]
        && throws (fwPort 0).programs.t3code.port
        && throws (fwPort 65536).programs.t3code.port
        && !throws (packages.t3code.override { port = 65535; }).drvPath
        && throws (packages.t3code.override { port = 0; }).drvPath
        && throws (packages.t3code.override { port = "3780"; }).drvPath
        && throws (packages.t3.override { port = 3780; }).drvPath;
      "openFirewall without the app warns, opens nothing and leaves the server's t3 alone" =
        opened fwNoApp == [ ]
        && (envOf fwNoApp).T3CODE_PORT == "3773"
        && portOf fwNoApp "t3" == [ null ]
        && builtins.any (lib.hasPrefix "programs.t3code.openFirewall opens the desktop app's port") fwNoApp.warnings
        && !failedAssertion fwNoApp;
      "openFirewall and port have the programs.t3code-nix name too" =
        let
          c =
            (import (path + "/nixos/lib/eval-config.nix") {
              system = null;
              modules = [
                self.nixosModules.default
                {
                  nixpkgs.pkgs = pkgs;
                  programs.t3code-nix = {
                    enable = true;
                    openFirewall = true;
                    port = 3790;
                  };
                }
              ];
            }).config;
        in
        portOf c "t3code" == [ 3790 ] && opened c == [ 3790 ];
      "telemetry is off by default, app and CLI" =
        telemetryOf realCli "t3code" == [ false ]
        && telemetryOf realCli "t3" == [ false ]
        && telemetryOf srvDefault "t3" == [ false ]
        && !failedAssertion realCli;
      "telemetry.enable = true reaches the app and the CLI" =
        telemetryOf telOn "t3code" == [ true ]
        && telemetryOf telOn "t3" == [ true ]
        && !failedAssertion telOn;
      "a server-only host's t3 has telemetry.enable, and the server runs that t3" =
        telemetryOf telServerOn "t3" == [ true ]
        && lib.hasPrefix "${(latestCli.override { telemetry = true; })}/bin/" (exec telServerOn)
        && !failedAssertion telServerOn;
      "telemetry.enable = true goes with providers and acpRuntimes" =
        telemetryOf telPickedOn "t3code" == [ true ]
        && telemetryOf telPickedOn "t3" == [ true ]
        && providersOf telPickedOn "t3code" == [ [ "codex" ] ]
        && providersOf telPickedOn "t3" == [ [ "codex" ] ]
        && acpOf telPickedOn "t3code" == [ [ "nodejs" ] ]
        && acpOf telPickedOn "t3" == [ [ "nodejs" ] ]
        && !failedAssertion telPickedOn;
      "a package overridden on stays on with telemetry.enable unset, and the CLI follows; explicit false beats it" =
        telemetryOf telKeptOn "t3code" == [ true ]
        && telemetryOf telKeptOn "t3" == [ true ]
        && telemetryOf telForcedOff "t3code" == [ false ]
        && telemetryOf telForcedOff "t3" == [ false ]
        && !failedAssertion telKeptOn
        && !failedAssertion telForcedOff;
      "an app given as a store path string still gives a doctor" =
        let
          # (lib.getName can't read the string: the doctor among the rest.)
          doctor = builtins.head (
            builtins.filter (
              p: builtins.isAttrs p && lib.getName p == "t3code-nix-doctor"
            ) appString.environment.systemPackages
          );
        in
        lib.hasSuffix ".drv" doctor.drvPath && doctor.appInner == null;
      "the doctor knows the CLI's unwrapped package, which a running server's path shows" =
        let
          path = (doctorOf srvDefault).cliUnwrappedPath;
        in
        path != ""
        &&
          path == builtins.unsafeDiscardStringContext (
            toString (builtins.head (installed srvDefault "t3")).passthru.unwrapped
          )
        # The app's, with the app: and the program and server entry it runs,
        # all without string context so the doctor stays lightweight.
        && !builtins.hasContext path
        && !builtins.hasContext (doctorOf shared).cliUnwrappedPath
        && !builtins.hasContext (doctorOf shared).cliElectronExePath
        && !builtins.hasContext (doctorOf shared).cliServerEntryPath
        &&
          (doctorOf shared).cliUnwrappedPath
          == builtins.unsafeDiscardStringContext "${packages.t3code.unwrapped}"
        &&
          (doctorOf shared).cliElectronExePath
          == builtins.unsafeDiscardStringContext (packages.t3code.mkDesktopCli { }).electronExe
        &&
          (doctorOf shared).cliServerEntryPath
          == builtins.unsafeDiscardStringContext (packages.t3code.mkDesktopCli { }).serverEntry
        && (doctorOf srvDefault).cliElectronExePath == ""
        && (doctorOf srvDefault).cliServerEntryPath == "";
      "telemetry: a server without the app turns it off whatever the package" =
        telemetryOf telServerOther "t3" == [ false ]
        && telemetryOf telServerOlder "t3" == [ false ]
        && !failedAssertion telServerOther
        && !failedAssertion telServerOlder;
      "telemetry: explicit false on a package that can't take it fails with its own message" =
        telemetryFails telOther && !failedAssertion other;
      "telemetry: so does a wrapper from before it, rather than an evaluation error" =
        telemetryFails telOlder
        && (builtins.tryEval (builtins.deepSeq (map (p: p.name) telOlder.environment.systemPackages) true))
          .success;
      "telemetry: true or unset on a foreign or older package evaluates without failing" =
        telemetryOf telOtherOn "t3" == [ true ]
        && telemetryOf telOlderOn "t3" == [ true ]
        && telemetryOf telOlderUnset "t3" == [ false ]
        && !failedAssertion telOtherOn
        && !failedAssertion telOlderOn
        && !failedAssertion telOlderUnset
        && !failedAssertion otherCli
        && (builtins.tryEval (builtins.deepSeq (map (p: p.name) otherCli.environment.systemPackages) true))
          .success
        && (builtins.tryEval (
          builtins.deepSeq (map (p: p.name) telOlderOn.environment.systemPackages) true
        )).success;
      "previewBrowser is off by default, app and CLI" =
        browserOf realCli "t3code" == [ false ]
        && browserOf realCli "t3" == [ false ]
        && browserOf srvDefault "t3" == [ false ];
      "previewBrowser.enable = true reaches the app, the CLI and the server's t3, and works via the alias" =
        browserOf browserOn "t3code" == [ true ]
        && browserOf browserOn "t3" == [ true ]
        && browserOf browserServerOn "t3" == [ true ]
        && lib.hasPrefix "${(latestCli.override { withPreviewBrowser = true; })}/bin/" (
          exec browserServerOn
        )
        && browserOf browserAliased "t3code" == [ true ]
        && browserOf browserAliased "t3" == [ true ]
        && !failedAssertion browserOn
        && !failedAssertion browserServerOn
        && !failedAssertion browserAliased;
      "previewBrowser follows an overridden package when unset, and explicit false beats it" =
        browserOf browserKeptOn "t3code" == [ true ]
        && browserOf browserKeptOn "t3" == [ true ]
        && browserOf browserForcedOff "t3code" == [ false ]
        && browserOf browserForcedOff "t3" == [ false ]
        && !failedAssertion browserKeptOn
        && !failedAssertion browserForcedOff;
      "previewBrowser.enable = true fails with its own message on a package that can't take it" =
        browserFails browserUnwrapped
        && browserFails browserOther
        && browserFails browserOlder
        && (builtins.tryEval (
          builtins.deepSeq (map (p: p.name) browserOlder.environment.systemPackages) true
        )).success;
      "previewBrowser on a server-only host with a foreign package evaluates for both true and explicit false" =
        browserOf browserServerOtherOn "t3" == [ true ]
        && browserOf browserServerOtherOff "t3" == [ false ]
        && !failedAssertion browserServerOtherOn
        && !failedAssertion browserServerOtherOff;
      "telemetry and previewBrowser priority: plain and mkDefault win, mkOptionDefault ties the default, in both namespaces" =
        telemetryOf prioDirectPlain "t3code" == [ false ]
        && telemetryOf prioDirectPlain "t3" == [ false ]
        && browserOf prioDirectPlain "t3code" == [ false ]
        && browserOf prioDirectPlain "t3" == [ false ]
        && telemetryOf prioDirectMkDefault "t3code" == [ false ]
        && telemetryOf prioDirectMkDefault "t3" == [ false ]
        && browserOf prioDirectMkDefault "t3code" == [ false ]
        && browserOf prioDirectMkDefault "t3" == [ false ]
        && telemetryOf prioDirectOptDefault "t3code" == [ true ]
        && telemetryOf prioDirectOptDefault "t3" == [ true ]
        && browserOf prioDirectOptDefault "t3code" == [ true ]
        && browserOf prioDirectOptDefault "t3" == [ true ]
        && !failedAssertion prioDirectOptDefault
        && telemetryOf prioAliasPlain "t3code" == [ false ]
        && telemetryOf prioAliasPlain "t3" == [ false ]
        && browserOf prioAliasPlain "t3code" == [ false ]
        && browserOf prioAliasPlain "t3" == [ false ]
        && telemetryOf prioAliasMkDefault "t3code" == [ false ]
        && telemetryOf prioAliasMkDefault "t3" == [ false ]
        && browserOf prioAliasMkDefault "t3code" == [ false ]
        && browserOf prioAliasMkDefault "t3" == [ false ]
        && telemetryOf prioAliasOptDefault "t3code" == [ true ]
        && telemetryOf prioAliasOptDefault "t3" == [ true ]
        && browserOf prioAliasOptDefault "t3code" == [ true ]
        && browserOf prioAliasOptDefault "t3" == [ true ]
        && !failedAssertion prioAliasOptDefault
        && telemetryOf prioOtherOptDefault "t3" == [ false ]
        && browserOf prioOtherOptDefault "t3" == [ false ]
        && !failedAssertion prioOtherOptDefault;
      "updateCheck.enable is a removed option in both namespaces" =
        builtins.any (
          a: !a.assertion && lib.hasInfix "update notice was removed" a.message
        ) updRemovedDirect.assertions
        && builtins.any (
          a: !a.assertion && lib.hasInfix "update notice was removed" a.message
        ) updRemovedAlias.assertions;
      "excludeProviders is a removed option in both namespaces" =
        builtins.any (
          a: !a.assertion && lib.hasInfix "excludeProviders was removed" a.message
        ) exclRemovedDirect.assertions
        && builtins.any (
          a: !a.assertion && lib.hasInfix "excludeProviders was removed" a.message
        ) exclRemovedAlias.assertions;
      "the doctor gets the app's and the CLI's usage data and preview browser settings" =
        (doctorOf real).appTelemetry == false
        && (doctorOf real).cliTelemetry == false
        && (doctorOf real).appBrowser == false
        && (doctorOf real).cliBrowser == false
        && (doctorOf telOn).appTelemetry == true
        && (doctorOf telOn).cliTelemetry == true
        && (doctorOf srvDefault).appTelemetry == "none"
        && (doctorOf srvDefault).cliTelemetry == false
        && (doctorOf telServerOn).appTelemetry == "none"
        && (doctorOf telServerOn).cliTelemetry == true
        && (doctorOf browserOn).appBrowser == true
        && (doctorOf browserOn).cliBrowser == true
        && (doctorOf browserServerOn).appBrowser == "none"
        && (doctorOf browserServerOn).cliBrowser == true
        && (doctorOf otherCli).appTelemetry == null
        && (doctorOf otherCli).appBrowser == null;
      "the server's unit carries the Description the doctor knows this flake's units by" =
        lib.hasInfix "\nDescription=${packages.doctor.unitDescription}\n"
          srvDefault.systemd.user.units."t3code-server.service".text;
      "programs.t3code-nix is another name for programs.t3code, option by option (mkDefault, mkIf, mkForce)" =
        let
          aliased =
            (import (path + "/nixos/lib/eval-config.nix") {
              system = null;
              modules = [
                self.nixosModules.default
                {
                  nixpkgs.pkgs = pkgs;
                  programs.t3code-nix = {
                    enable = true;
                    providers = [ "codex" ];
                    telemetry.enable = false;
                    server.enable = true;
                    server.users = [ "alice" ];
                  };
                }
              ];
            }).config;
          direct = system self.nixosModules.default {
            enable = true;
            providers = [ "codex" ];
            telemetry.enable = false;
            server.enable = true;
            server.users = [ "alice" ];
          };
          # Properties on single options, and both names mixed: an alias of
          # the whole set would leave these wrapped.
          withProperties =
            (import (path + "/nixos/lib/eval-config.nix") {
              system = null;
              modules = [
                self.nixosModules.default
                {
                  nixpkgs.pkgs = pkgs;
                  programs.t3code-nix.enable = lib.mkDefault true;
                  programs.t3code-nix.server = lib.mkIf true {
                    enable = true;
                    users = [ "alice" ];
                  };
                  programs.t3code-nix.cli.enable = lib.mkForce true;
                  programs.t3code.cli.enable = false;
                  programs.t3code.providers = [ "codex" ];
                }
              ];
            }).config.programs.t3code;
        in
        withProperties.enable
        && withProperties.server.enable
        && withProperties.server.users == [ "alice" ]
        && withProperties.cli.enable
        && withProperties.providers == [ "codex" ]
        && aliased.programs.t3code.enable
        && aliased.programs.t3code.server.users == [ "alice" ]
        && providersOf aliased "t3code" == [ [ "codex" ] ]
        && telemetryOf aliased "t3code" == [ false ]
        && exec aliased == exec direct
        &&
          map (p: p.drvPath) aliased.environment.systemPackages
          == map (p: p.drvPath) direct.environment.systemPackages;
      "the module's t3 goes on PATH at high priority, so an app's own t3 (withCli) can't win by list order" =
        builtins.all highPrio (installed appCli "t3")
        && installed appCli "t3" != [ ]
        && builtins.all highPrio (installed appServer "t3")
        && builtins.all highPrio (installed appServerOnly "t3")
        && installed appServerOnly "t3" != [ ]
        && builtins.all highPrio (installed nightly "t3-nightly");
      "with an app that has its own t3, the server runs the module's t3, with the module's providers" =
        lib.hasPrefix "${builtins.head (installed appServer "t3")}/bin/t3 " (exec appServer)
        && providersOf appServer "t3code" == [ [ "codex" ] ]
        && (builtins.head (installed appServer "t3code")).withCli
        && providersOf appServer "t3" == [ [ "codex" ] ];
      "the doctor knows whether the module installs its t3" =
        (doctorOf appCli).cliInstalled
        && (doctorOf appServer).cliInstalled
        && !(doctorOf appAlone).cliInstalled
        && (doctorOf real).cliInstalled
        # The app without cli.enable: its own t3 is the one, the module adds
        # none.
        && installed appAlone "t3" == [ ]
        && (builtins.head (installed appAlone "t3code")).withCli
        # A server-only host never forces the app's build.
        && (builtins.tryEval (doctorOf appServerOnly).drvPath).success
        && (builtins.tryEval appServerOnly.system.path.drvPath).success;
      "enable installs this flake's t3code" =
        builtins.elem packages.t3code real.environment.systemPackages;
      "nothing on PATH and no claude policy by default" = onPath real == [ ] && policy real == null;
      "the bundled providers go on PATH, at low priority, so the owner's own win" =
        onPath withProviders == sortedDrvs (builtins.head (installed withProviders "t3code")).providers
        && providersInstalled withProviders != [ ]
        && builtins.all (p: (p.meta.priority or 5) > 5) (providersInstalled withProviders);
      "only the selected providers go on PATH, as the app bundles them" =
        onPath picked == sortedDrvs (lib.concatMap (p: p.providers) (installed picked "t3code"))
        && names (providersInstalled picked) == [ "codex" ];
      "a server-only host puts its server's providers on PATH, and a foreign package bundles none" =
        onPath serverOnly == sortedDrvs (builtins.head (installed serverOnly "t3")).providers
        && onPath serverOnly != [ ]
        && onPath otherPackage == [ ];
      "with an app package that has no providers, cli.enable's t3 bundles nothing and gets no policy" =
        onPath otherCli == [ ] && policy otherCli == null;
      "cli.enable alone puts no providers on PATH either" = onPath cliAlone == [ ];
      "providersOnPath = false keeps them inside T3 Code, and the option adds nothing else" =
        onPath offPath == [ ]
        && builtins.elem (builtins.head (installed withProviders "t3code")) offPath.environment.systemPackages
        &&
          lib.subtractLists (sortedDrvs (providersInstalled withProviders)) (
            sortedDrvs withProviders.environment.systemPackages
          ) == sortedDrvs offPath.environment.systemPackages;
      "cli.enable alone warns that it does nothing; with enable, it doesn't" =
        builtins.any (lib.hasPrefix "programs.t3code.cli.enable installs") cliAlone.warnings
        && !builtins.any (lib.hasPrefix "programs.t3code.cli.enable") real.warnings;
      "the real cache is added exactly when it has a key" =
        builtins.elem cache.url real.nix.settings.substituters == (cache.publicKey != null)
        && (cache.publicKey == null || builtins.elem cache.publicKey real.nix.settings.trusted-public-keys);
      "nix-ld stays off by default" = !real.programs.nix-ld.enable;
      "claude's machine policy turns its updates off when claude is bundled, as a copied file" =
        (policy withProviders).mode == "0444"
        &&
          (builtins.fromJSON (policy withProviders).text).env == {
            DISABLE_UPDATES = "1";
            DISABLE_AUTOUPDATER = "1";
            DISABLE_INSTALLATION_CHECKS = "1";
          };
      "no claude policy without claude, or with claudeCodePolicy = false" =
        policy real == null
        && policy noCache == null
        && policy picked == null
        && policy noPolicy == null
        && policy srvDefault == null;
      "claude's policy is written for a server-only host that bundles claude, and not when the fallback t3 bundles none" =
        policy serverOnly != null && policy otherPackage == null;
      "binaryCache adds the substituter and its key" = cached on && keyed on;
      "cache.nixos.org stays" = builtins.elem "https://cache.nixos.org/" on.nix.settings.substituters;
      "binaryCache = false adds neither" = !cached noCache && !keyed noCache;
      "package is installed instead of the default" =
        builtins.elem otherApp noCache.environment.systemPackages
        && !builtins.elem packages.t3code noCache.environment.systemPackages;
      "runtimeCompat turns on nix-ld" = noCache.programs.nix-ld.enable;
      "runtimeCompat has every library t3 links against" =
        lib.subtractLists (names noCache.programs.nix-ld.libraries) (
          names packages.t3-unwrapped.buildInputs
        ) == [ ];
      "runtimeCompat works on its own (an SSH-only host), installing nothing else" =
        compatAlone.programs.nix-ld.enable
        && names compatAlone.programs.nix-ld.libraries == names noCache.programs.nix-ld.libraries
        && installed compatAlone "t3code" == [ ]
        && installed compatAlone "t3" == [ ]
        && installed compatAlone "t3code-nix-doctor" == [ ]
        # The names do match what enable installs.
        && installed real "t3code" != [ ]
        && installed real "t3code-nix-doctor" != [ ];
      "nothing happens without enable" =
        !cached off
        && !keyed off
        && !off.programs.nix-ld.enable
        && !builtins.elem packages.t3code off.environment.systemPackages;
      "channel = nightly installs t3code-nightly, and its CLI" =
        builtins.elem (packages.t3code-nightly or null) nightly.environment.systemPackages
        && cliDrvs nightly == [ (appCliOf packages.t3code-nightly) ]
        && names (installed nightly "t3-nightly") == [ "t3-nightly" ]
        && installed nightly "t3code" == [ ];
      "channel = \"latest\" is the default, and \"stable\" isn't a channel" =
        real.programs.t3code.channel == "latest"
        &&
          builtins.elem packages.t3code
            (system self.nixosModules.default {
              enable = true;
              channel = "latest";
            }).environment.systemPackages
        &&
          fails
            (system self.nixosModules.default {
              enable = true;
              channel = "stable";
            }).programs.t3code.channel;
      "the packages' channel is \"latest\" or \"nightly\", nothing else" =
        let
          bad =
            p:
            fails (p.override { channel = "stable"; }).drvPath
            && fails (p.override { channel = "beta"; }).drvPath;
          same = p: (p.override { channel = "latest"; }).drvPath == p.drvPath;
        in
        bad packages.t3code-unwrapped
        && bad packages.t3-unwrapped
        && bad packages.doctor
        && same packages.t3code-unwrapped
        && same packages.t3-unwrapped
        && same packages.doctor
        && packages.t3code-unwrapped.pname == "t3code-unwrapped"
        && packages.t3code-unwrapped.version == (pinOf "t3code").version
        && packages.t3-unwrapped.pname == "t3-unwrapped"
        && packages.t3-unwrapped.version == (pinOf "t3").version;
      "cli.enable follows enable: the app comes with its CLI, unless it's false" =
        real.programs.t3code.cli.enable
        && cliDrvs real == [ (appCliOf packages.t3code) ]
        && cliDrvs realCli == cliDrvs real
        && !realNoCli.programs.t3code.cli.enable
        && cliDrvs realNoCli == [ ]
        && !(doctorOf realNoCli).cliInstalled
        && installed realNoCli "t3code" != [ ]
        && !off.programs.t3code.cli.enable
        && cliDrvs off == [ ]
        && !srvDefault.programs.t3code.cli.enable;
      "cli.enable alone installs no t3" = cliDrvs cliAlone == [ ];
      "the app and the server share one t3, the app's own, whatever cli.enable is" =
        cliDrvs shared == [ (appCliOf packages.t3code) ]
        && cliDrvs sharedNoCli == cliDrvs shared
        && (doctorOf sharedNoCli).cliInstalled
        && exec shared == "${packages.t3code.mkDesktopCli { }}/bin/t3 serve"
        && exec sharedNoCli == exec shared
        &&
          cliDrvs sharedAllowed == [
            (packages.t3code.mkDesktopCli { allowUpstreamService = true; }).drvPath
          ]
        && cliDrvs sharedAllowed != cliDrvs shared;
      "the CLI runs on the electron the app runs on" =
        cliDrvs electronSet == [ (appCliOf (packages.t3code.override { electron = "bundled"; })) ];
      "an app from another nixpkgs brings its own CLI" =
        cliDrvs appCli == [ (appCliOf overlayAllowed.t3code) ]
        && cliDrvs explicitCli == [ (appCliOf otherApp) ];
      "with a package that has no CLI to give, it's the headless one" =
        cliDrvs otherCli == [ (packages.t3.override { providers = [ ]; }).drvPath ]
        && map (p: p.unwrapped.drvPath) (installed telOlderUnset "t3") == [ packages.t3-unwrapped.drvPath ]
        && map (p: p.unwrapped.drvPath) (installed unwrapped "t3") == [ packages.t3-unwrapped.drvPath ];
      "a t3 as the package is the CLI, installed once, and the server's" =
        cliDrvs cliPackage == [ packages.t3.drvPath ]
        && (doctorOf cliPackage).cliInstalled
        && cliDrvs cliPackageNoCli == [ packages.t3.drvPath ]
        &&
          cliDrvs cliPackageServer == [
            (packages.t3.override {
              providers = [ "codex" ];
              allowUpstreamService = true;
            }).drvPath
          ]
        && lib.hasPrefix "${builtins.head (installed cliPackageServer "t3")}/bin/t3 " (
          exec cliPackageServer
        )
        && cliDrvs cliPackageGuarded == [ packages.t3.drvPath ]
        && lib.hasPrefix "${packages.t3}/bin/t3 " (exec cliPackageGuarded)
        && !failedAssertion cliPackage
        && !failedAssertion cliPackageServer
        && !failedAssertion cliPackageGuarded;
      # The doctor's providers are what the build's T3 Code supports: the
      # app's when it's installed, else the CLI's (they differ while a
      # channel's two pins differ in a driver gone-providers.nix lists).
      "the doctor lists the installed app's providers, or on a server-only host the CLI's" =
        let
          names = c: builtins.attrNames (doctorOf c).channelProviders;
          nightlyServer = system self.nixosModules.default {
            channel = "nightly";
            server.enable = true;
            server.users = [ "u" ];
          };
        in
        names real == builtins.attrNames packages.t3code.availableProviders
        && (
          !(packages ? t3-nightly)
          || (
            names nightly == builtins.attrNames packages.t3code-nightly.availableProviders
            && names nightlyServer == builtins.attrNames packages.t3-nightly.availableProviders
          )
        );
      "providers picks the app's and the CLI's providers" =
        providersOf picked "t3code" == [ [ "codex" ] ] && providersOf picked "t3" == [ [ "codex" ] ];
      "they override whatever package is" =
        providersOf explicitPicked "t3code" == [ [ "codex" ] ] && !failedAssertion explicitPicked;
      "a misspelt provider fails the build" = fails (providersOf typo "t3code");
      "electron: unset, the package's own choice (auto)" =
        map (p: p.passthru.electron.reason) (installed electronUnset "t3code")
        == [ packages.t3code.passthru.electron.reason ];
      "electron: set, it reaches the app" =
        map (p: p.passthru.electron.reason) (installed electronSet "t3code") == [ "set to bundled" ]
        && !failedAssertion electronSet;
      "electron: on an explicit package of this flake" =
        map (p: p.passthru.electron.reason) (installed electronExplicit "t3code") == [ "set to bundled" ];
      "electron: a package that can't take it fails an assertion" = failedAssertion electronCli;
      "acpRuntimes reaches the app and the CLI" =
        acpOf acpSet "t3code" == [ [ "nodejs" ] ] && acpOf acpSet "t3" == [ [ "nodejs" ] ];
      "unset, the package's own list stays, and the CLI follows the app" =
        acpOf acpKept "t3code" == [ [ "uv" ] ] && acpOf acpKept "t3" == [ [ "uv" ] ];
      "[ ] clears it" = acpOf acpCleared "t3code" == [ [ ] ] && acpOf acpCleared "t3" == [ [ ] ];
      "it applies to an explicit package of this flake too" =
        acpOf acpExplicit "t3code" == [ [ "nodejs" ] ] && !failedAssertion acpExplicit;
      "the server's t3 gets it" =
        lib.hasPrefix "${(latestCli.override { acpRuntimes = [ "nodejs" ]; })}/bin/" (exec acpServer);
      "a package that can't take it fails an assertion" = failedAssertion acpOther;
      "so does a wrapper from before it, rather than an evaluation error" =
        failedAssertion acpOlder
        && (builtins.tryEval (builtins.deepSeq (map (p: p.name) acpOlder.environment.systemPackages) true))
          .success;
      "the default package has none" = acpOf real "t3code" == [ [ ] ];
      "server.host is written as it is: systemd doesn't expand its `%`" =
        (envOf (server {
          host = "fe80::1%wlan0";
        })).T3CODE_HOST == "fe80::1%%wlan0";
      "server.environmentFile is absolute or under %h/, `%` only as `%h`" =
        builtins.all
          (
            f:
            fails
              (unitOf (server {
                environmentFile = f;
              })).serviceConfig.EnvironmentFile
          )
          [
            "secrets/t3.env"
            "%u/t3.env"
            "/run/t3-%u.env"
            "/run/secrets/t3.env\nUnsetEnvironment=T3CODE_HOME"
            # A trailing backslash would join the unit's next line.
            "/run/secrets/t3\\"
          ]
        &&
          builtins.all
            (
              f:
              (unitOf (server {
                environmentFile = f;
              })).serviceConfig.EnvironmentFile == f
            )
            [
              "/run/secrets/t3"
              "%h/.config/t3.env"
              "-%h/t3.env"
              "/run/odd\\name"
            ];
      "server.home takes `%` only as `%h`" =
        builtins.all
          (
            h:
            fails
              (envOf (server {
                home = h;
              })).T3CODE_HOME
          )
          [
            "%h/t3-%u"
            "/srv/t3/%U"
            "%%h"
            "%h/t3\nx"
          ]
        &&
          (envOf (server {
            home = "%h/.t3-server";
          })).T3CODE_HOME == "%h/.t3-server"
        &&
          (envOf (server {
            home = "/srv/t3";
          })).T3CODE_HOME == "/srv/t3";
      "server.users takes user names, not a UID, @system or nothing" =
        builtins.all
          (
            u:
            fails
              (unitOf (server {
                users = [ u ];
              })).unitConfig.ConditionUser
          )
          [
            "1000"
            "@system"
            ""
            "a b"
            "!alice"
            "a%ub"
          ]
        &&
          (unitOf (server {
            users = [
              "alice.b"
              "3dprinter"
            ];
          })).unitConfig.ConditionUser == [
            "|alice.b"
            "|3dprinter"
          ];
      "the CLI bundles what the app bundles" =
        providersOf explicitCli "t3" == providersOf explicitCli "t3code"
        && builtins.all (p: p.previewBrowser == null) (installed explicitCli "t3")
        && providersOf customCli "t3" == [ [ "pi" ] ];
      "a package of another kind is installed as it is" =
        builtins.elem plain other.environment.systemPackages && !failedAssertion other;
      "with a package that has no providers they fail an assertion" =
        failedAssertion unwrapped && !failedAssertion real && !failedAssertion picked;
      "enable installs a doctor that knows this configuration" =
        let
          docOf = c: builtins.head (installed c "t3code-nix-doctor");
        in
        installed real "t3code-nix-doctor" != [ ]
        && installed srvDefault "t3code-nix-doctor" != [ ]
        && installed off "t3code-nix-doctor" == [ ]
        && (docOf nightly).drvPath != (docOf real).drvPath;
      "no server unless server.enable" =
        !(real.systemd.user.services ? t3code-server) && !(off.systemd.user.services ? t3code-server);
      "the server runs this flake's t3 serve, installs that t3 and not the app" =
        exec srvDefault == "${lib.getExe latestCli} serve"
        && map (p: p.drvPath) (installed srvDefault "t3") == [ latestCli.drvPath ]
        && installed srvDefault "t3code" == [ ]
        && !failedAssertion srvDefault;
      "it isn't t3code.service, which upstream's own unit in ~/.config would shadow" =
        !(srvDefault.systemd.user.services ? t3code);
      "it takes the channel and providers" =
        let
          t3 = builtins.head (installed srvPicked "t3-nightly");
        in
        map lib.getName t3.providers == [ "codex" ] && exec srvPicked == "${lib.getExe t3} serve";
      "defaults: port 3773, this machine only, ~/.t3, every normal user" =
        envOf srvDefault == {
          T3CODE_PORT = "3773";
          T3CODE_LAN = "false";
          T3CODE_TAILSCALE_SERVE = "false";
          T3CODE_TAILSCALE_SERVE_PORT = "443";
        }
        && (unitOf srvDefault).unitConfig.ConditionUser == [ "!@system" ]
        && srvDefault.networking.firewall.allowedTCPPorts == [ ];
      "LAN mode with openFirewall off leaves all TCP ports closed" =
        (server {
          lan = true;
          openFirewall = false;
        }).networking.firewall.allowedTCPPorts == [ ];
      "the options reach the unit" =
        envOf srvSet == {
          T3CODE_PORT = "4000";
          T3CODE_LAN = "true";
          T3CODE_TAILSCALE_SERVE = "false";
          T3CODE_TAILSCALE_SERVE_PORT = "443";
          T3CODE_HOME = "%h/.t3-server";
          T3CODE_LOG_LEVEL = "Debug";
        }
        && (unitOf srvSet).serviceConfig.EnvironmentFile == "/run/secrets/t3"
        && (unitOf srvSet).unitConfig.ConditionUser == [ "|alice" ]
        && builtins.elem 4000 srvSet.networking.firewall.allowedTCPPorts;
      "a server that finds its home owned isn't restarted, nor by a rebuild" =
        (unitOf srvDefault).serviceConfig.RestartPreventExitStatus == 78
        && !(unitOf srvDefault).restartIfChanged;
      "host with lan, or Tailscale Serve without Tailscale, fail an assertion" =
        failedAssertion (server {
          host = "0.0.0.0";
          lan = true;
        })
        && failedAssertion (server {
          tailscaleServe.enable = true;
        })
        && !failedAssertion (server {
          host = "0.0.0.0";
        });
      "a server without the app has the cache, the runtimes and the provider check" =
        let
          headless = system withCache {
            server.enable = true;
            runtimeCompat = true;
          };
        in
        cached headless
        && headless.programs.nix-ld.enable
        && failedAssertion (
          system self.nixosModules.default {
            server.enable = true;
            package = plain;
            providers = [ "codex" ];
          }
        );
      "cli.allowUpstreamService gives a t3 without the guard" =
        (builtins.head (installed srvAllowed "t3")).drvPath
        == (latestCli.override { allowUpstreamService = true; }).drvPath
        && latestCli.drvPath != (latestCli.override { allowUpstreamService = true; }).drvPath;
      "server.backup defaults to enabled with keep = 3 and sets ExecStartPre and TimeoutStartSec" =
        srvDefault.programs.t3code.server.backup == {
          enable = true;
          keep = 3;
        }
        && (unitOf srvDefault).serviceConfig ? ExecStartPre
        && (unitOf srvDefault).serviceConfig.TimeoutStartSec == "infinity";
      "server.backup.enable = false omits ExecStartPre and TimeoutStartSec" =
        !((unitOf srvBackupOff).serviceConfig ? ExecStartPre)
        && !((unitOf srvBackupOff).serviceConfig ? TimeoutStartSec)
        && !failedAssertion srvBackupOff
        && !((unitOf srvBackupOffKeep).serviceConfig ? ExecStartPre)
        && !((unitOf srvBackupOffKeep).serviceConfig ? TimeoutStartSec)
        && !failedAssertion srvBackupOffKeep;
      "server.backup.keep preserves the default store path for 3, varies per count, and rejects non-positive values" =
        (unitOf srvBackupKeepDefault).serviceConfig.ExecStartPre == (unitOf srvDefault)
        .serviceConfig.ExecStartPre
        &&
          (unitOf srvBackupKeep1).serviceConfig.ExecStartPre != (unitOf srvDefault).serviceConfig.ExecStartPre
        &&
          (unitOf srvBackupKeep5).serviceConfig.ExecStartPre != (unitOf srvDefault).serviceConfig.ExecStartPre
        &&
          (unitOf srvBackupKeep1).serviceConfig.ExecStartPre != (unitOf srvBackupKeep5)
          .serviceConfig.ExecStartPre
        && fails (server { backup.keep = 0; }).programs.t3code.server.backup.keep
        && fails (server { backup.keep = -1; }).programs.t3code.server.backup.keep
        && fails (server { backup.keep = "3"; }).programs.t3code.server.backup.keep
        &&
          fails
            (import ../server-backup.nix { inherit pkgs; } {
              version = "1.0.0";
              keep = 0;
            }).drvPath;
      "server.backup options work through the programs.t3code-nix alias" =
        srvBackupAliased.programs.t3code.server.backup == {
          enable = false;
          keep = 5;
        }
        && !((unitOf srvBackupAliased).serviceConfig ? ExecStartPre)
        && !((unitOf srvBackupAliased).serviceConfig ? TimeoutStartSec);
    } "";
}
